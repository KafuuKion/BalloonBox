import simd

/// Finite supporting faces from the authored, centered rectangular pad mesh.
struct ImportedFinitePadContact {
    typealias Point = SIMD3<Double>
    private struct Plane {
        let normal: Point
        let offset: Double

        func gap(_ point: Point) -> Double { simd_dot(normal, point) - offset }
    }

    private struct Vertex {
        let location: Point
        let weights: Point
    }

    private let planes: [Plane]
    private let bounds: ImportedRigidContact.Bounds
    private let pose: ImportedRigidContact.Pose
    private let unitAxes: [Point]

    init?(_ geometry: ImportedDoublePressMembrane.ToolContact.Geometry) {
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
        guard planes.count == 6, planes.allSatisfy({ plane in
            planes.contains { $0.normal == -plane.normal } &&
                planes.allSatisfy { other in
                    let dot = simd_dot(plane.normal, other.normal)
                    return dot == 0 || dot == 1 || dot == -1
                }
        }) else { return nil }
        guard corners.count == 8, corners.allSatisfy({ corner in
            planes.filter { $0.gap(corner) == 0 }.count == 3
        }) else { return nil }
        self.planes = planes
        self.bounds = bounds
        let pose = ImportedRigidContact.Pose(position: geometry.origin, orientation: geometry.orientation)
        self.pose = pose
        self.unitAxes = planes.map { pose.rotation * $0.normal }
    }

    private func clip(_ polygon: [Vertex], at plane: Plane) -> [Vertex] {
        guard var before = polygon.last else { return [] }
        var result: [Vertex] = []
        var beforeGap = plane.gap(before.location)
        for after in polygon {
            let afterGap = plane.gap(after.location)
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
                                positions: [Int: SIMD3<Float>], expandingBy rounding: Bool = false) -> [Int] {
        guard !index.nodes.isEmpty else { return [] }
        var padding = Point.zero
        for (id, position) in positions {
            padding = simd_max(padding, simd_abs(Point(position) - Point(mesh.positions[id])))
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

    /// One nonlinear sweep over real shell triangles and finite pad-face prisms.
    /// A vertex outside the prism is not itself constrained to the supporting plane.
    func correct(index: ImportedRigidContact, mesh: PhotoMesh, positions: inout [Int: SIMD3<Float>],
                 corrected: inout Set<Int>) -> Bool? {
        let candidates = potentialFaces(index: index, mesh: mesh, positions: positions)
        let inverse = pose.rotation.transpose
        var changed = false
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
            for (planeID, plane) in planes.enumerated() {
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
        return changed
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

    /// A support witness must lie on the finite face, up to coordinate rounding.
    /// The face prism can produce a valid witness inside a source edge.
    func tangentSupport(index: ImportedRigidContact, mesh: PhotoMesh, positions: [Int: SIMD3<Float>],
                        loaded: ImportedRigidContact.LoadedPressPatch) -> ImportedRigidContact.SurfaceContact? {
        let candidates = potentialFaces(index: index, mesh: mesh, positions: positions, expandingBy: true)
        for id in candidates {
            let corners = index.triangles[id].corners
            let ids = [corners.x, corners.y, corners.z]
            guard ids.contains(where: { positions[$0] != nil }) else { continue }
            let points = ids.map { Point(positions[$0] ?? mesh.positions[$0]) }
            let original = ids.map { Point(mesh.positions[$0]) }
            let sample = triangle(points)
            for (planeID, plane) in planes.enumerated() where simd_dot(unitAxes[planeID], loaded.axis) > 0 {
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
