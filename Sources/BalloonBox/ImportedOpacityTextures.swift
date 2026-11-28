import Foundation
import Metal
import RealityKit
import SceneKit.ModelIO
import simd

@MainActor
enum ImportedOpacityTextures {
    struct PartKey: Hashable {
        let entity: ObjectIdentifier
        let model: String
        let part: String
    }

    struct Coverage {
        let texture: PhotoTexture
        let fullyOpaque: Bool
    }

    private struct Part {
        let key: PartKey
        let mesh: MeshResource.Part
        let texture: MaterialParameters.Texture?
        let placement: Placement?
    }

    private struct Source {
        let vertices: SCNGeometrySource
        let uv: SCNGeometrySource
        let element: SCNGeometryElement
        let material: SCNMaterialProperty?
        var cutout: MDLTexture? = nil
        var placement: Placement? = nil
    }

    private struct Placement {
        let path: [String]
        let transform: simd_float4x4

        init?(ancestors: [String], transform: simd_float4x4) {
            let path = ancestors.reversed().drop(while: \.isEmpty)
            guard !path.isEmpty, !path.contains(where: \.isEmpty) else { return nil }
            self.path = Array(path)
            self.transform = transform
        }

        func identifies(_ other: Placement) -> Bool {
            guard path == other.path else { return false }
            for column in 0..<4 {
                for row in 0..<4 {
                    let a = transform[column][row], b = other.transform[column][row]
                    // The importers concatenate the same USD transforms in different float order.
                    guard a.isFinite, b.isFinite, abs(a - b) <= 4 * max(a.ulp, b.ulp) else { return false }
                }
            }
            return true
        }
    }

    private static func placement(of node: Entity) -> Placement? {
        var path: [String] = []
        var current: Entity? = node
        while let ancestor = current {
            path.append(ancestor.name)
            current = ancestor.parent
        }
        return Placement(ancestors: path, transform: node.transformMatrix(relativeTo: nil))
    }

    private static func placement(of node: SCNNode) -> Placement? {
        var path: [String] = []
        var current: SCNNode? = node
        while let ancestor = current {
            path.append(ancestor.name ?? "")
            current = ancestor.parent
        }
        return Placement(ancestors: path, transform: node.simdWorldTransform)
    }

    static func read(from url: URL, model: Entity) async throws -> [PartKey: Coverage] {
        var pending = [model]
        var parts: [Part] = []
        while let node = pending.popLast() {
            pending.append(contentsOf: node.children)
            guard let component = node.components[ModelComponent.self] else { continue }
            let placement = placement(of: node)
            for mesh in component.mesh.contents.models {
                for part in mesh.parts {
                    guard component.materials.indices.contains(part.materialIndex),
                          let material = component.materials[part.materialIndex] as? PhysicallyBasedMaterial,
                          material.baseColor.texture == nil else { continue }
                    let key = PartKey(entity: ObjectIdentifier(node), model: mesh.id, part: part.id)
                    let threshold = material.opacityThreshold ?? 0
                    switch material.blending {
                    case .opaque where threshold > 0 && threshold <= 1 && material.baseColor.tint.alphaComponent == 1:
                        parts.append(Part(key: key, mesh: part, texture: nil, placement: placement))
                    case .transparent(let opacity) where threshold <= 0:
                        guard let texture = opacity.texture, texture.uvIndex == 0,
                              texture.resource.pixelFormat == .rgba8Unorm else { continue }
                        let swizzle = texture.swizzle
                        guard swizzle.red == .red, swizzle.green == .green,
                              swizzle.blue == .blue, swizzle.alpha == .alpha else { continue }
                        parts.append(Part(key: key, mesh: part, texture: texture, placement: placement))
                    default: continue
                    }
                }
            }
        }
        guard !parts.isEmpty, let scene = try? SCNScene(url: url) else { return [:] }
        var sources: [Source] = []
        scene.rootNode.enumerateChildNodes { node, _ in
            guard let geometry = node.geometry, geometry.elements.count == geometry.materials.count,
                  let vertices = geometry.sources(for: .vertex).first,
                  let uv = geometry.sources(for: .texcoord).first,
                  vertices.usesFloatComponents, vertices.bytesPerComponent == 4, vertices.componentsPerVector == 3,
                  uv.usesFloatComponents, uv.bytesPerComponent == 4, uv.componentsPerVector == 2 else { return }
            let placement = placement(of: node)
            for (element, material) in zip(geometry.elements, geometry.materials) where element.primitiveType == .triangles {
                sources.append(Source(vertices: vertices, uv: uv, element: element, material: material.transparent,
                                      placement: placement))
            }
        }

        var result: [PartKey: Coverage] = [:]
        var cutouts: [Source]?
        for part in parts {
            try Task.checkCancellation()
            var matches = sources.filter { matchesGeometry(part.mesh, source: $0) }
            if matches.count > 1, let placement = part.placement {
                matches = matches.filter { source in
                    source.placement.map { placement.identifies($0) } == true
                }
            }
            guard matches.count == 1, let material = matches.first?.material,
                  material.contents is URL, material.mappingChannel == 0,
                  SCNMatrix4EqualToMatrix4(material.contentsTransform, SCNMatrix4Identity),
                  let lane = channel(material.textureComponents) else { continue }
            if let texture = part.texture {
                if let coverage = try? await read(texture, channel: lane) { result[part.key] = coverage }
            } else if material.textureComponents == .alpha {
                if cutouts == nil { cutouts = readCutoutSources(from: url) }
                let matches = cutouts?.filter { matchesGeometry(part.mesh, source: $0) } ?? []
                if matches.count == 1, let texture = matches.first?.cutout {
                    result[part.key] = readCutout(texture, sampler: material)
                }
            }
        }
        try Task.checkCancellation()
        return result
    }

