import Accelerate
import Foundation
import Darwin
import simd

/// The drawn form of a mesh-based OPEN balloon (BX-43): the membrane subdivided twice and put on the approved
/// surface at P, Normal and MAX, both walls of the latex, and the approved bead below the membrane, joined to the
/// walls along their cut loops. Each node is registered onto each approved outer wall once, so it is the same
/// material point on all three.
///
/// From P to Normal the drawn surface moves straight from P to Normal point for point, paced by size (the cube root
/// of the volume), so it holds about the physics' volume all the way. The physics' own shapes there are not drawn:
/// the membrane is barely tense and inflates unevenly (Donut's ring lumpy and off centre), or, for Treble, takes
/// another branch than the approved one (a plain lemon that rounds off the curl and squeezes the eye shut).
/// From Normal to MAX the physics is on the approved branch and is drawn, with a correction that blends by size
/// from Normal's to MAX's. Below P the membrane is slack and the drawn surface moves from P's to D's, the
/// approved deflated shape, point for point.
struct ShellOpenDisplay: Sendable {
    let stencil: SubdivisionStencil
    /// Subdivisions of the membrane for drawing.
    let levels: Int
    /// Wall thickness of the approved P, metres: the median gap between its walls.
    let restThickness: Double
    /// Radius of the neck's inside at the cut, metres.
    let mouthRadius: Double

