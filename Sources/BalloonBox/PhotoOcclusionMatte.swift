import CoreGraphics
import Foundation
import simd
import Synchronization

// BX-39: the photo's own depth of field on the occlusion edge, and a painted per-object override.
//
// The compositor decides per pixel whether the photographed surface hides a virtual object. That hard
// matte is right for in-focus occluders. Where the occluding part of the photo is already blurred, the
// matte is softened by the blur measured in the photo itself. A painted mask then overrides the result,
// the way a Photoshop layer mask is painted: hide, reveal, or restore the automatic matte.

/// A painted override of the automatic depth occlusion for one object, in normalized photo coordinates.
/// Strokes are rasterized at each render's own size, so preview tiers and exports read the same mask.
struct PhotoOcclusionMask: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable, CaseIterable {
        /// The photo covers the object here (black on a Photoshop layer mask).
        case hide
        /// The object shows in front of the photo here (white).
        case reveal
        /// Back to the automatic depth occlusion (erasing the override).
        case restore
    }

    struct Stroke: Codable, Equatable, Sendable {
        static let diameterRange: ClosedRange<Float> = 0.002...0.5

        let mode: Mode
        /// Brush diameter as a fraction of the photo's short side.
        let diameter: Float
        /// Fraction of the radius painted at full strength before the edge falls off.
        let hardness: Float
        /// Largest coverage one stroke reaches. Overlaps inside one stroke do not build up.
        let opacity: Float
        var points: [SIMD2<Float>]

        var isValid: Bool {
            Self.diameterRange.contains(diameter) && (0...1).contains(hardness) && opacity > 0 && opacity <= 1 &&
                !points.isEmpty && points.count <= 100_000 &&
                points.allSatisfy { $0.x.isFinite && $0.y.isFinite && (-1...2).contains($0.x) && (-1...2).contains($0.y) }
        }
    }

    static let featherRange: ClosedRange<Float> = 0...0.05

    let objectID: UUID
    /// Photoshop-style mask feather (Gaussian sigma) as a fraction of the photo's short side.
    /// Written only when set, so a painted mask without feather keeps the key out of the file.
    private(set) var feather: Float?
    var strokes: [Stroke]

    init(objectID: UUID, feather: Float = 0, strokes: [Stroke] = []) {
        self.objectID = objectID
        self.feather = feather > 0 ? feather : nil
        self.strokes = strokes
    }

    var featherFraction: Float {
        get { feather ?? 0 }
        set { feather = newValue > 0 ? min(Self.featherRange.upperBound, newValue) : nil }
    }

    var isEmpty: Bool { strokes.isEmpty && featherFraction == 0 }

    var isValid: Bool {
        strokes.count <= 10_000 && strokes.allSatisfy(\.isValid) &&
            feather.map { $0.isFinite && Self.featherRange.contains($0) } != false
    }
}

extension PhotoOcclusionMask {
    /// The premultiplied override over `region` of a width × height raster. `value` is the painted
    /// occlusion times its weight; `weight` is how far the paint replaces the automatic matte.
    struct Override {
        let region: PhotoPixelBounds
        var value: [Float]
        var weight: [Float]
    }

    func rasterize(width: Int, height: Int, region: PhotoPixelBounds) -> Override? {
        guard !strokes.isEmpty, !region.isEmpty, width > 0, height > 0 else { return nil }
        let short = Float(min(width, height))
        let size = SIMD2(Float(width), Float(height))
        var result: Override?
        for stroke in strokes {
            let radius = max(0.5, stroke.diameter * short / 2)
            let inner = radius * stroke.hardness
            let span = radius - inner
            let points = stroke.points.map { $0 * size }
            var lower = SIMD2<Float>(repeating: .infinity), upper = SIMD2<Float>(repeating: -.infinity)
            for point in points {
                lower = simd_min(lower, point)
                upper = simd_max(upper, point)
            }
            let bounds = PhotoPixelBounds(top: Int(floor(lower.y - radius - 1)), left: Int(floor(lower.x - radius - 1)),
                                          bottom: Int(ceil(upper.y + radius + 1)), right: Int(ceil(upper.x + radius + 1)))
                .intersection(region)
            guard !bounds.isEmpty else { continue }
            // One stroke's coverage is the strongest dab over its path, as in a Photoshop opacity stroke.
            var coverage = [Float](repeating: 0, count: bounds.width * bounds.height)
            func falloff(_ distance: Float) -> Float {
                if span <= 1 { return min(1, max(0, radius - distance + 0.5)) }
                let t = min(1, max(0, (radius - distance) / span))
                return t * t * (3 - 2 * t)
            }
            let segments = points.count == 1 ? [(points[0], points[0])] : Array(zip(points, points.dropFirst()))
            for (start, end) in segments {
                let axis = end - start
                let lengthSquared = simd_length_squared(axis)
                let low = simd_min(start, end) - radius - 1, high = simd_max(start, end) + radius + 1
                let top = max(bounds.top, Int(floor(low.y))), bottom = min(bounds.bottom, Int(ceil(high.y)))
                let left = max(bounds.left, Int(floor(low.x))), right = min(bounds.right, Int(ceil(high.x)))
                guard top < bottom, left < right else { continue }
                for y in top..<bottom {
                    for x in left..<right {
                        let center = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                        let offset = center - start
                        let t = lengthSquared > 0 ? min(1, max(0, simd_dot(offset, axis) / lengthSquared)) : 0
                        let distance = simd_distance(center, start + t * axis)
                        guard distance < radius + 0.5 else { continue }
                        let local = (y - bounds.top) * bounds.width + x - bounds.left
                        coverage[local] = max(coverage[local], falloff(distance))
                    }
                }
            }
            if result == nil {
                let count = region.width * region.height
                result = Override(region: region, value: .init(repeating: 0, count: count),
                                  weight: .init(repeating: 0, count: count))
            }
            for y in bounds.top..<bounds.bottom {
                for x in bounds.left..<bounds.right {
                    let alpha = stroke.opacity * coverage[(y - bounds.top) * bounds.width + x - bounds.left]
                    guard alpha > 0 else { continue }
                    let index = (y - region.top) * region.width + x - region.left
                    let paint: Float = stroke.mode == .hide ? alpha : 0
                    result!.value[index] = result!.value[index] * (1 - alpha) + paint
                    let weight = result!.weight[index]
                    result!.weight[index] = stroke.mode == .restore ? weight * (1 - alpha) : weight * (1 - alpha) + alpha
                }
            }
        }
        return result
    }
}

