import Foundation
import simd

// BX-39 / BX-41 (BB-D26): the occlusion edge follows the photograph, not the depth map's cells.
//
// A phone's depth map is several times coarser than its photo (576 × 768 under a 3024 × 4032 photo), so the
// per-pixel depth test steps along the map's cells even where the occluder is in focus. Like the edge refinement
// of mature matting tools, the hard occlusion is treated as a rough mask and refined by a colour guided filter
// (He, Sun and Tang 2010) with the photograph as the guide, computed on a grid subsampled by `step` (He and Sun
// 2015, "Fast Guided Filter"). The filtered matte follows colour edges; where colour cannot tell the two sides
// apart it is a smooth ramp, which a local contrast stretch around 0.5 narrows to `ramp` pixels. In-focus edges
// therefore keep at most about a pixel of anti-aliasing, and the photo's measured blur (BX-39) applies on top.
// The partly covering edge pixels then show the photo's foreground colour without its background (BB-D30, below).
// The CPU and the GPU (PhotoGPUPreviewShader) run the same steps in single precision.

/// The refinement's parameters for one output size, or nil where the depth test needs no refinement.
struct PhotoOcclusionEdgeGuide: Sendable, Equatable {
    /// Regularization of the colour guided filter, for guide values in [0, 1].
    static let epsilon: Float = 1e-3
    /// The widest anti-aliased ramp, in output pixels, left on an edge colour cannot locate.
    static let ramp: Float = 1.25
    /// Guide products and the hard matte per block.
    static let channelCount = 13

    /// Window radius in output pixels: two depth cells, the misregistration the guide can correct.
    let radius: Int
    /// Side of the subsampling block, in output pixels.
    let step: Int
    /// Window radius in blocks.
    let blockRadius: Int

    /// The colour edge refinement applies wherever the compositor would otherwise reconstruct the depth edge
    /// below the depth map's resolution (`PhotoOcclusionSampling.supports`).
    init?(map: ScreenDepth?, depthScale: Float?, width: Int, height: Int) {
        guard let map, let depthScale, depthScale.isFinite, depthScale > 0, width > 0, height > 0,
              PhotoOcclusionSampling.supports(map: map, width: width, height: height) else { return nil }
        let cell = max(Double(width) / Double(map.width), Double(height) / Double(map.height))
        radius = max(1, Int(ceil(2 * cell)))
        step = max(1, Int(cell) / 2)
        blockRadius = max(1, Int((Double(radius) / Double(step)).rounded()))
    }

    /// Margin around the virtual layer that keeps every window of a present pixel inside the matte's region.
    var reach: Int { (2 * blockRadius + 3) * step + 2 }

    /// Window radii, in blocks, of the foreground estimate (BB-D30): the wide and narrow passes, about four depth cells
    /// and one block like the wide and narrow windows of Forte and Pitié's two passes; and the band around the refined
    /// edge where colour sets the coverage, the guide's own window (two depth cells, the misregistration it corrects).
    var foregroundRadii: (wide: Int, narrow: Int, band: Int) { (2 * blockRadius, 1, blockRadius) }

    /// The extra margin the foreground estimate needs: a present pixel's colour reads the narrow pass's blocks, whose
    /// pixels read the wide pass's blocks, and those pixels' matte reads the guide's windows within `reach`.
    var foregroundReach: Int { (foregroundRadii.wide + foregroundRadii.narrow + 4) * step }

    /// The block grid of a region: frame-aligned, so the result does not depend on where the region starts.
    func blocks(_ region: PhotoPixelBounds) -> PhotoPixelBounds {
        PhotoPixelBounds(top: region.top / step, left: region.left / step,
                         bottom: (region.bottom + step - 1) / step, right: (region.right + step - 1) / step)
    }

    /// The guide value of a stored plate pixel: gamma-like, so dark edges weigh like bright ones.
    @inline(__always) static func guide(_ pixel: SIMD4<Float>) -> SIMD3<Float> {
        simd_clamp(SIMD3(pixel.x, pixel.y, pixel.z), .zero, .one).squareRoot()
    }

