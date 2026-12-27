import BalloonAVBD
import Foundation
import simd

/// Immutable material coordinates, AVBD V2 physical asset contract, and `NegW == 0` display surface
/// of one placed OPEN balloon (Round v11, Donut D20 v5, Treble, or any future family — zero special cases).
struct AssetShell: Sendable {
    typealias V = DynamicsPoint

    let id: UUID
    let position: V
    let rotation: simd_quatd
    let scale3: Double
    let rest: [V]
    let triangles: [DynamicsTriangle]
    let mouth: [Int32]
    let avbdAsset: BalloonShellAssetV2
    private let surface: AssetSurface
    private let displayNodes: [Int]
    private let wallStride: Int
    private let equilibriumOracle: @Sendable (Double) -> [V]?
    /// Reference mid-surface equilibrium keys (D, P, N, MAX) in object-local coordinates,
    /// used ONLY as an instant warm-start initial pose when spawning a balloon already at N or MAX.
    private let warmKeys: [(air: Double, positions: [V])]

    var surfaceCount: Int { wallStride }
    var nodeCount: Int { rest.count }

    init?(_ balloon: OpenBalloon, object: SceneObject) {
        let pose = MembranePose(object)
        self.init(balloon, id: object.id, position: pose.origin, rotation: pose.rotation)
    }

    init?(_ balloon: OpenBalloon, id: UUID, position: V = .zero,
          rotation: simd_quatd = simd_quatd(real: 1, imag: .zero)) {
        self.id = id
        self.position = position
        self.rotation = rotation
        let scale = balloon.lengthScale
        let cube = balloon.volumeScale
        self.scale3 = cube

        let mouthOrigin = position + rotation.act(V(balloon.mouth))
        func local(_ p: V) -> V { mouthOrigin + rotation.act(scale * p) }

        guard let source = balloon.materialInput() else { return nil }
        let shell = source.shell
        let wall = source.thickness
        let vertices = source.vertices
        let offset = source.stride

        let keys: [(air: Double, positions: [V])] = source.keys.map { pose, mesh in
            let pts = vertices.map { i -> V in
                local((V(mesh.positions[i]) + V(mesh.positions[i + offset])) * 0.5)
            }
            return (cube * pose.freeAir, pts)
        }
        guard let boundary = Self.boundary(shell.triangles),
              keys.count == 4,
              vertices.count == shell.rest.count,
              Set(boundary.map { Int($0) }) == Set(shell.fixed.indices.filter { shell.fixed[$0] }) else {
            return nil
        }

        let normals = source.outerRest ? ShellOpenFit.vertexNormals(shell.rest, shell.triangles) : nil
        let base: [V] = shell.rest.indices.map { i in
            let q = shell.rest[i] - (normals?[i] ?? .zero) * (0.5 * wall)
            return local([q.x, q.z, -q.y])
        }

        let restH = max(wall * scale, 1e-5)
        let nVerts = base.count
        let nTris = shell.triangles.count

        // Convert fitted InflationShell stiffness (mu * h0 in N/m) directly into true shear modulus mu (Pa).
        // `shell.stiffness[fi]` is already fitted per-triangle by RoundOpenInflation / ShellOpenFit to match
        // the approved Normal & MAX shapes across all 7 families (do NOT double-stiffen saddles!).
        var triMu = [Double](repeating: 3.5e5, count: nTris)
        for fi in 0..<nTris {
            let kScaled = shell.stiffness[fi] * scale // (mu * h0) * scale = mu * restH
            let mu = kScaled / restH
            triMu[fi] = max(5.0e4, min(5.0e6, mu))
        }

        var lipPin = [Float](repeating: 0.0, count: nVerts)
        for idx in boundary { lipPin[Int(idx)] = 1.0 }

        let restThickness = [Double](repeating: restH, count: nVerts)
        let sortedKeys = keys.sorted { $0.air < $1.air }
        let deflatedKey = sortedKeys[0]
        let puffedKey = sortedKeys[1]
        let normalKey = sortedKeys[2]
        let maxKey = sortedKeys[3]

        let gentJm = max(shell.limit, 60.0)
        self.avbdAsset = BalloonShellAssetV2(
            name: balloon.displayName,
            restPositions: base,
            triangles: shell.triangles,
            lipRing: boundary,
            lipPinWeight: lipPin,
            restThickness: restThickness,
            triangleShearModulus: triMu,
            gentJm: gentJm,
            gentAlphaTail: 0.90,
            bendingModulus: 3.0e4,
            density: 940.0,
            deflatedPositions: deflatedKey.positions,
            deflatedAir: deflatedKey.air,
            puffedAir: puffedKey.air,
            normalAir: normalKey.air,
            maxAir: maxKey.air,
            subdivisionLevels: 0,
            applyLoopLimit: false
        )

        self.rest = base
        self.triangles = shell.triangles
        self.mouth = boundary
        self.warmKeys = sortedKeys
        self.displayNodes = vertices
        self.wallStride = offset
        self.equilibriumOracle = { [weak balloon] gasStd in
            balloon?.equilibriumMidSurfaceNodes(air: gasStd / cube, vertices: vertices, stride: offset)
        }
        self.surface = AssetSurface(template: source.template, stride: offset, sampling: source.sampling)
    }

