// アプリと同じモジュールで単独実行。クリックは無音のまま、割り込み通知後の挙動を確認する。
import AVFoundation

@MainActor
enum PlaybackInterruptionChecks {
    static func run() throws {
        let player = PlayerEngine()
        defer {
            player.teardown()
            // 模擬イベントでは実際の iOS による無効化が起きない。
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        try player.loadFree()
        player.seek(to: 10)
        player.handleInterruption(.began)
        player.handleInterruption(.ended(shouldResume: true))
        precondition(!player.isPlaying && player.currentTime == 10)

        player.play()
        precondition(player.isPlaying)
        player.handleInterruption(.began)
        precondition(!player.isPlaying && player.currentTime >= 10)
        player.handleInterruption(.ended(shouldResume: false))
        player.handleInterruption(.ended(shouldResume: true))
        precondition(!player.isPlaying)

        player.play()
        player.handleInterruption(.began)
        player.pause()
        player.handleInterruption(.ended(shouldResume: true))
        precondition(!player.isPlaying)

        player.play()
        player.handleInterruption(.began)
        player.handleInterruption(.ended(shouldResume: true))
        precondition(player.isPlaying)
        player.handleInterruption(.began)
        player.teardown()
        player.handleInterruption(.ended(shouldResume: true))
        precondition(!player.isLoaded && !player.isPlaying)
    }
}