    /// The refined occlusion over `region` (row-major, region-sized) from the hard occlusion and the plate.
    func refine(hard: [Float], plate: LinearPhotoImage, region: PhotoPixelBounds) -> [Float] {
        let (rw, rh) = (region.width, region.height)
        guard rw > 0, rh > 0, hard.count == rw * rh else { return hard }
        // Only an edge changes the filter's output.
        guard hard.contains(where: { $0 != hard[0] }) else { return hard }
        let s = step
        let grid = blocks(region)
        let (bw, bh) = (grid.width, grid.height)
        let count = bw * bh
        // Channel-major lanes: guide rgb, hard, guide products rr rg rb gg gb bb, guide times hard r g b.
        let t0 = ContinuousClock.now
        var channels = [Float](repeating: 0, count: Self.channelCount * count)
        channels.withUnsafeMutableBufferPointer { buffer in
            let output = UncheckedSendableBuffer(buffer)
            DispatchQueue.concurrentPerform(iterations: bh) { row in
                let by = grid.top + row
                let top = max(region.top, by * s), bottom = min(region.bottom, by * s + s)
                for column in 0..<bw {
                    let bx = grid.left + column
                    let left = max(region.left, bx * s), right = min(region.right, bx * s + s)
                    var guide = SIMD3<Float>.zero, p: Float = 0
                    for y in top..<bottom {
                        for x in left..<right {
                            guide += Self.guide(plate[y * plate.width + x])
                            p += hard[(y - region.top) * rw + x - region.left]
                        }
                    }
                    let n = Float((bottom - top) * (right - left))
                    guide /= n
                    p /= n
                    let i = row * bw + column
                    let o = output.buffer
                    o[i] = guide.x; o[count + i] = guide.y; o[2 * count + i] = guide.z; o[3 * count + i] = p
                    o[4 * count + i] = guide.x * guide.x; o[5 * count + i] = guide.x * guide.y
                    o[6 * count + i] = guide.x * guide.z; o[7 * count + i] = guide.y * guide.y
                    o[8 * count + i] = guide.y * guide.z; o[9 * count + i] = guide.z * guide.z
                    o[10 * count + i] = guide.x * p; o[11 * count + i] = guide.y * p; o[12 * count + i] = guide.z * p
                }
            }
        }
        let t1 = ContinuousClock.now
        Self.box(&channels, lanes: Self.channelCount, width: bw, height: bh, radius: blockRadius)
        let t2 = ContinuousClock.now
        // Per window: a = (Σ + εU)⁻¹ cov(I, p), b = mean(p) − a · mean(I).
        var coefficients = [Float](repeating: 0, count: 4 * count)
        coefficients.withUnsafeMutableBufferPointer { buffer in
            let output = UncheckedSendableBuffer(buffer)
            let c = channels
            DispatchQueue.concurrentPerform(iterations: bh) { row in
                for i in (row * bw)..<((row + 1) * bw) {
                    func lane(_ k: Int) -> Float { c[k * count + i] }
                    let ab = Self.coefficients(mean: SIMD3(lane(0), lane(1), lane(2)), meanP: lane(3),
                                               products: (lane(4), lane(5), lane(6), lane(7), lane(8), lane(9)),
                                               guideTimesP: SIMD3(lane(10), lane(11), lane(12)))
                    for k in 0..<4 { output.buffer[k * count + i] = ab[k] }
                }
            }
        }
        let t3 = ContinuousClock.now
        Self.box(&coefficients, lanes: 4, width: bw, height: bh, radius: blockRadius)
        let t4 = ContinuousClock.now

        // Full resolution: q = mean(a) · I + mean(b), with the coefficients bilinear between block centres.
        var filtered = [Float](repeating: 0, count: hard.count)
        filtered.withUnsafeMutableBufferPointer { buffer in
            let output = UncheckedSendableBuffer(buffer)
            coefficients.withUnsafeMutableBufferPointer { lanesBuffer in
                let lanes = UncheckedSendableBuffer(lanesBuffer)
                plate.withUnsafeStorage { pixels in
                    let stored = UncheckedSendablePointer(UnsafeMutablePointer(mutating: pixels.baseAddress!))
                    DispatchQueue.concurrentPerform(iterations: rh) { row in
                        let y = region.top + row
                        for x in region.left..<region.right {
                            let ab = Self.upsample(UnsafeBufferPointer(lanes.buffer), x: x, y: y, step: s, grid: grid)
                            let guide = Self.guide(SIMD4<Float>(stored.pointer[y * plate.width + x]))
                            let q = ab.x * guide.x + ab.y * guide.y + ab.z * guide.z + ab.w
                            output.buffer[row * rw + x - region.left] = min(1, max(0, q))
                        }
                    }
                }
            }
        }
        let t5 = ContinuousClock.now
        // Narrow ramps wider than `ramp` around their 0.5 crossing; colour-located edges keep their own width.
        var refined = filtered
        refined.withUnsafeMutableBufferPointer { buffer in
            let output = UncheckedSendableBuffer(buffer)
            let input = filtered
            DispatchQueue.concurrentPerform(iterations: rh) { row in
                for column in 0..<rw {
                    output.buffer[row * rw + column] = Self.sharpen(input, column: column, row: row, width: rw, height: rh)
                }
            }
        }
        if PhotoGPU.logsTimings {
            func ms(_ duration: Duration) -> String { String(format: "%.1f", duration / .milliseconds(1)) }
            PhotoGPU.log("refine blocks \(ms(t1 - t0)) box13 \(ms(t2 - t1)) coef \(ms(t3 - t2)) box4 \(ms(t4 - t3)) " +
                         "filter \(ms(t5 - t4)) sharpen \(ms(ContinuousClock.now - t5))")
        }
        return refined
    }

