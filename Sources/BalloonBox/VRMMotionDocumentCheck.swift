import CryptoKit
import Foundation
import simd

@MainActor
enum VRMMotionDocumentCheck {
    private static let twistSHA256 = "12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2"
    private static let motionSHA256 = "88123be97c20633b926b911c1904aae3cdc790c5416b39788b753749ba087afb"

    private struct FrameReceipt: Codable, Equatable {
        let width: Int
        let height: Int
        let rgbaSHA256: String
    }

    private struct SaveReceipt: Codable {
        let writerPID: Int32
        let sceneSHA256: String
        let modelSHA256: String
        let motionSHA256: String
        let avatarID: UUID
        let position: SIMD3<Float>
        let rotationDegrees: SIMD3<Float>
        let handAngles: SIMD3<Float>
        let expressionWeight: Float
        let lookTarget: SIMD3<Float>
        let workspaceCamera: SceneDocument.Camera
        let motionTime: Double
        let duration: Double
        let springSteps: Int
        let poseSHA256: String
        let manualFrame: FrameReceipt
        let motionFrame: FrameReceipt
    }

    private struct ReopenReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let avatarID: UUID
        let motionTime: Double
        let duration: Double
        let restoredPoseSHA256: String
        let restoredFrame: FrameReceipt
        let editedFrame: FrameReceipt
        let continuedEditChangedPixels: Int
        let sameMotionTimeAfterEdit: Bool
        let pausedSpringSteps: Int
    }

    private struct MissingReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let avatarID: UUID
        let unavailableMotionRetained: Bool
        let retainedSpringCheckpoint: Bool
        let resavedDocumentSHA256: String
    }

    static func save(model: URL, motion: URL, document: URL, output: URL) async throws {
        let modelHash = try await SceneDocument.Resource.fingerprint(of: model)
        let motionHash = try await SceneDocument.Resource.fingerprint(of: motion)
        try OffscreenCheck.require(modelHash == twistSHA256, "use the pinned official Twist VRM")
        try OffscreenCheck.require(motionHash == motionSHA256, "use the pinned CC0 cheer VRMA")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let scene = SceneState()
        scene.isPaused = true
        try await scene.importVRM(from: model)
        let stage = scene.vrm
        let subject = try OffscreenCheck.value(stage.subject, "import Twist")
        let id = subject.id
        let position: SIMD3<Float> = [0.12, 0.89, -0.05]
        let rotation: SIMD3<Float> = [0, -12, 0]
        let camera = WorkspaceCamera(focus: [0, 0.91, 0], yaw: 0, tilt: 0.035, distance: 3.15)
        let gaze = camera.eye + SIMD3<Float>(0.15, 0.16, 0)
        scene.setPosition(position, for: id)
        scene.setRotation(rotation, for: id)
        scene.setViewCamera(camera)
        stage.setLookTarget(gaze)
        stage.setAngle(-17, axis: 1, bone: "leftHand")
        stage.setExpression("happy", weight: 0.67)
        let handAngles: SIMD3<Float> = [0, -17, 0]

        let photography = PhotoBackground()
        photography.presentVRM(camera: camera)
        photography.setPhotorealistic(true)
        let manualFrame = try await render(scene, photography, to: output.appendingPathComponent("vrm-motion-manual.png"))

        stage.setAngle(-7, axis: 1, bone: "leftHand")
        try await stage.loadMotion(from: motion, for: id)
        guard let loadedMotion = stage.motion else { throw OffscreenCheck(step: "loaded VRMA state") }
        let time = loadedMotion.duration * 0.62
        stage.setMotionTime(time, for: id)
        scene.isPaused = false
        scene.advance(by: 1.0 / 15)
        scene.isPaused = true
        stage.setAngle(-17, axis: 1, bone: "leftHand")
        let springSteps = try OffscreenCheck.value(stage.springStepCount, "capture the advanced Twist springs")
        let selectedMotion = try OffscreenCheck.value(stage.motion, "selected VRMA time")
        try OffscreenCheck.require(selectedMotion.time == time && selectedMotion.duration > 0 && springSteps > 0 &&
                                   stage.subject?.edit.angles["leftHand"] == handAngles &&
                                   stage.subject?.edit.expressions["happy"] == 0.67,
                                   "select a time while retaining authored hand and expression edits")
        let motionFrame = try await render(scene, photography, to: output.appendingPathComponent("vrm-motion-selected.png"))
        try OffscreenCheck.require(manualFrame.bytes != motionFrame.bytes, "the chosen motion time changes the paused still")

        let saved = try scene.makeProjectDocument(photography: photography)
        let avatar = try OffscreenCheck.value(saved.avatar, "saved avatar record")
        let savedMotion = try OffscreenCheck.value(avatar.motion, "saved VRMA reference and time")
        let resolvedMotion = try savedMotion.resource.resolve().standardizedFileURL.resolvingSymlinksInPath()
        try OffscreenCheck.require(saved.version == 2 && saved.isPaused && scene.selection == id &&
                                   avatar.springCheckpoint?.stepCount == springSteps &&
                                   avatar.id == id && avatar.position == position && avatar.rotationDegrees == rotation &&
                                   avatar.angles["leftHand"] == handAngles && avatar.expressions["happy"] == 0.67 &&
                                   avatar.lookTarget == gaze && saved.camera.value == camera && savedMotion.time == time &&
                                   savedMotion.resource.sha256 == motionHash && resolvedMotion == motion.standardizedFileURL.resolvingSymlinksInPath(),
                                   "save the original assets, selected time, manual pose, placement, cameras and paused state")
        try saved.write(to: document)
        let bytes = try Data(contentsOf: document)
        let restored = try SceneDocument.read(from: document)
        try OffscreenCheck.require(restored == saved, "write and read the exact scene document")

        let receipt = SaveReceipt(writerPID: ProcessInfo.processInfo.processIdentifier, sceneSHA256: digest(bytes),
                                  modelSHA256: modelHash, motionSHA256: motionHash, avatarID: id,
                                  position: position, rotationDegrees: rotation, handAngles: handAngles,
                                  expressionWeight: 0.67, lookTarget: gaze, workspaceCamera: SceneDocument.Camera(camera),
                                  motionTime: time, duration: selectedMotion.duration, springSteps: springSteps,
                                  poseSHA256: poseDigest(try OffscreenCheck.value(stage.subject, "posed Twist").photoObjects()),
                                  manualFrame: frameReceipt(manualFrame), motionFrame: frameReceipt(motionFrame))
        try write(receipt, to: output.appendingPathComponent("vrm-motion-document-save.json"))
        print("Saved Twist and its selected VRMA time with the scene document")
    }

    static func reopen(document: URL, output: URL) async throws {
        let receiptURL = output.appendingPathComponent("vrm-motion-document-save.json")
        let original = try JSONDecoder().decode(SaveReceipt.self, from: Data(contentsOf: receiptURL))
        let pid = ProcessInfo.processInfo.processIdentifier
        let documentBytes = try Data(contentsOf: document)
        try OffscreenCheck.require(pid != original.writerPID && digest(documentBytes) == original.sceneSHA256,
                                   "reopen the saved document in a different process")
        let saved = try SceneDocument.read(from: document)
        let avatarRecord = try OffscreenCheck.value(saved.avatar, "saved avatar")
        let motionRecord = try OffscreenCheck.value(avatarRecord.motion, "saved VRMA resource")
        let resolvedModel = try avatarRecord.resource.resolve()
        let resolvedMotion = try motionRecord.resource.resolve()
        let reopenedModelHash = try await SceneDocument.Resource.fingerprint(of: resolvedModel)
        let reopenedMotionHash = try await SceneDocument.Resource.fingerprint(of: resolvedMotion)
        try OffscreenCheck.require(reopenedModelHash == original.modelSHA256 && reopenedMotionHash == original.motionSHA256 &&
                                   motionRecord.time == original.motionTime,
                                   "resolve the same hash-bound VRM and VRMA resources and selected time")

        let scene = SceneState()
        try await scene.open(saved)
        let subject = try OffscreenCheck.value(scene.vrm.subject, "reopened Twist")
        let stageMotion = try OffscreenCheck.value(scene.vrm.motion, "reloaded VRMA")
        try OffscreenCheck.require(scene.isPaused && scene.selection == original.avatarID && subject.id == original.avatarID &&
                                   subject.position == original.position && subject.rotationDegrees == original.rotationDegrees &&
                                   subject.edit.angles["leftHand"] == original.handAngles &&
                                   subject.edit.expressions["happy"] == original.expressionWeight &&
                                   subject.lookTarget == original.lookTarget && stageMotion.time == original.motionTime &&
                                   abs(stageMotion.duration - original.duration) < 0.000001 &&
                                   scene.editorCamera == original.workspaceCamera.value && scene.vrm.springStepCount == original.springSteps &&
                                   scene.vrm.springError == nil,
                                   "restore the selected paused animation time, hand pose, expression, gaze, placement and camera")

        let photography = try await restorePhotography(saved, camera: scene.editorCamera)
        try OffscreenCheck.require(photography.showsPreview && photography.isPhotorealistic &&
                                   photography.camera == original.workspaceCamera.value,
                                   "restore the project photography mode and camera")
        let restoredFrame = try await render(scene, photography, to: output.appendingPathComponent("vrm-motion-reopened.png"))
        let restoredPose = poseDigest(try subject.photoObjects())
        try OffscreenCheck.require(frameReceipt(restoredFrame) == original.motionFrame && restoredPose == original.poseSHA256,
                                   "restore the same photo pixels and posed mesh in the second process")

        scene.vrm.setAngle(24, axis: 1, bone: "leftHand")
        let editedSubject = try OffscreenCheck.value(scene.vrm.subject, "edited reopened Twist")
        let editedFrame = try await render(scene, photography, to: output.appendingPathComponent("vrm-motion-reopened-edited.png"))
        let changedPixels = differenceCount(restoredFrame, editedFrame)
        let sameTime = scene.vrm.motion?.time == original.motionTime
        try OffscreenCheck.require(changedPixels > 0 && sameTime && editedSubject.edit.angles["leftHand"] == [0, 24, 0],
                                   "continue editing the wrist while holding the restored VRMA time")

        let pausedSteps = try OffscreenCheck.value(scene.vrm.springStepCount, "paused spring step count")
        try OffscreenCheck.require(scene.isPaused && pausedSteps == original.springSteps,
                                   "the reopened wrist edit preserves the saved paused spring step")

        let result = ReopenReceipt(readerPID: pid, writerPID: original.writerPID, avatarID: original.avatarID,
                                   motionTime: stageMotion.time, duration: stageMotion.duration, restoredPoseSHA256: restoredPose,
                                   restoredFrame: frameReceipt(restoredFrame), editedFrame: frameReceipt(editedFrame),
                                   continuedEditChangedPixels: changedPixels, sameMotionTimeAfterEdit: sameTime,
                                   pausedSpringSteps: pausedSteps)
        try write(result, to: output.appendingPathComponent("vrm-motion-document-reopened.json"))
        print("Reopened the exact VRMA frame in another process and edited the wrist at the held time")
    }

    static func reopenMissing(document: URL, output: URL) async throws {
        let receiptURL = output.appendingPathComponent("vrm-motion-document-save.json")
        let original = try JSONDecoder().decode(SaveReceipt.self, from: Data(contentsOf: receiptURL))
        let pid = ProcessInfo.processInfo.processIdentifier
        let documentBytes = try Data(contentsOf: document)
        try OffscreenCheck.require(pid != original.writerPID && digest(documentBytes) == original.sceneSHA256,
                                   "open the unchanged saved scene after making only the VRMA resource unavailable")
        let saved = try SceneDocument.read(from: document)
        let savedAvatar = try OffscreenCheck.value(saved.avatar, "saved avatar")
        let savedMotion = try OffscreenCheck.value(savedAvatar.motion, "saved unavailable VRMA record")
        let motionURL = try savedMotion.resource.resolve()
        let changedMotionHash = try await SceneDocument.Resource.fingerprint(of: motionURL)
        try OffscreenCheck.require(savedAvatar.springCheckpoint != nil &&
                                   savedMotion.resource.sha256 == original.motionSHA256 && changedMotionHash != original.motionSHA256,
                                   "use a temporarily changed motion file while retaining its original hash-bound reference and checkpoint")

        let scene = SceneState()
        try await scene.open(saved)
        let subject = try OffscreenCheck.value(scene.vrm.subject, "retained live Twist")
        try OffscreenCheck.require(scene.isPaused && scene.selection == original.avatarID && subject.id == original.avatarID &&
                                   scene.vrm.motion == nil && scene.vrm.unavailableDocumentMotion == savedMotion &&
                                   scene.vrm.unavailableDocumentAvatar == nil && subject.position == original.position &&
                                   subject.rotationDegrees == original.rotationDegrees &&
                                   subject.edit.angles["leftHand"] == original.handAngles &&
                                   subject.edit.expressions["happy"] == original.expressionWeight &&
                                   subject.lookTarget == original.lookTarget,
                                   "keep the usable avatar and its edits available when its saved motion resource fails identity validation")

        let photography = try await restorePhotography(saved, camera: scene.editorCamera)
        let retainedFrame = try await render(scene, photography, to: output.appendingPathComponent("vrm-motion-missing-retained.png"))
        try OffscreenCheck.require(frameReceipt(retainedFrame) == original.manualFrame,
                                   "fall back to the authored pose while the animation file is unavailable")

        let retained = try scene.makeProjectDocument(photography: photography)
        let retainedAvatar = try OffscreenCheck.value(retained.avatar, "resaved avatar")
        let retainedMotion = try OffscreenCheck.value(retainedAvatar.motion, "resaved unavailable motion record")
        let resavedPath = output.appendingPathComponent("vrm-motion-retained.balloonbox.json")
        try retained.write(to: resavedPath)
        let reloaded = try SceneDocument.read(from: resavedPath)
        let reloadedAvatar = try OffscreenCheck.value(reloaded.avatar, "reloaded retained avatar")
        try OffscreenCheck.require(retainedMotion == savedMotion && reloadedAvatar.motion == savedMotion &&
                                   retainedAvatar.springCheckpoint == savedAvatar.springCheckpoint &&
                                   reloadedAvatar.springCheckpoint == savedAvatar.springCheckpoint &&
                                   reloaded.selectedID == saved.selectedID && reloaded.isPaused &&
                                   reloaded.camera == saved.camera && reloaded.objects == saved.objects,
                                   "resave and reread the exact motion reference and dormant spring checkpoint")

        let result = MissingReceipt(readerPID: pid, writerPID: original.writerPID, avatarID: original.avatarID,
                                    unavailableMotionRetained: reloadedAvatar.motion == savedMotion,
                                    retainedSpringCheckpoint: reloadedAvatar.springCheckpoint == savedAvatar.springCheckpoint,
                                    resavedDocumentSHA256: digest(try Data(contentsOf: resavedPath)))
        try write(result, to: output.appendingPathComponent("vrm-motion-document-missing.json"))
        print("Kept the live Twist and retained its unavailable motion reference and spring checkpoint")
    }

    private static func restorePhotography(_ saved: SceneDocument, camera: WorkspaceCamera) async throws -> PhotoBackground {
        let photography = PhotoBackground()
        let background = try await PhotoBackground.prepareDocumentPhotography(saved.photography)
        photography.applyDocumentPhotography(background, workspaceCamera: camera, configuration: saved.checkpoint?.photoConfiguration)
        return photography
    }

    private static func render(_ scene: SceneState, _ photography: PhotoBackground, to url: URL) async throws -> RGBAImage {
        let frame = try await photography.render(objects: scene.objects, mode: photography.renderMode,
                                                 vrm: scene.vrm.subject, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the complete Twist pose")
        try PhotoExportSnapshot(frame: frame).writePNG(to: url)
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

    private static func differenceCount(_ first: RGBAImage, _ second: RGBAImage) -> Int {
        guard first.width == second.width && first.height == second.height else { return Int.max }
        return (0..<(first.width * first.height)).count { first[$0] != second[$0] }
    }

    private static func frameReceipt(_ image: RGBAImage) -> FrameReceipt {
        FrameReceipt(width: image.width, height: image.height, rgbaSHA256: digest(Data(image.bytes)))
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}
