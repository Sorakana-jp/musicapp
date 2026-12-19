import SwiftUI

/// キー・BPMの一時的な調整（移調・テンポ）。±0・等倍なら何もしない
/// bpm は「変更後の実際のBPM」を直接持つ（分析結果のBPMとの比から rate を求める）。
/// rate を直接の状態にすると、表示用に行き来する計算で端数が出て±ボタンの変化量がずれるため
struct KeyBPMAdjustment: Equatable {
    var semitones = 0
    /// nil は「変更していない」（分析結果のBPMをそのまま使う）
    var bpm: Double?

    var isActive: Bool { semitones != 0 || bpm != nil }

    /// PlayerEngine に渡す再生速度の倍率
    func rate(for analysis: AnalysisResult?) -> Float {
        guard let analysis, let bpm, analysis.bpm > 0 else { return 1 }
        return Float(bpm / analysis.bpm)
    }
}

/// 分離・ハモリ分離・伴奏分離・カウント挿入の各画面に置く、折りたたみ式のキー・BPM調整
/// （常に表示はせず、タップで開く。再生中の全パートに反映され、閉じたまま触らなければ何も変わらない）
struct KeyBPMAdjustSection: View {
    @Binding var adjustment: KeyBPMAdjustment
    let analysis: AnalysisResult?
    @State private var expanded = false

    var body: some View {
        Section {
            Button {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack {
                    Label("キー・BPMを調整", systemImage: "tuningfork")
                    Spacer()
                    if adjustment.isActive {
                        Text(summary).font(.caption).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
            }
            .buttonStyle(.plain)

            if expanded {
                Stepper(value: $adjustment.semitones, in: -12...12) {
                    LabeledContent("移調", value: adjustment.semitones == 0 ? "±0" : String(format: "%+d", adjustment.semitones))
                }
                if let analysis {
                    LabeledContent("変更後のキー", value: analysis.key.transposed(by: adjustment.semitones).displayName)
                    BPMControl(title: "BPM", value: bpmBinding(analysis), range: tempoRange(analysis))
                    LabeledContent("速度", value: String(format: "%.0f%%", Double(adjustment.rate(for: analysis)) * 100))
                }
                if adjustment.isActive {
                    Button("元に戻す", role: .destructive) { adjustment = KeyBPMAdjustment() }
                }
            }
        } footer: {
            if expanded {
                Text("再生中の音すべてに反映されます。書き出すミックスにも反映されます")
            }
        }
    }

    private var summary: String {
        var parts: [String] = []
        if adjustment.semitones != 0 { parts.append(String(format: "%+d", adjustment.semitones)) }
        if let bpm = adjustment.bpm { parts.append(String(format: "%.0f BPM", bpm)) }
        return parts.joined(separator: " / ")
    }

    private func bpmBinding(_ analysis: AnalysisResult) -> Binding<Double> {
        Binding(
            get: { adjustment.bpm ?? analysis.bpm },
            set: { adjustment.bpm = $0 == analysis.bpm ? nil : $0 }
        )
    }

    private func tempoRange(_ analysis: AnalysisResult) -> ClosedRange<Int> {
        let low = max(20, Int(ceil(analysis.bpm * 0.5)))
        let high = max(low + 1, Int(floor(analysis.bpm * 2)))
        return low...high
    }
}

extension PlayerEngine {
    /// キー・BPM調整を再生に反映する
    func apply(_ adjustment: KeyBPMAdjustment, analysis: AnalysisResult?) {
        pitchSemitones = Float(adjustment.semitones)
        rate = adjustment.rate(for: analysis)
    }
}
