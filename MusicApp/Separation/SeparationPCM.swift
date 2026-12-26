import Accelerate
import AVFoundation

enum SeparationOutputError: LocalizedError {
    case buffer(String)
    case length(String, expected: Int, actual: AVAudioFramePosition)
    case file(String, Error)

    var errorDescription: String? {
        switch self {
        case .buffer(let name):
            "\(name) の書き込み用バッファを確保できませんでした"
        case .length(let name, let expected, let actual):
            "\(name) の長さが原曲と一致しません（予定 \(expected) フレーム、実際 \(actual) フレーム）"
        case .file(let operation, let error):
            Self.fileMessage(operation, error as NSError)
        }
    }

    private static func fileMessage(_ operation: String, _ error: NSError) -> String {
        "\(operation)に失敗しました（\(error.localizedDescription)／\(error.domain) \(error.code)）"
    }
}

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

    static func verifyOutput(_ url: URL, expectedFrames: Int) throws {
        let input: AVAudioFile
        do {
            input = try AVAudioFile(forReading: url)
        } catch {
            throw SeparationOutputError.file("\(url.lastPathComponent) の再読み込み", error)
        }
        defer { input.close() }
        let actual = input.length
        guard actual == AVAudioFramePosition(expectedFrames) else {
            throw SeparationOutputError.length(url.lastPathComponent, expected: expectedFrames, actual: actual)
        }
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
}

/// メインとハモリはそれぞれ独立した波形。次の区間と重なる末尾だけ持ち越す。
struct KaraokeOverlap {
    private var sum: [[Float]]
    private var weights: [Float]
    private let step: Int

    init(size: Int, overlap: Int) {
        step = size - overlap
        weights = [Float](repeating: 0, count: size)
        sum = [weights, weights]
    }

    mutating func append(_ output: [[Float]], window: [Float]) {
        let n = vDSP_Length(window.count)
        for c in 0..<2 {
            sum[c].withUnsafeMutableBufferPointer { a in
                vDSP_vma(output[c], 1, window, 1, a.baseAddress!, 1, a.baseAddress!, 1, n)
            }
        }
        weights.withUnsafeMutableBufferPointer { a in
            vDSP_vadd(window, 1, a.baseAddress!, 1, a.baseAddress!, 1, n)
        }
    }

    func write(_ range: Range<Int>, to file: AVAudioFile) throws {
        guard !range.isEmpty else { return }
        // MixExporter と同じ容量に制限し、末尾の長い区間でも作業領域を最大256 KiBにする。
        let capacity = min(range.count, 32_768)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(capacity)),
              let data = buffer.floatChannelData else {
            throw SeparationOutputError.buffer(file.url.lastPathComponent)
        }
        for start in stride(from: range.lowerBound, to: range.upperBound, by: capacity) {
            let end = min(start + capacity, range.upperBound)
            buffer.frameLength = AVAudioFrameCount(end - start)
            for c in 0..<2 {
                for i in start..<end {
                    data[c][i - start] = sum[c][i] / max(weights[i], 1e-6)
                }
            }
            do {
                try file.write(from: buffer)
            } catch {
                throw SeparationOutputError.file("\(file.url.lastPathComponent) の書き込み", error)
            }
        }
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
