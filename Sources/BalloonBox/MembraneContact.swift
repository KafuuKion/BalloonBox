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

    var key: SIMD2<Int> { [min(a, b), max(a, b)] }
}

struct MembraneSolid {
    let vertices: [MembranePoint]
    let planes: [MembranePlane]
    let edges: [MembraneEdge]
    let lower: MembranePoint
    let upper: MembranePoint

    /// Recognize a closed cuboid using its actual indexed vertices and face planes.
    init?(_ mesh: PhotoMesh) {
        guard mesh.indices.count == 36 else { return nil }
        var vertices: [MembranePoint] = []
        var welded: [SIMD3<Float>: Int] = [:]
        let indices = mesh.positions.map { point in
            if let index = welded[point] { return index }
            let index = vertices.count
            vertices.append(MembranePoint(point))
            welded[point] = index
            return index
        }
        guard vertices.count == 8, mesh.indices.allSatisfy({ Int($0) < indices.count }) else { return nil }
        let lower = vertices.reduce(vertices[0], simd_min)
        let upper = vertices.reduce(vertices[0], simd_max)
        let center = vertices.reduce(.zero, +) / Double(vertices.count)
        let precision = 16 * Double(Float.ulpOfOne)
        let distancePrecision = precision * max(1, simd_length(upper - lower), simd_length(center))
        var planes: [MembranePlane] = []
        var edgePlanes: [SIMD2<Int>: [Int]] = [:]
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = indices[Int(mesh.indices[i])]
            let b = indices[Int(mesh.indices[i + 1])]
            let c = indices[Int(mesh.indices[i + 2])]
            let n = simd_cross(vertices[b] - vertices[a], vertices[c] - vertices[a])
            let length = simd_length(n)
            guard length > 0 && length.isFinite else { return nil }
            let normal = simd_dot(n, vertices[a] - center) > 0 ? n / length : -n / length
            let offset = simd_dot(normal, vertices[a])
            guard vertices.allSatisfy({ simd_dot(normal, $0) <= offset + distancePrecision }) else { return nil }
            let face: Int
            if let known = planes.firstIndex(where: {
                simd_length(normal - $0.normal) <= precision && abs(offset - $0.offset) <= distancePrecision
            }) {
                face = known
            } else {
                face = planes.count
                planes.append(MembranePlane(normal: normal, offset: offset))
            }
            for edge in [MembraneEdge(a: a, b: b), MembraneEdge(a: b, b: c), MembraneEdge(a: c, b: a)] {
                edgePlanes[edge.key, default: []].append(face)
            }
        }
        guard planes.count == 6, edgePlanes.values.allSatisfy({ $0.count == 2 }) else { return nil }
        let edges = edgePlanes.keys.filter { edgePlanes[$0]?[0] != edgePlanes[$0]?[1] }
            .sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
            .map { MembraneEdge(a: $0.x, b: $0.y) }
        guard edges.count == 12, planes.allSatisfy({ face in
            planes.allSatisfy { other in
                let alignment = abs(simd_dot(face.normal, other.normal))
                return alignment <= precision || abs(1 - alignment) <= precision
            }
        }) else { return nil }
        self.vertices = vertices
        self.planes = planes
        self.edges = edges
        self.lower = lower
        self.upper = upper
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

/// Search a finite edge's rigid orbit against the affine triangular membrane prediction.
func sweepMembraneEdge(_ a: MembranePoint, _ b: MembranePoint, motion: MembraneRigidMotion,
                       points: [MembranePoint], targets: [MembranePoint], faces: [SIMD3<Int>]) -> MembraneSweepHit? {
    let delta = zip(targets, points).map { $0 - $1 }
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
    let lower = points.reduce(targets.reduce(targets[0], simd_min), simd_min)
    let upper = points.reduce(targets.reduce(targets[0], simd_max), simd_max)
    guard !(0..<3).contains(where: { simd_max(x, y)[$0] + extent[$0] < lower[$0] ||
        simd_min(x, y)[$0] - extent[$0] > upper[$0] }) else { return nil }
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
            let triangle = [points[face.x] + mid * delta[face.x], points[face.y] + mid * delta[face.y],
                            points[face.z] + mid * delta[face.z]]
            let speeds = [delta[face.x], delta[face.y], delta[face.z]]
            let ab = triangle[1] - triangle[0]
            let bc = triangle[2] - triangle[1]
            let ca = triangle[0] - triangle[2]
            let normal = simd_cross(ab, bc)
            let axes: [MembranePoint] = [[1, 0, 0], [0, 1, 0], [0, 0, 1], normal,
                                        simd_cross(direction, ab), simd_cross(direction, bc), simd_cross(direction, ca),
                                        simd_cross(normal, ab), simd_cross(normal, bc), simd_cross(normal, ca)]
            let separated = axes.contains { axis in
                let p = simd_dot(x, axis), q = simd_dot(y, axis)
                let u = simd_dot(triangle[0], axis), v = simd_dot(triangle[1], axis), w = simd_dot(triangle[2], axis)
                let clearance = max(min(p, q) - max(u, v, w), min(u, v, w) - max(p, q))
                let padSpeed = max(abs(simd_dot(velocities.0, axis)), abs(simd_dot(velocities.1, axis)))
                let shellSpeed = speeds.map { abs(simd_dot($0, axis)) }.max() ?? 0
                return clearance > (padSpeed + shellSpeed) * half + (curvature + tolerance) * simd_length(axis)
            }
            if separated { continue }
            remaining.append(face)
            if let hit = intersectMembraneTriangle(x, direction, triangle, tolerance: tolerance) {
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
                                       _ triangle: [MembranePoint], tolerance: Double) -> MembranePoint? {
    let ab = triangle[1] - triangle[0]
    let ac = triangle[2] - triangle[0]
    let perpendicular = simd_cross(direction, ac)
    let determinant = simd_dot(ab, perpendicular)
    guard abs(determinant) > tolerance else { return nil }
    let offset = origin - triangle[0]
    let u = simd_dot(offset, perpendicular) / determinant
    let cross = simd_cross(offset, ab)
    let v = simd_dot(direction, cross) / determinant
    let along = simd_dot(ac, cross) / determinant
    guard u >= 0, v >= 0, u + v <= 1, (0...1).contains(along) else { return nil }
    return origin + along * direction
}
