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
                                     bladeRadians: Float(lens.rotationRadians), swirlRadians: Float(lens.swirlRadians),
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
        // Cat's eye and swirl vary across the frame; the blade angle turns every pupil alike.
        let useField = lens.catsEye != 0 || lens.swirlRadians != 0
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

    /// The scatter's kernels for the GPU gather (BX-41), from this file's own `kernel` spans: every (radius, field) the
    /// frame uses, each kernel row as its nonzero columns in contiguous constant spans (a zero gap inside a row is a
    /// span of weight 0). `index` gives each of 81 radii × 9 × 9 fields its first row (-1 where unused); for each row
    /// and column, `cursor` counts from the row's first span to the span holding the column (or the next one) and to
    /// the first span past it. Layouts are shared with the shader's `KernelRow` and `KernelStep`.
    struct GatherKernels {
        struct Row {
            var lo: Int16 = 1
            var hi: Int16 = 0
            var steps: UInt32 = 0
            var count: UInt32 = 0
            var cursor: UInt32 = 0
            var first: Float = 0
            var last: Float = 0
            var total: Float = 0
            var pad: Float = 0
        }

        struct Step {
            var first: Int16
            var last: Int16
            var weight: Float
            /// The weight minus the previous span's in the row.
            var delta: Float
        }

        var index: [Int32]
        var rows: [Row] = []
        var steps: [Step] = []
        var cursor: [SIMD2<UInt8>] = []
        var fieldX: [Int8]
        var fieldY: [Int8]
    }

    static func gatherKernels(radii: [Int8], width: Int, height: Int, lens: CameraLensSettings,
                              preview: Bool) -> GatherKernels {
        let diagonal = hypot(Double(width), Double(height))
        let useField = lens.catsEye != 0 || lens.swirlRadians != 0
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
        let keys = (0..<(81 * 81)).filter { key in
            let word = key / 64, bit = UInt64(1) << UInt64(key % 64)
            return (0..<bands).contains { used[$0 * words + word] & bit != 0 }
        }
        // Each kernel on its own core, joined in key order.
        var parts = [GatherKernels](repeating: GatherKernels(index: [], fieldX: [], fieldY: []), count: keys.count)
        parts.withUnsafeMutableBufferPointer { storage in
            let output = UncheckedSendableBuffer(storage)
            DispatchQueue.concurrentPerform(iterations: keys.count) { item in
                output.buffer[item] = gatherRows(key: keys[item], lens: lens, preview: preview)
            }
        }
        var result = GatherKernels(index: [Int32](repeating: -1, count: 81 * 81), fieldX: fieldX, fieldY: fieldY)
        result.rows.reserveCapacity(parts.reduce(0) { $0 + $1.rows.count })
        result.steps.reserveCapacity(parts.reduce(0) { $0 + $1.steps.count })
        result.cursor.reserveCapacity(parts.reduce(0) { $0 + $1.cursor.count })
        for (key, part) in zip(keys, parts) {
            result.index[key] = Int32(result.rows.count)
            let steps = UInt32(result.steps.count), cursor = UInt32(result.cursor.count)
            for var row in part.rows {
                row.steps += steps
                row.cursor += cursor
                result.rows.append(row)
            }
            result.steps += part.steps
            result.cursor += part.cursor
        }
        return result
    }

    /// One kernel's rows, steps and cursor, indexed from zero.
    private static func gatherRows(key: Int, lens: CameraLensSettings, preview: Bool) -> GatherKernels {
        let radius = key / 81 - 40, fx = (key / 9) % 9 - 4, fy = key % 9 - 4
        let spans = kernel(Key(radius: radius, fieldX: fx, fieldY: fy), lens, preview: preview)
        let r = abs(radius), size = 2 * r + 1
        var rowSpans = [[Span]](repeating: [], count: size)
        for span in spans {
            for row in span.rows where (-r...r).contains(row) { rowSpans[row + r].append(span) }
        }
        var result = GatherKernels(index: [], fieldX: [], fieldY: [])
        result.rows.reserveCapacity(size)
        result.cursor.reserveCapacity(size * size)
        for spansInRow in rowSpans {
            var row = GatherKernels.Row()
            row.steps = UInt32(result.steps.count)
            row.cursor = UInt32(result.cursor.count + r)
            var previous: Float = 0
            var total = 0.0
            var next: Int?
            for span in spansInRow.sorted(by: { $0.first < $1.first }) {
                let first = max(-r, span.first), last = min(r, span.end - 1)
                guard first <= last else { continue }
                if let next, first > next {
                    result.steps.append(.init(first: Int16(next), last: Int16(first - 1), weight: 0, delta: -previous))
                    previous = 0
                }
                let weight = Float(span.weight)
                result.steps.append(.init(first: Int16(first), last: Int16(last), weight: weight,
                                          delta: weight - previous))
                total += Double(weight) * Double(last - first + 1)
                previous = weight
                next = last + 1
            }
            let start = Int(row.steps), count = result.steps.count - start
            if count > 0 {
                let head = result.steps[start], tail = result.steps[start + count - 1]
                row.lo = head.first
                row.hi = tail.last
                row.count = UInt32(count)
                row.first = head.weight
                row.last = tail.weight
                row.total = Float(total)
            }
            var holding = 0, past = 0
            for column in -r...r {
                while holding < count, Int(result.steps[start + holding].last) < column { holding += 1 }
                while past < count, Int(result.steps[start + past].first) <= column { past += 1 }
                result.cursor.append(SIMD2(UInt8(holding), UInt8(past)))
            }
            result.rows.append(row)
        }
        return result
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
