import Foundation
import simd

/// The local contact geometry belongs to the committed frame. A paused editor
/// may have moved or deleted the prop before this wall is restored from history.
struct SurfaceContact: Codable, Equatable, Sendable {
    let centre: DynamicsPoint
    let half: DynamicsPoint
    let rotation: SIMD4<Double>?

    var primitive: ContactPrimitive {
        if let rotation {
            return ContactPrimitive(centre: centre, rotation: simd_quatd(vector: rotation), half: half)
        }
        return ContactPrimitive(centre: centre, radius: half.x)
    }

    var valid: Bool {
        simd_length_squared(centre).isFinite && simd_length_squared(half).isFinite &&
            simd_reduce_min(half) > 0 && (rotation.map { abs(simd_length_squared($0) - 1) < 1e-6 } ?? true)
    }

    func scaled(by s: Double) -> Self {
        Self(centre: centre * s, half: half * s, rotation: rotation)
    }
}

/// Scatter the solved material nodes onto both walls of the original mesh.
/// Picking and surface loads use the transpose of the position interpolation.
struct AssetSurface: Sendable {
    private let template: PhotoMesh
    private let stride: Int
    private let starts: [Int32]
    private let indices: [Int32]
    private let weights: [Double]
    private let faces: [DynamicsTriangle]

    // OpenBalloon.ContactTopology connects a subset of rendered vertices. Its
    // chords differ from both the simulation cage and the fine display faces.
    private let contactNodes: [Int]
    private let contactFaces: [DynamicsTriangle]
    private let interpolated: [Int]

    enum Sampling {
        case subdivision(SubdivisionStencil)
        case rings(columns: Int, segments: Int, rings: Int, lip: Int, along: Int, around: Int)
    }

    init(template: PhotoMesh, stride: Int, sampling: Sampling,
         contactNodes: [Int], contactTriangles: [DynamicsTriangle]) {
        self.contactNodes = contactNodes
        var retained = [Bool](repeating: false, count: stride)
        for v in contactNodes { retained[v] = true }
        interpolated = (0..<stride).filter { !retained[$0] }
        contactFaces = contactTriangles.map { t in
            DynamicsTriangle(Int32(contactNodes[Int(t.x)]), Int32(contactNodes[Int(t.y)]), Int32(contactNodes[Int(t.z)]))
        }
        self.template = template
        self.stride = stride
        let count = template.latexFaces!.innerWall.lowerBound
        let list = template.indices
        faces = (0..<count).map { i in
            let k = i * 3
            return DynamicsTriangle(Int32(list[k]), Int32(list[k + 1]), Int32(list[k + 2]))
        }
        let columns: Int, m: Int, rings: Int, lip: Int, along: Int, around: Int
        switch sampling {
        case .subdivision(let stencil):
            starts = stencil.starts
            indices = stencil.indices
            weights = stencil.weights
            return
        case let .rings(c, segments, rows, bead, u, v):
            (columns, m, rings, lip, along, around) = (c, segments, rows, bead, u, v)
        }
        let pole = rings * m
        func spline(_ t: Double) -> SIMD4<Double> {
            let q = t * t, r = q * t
            return 0.5 * SIMD4(-r + 2 * q - t, 3 * r - 5 * q + 2, -3 * r + 4 * q + t, r - q)
        }
        let u = (0..<along).map { spline(Double($0) / Double(along)) }
        let v = (0..<around).map { spline(Double($0) / Double(around)) }
        var starts = [Int32](repeating: 0, count: stride + 1)
        var indices = [Int32](), weights = [Double]()
        for i in (lip * columns)..<(stride - 1) {
            let row = i / columns - lip, col = i % columns
            let s = u[row % along], t = v[col % around]
            for a in 0..<4 where s[a] != 0 {
                let r = min(rings, max(0, row / along + a - 1))
                for b in 0..<4 where t[b] != 0 {
                    let c = (col / around + b + m - 1) % m
                    indices.append(Int32(r == rings ? pole : r * m + c))
                    weights.append(s[a] * t[b])
                }
            }
            starts[i + 1] = Int32(indices.count)
        }
        indices.append(Int32(pole))
        weights.append(1)
        starts[stride] = Int32(indices.count)
        self.starts = starts
        self.indices = indices
        self.weights = weights
    }