    /// Block means of α, α·F, 1 − α and (1 − α)·B over `region` on this guide's grid. Without `wide` (the wide pass)
    /// F and B are the photo itself; with it, the wide pass's foreground estimate and window background at each pixel.
    /// The GPU's `matteForegroundBlocks` sums in the same order.
    private func blockMeans(alpha: [Float], plate: LinearPhotoImage, region: PhotoPixelBounds,
                            wide: UnsafeBufferPointer<Float>?) -> [Float] {
        let (rw, s, grid) = (region.width, step, blocks(region))
        let (bw, bh) = (grid.width, grid.height)
        let count = bw * bh
        var lanes = [Float](repeating: 0, count: PhotoOcclusionForeground.laneCount * count)
        lanes.withUnsafeMutableBufferPointer { buffer in
            let output = UncheckedSendableBuffer(buffer)
            let source = wide.map { UncheckedSendableBuffer(UnsafeMutableBufferPointer(mutating: $0)) }
            alpha.withUnsafeBufferPointer { alphaBuffer in
                let matte = UncheckedSendableBuffer(UnsafeMutableBufferPointer(mutating: alphaBuffer))
                plate.withUnsafeStorage { pixels in
                    let stored = UncheckedSendablePointer(UnsafeMutablePointer(mutating: pixels.baseAddress!))
                    DispatchQueue.concurrentPerform(iterations: bh) { row in
                        let by = grid.top + row
                        let top = max(region.top, by * s), bottom = min(region.bottom, by * s + s)
                        for column in 0..<bw {
                            let bx = grid.left + column
                            let left = max(region.left, bx * s), right = min(region.right, bx * s + s)
                            var fa: Float = 0, ba: Float = 0, f = SIMD3<Float>.zero, b = SIMD3<Float>.zero
                            for y in top..<bottom {
                                for x in left..<right {
                                    let a = matte.buffer[(y - region.top) * rw + x - region.left]
                                    let value = SIMD4<Float>(stored.pointer[y * plate.width + x])
                                    let pixel = SIMD3(value.x, value.y, value.z)
                                    var foreground = pixel, background = pixel
                                    if let source {
                                        // A fully covered pixel is its own foreground; an uncovered one needs only B̂.
                                        let lanes = UnsafeBufferPointer(source.buffer)
                                        if a <= 0 {
                                            let l = Self.upsample(UnsafeBufferPointer(rebasing: lanes[(4 * count)...]),
                                                                  x: x, y: y, step: s, grid: grid)
                                            background = PhotoOcclusionForeground.windowMean(l, pixel: pixel)
                                        } else if a < 1 {
                                            let l = Self.upsample8(lanes, x: x, y: y, step: s, grid: grid)
                                            (foreground, background) = PhotoOcclusionForeground.estimate(l, alpha: a, pixel: pixel)
                                        }
                                    }
                                    fa += a
                                    f += a * foreground
                                    ba += 1 - a
                                    b += (1 - a) * background
                                }
                            }
                            let n = Float((bottom - top) * (right - left))
                            let i = row * bw + column, o = output.buffer
                            o[i] = fa / n; o[count + i] = f.x / n; o[2 * count + i] = f.y / n; o[3 * count + i] = f.z / n
                            o[4 * count + i] = ba / n; o[5 * count + i] = b.x / n; o[6 * count + i] = b.y / n
                            o[7 * count + i] = b.z / n
                        }
                    }
                }
            }
        }
        return lanes
    }

