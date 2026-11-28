import CoreGraphics
import Foundation

/// Transparent photography pixels and their occupied rectangle, in camera pixel coordinates.
struct PhotoObjectLayer: Sendable {
    let image: CGImage
    let visibleBounds: CGRect?
    let visibleDepth: PhotoFrameDepth?

    func framed(_ framing: ObjectExportFraming) throws -> CGImage {
        guard framing == .tight else { return image }
        guard let visibleBounds else { throw PhotoObjectLayerError.noVisiblePixels }
        guard let cropped = image.cropping(to: visibleBounds) else {
            throw PhotoCheckError("无法按可见像素裁切导出图像。")
        }
        return cropped
    }
}

enum PhotoObjectLayerError: LocalizedError {
    case noVisiblePixels

    var errorDescription: String? {
        "所选物体在当前画幅中没有可见像素。可以选择「整画幅」。"
    }
}

enum ObjectExportFraming: String, CaseIterable, Sendable, Hashable {
    case canvas, tight

    var label: String { self == .canvas ? "整画幅" : "仅物体（紧裁）" }
}

/// Frozen camera, meshes and optional photo depth. A writer may render one object,
/// a set, or each object separately from the very same capture.
struct PhotoObjectLayerRenderer: Sendable {
    let objects: [PhotoObject]
    let camera: WorkspaceCamera
    let intrinsics: PhotoIntrinsics?
    let size: PhotoPreviewSize
    let lighting: PhotoLighting?
    let photoDepth: PhotoDepthSnapshot?
    private let occlusion: PhotoOcclusionSampling?
    private let occlusionPlate: LinearPhotoImage?

    init(objects: [PhotoObject], camera: WorkspaceCamera, intrinsics: PhotoIntrinsics?, size: PhotoPreviewSize,
         lighting: PhotoLighting?, photoDepth: PhotoDepthSnapshot?, photoColor: CGImage? = nil) throws {
        guard size.renderStorageBytes != nil else { throw PhotoCheckError("摄影画幅尺寸无效。") }
        self.objects = objects
        self.camera = camera
        self.intrinsics = intrinsics
        self.size = size
        self.lighting = lighting
        self.photoDepth = photoDepth
        let sampling = PhotoOcclusionSampling(map: photoDepth?.map, scale: photoDepth?.scale,
                                              width: size.width, height: size.height, edges: nil)
        occlusion = sampling
        if sampling != nil, let photoColor {
            occlusionPlate = try LinearPhotoImage(photoColor, width: size.width, height: size.height)
        } else {
            occlusionPlate = nil
        }
    }

