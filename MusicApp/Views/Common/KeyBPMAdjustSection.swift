import SwiftUI

/// キー・BPMの一時的な調整（移調・テンポ）。±0・等倍なら何もしない
struct KeyBPMAdjustment: Equatable {
    var semitones = 0
    var rate: Float = 1

    var isActive: Bool { semitones != 0 || rate != 1 }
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
                    BPMControl(title: "BPM", value: rateBinding(analysis), range: tempoRange(analysis))
                    LabeledContent("速度", value: String(format: "%.0f%%", Double(adjustment.rate) * 100))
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
        if adjustment.rate != 1 { parts.append(String(format: "%.0f%%", Double(adjustment.rate) * 100)) }
        return parts.joined(separator: " / ")
    }

    private func rateBinding(_ analysis: AnalysisResult) -> Binding<Double> {
        Binding(
            get: { analysis.bpm * Double(adjustment.rate) },
            set: { adjustment.rate = Float($0 / analysis.bpm) }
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
    func apply(_ adjustment: KeyBPMAdjustment) {
        pitchSemitones = Float(adjustment.semitones)
        rate = adjustment.rate
    }
}
