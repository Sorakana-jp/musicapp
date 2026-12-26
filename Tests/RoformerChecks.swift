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
        try checkLayers()
        for length in [62, 128, 129, 690, 801] { try checkAttention(length) }
    }

    private static func checkLayers() throws {
        let selected = YingKernels.checked()
        // 初期照合と違う形状で、時間軸・帯域軸・端数バッチを検査。
        for (batch, length) in [(2, 801), (3, 62)] {
            let data = (0..<(batch * length * 512)).map { Float($0 % 263 - 131) / 32 }
            let x = MLXArray(data, [batch, length, 512])
            let attended = x.reshaped([batch, length, 8, 64]).transposed(0, 2, 1, 3)
            let logits = x[0..., 0..., 0..<8]
            let old = attended * sigmoid(logits).transposed(0, 2, 1).expandedDimensions(axis: -1)
            let expected = old.transposed(0, 2, 1, 3).reshaped(x.shape)
            let gated = KaraokeRoformer.applyGates(attended, logits: logits)
            precondition(gated.asArray(Float.self) == expected.asArray(Float.self))
            if selected.normalization {
                let scale = MLXArray(Float(sqrt(512.0)))
                let gamma = MLXArray(Array(data.prefix(512)))
                let d = sqrt(sum(x * x, axis: -1, keepDims: true))
                let normalized = try withError { YingKernels.fusedNorm(x, d, gamma) }
                let ref = (x / d * scale * gamma).asType(.float16)
                precondition(normalized.asArray(Float.self) == ref.asArray(Float.self))
            }
            let f = x.asType(.float16)
            if selected.gelu {
                let actual = try withError { YingKernels.fusedGELU(f) }
                let ref = YingKernels.exactGELU(f.asType(.float32)).asType(.float16)
                precondition(actual.asArray(Float.self) == ref.asArray(Float.self))
            }
            if selected.hyperbolicTangent {
                let matrix = f.reshaped([batch * length, 512])
                let actual = try withError { YingKernels.fusedTanh(matrix) }
                let ref = tanh(matrix.asType(.float32)).asType(.float16)
                precondition(actual.asArray(Float.self) == ref.asArray(Float.self))
            }
        }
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

    private static func checkAttention(_ n: Int) throws {
        // 本番と同じ転置を通し、バッチ・ヘッドの混同やスケールの重複も検出する。
        let batch = n == 62 || n == 801 ? 2 : 1
        let heads = n == 62 ? 8 : batch
        let count = batch * n * 3 * heads * 64
        let data = (0..<count).map { Float(($0 * 37) % 257 - 128) / 128 }
        let qkv = MLXArray(data, [batch, n, 3, heads, 64]).transposed(2, 0, 3, 1, 4)
        let q = qkv[0], k = qkv[1], v = qkv[2]
        let scaled = q * MLXArray(Float(0.125))
        var peak = full([batch, heads, n, 1], values: MLXArray(-Float.infinity))
        var den = zeros([batch, heads, n, 1])
        var num = zeros([batch, heads, n, 64])
        for start in stride(from: 0, to: n, by: 128) {
            let range = start..<min(n, start + 128)
            let scores = matmul(scaled, k[0..., 0..., range].transposed(0, 1, 3, 2))
            let next = maximum(peak, scores.max(axis: -1, keepDims: true))
            let p = exp(scores - next)
            let scale = exp(peak - next)
            den = den * scale + p.sum(axis: -1, keepDims: true)
            num = num * scale + matmul(p, v[0..., 0..., range])
            peak = next
            if range.upperBound < n { eval(peak, den, num) }
        }
        let expected = (num / den).asArray(Float.self)
        let legacy = KaraokeRoformer.attention(q, keys: k, values: v, preferFused: false)
        precondition(legacy.asArray(Float.self) == expected)
        let selected = KaraokeRoformer.attention(q, keys: k, values: v)
        precondition(selected.shape == q.shape && selected.dtype == .float32)
        let actual = selected.asArray(Float.self)
        if Device.defaultDevice().deviceType == .gpu && KaraokeRoformer.useFusedAttention {
            // 旧経路へのフォールバックだけでテストが通らないよう、融合版も直接実行。
            let fused = try KaraokeRoformer.fusedAttention(q, keys: k, values: v)
            try withError { eval(fused) }
            precondition(actual == fused.asArray(Float.self))
        }
        // FP32 の加算順序が変わるので、融合版は絶対誤差で照合する。
        for i in expected.indices { precondition(abs(actual[i] - expected[i]) < 0.00005) }
    }
}
