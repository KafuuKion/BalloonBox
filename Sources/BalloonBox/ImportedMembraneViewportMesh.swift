import RealityKit
import simd

@MainActor
final class ImportedMembraneViewportMesh {
    private struct Vertex {
        let position: SIMD3<Float>
        let normal: SIMD3<Float>
    }

    private enum MeshError: Error {
        case invalidGeometry
    }

    let entity: ModelEntity
    private let mesh: LowLevelMesh
    private let rest: PhotoMesh
    private let normals: [SIMD3<Float>]
    private let restBounds: BoundingBox
    private var bounds: BoundingBox
    private var editedIndices: [Int] = []

    init(part: PhotoMesh, materials: [any Material]) throws {
        guard let normals = part.normals, normals.count == part.positions.count,
              !part.positions.isEmpty, !part.indices.isEmpty, part.indices.count.isMultiple(of: 3),
              part.indices.allSatisfy({ Int($0) < part.positions.count }) else {
            throw MeshError.invalidGeometry
        }
        let layout = LowLevelMesh.Layout(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)
        let attributes: [LowLevelMesh.Attribute] = [
            .init(semantic: .position, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.position) ?? 0),
            .init(semantic: .normal, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.normal) ?? 16),
        ]
        let descriptor = LowLevelMesh.Descriptor(vertexCapacity: part.positions.count,
            vertexAttributes: attributes, vertexLayouts: [layout], indexCapacity: part.indices.count)
        let mesh = try LowLevelMesh(descriptor: descriptor)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let vertices = raw.bindMemory(to: Vertex.self)
            for index in part.positions.indices {
                vertices[index] = Vertex(position: part.positions[index], normal: normals[index])
            }
        }
        mesh.withUnsafeMutableIndices { raw in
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

        let bounds = BoundingBox(min: part.positions.reduce(part.positions[0], simd_min),
                                 max: part.positions.reduce(part.positions[0], simd_max))
        mesh.parts.replaceAll([Self.drawPart(indexCount: part.indices.count, bounds: bounds)])

        entity = ModelEntity(mesh: try MeshResource(from: mesh), materials: materials)
        self.mesh = mesh
        self.rest = part
        self.normals = normals
        self.restBounds = bounds
        self.bounds = bounds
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
            mesh.parts.replaceAll([Self.drawPart(indexCount: rest.indices.count, bounds: bounds)])
        }
    }

    private static func drawPart(indexCount: Int, bounds: BoundingBox) -> LowLevelMesh.Part {
        .init(indexOffset: 0, indexCount: indexCount, materialIndex: 0, bounds: bounds)
    }
}
