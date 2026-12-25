// アプリのソースと同じモジュールで実行する分離処理の回帰チェック。
import AVFoundation

enum SeparationWindowChecks {
    static func run() throws {
        let step = DemucsStream.step
        let body = DemucsStream.body
        let window = Int(DemucsStream.segmentSeconds * Double(DemucsStream.rate))
        precondition(step == 257_985)
        for n in [2, step, window, body - 1, body, body + 1, 4 * body + 20_000] {
            for shift in [0, 1, 11_025, 22_050] {
                for lo in stride(from: 0, to: n, by: body) {
                    let hi = min(n, lo + body)
                    let input = DemucsStream.inputRange(for: lo..<hi, total: n)
                    // 保持区間に寄与する内部の窓は、曲全体で推論した場合と同じ位置・長さになる。
                    func windows(_ r: Range<Int>) -> [Range<Int>] {
                        stride(from: r.lowerBound - shift, to: r.upperBound, by: step).compactMap { pos in
                            let end = min(pos + window, r.upperBound)
                            guard end > lo, pos < hi else { return nil }
                            let from = pos - (window - (end - pos)) / 2
                            return max(from, r.lowerBound)..<min(from + window, r.upperBound)
                        }
                    }
                    precondition(windows(0..<n) == windows(input))
                }
            }
        }
        for width in [2, 4] { try checkOverlap(width) }
    }

    private static func checkOverlap(_ width: Int) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func file(_ name: String) throws -> AVAudioFile {
            try AVAudioFile(forWriting: dir.appendingPathComponent(name + ".wav"),
                            settings: WAVSettings.pcm16(sampleRate: 44_100, channels: 2),
                            commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        let lead = try file("lead"), rest = try file("rest")
        let step = 8 - width
        var overlap = KaraokeOverlap(size: 8, overlap: width)
        let mix = [[Float]](repeating: [Float](repeating: 0.5, count: 8), count: 2)
        let window = [Float](repeating: 1, count: 8)
        overlap.append(mix, window: window)
        try overlap.write(0..<step, mix: mix, lead: lead, rest: rest)
        overlap.advance()
        overlap.append(nil, window: window)
        try overlap.write(0..<8, mix: mix, lead: lead, rest: rest)
        lead.close()
        rest.close()
        for url in [lead.url, rest.url] {
            let pcm = try SeparationPCM(url)
            precondition(pcm.count == step + 8)
            let buffer = try pcm.read(0..<pcm.count)
            for i in 0..<pcm.count {
                let main: Float = i < step ? 0.5 : (i < 8 ? 0.25 : 0)
                let expected = url == lead.url ? main : 0.5 - main
                for c in 0..<2 {
                    precondition(abs(buffer.floatChannelData![c][i] - expected) < 0.0002)
                }
            }
        }
    }
}
