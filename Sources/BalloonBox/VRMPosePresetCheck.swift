import Foundation
import simd

@MainActor
enum VRMPosePresetCheck {
    private static let twistSHA256 = "12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2"

    private struct Report: Encodable {
        let sourceSHA256: String
        let fileBytes: Int
        let triangles: Int
        let sourcePerson: UUID
        let targetPerson: UUID
        let changedStillPixels: Int
        let restoredVertices: Int
        let matchesReferenceStill: Bool
        let placementCameraAndLightingPreserved: Bool
        let incompatibleFileRejected: Bool
        let pausedSpringSteps: Int
    }

    static func run(model: URL, photo: URL, output: URL) async throws {
        let hash = try await SceneDocument.Resource.fingerprint(of: model)
        try OffscreenCheck.require(hash == twistSHA256, "use the published real Twist VRM")
        let photoHash = try await SceneDocument.Resource.fingerprint(of: photo)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let source = SceneState()
        source.isPaused = true
        try await source.importVRM(from: model)
        let sourceID = try OffscreenCheck.value(source.vrm.subject?.id, "select the source Twist")
        poseA(source.vrm)
        let original = try source.vrm.makePosePreset(for: sourceID)
        try OffscreenCheck.require(original.angles.count == 2 && original.expressions == ["happy": 0.67],
                                   "save meaningful supported bone and expression edits")
        let poseFile = output.appendingPathComponent("Twist.balloonbox-pose.json")
        try original.write(to: poseFile)
        let fileData = try Data(contentsOf: poseFile)
        let json = try OffscreenCheck.value(JSONSerialization.jsonObject(with: fileData) as? [String: Any], "read the reusable pose file")
        try OffscreenCheck.require(Set(json.keys) == ["version", "angles", "expressions"], "store only authored pose channels")
        let saved = try VRMPosePreset.read(from: poseFile)
        try OffscreenCheck.require(saved == original, "read back the exact saved pose")

        let target = SceneState()
        target.isPaused = true
        try await target.importVRM(from: model)
        let subject = try OffscreenCheck.value(target.vrm.subject, "select a fresh Twist in another scene")
        try OffscreenCheck.require(subject.id != sourceID && subject.avatar.triangleCount == 36_470 &&
                                   subject.avatar.bones.contains("rightUpperArm") && subject.avatar.expressions.contains("blink") &&
                                   subject.avatar.supportsLookAt, "use the second import and real Twist edit channels")

        let fixedCamera = WorkspaceCamera(focus: [0, 0.91, 0], yaw: 0, tilt: 0.035, distance: 3.15)
        let workspace = WorkspaceCamera(focus: [0.2, 1, 0.1], yaw: 0.39, tilt: 0.16, distance: 3.85)
        let position: SIMD3<Float> = [0.14, 0.89, -0.08]
        let rotation: SIMD3<Float> = [0, -13, 0]
        let gaze = fixedCamera.eye + SIMD3<Float>(0.15, 0.16, 0)
        target.setViewCamera(workspace)
        target.setPosition(position, for: subject.id)
        target.setRotation(rotation, for: subject.id)
        target.vrm.setLookTarget(gaze)
        let photography = PhotoBackground()
        try await photography.load(from: photo, camera: fixedCamera)
        photography.setPhotorealistic(true)
        var lighting = try OffscreenCheck.value(photography.photoLighting, "read the independent photo light")
        lighting.source = [0.29, 0.24]
        lighting.keyColor = [1, 0.90, 0.80]
        photography.setPhotoLighting(lighting)
        photography.setPhotoLightingEnabled(true)
        let lightingRecord = try OffscreenCheck.value(photography.makeDocumentPhotography(), "snapshot target photo and lighting")

        poseA(target.vrm)
        let reference = try OffscreenCheck.value(target.vrm.subject, "capture the manually authored reference pose")
        let referenceParts = try reference.photoObjects()
        let referenceImage = try await render(target, photography, url: output.appendingPathComponent("pose-reference.png"))

        target.vrm.setAngle(-36, axis: 2, bone: "leftUpperArm")
        target.vrm.setAngle(19, axis: 1, bone: "leftHand")
        target.vrm.setAngle(-37, axis: 2, bone: "rightUpperArm")
        target.vrm.setExpression("happy", weight: 0)
        target.vrm.setExpression("blink", weight: 0.55)
        let edited = try OffscreenCheck.value(target.vrm.subject, "author a different paused pose")
        let editedImage = try await render(target, photography, url: output.appendingPathComponent("pose-edited.png"))
        let changed = (0..<(referenceImage.width * referenceImage.height)).count { referenceImage[$0] != editedImage[$0] }
        try OffscreenCheck.require(changed > 0 && edited.edit != reference.edit && edited.poseID != reference.poseID,
                                   "the changed pause-time pose visibly changes the real character")

        let stage = target.vrm
        let revision = stage.revision
        do {
            let incompatible = VRMPosePreset(edit: .init(angles: ["missingHumanoidBone": [10, 0, 0]], expressions: ["happy": 0.9]))
            try stage.applyPosePreset(incompatible, to: subject.id)
            throw OffscreenCheck(step: "reject incompatible pose channels")
        } catch VRMPosePreset.Failure.unsupportedChannels {
            try OffscreenCheck.require(stage.revision == revision && stage.subject?.edit == edited.edit, "reject before editing any channel")
        }
        try stage.applyPosePreset(saved, to: subject.id)
        let restored = try OffscreenCheck.value(stage.subject, "apply the reusable pose on the selected target")
        let parts = try restored.photoObjects()
        let image = try await render(target, photography, url: output.appendingPathComponent("pose-reapplied.png"))
        let match = parts.count == referenceParts.count && zip(parts, referenceParts).allSatisfy {
            $0.mesh.positions == $1.mesh.positions && $0.mesh.indices == $1.mesh.indices
        }
        let unchanged = try restored.position == position && restored.rotationDegrees == rotation && restored.lookTarget == gaze &&
            restored.id == subject.id && target.selection == subject.id && target.editorCamera == workspace &&
            photography.camera == fixedCamera && photography.makeDocumentPhotography() == lightingRecord
        let sameImage = image.bytes == referenceImage.bytes
        let pausedSteps = try OffscreenCheck.value(stage.springStepCount, "read the unadvanced Twist spring simulation")
        let unchangedPhotoHash = try await SceneDocument.Resource.fingerprint(of: photo) == photoHash
        try OffscreenCheck.require(match && sameImage && saved.angles == restored.edit.angles && saved.expressions == restored.edit.expressions,
                                   "restoring the preset reproduces the authored mesh and still, including clearing extra edits")
        try OffscreenCheck.require(unchanged && unchangedPhotoHash && source.isPaused && target.isPaused && pausedSteps == 0 && stage.springError == nil,
                                   "retain placement, gaze, both cameras, original photo, lighting and pause")

        let report = Report(sourceSHA256: hash, fileBytes: fileData.count, triangles: restored.avatar.triangleCount,
                            sourcePerson: sourceID, targetPerson: restored.id, changedStillPixels: changed,
                            restoredVertices: parts.reduce(0) { $0 + $1.mesh.positions.count }, matchesReferenceStill: sameImage,
                            placementCameraAndLightingPreserved: unchanged, incompatibleFileRejected: true, pausedSpringSteps: pausedSteps)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("vrm-pose-preset.json"), options: .atomic)
        print("Reused the real Twist pose in a second paused scene; \(changed) edited pixels and the reference still restored")
    }

    private static func poseA(_ stage: VRMPhotoStage) {
        stage.setAngle(31, axis: 2, bone: "leftUpperArm")
        stage.setAngle(-17, axis: 1, bone: "leftHand")
        stage.setExpression("happy", weight: 0.67)
    }

    private static func render(_ scene: SceneState, _ photography: PhotoBackground, url: URL) async throws -> RGBAImage {
        let frame = try await photography.render(objects: [], longestEdge: 384, mode: photography.renderMode,
                                                 vrm: scene.vrm.subject, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the full Twist snapshot")
        try PhotoExportSnapshot(frame: frame).writePNG(to: url)
        return try RGBAImage(frame.image)
    }
}
