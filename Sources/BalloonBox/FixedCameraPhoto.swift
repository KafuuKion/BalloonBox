import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PhotoCheckError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

struct ScreenDepth: Sendable {
    let width: Int
    let height: Int
    private(set) var values: [Float]
    let accuracy: AVDepthData.Accuracy
    let intrinsics: PhotoIntrinsics?

    init(_ depth: AVDepthData) throws {
        let type = kCVPixelFormatType_DepthFloat32
        guard depth.availableDepthDataTypes.contains(type) else {
            throw PhotoCheckError("Float32 depth conversion is unavailable")
        }
        let buffer = depth.converting(toDepthDataType: type).depthDataMap
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        self.width = width
        self.height = height
        accuracy = depth.depthDataAccuracy
        intrinsics = depth.cameraCalibrationData.flatMap { Self.photoIntrinsics($0, width: width, height: height) }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw PhotoCheckError("Cannot lock the depth pixel buffer")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw PhotoCheckError("Missing depth pixels") }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var packed = [Float]()
        packed.reserveCapacity(width * height)
        for row in 0..<height {
            let start = base.advanced(by: row * stride).assumingMemoryBound(to: Float.self)
            packed.append(contentsOf: UnsafeBufferPointer(start: start, count: width))
        }
        // AVDepthData can convert an invalid zero disparity into a finite distance near 10 km.
        // Retain its conversion for valid samples and restore the holes from the oriented source map.
        let sourceType = depth.depthDataType
        if sourceType == kCVPixelFormatType_DisparityFloat16 || sourceType == kCVPixelFormatType_DisparityFloat32 {
            let disparities = depth.depthDataMap
            guard CVPixelBufferGetWidth(disparities) == width, CVPixelBufferGetHeight(disparities) == height,
                  CVPixelBufferLockBaseAddress(disparities, .readOnly) == kCVReturnSuccess else {
                throw PhotoCheckError("无法读取原始视差图。")
            }
            defer { CVPixelBufferUnlockBaseAddress(disparities, .readOnly) }
            guard let source = CVPixelBufferGetBaseAddress(disparities) else { throw PhotoCheckError("缺少原始视差数据。") }
            let sourceStride = CVPixelBufferGetBytesPerRow(disparities)
            func preserveUnknowns<T: BinaryFloatingPoint>(_ type: T.Type) {
                for row in 0..<height {
                    let samples = source.advanced(by: row * sourceStride).assumingMemoryBound(to: type)
                    for column in 0..<width where !samples[column].isFinite || samples[column] <= 0 {
                        packed[row * width + column] = .infinity
                    }
                }
            }
            if sourceType == kCVPixelFormatType_DisparityFloat16 { preserveUnknowns(Float16.self) }
            else { preserveUnknowns(Float.self) }
        }
        values = packed
    }

    private init(width: Int, height: Int, values: [Float], accuracy: AVDepthData.Accuracy) {
        self.width = width
        self.height = height
        self.values = values
        self.accuracy = accuracy
        intrinsics = nil
    }

    /// The same samples without the camera calibration.
    fileprivate var uncalibrated: Self { Self(width: width, height: height, values: values, accuracy: accuracy) }

    fileprivate func croppedFromOriginal(width originalWidth: Int, height originalHeight: Int, pixels: CGRect) -> Self? {
        // BalloonBox's saved depth used the original color's pixel grid. An external
        // attachment with different dimensions cannot establish the original sample positions.
        guard width == originalWidth, height == originalHeight else { return nil }
        let left = Int(pixels.minX), top = Int(pixels.minY), cropWidth = Int(pixels.width), cropHeight = Int(pixels.height)
        var cropped: [Float] = []
        cropped.reserveCapacity(cropWidth * cropHeight)
        for y in top..<(top + cropHeight) {
            let start = y * width + left
            cropped.append(contentsOf: values[start..<(start + cropWidth)])
        }
        return Self(width: cropWidth, height: cropHeight, values: cropped, accuracy: accuracy)
    }

    private static func photoIntrinsics(
        _ calibration: AVCameraCalibrationData, width: Int, height: Int
    ) -> PhotoIntrinsics? {
        let dimensions = calibration.intrinsicMatrixReferenceDimensions
        let size = SIMD2(Float(dimensions.width), Float(dimensions.height))
        let matrix = calibration.intrinsicMatrix
        let focal = SIMD2(matrix.columns.0.x, matrix.columns.1.y)
        let center = SIMD2(matrix.columns.2.x, matrix.columns.2.y)
        guard size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0,
              focal.x.isFinite, focal.y.isFinite, focal.x > 0, focal.y > 0,
              center.x.isFinite, center.y.isFinite else { return nil }

        let mapWidth = Float(width)
        let mapHeight = Float(height)
        if abs(size.x / size.y * mapHeight - mapWidth) <= 1 {
            return PhotoIntrinsics(focal: focal / size, center: center / size)
        }
        if abs(size.y / size.x * mapHeight - mapWidth) <= 1 {
            // Encoded portrait pixels can retain landscape camera calibration.
            // Either quarter turn swaps focal axes. The center offset needs a known direction.
            let orientedFocal = SIMD2(focal.y / size.y, focal.x / size.x)
            return PhotoIntrinsics(focal: orientedFocal, center: SIMD2(repeating: 0.5))
        }
        return nil
    }

    func value(x: Int, y: Int, colorWidth: Int, colorHeight: Int) -> Float? {
        guard let cell = sampleCoordinate(x: x, y: y, colorWidth: colorWidth, colorHeight: colorHeight) else { return nil }
        let sample = values[cell.y * width + cell.x]
        return sample.isFinite && sample > 0 ? sample : nil
    }

    func sampleCoordinate(x: Int, y: Int, colorWidth: Int, colorHeight: Int) -> SIMD2<Int>? {
        guard x >= 0, y >= 0, x < colorWidth, y < colorHeight else { return nil }
        // Nearest center sampling keeps the foreground/background discontinuity sharp.
        let column = (2 * x + 1) * width / (2 * colorWidth)
        let row = (2 * y + 1) * height / (2 * colorHeight)
        return SIMD2(column, row)
    }

    func sampleCenter(at point: SIMD2<Float>, colorWidth: Int, colorHeight: Int) -> SIMD2<Float>? {
        guard colorWidth > 0, colorHeight > 0, (0..<1).contains(point.x), (0..<1).contains(point.y),
              let cell = sampleCoordinate(x: Int(Double(point.x) * Double(colorWidth)),
                                          y: Int(Double(point.y) * Double(colorHeight)),
                                          colorWidth: colorWidth, colorHeight: colorHeight) else { return nil }
        return (SIMD2<Float>(cell) + 0.5) / SIMD2(Float(width), Float(height))
    }

    mutating func replaceSample(at index: Int, with value: Float) { values[index] = value }
}

