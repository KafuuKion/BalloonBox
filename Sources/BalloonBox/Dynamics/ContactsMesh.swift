import simd

/// Static local-space triangle hierarchy. Updating a rigid pose only changes the query
/// transform. A preorder escape index skips entire disjoint branches without a stack.
final class ContactMesh {
    typealias V = DynamicsPoint

    /// Each query uses the two poses at its entry. A face projection can move
    /// the rigid body mid-traversal, so only the *next* query sees the new maps.
    private struct Map {
        let inverse: simd_double3x3
        let extent: simd_double3x3
        let position: V
        init(_ p: V, _ q: simd_quatd) {
            position = p
            let r = simd_double3x3(q).transpose
            inverse = r
            extent = simd_double3x3(columns: (simd_abs(r[0]),simd_abs(r[1]),simd_abs(r[2])))
        }
        @inline(__always)
        func local(_ centre: V, _ span: V) -> ContactBounds {
            let h = extent[0]*span.x+extent[1]*span.y+extent[2]*span.z
            let c = inverse*(centre-position)
            return ContactBounds(low: c-h,high: c+h)
        }
    }

    private struct Node {
        var bounds: ContactBounds
        var escape: Int
        var face: DynamicsTriangle?
    }
    private var nodes: [Node] = []

    private(set) weak var owner: DynamicsBody?
    private let solid: SolidFeatures
    private let vertices: [V]
    private var start = Map(.zero,simd_quatd(real: 1,imag: .zero))
    private var current = Map(.zero,simd_quatd(real: 1,imag: .zero))
    private var rotation = simd_quatd(real: 1,imag: .zero)
    // Direct-mapped scratch, independent of the size of the imported mesh.
    // A conflict merely recomputes the exact vertices for the requested face.
    private struct Entry {
        var face = DynamicsTriangle(repeating: -1)
        var revision: UInt64 = 0
        var value = ContactPrimitive(.zero,.zero,.zero)
    }
    private var previousFaces = [Entry](repeating: Entry(),count: 128)
    private var currentFaces = [Entry](repeating: Entry(),count: 128)
    private var step: UInt64 = 0
    private var revision: UInt64 = 0

    func exterior(_ face: DynamicsTriangle) -> DynamicsPoint? {
        solid.outward(face).map { rotation.act($0) }
    }

    func begin(_ body: DynamicsBody) {
        owner = body
        step &+= 1
        start = Map(body.previousPosition,body.previousRotation)
        update(body)
    }

    func update(_ body: DynamicsBody) {
        revision &+= 1
        rotation = body.rotation
        current = Map(body.position,rotation)
    }

    @inline(__always)
    func faces(_ t: DynamicsTriangle, _ body: DynamicsBody) -> (ContactPrimitive,ContactPrimitive) {
        let i = Int((t.x &* 31 &+ t.y &* 17 &+ t.z) & 127)
        let a = Int(t.x), b = Int(t.y), c = Int(t.z)
        if previousFaces[i].revision != step || previousFaces[i].face != t {
            let p = body.previousPosition, q = body.previousRotation
            let v = ContactPrimitive(p+q.act(vertices[a]),p+q.act(vertices[b]),p+q.act(vertices[c]))
            previousFaces[i] = Entry(face:t,revision:step,value:v)
        }
        if currentFaces[i].revision != revision || currentFaces[i].face != t {
            let p = current.position, q = rotation
            let v = ContactPrimitive(p+q.act(vertices[a]),p+q.act(vertices[b]),p+q.act(vertices[c]))
            currentFaces[i] = Entry(face:t,revision:revision,value:v)
        }
        return (currentFaces[i].value,previousFaces[i].value)
    }

    func normal(_ t: DynamicsTriangle, _ tri: ContactPrimitive, _ start: ContactPrimitive, _ body: DynamicsBody,
                _ incoming: DynamicsPoint) -> DynamicsPoint {
        solid.normal(t,tri,start,body,incoming,current.inverse,startMap: self.start.inverse)
    }

