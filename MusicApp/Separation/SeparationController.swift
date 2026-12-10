import Foundation
import Demucs

/// Demucs（htdemucs_6s）による分離。楽器分離・伴奏分離で同じモデルを共有する
@MainActor
final class SeparationController: ObservableObject {
    @Published private(set) var phase: SeparationPhase = .idle
    @Published private(set) var outputs: [SeparationMode: SeparationOutput] = [:]

    private static let model: DemucsModel = .sixStem
    private var engine: DemucsEngine?
    private var task: Task<Void, Never>?
    private var runningMode: SeparationMode?

    static func configure() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let directory = caches.appendingPathComponent("demucs", isDirectory: true)
        // 保存先フォルダが無いと読み込みに失敗するため先に作成する
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        DemucsEngine.configureCacheDirectory(directory)
    }

    var isModelDownloaded: Bool { DemucsEngine.isDownloaded(Self.model) }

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
            } catch DemucsError.cancelled {
            } catch {
                if !Task.isCancelled { onError(error.localizedDescription) }
            }
            if !Task.isCancelled {
                phase = .idle
                runningMode = nil
                task = nil
            }
        }
    }

    private func separate(mode: SeparationMode, source: AudioSource) async throws -> SeparationOutput {
        if !DemucsEngine.isDownloaded(Self.model) {
            phase = .downloading(0)
            try await DemucsEngine.download(Self.model) { [weak self] progress in
                Task { @MainActor in
                    guard let self, case .downloading = self.phase else { return }
                    self.phase = .downloading(progress.fraction)
                }
            }
        }
        try Task.checkCancellation()

        phase = .loading
        let engine = try await loadedEngine()
        let url = source.url
        let pcm = try await Task.detached(priority: .userInitiated) { try StemIO.readStereo(url) }.value
        try Task.checkCancellation()

        phase = .separating(0)
        let stems = try await engine.separate(left: pcm.left, right: pcm.right, sampleRate: 44_100) { [weak self] progress in
            Task { @MainActor in
                guard let self, case .separating = self.phase else { return }
                self.phase = .separating(progress.fraction)
            }
        }
        try Task.checkCancellation()

        phase = .writing
        let parts = stems.map { (kind: $0.kind.rawValue, left: $0.left, right: $0.right) }
        let tracks = try await Task.detached(priority: .userInitiated) {
            try Self.write(parts: parts, mode: mode)
        }.value
        return SeparationOutput(sourceID: source.id, mode: mode, tracks: tracks)
    }

    private func loadedEngine() async throws -> DemucsEngine {
        if let engine { return engine }
        #if targetEnvironment(simulator)
        throw SeparationError.simulator
        #else
        let newEngine = DemucsEngine()
        do {
            _ = try await newEngine.load(Self.model)
        } catch {
            // 途中で切れたダウンロードなど壊れたモデルが原因のことがあるため、
            // 削除して1回だけ再ダウンロードしてから読み込み直す
            _ = DemucsEngine.deleteDownload(Self.model)
            phase = .downloading(0)
            try await DemucsEngine.download(Self.model) { [weak self] progress in
                Task { @MainActor in
                    guard let self, case .downloading = self.phase else { return }
                    self.phase = .downloading(progress.fraction)
                }
            }
            try Task.checkCancellation()
            phase = .loading
            do {
                _ = try await newEngine.load(Self.model)
            } catch {
                throw SeparationError.loadFailed(error.localizedDescription)
            }
        }
        engine = newEngine
        return newEngine
        #endif
    }

    nonisolated private static func write(parts: [(kind: String, left: [Float], right: [Float])],
                                          mode: SeparationMode) throws -> [StemTrack] {
        let directory = FileStore.newStemDirectory()
        let sorted = parts.sorted { StemIO.info(for: $0.kind).order < StemIO.info(for: $1.kind).order }

        switch mode {
        case .stems:
            return try sorted.map { part in
                let info = StemIO.info(for: part.kind)
                let url = directory.appendingPathComponent(info.name).appendingPathExtension("wav")
                try StemIO.writeStereo(left: part.left, right: part.right, to: url)
                return StemTrack(name: info.name, icon: info.icon, url: url)
            }
        case .karaoke:
            let count = parts.map { $0.left.count }.max() ?? 0
            var vocalL = [Float](repeating: 0, count: count), vocalR = vocalL
            var instL = vocalL, instR = vocalL
            for part in parts {
                let isVocal = StemIO.info(for: part.kind).order == 0
                for i in 0..<min(count, part.left.count, part.right.count) {
                    if isVocal {
                        vocalL[i] += part.left[i]; vocalR[i] += part.right[i]
                    } else {
                        instL[i] += part.left[i]; instR[i] += part.right[i]
                    }
                }
            }
            let vocalURL = directory.appendingPathComponent("Vocal").appendingPathExtension("wav")
            let instURL = directory.appendingPathComponent("Instrumental").appendingPathExtension("wav")
            try StemIO.writeStereo(left: vocalL, right: vocalR, to: vocalURL)
            try StemIO.writeStereo(left: instL, right: instR, to: instURL)
            return [StemTrack(name: "Vocal", icon: "music.mic", url: vocalURL),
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
