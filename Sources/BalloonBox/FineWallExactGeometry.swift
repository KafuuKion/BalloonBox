// Exact arithmetic for finite IEEE binary values used by the fine wall proof.
// Values are signed base-2^32 integers times 2^exponent. No operation rounds.
private struct Dyadic: Comparable {
    let sign: Int
    let exponent: Int
    let words: [UInt32]

    static let zero = Self(sign: 0, exponent: 0, words: [])

    init(_ value: Double) {
        let bits = value.bitPattern
        let encodedExponent = Int((bits >> 52) & 0x7ff)
        var significand = bits & 0x000f_ffff_ffff_ffff
        if encodedExponent != 0 { significand |= 1 << 52 }
        guard significand != 0 else { self = .zero; return }
        let shift = significand.trailingZeroBitCount
        significand >>= shift
        let high = UInt32(significand >> 32)
        let low = UInt32(truncatingIfNeeded: significand)
        self.init(sign: bits >> 63 == 0 ? 1 : -1,
                  exponent: max(1, encodedExponent) - 1075 + shift,
                  words: high == 0 ? [low] : [low, high])
    }

    private init(sign: Int, exponent: Int, words: [UInt32]) {
        self.sign = sign
        self.exponent = exponent
        self.words = words
    }

    private static func normalized(_ words: [UInt32], sign: Int, exponent: Int) -> Self {
        guard let first = words.firstIndex(where: { $0 != 0 }),
              let last = words.lastIndex(where: { $0 != 0 }) else { return .zero }
        return Self(sign: sign, exponent: exponent + 32 * first, words: Array(words[first...last]))
    }

    private func words(at exponent: Int) -> [UInt32] {
        let offset = self.exponent - exponent
        guard offset != 0 else { return words }
        let leading = offset / 32
        let shift = offset % 32
        var shifted = [UInt32](repeating: 0, count: words.count + leading + 1)
        for (i, word) in words.enumerated() {
            let widened = UInt64(word) << shift
            shifted[leading + i] |= UInt32(truncatingIfNeeded: widened)
            shifted[leading + i + 1] = UInt32(widened >> 32)
        }
        if shifted.last == 0 { shifted.removeLast() }
        return shifted
    }

    static prefix func - (x: Self) -> Self {
        Self(sign: -x.sign, exponent: x.exponent, words: x.words)
    }

    var magnitude: Self { sign < 0 ? -self : self }

    static func + (x: Self, y: Self) -> Self {
        if x.sign == 0 { return y }
        if y.sign == 0 { return x }
        let exponent = min(x.exponent, y.exponent)
        let a = x.words(at: exponent)
        let b = y.words(at: exponent)
        if x.sign == y.sign {
            var result: [UInt32] = []
            result.reserveCapacity(max(a.count, b.count) + 1)
            var carry: UInt64 = 0
            for i in 0..<max(a.count, b.count) {
                let sum = carry + (i < a.count ? UInt64(a[i]) : 0) + (i < b.count ? UInt64(b[i]) : 0)
                result.append(UInt32(truncatingIfNeeded: sum))
                carry = sum >> 32
            }
            if carry != 0 { result.append(UInt32(carry)) }
            return normalized(result, sign: x.sign, exponent: exponent)
        }
        if a == b { return .zero }
        let aIsLarger = a.count == b.count ? b.reversed().lexicographicallyPrecedes(a.reversed()) : a.count > b.count
        let larger = aIsLarger ? a : b
        let smaller = aIsLarger ? b : a
        var difference = larger
        var borrow: UInt64 = 0
        for i in larger.indices {
            let subtrahend = borrow + (i < smaller.count ? UInt64(smaller[i]) : 0)
            let digit = UInt64(larger[i])
            difference[i] = UInt32(truncatingIfNeeded: digit &- subtrahend)
            borrow = digit < subtrahend ? 1 : 0
        }
        return normalized(difference, sign: aIsLarger ? x.sign : y.sign, exponent: exponent)
    }

    static func - (x: Self, y: Self) -> Self { x + (-y) }

    static func * (x: Self, y: Self) -> Self {
        guard x.sign != 0, y.sign != 0 else { return .zero }
        var product = [UInt32](repeating: 0, count: x.words.count + y.words.count)
        for (i, a) in x.words.enumerated() {
            var carry: UInt64 = 0
            for (j, b) in y.words.enumerated() {
                // The maximum (2^32-1)^2 + 2(2^32-1) fits in UInt64.
                let sum = UInt64(a) * UInt64(b) + UInt64(product[i + j]) + carry
                product[i + j] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
            }
            product[i + y.words.count] = UInt32(carry)
        }
        return normalized(product, sign: x.sign * y.sign, exponent: x.exponent + y.exponent)
    }

