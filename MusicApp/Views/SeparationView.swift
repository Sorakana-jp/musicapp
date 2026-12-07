import SwiftUI

/// M2: 楽器分離(3.1) / 伴奏分離(3.2) 共通画面 (summary.md 4章)
/// ユーザーが処理内容(楽器分離 or 伴奏分離)を選択して実行する。
struct SeparationView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case instruments = "楽器分離"
        case accompaniment = "伴奏分離"
        var id: String { rawValue }
    }

    @State private var selectedMode: Mode = .instruments
    @State private var isProcessing = false
    @State private var progress: Double = 0
    @State private var result: SeparationResult?
    @State private var errorMessage: String?

    @StateObject private var playbackEngine = PlaybackEngine()
    private let separationService = SeparationService()

    /// 実際の運用では ImportView で読み込んだ AudioSource を受け取る想定。
    /// (タブ間のデータ共有は今後 @EnvironmentObject 等の共有ストアに置き換える)
    var inputSource: AudioSource?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Picker("処理内容", selection: $selectedMode) {
                    ForEach(Mode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                Button {
                    Task { await runSeparation() }
                } label: {
                    Label("分離を実行", systemImage: "play.fill")
                }
                .disabled(isProcessing || inputSource == nil)
                .buttonStyle(.borderedProminent)

                if inputSource == nil {
                    Text("「読み込み」タブで音源を読み込んでください")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if isProcessing {
                    ProgressView(value: progress)
                        .padding(.horizontal)
                    Text("処理中... \(Int(progress * 100))%")
                        .font(.caption)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .font(.footnote)
                        .padding(.horizontal)
                }

                if let result {
                    stemListView(result: result)
                    PlayerControlsView(engine: playbackEngine)
                }

                Spacer()
            }
            .navigationTitle("楽器分離・伴奏分離")
        }
    }

    @ViewBuilder
    private func stemListView(result: SeparationResult) -> some View {
        let stems = result.mode == .instruments
            ? SeparationResult.Stem.instrumentStems
            : SeparationResult.Stem.accompanimentStems

        List {
            ForEach(stems) { stem in
                HStack {
                    Text(stem.rawValue)
                    Spacer()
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
                    .frame(width: 100)
                }
            }
        }
        .frame(maxHeight: 300)
    }

    private func runSeparation() async {
        guard let source = inputSource, let fileURL = source.normalizedFileURL else {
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
                separationResult = try await separationService.separateInstruments(
                    sourceId: source.id,
                    inputURL: fileURL
                ) { p in Task { @MainActor in progress = p } }
            case .accompaniment:
                separationResult = try await separationService.separateAccompaniment(
                    sourceId: source.id,
                    inputURL: fileURL
                ) { p in Task { @MainActor in progress = p } }
            }

            result = separationResult
            try playbackEngine.loadStems(separationResult.stemFiles)
        } catch {
            errorMessage = error.localizedDescription
        }

        isProcessing = false
    }
}
