import Foundation
import simd

/// Monotone Shape-Preserving PCHIP (Fritsch–Carlson) 1D interpolator.
/// Used for C¹-continuous intrinsic rest metric evolution across D → P → N → MAX
/// without overshoot or single-frame neck jumps (BX-59).
public struct PCHIPCurve: Sendable {
    public let xs: [Double]
    public let ys: [Double]
    public let slopes: [Double]

    public init(xs: [Double], ys: [Double]) {
        precondition(xs.count == ys.count && xs.count >= 2)
        self.xs = xs
        self.ys = ys
        let n = xs.count
        var h = [Double](repeating: 0, count: n - 1)
        var d = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            h[i] = max(xs[i + 1] - xs[i], 1e-12)
            d[i] = (ys[i + 1] - ys[i]) / h[i]
        }
        var m = [Double](repeating: 0, count: n)
        if n == 2 {
            m[0] = d[0]
            m[1] = d[0]
        } else {
            for i in 1..<(n - 1) {
                if d[i - 1] * d[i] > 0 {
                    let w1 = 2.0 * h[i] + h[i - 1]
                    let w2 = h[i] + 2.0 * h[i - 1]
                    m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i])
                } else {
                    m[i] = 0.0
                }
            }
            // Endpoint slopes with Fritsch-Carlson monotonicity clamp
            var m0 = ((2.0 * h[0] + h[1]) * d[0] - h[0] * d[1]) / (h[0] + h[1])
            if m0 * d[0] <= 0 { m0 = 0 }
            else if d[0] * d[1] <= 0 && abs(m0) > abs(3.0 * d[0]) { m0 = 3.0 * d[0] }
            m[0] = m0

            var mn = ((2.0 * h[n - 2] + h[n - 3]) * d[n - 2] - h[n - 2] * d[n - 3]) / (h[n - 2] + h[n - 3])
            if mn * d[n - 2] <= 0 { mn = 0 }
            else if d[n - 2] * d[n - 3] <= 0 && abs(mn) > abs(3.0 * d[n - 2]) { mn = 3.0 * d[n - 2] }
            m[n - 1] = mn
        }
        self.slopes = m
    }

    @inline(__always)
    public func evaluate(at x: Double) -> Double {
        let n = xs.count
        if x <= xs[0] { return ys[0] }
        if x >= xs[n - 1] { return ys[n - 1] }
        var lo = 0, hi = n - 1
        while hi - lo > 1 {
            let mid = (lo + hi) >> 1
            if xs[mid] <= x { lo = mid } else { hi = mid }
        }
        let dx = xs[hi] - xs[lo]
        let t = (x - xs[lo]) / dx
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
        let h10 = t3 - 2.0 * t2 + t
        let h01 = -2.0 * t3 + 3.0 * t2
        let h11 = t3 - t2
        return h00 * ys[lo] + h10 * dx * slopes[lo] + h01 * ys[hi] + h11 * dx * slopes[hi]
    }
}

/// Unified 3D Thin-Shell Asset Contract (`BalloonShellAssetV2`) shared across all balloon families
/// (Round, Donut, Treble, and future families) with zero family-specific branches.
public struct BalloonShellAssetV2: Sendable {
    public typealias Vec3 = SIMD3<Double>
    public typealias Tri = SIMD3<Int32>
    public typealias Hinge = SIMD4<Int32> // (v0, v1, opp2, opp3)

    public struct MeshQualityReport: Sendable {
        public let vertexCount: Int
        public let triangleCount: Int
        public let hingeCount: Int
        public let minEdgeLengthMeters: Double
        public let maxEdgeLengthMeters: Double
        public let minInteriorAngleDegrees: Double
        public let maxAdjacentAreaRatio: Double
        public let nonManifoldEdgeCount: Int
        public let openBoundaryEdgeCount: Int
        public let colorCount: Int
    }

