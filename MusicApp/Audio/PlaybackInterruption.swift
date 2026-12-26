import AVFoundation

/// 割り込み中はエンジンを再起動しない。復帰の可否は iOS からの通知で判断する。
enum PlaybackInterruption: Sendable {
    case began
    case ended(shouldResume: Bool)

    static func observe(_ receive: @escaping @MainActor @Sendable (Self) -> Void) -> [NSObjectProtocol] {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let inactive = center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                              object: session, queue: .main) { note in
                guard let context = note.userInfo?[AVAudioSession.deactivationContextKey]
                        as? AVAudioSession.DeactivationContext, context.source == .system else { return }
                Task { @MainActor in receive(.began) }
            }
            let recommendation = center.addObserver(forName: AVAudioSession.resumptionRecommendationNotification,
                                                    object: session, queue: .main) { note in
                let context = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
                let resume = context?.recommendation == .shouldResume
                Task { @MainActor in receive(.ended(shouldResume: resume)) }
            }
            return [inactive, recommendation]
        }
        #endif

        let token = center.addObserver(forName: AVAudioSession.interruptionNotification,
                                       object: session, queue: .main) { note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                Task { @MainActor in receive(.began) }
            case .ended:
                let flags = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let resume = AVAudioSession.InterruptionOptions(rawValue: flags).contains(.shouldResume)
                Task { @MainActor in receive(.ended(shouldResume: resume)) }
            @unknown default:
                break
            }
        }
        return [token]
    }
}
