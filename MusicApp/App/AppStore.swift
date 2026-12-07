import Foundation
import SwiftUI

/// アプリ全体で共有する状態ストア。
/// 各タブ(分離/解析/再生)はこれを @EnvironmentObject として受け取り、
/// 同じ音源・同じ解析結果(キー/BPM)を共有する。
@MainActor
final class AppStore: ObservableObject {
    /// 現在読み込まれている音源（全タブ共通）
    @Published var currentSource: AudioSource?
    /// キー・BPM推定結果（全タブ共通。解析タブで推定→他タブで自動利用）
    @Published var analysisResult = AnalysisResult()
    /// 直近の分離結果（分離タブで生成→再生タブ等で参照可能）
    @Published var latestSeparationResult: SeparationResult?

    let importService = AudioImportService()
    let conversionService = AudioConversionService()
    let separationService = SeparationService()
    let keyBPMService = KeyBPMEstimationService()
    let silenceTrimService = SilenceTrimService()
    let vocalRangeService = VocalRangeEstimationService()

    /// ファイルを読み込み、内部基準フォーマットへ変換してcurrentSourceにセットする。
    /// 読み込み後、キー・BPM推定を自動実行する(summary.md 5章: 機能間の自動実行関係)。
    func loadAndNormalize(from url: URL) async throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        var source = try importService.importFromFile(url: url)
        source.normalizedFileURL = try await conversionService.normalize(source)
        currentSource = source

        // キー・BPM推定は多くの機能と自動的に同時実行される(summary.md 5章の表)
        if let fileURL = source.normalizedFileURL {
            analysisResult = try await keyBPMService.estimate(audioFileURL: fileURL)
        }
    }

    func loadFromYouTube(urlString: String) async throws {
        var source = try await importService.importFromYouTube(urlString: urlString)
        source.normalizedFileURL = try await conversionService.normalize(source)
        currentSource = source

        if let fileURL = source.normalizedFileURL {
            analysisResult = try await keyBPMService.estimate(audioFileURL: fileURL)
        }
    }
}
