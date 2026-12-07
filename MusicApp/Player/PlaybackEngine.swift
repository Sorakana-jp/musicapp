import Foundation
import AVFoundation
import Combine

/// 共通再生プレイヤー (summary.md 6章)
/// - 再生/一時停止
/// - 5秒進む/戻る
/// - 最初に戻る
/// - シークバー
/// - 再生時間表示
/// - 複数ステム(パート)の音量調整・ミュート・再生 (summary.md 4章 共通機能)
@MainActor
final class PlaybackEngine: ObservableObject {

    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    /// ステムごとの音量・ミュート状態 (3.1/3.2の各パート音量調整・ミュート用)
    @Published var stemVolumes: [SeparationResult.Stem: Float] = [:]
    @Published var stemMuted: [SeparationResult.Stem: Bool] = [:]

    private let engine = AVAudioEngine()
    private var playerNodes: [SeparationResult.Stem: AVAudioPlayerNode] = [:]
    private var audioFiles: [SeparationResult.Stem: AVAudioFile] = [:]
    private var displayTimer: Timer?
    private var seekOffset: TimeInterval = 0
    private var engineStartHostTime: AVAudioTime?

    let metronome = MetronomeService()

    /// 単一音源の読み込み（分離前の元音源再生、または分離結果の単一ステム再生用）
    func load(fileURL: URL) throws {
        try loadStems([.vocal: fileURL]) // 単一ファイルは便宜上vocalキーで管理
    }

    /// 分離結果(複数ステム)を同時再生できるようにロードする
    func loadStems(_ stemFiles: [SeparationResult.Stem: URL]) throws {
        stop()
        playerNodes.removeAll()
        audioFiles.removeAll()

        var maxDuration: TimeInterval = 0
        let format = try stemFiles.values.first.map { try AVAudioFile(forReading: $0).processingFormat }

        for (stem, url) in stemFiles {
            let file = try AVAudioFile(forReading: url)
            audioFiles[stem] = file

            let player = AVAudioPlayerNode()
            engine.attach(player)
            if let fmt = format {
                engine.connect(player, to: engine.mainMixerNode, format: fmt)
            }
            playerNodes[stem] = player

            let stemDuration = Double(file.length) / file.processingFormat.sampleRate
            maxDuration = max(maxDuration, stemDuration)

            if stemVolumes[stem] == nil { stemVolumes[stem] = 1.0 }
            if stemMuted[stem] == nil { stemMuted[stem] = false }
        }

        duration = maxDuration
        currentTime = 0
        seekOffset = 0

        if let fmt = format {
            metronome.setup(engine: engine, format: fmt)
        }

        if !engine.isRunning {
            try engine.start()
        }
    }

    // MARK: - 再生制御

    func play() {
        guard !isPlaying else { return }
        scheduleAllFromCurrentPosition()
        playerNodes.values.forEach { $0.play() }
        isPlaying = true
        startDisplayTimer()
        metronome.start(estimatedBPM: nil)
    }

    func pause() {
        guard isPlaying else { return }
        playerNodes.values.forEach { $0.pause() }
        isPlaying = false
        stopDisplayTimer()
        metronome.stop()
    }

    func stop() {
        playerNodes.values.forEach { $0.stop() }
        isPlaying = false
        stopDisplayTimer()
        metronome.stop()
    }

    /// 最初に戻る
    func seekToStart() {
        seek(to: 0)
    }

    /// 5秒進む
    func seekForward(_ seconds: TimeInterval = 5) {
        seek(to: min(currentTime + seconds, duration))
    }

    /// 5秒戻る
    func seekBackward(_ seconds: TimeInterval = 5) {
        seek(to: max(currentTime - seconds, 0))
    }

    /// シークバー用: 指定時間へ移動
    func seek(to time: TimeInterval) {
        let wasPlaying = isPlaying
        playerNodes.values.forEach { $0.stop() }
        seekOffset = time
        currentTime = time
        if wasPlaying {
            scheduleAllFromCurrentPosition()
            playerNodes.values.forEach { $0.play() }
        }
    }

    // MARK: - ステム単位の音量 / ミュート

    func setVolume(_ volume: Float, for stem: SeparationResult.Stem) {
        stemVolumes[stem] = volume
        applyVolume(for: stem)
    }

    func setMuted(_ muted: Bool, for stem: SeparationResult.Stem) {
        stemMuted[stem] = muted
        applyVolume(for: stem)
    }

    private func applyVolume(for stem: SeparationResult.Stem) {
        guard let player = playerNodes[stem] else { return }
        let muted = stemMuted[stem] ?? false
        let volume = stemVolumes[stem] ?? 1.0
        player.volume = muted ? 0 : volume
    }

    // MARK: - 内部: スケジューリング

    private func scheduleAllFromCurrentPosition() {
        for (stem, player) in playerNodes {
            guard let file = audioFiles[stem] else { continue }
            let sampleRate = file.processingFormat.sampleRate
            let startFrame = AVAudioFramePosition(seekOffset * sampleRate)
            let framesToPlay = AVAudioFrameCount(file.length - startFrame)
            guard framesToPlay > 0 else { continue }

            file.framePosition = startFrame
            player.scheduleSegment(
                file,
                startingFrame: startFrame,
                frameCount: framesToPlay,
                at: nil,
                completionHandler: nil
            )
            applyVolume(for: stem)
        }
    }

    private func startDisplayTimer() {
        displayTimer?.invalidate()
        let startTime = Date()
        let startOffset = seekOffset
        displayTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                let elapsed = Date().timeIntervalSince(startTime)
                self.currentTime = min(startOffset + elapsed, self.duration)
                if self.currentTime >= self.duration {
                    self.pause()
                }
            }
        }
    }

    private func stopDisplayTimer() {
        displayTimer?.invalidate()
        displayTimer = nil
    }
}
