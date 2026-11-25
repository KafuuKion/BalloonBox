import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

@MainActor
enum ScenePhotoDocumentCheck {
    private static let fixtureSHA256 = "290ad5d98f2a1cd5c0e472b110765ebd0a2238402c84a6fd2d66268dc8dae18c"
    private static let fixedCamera = WorkspaceCamera(focus: [0, 1, 0], yaw: 0, tilt: 0, distance: 3)
    private static let editedCamera = WorkspaceCamera(focus: [0.21, 1.13, 0.12], yaw: 0.65, tilt: 0.18, distance: 3.7)
    private static let referencePoint: SIMD2<Float> = [0.5, 0.24]
    private static let referenceMetres = 1.25

    private struct Occlusion: Codable, Equatable {
        let hiddenByNearRegion: Int
        let visibleInFarRegion: Int
    }

    private struct ImageReceipt: Codable, Equatable {
        let width: Int
        let height: Int
        let rgbaSHA256: String
    }

    private struct SaveReceipt: Codable {
        let writerPID: Int32
        let photoSHA256: String
        let photoBytes: Int
        let sceneSHA256: String
        let sceneBytes: Int
        let objectID: UUID
        let objectPosition: SIMD3<Float>
        let workspaceCamera: SceneDocument.Camera
        let photoCamera: SceneDocument.Camera
        let sourceEXIFOrientation: UInt32
        let referencePoint: SIMD2<Float>
        let alignedReferenceMetres: Double
        let registeredScale: Float
        let occlusion: Occlusion
        let preview: ImageReceipt
        let still: ImageReceipt
    }

