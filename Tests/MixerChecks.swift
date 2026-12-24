import Foundation

let legacy = #"{"volumes":[0.7,0.35],"muted":[],"soloed":[],"semitones":0}"#
var state = try JSONDecoder().decode(SavedMixerState.self, from: Data(legacy.utf8))
let unity = SavedMixerState.unityPosition
precondition(state.master == unity)
func levels(_ master: Float) -> [Float] {
    SavedMixerState.gains(volumes: state.volumes, master: master) { _ in true }
}
precondition(levels(unity) == [1, 0.25])
precondition(levels(0) == [0, 0])
precondition(levels(unity / 2) == [0.25, 0.0625])
precondition(levels(1)[0] > 2 && levels(1)[0] == 4 * levels(1)[1])
let solo = SavedMixerState.gains(volumes: state.volumes, master: 1) { $0 == 1 }
precondition(solo == [0, levels(1)[1]])
state.masterPosition = 0
let bytes = try JSONEncoder().encode(state)
let restored = try JSONDecoder().decode(SavedMixerState.self, from: bytes)
precondition(restored.master == 0 && restored.volumes == state.volumes)
precondition(!SavedMixerState(masterPosition: 0).isDefault)
print("Mixer checks passed")