    private static func readCutoutSources(from url: URL) -> [Source] {
        let asset = MDLAsset(url: url)
        asset.loadTextures()
        var sources: [Source] = []
        for case let mesh as MDLMesh in asset.childObjects(of: MDLMesh.self) {
            let geometry = SCNGeometry(mdlMesh: mesh)
            guard let vertices = geometry.sources(for: .vertex).first,
                  let uv = geometry.sources(for: .texcoord).first,
                  vertices.usesFloatComponents, vertices.bytesPerComponent == 4, vertices.componentsPerVector == 3,
                  uv.usesFloatComponents, uv.bytesPerComponent == 4, uv.componentsPerVector == 2,
                  let submeshes = mesh.submeshes as? [MDLSubmesh], geometry.elements.count == submeshes.count else { continue }
            for (element, submesh) in zip(geometry.elements, submeshes) where element.primitiveType == .triangles {
                let opacity = submesh.material?.property(with: .opacity)?.textureSamplerValue?.texture
                sources.append(Source(vertices: vertices, uv: uv, element: element, material: nil, cutout: opacity))
            }
        }
        return sources
    }

    private static func readCutout(_ texture: MDLTexture, sampler: SCNMaterialProperty) -> Coverage? {
        func wrap(_ mode: SCNWrapMode) -> PhotoTexture.Wrap? {
            switch mode {
            case .clamp: .clamped
            case .repeat: .repeated
            case .mirror: .mirrored
            default: nil
            }
        }
        let (width, height) = (Int(texture.dimensions.x), Int(texture.dimensions.y))
        guard width > 0, height > 0, texture.channelCount == 4, texture.channelEncoding == .uInt8,
              let wrapS = wrap(sampler.wrapS), let wrapT = wrap(sampler.wrapT),
              sampler.minificationFilter == sampler.magnificationFilter,
              let raw = texture.texelDataWithTopLeftOrigin(), raw.count == width * height * 4 else { return nil }
        var rgba = raw
        var fullyOpaque = true
        // Model I/O exposes the alpha opacity map as a scalar repeated in RGBA.
        // The SceneKit graph must explicitly select alpha before using this raster.
        let isScalar = rgba.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for i in stride(from: 0, to: bytes.count, by: 4) {
                let sample = bytes[i + 3]
                guard bytes[i] == sample, bytes[i + 1] == sample, bytes[i + 2] == sample else { return false }
                fullyOpaque = fullyOpaque && sample == 255
                bytes[i] = 255
                bytes[i + 1] = 255
                bytes[i + 2] = 255
            }
            return true
        }
        guard isScalar, let image = PhotoTextureImage(width: width, height: height, straightRGBA: rgba) else { return nil }
        let photo = PhotoTexture(image: image, wrapS: wrapS, wrapT: wrapT,
                                 filter: sampler.minificationFilter == .nearest ? .nearest : .linear)
        return Coverage(texture: photo, fullyOpaque: fullyOpaque)
    }

    // The two loaders can renumber vertices. Compare the actual indexed corners
    // and UVs before borrowing a channel selection from the other importer.
    private static func matchesGeometry(_ part: MeshResource.Part, source: Source) -> Bool {
        guard let triangles = part.triangleIndices?.elements, let uv = part.textureCoordinates?.elements,
              source.element.primitiveCount == triangles.count / 3,
              source.element.bytesPerIndex == 4 else { return false }
        let positions = part.positions.elements
        guard positions.count == uv.count else { return false }
        let vertices = source.vertices, texcoords = source.uv
        return source.element.data.withUnsafeBytes { indices in
            vertices.data.withUnsafeBytes { points in
                texcoords.data.withUnsafeBytes { texturePoints in
                    guard indices.count == triangles.count * 4 else { return false }
                    for corner in triangles.indices {
                        let native = Int(triangles[corner])
                        let authored = Int(indices.loadUnaligned(fromByteOffset: corner * 4, as: UInt32.self))
                        let p = vertices.dataOffset + authored * vertices.dataStride
                        let t = texcoords.dataOffset + authored * texcoords.dataStride
                        guard positions.indices.contains(native), p + 12 <= points.count, t + 8 <= texturePoints.count,
                              positions[native] == SIMD3(points.loadUnaligned(fromByteOffset: p, as: Float.self),
                                                         points.loadUnaligned(fromByteOffset: p + 4, as: Float.self),
                                                         points.loadUnaligned(fromByteOffset: p + 8, as: Float.self)),
                              SIMD2(uv[native].x, 1 - uv[native].y) ==
                              SIMD2(texturePoints.loadUnaligned(fromByteOffset: t, as: Float.self),
                                    texturePoints.loadUnaligned(fromByteOffset: t + 4, as: Float.self)) else { return false }
                    }
                    return true
                }
            }
        }
    }

    private static func channel(_ mask: SCNColorMask) -> Int? {
        switch mask {
        case .red: 0
        case .green: 1
        case .blue: 2
        case .alpha: 3
        default: nil
        }
    }

    private static func wrap(_ mode: MTLSamplerAddressMode) -> PhotoTexture.Wrap? {
        switch mode {
        case .clampToEdge: .clamped
        case .repeat: .repeated
        case .mirrorRepeat: .mirrored
        default: nil
        }
    }

    private static func read(_ slot: MaterialParameters.Texture, channel: Int) async throws -> Coverage? {
        let sampler = slot.sampler.access { (wrap($0.sAddressMode), wrap($0.tAddressMode), $0.minFilter, $0.magFilter) }
        guard let wrapS = sampler.0, let wrapT = sampler.1, sampler.2 == sampler.3,
              let device = MTLCreateSystemDefaultDevice() else { return nil }
        let resource = slot.resource
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
            width: resource.width, height: resource.height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderWrite
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        try await resource.copy(to: texture)
        let rowBytes = resource.width * 4
        var bytes = Data(count: rowBytes * resource.height)
        var fullyOpaque = true
        bytes.withUnsafeMutableBytes { buffer in
            texture.getBytes(buffer.baseAddress!, bytesPerRow: rowBytes,
                from: MTLRegionMake2D(0, 0, resource.width, resource.height), mipmapLevel: 0)
            for i in stride(from: 0, to: buffer.count, by: 4) {
                let a = buffer[i + channel]
                fullyOpaque = fullyOpaque && a == 255
                buffer[i] = 255
                buffer[i + 1] = 255
                buffer[i + 2] = 255
                buffer[i + 3] = a
            }
        }
        guard let image = PhotoTextureImage(width: resource.width, height: resource.height, straightRGBA: bytes) else { return nil }
        let sample = PhotoTexture(image: image, wrapS: wrapS, wrapT: wrapT,
                                  filter: sampler.2 == .nearest ? .nearest : .linear)
        return Coverage(texture: sample, fullyOpaque: fullyOpaque)
    }
}
