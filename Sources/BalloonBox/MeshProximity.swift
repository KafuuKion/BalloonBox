import simd

/// A closed prop mesh's triangles in a bounding volume hierarchy (BX-50): its nearest point to a point, whether it
/// encloses a point, and whether a triangle crosses it, each in about the logarithm of its triangles rather than all
/// of them, so a wall can be draped on an imported prop as on a box or a sphere (`ShellDent.wrap`). Containment is the
/// parity of crossings along the same skewed ray the dent solve took over every triangle, with the same predicates,
/// so it answers as that did. The hierarchy splits at the middle of the centroids' spread along its longest side, down
/// to a few triangles a leaf (as ray tracers and collision libraries build theirs, and the import's contact index does).
struct MeshProximity: Sendable {
    private struct Node: Sendable {
        var lower: SIMD3<Double>
        var upper: SIMD3<Double>
        /// A leaf's triangles are `order[first..<first + count]`; an inner node (count 0) has its children at its own
        /// index plus one and at `first`.
        var first: Int32
        var count: Int32
    }

    private let vertices: [SIMD3<Double>]
    private let triangles: [SIMD3<Int32>]
    private let order: [Int32]
    private let nodes: [Node]
    /// The mesh's bounds.
    let lower: SIMD3<Double>
    let upper: SIMD3<Double>
    /// A point inside the mesh, which tests of the prop's side of a wall ask about: the middle of its bounds when the
    /// mesh encloses it, else (a ring's lies in its hole, where a wall draped on it may dip between its sides) the middle
    /// of the first stretch of the mesh that a ray from there along an axis passes through.
    private(set) var interior: SIMD3<Double>

    /// The most triangles a leaf holds.
    private static let leafSize = 4
    /// The ray a containment test casts: a fixed skew, so it runs along no axis-aligned face or edge.
    private static let ray = simd_normalize(SIMD3<Double>(0.5772, 0.6181, 0.5329))

    init(vertices: [SIMD3<Double>], triangles: [SIMD3<Int32>]) {
        self.vertices = vertices
        self.triangles = triangles
        let low = vertices.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
        let high = vertices.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
        lower = low
        upper = high
        interior = (low + high) / 2
        guard !triangles.isEmpty else {
            order = []
            nodes = []
            return
        }
        var boxes: [(lower: SIMD3<Double>, upper: SIMD3<Double>)] = []
        boxes.reserveCapacity(triangles.count)
        for t in triangles {
            let a = vertices[Int(t.x)], b = vertices[Int(t.y)], c = vertices[Int(t.z)]
            boxes.append((simd_min(a, simd_min(b, c)), simd_max(a, simd_max(b, c))))
        }
        let centres = boxes.map { ($0.lower + $0.upper) / 2 }
        var order = (0..<Int32(triangles.count)).map { $0 }
        var nodes: [Node] = []
        nodes.reserveCapacity(2 * triangles.count / Self.leafSize + 1)
        func build(_ range: Range<Int>) -> Int {
            var low = SIMD3(repeating: Double.infinity), high = SIMD3(repeating: -Double.infinity)
            var centreLow = low, centreHigh = high
            for k in range {
                let index = Int(order[k])
                low = simd_min(low, boxes[index].lower)
                high = simd_max(high, boxes[index].upper)
                centreLow = simd_min(centreLow, centres[index])
                centreHigh = simd_max(centreHigh, centres[index])
            }
            let index = nodes.count
            nodes.append(Node(lower: low, upper: high, first: Int32(range.lowerBound), count: Int32(range.count)))
            let spread = centreHigh - centreLow
            guard range.count > Self.leafSize, spread.max() > 0 else { return index }
            let axis = spread.x >= spread.y && spread.x >= spread.z ? 0 : spread.y >= spread.z ? 1 : 2
            // Centroids below the middle of their spread first: both sides keep at least one.
            let threshold = (centreLow[axis] + centreHigh[axis]) / 2
            var middle = range.lowerBound
            for k in range where centres[Int(order[k])][axis] < threshold {
                order.swapAt(middle, k)
                middle += 1
            }
            _ = build(range.lowerBound..<middle)
            let second = build(middle..<range.upperBound)
            nodes[index].first = Int32(second)
            nodes[index].count = 0
            return index
        }
        _ = build(0..<triangles.count)
        self.order = order
        self.nodes = nodes
        interior = Self.interior(of: self)
    }

