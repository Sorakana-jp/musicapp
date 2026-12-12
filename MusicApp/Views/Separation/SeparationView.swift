import SwiftUI

/// 楽器分離・伴奏分離（共通画面）
struct SeparationView: View {
    let source: AudioSource
    let mode: SeparationMode
    @EnvironmentObject private var model: AppModel
    @ObservedObject var separation: SeparationController
    @StateObject private var player = PlayerEngine()

    @State private var parts: Set<String> = Set(SeparationController.selectableParts)
    @State private var volumes: [Float] = []
    @State private var muted: Set<Int> = []
    @State private var soloed: Set<Int> = []
    @State private var mixFormat: MixFormat = .wav
    @State private var mixURL: URL?
    @State private var isExporting = false

    private var output: SeparationOutput? { separation.output(for: mode, source: source) }

    var body: some View {
        Form {
            if let output, !separation.isRunning(mode) {
                mixerSection(output)
                exportSection(output)
            } else {
                // パート選択は分離前だけ表示し、実行したら隠す
                if mode == .stems && !separation.isRunning(mode) { partsSection }
                runSection
            }
        }
        .navigationTitle(mode.title)
        .safeAreaInset(edge: .bottom) {
            // 分離が終わるまでは再生バーを隠す
            if output != nil && !separation.isRunning(mode) {
                PlayerBar(player: player)
            }
        }
        .task {
            if let output { parts = output.parts }
            loadPlayer()
            if let analysis = await model.ensureAnalysis() {
                player.configureMetronome(bpm: analysis.bpm, baseOffset: analysis.beatOffset)
            }
        }
        .onDisappear { player.teardown() }
        .onChange(of: output?.tracks) { loadPlayer() }
        .onChange(of: volumes) { applyGains() }
        .onChange(of: muted) { applyGains() }
        .onChange(of: soloed) { applyGains() }
    }

    // MARK: - パート選択

    private var partsSection: some View {
        Section {
            ForEach(SeparationController.selectableParts, id: \.self) { key in
                let info = StemIO.info(for: key)
                Toggle(isOn: Binding(
                    get: { parts.contains(key) },
                    set: { if $0 { parts.insert(key) } else { parts.remove(key) } }
                )) {
                    Label(info.name, systemImage: info.icon)
                }
            }
        } header: {
            Text("分離するパート")
        } footer: {
            Text("選ばなかったパートはOtherにまとめます")
        }
    }

    // MARK: - 実行