    /// The wide pass of the foreground estimate over the refined edge (BB-D30): box means of `blockMeans` over the
    /// wide window, and the edge's own block mean over the band window, which locates the band around the edge.
    func foregroundWide(edge: [Float], plate: LinearPhotoImage, region: PhotoPixelBounds) -> (lanes: [Float], band: [Float])? {
        let (rw, rh) = (region.width, region.height)
        guard rw > 0, rh > 0, edge.count == rw * rh, edge.contains(where: { $0 != edge[0] }) else { return nil }
        let grid = blocks(region)
        let (bw, bh) = (grid.width, grid.height)
        var lanes = blockMeans(alpha: edge, plate: plate, region: region, wide: nil)
        var band = Array(lanes[0..<(bw * bh)])
        Self.box(&band, lanes: 1, width: bw, height: bh, radius: foregroundRadii.band)
        Self.box(&lanes, lanes: PhotoOcclusionForeground.laneCount, width: bw, height: bh, radius: foregroundRadii.wide)
        return (lanes, band)
    }

    /// The refined edge with its coverage taken from colour in the band around it (`PhotoOcclusionForeground.coverage`),
    /// where the occluder is in focus: its measured blur `sigma` (negative beyond the blur's reach) is under half a
    /// pixel, or there is no measured blur. An out-of-focus occluder's edge is the measured blur's.
    func cover(edge: [Float], wide: (lanes: [Float], band: [Float]), sigma: [Float]?, plate: LinearPhotoImage,
               region: PhotoPixelBounds) -> [Float] {
        let (rw, rh, s, grid) = (region.width, region.height, step, blocks(region))
        var covered = edge
        covered.withUnsafeMutableBufferPointer { buffer in
            let output = UncheckedSendableBuffer(buffer)
            wide.lanes.withUnsafeBufferPointer { lanesBuffer in
                let lanes = UncheckedSendableBuffer(UnsafeMutableBufferPointer(mutating: lanesBuffer))
                wide.band.withUnsafeBufferPointer { bandBuffer in
                    let band = UncheckedSendableBuffer(UnsafeMutableBufferPointer(mutating: bandBuffer))
                    plate.withUnsafeStorage { pixels in
                        let stored = UncheckedSendablePointer(UnsafeMutablePointer(mutating: pixels.baseAddress!))
                        DispatchQueue.concurrentPerform(iterations: rh) { row in
                            let y = region.top + row
                            for x in region.left..<region.right {
                                let local = row * rw + x - region.left
                                if let sigma, abs(sigma[local]) >= 0.5 { continue }
                                let m = Self.upsample1(UnsafeBufferPointer(band.buffer), x: x, y: y, step: s, grid: grid)
                                guard m > 0, m < 1 else { continue }
                                let l = Self.upsample8(UnsafeBufferPointer(lanes.buffer), x: x, y: y, step: s, grid: grid)
                                let value = SIMD4<Float>(stored.pointer[y * plate.width + x])
                                output.buffer[local] = PhotoOcclusionForeground.coverage(
                                    l, band: m, edge: edge[local], pixel: SIMD3(value.x, value.y, value.z))
                            }
                        }
                    }
                }
            }
        }
        return covered
    }

