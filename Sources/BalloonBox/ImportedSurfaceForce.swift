import Foundation
import simd

/// Experimental open-shell force. All geometry is in the centered import's
/// metres and all directions are in its local frame, not viewport coordinates.
struct ImportedSurfaceForce {
    typealias Point = SIMD3<Double>

    struct Anchor: Equatable {
        let modelID: UUID
        let face: Int // Index in this loaded model's existing BVH, not a file ordinal.
        let corners: SIMD3<Int>
        let barycentric: Point
    }

    struct Footprint: Equatable {
        enum Shape: Equatable { case ellipse, rectangle }
        let shape: Shape
        let projectedSquareMetres: Double
        let aspectRatio: Double  // Local tangent half-axis X / Y; 1 is a circle or square.
        let azimuthRadians: Double

        var halfSpan: SIMD2<Double>? {
            guard projectedSquareMetres.isFinite, projectedSquareMetres > 0,
                  aspectRatio.isFinite, aspectRatio > 0, azimuthRadians.isFinite else { return nil }
            let r = sqrt(projectedSquareMetres / (shape == .ellipse ? .pi : 4))
            let aspect = sqrt(aspectRatio)
            let span = SIMD2(r * aspect, r / aspect)
            return span.x.isFinite && span.y.isFinite && span.x > 0 && span.y > 0 ? span : nil
        }
    }

    enum Load: Equatable {
        case totalNewtons(Double)
        case peakPascals(Double) // Traction directed along the explicit force vector, not normal-only air pressure.

        var value: Double {
            switch self {
            case .totalNewtons(let n), .peakPascals(let n): n
            }
        }

        func totalNewtons(effectiveSquareMetres: Double) -> Double {
            switch self {
            case .totalNewtons(let n): n
            case .peakPascals(let p): p * effectiveSquareMetres
            }
        }
    }

    struct Control: Equatable {
        let anchor: Anchor
        let footprint: Footprint
        let localDirection: Point
        let load: Load

        var isValid: Bool {
            load.value.isFinite && load.value >= 0 && Self.unit(localDirection) != nil && footprint.halfSpan != nil
        }

        static func unit(_ direction: Point) -> Point? {
            // Normalize without under/overflow from changing input-vector magnitude alone.
            let magnitude = simd_reduce_max(simd_abs(direction))
            guard magnitude.isFinite, magnitude > 0 else { return nil }
            let unit = simd_normalize(direction / magnitude)
            return unit.x.isFinite && unit.y.isFinite && unit.z.isFinite ? unit : nil
        }
    }

    struct AppliedLoad: Equatable {
        let localTotalNewtons: Point
        let peakPascals: Double
        let effectiveSquareMetres: Double
    }

    private struct PatchKey: Equatable {
        let anchor: Anchor
        let footprint: Footprint
    }

    private struct Vertex {
        let weightedArea: Double
        let dualArea: Double
        let incidentFaces: [Int]
    }

    private struct Patch {
        let origin: Point
        let reach: Double
        let effectiveArea: Double
        let peakModeToMean: Double
        let vertices: [Int: Vertex]

        // The applied nodal force is direction * totalNewtons * weightedArea / effectiveArea.
        // Work conjugacy projects that nodal force onto this provisional deformation mode.
        func load(_ control: Control) -> AppliedLoad? {
            guard let axis = Control.unit(control.localDirection) else { return nil }
            let newtons = control.load.totalNewtons(effectiveSquareMetres: effectiveArea)
            let pascals = newtons / effectiveArea
            guard newtons.isFinite, pascals.isFinite else { return nil }
            return AppliedLoad(localTotalNewtons: newtons * axis, peakPascals: pascals,
                               effectiveSquareMetres: effectiveArea)
        }

        func targets(_ load: AppliedLoad) -> Point {
            (peakModeToMean / ImportedSurfaceForce.prototypeStiffnessNewtonsPerMetre) * load.localTotalNewtons
        }
    }

    private struct Motion {
        var offset: Point = .zero
        var velocity: Point = .zero
        let vertex: Vertex
    }

    // Deliberately provisional compliance, not a change to Donut material, pad contact or air.
    private static let prototypeStiffnessNewtonsPerMetre = 220.0
    private static let prototypeResponsePerSecond = 30.0

