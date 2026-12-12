import Foundation
import DemucsMLX
import DemucsAudio
import MLX
import UIKit
import os

/// demucs-mlx-swift（htdemucs_6s）による分離。楽器分離・伴奏分離で同じ分離結果を共有する
@MainActor
final class SeparationController: ObservableObject {
    @Published private(set) var phase: SeparationPhase = .idle
    @Published private(set) var outputs: [SeparationMode: SeparationOutput] = [:]

    /// 選択できるパート（並び順どおり）。Other は常に「選ばなかった残り」
    static let selectableParts = ["vocals", "piano", "guitar", "bass", "drums"]
    private static let partOrder = selectableParts + ["other"]

    private var separator: Separator?
    /// 分離済みの全パート（音源ごと）。パート構成の変更や伴奏分離は再分離せずにここから作る
    private var raw: (sourceID: UUID, files: [String: URL])?
    private var task: Task<Void, Never>?
    private var runningMode: SeparationMode?

    static func configure() {}

    var isModelLoaded: Bool { separator != nil }

    func output(for mode: SeparationMode, source: AudioSource) -> SeparationOutput? {
        guard let output = outputs[mode], output.sourceID == source.id else { return nil }
        return output
    }

    func isRunning(_ mode: SeparationMode) -> Bool { phase.isRunning && runningMode == mode }

    func reset() {
        cancel()
        outputs = [:]
        raw = nil
    }

    func cancel() {
        task?.cancel()
        task = nil
        runningMode = nil
        phase = .idle
    }

    func run(mode: SeparationMode, parts: Set<String>, source: AudioSource,
             onError: @escaping (String) -> Void) {
        guard !phase.isRunning else { return }
        runningMode = mode
        task = Task {
            do {
                let files = try await rawStems(for: source)
                try Task.checkCancellation()
                phase = .writing
                let tracks = try await Task.detached(priority: .userInitiated) {
                    try Self.makeTracks(raw: files, mode: mode, parts: parts)
                }.value
                if !Task.isCancelled {
                    outputs[mode] = SeparationOutput(sourceID: source.id, mode: mode, parts: parts, tracks: tracks)
                }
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

    /// ボーカル音域推定用：ボーカルだけを取り出す（分離済みなら再分離しない）
    func vocals(for source: AudioSource) async throws -> URL {
        guard !phase.isRunning else { throw SeparationError.busy }
        defer { phase = .idle }
        let files = try await rawStems(for: source)
        guard let url = files["vocals"] else { throw RenderError.failed }
        return url
    }

    // MARK: - 分離

    private func rawStems(for source: AudioSource) async throws -> [String: URL] {
        if let raw, raw.sourceID == source.id { return raw.files }
        #if targetEnvironment(simulator)
        throw SeparationError.simulator
        #else
        let separator = try await loadedSeparator()
        try Task.checkCancellation()

        // 推論中に画面ロックされると GPU 処理が止められるため、処理中はスリープさせない
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            Memory.clearCache()
        }

        phase = .separating(0)
        // 配列を直接渡すと区切り（約7.8秒）ごとの進捗が受け取れる
        let audio = try DemucsAudio.load(source.url, sampleRate: 44_100)
        let result = try await separator.separate(AudioTensor(audio)) { [weak self] progress in
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                guard let self, case .separating = self.phase else { return }
                self.phase = .separating(fraction)
            }
        }
        try Task.checkCancellation()

        phase = .writing
        let directory = FileStore.newStemDirectory()
        try DemucsAudio.export(result, to: directory)
        var files: [String: URL] = [:]
        for url in Self.wavFiles(in: directory) {
            files[url.deletingPathExtension().lastPathComponent.lowercased()] = url
        }
        guard !files.isEmpty else { throw RenderError.failed }
        raw = (source.id, files)
        return files
        #endif
    }

    private func loadedSeparator() async throws -> Separator {
        if let separator { return separator }
        phase = .downloading(0)
        // MLX が再利用のため溜め込む GPU バッファを小さくし、アプリ上限（6GB 機で約2GB）に収める
        Memory.cacheLimit = 64 * 1024 * 1024
        // メモリ見積もりの基準を「このアプリがあと使える量」にする（足りなければ強制終了ではなくエラー）
        var options = SeparationOptions()
        let available = Int(os_proc_available_memory())
        if available > 0 { options.memoryBudgetBytes = Int(Double(available) * 0.8) }
        do {
            let loaded = try await Separator.load(model: .htdemucs6s, options: options) { [weak self] progress in
                let fraction = progress.fractionCompleted
                Task { @MainActor in
                    guard let self, case .downloading = self.phase else { return }
                    self.phase = .downloading(fraction)
                }
            }
            separator = loaded
            return loaded
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SeparationError.loadFailed(String(describing: error))
        }
    }

    // MARK: - パート構成

    nonisolated private static func wavFiles(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "wav" }
    }

    /// 選んだパートはそのまま、残りは Other（伴奏分離では Instrumental）に合成
    nonisolated private static func makeTracks(raw: [String: URL], mode: SeparationMode,
                                               parts: Set<String>) throws -> [StemTrack] {
        let keep: Set<String> = mode == .karaoke ? ["vocals"] : parts
        let keys = partOrder.filter { raw[$0] != nil } + raw.keys.filter { !partOrder.contains($0) }.sorted()

        var tracks: [StemTrack] = []
        var rest: [URL] = []
        for key in keys {
            guard let url = raw[key] else { continue }
            if key != "other" && keep.contains(key) {
                let info = StemIO.info(for: key)
                tracks.append(StemTrack(name: info.name, icon: info.icon, url: url))
            } else {
                rest.append(url)
            }
        }
        guard !tracks.isEmpty || !rest.isEmpty else { throw RenderError.failed }

        if !rest.isEmpty {
            let isKaraoke = mode == .karaoke
            let name = isKaraoke ? "Instrumental" : "Other"
            let url: URL
            if rest.count == 1 && !isKaraoke {
                url = rest[0]
            } else {
                url = FileStore.newStemDirectory().appendingPathComponent(name).appendingPathExtension("wav")
                try MixExporter.export(tracks: rest, gains: Array(repeating: 1, count: rest.count),
                                       format: .wav, to: url)
            }
            tracks.append(StemTrack(name: name, icon: isKaraoke ? "guitars" : StemIO.info(for: "other").icon,
                                    url: url))
        }
        return tracks
    }
}

enum SeparationError: LocalizedError {
    case simulator
    case loadFailed(String)
    case busy

    var errorDescription: String? {
        switch self {
        case .simulator:
            "分離はシミュレータでは動作しません（GPUが必要です）。実機で実行してください"
        case .loadFailed(let reason):
            "分離モデルを読み込めませんでした: \(reason)"
        case .busy:
            "別の分離を実行中です。終わってからもう一度お試しください"
        }
    }
}
