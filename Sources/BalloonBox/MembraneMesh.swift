import Foundation
import simd

/// Closest points on a fixed triangle surface: a bounding-box tree over the triangles, split evenly
/// along their Morton order, searched nearest box first.
struct TriangleTree: Sendable {
    struct Hit: Sendable {
        var point: SIMD3<Double>
        var triangle: Int
        var distanceSquared: Double
    }

    private struct Node: Sendable {
        var lower: SIMD3<Double>
        var upper: SIMD3<Double>
        /// A leaf's first slot in `order`, or an inner node's left child (its right child follows its subtree).
        var first: Int32
        /// Triangles in a leaf; 0 for an inner node, whose right child is `right`.
        var count: Int32
        var right: Int32
    }

    let vertices: [SIMD3<Double>]
    let triangles: [SIMD3<Int32>]
    private let order: [Int32]
    private let nodes: [Node]

    init(vertices: [SIMD3<Double>], triangles: [SIMD3<Int32>]) {
        self.vertices = vertices
        self.triangles = triangles
        var low = SIMD3(repeating: Double.infinity), high = SIMD3(repeating: -Double.infinity)
        var centres = [SIMD3<Double>](repeating: .zero, count: triangles.count)
        for (i, t) in triangles.enumerated() {
            centres[i] = (vertices[Int(t.x)] + vertices[Int(t.y)] + vertices[Int(t.z)]) / 3
            low = simd_min(low, centres[i])
            high = simd_max(high, centres[i])
        }
        // 14 bits a side of Morton code above 22 bits of triangle index.
        func spread(_ value: UInt64) -> UInt64 {
            var x = value & 0x3FFF
            x = (x | x << 16) & 0x0000_FF00_00FF
            x = (x | x << 8) & 0x00F0_0F00_F00F
            x = (x | x << 4) & 0x0C30_C30C_30C3
            x = (x | x << 2) & 0x2492_4924_9249
            return x
        }
        let scale = 16383 / simd_max(high - low, SIMD3(repeating: 1e-12))
        var keys = [UInt64](repeating: 0, count: triangles.count)
        for i in triangles.indices {
            let q = simd_clamp((centres[i] - low) * scale, .zero, SIMD3(repeating: 16383))
            keys[i] = (spread(UInt64(q.x)) | spread(UInt64(q.y)) << 1 | spread(UInt64(q.z)) << 2) << 22 | UInt64(i)
        }
        keys.sort()
        let order = keys.map { Int32($0 & 0x3F_FFFF) }
        precondition(triangles.count < 1 << 22, "too many triangles for the tree's keys")
        self.order = order
        var nodes: [Node] = []
        nodes.reserveCapacity(triangles.count / 3 + 1)
        func build(_ start: Int, _ end: Int) -> Int {
            let index = nodes.count
            nodes.append(Node(lower: .zero, upper: .zero, first: Int32(start), count: Int32(end - start), right: -1))
            if end - start <= 6 {
                var lo = SIMD3(repeating: Double.infinity), hi = SIMD3(repeating: -Double.infinity)
                for slot in start..<end {
                    let t = triangles[Int(order[slot])]
                    for k in 0..<3 { lo = simd_min(lo, vertices[Int(t[k])]); hi = simd_max(hi, vertices[Int(t[k])]) }
                }
                nodes[index].lower = lo
                nodes[index].upper = hi
            } else {
                let middle = (start + end) / 2
                let left = build(start, middle), right = build(middle, end)
                nodes[index] = Node(lower: simd_min(nodes[left].lower, nodes[right].lower),
                                    upper: simd_max(nodes[left].upper, nodes[right].upper),
                                    first: Int32(left), count: 0, right: Int32(right))
            }
            return index
        }
        if !triangles.isEmpty { _ = build(0, triangles.count) }
        self.nodes = nodes
    }

    /// The closest point of the surface to `p`. A known point of the surface near `p`, when given,
    /// bounds the search from the start; it comes back (with triangle −1) if nothing is closer.
    func closest(to p: SIMD3<Double>, near known: SIMD3<Double>? = nil) -> Hit {
        search(p, near: known) { _ in true }
    }

    /// The closest point to `p` of the triangles `accept` keeps (by index); triangle −1 when it keeps none.
    func closest(to p: SIMD3<Double>, where accept: (Int) -> Bool) -> Hit {
        search(p, near: nil, accept)
    }

