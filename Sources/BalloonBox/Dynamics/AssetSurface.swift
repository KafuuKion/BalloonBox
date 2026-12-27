import Foundation
import simd

/// Legacy v24 contact record kept strictly for backward Codable decoding of saved `.bbox` archives.
/// AVBD V2 uses `NegW == 0` convex-hull upsampling and never writes or applies post-display contact patches.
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

/// Legacy v24 mesh patch record kept strictly for backward Codable decoding of saved `.bbox` archives.
struct SurfaceMeshPatch: Codable, Equatable, Sendable {
    struct Sample: Codable, Equatable, Sendable {
        let index: Int
        let middle: DynamicsPoint
        var clearance: Double? = nil
    }
    let stride: Int
    let samples: [Sample]
    let creaseBounds: [SurfaceContact]

    var valid: Bool {
        stride > 0 && samples.count <= stride && samples.allSatisfy {
            $0.index >= 0 && $0.index < stride && simd_length_squared($0.middle).isFinite &&
                ($0.clearance.map { $0.isFinite && $0 >= 0 } ?? true)
        } && creaseBounds.allSatisfy(\.valid)
    }

    func scaled(by s: Double) -> Self {
        Self(stride: stride, samples: samples.map { Sample(index: $0.index, middle: s * $0.middle, clearance: $0.clearance.map { s * $0 }) },
             creaseBounds: creaseBounds.map { $0.scaled(by: s) })
    }
}

/// Strictly non-negative (`NegW == 0`) convex-combination upsampler mapping coarse AVBD simulation nodes
/// onto both walls of the rendered `PhotoMesh` (outer wall, inner wall, and preserved rolled lip bead).
///
/// Guarantees:
/// - Every weight `w >= 0` and every active row sums to `1.0` (`NegW == 0`), so display vertices
///   lie strictly inside the convex hull of the physical control cage (zero Catmull-Rom overshoot,
///   zero post-display patching passes, silky-smooth Treble eye-holes).
/// - Live physical wall thickness `h = h_0 / J` is gathered with the same non-negative weights and
///   published directly to `PhotoMesh.wallThickness` for Crystal Latex optical rendering (BX-56 / BX-61).
/// - Surface traction forces (`OpenBalloonSurfaceForce`) scatter via the exact transpose of this matrix.
struct AssetSurface: Sendable {
    private let template: PhotoMesh
    private let stride: Int
    private let starts: [Int32]
    private let indices: [Int32]
    private let weights: [Double]
    private let faces: [DynamicsTriangle]
    /// Diagnostic count of negative weights (invariant: MUST always be 0).
    let negativeWeightCount: Int

    enum Sampling {
        case subdivision(SubdivisionStencil)
        case rings(columns: Int, segments: Int, rings: Int, lip: Int, along: Int, around: Int)
    }

