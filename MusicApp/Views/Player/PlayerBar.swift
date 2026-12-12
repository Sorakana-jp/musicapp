import SwiftUI

/// 全機能共通の再生プレイヤー
struct PlayerBar: View {
    @ObservedObject var player: PlayerEngine
    @EnvironmentObject private var model: AppModel
    @State private var scrubTime: Double?
    @State private var showMetronome = false

    var body: some View {
        VStack(spacing: 6) {
            Slider(
                value: Binding(get: { scrubTime ?? player.currentTime }, set: { scrubTime = $0 }),
                in: 0...max(player.duration, 0.01)
            ) { editing in
                if !editing, let time = scrubTime {
                    player.seek(to: time)
                    scrubTime = nil
                }
            }
            .tint(.white)
            HStack {
                Text(TimeFormat.string(scrubTime ?? player.currentTime))
                Spacer()
                Text(TimeFormat.string(player.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))

            HStack(spacing: 28) {
                Button { player.seek(to: 0) } label: { Image(systemName: "backward.end.fill") }
                Button { player.skip(-5) } label: { Image(systemName: "gobackward.5") }
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 52))
                }
                Button { player.skip(5) } label: { Image(systemName: "goforward.5") }
                // タップでオン/オフ、長押しで設定
                Image(systemName: player.metronomeOn ? "metronome.fill" : "metronome")
                    .foregroundStyle(player.metronomeOn ? Color.white : Color.white.opacity(0.4))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .onLongPressGesture(minimumDuration: 0.4) { showMetronome = true }
                    .onTapGesture { player.metronomeOn.toggle() }
                    .sensoryFeedback(.impact, trigger: showMetronome) { _, new in new }
                    .accessibilityLabel("メトロノーム")
                    .accessibilityHint("タップでオン/オフ、長押しで設定")
                    .accessibilityAddTraits(.isButton)
                    .popover(isPresented: $showMetronome) {
                        NavigationStack {
                            Form { MetronomeSettingsSection(player: player) }
                                .navigationTitle("メトロノーム")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement: .confirmationAction) {
                                        Button("閉じる") { showMetronome = false }
                                    }
                                }
                        }
                        .environmentObject(model)
                        .frame(minWidth: 320, idealWidth: 360, minHeight: 460, idealHeight: 560)
                        .presentationCompactAdaptation(.popover)
                    }
            }
            .font(.title2)
            .foregroundStyle(.white)
            .buttonStyle(.plain)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color.black.ignoresSafeArea(edges: .bottom))
        .environment(\.colorScheme, .dark)
        .opacity(player.isLoaded ? 1 : 0.5)
        .disabled(!player.isLoaded)
    }
}
