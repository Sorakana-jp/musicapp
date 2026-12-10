import SwiftUI

/// 全機能共通の再生プレイヤー
struct PlayerBar: View {
    @ObservedObject var player: PlayerEngine
    @State private var scrubTime: Double?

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
            HStack {
                Text(TimeFormat.string(scrubTime ?? player.currentTime))
                Spacer()
                Text(TimeFormat.string(player.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 28) {
                Button { player.seek(to: 0) } label: { Image(systemName: "backward.end.fill") }
                Button { player.skip(-5) } label: { Image(systemName: "gobackward.5") }
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 52))
                }
                Button { player.skip(5) } label: { Image(systemName: "goforward.5") }
                Button { player.metronomeOn.toggle() } label: {
                    Image(systemName: player.metronomeOn ? "metronome.fill" : "metronome")
                        .foregroundStyle(player.metronomeOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
                .accessibilityLabel(player.metronomeOn ? "メトロノームをオフ" : "メトロノームをオン")
            }
            .font(.title2)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .disabled(!player.isLoaded)
    }
}
