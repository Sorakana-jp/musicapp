import Foundation
import MLX

/// GiantAILab/YingMusic-SVC の分離器。Tests/export_ying.py と同じ配置を検査する。
struct YingWeights {
    static let width = 512
    static let bands: [Int] = {
        var sizes = Array(repeating: 2, count: 24)
        sizes += Array(repeating: 4, count: 12)
        for width in [12, 24, 48] { sizes += Array(repeating: width, count: 8) }
        return sizes + [128, 129]
    }()
    static let bandsPerFile = 8

    enum Failure: LocalizedError {
        case missing(String), invalid(String), nonFinite, memory
        var errorDescription: String? {
            switch self {
            case .missing(let name): "YingMusic のモデルが見つかりません（\(name)）"
            case .invalid(let name): "YingMusic の重みの形式が異なります（\(name)）"
            case .nonFinite: "分離中に無効な数値を検出しました"
            case .memory: "分離に必要なメモリが不足しています。ほかの処理を終えてからお試しください"
            }
        }
    }

    struct Shard {
        private let tensors: [String: MLXArray]

        static func resource(_ name: String) throws -> URL {
            guard let url = Bundle.main.url(forResource: "ying_v1_\(name)", withExtension: "safetensors")
            else { throw Failure.missing(name) }
            return url
        }

        init(_ name: String) throws {
            try self.init(url: Self.resource(name))
        }

        init(url: URL) throws {
            tensors = try loadArrays(url: url)
        }

        func tensor(_ name: String, _ shape: [Int], rotary: Bool = false) throws -> MLXArray {
            let half = HarmonyQuality.current.halfPrecision && !rotary
            guard let a = tensors[name], a.shape == shape, a.dtype == (half ? .float16 : .float32)
            else { throw Failure.invalid(name) }
            return a
        }
    }

    /// 半精度は線形層の中だけに限定。残差、正規化、回転、Attention は Float32。
    struct Linear {
        let matrix: MLXArray
        let bias: MLXArray?

        init(_ file: Shard, _ key: String, _ input: Int, _ output: Int, bias: String? = nil) throws {
            matrix = try file.tensor(key, [input, output])
            self.bias = try bias.map { try file.tensor($0, [output]) }
        }

        // 次が融合した活性化関数なら、Float32 への変換はその中で行う。
        func project(_ x: MLXArray) -> MLXArray {
            var y = matmul(x.asType(matrix.dtype), matrix)
            if let bias { y = y + bias }
            return y
        }

        func callAsFunction(_ x: MLXArray) -> MLXArray {
            project(x).asType(.float32)
        }
    }

    struct Band {
        let gamma: MLXArray
        let project: Linear

        init(_ file: Shard, _ i: Int) throws {
            let n = YingWeights.bands[i] * 4
            gamma = try file.tensor("bs\(i)_g", [n]).asType(.float32)
            project = try Linear(file, "bs\(i)_w", n, YingWeights.width, bias: "bs\(i)_b")
        }
    }

    struct Block {
        let norm, feedNorm: MLXArray
        let qkv, gate, output, expand, reduce: Linear

        init(_ file: Shard, _ key: String) throws {
            let width = YingWeights.width
            norm = try file.tensor(key + "_ng", [width]).asType(.float32)
            feedNorm = try file.tensor(key + "_fg", [width]).asType(.float32)
            qkv = try Linear(file, key + "_qkv", width, 3 * width)
            gate = try Linear(file, key + "_gw", width, 8, bias: key + "_gb")
            output = try Linear(file, key + "_out", width, width)
            expand = try Linear(file, key + "_f1", width, 4 * width, bias: key + "_f1b")
            reduce = try Linear(file, key + "_f2", 4 * width, width, bias: key + "_f2b")
        }
    }

    let inputs: [Band]
    let frequencies: [Float]
    let layers: [(time: Block, frequency: Block)]
    let finalNorm: MLXArray
    // 各窓で再利用するのは場所と帯域だけ。出力用の重み自体は保持しない。
    let headShards: [[(bands: Range<Int>, url: URL)]]

    init() throws {
        headShards = try (0..<2).map { head in
            try stride(from: 0, to: Self.bands.count, by: Self.bandsPerFile).map { start in
                let end = min(start + Self.bandsPerFile, Self.bands.count)
                return (start..<end, try Shard.resource("head\(head)_\(start)"))
            }
        }
        let file = try Shard("input")
        frequencies = try file.tensor("rotary", [32], rotary: true).asArray(Float.self)
        finalNorm = try file.tensor("final", [Self.width]).asType(.float32)
        inputs = try Self.bands.indices.map { try Band(file, $0) }
        layers = try (0..<12).map { i in
            try Task.checkCancellation()
            let layer = try Shard("layer\(i)")
            return (try Block(layer, "L\(i)_0"), try Block(layer, "L\(i)_1"))
        }
    }
}

