import Foundation
import simd

/// Immutable material coordinates and display topology of one placed OPEN asset.
/// Input air uses the resource scale. A snapshot carries scene metres and m³.
struct AssetShell: Sendable {
    typealias V = DynamicsPoint
    private let id: UUID
    private let position: V
    private let rotation: simd_quatd
    private let scale3: Double
    private let rest: [V]
    private let triangles: [DynamicsTriangle]
    private let stiffness: [Double]
    private let limit: Double
    private let thickness: Double
    private let mouth: [Int32]
    private let mouthArea: Double
    private let reference: OpenWorldReference
    private let surface: AssetSurface
    private let reduction: ReducedRound?
    private let displayNodes: [Int]
    private let wallStride: Int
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
        let scale = balloon.lengthScale, cube = balloon.volumeScale
        self.scale3 = cube
        let mouthOrigin = position + rotation.act(V(balloon.mouth))
        func world(_ p: V) -> V { mouthOrigin + rotation.act(scale * p) }
        let shell: InflationShell, family: String, wall: Double, opening: Double
        let stencil: SubdivisionStencil?, vertices: [Int], offset: Int
        var curve = [SIMD2<Double>]()
        var keys = [OpenWorldReference.Key]()
        var template: PhotoMesh?
        typealias Endpoint = RoundOpenSource.Endpoint
        let endpoints = Dictionary(uniqueKeysWithValues: Endpoint.allCases.map { (balloon.air(at: $0), $0) })
        func record(_ air: Double, _ p: Double, _ mesh: PhotoMesh, _ indices: [Int], _ stride: Int) {
            let x = indices.map { i -> V in
                let mid = (V(mesh.positions[i]) + V(mesh.positions[i + stride])) * 0.5
                return world(mid)
            }
            keys.append(.init(air: cube * air, pressure: p, points: x))
            if endpoints[air] == .puffed { template = mesh.scaled(by: balloon.scale, offset: balloon.mouth) }
        }
        switch balloon.model {
        case .round(let model):
            family = "round"
            shell = model.dentShell()
            wall = RoundOpenInflation.wallThickness
            opening = RoundOpenInflation.mouthArea
            stencil = nil
            vertices = model.dentDrawnVertices
            offset = model.ringCount * model.columnCount + 1
            let start = balloon.air(at: .puffed), end = balloon.air(at: .max) * 1.05
            let count = Int(ceil(log(end / start) / 0.025))
            let knots = (1...count).map { start * pow(end / start, Double($0) / Double(count)) }
            var previous: RoundOpenInflation.Pose?
            for air in Set(knots).union(endpoints.keys).sorted() {
                guard let pose = model.pose(freeAir: air, from: previous) else { return nil }
                curve.append([cube * air, pose.pressure])
                previous = pose
                if endpoints[air] != nil { record(air, pose.pressure, model.mesh(pose), vertices, offset) }
            }
        case .shell(let model):
            family = model.family == .treble ? "treble" : "donut"
            shell = model.shell
            let snapshot = model.snapshot
            wall = snapshot.display.restThickness
            opening = model.mouthArea
            let subdivision = SubdivisionStencil(nodeCount: shell.rest.count, triangles: shell.triangles,
                                                   boundary: shell.fixed, levels: snapshot.display.levels)
            stencil = subdivision
            vertices = Array(shell.rest.indices)
            offset = subdivision.vertexCount
            for air in Set(snapshot.sampleAir).union(endpoints.keys).sorted() {
                guard let pose = model.pose(freeAir: air) else { return nil }
                curve.append([cube * air, pose.pressure])
                if endpoints[air] != nil { record(air, pose.pressure, model.mesh(pose), vertices, offset) }
            }
        }
        guard let template, let boundary = Self.boundary(shell.triangles),
              keys.count == 4, vertices.count == shell.rest.count,
              Set(boundary.map { Int($0) }) == Set(shell.fixed.indices.filter { shell.fixed[$0] }) else { return nil }
        let normals = stencil == nil ? nil : ShellOpenFit.vertexNormals(shell.rest, shell.triangles)
        let base = shell.rest.indices.map { i -> V in
            let q = shell.rest[i] - (normals?[i] ?? .zero) * (0.5 * wall)
            return world([q.x, q.z, -q.y])
        }
        let sourceStiffness = shell.stiffness.map { $0 * scale }
        let grid: ReducedRound?
        if family == "round" {
            let map = ReducedRound(keys: keys.map(\.points), columns: boundary.count, stiffness: sourceStiffness)
            for i in keys.indices {
                let points = keys[i].points
                keys[i].points = map.sample(points, flared: i == keys.count - 1, columns: boundary.count)
            }
            grid = map
        } else {
            grid = nil
        }
        reduction = grid
        rest = grid?.gather(base) ?? base
        triangles = grid?.faces ?? shell.triangles
        stiffness = grid?.stiffness ?? sourceStiffness
        limit = shell.limit
        thickness = wall * scale
        mouth = grid?.mouth ?? boundary
        mouthArea = opening * scale * scale
        reference = OpenWorldReference(keys: keys, pressures: curve, rest: rest, triangles: triangles,
                                       mouth: mouth, thickness: wall * scale, family: family, rotation: rotation)
        displayNodes = grid?.gather(vertices) ?? vertices
        wallStride = offset
        surface = AssetSurface(template: template, stride: offset, stencil: stencil, model: balloon.model)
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

