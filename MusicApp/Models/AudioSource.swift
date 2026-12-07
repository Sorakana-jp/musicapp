import Foundation

/// アプリ内で扱う1つの音源（ファイル / カメラロール / YouTube取得物）を表すモデル
struct AudioSource: Identifiable, Equatable {
    enum Origin: Equatable {
        case localFile(URL)
        case cameraRoll(assetId: String)
        case youtube(url: URL)
    }

    let id: UUID
    let title: String
    let origin: Origin
    /// インポート後に内部基準フォーマット(WAV 44.1kHz/16bit)へ変換したローカルファイルURL
    var normalizedFileURL: URL?
    /// 再生・解析用のメタ情報
    var duration: TimeInterval?

    init(title: String, origin: Origin) {
        self.id = UUID()
        self.title = title
        self.origin = origin
        self.normalizedFileURL = nil
        self.duration = nil
    }
}