/// Subpixel reconstruction of the depth test, without averaging foreground and background distances.
struct PhotoOcclusionSampling: Sendable {
    static let offsets: [SIMD2<Double>] = [[0.25, 0.25], [0.75, 0.25], [0.25, 0.75], [0.75, 0.75]]

    private static func depthNoise(at depth: Float) -> Float {
        // Native disparity can be stored in half-float samples.
        depth * 8 * Float(Float16.ulpOfOne)
    }

    /// Records only depth jumps stronger than the measured continuation on either side.
    struct EdgeFlags: Sendable {
        let direct: [UInt8]
        let support: [UInt8]
        let continuous: [Bool]

        init(_ map: ScreenDepth) {
            var marks = [UInt8](repeating: 0, count: map.values.count)
            var neighbors = marks
            for axis in 0..<2 {
                let along = axis == 0 ? map.width : map.height
                let across = axis == 0 ? map.height : map.width
                let stride = axis == 0 ? 1 : map.width
                let rowStride = axis == 0 ? map.width : 1
                guard along >= 6 else { continue }
                for row in 0..<across {
                    for column in 2..<(along - 3) {
                        let index = row * rowStride + column * stride
                        let a = map.values[index], b = map.values[index + stride]
                        let aOuter = map.values[index - 2 * stride], bOuter = map.values[index + 3 * stride]
                        guard a.isFinite, a > 0, b.isFinite, b > 0,
                              aOuter.isFinite, aOuter > 0, bOuter.isFinite, bOuter > 0 else { continue }
                        // The camera may store half-float disparity. Require separation above its
                        // local quantization noise before following a color edge.
                        let quantization = PhotoOcclusionSampling.depthNoise(at: min(a, b))
                        let continuation = 2 * max(abs(a - aOuter), abs(b - bOuter))
                        guard abs(a - b) > max(quantization, continuation) else { continue }
                        for offset in -2...1 {
                            let center = index - offset * stride
                            let flag = UInt8(1 << (axis * 4 + offset + 2))
                            marks[center] |= flag
                            neighbors[center] |= flag
                            if row > 0 { neighbors[center - rowStride] |= flag }
                            if row + 1 < across { neighbors[center + rowStride] |= flag }
                        }
                    }
                }
            }
            direct = marks
            support = neighbors
            var sheets = [Bool](repeating: false, count: marks.count)

            // Certify continuation on both sides of each fitted cell. An isolated
            // extremum (for example a cable or a narrow opening) keeps discrete depth.
            func continues(_ p: Float, _ a: Float, _ b: Float, _ q: Float) -> Bool {
                p.isFinite && q.isFinite && p > 0 && q > 0 &&
                    (p <= a && a <= b && b <= q || p >= a && a >= b && b >= q)
            }
            if map.width >= 4, map.height >= 4 {
                let w = map.width
                let samples = map.values
                for y in 1..<(map.height - 2) {
                    for x in 1..<(w - 2) {
                        let i = y * w + x
                        guard neighbors[i] == 0, neighbors[i + 1] == 0,
                              neighbors[i + w] == 0, neighbors[i + w + 1] == 0 else { continue }
                        let a = samples[i], b = samples[i + 1], c = samples[i + w], d = samples[i + w + 1]
                        guard !(a == b && a == c && a == d),
                              continues(samples[i - 1], a, b, samples[i + 2]),
                              continues(samples[i + w - 1], c, d, samples[i + w + 2]),
                              continues(samples[i - w], a, c, samples[i + 2 * w]),
                              continues(samples[i + 1 - w], b, d, samples[i + 1 + 2 * w]) else { continue }
                        sheets[i] = true
                    }
                }
            }
            continuous = sheets
        }
    }

    private let map: ScreenDepth
    private let scale: Float
    private let edges: EdgeFlags
    private let mapPerPixel: SIMD2<Double>
    private let hasCoincidentSamples: Bool
    private struct Footprint: Sendable {
        let center: Int
        let cells: ClosedRange<Int>
    }
    private let columns: [Footprint]
    private let rows: [Footprint]

    static func supports(map: ScreenDepth, width: Int, height: Int) -> Bool {
        // The subpixel footprint remains local while one output pixel spans at most
        // two source cells per axis.
        width >= (map.width + 1) / 2 && height >= (map.height + 1) / 2
    }

    init?(map: ScreenDepth?, scale: Float?, width: Int, height: Int, edges: EdgeFlags?) {
        guard let map, let scale, scale.isFinite, scale > 0,
              Self.supports(map: map, width: width, height: height) else { return nil }
        self.map = map
        self.scale = scale
        self.edges = edges ?? EdgeFlags(map)
        hasCoincidentSamples = map.width == width && map.height == height
        mapPerPixel = SIMD2(Double(map.width) / Double(width), Double(map.height) / Double(height))
        columns = Self.footprints(outputSize: width, mapSize: map.width)
        rows = Self.footprints(outputSize: height, mapSize: map.height)
    }

    private static func footprints(outputSize: Int, mapSize: Int) -> [Footprint] {
        let ratio = Double(mapSize) / Double(outputSize)
        // On a supported lattice the four taps use at most three neighboring depth cells per axis.
        return (0..<outputSize).map { index in
            let first = Int(floor((Double(index) + 0.25) * ratio - 0.5))
            let last = Int(floor((Double(index) + 0.75) * ratio - 0.5)) + 1
            let center = Int((Double(index) + 0.5) * ratio)
            return Footprint(center: center, cells: max(0, first)...min(mapSize - 1, last))
        }
    }

    func depthRange(x: Int, y: Int) -> ClosedRange<Float> {
        let columns = columns[x].cells
        var near = Float.infinity, far = Float.zero
        for row in rows[y].cells {
            for column in columns {
                let value = map.values[row * map.width + column]
                if value.isFinite, value > 0 {
                    near = min(near, value)
                    far = max(far, value)
                }
            }
        }
        if !near.isFinite { return 0...0 }
        return (near * scale)...(far * scale)
    }

    struct Guide: Sendable {
        let nearDepth: Float
        let farDepth: Float
        let nearColor: SIMD4<Float>
        let farColor: SIMD4<Float>
        let nearCoverage: Float

        var farCoverage: Float { 1 - nearCoverage }
    }

    private static let continuousFlag: UInt16 = 1 << 8

    func flags(x: Int, y: Int) -> UInt16 {
        let flags = edgeFlags(x: x, y: y)
        guard flags == 0, mapPerPixel.x < 1, mapPerPixel.y < 1 else { return UInt16(flags) }
        let columns = columns[x].cells
        for row in rows[y].cells.dropLast() {
            for column in columns.dropLast() where edges.continuous[row * map.width + column] {
                return Self.continuousFlag
            }
        }
        return 0
    }

    private func edgeFlags(x: Int, y: Int) -> UInt8 {
        let center = rows[y].center * map.width + columns[x].center
        // At coincident pixel centers, only a step touching that sample can
        // split its coverage. The middle two bits encode offsets -1 and 0 on each axis.
        return hasCoincidentSamples ? edges.direct[center] & 0b0110_0110 : edges.support[center]
    }

