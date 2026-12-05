import simd

/// The neck every inflatable family shares (BX-44, 2026-12-05). The Donut D20 v5 and Treble handoffs carry the same
/// neck in all four approved states, identical to the micrometre; Round v11's was authored on its own (shorter, and a
/// thin cone at MAX), so Round's four endpoints take this one instead. Heights are above the outer bottom of the rolled
/// lip, radii to the wall's midsurface, metres. Values were measured on both handoffs' approved meshes.
enum CommonNeck {
    private static let mm = 1e-3

    /// P and Normal: a tube of this radius from the lip up to `tubeTop`, where each family's own flare begins.
    static let tubeRadius = 5.40e-3
    static let tubeTop = 21.5e-3
    /// MAX: from the lip the wall runs out almost flat, rounds up into a tube of `maxTubeRadius` by 60 mm and holds it to
    /// about `maxTubeTop`.
    static let maxTubeRadius = 55.35e-3
    static let maxTubeTop = 145e-3
    /// The MAX dome's underside, (radius, height) in millimetres; the wall is 3 µm thick there.
    private static let maxDome: [SIMD2<Double>] = [
        [20, 4.248], [25, 6.510], [28, 8.169], [31, 9.978], [34, 12.240], [37, 14.652], [40, 17.517], [43, 20.984],
        [46, 25.055], [49, 30.030], [51, 34.100], [53, 39.527],
    ]
    /// D: the neck lies flat. Height, half width and half thickness of the outer wall in millimetres; held to
    /// `deflatedTop`.
    private static let deflatedSection: [SIMD3<Double>] = [
        [1.0, 5.535, 5.535], [2, 5.74, 5.46], [3, 6.23, 5.11], [4, 6.91, 4.34], [5, 7.58, 3.32], [6, 8.08, 2.28],
        [7, 8.33, 1.47], [8, 8.42, 1.01], [10, 8.42, 0.94],
    ]
    static let deflatedTop = 22e-3
    /// Unstretched wall thickness: the midsurface lies half of it inside the outer wall.
    private static let wall = 0.271e-3

    // MARK: Round's meridians

    /// A Round meridian (ring means, attachment ring to pole, (r, z) in metres) as a smooth curve with the shared neck in
    /// place of its own.
    /// `lipBottom` is the height of the lip's outer bottom. At P and Normal the body is lifted so that it widens past the
    /// tube where the tube ends; at MAX Round's own flare already meets the tube there and stays. Returns the lift.
    static func splice(_ rings: [SIMD2<Double>], at endpoint: RoundOpenSource.Endpoint,
                       lipBottom: Double) -> (curve: [SIMD2<Double>], lift: Double) {
        // Round's rings are up to 30 mm apart over the body; a curve through them, not a polygon, is the shape.
        let meridian = centripetal(rings, spacing: 0.5 * mm)
        let isMax = endpoint == .max
        let radius = isMax ? maxTubeRadius : tubeRadius
        let equator = meridian.indices.max { meridian[$0].x < meridian[$1].x }!
        guard equator > 4,
              let widening = (3..<equator).first(where: { meridian[$0].x >= radius * 1.05 }),
              let crossing = (0..<equator).first(where: { meridian[$0].x >= radius - 1e-9 }) else {
            return (smoothed(meridian), 0)
        }
        let lift = isMax ? 0 : Swift.max(0, lipBottom + tubeTop - meridian[widening].y)
        var body = meridian[crossing...equator].map { $0 + SIMD2(0, lift) }
        for i in 1..<body.count { body[i].y = Swift.max(body[i].y, body[i - 1].y + 1e-9) }

        var curve: [SIMD2<Double>] = [meridian[0]]
        if isMax {
            // Over the lip: from the attachment ring, going up, round into the dome's underside.
            let start = meridian[0], end = SIMD2(maxDome[0].x * mm, lipBottom + maxDome[0].y * mm)
            let tangent = simd_normalize(maxDome[1] - maxDome[0])
            let length = simd_distance(start, end)
            curve = quinticHermite(start, SIMD2(0, length), end, length * tangent, count: 16)
            curve += maxDome.dropFirst().map { SIMD2($0.x * mm, lipBottom + $0.y * mm) }
            // The underside eases into the tube with a cubic contact, so the curvature reaches zero at 60 mm.
            for h in stride(from: 40.5, through: 60.0, by: 0.5) {
                curve.append(SIMD2((55.35 - 3.2e-4 * pow(60 - h, 2.95)) * mm, lipBottom + h * mm))
            }
        }
        // Above it the wall is the larger of the tube and the body: a C2 smooth maximum at MAX, where Round's flare
        // crosses the tube at an angle; a plain one at P and Normal, where Round's own neck leaves the tube tangentially.
        let blend = isMax ? 14 * mm : 0
        let slope = (body[3].x - body[0].x) / Swift.max(body[3].y - body[0].y, 1e-12)
        var k = 0
        var z = curve.last!.y + 0.25 * mm
        while z < body.last!.y {
            let own: Double
            if z <= body[0].y {
                own = body[0].x - slope * (body[0].y - z)
            } else {
                while k < body.count - 2 && body[k + 1].y < z { k += 1 }
                let t = (z - body[k].y) / Swift.max(body[k + 1].y - body[k].y, 1e-15)
                own = body[k].x + Swift.min(Swift.max(t, 0), 1) * (body[k + 1].x - body[k].x)
            }
            curve.append(SIMD2(smoothMaximum(radius, own, blend), z))
            z += 0.25 * mm
        }
        curve += meridian[equator...].map { $0 + SIMD2(0, lift) }
        return (smoothed(curve), lift)
    }

