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
}
