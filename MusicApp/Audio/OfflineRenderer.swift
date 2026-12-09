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
    static func render(source: URL, semitones: Float, rate: Float,
                       clicks: ClickSchedule?, to outputURL: URL) throws {
        let file = try AVAudioFile(forReading: source)
        let format = file.processingFormat
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let clickNode = AVAudioPlayerNode()
        let submix = AVAudioMixerNode()
        let timePitch = AVAudioUnitTimePitch()
        for node in [player, clickNode, submix, timePitch] as [AVAudioNode] { engine.attach(node) }
        engine.connect(player, to: submix, format: format)
        engine.connect(clickNode, to: submix, format: format)
        engine.connect(submix, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)

        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        timePitch.pitch = semitones * 100
        timePitch.rate = rate

        player.scheduleFile(file, at: nil)
        let duration = Double(file.length) / format.sampleRate
        if let clicks,
           let accent = ClickGenerator.buffer(format: format, accent: true),
           let normal = ClickGenerator.buffer(format: format, accent: false) {
            ClickGenerator.schedule(clicks, on: clickNode, accent: accent, normal: normal,
                                    sampleRate: format.sampleRate, from: 0, until: duration)
        }

        try engine.start()
        player.play()
        clickNode.play()

        let output = try AVAudioFile(forWriting: outputURL,
                                     settings: WAVSettings.pcm16(sampleRate: format.sampleRate,
                                                                 channels: format.channelCount),
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw RenderError.failed
        }
        let total = AVAudioFramePosition(Double(file.length) / Double(rate))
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
        player.stop()
        clickNode.stop()
        engine.stop()
    }
}
