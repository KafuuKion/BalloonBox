import Foundation
import Metal
import RealityKit
import SceneKit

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
        let texture: MaterialParameters.Texture
    }

    private struct Source {
        let vertices: SCNGeometrySource
        let uv: SCNGeometrySource
        let element: SCNGeometryElement
        let material: SCNMaterialProperty
    }

    static func read(from url: URL, model: Entity) async throws -> [PartKey: Coverage] {
        var pending = [model]
        var parts: [Part] = []
        while let node = pending.popLast() {
            pending.append(contentsOf: node.children)
            guard let component = node.components[ModelComponent.self] else { continue }
            for mesh in component.mesh.contents.models {
                for part in mesh.parts {
                    guard component.materials.indices.contains(part.materialIndex),
                          let material = component.materials[part.materialIndex] as? PhysicallyBasedMaterial,
                          material.baseColor.texture == nil, (material.opacityThreshold ?? 0) <= 0,
                          case .transparent(let opacity) = material.blending, let texture = opacity.texture,
                          texture.uvIndex == 0, texture.resource.pixelFormat == .rgba8Unorm else { continue }
                    let swizzle = texture.swizzle
                    guard swizzle.red == .red, swizzle.green == .green,
                          swizzle.blue == .blue, swizzle.alpha == .alpha else { continue }
                    parts.append(Part(key: .init(entity: ObjectIdentifier(node), model: mesh.id, part: part.id),
                                      mesh: part, texture: texture))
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
            for (element, material) in zip(geometry.elements, geometry.materials) where element.primitiveType == .triangles {
                sources.append(Source(vertices: vertices, uv: uv, element: element, material: material.transparent))
            }
        }

        var result: [PartKey: Coverage] = [:]
        for part in parts {
            try Task.checkCancellation()
            let matches = sources.filter { matchesGeometry(part.mesh, source: $0) }
            guard matches.count == 1, let material = matches.first?.material,
                  material.contents is URL, material.mappingChannel == 0,
                  SCNMatrix4EqualToMatrix4(material.contentsTransform, SCNMatrix4Identity),
                  let lane = channel(material.textureComponents) else { continue }
            if let coverage = try? await read(part.texture, channel: lane) { result[part.key] = coverage }
        }
        try Task.checkCancellation()
        return result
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