    static func == (x: Self, y: Self) -> Bool { (x - y).sign == 0 }
    static func < (x: Self, y: Self) -> Bool { (x - y).sign < 0 }
}

// Endpoints of triangle/plane sections may not be dyadic. Keep positive
// denominators and compare sections by cross multiplication.
private struct PlaneSectionCoordinate: Comparable {
    let numerator: Dyadic
    let denominator: Dyadic

    init(_ numerator: Dyadic, _ denominator: Dyadic = Dyadic(1)) {
        self.numerator = denominator.sign < 0 ? -numerator : numerator
        self.denominator = denominator.magnitude
    }

    static func == (x: Self, y: Self) -> Bool { x.numerator * y.denominator == y.numerator * x.denominator }
    static func < (x: Self, y: Self) -> Bool { x.numerator * y.denominator < y.numerator * x.denominator }
}

private struct ExactVector {
    let x: Dyadic
    let y: Dyadic
    let z: Dyadic

    static let zero = Self(.zero, .zero, .zero)

    init(_ x: Dyadic, _ y: Dyadic, _ z: Dyadic) { self.x = x; self.y = y; self.z = z }
    init(_ v: SIMD3<Double>) { self.init(Dyadic(v.x), Dyadic(v.y), Dyadic(v.z)) }

    subscript(_ axis: Int) -> Dyadic { axis == 0 ? x : axis == 1 ? y : z }
    var isZero: Bool { x.sign == 0 && y.sign == 0 && z.sign == 0 }
    var magnitude: ExactVector { ExactVector(x.magnitude, y.magnitude, z.magnitude) }

    static func + (a: Self, b: Self) -> Self { Self(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: Self, b: Self) -> Self { Self(a.x - b.x, a.y - b.y, a.z - b.z) }
    static prefix func - (a: Self) -> Self { Self(-a.x, -a.y, -a.z) }

    func dot(_ b: Self) -> Dyadic { x * b.x + y * b.y + z * b.z }
    func cross(_ b: Self) -> Self { Self(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x) }
}

private struct ExactVertex {
    let id: UInt32
    let centre: ExactVector
    let radius: ExactVector

    init(_ v: StrictFloatWitnessVertex) {
        id = v.id
        centre = ExactVector(SIMD3<Double>(v.centre))
        radius = ExactVector(v.radius)
    }

    func relative(to origin: Self) -> Self {
        Self(id: id, centre: centre - origin.centre, radius: radius + origin.radius)
    }

    private init(id: UInt32, centre: ExactVector, radius: ExactVector) {
        self.id = id
        self.centre = centre
        self.radius = radius
    }

    func projection(on axis: ExactVector) -> ClosedRange<Dyadic> {
        let centre = centre.dot(axis)
        let spread = radius.dot(axis.magnitude)
        return (centre - spread)...(centre + spread)
    }

    func cross(_ b: Self) -> ExactVector { centre.cross(b.centre) }

    // Total component error of (centre + delta) × (b.centre + b.delta).
    func crossError(_ b: Self) -> ExactVector {
        let u = centre.magnitude, v = b.centre.magnitude
        func component(_ i: Int, _ j: Int) -> Dyadic {
            radius[i] * v[j] + radius[j] * v[i] + b.radius[i] * u[j] + b.radius[j] * u[i]
                + radius[i] * b.radius[j] + radius[j] * b.radius[i]
        }
        return ExactVector(component(1, 2), component(2, 0), component(0, 1))
    }

    func sidedCross(_ b: Self, axis: ExactVector) -> Int {
        let centre = cross(b).dot(axis)
        return centre.magnitude > crossError(b).dot(axis.magnitude) ? centre.sign : 0
    }
}

enum FineWallExactGeometry {
    enum Contact: Equatable {
        case separated
        case touching
        case crossing
        case degenerate
    }

    /// The rounded distance is conclusive except at equality with the
    /// represented bound. In that case compare the exact binary values.
    static func contains(_ point: SIMD3<Float>, centre: SIMD3<Float>, radius: SIMD3<Double>) -> Bool {
        if point == centre { return true }
        for axis in 0..<3 where point[axis] != centre[axis] {
            let p = Double(point[axis]), c = Double(centre[axis]), r = radius[axis]
            let distance = abs(p - c)
            if distance > r { return false }
            if distance == r && (Dyadic(p) - Dyadic(c)).magnitude > Dyadic(r) { return false }
        }
        return true
    }

