// アプリと同じモジュールで実行する。ディスク上の履歴には触れない。
import Foundation

enum MixerReturnChecks {
    static func run() {
        var song = HistoryEntry(id: UUID(), name: "A", duration: 60, lastUsed: Date())
        let other = HistoryEntry(id: UUID(), name: "B", duration: 60, lastUsed: Date())
        let mix = SavedMixerState(volumes: [0.2, 0.9], masterPosition: 0, muted: [1], soloed: [0],
                                  semitones: -2, bpm: 110)
        song.setParts(["vocals"], for: .stems)
        song.mixerStates[SeparationMode.stems.rawValue] = mix
        for _ in 0..<3 {
            precondition(song.mixerState(for: .stems, trackCount: 2) == mix)
            precondition(song.mixerState(for: .harmony, trackCount: 2) == nil)
            precondition(other.mixerState(for: .stems, trackCount: 2) == nil)
        }
        precondition(song.mixerState(for: .stems, trackCount: 3) == nil)
        song.setParts(["vocals"], for: .stems)
        precondition(song.mixerState(for: .stems, trackCount: 2) == mix)
        song.setParts(["drums"], for: .stems)
        precondition(song.mixerState(for: .stems, trackCount: 2) == nil)
    }
}
