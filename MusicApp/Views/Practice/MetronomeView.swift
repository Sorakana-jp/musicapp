import SwiftUI

/// メトロノーム単独実行（デフォルト ON）
/// 音源があれば曲に合わせて鳴らし、なければクリックだけを鳴らす（BPM 100 から）
struct MetronomeView: View {
    let source: AudioSource?
    @EnvironmentObject private var model: AppModel
    @StateObject private var player = PlayerEngine()

    private var free: Bool { source == nil }

    var body: some View {
        Form {
            MetronomeSettingsSection(player: player, free: free)
        }
        .navigationTitle("メトロノーム")
        .safeAreaInset(edge: .bottom) { PlayerBar(player: player, playOnly: free) }
        .task {
            player.metronomeOn = true
            guard let source else {
                do { try player.loadFree() } catch { model.errorMessage = error.localizedDescription }
                player.configureMetronome(bpm: 100, baseOffset: 0)
                return
            }
            do { try player.load(url: source.url, title: source.name) } catch { model.errorMessage = error.localizedDescription }
            if let analysis = await model.ensureAnalysis() {
                player.configureMetronome(bpm: analysis.bpm, baseOffset: analysis.beatOffset)
            }
        }
        .onDisappear { player.teardown() }
    }
}
