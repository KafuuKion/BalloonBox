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

        // Render only the float-alpha bounds, then trim any margins that vanish in the PNG's 16-bit alpha.
        let sdr = try PhotoOutput.sdrPNGImage(image, croppingTo: visibleBounds)
        try Task.checkCancellation()
        let bitmapInfo = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let space = sdr.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3),
              let alpha = CGContext(data: nil, width: sdr.width, height: sdr.height, bitsPerComponent: 16,
                                    bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo),
              let data = alpha.data else {
            throw PhotoCheckError("无法读取导出图像的透明度。")
        }
        alpha.setBlendMode(.copy)
        alpha.draw(sdr, in: CGRect(x: 0, y: 0, width: sdr.width, height: sdr.height))
        var bounds = PhotoPixelBounds(top: sdr.height, left: sdr.width, bottom: 0, right: 0)
        try withExtendedLifetime(alpha) {
            let samples = data.assumingMemoryBound(to: UInt16.self)
            for y in 0..<sdr.height {
                try Task.checkCancellation()
                let row = y * alpha.bytesPerRow / 2
                for x in 0..<sdr.width where UInt16(littleEndian: samples[row + 4 * x + 3]) != 0 {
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

/// The final photograph's lens, replayed on the selected objects' pixels alone.
struct PhotoObjectLens: Sendable {
    let visibleDepth: PhotoFrameDepth?
    /// The nearest virtual depth, where the photo's depth is relative and unaligned.
    let virtualDepth: [Float]?
    let photoDepth: ScreenDepth?
    let depthScale: Float?
    let lens: CameraLensSettings
    let focalPixels: Double?
    let relativeRange: ClosedRange<Double>?
    let opticalCenter: SIMD2<Double>

    func develop(_ image: CGImage) throws -> CGImage {
        try CameraLensFrame.apply(to: image, visibleDepth: visibleDepth, virtualDepth: virtualDepth, photoDepth: photoDepth,
                                  depthScale: depthScale, lens: lens, extendedOutput: true,
                                  resolvedFocalPixels: focalPixels, preparedRelativeRange: relativeRange,
                                  opticalCenter: opticalCenter)
    }
}

/// Layers captured from one render of the final photograph, in its mode, size and lens.
/// A writer may export one object, a set, or each object separately from the very same capture.
struct PhotoObjectLayerRenderer: Sendable {
    let subjects: [PhotoLayerSubject]
    let size: PhotoPreviewSize
    private let capture: PhotoLayerCapture.Result
    private let sharp: LinearPhotoImage
    private let lens: PhotoObjectLens?
    private let headroom: Float
    private let projection: PhotoIntrinsics?

    init(frame: PhotoBackground.Frame) throws {
        guard let layers = frame.layerExport else { throw PhotoCheckError("无法获取所选物体的摄影图层。") }
        subjects = layers.subjects
        capture = layers.capture
        sharp = layers.sharp
        size = PhotoPreviewSize(width: layers.sharp.width, height: layers.sharp.height)
        lens = layers.hasLens ? frame.objectLens : nil
        // Every export of an object tone-maps with the whole composite's highlights,
        // so single, merged, batch and full-frame files agree.
        headroom = frame.image.contentHeadroom > 1 ? frame.image.contentHeadroom : 1
        projection = frame.projectionIntrinsics
    }

    func render(_ ids: Set<UUID>, includesDepth: Bool = false) throws -> PhotoObjectLayer {
        let isolated = try isolate(owners(of: ids), includesDepth: includesDepth)
        var image = try isolated.color.cgImage()
        var bounds = isolated.bounds
        if let lens {
            image = try lens.develop(image)
            bounds = try Self.coverage(of: image)
        }
        guard let tagged = CGImageCreateCopyWithContentHeadroom(headroom, image) else {
            throw PhotoCheckError("无法标记物体图层的高光范围。")
        }
        let visibleBounds = bounds.map { CGRect(x: $0.left, y: $0.top, width: $0.width, height: $0.height) }
        return PhotoObjectLayer(image: tagged, visibleBounds: visibleBounds, visibleDepth: isolated.depth)
    }

    func writePSD(_ subjects: [PhotoLayerSubject], framing: ObjectExportFraming, to url: URL) throws {
        if framing == .canvas { try PhotoPSD.checkCanvas(width: size.width, height: size.height) }
        let selected = try owners(of: Set(subjects.map(\.id)), ordered: subjects)
        let isolated = try isolate(selected, includesDepth: true)
        let developed = try lens.map { try $0.develop(isolated.color.cgImage()) }
        let crop: PhotoPixelBounds?
        switch framing {
        case .canvas: crop = nil
        case .tight:
            // Keep hidden but recoverable source pixels, which the editable masks can reveal.
            let canvas = PhotoPixelBounds(top: 0, left: 0, bottom: size.height, right: size.width)
            var bounds = isolated.bounds ?? PhotoPixelBounds(top: size.height, left: size.width, bottom: 0, right: 0)
            if let developed, let blurred = try Self.coverage(of: developed) { bounds = bounds.union(blurred) }
            for subject in subjects {
                guard let region = capture.sources?.bounds[subject.id]?.intersection(canvas), !region.isEmpty else { continue }
                bounds = bounds.union(region)
            }
            guard !bounds.isEmpty else { throw PhotoObjectLayerError.noVisiblePixels }
            try PhotoPSD.checkCanvas(width: bounds.width, height: bounds.height)
            crop = bounds
        }
        // Renumber the chosen owners. Other captured objects become holdouts, as in a separate render.
        let remap = Dictionary(uniqueKeysWithValues: selected.enumerated().map { ($0.element, Int32($0.offset)) })
        let pixels = remap.count == self.subjects.count && remap.allSatisfy({ $0.key == $0.value })
            ? capture.pixels : Self.remapped(capture.pixels, remap)
        let layers = PhotoLayerCapture.Result(pixels: pixels, background: nil, depth: isolated.depth, sources: capture.sources)
        let export = PhotoLayerExport(subjects: subjects, capture: layers, sharp: isolated.color, hasLens: developed != nil)
        try export.writePSD(to: url, master: developed, projection: projection, crop: crop)
    }

    /// Captured owner indices, in the requested order.
    private func owners(of ids: Set<UUID>, ordered: [PhotoLayerSubject]? = nil) throws -> [Int32] {
        let index = Dictionary(uniqueKeysWithValues: subjects.enumerated().map { ($0.element.id, Int32($0.offset)) })
        let order = ordered?.map(\.id) ?? subjects.map(\.id).filter(ids.contains)
        let owners = order.compactMap { index[$0] }
        guard !ids.isEmpty, owners.count == ids.count, Set(order) == ids else {
            throw PhotoCheckError("部分所选物体没有可用的摄影图层。")
        }
        return owners
    }

    /// Premultiplied pixels the chosen owners contribute to the final photograph, before the lens.
    private func isolate(_ owners: [Int32], includesDepth: Bool) throws
        -> (color: LinearPhotoImage, bounds: PhotoPixelBounds?, depth: PhotoFrameDepth?) {
        let (width, height) = (size.width, size.height)
        let chosen = Set(owners)
        let pixels = capture.pixels
        let sceneDepth = includesDepth ? capture.depth : nil
        var color = LinearPhotoImage(width: width, height: height)
        var bounds = PhotoPixelBounds(top: height, left: width, bottom: 0, right: 0)
        var depth = sceneDepth == nil ? [] : [Float](repeating: .infinity, count: width * height)
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let i = y * width + x
                let owner = pixels.owners[i]
                var value = SIMD4<Float>.zero
                if owner >= 0 {
                    let pixel = sharp[i]
                    guard chosen.contains(owner), pixel.w > 0 else { continue }
                    value = SIMD4(pixel.x / pixel.w, pixel.y / pixel.w, pixel.z / pixel.w, 1)
                } else if owner == PhotoLayerPixels.weighted, let mixture = pixels.mixtures[i] {
                    for item in mixture where chosen.contains(item.owner) { value += item.value }
                    value.w = min(value.w, 1)
                }
                guard Float16(value.w) > 0 else { continue }
                color[i] = value
                bounds.include(x: x, y: y)
                if let sceneDepth { depth[i] = sceneDepth.metres[i] }
            }
        }
        let objectDepth = sceneDepth.map {
            PhotoFrameDepth(width: width, height: height, metres: depth, isRelative: $0.isRelative,
                            relativeDepthIsInSceneMetres: $0.relativeDepthIsInSceneMetres)
        }
        return (color, bounds.isEmpty ? nil : bounds, objectDepth)
    }

    private static func remapped(_ pixels: PhotoLayerPixels, _ remap: [Int32: Int32]) -> PhotoLayerPixels {
        var result = PhotoLayerPixels(count: pixels.owners.count)
        for (index, owner) in pixels.owners.enumerated() where owner >= 0 {
            if let kept = remap[owner] { result.owners[index] = kept }
        }
        for (index, mixture) in pixels.mixtures {
            result.record(index, contributions: mixture.compactMap { item in
                remap[item.owner].map { PhotoLayerContribution(owner: $0, value: item.value) }
            })
        }
        return result
    }

    /// The lens spreads coverage beyond the sharp pixels.
    private static func coverage(of image: CGImage) throws -> PhotoPixelBounds? {
        let pixels = try CameraLensFrame.readLinear(image)
        var bounds = PhotoPixelBounds(top: image.height, left: image.width, bottom: 0, right: 0)
        for y in 0..<image.height {
            try Task.checkCancellation()
            for x in 0..<image.width where Float16(pixels[y * image.width + x].w) > 0 {
                bounds.include(x: x, y: y)
            }
        }
        return bounds.isEmpty ? nil : bounds
    }
}