    private struct GuideFit {
        let axis: Int
        let sourceIndex: Int
        let guide: Guide
    }

    func guide(x: Int, y: Int, color: LinearPhotoImage, flags: UInt16) -> Guide? {
        guard flags != Self.continuousFlag else { return nil }
        let flags = UInt8(flags)
        if hasCoincidentSamples {
            // Color can resolve mixed coverage at a measured break even when the
            // depth and image share a lattice. Retain the sample on either side.
            guard let guide = fitGuide(x: x, y: y, color: color, flags: flags)?.guide,
                  guide.nearCoverage > 0, guide.farCoverage > 0 else { return nil }
            return guide
        }
        guard let fit = fitGuide(x: x, y: y, color: color, flags: flags) else {
            return fitGuide(x: x, y: y, color: color, flags: flags, allowLayerVariation: true)?.guide
                ?? depthContourGuide(x: x, y: y, plate: color[y * color.width + x])
        }
        if mapPerPixel.x < 1, mapPerPixel.y < 1,
           0 < fit.guide.nearCoverage, 0 < fit.guide.farCoverage,
           let measured = map.value(x: x, y: y, colorWidth: color.width, colorHeight: color.height) {
            // Keep the local measured near surface when a supported pair includes it.
            if fit.guide.nearDepth > (measured + Self.depthNoise(at: measured)) * scale {
                if let supported = fitGuide(x: x, y: y, color: color, flags: flags,
                                            allowLayerVariation: true, measuredNear: measured)?.guide,
                   supported.farDepth >= fit.guide.nearDepth {
                    return supported
                }
                // When every local tap sees the measured near surface, keep it even
                // if the color fit found the same edge from farther source cells.
                // An unknown tap returns the fitted depth and cannot confirm this.
                let point = SIMD2(Double(x), Double(y))
                if Self.offsets.allSatisfy({
                    depth(at: point + $0, fallback: fit.guide.nearDepth, interpolateContinuous: false) < fit.guide.nearDepth
                }) {
                    return Guide(nearDepth: measured * scale, farDepth: fit.guide.farDepth,
                                 nearColor: fit.guide.nearColor, farColor: fit.guide.farColor,
                                 nearCoverage: fit.guide.nearCoverage)
                }
            }
            if measured * scale > fit.guide.farDepth, let far = continuedFarDepth(at: fit, x: x, y: y) {
                return Guide(nearDepth: fit.guide.nearDepth, farDepth: far,
                             nearColor: fit.guide.nearColor, farColor: fit.guide.farColor,
                             nearCoverage: fit.guide.nearCoverage)
            }
        }
        guard flags & 0x0F != 0, flags & 0xF0 != 0,
              fit.guide.nearCoverage > 0, fit.guide.farCoverage > 0 else { return fit.guide }

        // Crossed candidates can pick a shallower far limit for a single output pixel.
        // Restore the common measured edge only if the intervening photo color supports it.
        let center = SIMD2(x, y)
        let plate = color[y * color.width + x]
        for axis in 0..<2 {
            var step = SIMD2<Int>.zero
            step[axis] = 1
            let before = center &- step, after = center &+ step
            guard before.x >= 0, before.y >= 0, after.x < color.width, after.y < color.height,
                  let previous = fitGuide(x: before.x, y: before.y, color: color, flags: edgeFlags(x: before.x, y: before.y)),
                  let next = fitGuide(x: after.x, y: after.y, color: color, flags: edgeFlags(x: after.x, y: after.y)),
                  next.axis == previous.axis,
                  0 < previous.guide.nearCoverage, previous.guide.nearCoverage < 1,
                  0 < next.guide.nearCoverage, next.guide.nearCoverage < 1 else { continue }
            let farDepth: Float
            if previous.axis == axis, next.sourceIndex == previous.sourceIndex,
               previous.guide.nearDepth == fit.guide.nearDepth, previous.guide.farDepth > fit.guide.farDepth {
                farDepth = previous.guide.farDepth
            } else if previous.axis != axis,
                      let measured = tangentFarDepth(at: fit.guide, before: previous.guide, after: next.guide) {
                farDepth = measured
            } else {
                continue
            }
            let a = color[before.y * color.width + before.x], b = color[after.y * color.width + after.x]
            let difference = b - a
            let direction = SIMD3(difference.x, difference.y, difference.z)
            let contrast = simd_length_squared(direction)
            guard contrast > 0 else { continue }
            let delta = plate - a
            let t = simd_dot(SIMD3(delta.x, delta.y, delta.z), direction) / contrast
            guard 0 < t, t < 1 else { continue }
            let residual = plate - simd_mix(a, b, SIMD4(repeating: t))
            guard simd_length_squared(SIMD3(residual.x, residual.y, residual.z)) <= contrast * 0.04 else { continue }

            let weight = SIMD4(repeating: t)
            let coverage = previous.guide.nearCoverage + t * (next.guide.nearCoverage - previous.guide.nearCoverage)
            let near = simd_mix(previous.guide.nearColor, next.guide.nearColor, weight)
            let far = simd_mix(previous.guide.farColor, next.guide.farColor, weight)
            let adjustment = plate - simd_mix(far, near, SIMD4(repeating: coverage))
            return Guide(nearDepth: previous.guide.nearDepth, farDepth: farDepth,
                         nearColor: near + adjustment, farColor: far + adjustment, nearCoverage: coverage)
        }
        return fit.guide
    }

    private func continuedFarDepth(at fit: GuideFit, x: Int, y: Int) -> Float? {
        let horizontal = fit.axis == 0
        let stride = horizontal ? 1 : map.width
        let first = fit.sourceIndex
        let firstCell = horizontal ? first % map.width : first / map.width
        let center = horizontal ? columns[x].center : rows[y].center
        let farFollows = map.values[first] < map.values[first + stride]
        guard farFollows ? center > firstCell + 1 : center < firstCell else { return nil }
        // The color fit already uses an outer sample on this side of the edge.
        let outer = map.values[first + (farFollows ? 3 : -2) * stride] * scale
        let start = SIMD2(Double(x), Double(y))
        let end = start + 1
        let border = (floor(end * mapPerPixel - 0.5) + 0.5) / mapPerPixel
        let columns = start.x < border.x && border.x < end.x ? [start.x, border.x, end.x] : [start.x, end.x]
        let rows = start.y < border.y && border.y < end.y ? [start.y, border.y, end.y] : [start.y, end.y]
        // The bilinear vote for any depth reaches its extrema at each cell's corners.
        // Include the interior grid border when this output pixel crosses a cell.
        var nearest = Float.infinity
        for row in rows {
            for column in columns {
                nearest = min(nearest, depth(at: [column, row], fallback: 0, interpolateContinuous: false))
            }
        }
        return fit.guide.farDepth < nearest && nearest <= outer ? nearest : nil
    }

