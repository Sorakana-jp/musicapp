import AVFoundation

/// 分離パートの表示情報
enum StemIO {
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
