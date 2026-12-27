import Foundation
import simd

/// Legacy v24 contact record kept strictly for backward Codable decoding of saved `.bbox` archives.
/// AVBD V2 uses `NegW == 0` convex-hull upsampling and never writes or applies post-display contact patches.
struct SurfaceContact: Codable, Equatable, Sendable {
    let centre: DynamicsPoint
    let half: DynamicsPoint
    let rotation: SIMD4<Double>?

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
    private let vertFaceStarts: [Int32]
    private let vertFaceIndices: [Int32]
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
        // Build per-vertex incident face CSR once for lock-free 8-core exact vertex normal computation.
        var vfCounts = [Int32](repeating: 0, count: stride)
        for f in self.faces {
            let a = Int(f.x), b = Int(f.y), c = Int(f.z)
            if a < stride { vfCounts[a] += 1 }
            if b < stride { vfCounts[b] += 1 }
            if c < stride { vfCounts[c] += 1 }
        }
        var vfStarts = [Int32](repeating: 0, count: stride + 1)
        var vfSum: Int32 = 0
        for i in 0..<stride {
            vfStarts[i] = vfSum
            vfSum += vfCounts[i]
            vfCounts[i] = vfStarts[i]
        }
        vfStarts[stride] = vfSum
        var vfIndices = [Int32](repeating: 0, count: Int(vfSum))
        for (fi, f) in self.faces.enumerated() {
            let f32 = Int32(fi)
            let a = Int(f.x), b = Int(f.y), c = Int(f.z)
            if a < stride { let p = Int(vfCounts[a]); vfCounts[a] += 1; vfIndices[p] = f32 }
            if b < stride { let p = Int(vfCounts[b]); vfCounts[b] += 1; vfIndices[p] = f32 }
            if c < stride { let p = Int(vfCounts[c]); vfCounts[c] += 1; vfIndices[p] = f32 }
        }
        self.vertFaceStarts = vfStarts
        self.vertFaceIndices = vfIndices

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

    private struct MutPtr<T>: @unchecked Sendable {
        let base: UnsafeMutablePointer<T>
    }
    private struct ConstPtr<T>: @unchecked Sendable {
        let base: UnsafePointer<T>
    }

    /// Evaluates the dual-wall rendered `PhotoMesh` strictly via `NegW == 0` convex combination of
    /// physical simulation positions `x` and physical wall thicknesses `thickness` (8-core parallel).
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

        let nStride = stride
        let nFaces = faces.count
        var mid = [DynamicsPoint](repeating: .zero, count: nStride)
        var faceNormals = [DynamicsPoint](repeating: .zero, count: nFaces)
        let chunks = 8

