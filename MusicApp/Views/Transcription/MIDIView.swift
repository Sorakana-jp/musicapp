import SwiftUI
import UIKit

/// Audio to MIDI（MuScriptor small、試作）
struct MIDIView: View {
    let source: AudioSource
    @EnvironmentObject private var model: AppModel

    @State private var task: Task<Void, Never>?
    @State private var done = 0
    @State private var total = 0
    @State private var tokens = 0
    @State private var startedAt: Date?
    @State private var elapsed: TimeInterval = 0
    @State private var notes: [TranscribedNote] = []
    @State private var midiURL: URL?

    private var isRunning: Bool { task != nil }

    var body: some View {
        Form {
            Section {
                if isRunning {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(total == 0 ? "モデルを読み込み中…" : "書き起こし中… \(done) / \(total) 区切り（\(tokens) トークン）").monospacedDigit()
                        ProgressView(value: Double(done), total: Double(max(total, 1)))
                        Text(timeText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Button("キャンセル", role: .destructive) { task?.cancel() }
                } else {
                    Button {
                        start()
                    } label: {
                        Label(midiURL == nil ? "MIDIに変換" : "もう一度変換", systemImage: "pianokeys")
                    }
                    .disabled(model.separation.phase.isRunning)
                }
            } footer: {
                Text("MuScriptor small（Kyutai / Mirelo、CC BY-NC 4.0）で曲全体を5秒ずつ書き起こします。処理はすべてiPhone内で行います")
            }

            if let midiURL, !isRunning {
                Section("結果") {
                    ForEach(summary, id: \.name) { row in
                        LabeledContent(row.name, value: "\(row.count)音")
                    }
                    Text(timeText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    ShareLink(item: midiURL) { Label("MIDIを共有・保存", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle("Audio to MIDI")
        .onDisappear { task?.cancel() }
    }

    private var summary: [(name: String, count: Int)] {
        Dictionary(grouping: notes) { MT3Token.name(program: $0.program) }
            .map { ($0.key, $0.value.count) }
            .sorted { $0.count > $1.count }
    }

    /// 経過時間・1区切りあたり・残りの見積もり
    private var timeText: String {
        var text = String(format: "経過 %.0f秒", elapsed)
        if done > 0 {
            let per = elapsed / Double(done)
            text += String(format: " ／ 1区切り %.1f秒", per)
            if isRunning && total > done { text += String(format: " ／ 残り約%.0f秒", per * Double(total - done)) }
        }
        return text
    }

    private func start() {
        let url = source.url, name = source.name
        done = 0
        total = 0
        tokens = 0
        elapsed = 0
        notes = []
        midiURL = nil
        let begin = Date()
        startedAt = begin
        task = Task {
            UIApplication.shared.isIdleTimerDisabled = true
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                task = nil
            }
            let bpm = await model.ensureAnalysis()?.bpm ?? 120
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try MIDITranscriber.transcribe(url: url) { d, t, k in
                        Task { @MainActor in
                            done = d
                            total = t
                            tokens = k
                            elapsed = Date().timeIntervalSince(begin)
                        }
                    }
                }.value
                elapsed = Date().timeIntervalSince(begin)
                let out = FileStore.exportURL(base: name, suffix: "midi", ext: "mid")
                try MIDIWriter.data(notes: result, bpm: bpm).write(to: out)
                notes = result
                midiURL = out
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { model.errorMessage = "MIDIへの変換に失敗しました: \(error.localizedDescription)" }
            }
        }
    }
}
