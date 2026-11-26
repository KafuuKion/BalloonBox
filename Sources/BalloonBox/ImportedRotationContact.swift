import simd

/// Finds the first new surface contact along a fixed-centre turn that starts separated.
/// The pivot, orientation and unit axis are expressed in the stationary mesh's local frame.
enum ImportedRotationContact {
    private typealias Point = ImportedRigidContact.Point
    private typealias Triangle = ImportedRigidContact.Triangle

    struct Hit {
        let fraction: Double
    }

    static func firstHit(
        moving: ImportedRigidContact, stationary: ImportedRigidContact,
        pivot: SIMD3<Double>, orientation: simd_quatd, axis: SIMD3<Double>, radians: Double
    ) -> Hit? {
        guard radians.isFinite, radians != 0, !moving.isEmpty, !stationary.isEmpty else { return nil }
        let directedAxis = radians < 0 ? -axis : axis
        let travel = abs(radians)
        // Inverting the relative motion keeps the smaller mesh moving in the traversal.
        let angle: Double?
        if moving.triangles.count > stationary.triangles.count {
            let inverse = orientation.inverse
            let sweep = Sweep(pivot: .zero, offset: inverse.act(-pivot), orientation: inverse,
                              axis: inverse.act(-directedAxis))
            angle = sweep.firstAngle(moving: stationary, stationary: moving, travel: travel)
        } else {
            let sweep = Sweep(pivot: pivot, offset: .zero, orientation: orientation, axis: directedAxis)
            angle = sweep.firstAngle(moving: moving, stationary: stationary, travel: travel)
        }
        return angle.map { Hit(fraction: $0 / travel) }
    }

    private struct Sweep {
        let pivot: Point
        let offset: Point
        let orientation: simd_quatd
        let axis: Point

        func firstAngle(moving: ImportedRigidContact, stationary: ImportedRigidContact, travel: Double) -> Double? {
            // Geometry is periodic. Subdivide the search only to tighten the swept bounds.
            let total = min(travel, 2 * .pi)
            let count = Int(ceil(total / (.pi / 90)))
            for part in 0..<count {
                let start = total * Double(part) / Double(count)
                let end = total * Double(part + 1) / Double(count)
                let span = Span(sweep: self, start: start, end: end)
                if let local = span.firstAngle(moving: moving, stationary: stationary) { return start + local }
            }
            return nil
        }
    }

    private struct Span {
        let pivot: Point
        let axis: Point
        let length: Double
        let first: ImportedRigidContact.Pose
        let last: ImportedRigidContact.Pose
        let offsetInMesh: Point

        init(sweep: Sweep, start: Double, end: Double) {
            pivot = sweep.pivot
            axis = sweep.axis
            length = end - start
            let startTurn = simd_quatd(angle: start, axis: axis)
            let endTurn = simd_quatd(angle: end, axis: axis)
            first = ImportedRigidContact.Pose(position: startTurn.act(sweep.offset),
                                             orientation: startTurn * sweep.orientation)
            last = ImportedRigidContact.Pose(position: endTurn.act(sweep.offset),
                                            orientation: endTurn * sweep.orientation)
            offsetInMesh = sweep.orientation.inverse.act(sweep.offset)
        }

        private struct SweptBounds {
            let lower: Point
            let upper: Point

            func overlaps(_ other: ImportedRigidContact.Bounds, relativeTo pivot: Point) -> Bool {
                simd_reduce_min(upper - (Point(other.lower) - pivot)) >= 0 &&
                    simd_reduce_min((Point(other.upper) - pivot) - lower) >= 0
            }
        }

        private func swept(_ bounds: ImportedRigidContact.Bounds) -> SweptBounds {
            let lower = Point(bounds.lower)
            let upper = Point(bounds.upper)
            let centre = (lower + upper) * 0.5
            let extent = (upper - lower) * 0.5
            let firstCentre = first.apply(centre)
            let lastCentre = last.apply(centre)
            let firstExtent = first.absoluteRotation * extent
            let lastExtent = last.absoluteRotation * extent
            // Each coordinate's angular acceleration is bounded by the pivot radius.
            // Its deviation from the endpoint chord is at most radius * angle² / 8.
            let radius = simd_length(simd_abs(offsetInMesh + centre) + extent)
            let arithmetic = 64 * Double.ulpOfOne * (radius + simd_length(pivot))
            let padding = Point(repeating: radius * length * length / 8 + arithmetic)
            return SweptBounds(lower: simd_min(firstCentre - firstExtent, lastCentre - lastExtent) - padding,
                               upper: simd_max(firstCentre + firstExtent, lastCentre + lastExtent) + padding)
        }