/// The blur of the photo's own edges as a function of distance from its focus, measured from the photo.
///
/// Lightroom's Lens Blur sets blur from how far a depth lies outside the focus range. Here the focus
/// and the blur per unit of inverse depth are read from the photo itself: the width of each strong
/// color edge (the gradient-ratio defocus estimate of Zhuo and Sim) against the inverse depth of the
/// nearer side, which is the side whose blur the edge carries. A thin-lens circle of confusion grows
/// linearly with inverse-depth distance from focus, as does the synthetic blur of a phone's portrait
/// rendering, so a fit of the typical edge width per depth gives both. No EXIF is needed.
struct PhotoDefocusModel: Sendable, Equatable {
    /// Inverse map depth of the sharpest edges.
    let focus: Float
    /// Extra Gaussian blur, in analysis pixels, per unit of inverse map depth away from focus.
    let gain: Float
    /// The width of the photo's in-focus edges, in analysis pixels, and at least one pixel. Less blur than
    /// this is in focus, like the focus range of a lens-blur tool.
    let sharpness: Float
    let analysisLongEdge: Int
    /// Inverse map depths of the photo's own samples. Queries outside clamp to it.
    let proximity: ClosedRange<Float>

    /// Gaussian sigma in render pixels for a photographed surface at `mapDepth`.
    func sigma(mapDepth: Float, renderLongEdge: Int) -> Float {
        guard mapDepth.isFinite, mapDepth > 0 else { return 0 }
        let p = min(proximity.upperBound, max(proximity.lowerBound, 1 / mapDepth))
        return analysisSigma(abs(p - focus)) * Float(renderLongEdge) / Float(analysisLongEdge)
    }

    func maximumSigma(renderLongEdge: Int) -> Float {
        analysisSigma(max(abs(proximity.upperBound - focus), abs(proximity.lowerBound - focus))) *
            Float(renderLongEdge) / Float(analysisLongEdge)
    }

    private func analysisSigma(_ distance: Float) -> Float {
        let blur = gain * distance
        return (max(0, blur * blur - sharpness * sharpness)).squareRoot()
    }

    private struct Entry {
        let color: CGImage
        let width: Int
        let height: Int
        let model: PhotoDefocusModel?
    }

    private static let cache = Mutex<[Entry]>([])

    /// The model for this photo's color and original depth. The color image identifies the photo; the
    /// estimate does not depend on render size or preview tier.
    static func cached(color: CGImage, depth: ScreenDepth) -> PhotoDefocusModel? {
        if let entry = cache.withLock({ $0.first { $0.color === color && $0.width == depth.width && $0.height == depth.height } }) {
            return entry.model
        }
        let model = estimate(color: color, depth: depth)
        cache.withLock { entries in
            entries.removeAll { $0.color === color }
            entries.insert(Entry(color: color, width: depth.width, height: depth.height, model: model), at: 0)
            if entries.count > 2 { entries.removeLast(entries.count - 2) }
        }
        return model
    }

    static func estimate(color: CGImage, depth: ScreenDepth) -> PhotoDefocusModel? {
        let long = max(color.width, color.height)
        guard long >= 64, depth.width >= 4, depth.height >= 4 else { return nil }
        var nearest = -Float.infinity, farthest = Float.infinity
        for value in depth.values where value.isFinite && value > 0 {
            nearest = max(nearest, 1 / value)
            farthest = min(farthest, 1 / value)
        }
        guard farthest < nearest else { return nil }
        // Noise and texture bias a gradient-ratio estimate toward sharpness, more so for wide blur, so a
        // coarser scale reads wide blur better. Keep the larger of two scales' estimates.
        let analysis = min(long, 1536)
        var best: (focus: Float, gain: Float, base: Float)?
        for scale in [1, 2] where analysis / scale >= 256 {
            guard let fit = fit(edgeSamples(color: color, depth: depth, longEdge: analysis / scale), pixelScale: Float(scale))
            else { continue }
            if best == nil || fit.gain > best!.gain { best = fit }
        }
        guard let best else { return nil }
        let width = Int((Double(color.width) * Double(analysis) / Double(long)).rounded())
        let height = Int((Double(color.height) * Double(analysis) / Double(long)).rounded())
        return PhotoDefocusModel(focus: best.focus, gain: best.gain, sharpness: max(1, best.base),
                                 analysisLongEdge: max(width, height), proximity: farthest...nearest)
    }