    let modelID: UUID
    private let mesh: PhotoMesh
    private let index: ImportedRigidContact
    private var attemptedKey: PatchKey?
    private var patch: Patch?
    private var motions: [Int: Motion] = [:]
    private(set) var control: Control?
    private(set) var surface: ImportedMembraneSurface?
    private(set) var appliedLoad: AppliedLoad?
    private var visiblePositions: [Int: SIMD3<Float>] = [:]

    init(modelID: UUID, mesh: PhotoMesh, index: ImportedRigidContact) {
        self.modelID = modelID
        self.mesh = mesh
        self.index = index
    }

    var hasWork: Bool { (control?.load.value ?? 0) > 0 || !motions.isEmpty || surface != nil }

    mutating func setControl(_ candidate: Control?) -> Bool {
        if let candidate {
            guard candidate.isValid, isBound(candidate.anchor) else { return false }
        }
        control = candidate
        return true
    }

    private func isBound(_ anchor: Anchor) -> Bool {
        guard anchor.modelID == modelID, index.triangles.indices.contains(anchor.face),
              index.triangles[anchor.face].corners == anchor.corners else { return false }
        let weights = anchor.barycentric
        return (0..<3).allSatisfy { weights[$0].isFinite && weights[$0] >= 0 } &&
            abs(simd_reduce_add(weights) - 1) <= 8 * Double.ulpOfOne
    }

    /// Pick real triangles, not a proxy or nearest vertex. The hit is returned as
    /// rest-face barycentrics even when resolving against the current visible edits.
    func pick(localOrigin: Point, localDirection: Point) -> Anchor? {
        guard let direction = Control.unit(localDirection),
              (0..<3).allSatisfy({ localOrigin[$0].isFinite }) else { return nil }
        let radius = surface?.amplitude ?? 0
        let padding = Point(repeating: radius + Double(Float(radius).ulp))
        var nearest = Double.infinity
        var result: Anchor?
        index.visitSurfaceFaces(where: { $0.crossesSegment(from: localOrigin, along: direction,
                                                          before: nearest, padding: padding) }) { face in
            let ids = index.triangles[face].corners
            let triangle = triangleAt(face, positions: visiblePositions)
            let ab = triangle.b - triangle.a
            let ac = triangle.c - triangle.a
            let p = simd_cross(direction, ac)
            let determinant = simd_dot(ab, p)
            guard determinant != 0 else { return }
            let offset = localOrigin - triangle.a
            let q = simd_cross(offset, ab)
            let u = simd_dot(offset, p) / determinant
            let v = simd_dot(direction, q) / determinant
            let t = simd_dot(ac, q) / determinant
            let first = 1 - (u + v)
            guard min(first, u, v) >= 0, t >= 0, t < nearest else { return }
            nearest = t
            result = Anchor(modelID: modelID, face: face, corners: ids, barycentric: [first, u, v])
        }
        return result
    }

    /// Fixed-step response only. Authoring controls does not resolve or advance while paused.
    mutating func advance(by dt: Double, paused: Bool, appliesLoad: Bool = true) {
        guard !paused, dt.isFinite, dt > 0, hasWork else { return }
        var loadTarget = Point.zero
        appliedLoad = nil
        if appliesLoad, let control, control.load.value > 0 {
            let key = PatchKey(anchor: control.anchor, footprint: control.footprint)
            if key != attemptedKey {
                attemptedKey = key
                patch = makePatch(key)
            }
            if let patch, let result = patch.load(control) {
                appliedLoad = result
                loadTarget = patch.targets(result)
            }
        }
        if loadTarget != .zero, let patch {
            for (id, vertex) in patch.vertices where motions[id] == nil {
                motions[id] = Motion(vertex: vertex)
            }
        }
        let rate = Self.prototypeResponsePerSecond
        let decay = exp(-rate * dt)
        for id in Array(motions.keys) {
            guard var motion = motions[id] else { continue }
            let mode: Double
            if let vertex = patch?.vertices[id] {
                mode = vertex.weightedArea / vertex.dualArea
            } else {
                mode = 0
            }
            let target = mode * loadTarget
            let residual = motion.offset - target
            let slope = motion.velocity + rate * residual
            motion.offset = target + (residual + dt * slope) * decay
            motion.velocity = (motion.velocity - rate * dt * slope) * decay
            let rest = mesh.positions[id]
            if target == .zero, SIMD3<Float>(Point(rest) + motion.offset) == rest,
               SIMD3<Float>(Point(rest) + motion.velocity / rate) == rest {
                // The whole remaining motion is below mesh precision; return the exact source.
                motions.removeValue(forKey: id)
            } else {
                motions[id] = motion
            }
        }
    }

