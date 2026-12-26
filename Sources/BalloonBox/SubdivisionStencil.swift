import Foundation
import simd

/// Loop subdivision of an open triangle mesh as one sparse linear map from coarse nodes to fine vertices.
///
/// The membrane is solved on a coarse mesh; the display follows it every frame through a finer, smoother
/// mesh. The topology never changes, so the whole subdivision is built once as a matrix and each frame is
/// one sparse product. Levels are multiplied together so every fine vertex reads coarse nodes directly.
///
/// The boundary is interpolating, not Loop's approximating crease rule: original boundary nodes keep their
/// positions and new boundary points come from the 4-point rule along the loop. The mouth's ring therefore
/// stays where the solver holds it, and the fine mesh can be stitched to the fixed bead there.
struct SubdivisionStencil: Sendable {
    /// Fine triangles, each turning the same way as the coarse triangle it came from.
    let triangles: [SIMD3<Int32>]
    /// Per fine vertex: a coarse boundary node or a point on a boundary edge.
    let boundary: [Bool]
    let vertexCount: Int
    /// Fine vertex i = Σ_k weights[k] · coarse[indices[k]], k in starts[i]..<starts[i+1].
    let starts: [Int32]
    let indices: [Int32]
    let weights: [Double]
    /// `weights` rounded once, so the Float path does no per-frame conversion.
    private let floatWeights: [Float]
    let nodeCount: Int
    /// In creation order, each new material sample bisects this existing edge.
    /// This also gives the unrounded surface for contact with a rigid mesh.
    let splitEdges: [SIMD2<Int32>]

    /// Weights smaller than this are products of far-apart stencil tails; they move nothing visible.
    private static let dropWeight = 1e-12

    init(nodeCount: Int, triangles: [SIMD3<Int32>], boundary: [Bool], levels: Int) {
        precondition(levels >= 0, "negative subdivision level")
        precondition(boundary.count == nodeCount, "boundary flags must cover every node")
        for t in triangles {
            precondition(t.x >= 0 && t.y >= 0 && t.z >= 0
                         && Int(t.x) < nodeCount && Int(t.y) < nodeCount && Int(t.z) < nodeCount,
                         "triangle refers to a missing node")
            precondition(t.x != t.y && t.y != t.z && t.z != t.x, "degenerate triangle")
        }
        self.nodeCount = nodeCount

        // Start from the identity and multiply each level's map on the left.
        var starts = [Int32](0...Int32(nodeCount))
        var indices = (0..<nodeCount).map { Int32($0) }
        var weights = [Double](repeating: 1, count: nodeCount)
        var edges = [SIMD2<Int32>]()
        var mesh = (count: nodeCount, triangles: triangles, boundary: boundary)
        var accumulator = [Double](repeating: 0, count: nodeCount)
        var mark = [Int32](repeating: -1, count: nodeCount)
        var touched: [Int32] = []
        for _ in 0..<levels {
            let level = Self.subdivideOnce(nodeCount: mesh.count, triangles: mesh.triangles, boundary: mesh.boundary)
            edges.append(contentsOf: level.edges)
            var newStarts = [Int32](repeating: 0, count: level.count + 1)
            var newIndices: [Int32] = [], newWeights: [Double] = []
            newIndices.reserveCapacity(level.count * 16)
            newWeights.reserveCapacity(level.count * 16)
            for row in 0..<level.count {
                touched.removeAll(keepingCapacity: true)
                for k in Int(level.starts[row])..<Int(level.starts[row + 1]) {
                    let j = Int(level.indices[k]), w = level.weights[k]
                    for m in Int(starts[j])..<Int(starts[j + 1]) {
                        let c = Int(indices[m])
                        if mark[c] != Int32(row) { mark[c] = Int32(row); accumulator[c] = 0; touched.append(Int32(c)) }
                        accumulator[c] += w * weights[m]
                    }
                }
                // Ascending coarse indices keep the per-frame gather close to sequential.
                touched.sort()
                for c in touched where abs(accumulator[Int(c)]) >= Self.dropWeight {
                    newIndices.append(c)
                    newWeights.append(accumulator[Int(c)])
                }
                newStarts[row + 1] = Int32(newIndices.count)
            }
            // `mark` holds row numbers of this pass; clear it before the next pass reuses them.
            for i in mark.indices { mark[i] = -1 }
            starts = newStarts; indices = newIndices; weights = newWeights
            mesh = (level.count, level.triangles, level.boundary)
        }
        self.starts = starts
        self.indices = indices
        self.weights = weights
        self.floatWeights = weights.map { Float($0) }
        self.triangles = mesh.triangles
        self.boundary = mesh.boundary
        self.vertexCount = mesh.count
        self.splitEdges = edges
    }

    // MARK: One level

    private struct Level {
        var count: Int
        var edges: [SIMD2<Int32>]
        var starts: [Int32]
        var indices: [Int32]
        var weights: [Double]
        var triangles: [SIMD3<Int32>]
        var boundary: [Bool]
    }

