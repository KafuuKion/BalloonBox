import simd

/// Finite supporting faces from the authored, centered rectangular pad mesh.
struct ImportedFinitePadContact {
    typealias Point = SIMD3<Double>
    typealias RoundCorrection = (SIMD3<Int>, Point, Point, Double, inout [Int: SIMD3<Float>], inout Set<Int>) -> Bool?
    private struct Plane {
        let normal: Point
        let offset: Double

        func gap(_ point: Point) -> Double { simd_dot(normal, point) - offset }
    }

    private struct Vertex {
        let location: Point
        let weights: Point
    }

    private let geometry: ImportedDoublePressMembrane.ToolContact.Geometry
    private let planes: [Plane]
    private let bounds: ImportedRigidContact.Bounds
    private let pose: ImportedRigidContact.Pose
    private let unitAxes: [Point]

    init?(_ geometry: ImportedDoublePressMembrane.ToolContact.Geometry) {
        self.init(geometry, pairedExperiment: false)
    }

    init?(_ geometry: ImportedDoublePressMembrane.ToolContact.Geometry, pairedExperiment: Bool) {
        let tool = geometry.mesh
        guard let bounds = tool.nodes.first?.bounds, tool.triangles.count == 12,
              tool.triangles.allSatisfy(\.isClosedPlacementFace) else { return nil }
        var corners: Set<Point> = []
        var planes: [Plane] = []
        for i in tool.triangles.indices {
            let triangle = tool[i]
            corners.formUnion([triangle.a, triangle.b, triangle.c])
            let normal = triangle.normal
            let offset = simd_dot(normal, triangle.a)
            guard offset > 0 else { return nil }
            if !planes.contains(where: { $0.normal == normal && $0.offset == offset }) {
                planes.append(Plane(normal: normal, offset: offset))
            }
        }
        // The face-prism constraints require a rectangular solid. Confirm its
        // original faces have exactly three perpendicular pairs of normals.
        guard planes.count == 6, !pairedExperiment || Set(planes.map(\.normal)).count == 6,
              planes.allSatisfy({ plane in
            planes.contains { $0.normal == -plane.normal } &&
                planes.allSatisfy { other in
                    let dot = simd_dot(plane.normal, other.normal)
                    if pairedExperiment {
                        return dot == 0 || other.normal == plane.normal || other.normal == -plane.normal
                    }
                    return dot == 0 || dot == 1 || dot == -1
                }
        }) else { return nil }
        guard corners.count == 8, corners.allSatisfy({ corner in
            planes.filter { $0.gap(corner) == 0 }.count == 3
        }) else { return nil }
        self.geometry = geometry
        self.planes = planes
        self.bounds = bounds
        let pose = ImportedRigidContact.Pose(position: geometry.origin, orientation: geometry.orientation)
        self.pose = pose
        self.unitAxes = planes.map { pose.rotation * $0.normal }
    }

    /// Actual source box proof plus axis-alignment. An AABB alone cannot
    /// select a finite paired-wall plane or identify a real chamber tool.
    var pairedExperimentAxialBounds: ImportedRigidContact.Bounds? {
        let c = pose.rotation.columns
        guard c.0 == SIMD3<Double>(1,0,0), c.1 == SIMD3<Double>(0,1,0), c.2 == SIMD3<Double>(0,0,1),
              unitAxes.allSatisfy({ direction in direction.indices.filter{direction[$0] != 0}.count == 1 })
        else { return nil }
        return bounds
    }

    private func clip(_ polygon: [Vertex], at plane: Plane) -> [Vertex] {
        clip(polygon) { plane.gap($0.location) }
    }

    private func clip(_ polygon: [Vertex], gap: (Vertex) -> Double) -> [Vertex] {
        guard var before = polygon.last else { return [] }
        var result: [Vertex] = []
        var beforeGap = gap(before)
        for after in polygon {
            let afterGap = gap(after)
            if (beforeGap <= 0) != (afterGap <= 0) {
                let t = beforeGap / (beforeGap - afterGap)
                result.append(Vertex(location: before.location + t * (after.location - before.location),
                                     weights: before.weights + t * (after.weights - before.weights)))
            }
            if afterGap <= 0 { result.append(after) }
            before = after
            beforeGap = afterGap
        }
        return result
    }

    private func prism(_ triangle: [Vertex], for face: Plane) -> [Vertex] {
        planes.reduce(triangle) { polygon, plane in
            simd_dot(face.normal, plane.normal) == 0 ? clip(polygon, at: plane) : polygon
        }
    }