    /// Intrinsic rest metric table across D → P (and locked to P on P → N → MAX for free neck & Gent inflation).
    /// Stored strictly in intrinsic coordinates (per-triangle 2D inverse edge matrix `Bm` and per-hinge
    /// rest dihedral angle `theta0`) — ZERO world-space coordinate pulling!
    public struct IntrinsicMetricTable: Sendable {
        /// Normalized log-air knots: aTilde = ln(1 + V_air / V_P)
        public let logAirKnots: [Double]
        /// P-state normalized log-air knot (at P, aTilde == ln(2)).
        public let puffedLogAir: Double
        /// Per-knot per-hinge rest dihedral angles (radians). Only D..P varies; >= P stays at P rest.
        public let hingeTheta0AtD: [Double]
        public let hingeTheta0AtP: [Double]
        /// Per-triangle rest area at P and D (optional gentle intrinsic metric evolution in D..P).
        public let restEdgeLengthsAtD: [SIMD3<Double>]?
        public let restEdgeLengthsAtP: [SIMD3<Double>]
        /// Per-hinge mask: true if hinge belongs to neck/lip region (never artificially bent above P).
        public let isNeckHinge: [Bool]

        /// Smooth Fritsch-Carlson / cubic Hermite blend factor s ∈ [0, 1] from D (0) to P (1).
        /// For air >= P, returns 1.0 identically (zero artificial shape pulling in P → N → MAX!).
        @inline(__always)
        public func deflatedToPuffedBlend(air: Double, puffedAir: Double, deflatedAir: Double) -> Double {
            guard puffedAir > deflatedAir + 1e-12 else { return 1.0 }
            let a = log(1.0 + max(0.0, air) / puffedAir)
            let aD = log(1.0 + max(0.0, deflatedAir) / puffedAir)
            let aP = log(2.0)
            if a >= aP { return 1.0 }
            if a <= aD { return 0.0 }
            let t = (a - aD) / (aP - aD)
            // C¹ monotone smoothstep
            return t * t * (3.0 - 2.0 * t)
        }
    }

    public let name: String
    /// P-state (zero-stress reference) positions in local metres.
    public let restPositions: [Vec3]
    /// Outward-oriented simulation cage triangles.
    public let triangles: [Tri]
    /// Interior shared-edge hinges: (v0, v1, oppA, oppB).
    public let hinges: [Hinge]
    /// Ordered open-mouth rim loop indices (empty for TIED closed shells).
    public let lipRing: [Int32]
    /// Orientation sign (+1 or -1) for the virtual lip cap fan so shell+cap volume > 0.
    public let lipCapSign: Double
    /// Per-vertex lip pin weight: 1.0 ONLY on rolled lip bead / knot; 0.0 everywhere on neck, shoulder, body (BX-53).
    public let lipPinWeight: [Float]
    /// Per-vertex rest wall thickness (metres).
    public let restThickness: [Double]
    /// Per-triangle rest shear modulus μ (Pascals).
    public let triangleShearModulus: [Double]
    /// Gent locking parameter Jm (dimensionless, e.g. 80–150).
    public let gentJm: Double
    /// C² Gent extended tail onset fraction α (default 0.90, BX-54).
    public let gentAlphaTail: Double
    /// Discrete shell bending modulus k_b (Pascals).
    public let bendingModulus: Double
    /// Latex density (kg/m³).
    public let density: Double

    /// Precomputed 2D local-frame inverse edge matrices Bm (per triangle, 2x2 stored as SIMD4: (b00, b01, b10, b11)).
    public let restBm: [SIMD4<Double>]
    /// Per-triangle rest area A0 (m²).
    public let restAreas: [Double]
    /// Per-hinge rest edge length |e0| (m).
    public let hingeRestLengths: [Double]
    /// Per-hinge rest dual area A_e0 = A1 + A2 (m²).
    public let hingeRestAreas: [Double]
    /// Per-hinge rest dihedral angle at P (rad).
    public let hingeRestTheta0: [Double]
    /// Lumped vertex rest masses (kg).
    public let vertexMasses: [Double]

