import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import simd

@MainActor
enum CameraPhotoIntegrationCheck {
    private static let originalSHA = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let approvedOriginalDepth = "1220d9bdd45abbc1f017e3d6519ba82fb08b187c11c8c0798d928ad4fb145fba"
    private static let approvedWrongDepth = "48d46d3f4786f3bdf6c47ec652847deac7084530cd1fbe1bf1788f1444130bcf"
    private static let approvedRepairedDepth = "472036dad45615a6e17ddaf5c494b4a57cdd756915167276fd97343708d54cbf"
    private static let fixed = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    private static let workspace = WorkspaceCamera(yaw: 0.5, tilt: 0.2, distance: 4)
    private static let width = 432
    private static let height = 576
    private static let anchor: SIMD2<Float> = [0.40, 0.72]
    private static let blue: SIMD2<Float> = [0.37, 0.72]
    private static let wall: SIMD2<Float> = [0.40, 0.50]
    private static let start: SIMD2<Float> = [0.39, 0.70]
    private static let end: SIMD2<Float> = [0.42, 0.70]
    private static let repairedPoint: SIMD2<Float> = [0.405, 0.70]
    private static let tolerance: Float = 0.035  // HEIC float16 disparity round-trip, in the registered test scale.

    private struct Receipt: Encodable {
        let originalSHA256: String
        let originalDepthSHA256: String
        let repairedPlateSHA256: String
        let affectedAuxiliarySamples: Int
        let previewPixelsWithRestoredOcclusion: Int
        let stillPixelsWithRestoredOcclusion: Int
        let repairedPointBeforeMetres: Float
        let repairedPointAfterMetres: Float
        let repairedPointHEICBeforeMetres: Float
        let repairedPointHEICAfterMetres: Float
        let retainedVirtualPointHEICMetres: Float
        let neutralPeakLinearY: Float
        let boostedPeakLinearY: Float
        let boostChangedPixels: Int
        let heicBits: Int
        let heicPeakLinearY: Float
        let matchingEXIFFields: [String]
        let exifTogglePreservesHDRAndDepth: Bool
        let savedProjectVersion: Int
        let reopenedPreviewIdentical: Bool
        let reopenedStillIdentical: Bool
    }

    static func run(photoURL: URL, outputDirectory: URL) async throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let input = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(input == originalSHA, "use the D84 iPhone 15 original IMG_1277.HEIC")

        let photography = PhotoBackground()
        try await photography.load(from: photoURL, camera: fixed)
        let photo = try OffscreenCheck.value(photography.photo, "load the HDR photo")
        let original = try OffscreenCheck.value(photo.depth, "read the oriented embedded depth")
        let originalDepthSHA = hash(original.values)
        try OffscreenCheck.require(originalDepthSHA == approvedOriginalDepth && original.width == 576 && original.height == 768 && original.accuracy == .relative &&
            photography.selectReference(at: anchor) && photography.alignDepth(referenceMetres: 1),
            "align the embedded relative map to the blue-face reference")
        let scale = try OffscreenCheck.value(photography.depthScale, "the explicit scene-depth registration")

        let scene = try await makeScene(original)
        photography.setPhotorealistic(true)
        var lens = CameraLensSettings()
        lens.isEnabled = true
        lens.fNumber = 1.4
        lens.relativeFocus = 1
        lens.highlightBoost = 1
        photography.setLensSettings(lens)
        let farSample = try OffscreenCheck.value(photography.sampleEditedDepth(at: wall), "sample the photo wall")
        let nearSample = try OffscreenCheck.value(photography.sampleEditedDepth(at: blue), "sample the blue cube away from the brush")
        try OffscreenCheck.require(farSample * scale > 1.41 && nearSample * scale < 1.15,
                                   "independently place the real wall and cube on opposite sides of the virtual box")

        try stroke(farSample, on: photography)
        let before = try await render(scene, with: photography)
        let frozenBefore = PhotoExportSnapshot(frame: before.still)
        let beforePreview = try measure(before.preview, scale: scale)
        let beforeStill = try measure(before.still, scale: scale)

        try stroke(nearSample, on: photography)
        let after = try await render(scene, with: photography)
        let frozenAfter = PhotoExportSnapshot(frame: after.still)
        let afterPreview = try measure(after.preview, scale: scale)
        let afterStill = try measure(after.still, scale: scale)

