import Foundation

/// 解析時の音高と時刻を保存し、移調時には再推論しない。
struct VocalProfile: Codable, Equatable {
    enum Kind: String, Codable, Hashable { case chest, falsetto, unknown }

    struct Segment: Codable, Equatable {
        let start: Int  // ミリ秒
        let length: Int
        let note: Int
        let kind: Kind
        var end: Int { start + length }
    }

    let segments: [Segment]  // 時刻順、重複なし
    let duration: Int
    let leadOnly: Bool

    struct Bin {
        let note: Int
        var length = 0
        var count = 0
    }

    struct Band {
        let low: Int
        let high: Int
        let length: Int
    }

    struct Summary {
        let bins: [Bin]
        let total: Int
        let band: Band
        let high: Int
        let peakStart: Int
        let window: Int
        let peakLength: Int
        let timeline: [Int]
    }

    func summary(kind: Kind?, shift: Int, threshold: Int) -> Summary? {
        var usage: [Int: Bin] = [:]
        var total = 0, high = 0
        var intervals: [Segment] = []
        for segment in segments where kind == nil || segment.kind == kind {
            let note = segment.note + shift
            var bin = usage[note] ?? Bin(note: note)
            bin.length += segment.length
            bin.count += 1
            usage[note] = bin
            total += segment.length
            if note >= threshold {
                high += segment.length
                intervals.append(segment)
            }
        }
        guard total > 0, duration > 0 else { return nil }
        let bins = usage.values.sorted { $0.note < $1.note }
        let window = min(15_000, duration)
        let peak = busiest(intervals, window: window)
        // 時系列は等間隔の最大40本。休符・間奏も時間に含める。
        let width = max(1_000, (duration + 39) / 40)
        var timeline = Array(repeating: 0, count: (duration + width - 1) / width)
        for segment in intervals {
            var time = segment.start
            while time < min(segment.end, duration) {
                let index = time / width
                let end = min(segment.end, (index + 1) * width, duration)
                timeline[index] += end - time
                time = end
            }
        }
        return Summary(bins: bins, total: total, band: mainBand(bins, total: total),
                       high: high, peakStart: peak.start, window: window,
                       peakLength: peak.length, timeline: timeline)
    }

    /// 70%以上を含む最狭帯。幅が同じなら歌唱時間が長い方を選ぶ。
    private func mainBand(_ bins: [Bin], total: Int) -> Band {
        var best = Band(low: bins[0].note, high: bins[bins.count - 1].note, length: total)
        var left = 0, length = 0
        for bin in bins {
            length += bin.length
            while length * 10 >= total * 7 {
                let low = bins[left].note
                let width = bin.note - low
                if width < best.high - best.low || (width == best.high - best.low && length > best.length) {
                    best = Band(low: low, high: bin.note, length: length)
                }
                length -= bins[left].length
                left += 1
            }
        }
        return best
    }

    /// 窓の左端が高音の開始点、または右端が終了点に重なる位置で最大になる。
    private func busiest(_ intervals: [Segment], window: Int) -> (start: Int, length: Int) {
        var best = (start: 0, length: 0)
        var left = 0, right = 0, sum = 0
        var starts = [0]
        for interval in intervals {
            starts.append(min(duration - window, interval.start))
            starts.append(max(0, interval.end - window))
        }
        for start in starts.sorted() {
            let end = start + window
            while right < intervals.count && intervals[right].start < end {
                sum += intervals[right].length
                right += 1
            }
            while left < right && intervals[left].end <= start {
                sum -= intervals[left].length
                left += 1
            }
            guard left < right else { continue }
            let length = sum - max(0, start - intervals[left].start) - max(0, intervals[right - 1].end - end)
            if length > best.length { best = (start, length) }
        }
        return best
    }
}

extension VocalProfile.Segment {
    /// 滑らかに音が移ると複数の音が1区間になる。使用率用に安定した部分の間だけを分ける。
    func subdivided(frames: ArraySlice<Double?>, tuning: Double, frameMS: Int) -> [Self] {
        // 16ms × 8。半音の境界から10セント以内にある揺れは持続時間に含めない。
        let minimumFrames = 8
        let tolerance = 0.4
        guard frames.count >= 2 * minimumFrames else { return [self] }

        var anchors: [(note: Int, first: Int, end: Int)] = []
        var current: Int?
        var first = 0
        for (index, value) in frames.enumerated() {
            guard let value else { return [self] }
            let pitch = value - tuning
            let candidate = Int(pitch.rounded())
            guard abs(pitch - Double(candidate)) <= tolerance else {
                current = nil
                continue
            }
            if current != candidate {
                current = candidate
                first = index
            }
            guard index - first + 1 >= minimumFrames else { continue }
            if anchors.last?.note == candidate {
                anchors[anchors.count - 1].end = index + 1
            } else {
                anchors.append((candidate, first, index + 1))
            }
        }

        // 元の代表音が安定音の範囲から外れるときは元の判定を優先する。
        guard anchors.count >= 2, anchors.contains(where: { $0.note <= note }),
              anchors.contains(where: { $0.note >= note }) else { return [self] }

        var result: [Self] = []
        var boundary = start
        for (index, anchor) in anchors.enumerated() {
            let next = index + 1
            let stop = next == anchors.count ? end : start + (anchor.end + anchors[next].first) / 2 * frameMS
            result.append(Self(start: boundary, length: stop - boundary, note: anchor.note, kind: kind))
            boundary = stop
        }
        return result
    }
}