    /// Round's deflated membrane rings (attachment ring up, each ordered by azimuth) with the shared flat neck. Rings up
    /// to where Round's own neck widens are stretched up by the same rule as P and laid flat; a 10 mm band above eases
    /// into Round's own rings, lifted.
    static func spliceDeflated(_ rings: [[SIMD3<Double>]], pole: SIMD3<Double>,
                               lipBottom: Double) -> (rings: [[SIMD3<Double>]], pole: SIMD3<Double>) {
        let means = rings.map(RoundOpenSource.meanRadiusAndHeight)
        guard means.count > 8, let widening = (3..<means.count).first(where: { means[$0].x >= tubeRadius * 1.05 }) else {
            return (rings, pole)
        }
        let lift = Swift.max(0, lipBottom + tubeTop - means[widening].y)
        let z0 = means[0].y, zw = means[widening].y
        let stretch = (zw + lift - z0) / Swift.max(zw - z0, 1e-9)
        let band = 10 * mm
        let top = section(at: deflatedTop)
        return (rings.enumerated().map { k, ring in
            let centre = ring.reduce(SIMD3<Double>.zero, +) / Double(ring.count)
            if k < widening {
                let z = z0 + (means[k].y - z0) * stretch
                let half = section(at: z - lipBottom)
                return ring.map { p in
                    let q = stadium(half, angle: atan2(p.y - centre.y, p.x - centre.x))
                    return SIMD3(centre.x + q.x, centre.y + q.y, z)
                }
            }
            let lifted = ring.map { $0 + SIMD3(0, 0, lift) }
            let height = means[k].y + lift - lipBottom
            guard height < deflatedTop + band else { return lifted }
            let w = smoothstep((height - deflatedTop) / band)
            return lifted.map { p in
                let q = stadium(top, angle: atan2(p.y - centre.y, p.x - centre.x))
                return SIMD3(centre.x + q.x, centre.y + q.y, p.z) * (1 - w) + p * w
            }
        }, pole + SIMD3(0, 0, lift))
    }

    // MARK: Between Normal and MAX

    /// The neck between Normal and MAX (BX-44, BB-D45). Normal holds a thin tube that turns into the body's flare, MAX a
    /// dome that rounds up into a wide tube, and the same latex lies at quite different places along the two: Normal's
    /// tube becomes MAX's dome. Blended point for point, Normal's bend and MAX's land on the same latex and fold the
    /// blend into two pieces (a bulb on a cone). Instead each point of the latex goes to the same fraction of the neck's
    /// length on both curves, moving from its fraction along Normal to its fraction along MAX; both curves are smooth
    /// there, so every blend of them is.
    struct Profile: Sendable {
        /// Normal's and MAX's neck, (radius, height), at evenly spaced fractions of their length, lip first.
        private let normal: [SIMD2<Double>]
        private let max: [SIMD2<Double>]
        private static let samples = 400

