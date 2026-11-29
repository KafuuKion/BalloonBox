import AVFoundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO

enum PhotoOutput {
    private static let linearP3 = LinearPhotoImage.colorSpace
    private static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let pq = CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
    private static let context = CIContext(options: [
        .workingColorSpace: linearP3, .workingFormat: CIFormat.RGBAh.rawValue, .cacheIntermediates: false,
    ])

    static func presentationImage(_ master: CGImage, hdrEnabled: Bool) throws -> CGImage {
        guard hdrEnabled else { return try sdrImage(master, format: .RGBA16, colorSpace: displayP3, deferred: true) }
        if master.contentHeadroom > 0 { return master }
        let headroom = master.calculatedContentHeadroom
        guard headroom > 1 else { return master }
        guard let tagged = CGImageCreateCopyWithContentHeadroom(headroom, master) else {
            throw PhotoCheckError("无法标记HDR画面的高光范围。")
        }
        return tagged
    }

    /// The optional crop uses top-left coordinates in the original image.
    static func sdrPNGImage(_ master: CGImage, croppingTo crop: CGRect? = nil) throws -> CGImage {
        if master.bitsPerComponent == 8 && master.colorSpace == sRGB {
            if let crop {
                guard let image = master.cropping(to: crop) else {
                    throw PhotoCheckError("无法按可见像素裁切导出图像。")
                }
                return image
            }
            return master
        }
        return try sdrImage(master, format: .RGBA8, colorSpace: sRGB, croppingTo: crop)
    }

    static func hdrPNGImage(_ master: CGImage) throws -> CGImage {
        let image = CIImage(cgImage: try presentationImage(master, hdrEnabled: true))
        guard let raster = context.createCGImage(image, from: image.extent, format: .RGBA16, colorSpace: pq),
              raster.bitsPerComponent == 16, raster.colorSpace?.name == pq.name else {
            throw PhotoCheckError("无法生成 16 位 BT.2100 PQ PNG 画面。")
        }
        return raster
    }

    private static func sdrImage(_ master: CGImage, format: CIFormat, colorSpace: CGColorSpace,
                                 deferred: Bool = false, croppingTo crop: CGRect? = nil) throws -> CGImage {
        let headroom = master.contentHeadroom > 0 ? master.contentHeadroom : master.calculatedContentHeadroom
        var image = CIImage(cgImage: master)
        if headroom > 1 {
            let toneMap = CIFilter.toneMapHeadroom()
            toneMap.inputImage = image
            toneMap.sourceHeadroom = headroom
            toneMap.targetHeadroom = 1
            guard let mapped = toneMap.outputImage else { throw PhotoCheckError("无法映射SDR高光。") }
            image = mapped
        }
        // Headroom is evaluated on the original canvas. Render only the requested region.
        let region = crop.map { CGRect(x: $0.minX, y: CGFloat(master.height) - $0.maxY,
                                       width: $0.width, height: $0.height) } ?? image.extent
        guard let rendered = context.createCGImage(image, from: region, format: format,
                                                    colorSpace: colorSpace, deferred: deferred) else {
            throw PhotoCheckError("无法生成SDR画面。")
        }
        return rendered
    }

    static func jpegData(_ master: CGImage, depth: PhotoFrameDepth?, exif: PhotoCaptureMetadata?,
                         projection: PhotoIntrinsics?, quality: Double) throws -> Data {
        let hdr = CIImage(cgImage: try presentationImage(master, hdrEnabled: true))
        let embedsHDR = hdr.contentHeadroom > 1
        let sdr = CIImage(cgImage: try sdrImage(master, format: .RGBA8, colorSpace: displayP3, deferred: true))
        let image = exif.map { sdr.settingProperties($0.imageProperties) } ?? sdr
        var options: [CIImageRepresentationOption: Any] = [compressionQuality: quality]
        if embedsHDR {
            options[.hdrImage] = hdr
            options[.hdrGainMapAsRGB] = true
        }
        if let depth { options[.avDepthData] = try exportDisparity(depth, matching: master) }
        guard let encoded = context.jpegRepresentation(of: image, colorSpace: displayP3, options: options) else {
            throw PhotoCheckError("无法完成JPEG编码。")
        }
        let metadata = try PhotoCompositionMetadata.make(projection: projection, width: master.width, height: master.height,
            relativeDepthIsInSceneMetres: depth?.relativeDepthIsInSceneMetres == true)
        let result = try PhotoCompositionMetadata.add(metadata, to: encoded, format: "JPEG")
        if embedsHDR || depth != nil {
            guard let source = CGImageSourceCreateWithData(result as CFData, nil) else {
                throw PhotoCheckError("无法核对已编码的JPEG。")
            }
            if embedsHDR {
                let expanded = CIImage(cgImageSource: source, index: 0, options: [.expandToHDR: true])
                guard expanded.contentHeadroom > 1 else { throw PhotoCheckError("编码后的JPEG缺少HDR增益图。") }
            }
            try depth?.verifyDisparity(in: source, index: 0, format: "JPEG")
        }
        return result
    }

    private static let compressionQuality = CIImageRepresentationOption(
        rawValue: kCGImageDestinationLossyCompressionQuality as String
    )

    static func hdrHEICData(_ master: CGImage, depth: PhotoFrameDepth? = nil,
                            exif: PhotoCaptureMetadata? = nil, projection: PhotoIntrinsics? = nil,
                            usesBackgroundDepthRaster: Bool = false, quality: Double = 0.97) throws -> Data {
        var image = CIImage(cgImage: try presentationImage(master, hdrEnabled: true))
        if let exif { image = image.settingProperties(exif.imageProperties) }
        var options: [CIImageRepresentationOption: Any] = [compressionQuality: quality]
        let backgroundDepthRaster = usesBackgroundDepthRaster ? depth.map { SIMD2($0.width, $0.height) } : nil
        if let depth {
            options[.avDepthData] = try exportDisparity(depth, matching: master, usesBackgroundDepthRaster: usesBackgroundDepthRaster)
        }
        let encoded = try context.heif10Representation(of: image, colorSpace: pq, options: options)
        let metadata = try PhotoCompositionMetadata.make(projection: projection, width: master.width, height: master.height,
            relativeDepthIsInSceneMetres: depth?.relativeDepthIsInSceneMetres == true, backgroundDepthRaster: backgroundDepthRaster)
        let result = try PhotoCompositionMetadata.add(metadata, to: encoded, format: "HEIC")
        try depth?.verifyHEICDisparity(in: result)
        return result
    }

    private static func exportDisparity(_ depth: PhotoFrameDepth, matching master: CGImage,
                                        usesBackgroundDepthRaster: Bool = false) throws -> AVDepthData {
        let (count, overflow) = depth.width.multipliedReportingOverflow(by: depth.height)
        let matches = usesBackgroundDepthRaster
            ? FixedCameraPhoto.isRegisteredDepthRaster(width: depth.width, height: depth.height, color: master)
            : depth.width == master.width && depth.height == master.height
        guard matches, !overflow, depth.metres.count == count else {
            throw PhotoCheckError("最终场景深度和摄影画幅不一致。")
        }
        return try depth.exportDisparity()
    }
}