    /// One Loop step. Fine vertex v < nodeCount is coarse node v; fine vertex nodeCount + e sits on edge e.
    private static func subdivideOnce(nodeCount: Int, triangles: [SIMD3<Int32>], boundary: [Bool]) -> Level {
        // Edges: sort the triangles' sides by their (low, high) ends; equal keys are one edge.
        // Key layout: 21 bits low node, 21 bits high node, 22 bits side number.
        precondition(nodeCount < 1 << 21 && triangles.count * 3 < 1 << 22, "mesh too large for the edge keys")
        var keys = [UInt64](repeating: 0, count: triangles.count * 3)
        for (t, tri) in triangles.enumerated() {
            for k in 0..<3 {
                let a = UInt64(tri[k]), b = UInt64(tri[(k + 1) % 3])
                keys[3 * t + k] = min(a, b) << 43 | max(a, b) << 22 | UInt64(3 * t + k)
            }
        }
        keys.sort()
        var edgeEnds: [SIMD2<Int32>] = []
        var edgeFirst: [Int32] = [0]   // the edge's sides are keys[edgeFirst[e]..<edgeFirst[e+1]]
        edgeEnds.reserveCapacity(keys.count / 2 + 8)
        var sideEdge = [Int32](repeating: 0, count: keys.count)
        var previous = UInt64.max
        for (slot, key) in keys.enumerated() {
            let ends = key >> 22
            if ends != previous {
                if slot > 0 { edgeFirst.append(Int32(slot)) }
                edgeEnds.append(SIMD2(Int32(truncatingIfNeeded: ends >> 21), Int32(truncatingIfNeeded: ends & 0x1F_FFFF)))
                previous = ends
            }
            sideEdge[Int(key & 0x3F_FFFF)] = Int32(edgeEnds.count - 1)
        }
        edgeFirst.append(Int32(keys.count))
        let edgeCount = edgeEnds.count
        func sideCount(_ e: Int) -> Int { Int(edgeFirst[e + 1] - edgeFirst[e]) }
        func opposite(_ slot: Int) -> Int {
            let side = Int(keys[slot] & 0x3F_FFFF)
            return Int(triangles[side / 3][(side % 3 + 2) % 3])
        }

        // Neighbours of each node, and its neighbours along boundary edges (two on a clean loop).
        var neighbourStart = [Int32](repeating: 0, count: nodeCount + 1)
        for ends in edgeEnds { neighbourStart[Int(ends.x) + 1] += 1; neighbourStart[Int(ends.y) + 1] += 1 }
        for i in 0..<nodeCount { neighbourStart[i + 1] += neighbourStart[i] }
        var neighbours = [Int32](repeating: 0, count: Int(neighbourStart[nodeCount]))
        var fill = Array(neighbourStart.dropLast())
        var boundaryNeighbours = [SIMD2<Int32>](repeating: SIMD2(-1, -1), count: nodeCount)
        var boundaryDegree = [Int](repeating: 0, count: nodeCount)
        for (e, ends) in edgeEnds.enumerated() {
            let a = Int(ends.x), b = Int(ends.y)
            neighbours[Int(fill[a])] = Int32(b); fill[a] += 1
            neighbours[Int(fill[b])] = Int32(a); fill[b] += 1
            if sideCount(e) == 1 {
                if boundaryDegree[a] < 2 { boundaryNeighbours[a][boundaryDegree[a]] = Int32(b) }
                if boundaryDegree[b] < 2 { boundaryNeighbours[b][boundaryDegree[b]] = Int32(a) }
                boundaryDegree[a] += 1; boundaryDegree[b] += 1
            }
        }
        // A flagged node or one on an open edge is held: both must stay put for the stitch to the bead.
        let held = (0..<nodeCount).map { boundary[$0] || boundaryDegree[$0] > 0 }

        let fineCount = nodeCount + edgeCount
        var starts = [Int32](repeating: 0, count: fineCount + 1)
        var indices: [Int32] = [], weights: [Double] = []
        indices.reserveCapacity(nodeCount * 7 + edgeCount * 4)
        weights.reserveCapacity(nodeCount * 7 + edgeCount * 4)
        func put(_ node: Int, _ weight: Double) { indices.append(Int32(node)); weights.append(weight) }

        // Vertex points: held nodes stay; interior nodes take Warren's β.
        for v in 0..<nodeCount {
            let first = Int(neighbourStart[v]), end = Int(neighbourStart[v + 1]), n = end - first
            if held[v] || n == 0 {
                put(v, 1)
            } else {
                let beta = n == 3 ? 3.0 / 16 : 3.0 / (8 * Double(n))
                put(v, 1 - Double(n) * beta)
                for k in first..<end { put(Int(neighbours[k]), beta) }
            }
            starts[v + 1] = Int32(indices.count)
        }

        // Edge points.
        var fineBoundary = held + [Bool](repeating: false, count: edgeCount)
        for e in 0..<edgeCount {
            let a = Int(edgeEnds[e].x), b = Int(edgeEnds[e].y)
            switch sideCount(e) {
            case 2:
                let c = opposite(Int(edgeFirst[e])), d = opposite(Int(edgeFirst[e]) + 1)
                put(a, 3.0 / 8); put(b, 3.0 / 8); put(c, 1.0 / 8); put(d, 1.0 / 8)
            case 1:
                fineBoundary[nodeCount + e] = true
                // The loop's neighbours beyond each end; the 4-point rule needs four distinct nodes.
                func beyond(_ v: Int, _ other: Int) -> Int {
                    guard boundaryDegree[v] == 2 else { return -1 }
                    let pair = boundaryNeighbours[v]
                    return Int(pair.x) == other ? Int(pair.y) : Int(pair.x)
                }
                let p = beyond(a, b), q = beyond(b, a)
                if p >= 0, q >= 0, p != q, p != b, q != a {
                    put(a, 9.0 / 16); put(b, 9.0 / 16); put(p, -1.0 / 16); put(q, -1.0 / 16)
                } else {
                    put(a, 0.5); put(b, 0.5)
                }
            default:
                // Non-manifold edge: no consistent rule, so keep it straight.
                put(a, 0.5); put(b, 0.5)
            }
            starts[nodeCount + e + 1] = Int32(indices.count)
        }

        // Each triangle becomes three corner triangles and a middle one, all turning the same way.
        var fineTriangles = [SIMD3<Int32>]()
        fineTriangles.reserveCapacity(triangles.count * 4)
        let base = Int32(nodeCount)
        for (t, tri) in triangles.enumerated() {
            let ab = base + sideEdge[3 * t], bc = base + sideEdge[3 * t + 1], ca = base + sideEdge[3 * t + 2]
            fineTriangles.append(SIMD3(tri.x, ab, ca))
            fineTriangles.append(SIMD3(ab, tri.y, bc))
            fineTriangles.append(SIMD3(ca, bc, tri.z))
            fineTriangles.append(SIMD3(ab, bc, ca))
        }
        return Level(count: fineCount, edges: edgeEnds, starts: starts, indices: indices, weights: weights,
                     triangles: fineTriangles, boundary: fineBoundary)
    }