    private func triangle(_ points: [Point]) -> [Vertex] {
        let inverse = pose.rotation.transpose
        return points.enumerated().map { index, point in
            var weights = Point.zero
            weights[index] = 1
            return Vertex(location: inverse * (point - pose.position), weights: weights)
        }
    }

    private func potentialFaces(index: ImportedRigidContact, mesh: PhotoMesh,
                                positions: [Int: SIMD3<Float>], alsoIncluding start: [Int: SIMD3<Float>] = [:],
                                expandingBy rounding: Bool = false) -> [Int] {
        guard !index.nodes.isEmpty else { return [] }
        var padding = Point.zero
        for offsets in [positions, start] {
            for (id, position) in offsets {
                padding = simd_max(padding, simd_abs(Point(position) - Point(mesh.positions[id])))
            }
        }
        if rounding {
            for direction in 0..<3 {
                // Broad phase only: include the adjacent representable coordinate.
                let scale = Float(abs(pose.position[direction]) + simd_reduce_max(padding) +
                                  Double(simd_reduce_max(simd_max(simd_abs(bounds.lower), simd_abs(bounds.upper)))))
                padding[direction] += 2 * Double(scale.ulp)
            }
        }
        var result: [Int] = []
        var pending = [0]
        while let nodeID = pending.popLast() {
            let node = index.nodes[nodeID]
            guard node.bounds.overlaps(bounds, transformedBy: pose, padding: padding) else { continue }
            if let children = node.children {
                pending.append(children.y)
                pending.append(children.x)
            } else {
                result.append(contentsOf: node.range.filter {
                    index.triangles[$0].bounds.overlaps(bounds, transformedBy: pose, padding: padding)
                })
            }
        }
        return result
    }

    private func planeRoundoff(_ point: Point) -> Double {
        let extent = Double(simd_reduce_max(simd_max(simd_abs(bounds.lower), simd_abs(bounds.upper))))
        return 16 * Double.ulpOfOne * (extent + simd_length(point))
    }

    func rotatedFrom(_ witness: ImportedRigidContact.SurfaceContact) -> Bool {
        let before = simd_normalize(witness.contact.normal)
        return unitAxes.allSatisfy { simd_dot($0, before) < 1 - 64 * Double.ulpOfOne }
    }

    func carryingCorrection(_ previous: SIMD3<Float>, toward target: SIMD3<Float>,
                            from before: ImportedDoublePressMembrane.ToolContact.Pose?,
                            retention: Double) -> SIMD3<Float>? {
        let oldLocal = before.map { $0.rotation.inverse.act(Point(previous) - $0.origin) }
            ?? (pose.rotation.transpose * (Point(previous) - pose.position))
        let halfThickness = planes.map(\.offset).min()!
        guard bounds.distanceSquared(to: oldLocal) <= halfThickness * halfThickness else { return nil }
        let localTarget = pose.rotation.transpose * (Point(target) - pose.position)
        var result = localTarget + retention * (oldLocal - localTarget)
        if let face = planes.max(by: { $0.gap(oldLocal) < $1.gap(oldLocal) }),
           face.gap(oldLocal) >= -planeRoundoff(oldLocal) {
            // A retained point can slide off its old face, but interpolating
            // toward the pressure predictor cannot send it through that face.
            result -= min(0, face.gap(result)) * face.normal
        }
        return SIMD3<Float>(pose.apply(result))
    }

    func distanceSquared(to point: SIMD3<Float>) -> Double {
        bounds.distanceSquared(to: pose.rotation.transpose * (Point(point) - pose.position))
    }

    func penetrates(_ shell: ImportedRigidContact, positions: [Int: SIMD3<Float>]) -> Bool {
        shell.hasPlacementPenetration(with: geometry.mesh, obstacleOrigin: geometry.origin,
                                      obstacleRotation: geometry.orientation, positions: positions)
    }

    func containsInterior(_ point: Point, clearance: Double) -> Bool {
        let local = pose.rotation.transpose * (point - pose.position)
        return planes.allSatisfy { $0.gap(local) < -clearance - planeRoundoff(local) }
    }

    func wideFace(alignedWith inward: Point) -> Int? {
        guard let face = planes.indices.max(by: { simd_dot(unitAxes[$0], inward) < simd_dot(unitAxes[$1], inward) }),
              simd_dot(unitAxes[face], inward) > 0,
              planes.allSatisfy({ $0.offset >= planes[face].offset }) else { return nil }
        return face
    }

    func normal(onFace face: Int) -> Point { unitAxes[face] }

