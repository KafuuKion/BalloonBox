import CoreGraphics
import Foundation
import simd

@MainActor
enum VRMArmPoseCheck {
    private struct Report: Encodable {
        let modelSHA256: String
        let motionSHA256: String
        let motionTime: Double
        let triangles: Int
        let manualWristErrorMillimetres: Float
        let wristBefore: SIMD3<Float>
        let wristTarget: SIMD3<Float>
        let wristAfter: SIMD3<Float>
        let wristErrorMillimetres: Float
        let elbowErrorMillimetres: Float
        let upperAndLowerArmLengthsMillimetres: SIMD2<Float>
        let maximumArmLengthChangeMillimetres: Float
        let oppositeArmDisplacementMillimetres: Float
        let changedStillPixels: Int
        let clampedReachMillimetres: Float
        let rightWristErrorMillimetres: Float
        let rightElbowErrorMillimetres: Float
        let leftArmDisplacementDuringRightDragMillimetres: Float
        let rightDragChangedStillPixels: Int
        let maximumReopenedArmDisplacementMillimetres: Float
        let staleDragRejected: Bool
        let otherEditsPreserved: Bool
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
        let id = try OffscreenCheck.value(stage.subject?.id, "select Twist")
        let position = SIMD3<Float>(0.12, 0.89, -0.05)
        let rotation = SIMD3<Float>(0, -12, 0)
        let camera = WorkspaceCamera(focus: [0, 0.91, 0], yaw: 0, tilt: 0.035, distance: 3.15)
        let gaze = camera.eye + SIMD3<Float>(0.15, 0.16, 0)
        scene.setPosition(position, for: id)
        scene.setRotation(rotation, for: id)
        scene.setViewCamera(camera)
        let manualError = try checkManualDrag(stage, camera: camera)
        try await stage.loadMotion(from: motion, for: id)
        let time = 13.33
        stage.setMotionTime(time, for: id)
        stage.setAngle(-17, axis: 1, bone: "leftHand")
        stage.setAngle(-6, axis: 2, bone: "rightLowerArm")
        stage.setAngle(12, axis: 1, bone: "head")
        stage.setLookTarget(gaze)
        stage.setExpression("happy", weight: 0.67)
        stage.applyHandPose(.peace, side: .left, strength: 1, for: id)
        stage.applyHandPose(.fist, side: .right, strength: 1, for: id)
        let original = try OffscreenCheck.value(stage.subject, "capture the held motion and authored edits")
        try OffscreenCheck.require(stage.motion?.time == time && original.edit.angles["leftRingIntermediate"] != nil &&
                                   original.edit.angles["rightMiddleIntermediate"] != nil,
                                   "Twist holds the real motion with independent authored hand gestures")

        let photography = PhotoBackground()
        photography.presentVRM(camera: camera)
        photography.setPhotorealistic(true)
        let beforeFrame = try await render(scene, photography, output: output, name: "arm-before")
        let geometry = try OffscreenCheck.value(beforeFrame.cameraGeometry, "read the photograph's projection")
        let canvas = 0.82 * SIMD2(Double(beforeFrame.displayImage.width), Double(beforeFrame.displayImage.height))
        let left = try OffscreenCheck.value(stage.limbPoseSnapshot(.leftArm), "read the posed left arm chain")
        let right = try OffscreenCheck.value(stage.limbPoseSnapshot(.rightArm), "read the posed right arm chain")
        let arm = left.chain
        let originalLengths = lengths(arm)
        try OffscreenCheck.require(simd_distance(originalLengths, SIMD2(0.21985, 0.21469)) < 0.000_03,
                                   "the actual Twist arm has the expected measured segment lengths")

