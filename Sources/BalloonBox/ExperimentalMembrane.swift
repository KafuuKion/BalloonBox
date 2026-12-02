import Foundation
import RealityKit
import simd

struct MembraneContact: Codable, Equatable, Sendable {
    let obstacleID: UUID
    let fraction: Double
    let witnessFraction: Double
    let point: MembranePoint
    let penetration: Double
    let residual: Double

    fileprivate var isValid: Bool {
        (0...1).contains(fraction) && (fraction...1).contains(witnessFraction) &&
            point.indices.allSatisfy { point[$0].isFinite } &&
            penetration.isFinite && penetration > 0 && residual.isFinite && residual >= 0
    }
}

struct MembraneSnapshot {
    struct Display: Equatable {
        let mesh: PhotoMesh
        let usesHeartDisplay: Bool

        @MainActor
        func makeMesh() throws -> MeshResource {
            try MembraneSnapshot.makeMesh(mesh)
        }
    }

    let positions: [SIMD3<Float>]
    let indices: [UInt32]
    let displayMesh: PhotoMesh
    let usesHeartDisplay: Bool
    let rmsDisplacement: Double
    let maximumDisplacement: Double
    let stepCount: Int
    let contact: MembraneContact?

    var display: Display { .init(mesh: displayMesh, usesHeartDisplay: usesHeartDisplay) }

    @MainActor
    func makeMesh() throws -> MeshResource {
        try Self.makeMesh(PhotoMesh(positions: positions, indices: indices))
    }

    #if BALLOONBOX_OFFSCREEN
    @MainActor
    func makeDisplayMesh() throws -> MeshResource {
        try display.makeMesh()
    }
    #endif

    @MainActor
    private static func makeMesh(_ geometry: PhotoMesh) throws -> MeshResource {
        let positions = geometry.positions
        let indices = geometry.indices
        var descriptor = MeshDescriptor(name: "Experimental membrane")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(geometry.normals ?? vertexNormals(positions, indices: indices))
        descriptor.primitives = .triangles(indices)
        return try MeshResource.generate(from: [descriptor])
    }

    private static func vertexNormals(_ positions: [SIMD3<Float>], indices: [UInt32]) -> [SIMD3<Float>] {
        var normals = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            let normal = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            normals[a] += normal
            normals[b] += normal
            normals[c] += normal
        }
        return normals.map { simd_length_squared($0) > 0 ? simd_normalize($0) : [0, 1, 0] }
    }
}

struct MembranePlatform {
    let id: UUID
    let motion: MembraneRigidMotion
    let solids: [MembraneSolid]
}

struct ExperimentalMembrane {
    struct Checkpoint: Codable, Equatable, Sendable {
        let points: [MembranePoint]
        let velocity: [MembranePoint]
        let steps: Int
        let contact: MembraneContact?

        var isValid: Bool {
            let pointCount = ExperimentalMembrane.topology.rest.count
            return points.count == pointCount && velocity.count == pointCount &&
                points.allSatisfy(Self.isFinite) && velocity.allSatisfy(Self.isFinite) &&
                steps >= 0 && (contact == nil || (steps > 0 && contact?.isValid == true))
        }

        private static func isFinite(_ point: MembranePoint) -> Bool {
            point.x.isFinite && point.y.isFinite && point.z.isFinite
        }
    }

    private enum CheckpointError: Error { case invalidContents }

    private struct Topology {
        let rest: [MembranePoint]
        let faces: [SIMD3<Int>]
        let indices: [UInt32]
        let pinned: [Bool]
        let links: [Link]

        struct Link {
            let a: Int
            let b: Int
            let length: Double
            let stiffness: Double
        }

