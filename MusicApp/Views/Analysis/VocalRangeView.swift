import SwiftUI

/// ボーカル音域推定（ボーカル分離は裏で実行し、画面には結果だけ出す）
struct VocalRangeView: View {
    let source: AudioSource
    @EnvironmentObject private var model: AppModel
    @ObservedObject var separation: SeparationController
    @StateObject private var player = PlayerEngine()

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
                rangeSection("地声", range: result.chest, icon: "person.wave.2")
                rangeSection("裏声", range: result.falsetto, icon: "wind")
                infoSection(result)
            } else {
                runSection
            }
        }
        .navigationTitle("ボーカル音域")
        .safeAreaInset(edge: .bottom) {
            if result != nil && !isRunning { PlayerBar(player: player) }
        }
        .task {
            if result != nil { await loadVocals() }
        }
        .onDisappear {
            task?.cancel()
            player.teardown()
        }
    }

    // MARK: - 実行

    private var runSection: some View {
        Section {
            if isRunning {
                VStack(alignment: .leading, spacing: 8) {
                    Text(isAnalyzingRange ? "音域を解析中…" : (separation.phase.isRunning ? separation.phase.message : "準備中…"))
                    if !isAnalyzingRange, let fraction = separation.phase.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView()
                    }
                }
                Button("キャンセル", role: .destructive) {
                    task?.cancel()
                    task = nil
                    isAnalyzingRange = false
                }
            } else {
                Button {
                    start()
                } label: {
                    Label("音域を推定", systemImage: "person.wave.2")
                }
                .disabled(separation.phase.isRunning)
            }
        } footer: {
            if separation.phase.isRunning && !isRunning {
                Text("別の分離を実行中です")
            } else {
                Text("ボーカルを分離してから、地声・裏声それぞれの最高音・最低音を推定します。処理はすべてiPhone内で行います")
            }
        }
    }

    // MARK: - 結果

    private func rangeSection(_ title: String, range: NoteRange?, icon: String) -> some View {
        Section {
            if let range {
                NoteRow(label: "最高音", midi: range.highest)
                NoteRow(label: "最低音", midi: range.lowest)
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
                LabeledContent("キー", value: analysis.key.displayName)
                LabeledContent("BPM", value: analysis.bpmText)
            } else if model.isAnalyzing {
                HStack { ProgressView(); Text("キー・BPMを推定中…").padding(.leading, 8) }
            }
            LabeledContent("判定できなかった部分", value: String(format: "%.0f%%", result.unknownRatio * 100))
            Button("もう一度推定する") {
                model.setVocalRange(nil)
                start()
            }
            .disabled(separation.phase.isRunning)
        } header: {
            Text("曲の情報")
        } footer: {
            Text("地声・裏声は声の倍音の特徴から判定しています。どちらか判断できない部分や一瞬だけの音は除外しているため、実際の音域より狭く出ることがあります")
        }
    }

    // MARK: - Helpers

    private func start() {
        guard task == nil else { return }
        let source = self.source
        task = Task {
            defer {
                task = nil
                isAnalyzingRange = false
            }
            async let keyBPM: AnalysisResult? = model.ensureAnalysis()   // キー・BPM推定のみ（変更は不要）
            do {
                let vocals = try await separation.vocals(for: source)
                try Task.checkCancellation()
                isAnalyzingRange = true
                let id = source.id
                let result = try await Task.detached(priority: .userInitiated) {
                    try VocalRangeAnalyzer.analyze(vocals: vocals, sourceID: id)
                }.value
                try Task.checkCancellation()
                model.setVocalRange(result)
                loadPlayer(vocals)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { model.errorMessage = "音域の推定に失敗しました: \(error.localizedDescription)" }
            }
            _ = await keyBPM
        }
    }

    private func loadVocals() async {
        guard let url = try? await separation.vocals(for: source) else { return }
        loadPlayer(url)
    }

    private func loadPlayer(_ url: URL) {
        do { try player.load(url: url) } catch { model.errorMessage = error.localizedDescription }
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
