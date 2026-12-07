import SwiftUI

@main
struct MusicAppApp: App {
    var body: some Scene {
        WindowGroup {
            RootTabView()
        }
    }
}

/// M1〜M3のメイン画面をまとめるルートタブ
struct RootTabView: View {
    var body: some View {
        TabView {
            ImportView()
                .tabItem { Label("読み込み", systemImage: "square.and.arrow.down") }

            SeparationView()
                .tabItem { Label("分離", systemImage: "waveform.path") }

            AnalysisToolsView()
                .tabItem { Label("解析ツール", systemImage: "metronome") }
        }
    }
}
