import Foundation
import simd

/// Donut's and Treble's neck between Normal and MAX (BX-44, BB-D45): the drawn neck, faired.
///
/// From Normal to MAX the drawn surface is the physics plus a correction blended by size. On the neck that blend sits on
/// a physics neck still nearly as thin as Normal's, so the dome MAX's correction adds near the lip shows early as a bulb
/// with a waist above it (Donut), or a small knob just above the lip (Treble): the neck reads as two pieces. Blending the
/// neck from Normal's shape to MAX's instead (as Round's is, `CommonNeck.Profile`) does not fit these two: their bodies
/// do not move along the way from Normal to MAX (Treble's lower body hangs low and rises into MAX's tube only near the
/// end), so a neck on that way meets the body at a crease. So the neck keeps the drawn surface's own course and only
/// its bumps go: in wedges around the mouth's axis, the drawn neck's profile over the latex is smoothed along its length
/// with the lip held, and every vertex moves as its profile did. The move fades out over a band into the body, and to
/// nothing at Normal and at MAX, which stay as approved.
struct ShellOpenNeck: Sendable {
    /// The neck's vertices and, per vertex, the profile nodes around it (two wedges by two depths) and their shares.
    private let vertices: [Int32]
    private let corners: [SIMD4<Int32>]
    private let shares: [SIMD4<Double>]
    /// The vertices the profile reads, and per profile node (wedge by wedge) which of them (by place in that list) and
    /// their weights.
    private let sources: [Int32]
    private let reads: (starts: [Int32], sources: [Int32], weights: [Double])
    /// Per depth, how much of the smoothing the profile takes (1 in the neck, easing to 0 over the band).
    private let fade: [Double]
    private let depths: Int
    /// The mouth's axis (x, y) and the lip's outer bottom (z), handoff axes.
    private let origin: SIMD3<Double>

    static let wedges = 36
    /// How far the latex is from the lip, as its height plus radius on MAX: the neck is up to the tube's top, the band
    /// below that eases out, and the profile reaches on into the body so the smoothing near the top sees both sides.
    static let top = CommonNeck.maxTubeTop + CommonNeck.maxTubeRadius
    static let band = 0.040
    static let reach = top + 0.040
    private static let step = 1e-3
    /// Width of the smoothing along the neck (about a Gaussian's sigma): bumps of a few centimetres go, the neck's course
    /// from lip to body stays.
    static let width = 0.020

    /// `max` is the drawn surface at MAX, which fixes where each vertex lies along the neck; `boundary` marks the cut.
    init?(max: [SIMD3<Double>], boundary: [Bool], neighbours: [[Int32]], centre: SIMD3<Double>, lip: Double) {
        let origin = SIMD3(centre.x, centre.y, lip)
        self.origin = origin
        func depth(_ v: Int) -> Double {
            let d = max[v] - origin
            return (d.x * d.x + d.y * d.y).squareRoot() + d.z
        }
        // From the cut over every vertex not past the reach, so nothing else low on MAX joins.
        var inside = [Bool](repeating: false, count: max.count)
        var front = boundary.indices.filter { boundary[$0] }
        for v in front { inside[v] = true }
        while let v = front.popLast() {
            for j in neighbours[v] where !inside[Int(j)] && depth(Int(j)) <= Self.reach {
                inside[Int(j)] = true
                front.append(Int(j))
            }
        }
        let region = inside.indices.filter { inside[$0] && !boundary[$0] }
        guard region.count > 100, let low = region.map(depth).min() else { return nil }
        let depths = Int(((Self.reach - low) / Self.step).rounded(.up)) + 1
        self.depths = depths
        let wedgeAngle = 2 * Double.pi / Double(Self.wedges)
        func place(_ v: Int) -> (u: Double, k: Double) {
            let d = max[v] - origin
            let azimuth = atan2(d.y, d.x)
            return ((azimuth < 0 ? azimuth + 2 * .pi : azimuth) / wedgeAngle - 0.5,
                    Swift.min(Swift.max((depth(v) - low) / Self.step, 0), Double(depths - 1)))
        }

        // Each profile node reads the vertices near it, weighted by azimuth and depth.
        let (sigmaWedge, sigmaDepth) = (0.5, 1.5)
        var lists = [[(Int32, Double)]](repeating: [], count: Self.wedges * depths)
        for v in region {
            let (u, k) = place(v)
            for b in Int((u - 1.25).rounded(.up))...Int((u + 1.25).rounded(.down)) {
                let da = (u - Double(b)) / sigmaWedge
                let wedge = ((b % Self.wedges) + Self.wedges) % Self.wedges
                for g in Swift.max(0, Int((k - 3.75).rounded(.up)))...Swift.min(depths - 1, Int((k + 3.75).rounded(.down))) {
                    let dd = (k - Double(g)) / sigmaDepth
                    lists[wedge * depths + g].append((Int32(v), Foundation.exp(-0.5 * (da * da + dd * dd))))
                }
            }
        }
        guard lists.allSatisfy({ !$0.isEmpty }) else { return nil }
        sources = region.map(Int32.init)
        var slot = [Int32](repeating: -1, count: max.count)
        for (i, v) in region.enumerated() { slot[v] = Int32(i) }
        var starts: [Int32] = [0], readSources: [Int32] = [], weights: [Double] = []
        for list in lists {
            let total = list.reduce(0) { $0 + $1.1 }
            for (v, w) in list { readSources.append(slot[Int(v)]); weights.append(w / total) }
            starts.append(Int32(readSources.count))
        }
        reads = (starts, readSources, weights)
        fade = (0..<depths).map { g in
            let x = Swift.min(Swift.max((low + Double(g) * Self.step - (Self.top - Self.band)) / Self.band, 0), 1)
            return 1 - x * x * (3 - 2 * x)
        }

        // Each vertex moves as the nodes around it do.
        let moved = region.filter { depth($0) < Self.top }
        vertices = moved.map(Int32.init)
        var corners: [SIMD4<Int32>] = [], shares: [SIMD4<Double>] = []
        for v in moved {
            let (u, k) = place(v)
            let first = Int(u.rounded(.down)), across = u - Double(first)
            let (b0, b1) = (((first % Self.wedges) + Self.wedges) % Self.wedges, (first + 1 + Self.wedges) % Self.wedges)
            let g = Swift.min(Int(k), depths - 2), t = k - Double(g)
            corners.append(SIMD4(Int32(b0 * depths + g), Int32(b0 * depths + g + 1), Int32(b1 * depths + g),
                                 Int32(b1 * depths + g + 1)))
            shares.append(SIMD4((1 - across) * (1 - t), (1 - across) * t, across * (1 - t), across * t))
        }
        self.corners = corners
        self.shares = shares
    }

