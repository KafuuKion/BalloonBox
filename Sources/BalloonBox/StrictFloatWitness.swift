// StrictFloatWitness.swift
// Portable Swift 6. No Foundation, no new tools, no accepted solver state.
// A "proven" result is a sufficient certificate on the supplied conservative
// boxes in the caller's validated frame/generation, not collision detection.
// Compile without fast-math, FTZ, or contractions across rounding barriers.

public enum StrictFloatWitnessDecision: String {
    case proven, deferExact = "defer", invalid
}

public struct StrictFloatWitnessVertex {
    public let id: UInt32
    public let centre: SIMD3<Float>
    public let radius: SIMD3<Double>

    public init(id: UInt32, centre: SIMD3<Float>, radius: SIMD3<Double>) {
        self.id = id
        self.centre = centre
        self.radius = radius
    }
}

public struct StrictFloatWitnessFace {
    public let a: StrictFloatWitnessVertex
    public let b: StrictFloatWitnessVertex
    public let c: StrictFloatWitnessVertex
    public init(_ a: StrictFloatWitnessVertex, _ b: StrictFloatWitnessVertex, _ c: StrictFloatWitnessVertex) {
        self.a = a
        self.b = b
        self.c = c
    }
    fileprivate var v: [StrictFloatWitnessVertex] { [a, b, c] }
}

public enum StrictFloatWitness {
    fileprivate struct I {
        let lo: Double
        let hi: Double

        static func plus(_ x: I, _ y: I) -> I {
            let lower = x.lo + y.lo
            let upper = x.hi + y.hi
            return I(lo: lower.nextDown, hi: upper.nextUp)
        }

        static func minus(_ x: I, _ y: I) -> I {
            let lower = x.lo - y.hi
            let upper = x.hi - y.lo
            return I(lo: lower.nextDown, hi: upper.nextUp)
        }

        static func times(_ x: I, _ y: I) -> I {
            let a = x.lo * y.lo, b = x.lo * y.hi
            let c = x.hi * y.lo, d = x.hi * y.hi
            let lower = min(min(a, b), min(c, d))
            let upper = max(max(a, b), max(c, d))
            return I(lo: lower.nextDown, hi: upper.nextUp)
        }

        static func scale(_ x: I, _ s: Double) -> I {
            let lower = (s >= 0 ? x.lo : x.hi) * s
            let upper = (s >= 0 ? x.hi : x.lo) * s
            return I(lo: lower.nextDown, hi: upper.nextUp)
        }

        var excludesZero: Bool { lo > 0 || hi < 0 }
    }

    fileprivate struct V {
        let x: I
        let y: I
        let z: I
        init(box v: StrictFloatWitnessVertex) {
            func component(_ i: Int) -> I {
                // Binary32 -> binary64 conversion is exact for every finite value.
                let c = Double(v.centre[i])
                let r = v.radius[i]
                if r == 0 { return I(lo: c, hi: c) }
                let lower = c - r, upper = c + r
                return I(lo: lower.nextDown, hi: upper.nextUp)
            }
            x = component(0)
            y = component(1)
            z = component(2)
        }
        init(_ x: I, _ y: I, _ z: I) { self.x = x; self.y = y; self.z = z }
        static func subtract(_ a: V, _ b: V) -> V {
            V(I.minus(a.x, b.x), I.minus(a.y, b.y), I.minus(a.z, b.z))
        }
        static func cross(_ a: V, _ b: V) -> V {
            V(I.minus(I.times(a.y,b.z),I.times(a.z,b.y)),
              I.minus(I.times(a.z,b.x),I.times(a.x,b.z)),
              I.minus(I.times(a.x,b.y),I.times(a.y,b.x)))
        }
        func dot(_ axis: SIMD3<Double>) -> I {
            // Each product and each addition returns an outward interval.
            // Adding both first terms cannot contract with either product.
            let a = I.scale(x, axis[0]), b = I.scale(y, axis[1]), c = I.scale(z, axis[2])
            return I.plus(I.plus(a,b),c)
        }
    }

    private static func checkDomain(_ v: StrictFloatWitnessVertex) -> Bool {
        for k in 0..<3 {
            let c = v.centre[k], r = v.radius[k]
            // Current closed-domain vertex bounds. Refuse out-of-domain source
            // data for binding review, rather than forwarding invalid values.
            if !c.isFinite || !r.isFinite || abs(c) >= 0.9 || r < 0 || r >= 0.01 { return false }
        }
        return true
    }

