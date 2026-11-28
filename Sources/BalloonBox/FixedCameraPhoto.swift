import AVFoundation
import CoreGraphics
import CoreImage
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
        // AVDepthData can convert an invalid zero disparity into a finite distance near 10 km.
        // Retain its conversion for valid samples and restore the holes from the oriented source map.
        let sourceType = depth.depthDataType
        if sourceType == kCVPixelFormatType_DisparityFloat16 || sourceType == kCVPixelFormatType_DisparityFloat32 {
            let disparities = depth.depthDataMap
            guard CVPixelBufferGetWidth(disparities) == width, CVPixelBufferGetHeight(disparities) == height,
                  CVPixelBufferLockBaseAddress(disparities, .readOnly) == kCVReturnSuccess else {
                throw PhotoCheckError("无法读取原始视差图。")
            }
            defer { CVPixelBufferUnlockBaseAddress(disparities, .readOnly) }
            guard let source = CVPixelBufferGetBaseAddress(disparities) else { throw PhotoCheckError("缺少原始视差数据。") }
            let sourceStride = CVPixelBufferGetBytesPerRow(disparities)
            func preserveUnknowns<T: BinaryFloatingPoint>(_ type: T.Type) {
                for row in 0..<height {
                    let samples = source.advanced(by: row * sourceStride).assumingMemoryBound(to: type)
                    for column in 0..<width where !samples[column].isFinite || samples[column] <= 0 {
                        packed[row * width + column] = .infinity
                    }
                }
            }
            if sourceType == kCVPixelFormatType_DisparityFloat16 { preserveUnknowns(Float16.self) }
            else { preserveUnknowns(Float.self) }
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
        guard let cell = sampleCoordinate(x: x, y: y, colorWidth: colorWidth, colorHeight: colorHeight) else { return nil }
        let sample = values[cell.y * width + cell.x]
        return sample.isFinite && sample > 0 ? sample : nil
    }

    func sampleCoordinate(x: Int, y: Int, colorWidth: Int, colorHeight: Int) -> SIMD2<Int>? {
        guard x >= 0, y >= 0, x < colorWidth, y < colorHeight else { return nil }
        // Nearest center sampling keeps the foreground/background discontinuity sharp.
        let column = (2 * x + 1) * width / (2 * colorWidth)
        let row = (2 * y + 1) * height / (2 * colorHeight)
        return SIMD2(column, row)
    }

    func sampleCenter(at point: SIMD2<Float>, colorWidth: Int, colorHeight: Int) -> SIMD2<Float>? {
        guard colorWidth > 0, colorHeight > 0, (0..<1).contains(point.x), (0..<1).contains(point.y),
              let cell = sampleCoordinate(x: Int(Double(point.x) * Double(colorWidth)),
                                          y: Int(Double(point.y) * Double(colorHeight)),
                                          colorWidth: colorWidth, colorHeight: colorHeight) else { return nil }
        return (SIMD2<Float>(cell) + 0.5) / SIMD2(Float(width), Float(height))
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
    private(set) var captureMetadata: PhotoCaptureMetadata? = nil
    private(set) var cameraExif: PhotoCameraExif? = nil
    private(set) var isRenderedComposite = false
    private(set) var renderedProjection: PhotoIntrinsics? = nil

    func replacingDepth(_ depth: ScreenDepth?) -> Self {
        Self(color: color, depth: depth, auxiliaryKind: auxiliaryKind, orientation: orientation,
             auxiliaryUnavailable: auxiliaryUnavailable, captureMetadata: captureMetadata, cameraExif: cameraExif,
             isRenderedComposite: isRenderedComposite, renderedProjection: renderedProjection)
    }

    private static let decodeContext = CIContext(options: [
        .workingColorSpace: LinearPhotoImage.colorSpace,
        .workingFormat: CIFormat.RGBAh.rawValue,
        .cacheIntermediates: false,
    ])

    static func load(from url: URL) throws -> Self {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String), type.conforms(to: .image) else {
            throw PhotoCheckError("无法读取此图片。")
        }
        let index = type == .heic || type.conforms(to: .heif) ? CGImageSourceGetPrimaryImageIndex(source) : 0
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let captureMetadata = PhotoCaptureMetadata(properties: properties)
        let rawOrientation = (properties?[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        guard let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) else {
            throw PhotoCheckError("无法识别图片方向。")
        }

        // Expand the primary image's gain map before orientation or any raster conversion.
        let decoded = CIImage(cgImageSource: source, index: index,
                              options: [.expandToHDR: true, .applyOrientationProperty: true])
        guard let color = decodeContext.createCGImage(decoded, from: decoded.extent, format: .RGBAh,
                                                      colorSpace: LinearPhotoImage.colorSpace, deferred: false) else {
            throw PhotoCheckError("无法按原色域和动态范围解码图片的主画面。")
        }

        let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil)
        let composition = PhotoCompositionMetadata.read(from: metadata, properties: properties, orientation: orientation,
                                                       width: color.width, height: color.height)
        let cameraExif = PhotoCameraExif(properties: properties, orientedWidth: color.width, orientedHeight: color.height,
                                         orientation: orientation, metadata: metadata, isRenderedComposite: composition != nil)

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
                                    auxiliaryUnavailable: false, captureMetadata: captureMetadata, cameraExif: cameraExif,
                                    isRenderedComposite: composition != nil, renderedProjection: composition?.intrinsics)
                    }
                }
            }
        }
        return Self(color: color, depth: nil, auxiliaryKind: nil, orientation: orientation,
                    auxiliaryUnavailable: auxiliaryUnavailable, captureMetadata: captureMetadata, cameraExif: cameraExif,
                    isRenderedComposite: composition != nil, renderedProjection: composition?.intrinsics)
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
    let color: LinearPhotoImage
    // Linear camera depths in the same scale as the photo's registered map.
    let cameraDepth: [Float]
    let fragments: [Int: [ProjectedFragment]]
    let owners: [UUID?]

    init(color: LinearPhotoImage, cameraDepth: [Float], fragments: [Int: [ProjectedFragment]] = [:],
         owners: [UUID?] = []) {
        self.color = color
        self.cameraDepth = cameraDepth
        self.fragments = fragments
        self.owners = owners
    }

    // Older offscreen fixtures describe their virtual surfaces with sRGB8 swatches.
    init(color: RGBAImage, cameraDepth: [Float]) {
        var linear = LinearPhotoImage(width: color.width, height: color.height)
        for i in 0..<(color.width * color.height) {
            linear[i] = LinearPhotoImage.fromLinearSRGBA(PhotoMaterial.linearPixel(color[i]))
        }
        self.init(color: linear, cameraDepth: cameraDepth)
    }
}

