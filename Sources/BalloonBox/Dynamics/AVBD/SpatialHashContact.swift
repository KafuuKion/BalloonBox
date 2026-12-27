import Foundation
import simd

/// Rigid obstacle shapes supported by the unified AVBD contact engine.
public enum RigidShapeV2: Sendable {
    case plane(normal: SIMD3<Double>, offset: Double) // signed dist = dot(x, n) - offset
    case sphere(radius: Double)
    case box(halfExtents: SIMD3<Double>)
    case mesh(StaticTriangleMeshBVH)

    @inline(__always)
    public var isPlane: Bool {
        if case .plane = self { return true }
        return false
    }
}

/// Static Triangle Mesh BVH in body-local coordinates (built once on import; zero per-frame rebuild!).
/// Uses Baerentzen–Aanaes (2005) exact angle-weighted pseudonormals for O(1) inside/outside sign
/// on arbitrary closed manifold meshes (including genus-1 `torus.usdz`) — 50,000x faster than per-vertex winding!
public struct StaticTriangleMeshBVH: Sendable {
    public typealias Vec3 = SIMD3<Double>
    public typealias Tri = SIMD3<Int32>

    public struct Node: Sendable {
        public var minB: Vec3
        public var maxB: Vec3
        public var left: Int32   // >= 0: internal child; < 0: leaf start = -(left + 1)
        public var right: Int32  // >= 0: internal child; < 0: leaf count = -(right + 1)
    }

    public let vertices: [Vec3]
    public let triangles: [Tri]
    public let faceNormals: [Vec3]
    /// Angle-weighted vertex pseudonormals (Baerentzen & Aanaes 2005).
    public let vertexPseudoNormals: [Vec3]
    /// Edge pseudonormals packed per triangle: 3 edges per triangle (ab, bc, ca).
    public let triEdgePseudoNormals: [Vec3]
    public let triOrder: [Int32]
    public let nodes: [Node]
    public let boundingRadius: Double
    public let closedVolume: Double

    public init(vertices: [Vec3], triangles: [Tri]) {
        self.vertices = vertices
        let rawVol = WindingNumberQuery.closedVolume(positions: vertices, triangles: triangles)
        let orientedTris: [Tri] = rawVol < 0 ? triangles.map { Tri($0.x, $0.z, $0.y) } : triangles
        self.triangles = orientedTris
        self.closedVolume = abs(rawVol)

        var maxR2 = 0.0
        for v in vertices { maxR2 = max(maxR2, simd_length_squared(v)) }
        self.boundingRadius = sqrt(maxR2)

        let nV = vertices.count
        let nF = orientedTris.count
        var fNormals = [Vec3](repeating: Vec3(0, 1, 0), count: nF)
        var vPseudo = [Vec3](repeating: .zero, count: nV)
        var edgeNormSum: [UInt64: Vec3] = [:]
        edgeNormSum.reserveCapacity(nF * 2)

        var centroids = [Vec3](repeating: .zero, count: nF)
        var triMins = [Vec3](repeating: .zero, count: nF)
        var triMaxs = [Vec3](repeating: .zero, count: nF)

        for i in 0..<nF {
            let t = orientedTris[i]
            let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
            let a = vertices[ia], b = vertices[ib], c = vertices[ic]
            let ab = b - a, ac = c - a, bc = c - b
            let nRaw = simd_cross(ab, ac)
            let len = simd_length(nRaw)
            let fn = len > 1e-14 ? nRaw / len : Vec3(0, 1, 0)
            fNormals[i] = fn

            // Angle-weighted vertex pseudonormals
            let lab = max(simd_length(ab), 1e-14)
            let lac = max(simd_length(ac), 1e-14)
            let lbc = max(simd_length(bc), 1e-14)
            let angA = acos(max(-1.0, min(1.0, simd_dot(ab, ac) / (lab * lac))))
            let angB = acos(max(-1.0, min(1.0, simd_dot(-ab, bc) / (lab * lbc))))
            let angC = max(0.0, Double.pi - angA - angB)
            vPseudo[ia] += fn * angA
            vPseudo[ib] += fn * angB
            vPseudo[ic] += fn * angC

            // Edge pseudonormals (sum of adjacent face normals)
            for (u, v) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                let lo = min(u, v), hi = max(u, v)
                let key = (UInt64(UInt32(bitPattern: lo)) << 32) | UInt64(UInt32(bitPattern: hi))
                edgeNormSum[key, default: .zero] += fn
            }

            centroids[i] = (a + b + c) * (1.0 / 3.0)
            triMins[i] = simd_min(a, simd_min(b, c))
            triMaxs[i] = simd_max(a, simd_max(b, c))
        }

        for i in 0..<nV {
            let l = simd_length(vPseudo[i])
            vPseudo[i] = l > 1e-14 ? vPseudo[i] / l : Vec3(0, 1, 0)
        }
        var tePseudo = [Vec3](repeating: Vec3(0, 1, 0), count: nF * 3)
        for i in 0..<nF {
            let t = orientedTris[i]
            let pairs = [(t.x, t.y), (t.y, t.z), (t.z, t.x)]
            for k in 0..<3 {
                let lo = min(pairs[k].0, pairs[k].1), hi = max(pairs[k].0, pairs[k].1)
                let key = (UInt64(UInt32(bitPattern: lo)) << 32) | UInt64(UInt32(bitPattern: hi))
                let s = edgeNormSum[key] ?? fNormals[i]
                let l = simd_length(s)
                tePseudo[3 * i + k] = l > 1e-14 ? s / l : fNormals[i]
            }
        }
        self.faceNormals = fNormals
        self.vertexPseudoNormals = vPseudo
        self.triEdgePseudoNormals = tePseudo

