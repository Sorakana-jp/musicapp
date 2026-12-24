import Accelerate
import Foundation

/// 分離したボーカルから地声・裏声の音域を推定する
///
/// 1. SwiftF0（AI）で 16ms ごとの音高と「声らしさ」を出す。自信のないフレームは使わない
/// 2. オクターブ誤検出・一瞬の跳びを取り除き、音高が安定して続く区間だけを残す
/// 3. 区間ごとに倍音の出方で地声/裏声らしさを点数化し、その人の換声点（切り替わる高さ）を推定して判定。
///    どちらとも言えない区間は分類しない
/// 4. 音域の端は「出てきた音の中で、ある程度歌われた音」から決め、離れすぎた外れ値は除く
enum VocalRangeAnalyzer {
    private static let minMIDI = 36.0      // C2
    private static let maxMIDI = 90.0      // F#6

    static func analyze(vocals url: URL, sourceID: UUID, leadOnly: Bool = false) throws -> VocalRangeResult {
        let audio = try PCMReader.mono(url: url, sampleRate: SwiftF0.sampleRate)
        let f0 = try SwiftF0.detect(audio)
        let frames = cleanedPitch(f0)
        let runs = stableRuns(frames)
        let fft = FFTHelper(size: 2048)
        let scored = runs.map { run in (run, timbreScore(run, frames: frames, audio: audio, fft: fft)) }
        let classified = classify(scored, frames: frames)

        var segments: [VocalProfile.Segment] = []
        let frameMS = Int((SwiftF0.frameSeconds * 1000).rounded())
        var chest: [Int: Int] = [:], falsetto: [Int: Int] = [:]
        var chestRuns: [Int: Int] = [:], falsettoRuns: [Int: Int] = [:]
        // 曲全体の音程のずれ（録音や歌い方で全体が数十セント低い/高いことがある）を推定して補正する
        let plateaus = classified.map { plateauPitch($0.0, frames) }
        let tuning = tuningOffset(plateaus)

        let notes = plateaus.map { Int(($0 - tuning).rounded()) }
        var distribution: [Int: Int] = [:]
        for ((run, _), note) in zip(classified, notes) {
            distribution[note, default: 0] += run.count
        }
        let checkFrom = HighNoteEvidence.checkFrom(distribution)
        var highNotes = HighNoteEvidence()
        var all: [Int: Int] = [:], allRuns: [Int: Int] = [:]
        var lowNotes = LowNoteEvidence()
        var voiced = 0, unknown = 0
        for ((run, kind), note) in zip(classified, notes) {
            if note >= checkFrom && isFourthHarmonic(run, frames: frames, audio: audio, fft: fft) {
                continue
            }
            let segment = VocalProfile.Segment(start: run[0] * frameMS, length: run.count * frameMS,
                                               note: note, kind: kind)
            let pitches = frames[run[0]..<(run[0] + run.count)]
            lowNotes.observe(note, pitches: pitches, tuning: tuning)
            let parts = segment.subdivided(frames: pitches, tuning: tuning, frameMS: frameMS)
            segments.append(contentsOf: parts)
            voiced += run.count
            all[note, default: 0] += run.count
            allRuns[note, default: 0] += 1
            switch kind {
            case .chest:
                chest[note, default: 0] += run.count
                chestRuns[note, default: 0] += 1
            case .falsetto:
                highNotes.observeFalsetto(note: note, parts: parts)
                falsetto[note, default: 0] += run.count
                falsettoRuns[note, default: 0] += 1
            case .unknown:
                unknown += run.count
            }
        }
        // 最低音は地声・裏声の判定に関係なく、歌った音すべての中から決める（低い音はすべて地声とみなす）
        let chestRange = range(of: chest, runs: chestRuns)
        let lowest = range(of: all, runs: allRuns)?.lowest
        let chestResult: NoteRange?
        if let chestRange {
            let initial = NoteRange(lowest: min(lowest ?? chestRange.lowest, chestRange.lowest),
                                    highest: chestRange.highest)
            let low = lowNotes.lowest(in: initial, runs: allRuns, chestRuns: chestRuns, counts: all)
            chestResult = NoteRange(lowest: low, highest: chestRange.highest)
        } else {
            chestResult = nil
        }
        return VocalRangeResult(
            sourceID: sourceID,
            chest: chestResult,
            falsetto: highNotes.refined(range(of: falsetto, runs: falsettoRuns)),
            voicedSeconds: Double(voiced) * SwiftF0.frameSeconds,
            unknownRatio: voiced > 0 ? Double(unknown) / Double(voiced) : 0,
            profile: VocalProfile(segments: segments.sorted { $0.start < $1.start },
                                  duration: Int(Double(audio.count) * 1000 / SwiftF0.sampleRate),
                                  leadOnly: leadOnly)
        )
    }

