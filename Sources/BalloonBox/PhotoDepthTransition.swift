import Foundation
import simd

/// Smooths inverse depth along the oriented photo. Zero marks a gap that stops propagation.
struct PhotoDepthTransition {
    let width: Int
    let height: Int
    let decay: Float
    let guidance: [SIMD3<Float>]

    init(width: Int, height: Int, radius: Float, guidance: [SIMD3<Float>]) {
        self.width = width
        self.height = height
        self.guidance = guidance
        decay = exp(-1 / radius)
    }

    static func guideColor(_ pixel: SIMD4<Float>) -> SIMD3<Float> {
        // The signed square root retains shadow detail while compressing HDR highlights.
        func compress(_ value: Float) -> Float {
            value < 0 ? -(-value).squareRoot() : value.squareRoot()
        }
        return SIMD3(compress(pixel.x), compress(pixel.y), compress(pixel.z))
    }

    func smooth(_ inverseDepth: [Float]) -> [Float] {
        let horizontal = filter(inverseDepth, lines: height, length: width, lineStep: width, stride: 1)
        return filter(horizontal, lines: width, length: height, lineStep: 1, stride: width)
    }

    private func filter(_ values: [Float], lines: Int, length: Int, lineStep: Int, stride: Int) -> [Float] {
        guard length > 1 else { return values }
        var result = values
        var links = [Float](repeating: 0, count: length)
        var forward = [Contribution](repeating: .init(), count: length)
        for line in 0..<lines {
            let start = line * lineStep
            for i in 1..<length {
                let current = start + i * stride
                let previous = current - stride
                let weight = values[current] > 0 && values[previous] > 0 ? conductance(from: previous, to: current) : 0
                links[i] = weight
                forward[i] = forward[i - 1].advanced(link: weight, difference: values[previous] - values[current])
            }
            var backward = Contribution()
            for i in (0..<(length - 1)).reversed() {
                let current = start + i * stride
                backward = backward.advanced(link: links[i + 1], difference: values[current + stride] - values[current])
                result[current] = values[current] + (forward[i].delta + backward.delta) / (1 + forward[i].weight + backward.weight)
            }
            let last = start + (length - 1) * stride
            result[last] += forward[length - 1].delta / (1 + forward[length - 1].weight)
        }
        return result
    }

    private func conductance(from previous: Int, to current: Int) -> Float {
        // Continuous, scene-independent RGB falloff in the compressed linear working space.
        // This tuning scale controls the filter, without classifying pixels as edges or surfaces.
        let colorFalloff: Float = 0.075
        let distance = simd_distance_squared(guidance[previous], guidance[current])
        return distance.isFinite ? decay * exp(-distance / (2 * colorFalloff * colorFalloff)) : 0
    }

    private struct Contribution {
        var weight: Float = 0
        var delta: Float = 0

        func advanced(link: Float, difference: Float) -> Self {
            let weight = link * (1 + self.weight)
            return Self(weight: weight, delta: link * delta + weight * difference)
        }
    }
}