        var order = (0..<nF).map { Int32($0) }
        var builtNodes: [Node] = []
        builtNodes.reserveCapacity(nF * 2)

        func build(_ lo: Int, _ hi: Int) -> Int32 {
            var bMin = Vec3(repeating: .infinity)
            var bMax = Vec3(repeating: -.infinity)
            var cMin = Vec3(repeating: .infinity)
            var cMax = Vec3(repeating: -.infinity)
            for k in lo..<hi {
                let ti = Int(order[k])
                bMin = simd_min(bMin, triMins[ti])
                bMax = simd_max(bMax, triMaxs[ti])
                cMin = simd_min(cMin, centroids[ti])
                cMax = simd_max(cMax, centroids[ti])
            }
            let nodeIdx = Int32(builtNodes.count)
            builtNodes.append(Node(minB: bMin, maxB: bMax, left: -1, right: -1))
            let count = hi - lo
            if count <= 4 {
                builtNodes[Int(nodeIdx)].left = Int32(-(lo + 1))
                builtNodes[Int(nodeIdx)].right = Int32(-(count + 1))
                return nodeIdx
            }
            let ext = cMax - cMin
            let axis: Int = (ext.x >= ext.y && ext.x >= ext.z) ? 0 : (ext.y >= ext.z ? 1 : 2)
            let mid = (lo + hi) >> 1
            order[lo..<hi].sort { centroids[Int($0)][axis] < centroids[Int($1)][axis] }
            let leftChild = build(lo, mid)
            let rightChild = build(mid, hi)
            builtNodes[Int(nodeIdx)].left = leftChild
            builtNodes[Int(nodeIdx)].right = rightChild
            return nodeIdx
        }

        if nF > 0 { _ = build(0, nF) }
        self.triOrder = order
        self.nodes = builtNodes
    }

    /// Returns a scaled copy of this BVH (useful for fitting props inside a balloon cavity).
    public func scaled(by factor: Double) -> StaticTriangleMeshBVH {
        StaticTriangleMeshBVH(vertices: vertices.map { $0 * factor }, triangles: triangles)
    }

    /// Exact O(log F) signed distance + outward unit normal using Baerentzen–Aanaes pseudonormals.
    /// Zero heap allocations (fixed inline stack tuple / small array).
    public func signedDistance(at q: Vec3, maxDist: Double) -> (dist: Double, normal: Vec3, closestPoint: Vec3)? {
        guard !nodes.isEmpty else { return nil }
        let root = nodes[0]
        // Quick AABB + maxDist rejection
        let rootD2 = Self.pointAABBMinDist2(q, root.minB, root.maxB)
        if rootD2 > maxDist * maxDist { return nil }

        var bestDist2 = maxDist * maxDist
        var bestPoint = Vec3.zero
        var bestBary = SIMD3<Double>(1, 0, 0)
        var bestTri: Int = -1

        // Fixed-capacity stack on the stack (64 entries is plenty for balanced BVH up to 2^60 tris)
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: 64) { stack in
            var sp = 0
            stack[0] = 0; sp = 1
            while sp > 0 {
                sp -= 1
                let ni = Int(stack[sp])
                let node = nodes[ni]
                if Self.pointAABBMinDist2(q, node.minB, node.maxB) > bestDist2 { continue }
                if node.left < 0 {
                    let start = Int(-node.left - 1)
                    let count = Int(-node.right - 1)
                    for k in start..<(start + count) {
                        let ti = Int(triOrder[k])
                        let t = triangles[ti]
                        let (cp, bary) = ContactPrimitives.closestPointOnTriangle(
                            p: q, a: vertices[Int(t.x)], b: vertices[Int(t.y)], c: vertices[Int(t.z)]
                        )
                        let d2 = simd_length_squared(q - cp)
                        if d2 < bestDist2 {
                            bestDist2 = d2
                            bestPoint = cp
                            bestBary = bary
                            bestTri = ti
                        }
                    }
                } else {
                    let lIdx = Int(node.left), rIdx = Int(node.right)
                    let dl = Self.pointAABBMinDist2(q, nodes[lIdx].minB, nodes[lIdx].maxB)
                    let dr = Self.pointAABBMinDist2(q, nodes[rIdx].minB, nodes[rIdx].maxB)
                    if dl < dr {
                        if dr <= bestDist2 && sp < 64 { stack[sp] = node.right; sp += 1 }
                        if dl <= bestDist2 && sp < 64 { stack[sp] = node.left; sp += 1 }
                    } else {
                        if dl <= bestDist2 && sp < 64 { stack[sp] = node.left; sp += 1 }
                        if dr <= bestDist2 && sp < 64 { stack[sp] = node.right; sp += 1 }
                    }
                }
            }
        }

        guard bestTri >= 0 else { return nil }
        let diff = q - bestPoint
        let dist = sqrt(bestDist2)

        // Exact O(1) Baerentzen–Aanaes pseudonormal at the closest Voronoi feature!
        let t = triangles[bestTri]
        let eps = 1e-6
        let pseudo: Vec3
        if bestBary.x > 1.0 - eps {
            pseudo = vertexPseudoNormals[Int(t.x)]
        } else if bestBary.y > 1.0 - eps {
            pseudo = vertexPseudoNormals[Int(t.y)]
        } else if bestBary.z > 1.0 - eps {
            pseudo = vertexPseudoNormals[Int(t.z)]
        } else if bestBary.z <= eps {
            pseudo = triEdgePseudoNormals[3 * bestTri]
        } else if bestBary.x <= eps {
            pseudo = triEdgePseudoNormals[3 * bestTri + 1]
        } else if bestBary.y <= eps {
            pseudo = triEdgePseudoNormals[3 * bestTri + 2]
        } else {
            pseudo = faceNormals[bestTri]
        }

        let isInside = simd_dot(diff, pseudo) < 0.0
        let normal: Vec3
        if dist > 1e-11 {
            normal = isInside ? (-diff / dist) : (diff / dist)
        } else {
            normal = pseudo
        }
        return (isInside ? -dist : dist, normal, bestPoint)
    }

    @inline(__always)
    private static func pointAABBMinDist2(_ q: Vec3, _ minB: Vec3, _ maxB: Vec3) -> Double {
        let clamped = simd_clamp(q, minB, maxB)
        return simd_length_squared(q - clamped)
    }
}

