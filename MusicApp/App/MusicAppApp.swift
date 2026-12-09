import SwiftUI
import AVFoundation

@main
struct MusicAppApp: App {
    @StateObject private var model = AppModel()

    init() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        FileStore.resetWorkingFiles()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
        }
    }
}
