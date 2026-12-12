import Foundation

/// 書き起こした音（program が nil ならドラム）
struct TranscribedNote: Sendable {
    var program: Int?
    var pitch: Int
    var onset: Double
    var offset: Double
}

/// MuScriptor のトークン（MT3 形式）
/// 0–2 特殊 / 3–1003 shift(0–1000) / 1004–1131 pitch / 1132–1133 velocity / 1134 tie / 1135–1264 program / 1265–1392 drum
enum MT3Token {
    static let shiftBase = 3, pitchBase = 1004, velocityBase = 1132, tie = 1134, programBase = 1135, drumBase = 1265

    /// 楽器グループの代表 program → 表示名（MT3_FULL_PLUS）
    static let names: [Int: String] = [
        0: "Piano", 2: "Electric Piano", 8: "Chromatic Perc.", 16: "Organ", 24: "Acoustic Guitar",
        26: "Clean Electric Guitar", 29: "Distorted Guitar", 32: "Acoustic Bass", 33: "Electric Bass",
        40: "Violin", 41: "Viola", 42: "Cello", 43: "Contrabass", 46: "Harp", 47: "Timpani",
        48: "Strings", 50: "Synth Strings", 52: "Voice", 55: "Orchestra Hit", 56: "Trumpet",
        57: "Trombone", 58: "Tuba", 60: "French Horn", 61: "Brass", 64: "Sax", 66: "Tenor Sax",
        67: "Baritone Sax", 68: "Oboe", 69: "English Horn", 70: "Bassoon", 71: "Clarinet",
        72: "Flute", 80: "Synth Lead", 88: "Synth Pad",
    ]

    static func name(program: Int?) -> String {
        guard let program else { return "Drums" }
        return names[program] ?? "Program \(program)"
    }
}

/// トークン列 → 音（公式の OpenNoteTracker と同じ規則）
final class TokenDecoder {
    private struct Key: Hashable, Comparable {
        let program: Int, pitch: Int
        static func < (a: Key, b: Key) -> Bool { (a.program, a.pitch) < (b.program, b.pitch) }
    }

    private(set) var notes: [TranscribedNote] = []
    private var open: [Key: Double] = [:]
    private var seekTime = 0.0, nextSeekTime: Double?
    private var startTick = 0, tick = 0
    private var program: Int?, velocity: Int?
    private var inPrologue = true, skipRest = false, started = false
    private var tieSet: Set<Key> = []

    /// 区切りの始まり
    func begin(seek: Double, next: Double?) {
        if started && inPrologue { endAll(at: seekTime) }
        seekTime = seek
        nextSeekTime = next
        startTick = Int((seek * 100).rounded())
        tick = startTick
        program = nil
        velocity = nil
        inPrologue = true
        skipRest = false
        tieSet = []
        started = true
    }

    /// 前の区切りから鳴り続けている音の宣言（次の区切りの先頭に入れる）
    func tiePrompt() -> [Int] {
        var tokens: [Int] = []
        var current: Int?
        for key in open.keys.sorted() {
            if key.program != current {
                tokens.append(MT3Token.programBase + key.program)
                current = key.program
            }
            tokens.append(MT3Token.pitchBase + key.pitch)
        }
        tokens.append(MT3Token.tie)
        return tokens
    }

    func feed(_ token: Int) {
        let isShift = token >= MT3Token.shiftBase && token < MT3Token.pitchBase
        let isPitch = token >= MT3Token.pitchBase && token < MT3Token.velocityBase
        let isVelocity = token >= MT3Token.velocityBase && token < MT3Token.tie
        let isProgram = token >= MT3Token.programBase && token < MT3Token.drumBase
        let isDrum = token >= MT3Token.drumBase

        if inPrologue {
            if token == MT3Token.tie {
                inPrologue = false
                velocity = nil
                for key in open.keys where !tieSet.contains(key) { close(key, at: seekTime) }
            } else if isShift {
                inPrologue = false
                skipRest = true
                endAll(at: seekTime)
            } else if isProgram {
                program = token - MT3Token.programBase
            } else if isPitch, let program {
                tieSet.insert(Key(program: program, pitch: token - MT3Token.pitchBase))
            }
            return
        }
        if skipRest { return }

        let time = Double(tick) / 100
        if isShift {
            let value = token - MT3Token.shiftBase
            if value > 0 { tick = startTick + value }
        } else if isProgram {
            program = token - MT3Token.programBase
        } else if isVelocity {
            velocity = token - MT3Token.velocityBase
        } else if isDrum {
            if nextSeekTime == nil || time < nextSeekTime! {
                notes.append(TranscribedNote(program: nil, pitch: token - MT3Token.drumBase, onset: time, offset: time + 0.1))
            }
        } else if isPitch {
            guard let program, let velocity else { return }
            if let next = nextSeekTime, time >= next { return }
            let key = Key(program: program, pitch: token - MT3Token.pitchBase)
            if open[key] != nil { close(key, at: time) }
            if velocity > 0 { open[key] = time }
        }
    }

