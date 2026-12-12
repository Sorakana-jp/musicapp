import Accelerate
import Foundation

/// 分離したボーカルから地声・裏声それぞれの最高音・最低音を推定する
///
/// 1. YIN で基本周波数（音の高さ）を推定。自信のないフレームは使わない
/// 2. 音の高さが安定して続く区間だけを残す（息・子音・誤検出を除外）
/// 3. 区間ごとに倍音の出方（H1-H2・倍音の豊かさ）で地声/裏声を判定。どちらとも言えない区間は分類しない
/// 4. ある程度の長さ歌われた音だけを使って最高音・最低音を出す（一瞬の外れ値を除外）
enum VocalRangeAnalyzer {
    private static let decimation = 4          // 44.1kHz → 11.025kHz
    private static let frameSize = 1024        // 約93ms
    private static let hop = 128               // 約11.6ms
    private static let minF0 = 65.0            // C2 付近
    private static let maxF0 = 1400.0          // F6 付近

    static func analyze(vocals url: URL, sourceID: UUID) throws -> VocalRangeResult {
        let (samples, sampleRate) = try MonoReader.read(url: url, decimation: decimation)
        let frames = trackPitch(samples, sampleRate: sampleRate)
        let runs = stableRuns(frames)
        let classified = classify(runs, frames: frames, samples: samples, sampleRate: sampleRate)

        var chestNotes: [Int] = [], falsettoNotes: [Int] = []
        var voiced = 0, unknown = 0
        for run in classified {
            let notes = run.indices.map { Int(frames[$0].midi!.rounded()) }
            voiced += notes.count
            switch run.kind {
            case .chest: chestNotes += notes
            case .falsetto: falsettoNotes += notes
            case .unknown: unknown += notes.count
            }
        }
        let frameSeconds = Double(hop) / sampleRate
        return VocalRangeResult(
            sourceID: sourceID,
            chest: range(of: chestNotes),
            falsetto: range(of: falsettoNotes),
            voicedSeconds: Double(voiced) * frameSeconds,
            unknownRatio: voiced > 0 ? Double(unknown) / Double(voiced) : 0
        )
    }

    // MARK: - 1. 音の高さ

    struct Frame {
        let center: Int
        let midi: Double?
    }

    private static func trackPitch(_ samples: [Float], sampleRate: Double) -> [Frame] {
        guard samples.count > frameSize else { return [] }
        let yin = YIN(size: frameSize, sampleRate: sampleRate, minF0: minF0, maxF0: maxF0)

        // 音量ゲート：曲中の大きい部分から -35dB 以下は無声とみなす
        var rms: [Float] = []
        var start = 0
        while start + frameSize <= samples.count {
            var value: Float = 0
            samples.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + start, 1, &value, vDSP_Length(frameSize)) }
            rms.append(value)
            start += hop
        }
        let sorted = rms.sorted()
        let loud = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let gate = max(1e-4, loud * powf(10, -35 / 20))

        var frames: [Frame] = []
        frames.reserveCapacity(rms.count)
        samples.withUnsafeBufferPointer { pointer in
            for (i, level) in rms.enumerated() {
                let s = i * hop
                var midi: Double?
                if level >= gate, let (f0, confidence) = yin.detect(pointer.baseAddress! + s), confidence >= 0.85 {
                    midi = 69 + 12 * log2(f0 / 440)
                }
                frames.append(Frame(center: s + frameSize / 2, midi: midi))
            }
        }
        return frames
    }

    // MARK: - 2. 安定区間

    /// 隣のフレームとの差が小さいまま続く区間（約0.12秒以上）
    private static func stableRuns(_ frames: [Frame]) -> [[Int]] {
        var runs: [[Int]] = []
        var current: [Int] = []
        func flush() {
            if current.count >= 10 { runs.append(current) }
            current = []
        }
        for (i, frame) in frames.enumerated() {
            guard let midi = frame.midi else { flush(); continue }
            if let last = current.last, let prev = frames[last].midi, abs(midi - prev) > 0.8 {
                flush()   // 急な跳躍（オクターブ誤検出など）で区切る
            }
            current.append(i)
        }
        flush()
        return runs
    }

    // MARK: - 3. 地声・裏声

    enum Kind { case chest, falsetto, unknown }

    struct ClassifiedRun {
        let indices: [Int]
        let kind: Kind
    }

    private static func classify(_ runs: [[Int]], frames: [Frame], samples: [Float],
                                 sampleRate: Double) -> [ClassifiedRun] {
        let size = 2048
        let fft = FFTHelper(size: size)
        var power = [Float](repeating: 0, count: size / 2)
        let binHz = sampleRate / Double(size)

        return runs.map { run in
            var scores: [Double] = []
            for index in stride(from: 0, to: run.count, by: 4) {
                let frame = frames[run[index]]
                guard let midi = frame.midi else { continue }
                let start = frame.center - size / 2
                guard start >= 0, start + size <= samples.count else { continue }
                fft.power(samples, start: start, into: &power)
                let f0 = 440 * pow(2, (midi - 69) / 12)

                func harmonic(_ k: Int) -> Double? {
                    let f = f0 * Double(k)
                    guard f < sampleRate / 2 - 100 else { return nil }
                    let center = f / binHz
                    let width = max(2.0, center * 0.03)
                    let lo = max(1, Int(center - width)), hi = min(power.count - 1, Int(center + width))
                    guard lo <= hi else { return nil }
                    return Double(power[lo...hi].max() ?? 0)
                }
                guard let h1 = harmonic(1), let h2 = harmonic(2), h1 > 0, h2 > 0 else { continue }
                var upper = 0.0
                for k in 2...8 { upper += harmonic(k) ?? 0 }
                let h1h2 = 10 * log10(h1 / h2)                  // 裏声は基音が強く大きくなる
                let richness = 10 * log10(max(upper, 1e-12) / h1) // 地声は倍音が豊かで大きくなる
                scores.append(h1h2 - 0.7 * richness)
            }
            guard scores.count >= 2 else { return ClassifiedRun(indices: run, kind: .unknown) }
            let score = scores.sorted()[scores.count / 2]
            // 中間は無理に分類しない
            let kind: Kind = score > 7 ? .falsetto : (score < 1 ? .chest : .unknown)
            return ClassifiedRun(indices: run, kind: kind)
        }
    }

    // MARK: - 4. 音域

    /// 合計で約0.2秒以上（かつ全体の0.5%以上）歌われた音だけを使う
    private static func range(of notes: [Int]) -> NoteRange? {
        guard !notes.isEmpty else { return nil }
        var counts: [Int: Int] = [:]
        for note in notes { counts[note, default: 0] += 1 }
        let required = max(17, Int(Double(notes.count) * 0.005))
        let reliable = counts.filter { $0.value >= required }.map(\.key)
        guard let low = reliable.min(), let high = reliable.max() else { return nil }
        return NoteRange(lowest: low, highest: high)
    }
}