    /// Gaussian blur of each strong edge (gradient ratio after a one-pixel reblur, Zhuo and Sim 2011),
    /// with the inverse depth of the edge's nearer side, which is the side whose blur the edge carries.
    private static func edgeSamples(color: CGImage, depth: ScreenDepth, longEdge: Int) -> [(p: Float, sigma: Float)] {
        let long = max(color.width, color.height)
        let width = max(16, Int((Double(color.width) * Double(longEdge) / Double(long)).rounded()))
        let height = max(16, Int((Double(color.height) * Double(longEdge) / Double(long)).rounded()))
        guard let luma = grayRaster(color, width: width, height: height) else { return [] }
        let reblurred = gaussian(luma, width: width, height: height)
        var magnitude = [Float](repeating: 0, count: luma.count)
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let gx = (luma[i + 1] - luma[i - 1]) / 2, gy = (luma[i + width] - luma[i - width]) / 2
                magnitude[i] = (gx * gx + gy * gy).squareRoot()
            }
        }
        var samples: [(p: Float, sigma: Float)] = []
        for y in 2..<(height - 2) {
            for x in 2..<(width - 2) {
                let i = y * width + x
                let g = magnitude[i]
                guard g > 0.002 else { continue }
                let gx = (luma[i + 1] - luma[i - 1]) / 2, gy = (luma[i + width] - luma[i - width]) / 2
                // Keep the ridge of the edge along its own gradient direction.
                let step: Int = abs(gx) > 2.414 * abs(gy) ? 1 : abs(gy) > 2.414 * abs(gx) ? width
                    : (gx * gy > 0 ? width + 1 : width - 1)
                guard g >= magnitude[i + step], g > magnitude[i - step] else { continue }
                let bx = (reblurred[i + 1] - reblurred[i - 1]) / 2, by = (reblurred[i + width] - reblurred[i - width]) / 2
                let g1 = (bx * bx + by * by).squareRoot()
                guard g1 > 0 else { continue }
                let ratio = g / g1
                guard ratio > 1.0005 else { continue }
                let sigma = 1 / (ratio * ratio - 1).squareRoot()
                // Step height of an ideal blurred edge with this peak gradient. Skip noise and faint texture.
                let contrast = g * 2.5066 * sigma
                guard contrast >= 0.06, sigma <= 20 else { continue }
                let mapX = (2 * x + 1) * depth.width / (2 * width), mapY = (2 * y + 1) * depth.height / (2 * height)
                var nearest = Float.infinity
                for dy in -1...1 {
                    for dx in -1...1 {
                        let cx = mapX + dx, cy = mapY + dy
                        guard cx >= 0, cy >= 0, cx < depth.width, cy < depth.height else { continue }
                        let value = depth.values[cy * depth.width + cx]
                        if value.isFinite, value > 0 { nearest = min(nearest, value) }
                    }
                }
                guard nearest.isFinite else { continue }
                samples.append((1 / nearest, sigma))
            }
        }
        return samples
    }

    /// Blur adds in quadrature: an edge measures sqrt(s0² + (gain·|p − focus|)²), where s0 is the sharpness
    /// of in-focus edges at this scale. Fits the median per inverse-depth band. Gain is in analysis
    /// pixels of the finest scale.
    private static func fit(_ samples: [(p: Float, sigma: Float)], pixelScale: Float) -> (focus: Float, gain: Float, base: Float)? {
        guard samples.count >= 200 else { return nil }
        let sorted = samples.map(\.p).sorted()
        let lower = sorted[sorted.count / 50], upper = sorted[sorted.count - 1 - sorted.count / 50]
        guard upper > lower else { return nil }
        let binCount = 24
        var bins = [[Float]](repeating: [], count: binCount)
        for sample in samples where sample.p >= lower && sample.p <= upper {
            let bin = min(binCount - 1, Int((sample.p - lower) / (upper - lower) * Float(binCount)))
            bins[bin].append(sample.sigma)
        }
        var points: [(x: Float, variance: Float, weight: Float)] = []
        for (index, values) in bins.enumerated() where values.count >= 12 {
            let ordered = values.sorted()
            let center = lower + (Float(index) + 0.5) / Float(binCount) * (upper - lower)
            let median = ordered[ordered.count / 2] * pixelScale
            points.append((center, median * median, Float(values.count).squareRoot()))
        }
        guard points.count >= 4 else { return nil }
        var best: (focus: Float, gain: Float, base: Float, error: Float)?
        for candidate in 0...96 {
            let focus = lower + (upper - lower) * Float(candidate) / 96
            // Weighted least squares of variance = base + slope · (p − focus)², both non-negative.
            var sw: Float = 0, sx: Float = 0, sv: Float = 0, sxx: Float = 0, sxv: Float = 0
            for point in points {
                let x = (point.x - focus) * (point.x - focus)
                sw += point.weight; sx += point.weight * x; sv += point.weight * point.variance
                sxx += point.weight * x * x; sxv += point.weight * x * point.variance
            }
            let denominator = sw * sxx - sx * sx
            var slope = denominator > 0 ? (sw * sxv - sx * sv) / denominator : 0
            var base = (sv - slope * sx) / sw
            if slope < 0 { slope = 0; base = sv / sw }
            if base < 0 { base = 0; slope = sxx > 0 ? max(0, sxv / sxx) : 0 }
            let error = points.reduce(Float(0)) { total, point in
                let residual = point.variance - base - slope * (point.x - focus) * (point.x - focus)
                return total + point.weight * residual * residual
            }
            if best == nil || error < best!.error { best = (focus, slope.squareRoot(), base.squareRoot(), error) }
        }
        // Less than one analysis pixel of change across the photo's depths is no measurable depth of field.
        guard let best, best.gain * max(upper - best.focus, best.focus - lower) >= 1 else { return nil }
        return (best.focus, best.gain, best.base)
    }

    private static func grayRaster(_ image: CGImage, width: Int, height: Int) -> [Float]? {
        guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) else { return nil }
        var pixels = [UInt16](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 16,
                                          bytesPerRow: width * 2, space: space,
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return pixels.map { Float($0) / 65535 }
    }

    /// Separable Gaussian, sigma one analysis pixel, edges clamped.
    private static func gaussian(_ input: [Float], width: Int, height: Int) -> [Float] {
        let kernel: [Float] = (-3...3).map { exp(-Float($0 * $0) / 2) }
        let total = kernel.reduce(0, +)
        let weights = kernel.map { $0 / total }
        var rows = [Float](repeating: 0, count: input.count)
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for k in -3...3 { sum += weights[k + 3] * input[y * width + min(width - 1, max(0, x + k))] }
                rows[y * width + x] = sum
            }
        }
        var output = rows
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for k in -3...3 { sum += weights[k + 3] * rows[min(height - 1, max(0, y + k)) * width + x] }
                output[y * width + x] = sum
            }
        }
        return output
    }
}