    /// The photo's foreground colour estimate over `region` from the automatic matte (BB-D30): the narrow pass on the
    /// wide pass's estimate. Nil without a partially covered pixel.
    func foreground(alpha: [Float], wide: [Float], plate: LinearPhotoImage, region: PhotoPixelBounds) -> PhotoOcclusionForeground? {
        guard alpha.count == region.width * region.height, alpha.contains(where: { $0 > 0 && $0 < 1 }) else { return nil }
        let grid = blocks(region)
        var narrow = wide.withUnsafeBufferPointer { blockMeans(alpha: alpha, plate: plate, region: region, wide: $0) }
        Self.box(&narrow, lanes: PhotoOcclusionForeground.laneCount, width: grid.width, height: grid.height,
                 radius: foregroundRadii.narrow)
        return PhotoOcclusionForeground(region: region, step: step, grid: grid, alpha: alpha, lanes: narrow)
    }

    @inline(__always) static func coefficients(mean: SIMD3<Float>, meanP: Float,
                                               products: (Float, Float, Float, Float, Float, Float),
                                               guideTimesP: SIMD3<Float>) -> SIMD4<Float> {
        let e = epsilon
        let rr = products.0 - mean.x * mean.x + e, rg = products.1 - mean.x * mean.y, rb = products.2 - mean.x * mean.z
        let gg = products.3 - mean.y * mean.y + e, gb = products.4 - mean.y * mean.z, bb = products.5 - mean.z * mean.z + e
        let cov = guideTimesP - mean * meanP
        // Inverse of the symmetric 3 × 3 matrix by cofactors.
        let c00 = gg * bb - gb * gb, c01 = gb * rb - rg * bb, c02 = rg * gb - gg * rb
        let c11 = rr * bb - rb * rb, c12 = rg * rb - rr * gb, c22 = rr * gg - rg * rg
        let determinant = rr * c00 + rg * c01 + rb * c02
        guard determinant > 0, determinant.isFinite else { return SIMD4(0, 0, 0, meanP) }
        let a = SIMD3(c00 * cov.x + c01 * cov.y + c02 * cov.z,
                      c01 * cov.x + c11 * cov.y + c12 * cov.z,
                      c02 * cov.x + c12 * cov.y + c22 * cov.z) / determinant
        return SIMD4(a, meanP - simd_dot(a, mean))
    }

    @inline(__always) static func upsample(_ lanes: UnsafeBufferPointer<Float>, x: Int, y: Int, step: Int,
                                           grid: PhotoPixelBounds) -> SIMD4<Float> {
        let (bw, bh) = (grid.width, grid.height)
        let count = bw * bh
        let u = (Float(x) + 0.5) / Float(step) - 0.5 - Float(grid.left)
        let v = (Float(y) + 0.5) / Float(step) - 0.5 - Float(grid.top)
        let fu = floor(u), fv = floor(v)
        let x0 = min(bw - 1, max(0, Int(fu))), x1 = min(bw - 1, max(0, Int(fu) + 1))
        let y0 = min(bh - 1, max(0, Int(fv))), y1 = min(bh - 1, max(0, Int(fv) + 1))
        let tx = u - fu, ty = v - fv
        var result = SIMD4<Float>.zero
        for k in 0..<4 {
            let base = k * count
            let top = lanes[base + y0 * bw + x0] * (1 - tx) + lanes[base + y0 * bw + x1] * tx
            let bottom = lanes[base + y1 * bw + x0] * (1 - tx) + lanes[base + y1 * bw + x1] * tx
            result[k] = top * (1 - ty) + bottom * ty
        }
        return result
    }

