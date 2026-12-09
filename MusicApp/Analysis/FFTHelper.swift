import Accelerate

/// 実数 FFT のパワースペクトル
final class FFTHelper {
    let size: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private var real: [Float]
    private var imag: [Float]
    private var frame: [Float]
    let window: [Float]

    init(size: Int) {
        self.size = size
        log2n = vDSP_Length(log2(Double(size)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        real = [Float](repeating: 0, count: size / 2)
        imag = [Float](repeating: 0, count: size / 2)
        frame = [Float](repeating: 0, count: size)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// samples[start ..< start+size] に窓をかけてパワーを返す（要素数 size/2、DC は 0）
    func power(_ samples: [Float], start: Int, into result: inout [Float]) {
        let half = size / 2
        let n = vDSP_Length(size)
        samples.withUnsafeBufferPointer { src in
            frame.withUnsafeMutableBufferPointer { dst in
                vDSP_vmul(src.baseAddress! + start, 1, window, 1, dst.baseAddress!, 1, n)
            }
        }
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                result.withUnsafeMutableBufferPointer { out in
                    vDSP_zvmags(&split, 1, out.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }
        result[0] = 0
    }
}
