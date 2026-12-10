import AVFoundation
import Combine

/// メトロノーム設定（bpm は元音源のテンポ基準、baseOffset = 最初の拍の位置・秒）
struct MetronomeConfig: Equatable {
    var bpm: Double = 120
    var beatsPerBar = 4
    var nudgeMs: Double = 0
    var baseOffset: Double = 0
}

/// 全機能共通の再生エンジン（キー・テンポ変更とメトロノームに対応）
@MainActor
final class PlayerEngine: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoaded = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0

    @Published var pitchSemitones: Float = 0 { didSet { timePitch.pitch = pitchSemitones * 100 } }
    @Published var rate: Float = 1 { didSet { timePitch.rate = min(max(rate, 0.25), 4) } }
    @Published var metronomeOn = false { didSet { updateClickVolume() } }
    @Published var metronomeVolume: Float = 0.8 { didSet { updateClickVolume() } }
    @Published var metronome = MetronomeConfig() {
        didSet { if metronome != oldValue { applyMetronome() } }
    }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let clickNode = AVAudioPlayerNode()
    private let submix = AVAudioMixerNode()
    private let timePitch = AVAudioUnitTimePitch()

    private var file: AVAudioFile?
    private var sampleRate: Double = 44_100
    private var startFrame: AVAudioFramePosition = 0
    private var generation = 0
    private var timer: Timer?
    private var clickSchedule: ClickSchedule?
    private var accentClick: AVAudioPCMBuffer?
    private var normalClick: AVAudioPCMBuffer?

    init() {
        for node in [player, clickNode, submix, timePitch] as [AVAudioNode] {
            engine.attach(node)
        }
        applyMetronome()
    }

    /// 解析結果からメトロノームの初期値を設定
    func configureMetronome(bpm: Double, baseOffset: Double) {
        metronome.bpm = bpm
        metronome.baseOffset = baseOffset
    }

    func load(url: URL) throws {
        stopNodes()
        stopTimer()
        engine.stop()
        isPlaying = false

        let newFile = try AVAudioFile(forReading: url)
        let format = newFile.processingFormat
        file = newFile
        sampleRate = format.sampleRate
        accentClick = ClickGenerator.buffer(format: format, accent: true)
        normalClick = ClickGenerator.buffer(format: format, accent: false)

        engine.connect(player, to: submix, format: format)
        engine.connect(clickNode, to: submix, format: format)
        engine.connect(submix, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()

        updateClickVolume()
        duration = Double(newFile.length) / sampleRate
        startFrame = 0
        currentTime = 0
        isLoaded = true
    }

    func teardown() {
        stopNodes()
        stopTimer()
        engine.stop()
        isPlaying = false
        isLoaded = false
    }

    private func applyMetronome() {
        setClickSchedule(ClickSchedule(bpm: metronome.bpm,
                                       offset: metronome.baseOffset + metronome.nudgeMs / 1000,
                                       beatsPerBar: metronome.beatsPerBar))
    }

    private func setClickSchedule(_ schedule: ClickSchedule?) {
        guard schedule != clickSchedule else { return }
        clickSchedule = schedule
        if isPlaying { seek(to: Double(currentFrame()) / sampleRate) }
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard let file, isLoaded, !isPlaying else { return }
        if startFrame >= file.length { startFrame = 0 }
        if !engine.isRunning { try? engine.start() }
        schedule(from: startFrame)
        let start = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
        player.play(at: start)
        clickNode.play(at: start)
        isPlaying = true
        startTimer()
    }

    func pause() {
        guard isPlaying else { return }
        startFrame = currentFrame()
        stopNodes()
        stopTimer()
        isPlaying = false
        currentTime = Double(startFrame) / sampleRate
    }

    func seek(to seconds: TimeInterval) {
        guard let file else { return }
        let wasPlaying = isPlaying
        stopNodes()
        isPlaying = false
        let target = min(max(0, seconds), duration)
        startFrame = min(AVAudioFramePosition(target * sampleRate), file.length)
        currentTime = Double(startFrame) / sampleRate
        if wasPlaying { play() } else { stopTimer() }
    }

    func skip(_ delta: TimeInterval) {
        let now = isPlaying ? Double(currentFrame()) / sampleRate : currentTime
        seek(to: now + delta)
    }

    // MARK: - Private

    private func updateClickVolume() {
        clickNode.volume = metronomeOn ? metronomeVolume : 0
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let file else { return }
        generation += 1
        let gen = generation
        let count = AVAudioFrameCount(max(0, file.length - frame))
        guard count > 0 else { return }
        player.scheduleSegment(file, startingFrame: frame, frameCount: count, at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.didFinish()
            }
        }
        if let clickSchedule, let accentClick, let normalClick {
            ClickGenerator.schedule(clickSchedule, on: clickNode, accent: accentClick, normal: normalClick,
                                    sampleRate: sampleRate, from: Double(frame) / sampleRate, until: duration)
        }
    }

    private func didFinish() {
        stopNodes()
        stopTimer()
        isPlaying = false
        startFrame = file?.length ?? 0
        currentTime = duration
    }

    private func stopNodes() {
        generation += 1
        player.stop()
        clickNode.stop()
    }

    private func currentFrame() -> AVAudioFramePosition {
        guard let file,
              let nodeTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else { return startFrame }
        return min(startFrame + max(0, playerTime.sampleTime), file.length)
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.currentTime = Double(self.currentFrame()) / self.sampleRate
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
