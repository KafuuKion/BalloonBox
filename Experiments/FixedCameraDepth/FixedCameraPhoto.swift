import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PhotoCheckError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

struct ScreenDepth {
    let width: Int
    let height: Int
    let values: [Float]
    let accuracy: AVDepthData.Accuracy

    init(_ depth: AVDepthData) throws {
        let type = kCVPixelFormatType_DepthFloat32
        guard depth.availableDepthDataTypes.contains(type) else {
            throw PhotoCheckError("Float32 depth conversion is unavailable")
        }
        let buffer = depth.converting(toDepthDataType: type).depthDataMap
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
        accuracy = depth.depthDataAccuracy
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw PhotoCheckError("Cannot lock the depth pixel buffer")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw PhotoCheckError("Missing depth pixels") }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var packed = [Float]()
        packed.reserveCapacity(width * height)
        for row in 0..<height {
            let start = base.advanced(by: row * stride).assumingMemoryBound(to: Float.self)
            packed.append(contentsOf: UnsafeBufferPointer(start: start, count: width))
        }
        values = packed
    }

    func value(x: Int, y: Int, colorWidth: Int, colorHeight: Int) -> Float? {
        // Nearest center sampling keeps the foreground/background discontinuity sharp.
        let column = (2 * x + 1) * width / (2 * colorWidth)
        let row = (2 * y + 1) * height / (2 * colorHeight)
        let sample = values[row * width + column]
        return sample.isFinite && sample > 0 ? sample : nil
    }
}

struct FixedCameraPhoto {
    enum AuxiliaryKind: String { case depth, disparity }

    let color: CGImage
    let depth: ScreenDepth?
    let auxiliaryKind: AuxiliaryKind?
    let orientation: CGImagePropertyOrientation

    static func load(from url: URL) throws -> Self {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String), type == .heic || type == .heif else {
            throw PhotoCheckError("Expected a HEIF image")
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let rawImage = CGImageSourceCreateImageAtIndex(source, index, nil) else {
            throw PhotoCheckError("Missing primary HEIF image")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let rawOrientation = (properties?[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        guard let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) else {
            throw PhotoCheckError("Unsupported image orientation")
        }

        let color: CGImage
        if orientation == .up {
            color = rawImage
        } else {
            let options: [String: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                kCGImageSourceCreateThumbnailWithTransform as String: true,
                kCGImageSourceThumbnailMaxPixelSize as String: max(rawImage.width, rawImage.height),
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                throw PhotoCheckError("Cannot orient primary RGB")
            }
            color = image
        }

        let kinds: [(AuxiliaryKind, CFString)] = [(.depth, kCGImageAuxiliaryDataTypeDepth),
                                                 (.disparity, kCGImageAuxiliaryDataTypeDisparity)]
        for (kind, key) in kinds {
            if let data = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, key) as? [AnyHashable: Any] {
                let original = try AVDepthData(fromDictionaryRepresentation: data)
                let depth = try ScreenDepth(original.applyingExifOrientation(orientation))
                let registeredWidth = Double(color.width) * Double(depth.height) / Double(color.height)
                guard abs(registeredWidth - Double(depth.width)) <= 1 else {
                    throw PhotoCheckError("RGB and auxiliary map need an explicit registration transform")
                }
                return Self(color: color, depth: depth, auxiliaryKind: kind, orientation: orientation)
            }
        }
        return Self(color: color, depth: nil, auxiliaryKind: nil, orientation: orientation)
    }
}

struct RGBAImage {
    let width: Int
    let height: Int
    private(set) var bytes: [UInt8]

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        bytes = .init(repeating: 0, count: width * height * 4)
    }

    init(_ image: CGImage) throws {
        self.init(width: image.width, height: image.height)
        let converted = bytes.withUnsafeMutableBytes { pixels in
            guard let context = CGContext(data: pixels.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: Self.colorSpace, bitmapInfo: Self.bitmapInfo) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard converted else { throw PhotoCheckError("Cannot convert color pixels to RGBA8") }
    }

    subscript(pixel: Int) -> SIMD4<UInt8> {
        get {
            let i = pixel * 4
            return [bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]]
        }
        set {
            let i = pixel * 4
            bytes[i] = newValue.x
            bytes[i + 1] = newValue.y
            bytes[i + 2] = newValue.z
            bytes[i + 3] = newValue.w
        }
    }

    func cgImage() throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: Self.colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw PhotoCheckError("Cannot create output image")
        }
        return image
    }
}

struct ProjectedSurface {
    let color: RGBAImage
    // Linear camera depths in the same scale as the photo's registered map.
    let cameraDepth: [Float]
}

func composite(_ photo: FixedCameraPhoto, surfaces: [ProjectedSurface]) throws -> RGBAImage {
    var color = try RGBAImage(photo.color)
    let (width, height) = (color.width, color.height)
    guard surfaces.allSatisfy({ $0.color.width == width && $0.color.height == height && $0.cameraDepth.count == width * height }) else {
        throw PhotoCheckError("Projected surfaces must use the fixed photo frame")
    }
    for y in 0..<height {
        for x in 0..<width {
            let pixel = y * width + x
            var nearest = photo.depth?.value(x: x, y: y, colorWidth: width, colorHeight: height) ?? .infinity
            for surface in surfaces {
                let objectColor = surface.color[pixel]
                let objectDepth = surface.cameraDepth[pixel]
                // The first pass supports opaque projected pixels. Missing photo depth does not occlude.
                if objectColor.w == UInt8.max, objectDepth > 0, objectDepth < nearest {
                    color[pixel] = objectColor
                    nearest = objectDepth
                }
            }
        }
    }
    return color
}
