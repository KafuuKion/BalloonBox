import AVFoundation
import CoreVideo
import Foundation
import ImageIO

extension PhotoFrameDepth {
    /// Write inverse camera-Z. Unknown samples enter the native HEIF disparity encoder as zero.
    func heifDisparity() throws -> AVDepthData {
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
    func verifyDisparity(in encoded: Data) throws {
        guard let source = CGImageSourceCreateWithData(encoded as CFData, nil) else {
            throw PhotoCheckError("无法核对已编码的HEIC。")
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let encodedBits = (properties?[kCGImagePropertyDepth as String] as? NSNumber)?.intValue
        let options = [kCGImageSourceShouldCache: false,
                       kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let primary = CGImageSourceCreateImageAtIndex(source, index, options)
        let payload = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kCGImageAuxiliaryDataTypeDisparity) as? [String: Any]
        // ImageIO may expand a 10-bit PQ item into a 16-bit decoded buffer.
        guard encodedBits == 10, primary?.colorSpace?.name == CGColorSpace.itur_2100_PQ,
              let payload, let decoded = try? AVDepthData(fromDictionaryRepresentation: payload),
              CVPixelBufferGetWidth(decoded.depthDataMap) == width,
              CVPixelBufferGetHeight(decoded.depthDataMap) == height,
              decoded.depthDataAccuracy == (isRelative ? .relative : .absolute) else {
            throw PhotoCheckError("编码后的HEIC缺少10位主图或最终场景的配准视差。")
        }
    }
}