    func render(_ ids: Set<UUID>, includesDepth: Bool = false) throws -> PhotoObjectLayer {
        let (width, height) = (size.width, size.height)
        let (selected, others) = objects.reduce(into: (selected: [PhotoObject](), others: [PhotoObject]())) { groups, object in
            if let id = object.objectID, ids.contains(id) { groups.selected.append(object) }
            else { groups.others.append(object) }
        }
        let renderedIDs = Set(selected.compactMap(\.objectID))
        guard !ids.isEmpty, renderedIDs == ids else { throw PhotoCheckError("部分所选物体没有可用的摄影网格。") }

        let foreground = try projectPhotoObjects(selected, camera: camera, intrinsics: intrinsics,
                                                 width: width, height: height, lighting: lighting)
        let occluders = others.isEmpty ? nil : try projectPhotoObjects(others, camera: camera, intrinsics: intrinsics,
                                                                      width: width, height: height, lighting: lighting)
        var result = LinearPhotoImage(width: width, height: height)
        var depth = includesDepth ? [Float](repeating: .infinity, count: width * height) : []
        var minX = width, minY = height, maxX = -1, maxY = -1

        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let index = y * width + x
                let objectDepth = foreground.cameraDepth[index]
                let transparent = foreground.fragments[index]
                guard objectDepth.isFinite || transparent != nil else { continue }
                let externalOpaque = occluders?.cameraDepth[index] ?? .infinity
                let opaqueLimit = min(objectDepth, externalOpaque)
                let fragments = ((transparent ?? []) + (occluders?.fragments[index] ?? []))
                    .filter { $0.depth > 0 && $0.depth < opaqueLimit }.sorted(by: Self.fartherFirst)
                func composite(plateDepth: Float) -> (color: SIMD4<Float>, depth: Float) {
                    let opaqueSelected = objectDepth < min(externalOpaque, plateDepth)
                    var color: SIMD4<Float> = opaqueSelected ? foreground.color[index] : .zero
                    var depth: Float = opaqueSelected ? objectDepth : .infinity
                    // Only selected fragments contribute color. Other translucent meshes are holdouts.
                    for fragment in fragments where fragment.depth < plateDepth {
                        let alpha = fragment.color.w
                        color *= 1 - alpha
                        if let id = fragment.objectID, ids.contains(id), alpha > 0 {
                            color += PhotoMaterial.premultiplied(LinearPhotoImage.fromLinearSRGBA(fragment.color))
                            depth = min(depth, fragment.depth)
                        }
                    }
                    return (color, depth)
                }

                let center = photoDepth?.cameraDepth(x: x, y: y, width: width, height: height) ?? .infinity
                let covered = edgePixel(x: x, y: y, center: center, opaqueDepth: objectDepth,
                                        fragments: transparent, composite: composite)
                    ?? composite(plateDepth: center)
                guard Float16(covered.color.w) > 0 else { continue }
                result[index] = covered.color
                if includesDepth { depth[index] = covered.depth }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }

        let bounds = maxX >= minX ? CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1) : nil
        return try PhotoObjectLayer(image: result.cgImage(), visibleBounds: bounds,
                                    visibleDepth: includesDepth ? PhotoFrameDepth(width: width, height: height, metres: depth) : nil)
    }

    private func edgePixel(x: Int, y: Int, center: Float, opaqueDepth: Float, fragments: [ProjectedFragment]?,
                           composite: (Float) -> (color: SIMD4<Float>, depth: Float))
        -> (color: SIMD4<Float>, depth: Float)? {
        guard let occlusion, let occlusionPlate, center.isFinite else { return nil }
        let flags = occlusion.flags(x: x, y: y)
        guard flags != 0 else { return nil }
        let guide = occlusion.guide(x: x, y: y, color: occlusionPlate, flags: flags)
        let range = if let guide { guide.nearDepth...guide.farDepth } else { occlusion.depthRange(x: x, y: y) }
        let near = min(range.lowerBound, center)
        let far = max(range.upperBound, center)
        func crosses(_ depth: Float) -> Bool { depth >= near && depth < far }
        guard near < far, crosses(opaqueDepth) || fragments?.contains(where: { $0.color.w > 0 && crosses($0.depth) }) == true
        else { return nil }

        if let guide {
            if guide.nearCoverage == 1 { return composite(guide.nearDepth) }
            if guide.farCoverage == 1 { return composite(guide.farDepth) }
            let front = composite(guide.nearDepth)
            let back = composite(guide.farDepth)
            return (front.color * guide.nearCoverage + back.color * guide.farCoverage, min(front.depth, back.depth))
        }

        let point = SIMD2(Double(x), Double(y))
        var color = SIMD4<Float>.zero
        var depth = Float.infinity
        for offset in PhotoOcclusionSampling.offsets {
            let sample = composite(occlusion.depth(at: point + offset, fallback: center))
            color += sample.color
            depth = min(depth, sample.depth)
        }
        return (color / Float(PhotoOcclusionSampling.offsets.count), depth)
    }

    private static func fartherFirst(_ lhs: ProjectedFragment, _ rhs: ProjectedFragment) -> Bool {
        if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
        let left = lhs.objectID?.uuidString ?? ""
        let right = rhs.objectID?.uuidString ?? ""
        return left == right ? lhs.surfaceIndex < rhs.surfaceIndex : left < right
    }
}
