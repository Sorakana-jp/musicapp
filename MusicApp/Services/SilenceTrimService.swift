import Foundation
import AVFoundation
import Accelerate

/// M3: 3.5 無音カット・カウント
///
/// 処理手順 (summary.md):
/// 1. 音源冒頭の無音部分を検出
/// 2. 無音部分をカット
/// 3. 音源開始前にカウントを挿入
/// 4. カウント終了直後に音源が開始するようにする
final class SilenceTrimService {

    enum SilenceTrimError: Error, LocalizedError {
        case readFailed(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .readFailed(let r): return "読み込みに失敗しました: \(r)"
            case .writeFailed(let r): return "書き込みに失敗しました: \(r)"
            }
        }
    }

    /// 冒頭の無音部分の長さを検出する
    func detectLeadingSilence(audioFileURL: URL, settings: SilenceCountSettings) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: audioFileURL)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw SilenceTrimError.readFailed("バッファ確保に失敗")
        }
        try file.read(into: buffer)
        guard let channelData = buffer.floatChannelData else {
            throw SilenceTrimError.readFailed("チャンネルデータの取得に失敗")
        }

        let frameLength = Int(buffer.frameLength)
        let windowSize = Int(format.sampleRate * 0.02) // 20msウィンドウ
        let thresholdLinear = powf(10.0, settings.silenceThresholdDB / 20.0)

        var index = 0
        while index + windowSize < frameLength {
            var rms: Float = 0
            let samples = Array(UnsafeBufferPointer(start: channelData[0] + index, count: windowSize))
            vDSP_rmsqv(samples, 1, &rms, vDSP_Length(windowSize))
            if rms > thresholdLinear {
                return Double(index) / format.sampleRate
            }
            index += windowSize
        }
        return Double(frameLength) / format.sampleRate // 全て無音
    }

    /// 冒頭の無音をカットし、指定拍数分のカウント音を先頭に挿入した新しいファイルを生成する。
    /// カウント終了直後に(無音をカットした)音源本体が開始するよう結合する。
    func trimAndInsertCount(
        audioFileURL: URL,
        bpm: Double,
        settings: SilenceCountSettings
    ) throws -> URL {
        let leadingSilence = try detectLeadingSilence(audioFileURL: audioFileURL, settings: settings)

        let inputFile = try AVAudioFile(forReading: audioFileURL)
        let format = inputFile.processingFormat

        // カウント音源を生成（拍数 x クリック音）
        let beatDuration = 60.0 / bpm
        let countBuffer = try generateCountClickBuffer(
            format: format,
            beats: settings.countBeats,
            beatDuration: beatDuration
        )

        // 無音部分をスキップした本体音源を読み込む
        let skipFrames = AVAudioFramePosition(leadingSilence * format.sampleRate)
        inputFile.framePosition = skipFrames
        let remainingFrames = AVAudioFrameCount(inputFile.length - skipFrames)
        guard let bodyBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: remainingFrames) else {
            throw SilenceTrimError.readFailed("本体バッファ確保に失敗")
        }
        try inputFile.read(into: bodyBuffer)

        // 出力ファイルへ カウント + 本体 を連結して書き出す
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("caf")
        let outputFile = try AVAudioFile(forWriting: outputURL, settings: format.settings)
        try outputFile.write(from: countBuffer)
        try outputFile.write(from: bodyBuffer)

        return outputURL
    }

    private func generateCountClickBuffer(
        format: AVAudioFormat,
        beats: Int,
        beatDuration: TimeInterval
    ) throws -> AVAudioPCMBuffer {
        let totalFrames = AVAudioFrameCount(beatDuration * Double(beats) * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames) else {
            throw SilenceTrimError.writeFailed("カウント音バッファ確保に失敗")
        }
        buffer.frameLength = totalFrames

        let clickDuration = 0.03 // 30msの短いクリック音
        let clickFrames = Int(clickDuration * format.sampleRate)
        let beatFrames = Int(beatDuration * format.sampleRate)

        for channel in 0..<Int(format.channelCount) {
            guard let data = buffer.floatChannelData?[channel] else { continue }
            for beat in 0..<beats {
                let start = beat * beatFrames
                for i in 0..<clickFrames where start + i < Int(totalFrames) {
                    // 簡易クリック音: 1000Hzサイン波をクリック長で減衰
                    let t = Double(i) / format.sampleRate
                    let envelope = 1.0 - (Double(i) / Double(clickFrames))
                    data[start + i] = Float(sin(2.0 * Double.pi * 1000.0 * t) * envelope * 0.8)
                }
            }
        }
        return buffer
    }
}
