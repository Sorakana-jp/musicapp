import SwiftUI

struct VocalProfileSections: View {
    let profile: VocalProfile
    let shift: Int
    let seek: (Double) -> Void
    @State private var kind: VocalProfile.Kind?
    @State private var passages: [VocalProfile.Passage] = []
    @State private var threshold = 65 // mid2F

    var body: some View {
        let summary = profile.summary(kind: kind, shift: shift, threshold: threshold)
        Section {
            Picker("集計対象", selection: $kind) {
                Text("全体").tag(nil as VocalProfile.Kind?)
                Text("地声").tag(Optional(VocalProfile.Kind.chest))
                Text("裏声").tag(Optional(VocalProfile.Kind.falsetto))
            }
            .pickerStyle(.segmented)
            if let summary {
                let band = summary.band
                let low = VocalNoteName.japanese(band.low)
                let high = VocalNoteName.japanese(band.high)
                LabeledContent("メイン音域", value: low == high ? low : "\(low) 〜 \(high)")
                    .font(.headline)
                LabeledContent("この範囲の割合", value: percent(band.length, summary.total))
                if let mode = summary.bins.max(by: { $0.length < $1.length }) {
                    LabeledContent("最も長く歌う音", value: VocalNoteName.japanese(mode.note))
                }
                LabeledContent("集計した歌唱時間", value: seconds(summary.total))
            } else {
                Text("この声の種類では安定した音を検出できませんでした。")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("よく使う音域")
        } footer: {
            Text("選択した歌唱時間の70%以上を含む最も狭い音域です。全体には声の種類が不明な区間も含みます。")
        }
        .task(id: profile) { passages = profile.visiblePassages() }
        if let summary {
            loadSection(summary)
            if !passages.isEmpty { passageSection }
            histogram(summary)
        }
    }

    private func loadSection(_ data: VocalProfile.Summary) -> some View {
        Section {
            Stepper(value: $threshold, in: 24...102) {
                LabeledContent("基準音", value: VocalNoteName.japanese(threshold))
            }
            LabeledContent("基準音以上", value: "\(percent(data.high, data.total)) ・ \(seconds(data.high))")
                .font(.headline)
            if data.high > 0 {
                let peak = data.timeline.max() ?? 1
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(data.timeline.indices, id: \.self) { index in
                        let amount = data.timeline[index]
                        RoundedRectangle(cornerRadius: 2)
                            .fill(amount == 0 ? Color.secondary.opacity(0.25) : Color.accentColor)
                            .frame(maxWidth: .infinity)
                            .frame(height: max(2, 44 * CGFloat(amount) / CGFloat(peak)))
                    }
                }
                .accessibilityHidden(true)
                HStack {
                    Text("0:00")
                    Spacer()
                    Text(TimeFormat.string(Double(profile.duration) / 1000))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                let start = Double(data.peakStart) / 1000
                let end = start + Double(data.window) / 1000
                Button { seek(start) } label: {
                    LabeledContent("最も集中する区間", value: "\(TimeFormat.string(start)) 〜 \(TimeFormat.string(end))")
                }
                LabeledContent("区間内の高音", value: seconds(data.peakLength))
            }
        } header: {
            Text("高音の負担")
        } footer: {
            Text("基準音は移調しても固定です。棒は曲の各区間で基準音以上を歌った時間です。休符を含む最大15秒間で最も集中する区間をタップすると、そこへ移動します。")
        }
    }

    private var passageSection: some View {
        Section {
            ForEach(passages) { passage in
                let start = Double(passage.start) / 1000
                let end = Double(passage.end) / 1000
                let data = passage.profile.summary(kind: kind, shift: shift, threshold: threshold)
                Button { seek(start) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Label("\(TimeFormat.string(start)) 〜 \(TimeFormat.string(end))",
                                  systemImage: "play.circle")
                            Spacer()
                            if let data {
                                Text(percent(data.high, data.total))
                                    .fontWeight(.semibold)
                            }
                        }
                        .monospacedDigit()
                        if let data {
                            let low = VocalNoteName.japanese(data.band.low)
                            let high = VocalNoteName.japanese(data.band.high)
                            ProgressView(value: Double(data.high), total: Double(data.total))
                                .tint(.orange)
                            HStack {
                                Text(low == high ? low : "\(low) 〜 \(high)")
                                Spacer()
                                Text("\(seconds(data.high)) / \(seconds(data.total))")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } else {
                            Text("選択した声種の検出なし").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("セクション別 ・ \(VocalNoteName.japanese(threshold))以上")
        } footer: {
            Text("歌声の切れ目と高さの変化から区間を推定し、孤立した1秒未満の区間は省きます。左下はメイン音域、右下は基準音以上の時間と歌唱時間です。タップで区間の先頭に移動します。")
        }
    }

    private func histogram(_ data: VocalProfile.Summary) -> some View {
        Section {
            ForEach(data.bins.reversed(), id: \.note) { bin in
                HStack {
                    Text(VocalNoteName.japanese(bin.note))
                        .frame(minWidth: 70, alignment: .leading)
                    ProgressView(value: Double(bin.length), total: Double(data.total))
                        .tint(bin.note >= threshold ? Color.orange : Color.accentColor)
                    Text(percent(bin.length, data.total))
                        .frame(minWidth: 54, alignment: .trailing)
                    Text("\(bin.count)区間")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 55, alignment: .trailing)
                }
                .font(.caption.monospacedDigit())
            }
        } header: {
            Text("音程別の使用率")
        } footer: {
            Text("オレンジは基準音以上。区間数は安定した音を検出した数で、歌詞の音節数や採譜上の回数とは異なります。音域の端から除外した短い候補も含みます。")
        }
    }

    private func percent(_ value: Int, _ total: Int) -> String {
        String(format: "%.1f%%", 100 * Double(value) / Double(total))
    }

    private func seconds(_ milliseconds: Int) -> String {
        String(format: "%.1f秒", Double(milliseconds) / 1000)
    }
}
