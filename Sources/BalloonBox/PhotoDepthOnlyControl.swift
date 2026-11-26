import CoreGraphics
import Foundation
import ImageIO
import simd

enum PhotoDepthOnlyControl {
    private static let width = 1080
    private static let height = 1920
    private static let nearDepth: Float = 1.45
    private static let farDepth: Float = 2.50
    private static let splitDepth: Float = 2
    private static let nativeName = "A-native-depth.heic"
    private static let farName = "B-far-depth.heic"

    static func write(to directory: URL) async throws {
        let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
        let front = PhotoObject(mesh: .unitBox, position: [0.056, 1.08, 1.45], size: [0.18, 0.42, 0.20],
                                orientation: workspaceOrientation(.zero), color: [255, 175, 92, 255])
        let back = PhotoObject(mesh: .unitBox, position: [0, 1, 0.40], size: [1.04, 1.80, 0.20],
                               orientation: workspaceOrientation(.zero), color: [21, 45, 74, 255])
        var background = LinearPhotoImage(width: 1, height: 1)
        background[0] = [0, 0, 0, 1]
        let plate = FixedCameraPhoto(color: try background.cgImage(), depth: nil, auxiliaryKind: nil,
                                     orientation: .up, auxiliaryUnavailable: false)
        let light = PhotoLighting(source: [0.5, 0.5], keyColor: .one, fillColor: .one, fillFraction: 0.15, keyExposure: 8)
        let (pixels, _, frameDepth) = try await renderPhotoTransmission(
            [back, front], membranes: [:], camera: camera, photo: plate, depthScale: nil,
            width: width, height: height, captureEvidence: false, lighting: light, captureDepth: true)
        let native = try OffscreenCheck.value(frameDepth, "synthetic scene depth")
        try OffscreenCheck.require(!native.isRelative && native.metres.allSatisfy {
            abs($0 - nearDepth) < 0.00001 || abs($0 - farDepth) < 0.00001
        }, "two absolute front planes cover the frame")
        let replacement = native.metres[0]
        let edited = PhotoFrameDepth(width: width, height: height,
                                     metres: native.metres.map { $0 < splitDepth ? replacement : $0 })
        let master = try pixels.cgImage()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, depth) in [(nativeName, native), (farName, edited)] {
            try PhotoOutput.hdrHEICData(master, depth: depth).write(to: directory.appendingPathComponent(name), options: .atomic)
        }
        print("Wrote synthetic HDR depth controls in process \(ProcessInfo.processInfo.processIdentifier)")
    }

    private static func decode(_ url: URL) throws -> (LinearPhotoImage, PhotoDepthExportCheck.DecodedMap) {
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "open " + url.lastPathComponent)
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let hdr = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let image = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, hdr), "decode HDR primary")
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let orientation = (properties?[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        try OffscreenCheck.require(image.width == width && image.height == height && image.bitsPerComponent == 10 &&
                                   image.colorSpace?.name == CGColorSpace.itur_2100_PQ && orientation == 1 &&
                                   PhotoCaptureMetadata(properties: properties) == nil, "upright 10-bit PQ with no capture EXIF")
        let map = try OffscreenCheck.value(try PhotoDepthExportCheck.DecodedMap(source, index: index,
            types: [kCGImageAuxiliaryDataTypeDisparity]), "decode absolute disparity")
        try OffscreenCheck.require(map.width == width && map.height == height && map.accuracy == .absolute,
                                   "co-registered absolute disparity")
        return (try LinearPhotoImage(image), map)
    }

    static func read(from directory: URL) throws {
        let (nativeColor, native) = try decode(directory.appendingPathComponent(nativeName))
        let (farColor, far) = try decode(directory.appendingPathComponent(farName))
        try OffscreenCheck.require(nativeColor == farColor, "identical decoded HDR primary pixels")
        let foreground: SIMD2<Double> = [0.60, 0.32]
        let background: SIMD2<Double> = [0.30, 0.25]
        let luminance = simd_dot(nativeColor[native.index(foreground)], [0.228975, 0.691739, 0.079287, 0])
        try OffscreenCheck.require(luminance > 1.05, "shared foreground highlight above SDR white")
        try OffscreenCheck.require(native.values.allSatisfy(\.isFinite) && far.values.allSatisfy(\.isFinite),
                                   "both absolute depth planes cover the frame")

        // Project the near face with the 38° vertical field of view and quarter-pixel sample offsets.
        let columns = 474...820
        let rows = 402...1209
        var changed = 0
        var outsideForeground = 0
        var exteriorDistance = 0
        var maximumExteriorDelta: Float = 0
        var maximumDepthError: Float = 0
        for index in native.values.indices {
            let x = index % width, y = index / width
            let near = columns.contains(x) && rows.contains(y)
            if native.disparities[index] != far.disparities[index] {
                if near {
                    changed += 1
                } else {
                    outsideForeground += 1
                    let horizontal = max(columns.lowerBound - x, x - columns.upperBound)
                    let vertical = max(rows.lowerBound - y, y - rows.upperBound)
                    exteriorDistance = max(exteriorDistance, horizontal, vertical)
                    maximumExteriorDelta = max(maximumExteriorDelta, abs(native.values[index] - far.values[index]))
                }
            }
            let nativeError = abs(native.values[index] - (near ? nearDepth : farDepth))
            let farError = abs(far.values[index] - farDepth)
            maximumDepthError = max(maximumDepthError, nativeError, farError)
        }
        // The system disparity codec can perturb nearby samples around the foreground edge.
        try OffscreenCheck.require(changed == columns.count * rows.count && maximumDepthError < 0.025 &&
                                   maximumExteriorDelta < 0.025 && exteriorDistance <= 16,
                                   "foreground depth changes with only local encoding error outside; \(changed) inside, \(outsideForeground) outside within \(exteriorDistance) pixels; max Z error \(maximumDepthError)")
        let result: [String: Any] = [
            "images": [nativeName, farName], "width": width, "height": height, "bitsPerComponent": 10,
            "colorSpace": "Rec. 2100 PQ", "orientation": 1, "accuracy": "absolute", "captureEXIF": false,
            "identicalPrimaryPixels": true, "comparedPrimaryPixels": width * height,
            "changedForegroundDisparityPixels": changed, "changedOutsideForeground": outsideForeground,
            "maximumExteriorDistancePixels": exteriorDistance, "maximumExteriorDeltaSceneMetres": maximumExteriorDelta,
            "foregroundBoundsXYXY": [columns.lowerBound, rows.lowerBound, columns.upperBound, rows.upperBound],
            "foregroundUV": [foreground.x, foreground.y],
            "foregroundSceneMetres": [native.point(foreground), far.point(foreground)],
            "backgroundUV": [background.x, background.y], "backgroundSceneMetres": [native.point(background), far.point(background)],
            "maximumDepthErrorSceneMetres": maximumDepthError, "foregroundLuminanceRelativeToSDRWhite": luminance,
            "readerPID": ProcessInfo.processInfo.processIdentifier,
        ]
        let report = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try report.write(to: directory.appendingPathComponent("depth-only-control.json"), options: .atomic)
        print("Identical HDR primaries, \(changed) changed foreground samples, \(outsideForeground) outside")
    }
}
