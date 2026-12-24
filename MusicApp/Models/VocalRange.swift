import Foundation

/// 日本のボーカル音域表記（hiA = A4 = 440Hz を基準に A〜G# を1オクターブとする）
enum VocalNoteName {
    private static let names = ["A", "A#", "B", "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#"]
    private static let international = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// 例: MIDI 67 → mid2G、72 → hiC、43 → lowG
    static func japanese(_ midi: Int) -> String {
        let offset = midi - 57                       // A3 = mid2A
        let group = Int(floor(Double(offset) / 12))
        let name = names[((offset % 12) + 12) % 12]
        let prefix: String
        switch group {
        case ..<(-3): prefix = "lowlowlow"
        case -3: prefix = "lowlow"
        case -2: prefix = "low"
        case -1: prefix = "mid1"
        case 0: prefix = "mid2"
        case 1: prefix = "hi"
        case 2: prefix = "hihi"
        default: prefix = "hihihi"
        }
        return prefix + name
    }

    /// 国際式（C4 = 中央ド）
    static func scientific(_ midi: Int) -> String {
        international[((midi % 12) + 12) % 12] + String(midi / 12 - 1)
    }
}

struct NoteRange: Equatable, Codable {
    let lowest: Int
    let highest: Int
}

struct VocalRangeResult: Equatable, Codable {
    let sourceID: UUID
    let chest: NoteRange?
    let falsetto: NoteRange?
    /// 声として検出できた時間（秒）
    let voicedSeconds: Double
    /// 地声・裏声のどちらとも判定しなかった割合（0〜1）
    let unknownRatio: Double
    var profile: VocalProfile? = nil  // 旧履歴では未集計
}

/// 区間全体の長さと、同じ半音にとどまった長さを区別する。
struct LowNoteEvidence {
    static let minimumFrames = 6  // SwiftF0 の 16 ms × 6
    private var stable: Set<Int> = []

    mutating func observe(_ note: Int, pitches: ArraySlice<Double?>, tuning: Double) {
        guard !stable.contains(note) else { return }
        var consecutive = 0
        for pitch in pitches {
            guard let pitch, Int((pitch - tuning).rounded()) == note else {
                consecutive = 0
                continue
            }
            consecutive += 1
            if consecutive >= Self.minimumFrames {
                stable.insert(note)
                return
            }
        }
    }

    func lowest(in range: NoteRange, runs: [Int: Int], chestRuns: [Int: Int], counts: [Int: Int]) -> Int {
        let low = range.lowest
        // 単発の短い揺れだけを除く。半音上の地声が繰り返し確認できる場合に限定。
        guard low < range.highest, runs[low] == 1, (counts[low] ?? 0) < 16,
              !stable.contains(low), stable.contains(low + 1),
              (chestRuns[low + 1] ?? 0) >= 2 else { return low }
        return low + 1
    }
}

struct HighNoteEvidence {
    private var steps: [Int: Int] = [:]

    /// 同じ区間の揺れは何度あっても1回。異なる裏声区間での半音上への移動を数える。
    mutating func observeFalsetto(note: Int, parts: [VocalProfile.Segment]) {
        if parts.contains(where: { $0.note == note + 1 }) {
            steps[note, default: 0] += 1
        }
    }

    func refined(_ range: NoteRange?) -> NoteRange? {
        guard let range, (steps[range.highest] ?? 0) >= 2 else { return range }
        return NoteRange(lowest: range.lowest, highest: range.highest + 1)
    }

    /// 歌唱時間の95%を含む上端からさらに完全5度以上離れた候補だけ倍音を再確認する。
    static func checkFrom(_ counts: [Int: Int]) -> Int {
        let total = counts.values.reduce(0, +)
        var cumulative = 0
        for note in counts.keys.sorted() {
            cumulative += counts[note] ?? 0
            if cumulative * 100 > total * 95 { return note + 7 }
        }
        return Int.max
    }

    /// 推定音の1/4を基音とする奇数倍音が揃い、推定音だけが突出していないか。
    static func fourthHarmonic(first: Float, third: Float, fourth: Float, fifth: Float, peak: Float) -> Bool {
        // ピーク比約 -25 dB、奇数倍音の合計が第4倍音比約 -7 dB を下限とする。
        peak > 0 && min(first, third, fifth) >= peak * 0.003 && third + fifth > fourth * 0.2
    }
}
