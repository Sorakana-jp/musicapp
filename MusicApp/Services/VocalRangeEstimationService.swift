import Foundation
import AVFoundation
import Accelerate

/// M4: 3.6 ボーカル音域推定
///
/// README.md記載の方針に基づき、YIN(自己相関ベース)のピッチ検出で
/// フレームごとの基本周波数(F0)を推定し、有声区間の最高音・最低音を算出する。
/// (分離済みの単独ボーカル音源が入力されることを前提とする)
final class VocalRangeEstimationService {

    struct Result {
        /// 日本式のボーカル音域表記（例: "hiC", "mid2G#", "lowG"）
        var highestNote: String
        var lowestNote: String
    }

    private static let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// 分離済みのボーカル音源から音域（最高音・最低音）を推定する
    func estimateRange(vocalFileURL: URL) async throws -> Result {
        let file = try AVAudioFile(forReading: vocalFileURL)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw NSError(domain: "VocalRangeEstimationService", code: 1, userInfo: [NSLocalizedDescriptionKey: "バッファ確保に失敗"])
        }
        try file.read(into: buffer)

        let pitches = detectPitchesYIN(buffer: buffer, sampleRate: format.sampleRate)
        // 誤検出(極端に低い/高いピッチ、無声区間の揺らぎ)を除外(summary.md 3.6要件)
        let validPitches = pitches.filter { $0 > 65.0 && $0 < 1400.0 } // E2(~65Hz)〜F6(~1397Hz)程度の人声帯域

        guard let minFreq = validPitches.min(), let maxFreq = validPitches.max() else {
            throw NSError(domain: "VocalRangeEstimationService", code: 2, userInfo: [NSLocalizedDescriptionKey: "有声区間が検出できませんでした"])
        }

        return Result(
            highestNote: frequencyToJapaneseVocalNotation(maxFreq),
            lowestNote: frequencyToJapaneseVocalNotation(minFreq)
        )
    }

    // MARK: - YINアルゴリズムによるフレームごとのピッチ検出

    private func detectPitchesYIN(buffer: AVAudioPCMBuffer, sampleRate: Double) -> [Double] {
        guard let channelData = buffer.floatChannelData else { return [] }
        let frameLength = Int(buffer.frameLength)

        let windowSize = 2048
        let hopSize = 512
        let threshold: Float = 0.15 // YINの絶対閾値（この値以下の最小ラグを採用）

        var pitches: [Double] = []
        var index = 0
        while index + windowSize < frameLength {
            let window = Array(UnsafeBufferPointer(start: channelData[0] + index, count: windowSize))
            if let f0 = yinPitch(window: window, sampleRate: sampleRate, threshold: threshold) {
                pitches.append(f0)
            }
            index += hopSize
        }
        return pitches
    }

    /// YINアルゴリズム本体（差分関数 + 累積正規化平均 + 閾値探索）
    private func yinPitch(window: [Float], sampleRate: Double, threshold: Float) -> Double? {
        let maxLag = window.count / 2
        var diff = [Float](repeating: 0, count: maxLag)

        // 差分関数 d(tau) = sum((x[i] - x[i+tau])^2)
        for lag in 1..<maxLag {
            var sum: Float = 0
            let count = window.count - lag
            for i in 0..<count {
                let delta = window[i] - window[i + lag]
                sum += delta * delta
            }
            diff[lag] = sum
        }

        // 累積正規化平均差分関数 d'(tau)
        var cumulativeMeanNormalizedDiff = [Float](repeating: 1.0, count: maxLag)
        var runningSum: Float = 0
        for lag in 1..<maxLag {
            runningSum += diff[lag]
            cumulativeMeanNormalizedDiff[lag] = diff[lag] * Float(lag) / max(runningSum, 1e-10)
        }

        // 閾値を最初に下回るラグを探索（絶対閾値法）
        var bestLag = -1
        for lag in 2..<(maxLag - 1) {
            if cumulativeMeanNormalizedDiff[lag] < threshold {
                // ローカル最小値まで進める
                var currentLag = lag
                while currentLag + 1 < maxLag &&
                      cumulativeMeanNormalizedDiff[currentLag + 1] < cumulativeMeanNormalizedDiff[currentLag] {
                    currentLag += 1
                }
                bestLag = currentLag
                break
            }
        }

        guard bestLag > 0 else { return nil }

        // 無声音（周期性が弱い）の場合は棄却
        guard cumulativeMeanNormalizedDiff[bestLag] < 0.3 else { return nil }

        let f0 = sampleRate / Double(bestLag)
        return f0
    }

    // MARK: - 周波数 → 日本式ボーカル音域表記

    /// 例: hiC（高いC）, mid2G#（ミドル2のG#）, lowG（低いG）
    private func frequencyToJapaneseVocalNotation(_ frequency: Double) -> String {
        let midiNote = 69.0 + 12.0 * log2(frequency / 440.0)
        let roundedMidi = Int(midiNote.rounded())
        let pitchClass = ((roundedMidi % 12) + 12) % 12
        let octave = roundedMidi / 12 - 1 // MIDI 60 = C4 (中央ド)
        let noteName = Self.noteNames[pitchClass]

        // 日本のボーカル音域表記の目安:
        // C4前後(ミドル) = mid, C5前後 = hi, C3前後 = low, さらに低い/高いは数字で段階表記
        switch octave {
        case ..<2: return "low2\(noteName)"
        case 2: return "low\(noteName)"
        case 3: return "mid1\(noteName)"
        case 4: return "mid2\(noteName)"
        case 5: return "hi\(noteName)"
        case 6: return "hihi\(noteName)"
        default: return "hihi2\(noteName)"
        }
    }
}
