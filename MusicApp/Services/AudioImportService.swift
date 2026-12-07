import Foundation
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif
import Photos
// NOTE: YouTube取り込みには YoutubeDL-iOS (https://github.com/kewlbear/YoutubeDL-iOS) を使用する。
// Swift Package Manager でパッケージを追加後、以下のように import する。
// import YoutubeDL
// パッケージ追加手順は PACKAGE_SETUP.md を参照。

/// M1: 音源読み込み（ファイルアプリ / カメラロール / YouTube URL）
///
/// 個人用途・App Store非公開のため、YouTube URLからの音声/動画取得を実装する。
/// (README.md: YouTube URL読み込み = ◎可能 の判断に基づく)
final class AudioImportService {

    enum ImportError: Error, LocalizedError {
        case unsupportedFormat(String)
        case fileAccessDenied
        case youtubeExtractionFailed(String)
        case cameraRollAccessDenied

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let ext):
                return "対応していないフォーマットです: \(ext)"
            case .fileAccessDenied:
                return "ファイルへのアクセスが拒否されました"
            case .youtubeExtractionFailed(let reason):
                return "YouTubeからの取得に失敗しました: \(reason)"
            case .cameraRollAccessDenied:
                return "カメラロールへのアクセスが拒否されました"
            }
        }
    }

    // MARK: - ファイルアプリからの読み込み

    /// UIDocumentPickerViewController 等で選択された URL を AudioSource に変換する。
    /// security-scoped resource のため、呼び出し側は startAccessingSecurityScopedResource の
    /// スコープ内でこのメソッドを呼ぶこと。
    func importFromFile(url: URL) throws -> AudioSource {
        let ext = url.pathExtension.lowercased()
        guard AudioFormat.from(fileExtension: ext) != nil || VideoFormat.from(fileExtension: ext) != nil else {
            throw ImportError.unsupportedFormat(ext)
        }
        let title = url.deletingPathExtension().lastPathComponent
        return AudioSource(title: title, origin: .localFile(url))
    }

    // MARK: - カメラロールからの動画読み込み

    /// PHAsset の localIdentifier を受け取り、動画をアプリ内の一時フォルダへ書き出す。
    func importFromCameraRoll(assetId: String) async throws -> AudioSource {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw ImportError.cameraRollAccessDenied
        }

        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil)
        guard let asset = fetchResult.firstObject else {
            throw ImportError.fileAccessDenied
        }

        return try await withCheckedThrowingContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true

            PHImageManager.default().requestExportSession(
                forVideo: asset,
                options: options,
                exportPreset: AVAssetExportPresetPassthrough
            ) { exportSession, _ in
                guard let exportSession = exportSession else {
                    continuation.resume(throwing: ImportError.fileAccessDenied)
                    return
                }
                let outputURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension("mov")
                exportSession.outputURL = outputURL
                exportSession.outputFileType = .mov

                exportSession.exportAsynchronously {
                    switch exportSession.status {
                    case .completed:
                        let source = AudioSource(title: "カメラロール動画", origin: .cameraRoll(assetId: assetId))
                        continuation.resume(returning: source)
                    default:
                        continuation.resume(throwing: ImportError.fileAccessDenied)
                    }
                }
            }
        }
    }

    // MARK: - YouTube URL からの読み込み

    /// YoutubeDL-iOS (yt-dlp) を利用して音声/動画を取得する。
    /// 個人利用限定のため実装するが、利用規約・著作権の遵守はユーザー自身の責任で行うこと。
    func importFromYouTube(urlString: String) async throws -> AudioSource {
        guard let url = URL(string: urlString) else {
            throw ImportError.youtubeExtractionFailed("不正なURLです")
        }

        // 実装イメージ（YoutubeDL-iOS 導入後、import YoutubeDL を追加して有効化する）:
        //
        // let youtubeDL = YoutubeDL()
        // let info = try await youtubeDL.extractInfo(url: urlString)
        // guard let format = info.bestAudioOnlyFormat ?? info.bestFormat else {
        //     throw ImportError.youtubeExtractionFailed("再生可能なフォーマットが見つかりません")
        // }
        // let (downloadedURL, _) = try await URLSession.shared.download(from: format.url)
        // let destination = FileManager.default.temporaryDirectory
        //     .appendingPathComponent(UUID().uuidString)
        //     .appendingPathExtension(format.ext ?? "mp4")
        // try FileManager.default.moveItem(at: downloadedURL, to: destination)
        //
        // return AudioSource(title: info.title ?? "YouTube音源", origin: .youtube(url: url))

        throw ImportError.youtubeExtractionFailed(
            "YoutubeDL-iOS 未導入です。PACKAGE_SETUP.md の手順でパッケージを追加し、" +
            "このメソッド内のコメントアウトされた実装を有効化してください。"
        )
    }
}
