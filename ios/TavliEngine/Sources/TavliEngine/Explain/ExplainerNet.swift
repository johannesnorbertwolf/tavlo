import Accelerate
import Foundation

/// A float32 copy of the house-Plakoto value net (gold_v11, `unary_v3`, hidden
/// [256, 128, 64]) for the move explainer (`explain/`, E0). Unlike the Core ML model it
/// exposes hidden activations and the gradient at L2, and it batches many positions
/// per call without Core ML's per-prediction overhead (rollouts need ~10⁴ evaluations).
///
/// Weights come from `ExplainResources/ExplainerNet.bin`, written by
/// `explain/export_device.py`: "TXN1", n_layers, then per layer out, in, W[out·in]
/// (row-major), b[out], all little-endian.
///
/// Layer index `k`: 0 = input, 1 = L1, 2 = L2, 3 = L3. Values are **YOUR** win
/// probability after your move — `1 − σ(logit)` of the position encoded for the
/// opponent on roll — exactly what `Agent.evaluateMoves` scores.
public final class ExplainerNet: @unchecked Sendable {
    struct Layer {
        let outSize: Int
        let inSize: Int
        let w: [Float]   // outSize × inSize, row-major
        let b: [Float]
    }

    let layers: [Layer]
    public var inputSize: Int { layers[0].inSize }
    public var hiddenSizes: [Int] { layers.dropLast().map(\.outSize) }
    /// Called before every forward pass (the analysis gate / cancellation, #243).
    let checkpoint: (@Sendable () throws -> Void)?

    public init(data: Data) throws {
        var off = 0
        func u32() throws -> Int {
            guard off + 4 <= data.count else { throw ExplainerError.badWeights }
            let v = data.subdata(in: off..<(off + 4)).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            off += 4
            return Int(UInt32(littleEndian: v))
        }
        func floats(_ n: Int) throws -> [Float] {
            guard off + 4 * n <= data.count else { throw ExplainerError.badWeights }
            var out = [Float](repeating: 0, count: n)
            _ = out.withUnsafeMutableBytes { data.copyBytes(to: $0, from: off..<(off + 4 * n)) }
            off += 4 * n
            return out
        }
        guard data.count >= 8, String(data: data.prefix(4), encoding: .ascii) == "TXN1" else {
            throw ExplainerError.badWeights
        }
        off = 4
        let n = try u32()
        var ls: [Layer] = []
        for _ in 0..<n {
            let o = try u32(), i = try u32()
            ls.append(Layer(outSize: o, inSize: i, w: try floats(o * i), b: try floats(o)))
        }
        guard ls.count >= 2, ls.last?.outSize == 1 else { throw ExplainerError.badWeights }
        self.layers = ls
        self.checkpoint = nil
    }

    private init(sharing other: ExplainerNet, checkpoint: @escaping @Sendable () throws -> Void) {
        self.layers = other.layers
        self.checkpoint = checkpoint
    }

    /// A copy that calls `checkpoint` before every batch (pause / cancel, like `Agent.throttled`).
    public func throttled(by checkpoint: @escaping @Sendable () throws -> Void) -> ExplainerNet {
        ExplainerNet(sharing: self, checkpoint: checkpoint)
    }

    /// The bundled gold_v11 copy, or `nil` if the resource is missing.
    public static func bundled(variant: String = "plakoto") -> ExplainerNet? {
        guard let url = ExplainResources.url(ExplainResources.name("ExplainerNet", variant: variant), "bin"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? ExplainerNet(data: data)
    }

    /// `Y = relu?(X · Wᵀ + b)` for `n` rows.
    private func dense(_ x: [Float], n: Int, layer: Layer, relu: Bool) -> [Float] {
        var y = [Float](repeating: 0, count: n * layer.outSize)
        for r in 0..<n {
            for j in 0..<layer.outSize { y[r * layer.outSize + j] = layer.b[j] }
        }
        x.withUnsafeBufferPointer { xp in
            layer.w.withUnsafeBufferPointer { wp in
                y.withUnsafeMutableBufferPointer { yp in
                    cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans,
                                Int32(n), Int32(layer.outSize), Int32(layer.inSize),
                                1, xp.baseAddress, Int32(layer.inSize),
                                wp.baseAddress, Int32(layer.inSize),
                                1, yp.baseAddress, Int32(layer.outSize))
                }
            }
        }
        if relu {
            var zero: Float = 0
            let count = vDSP_Length(y.count)
            y.withUnsafeMutableBufferPointer { vDSP_vthr($0.baseAddress!, 1, &zero, $0.baseAddress!, 1, count) }
        }
        return y
    }