    // MARK: - 1. 音高の整理

    /// 有声フレームだけ MIDI 値にする（無声は nil）
    private static func cleanedPitch(_ f0: SwiftF0.Result) -> [Double?] {
        let n = f0.pitchHz.count
        // ボーカル以外の小さな残り音を除く音量ゲート（大きい部分から -38dB）。
        // 低い声は小さくなりがちなので、ゲートは控えめにする
        let sortedLoud = f0.loudnessDB.sorted()
        let loud = sortedLoud.isEmpty ? -20 : sortedLoud[min(sortedLoud.count - 1, Int(Double(sortedLoud.count) * 0.95))]
        let gate = loud - 38

        var midi = [Double?](repeating: nil, count: n)
        // 0.5 はモデル作者が定めた「有声」の基準。0.6 だと息っぽい低音が落ちていた
        for t in 0..<n where f0.confidence[t] >= 0.5 && f0.loudnessDB[t] >= gate && f0.pitchHz[t] > 0 {
            let m = 69 + 12 * log2(Double(f0.pitchHz[t]) / 440)
            if m >= minMIDI && m <= maxMIDI { midi[t] = m }
        }

        // 前後 ±12 フレーム（約0.2秒）の中央値から 7 半音以上離れたフレームはオクターブ誤検出として除く
        var cleaned = midi
        for t in 0..<n {
            guard let m = midi[t] else { continue }
            var neighbors: [Double] = []
            for u in max(0, t - 12)...min(n - 1, t + 12) { if let v = midi[u] { neighbors.append(v) } }
            guard neighbors.count >= 5 else { cleaned[t] = nil; continue }
            neighbors.sort()
            if abs(m - neighbors[neighbors.count / 2]) > 7 { cleaned[t] = nil }
        }
        return cleaned
    }

    /// 区間のうち「一番長くとどまっていた高さ」から 0.5 半音以内の部分（伸ばしている部分）の中央値
    /// しゃくり・語尾のフォール（下）にも、語尾のしゃくり上げ・裏返り（上）にも引っ張られない
    private static func plateauPitch(_ run: [Int], _ frames: [Double?]) -> Double {
        let values = run.compactMap { frames[$0] }
        guard values.count >= 4 else { return medianPitch(run, frames) }
        // 並べ替えて、幅 1 半音の窓に一番多くのフレームが入る位置を探す
        let sorted = values.sorted()
        var bestCount = 0, bestCenter = sorted[sorted.count / 2]
        var lo = 0
        for hi in sorted.indices {
            while sorted[hi] - sorted[lo] >= 1 { lo += 1 }
            if hi - lo + 1 > bestCount {
                bestCount = hi - lo + 1
                bestCenter = sorted[(lo + hi) / 2]
            }
        }
        let reference = bestCenter
        let near = values.indices.filter { abs(values[$0] - reference) < 0.5 }
        guard let first = near.first, let last = near.last, near.count >= 4 else { return medianPitch(run, frames) }
        let core = values[first...last].sorted()
        return core[core.count / 2]
    }

    /// 曲全体の音程のずれ（半音単位、-0.5〜0.5）。各区間の音が平均律から同じ方向にずれていればその量を返す
    /// ずれが小さすぎる・大きすぎる（どちらに丸めるか判断できない）ときは 0
    private static func tuningOffset(_ pitches: [Double]) -> Double {
        guard pitches.count >= 8 else { return 0 }
        var x = 0.0, y = 0.0
        for p in pitches {
            let angle = 2 * Double.pi * (p - p.rounded())
            x += cos(angle)
            y += sin(angle)
        }
        // ばらつきが大きい（音程が定まらない）ときは補正しない
        let strength = sqrt(x * x + y * y) / Double(pitches.count)
        guard strength > 0.5 else { return 0 }
        let offset = atan2(y, x) / (2 * Double.pi)
        return abs(offset) <= 0.4 ? offset : 0
    }

