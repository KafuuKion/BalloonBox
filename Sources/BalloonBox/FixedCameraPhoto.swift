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

struct ScreenDepth: Sendable {
    let width: Int
    let height: Int
    private(set) var values: [Float]
    let accuracy: AVDepthData.Accuracy
    let intrinsics: PhotoIntrinsics?

    init(_ depth: AVDepthData) throws {
        let type = kCVPixelFormatType_DepthFloat32
        guard depth.availableDepthDataTypes.contains(type) else {
            throw PhotoCheckError("Float32 depth conversion is unavailable")
        }
        let buffer = depth.converting(toDepthDataType: type).depthDataMap
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        self.width = width
        self.height = height
        accuracy = depth.depthDataAccuracy
        intrinsics = depth.cameraCalibrationData.flatMap { Self.photoIntrinsics($0, width: width, height: height) }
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

    private static func photoIntrinsics(
        _ calibration: AVCameraCalibrationData, width: Int, height: Int
    ) -> PhotoIntrinsics? {
        let dimensions = calibration.intrinsicMatrixReferenceDimensions
        let size = SIMD2(Float(dimensions.width), Float(dimensions.height))
        let matrix = calibration.intrinsicMatrix
        let focal = SIMD2(matrix.columns.0.x, matrix.columns.1.y)
        let center = SIMD2(matrix.columns.2.x, matrix.columns.2.y)
        guard size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0,
              focal.x.isFinite, focal.y.isFinite, focal.x > 0, focal.y > 0,
              center.x.isFinite, center.y.isFinite else { return nil }

        let mapWidth = Float(width)
        let mapHeight = Float(height)
        if abs(size.x / size.y * mapHeight - mapWidth) <= 1 {
            return PhotoIntrinsics(focal: focal / size, center: center / size)
        }
        if abs(size.y / size.x * mapHeight - mapWidth) <= 1 {
            // Encoded portrait pixels can retain landscape camera calibration.
            // Either quarter turn swaps focal axes. The center offset needs a known direction.
            let orientedFocal = SIMD2(focal.y / size.y, focal.x / size.x)
            return PhotoIntrinsics(focal: orientedFocal, center: SIMD2(repeating: 0.5))
        }
        return nil
    }

    func value(x: Int, y: Int, colorWidth: Int, colorHeight: Int) -> Float? {
        guard x >= 0, y >= 0, x < colorWidth, y < colorHeight else { return nil }
        // Nearest center sampling keeps the foreground/background discontinuity sharp.
        let column = (2 * x + 1) * width / (2 * colorWidth)
        let row = (2 * y + 1) * height / (2 * colorHeight)
        let sample = values[row * width + column]
        return sample.isFinite && sample > 0 ? sample : nil
    }

    mutating func replaceSample(at index: Int, with value: Float) { values[index] = value }
}

struct FixedCameraPhoto: Sendable {
    enum AuxiliaryKind: String { case depth, disparity }

    let color: CGImage
    let depth: ScreenDepth?
    let auxiliaryKind: AuxiliaryKind?
    let orientation: CGImagePropertyOrientation
    let auxiliaryUnavailable: Bool

    static func load(from url: URL) throws -> Self {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String), type.conforms(to: .image) else {
            throw PhotoCheckError("无法读取此图片。")
        }
        let index = type == .heic || type.conforms(to: .heif) ? CGImageSourceGetPrimaryImageIndex(source) : 0
        let imageOptions = [kCGImageSourceShouldCacheImmediately as String: true]
        guard let rawImage = CGImageSourceCreateImageAtIndex(source, index, imageOptions as CFDictionary) else {
            throw PhotoCheckError("无法解码图片的主画面。")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let rawOrientation = (properties?[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        guard let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) else {
            throw PhotoCheckError("无法识别图片方向。")
        }

        let color: CGImage
        if orientation == .up {
            color = rawImage
        } else {
            let options: [String: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                kCGImageSourceCreateThumbnailWithTransform as String: true,
                kCGImageSourceThumbnailMaxPixelSize as String: max(rawImage.width, rawImage.height),
                kCGImageSourceShouldCacheImmediately as String: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                throw PhotoCheckError("无法按图片元数据调整方向。")
            }
            color = image
        }

        let kinds: [(AuxiliaryKind, CFString)] = [(.depth, kCGImageAuxiliaryDataTypeDepth),
                                                 (.disparity, kCGImageAuxiliaryDataTypeDisparity)]
        var auxiliaryUnavailable = false
        for (kind, key) in kinds {
            if let data = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, key) as? [AnyHashable: Any] {
                auxiliaryUnavailable = true
                if let original = try? AVDepthData(fromDictionaryRepresentation: data),
                   let depth = try? ScreenDepth(original.applyingExifOrientation(orientation)) {
                    let registeredWidth = Double(color.width) * Double(depth.height) / Double(color.height)
                    if abs(registeredWidth - Double(depth.width)) <= 1 {
                        return Self(color: color, depth: depth, auxiliaryKind: kind, orientation: orientation,
                                    auxiliaryUnavailable: false)
                    }
                }
            }
        }
        return Self(color: color, depth: nil, auxiliaryKind: nil, orientation: orientation,
                    auxiliaryUnavailable: auxiliaryUnavailable)
    }
}

struct RGBAImage: Sendable {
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