    func loadedWideFace(along axis: Point, supportedBy witness: ImportedRigidContact.SurfaceContact) -> Int? {
        func closestFace(to normal: Point) -> Int {
            planes.indices.max { simd_dot(unitAxes[$0], normal) < simd_dot(unitAxes[$1], normal) }!
        }
        let id = closestFace(to: axis)
        guard closestFace(to: witness.contact.normal) == id else { return nil }
        // Only keep a load that is actually normal to one of the two broad
        // faces of the thin pad. A load acquired on a side keeps its own solve.
        return planes.allSatisfy { $0.offset >= planes[id].offset } ? id : nil
    }

    func hasReleasedAlongEdge(_ previous: SIMD3<Float>, toward target: SIMD3<Float>, faceID: Int) -> Bool {
        let face = planes[faceID]
        let inverse = pose.rotation.transpose
        let from = inverse * (Point(previous) - pose.position)
        let to = inverse * (Point(target) - pose.position)
        // Limit an exiting correction to the same slab as the loaded face.
        let depth = face.gap(from)
        guard abs(depth) <= 2 * face.offset else { return false }
        return planes.contains { side in
            simd_dot(face.normal, side.normal) == 0 &&
                side.gap(from) > planeRoundoff(from) && side.gap(to) > planeRoundoff(to)
        }
    }

    /// One nonlinear sweep over real shell triangles and finite pad-face prisms.
    /// A vertex outside the prism is not itself constrained to the supporting plane.
    func correct(index: ImportedRigidContact, mesh: PhotoMesh, positions: inout [Int: SIMD3<Float>],
                 corrected: inout Set<Int>, captureWitness: Bool = false, continuingFace: Int? = nil,
                 constrainRound: RoundCorrection? = nil)
        -> (changed: Bool, witness: ImportedRigidContact.SurfaceContact?)? {
        let candidates = potentialFaces(index: index, mesh: mesh, positions: positions)
        let inverse = pose.rotation.transpose
        var changed = false
        var witness: ImportedRigidContact.SurfaceContact?
        for id in candidates {
            let corners = index.triangles[id].corners
            let ids = [corners.x, corners.y, corners.z]
            var points = ids.map { Point(positions[$0] ?? mesh.positions[$0]) }
            let sample = triangle(points)
            let intersected = planes.reduce(sample, clip)
            guard !intersected.isEmpty else { continue }
            let center = intersected.reduce(Point.zero) { $0 + $1.location } / Double(intersected.count)
            guard planes.allSatisfy({ $0.gap(center) < -planeRoundoff(center) }) else { continue }

            var best: (index: Int, points: [Vertex], cost: Double)?
            for (planeID, plane) in planes.enumerated() where continuingFace == nil || planeID == continuingFace {
                let cropped = prism(sample, for: plane)
                let cost = cropped.reduce(0.0) { sum, vertex in
                    let depth = min(0, plane.gap(vertex.location))
                    return sum + depth * depth / simd_length_squared(vertex.weights)
                }
                if cost < (best?.cost ?? .infinity) { best = (planeID, cropped, cost) }
            }
            guard let best else { return nil }
            let face = planes[best.index]
            let direction = unitAxes[best.index]
            for constraint in best.points {
                let w = constraint.weights
                let point = w.x * points[0] + w.y * points[1] + w.z * points[2]
                let local = inverse * (point - pose.position)
                let gap = face.gap(local)
                guard gap < -planeRoundoff(local) else { continue }
                if captureWitness, -gap > (witness?.contact.depth ?? 0) {
                    let rest = w.x * Point(mesh.positions[ids[0]]) + w.y * Point(mesh.positions[ids[1]]) +
                        w.z * Point(mesh.positions[ids[2]])
                    witness = .init(contact: .init(normal: direction, depth: -gap, point: point),
                        restPoint: rest, vertexIndices: corners, usesDeformedTriangle: ids.contains { positions[$0] != nil },
                        supportPoint: rest, supportAxis: direction)
                }
                if let constrainRound {
                    guard let moved = constrainRound(corners, w, direction, -gap, &positions, &corrected)
                    else { return nil }
                    changed = changed || moved
                    points = ids.map { Point(positions[$0] ?? mesh.positions[$0]) }
                    continue
                }
                let multiplier = -gap / simd_length_squared(w)
                for corner in 0..<3 where w[corner] > 0 {
                    let target = points[corner] + (multiplier * w[corner]) * direction
                    guard let stored = Self.roundOutward(target, direction: direction) else { return nil }
                    if Point(stored) != points[corner] {
                        positions[ids[corner]] = stored
                        corrected.insert(ids[corner])
                        points[corner] = Point(stored)
                        changed = true
                    }
                }
            }
        }
        return (changed, witness)
    }

