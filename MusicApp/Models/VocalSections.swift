import Foundation

extension VocalProfile {
    struct Passage: Identifiable {
        let start: Int
        let end: Int
        let profile: VocalProfile
        var id: Int { start }
    }

    /// 長い休符の間に孤立したごく短い検出は、独立したセクションとして表示しない。
    func visiblePassages() -> [Passage] {
        let all = passages()
        let substantial = all.filter { $0.end - $0.start >= 1000 }
        return substantial.isEmpty ? all : substantial
    }

    /// 声種・基準音・移調を変えても同じ範囲を比較できるよう、元の全歌唱区間で決める。
    func passages() -> [Passage] {
        guard !segments.isEmpty else { return [] }
        var cost = Array(repeating: Double.infinity, count: segments.count + 1)
        var previous = Array(repeating: 0, count: cost.count)
        cost[0] = 0

        // 音の分散と区間数の合計コストが最小になる分割を探す。単位は半音²・秒。
        // 4半音離れた同じ長さの2群が計20秒続くときの分散を分割の目安にする。
        let splitCost = 80.0
        let longRest = 4_500
        let maximumSpan = 42_000
        for end in 1...segments.count {
            let last = segments[end - 1].end
            var weight = 0.0, sum = 0.0, squares = 0.0
            for start in stride(from: end - 1, through: 0, by: -1) {
                let item = segments[start]
                let span = last - item.start
                if start < end - 1 && (span > maximumSpan || segments[start + 1].start - item.end >= longRest) {
                    break
                }
                let seconds = Double(item.length) / 1000
                let pitch = Double(item.note)
                weight += seconds
                sum += pitch * seconds
                squares += pitch * pitch * seconds
                let variation = max(0, squares - sum * sum / weight)
                let length = Double(span) / 1000
                // 12〜30秒を目安に、短すぎる分割を強めに抑え、休符の直後を優先する。
                let lengthCost = max(0, 12 - length) * 12 + max(0, length - 30) * 3
                let gap = start == 0 ? 0 : item.start - segments[start - 1].end
                let restBonus = min(2, Double(gap) / 1000) * 18
                let candidate = cost[start] + variation + splitCost + lengthCost - restBonus
                if candidate < cost[end] {
                    previous[end] = start
                    cost[end] = candidate
                }
            }
        }

        var result: [Passage] = []
        var end = segments.count
        while end > 0 {
            let start = previous[end]
            let offset = segments[start].start
            let stop = segments[end - 1].end
            let local = segments[start..<end].map {
                Segment(start: $0.start - offset, length: $0.length, note: $0.note, kind: $0.kind)
            }
            let part = VocalProfile(segments: local, duration: stop - offset, leadOnly: leadOnly)
            result.append(Passage(start: offset, end: stop, profile: part))
            end = start
        }
        return result.reversed()
    }
}
