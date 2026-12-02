import Accelerate
import Foundation

/// MiniRocket features with a ridge classifier over phrases, built deterministically from the training shapes.
/// Each channel is convolved with the 84 fixed MiniRocket kernels at several dilations; a feature is the share of
/// outputs above a bias taken from the training outputs' quartiles.
struct PhraseRidge {
    private static let kernels: [[Double]] = {
        var result: [[Double]] = []
        for a in 0..<9 { for b in (a + 1)..<9 { for c in (b + 1)..<9 {
            result.append((0..<9).map { [a, b, c].contains($0) ? 2 : -1 })
        } } }
        return result
    }()
    private static let quantiles = [0.25, 0.5, 0.75]
    private static let alphas = (0..<13).map { pow(10, -1 + 0.5 * Double($0)) }
    /// Used when a phrase has a single take: leaving it out would leave that phrase with no example.
    static let defaultAlpha = 100.0

    let classes: [UUID]
    /// The ridge penalty in use.
    let alpha: Double
    private let dilations: [Int]
    private let biases: [Double]
    private let mean: [Double]
    private let spread: [Double]
    /// Feature-by-class weights, row-major.
    private let weights: [Double]
    private let offsets: [Double]

    init?(shapes: [Shape], labels: [UUID]) {
        let classes = Array(Set(labels)).sorted { $0.uuidString < $1.uuidString }
        self.classes = classes
        guard classes.count >= 2, let steps = shapes.first?.steps else { return nil }
        let top = log2(Double(steps - 1) / 8)
        dilations = Array(Set((0..<6).map { Int(pow(2, top * Double($0) / 5)) })).sorted()
        let (features, biases) = Self.features(shapes, dilations: dilations)
        self.biases = biases

        let n = shapes.count
        let width = features.count / n
        var mean = [Double](repeating: 0, count: width)
        var spread = [Double](repeating: 0, count: width)
        for row in 0..<n { for column in 0..<width { mean[column] += features[row * width + column] } }
        mean = mean.map { $0 / Double(n) }
        for row in 0..<n { for column in 0..<width { spread[column] += pow(features[row * width + column] - mean[column], 2) } }
        spread = spread.map { $0 == 0 ? 1 : ($0 / Double(n)).squareRoot() }
        self.mean = mean
        self.spread = spread
        var x = features
        for row in 0..<n { for column in 0..<width { x[row * width + column] = (x[row * width + column] - mean[column]) / spread[column] } }

        let count = classes.count
        var targets = labels.flatMap { label in classes.map { $0 == label ? 1.0 : -1.0 } }
        let offsets = (0..<count).map { c in (0..<n).reduce(0.0) { $0 + targets[$1 * count + c] } / Double(n) }
        self.offsets = offsets
        for row in 0..<n { for c in 0..<count { targets[row * count + c] -= offsets[c] } }

        var transposed = [Double](repeating: 0, count: n * width)
        vDSP_mtransD(x, 1, &transposed, 1, vDSP_Length(width), vDSP_Length(n))
        var gram = [Double](repeating: 0, count: n * n)
        vDSP_mmulD(x, 1, transposed, 1, &gram, 1, vDSP_Length(n), vDSP_Length(n), vDSP_Length(width))
        // Choose the penalty by exact leave-one-out squared error, then keep the primal weights.
        var best: (error: Double, alpha: Double, dual: [Double])?
        let singleTake = Dictionary(grouping: labels) { $0 }.values.contains { $0.count == 1 }
        for alpha in singleTake ? [Self.defaultAlpha] : Self.alphas {
            var system = gram
            for i in 0..<n { system[i * n + i] += alpha }
            guard let inverse = Self.inverse(system, n) else { continue }
            var dual = [Double](repeating: 0, count: n * count)
            for i in 0..<n { for k in 0..<n { let v = inverse[i * n + k]; for c in 0..<count { dual[i * count + c] += v * targets[k * count + c] } } }
            var error = 0.0
            for i in 0..<n {
                // Hat diagonal of K (K + aI)^-1 is 1 - a * inverse_ii; the intercept adds 1/n.
                let leverage = 1 - alpha * inverse[i * n + i] + 1 / Double(n)
                for c in 0..<count {
                    let residual = alpha * dual[i * count + c]
                    error += pow(residual / (1 - leverage), 2)
                }
            }
            if best == nil || error < best!.error { best = (error, alpha, dual) }
        }
        guard let best else { return nil }
        alpha = best.alpha
        let dual = best.dual
        var weights = [Double](repeating: 0, count: width * count)
        vDSP_mmulD(transposed, 1, dual, 1, &weights, 1, vDSP_Length(width), vDSP_Length(count), vDSP_Length(n))
        self.weights = weights
    }