    private func tangentFarDepth(at current: Guide, before: Guide, after: Guide) -> Float? {
        let near = before.nearDepth
        guard near == after.nearDepth else { return nil }
        let far = min(before.farDepth, after.farDepth)
        let farther = max(before.farDepth, after.farDepth)
        let separation = far - near
        guard separation > 2 * (farther - far) else { return nil }
        // Adjacent guides along the contour recover a pair only when the current fit
        // splits a single measured surface. A third layer remains its own limit.
        let splitsNear = current.nearDepth <= near && near <= current.farDepth &&
            2 * max(near - current.nearDepth, current.farDepth - near) < separation
        let splitsFar = near < current.nearDepth && current.nearDepth <= far && farther <= current.farDepth
        return splitsNear || splitsFar ? far : nil
    }

    /// When color cannot locate an edge, integrate a resolved two-surface contour
    /// over the pixel instead of rounding its visibility to four ray votes.
    private func depthContourGuide(x: Int, y: Int, plate: SIMD4<Float>) -> Guide? {
        guard mapPerPixel.x <= 1, mapPerPixel.y <= 1 else { return nil }
        let lower = SIMD2(Double(x), Double(y)) * mapPerPixel - 0.5
        let upper = lower + mapPerPixel
        let first = SIMD2(Int(floor(lower.x)), Int(floor(lower.y)))
        let last = SIMD2(Int(ceil(upper.x)) - 1, Int(ceil(upper.y)) - 1)
        guard first.x >= 0, first.y >= 0, last.x + 1 < map.width, last.y + 1 < map.height else { return nil }
        var sorted: [Float] = []
        for row in first.y...(last.y + 1) {
            for column in first.x...(last.x + 1) {
                let value = map.values[row * map.width + column]
                guard value.isFinite, value > 0 else { return nil }
                sorted.append(value)
            }
        }
        sorted.sort()
        var split = 1
        var gap = sorted[1] - sorted[0]
        for i in 2..<sorted.count {
            let candidate = sorted[i] - sorted[i - 1]
            if candidate > gap {
                gap = candidate
                split = i
            }
        }
        let nearDepth = sorted[0], farDepth = sorted[split]
        let variation = max(sorted[split - 1] - nearDepth, sorted[sorted.count - 1] - farDepth)
        guard gap > max(Self.depthNoise(at: nearDepth), 2 * variation) else { return nil }

        // A pixel at a fractional output scale can cross a depth-cell boundary.
        // Integrate each section against the same observed pair of surfaces.
        var nearArea: Double = 0
        for row in first.y...last.y {
            for column in first.x...last.x {
                let index = row * map.width + column
                let corners = SIMD4(map.values[index], map.values[index + 1],
                                    map.values[index + map.width], map.values[index + map.width + 1])
                let lanes = SIMD4<Double>(corners.x < farDepth ? 1 : 0, corners.y < farDepth ? 1 : 0,
                                          corners.z < farDepth ? 1 : 0, corners.w < farDepth ? 1 : 0)
                let origin = SIMD2(Double(column), Double(row))
                let start = simd_max(lower - origin, .zero)
                let end = simd_min(upper - origin, .one)
                guard let area = Self.nearContourArea(lanes, start: start, end: end) else { return nil }
                nearArea += area
            }
        }
        let coverage = Float(nearArea / (mapPerPixel.x * mapPerPixel.y))
        guard 0 < coverage, coverage < 1 else { return nil }
        return Guide(nearDepth: nearDepth * scale, farDepth: farDepth * scale,
                     nearColor: plate, farColor: plate, nearCoverage: coverage)
    }

    private static func nearContourArea(_ lanes: SIMD4<Double>, start: SIMD2<Double>,
                                        end: SIMD2<Double>) -> Double? {
        let extent = end - start
        let area = extent.x * extent.y
        let nearCount = simd_reduce_add(lanes)
        if nearCount == 0 { return 0 }
        if nearCount == 4 { return area }
        // Opposite occupied corners describe a saddle, with no unique local edge.
        guard lanes.x + lanes.w != 2 || lanes.y + lanes.z != 0,
              lanes.y + lanes.z != 2 || lanes.x + lanes.w != 0 else { return nil }
        if nearCount == 2 {
            let axis = lanes.x == lanes.y ? 1 : 0
            let leading = min(extent[axis], max(0, 0.5 - start[axis])) * extent[1 - axis]
            return lanes.x == 1 ? leading : area - leading
        }

        // With one exceptional corner, reflect its weight to x*y. Integrate
        // the part of this pixel where that corner wins the bilinear vote.
        let corner = nearCount == 1 ? lanes : 1 - lanes
        let flipX = corner.x == 1 || corner.z == 1
        let flipY = corner.x == 1 || corner.y == 1
        let a = SIMD2(flipX ? 1 - end.x : start.x, flipY ? 1 - end.y : start.y)
        let b = SIMD2(flipX ? 1 - start.x : end.x, flipY ? 1 - start.y : end.y)
        let exceptional: Double
        if b.x * b.y <= 0.5 {
            exceptional = 0
        } else if a.x * a.y >= 0.5 {
            exceptional = area
        } else {
            let fullStart = 0.5 / a.y
            let partialStart = max(a.x, 0.5 / b.y)
            let partialEnd = min(b.x, fullStart)
            // Integral of b.y - 0.5/x until the whole column is covered.
            let partialArea = b.y * (partialEnd - partialStart) - 0.5 * log(partialEnd / partialStart)
            let fullArea = max(0, b.x - fullStart) * (b.y - a.y)
            exceptional = partialArea + fullArea
        }
        return nearCount == 1 ? exceptional : area - exceptional
    }

