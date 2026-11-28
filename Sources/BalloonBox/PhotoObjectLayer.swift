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

    func render(_ ids: Set<UUID>, includesDepth: Bool = false) throws -> PhotoObjectLayer {
        let (width, height) = (size.width, size.height)
        let (selected, others) = objects.reduce(into: (selected: [PhotoObject](), others: [PhotoObject]())) { groups, object in
            if let id = object.objectID, ids.contains(id) { groups.selected.append(object) }
            else { groups.others.append(object) }
        }
        let renderedIDs = Set(selected.compactMap(\.objectID))
        guard !ids.isEmpty, renderedIDs == ids else { throw PhotoCheckError("部分所选物体没有可用的摄影网格。") }
        guard size.renderStorageBytes != nil else { throw PhotoCheckError("摄影画幅尺寸无效。") }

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
                var backgroundDepth = occluders?.cameraDepth[index] ?? .infinity
                if let sample = photoDepth?.cameraDepth(x: x, y: y, width: width, height: height) {
                    backgroundDepth = min(backgroundDepth, sample)
                }
                let opaqueSelected = objectDepth.isFinite && objectDepth < backgroundDepth
                let opaqueDepth = min(objectDepth, backgroundDepth)
                var pixel: SIMD4<Float> = opaqueSelected ? foreground.color[index] : .zero
                var selectedDepth: Float = opaqueSelected ? objectDepth : .infinity

                if transparent != nil || (opaqueSelected && occluders?.fragments[index] != nil) {
                    // Selected fragments contribute premultiplied color; other transparent
                    // meshes only transmit or block it. No outside color enters the layer.
                    let fragments = (transparent ?? []) + (occluders?.fragments[index] ?? [])
                    for fragment in fragments.filter({ $0.depth > 0 && $0.depth < opaqueDepth }).sorted(by: Self.fartherFirst) {
                        let alpha = fragment.color.w
                        pixel *= 1 - alpha
                        if let id = fragment.objectID, ids.contains(id), alpha > 0 {
                            pixel += PhotoMaterial.premultiplied(LinearPhotoImage.fromLinearSRGBA(fragment.color))
                            selectedDepth = min(selectedDepth, fragment.depth)
                        }
                    }
                }
                guard Float16(pixel.w) > 0 else { continue }
                result[index] = pixel
                if includesDepth { depth[index] = selectedDepth }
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

    private static func fartherFirst(_ lhs: ProjectedFragment, _ rhs: ProjectedFragment) -> Bool {
        if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
        let left = lhs.objectID?.uuidString ?? ""
        let right = rhs.objectID?.uuidString ?? ""
        return left == right ? lhs.surfaceIndex < rhs.surfaceIndex : left < right
    }
}
