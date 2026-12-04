import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PhotoLayerExport: Sendable {
    let subjects: [PhotoLayerSubject]
    let capture: PhotoLayerCapture.Result
    let sharp: LinearPhotoImage
    let hasLens: Bool

    struct DepthEncoding: Encodable {
        let referenceCameraZ: Float?
        let isRelative: Bool
        let encoding = "referenceCameraZ / cameraZ"
        let unknown: Float = 0
    }

    func writePSD(to url: URL, master: CGImage? = nil, projection: PhotoIntrinsics?,
                  captureMetadata: PhotoCaptureMetadata? = nil, crop: PhotoPixelBounds? = nil) throws {
        let width = sharp.width, height = sharp.height
        let source = crop ?? PhotoPixelBounds(top: 0, left: 0, bottom: height, right: width)
        let frameRect = source.relative(to: source)
        let empty = PhotoPixelBounds(top: source.bottom, left: source.right, bottom: source.top, right: source.left)
        let developed = try hasLens ? master.map(CameraLensFrame.readLinear) : nil
        func sourceIndex(x: Int, y: Int) -> Int { (y + source.top) * width + x + source.left }
        var rects = [PhotoPixelBounds](repeating: empty, count: subjects.count + 1)
        let orderObjectLayers = capture.background == nil && subjects.count > 1
        var behind = [Set<Int>](repeating: [], count: subjects.count)
        var lensRect = empty
        var needsLensReplacement = false
        var hasAlpha = false
        var plateHasAlpha = false
        var closest = Float.infinity
        let depth = capture.depth
        for y in source.top..<source.bottom {
            try Task.checkCancellation()
            for x in source.left..<source.right {
                let i = y * width + x
                let owner = capture.pixels.owners[i]
                if owner >= 0 {
                    rects[Int(owner)].include(x: x, y: y)
                } else if owner == PhotoLayerPixels.weighted, let mixture = capture.pixels.mixtures[i] {
                    for item in mixture { rects[Int(item.owner)].include(x: x, y: y) }
                    if orderObjectLayers {
                        for (front, rear) in zip(mixture, mixture.dropFirst()) {
                            behind[Int(front.owner)].insert(Int(rear.owner))
                        }
                    }
                }
                let pinhole = sharp[i]
                let final = developed?[i] ?? pinhole
                hasAlpha = hasAlpha || final.w < 1
                if let backdrop = capture.background {
                    plateHasAlpha = plateHasAlpha || backdrop[i].w < 1
                }
                if let z = depth?.metres[i], z.isFinite, z > 0 { closest = min(z, closest) }
                if final != pinhole {
                    lensRect.include(x: x, y: y)
                    if final.w < pinhole.w || (final.w == pinhole.w && final.w < 1) {
                        needsLensReplacement = true
                    }
                }
            }
        }

        // PSD stores layers bottom first. The raw raster and the editable
        // user mask share bounds, but the mask is a distinct -2 channel.
        var layers: [PhotoPSD.Layer] = []
        if let backdrop = capture.background {
            let plates = capture.pixels.plates
            layers.append(.init(name: "背景", bounds: frameRect, hidden: needsLensReplacement,
                                coverage: plateHasAlpha ? .transparency : .opaque) { x, y in
                // BB-D30: behind an object, an occluding edge pixel shows the photo's foreground colour.
                let i = sourceIndex(x: x, y: y)
                return Self.straight(plates.isEmpty ? backdrop[i] : plates[i] ?? backdrop[i])
            })
        }
        let names = subjects.map(\.name) + (capture.background == nil ? [] : ["背景落影"])
        let order = orderObjectLayers ? Self.objectLayerOrder(behind: behind) : Array(names.indices)
        let rank = order.enumerated().reduce(into: Array(names.indices)) { $0[$1.element] = $1.offset }
        for index in order.reversed() {
            let subject = index < subjects.count ? subjects[index].id : nil
            let sourceBounds = subject.flatMap { capture.sources?.bounds[$0] }?.intersection(source)
            let bounds = sourceBounds.map { rects[index].union($0) } ?? rects[index]
            if index == subjects.count, bounds.isEmpty { continue }
            let owner = Int32(index)
            let layerRect = bounds.isEmpty ? PhotoPixelBounds(top: 0, left: 0, bottom: 1, right: 1) : bounds.relative(to: source)
            func visiblePixel(x: Int, y: Int) -> SIMD4<Float> {
                let pixel = sourceIndex(x: x, y: y)
                let code = capture.pixels.owners[pixel]
                if code == owner {
                    var value = Self.straight(sharp[pixel])
                    value.w = 1
                    return value
                }
                // Only a weighted pixel has a mixture; skip the lookup for the plate and other owners.
                guard code == PhotoLayerPixels.weighted, let mixture = capture.pixels.mixtures[pixel],
                      let sample = mixture.first(where: { $0.owner == owner }) else { return .zero }
                // Order may change across pixels. Earlier layers have already
                // claimed their share, so express this mask in the remainder.
                let inFront = mixture.reduce(Float(0)) { $0 + (rank[Int($1.owner)] < rank[index] ? $1.value.w : 0) }
                var value = Self.straight(sample.value)
                value.w = min(1, sample.value.w / max(sample.value.w, 1 - inFront))
                return value
            }
            var layer = PhotoPSD.Layer(name: names[index], bounds: layerRect, hidden: needsLensReplacement,
                                       coverage: .mask, pixel: visiblePixel)
            if let subject, let recovery = capture.sources, let sourceBounds, !sourceBounds.isEmpty {
                layer.prepareMask = {
                    // Resolve one projected rectangle at a time. Full visible coverage
                    // already has its source color.
                    let region = sourceBounds.relative(to: source)
                    var isolated = PhotoSourceRaster(width: region.width, empty: SIMD4<Float>.zero)
                    try recovery.visit(subject, sourceBounds, { x, y in
                        visiblePixel(x: x - source.left, y: y - source.top).w < 1
                    }) { x, y, intrinsic in
                        let visibleAlpha = visiblePixel(x: x - source.left, y: y - source.top).w
                        // Preserve source precision so rounding cannot turn an
                        // unoccluded translucent pixel into a partially masked one.
                        if intrinsic.w > visibleAlpha {
                            isolated[x - sourceBounds.left, y - sourceBounds.top] = intrinsic
                        }
                    }
                    return { x, y in
                        let visible = visiblePixel(x: x, y: y)
                        guard visible.w < 1, (region.top..<region.bottom).contains(y), (region.left..<region.right).contains(x) else {
                            return .init(source: visible, mask: visible.w > 0 ? 1 : 0)
                        }
                        let intrinsic = isolated[x - region.left, y - region.top]
                        var raw = visible.w > 0 ? visible : Self.straight(intrinsic)
                        // Frozen visible contributions take precedence when optical
                        // effects or subpixel coverage exceeds the isolated sample.
                        raw.w = max(visible.w, intrinsic.w)
                        return .init(source: raw, mask: raw.w > 0 ? visible.w / raw.w : 0)
                    }
                }
            }
            layers.append(layer)
        }
        if let developed, !lensRect.isEmpty {
            if needsLensReplacement {
                layers.append(.init(name: "镜头成片（含透明度）", bounds: frameRect, coverage: .transparency) { x, y in
                    Self.straight(developed[sourceIndex(x: x, y: y)])
                })
            } else {
                layers.append(.init(name: "镜头效果", bounds: lensRect.relative(to: source), coverage: .mask) { x, y in
                    let i = sourceIndex(x: x, y: y)
                    let original = sharp[i]
                    let final = developed[i]
                    guard original != final else { return .zero }
                    if final.w >= 1 { return Self.straight(final) }
                    let alpha = (final.w - original.w) / (1 - original.w)
                    var value = Self.straight(final - original * (1 - alpha))
                    value.w = alpha
                    return value
                })
            }
        }

        let depthEncoding = DepthEncoding(referenceCameraZ: closest.isFinite ? closest : nil,
                                          isRelative: depth?.isRelative ?? false)
        let calibratedRelativeDepth = closest.isFinite && depth?.relativeDepthIsInSceneMetres == true
        let depthName = if !closest.isFinite { "深度（无有效样本）" }
            else if calibratedRelativeDepth { "深度（相对，已对齐场景米制，近白）" }
            else if depthEncoding.isRelative { "深度（相对，近白）" }
            else { "深度（相机距离，近白）" }
        layers.append(.init(name: depthName, bounds: frameRect, hidden: true) { x, y in
            let sample = depth?.metres[sourceIndex(x: x, y: y)] ?? .infinity
            let value = sample.isFinite && sample > 0 ? closest / sample : 0
            return SIMD4(value, value, value, 1)
        })

        guard let profile = LinearPhotoImage.colorSpace.copyICCData() else {
            throw PhotoCheckError("无法读取PSD的线性Display P3色彩描述。")
        }
        let outputProjection = projection.map { intrinsics in
            guard crop != nil else { return intrinsics }
            let prior = SIMD2<Float>(Float(width), Float(height))
            let output = SIMD2<Float>(Float(source.width), Float(source.height))
            let origin = SIMD2<Float>(Float(source.left), Float(source.top))
            return PhotoIntrinsics(focal: intrinsics.focal * prior / output,
                                   center: (intrinsics.center * prior - origin) / output,
                                   screenOrientation: intrinsics.screenOrientation)
        }
        let metadata = try PhotoCompositionMetadata.make(projection: outputProjection, width: source.width,
                                                         height: source.height, psdDepth: depthEncoding,
                                                         relativeDepthIsInSceneMetres: calibratedRelativeDepth)
        guard let xmp = CGImageMetadataCreateXMPData(metadata, nil) else {
            throw PhotoCheckError("无法编码PSD摄影元数据。")
        }
        let exif = try captureMetadata.map { try Self.exifData($0, width: source.width, height: source.height) }
        try PhotoPSD.write(to: url, width: source.width, height: source.height, layers: layers, hasAlpha: hasAlpha,
                           merged: { x, y in
            let i = sourceIndex(x: x, y: y)
            let pixel = developed?[i] ?? sharp[i]
            if !hasAlpha { return Self.straight(pixel) }
            // Photoshop's compatibility composite stores RGB matted on white
            // when it carries merged transparency.
            let white = 1 - pixel.w
            return SIMD4(pixel.x + white, pixel.y + white, pixel.z + white, pixel.w)
        }, profile: profile as Data, xmp: xmp as Data, exif: exif)
    }

    /// Prefer the observed front-to-back order so masks do not inflate intrinsic alpha.
    /// Interleaved objects may have no single depth order for the entire PSD.
    private static func objectLayerOrder(behind: [Set<Int>]) -> [Int] {
        let original = Array(behind.indices)
        var pending = original
        var predecessors = [Int](repeating: 0, count: behind.count)
        for inBack in behind {
            for index in inBack { predecessors[index] += 1 }
        }
        var ordered: [Int] = []
        while !pending.isEmpty {
            guard let next = pending.firstIndex(where: { predecessors[$0] == 0 }) else { return original }
            let front = pending.remove(at: next)
            ordered.append(front)
            for rear in behind[front] { predecessors[rear] -= 1 }
        }
        return ordered
    }

    private static func straight(_ pixel: SIMD4<Float>) -> SIMD4<Float> {
        guard pixel.w > 0 else { return .zero }
        return SIMD4(pixel.x / pixel.w, pixel.y / pixel.w, pixel.z / pixel.w, pixel.w)
    }

    /// ImageIO packs the sanitized capture fields as an Exif TIFF IFD. The
    /// JPEG carrier is discarded. PSD resource 1058 carries its TIFF bytes.
    private static func exifData(_ capture: PhotoCaptureMetadata, width: Int, height: Int) throws -> Data {
        let error = PhotoCheckError("无法编码PSD的背景拍摄信息。")
        let data = NSMutableData()
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixel = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw error }
        CGImageDestinationAddImage(destination, pixel, capture.imageProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw error }
        let bytes = data as Data
        var start = 2 // SOI
        while start + 4 <= bytes.count, bytes[start] == 0xff, bytes[start + 1] != 0xda {
            let bodyLength = Int(bytes[start + 2]) * 256 + Int(bytes[start + 3])
            let end = start + 2 + bodyLength
            let prefix = start + 4
            guard bodyLength >= 2, end <= bytes.count else { throw error }
            if bytes[start + 1] == 0xe1, prefix + 6 <= end,
               bytes[prefix..<(prefix + 6)].elementsEqual([69, 120, 105, 102, 0, 0]) {
                return try correctExifDimensions(Data(bytes[(prefix + 6)..<end]), width: width, height: height)
            }
            start = end
        }
        throw error
    }

    /// ImageIO derives dimension and color tags from the temporary JPEG.
    /// Replace those metadata fields with the exported raster's attributes.
    private static func correctExifDimensions(_ source: Data, width: Int, height: Int) throws -> Data {
        let error = PhotoCheckError("PSD拍摄信息中的TIFF目录无效。")
        var data = source
        guard data.count >= 8 else { throw error }
        let little = data[0] == 73 && data[1] == 73
        guard little || (data[0] == 77 && data[1] == 77) else { throw error }

        func integer(at position: Int, bytes: Int) -> Int {
            (0..<bytes).reduce(0) { value, byte in
                let shift = 8 * (little ? byte : bytes - 1 - byte)
                return value | (Int(data[position + byte]) << shift)
            }
        }

        func store(_ value: Int, at position: Int, bytes: Int) {
            for byte in 0..<bytes {
                let shift = 8 * (little ? byte : bytes - 1 - byte)
                data[position + byte] = UInt8(truncatingIfNeeded: value >> shift)
            }
        }

        func entries(at offset: Int) throws -> Range<Int> {
            guard offset >= 8, offset <= data.count - 2 else { throw error }
            let first = offset + 2
            let last = first + 12 * integer(at: offset, bytes: 2)
            guard last <= data.count - 4 else { throw error }
            return first..<last
        }

        func replaceValue(in entry: Int, with value: Int) {
            let fieldType = integer(at: entry + 2, bytes: 2)
            guard integer(at: entry + 4, bytes: 4) == 1 else { return }
            if fieldType == 3 { store(value, at: entry + 8, bytes: 2) }
            if fieldType == 4 { store(value, at: entry + 8, bytes: 4) }
        }

        guard integer(at: 2, bytes: 2) == 42 else { throw error }
        let primary = try entries(at: integer(at: 4, bytes: 4))
        var exifOffset: Int?
        for entry in stride(from: primary.lowerBound, to: primary.upperBound, by: 12) {
            switch integer(at: entry, bytes: 2) {
            case 0x0100: replaceValue(in: entry, with: width)
            case 0x0101: replaceValue(in: entry, with: height)
            case 0x0112: replaceValue(in: entry, with: 1)
            case 0x8769: exifOffset = integer(at: entry + 8, bytes: 4)
            default: break
            }
        }
        store(0, at: primary.upperBound, bytes: 4) // No JPEG carrier thumbnail.
        if let exifOffset {
            let exif = try entries(at: exifOffset)
            for entry in stride(from: exif.lowerBound, to: exif.upperBound, by: 12) {
                switch integer(at: entry, bytes: 2) {
                case 0xa001: replaceValue(in: entry, with: 0xffff) // The embedded ICC defines the color space.
                case 0xa002: replaceValue(in: entry, with: width)
                case 0xa003: replaceValue(in: entry, with: height)
                default: break
                }
            }
        }
        return data
    }
}