/// The per-photo occlusion settings a render carries.
struct PhotoOcclusionSettings: Sendable, Equatable {
    static let strengthRange: ClosedRange<Float> = 0...3

    /// Scales the measured blur. 1 is the automatic estimate, 0 keeps hard occlusion edges.
    var blurStrength: Float = 1
    var masks: [UUID: PhotoOcclusionMask] = [:]
}

/// The automatic and painted occlusion matte of one render, and how it changes the hard composite.
struct PhotoOcclusionRefinement: Sendable {
    let settings: PhotoOcclusionSettings
    /// Nil when the photo has no measurable depth of field or the tier skips the automatic softening.
    let model: PhotoDefocusModel?
    /// Masks with strokes or feather, in a stable order.
    let paintedMasks: [PhotoOcclusionMask]
    /// The aligned photo depth's edges follow the photo's colour (BB-D26) at sizes where the map is coarse.
    let refinesEdges: Bool
    /// With the colour edge refinement, partly covering edge pixels show the photo's foreground colour (BB-D30).
    let decontaminates: Bool

    #if BALLOONBOX_OFFSCREEN
    /// Diagnostic builds only: BBOX_OCCLUSION_EDGE=off keeps the earlier depth-cell edge, for before and after images.
    static let diagnosticEdgeRefinement = ProcessInfo.processInfo.environment["BBOX_OCCLUSION_EDGE"] != "off"
    /// Diagnostic builds only: BBOX_OCCLUSION_DECONTAMINATE=off composites the edge pixels with their background
    /// colour, as before BB-D30, for before and after images.
    static let diagnosticDecontamination = ProcessInfo.processInfo.environment["BBOX_OCCLUSION_DECONTAMINATE"] != "off"
    #else
    static let diagnosticEdgeRefinement = true
    static let diagnosticDecontamination = true
    #endif

    init(settings: PhotoOcclusionSettings, model: PhotoDefocusModel?, refinesEdges: Bool = false) {
        self.settings = settings
        self.model = settings.blurStrength > 0 ? model : nil
        self.refinesEdges = refinesEdges && Self.diagnosticEdgeRefinement
        decontaminates = self.refinesEdges && Self.diagnosticDecontamination
        paintedMasks = settings.masks.values.filter { !$0.isEmpty }.sorted { $0.objectID.uuidString < $1.objectID.uuidString }
    }

    var softensDepthEdges: Bool { model != nil }
    var isActive: Bool { softensDepthEdges || !paintedMasks.isEmpty || refinesEdges }

    /// The colour edge refinement of a render at this size, if it applies. The compositor then keeps the hard
    /// per-pixel depth test and leaves the edge to the matte.
    func edgeGuide(photo: FixedCameraPhoto, depthScale: Float?, width: Int, height: Int) -> PhotoOcclusionEdgeGuide? {
        refinesEdges ? PhotoOcclusionEdgeGuide(map: photo.depth, depthScale: depthScale, width: width, height: height) : nil
    }

    struct Photograph {
        let width: Int
        let height: Int
        let photo: FixedCameraPhoto
        let depthScale: Float?
        /// The plate at the render's size: the guide of the edge refinement.
        var plate: LinearPhotoImage? = nil

        /// The photographed camera depth and its raw map sample, at the compositor's center sample.
        func sample(x: Int, y: Int) -> (camera: Float, map: Float)? {
            guard let depthScale, let value = photo.depth?.value(x: x, y: y, colorWidth: width, colorHeight: height) else { return nil }
            return (value * depthScale, value)
        }
    }

