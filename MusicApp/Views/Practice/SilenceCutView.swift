import SwiftUI

struct SilenceCutView: View {
    let source: AudioSource
    @EnvironmentObject private var model: AppModel
    @StateObject private var player = PlayerEngine()

    @State private var countBeats = 4
    @State private var bpm: Double = 120
    @State private var thresholdDB: Float = -50
    @State private var result: SilenceCutResult?
    @State private var isProcessing = false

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
            }
        }
        .navigationTitle("カウント挿入")
        .safeAreaInset(edge: .bottom) { PlayerBar(player: player) }
        .task {
            load(result?.url ?? source.url)
            if let analysis = await model.ensureAnalysis() {
                bpm = analysis.bpm
                player.configureMetronome(bpm: analysis.bpm, baseOffset: analysis.beatOffset)
            }
        }
        .onDisappear { player.teardown() }
    }

    private func load(_ url: URL) {
        do { try player.load(url: url) } catch { model.errorMessage = error.localizedDescription }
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
            result = output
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
