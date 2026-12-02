import CoreGraphics
import Foundation

/// Transparent photography pixels and their occupied rectangle, in camera pixel coordinates.
struct PhotoObjectLayer: Sendable {
    let image: CGImage
    let visibleBounds: CGRect?
    let visibleDepth: PhotoFrameDepth?

    func pngImage(framing: ObjectExportFraming) throws -> CGImage {
        try Task.checkCancellation()
        guard framing == .tight else { return try PhotoOutput.sdrPNGImage(image) }
        guard let visibleBounds else { throw PhotoObjectLayerError.noVisiblePixels }

        // Render only the float-alpha bounds, then trim any margins that vanish in 8-bit alpha.
        let sdr = try PhotoOutput.sdrPNGImage(image, croppingTo: visibleBounds)
        try Task.checkCancellation()
        guard let alpha = CGContext(data: nil, width: sdr.width, height: sdr.height, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: nil, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)),
              let data = alpha.data else {
            throw PhotoCheckError("无法读取导出图像的透明度。")
        }
        alpha.setBlendMode(.copy)
        alpha.draw(sdr, in: CGRect(x: 0, y: 0, width: sdr.width, height: sdr.height))
        var bounds = PhotoPixelBounds(top: sdr.height, left: sdr.width, bottom: 0, right: 0)
        try withExtendedLifetime(alpha) {
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            for y in 0..<sdr.height {
                try Task.checkCancellation()
                let row = y * alpha.bytesPerRow
                for x in 0..<sdr.width where bytes[row + x] != 0 {
                    bounds.include(x: x, y: y)
                }
            }
        }
        guard !bounds.isEmpty else { throw PhotoObjectLayerError.noVisiblePixels }
        if bounds.width == sdr.width && bounds.height == sdr.height { return sdr }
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
            if let bounds = result.bounds {
                crop = bounds
            } else {
                // A hidden object can still have editable source pixels under its mask.
                var bounds = PhotoPixelBounds(top: size.height, left: size.width, bottom: 0, right: 0)
                if let sources = result.sources {
                    for subject in subjects {
                        guard let region = sources.bounds[subject.id], !region.isEmpty else { continue }
                        try sources.visit(subject.id, region, { _, _ in true }) { x, y, pixel in
                            if pixel.w > 0 { bounds.include(x: x, y: y) }
                        }
                    }
                }
                guard !bounds.isEmpty else { throw PhotoObjectLayerError.noVisiblePixels }
                crop = bounds
            }
        }
        guard let pixels = result.pixels else { throw PhotoCheckError("无法获取所选物体的PSD图层。") }
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: intrinsics, width: size.width, height: size.height)
        let projection = PhotoIntrinsics(focal: SIMD2<Float>(geometry.focal / geometry.dimensions),
                                         center: SIMD2<Float>(geometry.center / geometry.dimensions),
                                         screenOrientation: geometry.screenOrientation)
        let capture = PhotoLayerCapture.Result(pixels: pixels, background: nil, depth: result.depth, sources: result.sources)
        let export = PhotoLayerExport(subjects: subjects, capture: capture, sharp: result.color, hasLens: false)
        try export.writePSD(to: url, projection: projection, crop: crop)
    }

    private func composite(_ ids: Set<UUID>, includesDepth: Bool, indices: [UUID: Int32]? = nil) throws
        -> (color: LinearPhotoImage, bounds: PhotoPixelBounds?, depth: PhotoFrameDepth?, pixels: PhotoLayerPixels?, sources: PhotoLayerSources?) {
        let (width, height) = (size.width, size.height)
        guard !ids.isEmpty, ids.isSubset(of: Set(objects.compactMap(\.objectID))) else {
            throw PhotoCheckError("部分所选物体没有可用的摄影网格。")
        }

        // Resolve depth ties in the same projection as the full photograph. Only the winning
        // owner publishes opaque color, even when identical surfaces are exported separately.
        let owners = indices ?? Dictionary(uniqueKeysWithValues: ids.map { ($0, Int32(0)) })
        let surface = try projectPhotoObjects(objects, camera: camera, intrinsics: intrinsics,
                                              width: width, height: height, lighting: lighting, ownersByID: owners)
        var result = LinearPhotoImage(width: width, height: height)
        var depth = includesDepth ? [Float](repeating: .infinity, count: width * height) : []
        var bounds = PhotoPixelBounds(top: height, left: width, bottom: 0, right: 0)
        var pixels = indices.map { _ in PhotoLayerPixels(count: width * height) }
        var contributions: [PhotoLayerContribution] = []

        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let index = y * width + x
                let opaqueDepth = surface.cameraDepth[index]
                let opaqueOwner = surface.owners[index]
                let transparent = surface.fragments[index]
                let selectedTransparent = transparent?.filter { $0.objectID.map(ids.contains) == true }
                guard opaqueOwner >= 0 || selectedTransparent?.isEmpty == false else { continue }
                let fragments = (transparent ?? []).filter { $0.depth > 0 && $0.depth < opaqueDepth }
                    .sorted(by: ProjectedFragment.fartherFirst)
                contributions.removeAll(keepingCapacity: true)
                func composite(plateDepth: Float, weight: Float) -> (color: SIMD4<Float>, depth: Float) {
                    let opaqueSelected = opaqueOwner >= 0 && opaqueDepth < plateDepth
                    var color: SIMD4<Float> = opaqueSelected ? surface.color[index] : .zero
                    if let indices {
                        let owner = opaqueSelected ? opaqueOwner : PhotoLayerPixels.plate
                        contributions.addVisible(fragments: fragments, before: plateDepth, indices: indices,
                                                 opaqueOwner: owner, opaqueColor: color, weight: weight)
                    }
                    var depth: Float = opaqueSelected ? opaqueDepth : .infinity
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
                let covered = edgePixel(x: x, y: y, center: center, opaqueDepth: opaqueOwner >= 0 ? opaqueDepth : .infinity,
                                        fragments: selectedTransparent, composite: composite)
                    ?? composite(plateDepth: center, weight: 1)
                guard Float16(covered.color.w) > 0 else { continue }
                result[index] = covered.color
                if includesDepth { depth[index] = covered.depth }
                bounds.include(x: x, y: y)
                pixels?.record(index, contributions: contributions)
            }
        }

        return (result, bounds.isEmpty ? nil : bounds,
                includesDepth ? PhotoFrameDepth(width: width, height: height, metres: depth) : nil, pixels,
                indices == nil ? nil : surface.layerSources)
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