    /// The occlusion matte around virtual objects. `virtualDepth` is the nearest virtual surface of the
    /// frame; `objectDepth` holds each painted object's own nearest surface.
    func matte(photograph: Photograph, virtualDepth: [Float], objectDepth: [UUID: [Float]]) -> PhotoOcclusionMatte? {
        let (width, height) = (photograph.width, photograph.height)
        let plate = photograph.plate.flatMap { $0.width == width && $0.height == height ? $0 : nil }
        let guide = plate == nil ? nil : edgeGuide(photo: photograph.photo, depthScale: photograph.depthScale,
                                                   width: width, height: height)
        guard softensDepthEdges || !paintedMasks.isEmpty || guide != nil, virtualDepth.count == width * height else { return nil }
        let started = ContinuousClock.now
        var covered = PhotoPixelBounds(top: height, left: width, bottom: 0, right: 0)
        for y in 0..<height {
            for x in 0..<width where virtualDepth[y * width + x].isFinite { covered.include(x: x, y: y) }
        }
        guard !covered.isEmpty else { return nil }
        let coveredDone = ContinuousClock.now
        let long = max(width, height), short = Float(min(width, height))
        let masks = paintedMasks
        let featherBound = masks.map { $0.featherFraction * short }.max() ?? 0
        let (reach, cap) = extent(width: width, height: height, guide: guide)
        let region = PhotoPixelBounds(top: covered.top - reach, left: covered.left - reach,
                                      bottom: covered.bottom + reach, right: covered.right + reach)
            .intersection(PhotoPixelBounds(top: 0, left: 0, bottom: height, right: width))
        let (rw, rh) = (region.width, region.height)
        let count = rw * rh
        func global(_ local: Int) -> Int { (region.top + local / rw) * width + region.left + local % rw }

        // Extend the virtual layer past its silhouette, so the photo still hides it there
        // and a blur does not let the silhouette show through a foreground.
        var virtual = [Float](repeating: .infinity, count: count)
        for row in 0..<rh {
            let start = (region.top + row) * width + region.left
            virtual.replaceSubrange((row * rw)..<((row + 1) * rw), with: virtualDepth[start..<(start + rw)])
        }
        let copied = ContinuousClock.now
        let virtualSite = Self.nearestSites(width: rw, height: rh, limit: Float(reach)) { virtual[$0].isFinite }
        let sited = ContinuousClock.now
        var photoDepth = [Float](repeating: .infinity, count: count)
        var mapDepth = [Float](repeating: .infinity, count: count)
        var hard = [Float](repeating: 0, count: count)
        if let map = photograph.photo.depth, let scale = photograph.depthScale {
            // `ScreenDepth.value`: the nearest map sample of each pixel centre, by row and column.
            let columns = (region.left..<region.right).map { (2 * $0 + 1) * map.width / (2 * width) }
            let rows = (region.top..<region.bottom).map { (2 * $0 + 1) * map.height / (2 * height) }
            map.values.withUnsafeBufferPointer { values in
                for row in 0..<rh {
                    let base = rows[row] * map.width
                    for column in 0..<rw {
                        let local = row * rw + column
                        let sample = values[base + columns[column]]
                        if sample.isFinite, sample > 0 {
                            photoDepth[local] = sample * scale
                            mapDepth[local] = sample
                        }
                        let site = virtualSite[local]
                        guard site >= 0 else { continue }
                        // The compositor shows a virtual surface only when it is strictly nearer than the photo.
                        if photoDepth[local].isFinite, !(virtual[Int(site)] < photoDepth[local]) { hard[local] = 1 }
                    }
                }
            }
        }

        let hardDone = ContinuousClock.now
        // The hard test steps along the depth map's cells. Move it onto the photo's own edges first.
        var edge = if let guide, let plate { guide.refine(hard: hard, plate: plate, region: region) } else { hard }
        let refined = ContinuousClock.now
        var sigma: [Float]?
        if let model {
            var own = [Float](repeating: 0, count: count)
            for local in 0..<count where hard[local] == 1 {
                own[local] = min(cap, settings.blurStrength * model.sigma(mapDepth: mapDepth[local], renderLongEdge: long))
            }
            // An edge carries the blur of its occluder: the nearest hidden pixel across the edge. Beyond the blur's
            // reach the pixel keeps its value, and records −σ: its occluder is out of focus (BB-D30's colour band).
            let occluder = Self.nearestSites(width: rw, height: rh, limit: Float(reach)) { hard[$0] == 1 }
            var blur = [Float](repeating: 0, count: count)
            for local in 0..<count {
                let site = occluder[local]
                guard site >= 0 else { continue }
                let s = own[Int(site)]
                guard s >= 0.5 else { continue }
                let dx = Float(local % rw - Int(site) % rw), dy = Float(local / rw - Int(site) / rw)
                blur[local] = (dx * dx + dy * dy).squareRoot() <= 2.5 * s + 1 ? s : -s
            }
            sigma = blur
        }
        let sigmaDone = ContinuousClock.now
        // BB-D30: near an in-focus edge the coverage follows the photo's colour, as a matting tool's edge band does.
        let wide = if decontaminates, let guide, let plate {
            guide.foregroundWide(edge: edge, plate: plate, region: region)
        } else { (lanes: [Float], band: [Float])?.none }
        if let wide, let guide, let plate {
            edge = guide.cover(edge: edge, wide: wide, sigma: sigma, plate: plate, region: region)
        }
        let colored = ContinuousClock.now
        let automatic = if let sigma { Self.blur(edge, sigma: sigma, width: rw, height: rh) } else { edge }
        let blurred = ContinuousClock.now
        // The photo's foreground colour at its partly covering pixels, from the photo's own coverage (BB-D30).
        let foreground = if let wide, let guide, let plate {
            guide.foreground(alpha: automatic, wide: wide.lanes, plate: plate, region: region)
        } else { PhotoOcclusionForeground?.none }
        let estimated = ContinuousClock.now

        var combined = automatic
        var ownerOf = [Int16](repeating: -1, count: count)
        if !masks.isEmpty {
            // A painted mask belongs to its object where that object is the nearest virtual surface,
            // and around its silhouette by the nearest virtual pixel.
            for local in 0..<count where virtual[local].isFinite {
                let g = global(local)
                for (index, mask) in masks.enumerated() {
                    guard let depths = objectDepth[mask.objectID], depths[g].isFinite,
                          depths[g] <= virtual[local] * (1 + 1e-5) else { continue }
                    ownerOf[local] = Int16(index)
                    break
                }
            }
            for local in 0..<count where !virtual[local].isFinite && virtualSite[local] >= 0 {
                ownerOf[local] = ownerOf[Int(virtualSite[local])]
            }
            for (index, mask) in masks.enumerated() {
                guard let override = mask.rasterize(width: width, height: height, region: region) else { continue }
                for local in 0..<count where ownerOf[local] == Int16(index) && override.weight[local] > 0 {
                    combined[local] = automatic[local] * (1 - override.weight[local]) + override.value[local]
                }
            }
            if featherBound > 0 {
                var sigma = [Float](repeating: 0, count: count)
                for local in 0..<count where ownerOf[local] >= 0 {
                    sigma[local] = masks[Int(ownerOf[local])].featherFraction * short
                }
                combined = Self.blur(combined, sigma: sigma, width: rw, height: rh)
            }
        }
        var present = [Bool](repeating: false, count: count)
        for local in 0..<count { present[local] = virtual[local].isFinite }
        if PhotoGPU.logsTimings {
            func ms(_ duration: Duration) -> String { String(format: "%.1f", duration / .milliseconds(1)) }
            PhotoGPU.log("CPU matte \(rw)x\(rh): covered \(ms(coveredDone - started)), copy \(ms(copied - coveredDone)), " +
                         "sites \(ms(sited - copied)), hard \(ms(hardDone - sited)) ms, edge \(ms(refined - hardDone)) ms, " +
                         "sigma \(ms(sigmaDone - refined)) ms, coverage \(ms(colored - sigmaDone)) ms, " +
                         "blur \(ms(blurred - colored)) ms, " +
                         "foreground \(ms(estimated - blurred)) ms, " +
                         "rest \(ms(ContinuousClock.now - estimated)) ms")
        }
        return PhotoOcclusionMatte(region: region, frameWidth: width, hard: hard, soft: combined, present: present,
                                   foreground: foreground)
    }

