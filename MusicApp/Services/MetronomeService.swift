import Foundation
import AVFoundation

/// M3: 3.4 メトロノーム（高精度版）
///
/// 旧実装はTimerで次の拍をスケジューリングしていたが、Timerはメインスレッドの
/// 負荷やRunLoopの遅延を受けるため、数十ms単位のジッターが発生し精度が悪かった。
///
/// 新実装は AVAudioEngine のサンプル精度スケジューリングを使う:
/// - クリック音バッファを「このサンプルフレームで再生開始」という絶対時刻(AVAudioTime)付きで
///   オーディオスレッドのキューに事前投入する
/// - 一度に数拍分(lookahead)をまとめて予約し、再生中に次の分を追加投入し続ける
/// - これにより再生タイミングはオーディオクロックに同期し、OSのスケジューリング遅延を受けない
final class MetronomeService {

    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var clickBuffer: AVAudioPCMBuffer?
    private var accentClickBuffer: AVAudioPCMBuffer?
    private(set) var settings = MetronomeSettings()

    private var sampleRate: Double = 44_100
    private var nextBeatSampleTime: AVAudioFramePosition = 0
    private var beatIndexInBar: Int = 0
    private var isRunning = false
    private var schedulingQueue: DispatchSourceTimer?

    private let beatsPerBar = 4
    private let lookaheadBeats = 8 // 一度に先読みしてスケジュールする拍数

    /// メトロノームを指定のAVAudioEngineに接続してセットアップする
    func setup(engine: AVAudioEngine, format: AVAudioFormat) {
        self.engine = engine
        self.sampleRate = format.sampleRate
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        self.playerNode = player
        self.clickBuffer = makeClickBuffer(format: format, frequency: 1500, accent: false)
        self.accentClickBuffer = makeClickBuffer(format: format, frequency: 2200, accent: true)
    }

    func updateSettings(_ newSettings: MetronomeSettings) {
        settings = newSettings
    }

    /// メトロノーム再生開始。BPM同期設定時は estimatedBPM を使用する。
    func start(estimatedBPM: Double?) {
        guard settings.isEnabled, let player = playerNode, let engine = engine else { return }
        guard !isRunning else { return }

        if !engine.isRunning {
            try? engine.start()
        }

        let bpm = settings.syncWithEstimatedBPM ? (estimatedBPM ?? settings.bpm) : settings.bpm
        let framesPerBeat = AVAudioFramePosition((60.0 / bpm) * sampleRate)

        if player.lastRenderTime == nil {
            player.play()
        }

        // エンジンのオーディオクロック(lastRenderTime)を起点に、サンプル精度で
        // 開始位置を決める。lastRenderTimeがまだ取得できない場合は、次の
        // レンダーサイクルで確実に間に合うよう少し先の時刻にフォールバックする。
        let baseSampleTime: AVAudioFramePosition
        if let renderTime = player.lastRenderTime, renderTime.isSampleTimeValid {
            baseSampleTime = renderTime.sampleTime
        } else {
            baseSampleTime = 0
        }
        nextBeatSampleTime = baseSampleTime + Int64(sampleRate * 0.1) // 100ms先から開始
        beatIndexInBar = 0
        isRunning = true

        // framesPerBeatをクロージャに持たせて、先読みスケジューリングを繰り返す
        scheduleLookaheadBeats(framesPerBeat: framesPerBeat)

        // 再生中、バッファが尽きないよう定期的に先読みを追加する（オーディオスレッドではなく管理用）
        let queue = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        let intervalSeconds = (Double(framesPerBeat) / sampleRate) * Double(lookaheadBeats) / 2
        queue.schedule(deadline: .now() + intervalSeconds, repeating: intervalSeconds)
        queue.setEventHandler { [weak self] in
            self?.scheduleLookaheadBeats(framesPerBeat: framesPerBeat)
        }
        queue.resume()
        schedulingQueue = queue
    }

    func stop() {
        isRunning = false
        schedulingQueue?.cancel()
        schedulingQueue = nil
        playerNode?.stop()
    }

    /// 先読み分の拍を、絶対サンプル時刻付きでスケジュールする。
    /// オーディオスレッドが実際に再生するタイミングはこのサンプル時刻に従うため、
    /// Timerのジッターの影響を受けない。
    private func scheduleLookaheadBeats(framesPerBeat: AVAudioFramePosition) {
        guard let player = playerNode, isRunning else { return }

        for _ in 0..<lookaheadBeats {
            let isAccent = beatIndexInBar == 0
            guard let buffer = isAccent ? accentClickBuffer : clickBuffer else { continue }

            let beatTime = AVAudioTime(sampleTime: nextBeatSampleTime, atRate: sampleRate)
            player.scheduleBuffer(buffer, at: beatTime, options: [], completionHandler: nil)

            nextBeatSampleTime += framesPerBeat
            beatIndexInBar = (beatIndexInBar + 1) % beatsPerBar
        }
    }

    /// クリック音バッファを生成する。アクセント拍(各小節の先頭)は高めの周波数にする。
    private func makeClickBuffer(format: AVAudioFormat, frequency: Double, accent: Bool) -> AVAudioPCMBuffer? {
        let clickDuration = 0.02
        let frameCount = AVAudioFrameCount(clickDuration * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return nil }
        buffer.frameLength = frameCount

        let amplitude: Float = accent ? 1.0 : 0.7

        for channel in 0..<Int(format.channelCount) {
            guard let data = buffer.floatChannelData?[channel] else { continue }
            for i in 0..<Int(frameCount) {
                let t = Double(i) / format.sampleRate
                let envelope = 1.0 - (Double(i) / Double(frameCount))
                data[i] = Float(sin(2.0 * Double.pi * frequency * t) * envelope) * amplitude
            }
        }
        return buffer
    }
}
