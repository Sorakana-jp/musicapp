import SwiftUI
import PhotosUI

/// アプリ全体で共有する状態（読み込んだ音源・解析結果）
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var source: AudioSource?
    @Published private(set) var isImporting = false
    /// 読み込み中の状況（URL 読み込みで使用）
    @Published private(set) var importMessage: String?
    @Published private(set) var importProgress: Double?
    @Published private(set) var analysis: AnalysisResult?
    @Published private(set) var isAnalyzing = false
    @Published var errorMessage: String?
    @Published private(set) var vocalRange: VocalRangeResult?

    let separation = SeparationController()

    private var analysisTask: Task<AnalysisResult?, Never>?

    func importFile(_ url: URL) async {
        let name = url.deletingPathExtension().lastPathComponent
        await runImport(name: name) {
            try await AudioLoader.importFile(at: url)
        }
    }

    func importPhoto(_ item: PhotosPickerItem) async {
        await runImport(name: "カメラロールの動画") {
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else {
                throw AudioLoaderError.noAudioTrack
            }
            defer { try? FileManager.default.removeItem(at: movie.url) }
            return try await AudioLoader.convert(movie.url)
        }
    }

    func importURL(_ url: URL) async {
        await runImport(name: url.absoluteString) {
            let result = try await YouTubeImporter.importAudio(from: url) { [weak self] stage in
                guard let self else { return }
                switch stage {
                case .preparing: self.importMessage = "準備中…（初回のみ）"; self.importProgress = nil
                case .fetchingInfo: self.importMessage = "情報を取得中…"; self.importProgress = nil
                case .downloading(let f): self.importMessage = "ダウンロード中…"; self.importProgress = f
                case .converting: self.importMessage = "変換中…"; self.importProgress = nil
                }
            }
            return (result.file, result.title)
        }
    }

    private func runImport(name: String, _ operation: @escaping () async throws -> URL) async {
        await runImport(name: name) { (try await operation(), nil as String?) }
    }

    private func runImport(name: String, _ operation: @escaping () async throws -> (URL, String?)) async {
        isImporting = true
        defer {
            isImporting = false
            importMessage = nil
            importProgress = nil
        }
        do {
            let (url, title) = try await operation()
            let name = title ?? name
            let duration = try AudioLoader.duration(of: url)
            analysisTask?.cancel()
            analysisTask = nil
            analysis = nil
            isAnalyzing = false
            separation.reset()
            vocalRange = nil
            source = AudioSource(name: name, url: url, duration: duration)
        } catch let error as YouTubeImportError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = "\(error.localizedDescription)\n\(String(describing: error))"
        }
    }

    func setVocalRange(_ result: VocalRangeResult?) { vocalRange = result }

    /// キー・BPM 推定（結果はキャッシュし、複数画面から同時に呼ばれても1回だけ実行）
    func ensureAnalysis() async -> AnalysisResult? {
        if let analysis { return analysis }
        guard let src = source else { return nil }
        if let task = analysisTask { return await task.value }

        isAnalyzing = true
        let url = src.url
        let task = Task.detached(priority: .userInitiated) { () -> AnalysisResult? in
            try? AudioAnalyzer.analyze(url: url)
        }
        analysisTask = task
        let result = await task.value
        guard source?.id == src.id else { return result }
        analysis = result
        isAnalyzing = false
        analysisTask = nil
        if result == nil { errorMessage = "キー・BPMの解析に失敗しました" }
        return result
    }
}
