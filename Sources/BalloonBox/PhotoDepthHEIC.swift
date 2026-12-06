import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import simd

/// The pinhole camera that took the exported frame, in the stored colour image's pixels (BX-16).
/// It travels in the disparity's Apple depth XMP, where AVDepthData reads it as `cameraCalibrationData`.
struct PhotoDepthCalibration: Sendable {
    let focal: SIMD2<Double>
    /// Top-left origin, like the intrinsic matrix of an iPhone depth photo.
    let center: SIMD2<Double>
    let width: Int
    let height: Int

    init?(_ projection: PhotoIntrinsics?, width: Int, height: Int) {
        guard let projection, width > 0, height > 0 else { return nil }
        let size = SIMD2(Double(width), Double(height))
        let focal = SIMD2<Double>(projection.focal) * size, center = SIMD2<Double>(projection.center) * size
        guard focal.x.isFinite, focal.y.isFinite, focal.x > 0, focal.y > 0,
              center.x.isFinite, center.y.isFinite else { return nil }
        self.focal = focal
        self.center = center
        self.width = width
        self.height = height
    }

    /// Millimetres per pixel on a 36x24 mm full frame across the image diagonal,
    /// so the focal length in pixels times this size is the 35 mm equivalent focal length.
    var pixelSize: Double { hypot(36, 24) / hypot(Double(width), Double(height)) }

    /// Whether every calibration tag went in; on false the metadata may hold some of them.
    fileprivate func write(to metadata: CGMutableImageMetadata) -> Bool {
        func number(_ value: Double) -> CFString { String(value) as CFString }
        func scalar(_ name: String, _ value: CFString) -> Bool {
            CGImageMetadataSetValueWithPath(metadata, nil, "depthData:\(name)" as CFString, value)
        }
        func sequence(_ name: String, _ values: [Double]) -> Bool {
            guard let tag = CGImageMetadataTagCreate(PhotoFrameDepth.depthNamespace as CFString, "depthData" as CFString,
                                                     name as CFString, .arrayOrdered, values.map(number) as CFArray) else {
                return false
            }
            return CGImageMetadataSetTagWithPath(metadata, nil, "depthData:\(name)" as CFString, tag)
        }
        // Column-major, as AVCameraCalibrationData's matrices. The depth is registered to the colour camera
        // itself, and the frame is a pinhole render, so the extrinsic is the identity and distortion is zero.
        return sequence("IntrinsicMatrix", [focal.x, 0, 0, 0, focal.y, 0, center.x, center.y, 1]) &&
            scalar("IntrinsicMatrixReferenceWidth", String(width) as CFString) &&
            scalar("IntrinsicMatrixReferenceHeight", String(height) as CFString) &&
            sequence("ExtrinsicMatrix", [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0]) &&
            scalar("PixelSize", number(pixelSize)) &&
            sequence("LensDistortionCoefficients", .init(repeating: 0, count: 8)) &&
            sequence("InverseLensDistortionCoefficients", .init(repeating: 0, count: 8)) &&
            scalar("LensDistortionCenterOffsetX", number(center.x)) &&
            scalar("LensDistortionCenterOffsetY", number(center.y))
    }

    func matches(_ calibration: AVCameraCalibrationData?) -> Bool {
        guard let calibration else { return false }
        let matrix = calibration.intrinsicMatrix
        let reference = calibration.intrinsicMatrixReferenceDimensions
        let read = SIMD4(Double(matrix.columns.0.x), Double(matrix.columns.1.y),
                         Double(matrix.columns.2.x), Double(matrix.columns.2.y))
        let expected = SIMD4(focal.x, focal.y, center.x, center.y)
        // The matrix comes back in single precision.
        return Int(reference.width) == width && Int(reference.height) == height &&
            simd_reduce_max(simd_abs(read - expected)) <= 1e-5 * max(1, simd_reduce_max(simd_abs(expected)))
    }
}

extension PhotoFrameDepth {
    fileprivate static let depthNamespace = "http://ns.apple.com/depthData/1.0/"

