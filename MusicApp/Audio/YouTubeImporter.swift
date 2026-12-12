import Foundation
import YoutubeDL

enum YouTubeImportError: LocalizedError {
    case invalidURL
    case noAudioFormat
    case downloadFailed(String)
    case extractFailed(String)

    var errorDescription: String? {
        switch self {
        case .extractFailed(let message): "動画の情報を取得できませんでした: \(message)"
        case .invalidURL: "URLが正しくありません"
        case .noAudioFormat: "読み込める音声が見つかりませんでした"
        case .downloadFailed(let message): "ダウンロードに失敗しました: \(message)"
        }
    }
}

/// yt-dlp（YoutubeDL-iOS）で URL から音声を取得する
/// Python は最初に動かしたスレッドでしか呼べないため、メインスレッドでまとめて扱う
@MainActor
enum YouTubeImporter {
    enum Stage {
        case preparing            // 初回のみ yt-dlp 本体の取得
        case fetchingInfo
        case downloading(Double)
        case converting
    }

    private static var youtubeDL: YoutubeDL?

    static func importAudio(from url: URL, stage: @escaping (Stage) -> Void) async throws -> (title: String, file: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw YouTubeImportError.invalidURL
        }

        if !FileManager.default.fileExists(atPath: YoutubeDL.pythonModuleURL.path) {
            stage(.preparing)
            try await YoutubeDL.downloadPythonModule()
        }

        stage(.fetchingInfo)
        await Task.yield()   // 表示を更新してから重い処理に入る
        let ydl = youtubeDL ?? YoutubeDL()
        youtubeDL = ydl
        let info: Info
        do {
            (_, info) = try await ydl.extractInfo(url: url)
        } catch {
            // PythonError は localizedDescription では中身が出ないため、Python 側の例外の全文を表示する
            let detail = String(describing: error)
            // 一度失敗した yt-dlp は次回取り直す（古い・壊れた版のままにしない）
            try? FileManager.default.removeItem(at: YoutubeDL.pythonModuleURL)
            youtubeDL = nil
            throw YouTubeImportError.extractFailed(detail)
        }

        guard let format = bestAudioFormat(info.formats), let request = format.urlRequest else {
            throw YouTubeImportError.noAudioFormat
        }

        stage(.downloading(0))
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(format.ext)
        defer { try? FileManager.default.removeItem(at: temp) }
        try await download(request, expectedSize: format.filesize, to: temp) { stage(.downloading($0)) }

        stage(.converting)
        let converted = try await AudioLoader.convert(temp)
        return (info.title, converted)
    }

    /// AVFoundation で読める形式のうち一番良い音声（m4a の音声のみ → 音声付き mp4 の順）
    private static func bestAudioFormat(_ formats: [Format]) -> Format? {
        let audioOnly = formats
            .filter { $0.isAudioOnly && $0.ext == "m4a" && $0.urlRequest != nil }
            .max { ($0.abr ?? 0) < ($1.abr ?? 0) }
        if let audioOnly { return audioOnly }
        // 音声付き動画はサイズを抑えるため解像度の低いものを選ぶ
        return formats
            .filter { $0.ext == "mp4" && ($0.acodec ?? "none") != "none" && $0.urlRequest != nil }
            .min { ($0.height ?? 0) < ($1.height ?? 0) }
    }

    /// 速度制限を避けるため 8MB ずつ分けてダウンロードする（YoutubeDL-iOS と同じ方式）
    private static func download(_ request: URLRequest, expectedSize: Int?, to file: URL,
                                 progress: @escaping (Double) -> Void) async throws {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }

        let chunk = 8 * 1024 * 1024
        var offset = 0
        var total = expectedSize
        while true {
            try Task.checkCancellation()
            var ranged = request
            ranged.setValue("bytes=\(offset)-\(offset + chunk - 1)", forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: ranged)
            guard let http = response as? HTTPURLResponse else {
                throw YouTubeImportError.downloadFailed("応答がありません")
            }
            guard http.statusCode == 200 || http.statusCode == 206 else {
                if http.statusCode == 416 && offset > 0 { break }   // 末尾まで取得済み
                throw YouTubeImportError.downloadFailed("HTTP \(http.statusCode)")
            }
            try handle.write(contentsOf: data)
            offset += data.count

            if let range = http.value(forHTTPHeaderField: "Content-Range"),
               let size = range.split(separator: "/").last.flatMap({ Int($0) }) {
                total = size
            }
            if let total, total > 0 { progress(min(1, Double(offset) / Double(total))) }

            // 200 は全体が一度に返ってきた場合。206 で要求より短ければ最後の塊
            if http.statusCode == 200 || data.count < chunk { break }
            if let total, offset >= total { break }
        }
    }
}