    private func fitGuide(x: Int, y: Int, color: LinearPhotoImage, flags: UInt8,
                          allowLayerVariation: Bool = false, measuredNear: Float? = nil) -> GuideFit? {
        let cell = SIMD2(Double(x) + 0.5, Double(y) + 0.5) * mapPerPixel
        let center = SIMD2(Int(cell.x), Int(cell.y))
        let centerDepth = map.values[center.y * map.width + center.x]
        guard centerDepth > 0, centerDepth.isFinite else { return nil }
        let plate = color[y * color.width + x]
        let target = SIMD3(plate.x, plate.y, plate.z)
        var best: (distance: Double, separation: Float, fit: GuideFit)?
        for axis in 0..<2 {
            let stride = axis == 0 ? 1 : map.width
            let perpendicular = 1 - axis
            let across = axis == 0 ? map.height : map.width
            let crossStride = axis == 0 ? map.width : 1
            let axisFlags: UInt8 = axis == 0 ? 0x0F : 0xF0
            guard flags & axisFlags != 0 else { continue }
            for rowOffset in [0, -1, 1] where (!hasCoincidentSamples || rowOffset == 0) &&
                (0..<across).contains(center[perpendicular] + rowOffset) {
                let location = center.y * map.width + center.x + rowOffset * crossStride
                let rowFlags = hasCoincidentSamples ? flags : edges.direct[location]
                for offset in -2...1 where rowFlags & UInt8(1 << (axis * 4 + offset + 2)) != 0 {
                    let coordinate = center[axis] + offset
                    // Rank a physical edge once per native cell and keep photo coverage continuous across its output pixels.
                    let distance = abs(Double(coordinate - center[axis]) + 0.5) + 0.5 * Double(abs(rowOffset))
                    let firstIndex = location + offset * stride
                    let first = map.values[firstIndex], second = map.values[firstIndex + stride]
                    let separation = abs(first - second)
                    if let best, distance > best.distance || (distance == best.distance && separation <= best.separation) { continue }
                    let before = map.values[firstIndex - 2 * stride], after = map.values[firstIndex + 3 * stride]
                    // A third measured layer cannot be replaced by this two-surface edge.
                    // Keep the fit across an adjacent cell's small variation within one layer.
                    let closest = min(before, first, second, after)
                    let farthest = max(before, first, second, after)
                    if centerDepth < closest || centerDepth > farthest {
                        guard allowLayerVariation, rowOffset != 0,
                              centerDepth >= closest - Self.depthNoise(at: closest),
                              centerDepth <= farthest + Self.depthNoise(at: farthest) else { continue }
                    }
                    let outputPixel = axis == 0 ? x : y
                    let leftPixel = Int((Double(coordinate - 2) + 0.5) / mapPerPixel[axis])
                    let rightPixel = Int((Double(coordinate + 3) + 0.5) / mapPerPixel[axis])
                    guard leftPixel < outputPixel, outputPixel < rightPixel else { continue }
                    func colorAtOutput(_ index: Int) -> SIMD4<Float> {
                        axis == 0 ? color[y * color.width + index] : color[index * color.width + x]
                    }
                    let left = colorAtOutput(leftPixel), right = colorAtOutput(rightPixel)
                    let start = SIMD3(left.x, left.y, left.z)
                    let direction = SIMD3(right.x, right.y, right.z) - start
                    let contrast = simd_length_squared(direction)
                    guard contrast >= 0.01 else { continue }
                    let rightCoverage = max(0, min(1, simd_dot(target - start, direction) / contrast))
                    let represented = simd_mix(left, right, SIMD4(repeating: rightCoverage))
                    let residual = plate - represented
                    // Preserve thin detail or unrelated colors that the two measured surfaces cannot explain.
                    guard simd_length_squared(SIMD3(residual.x, residual.y, residual.z)) <= contrast * 0.04 else { continue }
                    // Use the relaxed depth match only for a supported color transition.
                    if allowLayerVariation && (rightCoverage == 0 || rightCoverage == 1) { continue }
                    let leftIsNear = first < second
                    let nearDepth = centerDepth < closest ? centerDepth : min(first, second)
                    let farDepth = centerDepth > farthest ? centerDepth : max(first, second)
                    if let measuredNear, abs(nearDepth - measuredNear) > Self.depthNoise(at: measuredNear) { continue }
                    let value = Guide(nearDepth: nearDepth * scale, farDepth: farDepth * scale,
                                      nearColor: (leftIsNear ? left : right) + residual,
                                      farColor: (leftIsNear ? right : left) + residual,
                                      nearCoverage: leftIsNear ? 1 - rightCoverage : rightCoverage)
                    best = (distance, separation, GuideFit(axis: axis, sourceIndex: firstIndex, guide: value))
                }
            }
        }
        return best?.fit
    }

    func depth(at pixel: SIMD2<Double>, fallback: Float, interpolateContinuous: Bool = true) -> Float {
        guard fallback.isFinite, !hasCoincidentSamples else { return fallback }
        let cell = pixel * mapPerPixel - 0.5
        let lower = SIMD2(floor(cell.x), floor(cell.y))
        let fraction = cell - lower
        let left = max(0, Int(lower.x))
        let right = min(map.width - 1, Int(lower.x) + 1)
        let top = max(0, Int(lower.y))
        let bottom = min(map.height - 1, Int(lower.y) + 1)
        let inverse = 1 - fraction
        let a = (depth: map.values[top * map.width + left], weight: inverse.x * inverse.y)
        let b = (depth: map.values[top * map.width + right], weight: fraction.x * inverse.y)
        let c = (depth: map.values[bottom * map.width + left], weight: inverse.x * fraction.y)
        let d = (depth: map.values[bottom * map.width + right], weight: fraction.x * fraction.y)
        // Do not use missing sensor samples to extend or erode a measured surface.
        guard a.depth.isFinite, a.depth > 0, b.depth.isFinite, b.depth > 0,
              c.depth.isFinite, c.depth > 0, d.depth.isFinite, d.depth > 0 else { return fallback }

        // A continuous surface is affine in inverse camera depth under perspective.
        if interpolateContinuous, left < right, top < bottom, edges.continuous[top * map.width + left] {
            let disparity = a.weight / Double(a.depth) + b.weight / Double(b.depth)
                + c.weight / Double(c.depth) + d.weight / Double(d.depth)
            return scale / Float(disparity)
        }

        // The weighted median chooses an observed surface. For any proposed object Z,
        // this is the majority vote of the four bilinearly weighted depth comparisons.
        if a.weight >= 0.5 { return a.depth * scale }
        if b.weight >= 0.5 { return b.depth * scale }
        if c.weight >= 0.5 { return c.depth * scale }
        if d.weight >= 0.5 { return d.depth * scale }
        var first = a, second = b, third = c, fourth = d
        if first.depth > second.depth { swap(&first, &second) }
        if third.depth > fourth.depth { swap(&third, &fourth) }
        if first.depth > third.depth { swap(&first, &third) }
        if second.depth > fourth.depth { swap(&second, &fourth) }
        if second.depth > third.depth { swap(&second, &third) }
        return (first.weight + second.weight >= 0.5 ? second.depth : third.depth) * scale
    }
}

struct FixedCameraPhoto: Sendable {
    enum AuxiliaryKind: String { case depth, disparity }

    let color: CGImage
    let depth: ScreenDepth?
    let auxiliaryKind: AuxiliaryKind?
    let orientation: CGImagePropertyOrientation
    let auxiliaryUnavailable: Bool
    private(set) var auxiliaryCropUnregistered = false
    private(set) var captureMetadata: PhotoCaptureMetadata? = nil
    private(set) var cameraExif: PhotoCameraExif? = nil
    private(set) var isRenderedComposite = false
    private(set) var renderedProjection: PhotoIntrinsics? = nil
    private(set) var relativeDepthIsInSceneMetres = false

    func replacingDepth(_ depth: ScreenDepth?) -> Self {
        Self(color: color, depth: depth, auxiliaryKind: auxiliaryKind, orientation: orientation,
             auxiliaryUnavailable: auxiliaryUnavailable, auxiliaryCropUnregistered: auxiliaryCropUnregistered, captureMetadata: captureMetadata, cameraExif: cameraExif,
             isRenderedComposite: isRenderedComposite, renderedProjection: renderedProjection,
             relativeDepthIsInSceneMetres: relativeDepthIsInSceneMetres)
    }

