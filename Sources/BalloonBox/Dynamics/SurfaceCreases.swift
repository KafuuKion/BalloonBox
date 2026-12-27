import simd

/// Find sharp folds of the supplied fully expanded surface in material space.
/// Cache only that neighbourhood. A prop's sharp corners must not seed a new patch.
struct SurfaceCreases: Sendable {
    typealias V = SIMD3<Double>
    typealias F = SIMD3<Float>
    typealias Edge = SIMD4<Int>
    private let wall: Int
    private let vertices: [Int]
    private let neighbours: [[Int]]
    private let fade: [Float]
    private let hinges: [Edge]
    private let movable: [Bool]
    private let core: Int
    private let normalAir: Double
    private let detailFade: [Double]
    private let patchCount: Int
    private var relief: CreaseRelief?
    var needsRelief: Bool { !detailFade.isEmpty }

    init(_ maxMesh: PhotoMesh, retained: [Int], normalAir: Double) {
        self.normalAir = normalAir
        let roles = maxMesh.latexFaces!, indices = maxMesh.indices, points = maxMesh.positions
        let end = roles.innerWall.lowerBound
        let count = Int(indices.prefix(3 * end).max()!) + 1
        wall = count
        var locked = [Bool](repeating: false, count: count)
        for band in roles.rolledLip {
            for k in (3 * band.lowerBound)..<(3 * band.upperBound) {
                let i = Int(indices[k])
                if i < count { locked[i] = true }
            }
        }
        var opposite = [UInt64: Int](), edges = [Edge]()
        var depth = [Int](repeating: .max, count: count)
        for t in 0..<end where roles.role(at: t) == .body {
            for c in 0..<3 {
                let i = Int(indices[3*t+c]), j = Int(indices[3*t+(c+1)%3]), k = Int(indices[3*t+(c+2)%3])
                let key = UInt64(min(i,j)) << 32 | UInt64(max(i,j))
                guard let l = opposite.removeValue(forKey: key) else { opposite[key] = k; continue }
                let edge = Edge(i,j,k,l)
                edges.append(edge)
                let u = points[j] - points[i]
                let a = simd_cross(u, points[k] - points[i]), b = simd_cross(points[l] - points[i], u)
                if simd_dot(a,b) < 0.5 * simd_length(a) * simd_length(b) {
                    for d in 0..<4 { depth[edge[d]] = 0 }
                }
            }
        }
        for (key, _) in opposite {
            locked[Int(key >> 32)] = true
            locked[Int(key & 0xffff_ffff)] = true
        }
        // Spread the shading correction across the neighbouring material, with
        // a smooth falloff. The geometric correction stays inside this halo.
        let radius = 18
        if depth.contains(0) {
            for step in 1...radius {
                for e in edges {
                    if depth[e.x] == step-1 { depth[e.y] = min(depth[e.y],step) }
                    if depth[e.y] == step-1 { depth[e.x] = min(depth[e.x],step) }
                }
            }
        }
        let selected = depth.indices.filter { depth[$0] <= radius }.sorted {
            depth[$0] == depth[$1] ? $0 < $1 : depth[$0] < depth[$1]
        }
        vertices = selected
        // Include two fixed rings outside the adjustable patch. Do not
        // bind across the rolled lip or any other open boundary.
        let patch = selected.prefix { depth[$0] <= 8 }
        patchCount = patch.count
        let detail = patch.prefix { depth[$0] < 7 }
        detailFade = patch.contains(where: { locked[$0] }) ? [] : detail.map {
            let t = min(1,Double(7-depth[$0])/5.25)
            return t*t*(3-2*t)
        }
        for i in retained { locked[i] = true }
        let active = selected.prefix { depth[$0] <= 2 }.count
        core = active
        movable = selected.prefix(active).map { depth[$0] == 0 && !locked[$0] }
        fade = selected.map {
            let t = min(1, Float(radius - depth[$0]) / Float(radius / 2))
            return t * t * (3 - 2 * t)
        }
        var local = [Int](repeating: -1, count: count)
        for (i, v) in selected.enumerated() { local[v] = i }
        var rows = [[Int]](repeating: [], count: selected.count)
        var folds = [Edge]()
        for e in edges {
            let a = local[e.x], b = local[e.y]
            if a >= 0 && b >= 0 {
                rows[a].append(b)
                rows[b].append(a)
            }
            if depth[e.x] == 0 || depth[e.y] == 0 || depth[e.z] == 0 || depth[e.w] == 0 {
                let h = Edge(a,b,local[e.z],local[e.w])
                if (0..<4).allSatisfy({ h[$0] >= 0 && h[$0] < active }) { folds.append(h) }
            }
        }
        neighbours = rows
        hinges = folds
    }

    /// Use one normal field for both optical interfaces. Leave the geometric
    /// normals used for wall offsets, contact and the original asset intact.
    func shade(_ normals: inout [F], weight: Float) {
        guard weight > 0, !vertices.isEmpty else { return }
        // Symmetric Gauss-Seidel diffusion reaches across the neighbourhood
        // with fewer sweeps. Reverse the order after each pass so neither
        // end of a fold consistently receives the older directions.
        var n = vertices.map { normals[$0] }
        func smooth(_ i: Int, _ field: inout [F]) {
            let centre = field[i]
            var sum = centre * 0.5
            for j in neighbours[i] {
                let normal = field[j]
                let cosine = max(0,simd_dot(centre,normal))
                sum += (cosine*cosine) * normal
            }
            if simd_length_squared(sum) > 0 { field[i] = simd_normalize(sum) }
        }
        for _ in 0..<5 {
            for i in n.indices { smooth(i,&n) }
            for i in n.indices.reversed() { smooth(i,&n) }
        }
        for (i,v) in vertices.enumerated() where fade[i] > 0 {
            let base = normals[v]
            // Fade out across near-opposing normals instead of switching
            // sides as a sharp crease changes angle during inflation.
            let facing = min(1, 2 * simd_dot(base,n[i]))
            guard facing > 0 else { continue }
            let direction = simd_normalize(base + (weight * fade[i] * facing) * (n[i] - base))
            normals[v] = direction
            normals[v+wall] = -direction
        }
    }

