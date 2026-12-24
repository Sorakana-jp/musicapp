// Run with the Foundation-only models as described in README.md.
import Foundation

let song = VocalProfile(segments: [
    .init(start: 0, length: 7000, note: 64, kind: .chest),
    .init(start: 8000, length: 500, note: 69, kind: .falsetto),
    .init(start: 20000, length: 1000, note: 66, kind: .chest),
    .init(start: 25000, length: 1000, note: 66, kind: .chest),
    .init(start: 29900, length: 500, note: 69, kind: .unknown)
], duration: 30400, leadOnly: false)
let original = song.summary(kind: nil, shift: 0, threshold: 65)!
precondition(original.total == 10000 && original.high == 3000)
precondition(original.band.low == 64 && original.band.high == 64)
precondition(original.bins.last?.count == 2 && original.bins.last?.length == 1000)
precondition(original.peakLength == 2500 && original.peakStart == 15400)
precondition(original.timeline.reduce(0, +) == original.high)
let down = song.summary(kind: nil, shift: -2, threshold: 65)!
precondition(down.high == 1000 && down.band.low == 62)
precondition(song.summary(kind: .chest, shift: 0, threshold: 66)?.high == 2000)
precondition(song.summary(kind: .falsetto, shift: 0, threshold: 69)?.total == 500)
let short = VocalProfile(segments: [.init(start: 10, length: 900, note: 65, kind: .chest)],
                         duration: 950, leadOnly: true)
let shortResult = short.summary(kind: nil, shift: 0, threshold: 65)!
precondition(shortResult.window == 950 && shortResult.peakLength == 900)
precondition(short.summary(kind: .falsetto, shift: 0, threshold: 65) == nil)
precondition(short.summary(kind: nil, shift: 0, threshold: 66)?.peakLength == 0)
let sustained = VocalProfile(segments: [.init(start: 5000, length: 20000, note: 67, kind: .chest)],
                             duration: 30000, leadOnly: false)
precondition(sustained.summary(kind: nil, shift: 0, threshold: 65)?.peakLength == 15000)
let oldJSON = #"{"sourceID":"00000000-0000-0000-0000-000000000001","voicedSeconds":10,"unknownRatio":0}"#
var result = try JSONDecoder().decode(VocalRangeResult.self, from: Data(oldJSON.utf8))
precondition(result.profile == nil)
result.profile = song
let saved = try JSONEncoder().encode(result)
let restored = try JSONDecoder().decode(VocalRangeResult.self, from: saved)
precondition(restored == result)

func held(_ pitch: Double, _ count: Int) -> [Double?] {
    Array(repeating: pitch, count: count)
}

func splitNotes(_ values: [Double?], note: Int, tuning: Double = 0) -> [VocalProfile.Segment] {
    let original = VocalProfile.Segment(start: 320, length: values.count * 16, note: note, kind: .chest)
    let padded = held(0, 20) + values
    let result = original.subdivided(frames: padded[20...], tuning: tuning, frameMS: 16)
    precondition(result.first?.start == original.start && result.last?.end == original.end)
    precondition(result.allSatisfy { $0.kind == .chest && $0.length > 0 })
    for (left, right) in zip(result, result.dropFirst()) { precondition(left.end == right.start) }
    return result
}

let step = held(65.3, 9) + [65.8] + held(66.3, 12) + [65.8] + held(65.3, 8)
let split = splitNotes(step, note: 65, tuning: 0.3)
precondition(split.map(\.note) == [65, 66, 65])
precondition(split.map(\.length) == [144, 208, 144])
let descent = held(76, 8) + [75.4, 74.6] + held(74, 8)
precondition(splitNotes(descent, note: 75).map(\.note) == [76, 74])
precondition(splitNotes(descent, note: 72).map(\.note) == [72])
let brief = held(65, 9) + held(66, 7) + held(65, 9)
precondition(splitNotes(brief, note: 65).count == 1)
let edge = held(65, 10) + held(65.51, 12)
precondition(splitNotes(edge, note: 65).count == 1)
let load = VocalProfile(segments: split, duration: 1000, leadOnly: false)
let shifted = load.summary(kind: nil, shift: -1, threshold: 65)!
precondition(shifted.total == 496 && shifted.high == 208)

