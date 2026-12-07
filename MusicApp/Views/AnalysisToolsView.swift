import SwiftUI

/// M3: 3.3 キー・BPM / 3.4 メトロノーム / 3.5 無音カット・カウント の共通画面
/// 各機能は単独実行可能 (summary.md要件)。
struct AnalysisToolsView: View {
    @State private var analysisResult = AnalysisResult()
    @State private var metronomeSettings = MetronomeSettings()
    @State private var silenceSettings = SilenceCountSettings()
    @State private var isEstimating = false
    @State private var errorMessage: String?
    @State private var trimmedFileURL: URL?

    @StateObject private var playbackEngine = PlaybackEngine()

    private let keyBPMService = KeyBPMEstimationService()
    private let silenceTrimService = SilenceTrimService()

    /// ImportViewで読み込んだ音源（タブ間共有は今後共有ストアに置き換える）
    var inputSource: AudioSource?

    var body: some View {
        NavigationStack {
            Form {
                keyBPMSection
                metronomeSection
                silenceCountSection

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("解析ツール")
        }
    }

    // MARK: - 3.3 キー・BPM

    private var keyBPMSection: some View {
        Section("キー・BPM推定・変更") {
            Button {
                Task { await estimateKeyAndBPM() }
            } label: {
                Label("推定を実行", systemImage: "waveform")
            }
            .disabled(inputSource == nil || isEstimating)

            if isEstimating {
                ProgressView("推定中...")
            }

            if let key = analysisResult.estimatedKey {
                LabeledContent("推定キー", value: key)
            }
            if let bpm = analysisResult.estimatedBPM {
                LabeledContent("推定BPM", value: String(format: "%.1f", bpm))
            }

            Stepper(
                "キー変更: \(analysisResult.targetKeyShiftSemitones >= 0 ? "+" : "")\(analysisResult.targetKeyShiftSemitones)半音",
                value: $analysisResult.targetKeyShiftSemitones,
                in: -12...12
            )

            if let estimatedBPM = analysisResult.estimatedBPM {
                Stepper(
                    "BPM変更: \(String(format: "%.0f", analysisResult.targetBPM ?? estimatedBPM))",
                    value: Binding(
                        get: { analysisResult.targetBPM ?? estimatedBPM },
                        set: { analysisResult.targetBPM = $0 }
                    ),
                    in: 40...240,
                    step: 1
                )
            }
        }
    }

    // MARK: - 3.4 メトロノーム

    private var metronomeSection: some View {
        Section("メトロノーム") {
            Toggle("メトロノーム ON/OFF", isOn: $metronomeSettings.isEnabled)
            Toggle("BPM推定値と同期", isOn: $metronomeSettings.syncWithEstimatedBPM)

            if !metronomeSettings.syncWithEstimatedBPM {
                Stepper(
                    "BPM: \(String(format: "%.0f", metronomeSettings.bpm))",
                    value: $metronomeSettings.bpm,
                    in: 40...240,
                    step: 1
                )
            }

            Button {
                playbackEngine.metronome.updateSettings(metronomeSettings)
                if metronomeSettings.isEnabled {
                    playbackEngine.metronome.start(estimatedBPM: analysisResult.estimatedBPM)
                } else {
                    playbackEngine.metronome.stop()
                }
            } label: {
                Label("メトロノーム単独実行", systemImage: "metronome")
            }
        }
    }

    // MARK: - 3.5 無音カット・カウント

    private var silenceCountSection: some View {
        Section("無音カット・カウント") {
            Stepper("カウント拍数: \(silenceSettings.countBeats)拍", value: $silenceSettings.countBeats, in: 1...8)

            Button {
                Task { await trimSilenceAndInsertCount() }
            } label: {
                Label("無音カット・カウント挿入を実行", systemImage: "scissors")
            }
            .disabled(inputSource == nil)

            if trimmedFileURL != nil {
                Label("処理済みファイルを生成しました", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            }
        }
    }

    // MARK: - アクション

    private func estimateKeyAndBPM() async {
        guard let source = inputSource, let fileURL = source.normalizedFileURL else {
            errorMessage = "音源が読み込まれていません"
            return
        }
        isEstimating = true
        errorMessage = nil
        do {
            analysisResult = try await keyBPMService.estimate(audioFileURL: fileURL)
        } catch {
            errorMessage = error.localizedDescription
        }
        isEstimating = false
    }

    private func trimSilenceAndInsertCount() async {
        guard let source = inputSource, let fileURL = source.normalizedFileURL else {
            errorMessage = "音源が読み込まれていません"
            return
        }
        do {
            let bpm = analysisResult.estimatedBPM ?? metronomeSettings.bpm
            trimmedFileURL = try silenceTrimService.trimAndInsertCount(
                audioFileURL: fileURL,
                bpm: bpm,
                settings: silenceSettings
            )
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
