import Foundation

enum CameraLensRender {
    static let previewBandLimit = 21

    // Constant-weight horizontal spans cover one row at full quality and can
    // cover a band of adjacent rows in the editing preview.
    private struct Span {
        let rows: Range<Int>
        let first: Int
        let end: Int
        var weight: Double
    }

    private struct Key: Hashable {
        let radius: Int
        let fieldX: Int
        let fieldY: Int
    }

    private static func kernel(_ key: Key, _ lens: CameraLensSettings, preview: Bool) -> [Span] {
        let radius = abs(key.radius)
        let pupil = CameraBokehPupil(bladeCount: lens.bladeCount, softness: Float(lens.softness),
                                     rim: Float(lens.rim), catsEye: Float(lens.catsEye),
                                     rotationRadians: Float(lens.rotationRadians),
                                     field: SIMD2(Float(key.fieldX), Float(key.fieldY)) / 4,
                                     defocusSign: key.radius > 0 ? 1 : -1)
        var result: [Span] = []
        var sum = 0.0
        let size = radius * 2 + 1
        // Keep the precise horizontal outline and reuse a sample across a few
        // adjacent rows for wide preview pupils. Round to symmetric band edges.
        let bands = preview ? min(size, previewBandLimit) : size
        for band in 0..<bands {
            let top = (band * size + bands / 2) / bands - radius
            let bottom = ((band + 1) * size + bands / 2) / bands - radius
            let y = Float(top + bottom - 1) / 2
            var previous = 0, start = -radius
            for x in -radius...(radius + 1) {
                let p = SIMD2(Float(x), y) / (Float(radius) + 0.5)
                let current = x > radius ? 0 : Int((32 * pupil.weight(at: p)).rounded())
                if current != previous {
                    if previous > 0 {
                        result.append(Span(rows: top..<bottom, first: start, end: x, weight: Double(previous)))
                        sum += Double(previous * (x - start) * (bottom - top))
                    }
                    previous = current
                    start = x
                }
            }
        }
        for i in result.indices { result[i].weight /= sum }
        return result
    }

    private struct Accumulator {
        var color = SIMD4<Double>.zero
        var weight = 0.0

        mutating func add(_ other: Self) {
            color += other.color
            weight += other.weight
        }
    }

    private static func addSpan(_ color: SIMD4<Double>, weight: Double, start: Int, end: Int,
                                to row: inout [Accumulator]) {
        row[start].color += color
        row[end].color -= color
        row[start].weight += weight
        row[end].weight -= weight
    }

    static func quantizedRadius(_ signed: Double) -> Int8 {
        guard signed.isFinite else { return .min }
        // Bound the pupil footprint for geometry very near the lens.
        return Int8(min(40, max(-40, signed)).rounded())
    }

    /// Source is premultiplied scene-linear RGBA. Relative depth is normalized
    /// inverse depth (1 nearest). An invalid depth sample retains its input pixel.
    static func apply(_ source: [SIMD4<Float>], depth: [Float], relative: Bool,
                      width: Int, height: Int, lens: CameraLensSettings,
                      radii override: [Float]? = nil, gpu: CameraLensGPU? = nil,
                      cancelled: () -> Bool = { false }) -> [SIMD4<Float>]? {
        guard width > 0, height > 0, width <= Int.max / height,
              source.count == width * height, depth.count == source.count,
              override == nil || override?.count == source.count, !cancelled() else { return nil }
        guard lens.isEnabled else { return source }

        let invalid = Int8.min
        var radii = [Int8](repeating: invalid, count: depth.count)
        var halo = 0
        for y in 0..<height {
            if cancelled() { return nil }
            let v = (Double(y) + 0.5) / Double(height)
            for x in 0..<width {
                let index = y * width + x
                let z = Double(depth[index])
                let signed: Double
                if let override {
                    // A composed photograph may contain metric virtual geometry
                    // and a relative-depth receiver. Its owning compositor resolves
                    // each visible sample in its native units, using NaN for holes.
                    signed = Double(override[index])
                } else {
                    guard z.isFinite, relative ? (0...1).contains(z) : z > 0 else { continue }
                    let u = (Double(x) + 0.5) / Double(width)
                    signed = relative
                        ? lens.relativeRadiusPixels(proximity: z, x: u, y: v, width: width, height: height)
                        : lens.metricRadiusPixels(depthMeters: z, x: u, y: v, width: width, height: height)
                }
                let radius = quantizedRadius(signed)
                radii[index] = radius
                if radius != invalid { halo = max(halo, abs(Int(radius))) }
            }
        }
        if let gpu {
            return try? gpu.blur(source, radii: radii, halo: halo, width: width, height: height, lens: lens, simplified: false)
        }
        return scatter(source, radii: radii, halo: halo, width: width, height: height, lens: lens, cancelled: cancelled)
    }

