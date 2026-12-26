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
    private var indices: [UInt32]
    private let vertexCount: Int
    private let latexFaces: PhotoMesh.LatexFaces?
    private let originalMaterial: any Material
    private var crystal: PhotoCrystalLatex?
    private var previewThickness: Double?
    private var bounds = BoundingBox(min: .zero, max: .zero)
    /// Gas and source revision of the last mesh accepted by this viewport.
    private(set) var air: Double
    private var dentRevision: Int
#if BALLOONBOX_OFFSCREEN
    var appliedRevision: Int { dentRevision }
#endif
    private weak var balloonSource: OpenBalloon?
    private var building = false
    private var wanted: (air: Double, balloon: OpenBalloon)?

    /// Build an undented mesh away from the main actor. At one revision the display may lag the
    /// changing gas by one build. A dent already has a display mesh and can supersede that work.
    func request(air: Double, from balloon: OpenBalloon) {
        let sample = balloon.viewportSample(air: air)
        let current = balloonSource === balloon && air == self.air && sample.revision == dentRevision
        wanted = building ? (air, balloon) : nil
        guard !current else { return }
        if let dent = sample.dentMesh {
            apply(dent, air: air, revision: sample.revision, from: balloon)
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

    private func apply(_ mesh: PhotoMesh, air: Double, revision: Int, from balloon: OpenBalloon) {
        // Never interpolate the wall alone after committing a swept contact. Its tool,
        // picking surface and photograph all represent the same physical time.
        guard update(mesh, air: air) else { return }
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

    private func update(_ source: PhotoMesh, air: Double) -> Bool {
        guard source.positions.count == vertexCount, source.indices.count == indices.count else { return false }
        if source.indices != indices {
            // Round may reverse face winding between the authored endpoint and simulated mesh.
            indices = source.indices
            mesh.withUnsafeMutableIndices { raw in source.indices.withUnsafeBytes { raw.copyMemory(from: $0) } }
        }
        let airChanged = self.air != air
        self.air = air
        let thickness = source.representativeWallThickness
        if previewThickness != thickness || (airChanged && crystal?.isClearPink == true) {
            previewThickness = thickness
            if crystal != nil { updateMaterials() }
        }
        show(Self.vertices(of: source))
        return true
    }

    private static func vertices(of source: PhotoMesh) -> [Vertex] {
        let normals = source.normals ?? []
        return source.positions.indices.map { index in
            Vertex(position: source.positions[index], normal: index < normals.count ? normals[index] : [0, 1, 0])
        }
    }

    private func show(_ source: [Vertex]) {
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
            let crystal = crystal.resolved(stretch: balloonSource?.opticalStretch(air: air) ?? 1)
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
        result.roughness = .init(floatLiteral: Float(isRoll && isClearPink ? 0.20 : roughness))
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
