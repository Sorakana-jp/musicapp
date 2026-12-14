import SwiftUI

/// 各タブのトップ：音源の読み込み + 機能選択
struct FeatureHomeView: View {
    let tab: AppTab
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section("音源") {
                    SourceCard()
                }
                Section("機能") {
                    ForEach(tab.features) { feature in
                        if feature.plannedMilestone == nil {
                            NavigationLink(value: feature) {
                                FeatureRow(feature: feature)
                            }
                            // メトロノームは音源がなくても使える（クリックだけ）
                            .disabled(model.source == nil && feature != .metronome)
                        } else {
                            FeatureRow(feature: feature)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle(tab.title)
            .navigationDestination(for: Feature.self) { feature in
                destination(for: feature)
            }
        }
    }

    @ViewBuilder
    private func destination(for feature: Feature) -> some View {
        if feature == .metronome {
            MetronomeView(source: model.source)
        } else if let source = model.source {
            switch feature {
            case .stems: SeparationView(source: source, mode: .stems, separation: model.separation)
            case .karaoke: SeparationView(source: source, mode: .karaoke, separation: model.separation)
            case .harmony: SeparationView(source: source, mode: .harmony, separation: model.separation)
            case .silenceCut: SilenceCutView(source: source)
            case .keyBPM: KeyBPMView(source: source)
            case .vocalRange: VocalRangeView(source: source, separation: model.separation)
            default: Text("準備中です")
            }
        } else {
            Text("先に音源を読み込んでください")
        }
    }
}

private struct FeatureRow: View {
    let feature: Feature

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: feature.icon)
                .font(.title3)
                .frame(width: 32)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title).font(.body.weight(.medium))
                Text(feature.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let milestone = feature.plannedMilestone {
                Text("準備中 \(milestone)")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }
        }
        .padding(.vertical, 4)
    }
}