    static func area(_ face: StrictFloatWitnessFace) -> Bool {
        let a = ExactVertex(face.a), b = ExactVertex(face.b), c = ExactVertex(face.c)
        let u = b.relative(to: a), v = c.relative(to: a)
        let centre = u.cross(v), error = u.crossError(v)
        return (0..<3).contains { centre[$0].magnitude > error[$0] }
    }

    /// A sufficient whole-box certificate, treating shared vertices as their
    /// own moving origins. The proposals are computed in exact arithmetic.
    static func separates(_ lhs: StrictFloatWitnessFace, _ rhs: StrictFloatWitnessFace) -> Bool {
        let a = [lhs.a, lhs.b, lhs.c].map(ExactVertex.init)
        let b = [rhs.a, rhs.b, rhs.c].map(ExactVertex.init)
        let shared = a.filter { v in b.contains { $0.id == v.id } }
        guard shared.count != 3 else { return false }
        let aPoints = a.map(\.centre), bPoints = b.map(\.centre)
        let aEdges = edges(aPoints), bEdges = edges(bPoints)
        let aNormal = aEdges[0].cross(aEdges[1]), bNormal = bEdges[0].cross(bEdges[1])

        if shared.count == 2 {
            let origin = shared[0]
            let edge = shared[1].relative(to: origin)
            guard let av = a.first(where: { v in !shared.contains { $0.id == v.id } }),
                  let bv = b.first(where: { v in !shared.contains { $0.id == v.id } }) else { return false }
            let u = av.relative(to: origin), v = bv.relative(to: origin)
            let x = edge.cross(u), y = edge.cross(v)
            let axes = [x, y, x.cross(y).cross(x + y)]
            return axes.contains { axis in
                edge.sidedCross(u, axis: axis) * edge.sidedCross(v, axis: axis) < 0
            }
        }

        var axes = [aNormal, bNormal]
        for e in aEdges {
            axes += [aNormal.cross(e), bNormal.cross(e)]
            axes += bEdges.map { e.cross($0) }
        }
        for e in bEdges { axes += [aNormal.cross(e), bNormal.cross(e)] }

        guard let origin = shared.first else {
            return axes.contains { axis in
                strictlyApart(a.map { $0.projection(on: axis) }, b.map { $0.projection(on: axis) })
            }
        }

        let ar = a.filter { $0.id != origin.id }.map { $0.relative(to: origin) }
        let br = b.filter { $0.id != origin.id }.map { $0.relative(to: origin) }
        let rays = ar.map(\.centre) + br.map { -$0.centre }
        axes.append(rays.reduce(.zero, +))
        // Intersections of the ray constraints supply directions where
        // ordinary edge and normal proposals may miss a common separator.
        var feasibleSum = ExactVector.zero
        for i in rays.indices {
            for j in rays.indices where j > i {
                let normal = rays[i].cross(rays[j])
                if normal.isZero { continue }
                let candidates = [normal, normal.cross(rays[i]), normal.cross(rays[j])]
                for d in candidates {
                    if rays.allSatisfy({ $0.dot(d).sign >= 0 }) { feasibleSum = feasibleSum + d }
                    if rays.allSatisfy({ $0.dot(d).sign <= 0 }) { feasibleSum = feasibleSum - d }
                }
            }
        }
        axes.append(feasibleSum)
        return axes.contains { axis in
            let p = ar.map { $0.projection(on: axis) }, q = br.map { $0.projection(on: axis) }
            return (p.allSatisfy { $0.lowerBound.sign > 0 } && q.allSatisfy { $0.upperBound.sign < 0 })
                || (q.allSatisfy { $0.lowerBound.sign > 0 } && p.allSatisfy { $0.upperBound.sign < 0 })
        }
    }