    private static let decodeContext = CIContext(options: [
        .workingColorSpace: LinearPhotoImage.colorSpace,
        .workingFormat: CIFormat.RGBAh.rawValue,
        .cacheIntermediates: false,
    ])

    static func isRegisteredDepthRaster(width: Int, height: Int, color: CGImage) -> Bool {
        guard width > 0, height > 0 else { return false }
        let registeredWidth = Double(color.width) * Double(height) / Double(color.height)
        return abs(registeredWidth - Double(width)) <= 1
    }

    static func load(from url: URL) throws -> Self {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String), type.conforms(to: .image) else {
            throw PhotoCheckError("无法读取此图片。")
        }
        let index = type == .heic || type.conforms(to: .heif) ? CGImageSourceGetPrimaryImageIndex(source) : 0
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let captureMetadata = PhotoCaptureMetadata(properties: properties)
        let rawOrientation = (properties?[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        guard let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) else {
            throw PhotoCheckError("无法识别图片方向。")
        }

        // Expand the primary image's gain map before orientation or any raster conversion.
        let decoded = CIImage(cgImageSource: source, index: index,
                              options: [.expandToHDR: true, .applyOrientationProperty: true])
        guard let color = decodeContext.createCGImage(decoded, from: decoded.extent, format: .RGBAh,
                                                      colorSpace: LinearPhotoImage.colorSpace, deferred: false) else {
            throw PhotoCheckError("无法按原色域和动态范围解码图片的主画面。")
        }

        let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil)
        let framing = PhotoFramingMetadata(metadata)
        let composition = PhotoCompositionMetadata.read(from: metadata, framing: framing, properties: properties,
                                                        orientation: orientation, width: color.width, height: color.height)
        let registration = composition?.depthRegistration ?? (framing.hasCropEvidence ? .unresolvedCrop : .asStored)
        let cameraExif = PhotoCameraExif(properties: properties, orientedWidth: color.width, orientedHeight: color.height,
                                         orientation: orientation, metadata: metadata, isRenderedComposite: composition != nil)

        let kinds: [(AuxiliaryKind, CFString)] = [(.depth, kCGImageAuxiliaryDataTypeDepth),
                                                 (.disparity, kCGImageAuxiliaryDataTypeDisparity)]
        var auxiliaryUnavailable = false
        var auxiliaryCropUnregistered = false
        for (kind, key) in kinds {
            guard let data = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, key) as? [AnyHashable: Any] else { continue }
            auxiliaryUnavailable = true
            let depth: ScreenDepth?
            switch registration {
            case .asStored:
                // A BalloonBox composite's camera comes from its own projection record, which keeps the screen
                // orientation; the calibration its disparity carries since BX-16 is for other readers.
                let decoded = Self.decodeDepth(data, orientation: orientation)
                depth = composition != nil ? decoded?.uncalibrated : decoded
            case .originalCrop(let width, let height, let pixels):
                depth = Self.decodeDepth(data, orientation: orientation)?
                    .croppedFromOriginal(width: width, height: height, pixels: pixels)
                auxiliaryCropUnregistered = depth == nil
            case .unresolvedCrop:
                depth = nil
                auxiliaryCropUnregistered = true
            }
            if let depth, Self.isRegisteredDepthRaster(width: depth.width, height: depth.height, color: color) {
                let expectedRaster = composition?.backgroundDepthRaster ?? SIMD2(color.width, color.height)
                let registeredScale = composition?.relativeDepthIsInSceneMetres == true &&
                    depth.accuracy == .relative && SIMD2(depth.width, depth.height) == expectedRaster
                return Self(color: color, depth: depth, auxiliaryKind: kind, orientation: orientation,
                            auxiliaryUnavailable: false, captureMetadata: captureMetadata, cameraExif: cameraExif,
                            isRenderedComposite: composition != nil, renderedProjection: composition?.intrinsics,
                            relativeDepthIsInSceneMetres: registeredScale)
            }
        }
        return Self(color: color, depth: nil, auxiliaryKind: nil, orientation: orientation,
                    auxiliaryUnavailable: auxiliaryUnavailable, auxiliaryCropUnregistered: auxiliaryCropUnregistered,
                    captureMetadata: captureMetadata, cameraExif: cameraExif,
                    isRenderedComposite: composition != nil, renderedProjection: composition?.intrinsics)
    }

    private static func decodeDepth(_ data: [AnyHashable: Any], orientation: CGImagePropertyOrientation) -> ScreenDepth? {
        guard let original = try? AVDepthData(fromDictionaryRepresentation: data) else { return nil }
        return try? ScreenDepth(original.applyingExifOrientation(orientation))
    }
}

struct RGBAImage: Sendable {
    let width: Int
    let height: Int
    private(set) var bytes: [UInt8]

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        bytes = .init(repeating: 0, count: width * height * 4)
    }

    init(_ image: CGImage, width: Int? = nil, height: Int? = nil) throws {
        let width = width ?? image.width
        let height = height ?? image.height
        self.init(width: width, height: height)
        let converted = bytes.withUnsafeMutableBytes { pixels in
            guard let context = CGContext(data: pixels.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: Self.colorSpace, bitmapInfo: Self.bitmapInfo) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard converted else { throw PhotoCheckError("Cannot convert color pixels to RGBA8") }
    }

    subscript(pixel: Int) -> SIMD4<UInt8> {
        get {
            let i = pixel * 4
            return [bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]]
        }
        set {
            let i = pixel * 4
            bytes[i] = newValue.x
            bytes[i + 1] = newValue.y
            bytes[i + 2] = newValue.z
            bytes[i + 3] = newValue.w
        }
    }

    func cgImage() throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: Self.colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw PhotoCheckError("Cannot create output image")
        }
        return image
    }
}

struct ProjectedSurface: Sendable {
    let color: LinearPhotoImage
    // Linear camera depths in the same scale as the photo's registered map.
    let cameraDepth: [Float]
    let fragments: [Int: [ProjectedFragment]]
    let owners: [Int32]
    let layerSources: PhotoLayerSources?

    init(color: LinearPhotoImage, cameraDepth: [Float], fragments: [Int: [ProjectedFragment]] = [:],
         owners: [Int32] = [], layerSources: PhotoLayerSources? = nil) {
        self.color = color
        self.cameraDepth = cameraDepth
        self.fragments = fragments
        self.owners = owners
        self.layerSources = layerSources
    }

    // Older offscreen fixtures describe their virtual surfaces with sRGB8 swatches.
    init(color: RGBAImage, cameraDepth: [Float]) {
        var linear = LinearPhotoImage(width: color.width, height: color.height)
        for i in 0..<(color.width * color.height) {
            linear[i] = LinearPhotoImage.fromLinearSRGBA(PhotoMaterial.linearPixel(color[i]))
        }
        self.init(color: linear, cameraDepth: cameraDepth)
    }
}