    /// Materialize only once after the frame's fixed steps. The originals and the
    /// rigid pose are never edited; these are the existing photo/viewport sparse edits.
    mutating func publishSurface() {
        guard let patch, !motions.isEmpty else {
            surface = nil
            visiblePositions.removeAll(keepingCapacity: true)
            return
        }
        var positions: [Int: SIMD3<Float>] = [:]
        var extent = 0.0
        for (id, motion) in motions {
            let original = mesh.positions[id]
            let moved = SIMD3<Float>(Point(original) + motion.offset)
            guard moved != original, (0..<3).allSatisfy({ moved[$0].isFinite }) else { continue }
            positions[id] = moved
            extent = max(extent, simd_length(Point(moved) - Point(original)))
        }
        var changedFaces: [Int: Point] = [:]
        let normals = mesh.normals
        let edits = positions.keys.sorted().compactMap { id -> ImportedMembraneSurface.VertexEdit? in
            guard let position = positions[id], let motion = motions[id] else { return nil }
            var normal: SIMD3<Float>?
            if let normals, normals.indices.contains(id) {
                var change = Point.zero
                for face in motion.vertex.incidentFaces {
                    if let cached = changedFaces[face] { change += cached; continue }
                    let rest = index[face]
                    let moved = triangleAt(face, positions: positions)
                    let delta = simd_cross(moved.b - moved.a, moved.c - moved.a)
                        - simd_cross(rest.b - rest.a, rest.c - rest.a)
                    changedFaces[face] = delta
                    change += delta
                }
                let restNormal = Point(normals[id])
                let adjusted = restNormal + change / (6 * motion.vertex.dualArea)
                normal = Control.unit(adjusted).map { SIMD3<Float>($0) }
            }
            return .init(index: id, position: position, normal: normal)
        }
        visiblePositions = positions
        surface = edits.isEmpty ? nil : .init(anchor: patch.origin, amplitude: extent, supportRadius: patch.reach, edits: edits)
    }

    private func triangleAt(_ face: Int, positions: [Int: SIMD3<Float>]) -> ImportedRigidContact.Triangle {
        let ids = index.triangles[face].corners
        return .init(a: Point(positions[ids.x] ?? mesh.positions[ids.x]),
                     b: Point(positions[ids.y] ?? mesh.positions[ids.y]),
                     c: Point(positions[ids.z] ?? mesh.positions[ids.z]))
    }

    private struct Edge: Hashable {
        let first: Int
        let last: Int
        init(_ a: Int, _ b: Int) { first = min(a, b); last = max(a, b) }
    }

    private struct FaceRegion {
        let area: Double
        let uv: [SIMD2<Double>]
        let planes: [Point] // Signed distance of each original barycentric corner from each clip plane.
    }

    private static let ellipsePlanes = (0..<48).map { i in
        let angle = 2 * Double.pi * (Double(i) + 0.5) / 48
        return SIMD2(cos(angle), sin(angle))
    }

    // Degree-5 triangle integration. Basis coordinates stay barycentric to the real source face.
    private static let quadrature: [(p: Point, weight: Double)] = [
        ([1.0 / 3, 1.0 / 3, 1.0 / 3], 0.225),
        ([0.059715871789770, 0.470142064105115, 0.470142064105115], 0.132394152788506),
        ([0.470142064105115, 0.059715871789770, 0.470142064105115], 0.132394152788506),
        ([0.470142064105115, 0.470142064105115, 0.059715871789770], 0.132394152788506),
        ([0.797426985353087, 0.101286507323456, 0.101286507323456], 0.125939180544827),
        ([0.101286507323456, 0.797426985353087, 0.101286507323456], 0.125939180544827),
        ([0.101286507323456, 0.101286507323456, 0.797426985353087], 0.125939180544827)
    ]

