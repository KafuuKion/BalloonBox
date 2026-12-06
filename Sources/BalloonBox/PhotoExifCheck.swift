#if BALLOONBOX_OFFSCREEN
import AppKit
import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum PhotoExifCheck {
    // Run first, off and on in separate signed processes with the same output folder. A suite
    // specific to this test folder exercises the app's preferences without editing the user's.
    static func run(phase: String, photoURL: URL, output: URL) async throws {
        guard ["first", "off", "on"].contains(phase) else { throw PhotoCheckError("EXIF检查阶段应为first、off或on。") }
        // Create the folder first: standardizing drops /private from /private/tmp paths only once they exist,
        // so the first phase would otherwise name a different preferences domain than the later ones.
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let id = SHA256.hash(data: Data(output.standardizedFileURL.path.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        let domain = "local.balloonbox.exif-check." + id
        let defaults = try OffscreenCheck.value(UserDefaults(suiteName: domain), "test preferences domain")
        if phase == "first" { defaults.removePersistentDomain(forName: domain) }
        let option = PhotoExportMetadataOption(hasMetadata: true, defaults: defaults)
        let include = option.state == .on
        try OffscreenCheck.require(option.isEnabled && include == (phase != "off") &&
                                   include == PhotoExportPreferences.includesCaptureMetadata(in: defaults), "restore EXIF choice in process \(ProcessInfo.processInfo.processIdentifier)")
        // Any camera photo with depth works: exported capture fields must equal the source's own.
        let sourceInfo = try properties(photoURL)
        let sourceExif = sourceInfo[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let sourceTIFF = sourceInfo[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        try OffscreenCheck.require(PhotoCaptureMetadata(properties: sourceInfo) != nil &&
                                   (sourceTIFF["Make"] != nil || sourceExif["DateTimeOriginal"] != nil),
                                   "source photo carries camera capture metadata")
        let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
        let photo = PhotoBackground()
        try await photo.load(from: photoURL, camera: camera)
        photo.setHDREnabled(false)
        try OffscreenCheck.require(photo.selectReference(at: [0.4, 0.72]) && photo.alignDepth(referenceMetres: 1), "registered photo")
        let box = SceneObject(kind: .box, name: "EXIF depth check", position: [0.22, 0.75, 1.45], size: [0.5, 0.4, 0.3])
        let frame = try await photo.render(objects: [box], longestEdge: 288)
        let snapshot = PhotoExportSnapshot(frame: frame)
        let heic = output.appendingPathComponent(phase + ".heic")
        let png = output.appendingPathComponent(phase + ".png")
        try snapshot.writeHDRHEIC(to: heic, includeCaptureMetadata: include)
        try snapshot.writePNG(to: png, includeCaptureMetadata: include)
        for url in [heic, png] {
            let info = try properties(url)
            try checkDimensions(info, width: frame.image.width, height: frame.image.height)
            let exif = info[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
            let tiff = info[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            if include {
                func same(_ a: Any?, _ b: Any?) -> Bool { a.map { "\($0)" } == b.map { "\($0)" } }
                try OffscreenCheck.require(same(tiff["Make"], sourceTIFF["Make"]) && same(tiff["Model"], sourceTIFF["Model"]) &&
                    same(exif["DateTimeOriginal"], sourceExif["DateTimeOriginal"]) &&
                    same(exif["OffsetTimeOriginal"], sourceExif["OffsetTimeOriginal"]) &&
                    same(exif["ISOSpeedRatings"], sourceExif["ISOSpeedRatings"]) &&
                    same(exif["ExposureTime"], sourceExif["ExposureTime"]) &&
                    same(exif["LensModel"], sourceExif["LensModel"]), "carry the source capture fields into \(url.lastPathComponent)")
            } else {
                try OffscreenCheck.require(PhotoCaptureMetadata(properties: info) == nil &&
                    exif["DateTimeOriginal"] == nil && tiff["Make"] == nil && tiff["Model"] == nil,
                    "omit background capture fields from \(url.lastPathComponent)")
            }
            let aux = info[kCGImagePropertyExifAuxDictionary as String] as? [String: Any] ?? [:]
            let sourceGPS = sourceInfo[kCGImagePropertyGPSDictionary as String] != nil
            try OffscreenCheck.require(exif["SubjectArea"] == nil && aux["Regions"] == nil &&
                                       (info[kCGImagePropertyGPSDictionary as String] != nil) == (include && sourceGPS),
                                       "discard source focus coordinates; GPS follows the source and the EXIF choice")
        }
        try PhotoHDRCheck.readExport(url: heic, masterHasHighlights: frame.image.calculatedContentHeadroom > 1.05)
        let depth = try depthMap(heic)
        // BX-16: the disparity carries the frame's camera calibration. Without a projection the export still works,
        // carries none, and its disparity is the same format and bit for bit the same values.
        let calibration = try OffscreenCheck.value(PhotoDepthCalibration(frame.projectionIntrinsics, width: frame.image.width,
                                                                         height: frame.image.height), "frame camera calibration")
        let calibrated = try depthData(heic)
        try OffscreenCheck.require(calibration.matches(calibrated.cameraCalibrationData),
                                   "AVDepthData reads the frame's camera calibration back from \(heic.lastPathComponent)")
        if phase == "first" {
            let plainURL = output.appendingPathComponent("no-projection.heic")
            try PhotoOutput.hdrHEICData(frame.image, depth: frame.depth).write(to: plainURL)
            let plain = try depthData(plainURL)
            let plainMap = try depthMap(plainURL)
            try OffscreenCheck.require(plain.cameraCalibrationData == nil && plain.depthDataType == calibrated.depthDataType &&
                                       plain.depthDataAccuracy == calibrated.depthDataAccuracy &&
                                       plainMap.values.map(\.bitPattern) == depth.values.map(\.bitPattern),
                                       "an export without a projection carries no calibration and the same disparity")
            // The JPEG and adaptive HEIC exports carry it too; each export's own read-back checks it once written.
            let jpeg = output.appendingPathComponent("first.jpg"), adaptive = output.appendingPathComponent("first-adaptive.heic")
            try snapshot.writeJPEG(to: jpeg, includeCaptureMetadata: include, quality: 0.9)
            try snapshot.writeAdaptiveHEIC(to: adaptive, includeCaptureMetadata: include)
            for url in [jpeg, adaptive] {
                let read = try depthData(url).cameraCalibrationData
                try OffscreenCheck.require(calibration.matches(read),
                                           "AVDepthData reads the frame's camera calibration back from \(url.lastPathComponent)")
            }
            // Reopened, the composite's camera still comes from its own projection record, as before BX-16.
            let reopened = PhotoBackground()
            try await reopened.load(from: heic, camera: camera)
            try OffscreenCheck.require(reopened.photo?.depth != nil && reopened.photo?.depth?.intrinsics == nil &&
                                       reopened.registeredCameraIntrinsics != nil &&
                                       reopened.cameraAngleSourceLabel(for: camera) == "成品画面与深度的投影",
                                       "a reopened composite places its camera by its own projection record")
        }
        if phase != "first" {
            let initial = try depthMap(output.appendingPathComponent("first.heic"))
            try OffscreenCheck.require(initial.width == depth.width && initial.height == depth.height &&
                                       initial.values.map(\.bitPattern) == depth.values.map(\.bitPattern), "EXIF toggle preserves identical final depth")
        }
        if phase == "on" {
            try await checkRotatedGPSFixture(in: output)
            let studio = PhotoBackground()
            studio.presentScene(camera: camera)
            let empty = try await studio.render(objects: [], longestEdge: 48)
            let noSource = output.appendingPathComponent("studio.png")
            try PhotoExportSnapshot(frame: empty).writePNG(to: noSource, includeCaptureMetadata: true)
            let studioInfo = try properties(noSource)
            let noSourceOption = PhotoExportMetadataOption(hasMetadata: false, defaults: defaults)
            try OffscreenCheck.require(!noSourceOption.isEnabled && noSourceOption.state == .off &&
                                       PhotoExportPreferences.includesCaptureMetadata(in: defaults) &&
                                       PhotoCaptureMetadata(properties: studioInfo) == nil, "studio supplies no source capture metadata")
            defaults.removePersistentDomain(forName: domain)
        } else {
            option.state = include ? .off : .on
            let action = try OffscreenCheck.value(option.action, "export checkbox action")
            try OffscreenCheck.require(NSApplication.shared.sendAction(action, to: option.target, from: option) &&
                                       PhotoExportPreferences.includesCaptureMetadata(in: defaults) == !include,
                                       "actual export panel checkbox updates the app preference")
        }
        try OffscreenCheck.require(defaults.synchronize(), "persist disposable app preferences")
        print("EXIF \(phase): include=\(include), HDR and \(depth.width)x\(depth.height) depth verified; PNG and HEIC upright \(frame.image.width)x\(frame.image.height); " +
              "calibration f \(calibration.focal.x),\(calibration.focal.y) c \(calibration.center.x),\(calibration.center.y) read back; PID \(ProcessInfo.processInfo.processIdentifier)")
    }

    private static func properties(_ url: URL) throws -> [String: Any] {
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "open \(url.lastPathComponent)")
        return try OffscreenCheck.value(CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [String: Any], "read ImageIO properties")
    }

    private static func checkDimensions(_ info: [String: Any], width: Int, height: Int) throws {
        let exif = info[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = info[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        try OffscreenCheck.require((info[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue == width &&
            (info[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue == height &&
            ((exif?["PixelXDimension"] as? NSNumber)?.intValue ?? width) == width &&
            ((exif?["PixelYDimension"] as? NSNumber)?.intValue ?? height) == height &&
            ((info[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1) == 1 &&
            ((tiff?["Orientation"] as? NSNumber)?.intValue ?? 1) == 1, "upright dimensions of the final composition")
    }

    private static func depthMap(_ url: URL) throws -> ScreenDepth {
        let map = try ScreenDepth(depthData(url))
        try OffscreenCheck.require(map.values.contains { $0.isFinite && $0 > 0 }, "read actual native depth samples")
        return map
    }

    private static func depthData(_ url: URL) throws -> AVDepthData {
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "open HEIC depth")
        for kind in [kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypeDepth] {
            if let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), kind) as? [AnyHashable: Any] {
                return try AVDepthData(fromDictionaryRepresentation: info)
            }
        }
        throw PhotoCheckError("无法从EXIF验收HEIC读取深度。")
    }

    private static func checkRotatedGPSFixture(in output: URL) async throws {
        let original = output.appendingPathComponent("rotated-GPS.tiff")
        let pixels = RGBAImage(width: 80, height: 48)
        let writer = try OffscreenCheck.value(CGImageDestinationCreateWithURL(original as CFURL, UTType.tiff.identifier as CFString, 1, nil), "create test source")
        let info: [String: Any] = [
            kCGImagePropertyOrientation as String: 6,
            kCGImagePropertyGPSDictionary as String: ["LatitudeRef": "N", "Latitude": 10.25, "LongitudeRef": "E", "Longitude": 20.5],
            kCGImagePropertyExifDictionary as String: ["SubjectArea": [20, 30], "DateTimeOriginal": "2001:02:03 04:05:06"],
        ]
        CGImageDestinationAddImage(writer, try pixels.cgImage(), info as CFDictionary)
        try OffscreenCheck.require(CGImageDestinationFinalize(writer), "finish rotated GPS input")
        let photo = PhotoBackground()
        try await photo.load(from: original, camera: WorkspaceCamera())
        let frame = try await photo.render(objects: [], longestEdge: 40)
        try OffscreenCheck.require(frame.image.width == 24 && frame.image.height == 40, "source orientation applied before export")
        for include in [true, false] {
            let url = output.appendingPathComponent("gps-\(include).png")
            try PhotoExportSnapshot(frame: frame).writePNG(to: url, includeCaptureMetadata: include)
            let metadata = try properties(url)
            try checkDimensions(metadata, width: 24, height: 40)
            let gps = metadata[kCGImagePropertyGPSDictionary as String] as? [String: Any]
            let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any]
            try OffscreenCheck.require(include ? (gps?["Latitude"] as? NSNumber)?.doubleValue == 10.25 &&
                                       (gps?["Longitude"] as? NSNumber)?.doubleValue == 20.5 : gps == nil, "GPS follows EXIF choice")
            try OffscreenCheck.require(exif?["SubjectArea"] == nil, "exclude coordinates in original rotated frame")
        }
    }
}
#endif