/// `guidesEdges` false keeps the hard per-pixel depth test at depth edges, for a render whose occlusion matte
/// refines them along the photo's colour (BB-D26).
func compositePreview(_ photo: FixedCameraPhoto, surface: ProjectedSurface, depthScale: Float?,
                      background: LinearPhotoImage?, depthEdges: PhotoOcclusionSampling.EdgeFlags? = nil,
                      layerCapture: PhotoLayerCapture? = nil, recordsVisibleDepth: Bool = true, guidesEdges: Bool = true
) throws -> (color: LinearPhotoImage, depth: PhotoFrameDepth?) {
    if let depthScale, !depthScale.isFinite || depthScale <= 0 {
        throw PhotoCheckError("无法使用当前的照片深度比例。")
    }
    let aligned = depthScale != nil && photo.depth != nil
    let collectsDepth = recordsVisibleDepth || layerCapture != nil
    let result = try compositeLinear(photo, surfaces: [surface], depthScale: depthScale, background: background,
                                     alignedDepthSurface: aligned && collectsDepth ? surface : nil,
                                     colorOnlySurface: collectsDepth ? nil : surface,
                                     depthEdges: depthEdges, layerCapture: layerCapture, guidesEdges: guidesEdges)
    if aligned || !collectsDepth { return result }
    return (result.color, try PhotoFrameDepth.preview(photo: photo, depthScale: depthScale, surface: surface))
}

private func compositeLinear(_ photo: FixedCameraPhoto, surfaces: [ProjectedSurface], depthScale: Float?,
                             background: LinearPhotoImage? = nil, alignedDepthSurface: ProjectedSurface? = nil,
                             colorOnlySurface: ProjectedSurface? = nil, depthEdges: PhotoOcclusionSampling.EdgeFlags? = nil,
                             layerCapture: PhotoLayerCapture? = nil, guidesEdges: Bool = true
) throws -> (color: LinearPhotoImage, depth: PhotoFrameDepth?) {
    var color = try background ?? LinearPhotoImage(photo.color, width: surfaces.first?.color.width, height: surfaces.first?.color.height)
    let (width, height) = (color.width, color.height)
    guard surfaces.allSatisfy({ $0.color.width == width && $0.color.height == height && $0.cameraDepth.count == width * height }) else {
        throw PhotoCheckError("Projected surfaces must use the fixed photo frame")
    }
    let hasBlendedFragments = surfaces.contains { !$0.fragments.isEmpty }
    let recordsDepth = alignedDepthSurface != nil
    let occlusion = guidesEdges ? PhotoOcclusionSampling(map: photo.depth, scale: depthScale, width: width, height: height,
                                                         edges: depthEdges) : nil
    let backgroundForOcclusion = occlusion == nil ? nil : color
    let plate = layerCapture == nil ? nil : color
    var layerPixels = layerCapture.map { _ in PhotoLayerPixels(count: width * height) }
    var visibleDepth = alignedDepthSurface?.cameraDepth ?? []
    var hasDepth = false

    // One row, written into the whole-frame color and depth. A pixel reads the inputs and only its own
    // earlier color and depth, so rows give the same values on any thread and in any order.
    @Sendable func compositeRow(_ y: Int, color: UncheckedSendableBuffer<SIMD4<Float16>>,
                                visibleDepth: UncheckedSendableBuffer<Float>, layerPixels: inout PhotoLayerPixels?) -> Bool {
        var hasDepth = false
        for x in 0..<width {
            let pixel = y * width + x
            // Without virtual geometry the plate already has the correct color.
            if let colorOnlySurface, !colorOnlySurface.cameraDepth[pixel].isFinite,
               !hasBlendedFragments || colorOnlySurface.fragments[pixel]?.isEmpty != false { continue }
            var nearest = Float.infinity
            if let depthScale, let photoDepth = photo.depth?.value(x: x, y: y, colorWidth: width, colorHeight: height) {
                nearest = photoDepth * depthScale
            }
            let layers = hasBlendedFragments ? surfaces.flatMap { $0.fragments[pixel] ?? [] } : []
            if let occlusion, let plateRaster = backgroundForOcclusion, nearest.isFinite,
               !layers.isEmpty || (alignedDepthSurface.map { $0.cameraDepth[pixel].isFinite }
                  ?? surfaces.contains(where: { $0.cameraDepth[pixel].isFinite })),
               case let flags = occlusion.flags(x: x, y: y), flags != 0,
               let edge = occlusionEdge(occlusion, flags: flags, x: x, y: y, pixel: pixel, center: nearest,
                                        raster: plateRaster, surfaces: surfaces, layers: layers,
                                        layerCapture: layerCapture) {
                layerPixels?.record(pixel, contributions: edge.contributions)
                color.buffer[pixel] = LinearPhotoImage.stored(edge.color)
                if recordsDepth {
                    visibleDepth.buffer[pixel] = edge.depth
                    hasDepth = true
                }
                continue
            }
            if recordsDepth {
                // Preserve the first surface with positive coverage for the depth image.
                var virtual = visibleDepth.buffer[pixel]
                for fragment in layers where fragment.color.w > 0 && fragment.depth > 0 {
                    virtual = min(virtual, fragment.depth)
                }
                var visible = virtual.isFinite && virtual > 0 ? virtual : .infinity
                if nearest.isFinite, nearest > 0 { visible = min(visible, nearest) }
                if visibleDepth.buffer[pixel] != visible { visibleDepth.buffer[pixel] = visible }
                hasDepth = hasDepth || visible.isFinite
            }
            var destination = SIMD4<Float>(color.buffer[pixel])
            var opaqueOwner = PhotoLayerPixels.plate
            for surface in surfaces {
                let objectColor = surface.color[pixel]
                let objectDepth = surface.cameraDepth[pixel]
                // Resolve the nearest opaque surface first. Missing photo depth does not occlude.
                if objectColor.w == 1, objectDepth > 0, objectDepth < nearest {
                    destination = objectColor
                    nearest = objectDepth
                    if layerCapture != nil { opaqueOwner = surface.owners[pixel] }
                }
            }
            guard !layers.isEmpty else {
                color.buffer[pixel] = LinearPhotoImage.stored(destination)
                if opaqueOwner >= 0 { layerPixels?.owners[pixel] = opaqueOwner }
                continue
            }
            let fragments = layers
                .filter { $0.depth > 0 && $0.depth < nearest }
                .sorted(by: ProjectedFragment.fartherFirst)
            if let layerCapture {
                var contributions: [PhotoLayerContribution] = []
                contributions.addVisible(fragments: fragments, before: nearest, indices: layerCapture.indices,
                                         opaqueOwner: opaqueOwner, opaqueColor: destination)
                layerPixels?.record(pixel, contributions: contributions)
            }
            for fragment in fragments {
                let source = PhotoMaterial.premultiplied(LinearPhotoImage.fromLinearSRGBA(fragment.color))
                destination = source + destination * (1 - source.w)
            }
            color.buffer[pixel] = LinearPhotoImage.stored(destination)
        }
        return hasDepth
    }

    try color.withUnsafeMutableStorage { colorStorage in
        try visibleDepth.withUnsafeMutableBufferPointer { depthStorage in
            let color = UncheckedSendableBuffer(colorStorage), visibleDepth = UncheckedSendableBuffer(depthStorage)
            if layerPixels != nil {
                // Layer capture keeps per-pixel mixtures in shared storage, so it goes row by row.
                for y in 0..<height {
                    try Task.checkCancellation()
                    hasDepth = compositeRow(y, color: color, visibleDepth: visibleDepth, layerPixels: &layerPixels) || hasDepth
                }
                return
            }
            // Virtual objects usually cover a few rows; small bands keep every core busy.
            try Task.checkCancellation()
            let bandRows = 8
            var bandHasDepth = [Bool](repeating: false, count: (height + bandRows - 1) / bandRows)
            bandHasDepth.withUnsafeMutableBufferPointer { flags in
                let flags = UncheckedSendableBuffer(flags)
                DispatchQueue.concurrentPerform(iterations: flags.buffer.count) { band in
                    var noLayers: PhotoLayerPixels?
                    var found = false
                    for y in (band * bandRows)..<min(height, (band + 1) * bandRows) {
                        found = compositeRow(y, color: color, visibleDepth: visibleDepth, layerPixels: &noLayers) || found
                    }
                    flags.buffer[band] = found
                }
            }
            hasDepth = bandHasDepth.contains(true)
            try Task.checkCancellation()
        }
    }
    let isRelative = photo.depth?.accuracy == .relative
    let depth = hasDepth ? PhotoFrameDepth(width: width, height: height, metres: visibleDepth,
                                           isRelative: isRelative, relativeDepthIsInSceneMetres: isRelative) : nil
    if let layerCapture, let layerPixels, let plate, let surface = surfaces.first {
        let registered = try depth ?? PhotoFrameDepth.preview(photo: photo, depthScale: depthScale,
                                                              surface: surface, retainVirtualDepth: true)
        layerCapture.result.withLock {
            $0 = .init(pixels: layerPixels, background: plate, depth: registered, sources: surface.layerSources)
        }
    }
    return (color, depth)
}

