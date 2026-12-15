import AppKit
import CoreGraphics
import Metal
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
        let tangent: SIMD3<Float>
        let bitangent: SIMD3<Float>
        let color: SIMD4<Float>
        let uv0: SIMD2<Float>
        let uv1: SIMD2<Float>
        let uv2: SIMD2<Float>
        let uv3: SIMD2<Float>
        let uv4: SIMD2<Float>
        let uv5: SIMD2<Float>
        let uv6: SIMD2<Float>
        let uv7: SIMD2<Float>

        func uv(_ index: Int) -> SIMD2<Float> {
            switch index {
            case 0: uv0
            case 1: uv1
            case 2: uv2
            case 3: uv3
            case 4: uv4
            case 5: uv5
            case 6: uv6
            case 7: uv7
            default: .zero
            }
        }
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
        fileprivate let vertices: [Vertex]
        fileprivate let draws: [Draw]
        fileprivate let bounds: [Bounds]
        fileprivate let colors: [SIMD4<UInt8>]
        fileprivate let materials: [PhotoMaterial?]
        fileprivate let materialUVSets: [[Int]]
        fileprivate let nativeUVRemaps: [[Int: Int]]
        let uvBakes: [[UVBake]]
    }

    /// A texture coordinate mapping baked into a native UV slot of one primitive.
    struct UVBake: Equatable, Sendable {
        let texCoord: Int
        let transform: PhotoTextureTransform
        let slot: Int
    }

    enum Failure: LocalizedError {
        case invalidGeometry

        var errorDescription: String? { "此VRM的网格无法在3D视口显示。" }
    }

    private var model: ModelEntity?
    private var mesh: LowLevelMesh?
    private var draws: [Draw] = []
    private var bounds: [Bounds] = []
    private var pickingShapes: [ShapeResource] = []
    private var colors: [SIMD4<UInt8>] = []
    private var materials: [PhotoMaterial?] = []
    private var materialUVSets: [[Int]] = []
    private var nativeUVRemaps: [[Int: Int]] = []
    private var uvBakes: [[UVBake]] = []
    private enum TextureUse: Hashable {
        case color, opacity
        case emission(factor: SIMD3<Float>)
        case cutout(factor: Float, cutoff: Float)
        case normal(scale: Float)

        var isCutout: Bool {
            if case .cutout = self { return true }
            return false
        }

        var semantic: TextureResource.Semantic {
            switch self {
            case .color, .emission: .color
            case .opacity, .cutout: .raw
            case .normal: PhysicallyBasedMaterial.Normal.textureSemantic
            }
        }
    }
    private struct TextureKey: Hashable {
        let image: ObjectIdentifier
        let usage: TextureUse
    }
    private var textureResources: [TextureKey: TextureResource] = [:]

    #if BALLOONBOX_OFFSCREEN
    var modelEntities: [ModelEntity] { model.map { [$0] } ?? [] }
    var allocatedMesh: LowLevelMesh? { mesh }

    struct NativeMaterialDiagnostic: Equatable, Sendable {
        enum Kind: String, Sendable { case simple, physicallyBased, unlit, other }
        enum Alpha: String, Sendable { case opaque, blend, mask, unknown }

        let index: Int
        let kind: Kind
        let textureSize: SIMD2<Int>?
        let uvIndex: Int?
        let wrapS: String?
        let wrapT: String?
        let minFilter: String?
        let magFilter: String?
        let tintAlpha: Float?
        let opacityTextureSize: SIMD2<Int>?
        let opacityScale: Float?
        let alpha: Alpha
        let alphaThreshold: Float?
        let sourceHasToon: Bool
        let unsupportedUVSets: [Int]
    }

    /// Describes the materials currently assigned to the live RealityKit ModelComponent.
    var nativeMaterialDiagnostics: [NativeMaterialDiagnostic] {
        guard let current = model?.model else { return [] }
        return current.materials.enumerated().map { index, material in
            if let pbr = material as? PhysicallyBasedMaterial {
                let base = pbr.baseColor
                let texture = base.texture
                let opacity: PhysicallyBasedMaterial.Opacity?
                switch pbr.blending {
                case .opaque: opacity = nil
                case .transparent(let value): opacity = value
                @unknown default: opacity = nil
                }
                let opacityTexture = opacity?.texture
                let sampler = texture?.sampler
                let modes = sampler.map { value in
                    value.access { descriptor in
                        (String(describing: descriptor.sAddressMode), String(describing: descriptor.tAddressMode),
                         String(describing: descriptor.minFilter), String(describing: descriptor.magFilter))
                    }
                }
                let alpha: NativeMaterialDiagnostic.Alpha
                if pbr.opacityThreshold != nil {
                    alpha = .mask
                } else {
                    switch pbr.blending {
                    case .opaque: alpha = .opaque
                    case .transparent: alpha = .blend
                    @unknown default: alpha = .unknown
                    }
                }
                let tintAlpha = base.tint.usingColorSpace(.deviceRGB)?.alphaComponent
                let hasToon = materials.indices.contains(index) && materials[index]?.toon != nil
                return NativeMaterialDiagnostic(index: index, kind: .physicallyBased,
                    textureSize: texture.map { SIMD2($0.resource.width, $0.resource.height) }, uvIndex: texture?.uvIndex,
                    wrapS: modes?.0, wrapT: modes?.1, minFilter: modes?.2, magFilter: modes?.3,
                    tintAlpha: tintAlpha.map(Float.init),
                    opacityTextureSize: opacityTexture.map { SIMD2($0.resource.width, $0.resource.height) },
                    opacityScale: opacity?.scale, alpha: alpha, alphaThreshold: pbr.opacityThreshold,
                    sourceHasToon: hasToon, unsupportedUVSets: unsupportedUVSets(for: index))
            }
            if material is SimpleMaterial {
                return NativeMaterialDiagnostic(index: index, kind: .simple, textureSize: nil, uvIndex: nil,
                    wrapS: nil, wrapT: nil, minFilter: nil, magFilter: nil, tintAlpha: nil,
                    opacityTextureSize: nil, opacityScale: nil, alpha: .opaque, alphaThreshold: nil,
                    sourceHasToon: false, unsupportedUVSets: [])
            }
            if material is UnlitMaterial {
                return NativeMaterialDiagnostic(index: index, kind: .unlit, textureSize: nil, uvIndex: nil,
                    wrapS: nil, wrapT: nil, minFilter: nil, magFilter: nil, tintAlpha: nil,
                    opacityTextureSize: nil, opacityScale: nil, alpha: .opaque, alphaThreshold: nil,
                    sourceHasToon: false, unsupportedUVSets: [])
            }
            return NativeMaterialDiagnostic(index: index, kind: .other, textureSize: nil, uvIndex: nil,
                wrapS: nil, wrapT: nil, minFilter: nil, magFilter: nil, tintAlpha: nil,
                opacityTextureSize: nil, opacityScale: nil, alpha: .unknown, alphaThreshold: nil,
                sourceHasToon: false, unsupportedUVSets: [])
        }
    }
    #endif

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
        var materials: [PhotoMaterial?] = []
        var materialUVSets: [[Int]] = []
        var nativeUVRemaps: [[Int: Int]] = []
        var uvBakes: [[UVBake]] = []
        var indexOffset = 0
        for part in parts {
            try Task.checkCancellation()
            let source = part.mesh
            guard !source.positions.isEmpty, !source.indices.isEmpty, source.indices.count.isMultiple(of: 3),
                  source.indices.allSatisfy({ Int($0) < source.positions.count }),
                  source.positions.count <= Int(UInt32.max) - vertices.count,
                  source.indices.count <= Int.max / MemoryLayout<UInt32>.stride - indexOffset,
                  finite(part.position), finite(part.size), valid(part.orientation) else { throw Failure.invalidGeometry }
            guard source.texcoords.values.allSatisfy({ $0.count == source.positions.count && $0.allSatisfy(finite) }),
                  source.vertexColors.map({ $0.count == source.positions.count && $0.allSatisfy(finite) }) ?? true else {
                throw Failure.invalidGeometry
            }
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
            var uvRemap: [Int: Int] = [:]
            let primaryTexture = part.material?.baseColorTexture ?? part.material?.emission?.texture
                ?? (part.material?.isOutlineHull == false ? part.material?.normalMap?.texture : nil)
            if let sourceSet = primaryTexture?.texCoord,
               !(0...7).contains(sourceSet), source.texcoords[sourceSet] != nil {
                // RealityKit exposes UV0 through UV7. Each uploaded primitive
                // owns distinct vertices, so a higher source set can be mapped
                // to UV0 for this primitive without changing the shared mesh.
                uvRemap[sourceSet] = 0
            }
            // Select the source channels once per primitive, before packing its vertices.
            let remappedSet = uvRemap.first(where: { $0.value == 0 })?.key
            var channels: [[SIMD2<Float>]?] = (0...7).map { source.texcoords[$0] }
            channels[0] = channels[0] ?? remappedSet.flatMap { source.texcoords[$0] }
            let bakes = transformBakes(part.material, texcoords: source.texcoords, remap: uvRemap)
            let animation = part.material?.toon?.uvAnimation
            let displacement = part.material?.uvDisplacement ?? .zero
            var bakeWeights: [Float]?
            if displacement != .zero, let animation, let mask = animation.mask,
               let maskUVs = source.texcoords[mask.texCoord] {
                bakeWeights = maskUVs.map { animation.weight(at: $0) }
            }
            for bake in bakes {
                // The affine transform is applied in glTF space, before the V flip in nativeUV.
                if displacement != .zero, let animation, let uvs = source.texcoords[bake.texCoord] {
                    channels[bake.slot] = uvs.enumerated().map { index, uv in
                        let moved = animation.coordinates(uv, transform: bake.transform, displacement: displacement,
                                                          weight: bakeWeights?[index] ?? 1)
                        return moved.1 ? moved.0 : bake.transform.apply(moved.0)
                    }
                } else {
                    channels[bake.slot] = source.texcoords[bake.texCoord]?.map { bake.transform.apply($0) }
                }
            }
            let tangentBasis = tangentFrame(for: part, positions: positions, normals: normals,
                                            rotation: thisRotation, negativeScale: negativeScale, reversed: reversed)
            let vertexColors = source.vertexColors
            for vertex in positions.indices {
                vertices.append(Vertex(
                    position: positions[vertex], normal: normals[vertex],
                    tangent: tangentBasis.tangents[vertex], bitangent: tangentBasis.bitangents[vertex],
                    color: vertexColors?[vertex] ?? .one,
                    uv0: nativeUV(channels[0]?[vertex]), uv1: nativeUV(channels[1]?[vertex]),
                    uv2: nativeUV(channels[2]?[vertex]), uv3: nativeUV(channels[3]?[vertex]),
                    uv4: nativeUV(channels[4]?[vertex]), uv5: nativeUV(channels[5]?[vertex]),
                    uv6: nativeUV(channels[6]?[vertex]), uv7: nativeUV(channels[7]?[vertex])))
            }
            draws.append(Draw(vertexRange: range, indices: source.indices, indexOffset: indexOffset, reverseWinding: reversed))
            bounds.append(Bounds(lower: low, upper: high))
            colors.append(part.color)
            var nativeMaterial = part.material
            nativeMaterial?.uvDisplacement = .zero // The native mesh already contains this frame's UVs.
            materials.append(nativeMaterial)
            materialUVSets.append(source.texcoords.keys.sorted())
            nativeUVRemaps.append(uvRemap)
            uvBakes.append(bakes)
            indexOffset += source.indices.count
        }
        return PreparedFrame(vertices: vertices, draws: draws, bounds: bounds, colors: colors, materials: materials,
                             materialUVSets: materialUVSets, nativeUVRemaps: nativeUVRemaps, uvBakes: uvBakes)
    }

    /// One native slot per distinct (texCoord, transform) of the base colour, emission and normal textures.
    fileprivate nonisolated static func transformBakes(_ material: PhotoMaterial?, texcoords: [Int: [SIMD2<Float>]],
                                                       remap: [Int: Int]) -> [UVBake] {
        var used = Set(texcoords.keys.filter { (0...7).contains($0) }).union(remap.values)
        var bakes: [UVBake] = []
        let normalTexture = material?.isOutlineHull == true ? nil : material?.normalMap?.texture
        if material?.toon?.uvAnimation != nil {
            // Every sampled texture gets its own mapping. The three PBR maps fit even when the file
            // supplies eight or more source sets. Unused native channels need not keep their source set.
            for texture in [material?.baseColorTexture, material?.emission?.texture, normalTexture] {
                guard let texture, texcoords[texture.texCoord] != nil,
                      !bakes.contains(where: { $0.texCoord == texture.texCoord && $0.transform == texture.transform }) else { continue }
                bakes.append(UVBake(texCoord: texture.texCoord, transform: texture.transform, slot: bakes.count))
            }
            return bakes
        }
        for texture in [material?.baseColorTexture, material?.emission?.texture, normalTexture] {
            guard let texture, texture.transform != .identity, texcoords[texture.texCoord] != nil,
                  !bakes.contains(where: { $0.texCoord == texture.texCoord && $0.transform == texture.transform }),
                  let slot = (0...7).first(where: { !used.contains($0) }) else { continue }
            used.insert(slot)
            bakes.append(UVBake(texCoord: texture.texCoord, transform: texture.transform, slot: slot))
        }
        return bakes
    }

    private nonisolated static func tangentFrame(
        for part: PhotoObject, positions: [SIMD3<Float>], normals: [SIMD3<Float>],
        rotation: simd_quatf, negativeScale: Bool, reversed: Bool
    ) -> (tangents: [SIMD3<Float>], bitangents: [SIMD3<Float>]) {
        let source = part.mesh
        var tangents = [SIMD3<Float>]()
        var bitangents = [SIMD3<Float>]()
        tangents.reserveCapacity(positions.count)
        bitangents.reserveCapacity(positions.count)
        if let normalMap = part.material?.normalMap, !(part.material?.isOutlineHull ?? false) {
            let validSize = !part.size.indices.contains(where: { part.size[$0] == 0 })
            if let authored = source.tangents, authored.count == positions.count, validSize {
                for vertex in positions.indices {
                    let normal = normals[vertex]
                    let raw = authored[vertex]
                    let turned = rotation.act(SIMD3(raw.x, raw.y, raw.z) * part.size)
                    let orthogonal = turned - simd_dot(normal, turned) * normal
                    let length = simd_length(orthogonal)
                    let tangent = length.isFinite && length > 0 ? orthogonal / length : fallbackTangent(for: normal)
                    let handedness: Float = (raw.w < 0) != negativeScale ? -1 : 1
                    tangents.append(tangent)
                    bitangents.append(simd_cross(normal, tangent) * handedness)
                }
                return (tangents, bitangents)
            }
            let posed = PhotoMesh(positions: positions, indices: source.indices, normals: normals,
                                  texcoords: source.texcoords, reversesWinding: reversed)
            if let derived = posed.shadingTangents(texCoord: normalMap.texture.texCoord,
                                                   transform: normalMap.texture.transform) {
                for vertex in positions.indices {
                    let normal = normals[vertex]
                    let raw = derived[vertex]
                    let along = SIMD3(raw.x, raw.y, raw.z)
                    let orthogonal = along - simd_dot(normal, along) * normal
                    let length = simd_length(orthogonal)
                    if length.isFinite && length > 0, raw.w.isFinite {
                        let tangent = orthogonal / length
                        tangents.append(tangent)
                        bitangents.append(simd_cross(normal, tangent) * (raw.w < 0 ? -1 : 1))
                    } else {
                        let tangent = fallbackTangent(for: normal)
                        tangents.append(tangent)
                        bitangents.append(simd_cross(normal, tangent))
                    }
                }
                return (tangents, bitangents)
            }
        }
        for normal in normals {
            let tangent = fallbackTangent(for: normal)
            tangents.append(tangent)
            bitangents.append(simd_cross(normal, tangent))
        }
        return (tangents, bitangents)
    }

    private nonisolated static func fallbackTangent(for normal: SIMD3<Float>) -> SIMD3<Float> {
        let axis: SIMD3<Float> = abs(normal.y) < 0.99 ? [0, 1, 0] : [1, 0, 0]
        return unit(simd_cross(axis, normal))
    }

    /// Deliver local geometry independently of the root's current workspace placement.
    func applyGeometry(_ frame: PreparedFrame) throws {
        if let mesh, let model, draws == frame.draws {
            writeVertices(frame.vertices, to: mesh)
            if frame.colors != colors || frame.materials != materials || frame.materialUVSets != materialUVSets ||
                frame.nativeUVRemaps != nativeUVRemaps || frame.uvBakes != uvBakes {
                model.model?.materials = try frame.materials.enumerated().map { index, source in
                    try source.map { try makeMaterial($0, uvSets: Set(frame.materialUVSets[index]),
                                                      remap: frame.nativeUVRemaps[index], bakes: frame.uvBakes[index],
                                                      includeNormalMap: true) }
                        ?? material(frame.colors[index])
                }
            }
            if frame.bounds != bounds { setMeshParts(frame, for: mesh) }
        } else {
            let vertexLayout = LowLevelMesh.Layout(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)
            let attributes: [LowLevelMesh.Attribute] = [
                .init(semantic: .position, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.position) ?? 0),
                .init(semantic: .normal, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.normal) ?? 16),
                .init(semantic: .tangent, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.tangent) ?? 32),
                .init(semantic: .bitangent, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.bitangent) ?? 48),
                .init(semantic: .color, format: .float4, offset: MemoryLayout<Vertex>.offset(of: \.color) ?? 64),
                .init(semantic: .uv0, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.uv0) ?? 80),
                .init(semantic: .uv1, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.uv1) ?? 88),
                .init(semantic: .uv2, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.uv2) ?? 96),
                .init(semantic: .uv3, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.uv3) ?? 104),
                .init(semantic: .uv4, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.uv4) ?? 112),
                .init(semantic: .uv5, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.uv5) ?? 120),
                .init(semantic: .uv6, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.uv6) ?? 128),
                .init(semantic: .uv7, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.uv7) ?? 136)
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
            let nativeMaterials = try frame.materials.enumerated().map { index, source in
                try source.map { try makeMaterial($0, uvSets: Set(frame.materialUVSets[index]),
                                                  remap: frame.nativeUVRemaps[index], bakes: frame.uvBakes[index],
                                                  includeNormalMap: true) }
                    ?? material(frame.colors[index])
            }
            let replacement = ModelEntity(mesh: try MeshResource(from: fresh), materials: nativeMaterials)
            replacement.name = "VRM"
            model?.removeFromParent()
            root.addChild(replacement)
            model = replacement
            mesh = fresh
            draws = frame.draws
        }
        updatePickingBounds(frame.bounds)
        colors = frame.colors
        materials = frame.materials
        materialUVSets = frame.materialUVSets
        nativeUVRemaps = frame.nativeUVRemaps
        uvBakes = frame.uvBakes
    }

    private func updatePickingBounds(_ newBounds: [Bounds]) {
        guard newBounds != bounds else { return }
        let shapes = newBounds.enumerated().map { index, part in
            if bounds.indices.contains(index), bounds[index] == part {
                return pickingShapes[index]
            }
            let extent = part.upper - part.lower
            let center = part.lower + extent / 2
            return ShapeResource.generateBox(size: simd_max(extent, .init(repeating: 0.002))).offsetBy(translation: center)
        }
        root.components.set(CollisionComponent(shapes: shapes, filter: .pickingOnly))
        pickingShapes = shapes
        bounds = newBounds
    }

    #if BALLOONBOX_OFFSCREEN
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
                    normals: actualVertices.map(\.normal),
                    texcoords: Dictionary(uniqueKeysWithValues: (0..<8).map { set in
                        (set, actualVertices.map { $0.uv(set) })
                    }), vertexColors: actualVertices.map(\.color)))
            }
        }
        return output
    }
    #endif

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

    func makeMaterial(_ source: PhotoMaterial, uvSets: Set<Int>, remap: [Int: Int],
                      bakes: [UVBake] = [], includeNormalMap: Bool = false) throws -> any Material {
        func nativeIndex(_ texture: PhotoTexture) -> Int {
            bakes.first { $0.texCoord == texture.texCoord && $0.transform == texture.transform }?.slot
                ?? remap[texture.texCoord] ?? texture.texCoord
        }
        var material = PhysicallyBasedMaterial()
        let usableBaseTexture = source.baseColorTexture.flatMap { uvSets.contains($0.texCoord) ? $0 : nil }
        let nativeUV = usableBaseTexture.map(nativeIndex)
        let texture = try usableBaseTexture.map { try nativeTexture($0, usage: .color, nativeUVIndex: nativeUV) }
        var factor = source.baseColorFactor
        let opacityScale = source.alphaMode == .opaque ? 1 : factor.w
        if source.alphaMode == .opaque { factor.w = 1 }
        guard factor.indices.allSatisfy({ factor[$0].isFinite }) else { throw Failure.invalidGeometry }
        let colorSpace = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let components = [factor.x, factor.y, factor.z, factor.w].map(CGFloat.init)
        guard let cgColor = CGColor(colorSpace: colorSpace, components: components),
              let tint = NSColor(cgColor: cgColor) else { throw Failure.invalidGeometry }
        // glTF alpha is separate from base RGB in RealityKit's PBR API. Feed
        // The color texture carries RGB only; both forms of opacity travel in a linear data texture.
        var baseTint = tint
        if source.alphaMode != .opaque {
            baseTint = NSColor(cgColor: CGColor(colorSpace: colorSpace,
                components: [CGFloat(factor.x), CGFloat(factor.y), CGFloat(factor.z), 1])!)!
        }
        material.baseColor = .init(tint: baseTint, texture: texture)
        if let emission = source.emission {
            if let map = emission.texture {
                let nativeUV = nativeIndex(map)
                if uvSets.contains(map.texCoord), (0...7).contains(nativeUV) {
                    let texture = try nativeTexture(map, usage: .emission(factor: emission.factor), nativeUVIndex: nativeUV)
                    material.emissiveColor = .init(texture: texture)
                    material.emissiveIntensity = 1
                }
            } else {
                let factor = emission.factor
                let components: [CGFloat] = [CGFloat(factor.x), CGFloat(factor.y), CGFloat(factor.z), 1]
                guard let color = CGColor(colorSpace: colorSpace, components: components),
                      let tint = NSColor(cgColor: color) else { throw Failure.invalidGeometry }
                material.emissiveColor = .init(color: tint)
                material.emissiveIntensity = 1
            }
        }
        if includeNormalMap, !source.isOutlineHull, let normalMap = source.normalMap,
           uvSets.contains(normalMap.texture.texCoord) {
            let nativeUV = nativeIndex(normalMap.texture)
            if (0...7).contains(nativeUV) {
                let texture = try nativeTexture(normalMap.texture, usage: .normal(scale: normalMap.scale), nativeUVIndex: nativeUV)
                material.normal = .init(texture: texture)
            }
        }
        material.faceCulling = source.doubleSided ? .none : .back
        switch source.alphaMode {
        case .opaque:
            material.blending = .opaque
            material.opacityThreshold = nil
        case .mask:
            // RealityKit still blends fractional alpha after its cutoff. Use binary texel coverage
            // so the surviving parts remain opaque. The color sampler keeps its authored filter.
            let cutout = TextureUse.cutout(factor: opacityScale, cutoff: source.alphaCutoff)
            let opacityTexture = try usableBaseTexture.map { try nativeTexture($0, usage: cutout, nativeUVIndex: nativeUV) }
            let coverage: Float = opacityTexture != nil || opacityScale >= source.alphaCutoff ? 1 : 0
            material.blending = .transparent(opacity: .init(scale: coverage, texture: opacityTexture))
            material.opacityThreshold = source.alphaCutoff
        case .blend:
            let opacityTexture = try usableBaseTexture.map { try nativeTexture($0, usage: .opacity, nativeUVIndex: nativeUV) }
            material.blending = .transparent(opacity: .init(scale: opacityScale, texture: opacityTexture))
            material.opacityThreshold = nil
        }
        // RealityKit has no built-in VRM MToon surface model. Keep the authored
        // base color, texture, alpha behavior, and vertex color in native PBR.
        return material
    }

    private func nativeTexture(_ source: PhotoTexture, usage: TextureUse,
                               nativeUVIndex: Int? = nil) throws -> MaterialParameters.Texture {
        let key = TextureKey(image: ObjectIdentifier(source.image), usage: usage)
        let resource: TextureResource
        if let cached = textureResources[key] {
            resource = cached
        } else {
            let image = switch usage {
            case .color: try source.image.colorImage()
            case .emission(let factor): try source.image.emissionImage(factor: factor)
            case .opacity: try source.image.opacityImage()
            case .cutout(let factor, let cutoff): try source.image.opacityImage(cutout: (factor, cutoff))
            case .normal(let scale): try normalImage(from: source.image, scale: scale)
            }
            let created = try TextureResource(image: image, withName: nil, options: .init(semantic: usage.semantic))
            textureResources[key] = created
            resource = created
        }
        var sampler = MaterialParameters.Texture.Sampler()
        sampler.modify { descriptor in
            descriptor.sAddressMode = nativeAddressMode(source.wrapS)
            descriptor.tAddressMode = nativeAddressMode(source.wrapT)
            let useNearest = usage.isCutout || source.filter == .nearest
            let filter: MTLSamplerMinMagFilter = useNearest ? .nearest : .linear
            descriptor.minFilter = filter
            descriptor.magFilter = filter
            descriptor.mipFilter = usage.isCutout ? .notMipmapped : (useNearest ? .nearest : .linear)
        }
        var texture = MaterialParameters.Texture(resource, sampler: sampler)
        texture.uvIndex = nativeUVIndex ?? source.texCoord
        return texture
    }

    private func normalImage(from image: PhotoTextureImage, scale: Float) throws -> CGImage {
        var bytes = image.straightRGBABytes()
        if scale != 1 {
            for offset in stride(from: 0, to: bytes.count, by: 4) {
                let nx = (Float(bytes[offset]) / 255 * 2 - 1) * scale
                let ny = (Float(bytes[offset + 1]) / 255 * 2 - 1) * scale
                let nz = Float(bytes[offset + 2]) / 255 * 2 - 1
                let vector = SIMD3(nx, ny, nz)
                let length = simd_length(vector)
                let unit = length.isFinite && length > 0 ? vector / length : SIMD3<Float>(0, 0, 1)
                bytes[offset] = UInt8(min(255, max(0, Int(((unit.x * 0.5 + 0.5) * 255).rounded()))))
                bytes[offset + 1] = UInt8(min(255, max(0, Int(((unit.y * 0.5 + 0.5) * 255).rounded()))))
                bytes[offset + 2] = UInt8(min(255, max(0, Int(((unit.z * 0.5 + 0.5) * 255).rounded()))))
                bytes[offset + 3] = 255
            }
        }
        let row = image.width * 4
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.linearSRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData),
              let result = CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: row, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw Failure.invalidGeometry
        }
        return result
    }

    private func nativeAddressMode(_ mode: PhotoTexture.Wrap) -> MTLSamplerAddressMode {
        switch mode {
        case .clamped: .clampToEdge
        case .mirrored: .mirrorRepeat
        case .repeated: .repeat
        }
    }

    #if BALLOONBOX_OFFSCREEN
    private func unsupportedUVSets(for materialIndex: Int) -> [Int] {
        guard materials.indices.contains(materialIndex), let source = materials[materialIndex] else { return [] }
        let available = Set(materialUVSets[materialIndex])
        return source.textureCoordinateSets.filter { !(0...7).contains($0) || !available.contains($0) }
    }
    #endif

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

    private nonisolated static func nativeUV(_ coordinate: SIMD2<Float>?) -> SIMD2<Float> {
        // RealityKit samples a CGImage upload from the lower-left; glTF's image origin is upper-left.
        guard let coordinate, finite(coordinate) else { return .zero }
        return [coordinate.x, 1 - coordinate.y]
    }

    private nonisolated static func finite(_ values: SIMD3<Float>) -> Bool {
        values.x.isFinite && values.y.isFinite && values.z.isFinite
    }

    private nonisolated static func finite(_ values: SIMD2<Float>) -> Bool {
        values.x.isFinite && values.y.isFinite
    }

    private nonisolated static func finite(_ values: SIMD4<Float>) -> Bool {
        values.x.isFinite && values.y.isFinite && values.z.isFinite && values.w.isFinite
    }

    private nonisolated static func valid(_ quaternion: simd_quatf) -> Bool {
        let length = simd_length(quaternion.vector)
        return length.isFinite && length > 0
    }
}