/// YIN による基本周波数推定（自己相関は FFT で計算）
final class YIN {
    private let size: Int
    private let fftSize: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let sampleRate: Double
    private let minLag: Int
    private let maxLag: Int
    private let threshold: Float = 0.15

    private var padded: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var acf: [Float]
    private var energy: [Double]
    private var cmnd: [Float]

    init(size: Int, sampleRate: Double, minF0: Double, maxF0: Double) {
        self.size = size
        fftSize = size * 2
        log2n = vDSP_Length(log2(Double(fftSize)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        self.sampleRate = sampleRate
        minLag = max(2, Int(sampleRate / maxF0))
        maxLag = min(size / 2, Int(sampleRate / minF0) + 1)
        padded = [Float](repeating: 0, count: fftSize)
        real = [Float](repeating: 0, count: fftSize / 2)
        imag = [Float](repeating: 0, count: fftSize / 2)
        acf = [Float](repeating: 0, count: fftSize)
        energy = [Double](repeating: 0, count: size + 1)
        cmnd = [Float](repeating: 1, count: size / 2 + 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// 戻り値: (周波数 Hz, 信頼度 0〜1)。周期性がはっきりしないときは nil
    func detect(_ frame: UnsafePointer<Float>) -> (Double, Double)? {
        let half = fftSize / 2
        for i in 0..<size { padded[i] = frame[i] }
        for i in size..<fftSize { padded[i] = 0 }
        for i in 0..<size { energy[i + 1] = energy[i] + Double(padded[i] * padded[i]) }
        guard energy[size] > 1e-8 else { return nil }

        // 自己相関 = 逆FFT(|FFT|^2)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                padded.withUnsafeBufferPointer { p in
                    p.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                let dc = rp[0] * rp[0], nyquist = ip[0] * ip[0]
                for k in 1..<half {
                    rp[k] = rp[k] * rp[k] + ip[k] * ip[k]
                    ip[k] = 0
                }
                rp[0] = dc
                ip[0] = nyquist
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                acf.withUnsafeMutableBufferPointer { ap in
                    ap.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half))
                    }
                }
            }
        }
        guard acf[0] > 0 else { return nil }
        let scale = energy[size] / Double(acf[0])   // FFT のスケールを実際の自己相関に合わせる

        // 差分関数 → 累積平均正規化
        var running = 0.0
        cmnd[0] = 1
        for tau in 1...maxLag {
            let d = (energy[size - tau] - energy[0]) + (energy[size] - energy[tau]) - 2 * Double(acf[tau]) * scale
            running += max(0, d)
            cmnd[tau] = running > 0 ? Float(max(0, d) * Double(tau) / running) : 1
        }

        // しきい値を下回った最初の谷
        var tau = minLag
        while tau < maxLag {
            if cmnd[tau] < threshold {
                while tau + 1 < maxLag && cmnd[tau + 1] < cmnd[tau] { tau += 1 }
                break
            }
            tau += 1
        }
        guard tau < maxLag, cmnd[tau] < threshold else { return nil }

        // 放物線補間で周期を細かく求める
        var period = Double(tau)
        if tau > 1 && tau + 1 <= maxLag {
            let a = Double(cmnd[tau - 1]), b = Double(cmnd[tau]), c = Double(cmnd[tau + 1])
            let denominator = a - 2 * b + c
            if denominator != 0 { period += max(-0.5, min(0.5, 0.5 * (a - c) / denominator)) }
        }
        return (sampleRate / period, Double(1 - cmnd[tau]))
    }
}
