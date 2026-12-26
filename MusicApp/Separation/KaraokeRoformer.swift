import Accelerate
import AVFoundation
import Foundation
import MLX
import os

/// YingMusic-SVC の分離器。原曲を8秒ずつ処理し、2つの声を直接書き出す。
final class KaraokeRoformer {
    static let nFFT = 2048
    static let hop = 441
    static let chunk = 352_800
    static let heads = 8, dimHead = 64
    static let attentionBlock = 128
    static let useFusedAttention = true
    static let useCompiledLayers = true
    let kernels: YingKernels
    let weights: YingWeights
    let timeTables: (MLXArray, MLXArray)
    let frequencyTables: (MLXArray, MLXArray)
    private let dft: RealDFT
    private let window: [Float]

    static func load() throws -> KaraokeRoformer {
        try checkMemory(loading: true)
        return try KaraokeRoformer()
    }

    // 97 MiB の特徴量を結合時に最大3個、さらに Attention / FFN と音声バッファを確保。
    // 余裕のない状態での新しい窓の開始を避ける。MLX のキャッシュ制限とは別に確認する。
    private static func checkMemory(loading: Bool) throws {
        let available = Int(os_proc_available_memory())
        let shared = HarmonyQuality.current.halfPrecision ? 150 : 300
        let working = 6 * 97
        let required = (working + (loading ? shared : 0)) * 1024 * 1024
        if available > 0 && available < required { throw YingWeights.Failure.memory }
    }