    private func range(_ vertex: Int) -> Range<Int> {
        guard vertex >= 0 && vertex < 2 * stride else { return 0..<0 }
        let i = vertex % stride
        return Int(starts[i])..<Int(starts[i + 1])
    }

    func node(_ vertex: Int) -> Int? {
        range(vertex).max { weights[$0] < weights[$1] }.map { Int(indices[$0]) }
    }

    func accumulate(_ vertex: Int, weight: Double, into nodes: inout [Double], reduction: RingGrid?) {
        for k in range(vertex) {
            let i = Int(indices[k]), w = weight * weights[k]
            if let reduction { reduction.accumulate(i, weight: w, into: &nodes) }
            else { nodes[i] += w }
        }
    }

    func mesh(_ x: [DynamicsPoint], thickness: [Double], lip: (simd_quatd, DynamicsPoint)?,
              contacts: [SurfaceContact], nodes: [DynamicsPoint], triangles: [DynamicsTriangle],
              peerPlanes: [SIMD4<Double>]) -> PhotoMesh {
        var positions = template.positions, normals = template.normals!, walls = template.wallThickness!
        // The free balloon's pivot follows its bulk. The bead follows the actual
        // rim, which can turn independently when a contact bends the neck.
        if let (q, t) = lip {
            for i in positions.indices where i >= 2 * stride || starts[i % stride] == starts[i % stride + 1] {
                positions[i] = SIMD3<Float>(q.act(DynamicsPoint(positions[i])) + t)
                normals[i] = SIMD3<Float>(q.act(DynamicsPoint(normals[i])))
            }
        }
        var mid = [DynamicsPoint](repeating: .zero, count: stride)
        for i in 0..<stride {
            let row = Int(starts[i])..<Int(starts[i + 1])
            if row.isEmpty {
                mid[i] = 0.5 * (DynamicsPoint(positions[i]) + DynamicsPoint(positions[i + stride]))
                continue
            }
            var p = DynamicsPoint.zero, width = 0.0, total = 0.0
            for k in row {
                let j = Int(indices[k]), w = weights[k]
                p += w * x[j]
                // Negative spline lobes can sharpen a curve but must not invert a thin wall.
                if w > 0 { width += w * thickness[j]; total += w }
            }
            mid[i] = p
            let h = Float(width / total)
            walls[i] = h
            walls[i + stride] = h
        }
        if !contacts.isEmpty {
            fitSurface(&mid, walls: walls, contacts: contacts, nodes: nodes, triangles: triangles)
        }
        // A separating plane of the material cages also bounds the complete
        // display triangles if both skins at every vertex lie on their side.
        // Shift the shared mid-surface before computing its normals, preserving
        // thickness and the shape of the rolled bead.
        if !peerPlanes.isEmpty {
            for _ in 0..<(peerPlanes.count == 1 ? 1 : 4) {
                var changed = false
                for plane in peerPlanes {
                    let n = DynamicsPoint(plane.x, plane.y, plane.z)
                    for i in 0..<stride where starts[i] != starts[i + 1] {
                        // The displayed point is rounded to Float twice, first
                        // at the midpoint and again when offset by half a wall.
                        let rounding = 2 * Double(Float(simd_reduce_max(simd_abs(mid[i]))).ulp)
                        let d = simd_dot(mid[i], n) + plane.w - 0.5 * Double(walls[i]) - rounding
                        if d < -1e-12 {
                            mid[i] -= d * n
                            changed = true
                        }
                    }
                }
                if !changed { break }
            }
        }
        let directions = ShellOpenFit.vertexNormals(mid, faces)
        for i in 0..<stride where starts[i] != starts[i + 1] {
            let n = SIMD3<Float>(directions[i])
            let p = SIMD3<Float>(mid[i]), half = n * (0.5 * walls[i])
            positions[i] = p + half
            positions[i + stride] = p - half
            normals[i] = n
            normals[i + stride] = -n
        }
        return PhotoMesh(positions: positions, indices: template.indices, normals: normals,
                         wallThickness: walls, latexFaces: template.latexFaces)
    }