    private static func idsAreUnique(_ face: StrictFloatWitnessFace) -> Bool {
        face.a.id != face.b.id && face.a.id != face.c.id && face.b.id != face.c.id
    }

    private static func sameBox(_ x: StrictFloatWitnessVertex, _ y: StrictFloatWitnessVertex) -> Bool {
        for k in 0..<3 {
            if x.centre[k].bitPattern != y.centre[k].bitPattern || x.radius[k].bitPattern != y.radius[k].bitPattern { return false }
        }
        return true
    }

    private static func areaProved(_ v: [V]) -> Bool {
        let q = V.cross(V.subtract(v[1],v[0]),V.subtract(v[2],v[0]))
        return q.x.excludesZero || q.y.excludesZero || q.z.excludesZero
    }

    /// Positive area is required separately for the mesh's independent
    /// face-coverage gate; this convenience method can also be used alone.
    public static func area(_ face: StrictFloatWitnessFace) -> StrictFloatWitnessDecision {
        let a = face.v
        guard idsAreUnique(face), a.allSatisfy(checkDomain) else { return .invalid }
        return areaProved(a.map(V.init(box:))) ? .proven : .deferExact
    }

    /// Fresh witness attempt. A cached axis may be supplied as a proposal,
    /// but no cached verdict is accepted. A declined finite proposal goes to
    /// another independent proof or existing exact evaluation, never a contact verdict.
    public static func separate(_ lhs: StrictFloatWitnessFace, _ rhs: StrictFloatWitnessFace,
                                axis: SIMD3<Double>) -> StrictFloatWitnessDecision {
        let a = lhs.v, b = rhs.v
        guard idsAreUnique(lhs), idsAreUnique(rhs),
              a.allSatisfy(checkDomain), b.allSatisfy(checkDomain),
              axis[0].isFinite, axis[1].isFinite, axis[2].isFinite else { return .invalid }
        var ca: [Int] = [], cb: [Int] = []
        var ai: [Int] = [], bi: [Int] = []
        for i in 0..<3 {
            if let j = b.firstIndex(where: { $0.id == a[i].id }) {
                guard sameBox(a[i], b[j]) else { return .invalid }
                ca.append(i)
                cb.append(j)
            } else { ai.append(i) }
        }
        for j in 0..<3 where !cb.contains(j) { bi.append(j) }
        guard ca.count < 3 else { return .invalid }
        let maxAxis = max(abs(axis[0]), max(abs(axis[1]), abs(axis[2])))
        // A non-unit finite direction is allowed. Discard zero or extreme
        // proposal axes so no witness-side arithmetic can overflow.
        if maxAxis == 0 || maxAxis > 1024 { return .deferExact }
        let va = a.map(V.init(box:)), vb = b.map(V.init(box:))
        if !areaProved(va) || !areaProved(vb) { return .deferExact }
        if ca.isEmpty {
            let pa = va.map { $0.dot(axis) }, pb = vb.map { $0.dot(axis) }
            let aLo = min(pa[0].lo, min(pa[1].lo, pa[2].lo))
            let aHi = max(pa[0].hi, max(pa[1].hi, pa[2].hi))
            let bLo = min(pb[0].lo, min(pb[1].lo, pb[2].lo))
            let bHi = max(pb[0].hi, max(pb[1].hi, pb[2].hi))
            return aHi < bLo || bHi < aLo ? .proven : .deferExact
        }
        if ca.count == 1 {
            let o = va[ca[0]].dot(axis)
            let a0 = va[ai[0]].dot(axis), a1 = va[ai[1]].dot(axis)
            let b0 = vb[bi[0]].dot(axis), b1 = vb[bi[1]].dot(axis)
            let aPositive = min(a0.lo,a1.lo) > o.hi
            let bPositive = min(b0.lo,b1.lo) > o.hi
            let aNegative = max(a0.hi,a1.hi) < o.lo
            let bNegative = max(b0.hi,b1.hi) < o.lo
            return (aPositive && bNegative) || (bPositive && aNegative) ? .proven : .deferExact
        }
        let o = va[ca[0]]
        let e = V.subtract(va[ca[1]],o)
        let x = V.cross(e,V.subtract(va[ai[0]],o)).dot(axis)
        let y = V.cross(e,V.subtract(vb[bi[0]],o)).dot(axis)
        return (x.lo > 0 && y.hi < 0) || (y.lo > 0 && x.hi < 0) ? .proven : .deferExact
    }
}
