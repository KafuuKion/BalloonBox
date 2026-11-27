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
        let fieldPositions = lens.catsEye > 0 ? Array(-4...4) : [0]
        let diagonal = hypot(Double(width), Double(height))
        func fieldIndex(_ coordinate: Int, dimension: Int) -> Int {
            guard fieldPositions.count > 1 else { return 0 }
            return Int((4 * Double(2 * coordinate + 1 - dimension) / diagonal).rounded()) + 4
        }
        let horizontalField = (0..<width).map { fieldIndex($0, dimension: width) * boxRadii.count }
        let verticalField = (0..<height).map { fieldIndex($0, dimension: height) * fieldPositions.count * boxRadii.count }
        let pupils = fieldPositions.flatMap { y in
            fieldPositions.flatMap { x in
                let extent = previewPupilExtent(field: SIMD2(Float(x), Float(y)) / 4, catsEye: Float(lens.catsEye))
                return boxRadii.map { radius in
                    SIMD2(Int((Float(radius) * extent.x).rounded()), Int((Float(radius) * extent.y).rounded()))
                }
            }
        }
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
                let sourceY = min(height - 1, max(0, sy))
                let sourceRow = sourceY * width
                let rowField = verticalField[sourceY]
                for sx in (left - boxHalo)..<(right + boxHalo) {
                    let sourceX = min(width - 1, max(0, sx))
                    let index = sourceRow + sourceX
                    let signedRadius = radii[index]
                    guard signedRadius != 0, signedRadius != .min else { continue }
                    let pupil = pupils[rowField + horizontalField[sourceX] + abs(Int(signedRadius))]
                    let start = max(left, sx - pupil.x) - left
                    let end = min(right, sx + pupil.x + 1) - left
                    guard start < end else { continue }

                    var pixel = source[index]
                    if boost > 0, pixel.w > 0 {
                        let rgb = SIMD3(pixel.x, pixel.y, pixel.z) / pixel.w
                        pixel = SIMD4(CameraBokehPupil.boosted(rgb, amount: boost) * pixel.w, pixel.w)
                    }
                    let weight = reciprocalWidths[pupil.x]
                    let spread = PreviewCoverage(color: pixel * weight, weight: weight,
                                                 weightedRadius: weight * Float(pupil.y))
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

    private static func previewPupilExtent(field: SIMD2<Float>, catsEye: Float) -> SIMD2<Float> {
        let distance = hypot(field.x, field.y)
        guard distance > 0 else { return .one }
        let offset = CameraBokehPupil.catEyeOffset(amount: catsEye, fieldStrength: min(1, distance))
        let direction = SIMD2(abs(field.x), abs(field.y)) / distance
        // Project the intersection of the two clipped circular pupils onto the raster axes.
        let tangent = sqrt(1 - offset * offset)
        func extent(radial: Float, perpendicular: Float) -> Float {
            radial >= offset ? 1 - offset * radial : tangent * perpendicular
        }
        return SIMD2(extent(radial: direction.x, perpendicular: direction.y),
                     extent(radial: direction.y, perpendicular: direction.x))
    }

    private static func addPreviewColumn(_ sample: PreviewCoverage, at x: Int, row: Int, width: Int,
                                         height: Int, rowMask: Int, reciprocalWidths: [Float],
                                         to columnDeltas: inout [PreviewCoverage]) {
        let radius = min(reciprocalWidths.count - 1, max(0, Int((sample.weightedRadius / sample.weight).rounded())))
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