    /// Per drawn vertex, a third of the area of its triangles on P as drawn: the wall thins as this grows.
    private let restArea: [Double]
    /// Per drawn vertex, the triangles around it.
    private let corners: Corners
    /// Log volumes of P and Normal, the ends of the straight segment.
    private let lowerLogVolumes: [Double]
    /// Normal as drawn: every vertex on the approved Normal surface.
    private let normalDrawn: [SIMD3<Double>]
    /// From Normal to MAX: the moves from the physics' pose to the approved surface at Normal and at MAX.
    private let corrections: [(logVolume: Double, offsets: [SIMD3<Double>])]
    /// Where the blended corrections would fold or sharply bend the surface between Normal and MAX (Treble's eye): the
    /// vertices and how strongly each is smoothed (fading over a few rings).
    private let smoothing: (vertices: [Int32], weights: [Double])
    /// The same region laid out for the smoothing steps.
    private let smoothingPlan: SmoothingPlan
    /// Normal and MAX as drawn at the plan's slots: the ends of the straight way the smoothing measures from.
    private let smoothingEnds: SmoothingEnds
    /// P as drawn, the start of both the straight segment and the slack one.
    private let slackPuffed: [SIMD3<Double>]
    private let slackDeflated: [SIMD3<Double>]
    private let loopCentre: SIMD3<Double>
    private let bead: (positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32])
    /// Triangles joining the bead to the walls, in the mesh's vertex numbering.
    private let joins: [UInt32]
    /// The neck between Normal and MAX, faired (BX-44).
    private let neck: ShellOpenNeck?

    var vertexCount: Int { 2 * stencil.vertexCount + bead.positions.count }

    /// A physics pose where the drawn surface is the approved one.
    struct Key {
        var volume: Double
        var positions: [SIMD3<Double>]
    }

    /// `lowerVolumes` are the volumes at P and at Normal from below; `upper` the poses at Normal from above and at MAX;
    /// `between` physics poses between those two, where the drawn surface is checked for folds. `starts` gives, per approved endpoint, the poses its registration may start from (scaled to its size); the one
    /// that lands closest is kept.
    init(shell: InflationShell, source: ShellOpenSource, cut: Double, outer: [RoundOpenSource.Endpoint: ShellWalls.Wall],
         surfaces: [RoundOpenSource.Endpoint: TriangleTree], innerPuffed: ShellWalls.Wall,
         lowerVolumes: (puffed: Double, normal: Double), upper: (normal: Key, max: Key), between: [Key],
         starts: [RoundOpenSource.Endpoint: [[SIMD3<Double>]]], levels: Int,
         cancellation: OpenBalloonFitCancellation? = nil) throws {
        try Task.checkCancellation()
        let stencil = SubdivisionStencil(nodeCount: shell.rest.count, triangles: shell.triangles, boundary: shell.fixed, levels: levels)
        self.stencil = stencil
        self.levels = levels

        // Where each node lies on each approved outer wall: the membrane registered as a whole from the best of its
        // starts, then each drawn vertex by the little that is left, then slid along the wall so its move from the
        // physics' pose there varies smoothly.
        var targets: [RoundOpenSource.Endpoint: [SIMD3<Double>]] = [:]
        let physics: [RoundOpenSource.Endpoint: [SIMD3<Double>]] = [.puffed: shell.rest, .normal: upper.normal.positions,
                                                                     .max: upper.max.positions]
        let fineNeighbours = Self.neighbours(stencil.triangles, count: stencil.vertexCount)
        // MAX before Normal: where Normal's registration leaves the eye shut, it is registered again there from MAX as drawn.
        for endpoint in [RoundOpenSource.Endpoint.puffed, .max, .normal] {
            try Task.checkCancellation()
            let surface = surfaces[endpoint]!
            var coarse = Self.registered(onto: surface, rest: shell.rest, starts: starts[endpoint]!, triangles: shell.triangles,
                                         fixed: shell.fixed, cancellation: cancellation)
            try Task.checkCancellation()
            var fine = Self.register(stencil.apply(coarse), triangles: stencil.triangles, fixed: stencil.boundary,
                                     onto: surface, rounds: [1, 0.3, 0.1])
            if endpoint == .normal, let maxDrawn = targets[.max] {
                func reach(_ wall: ShellWalls.Wall) -> SIMD3<Double> {
                    wall.vertices.reduce(SIMD3<Double>(0, 0, cut)) { SIMD3(Swift.max($0.x, abs($1.x)), Swift.max($0.y, abs($1.y)), Swift.max($0.z, $1.z)) }
                }
                let (from, to) = (reach(outer[.max]!), reach(outer[.normal]!))
                if let hybrid = Self.eyeStart(coarse: coarse, fine: fine, maxDrawn: maxDrawn, scale: SIMD3(to.x / from.x, to.y / from.y, (to.z - cut) / (from.z - cut)),
                                              cut: cut, shell: shell, stencil: stencil, neighbours: fineNeighbours, onto: surface) {
                    coarse = Self.registerFromRest(rest: shell.rest, start: hybrid, triangles: shell.triangles, fixed: shell.fixed,
                                                   onto: surface, stiffnesses: [1, 0.5, 0.25])
                    fine = Self.register(stencil.apply(coarse), triangles: stencil.triangles, fixed: stencil.boundary,
                                         onto: surface, rounds: [1, 0.3, 0.1])
                }
            }
            let open = Self.opened(fine, triangles: stencil.triangles, fixed: stencil.boundary, neighbours: fineNeighbours, onto: surface)
            let relaxed = Self.relaxed(open, reference: stencil.apply(physics[endpoint]!), neighbours: fineNeighbours,
                                       triangles: stencil.triangles, fixed: stencil.boundary, onto: surface)
            targets[endpoint] = Self.untangled(relaxed, triangles: stencil.triangles, fixed: stencil.boundary, neighbours: fineNeighbours,
                                               onto: surface)
        }
        lowerLogVolumes = [Foundation.log(lowerVolumes.puffed), Foundation.log(lowerVolumes.normal)]
        normalDrawn = targets[.normal]!
        corrections = [(upper.normal, RoundOpenSource.Endpoint.normal), (upper.max, .max)].map { key, endpoint in
            let drawn = stencil.apply(key.positions), target = targets[endpoint]!
            return (Foundation.log(key.volume), drawn.indices.map { stencil.boundary[$0] ? .zero : target[$0] - drawn[$0] })
        }

        // Between Normal and MAX the two corrections, blended over the physics, can fold the surface where they are
        // large and the physics turns (Treble's eye, which the physics squeezes and the approved shapes keep open).
        // Mark the corners of every pair bent past 60° on the way, and the rings around them.
        let pleats = Pleats(stencil.triangles)
        let (o0, o1) = (corrections[0].offsets, corrections[1].offsets)
        let (low, high) = (Foundation.cbrt(upper.normal.volume), Foundation.cbrt(upper.max.volume))
        var level = [Int](repeating: Int.max, count: stencil.vertexCount)
        var front: [Int32] = []
        for key in between {
            let w = Swift.min(Swift.max((Foundation.cbrt(key.volume) - low) / Swift.max(high - low, 1e-12), 0), 1)
            let surface = zip(stencil.apply(key.positions), zip(o0, o1)).map { $0 + $1.0 + w * ($1.1 - $1.0) }
            for v in pleats.sharpCorners(surface) where level[Int(v)] != 0 { level[Int(v)] = 0; front.append(v) }
        }
        for ring in 1...Self.smoothingRings {
            var next: [Int32] = []
            for v in front { for j in fineNeighbours[Int(v)] where level[Int(j)] == Int.max { level[Int(j)] = ring; next.append(j) } }
            front = next
        }
        let region = level.indices.filter { level[$0] != Int.max && !stencil.boundary[$0] }
        smoothing = (region.map(Int32.init), region.map { 1 - Double(level[$0]) / Double(Self.smoothingRings + 1) })
        smoothingPlan = SmoothingPlan(vertices: smoothing.vertices, neighbours: fineNeighbours)

        // Slack: P as drawn, and each of its points carried to D (`deflated`).
        let puffedDrawn = targets[.puffed]!
        corners = Corners(stencil.triangles, count: stencil.vertexCount)
        restArea = Self.vertexAreas(puffedDrawn, stencil, corners)
        slackPuffed = puffedDrawn
        slackDeflated = Self.deflated(from: puffedDrawn, scale: Self.slackScale(puffed: outer[.puffed]!, deflated: outer[.deflated]!, cut: cut),
                                      cut: cut, stencil: stencil, neighbours: fineNeighbours, onto: surfaces[.deflated]!)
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
        let coarse = try SurfaceCoarsener.coarsen(vertices: fineBead.vertices, triangles: beadFaces, edge: 0.3e-3, onto: beadTree,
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
        neck = Self.neck(stencil: stencil, maxPhysics: upper.max.positions, maxOffsets: corrections[1].offsets,
                         neighbours: fineNeighbours, centre: loopCentre, bead: bead.positions)
        smoothingEnds = Self.ends(of: smoothingPlan, weights: smoothing.weights, stencil: stencil, normalDrawn: targets[.normal]!,
                                  maxPhysics: upper.max.positions, maxOffsets: corrections[1].offsets, centre: loopCentre, bead: bead.positions, fairEye: source.family == .treble)
    }

    /// Rings around MAX's sharp corners (`Pleats.sharpCorners`) over which its correction is smoothed for the way's end.
    static let crumpleRings = 4

    /// The ends of the straight way the smoothing measures from (`smooth`), at the smoothing plan's slots: Normal as
    /// drawn, and MAX as drawn with its correction smoothed as between only where MAX bends sharply and `crumpleRings`
    /// rings around: its eye's slit turns in under a millimetre and the drawn mesh crumples there, which a way to it
    /// would carry to every gas. (Smoothing MAX's whole correction let the physics' own slit, a ridge running right of
    /// the eye that the correction cancels, back into the way.) Also how far each slot measures from that way rather
    /// than from the physics: not at all on the neck, which its own fairing (`ShellOpenNeck`) takes from there, fully a
    /// band's width beyond the neck's reach. Built the same way from a fit and from a snapshot.
    private static func ends(of plan: SmoothingPlan, weights: [Double], stencil: SubdivisionStencil, normalDrawn: [SIMD3<Double>],
                             maxPhysics: [SIMD3<Double>], maxOffsets: [SIMD3<Double>], centre: SIMD3<Double>,
                             bead: [SIMD3<Float>], fairEye: Bool) -> SmoothingEnds {
        guard !plan.slots.isEmpty else { return SmoothingEnds(normal: [], max: [], byWay: [], eyeWeights: []) }
        let max = stencil.apply(maxPhysics)
        var slot: [Int32: Int] = [:]
        for i in 0..<plan.smoothed { slot[plan.slots[i]] = i }
        var crumpled = [Bool](repeating: false, count: plan.smoothed)
        let maxDrawn = zip(max, maxOffsets).map { $0 + $1 }
        for v in Pleats(stencil.triangles).sharpCorners(maxDrawn) { if let i = slot[v] { crumpled[i] = true } }
        for _ in 0..<crumpleRings {
            let front = crumpled
            for i in 0..<plan.smoothed where front[i] {
                for k in Int(plan.starts[i])..<Int(plan.starts[i + 1]) where Int(plan.ring[k]) < plan.smoothed { crumpled[Int(plan.ring[k])] = true }
            }
        }
        var offsets = plan.slots.map { maxOffsets[Int($0)] }
        jacobi(&offsets, plan: plan, factors: weights.indices.map { crumpled[$0] ? 0.5 * weights[$0] : 0 })
        let origin = SIMD3(centre.x, centre.y, Double(bead.map(\.y).min() ?? 0))
        let byWay = plan.slots.map { v -> Double in
            let d = max[Int(v)] + maxOffsets[Int(v)] - origin
            let t = Swift.min(Swift.max(((d.x * d.x + d.y * d.y).squareRoot() + d.z - ShellOpenNeck.reach) / ShellOpenNeck.band, 0), 1)
            return t * t * (3 - 2 * t)
        }
        // Keep the narrow throat on its existing path. The softer crease extends onto the sides of the curl.
        let maxHeight = fairEye ? (maxDrawn.map(\.z).max() ?? 0) : 0
        let eyeWeights: [Double] = fairEye ? weights.indices.map { i in
            let v = Int(plan.slots[i])
            guard byWay[i] == 1, maxDrawn[v].z > 0.45 * maxHeight else { return 0.0 }
            let depth = Swift.min(abs(normalDrawn[v].y - centre.y), abs(maxDrawn[v].y - centre.y))
            let t = Swift.min(Swift.max((depth - 16e-3) / 10e-3, 0), 1)
            return weights[i].squareRoot() * t * t * (3 - 2 * t)
        } : []
        return SmoothingEnds(normal: plan.slots.map { normalDrawn[Int($0)] },
                             max: plan.slots.indices.map { max[Int(plan.slots[$0])] + offsets[$0] }, byWay: byWay, eyeWeights: eyeWeights)
    }

    struct SmoothingEnds: Sendable {
        let normal: [SIMD3<Double>]
        let max: [SIMD3<Double>]
        let byWay: [Double]
        let eyeWeights: [Double]
    }

    /// The neck's fairing from the drawn MAX, built the same way from a fit and from a snapshot.
    private static func neck(stencil: SubdivisionStencil, maxPhysics: [SIMD3<Double>], maxOffsets: [SIMD3<Double>],
                             neighbours: [[Int32]], centre: SIMD3<Double>, bead: [SIMD3<Float>]) -> ShellOpenNeck? {
        guard let lip = bead.map(\.y).min() else { return nil }
        let max = zip(stencil.apply(maxPhysics), maxOffsets).map { $0 + $1 }
        return ShellOpenNeck(max: max, boundary: stencil.boundary, neighbours: neighbours, centre: centre, lip: Double(lip))
    }

    // MARK: Snapshots

    struct Snapshot: Equatable, Sendable {
        var levels: Int
        var restThickness: Double
        var mouthRadius: Double
        /// P and Normal.
        var lowerLogVolumes: [Double]
        var normalDrawn: [SIMD3<Double>]
        /// Normal from above and MAX.
        var correctionLogVolumes: [Double]
        var correctionOffsets: [[SIMD3<Double>]]
        var smoothVertices: [Int32]
        var smoothWeights: [Double]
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
                 lowerLogVolumes: lowerLogVolumes, normalDrawn: normalDrawn, correctionLogVolumes: corrections.map(\.logVolume), correctionOffsets: corrections.map(\.offsets),
                 smoothVertices: smoothing.vertices, smoothWeights: smoothing.weights,
                 slackPuffed: slackPuffed, slackDeflated: slackDeflated, loopCentre: loopCentre,
                 beadPositions: bead.positions, beadNormals: bead.normals, beadIndices: bead.indices, joins: joins)
    }

    /// Rebuilds the display of a stored model over its membrane; nil when the snapshot does not fit it. `maxPhysics` is
    /// the physics' pose at MAX.
    init?(snapshot s: Snapshot, shell: InflationShell, maxPhysics: [SIMD3<Double>], fairEye: Bool) {
        let stencil = SubdivisionStencil(nodeCount: shell.rest.count, triangles: shell.triangles, boundary: shell.fixed, levels: s.levels)
        let count = stencil.vertexCount
        let vertexLimit = UInt32(2 * count + s.beadPositions.count)
        guard s.lowerLogVolumes.count == 2, s.normalDrawn.count == count, s.correctionLogVolumes.count == 2, s.correctionOffsets.count == 2,
              s.correctionOffsets.allSatisfy({ $0.count == count }), s.slackPuffed.count == count, s.slackDeflated.count == count,
              s.beadNormals.count == s.beadPositions.count, s.beadIndices.count % 3 == 0, s.joins.count % 3 == 0,
              (s.beadIndices + s.joins).allSatisfy({ $0 < vertexLimit }), s.smoothWeights.count == s.smoothVertices.count,
              s.smoothVertices.allSatisfy({ $0 >= 0 && Int($0) < count && !stencil.boundary[Int($0)] }),
              s.smoothWeights.allSatisfy({ $0 >= 0 && $0 <= 1 }) else { return nil }
        self.stencil = stencil
        levels = s.levels
        restThickness = s.restThickness
        mouthRadius = s.mouthRadius
        lowerLogVolumes = s.lowerLogVolumes
        normalDrawn = s.normalDrawn
        corrections = zip(s.correctionLogVolumes, s.correctionOffsets).map { ($0, $1) }
        guard maxPhysics.count == shell.rest.count else { return nil }
        let neighbours = Self.neighbours(stencil.triangles, count: count)
        smoothing = (s.smoothVertices, s.smoothWeights)
        smoothingPlan = SmoothingPlan(vertices: s.smoothVertices, neighbours: neighbours)
        smoothingEnds = Self.ends(of: smoothingPlan, weights: s.smoothWeights, stencil: stencil, normalDrawn: s.normalDrawn,
                                  maxPhysics: maxPhysics, maxOffsets: s.correctionOffsets[1], centre: s.loopCentre, bead: s.beadPositions,
                                  fairEye: fairEye)
        slackPuffed = s.slackPuffed
        corners = Corners(stencil.triangles, count: count)
        restArea = Self.vertexAreas(s.slackPuffed, stencil, corners)
        slackDeflated = s.slackDeflated
        loopCentre = s.loopCentre
        bead = (s.beadPositions, s.beadNormals, s.beadIndices)
        joins = s.joins
        neck = Self.neck(stencil: stencil, maxPhysics: maxPhysics, maxOffsets: s.correctionOffsets[1],
                         neighbours: neighbours, centre: s.loopCentre, bead: s.beadPositions)
    }

    /// Per vertex, a third of the area of the triangles around it: each triangle's share, then per vertex the shares
    /// of its triangles added in the triangles' order, as one pass over the triangles adds them.
    private static func vertexAreas(_ x: [SIMD3<Double>], _ stencil: SubdivisionStencil, _ corners: Corners) -> [Double] {
        vertexAreas(x, stencil, corners) { _, area in area }
    }

    /// The same, each vertex's area passed through `result` with its number.
    private static func vertexAreas<T>(_ x: [SIMD3<Double>], _ stencil: SubdivisionStencil, _ corners: Corners,
                                       _ result: (Int, Double) -> T) -> [T] {
        let triangles = stencil.triangles
        let shares = rows(triangles.count) { i in
            let t = triangles[i]
            return simd_length(simd_cross(x[Int(t.y)] - x[Int(t.x)], x[Int(t.z)] - x[Int(t.x)])) / 6
        }
        return shares.withUnsafeBufferPointer { shares in
            corners.starts.withUnsafeBufferPointer { starts in
                corners.triangles.withUnsafeBufferPointer { around in
                    rows(x.count) { v in
                        var area = 0.0
                        for k in Int(starts[v])..<Int(starts[v + 1]) { area += shares[Int(around[k])] }
                        return result(v, area)
                    }
                }
            }
        }
    }

    /// The wall's thickness over `surface`: P's, thinned as each vertex's area grows over P's.
    private func thickness(over surface: [SIMD3<Double>]) -> [Double] {
        Self.vertexAreas(surface, stencil, corners) { v, area in restThickness * restArea[v] / Swift.max(area, 1e-12) }
    }

    /// Per vertex, its triangles in ascending order.
    struct Corners: Sendable {
        let starts: [Int32]
        let triangles: [Int32]

        init(_ triangles: [SIMD3<Int32>], count: Int) {
            var starts = [Int32](repeating: 0, count: count + 1)
            for t in triangles { for k in 0..<3 { starts[Int(t[k]) + 1] += 1 } }
            for v in 0..<count { starts[v + 1] += starts[v] }
            var fill = Array(starts.dropLast())
            var around = [Int32](repeating: 0, count: Int(starts[count]))
            for (i, t) in triangles.enumerated() {
                for k in 0..<3 { around[Int(fill[Int(t[k])])] = Int32(i); fill[Int(t[k])] += 1 }
            }
            self.starts = starts
            self.triangles = around
        }
    }

    /// Rows `0..<count` of an array, each from `row`, filled in parallel chunks.
    private static func rows<T>(_ count: Int, _ row: (Int) -> T) -> [T] {
        guard count > 0 else { return [] }
        return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            let out = Rows(base: buffer.baseAddress!)
            inChunks(count) { range in for i in range { (out.base + i).initialize(to: row(i)) } }
            initialized = count
        }
    }

    /// Rows per parallel chunk: enough that dispatching costs little against the work.
    private static let chunk = 8192

    /// Runs `body` over `0..<count` in chunks, in parallel when there is more than one.
    private static func inChunks(_ count: Int, _ body: (Range<Int>) -> Void) {
        let chunks = (count + chunk - 1) / chunk
        guard chunks > 1 else { if count > 0 { body(0..<count) }; return }
        withoutActuallyEscaping(body) { body in
            let shared = SharedBody(run: body)
            DiagnosticParallel.perform(iterations: chunks) { c in shared.run(c * chunk..<Swift.min(count, (c + 1) * chunk)) }
        }
    }

    /// A row body the chunks share; each chunk writes its own rows.
    private struct SharedBody: @unchecked Sendable { let run: (Range<Int>) -> Void }

    // MARK: Surfaces

    /// The drawn outer surface of a taut state, handoff axes: from P to Normal (`upper` false) straight between them,
    /// from Normal on the physics' `nodes` corrected. Both go by size, the cube root of the volume.
    func outerSurface(taut nodes: [SIMD3<Double>], volume: Double, upper: Bool) -> [SIMD3<Double>] {
        func share(_ low: Double, _ high: Double) -> Double {
            let (a, b) = (Foundation.exp(low / 3), Foundation.exp(high / 3))
            return Swift.min(Swift.max((Foundation.cbrt(volume) - a) / Swift.max(b - a, 1e-12), 0), 1)
        }
        guard upper else {
            let w = share(lowerLogVolumes[0], lowerLogVolumes[1])
            let (p, n) = (slackPuffed, normalDrawn)
            return Self.rows(p.count) { p[$0] + w * (n[$0] - p[$0]) }
        }
        let (a, b) = (corrections[0], corrections[1])
        let w = share(a.logVolume, b.logVolume)
        let (o0, o1) = (a.offsets, b.offsets)
        // The physics subdivided, plus the correction.
        var surface = stencil.apply(nodes)
        let physics = smoothingPlan.slots.map { surface[Int($0)] }
        surface.withUnsafeMutableBufferPointer { x in
            let out = Rows(base: x.baseAddress!)
            Self.inChunks(x.count) { range in for v in range { out.base[v] = out.base[v] + o0[v] + w * (o1[v] - o0[v]) } }
        }
        profiled("smooth") { smooth(&surface, physics: physics, share: w, strength: Swift.min(1, 8 * w * (1 - w))) }
        if let neck { profiled("neck") { neck.apply(to: &surface, toMax: w) } }
        return surface
    }

    static let smoothingRings = 6
    static let smoothingSteps = 40

    /// Smooths the drawn surface where it would fold or crease (Treble's eye): its departure from a smooth way between
    /// Normal and MAX (`SmoothingEnds`), `share` of the way along, takes Jacobi steps halfway to the neighbours' mean,
    /// scaled by each vertex's weight and by `strength`, which is 0 at Normal and at MAX so both stay on their approved
    /// surfaces. What departs from that way is the physics (squeezing the eye, and creasing beside it where it moves
    /// otherwise than at either end) and the blended correction; smoothing that departure, rather than the surface
    /// itself, leaves the shape's curvature (the eye's tunnel) alone: a base-plus-detail split as in multiresolution
    /// editing (Kobbelt et al. 1998), with the detail low-passed. (Smoothing the correction alone, as before, left the
    /// physics' own creases right of the eye.) On the neck the departure is from the `physics` there (the correction
    /// alone, as before), which its own fairing then takes up; the two blend over a band (`SmoothingEnds.byWay`).
    private func smooth(_ surface: inout [SIMD3<Double>], physics: [SIMD3<Double>], share w: Double, strength: Double) {
        let plan = smoothingPlan
        guard strength > 0, plan.smoothed > 0 else { return }
        let ends = smoothingEnds
        let way = plan.slots.indices.map { i in
            physics[i] + ends.byWay[i] * (ends.normal[i] + w * (ends.max[i] - ends.normal[i]) - physics[i])
        }
        var departure = plan.slots.indices.map { surface[Int(plan.slots[$0])] - way[$0] }
        Self.jacobi(&departure, plan: plan, factors: smoothing.weights.map { 0.5 * strength * $0 })
        // Soften the remaining shallow creases near the eye itself between Normal and MAX.
        // The weight falls across the patch and at both approved endpoints.
        var patch = way.indices.map { way[$0] + departure[$0] }
        if !ends.eyeWeights.isEmpty {
            let window = 4 * w * (1 - w)
            Self.jacobi(&patch, plan: plan, factors: ends.eyeWeights.map { 0.5 * window * $0 }, steps: 7)
        }
        for i in 0..<plan.smoothed { surface[Int(plan.slots[i])] = patch[i] }
    }

    /// `smoothingSteps` Jacobi steps over values at a plan's slots: each smoothed slot moves `factors` of the way to its
    /// neighbours' mean, the slots around the region staying put. The steps alternate between two buffers; each vertex
    /// sums its neighbours in the same order as ever, so the result is the same.
    private static func jacobi(_ values: inout [SIMD3<Double>], plan: SmoothingPlan, factors: [Double], steps: Int = smoothingSteps) {
        guard plan.smoothed > 0 else { return }
        var current = values
        var next = current
        plan.starts.withUnsafeBufferPointer { starts in
            plan.ring.withUnsafeBufferPointer { ring in
                plan.counts.withUnsafeBufferPointer { counts in
                    factors.withUnsafeBufferPointer { factors in
                        for _ in 0..<steps {
                            current.withUnsafeBufferPointer { x in
                                next.withUnsafeMutableBufferPointer { y in
                                    for i in 0..<plan.smoothed {
                                        var sum = SIMD3<Double>.zero
                                        for k in Int(starts[i])..<Int(starts[i + 1]) { sum += x[Int(ring[k])] }
                                        y[i] = x[i] + factors[i] * (sum / counts[i] - x[i])
                                    }
                                }
                            }
                            swap(&current, &next)
                        }
                    }
                }
            }
        }
        values = current
    }

    /// The smoothed region in local slots: its vertices first, in order, then their neighbours outside it; per
    /// smoothed vertex its neighbours' slots, in the mesh's order, and how many there are.
    struct SmoothingPlan: Sendable {
        let slots: [Int32]
        let smoothed: Int
        let starts: [Int32]
        let ring: [Int32]
        let counts: [Double]

        init(vertices: [Int32], neighbours: [[Int32]]) {
            var slot: [Int32: Int32] = [:]
            for (i, v) in vertices.enumerated() { slot[v] = Int32(i) }
            var slots = vertices, starts: [Int32] = [0], ring: [Int32] = []
            for v in vertices {
                for j in neighbours[Int(v)] {
                    if slot[j] == nil { slot[j] = Int32(slots.count); slots.append(j) }
                    ring.append(slot[j]!)
                }
                starts.append(Int32(ring.count))
            }
            self.slots = slots
            smoothed = vertices.count
            self.starts = starts
            self.ring = ring
            counts = vertices.map { Double(Swift.max(neighbours[Int($0)].count, 1)) }
        }
    }

    func slackSurface(collapse: Double) -> [SIMD3<Double>] {
        let c = Swift.min(Swift.max(collapse, 0), 1)
        return slackPuffed.indices.map { slackPuffed[$0] + c * (slackDeflated[$0] - slackPuffed[$0]) }
    }

    /// A slack state's drawn surface and the rest thickness over it, which a wall wrapped on props starts from (BX-50).
    func slackTaut(collapse: Double, nodeCount: Int) -> Taut {
        Taut(surface: slackSurface(collapse: collapse), thickness: [Double](repeating: restThickness, count: stencil.vertexCount),
             nodeCount: nodeCount)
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

    func mesh(taut nodes: [SIMD3<Double>], volume: Double, upper: Bool) -> PhotoMesh {
        // The latex keeps its volume, so the wall thins as the drawn surface's area grows over P's.
        let surface = outerSurface(taut: nodes, volume: volume, upper: upper)
        return mesh(surface, thickness: thickness(over: surface))
    }

    /// A taut state's undented outer surface and the wall's thickness over it: every dent at that gas starts from them.
    struct Taut: Sendable {
        let surface: [SIMD3<Double>]
        let thickness: [Double]
        /// Where the membrane's nodes are drawn: the surface's first rows.
        let nodeCount: Int
        var drawnNodes: [SIMD3<Double>] { Array(surface.prefix(nodeCount)) }
    }

    func taut(nodes: [SIMD3<Double>], volume: Double, upper: Bool) -> Taut {
        let surface = outerSurface(taut: nodes, volume: volume, upper: upper)
        return Taut(surface: surface, thickness: thickness(over: surface), nodeCount: nodes.count)
    }

    /// The same with the membrane's nodes as drawn moved by `dent` (BB-D36): the subdivision carries the move to the
    /// fine surface as it carries the nodes, and a fine vertex the smoothing leaves inside a box or sphere is put back on
    /// its face, so the drawn wall shows no prop sunk into it. `dent` and `obstacles` are in handoff axes.
    func mesh(taut nodes: [SIMD3<Double>], volume: Double, upper: Bool, dent: [SIMD3<Double>],
              outside obstacles: [ShellDent.Obstacle]) -> PhotoMesh {
        mesh(taut(nodes: nodes, volume: volume, upper: upper), dent: dent, outside: obstacles)
    }

    func mesh(_ taut: Taut, dent: [SIMD3<Double>], outside obstacles: [ShellDent.Obstacle],
              floor: ShellDent.Floor? = nil) -> PhotoMesh {
        let surface = dentedSurface(taut, moved: stencil.apply(dent), outside: obstacles, floor: floor)
        return mesh(surface, thickness: taut.thickness, floor: floor.map { ($0, taut.surface) })
    }

    func accumulateDentForceWeights(at vertex: Int, area: Double, into nodes: inout [Double]) {
        guard vertex < stencil.vertexCount else { return }
        for k in Int(stencil.starts[vertex])..<Int(stencil.starts[vertex + 1]) {
            nodes[Int(stencil.indices[k])] += area * stencil.weights[k]
        }
    }

    private func dentedSurface(_ taut: Taut, moved: [SIMD3<Double>], outside obstacles: [ShellDent.Obstacle],
                               floor: ShellDent.Floor?) -> [SIMD3<Double>] {
        var surface = taut.surface
        for v in surface.indices where moved[v] != .zero {
            surface[v] += moved[v]
            for obstacle in obstacles { surface[v] = obstacle.keepingOutside(surface[v]) }
            // Use the floor-corrected outer wall when computing its normals and the inner wall's offset.
            if let floor, !stencil.boundary[v], floor.distance(taut.surface[v]) > ShellDent.reach {
                surface[v] += floor.drawingLift(at: surface[v]) * floor.normal
            }
        }
        return surface
    }

    /// Tests the same scene-space Float positions that the shell's displayed mesh will use.
    func checkFineWallStep(_ step: ShellDent.FineWallStep, from taut: Taut, outside obstacles: [ShellDent.Obstacle],
                           floor: ShellDent.Floor?, offset: SIMD3<Float>, scale: Float,
                           stopped: () -> Bool) -> FineWallDecision {
        guard !stopped() else { return .cancelled }
        guard fegetround() == FE_TONEAREST, scale.isFinite, scale > 0 else { return .unsupported }
        var start = [SIMD3<Double>](repeating: .zero, count: taut.nodeCount)
        var finish = start
        for (k, i) in step.region.enumerated() {
            start[i] = step.displacement[k]
            finish[i] = start[i] + step.fraction * step.direction[k]
        }
        let firstSurface = dentedSurface(taut, moved: stencil.apply(start), outside: obstacles, floor: floor)
        guard !stopped() else { return .cancelled }
        let firstMesh = mesh(firstSurface, thickness: taut.thickness, floor: floor.map { ($0, taut.surface) })
        guard !stopped() else { return .cancelled }
        let lastMesh = mesh(taut, dent: finish, outside: obstacles, floor: floor)
        func placed(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let source = offset == .zero ? p : p + offset
            return scale == 1 ? source : source * scale
        }
        let first = firstMesh.positions.map(placed), last = lastMesh.positions.map(placed)
        // The face numbering includes the static bead and joins, so a moving wall can hit either.
        var faces: [IndexedFace] = []
        faces.reserveCapacity(firstMesh.indices.count / 3)
        // Restrict the continuous work to a small affected region. A wider motion can still have a witnessed
        // endpoint crossing; either way the coarse checks still run, including for a proof outside this work limit.
        let sweepFaceBudget = 8_192
        var endpointFaces = 0
        for i in stride(from: 0, to: firstMesh.indices.count, by: 3) {
            if i.isMultiple(of: 1536), stopped() { return .cancelled }
            let (a, b, c) = (firstMesh.indices[i], firstMesh.indices[i + 1], firstMesh.indices[i + 2])
            faces.append(IndexedFace([a, b, c]))
            if first[Int(a)] != last[Int(a)] || first[Int(b)] != last[Int(b)] || first[Int(c)] != last[Int(c)] {
                endpointFaces += 1
            }
        }
        let clock = ContinuousClock()
        let thickness = (firstMesh.representativeWallThickness ?? restThickness) * Double(scale)
        let travelsOneWall = zip(first, last).contains { Double(simd_abs($0.0 - $0.1).max()) > thickness }
        // A step longer than the wall is thick can put two sheets through one another. Keep a little
        // more of the background proof slice for that case. Fine projection for a short step stays cheap.
        let probeUntil = clock.now + .milliseconds(travelsOneWall ? 105 : 30)
        let endpoint = FineWallProof.checkNewCrossing(faces: faces, start: first, end: last,
                                                       innerFaces: firstMesh.latexFaces?.innerWall ?? 0..<0,
                                                       attachmentFaces: firstMesh.latexFaces?.rolledLip.first ?? 0..<0,
                                                       segmentCandidate: ShellDent.segmentCrossesTriangle,
                                                       cancelled: { clock.now >= probeUntil || stopped() })
        if endpoint == .newCrossing { return .newCrossing }
        if stopped() { return .cancelled }
        guard endpointFaces <= sweepFaceBudget else { return .unproven }

        let bounds: ShellOpenMotionBounds.Result
        do {
            bounds = try ShellOpenMotionBounds.enclose(stencil: stencil, taut: taut, start: start, finish: finish,
                                                       startSurface: firstSurface, obstacles: obstacles, floor: floor,
                                                       stopped: stopped)
        } catch ShellOpenMotionBounds.Failure.cancelled {
            return .cancelled
        } catch ShellOpenMotionBounds.Failure.unsupported {
            return .unsupported
        } catch {
            return .unproven
        }
        guard let box = bounds.box(start: first, end: last, scenePoint: { placed(Self.app($0)) }, stopped: stopped) else {
            return stopped() ? .cancelled : .unproven
        }
        var affected = [Bool](repeating: false, count: faces.count)
        var sweptFaces = 0
        for i in faces.indices {
            if i.isMultiple(of: 512), stopped() { return .cancelled }
            let v = faces[i].vertices
            if box.radii[Int(v.x)] != .zero || box.radii[Int(v.y)] != .zero || box.radii[Int(v.z)] != .zero {
                sweptFaces += 1
                if sweptFaces > sweepFaceBudget { return .unproven }
                affected[i] = true
            }
        }
        if sweptFaces == 0 { return .proven }
        return FineWallProof.check(faces: faces, affected: affected, boxes: [box], start: first, samples: [last],
                                   cancelled: stopped)
    }

    func mesh(collapse: Double) -> PhotoMesh {
        mesh(slackSurface(collapse: collapse), thickness: [Double](repeating: restThickness, count: stencil.vertexCount))
    }

    private func mesh(_ surface: [SIMD3<Double>], thickness: [Double],
                      floor: (plane: ShellDent.Floor, undented: [SIMD3<Double>])? = nil) -> PhotoMesh {
        let normals = ShellOpenFit.vertexNormals(surface, stencil.triangles)
        let count = surface.count
        var positions = [SIMD3<Float>](repeating: .zero, count: vertexCount)
        var vertexNormals = [SIMD3<Float>](repeating: .zero, count: vertexCount)
        // The rolled lip keeps at least P's wall.
        var walls = [Float](repeating: Float(restThickness), count: vertexCount)
        for v in 0..<count {
            let outer = surface[v]
            var inner = outer - thickness[v] * normals[v]
            // Like the solver, the floor supports wall that stood clear of it. The fixed mouth and bead stay put.
            if let (plane, undented) = floor, outer != undented[v], !stencil.boundary[v],
               plane.distance(undented[v]) > ShellDent.reach {
                inner += plane.drawingLift(at: inner) * plane.normal
            }
            positions[v] = Self.app(outer)
            vertexNormals[v] = Self.app(normals[v])
            positions[count + v] = Self.app(inner)
            vertexNormals[count + v] = -vertexNormals[v]
            walls[v] = Float(thickness[v])
            walls[count + v] = walls[v]
        }
        for (k, p) in bead.positions.enumerated() {
            positions[2 * count + k] = p
            vertexNormals[2 * count + k] = bead.normals[k]
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(6 * stencil.triangles.count + bead.indices.count + joins.count)
        for t in stencil.triangles {
            indices.append(UInt32(t.x))
            indices.append(UInt32(t.y))
            indices.append(UInt32(t.z))
        }
        let inner = UInt32(count)
        for t in stencil.triangles {
            indices.append(inner + UInt32(t.x))
            indices.append(inner + UInt32(t.z))
            indices.append(inner + UInt32(t.y))
        }
        indices += bead.indices
        indices += joins
        let sideFaces = stencil.triangles.count
        let faces = PhotoMesh.LatexFaces(innerWall: sideFaces..<(2 * sideFaces), rolledLip: [(2 * sideFaces)..<(indices.count / 3)])
        return PhotoMesh(positions: positions, indices: indices, normals: vertexNormals, wallThickness: walls, latexFaces: faces)
    }

    // MARK: Helpers

    /// Output rows that concurrent chunks fill, each chunk its own rows.
    struct Rows<T>: @unchecked Sendable { let base: UnsafeMutablePointer<T> }

    /// Handoff axes (Z up) to BalloonBox axes (Y up), a proper rotation.
    private static func app(_ v: SIMD3<Double>) -> SIMD3<Float> { SIMD3<Float>(Float(v.x), Float(v.z), Float(-v.y)) }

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
        let neighbours = Self.neighbours(triangles, count: n)
        let free = (0..<n).filter { !fixed[$0] }
        var d = [SIMD3<Double>](repeating: .zero, count: n)
        var weight = [Double](repeating: 0, count: n)
        var goal = [SIMD3<Double>](repeating: .zero, count: n)
        let sampleStride = Swift.max(1, surface.vertices.count / Swift.max(2 * free.count, 1))
        let samples = Array(stride(from: 0, to: surface.vertices.count, by: sampleStride))
        let surfaceNormals = ShellOpenFit.vertexNormals(surface.vertices, surface.triangles)
        let pleats = Pleats(triangles)
        for stiffness in rounds {
            if Task.isCancelled { return x }
            let current = zip(x, d).map { $0 + $1 }
            let normals = ShellOpenFit.vertexNormals(current, triangles)
            // Reverse matches, gathered per chunk and then summed: per vertex the agreeing pulls and their weight.
            let tree = TriangleTree(vertices: current, triangles: triangles)
            let chunks = 8
            var partial = [[(SIMD3<Double>, Double)]](repeating: [], count: chunks)
            partial.withUnsafeMutableBufferPointer { buffer in
                let out = Rows(base: buffer.baseAddress!)
                DiagnosticParallel.perform(iterations: chunks) { chunk in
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
                    DiagnosticParallel.perform(iterations: 16) { chunk in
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
            // Where the round folded two neighbouring triangles against each other (pulled across Treble's inner
            // fold or eye rim), their corners keep the last round's place.
            var moved = zip(x, d).map { $0 + $1 }
            pleats.undo(&moved, to: current)
            d = zip(moved, x).map { $0 - $1 }
        }
        return zip(x, d).map { $0 + $1 }
    }

    /// Triangles that share an edge, to keep registration from pleating the surface: two neighbours facing apart
    /// lie folded onto each other, which shows as a crease at the endpoint and as a fin once the correction is
    /// carried to another pose.
    struct Pleats {
        let triangles: [SIMD3<Int32>]
        let pairs: [(Int, Int)]

        init(_ triangles: [SIMD3<Int32>]) {
            self.triangles = triangles
            var pairs: [(Int, Int)] = []
            var firstFace: [UInt64: Int] = [:]
            for (f, t) in triangles.enumerated() {
                for k in 0..<3 {
                    let (a, b) = (UInt64(Swift.min(t[k], t[(k + 1) % 3])), UInt64(Swift.max(t[k], t[(k + 1) % 3])))
                    if let other = firstFace.removeValue(forKey: a << 32 | b) { pairs.append((other, f)) } else { firstFace[a << 32 | b] = f }
                }
            }
            self.pairs = pairs
        }

        private func normals(_ x: [SIMD3<Double>]) -> [SIMD3<Double>] {
            triangles.map { t in simd_cross(x[Int(t.y)] - x[Int(t.x)], x[Int(t.z)] - x[Int(t.x)]) }
        }

        /// Corners of the neighbouring triangles bent past 60° in `x` (or degenerate).
        func sharpCorners(_ x: [SIMD3<Double>]) -> [Int32] {
            let n = normals(x).map { simd_length_squared($0) > 0 ? simd_normalize($0) : $0 }
            var corners: [Int32] = []
            for (f, g) in pairs where simd_dot(n[f], n[g]) < 0.5 {
                for t in [triangles[f], triangles[g]] { corners += [t.x, t.y, t.z] }
            }
            return corners
        }

        /// Neighbouring triangles facing apart in `x`.
        func count(_ x: [SIMD3<Double>]) -> Int {
            let n = normals(x)
            return pairs.reduce(0) { $0 + (simd_dot(n[$1.0], n[$1.1]) < 0 ? 1 : 0) }
        }

        /// The pairs facing apart in `x`.
        func apart(_ x: [SIMD3<Double>]) -> [(Int, Int)] {
            let n = normals(x)
            return pairs.filter { simd_dot(n[$0.0], n[$0.1]) < 0 }
        }

        /// Neighbouring triangles whose normals' cosine is below `cosine` in `x` (or degenerate).
        func bent(_ x: [SIMD3<Double>], cosine: Double) -> Int {
            let n = normals(x).map { simd_length_squared($0) > 0 ? simd_normalize($0) : $0 }
            return pairs.reduce(0) { $0 + (simd_dot(n[$1.0], n[$1.1]) < cosine ? 1 : 0) }
        }

        /// Puts back the corners, from `before`, of every pair that faced alike there and faces apart in `x`, until
        /// none does. Each pass only puts corners back, and a pair with all corners back faces as before, so this ends.
        func undo(_ x: inout [SIMD3<Double>], to before: [SIMD3<Double>]) {
            let was = normals(before)
            let watched = pairs.filter { simd_dot(was[$0.0], was[$0.1]) >= 0 }
            var folded = true
            while folded {
                folded = false
                let n = normals(x)
                for (f, g) in watched where simd_dot(n[f], n[g]) < 0 {
                    for v in [triangles[f].x, triangles[f].y, triangles[f].z, triangles[g].x, triangles[g].y, triangles[g].z]
                    where x[Int(v)] != before[Int(v)] {
                        x[Int(v)] = before[Int(v)]
                        folded = true
                    }
                }
            }
        }
    }

    /// Per vertex, the vertices it shares an edge with.
    static func neighbours(_ triangles: [SIMD3<Int32>], count: Int) -> [[Int32]] {
        var neighbours = [[Int32]](repeating: [], count: count)
        for t in triangles {
            for k in 0..<3 {
                neighbours[Int(t[k])].append(t[(k + 1) % 3])
                neighbours[Int(t[(k + 1) % 3])].append(t[k])
            }
        }
        return neighbours.map { Array(Set($0)).sorted() }
    }

    /// Registered vertices slid along the approved `surface` so that their moves from `reference`, the physics' pose
    /// there, vary smoothly from vertex to vertex. Registration leaves each vertex where its nearest points drew it,
    /// which scatters neighbours a little along the surface; that does not show at the endpoint, but a correction
    /// carried to another pose (Normal's onto the wider neck past it) turns the scatter into crumples. Each step moves
    /// every free vertex's offset toward its neighbours' mean within the tangent plane; after every `steps` steps
    /// each vertex goes back onto the surface, or where it was if the nearest point there faces away. No two
    /// neighbouring triangles that registration left facing alike end up facing apart.
    static func relaxed(_ target: [SIMD3<Double>], reference: [SIMD3<Double>], neighbours: [[Int32]],
                        triangles: [SIMD3<Int32>], fixed: [Bool], onto surface: TriangleTree,
                        rounds: Int = 6, steps: Int = 20, reach: Double = 1.5e-3) -> [SIMD3<Double>] {
        // No vertex slides further than `reach` from where registration left it: the scatter is a fraction of a
        // millimetre, while where the physics differs most from the approved shape (Treble's eye, squeezed to a slit
        // in the physics) evening out the moves would drag vertices across the feature and fold it.
        let initial = zip(target, reference).map { $0 - $1 }
        var offset = initial
        let free = offset.indices.filter { !fixed[$0] }
        let pleats = Pleats(triangles)
        for _ in 0..<rounds {
            let before = offset
            let normals = ShellOpenFit.vertexNormals(zip(reference, offset).map { $0 + $1 }, triangles)
            for _ in 0..<steps {
                let current = offset
                for v in free {
                    let ring = neighbours[v]
                    let mean = ring.reduce(SIMD3<Double>.zero) { $0 + current[Int($1)] } / Double(ring.count)
                    let step = mean - current[v]
                    offset[v] = current[v] + 0.5 * (step - simd_dot(step, normals[v]) * normals[v])
                }
            }
            offset.withUnsafeMutableBufferPointer { buffer in
                let out = Rows(base: buffer.baseAddress!)
                DiagnosticParallel.perform(iterations: 16) { chunk in
                    for i in stride(from: chunk, to: free.count, by: 16) {
                        let v = free[i]
                        var travel = out.base[v] - initial[v]
                        let length = simd_length(travel)
                        if length > reach { travel *= reach / length }
                        let hit = surface.closest(to: reference[v] + initial[v] + travel)
                        var agree = 0.0
                        if hit.triangle >= 0 {
                            let t = surface.triangles[hit.triangle], s = surface.vertices
                            let face = simd_cross(s[Int(t.y)] - s[Int(t.x)], s[Int(t.z)] - s[Int(t.x)])
                            if simd_length_squared(face) > 0 { agree = simd_dot(normals[v], simd_normalize(face)) }
                        }
                        out.base[v] = agree > 0 ? hit.point - reference[v] : before[v]
                    }
                }
            }
            // Near a sharp crease (Treble's inner fold) a short slide and the projection can carry a vertex over to
            // the crease's other side.
            var x = zip(reference, offset).map { $0 + $1 }
            pleats.undo(&x, to: zip(reference, before).map { $0 + $1 })
            offset = zip(x, reference).map { $0 - $1 }
        }
        return zip(reference, offset).map { $0 + $1 }
    }

    /// Rings around a fold that relax with it in `untangled`.
    static let untangleRings = 4

    /// An endpoint as drawn with folds taken out where that keeps it on the surface. MAX's eye is a tunnel whose waist
    /// is a slit, its ends turning in well under a millimetre, a tenth of a drawn triangle; settling (`opened`) presses
    /// the drawn mesh onto that turn and crumples it, some 60 pairs of neighbouring triangles facing apart. The folded
    /// triangles' corners and `untangleRings` rings around them are relaxed tangentially, sliding over the surface with
    /// a reprojection after each step (`slid`), as isotropic remeshing evens out a mesh on its reference (Botsch &
    /// Kobbelt 2004); that takes out about a quarter of the pairs. Spanning the turn as a smooth sheet instead (Laplacian
    /// relaxation, then a reprojection that may not fold) took out most of them but left the sheet 5–8 mm inside the
    /// approved tunnel, a ragged pinhole and a dark wedge, and was not kept. Kept only if fewer pairs face apart; with
    /// none (P, Normal, Donut) nothing moves.
    static func untangled(_ x: [SIMD3<Double>], triangles: [SIMD3<Int32>], fixed: [Bool], neighbours: [[Int32]],
                          onto surface: TriangleTree) -> [SIMD3<Double>] {
        let pleats = Pleats(triangles)
        let folds = pleats.apart(x)
        guard !folds.isEmpty else { return x }
        var seeds = [Bool](repeating: false, count: x.count)
        for (f, g) in folds { for k in 0..<3 { seeds[Int(triangles[f][k])] = true; seeds[Int(triangles[g][k])] = true } }
        let patch = region(around: seeds, fixed: fixed, neighbours: neighbours, rings: untangleRings)
        let s = surface.vertices
        let faces = surface.triangles.map { t -> SIMD3<Double> in
            let c = simd_cross(s[Int(t.y)] - s[Int(t.x)], s[Int(t.z)] - s[Int(t.x)])
            return simd_length_squared(c) > 0 ? simd_normalize(c) : .zero
        }
        var y = slid(x, patch: patch, neighbours: neighbours, onto: surface, faces: faces)
        // Where sliding found no face turned as the vertex is (inside the turn), the vertex keeps its place.
        for v in patch where surface.closest(to: y[v]).distanceSquared > untangleTolerance * untangleTolerance { y[v] = x[v] }
        return pleats.apart(y).count < folds.count ? y : x
    }

    /// How far off the surface `untangled` may leave a vertex: the endpoints' drawn walls lie on the approved ones.
    static let untangleTolerance = 0.1e-3

    /// Off-surface tolerance for `opened`: above the registration's own error (about 0.14–0.26 mm at the endpoints).
    static let openingTolerance = 0.4e-3
    /// Rings around a defect that settle with it.
    static let settlingRings = 4
    /// Settling: rounds of `settlingSteps` smoothing steps, each followed by putting the vertices back on the surface.
    static let settlingRounds = 30
    static let settlingSteps = 5

    /// Rings of the drawn mesh around Normal's shut eye whose nodes start from MAX, and coarse rings over which that fades.
    static let eyeRings = 8
    static let eyeFade = 3

    /// A start for registering Normal again where its registration left vertices off the surface (Treble's eye, which
    /// the physics squeezes shut at Normal): there the nodes start from MAX as drawn, its eye open, scaled to Normal's
    /// extents about the mouth, fading over `eyeFade` coarse rings to Normal's own registration, which elsewhere stays
    /// the start. Nil when nothing is off the surface (Donut).
    static func eyeStart(coarse: [SIMD3<Double>], fine: [SIMD3<Double>], maxDrawn: [SIMD3<Double>], scale: SIMD3<Double>, cut: Double,
                         shell: InflationShell, stencil: SubdivisionStencil, neighbours: [[Int32]], onto surface: TriangleTree) -> [SIMD3<Double>]? {
        let off = rows(fine.count) { v in
            !stencil.boundary[v] && surface.closest(to: fine[v]).distanceSquared > openingTolerance * openingTolerance
        }
        let near = region(around: off, fixed: stencil.boundary, neighbours: neighbours, rings: eyeRings)
        let n = coarse.count
        var level = [Int](repeating: Int.max, count: n)
        var front: [Int] = []
        for v in near where v < n && !shell.fixed[v] { level[v] = 0; front.append(v) }
        guard !front.isEmpty else { return nil }
        let coarseNeighbours = Self.neighbours(shell.triangles, count: n)
        for ring in 1...eyeFade {
            var next: [Int] = []
            for v in front { for j in coarseNeighbours[v].map(Int.init) where level[j] == Int.max && !shell.fixed[j] { level[j] = ring; next.append(j) } }
            front = next
        }
        return (0..<n).map { v in
            guard level[v] != Int.max else { return coarse[v] }
            let w = 1 - Double(level[v]) / Double(eyeFade + 1)
            let m = maxDrawn[v]
            return coarse[v] + w * (SIMD3(m.x * scale.x, m.y * scale.y, cut + (m.z - cut) * scale.z) - coarse[v])
        }
    }

    /// Settles what registration left off the approved surface. Treble's eye is a tunnel through the curl; where the
    /// start squeezed it, registration leaves the tunnel's wall near its back mouth folded in across it: the vertices
    /// there find their nearest approved points on the tunnel's far side or on the ring's faces, which face away and
    /// pull nothing. Drawn, the fold is a skin across the eye with a seam where it meets the wall (at Normal it covered
    /// the whole eye, 9–14 mm inside the approved wall); `eyeStart` removes most of it at Normal, and what remains (a
    /// few vertices more than `openingTolerance` off `surface`, and a few rings around them) is `settled`. Nothing else
    /// moves; with no such vertices (Donut, P) the surface comes back unchanged.
    static func opened(_ x: [SIMD3<Double>], triangles: [SIMD3<Int32>], fixed: [Bool], neighbours: [[Int32]],
                       onto surface: TriangleTree) -> [SIMD3<Double>] {
        let off = rows(x.count) { v in !fixed[v] && surface.closest(to: x[v]).distanceSquared > openingTolerance * openingTolerance }
        let patch = region(around: off, fixed: fixed, neighbours: neighbours, rings: settlingRings)
        return settled(x, patch: patch, triangles: triangles, neighbours: neighbours, onto: surface)
    }

    /// Settles the slack D where taking each scaled P point's nearest point on D bridged a notch of D's outline: beside
    /// a waist of the flat D the scaled P lies outside it, and neighbouring points snap to the notch's two sides, so
    /// their triangles span the notch as a fan of slivers with a sharp corner (Treble's waists under the curl and
    /// above the lower lobe). Seeds are the corners of triangles with an edge over `bridgeStretch` times as long as on
    /// the scaled P (`from`), and of neighbouring triangles facing apart.
    static func bridgesSettled(_ x: [SIMD3<Double>], from start: [SIMD3<Double>], triangles: [SIMD3<Int32>], fixed: [Bool],
                               neighbours: [[Int32]], onto surface: TriangleTree) -> [SIMD3<Double>] {
        func longest(_ p: [SIMD3<Double>], _ t: SIMD3<Int32>) -> Double {
            Swift.max(simd_distance(p[Int(t.x)], p[Int(t.y)]), simd_distance(p[Int(t.y)], p[Int(t.z)]), simd_distance(p[Int(t.z)], p[Int(t.x)]))
        }
        let pleats = Pleats(triangles)
        let y = x
        var seeds = [Bool](repeating: false, count: y.count)
        for t in triangles where longest(y, t) > bridgeStretch * longest(start, t) { for k in 0..<3 { seeds[Int(t[k])] = true } }
        for (f, g) in pleats.pairs {
            let (a, b) = (triangles[f], triangles[g])
            let na = simd_cross(y[Int(a.y)] - y[Int(a.x)], y[Int(a.z)] - y[Int(a.x)])
            let nb = simd_cross(y[Int(b.y)] - y[Int(b.x)], y[Int(b.z)] - y[Int(b.x)])
            if simd_dot(na, nb) < 0 { for k in 0..<3 { seeds[Int(a[k])] = true; seeds[Int(b[k])] = true } }
        }
        return settled(y, patch: region(around: seeds, fixed: fixed, neighbours: neighbours, rings: settlingRings),
                       triangles: triangles, neighbours: neighbours, onto: surface)
    }

    static let bridgeStretch = 2.0

    /// Per axis, D's outer wall's extent over P's above the cut, heights from the cut.
    static func slackScale(puffed: ShellWalls.Wall, deflated: ShellWalls.Wall, cut: Double) -> SIMD3<Double> {
        func extent(_ wall: ShellWalls.Wall) -> SIMD3<Double> {
            wall.vertices.reduce(SIMD3<Double>(0, 0, cut)) { SIMD3(Swift.max($0.x, abs($1.x)), Swift.max($0.y, abs($1.y)), Swift.max($0.z, $1.z)) }
        }
        let (from, to) = (extent(puffed), extent(deflated))
        return SIMD3(to.x / from.x, to.y / from.y, (to.z - cut) / (from.z - cut))
    }

    /// D as drawn: each point of P as drawn scaled by `scale` about the cut, then onto D's outer wall `surface` (its
    /// nearest point there), then settled where it bridged a notch (`bridgesSettled`). Where that still leaves a fold
    /// off D (a lobe drawn on the far wall of a slot of D's outline), the sides there are put right from the nearest
    /// points (`sidesRepaired`) and settled again, except where `sidesRepaired` slid. The cut loop stays on the bead.
    static func deflated(from puffedDrawn: [SIMD3<Double>], scale: SIMD3<Double>, cut: Double, stencil: SubdivisionStencil,
                         neighbours: [[Int32]], onto surface: TriangleTree) -> [SIMD3<Double>] {
        let scaled = puffedDrawn.indices.map { v in
            stencil.boundary[v] ? puffedDrawn[v] : SIMD3(puffedDrawn[v].x * scale.x, puffedDrawn[v].y * scale.y, cut + (puffedDrawn[v].z - cut) * scale.z)
        }
        let nearest = rows(scaled.count) { v in stencil.boundary[v] ? scaled[v] : surface.closest(to: scaled[v]).point }
        let settled = bridgesSettled(nearest, from: scaled, triangles: stencil.triangles, fixed: stencil.boundary,
                                     neighbours: neighbours, onto: surface)
        guard let repaired = sidesRepaired(nearest, settled: settled, from: scaled, triangles: stencil.triangles,
                                           fixed: stencil.boundary, neighbours: neighbours, onto: surface) else { return settled }
        var held = stencil.boundary
        for v in repaired.slid { held[v] = true }
        return bridgesSettled(repaired.positions, from: scaled, triangles: stencil.triangles, fixed: held,
                              neighbours: neighbours, onto: surface)
    }

    /// A settled vertex this far off D is in a fold (Treble's slot: 1.5–2.4 mm; elsewhere under 0.7 mm).
    static let foldDepth = 1e-3
    /// Rings around a fold whose rim vertices are looked at.
    static let foldRings = 16
    /// A rim vertex faces across D's thin axis within this (the sine of its normal's angle to the axis's plane).
    static let rimFacing = 0.3
    /// A rim vertex's own point on D lies on a face within 60° of its facing.
    static let rimAgreement = 0.5
    /// A rim vertex whose own point is this far from its nearest point was drawn on the wrong side of a slot.
    static let sideJump = 2e-3
    /// Rings around such vertices that are drawn again from their rim.
    static let sideRings = 24
    static let harmonicSweeps = 2000
    /// Rings around what still spans a gap after that, slid over D.
    static let slideRings = 6

    /// Puts the sides right where a lobe of the scaled P stands into a slot of D's outline: Treble's D has a slot some
    /// 25 mm deep under its middle lobe, 3–4 mm wide, where P's lower lobe reaches 4–8 mm higher, its notch narrow.
    /// The nearest points of that lobe's top (its rim and the sheets beside it, standing in the slot) lie on the slot's
    /// upper wall, so the lobe's top was drawn on the next lobe, its triangles spanning the slot; settling (`settled`)
    /// folded them into a strip with a pointed root, up to 2.4 mm off D. Only the rim tells the side: facing up or
    /// down into the slot, it belongs on the wall facing as it does, whichever is nearer.
    ///
    /// So only where `settled` has vertices over `foldDepth` off D: every rim vertex of the scaled P (facing across
    /// D's thin axis) takes its nearest point of D on a face turned as it is (`rimAgreement`); where, within
    /// `foldRings` of them, that is over `sideJump` from its nearest point, it and `sideRings` rings around are drawn
    /// again.
    /// The rim vertices there go to those points; the others move as the mean of their neighbours' moves from the
    /// scaled P (harmonic, the vertices around held at their nearest points), each then onto D's nearest point on a
    /// face turned as it is on the scaled P. Triangles there whose middle is still more than
    /// `openingTolerance` off D (where the slot ends, wider than P's notch) and `slideRings` around are slid over D
    /// (`slid`), listed in `slid`. Without a fold (Donut, Treble's other waists) it gives nil and `settled` stands.
    static func sidesRepaired(_ nearest: [SIMD3<Double>], settled: [SIMD3<Double>], from scaled: [SIMD3<Double>],
                              triangles: [SIMD3<Int32>], fixed: [Bool], neighbours: [[Int32]],
                              onto surface: TriangleTree) -> (positions: [SIMD3<Double>], slid: [Int])? {
        let folded = rows(settled.count) { v in !fixed[v] && surface.closest(to: settled[v]).distanceSquared > foldDepth * foldDepth }
        guard folded.contains(true) else { return nil }
        var nearFold = [Bool](repeating: false, count: settled.count)
        for v in region(around: folded, fixed: fixed, neighbours: neighbours, rings: foldRings) { nearFold[v] = true }
        let s = surface.vertices
        let faces = surface.triangles.map { t -> SIMD3<Double> in
            let c = simd_cross(s[Int(t.y)] - s[Int(t.x)], s[Int(t.z)] - s[Int(t.x)])
            return simd_length_squared(c) > 0 ? simd_normalize(c) : .zero
        }
        let normals = ShellOpenFit.vertexNormals(scaled, triangles)
        let low = s.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
        let high = s.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
        let span = high - low
        let thin = span.x <= span.y && span.x <= span.z ? 0 : span.y <= span.z ? 1 : 2
        let sided = rows(scaled.count) { v -> SIMD3<Double>? in
            guard !fixed[v], abs(normals[v][thin]) < rimFacing else { return nil }
            let hit = surface.closest(to: scaled[v]) { simd_dot(faces[$0], normals[v]) > rimAgreement }
            return hit.triangle >= 0 ? hit.point : nil
        }
        var seeds = [Bool](repeating: false, count: scaled.count)
        for v in scaled.indices where nearFold[v] { if let p = sided[v], simd_distance(p, nearest[v]) > sideJump { seeds[v] = true } }
        let patch = region(around: seeds, fixed: fixed, neighbours: neighbours, rings: sideRings)
        guard !patch.isEmpty else { return nil }
        var move = zip(nearest, scaled).map { $0 - $1 }
        var free: [Int] = []
        for v in patch { if let p = sided[v] { move[v] = p - scaled[v] } else { free.append(v) } }
        for _ in 0..<harmonicSweeps {
            for v in free {
                let ring = neighbours[v]
                move[v] = ring.reduce(SIMD3<Double>.zero) { $0 + move[Int($1)] } / Double(Swift.max(ring.count, 1))
            }
        }
        var x = nearest
        for v in patch { x[v] = scaled[v] + move[v] }
        let moved = x
        let projected = rows(free.count) { i -> SIMD3<Double> in
            let v = free[i]
            let hit = surface.closest(to: moved[v]) { simd_dot(faces[$0], normals[v]) > 0 }
            return hit.triangle >= 0 ? hit.point : surface.closest(to: moved[v]).point
        }
        for (i, v) in free.enumerated() { x[v] = projected[i] }
        var inPatch = [Bool](repeating: false, count: x.count)
        for v in patch { inPatch[v] = true }
        var spanning = [Bool](repeating: false, count: x.count)
        for t in triangles where inPatch[Int(t.x)] || inPatch[Int(t.y)] || inPatch[Int(t.z)] {
            let middle = (x[Int(t.x)] + x[Int(t.y)] + x[Int(t.z)]) / 3
            if surface.closest(to: middle).distanceSquared > openingTolerance * openingTolerance { for k in 0..<3 { spanning[Int(t[k])] = true } }
        }
        let around = region(around: spanning, fixed: fixed, neighbours: neighbours, rings: slideRings)
        return (slid(x, patch: around, neighbours: neighbours, onto: surface, faces: faces), around)
    }

    /// Rounds of `slideSteps` Jacobi steps halfway to the neighbours' mean, within the plane of the face of D each
    /// vertex lies on, then each onto D's nearest point on a face turned less than 120° from that one: the vertices
    /// stay on D, may turn round the end of a slot, and never jump across it to its far wall.
    static let slideRounds = 40
    static let slideSteps = 3

    /// `patch` slid over D (`slideRounds`); `faces` are the unit normals of `surface`'s triangles.
    static func slid(_ x: [SIMD3<Double>], patch: [Int], neighbours: [[Int32]], onto surface: TriangleTree,
                     faces: [SIMD3<Double>]) -> [SIMD3<Double>] {
        guard !patch.isEmpty else { return x }
        var y = x
        var normal = [SIMD3<Double>](repeating: .zero, count: y.count)
        for v in patch { let hit = surface.closest(to: y[v]); if hit.triangle >= 0 { normal[v] = faces[hit.triangle] } }
        for _ in 0..<slideRounds {
            for _ in 0..<slideSteps {
                let current = y
                for v in patch {
                    let ring = neighbours[v]
                    let d = ring.reduce(SIMD3<Double>.zero) { $0 + current[Int($1)] } / Double(Swift.max(ring.count, 1)) - current[v]
                    y[v] = current[v] + 0.5 * (d - simd_dot(d, normal[v]) * normal[v])
                }
            }
            let (smoothed, facing) = (y, normal)
            let placed = rows(patch.count) { i -> (SIMD3<Double>, SIMD3<Double>)? in
                let v = patch[i], n = facing[v]
                let hit = surface.closest(to: smoothed[v]) { simd_dot(faces[$0], n) > -0.5 }
                return hit.triangle >= 0 ? (hit.point, faces[hit.triangle]) : nil
            }
            for (i, v) in patch.enumerated() { if let (p, n) = placed[i] { y[v] = p; normal[v] = n } }
        }
        return y
    }

    /// The free `seeds` and the free vertices up to `rings` rings around them, in order.
    static func region(around seeds: [Bool], fixed: [Bool], neighbours: [[Int32]], rings: Int) -> [Int] {
        var level = [Int](repeating: Int.max, count: seeds.count)
        var front: [Int32] = []
        for v in seeds.indices where seeds[v] && !fixed[v] { level[v] = 0; front.append(Int32(v)) }
        guard !front.isEmpty else { return [] }
        for ring in 1...Swift.max(rings, 1) {
            var next: [Int32] = []
            for v in front { for j in neighbours[Int(v)] where level[Int(j)] == Int.max && !fixed[Int(j)] { level[Int(j)] = ring; next.append(j) } }
            front = next
        }
        return seeds.indices.filter { level[$0] != Int.max }
    }

    /// `patch` smoothed over the surface: rounds of Jacobi steps halfway to the neighbours' mean, each round ending
    /// with every vertex of the patch put on its nearest point of `surface` where that faces as the vertex does
    /// (elsewhere it keeps the smoothed place). The smoothing shortens what spans or folds off the surface and the
    /// projection keeps the rest on it. Vertices outside the patch stay put.
    static func settled(_ x: [SIMD3<Double>], patch: [Int], triangles: [SIMD3<Int32>], neighbours: [[Int32]],
                        onto surface: TriangleTree) -> [SIMD3<Double>] {
        guard !patch.isEmpty else { return x }
        var y = x
        for _ in 0..<settlingRounds {
            for _ in 0..<settlingSteps {
                let current = y
                for v in patch {
                    let ring = neighbours[v]
                    let mean = ring.reduce(SIMD3<Double>.zero) { $0 + current[Int($1)] } / Double(Swift.max(ring.count, 1))
                    y[v] = current[v] + 0.5 * (mean - current[v])
                }
            }
            let normals = ShellOpenFit.vertexNormals(y, triangles)
            let smoothed = y
            y.withUnsafeMutableBufferPointer { buffer in
                let out = Rows(base: buffer.baseAddress!)
                DiagnosticParallel.perform(iterations: 16) { chunk in
                    for i in stride(from: chunk, to: patch.count, by: 16) {
                        let v = patch[i]
                        let hit = surface.closest(to: smoothed[v])
                        guard hit.triangle >= 0 else { continue }
                        let t = surface.triangles[hit.triangle], s = surface.vertices
                        let face = simd_cross(s[Int(t.y)] - s[Int(t.x)], s[Int(t.z)] - s[Int(t.x)])
                        if simd_length_squared(face) > 0, simd_dot(normals[v], simd_normalize(face)) > 0 { out.base[v] = hit.point }
                    }
                }
            }
        }
        return y
    }

    /// The membrane registered onto `surface` from each of `starts`, keeping the result that lies closest both ways:
    /// the nodes to the surface, and the surface to the membrane. The physics' own pose at an endpoint is one start;
    /// larger poses scaled down are others, as the physics may round off a feature the approved shape keeps
    /// (Treble's eye is a slit at Normal and open beyond it), and every pose holds the same material points.
    static func registered(onto surface: TriangleTree, rest: [SIMD3<Double>], starts: [[SIMD3<Double>]],
                           triangles: [SIMD3<Int32>], fixed: [Bool],
                           cancellation: OpenBalloonFitCancellation?) -> [SIMD3<Double>] {
        let probes = Array(stride(from: 0, to: surface.vertices.count, by: Swift.max(1, surface.vertices.count / 20000)))
        let pleats = Pleats(triangles)
        var results = [(score: Double, positions: [SIMD3<Double>])](repeating: (.infinity, []), count: starts.count)
        results.withUnsafeMutableBufferPointer { buffer in
            let out = Rows(base: buffer.baseAddress!)
            DiagnosticParallel.perform(iterations: starts.count) { k in
                if cancellation?.isCancelled == true { return }
                let x = registerFromRest(rest: rest, start: starts[k], triangles: triangles, fixed: fixed, onto: surface,
                                         stiffnesses: [1, 0.5, 0.25], cancellation: cancellation)
                if cancellation?.isCancelled == true { return }
                var near = x.indices.filter { !fixed[$0] }.map { surface.closest(to: x[$0]).distanceSquared.squareRoot() }
                let tree = TriangleTree(vertices: x, triangles: triangles)
                var cover = probes.map { tree.closest(to: surface.vertices[$0]).distanceSquared.squareRoot() }
                near.sort()
                cover.sort()
                // Each folded pair costs 0.05 mm, so a clean result wins over a slightly closer pleated one.
                let score = near[near.count * 99 / 100] + cover[cover.count * 99 / 100] + 0.1 * (near.last! + cover.last!)
                    + 0.05e-3 * Double(pleats.count(x))
                out.base[k] = (score.isFinite ? score : .infinity, x)
            }
        }
        if cancellation?.isCancelled == true { return starts[0] }
        return results.min { $0.score < $1.score }!.positions
    }

    /// Locally affine non-rigid registration with P as the reference, after Amberg, Romdhani and Vetter (2007),
    /// "Optimal step nonrigid ICP algorithms for surface registration". Every node carries an affine map of the
    /// rest shape near it, starting from `start`'s deformation gradient there, and a stiffness on the differences
    /// between neighbours' maps relaxes round by round. Even stretching, turning and growth of P cost nothing, so a
    /// region the start squeezed (a closed eye) opens again rather than tearing, and a fold forms without fins.
    /// Matches as in `register`: nearest points trusted as far as the surfaces face alike, and surface samples
    /// pulling their nearest node. Held nodes stay where `start` has them.
    static func registerFromRest(rest: [SIMD3<Double>], start: [SIMD3<Double>], triangles: [SIMD3<Int32>], fixed: [Bool],
                                 onto surface: TriangleTree, stiffnesses: [Double], iterations: Int = 4,
                                 cancellation: OpenBalloonFitCancellation? = nil) -> [SIMD3<Double>] {
        let n = rest.count
        // Each side in its own units, centred and scaled to unit spread, so the stiffness means the same for any size.
        func normalisation(_ x: [SIMD3<Double>]) -> (centre: SIMD3<Double>, scale: Double) {
            let centre = x.reduce(SIMD3<Double>.zero, +) / Double(n)
            return (centre, Swift.max((x.reduce(0) { $0 + simd_distance_squared($1, centre) } / Double(n)).squareRoot(), 1e-9))
        }
        let (restCentre, restScale) = normalisation(rest), (centre, scale) = normalisation(start)
        let v = rest.map { ($0 - restCentre) / restScale }, y = start.map { ($0 - centre) / scale }
        var neighbours = [Set<Int>](repeating: [], count: n)
        for t in triangles {
            for k in 0..<3 { neighbours[Int(t[k])].insert(Int(t[(k + 1) % 3])); neighbours[Int(t[(k + 1) % 3])].insert(Int(t[k])) }
        }
        let sorted = neighbours.map { $0.sorted() }
        // Each node's map, as the rows p = x·m[0] + y·m[1] + z·m[2] + m[3]; first the least-squares fit taking its
        // rest one-ring and normal to `start`'s.
        let restNormals = ShellOpenFit.vertexNormals(v, triangles), startNormals = ShellOpenFit.vertexNormals(y, triangles)
        var maps = [[SIMD3<Double>]](repeating: [], count: n)
        for i in 0..<n {
            var moment = simd_double3x3(0), cross = simd_double3x3(0)
            var reach = 0.0, stretch = 0.0
            func add(_ e: SIMD3<Double>, _ f: SIMD3<Double>) {
                moment += simd_double3x3(columns: (e * e.x, e * e.y, e * e.z))
                cross += simd_double3x3(columns: (f * e.x, f * e.y, f * e.z))
            }
            for j in sorted[i] {
                let e = v[j] - v[i], f = y[j] - y[i]
                add(e, f)
                reach += simd_length(e)
                stretch += simd_length(f) / Swift.max(simd_length(e), 1e-12)
            }
            let count = Double(Swift.max(sorted[i].count, 1))
            add(restNormals[i] * reach / count, startNormals[i] * reach / count * stretch / count)
            let map = abs(moment.determinant) > 1e-30 ? cross * moment.inverse : simd_double3x3(diagonal: SIMD3(repeating: 1))
            maps[i] = [map.columns.0, map.columns.1, map.columns.2, y[i] - map * v[i]]
        }
        // The normal equations' lower triangle, 4 unknowns a node, columns node by node: a node's own block, then
        // one block per neighbour after it.
        let size = 4 * n
        var columnStarts = [Int](repeating: 0, count: size + 1)
        var rowIndices: [Int32] = []
        for j in 0..<n {
            for b in 0..<4 {
                columnStarts[4 * j + b] = rowIndices.count
                for a in b..<4 { rowIndices.append(Int32(4 * j + a)) }
                for i in sorted[j] where i > j { for a in 0..<4 { rowIndices.append(Int32(4 * i + a)) } }
            }
        }
        columnStarts[size] = rowIndices.count
        let samples = Array(stride(from: 0, to: surface.vertices.count, by: Swift.max(1, surface.vertices.count / Swift.max(2 * n, 1))))
        let surfaceNormals = ShellOpenFit.vertexNormals(surface.vertices, surface.triangles)
        let free = (0..<n).filter { !fixed[$0] }
        func positions() -> [SIMD3<Double>] {
            (0..<n).map { i in
                let x: SIMD3<Double> = maps[i][0] * v[i].x
                let y: SIMD3<Double> = maps[i][1] * v[i].y
                let z: SIMD3<Double> = maps[i][2] * v[i].z
                let mapped = x + y + z + maps[i][3]
                return centre + scale * mapped
            }
        }
        for stiffness in stiffnesses {
            for _ in 0..<iterations {
                if Task.isCancelled || cancellation?.isCancelled == true { return start }
                let current = positions()
                let normals = ShellOpenFit.vertexNormals(current, triangles)
                var weight = [Double](repeating: 0, count: n)
                var goal = [SIMD3<Double>](repeating: .zero, count: n)
                for i in 0..<n {
                    if fixed[i] { (weight[i], goal[i]) = (100, start[i]); continue }
                    let hit = surface.closest(to: current[i])
                    guard hit.triangle >= 0 else { continue }
                    let t = surface.triangles[hit.triangle], s = surface.vertices
                    let face = simd_cross(s[Int(t.y)] - s[Int(t.x)], s[Int(t.z)] - s[Int(t.x)])
                    let agree = simd_length_squared(face) > 0 ? simd_dot(normals[i], simd_normalize(face)) : 0
                    if agree > 0 { (weight[i], goal[i]) = (agree * agree, hit.point) }
                }
                let tree = TriangleTree(vertices: current, triangles: triangles)
                var pull = [SIMD3<Double>](repeating: .zero, count: n), pulls = [Double](repeating: 0, count: n)
                for k in samples {
                    let point = surface.vertices[k]
                    let hit = tree.closest(to: point)
                    guard hit.triangle >= 0 else { continue }
                    let t = triangles[hit.triangle]
                    let i = Int((0..<3).map { t[$0] }.min { simd_distance_squared(current[Int($0)], point) <
                                                             simd_distance_squared(current[Int($1)], point) }!)
                    let agree = simd_dot(normals[i], surfaceNormals[k])
                    guard !fixed[i], agree > 0 else { continue }
                    pull[i] += agree * agree * point
                    pulls[i] += agree * agree
                }
                let expected = Double(samples.count) / Double(Swift.max(free.count, 1))
                for i in free where pulls[i] > 0 {
                    let reverse = Swift.min(pulls[i] / expected, 1)
                    goal[i] = (weight[i] * goal[i] + reverse * pull[i] / pulls[i]) / (weight[i] + reverse)
                    weight[i] += reverse
                }
                // (stiffness² · L ⊗ I + Σ w d dᵀ) X = Σ w d uᵀ, with d = (rest position, 1) and u the goal.
                let s2 = stiffness * stiffness
                var values = [Double](repeating: 0, count: rowIndices.count)
                var rhs = [[Double]](repeating: [Double](repeating: 0, count: size), count: 3)
                for j in 0..<n {
                    let d = SIMD4(v[j].x, v[j].y, v[j].z, 1), u = (goal[j] - centre) / scale
                    for b in 0..<4 {
                        var slot = columnStarts[4 * j + b]
                        for a in b..<4 {
                            values[slot] = weight[j] * d[a] * d[b] + (a == b ? s2 * Double(sorted[j].count) : 0)
                            slot += 1
                        }
                        for i in sorted[j] where i > j {
                            values[slot + b] = -s2
                            slot += 4
                        }
                        let r = weight[j] * d[b] * u
                        for c in 0..<3 { rhs[c][4 * j + b] = r[c] }
                    }
                }
                guard let solved = solveDefinite(columnStarts: columnStarts, rowIndices: rowIndices, values: values, rhs: rhs) else { break }
                for i in 0..<n { for a in 0..<4 { maps[i][a] = SIMD3(solved[0][4 * i + a], solved[1][4 * i + a], solved[2][4 * i + a]) } }
            }
        }
        return positions()
    }

    /// Solves a sparse symmetric positive definite system, given as its lower triangle, for each right-hand side.
    private static func solveDefinite(columnStarts: [Int], rowIndices: [Int32], values: [Double], rhs: [[Double]]) -> [[Double]]? {
        let size = columnStarts.count - 1
        var starts = columnStarts, rows = rowIndices, values = values
        return starts.withUnsafeMutableBufferPointer { starts in
            rows.withUnsafeMutableBufferPointer { rows in
                values.withUnsafeMutableBufferPointer { values -> [[Double]]? in
                    var attributes = SparseAttributes_t()
                    attributes.triangle = SparseLowerTriangle
                    attributes.kind = SparseSymmetric
                    let structure = SparseMatrixStructure(rowCount: Int32(size), columnCount: Int32(size), columnStarts: starts.baseAddress!,
                                                          rowIndices: rows.baseAddress!, attributes: attributes, blockSize: 1)
                    let factor = SparseFactor(SparseFactorizationCholesky, SparseMatrix_Double(structure: structure, data: values.baseAddress!))
                    defer { SparseCleanup(factor) }
                    guard factor.status == SparseStatusOK else { return nil }
                    return rhs.map { b in
                        var b = b, x = [Double](repeating: 0, count: size)
                        b.withUnsafeMutableBufferPointer { b in
                            x.withUnsafeMutableBufferPointer { x in
                                SparseSolve(factor, DenseVector_Double(count: Int32(size), data: b.baseAddress!),
                                            DenseVector_Double(count: Int32(size), data: x.baseAddress!))
                            }
                        }
                        return x
                    }
                }
            }
        }
    }

    /// The open loops of a mesh, each as its vertices in order.
    static func loops(_ vertices: [SIMD3<Double>], _ triangles: [SIMD3<Int32>]) -> [[Int32]] {
        var directed = Set<SIMD2<Int32>>()
        for t in triangles { directed.insert([t.x, t.y]); directed.insert([t.y, t.z]); directed.insert([t.z, t.x]) }
        // Boundary edges in triangle order, so the loops and where each starts do not follow the set's hashing.
        var next: [Int32: Int32] = [:], starts: [Int32] = []
        for t in triangles {
            for e in [SIMD2(t.x, t.y), SIMD2(t.y, t.z), SIMD2(t.z, t.x)] where !directed.contains([e.y, e.x]) {
                next[e.x] = e.y
                starts.append(e.x)
            }
        }
        var result: [[Int32]] = []
        var visited = Set<Int32>()
        for start in starts where !visited.contains(start) {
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
