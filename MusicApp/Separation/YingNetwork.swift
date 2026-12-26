import Foundation
import MLX

extension KaraokeRoformer {
    private func rms(_ x: MLXArray, _ gamma: MLXArray) -> MLXArray {
        let norm = sqrt(sum(x * x, axis: -1, keepDims: true))
        return x / maximum(norm, MLXArray(Float(1e-12))) * MLXArray(Float(sqrt(Double(x.dim(-1))))) * gamma
    }

    /// 隣り合う2要素を回転する。(-y, x) の負号は小さい sin 表に移しておく。
    static func rotaryTables(_ count: Int, freqs: [Float]) -> (MLXArray, MLXArray) {
        var c = [Float](repeating: 0, count: count * dimHead), s = c
        for t in 0..<count {
            for j in 0..<(dimHead / 2) {
                let angle = Float(t) * freqs[j]
                let index = t * dimHead + 2 * j
                let cosine = cosf(angle), sine = sinf(angle)
                c[index] = cosine
                c[index + 1] = cosine
                s[index] = -sine
                s[index + 1] = sine
            }
        }
        return (MLXArray(c, [count, dimHead]), MLXArray(s, [count, dimHead]))
    }

    static func rope(_ x: MLXArray, _ c: MLXArray, _ signedSin: MLXArray) -> MLXArray {
        let shape = x.shape
        let pairs = x.reshaped(Array(shape.dropLast()) + [dimHead / 2, 2])
        let parts = split(pairs, parts: 2, axis: -1)
        let swapped = concatenated([parts[1], parts[0]], axis: -1).reshaped(shape)
        return x * c + swapped * signedSin
    }

    /// 非対応時に全スコア行列を確保する汎用実装へ移らないよう、融合カーネルだけを要求する。
    static func fusedAttention(_ queries: MLXArray, keys: MLXArray, values: MLXArray) throws -> MLXArray {
        try withError {
            MLXFast.scaledDotProductAttention(
                queries: queries, keys: keys, values: values,
                scale: 1 / sqrt(Float(dimHead)), mask: nil, forceFused: true
            )
        }
    }

    static func attention(_ q: MLXArray, keys: MLXArray, values: MLXArray,
                          preferFused: Bool = useFusedAttention) -> MLXArray {
        if preferFused, Device.defaultDevice().deviceType == .gpu,
           let result = try? fusedAttention(q, keys: keys, values: values) {
            return result
        }

        // CPU または融合カーネルが使えない場合は、従来どおり128キーずつ集計する。
        let queries = q * MLXArray(1 / sqrt(Float(dimHead)))
        let n = keys.dim(2)
        var start = min(attentionBlock, n)
        var running: MLXArray
        var denominator: MLXArray
        var numerator: MLXArray
        do {
            let k = keys[0..., 0..., 0..<start]
            let v = values[0..., 0..., 0..<start]
            let scores = matmul(queries, k.transposed(0, 1, 3, 2))
            running = scores.max(axis: -1, keepDims: true)
            let p = exp(scores - running)
            denominator = p.sum(axis: -1, keepDims: true)
            numerator = matmul(p, v)
        }
        while start < n {
            // 次のスコア行列を作る前に前回の中間配列を解放できるようにする。
            eval(running, denominator, numerator)
            let end = min(start + attentionBlock, n)
            let k = keys[0..., 0..., start..<end]
            let v = values[0..., 0..., start..<end]
            let scores = matmul(queries, k.transposed(0, 1, 3, 2))
            let newMax = maximum(running, scores.max(axis: -1, keepDims: true))
            let p = exp(scores - newMax)
            let correction = exp(running - newMax)
            denominator = denominator * correction + p.sum(axis: -1, keepDims: true)
            numerator = numerator * correction + matmul(p, v)
            running = newMax
            start = end
        }
        return numerator / denominator
    }

