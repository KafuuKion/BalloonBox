import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let rawWidth = 192
private let rawHeight = 128
private let nearColor = SIMD4<UInt8>(210, 48, 66, 255)
private let farColor = SIMD4<UInt8>(48, 95, 210, 255)
private let markerColor = SIMD4<UInt8>(242, 208, 55, 255)
private let middleObject = SIMD4<UInt8>(248, 148, 28, 255)
private let frontObject = SIMD4<UInt8>(70, 218, 125, 255)

private func require(_ value: @autoclosure () -> Bool, _ message: String) throws {
    guard value() else { throw PhotoCheckError(message) }
}

private func makeDepth(_ kind: FixedCameraPhoto.AuxiliaryKind) throws -> AVDepthData {
    let width = rawWidth / 2
    let height = rawHeight / 2
    let bytesPerRow = 256
    var pixels = Data(count: bytesPerRow * height)
    pixels.withUnsafeMutableBytes { data in
        for y in 0..<height {
            for x in 0..<width {
                let distance: Float16 = x < width / 2 ? 1 : 4
                let value = kind == .depth ? distance : Float16(1) / distance
                data.storeBytes(of: value.bitPattern, toByteOffset: y * bytesPerRow + x * 2, as: UInt16.self)
            }
        }
    }
    let type = kind == .depth ? kCVPixelFormatType_DepthFloat16 : kCVPixelFormatType_DisparityFloat16
    let description: [String: Any] = [
        kCGImagePropertyPixelFormat as String: type,
        kCGImagePropertyWidth as String: width,
        kCGImagePropertyHeight as String: height,
        kCGImagePropertyBytesPerRow as String: bytesPerRow,
    ]
    return try AVDepthData(fromDictionaryRepresentation: [
        kCGImageAuxiliaryDataInfoData as String: pixels,
        kCGImageAuxiliaryDataInfoDataDescription as String: description,
    ])
}

private func writeFixture(to url: URL, orientation: CGImagePropertyOrientation,
                          kind: FixedCameraPhoto.AuxiliaryKind?) throws {
    var image = RGBAImage(width: rawWidth, height: rawHeight)
    for y in 0..<rawHeight {
        for x in 0..<rawWidth {
            let marker = (24..<48).contains(x) && (16..<32).contains(y)
            image[y * rawWidth + x] = marker ? markerColor : (x < rawWidth / 2 ? nearColor : farColor)
        }
    }
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
        throw PhotoCheckError("HEIC encoder unavailable")
    }
    let properties: [String: Any] = [
        kCGImagePropertyOrientation as String: orientation.rawValue,
        kCGImageDestinationLossyCompressionQuality as String: 1.0,
    ]
    CGImageDestinationAddImage(destination, try image.cgImage(), properties as CFDictionary)
    if let kind {
        let depth = try makeDepth(kind)
        var auxiliaryType: NSString?
        guard let payload = depth.dictionaryRepresentation(forAuxiliaryDataType: &auxiliaryType), let auxiliaryType else {
            throw PhotoCheckError("Cannot create \(kind.rawValue) auxiliary dictionary")
        }
        CGImageDestinationAddAuxiliaryDataInfo(destination, auxiliaryType as CFString, payload as CFDictionary)
    }
    try require(CGImageDestinationFinalize(destination), "Cannot finalize HEIC fixture")
}

private func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw PhotoCheckError("Cannot create PNG destination")
    }
    CGImageDestinationAddImage(destination, image, nil)
    try require(CGImageDestinationFinalize(destination), "Cannot write PNG")
}

private func makeSurface(width: Int, height: Int, columns: Range<Int>, color: SIMD4<UInt8>, depth: Float) -> ProjectedSurface {
    var pixels = RGBAImage(width: width, height: height)
    var distances = [Float](repeating: .infinity, count: width * height)
    for y in 20..<(height - 20) {
        for x in columns {
            let pixel = y * width + x
            pixels[pixel] = color
            distances[pixel] = depth
        }
    }
    return ProjectedSurface(color: pixels, cameraDepth: distances)
}

