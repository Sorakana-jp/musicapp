import SwiftUI

/// メトロノームの操作（再生バーのポップアップと、メトロノーム画面で共通）
struct MetronomeControls: View {
    @ObservedObject var player: PlayerEngine
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label("メトロノーム", systemImage: "metronome")
                    .font(.headline)
                Spacer()
                Toggle("メトロノーム", isOn: $player.metronomeOn)
                    .labelsHidden()
            }

            if model.isAnalyzing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("BPMを推定中…").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                }
            }
            BPMControl(title: "BPM", value: $player.metronome.bpm)

            // 倍・半テンポの検出ずれをワンタップで補正
            HStack(spacing: 8) {
                Button("½×") { player.metronome.bpm /= 2 }
                    .disabled(player.metronome.bpm / 2 < 30)
                Button("2×") { player.metronome.bpm *= 2 }
                    .disabled(player.metronome.bpm * 2 > 300)
                Spacer()
                if let analysis = model.analysis {
                    Button {
                        player.metronome.bpm = analysis.bpm
                    } label: {
                        Label(analysis.bpmText, systemImage: "arrow.uturn.backward")
                    }
                    .disabled(player.metronome.bpm == analysis.bpm)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                Slider(value: $player.metronomeVolume, in: 0...1)
                Image(systemName: "speaker.wave.3.fill")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// メトロノーム画面用
struct MetronomeSettingsSection: View {
    @ObservedObject var player: PlayerEngine

    var body: some View {
        Section {
            MetronomeControls(player: player)
                .padding(.vertical, 6)
        } footer: {
            Text("曲の最初の音を1拍目にしてクリックを鳴らします。再生バーのメトロノームボタンはタップでオン/オフ、長押しでこの設定を開きます")
        }
    }
}
