import Foundation

/// 楽器分離・伴奏分離の共通結果モデル (3.1 / 3.2)
struct SeparationResult: Identifiable {
    enum Mode {
        /// 3.1 楽器分離: 6パート (htdemucs_6s)
        case instruments
        /// 3.2 伴奏分離: 2パート (Vocal / Instrumental)
        case accompaniment
    }

    enum Stem: String, CaseIterable, Identifiable {
        case vocal = "Vocal"
        case drums = "Drums"
        case bass = "Bass"
        case guitar = "Guitar"
        case piano = "Piano"
        case other = "Other"
        case instrumental = "Instrumental"

        var id: String { rawValue }

        /// 伴奏分離モードで使用するステム
        static var accompanimentStems: [Stem] { [.vocal, .instrumental] }
        /// 楽器分離モードで使用するステム（htdemucs_6s の6パート）
        static var instrumentStems: [Stem] { [.vocal, .drums, .bass, .guitar, .piano, .other] }
    }

    let id: UUID
    let sourceId: UUID
    let mode: Mode
    /// 各ステムごとの書き出し済みファイルURL
    var stemFiles: [Stem: URL]
    /// 各ステムの音量(0.0-1.0) / ミュート状態 はプレイヤー側(PlaybackEngine)で保持する

    init(sourceId: UUID, mode: Mode) {
        self.id = UUID()
        self.sourceId = sourceId
        self.mode = mode
        self.stemFiles = [:]
    }
}