    init(_ image: CGImage, width: Int? = nil, height: Int? = nil) throws {
        let width = width ?? image.width
        let height = height ?? image.height
        self.init(width: width, height: height)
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

    mutating func copyRows(from image: Self, at row: Int) {
        let start = row * width * 4
        bytes.replaceSubrange(start..<(start + image.bytes.count), with: image.bytes)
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

struct ProjectedSurface: Sendable {
    let color: RGBAImage
    // Linear camera depths in the same scale as the photo's registered map.
    let cameraDepth: [Float]
    let fragments: [Int: [ProjectedFragment]]

    init(color: RGBAImage, cameraDepth: [Float], fragments: [Int: [ProjectedFragment]] = [:]) {
        self.color = color
        self.cameraDepth = cameraDepth
        self.fragments = fragments
    }
}

func composite(_ photo: FixedCameraPhoto, surfaces: [ProjectedSurface], depthScale: Float?) throws -> RGBAImage {
    var color = try RGBAImage(photo.color, width: surfaces.first?.color.width, height: surfaces.first?.color.height)
    let (width, height) = (color.width, color.height)
    guard surfaces.allSatisfy({ $0.color.width == width && $0.color.height == height && $0.cameraDepth.count == width * height }) else {
        throw PhotoCheckError("Projected surfaces must use the fixed photo frame")
    }
    let hasBlendedFragments = surfaces.contains { !$0.fragments.isEmpty }
    if !hasBlendedFragments {
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let pixel = y * width + x
                let photoDepth = photo.depth?.value(x: x, y: y, colorWidth: width, colorHeight: height)
                var nearest = if let photoDepth, let depthScale { photoDepth * depthScale } else { Float.infinity }
                for surface in surfaces {
                    let objectColor = surface.color[pixel]
                    let objectDepth = surface.cameraDepth[pixel]
                    // Preserve the legacy opaque projection path exactly.
                    if objectColor.w == UInt8.max, objectDepth > 0, objectDepth < nearest {
                        color[pixel] = objectColor
                        nearest = objectDepth
                    }
                }
            }
        }
        return color
    }

    for y in 0..<height {
        try Task.checkCancellation()
        for x in 0..<width {
            let pixel = y * width + x
            let photoDepth = photo.depth?.value(x: x, y: y, colorWidth: width, colorHeight: height)
            var nearest = if let photoDepth, let depthScale { photoDepth * depthScale } else { Float.infinity }
            var destination = color[pixel]
            for surface in surfaces {
                let objectColor = surface.color[pixel]
                let objectDepth = surface.cameraDepth[pixel]
                // Resolve the nearest opaque surface first. Missing photo depth does not occlude.
                if objectColor.w == UInt8.max, objectDepth > 0, objectDepth < nearest {
                    destination = objectColor
                    nearest = objectDepth
                }
            }
            let fragments = surfaces.flatMap { $0.fragments[pixel] ?? [] }
                .filter { $0.depth > 0 && $0.depth < nearest }
                .sorted {
                    if $0.depth != $1.depth { return $0.depth > $1.depth }
                    let leftID = $0.objectID?.uuidString ?? ""
                    let rightID = $1.objectID?.uuidString ?? ""
                    if leftID != rightID { return leftID < rightID }
                    return $0.surfaceIndex < $1.surfaceIndex
                }
            guard !fragments.isEmpty else {
                color[pixel] = destination
                continue
            }
            var linear = PhotoMaterial.linearPixel(destination)
            for fragment in fragments {
                let source = PhotoMaterial.premultiplied(fragment.color)
                linear = source + linear * (1 - source.w)
            }
            color[pixel] = PhotoMaterial.displayPremultiplied(linear)
        }
    }
    return color
}