    private func block(_ x: MLXArray, _ layer: YingWeights.Block, _ c: MLXArray, _ s: MLXArray) throws -> MLXArray {
        let b = x.dim(0), n = x.dim(1)
        let h = rms(x, layer.norm)
        let qkv = layer.qkv(h).reshaped([b, n, 3, Self.heads, Self.dimHead]).transposed(2, 0, 3, 1, 4)
        let queries = Self.rope(qkv[0], c, s)
        let keys = Self.rope(qkv[1], c, s)
        let attended = Self.attention(queries, keys: keys, values: qkv[2])
        let gates = sigmoid(layer.gate(h)).transposed(0, 2, 1).expandedDimensions(axis: -1)
        let gated = (attended * gates).transposed(0, 2, 1, 3).reshaped([b, n, YingWeights.width])
        let y = layer.output(gated) + x
        try withError { eval(y) }
        let f = layer.expand(rms(y, layer.feedNorm))
        let gelu = f * MLXArray(Float(0.5)) * (MLXArray(Float(1)) + erf(f * MLXArray(Float(1 / sqrt(2.0)))))
        return layer.reduce(gelu) + y
    }

    /// Attention の系列は分割せず、独立な先頭次元だけを分ける。
    /// 4帯域 × 801フレーム、または48フレーム × 62帯域で FFN の一時配列を約25 MiB以内に保つ。
    private func batched(_ x: MLXArray, _ layer: YingWeights.Block, batch: Int,
                         tables: (MLXArray, MLXArray)) throws -> MLXArray {
        var results: [MLXArray] = []
        for start in stride(from: 0, to: x.dim(0), by: batch) {
            try Task.checkCancellation()
            let end = min(start + batch, x.dim(0))
            let piece = try block(x[start..<end, 0..., 0...], layer, tables.0, tables.1)
            eval(piece)
            results.append(piece)
        }
        let result = concatenated(results, axis: 0)
        eval(result)
        return result
    }

    func encode(_ x: MLXArray) throws -> MLXArray {
        let bands = YingWeights.bands
        var total = 0
        let edges: [Int] = bands.dropLast().map {
            total += $0 * 4
            return total
        }
        let segments = split(x, indices: edges, axis: -1)
        var h = stacked(weights.inputs.enumerated().map { i, band in
            band.project(rms(segments[i], band.gamma))
        }, axis: 1)
        eval(h)
        for layer in weights.layers {
            h = try batched(h.transposed(1, 0, 2), layer.time, batch: 4, tables: timeTables)
            h = try batched(h.transposed(1, 0, 2), layer.frequency, batch: 48, tables: frequencyTables)
        }
        h = rms(h, weights.finalNorm)
        eval(h)
        return h
    }

    /// 伴奏ヘッドは未収録。声のヘッドも8帯域ずつ開き、評価済みのマスクだけを残す。
    func mask(_ features: MLXArray, head: Int) throws -> [Float] {
        let bands = YingWeights.bands
        let parts = split(features, parts: bands.count, axis: 1)
        var masks: [MLXArray] = []
        for shard in weights.headShards[head] {
            try Task.checkCancellation()
            let file = try YingWeights.Shard(url: shard.url)
            for i in shard.bands {
                let key = "me\(i)_"
                let expand = try YingWeights.Linear(file, key + "w0", 512, 2048, bias: key + "b0")
                let project = try YingWeights.Linear(file, key + "w1", 2048, bands[i] * 8, bias: key + "b1")
                let y = project(tanh(expand(parts[i].squeezed(axis: 1))))
                let halves = split(y, parts: 2, axis: -1)
                let part = halves[0] * sigmoid(halves[1])
                eval(part)
                masks.append(part)
            }
        }
        let result = concatenated(masks, axis: -1).asArray(Float.self)
        guard result.allSatisfy({ $0.isFinite }) else { throw YingWeights.Failure.nonFinite }
        return result
    }
}

