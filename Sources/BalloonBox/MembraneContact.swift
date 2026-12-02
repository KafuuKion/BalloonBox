import simd

typealias MembranePoint = SIMD3<Double>

struct MembranePose: Equatable {
    let origin: MembranePoint
    let rotation: simd_quatd

    init(_ object: SceneObject) {
        origin = MembranePoint(object.position)
        rotation = simd_normalize(simd_quatd(vector: SIMD4<Double>(object.orientation.vector)))
    }

    init(origin: MembranePoint, rotation: simd_quatd) {
        self.origin = origin
        self.rotation = rotation
    }

    func world(_ point: MembranePoint) -> MembranePoint { origin + rotation.act(point) }
    func local(_ point: MembranePoint) -> MembranePoint { rotation.inverse.act(point - origin) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.origin == rhs.origin && lhs.rotation.vector == rhs.rotation.vector }
}

struct MembraneRigidMotion {
    let start: MembranePose
    let end: MembranePose
    let axis: MembranePoint
    let angle: Double
    private let pivotOffset: MembranePoint
    private let translation: MembranePoint

    init(start: MembranePose, end: MembranePose) {
        self.start = start
        self.end = end
        let turn = simd_normalize(end.rotation * start.rotation.inverse)
        let short = turn.real < 0 ? simd_quatd(vector: -turn.vector) : turn
        let sine = simd_length(short.imag)
        let displacement = end.origin - start.origin
        if sine <= Double.ulpOfOne {
            axis = [0, 0, 1]
            angle = 0
            pivotOffset = .zero
            translation = displacement
        } else {
            let direction = short.imag / sine
            axis = direction
            angle = 2 * atan2(sine, short.real)
            translation = simd_dot(displacement, direction) * direction
            let transverse = displacement - translation
            // Solve (I - R) pivot = transverse for the shared screw motion.
            pivotOffset = 0.5 * (transverse + (short.real / sine) * simd_cross(direction, transverse))
        }
    }

    func pose(_ fraction: Double) -> MembranePose {
        if fraction == 0 { return start }
        if fraction == 1 { return end }
        let radians = fraction * angle
        let turn = simd_quatd(angle: radians, axis: axis)
        // Form (I - R) directly so small angular edits do not subtract large pivot positions.
        let sine = sin(radians / 2)
        let offset = 2 * sine * sine * pivotOffset - sin(radians) * simd_cross(axis, pivotOffset)
        return MembranePose(origin: start.origin + offset + fraction * translation, rotation: turn * start.rotation)
    }

    func derivatives(at fraction: Double, point: MembranePoint) -> (velocity: MembranePoint, accelerationBound: Double) {
        let radial = simd_cross(axis, point - start.origin - pivotOffset - fraction * translation)
        return (translation + angle * radial, angle * angle * simd_length(radial))
    }
}

struct MembranePlane {
    let normal: MembranePoint
    let offset: Double

    func signedDistance(_ point: MembranePoint) -> Double { simd_dot(normal, point) - offset }
}

struct MembraneEdge {
    let a: Int
    let b: Int
}

struct MembraneSolid {
    private struct TriangleEdge {
        let key: SIMD2<Int>
        let forward: Bool

        init(_ a: Int, _ b: Int) {
            key = [min(a, b), max(a, b)]
            forward = a < b
        }
    }

    let vertices: [MembranePoint]
    let planes: [MembranePlane]
    let edges: [MembraneEdge]
    let lower: MembranePoint
    let upper: MembranePoint
    private let distancePrecision: Double