func compositePreview(_ photo: FixedCameraPhoto, surface: ProjectedSurface, depthScale: Float?,
                      background: LinearPhotoImage?, layerCapture: PhotoLayerCapture? = nil) throws -> (color: LinearPhotoImage, depth: PhotoFrameDepth?) {
    if let depthScale, !depthScale.isFinite || depthScale <= 0 {
        throw PhotoCheckError("无法使用当前的照片深度比例。")
    }
    let aligned = depthScale != nil && photo.depth != nil
    let result = try compositeLinear(photo, surfaces: [surface], depthScale: depthScale, background: background,
                                     alignedDepthSurface: aligned ? surface : nil, layerCapture: layerCapture)
    if aligned { return result }
    return (result.color, try PhotoFrameDepth.preview(photo: photo, depthScale: depthScale, surface: surface))
}

private func compositeLinear(_ photo: FixedCameraPhoto, surfaces: [ProjectedSurface], depthScale: Float?,
                             background: LinearPhotoImage? = nil, alignedDepthSurface: ProjectedSurface? = nil,
                             layerCapture: PhotoLayerCapture? = nil
) throws -> (color: LinearPhotoImage, depth: PhotoFrameDepth?) {
    var color = try background ?? LinearPhotoImage(photo.color, width: surfaces.first?.color.width, height: surfaces.first?.color.height)
    let (width, height) = (color.width, color.height)
    let plate = layerCapture != nil ? color : nil
    var layerPixels = layerCapture.map { _ in PhotoLayerPixels(count: width * height) }
    guard surfaces.allSatisfy({ $0.color.width == width && $0.color.height == height && $0.cameraDepth.count == width * height }) else {
        throw PhotoCheckError("Projected surfaces must use the fixed photo frame")
    }
    let hasBlendedFragments = surfaces.contains { !$0.fragments.isEmpty }
    let recordsDepth = alignedDepthSurface != nil
    var visibleDepth = alignedDepthSurface?.cameraDepth ?? []
    var hasDepth = false

    for y in 0..<height {
        try Task.checkCancellation()
        for x in 0..<width {
            let pixel = y * width + x
            var nearest = Float.infinity
            if let depthScale, let photoDepth = photo.depth?.value(x: x, y: y, colorWidth: width, colorHeight: height) {
                nearest = photoDepth * depthScale
            }
            let layers = hasBlendedFragments ? surfaces.flatMap { $0.fragments[pixel] ?? [] } : []
            if recordsDepth {
                // Preserve the first surface with positive coverage for the depth image.
                var virtual = visibleDepth[pixel]
                for fragment in layers where fragment.color.w > 0 && fragment.depth > 0 {
                    virtual = min(virtual, fragment.depth)
                }
                var visible = virtual.isFinite && virtual > 0 ? virtual : .infinity
                if nearest.isFinite, nearest > 0 { visible = min(visible, nearest) }
                if visibleDepth[pixel] != visible { visibleDepth[pixel] = visible }
                hasDepth = hasDepth || visible.isFinite
            }
            var destination = color[pixel]
            var opaqueOwner: UUID?
            for surface in surfaces {
                let objectColor = surface.color[pixel]
                let objectDepth = surface.cameraDepth[pixel]
                // Resolve the nearest opaque surface first. Missing photo depth does not occlude.
                if objectColor.w == 1, objectDepth > 0, objectDepth < nearest {
                    destination = objectColor
                    nearest = objectDepth
                    if layerCapture != nil { opaqueOwner = surface.owners[pixel] }
                }
            }
            guard !layers.isEmpty else {
                color[pixel] = destination
                if let owner = opaqueOwner, let index = layerCapture?.indices[owner] {
                    layerPixels?.owners[pixel] = index
                }
                continue
            }
            let fragments = layers
                .filter { $0.depth > 0 && $0.depth < nearest }
                .sorted {
                    if $0.depth != $1.depth { return $0.depth > $1.depth }
                    let leftID = $0.objectID?.uuidString ?? ""
                    let rightID = $1.objectID?.uuidString ?? ""
                    if leftID != rightID { return leftID < rightID }
                    return $0.surfaceIndex < $1.surfaceIndex
                }
            if let layerCapture {
                var remaining: Float = 1
                var contributions: [PhotoLayerContribution] = []
                for fragment in fragments.reversed() {
                    guard let owner = fragment.objectID, let index = layerCapture.indices[owner] else { continue }
                    let source = PhotoMaterial.premultiplied(LinearPhotoImage.fromLinearSRGBA(fragment.color))
                    contributions.add(owner: index, source * remaining)
                    remaining *= 1 - source.w
                }
                if let owner = opaqueOwner, let index = layerCapture.indices[owner] {
                    contributions.add(owner: index, destination * remaining)
                }
                layerPixels?.record(pixel, contributions: contributions)
            }
            for fragment in fragments {
                let source = PhotoMaterial.premultiplied(LinearPhotoImage.fromLinearSRGBA(fragment.color))
                destination = source + destination * (1 - source.w)
            }
            color[pixel] = destination
        }
    }
    let depth = hasDepth ? PhotoFrameDepth(width: width, height: height, metres: visibleDepth,
                                           isRelative: photo.depth?.accuracy == .relative) : nil
    if let layerCapture, let layerPixels, let plate, let surface = surfaces.first {
        let registeredDepth = try PhotoFrameDepth.preview(photo: photo, depthScale: depthScale, surface: surface,
                                                           retainVirtualDepth: true)
        layerCapture.result.withLock { $0 = .init(pixels: layerPixels, background: plate, depth: registeredDepth) }
    }
    return (color, depth)
}

// Explicit SDR result for the standalone legacy occlusion fixture.
func composite(_ photo: FixedCameraPhoto, surfaces: [ProjectedSurface], depthScale: Float?) throws -> RGBAImage {
    try RGBAImage(compositeLinear(photo, surfaces: surfaces, depthScale: depthScale).color.cgImage())
}