    private func makePatch(_ key: PatchKey) -> Patch? {
        guard isBound(key.anchor), let span = key.footprint.halfSpan else { return nil }
        let seed = index[key.anchor.face]
        let weight = key.anchor.barycentric
        let origin = weight.x * seed.a + weight.y * seed.b + weight.z * seed.c
        let normal = seed.normal
        let absolute = simd_abs(normal)
        let axis: Point = absolute.x <= min(absolute.y, absolute.z) ? [1, 0, 0]
            : (absolute.y <= absolute.z ? [0, 1, 0] : [0, 0, 1])
        let east = simd_normalize(axis - simd_dot(axis, normal) * normal)
        let north = simd_cross(normal, east)
        let c = cos(key.footprint.azimuthRadians)
        let s = sin(key.footprint.azimuthRadians)
        let x = c * east + s * north
        let y = -s * east + c * north
        let depth = 2 * max(span.x, span.y) // Local-chart scale, not a user setting limit.
        let reach = span.x * simd_abs(x) + span.y * simd_abs(y) + depth * simd_abs(normal)
        guard (0..<3).allSatisfy({ reach[$0].isFinite }) else { return nil }
        let ellipse = key.footprint.shape == .ellipse
        let planes: [SIMD2<Double>] = ellipse ? Self.ellipsePlanes : [[1, 0], [0, 1], [-1, 0], [0, -1]]
        let bound = ellipse ? cos(.pi / 48) : 1.0  // The ellipse's inscribed polygon has <0.3% area difference.
        let lower = origin - reach
        let upper = origin + reach
        var candidates: [Int: FaceRegion] = [:]
        var edges: [Edge: [Int]] = [:]
        index.visitSurfaceFaces(where: { $0.overlapsBox(lower: lower, upper: upper) }) { face in
            let t = index[face]
            let cross = simd_cross(t.b - t.a, t.c - t.a)
            let ids = index.triangles[face].corners
            for i in 0..<3 { edges[Edge(ids[i], ids[(i + 1) % 3]), default: []].append(face) }
            guard simd_dot(cross, normal) > 0 else { return } // Do not jump onto the opposed wall.
            let xyz = [t.a - origin, t.b - origin, t.c - origin]
            let uv = xyz.map { SIMD2(simd_dot($0, x) / span.x, simd_dot($0, y) / span.y) }
            let z = Point(simd_dot(xyz[0], normal), simd_dot(xyz[1], normal), simd_dot(xyz[2], normal))
            var cuts = planes.map { plane in
                Point(bound - simd_dot(uv[0], plane), bound - simd_dot(uv[1], plane), bound - simd_dot(uv[2], plane))
            }
            cuts.append(Point(repeating: depth) - z)
            cuts.append(Point(repeating: depth) + z)
            guard !cuts.contains(where: { simd_reduce_max($0) <= 0 }) else { return }
            candidates[face] = FaceRegion(area: simd_length(cross) / 2, uv: uv, planes: cuts)
        }
        var queue = [key.anchor.face]
        var visited = Set<Int>()
        var weights: [Int: Double] = [:]
        while let face = queue.popLast() {
            guard visited.insert(face).inserted, let region = candidates[face] else { continue }
            var polygon: [Point] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
            for plane in region.planes {
                polygon = Self.clip(polygon, to: plane)
                if polygon.count < 3 { break }
            }
            guard polygon.count >= 3 else { continue }
            let ids = index.triangles[face].corners
            let measure = Self.integrate(polygon, region: region, ellipse: ellipse)
            guard simd_reduce_add(measure) > 0 else { continue }
            for i in 0..<3 {
                weights[ids[i], default: 0] += measure[i]
                let j = (i + 1) % 3
                if let shared = edges[Edge(ids[i], ids[j])], shared.count == 2,
                   Self.edgeHasInterior(region.planes, i, j) {
                    queue.append(contentsOf: shared)
                }
            }
        }
        let active = weights.filter { $0.value > 0 }
        guard let first = active.keys.first else { return nil }

        // Collect complete vertex stars separately from the clipped chart. A
        // triangle sharing a loaded vertex must intersect this box, even when
        // most of its area lies outside the footprint. No global adjacency.
        var vertexLow = Point(mesh.positions[first])
        var vertexHigh = vertexLow
        for id in active.keys {
            vertexLow = simd_min(vertexLow, Point(mesh.positions[id]))
            vertexHigh = simd_max(vertexHigh, Point(mesh.positions[id]))
        }
        var stars: [Int: [Int]] = [:]
        var dual: [Int: Double] = [:]
        index.visitSurfaceFaces(where: { $0.overlapsBox(lower: vertexLow, upper: vertexHigh) }) { face in
            let ids = index.triangles[face].corners
            guard (0..<3).contains(where: { active[ids[$0]] != nil }) else { return }
            let t = index[face]
            let share = simd_length(simd_cross(t.b - t.a, t.c - t.a)) / 6
            for i in 0..<3 where active[ids[i]] != nil {
                stars[ids[i], default: []].append(face)
                dual[ids[i], default: 0] += share
            }
        }
        var effective = 0.0
        var modalArea = 0.0
        var vertices: [Int: Vertex] = [:]
        for id in active.keys.sorted() {
            guard let weight = active[id], let area = dual[id], area > 0, let star = stars[id] else { continue }
            effective += weight
            modalArea += weight * (weight / area)
            vertices[id] = Vertex(weightedArea: weight, dualArea: area, incidentFaces: star)
        }
        guard effective.isFinite, effective > 0, modalArea.isFinite else { return nil }
        return Patch(origin: origin, reach: max(span.x, span.y), effectiveArea: effective,
                     peakModeToMean: modalArea / effective, vertices: vertices)
    }