    /// 最後：残っている音を閉じる
    func finish() {
        if started && inPrologue {
            endAll(at: seekTime)
            return
        }
        for (key, onset) in open {
            notes.append(TranscribedNote(program: key.program, pitch: key.pitch, onset: onset, offset: onset + 0.01))
        }
        open = [:]
    }

    private func close(_ key: Key, at time: Double) {
        guard let onset = open.removeValue(forKey: key) else { return }
        notes.append(TranscribedNote(program: key.program, pitch: key.pitch, onset: onset, offset: max(time, onset + 0.01)))
    }

    private func endAll(at time: Double) {
        for key in Array(open.keys) { close(key, at: time) }
    }
}

/// 曲全体を 5 秒ずつ書き起こす（前の区切りで鳴り続けている音は次の区切りの先頭で宣言する）
enum MIDITranscriber {
    static func transcribe(url: URL,
                           progress: @escaping @Sendable (_ done: Int, _ total: Int, _ tokens: Int) -> Void) throws -> [TranscribedNote] {
        let model = try MuScriptor.load()
        var tokenCount = 0
        let audio = try PCMReader.mono(url: url, sampleRate: MuScriptor.sampleRate)
        let size = MuScriptor.segmentSamples
        let total = max(1, (audio.count + size - 1) / size)
        let decoder = TokenDecoder()
        progress(0, total, 0)
        for i in 0..<total {
            try Task.checkCancellation()
            decoder.begin(seek: Double(i) * 5, next: i < total - 1 ? Double(i + 1) * 5 : nil)
            let prompt = i > 0 ? decoder.tiePrompt() : []
            let segment = Array(audio[(i * size) ..< min(audio.count, (i + 1) * size)])
            let done = i
            let tokens = try model.transcribeSegment(segment, prompt: prompt) { _ in
                tokenCount += 1
                if tokenCount % 10 == 0 { progress(done, total, tokenCount) }
            }
            for token in tokens { decoder.feed(token) }
            progress(i + 1, total, tokenCount)
        }
        decoder.finish()
        return decoder.notes.sorted { $0.onset < $1.onset }
    }
}

/// 標準 MIDI ファイル（フォーマット 1、楽器ごとに 1 トラック、ドラムは 10ch）
enum MIDIWriter {
    static func data(notes: [TranscribedNote], bpm: Double) -> Data {
        let tpq = 480
        let ticksPerSecond = Double(tpq) * bpm / 60
        var tracks: [[UInt8]] = []

        let tempo = Int(60_000_000 / bpm)
        tracks.append([0x00, 0xFF, 0x51, 0x03, UInt8(tempo >> 16 & 0xFF), UInt8(tempo >> 8 & 0xFF), UInt8(tempo & 0xFF)]
                      + [0x00, 0xFF, 0x2F, 0x00])

        let groups = Dictionary(grouping: notes) { $0.program ?? -1 }
        var channel = 0
        for (program, list) in groups.sorted(by: { $0.key < $1.key }) {
            let isDrum = program < 0
            let ch: UInt8
            if isDrum { ch = 9 } else {
                if channel == 9 { channel += 1 }
                ch = UInt8(channel % 16)
                channel += 1
            }
            // (tick, 0 = off / 1 = on, bytes)
            var events: [(Int, Int, [UInt8])] = []
            for note in list {
                let on = Int((note.onset * ticksPerSecond).rounded())
                let off = max(on + 1, Int((note.offset * ticksPerSecond).rounded()))
                let pitch = UInt8(max(0, min(127, note.pitch)))
                events.append((on, 1, [0x90 | ch, pitch, 80]))
                events.append((off, 0, [0x80 | ch, pitch, 0]))
            }
            events.sort { ($0.0, $0.1) < ($1.0, $1.1) }

            let name = Array(MT3Token.name(program: isDrum ? nil : program).utf8)
            var track: [UInt8] = [0x00, 0xFF, 0x03] + vlq(name.count) + name
            if !isDrum { track += [0x00, 0xC0 | ch, UInt8(program & 0x7F)] }
            var last = 0
            for (tick, _, bytes) in events {
                track += vlq(tick - last) + bytes
                last = tick
            }
            track += [0x00, 0xFF, 0x2F, 0x00]
            tracks.append(track)
        }

        var out: [UInt8] = Array("MThd".utf8) + be32(6) + [0x00, 0x01] + be16(tracks.count) + be16(tpq)
        for track in tracks { out += Array("MTrk".utf8) + be32(track.count) + track }
        return Data(out)
    }

    private static func vlq(_ value: Int) -> [UInt8] {
        var v = max(0, value)
        var bytes = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            bytes.insert(UInt8(v & 0x7F) | 0x80, at: 0)
            v >>= 7
        }
        return bytes
    }

    private static func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
}
