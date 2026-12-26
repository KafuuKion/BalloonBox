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

    init(vertices: [DynamicsPoint], triangles: [DynamicsTriangle]) {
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