    private static func boundary(_ faces: [DynamicsTriangle]) -> [Int32]? {
        var edges = Set<SIMD2<Int32>>()
        for face in faces {
            for k in 0..<3 {
                let a = face[k], b = face[(k + 1) % 3]
                if edges.remove([b, a]) == nil { edges.insert([a, b]) }
            }
        }
        guard let first = edges.map({ $0.x }).min() else { return nil }
        var result = [first]
        while let edge = edges.first(where: { $0.x == result.last }) {
            edges.remove(edge)
            if edge.y == first { return edges.isEmpty ? result : nil }
            result.append(edge.y)
        }
        return nil
    }

    /// Universal differential-geometry saddle reinforcement (zero family-specific branches, BX-43):
    /// Gently reinforces negative-Gaussian-curvature inner rings (angle defect 2π - Σθ < 0) so genus >= 1
    /// holes (Donut center hole, Treble eye-hole, future ring families) stay open and smooth under inflation,
    /// while leaving Round (positive curvature everywhere) completely untouched and necks 100% free (BX-53).
    private static func applyUniversalSaddleReinforcement(
        positions: [V],
        triangles: [DynamicsTriangle],
        lipRing: [Int32],
        baseMu: [Double]
    ) -> [Double] {
        let nV = positions.count
        var adj = [[Int]](repeating: [], count: nV)
        var angleSum = [Double](repeating: 0.0, count: nV)
        for t in triangles {
            let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
            let a = positions[ia], b = positions[ib], c = positions[ic]
            let ab = b - a, ac = c - a, bc = c - b
            let lab = max(simd_length(ab), 1e-12)
            let lac = max(simd_length(ac), 1e-12)
            let lbc = max(simd_length(bc), 1e-12)
            adj[ia].append(ib); adj[ib].append(ia)
            adj[ib].append(ic); adj[ic].append(ib)
            adj[ic].append(ia); adj[ia].append(ic)
            let angA = acos(max(-1.0, min(1.0, simd_dot(ab, ac) / (lab * lac))))
            let angB = acos(max(-1.0, min(1.0, simd_dot(-ab, bc) / (lab * lbc))))
            let angC = max(0.0, Double.pi - angA - angB)
            angleSum[ia] += angA; angleSum[ib] += angB; angleSum[ic] += angC
        }
        let lipSet = Set(lipRing.map { Int($0) })
        var negCurv = [Double](repeating: 0.0, count: nV)
        var anyNeg = false
        for i in 0..<nV where !lipSet.contains(i) {
            let defect = 2.0 * Double.pi - angleSum[i]
            if defect < -0.025 {
                negCurv[i] = min(1.0, (-defect) / 0.25)
                anyNeg = true
            }
        }
        guard anyNeg else { return baseMu }
        for _ in 0..<5 {
            var next = negCurv
            for i in 0..<nV where !adj[i].isEmpty {
                var sum = negCurv[i]
                for nb in adj[i] { sum += negCurv[nb] }
                next[i] = sum / Double(adj[i].count + 1)
            }
            negCurv = next
        }
        var out = baseMu
        for fi in 0..<triangles.count {
            let t = triangles[fi]
            let k = (negCurv[Int(t.x)] + negCurv[Int(t.y)] + negCurv[Int(t.z)]) / 3.0
            if k > 1e-4 {
                out[fi] *= (1.0 + 1.8 * min(1.0, k * 2.0))
            }
        }
        return out
    }

