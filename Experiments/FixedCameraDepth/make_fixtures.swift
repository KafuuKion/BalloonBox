// Standalone generator for the photo fixtures of the offscreen diagnostic build. It links no app
// sources, so it keeps compiling as the app changes; main.swift is the original 2026-11-25 experiment.
//
//   swiftc -O Experiments/FixedCameraDepth/make_fixtures.swift -o "$run/make-fixtures"
//   "$run/make-fixtures" "$run/fixtures" [hdr-camera.heic]
//
// Writes the same pixel and depth layout as main.swift: 192x128 stored, near red left half and far
// blue right half with a yellow marker, a 96x64 Float16 map at 1 m and 4 m.
//   rgb.heic        EXIF 6, no auxiliary image (flat background)
//   depth.heic      EXIF 6, depth
//   disparity.heic  EXIF 7 (mirrored), disparity
//   depth-source.png  the upright 128x192 colour image
// With a real HDR camera HEIC (gain map and capture EXIF but no depth, e.g. a recent iPhone photo),
// also writes hdr-depth.heic: that photo with its EXIF and gain maps, plus a synthetic relative
// disparity map (1.5 m left half, 3 m right half), for --offscreen-photo-exif-check.
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let rawWidth = 192, rawHeight = 128
let near: [UInt8] = [210, 48, 66, 255], far: [UInt8] = [48, 95, 210, 255], marker: [UInt8] = [242, 208, 55, 255]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("make-fixtures: \(message)\n".utf8))
    exit(EXIT_FAILURE)
}

func colorImage() -> CGImage {
    var bytes = [UInt8](repeating: 0, count: rawWidth * rawHeight * 4)
    for y in 0..<rawHeight {
        for x in 0..<rawWidth {
            let isMarker = (24..<48).contains(x) && (16..<32).contains(y)
            let i = (y * rawWidth + x) * 4
            bytes.replaceSubrange(i..<i + 4, with: isMarker ? marker : (x < rawWidth / 2 ? near : far))
        }
    }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
          let image = CGImage(width: rawWidth, height: rawHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: rawWidth * 4, space: space,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
        fail("cannot create the colour image")
    }
    return image
}

/// A Float16 depth or disparity map whose left and right halves sit at the given distances.
func auxiliary(width: Int, height: Int, bytesPerRow: Int, left: Float, right: Float, disparity: Bool) throws -> AVDepthData {
    var pixels = Data(count: bytesPerRow * height)
    pixels.withUnsafeMutableBytes { data in
        for y in 0..<height {
            for x in 0..<width {
                let distance = x < width / 2 ? left : right
                let value = Float16(disparity ? 1 / distance : distance)
                data.storeBytes(of: value.bitPattern, toByteOffset: y * bytesPerRow + x * 2, as: UInt16.self)
            }
        }
    }
    let description: [String: Any] = [
        kCGImagePropertyPixelFormat as String: disparity ? kCVPixelFormatType_DisparityFloat16 : kCVPixelFormatType_DepthFloat16,
        kCGImagePropertyWidth as String: width, kCGImagePropertyHeight as String: height,
        kCGImagePropertyBytesPerRow as String: bytesPerRow,
    ]
    return try AVDepthData(fromDictionaryRepresentation: [
        kCGImageAuxiliaryDataInfoData as String: pixels,
        kCGImageAuxiliaryDataInfoDataDescription as String: description,
    ])
}

func add(_ depth: AVDepthData, to destination: CGImageDestination) {
    var type: NSString?
    guard let payload = depth.dictionaryRepresentation(forAuxiliaryDataType: &type), let type else {
        fail("cannot create the auxiliary dictionary")
    }
    CGImageDestinationAddAuxiliaryDataInfo(destination, type as CFString, payload as CFDictionary)
}

func writeHEIC(_ url: URL, orientation: CGImagePropertyOrientation, disparity: Bool?) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
        fail("HEIC encoder unavailable")
    }
    CGImageDestinationAddImage(destination, colorImage(), [
        kCGImagePropertyOrientation as String: orientation.rawValue,
        kCGImageDestinationLossyCompressionQuality as String: 1.0,
    ] as CFDictionary)
    if let disparity {
        add(try auxiliary(width: rawWidth / 2, height: rawHeight / 2, bytesPerRow: 256, left: 1, right: 4,
                          disparity: disparity), to: destination)
    }
    guard CGImageDestinationFinalize(destination) else { fail("cannot finalize \(url.lastPathComponent)") }
}

func writeUprightPNG(from heic: URL, to url: URL) {
    guard let source = CGImageSourceCreateWithURL(heic as CFURL, nil),
          let upright = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: rawWidth,
          ] as CFDictionary),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fail("cannot write \(url.lastPathComponent)")
    }
    CGImageDestinationAddImage(destination, upright, nil)
    guard CGImageDestinationFinalize(destination) else { fail("cannot write \(url.lastPathComponent)") }
}

func writeHDRDepth(from camera: URL, to url: URL) throws {
    guard let source = CGImageSourceCreateWithURL(camera as CFURL, nil) else { fail("cannot read \(camera.path)") }
    let index = CGImageSourceGetPrimaryImageIndex(source)
    let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any] ?? [:]
    guard let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
          let height = properties[kCGImagePropertyPixelHeight as String] as? Int else { fail("no image dimensions") }
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
        fail("HEIC encoder unavailable")
    }
    CGImageDestinationAddImageFromSource(destination, source, index,
                                         [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    var gainMaps = 0
    for type in [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap] {
        if let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, type) {
            CGImageDestinationAddAuxiliaryDataInfo(destination, type, info)
            gainMaps += 1
        }
    }
    guard gainMaps > 0 else { fail("\(camera.lastPathComponent) has no HDR gain map") }
    // Like an iPhone map: 768x576 in the stored, unrotated frame.
    let (mapWidth, mapHeight) = width >= height ? (768, 576) : (576, 768)
    add(try auxiliary(width: mapWidth, height: mapHeight, bytesPerRow: mapWidth * 2, left: 1.5, right: 3,
                      disparity: true), to: destination)
    guard CGImageDestinationFinalize(destination) else { fail("cannot finalize \(url.lastPathComponent)") }
}

guard (2...3).contains(CommandLine.arguments.count) else { fail("usage: make-fixtures <output-directory> [hdr-camera.heic]") }
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let depthURL = directory.appendingPathComponent("depth.heic")
try writeHEIC(depthURL, orientation: .right, disparity: false)
try writeHEIC(directory.appendingPathComponent("disparity.heic"), orientation: .rightMirrored, disparity: true)
try writeHEIC(directory.appendingPathComponent("rgb.heic"), orientation: .right, disparity: nil)
writeUprightPNG(from: depthURL, to: directory.appendingPathComponent("depth-source.png"))
var written = ["rgb.heic", "depth.heic", "disparity.heic", "depth-source.png"]
if CommandLine.arguments.count == 3 {
    try writeHDRDepth(from: URL(fileURLWithPath: CommandLine.arguments[2]), to: directory.appendingPathComponent("hdr-depth.heic"))
    written.append("hdr-depth.heic")
}
print("Wrote \(written.joined(separator: ", ")) to \(directory.path)")
