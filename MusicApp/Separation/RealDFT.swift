import Accelerate
import Foundation

/// 実数の DFT（長さ 5120 など 2のべき乗でない長さに対応）。numpy の rfft / irfft と同じ値になるよう倍率を起動時に合わせる
final class RealDFT: @unchecked Sendable {
    enum DFTError: Error { case setupFailed }

    let length: Int
    private let forwardSetup: vDSP_DFT_Setup
    private let inverseSetup: vDSP_DFT_Setup
    private var forwardScale: Float = 0.5
    private var inverseScale: Float = 1
    private var evenIn: [Float], oddIn: [Float], evenOut: [Float], oddOut: [Float]

    init(length: Int) throws {
        guard let f = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(length), .FORWARD),
              let i = vDSP_DFT_zrop_CreateSetup(f, vDSP_Length(length), .INVERSE) else {
            throw DFTError.setupFailed
        }
        self.length = length
        forwardSetup = f
        inverseSetup = i
        let half = length / 2
        evenIn = [Float](repeating: 0, count: half)
        oddIn = evenIn
        evenOut = evenIn
        oddOut = evenIn
        calibrate()
    }

    deinit {
        vDSP_DFT_DestroySetup(forwardSetup)
        vDSP_DFT_DestroySetup(inverseSetup)
    }

    /// x（長さ length）→ 周波数 0〜length/2 の実部・虚部（numpy の rfft と同じ）
    func forward(_ x: [Float], re: inout [Float], im: inout [Float]) {
        let half = length / 2
        // 実数 DFT 用の偶数・奇数サンプルを既存の作業領域に直接振り分ける。
        precondition(x.count >= length)
        evenIn.withUnsafeMutableBufferPointer { even in
            oddIn.withUnsafeMutableBufferPointer { odd in
                var split = DSPSplitComplex(realp: even.baseAddress!, imagp: odd.baseAddress!)
                x.withUnsafeBufferPointer { samples in
                    samples.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
            }
        }
        vDSP_DFT_Execute(forwardSetup, evenIn, oddIn, &evenOut, &oddOut)
        re[0] = evenOut[0] * forwardScale
        im[0] = 0
        re[half] = oddOut[0] * forwardScale
        im[half] = 0
        for k in 1..<half {
            re[k] = evenOut[k] * forwardScale
            im[k] = oddOut[k] * forwardScale
        }
    }

    /// 周波数 0〜length/2 → 時間信号（numpy の irfft と同じ）
    func inverse(re: [Float], im: [Float], into x: inout [Float]) {
        let half = length / 2
        precondition(re.count > half && im.count >= half)
        evenIn.withUnsafeMutableBufferPointer { dst in
            re.withUnsafeBufferPointer { dst.baseAddress!.update(from: $0.baseAddress!, count: half) }
        }
        oddIn.withUnsafeMutableBufferPointer { dst in
            im.withUnsafeBufferPointer { dst.baseAddress!.update(from: $0.baseAddress!, count: half) }
            dst[0] = re[half] // 虚部の先頭だけはナイキスト周波数の実部を格納する。
        }
        vDSP_DFT_Execute(inverseSetup, evenIn, oddIn, &evenOut, &oddOut)
        for j in 0..<half {
            x[2 * j] = evenOut[j] * inverseScale
            x[2 * j + 1] = oddOut[j] * inverseScale
        }
    }

    /// vDSP の倍率の決まりに頼らず、既知の信号で実際の倍率を測って合わせる
    private func calibrate() {
        let n = length
        var re = [Float](repeating: 0, count: n / 2 + 1), im = re
        // 1. 順変換：cos(2π·10·t/n) の 10 番目は numpy では n/2
        forwardScale = 1
        let cosine = (0..<n).map { Float(cos(2 * Double.pi * 10 * Double($0) / Double(n))) }
        forward(cosine, re: &re, im: &im)
        let magnitude = sqrtf(re[10] * re[10] + im[10] * im[10])
        forwardScale = magnitude > 0 ? Float(n / 2) / magnitude : 0.5
        // 2. 逆変換：順変換→逆変換で元に戻る倍率
        inverseScale = 1
        let test = (0..<n).map { Float(sin(2 * Double.pi * 37 * Double($0) / Double(n)) + 0.5 * cos(2 * Double.pi * 211 * Double($0) / Double(n))) }
        forward(test, re: &re, im: &im)
        var back = [Float](repeating: 0, count: n)
        inverse(re: re, im: im, into: &back)
        var dotXY: Float = 0, dotYY: Float = 0
        vDSP_dotpr(test, 1, back, 1, &dotXY, vDSP_Length(n))
        vDSP_dotpr(back, 1, back, 1, &dotYY, vDSP_Length(n))
        inverseScale = dotYY > 0 ? dotXY / dotYY : 1 / Float(n)
    }
}
