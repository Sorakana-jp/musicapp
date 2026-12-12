import SwiftUI
import PhotosUI

/// アプリ全体で共有する状態（読み込んだ音源・解析結果）
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var source: AudioSource?
    @Published private(set) var isImporting = false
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

    private func runImport(name: String, _ operation: @escaping () async throws -> URL) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let url = try await operation()
            let duration = try AudioLoader.duration(of: url)
            analysisTask?.cancel()
            analysisTask = nil
            analysis = nil
            isAnalyzing = false
            separation.reset()
            vocalRange = nil
            source = AudioSource(name: name, url: url, duration: duration)
        } catch {
            errorMessage = error.localizedDescription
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