    @inline(__always)
    private func search(_ p: SIMD3<Double>, near known: SIMD3<Double>?, _ accept: (Int) -> Bool) -> Hit {
        var best = Hit(point: known ?? p, triangle: -1, distanceSquared: known.map { simd_distance_squared(p, $0) } ?? .infinity)
        guard !nodes.isEmpty else { return best }
        func boxDistance(_ index: Int) -> Double {
            let outside = simd_max(simd_max(nodes[index].lower - p, p - nodes[index].upper), .zero)
            return simd_length_squared(outside)
        }
        withUnsafeTemporaryAllocation(of: (Int32, Double).self, capacity: 128) { stack in
            stack[0] = (0, boxDistance(0))
            var top = 1
            while top > 0 {
                top -= 1
                let (index, distance) = stack[top]
                guard distance < best.distanceSquared else { continue }
                let node = nodes[Int(index)]
                if node.count > 0 {
                    for slot in Int(node.first)..<Int(node.first + node.count) {
                        let triangle = Int(order[slot])
                        guard accept(triangle) else { continue }
                        let t = triangles[triangle]
                        let q = Self.closestPoint(p, vertices[Int(t.x)], vertices[Int(t.y)], vertices[Int(t.z)])
                        let d = simd_distance_squared(p, q)
                        if d < best.distanceSquared { best = Hit(point: q, triangle: triangle, distanceSquared: d) }
                    }
                } else {
                    let left = Int(node.first), right = Int(node.right)
                    let toLeft = boxDistance(left), toRight = boxDistance(right)
                    // The nearer child goes on top, to be searched first.
                    if toLeft < toRight {
                        stack[top] = (Int32(right), toRight); stack[top + 1] = (Int32(left), toLeft)
                    } else {
                        stack[top] = (Int32(left), toLeft); stack[top + 1] = (Int32(right), toRight)
                    }
                    top += 2
                }
            }
        }
        return best
    }

    /// The closest point of triangle abc to p (Ericson, Real-Time Collision Detection 5.1.5).
    static func closestPoint(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0 && d2 <= 0 { return a }
        let bp = p - b
        let d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0 && d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
        let cp = p - c
        let d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0 && d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 { return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))) }
        let denominator = 1 / (va + vb + vc)
        return a + ab * (vb * denominator) + ac * (vc * denominator)
    }
}

/// Coarsens a fine open surface into near-even triangles for the membrane solver (BX-43). Short edges
/// collapse in sweeps at growing lengths, the merged point projected back onto the fine surface; a
/// collapse that would fold a triangle, pinch the surface or make an edge longer than 4/3 of the sweep's
/// length is skipped. Boundary points
/// stay original samples and only merge along the boundary. Then edge flips even out the valences and
/// tangential smoothing evens the spacing, again projected onto the fine surface.
enum SurfaceCoarsener {
    struct Result: Sendable {
        var vertices: [SIMD3<Double>]
        var triangles: [SIMD3<Int32>]
        var boundary: [Bool]
    }

    static func coarsen(vertices: [SIMD3<Double>], triangles: [SIMD3<Int32>], edge target: Double,
                        onto surface: TriangleTree, smoothing passes: Int = 4) throws -> Result {
        try Task.checkCancellation()
        var position = vertices
        var faces = triangles
        var faceAlive = [Bool](repeating: true, count: faces.count)
        var incident = [[Int32]](repeating: [], count: position.count)
        for (index, f) in faces.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            for k in 0..<3 { incident[Int(f[k])].append(Int32(index)) }
        }
        var alive = incident.map { !$0.isEmpty }

        func neighbours(_ v: Int) -> [Int32] {
            var result: [Int32] = []
            for f in incident[v] { for k in 0..<3 where faces[Int(f)][k] != Int32(v) && !result.contains(faces[Int(f)][k]) {
                result.append(faces[Int(f)][k])
            } }
            return result
        }
        // Boundary edges are the ones a single face uses: sort every face's edges and look for loners.
        var keys = [UInt64]()
        keys.reserveCapacity(faces.count * 3)
        for f in faces { for k in 0..<3 {
            let a = UInt64(UInt32(f[k])), b = UInt64(UInt32(f[(k + 1) % 3]))
            keys.append(a < b ? a << 32 | b : b << 32 | a)
        } }
        keys.sort()
        var boundary = [Bool](repeating: false, count: position.count)
        var i = 0
        while i < keys.count {
            var j = i + 1
            while j < keys.count && keys[j] == keys[i] { j += 1 }
            if j - i == 1 { boundary[Int(keys[i] >> 32)] = true; boundary[Int(keys[i] & 0xFFFF_FFFF)] = true }
            i = j
        }
        keys = []

