import Foundation
import simd

/// Track passage through the gas cap only. The membrane contacts, including
/// the walls of a ring or eye, must never reclassify a wrapped body.
final class DynamicsMouth {
    private typealias V = DynamicsPoint
    private struct Cap {
        let origin, inward: V
        let radius: Double
        let planes: [(normal: V, offset: Double)]

        init?(_ points: [V]) {
            guard points.count >= 3 else { return nil }
            let centre = points.reduce(V.zero, +) / Double(points.count)
            let ring = points.map { $0 - centre }
            // AssetShell and RingGrid follow the boundary edges of the
            // outward-oriented skin. The reverse loop closes the gas chamber.
            var area = V.zero
            for i in ring.indices { area += simd_cross(ring[i], ring[(i+1) % ring.count]) }
            guard simd_length_squared(area) > 0 else { return nil }
            let n = simd_normalize(area)
            origin = centre
            inward = n
            radius = ring.reduce(0) { max($0, simd_length($1)) }
            // Project the slightly non-planar roll onto its area plane.
            var edges = [(V, Double)]()
            for i in ring.indices {
                let edge = simd_cross(ring[(i+1) % ring.count] - ring[i], n)
                guard simd_length_squared(edge) > 0 else { continue }
                let side = simd_normalize(edge)
                edges.append((side, simd_dot(side, ring[i])))
            }
            guard edges.count >= 3 else { return nil }
            planes = edges
        }

        func fits(_ p: V, radius: Double = 0) -> Bool {
            planes.allSatisfy { simd_dot($0.normal, p) + radius <= $0.offset }
        }

        /// The volume integral uses the cap centre as its origin. Triangles
        /// closing a clipped solid on the plane contribute zero, even for a
        /// non-convex imported mesh with several disjoint sections.
        func section(_ body: DynamicsBody, at p: V, rotation q: simd_quatd) -> Double? {
            let depth = simd_dot(p, inward)
            guard abs(depth) <= body.radius, simd_length_squared(p) <= pow(radius + body.radius, 2) else { return nil }
            switch body.shape {
            case .sphere(let r):
                guard fits(p, radius: sqrt(max(0, r*r - depth*depth))) else { return nil }
                let h = r + depth
                return Double.pi * h*h * (r - h/3)
            case .box(let half):
                let n = q.inverse.act(inward)
                guard abs(depth) <= simd_dot(simd_abs(n), half) else { return nil }
                let vertices = (0..<8).map { i -> V in
                    V(i & 1 == 0 ? -half.x : half.x, i & 2 == 0 ? -half.y : half.y,
                      i & 4 == 0 ? -half.z : half.z)
                }
                return clipped(vertices, Self.boxFaces, p, q)
            case .mesh(let vertices, let faces):
                return clipped(vertices, faces, p, q)
            }
        }

        private static let boxFaces: [DynamicsTriangle] = [
            [0,2,3],[0,3,1], [4,5,7],[4,7,6], [0,1,5],[0,5,4],
            [2,6,7],[2,7,3], [0,4,6],[0,6,2], [1,3,7],[1,7,5]
        ]

        private func clipped(_ vertices: [V], _ faces: [DynamicsTriangle], _ p: V, _ q: simd_quatd) -> Double? {
            let x = vertices.map { p + q.act($0) }
            let d = x.map { simd_dot($0, inward) }
            var sum = 0.0, cut = false
            var polygon = [V]()
            polygon.reserveCapacity(4)
            for face in faces {
                let i = Int(face.x), j = Int(face.y), k = Int(face.z)
                if max(d[i], d[j], d[k]) <= 0 { continue }
                if min(d[i], d[j], d[k]) > 0 {
                    sum += simd_dot(x[i], simd_cross(x[j], x[k]))
                    continue
                }
                polygon.removeAll(keepingCapacity: true)
                var a = k
                for b in [i,j,k] {
                    if (d[a] > 0) != (d[b] > 0) {
                        let u = d[a] / (d[a] - d[b])
                        let point = x[a] + u * (x[b] - x[a])
                        guard fits(point) else { return nil }
                        polygon.append(point)
                        cut = true
                    }
                    if d[b] > 0 { polygon.append(x[b]) }
                    a = b
                }
                for b in 2..<polygon.count {
                    sum += simd_dot(polygon[0], simd_cross(polygon[b-1], polygon[b]))
                }
            }
            return cut ? abs(sum) / 6 : nil
        }
    }

    private struct Sample {
        let position: V
        let rotation: simd_quatd
        let inside: UUID?
        let occupied: Double
    }

    private var samples = [UUID: Sample]()
    private var ring = [V]()
    private var cap: Cap?

    func remove(_ id: UUID) { samples[id] = nil }