    init(template: PhotoMesh, stride: Int, sampling: Sampling) {
        self.template = template
        self.stride = stride
        let count = template.latexFaces!.innerWall.lowerBound
        let list = template.indices
        self.faces = (0..<count).map { i in
            let k = i * 3
            return DynamicsTriangle(Int32(list[k]), Int32(list[k + 1]), Int32(list[k + 2]))
        }

        switch sampling {
        case .subdivision(let stencil):
            // Clamp any tiny floating-point noise and renormalize rows to guarantee strict NegW == 0.
            var normWeights = stencil.weights
            var negCount = 0
            for i in 0..<stencil.vertexCount {
                let s = Int(stencil.starts[i]), e = Int(stencil.starts[i + 1])
                var sum = 0.0
                for k in s..<e {
                    if normWeights[k] < 0 {
                        negCount += 1
                        normWeights[k] = 0
                    }
                    sum += normWeights[k]
                }
                if sum > 0 && abs(sum - 1.0) > 1e-12 {
                    let inv = 1.0 / sum
                    for k in s..<e { normWeights[k] *= inv }
                }
            }
            self.starts = stencil.starts
            self.indices = stencil.indices
            self.weights = normWeights
            self.negativeWeightCount = negCount
            return

        case let .rings(columns, segments, rings, lip, along, around):
            let pole = rings * segments
            // Strictly non-negative Cubic Uniform B-Spline basis: all 4 entries >= 0, sum == 1.0!
            func bSpline(_ t: Double) -> SIMD4<Double> {
                let om = 1.0 - t
                let t2 = t * t, t3 = t2 * t
                return (1.0 / 6.0) * SIMD4(
                    om * om * om,
                    3.0 * t3 - 6.0 * t2 + 4.0,
                    -3.0 * t3 + 3.0 * t2 + 3.0 * t + 1.0,
                    t3
                )
            }
            let uSpline = (0..<along).map { bSpline(Double($0) / Double(along)) }
            let vSpline = (0..<around).map { bSpline(Double($0) / Double(around)) }

            var starts = [Int32](repeating: 0, count: stride + 1)
            var indices: [Int32] = []
            var weights: [Double] = []
            indices.reserveCapacity(stride * 12)
            weights.reserveCapacity(stride * 12)

            for i in (lip * columns)..<(stride - 1) {
                let row = i / columns - lip
                let col = i % columns
                let coarseR = row / along
                let subR = row % along
                let coarseC = col / around
                let subC = col % around

                // First ring band directly adjoining the fixed rolled lip uses linear meridian interpolation
                // so ring 0 matches the fixed lip bead with 0.0 mm seam gap; interior bands use C² B-Spline!
                let tMerid = Double(subR) / Double(along)
                let tCirc = Double(subC) / Double(around)

                var rowEntries: [(Int32, Double)] = []
                if coarseR == 0 {
                    // Exact linear stitch at lip seam (row 0 -> node 0, row 1..along -> smooth blend to ring 1)
                    let mWeights: [(Int, Double)] = [(0, 1.0 - tMerid), (min(rings, 1), tMerid)]
                    let cWeights: [(Int, Double)] = (row == 0)
                        ? [(coarseC % segments, 1.0 - tCirc), ((coarseC + 1) % segments, tCirc)]
                        : (0..<4).map { b in ((coarseC + b + segments - 1) % segments, vSpline[subC][b]) }
                    for (r, wr) in mWeights where wr > 1e-12 {
                        for (c, wc) in cWeights where wc > 1e-12 {
                            let idx = Int32(r == rings ? pole : r * segments + c)
                            rowEntries.append((idx, wr * wc))
                        }
                    }
                } else {
                    let s = uSpline[subR]
                    let t = vSpline[subC]
                    for a in 0..<4 where s[a] > 1e-12 {
                        let r = min(rings, max(0, coarseR + a - 1))
                        for b in 0..<4 where t[b] > 1e-12 {
                            let c = (coarseC + b + segments - 1) % segments
                            let idx = Int32(r == rings ? pole : r * segments + c)
                            rowEntries.append((idx, s[a] * t[b]))
                        }
                    }
                }
                // Merge duplicate indices (e.g. pole) and normalize to exact sum == 1.0
                rowEntries.sort { $0.0 < $1.0 }
                var sum = 0.0
                var merged: [(Int32, Double)] = []
                for (idx, w) in rowEntries {
                    if let last = merged.last, last.0 == idx {
                        merged[merged.count - 1].1 += w
                    } else {
                        merged.append((idx, w))
                    }
                    sum += w
                }
                let invSum = sum > 0 ? (1.0 / sum) : 1.0
                for (idx, w) in merged {
                    indices.append(idx)
                    weights.append(w * invSum)
                }
                starts[i + 1] = Int32(indices.count)
            }
            indices.append(Int32(pole))
            weights.append(1.0)
            starts[stride] = Int32(indices.count)

            self.starts = starts
            self.indices = indices
            self.weights = weights
            self.negativeWeightCount = 0
        }
    }

    private func range(_ vertex: Int) -> Range<Int> {
        guard vertex >= 0 && vertex < 2 * stride else { return 0..<0 }
        let i = vertex % stride
        return Int(starts[i])..<Int(starts[i + 1])
    }

    func node(_ vertex: Int) -> Int? {
        range(vertex).max { weights[$0] < weights[$1] }.map { Int(indices[$0]) }
    }

    func accumulate(_ vertex: Int, weight: Double, into nodes: inout [Double]) {
        for k in range(vertex) {
            let i = Int(indices[k])
            if i >= 0 && i < nodes.count {
                nodes[i] += weight * weights[k]
            }
        }
    }

    /// Evaluates the dual-wall rendered `PhotoMesh` strictly via `NegW == 0` convex combination of
    /// physical simulation positions `x` and physical wall thicknesses `thickness`.
    func mesh(_ x: [DynamicsPoint], thickness: [Double], lip: (simd_quatd, DynamicsPoint)?) -> PhotoMesh {
        var positions = template.positions
        var normals = template.normals!
        var walls = template.wallThickness!

        // Carry the rolled lip bead rigidly with the mouth ring when the balloon is free (!attached).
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
            var p = DynamicsPoint.zero
            var width = 0.0
            for k in row {
                let j = Int(indices[k])
                let w = weights[k]
                p += w * x[j]
                width += w * thickness[j]
            }
            mid[i] = p
            let h = Float(max(width, 1e-6))
            walls[i] = h
            walls[i + stride] = h
        }

        let directions = ShellOpenFit.vertexNormals(mid, faces)
        for i in 0..<stride where starts[i] != starts[i + 1] {
            let n = SIMD3<Float>(directions[i])
            let half = n * (0.5 * walls[i])
            let p = SIMD3<Float>(mid[i])
            positions[i] = p + half
            positions[i + stride] = p - half
            normals[i] = n
            normals[i + stride] = -n
        }

        return PhotoMesh(
            positions: positions,
            indices: template.indices,
            normals: normals,
            wallThickness: walls,
            latexFaces: template.latexFaces
        )
    }
}
