import Foundation

struct MusicalKey: Equatable, Codable {
    static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    var tonic: Int      // 0 = C
    var isMinor: Bool

    var displayName: String {
        "\(Self.names[tonic]) \(isMinor ? "マイナー" : "メジャー")"
    }

    func transposed(by semitones: Int) -> MusicalKey {
        MusicalKey(tonic: ((tonic + semitones) % 12 + 12) % 12, isMinor: isMinor)
    }
}

struct AnalysisResult: Equatable, Codable {
    var bpm: Double
    /// 最初の拍の位置（秒）
    var beatOffset: Double
    var key: MusicalKey
    var keyConfidence: Double

    var bpmText: String { String(format: "%.1f", bpm) }
}
