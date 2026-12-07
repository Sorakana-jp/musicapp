import Foundation
import AVFoundation
import Accelerate

/// M3: 3.3 キー・BPM推定・変更
///
/// BPM推定はオンセット検出+自己相関、キー推定はクロマベクトル(Krumhansl-Schmuckler)で行う。
/// 単独実行可能(summary.md 3.3要件)。
final class KeyBPMEstimationService {

    private static let keyNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// 音源ファイルからBPMとキーを推定する
    func estimate(audioFileURL: URL) async throws -> AnalysisResult {
        let file = try AVAudioFile(forReading: audioFileURL)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw NSError(domain: "KeyBPMEstimationService", code: 1, userInfo: [NSLocalizedDescriptionKey: "バッファ確保に失敗"])
        }
        try file.read(into: buffer)

        let bpm = estimateBPM(buffer: buffer, sampleRate: format.sampleRate)
        let key = estimateKey(buffer: buffer, sampleRate: format.sampleRate)

        return AnalysisResult(estimatedKey: key, estimatedBPM: bpm)
    }

    // MARK: - BPM推定（オンセット強度の自己相関）

    private func estimateBPM(buffer: AVAudioPCMBuffer, sampleRate: Double) -> Double {
        guard let channelData = buffer.floatChannelData else { return 120.0 }
        let frameLength = Int(buffer.frameLength)
        let samples = Array(UnsafeBufferPointer(start: channelData[0], count: frameLength))

        // 1. エネルギーのオンセット強度を一定ホップで計算
        let hopSize = 512
        var onsetEnvelope: [Float] = []
        var previousEnergy: Float = 0
        var index = 0
        while index + hopSize < samples.count {
            var energy: Float = 0
            vDSP_rmsqv(Array(samples[index..<(index + hopSize)]), 1, &energy, vDSP_Length(hopSize))
            let diff = max(energy - previousEnergy, 0)
            onsetEnvelope.append(diff)
            previousEnergy = energy
            index += hopSize
        }

        guard onsetEnvelope.count > 2 else { return 120.0 }

        // 2. オンセット強度系列の自己相関を取り、60-200BPM相当のラグでピークを探す
        let hopRate = sampleRate / Double(hopSize)
        let minBPM = 60.0, maxBPM = 200.0
        let minLag = Int(hopRate * 60.0 / maxBPM)
        let maxLag = min(Int(hopRate * 60.0 / minBPM), onsetEnvelope.count - 1)

        var bestLag = minLag
        var bestScore: Float = -Float.greatestFiniteMagnitude
        for lag in max(minLag, 1)...max(maxLag, minLag + 1) {
            var score: Float = 0
            var count = 0
            for i in 0..<(onsetEnvelope.count - lag) {
                score += onsetEnvelope[i] * onsetEnvelope[i + lag]
                count += 1
            }
            if count > 0 {
                score /= Float(count)
                if score > bestScore {
                    bestScore = score
                    bestLag = lag
                }
            }
        }

        let bpm = 60.0 * hopRate / Double(bestLag)
        return bpm
    }

    // MARK: - キー推定（クロマベクトル + Krumhansl-Schmuckler）

    private func estimateKey(buffer: AVAudioPCMBuffer, sampleRate: Double) -> String {
        guard let chroma = computeChromaVector(buffer: buffer, sampleRate: sampleRate) else {
            return "C"
        }

        // Krumhansl-Schmuckler メジャー/マイナー プロファイル
        let majorProfile: [Float] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        let minorProfile: [Float] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

        var bestScore: Float = -Float.greatestFiniteMagnitude
        var bestKeyIndex = 0
        var bestIsMinor = false

        for rotation in 0..<12 {
            let rotatedMajor = rotate(majorProfile, by: rotation)
            let rotatedMinor = rotate(minorProfile, by: rotation)
            let majorScore = correlation(chroma, rotatedMajor)
            let minorScore = correlation(chroma, rotatedMinor)

            if majorScore > bestScore {
                bestScore = majorScore
                bestKeyIndex = rotation
                bestIsMinor = false
            }
            if minorScore > bestScore {
                bestScore = minorScore
                bestKeyIndex = rotation
                bestIsMinor = true
            }
        }

        let keyName = Self.keyNames[bestKeyIndex]
        return bestIsMinor ? "\(keyName)m" : keyName
    }

    private func computeChromaVector(buffer: AVAudioPCMBuffer, sampleRate: Double) -> [Float]? {
        guard let channelData = buffer.floatChannelData else { return nil }
        let frameLength = Int(buffer.frameLength)
        let fftSize = 4096
        guard frameLength >= fftSize else { return nil }

        let samples = Array(UnsafeBufferPointer(start: channelData[0], count: min(frameLength, fftSize * 16)))

        var chroma = [Float](repeating: 0, count: 12)
        let log2n = vDSP_Length(log2(Double(fftSize)))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var windowIndex = 0
        var windowCount = 0
        while windowIndex + fftSize <= samples.count {
            let windowSamples = Array(samples[windowIndex..<(windowIndex + fftSize)])
            if let magnitudes = fftMagnitudes(windowSamples, fftSize: fftSize, setup: fftSetup) {
                accumulateChroma(magnitudes: magnitudes, sampleRate: sampleRate, fftSize: fftSize, into: &chroma)
                windowCount += 1
            }
            windowIndex += fftSize // ノンオーバーラップ。精度向上時は50%オーバーラップへ変更可
        }

        guard windowCount > 0 else { return nil }
        var normalized = chroma
        var sum: Float = 0
        vDSP_sve(normalized, 1, &sum, vDSP_Length(normalized.count))
        if sum > 0 {
            var divisor = sum
            vDSP_vsdiv(normalized, 1, &divisor, &normalized, 1, vDSP_Length(normalized.count))
        }
        return normalized
    }

    private func fftMagnitudes(_ samples: [Float], fftSize: Int, setup: FFTSetup) -> [Float]? {
        var realp = [Float](repeating: 0, count: fftSize / 2)
        var imagp = [Float](repeating: 0, count: fftSize / 2)
        var windowed = samples
        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        vDSP_vmul(windowed, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))

        var magnitudes = [Float](repeating: 0, count: fftSize / 2)
        realp.withUnsafeMutableBufferPointer { realPtr in
            imagp.withUnsafeMutableBufferPointer { imagPtr in
                var splitComplex = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                windowed.withUnsafeBufferPointer { windowedPtr in
                    windowedPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &splitComplex, 1, vDSP_Length(fftSize / 2))
                    }
                }
                vDSP_fft_zrip(setup, &splitComplex, 1, vDSP_Length(log2(Double(fftSize))), FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&splitComplex, 1, &magnitudes, 1, vDSP_Length(fftSize / 2))
            }
        }
        return magnitudes
    }

    private func accumulateChroma(magnitudes: [Float], sampleRate: Double, fftSize: Int, into chroma: inout [Float]) {
        let binWidth = sampleRate / Double(fftSize)
        for bin in 1..<magnitudes.count {
            let freq = Double(bin) * binWidth
            guard freq > 20, freq < 5000 else { continue }
            // 周波数からMIDIノート番号相当を計算し、12音階に畳み込む
            let midiNote = 69.0 + 12.0 * log2(freq / 440.0)
            let pitchClass = Int(midiNote.rounded()) % 12
            let index = ((pitchClass % 12) + 12) % 12
            chroma[index] += magnitudes[bin]
        }
    }

    private func rotate(_ array: [Float], by amount: Int) -> [Float] {
        let n = array.count
        return (0..<n).map { array[($0 - amount + n * 2) % n] }
    }

    private func correlation(_ a: [Float], _ b: [Float]) -> Float {
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(a.count))
        return result
    }

    // MARK: - キー変更（ピッチシフト）/ BPM変更（テンポ変更）

    /// AVAudioUnitTimePitch を使ってピッチシフト・テンポ変更を行う。
    /// キー変更とBPM変更は要件上別処理として扱うため、それぞれ独立して適用可能。
    func applyPitchAndTempo(
        to engine: AVAudioEngine,
        player: AVAudioPlayerNode,
        semitones: Int,
        tempoRate: Double
    ) -> AVAudioUnitTimePitch {
        let timePitch = AVAudioUnitTimePitch()
        timePitch.pitch = Float(semitones) * 100.0 // セント単位 (1半音 = 100cent)
        timePitch.rate = Float(tempoRate)
        engine.attach(timePitch)
        return timePitch
    }
}
