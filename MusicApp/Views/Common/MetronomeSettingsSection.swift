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
            BeatPositionControl(player: player)
            HStack {
                Image(systemName: "speaker.fill")
                Slider(value: $player.metronomeVolume, in: 0...1)
                Image(systemName: "speaker.wave.3.fill")
            }
            .foregroundStyle(.secondary)
        } header: {
            Text("メトロノーム")
        } footer: {
            Text("再生バーのメトロノームボタンはタップでオン/オフ、長押しでこの設定を開きます。拍がずれるときは、再生中に曲の拍に合わせて「タップで合わせる」を4回ほど押してください")
        }
    }
}

/// 拍の位置（クリックのタイミング）の調整
private struct BeatPositionControl: View {
    @ObservedObject var player: PlayerEngine

    private var quarterBeatMs: Double { player.metronome.beatInterval * 250 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("拍の位置")
                Spacer()
                Text(String(format: "%+.0f ms", player.metronome.nudgeMs))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("リセット") { player.metronome.nudgeMs = 0 }
                    .buttonStyle(.borderless)
                    .disabled(player.metronome.nudgeMs == 0)
            }
            HStack(spacing: 8) {
                Button("−¼拍") { player.shiftNudge(ms: -quarterBeatMs) }
                Button("−10ms") { player.shiftNudge(ms: -10) }
                Button("+10ms") { player.shiftNudge(ms: 10) }
                Button("+¼拍") { player.shiftNudge(ms: quarterBeatMs) }
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
            .frame(maxWidth: .infinity)

            Button {
                player.tapBeat()
            } label: {
                Label(player.isPlaying ? "タップで合わせる" : "再生するとタップで合わせられます",
                      systemImage: "hand.tap")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!player.isPlaying)
        }
        .padding(.vertical, 4)
    }
}