        let painted = beforeStill.plate.map.values.indices.filter {
            beforeStill.plate.map.values[$0].bitPattern != afterStill.plate.map.values[$0].bitPattern
        }
        let previewFlips = replacementCount(beforePreview, afterPreview, nearDepth: nearSample * scale)
        let stillFlips = replacementCount(beforeStill, afterStill, nearDepth: nearSample * scale)
        try OffscreenCheck.require(hash(beforeStill.plate.map.values) == approvedWrongDepth &&
            hash(afterStill.plate.map.values) == approvedRepairedDepth &&
            hash(beforePreview.plate.map.values) == approvedWrongDepth &&
            hash(afterPreview.plate.map.values) == approvedRepairedDepth &&
            painted.count == 393 && previewFlips > 100 && stillFlips > 100 &&
            abs(beforeStill.depth(at: repairedPoint) - 1.20) < 0.005 &&
            abs(afterStill.depth(at: repairedPoint) - nearSample * scale) < 0.005 &&
            abs(afterStill.depth(at: wall) - 1.20) < 0.005,
            "the repaired plate replaces the virtual box on the painted patch while other virtual pixels stay visible (\(previewFlips), \(stillFlips))")

        print("D84 corrected the 393 approved depth samples, restoring occlusion in \(previewFlips) preview and \(stillFlips) still pixels")

        var neutralLens = lens
        neutralLens.highlightBoost = 0
        photography.setLensSettings(neutralLens)
        let neutral = try await photography.render(objects: scene.objects, longestEdge: height,
                                                   mode: photography.renderMode, workspaceCamera: scene.editorCamera)
        let neutralPixels = try CameraLensFrame.readLinear(neutral.image)
        let boostedPixels = afterStill.linear
        let neutralPeak = peak(neutralPixels)
        let boostedPeak = peak(boostedPixels)
        let changedByBoost = zip(neutralPixels, boostedPixels).count { simd_distance($0, $1) > 0.001 }
        let neutralDepth = try OffscreenCheck.value(neutral.depth, "keep visible depth through lens adjustment")
        try OffscreenCheck.require(changedByBoost > 100 && boostedPeak > neutralPeak && boostedPeak > 1 &&
            hash(neutralDepth.metres) == hash(afterStill.visible.metres),
            "HDR highlighter acts on the linear master without changing the captured visible depth (\(neutralPeak), \(boostedPeak), \(changedByBoost))")
        photography.setLensSettings(lens)
        photography.setHDREnabled(false)

        for (name, frame) in [("before-preview", before.preview), ("before-still", before.still),
                              ("repaired-preview", after.preview), ("repaired-still", after.still)] {
            try PhotoExportSnapshot(frame: frame).writePNG(to: outputDirectory.appendingPathComponent(name + ".png"))
        }
        let wrongURL = outputDirectory.appendingPathComponent("before.heic")
        let onURL = outputDirectory.appendingPathComponent("repaired-exif.heic")
        let offURL = outputDirectory.appendingPathComponent("repaired-no-exif.heic")
        try frozenBefore.writeHDRHEIC(to: wrongURL, includeCaptureMetadata: true)
        try frozenAfter.writeHDRHEIC(to: onURL, includeCaptureMetadata: true)
        try frozenAfter.writeHDRHEIC(to: offURL, includeCaptureMetadata: false)
        let wrong = try read(wrongURL)
        let on = try read(onURL)
        let off = try read(offURL)
        let sourceExif = try exif(photoURL)
        let tags = ["DateTimeOriginal", "ExposureTime", "FocalLength", "LensModel"].filter { sourceExif[$0] != nil }
        let matched = tags.filter { tag in
            guard let expected = sourceExif[tag] as? NSObject else { return false }
            return expected.isEqual(on.exif[tag])
        }
        let metadataIndependent = tags.count >= 3 && matched.count == tags.count &&
            tags.allSatisfy { off.exif[$0] == nil } &&
            hash(on.depth.values) == hash(off.depth.values) && on.linear == off.linear
        let outputBefore = try wrong.depthAt(repairedPoint)
        let outputAfter = try on.depthAt(repairedPoint)
        let outputVirtual = try on.depthAt(wall)
        let outputPeak = peak(on.linear)
        try OffscreenCheck.require(metadataIndependent && wrong.bits == 10 && on.bits == 10 && off.bits == 10 &&
            outputPeak > 1 &&
            abs(outputBefore - beforeStill.depth(at: repairedPoint)) < tolerance &&
            abs(outputAfter - afterStill.depth(at: repairedPoint)) < tolerance &&
            outputBefore - outputAfter > 0.10 &&
            abs(outputVirtual - afterStill.depth(at: wall)) < tolerance,
            "read the repaired photo and the retained virtual box in the same HDR HEIC with independent EXIF (\(outputBefore), \(outputAfter), \(outputVirtual), \(outputPeak))")

