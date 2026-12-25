import Accelerate
import Foundation
import MLX

/// BS-RoFormer karaoke（anvuew, GPL-3.0）の Swift / MLX 移植。曲からメインボーカルだけを取り出す
///
/// - 入力は「元の曲」（伴奏込み）。モデルの出力は「メインボーカル」
///   （伴奏のないボーカルだけを入れると正しく分かれない。実際の曲で確認済み）
/// - ハモリ = (元の曲 − メイン) を Demucs にかけて取り出したボーカル（呼び出し側で行う）
/// - 構成：STFT（n_fft 2048, hop 512, 周期 Hann）→ 62 帯域に分けて 256 次元へ → 時間方向・周波数方向の
///   Transformer を交互に 12 段 → 帯域ごとにマスクを推定 → 複素マスクを掛けて逆 STFT
/// - 重みは元のチェックポイントから fp16 で書き出したもの。この並びの計算が、公開されている ONNX 版と
///   一致することを確認済み（SNR 約 60dB）
final class KaraokeRoformer: @unchecked Sendable {
    static let nFFT = 2048
    static let hop = 512
    static let chunk = 352_800              // 1回に処理する長さ（8秒）
    /// 高精度：半分ずつ重ねて2回計算し平均。高速：1秒だけ重ねる
    static func overlap(for quality: HarmonyQuality) -> Int { quality == .accurate ? chunk / 2 : 44_100 }
    private static let silenceDB: Float = -50     // 高速：ボーカルの最大値からこれ以下の区切りは計算しない
    private static let dim = 256, heads = 8, dimHead = 64, depth = 12
    private static let attentionBlock = 128 // 注意機構：キーをこの数ずつ区切って逐次計算（時間×時間の表を作らない）

    enum ModelError: LocalizedError {
        case missingModel
        case invalidModel(String)

        var errorDescription: String? {
            switch self {
            case .missingModel: "ハモリ分離モデルが見つかりません"
            case .invalidModel(let reason): "ハモリ分離モデルを読み込めませんでした: \(reason)"
            }
        }
    }

    private let weights: [String: MLXArray]
    private let bands: [Int]
    private let freqs: [Float]
    private let dft: RealDFT
    private let window: [Float]

    static func load() throws -> KaraokeRoformer {
        guard let url = Bundle.main.url(forResource: "karaoke_roformer", withExtension: "safetensors") else {
            throw ModelError.missingModel
        }
        let arrays = try loadArrays(url: url)
        for name in ["bs0_w", "me61_w1", "L11_1_f2", "final_g", "rotary_freqs", "freqs_per_band"] where arrays[name] == nil {
            throw ModelError.invalidModel(name)
        }
        return try KaraokeRoformer(weights: arrays)
    }

