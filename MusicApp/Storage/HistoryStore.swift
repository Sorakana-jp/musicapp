import Foundation

/// カウント挿入の結果（音声は count.m4a）
struct SavedSilenceCut: Codable {
    var file: String
    var cutSeconds: Double
    var countBeats: Int
    var countSeconds: Double
}

/// 履歴1件 = 1曲。その曲で実行した全機能の結果をまとめて持つ
struct HistoryEntry: Codable, Identifiable {
    var id: UUID
    var name: String
    var duration: Double
    var lastUsed: Date
    /// 元の曲（保存が終わるまでは nil）
    var source: String?
    var analysis: AnalysisResult?
    var vocalRange: VocalRangeResult?
    /// Demucs の6パート（楽器分離・伴奏分離・ハモリ分離で共通に使う）
    var stems: [String: String] = [:]
    /// ハモリ分離のメイン・ハモリ
    var lead: String?
    var backing: String?
    var harmonyQuality: String?
    var harmony: HarmonyResult?
    /// 実行した分離（モード → 選んだパート）。Other / Instrumental は保存せず、開くときに作る
    var modes: [String: [String]] = [:]
    var silenceCut: SavedSilenceCut?
    /// モードごとのミキサー・キーBPM調整（例: "stems", "karaoke", "harmony"）
    var mixerStates: [String: SavedMixerState] = [:]

    func mixerState(for mode: SeparationMode, trackCount: Int) -> SavedMixerState? {
        guard let state = mixerStates[mode.rawValue], state.volumes.count == trackCount else { return nil }
        return state
    }

    mutating func setParts(_ parts: Set<String>, for mode: SeparationMode) {
        let key = mode.rawValue
        // 同じ本数でも別パートのフェーダーを引き継がない。
        if let previous = modes[key], Set(previous) != parts { mixerStates[key] = nil }
        modes[key] = parts.sorted()
    }
}

/// 音声は AAC 128kbps（4分の曲で1トラック約4MB）
private let historyBitRate = 128_000

/// 履歴の保存・読み込み・容量管理（合計 300MB まで。超えたら最後に使ったのが古い曲から消す）
@MainActor
final class HistoryStore: ObservableObject {
    static let limitBytes: Int64 = 300 * 1024 * 1024

    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var sizes: [UUID: Int64] = [:]
    /// 今開いている曲（自動削除しない）
    var protectedID: UUID?
    private var savingStems: Set<UUID> = []

    var totalBytes: Int64 { sizes.values.reduce(0, +) }

    init() { load() }

