import Accelerate
import Foundation

/// AI によるキー推定（drone-v2 / K10 構成, MIT ライセンス, 約11万パラメータ）
/// 入力: 22.05kHz モノラル → 定Q変換（24bin/oct, C1 から 8 オクターブ, hop 4096, log1p）
/// 出力: 24 キー（index = 主音 * 2 + 短調なら1）
enum KeyCNN {
    private static let sampleRate = 22_050.0
    private static let hop = 4096
    private static let binsPerOctave = 24
    private static let coreBins = 192
    private static let firstBin = 8                                   // 4半音下からの余白をとばす
    private static let fmin = 32.703195662574829 * pow(2, -4.0 / 12)   // C1 の4半音下
    private static let maxFrames = 1600                               // 約5分（それ以上は中央部分を使う）

    enum KeyCNNError: Error { case missingModel, invalidModel, tooShort }

    /// - Parameter samples: 22.05kHz モノラル
    static func estimate(_ samples: [Float]) throws -> (key: MusicalKey, confidence: Double) {
        let weights = try Weights.shared()
        var (features, frames) = cqt(samples)
        guard frames >= 8 else { throw KeyCNNError.tooShort }
        if frames > maxFrames {
            let start = (frames - maxFrames) / 2
            var cropped = [Float](repeating: 0, count: coreBins * maxFrames)
            for b in 0..<coreBins {
                for t in 0..<maxFrames { cropped[b * maxFrames + t] = features[b * frames + start + t] }
            }
            features = cropped
            frames = maxFrames
        }
        let logits = forward(features, height: coreBins, width: frames, weights: weights)
        let best = logits.indices.max { logits[$0] < logits[$1] }!
        let maxLogit = logits[best]
        let exps = logits.map { exp(Double($0 - maxLogit)) }
        let confidence = exps[best] / exps.reduce(0, +)
        return (MusicalKey(tonic: best / 2, isMinor: best % 2 == 1), confidence)
    }

    // MARK: - 定Q変換（librosa.cqt と同じ窓長・正規化）

    private struct Kernel {
        let real: [Float]
        let imag: [Float]
        let offset: Int     // 窓の中心からの開始位置
        let scale: Float
    }

    private static let kernels: [Kernel] = {
        let alpha = (pow(2, 2.0 / Double(binsPerOctave)) - 1) / (pow(2, 2.0 / Double(binsPerOctave)) + 1)
        let q = 1 / alpha
        return (0..<coreBins).map { i in
            let f = fmin * pow(2, Double(i + firstBin) / Double(binsPerOctave))
            let length = q * sampleRate / f
            let n = Int(ceil(length))
            var real = [Float](repeating: 0, count: n), imag = real
            var windowSum = 0.0
            let start = -(n / 2)
            for k in 0..<n {
                let w = 0.5 - 0.5 * cos(2 * Double.pi * Double(k) / Double(n))
                let phase = -2 * Double.pi * f * Double(start + k) / sampleRate
                real[k] = Float(w * cos(phase))
                imag[k] = Float(w * sin(phase))
                windowSum += w
            }
            return Kernel(real: real, imag: imag, offset: start, scale: Float(sqrt(length) / windowSum))
        }
    }()

    /// 戻り値: [bin * frames + t] の log1p 振幅
    private static func cqt(_ samples: [Float]) -> ([Float], Int) {
        let frames = 1 + samples.count / hop
        let pad = kernels.map { $0.real.count }.max()! + 2
        var padded = [Float](repeating: 0, count: samples.count + 2 * pad)
        padded.replaceSubrange(pad..<(pad + samples.count), with: samples)
        var out = [Float](repeating: 0, count: coreBins * frames)

        padded.withUnsafeBufferPointer { y in
            DispatchQueue.concurrentPerform(iterations: coreBins) { b in
                let kernel = kernels[b]
                let n = vDSP_Length(kernel.real.count)
                var row = [Float](repeating: 0, count: frames)
                kernel.real.withUnsafeBufferPointer { kr in
                    kernel.imag.withUnsafeBufferPointer { ki in
                        for t in 0..<frames {
                            let start = t * hop + pad + kernel.offset
                            var re: Float = 0, im: Float = 0
                            vDSP_dotpr(y.baseAddress! + start, 1, kr.baseAddress!, 1, &re, n)
                            vDSP_dotpr(y.baseAddress! + start, 1, ki.baseAddress!, 1, &im, n)
                            row[t] = log1pf(kernel.scale * sqrtf(re * re + im * im))
                        }
                    }
                }
                row.withUnsafeBufferPointer { r in
                    out.withUnsafeMutableBufferPointer { o in
                        (o.baseAddress! + b * frames).update(from: r.baseAddress!, count: frames)
                    }
                }
            }
        }
        return (out, frames)
    }

    // MARK: - ネットワーク

    /// 3ブロック × (3x3 conv → BN → ELU) × 2 → 2x2 max pool、時間方向平均、全結合
    private static func forward(_ input: [Float], height: Int, width: Int, weights: Weights) -> [Float] {
        var x = input, c = 1, h = height, w = width
        for block in Weights.blocks {
            x = convBNELU(x, c: c, h: h, w: w, layer: block.0, weights: weights); c = block.0.outChannels
            x = convBNELU(x, c: c, h: h, w: w, layer: block.1, weights: weights)
            (x, h, w) = maxPool(x, c: c, h: h, w: w)
        }
        // 時間方向だけ平均（周波数の位置＝主音の情報を残す）→ (c, h) を平坦化
        var pooled = [Float](repeating: 0, count: c * h)
        for ch in 0..<c {
            for row in 0..<h {
                var mean: Float = 0
                x.withUnsafeBufferPointer { vDSP_meanv($0.baseAddress! + (ch * h + row) * w, 1, &mean, vDSP_Length(w)) }
                pooled[ch * h + row] = mean
            }
        }
        var logits = weights.headBias
        cblas_sgemv(CblasRowMajor, CblasNoTrans, 24, Int32(c * h), 1, weights.headWeight, Int32(c * h),
                    pooled, 1, 1, &logits, 1)
        return logits
    }

