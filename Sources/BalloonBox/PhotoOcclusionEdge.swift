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
    private static func box(_ channels: inout [Float], lanes: Int, width: Int, height: Int, radius: Int) {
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