    /// Write inverse camera-Z. Unknown samples enter the native disparity encoder as zero.
    /// The camera calibration is metadata only: it goes along when it can be written and AVDepthData reads it back,
    /// otherwise the disparity leaves without it, as before BX-16. Also returns the calibration the disparity carries.
    func exportDisparity(calibration: PhotoDepthCalibration?) throws -> (depth: AVDepthData, calibration: PhotoDepthCalibration?) {
        let bytesPerRow = ((width * MemoryLayout<Float16>.stride + 63) / 64) * 64
        var data = Data(count: bytesPerRow * height)
        try data.withUnsafeMutableBytes { storage in
            let samples = storage.bindMemory(to: Float16.self)
            let stride = bytesPerRow / MemoryLayout<Float16>.stride
            for y in 0..<height {
                try Task.checkCancellation()
                for x in 0..<width {
                    let z = metres[y * width + x]
                    if z.isFinite && z > 0 {
                        let reciprocal = min(Float(Float16.greatestFiniteMagnitude),
                                             max(Float(Float16.leastNonzeroMagnitude), 1 / z))
                        samples[y * stride + x] = Float16(reciprocal)
                    }
                }
            }
        }
        let description: [String: Any] = [
            kCGImagePropertyPixelFormat as String: kCVPixelFormatType_DisparityFloat16,
            kCGImagePropertyWidth as String: width,
            kCGImagePropertyHeight as String: height,
            kCGImagePropertyBytesPerRow as String: bytesPerRow,
        ]
        let accuracy = isRelative ? "relative" : "absolute"
        // Fresh each time, so a calibration written only in part never reaches the export.
        func metadata(with calibration: PhotoDepthCalibration?) -> CGImageMetadata? {
            let metadata = CGImageMetadataCreateMutable()
            guard CGImageMetadataRegisterNamespaceForPrefix(metadata, Self.depthNamespace as CFString,
                                                            "depthData" as CFString, nil),
                  CGImageMetadataSetValueWithPath(metadata, nil, "depthData:Accuracy" as CFString, accuracy as CFString),
                  calibration?.write(to: metadata) ?? true else { return nil }
            return metadata
        }
        func depthData(_ metadata: CGImageMetadata) throws -> AVDepthData {
            try AVDepthData(fromDictionaryRepresentation: [
                kCGImageAuxiliaryDataInfoMetadata as String: metadata,
                kCGImageAuxiliaryDataInfoData as String: data,
                kCGImageAuxiliaryDataInfoDataDescription as String: description,
            ])
        }
        if let calibration, let calibrated = metadata(with: calibration),
           let depth = try? depthData(calibrated), calibration.matches(depth.cameraCalibrationData) {
            return (depth, calibration)
        }
        guard let plain = metadata(with: nil) else { throw PhotoCheckError("无法标记最终场景深度的精度类型。") }
        return (try depthData(plain), nil)
    }

    /// The encoder can successfully produce an HEIC while omitting an unsupported auxiliary map.
    /// `calibration` is the one the exported disparity carries (`exportDisparity`'s result); nil checks none.
    func verifyHEICDisparity(in encoded: Data, calibration: PhotoDepthCalibration?) throws {
        guard let source = CGImageSourceCreateWithData(encoded as CFData, nil) else {
            throw PhotoCheckError("无法核对已编码的HEIC。")
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let encodedBits = (properties?[kCGImagePropertyDepth as String] as? NSNumber)?.intValue
        let options = [kCGImageSourceShouldCache: false,
                       kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let primary = CGImageSourceCreateImageAtIndex(source, index, options)
        // ImageIO may expand the encoded 10-bit PQ item into a 16-bit buffer. A frame with HDR highlights
        // gets a PQ ICC profile carrying HDR metadata, whose colour space has no standard name.
        guard encodedBits == 10, let space = primary?.colorSpace, CGColorSpaceIsPQBased(space) else {
            throw PhotoCheckError("编码后的HEIC缺少10位PQ主图。")
        }
        try verifyDisparity(in: source, index: index, format: "HEIC", calibration: calibration)
    }

    func verifyDisparity(in source: CGImageSource, index: Int, format: String, calibration: PhotoDepthCalibration?) throws {
        let payload = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kCGImageAuxiliaryDataTypeDisparity) as? [String: Any]
        guard let payload, let decoded = try? AVDepthData(fromDictionaryRepresentation: payload),
              CVPixelBufferGetWidth(decoded.depthDataMap) == width,
              CVPixelBufferGetHeight(decoded.depthDataMap) == height,
              decoded.depthDataAccuracy == (isRelative ? .relative : .absolute) else {
            throw PhotoCheckError("编码后的\(format)缺少最终场景的配准视差。")
        }
        if let calibration, !calibration.matches(decoded.cameraCalibrationData) {
            throw PhotoCheckError("编码后的\(format)视差缺少成片相机的标定。")
        }
    }
}
