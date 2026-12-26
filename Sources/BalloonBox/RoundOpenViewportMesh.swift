import AppKit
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
    private let indices: [UInt32]
    private let vertexCount: Int
    private let latexFaces: PhotoMesh.LatexFaces?
    private let originalMaterial: any Material
    private var crystal: PhotoCrystalLatex?
    private var previewThickness: Double?
    private var bounds = BoundingBox(min: .zero, max: .zero)
    /// The gas the shown vertices were built for, and the balloon's dent count then (BB-D36).
    private(set) var air: Double
    private var dentRevision: Int
    private weak var balloonSource: OpenBalloon?
    private var lastHeldDent: (gesture: UInt64, time: TimeInterval)?
    private var building = false
    private var wanted: (air: Double, balloon: OpenBalloon)?

    /// Build an undented mesh away from the main actor. At one revision the display may lag the
    /// changing gas by one build. A dent already has a display mesh and can supersede that work.
    func request(air: Double, from balloon: OpenBalloon, gesture: UInt64? = nil) {
        let sample = balloon.viewportSample(air: air)
        let current = balloonSource === balloon && air == self.air && sample.revision == dentRevision
        wanted = building ? (air, balloon) : nil
        guard !current else { return }
        if let dent = sample.dentMesh {
            apply(dent, air: air, revision: sample.revision, from: balloon, gesture: gesture)
            return
        }
        guard !building else { return }
        building = true
        Task { [weak self] in
            let mesh = await Task.detached(priority: .userInitiated) { balloon.undentedMesh(air: air) }.value
            guard let self else { return }
            let latest = self.wanted
            self.wanted = nil
            self.building = false
            let sameSource = latest.map { $0.balloon === balloon } ?? true
            let returnedToCurrent = latest?.air == self.air && self.balloonSource === balloon &&
                self.dentRevision == sample.revision && air != self.air
            if let mesh, sameSource, !returnedToCurrent, balloon.viewportSample(air: air).revision == sample.revision {
                self.apply(mesh, air: air, revision: sample.revision, from: balloon)
            }
            if let latest { self.request(air: latest.air, from: latest.balloon) }
        }
    }

    private func apply(_ mesh: PhotoMesh, air: Double, revision: Int, from balloon: OpenBalloon, gesture: UInt64? = nil) {
        let sameSource = balloonSource === balloon
        var duration = revision != dentRevision && sameSource ? Self.easeTime : 0
        let now = ProcessInfo.processInfo.systemUptime
        // A stream of new same-gas walls should finish each blend in roughly one delivery interval.
        if air == self.air, let gesture, let lastHeldDent, lastHeldDent.gesture == gesture {
            duration = min(duration, now - lastHeldDent.time)
        }
        guard update(mesh, air: air, duration: duration) else { return }
        lastHeldDent = gesture.map { ($0, now) }
        balloonSource = balloon
        dentRevision = revision
    }

    init(_ source: PhotoMesh, air: Double, revision: Int, from balloon: OpenBalloon, material: any Material) throws {
        let layout = LowLevelMesh.Layout(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)
        let attributes: [LowLevelMesh.Attribute] = [
            .init(semantic: .position, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.position) ?? 0),
            .init(semantic: .normal, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.normal) ?? 16),
        ]
        let descriptor = LowLevelMesh.Descriptor(vertexCapacity: source.positions.count, vertexAttributes: attributes,
                                                 vertexLayouts: [layout], indexCapacity: source.indices.count)
        mesh = try LowLevelMesh(descriptor: descriptor)
        indices = source.indices
        vertexCount = source.positions.count
        dentRevision = revision
        balloonSource = balloon
        latexFaces = source.latexFaces
        originalMaterial = material
        previewThickness = source.representativeWallThickness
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

    private func update(_ source: PhotoMesh, air: Double, duration: TimeInterval) -> Bool {
        guard source.positions.count == vertexCount, source.indices == indices else { return false }
        ease?.cancel()
        ease = nil
        self.air = air
        let thickness = source.representativeWallThickness
        if previewThickness != thickness {
            previewThickness = thickness
            if crystal != nil { updateMaterials() }
        }
        let target = Self.vertices(of: source)
        guard duration > 0, shown.count == target.count else {
            show(target)
            return true
        }
        // From where the wall is shown now, so a dent landing mid-way carries on without a step.
        let from = shown, began = ProcessInfo.processInfo.systemUptime
        ease = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self {
                let t = Swift.min(Float((ProcessInfo.processInfo.systemUptime - began) / duration), 1)
                self.show(t < 1 ? Self.blend(from, target, t) : target)
                guard t < 1 else {
                    self.ease = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
        return true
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
        bounds = BoundingBox(min: lower, max: upper)
        updateParts()
        // Picking follows the balloon's current size.
        var collision = CollisionComponent(shapes: [ShapeResource.generateBox(size: bounds.extents).offsetBy(translation: bounds.center)])
        collision.filter = .pickingOnly
        entity.components.set(collision)
    }

    func setCrystal(_ latex: PhotoCrystalLatex?) {
        guard crystal != latex else { return }
        crystal = latex
        updateMaterials()
        updateParts()
    }

    private func updateMaterials() {
        if let crystal {
            entity.model?.materials = [crystal.workspaceMaterial(thickness: previewThickness), crystal.workspaceMaterial(isRoll: true)]
        } else {
            entity.model?.materials = [originalMaterial]
        }
    }

    private func updateParts() {
        guard crystal != nil, let latexFaces else {
            mesh.parts.replaceAll([.init(indexOffset: 0, indexCount: indices.count, materialIndex: 0, bounds: bounds)])
            return
        }
        let ranges = latexFaces.rolledLip + [latexFaces.innerWall]
        let cuts = Set([0, indices.count / 3] + ranges.flatMap { [$0.lowerBound, $0.upperBound] }).sorted()
        let parts: [LowLevelMesh.Part] = zip(cuts, cuts.dropFirst()).compactMap { first, end in
            let role = latexFaces.role(at: first)
            guard role != .innerControl else { return nil }
            return .init(indexOffset: 3 * first * MemoryLayout<UInt32>.stride, indexCount: 3 * (end - first),
                         materialIndex: role == .roll ? 1 : 0, bounds: bounds)
        }
        mesh.parts.replaceAll(parts)
    }
}

extension PhotoCrystalLatex {
    @MainActor
    func workspaceMaterial(thickness: Double? = nil, isRoll: Bool = false) -> PhysicallyBasedMaterial {
        let tint = isRoll ? roll : body
        var result = PhysicallyBasedMaterial()
        result.baseColor = .init(tint: NSColor(srgbRed: PhotoLighting.srgb(tint.x), green: PhotoLighting.srgb(tint.y),
                                              blue: PhotoLighting.srgb(tint.z), alpha: 1))
        result.roughness = .init(floatLiteral: Float(Self.roughness))
        result.clearcoat = 0.24
        result.clearcoatRoughness = 0.24
        result.faceCulling = .none
        if !isRoll {
            result.blending = .transparent(opacity: .init(scale: previewOpacity(thickness: thickness)))
            result.writesDepth = false
        }
        return result
    }
}
