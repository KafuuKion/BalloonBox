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

        func distanceSquared(to point: Point, padding: Point = .zero) -> Double {
            let distance = simd_max(Point(lower) - padding - point, simd_max(point - Point(upper) - padding, .zero))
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

        func crossesRay(from origin: Point, along direction: Point, padding: Point = .zero) -> Bool {
            let near = (Point(lower) - padding - origin) / direction
            let far = (Point(upper) + padding - origin) / direction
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
        // Keep the source face ordinal and placement flag in the reserved
        // fourth lane so both follow BVH partitioning without increasing stride.
        private var cornerStorage: SIMD4<Int>
        let bounds: Bounds

        init(corners: SIMD3<Int>, bounds: Bounds, sourceFace: Int) {
            cornerStorage = SIMD4(corners.x, corners.y, corners.z, sourceFace << 1)
            self.bounds = bounds
        }

        var corners: SIMD3<Int> { SIMD3(cornerStorage.x, cornerStorage.y, cornerStorage.z) }

        var sourceFace: Int { cornerStorage.w >> 1 }

        var isClosedPlacementFace: Bool {
            get { cornerStorage.w & 1 != 0 }
            set { cornerStorage.w = (cornerStorage.w & ~1) | (newValue ? 1 : 0) }
        }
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
        #if BALLOONBOX_PAIRED_WALL_QA
        fileprivate var points: [Point] { [a, b, c] }
        fileprivate var edgeVectors: [Point] { [b - a, c - b, a - c] }

        fileprivate func projected(onto axis: Point, relativeTo origin: Point) -> ClosedRange<Double> {
            let pa = simd_dot(a - origin, axis)
            let pb = simd_dot(b - origin, axis)
            let pc = simd_dot(c - origin, axis)
            return min(pa, pb, pc)...max(pa, pb, pc)
        }
        #endif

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
    private var placementSampleFaces: [SIMD3<Int>] = []
    private var isClosed = false
    private var hasClosedPlacementComponents = false

    init(meshes: [PhotoMesh]) {
        vertices.reserveCapacity(meshes.reduce(0) { $0 + $1.positions.count })
        triangles.reserveCapacity(meshes.reduce(0) { $0 + $1.indices.count / 3 })
        var sourceFaceStart = 0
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
                triangles.append(IndexedTriangle(corners: ordered &+ SIMD3(repeating: vertexStart), bounds: bounds,
                                                 sourceFace: sourceFaceStart + face / 3))
            }
            sourceFaceStart += mesh.indices.count / 3
            if faceStart < triangles.count {
                let corners = triangles[faceStart].corners
                samples.append(Point(vertices[corners.x]))
            }
        }
        if !triangles.isEmpty {
            classifyPlacementTopology()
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

    private mutating func classifyPlacementTopology() {
        guard vertices.count <= Int(UInt32.max) else { return }
        // Exact welding crosses authored material and UV seams. Faces only
        // join by a shared edge, so shells touching at a single vertex stay distinct.
        let welded: [UInt32] = {
            var indicesByPosition: [SIMD3<Float>: UInt32] = [:]
            indicesByPosition.reserveCapacity(vertices.count)
            return vertices.enumerated().map { index, point in
                if let previous = indicesByPosition[point] { return previous }
                let id = UInt32(index)
                indicesByPosition[point] = id
                return id
            }
        }()

        struct EdgeIncidence {
            let edge: UInt64
            let face: Int
        }
        var edges: [EdgeIncidence] = []
        edges.reserveCapacity(triangles.count * 3)
        func addEdge(_ a: UInt32, _ b: UInt32, face: Int) {
            let edge = (UInt64(min(a, b)) << 32) | UInt64(max(a, b))
            edges.append(EdgeIncidence(edge: edge, face: face))
        }
        for (face, triangle) in triangles.enumerated() {
            let a = welded[triangle.corners.x]
            let b = welded[triangle.corners.y]
            let c = welded[triangle.corners.z]
            addEdge(a, b, face: face)
            addEdge(b, c, face: face)
            addEdge(c, a, face: face)
        }
        edges.sort { $0.edge < $1.edge }

        // A root stores its negative component size; other entries store
        // their parent. One array is enough for path compression and union by size.
        var forest = [Int](repeating: -1, count: triangles.count)
        var hasUnpairedEdge = [Bool](repeating: false, count: triangles.count)
        func representative(of face: Int) -> Int {
            var current = face
            while forest[current] >= 0 {
                let parent = forest[current]
                let grandparent = forest[parent]
                if grandparent >= 0 {
                    forest[current] = grandparent
                    current = grandparent
                } else {
                    current = parent
                }
            }
            return current
        }
        func join(_ first: Int, _ second: Int) {
            var left = representative(of: first)
            var right = representative(of: second)
            guard left != right else { return }
            if forest[left] > forest[right] { swap(&left, &right) }
            forest[left] += forest[right]
            forest[right] = left
        }

        var allEdgesPaired = true
        var start = 0
        while start < edges.count {
            let incidence = edges[start]
            var end = start + 1
            while end < edges.count && edges[end].edge == incidence.edge {
                join(incidence.face, edges[end].face)
                end += 1
            }
            if end - start != 2 {
                hasUnpairedEdge[incidence.face] = true
                allEdgesPaired = false
            }
            start = end
        }
        edges.removeAll()
        // Retain the aggregate closure policy for the existing running solver.
        isClosed = triangles.count >= 4 && allEdgesPaired

        var openComponents = [Bool](repeating: false, count: triangles.count)
        for face in triangles.indices where hasUnpairedEdge[face] {
            openComponents[representative(of: face)] = true
        }
        var sampled = [Bool](repeating: false, count: triangles.count)
        for face in triangles.indices {
            let component = representative(of: face)
            let closed = forest[component] <= -4 && !openComponents[component]
            triangles[face].isClosedPlacementFace = closed
            hasClosedPlacementComponents = hasClosedPlacementComponents || closed
            if !sampled[component] {
                placementSampleFaces.append(triangles[face].corners)
                sampled[component] = true
            }
        }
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

    /// Visit rest-mesh faces in the forward ray segment. The ordinal addresses
    /// the original concatenated part indices, before BVH ordering or winding correction.
    func visitSourceFaces(from origin: Point, along direction: Point, before distance: Double,
                          _ visit: (Int) -> Void) {
        let padding = Point(repeating: simd_reduce_max(simd_abs(origin)).ulp * 8)
        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.crossesSegment(from: origin, along: direction, before: distance, padding: padding) else {
                continue
            }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
            } else {
                for face in node.range {
                    let triangle = triangles[face]
                    if triangle.bounds.crossesSegment(from: origin, along: direction, before: distance, padding: padding) {
                        visit(triangle.sourceFace)
                    }
                }
            }
        }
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

    private func nearest(to point: Point, limit: Double, positions: [Int: SIMD3<Float>] = [:],
                         padding: Point = .zero, placementMaterialOnly: Bool = false)
        -> (point: Point, normal: Point, squared: Double)? {
        guard let root = nodes.first, root.bounds.distanceSquared(to: point, padding: padding) <= limit else { return nil }
        var best: (point: Point, normal: Point, squared: Double)?
        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.distanceSquared(to: point, padding: padding) <= (best?.squared ?? limit) else { continue }
            if let children = node.children {
                let left = nodes[children.x].bounds.distanceSquared(to: point, padding: padding)
                let right = nodes[children.y].bounds.distanceSquared(to: point, padding: padding)
                stack.append(left <= right ? children.y : children.x)
                stack.append(left <= right ? children.x : children.y)
            } else {
                for face in node.range {
                    guard !placementMaterialOnly || triangles[face].isClosedPlacementFace else { continue }
                    guard triangles[face].bounds.distanceSquared(to: point, padding: padding) <= (best?.squared ?? limit) else { continue }
                    let triangle = triangle(face, positions: positions)
                    let witness = triangle.nearest(to: point)
                    let squared = simd_length_squared(witness - point)
                    if squared < (best?.squared ?? limit) { best = (witness, triangle.normal, squared) }
                }
            }
        }
        return best
    }

    private struct RayCrossingScratch {
        var distances: [Double] = []
        var nodeStack: [Int] = []
    }

    private func encloses(_ point: Point, positions: [Int: SIMD3<Float>] = [:], padding: Point = .zero,
                          placementMaterialOnly: Bool = false) -> Bool {
        let hasClosedMaterial = placementMaterialOnly ? hasClosedPlacementComponents : isClosed
        guard hasClosedMaterial, let root = nodes.first,
              root.bounds.distanceSquared(to: point, padding: padding) == 0 else { return false }
        var scratch = RayCrossingScratch()
        return hasInteriorCrossings(from: point, positions: positions, padding: padding,
                                    placementMaterialOnly: placementMaterialOnly, scratch: &scratch)
    }

    private func hasInteriorCrossings(from point: Point, positions: [Int: SIMD3<Float>] = [:],
                                      padding: Point = .zero, placementMaterialOnly: Bool = false,
                                      staticFacePadding: Double? = nil, scratch: inout RayCrossingScratch) -> Bool {
        let direction = Point(1, 0.3713906763541037, 0.6180339887498949)
        // Require odd crossings on both ends of a line. Take parity across
        // all closed components together, so a nested inner shell stays a cavity.
        return oddCrossings(from: point, direction: direction, positions: positions, padding: padding,
                            placementMaterialOnly: placementMaterialOnly, staticFacePadding: staticFacePadding,
                         scratch: &scratch) &&
            oddCrossings(from: point, direction: -direction, positions: positions, padding: padding,
                         placementMaterialOnly: placementMaterialOnly, staticFacePadding: staticFacePadding,
                         scratch: &scratch)
    }

    private func oddCrossings(from point: Point, direction: Point, positions: [Int: SIMD3<Float>], padding: Point,
                              placementMaterialOnly: Bool, staticFacePadding: Double?, scratch: inout RayCrossingScratch) -> Bool {
        let staticRay = positions.isEmpty ? staticFacePadding.map {
            (padding: Point(repeating: $0), inverseDirection: Point(repeating: 1) / direction)
        } : nil
        scratch.distances.removeAll(keepingCapacity: true)
        scratch.nodeStack.removeAll(keepingCapacity: true)
        scratch.nodeStack.append(0)
        while let index = scratch.nodeStack.popLast() {
            let node = nodes[index]
            guard node.bounds.crossesRay(from: point, along: direction, padding: padding) else { continue }
            if let children = node.children {
                scratch.nodeStack.append(children.x)
                scratch.nodeStack.append(children.y)
            } else {
                for face in node.range where !placementMaterialOnly || triangles[face].isClosedPlacementFace {
                    let candidate: Triangle
                    if let ray = staticRay {
                        let bounds = triangles[face].bounds
                        let near = (Point(bounds.lower) - ray.padding - point) * ray.inverseDirection
                        let far = (Point(bounds.upper) + ray.padding - point) * ray.inverseDirection
                        let last = simd_reduce_min(simd_max(near, far))
                        guard simd_reduce_max(simd_min(near, far)) <= last, last >= 0 else { continue }
                        candidate = self[face]
                    } else {
                        candidate = triangle(face, positions: positions)
                    }
                    if let hit = candidate.intersection(from: point, direction: direction), hit > 0 {
                        scratch.distances.append(hit)
                    }
                }
            }
        }
        var odd = false
        var previous: Double?
        scratch.distances.sort()
        for distance in scratch.distances {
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

    /// The rigid preview balloon has the same sphere proxy as the running solver.
    func hasPlacementPenetration(at center: Point, sphereRadius: Double) -> Bool {
        guard let bounds = nodes.first?.bounds, let hit = sphereContact(at: center, radius: sphereRadius) else { return false }
        let scale = max(sphereRadius, simd_reduce_max(simd_abs(center)),
                        Double(simd_reduce_max(simd_max(simd_abs(bounds.lower), simd_abs(bounds.upper)))))
        return hit.depth > Self.placementTolerance(at: scale)
    }

    private static func placementTolerance(at scale: Double) -> Double {
        8 * Double(Float(scale).ulp)
    }

    /// Detects an actual surface crossing or interior overlap at a stored pose.
    /// Sparse positions replace the edited membrane vertices in every narrow-phase query.
    func hasPlacementPenetration(with obstacle: Self, obstacleOrigin: Point, obstacleRotation: simd_quatd,
                                 positions: [Int: SIMD3<Float>] = [:]) -> Bool {
        guard let root = nodes.first?.bounds, let otherRoot = obstacle.nodes.first?.bounds else { return false }
        let pose = Pose(position: obstacleOrigin, orientation: obstacleRotation)
        let inverse = pose.rotation.transpose
        var padding = Point.zero
        for (index, position) in positions where vertices.indices.contains(index) {
            padding = simd_max(padding, simd_abs(Point(position) - Point(vertices[index])))
        }
        guard root.overlaps(otherRoot, transformedBy: pose, padding: padding) else { return false }

        // Both meshes and authored transforms are stored as Float. Scale
        // this allowance with their representable coordinate precision.
        let scale = max(simd_reduce_max(simd_abs(obstacleOrigin)),
                        Double(simd_reduce_max(simd_max(simd_abs(root.lower), simd_abs(root.upper)))),
                        Double(simd_reduce_max(simd_max(simd_abs(otherRoot.lower), simd_abs(otherRoot.upper)))),
                        simd_reduce_max(padding))
        let tolerance = Self.placementTolerance(at: scale)
        func inObstacle(_ point: Point) -> Bool {
            obstacle.strictlyEncloses(inverse * (point - pose.position), clearance: tolerance)
        }
        func inSurface(_ point: Point) -> Bool {
            strictlyEncloses(point, clearance: tolerance, positions: positions, padding: padding)
        }

        // Whole containment can occur without any intersecting surface facets.
        for corners in placementSampleFaces where inObstacle(placementSample(corners, positions: positions)) { return true }
        for corners in obstacle.placementSampleFaces where inSurface(pose.apply(obstacle.placementSample(corners))) { return true }

        var stack = [SIMD2(0, 0)]
        var examinedSurfaceFaces: Set<Int> = []
        var examinedObstacleFaces: Set<Int> = []
        while let pair = stack.popLast() {
            let a = nodes[pair.x]
            let b = obstacle.nodes[pair.y]
            guard a.bounds.overlaps(b.bounds, transformedBy: pose, padding: padding) else { continue }
            if let children = a.children, b.children == nil || a.range.count >= b.range.count {
                stack.append([children.x, pair.y])
                stack.append([children.y, pair.y])
            } else if let children = b.children {
                stack.append([pair.x, children.x])
                stack.append([pair.x, children.y])
            } else {
                for aFace in a.range {
                    let first = triangle(aFace, positions: positions)
                    for bFace in b.range where triangles[aFace].bounds.overlaps(
                        obstacle.triangles[bFace].bounds, transformedBy: pose, padding: padding) {
                        let second = obstacle[bFace].transformed(by: pose)
                        if first.crossesInterior(of: second, tolerance: tolerance) { return true }

                        // A crossing can align exactly with a triangulation edge.
                        // Confirm strict interior on a source face in this case.
                        if obstacle.hasClosedPlacementComponents, examinedSurfaceFaces.insert(aFace).inserted,
                           ([first.a, first.b, first.c, first.center].contains(where: inObstacle)) { return true }
                        if hasClosedPlacementComponents, examinedObstacleFaces.insert(bFace).inserted,
                           ([second.a, second.b, second.c, second.center].contains(where: inSurface)) { return true }

                        // A sheet can cut a closed tool exactly through its
                        // stitched edge, with no tool triangle straddling the sheet.
                        if obstacle.hasClosedPlacementComponents, let probe = first.seamProbe(across: second, tolerance: tolerance),
                           obstacle.hasMaterial(along: inverse * (probe.0 - pose.position),
                                                to: inverse * (probe.1 - pose.position),
                                                clearance: tolerance) { return true }
                        if hasClosedPlacementComponents, let probe = second.seamProbe(across: first, tolerance: tolerance),
                           hasMaterial(along: probe.0, to: probe.1, clearance: tolerance,
                                       positions: positions, padding: padding) { return true }

                        // Coincident facets only overlap material if both closed
                        // meshes occupy the same side of their shared patch.
                        if triangles[aFace].isClosedPlacementFace, obstacle.triangles[bFace].isClosedPlacementFace,
                           let point = first.sharedFacePoint(with: second, tolerance: tolerance) {
                            let offset = (2 * tolerance) * first.normal
                            for probe in [point + offset, point - offset]
                                where inSurface(probe) && inObstacle(probe) { return true }
                        }
                    }
                }
            }
        }
        return false
    }

    #if BALLOONBOX_PAIRED_WALL_QA
    /// Conservative continuous contact against the currently published shell,
    /// including any starting touch. The moving mesh only translates.
    func hasTranslationSurfaceContact(with moving: Self, from pose: Pose, to end: Point,
                                      positions: [Int: SIMD3<Float>] = [:]) -> Bool {
        let travel = end - pose.position
        let movingFaces = moving.triangles.indices.map { moving[$0].transformed(by: pose) }
        return hasSweptFacePair(with: moving, pose: pose, travel: travel, positions: positions) { stationary, other, error in
            let fixed = triangle(stationary, positions: positions)
            let start = movingFaces[other]
            let fixedEdges = fixed.edgeVectors
            let startEdges = start.edgeVectors
            let fixedNormal = simd_cross(fixedEdges[0], fixedEdges[1])
            let startNormal = simd_cross(startEdges[0], startEdges[1])
            var entry = 0.0
            var exit = 1.0
            // This is the intersection of the projected contact time
            // intervals, not a sequence of sampled poses. The planar axes
            // also distinguish disjoint coplanar triangles.
            func separates(_ axis: Point) -> Bool {
                guard let direction = Self.unitSweepAxis(axis) else { return false }
                let a = fixed.projected(onto: direction, relativeTo: fixed.a)
                let b = start.projected(onto: direction, relativeTo: fixed.a)
                let lower = a.lowerBound - b.upperBound - error
                let upper = a.upperBound - b.lowerBound + error
                let speed = simd_dot(travel, direction)
                if speed == 0 { return lower > 0 || upper < 0 }
                let first = lower / speed
                let last = upper / speed
                entry = max(entry, min(first, last))
                exit = min(exit, max(first, last))
                return entry > exit
            }
            if separates(fixedNormal) || separates(startNormal) { return false }
            for edge in fixedEdges {
                if separates(simd_cross(fixedNormal, edge)) { return false }
                for otherEdge in startEdges where separates(simd_cross(edge, otherEdge)) { return false }
            }
            for edge in startEdges where separates(simd_cross(startNormal, edge)) { return false }
            return true
        }
    }

    /// Bounds every in-between membrane position while undoing a sparse Z
    /// edit. Split the sweep where the two height planes exchange order.
    func hasVerticalReturnSurfaceContact(with obstacle: Self, at pose: Pose,
                                        positions: [Int: SIMD3<Float>]) -> Bool {
        hasSweptFacePair(with: obstacle, pose: pose, travel: .zero, positions: positions, onlyEditedFaces: true) {
            stationary, other, error in
            let rest = self[stationary]
            let held = triangle(stationary, positions: positions)
            let restPoints = rest.points
            let heldPoints = held.points
            guard restPoints != heldPoints else { return false }
            guard zip(restPoints, heldPoints).allSatisfy({ $0.x == $1.x && $0.y == $1.y }) else { return true }
            let offset = zip(restPoints, heldPoints).map { $1.z - $0.z }
            let obstacleFace = obstacle[other].transformed(by: pose)
            let obstacleEdges = obstacleFace.edgeVectors
            let obstacleNormal = simd_cross(obstacleEdges[0], obstacleEdges[1])
            let restEdges = rest.edgeVectors
            let heldEdges = held.edgeVectors
            let restNormal = simd_cross(restEdges[0], restEdges[1])
            let heldNormal = simd_cross(heldEdges[0], heldEdges[1])
            let vertical = Point(0, 0, 1)
            // At any XY the swept Z interval lies between two affine
            // heights. Where their order flips, split along their meeting
            // line so each tested envelope is an exact convex volume.
            for sign in [1.0, -1.0] where offset.contains(where: { $0 * sign > 0 }) {
                var fixedPlane: [Point] = []
                var movingPlane: [Point] = []
                for index in 0..<3 {
                    let next = (index + 1) % 3
                    let a = offset[index] * sign, b = offset[next] * sign
                    if a >= 0 {
                        fixedPlane.append(restPoints[index])
                        movingPlane.append(heldPoints[index])
                    }
                    if (a > 0 && b < 0) || (a < 0 && b > 0) {
                        let t = a / (a - b)
                        let seam = restPoints[index] + (restPoints[next] - restPoints[index]) * t
                        fixedPlane.append(seam)
                        movingPlane.append(seam)
                    }
                }
                let fixedBoundary = fixedPlane.indices.map { fixedPlane[($0 + 1) % fixedPlane.count] - fixedPlane[$0] }
                let movingBoundary = movingPlane.indices.map { movingPlane[($0 + 1) % movingPlane.count] - movingPlane[$0] }
                let envelope = fixedPlane + movingPlane
                func separates(_ axis: Point) -> Bool {
                    guard let direction = Self.unitSweepAxis(axis) else { return false }
                    let a = Self.projection(envelope, onto: direction, relativeTo: rest.a)
                    let b = obstacleFace.projected(onto: direction, relativeTo: rest.a)
                    return a.lowerBound - b.upperBound > error || b.lowerBound - a.upperBound > error
                }
                let envelopeNormals = [restNormal, heldNormal] + fixedBoundary.map { simd_cross($0, vertical) }
                if separates(obstacleNormal) || envelopeNormals.contains(where: separates) { continue }
                let envelopeEdges = fixedBoundary + movingBoundary + [vertical]
                let separated = obstacleEdges.contains { edge in
                    separates(simd_cross(obstacleNormal, edge)) ||
                        envelopeEdges.contains { boundary in separates(simd_cross(edge, boundary)) }
                }
                if !separated { return true }
            }
            return false
        }
    }

    private func hasSweptFacePair(with obstacle: Self, pose: Pose, travel: Point,
                                  positions: [Int: SIMD3<Float>], onlyEditedFaces: Bool = false,
                                  test: (Int, Int, Double) -> Bool) -> Bool {
        guard let own = nodes.first?.bounds, let other = obstacle.nodes.first?.bounds else { return false }
        let scale = simd_length(Point(simd_max(simd_abs(own.lower), simd_abs(own.upper)))) +
            simd_length(Point(simd_max(simd_abs(other.lower), simd_abs(other.upper)))) +
            simd_length(pose.position) + simd_length(travel)
        let error = 64 * Double.ulpOfOne * scale
        var padding = Point.zero
        for (index, edited) in positions where vertices.indices.contains(index) {
            padding = simd_max(padding, simd_abs(Point(edited) - Point(vertices[index])))
        }
        padding += Point(repeating: error)
        func overlaps(_ a: Bounds, _ b: Bounds) -> Bool {
            let lower = Point(b.lower), upper = Point(b.upper)
            let center = pose.apply((lower + upper) * 0.5)
            let extent = pose.absoluteRotation * ((upper - lower) * 0.5)
            let sweptLower = center - extent + simd_min(.zero, travel)
            let sweptUpper = center + extent + simd_max(.zero, travel)
            return simd_reduce_min(sweptUpper + padding - Point(a.lower)) >= 0 &&
                simd_reduce_min(Point(a.upper) + padding - sweptLower) >= 0
        }

        var stack = [SIMD2(0, 0)]
        while let pair = stack.popLast() {
            let stationary = nodes[pair.x], moving = obstacle.nodes[pair.y]
            guard overlaps(stationary.bounds, moving.bounds) else { continue }
            if let children = stationary.children, moving.children == nil || stationary.range.count >= moving.range.count {
                stack.append([children.x, pair.y])
                stack.append([children.y, pair.y])
            } else if let children = moving.children {
                stack.append([pair.x, children.x])
                stack.append([pair.x, children.y])
            } else {
                for a in stationary.range {
                    let face = triangles[a]
                    if onlyEditedFaces && positions[face.corners.x] == nil &&
                        positions[face.corners.y] == nil && positions[face.corners.z] == nil { continue }
                    for b in moving.range where overlaps(face.bounds, obstacle.triangles[b].bounds) {
                        if test(a, b, error) { return true }
                    }
                }
            }
        }
        return false
    }

    private static func unitSweepAxis(_ axis: Point) -> Point? {
        let scale = simd_reduce_max(simd_abs(axis))
        guard scale > 0 && scale.isFinite else { return nil }
        return simd_normalize(axis / scale)
    }

    private static func projection(_ points: [Point], onto axis: Point, relativeTo origin: Point) -> ClosedRange<Double> {
        let first = simd_dot(points[0] - origin, axis)
        var lower = first
        var upper = first
        for point in points.dropFirst() {
            let position = simd_dot(point - origin, axis)
            lower = min(lower, position)
            upper = max(upper, position)
        }
        return lower...upper
    }
    #endif

    private func placementSample(_ corners: SIMD3<Int>, positions: [Int: SIMD3<Float>] = [:]) -> Point {
        let a = Point(positions[corners.x] ?? vertices[corners.x])
        let b = Point(positions[corners.y] ?? vertices[corners.y])
        let c = Point(positions[corners.z] ?? vertices[corners.z])
        return a + ((b - a) + (c - a)) / 3
    }

    private func strictlyEncloses(_ point: Point, clearance: Double,
                                  positions: [Int: SIMD3<Float>] = [:], padding: Point = .zero) -> Bool {
        encloses(point, positions: positions, padding: padding, placementMaterialOnly: true) &&
            nearest(to: point, limit: clearance * clearance, positions: positions, padding: padding,
                    placementMaterialOnly: true) == nil
    }

    private func hasMaterial(along start: Point, to end: Point, clearance: Double,
                             positions: [Int: SIMD3<Float>] = [:], padding: Point = .zero) -> Bool {
        let direction = end - start
        let length = simd_length(direction)
        var cuts = [0.0, 1.0]
        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.crossesSegment(from: start, along: direction, before: 1, padding: padding) else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
            } else {
                for face in node.range where triangles[face].isClosedPlacementFace {
                    if let t = triangle(face, positions: positions).intersection(from: start, direction: direction),
                       t > 0 && t < 1 { cuts.append(t) }
                }
            }
        }
        cuts.sort()
        // In each open segment between real surface hits, material occupancy
        // is constant. Strict enclosure also discards segments on the surface.
        for (lower, upper) in zip(cuts, cuts.dropFirst()) where (upper - lower) * length > 2 * clearance {
            let midpoint = start + ((lower + upper) * 0.5) * direction
            if strictlyEncloses(midpoint, clearance: clearance, positions: positions, padding: padding) { return true }
        }
        return false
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
        // Float mesh bounds are expanded before the reciprocal ray test so a
        // boundary sample still reaches the unchanged triangle intersection.
        let toolScale = max(simd_reduce_max(simd_abs(toolBounds.lower)), simd_reduce_max(simd_abs(toolBounds.upper)))
        let toolFacePadding = 16 * Double(toolScale.ulp)
        var toolCrossings = RayCrossingScratch()
        func toolExit(from point: Point) -> Point {
            let local = inverseToolRotation * (point - obstacleOrigin)
            guard toolBounds.distanceSquared(to: local) == 0,
                  obstacle.hasInteriorCrossings(from: local, staticFacePadding: toolFacePadding, scratch: &toolCrossings),
                  let nearest = obstacle.nearest(to: local, limit: .infinity) else { return .zero }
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

private extension ImportedRigidContact.Triangle {
    func crossesInterior(of other: Self, tolerance: Double) -> Bool {
        let firstNormal = normal
        let secondNormal = other.normal
        let line = simd_cross(firstNormal, secondNormal)
        let length = simd_length(line)
        guard length > Double.ulpOfOne else { return false }
        let axis = line / length

        // An interior crossing has a positive-length section within both
        // finite triangles. Edge-only and endpoint-only meetings do not.
        func section(_ face: Self, on plane: ImportedRigidContact.Point, normal: ImportedRigidContact.Point) -> SIMD2<Double>? {
            let corners = [face.a, face.b, face.c]
            let distance = SIMD3(simd_dot(face.a - plane, normal), simd_dot(face.b - plane, normal),
                                 simd_dot(face.c - plane, normal))
            guard simd_reduce_min(distance) < -tolerance, simd_reduce_max(distance) > tolerance else { return nil }
            var low = Double.infinity
            var high = -Double.infinity
            for i in 0..<3 {
                let j = (i + 1) % 3
                let first = distance[i]
                let second = distance[j]
                if first != second, (first <= 0 && second >= 0) || (first >= 0 && second <= 0) {
                    let offset = corners[i] - a + (first / (first - second)) * (corners[j] - corners[i])
                    let coordinate = simd_dot(offset, axis)
                    low = min(low, coordinate)
                    high = max(high, coordinate)
                }
            }
            return SIMD2(low, high)
        }

        guard let first = section(self, on: other.a, normal: secondNormal),
              let second = section(other, on: a, normal: firstNormal) else { return false }
        return min(first.y, second.y) - max(first.x, second.x) > tolerance
    }

    /// A probe within this finite facet, across a positive-length shared seam.
    /// A closed-volume query on this line can distinguish a cut from edge touch.
    func seamProbe(across other: Self, tolerance: Double) -> (ImportedRigidContact.Point, ImportedRigidContact.Point)? {
        let firstNormal = normal
        let secondNormal = other.normal
        let line = simd_cross(firstNormal, secondNormal)
        let length = simd_length(line)
        guard length > Double.ulpOfOne else { return nil }
        let axis = line / length
        let across = simd_cross(firstNormal, axis)

        func section(_ face: Self, planePoint: ImportedRigidContact.Point, normal: ImportedRigidContact.Point) -> SIMD2<Double>? {
            let vertices = [face.a, face.b, face.c]
            let distances = vertices.map { point in
                let d = simd_dot(point - planePoint, normal)
                return abs(d) <= tolerance ? 0 : d
            }
            var low = Double.infinity
            var high = -Double.infinity
            for i in vertices.indices {
                let j = (i + 1) % 3
                let first = distances[i]
                let second = distances[j]
                let point: ImportedRigidContact.Point
                if first == 0 {
                    point = vertices[i]
                } else if (first < 0 && second > 0) || (first > 0 && second < 0) {
                    point = vertices[i] + (first / (first - second)) * (vertices[j] - vertices[i])
                } else { continue }
                let coordinate = simd_dot(point - a, axis)
                low = min(low, coordinate)
                high = max(high, coordinate)
            }
            return low.isFinite ? SIMD2(low, high) : nil
        }

        guard let first = section(self, planePoint: other.a, normal: secondNormal),
              let second = section(other, planePoint: a, normal: firstNormal) else { return nil }
        let low = max(first.x, second.x)
        let high = min(first.y, second.y)
        guard high - low > tolerance else { return nil }
        let correction = simd_dot(other.a - a, secondNormal) / simd_dot(across, secondNormal)
        let point = a + ((low + high) * 0.5) * axis + correction * across

        let corners = [a, b, c]
        var from = -Double.infinity
        var to = Double.infinity
        for i in corners.indices {
            let edge = corners[(i + 1) % 3] - corners[i]
            let normal = simd_normalize(simd_cross(firstNormal, edge))
            let offset = simd_dot(point - corners[i], normal) - tolerance
            let rate = simd_dot(across, normal)
            if rate > Double.ulpOfOne {
                from = max(from, -offset / rate)
            } else if rate < -Double.ulpOfOne {
                to = min(to, -offset / rate)
            } else if offset <= 0 { return nil }
        }
        guard from.isFinite, to.isFinite, to - from > 2 * tolerance else { return nil }
        return (point + from * across, point + to * across)
    }

    func sharedFacePoint(with other: Self, tolerance: Double) -> ImportedRigidContact.Point? {
        let firstNormal = normal
        let secondNormal = other.normal
        guard [a, b, c].allSatisfy({ abs(simd_dot($0 - other.a, secondNormal)) <= tolerance }),
              [other.a, other.b, other.c].allSatisfy({ abs(simd_dot($0 - a, firstNormal)) <= tolerance }) else { return nil }

        // Clip one finite face to the footprint of the other. The resulting
        // point must be strictly within both footprints, excluding shared edges.
        var polygon = [a, b, c]
        let edges = [other.a, other.b, other.c]
        for i in 0..<3 {
            let start = edges[i]
            let inward = simd_cross(secondNormal, edges[(i + 1) % 3] - start)
            guard let last = polygon.last else { return nil }
            var previous = last
            var previousDistance = simd_dot(previous - start, inward)
            var clipped: [ImportedRigidContact.Point] = []
            for point in polygon {
                let distance = simd_dot(point - start, inward)
                if (distance >= 0) != (previousDistance >= 0) {
                    clipped.append(previous + (previousDistance / (previousDistance - distance)) * (point - previous))
                }
                if distance >= 0 { clipped.append(point) }
                previous = point
                previousDistance = distance
            }
            polygon = clipped
        }
        guard polygon.count >= 3 else { return nil }
        let point = a + polygon.reduce(.zero) { $0 + ($1 - a) } / Double(polygon.count)
        func strictlyContains(_ face: Self) -> Bool {
            let corners = [face.a, face.b, face.c]
            let normal = face.normal
            return corners.indices.allSatisfy { i in
                let edge = corners[(i + 1) % 3] - corners[i]
                return simd_dot(simd_cross(edge, point - corners[i]), normal) > tolerance * simd_length(edge)
            }
        }
        return strictlyContains(self) && strictlyContains(other) ? point : nil
    }
}
