import SwiftUI

/// 共通再生プレイヤーUI (summary.md 6章)
struct PlayerControlsView: View {
    @ObservedObject var engine: PlaybackEngine

    var body: some View {
        VStack(spacing: 12) {
            Slider(
                value: Binding(
                    get: { engine.currentTime },
                    set: { engine.seek(to: $0) }
                ),
                in: 0...max(engine.duration, 0.01)
            )

            HStack {
                Text(formatted(engine.currentTime))
                    .font(.caption.monospacedDigit())
                Spacer()
                Text(formatted(engine.duration))
                    .font(.caption.monospacedDigit())
            }

            HStack(spacing: 32) {
                Button {
                    engine.seekToStart()
                } label: {
                    Image(systemName: "backward.end.fill")
                }

                Button {
                    engine.seekBackward()
                } label: {
                    Image(systemName: "gobackward.5")
                }

                Button {
                    engine.isPlaying ? engine.pause() : engine.play()
                } label: {
                    Image(systemName: engine.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 44))
                }

                Button {
                    engine.seekForward()
                } label: {
                    Image(systemName: "goforward.5")
                }
            }
            .font(.title2)
        }
        .padding()
    }

    private func formatted(_ time: TimeInterval) -> String {
        guard time.isFinite, time >= 0 else { return "00:00" }
        let minutes = Int(time) / 60
        let seconds = Int(time) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