    /// The matte's margin around the virtual layer, and the widest blur, for a render of this size.
    func extent(width: Int, height: Int, guide: PhotoOcclusionEdgeGuide?) -> (reach: Int, cap: Float) {
        let long = max(width, height), short = Float(min(width, height))
        // A blur wider than a twentieth of the frame is not an edge any more.
        let cap = 0.05 * short
        let dofBound = min(cap, settings.blurStrength * (model?.maximumSigma(renderLongEdge: long) ?? 0))
        let featherBound = paintedMasks.map { $0.featherFraction * short }.max() ?? 0
        let foregroundReach = decontaminates ? guide?.foregroundReach ?? 0 : 0
        return (Int(ceil(2.5 * (dofBound + featherBound))) + 2 + (guide?.reach ?? 0) + foregroundReach, cap)
    }

    /// The nearest site within `limit` pixels by jump flooding (Rong and Tan 2006): steps from the power of two
    /// at or above the limit down to one, then one more step of one. Ties go to the lower site index. The GPU
    /// (`matteJumpFlood`) runs the same passes, so both devices pick the same sites. Here a site is packed as
    /// y · 65536 + x, which orders like its index and needs no division.
    static func nearestSites(width: Int, height: Int, limit: Float, isSite: (Int) -> Bool) -> [Int32] {
        let count = width * height
        guard width < 65536, height < 32768 else { return [Int32](repeating: -1, count: count) }
        var current = [Int32](repeating: -1, count: count)
        for y in 0..<height {
            for x in 0..<width where isSite(y * width + x) { current[y * width + x] = Int32(y << 16 | x) }
        }
        var step = 1
        while Float(step) < limit { step *= 2 }
        var steps: [Int] = []
        while step >= 1 { steps.append(step); step /= 2 }
        steps.append(1)
        var next = current
        for jump in steps {
            current.withUnsafeMutableBufferPointer { source in
                let read = UncheckedSendableBuffer(source)
                next.withUnsafeMutableBufferPointer { target in
                    let output = UncheckedSendableBuffer(target)
                    DispatchQueue.concurrentPerform(iterations: height) { y in
                        let input = read.buffer.baseAddress!, result = output.buffer.baseAddress! + y * width
                        for x in 0..<width {
                            var best = input[y * width + x]
                            var bestDistance = Int.max
                            if best >= 0 {
                                let dx = x - Int(best & 0xffff), dy = y - Int(best >> 16)
                                bestDistance = dx * dx + dy * dy
                            }
                            for j in -1...1 {
                                let ny = y + j * jump
                                guard ny >= 0, ny < height else { continue }
                                let row = input + ny * width
                                for i in -1...1 where i != 0 || j != 0 {
                                    let nx = x + i * jump
                                    guard nx >= 0, nx < width else { continue }
                                    let candidate = row[nx]
                                    guard candidate >= 0 else { continue }
                                    let dx = x - Int(candidate & 0xffff), dy = y - Int(candidate >> 16)
                                    let distance = dx * dx + dy * dy
                                    if distance < bestDistance || (distance == bestDistance && candidate < best) {
                                        best = candidate
                                        bestDistance = distance
                                    }
                                }
                            }
                            result[x] = best
                        }
                    }
                }
            }
            swap(&current, &next)
        }
        let limitSquared = Int(ceil(limit * limit))
        for y in 0..<height {
            for x in 0..<width {
                let packed = current[y * width + x]
                guard packed >= 0 else { continue }
                let sx = Int(packed & 0xffff), sy = Int(packed >> 16)
                let dx = x - sx, dy = y - sy
                current[y * width + x] = dx * dx + dy * dy > limitSquared ? -1 : Int32(sy * width + sx)
            }
        }
        return current
    }

