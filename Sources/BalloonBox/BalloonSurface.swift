import Foundation
import simd

/// The deformable shell of a fixed balloon, shared by local press, direct sculpt,
/// sustained force and anchors. It is every visible part of an imported static
/// mesh, in the same vertex and face order as the model's rigid-contact index,
/// or the built-in Heart template at its object size.
///
/// Any static mesh qualifies: several parts, open seams and through-holes keep
/// their own triangles. Saved surface state is keyed by `identity`, which binds
/// the source fingerprint to this exact mesh; no asset list is consulted.
struct BalloonSurface: Sendable {
    struct Part: Sendable, Equatable {
        let vertexStart: Int
        let vertexCount: Int
        let faceStart: Int
        let faceCount: Int
        /// A merged surface stores every part counter-clockwise. This part's source order was reversed.
        let swapsWinding: Bool
        /// The part's material in the workspace entity, for the deformed viewport copy.
        let materialSlot: ImportedModel.MaterialSlot
    }

    let mesh: PhotoMesh
    let index: ImportedRigidContact
    let identity: ImportedSurfaceForce.GeometryIdentity
    let parts: [Part]
    /// Coincident vertices (UV or material seams), so patches cross seams without cracking.
    let weld: ImportedSurfaceForce.Weld?
    /// Welded edge neighbours. Press and anchor patches grow along the touched sheet only, so they
    /// skip a thin balloon's far wall and separate parts. The Donut and Round prototypes have none:
    /// their walls are paired on purpose.
    let sheet: ImportedSurfaceForce.Adjacency?
    /// Source UVs in RealityKit's convention for the deformed viewport copy, when every part has them.
    let viewportUVs: [SIMD2<Float>]?
    /// The middle bounding extent, in metres: the scale of the balloon's surface, not of a
    /// flat balloon's thickness or a long one's length. Generic defaults scale with it.
    let characteristicLength: Double

    /// Sculpt and force patches. Earlier saved states of the three prototype assets replay unwelded.
    func kernel(modelID: UUID) -> ImportedSurfaceForce {
        ImportedSurfaceForce(modelID: modelID, mesh: mesh, index: index, geometry: identity, weld: kernelWeld)
    }

    func kernel(modelID: UUID, restoring saved: ImportedSurfaceForce.Checkpoint) -> ImportedSurfaceForce? {
        ImportedSurfaceForce(modelID: modelID, mesh: mesh, index: index, geometry: identity, weld: kernelWeld,
                             restoring: saved)
    }

    private var kernelWeld: ImportedSurfaceForce.Weld? { identity.isLegacyAsset ? nil : weld }

    private init(mesh: PhotoMesh, index: ImportedRigidContact, identity: ImportedSurfaceForce.GeometryIdentity,
                 parts: [Part], viewportUVs: [SIMD2<Float>]?) {
        self.mesh = mesh
        self.index = index
        self.identity = identity
        self.parts = parts
        self.viewportUVs = viewportUVs
        let weld = ImportedSurfaceForce.Weld(mesh.positions)
        self.weld = weld
        let pairedWalls = identity.assetSHA256 == ImportedModel.donutCarrierSHA256 || identity.isRoundNormalAsset
        sheet = pairedWalls ? nil : ImportedSurfaceForce.Adjacency(mesh: mesh, weld: weld)
        characteristicLength = Self.middleExtent(mesh.positions)
    }