    /// Interpolates a clean warm-start initial pose in object-local coordinates for spawning at `air`.
    /// Never applied during simulation — ONLY used once at shell creation when no saved state exists.
    func warmStartPositions(forAir air: Double) -> [V] {
        let gas = air * scale3
        guard warmKeys.count == 4 else { return rest }
        if gas <= warmKeys[0].air { return warmKeys[0].positions }
        if gas >= warmKeys[3].air { return warmKeys[3].positions }
        for i in 0..<(warmKeys.count - 1) {
            let a0 = warmKeys[i].air, a1 = warmKeys[i + 1].air
            if gas <= a1 {
                let t = max(0.0, min(1.0, (log(max(gas, 1e-9)) - log(max(a0, 1e-9))) / max(log(max(a1, 1e-9)) - log(max(a0, 1e-9)), 1e-9)))
                let p0 = warmKeys[i].positions, p1 = warmKeys[i + 1].positions
                return zip(p0, p1).map { $0 + t * ($1 - $0) }
            }
        }
        return rest
    }

    /// Creates a `ShellInstanceV2` positioned in world coordinates with optional restored state.
    func makeAVBDShell(
        air: Double,
        worldPosition: V,
        worldRotation: simd_quatd,
        attached: Bool,
        savedLocalPositions: [V]? = nil,
        savedLocalVelocities: [V]? = nil,
        savedThickness: [Double]? = nil
    ) -> ShellInstanceV2 {
        let gas = air * scale3
        let shell = ShellInstanceV2(
            id: id,
            asset: avbdAsset,
            position: worldPosition,
            rotation: worldRotation,
            attached: attached,
            initialAirStd: gas
        )
        let localPos: [V]
        if let saved = savedLocalPositions, saved.count == nodeCount {
            localPos = saved
        } else {
            localPos = warmStartPositions(forAir: air)
        }
        shell.positions = localPos.map { worldPosition + worldRotation.act($0) }
        if let savedVel = savedLocalVelocities, savedVel.count == nodeCount {
            shell.velocities = savedVel.map { worldRotation.act($0) }
        }
        if let savedH = savedThickness, savedH.count == nodeCount {
            shell.thickness = savedH
        } else {
            var areaAccum = [Double](repeating: 0.0, count: nodeCount)
            GentMaterial.updateNodalThickness(
                positions: shell.positions,
                asset: avbdAsset,
                into: &shell.thickness,
                areaAccum: &areaAccum
            )
        }
        shell.updateLipTargets()
        shell.equilibriumOracle = equilibriumOracle
        return shell
    }

    /// Builds the dual-wall `PhotoMesh` strictly via `NegW == 0` convex combination (zero display patches!).
    func mesh(localPositions x: [V], thickness: [Double]) -> PhotoMesh {
        var lip: (simd_quatd, V)?
        if mouth.contains(where: { simd_distance_squared(x[Int($0)], rest[Int($0)]) > 1e-12 }) {
            let before = mouth.map { rest[Int($0)] }
            let after = mouth.map { x[Int($0)] }
            lip = DynamicsFit.poseChange(from: before, to: after, weights: Array(repeating: 1, count: mouth.count))
        }
        return surface.mesh(x, thickness: thickness, lip: lip)
    }

    /// Migration of a saved two-wall mesh (v23 and earlier) using the resource's material indices.
    func middle(of mesh: PhotoMesh) -> [DynamicsPoint] {
        guard mesh.positions.count >= 2 * wallStride else { return [] }
        return displayNodes.map { i in
            (V(mesh.positions[i]) + V(mesh.positions[i + wallStride])) * 0.5
        }
    }

    func node(forDisplayVertex index: Int) -> Int? {
        surface.node(index)
    }

    func accumulateForce(at vertex: Int, weight: Double, into nodes: inout [Double]) {
        surface.accumulate(vertex, weight: weight, into: &nodes)
    }
}