    private static func medianPitch(_ run: [Int], _ frames: [Double?]) -> Double {
        let values = run.compactMap { frames[$0] }.sorted()
        return values.isEmpty ? 0 : values[values.count / 2]
    }

    // MARK: - 2. 安定区間

    /// 隣のフレームとの差が 1 半音未満のまま約0.1秒以上続く区間
    private static func stableRuns(_ frames: [Double?]) -> [[Int]] {
        var runs: [[Int]] = []
        var current: [Int] = []
        func flush() {
            if current.count >= LowNoteEvidence.minimumFrames { runs.append(current) }
            current = []
        }
        for (t, m) in frames.enumerated() {
            guard let m else { flush(); continue }
            if let last = current.last, let previous = frames[last], abs(m - previous) >= 1 { flush() }
            current.append(t)
        }
        flush()
        return runs
    }

    // MARK: - 3. 地声・裏声

    typealias Kind = VocalProfile.Kind

    /// 大きいほど裏声らしい（基音が強く、倍音が少ない）
    private static func timbreScore(_ run: [Int], frames: [Double?], audio: [Float], fft: FFTHelper) -> Double? {
        let size = fft.size
        var power = [Float](repeating: 0, count: size / 2)
        let binHz = SwiftF0.sampleRate / Double(size)
        var scores: [Double] = []

        for index in stride(from: 0, to: run.count, by: 3) {
            guard let m = frames[run[index]] else { continue }
            let center = run[index] * SwiftF0.hop + SwiftF0.hop / 2
            let start = center - size / 2
            guard start >= 0, start + size <= audio.count else { continue }
            fft.power(audio, start: start, into: &power)
            let f0 = 440 * pow(2, (m - 69) / 12)

            func harmonic(_ k: Int) -> Double? {
                let f = f0 * Double(k)
                guard f < SwiftF0.sampleRate / 2 - 200 else { return nil }
                let c = f / binHz
                let width = max(2.0, c * 0.03)
                let lo = max(1, Int(c - width)), hi = min(power.count - 1, Int(c + width))
                guard lo <= hi else { return nil }
                return Double(power[lo...hi].max() ?? 0)
            }
            guard let h1 = harmonic(1), let h2 = harmonic(2), h1 > 0, h2 > 0 else { continue }
            var upper = 0.0
            for k in 2...10 { upper += harmonic(k) ?? 0 }
            let h1h2 = 10 * log10(h1 / h2)
            let richness = 10 * log10(max(upper, 1e-12) / h1)
            scores.append(h1h2 - 0.7 * richness)
        }
        guard scores.count >= 2 else { return nil }
        scores.sort()
        return scores[scores.count / 2]
    }

    /// その人の声に合わせて判定する
    /// - 点数の分布を2つに分けるしきい値（大津の方法）を求め、はっきり分かれていればそれを使う
    /// - 地声と判定された区間の上側と、裏声と判定された区間の下側から換声点を推定し、
    ///   換声点より十分低い区間は地声、十分高く点数も裏声寄りの区間は裏声とする
    private static func classify(_ scored: [([Int], Double?)], frames: [Double?]) -> [([Int], Kind)] {
        let valid = scored.compactMap { run, score in score.map { (run, $0) } }
        guard !valid.isEmpty else { return scored.map { ($0.0, .unknown) } }

        // 1. 点数のしきい値（区間の長さで重み付け）
        var chestLimit = 1.0, falsettoLimit = 7.0
        if let split = otsu(valid.map { ($0.1, Double($0.0.count)) }) {
            chestLimit = min(split.threshold - 1.5, 3)
            falsettoLimit = max(split.threshold + 1.5, 4)
        }

        let pitches = valid.map { medianPitch($0.0, frames) }

        var labels: [Kind] = valid.map { _, s in s > falsettoLimit ? .falsetto : (s < chestLimit ? .chest : .unknown) }

        // 2. 換声点の推定
        let chestPitches = zip(pitches, labels).filter { $1 == .chest }.map { $0.0 }.sorted()
        let falsettoPitches = zip(pitches, labels).filter { $1 == .falsetto }.map { $0.0 }.sorted()
        if chestPitches.count >= 5 && falsettoPitches.count >= 3 {
            let chestTop = chestPitches[Int(Double(chestPitches.count - 1) * 0.9)]
            let falsettoBottom = falsettoPitches[Int(Double(falsettoPitches.count - 1) * 0.1)]
            let breakPoint = (chestTop + falsettoBottom) / 2
            for i in labels.indices {
                let p = pitches[i], s = valid[i].1
                // 換声点より 4 半音以上低い声は地声（息っぽく小さい低音は倍音が少なく「裏声らしく」見えるため）
                if p < breakPoint - 4 { labels[i] = .chest; continue }
                // 換声点より低く、点数も中間なら地声
                if labels[i] == .unknown && p < breakPoint - 2 && s < falsettoLimit - 1 { labels[i] = .chest }
                // 換声点より十分高く、点数が地声寄りでなければ裏声
                if labels[i] == .unknown && p > breakPoint + 3 && s > chestLimit + 1 { labels[i] = .falsetto }
            }
        } else {
            // 裏声がほとんど無い曲：裏声ほど強い特徴がない区間は地声とみなす
            for i in labels.indices where labels[i] == .unknown && valid[i].1 < falsettoLimit {
                labels[i] = .chest
            }
        }

        var result: [([Int], Kind)] = zip(valid, labels).map { ($0.0, $1) }
        result += scored.filter { $0.1 == nil }.map { ($0.0, .unknown) }
        return result
    }