    /// Read edge-connected shells directly from the imported triangles.
    static func components(_ mesh: PhotoMesh) -> (solids: [Self], isComplete: Bool) {
        // Bound the main-actor import work and the number of edges swept in a physics step.
        guard !mesh.indices.isEmpty, mesh.indices.count.isMultiple(of: 3), mesh.indices.count <= 3 * 256 else {
            return ([], false)
        }
        var vertices: [MembranePoint] = []
        var welded: [SIMD3<Float>: Int] = [:]
        var indices: [Int] = []
        for source in mesh.indices {
            guard Int(source) < mesh.positions.count else { return ([], false) }
            let point = mesh.positions[Int(source)]
            guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { return ([], false) }
            if let existing = welded[point] {
                indices.append(existing)
                continue
            }
            welded[point] = vertices.count
            indices.append(vertices.count)
            vertices.append(MembranePoint(point))
        }
        var faces: [SIMD3<Int>] = []
        var faceEdges: [[TriangleEdge]] = []
        var adjacent: [SIMD2<Int>: [Int]] = [:]
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = indices[i], b = indices[i + 1], c = indices[i + 2]
            let edges = [TriangleEdge(a, b), TriangleEdge(b, c), TriangleEdge(c, a)]
            for edge in edges { adjacent[edge.key, default: []].append(faces.count) }
            faces.append([a, b, c])
            faceEdges.append(edges)
        }

        var visited = [Bool](repeating: false, count: faces.count)
        var shells: [Self] = []
        var isComplete = true
        for seed in faces.indices where !visited[seed] {
            visited[seed] = true
            var pending = [seed]
            var island: [Int] = []
            while let face = pending.popLast() {
                island.append(face)
                for edge in faceEdges[face] {
                    for neighbor in adjacent[edge.key] ?? [] where !visited[neighbor] {
                        visited[neighbor] = true
                        pending.append(neighbor)
                    }
                }
            }
            let ordered = island.sorted().map { faces[$0] }
            if let shell = Self(vertices: vertices, faces: ordered) {
                shells.append(shell)
            } else {
                isComplete = false
            }
        }
        return (shells, isComplete)
    }

    private init?(vertices allVertices: [MembranePoint], faces: [SIMD3<Int>]) {
        let ids = Set(faces.flatMap { [$0.x, $0.y, $0.z] }).sorted()
        guard ids.count >= 4 else { return nil }
        let vertices = ids.map { allVertices[$0] }
        let lower = vertices.reduce(vertices[0], simd_min)
        let upper = vertices.reduce(vertices[0], simd_max)
        let center = vertices.reduce(.zero, +) / Double(vertices.count)
        let precision = 16 * Double(Float.ulpOfOne)
        let distancePrecision = precision * max(1, simd_length(upper - lower), simd_length(center))
        let localID = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
        var planes: [MembranePlane] = []
        var edgePlanes: [SIMD2<Int>: [(plane: Int, forward: Bool)]] = [:]
        for triangle in faces {
            let a = allVertices[triangle.x], b = allVertices[triangle.y], c = allVertices[triangle.z]
            let n = simd_cross(b - a, c - a)
            let length = simd_length(n)
            guard length > 0 && length.isFinite else { return nil }
            let outward = simd_dot(n, a - center) > 0
            let normal = outward ? n / length : -n / length
            let offset = simd_dot(normal, a)
            guard offset - simd_dot(normal, center) > distancePrecision else { return nil }
            guard vertices.allSatisfy({ simd_dot(normal, $0) <= offset + distancePrecision }) else { return nil }
            let face: Int
            if let known = planes.firstIndex(where: {
                simd_length(normal - $0.normal) <= precision && abs(offset - $0.offset) <= distancePrecision
            }) {
                face = known
            } else {
                // Membrane clipping compares each supporting face with every other face.
                guard planes.count < 16 else { return nil }
                face = planes.count
                planes.append(MembranePlane(normal: normal, offset: offset))
            }
            let x = localID[triangle.x]!, y = localID[triangle.y]!, z = localID[triangle.z]!
            for edge in [TriangleEdge(x, y), TriangleEdge(y, z), TriangleEdge(z, x)] {
                edgePlanes[edge.key, default: []].append((face, edge.forward == outward))
            }
        }
        guard planes.count >= 4, vertices.count - edgePlanes.count + faces.count == 2,
              edgePlanes.values.allSatisfy({ $0.count == 2 && $0[0].forward != $0[1].forward }) else { return nil }
        let boundary: [SIMD2<Int>] = edgePlanes.compactMap { entry -> SIMD2<Int>? in
            entry.value[0].plane == entry.value[1].plane ? nil : entry.key
        }
        let ordered = boundary.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        self.vertices = vertices
        self.planes = planes
        self.edges = ordered.map { MembraneEdge(a: $0.x, b: $0.y) }
        self.lower = lower
        self.upper = upper
        self.distancePrecision = distancePrecision
    }

    func sphereContact(at center: MembranePoint, radius: Double) -> (normal: MembranePoint, depth: Double)? {
        guard simd_reduce_min(center - lower) >= -radius, simd_reduce_max(center - upper) <= radius else { return nil }
        let distances = planes.map { $0.signedDistance(center) }
        let face = distances.indices.max { distances[$0] < distances[$1] }!
        let distance = distances[face]
        guard distance < radius else { return nil }
        if distance <= 0 { return (planes[face].normal, radius - distance) }

        var nearestOffset = MembranePoint.zero
        var nearestSquared = radius * radius
        func consider(_ point: MembranePoint) {
            let offset = center - point
            let squared = simd_length_squared(offset)
            if squared < nearestSquared {
                nearestOffset = offset
                nearestSquared = squared
            }
        }

        // A nearest boundary point belongs to a face, a finite edge, or an edge endpoint.
        for i in planes.indices where distances[i] > 0 {
            let point = center - distances[i] * planes[i].normal
            if planes.allSatisfy({ $0.signedDistance(point) <= distancePrecision }) { consider(point) }
        }
        for edge in edges {
            let a = vertices[edge.a], vector = vertices[edge.b] - a
            let t = simd_dot(center - a, vector) / simd_length_squared(vector)
            consider(a + min(1, max(0, t)) * vector)
        }
        guard nearestSquared < radius * radius else { return nil }
        let length = sqrt(nearestSquared)
        return (length > 0 ? nearestOffset / length : planes[face].normal, radius - length)
    }
}