        let drag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: left, camera: geometry), "begin the wrist drag")
        let start = try OffscreenCheck.value(VRMLimbPose.project(arm.endpoint.position, camera: geometry, canvas: canvas),
                                             "project the wrist onto the photograph")
        let horizontalOffset = 0.045 * SIMD3<Float>(geometry.right)
        let verticalOffset = -0.040 * SIMD3<Float>(geometry.up)
        let target = arm.endpoint.position + horizontalOffset + verticalOffset
        let finish = try OffscreenCheck.value(VRMLimbPose.project(target, camera: geometry, canvas: canvas),
                                              "project a reachable point in the wrist's drag plane")
        let reached = try OffscreenCheck.value(drag.solution(translation: finish - start, canvas: canvas),
                                               "solve a reachable drag on the photograph")
        let stationary = try OffscreenCheck.value(drag.solution(translation: .zero, canvas: canvas), "solve a stationary drag")
        try OffscreenCheck.require(stationary.endpoint == arm.endpoint.position && stationary.bend == arm.bend.position &&
                                   stationary.rootAngles == arm.root.manualAngles && stationary.bendAngles == arm.bend.manualAngles,
                                   "a stationary drag preserves the exact starting pose")
        let far = try OffscreenCheck.value(drag.solution(translation: [canvas.x, 0], canvas: canvas),
                                           "solve a drag beyond the arm's reach")
        let farReach = simd_distance(arm.root.position, far.endpoint)
        let farUpper = far.bend - arm.root.position
        let farLower = far.endpoint - far.bend
        let farPoint = try OffscreenCheck.value(VRMLimbPose.project(far.endpoint, camera: geometry, canvas: canvas),
                                                "project the snapped wrist")
        try OffscreenCheck.require(!reached.isClamped && simd_distance(reached.endpoint, target) < 0.000_1,
                                   "the photograph mapping reaches the intended target")
        try OffscreenCheck.require(far.isClamped && abs(farReach - (originalLengths.x + originalLengths.y)) < 0.000_02 &&
                                   simd_distance(SIMD2(simd_length(farUpper), simd_length(farLower)), originalLengths) < 0.000_02 &&
                                   simd_dot(simd_normalize(farUpper), simd_normalize(farLower)) > 0.9999 &&
                                   start.x + canvas.x - farPoint.x > canvas.x * 0.1,
                                   "an unreachable drag snaps to the straight-arm boundary with both lengths intact")
        try OffscreenCheck.require(stage.applyLimbPose(left, solution: reached), "apply the solved left-arm pose")

        let final = try OffscreenCheck.value(stage.subject, "read the posed person after committing the drag")
        let moved = try OffscreenCheck.value(stage.limbPoseSnapshot(.leftArm), "read the applied left arm")
        let fixed = try OffscreenCheck.value(stage.limbPoseSnapshot(.rightArm), "read the untouched right arm")
        let wristError = simd_distance(moved.chain.endpoint.position, target)
        let elbowError = simd_distance(moved.chain.bend.position, reached.bend)
        let lengthShift = simd_reduce_max(simd_abs(lengths(moved.chain) - originalLengths))
        let oppositeShift = maximumDisplacement(right.chain, fixed.chain)
        try OffscreenCheck.require(wristError < 0.003 && elbowError < 0.003 &&
                                   simd_distance(moved.chain.root.position, arm.root.position) < 0.000_002 &&
                                   lengthShift < 0.000_02 && oppositeShift < 0.000_002,
                                   "reach with the actual arm while holding shoulder, segment lengths and opposite arm")

        let armBones = Set(["leftUpperArm", "leftLowerArm"])
        let keepsAngles = original.edit.angles.filter { !armBones.contains($0.key) } ==
            final.edit.angles.filter { !armBones.contains($0.key) }
        let preservesEdits = keepsAngles && final.edit.expressions == original.edit.expressions &&
            final.id == id && scene.selection == id && final.position == position && final.rotationDegrees == rotation &&
            final.lookTarget == gaze && scene.editorCamera == camera && photography.camera == camera && stage.motion?.time == time
        let steps = try OffscreenCheck.value(stage.springStepCount, "read the unadvanced Twist spring simulation")
        try OffscreenCheck.require(preservesEdits && scene.isPaused && steps == 0 && stage.springError == nil,
                                   "keep gestures, wrist and head angles, expression, gaze, placement, camera and motion time")
        let afterFrame = try await render(scene, photography, output: output, name: "arm-after")
        let changedPixels = try pixelDifference(beforeFrame.image, afterFrame.image)
        try OffscreenCheck.require(changedPixels > 100, "the applied pose visibly changes the genuine rendered still")

        let rightDrag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: fixed, camera: geometry), "begin a right-wrist drag")
        let rightStart = try OffscreenCheck.value(VRMLimbPose.project(fixed.chain.endpoint.position, camera: geometry, canvas: canvas),
                                                  "project the right wrist")
        let rightTarget = fixed.chain.endpoint.position - horizontalOffset + verticalOffset
        let rightFinish = try OffscreenCheck.value(VRMLimbPose.project(rightTarget, camera: geometry, canvas: canvas),
                                                   "project a reachable right-wrist target")
        let rightSolution = try OffscreenCheck.value(rightDrag.solution(translation: rightFinish - rightStart, canvas: canvas),
                                                     "solve the right-wrist drag")
        try OffscreenCheck.require(!rightSolution.isClamped && stage.applyLimbPose(fixed, solution: rightSolution),
                                   "commit another reachable drag on the right side")
        let both = try OffscreenCheck.value(stage.subject, "read the person with both arm edits")
        let heldLeft = try OffscreenCheck.value(stage.limbPoseSnapshot(.leftArm), "read the retained left arm")
        let movedRight = try OffscreenCheck.value(stage.limbPoseSnapshot(.rightArm), "read the applied right arm")
        let rightWristError = simd_distance(movedRight.chain.endpoint.position, rightTarget)
        let rightElbowError = simd_distance(movedRight.chain.bend.position, rightSolution.bend)
        let leftShift = maximumDisplacement(heldLeft.chain, moved.chain)
        let rightLengthShift = simd_distance(lengths(movedRight.chain), lengths(fixed.chain))
        let rightBones = Set(["rightUpperArm", "rightLowerArm"])
        let keepsOtherAngles = both.edit.angles.filter { !rightBones.contains($0.key) } ==
            final.edit.angles.filter { !rightBones.contains($0.key) }
        try OffscreenCheck.require(rightWristError < 0.003 && rightElbowError < 0.003 &&
                                   simd_distance(movedRight.chain.root.position, fixed.chain.root.position) < 0.000_002 &&
                                   leftShift < 0.000_002 && rightLengthShift < 0.000_02 && keepsOtherAngles &&
                                   both.edit.expressions == final.edit.expressions && stage.motion?.time == time,
                                   "reach on the right while keeping the left arm, finger edits and other channels")
        let bothFrame = try await render(scene, photography, output: output, name: "arm-both")
        let rightChangedPixels = try pixelDifference(afterFrame.image, bothFrame.image)
        try OffscreenCheck.require(rightChangedPixels > 100, "the right drag also changes the real photograph")

        let sceneURL = output.appendingPathComponent("Twist-arm-drags.balloonbox.json")
        try scene.makeProjectDocument(photography: photography).write(to: sceneURL)
        let reopened = SceneState()
        try await reopened.open(SceneDocument.read(from: sceneURL))
        let reopenedLeft = try OffscreenCheck.value(reopened.vrm.limbPoseSnapshot(.leftArm), "reopen the left arm")
        let reopenedRight = try OffscreenCheck.value(reopened.vrm.limbPoseSnapshot(.rightArm), "reopen the right arm")
        let reopenedShift = max(maximumDisplacement(reopenedLeft.chain, heldLeft.chain),
                                maximumDisplacement(reopenedRight.chain, movedRight.chain))
        try OffscreenCheck.require(reopenedShift < 0.000_002 && reopened.vrm.subject?.edit == both.edit &&
                                   reopened.vrm.motion?.time == time && reopened.editorCamera == camera && reopened.isPaused,
                                   "both committed wrist endpoints and the same motion time survive a project reopen")

        let staleDrag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: heldLeft, camera: geometry),
                                                 "draft another wrist drag from the applied pose")
        let staleSolution = try OffscreenCheck.value(staleDrag.solution(translation: [8, -6], canvas: canvas),
                                                     "solve the draft before editing the expression")
        stage.setExpression("happy", weight: 0.46)
        let later = try OffscreenCheck.value(stage.subject, "read the intervening expression edit")
        let rejected = !stage.applyLimbPose(heldLeft, solution: staleSolution)
        try OffscreenCheck.require(rejected && later.edit.expressions["happy"] == 0.46 &&
                                   stage.subject?.poseID == later.poseID && stage.subject?.edit == later.edit,
                                   "reject a draft that predates another edit")

        let report = Report(modelSHA256: modelHash, motionSHA256: motionHash, motionTime: time,
                            triangles: final.avatar.triangleCount, manualWristErrorMillimetres: manualError * 1000,
                            wristBefore: arm.endpoint.position, wristTarget: target,
                            wristAfter: moved.chain.endpoint.position, wristErrorMillimetres: wristError * 1000,
                            elbowErrorMillimetres: elbowError * 1000, upperAndLowerArmLengthsMillimetres: originalLengths * 1000,
                            maximumArmLengthChangeMillimetres: lengthShift * 1000,
                            oppositeArmDisplacementMillimetres: oppositeShift * 1000, changedStillPixels: changedPixels,
                            clampedReachMillimetres: farReach * 1000, rightWristErrorMillimetres: rightWristError * 1000,
                            rightElbowErrorMillimetres: rightElbowError * 1000,
                            leftArmDisplacementDuringRightDragMillimetres: leftShift * 1000,
                            rightDragChangedStillPixels: rightChangedPixels,
                            maximumReopenedArmDisplacementMillimetres: reopenedShift * 1000, staleDragRejected: rejected,
                            otherEditsPreserved: preservesEdits, pausedSpringSteps: steps)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("vrm-arm-pose-check.json"), options: .atomic)
        print("Twist wrist reached the drag target within \(report.wristErrorMillimetres) mm; \(changedPixels) still pixels changed")
    }

    private static func checkManualDrag(_ stage: VRMPhotoStage, camera: WorkspaceCamera) throws -> Float {
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: nil, width: 576, height: 384)
        let canvas = geometry.dimensions
        let initial = try OffscreenCheck.value(stage.limbPoseSnapshot(.leftArm), "read the unanimated left arm")
        let right = try OffscreenCheck.value(stage.limbPoseSnapshot(.rightArm), "read the unanimated right arm")
        let chain = initial.chain
        let rest = lengths(chain)
        let extensionGap = rest.x + rest.y - simd_distance(chain.endpoint.position, chain.root.position)
        try OffscreenCheck.require(stage.motion == nil && abs(extensionGap) < 0.000_05, "start with the near-straight rest arm")
        let target = chain.endpoint.position - 0.060 * SIMD3<Float>(geometry.right) - 0.060 * SIMD3<Float>(geometry.up)
        let drag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: initial, camera: geometry), "begin an unanimated wrist drag")
        let start = try OffscreenCheck.value(VRMLimbPose.project(chain.endpoint.position, camera: geometry, canvas: canvas), "project the rest wrist")
        let finish = try OffscreenCheck.value(VRMLimbPose.project(target, camera: geometry, canvas: canvas), "project the inward target")
        let solved = try OffscreenCheck.value(drag.solution(translation: finish - start, canvas: canvas), "bend the initially straight arm")
        try OffscreenCheck.require(!solved.isClamped && stage.applyLimbPose(initial, solution: solved), "apply the manual-only arm drag")
        let after = try OffscreenCheck.value(stage.limbPoseSnapshot(.leftArm), "read the bent manual arm")
        let rightAfter = try OffscreenCheck.value(stage.limbPoseSnapshot(.rightArm), "read the unaffected unanimated arm")
        let error = simd_distance(after.chain.endpoint.position, target)
        try OffscreenCheck.require(error < 0.003 && simd_distance(after.chain.bend.position, solved.bend) < 0.003 &&
                                   simd_distance(chain.bend.position, after.chain.bend.position) > 0.02 &&
                                   simd_distance(lengths(after.chain), rest) < 0.000_02 &&
                                   maximumDisplacement(right.chain, rightAfter.chain) < 0.000_002,
                                   "bend and reach from rest while preserving both segment lengths and the opposite arm")
        for bone in ["leftUpperArm", "leftLowerArm"] {
            for axis in 0..<3 { stage.setAngle(0, axis: axis, bone: bone) }
        }
        let reset = try OffscreenCheck.value(stage.limbPoseSnapshot(.leftArm), "reset the test's two angle keys")
        try OffscreenCheck.require(stage.subject?.edit.angles.isEmpty == true && maximumDisplacement(chain, reset.chain) < 0.000_002,
                                   "restore the imported rest pose before applying the motion")
        return error
    }

    private static func lengths(_ chain: VRMLimbPose.Chain) -> SIMD2<Float> {
        [simd_distance(chain.root.position, chain.bend.position), simd_distance(chain.bend.position, chain.endpoint.position)]
    }

    private static func maximumDisplacement(_ first: VRMLimbPose.Chain, _ second: VRMLimbPose.Chain) -> Float {
        max(simd_distance(first.root.position, second.root.position),
            simd_distance(first.bend.position, second.bend.position), simd_distance(first.endpoint.position, second.endpoint.position))
    }

    private static func render(_ scene: SceneState, _ photography: PhotoBackground,
                               output: URL, name: String) async throws -> PhotoBackground.Frame {
        let frame = try await photography.render(objects: [], longestEdge: 576, mode: photography.renderMode,
                                                 vrm: scene.vrm.subject, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the full textured Twist snapshot")
        try PhotoExportSnapshot(frame: frame).writePNG(to: output.appendingPathComponent("\(name).png"))
        return frame
    }

    private static func pixelDifference(_ first: CGImage, _ second: CGImage) throws -> Int {
        let before = try RGBAImage(first), after = try RGBAImage(second)
        try OffscreenCheck.require(before.width == after.width && before.height == after.height, "hold the photograph dimensions")
        return (0..<(before.width * before.height)).count { before[$0] != after[$0] }
    }
}