    private static func clip(_ polygon: [Point], to plane: Point) -> [Point] {
        guard var previous = polygon.last else { return [] }
        var previousDistance = simd_dot(previous, plane)
        var result: [Point] = []
        for point in polygon {
            let distance = simd_dot(point, plane)
            if (previousDistance < 0) != (distance < 0) {
                result.append(previous + (previousDistance / (previousDistance - distance)) * (point - previous))
            }
            if distance >= 0 { result.append(point) }
            previous = point
            previousDistance = distance
        }
        return result
    }

    private static func edgeHasInterior(_ planes: [Point], _ i: Int, _ j: Int) -> Bool {
        var low = 0.0
        var high = 1.0
        for plane in planes {
            let a = plane[i]
            let b = plane[j]
            if a <= 0 && b <= 0 { return false }
            if a < 0 { low = max(low, a / (a - b)) }
            if b < 0 { high = min(high, a / (a - b)) }
        }
        return low < high
    }

    private static func integrate(_ polygon: [Point], region: FaceRegion, ellipse: Bool) -> Point {
        var result = Point.zero
        for k in 1..<(polygon.count - 1) {
            let a = polygon[0]
            let b = polygon[k]
            let c = polygon[k + 1]
            let area = abs(simd_dot(a, simd_cross(b, c))) * region.area
            for sample in quadrature {
                let p = sample.p.x * a + sample.p.y * b + sample.p.z * c
                let uv = p.x * region.uv[0] + p.y * region.uv[1] + p.z * region.uv[2]
                let h = ellipse ? max(0, 1 - simd_length_squared(uv)) : max(0, 1 - uv.x * uv.x) * max(0, 1 - uv.y * uv.y)
                result += (sample.weight * area * h * h) * p
            }
        }
        return result
    }
}

// Read-only traversal of the existing single-mesh BVH. This does not change
// geometry construction, ordering, broad-phase collision or contact code.
private extension ImportedRigidContact {
    func visitSurfaceFaces(where includes: (Bounds) -> Bool, visit: (Int) -> Void) {
        guard !nodes.isEmpty else { return }
        var stack = [0]
        while let id = stack.popLast() {
            let node = nodes[id]
            guard includes(node.bounds) else { continue }
            if let children = node.children {
                stack.append(children.y)
                stack.append(children.x)
            } else {
                for face in node.range where includes(triangles[face].bounds) { visit(face) }
            }
        }
    }
}

private extension ImportedRigidContact.Bounds {
    func overlapsBox(lower: SIMD3<Double>, upper: SIMD3<Double>) -> Bool {
        simd_reduce_min(SIMD3<Double>(self.upper) - lower) >= 0 &&
            simd_reduce_min(upper - SIMD3<Double>(self.lower)) >= 0
    }
}
