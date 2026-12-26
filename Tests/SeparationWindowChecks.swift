// アプリのソースと同じモジュールで実行する分離処理の回帰チェック。
import AVFoundation

enum SeparationWindowChecks {
    static func run() throws {
        let step = DemucsStream.step
        let body = DemucsStream.body
        let window = Int(DemucsStream.segmentSeconds * Double(DemucsStream.rate))
        precondition(step == 257_985)
        let cut = body + window - step
        let sizes = [2, step, window, body, cut - 1, cut, cut + 1,
                     cut + step - 1, cut + step, cut + step + 1, 4 * body + 20_000]
        for n in sizes {
            for shift in [0, 1, 11_025, 22_049, 22_050] {
                var position = 0
                var calls = 0
                while position < n {
                    let (input, output) = DemucsStream.ranges(from: position, total: n)
                    precondition(output.lowerBound == position && !output.isEmpty && output.upperBound <= n)
                    precondition(input.lowerBound % step == 0 && input.count <= body + window + step)
                    // 推論位置、実際の音声範囲、短い末尾の切り出し長を全曲処理と比較。
                    func windows(_ r: Range<Int>) -> [[Int]] {
                        stride(from: r.lowerBound - shift, to: r.upperBound, by: step).compactMap { pos in
                            let end = min(pos + window, r.upperBound)
                            guard end > output.lowerBound, pos < output.upperBound else { return nil }
                            let from = pos - (window - (end - pos)) / 2
                            return [pos, end, max(from, r.lowerBound), min(from + window, r.upperBound)]
                        }
                    }
                    precondition(windows(0..<n) == windows(input))
                    calls += (input.count + shift + step - 1) / step
                    position = output.upperBound
                }
                var oldCalls = 0
                for lo in stride(from: 0, to: n, by: body) {
                    let size = min(n, lo + body + 2 * step) - max(0, lo - 2 * step)
                    oldCalls += (size + shift + step - 1) / step
                }
                precondition(calls <= oldCalls)
                if n > 4 * body { precondition(calls < oldCalls) }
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
        let lead = try file("lead"), backing = try file("backing")
        let step = 8 - width
        var main = KaraokeOverlap(size: 8, overlap: width)
        var back = KaraokeOverlap(size: 8, overlap: width)
        func stereo(_ value: Float) -> [[Float]] {
            [[Float](repeating: value, count: 8), [Float](repeating: -value, count: 8)]
        }
        let window = [Float](repeating: 1, count: 8)
        main.append(stereo(0.5), window: window)
        back.append(stereo(0.125), window: window)
        try main.write(0..<step, to: lead)
        try back.write(0..<step, to: backing)
        main.advance()
        back.advance()
        main.append(stereo(0), window: window)
        back.append(stereo(0.375), window: window)
        try main.write(0..<8, to: lead)
        try back.write(0..<8, to: backing)
        lead.close()
        backing.close()
        for url in [lead.url, backing.url] {
            let pcm = try SeparationPCM(url)
            precondition(pcm.count == step + 8)
            let buffer = try pcm.read(0..<pcm.count)
            for i in 0..<pcm.count {
                let a: Float = i < step ? 0.5 : (i < 8 ? 0.25 : 0)
                let b: Float = i < step ? 0.125 : (i < 8 ? 0.25 : 0.375)
                let expected = url == lead.url ? a : b
                precondition(abs(buffer.floatChannelData![0][i] - expected) < 0.0002)
                precondition(abs(buffer.floatChannelData![1][i] + expected) < 0.0002)
            }
        }
    }
}