    func makeShell(air: Double) -> DynamicsShell {
        let gas = air * scale3
        let initial = reference.at(gas)
        var fixed = [Bool](repeating: false, count: nodeCount)
        for i in mouth { fixed[Int(i)] = true }
        let shell = DynamicsShell(id: id, rest: rest, triangles: triangles, stiffness: stiffness,
                                  limit: limit, referenceThickness: thickness, positions: initial.positions,
                                  fixed: fixed, air: gas, mouth: mouth, mouthArea: mouthArea,
                                  puffedAir: reference.segments[0].end.air)
        shell.position = position
        shell.rotation = rotation
        shell.referenceAt = { [reference] in reference.at($0) }
        shell.referencePressure = initial.pressure
        return shell
    }

    func mesh(_ frame: DynamicsSnapshot.Shell, contacts: [SurfaceContact] = []) -> PhotoMesh {
        let inverse = rotation.inverse
        let x = frame.positions.map { inverse.act($0 - position) }
        var lip: (simd_quatd, V)?
        if mouth.contains(where: { frame.positions[Int($0)] != rest[Int($0)] }) {
            let before = mouth.map { inverse.act(rest[Int($0)] - position) }
            let after = mouth.map { x[Int($0)] }
            lip = DynamicsFit.poseChange(from: before, to: after, weights: Array(repeating: 1, count: mouth.count))
        }
        if let reduction {
            let (expanded, thickness) = reduction.expand(x, thickness: frame.thickness)
            return surface.mesh(expanded, thickness: thickness, lip: lip,
                                contacts: contacts, nodes: x, triangles: triangles)
        }
        return surface.mesh(x, thickness: frame.thickness, lip: lip,
                                contacts: contacts, nodes: x, triangles: triangles)
    }

    /// Migration of a saved two-wall mesh using the resource's material indices.
    func middle(of mesh: PhotoMesh) -> [DynamicsPoint] {
        guard mesh.positions.count >= 2 * wallStride else { return [] }
        return displayNodes.map { i in
            (V(mesh.positions[i]) + V(mesh.positions[i + wallStride])) * 0.5
        }
    }

    func node(forDisplayVertex index: Int) -> Int? {
        guard let original = surface.node(index) else { return nil }
        if let reduction { return reduction.nearest(original) }
        return original
    }

    func accumulateForce(at vertex: Int, weight: Double, into nodes: inout [Double]) {
        surface.accumulate(vertex, weight: weight, into: &nodes, reduction: reduction)
    }
}
