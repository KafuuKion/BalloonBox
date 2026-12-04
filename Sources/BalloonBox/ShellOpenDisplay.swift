import Foundation
import simd

/// The drawn form of a mesh-based OPEN balloon (BX-43): the membrane subdivided twice, a correction that puts
/// it on the approved surface at P, Normal and MAX, both walls of the latex, and the approved bead below the
/// membrane, joined to the walls along their cut loops. Below P the membrane is slack and the drawn surface
/// moves from P's to D's, the approved deflated shape, point for point.
struct ShellOpenDisplay: Sendable {
    let stencil: SubdivisionStencil
    /// Subdivisions of the membrane for drawing.
    let levels: Int
    /// Wall thickness of the approved P, metres: the median gap between its walls.
    let restThickness: Double
    /// Radius of the neck's inside at the cut, metres.
    let mouthRadius: Double

    private let proxyTriangles: [SIMD3<Int32>]
    private let proxyRestArea: [Double]
    private let proxyNodeCount: Int
    /// Per drawn vertex, a fixed neighbour that sets the first tangent of its correction frame.
    private let neighbour: [Int32]
    /// Corrections at P, Normal and MAX, per drawn vertex along its normal and two tangents.
    private let corrections: [(logVolume: Double, offsets: [SIMD3<Double>])]
    private let slackPuffed: [SIMD3<Double>]
    private let slackDeflated: [SIMD3<Double>]
    private let loopCentre: SIMD3<Double>
    private let bead: (positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32])
    /// Triangles joining the bead to the walls, in the mesh's vertex numbering.
    private let joins: [UInt32]

    var vertexCount: Int { 2 * stencil.vertexCount + bead.positions.count }

    init(shell: InflationShell, source: ShellOpenSource, cut: Double, outer: [RoundOpenSource.Endpoint: ShellWalls.Wall],
         surfaces: [RoundOpenSource.Endpoint: TriangleTree], innerPuffed: ShellWalls.Wall,
         endpoints: [(volume: Double, positions: [SIMD3<Double>])], levels: Int) throws {
        let stencil = SubdivisionStencil(nodeCount: shell.rest.count, triangles: shell.triangles, boundary: shell.fixed, levels: levels)
        self.stencil = stencil
        proxyTriangles = shell.triangles
        proxyNodeCount = shell.rest.count
        self.levels = levels
        proxyRestArea = Self.areas(shell)
        let fixedNeighbour = Self.neighbours(stencil)
        neighbour = fixedNeighbour

        // Corrections: the fitted equilibrium registered onto the approved outer wall, first the membrane as a whole,
        // then each drawn vertex by the little that is left.
        var corrections: [(logVolume: Double, offsets: [SIMD3<Double>])] = []
        for (endpoint, state) in zip([RoundOpenSource.Endpoint.puffed, .normal, .max], endpoints) {
            let surface = surfaces[endpoint]!
            let drawn = stencil.apply(state.positions)
            let moved = stencil.apply(Self.register(state.positions, triangles: shell.triangles, fixed: shell.fixed, onto: surface,
                                                    rounds: [100, 30, 10, 3, 1]))
            let target = Self.register(moved, triangles: stencil.triangles, fixed: stencil.boundary, onto: surface, rounds: [1, 0.3, 0.1])
            let normals = ShellOpenFit.vertexNormals(drawn, stencil.triangles)
            var offsets = [SIMD3<Double>](repeating: .zero, count: drawn.count)
            for v in drawn.indices where !stencil.boundary[v] {
                let (n, t1, t2) = Self.frame(drawn, normals, v, Int(fixedNeighbour[v]))
                let offset = target[v] - drawn[v]
                offsets[v] = SIMD3(simd_dot(offset, n), simd_dot(offset, t1), simd_dot(offset, t2))
            }
            corrections.append((Foundation.log(state.volume), offsets))
        }
        self.corrections = corrections

        // Slack: P as drawn, and each of its points carried to D: scaled by the walls' extents above the cut, then
        // onto D's outer wall. The cut loop stays on the bead.
        let puffedDrawn = Self.corrected(stencil.apply(shell.rest), corrections[0].offsets, stencil: stencil, neighbour: fixedNeighbour)
        func extent(_ wall: ShellWalls.Wall) -> SIMD3<Double> {
            wall.vertices.reduce(SIMD3<Double>(0, 0, cut)) { SIMD3(Swift.max($0.x, abs($1.x)), Swift.max($0.y, abs($1.y)), Swift.max($0.z, $1.z)) }
        }
        let from = extent(outer[.puffed]!), to = extent(outer[.deflated]!)
        let scale = SIMD3(to.x / from.x, to.y / from.y, (to.z - cut) / (from.z - cut))
        let deflatedSurface = surfaces[.deflated]!
        var deflated = puffedDrawn
        deflated.withUnsafeMutableBufferPointer { buffer in
            let out = Rows(base: buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: 16) { chunk in
                for v in stride(from: chunk, to: puffedDrawn.count, by: 16) where !stencil.boundary[v] {
                    let p = puffedDrawn[v]
                    out.base[v] = deflatedSurface.closest(to: SIMD3(p.x * scale.x, p.y * scale.y, cut + (p.z - cut) * scale.z)).point
                }
            }
        }
        slackPuffed = puffedDrawn
        slackDeflated = deflated
        let loop = stencil.boundary.indices.filter { stencil.boundary[$0] }
        let loopCentre = loop.reduce(SIMD3<Double>.zero) { $0 + puffedDrawn[$1] } / Double(Swift.max(loop.count, 1))
        self.loopCentre = loopCentre

        // Wall thickness and the mouth from P's inner wall.
        let outerP = surfaces[.puffed]!
        let probes = stride(from: 0, to: innerPuffed.vertices.count, by: Swift.max(1, innerPuffed.vertices.count / 2000))
            .map { innerPuffed.vertices[$0] }.filter { $0.z > cut + 0.002 }
        let gaps = probes.map { outerP.closest(to: $0).distanceSquared.squareRoot() }.sorted()
        restThickness = gaps.isEmpty ? 0.22e-3 : gaps[gaps.count / 2]
        let innerLoop = Self.loops(innerPuffed.vertices, innerPuffed.triangles).max { $0.count < $1.count } ?? []
        let innerCentre = innerLoop.reduce(SIMD3<Double>.zero) { $0 + innerPuffed.vertices[Int($1)] } / Double(Swift.max(innerLoop.count, 1))
        mouthRadius = innerLoop.map { simd_length((innerPuffed.vertices[Int($0)] - innerCentre) * SIMD3(1, 1, 0)) }.reduce(0, +) /
            Double(Swift.max(innerLoop.count, 1))

        // The bead, coarsened to about a third of a millimetre, turned as P's outer wall was.
        let fineBead = ShellWalls.bead(of: source.shapes[.puffed]!, below: cut)
        let beadFaces = outer[.puffed]!.flipped ? fineBead.triangles.map { SIMD3($0.x, $0.z, $0.y) } : fineBead.triangles
        let beadTree = TriangleTree(vertices: fineBead.vertices, triangles: beadFaces)
        let coarse = SurfaceCoarsener.coarsen(vertices: fineBead.vertices, triangles: beadFaces, edge: 0.3e-3, onto: beadTree,
                                              smoothing: 2)
        let beadNormals = ShellOpenFit.vertexNormals(coarse.vertices, coarse.triangles)
        let base = UInt32(2 * stencil.vertexCount)
        bead = (coarse.vertices.map(Self.app), beadNormals.map(Self.app),
                coarse.triangles.flatMap { [base + UInt32($0.x), base + UInt32($0.y), base + UInt32($0.z)] })

        // Joins: the bead's two cut loops, the larger to the outer wall and the smaller to the inner.
        let beadLoops = Self.loops(coarse.vertices, coarse.triangles).filter { $0.count >= 8 }
        guard beadLoops.count == 2 else { throw ShellOpenInflation.BuildError.walls("气嘴卷边有 \(beadLoops.count) 道切口") }
        func radius(_ loop: [Int32]) -> Double {
            loop.map { simd_length((coarse.vertices[Int($0)] - loopCentre) * SIMD3(1, 1, 0)) }.reduce(0, +) / Double(loop.count)
        }
        let (outerLoop, innerBeadLoop) = radius(beadLoops[0]) > radius(beadLoops[1]) ? (beadLoops[0], beadLoops[1]) : (beadLoops[1], beadLoops[0])
        let membraneLoop = Self.loops(puffedDrawn, stencil.triangles).max { $0.count < $1.count } ?? []
        let count = UInt32(stencil.vertexCount)
        let rim = membraneLoop.map { (UInt32($0), puffedDrawn[Int($0)]) }
        let outerBead = outerLoop.map { (base + UInt32($0), coarse.vertices[Int($0)]) }
        let innerBead = innerBeadLoop.map { (base + UInt32($0), coarse.vertices[Int($0)]) }
        // Each loop's edges as the wall or bead beside it already runs them; the inner wall's faces are turned over.
        func directed(_ loop: [(UInt32, SIMD3<Double>)], reversed: Bool = false) -> Set<UInt64> {
            Set(loop.indices.map { k in
                let (u, v) = (UInt64(loop[k].0), UInt64(loop[(k + 1) % loop.count].0))
                return reversed ? v << 32 | u : u << 32 | v
            })
        }
        let innerRim = rim.map { ($0.0 + count, $0.1) }
        joins = Self.join(rim, outerBead, centre: loopCentre, existing: directed(rim).union(directed(outerBead))) +
            Self.join(innerRim, innerBead, centre: loopCentre, existing: directed(innerRim, reversed: true).union(directed(innerBead)))
    }

    // MARK: Snapshots

    struct Snapshot: Equatable, Sendable {
        var levels: Int
        var restThickness: Double
        var mouthRadius: Double
        /// P, Normal, MAX.
        var correctionLogVolumes: [Double]
        var correctionOffsets: [[SIMD3<Double>]]
        var slackPuffed: [SIMD3<Double>]
        var slackDeflated: [SIMD3<Double>]
        var loopCentre: SIMD3<Double>
        var beadPositions: [SIMD3<Float>]
        var beadNormals: [SIMD3<Float>]
        var beadIndices: [UInt32]
        var joins: [UInt32]
    }

    var snapshot: Snapshot {
        Snapshot(levels: levels, restThickness: restThickness, mouthRadius: mouthRadius,
                 correctionLogVolumes: corrections.map(\.logVolume), correctionOffsets: corrections.map(\.offsets),
                 slackPuffed: slackPuffed, slackDeflated: slackDeflated, loopCentre: loopCentre,
                 beadPositions: bead.positions, beadNormals: bead.normals, beadIndices: bead.indices, joins: joins)
    }

    /// Rebuilds the display of a stored model over its membrane; nil when the snapshot does not fit it.
    init?(snapshot s: Snapshot, shell: InflationShell) {
        let stencil = SubdivisionStencil(nodeCount: shell.rest.count, triangles: shell.triangles, boundary: shell.fixed, levels: s.levels)
        let count = stencil.vertexCount
        let vertexLimit = UInt32(2 * count + s.beadPositions.count)
        guard s.correctionLogVolumes.count == s.correctionOffsets.count, s.correctionOffsets.count >= 2,
              s.correctionOffsets.allSatisfy({ $0.count == count }), s.slackPuffed.count == count, s.slackDeflated.count == count,
              s.beadNormals.count == s.beadPositions.count, s.beadIndices.count % 3 == 0, s.joins.count % 3 == 0,
              (s.beadIndices + s.joins).allSatisfy({ $0 < vertexLimit }) else { return nil }
        self.stencil = stencil
        levels = s.levels
        restThickness = s.restThickness
        mouthRadius = s.mouthRadius
        proxyTriangles = shell.triangles
        proxyNodeCount = shell.rest.count
        proxyRestArea = Self.areas(shell)
        neighbour = Self.neighbours(stencil)
        corrections = zip(s.correctionLogVolumes, s.correctionOffsets).map { ($0, $1) }
        slackPuffed = s.slackPuffed
        slackDeflated = s.slackDeflated
        loopCentre = s.loopCentre
        bead = (s.beadPositions, s.beadNormals, s.beadIndices)
        joins = s.joins
    }

    private static func areas(_ shell: InflationShell) -> [Double] {
        shell.triangles.map { t in
            simd_length(simd_cross(shell.rest[Int(t.y)] - shell.rest[Int(t.x)], shell.rest[Int(t.z)] - shell.rest[Int(t.x)])) / 2
        }
    }

    private static func neighbours(_ stencil: SubdivisionStencil) -> [Int32] {
        var neighbour = [Int32](repeating: -1, count: stencil.vertexCount)
        for t in stencil.triangles { for k in 0..<3 where neighbour[Int(t[k])] < 0 { neighbour[Int(t[k])] = t[(k + 1) % 3] } }
        return neighbour
    }

    // MARK: Surfaces

    /// The drawn outer surface of a taut state, handoff axes.
    func outerSurface(taut nodes: [SIMD3<Double>], volume: Double) -> [SIMD3<Double>] {
        let logVolume = Foundation.log(volume)
        var lower = 0
        while lower < corrections.count - 2 && logVolume > corrections[lower + 1].logVolume { lower += 1 }
        let span = corrections[lower + 1].logVolume - corrections[lower].logVolume
        let share = Swift.min(Swift.max((logVolume - corrections[lower].logVolume) / Swift.max(span, 1e-12), 0), 1)
        let a = corrections[lower].offsets, b = corrections[lower + 1].offsets
        let blended = a.indices.map { a[$0] + share * (b[$0] - a[$0]) }
        return Self.corrected(stencil.apply(nodes), blended, stencil: stencil, neighbour: neighbour)
    }

    func slackSurface(collapse: Double) -> [SIMD3<Double>] {
        let c = Swift.min(Swift.max(collapse, 0), 1)
        return slackPuffed.indices.map { slackPuffed[$0] + c * (slackDeflated[$0] - slackPuffed[$0]) }
    }

    /// Gas volume under the slack surface, closed across its cut loop.
    func slackVolume(collapse: Double) -> Double {
        let surface = slackSurface(collapse: collapse)
        var total = 0.0
        for t in stencil.triangles {
            total += simd_dot(surface[Int(t.x)] - loopCentre, simd_cross(surface[Int(t.y)] - loopCentre, surface[Int(t.z)] - loopCentre)) / 6
        }
        return abs(total)
    }

    // MARK: Meshes

    func mesh(taut nodes: [SIMD3<Double>], volume: Double) -> PhotoMesh {
        // Areal stretch per node, from its triangles, thins the wall.
        var stretch = [Double](repeating: 0, count: proxyNodeCount), weight = [Double](repeating: 0, count: proxyNodeCount)
        for (index, t) in proxyTriangles.enumerated() {
            let area = simd_length(simd_cross(nodes[Int(t.y)] - nodes[Int(t.x)], nodes[Int(t.z)] - nodes[Int(t.x)])) / 2
            for k in 0..<3 { stretch[Int(t[k])] += area; weight[Int(t[k])] += proxyRestArea[index] }
        }
        let ratio = stencil.apply(zip(stretch, weight).map { $1 > 0 ? $0 / $1 : 1 })
        return mesh(outerSurface(taut: nodes, volume: volume), thickness: ratio.map { restThickness / Swift.max($0, 1e-6) })
    }

    func mesh(collapse: Double) -> PhotoMesh {
        mesh(slackSurface(collapse: collapse), thickness: [Double](repeating: restThickness, count: stencil.vertexCount))
    }

    private func mesh(_ surface: [SIMD3<Double>], thickness: [Double]) -> PhotoMesh {
        let normals = ShellOpenFit.vertexNormals(surface, stencil.triangles)
        let count = surface.count
        var positions = [SIMD3<Float>](repeating: .zero, count: vertexCount)
        var vertexNormals = [SIMD3<Float>](repeating: .zero, count: vertexCount)
        for v in 0..<count {
            positions[v] = Self.app(surface[v])
            vertexNormals[v] = Self.app(normals[v])
            positions[count + v] = Self.app(surface[v] - thickness[v] * normals[v])
            vertexNormals[count + v] = -vertexNormals[v]
        }
        for (k, p) in bead.positions.enumerated() {
            positions[2 * count + k] = p
            vertexNormals[2 * count + k] = bead.normals[k]
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(6 * stencil.triangles.count + bead.indices.count + joins.count)
        for t in stencil.triangles { indices += [UInt32(t.x), UInt32(t.y), UInt32(t.z)] }
        let inner = UInt32(count)
        for t in stencil.triangles { indices += [inner + UInt32(t.x), inner + UInt32(t.z), inner + UInt32(t.y)] }
        indices += bead.indices
        indices += joins
        return PhotoMesh(positions: positions, indices: indices, normals: vertexNormals)
    }

    // MARK: Helpers

    /// Output rows that concurrent chunks fill, each chunk its own rows.
    struct Rows<T>: @unchecked Sendable { let base: UnsafeMutablePointer<T> }

    /// Handoff axes (Z up) to BalloonBox axes (Y up), a proper rotation.
    private static func app(_ v: SIMD3<Double>) -> SIMD3<Float> { SIMD3<Float>(Float(v.x), Float(v.z), Float(-v.y)) }

    private static func frame(_ x: [SIMD3<Double>], _ normals: [SIMD3<Double>], _ v: Int, _ other: Int)
        -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        let n = normals[v]
        var t1 = x[Swift.max(other, 0)] - x[v]
        t1 -= simd_dot(t1, n) * n
        t1 = simd_length_squared(t1) > 0 ? simd_normalize(t1) : SIMD3(1, 0, 0)
        return (n, t1, simd_cross(n, t1))
    }

    /// Non-rigid registration of a surface onto an approved one. Each round draws every free vertex toward its
    /// nearest point on `surface`, trusted as far as the two surfaces face alike, so a nearest point on a sheet
    /// facing away (across the ring's hole, say) pulls nothing; a stiffness on the mesh's edges keeps neighbours
    /// moving alike. The rounds' stiffnesses relax, so large differences are taken up by broad, even moves before
    /// local ones and no region folds onto a nearer sheet. Held vertices stay put.
    ///
    /// The match also runs the other way: points spread over `surface` each pull the vertex nearest them, so a part
    /// of the approved shape no vertex found on its own (Treble's upper loop where the fit left it small) still
    /// draws the membrane out to it.
    static func register(_ x: [SIMD3<Double>], triangles: [SIMD3<Int32>], fixed: [Bool], onto surface: TriangleTree,
                         rounds: [Double]) -> [SIMD3<Double>] {
        let n = x.count
        var neighbours = [[Int32]](repeating: [], count: n)
        for t in triangles {
            for k in 0..<3 {
                neighbours[Int(t[k])].append(t[(k + 1) % 3])
                neighbours[Int(t[(k + 1) % 3])].append(t[k])
            }
        }
        neighbours = neighbours.map { Array(Set($0)) }
        let free = (0..<n).filter { !fixed[$0] }
        var d = [SIMD3<Double>](repeating: .zero, count: n)
        var weight = [Double](repeating: 0, count: n)
        var goal = [SIMD3<Double>](repeating: .zero, count: n)
        let sampleStride = Swift.max(1, surface.vertices.count / Swift.max(2 * free.count, 1))
        let samples = Array(stride(from: 0, to: surface.vertices.count, by: sampleStride))
        let surfaceNormals = ShellOpenFit.vertexNormals(surface.vertices, surface.triangles)
        for stiffness in rounds {
            let current = zip(x, d).map { $0 + $1 }
            let normals = ShellOpenFit.vertexNormals(current, triangles)
            // Reverse matches, gathered per chunk and then summed: per vertex the agreeing pulls and their weight.
            let tree = TriangleTree(vertices: current, triangles: triangles)
            let chunks = 8
            var partial = [[(SIMD3<Double>, Double)]](repeating: [], count: chunks)
            partial.withUnsafeMutableBufferPointer { buffer in
                let out = Rows(base: buffer.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                    var sums = [(SIMD3<Double>, Double)](repeating: (.zero, 0), count: n)
                    for k in stride(from: chunk, to: samples.count, by: chunks) {
                        let point = surface.vertices[samples[k]]
                        let hit = tree.closest(to: point)
                        guard hit.triangle >= 0 else { continue }
                        let t = triangles[hit.triangle]
                        let v = Int((0..<3).map { t[$0] }.min { simd_distance_squared(current[Int($0)], point) <
                                                                 simd_distance_squared(current[Int($1)], point) }!)
                        let agree = simd_dot(normals[v], surfaceNormals[samples[k]])
                        guard !fixed[v], agree > 0 else { continue }
                        sums[v].0 += agree * agree * (point - x[v])
                        sums[v].1 += agree * agree
                    }
                    out.base[chunk] = sums
                }
            }
            var pull = [SIMD3<Double>](repeating: .zero, count: n), pulls = [Double](repeating: 0, count: n)
            for sums in partial { for v in free where sums[v].1 > 0 { pull[v] += sums[v].0; pulls[v] += sums[v].1 } }
            let expected = Double(samples.count) / Double(Swift.max(free.count, 1))
            weight.withUnsafeMutableBufferPointer { w in
                goal.withUnsafeMutableBufferPointer { g in
                    let (wOut, gOut) = (Rows(base: w.baseAddress!), Rows(base: g.baseAddress!))
                    DispatchQueue.concurrentPerform(iterations: 16) { chunk in
                        for i in stride(from: chunk, to: free.count, by: 16) {
                            let v = free[i]
                            let hit = surface.closest(to: current[v])
                            guard hit.triangle >= 0 else { wOut.base[v] = 0; continue }
                            let t = surface.triangles[hit.triangle], s = surface.vertices
                            let face = simd_cross(s[Int(t.y)] - s[Int(t.x)], s[Int(t.z)] - s[Int(t.x)])
                            let agree = simd_length_squared(face) > 0 ? simd_dot(normals[v], simd_normalize(face)) : 0
                            wOut.base[v] = agree > 0 ? agree * agree : 0
                            gOut.base[v] = hit.point - x[v]
                        }
                    }
                }
            }
            for v in free where pulls[v] > 0 {
                let reverse = Swift.min(pulls[v] / expected, 1)
                let total = weight[v] + reverse
                goal[v] = (weight[v] * goal[v] + reverse * pull[v] / pulls[v]) / total
                weight[v] = total
            }
            // Conjugate gradients on (W + stiffness·L) d = W·goal, each axis on its own, from the last round's d.
            func apply(_ p: [SIMD3<Double>]) -> [SIMD3<Double>] {
                var out = [SIMD3<Double>](repeating: .zero, count: n)
                for v in free {
                    var sum = weight[v] * p[v]
                    for j in neighbours[v] { sum += stiffness * (p[v] - p[Int(j)]) }
                    out[v] = sum
                }
                return out
            }
            func dot(_ a: [SIMD3<Double>], _ b: [SIMD3<Double>]) -> SIMD3<Double> {
                free.reduce(SIMD3<Double>.zero) { $0 + a[$1] * b[$1] }
            }
            let applied = apply(d)
            var r = [SIMD3<Double>](repeating: .zero, count: n)
            for v in free { r[v] = weight[v] * goal[v] - applied[v] }
            var p = r
            var rr = dot(r, r)
            let tolerance = dot(goal, goal) * 1e-14 + SIMD3(repeating: 1e-300)
            for _ in 0..<400 {
                if all(rr .<= tolerance) { break }
                let ap = apply(p)
                let pap = dot(p, ap)
                let alpha = SIMD3((0..<3).map { pap[$0] > 0 ? rr[$0] / pap[$0] : 0 })
                for v in free {
                    d[v] += alpha * p[v]
                    r[v] -= alpha * ap[v]
                }
                let next = dot(r, r)
                let beta = SIMD3((0..<3).map { rr[$0] > 0 ? next[$0] / rr[$0] : 0 })
                for v in free { p[v] = r[v] + beta * p[v] }
                rr = next
            }
        }
        return zip(x, d).map { $0 + $1 }
    }

    private static func corrected(_ drawn: [SIMD3<Double>], _ offsets: [SIMD3<Double>], stencil: SubdivisionStencil,
                                  neighbour: [Int32]) -> [SIMD3<Double>] {
        let normals = ShellOpenFit.vertexNormals(drawn, stencil.triangles)
        var result = drawn
        for v in drawn.indices where !stencil.boundary[v] {
            let (n, t1, t2) = frame(drawn, normals, v, Int(neighbour[v]))
            let c = offsets[v]
            result[v] += c.x * n + c.y * t1 + c.z * t2
        }
        return result
    }

    /// The open loops of a mesh, each as its vertices in order.
    static func loops(_ vertices: [SIMD3<Double>], _ triangles: [SIMD3<Int32>]) -> [[Int32]] {
        var directed = Set<SIMD2<Int32>>()
        for t in triangles { directed.insert([t.x, t.y]); directed.insert([t.y, t.z]); directed.insert([t.z, t.x]) }
        var next: [Int32: Int32] = [:]
        for e in directed where !directed.contains([e.y, e.x]) { next[e.x] = e.y }
        var result: [[Int32]] = []
        var visited = Set<Int32>()
        for start in next.keys where !visited.contains(start) {
            var loop: [Int32] = []
            var v = start
            while !visited.contains(v), let following = next[v] {
                visited.insert(v)
                loop.append(v)
                v = following
            }
            result.append(loop)
        }
        return result
    }

    /// Triangles between two loops around the same axis, ordered by angle around `centre`. Each triangle runs its
    /// loop edge against the direction in `existing`, the surfaces it closes, so the joined mesh stays consistently
    /// oriented whichever way the strip leans.
    private static func join(_ a: [(UInt32, SIMD3<Double>)], _ b: [(UInt32, SIMD3<Double>)], centre: SIMD3<Double>,
                            existing: Set<UInt64>) -> [UInt32] {
        guard a.count >= 2, b.count >= 2 else { return [] }
        func sorted(_ loop: [(UInt32, SIMD3<Double>)]) -> [(UInt32, SIMD3<Double>, Double)] {
            loop.map { ($0.0, $0.1, atan2($0.1.y - centre.y, $0.1.x - centre.x)) }.sorted { $0.2 < $1.2 }
        }
        let p = sorted(a), q = sorted(b)
        func angle(_ loop: [(UInt32, SIMD3<Double>, Double)], _ i: Int) -> Double {
            loop[i % loop.count].2 + (i >= loop.count ? 2 * .pi : 0)
        }
        var result: [UInt32] = []
        /// A triangle on the loop edge u–v with its apex at w.
        func add(_ u: UInt32, _ v: UInt32, apex w: UInt32) {
            result += existing.contains(UInt64(u) << 32 | UInt64(v)) ? [v, u, w] : [u, v, w]
        }
        var i = 0, j = 0
        while i < p.count || j < q.count {
            if j >= q.count || (i < p.count && angle(p, i + 1) <= angle(q, j + 1)) {
                add(p[i % p.count].0, p[(i + 1) % p.count].0, apex: q[j % q.count].0)
                i += 1
            } else {
                add(q[j % q.count].0, q[(j + 1) % q.count].0, apex: p[i % p.count].0)
                j += 1
            }
        }
        return result
    }
}