private func occlusionEdge(
    _ sampling: PhotoOcclusionSampling, flags: UInt16, x: Int, y: Int, pixel: Int, center: Float, raster: LinearPhotoImage,
    surfaces: [ProjectedSurface], layers: [ProjectedFragment], layerCapture: PhotoLayerCapture?
) -> (color: SIMD4<Float>, depth: Float, contributions: [PhotoLayerContribution])? {
    let guide = sampling.guide(x: x, y: y, color: raster, flags: flags)
    let range = if let guide { guide.nearDepth...guide.farDepth } else { sampling.depthRange(x: x, y: y) }
    let near = min(range.lowerBound, center, guide?.nearDepth ?? center)
    let far = max(range.upperBound, center, guide?.farDepth ?? center)
    guard near < far else { return nil }
    func crosses(_ depth: Float) -> Bool { depth >= near && depth < far }
    guard surfaces.contains(where: { crosses($0.cameraDepth[pixel]) }) ||
            layers.contains(where: { $0.color.w > 0 && crosses($0.depth) }) else { return nil }

    var opaqueDepth = Float.infinity
    var opaqueColor = SIMD4<Float>.zero
    var opaqueOwner = PhotoLayerPixels.plate
    for surface in surfaces {
        let source = surface.color[pixel], depth = surface.cameraDepth[pixel]
        if source.w == 1, depth > 0, depth < opaqueDepth {
            opaqueDepth = depth
            opaqueColor = source
            if layerCapture != nil { opaqueOwner = surface.owners[pixel] }
        }
    }
    let fragments = layers
        .filter { $0.color.w > 0 && $0.depth > 0 && $0.depth < opaqueDepth }
        .sorted(by: ProjectedFragment.fartherFirst)
    let plate = raster[pixel]
    var contributions: [PhotoLayerContribution] = []
    func composite(photoDepth: Float, input: SIMD4<Float>, weight: Float) -> (SIMD4<Float>, Float) {
        let limit = min(opaqueDepth, photoDepth)
        let seesOpaque = opaqueDepth < photoDepth
        var color = seesOpaque ? opaqueColor : input
        if let layerCapture {
            contributions.addVisible(fragments: fragments, before: limit, indices: layerCapture.indices,
                                     opaqueOwner: seesOpaque ? opaqueOwner : PhotoLayerPixels.plate, opaqueColor: opaqueColor,
                                     weight: weight, colorOffset: SIMD3(plate.x - input.x, plate.y - input.y, plate.z - input.z))
        }
        for fragment in fragments where fragment.depth < limit {
            let source = PhotoMaterial.premultiplied(LinearPhotoImage.fromLinearSRGBA(fragment.color))
            color = source + color * (1 - source.w)
        }
        return (color, min(limit, fragments.last?.depth ?? .infinity))
    }
    if let guide {
        if guide.nearCoverage == 1 {
            let sample = composite(photoDepth: guide.nearDepth, input: plate, weight: 1)
            return (sample.0, sample.1, contributions)
        }
        if guide.farCoverage == 1 {
            let sample = composite(photoDepth: guide.farDepth, input: plate, weight: 1)
            return (sample.0, sample.1, contributions)
        }
        let visibleNear = composite(photoDepth: guide.nearDepth, input: guide.nearColor, weight: guide.nearCoverage)
        let visibleFar = composite(photoDepth: guide.farDepth, input: guide.farColor, weight: guide.farCoverage)
        let color = plate + guide.nearCoverage * (visibleNear.0 - guide.nearColor)
                          + guide.farCoverage * (visibleFar.0 - guide.farColor)
        return (color, min(visibleNear.1, visibleFar.1), contributions)
    }

    let point = SIMD2(Double(x), Double(y))
    var color = SIMD4<Float>.zero
    var firstVisible = Float.infinity
    for offset in PhotoOcclusionSampling.offsets {
        let photoDepth = sampling.depth(at: point + offset, fallback: center)
        let sample = composite(photoDepth: photoDepth, input: plate, weight: 0.25)
        color += sample.0
        firstVisible = min(firstVisible, sample.1)
    }
    return (color * 0.25, firstVisible, contributions)
}

// Explicit SDR result for the standalone legacy occlusion fixture.
func composite(_ photo: FixedCameraPhoto, surfaces: [ProjectedSurface], depthScale: Float?) throws -> RGBAImage {
    try RGBAImage(compositeLinear(photo, surfaces: surfaces, depthScale: depthScale).color.cgImage())
}