        /// The profile of two curves through the same points of the latex, lip first, and each point's fraction of the
        /// length along each (x Normal, y MAX).
        static func make(normal: [SIMD2<Double>], max: [SIMD2<Double>]) -> (profile: Profile, fractions: [SIMD2<Double>]) {
            let (n, nf) = even(normal), (m, mf) = even(max)
            return (Profile(normal: n, max: m), zip(nf, mf).map { SIMD2($0, $1) })
        }

        private init(normal: [SIMD2<Double>], max: [SIMD2<Double>]) {
            self.normal = normal
            self.max = max
        }

        /// The point at `fraction` of the length on Normal (`toMax` 0), on MAX (1), or blended between them.
        func point(at fraction: Double, toMax w: Double) -> SIMD2<Double> {
            let u = Swift.min(Swift.max(fraction, 0), 1) * Double(Self.samples)
            let i = Swift.min(Int(u), Self.samples - 1), t = u - Double(i)
            let a = normal[i] + t * (normal[i + 1] - normal[i]), b = max[i] + t * (max[i + 1] - max[i])
            return a + w * (b - a)
        }

        /// The curve at evenly spaced fractions of its length, and each of its points' fractions.
        private static func even(_ curve: [SIMD2<Double>]) -> ([SIMD2<Double>], [Double]) {
            var length = [0.0]
            for i in curve.indices.dropFirst() { length.append(length[i - 1] + simd_distance(curve[i], curve[i - 1])) }
            let total = Swift.max(length.last!, 1e-12)
            var k = 0
            let points = (0...samples).map { j -> SIMD2<Double> in
                let s = Double(j) / Double(samples) * total
                while k < curve.count - 2 && length[k + 1] < s { k += 1 }
                guard curve.count > 1 else { return curve[0] }
                let t = Swift.min(Swift.max((s - length[k]) / Swift.max(length[k + 1] - length[k], 1e-15), 0), 1)
                return curve[k] + t * (curve[k + 1] - curve[k])
            }
            return (points, length.map { $0 / total })
        }
    }

    // MARK: Helpers

    /// Midsurface half width and half thickness of the flat neck at a height above the lip's bottom.
    private static func section(at height: Double) -> SIMD2<Double> {
        let h = height / mm
        let table = deflatedSection
        var outer = SIMD2(table.last!.y, table.last!.z)
        if h <= table[0].x {
            outer = SIMD2(table[0].y, table[0].z)
        } else if let i = table.indices.dropFirst().first(where: { table[$0].x >= h }) {
            let t = (h - table[i - 1].x) / (table[i].x - table[i - 1].x)
            outer = SIMD2(table[i - 1].y, table[i - 1].z) + t * SIMD2(table[i].y - table[i - 1].y, table[i].z - table[i - 1].z)
        }
        return (outer * mm - wall / 2)
    }

    /// Where a ray from the centre at `angle` meets a stadium (flat sides, round ends) of half width x and half
    /// thickness y.
    private static func stadium(_ half: SIMD2<Double>, angle: Double) -> SIMD2<Double> {
        let b = Swift.min(half.y, half.x), straight = half.x - b
        let d = SIMD2(cos(angle), sin(angle))
        if abs(d.y) > 1e-12 {
            let t = b / abs(d.y)
            if abs(t * d.x) <= straight { return t * d }
        }
        let c = SIMD2((d.x >= 0 ? 1.0 : -1.0) * straight, 0)
        let along = simd_dot(d, c)
        let t = along + (along * along - simd_length_squared(c) + b * b).squareRoot()
        return t * d
    }

    /// The larger of two values, rounded over a width `k` with a cubic so it stays twice differentiable (zero `k`: plain).
    static func smoothMaximum(_ a: Double, _ b: Double, _ k: Double) -> Double {
        guard k > 0 else { return Swift.max(a, b) }
        let h = Swift.max(k - abs(a - b), 0) / k
        return Swift.max(a, b) + h * h * h * k / 6
    }