    /// Activations at hidden layer `upTo` (0 = the input itself) for `n` encodings, row-major.
    public func activations(_ x: [Float], n: Int, upTo: Int) throws -> [Float] {
        try checkpoint?()
        var h = x
        for k in 0..<upTo { h = dense(h, n: n, layer: layers[k], relu: true) }
        return h
    }

    /// YOUR win probability from activations `h` at hidden layer `layer` (n rows).
    public func value(from layer: Int, _ h: [Float], n: Int) throws -> [Float] {
        try checkpoint?()
        var a = h
        for k in layer..<(layers.count - 1) { a = dense(a, n: n, layer: layers[k], relu: true) }
        let logits = dense(a, n: n, layer: layers[layers.count - 1], relu: false)
        return logits.map { 1 - 1 / (1 + exp(-$0)) }
    }

    /// YOUR win probability for `n` encodings (opponent on roll).
    public func values(_ x: [Float], n: Int) throws -> [Float] {
        try value(from: 0, x, n: n)
    }

    /// Gradient of YOUR value with respect to the L2 activations, for `n` rows of
    /// L2 activations (`n × 128`), with the values. Analytic: L3 is the only ReLU
    /// between L2 and the output.
    public func gradientAtL2(_ h: [Float], n: Int) throws -> (values: [Float], grads: [Float]) {
        try checkpoint?()
        precondition(layers.count == 4, "gradientAtL2 assumes three hidden layers")
        let l3 = layers[2], out = layers[3]
        let z3 = dense(h, n: n, layer: l3, relu: false)               // n × 64
        var a3 = z3
        for i in a3.indices where a3[i] < 0 { a3[i] = 0 }
        let logit = dense(a3, n: n, layer: out, relu: false)           // n × 1
        var values = [Float](repeating: 0, count: n)
        // d v / d z3 = -σ(1-σ) · w4 ⊙ 1[z3 > 0]
        var dz = [Float](repeating: 0, count: n * l3.outSize)
        for r in 0..<n {
            let s = 1 / (1 + exp(-logit[r]))
            values[r] = 1 - s
            let dl = -s * (1 - s)
            for j in 0..<l3.outSize where z3[r * l3.outSize + j] > 0 {
                dz[r * l3.outSize + j] = dl * out.w[j]
            }
        }
        // grads = dz · W3   (n × 64)·(64 × 128)
        var grads = [Float](repeating: 0, count: n * l3.inSize)
        dz.withUnsafeBufferPointer { dp in
            l3.w.withUnsafeBufferPointer { wp in
                grads.withUnsafeMutableBufferPointer { gp in
                    cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans,
                                Int32(n), Int32(l3.inSize), Int32(l3.outSize),
                                1, dp.baseAddress, Int32(l3.outSize),
                                wp.baseAddress, Int32(l3.inSize),
                                0, gp.baseAddress, Int32(l3.inSize))
                }
            }
        }
        return (values, grads)
    }

    /// Integrated gradients of YOUR value at L2 along `from → to` (midpoint rule,
    /// `steps` points); the attributions sum to `value(to) − value(from)` up to the
    /// discretisation error. Mirrors `Engine.ig` in `explain/core.py`.
    public func integratedGradientsL2(from a: [Float], to b: [Float], steps: Int = 32) throws -> [Float] {
        let d = a.count
        var path = [Float](repeating: 0, count: steps * d)
        for s in 0..<steps {
            let alpha = (Float(s) + 0.5) / Float(steps)
            for i in 0..<d { path[s * d + i] = a[i] + alpha * (b[i] - a[i]) }
        }
        let (_, g) = try gradientAtL2(path, n: steps)
        var attr = [Float](repeating: 0, count: d)
        for s in 0..<steps { for i in 0..<d { attr[i] += g[s * d + i] } }
        for i in 0..<d { attr[i] = attr[i] / Float(steps) * (b[i] - a[i]) }
        return attr
    }
}

public enum ExplainerError: Error {
    case badWeights
    case badVocabulary
    case badProgram(String)
    case notApplicable
}

/// The explainer's bundled resources (`ExplainResources/`).
enum ExplainResources {
    /// Resource base name per variant: house Plakoto keeps the plain names, others get a
    /// suffix (`ExplainerNet_fevga.bin`, `ExplainerVocabulary_fevga.json`).
    static func name(_ base: String, variant: String) -> String {
        variant == "plakoto" ? base : "\(base)_\(variant)"
    }

    static func url(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "ExplainResources")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }
}
