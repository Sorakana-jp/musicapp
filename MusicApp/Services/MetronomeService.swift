import Foundation
import AVFoundation

/// M3: 3.4 メトロノーム
///
/// 音源にメトロノーム音を重ねる。ON/OFF切り替え可能。
/// 単独実行時はデフォルトON、他機能と同時自動実行の場合はデフォルトOFF(summary.md要件)。
/// BPM推定値と同期して動作する。
final class MetronomeService {

    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var clickBuffer: AVAudioPCMBuffer?
    private var schedulingTimer: Timer?
    private(set) var settings = MetronomeSettings()

    /// メトロノームを指定のAVAudioEngineに接続してセットアップする
    func setup(engine: AVAudioEngine, format: AVAudioFormat) {
        self.engine = engine
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        self.playerNode = player
        self.clickBuffer = makeClickBuffer(format: format)
    }

    func updateSettings(_ newSettings: MetronomeSettings) {
        settings = newSettings
    }

    /// メトロノーム再生開始。BPM同期設定時は estimatedBPM を使用する。
    func start(estimatedBPM: Double?) {
        guard settings.isEnabled, let player = playerNode, let buffer = clickBuffer else { return }

        let bpm = settings.syncWithEstimatedBPM ? (estimatedBPM ?? settings.bpm) : settings.bpm
        let interval = 60.0 / bpm

        player.play()
        scheduleClicks(player: player, buffer: buffer, interval: interval)
    }

    func stop() {
        schedulingTimer?.invalidate()
        schedulingTimer = nil
        playerNode?.stop()
    }

    private func scheduleClicks(player: AVAudioPlayerNode, buffer: AVAudioPCMBuffer, interval: TimeInterval) {
        schedulingTimer?.invalidate()
        // 次の拍を先読みスケジュールする簡易実装。
        // より高精度なタイミングが必要な場合は AVAudioTime を使ったサンプル精度スケジューリングへ移行する。
        player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        schedulingTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, let player = self.playerNode, let buffer = self.clickBuffer else { return }
            player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        }
    }

    private func makeClickBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let clickDuration = 0.02
        let frameCount = AVAudioFrameCount(clickDuration * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return nil }
        buffer.frameLength = frameCount

        for channel in 0..<Int(format.channelCount) {
            guard let data = buffer.floatChannelData?[channel] else { continue }
            for i in 0..<Int(frameCount) {
                let t = Double(i) / format.sampleRate
                let envelope = 1.0 - (Double(i) / Double(frameCount))
                data[i] = Float(sin(2.0 * Double.pi * 1500.0 * t) * envelope * 0.9)
            }
        }
        return buffer
    }
}
