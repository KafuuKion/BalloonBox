import Foundation
import simd

/// Rigid queries on the centered import mesh. The same local index serves every pose.
struct ImportedRigidContact: Sendable {
    typealias Point = SIMD3<Double>

    struct Contact: Sendable {
        let normal: Point
        let depth: Double
        let point: Point
    }

    struct SurfaceContact: Sendable {
        let contact: Contact
        let restPoint: Point
        let vertexIndices: SIMD3<Int>
        let usesDeformedTriangle: Bool
        let supportPoint: Point
        let supportAxis: Point
    }

    struct LoadedPressPatch: Sendable {
        let anchor: Point
        let axis: Point
        let radius: Double
    }

    struct Bounds: Sendable {
        var lower: SIMD3<Float> = SIMD3(repeating: .infinity)
        var upper: SIMD3<Float> = SIMD3(repeating: -.infinity)

        mutating func include(_ other: Self) {
            lower = simd_min(lower, other.lower)
            upper = simd_max(upper, other.upper)
        }

        func distanceSquared(to point: Point) -> Double {
            let distance = simd_max(Point(lower) - point, simd_max(point - Point(upper), .zero))
            return simd_length_squared(distance)
        }

        func overlaps(_ other: Self, transformedBy transform: Pose, padding: Point = .zero) -> Bool {
            let lower = Point(other.lower)
            let upper = Point(other.upper)
            let center = transform.position + transform.rotation * ((lower + upper) * 0.5)
            let half = transform.absoluteRotation * ((upper - lower) * 0.5)
            return simd_reduce_min(center + half - (Point(self.lower) - padding)) >= 0 &&
                simd_reduce_min(Point(self.upper) + padding - (center - half)) >= 0
        }

        func crossesSegment(from origin: Point, along direction: Point, before end: Double, padding: Point) -> Bool {
            let lower = Point(lower) - padding
            let upper = Point(upper) + padding
            var near = 0.0
            var far = end
            for axis in 0..<3 {
                if direction[axis] == 0 {
                    if origin[axis] < lower[axis] || origin[axis] > upper[axis] { return false }
                    continue
                }
                let start = (lower[axis] - origin[axis]) / direction[axis]
                let stop = (upper[axis] - origin[axis]) / direction[axis]
                near = max(near, min(start, stop))
                far = min(far, max(start, stop))
                if near > far { return false }
            }
            return true
        }

        func crossesRay(from origin: Point, along direction: Point) -> Bool {
            let near = (Point(lower) - origin) / direction
            let far = (Point(upper) - origin) / direction
            return simd_reduce_max(simd_min(near, far)) <= simd_reduce_min(simd_max(near, far)) &&
                simd_reduce_min(simd_max(near, far)) > 0
        }
    }

    struct Pose: Sendable {
        let position: Point
        let rotation: simd_double3x3
        let absoluteRotation: simd_double3x3

        init(position: Point, orientation: simd_quatd) {
            self.position = position
            rotation = simd_double3x3(orientation)
            let columns = rotation.columns
            absoluteRotation = simd_double3x3(columns: (simd_abs(columns.0), simd_abs(columns.1), simd_abs(columns.2)))
        }

        func apply(_ point: Point) -> Point { position + rotation * point }
    }

    struct IndexedTriangle: Sendable {
        let corners: SIMD3<Int>
        let bounds: Bounds
    }

    struct Node: Sendable {
        let bounds: Bounds
        let range: Range<Int>
        // A leaf stores its triangles; an internal node stores its two child indices.
        let children: SIMD2<Int>?
    }

    struct Triangle {
        let a: Point
        let b: Point
        let c: Point

        var normal: Point { simd_normalize(simd_cross(b - a, c - a)) }

        func transformed(by pose: Pose) -> Self {
            Self(a: pose.apply(a), b: pose.apply(b), c: pose.apply(c))
        }

        func nearest(to point: Point) -> Point {
            let n = normal
            let projected = point - n * simd_dot(point - a, n)
            if contains(projected, normal: n) { return projected }

            func onEdge(_ a: Point, _ b: Point) -> Point {
                let edge = b - a
                let t = simd_dot(point - a, edge) / simd_length_squared(edge)
                return a + min(1, max(0, t)) * edge
            }

            let first = onEdge(a, b)
            let second = onEdge(b, c)
            let third = onEdge(c, a)
            let firstDistance = simd_length_squared(first - point)
            let secondDistance = simd_length_squared(second - point)
            let thirdDistance = simd_length_squared(third - point)
            if firstDistance <= secondDistance && firstDistance <= thirdDistance { return first }
            return secondDistance <= thirdDistance ? second : third
        }