    init(vertices: [DynamicsPoint], triangles: [DynamicsTriangle], needsExterior: Bool = true) {
        self.vertices = vertices
        // Two-sided kinematic facets only need the triangle hierarchy.
        solid = SolidFeatures(vertices, needsExterior ? triangles : [])
        let bounds = triangles.map { ContactBounds(vertices[Int($0.x)],vertices[Int($0.y)],vertices[Int($0.z)]) }
        var order = Array(triangles.indices)
        nodes.reserveCapacity(2*triangles.count)
        func build(_ r: Range<Int>) {
            let index = nodes.count
            var box = bounds[order[r.lowerBound]]
            for i in r.dropFirst() { box = box.union(bounds[order[i]]) }
            nodes.append(Node(bounds: box,escape: index+1,face: nil))
            if r.count == 1 {
                nodes[index].face = triangles[order[r.lowerBound]]
                return
            }
            let span = box.high-box.low
            let k = span.x > span.y ? (span.x > span.z ? 0 : 2) : (span.y > span.z ? 1 : 2)
            let middle = box.low[k]+box.high[k]
            var mid = r.lowerBound
            for i in r {
                let box = bounds[order[i]]
                if box.low[k]+box.high[k] < middle {
                    order.swapAt(mid,i)
                    mid += 1
                }
            }
            if mid == r.lowerBound || mid == r.upperBound { mid = r.lowerBound+r.count/2 }
            build(r.lowerBound..<mid)
            build(mid..<r.upperBound)
            nodes[index].escape = nodes.count
        }
        if !order.isEmpty { build(order.indices) }
    }

    /// A fixed mesh and the previous pose remain unchanged throughout
    /// finish(). A face with no active constraint can keep that result
    /// until any of its three current positions changes.
    final class Cleared {
        private struct Test {
            let a, b, c: V
        }
        private var last: [Test]
        init(_ count: Int) {
            let missing = V(repeating: .nan)
            last = Array(repeating: Test(a: missing,b: missing,c: missing),count: count)
        }
        @inline(__always)
        func contains(_ i: Int, _ a: V, _ b: V, _ c: V) -> Bool {
            let test = last[i]
            return a == test.a && b == test.b && c == test.c
        }
        @inline(__always)
        func insert(_ i: Int, _ a: V, _ b: V, _ c: V) {
            last[i] = Test(a: a,b: b,c: c)
        }
    }

    struct Candidates {
        let positions: [V]
        let position: V
        let inverse: simd_double3x3
        let reach: V
        let slack: Double
        var indices: [Int] = []
        var cleared: Cleared?

        @inline(__always)
        func contains(_ p: V, _ i: Int) -> Bool {
            simd_reduce_max(simd_abs(p-positions[i])) <= slack
        }

        func contains(_ s: DynamicsShell) -> Bool {
            for i in positions.indices where !contains(s.positions[i],i) { return false }
            return true
        }
    }

    @inline(__always)
    func contains(_ cache: Candidates) -> Bool {
        let r = current.inverse
        let d = r-cache.inverse
        // For each local axis, bound the shift of the transformed corners
        // by rotation about the cached origin and translation in the new frame.
        let shift = simd_abs(d[0])*cache.reach.x + simd_abs(d[1])*cache.reach.y
                    + simd_abs(d[2])*cache.reach.z + simd_abs(r*(current.position-cache.position))
        return simd_reduce_max(shift) <= cache.slack
    }

    func candidates(_ s: DynamicsShell, _ body: DynamicsBody) -> Candidates {
        var reach = V.zero
        for i in s.positions.indices {
            let x = simd_max(simd_abs(s.positions[i]-current.position),
                             simd_abs(s.previous[i]-current.position))
            reach = simd_max(reach,x)
        }
        let slack = body.radius*0.01
        var cache = Candidates(positions:s.positions,position:current.position,
                               inverse:current.inverse,reach:reach,slack:slack)
        guard let root = nodes.first else { return cache }
        // A changed swept AABB corner moves at most sqrt(3)*slack in each
        // rotated coordinate. Allow another slack for the rigid pose, and
        // account for roundoff when transforming large world coordinates.
        let scale = simd_reduce_max(reach+simd_abs(current.position)+simd_abs(start.position))
        let pad = 3*slack + 128*Double.ulpOfOne*max(1,scale)
        for (index,t) in s.triangles.enumerated() {
            let i = Int(t.x), j = Int(t.y), k = Int(t.z)
            let sweep = ContactBounds(s.positions[i],s.positions[j],s.positions[k])
                .union(ContactBounds(s.previous[i],s.previous[j],s.previous[k]))
            let span = (sweep.high-sweep.low)*0.5, centre = (sweep.high+sweep.low)*0.5
            let local = current.local(centre,span).union(start.local(centre,span))
            let margin = 0.5*max(s.thickness[i],max(s.thickness[j],s.thickness[k]))
            if root.bounds.touches(local,margin+pad) { cache.indices.append(index) }
        }
        if body.inverseMass == 0 { cache.cleared = Cleared(cache.indices.count) }
        return cache
    }

