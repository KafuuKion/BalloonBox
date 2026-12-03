import Foundation

extension CameraLensRender {
    private struct PreviewPupilAxis {
        let spans: [(offsets: Range<Int>, weight: Float)]

        init(radius: Int, feather: Float, rimStrength: Float) {
            let inner = Int((Float(radius) * (1 - feather)).rounded())
            var layers = [(offsets: -radius..<(radius + 1), weight: Float(1))]
            if inner < radius {
                layers.append((-inner..<(inner + 1), 1))
            } else if radius > 0, feather > 0 {
                // Retain the fraction of the first feathered step before the
                // rounded inner pupil reaches the next pixel.
                let weight = min(1, 2 * Float(radius) * feather)
                layers.append(((1 - radius)..<radius, weight))
            }
            if radius > 0, rimStrength > 0 {
                let centre = CameraBokehPupil.rimCentre
                let halfWidth = CameraBokehPupil.rimHalfWidth / 2
                let extent = Float(radius) + 0.5
                let lower = (centre - halfWidth) * extent
                let upper = (centre + halfWidth) * extent
                let first = max(1, Int(lower.rounded(.up)))
                let last = min(radius, Int(upper.rounded(.down)))
                let height = rimStrength * (inner < radius ? 2 : 1)
                if first <= last {
                    // The projected annulus gives a narrow highlight two bright shoulders.
                    layers.append((-last..<(1 - first), height))
                    layers.append((first..<(last + 1), height))
                } else {
                    // A subpixel shoulder can fall between sample centers. Deposit its
                    // overlap into the neighboring bins so it still affects small pupils.
                    for offset in max(1, last)...min(radius, first) {
                        let center = Float(offset)
                        let overlap = min(upper, center + 0.5) - max(lower, center - 0.5)
                        if overlap > 0 {
                            layers.append((-offset..<(1 - offset), height * overlap))
                            layers.append((offset..<(offset + 1), height * overlap))
                        }
                    }
                }
            }
            let energy = layers.reduce(0 as Float) { $0 + Float($1.offsets.count) * $1.weight }
            spans = layers.map { ($0.offsets, $0.weight / energy) }
        }
    }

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

        // Blade orientation and the off-axis tilt both need the two-dimensional
        // pupil; independent horizontal and vertical spreads lose their direction.
        if lens.bladeCount >= 3 || lens.rotationRadians != 0 {
            return scatterPreviewPupil(source, radii: radii, halo: halo, width: width, height: height,
                                       lens: lens, cancelled: cancelled)
        }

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
        let feather = CameraBokehPupil.featherWidth(softness: Float(lens.softness))
        let rimStrength = previewRimStrength(amount: Float(lens.rim), feather: feather)
        let axisProfiles = (0...boxHalo).map { PreviewPupilAxis(radius: $0, feather: feather, rimStrength: rimStrength) }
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
                    guard sx + pupil.x >= left, sx - pupil.x < right else { continue }

