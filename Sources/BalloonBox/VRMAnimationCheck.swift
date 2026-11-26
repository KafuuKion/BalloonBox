import Foundation
import simd

@MainActor
enum VRMAnimationCheck {
    private struct Report: Encodable {
        let modelSHA256: String
        let motionSHA256: String
        let triangles: Int
        let duration: Double
        let firstTime: Double
        let secondTime: Double
        let changedStillPixels: Int
        let manualEditChangedStillPixels: Int
        let heldStillMatched: Bool
        let clearedStillMatched: Bool
        let placementAndCameraPreserved: Bool
        let pausedSpringSteps: Int
    }

    static func run(model: URL, motion: URL, output: URL) async throws {
        let modelHash = try await SceneDocument.Resource.fingerprint(of: model)
        let motionHash = try await SceneDocument.Resource.fingerprint(of: motion)
        try OffscreenCheck.require(modelHash == "12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2",
                                   "use the published real Twist VRM")
        try OffscreenCheck.require(motionHash == "88123be97c20633b926b911c1904aae3cdc790c5416b39788b753749ba087afb",
                                   "use the published CC0 cheer VRM animation")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let scene = SceneState()
        scene.isPaused = true
        try await scene.importVRM(from: model)
        let stage = scene.vrm
        let subject = try OffscreenCheck.value(stage.subject, "select Twist in photography")
        let id = subject.id
        let position = SIMD3<Float>(0.12, 0.89, -0.05)
        let rotation = SIMD3<Float>(0, -12, 0)
        let camera = WorkspaceCamera(focus: [0, 0.91, 0], yaw: 0, tilt: 0.035, distance: 3.15)
        let gaze = camera.eye + SIMD3<Float>(0.15, 0.16, 0)
        scene.setPosition(position, for: id)
        scene.setRotation(rotation, for: id)
        scene.setViewCamera(camera)
        stage.setLookTarget(gaze)
        stage.setAngle(-17, axis: 1, bone: "leftHand")
        stage.setExpression("happy", weight: 0.67)
        let edit = try OffscreenCheck.value(stage.subject?.edit, "capture the manual hand pose and facial expression")
        try OffscreenCheck.require(edit.angles["leftHand"] == [0, -17, 0] && edit.expressions["happy"] == 0.67,
                                   "the real Twist supports the chosen manual adjustments")

        let photography = PhotoBackground()
        photography.presentVRM(camera: camera)
        photography.setPhotorealistic(true)
        let manual = try await render(scene, photography, file: "motion-manual", output: output)

        try await stage.loadMotion(from: motion, for: id)
        let clip = try OffscreenCheck.value(stage.motion, "load the published motion through the photography stage")
        try OffscreenCheck.require(clip.duration > 0 && clip.time == 0 && stage.subject?.edit == edit,
                                   "import the motion without editing the manual pose")
        let firstTime = clip.duration * 0.18
        let secondTime = clip.duration * 0.62
        stage.setMotionTime(firstTime, for: id)
        let first = try await render(scene, photography, file: "motion-first", output: output)
        stage.setMotionTime(secondTime, for: id)
        let second = try await render(scene, photography, file: "motion-second", output: output)
        let changed = changedPixels(first, second)
        try OffscreenCheck.require(changed > 0 && stage.subject?.edit == edit, "scrubbing changes the still and retains manual edits")

        scene.advance(by: 0.5)
        let held = try await render(scene, photography, file: "motion-held", output: output)
        let heldMatched = held.bytes == second.bytes && stage.motion?.time == secondTime
        try OffscreenCheck.require(heldMatched, "hold the exact selected frame during a paused scene update")

        stage.setAngle(24, axis: 1, bone: "leftHand")
        let adjusted = try await render(scene, photography, file: "motion-adjusted", output: output)
        let manualChanges = changedPixels(second, adjusted)
        try OffscreenCheck.require(manualChanges > 0 && stage.motion?.time == secondTime &&
                                   stage.subject?.edit.angles["leftHand"] == [0, 24, 0],
                                   "edit the hand on the held frame without moving its time")
        stage.setAngle(-17, axis: 1, bone: "leftHand")
        stage.clearMotion(for: id)
        let restored = try OffscreenCheck.value(stage.subject, "restore the manual pose after clearing the motion")
        let cleared = try await render(scene, photography, file: "motion-cleared", output: output)
        let clearedMatched = cleared.bytes == manual.bytes
        let preserved = restored.id == id && scene.selection == id && restored.position == position &&
            restored.rotationDegrees == rotation && restored.lookTarget == gaze &&
            scene.editorCamera == camera && photography.camera == camera
        let pausedSteps = try OffscreenCheck.value(stage.springStepCount, "read the Twist spring step count")
        try OffscreenCheck.require(stage.motion == nil && restored.edit == edit && clearedMatched,
                                   "clearing the motion restores the manual still exactly")
        try OffscreenCheck.require(preserved && scene.isPaused && pausedSteps == 0 && stage.springError == nil,
                                   "retain the camera, placement, gaze, selection and paused spring simulation")

        let report = Report(modelSHA256: modelHash, motionSHA256: motionHash, triangles: restored.avatar.triangleCount,
                            duration: clip.duration, firstTime: firstTime, secondTime: secondTime, changedStillPixels: changed,
                            manualEditChangedStillPixels: manualChanges, heldStillMatched: heldMatched, clearedStillMatched: clearedMatched,
                            placementAndCameraPreserved: preserved, pausedSpringSteps: pausedSteps)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("vrm-animation-check.json"), options: .atomic)
        print("Held two different moments of the published \(clip.name) on Twist; \(changed) still pixels changed, and the manual still restored")
    }

    private static func render(_ scene: SceneState, _ photography: PhotoBackground, file: String, output: URL) async throws -> RGBAImage {
        let frame = try await photography.render(objects: [], longestEdge: 576, mode: photography.renderMode,
                                                 vrm: scene.vrm.subject, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the full posed Twist snapshot")
        try PhotoExportSnapshot(frame: frame).writePNG(to: output.appendingPathComponent("\(file).png"))
        return try RGBAImage(frame.image)
    }

    private static func changedPixels(_ first: RGBAImage, _ second: RGBAImage) -> Int {
        (0..<(first.width * first.height)).count { first[$0] != second[$0] }
    }
}