    /// Static Graph Coloring for true sequential-color parallel Gauss-Seidel AVBD.
    /// No two vertices sharing a triangle OR a hinge share a color!
    public let colorOffsets: [Int32]
    public let coloredVertices: [Int32]

    /// Vertex-to-incident-triangle CSR (for zero-allocation per-vertex Gauss-Seidel gather).
    public let vertTriOffsets: [Int32]
    public let vertTriIndices: [Int32]
    /// Local corner index (0, 1, or 2) of the vertex in each incident triangle.
    public let vertTriLocalCorner: [UInt8]

    /// Vertex-to-incident-hinge CSR (for zero-allocation per-vertex Gauss-Seidel bending gather).
    public let vertHingeOffsets: [Int32]
    public let vertHingeIndices: [Int32]
    /// Local slot (0, 1, 2, or 3) of the vertex in each incident hinge.
    public let vertHingeLocalSlot: [UInt8]

    /// Precomputed k-hop geodesic exclusion CSR (hops = 2) for self-contact pruning.
    public let geodesicExclOffsets: [Int32]
    public let geodesicExclNeighbors: [Int32]

    /// Reference closed volume at P state (m³).
    public let restVolume: Double
    /// Reference mouth opening area (m²).
    public let mouthArea: Double
    /// Approved endpoint air inventories (m³ at 1 atm): D, P, N, MAX.
    public let deflatedAir: Double
    public let puffedAir: Double
    public let normalAir: Double
    public let maxAir: Double

    /// Intrinsic rest metric table (D → P smooth evolution; free neck on P → N → MAX).
    public let intrinsicMetrics: IntrinsicMetricTable

    /// Strictly non-negative (`NegW == 0`) Loop limit upsampler.
    public let upsampler: LoopUpsampler

    /// Build-time mesh quality report.
    public let qualityReport: MeshQualityReport

