import AppKit
import CryptoKit
import Foundation
import Metal
import RealityKit
import simd

@MainActor
enum SceneVRMDocumentCheck {
    private static let twistFingerprint = "12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2"
    private static let usdzFingerprint = "88ad0b6156058b4e8fb53ac483204ab665c37e6632f7ad4a0164d29c6d006756"
    private static let photoFingerprint = "290ad5d98f2a1cd5c0e472b110765ebd0a2238402c84a6fd2d66268dc8dae18c"
    private static let photoCamera = WorkspaceCamera(focus: [0.25, 1, 0], yaw: 0, tilt: 0, distance: 3.8)
    private static let workspaceCamera = WorkspaceCamera(focus: [-0.1, 1.05, 0.2], yaw: 0.4, tilt: 0.12, distance: 4.3)

    private struct ImageReceipt: Codable, Equatable {
        let width: Int
        let height: Int
        let rgbaSHA256: String
    }

    private struct Frames: Codable, Equatable {
        let preview: ImageReceipt
        let still: ImageReceipt
    }

    private struct SaveReceipt: Codable {
        let writerPID: Int32
        let sceneSHA256: String
        let sceneBytes: Int
        let avatarID: UUID
        let usdzID: UUID
        let sourceSHA256: [String]
        let savedTriangleCount: Int
        let poseSHA256: String
        let avatarVisiblePixels: Int
        let images: Frames
    }

