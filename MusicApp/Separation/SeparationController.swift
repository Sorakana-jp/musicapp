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
    /// ハモリ分離で選べるパート（メイン・ハモリ ＋ 楽器）
    static let harmonyParts = ["lead", "backing", "piano", "guitar", "bass", "drums"]
    private static let partOrder = ["lead", "backing"] + selectableParts + ["other"]

    static func selectable(for mode: SeparationMode) -> [String] {
        mode == .harmony ? harmonyParts : selectableParts
    }

    private var separator: Separator?
    /// Demucs に渡すメモリ上限（アプリ起動後、最初に読み込んだときの空き容量から決める）
    private static var memoryBudget: Int?
    /// 分離済みの全パート（音源ごと）。パート構成の変更や伴奏分離は再分離せずにここから作る
    private var raw: (sourceID: UUID, files: [String: URL])?
    /// メイン・ハモリに分けたボーカル（音源ごと）
    private var vocalSplit: (sourceID: UUID, quality: HarmonyQuality, lead: URL, backing: URL)?
    private var task: Task<Void, Never>?
    private var runningMode: SeparationMode?
    /// 分離が終わったら呼ぶ（履歴に保存する）
    var onFinished: ((SeparationRecord) -> Void)?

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
        vocalSplit = nil
    }

    func cancel() {
        task?.cancel()
        task = nil
        runningMode = nil
        phase = .idle
    }

    func run(mode: SeparationMode, parts: Set<String>, source: AudioSource, key: MusicalKey? = nil,
             quality: HarmonyQuality = .fast,
             onError: @escaping (String) -> Void) {
        guard !phase.isRunning else { return }
        runningMode = mode
        task = Task {
            do {
                let stems = try await rawStems(for: source, extractingVocals: mode == .harmony)
                var files = stems
                var harmony: HarmonyResult?
                var vocalPair: (lead: URL, backing: URL)?
                if mode == .harmony {
                    let split = try await splitVocals(files: files, source: source, quality: quality)
                    vocalPair = split
                    files["vocals"] = nil
                    files["lead"] = split.lead
                    files["backing"] = split.backing
                    if let key {
                        phase = .analyzingHarmony
                        harmony = try? await Task.detached(priority: .userInitiated) {
                            try HarmonyAnalyzer.analyze(lead: split.lead, backing: split.backing, key: key)
                        }.value
                    }
                }
                try Task.checkCancellation()
                phase = .writing
                let finalFiles = files
                let tracks = try await Task.detached(priority: .userInitiated) {
                    try Self.makeTracks(raw: finalFiles, mode: mode, parts: parts)
                }.value
                if !Task.isCancelled {
                    outputs[mode] = SeparationOutput(sourceID: source.id, mode: mode, parts: parts,
                                                     tracks: tracks, harmony: harmony)
                    onFinished?(SeparationRecord(sourceID: source.id, mode: mode, parts: parts, stems: stems,
                                                 lead: vocalPair?.lead, backing: vocalPair?.backing,
                                                 quality: mode == .harmony ? quality : nil, harmony: harmony))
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

    func cachedLead(for source: AudioSource) -> URL? {
        guard let vocalSplit, vocalSplit.sourceID == source.id,
              FileManager.default.fileExists(atPath: vocalSplit.lead.path) else { return nil }
        return vocalSplit.lead
    }

    /// ボーカル音域推定用：ボーカルだけを取り出す（分離済みなら再分離しない）
    func vocals(for source: AudioSource) async throws -> URL {
        guard !phase.isRunning else { throw SeparationError.busy }
        defer { phase = .idle }
        let files = try await rawStems(for: source)
        guard let url = files["vocals"] else { throw RenderError.failed }
        return url
    }

    // MARK: - 履歴から復元

    /// 保存しておいたパートから分離結果を組み立て直す（分離はし直さない）
    func restore(sourceID: UUID, stems: [String: URL], lead: URL?, backing: URL?, quality: HarmonyQuality?,
                 modes: [SeparationMode: Set<String>], harmony: HarmonyResult?) async {
        reset()
        if !stems.isEmpty { raw = (sourceID, stems) }
        if let lead, let backing, let quality { vocalSplit = (sourceID, quality, lead, backing) }
        for (mode, parts) in modes {
            var files = stems
            if mode == .harmony {
                guard let lead, let backing else { continue }
                files["vocals"] = nil
                files["lead"] = lead
                files["backing"] = backing
            }
            guard !files.isEmpty else { continue }
            let input = files
            guard let tracks = try? await Task.detached(priority: .userInitiated, operation: {
                try Self.makeTracks(raw: input, mode: mode, parts: parts)
            }).value else { continue }
            // 組み立て中に別の曲を開いたり分離し直したりしたら反映しない
            guard raw?.sourceID == sourceID || (raw == nil && stems.isEmpty), outputs[mode] == nil,
                  runningMode != mode else { continue }
            outputs[mode] = SeparationOutput(sourceID: sourceID, mode: mode, parts: parts, tracks: tracks,
                                             harmony: mode == .harmony ? harmony : nil)
        }
    }

    // MARK: - メイン／ハモリ

    private func splitVocals(files: [String: URL], source: AudioSource,
                             quality: HarmonyQuality) async throws -> (lead: URL, backing: URL) {
        // 同じ曲・同じ処理方法なら分離し直さない
        if let vocalSplit, vocalSplit.sourceID == source.id, vocalSplit.quality == quality {
            return (vocalSplit.lead, vocalSplit.backing)
        }
        guard let vocals = files["vocals"] else { throw RenderError.failed }
        let mix = source.url
        #if targetEnvironment(simulator)
        throw SeparationError.simulator
        #else
        phase = .splittingVocals(0)
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            Memory.clearCache()
        }
        let directory = FileStore.newStemDirectory()
        let lead = directory.appendingPathComponent("lead").appendingPathExtension("wav")
        let rest = directory.appendingPathComponent("rest").appendingPathExtension("wav")
        do {
            // iPhone のメモリ上限に収めるため、楽器分離のモデルを解放してから読み込む（使い終わったら手放す）
            separator = nil
            Memory.clearCache()
            let model: KaraokeRoformer
            do {
                model = try await Task.detached(priority: .userInitiated) { try KaraokeRoformer.load() }.value
            } catch {
                throw SeparationError.loadFailed(error.localizedDescription)
            }
            // メイン = モデル(元の曲)、rest = 元の曲 − メイン（伴奏＋ハモリ）
            try await Task.detached(priority: .userInitiated) { [weak self] in
                try await model.separate(mix: mix, vocals: vocals, lead: lead, rest: rest,
                                         quality: quality) { fraction in
                    Task { @MainActor in
                        guard let self, case .splittingVocals = self.phase else { return }
                        self.phase = .splittingVocals(fraction)
                    }
                }
            }.value
        }
        Memory.clearCache()
        try Task.checkCancellation()

        // ハモリ = rest を Demucs にかけて取り出したボーカル（メインが入力に無いので混ざらない）
        let separator = try await loadedSeparator()
        try Task.checkCancellation()
        phase = .separating(0)
        let audio = try DemucsAudio.load(rest, sampleRate: 44_100)
        let result = try await separator.separate(AudioTensor(audio)) { [weak self] progress in
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                guard let self, case .separating = self.phase else { return }
                self.phase = .separating(fraction)
            }
        }
        try Task.checkCancellation()
        let restDirectory = FileStore.newStemDirectory()
        try DemucsAudio.export(result, to: restDirectory)
        guard let backingVocals = Self.wavFiles(in: restDirectory).first(where: {
            $0.deletingPathExtension().lastPathComponent.lowercased() == "vocals"
        }) else { throw RenderError.failed }
        let backing = directory.appendingPathComponent("backing").appendingPathExtension("wav")
        try FileManager.default.moveItem(at: backingVocals, to: backing)
        try? FileManager.default.removeItem(at: restDirectory)
        try? FileManager.default.removeItem(at: rest)
        vocalSplit = (source.id, quality, lead, backing)
        return (lead, backing)
        #endif
    }

    // MARK: - 分離

    private func rawStems(for source: AudioSource, extractingVocals: Bool = false) async throws -> [String: URL] {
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

        phase = extractingVocals ? .extractingVocals(0) : .separating(0)
        // 配列を直接渡すと区切り（約7.8秒）ごとの進捗が受け取れる
        let audio = try DemucsAudio.load(source.url, sampleRate: 44_100)
        let result = try await separator.separate(AudioTensor(audio)) { [weak self] progress in
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                guard let self else { return }
                switch self.phase {
                case .separating: self.phase = .separating(fraction)
                case .extractingVocals: self.phase = .extractingVocals(fraction)
                default: break
                }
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
        // ハモリ分離で読み込み直すときは空きが一時的に少なく見えるため、最初に測った値を使い回す
        var options = SeparationOptions()
        if Self.memoryBudget == nil {
            let available = Int(os_proc_available_memory())
            if available > 0 { Self.memoryBudget = Int(Double(available) * 0.8) }
        }
        if let budget = Self.memoryBudget { options.memoryBudgetBytes = budget }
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
            if key != "other" && (keep.contains(key) || (mode == .karaoke && key == "vocals")) {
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