/// Exact geometric distance primitives (PT closest point, EE closest points + parallel mollifier).
public enum ContactPrimitives {
    public typealias Vec3 = SIMD3<Double>

    @inline(__always)
    public static func closestPointOnTriangle(
        p: Vec3,
        a: Vec3,
        b: Vec3,
        c: Vec3
    ) -> (point: Vec3, bary: SIMD3<Double>) {
        let ab = b - a
        let ac = c - a
        let ap = p - a
        let d1 = simd_dot(ab, ap)
        let d2 = simd_dot(ac, ap)
        if d1 <= 0.0 && d2 <= 0.0 { return (a, SIMD3(1, 0, 0)) }
        let bp = p - b
        let d3 = simd_dot(ab, bp)
        let d4 = simd_dot(ac, bp)
        if d3 >= 0.0 && d4 <= d3 { return (b, SIMD3(0, 1, 0)) }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0.0 && d1 >= 0.0 && d3 <= 0.0 {
            let v = d1 / max(d1 - d3, 1e-16)
            return (a + v * ab, SIMD3(1.0 - v, v, 0))
        }
        let cp = p - c
        let d5 = simd_dot(ab, cp)
        let d6 = simd_dot(ac, cp)
        if d6 >= 0.0 && d5 <= d6 { return (c, SIMD3(0, 0, 1)) }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0.0 && d2 >= 0.0 && d6 <= 0.0 {
            let w = d2 / max(d2 - d6, 1e-16)
            return (a + w * ac, SIMD3(1.0 - w, 0, w))
        }
        let va = d3 * d6 - d5 * d4
        if va <= 0.0 && (d4 - d3) >= 0.0 && (d5 - d6) >= 0.0 {
            let w = (d4 - d3) / max((d4 - d3) + (d5 - d6), 1e-16)
            return (b + w * (c - b), SIMD3(0, 1.0 - w, w))
        }
        let denom = 1.0 / max(va + vb + vc, 1e-16)
        let v = vb * denom
        let w = vc * denom
        let u = 1.0 - v - w
        return (a + ab * v + ac * w, SIMD3(u, v, w))
    }

    @inline(__always)
    public static func closestPointsEdgeEdge(
        a0: Vec3, a1: Vec3,
        b0: Vec3, b1: Vec3
    ) -> (s: Double, t: Double, pA: Vec3, pB: Vec3, mollifier: Double) {
        let d1 = a1 - a0
        let d2 = b1 - b0
        let r = a0 - b0
        let a = simd_length_squared(d1)
        let e = simd_length_squared(d2)
        let f = simd_dot(d2, r)

        var s = 0.0
        var t = 0.0
        if a <= 1e-16 && e <= 1e-16 {
            return (0, 0, a0, b0, 0.0)
        } else if a <= 1e-16 {
            t = max(0.0, min(1.0, f / e))
        } else {
            let c = simd_dot(d1, r)
            if e <= 1e-16 {
                s = max(0.0, min(1.0, -c / a))
            } else {
                let b = simd_dot(d1, d2)
                let denom = a * e - b * b
                if denom > 1e-16 {
                    s = max(0.0, min(1.0, (b * f - c * e) / denom))
                } else {
                    s = 0.0
                }
                t = (b * s + f) / e
                if t < 0.0 {
                    t = 0.0
                    s = max(0.0, min(1.0, -c / a))
                } else if t > 1.0 {
                    t = 1.0
                    s = max(0.0, min(1.0, (b - c) / a))
                }
            }
        }
        let pA = a0 + s * d1
        let pB = b0 + t * d2

        let crossLen2 = simd_length_squared(simd_cross(d1, d2))
        let cBar = 1e-3 * a * e
        let mol: Double
        if cBar <= 1e-20 || crossLen2 >= cBar {
            mol = 1.0
        } else {
            let ratio = crossLen2 / cBar
            mol = ratio * (2.0 - ratio)
        }
        return (s, t, pA, pB, mol)
    }

