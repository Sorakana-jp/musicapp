// アプリと同じモジュールで、他の分離処理が止まっているときに実行する。
import Accelerate
import Foundation
import MLX

enum RoformerChecks {
    static func run() throws {
        precondition(HarmonyQuality(rawValue: "fast") == .fast)
        precondition(HarmonyQuality(rawValue: "accurate") == .accurate)
        precondition(HarmonyQuality.current != .fast && HarmonyQuality.current != .accurate)
        precondition(YingWeights.bands.count == 62 && YingWeights.bands.reduce(0, +) == 1025)
        precondition(1 + KaraokeRoformer.chunk / KaraokeRoformer.hop == 801)
        checkFrames()
        try checkDFT()
        defer { Memory.clearCache() }
        checkRotation()
        for length in [62, 128, 129, 690, 801] { checkAttention(length) }
    }

    private static func checkFrames() {
        let n = KaraokeRoformer.nFFT
        let samples = (0..<KaraokeRoformer.chunk).map { Float(($0 % 97) - 48) / 64 }
        let window = (0..<n).map { Float($0 + 1) / Float(n) }
        let period = 2 * (samples.count - 1)
        var frame = [Float](repeating: 0, count: n)
        for offset in stride(from: 0, through: samples.count, by: KaraokeRoformer.hop) {
            let start = offset - n / 2
            KaraokeRoformer.windowFrame(samples, start: start, window: window, into: &frame)
            for i in 0..<n {
                let j = ((start + i) % period + period) % period
                let source = j < samples.count ? j : period - j
                precondition(frame[i] == samples[source] * window[i])
            }
        }
    }

    private static func checkDFT() throws {
        let n = KaraokeRoformer.nFFT
        let fft = try RealDFT(length: n)
        var re = [Float](repeating: 0, count: n / 2 + 1), im = re
        var back = [Float](repeating: 0, count: n)
        // 奇数位置のインパルスと直流・ナイキスト成分で、偶奇の取り違えも検出する。
        var x = (0..<n).map { $0.isMultiple(of: 2) ? Float(0.375) : Float(0.125) }
        x[1] += 0.5
        fft.forward(x, re: &re, im: &im)
        precondition(abs(re[0] - (0.25 * Float(n) + 0.5)) < 0.001)
        precondition(abs(re[n / 2] - (0.125 * Float(n) - 0.5)) < 0.001)
        precondition(abs(im[n / 4] + 0.5) < 0.001)
        fft.inverse(re: re, im: im, into: &back)
        for i in x.indices { precondition(abs(x[i] - back[i]) < 0.00001) }
    }

    private static func checkRotation() {
        let freqs = (0..<32).map { Float($0 + 1) / 32 }
        let (c, signedSin) = KaraokeRoformer.rotaryTables(62, freqs: freqs)
        let x = (0..<(62 * 64)).map { Float($0 % 29 - 14) / 16 }
        let rotated = KaraokeRoformer.rope(MLXArray(x, [1, 1, 62, 64]), c, signedSin)
        let actual = rotated.asArray(Float.self)
        for i in stride(from: 0, to: x.count, by: 2) {
            let angle = Float(i / 64) * freqs[(i % 64) / 2]
            let a = x[i] * cosf(angle) - x[i + 1] * sinf(angle)
            let b = x[i + 1] * cosf(angle) + x[i] * sinf(angle)
            precondition(abs(actual[i] - a) < 0.000001 && abs(actual[i + 1] - b) < 0.000001)
        }
    }

    private static func checkAttention(_ n: Int) {
        // 本番と同じキー数で旧計算と比較。メモリを抑えるため1ヘッドに限定する。
        func input(_ salt: Int) -> MLXArray {
            let data = (0..<(n * 64)).map { Float(($0 * salt) % 101 - 50) / 64 }
            return MLXArray(data, [1, 1, n, 64])
        }
        let q = input(13), k = input(17), v = input(23)
        let actual = KaraokeRoformer.attention(q, keys: k, values: v).asArray(Float.self)
        var peak = full([1, 1, n, 1], values: MLXArray(-Float.infinity))
        var den = zeros([1, 1, n, 1])
        var num = zeros([1, 1, n, 64])
        for start in stride(from: 0, to: n, by: 128) {
            let range = start..<min(n, start + 128)
            let scores = matmul(q, k[0..., 0..., range].transposed(0, 1, 3, 2))
            let next = maximum(peak, scores.max(axis: -1, keepDims: true))
            let p = exp(scores - next)
            let scale = exp(peak - next)
            den = den * scale + p.sum(axis: -1, keepDims: true)
            num = num * scale + matmul(p, v[0..., 0..., range])
            peak = next
            if range.upperBound < n { eval(peak, den, num) }
        }
        precondition(actual == (num / den).asArray(Float.self))
    }
}
