import SwiftUI

/// 各機能の設定画面に置くメトロノーム設定（オン/オフは再生バーのボタンと連動）
struct MetronomeSettingsSection: View {
    @ObservedObject var player: PlayerEngine
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section {
            Toggle(isOn: $player.metronomeOn) {
                Label("メトロノーム", systemImage: "metronome")
            }
            if model.isAnalyzing {
                HStack { ProgressView(); Text("BPMを推定中…").padding(.leading, 8) }
            }
            BPMControl(title: "BPM", value: $player.metronome.bpm)

            // 倍・半テンポの検出ずれをワンタップで補正
            HStack(spacing: 10) {
                Button("½倍") { player.metronome.bpm /= 2 }
                    .disabled(player.metronome.bpm / 2 < 30)
                Button("2倍") { player.metronome.bpm *= 2 }
                    .disabled(player.metronome.bpm * 2 > 300)
                Spacer()
                if let analysis = model.analysis {
                    Button("推定値 \(analysis.bpmText)") { player.metronome.bpm = analysis.bpm }
                        .disabled(player.metronome.bpm == analysis.bpm)
                }
            }
            .buttonStyle(.bordered)

            Picker("拍子", selection: $player.metronome.beatsPerBar) {
                ForEach([2, 3, 4, 6], id: \.self) { Text("\($0)拍子").tag($0) }
            }
            Stepper(value: $player.metronome.nudgeMs, in: -500...500, step: 10) {
                LabeledContent("拍の位置", value: String(format: "%+.0f ms", player.metronome.nudgeMs))
            }
            HStack {
                Image(systemName: "speaker.fill")
                Slider(value: $player.metronomeVolume, in: 0...1)
                Image(systemName: "speaker.wave.3.fill")
            }
            .foregroundStyle(.secondary)
        } header: {
            Text("メトロノーム")
        } footer: {
            Text("再生バーのメトロノームボタンでもオン/オフできます")
        }
    }
}
