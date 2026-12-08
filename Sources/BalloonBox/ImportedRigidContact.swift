import Foundation
import simd
import Synchronization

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

        func scaled(by factor: Float) -> Self { Self(lower: lower * factor, upper: upper * factor) }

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
        // 32-bit lanes: `init(meshes:)` admits at most `UInt32.max` vertices and `Int32.max` source faces.
        private var cornerStorage: SIMD4<UInt32>
        let bounds: Bounds

        init(corners: SIMD3<Int>, bounds: Bounds, sourceFace: Int) {
            cornerStorage = SIMD4(UInt32(corners.x), UInt32(corners.y), UInt32(corners.z), UInt32(sourceFace) << 1)
            self.bounds = bounds
        }

        var corners: SIMD3<Int> { SIMD3(Int(cornerStorage.x), Int(cornerStorage.y), Int(cornerStorage.z)) }

        var sourceFace: Int { Int(cornerStorage.w >> 1) }

        var isClosedPlacementFace: Bool {
            get { cornerStorage.w & 1 != 0 }
            set { cornerStorage.w = (cornerStorage.w & ~1) | (newValue ? 1 : 0) }
        }

        func scaled(by factor: Float) -> Self {
            var scaled = Self(corners: corners, bounds: bounds.scaled(by: factor), sourceFace: sourceFace)
            scaled.isClosedPlacementFace = isClosedPlacementFace
            return scaled
        }
    }

    struct Node: Sendable {
        let bounds: Bounds
        // 32-bit lanes, as for faces: a node holds face ranges and node indices under `Int32.max`.
        private let lower: Int32
        private let upper: Int32
        private let first: Int32
        private let second: Int32

        init(bounds: Bounds, range: Range<Int>, children: SIMD2<Int>?) {
            self.bounds = bounds
            lower = Int32(range.lowerBound)
            upper = Int32(range.upperBound)
            first = children.map { Int32($0.x) } ?? -1
            second = children.map { Int32($0.y) } ?? -1
        }

        var range: Range<Int> { Int(lower)..<Int(upper) }
        // A leaf stores its triangles; an internal node stores its two child indices.
        var children: SIMD2<Int>? { first < 0 ? nil : SIMD2(Int(first), Int(second)) }

        fileprivate func offset(by base: Int) -> Self {
            Self(bounds: bounds, range: range, children: children.map { $0 &+ base })
        }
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

    /// This surface moved by sparse vertex positions, for placement queries that repeat on one
    /// deformation. Every node's bounds are refit around its own moved faces, so a deep local
    /// press still prunes the rest of the shell; padding every node by the largest motion instead
    /// admits nearly all of them.
    struct Deformation: Sendable {
        // The sparse moved vertices it was made from; nil when made from a full copy, whose moved
        // vertices are listed instead.
        private let sparse: [Int: SIMD3<Float>]?
        private let movedVertices: [Int]
        fileprivate let points: [SIMD3<Float>]
        fileprivate let nodeBounds: [Bounds]
        // The largest per-axis motion. The placement tolerance scales with it, as with a padding.
        fileprivate let motion: Point

        fileprivate init(positions: [Int: SIMD3<Float>], points: [SIMD3<Float>], nodeBounds: [Bounds], motion: Point) {
            sparse = positions
            movedVertices = []
            self.points = points
            self.nodeBounds = nodeBounds
            self.motion = motion
        }

        fileprivate init(points: [SIMD3<Float>], moved: [Int], nodeBounds: [Bounds], motion: Point) {
            sparse = nil
            movedVertices = moved
            self.points = points
            self.nodeBounds = nodeBounds
            self.motion = motion
        }

        /// The moved vertices as sparse positions, for a query on another mesh.
        fileprivate var positions: [Int: SIMD3<Float>] {
            sparse ?? Dictionary(uniqueKeysWithValues: movedVertices.map { ($0, points[$0]) })
        }
    }

    /// The vertices a query reads: the rest mesh, sparse moved vertices with every bound padded
    /// by the largest motion, or a refit deformation with exact bounds.
    private struct View {
        var positions: [Int: SIMD3<Float>] = [:]
        var padding: Point = .zero
        var deformation: Deformation?

        static var rest: View { View() }
        var isRest: Bool { deformation == nil && positions.isEmpty }
    }

    private static let nextCacheToken = Atomic<UInt64>(1)
    private static func allocateCacheToken() -> UInt64 {
        nextCacheToken.wrappingAdd(1, ordering: .relaxed).oldValue
    }
    private(set) var cacheToken: UInt64

    private var vertices: [SIMD3<Float>] = []
    /// The surface's vertices and triangles as built, for a solve that takes the prop as a mesh (BB-D36).
    var surfaceVertices: [SIMD3<Float>] { vertices }
    var surfaceTriangles: [SIMD3<Int32>] { triangles.map { SIMD3<Int32>(truncatingIfNeeded: $0.corners) } }
    private(set) var triangles: [IndexedTriangle] = []
    private(set) var nodes: [Node] = []
    private var samples: [Point] = []
    private var placementSampleFaces: [SIMD3<Int>] = []
    private var isClosed = false
    private var hasClosedPlacementComponents = false

    init(meshes: [PhotoMesh]) {
        cacheToken = Self.allocateCacheToken()
        let vertexCount = meshes.reduce(0) { $0 + $1.positions.count }
        let faceCount = meshes.reduce(0) { $0 + $1.indices.count / 3 }
        // Faces and nodes store 32-bit lanes. No loadable mesh comes near either limit.
        guard vertexCount <= Int(UInt32.max), faceCount < 1 << 30 else { return }
        if meshes.count == 1 {
            // Share the single part's storage instead of copying it.
            vertices = meshes[0].positions
        } else {
            vertices.reserveCapacity(vertexCount)
        }
        triangles.reserveCapacity(faceCount)
        var sourceFaceStart = 0
        var vertexStart = 0
        for mesh in meshes {
            let faceStart = triangles.count
            if meshes.count > 1 { vertices.append(contentsOf: mesh.positions) }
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
            vertexStart += mesh.positions.count
            if faceStart < triangles.count {
                let corners = triangles[faceStart].corners
                samples.append(Point(vertices[corners.x]))
            }
        }
        if !triangles.isEmpty {
            classifyPlacementTopology()
            nodes = Self.buildHierarchy(&triangles)
        }
    }

    var isEmpty: Bool { nodes.isEmpty }

    /// BX-46: the same surface uniformly scaled about the editor pivot. A positive uniform scale keeps every face, its
    /// winding, the welding and the hierarchy, so only coordinates and boxes change; rounding is monotonic, so each
    /// scaled box still bounds its scaled triangles exactly.
    func scaled(by factor: Float) -> Self {
        precondition(factor.isFinite && factor > 0)
        guard factor != 1 else { return self }
        var copy = self
        copy.cacheToken = Self.allocateCacheToken()
        copy.vertices = vertices.map { $0 * factor }
        copy.triangles = triangles.map { $0.scaled(by: factor) }
        copy.nodes = nodes.map { Node(bounds: $0.bounds.scaled(by: factor), range: $0.range, children: $0.children) }
        copy.samples = samples.map { $0 * Double(factor) }
        return copy
    }

    /// Source vertices in a local support ball, in the same order as the authored mesh.
    func vertexIndices(near point: Point, radius: Double) -> [Int] {
        var indices: [Int] = []
        var found: [Bool] = []
        var stack: [Int] = []
        vertexIndices(near: point, radius: radius, into: &indices, found: &found, stack: &stack)
        return indices
    }

    func vertexIndices(near point: Point, radius: Double, into indices: inout [Int],
                       found: inout [Bool], stack: inout [Int]) {
        indices.removeAll(keepingCapacity: true)
        guard radius.isFinite, radius > 0, !nodes.isEmpty else { return }
        let squaredRadius = radius * radius
        // Each vertex is marked when first found, and the marks are read in order (no hashing or sorting).
        if found.count != vertices.count {
            found = [Bool](repeating: false, count: vertices.count)
        } else {
            for i in found.indices { found[i] = false }
        }
        var count = 0
        stack.removeAll(keepingCapacity: true)
        stack.append(0)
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
                    where !found[vertex] && simd_length_squared(Point(vertices[vertex]) - point) < squaredRadius {
                        found[vertex] = true
                        count += 1
                    }
                }
            }
        }
        indices.reserveCapacity(count)
        for (vertex, isFound) in found.enumerated() where isFound { indices.append(vertex) }
    }

    private mutating func classifyPlacementTopology() {
        guard vertices.count <= Int(UInt32.max), triangles.count <= Int(UInt32.max) else { return }
        // Exact welding crosses authored material and UV seams. Faces only
        // join by a shared edge, so shells touching at a single vertex stay distinct.
        let welded = CoincidentVertices.firstCopies(of: vertices, as: UInt32.self)

        // Each face edge, filed under its lower welded corner as (upper corner, face). Sorting a
        // corner's few entries gives every edge's faces together, in face order, in the same
        // sequence as sorting all edges by (lower, upper) and then face.
        var edgeEnds = [Int](repeating: 0, count: vertices.count + 1)
        var edges = [UInt64](repeating: 0, count: triangles.count * 3)
        triangles.withUnsafeBufferPointer { faces in
            welded.withUnsafeBufferPointer { welded in
                edgeEnds.withUnsafeMutableBufferPointer { ends in
                    for face in faces {
                        let a = welded[face.corners.x], b = welded[face.corners.y], c = welded[face.corners.z]
                        ends[Int(min(a, b)) + 1] += 1
                        ends[Int(min(b, c)) + 1] += 1
                        ends[Int(min(c, a)) + 1] += 1
                    }
                    for vertex in 1..<ends.count { ends[vertex] += ends[vertex - 1] }
                    // Filling advances each corner's start to its end, the next corner's start.
                    edges.withUnsafeMutableBufferPointer { edges in
                        func file(_ a: UInt32, _ b: UInt32, face: Int) {
                            let lower = Int(min(a, b))
                            edges[ends[lower]] = (UInt64(max(a, b)) << 32) | UInt64(face)
                            ends[lower] += 1
                        }
                        for (face, triangle) in faces.enumerated() {
                            let a = welded[triangle.corners.x], b = welded[triangle.corners.y], c = welded[triangle.corners.z]
                            file(a, b, face: face)
                            file(b, c, face: face)
                            file(c, a, face: face)
                        }
                    }
                }
            }
        }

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
        edges.withUnsafeMutableBufferPointer { edges in
            var groupStart = 0
            for groupEnd in edgeEnds.dropLast() {
                var group = UnsafeMutableBufferPointer(rebasing: edges[groupStart..<groupEnd])
                groupStart = groupEnd
                // Corners rarely file more than a handful of edges.
                if group.count <= 16 {
                    for slot in group.indices.dropFirst() {
                        let entry = group[slot]
                        var hole = slot
                        while hole > 0 && group[hole - 1] > entry {
                            group[hole] = group[hole - 1]
                            hole -= 1
                        }
                        group[hole] = entry
                    }
                } else {
                    group.sort()
                }
                var start = 0
                while start < group.count {
                    let edge = group[start] >> 32
                    let face = Int(group[start] & 0xFFFF_FFFF)
                    var end = start + 1
                    while end < group.count && group[end] >> 32 == edge {
                        join(face, Int(group[end] & 0xFFFF_FFFF))
                        end += 1
                    }
                    if end - start != 2 {
                        hasUnpairedEdge[face] = true
                        allEdgesPaired = false
                    }
                    start = end
                }
            }
        }
        edges = []
        edgeEnds = []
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

    /// The bounding hierarchy over `faces`, which it reorders in place, with nodes in preorder.
    /// A node over more than eight faces splits the longest axis of its bounds at the midpoint
    /// by a forward in-place partition, or at its middle face when either side would hold under
    /// a sixteenth. Large subtrees cover disjoint face ranges, so they build on separate cores
    /// and are joined in the same order: the result does not depend on scheduling.
    private static func buildHierarchy(_ faces: inout [IndexedTriangle]) -> [Node] {
        faces.withUnsafeMutableBufferPointer { faces in
            let builder = HierarchyBuilder(faces: faces)
            var bounds = Bounds()
            for face in faces { bounds.include(face.bounds) }
            let root = builder.piece(0..<faces.count, bounds: bounds, depth: 0)
            var nodes: [Node] = []
            nodes.reserveCapacity(root.nodeCount)
            root.append(to: &nodes)
            return nodes
        }
    }

    private struct HierarchyBuilder: @unchecked Sendable {
        // Concurrent subtrees partition disjoint ranges of this buffer.
        let faces: UnsafeMutableBufferPointer<IndexedTriangle>

        // The two halves of a split this shallow and this large build concurrently.
        private static let concurrentDepth = 6
        private static let concurrentFaces = 1 << 14

        /// A whole subtree with indices local to its array, root first, or a node whose halves built separately.
        indirect enum Piece: Sendable {
            case subtree([Node])
            case split(Bounds, Range<Int>, Piece, Piece)

            var nodeCount: Int {
                switch self {
                case .subtree(let nodes): nodes.count
                case .split(_, _, let first, let second): 1 + first.nodeCount + second.nodeCount
                }
            }

            /// Appends this piece in preorder and returns the index of its root.
            @discardableResult
            func append(to nodes: inout [Node]) -> Int {
                switch self {
                case .subtree(let local):
                    let base = nodes.count
                    for node in local { nodes.append(node.offset(by: base)) }
                    return base
                case .split(let bounds, let range, let first, let second):
                    let index = nodes.count
                    nodes.append(Node(bounds: bounds, range: range, children: nil))
                    let left = first.append(to: &nodes)
                    let right = second.append(to: &nodes)
                    nodes[index] = Node(bounds: bounds, range: range, children: [left, right])
                    return index
                }
            }
        }

        func piece(_ range: Range<Int>, bounds: Bounds, depth: Int) -> Piece {
            guard depth < Self.concurrentDepth, range.count >= Self.concurrentFaces,
                  let (middle, first, second) = split(range, bounds: bounds) else {
                var nodes: [Node] = []
                // Untouched capacity costs address space only; a subtree rarely needs half of it.
                nodes.reserveCapacity(range.count)
                build(range, bounds: bounds, into: &nodes)
                return .subtree(nodes)
            }
            var halves: [Piece?] = [nil, nil]
            halves.withUnsafeMutableBufferPointer { slots in
                guard let results = SlotWriter(slots) else { return }
                DispatchQueue.concurrentPerform(iterations: 2) { half in
                    results.write(half == 0 ? piece(range.lowerBound..<middle, bounds: first, depth: depth + 1)
                                            : piece(middle..<range.upperBound, bounds: second, depth: depth + 1),
                                  at: half)
                }
            }
            guard let left = halves[0], let right = halves[1] else { preconditionFailure("unbuilt half") }
            return .split(bounds, range, left, right)
        }

        @discardableResult
        private func build(_ range: Range<Int>, bounds: Bounds, into nodes: inout [Node]) -> Int {
            let index = nodes.count
            nodes.append(Node(bounds: bounds, range: range, children: nil))
            guard let (middle, first, second) = split(range, bounds: bounds) else { return index }
            let left = build(range.lowerBound..<middle, bounds: first, into: &nodes)
            let right = build(middle..<range.upperBound, bounds: second, into: &nodes)
            nodes[index] = Node(bounds: bounds, range: range, children: [left, right])
            return index
        }

        /// Partitions a node over more than eight faces; the split face and both halves' bounds.
        private func split(_ range: Range<Int>, bounds: Bounds) -> (Int, Bounds, Bounds)? {
            guard range.count > 8 else { return nil }
            let side = bounds.upper - bounds.lower
            let axis = side.x >= side.y && side.x >= side.z ? 0 : side.y >= side.z ? 1 : 2
            let threshold = bounds.lower[axis] * 0.5 + bounds.upper[axis] * 0.5
            var (middle, first, second) = switch axis {
            case 0: partition(range, below: threshold) { $0.x }
            case 1: partition(range, below: threshold) { $0.y }
            default: partition(range, below: threshold) { $0.z }
            }
            if min(middle - range.lowerBound, range.upperBound - middle) < max(1, range.count / 16) {
                middle = range.lowerBound + range.count / 2
                first = self.bounds(range.lowerBound..<middle)
                second = self.bounds(middle..<range.upperBound)
            }
            return (middle, first, second)
        }

        /// Moves faces whose box centre lies below `threshold` to the front, keeping their order.
        @inline(__always)
        private func partition(_ range: Range<Int>, below threshold: Float,
                               along coordinate: (SIMD3<Float>) -> Float) -> (Int, Bounds, Bounds) {
            var middle = range.lowerBound
            var first = Bounds()
            var second = Bounds()
            for current in range {
                let box = faces[current].bounds
                if coordinate(box.lower) * 0.5 + coordinate(box.upper) * 0.5 < threshold {
                    faces.swapAt(middle, current)
                    middle += 1
                    first.include(box)
                } else {
                    second.include(box)
                }
            }
            return (middle, first, second)
        }

        private func bounds(_ range: Range<Int>) -> Bounds {
            var bounds = Bounds()
            for face in range { bounds.include(faces[face].bounds) }
            return bounds
        }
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

    /// The deformation for moved vertices; indices outside the mesh are ignored, as in every query.
    func deformation(movedTo positions: [Int: SIMD3<Float>]) -> Deformation {
        var points = vertices
        var moved = [Bool](repeating: false, count: vertices.count)
        var motion = Point.zero
        for (index, position) in positions where vertices.indices.contains(index) {
            motion = simd_max(motion, simd_abs(Point(position) - Point(vertices[index])))
            points[index] = position
            moved[index] = true
        }
        var bounds = nodes.map(\.bounds)
        var refit = [Bool](repeating: false, count: nodes.count)
        // Children follow their parent in the array, so a reverse pass refits them first.
        for index in nodes.indices.reversed() {
            let node = nodes[index]
            if let children = node.children {
                guard refit[children.x] || refit[children.y] else { continue }
                var box = bounds[children.x]
                box.include(bounds[children.y])
                bounds[index] = box
            } else {
                guard node.range.contains(where: { face in
                    let corners = triangles[face].corners
                    return moved[corners.x] || moved[corners.y] || moved[corners.z]
                }) else { continue }
                var box = Bounds()
                for face in node.range { box.include(Self.bounds(of: triangles[face].corners, in: points)) }
                bounds[index] = box
            }
            refit[index] = true
        }
        return Deformation(positions: positions, points: points, nodeBounds: bounds, motion: motion)
    }

    /// Whether this surface's rest vertices are exactly `positions`, in order.
    func hasVertices(_ positions: [SIMD3<Float>]) -> Bool { vertices == positions }

    /// The same deformation from a full copy of this mesh's vertices: `moved` lists the vertices
    /// that differ from rest and `marked` flags them by vertex. Nil for a copy of another mesh. A
    /// leaf's refit reads only its own faces, so the leaves refit over the cores; their parents
    /// then join them in the same reverse pass.
    func deformation(points: [SIMD3<Float>], moved: [Int], marked: [Bool]) -> Deformation? {
        guard points.count == vertices.count, marked.count == vertices.count else { return nil }
        var motion = Point.zero
        for index in moved { motion = simd_max(motion, simd_abs(Point(points[index]) - Point(vertices[index]))) }
        let nodes = self.nodes, triangles = self.triangles
        var bounds = nodes.map(\.bounds)
        var refit = [Bool](repeating: false, count: nodes.count)
        bounds.withUnsafeMutableBufferPointer { boundsBuffer in
            refit.withUnsafeMutableBufferPointer { refitBuffer in
                guard let bounds = SlotWriter(boundsBuffer), let refit = SlotWriter(refitBuffer) else { return }
                let chunk = 1024
                DispatchQueue.concurrentPerform(iterations: (nodes.count + chunk - 1) / chunk) { block in
                    for index in block * chunk..<min(nodes.count, (block + 1) * chunk) {
                        let node = nodes[index]
                        guard node.children == nil, node.range.contains(where: { face in
                            let corners = triangles[face].corners
                            return marked[corners.x] || marked[corners.y] || marked[corners.z]
                        }) else { continue }
                        var box = Bounds()
                        for face in node.range { box.include(Self.bounds(of: triangles[face].corners, in: points)) }
                        bounds.write(box, at: index)
                        refit.write(true, at: index)
                    }
                }
            }
        }
        // Children follow their parent in the array, so a reverse pass joins them first.
        for index in nodes.indices.reversed() {
            guard let children = nodes[index].children, refit[children.x] || refit[children.y] else { continue }
            var box = bounds[children.x]
            box.include(bounds[children.y])
            bounds[index] = box
            refit[index] = true
        }
        return Deformation(points: points, moved: moved, nodeBounds: bounds, motion: motion)
    }

    private static func bounds(of corners: SIMD3<Int>, in points: [SIMD3<Float>]) -> Bounds {
        let p = points[corners.x], q = points[corners.y], r = points[corners.z]
        return Bounds(lower: simd_min(p, simd_min(q, r)), upper: simd_max(p, simd_max(q, r)))
    }

    private func nodeBounds(_ index: Int, in view: View) -> Bounds {
        view.deformation?.nodeBounds[index] ?? nodes[index].bounds
    }

    private func faceBounds(_ face: Int, in view: View) -> Bounds {
        guard let points = view.deformation?.points else { return triangles[face].bounds }
        return Self.bounds(of: triangles[face].corners, in: points)
    }

    private func position(_ vertex: Int, in view: View) -> SIMD3<Float> {
        if let points = view.deformation?.points { return points[vertex] }
        return view.positions[vertex] ?? vertices[vertex]
    }

    private func triangle(_ face: Int, in view: View) -> Triangle {
        if let points = view.deformation?.points {
            let corners = triangles[face].corners
            return Triangle(a: Point(points[corners.x]), b: Point(points[corners.y]), c: Point(points[corners.z]))
        }
        return view.positions.isEmpty ? self[face] : triangle(face, positions: view.positions)
    }

    private func nearest(to point: Point, limit: Double, in view: View = .rest, placementMaterialOnly: Bool = false)
        -> (point: Point, normal: Point, squared: Double)? {
        var stack: [(index: Int, squared: Double)] = []
        guard let hit = nearest(to: point, limit: limit, in: view, placementMaterialOnly: placementMaterialOnly,
                                hintFace: nil, stack: &stack) else { return nil }
        return (hit.point, hit.normal, hit.squared)
    }

    private func nearest(to point: Point, limit: Double, in view: View = .rest, placementMaterialOnly: Bool = false,
                         hintFace: Int32?, stack: inout [(index: Int, squared: Double)])
        -> (point: Point, normal: Point, squared: Double, face: Int32)? {
        let padding = view.padding
        guard !nodes.isEmpty else { return nil }
        var best: (point: Point, normal: Point, squared: Double, face: Int)?
        var cutoff = limit
        let hintIndex = hintFace.flatMap { hint -> Int? in
            let face = Int(hint)
            guard face >= 0, face < triangles.count, !placementMaterialOnly || triangles[face].isClosedPlacementFace else {
                return nil
            }
            return face
        }
        if let face = hintIndex {
            let triangle = triangle(face, in: view)
            let witness = triangle.nearest(to: point)
            let squared = simd_length_squared(witness - point)
            if squared < cutoff {
                best = (witness, triangle.normal, squared, face)
                cutoff = squared
            }
        }
        let rootSquared = nodeBounds(0, in: view).distanceSquared(to: point, padding: padding)
        guard rootSquared <= cutoff else {
            return best.map { ($0.point, $0.normal, $0.squared, Int32($0.face)) }
        }
        stack.removeAll(keepingCapacity: true)
        stack.append((0, rootSquared))
        while let item = stack.popLast() {
            guard item.squared <= cutoff else { continue }
            let node = nodes[item.index]
            if let children = node.children {
                let left = nodeBounds(children.x, in: view).distanceSquared(to: point, padding: padding)
                let right = nodeBounds(children.y, in: view).distanceSquared(to: point, padding: padding)
                if left <= right {
                    if right <= cutoff { stack.append((children.y, right)) }
                    if left <= cutoff { stack.append((children.x, left)) }
                } else {
                    if left <= cutoff { stack.append((children.x, left)) }
                    if right <= cutoff { stack.append((children.y, right)) }
                }
            } else {
                for face in node.range where face != hintIndex {
                    guard !placementMaterialOnly || triangles[face].isClosedPlacementFace else { continue }
                    guard faceBounds(face, in: view).distanceSquared(to: point, padding: padding) <= cutoff else { continue }
                    let triangle = triangle(face, in: view)
                    let witness = triangle.nearest(to: point)
                    let squared = simd_length_squared(witness - point)
                    if let current = best {
                        if squared < current.squared || (squared == current.squared && face < current.face) {
                            best = (witness, triangle.normal, squared, face)
                            cutoff = squared
                        }
                    } else if squared < cutoff {
                        best = (witness, triangle.normal, squared, face)
                        cutoff = squared
                    }
                }
            }
        }
        return best.map { ($0.point, $0.normal, $0.squared, Int32($0.face)) }
    }

    struct RayScratch {
        fileprivate var distances: [Double] = []
        fileprivate var nodeStack: [Int] = []
    }

    private func encloses(_ point: Point, in view: View = .rest, placementMaterialOnly: Bool = false) -> Bool {
        let hasClosedMaterial = placementMaterialOnly ? hasClosedPlacementComponents : isClosed
        guard hasClosedMaterial, !nodes.isEmpty,
              nodeBounds(0, in: view).distanceSquared(to: point, padding: view.padding) == 0 else { return false }
        var scratch = RayScratch()
        return hasInteriorCrossings(from: point, in: view, placementMaterialOnly: placementMaterialOnly, scratch: &scratch)
    }

    private func hasInteriorCrossings(from point: Point, in view: View = .rest, placementMaterialOnly: Bool = false,
                                      staticFacePadding: Double? = nil, scratch: inout RayScratch) -> Bool {
        let direction = Point(1, 0.3713906763541037, 0.6180339887498949)
        // Require odd crossings on both ends of a line. Take parity across
        // all closed components together, so a nested inner shell stays a cavity.
        return oddCrossings(from: point, direction: direction, in: view,
                            placementMaterialOnly: placementMaterialOnly, staticFacePadding: staticFacePadding,
                            scratch: &scratch) &&
            oddCrossings(from: point, direction: -direction, in: view,
                         placementMaterialOnly: placementMaterialOnly, staticFacePadding: staticFacePadding,
                         scratch: &scratch)
    }

    private func oddCrossings(from point: Point, direction: Point, in view: View,
                              placementMaterialOnly: Bool, staticFacePadding: Double?, scratch: inout RayScratch) -> Bool {
        let staticRay = view.isRest ? staticFacePadding.map {
            (padding: Point(repeating: $0), inverseDirection: Point(repeating: 1) / direction)
        } : nil
        scratch.distances.removeAll(keepingCapacity: true)
        scratch.nodeStack.removeAll(keepingCapacity: true)
        scratch.nodeStack.append(0)
        while let index = scratch.nodeStack.popLast() {
            let node = nodes[index]
            guard nodeBounds(index, in: view).crossesRay(from: point, along: direction, padding: view.padding) else { continue }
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
                        candidate = triangle(face, in: view)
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

    /// The rest surface's nearest point to `point` within the squared distance `limit`, with the normal of the face it
    /// lies on as wound (outward on an inflatable's wall, BB-D33).
    func nearestFace(to point: Point, limit: Double) -> (point: Point, normal: Point, squared: Double)? {
        nearest(to: point, limit: limit)
    }

    /// Same as `nearestFace(to:limit:)`, seeded with an optional `hintFace` from an earlier step and reusing `stack`.
    func nearestFace(to point: Point, limit: Double, hintFace: Int32?, stack: inout [(index: Int, squared: Double)])
        -> (point: Point, normal: Point, squared: Double, face: Int32)? {
        nearest(to: point, limit: limit, hintFace: hintFace, stack: &stack)
    }

    /// Whether any face of the rest surface lies strictly within `radiusSquared` of `point`, updating `hintFace`.
    func hasFace(near point: Point, radiusSquared limit: Double, hintFace: inout Int32,
                 stack: inout [(index: Int, squared: Double)]) -> Bool {
        guard !nodes.isEmpty else { return false }
        if hintFace >= 0, Int(hintFace) < triangles.count {
            let face = Int(hintFace)
            if triangles[face].bounds.distanceSquared(to: point) <= limit,
               simd_length_squared(self[face].nearest(to: point) - point) < limit {
                return true
            }
        }
        let rootSquared = nodes[0].bounds.distanceSquared(to: point)
        guard rootSquared <= limit else { return false }
        stack.removeAll(keepingCapacity: true)
        stack.append((0, rootSquared))
        while let item = stack.popLast() {
            let node = nodes[item.index]
            if let children = node.children {
                let left = nodes[children.x].bounds.distanceSquared(to: point)
                let right = nodes[children.y].bounds.distanceSquared(to: point)
                if left <= right {
                    if right <= limit { stack.append((children.y, right)) }
                    if left <= limit { stack.append((children.x, left)) }
                } else {
                    if left <= limit { stack.append((children.x, left)) }
                    if right <= limit { stack.append((children.y, right)) }
                }
            } else {
                for face in node.range where triangles[face].bounds.distanceSquared(to: point) <= limit {
                    if simd_length_squared(self[face].nearest(to: point) - point) < limit {
                        hintFace = Int32(face)
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Each face of the rest surface within `radius` of `point`: its nearest point there and its normal as wound.
    func faces(near point: Point, radius: Double) -> [(point: Point, normal: Point)] {
        guard radius > 0, radius.isFinite, !nodes.isEmpty else { return [] }
        let limit = radius * radius
        var found: [(point: Point, normal: Point)] = []
        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.distanceSquared(to: point) <= limit else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
            } else {
                for face in node.range where triangles[face].bounds.distanceSquared(to: point) <= limit {
                    let triangle = self[face]
                    let nearest = triangle.nearest(to: point)
                    if simd_length_squared(nearest - point) <= limit { found.append((nearest, triangle.normal)) }
                }
            }
        }
        return found
    }

    /// Where the segment from `start` to `end` crosses the rest surface, as fractions of the way along it, in order; a
    /// crossing through an edge or vertex shared by several faces once.
    func crossings(from start: Point, to end: Point) -> [Double] {
        guard !nodes.isEmpty else { return [] }
        let direction = end - start
        let padding = Point(repeating: 8 * simd_reduce_max(simd_max(simd_abs(start), simd_abs(end))).ulp)
        var cuts: [Double] = []
        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard node.bounds.crossesSegment(from: start, along: direction, before: 1, padding: padding) else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
            } else {
                for face in node.range where triangles[face].bounds.crossesSegment(from: start, along: direction, before: 1,
                                                                                  padding: padding) {
                    if let t = self[face].intersection(from: start, direction: direction), t > 0, t < 1 { cuts.append(t) }
                }
            }
        }
        return Self.merged(cuts)
    }

    /// `crossings(from:to:)` looked for among `faces` alone: the same when they hold every face whose bounds the segment
    /// crosses, as a face's bounds lie within those of each node above it, so the segment crosses those too.
    func crossings(from start: Point, to end: Point, among faces: ArraySlice<Int>) -> [Double] {
        var cuts: [Double] = []
        crossings(from: start, to: end, among: faces, into: &cuts)
        return cuts
    }

    func crossings(from start: Point, to end: Point, among faces: ArraySlice<Int>, into cuts: inout [Double]) {
        cuts.removeAll(keepingCapacity: true)
        let direction = end - start
        let padding = Point(repeating: 8 * simd_reduce_max(simd_max(simd_abs(start), simd_abs(end))).ulp)
        for face in faces where triangles[face].bounds.crossesSegment(from: start, along: direction, before: 1, padding: padding) {
            if let t = self[face].intersection(from: start, direction: direction), t > 0, t < 1 { cuts.append(t) }
        }
        Self.mergeInPlace(&cuts)
    }

    /// Cuts in order, one of those closer than rounding.
    private static func merged(_ cuts: [Double]) -> [Double] {
        var copy = cuts
        mergeInPlace(&copy)
        return copy
    }

    private static func mergeInPlace(_ cuts: inout [Double]) {
        guard cuts.count > 1 else { return }
        cuts.sort()
        var write = 1
        var last = cuts[0]
        for read in 1..<cuts.count {
            let cut = cuts[read]
            if cut - last > 16 * max(cut.ulp, last.ulp) {
                cuts[write] = cut
                last = cut
                write += 1
            }
        }
        cuts.removeLast(cuts.count - write)
    }

    /// Appends each face of the rest surface whose bounds meet the box from `lower` to `upper`; `stack` is scratch.
    func appendFaces(meeting lower: Point, _ upper: Point, to faces: inout [Int], stack: inout [Int]) {
        guard !nodes.isEmpty else { return }
        func meets(_ bounds: Bounds) -> Bool {
            simd_reduce_max(Point(bounds.lower) - upper) <= 0 && simd_reduce_max(lower - Point(bounds.upper)) <= 0
        }
        stack.removeAll(keepingCapacity: true)
        stack.append(0)
        while let index = stack.popLast() {
            let node = nodes[index]
            guard meets(node.bounds) else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
            } else {
                for face in node.range where meets(triangles[face].bounds) { faces.append(face) }
            }
        }
    }

    /// Whether the ray from `point` along `direction` crosses the rest surface an odd number of times.
    func crossesOddly(from point: Point, along direction: Point) -> Bool {
        guard !nodes.isEmpty else { return false }
        var scratch = RayScratch()
        return oddCrossings(from: point, direction: direction, in: .rest, placementMaterialOnly: false,
                            staticFacePadding: nil, scratch: &scratch)
    }

    func crossesOddly(from point: Point, along direction: Point, scratch: inout RayScratch) -> Bool {
        guard !nodes.isEmpty else { return false }
        return oddCrossings(from: point, direction: direction, in: .rest, placementMaterialOnly: false,
                            staticFacePadding: nil, scratch: &scratch)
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
        var padding = Point.zero
        for (index, position) in positions where vertices.indices.contains(index) {
            padding = simd_max(padding, simd_abs(Point(position) - Point(vertices[index])))
        }
        return hasPlacementPenetration(with: obstacle, obstacleOrigin: obstacleOrigin, obstacleRotation: obstacleRotation,
                                       in: View(positions: positions, padding: padding), motion: padding)
    }

    /// The same check on a deformation of this surface. A deformation of another mesh falls back
    /// to its sparse positions under one padding.
    func hasPlacementPenetration(with obstacle: Self, obstacleOrigin: Point, obstacleRotation: simd_quatd,
                                 deformation: Deformation) -> Bool {
        guard deformation.points.count == vertices.count, deformation.nodeBounds.count == nodes.count else {
            return hasPlacementPenetration(with: obstacle, obstacleOrigin: obstacleOrigin, obstacleRotation: obstacleRotation,
                                           positions: deformation.positions)
        }
        return hasPlacementPenetration(with: obstacle, obstacleOrigin: obstacleOrigin, obstacleRotation: obstacleRotation,
                                       in: View(deformation: deformation), motion: deformation.motion)
    }

    private func hasPlacementPenetration(with obstacle: Self, obstacleOrigin: Point, obstacleRotation: simd_quatd,
                                         in view: View, motion: Point) -> Bool {
        guard let rest = nodes.first?.bounds, let otherRoot = obstacle.nodes.first?.bounds else { return false }
        let pose = Pose(position: obstacleOrigin, orientation: obstacleRotation)
        let inverse = pose.rotation.transpose
        let padding = view.padding
        guard nodeBounds(0, in: view).overlaps(otherRoot, transformedBy: pose, padding: padding) else { return false }

        // Both meshes and authored transforms are stored as Float. Scale
        // this allowance with their representable coordinate precision.
        let scale = max(simd_reduce_max(simd_abs(obstacleOrigin)),
                        Double(simd_reduce_max(simd_max(simd_abs(rest.lower), simd_abs(rest.upper)))),
                        Double(simd_reduce_max(simd_max(simd_abs(otherRoot.lower), simd_abs(otherRoot.upper)))),
                        simd_reduce_max(motion))
        let tolerance = Self.placementTolerance(at: scale)
        @Sendable func inObstacle(_ point: Point) -> Bool {
            obstacle.strictlyEncloses(inverse * (point - pose.position), clearance: tolerance)
        }
        @Sendable func inSurface(_ point: Point) -> Bool {
            strictlyEncloses(point, clearance: tolerance, in: view)
        }

        // Whole containment can occur without any intersecting surface facets.
        for corners in placementSampleFaces where inObstacle(placementSample(corners, in: view)) { return true }
        for corners in obstacle.placementSampleFaces where inSurface(pose.apply(obstacle.placementSample(corners))) { return true }

        // A refit deformation is also judged in the obstacle's own frame. A large tilted prop's box
        // covers much of a small shell in the shell's frame, while in its own frame only boxes near
        // its faces meet it. Padded by the tolerance. The padded sparse query keeps its single test.
        let reverse = view.deformation == nil ? nil :
            Pose(position: obstacleRotation.inverse.act(-obstacleOrigin), orientation: obstacleRotation.inverse)
        let slack = Point(repeating: tolerance)
        @Sendable func meets(_ pair: SIMD2<Int>) -> Bool {
            let surfaceBounds = nodeBounds(pair.x, in: view), obstacleBounds = obstacle.nodes[pair.y].bounds
            return surfaceBounds.overlaps(obstacleBounds, transformedBy: pose, padding: padding) &&
                reverse.map({ obstacleBounds.overlaps(surfaceBounds, transformedBy: $0, padding: slack) }) != false
        }
        // The larger group splits first; the other group's bounds still prune those pairs. Nil for two leaves.
        @Sendable func split(_ pair: SIMD2<Int>) -> (SIMD2<Int>, SIMD2<Int>)? {
            let a = nodes[pair.x], b = obstacle.nodes[pair.y]
            if let children = a.children, b.children == nil || a.range.count >= b.range.count {
                return ([children.x, pair.y], [children.y, pair.y])
            }
            if let children = b.children { return ([pair.x, children.x], [pair.x, children.y]) }
            return nil
        }
        // Whether anything below `start` crosses; `stop` ends the search early.
        @Sendable func crosses(below start: SIMD2<Int>, scratch: inout CrossingScratch, stop: () -> Bool) -> Bool {
            scratch.stack.removeAll(keepingCapacity: true)
            scratch.stack.append(start)
            while let pair = scratch.stack.popLast() {
                if stop() { return false }
                guard meets(pair) else { continue }
                if let (first, second) = split(pair) {
                    scratch.stack.append(first)
                    scratch.stack.append(second)
                    continue
                }
                let a = nodes[pair.x], b = obstacle.nodes[pair.y]
                for aFace in a.range {
                    let first = triangle(aFace, in: view)
                    let firstBounds = faceBounds(aFace, in: view)
                    for bFace in b.range where firstBounds.overlaps(
                        obstacle.triangles[bFace].bounds, transformedBy: pose, padding: padding) &&
                        reverse.map({ obstacle.triangles[bFace].bounds.overlaps(firstBounds, transformedBy: $0,
                                                                                padding: slack) }) != false {
                        let second = obstacle[bFace].transformed(by: pose)
                        // A facet wholly beyond tolerance on one side of the other's plane neither
                        // crosses it, shares a seam with it nor coincides with it. Only the
                        // per-face containment probes apply.
                        let apart = first.liesBeside(second, tolerance: tolerance)
                        if !apart, first.crossesInterior(of: second, tolerance: tolerance) { return true }

                        // A crossing can align exactly with a triangulation edge.
                        // Confirm strict interior on a source face in this case.
                        if obstacle.hasClosedPlacementComponents,
                           scratch.firstExamination(ofSurfaceFace: aFace, among: triangles.count),
                           inObstacle(first.a) || inObstacle(first.b) || inObstacle(first.c) ||
                            inObstacle(first.center) { return true }
                        if hasClosedPlacementComponents,
                           scratch.firstExamination(ofObstacleFace: bFace, among: obstacle.triangles.count),
                           inSurface(second.a) || inSurface(second.b) || inSurface(second.c) ||
                            inSurface(second.center) { return true }
                        guard !apart else { continue }

                        // A sheet can cut a closed tool exactly through its
                        // stitched edge, with no tool triangle straddling the sheet.
                        if obstacle.hasClosedPlacementComponents, let probe = first.seamProbe(across: second, tolerance: tolerance),
                           obstacle.hasMaterial(along: inverse * (probe.0 - pose.position),
                                                to: inverse * (probe.1 - pose.position),
                                                clearance: tolerance) { return true }
                        if hasClosedPlacementComponents, let probe = second.seamProbe(across: first, tolerance: tolerance),
                           hasMaterial(along: probe.0, to: probe.1, clearance: tolerance, in: view) { return true }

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
            return false
        }

        // Every pair splits the same way wherever it is judged, and each leaf pair's tests and each
        // face's probes depend on that pair or face alone. So the pairs may be judged in any order and
        // on any core, a face probed more than once: a crossing anywhere is the same answer. A large
        // query shares out the pairs below its top levels; a small one stays on this thread.
        var level = [SIMD2(0, 0)]
        var work: [SIMD2<Int>] = []
        while !level.isEmpty, level.count < 64 {
            var next: [SIMD2<Int>] = []
            for pair in level where meets(pair) {
                if let (first, second) = split(pair) {
                    next.append(first)
                    next.append(second)
                } else {
                    work.append(pair)
                }
            }
            level = next
        }
        work += level
        guard work.count >= 16 else {
            var scratch = CrossingScratch()
            return work.contains { crosses(below: $0, scratch: &scratch, stop: { false }) }
        }
        let pairs = work, progress = CrossingProgress()
        DispatchQueue.concurrentPerform(iterations: min(pairs.count, ProcessInfo.processInfo.activeProcessorCount)) { _ in
            var scratch = CrossingScratch()
            while !progress.found.load(ordering: .relaxed) {
                let item = progress.next.wrappingAdd(1, ordering: .relaxed).oldValue
                guard item < pairs.count else { return }
                if crosses(below: pairs[item], scratch: &scratch, stop: { progress.found.load(ordering: .relaxed) }) {
                    progress.found.store(true, ordering: .relaxed)
                }
            }
        }
        return progress.found.load(ordering: .relaxed)
    }

    private func placementSample(_ corners: SIMD3<Int>, in view: View = .rest) -> Point {
        let a = Point(position(corners.x, in: view))
        let b = Point(position(corners.y, in: view))
        let c = Point(position(corners.z, in: view))
        return a + ((b - a) + (c - a)) / 3
    }

    private func strictlyEncloses(_ point: Point, clearance: Double, in view: View = .rest) -> Bool {
        encloses(point, in: view, placementMaterialOnly: true) &&
            nearest(to: point, limit: clearance * clearance, in: view, placementMaterialOnly: true) == nil
    }

    private func hasMaterial(along start: Point, to end: Point, clearance: Double, in view: View = .rest) -> Bool {
        let direction = end - start
        let length = simd_length(direction)
        var cuts = [0.0, 1.0]
        var stack = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard nodeBounds(index, in: view).crossesSegment(from: start, along: direction, before: 1,
                                                             padding: view.padding) else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
            } else {
                for face in node.range where triangles[face].isClosedPlacementFace {
                    if let t = triangle(face, in: view).intersection(from: start, direction: direction),
                       t > 0 && t < 1 { cuts.append(t) }
                }
            }
        }
        cuts.sort()
        // In each open segment between real surface hits, material occupancy
        // is constant. Strict enclosure also discards segments on the surface.
        for (lower, upper) in zip(cuts, cuts.dropFirst()) where (upper - lower) * length > 2 * clearance {
            let midpoint = start + ((lower + upper) * 0.5) * direction
            if strictlyEncloses(midpoint, clearance: clearance, in: view) { return true }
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
        var toolCrossings = RayScratch()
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
    /// Whether every corner lies beyond `tolerance` on one side of the other facet's plane,
    /// measured exactly as the crossing, seam and shared-face tests measure it.
    func liesBeside(_ other: Self, tolerance: Double) -> Bool {
        let normal = other.normal
        let distance = SIMD3(simd_dot(a - other.a, normal), simd_dot(b - other.a, normal), simd_dot(c - other.a, normal))
        return simd_reduce_min(distance) > tolerance || simd_reduce_max(distance) < -tolerance
    }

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

/// Vertices at exactly the same position: UV and material seams of one surface.
enum CoincidentVertices {
    /// For every vertex, the first vertex in index order at its position, as a dictionary keyed
    /// by the position would return. Positions compare by `==`: -0 matches +0 and a NaN lane
    /// matches nothing. `T` must hold every index; it is `UInt32` or `Int32` for these meshes.
    static func firstCopies<T: FixedWidthInteger>(of positions: [SIMD3<Float>], as _: T.Type) -> [T] {
        let count = positions.count
        precondition(count <= Int(UInt32.max) && count <= Int(T.max))
        // An open-addressed table of first copies, at most half full. `UInt32.max` marks an empty slot.
        var capacity = 16
        while capacity < 2 * count { capacity <<= 1 }
        let mask = capacity - 1
        var table = [UInt32](repeating: .max, count: capacity)
        return [T](unsafeUninitializedCapacity: count) { owners, initialized in
            positions.withUnsafeBufferPointer { points in
                table.withUnsafeMutableBufferPointer { table in
                    for index in 0..<count {
                        let point = points[index]
                        guard point == point else {
                            owners[index] = T(index)
                            continue
                        }
                        var slot = Int(truncatingIfNeeded: hash(point)) & mask
                        while true {
                            let stored = table[slot]
                            if stored == .max {
                                table[slot] = UInt32(index)
                                owners[index] = T(index)
                                break
                            }
                            if points[Int(stored)] == point {
                                owners[index] = T(stored)
                                break
                            }
                            slot = (slot + 1) & mask
                        }
                    }
                }
            }
            initialized = count
        }
    }

    /// Equal positions hash alike: a zero lane hashes as +0.
    @inline(__always)
    private static func hash(_ point: SIMD3<Float>) -> UInt64 {
        func lane(_ value: Float) -> UInt64 { UInt64(value == 0 ? 0 : value.bitPattern) }
        var mixed = lane(point.x) &* 0x9E37_79B9_7F4A_7C15
        mixed ^= lane(point.y) &* 0xC2B2_AE3D_27D4_EB4F
        mixed ^= lane(point.z) &* 0x1656_67B1_9E37_79F9
        mixed ^= mixed >> 31
        mixed &*= 0xBF58_476D_1CE4_E5B9
        mixed ^= mixed >> 29
        return mixed
    }
}

/// One thread's traversal stack and the faces it has already probed for containment, the latter
/// allocated on first use.
private struct CrossingScratch {
    var stack: [SIMD2<Int>] = []
    private var surfaceFaces: [Bool] = []
    private var obstacleFaces: [Bool] = []

    mutating func firstExamination(ofSurfaceFace face: Int, among count: Int) -> Bool {
        Self.first(face, in: &surfaceFaces, count: count)
    }

    mutating func firstExamination(ofObstacleFace face: Int, among count: Int) -> Bool {
        Self.first(face, in: &obstacleFaces, count: count)
    }

    private static func first(_ face: Int, in examined: inout [Bool], count: Int) -> Bool {
        if examined.isEmpty { examined = [Bool](repeating: false, count: count) }
        guard !examined[face] else { return false }
        examined[face] = true
        return true
    }
}

/// The next pair to judge and whether any thread has found a crossing.
private final class CrossingProgress: Sendable {
    let next = Atomic<Int>(0)
    let found = Atomic<Bool>(false)
}
