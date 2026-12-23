import AVFoundation
import Combine
import UIKit
import MediaPlayer

/// メトロノーム設定（bpm は元音源のテンポ基準、baseOffset = 曲の最初の音の位置・秒）
/// 無音カット・カウントと同じく、曲の最初の音を1拍目としてクリックを並べる
struct MetronomeConfig: Equatable {
    var bpm: Double = 120
    var beatsPerBar = 4
    var baseOffset: Double = 0
    /// アクセントの位置（0〜beatsPerBar-1 拍ずらす）
    var accentShift = 0
    /// 拍そのものを半拍ずらす（曲の拍が裏に来てしまうとき用）
    var halfBeatShift = false

    var beatInterval: Double { 60 / max(bpm, 1) }
}

/// 全機能共通の再生エンジン（複数トラック同時再生・キー/テンポ変更・メトロノーム）
@MainActor
final class PlayerEngine: ObservableObject {
    @Published private(set) var isPlaying = false {
        didSet {
            Self.updateIdleTimer(wasPlaying: oldValue, isPlaying: isPlaying)
            updateNowPlayingInfo()
        }
    }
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
    /// ロック画面・コントロールセンターに出す曲名（画面側が source.name を渡す）
    var nowPlayingTitle: String?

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
    /// 画面ごとの再生位置（同じ音を読み込み直したら、閉じたときの位置から再開する）。
    /// 画面を作り直しても残るよう、エンジンの外に置く
    private static var resumeFrames: [[URL]: AVAudioFramePosition] = [:]
    private var loadedURLs: [URL] = []
    private var watchdog: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init() {
        for node in [clickNode, submix, timePitch] as [AVAudioNode] {
            engine.attach(node)
        }
        applyMetronome()
        setupRemoteCommands()
        // 出力先の変更や割り込み（重い処理・他アプリ）でエンジンが止まったら立て直す
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                            queue: .main) { [weak self] _ in
            Task { @MainActor in self?.recoverEngine() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            Task { @MainActor in self?.recoverEngine() }
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: - ロック画面・コントロールセンター

    private func setupRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [weak self] _ in self?.play(); return .success }
        commands.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        commands.skipForwardCommand.preferredIntervals = [5]
        commands.skipForwardCommand.addTarget { [weak self] _ in self?.skip(5); return .success }
        commands.skipBackwardCommand.preferredIntervals = [5]
        commands.skipBackwardCommand.addTarget { [weak self] _ in self?.skip(-5); return .success }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: event.positionTime)
            return .success
        }
    }

    /// 再生状態・位置・曲名をロック画面・コントロールセンターに反映する
    private func updateNowPlayingInfo() {
        guard isLoaded, nowPlayingTitle != nil else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [MPMediaItemPropertyTitle: nowPlayingTitle ?? ""]
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = isPlaying ? Double(currentFrame()) / sampleRate : currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(rate) : 0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Double(rate)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// 解析結果からメトロノームの初期値を設定
    func configureMetronome(bpm: Double, baseOffset: Double) {
        metronome.bpm = bpm
        metronome.baseOffset = baseOffset
    }

    func load(url: URL, title: String? = nil) throws {
        try load(urls: [url], title: title)
    }

    /// 複数トラック（分離したパートなど）を同時再生用に読み込む
    func load(urls: [URL], title: String? = nil) throws {
        if let title { nowPlayingTitle = title }
        // 同じ音を読み込み直すとき（タブを切り替えて戻ったときなど）は位置を引き継ぐ
        let resume = Self.resumeFrames[urls] ?? 0
        stopNodes()
        stopTimer()
        engine.stop()
        isPlaying = false

        try? AVAudioSession.sharedInstance().setActive(true)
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
        startFrame = min(resume, length)
        currentTime = Double(startFrame) / sampleRate
        loadedURLs = urls
        isLoaded = true
        updateNowPlayingInfo()
    }

    /// 曲なしでクリックだけ鳴らす（練習タブのメトロノームを音源なしで使うとき）。
    /// 長さは 30 分で、最後まで行ったら頭に戻って鳴り続ける
    func loadFree(duration seconds: Double = 1800) throws {
        stopNodes()
        stopTimer()
        engine.stop()
        isPlaying = false
        try? AVAudioSession.sharedInstance().setActive(true)

        let format = AudioLoader.targetFormat
        for player in players { engine.detach(player) }
        players = []
        files = []
        sampleRate = format.sampleRate
        length = AVAudioFramePosition(seconds * sampleRate)
        accentClick = ClickGenerator.buffer(format: format, accent: true)
        normalClick = ClickGenerator.buffer(format: format, accent: false)

        engine.connect(clickNode, to: submix, format: format)
        engine.connect(submix, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()

        updateClickVolume()
        duration = seconds
        startFrame = 0
        currentTime = 0
        loadedURLs = []
        isLoaded = true
    }

    /// 再生位置を測るノード（曲がないときはクリックのノード）
    private var timeNode: AVAudioPlayerNode { players.first ?? clickNode }

    func setTrackVolume(_ index: Int, _ volume: Float) {
        guard players.indices.contains(index) else { return }
        players[index].volume = volume
    }

    func teardown() {
        if isLoaded, !loadedURLs.isEmpty { Self.resumeFrames[loadedURLs] = isPlaying ? currentFrame() : startFrame }
        watchdog?.cancel()
        watchdog = nil
        stopNodes()
        stopTimer()
        engine.stop()
        isPlaying = false
        isLoaded = false
        nowPlayingTitle = nil
        updateNowPlayingInfo()
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard isLoaded, !isPlaying, length > 0 else { return }
        if startFrame >= length { startFrame = 0 }
        if !engine.isRunning {
            try? AVAudioSession.sharedInstance().setActive(true)
            try? engine.start()
        }
        startNodes()
    }

    private func startNodes() {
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
        watchForSilence()
    }

    /// 再生を始めても音が進まない（エンジンが実際には動いていない）ときは、エンジンを立て直して鳴らし直す
    private func watchForSilence() {
        watchdog?.cancel()
        let gen = generation
        watchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled, self.isPlaying, self.generation == gen else { return }
            let rendering = self.timeNode.lastRenderTime.map { $0.isSampleTimeValid } ?? false
            if !rendering || self.currentFrame() == self.startFrame {
                self.restartEngine()
            }
        }
    }

    private func recoverEngine() {
        guard isLoaded, !engine.isRunning || isPlaying else { return }
        restartEngine()
    }

    private func restartEngine() {
        let wasPlaying = isPlaying
        if wasPlaying { startFrame = currentFrame() }
        stopNodes()
        stopTimer()
        isPlaying = false
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(true)
        engine.prepare()
        guard (try? engine.start()) != nil else { return }
        if wasPlaying {
            // 立て直しても鳴らない場合に何度も繰り返さないよう、見張りは付けずに一度だけ鳴らし直す
            schedule(from: startFrame)
            for player in players { player.play() }
            clickNode.play()
            isPlaying = true
            startTimer()
        }
    }

    func pause() {
        guard isPlaying else { return }
        watchdog?.cancel()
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
        updateNowPlayingInfo()
    }

    func skip(_ delta: TimeInterval) {
        seek(to: playbackPosition() + delta)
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
                                       offset: metronome.baseOffset
                                           + (metronome.halfBeatShift ? metronome.beatInterval / 2 : 0),
                                       beatsPerBar: metronome.beatsPerBar,
                                       accentShift: metronome.accentShift))
    }

    private func setClickSchedule(_ schedule: ClickSchedule?) {
        guard schedule != clickSchedule else { return }
        clickSchedule = schedule
        if isPlaying { rescheduleClicks() }
    }

    // MARK: - クリック（少し先の分だけ順に予約する）
    //
    // 以前は設定を変えるたびにクリックのノードを止めて全部予約し直していたため、変えた瞬間に音が途切れていた。
    // いまはノードを止めずに「0.3 秒先まで」だけを順に予約していく。設定を変えると、すでに予約した分
    // （最大 0.3 秒）を鳴らしたあと、次のクリックから新しいテンポ・位置になる

    /// 最後に予約したクリックの時刻（曲の中の秒）。nil = まだ予約していない
    private var lastClickTime: Double?
    /// 曲なしのときの拍の番号（アクセントの位置に使う）
    private var freeBeatIndex = 0
    private static let clickLookahead = 0.3

    /// 設定が変わったとき：止めずに、この先の分を新しい設定で予約していく
    private func rescheduleClicks() {
        fillClicks()
    }

    /// 再生を始める位置で、クリックの予約を最初からやり直す（ノードは止めてある前提）
    private func resetClicks(from frame: AVAudioFramePosition) {
        lastClickTime = nil
        freeBeatIndex = 0
        fillClicks(now: Double(frame) / sampleRate)
    }

    /// now（曲の中の秒）から少し先までのクリックを予約する
    private func fillClicks(now explicitNow: Double? = nil) {
        guard let schedule = clickSchedule, schedule.bpm > 0,
              let accentClick, let normalClick else { return }
        let now = explicitNow ?? Double(currentFrame()) / sampleRate
        let horizon = now + Self.clickLookahead * Double(max(rate, 0.25))
        let interval = 60 / schedule.bpm
        let isFree = players.isEmpty
        // ノードの時間軸での「今」（これより前には予約できない）
        let nodeNow = AVAudioFramePosition(now * sampleRate) - startFrame

        // 念のための上限（0.3 秒先までなら BPM 300 でも 2〜3 個しか予約しない）
        for _ in 0..<64 {
            let t: Double
            let accent: Bool
            if isFree {
                // 曲なし：直前のクリックから今のテンポの間隔で（テンポを変えても拍が飛ばない）
                t = lastClickTime.map { $0 + interval } ?? now
                accent = ClickGenerator.isAccent(freeBeatIndex - schedule.accentShift, beatsPerBar: schedule.beatsPerBar)
            } else {
                // 曲あり：曲の最初の音を基準にした拍の位置のうち、直前のクリックより後のもの。
                // 割り算の誤差で「直前と同じ拍」がまた選ばれると無限に予約し続けて固まるので、
                // 直前より 1ms 以上後になるまで拍を進める
                let after = lastClickTime ?? (now - 1e-6)
                var k = Int(floor((after - schedule.offset) / interval)) + 1
                if schedule.offset + Double(k) * interval < 0 { k = Int(ceil(-schedule.offset / interval)) }
                if let last = lastClickTime {
                    while schedule.offset + Double(k) * interval <= last + 0.001 { k += 1 }
                }
                t = schedule.offset + Double(k) * interval
                accent = ClickGenerator.isAccent(k - schedule.accentShift, beatsPerBar: schedule.beatsPerBar)
            }
            if t > horizon || t >= duration { break }
            lastClickTime = t
            if isFree { freeBeatIndex += 1 }
            let when = AVAudioFramePosition((t * sampleRate).rounded()) - startFrame
            guard when >= nodeNow else { continue }
            clickNode.scheduleBuffer(accent ? accentClick : normalClick,
                                     at: AVAudioTime(sampleTime: when, atRate: sampleRate),
                                     options: [], completionHandler: nil)
        }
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
        resetClicks(from: frame)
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
        let player = timeNode
        guard let nodeTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else { return startFrame }
        return min(startFrame + max(0, playerTime.sampleTime), length)
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                let frame = self.currentFrame()
                // 曲なしのときは終わりまで来たら頭から鳴らし続ける
                if self.players.isEmpty && frame >= self.length {
                    self.seek(to: 0)
                    return
                }
                self.currentTime = Double(frame) / self.sampleRate
                self.fillClicks()
            }
        }
        // ホイールでBPMを回している間（スクロール中）も止まらないように .common で動かす
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - スリープ防止（どれか1つでも再生中ならスリープしない）

    private static var playingCount = 0

    private static func updateIdleTimer(wasPlaying: Bool, isPlaying: Bool) {
        guard wasPlaying != isPlaying else { return }
        playingCount += isPlaying ? 1 : -1
        playingCount = max(0, playingCount)
        UIApplication.shared.isIdleTimerDisabled = playingCount > 0
    }
    // teardown() が isPlaying = false を設定するので、画面が閉じるときはそこでカウントが戻る
}
