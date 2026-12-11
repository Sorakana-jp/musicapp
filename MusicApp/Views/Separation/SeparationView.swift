import SwiftUI

/// 楽器分離・伴奏分離（共通画面）
struct SeparationView: View {
    let source: AudioSource
    let mode: SeparationMode
    @EnvironmentObject private var model: AppModel
    @ObservedObject var separation: SeparationController
    @StateObject private var player = PlayerEngine()

    @State private var volumes: [Float] = []
    @State private var muted: Set<Int> = []
    @State private var solo: Int?
    @State private var mixFormat: MixFormat = .wav
    @State private var mixURL: URL?
    @State private var isExporting = false

    private var output: SeparationOutput? { separation.output(for: mode, source: source) }

    var body: some View {
        Form {
            if let output {
                mixerSection(output)
                exportSection(output)
            } else {
                runSection
            }
            MetronomeSettingsSection(player: player)
        }
        .navigationTitle(mode.title)
        .safeAreaInset(edge: .bottom) { PlayerBar(player: player) }
        .task {
            loadPlayer()
            if let analysis = await model.ensureAnalysis() {
                player.configureMetronome(bpm: analysis.bpm, baseOffset: analysis.beatOffset)
            }
        }
        .onDisappear { player.teardown() }
        .onChange(of: output?.tracks) { loadPlayer() }
        .onChange(of: volumes) { applyGains() }
        .onChange(of: muted) { applyGains() }
        .onChange(of: solo) { applyGains() }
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
                    separation.run(mode: mode, source: source) { model.errorMessage = $0 }
                } label: {
                    Label("\(mode.title)を実行", systemImage: mode == .stems ? "square.stack.3d.up" : "music.mic")
                }
                .disabled(separation.phase.isRunning)
            }
        } header: {
            Text(mode == .stems ? "Vocal / Drums / Bass / Guitar / Piano / Other" : "Vocal / Instrumental")
        } footer: {
            if !separation.isModelDownloaded {
                Text("初回のみ分離モデル（約160MB）をダウンロードします")
            } else if separation.phase.isRunning && !separation.isRunning(mode) {
                Text("別の分離を実行中です")
            } else {
                Text("処理はすべてiPhone内で行います。曲の長さによって数分かかります")
            }
        }
    }

    // MARK: - ミキサー

    private func mixerSection(_ output: SeparationOutput) -> some View {
        Section {
            ForEach(Array(output.tracks.enumerated()), id: \.element.id) { index, track in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(track.name, systemImage: track.icon)
                            .foregroundStyle(isAudible(index) ? .primary : .secondary)
                        Spacer()
                        Button(solo == index ? "ソロ中" : "ソロ") {
                            solo = solo == index ? nil : index
                        }
                        .tint(solo == index ? .orange : .accentColor)
                        Button {
                            if muted.contains(index) { muted.remove(index) } else { muted.insert(index) }
                        } label: {
                            Image(systemName: muted.contains(index) ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        }
                        .tint(muted.contains(index) ? .red : .accentColor)
                        ShareLink(item: track.url) { Image(systemName: "square.and.arrow.up") }
                    }
                    .buttonStyle(.bordered)
                    Slider(value: volumeBinding(index), in: 0...1)
                }
                .padding(.vertical, 2)
            }
            Button("ミキサーをリセット") {
                volumes = Array(repeating: 1, count: output.tracks.count)
                muted = []
                solo = nil
            }
        } header: {
            Text("パート")
        } footer: {
            if separation.loadedModelName == "htdemucs" {
                Text("動作確認のため4パートモデルで分離しています（Guitar・PianoはOtherに含まれます）")
            }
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
            Button("もう一度分離する") {
                separation.run(mode: mode, source: source) { model.errorMessage = $0 }
            }
            .disabled(separation.phase.isRunning)
        } header: {
            Text("書き出し")
        } footer: {
            Text("各パートは右の共有ボタンからWAVで保存できます。ミックスは音量・ミュート・ソロを反映します")
        }
    }

    // MARK: - Helpers

    private func volumeBinding(_ index: Int) -> Binding<Float> {
        Binding(
            get: { volumes.indices.contains(index) ? volumes[index] : 1 },
            set: { if volumes.indices.contains(index) { volumes[index] = $0 } }
        )
    }

    private func isAudible(_ index: Int) -> Bool {
        if let solo { return solo == index }
        return !muted.contains(index)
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
            if volumes.count != output.tracks.count {
                volumes = Array(repeating: 1, count: output.tracks.count)
                muted = []
                solo = nil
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