    private struct ReopenReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let objectID: UUID
        let objectPosition: SIMD3<Float>
        let workspaceCamera: SceneDocument.Camera
        let photoCamera: SceneDocument.Camera
        let referencePoint: SIMD2<Float>
        let alignedReferenceMetres: Double
        let registeredScale: Float
        let occlusion: Occlusion
        let preview: ImageReceipt
        let still: ImageReceipt
    }

    private struct MissingReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let unavailablePhoto: String
        let restoredObjects: Int
        let savedPhotographyRetained: Bool
    }

    static func save(photoURL: URL, sceneFile: URL, outputDirectory: URL) async throws {
        let source = try Data(contentsOf: photoURL, options: .mappedIfSafe)
        let photoHash = digest(source)
        try OffscreenCheck.require(photoHash == fixtureSHA256, "use the original EXIF 6 relative-depth fixture")
        let scene = SceneState()
        scene.isPaused = true
        let object = try OffscreenCheck.value(scene.selectedObject, "the fixture balloon")
        scene.setPosition([0, 1, 1], for: object.id)
        scene.setViewCamera(fixedCamera)

        let photography = PhotoBackground()
        try await photography.load(from: photoURL, camera: scene.editorCamera)
        let photo = try OffscreenCheck.value(photography.photo, "the production HEIF import")
        try OffscreenCheck.require(photo.auxiliaryKind == .depth && photography.needsDepthScale &&
                                   photography.depthScale == nil && photo.orientation.rawValue == 6 &&
                                   photo.color.width == 128 && photo.color.height == 192,
                                   "the HEIF is upright with unaligned relative depth")
        scene.setViewCamera(editedCamera)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let unaligned = try await render(scene, photography: photography, mode: .preview,
                                         to: outputDirectory.appendingPathComponent("photo-scene-unaligned.png"))
        try OffscreenCheck.require(photography.selectReference(at: referencePoint) &&
                                   photography.alignDepth(referenceMetres: referenceMetres),
                                   "register depth with the actual near reference sample")
        photography.setPhotorealistic(true)
        let preview = try await render(scene, photography: photography, mode: .preview,
                                        to: outputDirectory.appendingPathComponent("photo-scene-before-preview.png"))
        let still = try await render(scene, photography: photography, mode: photography.renderMode,
                                      to: outputDirectory.appendingPathComponent("photo-scene-before-still.png"))
        let coverage = try occlusion(photo: photo, unaligned: unaligned, aligned: preview)

        let document = try scene.makeDocument(photography: photography.makeDocumentPhotography())
        let saved = try OffscreenCheck.value(document.photography, "the scene contains a photo record")
        let originalPath = try saved.resource.resolve().standardizedFileURL.resolvingSymlinksInPath()
        let scale = try OffscreenCheck.value(saved.registeredScale, "the saved relative-depth scale")
        let alignedMetres = try OffscreenCheck.value(photography.alignedReferenceMetres, "the near reference in metres")
        try OffscreenCheck.require(originalPath == photoURL.standardizedFileURL.resolvingSymlinksInPath() &&
                                   saved.camera.value == fixedCamera && document.camera.value == editedCamera &&
                                   saved.referencePoint == referencePoint && scale == photography.depthScale &&
                                   abs(alignedMetres - referenceMetres) < 1e-6 &&
                                   saved.showsPreview && saved.isPhotorealistic,
                                   "save the original file reference, separate cameras, depth alignment and view mode")
        try document.write(to: sceneFile)
        let bytes = try Data(contentsOf: sceneFile)
        let json = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        try OffscreenCheck.require(!json.contains(source.base64EncodedString()), "the scene contains no embedded source HEIF")
        let position = try OffscreenCheck.value(scene.selectedObject?.position, "the saved object location")
        let receipt = SaveReceipt(writerPID: ProcessInfo.processInfo.processIdentifier,
                                  photoSHA256: photoHash, photoBytes: source.count,
                                  sceneSHA256: digest(bytes), sceneBytes: bytes.count,
                                  objectID: object.id, objectPosition: position, workspaceCamera: document.camera,
                                  photoCamera: saved.camera, sourceEXIFOrientation: photo.orientation.rawValue,
                                  referencePoint: referencePoint, alignedReferenceMetres: alignedMetres,
                                  registeredScale: scale, occlusion: coverage,
                                  preview: imageReceipt(preview), still: imageReceipt(still))
        try write(receipt, to: outputDirectory.appendingPathComponent("photo-scene-save.json"))
        print("Saved HEIF composition, depth scale \(scale), near hidden \(coverage.hiddenByNearRegion), far visible \(coverage.visibleInFarRegion)")
    }

    static func reopen(sceneFile: URL, outputDirectory: URL, expectMissing: Bool) async throws {
        let saveURL = outputDirectory.appendingPathComponent("photo-scene-save.json")
        let original = try JSONDecoder().decode(SaveReceipt.self, from: Data(contentsOf: saveURL))
        let pid = ProcessInfo.processInfo.processIdentifier
        let sceneHash = try digest(Data(contentsOf: sceneFile))
        try OffscreenCheck.require(pid != original.writerPID && sceneHash == original.sceneSHA256,
                                   "reopen the same saved scene in an independent process")

        let document = try SceneDocument.read(from: sceneFile)
        let saved = try OffscreenCheck.value(document.photography, "the persisted HEIF backdrop")
        let scene = SceneState()
        let photography = PhotoBackground()
        let prepared = try await PhotoBackground.prepareDocumentPhotography(document.photography)
        try await scene.open(document)
        photography.applyDocumentPhotography(prepared, workspaceCamera: scene.editorCamera)
        let restored = try scene.makeDocument(photography: photography.makeDocumentPhotography())
        let position = try OffscreenCheck.value(scene.selectedObject?.position, "the reopened object location")
        try OffscreenCheck.require(scene.selectedObject?.id == original.objectID && position == original.objectPosition &&
                                   scene.isPaused && SceneDocument.Camera(scene.editorCamera) == original.workspaceCamera &&
                                   restored == document,
                                   "restore every object and preserve the saved photography record")
        if expectMissing {
            try OffscreenCheck.require(photography.photo == nil && photography.depthScale == nil &&
                                       photography.unavailableDocumentPhotography == saved,
                                       "missing photo leaves the scene editable without applying its calibration")
            let kept = outputDirectory.appendingPathComponent("photo-scene-missing.balloonbox.json")
            try restored.write(to: kept)
            let checked = try SceneDocument.read(from: kept)
            try OffscreenCheck.require(checked == document, "a later save preserves the unavailable photo reference")
            let receipt = MissingReceipt(readerPID: pid, writerPID: original.writerPID, unavailablePhoto: saved.resource.filename,
                                         restoredObjects: scene.objects.count, savedPhotographyRetained: true)
            try write(receipt, to: outputDirectory.appendingPathComponent("photo-scene-missing.json"))
            print("Reopened \(scene.objects.count) scene objects with the unavailable HEIF reference retained")
            return
        }

        let photo = try OffscreenCheck.value(photography.photo, "the independently reopened HEIF")
        let alignedMetres = try OffscreenCheck.value(photography.alignedReferenceMetres, "the reopened reference in metres")
        try OffscreenCheck.require(photography.camera == original.photoCamera.value &&
                                   photography.camera != scene.editorCamera &&
                                   photography.reference?.point == original.referencePoint &&
                                   photography.depthScale == original.registeredScale &&
                                   alignedMetres == original.alignedReferenceMetres &&
                                   photography.showsPreview && photography.isPhotorealistic &&
                                   photo.auxiliaryKind == .depth && photo.orientation.rawValue == original.sourceEXIFOrientation,
                                   "restore the original photo camera, reference point, depth and photography mode")
        let preview = try await render(scene, photography: photography, mode: .preview,
                                        to: outputDirectory.appendingPathComponent("photo-scene-reopened-preview.png"))
        let still = try await render(scene, photography: photography, mode: photography.renderMode,
                                      to: outputDirectory.appendingPathComponent("photo-scene-reopened-still.png"))
        let unalignedURL = outputDirectory.appendingPathComponent("photo-scene-unaligned.png")
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(unalignedURL as CFURL, nil), "unaligned PNG")
        let unaligned = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, 0, nil), "unaligned image")
        let coverage = try occlusion(photo: photo, unaligned: RGBAImage(unaligned), aligned: preview)
        let previewReceipt = imageReceipt(preview), stillReceipt = imageReceipt(still)
        try OffscreenCheck.require(coverage == original.occlusion && previewReceipt == original.preview && stillReceipt == original.still,
                                   "preserve near and far occlusion and exact RGBA in both photography modes")
        let receipt = ReopenReceipt(readerPID: pid, writerPID: original.writerPID, objectID: original.objectID,
                                    objectPosition: position, workspaceCamera: original.workspaceCamera, photoCamera: original.photoCamera,
                                    referencePoint: original.referencePoint, alignedReferenceMetres: alignedMetres,
                                    registeredScale: original.registeredScale,
                                    occlusion: coverage, preview: previewReceipt, still: stillReceipt)
        try write(receipt, to: outputDirectory.appendingPathComponent("photo-scene-reopened.json"))
        print("Reopened HEIF scene in process \(pid), with matching fixed-camera preview and still pixels")
    }

    private static func render(_ scene: SceneState, photography: PhotoBackground, mode: PhotoBackground.RenderMode,
                               to url: URL) async throws -> RGBAImage {
        let frame = try await photography.render(objects: scene.objects, mode: mode, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "all fixture objects render")
        try PhotoExportSnapshot(frame: frame).writePNG(to: url)
        return try RGBAImage(frame.image)
    }

    private static func occlusion(photo: FixedCameraPhoto, unaligned: RGBAImage, aligned: RGBAImage) throws -> Occlusion {
        let depth = try OffscreenCheck.value(photo.depth, "HEIF depth")
        let source = try RGBAImage(photo.color)
        try OffscreenCheck.require(source.width == unaligned.width && source.height == unaligned.height &&
                                   source.width == aligned.width && source.height == aligned.height,
                                   "occlusion comparison uses the same oriented photograph")
        var hidden = 0, visible = 0
        for pixel in 0..<(source.width * source.height) where unaligned[pixel] != source[pixel] {
            guard let sample = depth.value(x: pixel % source.width, y: pixel / source.width,
                                           colorWidth: source.width, colorHeight: source.height) else { continue }
            if sample < 1.1 {
                try OffscreenCheck.require(aligned[pixel] == source[pixel], "near HEIF region occludes the balloon")
                hidden += 1
            } else if sample > 3.9 {
                try OffscreenCheck.require(aligned[pixel] == unaligned[pixel], "far HEIF region preserves the balloon")
                visible += 1
            }
        }
        try OffscreenCheck.require(hidden > 0 && visible > 0, "the scene projects onto both depth regions")
        return Occlusion(hiddenByNearRegion: hidden, visibleInFarRegion: visible)
    }

    private static func imageReceipt(_ pixels: RGBAImage) -> ImageReceipt {
        ImageReceipt(width: pixels.width, height: pixels.height, rgbaSHA256: digest(Data(pixels.bytes)))
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func write<T: Encodable>(_ receipt: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: url, options: .atomic)
    }
}