    private static func smoothstep(_ x: Double) -> Double {
        let t = Swift.min(Swift.max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Points of the quintic Hermite segment with the given ends and derivatives and zero second derivatives at both
    /// ends, so it joins straight neighbours with continuous curvature. Includes the start, not the end.
    private static func quinticHermite(_ p0: SIMD2<Double>, _ d0: SIMD2<Double>, _ p1: SIMD2<Double>, _ d1: SIMD2<Double>,
                                       count: Int) -> [SIMD2<Double>] {
        (0..<count).map { i in
            let s = Double(i) / Double(count)
            let s3 = s * s * s, s4 = s3 * s, s5 = s4 * s
            let h0 = 1 - 10 * s3 + 15 * s4 - 6 * s5, h1 = s - 6 * s3 + 8 * s4 - 3 * s5
            let h4 = -4 * s3 + 7 * s4 - 3 * s5, h5 = 10 * s3 - 15 * s4 + 6 * s5
            return h0 * p0 + h1 * d0 + h4 * d1 + h5 * p1
        }
    }

    /// A centripetal Catmull–Rom curve through the points (Yuksel et al. 2011: no cusps or overshoot where the spacing
    /// changes, as it does from Round's dense lower rings to its sparse body), sampled at most `spacing` apart. The ends
    /// continue straight.
    static func centripetal<V: SIMD>(_ input: [V], spacing: Double) -> [V] where V.Scalar == Double {
        var points: [V] = []
        for p in input where points.last.map({ distance($0, p) > 1e-7 }) ?? true { points.append(p) }
        guard points.count > 2 else { return points }
        var result: [V] = []
        let n = points.count
        for i in 0..<(n - 1) {
            let p1 = points[i], p2 = points[i + 1]
            let p0 = i > 0 ? points[i - 1] : 2 * p1 - p2
            let p3 = i + 2 < n ? points[i + 2] : 2 * p2 - p1
            let pieces = Swift.max(1, Int((distance(p1, p2) / spacing).rounded(.up)))
            for k in 0..<pieces { result.append(centripetal(p0, p1, p2, p3, at: Double(k) / Double(pieces))) }
        }
        result.append(points[n - 1])
        return result
    }

    /// The point a fraction `u` of the way from `p1` to `p2` on the centripetal Catmull–Rom segment (Barry–Goldman).
    static func centripetal<V: SIMD>(_ p0: V, _ p1: V, _ p2: V, _ p3: V, at u: Double) -> V where V.Scalar == Double {
        let t1 = Swift.max(distance(p0, p1).squareRoot(), 1e-9)
        let t2 = t1 + Swift.max(distance(p1, p2).squareRoot(), 1e-9)
        let t3 = t2 + Swift.max(distance(p2, p3).squareRoot(), 1e-9)
        let t = t1 + u * (t2 - t1)
        let a1 = ((t1 - t) / t1) * p0 + (t / t1) * p1
        let a2 = ((t2 - t) / (t2 - t1)) * p1 + ((t - t1) / (t2 - t1)) * p2
        let a3 = ((t3 - t) / (t3 - t2)) * p2 + ((t - t2) / (t3 - t2)) * p3
        let b1 = ((t2 - t) / t2) * a1 + (t / t2) * a2
        let b2 = ((t3 - t) / (t3 - t1)) * a2 + ((t - t1) / (t3 - t1)) * a3
        return ((t2 - t) / (t2 - t1)) * b1 + ((t - t1) / (t2 - t1)) * b2
    }

    private static func distance<V: SIMD>(_ a: V, _ b: V) -> Double where V.Scalar == Double {
        ((b - a) * (b - a)).sum().squareRoot()
    }

    /// A smooth curve through the points, resampled every half millimetre and smoothed (Taubin λ|μ, ends held) so the
    /// curvature has no steps where the splice joins pieces, without shrinking it; then resampled every millimetre.
    static func smoothed(_ input: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let curve = centripetal(input, spacing: 0.5 * mm)
        var length = 0.0
        for i in 1..<curve.count { length += simd_distance(curve[i], curve[i - 1]) }
        var points = RoundOpenInflation.resample(curve, count: Swift.max(16, Int((length / (0.5 * mm)).rounded())))
        for _ in 0..<30 {
            for factor in [0.5, -0.53] {
                let previous = points
                for i in 1..<(points.count - 1) {
                    points[i] = previous[i] + factor * ((previous[i - 1] + previous[i + 1]) / 2 - previous[i])
                }
            }
        }
        return RoundOpenInflation.resample(points, count: Swift.max(16, Int((length / mm).rounded())))
    }
}
