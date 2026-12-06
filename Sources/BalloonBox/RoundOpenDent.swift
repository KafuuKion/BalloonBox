import Foundation
import simd

/// Round v11 dented where props press (BX-42 contact step two, BB-D38), by the solver Donut and Treble dent with
/// (`ShellDent`, BB-D36).
///
/// The dent needs a 3D membrane: the axisymmetric one turned about its axis, as `--offscreen-shell-check` turns it and
/// finds the two within 0.4 mm of each other up to past MAX. Its rings are the meridian's nodes and its segments every
/// fourth drawn column, so each of its nodes is a vertex of the drawn outer wall: display ring 2j above the rolled lip
/// is meridian node j (`displayMeridian` puts its Catmull–Rom points between nodes), and every drawn ring is turned at
/// the same column angles. A dent's node moves are carried to the drawn grid as the drawn meridian carries the nodes:
/// Catmull–Rom along the meridian, and the same around. The rolled lip stays as drawn: the attachment ring below it is
/// fixed, and the neck above it is solved with the rest of the wall (BX-53).
extension RoundOpenInflation {
    /// Drawn columns per segment of the dent membrane.
    static let dentColumnStride = 4

    var dentSegments: Int { columnCount / Self.dentColumnStride }

    /// The solve keeps each node above the floor (BB-D49), but the drawn rings and columns between nodes follow a
    /// Catmull–Rom curve through them, which dips past the nodes where the wall turns up off the floor: by up to about a
    /// sixteenth of the next node's rise at the ring between two nodes, a fourteenth at a column. Such a vertex is lifted
    /// back smoothly: its height `d` over the floor becomes `floorGap + s·exp((d − floorBand)/s)`, s = floorBand −
    /// floorGap. That is `d` itself from `floorBand` up, never below `d` and rising with it, so where the wall lies on the
    /// floor its drawn rings keep their shape squeezed into the band, a few hundredths of a millimetre, rather than cut off
    /// flat.
    static let floorGap = 1e-5
    static let floorBand = 5e-5

    /// How far a drawn vertex `d` metres over the floor is lifted along its normal; zero from `floorBand` up.
    static func floorLift(_ d: Double) -> Double {
        guard d < floorBand else { return 0 }
        let span = floorBand - floorGap
        return floorGap + span * exp((d - floorBand) / span) - d
    }

    /// The dent membrane: the stress-free meridian (P) turned at every `dentColumnStride`-th column angle; ring j is
    /// meridian node j (ring 0 the fixed attachment), the last node the pole; the triangles of each ring band take
    /// their element's stiffness, as the shell check builds it.
    func dentShell() -> InflationShell {
        let m = dentSegments, rings = membrane.nodeCount - 1
        let rest = dentPositions(membrane.rest)
        let pole = Int32(rest.count - 1)
        var triangles: [SIMD3<Int32>] = [], stiffness: [Double] = []
        triangles.reserveCapacity(2 * rings * m)
        func node(_ j: Int, _ k: Int) -> Int32 { Int32(j * m + k % m) }
        for j in 0..<rings {
            for k in 0..<m {
                if j < rings - 1 {
                    triangles += [[node(j, k), node(j, k + 1), node(j + 1, k)], [node(j, k + 1), node(j + 1, k + 1), node(j + 1, k)]]
                    stiffness += [membrane.stiffness[j], membrane.stiffness[j]]
                } else {
                    triangles.append([node(j, k), node(j, k + 1), pole])
                    stiffness.append(membrane.stiffness[j])
                }
            }
        }
        return InflationShell(rest: rest, triangles: triangles, fixed: rest.indices.map { $0 < m },
                              capCentre: [0, 0, membrane.restZ[0]], stiffness: stiffness, limit: membrane.material.limit)
    }

    /// The dent membrane's nodes for a meridian state (handoff axes, mouth at the origin).
    func dentPositions(_ state: InflationMembrane.State) -> [SIMD3<Double>] {
        let angles = Swift.stride(from: 0, to: columnCount, by: Self.dentColumnStride).map { columns[$0] }
        var positions: [SIMD3<Double>] = []
        positions.reserveCapacity((state.r.count - 1) * angles.count + 1)
        for j in 0..<(state.r.count - 1) {
            for angle in angles { positions.append([state.r[j] * cos(angle), state.r[j] * sin(angle), state.z[j]]) }
        }
        positions.append([0, 0, state.z.last!])
        return positions
    }