    /// Gaussian-like blur with a per-pixel sigma: two box passes of half-width sigma·√1.5 each, read from
    /// summed-area tables. A pixel whose sigma is under half a pixel keeps its input exactly.
    static func blur(_ input: [Float], sigma: [Float], width: Int, height: Int) -> [Float] {
        guard sigma.contains(where: { $0 >= 0.5 }) else { return input }
        let halfWidth = sigma.map { $0 * 1.2247449 }
        let once = box(input, halfWidth: halfWidth, width: width, height: height)
        let twice = box(once, halfWidth: halfWidth, width: width, height: height)
        var output = input
        for index in output.indices where sigma[index] >= 0.5 { output[index] = min(1, max(0, twice[index])) }
        return output
    }

    private static func box(_ input: [Float], halfWidth: [Float], width: Int, height: Int) -> [Float] {
        let stride = width + 1
        var table = [Double](repeating: 0, count: stride * (height + 1))
        for y in 0..<height {
            var row = 0.0
            for x in 0..<width {
                row += Double(input[y * width + x])
                table[(y + 1) * stride + x + 1] = table[y * stride + x + 1] + row
            }
        }
        var output = input
        let sat = table
        output.withUnsafeMutableBufferPointer { buffer in
            let result = UncheckedSendableBuffer(buffer)
            DispatchQueue.concurrentPerform(iterations: height) { y in
                func average(_ x: Int, _ radius: Int) -> Double {
                    let left = max(0, x - radius), right = min(width - 1, x + radius)
                    let top = max(0, y - radius), bottom = min(height - 1, y + radius)
                    let sum = sat[(bottom + 1) * stride + right + 1] - sat[top * stride + right + 1] -
                        sat[(bottom + 1) * stride + left] + sat[top * stride + left]
                    return sum / Double((right - left + 1) * (bottom - top + 1))
                }
                for x in 0..<width {
                    let a = halfWidth[y * width + x]
                    guard a >= 0.5 * 1.2247449 else { continue }
                    let lower = Int(a), fraction = Double(a) - Double(lower)
                    let value = average(x, lower) * (1 - fraction) + average(x, lower + 1) * fraction
                    result.buffer[y * width + x] = Float(value)
                }
            }
        }
        return output
    }
}

struct PhotoOcclusionMatte: Sendable {
    let region: PhotoPixelBounds
    let frameWidth: Int
    /// The automatic depth occlusion at pixel centers: 1 where the photo hides the virtual layer.
    let hard: [Float]
    /// The final occlusion: softened by the photo's blur, then painted, then feathered.
    let soft: [Float]
    let present: [Bool]
    /// The photo's foreground colour at its partly covering pixels (BB-D30), where the colour edge refinement applies.
    var foreground: PhotoOcclusionForeground? = nil

    /// Frame pixels whose occlusion differs from the hard matte under virtual content.
    var changedPixels: [Int] {
        var pixels: [Int] = []
        for local in hard.indices where present[local] && abs(soft[local] - hard[local]) > 1e-4 {
            pixels.append((region.top + local / region.width) * frameWidth + region.left + local % region.width)
        }
        return pixels
    }

    func occlusion(at pixel: Int) -> Float {
        let x = pixel % frameWidth - region.left, y = pixel / frameWidth - region.top
        return soft[y * region.width + x]
    }

    /// The object without photo occlusion, over the plate, and its layer contributions.
    struct Unoccluded: Sendable {
        var color: SIMD4<Float>
        var contributions: [PhotoLayerContribution] = []
        var depth: Float = .infinity
    }

    /// Moves each changed pixel from the compositor's occlusion to the soft matte. More occlusion scales the
    /// virtual contribution toward the plate; less blends it toward the unoccluded result. Both are convex
    /// blends of rendered values, so the color and the PSD layer contributions stay consistent and
    /// non-negative, and changes made by the compositor along other axes (shadows on the plate,
    /// reflections) scale with the object. Pixels outside `changedPixels` keep the compositor's result.
    /// Where the photo partly covers the object, `foreground` then replaces a share of the plate by the photo's
    /// foreground colour (BB-D30). The PSD's object layers and masks keep the matte; the background layer takes the
    /// foreground colour at those pixels (`PhotoLayerPixels.plates`), so the layers still recomposite.
    func apply(to color: inout LinearPhotoImage, plate: LinearPhotoImage, layers: inout PhotoLayerPixels?,
               depth: inout [Float], photograph: PhotoOcclusionRefinement.Photograph,
               unoccluded: @Sendable (Int) -> Unoccluded) {
        let pixels = changedPixels
        guard !pixels.isEmpty else { return }
        var samples = [Unoccluded](repeating: Unoccluded(color: .zero), count: pixels.count)
        samples.withUnsafeMutableBufferPointer { buffer in
            let output = UncheckedSendableBuffer(buffer)
            let chunk = 256
            DispatchQueue.concurrentPerform(iterations: (pixels.count + chunk - 1) / chunk) { block in
                for index in (block * chunk)..<min(pixels.count, (block + 1) * chunk) {
                    output.buffer[index] = unoccluded(pixels[index])
                }
            }
        }
        for (pixel, sample) in zip(pixels, samples) {
            let target = self.occlusion(at: pixel)
            if !depth.isEmpty, photograph.depthScale != nil, sample.depth.isFinite, sample.depth > 0 {
                let photoZ = photograph.sample(x: pixel % frameWidth, y: pixel / frameWidth)?.camera ?? .infinity
                // A depth map stores one surface. At the feathered edge use the larger coverage,
                // retaining a known virtual sample if the plate has none and the object is still visible.
                depth[pixel] = target >= 0.5 && (photoZ.isFinite || target == 1) ? photoZ : sample.depth
            }
            let observed = color[pixel], background = plate[pixel], open = sample.color
            let axis = open - background
            let length = simd_dot(axis, axis)
            guard length > 1e-10 else { continue }
            // The compositor's occlusion, read back along the object-versus-plate axis.
            let occlusion = min(1, max(0, simd_dot(observed - open, background - open) / length))
            let keep: Float
            var result: SIMD4<Float>
            if target >= occlusion {
                guard occlusion < 1 else { continue }
                keep = (1 - target) / (1 - occlusion)
                result = background + keep * (observed - background)
            } else {
                keep = target / occlusion
                result = open + keep * (observed - open)
            }
            var cleaned = SIMD4<Float>.zero
            if let decontaminated = foreground?.decontaminate(pixel: pixel, frameWidth: frameWidth, target: target,
                                                              plate: background) {
                result += decontaminated.weight * (decontaminated.color - background)
                cleaned = decontaminated.weight * decontaminated.color
            }
            color[pixel] = result
            layers?.blend(pixel, observed: observed, keeping: keep,
                          toward: target >= occlusion ? [] : sample.contributions, foreground: cleaned, plate: background)
        }
    }
}

