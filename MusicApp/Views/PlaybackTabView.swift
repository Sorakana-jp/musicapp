import SwiftUI

/// 再生タブ: メトロノーム重ね(3.4) / 無音カット・カウント挿入(3.5) + 共通再生プレイヤー(6章)
/// 処理内容をプルダウンで選択し、「実行」で処理する。
struct PlaybackTabView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case metronome = "メトロノームを重ねる"
        case silenceCut = "無音カット・カウント挿入"
        var id: String { rawValue }
    }

    @EnvironmentObject var store: AppStore

    @State private var selectedMode: Mode = .metronome
    @State private var isProcessing = false
    @State private var errorMessage: String?

    @State private var metronomeSettings = MetronomeSettings()
    @State private var silenceSettings = SilenceCountSettings()
    @State private var trimmedFileURL: URL?

    @StateObject private var playbackEngine = PlaybackEngine()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    FileLoaderView()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("処理内容")
                            .font(.subheadline.bold())
                        Picker("処理内容", selection: $selectedMode) {
                            ForEach(Mode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    modeSettingsView

                    Button {
                        Task { await runAction() }
                    } label: {
                        Label("実行", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isProcessing || store.currentSource == nil)

                    if isProcessing {
                        ProgressView("処理中...")
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }

                    if trimmedFileURL != nil {
                        Label("処理済みファイルを生成しました", systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                    }

                    Divider()

                    Text("再生プレイヤー")
                        .font(.subheadline.bold())
                    PlayerControlsView(engine: playbackEngine)
                }
                .padding()
            }
            .navigationTitle("再生")
        }
    }

    @ViewBuilder
    private var modeSettingsView: some View {
        switch selectedMode {
        case .metronome:
            VStack(alignment: .leading, spacing: 8) {
                Toggle("BPM推定値と同期", isOn: $metronomeSettings.syncWithEstimatedBPM)
                if !metronomeSettings.syncWithEstimatedBPM {
                    Stepper(
                        "BPM: \(String(format: "%.0f", metronomeSettings.bpm))",
                        value: $metronomeSettings.bpm,
                        in: 40...240,
                        step: 1
                    )
                }
            }
        case .silenceCut:
            Stepper("カウント拍数: \(silenceSettings.countBeats)拍", value: $silenceSettings.countBeats, in: 1...8)
        }
    }

    private func runAction() async {
        guard let source = store.currentSource, let fileURL = source.normalizedFileURL else {
            errorMessage = "音源が読み込まれていません"
            return
        }

        isProcessing = true
        errorMessage = nil

        do {
            switch selectedMode {
            case .metronome:
                // 単独実行時はデフォルトON(summary.md 3.4要件)
                metronomeSettings.isEnabled = true
                try playbackEngine.load(fileURL: fileURL)
                playbackEngine.metronome.updateSettings(metronomeSettings)
                playbackEngine.play()

            case .silenceCut:
                let bpm = store.analysisResult.estimatedBPM ?? metronomeSettings.bpm
                trimmedFileURL = try store.silenceTrimService.trimAndInsertCount(
                    audioFileURL: fileURL,
                    bpm: bpm,
                    settings: silenceSettings
                )
                if let trimmed = trimmedFileURL {
                    try playbackEngine.load(fileURL: trimmed)
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        isProcessing = false
    }
}