        func normal(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> { simd_cross(b - a, c - a) }
        let projectAbove = 0.2 * target

        /// Merges b into a (or a into b when only b is on the boundary); false when that would be invalid.
        func collapse(_ a: Int, _ b: Int, longest: Double) -> Bool {
            let shared = incident[a].filter { faces[Int($0)].x == Int32(b) || faces[Int($0)].y == Int32(b) || faces[Int($0)].z == Int32(b) }
            guard shared.count == 1 || shared.count == 2 else { return false }
            if boundary[a] && boundary[b] && shared.count == 2 { return false }
            var keep = a, drop = b
            if boundary[b] && !boundary[a] { keep = b; drop = a }
            var target: SIMD3<Double>
            if boundary[keep] {
                target = position[keep]
            } else {
                target = (position[a] + position[b]) / 2
                if simd_distance(position[a], position[b]) > projectAbove { target = surface.closest(to: target, near: position[a]).point }
            }
            // The link condition: the edge's ends share exactly the neighbours opposite it.
            let aroundKeep = neighbours(keep), aroundDrop = neighbours(drop)
            guard aroundKeep.filter({ aroundDrop.contains($0) }).count == shared.count else { return false }
            for n in aroundKeep + aroundDrop where Int(n) != keep && Int(n) != drop {
                if simd_distance_squared(target, position[Int(n)]) > longest * longest { return false }
            }
            for f in incident[keep] + incident[drop] where !shared.contains(f) {
                let corners = faces[Int(f)]
                let before = normal(position[Int(corners.x)], position[Int(corners.y)], position[Int(corners.z)])
                var moved = [position[Int(corners.x)], position[Int(corners.y)], position[Int(corners.z)]]
                for k in 0..<3 where Int(corners[k]) == keep || Int(corners[k]) == drop { moved[k] = target }
                let after = normal(moved[0], moved[1], moved[2])
                let scale = simd_length(before) * simd_length(after)
                if scale < 1e-30 || simd_dot(before, after) < 0.5 * scale { return false }
            }
            for f in shared {
                faceAlive[Int(f)] = false
                for k in 0..<3 { incident[Int(faces[Int(f)][k])].removeAll { $0 == f } }
            }
            for f in incident[drop] {
                for k in 0..<3 where Int(faces[Int(f)][k]) == drop { faces[Int(f)][k] = Int32(keep) }
                incident[keep].append(f)
            }
            incident[drop] = []
            alive[drop] = false
            position[keep] = target
            boundary[keep] = boundary[keep] || boundary[drop]
            return true
        }

        /// One sweep over every vertex, collapsing its edges shorter than 4/5 of `length`.
        func sweep(_ length: Double) throws -> Int {
            let shortest = 0.8 * length, longest = 4.0 / 3.0 * length
            var collapsed = 0
            for v in position.indices {
                if v.isMultiple(of: 4096) { try Task.checkCancellation() }
                guard alive[v] else { continue }
                for n in neighbours(v) where alive[v] && alive[Int(n)] &&
                    simd_distance_squared(position[v], position[Int(n)]) < shortest * shortest {
                    if collapse(v, Int(n), longest: longest) { collapsed += 1 }
                }
            }
            return collapsed
        }
        // Lengths grow level by level, as in isotropic remeshing, so each sweep sees edges of similar size.
        var lengths: [Double] = []
        for f in faces.prefix(2000) { lengths.append(simd_distance(position[Int(f.x)], position[Int(f.y)])) }
        lengths.sort()
        let medianLength = lengths.isEmpty ? target : lengths[lengths.count / 2]
        var level = medianLength > 0 ? 2 * medianLength : target
        while level < target {
            _ = try sweep(level)
            level *= 1.6
        }
        for _ in 0..<4 { _ = try sweep(target) }

        // Compact.
        var index = [Int32](repeating: -1, count: position.count)
        var compactPositions: [SIMD3<Double>] = []
        var compactBoundary: [Bool] = []
        for v in position.indices where alive[v] && !incident[v].isEmpty {
            index[v] = Int32(compactPositions.count)
            compactPositions.append(position[v])
            compactBoundary.append(boundary[v])
        }
        var compactFaces: [SIMD3<Int32>] = []
        for (i, f) in faces.enumerated() where faceAlive[i] { compactFaces.append([index[Int(f.x)], index[Int(f.y)], index[Int(f.z)]]) }
        var result = Result(vertices: compactPositions, triangles: compactFaces, boundary: compactBoundary)
        for _ in 0..<passes {
            try Task.checkCancellation()
            flipTowardEvenValence(&result)
            smoothTangentially(&result, onto: surface)
        }
        return result
    }