    func visit(_ query: ContactBounds, margin: Double, body: DynamicsBody,
               _ callback: (DynamicsTriangle) -> Void) {
        update(body)
        visit(query,margin: margin,callback)
    }

    @inline(__always)
    func visit(_ query: ContactBounds, margin: Double,
               _ visit: (DynamicsTriangle) -> Void) {
        let span = (query.high-query.low)*0.5
        let centre = (query.high+query.low)*0.5
        let local = current.local(centre,span).union(start.local(centre,span))
        var i = 0
        while i < nodes.count {
            let node = nodes[i]
            if node.bounds.touches(local,margin) {
                if let face = node.face { visit(face) }
                i += 1
            } else {
                i = node.escape
            }
        }
    }
}

/// Faces of a closed oriented component meet along solid edges. A separating
/// direction pointing into a neighbouring triangle would split that edge.
private final class SolidFeatures {
    typealias V = DynamicsPoint
    typealias T = DynamicsTriangle
    private let vertices: [V]
    private var incident: [V: [T]] = [:]
    private var normals: [T: V] = [:]
    private var patches: [T: Patch] = [:]

    init(_ vertices: [V], _ triangles: [T]) {
        self.vertices = vertices
        // Weld coincident positions at UV and material seams without changing
        // the imported geometry. Keep open and nonmanifold sheets two-sided.
        var index = [V: Int32]()
        for i in vertices.indices { index[vertices[i]] = Int32(i) }
        var edges = [SIMD2<Int32>: Int]()
        var adjacent = [T](repeating: T(repeating: -1), count: triangles.count)
        for (i, t) in triangles.enumerated() {
            for k in 0..<3 {
                let a = index[vertices[Int(t[k])]]!
                let b = index[vertices[Int(t[(k+1)%3])]]!
                let key = SIMD2(min(a,b),max(a,b))
                if let previous = edges[key] {
                    let j = previous/3, l = previous%3
                    if adjacent[j][l] == -1 && a != b && vertices[Int(triangles[j][l])] == vertices[Int(t[(k+1)%3])] {
                        adjacent[i][k] = Int32(j)
                        adjacent[j][l] = Int32(i)
                    } else {
                        adjacent[j][l] = -2
                        adjacent[i][k] = -2
                    }
                } else {
                    edges[key] = 3*i+k
                }
            }
        }
        var seen = [Bool](repeating: false,count: triangles.count)
        for i in triangles.indices where !seen[i] {
            var group = [i], head = 0
            seen[i] = true
            var closed = true, volume = 0.0
            while head < group.count {
                let j = group[head], t = triangles[j]
                head += 1
                let a = vertices[Int(t.x)], b = vertices[Int(t.y)], c = vertices[Int(t.z)]
                volume += simd_dot(a,simd_cross(b,c))
                for k in 0..<3 {
                    let other = Int(adjacent[j][k])
                    if other < 0 { closed = false; continue }
                    if !seen[other] { group.append(other); seen[other] = true }
                }
            }
            guard closed, volume != 0 else { continue }
            for j in group {
                let t = triangles[j]
                let a = vertices[Int(t.x)], b = vertices[Int(t.y)], c = vertices[Int(t.z)]
                let n = simd_cross(b-a,c-a)
                guard simd_length_squared(n) > 1e-30 else { continue }
                normals[t] = simd_normalize(volume > 0 ? n : -n)
                for p in [a,b,c] { incident[p, default: []].append(t) }
            }
        }
    }

    func outward(_ face: T) -> V? { normals[face] }

    private final class Patch {
        let face: ContactPrimitive
        var neighbours: [V] = []
        var planes: [(axis: V,support: Double)] = []
        init(face: ContactPrimitive) { self.face = face }
        var edges: [V] = []
    }

