import AVFoundation
import Combine

/// メトロノーム設定（bpm は元音源のテンポ基準、baseOffset = 最初の拍の位置・秒）
struct MetronomeConfig: Equatable {
    var bpm: Double = 120
    var beatsPerBar = 4
    var nudgeMs: Double = 0
    var baseOffset: Double = 0

    var beatInterval: Double { 60 / max(bpm, 1) }
}

/// 全機能共通の再生エンジン（複数トラック同時再生・キー/テンポ変更・メトロノーム）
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
    private let clickNode = AVAudioPlayerNode()
    private let submix = AVAudioMixerNode()
    private let timePitch = AVAudioUnitTimePitch()

    private var players: [AVAudioPlayerNode] = []
    private var files: [AVAudioFile] = []
    private var length: AVAudioFramePosition = 0
    private var sampleRate: Double = 44_100
    private var startFrame: AVAudioFramePosition = 0
    private var generation = 0
    private var timer: Timer?
    private var clickSchedule: ClickSchedule?
    private var accentClick: AVAudioPCMBuffer?
    private var normalClick: AVAudioPCMBuffer?

    private var tapPhases: [Double] = []
    private var lastTap: Date?

    init() {
        for node in [clickNode, submix, timePitch] as [AVAudioNode] {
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
        try load(urls: [url])
    }

    /// 複数トラック（分離したパートなど）を同時再生用に読み込む
    func load(urls: [URL]) throws {
        stopNodes()
        stopTimer()
        engine.stop()
        isPlaying = false

        let newFiles = try urls.map { try AVAudioFile(forReading: $0) }
        guard let first = newFiles.first else { throw AudioLoaderError.unsupported }
        let format = first.processingFormat

        for player in players { engine.detach(player) }
        players = newFiles.map { _ in AVAudioPlayerNode() }
        for player in players {
            engine.attach(player)
            engine.connect(player, to: submix, format: format)
        }

        files = newFiles
        length = newFiles.map(\.length).max() ?? 0
        sampleRate = format.sampleRate
        accentClick = ClickGenerator.buffer(format: format, accent: true)
        normalClick = ClickGenerator.buffer(format: format, accent: false)

        engine.connect(clickNode, to: submix, format: format)
        engine.connect(submix, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()

        updateClickVolume()
        duration = Double(length) / sampleRate
        startFrame = 0
        currentTime = 0
        isLoaded = true
    }

    func setTrackVolume(_ index: Int, _ volume: Float) {
        guard players.indices.contains(index) else { return }
        players[index].volume = volume
    }

    func teardown() {
        stopNodes()
        stopTimer()
        engine.stop()
        isPlaying = false
        isLoaded = false
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard isLoaded, !isPlaying, length > 0 else { return }
        if startFrame >= length { startFrame = 0 }
        if !engine.isRunning { try? engine.start() }
        schedule(from: startFrame)
        // 全トラックを同じ時刻に鳴らし始める。
        // 開始時刻が近すぎると、トラックが多いとき（楽器分離の6パート）に後半のトラックの準備が間に合わず
        // 遅れて鳴り始め、先頭のトラック（Vocal）だけ先に走って聞こえるため、先に全トラックを準備して余裕を持たせる
        for player in players { player.prepare(withFrameCount: 8192) }
        clickNode.prepare(withFrameCount: 8192)
        let lead = 0.15 + 0.03 * Double(players.count)
        let start = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: lead))
        for player in players { player.play(at: start) }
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
        guard isLoaded else { return }
        let wasPlaying = isPlaying
        stopNodes()
        isPlaying = false
        let target = min(max(0, seconds), duration)
        startFrame = min(AVAudioFramePosition(target * sampleRate), length)
        currentTime = Double(startFrame) / sampleRate
        if wasPlaying { play() } else { stopTimer() }
    }

    func skip(_ delta: TimeInterval) {
        seek(to: playbackPosition() + delta)
    }

    // MARK: - 拍の位置合わせ

    /// 拍の位置を ms 単位でずらす（1拍の範囲に折り返す）
    func shiftNudge(ms: Double) {
        metronome.nudgeMs = wrappedNudge(metronome.nudgeMs + ms)
    }

    /// 再生中に曲の拍に合わせてタップ → 直近数回の平均位置にメトロノームを合わせる
    func tapBeat() {
        guard isPlaying else { return }
        let session = AVAudioSession.sharedInstance()
        // 耳に届くまでの遅れを差し引く（曲の時間軸に換算）
        let latency = (session.outputLatency + session.ioBufferDuration) * Double(rate)
        let time = playbackPosition() - latency
        let interval = metronome.beatInterval

        let now = Date()
        if let lastTap, now.timeIntervalSince(lastTap) > 2.5 { tapPhases.removeAll() }
        lastTap = now

        var phase = time.truncatingRemainder(dividingBy: interval) / interval
        if phase < 0 { phase += 1 }
        tapPhases.append(phase)
        if tapPhases.count > 6 { tapPhases.removeFirst() }

        // 位相の平均（拍の境目をまたいでも正しく平均できるよう円周平均）
        let x = tapPhases.reduce(0) { $0 + cos($1 * 2 * .pi) }
        let y = tapPhases.reduce(0) { $0 + sin($1 * 2 * .pi) }
        var mean = atan2(y, x) / (2 * .pi)
        if mean < 0 { mean += 1 }

        let diff = mean * interval - metronome.baseOffset
        metronome.nudgeMs = wrappedNudge((diff * 1000).rounded())
    }

    private func wrappedNudge(_ ms: Double) -> Double {
        let interval = metronome.beatInterval * 1000
        return (ms - (ms / interval).rounded() * interval).rounded()
    }

    // MARK: - Private

    private func playbackPosition() -> TimeInterval {
        isPlaying ? Double(currentFrame()) / sampleRate : currentTime
    }

    private func updateClickVolume() {
        clickNode.volume = metronomeOn ? metronomeVolume : 0
    }

    private func applyMetronome() {
        setClickSchedule(ClickSchedule(bpm: metronome.bpm,
                                       offset: metronome.baseOffset + metronome.nudgeMs / 1000,
                                       beatsPerBar: metronome.beatsPerBar))
    }

    private func setClickSchedule(_ schedule: ClickSchedule?) {
        guard schedule != clickSchedule else { return }
        clickSchedule = schedule
        if isPlaying { rescheduleClicks() }
    }

    /// 曲は止めずに、メトロノームのクリックだけを予約し直す
    private func rescheduleClicks() {
        guard let player = players.first,
              let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else {
            seek(to: Double(currentFrame()) / sampleRate)
            return
        }
        // 少し先の時点からクリックを鳴らし直す（ノードの時間軸は曲のフレームと同じ速さで進む）
        let lead = AVAudioFramePosition(0.12 * sampleRate * Double(max(rate, 0.25)))
        let musicFrame = startFrame + max(0, playerTime.sampleTime) + lead
        let restart = AVAudioTime(sampleTime: nodeTime.sampleTime + lead, atRate: sampleRate)

        clickNode.stop()
        if let clickSchedule, let accentClick, let normalClick {
            ClickGenerator.schedule(clickSchedule, on: clickNode, accent: accentClick, normal: normalClick,
                                    sampleRate: sampleRate, from: Double(musicFrame) / sampleRate, until: duration)
        }
        clickNode.play(at: restart)
    }

    private func schedule(from frame: AVAudioFramePosition) {
        generation += 1
        let gen = generation
        let longest = files.indices.max { files[$0].length < files[$1].length }
        for (index, file) in files.enumerated() {
            let count = AVAudioFrameCount(max(0, file.length - frame))
            guard count > 0 else { continue }
            let isLongest = index == longest
            players[index].scheduleSegment(file, startingFrame: frame, frameCount: count, at: nil,
                                           completionCallbackType: .dataPlayedBack) { [weak self] _ in
                guard isLongest else { return }
                Task { @MainActor in
                    guard let self, self.generation == gen else { return }
                    self.didFinish()
                }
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
        startFrame = length
        currentTime = duration
    }

    private func stopNodes() {
        generation += 1
        for player in players { player.stop() }
        clickNode.stop()
    }

    private func currentFrame() -> AVAudioFramePosition {
        guard let player = players.first,
              let nodeTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else { return startFrame }
        return min(startFrame + max(0, playerTime.sampleTime), length)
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
