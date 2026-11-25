import CryptoKit
import Foundation

@MainActor
enum SceneLightingDocumentCheck {
    private static let fixtureSHA256 = "2569e49a243c69fe05e7923534103cac6656b2860c1851b9e8cbbd415e98e579"
    private static let fixedCamera = WorkspaceCamera(focus: [0, 0.16, 0], yaw: 0, tilt: 0.19, distance: 3.5)
    private static let editorCamera = WorkspaceCamera(focus: [0.21, 0.32, 0.12], yaw: 0.42, tilt: 0.21, distance: 3.8)
    private static let tunedLight = PhotoLighting(source: [0.86, 0.146], keyColor: [0.95, 0.42, 0.16],
                                                  fillColor: [0.16, 0.21, 0.48], fillFraction: 0.27)
    private static let receiver = PhotoShadowReceiver(first: [0.12, 0.54], second: [0.88, 0.94], height: 0)!

    private struct ShadowRay: Encodable {
        let pixel: Int
        let point: SIMD3<Double>
        let linearMultiplier: SIMD3<Double>
    }

    private struct ShadowReceipt: Codable, Equatable {
        let rays: Int
        let centroidX: Double
        let linearMultiplier: SIMD3<Double>
        let raysSHA256: String
    }

    private struct ImageReceipt: Codable, Equatable {
        let width: Int
        let height: Int
        let rgbaSHA256: String
        let pngSHA256: String
        let shadow: ShadowReceipt?
    }

    private struct Rendered {
        let image: RGBAImage
        let receipt: ImageReceipt
        let shadowPixels: [Int]
    }

    private struct SaveReceipt: Codable {
        let writerPID: Int32
        let photoPath: String
        let photoSHA256: String
        let sceneSHA256: String
        let object: SceneDocument.Object
        let workspaceCamera: SceneDocument.Camera
        let photoCamera: SceneDocument.Camera
        let lighting: SceneDocument.Photography.Lighting
        let receiver: SceneDocument.Photography.Receiver
        let estimated: ImageReceipt
        let before: ImageReceipt
        let noReceiver: ImageReceipt
        let changedShadowPixels: Int
        let disabledLightingRestored: Bool
    }

