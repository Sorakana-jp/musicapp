import AVFoundation

/// 長い曲を区切って分離し、パートごとにクロスフェードでつなぎ直す
enum ChunkedStems {
    struct Chunks {
        let urls: [URL]
        let overlapFrames: Int
    }

    /// 区切り k は [k*step, k*step + step + overlap) を含む（最後は曲の終わりまで）
    static func split(source: URL, into directory: URL,
                      chunkSeconds: Double, overlapSeconds: Double) throws -> Chunks {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let sampleRate = format.sampleRate
        let step = AVAudioFramePosition(chunkSeconds * sampleRate)
        let overlap = AVAudioFramePosition(overlapSeconds * sampleRate)
        let total = input.length

        var urls: [URL] = []
        var start: AVAudioFramePosition = 0
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else {
            throw RenderError.failed
        }
        while true {
            let end = min(start + step + overlap, total)
            let url = directory.appendingPathComponent("chunk\(urls.count)").appendingPathExtension("caf")
            let output = try AVAudioFile(forWriting: url, settings: format.settings,
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            input.framePosition = start
            var remaining = end - start
            while remaining > 0 {
                let n = AVAudioFrameCount(min(remaining, AVAudioFramePosition(buffer.frameCapacity)))
                try input.read(into: buffer, frameCount: n)
                if buffer.frameLength == 0 { break }
                try output.write(from: buffer)
                remaining -= AVAudioFramePosition(buffer.frameLength)
            }
            urls.append(url)
            if end >= total { break }
            start += step
        }
        return Chunks(urls: urls, overlapFrames: Int(overlap))
    }

    /// パートごとの出力ファイルに、区切りの結果を順につなげて書き込む
    final class Writer: @unchecked Sendable {
        private let directory: URL
        private let overlapFrames: Int
        private var files: [String: AVAudioFile] = [:]
        private var urls: [String: URL] = [:]
        private var tails: [String: (left: [Float], right: [Float])] = [:]

        init(directory: URL, overlapFrames: Int) {
            self.directory = directory
            self.overlapFrames = overlapFrames
        }

        func append(stemFiles: [URL], isLast: Bool) throws {
            for url in stemFiles {
                let key = url.deletingPathExtension().lastPathComponent.lowercased()
                var (left, right) = try StemIO.readStereo(url)
                let count = min(left.count, right.count)
                var begin = 0

                if let tail = tails[key] {
                    // 前の区切りの終わりと今回の始まりをクロスフェード
                    let n = min(tail.left.count, count)
                    for i in 0..<n {
                        let w = Float(i + 1) / Float(n + 1)
                        left[i] = tail.left[i] * (1 - w) + left[i] * w
                        right[i] = tail.right[i] * (1 - w) + right[i] * w
                    }
                }

                var end = count
                if !isLast {
                    let keep = min(overlapFrames, count - begin)
                    end = count - keep
                    tails[key] = (Array(left[end..<count]), Array(right[end..<count]))
                } else {
                    tails[key] = nil
                }
                if end > begin {
                    try write(key: key, left: left, right: right, range: begin..<end)
                }
                begin = 0
            }
        }

        func finish() throws -> [URL] {
            files.removeAll()   // 閉じて確定させる
            return Array(urls.values)
        }

        private func write(key: String, left: [Float], right: [Float], range: Range<Int>) throws {
            let format = AudioLoader.targetFormat
            let file: AVAudioFile
            if let existing = files[key] {
                file = existing
            } else {
                let url = directory.appendingPathComponent(key).appendingPathExtension("wav")
                file = try AVAudioFile(forWriting: url,
                                       settings: WAVSettings.pcm16(sampleRate: format.sampleRate, channels: 2),
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
                files[key] = file
                urls[key] = url
            }
            let chunk = 65_536
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)),
                  let data = buffer.floatChannelData else { throw RenderError.failed }
            var start = range.lowerBound
            while start < range.upperBound {
                let n = min(chunk, range.upperBound - start)
                left.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress! + start, count: n) }
                right.withUnsafeBufferPointer { data[1].update(from: $0.baseAddress! + start, count: n) }
                buffer.frameLength = AVAudioFrameCount(n)
                try file.write(from: buffer)
                start += n
            }
        }
    }
}