    /// The physics' nodes at a taut pose (the axisymmetric equilibrium turned); nil while slack.
    func dentPhysics(_ pose: Pose) -> [SIMD3<Double>]? {
        pose.equilibrium.map { dentPositions($0.state) }
    }

    /// Per dent node, its vertex in `mesh`'s outer wall.
    var dentDrawnVertices: [Int] {
        let n = columnCount, m = dentSegments
        var vertices = (0..<(membrane.nodeCount - 1)).flatMap { j in
            (0..<m).map { k in (lipRingCount + Self.ringSubdivision * j) * n + k * Self.dentColumnStride }
        }
        vertices.append(ringCount * n)
        return vertices
    }

    /// `undented` (this model's `mesh` at the dent's gas, moved by `mouth`) with the dent nodes moved by `dent` (handoff
    /// axes), kept outside `obstacles` (handoff axes, mouth at the origin) and above `floor` (the same frame, BB-D49).
    /// Both walls move alike: the wall keeps its undented thickness, as Donut's and Treble's do. A drawn vertex the
    /// interpolation leaves inside a box or sphere is put a hundredth of a millimetre outside it; one it leaves at or
    /// under the floor is lifted (`floorLift`). Each moved normal turns as the outer wall turns there, so the undented
    /// part of the wall keeps its normals exactly.
    func dentedMesh(_ undented: PhotoMesh, mouth: SIMD3<Float>, dent: [SIMD3<Double>],
                    outside obstacles: [ShellDent.Obstacle], floor: ShellDent.Floor? = nil) -> PhotoMesh {
        let n = columnCount, m = dentSegments, s = Self.dentColumnStride, rings = membrane.nodeCount - 1
        let lipRings = lipRingCount, count = ringCount, wallSize = count * n + 1, pole = rings * m
        guard dent.count == pole + 1, undented.positions.count == 2 * wallSize, var normals = undented.normals else { return undented }
        func node(_ j: Int, _ k: Int) -> SIMD3<Double> { j >= rings ? dent[pole] : dent[j * m + (k % m + m) % m] }
        func weights(_ t: Double) -> SIMD4<Double> {
            let t2 = t * t, t3 = t2 * t
            return 0.5 * SIMD4(-t3 + 2 * t2 - t, 3 * t3 - 5 * t2 + 2, -3 * t3 + 4 * t2 + t, t3 - t2)
        }
        // Along the meridian, per segment: the display rings' Catmull–Rom points between nodes, ends clamped.
        let displayRings = Self.membraneRingCount
        var along = [SIMD3<Double>](repeating: .zero, count: displayRings * m)
        for r in 0..<displayRings {
            let i = r / Self.ringSubdivision
            let w = weights(Double(r % Self.ringSubdivision) / Double(Self.ringSubdivision))
            for k in 0..<m {
                along[r * m + k] = w[0] * node(Swift.max(i - 1, 0), k) + w[1] * node(i, k) + w[2] * node(i + 1, k)
                    + w[3] * node(Swift.min(i + 2, rings), k)
            }
        }
        // Around, per drawn column; app axes (Y up) from the handoff's (Z up).
        func app(_ v: SIMD3<Double>) -> SIMD3<Float> { SIMD3<Float>(Float(v.x), Float(v.z), Float(-v.y)) }
        func handoff(_ p: SIMD3<Float>) -> SIMD3<Double> { let q = SIMD3<Double>(p - mouth); return [q.x, -q.z, q.y] }
        let around = (0..<s).map { weights(Double($0) / Double(s)) }
        var positions = undented.positions
        var changed = [Bool](repeating: false, count: wallSize)
        let bounds = obstacles.map { $0.bounds }
        func place(_ v: Int, _ move: SIMD3<Double>) {
            guard move != .zero else { return }
            var p = positions[v] + app(move)
            let h = handoff(p)
            var kept = h
            for (o, obstacle) in obstacles.enumerated()
            where simd_reduce_max(bounds[o].lower - kept) <= 0 && simd_reduce_max(kept - bounds[o].upper) <= 0 {
                kept = obstacle.keepingOutside(kept)
            }
            // The floor holds up only a wall standing clear of it undented, as the solve holds up only such nodes.
            let floored = floor.flatMap { $0.distance(handoff(positions[v])) > ShellDent.reach ? $0 : nil }
            if let floored { kept += Self.floorLift(floored.distance(kept)) * floored.normal }
            if kept != h { p = app(kept) + mouth }
            let shift = p - positions[v]
            guard shift != .zero else { return }
            positions[v] = p
            positions[wallSize + v] += shift
            // The inner wall keeps its undented offset, which a wall bent over onto the floor may turn under the outer.
            if let floored {
                let lift = Self.floorLift(floored.distance(handoff(positions[wallSize + v])))
                if lift > 0 { positions[wallSize + v] += app(lift * floored.normal) }
            }
            changed[v] = true
        }
        for r in 0..<displayRings {
            let row = (lipRings + r) * n
            for c in 0..<n {
                let k = c / s, w = around[c % s]
                let base = r * m
                place(row + c, w[0] * along[base + (k + m - 1) % m] + w[1] * along[base + k] + w[2] * along[base + (k + 1) % m]
                    + w[3] * along[base + (k + 2) % m])
            }
        }
        place(count * n, dent[pole])

        // Normals: turned by the outer wall's own turn at the vertex, from central differences as the mesh takes them.
        let before = undented.positions
        func turned(_ normal: SIMD3<Float>, _ a: Int, _ b: Int, _ up: Int, _ down: Int) -> SIMD3<Float> {
            func cross(_ x: [SIMD3<Float>]) -> SIMD3<Double> {
                simd_cross(SIMD3<Double>(x[a]) - SIMD3<Double>(x[b]), SIMD3<Double>(x[up]) - SIMD3<Double>(x[down]))
            }
            let c0 = cross(before), c1 = cross(positions)
            let l0 = simd_length(c0), l1 = simd_length(c1)
            guard l0 > 0, l1 > 0 else { return normal }
            return SIMD3<Float>(simd_quatd(from: c0 / l0, to: c1 / l1).act(SIMD3<Double>(normal)))
        }
        for k in Swift.max(lipRings - 1, 0)..<count {
            for j in 0..<n {
                let v = k * n + j, a = k * n + (j + 1) % n, b = k * n + (j + n - 1) % n
                let up = k + 1 < count ? (k + 1) * n + j : count * n, down = Swift.max(k - 1, 0) * n + j
                guard changed[v] || changed[a] || changed[b] || changed[up] || changed[down] else { continue }
                normals[v] = turned(normals[v], a, b, up, down)
                normals[wallSize + v] = -normals[v]
            }
        }
        let top = count * n
        if (0..<n).contains(where: { changed[(count - 1) * n + $0] }) || changed[top] {
            func fan(_ x: [SIMD3<Float>]) -> SIMD3<Double> {
                (0..<n).reduce(SIMD3<Double>.zero) { sum, j in
                    let p = SIMD3<Double>(x[top])
                    return sum + simd_cross(SIMD3<Double>(x[(count - 1) * n + j]) - p, SIMD3<Double>(x[(count - 1) * n + (j + 1) % n]) - p)
                }
            }
            let c0 = fan(before), c1 = fan(positions)
            if simd_length(c0) > 0, simd_length(c1) > 0 {
                normals[top] = SIMD3<Float>(simd_quatd(from: simd_normalize(c0), to: simd_normalize(c1)).act(SIMD3<Double>(normals[top])))
                normals[wallSize + top] = -normals[top]
            }
        }
        var mesh = PhotoMesh(positions: positions, indices: undented.indices, normals: normals)
        mesh.reversesWinding = undented.reversesWinding
        // The dent's own stretch is a few per cent at most; the wall keeps the undented thickness.
        mesh.wallThickness = undented.wallThickness
        return mesh
    }
}
