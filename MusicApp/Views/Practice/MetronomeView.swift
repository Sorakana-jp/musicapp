import SwiftUI

/// メトロノーム単独実行（デフォルト ON）
struct MetronomeView: View {
    let source: AudioSource
    @EnvironmentObject private var model: AppModel
    @StateObject private var player = PlayerEngine()

    var body: some View {
        Form {
            MetronomeSettingsSection(player: player)
        }
        .navigationTitle("メトロノーム")
        .safeAreaInset(edge: .bottom) { PlayerBar(player: player) }
        .task {
            do { try player.load(url: source.url) } catch { model.errorMessage = error.localizedDescription }
            player.metronomeOn = true
            if let analysis = await model.ensureAnalysis() {
                player.configureMetronome(bpm: analysis.bpm, baseOffset: analysis.beatOffset)
            }
        }
        .onDisappear { player.teardown() }
    }
}
