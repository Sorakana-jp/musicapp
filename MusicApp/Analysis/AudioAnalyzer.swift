import AVFoundation

enum AudioAnalyzer {
    static func analyze(url: URL) throws -> AnalysisResult {
        let (samples, sampleRate) = try MonoReader.read(url: url, decimation: 4)
        let tempo = TempoEstimator.estimate(samples, sampleRate: sampleRate)
        // キーは AI モデル（22.05kHz 入力）。読み込めないときは従来の方法
        let key: (key: MusicalKey, confidence: Double)
        if let (mono22k, _) = try? MonoReader.read(url: url, decimation: 2),
           let cnn = try? KeyCNN.estimate(mono22k) {
            key = cnn
        } else {
            key = KeyEstimator.estimate(samples, sampleRate: sampleRate)
        }
        // メトロノームの起点は無音カットと同じ「曲の最初の音」
        let onset = (try? SilenceCutter.onsetSeconds(source: url)) ?? nil
        return AnalysisResult(bpm: tempo.bpm, beatOffset: onset ?? tempo.offset,
                              key: key.key, keyConfidence: key.confidence)
    }
}

/// 解析用にモノラル化・ダウンサンプリング（44.1kHz → 11.025kHz）
enum MonoReader {
    static func read(url: URL, decimation: Int) throws -> ([Float], Double) {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else {
            throw AudioLoaderError.unsupported
        }
        var output: [Float] = []
        output.reserveCapacity(Int(file.length) / decimation + 1)
        let scale = 1 / Float(channelCount * decimation)
        var accumulator: Float = 0
        var count = 0
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            for i in 0..<n {
                for c in 0..<channelCount { accumulator += data[c][i] }
                count += 1
                if count == decimation {
                    output.append(accumulator * scale)
                    accumulator = 0
                    count = 0
                }
            }
        }
        return (output, format.sampleRate / Double(decimation))
    }
}