                    var pixel = source[index]
                    if boost > 0, pixel.w > 0 {
                        let rgb = SIMD3(pixel.x, pixel.y, pixel.z) / pixel.w
                        pixel = SIMD4(CameraBokehPupil.boosted(rgb, amount: boost) * pixel.w, pixel.w)
                    }
                    if signedRadius > 0 {
                        addPreviewRow(pixel, at: sx, verticalRadius: pupil.y, left: left, right: right,
                                      profile: axisProfiles[pupil.x], to: &nearRow)
                    } else {
                        addPreviewRow(pixel, at: sx, verticalRadius: pupil.y, left: left, right: right,
                                      profile: axisProfiles[pupil.x], to: &farRow)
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
                                         height: height, rowMask: rowMask, profiles: axisProfiles,
                                         to: &near)
                    }
                    if farCoverage.weight > minimumCoverage {
                        addPreviewColumn(farCoverage, at: x, row: sy, width: columns,
                                         height: height, rowMask: rowMask, profiles: axisProfiles,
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
                    var baseColor = hasBackground ? farSample.color / farSample.weight : source[index]
                    if nearSample.weight > minimumCoverage {
                        let nearColor = nearSample.color / nearSample.weight
                        if radius > 0, !hasBackground, nearSample.weight < 1 - minimumCoverage {
                            baseColor = sharpBackdrop(left + x, y, Int(radius), width, height, radii, source) ?? nearColor
                        }
                        let coverage = min(1, nearSample.weight)
                        output[index] = nearColor * coverage + baseColor * (1 - coverage)
                    } else {
                        output[index] = baseColor
                    }
                }
            }
        }
        return output
    }

    /// `approximateBokeh`'s tables for the GPU (BX-41): the box extents per field cell and radius, each source column's
    /// and row's field offset into them, and every axis profile as dense weights over offsets -boxHalo...boxHalo.
    struct ApproximatePlan {
        let boxHalo: Int
        let pupils: [SIMD2<Int32>]
        let horizontalField: [Int32]
        let verticalField: [Int32]
        let profiles: [Float]
    }

    static func approximatePlan(halo: Int, width: Int, height: Int, lens: CameraLensSettings) -> ApproximatePlan {
        // The same values as `approximateBokeh`.
        let boxRadii = (0...halo).map { max(1, ($0 * 7 + 4) / 8) }
        let boxHalo = boxRadii[halo]
        let fieldPositions = lens.catsEye > 0 ? Array(-4...4) : [0]
        let diagonal = hypot(Double(width), Double(height))
        func fieldIndex(_ coordinate: Int, dimension: Int) -> Int {
            guard fieldPositions.count > 1 else { return 0 }
            return Int((4 * Double(2 * coordinate + 1 - dimension) / diagonal).rounded()) + 4
        }
        let horizontalField = (0..<width).map { Int32(fieldIndex($0, dimension: width) * boxRadii.count) }
        let verticalField = (0..<height).map { Int32(fieldIndex($0, dimension: height) * fieldPositions.count * boxRadii.count) }
        let pupils = fieldPositions.flatMap { y in
            fieldPositions.flatMap { x in
                let extent = previewPupilExtent(field: SIMD2(Float(x), Float(y)) / 4, catsEye: Float(lens.catsEye))
                return boxRadii.map { radius in
                    SIMD2(Int32((Float(radius) * extent.x).rounded()), Int32((Float(radius) * extent.y).rounded()))
                }
            }
        }
        let feather = CameraBokehPupil.featherWidth(softness: Float(lens.softness))
        let rimStrength = previewRimStrength(amount: Float(lens.rim), feather: feather)
        let columns = 2 * boxHalo + 1
        var profiles = [Float](repeating: 0, count: (boxHalo + 1) * columns)
        for radius in 0...boxHalo {
            for (offsets, weight) in PreviewPupilAxis(radius: radius, feather: feather, rimStrength: rimStrength).spans {
                for offset in offsets where (-boxHalo...boxHalo).contains(offset) {
                    profiles[radius * columns + offset + boxHalo] += weight
                }
            }
        }
        return ApproximatePlan(boxHalo: boxHalo, pupils: pupils, horizontalField: horizontalField,
                               verticalField: verticalField, profiles: profiles)
    }

    private static func previewRimStrength(amount: Float, feather: Float) -> Float {
        guard amount > 0 else { return 0 }
        // Integrate the full circular pupil across one axis to estimate shoulder contrast.
        // Sampling the peak of the 2D ring directly would exaggerate a line's bright edges.
        func projectedWeight(at x: Float, amount: Float) -> Float {
            (0..<32).reduce(0) { sum, index in
                let radius = hypot(x, (Float(index) + 0.5) / 32)
                guard radius < 1 else { return sum }
                return sum + CameraBokehPupil.feathered(CameraBokehPupil.rimWeight(at: radius, amount: amount),
                                                      at: radius, width: feather)
            }
        }
        let centre = CameraBokehPupil.rimCentre
        let plain = projectedWeight(at: centre, amount: 0) / projectedWeight(at: 0, amount: 0)
        let ring = projectedWeight(at: centre, amount: amount) / projectedWeight(at: 0, amount: amount)
        return max(0, ring - plain)
    }

    private static func addPreviewRow(_ pixel: SIMD4<Float>, at x: Int, verticalRadius: Int, left: Int, right: Int,
                                      profile: PreviewPupilAxis, to deltas: inout [PreviewCoverage]) {
        for (offsets, weight) in profile.spans {
            let start = max(left, x + offsets.lowerBound) - left
            let end = min(right, x + offsets.upperBound) - left
            guard start < end else { continue }
            let spread = PreviewCoverage(color: pixel * weight, weight: weight,
                                         weightedRadius: weight * Float(verticalRadius))
            deltas[start].add(spread)
            deltas[end].subtract(spread)
        }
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
                                         height: Int, rowMask: Int, profiles: [PreviewPupilAxis],
                                         to columnDeltas: inout [PreviewCoverage]) {
        let radius = min(profiles.count - 1, max(0, Int((sample.weightedRadius / sample.weight).rounded())))
        for (offsets, weight) in profiles[radius].spans {
            let start = max(0, row + offsets.lowerBound)
            let end = row + offsets.upperBound
            guard start < end, start < height else { continue }
            let spread = sample.scaled(by: weight)
            columnDeltas[(start & rowMask) * width + x].add(spread)
            if end < height {
                columnDeltas[(end & rowMask) * width + x].subtract(spread)
            }
        }
    }
}