    /// `upsample` of one lane.
    @inline(__always) static func upsample1(_ lane: UnsafeBufferPointer<Float>, x: Int, y: Int, step: Int,
                                            grid: PhotoPixelBounds) -> Float {
        let (bw, bh) = (grid.width, grid.height)
        let u = (Float(x) + 0.5) / Float(step) - 0.5 - Float(grid.left)
        let v = (Float(y) + 0.5) / Float(step) - 0.5 - Float(grid.top)
        let fu = floor(u), fv = floor(v)
        let x0 = min(bw - 1, max(0, Int(fu))), x1 = min(bw - 1, max(0, Int(fu) + 1))
        let y0 = min(bh - 1, max(0, Int(fv))), y1 = min(bh - 1, max(0, Int(fv) + 1))
        let tx = u - fu, ty = v - fv
        let top = lane[y0 * bw + x0] * (1 - tx) + lane[y0 * bw + x1] * tx
        let bottom = lane[y1 * bw + x0] * (1 - tx) + lane[y1 * bw + x1] * tx
        return top * (1 - ty) + bottom * ty
    }

    /// `upsample` of the foreground estimate's eight lanes.
    @inline(__always) static func upsample8(_ lanes: UnsafeBufferPointer<Float>, x: Int, y: Int, step: Int,
                                            grid: PhotoPixelBounds) -> SIMD8<Float> {
        let (bw, bh) = (grid.width, grid.height)
        let count = bw * bh
        let u = (Float(x) + 0.5) / Float(step) - 0.5 - Float(grid.left)
        let v = (Float(y) + 0.5) / Float(step) - 0.5 - Float(grid.top)
        let fu = floor(u), fv = floor(v)
        let x0 = min(bw - 1, max(0, Int(fu))), x1 = min(bw - 1, max(0, Int(fu) + 1))
        let y0 = min(bh - 1, max(0, Int(fv))), y1 = min(bh - 1, max(0, Int(fv) + 1))
        let tx = u - fu, ty = v - fv
        var result = SIMD8<Float>.zero
        for k in 0..<8 {
            let base = k * count
            let top = lanes[base + y0 * bw + x0] * (1 - tx) + lanes[base + y0 * bw + x1] * tx
            let bottom = lanes[base + y1 * bw + x0] * (1 - tx) + lanes[base + y1 * bw + x1] * tx
            result[k] = top * (1 - ty) + bottom * ty
        }
        return result
    }

    @inline(__always) static func sharpen(_ q: [Float], column: Int, row: Int, width: Int, height: Int) -> Float {
        let i = row * width + column
        let value = q[i]
        guard value > 0, value < 1 else { return value }
        let left = column > 0 ? q[i - 1] : value, right = column + 1 < width ? q[i + 1] : value
        let up = row > 0 ? q[i - width] : value, down = row + 1 < height ? q[i + width] : value
        let gx = (right - left) * 0.5, gy = (down - up) * 0.5
        let gradient = (gx * gx + gy * gy).squareRoot()
        // The ramp across this pixel is 1 / gradient pixels wide.
        guard gradient * ramp < 1 else { return value }
        guard gradient > 0 else { return value < 0.5 ? 0 : value > 0.5 ? 1 : 0.5 }
        return min(1, max(0, 0.5 + (value - 0.5) / (ramp * gradient)))
    }

