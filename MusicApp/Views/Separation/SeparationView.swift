import SwiftUI

/// 楽器分離・伴奏分離（共通画面）
struct SeparationView: View {
    let source: AudioSource
    let mode: SeparationMode
    @EnvironmentObject private var model: AppModel
    @ObservedObject var separation: SeparationController
    @StateObject private var player = PlayerEngine()

    @State private var parts: Set<String> = []
    @AppStorage("harmonyQuality") private var harmonyQuality: HarmonyQuality = .fast
    @State private var masterPosition = SavedMixerState.unityPosition
    @State private var volumes: [Float] = []
    @State private var muted: Set<Int> = []
    @State private var soloed: Set<Int> = []
    @State private var mixFormat: MixFormat = .wav
    @State private var mixURL: URL?
    @State private var isExporting = false
    @State private var adjustment = KeyBPMAdjustment()

    private var output: SeparationOutput? { separation.output(for: mode, source: source) }

    var body: some View {
        Form {
            if let output, !separation.isRunning(mode) {
                if mode == .harmony { harmonySection(output.harmony) }
                mixerSection(output)
                KeyBPMAdjustSection(adjustment: $adjustment, analysis: model.analysis)
                exportSection(output)
            } else {
                // パート選択は分離前だけ表示し、実行したら隠す
                if mode.selectsParts && !separation.isRunning(mode) { partsSection }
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
            if let output { parts = output.parts } else if parts.isEmpty {
                parts = Set(SeparationController.selectable(for: mode))
            }
            loadPlayer()
            if let analysis = await model.ensureAnalysis() {
                player.configureMetronome(bpm: analysis.bpm, baseOffset: analysis.beatOffset)
            }
        }
        .onDisappear { player.teardown() }
        .onChange(of: output?.tracks) { loadPlayer() }
        .onChange(of: masterPosition) { applyGains() }
        .onChange(of: volumes) { applyGains() }
        .onChange(of: muted) { applyGains() }
        .onChange(of: soloed) { applyGains() }
        .onChange(of: adjustment) { player.apply(adjustment, analysis: model.analysis); mixURL = nil; saveMixerState() }
    }

    // MARK: - パート選択

    @ViewBuilder
    private var partsSection: some View {
        Section {
            ForEach(SeparationController.selectable(for: mode), id: \.self) { key in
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
        if mode == .harmony { qualitySection }
    }

    private var qualitySection: some View {
        Section {
            Picker("処理方法", selection: $harmonyQuality) {
                ForEach(HarmonyQuality.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("メインとハモリの分離")
        } footer: {
            Text(harmonyQuality.detail)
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
                    Label("\(mode.title)を実行", systemImage: icon)
                }
                .disabled(separation.phase.isRunning || (mode.selectsParts && parts.isEmpty))
            }
        } header: {
            Text(mode.selectsParts ? "実行" : "Vocal / Instrumental")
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

    private var icon: String {
        switch mode {
        case .stems: "square.stack.3d.up"
        case .karaoke: "music.mic"
        case .harmony: "person.2.wave.2"
        }
    }

    // MARK: - ハモリの種類

    private func harmonySection(_ result: HarmonyResult?) -> some View {
        Section {
            if let result, !result.intervals.isEmpty {
                ForEach(result.intervals) { interval in
                    HStack {
                        Text(interval.name).font(.body.weight(.semibold))
                        Spacer()
                        Text("\(interval.percent)%")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if result.multiVoicePercent >= 20 {
                    Label("2声以上のハモリが \(result.multiVoicePercent)% の部分で重なっています", systemImage: "person.3")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("ハモリの種類を判定できませんでした").foregroundStyle(.secondary)
            }
        } header: {
            Text("ハモリの種類")
        } footer: {
            Text("ハモリが鳴っている時間のうち、その音程で鳴っていた割合です。2声以上が重なると合計は100%を超えます。ユニゾン（同じ高さ）は判定しません")
        }
    }

    // MARK: - ミキサー

    private var masterRow: some View {
        let gain = SavedMixerState.gain(position: masterPosition)
        let level = gain == 0 ? "無音" : String(format: "%+.1f dB", 20 * log10(Double(gain)))
        return VStack(spacing: 4) {
            HStack {
                Label("マスター", systemImage: "speaker.wave.2.fill")
                Spacer()
                Text(level).monospacedDigit()
                Button("0 dB") { masterPosition = SavedMixerState.unityPosition }
                    .buttonStyle(.borderless)
                    .disabled(masterPosition == SavedMixerState.unityPosition)
                    .accessibilityLabel("マスターを原音量に戻す")
            }
            Slider(value: $masterPosition, in: 0...1)
                .accessibilityLabel("マスター音量")
                .accessibilityValue(Text(level))
        }
    }

    private func mixerSection(_ output: SeparationOutput) -> some View {
        Section("ミキサー") {
            masterRow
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
                masterPosition = SavedMixerState.unityPosition
                volumes = Array(repeating: SavedMixerState.unityPosition, count: output.tracks.count)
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
            Text("各パートはアイコンを長押しするとWAVで保存・共有できます。ミックスにはマスター音量・各パートの音量・ソロ・ミュートが反映されます。音量を上げすぎると音が割れることがあります。")
        }
    }

    // MARK: - Helpers

    private func start() {
        let mode = self.mode, parts = self.parts, source = self.source, harmonyQuality = self.harmonyQuality
        Task {
            // ハモリの種類はキーに沿って判定するので、先にキーを推定しておく
            let key = mode == .harmony ? await model.ensureAnalysis()?.key : nil
            separation.run(mode: mode, parts: parts, source: source, key: key,
                           quality: harmonyQuality) { model.errorMessage = $0 }
        }
    }

    private func toggle(_ set: inout Set<Int>, _ index: Int) {
        if set.contains(index) { set.remove(index) } else { set.insert(index) }
    }

    private func volumeBinding(_ index: Int) -> Binding<Float> {
        Binding(
            get: { volumes.indices.contains(index) ? volumes[index] : SavedMixerState.unityPosition },
            set: { if volumes.indices.contains(index) { volumes[index] = $0 } }
        )
    }

    /// S が1つでもあれば S のパートだけ鳴らす。M は常に優先
    private func isAudible(_ index: Int) -> Bool {
        if muted.contains(index) { return false }
        return soloed.isEmpty || soloed.contains(index)
    }

    private func gains() -> [Float] {
        SavedMixerState.gains(volumes: volumes, master: masterPosition, audible: isAudible)
    }

    private func applyGains() {
        for (index, gain) in gains().enumerated() { player.setTrackVolume(index, gain) }
        mixURL = nil
        saveMixerState()
    }

    private func loadPlayer() {
        let urls = output?.tracks.map(\.url) ?? [source.url]
        do {
            try player.load(urls: urls, title: "\(source.name)（\(mode.title)）")
        } catch {
            model.errorMessage = error.localizedDescription
        }
        if let output {
            if volumes.count != output.tracks.count || output.parts != parts {
                volumes = Array(repeating: SavedMixerState.unityPosition, count: output.tracks.count)
                muted = []
                soloed = []
            }
            // 履歴から復元したミキサー・キーBPM調整があれば読み込む（パート構成が同じときだけ）
            if let saved = model.takeRestoredMixerState(mode: mode), saved.volumes.count == output.tracks.count {
                masterPosition = saved.master
                volumes = saved.volumes
                muted = Set(saved.muted)
                soloed = Set(saved.soloed)
                adjustment = KeyBPMAdjustment(semitones: saved.semitones, bpm: saved.bpm)
            }
            applyGains()
        }
        player.apply(adjustment, analysis: model.analysis)
    }

    private func saveMixerState() {
        guard let output, volumes.count == output.tracks.count else { return }
        let state = SavedMixerState(volumes: volumes, masterPosition: masterPosition, muted: Array(muted), soloed: Array(soloed),
                                    semitones: adjustment.semitones, bpm: adjustment.bpm)
        model.history.saveMixerState(state, mode: mode, id: source.id)
    }

    private func exportMix(_ output: SeparationOutput) async {
        isExporting = true
        defer { isExporting = false }
        let urls = output.tracks.map(\.url)
        let g = gains()
        let format = mixFormat
        let adj = adjustment
        let url = FileStore.exportURL(base: source.name, suffix: mode == .karaoke ? "karaoke_mix" : "\(mode.rawValue)_mix",
                                      ext: adj.isActive ? "wav" : format.rawValue)
        let rate = adj.rate(for: model.analysis)
        do {
            try await Task.detached(priority: .userInitiated) {
                if adj.isActive {
                    try OfflineRenderer.render(tracks: urls, gains: g, semitones: Float(adj.semitones),
                                               rate: rate, clicks: nil, to: url)
                } else {
                    try MixExporter.export(tracks: urls, gains: g, format: format, to: url)
                }
            }.value
            guard g == gains(), adj == adjustment, format == mixFormat else { return }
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
