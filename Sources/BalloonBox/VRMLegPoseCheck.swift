import Foundation
import simd

@MainActor
enum VRMLegPoseCheck {
    private struct Applied: Encodable {
        let ankleErrorMillimetres: Float
        let kneeErrorMillimetres: Float
        let footRotationChangeDegrees: Float
    }

    private struct Report: Encodable {
        let modelSHA256: String
        let motionSHA256: String
        let motionTime: Double
        let restingAnkle: Applied
        let restingKnee: Applied
        let kneeGuideMovementMillimetres: Float
        let minimumAndMaximumReachMillimetres: SIMD2<Float>
        let restingAnkleChangedPixels: Int
        let restingKneeChangedPixels: Int
        let wristMovementMillimetres: Float
        let wristChangedPixels: Int
        let reopenedWristChainShiftMillimetres: Float
        let motionLeft: Applied
        let motionRight: Applied
        let motionKnee: Applied
        let motionLeftChangedPixels: Int
        let motionRightChangedPixels: Int
        let motionKneeChangedPixels: Int
        let reopenedJointShiftMillimetres: Float
        let pausedSpringSteps: Int
    }

    private struct View {
        let geometry: PhotoCameraGeometry
        let canvas: SIMD2<Double>

        init(_ frame: PhotoBackground.Frame) throws {
            geometry = try OffscreenCheck.value(frame.cameraGeometry, "read the actual photo projection")
            canvas = 0.82 * SIMD2(Double(frame.displayImage.width), Double(frame.displayImage.height))
        }

        func translation(from start: SIMD3<Float>, to end: SIMD3<Float>) throws -> SIMD2<Double> {
            try projected(end) - projected(start)
        }

        private func projected(_ point: SIMD3<Float>) throws -> SIMD2<Double> {
            try OffscreenCheck.value(VRMLimbPose.project(point, camera: geometry, canvas: canvas), "project a leg joint onto the photo")
        }

        func inwardTarget(_ chain: VRMLimbPose.Chain, distance: Float, lateral: Float) -> SIMD3<Float> {
            let inward = SIMD3<Double>(chain.root.position - chain.endpoint.position)
            let right = SIMD3<Float>(geometry.right), up = SIMD3<Float>(geometry.up)
            let plane = Float(simd_dot(inward, geometry.right)) * right + Float(simd_dot(inward, geometry.up)) * up
            return chain.endpoint.position + distance * simd_normalize(plane) + lateral * right
        }
    }