private func closeColor(_ actual: SIMD4<UInt8>, _ expected: SIMD4<UInt8>) -> Bool {
    (0..<3).allSatisfy { abs(Int(actual[$0]) - Int(expected[$0])) < 24 }
}

private func verify(_ photo: FixedCameraPhoto, kind: FixedCameraPhoto.AuxiliaryKind?,
                    orientation: CGImagePropertyOrientation, destination: URL) throws {
    let color = try RGBAImage(photo.color)
    let (width, height) = (color.width, color.height)
    try require(photo.orientation == orientation && width == rawHeight && height == rawWidth,
                "HEIC orientation or primary RGB size did not survive: orientation=\(photo.orientation.rawValue) image=\(width)x\(height)")
    let nearY = orientation == .right ? height / 4 : 3 * height / 4
    let farY = height - 1 - nearY
    let markerY = orientation == .right ? 32 : (height - 1 - 32)
    try require(closeColor(color[nearY * width + 20], nearColor) && closeColor(color[farY * width + 20], farColor) &&
                closeColor(color[markerY * width + (width - 1 - 24)], markerColor),
                "Decoded colors did not match oriented near/far and asymmetric marker")

    try require(photo.auxiliaryKind == kind, "Wrong auxiliary type read from HEIC: \(String(describing: photo.auxiliaryKind))")
    if let kind {
        guard let depth = photo.depth,
              let near = depth.value(x: 45, y: nearY, colorWidth: width, colorHeight: height),
              let far = depth.value(x: 45, y: farY, colorWidth: width, colorHeight: height) else {
            throw PhotoCheckError("Missing registered depth samples")
        }
        try require(depth.width == width / 2 && depth.height == height / 2 && abs(near - 1) < 0.05 && abs(far - 4) < 0.08,
                    "Unexpected oriented \(kind.rawValue): near=\(near), far=\(far), dimensions=\(depth.width)x\(depth.height)")
        print("\(kind.rawValue): EXIF \(orientation.rawValue), RGB \(width)x\(height), map \(depth.width)x\(depth.height), near=\(near), far=\(far), accuracy=\(depth.accuracy)")
    } else {
        try require(photo.depth == nil, "Unexpected auxiliary map in plain HEIC")
    }

    let front = makeSurface(width: width, height: height, columns: 64..<104, color: frontObject, depth: 0.5)
    let middle = makeSurface(width: width, height: height, columns: 36..<88, color: middleObject, depth: 2)
    let output = try composite(photo, surfaces: [front, middle], depthScale: 1)
    try require(output[nearY * width + 45] == (kind == nil ? middleObject : color[nearY * width + 45]) &&
                output[farY * width + 45] == middleObject &&
                output[nearY * width + 74] == frontObject && output[farY * width + 74] == frontObject &&
                output[nearY * width + 20] == color[nearY * width + 20],
                "Camera depth test failed to retain the photo or select the nearest projected object")
    try writePNG(photo.color, to: destination.appendingPathComponent("\(kind?.rawValue ?? "rgb")-source.png"))
    try writePNG(output.cgImage(), to: destination.appendingPathComponent("\(kind?.rawValue ?? "rgb")-occlusion.png"))
}

do {
    guard CommandLine.arguments.count == 2 else { throw PhotoCheckError("Usage: fixed-camera-depth <output-directory>") }
    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let samples: [(FixedCameraPhoto.AuxiliaryKind?, CGImagePropertyOrientation)] = [(.depth, .right), (.disparity, .rightMirrored), (nil, .right)]
    for (kind, orientation) in samples {
        let url = directory.appendingPathComponent("\(kind?.rawValue ?? "rgb").heic")
        try writeFixture(to: url, orientation: orientation, kind: kind)
        let photo = try FixedCameraPhoto.load(from: url)
        try verify(photo, kind: kind, orientation: orientation, destination: directory)
    }
    print("HEIF RGB/depth registration, fixed-camera occlusion and plain-background fallback passed")
} catch {
    FileHandle.standardError.write(Data("Fixed-camera check failed: \(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
