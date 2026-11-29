import CoreGraphics
import Foundation
import ImageIO

/// Camera geometry of BalloonBox's rendered pixels. The background's capture EXIF has a different meaning.
struct PhotoCompositionMetadata: Sendable {
    let intrinsics: PhotoIntrinsics?
    var relativeDepthIsInSceneMetres = false
    var backgroundDepthRaster: SIMD2<Int>? = nil

    private static let namespace = "urn:balloonbox:photography:1.0"
    private static let name = "RenderedFrame"
    private static let prefix = "bbphoto"

    private struct Record: Codable {
        let version: Int
        let width: Int
        let height: Int
        let focal: SIMD2<Float>?
        let center: SIMD2<Float>?
        let relativeDepthIsInSceneMetres: Bool?
        let backgroundDepthRaster: SIMD2<Int>?
    }

    static func make(projection: PhotoIntrinsics?, width: Int, height: Int,
                     psdDepth: PhotoLayerExport.DepthEncoding? = nil,
                     relativeDepthIsInSceneMetres: Bool = false,
                     backgroundDepthRaster: SIMD2<Int>? = nil) throws -> CGImageMetadata {
        let record = Record(version: 1, width: width, height: height, focal: projection?.focal,
                            center: projection?.center,
                            relativeDepthIsInSceneMetres: relativeDepthIsInSceneMetres ? true : nil,
                            backgroundDepthRaster: backgroundDepthRaster)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(record), as: UTF8.self)
        let metadata = CGImageMetadataCreateMutable()
        guard CGImageMetadataRegisterNamespaceForPrefix(metadata, namespace as CFString, prefix as CFString, nil),
              CGImageMetadataSetValueWithPath(metadata, nil, "\(prefix):\(name)" as CFString, json as CFString) else {
            throw PhotoCheckError("无法记录成品照片的取景。")
        }
        if let psdDepth {
            let value = String(decoding: try encoder.encode(psdDepth), as: UTF8.self)
            guard CGImageMetadataSetValueWithPath(metadata, nil, "\(prefix):DepthLayer" as CFString, value as CFString) else {
                throw PhotoCheckError("无法记录PSD的深度编码。")
            }
        }
        return metadata
    }

    /// Merge XMP into the encoded image without re-encoding the primary or its auxiliary images.
    static func add(_ metadata: CGImageMetadata, to encoded: Data, format: String) throws -> Data {
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(encoded as CFData, nil),
              let type = CGImageSourceGetType(source),
              let destination = CGImageDestinationCreateWithData(output, type, CGImageSourceGetCount(source), nil) else {
            throw PhotoCheckError("无法打开成品\(format)以记录取景。")
        }
        let options: [CFString: Any] = [kCGImageDestinationMetadata: metadata, kCGImageDestinationMergeMetadata: true]
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
            if let error { throw error.takeRetainedValue() as Error }
            throw PhotoCheckError("无法将取景信息写入成品\(format)。")
        }
        return output as Data
    }

    static func read(from metadata: CGImageMetadata?, properties: [String: Any]?,
                     orientation: CGImagePropertyOrientation, width: Int, height: Int) -> Self? {
        guard let metadata, let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag],
              let marker = tags.first(where: {
                  CGImageMetadataTagCopyNamespace($0) as String? == namespace &&
                  CGImageMetadataTagCopyName($0) as String? == name
              }) else { return nil }

        // Even a stale or newer-version record identifies a composite: EXIF still describes its source photo.
        let uncalibrated = Self(intrinsics: nil)
        guard let json = CGImageMetadataTagCopyValue(marker) as? String,
              let record = try? JSONDecoder().decode(Record.self, from: Data(json.utf8)), record.version == 1,
              width > 0, height > 0,
              let f = record.focal, let c = record.center,
              f.x.isFinite, f.y.isFinite, f.x > 0, f.y > 0, c.x.isFinite, c.y.isFinite else { return uncalibrated }
        let swapsAxes = orientation.rawValue >= 5
        guard record.width == (swapsAxes ? height : width), record.height == (swapsAxes ? width : height)
        else { return uncalibrated }
        guard !PhotoFramingMetadata.hasCropEvidence(metadata) else { return uncalibrated }
        if let rawWidth = properties?[kCGImagePropertyPixelWidth as String] as? Int, rawWidth != record.width { return uncalibrated }
        if let rawHeight = properties?[kCGImagePropertyPixelHeight as String] as? Int, rawHeight != record.height { return uncalibrated }
        let center: SIMD2<Float>
        switch orientation {
        case .up: center = c
        case .upMirrored: center = [1 - c.x, c.y]
        case .down: center = [1 - c.x, 1 - c.y]
        case .downMirrored: center = [c.x, 1 - c.y]
        case .leftMirrored: center = [c.y, c.x]
        case .right: center = [1 - c.y, c.x]
        case .rightMirrored: center = [1 - c.y, 1 - c.x]
        case .left: center = [c.y, 1 - c.x]
        @unknown default: return uncalibrated
        }
        let backgroundRaster = record.backgroundDepthRaster.map { swapsAxes ? SIMD2($0.y, $0.x) : $0 }
        return Self(intrinsics: PhotoIntrinsics(focal: swapsAxes ? [f.y, f.x] : f, center: center),
                    relativeDepthIsInSceneMetres: record.relativeDepthIsInSceneMetres == true,
                    backgroundDepthRaster: backgroundRaster)
    }
}