    private func patch(_ t: T, _ outward: V) -> Patch {
        if let found = patches[t] { return found }
        let face = ContactPrimitive(vertices[Int(t.x)], vertices[Int(t.y)], vertices[Int(t.z)])
        let patch = Patch(face: face)
        var axes = [V]()
        let support = face.range(outward).y
        var visited = Set<T>()
        for k in 0..<3 {
            for other in incident[face.frame[k]] ?? [] where visited.insert(other).inserted {
                guard let n = normals[other] else { continue }
                let q = ContactPrimitive(vertices[Int(other.x)],vertices[Int(other.y)],vertices[Int(other.z)])
                // Only a locally convex fold has a common exterior. A concave
                // neighbour must continue to resolve against its own actual face.
                guard q.range(outward).y <= support+1e-10,
                      face.range(n).y <= q.range(n).y+1e-10 else { continue }
                if !axes.contains(where: { simd_dot($0,n) > 1-1e-12 }) { axes.append(n) }
                for j in 0..<3 {
                    let p = q.frame[j]
                    if !patch.neighbours.contains(p) { patch.neighbours.append(p) }
                }
            }
        }
        for k in 0..<3 {
            let e = face.edge(k)
            let centre = (face.frame[k]+face.frame[(k+1)%3])*0.5
            if axes.contains(where: { simd_dot($0,outward) < 1-1e-12 &&
                abs(simd_dot($0,e)) < 1e-10 && simd_dot($0,centre) >= face.range($0).y-1e-10 }) {
                patch.edges.append(e)
            }
        }
        // Static candidate planes have the same orientation and adjacent
        // support tests for every triangle, every pose and every substep.
        for n in axes where simd_dot(n,outward) > -1e-10 {
            let h = face.range(n).y
            if !patch.neighbours.contains(where: { simd_dot(n,$0) > h+1e-10 }) {
                patch.planes.append((n,h))
            }
        }
        patches[t] = patch
        return patch
    }

    func normal(_ t: T, _ tri: ContactPrimitive, _ start: ContactPrimitive, _ body: DynamicsBody,
                _ incoming: V, _ inv: simd_double3x3, startMap old: simd_double3x3) -> V {
        guard let outward = normals[t] else { return incoming }
        let patch = patch(t,outward)
        let local = ContactPrimitive(inv*(tri.frame[0]-body.position),inv*(tri.frame[1]-body.position),
                                     inv*(tri.frame[2]-body.position))
        let before = ContactPrimitive(old*(start.frame[0]-body.previousPosition),
                                      old*(start.frame[1]-body.previousPosition),
                                      old*(start.frame[2]-body.previousPosition))
        var best = ContactAxis(outward,-Double.infinity)
        var incident = false
        @inline(__always)
        func test(_ n: V, fixed: Double? = nil) {
            if fixed == nil && simd_dot(n,outward) <= -1e-10 { return }
            let support = fixed ?? patch.face.range(n).y
            let gap = local.range(n).x-support
            // A plane that also separated this triangle at the start of the
            // substep takes priority over an exit through the neighbouring side.
            if incident && gap <= best.gap { return }
            let separated = before.range(n).x >= support-1e-9
            guard separated == incident ? gap > best.gap : separated else { return }
            if fixed == nil {
                for p in patch.neighbours where simd_dot(n,p) > support+1e-10 { return }
            }
            best = ContactAxis(n,gap)
            incident = separated
        }
        func both(_ axis: V) {
            guard simd_length_squared(axis) > 1e-30 else { return }
            let n = simd_normalize(axis)
            test(n)
            test(-n)
        }
        for plane in patch.planes { test(plane.axis,fixed: plane.support) }
        both(simd_cross(local.edge(0),local.edge(1)))
        for edge in patch.edges {
            for k in 0..<3 { both(simd_cross(edge,local.edge(k))) }
        }
        test(inv*incoming)
        if !incident {
            // At a re-entrant edge the two incident faces need not have
            // any common supporting plane. Never promote a plane that cuts
            // the previous membrane triangle to an exterior constraint on
            // all three nodes. Use the actual finite face's incident side.
            let axis = before.separation(from: patch.face,margin: .infinity)
            if axis.gap >= -1e-9 {
                let n = inv*incoming
                if before.range(n).x >= patch.face.range(n).y-1e-9,
                   local.range(n).x-patch.face.range(n).y >
                    local.range(axis.n).x-patch.face.range(axis.n).y {
                    return incoming
                }
                return inv.transpose*axis.n
            }
        }
        return inv.transpose*best.n
    }
}
