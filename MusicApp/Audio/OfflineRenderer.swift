import AVFoundation

enum RenderError: LocalizedError {
    case failed
    var errorDescription: String? { "書き出しに失敗しました" }
}

enum WAVSettings {
    static func pcm16(sampleRate: Double, channels: AVAudioChannelCount) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }
}

/// キー・テンポ変更（＋メトロノーム）を適用して WAV に書き出す
enum OfflineRenderer {
    /// 単一トラック（キー・BPM画面、カウント挿入）
    static func render(source: URL, semitones: Float, rate: Float,
                       clicks: ClickSchedule?, to outputURL: URL) throws {
        try render(tracks: [source], gains: [1], semitones: semitones, rate: rate, clicks: clicks, to: outputURL)
    }

    /// 複数トラックを合成しつつ、キー・テンポ変更を適用して書き出す（分離のミックス書き出し用）
    static func render(tracks: [URL], gains: [Float], semitones: Float, rate: Float,
                       clicks: ClickSchedule?, to outputURL: URL) throws {
        let files = try tracks.map { try AVAudioFile(forReading: $0) }
        guard let first = files.first else { throw RenderError.failed }
        let format = first.processingFormat
        let engine = AVAudioEngine()
        let players = files.map { _ in AVAudioPlayerNode() }
        let clickNode = AVAudioPlayerNode()
        let submix = AVAudioMixerNode()
        let timePitch = AVAudioUnitTimePitch()
        for node in players + [clickNode, submix, timePitch] as [AVAudioNode] { engine.attach(node) }
        for (player, gain) in zip(players, gains) {
            engine.connect(player, to: submix, format: format)
            player.volume = gain
        }
        engine.connect(clickNode, to: submix, format: format)
        engine.connect(submix, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)

        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        timePitch.pitch = semitones * 100
        timePitch.rate = rate

        for (player, file) in zip(players, files) { player.scheduleFile(file, at: nil) }
        let longest = files.map(\.length).max() ?? 0
        let duration = Double(longest) / format.sampleRate
        if let clicks,
           let accent = ClickGenerator.buffer(format: format, accent: true),
           let normal = ClickGenerator.buffer(format: format, accent: false) {
            ClickGenerator.schedule(clicks, on: clickNode, accent: accent, normal: normal,
                                    sampleRate: format.sampleRate, from: 0, until: duration)
        }

        try engine.start()
        for player in players { player.play() }
        clickNode.play()

        let output = try AVAudioFile(forWriting: outputURL,
                                     settings: WAVSettings.pcm16(sampleRate: format.sampleRate,
                                                                 channels: format.channelCount),
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw RenderError.failed
        }
        // キー・テンポ変更後の長さに合わせて書き出す長さを決める（rate が速いほど短くなる）
        let total = AVAudioFramePosition(Double(longest) / Double(rate))
        while engine.manualRenderingSampleTime < total {
            let remaining = total - engine.manualRenderingSampleTime
            let frames = min(AVAudioFrameCount(remaining), buffer.frameCapacity)
            let status = try engine.renderOffline(frames, to: buffer)
            switch status {
            case .success: try output.write(from: buffer)
            case .error: throw RenderError.failed
            default: continue
            }
        }
        for player in players { player.stop() }
        clickNode.stop()
        engine.stop()
    }
}