    private struct ReopenReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let avatarID: UUID
        let poseSHA256: String
        let editedPoseSHA256: String
        let editedPosition: SIMD3<Float>
        let nativeWorldSpaceErrorMetres: Float
        let editedNativeWorldSpaceErrorMetres: Float
        let images: Frames
        let editedPreview: ImageReceipt
    }

    private struct MissingReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let unavailableAvatarID: UUID
        let retainedObjects: Int
        let retainedPhotoReference: Bool
    }

    static func save(vrmURL: URL, usdzURL: URL, photoURL: URL, sceneFile: URL, outputDirectory: URL) async throws {
        let sources = try [vrmURL, usdzURL, photoURL].map { try digest(Data(contentsOf: $0, options: .mappedIfSafe)) }
        try OffscreenCheck.require(sources == [twistFingerprint, usdzFingerprint, photoFingerprint],
                                   "use the pinned Twist, ContactPads, and EXIF 6 HEIF inputs")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let scene = SceneState()
        scene.isPaused = true
        let balloon = try OffscreenCheck.value(scene.selectedObject, "starting balloon")
        scene.setPosition([-0.64, 1.1, 0], for: balloon.id)
        let prop = try await scene.importModel(from: usdzURL)
        scene.setPosition([-0.58, 0.4, -0.4], for: prop)
        try await scene.importVRM(from: vrmURL)
        let original = try OffscreenCheck.value(scene.vrm.subject, "imported Twist")
        try OffscreenCheck.require(original.avatar.version == .modern && original.avatar.supportsLookAt &&
                                   original.avatar.bones.contains("leftHand") && original.avatar.expressions.contains("happy"),
                                   "Twist supports the authored edits in this check")

        let angles: [String: SIMD3<Float>] = ["leftUpperArm": [0, 0, 24], "leftHand": [0, -17, 0]]
        let position: SIMD3<Float> = [0.61, 0.89, 0.08]
        let rotation: SIMD3<Float> = [6, -19, 3]
        let target = photoCamera.eye + SIMD3<Float>(0.27, 0.14, 0)
        scene.setPosition(position, for: original.id)
        scene.setRotation(rotation, for: original.id)
        scene.vrm.setAngle(24, axis: 2, bone: "leftUpperArm")
        scene.vrm.setAngle(-17, axis: 1, bone: "leftHand")
        scene.vrm.setExpression("happy", weight: 0.67)
        scene.vrm.setLookTarget(target)
        let configured = try OffscreenCheck.value(scene.vrm.subject, "configured Twist")
        try OffscreenCheck.require(configured.id == original.id && configured.position == position &&
                                   configured.rotationDegrees == rotation && configured.edit.angles == angles &&
                                   configured.edit.expressions == ["happy": 0.67] && configured.lookTarget == target &&
                                   scene.selection == original.id && scene.vrm.springStepCount == 0 && scene.vrm.springError == nil,
                                   "apply world, bone, expression and gaze edits to the paused VRM")

        let photography = PhotoBackground()
        try await photography.load(from: photoURL, camera: photoCamera)
        scene.setViewCamera(workspaceCamera)
        photography.setPhotorealistic(true)
        let document = try scene.makeDocument(photography: photography.makeDocumentPhotography())
        let saved = try OffscreenCheck.value(document.avatar, "saved avatar record")
        try checkSubject(configured, matches: saved, in: scene)
        try checkReferences(document, usdzID: prop, fingerprints: sources)
        let resolved = try saved.resource.resolve().standardizedFileURL.resolvingSymlinksInPath()
        try OffscreenCheck.require(document.camera.value == workspaceCamera &&
                                   document.photography?.camera.value == photoCamera && document.selectedID == saved.id &&
                                   resolved == vrmURL.standardizedFileURL.resolvingSymlinksInPath(),
                                   "the independently fixed photo camera and VRM selection are recorded")
        try document.write(to: sceneFile)
        let data = try Data(contentsOf: sceneFile)
        try OffscreenCheck.require(data.count < 10_776_032, "the scene stores references and edits without embedding Twist")
        let frames = try await capture(scene, photography: photography, directory: outputDirectory, prefix: "vrm-scene-before")
        let withoutAvatar = try await render(scene, photography: photography, avatar: nil, mode: .preview)
        let visible = (0..<(frames.preview.width * frames.preview.height)).count {
            frames.preview[$0] != withoutAvatar[$0]
        }
        try OffscreenCheck.require(visible > 0, "the saved VRM actually contributes pixels to the fixed camera")
        let parts = try configured.photoObjects()
        let triangles = parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(triangles == 36_470, "the complete official mesh reaches the shared pose")
        let receipt = SaveReceipt(writerPID: ProcessInfo.processInfo.processIdentifier, sceneSHA256: digest(data),
                                  sceneBytes: data.count, avatarID: saved.id, usdzID: prop, sourceSHA256: sources,
                                  savedTriangleCount: triangles, poseSHA256: poseDigest(parts), avatarVisiblePixels: visible,
                                  images: imageReceipts(frames))
        try write(receipt, to: outputDirectory.appendingPathComponent("vrm-scene-save.json"))
        print("Saved \(triangles) VRM triangles, \(visible) fixed-camera avatar pixels, and three local asset references")
    }

    static func reopen(sceneFile: URL, outputDirectory: URL, expectMissing: Bool) async throws {
        let receiptURL = outputDirectory.appendingPathComponent("vrm-scene-save.json")
        let original = try JSONDecoder().decode(SaveReceipt.self, from: Data(contentsOf: receiptURL))
        let pid = ProcessInfo.processInfo.processIdentifier
        let inputs = try Data(contentsOf: sceneFile)
        try OffscreenCheck.require(pid != original.writerPID && digest(inputs) == original.sceneSHA256,
                                   "reopen the exact saved document in an independent process")
        let document = try SceneDocument.read(from: sceneFile)
        let saved = try OffscreenCheck.value(document.avatar, "saved VRM")
        let background = try await PhotoBackground.prepareDocumentPhotography(document.photography)
        let scene = SceneState()
        let photography = PhotoBackground()
        try await scene.open(document)
        photography.applyDocumentPhotography(background, workspaceCamera: scene.editorCamera)
        let restored = try scene.makeDocument(photography: photography.makeDocumentPhotography())
        try checkReferences(restored, usdzID: original.usdzID, fingerprints: original.sourceSHA256)
        try OffscreenCheck.require(saved.id == original.avatarID && restored == document && scene.isPaused &&
                                   scene.editorCamera == workspaceCamera && photography.camera == photoCamera &&
                                   photography.photo != nil && photography.isPhotorealistic,
                                   "reopen the original scene, USDZ, HEIF and camera settings")

        if expectMissing {
            try OffscreenCheck.require(scene.vrm.subject == nil && scene.vrm.unavailableDocumentAvatar == saved &&
                                       scene.objects.count == document.objects.count &&
                                       !scene.workspaceObjects.contains(where: { $0.id == saved.id }),
                                       "the unavailable VRM retains its record and leaves the other scene content available")
            try restored.write(to: outputDirectory.appendingPathComponent("vrm-scene-missing.balloonbox.json"))
            let result = MissingReceipt(readerPID: pid, writerPID: original.writerPID, unavailableAvatarID: saved.id,
                                        retainedObjects: scene.objects.count, retainedPhotoReference: restored.photography != nil)
            try write(result, to: outputDirectory.appendingPathComponent("vrm-scene-missing.json"))
            print("Reopened \(scene.objects.count) objects and retained the unavailable VRM reference and edits")
            return
        }

        let subject = try OffscreenCheck.value(scene.vrm.subject, "reopened Twist")
        try checkSubject(subject, matches: saved, in: scene)
        try OffscreenCheck.require(scene.vrm.unavailableDocumentAvatar == nil &&
                                   scene.vrm.springStepCount == 0 && scene.vrm.springError == nil,
                                   "fresh VRM playback starts at the saved user pose")
        let parts = try subject.photoObjects()
        let restoredPose = poseDigest(parts)
        try OffscreenCheck.require(restoredPose == original.poseSHA256 &&
                                   parts.reduce(0) { $0 + $1.mesh.indices.count / 3 } == original.savedTriangleCount,
                                   "the original and reopened shared VRM meshes agree")
        let frames = try await capture(scene, photography: photography, directory: outputDirectory, prefix: "vrm-scene-reopened")
        let images = imageReceipts(frames)
        try OffscreenCheck.require(images == original.images, "the fixed-camera compositions agree after reopening")
        let viewport = WorkspaceARView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let nativeError = try await matchNativePose(subject, in: scene, viewport: viewport)

        let moved = saved.position + SIMD3<Float>(-0.23, 0.06, 0.04)
        scene.setPosition(moved, for: saved.id)
        scene.vrm.setAngle(13, axis: 1, bone: "leftHand")
        scene.vrm.setExpression("happy", weight: 0.31)
        scene.vrm.setLookTarget(photoCamera.eye + SIMD3<Float>(-0.13, 0.05, 0))
        let edited = try OffscreenCheck.value(scene.vrm.subject, "edited after reopening")
        let updated = try scene.makeDocument(photography: photography.makeDocumentPhotography())
        let editedPose = poseDigest(try edited.photoObjects())
        let updatedAvatar = try OffscreenCheck.value(updated.avatar, "updated VRM record")
        try checkSubject(edited, matches: updatedAvatar, in: scene)
        try OffscreenCheck.require(edited.id == saved.id && edited.position == moved &&
                                   edited.edit.angles["leftHand"]?.y == 13 &&
                                   edited.edit.expressions["happy"] == 0.31 && edited.lookTarget != saved.lookTarget &&
                                   editedPose != restoredPose && edited.poseID != subject.poseID &&
                                   updated.objects == restored.objects && updated.photography == restored.photography,
                                   "the reopened person remains editable under the same identity without changing the scene references")
        let editedNativeError = try await matchNativePose(edited, in: scene, viewport: viewport)
        let editedPreviewFrame = try await render(scene, photography: photography, avatar: edited, mode: .preview,
                                                  to: outputDirectory.appendingPathComponent("vrm-scene-edited-preview.png"))
        let editedPreview = imageReceipt(editedPreviewFrame)
        try OffscreenCheck.require(editedPreview != images.preview, "continued edits change the fixed-camera photo")
        try updated.write(to: outputDirectory.appendingPathComponent("vrm-scene-edited.balloonbox.json"))
        let result = ReopenReceipt(readerPID: pid, writerPID: original.writerPID, avatarID: saved.id, poseSHA256: restoredPose,
                                   editedPoseSHA256: editedPose, editedPosition: moved, nativeWorldSpaceErrorMetres: nativeError,
                                   editedNativeWorldSpaceErrorMetres: editedNativeError, images: images, editedPreview: editedPreview)
        try write(result, to: outputDirectory.appendingPathComponent("vrm-scene-reopened.json"))
        print("Reopened VRM \(saved.id) with identical composition and continued editing the same native mesh")
    }

    private static func checkSubject(_ subject: VRMPhotoSubject, matches saved: SceneDocument.Avatar, in scene: SceneState) throws {
        try OffscreenCheck.require(subject.id == saved.id && subject.position == saved.position &&
                                   subject.rotationDegrees == saved.rotationDegrees && subject.lookTarget == saved.lookTarget &&
                                   subject.edit.angles == saved.angles && subject.edit.expressions == saved.expressions &&
                                   scene.selection == saved.id && scene.selectedObject?.kind == .vrm &&
                                   scene.selectedObject?.position == saved.position &&
                                   scene.selectedObject?.rotationDegrees == saved.rotationDegrees,
                                   "avatar, workspace selection and saved pose use one identity and transform")
    }

    private static func checkReferences(_ document: SceneDocument, usdzID: UUID, fingerprints: [String]) throws {
        let sourceHashes = [document.avatar?.resource.sha256,
                            document.objects.first(where: { $0.id == usdzID })?.resource?.sha256,
                            document.photography?.resource.sha256]
        try OffscreenCheck.require(sourceHashes.compactMap { $0 } == fingerprints,
                                   "VRM, USDZ and HEIF retain the exact local file fingerprints")
    }

    private static func matchNativePose(_ subject: VRMPhotoSubject, in scene: SceneState, viewport: WorkspaceARView) async throws -> Float {
        viewport.syncForOffscreenCheck(scene)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while viewport.offscreenAvatarPoseID != subject.poseID && clock.now < deadline {
            if let error = viewport.offscreenAvatarError { throw OffscreenCheck(step: "native VRM pose: \(error)") }
            try await Task.sleep(for: .milliseconds(8))
        }
        try OffscreenCheck.require(viewport.window == nil && viewport.offscreenAvatarPoseID == subject.poseID,
                                   "RealityKit receives the current pose without creating a window")
        let bridge = try OffscreenCheck.value(viewport.offscreenAvatar, "native VRM")
        let model = try OffscreenCheck.value(bridge.modelEntities.first, "native VRM mesh")
        let parts = try subject.photoObjects()
        let native = bridge.readback()
        try OffscreenCheck.require(bridge.id == subject.id && native.count == parts.count && !native.isEmpty,
                                   "RealityKit and photography share the avatar identity and model parts")
        let world = model.transformMatrix(relativeTo: nil)
        var error: Float = 0
        for (uploaded, source) in zip(native, parts) {
            try OffscreenCheck.require(uploaded.indices == source.mesh.indices &&
                                       uploaded.positions.count == source.mesh.positions.count, "uploaded VRM topology")
            for (point, local) in zip(uploaded.positions, source.mesh.positions) {
                let actual = world * SIMD4(point, 1)
                let expected = source.position + source.orientation.act(local * source.size)
                error = max(error, simd_distance(SIMD3(actual.x, actual.y, actual.z), expected))
            }
        }
        try OffscreenCheck.require(error < 0.00002, "native world coordinates match the shared photography pose")
        return error
    }

    private static func capture(_ scene: SceneState, photography: PhotoBackground, directory: URL,
                                prefix: String) async throws -> (preview: RGBAImage, still: RGBAImage) {
        let preview = try await render(scene, photography: photography, avatar: scene.vrm.subject, mode: .preview,
                                       to: directory.appendingPathComponent("\(prefix)-preview.png"))
        let still = try await render(scene, photography: photography, avatar: scene.vrm.subject, mode: photography.renderMode,
                                     to: directory.appendingPathComponent("\(prefix)-still.png"))
        return (preview, still)
    }

    private static func render(_ scene: SceneState, photography: PhotoBackground, avatar: VRMPhotoSubject?,
                               mode: PhotoBackground.RenderMode, to url: URL? = nil) async throws -> RGBAImage {
        let frame = try await photography.render(objects: scene.objects, mode: mode, vrm: avatar, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "scene assets are available to the fixed camera")
        if let url { try PhotoExportSnapshot(frame: frame).writePNG(to: url) }
        return try RGBAImage(frame.image)
    }

    private static func poseDigest(_ parts: [PhotoObject]) -> String {
        var hash = SHA256()
        for part in parts {
            let positions = part.mesh.positions.flatMap { [$0.x.bitPattern.littleEndian, $0.y.bitPattern.littleEndian, $0.z.bitPattern.littleEndian] }
            positions.withUnsafeBytes { hash.update(bufferPointer: $0) }
            let indices = part.mesh.indices.map(\.littleEndian)
            indices.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func imageReceipts(_ pair: (preview: RGBAImage, still: RGBAImage)) -> Frames {
        Frames(preview: imageReceipt(pair.preview), still: imageReceipt(pair.still))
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
