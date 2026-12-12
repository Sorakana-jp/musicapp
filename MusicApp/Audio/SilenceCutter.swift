import AVFoundation

struct SilenceCutResult {
    let url: URL
    let cutSeconds: Double
    let countBeats: Int
    let countSeconds: Double
}

enum SilenceCutError: LocalizedError {
    case allSilent
    var errorDescription: String? { "音が検出できませんでした（全体が無音です）" }
}

/// 冒頭の無音をカットし、曲の頭の直前にカウントを入れる
enum SilenceCutter {
    /// 曲の最初の音の位置（秒）。無音カットで残す位置（10ms 手前）と同じ。全体が無音なら nil
    static func onsetSeconds(source: URL, thresholdDB: Float = -50) throws -> Double? {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let threshold = powf(10, thresholdDB / 20)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { return nil }
        while input.framePosition < input.length {
            let position = input.framePosition
            try input.read(into: buffer, frameCount: 4096)
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            for i in 0..<n {
                for c in 0..<Int(format.channelCount) where abs(data[c][i]) > threshold {
                    let frame = max(0, position + AVAudioFramePosition(i) - AVAudioFramePosition(0.01 * format.sampleRate))
                    return Double(frame) / format.sampleRate
                }
            }
        }
        return nil
    }

    static func process(source: URL, name: String, thresholdDB: Float,
                        bpm: Double, countBeats: Int) throws -> SilenceCutResult {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let sampleRate = format.sampleRate
        let channelCount = Int(format.channelCount)
        let threshold = powf(10, thresholdDB / 20)

        // 1. 最初に音が出る位置を探す
        let chunk: AVAudioFrameCount = 4096
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { throw RenderError.failed }
        var firstSound: AVAudioFramePosition?
        search: while input.framePosition < input.length {
            let position = input.framePosition
            try input.read(into: buffer, frameCount: chunk)
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            for i in 0..<n {
                for c in 0..<channelCount where abs(data[c][i]) > threshold {
                    firstSound = position + AVAudioFramePosition(i)
                    break search
                }
            }
        }
        guard let firstSound else { throw SilenceCutError.allSilent }
        // 音の立ち上がりを削らないよう 10ms 手前から残す
        let cutFrame = max(0, firstSound - AVAudioFramePosition(0.01 * sampleRate))

        let outputURL = FileStore.exportURL(base: name, suffix: "count", ext: "wav")
        let output = try AVAudioFile(forWriting: outputURL,
                                     settings: WAVSettings.pcm16(sampleRate: sampleRate, channels: format.channelCount),
                                     commonFormat: .pcmFormatFloat32, interleaved: false)

        // 2. カウント（最後の拍の1拍後ちょうどに曲が始まる）
        let interval = 60 / bpm
        let countFrames = AVAudioFrameCount((Double(countBeats) * interval * sampleRate).rounded())
        if countFrames > 0, let countBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: countFrames),
           let channels = countBuffer.floatChannelData {
            countBuffer.frameLength = countFrames
            for c in 0..<channelCount {
                channels[c].initialize(repeating: 0, count: Int(countFrames))
            }
            let accent = ClickGenerator.samples(sampleRate: sampleRate, accent: true)
            let normal = ClickGenerator.samples(sampleRate: sampleRate, accent: false)
            for k in 0..<countBeats {
                let click = k == 0 ? accent : normal
                let start = Int((Double(k) * interval * sampleRate).rounded())
                for (j, value) in click.enumerated() where start + j < Int(countFrames) {
                    for c in 0..<channelCount { channels[c][start + j] += value }
                }
            }
            try output.write(from: countBuffer)
        }

        // 3. 無音以降の本編をコピー
        input.framePosition = cutFrame
        while input.framePosition < input.length {
            try input.read(into: buffer, frameCount: buffer.frameCapacity)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
        }

        return SilenceCutResult(url: outputURL,
                                cutSeconds: Double(cutFrame) / sampleRate,
                                countBeats: countBeats,
                                countSeconds: Double(countFrames) / sampleRate)
    }
}
