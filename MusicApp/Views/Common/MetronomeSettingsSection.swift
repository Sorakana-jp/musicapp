import SwiftUI

/// メトロノームの操作（再生バーのポップアップと、メトロノーム画面で共通）
struct MetronomeControls: View {
    @ObservedObject var player: PlayerEngine
    var compact = false
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 14) {
            Toggle(isOn: $player.metronomeOn) {
                Label("メトロノーム", systemImage: "metronome")
                    .font(compact ? .subheadline.weight(.semibold) : .headline)
            }

            Row(title: "BPM", compact: compact) {
                if model.isAnalyzing {
                    ProgressView().controlSize(.small)
                }
                BPMControl(title: "BPM", value: $player.metronome.bpm, compact: true)
            }

            // 倍・半テンポの検出ずれをワンタップで補正
            HStack(spacing: 6) {
                Button("½×") { player.metronome.bpm /= 2 }
                    .disabled(player.metronome.bpm / 2 < 30)
                Button("2×") { player.metronome.bpm *= 2 }
                    .disabled(player.metronome.bpm * 2 > 300)
                Spacer(minLength: 0)
                if let analysis = model.analysis {
                    Button {
                        player.metronome.bpm = analysis.bpm
                    } label: {
                        Label(analysis.bpmText, systemImage: "arrow.uturn.backward")
                            .lineLimit(1)
                    }
                    .disabled(player.metronome.bpm == analysis.bpm)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .font(.footnote)

            // 「ピーン」を何拍目に置くか
            Row(title: "アクセント", compact: compact) {
                // 戻す／進むで1拍ずつ移動（4の次は1、1の前は4）
                HStack(spacing: 6) {
                    Button { shiftAccent(-1) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("アクセントを1拍戻す")
                    Text("\(player.metronome.accentShift + 1)拍目")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 48)
                    Button { shiftAccent(1) } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel("アクセントを1拍進める")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                Image(systemName: "speaker.fill")
                Slider(value: $player.metronomeVolume, in: 0...1)
                Image(systemName: "speaker.wave.3.fill")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

extension MetronomeControls {
    fileprivate func shiftAccent(_ delta: Int) {
        let n = max(1, player.metronome.beatsPerBar)
        player.metronome.accentShift = ((player.metronome.accentShift + delta) % n + n) % n
    }
}

/// 左に見出し・右に操作
private struct Row<Content: View>: View {
    let title: String
    let compact: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(compact ? .footnote : .body)
                .foregroundStyle(compact ? .secondary : .primary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 4)
            content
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
            Text("曲の最初の音を1拍目にしてクリックを鳴らします。アクセント（高い音）が曲の1拍目とずれるときは、アクセントの位置を変えてください。再生バーのメトロノームボタンはタップでオン/オフ、長押しでこの設定を開きます")
        }
    }
}
