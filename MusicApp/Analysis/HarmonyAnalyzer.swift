import Accelerate
import Foundation

struct HarmonyInterval: Hashable, Identifiable, Codable {
    let name: String        // 例：3度下、5度下、オクターブ下
    let percent: Int        // ハモリが鳴っている時間に対する割合
    var id: String { name }
}

struct HarmonyResult: Equatable, Codable {
    let intervals: [HarmonyInterval]
    /// 2声以上のハモリが同時に鳴っている割合
    let multiVoicePercent: Int
    /// メインが歌っている時間のうち、ハモリが鳴っている割合
    let presencePercent: Int
}

/// メインとハモリの音程関係（3度下・5度下など）を判定する
///
/// 1. メインの音高を SwiftF0 で求める（メインは1声なので正確に出る）
/// 2. ハモリのスペクトルの中で「メインから d 半音離れた高さの音（倍音込み）」がどれだけ鳴っているかを d ごとに測る
///    → 同時に鳴っている 2声・3声も見つけられる（上位2声まで）
/// 3. 半音の差を曲のキーに沿った度数（3度・5度…）に直して集計する
///    ユニゾン・2度はハモリ側に残ったメインの声と区別できないため除く
enum HarmonyAnalyzer {
    private static let sampleRate = 16_000.0
    private static let fftSize = 4096
    private static let major = [0, 2, 4, 5, 7, 9, 11]
    private static let minor = [0, 2, 3, 5, 7, 8, 10]

    static func analyze(lead: URL, backing: URL, key: MusicalKey) throws -> HarmonyResult? {
        let leadAudio = try PCMReader.mono(url: lead, sampleRate: sampleRate)
        let backAudio = try PCMReader.mono(url: backing, sampleRate: sampleRate)
        let f0 = try SwiftF0.detect(leadAudio)
        let hop = SwiftF0.hop
        let n = min(f0.pitchHz.count, backAudio.count / hop)
        guard n > 20 else { return nil }

        // ハモリの音量ゲート（大きい部分から -30dB）
        var rms = [Float](repeating: 0, count: n)
        backAudio.withUnsafeBufferPointer { p in
            for t in 0..<n { vDSP_rmsqv(p.baseAddress! + t * hop, 1, &rms[t], vDSP_Length(hop)) }
        }
        let sorted = rms.sorted()
        let gate = max(sorted[Int(Double(n - 1) * 0.9)] * powf(10, -30 / 20), 1e-4)

        let fft = FFTHelper(size: fftSize)
        var power = [Float](repeating: 0, count: fftSize / 2)
        var magnitude = power
        let binHz = sampleRate / Double(fftSize)

        func peak(_ hz: Double) -> Double {
            let bin = hz / binHz
            let lo = max(1, Int(bin * 0.985)), hi = min(magnitude.count - 1, Int(bin * 1.015) + 1)
            guard lo <= hi else { return 0 }
            return Double(magnitude[lo...hi].max() ?? 0)
        }
        func salience(_ hz: Double) -> Double {
            var s = 0.0
            for (k, weight) in [1.0, 0.8, 0.6, 0.45, 0.35].enumerated() {
                let f = hz * Double(k + 1)
                if f > 7000 { break }
                s += weight * peak(f)
            }
            // 1オクターブ下に強い音があるなら、この高さはその倍音の可能性が高い
            if hz / 2 > 60 && peak(hz / 2) > 0.5 * peak(hz) { s *= 0.5 }
            return s
        }

        var counts: [String: Int] = [:]
        var used = 0, multi = 0, leadVoiced = 0
        let candidates = (-14...14).filter { abs($0) >= 3 }

        for t in stride(from: 0, to: n, by: 2) {
            guard f0.confidence[t] >= 0.5, f0.pitchHz[t] > 60 else { continue }
            leadVoiced += 1
            guard rms[t] >= gate else { continue }
            let start = t * hop + hop / 2 - fftSize / 2
            guard start >= 0, start + fftSize <= backAudio.count else { continue }
            fft.power(backAudio, start: start, into: &power)
            for i in power.indices { magnitude[i] = sqrtf(power[i]) }

            let leadHz = Double(f0.pitchHz[t])
            var scores: [Int: Double] = [:]
            for d in candidates { scores[d] = salience(leadHz * pow(2, Double(d) / 12)) }
            guard let best = scores.values.max(), best > 0 else { continue }
            let peaks = candidates
                .filter { d in
                    let s = scores[d]!
                    return s >= 0.6 * best && s >= (scores[d - 1] ?? 0) && s >= (scores[d + 1] ?? 0)
                }
                .sorted { scores[$0]! > scores[$1]! }
                .prefix(2)

            let leadNote = Int((69 + 12 * log2(leadHz / 440)).rounded())
            let labels = Set(peaks.compactMap { label(lead: leadNote, harmony: leadNote + $0, key: key) })
            guard !labels.isEmpty else { continue }
            used += 1
            if labels.count >= 2 { multi += 1 }
            for l in labels { counts[l, default: 0] += 1 }
        }

        guard used >= 40 else { return nil }
        let intervals = counts
            .map { HarmonyInterval(name: $0.key, percent: Int((Double($0.value) / Double(used) * 100).rounded())) }
            .filter { $0.percent >= 15 }
            .sorted { $0.percent > $1.percent }
        return HarmonyResult(
            intervals: Array(intervals.prefix(4)),
            multiVoicePercent: Int((Double(multi) / Double(used) * 100).rounded()),
            presencePercent: leadVoiced > 0 ? Int((Double(used) / Double(leadVoiced) * 100).rounded()) : 0
        )
    }

    /// メインとハモリの音（MIDI）から「3度下」などの名前にする
    static func label(lead: Int, harmony: Int, key: MusicalKey) -> String? {
        let d = harmony - lead
        if abs(d) >= 11 && abs(d) <= 13 { return "オクターブ" + (d > 0 ? "上" : "下") }
        let steps = degree(harmony, key) - degree(lead, key)
        let names = [1: "2度", 2: "3度", 3: "4度", 4: "5度", 5: "6度", 6: "7度"]
        guard let name = names[abs(steps)] else { return nil }
        return name + (steps > 0 ? "上" : "下")
    }

    /// キーの音階上で何番目の音か（オクターブをまたいで通し番号）。音階外の音はいちばん近い音階の音に寄せる
    private static func degree(_ midi: Int, _ key: MusicalKey) -> Int {
        let scale = key.isMinor ? minor : major
        let relative = midi - key.tonic
        let pitchClass = ((relative % 12) + 12) % 12
        let octave = Int(floor(Double(relative) / 12))
        let index = scale.firstIndex(of: pitchClass)
            ?? scale.indices.min { abs(scale[$0] - pitchClass) < abs(scale[$1] - pitchClass) }!
        return octave * 7 + index
    }
}
