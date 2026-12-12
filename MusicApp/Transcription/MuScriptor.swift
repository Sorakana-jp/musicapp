import Accelerate
import Foundation
import MLX
import os

/// MuScriptor small（Kyutai / Mirelo、重みは CC BY-NC 4.0）の Swift / MLX 移植（試作）
///
/// - 入力：16kHz モノラルの 5 秒（80,000 サンプル）
/// - メルスペクトログラム（n_fft 2048, hop 160, 512 帯域, log）→ 768 次元へ → 先頭に置く
///   並び：[メル 501 フレーム, データセット(なし), 楽器指定(なし), 開始トークン, …]
/// - decoder-only Transformer 14 層（LayerNorm 前置・GELU・位置は sin/cos）で 1 トークンずつ予測（argmax）
/// - 重みは元のチェックポイントから fp16 で書き出したもの（メル部分だけ fp32）
final class MuScriptor: @unchecked Sendable {
    static let sampleRate = 16_000.0
    static let segmentSamples = 80_000
    static let card = 1393
    static let eos = 1
    private static let dim = 768, heads = 12, headDim = 64, layers = 14
    private static let nFFT = 2048, hop = 160, mels = 512
    static let maxTokens = 2000

    enum ModelError: LocalizedError {
        case missingModel
        case invalidModel(String)
        var errorDescription: String? {
            switch self {
            case .missingModel: "MIDI変換モデルが見つかりません"
            case .invalidModel(let reason): "MIDI変換モデルを読み込めませんでした: \(reason)"
            }
        }
    }

    private let weights: [String: MLXArray]
    private let melFB: [Float]          // [1025 × 512]
    private let melW: [Float]           // [512 × 768]
    private let melB: [Float]
    private let dft: RealDFT
    private let window: [Float]

    static func load() throws -> MuScriptor {
        // 1トークンごとに捨てる途中結果を MLX が溜め込み続けないよう、再利用用の置き場を小さくする
        Memory.cacheLimit = 64 * 1024 * 1024
        Memory.clearCache()
        // GitHub の 100MB 制限のため、重みは 3 つのファイルに分けて同梱している
        var arrays: [String: MLXArray] = [:]
        for part in 1...3 {
            guard let url = Bundle.main.url(forResource: "muscriptor_small_\(part)", withExtension: "safetensors") else {
                throw ModelError.missingModel
            }
            for (key, value) in try loadArrays(url: url) { arrays[key] = value }
        }
        for name in ["mel_fb", "mel_w", "emb", "head", "L13_f2", "out_g"] where arrays[name] == nil {
            throw ModelError.invalidModel(name)
        }
        return try MuScriptor(arrays)
    }

