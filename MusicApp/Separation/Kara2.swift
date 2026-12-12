import Accelerate
import Foundation
import MLX

/// UVR MDX-Net KARA 2（MIT）の Swift / MLX 移植。分離済みのボーカルをメインとハモリに分ける
///
/// - 入力：ボーカル（44.1kHz ステレオ）をピークで正規化し、STFT（n_fft 5120, hop 1024, 周期 Hann, 反射パディング）
///   の 0〜2047 番目の周波数（0〜2 番目は 0）を [左実, 左虚, 右実, 右虚] で並べたもの
/// - 出力：ハモリ（メイン以外）の複素スペクトル。メイン = ボーカル − 1.065 × ハモリ
/// - 重みは元の ONNX から書き出したもの。チャンネルを最後に置く並び（MLX 向け）で、元のモデルと結果が一致することを確認済み
final class Kara2: @unchecked Sendable {
    static let nFFT = 5120
    static let hop = 1024
    static let bins = 2048
    static let chunk = 256              // モデルに一度に入れるフレーム数（約6秒）
    static let context = 32             // 区切りの前後に余分に入れて捨てるフレーム数（継ぎ目対策）
    static let compensation: Float = 1.065

    enum Kara2Error: LocalizedError {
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
    private let dft: RealDFT
    private let window: [Float]

    static func load() throws -> Kara2 {
        guard let url = Bundle.main.url(forResource: "kara2", withExtension: "safetensors") else {
            throw Kara2Error.missingModel
        }
        let arrays = try loadArrays(url: url)
        for name in ["in_w", "out_w", "enc0_c0_w", "dec4_t1_w", "up4_w11"] where arrays[name] == nil {
            throw Kara2Error.invalidModel(name)
        }
        return try Kara2(weights: arrays)
    }