    /// The viewport picker reports part-local, unflipped triangle lanes. Return the
    /// same point as lanes of this surface, ready for `ImportedSurfaceForce.anchor(onSourceFace:)`.
    func sourceTriangle(_ triangle: WorkspaceSurfacePicker.Hit.Triangle)
        -> (face: Int, corners: SIMD3<Int>, barycentric: SIMD3<Double>)? {
        guard parts.indices.contains(triangle.partIndex) else { return nil }
        let part = parts[triangle.partIndex]
        guard (0..<part.faceCount).contains(triangle.sourceFace),
              (0..<3).allSatisfy({ (0..<part.vertexCount).contains(triangle.corners[$0]) }) else { return nil }
        let corners = triangle.corners &+ SIMD3(repeating: part.vertexStart)
        let face = part.faceStart + triangle.sourceFace
        guard part.swapsWinding else { return (face, corners, triangle.barycentric) }
        let weights = triangle.barycentric
        return (face, SIMD3(corners.x, corners.z, corners.y), SIMD3(weights.x, weights.z, weights.y))
    }

    /// Edits of a part, in that part's own vertex numbering. A single-part surface is the part itself.
    func partEdits(_ surface: ImportedMembraneSurface, part ordinal: Int) -> [ImportedMembraneSurface.VertexEdit] {
        guard parts.count > 1 else { return surface.edits }
        guard parts.indices.contains(ordinal) else { return [] }
        let part = parts[ordinal]
        let range = part.vertexStart..<(part.vertexStart + part.vertexCount)
        return surface.edits.compactMap { edit in
            range.contains(edit.index) ? .init(index: edit.index - part.vertexStart, position: edit.position,
                                               normal: edit.normal) : nil
        }
    }

    struct Source: Sendable {
        let mesh: PhotoMesh
        let materialSlot: ImportedModel.MaterialSlot
        let viewportUVs: [SIMD2<Float>]?
    }

    /// Build from complete source parts that were indexed together by `index`.
    /// A single part is used as authored, so saved fingerprints of earlier single-mesh assets still match.
    static func make(assetSHA256: String, parts source: [Source], index: ImportedRigidContact) -> Self? {
        let meshes = source.map(\.mesh)
        guard !meshes.isEmpty, !index.isEmpty,
              meshes.allSatisfy({ !$0.positions.isEmpty && !$0.indices.isEmpty && $0.indices.count.isMultiple(of: 3) &&
                  $0.indices.allSatisfy { Int($0) < Int(UInt32.max) } }),
              meshes.reduce(0, { $0 + $1.positions.count }) < Int(UInt32.max) else { return nil }
        var parts: [Part] = []
        var vertexStart = 0
        var faceStart = 0
        let merges = meshes.count > 1
        for (ordinal, mesh) in meshes.enumerated() {
            parts.append(Part(vertexStart: vertexStart, vertexCount: mesh.positions.count, faceStart: faceStart,
                              faceCount: mesh.indices.count / 3, swapsWinding: merges && mesh.reversesWinding,
                              materialSlot: source[ordinal].materialSlot))
            vertexStart += mesh.positions.count
            faceStart += mesh.indices.count / 3
        }
        let mesh: PhotoMesh
        if merges {
            var positions: [SIMD3<Float>] = []
            var normals: [SIMD3<Float>] = []
            var indices: [UInt32] = []
            positions.reserveCapacity(vertexStart)
            normals.reserveCapacity(vertexStart)
            indices.reserveCapacity(faceStart * 3)
            for (part, source) in zip(parts, meshes) {
                let offset = UInt32(part.vertexStart)
                positions.append(contentsOf: source.positions)
                var local = source.indices
                if part.swapsWinding {
                    for face in stride(from: 0, to: local.count, by: 3) { local.swapAt(face + 1, face + 2) }
                }
                indices.append(contentsOf: local.map { $0 + offset })
                normals.append(contentsOf: validNormals(source) ?? smoothNormals(source.positions, indices: local))
            }
            mesh = PhotoMesh(positions: positions, indices: indices, normals: normals)
        } else if let single = meshes.first, validNormals(single) == nil {
            var ordered = single.indices
            if single.reversesWinding {
                for face in stride(from: 0, to: ordered.count, by: 3) { ordered.swapAt(face + 1, face + 2) }
            }
            mesh = PhotoMesh(positions: single.positions, indices: single.indices,
                             normals: smoothNormals(single.positions, indices: ordered),
                             reversesWinding: single.reversesWinding)
        } else {
            mesh = meshes[0]
        }
        guard let identity = ImportedSurfaceForce.GeometryIdentity.make(assetSHA256: assetSHA256, mesh: mesh) else {
            return nil
        }
        let uvs = source.map(\.viewportUVs)
        let viewportUVs: [SIMD2<Float>]? = uvs.allSatisfy({ $0 != nil }) &&
            zip(uvs, meshes).allSatisfy({ $0.0?.count == $0.1.positions.count }) ? uvs.flatMap { $0 ?? [] } : nil
        return Self(mesh: mesh, index: index, identity: identity, parts: parts, viewportUVs: viewportUVs)
    }

