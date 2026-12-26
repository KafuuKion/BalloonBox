import simd

/// Static local-space triangle hierarchy. Updating a rigid pose only changes the query
/// transform. A preorder escape index skips entire disjoint branches without a stack.
final class ContactMesh {
    private struct Node {
        var bounds: ContactBounds
        var escape: Int
        var face: DynamicsTriangle?
    }
    private var nodes: [Node] = []

    private let solid: SolidFeatures

    func normal(_ t: DynamicsTriangle, _ tri: ContactPrimitive, _ start: ContactPrimitive, _ body: DynamicsBody,
                _ incoming: DynamicsPoint) -> DynamicsPoint {
        solid.normal(t,tri,start,body,incoming)
    }

    init(vertices: [DynamicsPoint], triangles: [DynamicsTriangle]) {
        solid = SolidFeatures(vertices,triangles)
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

    func visit(_ query: ContactBounds, margin: Double, body: DynamicsBody,
               _ visit: (DynamicsTriangle) -> Void) {
        let span = (query.high-query.low)*0.5
        let centre = (query.high+query.low)*0.5
        func transformed(_ p: DynamicsPoint, _ q: simd_quatd) -> ContactBounds {
            let r = simd_double3x3(q).transpose
            let h = simd_abs(r[0])*span.x+simd_abs(r[1])*span.y+simd_abs(r[2])*span.z
            let c = r*(centre-p)
            return ContactBounds(low: c-h,high: c+h)
        }
        let local = transformed(body.position,body.rotation)
            .union(transformed(body.previousPosition,body.previousRotation))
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

    private struct Patch {
        let face: ContactPrimitive
        var neighbours: [V] = []
        var axes: [V] = []
        var edges: [V] = []
    }

    private func patch(_ t: T, _ outward: V) -> Patch {
        if let found = patches[t] { return found }
        let face = ContactPrimitive(vertices[Int(t.x)], vertices[Int(t.y)], vertices[Int(t.z)])
        var patch = Patch(face: face)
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
                if !patch.axes.contains(where: { simd_dot($0,n) > 1-1e-12 }) { patch.axes.append(n) }
                for j in 0..<3 {
                    let p = q.frame[j]
                    if !patch.neighbours.contains(p) { patch.neighbours.append(p) }
                }
            }
        }
        for k in 0..<3 {
            let e = face.edge(k)
            let centre = (face.frame[k]+face.frame[(k+1)%3])*0.5
            if patch.axes.contains(where: { simd_dot($0,outward) < 1-1e-12 &&
                abs(simd_dot($0,e)) < 1e-10 && simd_dot($0,centre) >= face.range($0).y-1e-10 }) {
                patch.edges.append(e)
            }
        }
        patches[t] = patch
        return patch
    }

    func normal(_ t: T, _ tri: ContactPrimitive, _ start: ContactPrimitive, _ body: DynamicsBody, _ incoming: V) -> V {
        guard let outward = normals[t] else { return incoming }
        let patch = patch(t,outward)
        let r = simd_double3x3(body.rotation), inv = r.transpose
        let local = ContactPrimitive(inv*(tri.frame[0]-body.position),inv*(tri.frame[1]-body.position),
                                     inv*(tri.frame[2]-body.position))
        let old = simd_double3x3(body.previousRotation).transpose
        let before = ContactPrimitive(old*(start.frame[0]-body.previousPosition),
                                      old*(start.frame[1]-body.previousPosition),
                                      old*(start.frame[2]-body.previousPosition))
        var best = ContactAxis(outward,-Double.infinity)
        var incident = false
        func test(_ n: V) {
            let support = patch.face.range(n).y
            let gap = local.range(n).x-support
            // A plane that also separated this triangle at the start of the
            // substep takes priority over an exit through the neighbouring side.
            let separated = before.range(n).x >= support-1e-9
            guard (separated == incident ? gap > best.gap : separated),
                  simd_dot(n,outward) > -1e-10 else { return }
            for p in patch.neighbours where simd_dot(n,p) > support+1e-10 { return }
            best = ContactAxis(n,gap)
            incident = separated
        }
        func both(_ axis: V) {
            guard simd_length_squared(axis) > 1e-30 else { return }
            let n = simd_normalize(axis)
            test(n)
            test(-n)
        }
        for n in patch.axes { test(n) }
        both(simd_cross(local.edge(0),local.edge(1)))
        for edge in patch.edges {
            for k in 0..<3 { both(simd_cross(edge,local.edge(k))) }
        }
        test(inv*incoming)
        return r*best.n
    }
}
