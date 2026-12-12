import Accelerate
import AVFoundation

/// SwiftF0（lars76/swift-f0, MIT）の Swift 移植。16kHz モノラルから 16ms ごとの音高と「声らしさ」の信頼度を出す
/// 元の ONNX モデルと同じ計算（3種類の窓長のスペクトログラム → 畳み込み20層 → 95段階の音高）
enum SwiftF0 {
    static let sampleRate = 16_000.0
    static let hop = 256
    static var frameSeconds: Double { Double(hop) / sampleRate }

    struct Result {
        let pitchHz: [Float]
        let confidence: [Float]     // 0.5 以上で有声
        let loudnessDB: [Float]     // 前後 32ms の音量
    }

    enum SwiftF0Error: Error { case missingModel, invalidModel }

    static func detect(_ audio: [Float]) throws -> Result {
        let weights = try Weights.shared()
        let n = max(1, audio.count / hop)

        // 1. スペクトログラム（3チャンネル × 128 帯域 × n フレーム）
        var x = [Float](repeating: 0, count: 3 * 128 * n)
        for (channel, size) in [1024, 2048, 512].enumerated() {
            spectrogram(audio, size: size, window: weights["win\(size)"], filterbank: weights["fb\(size)"],
                        frames: n, into: &x, offset: channel * 128 * n)
        }

        // 2. ネットワーク（元の実装と同じく 1875 フレームずつ、前後に余白をつけて計算）
        var pitch = [Float](repeating: 0, count: n), confidence = pitch
        let windowFrames = 1875, left = 11, right = 10
        var start = 0
        while start < n {
            let end = min(start + windowFrames, n)
            let lo = max(0, start - left), hi = min(n, end + right)
            let width = hi - lo
            var part = [Float](repeating: 0, count: 3 * 128 * width)
            for row in 0..<(3 * 128) {
                for t in 0..<width { part[row * width + t] = x[row * n + lo + t] }
            }
            let (p, c) = network(part, width: width, weights: weights)
            for t in start..<end {
                pitch[t] = p[t - lo]
                confidence[t] = c[t - lo]
            }
            start = end
        }

        // 3. 無音は無声扱い・音量
        var loudness = [Float](repeating: -140, count: n)
        var previousPower = 0.0
        for t in 0..<n {
            let s = t * hop, e = min(audio.count, s + hop)
            var peak: Float = 0
            var power = 0.0
            if s < e {
                for i in s..<e {
                    peak = max(peak, abs(audio[i]))
                    power += Double(audio[i] * audio[i])
                }
            }
            if peak < 1e-3 { confidence[t] = 0 }
            loudness[t] = Float(20 * log10(max(sqrt((previousPower + power) / 512), 1e-7)))
            previousPower = power
        }
        return Result(pitchHz: pitch, confidence: confidence, loudnessDB: loudness)
    }

    // MARK: - スペクトログラム

