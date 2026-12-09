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
        case .separation: [.stems, .karaoke, .midi]
        case .practice: [.metronome, .silenceCut]
        case .analysis: [.keyBPM, .vocalRange]
        }
    }
}

enum Feature: String, Identifiable, Hashable {
    case stems, karaoke, midi, metronome, silenceCut, keyBPM, vocalRange

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stems: "楽器分離"
        case .karaoke: "伴奏分離"
        case .midi: "Audio to MIDI"
        case .metronome: "メトロノーム"
        case .silenceCut: "無音カット・カウント"
        case .keyBPM: "キー・BPM"
        case .vocalRange: "ボーカル音域"
        }
    }

    var subtitle: String {
        switch self {
        case .stems: "Vocal / Drums / Bass / Guitar / Piano / Other"
        case .karaoke: "Vocal / Instrumental"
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
        case .stems, .karaoke: "M4"
        case .vocalRange: "M5"
        case .midi: "M8"
        case .metronome, .silenceCut, .keyBPM: nil
        }
    }
}
