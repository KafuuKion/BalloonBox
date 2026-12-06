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

    /// SDR PNGs keep Display P3 and its ICC profile. 16 bits per channel avoid banding
    /// across the wider gamut. The optional crop uses top-left coordinates in the original image.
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
        return try sdrImage(master, format: .RGBA16, colorSpace: displayP3, croppingTo: crop)
    }

    static func hdrPNGImage(_ master: CGImage) throws -> CGImage {
        let image = try presentationImage(master, hdrEnabled: true)
        let bitmapInfo = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let error = PhotoCheckError("无法生成 16 位 BT.2100 PQ PNG 画面。")
        guard let raster = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 16,
                                     bytesPerRow: 0, space: pq, bitmapInfo: bitmapInfo) else { throw error }
        // Convert into PQ without display-dependent tone mapping.
        raster.setEDRTargetHeadroom(0)
        raster.setBlendMode(.copy)
        raster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let result = raster.makeImage() else { throw error }
        return result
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
        try gainMapData(master, format: .jpeg, depth: depth, exif: exif, projection: projection, quality: quality)
    }

    enum GainMapFormat: String { case jpeg = "JPEG", heic = "HEIC" }

    static func gainMapData(_ master: CGImage, format: GainMapFormat, depth: PhotoFrameDepth?,
                            exif: PhotoCaptureMetadata?, projection: PhotoIntrinsics?,
                            usesBackgroundDepthRaster: Bool = false, quality: Double) throws -> Data {
        let hdr = CIImage(cgImage: try presentationImage(master, hdrEnabled: true))
        let embedsHDR = hdr.contentHeadroom > 1
        let sdr = CIImage(cgImage: try sdrImage(master, format: .RGBA8, colorSpace: displayP3, deferred: true))
        let image = exif.map { sdr.settingProperties($0.imageProperties) } ?? sdr
        var options: [CIImageRepresentationOption: Any] = [compressionQuality: quality]
        if embedsHDR {
            options[.hdrImage] = hdr
            options[.hdrGainMapAsRGB] = true
        }
        var calibration: PhotoDepthCalibration? = nil
        if let depth {
            let exported = try exportDisparity(depth, matching: master, projection: projection,
                                               usesBackgroundDepthRaster: usesBackgroundDepthRaster)
            options[.avDepthData] = exported.depth
            calibration = exported.calibration
        }
        let representation = switch format {
        case .jpeg: context.jpegRepresentation(of: image, colorSpace: displayP3, options: options)
        case .heic: context.heifRepresentation(of: image, format: .RGBA8, colorSpace: displayP3, options: options)
        }
        guard let encoded = representation else { throw PhotoCheckError("无法完成\(format.rawValue)编码。") }
        let backgroundDepthRaster = usesBackgroundDepthRaster ? depth.map { SIMD2($0.width, $0.height) } : nil
        let metadata = try PhotoCompositionMetadata.make(projection: projection, width: master.width, height: master.height,
            relativeDepthIsInSceneMetres: depth?.relativeDepthIsInSceneMetres == true, backgroundDepthRaster: backgroundDepthRaster)
        let result = try PhotoCompositionMetadata.add(metadata, to: encoded, format: format.rawValue)
        if embedsHDR || depth != nil {
            guard let source = CGImageSourceCreateWithData(result as CFData, nil) else {
                throw PhotoCheckError("无法核对已编码的\(format.rawValue)。")
            }
            let index = CGImageSourceGetPrimaryImageIndex(source)
            if embedsHDR {
                if format == .heic, CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kCGImageAuxiliaryDataTypeISOGainMap) == nil {
                    throw PhotoCheckError("编码后的HEIC缺少自适应HDR增益图。")
                }
                let expanded = CIImage(cgImageSource: source, index: index, options: [.expandToHDR: true])
                guard expanded.contentHeadroom > 1 else { throw PhotoCheckError("编码后的\(format.rawValue)缺少HDR高光。") }
            }
            try depth?.verifyDisparity(in: source, index: index, format: format.rawValue, calibration: calibration)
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
        var calibration: PhotoDepthCalibration? = nil
        if let depth {
            let exported = try exportDisparity(depth, matching: master, projection: projection,
                                               usesBackgroundDepthRaster: usesBackgroundDepthRaster)
            options[.avDepthData] = exported.depth
            calibration = exported.calibration
        }
        let encoded = try context.heif10Representation(of: image, colorSpace: pq, options: options)
        let metadata = try PhotoCompositionMetadata.make(projection: projection, width: master.width, height: master.height,
            relativeDepthIsInSceneMetres: depth?.relativeDepthIsInSceneMetres == true, backgroundDepthRaster: backgroundDepthRaster)
        let result = try PhotoCompositionMetadata.add(metadata, to: encoded, format: "HEIC")
        try depth?.verifyHEICDisparity(in: result, calibration: calibration)
        return result
    }

    /// The disparity carries the frame's camera calibration when its projection is known and the calibration can be
    /// written (BX-16); the calibration it carries comes back with it, for the read-back to check.
    private static func exportDisparity(_ depth: PhotoFrameDepth, matching master: CGImage, projection: PhotoIntrinsics?,
                                        usesBackgroundDepthRaster: Bool = false)
        throws -> (depth: AVDepthData, calibration: PhotoDepthCalibration?) {
        let (count, overflow) = depth.width.multipliedReportingOverflow(by: depth.height)
        let matches = usesBackgroundDepthRaster
            ? FixedCameraPhoto.isRegisteredDepthRaster(width: depth.width, height: depth.height, color: master)
            : depth.width == master.width && depth.height == master.height
        guard matches, !overflow, depth.metres.count == count else {
            throw PhotoCheckError("最终场景深度和摄影画幅不一致。")
        }
        return try depth.exportDisparity(calibration: PhotoDepthCalibration(projection, width: master.width, height: master.height))
    }
}
