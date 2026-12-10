import SwiftUI

struct KeyBPMView: View {
    let source: AudioSource
    @EnvironmentObject private var model: AppModel
    @StateObject private var player = PlayerEngine()

    @State private var semitones = 0
    @State private var targetBPM: Double = 120
    @State private var exportURL: URL?
    @State private var isExporting = false

    var body: some View {
        Form {
            Section("推定結果") {
                if let analysis = model.analysis {
                    LabeledContent("キー", value: analysis.key.displayName)
                    LabeledContent("BPM", value: analysis.bpmText)
                } else if model.isAnalyzing {
                    HStack { ProgressView(); Text("解析中…").padding(.leading, 8) }
                } else {
                    Button("解析する") { Task { await analyze() } }
                }
            }

            if let analysis = model.analysis {
                Section("キー変更") {
                    Stepper(value: $semitones, in: -12...12) {
                        LabeledContent("移調", value: semitones == 0 ? "±0" : String(format: "%+d", semitones))
                    }
                    LabeledContent("変更後のキー", value: analysis.key.transposed(by: semitones).displayName)
                }
                Section("テンポ変更") {
                    BPMControl(title: "BPM", value: $targetBPM, range: tempoRange(analysis))
                    LabeledContent("速度", value: String(format: "%.0f%%", targetBPM / analysis.bpm * 100))
                }
                Section {
                    Button("元に戻す") {
                        semitones = 0
                        targetBPM = analysis.bpm
                    }
                    .disabled(semitones == 0 && targetBPM == analysis.bpm)
                }
                Section("書き出し") {
                    Button {
                        Task { await export(analysis: analysis) }
                    } label: {
                        HStack {
                            Label("変更後の音源をWAVで書き出す", systemImage: "waveform.badge.plus")
                            Spacer()
                            if isExporting { ProgressView() }
                        }
                    }
                    .disabled(isExporting)
                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("共有・保存", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                MetronomeSettingsSection(player: player)
            }
        }
        .navigationTitle("キー・BPM")
        .safeAreaInset(edge: .bottom) { PlayerBar(player: player) }
        .task {
            do { try player.load(url: source.url) } catch { model.errorMessage = error.localizedDescription }
            await analyze()
        }
        .onDisappear { player.teardown() }
        .onChange(of: semitones) { _, value in
            player.pitchSemitones = Float(value)
            exportURL = nil
        }
        .onChange(of: targetBPM) { _, value in
            if let analysis = model.analysis { player.rate = Float(value / analysis.bpm) }
            exportURL = nil
        }
    }

    private func analyze() async {
        if let analysis = await model.ensureAnalysis() {
            targetBPM = analysis.bpm
            player.rate = 1
            player.configureMetronome(bpm: analysis.bpm, baseOffset: analysis.beatOffset)
        }
    }

    /// テンポ変更の範囲（元の 0.5〜2 倍）
    private func tempoRange(_ analysis: AnalysisResult) -> ClosedRange<Int> {
        let low = max(20, Int(ceil(analysis.bpm * 0.5)))
        let high = max(low + 1, Int(floor(analysis.bpm * 2)))
        return low...high
    }

    private func export(analysis: AnalysisResult) async {
        isExporting = true
        defer { isExporting = false }
        let url = source.url
        let pitch = Float(semitones)
        let rate = Float(targetBPM / analysis.bpm)
        let suffix = String(format: "key%+d_bpm%.0f", semitones, targetBPM)
        let output = FileStore.exportURL(base: source.name, suffix: suffix, ext: "wav")
        do {
            try await Task.detached(priority: .userInitiated) {
                try OfflineRenderer.render(source: url, semitones: pitch, rate: rate, clicks: nil, to: output)
            }.value
            exportURL = output
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}
