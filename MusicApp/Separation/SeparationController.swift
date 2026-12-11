import Foundation
import DemucsMLX
import DemucsAudio

/// demucs-mlx-swift（htdemucs_6s）による分離。楽器分離・伴奏分離で同じモデルを共有する
@MainActor
final class SeparationController: ObservableObject {
    @Published private(set) var phase: SeparationPhase = .idle
    @Published private(set) var outputs: [SeparationMode: SeparationOutput] = [:]
    /// 6パート用以外で読み込んだ場合に表示用として保持
    @Published private(set) var loadedModelName: String?

    private var separator: Separator?
    private var task: Task<Void, Never>?
    private var runningMode: SeparationMode?

    static func configure() {}

    var isModelDownloaded: Bool { separator != nil }

    func output(for mode: SeparationMode, source: AudioSource) -> SeparationOutput? {
        guard let output = outputs[mode], output.sourceID == source.id else { return nil }
        return output
    }

    func isRunning(_ mode: SeparationMode) -> Bool { phase.isRunning && runningMode == mode }

    func reset() {
        cancel()
        outputs = [:]
    }

    func cancel() {
        task?.cancel()
        task = nil
        runningMode = nil
        phase = .idle
    }

    func run(mode: SeparationMode, source: AudioSource, onError: @escaping (String) -> Void) {
        guard !phase.isRunning else { return }
        runningMode = mode
        task = Task {
            do {
                let output = try await separate(mode: mode, source: source)
                if !Task.isCancelled { outputs[mode] = output }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { onError("分離に失敗しました: \(String(describing: error))") }
            }
            if !Task.isCancelled {
                phase = .idle
                runningMode = nil
                task = nil
            }
        }
    }

    /// 切り分け用：まず既定モデル htdemucs（4パート・README で iPhone 動作確認済み）で試す
    private static let modelName = "htdemucs"

    private func separate(mode: SeparationMode, source: AudioSource) async throws -> SeparationOutput {
        #if targetEnvironment(simulator)
        throw SeparationError.simulator
        #else
        let separator = try await loadedSeparator()
        try Task.checkCancellation()

        phase = .separating(0)
        // 区切り処理はライブラリ側（約7.8秒単位・iOS はバッチ1）で行われる
        let result = try await DemucsAudio.separate(source.url, using: separator)
        try Task.checkCancellation()

        phase = .writing
        let directory = FileStore.newStemDirectory()
        try DemucsAudio.export(result, to: directory)
        let files = Self.wavFiles(in: directory)
        let tracks = try await Task.detached(priority: .userInitiated) {
            try Self.makeTracks(from: files, mode: mode)
        }.value
        return SeparationOutput(sourceID: source.id, mode: mode, tracks: tracks)
        #endif
    }

    private func loadedSeparator() async throws -> Separator {
        if let separator { return separator }
        phase = .downloading(0)
        do {
            let loaded = try await Separator.load() { [weak self] progress in
                let fraction = progress.fractionCompleted
                Task { @MainActor in
                    guard let self, case .downloading = self.phase else { return }
                    self.phase = .downloading(fraction)
                }
            }
            separator = loaded
            loadedModelName = Self.modelName
            return loaded
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SeparationError.loadFailed(String(describing: error))
        }
    }

    nonisolated private static func wavFiles(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "wav" }
    }

    /// 書き出された各パート（vocals.wav など）を画面用に並べ替え。伴奏分離は Vocal 以外を合成
    nonisolated private static func makeTracks(from files: [URL], mode: SeparationMode) throws -> [StemTrack] {
        guard !files.isEmpty else { throw RenderError.failed }
        let sorted = files.sorted {
            StemIO.info(for: $0.deletingPathExtension().lastPathComponent).order
                < StemIO.info(for: $1.deletingPathExtension().lastPathComponent).order
        }
        switch mode {
        case .stems:
            return sorted.map { url in
                let info = StemIO.info(for: url.deletingPathExtension().lastPathComponent)
                return StemTrack(name: info.name, icon: info.icon, url: url)
            }
        case .karaoke:
            let isVocal: (URL) -> Bool = { StemIO.info(for: $0.deletingPathExtension().lastPathComponent).order == 0 }
            guard let vocal = sorted.first(where: isVocal) else { throw RenderError.failed }
            let others = sorted.filter { !isVocal($0) }
            let instURL = vocal.deletingLastPathComponent().appendingPathComponent("Instrumental.wav")
            try MixExporter.export(tracks: others, gains: Array(repeating: 1, count: others.count),
                                   format: .wav, to: instURL)
            return [StemTrack(name: "Vocal", icon: "music.mic", url: vocal),
                    StemTrack(name: "Instrumental", icon: "guitars", url: instURL)]
        }
    }
}

enum SeparationError: LocalizedError {
    case simulator
    case loadFailed(String)

    var errorDescription: String? {
        switch self {
        case .simulator:
            "分離はシミュレータでは動作しません（GPUが必要です）。実機で実行してください"
        case .loadFailed(let reason):
            "分離モデルを読み込めませんでした: \(reason)"
        }
    }
}