    private static func spectrogram(_ audio: [Float], size: Int, window: [Float], filterbank: [Float],
                                    frames n: Int, into x: inout [Float], offset: Int) {
        let length = max(audio.count, hop)
        let remainder = ((length + hop - 1) / hop) * hop - length
        var padded = [Float](repeating: 0, count: size / 2 + length + remainder + size / 2)
        padded.replaceSubrange((size / 2)..<(size / 2 + audio.count), with: audio)

        let half = size / 2
        let bins = half + 1
        let log2n = vDSP_Length(log2(Double(size)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return }
        defer { vDSP_destroy_fftsetup(setup) }

        let chunk = 256
        var magnitudes = [Float](repeating: 0, count: chunk * bins)
        var bands = [Float](repeating: 0, count: chunk * 128)
        var frame = [Float](repeating: 0, count: size)
        var real = [Float](repeating: 0, count: half), imag = real

        var t0 = 0
        while t0 < n {
            let m = min(chunk, n - t0)
            for j in 0..<m {
                let s = (t0 + j) * hop
                padded.withUnsafeBufferPointer { p in
                    vDSP_vmul(p.baseAddress! + s, 1, window, 1, &frame, 1, vDSP_Length(size))
                }
                real.withUnsafeMutableBufferPointer { rp in
                    imag.withUnsafeMutableBufferPointer { ip in
                        var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                        frame.withUnsafeBufferPointer { fp in
                            fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                                vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                            }
                        }
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    }
                }
                // vDSP の実数 FFT は2倍で返るので半分にする
                let base = j * bins
                magnitudes[base] = abs(real[0]) * 0.5
                magnitudes[base + half] = abs(imag[0]) * 0.5
                for k in 1..<half { magnitudes[base + k] = 0.5 * sqrtf(real[k] * real[k] + imag[k] * imag[k]) }
            }
            cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(m), 128, Int32(bins),
                        1, magnitudes, Int32(bins), filterbank, 128, 0, &bands, 128)
            for j in 0..<m {
                for b in 0..<128 { x[offset + b * n + t0 + j] = logf(bands[j * 128 + b] + 1e-8) }
            }
            t0 += m
        }
    }

    // MARK: - ネットワーク

    private struct ConvSpec {
        let weight: String
        let bias: String
        let out: Int
        let kernel: (Int, Int)
        let pad: (Int, Int, Int, Int)       // 上, 左, 下, 右
        let dilation: (Int, Int)
    }

    private static func spec(_ w: String, _ b: String, _ out: Int, _ k: (Int, Int),
                             _ pad: (Int, Int, Int, Int), _ dil: (Int, Int) = (1, 1)) -> ConvSpec {
        ConvSpec(weight: w, bias: b, out: out, kernel: k, pad: pad, dilation: dil)
    }

    private static let stem = spec("v353", "v354", 12, (3, 3), (1, 1, 1, 1))
    private static let residual: [(ConvSpec, ConvSpec)] = [
        (spec("v357", "v358", 12, (7, 3), (3, 1, 3, 1)), spec("v361", "v362", 12, (7, 3), (3, 1, 3, 1))),
        (spec("v366", "v367", 12, (7, 1), (51, 0, 51, 0), (17, 1)), spec("v370", "v371", 12, (7, 1), (51, 0, 51, 0), (17, 1))),
        (spec("v375", "v376", 12, (5, 1), (54, 0, 54, 0), (27, 1)), spec("v379", "v380", 12, (5, 1), (54, 0, 54, 0), (27, 1))),
        (spec("v384", "v385", 12, (3, 1), (40, 0, 40, 0), (40, 1)), spec("v388", "v389", 12, (3, 1), (40, 0, 40, 0), (40, 1))),
        (spec("v393", "v394", 12, (3, 1), (48, 0, 48, 0), (48, 1)), spec("v397", "v398", 12, (3, 1), (48, 0, 48, 0), (48, 1))),
        (spec("v402", "v403", 12, (7, 3), (6, 1, 6, 1), (2, 1)), spec("v406", "v407", 12, (7, 3), (6, 1, 6, 1), (2, 1))),
    ]
    private static let reduce = spec("v413", "v414", 4, (3, 3), (1, 1, 0, 1))
    private static let pitchHead = spec("v425", "v426", 1, (1, 1), (0, 0, 0, 0))
    private static let voicing = spec("v417", "v418", 4, (5, 1), (2, 0, 2, 0))
    private static let voicingTemporal = spec("v430", "v431", 16, (1, 3), (0, 1, 0, 1))
    private static let voicingOut = spec("v434", "v435", 1, (1, 1), (0, 0, 0, 0))

    private static func network(_ x: [Float], width w: Int, weights: Weights) -> ([Float], [Float]) {
        // スペクトログラム全体の平均（信頼度の入力）
        var meanAll = [Float](repeating: 0, count: w)
        for row in 0..<(3 * 128) {
            for t in 0..<w { meanAll[t] += x[row * w + t] }
        }
        for t in 0..<w { meanAll[t] /= 384 }

        var h = relu(conv(x, channels: 3, height: 128, width: w, spec: stem, weights: weights).0)
        for (a, b) in residual {
            let t = relu(conv(h, channels: 12, height: 128, width: w, spec: a, weights: weights).0)
            var y = conv(t, channels: 12, height: 128, width: w, spec: b, weights: weights).0
            vDSP_vadd(h, 1, y, 1, &y, 1, vDSP_Length(y.count))
            h = relu(y)
        }

        // 下側 96 帯域
        var top = [Float](repeating: 0, count: 12 * 96 * w)
        for ch in 0..<12 {
            for i in 0..<(96 * w) { top[ch * 96 * w + i] = h[ch * 128 * w + i] }
        }
        let (h4, freq, _) = conv(top, channels: 12, height: 96, width: w, spec: reduce, weights: weights)
        let features = relu(h4)                                                     // 4 × 95 × w
        let logits = conv(features, channels: 4, height: freq, width: w, spec: pitchHead, weights: weights).0
        let g = conv(features, channels: 4, height: freq, width: w, spec: voicing, weights: weights).0

        var voicingInput = [Float](repeating: 0, count: 5 * w)
        for ch in 0..<4 {
            for t in 0..<w {
                var m = -Float.infinity
                for f in 0..<freq { m = max(m, g[(ch * freq + f) * w + t]) }
                voicingInput[ch * w + t] = m
            }
        }
        for t in 0..<w { voicingInput[4 * w + t] = meanAll[t] }
        let hidden = relu(conv(voicingInput, channels: 5, height: 1, width: w, spec: voicingTemporal, weights: weights).0)
        let raw = conv(hidden, channels: 16, height: 1, width: w, spec: voicingOut, weights: weights).0
        let confidence = raw.map { 1 / (1 + expf(-$0)) }

        // 音高：最大の段とその両隣をソフトマックスで重み付け
        let logHz = weights["logHz"]
        var pitch = [Float](repeating: 0, count: w)
        for t in 0..<w {
            var best = 0
            var bestValue = -Float.infinity
            for k in 0..<freq where logits[k * w + t] > bestValue {
                bestValue = logits[k * w + t]
                best = k
            }
            var numerator = 0.0, denominator = 0.0
            for d in -1...1 {
                let k = best + d
                guard k >= 0 && k < freq else { continue }
                let e = exp(Double(logits[k * w + t] - bestValue))
                numerator += e * Double(logHz[k])
                denominator += e
            }
            pitch[t] = Float(exp(numerator / denominator))
        }
        return (pitch, confidence)
    }

    private static func relu(_ x: [Float]) -> [Float] {
        var out = x
        var zero: Float = 0
        vDSP_vthr(x, 1, &zero, &out, 1, vDSP_Length(x.count))
        return out
    }

    /// 2次元畳み込み（ずらしたコピー × 行列積）。戻り値: (出力, 出力の高さ, 出力の幅)
    private static func conv(_ x: [Float], channels c: Int, height h: Int, width w: Int,
                             spec: ConvSpec, weights: Weights) -> ([Float], Int, Int) {
        let kernel = weights[spec.weight], bias = weights[spec.bias]
        let (kh, kw) = spec.kernel
        let (pt, pl, pb, pr) = spec.pad
        let (dh, dw) = spec.dilation
        let ho = h + pt + pb - dh * (kh - 1)
        let wo = w + pl + pr - dw * (kw - 1)
        let o = spec.out
        let plane = ho * wo

        var out = [Float](repeating: 0, count: o * plane)
        for oc in 0..<o { for i in 0..<plane { out[oc * plane + i] = bias[oc] } }
        var shifted = [Float](repeating: 0, count: c * plane)
        var slice = [Float](repeating: 0, count: o * c)

        for ky in 0..<kh {
            for kx in 0..<kw {
                let dy = ky * dh - pt, dx = kx * dw - pl
                let x0 = max(0, -dx), x1 = min(wo, w - dx)
                shifted.withUnsafeMutableBufferPointer { s in
                    x.withUnsafeBufferPointer { src in
                        for ch in 0..<c {
                            for y in 0..<ho {
                                let dst = s.baseAddress! + ch * plane + y * wo
                                let sy = y + dy
                                guard sy >= 0 && sy < h && x0 < x1 else {
                                    dst.initialize(repeating: 0, count: wo)
                                    continue
                                }
                                if x0 > 0 { dst.initialize(repeating: 0, count: x0) }
                                (dst + x0).update(from: src.baseAddress! + (ch * h + sy) * w + x0 + dx, count: x1 - x0)
                                if x1 < wo { (dst + x1).initialize(repeating: 0, count: wo - x1) }
                            }
                        }
                    }
                }
                for oc in 0..<o {
                    for ic in 0..<c { slice[oc * c + ic] = kernel[((oc * c + ic) * kh + ky) * kw + kx] }
                }
                cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(o), Int32(plane), Int32(c),
                            1, slice, Int32(c), shifted, Int32(plane), 1, &out, Int32(plane))
            }
        }
        return (out, ho, wo)
    }

    // MARK: - 重み（swiftf0.safetensors）

    private final class Weights: @unchecked Sendable {
        private let tensors: [String: [Float]]
        subscript(name: String) -> [Float] { tensors[name] ?? [] }

        private static let lock = NSLock()
        private static var cached: Weights?

        static func shared() throws -> Weights {
            lock.lock(); defer { lock.unlock() }
            if let cached { return cached }
            guard let url = Bundle.main.url(forResource: "swiftf0", withExtension: "safetensors") else {
                throw SwiftF0Error.missingModel
            }
            let loaded = try Weights(url: url)
            cached = loaded
            return loaded
        }

        private init(url: URL) throws {
            let data = try Data(contentsOf: url)
            guard data.count > 8 else { throw SwiftF0Error.invalidModel }
            let headerLength = data.prefix(8).withUnsafeBytes { Int($0.loadUnaligned(as: UInt64.self).littleEndian) }
            guard 8 + headerLength <= data.count,
                  let header = try JSONSerialization.jsonObject(with: data.subdata(in: 8..<(8 + headerLength))) as? [String: Any]
            else { throw SwiftF0Error.invalidModel }
            let base = 8 + headerLength
            var tensors: [String: [Float]] = [:]
            for (name, value) in header {
                guard let info = value as? [String: Any], let offsets = info["data_offsets"] as? [Int],
                      offsets.count == 2 else { continue }
                tensors[name] = data.subdata(in: (base + offsets[0])..<(base + offsets[1]))
                    .withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            }
            guard tensors["fb2048"]?.count == 1025 * 128, tensors["logHz"]?.count == 95 else {
                throw SwiftF0Error.invalidModel
            }
            self.tensors = tensors
        }
    }
}

