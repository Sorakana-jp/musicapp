import Foundation

enum AppTab: Hashable {
    case separation, practice, analysis

    var title: String {
        switch self {
        case .separation: "分離"
        case .practice: "練習"
        case .analysis: "分析"
        }
    }

    var icon: String {
        switch self {
        case .separation: "square.stack.3d.up"
        case .practice: "metronome"
        case .analysis: "waveform.path.ecg"
        }
    }

    var features: [Feature] {
        switch self {
        case .separation: [.stems, .karaoke, .harmony, .midi]
        case .practice: [.metronome, .silenceCut]
        case .analysis: [.keyBPM, .vocalRange]
        }
    }
}

enum Feature: String, Identifiable, Hashable {
    case stems, karaoke, harmony, midi, metronome, silenceCut, keyBPM, vocalRange

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stems: "楽器分離"
        case .karaoke: "伴奏分離"
        case .harmony: "ハモリ分離"
        case .midi: "Audio to MIDI"
        case .metronome: "メトロノーム"
        case .silenceCut: "カウント挿入"
        case .keyBPM: "キー・BPM"
        case .vocalRange: "楽曲の音域"
        }
    }

    var subtitle: String {
        switch self {
        case .stems: "Vocal / Piano / Guitar / Bass / Drums / Other"
        case .karaoke: "Vocal / Instrumental"
        case .harmony: "Main / Harmony ＋ 楽器・ハモリの種類"
        case .midi: "楽器ごとのMIDI・楽譜"
        case .metronome: "曲にクリックを重ねる"
        case .silenceCut: "冒頭の無音を消してカウントを入れる"
        case .keyBPM: "推定・移調・テンポ変更"
        case .vocalRange: "地声・裏声の最高音 / 最低音"
        }
    }

    var icon: String {
        switch self {
        case .stems: "square.stack.3d.up"
        case .karaoke: "music.mic"
        case .harmony: "person.2.wave.2"
        case .midi: "pianokeys"
        case .metronome: "metronome"
        case .silenceCut: "scissors"
        case .keyBPM: "tuningfork"
        case .vocalRange: "person.wave.2"
        }
    }

    /// 未実装の機能は実装予定のマイルストーンを返す
    var plannedMilestone: String? {
        switch self {
        case .midi: "M8"
        case .stems, .karaoke, .harmony, .metronome, .silenceCut, .keyBPM, .vocalRange: nil
        }
    }
}