extension PhotoLayerPixels {
    /// `keeping` of the recorded contributions plus the rest of `toward`. The plate keeps the remainder.
    /// `foreground` (premultiplied c·F, BB-D30) replaces c of the plate. The layers and their masks stay as the matte
    /// sets them, so the plate's own share behind them takes the foreground colour instead (`plates`).
    mutating func blend(_ pixel: Int, observed: SIMD4<Float>, keeping keep: Float, toward target: [PhotoLayerContribution],
                        foreground: SIMD4<Float> = .zero, plate: SIMD4<Float> = .zero) {
        var contributions: [PhotoLayerContribution]
        let owner = owners[pixel]
        if owner >= 0 {
            contributions = [PhotoLayerContribution(owner: owner, value: observed)]
        } else if owner == Self.weighted {
            contributions = mixtures[pixel] ?? []
        } else {
            contributions = []
        }
        for index in contributions.indices { contributions[index].value *= keep }
        for item in target {
            let share = item.value * (1 - keep)
            if let index = contributions.firstIndex(where: { $0.owner == item.owner }) {
                contributions[index].value += share
            } else {
                contributions.append(PhotoLayerContribution(owner: item.owner, value: share))
            }
        }
        contributions.removeAll { $0.value.w <= 0 }
        owners[pixel] = Self.plate
        mixtures[pixel] = nil
        plates[pixel] = nil
        if foreground.w > 0 {
            let open = 1 - contributions.reduce(Float(0)) { $0 + $1.value.w }
            if open > 1e-6 { plates[pixel] = plate + (foreground - foreground.w * plate) / open }
        }
        record(pixel, contributions: contributions)
    }
}

extension ProjectedSurface {
    /// The nearest virtual surface with any coverage, per pixel.
    var nearestVirtualDepth: [Float] {
        var depth = cameraDepth.map { $0.isFinite && $0 > 0 ? $0 : .infinity }
        for (pixel, fragments) in self.fragments {
            for fragment in fragments where fragment.color.w > 0 && fragment.depth > 0 {
                depth[pixel] = min(depth[pixel], fragment.depth)
            }
        }
        return depth
    }

    /// The preview compositor's pixel with the photo's depth ignored.
    func unoccludedPreview(_ pixel: Int, plate: LinearPhotoImage, indices: [UUID: Int32]?) -> PhotoOcclusionMatte.Unoccluded {
        var destination = plate[pixel]
        var nearest = Float.infinity
        var opaqueOwner = PhotoLayerPixels.plate
        let objectColor = color[pixel], objectDepth = cameraDepth[pixel]
        if objectColor.w == 1, objectDepth > 0, objectDepth < nearest {
            destination = objectColor
            nearest = objectDepth
            if !owners.isEmpty { opaqueOwner = owners[pixel] }
        }
        let layers = (fragments[pixel] ?? []).filter { $0.depth > 0 && $0.depth < nearest }.sorted(by: ProjectedFragment.fartherFirst)
        var contributions: [PhotoLayerContribution] = []
        if let indices {
            contributions.addVisible(fragments: layers, before: nearest, indices: indices,
                                     opaqueOwner: opaqueOwner, opaqueColor: destination)
        }
        for fragment in layers {
            let source = PhotoMaterial.premultiplied(LinearPhotoImage.fromLinearSRGBA(fragment.color))
            destination = source + destination * (1 - source.w)
            if fragment.color.w > 0 { nearest = min(nearest, fragment.depth) }
        }
        return .init(color: destination, contributions: contributions, depth: nearest)
    }
}

/// The nearest surface of each object that has a painted mask, from the same projection as the render.
func photoOcclusionObjectDepths(_ objects: [PhotoObject], masks: [PhotoOcclusionMask], camera: WorkspaceCamera,
                                intrinsics: PhotoIntrinsics?, width: Int, height: Int) throws -> [UUID: [Float]] {
    var depths: [UUID: [Float]] = [:]
    for mask in masks where depths[mask.objectID] == nil {
        let parts = objects.filter { $0.objectID == mask.objectID }
        guard !parts.isEmpty else { continue }
        try Task.checkCancellation()
        depths[mask.objectID] = try projectPhotoObjects(parts, camera: camera, intrinsics: intrinsics,
                                                        width: width, height: height).nearestVirtualDepth
    }
    return depths
}