        init() {
            let phi = (1 + sqrt(5.0)) / 2
            var points: [MembranePoint] = [
                [-1, phi, 0], [1, phi, 0], [-1, -phi, 0], [1, -phi, 0],
                [0, -1, phi], [0, 1, phi], [0, -1, -phi], [0, 1, -phi],
                [phi, 0, -1], [phi, 0, 1], [-phi, 0, -1], [-phi, 0, 1],
            ]
            points = points.map { simd_normalize($0) }
            var faces: [SIMD3<Int>] = [
                [0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11],
                [1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
                [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9],
                [4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1],
            ]
            for _ in 0..<2 {
                var midpoints: [SIMD2<Int>: Int] = [:]
                func midpoint(_ a: Int, _ b: Int) -> Int {
                    let key = SIMD2(min(a, b), max(a, b))
                    if let index = midpoints[key] { return index }
                    let index = points.count
                    points.append(simd_normalize(points[a] + points[b]))
                    midpoints[key] = index
                    return index
                }
                faces = faces.flatMap { face -> [SIMD3<Int>] in
                    let a = face.x, b = face.y, c = face.z
                    let d = midpoint(a, b), e = midpoint(b, c), f = midpoint(c, a)
                    return [[a, d, f], [b, e, d], [c, f, e], [d, e, f]]
                }
            }
            var adjacent: [SIMD2<Int>: [Int]] = [:]
            for face in faces {
                for (a, b, opposite) in [(face.x, face.y, face.z), (face.y, face.z, face.x), (face.z, face.x, face.y)] {
                    adjacent[SIMD2(min(a, b), max(a, b)), default: []].append(opposite)
                }
            }
            let edges = adjacent.keys.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
            var links: [Link] = []
            for edge in edges {
                let a = edge.x, b = edge.y
                links.append(Link(a: a, b: b, length: simd_distance(points[a], points[b]), stiffness: 160))
                if let opposite = adjacent[edge], opposite.count == 2 {
                    let c = opposite[0], d = opposite[1]
                    links.append(Link(a: c, b: d, length: simd_distance(points[c], points[d]), stiffness: 32))
                }
            }
            self.rest = points
            self.faces = faces
            self.indices = faces.flatMap { [UInt32($0.x), UInt32($0.y), UInt32($0.z)] }
            self.pinned = points.map { $0.x > 0.70 }
            self.links = links
        }
    }

    private struct Constraint {
        let face: SIMD3<Int>
        let weights: MembranePoint
        let plane: MembranePlane
        let depth: Double
    }

    private static let topology = Topology()
    private static let restVolume = volumeGradient(topology.rest).volume
    private let radius: Double
    private let display: MembraneDisplay?
    private var points = topology.rest
    private var velocity = [MembranePoint](repeating: .zero, count: topology.rest.count)
    private var steps = 0
    private var contact: MembraneContact?

    @MainActor
    init(radius: Double, size: SIMD3<Float>? = nil) {
        self.radius = radius
        if let size, let geometry = HeartPreviewMesh.previewGeometry {
            display = MembraneDisplay(geometry: geometry, size: size, cage: Self.topology.rest, faces: Self.topology.faces)
        } else {
            display = nil
        }
    }

    var checkpoint: Checkpoint {
        Checkpoint(points: points, velocity: velocity, steps: steps, contact: contact)
    }

    mutating func restore(_ checkpoint: Checkpoint) throws {
        guard checkpoint.isValid,
              checkpoint.points.allSatisfy({ simd_length_squared(SIMD3<Float>($0 * radius)).isFinite }),
              checkpoint.velocity.allSatisfy({ simd_length_squared($0).isFinite }) else {
            throw CheckpointError.invalidContents
        }
        points = checkpoint.points
        velocity = checkpoint.velocity
        steps = checkpoint.steps
        contact = checkpoint.contact
    }

