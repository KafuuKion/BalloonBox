import Foundation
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
                self.update(mesh, air: next.air, easing: revision != self.dentRevision)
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
        show(Self.vertices(of: source))
    }

    /// The vertices shown, and the move toward a newly shown dent under way.
    private var shown: [Vertex] = []
    private var ease: Task<Void, Never>?
    /// How long the wall takes to move to a dent the background solve has just shown, or away from one let go (BX-59).
    /// Pumped against a prop, a solve lands a few times a second, each moving the wall by up to several millimetres at
    /// once; the display moves there over about one solve's time instead, as games draw a state between physics steps
    /// rather than jump at each. A new gas without a new dent (pumping in the open, a paused target) is shown at once.
    static let easeTime = 0.2

    func update(_ source: PhotoMesh, air: Double, easing: Bool = false) {
        guard source.indices.count == indexCount else { return }
        ease?.cancel()
        ease = nil
        self.air = air
        let target = Self.vertices(of: source)
        guard easing, shown.count == target.count else {
            show(target)
            return
        }
        // From where the wall is shown now, so a dent landing mid-way carries on without a step.
        let from = shown, began = Date()
        ease = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self {
                let t = Swift.min(Float(Date().timeIntervalSince(began) / Self.easeTime), 1)
                self.show(t < 1 ? Self.blend(from, target, t) : target)
                guard t < 1 else {
                    self.ease = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    private static func vertices(of source: PhotoMesh) -> [Vertex] {
        let normals = source.normals ?? []
        return source.positions.indices.map { index in
            Vertex(position: source.positions[index], normal: index < normals.count ? normals[index] : [0, 1, 0])
        }
    }

    private static func blend(_ from: [Vertex], _ to: [Vertex], _ t: Float) -> [Vertex] {
        zip(from, to).map { a, b in
            let normal = a.normal + t * (b.normal - a.normal)
            let length = simd_length(normal)
            return Vertex(position: a.position + t * (b.position - a.position), normal: length > 0 ? normal / length : b.normal)
        }
    }

    private func show(_ source: [Vertex]) {
        shown = source
        var lower = SIMD3<Float>(repeating: .infinity)
        var upper = SIMD3<Float>(repeating: -.infinity)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let vertices = raw.bindMemory(to: Vertex.self)
            for index in source.indices {
                vertices[index] = source[index]
                lower = simd_min(lower, source[index].position)
                upper = simd_max(upper, source[index].position)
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
