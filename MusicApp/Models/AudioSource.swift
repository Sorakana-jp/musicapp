import Foundation

/// 読み込み済み音源（内部形式: 44.1kHz / 2ch / Float32 の CAF）
struct AudioSource: Identifiable, Equatable {
    /// 履歴の ID と同じ（履歴から開いたときは保存したときの ID）
    var id = UUID()
    let name: String
    let url: URL
    let duration: TimeInterval
}

enum TimeFormat {
    static func string(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
