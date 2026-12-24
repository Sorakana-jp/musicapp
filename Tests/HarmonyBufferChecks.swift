import Accelerate
import Foundation

// 変更前のチャンク生成、鏡映、逆変換の補正係数とビット単位で比較する。
let chunk = 352_800, n = 2048, hop = 512, pad = n / 2
let source = (0..<(chunk + 123)).map { Float($0 - 1000) }
var buffer = [Float](repeating: -1, count: chunk)
for length in [0, 1, chunk - 1, chunk, source.count] {
    for start in [-chunk / 2, 0, chunk - 44_100, chunk] {
        HarmonyBuffers.copyChunk(source, length: length, start: start, into: &buffer)
        for i in buffer.indices {
            let j = start + i
            let expected: Float = j >= 0 && j < length ? source[j] : 0
            precondition(buffer[i].bitPattern == expected.bitPattern)
        }
    }
}

let input = Array(source.prefix(chunk))
let padded = HarmonyBuffers.reflectPad(input, pad: pad)
let period = 2 * (chunk - 1)
let frames = 1 + chunk / hop
precondition(padded.count >= (frames - 1) * hop + n)
for i in padded.indices {
    var j = ((i - pad) % period + period) % period
    if j >= chunk { j = period - j }
    precondition(padded[i].bitPattern == input[j].bitPattern)
}

let window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
let cached = HarmonyBuffers.normalization(window: window, length: chunk, hop: hop)
var original = [Float](repeating: 0, count: chunk + n)
for t in 0..<frames {
    let offset = t * hop
    original.withUnsafeMutableBufferPointer { w in
        vDSP_vma(window, 1, window, 1, w.baseAddress! + offset, 1, w.baseAddress! + offset, 1, vDSP_Length(n))
    }
}
precondition(cached.count == chunk)
for i in cached.indices {
    precondition(cached[i].bitPattern == max(original[i + pad], 1e-8).bitPattern)
}
print("Harmony buffer checks passed")
