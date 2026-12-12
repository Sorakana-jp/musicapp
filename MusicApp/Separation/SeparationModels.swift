import Foundation

enum SeparationMode: String, Hashable {
    case stems, karaoke

    var title: String {
        switch self {
        case .stems: "楽器分離"
        case .karaoke: "伴奏分離"
        }
    }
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
}

enum SeparationPhase: Equatable {
    case idle
    case downloading(Double)
    case loading
    case separating(Double)
    case writing

    var isRunning: Bool { self != .idle }

    var message: String {
        switch self {
        case .idle: ""
        case .downloading(let f): String(format: "モデルをダウンロード中… %.0f%%", f * 100)
        case .loading: "モデルを準備中…"
        case .separating(let f): String(format: "分離中… %.0f%%", f * 100)
        case .writing: "保存中…"
        }
    }

    var fraction: Double? {
        switch self {
        case .downloading(let f), .separating(let f): f
        default: nil
        }
    }
}
