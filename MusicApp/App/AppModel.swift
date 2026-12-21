import SwiftUI
import PhotosUI

/// アプリ全体で共有する状態（読み込んだ音源・解析結果）
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var source: AudioSource? {
        didSet { history.protectedID = source?.id }
    }
    @Published private(set) var isImporting = false
    /// 読み込み中の状況（URL 読み込みで使用）
    @Published private(set) var importMessage: String?
    @Published private(set) var importProgress: Double?
    @Published private(set) var analysis: AnalysisResult?
    @Published private(set) var isAnalyzing = false
    @Published var errorMessage: String?
    @Published private(set) var vocalRange: VocalRangeResult?
    /// カウント挿入の結果（今の曲のもの）
    @Published private(set) var silenceCut: SilenceCutResult?
    /// 履歴から開いたときの、モードごとのミキサー・キーBPM調整（各画面が .task で読んで反映する）
    private(set) var restoredMixerStates: [String: SavedMixerState] = [:]

    /// 呼んだ画面が1回だけ復元に使う。読んだらその場で消し、次に .task が走っても上書きしない
    func takeRestoredMixerState(mode: SeparationMode) -> SavedMixerState? {
        let state = restoredMixerStates[mode.rawValue]
        restoredMixerStates[mode.rawValue] = nil
        return state
    }

    let separation = SeparationController()
    let history = HistoryStore()

    init() {
        separation.onFinished = { [weak self] record in
            self?.history.saveSeparation(record)
        }
    }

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
            silenceCut = nil
            restoredMixerStates = [:]
            let newSource = AudioSource(name: name, url: url, duration: duration)
            source = newSource
            history.add(newSource)
        } catch let error as YouTubeImportError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = "\(error.localizedDescription)\n\(String(describing: error))"
        }
    }

    func setVocalRange(_ result: VocalRangeResult?) {
        vocalRange = result
        if let result { history.update(result.sourceID) { $0.vocalRange = result } }
    }

    func setSilenceCut(_ result: SilenceCutResult?) {
        silenceCut = result
        if let result, let id = source?.id { history.saveSilenceCut(result, id: id) }
    }

    // MARK: - 履歴

    /// 履歴の曲を開く。保存してある結果はすぐに表示し、分離などはやり直さない
    func openHistory(_ entry: HistoryEntry) {
        guard entry.id != source?.id else { return }
        guard !isImporting, !separation.phase.isRunning else {
            errorMessage = "処理中は履歴を開けません。終わってからもう一度お試しください"
            return
        }
        guard let file = entry.source, FileManager.default.fileExists(atPath: history.url(entry.id, file).path) else {
            errorMessage = "この曲の音声がまだ保存中か、見つかりません"
            return
        }
        analysisTask?.cancel()
        analysisTask = nil
        isAnalyzing = false
        separation.reset()
        analysis = entry.analysis
        vocalRange = entry.vocalRange
        silenceCut = entry.silenceCut.map {
            SilenceCutResult(url: history.url(entry.id, $0.file), cutSeconds: $0.cutSeconds,
                             countBeats: $0.countBeats, countSeconds: $0.countSeconds)
        }
        restoredMixerStates = entry.mixerStates
        source = AudioSource(id: entry.id, name: entry.name, url: history.url(entry.id, file), duration: entry.duration)
        history.touch(entry.id)

        let stems = entry.stems.mapValues { history.url(entry.id, $0) }
        let lead = entry.lead.map { history.url(entry.id, $0) }
        let backing = entry.backing.map { history.url(entry.id, $0) }
        let quality = entry.harmonyQuality.flatMap(HarmonyQuality.init(rawValue:))
        var modes: [SeparationMode: Set<String>] = [:]
        for (key, parts) in entry.modes {
            if let mode = SeparationMode(rawValue: key) { modes[mode] = Set(parts) }
        }
        let harmony = entry.harmony
        Task {
            await separation.restore(sourceID: entry.id, stems: stems, lead: lead, backing: backing,
                                     quality: quality, modes: modes, harmony: harmony)
        }
    }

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
        if let result { history.update(src.id) { $0.analysis = result } }
        isAnalyzing = false
        analysisTask = nil
        if result == nil { errorMessage = "キー・BPMの解析に失敗しました" }
        return result
    }
}
