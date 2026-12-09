import SwiftUI

struct MetronomeView: View {
    let source: AudioSource
    @EnvironmentObject private var model: AppModel
    @StateObject private var player = PlayerEngine()

    @State private var bpm: Double = 120
    @State private var nudgeMs: Double = 0
    @State private var beatsPerBar = 4
    @State private var analyzed = false

    var body: some View {
        Form {
            Section("テンポ") {
                if !analyzed {
                    HStack { ProgressView(); Text("BPMを推定中…").padding(.leading, 8) }
                } else {
                    if let analysis = model.analysis {
                        LabeledContent("推定BPM", value: analysis.bpmText)
                    }
                    Stepper(value: $bpm, in: 30...300, step: 0.5) {
                        LabeledContent("メトロノームのBPM", value: String(format: "%.1f", bpm))
                    }
                    Picker("拍子", selection: $beatsPerBar) {
                        ForEach([2, 3, 4, 6], id: \.self) { Text("\($0)拍子").tag($0) }
                    }
                    Stepper(value: $nudgeMs, in: -500...500, step: 10) {
                        LabeledContent("拍の位置", value: String(format: "%+.0f ms", nudgeMs))
                    }
                }
            }
            Section("メトロノーム") {
                Toggle("メトロノームを鳴らす", isOn: $player.metronomeOn)
                HStack {
                    Image(systemName: "speaker.fill")
                    Slider(value: $player.metronomeVolume, in: 0...1)
                    Image(systemName: "speaker.wave.3.fill")
                }
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("メトロノーム")
        .safeAreaInset(edge: .bottom) { PlayerBar(player: player) }
        .task {
            load()
            player.metronomeOn = true   // 単独実行はデフォルト ON
            if let analysis = await model.ensureAnalysis() { bpm = analysis.bpm }
            analyzed = true
            applySchedule()
        }
        .onDisappear { player.teardown() }
        .onChange(of: bpm) { applySchedule() }
        .onChange(of: nudgeMs) { applySchedule() }
        .onChange(of: beatsPerBar) { applySchedule() }
    }

    private func load() {
        do { try player.load(url: source.url) } catch { model.errorMessage = error.localizedDescription }
    }

    private func applySchedule() {
        guard analyzed else { return }
        let base = model.analysis?.beatOffset ?? 0
        player.setClickSchedule(ClickSchedule(bpm: bpm, offset: base + nudgeMs / 1000, beatsPerBar: beatsPerBar))
    }
}
