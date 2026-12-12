import AVFoundation

/// メトロノームの設定（offset = 最初の拍の位置・秒）
struct ClickSchedule: Equatable {
    var bpm: Double
    var offset: Double
    var beatsPerBar: Int
    /// アクセント（ピーン）を何拍目に置くか（0 = 曲の最初の音）
    var accentShift: Int = 0
}

enum ClickGenerator {
    static func samples(sampleRate: Double, accent: Bool) -> [Float] {
        let length = Int(sampleRate * 0.04)
        let frequency = accent ? 1760.0 : 1100.0
        return (0..<length).map { i in
            let t = Double(i) / sampleRate
            return Float(sin(2 * .pi * frequency * t) * exp(-t * 90) * 0.9)
        }
    }

    static func buffer(format: AVAudioFormat, accent: Bool) -> AVAudioPCMBuffer? {
        let data = samples(sampleRate: format.sampleRate, accent: accent)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(data.count)),
              let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(data.count)
        data.withUnsafeBufferPointer { src in
            for c in 0..<Int(format.channelCount) {
                channels[c].update(from: src.baseAddress!, count: data.count)
            }
        }
        return buffer
    }

    static func isAccent(_ beatIndex: Int, beatsPerBar: Int) -> Bool {
        let b = max(1, beatsPerBar)
        return ((beatIndex % b) + b) % b == 0
    }

    /// start 秒の位置から再生を始めるときのクリックを予約する
    static func schedule(_ schedule: ClickSchedule, on node: AVAudioPlayerNode,
                         accent: AVAudioPCMBuffer, normal: AVAudioPCMBuffer,
                         sampleRate: Double, from start: Double, until end: Double) {
        guard schedule.bpm > 0 else { return }
        let interval = 60 / schedule.bpm
        var k = Int(ceil((start - schedule.offset) / interval))
        while true {
            let t = schedule.offset + Double(k) * interval
            if t >= end { break }
            if t >= 0 && t >= start {
                let buffer = isAccent(k - schedule.accentShift, beatsPerBar: schedule.beatsPerBar) ? accent : normal
                let when = AVAudioTime(sampleTime: AVAudioFramePosition((t - start) * sampleRate), atRate: sampleRate)
                node.scheduleBuffer(buffer, at: when, options: [], completionHandler: nil)
            }
            k += 1
        }
    }
}
