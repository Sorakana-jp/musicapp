import Foundation

enum SeparationMode: String, Hashable {
    case stems, karaoke, harmony

    var title: String {
        switch self {
        case .stems: "楽器分離"
        case .karaoke: "伴奏分離"
        case .harmony: "ハモリ分離"
        }
    }

    /// パートを選んで分離するモード
    var selectsParts: Bool { self != .karaoke }
}

struct StemTrack: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let icon: String
    let url: URL
}

struct SeparationOutput {
    let sourceID: UUID
    let mode: SeparationMode
    /// 分離したパート（選ばなかったパートは Other にまとめる）
    let parts: Set<String>
    let tracks: [StemTrack]
    /// ハモリ分離のときのハモリの種類
    var harmony: HarmonyResult? = nil
}

/// 分離が終わったときに履歴へ渡す内容
struct SeparationRecord {
    let sourceID: UUID
    let mode: SeparationMode
    let parts: Set<String>
    /// Demucs の6パート（楽器分離・伴奏分離・ハモリ分離で共通）
    let stems: [String: URL]
    let lead: URL?
    let backing: URL?
    let quality: HarmonyQuality?
    let harmony: HarmonyResult?
}

/// 履歴の旧IDも読み込む。別のモデルや精度の結果を新規分離に流用しない。
enum HarmonyQuality: String, Hashable {
    case fast, accurate  // 旧anvuew
    case yingV1Mixed, yingV1MixedOverlap, yingV1Float, yingV1FloatOverlap

    // 切り替えはここだけ。Float 版は重みも --fp32 で書き出す。
    static let current: HarmonyQuality = .yingV1Mixed

    var halfPrecision: Bool { self == .yingV1Mixed || self == .yingV1MixedOverlap }
    var halfOverlap: Bool { self == .yingV1MixedOverlap || self == .yingV1FloatOverlap }
}

enum SeparationPhase: Equatable {
    case idle
    case downloading(Double)
    case loading
    case separating(Double)
    case splittingVocals(Double)
    case analyzingHarmony
    /// ハモリ分離の最初の段階（Demucs でボーカルを取り出す）
    case extractingVocals(Double)
    case writing

    var isRunning: Bool { self != .idle }

    var message: String {
        switch self {
        case .idle: ""
        case .downloading(let f): String(format: "モデルをダウンロード中… %.0f%%", f * 100)
        case .loading: "モデルを準備中…"
        case .separating(let f): String(format: "分離中… %.0f%%", f * 100)
        case .extractingVocals(let f): String(format: "ボーカル抽出中… %.0f%%", f * 100)
        case .splittingVocals(let f): String(format: "メインとハモリを分離中… %.0f%%", f * 100)
        case .analyzingHarmony: "ハモリの種類を判定中…"
        case .writing: "保存中…"
        }
    }

    var fraction: Double? {
        switch self {
        case .downloading(let f), .separating(let f), .extractingVocals(let f), .splittingVocals(let f): f
        default: nil
        }
    }
}
