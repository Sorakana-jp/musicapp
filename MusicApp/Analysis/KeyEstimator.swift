import Foundation

/// クロマ + Krumhansl-Kessler プロファイルによるキー推定
enum KeyEstimator {
    private static let major: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minor: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    static func estimate(_ samples: [Float], sampleRate: Double) -> (key: MusicalKey, confidence: Double) {
        let size = 8192
        let hop = 4096
        let half = size / 2
        guard samples.count > size else { return (MusicalKey(tonic: 0, isMinor: false), 0) }

        var pitchClass = [Int](repeating: -1, count: half)
        for k in 1..<half {
            let f = Double(k) * sampleRate / Double(size)
            guard f >= 55, f <= 2000 else { continue }
            let midi = 69 + 12 * log2(f / 440)
            pitchClass[k] = (Int(midi.rounded()) % 12 + 12) % 12
        }

        let fft = FFTHelper(size: size)
        var power = [Float](repeating: 0, count: half)
        var chroma = [Double](repeating: 0, count: 12)
        var start = 0
        while start + size <= samples.count {
            fft.power(samples, start: start, into: &power)
            var frame = [Double](repeating: 0, count: 12)
            var total = 0.0
            for k in 1..<half where pitchClass[k] >= 0 {
                let m = Double(sqrtf(power[k]))
                frame[pitchClass[k]] += m
                total += m
            }
            if total > 1e-6 {
                for i in 0..<12 { chroma[i] += frame[i] / total }
            }
            start += hop
        }

        var best = MusicalKey(tonic: 0, isMinor: false)
        var bestScore = -Double.infinity
        for tonic in 0..<12 {
            for isMinor in [false, true] {
                let profile = isMinor ? minor : major
                let rotated = (0..<12).map { profile[($0 - tonic + 12) % 12] }
                let score = pearson(chroma, rotated)
                if score > bestScore {
                    bestScore = score
                    best = MusicalKey(tonic: tonic, isMinor: isMinor)
                }
            }
        }
        return (best, max(0, bestScore))
    }

    private static func pearson(_ x: [Double], _ y: [Double]) -> Double {
        let mx = x.reduce(0, +) / Double(x.count)
        let my = y.reduce(0, +) / Double(y.count)
        var num = 0.0, dx = 0.0, dy = 0.0
        for i in 0..<x.count {
            num += (x[i] - mx) * (y[i] - my)
            dx += (x[i] - mx) * (x[i] - mx)
            dy += (y[i] - my) * (y[i] - my)
        }
        let den = sqrt(dx * dy)
        return den > 0 ? num / den : 0
    }
}
