import Foundation

/// スペクトルフラックス + 自己相関による BPM・拍位置推定
enum TempoEstimator {
    static func estimate(_ samples: [Float], sampleRate: Double) -> (bpm: Double, offset: Double) {
        let size = 1024
        let hop = 128
        guard samples.count > size * 8 else { return (120, 0) }

        // 1. オンセット強度
        let fft = FFTHelper(size: size)
        let half = size / 2
        var power = [Float](repeating: 0, count: half)
        var previous = [Float](repeating: 0, count: half)
        var current = [Float](repeating: 0, count: half)
        var onset: [Float] = []
        onset.reserveCapacity(samples.count / hop)
        var start = 0
        while start + size <= samples.count {
            fft.power(samples, start: start, into: &power)
            var flux: Float = 0
            for k in 1..<half {
                current[k] = log1pf(100 * sqrtf(power[k]))
                let d = current[k] - previous[k]
                if d > 0 { flux += d }
            }
            onset.append(flux)
            swap(&previous, &current)
            start += hop
        }

        // 2. 局所平均を引いて正の部分だけ残す
        let fps = sampleRate / Double(hop)
        let radius = Int(fps * 0.25)
        var prefix = [Double](repeating: 0, count: onset.count + 1)
        for i in 0..<onset.count { prefix[i + 1] = prefix[i] + Double(onset[i]) }
        var envelope = [Float](repeating: 0, count: onset.count)
        for i in 0..<onset.count {
            let lo = max(0, i - radius), hi = min(onset.count, i + radius + 1)
            let mean = (prefix[hi] - prefix[lo]) / Double(hi - lo)
            envelope[i] = max(0, onset[i] - Float(mean))
        }

        // 3. 自己相関（60〜200 BPM、120 付近を優先して倍・半テンポ誤りを抑える）
        let minLag = max(2, Int(floor(fps * 60 / 200)))
        let maxLag = Int(ceil(fps * 60 / 60))
        guard envelope.count > maxLag * 2 else { return (120, 0) }
        var correlation = [Double](repeating: 0, count: maxLag + 2)
        envelope.withUnsafeBufferPointer { p in
            for lag in (minLag - 1)...(maxLag + 1) {
                var sum: Float = 0
                let m = envelope.count - lag
                for i in 0..<m { sum += p[i] * p[i + lag] }
                correlation[lag] = Double(sum) / Double(m)
            }
        }
        var bestLag = minLag
        var bestScore = -Double.infinity
        for lag in minLag...maxLag {
            let bpm = 60 * fps / Double(lag)
            let weight = exp(-0.5 * pow(log2(bpm / 120) / 0.9, 2))
            let score = correlation[lag] * weight
            if score > bestScore { bestScore = score; bestLag = lag }
        }
        let a = correlation[bestLag - 1], b = correlation[bestLag], c = correlation[bestLag + 1]
        let denominator = a - 2 * b + c
        let delta = denominator != 0 ? max(-0.5, min(0.5, 0.5 * (a - c) / denominator)) : 0
        let period = Double(bestLag) + delta
        let bpm = (60 * fps / period * 10).rounded() / 10

        // 4. 拍の位相
        var bestPhase = 0
        var bestPhaseScore: Float = -1
        for phase in 0..<Int(period) {
            var sum: Float = 0
            var t = Double(phase)
            while Int(t) < envelope.count {
                sum += envelope[Int(t)]
                t += period
            }
            if sum > bestPhaseScore { bestPhaseScore = sum; bestPhase = phase }
        }
        let beat = 60 / bpm
        var offset = (Double(bestPhase * hop) + Double(size) / 2) / sampleRate
        offset = offset.truncatingRemainder(dividingBy: beat)
        return (bpm, offset)
    }
}
