import Accelerate

enum HarmonyBuffers {
    /// 元の加算順序と除算を維持し、左右・全チャンクで同じ分母だけを再利用する。
    static func normalization(window: [Float], length: Int, hop: Int) -> [Float] {
        let n = window.count
        var sums = [Float](repeating: 0, count: length + n)
        sums.withUnsafeMutableBufferPointer { buffer in
            for offset in stride(from: 0, through: length, by: hop) {
                let dst = buffer.baseAddress! + offset
                vDSP_vma(window, 1, window, 1, dst, 1, dst, 1, vDSP_Length(n))
            }
        }
        return (0..<length).map { max(sums[$0 + n / 2], 1e-8) }
    }

    /// 全長を超える部分だけゼロで埋める。入力の有効長は元音源とボーカルの短い方。
    static func copyChunk(_ source: [Float], length: Int, start: Int, into buffer: inout [Float]) {
        let first = max(0, start)
        let last = min(length, start + buffer.count)
        guard first < last else {
            buffer = Array(repeating: 0, count: buffer.count)
            return
        }
        let begin = first - start
        let end = last - start
        for i in 0..<begin { buffer[i] = 0 }
        buffer.replaceSubrange(begin..<end, with: source[first..<last])
        for i in end..<buffer.count { buffer[i] = 0 }
    }

    /// 8秒に揃えた入力の両端のみ鏡映し、中央はそのままコピーする。
    static func reflectPad(_ samples: [Float], pad: Int) -> [Float] {
        let count = samples.count
        precondition(count > pad)
        var output = [Float](repeating: 0, count: count + 2 * pad)
        output.replaceSubrange(pad..<(pad + count), with: samples)
        for i in 0..<pad {
            output[i] = samples[pad - i]
            output[pad + count + i] = samples[count - 2 - i]
        }
        return output
    }
}