    func snapshot(reusing previous: MembraneSnapshot? = nil) -> MembraneSnapshot {
        let displacement = zip(points, Self.topology.rest).map { ($0 - $1) * radius }
        let squared = displacement.map { simd_length_squared($0) }
        let positions = points.map { SIMD3<Float>($0 * radius) }
        let visual: PhotoMesh
        if let previous, previous.positions == positions {
            visual = previous.displayMesh
        } else {
            visual = display?.mesh(displacement: displacement) ?? PhotoMesh(positions: positions, indices: Self.topology.indices)
        }
        return MembraneSnapshot(positions: positions, indices: Self.topology.indices, displayMesh: visual,
                                usesHeartDisplay: display != nil,
                                rmsDisplacement: sqrt(squared.reduce(0, +) / Double(points.count)),
                                maximumDisplacement: sqrt(squared.max() ?? 0), stepCount: steps, contact: contact)
    }

    mutating func advance(from start: MembranePose, to end: MembranePose, duration: Double,
                          platforms: [MembranePlatform]) {
        let initial = points
        let trial = prediction(after: duration)
        let worldStart = initial.map { start.world(radius * $0) }
        let worldTrial = trial.map { end.world(radius * $0) }
        let bodyMotion = MembraneRigidMotion(start: start, end: end)
        var earliest: (platform: MembranePlatform, hit: MembraneSweepHit)?
        let sweepBounds = membraneSweepBounds(points: worldStart, targets: worldTrial)
        for platform in platforms where platform.motion.start != platform.motion.end {
            for solid in platform.solids {
                for edge in solid.edges {
                    guard let hit = sweepMembraneEdge(solid.vertices[edge.a], solid.vertices[edge.b], motion: platform.motion,
                                                     points: worldStart, targets: worldTrial, faces: Self.topology.faces,
                                                     bounds: sweepBounds),
                          earliest.map({ hit.first.fraction < $0.hit.first.fraction }) ?? true else { continue }
                    earliest = (platform, hit)
                }
            }
        }

        if let (platform, hit) = earliest {
            let fraction = hit.inside.fraction
            let samplePose = bodyMotion.pose(fraction)
            let predicted = zip(worldStart, worldTrial).map { $0 + fraction * ($1 - $0) }
            let membraneLocal = predicted.map { samplePose.local($0) / radius }
            let elapsed = duration * fraction
            let response = correct(membraneLocal, body: samplePose, platforms: platforms, fraction: fraction)
            accept(response.points, elapsed: elapsed)
            if response.penetration > 0 {
                contact = MembraneContact(obstacleID: platform.id, fraction: hit.first.fraction,
                                          witnessFraction: fraction, point: hit.first.point,
                                          penetration: response.penetration, residual: response.residual)
            }
            let remaining = duration - elapsed
            let endpoint = correct(prediction(after: remaining), body: end, platforms: platforms, fraction: 1)
            accept(endpoint.points, elapsed: remaining)
        } else {
            let endpoint = correct(trial, body: end, platforms: platforms, fraction: 1)
            accept(endpoint.points, elapsed: duration)
        }
        if steps < Int.max { steps += 1 }
    }

    private func prediction(after dt: Double) -> [MembranePoint] {
        let (volume, gradient) = Self.volumeGradient(points)
        var force = gradient.map { 180 * (Self.restVolume - volume) * $0 }
        for link in Self.topology.links {
            let delta = points[link.b] - points[link.a]
            let length = simd_length(delta)
            guard length > 0 else { continue }
            let spring = delta * (link.stiffness * (length - link.length) / length)
            force[link.a] += spring
            force[link.b] -= spring
        }
        let damping = exp(-5 * dt)
        return points.indices.map { i in
            Self.topology.pinned[i] ? Self.topology.rest[i] : points[i] + (velocity[i] + dt * force[i]) * (dt * damping)
        }
    }

    private mutating func accept(_ prediction: [MembranePoint], elapsed: Double) {
        velocity = zip(prediction, points).map { ($0 - $1) / elapsed }
        points = prediction
    }