struct MembraneSweepHit {
    struct Sample {
        let fraction: Double
        let point: MembranePoint
    }

    let first: Sample
    let inside: Sample
}

/// The box around a membrane prediction's start and target points. A step's edges share it.
func membraneSweepBounds(points: [MembranePoint], targets: [MembranePoint]) -> (lower: MembranePoint, upper: MembranePoint) {
    (points.reduce(targets.reduce(targets[0], simd_min), simd_min),
     points.reduce(targets.reduce(targets[0], simd_max), simd_max))
}

/// Search a finite edge's rigid orbit against the affine triangular membrane prediction.
/// `bounds` is `membraneSweepBounds(points:targets:)`, computed once for all edges of a step.
func sweepMembraneEdge(_ a: MembranePoint, _ b: MembranePoint, motion: MembraneRigidMotion,
                       points: [MembranePoint], targets: [MembranePoint], faces: [SIMD3<Int>],
                       bounds: (lower: MembranePoint, upper: MembranePoint)? = nil) -> MembraneSweepHit? {
    let edgeAtStart = (motion.start.world(a), motion.start.world(b))
    let sourceAcceleration = max(motion.derivatives(at: 0, point: edgeAtStart.0).accelerationBound,
                                 motion.derivatives(at: 0, point: edgeAtStart.1).accelerationBound)
    let scale = max(1, simd_length(edgeAtStart.0), simd_length(edgeAtStart.1))
    let tolerance = 64 * Double.ulpOfOne * scale
    let middle = motion.pose(0.5)
    let x = middle.world(a), y = middle.world(b)
    let extent = 0.5 * simd_max(simd_abs(motion.derivatives(at: 0.5, point: x).velocity),
                               simd_abs(motion.derivatives(at: 0.5, point: y).velocity))
        + (sourceAcceleration / 8 + tolerance)
    let (lower, upper) = bounds ?? membraneSweepBounds(points: points, targets: targets)
    guard !(0..<3).contains(where: { simd_max(x, y)[$0] + extent[$0] < lower[$0] ||
        simd_min(x, y)[$0] - extent[$0] > upper[$0] }) else { return nil }
    // Only an edge that reaches the membrane's box needs the per-vertex motion.
    let delta = zip(targets, points).map { $0 - $1 }
    var first: MembraneSweepHit.Sample?
    var inside: MembraneSweepHit.Sample?
    var remainingIntervals = 4_096

    func visit(_ lower: Double, _ upper: Double, _ candidates: [SIMD3<Int>]) {
        guard remainingIntervals > 0, first.map({ lower < $0.fraction }) ?? true else { return }
        remainingIntervals -= 1
        let mid = (lower + upper) / 2
        let half = (upper - lower) / 2
        let pose = motion.pose(mid)
        let x = pose.world(a)
        let y = pose.world(b)
        let velocities = (motion.derivatives(at: mid, point: x).velocity,
                          motion.derivatives(at: mid, point: y).velocity)
        let curvature = sourceAcceleration * half * half / 2
        let direction = y - x
        var remaining: [SIMD3<Int>] = []
        for face in candidates {
            let speedA = delta[face.x], speedB = delta[face.y], speedC = delta[face.z]
            let vertexA = points[face.x] + mid * speedA
            let vertexB = points[face.y] + mid * speedB
            let vertexC = points[face.z] + mid * speedC

            func separates(_ axis: MembranePoint) -> Bool {
                let p = simd_dot(x, axis), q = simd_dot(y, axis)
                let u = simd_dot(vertexA, axis), v = simd_dot(vertexB, axis), w = simd_dot(vertexC, axis)
                let clearance = max(min(p, q) - max(u, v, w), min(u, v, w) - max(p, q))
                let padSpeed = max(abs(simd_dot(velocities.0, axis)), abs(simd_dot(velocities.1, axis)))
                let shellSpeed = max(abs(simd_dot(speedA, axis)), abs(simd_dot(speedB, axis)), abs(simd_dot(speedC, axis)))
                return clearance > (padSpeed + shellSpeed) * half + (curvature + tolerance) * simd_length(axis)
            }

            // Check the world axes before constructing triangle-dependent axes.
            if separates([1, 0, 0]) || separates([0, 1, 0]) || separates([0, 0, 1]) { continue }
            let ab = vertexB - vertexA, bc = vertexC - vertexB, ca = vertexA - vertexC
            let normal = simd_cross(ab, bc)
            if separates(normal) ||
                separates(simd_cross(direction, ab)) || separates(simd_cross(direction, bc)) ||
                separates(simd_cross(direction, ca)) || separates(simd_cross(normal, ab)) ||
                separates(simd_cross(normal, bc)) || separates(simd_cross(normal, ca)) { continue }
            remaining.append(face)
            if let hit = intersectMembraneTriangle(x, direction, a: vertexA, b: vertexB, c: vertexC,
                                                  tolerance: tolerance) {
                let sample = MembraneSweepHit.Sample(fraction: mid, point: hit)
                if inside == nil { inside = sample }
                if first.map({ mid < $0.fraction }) ?? true { first = sample }
            }
        }
        guard !remaining.isEmpty, upper - lower > sqrt(Double.ulpOfOne) else { return }
        visit(lower, mid, remaining)
        visit(mid, upper, remaining)
    }

    visit(0, 1, faces)
    // Degenerate intervals must not spend an unbounded amount of the UI physics step.
    // An unfinished search falls back to discrete finite-face correction.
    guard remainingIntervals > 0, let first, let inside else { return nil }
    return MembraneSweepHit(first: first, inside: inside)
}

private func intersectMembraneTriangle(_ origin: MembranePoint, _ direction: MembranePoint,
                                       a: MembranePoint, b: MembranePoint, c: MembranePoint,
                                       tolerance: Double) -> MembranePoint? {
    let ab = b - a
    let ac = c - a
    let perpendicular = simd_cross(direction, ac)
    let determinant = simd_dot(ab, perpendicular)
    guard abs(determinant) > tolerance else { return nil }
    let offset = origin - a
    let u = simd_dot(offset, perpendicular) / determinant
    let cross = simd_cross(offset, ab)
    let v = simd_dot(direction, cross) / determinant
    let along = simd_dot(ac, cross) / determinant
    guard u >= 0, v >= 0, u + v <= 1, (0...1).contains(along) else { return nil }
    return origin + along * direction
}
