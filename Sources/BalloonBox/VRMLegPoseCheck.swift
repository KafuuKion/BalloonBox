#if BALLOONBOX_OFFSCREEN
import Foundation
import simd

@MainActor
enum VRMLegPoseCheck {
    // Works with any humanoid VRM that has arm, leg and toe bones.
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
        let subject = try OffscreenCheck.value(scene.vrm.subject, "import the VRM through the scene")
        scene.setPosition([0.03, subject.avatar.size.y / 2, 0], for: subject.id)
        scene.setRotation([0, -7, 0], for: subject.id)
        scene.setViewCamera(camera)
        scene.vrm.setAngle(9, axis: 2, bone: "leftToes")
        scene.vrm.setAngle(-6, axis: 2, bone: "rightToes")
        let angles = scene.vrm.subject?.edit.angles
        try OffscreenCheck.require(angles?["leftToes"] != nil && angles?["rightToes"] != nil, "seed both toe channels on the VRM")
        return scene
    }

    private static func snapshot(_ stage: VRMPhotoStage, _ limb: VRMLimbPose.Limb) throws -> VRMLimbPose.Snapshot {
        try OffscreenCheck.value(stage.limbPoseSnapshot(limb), "read the actual \(limb) joint chain")
    }
}
#endif
