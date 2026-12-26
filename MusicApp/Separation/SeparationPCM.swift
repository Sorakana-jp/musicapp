import Accelerate
import AVFoundation

/// 取り込み済みの CAF と分離済み WAV 専用。音源の長さに関係なく指定範囲だけ読む。
final class SeparationPCM {
    private let file: AVAudioFile
    let count: Int

    init(_ url: URL) throws {
        let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard input.processingFormat.sampleRate == AudioLoader.targetFormat.sampleRate,
              input.processingFormat.channelCount == 2, input.length > 1 else {
            throw AudioLoaderError.unsupported
        }
        file = input
        count = Int(input.length)
    }

    func read(_ range: Range<Int>) throws -> AVAudioPCMBuffer {
        try Task.checkCancellation()
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= count,
              let size = AVAudioFrameCount(exactly: range.count),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: size) else {
            throw AudioLoaderError.unsupported
        }
        if file.framePosition != AVAudioFramePosition(range.lowerBound) {
            file.framePosition = AVAudioFramePosition(range.lowerBound)
        }
        try file.read(into: buffer, frameCount: size)
        guard buffer.frameLength == size, buffer.floatChannelData != nil else {
            throw AudioLoaderError.readFailed("分離用の音声が途中で途切れています")
        }
        return buffer
    }

    func peak(in range: Range<Int>) throws -> Float {
        var peak: Float = 0
        for start in stride(from: range.lowerBound, to: range.upperBound, by: KaraokeRoformer.chunk) {
            let buffer = try read(start..<min(start + KaraokeRoformer.chunk, range.upperBound))
            guard let data = buffer.floatChannelData else { throw AudioLoaderError.unsupported }
            for c in 0..<2 {
                var level: Float = 0
                vDSP_maxmgv(data[c], 1, &level, vDSP_Length(buffer.frameLength))
                peak = max(peak, level)
            }
        }
        return peak
    }
}

/// 次の区間と重なる末尾だけを持ち越す。無音区間も重みは加算する。
struct KaraokeOverlap {
    private var sum: [[Float]]
    private var weights: [Float]
    private let step: Int

    init(size: Int, overlap: Int) {
        step = size - overlap
        weights = [Float](repeating: 0, count: size)
        sum = [weights, weights]
    }

    mutating func append(_ output: [[Float]]?, window: [Float]) {
        let n = vDSP_Length(window.count)
        if let output {
            for c in 0..<2 {
                sum[c].withUnsafeMutableBufferPointer { a in
                    vDSP_vma(output[c], 1, window, 1, a.baseAddress!, 1, a.baseAddress!, 1, n)
                }
            }
        }
        weights.withUnsafeMutableBufferPointer { a in
            vDSP_vadd(window, 1, a.baseAddress!, 1, a.baseAddress!, 1, n)
        }
    }

    func write(_ range: Range<Int>, mix: [[Float]], lead: AVAudioFile, rest: AVAudioFile) throws {
        guard !range.isEmpty else { return }
        let size = AVAudioFrameCount(range.count)
        guard let main = AVAudioPCMBuffer(pcmFormat: lead.processingFormat, frameCapacity: size),
              let other = AVAudioPCMBuffer(pcmFormat: rest.processingFormat, frameCapacity: size),
              let a = main.floatChannelData, let b = other.floatChannelData else {
            throw RenderError.failed
        }
        main.frameLength = size
        other.frameLength = size
        for c in 0..<2 {
            for i in range {
                let value = sum[c][i] / max(weights[i], 1e-6)
                a[c][i - range.lowerBound] = value
                b[c][i - range.lowerBound] = mix[c][i] - value
            }
        }
        try lead.write(from: main)
        try rest.write(from: other)
    }

    mutating func advance() {
        // 配列ごとに一度だけ書き込み用の領域を取得する。前半に末尾を移し、残りをゼロにする。
        Self.advance(&weights, by: step)
        for c in 0..<2 { Self.advance(&sum[c], by: step) }
    }

    private static func advance(_ samples: inout [Float], by step: Int) {
        samples.withUnsafeMutableBufferPointer { buffer in
            let overlap = buffer.count - step
            guard let base = buffer.baseAddress else { return }
            base.update(from: base + step, count: overlap)
            (base + overlap).update(repeating: 0, count: step)
        }
    }
}
