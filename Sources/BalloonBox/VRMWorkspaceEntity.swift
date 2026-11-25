import AppKit
import RealityKit
import simd

/// The editor renders the same skinned triangles that the photography renderer receives.
@MainActor
final class VRMWorkspaceEntity {
    let id: UUID
    let root = Entity()

    fileprivate struct Vertex: Sendable {
        let position: SIMD3<Float>
        let normal: SIMD3<Float>
    }

    fileprivate struct Draw: Equatable, Sendable {
        let vertexRange: Range<Int>
        let indices: [UInt32]
        let indexOffset: Int
        let reverseWinding: Bool
    }

    fileprivate struct Bounds: Equatable, Sendable {
        let lower: SIMD3<Float>
        let upper: SIMD3<Float>
    }

    struct PreparedFrame: Sendable {
        fileprivate let position: SIMD3<Float>
        fileprivate let orientation: simd_quatf
        fileprivate let vertices: [Vertex]
        fileprivate let draws: [Draw]
        fileprivate let bounds: [Bounds]
        fileprivate let colors: [SIMD4<UInt8>]
    }

    enum Failure: LocalizedError {
        case invalidGeometry

        var errorDescription: String? { "此VRM的网格无法在3D视口显示。" }
    }

    private var model: ModelEntity?
    private var mesh: LowLevelMesh?
    private var draws: [Draw] = []
    private var bounds: [Bounds] = []
    private var colors: [SIMD4<UInt8>] = []

    var modelEntities: [ModelEntity] { model.map { [$0] } ?? [] }
    var allocatedMesh: LowLevelMesh? { mesh }

    init(id: UUID) {
        self.id = id
        root.name = id.uuidString
    }