        func firstAngle(moving: ImportedRigidContact, stationary: ImportedRigidContact) -> Double? {
            var movingBounds: [Int: SweptBounds] = [:]
            var stack = [SIMD2(0, 0)]
            var earliest: Double?
            while let pair = stack.popLast() {
                let rotating = moving.nodes[pair.x]
                let fixed = stationary.nodes[pair.y]
                let bounds: SweptBounds
                if let cached = movingBounds[pair.x] {
                    bounds = cached
                } else {
                    bounds = swept(rotating.bounds)
                    movingBounds[pair.x] = bounds
                }
                guard bounds.overlaps(fixed.bounds, relativeTo: pivot) else { continue }
                if let children = rotating.children, fixed.children == nil || rotating.range.count > fixed.range.count {
                    stack.append([children.x, pair.y])
                    stack.append([children.y, pair.y])
                } else if let children = fixed.children {
                    stack.append([pair.x, children.x])
                    stack.append([pair.x, children.y])
                } else {
                    for a in rotating.range {
                        let rotatingFaceBounds = swept(moving.triangles[a].bounds)
                        let first = moving[a].transformed(by: self.first)
                        for b in fixed.range where rotatingFaceBounds.overlaps(stationary.triangles[b].bounds, relativeTo: pivot) {
                            let face = stationary[b]
                            let second = Triangle(a: face.a - pivot, b: face.b - pivot, c: face.c - pivot)
                            let pair = Features(moving: first, stationary: second, axis: axis)
                            if let angle = pair.firstAngle(upTo: earliest ?? length) { earliest = angle }
                            if earliest == 0 { return 0 }
                        }
                    }
                }
            }
            return earliest
        }
    }

    private struct Equation {
        let constant: Double
        let cosine: Double
        let sine: Double
        let error: Double

        static func rotatingDot(_ point: Point, normal: Point, axis: Point, subtract: Double) -> Self {
            let parallel = axis * simd_dot(axis, point)
            let radial = point - parallel
            return Self(constant: simd_dot(normal, parallel) - subtract,
                        cosine: simd_dot(normal, radial), sine: simd_dot(normal, simd_cross(axis, radial)),
                        error: 64 * Double.ulpOfOne * (simd_length(point) * simd_length(normal) + abs(subtract)))
        }

        static func - (lhs: Self, rhs: Self) -> Self {
            Self(constant: lhs.constant - rhs.constant, cosine: lhs.cosine - rhs.cosine,
                 sine: lhs.sine - rhs.sine, error: lhs.error + rhs.error)
        }

        var isIdenticallyZero: Bool { max(abs(constant), abs(cosine), abs(sine)) <= error }

        // All roots of C + A cos(angle) + B sin(angle) on this span, including tangencies.
        func roots(upTo limit: Double, visit: (Double) -> Void) {
            let amplitude = sqrt(cosine * cosine + sine * sine)
            guard amplitude > error, abs(constant) <= amplitude + error else { return }
            let phase = atan2(sine, cosine)
            let delta = acos(simd_clamp(-constant / amplitude, -1, 1))
            let angularError = 64 * Double.ulpOfOne
            func visitRoot(_ root: Double) {
                var angle = root
                if angle < -angularError { angle += 2 * .pi }
                if angle >= 2 * .pi - angularError { angle -= 2 * .pi }
                if angle >= -angularError && angle <= limit + angularError {
                    visit(simd_clamp(angle, 0, limit))
                }
            }
            visitRoot(phase - delta)
            if delta > 0 && delta < .pi { visitRoot(phase + delta) }
        }
    }

    private struct Edge {
        let start: Point
        let direction: Point

        init(_ start: Point, _ end: Point) {
            self.start = start
            direction = end - start
        }
    }

    private struct Face {
        let vertices: [Point]
        let edges: [Edge]
        let normal: Point

        init(_ triangle: Triangle) {
            vertices = [triangle.a, triangle.b, triangle.c]
            edges = [Edge(triangle.a, triangle.b), Edge(triangle.b, triangle.c), Edge(triangle.c, triangle.a)]
            normal = triangle.normal
        }

