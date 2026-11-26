import Foundation
import simd

@MainActor
enum VRMPoseLibraryCheck {
    private struct Report: Encodable {
        let originalID: String
        let originalName: String
        let copyID: String
        let copyName: String
        let motionTime: Double
        let authoredBones: Int
        let restoredVertices: Int
        let restoredLimbDisplacementMillimetres: Float
        let identicalStill: Bool
    }

    static func run(model: URL, motion: URL, output: URL) async throws {
        let modelHash = try await SceneDocument.Resource.fingerprint(of: model)
        let motionHash = try await SceneDocument.Resource.fingerprint(of: motion)
        try OffscreenCheck.require(modelHash == "12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2" &&
                                   motionHash == "88123be97c20633b926b911c1904aae3cdc790c5416b39788b753749ba087afb",
                                   "use the real Twist and published CC0 cheer animation")
        let directory = output.appendingPathComponent("pose-library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let library = VRMPoseLibrary(directory: directory)
        try library.reload()
        try OffscreenCheck.require(library.entries.isEmpty, "begin with an empty named list")

        let scene = SceneState()
        scene.isPaused = true
        try await scene.importVRM(from: model)
        let stage = scene.vrm
        let id = try OffscreenCheck.value(stage.subject?.id, "select Twist")
        let camera = WorkspaceCamera(focus: [0, 0.84, 0], yaw: 0, tilt: 0.035, distance: 3.25)
        scene.setPosition([0.12, 0.89, -0.05], for: id)
        scene.setRotation([0, -12, 0], for: id)
        scene.setViewCamera(camera)
        try await stage.loadMotion(from: motion, for: id)
        let time = 13.33
        stage.setMotionTime(time, for: id)
        stage.setAngle(-17, axis: 1, bone: "leftHand")
        stage.applyHandPose(.peace, side: .left, strength: 1, for: id)
        stage.applyHandPose(.fist, side: .right, strength: 1, for: id)
        stage.setExpression("happy", weight: 0.67)
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: nil, width: 576, height: 384)
        let right = SIMD3<Float>(geometry.right), up = SIMD3<Float>(geometry.up)
        let wrist = try moveEndpoint(stage, limb: .leftArm, offset: 0.045 * right - 0.040 * up, camera: geometry)
        let ankle = try moveEndpoint(stage, limb: .leftLeg, offset: -0.023 * right + 0.065 * up, camera: geometry)
        let guide = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: ankle, camera: geometry, handle: .bend), "start a knee guide drag")
        let knee = try OffscreenCheck.value(guide.solution(translation: [19, -6], canvas: geometry.dimensions),
                                            "solve the knee guide on the held motion")
        try OffscreenCheck.require(stage.applyLimbPose(ankle, solution: knee), "commit the knee guide")
        let leg = try snapshot(stage, .leftLeg)
        let authored = try OffscreenCheck.value(stage.subject, "capture the edited held pose")
        try OffscreenCheck.require(stage.motion?.time == time && authored.edit.angles["leftRingIntermediate"] != nil &&
                                   authored.edit.angles["rightMiddleIntermediate"] != nil &&
                                   simd_distance(leg.chain.bend.position, ankle.chain.bend.position) > 0.01,
                                   "author both hand gestures and a real knee edit")

        let photo = PhotoBackground()
        photo.presentVRM(camera: camera)
        photo.setPhotorealistic(true)
        let before = try await render(scene, photo, url: output.appendingPathComponent("pose-library-saved.png"))
        let original = try library.capture(from: stage, for: id)
        let duplicate = try library.duplicate(original)
        let name = "摄影动作副本"
        let renamed = try library.rename(duplicate, to: name)
        try OffscreenCheck.require(original.id != renamed.id && duplicate.id != renamed.id && renamed.name == name &&
                                   library.entries.count == 2 && library.entries.contains(original) &&
                                   library.entries.contains(renamed) && !library.entries.contains(duplicate) &&
                                   stage.subject?.edit == authored.edit && stage.subject?.poseID == authored.poseID && stage.motion?.time == time,
                                   "copy and rename independently of the original entry and the displayed pose")

        let reopened = VRMPoseLibrary(directory: directory)
        try reopened.reload()
        let chosen = try OffscreenCheck.value(reopened.entries.first { $0.name == name }, "choose the named copy from the reloaded list")
        try OffscreenCheck.require(chosen.id == renamed.id && reopened.entries.count == 2 &&
                                   reopened.entries.contains { $0.id == original.id && $0.name == original.name },
                                   "reopen both persistent entries with their own names")

        let temporary = VRMPosePreset(edit: VRMAvatar.Edit(angles: ["leftHand": [0, 21, 0]], expressions: ["happy": 0.21]))
        try stage.applyPosePreset(temporary, to: id)
        let changedWrist = try snapshot(stage, .leftArm)
        let changedLeg = try snapshot(stage, .leftLeg)
        try OffscreenCheck.require(displacement(wrist.chain, changedWrist.chain) > 0.02 &&
                                   displacement(leg.chain, changedLeg.chain) > 0.02 && stage.subject?.edit != authored.edit &&
                                   stage.motion?.time == time, "change both limbs and facial expression before applying the copy")
        let trial = try OffscreenCheck.value(stage.subject, "read the trial pose before applying the named copy")
        let manualTarget: SIMD3<Float> = [0.45, 1.1, 1.65]
        stage.setLookTarget(manualTarget)
        scene.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "install history for the two avatar actions")
        try scene.edit("应用人物姿势") { try reopened.apply(chosen, to: stage, for: id) }
        try OffscreenCheck.require(history.rows.map(\.title) == ["应用人物姿势"] && stage.subject?.edit == authored.edit,
                                   "apply the named copy as one workspace action")
        try await history.undo()
        try OffscreenCheck.require(stage.subject?.edit == trial.edit && stage.motion?.time == time && history.canRedo,
                                   "undo restores the trial pose at the same motion time")
        try await history.redo()
        try OffscreenCheck.require(stage.subject?.edit == authored.edit && stage.motion?.time == time,
                                   "redo restores the named pose at the same motion time")
        scene.edit("设置摄影镜头视线") { stage.setPhotoCameraFollow(true, for: id) }
        try OffscreenCheck.require(history.rows.map(\.title) == ["应用人物姿势", "设置摄影镜头视线"] && stage.subject?.followsPhotoCamera == true,
                                   "change camera gaze in a separate workspace action")
        try await history.undo()
        try OffscreenCheck.require(stage.subject?.followsPhotoCamera == false && stage.subject?.lookTarget == manualTarget &&
                                   stage.subject?.edit == authored.edit && stage.motion?.time == time,
                                   "undo only camera follow and preserve the manual target, pose and motion time")
        try await history.redo()
        try OffscreenCheck.require(stage.subject?.followsPhotoCamera == true && stage.subject?.lookTarget == manualTarget &&
                                   stage.subject?.edit == authored.edit && stage.motion?.time == time,
                                   "redo camera follow without replacing manual avatar data")
        try await history.undo()
        stage.setLookTarget(authored.lookTarget)
        let restored = try OffscreenCheck.value(stage.subject, "read the pose applied from the named list")
        let restoredWrist = try snapshot(stage, .leftArm), restoredLeg = try snapshot(stage, .leftLeg)
        let shift = max(displacement(wrist.chain, restoredWrist.chain), displacement(leg.chain, restoredLeg.chain))
        let originalMeshes = try authored.photoObjects(), restoredMeshes = try restored.photoObjects()
        let meshMatches = originalMeshes.count == restoredMeshes.count && zip(originalMeshes, restoredMeshes).allSatisfy {
            $0.mesh.positions == $1.mesh.positions && $0.mesh.indices == $1.mesh.indices
        }
        let after = try await render(scene, photo, url: output.appendingPathComponent("pose-library-reapplied.png"))
        let exactStill = before.bytes == after.bytes
        try OffscreenCheck.require(restored.edit == authored.edit && restored.edit.expressions["happy"] == 0.67 &&
                                   stage.motion?.time == time && scene.selection == id && shift < 0.000_002 &&
                                   meshMatches && exactStill && stage.springStepCount == 0,
                                   "restore the exact hands, expression, wrist and leg geometry on the same held motion")

        let report = Report(originalID: original.id, originalName: original.name, copyID: chosen.id, copyName: chosen.name,
                            motionTime: time, authoredBones: restored.edit.angles.count,
                            restoredVertices: restoredMeshes.reduce(0) { $0 + $1.mesh.positions.count },
                            restoredLimbDisplacementMillimetres: shift * 1000, identicalStill: exactStill)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("vrm-pose-library-check.json"), options: .atomic)
        print("Reopened the named Twist pose copy and restored \(report.restoredVertices) vertices and the identical still at \(time) seconds")
    }

    private static func snapshot(_ stage: VRMPhotoStage, _ limb: VRMLimbPose.Limb) throws -> VRMLimbPose.Snapshot {
        try OffscreenCheck.value(stage.limbPoseSnapshot(limb), "read the actual \(limb) joints")
    }

    private static func moveEndpoint(_ stage: VRMPhotoStage, limb: VRMLimbPose.Limb, offset: SIMD3<Float>,
                                     camera: PhotoCameraGeometry) throws -> VRMLimbPose.Snapshot {
        let initial = try snapshot(stage, limb)
        let endpoint = initial.chain.endpoint.position
        let canvas = camera.dimensions
        let drag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: initial, camera: camera), "start an endpoint drag")
        let start = try OffscreenCheck.value(VRMLimbPose.project(endpoint, camera: camera, canvas: canvas), "project the original endpoint")
        let target = try OffscreenCheck.value(VRMLimbPose.project(endpoint + offset, camera: camera, canvas: canvas), "project the moved endpoint")
        let solution = try OffscreenCheck.value(drag.solution(translation: target - start, canvas: canvas), "solve the endpoint drag")
        try OffscreenCheck.require(!solution.isClamped && stage.applyLimbPose(initial, solution: solution), "commit a reachable endpoint pose")
        return try snapshot(stage, limb)
    }

    private static func displacement(_ first: VRMLimbPose.Chain, _ second: VRMLimbPose.Chain) -> Float {
        max(simd_distance(first.root.position, second.root.position), simd_distance(first.bend.position, second.bend.position),
            simd_distance(first.endpoint.position, second.endpoint.position))
    }

    private static func render(_ scene: SceneState, _ photo: PhotoBackground, url: URL) async throws -> RGBAImage {
        let frame = try await photo.render(objects: [], longestEdge: 576, mode: photo.renderMode,
                                           vrm: scene.vrm.subject, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the full posed Twist")
        try PhotoExportSnapshot(frame: frame).writePNG(to: url)
        return try RGBAImage(frame.image)
    }
}
