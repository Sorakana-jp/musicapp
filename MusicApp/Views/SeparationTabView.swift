import SwiftUI

/// 分離タブ: 楽器分離(3.1) / 伴奏分離(3.2)
/// 処理内容をプルダウンで選択し、「実行」で処理する。
struct SeparationTabView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case instruments = "楽器分離（Vocal/Drums/Bass/Guitar/Piano/Other）"
        case accompaniment = "伴奏分離（Vocal/Instrumental）"
        var id: String { rawValue }
    }

    @EnvironmentObject var store: AppStore

    @State private var selectedMode: Mode = .instruments
    @State private var isProcessing = false
    @State private var progress: Double = 0
    @State private var result: SeparationResult?
    @State private var errorMessage: String?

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

                    Button {
                        Task { await runSeparation() }
                    } label: {
                        Label("実行", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isProcessing || store.currentSource == nil)

                    if isProcessing {
                        ProgressView(value: progress)
                        Text("処理中... \(Int(progress * 100))%")
                            .font(.caption)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }

                    if let result {
                        stemListView(result: result)
                        PlayerControlsView(engine: playbackEngine)
                    }
                }
                .padding()
            }
            .navigationTitle("分離")
        }
    }

    @ViewBuilder
    private func stemListView(result: SeparationResult) -> some View {
        let stems = result.mode == .instruments
            ? SeparationResult.Stem.instrumentStems
            : SeparationResult.Stem.accompanimentStems

        VStack(alignment: .leading, spacing: 4) {
            Text("パートごとの音量・ミュート")
                .font(.subheadline.bold())
            ForEach(stems) { stem in
                HStack {
                    Text(stem.rawValue)
                        .frame(width: 90, alignment: .leading)
                    Toggle("", isOn: Binding(
                        get: { !(playbackEngine.stemMuted[stem] ?? false) },
                        set: { playbackEngine.setMuted(!$0, for: stem) }
                    ))
                    .labelsHidden()
                    Slider(
                        value: Binding(
                            get: { Double(playbackEngine.stemVolumes[stem] ?? 1.0) },
                            set: { playbackEngine.setVolume(Float($0), for: stem) }
                        ),
                        in: 0...1
                    )
                }
            }
        }
    }

    private func runSeparation() async {
        guard let source = store.currentSource, let fileURL = source.normalizedFileURL else {
            errorMessage = "音源が読み込まれていません"
            return
        }

        isProcessing = true
        progress = 0
        errorMessage = nil

        do {
            let separationResult: SeparationResult
            switch selectedMode {
            case .instruments:
                separationResult = try await store.separationService.separateInstruments(
                    sourceId: source.id,
                    inputURL: fileURL
                ) { p in Task { @MainActor in progress = p } }
            case .accompaniment:
                separationResult = try await store.separationService.separateAccompaniment(
                    sourceId: source.id,
                    inputURL: fileURL
                ) { p in Task { @MainActor in progress = p } }
            }

            result = separationResult
            store.latestSeparationResult = separationResult
            try playbackEngine.loadStems(separationResult.stemFiles)
        } catch {
            errorMessage = error.localizedDescription
        }

        isProcessing = false
    }
}