    public init(
        name: String,
        restPositions: [Vec3],
        triangles: [Tri],
        lipRing: [Int32],
        lipPinWeight: [Float],
        restThickness: [Double],
        triangleShearModulus: [Double],
        gentJm: Double = 100.0,
        gentAlphaTail: Double = 0.90,
        bendingModulus: Double = 2.0e5,
        density: Double = 940.0,
        deflatedPositions: [Vec3]? = nil,
        deflatedAir: Double? = nil,
        puffedAir: Double? = nil,
        normalAir: Double? = nil,
        maxAir: Double? = nil,
        subdivisionLevels: Int = 1,
        applyLoopLimit: Bool = true
    ) {
        let nVerts = restPositions.count
        let nTris = triangles.count
        precondition(nVerts > 0 && nTris > 0)
        precondition(lipPinWeight.count == nVerts)
        precondition(restThickness.count == nVerts)
        precondition(triangleShearModulus.count == nTris)

        self.name = name
        self.restPositions = restPositions

        // Ensure outward orientation (positive closed volume)
        let rawCapSign = WindingNumberQuery.capOrientationSign(
            positions: restPositions, triangles: triangles, lipRing: lipRing
        )
        let rawVol = WindingNumberQuery.closedVolume(
            positions: restPositions, triangles: triangles, lipRing: lipRing, capSign: rawCapSign
        )
        let orientedTris: [Tri]
        let finalCapSign: Double
        if rawVol < 0 {
            orientedTris = triangles.map { Tri($0.x, $0.z, $0.y) }
            finalCapSign = WindingNumberQuery.capOrientationSign(
                positions: restPositions, triangles: orientedTris, lipRing: lipRing
            )
        } else {
            orientedTris = triangles
            finalCapSign = rawCapSign
        }

        self.triangles = orientedTris
        self.lipRing = lipRing
        self.lipCapSign = finalCapSign
        self.lipPinWeight = lipPinWeight
        self.restThickness = restThickness
        self.triangleShearModulus = triangleShearModulus
        self.gentJm = gentJm
        self.gentAlphaTail = gentAlphaTail
        self.bendingModulus = bendingModulus
        self.density = density

        let volP = max(1e-7, WindingNumberQuery.closedVolume(
            positions: restPositions, triangles: orientedTris, lipRing: lipRing, capSign: finalCapSign
        ))
        self.restVolume = volP

        // Mouth opening area
        var mArea = 0.0
        if lipRing.count >= 3 {
            var c = Vec3.zero
            for idx in lipRing { c += restPositions[Int(idx)] }
            c /= Double(lipRing.count)
            for k in 0..<lipRing.count {
                let a = restPositions[Int(lipRing[k])] - c
                let b = restPositions[Int(lipRing[(k + 1) % lipRing.count])] - c
                mArea += 0.5 * simd_length(simd_cross(a, b))
            }
        }
        self.mouthArea = mArea
        self.puffedAir = puffedAir ?? volP
        self.deflatedAir = deflatedAir ?? (volP * 0.15)
        self.normalAir = normalAir ?? (volP * 12.0)
        self.maxAir = maxAir ?? (volP * 25.0)

        // 1. Precompute 2D rest-frame inverse edge matrices Bm and rest areas A0
        var bm = [SIMD4<Double>](repeating: .zero, count: nTris)
        var areas = [Double](repeating: 0.0, count: nTris)
        var masses = [Double](repeating: 0.0, count: nVerts)
        var restEdgesP = [SIMD3<Double>](repeating: .zero, count: nTris)
        var minEdge = Double.infinity
        var maxEdge = 0.0
        var minAngleDeg = 180.0

        for fi in 0..<nTris {
            let t = orientedTris[fi]
            let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
            let p0 = restPositions[ia], p1 = restPositions[ib], p2 = restPositions[ic]
            let e1 = p1 - p0
            let e2 = p2 - p0
            let e3 = p2 - p1
            let l1 = max(simd_length(e1), 1e-12)
            let l2 = max(simd_length(e2), 1e-12)
            let l3 = max(simd_length(e3), 1e-12)
            restEdgesP[fi] = SIMD3(l1, l3, l2)
            minEdge = min(minEdge, min(l1, min(l2, l3)))
            maxEdge = max(maxEdge, max(l1, max(l2, l3)))

            // Interior angles
            let c0 = max(-1.0, min(1.0, simd_dot(e1, e2) / (l1 * l2)))
            let c1 = max(-1.0, min(1.0, simd_dot(-e1, e3) / (l1 * l3)))
            let c2 = max(-1.0, min(1.0, simd_dot(-e2, -e3) / (l2 * l3)))
            let ang = min(acos(c0), min(acos(c1), acos(c2))) * (180.0 / Double.pi)
            minAngleDeg = min(minAngleDeg, ang)

            let u1 = e1 / l1
            let x2 = simd_dot(e2, u1)
            let perp = e2 - x2 * u1
            let y2 = max(simd_length(perp), 1e-12)
            // Dm = [[l1, x2], [0, y2]] => Bm = Dm^{-1} = [[1/l1, -x2/(l1*y2)], [0, 1/y2]]
            let invL1 = 1.0 / l1
            let invY2 = 1.0 / y2
            bm[fi] = SIMD4(invL1, -x2 * invL1 * invY2, 0.0, invY2)
            let area = 0.5 * l1 * y2
            areas[fi] = area

            let hTri = (restThickness[ia] + restThickness[ib] + restThickness[ic]) / 3.0
            let triMass = area * hTri * density
            let share = triMass / 3.0
            masses[ia] += share
            masses[ib] += share
            masses[ic] += share
        }
        // Floor tiny masses so inertia terms never divide by zero
        for i in 0..<nVerts { masses[i] = max(masses[i], 1e-7) }

        self.restBm = bm
        self.restAreas = areas
        self.vertexMasses = masses

        // 2. Build interior edge hinges & manifold check
        struct EdgeSlot {
            var opp0: Int32
            var face0: Int32
            var count: Int
            var opp1: Int32
            var face1: Int32
        }
        var edgeMap: [UInt64: EdgeSlot] = [:]
        edgeMap.reserveCapacity(nTris * 2)
        for fi in 0..<nTris {
            let t = orientedTris[fi]
            let corners: [(Int32, Int32, Int32)] = [(t.x, t.y, t.z), (t.y, t.z, t.x), (t.z, t.x, t.y)]
            for (u, v, opp) in corners {
                let lo = min(u, v), hi = max(u, v)
                let key = (UInt64(UInt32(bitPattern: lo)) << 32) | UInt64(UInt32(bitPattern: hi))
                if var slot = edgeMap[key] {
                    slot.count += 1
                    if slot.count == 2 {
                        slot.opp1 = opp
                        slot.face1 = Int32(fi)
                    }
                    edgeMap[key] = slot
                } else {
                    edgeMap[key] = EdgeSlot(opp0: opp, face0: Int32(fi), count: 1, opp1: -1, face1: -1)
                }
            }
        }

        var hinges: [Hinge] = []
        hinges.reserveCapacity(edgeMap.count)
        var nonManifold = 0
        var openBoundary = 0
        var maxAdjRatio = 1.0
        for (key, slot) in edgeMap.sorted(by: { $0.key < $1.key }) {
            if slot.count == 2 {
                let u = Int32(bitPattern: UInt32(key >> 32))
                let v = Int32(bitPattern: UInt32(key & 0xFFFF_FFFF))
                // Preserve consistent hinge orientation relative to face0:
                // check if (u -> v) is forward in face0; if so, opp0 is left and opp1 is right.
                let f0 = orientedTris[Int(slot.face0)]
                let forwardInF0 = (f0.x == u && f0.y == v) || (f0.y == u && f0.z == v) || (f0.z == u && f0.x == v)
                if forwardInF0 {
                    hinges.append(Hinge(u, v, slot.opp0, slot.opp1))
                } else {
                    hinges.append(Hinge(v, u, slot.opp0, slot.opp1))
                }
                let a0 = max(areas[Int(slot.face0)], 1e-14)
                let a1 = max(areas[Int(slot.face1)], 1e-14)
                maxAdjRatio = max(maxAdjRatio, max(a0 / a1, a1 / a0))
            } else if slot.count == 1 {
                openBoundary += 1
            } else {
                nonManifold += 1
            }
        }
        self.hinges = hinges

        var hLen = [Double](repeating: 0, count: hinges.count)
        var hArea = [Double](repeating: 0, count: hinges.count)
        var hThetaP = [Double](repeating: 0, count: hinges.count)
        var hThetaD = [Double](repeating: 0, count: hinges.count)
        var isNeckHinge = [Bool](repeating: false, count: hinges.count)
        for (hi, h) in hinges.enumerated() {
            let p0 = restPositions[Int(h.x)], p1 = restPositions[Int(h.y)]
            let p2 = restPositions[Int(h.z)], p3 = restPositions[Int(h.w)]
            let e = p1 - p0
            hLen[hi] = max(simd_length(e), 1e-12)
            let a1 = 0.5 * simd_length(simd_cross(e, p2 - p0))
            let a2 = 0.5 * simd_length(simd_cross(p3 - p0, e))
            hArea[hi] = max(a1 + a2, 1e-12)
            hThetaP[hi] = Self.dihedralAngle(p0, p1, p2, p3)
            if let defPos = deflatedPositions, defPos.count == nVerts {
                hThetaD[hi] = Self.dihedralAngle(
                    defPos[Int(h.x)], defPos[Int(h.y)], defPos[Int(h.z)], defPos[Int(h.w)]
                )
            } else {
                hThetaD[hi] = hThetaP[hi]
            }
            isNeckHinge[hi] = lipPinWeight[Int(h.x)] > 0.5 || lipPinWeight[Int(h.y)] > 0.5
        }
        self.hingeRestLengths = hLen
        self.hingeRestAreas = hArea
        self.hingeRestTheta0 = hThetaP

        var restEdgesD: [SIMD3<Double>]? = nil
        if let defPos = deflatedPositions, defPos.count == nVerts {
            var edgesD = [SIMD3<Double>](repeating: .zero, count: nTris)
            for fi in 0..<nTris {
                let t = orientedTris[fi]
                let p0 = defPos[Int(t.x)], p1 = defPos[Int(t.y)], p2 = defPos[Int(t.z)]
                edgesD[fi] = SIMD3(
                    max(simd_length(p1 - p0), 1e-12),
                    max(simd_length(p2 - p1), 1e-12),
                    max(simd_length(p2 - p0), 1e-12)
                )
            }
            restEdgesD = edgesD
        }
        self.intrinsicMetrics = IntrinsicMetricTable(
            logAirKnots: [log(1.0 + self.deflatedAir / self.puffedAir), log(2.0)],
            puffedLogAir: log(2.0),
            hingeTheta0AtD: hThetaD,
            hingeTheta0AtP: hThetaP,
            restEdgeLengthsAtD: restEdgesD,
            restEdgeLengthsAtP: restEdgesP,
            isNeckHinge: isNeckHinge
        )

        // 3. Vertex-to-triangle & vertex-to-hinge incidence CSRs
        var vtCounts = [Int32](repeating: 0, count: nVerts + 1)
        for t in orientedTris {
            vtCounts[Int(t.x) + 1] += 1
            vtCounts[Int(t.y) + 1] += 1
            vtCounts[Int(t.z) + 1] += 1
        }
        for i in 0..<nVerts { vtCounts[i + 1] += vtCounts[i] }
        var vtIdx = [Int32](repeating: 0, count: Int(vtCounts[nVerts]))
        var vtCorner = [UInt8](repeating: 0, count: Int(vtCounts[nVerts]))
        var vtFill = Array(vtCounts.dropLast())
        for (fi, t) in orientedTris.enumerated() {
            let f32 = Int32(fi)
            let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
            vtIdx[Int(vtFill[ia])] = f32; vtCorner[Int(vtFill[ia])] = 0; vtFill[ia] += 1
            vtIdx[Int(vtFill[ib])] = f32; vtCorner[Int(vtFill[ib])] = 1; vtFill[ib] += 1
            vtIdx[Int(vtFill[ic])] = f32; vtCorner[Int(vtFill[ic])] = 2; vtFill[ic] += 1
        }
        self.vertTriOffsets = vtCounts
        self.vertTriIndices = vtIdx
        self.vertTriLocalCorner = vtCorner

        var vhCounts = [Int32](repeating: 0, count: nVerts + 1)
        for h in hinges {
            vhCounts[Int(h.x) + 1] += 1
            vhCounts[Int(h.y) + 1] += 1
            vhCounts[Int(h.z) + 1] += 1
            vhCounts[Int(h.w) + 1] += 1
        }
        for i in 0..<nVerts { vhCounts[i + 1] += vhCounts[i] }
        var vhIdx = [Int32](repeating: 0, count: Int(vhCounts[nVerts]))
        var vhSlot = [UInt8](repeating: 0, count: Int(vhCounts[nVerts]))
        var vhFill = Array(vhCounts.dropLast())
        for (hi, h) in hinges.enumerated() {
            let h32 = Int32(hi)
            let v0 = Int(h.x), v1 = Int(h.y), v2 = Int(h.z), v3 = Int(h.w)
            vhIdx[Int(vhFill[v0])] = h32; vhSlot[Int(vhFill[v0])] = 0; vhFill[v0] += 1
            vhIdx[Int(vhFill[v1])] = h32; vhSlot[Int(vhFill[v1])] = 1; vhFill[v1] += 1
            vhIdx[Int(vhFill[v2])] = h32; vhSlot[Int(vhFill[v2])] = 2; vhFill[v2] += 1
            vhIdx[Int(vhFill[v3])] = h32; vhSlot[Int(vhFill[v3])] = 3; vhFill[v3] += 1
        }
        self.vertHingeOffsets = vhCounts
        self.vertHingeIndices = vhIdx
        self.vertHingeLocalSlot = vhSlot

        // 4. Static Graph Coloring (1-ring triangle + hinge opposite coupling)
        var meshAdj = [Set<Int32>](repeating: [], count: nVerts)
        var colorAdj = [Set<Int32>](repeating: [], count: nVerts)
        for t in orientedTris {
            let vs = (t.x, t.y, t.z)
            for (a, b) in [(vs.0, vs.1), (vs.1, vs.2), (vs.2, vs.0)] {
                meshAdj[Int(a)].insert(b); meshAdj[Int(b)].insert(a)
                colorAdj[Int(a)].insert(b); colorAdj[Int(b)].insert(a)
            }
        }
        for h in hinges {
            colorAdj[Int(h.z)].insert(h.w)
            colorAdj[Int(h.w)].insert(h.z)
        }
        // Greedy coloring ordered by descending degree (Welsh-Powell) minimizes color count.
        let order = (0..<nVerts).sorted { colorAdj[$0].count > colorAdj[$1].count }
        var colors = [Int](repeating: -1, count: nVerts)
        var maxColor = 0
        var usedMark = [Int](repeating: -1, count: 64)
        for (stepIdx, v) in order.enumerated() {
            for nb in colorAdj[v] {
                let c = colors[Int(nb)]
                if c >= 0 {
                    if c >= usedMark.count { usedMark.append(contentsOf: repeatElement(-1, count: c - usedMark.count + 16)) }
                    usedMark[c] = stepIdx
                }
            }
            var c = 0
            while c < usedMark.count && usedMark[c] == stepIdx { c += 1 }
            colors[v] = c
            if c > maxColor { maxColor = c }
        }
        let nColors = maxColor + 1
        var buckets = [[Int32]](repeating: [], count: nColors)
        for v in 0..<nVerts { buckets[colors[v]].append(Int32(v)) }
        var cOffsets = [Int32](repeating: 0, count: nColors + 1)
        var cVerts: [Int32] = []
        cVerts.reserveCapacity(nVerts)
        for c in 0..<nColors {
            cVerts.append(contentsOf: buckets[c])
            cOffsets[c + 1] = Int32(cVerts.count)
        }
        self.colorOffsets = cOffsets
        self.coloredVertices = cVerts

        // 5. Precomputed geodesic exclusion CSR: exclude all vertices within 2 hops OR geodesic distance <= 20 mm
        //    (Spec §2.4.1: covers full half-circumference pi*R of narrow 11 mm neck tubes so smooth
        //     neck/lip triangles NEVER trigger false self-contact against the opposite side of the mouth!)
        var gOffsets = [Int32](repeating: 0, count: nVerts + 1)
        var gNeighbors: [Int32] = []
        gNeighbors.reserveCapacity(nVerts * 48)
        let geodesicCutoff = 0.020 // 20 mm along rest surface
        var gDist = [Double](repeating: .infinity, count: nVerts)
        var gHops = [Int](repeating: 999, count: nVerts)
        var inQ = [Bool](repeating: false, count: nVerts)
        var touched: [Int] = []
        touched.reserveCapacity(128)
        var queue: [Int] = []
        queue.reserveCapacity(128)
        for v in 0..<nVerts {
            touched.removeAll(keepingCapacity: true)
            queue.removeAll(keepingCapacity: true)
            gDist[v] = 0.0
            gHops[v] = 0
            inQ[v] = true
            touched.append(v)
            queue.append(v)
            var head = 0
            while head < queue.count {
                let u = queue[head]; head += 1
                inQ[u] = false
                let du = gDist[u]
                let hu = gHops[u]
                let pu = restPositions[u]
                for nb32 in meshAdj[u] {
                    let nb = Int(nb32)
                    let edgeLen = simd_distance(pu, restPositions[nb])
                    let nd = du + edgeLen
                    let nh = hu + 1
                    if nh <= 2 || nd <= geodesicCutoff {
                        let firstVisit = (gDist[nb] == .infinity)
                        if firstVisit {
                            touched.append(nb)
                            gDist[nb] = nd
                            gHops[nb] = nh
                            if !inQ[nb] { inQ[nb] = true; queue.append(nb) }
                        } else if nd + 1e-9 < gDist[nb] || nh < gHops[nb] {
                            if nd < gDist[nb] { gDist[nb] = nd }
                            if nh < gHops[nb] { gHops[nb] = nh }
                            if !inQ[nb] { inQ[nb] = true; queue.append(nb) }
                        }
                    }
                }
            }
            let sorted = touched.map { Int32($0) }.sorted()
            gNeighbors.append(contentsOf: sorted)
            gOffsets[v + 1] = Int32(gNeighbors.count)
            for idx in touched {
                gDist[idx] = .infinity
                gHops[idx] = 999
                inQ[idx] = false
            }
        }
        self.geodesicExclOffsets = gOffsets
        self.geodesicExclNeighbors = gNeighbors

        // 6. Strictly non-negative Loop limit upsampler (NegW == 0)
        var boundaryMask = [Bool](repeating: false, count: nVerts)
        for idx in lipRing { boundaryMask[Int(idx)] = true }
        self.upsampler = LoopUpsampler(
            nodeCount: nVerts,
            triangles: orientedTris,
            boundary: boundaryMask,
            levels: subdivisionLevels,
            applyLimitMask: applyLoopLimit
        )

        self.qualityReport = MeshQualityReport(
            vertexCount: nVerts,
            triangleCount: nTris,
            hingeCount: hinges.count,
            minEdgeLengthMeters: minEdge.isFinite ? minEdge : 0,
            maxEdgeLengthMeters: maxEdge,
            minInteriorAngleDegrees: minAngleDeg,
            maxAdjacentAreaRatio: maxAdjRatio,
            nonManifoldEdgeCount: nonManifold,
            openBoundaryEdgeCount: openBoundary,
            colorCount: nColors
        )
    }

