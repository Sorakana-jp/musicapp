import Foundation

extension VocalRangeAnalyzer {
    /// 声種判定と同じ窓・間隔で確認し、複数の窓で支持された倍音だけを除外する。
    static func isFourthHarmonic(_ run: [Int], frames: [Double?], audio: [Float], fft: FFTHelper) -> Bool {
        var power = [Float](repeating: 0, count: fft.size / 2)
        let binHz = SwiftF0.sampleRate / Double(fft.size)
        var windows = 0, matched = 0
        for index in stride(from: 0, to: run.count, by: 3) {
            let frame = run[index]
            guard let midi = frames[frame] else { continue }
            let start = frame * SwiftF0.hop + SwiftF0.hop / 2 - fft.size / 2
            guard start >= 0, start + fft.size <= audio.count else { continue }
            fft.power(audio, start: start, into: &power)
            let fundamental = 440 * pow(2, (midi - 69) / 12) / 4
            func peak(_ multiple: Int) -> Float {
                let center = fundamental * Double(multiple) / binHz
                // 約±2.5%の音程の揺れとFFTの周波数分解能を考慮する。
                let width = max(2, center * 0.025)
                let lo = max(1, Int(center - width))
                let hi = min(power.count - 1, Int(center + width))
                return lo <= hi ? power[lo...hi].max() ?? 0 : 0
            }
            windows += 1
            if HighNoteEvidence.fourthHarmonic(first: peak(1), third: peak(3), fourth: peak(4),
                                               fifth: peak(5), peak: power.max() ?? 0) {
                matched += 1
            }
        }
        return windows >= 2 && matched * 2 >= windows
    }
}
