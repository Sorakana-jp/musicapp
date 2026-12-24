import Foundation

/// 1つの分離（モード）のミキサー・キーBPM調整の保存値
struct SavedMixerState: Codable, Equatable {
    /// パートの並び順ごとの音量（0〜1、スライダーの位置）
    var volumes: [Float] = []
    /// 旧履歴の未設定値は原音量として扱う。
    var masterPosition: Float?
    /// ミュートしたパートの番号
    var muted: [Int] = []
    /// ソロにしたパートの番号
    var soloed: [Int] = []
    var semitones: Int = 0
    /// 調整後の実際のBPM（nil = 調整していない）
    var bpm: Double?

    var isDefault: Bool {
        volumes.isEmpty && master == Self.unityPosition && muted.isEmpty && soloed.isEmpty && semitones == 0 && bpm == nil
    }

    static let unityPosition: Float = 0.7
    var master: Float { masterPosition ?? Self.unityPosition }

    /// パートとマスターに共通の音量カーブ。左端で無音、右端で約+6 dB。
    static func gain(position: Float) -> Float {
        let x = position / unityPosition
        return x * x
    }

    static func gains(volumes: [Float], master: Float, audible: (Int) -> Bool) -> [Float] {
        let level = gain(position: master)
        return volumes.indices.map { audible($0) ? gain(position: volumes[$0]) * level : 0 }
    }
}