/// 任意のサンプリングレートのモノラル PCM を読み込む
enum PCMReader {
    static func mono(url: URL, sampleRate: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                            channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw AudioLoaderError.unsupported
        }
        converter.downmix = true
        let inCapacity: AVAudioFrameCount = 32_768
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: inCapacity) else {
            throw AudioLoaderError.unsupported
        }
        let outCapacity = AVAudioFrameCount(Double(inCapacity) * sampleRate / inFormat.sampleRate) + 1024
        var result: [Float] = []
        result.reserveCapacity(Int(Double(file.length) * sampleRate / inFormat.sampleRate) + 1024)
        var reachedEnd = false
        while true {
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity) else { break }
            var conversionError: NSError?
            let status = converter.convert(to: outBuffer, error: &conversionError) { _, inputStatus in
                if reachedEnd {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try file.read(into: inBuffer, frameCount: inCapacity)
                } catch {
                    reachedEnd = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                if inBuffer.frameLength == 0 {
                    reachedEnd = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return inBuffer
            }
            if let conversionError { throw conversionError }
            if outBuffer.frameLength > 0, let data = outBuffer.floatChannelData {
                result.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(outBuffer.frameLength)))
            }
            if status == .endOfStream || status == .error { break }
        }
        return result
    }
}
