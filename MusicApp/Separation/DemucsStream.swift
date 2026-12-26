import AVFoundation
import DemucsAudio
import DemucsMLX
import MLX

/// htdemucs_6s の内部の窓と同じ位置で読み始める。各呼び出しで同じランダムシフトを使う。
enum DemucsStream {
    static let rate = 44_100
    static let segmentSeconds = 7.8
    static let overlap: Float = 0.25
    static let window = Int(segmentSeconds * Double(rate))
    static let step = Int((1 - overlap) * Float(window))
    static let body = 10 * step

    /// 内部の窓は k * step - d から始まる（0 ≦ d ≦ 0.5 秒）。
    /// 境界を k * step + (window - step) にすると、直前の窓は必ずそこで終了済み。
    /// 左は1窓戻して開始位置を step の倍数に揃え、右は境界に掛かる窓の末尾まで読む。
    static func ranges(from start: Int, total: Int) -> (input: Range<Int>, output: Range<Int>) {
        let cut = start + body + (start == 0 ? window - step : 0)
        let end = min(total, cut + step)
        // 実際の曲末まで読んだ場合は、末尾の短い窓も含めてそのまま確定できる。
        let outputEnd = end == total ? total : cut
        return (max(0, start - window)..<end, start..<outputEnd)
    }

    static func run(_ source: URL, using separator: Separator, destinations: [String: URL],
                    progress: @escaping @Sendable (Double) -> Void) async throws {
        guard separator.sampleRate == rate, separator.audioChannels == 2,
              separator.options.shifts == 1, separator.options.seed != nil,
              separator.options.segmentSeconds == segmentSeconds, separator.options.overlap == overlap
        else { throw RenderError.failed }
        let pcm = try SeparationPCM(source)
        let files = try destinations.mapValues {
            try AVAudioFile(forWriting: $0, settings: WAVSettings.pcm16(sampleRate: Double(rate), channels: 2),
                            commonFormat: .pcmFormatInt16, interleaved: true)
        }
        defer { for file in files.values { file.close() } }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: temp) }
        let total = pcm.count
        var position = 0
        while position < total {
            try Task.checkCancellation()
            let (input, output) = ranges(from: position, total: total)
            let offset = output.lowerBound - input.lowerBound
            let keep = offset..<(offset + output.count)
            try await process(pcm, input: input, keep: keep, using: separator, files: files, temp: temp) { f in
                progress((Double(output.lowerBound) + Double(output.count) * f) / Double(total))
            }
            Memory.clearCache()
            position = output.upperBound
        }
        guard files.values.allSatisfy({ $0.framePosition == AVAudioFramePosition(total) }) else {
            throw RenderError.failed
        }
    }

    // 区間ごとに入力・6パートの出力を手放してから次を読む。
    private static func process(_ pcm: SeparationPCM, input: Range<Int>, keep: Range<Int>,
                                using separator: Separator, files: [String: AVAudioFile], temp: URL,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        let tensor = try autoreleasepool {
            AudioTensor(try DemucsAudio.tensor(from: pcm.read(input), sampleRate: rate))
        }
        let result = try await separator.separate(tensor) { progress($0.fractionCompleted) }
        try Task.checkCancellation()
        guard result.sampleRate == rate, result.audio.shape == [result.sources.count, 2, input.count] else {
            throw RenderError.failed
        }
        for (name, file) in files {
            try Task.checkCancellation()
            try autoreleasepool {
                // ライブラリ本来の量子化を維持し、範囲内の PCM16 をそのまま連結する。
                let stem = try result.stem(name)
                try DemucsAudio.save(stem[0..., keep], sampleRate: rate, to: temp, format: .wav(.pcm16))
                let part = try AVAudioFile(forReading: temp, commonFormat: .pcmFormatInt16, interleaved: true)
                defer { part.close() }
                guard part.length == AVAudioFramePosition(keep.count),
                      let buffer = AVAudioPCMBuffer(pcmFormat: part.processingFormat, frameCapacity: 65_536)
                else { throw RenderError.failed }
                while part.framePosition < part.length {
                    try part.read(into: buffer, frameCount: buffer.frameCapacity)
                    guard buffer.frameLength > 0 else { throw RenderError.failed }
                    try file.write(from: buffer)
                }
            }
        }
    }
}
