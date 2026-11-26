import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers

@MainActor
enum VRMPhotoCameraLookCheck {
    private struct Report: Encodable {
        let modelSHA256: String
        let defaultOff: Bool
        let distinctCameraEyeDistanceMetres: Float
        let workspaceChangedVertices: Int
        let workspaceChangedPixelsFromManual: Int
        let bothWorkspaceTargetsMatched: Bool
        let fixedTargetMatched: Bool
        let fixedCameraUnaffectedByWorkspaceMove: Bool
        let savedFollowAndManualTarget: Bool
        let reopenedStillMatched: Bool
        let turnedOffMatchesManualStill: Bool
    }

    static func run(model: URL, output: URL) async throws {
        let hash = try await SceneDocument.Resource.fingerprint(of: model)
        try OffscreenCheck.require(hash == "12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2",
                                   "use the published real Twist VRM")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        scene.isPaused = true
        try await scene.importVRM(from: model)
        let stage = scene.vrm
        let imported = try OffscreenCheck.value(stage.subject, "select Twist in photography")
        let id = imported.id
        let defaultOff = !imported.followsPhotoCamera
        try OffscreenCheck.require(defaultOff && imported.avatar.supportsLookAt, "real Twist supports look-at and begins with follow off")
        scene.setPosition([0.06, imported.avatar.size.y / 2, 0.01], for: id)
        scene.setRotation([0, -8, 0], for: id)
        stage.setAngle(19, axis: 2, bone: "leftUpperArm")
        stage.setAngle(-17, axis: 1, bone: "leftHand")
        stage.setExpression("happy", weight: 0.35)
        let target: SIMD3<Float> = [-1.20, 0.93, 2.10]
        stage.setLookTarget(target)
        let baseline = try OffscreenCheck.value(stage.subject, "retain the manually authored pose and gaze")
        let firstCamera = WorkspaceCamera(focus: [0.06, 1.37, 0], yaw: -0.16, tilt: 0.045, distance: 1.68)
        let secondCamera = WorkspaceCamera(focus: [0.06, 1.37, 0], yaw: 0.47, tilt: 0.16, distance: 1.37)
        let movedCamera = WorkspaceCamera(focus: [-0.17, 1.11, 0.04], yaw: -0.79, tilt: -0.05, distance: 2.23)
        let manualMesh = try baseline.photoObjects()
        let disabledMesh = try baseline.photoObjects(photographyEye: secondCamera.eye)
        let disabledChanges = try changedVertices(manualMesh, disabledMesh)
        try OffscreenCheck.require(disabledChanges == 0, "the disabled subject ignores a photograph eye point")

        let workspace = PhotoBackground()
        workspace.presentVRM(camera: firstCamera)
        workspace.setPhotorealistic(true)
        scene.setViewCamera(firstCamera)
        let manual = try await render(scene, workspace, output.appendingPathComponent("look-manual.png"))
        stage.setLookTarget(firstCamera.eye)
        let firstReference = try await render(scene, workspace)
        let firstReferenceMesh = try OffscreenCheck.value(stage.subject, "read the first manual gaze pose").photoObjects()
        scene.setViewCamera(secondCamera)
        stage.setLookTarget(secondCamera.eye)
        let secondReference = try await render(scene, workspace)
        let secondReferenceMesh = try OffscreenCheck.value(stage.subject, "read the second manual gaze pose").photoObjects()

        stage.setLookTarget(target)
        stage.setPhotoCameraFollow(true, for: id)
        let following = try OffscreenCheck.value(stage.subject, "enable the photography follow option")
        let firstMesh = try following.photoObjects(photographyEye: firstCamera.eye)
        let secondMesh = try following.photoObjects(photographyEye: secondCamera.eye)
        let worldMesh = try following.photoObjects()
        let vertexChanges = try changedVertices(firstMesh, secondMesh)
        let worldChanges = try changedVertices(manualMesh, worldMesh)
        try OffscreenCheck.require(vertexChanges > 0 && worldChanges == 0,
                                   "different photo eyes change gaze while the regular world pose keeps the manual target")
        scene.setViewCamera(firstCamera)
        let first = try await render(scene, workspace, output.appendingPathComponent("look-workspace-first.png"))
        scene.setViewCamera(secondCamera)
        let second = try await render(scene, workspace, output.appendingPathComponent("look-workspace-second.png"))
        let firstEyeError = try changedVertices(firstMesh, firstReferenceMesh, tolerance: 0.000_02)
        let secondEyeError = try changedVertices(secondMesh, secondReferenceMesh, tolerance: 0.000_02)
        let workspaceTargetsMatch = firstEyeError == 0 && secondEyeError == 0 &&
            equivalentStill(first, firstReference) && equivalentStill(second, secondReference)
        let pixels = changedPixels(manual, first)
        try OffscreenCheck.require(workspaceTargetsMatch && pixels > 10,
                                   "both rendered studio cameras match their own explicit eye target and differ from manual gaze")

        let backdrop = output.appendingPathComponent("look-backdrop.png")
        try makeBackdrop(backdrop)
        let fixedPhoto = PhotoBackground()
        try await fixedPhoto.load(from: backdrop, camera: secondCamera)
        fixedPhoto.setPhotorealistic(true)
        scene.setViewCamera(firstCamera)
        stage.setPhotoCameraFollow(false, for: id)
        stage.setLookTarget(secondCamera.eye)
        let fixedReference = try await render(scene, fixedPhoto)
        stage.setLookTarget(target)
        stage.setPhotoCameraFollow(true, for: id)
        let fixed = try await render(scene, fixedPhoto, output.appendingPathComponent("look-fixed.png"))
        scene.setViewCamera(movedCamera)
        let fixedFromMovedWorkspace = try await render(scene, fixedPhoto)
        let fixedMatches = equivalentStill(fixed, fixedReference)
        let fixedStayed = fixed.bytes == fixedFromMovedWorkspace.bytes
        try OffscreenCheck.require(fixedMatches && fixedStayed && fixedPhoto.camera == secondCamera && scene.editorCamera == movedCamera &&
                                   stage.subject?.edit == baseline.edit && stage.subject?.lookTarget == target,
                                   "hold the fixed photo eye across the workspace move without changing manual edits")

        let archive = output.appendingPathComponent("Twist-photo-look.balloonbox.json")
        try scene.makeProjectDocument(photography: fixedPhoto).write(to: archive)
        let saved = try SceneDocument.read(from: archive)
        let flagSaved = saved.avatar?.followsPhotoCamera == true && saved.avatar?.lookTarget == target
        try OffscreenCheck.require(flagSaved, "store automatic gaze together with the existing manual target")
        let reopened = SceneState()
        let restoredPhoto = PhotoBackground()
        try await reopened.open(saved)
        let prepared = try await PhotoBackground.prepareDocumentPhotography(saved.photography)
        restoredPhoto.applyDocumentPhotography(prepared, workspaceCamera: reopened.editorCamera,
                                               configuration: saved.checkpoint?.photoConfiguration)
        let restored = try OffscreenCheck.value(reopened.vrm.subject, "restore the avatar from the project")
        let restoredImage = try await render(reopened, restoredPhoto, output.appendingPathComponent("look-fixed-reopened.png"))
        let restoredMatches = restoredImage.bytes == fixed.bytes
        try OffscreenCheck.require(restored.followsPhotoCamera && restored.lookTarget == target && restored.edit == baseline.edit &&
                                   reopened.editorCamera == movedCamera && restoredPhoto.camera == secondCamera && restoredMatches,
                                   "restore automatic gaze, manual edits and the identical fixed photograph")

        reopened.vrm.setPhotoCameraFollow(false, for: restored.id)
        reopened.setViewCamera(firstCamera)
        let manualAgain = try await render(reopened, workspace)
        let manualReturned = manualAgain.bytes == manual.bytes
        try OffscreenCheck.require(manualReturned && reopened.vrm.subject?.followsPhotoCamera == false &&
                                   reopened.vrm.subject?.lookTarget == target && reopened.vrm.subject?.edit == baseline.edit,
                                   "turning off follow returns to the original manual gaze without resetting edits")

        let report = Report(modelSHA256: hash, defaultOff: defaultOff,
                            distinctCameraEyeDistanceMetres: simd_distance(firstCamera.eye, secondCamera.eye),
                            workspaceChangedVertices: vertexChanges, workspaceChangedPixelsFromManual: pixels,
                            bothWorkspaceTargetsMatched: workspaceTargetsMatch, fixedTargetMatched: fixedMatches,
                            fixedCameraUnaffectedByWorkspaceMove: fixedStayed, savedFollowAndManualTarget: flagSaved,
                            reopenedStillMatched: restoredMatches, turnedOffMatchesManualStill: manualReturned)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("vrm-photo-camera-look-check.json"), options: .atomic)
        print("Twist followed both studio cameras and restored the identical fixed photo; \(pixels) pixels changed from manual gaze")
    }

    private static func render(_ scene: SceneState, _ photo: PhotoBackground, _ url: URL? = nil) async throws -> RGBAImage {
        let frame = try await photo.render(objects: [], longestEdge: 576, mode: photo.renderMode,
                                           vrm: scene.vrm.subject, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the full textured Twist")
        if let url { try PhotoExportSnapshot(frame: frame).writePNG(to: url) }
        return try RGBAImage(frame.image)
    }

    private static func changedVertices(_ first: [PhotoObject], _ second: [PhotoObject], tolerance: Float = 0.000_002) throws -> Int {
        try OffscreenCheck.require(first.count == second.count, "compare the same Twist parts")
        var changed = 0
        for (before, after) in zip(first, second) {
            try OffscreenCheck.require(before.mesh.indices == after.mesh.indices &&
                                       before.mesh.positions.count == after.mesh.positions.count, "hold the real mesh topology")
            changed += zip(before.mesh.positions, after.mesh.positions).count { simd_distance($0, $1) > tolerance }
        }
        return changed
    }

    private static func changedPixels(_ first: RGBAImage, _ second: RGBAImage) -> Int {
        guard first.width == second.width, first.height == second.height else { return 0 }
        return (0..<(first.width * first.height)).count { first[$0] != second[$0] }
    }

    private static func equivalentStill(_ first: RGBAImage, _ second: RGBAImage) -> Bool {
        guard first.width == second.width, first.height == second.height else { return false }
        // Gaze may be applied before or after the spring presentation has transformed the pose.
        let changed = (0..<(first.width * first.height)).count { pixel in
            let before = first[pixel], after = second[pixel]
            return (0..<3).contains { abs(Int(before[$0]) - Int(after[$0])) > 2 }
        }
        return changed <= 8
    }

    private static func makeBackdrop(_ url: URL) throws {
        var image = RGBAImage(width: 576, height: 384)
        for y in 0..<image.height {
            let shade = UInt8(30 + 16 * y / image.height)
            for x in 0..<image.width { image[y * image.width + x] = [shade, shade + 8, shade + 17, 255] }
        }
        let destination = try OffscreenCheck.value(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil), "create the fixed backdrop")
        CGImageDestinationAddImage(destination, try image.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write the PNG backdrop")
    }
}
