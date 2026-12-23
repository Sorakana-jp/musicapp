import SwiftUI

struct SilenceCutView: View {
    let source: AudioSource
    @EnvironmentObject private var model: AppModel
    @StateObject private var player = PlayerEngine()

    @State private var countBeats = 4
    @State private var bpm: Double = 120
    @State private var thresholdDB: Float = -50
    /// 結果は曲ごとに履歴へ残すので、画面ではなく AppModel が持つ
    private var result: SilenceCutResult? { model.silenceCut }
    @State private var isProcessing = false
    @State private var adjustment = KeyBPMAdjustment()
    @State private var isExportingAdjusted = false
    @State private var adjustedURL: URL?

    var body: some View {
        Form {
            Section("設定") {
                Stepper("カウント: \(countBeats)拍", value: $countBeats, in: 1...8)
                if model.isAnalyzing {
                    HStack { ProgressView(); Text("BPMを推定中…").padding(.leading, 8) }
                } else {
                    BPMControl(title: "カウントのBPM", value: $bpm)
                    // メトロノームと同じく、倍・半テンポの検出ずれをワンタップで補正
                    HStack(spacing: 10) {
                        Button("½×") { bpm /= 2 }
                            .disabled(bpm / 2 < 30)
                        Button("2×") { bpm *= 2 }
                            .disabled(bpm * 2 > 300)
                        Spacer()
                        if let analysis = model.analysis {
                            Button {
                                bpm = analysis.bpm
                            } label: {
                                Label("推定 \(analysis.bpmText)", systemImage: "arrow.uturn.backward")
                                    .lineLimit(1)
                            }
                            .disabled(bpm == analysis.bpm)
                        }
                    }
                    .buttonStyle(.bordered)
                }
                Picker("無音の判定", selection: $thresholdDB) {
                    Text("厳しめ (-60dB)").tag(Float(-60))
                    Text("標準 (-50dB)").tag(Float(-50))
                    Text("ゆるめ (-40dB)").tag(Float(-40))
                }
            }
            Section {
                Button {
                    Task { await process() }
                } label: {
                    HStack {
                        Label("カウントを挿入", systemImage: "scissors")
                        Spacer()
                        if isProcessing { ProgressView() }
                    }
                }
                .disabled(isProcessing || model.isAnalyzing)
            }
            if let result {
                Section("結果") {
                    LabeledContent("カットした無音", value: String(format: "%.2f 秒", result.cutSeconds))
                    LabeledContent("挿入したカウント",
                                   value: String(format: "%d拍（%.2f 秒）", result.countBeats, result.countSeconds))
                    ShareLink(item: result.url) {
                        Label("WAVを共有・保存", systemImage: "square.and.arrow.up")
                    }
                }
                KeyBPMAdjustSection(adjustment: $adjustment, analysis: model.analysis)
                if adjustment.isActive {
                    Section {
                        Button {
                            Task { await exportAdjusted(result) }
                        } label: {
                            HStack {
                                Label("調整後をWAVで書き出す", systemImage: "waveform.badge.plus")
                                Spacer()
                                if isExportingAdjusted { ProgressView() }
                            }
                        }
                        .disabled(isExportingAdjusted)
                        if let adjustedURL {
                            ShareLink(item: adjustedURL) {
                                Label("共有・保存", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("カウント挿入")
        .safeAreaInset(edge: .bottom) {
            // カウントを挿入するまでは再生バーを出さない
            if result != nil { PlayerBar(player: player) }
        }
        .task {
            load(result?.url ?? source.url)
            if let analysis = await model.ensureAnalysis() {
                bpm = analysis.bpm
                player.configureMetronome(bpm: analysis.bpm, baseOffset: analysis.beatOffset)
                // 挿入済みの結果を開いたときは、カット・カウントの分だけ拍の位置をずらす
                if let result {
                    bpm = analysis.bpm
                    player.metronome.baseOffset = analysis.beatOffset - result.cutSeconds + result.countSeconds
                }
            }
        }
        .onDisappear { player.teardown() }
        .onChange(of: adjustment) { player.apply(adjustment, analysis: model.analysis); adjustedURL = nil }
    }

    private func load(_ url: URL) {
        do { try player.load(url: url, title: source.name) } catch { model.errorMessage = error.localizedDescription }
        player.apply(adjustment, analysis: model.analysis)
    }

    private func exportAdjusted(_ result: SilenceCutResult) async {
        isExportingAdjusted = true
        defer { isExportingAdjusted = false }
        let url = result.url, name = source.name
        let adj = adjustment
        let suffix = String(format: "count_key%+d_bpm%.0f", adj.semitones, adj.bpm ?? model.analysis?.bpm ?? 0)
        let output = FileStore.exportURL(base: name, suffix: suffix, ext: "wav")
        let rate = adj.rate(for: model.analysis)
        do {
            try await Task.detached(priority: .userInitiated) {
                try OfflineRenderer.render(source: url, semitones: Float(adj.semitones), rate: rate,
                                           clicks: nil, to: output)
            }.value
            adjustedURL = output
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    private func process() async {
        isProcessing = true
        defer { isProcessing = false }
        let url = source.url, name = source.name
        let threshold = thresholdDB, tempo = bpm, beats = countBeats
        do {
            let output = try await Task.detached(priority: .userInitiated) {
                try SilenceCutter.process(source: url, name: name, thresholdDB: threshold,
                                          bpm: tempo, countBeats: beats)
            }.value
            model.setSilenceCut(output)
            load(output.url)
            // カット・カウント挿入後の音源に合わせて拍の位置をずらす
            if let analysis = model.analysis {
                player.metronome.baseOffset = analysis.beatOffset - output.cutSeconds + output.countSeconds
            }
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}