    static func run(model: URL, motion: URL, output: URL) async throws {
        let modelHash = try await SceneDocument.Resource.fingerprint(of: model)
        let motionHash = try await SceneDocument.Resource.fingerprint(of: motion)
        try OffscreenCheck.require(modelHash == "12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2" &&
                                   motionHash == "88123be97c20633b926b911c1904aae3cdc790c5416b39788b753749ba087afb",
                                   "use the published Twist and CC0 cheer motion")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let camera = WorkspaceCamera(focus: [0, 0.84, 0], yaw: 0, tilt: 0.035, distance: 3.25)
        let photo = PhotoBackground()
        photo.presentVRM(camera: camera)
        photo.setPhotorealistic(true)

        let resting = try await makeScene(model: model, camera: camera)
        let restingStage = resting.vrm
        let rest = try OffscreenCheck.value(restingStage.subject, "capture the unanimated Twist stance")
        let restLeft = try snapshot(restingStage, .leftLeg)
        let restRight = try snapshot(restingStage, .rightLeg)
        let beforeRest = try await render(resting, photo, output: output, name: "leg-rest")
        let restView = try View(beforeRest)
        let reach = try checkBoundaries(restLeft, view: restView)
        let restTarget = restLeft.chain.endpoint.position - 0.030 * SIMD3<Float>(restView.geometry.right) +
            0.075 * SIMD3<Float>(restView.geometry.up)
        let (bent, ankle) = try moveAnkle(restingStage, .leftLeg, from: restLeft, toward: restTarget, view: restView)
        try OffscreenCheck.require(bent.chain.canMoveBend, "offer the knee guide once the leg bends")
        let bentFrame = try await render(resting, photo, output: output, name: "leg-rest-ankle")
        let anklePixels = try changedPixels(beforeRest, bentFrame)
        let kneeDrag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: bent, camera: restView.geometry, handle: .bend),
                                               "start a knee guide drag on the photo")
        let kneeTarget = try OffscreenCheck.value(kneeDrag.solution(translation: [23, -9], canvas: restView.canvas),
                                                 "rotate the bend around the hip–ankle axis")
        let (guided, knee) = try apply(restingStage, .leftLeg, from: bent, solution: kneeTarget, target: bent.chain.endpoint.position)
        let kneeMovement = simd_distance(guided.chain.bend.position, bent.chain.bend.position)
        let unchangedRestRight = try snapshot(restingStage, .rightLeg)
        let afterRest = try OffscreenCheck.value(restingStage.subject, "capture the stance after knee steering")
        try OffscreenCheck.require(kneeMovement > 0.015 && chainShift(restRight.chain, unchangedRestRight.chain) < 0.000_002 &&
                                   keepsOtherEdits(rest.edit, afterRest.edit, allowing: leftLegKeys) && restingStage.motion == nil,
                                   "move the knee independently while preserving the other leg and toe angles")
        let guidedFrame = try await render(resting, photo, output: output, name: "leg-rest-knee")
        let kneePixels = try changedPixels(bentFrame, guidedFrame)
        try OffscreenCheck.require(anklePixels > 100 && kneePixels > 100, "distinguish both resting poses in the real stills")

        let scene = try await makeScene(model: model, camera: camera)
        let stage = scene.vrm
        let id = try OffscreenCheck.value(stage.subject?.id, "select Twist for the active motion")
        try await stage.loadMotion(from: motion, for: id)
        let time = 13.33
        stage.setMotionTime(time, for: id)
        stage.setExpression("happy", weight: 0.67)
        stage.setLookTarget(camera.eye + [0.1, 0.07, 0])
        stage.applyHandPose(.peace, side: .left, strength: 1, for: id)
        stage.applyHandPose(.fist, side: .right, strength: 1, for: id)
        let beforeWrist = try OffscreenCheck.value(stage.subject, "capture the held motion and both hand gestures")
        try OffscreenCheck.require(stage.motion?.time == time && beforeWrist.edit.angles["leftRingIntermediate"] != nil &&
                                   beforeWrist.edit.angles["rightMiddleIntermediate"] != nil,
                                   "author both genuine hand shapes on the held motion")
        let wristFrame = try await render(scene, photo, output: output, name: "leg-motion-before-wrist")
        let view = try View(wristFrame)
        let leftBeforeWrist = try snapshot(stage, .leftLeg), rightBeforeWrist = try snapshot(stage, .rightLeg)
        let armBefore = try snapshot(stage, .leftArm)
        let rightArm = try snapshot(stage, .rightArm)
        let wristTarget = view.inwardTarget(armBefore.chain, distance: 0.045, lateral: -0.010)
        let wristDrag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: armBefore, camera: view.geometry, handle: .endpoint),
                                                "start a wrist drag on the same photograph as the leg drags")
        let wristTranslation = try view.translation(from: armBefore.chain.endpoint.position, to: wristTarget)
        let wristSolution = try OffscreenCheck.value(wristDrag.solution(translation: wristTranslation, canvas: view.canvas),
                                                    "solve the wrist drag at the held motion time")
        try OffscreenCheck.require(!wristSolution.isClamped && stage.applyLimbPose(armBefore, solution: wristSolution),
                                   "commit a reachable wrist drag")
        let leftArm = try snapshot(stage, .leftArm)
        let wristMovement = simd_distance(armBefore.chain.endpoint.position, leftArm.chain.endpoint.position)
        let leftBefore = try snapshot(stage, .leftLeg)
        let rightBefore = try snapshot(stage, .rightLeg)
        let original = try OffscreenCheck.value(stage.subject, "capture the posed wrist before editing both legs")
        try OffscreenCheck.require(wristMovement > 0.015 && simd_distance(leftArm.chain.endpoint.position, wristTarget) < 0.003 &&
                                   chainShift(leftBeforeWrist.chain, leftBefore.chain) < 0.000_002 &&
                                   chainShift(rightBeforeWrist.chain, rightBefore.chain) < 0.000_002 &&
                                   keepsOtherEdits(beforeWrist.edit, original.edit, allowing: ["leftUpperArm", "leftLowerArm"]) &&
                                   stage.motion?.time == time,
                                   "move the wrist while preserving both legs, hand gestures and held motion")
        let beforeMotion = try await render(scene, photo, output: output, name: "leg-motion-before")
        let wristPixels = try changedPixels(wristFrame, beforeMotion)
        try OffscreenCheck.require(wristPixels > 100, "show the wrist drag in the photograph before editing the legs")
        let leftTarget = view.inwardTarget(leftBefore.chain, distance: 0.067, lateral: -0.023)
        let (leftAfter, motionLeft) = try moveAnkle(stage, .leftLeg, from: leftBefore, toward: leftTarget, view: view)
        let rightHeld = try snapshot(stage, .rightLeg)
        try OffscreenCheck.require(chainShift(rightBefore.chain, rightHeld.chain) < 0.000_002, "keep the right leg during the left drag")
        let leftFrame = try await render(scene, photo, output: output, name: "leg-motion-left")
        let motionLeftPixels = try changedPixels(beforeMotion, leftFrame)
        let rightTarget = view.inwardTarget(rightHeld.chain, distance: 0.05, lateral: 0.041)
        let (rightAfter, motionRight) = try moveAnkle(stage, .rightLeg, from: rightHeld, toward: rightTarget, view: view)
        let leftHeld = try snapshot(stage, .leftLeg)
        let final = try OffscreenCheck.value(stage.subject, "capture both committed ankle poses")
        let finalLeftArm = try snapshot(stage, .leftArm), finalRightArm = try snapshot(stage, .rightArm)
        let steps = try OffscreenCheck.value(stage.springStepCount, "read the paused spring step count")
        try OffscreenCheck.require(chainShift(leftAfter.chain, leftHeld.chain) < 0.000_002 &&
                                   chainShift(leftArm.chain, finalLeftArm.chain) < 0.000_002 &&
                                   chainShift(rightArm.chain, finalRightArm.chain) < 0.000_002 &&
                                   keepsOtherEdits(original.edit, final.edit, allowing: leftLegKeys.union(rightLegKeys)) &&
                                   final.position == original.position && final.rotationDegrees == original.rotationDegrees &&
                                   final.lookTarget == original.lookTarget && scene.selection == id && scene.editorCamera == camera &&
                                   stage.motion?.time == time && scene.isPaused && steps == 0 && stage.springError == nil,
                                   "preserve the opposite leg, both arms, toes, gestures, expression, gaze, placement and held time")
        let finalFrame = try await render(scene, photo, output: output, name: "leg-motion-both")
        let motionRightPixels = try changedPixels(leftFrame, finalFrame)
        try OffscreenCheck.require(motionLeftPixels > 100 && motionRightPixels > 100, "both active leg drags change the real photograph")

        let heldKneeDrag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: leftHeld, camera: view.geometry, handle: .bend),
                                                    "start knee steering on the held motion after positioning both feet")
        let heldKnee = try OffscreenCheck.value(heldKneeDrag.solution(translation: [-28, 17], canvas: view.canvas),
                                                "solve the held-motion knee drag")
        let (leftGuided, motionKnee) = try apply(stage, .leftLeg, from: leftHeld, solution: heldKnee,
                                                 target: leftHeld.chain.endpoint.position)
        let rightAfterKnee = try snapshot(stage, .rightLeg)
        let savedSubject = try OffscreenCheck.value(stage.subject, "capture the held motion after knee steering")
        let armAfterKnee = try snapshot(stage, .leftArm)
        try OffscreenCheck.require(chainShift(leftArm.chain, armAfterKnee.chain) < 0.000_002 &&
                                   simd_distance(leftGuided.chain.bend.position, leftHeld.chain.bend.position) > 0.015 &&
                                   chainShift(rightAfter.chain, rightAfterKnee.chain) < 0.000_002 &&
                                   keepsOtherEdits(final.edit, savedSubject.edit, allowing: leftLegKeys) && stage.motion?.time == time,
                                   "adjust the bent knee without moving either foot or resetting hand poses on the held motion")
        let guidedMotionFrame = try await render(scene, photo, output: output, name: "leg-motion-knee")
        let motionKneePixels = try changedPixels(finalFrame, guidedMotionFrame)
        try OffscreenCheck.require(motionKneePixels > 100, "show an independent knee adjustment in the held motion photograph")

        let archive = output.appendingPathComponent("Twist-leg-poses.balloonbox.json")
        try scene.makeProjectDocument(photography: photo).write(to: archive)
        let reopened = SceneState()
        try await reopened.open(SceneDocument.read(from: archive))
        let reopenedLeft = try snapshot(reopened.vrm, .leftLeg)
        let reopenedRight = try snapshot(reopened.vrm, .rightLeg)
        let reopenedArm = try snapshot(reopened.vrm, .leftArm)
        let reopenedArmShift = chainShift(leftArm.chain, reopenedArm.chain)
        let reopenedShift = max(chainShift(leftGuided.chain, reopenedLeft.chain), chainShift(rightAfterKnee.chain, reopenedRight.chain))
        try OffscreenCheck.require(reopenedShift < 0.000_002 && reopenedArmShift < 0.000_002 &&
                                   rotationChange(leftGuided.chain.endpoint.rotation, reopenedLeft.chain.endpoint.rotation) < 0.01 &&
                                   rotationChange(rightAfterKnee.chain.endpoint.rotation, reopenedRight.chain.endpoint.rotation) < 0.01 &&
                                   reopened.vrm.subject?.edit == savedSubject.edit && reopened.vrm.motion?.time == time &&
                                   reopened.editorCamera == camera && reopened.isPaused,
                                   "restore the posed wrist and both ankle locations and orientations from the written project")

        let report = Report(modelSHA256: modelHash, motionSHA256: motionHash, motionTime: time, restingAnkle: ankle, restingKnee: knee,
                            kneeGuideMovementMillimetres: kneeMovement * 1000, minimumAndMaximumReachMillimetres: reach * 1000,
                            restingAnkleChangedPixels: anklePixels, restingKneeChangedPixels: kneePixels,
                            wristMovementMillimetres: wristMovement * 1000, wristChangedPixels: wristPixels,
                            reopenedWristChainShiftMillimetres: reopenedArmShift * 1000, motionLeft: motionLeft,
                            motionRight: motionRight, motionKnee: motionKnee, motionLeftChangedPixels: motionLeftPixels,
                            motionRightChangedPixels: motionRightPixels, motionKneeChangedPixels: motionKneePixels,
                            reopenedJointShiftMillimetres: reopenedShift * 1000, pausedSpringSteps: steps)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("vrm-leg-pose-check.json"), options: .atomic)
        print("Twist knee guide moved \(report.kneeGuideMovementMillimetres) mm; both held-motion ankles and foot orientations restored")
    }

    private static let leftLegKeys: Set<String> = ["leftUpperLeg", "leftLowerLeg", "leftFoot"]
    private static let rightLegKeys: Set<String> = ["rightUpperLeg", "rightLowerLeg", "rightFoot"]

    static func checkHistory(model: URL) async throws {
        let camera = WorkspaceCamera(focus: [0, 0.84, 0], yaw: 0, tilt: 0.035, distance: 3.25)
        let scene = try await makeScene(model: model, camera: camera)
        let stage = scene.vrm
        let photo = PhotoBackground()
        photo.presentVRM(camera: camera)
        scene.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "install history for the posed character")
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: nil, width: 576, height: 384)
        let canvas = geometry.dimensions

        func select(_ target: VRMLimbPose.Limb) throws {
            let previous = stage.selectedPoseLimb
            let count = history.rows.count
            scene.edit("选择摆姿部位") { stage.selectPoseLimb(target) }
            try OffscreenCheck.require(stage.selectedPoseLimb == target && history.rows.count == count + 1,
                                       "choose a new limb in one action")
            try history.undoNow()
            try OffscreenCheck.require(stage.selectedPoseLimb == previous, "undo restores the previous pose target")
            try history.redoNow()
            try OffscreenCheck.require(stage.selectedPoseLimb == target, "redo reselects the requested limb")
        }

        func move(_ limb: VRMLimbPose.Limb, _ handle: VRMLimbPose.Handle) throws {
            let initial = try snapshot(stage, limb)
            let solver = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: initial, camera: geometry, handle: handle),
                                                 "begin a draggable joint on the imported avatar")
            let root = try OffscreenCheck.value(VRMLimbPose.project(initial.chain.root.position, camera: geometry, canvas: canvas), "project root")
            let end = try OffscreenCheck.value(VRMLimbPose.project(initial.chain.endpoint.position, camera: geometry, canvas: canvas), "project endpoint")
            let shift = handle == .bend ? SIMD2<Double>(23, -9) : 0.2 * (root - end) + SIMD2<Double>(2, -1)
            let before = try scene.makeProjectDocument(photography: photo)
            let count = history.rows.count
            func begin() throws -> VRMLimbPoseAction {
                try OffscreenCheck.value(VRMLimbPoseAction(scene: scene, snapshot: initial, handle: handle), "acquire a gesture transaction")
            }
            let final = try OffscreenCheck.value(solver.solution(translation: shift, canvas: canvas), "solve the release position")
            if handle == .endpoint && limb == .leftArm {
                let lostFocus = try begin()
                lostFocus.cancel()
                try OffscreenCheck.require(!lostFocus.commit(final), "ignore release after the window lost focus")
                let invalid = try begin()
                let unusable = solver.solution(translation: [.nan, 0], canvas: canvas)
                try OffscreenCheck.require(unusable == nil, "the invalid pointer sample cannot produce joint rotations")
                invalid.cancel()
                let afterCancel = try scene.makeProjectDocument(photography: photo)
                try OffscreenCheck.require(afterCancel == before && history.rows.count == count,
                                           "cancelled and unsolved drags preserve the entire checkpoint and history")
            }
            let action = try begin()
            for fraction in [0.25, 0.5, 0.75] {
                _ = try OffscreenCheck.value(solver.solution(translation: fraction * shift, canvas: canvas), "preview this drag sample")
            }
            try OffscreenCheck.require(history.rows.count == count && action.commit(final), "release commits the solved pose")
            let moved = try snapshot(stage, limb)
            let actualJoint = handle == .bend ? moved.chain.bend.position : moved.chain.endpoint.position
            let initialJoint = handle == .bend ? initial.chain.bend.position : initial.chain.endpoint.position
            let target = handle == .bend ? final.bend : final.endpoint
            let after = try scene.makeProjectDocument(photography: photo)
            try OffscreenCheck.require(history.rows.count == count + 1 && after.avatar?.angles != before.avatar?.angles &&
                                       simd_distance(actualJoint, initialJoint) > 0.001 && simd_distance(actualJoint, target) < 0.003,
                                       "one completed drag moves the actual joint and records one history row")
            try history.undoNow()
            let undone = try scene.makeProjectDocument(photography: photo)
            try OffscreenCheck.require(undone == before && stage.selectedPoseLimb == limb, "undo restores the exact pre-drag scene and selected target")
            try history.redoNow()
            let redone = try scene.makeProjectDocument(photography: photo)
            try OffscreenCheck.require(redone == after && stage.selectedPoseLimb == limb, "redo restores the exact scene and pose")
        }

        try select(.leftArm)
        try move(.leftArm, .endpoint)
        try select(.leftLeg)
        try move(.leftLeg, .endpoint)
        try move(.leftLeg, .bend)
        print("History passed real wrist, ankle and knee drags, target selection, cancelled and invalid input, undo and redo.")
    }

    private static func makeScene(model: URL, camera: WorkspaceCamera) async throws -> SceneState {
        let scene = SceneState()
        scene.isPaused = true
        try await scene.importVRM(from: model)
        let subject = try OffscreenCheck.value(scene.vrm.subject, "import Twist through the scene")
        scene.setPosition([0.03, subject.avatar.size.y / 2, 0], for: subject.id)
        scene.setRotation([0, -7, 0], for: subject.id)
        scene.setViewCamera(camera)
        scene.vrm.setAngle(9, axis: 2, bone: "leftToes")
        scene.vrm.setAngle(-6, axis: 2, bone: "rightToes")
        let angles = scene.vrm.subject?.edit.angles
        try OffscreenCheck.require(angles?["leftToes"] != nil && angles?["rightToes"] != nil, "seed both toe channels on Twist")
        return scene
    }

    private static func checkBoundaries(_ snapshot: VRMLimbPose.Snapshot, view: View) throws -> SIMD2<Float> {
        let chain = snapshot.chain
        let segments = lengths(chain)
        let drag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: snapshot, camera: view.geometry, handle: .endpoint),
                                            "begin an ankle drag for boundary checks")
        let still = try OffscreenCheck.value(drag.solution(translation: .zero, canvas: view.canvas), "solve a stationary ankle drag")
        try OffscreenCheck.require(still.endpoint == chain.endpoint.position && still.bend == chain.bend.position &&
                                   drag.solution(translation: [Double.nan, 0], canvas: view.canvas) == nil &&
                                   drag.solution(translation: [8, 8], canvas: .zero) == nil,
                                   "a stationary drag preserves joints and invalid screen input is rejected")
        let far = try OffscreenCheck.value(drag.solution(translation: [0, view.canvas.y], canvas: view.canvas), "find the far clamp")
        let span = chain.endpoint.position - chain.root.position
        let camera = WorkspaceCamera(focus: (chain.endpoint.position + chain.root.position) / 2,
                                     yaw: atan2(span.z, -span.x), tilt: 0, distance: 2.8)
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: nil, width: 576, height: 384)
        let canvas = geometry.dimensions
        let nearDrag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: snapshot, camera: geometry, handle: .endpoint),
                                                "put the hip and ankle in the same drag plane")
        let hipPoint = try OffscreenCheck.value(VRMLimbPose.project(chain.root.position, camera: geometry, canvas: canvas), "project the hip")
        let anklePoint = try OffscreenCheck.value(VRMLimbPose.project(chain.endpoint.position, camera: geometry, canvas: canvas), "project the ankle")
        let near = try OffscreenCheck.value(nearDrag.solution(translation: hipPoint - anklePoint, canvas: canvas), "find the near clamp")
        let result = SIMD2(simd_distance(chain.root.position, near.endpoint), simd_distance(chain.root.position, far.endpoint))
        try OffscreenCheck.require(near.isClamped && far.isClamped &&
                                   simd_distance(result, SIMD2(abs(segments.x - segments.y), segments.x + segments.y)) < 0.000_5,
                                   "project actual ankle drags to both geometric reach limits")
        return result
    }

    private static func moveAnkle(_ stage: VRMPhotoStage, _ limb: VRMLimbPose.Limb, from initial: VRMLimbPose.Snapshot,
                                  toward target: SIMD3<Float>, view: View) throws -> (VRMLimbPose.Snapshot, Applied) {
        let drag = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: initial, camera: view.geometry, handle: .endpoint), "start an ankle drag")
        let shift = try view.translation(from: initial.chain.endpoint.position, to: target)
        let solution = try OffscreenCheck.value(drag.solution(translation: shift, canvas: view.canvas), "solve the ankle drag")
        try OffscreenCheck.require(!solution.isClamped, "choose a reachable ankle target")
        return try apply(stage, limb, from: initial, solution: solution, target: target)
    }

    private static func apply(_ stage: VRMPhotoStage, _ limb: VRMLimbPose.Limb, from initial: VRMLimbPose.Snapshot,
                              solution: VRMLimbPose.Solution, target: SIMD3<Float>) throws -> (VRMLimbPose.Snapshot, Applied) {
        try OffscreenCheck.require(stage.applyLimbPose(initial, solution: solution), "commit the solved leg pose")
        let after = try snapshot(stage, limb)
        let ankleError = simd_distance(after.chain.endpoint.position, target)
        let kneeError = simd_distance(after.chain.bend.position, solution.bend)
        let footAngle = rotationChange(initial.chain.endpoint.rotation, after.chain.endpoint.rotation)
        try OffscreenCheck.require(ankleError < 0.003 && kneeError < 0.003 && footAngle < 0.2 &&
                                   simd_distance(initial.chain.root.position, after.chain.root.position) < 0.000_002 &&
                                   simd_distance(lengths(initial.chain), lengths(after.chain)) < 0.000_02,
                                   "keep the hip, both lengths and world foot orientation while moving the leg")
        return (after, Applied(ankleErrorMillimetres: ankleError * 1000, kneeErrorMillimetres: kneeError * 1000,
                               footRotationChangeDegrees: footAngle))
    }

    private static func snapshot(_ stage: VRMPhotoStage, _ limb: VRMLimbPose.Limb) throws -> VRMLimbPose.Snapshot {
        try OffscreenCheck.value(stage.limbPoseSnapshot(limb), "read the actual \(limb) joint chain")
    }

    private static func lengths(_ chain: VRMLimbPose.Chain) -> SIMD2<Float> {
        [simd_distance(chain.root.position, chain.bend.position), simd_distance(chain.bend.position, chain.endpoint.position)]
    }

    private static func chainShift(_ first: VRMLimbPose.Chain, _ second: VRMLimbPose.Chain) -> Float {
        max(simd_distance(first.root.position, second.root.position), simd_distance(first.bend.position, second.bend.position),
            simd_distance(first.endpoint.position, second.endpoint.position))
    }

    private static func rotationChange(_ before: simd_quatf, _ after: simd_quatf) -> Float {
        let delta = before.inverse * after
        return 2 * atan2(simd_length(delta.imag), abs(delta.real)) * (180 / .pi)
    }

    private static func keepsOtherEdits(_ before: VRMAvatar.Edit, _ after: VRMAvatar.Edit, allowing keys: Set<String>) -> Bool {
        before.expressions == after.expressions &&
            before.angles.filter { !keys.contains($0.key) } == after.angles.filter { !keys.contains($0.key) }
    }

    private static func render(_ scene: SceneState, _ photo: PhotoBackground, output: URL, name: String) async throws -> PhotoBackground.Frame {
        let frame = try await photo.render(objects: [], longestEdge: 576, mode: photo.renderMode,
                                           vrm: scene.vrm.subject, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the full posed Twist")
        try PhotoExportSnapshot(frame: frame).writePNG(to: output.appendingPathComponent("\(name).png"))
        return frame
    }

    private static func changedPixels(_ first: PhotoBackground.Frame, _ second: PhotoBackground.Frame) throws -> Int {
        let before = try RGBAImage(first.image), after = try RGBAImage(second.image)
        try OffscreenCheck.require(before.width == after.width && before.height == after.height, "hold the photograph dimensions")
        return (0..<(before.width * before.height)).count { before[$0] != after[$0] }
    }
}