    private init(weights: [String: MLXArray]) throws {
        self.weights = weights
        dft = try RealDFT(length: Self.nFFT)
        window = (0..<Self.nFFT).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Self.nFFT))) }
    }

    // MARK: - 分離

    func separate(vocals: URL, lead leadURL: URL, backing backingURL: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws {
        var (left, right) = try StemIO.readStereo(vocals)
        let length = min(left.count, right.count)
        left.removeLast(left.count - length)
        right.removeLast(right.count - length)

        var peak: Float = 0
        for channel in [left, right] {
            var m: Float = 0
            vDSP_maxmgv(channel, 1, &m, vDSP_Length(channel.count))
            peak = max(peak, m)
        }
        guard peak > 1e-6, length > 0 else {
            try StemIO.writeStereo(left: left, right: right, to: leadURL)
            try StemIO.writeStereo(left: [Float](repeating: 0, count: length),
                                   right: [Float](repeating: 0, count: length), to: backingURL)
            return
        }

        let n = Self.nFFT, hop = Self.hop, bins = Self.bins, chunk = Self.chunk, context = Self.context
        let pad = n / 2
        let frames = 1 + length / hop
        let total = length + 2 * pad + n
        var accumulated = [[Float]](repeating: [Float](repeating: 0, count: total), count: 2)
        var windowSum = [Float](repeating: 0, count: total)

        do {
            let padded = [reflectPadded(left, pad: pad, scale: 1 / peak, total: total),
                          reflectPadded(right, pad: pad, scale: 1 / peak, total: total)]
            let keep = chunk - 2 * context
            let chunkCount = max(1, (frames + keep - 1) / keep)
            var input = [Float](repeating: 0, count: chunk * bins * 4)
            var frame = [Float](repeating: 0, count: n)
            var re = [Float](repeating: 0, count: n / 2 + 1), im = re
            var start = -context
            var done = 0

            while start + context < frames {
                try Task.checkCancellation()

                // 1. この区切りの STFT
                vDSP_vclr(&input, 1, vDSP_Length(input.count))
                for t in 0..<chunk {
                    let index = start + t
                    guard index >= 0 && index < frames else { continue }
                    for c in 0..<2 {
                        padded[c].withUnsafeBufferPointer { p in
                            vDSP_vmul(p.baseAddress! + index * hop, 1, window, 1, &frame, 1, vDSP_Length(n))
                        }
                        dft.forward(frame, re: &re, im: &im)
                        let base = t * bins * 4 + 2 * c
                        for f in 3..<bins {
                            input[base + f * 4] = re[f]
                            input[base + f * 4 + 1] = im[f]
                        }
                    }
                }

                // 2. モデル（GPU）
                let output = forward(MLXArray(input, [1, chunk, bins, 4]))
                eval(output)
                let values = output.asArray(Float.self)

                // 3. 前後の余白を捨てて逆 STFT・重ね合わせ
                for t in context..<(chunk - context) {
                    let index = start + t
                    guard index >= 0 && index < frames else { continue }
                    let offset = index * hop
                    for c in 0..<2 {
                        for f in 0..<re.count {
                            if f < bins {
                                re[f] = values[(t * bins + f) * 4 + 2 * c]
                                im[f] = values[(t * bins + f) * 4 + 2 * c + 1]
                            } else {
                                re[f] = 0
                                im[f] = 0
                            }
                        }
                        dft.inverse(re: re, im: im, into: &frame)
                        accumulated[c].withUnsafeMutableBufferPointer { acc in
                            vDSP_vma(frame, 1, window, 1, acc.baseAddress! + offset, 1,
                                     acc.baseAddress! + offset, 1, vDSP_Length(n))
                        }
                    }
                    windowSum.withUnsafeMutableBufferPointer { w in
                        vDSP_vma(window, 1, window, 1, w.baseAddress! + offset, 1, w.baseAddress! + offset, 1, vDSP_Length(n))
                    }
                }
                Memory.clearCache()
                start += keep
                done += 1
                progress(min(1, Double(done) / Double(chunkCount)))
            }
        }

        // 4. 窓の重なりで割り、元の音量に戻す。メイン = ボーカル − 1.065 × ハモリ
        for i in 0..<length {
            let w = max(windowSum[i + pad], 1e-8)
            let backL = accumulated[0][i + pad] / w * peak
            let backR = accumulated[1][i + pad] / w * peak
            accumulated[0][i] = backL
            accumulated[1][i] = backR
            left[i] -= Self.compensation * backL
            right[i] -= Self.compensation * backR
        }
        accumulated[0].removeLast(total - length)
        accumulated[1].removeLast(total - length)
        try StemIO.writeStereo(left: left, right: right, to: leadURL)
        try StemIO.writeStereo(left: accumulated[0], right: accumulated[1], to: backingURL)
    }

    /// numpy の reflect と同じ反射パディング（端の値は繰り返さない）
    private func reflectPadded(_ x: [Float], pad: Int, scale: Float, total: Int) -> [Float] {
        var out = [Float](repeating: 0, count: total)
        let count = x.count
        for i in 0..<(count + 2 * pad) {
            var j = i - pad
            if count > 1 {
                let period = 2 * (count - 1)
                j = ((j % period) + period) % period
                if j >= count { j = period - j }
            } else {
                j = 0
            }
            out[i] = x[j] * scale
        }
        return out
    }

    // MARK: - ネットワーク（チャンネルを最後に置く並び [1, 時間, 周波数, チャンネル]）

    private func w(_ name: String) -> MLXArray {
        guard let value = weights[name] else { fatalError("kara2: missing weight \(name)") }
        return value
    }

    private func relu(_ x: MLXArray) -> MLXArray { maximum(x, MLXArray(Float(0))) }

    /// 周波数方向を 1/8 に絞って戻す層（TDF）
    private func tdf(_ x: MLXArray, _ prefix: String) -> MLXArray {
        var h = relu(matmul(w(prefix + "_t0_w"), x) * w(prefix + "_t0_s") + w(prefix + "_t0_t"))
        h = relu(matmul(w(prefix + "_t1_w"), h) * w(prefix + "_t1_s") + w(prefix + "_t1_t"))
        return x + h
    }

    private func forward(_ x: MLXArray) -> MLXArray {
        var h = relu(matmul(x, w("in_w")) + w("in_b"))
        var skips: [MLXArray] = []
        for level in 0..<6 {
            for j in 0..<3 {
                h = relu(conv2d(h, w("enc\(level)_c\(j)_w"), stride: 1, padding: 1) + w("enc\(level)_c\(j)_b"))
            }
            h = tdf(h, "enc\(level)")
            if level < 5 {
                skips.append(h)
                h = relu(conv2d(h, w("down\(level)_w"), stride: 2, padding: 0) + w("down\(level)_b"))
            }
        }
        for u in 0..<5 {
            // 2×2・ストライド2 の転置畳み込み（4つの行列積を並べ直す）
            let t = h.dim(1), f = h.dim(2)
            let y00 = matmul(h, w("up\(u)_w00")), y01 = matmul(h, w("up\(u)_w01"))
            let y10 = matmul(h, w("up\(u)_w10")), y11 = matmul(h, w("up\(u)_w11"))
            let row0 = stacked([y00, y01], axis: 3)
            let row1 = stacked([y10, y11], axis: 3)
            h = stacked([row0, row1], axis: 2).reshaped([1, t * 2, f * 2, -1]) + w("up\(u)_b")
            h = relu(h * w("up\(u)_bn_s") + w("up\(u)_bn_t")) * skips[4 - u]
            for j in 0..<3 {
                h = relu(conv2d(h, w("dec\(u)_c\(j)_w"), stride: 1, padding: 1) + w("dec\(u)_c\(j)_b"))
            }
            h = tdf(h, "dec\(u)")
        }
        return matmul(h, w("out_w")) + w("out_b")
    }
}