        let project = try scene.makeProjectDocument(photography: photography)
        let file = outputDirectory.appendingPathComponent("combined-photo.balloonbox.json")
        try project.write(to: file)
        let readProject = try SceneDocument.read(from: file)
        let projectJSON = try Data(contentsOf: file)
        var branchJSON = try OffscreenCheck.value(JSONSerialization.jsonObject(with: projectJSON) as? [String: Any],
                                                  "read the project object for version compatibility")
        branchJSON["version"] = 4
        let branchProject = try JSONDecoder().decode(SceneDocument.self, from: JSONSerialization.data(withJSONObject: branchJSON))
        try OffscreenCheck.require(readProject.version == 5 && branchProject.photography == readProject.photography &&
                                   branchProject.checkpoint == readProject.checkpoint,
                                   "read legacy depth-only version 4 with the same edits and preserve version 5 for new files")
        let reopened = SceneState()
        try await reopened.open(readProject)
        let restored = PhotoBackground()
        let prepared = try await PhotoBackground.prepareDocumentPhotography(readProject.photography)
        restored.applyDocumentPhotography(prepared, workspaceCamera: reopened.editorCamera,
                                          configuration: readProject.checkpoint?.photoConfiguration)
        let restoredFrames = try await render(reopened, with: restored)
        let restoredPreview = try measure(restoredFrames.preview, scale: scale)
        let restoredStill = try measure(restoredFrames.still, scale: scale)
        let previewMatches = restoredPreview.matches(afterPreview)
        let stillMatches = restoredStill.matches(afterStill)
        let sourceAfter = try await SceneDocument.Resource.fingerprint(of: photoURL)
        let originalAfter = try OffscreenCheck.value(restored.photo?.depth, "reopen the original embedded map")
        try OffscreenCheck.require(readProject.photography?.depthEdits != nil && reopened.isPaused &&
            restored.camera == fixed && reopened.editorCamera == workspace && restored.isPhotorealistic &&
            !restored.isHDREnabled && restored.lensSettings == lens &&
            previewMatches && stillMatches && sourceAfter == input && hash(originalAfter.values) == originalDepthSHA,
            "fresh project open restores source, edited plate, lens, HDR choice, and identical HDR pixels and visible depth")
        let receipt = Receipt(originalSHA256: input, originalDepthSHA256: originalDepthSHA,
            repairedPlateSHA256: hash(afterStill.plate.map.values), affectedAuxiliarySamples: painted.count,
            previewPixelsWithRestoredOcclusion: previewFlips, stillPixelsWithRestoredOcclusion: stillFlips,
            repairedPointBeforeMetres: beforeStill.depth(at: repairedPoint), repairedPointAfterMetres: afterStill.depth(at: repairedPoint),
            repairedPointHEICBeforeMetres: outputBefore, repairedPointHEICAfterMetres: outputAfter,
            retainedVirtualPointHEICMetres: outputVirtual, neutralPeakLinearY: neutralPeak, boostedPeakLinearY: boostedPeak,
            boostChangedPixels: changedByBoost, heicBits: on.bits, heicPeakLinearY: outputPeak,
            matchingEXIFFields: matched, exifTogglePreservesHDRAndDepth: metadataIndependent,
            savedProjectVersion: readProject.version, reopenedPreviewIdentical: previewMatches,
            reopenedStillIdentical: stillMatches)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: outputDirectory.appendingPathComponent("photo-integration.json"), options: .atomic)
        print("D84 photo integration: repaired preview/still \(previewFlips)/\(stillFlips) pixels; HEIC depth \(outputBefore) -> \(outputAfter) m, virtual \(outputVirtual) m; HDR Y \(outputPeak); EXIF independent; project v\(readProject.version) reopens identically")
    }

    private typealias Frames = (preview: PhotoBackground.Frame, still: PhotoBackground.Frame)

    private static func render(_ scene: SceneState, with photography: PhotoBackground) async throws -> Frames {
        let preview = try await photography.render(objects: scene.objects, longestEdge: height, mode: .preview,
                                                   workspaceCamera: scene.editorCamera)
        let still = try await photography.render(objects: scene.objects, longestEdge: height, mode: photography.renderMode,
                                                 workspaceCamera: scene.editorCamera)
        return (preview, still)
    }

    private static func stroke(_ value: Float, on photography: PhotoBackground) throws {
        try OffscreenCheck.require(photography.beginDepthStroke(.paint(value: value, radius: 0.012), at: start),
                                   "apply depth through the product brush")
        photography.moveDepthStroke(to: end)
        photography.finishDepthStroke()
    }

    private static func makeScene(_ depth: ScreenDepth) async throws -> SceneState {
        let camera = try PhotoCameraGeometry(camera: fixed, intrinsics: depth.intrinsics, width: width, height: height)
        let direction = camera.direction(for: SIMD2(0.40, 0.605) * camera.dimensions)
        let position = camera.eye + direction * (1.28 / simd_dot(direction, camera.forward))
        let extent = SIMD2(0.30, 0.37) * camera.dimensions / camera.focal * 1.28
        let box = SceneDocument.Object(id: UUID(), kind: .box, name: "Depth witness box", position: SIMD3<Float>(position),
            rotationDegrees: .zero, size: [Float(extent.x), Float(extent.y), 0.16], fixed: true,
            isPhotographySet: false, resource: nil)
        let scene = SceneState()
        try await scene.open(SceneDocument(objects: [box], selectedID: box.id, isPaused: true,
                                           camera: SceneDocument.Camera(workspace)))
        return scene
    }

    private struct FrameRead {
        let visible: PhotoFrameDepth
        let plate: PhotoDepthSnapshot
        let linear: [SIMD4<Float>]

        func depth(at point: SIMD2<Float>) -> Float {
            visible.metres[Int(point.y * Float(visible.height)) * visible.width + Int(point.x * Float(visible.width))]
        }

        func matches(_ other: Self) -> Bool {
            linear == other.linear && CameraPhotoIntegrationCheck.hash(visible.metres) == CameraPhotoIntegrationCheck.hash(other.visible.metres) &&
                CameraPhotoIntegrationCheck.hash(plate.map.values) == CameraPhotoIntegrationCheck.hash(other.plate.map.values)
        }
    }

    private static func measure(_ frame: PhotoBackground.Frame, scale: Float) throws -> FrameRead {
        let plate = try OffscreenCheck.value(frame.photoDepth, "freeze the corrected plate in the rendered frame")
        let visible = try OffscreenCheck.value(frame.depth, "freeze the composite visible depth in the rendered frame")
        try OffscreenCheck.require(frame.image.width == width && frame.image.height == height &&
            visible.width == width && visible.height == height && visible.isRelative && plate.scale == scale,
            "HDR color, registered depth, and corrected-plate snapshot share the same composition")
        return try FrameRead(visible: visible, plate: plate, linear: CameraLensFrame.readLinear(frame.image))
    }

    private static func replacementCount(_ before: FrameRead, _ after: FrameRead, nearDepth: Float) -> Int {
        return before.visible.metres.indices.count { index in
            let x = index % width, y = index / width
            let beforePlate = before.plate.cameraDepth(x: x, y: y, width: width, height: height)
            let afterPlate = after.plate.cameraDepth(x: x, y: y, width: width, height: height)
            return beforePlate != nil && afterPlate != nil && beforePlate != afterPlate &&
                abs(before.visible.metres[index] - 1.20) < 0.005 &&
                abs(after.visible.metres[index] - nearDepth) < 0.005 &&
                simd_distance(before.linear[index], after.linear[index]) > 0.02
        }
    }

    private struct ExportRead {
        let bits: Int
        let depth: ScreenDepth
        let exif: [String: Any]
        let linear: [SIMD4<Float>]

        func depthAt(_ point: SIMD2<Float>) throws -> Float {
            try OffscreenCheck.value(depth.value(x: Int(point.x * Float(depth.width)), y: Int(point.y * Float(depth.height)),
                                                 colorWidth: depth.width, colorHeight: depth.height),
                                     "decode the native disparity witness as depth")
        }
    }

    private static func open(_ url: URL) throws -> (CGImageSource, Int) {
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "open \(url.lastPathComponent)")
        return (source, CGImageSourceGetPrimaryImageIndex(source))
    }

    private static func metadata(_ source: CGImageSource, index: Int) -> [String: Any] {
        let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        return info?[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    }

    private static func exif(_ url: URL) throws -> [String: Any] {
        let (source, index) = try open(url)
        return metadata(source, index: index)
    }

    private static func read(_ url: URL) throws -> ExportRead {
        let (source, index) = try open(url)
        let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let image = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, options), "decode HDR HEIC")
        let dictionary = try OffscreenCheck.value(CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index,
            kCGImageAuxiliaryDataTypeDisparity) as? [AnyHashable: Any], "decode native auxiliary disparity")
        let depth = try ScreenDepth(AVDepthData(fromDictionaryRepresentation: dictionary))
        try OffscreenCheck.require(image.colorSpace?.name == CGColorSpace.itur_2100_PQ &&
            image.width == width && image.height == height &&
            depth.width == width && depth.height == height && depth.accuracy == .relative,
            "independently read PQ and aligned relative HEIC disparity at the actual output dimensions")
        return try ExportRead(bits: image.bitsPerComponent, depth: depth, exif: metadata(source, index: index),
                              linear: CameraLensFrame.readLinear(image))
    }

    private nonisolated static func hash(_ values: [Float]) -> String {
        values.withUnsafeBytes { SHA256.hash(data: Data($0)).map { String(format: "%02x", $0) }.joined() }
    }

    private static func peak(_ samples: [SIMD4<Float>]) -> Float {
        samples.reduce(0) { max($0, simd_dot($1, [0.228975, 0.691739, 0.079287, 0])) }
    }
}
