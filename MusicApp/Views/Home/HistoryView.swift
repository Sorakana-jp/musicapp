import SwiftUI

/// 履歴の一覧（タップで開く・左スワイプで削除）
struct HistoryView: View {
    @ObservedObject var history: HistoryStore
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if history.entries.isEmpty {
                        Text("まだ履歴はありません").foregroundStyle(.secondary)
                    }
                    ForEach(history.entries) { entry in
                        let isCurrent = entry.id == model.source?.id
                        Button {
                            model.openHistory(entry)
                            dismiss()
                        } label: {
                            HistoryRow(entry: entry, size: history.sizes[entry.id] ?? 0, isCurrent: isCurrent)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            // 開いている曲は使用中のため消さない
                            if !isCurrent {
                                Button(role: .destructive) {
                                    history.delete(entry.id)
                                } label: {
                                    Label("削除", systemImage: "trash")
                                }
                            }
                        }
                    }
                } footer: {
                    Text("使用量 \(Self.megabytes(history.totalBytes)) / \(Self.megabytes(HistoryStore.limitBytes))。上限を超えると、最後に使ったのが古い曲から自動で削除します")
                }
            }
            .navigationTitle("履歴")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }

    static func megabytes(_ bytes: Int64) -> String {
        String(format: "%.0fMB", Double(bytes) / 1_048_576)
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    let size: Int64
    let isCurrent: Bool

    /// 保存してある結果（機能のアイコンで表示）
    private var icons: [String] {
        var list: [String] = []
        if entry.modes["stems"] != nil { list.append(Feature.stems.icon) }
        if entry.modes["karaoke"] != nil { list.append(Feature.karaoke.icon) }
        if entry.modes["harmony"] != nil { list.append(Feature.harmony.icon) }
        if entry.silenceCut != nil { list.append(Feature.silenceCut.icon) }
        if entry.analysis != nil { list.append(Feature.keyBPM.icon) }
        if entry.vocalRange != nil { list.append(Feature.vocalRange.icon) }
        return list
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.name).font(.body.weight(.medium)).lineLimit(1)
                    if isCurrent {
                        Text("使用中")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                HStack(spacing: 8) {
                    Text(TimeFormat.string(entry.duration))
                    Text(entry.lastUsed, format: .dateTime.month().day().hour().minute())
                    if entry.source == nil { Text("保存中…") }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                if !icons.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(icons, id: \.self) { Image(systemName: $0) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Text(HistoryView.megabytes(size))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }
}