    private struct ReopenReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let photoSHA256: String
        let sceneSHA256: String
        let object: SceneDocument.Object
        let workspaceCamera: SceneDocument.Camera
        let photoCamera: SceneDocument.Camera
        let lighting: SceneDocument.Photography.Lighting
        let receiver: SceneDocument.Photography.Receiver
        let reopened: ImageReceipt
    }

    private struct WrongPhotoReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let resolvedPath: String
        let savedPhotoSHA256: String
        let replacementPhotoSHA256: String
        let restoredObjects: Int
        let photoApplied: Bool
        let lightingEnabled: Bool
        let lightingApplied: Bool
        let receiverApplied: Bool
        let retainedSceneSHA256: String
    }

    static func save(photoURL: URL, sceneFile: URL, outputDirectory: URL) async throws {
        let sourceBytes = try Data(contentsOf: photoURL)
        let photoHash = digest(sourceBytes)
        try OffscreenCheck.require(photoHash == fixtureSHA256, "use the original left-lit photo receiver fixture")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let box = SceneDocument.Object(id: UUID(), kind: .box, name: "Photo receiver shadow blocker",
                                       position: [0, 0.32, 0], rotationDegrees: .zero, size: [0.30, 0.64, 0.30],
                                       fixed: true, isPhotographySet: false, resource: nil)
        let scene = SceneState()
        try await scene.open(SceneDocument(objects: [box], selectedID: box.id, isPaused: true,
                                           camera: SceneDocument.Camera(fixedCamera)))
        let photography = PhotoBackground()
        try await photography.load(from: photoURL, camera: scene.editorCamera)
        scene.setViewCamera(editorCamera)
        photography.setPhotorealistic(true)
        let estimatedLight = try OffscreenCheck.value(photography.photoLighting, "estimate the original photo light")
        photography.setPhotoLightingEnabled(true)
        try OffscreenCheck.require(estimatedLight.source.x < 0.5 &&
                                   photography.setShadowReceiver(receiver), "install the receiver in the fixed photo camera")
        let estimated = try await render(scene, photography: photography, blocker: box.id,
                                         to: outputDirectory.appendingPathComponent("lighting-scene-estimated.png"))

        photography.setPhotoLighting(tunedLight)
        let before = try await render(scene, photography: photography, blocker: box.id,
                                       to: outputDirectory.appendingPathComponent("lighting-scene-before.png"))
        let estimatedShadow = try OffscreenCheck.value(estimated.receipt.shadow, "the estimated light casts a receiver shadow")
        let tunedShadow = try OffscreenCheck.value(before.receipt.shadow, "the manually tuned light casts a receiver shadow")
        let center = Double(before.image.width) / 2
        let multiplier = tunedShadow.linearMultiplier
        try OffscreenCheck.require(estimatedShadow.centroidX > center && tunedShadow.centroidX < center &&
                                   abs(multiplier.x - multiplier.z) > 0.1,
                                   "manual direction moves the shadow and manual color changes its RGB attenuation")

        try OffscreenCheck.require(photography.setShadowReceiver(nil), "clear the receiver for the pixel comparison")
        let noReceiver = try await render(scene, photography: photography, blocker: box.id,
                                          to: outputDirectory.appendingPathComponent("lighting-scene-no-receiver.png"))
        let changedShadowPixels = before.shadowPixels.filter { before.image[$0] != noReceiver.image[$0] }.count
        try OffscreenCheck.require(noReceiver.receipt.shadow == nil && changedShadowPixels > 0,
                                   "clearing only the receiver removes the recorded and visible shadow")
        try OffscreenCheck.require(photography.setShadowReceiver(receiver), "restore the receiver for scene save")

        photography.setPhotoLightingEnabled(false)
        let disabled = try OffscreenCheck.value(photography.makeDocumentPhotography(), "save the disabled light state")
        let disabledRestore = try await PhotoBackground.prepareDocumentPhotography(disabled)
        let disabledPhotography = PhotoBackground()
        disabledPhotography.applyDocumentPhotography(disabledRestore, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(disabled.lighting?.enabled == false && !disabledPhotography.usesPhotoLighting &&
                                   disabledPhotography.photoLighting == tunedLight && disabledPhotography.shadowReceiver == receiver,
                                   "restore disabled lighting with the manual settings and receiver available")
        photography.setPhotoLightingEnabled(true)

        let document = try scene.makeDocument(photography: photography.makeDocumentPhotography())
        let saved = try OffscreenCheck.value(document.photography, "the scene contains the photo record")
        let lighting = try OffscreenCheck.value(saved.lighting, "the scene contains lighting")
        let savedReceiver = try OffscreenCheck.value(saved.receiver, "the scene contains the shadow receiver")
        let originalPath = canonicalPath(try saved.resource.resolve())
        try OffscreenCheck.require(originalPath == canonicalPath(photoURL) && saved.resource.sha256 == photoHash &&
                                   saved.camera.value == fixedCamera && document.camera.value == editorCamera &&
                                   document.objects == [box] && document.selectedID == box.id && document.isPaused &&
                                   saved.showsPreview && saved.isPhotorealistic && lighting.enabled &&
                                   lighting.source == tunedLight.source && lighting.keyColor == tunedLight.keyColor &&
                                   lighting.fillColor == tunedLight.fillColor && lighting.fillFraction == tunedLight.fillFraction &&
                                   savedReceiver.lower == receiver.lower && savedReceiver.upper == receiver.upper &&
                                   savedReceiver.height == receiver.height,
                                   "save the manual light, receiver, two cameras and object with the exact photo reference")
        try document.write(to: sceneFile)
        let sceneBytes = try Data(contentsOf: sceneFile)
        let json = String(decoding: sceneBytes, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        let unchangedSource = try Data(contentsOf: photoURL) == sourceBytes
        try OffscreenCheck.require(unchangedSource && !json.contains(sourceBytes.base64EncodedString()),
                                   "save the photo reference while keeping the source bytes unchanged")
        let receipt = SaveReceipt(writerPID: ProcessInfo.processInfo.processIdentifier,
                                  photoPath: originalPath, photoSHA256: photoHash, sceneSHA256: digest(sceneBytes),
                                  object: box, workspaceCamera: document.camera, photoCamera: saved.camera,
                                  lighting: lighting, receiver: savedReceiver, estimated: estimated.receipt,
                                  before: before.receipt, noReceiver: noReceiver.receipt,
                                  changedShadowPixels: changedShadowPixels, disabledLightingRestored: true)
        try write(receipt, to: outputDirectory.appendingPathComponent("lighting-scene-save.json"))
        print("Saved photo lighting and receiver; clearing the receiver changed \(changedShadowPixels) shadow pixels")
    }

    static func reopen(sceneFile: URL, outputDirectory: URL, expectWrongPhoto: Bool) async throws {
        let saveURL = outputDirectory.appendingPathComponent("lighting-scene-save.json")
        let original = try JSONDecoder().decode(SaveReceipt.self, from: Data(contentsOf: saveURL))
        let pid = ProcessInfo.processInfo.processIdentifier
        let sceneBytes = try Data(contentsOf: sceneFile)
        try OffscreenCheck.require(pid != original.writerPID && digest(sceneBytes) == original.sceneSHA256,
                                   "reopen the original saved scene in an independent process")
        let document = try SceneDocument.read(from: sceneFile)
        let saved = try OffscreenCheck.value(document.photography, "the original photo record")
        let resolved = try saved.resource.resolve()
        let observedSHA256 = try digest(Data(contentsOf: resolved))
        try OffscreenCheck.require(canonicalPath(resolved) == original.photoPath && resolved.lastPathComponent == saved.resource.filename &&
                                   saved.resource.sha256 == original.photoSHA256 && saved.camera == original.photoCamera &&
                                   saved.lighting == original.lighting && saved.receiver == original.receiver,
                                   "the original bookmark resolves to the same path and the original calibration remains stored")
        let prepared = try await PhotoBackground.prepareDocumentPhotography(document.photography)
        let scene = SceneState()
        let photography = PhotoBackground()
        try await scene.open(document)
        photography.applyDocumentPhotography(prepared, workspaceCamera: scene.editorCamera)
        let restored = try scene.makeDocument(photography: photography.makeDocumentPhotography())
        try OffscreenCheck.require(restored == document && restored.objects == [original.object] &&
                                   scene.objects.count == 1 && scene.selectedObject?.id == original.object.id &&
                                   scene.isPaused && SceneDocument.Camera(scene.editorCamera) == original.workspaceCamera,
                                   "restore the original object pose, selection, and workspace camera")

        if expectWrongPhoto {
            let replacement = try FixedCameraPhoto.load(from: resolved)
            try OffscreenCheck.require(observedSHA256 != original.photoSHA256 &&
                                       replacement.color.width == original.before.width &&
                                       replacement.color.height == original.before.height &&
                                       photography.photo == nil && photography.photoLighting == nil &&
                                       !photography.usesPhotoLighting && photography.shadowReceiver == nil &&
                                       photography.depthScale == nil && photography.unavailableDocumentPhotography == saved,
                                       "reject a valid same-size, same-name replacement and withhold the original calibration")
            let retainedURL = outputDirectory.appendingPathComponent("lighting-scene-wrong-photo.balloonbox.json")
            try restored.write(to: retainedURL)
            let retainedBytes = try Data(contentsOf: retainedURL)
            try OffscreenCheck.require(retainedBytes == sceneBytes, "resaving preserves the original scene record byte for byte")
            let receipt = WrongPhotoReceipt(readerPID: pid, writerPID: original.writerPID,
                                            resolvedPath: canonicalPath(resolved), savedPhotoSHA256: original.photoSHA256,
                                            replacementPhotoSHA256: observedSHA256, restoredObjects: scene.objects.count,
                                            photoApplied: photography.photo != nil, lightingEnabled: photography.usesPhotoLighting,
                                            lightingApplied: photography.photoLighting != nil, receiverApplied: photography.shadowReceiver != nil,
                                            retainedSceneSHA256: digest(retainedBytes))
            try write(receipt, to: outputDirectory.appendingPathComponent("lighting-scene-wrong-photo.json"))
            print("Reopened \(scene.objects.count) scene object with the same-name photo replacement rejected")
            return
        }

        try OffscreenCheck.require(observedSHA256 == original.photoSHA256 &&
                                   photography.photo != nil && photography.unavailableDocumentPhotography == nil &&
                                   photography.camera == fixedCamera && photography.camera != scene.editorCamera &&
                                   photography.showsPreview && photography.isPhotorealistic &&
                                   photography.usesPhotoLighting && photography.photoLighting == tunedLight &&
                                   photography.shadowReceiver == receiver,
                                   "reopen the original photo with its fixed camera, manual light and shadow receiver")
        let reopened = try await render(scene, photography: photography, blocker: original.object.id,
                                         to: outputDirectory.appendingPathComponent("lighting-scene-reopened.png"))
        try OffscreenCheck.require(reopened.receipt == original.before,
                                   "independent reopen preserves PNG bytes, RGBA pixels and every recorded receiver shadow ray")
        let receipt = ReopenReceipt(readerPID: pid, writerPID: original.writerPID, photoSHA256: observedSHA256,
                                    sceneSHA256: original.sceneSHA256, object: original.object,
                                    workspaceCamera: original.workspaceCamera, photoCamera: original.photoCamera,
                                    lighting: original.lighting, receiver: original.receiver, reopened: reopened.receipt)
        try write(receipt, to: outputDirectory.appendingPathComponent("lighting-scene-reopened.json"))
        print("Reopened photo lighting scene in process \(pid), with the original PNG and shadow ray evidence")
    }

    private static func render(_ scene: SceneState, photography: PhotoBackground, blocker: UUID,
                               to url: URL) async throws -> Rendered {
        let frame = try await photography.render(objects: scene.objects, mode: photography.renderMode,
                                                  captureEvidence: true, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "all fixture objects render")
        let evidence = try OffscreenCheck.value(frame.transmission, "photorealistic ray evidence")
        let image = try RGBAImage(frame.image)
        let shadowRays = try evidence.rays.keys.sorted().compactMap { pixel -> ShadowRay? in
            guard let ray = evidence.rays[pixel]?.receiverShadow else { return nil }
            let center = SIMD2(Double(pixel % image.width) + 0.5, Double(pixel / image.width) + 0.5)
            try OffscreenCheck.require(ray.blocker == blocker &&
                                       receiver.contains(center / SIMD2(Double(image.width), Double(image.height))),
                                       "receiver shadows stay within the registered rectangle and identify the scene blocker")
            return ShadowRay(pixel: pixel, point: ray.point, linearMultiplier: ray.linearMultiplier)
        }
        let shadow = try shadowRays.first.map { first in
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let centroidX = Double(shadowRays.reduce(0) { $0 + $1.pixel % image.width }) / Double(shadowRays.count)
            return try ShadowReceipt(rays: shadowRays.count, centroidX: centroidX, linearMultiplier: first.linearMultiplier,
                                     raysSHA256: digest(encoder.encode(shadowRays)))
        }
        try PhotoExportSnapshot(frame: frame).writePNG(to: url)
        let pngBytes = try Data(contentsOf: url)
        let receipt = ImageReceipt(width: image.width, height: image.height, rgbaSHA256: digest(Data(image.bytes)),
                                   pngSHA256: digest(pngBytes), shadow: shadow)
        return Rendered(image: image, receipt: receipt, shadowPixels: shadowRays.map(\.pixel))
    }

    private static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func write(_ receipt: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: url, options: .atomic)
    }
}
