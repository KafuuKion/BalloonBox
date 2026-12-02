import RealityKit
import simd

/// The workspace copy of a deformed balloon shell. One vertex buffer holds every
/// source part, so sparse surface edits address it directly; each source part
/// draws as its own mesh part with the original material.
@MainActor
final class ImportedMembraneViewportMesh {
    private struct Vertex: Sendable {
        let position: SIMD3<Float>
        let normal: SIMD3<Float>
    }

    private struct PreparedGeometry: Sendable {
        let vertices: [Vertex]
        let indices: [UInt32]
        let lower: SIMD3<Float>
        let upper: SIMD3<Float>
    }

    private enum MeshError: Error {
        case invalidGeometry
    }

    let entity: ModelEntity
    /// The original material of each draw part, in the entity's model-node order.
    let materialSlots: [ImportedModel.MaterialSlot]
    private let mesh: LowLevelMesh
    private let rest: PhotoMesh
    private let normals: [SIMD3<Float>]
    private let drawRanges: [Range<Int>]
    private let restBounds: BoundingBox
    private var bounds: BoundingBox
    private var editedIndices: [Int] = []

    convenience init(part: PhotoMesh, materials: [any Material]) throws {
        let normals = try Self.validatedNormals(for: part)
        let ranges = [0..<part.indices.count]
        let (mesh, bounds) = try Self.makeMesh(part: part, normals: normals, uvs: nil, ranges: ranges)
        self.init(mesh: mesh, resource: try MeshResource(from: mesh), rest: part, normals: normals, ranges: ranges,
                  slots: [.init(node: 0, material: 0)], bounds: bounds, materials: materials)
    }

    convenience init(surface: BalloonSurface, materials: [any Material]) throws {
        let normals = try Self.validatedNormals(for: surface.mesh)
        let ranges = Self.drawRanges(surface)
        let (mesh, bounds) = try Self.makeMesh(part: surface.mesh, normals: normals, uvs: surface.viewportUVs,
                                               ranges: ranges)
        self.init(mesh: mesh, resource: try MeshResource(from: mesh), rest: surface.mesh, normals: normals,
                  ranges: ranges, slots: surface.parts.map(\.materialSlot), bounds: bounds, materials: materials)
    }

    static func prepare(surface: BalloonSurface) async throws -> ImportedMembraneViewportMesh {
        let part = surface.mesh
        let worker = Task.detached(priority: .userInitiated) { try prepareGeometry(for: part) }
        let (geometry, normals) = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        let ranges = drawRanges(surface)
        let (mesh, bounds) = try makeMesh(part: part, normals: normals, uvs: surface.viewportUVs, ranges: ranges,
                                          prepared: geometry)
        let resource = try await MeshResource(from: mesh)
        try Task.checkCancellation()
        return ImportedMembraneViewportMesh(mesh: mesh, resource: resource, rest: part, normals: normals, ranges: ranges,
                                           slots: surface.parts.map(\.materialSlot), bounds: bounds, materials: [])
    }

    private init(mesh: LowLevelMesh, resource: MeshResource, rest: PhotoMesh, normals: [SIMD3<Float>],
                 ranges: [Range<Int>], slots: [ImportedModel.MaterialSlot], bounds: BoundingBox,
                 materials: [any Material]) {
        entity = ModelEntity(mesh: resource, materials: materials)
        self.mesh = mesh
        self.rest = rest
        self.normals = normals
        drawRanges = ranges
        materialSlots = slots
        self.restBounds = bounds
        self.bounds = bounds
    }

    /// Give each draw part the material its source part used in the workspace entity.
    func useMaterials(of models: [ModelComponent]) {
        let fallback = models.first?.materials.first ?? SimpleMaterial()
        entity.model?.materials = materialSlots.map { slot in
            guard models.indices.contains(slot.node) else { return fallback }
            let materials = models[slot.node].materials
            return materials.indices.contains(slot.material) ? materials[slot.material] : (materials.first ?? fallback)
        }
    }

    private static func drawRanges(_ surface: BalloonSurface) -> [Range<Int>] {
        surface.parts.map { ($0.faceStart * 3)..<(($0.faceStart + $0.faceCount) * 3) }
    }

    private nonisolated static func validatedNormals(for part: PhotoMesh) throws -> [SIMD3<Float>] {
        guard let normals = part.normals, normals.count == part.positions.count,
              !part.positions.isEmpty, !part.indices.isEmpty, part.indices.count.isMultiple(of: 3),
              part.indices.allSatisfy({ Int($0) < part.positions.count }) else {
            throw MeshError.invalidGeometry
        }
        return normals
    }