    private static func convBNELU(_ x: [Float], c: Int, h: Int, w: Int,
                                  layer: Weights.Layer, weights: Weights) -> [Float] {
        let cout = layer.outChannels
        let hw = h * w
        let kernel = weights.tensors[layer.conv]!          // [cout, c, 3, 3]
        var out = [Float](repeating: 0, count: cout * hw)
        var shifted = [Float](repeating: 0, count: c * hw)
        var slice = [Float](repeating: 0, count: cout * c)

        for ky in 0..<3 {
            for kx in 0..<3 {
                // 入力をずらしたコピー（はみ出しは0）
                for ch in 0..<c {
                    for row in 0..<h {
                        let sy = row + ky - 1
                        let dst = ch * hw + row * w
                        guard sy >= 0 && sy < h else {
                            for col in 0..<w { shifted[dst + col] = 0 }
                            continue
                        }
                        let src = ch * hw + sy * w
                        for col in 0..<w {
                            let sx = col + kx - 1
                            shifted[dst + col] = (sx >= 0 && sx < w) ? x[src + sx] : 0
                        }
                    }
                }
                for o in 0..<cout {
                    for i in 0..<c { slice[o * c + i] = kernel[((o * c + i) * 3 + ky) * 3 + kx] }
                }
                cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(cout), Int32(hw), Int32(c),
                            1, slice, Int32(c), shifted, Int32(hw), 1, &out, Int32(hw))
            }
        }

        let bias = weights.tensors[layer.conv.replacingOccurrences(of: ".weight", with: ".bias")]!
        let gamma = weights.tensors["\(layer.bn).weight"]!, beta = weights.tensors["\(layer.bn).bias"]!
        let mean = weights.tensors["\(layer.bn).running_mean"]!, variance = weights.tensors["\(layer.bn).running_var"]!
        out.withUnsafeMutableBufferPointer { p in
            for o in 0..<cout {
                let inv = gamma[o] / sqrtf(variance[o] + 1e-5)
                let shift = (bias[o] - mean[o]) * inv + beta[o]
                let base = p.baseAddress! + o * hw
                for i in 0..<hw {
                    let v = base[i] * inv + shift
                    base[i] = v > 0 ? v : expf(v) - 1     // ELU
                }
            }
        }
        return out
    }

    private static func maxPool(_ x: [Float], c: Int, h: Int, w: Int) -> ([Float], Int, Int) {
        let h2 = h / 2, w2 = w / 2
        var out = [Float](repeating: 0, count: c * h2 * w2)
        for ch in 0..<c {
            for row in 0..<h2 {
                for col in 0..<w2 {
                    let a = (ch * h + row * 2) * w + col * 2
                    out[(ch * h2 + row) * w2 + col] = max(max(x[a], x[a + 1]), max(x[a + w], x[a + w + 1]))
                }
            }
        }
        return (out, h2, w2)
    }

    // MARK: - 重み（drone-v2.safetensors）

    private final class Weights: @unchecked Sendable {
        struct Layer {
            let conv: String
            let bn: String
            let outChannels: Int
        }

        static let blocks: [(Layer, Layer)] = [
            (Layer(conv: "net.0.weight", bn: "net.1", outChannels: 16), Layer(conv: "net.3.weight", bn: "net.4", outChannels: 16)),
            (Layer(conv: "net.7.weight", bn: "net.8", outChannels: 32), Layer(conv: "net.10.weight", bn: "net.11", outChannels: 32)),
            (Layer(conv: "net.14.weight", bn: "net.15", outChannels: 64), Layer(conv: "net.17.weight", bn: "net.18", outChannels: 64)),
        ]

        let tensors: [String: [Float]]
        var headWeight: [Float] { tensors["head.weight"]! }
        var headBias: [Float] { tensors["head.bias"]! }

        private static let lock = NSLock()
        private static var cached: Weights?

        static func shared() throws -> Weights {
            lock.lock(); defer { lock.unlock() }
            if let cached { return cached }
            guard let url = Bundle.main.url(forResource: "drone-v2", withExtension: "safetensors") else {
                throw KeyCNNError.missingModel
            }
            let loaded = try Weights(url: url)
            cached = loaded
            return loaded
        }

        private init(url: URL) throws {
            let data = try Data(contentsOf: url)
            guard data.count > 8 else { throw KeyCNNError.invalidModel }
            let headerLength = data.prefix(8).withUnsafeBytes { Int($0.loadUnaligned(as: UInt64.self).littleEndian) }
            guard 8 + headerLength <= data.count,
                  let header = try JSONSerialization.jsonObject(with: data.subdata(in: 8..<(8 + headerLength))) as? [String: Any]
            else { throw KeyCNNError.invalidModel }
            let base = 8 + headerLength
            var tensors: [String: [Float]] = [:]
            for (name, value) in header where name != "__metadata__" {
                guard let info = value as? [String: Any], info["dtype"] as? String == "F32",
                      let offsets = info["data_offsets"] as? [Int], offsets.count == 2 else { continue }
                let range = (base + offsets[0])..<(base + offsets[1])
                tensors[name] = data.subdata(in: range).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            }
            guard tensors["head.weight"]?.count == 24 * 1536 else { throw KeyCNNError.invalidModel }
            self.tensors = tensors
        }
    }
}