    /// Mean over each clamped (2r + 1)² window, separable: rows, then columns. Taps add in the GPU's order.
    static func box(_ channels: inout [Float], lanes: Int, width: Int, height: Int, radius: Int) {
        let count = width * height
        var rows = [Float](repeating: 0, count: channels.count)
        rows.withUnsafeMutableBufferPointer { buffer in
            let output = UncheckedSendableBuffer(buffer)
            channels.withUnsafeMutableBufferPointer { source in
                let input = UncheckedSendableBuffer(source)
                DispatchQueue.concurrentPerform(iterations: lanes * height) { job in
                    let row = (job / height) * count + (job % height) * width
                    let values = input.buffer.baseAddress! + row, result = output.buffer.baseAddress! + row
                    for x in 0..<width {
                        let lo = max(0, x - radius), hi = min(width - 1, x + radius)
                        var sum: Float = 0
                        for k in lo...hi { sum += values[k] }
                        result[x] = sum / Float(hi - lo + 1)
                    }
                }
            }
        }
        channels.withUnsafeMutableBufferPointer { buffer in
            let output = UncheckedSendableBuffer(buffer)
            rows.withUnsafeMutableBufferPointer { source in
                let input = UncheckedSendableBuffer(source)
                DispatchQueue.concurrentPerform(iterations: lanes * height) { job in
                    let base = (job / height) * count, y = job % height
                    let lo = max(0, y - radius), hi = min(height - 1, y + radius)
                    let values = input.buffer.baseAddress! + base, result = output.buffer.baseAddress! + base + y * width
                    for x in 0..<width {
                        var sum: Float = 0
                        for k in lo...hi { sum += values[k * width + x] }
                        result[x] = sum / Float(hi - lo + 1)
                    }
                }
            }
        }
    }
}

// BX-39 (BB-D30): the photo's own colour at the occluder's partially covering pixels.
//
// An edge pixel of the photo mixes its foreground with whatever lay behind it, I = αF + (1 − α)B. Composited over a
// virtual object by the matte alone, the background in B (a pug's wall) stays in front of the object as a light fringe.
// Mature matting tools fix this in two steps, which this follows. First the coverage near the edge comes from colour
// (Photoshop's edge detection radius, a trimap's unknown band): the refined edge squeezes the photo's soft fur ramp
// into a pixel, so in a band of two depth cells around it a pixel's coverage is its position between the local
// background and foreground colours, where those differ and the pixel lies between them. Then "Decontaminate Colors":
// the foreground colour F is estimated and composited over the object instead of the pixel. The estimate is the
// blur-fusion estimator of Forte and Pitié (2021, "Approximate Fast Foreground Colour Estimation"): with window means
// F̂ = mean(αI) / mean(α) and B̂ = mean((1 − α)I) / mean(1 − α), F = F̂ + α(I − αF̂ − (1 − α)B̂); a wide pass on the
// photo, then a narrow one on the wide pass's F and B̂. F stays between the pixel and its local foreground mean, so a
// matte that is off by a pixel cannot invent a colour or ring along a solid edge.

/// The foreground colour estimate over a matte's region: the automatic matte and the narrow pass's window means.
struct PhotoOcclusionForeground: Sendable {
    /// Lanes per block: α, α·F (rgb), 1 − α, (1 − α)·B (rgb).
    static let laneCount = 8
    /// A window side with less mean weight than this has no samples; its mean falls back to the pixel itself.
    static let minimumWeight: Float = 1e-6

    let region: PhotoPixelBounds
    let step: Int
    let grid: PhotoPixelBounds
    /// The automatic matte (edge refinement and measured blur, before painting): the photo's own coverage.
    let alpha: [Float]
    /// The narrow pass's box-filtered block means, channel-major.
    let lanes: [Float]

    /// A window mean from its weight and weighted colour lanes, or the pixel itself without samples.
    @inline(__always) static func windowMean(_ l: SIMD4<Float>, pixel: SIMD3<Float>) -> SIMD3<Float> {
        l[0] > minimumWeight ? SIMD3(l[1], l[2], l[3]) / l[0] : pixel
    }