    private func correct(_ predicted: [MembranePoint], body: MembranePose, platforms: [MembranePlatform],
                         fraction: Double) -> (points: [MembranePoint], penetration: Double, residual: Double) {
        guard !platforms.isEmpty else { return (predicted, 0, 0) }
        var world = predicted.map { body.world(radius * $0) }
        var penetration = 0.0
        var residual = 0.0
        for platform in platforms {
            let pose = platform.motion.pose(fraction)
            var local = world.map(pose.local)
            for solid in platform.solids {
                let constraints = Self.constraints(local, against: solid)
                guard !constraints.isEmpty else { continue }
                penetration = max(penetration, constraints[0].depth)
                for constraint in constraints {
                    let ids = constraint.face
                    let w = constraint.weights
                    var movable = w
                    for i in 0..<3 where Self.topology.pinned[ids[i]] { movable[i] = 0 }
                    let denominator = simd_dot(w, movable)
                    let depth = -constraint.plane.signedDistance(w.x * local[ids.x] + w.y * local[ids.y] + w.z * local[ids.z])
                    guard depth > 0, denominator > Double.ulpOfOne else { continue }
                    for i in 0..<3 { local[ids[i]] += constraint.plane.normal * (movable[i] * depth / denominator) }
                }
                residual = max(residual, Self.constraints(local, against: solid).first?.depth ?? 0)
            }
            world = local.map(pose.world)
        }
        guard penetration > 0 else { return (predicted, 0, 0) }
        let corrected = world.enumerated().map { Self.topology.pinned[$0.offset] ? Self.topology.rest[$0.offset] : body.local($0.element) / radius }
        return (corrected, penetration, residual)
    }

    private static func constraints(_ points: [MembranePoint], against solid: MembraneSolid) -> [Constraint] {
        let lower = points.reduce(points[0], simd_min)
        let upper = points.reduce(points[0], simd_max)
        guard !(0..<3).contains(where: { upper[$0] < solid.lower[$0] || lower[$0] > solid.upper[$0] }) else { return [] }
        let distances = points.map { point in solid.planes.map { -$0.signedDistance(point) } }
        var constraints: [Constraint] = []
        for face in topology.faces {
            let depths = solid.planes.indices.map { MembranePoint(distances[face.x][$0], distances[face.y][$0], distances[face.z][$0]) }
            if depths.contains(where: { simd_reduce_max($0) <= 0 }) { continue }
            var interior: [MembranePoint] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
            for depth in depths where !interior.isEmpty { interior = clip(interior, by: depth) }
            guard !interior.isEmpty else { continue }
            for i in depths.indices {
                var owned = interior
                for j in depths.indices where j != i && !owned.isEmpty {
                    owned = clip(owned, by: depths[j] - depths[i])
                }
                for weights in owned {
                    let depth = simd_dot(weights, depths[i])
                    if depth > 0 { constraints.append(Constraint(face: face, weights: weights, plane: solid.planes[i], depth: depth)) }
                }
            }
        }
        return constraints.sorted { $0.depth > $1.depth }
    }

    private static func clip(_ polygon: [MembranePoint], by side: MembranePoint) -> [MembranePoint] {
        guard var start = polygon.last else { return [] }
        var startDistance = simd_dot(start, side)
        var clipped: [MembranePoint] = []
        for end in polygon {
            let endDistance = simd_dot(end, side)
            if (startDistance >= 0) != (endDistance >= 0) {
                clipped.append(start + (startDistance / (startDistance - endDistance)) * (end - start))
            }
            if endDistance >= 0 { clipped.append(end) }
            start = end
            startDistance = endDistance
        }
        return clipped
    }

    private static func volumeGradient(_ points: [MembranePoint]) -> (volume: Double, gradient: [MembranePoint]) {
        var volume = 0.0
        var gradient = [MembranePoint](repeating: .zero, count: points.count)
        for face in topology.faces {
            let a = points[face.x], b = points[face.y], c = points[face.z]
            let cross = simd_cross(b, c) / 6
            volume += simd_dot(a, cross)
            gradient[face.x] += cross
            gradient[face.y] += simd_cross(c, a) / 6
            gradient[face.z] += simd_cross(a, b) / 6
        }
        return (volume, gradient)
    }
}