    static func scatter(_ source: [SIMD4<Float>], radii: [Int8], halo: Int, width: Int, height: Int,
                        lens: CameraLensSettings, cancelled: () -> Bool) -> [SIMD4<Float>]? {
        scatter(source, radii: radii, halo: halo, width: width, height: height, lens: lens,
                preview: false, cancelled: cancelled)
    }

    static func scatterPreviewPupil(_ source: [SIMD4<Float>], radii: [Int8], halo: Int, width: Int, height: Int,
                                    lens: CameraLensSettings, cancelled: () -> Bool) -> [SIMD4<Float>]? {
        scatter(source, radii: radii, halo: halo, width: width, height: height, lens: lens,
                preview: halo * 2 + 1 > previewBandLimit, cancelled: cancelled)
    }

    private static func scatter(_ source: [SIMD4<Float>], radii: [Int8], halo: Int, width: Int, height: Int,
                                lens: CameraLensSettings, preview: Bool, cancelled: () -> Bool) -> [SIMD4<Float>]? {
        guard !cancelled() else { return nil }
        guard halo > 0 else { return source }
        let invalid = Int8.min
        let diagonal = hypot(Double(width), Double(height))
        let useField = lens.catsEye != 0 || lens.rotationRadians != 0
        func field(_ coordinate: Int, dimension: Int) -> Int {
            useField ? Int(((Double(2 * coordinate + 1 - dimension) / diagonal) * 4).rounded()) : 0
        }
        let fieldX = (0..<width).map { field($0, dimension: width) }
        let fieldY = (0..<height).map { field($0, dimension: height) }
        let boost = Float(lens.highlightBoost)
        var kernels: [Key: [Span]] = [:]
        var output = source
        let stride = width + 1
        let stripeHeight = 64
        for top in Swift.stride(from: 0, to: height, by: stripeHeight) {
            let bottom = min(height, top + stripeHeight)
            var near = [Accumulator](repeating: .init(), count: stride * (bottom - top))
            var far = [Accumulator](repeating: .init(), count: near.count)
            // Extend the input at the frame border so coverage stays normalized
            // even when a near object occupies the entire corner.
            for sy in (top - halo)..<(bottom + halo) {
                if cancelled() { return nil }
                let iy = min(height - 1, max(0, sy))
                for sx in -halo..<(width + halo) {
                    let ix = min(width - 1, max(0, sx))
                    let i = iy * width + ix
                    let r = Int(radii[i])
                    guard r != 0, r != Int(invalid), sx + abs(r) >= 0,
                          sx - abs(r) < width, sy + abs(r) >= top, sy - abs(r) < bottom else { continue }
                    let key = Key(radius: r, fieldX: fieldX[ix], fieldY: fieldY[iy])
                    let spans: [Span]
                    if let cached = kernels[key] { spans = cached }
                    else {
                        spans = kernel(key, lens, preview: preview)
                        kernels[key] = spans
                    }
                    var pixel = source[i]
                    if boost > 0, pixel.w > 0 {
                        let rgb = SIMD3(pixel.x, pixel.y, pixel.z) / pixel.w
                        let lit = CameraBokehPupil.boosted(rgb, amount: boost) * pixel.w
                        pixel = SIMD4(lit, pixel.w)
                    }
                    let color = SIMD4<Double>(pixel)
                    for span in spans {
                        let first = max(top, sy + span.rows.lowerBound)
                        let last = min(bottom, sy + span.rows.upperBound)
                        guard last > first else { continue }
                        let x0 = max(0, sx + span.first), x1 = min(width, sx + span.end)
                        guard x1 > x0 else { continue }
                        let start = (first - top) * stride + x0, end = (first - top) * stride + x1
                        let weighted = color * span.weight
                        if r > 0 {
                            addSpan(weighted, weight: span.weight, start: start, end: end, to: &near)
                        } else {
                            addSpan(weighted, weight: span.weight, start: start, end: end, to: &far)
                        }
                        // Close the band in the vertical prefix sum. A band
                        // clipped to the bottom of this stripe needs no closing row.
                        if preview && last < bottom {
                            let offset = (last - first) * stride
                            if r > 0 {
                                addSpan(-weighted, weight: -span.weight, start: start + offset, end: end + offset, to: &near)
                            } else {
                                addSpan(-weighted, weight: -span.weight, start: start + offset, end: end + offset, to: &far)
                            }
                        }
                    }
                }
            }
            for y in top..<bottom {
                var n = Accumulator(), f = Accumulator()
                for x in 0..<width {
                    let p = (y - top) * stride + x, i = y * width + x
                    if preview && y > top {
                        let previousNear = near[p - stride], previousFar = far[p - stride]
                        near[p].add(previousNear)
                        far[p].add(previousFar)
                    }
                    n.add(near[p])
                    f.add(far[p])
                    let r = radii[i]
                    guard r != invalid else { continue }
                    var base = source[i]
                    if r != 0, f.weight > 1e-8 {
                        base = SIMD4<Float>(f.color / f.weight)
                    }
                    if n.weight > 1e-8 {
                        let foreground = SIMD4<Float>(n.color / n.weight)
                        if r > 0, f.weight <= 1e-8, n.weight < 0.999999 {
                            // A single depth layer has no hidden background. Use
                            // the nearest visible sharp surface behind this edge.
                            base = sharpBackdrop(x, y, Int(r), width, height, radii, source) ?? foreground
                        }
                        let coverage = Float(min(1, n.weight))
                        base = foreground * coverage + base * (1 - coverage)
                    }
                    output[i] = base
                }
            }
        }
        return output
    }