    /// Binary search check whether vertex `j` is within 2 geodesic hops of vertex `i`.
    @inline(__always)
    public func isGeodesicallyExcluded(_ i: Int, _ j: Int32) -> Bool {
        var lo = Int(geodesicExclOffsets[i])
        var hi = Int(geodesicExclOffsets[i + 1]) - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let val = geodesicExclNeighbors[mid]
            if val == j { return true }
            if val < j { lo = mid + 1 } else { hi = mid - 1 }
        }
        return false
    }

    @inline(__always)
    public static func dihedralAngle(_ x0: Vec3, _ x1: Vec3, _ x2: Vec3, _ x3: Vec3) -> Double {
        let e = x1 - x0
        let eLen = simd_length(e)
        if eLen < 1e-14 { return 0.0 }
        let eHat = e / eLen
        let n1 = simd_cross(e, x2 - x0)
        let n2 = simd_cross(x3 - x0, e)
        let l1 = simd_length(n1)
        let l2 = simd_length(n2)
        if l1 < 1e-14 || l2 < 1e-14 { return 0.0 }
        let u1 = n1 / l1
        let u2 = n2 / l2
        let cosT = max(-1.0, min(1.0, simd_dot(u1, u2)))
        let sinT = simd_dot(simd_cross(u1, u2), eHat)
        return atan2(sinT, cosT)
    }
}