        // Pass 1 (parallel): NegW == 0 convex-combination upsampling of mid-surface & physical wall thickness
        mid.withUnsafeMutableBufferPointer { midBuf in
            walls.withUnsafeMutableBufferPointer { wallBuf in
                positions.withUnsafeBufferPointer { posBuf in
                    starts.withUnsafeBufferPointer { stBuf in
                        indices.withUnsafeBufferPointer { idxBuf in
                            weights.withUnsafeBufferPointer { wBuf in
                                x.withUnsafeBufferPointer { xBuf in
                                    thickness.withUnsafeBufferPointer { thBuf in
                                        let mP = MutPtr(base: midBuf.baseAddress!)
                                        let waP = MutPtr(base: wallBuf.baseAddress!)
                                        let pP = ConstPtr(base: posBuf.baseAddress!)
                                        let stP = ConstPtr(base: stBuf.baseAddress!)
                                        let idP = ConstPtr(base: idxBuf.baseAddress!)
                                        let wtP = ConstPtr(base: wBuf.baseAddress!)
                                        let xP = ConstPtr(base: xBuf.baseAddress!)
                                        let thP = ConstPtr(base: thBuf.baseAddress!)
                                        let per = (nStride + chunks - 1) / chunks
                                        DiagnosticParallel.perform(iterations: chunks) { ci in
                                            let lo = ci * per
                                            let hi = Swift.min(nStride, lo + per)
                                            guard lo < hi else { return }
                                            for i in lo..<hi {
                                                let s = Int(stP.base[i]), e = Int(stP.base[i + 1])
                                                if s == e {
                                                    mP.base[i] = 0.5 * (DynamicsPoint(pP.base[i]) + DynamicsPoint(pP.base[i + nStride]))
                                                    continue
                                                }
                                                var p = DynamicsPoint.zero
                                                var width = 0.0
                                                for k in s..<e {
                                                    let j = Int(idP.base[k])
                                                    let w = wtP.base[k]
                                                    p += w * xP.base[j]
                                                    width += w * thP.base[j]
                                                }
                                                mP.base[i] = p
                                                let h = Float(max(width, 1e-6))
                                                waP.base[i] = h
                                                waP.base[i + nStride] = h
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Pass 2 (parallel): exact area-weighted face normals
        faceNormals.withUnsafeMutableBufferPointer { fnBuf in
            mid.withUnsafeBufferPointer { midBuf in
                faces.withUnsafeBufferPointer { fBuf in
                    let fnP = MutPtr(base: fnBuf.baseAddress!)
                    let mP = ConstPtr(base: midBuf.baseAddress!)
                    let fP = ConstPtr(base: fBuf.baseAddress!)
                    let per = (nFaces + chunks - 1) / chunks
                    DiagnosticParallel.perform(iterations: chunks) { ci in
                        let lo = ci * per
                        let hi = Swift.min(nFaces, lo + per)
                        guard lo < hi else { return }
                        for fi in lo..<hi {
                            let f = fP.base[fi]
                            let a = mP.base[Int(f.x)]
                            fnP.base[fi] = simd_cross(mP.base[Int(f.y)] - a, mP.base[Int(f.z)] - a)
                        }
                    }
                }
            }
        }

        // Pass 3 (parallel): gather exact vertex normals from CSR & write dual-wall positions/normals
        positions.withUnsafeMutableBufferPointer { posBuf in
            normals.withUnsafeMutableBufferPointer { normBuf in
                walls.withUnsafeBufferPointer { wallBuf in
                    mid.withUnsafeBufferPointer { midBuf in
                        starts.withUnsafeBufferPointer { stBuf in
                            vertFaceStarts.withUnsafeBufferPointer { vfsBuf in
                                vertFaceIndices.withUnsafeBufferPointer { vfiBuf in
                                    faceNormals.withUnsafeBufferPointer { fnBuf in
                                        let posP = MutPtr(base: posBuf.baseAddress!)
                                        let normP = MutPtr(base: normBuf.baseAddress!)
                                        let waP = ConstPtr(base: wallBuf.baseAddress!)
                                        let mP = ConstPtr(base: midBuf.baseAddress!)
                                        let stP = ConstPtr(base: stBuf.baseAddress!)
                                        let vfsP = ConstPtr(base: vfsBuf.baseAddress!)
                                        let vfiP = ConstPtr(base: vfiBuf.baseAddress!)
                                        let fnP = ConstPtr(base: fnBuf.baseAddress!)
                                        let per = (nStride + chunks - 1) / chunks
                                        DiagnosticParallel.perform(iterations: chunks) { ci in
                                            let lo = ci * per
                                            let hi = Swift.min(nStride, lo + per)
                                            guard lo < hi else { return }
                                            for i in lo..<hi {
                                                if stP.base[i] == stP.base[i + 1] { continue }
                                                let s = Int(vfsP.base[i]), e = Int(vfsP.base[i + 1])
                                                var acc = DynamicsPoint.zero
                                                for k in s..<e {
                                                    acc += fnP.base[Int(vfiP.base[k])]
                                                }
                                                let len = simd_length(acc)
                                                let n = len > 1e-18 ? SIMD3<Float>(acc / len) : SIMD3<Float>(0, 1, 0)
                                                let half = n * (0.5 * waP.base[i])
                                                let p = SIMD3<Float>(mP.base[i])
                                                posP.base[i] = p + half
                                                posP.base[i + nStride] = p - half
                                                normP.base[i] = n
                                                normP.base[i + nStride] = -n
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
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
