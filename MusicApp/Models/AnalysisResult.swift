import Foundation

/// 3.3 キー・BPM推定結果
struct AnalysisResult {
    /// 推定されたキー（例: "C", "A#m" など）
    var estimatedKey: String?
    /// 推定されたBPM
    var estimatedBPM: Double?

    /// ユーザーが変更した後の値（ピッチシフト / テンポ変更の目標値）
    var targetKeyShiftSemitones: Int = 0
    var targetBPM: Double?
}

/// 3.5 無音カット・カウント の設定
struct SilenceCountSettings {
    /// カウントの拍数（例: 4拍カウント）
    var countBeats: Int = 4
    /// 無音検出の閾値（dBFS）。これ以下を無音と判定
    var silenceThresholdDB: Float = -40.0
}

/// 3.4 メトロノーム の設定
struct MetronomeSettings {
    var isEnabled: Bool = false
    /// 単独実行時はデフォルトON、同時自動実行時はデフォルトOFF（summary.md 3.4 要件）
    var bpm: Double = 120.0
    /// BPM推定値と同期するか
    var syncWithEstimatedBPM: Bool = true
}
