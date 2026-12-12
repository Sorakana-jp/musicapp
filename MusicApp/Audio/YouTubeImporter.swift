import Foundation
import YouTubeKit

enum YouTubeImportError: LocalizedError {
    case invalidURL
    case noAudioFormat
    case downloadFailed(String)
    case extractFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: "YouTubeのURLが正しくありません"
        case .noAudioFormat: "読み込める音声が見つかりませんでした"
        case .downloadFailed(let message): "ダウンロードに失敗しました: \(message)"
        case .extractFailed(let message): "動画の情報を取得できませんでした: \(message)"
        }
    }
}

/// YouTubeKit（Swift 製・Python 不要）で URL から音声を取得する
/// まず端末内で解析し、YouTube 側の仕様変更で失敗したときだけ YouTubeKit のリモート解析に切り替える
@MainActor
enum YouTubeImporter {
    enum Stage {
        case fetchingInfo
        case downloading(Double)
        case converting
    }

    static func importAudio(from url: URL, stage: @escaping (Stage) -> Void) async throws -> (title: String, file: URL) {
        guard let host = url.host?.lowercased(),
              host.contains("youtube.com") || host.contains("youtu.be") else {
            throw YouTubeImportError.invalidURL
        }

        stage(.fetchingInfo)
        let video = YouTube(url: url, methods: [.local, .remote])
        let streams: [YouTubeKit.Stream]
        do {
            streams = try await video.streams
        } catch {
            throw YouTubeImportError.extractFailed(String(describing: error))
        }
        let title = (try? await video.metadata)?.title ?? "YouTube"

        guard let stream = bestAudioStream(streams) else { throw YouTubeImportError.noAudioFormat }
        try await stream.waitUntilAvailable()   // 広告付き動画は少し待たないと 403 になる

        stage(.downloading(0))
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(stream.fileExtension.rawValue)
        defer { try? FileManager.default.removeItem(at: temp) }
        try await download(URLRequest(url: stream.url), to: temp) { stage(.downloading($0)) }

        stage(.converting)
        let converted = try await AudioLoader.convert(temp)
        return (title, converted)
    }

    /// AVFoundation で読める音声のみの m4a → 音声付き mp4（低解像度）の順
    private static func bestAudioStream(_ streams: [YouTubeKit.Stream]) -> YouTubeKit.Stream? {
        if let audio = streams.filterAudioOnly()
            .filter({ $0.fileExtension == .m4a && $0.isNativelyPlayable })
            .highestAudioBitrateStream() {
            return audio
        }
        return streams.filterVideoAndAudio()
            .filter { $0.fileExtension == .mp4 && $0.isNativelyPlayable }
            .lowestResolutionStream()
    }

    /// 速度制限を避けるため 8MB ずつ分けてダウンロードする
    private static func download(_ request: URLRequest, to file: URL,
                                 progress: @escaping (Double) -> Void) async throws {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }

        let chunk = 8 * 1024 * 1024
        var offset = 0
        var total: Int?
        while true {
            try Task.checkCancellation()
            var ranged = request
            ranged.setValue("bytes=\(offset)-\(offset + chunk - 1)", forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: ranged)
            guard let http = response as? HTTPURLResponse else {
                throw YouTubeImportError.downloadFailed("応答がありません")
            }
            guard http.statusCode == 200 || http.statusCode == 206 else {
                if http.statusCode == 416 && offset > 0 { break }
                throw YouTubeImportError.downloadFailed("HTTP \(http.statusCode)")
            }
            try handle.write(contentsOf: data)
            offset += data.count

            if let range = http.value(forHTTPHeaderField: "Content-Range"),
               let size = range.split(separator: "/").last.flatMap({ Int($0) }) {
                total = size
            }
            if let total, total > 0 { progress(min(1, Double(offset) / Double(total))) }
            if http.statusCode == 200 || data.count < chunk { break }
            if let total, offset >= total { break }
        }
    }
}