    private init(_ arrays: [String: MLXArray]) throws {
        melFB = arrays["mel_fb"]!.asType(.float32).asArray(Float.self)
        melW = arrays["mel_w"]!.asType(.float32).asArray(Float.self)
        melB = arrays["mel_b"]!.asType(.float32).asArray(Float.self)
        var w = arrays
        for key in ["mel_fb", "mel_w", "mel_b"] { w[key] = nil }
        weights = w
        dft = try RealDFT(length: Self.nFFT)
        // torch.hann_window（周期 Hann）
        window = (0..<Self.nFFT).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Self.nFFT))) }
    }

    private func w(_ name: String) -> MLXArray {
        guard let value = weights[name] else { fatalError("muscriptor: missing weight \(name)") }
        return value
    }

    // MARK: - メル（CPU, fp32）

    /// [501, 768] の条件（音のある長さを越えたフレームは 0）
    func melCondition(_ audio: [Float]) -> MLXArray {
        let n = Self.nFFT, half = n / 2, bins = half + 1
        let frames = 1 + audio.count / Self.hop
        let padded = Self.reflectPad(audio, pad: half)
        var frame = [Float](repeating: 0, count: n)
        var re = [Float](repeating: 0, count: bins), im = re
        var mag = [Float](repeating: 0, count: frames * bins)
        padded.withUnsafeBufferPointer { p in
            for t in 0..<frames {
                vDSP_vmul(p.baseAddress! + t * Self.hop, 1, window, 1, &frame, 1, vDSP_Length(n))
                dft.forward(frame, re: &re, im: &im)
                for f in 0..<bins { mag[t * bins + f] = sqrtf(re[f] * re[f] + im[f] * im[f]) }
            }
        }
        // mel = log(|X| · fb + 1e-6)
        var mel = [Float](repeating: 0, count: frames * Self.mels)
        vDSP_mmul(mag, 1, melFB, 1, &mel, 1, vDSP_Length(frames), vDSP_Length(Self.mels), vDSP_Length(bins))
        for i in 0..<mel.count { mel[i] = logf(mel[i] + 1e-6) }
        // 768 次元へ
        var out = [Float](repeating: 0, count: frames * Self.dim)
        vDSP_mmul(mel, 1, melW, 1, &out, 1, vDSP_Length(frames), vDSP_Length(Self.dim), vDSP_Length(Self.mels))
        let valid = audio.count / Self.hop
        for t in 0..<frames {
            for d in 0..<Self.dim {
                out[t * Self.dim + d] = t < valid ? out[t * Self.dim + d] + melB[d] : 0
            }
        }
        return MLXArray(out, [frames, Self.dim])
    }

    private static func reflectPad(_ x: [Float], pad: Int) -> [Float] {
        let count = x.count
        var out = [Float](repeating: 0, count: count + 2 * pad)
        let period = max(1, 2 * (count - 1))
        for i in 0..<(count + 2 * pad) {
            var j = ((i - pad) % period + period) % period
            if j >= count { j = period - j }
            out[i] = x[j]
        }
        return out
    }

    // MARK: - Transformer（GPU, fp16）

    private final class Cache {
        var keys: [MLXArray?]
        var values: [MLXArray?]
        var length = 0
        init(layers: Int) {
            keys = Array(repeating: nil, count: layers)
            values = Array(repeating: nil, count: layers)
        }
    }

    private func sinEmbedding(start: Int, count: Int) -> MLXArray {
        let half = Self.dim / 2
        var out = [Float](repeating: 0, count: count * Self.dim)
        for t in 0..<count {
            for j in 0..<half {
                let phase = Float(start + t) / powf(10_000, Float(j) / Float(half - 1))
                out[t * Self.dim + j] = cosf(phase)
                out[t * Self.dim + half + j] = sinf(phase)
            }
        }
        return MLXArray(out, [count, Self.dim])
    }

    private func layerNorm(_ x: MLXArray, _ g: MLXArray, _ b: MLXArray) -> MLXArray {
        let x32 = x.asType(.float32)
        let mean = x32.mean(axis: -1, keepDims: true)
        let centered = x32 - mean
        let variance = (centered * centered).mean(axis: -1, keepDims: true)
        let y = centered * rsqrt(variance + MLXArray(Float(1e-5))) * g.asType(.float32) + b.asType(.float32)
        return y.asType(.float16)
    }

    /// x: [T, 768]（fp16）→ 最後の位置の logits（fp32, [card]）
    private func step(_ x: MLXArray, cache: Cache) -> MLXArray {
        let t = x.dim(0), offset = cache.length
        var h = (x.asType(.float32) + sinEmbedding(start: offset, count: t)).asType(.float16)
        let scale = MLXArray(Float(1 / sqrt(Double(Self.headDim))))
        for l in 0..<Self.layers {
            let p = "L\(l)_"
            let n1 = layerNorm(h, w(p + "norm1_g"), w(p + "norm1_b"))
            let qkv = matmul(n1, w(p + "qkv")).reshaped([t, 3, Self.heads, Self.headDim])
            let q = qkv[0..., 0].transposed(1, 0, 2)                       // [H, t, 64]
            var k = qkv[0..., 1].transposed(1, 0, 2)
            var v = qkv[0..., 2].transposed(1, 0, 2)
            if let pk = cache.keys[l], let pv = cache.values[l] {
                k = concatenated([pk, k], axis: 1)
                v = concatenated([pv, v], axis: 1)
            }
            cache.keys[l] = k
            cache.values[l] = v
            var scores = matmul(q.asType(.float32), k.asType(.float32).transposed(0, 2, 1)) * scale   // [H, t, S]
            if t > 1 {
                // 下三角（先頭の条件部分も含めて因果的）
                let total = offset + t
                var mask = [Float](repeating: 0, count: t * total)
                for i in 0..<t { for j in (offset + i + 1)..<max(offset + i + 1, total) { mask[i * total + j] = -Float.infinity } }
                scores = scores + MLXArray(mask, [1, t, total])
            }
            let probs = softmax(scores, axis: -1)
            let attended = matmul(probs, v.asType(.float32)).transposed(1, 0, 2).reshaped([t, Self.dim]).asType(.float16)
            h = h + matmul(attended, w(p + "o"))
            let n2 = layerNorm(h, w(p + "norm2_g"), w(p + "norm2_b"))
            var f = matmul(n2, w(p + "f1")).asType(.float32)
            f = f * MLXArray(Float(0.5)) * (MLXArray(Float(1)) + erf(f * MLXArray(Float(1 / sqrt(2.0)))))
            h = h + matmul(f.asType(.float16), w(p + "f2"))
        }
        cache.length += t
        let last = layerNorm(h[(t - 1) ..< t], w("out_g"), w("out_b"))
        return matmul(last, w("head")).asType(.float32).reshaped([Self.card])
    }

    /// 5 秒の区切り 1 つをトークン列に変換する（EOS は含めない）
    /// - prompt: 前の区切りから鳴り続けている音の宣言（tie の手前まで）
    func transcribeSegment(_ audio: [Float], prompt: [Int] = [],
                           onToken: ((Int) -> Void)? = nil) throws -> [Int] {
        var segment = audio
        if segment.count < Self.segmentSamples {
            segment += [Float](repeating: 0, count: Self.segmentSamples - segment.count)
        }
        let cond = melCondition(segment).asType(.float16)                              // [501, 768]
        let ds = w("ds_emb")[1 ..< 2]                                                  // なし（空きの番号）
        let ig = w("ig_emb")[1 ..< 2]
        let start = [Self.card] + prompt
        let tokens = take(w("emb"), MLXArray(start.map(Int32.init)), axis: 0)
        let prefix = concatenated([cond, ds, ig, tokens], axis: 0)

        let cache = Cache(layers: Self.layers)
        var logits = step(prefix, cache: cache)
        eval(logits)
        var output = prompt
        for _ in 0..<Self.maxTokens {
            try Task.checkCancellation()
            let next = Int(argMax(logits, axis: -1).asType(.int32).item(Int32.self))
            if next == Self.eos { break }
            output.append(next)
            onToken?(next)
            logits = step(take(w("emb"), MLXArray([Int32(next)]), axis: 0), cache: cache)
            // 途中の KV キャッシュも確定させて、計算の履歴（グラフ）が伸び続けないようにする
            eval([logits] + cache.keys.compactMap { $0 } + cache.values.compactMap { $0 })
        }
        Memory.clearCache()
        return output
    }
}