    /// Classifies one actual mesh pose. Only original vertex IDs can identify
    /// an allowed shared simplex. Geometrically coincident but distinct IDs
    /// retain their independent triangle contact.
    static func contact(_ lhs: IndexedFace, _ rhs: IndexedFace, at points: [SIMD3<Float>]) -> Contact {
        let ai = [lhs.vertices.x, lhs.vertices.y, lhs.vertices.z]
        let bi = [rhs.vertices.x, rhs.vertices.y, rhs.vertices.z]
        let common = ai.indices.filter { bi.contains(ai[$0]) }
        let a = ai.map { ExactVector(SIMD3<Double>(points[Int($0)])) }
        let b = bi.map { ExactVector(SIMD3<Double>(points[Int($0)])) }
        let ea = edges(a), eb = edges(b)
        let na = ea[0].cross(ea[1]), nb = eb[0].cross(eb[1])
        guard !na.isZero, !nb.isZero, common.count < 3 else { return .degenerate }

        let aSide = a.map { ($0 - b[0]).dot(nb) }
        let bSide = b.map { ($0 - a[0]).dot(na) }
        if oneSide(aSide) || oneSide(bSide) { return .separated }
        if aSide.allSatisfy({ $0.sign == 0 }) {
            return coplanar(a, b, normals: na, edges: ea + eb, common: common)
        }
        if common.count == 2 { return .separated }
        let line = na.cross(nb)
        guard let axis = (0..<3).first(where: { line[$0].sign != 0 }) else { return .separated }
        guard let s = section(a, aSide, axis), let t = section(b, bSide, axis) else { return .separated }
        let low = max(s.lowerBound, t.lowerBound), high = min(s.upperBound, t.upperBound)
        if low > high { return .separated }
        if let shared = common.first, low == high,
           low == PlaneSectionCoordinate(a[shared][axis]) { return .separated }
        return low < high && crossesPlane(aSide) && crossesPlane(bSide) ? .crossing : .touching
    }

    private static func edges(_ p: [ExactVector]) -> [ExactVector] {
        [p[1] - p[0], p[2] - p[1], p[0] - p[2]]
    }

    private static func strictlyApart(_ a: [ClosedRange<Dyadic>], _ b: [ClosedRange<Dyadic>]) -> Bool {
        a.map(\.upperBound).max()! < b.map(\.lowerBound).min()!
            || b.map(\.upperBound).max()! < a.map(\.lowerBound).min()!
    }

    private static func oneSide(_ signs: [Dyadic]) -> Bool {
        signs.allSatisfy { $0.sign > 0 } || signs.allSatisfy { $0.sign < 0 }
    }

    private static func crossesPlane(_ signs: [Dyadic]) -> Bool {
        signs.contains { $0.sign < 0 } && signs.contains { $0.sign > 0 }
    }

    private static func section(_ p: [ExactVector], _ side: [Dyadic], _ axis: Int) -> ClosedRange<PlaneSectionCoordinate>? {
        var coordinates: [PlaneSectionCoordinate] = []
        for i in p.indices {
            let j = (i + 1) % p.count
            if side[i].sign == 0 { coordinates.append(PlaneSectionCoordinate(p[i][axis])) }
            if side[i].sign * side[j].sign < 0 {
                let n = side[i] * p[j][axis] - side[j] * p[i][axis]
                coordinates.append(PlaneSectionCoordinate(n, side[i] - side[j]))
            }
        }
        guard let low = coordinates.min(), let high = coordinates.max() else { return nil }
        return low...high
    }

    private static func coplanar(_ a: [ExactVector], _ b: [ExactVector], normals normal: ExactVector,
                                 edges: [ExactVector], common: [Int]) -> Contact {
        var support: (axis: ExactVector, value: Dyadic)?
        for edge in edges {
            let axis = normal.cross(edge)
            let p = a.map { $0.dot(axis) }, q = b.map { $0.dot(axis) }
            let pMin = p.min()!, pMax = p.max()!, qMin = q.min()!, qMax = q.max()!
            if pMax < qMin || qMax < pMin { return .separated }
            if pMax == qMin { support = (axis, pMax) }
            if qMax == pMin { support = (axis, qMax) }
        }
        guard let support else { return .crossing } // Positive area overlap.
        if common.count == 2 { return .separated }
        guard let shared = common.first else { return .touching }
        // The candidate intersection is on a supporting line. See whether
        // the two support segments overlap only at the topological vertex.
        let tangent = normal.cross(support.axis)
        let p = a.filter { $0.dot(support.axis) == support.value }.map { $0.dot(tangent) }
        let q = b.filter { $0.dot(support.axis) == support.value }.map { $0.dot(tangent) }
        let low = max(p.min()!, q.min()!), high = min(p.max()!, q.max()!)
        return low == high && low == a[shared].dot(tangent) ? .separated : .touching
    }
}
