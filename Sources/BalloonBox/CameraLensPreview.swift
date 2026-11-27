import Foundation

extension CameraLensRender {
    private struct PreviewCoverage {
        var color = SIMD4<Float>.zero
        var weight: Float = 0
        var weightedRadius: Float = 0

        mutating func add(_ sample: Self) {
            color += sample.color
            weight += sample.weight
            weightedRadius += sample.weightedRadius
        }

        mutating func subtract(_ sample: Self) {
            color -= sample.color
            weight -= sample.weight
            weightedRadius -= sample.weightedRadius
        }

        func scaled(by scale: Float) -> Self {
            Self(color: color * scale, weight: weight * scale)
        }
    }

    /// Approximate the pupil with two separable box spreads in scene-linear space.
    /// Keep near and far coverage separate through both passes and composite near last.
    static func approximateBokeh(_ source: [SIMD4<Float>], radii: [Int8], halo: Int, width: Int, height: Int,
                                  lens: CameraLensSettings, cancelled: () -> Bool) -> [SIMD4<Float>]? {
        guard !cancelled() else { return nil }
        guard halo > 0 else { return source }

        // Match the per-axis variance of a circular pupil at larger radii.
        let boxRadii = (0...halo).map { max(1, ($0 * 7 + 4) / 8) }
        let boxHalo = boxRadii[halo]
        let minimumCoverage: Float = 1e-5
        let reciprocalWidths = (0...boxHalo).map { 1 / Float(2 * $0 + 1) }
        let boost = Float(lens.highlightBoost)
        let tileWidth = 128
        let rowCapacity = 1 << (Int.bitWidth - (2 * boxHalo + 1).leadingZeroBitCount)
        let rowMask = rowCapacity - 1
        var output = source

        // A source row changes only deltas within its pupil radius. Emit a row as soon
        // as the remaining sources cannot reach it, then reuse its slot in the ring.
        for left in Swift.stride(from: 0, to: width, by: tileWidth) {
            let right = min(width, left + tileWidth)
            let columns = right - left
            var nearRow = [PreviewCoverage](repeating: .init(), count: columns + 1)
            var farRow = nearRow
            var near = [PreviewCoverage](repeating: .init(), count: columns * rowCapacity)
            var far = near
            var foreground = [PreviewCoverage](repeating: .init(), count: columns)
            var background = foreground

            for sy in -boxHalo..<(height + boxHalo) {
                if cancelled() { return nil }
                for x in nearRow.indices {
                    nearRow[x] = .init()
                    farRow[x] = .init()
                }
                let sourceRow = min(height - 1, max(0, sy)) * width
                for sx in (left - boxHalo)..<(right + boxHalo) {
                    let index = sourceRow + min(width - 1, max(0, sx))
                    let signedRadius = radii[index]
                    guard signedRadius != 0, signedRadius != .min else { continue }
                    let radius = boxRadii[abs(Int(signedRadius))]
                    let start = max(left, sx - radius) - left
                    let end = min(right, sx + radius + 1) - left
                    guard start < end else { continue }

                    var pixel = source[index]
                    if boost > 0, pixel.w > 0 {
                        let rgb = SIMD3(pixel.x, pixel.y, pixel.z) / pixel.w
                        pixel = SIMD4(CameraBokehPupil.boosted(rgb, amount: boost) * pixel.w, pixel.w)
                    }
                    let weight = reciprocalWidths[radius]
                    let spread = PreviewCoverage(color: pixel * weight, weight: weight,
                                                 weightedRadius: weight * Float(radius))
                    if signedRadius > 0 {
                        nearRow[start].add(spread)
                        nearRow[end].subtract(spread)
                    } else {
                        farRow[start].add(spread)
                        farRow[end].subtract(spread)
                    }
                }

                // Spread each horizontal mixture vertically using its coverage-weighted radius.
                var nearCoverage = PreviewCoverage()
                var farCoverage = PreviewCoverage()
                for x in 0..<columns {
                    nearCoverage.add(nearRow[x])
                    farCoverage.add(farRow[x])
                    if nearCoverage.weight > minimumCoverage {
                        addPreviewColumn(nearCoverage, at: x, row: sy, width: columns,
                                         height: height, rowMask: rowMask, reciprocalWidths: reciprocalWidths,
                                         to: &near)
                    }
                    if farCoverage.weight > minimumCoverage {
                        addPreviewColumn(farCoverage, at: x, row: sy, width: columns,
                                         height: height, rowMask: rowMask, reciprocalWidths: reciprocalWidths,
                                         to: &far)
                    }
                }

                let y = sy - boxHalo
                guard y >= 0 else { continue }
                let deltaRow = (y & rowMask) * columns
                for x in 0..<columns {
                    let cursor = deltaRow + x
                    foreground[x].add(near[cursor])
                    background[x].add(far[cursor])
                    near[cursor] = .init()
                    far[cursor] = .init()

                    let index = y * width + left + x
                    let radius = radii[index]
                    let nearSample = foreground[x]
                    // A sharp surface can still be covered by a blurred foreground.
                    guard radius != .min, radius != 0 || nearSample.weight > minimumCoverage else { continue }
                    let farSample = background[x]
                    let hasBackground = radius != 0 && farSample.weight > minimumCoverage
                    let baseColor = hasBackground ? farSample.color / farSample.weight : source[index]
                    if nearSample.weight > minimumCoverage {
                        let nearColor = nearSample.color / nearSample.weight
                        let coverage = radius > 0 && !hasBackground ? 1 : min(1, nearSample.weight)
                        output[index] = nearColor * coverage + baseColor * (1 - coverage)
                    } else {
                        output[index] = baseColor
                    }
                }
            }
        }
        return output
    }

    private static func addPreviewColumn(_ sample: PreviewCoverage, at x: Int, row: Int, width: Int,
                                         height: Int, rowMask: Int, reciprocalWidths: [Float],
                                         to columnDeltas: inout [PreviewCoverage]) {
        let radius = min(reciprocalWidths.count - 1, max(1, Int((sample.weightedRadius / sample.weight).rounded())))
        let start = max(0, row - radius)
        let end = row + radius + 1
        guard start < end, start < height else { return }
        let spread = sample.scaled(by: reciprocalWidths[radius])
        columnDeltas[(start & rowMask) * width + x].add(spread)
        if end < height {
            columnDeltas[(end & rowMask) * width + x].subtract(spread)
        }
    }
}