        private func contains(_ point: Point, normal: Point) -> Bool {
            simd_dot(simd_cross(b - a, point - a), normal) >= 0 &&
                simd_dot(simd_cross(c - b, point - b), normal) >= 0 &&
                simd_dot(simd_cross(a - c, point - c), normal) >= 0
        }

        func intersection(from origin: Point, direction: Point) -> Double? {
            let ab = b - a
            let ac = c - a
            let perpendicular = simd_cross(direction, ac)
            let determinant = simd_dot(ab, perpendicular)
            guard determinant != 0 else { return nil }
            let offset = origin - a
            let u = simd_dot(offset, perpendicular) / determinant
            guard u >= 0, u <= 1 else { return nil }
            let cross = simd_cross(offset, ab)
            let v = simd_dot(direction, cross) / determinant
            guard v >= 0, u + v <= 1 else { return nil }
            return simd_dot(ac, cross) / determinant
        }

        func witness(on plane: Self) -> Point? {
            if let t = plane.intersection(from: a, direction: b - a), (0...1).contains(t) { return a + t * (b - a) }
            if let t = plane.intersection(from: b, direction: c - b), (0...1).contains(t) { return b + t * (c - b) }
            if let t = plane.intersection(from: c, direction: a - c), (0...1).contains(t) { return c + t * (a - c) }
            return nil
        }

        func penetration(into plane: Self, normal: Point) -> Double {
            max(0, -min(simd_dot(a - plane.a, normal), simd_dot(b - plane.a, normal), simd_dot(c - plane.a, normal)))
        }

        var center: Point { a + ((b - a) + (c - a)) / 3 }
    }

    private var vertices: [SIMD3<Float>] = []
    private(set) var triangles: [IndexedTriangle] = []
    private(set) var nodes: [Node] = []
    private var samples: [Point] = []
    private var isClosed = false