    // MARK: Per frame

    /// Rows per parallel chunk: large enough that dispatch costs little against the gather.
    private static let chunk = 4096

    /// Runs `body(rowRange)` over all fine vertices, in parallel when there are enough of them.
    private func forEachChunk(_ body: (Range<Int>) -> Void) {
        let chunks = (vertexCount + Self.chunk - 1) / Self.chunk
        if chunks <= 1 {
            body(0..<vertexCount)
        } else {
            // Chunks write disjoint rows of the output, so sharing the row body across threads is safe.
            withoutActuallyEscaping(body) { body in
                let shared = SharedRows(run: body), count = vertexCount
                DiagnosticParallel.perform(iterations: chunks) { c in
                    shared.run(c * Self.chunk..<min(count, (c + 1) * Self.chunk))
                }
            }
        }
    }

    private struct SharedRows: @unchecked Sendable { let run: (Range<Int>) -> Void }

    private func gather<T>(_ coarse: [T], _ weights: [T.Scalar]) -> [T]
    where T: SIMD, T.Scalar: BinaryFloatingPoint {
        precondition(coarse.count == nodeCount, "coarse positions do not match the stencil")
        return [T](unsafeUninitializedCapacity: vertexCount) { out, initialized in
            let base = out.baseAddress!
            starts.withUnsafeBufferPointer { s in
                indices.withUnsafeBufferPointer { ix in
                    weights.withUnsafeBufferPointer { w in
                        coarse.withUnsafeBufferPointer { x in
                            forEachChunk { rows in
                                for i in rows {
                                    var sum = T()
                                    for k in Int(s[i])..<Int(s[i + 1]) { sum += w[k] * x[Int(ix[k])] }
                                    (base + i).initialize(to: sum)
                                }
                            }
                        }
                    }
                }
            }
            initialized = vertexCount
        }
    }

    func apply(_ coarse: [SIMD3<Double>]) -> [SIMD3<Double>] { gather(coarse, weights) }

    func apply(_ coarse: [SIMD3<Float>]) -> [SIMD3<Float>] { gather(coarse, floatWeights) }

    /// Scalar fields that ride on the surface, such as wall thickness.
    func apply(_ coarse: [Double]) -> [Double] {
        precondition(coarse.count == nodeCount, "coarse values do not match the stencil")
        return [Double](unsafeUninitializedCapacity: vertexCount) { out, initialized in
            let base = out.baseAddress!
            starts.withUnsafeBufferPointer { s in
                indices.withUnsafeBufferPointer { ix in
                    weights.withUnsafeBufferPointer { w in
                        coarse.withUnsafeBufferPointer { x in
                            forEachChunk { rows in
                                for i in rows {
                                    var sum = 0.0
                                    for k in Int(s[i])..<Int(s[i + 1]) { sum += w[k] * x[Int(ix[k])] }
                                    (base + i).initialize(to: sum)
                                }
                            }
                        }
                    }
                }
            }
            initialized = vertexCount
        }
    }
}