    /// Fairs the neck of a drawn surface between Normal (`toMax` 0, by size) and MAX (1).
    func apply(to surface: inout [SIMD3<Double>], toMax w: Double) {
        let strength = Swift.min(1, 5 * w * (1 - w))
        guard strength > 0 else { return }
        // The drawn neck's profile, (radius, height) per node.
        let drawn = sources.map { v -> SIMD2<Double> in
            let d = surface[Int(v)] - origin
            return SIMD2((d.x * d.x + d.y * d.y).squareRoot(), d.z)
        }
        // Per wedge, the profile, smoothed along the latex, and how far each node moves.
        var move = [SIMD2<Double>](repeating: .zero, count: Self.wedges * depths)
        let (depths, reads, fade) = (depths, reads, fade)
        let radius = Int((Self.width / Self.step).rounded())
        move.withUnsafeMutableBufferPointer { buffer in
            let out = ShellOpenDisplay.Rows(base: buffer.baseAddress!)
            DiagnosticParallel.perform(iterations: Self.wedges) { b in
                let row = (0..<depths).map { g -> SIMD2<Double> in
                    let node = b * depths + g
                    var sum = SIMD2<Double>.zero
                    for k in Int(reads.starts[node])..<Int(reads.starts[node + 1]) { sum += reads.weights[k] * drawn[Int(reads.sources[k])] }
                    return sum
                }
                let smoothed = Self.smoothed(row, radius: radius)
                for g in 0..<depths { out.base[b * depths + g] = strength * fade[g] * (smoothed[g] - row[g]) }
            }
        }
        for (i, v) in vertices.enumerated() {
            let c = corners[i], s = shares[i]
            let x: SIMD2<Double> = s.x * move[Int(c.x)]
            let y: SIMD2<Double> = s.y * move[Int(c.y)]
            let z: SIMD2<Double> = s.z * move[Int(c.z)]
            let w: SIMD2<Double> = s.w * move[Int(c.w)]
            let m = x + y + z + w
            let p = surface[Int(v)]
            let d = SIMD2(p.x - origin.x, p.y - origin.y)
            let r = simd_length(d)
            let outward = r > 1e-9 ? d / r : .zero
            surface[Int(v)] = p + SIMD3(m.x * outward.x, m.x * outward.y, m.y)
        }
    }

    /// Three passes of a running mean `radius` nodes either side, together about a Gaussian of that sigma, with the
    /// first node held: below it the row continues as its mirror image through that node, above its last node as that
    /// node.
    private static func smoothed(_ row: [SIMD2<Double>], radius: Int) -> [SIMD2<Double>] {
        let pad = 3 * radius + 1, n = row.count
        var x = (0..<(n + 2 * pad)).map { i -> SIMD2<Double> in
            let j = i - pad
            if j < 0 { return 2 * row[0] - row[Swift.min(-j, n - 1)] }
            return row[Swift.min(j, n - 1)]
        }
        var prefix = [SIMD2<Double>](repeating: .zero, count: x.count + 1)
        for _ in 0..<3 {
            for i in x.indices { prefix[i + 1] = prefix[i] + x[i] }
            for i in x.indices {
                let (a, b) = (Swift.max(0, i - radius), Swift.min(x.count - 1, i + radius))
                x[i] = (prefix[b + 1] - prefix[a]) / Double(b - a + 1)
            }
        }
        return Array(x[pad..<(pad + n)])
    }
}
