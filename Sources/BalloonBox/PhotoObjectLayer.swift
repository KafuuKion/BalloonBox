import CoreGraphics
import Foundation

/// Transparent photography pixels and their occupied rectangle, in camera pixel coordinates.
struct PhotoObjectLayer: Sendable {
    let image: CGImage
    let visibleBounds: CGRect?
    let visibleDepth: PhotoFrameDepth?

    func pngImage(framing: ObjectExportFraming) throws -> CGImage {
        guard framing == .tight else { return try PhotoOutput.sdrPNGImage(image) }
        guard let visibleBounds else { throw PhotoObjectLayerError.noVisiblePixels }

        // Render only the float-alpha bounds, then trim any margins that vanish in 8-bit alpha.
        let sdr = try PhotoOutput.sdrPNGImage(crop(image, to: visibleBounds))
        let raster = try RGBAImage(sdr)
        var bounds = PhotoPixelBounds(top: raster.height, left: raster.width, bottom: 0, right: 0)
        for y in 0..<raster.height {
            try Task.checkCancellation()
            let row = y * raster.width * 4
            for x in 0..<raster.width where raster.bytes[row + x * 4 + 3] != 0 {
                bounds.include(x: x, y: y)
            }
        }
        guard !bounds.isEmpty else { throw PhotoObjectLayerError.noVisiblePixels }
        if bounds.width == raster.width && bounds.height == raster.height { return sdr }
        return try crop(sdr, to: CGRect(x: bounds.left, y: bounds.top, width: bounds.width, height: bounds.height))
    }

    private func crop(_ source: CGImage, to rectangle: CGRect) throws -> CGImage {
        guard let cropped = source.cropping(to: rectangle) else {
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
        let result = try composite(ids, includesDepth: includesDepth)
        let bounds = result.bounds.map { CGRect(x: $0.left, y: $0.top, width: $0.width, height: $0.height) }
        return try PhotoObjectLayer(image: result.color.cgImage(), visibleBounds: bounds, visibleDepth: result.depth)
    }

    func writePSD(_ subjects: [PhotoLayerSubject], framing: ObjectExportFraming, to url: URL) throws {
        if framing == .canvas { try PhotoPSD.checkCanvas(width: size.width, height: size.height) }
        let indices = Dictionary(uniqueKeysWithValues: subjects.enumerated().map { ($0.element.id, Int32($0.offset)) })
        let result = try composite(Set(indices.keys), includesDepth: true, indices: indices)
        let crop: PhotoPixelBounds?
        switch framing {
        case .canvas: crop = nil
        case .tight:
            guard let bounds = result.bounds else { throw PhotoObjectLayerError.noVisiblePixels }
            crop = bounds
        }
        guard let pixels = result.pixels else { throw PhotoCheckError("无法获取所选物体的PSD图层。") }
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: intrinsics, width: size.width, height: size.height)
        let projection = PhotoIntrinsics(focal: SIMD2<Float>(geometry.focal / geometry.dimensions),
                                         center: SIMD2<Float>(geometry.center / geometry.dimensions))
        let capture = PhotoLayerCapture.Result(pixels: pixels, background: nil, depth: result.depth, sources: result.sources)
        let export = PhotoLayerExport(subjects: subjects, capture: capture, sharp: result.color, hasLens: false)
        try export.writePSD(to: url, projection: projection, crop: crop)
    }

    private func composite(_ ids: Set<UUID>, includesDepth: Bool, indices: [UUID: Int32]? = nil) throws
        -> (color: LinearPhotoImage, bounds: PhotoPixelBounds?, depth: PhotoFrameDepth?, pixels: PhotoLayerPixels?, sources: PhotoLayerSources?) {
        let (width, height) = (size.width, size.height)
        let (selected, others) = objects.reduce(into: (selected: [PhotoObject](), others: [PhotoObject]())) { groups, object in
            if let id = object.objectID, ids.contains(id) { groups.selected.append(object) }
            else { groups.others.append(object) }
        }
        let renderedIDs = Set(selected.compactMap(\.objectID))
        guard !ids.isEmpty, renderedIDs == ids else { throw PhotoCheckError("部分所选物体没有可用的摄影网格。") }

        let foreground = try projectPhotoObjects(selected, camera: camera, intrinsics: intrinsics,
                                                 width: width, height: height, lighting: lighting, ownersByID: indices)
        let occluders = others.isEmpty ? nil : try projectPhotoObjects(others, camera: camera, intrinsics: intrinsics,
                                                                      width: width, height: height, lighting: lighting)
        var result = LinearPhotoImage(width: width, height: height)
        var depth = includesDepth ? [Float](repeating: .infinity, count: width * height) : []
        var bounds = PhotoPixelBounds(top: height, left: width, bottom: 0, right: 0)
        var pixels = indices.map { _ in PhotoLayerPixels(count: width * height) }
        var contributions: [PhotoLayerContribution] = []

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
                    .filter { $0.depth > 0 && $0.depth < opaqueLimit }.sorted(by: ProjectedFragment.fartherFirst)
                contributions.removeAll(keepingCapacity: true)
                func composite(plateDepth: Float, weight: Float) -> (color: SIMD4<Float>, depth: Float) {
                    let opaqueSelected = objectDepth < min(externalOpaque, plateDepth)
                    var color: SIMD4<Float> = opaqueSelected ? foreground.color[index] : .zero
                    if let indices {
                        let owner = opaqueSelected ? foreground.owners[index] : PhotoLayerPixels.plate
                        contributions.addVisible(fragments: fragments, before: plateDepth, indices: indices,
                                                 opaqueOwner: owner, opaqueColor: color, weight: weight)
                    }
                    var depth: Float = opaqueSelected ? objectDepth : .infinity
                    // Only selected fragments contribute color. Other translucent meshes are holdouts.
                    for fragment in fragments where fragment.depth < plateDepth {
                        let alpha = fragment.color.w
                        color *= 1 - alpha
                        if alpha == 1 { depth = .infinity }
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
                    ?? composite(plateDepth: center, weight: 1)
                guard Float16(covered.color.w) > 0 else { continue }
                result[index] = covered.color
                if includesDepth { depth[index] = covered.depth }
                bounds.include(x: x, y: y)
                pixels?.record(index, contributions: contributions)
            }
        }

        return (result, bounds.isEmpty ? nil : bounds,
                includesDepth ? PhotoFrameDepth(width: width, height: height, metres: depth) : nil, pixels, foreground.layerSources)
    }

    private func edgePixel(x: Int, y: Int, center: Float, opaqueDepth: Float, fragments: [ProjectedFragment]?,
                           composite: (Float, Float) -> (color: SIMD4<Float>, depth: Float))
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
            if guide.nearCoverage == 1 { return composite(guide.nearDepth, 1) }
            if guide.farCoverage == 1 { return composite(guide.farDepth, 1) }
            let front = composite(guide.nearDepth, guide.nearCoverage)
            let back = composite(guide.farDepth, guide.farCoverage)
            return (front.color * guide.nearCoverage + back.color * guide.farCoverage, min(front.depth, back.depth))
        }

        let point = SIMD2(Double(x), Double(y))
        var color = SIMD4<Float>.zero
        var depth = Float.infinity
        for offset in PhotoOcclusionSampling.offsets {
            let sample = composite(occlusion.depth(at: point + offset, fallback: center), 0.25)
            color += sample.color
            depth = min(depth, sample.depth)
        }
        return (color / Float(PhotoOcclusionSampling.offsets.count), depth)
    }
}