        func contains(_ point: Point, roundoff: Double) -> Bool {
            guard abs(simd_dot(normal, point - vertices[0])) <= roundoff else { return false }
            return edges.allSatisfy { edge in
                let side = simd_dot(simd_cross(edge.direction, point - edge.start), normal)
                return side >= -roundoff * simd_length(edge.direction)
            }
        }
    }

    private struct Features {
        let moving: Face
        let stationary: Face
        let axis: Point
        let roundoff: Double

        init(moving: Triangle, stationary: Triangle, axis: Point) {
            self.moving = Face(moving)
            self.stationary = Face(stationary)
            self.axis = axis
            let coordinateScale = (self.moving.vertices + self.stationary.vertices).map(simd_length).max() ?? 0
            roundoff = 256 * Double.ulpOfOne * coordinateScale
        }

        func firstAngle(upTo limit: Double) -> Double? {
            var earliest: Double?
            for vertex in moving.vertices {
                if let angle = vertexAngle(vertex, against: stationary, axis: axis, upTo: earliest ?? limit) {
                    earliest = angle
                }
            }
            // In the moving frame the stationary vertex follows the inverse arc.
            for vertex in stationary.vertices {
                if let angle = vertexAngle(vertex, against: moving, axis: -axis, upTo: earliest ?? limit) {
                    earliest = angle
                }
            }
            for edge in moving.edges {
                for fixed in stationary.edges {
                    if let angle = edgeAngle(edge, against: fixed, upTo: earliest ?? limit) { earliest = angle }
                }
            }
            return earliest
        }

        private func vertexAngle(_ vertex: Point, against face: Face, axis: Point, upTo limit: Double) -> Double? {
            let plane = Equation.rotatingDot(vertex, normal: face.normal, axis: axis,
                                             subtract: simd_dot(face.normal, face.vertices[0]))
            var earliest: Double?
            func verify(_ angle: Double) {
                guard angle <= (earliest ?? limit) else { return }
                let point = simd_quatd(angle: angle, axis: axis).act(vertex)
                if face.contains(point, roundoff: roundoff) { earliest = angle }
            }
            if plane.isIdenticallyZero {
                verify(0)
                // A vertex that stays in the plane can first enter only through a side.
                for edge in face.edges {
                    let normal = simd_cross(edge.direction, face.normal)
                    let side = Equation.rotatingDot(vertex, normal: normal, axis: axis,
                                                    subtract: simd_dot(normal, edge.start))
                    side.roots(upTo: earliest ?? limit, visit: verify)
                }
            } else {
                plane.roots(upTo: limit, visit: verify)
            }
            return earliest
        }

        private func edgeAngle(_ edge: Edge, against fixed: Edge, upTo limit: Double) -> Double? {
            // The scalar triple product for supporting-line coplanarity has two
            // rotating terms. Rotating the cross product preserves its coefficients.
            let first = Equation.rotatingDot(edge.direction, normal: simd_cross(fixed.direction, fixed.start),
                                             axis: axis, subtract: 0)
            let second = Equation.rotatingDot(simd_cross(edge.start, edge.direction), normal: fixed.direction,
                                              axis: axis, subtract: 0)
            var earliest: Double?
            // Persistently coplanar segments can start meeting at an endpoint,
            // which is also a vertex-face event above.
            (first - second).roots(upTo: limit) { angle in
                guard angle <= (earliest ?? limit) else { return }
                let turn = simd_quatd(angle: angle, axis: axis)
                let start = turn.act(edge.start)
                let direction = turn.act(edge.direction)
                let cross = simd_cross(direction, fixed.direction)
                let squared = simd_length_squared(cross)
                guard squared > 0 else { return }
                let between = fixed.start - start
                let alongMoving = simd_dot(simd_cross(between, fixed.direction), cross) / squared
                let alongFixed = simd_dot(simd_cross(between, direction), cross) / squared
                let movingError = roundoff / simd_length(direction)
                let fixedError = roundoff / simd_length(fixed.direction)
                guard alongMoving >= -movingError, alongMoving <= 1 + movingError,
                      alongFixed >= -fixedError, alongFixed <= 1 + fixedError else { return }
                let witness = start + alongMoving * direction
                let other = fixed.start + alongFixed * fixed.direction
                if simd_distance(witness, other) <= roundoff { earliest = angle }
            }
            return earliest
        }
    }
}