func checkedLow(_ values: [Double?], repeats: Int = 1, upper: Int = 2) -> Int {
    var evidence = LowNoteEvidence()
    evidence.observe(48, pitches: values[...], tuning: 0.2)
    evidence.observe(49, pitches: held(49.2, 10)[...], tuning: 0.2)
    return evidence.lowest(in: NoteRange(lowest: 48, highest: 68), runs: [48: repeats],
                           chestRuns: [49: upper], counts: [48: values.count])
}

let dip = held(48.2, 4) + held(49.2, 4)
precondition(checkedLow(dip) == 49)
precondition(checkedLow(dip, repeats: 2) == 48)
precondition(checkedLow(dip, upper: 1) == 48)
precondition(checkedLow(held(48.6, 6)) == 48)
precondition(checkedLow(dip + dip) == 48)
precondition(checkedLow(dip + held(48.2, 3)) == 49)
let changing = VocalProfile(segments: (0..<36).map { index in
    VocalProfile.Segment(start: 2000 + index * 1000, length: 1000,
                         note: index < 18 ? 58 : 67, kind: .chest)
}, duration: 40000, leadOnly: false)
let sections = changing.passages()
precondition(sections.map(\.start) == [2000, 20000])
precondition(sections.map(\.end) == [20000, 38000])
precondition(sections.allSatisfy { $0.profile.segments.first?.start == 0 })
precondition(sections[1].profile.summary(kind: nil, shift: 0, threshold: 65)?.high == 18000)
precondition(sections[1].profile.summary(kind: .chest, shift: -3, threshold: 65)?.high == 0)
precondition(sections[1].profile.summary(kind: .falsetto, shift: 0, threshold: 65) == nil)
let separated = song.passages()
precondition(separated.map(\.start) == [0, 20000])
let totals = separated.compactMap { $0.profile.summary(kind: nil, shift: 0, threshold: 65) }
precondition(totals.reduce(0) { $0 + $1.total } == original.total)
precondition(totals.reduce(0) { $0 + $1.high } == original.high)
precondition(short.passages().count == 1)
precondition(VocalProfile(segments: [], duration: 10, leadOnly: false).passages().isEmpty)
precondition(VocalNoteName.japanese(74) == "hiD" && VocalNoteName.japanese(86) == "hihiD")
let isolated = VocalProfile(segments: [
    .init(start: 0, length: 5000, note: 62, kind: .chest),
    .init(start: 12000, length: 120, note: 60, kind: .unknown)
], duration: 15000, leadOnly: false)
precondition(isolated.passages().count == 2 && isolated.visiblePassages().count == 1)
precondition(short.visiblePassages().count == 1)
precondition(HighNoteEvidence.checkFrom([69: 96, 86: 4]) == 76)
precondition(HighNoteEvidence.checkFrom([86: 100]) == 93)
precondition(HighNoteEvidence.fourthHarmonic(first: 0.01, third: 0.3, fourth: 1, fifth: 0.5, peak: 1))
precondition(!HighNoteEvidence.fourthHarmonic(first: 0, third: 0, fourth: 1, fifth: 0, peak: 1))
var evidence = HighNoteEvidence()
let highRange = NoteRange(lowest: 59, highest: 73)
let upperPart = VocalProfile.Segment(start: 0, length: 144, note: 74, kind: .falsetto)
evidence.observeFalsetto(note: 73, parts: [upperPart, upperPart])
precondition(evidence.refined(highRange) == highRange)
evidence.observeFalsetto(note: 73, parts: [upperPart])
precondition(evidence.refined(highRange) == NoteRange(lowest: 59, highest: 74))
precondition(evidence.refined(nil) == nil)
print("VocalProfile checks passed")
