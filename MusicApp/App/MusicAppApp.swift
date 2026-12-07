import SwiftUI
import AVFoundation

@main
struct MusicAppApp: App {
    @StateObject private var store = AppStore()

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(store)
        }
    }
}

/// 分離・解析・再生の3タブ構成 (ユーザー指定の最新構成)
struct RootTabView: View {
    var body: some View {
        TabView {
            SeparationTabView()
                .tabItem { Label("分離", systemImage: "waveform.path") }

            AnalysisTabView()
                .tabItem { Label("解析", systemImage: "waveform.badge.magnifyingglass") }

            PlaybackTabView()
                .tabItem { Label("再生", systemImage: "play.circle") }
        }
    }
}