    func occupied(_ shell: DynamicsShell, bodies: [DynamicsBody]) -> Double {
        guard !bodies.isEmpty else { ring = []; cap = nil; return 0 }
        let previous = cap
        let moved = ring.count != shell.mouth.count || ring.indices.contains {
            ring[$0] != shell.positions[Int(shell.mouth[$0])]
        }
        let oldRing = ring
        if moved {
            ring = shell.mouth.map { shell.positions[Int($0)] }
            cap = Cap(ring)
        }
        var total = 0.0
        for body in bodies {
            let old = samples[body.id]
            if !moved, let old, old.position == body.position, old.rotation.vector == body.rotation.vector,
               old.inside == body.inside {
                total += old.occupied
                continue
            }
            var displaced = body.inside == shell.id ? body.volume : 0
            if let cap, body.inside == nil || body.inside == shell.id {
                let p = body.position - cap.origin
                let depth = simd_dot(p, cap.inward)
                let part = cap.section(body, at: p, rotation: body.rotation)
                if let old, let previous {
                    let start = old.position - previous.origin
                    let before = simd_dot(start, previous.inward)
                    if (before <= 0 && depth > 0 && body.inside == nil) ||
                       (before >= 0 && depth < 0 && body.inside == shell.id) {
                        let u = before / (before - depth)
                        let point = start + u * (p - start)
                        let opening = moved ? Cap(zip(oldRing, ring).map { $0 + u * ($1 - $0) }) : cap
                        if let opening, opening.fits(point),
                           opening.section(body, at: point, rotation: simd_slerp(old.rotation, body.rotation, u)) != nil,
                           !crossesWall(shell, from: start + cap.origin, to: body.position) {
                            body.inside = depth > 0 ? shell.id : nil
                            displaced = depth > 0 ? body.volume : 0
                        }
                    }
                } else if part != nil && depth != 0 {
                    // Restore a saved partial insertion from geometry. An open
                    // surface winding test is ambiguous next to the lip.
                    body.inside = depth > 0 ? shell.id : nil
                }
                if let part, depth == 0 || (depth > 0) == (body.inside == shell.id) {
                    displaced = min(body.volume, part)
                }
            }
            samples[body.id] = Sample(position: body.position, rotation: body.rotation,
                                       inside: body.inside, occupied: displaced)
            total += displaced
        }
        return total
    }

    /// A single large edit may straddle both the cap and a real wall. Test
    /// the centre segment only on an otherwise valid cap transition.
    private func crossesWall(_ shell: DynamicsShell, from start: V, to end: V) -> Bool {
        let delta = end - start
        for t in shell.triangles {
            let a = shell.positions[Int(t.x)]
            let e = shell.positions[Int(t.y)] - a, f = shell.positions[Int(t.z)] - a
            let h = simd_cross(delta, f)
            let det = simd_dot(e, h)
            if det == 0 { continue }
            let offset = start - a
            let u = simd_dot(offset, h) / det
            if u < 0 || u > 1 { continue }
            let g = simd_cross(offset, e)
            let v = simd_dot(delta, g) / det
            if v < 0 || u + v > 1 { continue }
            let time = simd_dot(f, g) / det
            if time >= 0 && time <= 1 { return true }
        }
        return false
    }
}

/// The prescribed part of the rolled lip follows the same fitted frame
/// as the rendered triangles. Its open facets enter contact only. The
/// volume integral and passage test keep the original open mouth.
final class DynamicsRoll {
    typealias V = DynamicsPoint
    struct Source: Sendable {
        let centre: V
        let points: [V]
        let faces: [DynamicsTriangle]
        let clearance: Double
    }

    private let source: Source
    var clearance: Double { source.clearance }
    private let reference: [V]
    private let weights: [Double]
    private let id: UUID
    private let radius: Double
    private typealias Pose = (rotation: simd_quatd, position: V)
    private var motion: (from: Pose, to: Pose)?
    private var prepared = false

    // Neither the kinematic proxy nor its index is needed until a movable
    // object reaches this neighbourhood. A fixed body's inverse mass and
    // inverse inertia are zero, independent of the initializer's placeholders.
    private lazy var shape = DynamicsBody(id: id, shape: .mesh(vertices: source.points, triangles: source.faces),
                                          position: source.centre, mass: 1, inertia: V(repeating: 1), fixed: true)
    private lazy var mesh = ContactMesh(vertices: source.points, triangles: source.faces, needsExterior: false)

    init(_ source: Source, shell: DynamicsShell) {
        self.source = source
        reference = shell.mouth.map { shell.rest[Int($0)] }
        weights = Array(repeating: 1, count: reference.count)
        id = shell.id
        radius = source.points.reduce(0) { max($0, simd_length($1)) }
    }

    func begin(_ shell: DynamicsShell, _ bodies: [DynamicsBody]) {
        motion = nil
        prepared = false
        guard bodies.contains(where: { $0.inverseMass > 0 }),
              shell.mouth.allSatisfy({ shell.inverseMass[Int($0)] == 0 }) else { return }
        func fit(_ points: [V]) -> Pose? {
            let x = shell.mouth.map { points[Int($0)] }
            guard let (q,t) = DynamicsFit.poseChange(from: reference, to: x, weights: weights) else { return nil }
            return (q, q.act(source.centre) + t)
        }
        guard let start = fit(shell.previous), let end = fit(shell.positions) else { return }
        motion = (start,end)
    }

    func support(near body: DynamicsBody) -> (DynamicsBody, ContactMesh)? {
        // Another contact can move the obstacle into range during this step.
        guard let (start,end) = motion, body.inverseMass > 0 else { return nil }
        let travel = simd_distance(start.position,end.position) + simd_distance(body.previousPosition,body.position)
        let reach = body.radius + radius + travel + clearance
        guard simd_distance_squared(body.position,end.position) <= reach * reach else { return nil }
        if !prepared {
            shape.previousRotation = start.rotation
            shape.previousPosition = start.position
            shape.rotation = end.rotation
            shape.position = end.position
            mesh.begin(shape)
            prepared = true
        }
        return (shape,mesh)
    }
}