    private static func roundOutward(_ point: Point, direction: Point) -> SIMD3<Float>? {
        var stored = SIMD3<Float>(point)
        guard stored.indices.allSatisfy({ stored[$0].isFinite }) else { return nil }
        let axis = (0..<3).max { abs(direction[$0]) < abs(direction[$1]) }!
        while simd_dot(Point(stored) - point, direction) < 0 {
            let before = stored[axis]
            stored[axis] = direction[axis] > 0 ? before.nextUp : before.nextDown
            guard stored[axis].isFinite, stored[axis] != before else { return nil }
        }
        return stored
    }

    // The expansion weights and distance to the entered face both vary linearly
    // over a triangle. Clip its projection to the actual pad face first. The
    // ratio of distance to closing speed attains its minimum at a clipped vertex.
    func expansionLimit(index: ImportedRigidContact, mesh: PhotoMesh, chamber: DonutAirChamber,
                        local: [Int: SIMD3<Float>], swept: [Int: SIMD3<Float>], upTo amplitude: Double) -> Double? {
        let direction = pose.rotation.transpose * DonutAirChamber.expansionAxis
        var first: Double?
        for id in potentialFaces(index: index, mesh: mesh, positions: swept, alsoIncluding: local, expandingBy: true) {
            let corners = index.triangles[id].corners
            let indices = [corners.x, corners.y, corners.z]
            let weights = Point(chamber.expansionWeightAndGradient(at: corners.x).weight,
                                chamber.expansionWeightAndGradient(at: corners.y).weight,
                                chamber.expansionWeightAndGradient(at: corners.z).weight)
            guard simd_reduce_max(weights) > 0 else { continue }
            let source = triangle(indices.map { Point(local[$0] ?? mesh.positions[$0]) })
            for plane in planes {
                let speed = -simd_dot(plane.normal, direction)
                guard speed > 0 else { continue }
                let gaps = Point(plane.gap(source[0].location), plane.gap(source[1].location), plane.gap(source[2].location))
                guard simd_reduce_max(gaps) >= 0 else { continue }
                let distances = gaps - amplitude * speed * weights
                guard simd_reduce_min(distances) <= 0 else { continue }
                let projected = (0..<3).map { corner in
                    Vertex(location: source[corner].location + direction * (gaps[corner] / speed),
                           weights: source[corner].weights)
                }
                let outside = clip(projected) { -simd_dot(gaps, $0.weights) }
                for point in prism(outside, for: plane) {
                    let closing = speed * simd_dot(weights, point.weights)
                    guard closing > 0 else { continue }
                    let limit = max(0, simd_dot(gaps, point.weights)) / closing
                    if limit <= (first ?? amplitude) { first = limit }
                }
            }
        }
        return first
    }

    /// A support witness must lie on the finite face, up to coordinate rounding.
    /// The face prism can produce a valid witness inside a source edge.
    func tangentSupport(index: ImportedRigidContact, mesh: PhotoMesh, positions: [Int: SIMD3<Float>],
                        loaded: ImportedRigidContact.LoadedPressPatch, onFace: Int? = nil)
        -> ImportedRigidContact.SurfaceContact? {
        let candidates = potentialFaces(index: index, mesh: mesh, positions: positions, expandingBy: true)
        for id in candidates {
            let corners = index.triangles[id].corners
            let ids = [corners.x, corners.y, corners.z]
            guard ids.contains(where: { positions[$0] != nil }) else { continue }
            let points = ids.map { Point(positions[$0] ?? mesh.positions[$0]) }
            let original = ids.map { Point(mesh.positions[$0]) }
            let sample = triangle(points)
            for (planeID, plane) in planes.enumerated()
            where (onFace == nil || planeID == onFace) && simd_dot(unitAxes[planeID], loaded.axis) > 0 {
                let normal = unitAxes[planeID]
                for witness in prism(sample, for: plane) {
                    let w = witness.weights
                    let rest = w.x * original[0] + w.y * original[1] + w.z * original[2]
                    guard simd_length_squared(rest - loaded.anchor) < loaded.radius * loaded.radius else { continue }
                    let point = w.x * points[0] + w.y * points[1] + w.z * points[2]
                    let resolution = 2 * (0..<3).reduce(0.0) {
                        $0 + abs(normal[$1]) * Double(Float(point[$1]).ulp)
                    }
                    guard abs(plane.gap(witness.location)) <= resolution + planeRoundoff(witness.location) else { continue }
                    return .init(contact: .init(normal: normal, depth: 0, point: point), restPoint: rest,
                                 vertexIndices: corners, usesDeformedTriangle: true,
                                 supportPoint: loaded.anchor, supportAxis: loaded.axis)
                }
            }
        }
        return nil
    }
}
