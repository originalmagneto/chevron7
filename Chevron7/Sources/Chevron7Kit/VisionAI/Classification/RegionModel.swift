// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Accelerate
import Foundation

/// Tells security elements from everything else on a page by Apple's image feature
/// print of the region. One set of weights per kind and one for the background, a few
/// hundred kilobytes in all, learned on this Mac from pages the person reviewed in full.
/// Unlike the example vote it also learns from what the person left unmarked.
public struct RegionModel: Codable, Sendable, Equatable {
    /// Share of certainty from which a region is suggested. Chosen on the
    /// reviewed pages of 2026-12-29 and the same for every bank.
    public static let suggestionThreshold = 0.4

    /// Nil is the background.
    let kinds: [SecurityElement.Kind?]
    let mean: [Float]
    let scale: [Float]
    /// One row per kind, the constant last.
    let weights: [Float]
    /// Identifies the reviewed pages behind the weights.
    public let trainedOn: String

    /// The likeliest kind of a region with its probability; nil for the background.
    func bestKind(of vector: FeatureVector) -> (kind: SecurityElement.Kind, probability: Double)? {
        guard vector.values.count == mean.count else { return nil }
        let row = zip(vector.values, zip(mean, scale)).map { ($0 - $1.0) * $1.1 }
        let width = mean.count + 1
        let scores = kinds.indices.map { index -> Double in
            var sum = weights[index * width + mean.count]
            for column in row.indices { sum += weights[index * width + column] * row[column] }
            return Double(sum)
        }
        let top = scores.max() ?? 0
        let total = scores.reduce(0) { $0 + exp($1 - top) }
        let best = kinds.indices.filter { kinds[$0] != nil }.max { scores[$0] < scores[$1] }
        return best.map { (kinds[$0]!, exp(scores[$0] - top) / total) }
    }

    struct Sample: Sendable {
        var vector: [Float]
        var kind: SecurityElement.Kind?
    }

    /// Regularisation; the same value for every bank.
    static let inverseRegularisation = 0.03
    static let maximumIterations = 200

    /// Multinomial logistic regression over standardised feature prints, each kind
    /// weighing the same however often it occurs. Nil without any element or background.
    static func train(on samples: [Sample], trainedOn: String) -> RegionModel? {
        guard let width = samples.first?.vector.count, width > 0,
              samples.allSatisfy({ $0.vector.count == width }) else { return nil }
        let kinds: [SecurityElement.Kind?] = [nil] + SecurityElement.Kind.allCases.filter { kind in samples.contains { $0.kind == kind } }
        guard kinds.count > 1, samples.contains(where: { $0.kind == nil }) else { return nil }
        let count = samples.count, columns = width + 1, classes = kinds.count
        var mean = [Double](repeating: 0, count: width), variance = mean
        for sample in samples { for i in 0..<width { mean[i] += Double(sample.vector[i]) / Double(count) } }
        for sample in samples { for i in 0..<width { let d = Double(sample.vector[i]) - mean[i]; variance[i] += d * d / Double(count) } }
        let scale = variance.map { $0 > 1e-12 ? 1 / $0.squareRoot() : 0 }
        var x = [Double](repeating: 1, count: count * columns)
        for (row, sample) in samples.enumerated() {
            for i in 0..<width { x[row * columns + i] = (Double(sample.vector[i]) - mean[i]) * scale[i] }
        }
        let answers = samples.map { sample in kinds.firstIndex { $0 == sample.kind }! }
        var occurrences = [Double](repeating: 0, count: classes)
        for answer in answers { occurrences[answer] += 1 }
        let importance = answers.map { inverseRegularisation * Double(count) / (Double(classes) * occurrences[$0]) }

        func evaluate(_ w: [Double]) -> (value: Double, gradient: [Double]) {
            var scores = product(x, transposed(w, rows: classes, columns: columns), rows: count, inner: columns, columns: classes)
            var value = 0.0
            for row in 0..<count {
                let slice = row * classes
                let top = scores[slice..<(slice + classes)].max()!
                var total = 0.0
                for c in 0..<classes { scores[slice + c] = exp(scores[slice + c] - top); total += scores[slice + c] }
                value -= importance[row] * log(max(scores[slice + answers[row]] / total, 1e-300))
                for c in 0..<classes { scores[slice + c] = importance[row] * (scores[slice + c] / total - (c == answers[row] ? 1 : 0)) }
            }
            var gradient = product(transposed(scores, rows: count, columns: classes), x, rows: classes, inner: count, columns: columns)
            for c in 0..<classes { for i in 0..<width { let k = c * columns + i; value += 0.5 * w[k] * w[k]; gradient[k] += w[k] } }
            return (value, gradient)
        }
        let w = minimise([Double](repeating: 0, count: classes * columns), iterations: maximumIterations, evaluate)
        return RegionModel(kinds: kinds, mean: mean.map(Float.init), scale: scale.map(Float.init),
                           weights: w.map(Float.init), trainedOn: trainedOn)
    }

    private static func transposed(_ matrix: [Double], rows: Int, columns: Int) -> [Double] {
        var result = [Double](repeating: 0, count: matrix.count)
        vDSP_mtransD(matrix, 1, &result, 1, vDSP_Length(columns), vDSP_Length(rows))
        return result
    }

    private static func product(_ a: [Double], _ b: [Double], rows: Int, inner: Int, columns: Int) -> [Double] {
        var result = [Double](repeating: 0, count: rows * columns)
        vDSP_mmulD(a, 1, b, 1, &result, 1, vDSP_Length(rows), vDSP_Length(columns), vDSP_Length(inner))
        return result
    }

    /// L-BFGS with a halving line search; the function is convex.
    static func minimise(_ start: [Double], iterations: Int,
                         _ evaluate: ([Double]) -> (value: Double, gradient: [Double])) -> [Double] {
        func dot(_ a: [Double], _ b: [Double]) -> Double { vDSP.dot(a, b) }
        var point = start, current = evaluate(start)
        var steps: [(s: [Double], y: [Double], rho: Double)] = []
        for _ in 0..<iterations {
            guard (current.gradient.map(abs).max() ?? 0) > 1e-4 else { break }
            var direction = current.gradient
            var alphas: [Double] = []
            for step in steps.reversed() {
                let alpha = step.rho * dot(step.s, direction)
                alphas.append(alpha)
                direction = vDSP.add(direction, vDSP.multiply(-alpha, step.y))
            }
            if let last = steps.last { direction = vDSP.multiply(1 / (last.rho * dot(last.y, last.y)), direction) }
            else { direction = vDSP.multiply(1 / max(1, dot(direction, direction).squareRoot()), direction) }
            for (step, alpha) in zip(steps, alphas.reversed()) {
                direction = vDSP.add(direction, vDSP.multiply(alpha - step.rho * dot(step.y, direction), step.s))
            }
            let slope = dot(direction, current.gradient)
            guard slope > 0 else { break }
            var length = 1.0, next = point, result = current
            repeat {
                next = vDSP.add(point, vDSP.multiply(-length, direction))
                result = evaluate(next)
                length /= 2
            } while result.value > current.value - 1e-4 * 2 * length * slope && length > 1e-10
            guard result.value < current.value else { break }
            let s = vDSP.subtract(next, point), y = vDSP.subtract(result.gradient, current.gradient), sy = dot(s, y)
            if sy > 1e-12 { steps.append((s, y, 1 / sy)); if steps.count > 10 { steps.removeFirst() } }
            point = next; current = result
        }
        return point
    }
}