    nonisolated static func prepare(parts: [PhotoObject]) throws -> PreparedFrame {
        guard let first = parts.first, finite(first.position), valid(first.orientation) else { throw Failure.invalidGeometry }
        let orientation = first.orientation.normalized
        let inverse = orientation.inverse
        var vertices: [Vertex] = []
        var draws: [Draw] = []
        var bounds: [Bounds] = []
        var colors: [SIMD4<UInt8>] = []
        var indexOffset = 0
        for part in parts {
            try Task.checkCancellation()
            let source = part.mesh
            guard !source.positions.isEmpty, !source.indices.isEmpty, source.indices.count.isMultiple(of: 3),
                  source.indices.allSatisfy({ Int($0) < source.positions.count }),
                  source.positions.count <= Int(UInt32.max) - vertices.count,
                  source.indices.count <= Int.max / MemoryLayout<UInt32>.stride - indexOffset,
                  finite(part.position), finite(part.size), valid(part.orientation) else { throw Failure.invalidGeometry }
            let thisRotation = part.orientation.vector == first.orientation.vector
                ? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) : inverse * part.orientation.normalized
            let thisPosition = inverse.act(part.position - first.position)
            let positions = source.positions.map { thisPosition + thisRotation.act($0 * part.size) }
            guard positions.allSatisfy(finite) else { throw Failure.invalidGeometry }
            let low = positions.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
            let high = positions.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
            guard finite(high - low) else { throw Failure.invalidGeometry }
            let negativeScale = (0..<3).count { part.size[$0] < 0 }.isMultiple(of: 2) == false
            let reversed = source.reversesWinding != negativeScale
            let normals: [SIMD3<Float>]
            if let existing = source.normals, existing.count == positions.count, existing.allSatisfy(finite),
               !part.size.indices.contains(where: { part.size[$0] == 0 }) {
                normals = existing.map { unit(thisRotation.act($0 / part.size)) }
            } else {
                normals = try normalsFor(positions, indices: source.indices, reverseWinding: reversed)
            }
            let range = vertices.count..<(vertices.count + positions.count)
            vertices.append(contentsOf: zip(positions, normals).map { Vertex(position: $0.0, normal: $0.1) })
            draws.append(Draw(vertexRange: range, indices: source.indices, indexOffset: indexOffset, reverseWinding: reversed))
            bounds.append(Bounds(lower: low, upper: high))
            colors.append(part.color)
            indexOffset += source.indices.count
        }
        return PreparedFrame(position: first.position, orientation: orientation, vertices: vertices, draws: draws,
                             bounds: bounds, colors: colors)
    }

    func apply(_ frame: PreparedFrame) throws {
        if let mesh, let model, draws == frame.draws {
            writeVertices(frame.vertices, to: mesh)
            if frame.colors != colors { model.model?.materials = frame.colors.map(material) }
            if frame.bounds != bounds { setMeshParts(frame, for: mesh) }
        } else {
            let vertexLayout = LowLevelMesh.Layout(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)
            let attributes: [LowLevelMesh.Attribute] = [
                .init(semantic: .position, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.position) ?? 0),
                .init(semantic: .normal, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.normal) ?? 16)
            ]
            let indexCount = frame.draws.reduce(0) { $0 + $1.indices.count }
            let descriptor = LowLevelMesh.Descriptor(vertexCapacity: frame.vertices.count, vertexAttributes: attributes,
                                                     vertexLayouts: [vertexLayout], indexCapacity: indexCount)
            let fresh = try LowLevelMesh(descriptor: descriptor)
            writeVertices(frame.vertices, to: fresh)
            fresh.withUnsafeMutableIndices { raw in
                let indices = raw.bindMemory(to: UInt32.self)
                for draw in frame.draws {
                    let base = UInt32(draw.vertexRange.lowerBound)
                    for index in stride(from: 0, to: draw.indices.count, by: 3) {
                        let output = draw.indexOffset + index
                        indices[output] = base + draw.indices[index]
                        indices[output + 1] = base + draw.indices[index + (draw.reverseWinding ? 2 : 1)]
                        indices[output + 2] = base + draw.indices[index + (draw.reverseWinding ? 1 : 2)]
                    }
                }
            }
            setMeshParts(frame, for: fresh)
            let replacement = ModelEntity(mesh: try MeshResource(from: fresh), materials: frame.colors.map(material))
            replacement.name = "VRM"
            model?.removeFromParent()
            root.addChild(replacement)
            model = replacement
            mesh = fresh
            draws = frame.draws
        }
        if frame.bounds != bounds {
            let shapes = frame.bounds.map { part in
                let extent = part.upper - part.lower
                let center = part.lower + extent / 2
                return ShapeResource.generateBox(size: simd_max(extent, .init(repeating: 0.002))).offsetBy(translation: center)
            }
            root.components.set(CollisionComponent(shapes: shapes))
            bounds = frame.bounds
        }
        colors = frame.colors
        root.position = frame.position
        root.orientation = frame.orientation
    }

    /// Reads the rendered buffers themselves. Parts retain root-local vertices and part-local indexes.
    func readback() -> [PhotoMesh] {
        guard let mesh = model?.model?.mesh.lowLevelMesh else { return [] }
        var allVertices: [[Vertex]] = []
        mesh.withUnsafeBytes(bufferIndex: 0) { vertexBytes in
            let vertices = vertexBytes.bindMemory(to: Vertex.self)
            allVertices = draws.map { Array(vertices[$0.vertexRange]) }
        }
        var output: [PhotoMesh] = []
        mesh.withUnsafeIndices { indexBytes in
            let indices = indexBytes.bindMemory(to: UInt32.self)
            for (i, part) in mesh.parts.enumerated() {
                let draw = draws[i]
                let first = part.indexOffset / MemoryLayout<UInt32>.stride
                let base = UInt32(draw.vertexRange.lowerBound)
                let actualIndices = indices[first..<(first + part.indexCount)].map { $0 - base }
                let actualVertices = allVertices[i]
                output.append(PhotoMesh(positions: actualVertices.map(\.position), indices: actualIndices,
                                        normals: actualVertices.map(\.normal)))
            }
        }
        return output
    }

    private func setMeshParts(_ frame: PreparedFrame, for mesh: LowLevelMesh) {
        mesh.parts.replaceAll(zip(frame.draws, frame.bounds).enumerated().map { index, part in
            let (draw, bounds) = part
            return LowLevelMesh.Part(indexOffset: draw.indexOffset * MemoryLayout<UInt32>.stride,
                                     indexCount: draw.indices.count, materialIndex: index,
                                     bounds: BoundingBox(min: bounds.lower, max: bounds.upper))
        })
    }

    private func writeVertices(_ vertices: [Vertex], to mesh: LowLevelMesh) {
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { destination in
            vertices.withUnsafeBytes { destination.copyMemory(from: $0) }
        }
    }

    private func material(_ color: SIMD4<UInt8>) -> SimpleMaterial {
        let tint = NSColor(srgbRed: CGFloat(color.x) / 255, green: CGFloat(color.y) / 255,
                           blue: CGFloat(color.z) / 255, alpha: CGFloat(color.w) / 255)
        var material = SimpleMaterial(color: tint, roughness: 0.65, isMetallic: false)
        material.faceCulling = .none
        return material
    }

    private nonisolated static func normalsFor(_ positions: [SIMD3<Float>], indices: [UInt32], reverseWinding: Bool) throws -> [SIMD3<Float>] {
        var normals = Array(repeating: SIMD3<Float>.zero, count: positions.count)
        for index in stride(from: 0, to: indices.count, by: 3) {
            if index.isMultiple(of: 3072) { try Task.checkCancellation() }
            let a = Int(indices[index]), b = Int(indices[index + 1]), c = Int(indices[index + 2])
            let face = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            let normal = reverseWinding ? -face : face
            normals[a] += normal
            normals[b] += normal
            normals[c] += normal
        }
        return normals.map(unit)
    }

    private nonisolated static func unit(_ vector: SIMD3<Float>) -> SIMD3<Float> {
        let length = simd_length(vector)
        return length.isFinite && length > 0 ? vector / length : [0, 1, 0]
    }

    private nonisolated static func finite(_ values: SIMD3<Float>) -> Bool {
        values.x.isFinite && values.y.isFinite && values.z.isFinite
    }

    private nonisolated static func valid(_ quaternion: simd_quatf) -> Bool {
        let length = simd_length(quaternion.vector)
        return length.isFinite && length > 0
    }
}