    /// 重み付き1次元データを2群に分けるしきい値。分かれ方がはっきりしないときは nil
    private static func otsu(_ values: [(Double, Double)]) -> (threshold: Double, separation: Double)? {
        guard values.count >= 6 else { return nil }
        let sorted = values.sorted { $0.0 < $1.0 }
        let total = sorted.reduce(0) { $0 + $1.1 }
        let mean = sorted.reduce(0) { $0 + $1.0 * $1.1 } / total
        let variance = sorted.reduce(0) { $0 + pow($1.0 - mean, 2) * $1.1 } / total
        guard variance > 1e-6 else { return nil }

        var best: (Double, Double)?
        var w0 = 0.0, s0 = 0.0
        for i in 0..<(sorted.count - 1) {
            w0 += sorted[i].1
            s0 += sorted[i].0 * sorted[i].1
            let w1 = total - w0
            guard w0 / total >= 0.1, w1 / total >= 0.05 else { continue }
            let m0 = s0 / w0, m1 = (mean * total - s0) / w1
            let between = (w0 / total) * (w1 / total) * pow(m1 - m0, 2)
            if best == nil || between > best!.1 { best = ((sorted[i].0 + sorted[i + 1].0) / 2, between) }
        }
        guard let best, best.1 / variance > 0.5 else { return nil }   // 2つの山がはっきりしているときだけ
        return (best.0, best.1 / variance)
    }

    // MARK: - 4. 音域

    /// - 音ごとの合計時間が約0.1秒以上
    /// - 最高音は2区間以上、または1区間で0.25秒以上歌われている
    /// - 最高音側は、となりの音から 4 半音以上離れた端の音を外れ値として除く
    private static func range(of counts: [Int: Int], runs: [Int: Int]) -> NoteRange? {
        let minFrames = LowNoteEvidence.minimumFrames
        let candidates = counts.filter { $0.value >= minFrames }.map(\.key).sorted()
        guard !candidates.isEmpty else { return nil }

        // 最高音側：外れ値を除く
        var high = candidates.count - 1
        while high > 0 {
            let note = candidates[high]
            let solid = (runs[note] ?? 0) >= 2 || (counts[note] ?? 0) >= 16
            let gap = note - candidates[high - 1]
            if solid && gap < 4 { break }
            high -= 1
        }
        // 最低音側：低い声は短く小さいので条件はゆるめにする
        // しっかり歌われた音（2区間以上 or 0.25秒以上）は 8 半音未満の離れなら残す。一瞬の音は 4 半音未満のときだけ
        var low = 0
        while low < high {
            let note = candidates[low]
            let solid = (runs[note] ?? 0) >= 2 || (counts[note] ?? 0) >= 16
            let gap = candidates[low + 1] - note
            if (solid && gap < 8) || gap < 4 { break }
            low += 1
        }
        return NoteRange(lowest: candidates[low], highest: candidates[high])
    }
}