    /// Flips interior edges where that brings the four corners' valences closer to 6 (4 on the boundary)
    /// without folding either triangle.
    static func flipTowardEvenValence(_ mesh: inout Result) {
        var faceOfEdge: [SIMD2<Int32>: [Int]] = [:]
        // Edges in the order the triangles first name them: each flip changes the valences later flips weigh, so the
        // visiting order must not depend on the dictionary's per-process hashing.
        var edges: [SIMD2<Int32>] = []
        func key(_ a: Int32, _ b: Int32) -> SIMD2<Int32> { a < b ? [a, b] : [b, a] }
        for (index, f) in mesh.triangles.enumerated() {
            for k in 0..<3 {
                let edge = key(f[k], f[(k + 1) % 3])
                if faceOfEdge[edge] == nil { edges.append(edge) }
                faceOfEdge[edge, default: []].append(index)
            }
        }
        var valence = [Int](repeating: 0, count: mesh.vertices.count)
        for edge in edges { valence[Int(edge.x)] += 1; valence[Int(edge.y)] += 1 }
        func ideal(_ v: Int32) -> Int { mesh.boundary[Int(v)] ? 4 : 6 }
        for edge in edges {
            guard let owners = faceOfEdge[edge], owners.count == 2 else { continue }
            let f0 = mesh.triangles[owners[0]], f1 = mesh.triangles[owners[1]]
            func opposite(_ f: SIMD3<Int32>) -> Int32? { [f.x, f.y, f.z].first { $0 != edge.x && $0 != edge.y } }
            guard let c = opposite(f0), let d = opposite(f1), c != d, faceOfEdge[key(c, d)] == nil else { continue }
            let a = edge.x, b = edge.y
            let before = [a, b, c, d].map { abs(valence[Int($0)] - ideal($0)) }.reduce(0, +)
            let after = abs(valence[Int(a)] - 1 - ideal(a)) + abs(valence[Int(b)] - 1 - ideal(b)) +
                abs(valence[Int(c)] + 1 - ideal(c)) + abs(valence[Int(d)] + 1 - ideal(d))
            guard after < before else { continue }
            // f0 runs c → first → second; the quad runs c → first → d → second, and the new faces keep that turn.
            let k = [f0.x, f0.y, f0.z].firstIndex(of: c)!
            let first = f0[(k + 1) % 3], second = f0[(k + 2) % 3]
            let new0: SIMD3<Int32> = [c, first, d], new1: SIMD3<Int32> = [c, d, second]
            let p = mesh.vertices
            func n(_ f: SIMD3<Int32>) -> SIMD3<Double> { simd_cross(p[Int(f.y)] - p[Int(f.x)], p[Int(f.z)] - p[Int(f.x)]) }
            let old = n(f0) + n(f1)
            guard simd_dot(n(new0), old) > 0.5 * simd_length(n(new0)) * simd_length(old),
                  simd_dot(n(new1), old) > 0.5 * simd_length(n(new1)) * simd_length(old) else { continue }
            mesh.triangles[owners[0]] = new0
            mesh.triangles[owners[1]] = new1
            faceOfEdge[edge] = nil
            faceOfEdge[key(c, d)] = owners
            // first–d moves from the second face to the first; second–c from the first to the second.
            func move(_ e: SIMD2<Int32>, from old: Int, to new: Int) {
                if let i = faceOfEdge[e]?.firstIndex(of: old) { faceOfEdge[e]![i] = new }
            }
            move(key(first, d), from: owners[1], to: owners[0])
            move(key(second, c), from: owners[0], to: owners[1])
            valence[Int(a)] -= 1; valence[Int(b)] -= 1; valence[Int(c)] += 1; valence[Int(d)] += 1
        }
    }

    /// Moves each interior vertex halfway to the area-weighted centre of its neighbours within its tangent
    /// plane, then onto the fine surface.
    static func smoothTangentially(_ mesh: inout Result, onto surface: TriangleTree) {
        let p = mesh.vertices
        var centre = [SIMD3<Double>](repeating: .zero, count: p.count)
        var weight = [Double](repeating: 0, count: p.count)
        var normal = [SIMD3<Double>](repeating: .zero, count: p.count)
        for f in mesh.triangles {
            let a = p[Int(f.x)], b = p[Int(f.y)], c = p[Int(f.z)]
            let n = simd_cross(b - a, c - a)
            let area = simd_length(n) / 2
            let middle = (a + b + c) / 3
            for k in 0..<3 {
                centre[Int(f[k])] += area * middle
                weight[Int(f[k])] += area
                normal[Int(f[k])] += n
            }
        }
        for v in p.indices where !mesh.boundary[v] && weight[v] > 0 {
            let n = simd_normalize(normal[v])
            var shift = centre[v] / weight[v] - p[v]
            shift -= simd_dot(shift, n) * n
            mesh.vertices[v] = surface.closest(to: p[v] + 0.5 * shift, near: p[v]).point
        }
    }
}