    private var runSection: some View {
        Section {
            if separation.isRunning(mode) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(separation.phase.message)
                    if let fraction = separation.phase.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView()
                    }
                }
                Button("キャンセル", role: .destructive) { separation.cancel() }
            } else {
                Button {
                    start()
                } label: {
                    Label("\(mode.title)を実行", systemImage: mode == .stems ? "square.stack.3d.up" : "music.mic")
                }
                .disabled(separation.phase.isRunning || (mode == .stems && parts.isEmpty))
            }
        } header: {
            Text(mode == .stems ? "実行" : "Vocal / Instrumental")
        } footer: {
            if separation.phase.isRunning && !separation.isRunning(mode) {
                Text("別の分離を実行中です")
            } else if !separation.isModelLoaded {
                Text("処理はすべてiPhone内で行います。初回は分離モデルのダウンロードがあります")
            } else {
                Text("処理はすべてiPhone内で行います")
            }
        }
    }

    // MARK: - ミキサー

    private func mixerSection(_ output: SeparationOutput) -> some View {
        Section("ミキサー") {
            ForEach(Array(output.tracks.enumerated()), id: \.element.id) { index, track in
                // 1パート1行：アイコン（長押しで共有）／音量／S・M
                HStack(spacing: 10) {
                    Image(systemName: track.icon)
                        .font(.body)
                        .frame(width: 30, height: 30)
                        .foregroundStyle(isAudible(index) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .contentShape(Rectangle())
                        .contextMenu {
                            Text(track.name)
                            ShareLink(item: track.url) {
                                Label("\(track.name)を共有・保存", systemImage: "square.and.arrow.up")
                            }
                        }
                        .accessibilityLabel(track.name)
                        .accessibilityHint("長押しで共有")
                    Slider(value: volumeBinding(index), in: 0...1)
                    ChipButton(title: "S", isOn: soloed.contains(index), color: .yellow) {
                        toggle(&soloed, index)
                        if soloed.contains(index) { muted.remove(index) }
                    }
                    ChipButton(title: "M", isOn: muted.contains(index), color: .red) {
                        toggle(&muted, index)
                        if muted.contains(index) { soloed.remove(index) }
                    }
                }
                .buttonStyle(.borderless)
                .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
            }
            Button("ミキサーをリセット", role: .destructive) {
                volumes = Array(repeating: 1, count: output.tracks.count)
                muted = []
                soloed = []
            }
            .foregroundStyle(.red)
        }
    }

    private func exportSection(_ output: SeparationOutput) -> some View {
        Section {
            Picker("形式", selection: $mixFormat) {
                ForEach(MixFormat.allCases) { Text($0.title).tag($0) }
            }
            Button {
                Task { await exportMix(output) }
            } label: {
                HStack {
                    Label("今のミックスを書き出す", systemImage: "waveform.badge.plus")
                    Spacer()
                    if isExporting { ProgressView() }
                }
            }
            .disabled(isExporting)
            if let mixURL {
                ShareLink(item: mixURL) { Label("共有・保存", systemImage: "square.and.arrow.up") }
            }
        } header: {
            Text("書き出し")
        } footer: {
            Text("各パートはアイコンを長押しするとWAVで保存・共有できます。ミックスは音量・S（ソロ）・M（ミュート）を反映します")
        }
    }

    // MARK: - Helpers

    private func start() {
        separation.run(mode: mode, parts: parts, source: source) { model.errorMessage = $0 }
    }

    private func toggle(_ set: inout Set<Int>, _ index: Int) {
        if set.contains(index) { set.remove(index) } else { set.insert(index) }
    }

    private func volumeBinding(_ index: Int) -> Binding<Float> {
        Binding(
            get: { volumes.indices.contains(index) ? volumes[index] : 1 },
            set: { if volumes.indices.contains(index) { volumes[index] = $0 } }
        )
    }

    /// S が1つでもあれば S のパートだけ鳴らす。M は常に優先
    private func isAudible(_ index: Int) -> Bool {
        if muted.contains(index) { return false }
        return soloed.isEmpty || soloed.contains(index)
    }

    private func gains() -> [Float] {
        volumes.indices.map { isAudible($0) ? volumes[$0] : 0 }
    }

    private func applyGains() {
        for (index, gain) in gains().enumerated() { player.setTrackVolume(index, gain) }
        mixURL = nil
    }

    private func loadPlayer() {
        let urls = output?.tracks.map(\.url) ?? [source.url]
        do {
            try player.load(urls: urls)
        } catch {
            model.errorMessage = error.localizedDescription
        }
        if let output {
            if volumes.count != output.tracks.count || output.parts != parts {
                volumes = Array(repeating: 1, count: output.tracks.count)
                muted = []
                soloed = []
            }
            applyGains()
        }
    }

    private func exportMix(_ output: SeparationOutput) async {
        isExporting = true
        defer { isExporting = false }
        let urls = output.tracks.map(\.url)
        let g = gains()
        let format = mixFormat
        let url = FileStore.exportURL(base: source.name, suffix: mode == .stems ? "mix" : "karaoke_mix",
                                      ext: format.rawValue)
        do {
            try await Task.detached(priority: .userInitiated) {
                try MixExporter.export(tracks: urls, gains: g, format: format, to: url)
            }.value
            mixURL = url
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

/// S / M ボタン
private struct ChipButton: View {
    let title: String
    let isOn: Bool
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.bold))
                .frame(width: 28, height: 28)
                .foregroundStyle(isOn ? Color.black : Color.secondary)
                .background(isOn ? color : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}
