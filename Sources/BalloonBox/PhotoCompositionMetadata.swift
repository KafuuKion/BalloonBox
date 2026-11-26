import CoreGraphics
import Foundation
import ImageIO

/// Camera geometry of BalloonBox's rendered pixels. The background's capture EXIF has a different meaning.
struct PhotoCompositionMetadata: Sendable {
    enum DepthRegistration: Sendable {
        case asStored
        case originalCrop(width: Int, height: Int, pixels: CGRect)
        case unresolvedCrop
    }

    let intrinsics: PhotoIntrinsics?
    let depthRegistration: DepthRegistration

    private static let namespace = "urn:balloonbox:photography:1.0"
    private static let name = "RenderedFrame"
    private static let prefix = "bbphoto"

    private struct Record: Codable {
        let version: Int
        let width: Int
        let height: Int
        let focal: SIMD2<Float>?
        let center: SIMD2<Float>?
        let screenOrientation: UInt32?
    }

    static func make(projection: PhotoIntrinsics?, width: Int, height: Int) throws -> CGImageMetadata {
        let orientation = projection?.screenOrientation ?? .up
        let record = Record(version: orientation == .up ? 1 : 2, width: width, height: height,
                            focal: projection?.focal, center: projection?.center,
                            screenOrientation: orientation == .up ? nil : orientation.rawValue)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(record), as: UTF8.self)
        let metadata = CGImageMetadataCreateMutable()
        guard CGImageMetadataRegisterNamespaceForPrefix(metadata, namespace as CFString, prefix as CFString, nil),
              CGImageMetadataSetValueWithPath(metadata, nil, "\(prefix):\(name)" as CFString, json as CFString) else {
            throw PhotoCheckError("无法记录成品照片的取景。")
        }
        return metadata
    }

    /// Merge XMP after Core Image has written the PQ primary and the new scene depth.
    /// ImageIO copies the encoded image items without a second HEVC encode.
    static func add(_ metadata: CGImageMetadata, toHEIC encoded: Data) throws -> Data {
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(encoded as CFData, nil),
              let type = CGImageSourceGetType(source),
              let destination = CGImageDestinationCreateWithData(output, type, CGImageSourceGetCount(source), nil) else {
            throw PhotoCheckError("无法打开成品HEIC以记录取景。")
        }
        let options: [CFString: Any] = [kCGImageDestinationMetadata: metadata, kCGImageDestinationMergeMetadata: true]
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
            if let error { throw error.takeRetainedValue() as Error }
            throw PhotoCheckError("无法将取景信息写入成品HEIC。")
        }
        return output as Data
    }

    static func read(from metadata: CGImageMetadata?, framing: PhotoFramingMetadata, properties: [String: Any]?,
                     orientation: CGImagePropertyOrientation, width: Int, height: Int) -> Self? {
        guard let metadata, let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag],
              let marker = tags.first(where: {
                  CGImageMetadataTagCopyNamespace($0) as String? == namespace &&
                  CGImageMetadataTagCopyName($0) as String? == name
              }) else { return nil }

        // Even a stale or newer-version record identifies a composite: EXIF still describes its source photo.
        let unresolved = Self(intrinsics: nil, depthRegistration: .unresolvedCrop)
        let uncalibrated = Self(intrinsics: nil, depthRegistration: .asStored)
        guard let json = CGImageMetadataTagCopyValue(marker) as? String,
              let record = try? JSONDecoder().decode(Record.self, from: Data(json.utf8)),
              width > 0, height > 0, record.width > 0, record.height > 0 else {
            return framing.hasCropEvidence ? unresolved : uncalibrated
        }
        let swapsAxes = orientation.rawValue >= 5
        let rawWidth = swapsAxes ? height : width
        let rawHeight = swapsAxes ? width : height
        if let stored = properties?[kCGImagePropertyPixelWidth as String] as? Int, stored != rawWidth { return unresolved }
        if let stored = properties?[kCGImagePropertyPixelHeight as String] as? Int, stored != rawHeight { return unresolved }
        let matchesCanvas = record.width == rawWidth && record.height == rawHeight
        guard record.version == 1 || record.version == 2 else {
            // The projection may be unfamiliar, but a readable canvas still exposes stale depth.
            return matchesCanvas && !framing.hasCropEvidence ? uncalibrated : unresolved
        }

        let registration: DepthRegistration
        let crop: CGRect?
        if framing.hasCropEvidence {
            // The external rectangle and the original record must use the same upright pixel axes.
            guard orientation == .up, let pixels = framing.bakedPixelCrop(originalWidth: record.width, originalHeight: record.height,
                                                                          width: rawWidth, height: rawHeight) else { return unresolved }
            registration = .originalCrop(width: record.width, height: record.height, pixels: pixels)
            crop = pixels
        } else {
            guard matchesCanvas else { return unresolved }
            registration = .asStored
            crop = nil
        }

        let savedOrientation: CGImagePropertyOrientation
        if record.version == 2 {
            guard let rawOrientation = record.screenOrientation,
                  let decoded = CGImagePropertyOrientation(rawValue: rawOrientation) else {
                return Self(intrinsics: nil, depthRegistration: registration)
            }
            savedOrientation = decoded
        } else {
            savedOrientation = .up
        }
        guard let f = record.focal, let c = record.center,
              f.x.isFinite, f.y.isFinite, f.x > 0, f.y > 0, c.x.isFinite, c.y.isFinite else {
            return Self(intrinsics: nil, depthRegistration: registration)
        }
        if let crop {
            let oldSize = SIMD2<Double>(Double(record.width), Double(record.height))
            let newSize = SIMD2<Double>(Double(rawWidth), Double(rawHeight))
            let origin = SIMD2<Double>(crop.minX, crop.minY)
            let focal = SIMD2<Float>(SIMD2<Double>(f) * oldSize / newSize)
            let center = SIMD2<Float>((SIMD2<Double>(c) * oldSize - origin) / newSize)
            return Self(intrinsics: PhotoIntrinsics(focal: focal, center: center, screenOrientation: savedOrientation),
                        depthRegistration: registration)
        }
        let center = SIMD2<Float>(orientation.orientPhotoOffset(SIMD2<Double>(c) - 0.5) + 0.5)
        return Self(intrinsics: PhotoIntrinsics(focal: swapsAxes ? [f.y, f.x] : f, center: center,
                                               screenOrientation: savedOrientation.followedByPhotoOrientation(orientation)),
                    depthRegistration: registration)
    }
}
