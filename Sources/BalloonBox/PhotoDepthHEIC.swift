import AVFoundation
import CoreVideo
import Foundation
import ImageIO

extension PhotoFrameDepth {
    /// Write inverse camera-Z. Unknown samples enter the native disparity encoder as zero.
    func exportDisparity() throws -> AVDepthData {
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
        let metadata = CGImageMetadataCreateMutable()
        let accuracy = isRelative ? "relative" : "absolute"
        guard CGImageMetadataRegisterNamespaceForPrefix(metadata, "http://ns.apple.com/depthData/1.0/" as CFString,
                                                        "depthData" as CFString, nil),
              CGImageMetadataSetValueWithPath(metadata, nil, "depthData:Accuracy" as CFString, accuracy as CFString) else {
            throw PhotoCheckError("无法标记最终场景深度的精度类型。")
        }
        return try AVDepthData(fromDictionaryRepresentation: [
            kCGImageAuxiliaryDataInfoMetadata as String: metadata,
            kCGImageAuxiliaryDataInfoData as String: data,
            kCGImageAuxiliaryDataInfoDataDescription as String: description,
        ])
    }

    /// The encoder can successfully produce an HEIC while omitting an unsupported auxiliary map.
    func verifyHEICDisparity(in encoded: Data) throws {
        guard let source = CGImageSourceCreateWithData(encoded as CFData, nil) else {
            throw PhotoCheckError("无法核对已编码的HEIC。")
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let encodedBits = (properties?[kCGImagePropertyDepth as String] as? NSNumber)?.intValue
        let options = [kCGImageSourceShouldCache: false,
                       kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let primary = CGImageSourceCreateImageAtIndex(source, index, options)
        // ImageIO may expand the encoded 10-bit PQ item into a 16-bit buffer. With HDR highlights the
        // encoder can tag it with an ICC profile (BT.2020 PQ plus HDR metadata) that has no color space
        // name, as on macOS 27.2, so check the transfer function rather than the name.
        guard encodedBits == 10, let space = primary?.colorSpace, CGColorSpaceUsesITUR_2100TF(space) else {
            throw PhotoCheckError("编码后的HEIC缺少10位PQ主图。")
        }
        try verifyDisparity(in: source, index: index, format: "HEIC")
    }

    func verifyDisparity(in source: CGImageSource, index: Int, format: String) throws {
        let payload = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kCGImageAuxiliaryDataTypeDisparity) as? [String: Any]
        guard let payload, let decoded = try? AVDepthData(fromDictionaryRepresentation: payload),
              CVPixelBufferGetWidth(decoded.depthDataMap) == width,
              CVPixelBufferGetHeight(decoded.depthDataMap) == height,
              decoded.depthDataAccuracy == (isRelative ? .relative : .absolute) else {
            throw PhotoCheckError("编码后的\(format)缺少最终场景的配准视差。")
        }
    }
}