    /// The built-in Heart template at its object size.
    static func builtin(mesh: PhotoMesh, index: ImportedRigidContact, identity: ImportedSurfaceForce.GeometryIdentity)
        -> Self {
        Self(mesh: mesh, index: index, identity: identity,
             parts: [Part(vertexStart: 0, vertexCount: mesh.positions.count, faceStart: 0,
                          faceCount: mesh.indices.count / 3, swapsWinding: false,
                          materialSlot: .init(node: 0, material: 0))],
             viewportUVs: nil)
    }

    private static func validNormals(_ mesh: PhotoMesh) -> [SIMD3<Float>]? {
        guard let normals = mesh.normals, normals.count == mesh.positions.count,
              normals.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        return normals
    }

    /// Area-weighted vertex normals for parts that carry none. Indices are counter-clockwise.
    static func smoothNormals(_ positions: [SIMD3<Float>], indices: [UInt32]) -> [SIMD3<Float>] {
        var sums = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for face in stride(from: 0, to: indices.count - 2, by: 3) {
            let a = Int(indices[face]), b = Int(indices[face + 1]), c = Int(indices[face + 2])
            guard max(a, b, c) < positions.count else { continue }
            let normal = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            guard normal.x.isFinite, normal.y.isFinite, normal.z.isFinite else { continue }
            sums[a] += normal
            sums[b] += normal
            sums[c] += normal
        }
        return sums.map { simd_length_squared($0) > 0 ? simd_normalize($0) : [0, 1, 0] }
    }

    private static func middleExtent(_ positions: [SIMD3<Float>]) -> Double {
        guard let first = positions.first else { return 0 }
        var lower = first
        var upper = first
        for point in positions {
            lower = simd_min(lower, point)
            upper = simd_max(upper, point)
        }
        let extent = upper - lower
        return Double(extent.x + extent.y + extent.z - simd_reduce_max(extent) - simd_reduce_min(extent))
    }
}

/// Finite triangle shapes for the preset sphere and box when they press a balloon shell,
/// matching their photography silhouettes at each placed size.
@MainActor
enum PresetPressShapes {
    private struct Key: Hashable {
        let isSphere: Bool
        let size: SIMD3<Float>
    }

    private static var shapes: [Key: ImportedRigidContact] = [:]

    static func shape(for object: SceneObject) -> ImportedRigidContact? {
        let isSphere: Bool
        switch object.kind {
        case .sphere: isSphere = true
        case .box: isSphere = false
        default: return nil
        }
        guard (0..<3).allSatisfy({ object.size[$0].isFinite && object.size[$0] > 0 }) else { return nil }
        let key = Key(isSphere: isSphere, size: object.size)
        if let cached = shapes[key] { return cached }
        let unit = isSphere ? PhotoMesh.unitSphere : PhotoMesh.unitBox
        let mesh = PhotoMesh(positions: unit.positions.map { $0 * object.size }, indices: unit.indices,
                             reversesWinding: unit.reversesWinding)
        let shape = ImportedRigidContact(meshes: [mesh])
        if shapes.count >= 32 { shapes.removeAll() }
        shapes[key] = shape
        return shape
    }
}
