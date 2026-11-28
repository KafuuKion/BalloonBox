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

    func writePSD(to url: URL, master: CGImage, projection: PhotoIntrinsics?,
                  captureMetadata: PhotoCaptureMetadata?) throws {
        let width = sharp.width, height = sharp.height
        let frameRect = PhotoPSD.Rect(top: 0, left: 0, bottom: height, right: width)
        let empty = PhotoPSD.Rect(top: height, left: width, bottom: 0, right: 0)
        let developed = hasLens ? try CameraLensFrame.readLinear(master) : nil
        var rects = [PhotoPSD.Rect](repeating: empty, count: subjects.count + 1)
        var lensRect = empty
        var needsLensReplacement = false
        var hasAlpha = false
        var plateHasAlpha = false
        var closest = Float.infinity
        let depth = capture.depth
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let i = y * width + x
                let owner = capture.pixels.owners[i]
                if owner >= 0 {
                    rects[Int(owner)].include(x: x, y: y)
                } else if owner == PhotoLayerPixels.weighted, let mixture = capture.pixels.mixtures[i] {
                    for item in mixture { rects[Int(item.owner)].include(x: x, y: y) }
                }
                let pinhole = sharp[i]
                let final = developed?[i] ?? pinhole
                hasAlpha = hasAlpha || final.w < 1
                plateHasAlpha = plateHasAlpha || capture.background[i].w < 1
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
        var layers: [PhotoPSD.Layer] = [
            .init(name: "背景", bounds: frameRect, hidden: needsLensReplacement,
                  coverage: plateHasAlpha ? .transparency : .opaque) { x, y in
                Self.straight(capture.background[y * width + x])
            }
        ]
        let names = subjects.map(\.name) + ["背景落影"]
        for index in names.indices.reversed() {
            let bounds = rects[index]
            if index == subjects.count, bounds.isEmpty { continue }
            let owner = Int32(index)
            let crop = bounds.isEmpty ? PhotoPSD.Rect(top: 0, left: 0, bottom: 1, right: 1) : bounds
            layers.append(.init(name: names[index], bounds: crop, hidden: needsLensReplacement, coverage: .mask) { x, y in
                let pixel = y * width + x
                if capture.pixels.owners[pixel] == owner {
                    var value = Self.straight(sharp[pixel])
                    value.w = 1
                    return value
                }
                guard let mixture = capture.pixels.mixtures[pixel],
                      let sample = mixture.first(where: { $0.owner == owner }) else { return .zero }
                // Order may change across pixels. Earlier layers have already
                // claimed their share, so express this mask in the remainder.
                let inFront = mixture.reduce(Float(0)) { $0 + ($1.owner < owner ? $1.value.w : 0) }
                var value = Self.straight(sample.value)
                value.w = min(1, sample.value.w / max(sample.value.w, 1 - inFront))
                return value
            })
        }
        if let developed, !lensRect.isEmpty {
            if needsLensReplacement {
                layers.append(.init(name: "镜头成片（含透明度）", bounds: frameRect, coverage: .transparency) { x, y in
                    Self.straight(developed[y * width + x])
                })
            } else {
                layers.append(.init(name: "镜头效果", bounds: lensRect, coverage: .mask) { x, y in
                    let i = y * width + x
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
        let depthName = if !closest.isFinite { "深度（无有效样本）" }
            else if depthEncoding.isRelative { "深度（相对，近白）" }
            else { "深度（相机距离，近白）" }
        layers.append(.init(name: depthName, bounds: frameRect, hidden: true) { x, y in
            let sample = depth?.metres[y * width + x] ?? .infinity
            let value = sample.isFinite && sample > 0 ? closest / sample : 0
            return SIMD4(value, value, value, 1)
        })

        guard let profile = LinearPhotoImage.colorSpace.copyICCData() else {
            throw PhotoCheckError("无法读取PSD的线性Display P3色彩描述。")
        }
        let metadata = try PhotoCompositionMetadata.make(projection: projection, width: width, height: height,
                                                         psdDepth: depthEncoding)
        guard let xmp = CGImageMetadataCreateXMPData(metadata, nil) else {
            throw PhotoCheckError("无法编码PSD摄影元数据。")
        }
        let exif = try captureMetadata.map(Self.exifData)
        try PhotoPSD.write(to: url, width: width, height: height, layers: layers, hasAlpha: hasAlpha,
                           merged: { x, y in
            let i = y * width + x
            let pixel = developed?[i] ?? sharp[i]
            if !hasAlpha { return Self.straight(pixel) }
            // Photoshop's compatibility composite stores RGB matted on white
            // when it carries merged transparency.
            let white = 1 - pixel.w
            return SIMD4(pixel.x + white, pixel.y + white, pixel.z + white, pixel.w)
        }, profile: profile as Data, xmp: xmp as Data, exif: exif)
    }

    private static func straight(_ pixel: SIMD4<Float>) -> SIMD4<Float> {
        guard pixel.w > 0 else { return .zero }
        return SIMD4(pixel.x / pixel.w, pixel.y / pixel.w, pixel.z / pixel.w, pixel.w)
    }

    /// ImageIO packs the sanitized capture fields as an Exif TIFF IFD. The
    /// JPEG carrier is discarded. PSD resource 1058 carries its TIFF bytes.
    private static func exifData(_ capture: PhotoCaptureMetadata) throws -> Data {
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
                return Data(bytes[(prefix + 6)..<end])
            }
            start = end
        }
        throw error
    }
}
