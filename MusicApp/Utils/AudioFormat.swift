import Foundation

/// アプリが対応する音声・動画フォーマット定義
enum AudioFormat: String, CaseIterable {
    case mp3, wav, m4a, aac, flac, aiff, ogg, opus

    /// ファイル拡張子から対応フォーマットを判定
    static func from(fileExtension ext: String) -> AudioFormat? {
        AudioFormat(rawValue: ext.lowercased())
    }
}

enum VideoFormat: String, CaseIterable {
    case mp4, mov

    static func from(fileExtension ext: String) -> VideoFormat? {
        VideoFormat(rawValue: ext.lowercased())
    }
}

/// 内部処理で統一して扱う音声フォーマット（解析モジュールへ渡す前の正規形）
/// 44.1kHz / 16bit PCM の WAV は分析系ライブラリとの相性が最も良いため内部基準フォーマットとして採用
struct InternalAudioSpec {
    static let sampleRate: Double = 44_100
    static let bitDepth: Int = 16
    static let channelCount: Int = 2 // ステレオ。モノラル音源は読み込み時にデュアル化する
}