    private init(weights: [String: MLXArray]) throws {
        self.weights = weights
        bands = weights["freqs_per_band"]!.asType(.float32).asArray(Float.self).map { Int($0.rounded()) }
        freqs = weights["rotary_freqs"]!.asType(.float32).asArray(Float.self)
        guard bands.count == 62, bands.reduce(0, +) == Self.nFFT / 2 + 1, freqs.count == Self.dimHead / 2 else {
            throw ModelError.invalidModel("band layout")
        }
        dft = try RealDFT(length: Self.nFFT)
        window = (0..<Self.nFFT).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Self.nFFT))) }
    }

    // MARK: - 分離（曲全体）

    /// - Parameters:
    ///   - mix: 元の曲（モデルの入力）
    ///   - vocals: Demucs で取り出したボーカル（高速モードの無音判定だけに使う）
    ///   - rest: 元の曲 − メイン（伴奏＋ハモリ）の書き出し先
    func separate(mix: URL, vocals: URL, lead leadURL: URL, rest restURL: URL,
                  quality: HarmonyQuality,
                  progress: @escaping @Sendable (Double) -> Void) async throws {
        let (mixL, mixR) = try StemIO.readStereo(mix)
        var (left, right) = try StemIO.readStereo(vocals)
        let length = min(mixL.count, mixR.count, left.count, right.count)
        left.removeLast(left.count - length)
        right.removeLast(right.count - length)

        let C = Self.chunk
        let O = Self.overlap(for: quality)
        let S = C - O
        // 前後に重ね分の余白を入れ、曲の頭と終わりも他の部分と同じ回数だけ計算されるようにする
        let padFront = quality == .accurate ? O : 0
        let total = padFront + length
        let chunkCount = max(1, (max(total - O, 1) + S - 1) / S)
        let padded = (chunkCount - 1) * S + C

        // つなぎ方：高精度は三角窓で平均、高速は重ねた1秒だけ直線で切り替え
        let ramp: [Float] = (0..<C).map { i in
            if quality == .accurate {
                return min(Float(i + 1), Float(C - i)) / Float(C / 2)
            }
            if i < O { return (Float(i) + 0.5) / Float(O) }
            if i >= C - O { return (Float(C - i) - 0.5) / Float(O) }
            return 1
        }

        // 無音判定（高速のみ）：Demucs のボーカルで判断
        var vocalPeak: Float = 0
        if quality == .fast {
            for channel in [left, right] {
                var m: Float = 0
                vDSP_maxmgv(channel, 1, &m, vDSP_Length(channel.count))
                vocalPeak = max(vocalPeak, m)
            }
        }
        let silence = vocalPeak * powf(10, Self.silenceDB / 20)

        var acc = [[Float]](repeating: [Float](repeating: 0, count: padded), count: 2)
        var weightSum = [Float](repeating: 0, count: padded)
        var segment = [[Float]](repeating: [Float](repeating: 0, count: C), count: 2)
        for index in 0..<chunkCount {
            try Task.checkCancellation()
            let base = index * S
            let start = base - padFront              // 元の音の中での位置
            var w = ramp
            if quality == .fast {
                if index == 0 { for i in 0..<O { w[i] = 1 } }
                if index == chunkCount - 1 { for i in (C - O)..<C { w[i] = 1 } }
            }

            // 高速：この区切りにボーカルがほぼ無ければ計算しない（メインもハモリも無音）
            if quality == .fast {
                var loud: Float = 0
                let lo = max(0, start), hi = min(length, start + C)
                if lo < hi {
                    for channel in [left, right] {
                        var m: Float = 0
                        channel.withUnsafeBufferPointer { vDSP_maxmgv($0.baseAddress! + lo, 1, &m, vDSP_Length(hi - lo)) }
                        loud = max(loud, m)
                    }
                }
                if loud < silence {
                    weightSum.withUnsafeMutableBufferPointer { ws in
                        vDSP_vadd(w, 1, ws.baseAddress! + base, 1, ws.baseAddress! + base, 1, vDSP_Length(C))
                    }
                    progress(Double(index + 1) / Double(chunkCount))
                    continue
                }
            }

            for c in 0..<2 {
                let source = c == 0 ? mixL : mixR
                for i in 0..<C {
                    let j = start + i
                    segment[c][i] = (j >= 0 && j < length) ? source[j] : 0
                }
            }
            let out = try separateChunk(segment)
            for c in 0..<2 {
                acc[c].withUnsafeMutableBufferPointer { a in
                    vDSP_vma(out[c], 1, w, 1, a.baseAddress! + base, 1, a.baseAddress! + base, 1, vDSP_Length(C))
                }
            }
            weightSum.withUnsafeMutableBufferPointer { ws in
                vDSP_vadd(w, 1, ws.baseAddress! + base, 1, ws.baseAddress! + base, 1, vDSP_Length(C))
            }
            Memory.clearCache()
            progress(Double(index + 1) / Double(chunkCount))
        }

        // モデルの出力 = メイン。元の曲 − メイン = 伴奏＋ハモリ（メインはきれいに消える）
        var leadL = [Float](repeating: 0, count: length), leadR = leadL
        for i in 0..<length {
            let w = max(weightSum[i + padFront], 1e-6)
            leadL[i] = acc[0][i + padFront] / w
            leadR[i] = acc[1][i + padFront] / w
            left[i] = mixL[i] - leadL[i]
            right[i] = mixR[i] - leadR[i]
        }
        try StemIO.writeStereo(left: leadL, right: leadR, to: leadURL)
        try StemIO.writeStereo(left: left, right: right, to: restURL)
    }

    // MARK: - 1区切り（STFT → モデル → 逆 STFT）

    private func separateChunk(_ audio: [[Float]]) throws -> [[Float]] {
        let n = Self.nFFT, hop = Self.hop, half = n / 2
        let bins = half + 1
        let length = audio[0].count
        let frames = 1 + length / hop
        let rows = bins * 2                          // (周波数, 左右) をまとめた行

        // STFT（反射パディング・中心合わせ）
        var spec = [Float](repeating: 0, count: frames * rows * 2)   // [t][(f*2+s)*2 + 実/虚]
        var frame = [Float](repeating: 0, count: n)
        var re = [Float](repeating: 0, count: bins), im = re
        for s in 0..<2 {
            let padded = Self.reflectPad(audio[s], pad: half)
            padded.withUnsafeBufferPointer { p in
                for t in 0..<frames {
                    vDSP_vmul(p.baseAddress! + t * hop, 1, window, 1, &frame, 1, vDSP_Length(n))
                    dft.forward(frame, re: &re, im: &im)
                    let base = t * rows * 2
                    for f in 0..<bins {
                        spec[base + (f * 2 + s) * 2] = re[f]
                        spec[base + (f * 2 + s) * 2 + 1] = im[f]
                    }
                }
            }
        }

        // モデル（GPU）
        let maskArray = forward(MLXArray(spec, [frames, rows * 2]))
        eval(maskArray)
        let mask = maskArray.asType(.float32).asArray(Float.self)

        // 複素マスクを掛けて逆 STFT（直流成分は 0）
        // 窓の重みは左右共通。推論後に確保し、この区間だけで使う。
        var wsum = [Float](repeating: 0, count: length + n)
        var outputs = [[Float]]()
        for s in 0..<2 {
            var acc = [Float](repeating: 0, count: length + n)
            for t in 0..<frames {
                let base = t * rows * 2
                for f in 0..<bins {
                    let k = base + (f * 2 + s) * 2
                    let xr = spec[k], xi = spec[k + 1], mr = mask[k], mi = mask[k + 1]
                    re[f] = f == 0 ? 0 : xr * mr - xi * mi
                    im[f] = f == 0 ? 0 : xr * mi + xi * mr
                }
                im[half] = 0
                dft.inverse(re: re, im: im, into: &frame)
                let offset = t * hop
                acc.withUnsafeMutableBufferPointer { a in
                    vDSP_vma(frame, 1, window, 1, a.baseAddress! + offset, 1, a.baseAddress! + offset, 1, vDSP_Length(n))
                }
                if s == 0 {
                    wsum.withUnsafeMutableBufferPointer { w in
                        vDSP_vma(window, 1, window, 1, w.baseAddress! + offset, 1, w.baseAddress! + offset, 1, vDSP_Length(n))
                    }
                }
            }
            var result = [Float](repeating: 0, count: length)
            for i in 0..<length { result[i] = acc[i + half] / max(wsum[i + half], 1e-8) }
            outputs.append(result)
        }
        return outputs
    }

    /// numpy / torch の reflect と同じ（端の値は繰り返さない）
    private static func reflectPad(_ x: [Float], pad: Int) -> [Float] {
        let count = x.count
        var out = [Float](repeating: 0, count: count + 2 * pad + nFFT)
        let period = max(1, 2 * (count - 1))
        for i in 0..<(count + 2 * pad) {
            let source = i - pad
            if source >= 0 && source < count {
                out[i] = x[source]
                continue
            }
            var j = (source % period + period) % period
            if j >= count { j = period - j }
            out[i] = x[j]
        }
        return out
    }

    // MARK: - ネットワーク

    private func w(_ name: String) -> MLXArray {
        guard let value = weights[name] else { fatalError("karaoke_roformer: missing weight \(name)") }
        return value
    }

    private func rms(_ x: MLXArray, _ gamma: MLXArray) -> MLXArray {
        let norm = sqrt(sum(x * x, axis: -1, keepDims: true))
        return x / maximum(norm, MLXArray(Float(1e-12))) * MLXArray(Float(sqrt(Double(x.dim(-1))))) * gamma
    }

    /// 回転位置埋め込み（隣り合う2要素を1組にして回す方式）。cos/sin は [長さ, 64]
    private func rotaryTables(_ count: Int) -> (MLXArray, MLXArray) {
        var c = [Float](repeating: 0, count: count * Self.dimHead), s = c
        for t in 0..<count {
            for j in 0..<(Self.dimHead / 2) {
                let angle = Float(t) * freqs[j]
                c[t * Self.dimHead + 2 * j] = cosf(angle)
                c[t * Self.dimHead + 2 * j + 1] = cosf(angle)
                s[t * Self.dimHead + 2 * j] = sinf(angle)
                s[t * Self.dimHead + 2 * j + 1] = sinf(angle)
            }
        }
        return (MLXArray(c, [count, Self.dimHead]), MLXArray(s, [count, Self.dimHead]))
    }

    private func rope(_ x: MLXArray, _ c: MLXArray, _ s: MLXArray) -> MLXArray {
        let shape = x.shape
        let pairs = x.reshaped(Array(shape.dropLast()) + [Self.dimHead / 2, 2])
        let parts = split(pairs, parts: 2, axis: -1)
        let rotated = concatenated([-parts[1], parts[0]], axis: -1).reshaped(shape)
        return x * c + rotated * s
    }

    /// Transformer 1段（注意 → FFN）。x は [まとまり, 長さ, 256]
    private func block(_ x: MLXArray, _ q: String, _ c: MLXArray, _ s: MLXArray) -> MLXArray {
        let b = x.dim(0), n = x.dim(1)
        let h = rms(x, w(q + "_ng"))
        let qkv = matmul(h, w(q + "_qkv")).reshaped([b, n, 3, Self.heads, Self.dimHead]).transposed(2, 0, 3, 1, 4)
        let queries = rope(qkv[0], c, s) * MLXArray(Float(1 / sqrt(Double(Self.dimHead))))
        let keys = rope(qkv[1], c, s), values = qkv[2]
        // 時間×時間の表を一度に作らず、キーを区切って softmax を逐次更新する（結果は通常の計算と同じ）
        var running = full([b, Self.heads, n, 1], values: MLXArray(-Float.infinity))
        var denominator = zeros([b, Self.heads, n, 1])
        var numerator = zeros([b, Self.heads, n, Self.dimHead])
        var start = 0
        while start < n {
            let end = min(start + Self.attentionBlock, n)
            let k = keys[0..., 0..., start ..< end]
            let v = values[0..., 0..., start ..< end]
            let scores = matmul(queries, k.transposed(0, 1, 3, 2))
            let newMax = maximum(running, scores.max(axis: -1, keepDims: true))
            let p = exp(scores - newMax)
            let correction = exp(running - newMax)
            denominator = denominator * correction + p.sum(axis: -1, keepDims: true)
            numerator = numerator * correction + matmul(p, v)
            running = newMax
            start = end
        }
        var out = numerator / denominator                                          // [b, H, n, 64]
        let gates = sigmoid(matmul(h, w(q + "_gw")) + w(q + "_gb"))                // [b, n, H]
        out = out * gates.transposed(0, 2, 1).expandedDimensions(axis: -1)
        let y = matmul(out.transposed(0, 2, 1, 3).reshaped([b, n, Self.heads * Self.dimHead]), w(q + "_out")) + x
        var f = matmul(rms(y, w(q + "_fg")), w(q + "_f1")) + w(q + "_f1b")
        f = f * MLXArray(Float(0.5)) * (MLXArray(Float(1)) + erf(f * MLXArray(Float(1 / sqrt(2.0)))))
        return matmul(f, w(q + "_f2")) + w(q + "_f2b") + y
    }

    /// x: [時間, 4100]（周波数×左右×実虚）→ 複素マスク（同じ並び）
    private func forward(_ x: MLXArray) -> MLXArray {
        let frames = x.dim(0)
        // 1. 帯域ごとに 256 次元へ
        var edges: [Int] = []
        var total = 0
        for n in bands.dropLast() { total += n * 4; edges.append(total) }
        let segments = split(x, indices: edges, axis: -1)
        var features: [MLXArray] = []
        for (b, segment) in segments.enumerated() {
            features.append(matmul(rms(segment, w("bs\(b)_g")), w("bs\(b)_w")) + w("bs\(b)_b"))
        }
        var h = stacked(features, axis: 1)                                          // [T, 62, 256]

        // 2. 時間方向・周波数方向の Transformer
        let (timeCos, timeSin) = rotaryTables(frames)
        let (freqCos, freqSin) = rotaryTables(bands.count)
        for i in 0..<Self.depth {
            let byBand = h.transposed(1, 0, 2)                                      // [62, T, 256]
            h = block(byBand, "L\(i)_0", timeCos, timeSin).transposed(1, 0, 2)     // [T, 62, 256]
            eval(h)
            h = block(h, "L\(i)_1", freqCos, freqSin)
            eval(h)
        }
        h = rms(h, w("final_g"))

        // 3. 帯域ごとのマスク（GLU）
        let perBand = split(h, parts: bands.count, axis: 1)
        var masks: [MLXArray] = []
        for (b, feature) in perBand.enumerated() {
            let t = tanh(matmul(feature.squeezed(axis: 1), w("me\(b)_w0")) + w("me\(b)_b0"))
            let y = matmul(t, w("me\(b)_w1")) + w("me\(b)_b1")
            let halves = split(y, parts: 2, axis: -1)
            masks.append(halves[0] * sigmoid(halves[1]))
        }
        _ = frames
        return concatenated(masks, axis: -1)
    }
}