    /// One score per class in `classes`; higher is more likely.
    func scores(_ shape: Shape) -> [Double] {
        let features = Self.features([shape], dilations: dilations, biases: biases).values
        let count = classes.count
        var result = offsets
        for k in features.indices {
            let v = (features[k] - mean[k]) / spread[k]
            for c in 0..<count { result[c] += v * weights[k * count + c] }
        }
        return result
    }

    /// PPV features, row-major (shape by feature). Without `fixed` biases, they are fitted to these shapes.
    private static func features(_ shapes: [Shape], dilations: [Int],
                                 biases fixed: [Double]? = nil) -> (values: [Double], biases: [Double]) {
        let fitting = fixed == nil
        let n = shapes.count
        let steps = shapes[0].steps
        let channels = shapes[0].channels
        let perChannel = kernels.count * dilations.count * quantiles.count
        let width = channels * perChannel
        var result = [Double](repeating: 0, count: n * width)
        var found = fixed ?? [Double](repeating: 0, count: width)
        result.withUnsafeMutableBufferPointer { output in
            found.withUnsafeMutableBufferPointer { thresholdsOut in
                let output = output, thresholdsOut = thresholdsOut
                DispatchQueue.concurrentPerform(iterations: channels) { channel in
                    let series = shapes.map { shape in (0..<steps).map { shape[$0, channel] } }
                    var outputs = [Double](repeating: 0, count: n * steps)
                    var sorted = [Double](repeating: 0, count: n * steps)
                    for (k, kernel) in kernels.enumerated() {
                        for (d, dilation) in dilations.enumerated() {
                            let column = channel * perChannel + (k * dilations.count + d) * quantiles.count
                            let padded = (k + d) % 2 == 0
                            let low = padded ? 0 : 4 * dilation
                            let high = padded ? steps : steps - 4 * dilation
                            let length = high - low
                            for e in 0..<n {
                                let x = series[e]
                                for t in low..<high {
                                    var sum = 0.0
                                    for i in 0..<9 {
                                        let index = t + (i - 4) * dilation
                                        if index >= 0 && index < steps { sum += kernel[i] * x[index] }
                                    }
                                    outputs[e * length + t - low] = sum
                                }
                            }
                            if fitting {
                                let count = n * length
                                for i in 0..<count { sorted[i] = outputs[i] }
                                sorted.withUnsafeMutableBufferPointer { vDSP_vsortD($0.baseAddress!, vDSP_Length(count), 1) }
                                for (j, q) in quantiles.enumerated() {
                                    let position = q * Double(count - 1)
                                    let lower = Int(position)
                                    let upper = min(lower + 1, count - 1)
                                    thresholdsOut[column + j] = sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
                                }
                            }
                            for e in 0..<n {
                                for j in 0..<quantiles.count {
                                    let bias = thresholdsOut[column + j]
                                    var above = 0
                                    for t in 0..<length where outputs[e * length + t] > bias { above += 1 }
                                    output[e * width + column + j] = Double(above) / Double(length)
                                }
                            }
                        }
                    }
                }
            }
        }
        return (result, found)
    }

    /// Gauss-Jordan inverse of a symmetric positive definite matrix.
    private static func inverse(_ matrix: [Double], _ n: Int) -> [Double]? {
        var a = matrix
        var result = [Double](repeating: 0, count: n * n)
        for i in 0..<n { result[i * n + i] = 1 }
        for col in 0..<n {
            let pivot = a[col * n + col]
            guard pivot > 1e-12 else { return nil }
            for j in 0..<n { a[col * n + j] /= pivot; result[col * n + j] /= pivot }
            for row in 0..<n where row != col {
                let factor = a[row * n + col]
                if factor == 0 { continue }
                for j in 0..<n {
                    a[row * n + j] -= factor * a[col * n + j]
                    result[row * n + j] -= factor * result[col * n + j]
                }
            }
        }
        return result
    }
}