    func directory(_ id: UUID) -> URL {
        let url = FileStore.history.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func url(_ id: UUID, _ file: String) -> URL { directory(id).appendingPathComponent(file) }

    func entry(_ id: UUID) -> HistoryEntry? { entries.first { $0.id == id } }

    // MARK: - 追加・更新・削除

    func add(_ source: AudioSource) {
        let entry = HistoryEntry(id: source.id, name: source.name, duration: source.duration, lastUsed: Date())
        entries.insert(entry, at: 0)
        write(entry)
        let input = source.url, output = url(source.id, "source.m4a"), id = source.id
        Task {
            guard await Self.encode(input, to: output), self.entry(id) != nil else { return }
            update(id) { $0.source = "source.m4a" }
        }
    }

    func update(_ id: UUID, _ change: (inout HistoryEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
        write(entries[index])
        sizes[id] = Self.size(of: directory(id))
        enforceLimit()
    }

    func touch(_ id: UUID) {
        update(id) { $0.lastUsed = Date() }
        entries.sort { $0.lastUsed > $1.lastUsed }
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: FileStore.history.appendingPathComponent(id.uuidString))
        entries.removeAll { $0.id == id }
        sizes[id] = nil
    }

    // MARK: - 機能ごとの保存

    func saveSeparation(_ record: SeparationRecord) {
        guard let current = entry(record.sourceID) else { return }
        let id = record.sourceID
        update(id) { entry in
            entry.setParts(record.parts, for: record.mode)
            if record.mode == .harmony { entry.harmony = record.harmony }
        }
        Task {
            // 6パートは1回だけ保存する（どの分離でも同じもの）
            if current.stems.isEmpty, !record.stems.isEmpty, !savingStems.contains(id) {
                savingStems.insert(id)
                if let names = await saveAudio(record.stems, id: id, prefix: "stem_") {
                    update(id) { $0.stems = names }
                }
                savingStems.remove(id)
            }
            // メイン・ハモリは実行し直したら上書き
            if let lead = record.lead, let backing = record.backing, let quality = record.quality,
               let names = await saveAudio(["lead": lead, "backing": backing], id: id, prefix: "") {
                update(id) {
                    $0.lead = names["lead"]
                    $0.backing = names["backing"]
                    $0.harmonyQuality = quality.rawValue
                }
            }
        }
    }

    /// ミキサー・キーBPM調整を保存する（実行し直したら上書き。既定値のままなら保存しない＝容量を使わない）
    func saveMixerState(_ state: SavedMixerState, mode: SeparationMode, id: UUID) {
        let value = state.isDefault ? nil : state
        guard let current = entry(id), current.mixerStates[mode.rawValue] != value else { return }
        update(id) { $0.mixerStates[mode.rawValue] = value }
    }

    func saveSilenceCut(_ result: SilenceCutResult, id: UUID) {
        Task {
            guard let names = await saveAudio(["count": result.url], id: id, prefix: ""),
                  let file = names["count"] else { return }
            update(id) {
                $0.silenceCut = SavedSilenceCut(file: file, cutSeconds: result.cutSeconds,
                                                countBeats: result.countBeats, countSeconds: result.countSeconds)
            }
        }
    }

    // MARK: - Private

    /// 音声を AAC にして保存する。すでに履歴の中にあるファイル（履歴から開いたもの）はそのまま使う
    private func saveAudio(_ files: [String: URL], id: UUID, prefix: String) async -> [String: String]? {
        let dir = directory(id).standardizedFileURL
        var names: [String: String] = [:]
        for (key, input) in files {
            if input.deletingLastPathComponent().standardizedFileURL == dir {
                names[key] = input.lastPathComponent
                continue
            }
            let name = "\(prefix)\(key).m4a"
            guard entry(id) != nil, await Self.encode(input, to: dir.appendingPathComponent(name)) else { return nil }
            names[key] = name
        }
        return entry(id) == nil ? nil : names
    }

    private func enforceLimit() {
        while totalBytes > Self.limitBytes,
              let victim = entries.last(where: { $0.id != protectedID }) {
            delete(victim.id)
        }
    }

    private func write(_ entry: HistoryEntry) {
        guard let data = try? JSONEncoder().encode(entry) else { return }
        try? data.write(to: url(entry.id, "entry.json"), options: .atomic)
    }

    private func load() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: FileStore.history, includingPropertiesForKeys: nil)) ?? []
        var list: [HistoryEntry] = []
        for dir in dirs {
            let json = dir.appendingPathComponent("entry.json")
            if let data = try? Data(contentsOf: json),
               let entry = try? JSONDecoder().decode(HistoryEntry.self, from: data), entry.source != nil {
                list.append(entry)
            } else {
                // 元の曲の保存が終わる前にアプリが終了したものは消す
                try? fm.removeItem(at: dir)
            }
        }
        entries = list.sorted { $0.lastUsed > $1.lastUsed }
        for entry in entries { sizes[entry.id] = Self.size(of: directory(entry.id)) }
    }

    nonisolated private static func encode(_ input: URL, to output: URL) async -> Bool {
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: output)
            do {
                try MixExporter.export(tracks: [input], gains: [1], format: .m4a, bitRate: historyBitRate, to: output)
                return true
            } catch {
                try? FileManager.default.removeItem(at: output)
                return false
            }
        }.value
    }

    nonisolated private static func size(of directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
