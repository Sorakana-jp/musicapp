import AVFoundation

/// 分離用の PCM 読み込み・パートの書き出し
enum StemIO {
    static func readStereo(_ url: URL) throws -> (left: [Float], right: [Float]) {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames = Int(file.length)
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else {
            throw AudioLoaderError.unsupported
        }
        var position = 0
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            let r = format.channelCount > 1 ? 1 : 0
            for i in 0..<n where position + i < frames {
                left[position + i] = data[0][i]
                right[position + i] = data[r][i]
            }
            position += n
        }
        return (left, right)
    }

    static func writeStereo(left: [Float], right: [Float], to url: URL) throws {
        let format = AudioLoader.targetFormat
        let file = try AVAudioFile(forWriting: url,
                                   settings: WAVSettings.pcm16(sampleRate: format.sampleRate, channels: 2),
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = 65_536
        let count = min(left.count, right.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)),
              let data = buffer.floatChannelData else { throw RenderError.failed }
        var start = 0
        while start < count {
            let n = min(chunk, count - start)
            left.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress! + start, count: n) }
            right.withUnsafeBufferPointer { data[1].update(from: $0.baseAddress! + start, count: n) }
            buffer.frameLength = AVAudioFrameCount(n)
            try file.write(from: buffer)
            start += n
        }
    }

    /// パートの表示名・アイコン・並び順
    static func info(for kind: String) -> (name: String, icon: String, order: Int) {
        switch kind.lowercased() {
        case "vocals", "vocal": ("Vocal", "music.mic", 0)
        case "lead": ("Main", "music.mic", 0)
        case "backing": ("Harmony", "person.2.wave.2", 0)
        case "piano": ("Piano", "pianokeys", 1)
        case "guitar": ("Guitar", "guitars.fill", 2)
        case "bass": ("Bass", "guitars", 3)
        case "drums": ("Drums", "cylinder.split.1x2", 4)
        default: ("Other", "ellipsis.circle", 5)
        }
    }
}

enum MixFormat: String, CaseIterable, Identifiable {
    case wav, m4a
    var id: String { rawValue }
    var title: String { self == .wav ? "WAV" : "M4A (AAC)" }
}

/// 音量・ミュートを反映したミックスを書き出す
enum MixExporter {
    static func export(tracks: [URL], gains: [Float], format: MixFormat, bitRate: Int = 256_000,
                       to url: URL) throws {
        let pcm = AudioLoader.targetFormat
        let inputs = try tracks.map { try AVAudioFile(forReading: $0) }
        let settings: [String: Any] = format == .wav
            ? WAVSettings.pcm16(sampleRate: pcm.sampleRate, channels: 2)
            : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: pcm.sampleRate,
               AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: bitRate]
        let output = try AVAudioFile(forWriting: url, settings: settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk: AVAudioFrameCount = 32_768
        guard let mix = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: chunk),
              let read = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: chunk),
              let m = mix.floatChannelData else { throw RenderError.failed }
        let total = inputs.map(\.length).max() ?? 0
        var position: AVAudioFramePosition = 0
        while position < total {
            let n = Int(min(AVAudioFramePosition(chunk), total - position))
            for c in 0..<2 { m[c].initialize(repeating: 0, count: n) }
            for (index, input) in inputs.enumerated() where gains[index] > 0 && input.framePosition < input.length {
                try input.read(into: read, frameCount: AVAudioFrameCount(n))
                guard let r = read.floatChannelData else { continue }
                let g = gains[index]
                for c in 0..<2 {
                    for i in 0..<Int(read.frameLength) { m[c][i] += r[c][i] * g }
                }
            }
            for c in 0..<2 {
                for i in 0..<n { m[c][i] = max(-1, min(1, m[c][i])) }
            }
            mix.frameLength = AVAudioFrameCount(n)
            try output.write(from: mix)
            position += AVAudioFramePosition(n)
        }
    }
}
