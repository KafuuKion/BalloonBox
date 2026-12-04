import RealityKit
import simd

/// The workspace copy of a Round v11 OPEN balloon (BX-42). Its topology does not change with the
/// gas, so each new pose rewrites the vertex buffer and the picking box only.
@MainActor
final class RoundOpenViewportMesh {
    private struct Vertex {
        var position: SIMD3<Float>
        var normal: SIMD3<Float>
    }

    let entity: ModelEntity
    private let mesh: LowLevelMesh
    private let indexCount: Int
    /// The gas the shown vertices were built for, and the balloon's dent count then (BB-D36).
    private(set) var air: Double
    private var dentRevision = 0
    private var building = false
    private var wanted: (air: Double, balloon: OpenBalloon)?

    /// Builds the mesh for `air` away from the main actor and shows it when done. While a build runs,
    /// only the newest request waits; older ones are dropped, so the display trails the gas by one build.
    /// A new dent shown at the same gas is built too.
    func request(air: Double, from balloon: OpenBalloon) {
        let current = air == self.air && balloon.shown.revision == dentRevision
        wanted = current && !building ? nil : (air, balloon)
        guard !building, let next = wanted else { return }
        wanted = nil
        building = true
        Task { [weak self] in
            let (mesh, revision) = await Task.detached(priority: .userInitiated) {
                let revision = next.balloon.shown.revision
                return (next.balloon.mesh(air: next.air), revision)
            }.value
            guard let self else { return }
            self.building = false
            if let mesh {
                self.update(mesh, air: next.air)
                self.dentRevision = revision
            }
            if let again = self.wanted { self.request(air: again.air, from: again.balloon) }
        }
    }

    init(_ source: PhotoMesh, air: Double, material: any Material) throws {
        let layout = LowLevelMesh.Layout(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)
        let attributes: [LowLevelMesh.Attribute] = [
            .init(semantic: .position, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.position) ?? 0),
            .init(semantic: .normal, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.normal) ?? 16),
        ]
        let descriptor = LowLevelMesh.Descriptor(vertexCapacity: source.positions.count, vertexAttributes: attributes,
                                                 vertexLayouts: [layout], indexCapacity: source.indices.count)
        mesh = try LowLevelMesh(descriptor: descriptor)
        indexCount = source.indices.count
        mesh.withUnsafeMutableIndices { raw in source.indices.withUnsafeBytes { raw.copyMemory(from: $0) } }
        self.air = air
        entity = ModelEntity(mesh: try MeshResource(from: mesh), materials: [material])
        write(source)
    }

    func update(_ source: PhotoMesh, air: Double) {
        guard source.indices.count == indexCount else { return }
        write(source)
        self.air = air
    }

    private func write(_ source: PhotoMesh) {
        let normals = source.normals ?? []
        var lower = SIMD3<Float>(repeating: .infinity)
        var upper = SIMD3<Float>(repeating: -.infinity)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let vertices = raw.bindMemory(to: Vertex.self)
            for index in source.positions.indices {
                let position = source.positions[index]
                vertices[index] = Vertex(position: position, normal: index < normals.count ? normals[index] : [0, 1, 0])
                lower = simd_min(lower, position)
                upper = simd_max(upper, position)
            }
        }
        let bounds = BoundingBox(min: lower, max: upper)
        mesh.parts.replaceAll([.init(indexOffset: 0, indexCount: indexCount, materialIndex: 0, bounds: bounds)])
        // Picking follows the balloon's current size.
        var collision = CollisionComponent(shapes: [ShapeResource.generateBox(size: bounds.extents).offsetBy(translation: bounds.center)])
        collision.filter = .pickingOnly
        entity.components.set(collision)
    }
}