    private nonisolated static func prepareGeometry(for part: PhotoMesh)
        throws -> (PreparedGeometry, [SIMD3<Float>]) {
        let normals = try validatedNormals(for: part)
        var vertices: [Vertex] = []
        vertices.reserveCapacity(part.positions.count)
        var lower = part.positions[0]
        var upper = lower
        for index in part.positions.indices {
            if index.isMultiple(of: 16_384) { try Task.checkCancellation() }
            let position = part.positions[index]
            vertices.append(Vertex(position: position, normal: normals[index]))
            lower = simd_min(lower, position)
            upper = simd_max(upper, position)
        }
        var indices = part.indices
        if part.reversesWinding {
            for index in stride(from: 0, to: indices.count, by: 3) {
                if index.isMultiple(of: 16_384) { try Task.checkCancellation() }
                indices.swapAt(index + 1, index + 2)
            }
        }
        return (PreparedGeometry(vertices: vertices, indices: indices, lower: lower, upper: upper), normals)
    }

    private static func makeMesh(part: PhotoMesh, normals: [SIMD3<Float>], uvs: [SIMD2<Float>]?, ranges: [Range<Int>],
                                 prepared: PreparedGeometry? = nil) throws -> (LowLevelMesh, BoundingBox) {
        // Edits rewrite buffer 0 only. Source UVs, when present, stay in their own buffer.
        let uvs = uvs?.count == part.positions.count ? uvs : nil
        var layouts = [LowLevelMesh.Layout(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)]
        var attributes: [LowLevelMesh.Attribute] = [
            .init(semantic: .position, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.position) ?? 0),
            .init(semantic: .normal, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.normal) ?? 16),
        ]
        if uvs != nil {
            layouts.append(.init(bufferIndex: 1, bufferStride: MemoryLayout<SIMD2<Float>>.stride))
            attributes.append(.init(semantic: .uv0, format: .float2, layoutIndex: 1, offset: 0))
        }
        let descriptor = LowLevelMesh.Descriptor(vertexCapacity: part.positions.count,
            vertexAttributes: attributes, vertexLayouts: layouts, indexCapacity: part.indices.count)
        let mesh = try LowLevelMesh(descriptor: descriptor)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            if let prepared {
                prepared.vertices.withUnsafeBytes { raw.copyMemory(from: $0) }
                return
            }
            let vertices = raw.bindMemory(to: Vertex.self)
            for index in part.positions.indices {
                vertices[index] = Vertex(position: part.positions[index], normal: normals[index])
            }
        }
        if let uvs {
            mesh.withUnsafeMutableBytes(bufferIndex: 1) { raw in uvs.withUnsafeBytes { raw.copyMemory(from: $0) } }
        }
        mesh.withUnsafeMutableIndices { raw in
            if let prepared {
                prepared.indices.withUnsafeBytes { raw.copyMemory(from: $0) }
                return
            }
            let indices = raw.bindMemory(to: UInt32.self)
            if part.reversesWinding {
                for index in stride(from: 0, to: part.indices.count, by: 3) {
                    indices[index] = part.indices[index]
                    indices[index + 1] = part.indices[index + 2]
                    indices[index + 2] = part.indices[index + 1]
                }
            } else {
                part.indices.withUnsafeBytes { raw.copyMemory(from: $0) }
            }
        }

        let bounds = BoundingBox(min: prepared?.lower ?? part.positions.reduce(part.positions[0], simd_min),
                                 max: prepared?.upper ?? part.positions.reduce(part.positions[0], simd_max))
        mesh.parts.replaceAll(drawParts(ranges, bounds: bounds))
        return (mesh, bounds)
    }

    func apply(_ surface: ImportedMembraneSurface?) {
        let edits = (surface?.roundPad?.edits ?? surface?.edits ?? []).filter { rest.positions.indices.contains($0.index) }
        guard !edits.isEmpty || !editedIndices.isEmpty else { return }

        // A moved or released patch must restore vertices outside its new support.
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let vertices = raw.bindMemory(to: Vertex.self)
            for index in editedIndices {
                vertices[index] = Vertex(position: rest.positions[index], normal: normals[index])
            }
            for edit in edits {
                vertices[edit.index] = Vertex(position: edit.position, normal: edit.normal ?? normals[edit.index])
            }
        }
        editedIndices = edits.map(\.index)

        let lower = edits.reduce(restBounds.min) { simd_min($0, $1.position) }
        let upper = edits.reduce(restBounds.max) { simd_max($0, $1.position) }
        if lower != bounds.min || upper != bounds.max {
            bounds = BoundingBox(min: lower, max: upper)
            mesh.parts.replaceAll(Self.drawParts(drawRanges, bounds: bounds))
        }
    }

    private static func drawParts(_ ranges: [Range<Int>], bounds: BoundingBox) -> [LowLevelMesh.Part] {
        ranges.enumerated().map { material, range in
            .init(indexOffset: range.lowerBound * MemoryLayout<UInt32>.stride, indexCount: range.count,
                  materialIndex: material, bounds: bounds)
        }
    }
}