    func weight(air: Double) -> Float {
        let t = Float(min(1,max(0,air / normalAir - 1)))
        return t * t * (3 - 2 * t)
    }

    /// After projection, keep the entire patch clear of support planes and
    /// obstacles. Every affected triangle has all its corners in this box.
    func finish(_ positions: inout [F], normals: inout [F], air: Double, scale: Double,
                contacts: [SurfaceContact], planes: [SIMD4<Double>]) {
        var amount = weight(air: air)
        guard amount > 0, core > 0 else { return }
        var clearance = Double.infinity
        if !contacts.isEmpty || !planes.isEmpty {
            var low = V(repeating: .infinity), high = -low
            for v in vertices {
                let a = V(positions[v]), b = V(positions[v+wall])
                low = simd_min(low,simd_min(a,b))
                high = simd_max(high,simd_max(a,b))
            }
            var gap = Double.infinity
            for contact in contacts {
                let bounds = contact.primitive.bounds
                gap = min(gap, simd_reduce_max(simd_max(low-bounds.high,bounds.low-high)))
            }
            for plane in planes {
                let n = V(plane.x,plane.y,plane.z)
                gap = min(gap,simd_reduce_add(simd_min(low*n,high*n)) + plane.w)
            }
            amount *= Float(min(1,max(0,gap / (0.005 * scale))))
            // Retain the ordinary contact result throughout its clearance band.
            clearance = gap - 0.005 * scale
            guard amount > 0 else { return }
        }

        let original = vertices.prefix(core).map { V(positions[$0]) }
        let x = relaxed(original,scale:scale)
        for i in x.indices where movable[i] && x[i] != original[i] {
            let v = vertices[i], move = amount * F(x[i] - original[i])
            positions[v] += move
            positions[v+wall] += move
        }
        relief?.apply(&positions,&normals,vertices:vertices.prefix(patchCount),wall:wall,
                      scale:scale,weight:amount,air:air,normalAir:normalAir,clearance:clearance)
        shade(&normals, weight: amount)
    }

    mutating func bindRelief(_ mesh: PhotoMesh, faces: [DynamicsTriangle], peak: Double,
                             predicted: (Int) -> V) {
        guard needsRelief, peak > normalAir else { return }
        let patch = vertices.prefix(patchCount)
        var local = [Int](repeating: -1, count:wall)
        for (i,v) in patch.enumerated() { local[v] = i }
        var triangles = [SIMD3<Int>]()
        for t in faces {
            let f = SIMD3(local[Int(t.x)],local[Int(t.y)],local[Int(t.z)])
            if simd_reduce_min(f) >= 0 { triangles.append(f) }
        }
        var x = patch.map(predicted)
        let coreShape = relaxed(Array(x.prefix(core)),scale:1)
        for i in coreShape.indices { x[i] = coreShape[i] }
        let target = patch.map { 0.5*(V(mesh.positions[$0])+V(mesh.positions[$0+wall])) }
        relief = CreaseRelief(predicted:x,target:target,faces:triangles,
                              fade:detailFade,core:core,peak:peak)
    }

    private func relaxed(_ original: [V], scale: Double) -> [V] {
        // Relax only the excess dihedral angle, using its gradient at the
        // four vertices of the hinge. Jacobi updates avoid order bias.
        var x = original
        var delta = [V](repeating: .zero, count: core)
        var mass = [Double](repeating: 0, count: core)
        for _ in 0..<8 {
            var changed = false
            for h in hinges {
                let u = x[h.y] - x[h.x], p = x[h.z] - x[h.x], q = x[h.w] - x[h.x]
                let up = simd_cross(u,p), qu = simd_cross(q,u)
                let aa = simd_length_squared(up), bb = simd_length_squared(qu)
                let d = simd_dot(up,qu)
                guard aa > 0, bb > 0, d < 0.5 * sqrt(aa * bb) else { continue }
                let length = simd_length(u)
                let gp = up * (length / aa), gq = qu * (length / bb)
                let b = -(simd_dot(u,p)*gp + simd_dot(u,q)*gq) / (length*length)
                let gradients = [-b - gp - gq, b, gp, gq]
                var den = 0.0
                for j in 0..<4 where movable[h[j]] { den += simd_length_squared(gradients[j]) }
                guard den > 0 else { continue }
                let error = acos(max(-1,d / sqrt(aa * bb))) - Double.pi / 3
                let step = (simd_dot(gp,q) < 0 ? error : -error) / den
                for j in 0..<4 where movable[h[j]] {
                    delta[h[j]] += step * gradients[j]
                    mass[h[j]] += simd_length_squared(gradients[j]) / den
                }
                changed = true
            }
            if !changed { break }
            for i in x.indices where mass[i] > 0 {
                let move = x[i] - original[i] + 0.25 * delta[i] / max(1,mass[i])
                let limit = 0.00018 * scale
                x[i] = original[i] + move * (limit / max(limit,simd_length(move)))
                delta[i] = .zero
                mass[i] = 0
            }
        }
        return x
    }
}