    init(meshes: [PhotoMesh]) {
        vertices.reserveCapacity(meshes.reduce(0) { $0 + $1.positions.count })
        triangles.reserveCapacity(meshes.reduce(0) { $0 + $1.indices.count / 3 })
        for mesh in meshes {
            let vertexStart = vertices.count
            let faceStart = triangles.count
            vertices.append(contentsOf: mesh.positions)
            for face in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                let a = Int(mesh.indices[face])
                let b = Int(mesh.indices[face + 1])
                let c = Int(mesh.indices[face + 2])
                guard max(a, b, c) < mesh.positions.count else { continue }
                let p = mesh.positions[a]
                let q = mesh.positions[b]
                let r = mesh.positions[c]
                let normal = simd_cross(Point(q) - Point(p), Point(r) - Point(p))
                let areaSquared = simd_length_squared(normal)
                guard areaSquared > 0, areaSquared.isFinite else { continue }
                let ordered = mesh.reversesWinding ? SIMD3(a, c, b) : SIMD3(a, b, c)
                let bounds = Bounds(lower: simd_min(p, simd_min(q, r)), upper: simd_max(p, simd_max(q, r)))
                triangles.append(IndexedTriangle(corners: ordered &+ SIMD3(repeating: vertexStart), bounds: bounds))
            }
            if faceStart < triangles.count { samples.append(Point(vertices[triangles[faceStart].corners.x])) }
        }
        if !triangles.isEmpty {
            isClosed = Self.hasOnlyClosedBoundaries(vertices: vertices, triangles: triangles)
            nodes.reserveCapacity(triangles.count / 3 + 1)
            _ = build(0..<triangles.count)
        }
    }

    var isEmpty: Bool { nodes.isEmpty }

    /// Source vertices in a local support ball, in the same order as the authored mesh.
    func vertexIndices(near point: Point, radius: Double) -> [Int] {
        guard radius.isFinite, radius > 0, !nodes.isEmpty else { return [] }
        let squaredRadius = radius * radius
        var indices: Set<Int> = []
        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.distanceSquared(to: point) < squaredRadius else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
            } else {
                for face in node.range where triangles[face].bounds.distanceSquared(to: point) < squaredRadius {
                    let corners = triangles[face].corners
                    for vertex in [corners.x, corners.y, corners.z]
                    where simd_length_squared(Point(vertices[vertex]) - point) < squaredRadius {
                        indices.insert(vertex)
                    }
                }
            }
        }
        return indices.sorted()
    }

    private static func hasOnlyClosedBoundaries(vertices: [SIMD3<Float>], triangles: [IndexedTriangle]) -> Bool {
        guard vertices.count <= Int(UInt32.max), triangles.count >= 4 else { return false }
        // Weld exact position duplicates at material/UV seams before counting shared edges.
        var indicesByPosition: [SIMD3<Float>: UInt32] = [:]
        indicesByPosition.reserveCapacity(vertices.count)
        let welded = vertices.enumerated().map { index, point in
            if let previous = indicesByPosition[point] { return previous }
            let id = UInt32(index)
            indicesByPosition[point] = id
            return id
        }
        var edges: [UInt64] = []
        edges.reserveCapacity(triangles.count * 3)
        for triangle in triangles {
            let a = welded[triangle.corners.x]
            let b = welded[triangle.corners.y]
            let c = welded[triangle.corners.z]
            for edge in [SIMD2(a, b), SIMD2(b, c), SIMD2(c, a)] {
                let lower = UInt64(min(edge.x, edge.y))
                let upper = UInt64(max(edge.x, edge.y))
                edges.append((lower << 32) | upper)
            }
        }
        edges.sort()
        guard edges.count.isMultiple(of: 2) else { return false }
        for position in stride(from: 0, to: edges.count, by: 2) {
            guard edges[position] == edges[position + 1], position == 0 || edges[position - 1] != edges[position] else { return false }
        }
        return true
    }

    private mutating func build(_ range: Range<Int>) -> Int {
        var bounds = Bounds()
        for index in range { bounds.include(triangles[index].bounds) }
        let index = nodes.count
        nodes.append(Node(bounds: bounds, range: range, children: nil))
        guard range.count > 8 else { return index }
        let side = bounds.upper - bounds.lower
        let axis = side.x >= side.y && side.x >= side.z ? 0 : side.y >= side.z ? 1 : 2
        let split = bounds.lower[axis] * 0.5 + bounds.upper[axis] * 0.5
        var next = range.lowerBound
        for current in range {
            let box = triangles[current].bounds
            if box.lower[axis] * 0.5 + box.upper[axis] * 0.5 < split {
                triangles.swapAt(next, current)
                next += 1
            }
        }
        if min(next - range.lowerBound, range.upperBound - next) < max(1, range.count / 16) {
            next = range.lowerBound + range.count / 2
        }
        let first = build(range.lowerBound..<next)
        let second = build(next..<range.upperBound)
        nodes[index] = Node(bounds: bounds, range: range, children: [first, second])
        return index
    }

    subscript(face: Int) -> Triangle {
        let indices = triangles[face].corners
        return Triangle(a: Point(vertices[indices.x]), b: Point(vertices[indices.y]), c: Point(vertices[indices.z]))
    }

    private func triangle(_ face: Int, positions: [Int: SIMD3<Float>]) -> Triangle {
        let corners = triangles[face].corners
        return Triangle(a: Point(positions[corners.x] ?? vertices[corners.x]),
                        b: Point(positions[corners.y] ?? vertices[corners.y]),
                        c: Point(positions[corners.z] ?? vertices[corners.z]))
    }

    private func nearest(to point: Point, limit: Double) -> (point: Point, normal: Point, squared: Double)? {
        guard let root = nodes.first, root.bounds.distanceSquared(to: point) <= limit else { return nil }
        var best: (point: Point, normal: Point, squared: Double)?
        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.distanceSquared(to: point) <= (best?.squared ?? limit) else { continue }
            if let children = node.children {
                let left = nodes[children.x].bounds.distanceSquared(to: point)
                let right = nodes[children.y].bounds.distanceSquared(to: point)
                stack.append(left <= right ? children.y : children.x)
                stack.append(left <= right ? children.x : children.y)
            } else {
                for face in node.range {
                    guard triangles[face].bounds.distanceSquared(to: point) <= (best?.squared ?? limit) else { continue }
                    let triangle = self[face]
                    let witness = triangle.nearest(to: point)
                    let squared = simd_length_squared(witness - point)
                    if squared < (best?.squared ?? limit) { best = (witness, triangle.normal, squared) }
                }
            }
        }
        return best
    }

    private func encloses(_ point: Point) -> Bool {
        guard isClosed, let root = nodes.first, root.bounds.distanceSquared(to: point) == 0 else { return false }
        let direction = Point(1, 0.3713906763541037, 0.6180339887498949)
        // Require odd crossings on both ends of a line. An isolated open surface cannot enclose a body.
        return oddCrossings(from: point, direction: direction) && oddCrossings(from: point, direction: -direction)
    }

    private func oddCrossings(from point: Point, direction: Point) -> Bool {
        var distances: [Double] = []
        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.crossesRay(from: point, along: direction) else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
            } else {
                for face in node.range {
                    if let hit = self[face].intersection(from: point, direction: direction), hit > 0 { distances.append(hit) }
                }
            }
        }
        var odd = false
        var previous: Double?
        for distance in distances.sorted() {
            // Merge the same intersection reported by triangles meeting at an edge.
            if let previous, distance - previous <= 16 * max(distance.ulp, previous.ulp) { continue }
            odd.toggle()
            previous = distance
        }
        return odd
    }

    func sphereContact(at center: Point, radius: Double) -> Contact? {
        guard radius > 0, radius.isFinite else { return nil }
        let inside = encloses(center)
        let limit = inside ? .infinity : radius * radius
        guard let hit = nearest(to: center, limit: limit) else { return nil }
        let distance = sqrt(hit.squared)
        let offset = inside ? hit.point - center : center - hit.point
        return Contact(normal: distance > 0 ? offset / distance : hit.normal,
                       depth: inside ? radius + distance : radius - distance, point: hit.point)
    }

    /// Query a second mesh expressed in this mesh's local space. The normal is for moving this mesh.
    func contact(with obstacle: Self, obstacleOrigin: Point, obstacleRotation: simd_quatd) -> Contact? {
        guard !nodes.isEmpty, !obstacle.nodes.isEmpty else { return nil }
        let pose = Pose(position: obstacleOrigin, orientation: obstacleRotation)
        guard nodes[0].bounds.overlaps(obstacle.nodes[0].bounds, transformedBy: pose) else { return nil }
        var stack = [SIMD2(0, 0)]
        var result: Contact?
        while let pair = stack.popLast() {
            let a = nodes[pair.x]
            let b = obstacle.nodes[pair.y]
            guard a.bounds.overlaps(b.bounds, transformedBy: pose) else { continue }
            switch (a.children, b.children) {
            case (nil, nil):
                for aFace in a.range {
                    let first = self[aFace]
                    for bFace in b.range where triangles[aFace].bounds.overlaps(obstacle.triangles[bFace].bounds, transformedBy: pose) {
                        let second = obstacle[bFace].transformed(by: pose)
                        guard let witness = first.witness(on: second) ?? second.witness(on: first) else { continue }
                        let firstNormal = first.normal
                        let secondNormal = second.normal
                        let firstDepth = second.penetration(into: first, normal: firstNormal)
                        let secondDepth = first.penetration(into: second, normal: secondNormal)
                        let useFirst = firstDepth > 0 && (secondDepth == 0 || firstDepth <= secondDepth)
                        let depth = useFirst ? firstDepth : secondDepth
                        if depth > (result?.depth ?? 0) {
                            result = Contact(normal: useFirst ? -firstNormal : secondNormal, depth: depth, point: witness)
                        }
                    }
                }
            case (let children?, nil):
                stack.append([children.x, pair.y])
                stack.append([children.y, pair.y])
            case (nil, let children?):
                stack.append([pair.x, children.x])
                stack.append([pair.x, children.y])
            case (let aChildren?, let bChildren?):
                // Split the larger group first; the other group's bounds still prune those pairs.
                if a.range.count >= b.range.count {
                    stack.append([aChildren.x, pair.y])
                    stack.append([aChildren.y, pair.y])
                } else {
                    stack.append([pair.x, bChildren.x])
                    stack.append([pair.x, bChildren.y])
                }
            }
        }
        return result ?? containedContact(with: obstacle, pose: pose)
    }

    /// Queries the deformed surface exposed to a tool approaching from its center.
    /// The original hierarchy is conservatively expanded by the sparse vertex offsets.
    func exteriorContact(with obstacle: Self, obstacleOrigin: Point, obstacleRotation: simd_quatd,
                         positions: [Int: SIMD3<Float>] = [:],
                         loadedPatch: LoadedPressPatch? = nil) -> SurfaceContact? {
        guard let toolBounds = obstacle.nodes.first?.bounds, obstacle.isClosed, !nodes.isEmpty else { return nil }
        let pose = Pose(position: obstacleOrigin, orientation: obstacleRotation)
        var padding = Point.zero
        for (index, position) in positions {
            guard vertices.indices.contains(index) else { return nil }
            padding = simd_max(padding, simd_abs(Point(position) - Point(vertices[index])))
        }
        let inverseToolRotation = pose.rotation.transpose
        let contactResolution = loadedPatch.map { _ in
            // Centered vertices and scene poses originate in Float coordinates.
            let scale = max(simd_reduce_max(simd_abs(obstacleOrigin)),
                            Double(simd_reduce_max(simd_abs(toolBounds.lower))),
                            Double(simd_reduce_max(simd_abs(toolBounds.upper))))
            return 8 * Double(Float(scale).ulp)
        } ?? 0
        let broadPadding = padding + Point(repeating: contactResolution)
        var result: SurfaceContact?
        var tangent: SurfaceContact?
        var exitsByVertex: [Int: Point] = [:]
        var strongestFace: Int?
        var samplesByFace: [Int: [Point]] = [:]
        var samplesByRestPoint: [Point: (depth: Double, normal: Point)] = [:]
        var exposureByPoint: [Point: Bool] = [:]
        func toolExit(from point: Point) -> Point {
            let local = inverseToolRotation * (point - obstacleOrigin)
            guard obstacle.encloses(local), let nearest = obstacle.nearest(to: local, limit: .infinity) else { return .zero }
            return pose.rotation * (nearest.point - local)
        }

        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.overlaps(toolBounds, transformedBy: pose, padding: broadPadding) else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
                continue
            }
            for face in node.range where triangles[face].bounds.overlaps(toolBounds, transformedBy: pose, padding: broadPadding) {
                let surface = triangle(face, positions: positions)
                let inward = -surface.normal
                guard simd_dot(inward, surface.a - obstacleOrigin) > 0 else { continue }
                let corners = triangles[face].corners
                let deformed = positions[corners.x] != nil || positions[corners.y] != nil || positions[corners.z] != nil
                func consider(_ point: Point, rest: Point, exit: Point) {
                    // Measure actual tool overlap instead of extrapolating a crossing triangle's plane.
                    let depth = simd_dot(inward, exit)
                    guard depth > 0 else {
                        guard result == nil, tangent == nil, deformed, let patch = loadedPatch,
                              simd_dot(patch.axis, inward) > 0,
                              simd_length_squared(rest - patch.anchor) < patch.radius * patch.radius else { return }
                        let local = inverseToolRotation * (point - obstacleOrigin)
                        guard let nearest = obstacle.nearest(to: local, limit: contactResolution * contactResolution),
                              simd_dot(pose.rotation * nearest.normal, inward) > 0,
                              isExposed(face, at: point, from: obstacleOrigin, padding: padding, positions: positions)
                        else { return }
                        // The same finite tool face still supports the deformed patch at numerical tangency.
                        tangent = SurfaceContact(contact: Contact(normal: inward, depth: 0, point: point),
                                                 restPoint: rest, vertexIndices: corners, usesDeformedTriangle: true,
                                                 supportPoint: patch.anchor, supportAxis: patch.axis)
                        return
                    }
                    let exposed = exposureByPoint[point] ??
                        isExposed(face, at: point, from: obstacleOrigin, padding: padding, positions: positions)
                    exposureByPoint[point] = exposed
                    guard exposed else { return }
                    samplesByFace[face, default: []].append(rest)
                    if depth > (samplesByRestPoint[rest]?.depth ?? 0) {
                        samplesByRestPoint[rest] = (depth: depth, normal: inward)
                    }
                    if depth > (result?.contact.depth ?? 0) {
                        strongestFace = face
                        result = SurfaceContact(contact: Contact(normal: inward, depth: depth, point: point),
                                                restPoint: rest, vertexIndices: corners, usesDeformedTriangle: deformed,
                                                supportPoint: rest, supportAxis: inward)
                    }
                }
                for corner in 0..<3 {
                    let vertex = corners[corner]
                    let rest = Point(vertices[vertex])
                    let point = Point(positions[vertex] ?? vertices[vertex])
                    let exit = exitsByVertex[vertex] ?? toolExit(from: point)
                    exitsByVertex[vertex] = exit
                    consider(point, rest: rest, exit: exit)
                }
                consider(surface.center, rest: self[face].center, exit: toolExit(from: surface.center))
            }
        }
        guard let hit = result, let strongestFace else { return tangent }

        // Shared original vertices connect the contacted faces, including exact-position seams.
        // Only the strongest witness's connected component can guide this single patch.
        var facesByVertex: [Point: [Int]] = [:]
        for face in samplesByFace.keys.sorted() {
            let corners = triangles[face].corners
            for index in [corners.x, corners.y, corners.z] { facesByVertex[Point(vertices[index]), default: []].append(face) }
        }
        var visitedFaces: Set<Int> = []
        var visitedSamples: Set<Point> = []
        var connectedFaces = [strongestFace]
        var supportPoint = Point.zero
        var supportAxis = Point.zero
        var supportWeight = 0.0
        while let face = connectedFaces.popLast() {
            guard visitedFaces.insert(face).inserted else { continue }
            let corners = triangles[face].corners
            for index in [corners.x, corners.y, corners.z] {
                connectedFaces.append(contentsOf: facesByVertex.removeValue(forKey: Point(vertices[index])) ?? [])
            }
            for point in samplesByFace[face] ?? [] where visitedSamples.insert(point).inserted {
                guard let sample = samplesByRestPoint[point] else { continue }
                let weight = sample.depth * sample.depth
                supportPoint += weight * point
                supportAxis += weight * sample.normal
                supportWeight += weight
            }
        }
        guard supportWeight > 0, simd_length_squared(supportAxis) > 0 else { return hit }
        return SurfaceContact(contact: hit.contact, restPoint: hit.restPoint, vertexIndices: hit.vertexIndices,
                              usesDeformedTriangle: hit.usesDeformedTriangle, supportPoint: supportPoint / supportWeight,
                              supportAxis: simd_normalize(supportAxis))
    }

    private func isExposed(_ face: Int, at witness: Point, from origin: Point, padding: Point,
                           positions: [Int: SIMD3<Float>]) -> Bool {
        let direction = witness - origin
        // Adjacent triangles may report the same endpoint with slightly different parameters.
        let end = 1 - sqrt(Double.ulpOfOne)
        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.crossesSegment(from: origin, along: direction, before: end, padding: padding) else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
            } else {
                for candidate in node.range where candidate != face &&
                    triangles[candidate].bounds.crossesSegment(from: origin, along: direction, before: end, padding: padding) {
                    if let hit = triangle(candidate, positions: positions).intersection(from: origin, direction: direction),
                       hit > 0 && hit < end { return false }
                }
            }
        }
        return true
    }

    private func containedContact(with obstacle: Self, pose: Pose) -> Contact? {
        let inverse = pose.rotation.transpose
        for point in obstacle.samples {
            let local = pose.apply(point)
            guard encloses(local), let nearest = nearest(to: local, limit: .infinity), nearest.squared > 0 else { continue }
            let distance = sqrt(nearest.squared)
            let outward = (nearest.point - local) / distance
            let localNormal = inverse * outward
            let overlap = simd_dot(point, localNormal) - obstacle.minimumProjection(along: localNormal)
            return Contact(normal: -outward, depth: distance + overlap, point: nearest.point)
        }
        for point in samples {
            let local = inverse * (point - pose.position)
            guard obstacle.encloses(local), let near = obstacle.nearest(to: local, limit: .infinity), near.squared > 0 else { continue }
            let distance = sqrt(near.squared)
            let normal = pose.rotation * ((near.point - local) / distance)
            let overlap = simd_dot(point, normal) - minimumProjection(along: normal)
            return Contact(normal: normal, depth: distance + overlap, point: pose.apply(near.point))
        }
        return nil
    }

    private func minimumProjection(along direction: Point) -> Double {
        var minimum = Double.infinity
        for vertex in vertices {
            let distance = simd_dot(Point(vertex), direction)
            if distance < minimum { minimum = distance }
        }
        return minimum
    }
}