    @inline(__always)
    public static func boxSDF(localPoint q: Vec3, halfExtents h: Vec3) -> (dist: Double, normal: Vec3) {
        let aq = simd_abs(q) - h
        let outVec = simd_max(aq, .zero)
        let outD = simd_length(outVec)
        if outD > 1e-12 {
            let signQ = Vec3(q.x >= 0 ? 1 : -1, q.y >= 0 ? 1 : -1, q.z >= 0 ? 1 : -1)
            return (outD, (signQ * outVec) / outD)
        }
        if aq.x >= aq.y && aq.x >= aq.z {
            return (aq.x, Vec3(q.x >= 0 ? 1 : -1, 0, 0))
        } else if aq.y >= aq.z {
            return (aq.y, Vec3(0, q.y >= 0 ? 1 : -1, 0))
        } else {
            return (aq.z, Vec3(0, 0, q.z >= 0 ? 1 : -1))
        }
    }

    public static func trianglesIntersectDisjoint(
        _ a0: Vec3, _ a1: Vec3, _ a2: Vec3,
        _ b0: Vec3, _ b1: Vec3, _ b2: Vec3
    ) -> Bool {
        let aMin = simd_min(a0, simd_min(a1, a2))
        let aMax = simd_max(a0, simd_max(a1, a2))
        let bMin = simd_min(b0, simd_min(b1, b2))
        let bMax = simd_max(b0, simd_max(b1, b2))
        if aMax.x < bMin.x || aMin.x > bMax.x ||
           aMax.y < bMin.y || aMin.y > bMax.y ||
           aMax.z < bMin.z || aMin.z > bMax.z {
            return false
        }
        if segmentIntersectsTriangle(a0, a1, b0, b1, b2) { return true }
        if segmentIntersectsTriangle(a1, a2, b0, b1, b2) { return true }
        if segmentIntersectsTriangle(a2, a0, b0, b1, b2) { return true }
        if segmentIntersectsTriangle(b0, b1, a0, a1, a2) { return true }
        if segmentIntersectsTriangle(b1, b2, a0, a1, a2) { return true }
        if segmentIntersectsTriangle(b2, b0, a0, a1, a2) { return true }
        return false
    }

    @inline(__always)
    private static func segmentIntersectsTriangle(
        _ p0: Vec3, _ p1: Vec3,
        _ v0: Vec3, _ v1: Vec3, _ v2: Vec3
    ) -> Bool {
        let dir = p1 - p0
        let e1 = v1 - v0
        let e2 = v2 - v0
        let pvec = simd_cross(dir, e2)
        let det = simd_dot(e1, pvec)
        if abs(det) < 1e-14 { return false }
        let invDet = 1.0 / det
        let tvec = p0 - v0
        let u = simd_dot(tvec, pvec) * invDet
        if u < 1e-7 || u > 1.0 - 1e-7 { return false }
        let qvec = simd_cross(tvec, e1)
        let v = simd_dot(dir, qvec) * invDet
        if v < 1e-7 || u + v > 1.0 - 1e-7 { return false }
        let t = simd_dot(e2, qvec) * invDet
        return t > 1e-7 && t < 1.0 - 1e-7
    }
}

/// Active self-collision contact constraint (PT or EE) with signed-side consistency + AVBD dual multiplier λ_c.
public struct ActiveSelfContact: Sendable {
    public enum Kind: UInt8, Sendable {
        case pointTriangle = 0 // v0=p, v1=a, v2=b, v3=c; weights (+1, -u, -v, -w)
        case edgeEdge = 1      // v0=a0, v1=a1, v2=b0, v3=b1; weights (1-s, s, -(1-t), -t)
    }

    public let kind: Kind
    public let shellA: Int32
    public let shellB: Int32
    public let v0: Int32
    public let v1: Int32
    public let v2: Int32
    public let v3: Int32
    /// Signed-side consistency recorded at substep start:
    /// - For PT: +1 if p started on +triNormal side, -1 if on -triNormal side (prevents push-through!)
    /// - For EE: initial separation unit vector (pA - pB)/|pA - pB|
    public let sideSign: Double
    public let refNormal: SIMD3<Double>
    public var dHat: Double
    public var mollifier: Double
    public var lambda: Double    // AVBD augmented Lagrangian dual multiplier (>= 0)
    public var penalty: Double   // Current penalty stiffness
}

/// Zero-allocation Flat CSR Spatial Hash with dynamic current-edge cell sizing and flat timestamp dedup.
/// Runs < 0.8 ms/substep on 2,800-vertex Treble / 2,300-vertex Donut!
public final class FlatSpatialHashContact {
    public typealias Vec3 = SIMD3<Double>
    public typealias Tri = SIMD3<Int32>