    /// Work on the shared mid-surface before deriving normals. A support plane
    /// per triangle excludes the whole facet, even when a corner of a small
    /// box passes between samples. Reserving half the material thickness at
    /// each vertex covers either skin for any subsequently computed normal.
    private func fitSurface(_ mid: inout [DynamicsPoint], walls: [Float], contacts: [SurfaceContact],
                            nodes: [DynamicsPoint], triangles: [DynamicsTriangle]) {
        let bodies = contacts.map(\.primitive)
        let bounds = bodies.map(\.bounds)
        var overlap = [Double?](repeating: nil, count: bodies.count)
        let halfWidth = 0.5 * Double(walls.prefix(stride).max() ?? 0)
        func project(_ list: [DynamicsTriangle], _ index: Int, _ points: inout [DynamicsPoint]) -> Bool {
            let body = bodies[index], region = bounds[index]
            var changed = false
            for t in list {
                let i = Int(t.x), j = Int(t.y), k = Int(t.z)
                let a = points[i], b = points[j], c = points[k]
                guard ContactBounds(a,b,c).touches(region,halfWidth) else { continue }
                let h = 0.5 * DynamicsPoint(Double(walls[i]), Double(walls[j]), Double(walls[k]))
                let margin = simd_reduce_max(h)
                let plane = ContactPrimitive(a,b,c).separation(from: body, margin: margin)
                guard plane.gap < margin else { continue }
                // Preserve any ongoing physical overlap after an edited pose.
                // Correct only the extra depth introduced by interpolation.
                if overlap[index] == nil {
                    var depth = 0.0
                    for f in triangles {
                        let u = nodes[Int(f.x)], v = nodes[Int(f.y)], w = nodes[Int(f.z)]
                        guard ContactBounds(u,v,w).touches(region,0) else { continue }
                        depth = max(depth, -ContactPrimitive(u,v,w).separation(from: body, margin: 0).gap)
                    }
                    overlap[index] = depth
                }
                let support = body.range(plane.n).y - (overlap[index] ?? 0)
                for corner in 0..<3 {
                    let vertex = Int(t[corner])
                    guard starts[vertex] != starts[vertex + 1] else { continue }
                    let distance = support + h[corner] - simd_dot(points[vertex], plane.n)
                    if distance > 1e-9 {
                        points[vertex] += distance * plane.n
                        changed = true
                    }
                }
            }
            return changed
        }

        // Carry corrections at the retained samples through the same spline
        // as the material so a single box edge does not form a row of spikes.
        let original = contactNodes.map { mid[$0] }
        var moved = false
        for i in bodies.indices {
            if project(contactFaces, i, &mid) { moved = true }
        }
        if moved {
            let delta = contactNodes.indices.map { mid[contactNodes[$0]] - original[$0] }
            for i in interpolated {
                var shift = DynamicsPoint.zero
                for k in Int(starts[i])..<Int(starts[i + 1]) {
                    shift += weights[k] * delta[Int(indices[k])]
                }
                mid[i] += shift
            }
        }

        // Adjacent display and collision triangles share vertices. Revisit
        // the local contact patch until the edges agree to Float precision.
        let local = bounds.map { region in
            faces.filter { t in
                ContactBounds(mid[Int(t.x)], mid[Int(t.y)], mid[Int(t.z)]).touches(region, halfWidth)
            }
        }
        for _ in 0..<16 {
            var changed = false
            for i in bodies.indices {
                if project(local[i], i, &mid) { changed = true }
                if project(contactFaces, i, &mid) { changed = true }
            }
            if !changed { break }
        }
    }
}