    private static func interior(of mesh: MeshProximity) -> SIMD3<Double> {
        let middle = (mesh.lower + mesh.upper) / 2
        guard !mesh.encloses(middle) else { return middle }
        let span = simd_length(mesh.upper - mesh.lower)
        let tilt = 1e-3 * SIMD3<Double>(1, 0.3713906763541037, 0.6180339887498949)
        for axis in [SIMD3<Double>(1, 0, 0), [0, 0, 1], [0, 1, 0], [-1, 0, 0], [0, 0, -1], [0, -1, 0]] {
            let end = middle + simd_normalize(axis + tilt) * span
            let cuts = mesh.crossings(from: middle, to: end)
            guard cuts.count >= 2 else { continue }
            let inside = middle + (cuts[0] + cuts[1]) / 2 * (end - middle)
            if mesh.encloses(inside) { return inside }
        }
        return middle
    }

    private func corners(_ k: Int) -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        let t = triangles[Int(order[k])]
        return (vertices[Int(t.x)], vertices[Int(t.y)], vertices[Int(t.z)])
    }

    private static func distanceSquared(_ p: SIMD3<Double>, _ node: Node) -> Double {
        simd_length_squared(simd_max(simd_max(node.lower - p, p - node.upper), .zero))
    }

    /// The mesh's nearest point to `p` and its distance, when nearer than `limit`.
    func nearest(to p: SIMD3<Double>, limit: Double) -> (distance: Double, point: SIMD3<Double>)? {
        guard !nodes.isEmpty else { return nil }
        var best: (distance: Double, point: SIMD3<Double>)?
        var bound = limit * limit
        var stack: [Int] = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard Self.distanceSquared(p, node) < bound else { continue }
            if node.count > 0 {
                for k in Int(node.first)..<Int(node.first + node.count) {
                    let (a, b, c) = corners(k)
                    let q = ShellDent.closestOnTriangle(p, a, b, c).point
                    let d = simd_distance(p, q)
                    if d < (best?.distance ?? limit) {
                        best = (d, q)
                        bound = d * d
                    }
                }
                continue
            }
            // The nearer child first, so it tightens the bound for the other.
            let left = index + 1, right = Int(node.first)
            if Self.distanceSquared(p, nodes[left]) <= Self.distanceSquared(p, nodes[right]) {
                stack.append(right)
                stack.append(left)
            } else {
                stack.append(left)
                stack.append(right)
            }
        }
        return best
    }

    /// Whether `p` lies inside the mesh: an odd number of its triangles cross the segment from `p` along the skewed ray
    /// to beyond its bounds.
    func encloses(_ p: SIMD3<Double>) -> Bool {
        guard !nodes.isEmpty, simd_reduce_max(p - upper) < 0, simd_reduce_max(lower - p) < 0 else { return false }
        let far = p + Self.ray * (simd_length(upper - lower) * 2 + 1)
        let pad = SIMD3<Double>(repeating: 8 * simd_reduce_max(simd_max(simd_abs(lower), simd_abs(upper))).ulp)
        var odd = false
        var stack: [Int] = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard Self.segment(p, far, meets: node.lower - pad, node.upper + pad) else { continue }
            if node.count > 0 {
                for k in Int(node.first)..<Int(node.first + node.count) {
                    let (a, b, c) = corners(k)
                    if ShellDent.segmentCrossesTriangle(p, far, a, b, c) { odd.toggle() }
                }
                continue
            }
            stack.append(index + 1)
            stack.append(Int(node.first))
        }
        return odd
    }

    /// Whether triangle pqr crosses the mesh's surface: an edge of the mesh through it, or one of its edges through a
    /// triangle of the mesh.
    func crosses(_ p: SIMD3<Double>, _ q: SIMD3<Double>, _ r: SIMD3<Double>) -> Bool {
        guard !nodes.isEmpty else { return false }
        let low = simd_min(p, simd_min(q, r)), high = simd_max(p, simd_max(q, r))
        var stack: [Int] = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard simd_reduce_max(node.lower - high) <= 0, simd_reduce_max(low - node.upper) <= 0 else { continue }
            if node.count > 0 {
                for k in Int(node.first)..<Int(node.first + node.count) {
                    let (a, b, c) = corners(k)
                    guard simd_reduce_max(simd_min(a, simd_min(b, c)) - high) <= 0,
                          simd_reduce_max(low - simd_max(a, simd_max(b, c))) <= 0 else { continue }
                    for (u, v) in [(a, b), (b, c), (c, a)] where ShellDent.segmentCrossesTriangle(u, v, p, q, r) { return true }
                    for (u, v) in [(p, q), (q, r), (r, p)] where ShellDent.segmentCrossesTriangle(u, v, a, b, c) { return true }
                }
                continue
            }
            stack.append(index + 1)
            stack.append(Int(node.first))
        }
        return false
    }

    /// Where the segment from `a` to `b` crosses the mesh's triangles, as fractions of the way along it, in order; a
    /// crossing through an edge or vertex several triangles share once.
    func crossings(from a: SIMD3<Double>, to b: SIMD3<Double>) -> [Double] {
        guard !nodes.isEmpty else { return [] }
        let d = b - a
        let pad = SIMD3<Double>(repeating: 8 * simd_reduce_max(simd_max(simd_abs(lower), simd_abs(upper))).ulp)
        var cuts: [Double] = []
        var stack: [Int] = [0]
        while let index = stack.popLast() {
            let node = nodes[index]
            guard Self.segment(a, b, meets: node.lower - pad, node.upper + pad) else { continue }
            if node.count > 0 {
                for k in Int(node.first)..<Int(node.first + node.count) {
                    // Möller and Trumbore (1997).
                    let (p, q, r) = corners(k)
                    let e1 = q - p, e2 = r - p
                    let h = simd_cross(d, e2)
                    let det = simd_dot(e1, h)
                    guard det != 0 else { continue }
                    let s = a - p
                    let u = simd_dot(s, h) / det
                    guard u >= 0, u <= 1 else { continue }
                    let w = simd_cross(s, e1)
                    let v = simd_dot(d, w) / det
                    guard v >= 0, u + v <= 1 else { continue }
                    let t = simd_dot(e2, w) / det
                    if t > 0, t < 1 { cuts.append(t) }
                }
                continue
            }
            stack.append(index + 1)
            stack.append(Int(node.first))
        }
        cuts.sort()
        var merged: [Double] = []
        for cut in cuts where merged.last.map({ cut - $0 > 16 * Swift.max(cut.ulp, $0.ulp) }) ?? true { merged.append(cut) }
        return merged
    }

    /// Whether the segment from `a` to `b` meets the box from `low` to `high` (slabs).
    private static func segment(_ a: SIMD3<Double>, _ b: SIMD3<Double>, meets low: SIMD3<Double>, _ high: SIMD3<Double>) -> Bool {
        let d = b - a
        var near = 0.0, far = 1.0
        for axis in 0..<3 {
            if d[axis] == 0 {
                if a[axis] < low[axis] || a[axis] > high[axis] { return false }
                continue
            }
            let s = (low[axis] - a[axis]) / d[axis], t = (high[axis] - a[axis]) / d[axis]
            near = Swift.max(near, Swift.min(s, t))
            far = Swift.min(far, Swift.max(s, t))
            if near > far { return false }
        }
        return true
    }
}