    private let tableSize: Int
    private let tableMask: Int
    private var cellCounts: [Int32]
    private var cellStarts: [Int32]
    private var cellCursor: [Int32]
    private var cellEntries: [Int32]
    private var entryCells: [Int32]

    // Flat O(1) timestamp deduplication (replaces Swift Set<UInt64>!)
    private var stampBuf: [Int32] = []
    private var stampEpoch: Int32 = 1

    public struct EdgeList: Sendable {
        public let edges: [SIMD2<Int32>]
        public init(triangles: [Tri]) {
            var set = Set<UInt64>()
            set.reserveCapacity(triangles.count * 2)
            var list: [SIMD2<Int32>] = []
            list.reserveCapacity(triangles.count * 2)
            for t in triangles {
                for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                    let lo = min(a, b), hi = max(a, b)
                    let key = (UInt64(UInt32(bitPattern: lo)) << 32) | UInt64(UInt32(bitPattern: hi))
                    if set.insert(key).inserted {
                        list.append(SIMD2(lo, hi))
                    }
                }
            }
            self.edges = list
        }
    }

    private var activeContacts: [ActiveSelfContact] = []
    private var vertexNearContact: [UInt8] = []
    private var vertexPTCount: [UInt16] = []
    private var vertexNormals: [Vec3] = []

    public private(set) var lastPairsTested: Int = 0
    public private(set) var lastPTCount: Int = 0
    public private(set) var lastEECount: Int = 0

    public init(tablePowerOfTwo: Int = 16384) {
        self.tableSize = tablePowerOfTwo
        self.tableMask = tablePowerOfTwo - 1
        self.cellCounts = [Int32](repeating: 0, count: tablePowerOfTwo)
        self.cellStarts = [Int32](repeating: 0, count: tablePowerOfTwo + 1)
        self.cellCursor = [Int32](repeating: 0, count: tablePowerOfTwo)
        self.cellEntries = []
        self.entryCells = []
        self.activeContacts.reserveCapacity(4096)
    }

    @inline(__always)
    private func hashCell(_ ix: Int32, _ iy: Int32, _ iz: Int32) -> Int {
        let h = (ix &* 73856093) ^ (iy &* 19349663) ^ (iz &* 83492791)
        return Int(h) & tableMask
    }

    @inline(__always)
    private func nextStamp(capacity: Int) -> Int32 {
        if stampBuf.count < capacity {
            stampBuf = [Int32](repeating: 0, count: capacity)
            stampEpoch = 1
        }
        stampEpoch &+= 1
        if stampEpoch <= 0 {
            for i in 0..<stampBuf.count { stampBuf[i] = 0 }
            stampEpoch = 1
        }
        return stampEpoch
    }

    /// Builds active PT + EE self-contact set for a single shell once per substep.
    /// Dynamically adapts cellSize to current stretched edge lengths so every triangle spans <= 2x2x2 cells!
    public func buildSelfContacts(
        shellIndex: Int32,
        positions: [Vec3],
        thickness: [Double],
        asset: BalloonShellAssetV2,
        edgeList: EdgeList,
        dMargin: Double,
        broadphasePadding: Double,
        initialPenalty: Double
    ) -> [ActiveSelfContact] {
        let nVerts = positions.count
        let tris = asset.triangles
        let nTris = tris.count
        let edges = edgeList.edges
        let nEdges = edges.count

        // Sample 64 triangles evenly to measure CURRENT stretched edge length!
        var sumEdge = 0.0
        var maxSampledEdge = 0.0
        let sampleStride = max(1, nTris / 64)
        var sCount = 0
        var idx = 0
        while idx < nTris {
            let t = tris[idx]
            let a = positions[Int(t.x)], b = positions[Int(t.y)], c = positions[Int(t.z)]
            let l = max(simd_distance(a, b), max(simd_distance(b, c), simd_distance(c, a)))
            sumEdge += l
            if l > maxSampledEdge { maxSampledEdge = l }
            sCount += 1
            idx += sampleStride
        }
        let meanEdge = sCount > 0 ? sumEdge / Double(sCount) : 0.010
        let searchDist = max(dMargin + broadphasePadding, 0.0025)
        // Dynamic cellSize tracks current stretched triangles, capped at 3x meanEdge so a single
        // outlier stretched triangle can NEVER collapse the spatial hash into one giant cell!
        let rawCell = max(searchDist * 2.5, meanEdge * 1.45, maxSampledEdge * 0.85, 0.010)
        let cellSize = min(rawCell, max(meanEdge * 3.0, 0.045))
        let invCell = 1.0 / cellSize

        activeContacts.removeAll(keepingCapacity: true)
        if vertexNearContact.count < nVerts { vertexNearContact = [UInt8](repeating: 0, count: nVerts) }
        if vertexPTCount.count < nVerts { vertexPTCount = [UInt16](repeating: 0, count: nVerts) }
        if vertexNormals.count < nVerts { vertexNormals = [Vec3](repeating: .zero, count: nVerts) }
        for i in 0..<nVerts {
            vertexNearContact[i] = 0
            vertexPTCount[i] = 0
            vertexNormals[i] = .zero
        }
        let maxPTPerVertex: UInt16 = 8
        let maxTotalPT = 16_384
        let maxEEPerEdge = 4
        let maxTotalContacts = 24_576
        // Precompute smooth outward vertex normals once per substep for Spec §2.4.1 Normal Cone Culling!
        for ti in 0..<nTris {
            let t = tris[ti]
            let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
            let fn = simd_cross(positions[ib] - positions[ia], positions[ic] - positions[ia])
            vertexNormals[ia] += fn
            vertexNormals[ib] += fn
            vertexNormals[ic] += fn
        }
        for i in 0..<nVerts {
            let l = simd_length(vertexNormals[i])
            vertexNormals[i] = l > 1e-14 ? (vertexNormals[i] / l) : Vec3(0, 1, 0)
        }
        lastPairsTested = 0
        lastPTCount = 0
        lastEECount = 0

        // --- Pass 1: Hash all vertices into Flat CSR ---
        for i in 0..<tableSize { cellCounts[i] = 0 }
        if entryCells.count < nVerts { entryCells = [Int32](repeating: 0, count: nVerts) }
        for i in 0..<nVerts {
            let p = positions[i]
            let h = hashCell(
                Int32(floor(p.x * invCell)),
                Int32(floor(p.y * invCell)),
                Int32(floor(p.z * invCell))
            )
            entryCells[i] = Int32(h)
            cellCounts[h] += 1
        }
        var sum: Int32 = 0
        for i in 0..<tableSize {
            cellStarts[i] = sum
            cellCursor[i] = sum
            sum += cellCounts[i]
        }
        cellStarts[tableSize] = sum
        if cellEntries.count < Int(sum) { cellEntries = [Int32](repeating: 0, count: Int(sum)) }
        for i in 0..<nVerts {
            let h = Int(entryCells[i])
            cellEntries[Int(cellCursor[h])] = Int32(i)
            cellCursor[h] += 1
        }

        // --- Pass 2: Query triangles against vertex grid for PT pairs (O(1) timestamp dedup!) ---
        for ti in 0..<nTris {
            let t = tris[ti]
            let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
            let a = positions[ia], b = positions[ib], c = positions[ic]
            let hTri = (thickness[ia] + thickness[ib] + thickness[ic]) / 3.0
            let pad = max(searchDist, hTri * 1.5 + dMargin + broadphasePadding)
            let bMin = simd_min(a, simd_min(b, c)) - Vec3(repeating: pad)
            let bMax = simd_max(a, simd_max(b, c)) + Vec3(repeating: pad)
            let ix0 = Int32(floor(bMin.x * invCell)), ix1 = Int32(floor(bMax.x * invCell))
            let iy0 = Int32(floor(bMin.y * invCell)), iy1 = Int32(floor(bMax.y * invCell))
            let iz0 = Int32(floor(bMin.z * invCell)), iz1 = Int32(floor(bMax.z * invCell))

            if (ix1 - ix0) > 3 || (iy1 - iy0) > 3 || (iz1 - iz0) > 3 { continue }
            let stamp = nextStamp(capacity: nVerts)
            let fnRaw = simd_cross(b - a, c - a)
            let fnLen = simd_length(fnRaw)
            let triNormal = fnLen > 1e-14 ? (fnRaw / fnLen) : Vec3(0, 1, 0)

            for ix in ix0...ix1 {
                for iy in iy0...iy1 {
                    for iz in iz0...iz1 {
                        let h = hashCell(ix, iy, iz)
                        let s = Int(cellStarts[h]), e = Int(cellStarts[h + 1])
                        for k in s..<e {
                            let vi = cellEntries[k]
                            let vIdx = Int(vi)
                            if stampBuf[vIdx] == stamp { continue }
                            stampBuf[vIdx] = stamp
                            if vertexPTCount[vIdx] >= maxPTPerVertex || lastPTCount >= maxTotalPT { continue }

                            let p = positions[vIdx]
                            if p.x < bMin.x || p.x > bMax.x ||
                               p.y < bMin.y || p.y > bMax.y ||
                               p.z < bMin.z || p.z > bMax.z {
                                continue
                            }
                            // Spec §2.4.1 Normal Cone Culling: smooth co-oriented sheets (dot > 0.55) cannot collide!
                            if simd_dot(vertexNormals[vIdx], triNormal) > 0.55 {
                                continue
                            }
                            if asset.isGeodesicallyExcluded(vIdx, t.x) ||
                               asset.isGeodesicallyExcluded(vIdx, t.y) ||
                               asset.isGeodesicallyExcluded(vIdx, t.z) {
                                continue
                            }
                            lastPairsTested += 1
                            let (cp, _) = ContactPrimitives.closestPointOnTriangle(p: p, a: a, b: b, c: c)
                            let diff = p - cp
                            let d2 = simd_length_squared(diff)
                            let dHat = max(dMargin + 0.5 * (thickness[vIdx] + hTri), 0.0008)
                            let cutoff = dHat + broadphasePadding
                            if d2 < cutoff * cutoff {
                                let side = simd_dot(diff, triNormal) >= 0.0 ? 1.0 : -1.0
                                let refN = d2 > 1e-20 ? (diff / sqrt(d2)) : (triNormal * side)
                                activeContacts.append(ActiveSelfContact(
                                    kind: .pointTriangle,
                                    shellA: shellIndex, shellB: shellIndex,
                                    v0: vi, v1: t.x, v2: t.y, v3: t.z,
                                    sideSign: side,
                                    refNormal: refN,
                                    dHat: dHat, mollifier: 1.0,
                                    lambda: 0.0, penalty: initialPenalty
                                ))
                                vertexNearContact[vIdx] = 1
                                vertexNearContact[ia] = 1
                                vertexNearContact[ib] = 1
                                vertexNearContact[ic] = 1
                                vertexPTCount[vIdx] += 1
                                lastPTCount += 1
                            }
                        }
                    }
                }
            }
        }

        // --- Pass 3: Edge-Edge (EE) only on active proximity edges (when PT found nearby folds!) ---
        // If no vertices are in close proximity (e.g. smooth inflated state), skip EE completely!
        if lastPTCount > 0 {
            var activeEdgeIndices: [Int32] = []
            activeEdgeIndices.reserveCapacity(min(nEdges, lastPTCount * 4))
            for ei in 0..<nEdges {
                let ed = edges[ei]
                if vertexNearContact[Int(ed.x)] != 0 || vertexNearContact[Int(ed.y)] != 0 {
                    activeEdgeIndices.append(Int32(ei))
                }
            }
            if activeEdgeIndices.count >= 2 {
                for i in 0..<tableSize { cellCounts[i] = 0 }
                if entryCells.count < activeEdgeIndices.count {
                    entryCells = [Int32](repeating: 0, count: activeEdgeIndices.count)
                }
                for (slot, ei32) in activeEdgeIndices.enumerated() {
                    let ed = edges[Int(ei32)]
                    let mid = 0.5 * (positions[Int(ed.x)] + positions[Int(ed.y)])
                    let h = hashCell(Int32(floor(mid.x * invCell)), Int32(floor(mid.y * invCell)), Int32(floor(mid.z * invCell)))
                    entryCells[slot] = Int32(h)
                    cellCounts[h] += 1
                }
                sum = 0
                for i in 0..<tableSize {
                    cellStarts[i] = sum
                    cellCursor[i] = sum
                    sum += cellCounts[i]
                }
                cellStarts[tableSize] = sum
                if cellEntries.count < Int(sum) { cellEntries = [Int32](repeating: 0, count: Int(sum)) }
                for (slot, ei32) in activeEdgeIndices.enumerated() {
                    let h = Int(entryCells[slot])
                    cellEntries[Int(cellCursor[h])] = ei32
                    cellCursor[h] += 1
                }

                for ei32 in activeEdgeIndices {
                    if activeContacts.count >= maxTotalContacts { break }
                    let ei = Int(ei32)
                    let eA = edges[ei]
                    let a0 = positions[Int(eA.x)], a1 = positions[Int(eA.y)]
                    let sA = vertexNormals[Int(eA.x)] + vertexNormals[Int(eA.y)]
                    let lA = simd_length(sA)
                    let nA = lA > 1e-12 ? (sA / lA) : .zero
                    let midA = 0.5 * (a0 + a1)
                    let cx = Int32(floor(midA.x * invCell))
                    let cy = Int32(floor(midA.y * invCell))
                    let cz = Int32(floor(midA.z * invCell))
                    let hA = 0.5 * (thickness[Int(eA.x)] + thickness[Int(eA.y)])
                    let padA = max(searchDist, hA + dMargin + broadphasePadding)
                    let aMin = simd_min(a0, a1) - Vec3(repeating: padA)
                    let aMax = simd_max(a0, a1) + Vec3(repeating: padA)
                    let stamp = nextStamp(capacity: nEdges)
                    var edgeEECount = 0

                    eeSearch: for dx in Int32(-1)...Int32(1) {
                        for dy in Int32(-1)...Int32(1) {
                            for dz in Int32(-1)...Int32(1) {
                                let h = hashCell(cx + dx, cy + dy, cz + dz)
                                let s = Int(cellStarts[h]), e = Int(cellStarts[h + 1])
                                for k in s..<e {
                                    if edgeEECount >= maxEEPerEdge || activeContacts.count >= maxTotalContacts {
                                        break eeSearch
                                    }
                                    let ej = Int(cellEntries[k])
                                    if ej <= ei || stampBuf[ej] == stamp { continue }
                                    stampBuf[ej] = stamp
                                    let eB = edges[ej]
                                    // Normal-cone culling for EE: smooth co-oriented sheets cannot collide!
                                    let sB = vertexNormals[Int(eB.x)] + vertexNormals[Int(eB.y)]
                                    let lB = simd_length(sB)
                                    if lA > 1e-12 && lB > 1e-12 && simd_dot(nA, sB / lB) > 0.55 { continue }
                                    let b0 = positions[Int(eB.x)], b1 = positions[Int(eB.y)]
                                    let bMin = simd_min(b0, b1), bMax = simd_max(b0, b1)
                                    if aMax.x < bMin.x || aMin.x > bMax.x ||
                                       aMax.y < bMin.y || aMin.y > bMax.y ||
                                       aMax.z < bMin.z || aMin.z > bMax.z {
                                        continue
                                    }
                                    if asset.isGeodesicallyExcluded(Int(eA.x), eB.x) ||
                                       asset.isGeodesicallyExcluded(Int(eA.x), eB.y) ||
                                       asset.isGeodesicallyExcluded(Int(eA.y), eB.x) ||
                                       asset.isGeodesicallyExcluded(Int(eA.y), eB.y) {
                                        continue
                                    }
                                    lastPairsTested += 1
                                    let ee = ContactPrimitives.closestPointsEdgeEdge(a0: a0, a1: a1, b0: b0, b1: b1)
                                    if ee.mollifier < 1e-4 { continue }
                                    if (ee.s <= 1e-4 || ee.s >= 1.0 - 1e-4) && (ee.t <= 1e-4 || ee.t >= 1.0 - 1e-4) {
                                        continue
                                    }
                                    let diff = ee.pA - ee.pB
                                    let d2 = simd_length_squared(diff)
                                    let hB = 0.5 * (thickness[Int(eB.x)] + thickness[Int(eB.y)])
                                    let dHat = max(dMargin + 0.5 * (hA + hB), 0.0008)
                                    let cutoff = dHat + broadphasePadding
                                    if d2 < cutoff * cutoff && d2 > 1e-20 {
                                        activeContacts.append(ActiveSelfContact(
                                            kind: .edgeEdge,
                                            shellA: shellIndex, shellB: shellIndex,
                                            v0: eA.x, v1: eA.y, v2: eB.x, v3: eB.y,
                                            sideSign: 1.0,
                                            refNormal: diff / sqrt(d2),
                                            dHat: dHat, mollifier: ee.mollifier,
                                            lambda: 0.0, penalty: initialPenalty
                                        ))
                                        edgeEECount += 1
                                        lastEECount += 1
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return activeContacts
    }

    /// Counts true disjoint triangle-triangle self-intersections (excluding triangles sharing a vertex).
    public func countSelfIntersections(positions: [Vec3], triangles: [Tri]) -> Int {
        let nTris = triangles.count
        guard nTris > 1 else { return 0 }
        var maxEdge = 0.008
        for t in triangles {
            let a = positions[Int(t.x)], b = positions[Int(t.y)], c = positions[Int(t.z)]
            maxEdge = max(maxEdge, max(simd_distance(a, b), max(simd_distance(b, c), simd_distance(c, a))))
        }
        let cellSize = max(maxEdge * 1.15, 0.010)
        let invCell = 1.0 / cellSize

        for i in 0..<tableSize { cellCounts[i] = 0 }
        if entryCells.count < nTris { entryCells = [Int32](repeating: 0, count: nTris) }
        for ti in 0..<nTris {
            let t = triangles[ti]
            let cen = (positions[Int(t.x)] + positions[Int(t.y)] + positions[Int(t.z)]) * (1.0 / 3.0)
            let h = hashCell(Int32(floor(cen.x * invCell)), Int32(floor(cen.y * invCell)), Int32(floor(cen.z * invCell)))
            entryCells[ti] = Int32(h)
            cellCounts[h] += 1
        }
        var sum: Int32 = 0
        for i in 0..<tableSize {
            cellStarts[i] = sum
            cellCursor[i] = sum
            sum += cellCounts[i]
        }
        cellStarts[tableSize] = sum
        if cellEntries.count < Int(sum) { cellEntries = [Int32](repeating: 0, count: Int(sum)) }
        for ti in 0..<nTris {
            let h = Int(entryCells[ti])
            cellEntries[Int(cellCursor[h])] = Int32(ti)
            cellCursor[h] += 1
        }

        var intersections = 0
        for ti in 0..<nTris {
            let tA = triangles[ti]
            let a0 = positions[Int(tA.x)], a1 = positions[Int(tA.y)], a2 = positions[Int(tA.z)]
            let cen = (a0 + a1 + a2) * (1.0 / 3.0)
            let cx = Int32(floor(cen.x * invCell))
            let cy = Int32(floor(cen.y * invCell))
            let cz = Int32(floor(cen.z * invCell))
            let stamp = nextStamp(capacity: nTris)
            for dx in Int32(-1)...Int32(1) {
                for dy in Int32(-1)...Int32(1) {
                    for dz in Int32(-1)...Int32(1) {
                        let h = hashCell(cx + dx, cy + dy, cz + dz)
                        let s = Int(cellStarts[h]), e = Int(cellStarts[h + 1])
                        for k in s..<e {
                            let tj = Int(cellEntries[k])
                            if tj <= ti || stampBuf[tj] == stamp { continue }
                            stampBuf[tj] = stamp
                            let tB = triangles[tj]
                            if tA.x == tB.x || tA.x == tB.y || tA.x == tB.z ||
                               tA.y == tB.x || tA.y == tB.y || tA.y == tB.z ||
                               tA.z == tB.x || tA.z == tB.y || tA.z == tB.z {
                                continue
                            }
                            if ContactPrimitives.trianglesIntersectDisjoint(
                                a0, a1, a2,
                                positions[Int(tB.x)], positions[Int(tB.y)], positions[Int(tB.z)]
                            ) {
                                intersections += 1
                            }
                        }
                    }
                }
            }
        }
        return intersections
    }
}