/// 実数の DFT（長さ 5120 など 2のべき乗でない長さに対応）。numpy の rfft / irfft と同じ値になるよう倍率を起動時に合わせる
final class RealDFT: @unchecked Sendable {
    enum DFTError: Error { case setupFailed }

    let length: Int
    private let forwardSetup: vDSP_DFT_Setup
    private let inverseSetup: vDSP_DFT_Setup
    private var forwardScale: Float = 0.5
    private var inverseScale: Float = 1
    private var evenIn: [Float], oddIn: [Float], evenOut: [Float], oddOut: [Float]

    init(length: Int) throws {
        guard let f = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(length), .FORWARD),
              let i = vDSP_DFT_zrop_CreateSetup(f, vDSP_Length(length), .INVERSE) else {
            throw DFTError.setupFailed
        }
        self.length = length
        forwardSetup = f
        inverseSetup = i
        let half = length / 2
        evenIn = [Float](repeating: 0, count: half)
        oddIn = evenIn
        evenOut = evenIn
        oddOut = evenIn
        calibrate()
    }

    deinit {
        vDSP_DFT_DestroySetup(forwardSetup)
        vDSP_DFT_DestroySetup(inverseSetup)
    }

    /// x（長さ length）→ 周波数 0〜length/2 の実部・虚部（numpy の rfft と同じ）
    func forward(_ x: [Float], re: inout [Float], im: inout [Float]) {
        let half = length / 2
        for j in 0..<half {
            evenIn[j] = x[2 * j]
            oddIn[j] = x[2 * j + 1]
        }
        vDSP_DFT_Execute(forwardSetup, evenIn, oddIn, &evenOut, &oddOut)
        re[0] = evenOut[0] * forwardScale
        im[0] = 0
        re[half] = oddOut[0] * forwardScale
        im[half] = 0
        for k in 1..<half {
            re[k] = evenOut[k] * forwardScale
            im[k] = oddOut[k] * forwardScale
        }
    }

    /// 周波数 0〜length/2 → 時間信号（numpy の irfft と同じ）
    func inverse(re: [Float], im: [Float], into x: inout [Float]) {
        let half = length / 2
        evenIn[0] = re[0]
        oddIn[0] = re[half]
        for k in 1..<half {
            evenIn[k] = re[k]
            oddIn[k] = im[k]
        }
        vDSP_DFT_Execute(inverseSetup, evenIn, oddIn, &evenOut, &oddOut)
        for j in 0..<half {
            x[2 * j] = evenOut[j] * inverseScale
            x[2 * j + 1] = oddOut[j] * inverseScale
        }
    }

    /// vDSP の倍率の決まりに頼らず、既知の信号で実際の倍率を測って合わせる
    private func calibrate() {
        let n = length
        var re = [Float](repeating: 0, count: n / 2 + 1), im = re
        // 1. 順変換：cos(2π·10·t/n) の 10 番目は numpy では n/2
        forwardScale = 1
        let cosine = (0..<n).map { Float(cos(2 * Double.pi * 10 * Double($0) / Double(n))) }
        forward(cosine, re: &re, im: &im)
        let magnitude = sqrtf(re[10] * re[10] + im[10] * im[10])
        forwardScale = magnitude > 0 ? Float(n / 2) / magnitude : 0.5
        // 2. 逆変換：順変換→逆変換で元に戻る倍率
        inverseScale = 1
        let test = (0..<n).map { Float(sin(2 * Double.pi * 37 * Double($0) / Double(n)) + 0.5 * cos(2 * Double.pi * 211 * Double($0) / Double(n))) }
        forward(test, re: &re, im: &im)
        var back = [Float](repeating: 0, count: n)
        inverse(re: re, im: im, into: &back)
        var dotXY: Float = 0, dotYY: Float = 0
        vDSP_dotpr(test, 1, back, 1, &dotXY, vDSP_Length(n))
        vDSP_dotpr(back, 1, back, 1, &dotYY, vDSP_Length(n))
        inverseScale = dotYY > 0 ? dotXY / dotYY : 1 / Float(n)
    }
}