    /// The blur-fusion foreground and the window background of one pixel from its upsampled lanes.
    @inline(__always) static func estimate(_ l: SIMD8<Float>, alpha a: Float, pixel: SIMD3<Float>)
        -> (foreground: SIMD3<Float>, background: SIMD3<Float>) {
        let mean = windowMean(l.lowHalf, pixel: pixel)
        let background = windowMean(l.highHalf, pixel: pixel)
        let residual = pixel - a * mean - (1 - a) * background
        let foreground = mean + a * residual
        return (simd_clamp(foreground, simd_min(pixel, mean), simd_max(pixel, mean)), background)
    }

    /// Squared colour separation (linear) at which the two sides' colours set half of the coverage.
    static let separation: Float = 0.01

    /// The coverage of a pixel near the refined edge `q` from colour: its position on the line from the wide window's
    /// background colour B̂ to its foreground colour F̂, as the sampling matting methods estimate α in a trimap's unknown
    /// band. It takes over in proportion to how near the pixel is to the edge (`band`, the edge's mean over the band
    /// window, 0.5 on the edge), how far apart F̂ and B̂ are, how well the pixel lies on their line, and how far within
    /// it; elsewhere the refined edge stays. The GPU's `matteCoverage` computes the same.
    @inline(__always) static func coverage(_ l: SIMD8<Float>, band m: Float, edge q: Float, pixel: SIMD3<Float>) -> Float {
        let fa = l[0], ba = l[4]
        guard fa > minimumWeight, ba > minimumWeight else { return q }
        let foreground = SIMD3(l[1], l[2], l[3]) / fa, background = SIMD3(l[5], l[6], l[7]) / ba
        let axis = foreground - background
        let spread = simd_dot(axis, axis)
        guard spread > 0 else { return q }
        let offset = pixel - background
        let along = simd_dot(offset, axis) / spread
        let across = offset - along * axis
        let distortion = simd_dot(across, across)
        let outside = max(0, max(-along, along - 1))
        let closeness = min(1, max(0, 2 - 2 * abs(2 * m - 1)))
        let weight = closeness * (spread / (spread + separation)) * (spread / (spread + 4 * distortion)) *
            min(1, max(0, 1 - 2 * outside)) * min(1, max(0, 20 * min(fa, ba)))
        return q + weight * (min(1, max(0, along)) - q)
    }

    /// The share c of the foreground colour in the composite at matte target t with photo coverage α. Without paint
    /// (t = α) the pixel becomes αF + (1 − α)·object. Paint that hides more (t > α) adds the photo's own background
    /// up to the plate itself at t = 1; paint that reveals (t < α) thins the foreground to t.
    @inline(__always) static func weight(target t: Float, alpha a: Float) -> Float {
        t <= a ? t : a * (1 - t) / (1 - a)
    }

    /// The decontaminated foreground at a frame pixel and its share c of the composite, where the photo there partly
    /// covers the object. Adding c · (F − plate) to the composite moves that share of the plate to its foreground.
    func decontaminate(pixel: Int, frameWidth: Int, target: Float, plate: SIMD4<Float>) -> (weight: Float, color: SIMD4<Float>)? {
        let x = pixel % frameWidth, y = pixel / frameWidth
        let local = (y - region.top) * region.width + x - region.left
        let a = alpha[local]
        guard a > 0, a < 1 else { return nil }
        let c = Self.weight(target: target, alpha: a)
        guard c > 0 else { return nil }
        let l = lanes.withUnsafeBufferPointer { PhotoOcclusionEdgeGuide.upsample8($0, x: x, y: y, step: step, grid: grid) }
        let f = Self.estimate(l, alpha: a, pixel: SIMD3(plate.x, plate.y, plate.z)).foreground
        return (c, SIMD4(f, plate.w))
    }
}
