import SwiftUI

/// ボーカル音域推定（ボーカル分離は裏で実行し、画面には結果だけ出す）
struct VocalRangeView: View {
    let source: AudioSource
    @EnvironmentObject private var model: AppModel
    @ObservedObject var separation: SeparationController
    @StateObject private var player = PlayerEngine()

    @State private var shift = 0
    @State private var task: Task<Void, Never>?
    @State private var isAnalyzingRange = false

    private var result: VocalRangeResult? {
        guard let r = model.vocalRange, r.sourceID == source.id else { return nil }
        return r
    }
    private var isRunning: Bool { task != nil }

    var body: some View {
        Form {
            if let result, !isRunning {
                Section("キー変更") {
                    Stepper(value: $shift, in: -12...12) {
                        LabeledContent("移調", value: shift == 0 ? "原曲" : String(format: "%+d", shift))
                    }
                    if let analysis = model.analysis {
                        LabeledContent("再生キー", value: analysis.key.transposed(by: shift).displayName)
                    }
                    if shift != 0 { Button("原曲キーに戻す") { shift = 0 } }
                }
                rangeSection("地声", range: result.chest, icon: "person.wave.2")
                rangeSection("裏声", range: result.falsetto, icon: "wind")
                if let profile = result.profile {
                    VocalProfileSections(profile: profile, shift: shift) { player.seek(to: $0) }
                } else {
                    Section { Text("もう一度推定すると、メイン音域と高音の負担も表示されます。") }
                }
                infoSection(result)
            } else {
                runSection
            }
        }
        .navigationTitle("楽曲の音域")
        .safeAreaInset(edge: .bottom) {
            if result != nil && !isRunning { PlayerBar(player: player) }
        }
        .task {
            if result != nil { loadPlayer(source.url) }
        }
        .onChange(of: shift) { player.pitchSemitones = Float(shift) }
        .onDisappear {
            cancelAnalysis()
            player.teardown()
        }
    }

    // MARK: - 実行

    private var runSection: some View {
        Section {
            if isRunning {
                VStack(alignment: .leading, spacing: 8) {
                    Text(isAnalyzingRange ? "音域を解析中…" : (separation.phase.isRunning ? separation.phase.message.replacingOccurrences(of: "分離中", with: "ボーカル抽出中") : "準備中…"))
                    if !isAnalyzingRange, let fraction = separation.phase.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView()
                    }
                }
                Button("キャンセル", role: .destructive) {
                    cancelAnalysis()
                }
            } else {
                Button {
                    start()
                } label: {
                    Label("音域を推定", systemImage: "person.wave.2")
                }
                .disabled(separation.phase.isRunning)
                leadButton
            }
        } footer: {
            if separation.phase.isRunning && !isRunning {
                Text("別の分離を実行中です")
            } else {
                Text("ボーカルを分離してから、地声・裏声それぞれの最高音・最低音を推定します。処理はすべてiPhone内で行います")
            }
        }
    }

    @ViewBuilder private var leadButton: some View {
        if let lead = separation.cachedLead(for: source) {
            Button("分離済みのメインボーカルで推定") { start(lead: lead) }
                .disabled(separation.phase.isRunning)
        }
    }

    // MARK: - 結果

    private func rangeSection(_ title: String, range: NoteRange?, icon: String) -> some View {
        Section {
            if let range {
                NoteRow(label: "最高音", midi: range.highest + shift)
                NoteRow(label: "最低音", midi: range.lowest + shift)
            } else {
                Text("検出できませんでした").foregroundStyle(.secondary)
            }
        } header: {
            Label(title, systemImage: icon)
        }
    }

    private func infoSection(_ result: VocalRangeResult) -> some View {
        Section {
            if let analysis = model.analysis {
                LabeledContent("原曲キー", value: analysis.key.displayName)
                LabeledContent("BPM", value: analysis.bpmText)
            } else if model.isAnalyzing {
                HStack { ProgressView(); Text("キー・BPMを推定中…").padding(.leading, 8) }
            }
            LabeledContent("判定できなかった部分", value: String(format: "%.0f%%", result.unknownRatio * 100))
            LabeledContent("推定対象", value: result.profile?.leadOnly == true ? "メインボーカル" : "ボーカル全体")
            Button("ボーカル全体でもう一度推定する") { start() }
                .disabled(separation.phase.isRunning)
            leadButton
        } header: {
            Text("曲の情報")
        } footer: {
            Text("地声・裏声は倍音からの推定です。地声最低音には声種不明の低音も考慮します。ハモリを拾う場合は、ハモリ分離の実行後にメインボーカルで再推定できます。移調時も声の分類は原曲のままです。")
        }
    }

    // MARK: - Helpers

    private func cancelAnalysis() {
        task?.cancel()
        task = nil
        isAnalyzingRange = false
    }

    private func start(lead: URL? = nil) {
        guard task == nil else { return }
        player.pause()
        let source = self.source
        task = Task {
            defer {
                // キャンセル後に開始した別の推定の状態を消さない。
                if !Task.isCancelled {
                    task = nil
                    isAnalyzingRange = false
                }
            }
            async let keyBPM: AnalysisResult? = model.ensureAnalysis()
            do {
                let vocals: URL
                if let lead {
                    vocals = lead
                } else {
                    vocals = try await separation.vocals(for: source)
                }
                try Task.checkCancellation()
                isAnalyzingRange = true
                let id = source.id
                let result = try await Task.detached(priority: .userInitiated) {
                    try VocalRangeAnalyzer.analyze(vocals: vocals, sourceID: id, leadOnly: lead != nil)
                }.value
                try Task.checkCancellation()
                model.setVocalRange(result)
                loadPlayer(source.url)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { model.errorMessage = "音域の推定に失敗しました: \(error.localizedDescription)" }
            }
            _ = await keyBPM
        }
    }

    private func loadPlayer(_ url: URL) {
        do { try player.load(url: url, title: source.name) } catch { model.errorMessage = error.localizedDescription }
        player.pitchSemitones = Float(shift)
        if let analysis = model.analysis {
            player.configureMetronome(bpm: analysis.bpm, baseOffset: analysis.beatOffset)
        }
    }
}

private struct NoteRow: View {
    let label: String
    let midi: Int

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text(VocalNoteName.japanese(midi))
                    .font(.title3.weight(.bold).monospacedDigit())
                Text(VocalNoteName.scientific(midi))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}
