import SwiftUI

/// メトロノームの操作（再生バーのポップアップと、メトロノーム画面で共通）
struct MetronomeControls: View {
    @ObservedObject var player: PlayerEngine
    /// 曲なし（練習タブで音源を読み込んでいないとき）
    var free = false
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 22) {
            header
            bpmBlock
            Divider()
            accentBlock
            volumeBlock
        }
    }

    // MARK: - 見出し

    private var header: some View {
        HStack {
            Image(systemName: "metronome.fill")
                .foregroundStyle(.secondary)
            Text("メトロノーム")
                .font(.headline)
            Spacer()
            Toggle("メトロノーム", isOn: $player.metronomeOn)
                .labelsHidden()
        }
    }

    // MARK: - BPM

    private var bpmBlock: some View {
        VStack(spacing: 14) {
            HStack(spacing: 0) {
                RoundButton(systemName: "minus") { stepBPM(-1) }
                    .disabled(player.metronome.bpm <= 30)
                Spacer(minLength: 8)
                BPMValueButton(value: $player.metronome.bpm, isAnalyzing: !free && model.isAnalyzing)
                Spacer(minLength: 8)
                RoundButton(systemName: "plus") { stepBPM(1) }
                    .disabled(player.metronome.bpm >= 300)
            }

            if free {
                // 曲なし：まとめて上げ下げ
                HStack(spacing: 10) {
                    ForEach([-10, -5, 5, 10], id: \.self) { delta in
                        PillButton(title: delta > 0 ? "+\(delta)" : "\(delta)") { addBPM(delta) }
                            .disabled(delta < 0 ? player.metronome.bpm <= 30 : player.metronome.bpm >= 300)
                    }
                }
            } else {
            // 倍・半テンポの検出ずれ補正と推定値に戻す
            HStack(spacing: 10) {
                PillButton(title: "½×") { player.metronome.bpm /= 2 }
                    .disabled(player.metronome.bpm / 2 < 30)
                PillButton(title: "2×") { player.metronome.bpm *= 2 }
                    .disabled(player.metronome.bpm * 2 > 300)
                if let analysis = model.analysis {
                    PillButton(title: "推定 \(analysis.bpmText)", systemImage: "arrow.uturn.backward") {
                        player.metronome.bpm = analysis.bpm
                    }
                    .disabled(player.metronome.bpm == analysis.bpm)
                }
            }
            }
        }
    }

    // MARK: - アクセント

    private var accentBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("アクセント")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                RoundButton(systemName: "chevron.left", size: 36) { shiftAccent(-1) }
                    .accessibilityLabel("アクセントを1拍戻す")
                // 拍のドット（塗りつぶし＝アクセント）
                HStack(spacing: 10) {
                    ForEach(0..<player.metronome.beatsPerBar, id: \.self) { beat in
                        Circle()
                            .fill(beat == player.metronome.accentShift ? Color.primary : Color.secondary.opacity(0.25))
                            .frame(width: beat == player.metronome.accentShift ? 14 : 10,
                                   height: beat == player.metronome.accentShift ? 14 : 10)
                    }
                }
                .frame(maxWidth: .infinity)
                .animation(.snappy(duration: 0.2), value: player.metronome.accentShift)
                .accessibilityElement()
                .accessibilityLabel("アクセント \(player.metronome.accentShift + 1)拍目")
                RoundButton(systemName: "chevron.right", size: 36) { shiftAccent(1) }
                    .accessibilityLabel("アクセントを1拍進める")
            }

            // 拍の位置そのものが合わないとき：クリック全体を半拍ずらす（曲なしでは不要）
            if !free {
            HStack {
                Text("拍を半拍ずらす")
                    .font(.subheadline)
                Spacer()
                Toggle("拍を半拍ずらす", isOn: $player.metronome.halfBeatShift)
                    .labelsHidden()
            }
            .padding(.top, 4)
            }
        }
    }

    // MARK: - 音量

    private var volumeBlock: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            Slider(value: $player.metronomeVolume, in: 0...1)
                .tint(.primary)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    // MARK: - Helpers

    private func stepBPM(_ direction: Int) {
        let value = player.metronome.bpm
        let next = direction > 0 ? floor(value) + 1 : ceil(value) - 1
        player.metronome.bpm = min(max(next, 30), 300)
    }

    private func addBPM(_ delta: Int) {
        player.metronome.bpm = min(max((player.metronome.bpm + Double(delta)).rounded(), 30), 300)
    }

    private func shiftAccent(_ delta: Int) {
        let n = max(1, player.metronome.beatsPerBar)
        player.metronome.accentShift = ((player.metronome.accentShift + delta) % n + n) % n
    }
}

/// 大きな BPM 表示（タップで直接入力）
private struct BPMValueButton: View {
    @Binding var value: Double
    let isAnalyzing: Bool
    @State private var showInput = false

    var body: some View {
        Button { showInput = true } label: {
            VStack(spacing: 0) {
                if isAnalyzing {
                    ProgressView().frame(height: 40)
                } else {
                    Text(BPMFormat.string(value))
                        .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                Text("BPM")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 110)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("BPM \(BPMFormat.string(value))、タップで入力")
        .sheet(isPresented: $showInput) {
            BPMInputSheetHost(value: $value)
        }
    }
}

private struct RoundButton: View {
    let systemName: String
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.4, weight: .semibold))
                .frame(width: size, height: size)
                .background(Color(.tertiarySystemFill), in: Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }
}

private struct PillButton: View {
    let title: String
    var systemImage: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage).font(.caption.weight(.semibold)) }
                Text(title)
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }
}

/// メトロノーム画面用
struct MetronomeSettingsSection: View {
    @ObservedObject var player: PlayerEngine
    var free = false

    var body: some View {
        Section {
            MetronomeControls(player: player, free: free)
                .padding(.vertical, 10)
        } footer: {
            if free {
                Text("音源を読み込んでいないので、クリックだけを鳴らします。音源を読み込むと曲に合わせて鳴らせます")
            } else {
            Text("曲の最初の音を1拍目にしてクリックを鳴らします。アクセント（高い音）が曲の1拍目とずれるときはアクセントの位置を、クリック自体が曲の拍の裏で鳴るときは「拍を半拍ずらす」を使ってください。再生バーのメトロノームボタンはタップでオン/オフ、長押しでこの設定を開きます")
            }
        }
    }
}
