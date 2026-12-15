import Foundation
import simd

/// MToon outlines for both photography renderers.
///
/// MToon draws an outline as a second pass over the same mesh: each vertex moves out along its
/// normal and the pass culls front faces, so only the rim of the enlarged hull shows around the
/// silhouette. The hull keeps the surface's texture coordinates, alpha mode and owner, so depth,
/// occlusion and object layers treat it like any other part of the character.
extension PhotoObject {
    func outlineHull(in frame: PhotoCameraGeometry) -> PhotoObject? {
        guard let material, let outline = material.outline, !material.isOutlineHull,
              let normals = mesh.normals, normals.count == mesh.positions.count, mesh.indices.count >= 3,
              size.x != 0, size.y != 0, size.z != 0 else { return nil }
        let widthUV = outline.widthTexture.flatMap { mesh.texcoords[$0.texCoord] }
        let animation = material.uvDisplacement == .zero ? nil : material.toon?.uvAnimation
        // Original 0.x samples the width map in its vertex pass before the fragment UV animation.
        let animatedWidth = animation?.legacy == false ? animation : nil
        let maskUV = animatedWidth?.mask.flatMap { mesh.texcoords[$0.texCoord] }
        let channel = min(3, max(0, outline.widthChannel))
        let eye = SIMD3<Float>(frame.eye)
        let right = SIMD3<Float>(frame.right), up = SIMD3<Float>(frame.up), forward = SIMD3<Float>(frame.forward)
        // A fraction of the image height, in metres per metre of camera depth.
        let heightPerDepth = Float(frame.dimensions.y / frame.focal.y)

        var positions = mesh.positions
        var moved = [Bool](repeating: false, count: positions.count)
        for index in positions.indices {
            let local = mesh.positions[index]
            let worldNormal = orientation.act(normals[index] / size)
            let length = simd_length(worldNormal)
            guard length.isFinite, length > 0 else { continue }
            var width: Float = 1
            if let texture = outline.widthTexture, let uv = widthUV?[index] {
                // The vertex stage samples the texture's base level at the vertex.
                let moved = animatedWidth.map {
                    $0.coordinates(uv, transform: texture.transform, displacement: material.uvDisplacement,
                                   weight: $0.weight(at: maskUV?[index]))
                } ?? (uv, false)
                width = texture.sampleData(moved.0, transformed: moved.1)[channel]
            }
            guard width > 0 else { continue }
            let normal = worldNormal / length
            let offset: SIMD3<Float>
            switch outline.width {
            case .world(let metres):
                offset = normal * (metres * width)
            case .screen(let fraction, let scaledMaxDistance):
                let point = position + orientation.act(local * size)
                let depth = simd_dot(point - eye, forward)
                guard depth > Float(PhotoCameraGeometry.nearDepth) else { continue }
                let view = SIMD3(simd_dot(normal, right), simd_dot(normal, up), simd_dot(normal, forward))
                let planar = SIMD2(view.x, view.y)
                let planarLength = simd_length(planar)
                guard planarLength > 0 else { continue }
                // Normals facing the camera do not move, as in MToon.
                let fade = min(1, max(0, 1 - abs(view.z)))
                let scaledDepth = scaledMaxDistance.map { min(depth, $0) } ?? depth
                let metres = fraction * width * fade * scaledDepth * heightPerDepth
                let direction = planar / planarLength
                offset = (direction.x * right + direction.y * up) * metres
            }
            guard offset.x.isFinite, offset.y.isFinite, offset.z.isFinite, offset != .zero else { continue }
            positions[index] = local + orientation.inverse.act(offset) / size
            moved[index] = true
        }

        // A face whose width is zero at every corner, as where a width mask clears the face, adds no
        // outline. It would only coincide with the surface's own back face, so leave it out.
        var indices: [UInt32] = []
        indices.reserveCapacity(mesh.indices.count)
        for i in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            let corners = (Int(mesh.indices[i]), Int(mesh.indices[i + 1]), Int(mesh.indices[i + 2]))
            guard corners.0 < moved.count, corners.1 < moved.count, corners.2 < moved.count,
                  moved[corners.0] || moved[corners.1] || moved[corners.2] else { continue }
            indices += mesh.indices[i...(i + 2)]
        }
        guard !indices.isEmpty else { return nil }

        var hull = PhotoMesh(positions: positions, indices: indices, normals: normals)
        hull.texcoords = mesh.texcoords
        hull.vertexColors = mesh.vertexColors
        // Reversing the winding culls the faces that point toward the camera instead of away from it.
        hull.reversesWinding = !mesh.reversesWinding

        var pass = material
        pass.isOutlineHull = true
        pass.doubleSided = false
        pass.emission = nil
        pass.toon?.matcap = nil
        pass.toon?.rim = nil
        if pass.toon?.writesTransparentDepth == true, let queue = pass.toon?.transparentRenderQueue {
            // The outline pass follows the surface pass, so the surface's depth hides the hull behind it.
            pass.toon?.transparentRenderQueue = queue + 1
        }
        return PhotoObject(mesh: hull, position: position, size: size, orientation: orientation, color: color,
                           objectID: objectID, material: pass)
    }
}

/// Each outlined surface followed by its hull, which keeps the surface's draw order.
func photoObjectsWithOutlines(_ objects: [PhotoObject], frame: PhotoCameraGeometry) -> [PhotoObject] {
    // Hulls come only from here: a list that has one is already complete. The photoreal matte and its CPU
    // fallback receive the traced objects, hulls included.
    guard objects.contains(where: { $0.material?.outline != nil && $0.material?.isOutlineHull == false }),
          !objects.contains(where: { $0.material?.isOutlineHull == true }) else { return objects }
    var result: [PhotoObject] = []
    result.reserveCapacity(objects.count * 2)
    for object in objects {
        result.append(object)
        if let hull = object.outlineHull(in: frame) { result.append(hull) }
    }
    return result
}
