import SwiftUI

/// 解析タブ: キー・BPM推定(3.3) / ボーカル音域推定(3.6)
/// 処理内容をプルダウンで選択し、「実行」で処理する。
struct AnalysisTabView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case keyBPM = "キー・BPM推定"
        case vocalRange = "ボーカル音域推定"
        var id: String { rawValue }
    }

    @EnvironmentObject var store: AppStore

    @State private var selectedMode: Mode = .keyBPM
    @State private var isProcessing = false
    @State private var errorMessage: String?
    @State private var vocalRangeResult: VocalRangeEstimationService.Result?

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

                    Button {
                        Task { await runAnalysis() }
                    } label: {
                        Label("実行", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isProcessing || store.currentSource == nil)

                    if isProcessing {
                        ProgressView("解析中...")
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }

                    resultView
                }
                .padding()
            }
            .navigationTitle("解析")
        }
    }

    @ViewBuilder
    private var resultView: some View {
        switch selectedMode {
        case .keyBPM:
            VStack(alignment: .leading, spacing: 8) {
                if let key = store.analysisResult.estimatedKey {
                    LabeledContent("推定キー", value: key)
                }
                if let bpm = store.analysisResult.estimatedBPM {
                    LabeledContent("推定BPM", value: String(format: "%.1f", bpm))
                }

                Stepper(
                    "キー変更: \(store.analysisResult.targetKeyShiftSemitones >= 0 ? "+" : "")\(store.analysisResult.targetKeyShiftSemitones)半音",
                    value: $store.analysisResult.targetKeyShiftSemitones,
                    in: -12...12
                )

                if let estimatedBPM = store.analysisResult.estimatedBPM {
                    Stepper(
                        "BPM変更: \(String(format: "%.0f", store.analysisResult.targetBPM ?? estimatedBPM))",
                        value: Binding(
                            get: { store.analysisResult.targetBPM ?? estimatedBPM },
                            set: { store.analysisResult.targetBPM = $0 }
                        ),
                        in: 40...240,
                        step: 1
                    )
                }
            }
        case .vocalRange:
            if let result = vocalRangeResult {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("最高音", value: result.highestNote)
                    LabeledContent("最低音", value: result.lowestNote)
                }
            } else {
                Text("「実行」でボーカル音域を推定します（内部でDemucsによるボーカル分離を行います）")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func runAnalysis() async {
        guard let source = store.currentSource, let fileURL = source.normalizedFileURL else {
            errorMessage = "音源が読み込まれていません"
            return
        }

        isProcessing = true
        errorMessage = nil

        do {
            switch selectedMode {
            case .keyBPM:
                store.analysisResult = try await store.keyBPMService.estimate(audioFileURL: fileURL)

            case .vocalRange:
                // ボーカル音域推定は内部でボーカル分離(Demucs)を前提とする(summary.md 3.6処理手順)。
                // 既に分離済みのVocalステムがあれば再利用し、なければ先に分離する。
                let vocalURL: URL
                if let existingVocal = store.latestSeparationResult?.stemFiles[.vocal] {
                    vocalURL = existingVocal
                } else {
                    let separation = try await store.separationService.separateAccompaniment(
                        sourceId: source.id,
                        inputURL: fileURL
                    )
                    store.latestSeparationResult = separation
                    guard let vocal = separation.stemFiles[.vocal] else {
                        throw NSError(domain: "AnalysisTabView", code: 1, userInfo: [NSLocalizedDescriptionKey: "ボーカル分離結果の取得に失敗しました"])
                    }
                    vocalURL = vocal
                }
                vocalRangeResult = try await store.vocalRangeService.estimateRange(vocalFileURL: vocalURL)
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        isProcessing = false
    }
}
