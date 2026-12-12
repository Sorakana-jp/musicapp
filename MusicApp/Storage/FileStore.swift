import Foundation

enum FileStore {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private static func directory(_ name: String) -> URL {
        let url = documents.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 内部形式に変換した音源
    static var sources: URL { directory("Sources") }
    /// 書き出しファイル（ファイルアプリからも見える）
    static var exports: URL { directory("Exports") }

    /// 分離したパート
    static var stems: URL { directory("Stems") }

    /// 履歴（ファイルアプリには見せない場所に置く。起動時にも消さない）
    static var history: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("History", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func newStemDirectory() -> URL {
        let url = stems.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func newSourceURL() -> URL {
        sources.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
    }

    static func exportURL(base: String, suffix: String, ext: String) -> URL {
        let safe = base.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let url = exports.appendingPathComponent("\(safe)_\(suffix)").appendingPathExtension(ext)
        try? FileManager.default.removeItem(at: url)
        return url
    }

    static func resetWorkingFiles() {
        try? FileManager.default.removeItem(at: sources)
        try? FileManager.default.removeItem(at: stems)
    }
}
