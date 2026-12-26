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

    init(template: PhotoMesh, stride: Int, stencil: SubdivisionStencil?, model: OpenBalloon.Model) {
        self.template = template
        self.stride = stride
        let count = template.latexFaces!.innerWall.lowerBound
        let list = template.indices
        faces = (0..<count).map { i in
            let k = i * 3
            return DynamicsTriangle(Int32(list[k]), Int32(list[k + 1]), Int32(list[k + 2]))
        }
        if let stencil {
            starts = stencil.starts
            indices = stencil.indices
            weights = stencil.weights
            return
        }
        guard case .round(let round) = model else { preconditionFailure("Missing OPEN subdivision") }
        let columns = round.columnCount, m = round.dentSegments
        let along = RoundOpenInflation.ringSubdivision, around = RoundOpenInflation.dentColumnStride
        let rings = round.membrane.nodeCount - 1, pole = rings * m
        func spline(_ t: Double) -> SIMD4<Double> {
            let q = t * t, r = q * t
            return 0.5 * SIMD4(-r + 2 * q - t, 3 * r - 5 * q + 2, -3 * r + 4 * q + t, r - q)
        }
        let u = (0..<along).map { spline(Double($0) / Double(along)) }
        let v = (0..<around).map { spline(Double($0) / Double(around)) }
        var starts = [Int32](repeating: 0, count: stride + 1)
        var indices = [Int32](), weights = [Double]()
        for i in (round.lipRingCount * columns)..<(stride - 1) {
            let row = i / columns - round.lipRingCount, col = i % columns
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

    func accumulate(_ vertex: Int, weight: Double, into nodes: inout [Double], reduction: ReducedRound?) {
        for k in range(vertex) {
            let i = Int(indices[k]), w = weight * weights[k]
            if let reduction { reduction.accumulate(i, weight: w, into: &nodes) }
            else { nodes[i] += w }
        }
    }

    func mesh(_ x: [DynamicsPoint], thickness: [Double], lip: (simd_quatd, DynamicsPoint)?,
              contacts: [SurfaceContact], nodes: [DynamicsPoint], triangles: [DynamicsTriangle]) -> PhotoMesh {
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
        for contact in contacts {
            let body = contact.primitive, bounds = body.bounds
            // Only query the physical triangles if a displayed point actually touches.
            // Keep any existing physical overlap, including a partially resolved edit.
            var unresolved: Double?
            for i in 0..<stride {
                let p = mid[i], h = 0.5 * Double(walls[i])
                guard simd_reduce_max(simd_max(bounds.low - p, p - bounds.high)) < h,
                      starts[i] != starts[i + 1] else { continue }
                let gap = body.pointGap(p)
                guard gap.gap < h else { continue }
                if unresolved == nil {
                    var depth = 0.0
                    for t in triangles {
                        let a = nodes[Int(t.x)], b = nodes[Int(t.y)], c = nodes[Int(t.z)]
                        guard ContactBounds(a,b,c).touches(bounds, 0) else { continue }
                        let axis = ContactPrimitive(a,b,c).separation(from: body, margin: 0)
                        depth = max(depth, -axis.gap)
                    }
                    unresolved = depth
                }
                mid[i] += max(0, h - gap.gap - unresolved!) * gap.n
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
}
