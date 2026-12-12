import SwiftUI

enum BPMFormat {
    /// 推定値は小数を表示、変更後の値は整数で表示
    static func string(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}

/// −／＋ボタン + 値をタップして直接入力・ホイール選択（変更は整数）
struct BPMControl: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Int> = 30...300
    /// ポップアップ用（タイトルを出さず小さめ）
    var compact = false
    @State private var showInput = false

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            if !compact {
                Text(title)
                Spacer()
            }
            Button { step(-1) } label: { Image(systemName: "minus") }
                .buttonStyle(.bordered)
                .disabled(value <= Double(range.lowerBound))
            Button { showInput = true } label: {
                Text(BPMFormat.string(value))
                    .font((compact ? Font.body : .title3).monospacedDigit().weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: compact ? 56 : 64)
            }
            .buttonStyle(.bordered)
            .tint(.accentColor)
            Button { step(1) } label: { Image(systemName: "plus") }
                .buttonStyle(.bordered)
                .disabled(value >= Double(range.upperBound))
        }
        .sheet(isPresented: $showInput) {
            BPMInputSheet(title: title, value: $value, range: range)
                .presentationDetents([.medium])
        }
    }

    /// 小数の推定値からでも整数に揃える（123.4 → +で124、−で123）
    private func step(_ direction: Int) {
        let next = direction > 0 ? floor(value) + 1 : ceil(value) - 1
        value = Double(min(max(Int(next), range.lowerBound), range.upperBound))
    }
}

/// BPM 入力シートを他の画面から使うための入口
struct BPMInputSheetHost: View {
    @Binding var value: Double
    var body: some View {
        BPMInputSheet(title: "BPM", value: $value, range: 30...300)
            .presentationDetents([.medium])
    }
}

private struct BPMInputSheet: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Int>

    @Environment(\.dismiss) private var dismiss
    @State private var selection = 120
    @State private var text = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                TextField("BPM", text: $text)
                    .keyboardType(.numberPad)
                    .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
                    .onChange(of: text) { _, newValue in
                        let digits = String(newValue.filter(\.isNumber).prefix(3))
                        if digits != newValue { text = digits }
                        if let v = Int(digits), range.contains(v), v != selection { selection = v }
                    }
                Text("\(range.lowerBound)〜\(range.upperBound)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker(title, selection: $selection) {
                    ForEach(Array(range), id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.wheel)
                .onChange(of: selection) { _, v in
                    if Int(text) != v { text = String(v) }
                }
            }
            .padding(.horizontal)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("決定") {
                        if let v = Int(text), range.contains(v) {
                            value = Double(v)
                        } else {
                            value = Double(selection)
                        }
                        dismiss()
                    }
                }
            }
            .onAppear {
                selection = min(max(Int(value.rounded()), range.lowerBound), range.upperBound)
                text = String(selection)
            }
        }
    }
}