    private init() throws {
        let optimize = Self.useCompiledLayers && HarmonyQuality.current.halfPrecision
        kernels = optimize && Device.defaultDevice().deviceType == .gpu ? YingKernels.checked() : .standard
        try Task.checkCancellation()
        let model = try YingWeights()
        weights = model
        // 末尾もゼロ埋めで同じ長さになるため、回転表は曲ごとに一度だけ作る。
        timeTables = Self.rotaryTables(1 + Self.chunk / Self.hop, freqs: model.frequencies)
        frequencyTables = Self.rotaryTables(YingWeights.bands.count, freqs: model.frequencies)
        dft = try RealDFT(length: Self.nFFT)
        window = (0..<Self.nFFT).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Self.nFFT))) }
        #if DEBUG
        print("YingMusic \(Device.defaultDevice().deviceType) \(kernels)")
        #endif
    }

    // MARK: - 分離（曲全体）

    func separate(mix: URL, lead leadURL: URL, backing backingURL: URL,
                  progress: @escaping @Sendable (Double) -> Void) throws {
        let source = try SeparationPCM(mix)
        try writeChunks(source, lead: leadURL, backing: backingURL, progress: progress)
        try Task.checkCancellation()
        // 書き込みハンドルを閉じてから、再生に使うWAV自体の長さを検証する。
        try SeparationPCM.verifyOutput(leadURL, expectedFrames: source.count)
        try SeparationPCM.verifyOutput(backingURL, expectedFrames: source.count)
        progress(1)
    }

    private func writeChunks(_ source: SeparationPCM, lead leadURL: URL, backing backingURL: URL,
                             progress: @Sendable (Double) -> Void) throws {
        let length = source.count
        let settings = WAVSettings.pcm16(sampleRate: AudioLoader.targetFormat.sampleRate, channels: 2)
        func openOutput(_ url: URL) throws -> AVAudioFile {
            do {
                return try AVAudioFile(forWriting: url, settings: settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            } catch {
                throw SeparationOutputError.file("\(url.lastPathComponent) の作成", error)
            }
        }
        let lead = try openOutput(leadURL)
        defer { lead.close() }
        let backing = try openOutput(backingURL)
        defer { backing.close() }

        let C = Self.chunk
        let halfOverlap = HarmonyQuality.current.halfOverlap
        let O = halfOverlap ? C / 2 : 44_100
        let S = C - O
        // 前後に重ね分の余白を入れ、曲の頭と終わりも他の部分と同じ回数だけ計算されるようにする
        let padFront = halfOverlap ? O : 0
        let total = padFront + length
        let chunkCount = max(1, (max(total - O, 1) + S - 1) / S)

        // つなぎ方：高精度は三角窓で平均、高速は重ねた1秒だけ直線で切り替え
        let ramp: [Float] = (0..<C).map { i in
            if halfOverlap {
                return min(Float(i + 1), Float(C - i)) / Float(C / 2)
            }
            if i < O { return (Float(i) + 0.5) / Float(O) }
            if i >= C - O { return (Float(C - i) - 0.5) / Float(O) }
            return 1
        }

        var mainSum = KaraokeOverlap(size: C, overlap: O)
        var backSum = KaraokeOverlap(size: C, overlap: O)
        for index in 0..<chunkCount {
            try Task.checkCancellation()
            try Self.checkMemory(loading: false)
            let base = index * S
            let start = base - padFront              // 元の音の中での位置
            var w = ramp
            if !halfOverlap {
                if index == 0 { for i in 0..<O { w[i] = 1 } }
                if index == chunkCount - 1 { for i in (C - O)..<C { w[i] = 1 } }
            }

            try autoreleasepool {
                let lo = max(0, start), hi = min(length, start + C)
                let input = try source.read(lo..<hi)
                guard let data = input.floatChannelData else { throw AudioLoaderError.unsupported }
                var segment = [[Float]](repeating: [Float](repeating: 0, count: C), count: 2)
                for c in 0..<2 {
                    segment[c].withUnsafeMutableBufferPointer { dst in
                        dst.baseAddress!.advanced(by: lo - start).update(from: data[c], count: hi - lo)
                    }
                }
                let voices = try separateChunk(segment)
                mainSum.append(voices.lead, window: w)
                backSum.append(voices.backing, window: w)
                // 次の区間が加算される前に確定した部分だけを出力。最後は末尾まで含める。
                let end = index == chunkCount - 1 ? hi : min(hi, start + S)
                try mainSum.write((lo - start)..<(end - start), to: lead)
                try backSum.write((lo - start)..<(end - start), to: backing)
                if index < chunkCount - 1 {
                    mainSum.advance()
                    backSum.advance()
                }
            }
            Memory.clearCache()
            if index + 1 < chunkCount {
                // 画面は整数に丸めるため、長い曲でも検証前は100%を表示しない。
                progress(min(0.99, Double(index + 1) / Double(chunkCount)))
            }
        }
    }

    // MARK: - 1区切り（STFT → モデル → 逆 STFT）

    private func separateChunk(_ audio: [[Float]]) throws -> (lead: [[Float]], backing: [[Float]]) {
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
            let samples = audio[s]
            for t in 0..<frames {
                Self.windowFrame(samples, start: t * hop - half, window: window, into: &frame)
                dft.forward(frame, re: &re, im: &im)
                let base = t * rows * 2
                for f in 0..<bins {
                    spec[base + (f * 2 + s) * 2] = re[f]
                    spec[base + (f * 2 + s) * 2 + 1] = im[f]
                }
            }
        }

        #if DEBUG
        let start = ContinuousClock.now
        #endif
        let features = try encode(MLXArray(spec, [frames, rows * 2]))
        #if DEBUG
        let encoded = ContinuousClock.now
        #endif
        func voice(_ head: Int) throws -> [[Float]] {
            let values = try mask(features, head: head)
            return synthesize(spec, mask: values, frames: frames, length: length)
        }
        let lead = try voice(0)
        try Task.checkCancellation()
        let backing = try voice(1)
        #if DEBUG
        print("YingMusic encoder \(start.duration(to: encoded)), voices \(encoded.duration(to: ContinuousClock.now))")
        #endif
        return (lead, backing)
    }

    private func synthesize(_ spec: [Float], mask: [Float], frames: Int, length: Int) -> [[Float]] {
        let n = Self.nFFT, hop = Self.hop, half = n / 2
        let bins = half + 1, rows = bins * 2
        var frame = [Float](repeating: 0, count: n)
        var re = [Float](repeating: 0, count: bins), im = re
        // 窓の重みは左右共通。推論後に確保し、次の区間には持ち越さない。
        var wsum = [Float](repeating: 0, count: length + n)
        var outputs = [[Float]]()
        for s in 0..<2 {
            var acc = [Float](repeating: 0, count: length + n)
            for t in 0..<frames {
                let base = t * rows * 2
                for f in 0..<bins {
                    let k = base + (f * 2 + s) * 2
                    let xr = spec[k], xi = spec[k + 1], mr = mask[k], mi = mask[k + 1]
                    re[f] = xr * mr - xi * mi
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
                        let dst = w.baseAddress! + offset
                        vDSP_vma(window, 1, window, 1, dst, 1, dst, 1, vDSP_Length(n))
                    }
                }
            }
            var result = [Float](repeating: 0, count: length)
            for i in 0..<length { result[i] = acc[i + half] / max(wsum[i + half], 1e-8) }
            outputs.append(result)
        }
        return outputs
    }

    /// 8秒に揃えた入力を直接参照し、両端をまたぐフレームだけ端の値を重ねず反射する。
    static func windowFrame(_ samples: [Float], start: Int, window: [Float], into frame: inout [Float]) {
        let n = window.count
        precondition(frame.count == n && samples.count >= n)
        if start >= 0 && start <= samples.count - n {
            samples.withUnsafeBufferPointer { p in
                vDSP_vmul(p.baseAddress! + start, 1, window, 1, &frame, 1, vDSP_Length(n))
            }
        } else {
            for i in 0..<n {
                let j = abs(start + i)
                let source = j < samples.count ? j : 2 * (samples.count - 1) - j
                frame[i] = samples[source] * window[i]
            }
        }
    }
}