    /// The scatter's kernels for the GPU gather (BX-41): every (radius, field) the frame uses, its spans expanded to
    /// a dense (2R + 1) × (2R + 1) table of weights, and an index of 81 radii × 9 × 9 fields giving each table's
    /// offset (-1 where unused). The spans and their weights are this file's own `kernel`.
    static func denseKernels(radii: [Int8], width: Int, height: Int, lens: CameraLensSettings, preview: Bool)
        -> (index: [Int32], tables: [Float], fieldX: [Int8], fieldY: [Int8]) {
        let diagonal = hypot(Double(width), Double(height))
        let useField = lens.catsEye != 0 || lens.rotationRadians != 0
        func field(_ coordinate: Int, dimension: Int) -> Int {
            useField ? Int(((Double(2 * coordinate + 1 - dimension) / diagonal) * 4).rounded()) : 0
        }
        let fieldX = (0..<width).map { Int8(field($0, dimension: width)) }
        let fieldY = (0..<height).map { Int8(field($0, dimension: height)) }
        // The keys in use, gathered per band of rows.
        let words = (81 * 81 + 63) / 64
        let bands = min(height, 64)
        var used = [UInt64](repeating: 0, count: bands * words)
        used.withUnsafeMutableBufferPointer { storage in
            let bits = UncheckedSendableBuffer(storage)
            DispatchQueue.concurrentPerform(iterations: bands) { band in
                let base = band * words
                for y in (band * height / bands)..<((band + 1) * height / bands) {
                    let fy = Int(fieldY[y])
                    for x in 0..<width {
                        let r = Int(radii[y * width + x])
                        guard r != 0, r != Int(Int8.min) else { continue }
                        let key = ((r + 40) * 9 + Int(fieldX[x]) + 4) * 9 + fy + 4
                        bits.buffer[base + key / 64] |= 1 << UInt64(key % 64)
                    }
                }
            }
        }
        var index = [Int32](repeating: -1, count: 81 * 81)
        var tables: [Float] = []
        for key in 0..<(81 * 81) {
            let word = key / 64, bit = UInt64(1) << UInt64(key % 64)
            guard (0..<bands).contains(where: { used[$0 * words + word] & bit != 0 }) else { continue }
            let radius = key / 81 - 40, fx = (key / 9) % 9 - 4, fy = key % 9 - 4
            let spans = kernel(Key(radius: radius, fieldX: fx, fieldY: fy), lens, preview: preview)
            let r = abs(radius), size = 2 * r + 1
            index[key] = Int32(tables.count)
            var table = [Float](repeating: 0, count: size * size)
            for span in spans {
                for row in span.rows where (-r...r).contains(row) {
                    for column in max(-r, span.first)..<min(r + 1, span.end) {
                        table[(row + r) * size + column + r] = Float(span.weight)
                    }
                }
            }
            tables += table
        }
        return (index, tables, fieldX, fieldY)
    }

    static func sharpBackdrop(_ x: Int, _ y: Int, _ radius: Int, _ width: Int, _ height: Int,
                              _ radii: [Int8], _ source: [SIMD4<Float>]) -> SIMD4<Float>? {
        let directions = [(-1,0), (1,0), (0,-1), (0,1), (-1,-1), (1,-1), (-1,1), (1,1)]
        for step in 1...radius {
            var sum = SIMD4<Float>.zero
            var count: Float = 0
            for (dx, dy) in directions {
                let xx = x + dx * step, yy = y + dy * step
                guard xx >= 0, xx < width, yy >= 0, yy < height else { continue }
                let i = yy * width + xx
                if radii[i] == 0 { sum += source[i]; count += 1 }
            }
            if count > 0 { return sum / count }
        }
        return nil
    }
}
