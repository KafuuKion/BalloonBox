import Foundation
import simd

@MainActor
enum VRMHandPoseCheck {
    private struct MeshChanges: Encodable {
        var left = 0
        var right = 0
        var elsewhere = 0
        var maximumMetres: Float = 0
    }

    private struct Report: Encodable {
        let modelSHA256: String
        let triangles: Int
        let leftPeace: MeshChanges
        let rightFist: MeshChanges
        let leftPeaceChangedPixels: Int
        let rightFistChangedPixels: Int
        let restoredPoseVertices: Int
        let oppositeAndOtherEditsPreserved: Bool
        let pausedSpringSteps: Int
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
        let subject = try OffscreenCheck.value(stage.subject, "select Twist")
        let id = subject.id
        let position: SIMD3<Float> = [0.03, subject.avatar.size.y / 2, 0.02]
        scene.setPosition(position, for: id)
        scene.setRotation([0, -6, 0], for: id)
        stage.setAngle(12, axis: 1, bone: "head")
        stage.setAngle(9, axis: 0, bone: "leftHand")
        stage.setAngle(-7, axis: 0, bone: "rightHand")
        stage.setExpression("happy", weight: 0.67)
        let edited = try OffscreenCheck.value(stage.subject, "capture existing head, wrist and expression edits")
        try OffscreenCheck.require(stage.supportsHandPose(.left, for: id) && stage.supportsHandPose(.right, for: id),
                                   "Twist supports both independent hand controls")

        stage.applyHandPose(.open, side: .left, strength: 1, for: id)
        stage.applyHandPose(.open, side: .right, strength: 1, for: id)
        let opened = try OffscreenCheck.value(stage.subject, "open both hands")
        let openMesh = try opened.photoObjects()
        let leftCamera = try closeCamera(openMesh, direction: 1)
        let rightCamera = try closeCamera(openMesh, direction: -1)
        let leftOpen = try await render(opened, camera: leftCamera, output: output, name: "hand-left-open")
        let rightOpen = try await render(opened, camera: rightCamera, output: output, name: "hand-right-open")

        stage.applyHandPose(.fist, side: .right, strength: 1, for: id)
        let fist = try OffscreenCheck.value(stage.subject, "make a right fist")
        let fistMesh = try fist.photoObjects()
        let rightChanges = try meshChanges(openMesh, fistMesh)
        let rightFist = try await render(fist, camera: rightCamera, output: output, name: "hand-right-fist")
        let rightPixels = changedPixels(rightOpen, rightFist)
        try OffscreenCheck.require(rightChanges.right > 20 && rightChanges.left == 0 && rightChanges.elsewhere == 0 &&
                                   rightChanges.maximumMetres > 0.01 && rightPixels > 20,
                                   "the real right hand closes into a fist while the left hand and body stay in place")

        stage.applyHandPose(.peace, side: .left, strength: 1, for: id)
        let peace = try OffscreenCheck.value(stage.subject, "make a left peace sign while holding the right fist")
        let peaceMesh = try peace.photoObjects()
        let leftChanges = try meshChanges(fistMesh, peaceMesh)
        let leftPeace = try await render(peace, camera: leftCamera, output: output, name: "hand-left-peace")
        let leftPixels = changedPixels(leftOpen, leftPeace)
        try OffscreenCheck.require(leftChanges.left > 20 && leftChanges.right == 0 && leftChanges.elsewhere == 0 &&
                                   leftChanges.maximumMetres > 0.01 && leftPixels > 20,
                                   "the real left-hand peace sign changes the still while the right fist and body stay in place")
        let mediumCamera = WorkspaceCamera(focus: [0.03, position.y + 0.33, 0.02], yaw: 0, tilt: 0.14, distance: 2.25)
        _ = try await render(peace, camera: mediumCamera, output: output, name: "hand-both")

        let poseURL = output.appendingPathComponent("Twist-hands.balloonbox-pose.json")
        try stage.makePosePreset(for: id).write(to: poseURL)
        stage.applyHandPose(.rest, side: .left, strength: 1, for: id)
        let cleared = try OffscreenCheck.value(stage.subject, "clear only the left hand gesture")
        let clearedChanges = try meshChanges(peaceMesh, cleared.photoObjects())
        try OffscreenCheck.require(clearedChanges.left > 20 && clearedChanges.right == 0 && clearedChanges.elsewhere == 0 &&
                                   cleared.edit.angles.keys.allSatisfy { !isLeftFinger($0) },
                                   "clearing the left gesture returns its fingers to the imported pose")

