#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum PhotoExportCheck {
    private struct Export: Encodable {
        let filename: String
        let mode: String
        let dimensions: [Int]
        let decodedPixelsMatch: Bool
        let colorProfile: String
        let iccMatches: Bool
        let bytes: Int
        let sha256: String
    }

    private struct Report: Encodable {
        let exportedImages: [Export]
        let depthSource: String
        let depthSourceSHA256: String
        let depthSourceEXIFOrientation: UInt32
        let depthPreviewOccludedPixels: Int
        let depthPreviewVisiblePixels: Int
        let studioPreviewPixelsChangedAfterCapture: Int
        let depthStillPixelsChangedAfterCapture: Int
    }

    static func run(depthURL: URL, outputDirectory: URL) async throws {
        let scene = SceneState()
        let balloon = try OffscreenCheck.value(scene.selectedObject, "default photography balloon")
        let camera = WorkspaceCamera(focus: [0, 1, 0], yaw: 0, tilt: 0, distance: 3)
        scene.editorCamera = camera
        scene.setPosition([0, 1, 1], for: balloon.id)
        let photography = PhotoBackground()
        photography.presentScene(camera: camera)
        let studioPreview = try await capture(photography, scene: scene, still: false, longestEdge: 960)
        let studioStill = try await capture(photography, scene: scene, still: true)
        scene.setPosition([0.35, 1, 1], for: balloon.id)
        let movedStudio = try await capture(photography, scene: scene, still: false, longestEdge: 960)
        let studioChanges = try changedPixels(studioPreview.image, movedStudio.image)
        try OffscreenCheck.require(studioChanges > 0, "moving the balloon changes a later studio preview")

        scene.setPosition([0, 1, 1], for: balloon.id)
        try await photography.load(from: depthURL, camera: camera)
        let photo = try OffscreenCheck.value(photography.photo, "import the existing relative-depth HEIC fixture")
        try OffscreenCheck.require(photo.auxiliaryKind == .depth &&
                                   photography.needsDepthScale && photography.depthScale == nil,
                                   "the fixture has usable unaligned relative depth")
        let originalSize = [photo.color.width, photo.color.height]
        let previewEdge = max(1, max(photo.color.width, photo.color.height) / 2)
        let unaligned = try await capture(photography, scene: scene, still: false, longestEdge: previewEdge)
        let referenceSelected = photography.selectReference(at: [0.5, 0.24])
        let depthAligned = photography.alignDepth(referenceMetres: 1.25)
        try OffscreenCheck.require(referenceSelected && depthAligned, "align depth at the fixture's near reference")
        let depthPreview = try await capture(photography, scene: scene, still: false, longestEdge: previewEdge)
        let (occluded, visible) = try depthCoverage(photo: photo, before: unaligned.image, after: depthPreview.image)
        try OffscreenCheck.require(occluded > 0 && visible > 0, "aligned photo hides near pixels and keeps far balloon pixels")
        let depthStill = try await capture(photography, scene: scene, still: true)
        scene.setPosition([-0.35, 1, 1], for: balloon.id)
        let movedDepthStill = try await capture(photography, scene: scene, still: true)
        let depthChanges = try changedPixels(depthStill.image, movedDepthStill.image)
        try OffscreenCheck.require(depthChanges > 0, "moving the balloon changes a later depth-photo still")
        photography.setPhotorealistic(false)

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let samples: [(String, PhotoExportSnapshot, String)] = [
            ("studio-preview", studioPreview, "preview"),
            ("studio-still", studioStill, "photorealistic"),
            ("depth-preview", depthPreview, "preview"),
            ("depth-still", depthStill, "photorealistic"),
        ]
        let exports = try samples.map { name, snapshot, expectedMode in
            let url = outputDirectory.appendingPathComponent(name).appendingPathExtension("png")
            let exported = try writeAndRead(snapshot, to: url)
            try OffscreenCheck.require(exported.mode == expectedMode, "\(name) retains the mode of the captured frame")
            return exported
        }
        try OffscreenCheck.require(exports[0].dimensions == [960, 640] && exports[1].dimensions == [960, 640],
                                   "both studio exports keep the native studio composition")
        try OffscreenCheck.require(exports[3].dimensions == originalSize &&
                                   exports[2].dimensions.max() == previewEdge && exports[2].dimensions != originalSize,
                                   "depth still keeps the oriented original size and preview keeps its rendered size")

        let report = Report(exportedImages: exports, depthSource: depthURL.lastPathComponent,
                            depthSourceSHA256: digest(try Data(contentsOf: depthURL)),
                            depthSourceEXIFOrientation: photo.orientation.rawValue,
                            depthPreviewOccludedPixels: occluded, depthPreviewVisiblePixels: visible,
                            studioPreviewPixelsChangedAfterCapture: studioChanges,
                            depthStillPixelsChangedAfterCapture: depthChanges)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("photo-export.json"), options: .atomic)
        for item in exports {
            print("\(item.filename): \(item.dimensions[0])×\(item.dimensions[1]), \(item.colorProfile), exact RGBA round trip")
        }
        print("Depth preview: \(occluded) occluded, \(visible) still visible; frozen frame differs from later studio/depth frames at \(studioChanges)/\(depthChanges) pixels")
    }

    private static func capture(_ photography: PhotoBackground, scene: SceneState, still: Bool,
                                longestEdge: Int? = nil) async throws -> PhotoExportSnapshot {
        photography.setPhotorealistic(still)
        let frame = try await photography.render(objects: scene.objects, longestEdge: longestEdge,
                                                 mode: photography.renderMode, workspaceCamera: scene.editorCamera)
        return PhotoExportSnapshot(frame: frame)
    }

    private static func depthCoverage(photo: FixedCameraPhoto, before: CGImage, after: CGImage) throws -> (Int, Int) {
        let unaligned = try LinearPhotoImage(before)
        let aligned = try LinearPhotoImage(after)
        let base = try LinearPhotoImage(photo.color, width: aligned.width, height: aligned.height)
        var occluded = 0
        var visible = 0
        for pixel in 0..<(aligned.width * aligned.height) where unaligned[pixel] != base[pixel] {
            if aligned[pixel] == base[pixel] { occluded += 1 }
            if aligned[pixel] == unaligned[pixel] { visible += 1 }
        }
        return (occluded, visible)
    }

    private static func changedPixels(_ a: CGImage, _ b: CGImage) throws -> Int {
        try OffscreenCheck.require(a.width == b.width && a.height == b.height, "compared frames have the same dimensions")
        let before = try RGBAImage(a)
        let after = try RGBAImage(b)
        return (0..<(a.width * a.height)).count { before[$0] != after[$0] }
    }

    private static func writeAndRead(_ snapshot: PhotoExportSnapshot, to url: URL) throws -> Export {
        try snapshot.writePNG(to: url)
        let data = try Data(contentsOf: url)
        let source = try OffscreenCheck.value(CGImageSourceCreateWithData(data as CFData, nil), "read exported image")
        try OffscreenCheck.require((CGImageSourceGetType(source) as String?) == UTType.png.identifier &&
                                   CGImageSourceGetCount(source) == 1, "read a single genuine PNG image")
        let decoded = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, 0, nil), "decode exported PNG")
        let sdr = try PhotoOutput.sdrPNGImage(snapshot.image)
        let sourceICC = try OffscreenCheck.value(sdr.colorSpace?.copyICCData(), "SDR export ICC profile")
        // 6e43d95: SDR PNGs keep Display P3 at 16 bits; only an 8-bit sRGB master passes through unchanged.
        let passthrough = snapshot.image.bitsPerComponent == 8 && snapshot.image.colorSpace?.name == CGColorSpace.sRGB
        try OffscreenCheck.require(passthrough
                                   ? sdr.colorSpace?.name == CGColorSpace.sRGB && decoded.bitsPerComponent == 8
                                   : sdr.colorSpace?.name == CGColorSpace.displayP3 && decoded.bitsPerComponent == 16,
                                   "explicit PNG uses 16-bit Display P3, or keeps an 8-bit sRGB master")
        let decodedICC = try OffscreenCheck.value(decoded.colorSpace?.copyICCData(), "decoded PNG ICC profile")
        let iccMatches = (sourceICC as Data) == (decodedICC as Data)
        let pixelsMatch = try changedPixels(sdr, decoded) == 0
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        let orientation = (properties?[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        try OffscreenCheck.require(iccMatches && pixelsMatch && orientation == 1,
                                   "PNG preserves the captured RGBA values, ICC profile and upright composition")
        let profile = try OffscreenCheck.value(properties?[kCGImagePropertyProfileName as String] as? String,
                                              "decoded PNG profile name")
        let mode: String = switch snapshot.mode {
        case .preview: "preview"
        case .photorealistic: "photorealistic"
        }
        return Export(filename: url.lastPathComponent, mode: mode, dimensions: [decoded.width, decoded.height],
                      decodedPixelsMatch: pixelsMatch, colorProfile: profile, iccMatches: iccMatches,
                      bytes: data.count, sha256: digest(data))
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