        try stage.applyPosePreset(VRMPosePreset.read(from: poseURL), to: id)
        let restored = try OffscreenCheck.value(stage.subject, "reapply the saved hand pose")
        let restoredMesh = try restored.photoObjects()
        let restoredImage = try await render(restored, camera: leftCamera, output: output, name: "hand-left-reapplied")
        let matchesMesh = restoredMesh.count == peaceMesh.count && zip(restoredMesh, peaceMesh).allSatisfy {
            $0.mesh.positions == $1.mesh.positions && $0.mesh.indices == $1.mesh.indices
        }
        let preserved = restored.id == edited.id && scene.selection == id && restored.position == edited.position &&
            restored.rotationDegrees == edited.rotationDegrees && restored.edit.expressions == edited.edit.expressions &&
            edited.edit.angles.allSatisfy { restored.edit.angles[$0.key] == $0.value }
        let steps = try OffscreenCheck.value(stage.springStepCount, "read the unadvanced spring simulation")
        try OffscreenCheck.require(restored.edit == peace.edit && matchesMesh && restoredImage.bytes == leftPeace.bytes,
                                   "the saved pose reproduces both gestures, the actual mesh and the still")
        try OffscreenCheck.require(preserved && scene.isPaused && steps == 0 && stage.springError == nil,
                                   "retain the person's placement, wrist angles, head angle and expression")

        let report = Report(modelSHA256: hash, triangles: restored.avatar.triangleCount,
                            leftPeace: leftChanges, rightFist: rightChanges, leftPeaceChangedPixels: leftPixels,
                            rightFistChangedPixels: rightPixels,
                            restoredPoseVertices: restoredMesh.reduce(0) { $0 + $1.mesh.positions.count },
                            oppositeAndOtherEditsPreserved: preserved, pausedSpringSteps: steps)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("vrm-hand-pose-check.json"), options: .atomic)
        print("Twist right fist changed \(rightPixels) still pixels and the left peace sign changed \(leftPixels), with both gestures restored by the pose preset")
    }

    private static func isLeftFinger(_ name: String) -> Bool {
        ["leftThumb", "leftIndex", "leftMiddle", "leftRing", "leftLittle"].contains { name.hasPrefix($0) }
    }

    private static func meshChanges(_ before: [PhotoObject], _ after: [PhotoObject]) throws -> MeshChanges {
        try OffscreenCheck.require(before.count == after.count, "compare the same Twist parts")
        var result = MeshChanges()
        for (prior, current) in zip(before, after) {
            try OffscreenCheck.require(prior.mesh.indices == current.mesh.indices &&
                                       prior.mesh.positions.count == current.mesh.positions.count, "compare identical mesh topology")
            for (old, new) in zip(prior.mesh.positions, current.mesh.positions) {
                let distance = simd_distance(old, new)
                guard distance > 0.000_01 else { continue }
                result.maximumMetres = max(result.maximumMetres, distance)
                if old.x > 0.48 { result.left += 1 }
                else if old.x < -0.48 { result.right += 1 }
                else { result.elsewhere += 1 }
            }
        }
        return result
    }

    private static func closeCamera(_ parts: [PhotoObject], direction: Float) throws -> WorkspaceCamera {
        let points = parts.flatMap { part in
            part.mesh.positions.filter { direction * $0.x > 0.52 }.map {
                part.position + part.orientation.act($0)
            }
        }
        let first = try OffscreenCheck.value(points.first, "find the extended Twist hand")
        let low = points.reduce(first, simd_min), high = points.reduce(first, simd_max)
        return WorkspaceCamera(focus: (low + high) / 2, yaw: direction * 0.3, tilt: 0.66, distance: 0.43)
    }

    private static func render(_ subject: VRMPhotoSubject, camera: WorkspaceCamera,
                               output: URL, name: String) async throws -> RGBAImage {
        let photography = PhotoBackground()
        photography.presentVRM(camera: camera)
        photography.setPhotorealistic(true)
        let frame = try await photography.render(objects: [], longestEdge: 576, mode: photography.renderMode,
                                                 vrm: subject, workspaceCamera: camera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the full textured Twist snapshot")
        try PhotoExportSnapshot(frame: frame).writePNG(to: output.appendingPathComponent("\(name).png"))
        return try RGBAImage(frame.image)
    }

    private static func changedPixels(_ first: RGBAImage, _ second: RGBAImage) -> Int {
        (0..<(first.width * first.height)).count { first[$0] != second[$0] }
    }
}
