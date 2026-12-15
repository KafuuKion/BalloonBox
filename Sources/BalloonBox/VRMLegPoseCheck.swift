#if BALLOONBOX_OFFSCREEN
import AppKit
import Foundation
import SwiftUI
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

    /// BX-40: playback is transport, not an edit. Undo, redo and history jumps keep each person's motion time
    /// and playing state unless the crossed rows changed that person's motion: a new clip, a scrub, or the
    /// person leaving and returning. Two people share one humanoid VRM; the clips are written here.
    static func checkMotionHistory(model: URL) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BalloonBox-MotionHistory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let swing = folder.appendingPathComponent("swing.vrma"), wave = folder.appendingPathComponent("wave.vrma")
        try writeArmMotion(to: swing, duration: 2, degrees: 50)
        try writeArmMotion(to: wave, duration: 3, degrees: -35)

        let scene = SceneState()
        scene.isPaused = true
        try await scene.importVRM(from: model)
        try await scene.importVRM(from: model)
        let stage = scene.vrm
        let ids = stage.characterIDs
        try OffscreenCheck.require(ids.count == 2, "place two people from the same VRM")
        let (a, b) = (ids[0], ids[1])
        try await stage.loadMotion(from: swing, for: a)
        try await stage.loadMotion(from: swing, for: b)
        let prop = scene.add(.sphere)
        let photo = PhotoBackground()
        photo.presentVRM(camera: scene.editorCamera)
        scene.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "install history for two people with motions")

        func time(_ id: UUID) -> Double { stage.motion(for: id)?.time ?? -1 }
        func duration(_ id: UUID) -> Double { stage.motion(for: id)?.duration ?? -1 }
        func playing(_ id: UUID) -> Bool { stage.isPlayingMotion(for: id) }
        func run(_ seconds: Double) {
            for _ in 0..<Int((seconds * 60).rounded()) {
                scene.advanceMotionPlayback(by: 1.0 / 60)
                scene.advance(by: 1.0 / 60)
            }
        }
        func moveProp(_ x: Float) { scene.edit("移动球体") { scene.setPosition([x, 0.36, 0], for: prop) } }
        func propX() -> Float? { scene.objects.first { $0.id == prop }?.position.x }
        // The displayed body: every posed vertex the viewport and photography draw.
        func pose(_ id: UUID) throws -> [SIMD3<Float>] {
            let subject = try OffscreenCheck.value(stage.subject(withID: id), "read the posed person")
            return try subject.photoObjects().flatMap { part in
                part.mesh.positions.map { part.position + part.orientation.act($0 * part.size) }
            }
        }
        func gap(_ first: [SIMD3<Float>], _ second: [SIMD3<Float>]) -> Float {
            first.count == second.count ? zip(first, second).map { simd_distance($0, $1) }.max() ?? 0 : .infinity
        }

        // One person plays, the other pauses mid-way; undo and redo a prop material and the other person's move.
        stage.setMotionPlaying(true, for: a)
        stage.setMotionPlaying(true, for: b)
        run(0.5)
        let bStart = try OffscreenCheck.value(stage.subject(withID: b)?.position, "read the second person's place")
        scene.edit("移动人物") { scene.setPosition(bStart + [0, 0, 0.3], for: b) }
        run(0.25)
        let boundaryPose = try pose(a)
        let glass = PhotoObjectMaterial.custom(PhotoMaterialChoice.startingParameters(for: .sphere, current: nil))
        scene.edit("选中物体的摄影材质") { photo.setPhotoMaterial(glass, for: prop) }
        run(0.4)
        stage.setMotionPlaying(false, for: b)
        let bPaused = time(b)
        run(0.1)
        var aTime = time(a)
        let aPose = try pose(a)
        try history.undoNow()
        let aGap = gap(try pose(a), aPose)
        try OffscreenCheck.require(photo.photoMaterials[prop] == nil, "undo removes the prop material")
        try OffscreenCheck.require(time(a) == aTime && playing(a) && aGap < 1e-4 && gap(boundaryPose, aPose) > 0.01,
                                   "undoing a material edit keeps the playing motion's time, frame and playback")
        try OffscreenCheck.require(time(b) == bPaused && !playing(b), "the person paused mid-way keeps that time, paused")
        run(0.2)
        try OffscreenCheck.require(time(a) > aTime && time(b) == bPaused, "after undo the playing motion goes on")
        aTime = time(a)
        try history.undoNow()
        try OffscreenCheck.require(stage.subject(withID: b)?.position == bStart && time(b) == bPaused && !playing(b) &&
                                   time(a) == aTime && playing(a), "undoing the other person's move keeps both motion times")
        try history.redoNow()
        try history.redoNow()
        try OffscreenCheck.require(stage.subject(withID: b)?.position == bStart + [0, 0, 0.3] && photo.photoMaterials[prop] == glass &&
                                   time(a) == aTime && playing(a) && time(b) == bPaused,
                                   "redo reapplies both edits and keeps both motion times")

        // The rate is restored; the time and playback are not.
        scene.setVRMMotionSpeed(2, for: a)
        run(0.3)
        aTime = time(a)
        try history.undoNow()
        try OffscreenCheck.require(stage.motionIgnoringTime(for: a)?.speed == 1 && time(a) == aTime && playing(a),
                                   "undoing the rate restores 1x and keeps the time and playback")

        // Running physics is a recorded edit. Undo under it returns the springs to the boundary; the motion plays on.
        scene.togglePhysicsPaused()
        try OffscreenCheck.require(!scene.isPaused, "continue physics as one action")
        run(0.3)
        let steps = stage.springStepCounts[a]
        moveProp(-1.2)
        run(0.3)
        aTime = time(a)
        try history.undoNow()
        try OffscreenCheck.require(!scene.isPaused && propX() == -0.82 && time(a) == aTime && playing(a),
                                   "undo while physics runs keeps the motion time and playback")
        if let steps {
            try OffscreenCheck.require(stage.springStepCounts[a] == steps, "the springs return to the restored physics")
        }
        run(0.2)
        aTime = time(a)
        try history.undoNow()
        try OffscreenCheck.require(scene.isPaused && time(a) == aTime && playing(a),
                                   "undoing continue physics pauses physics, not the motion")
        run(0.2)
        try OffscreenCheck.require(time(a) > aTime, "the motion plays under the global pause")

        // A save while playing holds that frame. Undoing the only edit since returns to it, so nothing is unsaved.
        let saved = try scene.makeProjectDocument(photography: photo)
        scene.rememberSavedPlayback(of: saved)
        run(0.3)
        let playedOn = try scene.makeProjectDocument(photography: photo, holdingPlayback: true)
        moveProp(-1.6)
        let edited = try scene.makeProjectDocument(photography: photo, holdingPlayback: true)
        run(0.2)
        try history.undoNow()
        let undone = try scene.makeProjectDocument(photography: photo, holdingPlayback: true)
        try OffscreenCheck.require(playedOn == saved && edited != saved && undone == saved && playing(a),
                                   "a playing motion is not a change, and undoing the only edit since the save is unchanged")

        // A scrub sets the time. A jump across unrelated rows keeps playback. A jump across the scrub lands on the
        // chosen row's recorded time, paused; undoing the scrub itself restores the time it started from, paused.
        moveProp(-1.1)
        let rowEnd = time(a)
        let beforeScrubRow = history.cursor
        run(0.1)
        let beforeScrub = time(a)
        stage.holdMotionPlayback(true, for: a)
        scene.edit("调整动作时点") { stage.setMotionTime(1.5, for: a) }
        stage.holdMotionPlayback(false, for: a)
        run(0.2)
        moveProp(-1.3)
        run(0.1)
        moveProp(-1.4)
        let afterMovesTime = time(a)
        run(0.2)
        aTime = time(a)
        try await history.jump(to: beforeScrubRow + 1)
        try OffscreenCheck.require(propX() == -1.1 && time(a) == aTime && playing(a),
                                   "a jump back across two prop moves keeps the playing motion")
        try await history.jump(to: beforeScrubRow + 3)
        try OffscreenCheck.require(propX() == -1.4 && time(a) == aTime && playing(a),
                                   "a jump forward across the same moves keeps it too")
        try await history.jump(to: beforeScrubRow)
        try OffscreenCheck.require(time(a) == rowEnd && !playing(a), "a jump back across the scrub restores the row's recorded time, paused")
        try await history.jump(to: beforeScrubRow + 3)
        try OffscreenCheck.require(time(a) == afterMovesTime && !playing(a),
                                   "a jump forward across the scrub restores the recorded time, paused")
        stage.setMotionPlaying(true, for: a)
        run(0.2)
        try history.undoNow()
        try history.undoNow()
        try OffscreenCheck.require(propX() == -1.1 && playing(a), "undoing both moves keeps the motion playing")
        try history.undoNow()
        try OffscreenCheck.require(time(a) == beforeScrub && !playing(a), "undoing the scrub restores the time it started from, paused")

        // A person who leaves and returns comes back at the recorded time, paused; the other person is untouched.
        stage.setMotionPlaying(true, for: a)
        stage.setMotionPlaying(true, for: b)
        run(0.3)
        let atRemoval = time(a)
        try OffscreenCheck.require(history.removeSceneObjects([a]) && !stage.contains(a), "remove the playing person")
        run(0.2)
        var bTime = time(b)
        try history.undoNow()
        try OffscreenCheck.require(stage.contains(a) && time(a) == atRemoval && !playing(a) && time(b) == bTime && playing(b),
                                   "undoing the removal restores the person at the recorded time, paused")
        try history.redoNow()
        try OffscreenCheck.require(!stage.contains(a) && playing(b), "redo removes the person again")
        try history.undoNow()
        try OffscreenCheck.require(time(a) == atRemoval && !playing(a), "the second undo restores the same recorded time")
        stage.setMotionPlaying(false, for: b)

        // A new clip replaces the motion; undo brings back the old clip at the time it was replaced, paused.
        stage.setMotionPlaying(true, for: a)
        run(0.3)
        let atImport = time(a)
        try await scene.asyncEdit("导入人物动作") { try await stage.loadMotion(from: wave, for: a) }
        try OffscreenCheck.require(duration(a) == 3 && time(a) == 0 && !playing(a), "a new clip opens paused at its start")
        stage.setMotionPlaying(true, for: a)
        run(0.4)
        bTime = time(b)
        try history.undoNow()
        try OffscreenCheck.require(duration(a) == 2 && time(a) == atImport && !playing(a) && time(b) == bTime,
                                   "undoing the clip import restores the old clip at its recorded time, paused")
        try history.redoNow()
        try OffscreenCheck.require(duration(a) == 3 && time(a) == 0 && !playing(a), "redo restores the new clip at its recorded start")
        let springs = steps.map { "springs returned to step \($0)" } ?? "this model has no springs"
        print("Motion history kept playback across undo, redo and jumps over unrelated edits for one of two people, under running (\(springs)) and paused physics, and restored it across a scrub, a new clip and a removal.")
    }

    /// BX-46 (BB-D41): a person's uniform scale. One history row, the 1%–10000% clamp, undo and redo, save and reopen,
    /// and two people from the same VRM at the same place — one at 100%, one at 200% — whose look-at, limb chain,
    /// spring tail, surface anchor, running springs and photo meshes match after scaling the first about its centre.
    static func checkResize(model: URL) async throws {
        let scene = SceneState()
        scene.isPaused = true
        try await scene.importVRM(from: model)
        try await scene.importVRM(from: model)
        let stage = scene.vrm
        let ids = stage.characterIDs
        try OffscreenCheck.require(ids.count == 2, "place two people from the same VRM")
        let (a, b) = (ids[0], ids[1])
        let size = try OffscreenCheck.value(stage.subject(withID: a)?.avatar.size, "read the VRM size")
        let centre: SIMD3<Float> = [0.1, size.y / 2, -0.2]
        for id in ids {
            scene.setPosition(centre, for: id)
            scene.setRotation([0, -12, 0], for: id)
        }
        let photo = PhotoBackground()
        photo.presentVRM(camera: scene.editorCamera)
        scene.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "install history for resizing a person")
        func scale(_ id: UUID) -> Float? { stage.subjectIgnoringPose(withID: id)?.scale }

        // History, clamp, undo and redo.
        let name = try OffscreenCheck.value(scene.workspaceObject(b)?.name, "name the person")
        let rows = history.rows.count
        let person = try OffscreenCheck.value(scene.workspaceObject(b), "read the person as an object")
        try OffscreenCheck.require(scene.canResize(b) && scene.resizing(of: person) == .uniform(scale: 1),
                                   "a person offers the uniform scale field")
        scene.editScale(2, for: b)
        try OffscreenCheck.require(scale(b) == 2 && history.rows.count == rows + 1 &&
                                   history.rows[history.cursor - 1].title == "调整\(name)尺寸" &&
                                   scene.workspaceObject(b)?.size == size * 2,
                                   "one committed scale is one history row and doubles the shown size")
        scene.editScale(1000, for: b)
        try OffscreenCheck.require(scale(b) == 100, "the scale is clamped to 10000%")
        scene.editScale(0, for: b)
        try OffscreenCheck.require(scale(b) == 0.01, "the scale is clamped to 1%")
        try history.undoNow()
        try history.undoNow()
        try OffscreenCheck.require(scale(b) == 2, "undo returns through the clamped edits")
        try history.undoNow()
        try OffscreenCheck.require(scale(b) == 1 && scene.workspaceObject(b)?.size == size, "undo returns the person to its original size")
        try history.redoNow()
        try OffscreenCheck.require(scale(b) == 2, "redo restores 200%")

        // A look target the second person sees from the same relative place.
        let look = centre + SIMD3<Float>(0.4, 0.3, 1.5)
        stage.selectSubject(a)
        stage.setLookTarget(look)
        stage.selectSubject(b)
        stage.setLookTarget(centre + 2 * (look - centre))
        func scaled(_ point: SIMD3<Float>) -> SIMD3<Float> { centre + 2 * (point - centre) }
        func vertices(_ id: UUID) throws -> [SIMD3<Float>] {
            let subject = try OffscreenCheck.value(stage.subject(withID: id), "read the posed person")
            return try subject.photoObjects().flatMap { part in
                part.mesh.positions.map { part.position + part.orientation.act($0 * part.size) }
            }
        }
        func meshGap() throws -> Float {
            let first = try vertices(a), second = try vertices(b)
            guard first.count == second.count else { return .infinity }
            return zip(first, second).map { simd_distance(scaled($0), $1) }.max() ?? .infinity
        }
        let tolerance: Float = 2e-4
        var gap = try meshGap()
        try OffscreenCheck.require(gap < tolerance, "the 200% look-at pose is the 100% pose scaled about the centre (\(gap) m)")
        let first = try vertices(a), second = try vertices(b)
        func extent(_ points: [SIMD3<Float>]) -> SIMD3<Float> {
            points.reduce(SIMD3(repeating: -.infinity), simd_max) - points.reduce(SIMD3(repeating: .infinity), simd_min)
        }
        try OffscreenCheck.require(simd_length(extent(second) - 2 * extent(first)) < tolerance, "the photo mesh bounds double")

        for limb in [VRMLimbPose.Limb.leftArm, .rightLeg] {
            stage.selectSubject(a)
            let small = try snapshot(stage, limb).chain
            stage.selectSubject(b)
            let large = try snapshot(stage, limb).chain
            for (one, two) in [(small.root, large.root), (small.bend, large.bend), (small.endpoint, large.endpoint)] {
                try OffscreenCheck.require(simd_distance(scaled(one.position), two.position) < tolerance,
                                           "the \(limb) limb handles sit on the scaled joints")
            }
        }

        // A hair surface pinned by an anchor, and its spring tail handle.
        let subject = try OffscreenCheck.value(stage.subject(withID: a), "read the first person")
        var surface: VRMAvatar.SurfaceAnchor.SurfacePoint?
        search: for (part, object) in try subject.photoObjects().enumerated() {
            for triangle in 0..<(object.mesh.indices.count / 3) {
                if let found = subject.avatar.anchorSurface(part: part, triangle: triangle, barycentric: [1, 1, 1] / 3) {
                    surface = found
                    break search
                }
            }
        }
        var springs = "no spring surface"
        if let surface, stage.hasSpringPlayback(for: a) {
            let node = try OffscreenCheck.value(subject.avatar.springAnchorBinding(surface)?.node, "bind the hair surface")
            let small = try OffscreenCheck.value(stage.displayedSpringSegment(for: node, actor: a), "spring segment at 100%")
            let large = try OffscreenCheck.value(stage.displayedSpringSegment(for: node, actor: b), "spring segment at 200%")
            try OffscreenCheck.require(simd_distance(scaled(small.tail), large.tail) < tolerance &&
                                       simd_distance(scaled(small.head), large.head) < tolerance,
                                       "the spring tail handle sits on the scaled spring")
            for id in ids {
                scene.selection = id
                try scene.placeVRMSurfaceAnchor(at: surface, for: id)
            }
            let anchors = (stage.anchors(for: a), stage.anchors(for: b))
            try OffscreenCheck.require(anchors.0.count == 1 && anchors.1.count == 1 &&
                                       simd_distance(anchors.0[0].targetInModel, anchors.1[0].targetInModel) < 1e-4,
                                       "an anchor placed on the scaled person keeps its target in person units")
            for id in ids {
                let anchor = stage.anchors(for: id)[0]
                try scene.editVRMAnchors([.init(id: anchor.id, attachment: anchor.attachment,
                                                targetInModel: anchors.0[0].targetInModel + [0.03, -0.02, 0.02],
                                                isEnabled: true)], for: id, action: "移动人物锚点")
            }
            gap = try meshGap()
            try OffscreenCheck.require(gap < tolerance, "the moved anchor pins the same scaled hair (\(gap) m)")

            // Running springs: turn both people, then step physics for half a second.
            for id in ids { scene.setRotation([0, 20, 0], for: id) }
            scene.isPaused = false
            for _ in 0..<60 { scene.advance(by: 1 / 120) }
            scene.isPaused = true
            let steps = stage.springStepCounts
            gap = try meshGap()
            try OffscreenCheck.require(steps[a] != nil && steps[a] == steps[b] && (steps[a] ?? 0) > 0 && gap < tolerance,
                                       "running springs match the scaled original (\(gap) m)")
            springs = "springs and anchor after \(steps[a] ?? 0) steps"
        }

        // Save and reopen.
        let saved = try scene.makeProjectDocument(photography: photo)
        try OffscreenCheck.require(saved.avatars.first { $0.id == b }?.scale == 2 && saved.avatars.first { $0.id == a }?.scale == nil,
                                   "the document records only the scaled person's scale")
        let reopened = SceneState()
        try await reopened.open(JSONDecoder().decode(SceneDocument.self, from: JSONEncoder().encode(saved)))
        try OffscreenCheck.require(reopened.vrm.subjectIgnoringPose(withID: b)?.scale == 2 &&
                                   reopened.workspaceObject(b)?.size == size * 2 && reopened.workspaceObject(a)?.size == size,
                                   "reopen restores both people at their sizes")
        print("Person resize passed: one row, 1%–10000% clamp, undo and redo, reopen, look-at, limb chains, \(springs) and photo meshes at 200% match 100% scaled (≤ \(tolerance) m).")
    }

    /// BX-30: what one viewport drag event costs the main thread in the real workspace (hidden window, physics paused):
    /// a box against this person, each by its move arrow and its rotation ring, then a hair anchor by its marker, a paused
    /// hair tail by its handle and the local force arrow by its end; 240 events about 60 Hz apart. Prints the per-event
    /// medians, which depend on load. Asserts only what load cannot change: each drag moves what it grabs and is one
    /// history row that undo and redo restore (the arrow only previews a direction, applied as one row), Esc leaves no
    /// row, the inspector's fields follow a move or turn, and SwiftUI updates the viewport only for the press, changed
    /// penetration outlines and a force draft starting.
    static func checkWorkspaceDrag(model: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let host = NSHostingController(rootView: BalloonWorkspaceView(documentOpenEvents: WorkspaceDocumentOpenEvents())
            .frame(minWidth: 850, minHeight: 560))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        WorkspaceWindowDragArea.configure(window)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1200, height: 780))
        defer { window.close() }
        func settle(_ seconds: Double = 0.4) async throws {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                host.view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        var found: WorkspaceARView?
        for _ in 0..<100 where found?.offscreenSceneState == nil {
            try await settle(0.05)
            found = window.contentView.flatMap(OnscreenFrameRate.findViewport)
        }
        let viewport = try OffscreenCheck.value(found, "the workspace viewport in a hidden window")
        let scene = try OffscreenCheck.value(viewport.offscreenSceneState, "the workspace scene")
        let history = try OffscreenCheck.value(scene.sceneHistory, "the workspace action history")
        try OffscreenCheck.require(!window.isVisible, "the workspace window stays hidden")
        scene.isPaused = true
        // The opening scene's balloon, a box and the person, side by side in front of the camera.
        let box = try OffscreenCheck.value(scene.edit("添加盒子") { scene.add(.box) }, "add a box")
        try await scene.importVRM(from: model)
        let person = try OffscreenCheck.value(scene.vrm.activeID, "place the person")
        let height = try OffscreenCheck.value(scene.vrm.subject(withID: person)?.avatar.size.y, "read the person's height")
        scene.edit("摆放") {
            scene.setPosition([-0.7, 0.3, 0.2], for: box)
            scene.setPosition([0.5, height / 2, 0], for: person)
        }
        scene.setViewCamera(WorkspaceCamera(focus: [0, 0.7, 0], yaw: 0, tilt: 0.1, distance: 4.2))
        try await settle(1)
        try OffscreenCheck.require(viewport.offscreenAvatarPoseID != nil, "the viewport shows the person")

        func pointer(_ type: NSEvent.EventType, at point: CGPoint) throws {
            let event = try OffscreenCheck.value(NSEvent.mouseEvent(with: type, location: viewport.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1), "create a pointer event")
            switch type {
            case .leftMouseDown: viewport.mouseDown(with: event)
            case .leftMouseDragged: viewport.mouseDragged(with: event)
            default: viewport.mouseUp(with: event)
            }
        }
        func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
        func summary(_ costs: [Double]) -> String {
            let sorted = costs.sorted()
            func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int(q * Double(sorted.count)))] }
            return String(format: "median %.2f ms, p90 %.2f ms, max %.2f ms", at(0.5), at(0.9), sorted.last ?? 0)
        }
        let events = 240

        // The main thread with nothing to do, over the same ticks.
        var idle: [Double] = []
        for _ in 0..<events {
            let start = cpu()
            try await Task.sleep(for: .milliseconds(16))
            idle.append(cpu() - start)
        }
        print("Workspace drag cost (hidden window, physics paused, \(events) events): idle tick \(summary(idle))")

        /// Presses at `start`, drags in a swaying line that ends `amplitude` to the right, and releases. SwiftUI may
        /// update the viewport once for the press, once for each change of the orange penetration outlines, which
        /// the viewport takes from SwiftUI, and `allowing` more for what the drag starts once; any more means the drag
        /// reaches the viewport through SwiftUI.
        func run(_ name: String, from start: CGPoint, amplitude: CGFloat, allowing extra: Int = 0) async throws -> Int {
            let updates = viewport.offscreenUpdateCount
            let texts = LiveCoordinateTextField.shownTextChanges
            var outlines = scene.penetrationHighlightIDs
            var outlineChanges = 0
            try pointer(.leftMouseDown, at: start)
            var costs: [Double] = []
            var point = start
            for index in 1...events {
                let t = Double(index) / 60
                point = CGPoint(x: start.x + amplitude * (sin(2 * .pi * t / 2) + t / 6),
                                y: start.y + amplitude / 4 * sin(2 * .pi * t / 3))
                let begin = cpu()
                try pointer(.leftMouseDragged, at: point)
                try await Task.sleep(for: .milliseconds(16))
                costs.append(cpu() - begin)
                if scene.penetrationHighlightIDs != outlines {
                    outlines = scene.penetrationHighlightIDs
                    outlineChanges += 1
                }
            }
            let dragUpdates = viewport.offscreenUpdateCount - updates
            try pointer(.leftMouseUp, at: point)
            try await settle(0.2)
            let fieldChanges = LiveCoordinateTextField.shownTextChanges - texts
            print("  \(name): \(summary(costs)); SwiftUI viewport updates during the drag \(dragUpdates) " +
                  "(penetration outline changes \(outlineChanges)), inspector field changes \(fieldChanges)")
            try OffscreenCheck.require(dragUpdates <= 1 + outlineChanges + extra,
                                       "SwiftUI leaves the viewport alone while the \(name) moves (\(dragUpdates) updates)")
            return fieldChanges
        }

        func drag(_ id: UUID, _ name: String, rotation: Bool) async throws {
            scene.edit("选择对象") { scene.selection = id }
            scene.chooseTransformTool(rotation ? .rotate : .move)
            try await settle()
            let start = try OffscreenCheck.value(viewport.offscreenHandlePoint(rotation: rotation), "find the \(name) handle")
            let before = try OffscreenCheck.value(scene.workspaceObject(id), "read the \(name)")
            let rows = history.rows.count
            let fieldChanges = try await run("\(name) \(rotation ? "rotation ring" : "move arrow")", from: start, amplitude: 60)
            let after = try OffscreenCheck.value(scene.workspaceObject(id), "read the dragged \(name)")
            let moved = simd_distance(after.position, before.position) > 0.01 ||
                abs(simd_dot(after.orientation.vector, before.orientation.vector)) < 0.9999
            try OffscreenCheck.require(moved && history.rows.count == rows + 1,
                                       "the \(name) drag moves it in one history row")
            try OffscreenCheck.require(fieldChanges > 0, "the inspector follows the \(name) drag live")
            try history.undoNow()
            try OffscreenCheck.require(scene.workspaceObject(id)?.position == before.position &&
                                       scene.workspaceObject(id)?.orientation.vector == before.orientation.vector,
                                       "undo restores the \(name) before the drag")
            try history.redoNow()
            try OffscreenCheck.require(scene.workspaceObject(id)?.position == after.position, "redo restores the dragged \(name)")
        }
        for rotation in [false, true] {
            try await drag(box, "box", rotation: rotation)
            try await drag(person, "person", rotation: rotation)
        }

        // A hair anchor on the person, dragged by its marker: the first sampled spring surface whose marker a press grabs.
        scene.edit("选择对象") { scene.selection = person }
        scene.chooseTransformTool(.move)
        try await settle()
        let subject = try OffscreenCheck.value(scene.vrm.subject(withID: person), "read the person")
        var grab: (anchor: UUID, point: CGPoint)?
        var attempts = 0
        search: for (part, object) in try subject.photoObjects().enumerated() {
            let triangles = object.mesh.indices.count / 3
            for triangle in stride(from: 0, to: triangles, by: max(1, triangles / 40)) {
                guard let surface = subject.avatar.anchorSurface(part: part, triangle: triangle, barycentric: [1, 1, 1] / 3),
                      subject.avatar.springAnchorBinding(surface) != nil,
                      let position = try subject.surfacePosition(surface), let projected = viewport.project(position),
                      viewport.bounds.insetBy(dx: 100, dy: 100).contains(projected) else { continue }
                let rows = history.rows.count
                try scene.placeVRMSurfaceAnchor(at: surface, for: person)
                try await settle(0.1)
                if history.rows.count == rows + 1 {
                    if let anchor = scene.vrm.anchors(for: person).last, let point = viewport.offscreenVRMAnchorGrabPoint(anchor.id) {
                        grab = (anchor.id, point)
                        break search
                    }
                    try history.undoNow()
                }
                attempts += 1
                if attempts >= 24 { break search }
            }
        }
        if let grab {
            let before = scene.vrm.anchors(for: person)
            let rows = history.rows.count
            _ = try await run("person hair anchor marker", from: grab.point, amplitude: 20)
            let after = scene.vrm.anchors(for: person)
            try OffscreenCheck.require(after != before && history.rows.count == rows + 1, "the anchor drag moves it in one history row")
            try history.undoNow()
            try OffscreenCheck.require(scene.vrm.anchors(for: person) == before, "undo restores the anchor before the drag")
            try history.redoNow()
            try OffscreenCheck.require(scene.vrm.anchors(for: person) == after, "redo restores the dragged anchor")
        } else {
            print("  person hair anchor marker: no grabbable marker after \(attempts) sampled spring surfaces; skipped")
        }

        /// Presses at `start`, drags a few events and presses Esc: the drag must leave no history row.
        func escape(from start: CGPoint, amplitude: CGFloat) throws {
            let rows = history.rows.count
            try pointer(.leftMouseDown, at: start)
            for index in 1...12 {
                try pointer(.leftMouseDragged, at: CGPoint(x: start.x + amplitude * CGFloat(index) / 12, y: start.y))
            }
            viewport.cancelOperation(nil)
            try pointer(.leftMouseUp, at: CGPoint(x: start.x + amplitude, y: start.y))
            try OffscreenCheck.require(history.rows.count == rows, "Esc during the drag leaves no history row")
        }
        // Spring surfaces in view, for the hair tail and the local force below.
        var springSurfaces: [(surface: VRMPhotoStage.SurfaceAnchor.SurfacePoint, node: Int)] = []
        for (part, object) in try subject.photoObjects().enumerated() {
            let triangles = object.mesh.indices.count / 3
            for triangle in stride(from: 0, to: triangles, by: max(1, triangles / 40)) {
                guard let surface = subject.avatar.anchorSurface(part: part, triangle: triangle, barycentric: [1, 1, 1] / 3),
                      let joint = subject.avatar.springAnchorBinding(surface),
                      let position = try subject.surfacePosition(surface), let projected = viewport.project(position),
                      viewport.bounds.insetBy(dx: 100, dy: 100).contains(projected) else { continue }
                springSurfaces.append((surface, joint.node))
            }
        }

        // The hair tail handle of a picked spring joint, on a person whose hair is paused (BX-30).
        scene.setVRMSpringPaused(true, for: person)
        var tail: (node: Int, point: CGPoint)?
        for candidate in springSurfaces.prefix(24) {
            scene.vrmSpringPosePick = .init(actor: person, node: candidate.node, surface: candidate.surface)
            try await settle(0.1)
            if let point = viewport.offscreenSpringTailGrabPoint() {
                tail = (candidate.node, point)
                break
            }
        }
        if let tail {
            let before = scene.vrm.springSwingAngles(for: tail.node, actor: person)
            let shownBefore = viewport.offscreenSpringTailPosition
            try escape(from: tail.point, amplitude: 30)
            try OffscreenCheck.require(scene.vrm.springSwingAngles(for: tail.node, actor: person) == before,
                                       "Esc restores the hair tail before the drag")
            let rows = history.rows.count
            _ = try await run("person hair tail handle", from: tail.point, amplitude: 20)
            let after = scene.vrm.springSwingAngles(for: tail.node, actor: person)
            let shownAfter = viewport.offscreenSpringTailPosition
            try OffscreenCheck.require(after != before && history.rows.count == rows + 1,
                                       "the hair tail drag swings it in one history row")
            try OffscreenCheck.require(shownBefore != nil && shownAfter != nil && shownAfter != shownBefore,
                                       "the viewport draws the hair tail where the drag left it")
            try history.undoNow()
            try OffscreenCheck.require(scene.vrm.springSwingAngles(for: tail.node, actor: person) == before,
                                       "undo restores the hair tail before the drag")
            try history.redoNow()
            try OffscreenCheck.require(scene.vrm.springSwingAngles(for: tail.node, actor: person) == after,
                                       "redo restores the dragged hair tail")
        } else {
            print("  person hair tail handle: no grabbable tail after \(min(24, springSurfaces.count)) sampled spring joints; skipped")
        }
        scene.vrmSpringPosePick = nil

        // The local force arrow, dragged by its end: a preview draft, applied only by the inspector's button.
        var force: CGPoint?
        for candidate in springSurfaces.prefix(24) {
            scene.vrmForceDraft = .init(actor: person, force: VRMLocalSpringForce(attachment: candidate.surface))
            try await settle(0.1)
            if let point = viewport.offscreenForceDirectionGrabPoint() {
                force = point
                break
            }
        }
        if let force {
            let rows = history.rows.count
            try scene.applyVRMForceDraft(for: person)
            try OffscreenCheck.require(scene.vrmForceDraft == nil && history.rows.count == rows + 1, "apply the local force")
            try await settle(0.1)
            let applied = try OffscreenCheck.value(scene.vrm.localSpringForce(for: person), "read the applied force")
            let shownBefore = viewport.offscreenForceArrowDirection
            try escape(from: force, amplitude: 30)
            try OffscreenCheck.require(scene.vrmForceDraft == nil, "Esc drops the direction draft")
            // The drag's first event starts a draft, which shows the inspector's apply buttons and a teal arrow through
            // SwiftUI; count what a draft starting costs outside a drag, and allow that once.
            let updates = viewport.offscreenUpdateCount
            scene.vrmForceDraft = .init(actor: person, force: applied)
            try await settle(0.2)
            let draftUpdates = viewport.offscreenUpdateCount - updates
            scene.vrmForceDraft = nil
            try await settle(0.2)
            print("  person local force draft starting outside a drag: SwiftUI viewport updates \(draftUpdates)")
            _ = try await run("person local force arrow end", from: force, amplitude: 20, allowing: draftUpdates)
            let draft = try OffscreenCheck.value(scene.vrmForceDraft?.force, "the drag leaves a direction draft")
            let shownAfter = viewport.offscreenForceArrowDirection
            try OffscreenCheck.require(draft.directionInModel != applied.directionInModel &&
                                       scene.vrm.localSpringForce(for: person) == applied &&
                                       history.rows.count == rows + 1,
                                       "the arrow drag previews a direction without editing the project")
            try OffscreenCheck.require(shownBefore != nil && shownAfter != nil && shownAfter != shownBefore,
                                       "the viewport draws the arrow where the drag left it")
            try scene.applyVRMForceDraft(for: person)
            try OffscreenCheck.require(scene.vrm.localSpringForce(for: person) == draft && scene.vrmForceDraft == nil &&
                                       history.rows.count == rows + 2, "applying the draft is one history row")
            try history.undoNow()
            try OffscreenCheck.require(scene.vrm.localSpringForce(for: person) == applied, "undo restores the applied force")
            try history.redoNow()
            try OffscreenCheck.require(scene.vrm.localSpringForce(for: person) == draft, "redo restores the dragged force")
        } else {
            scene.vrmForceDraft = nil
            print("  person local force arrow end: no grabbable arrow after \(min(24, springSurfaces.count)) sampled spring surfaces; skipped")
        }
    }

    /// A small VRMC_vrm_animation 1.0 clip: both upper arms raise steadily and the spine leans, so any two
    /// times show different poses.
    private static func writeArmMotion(to url: URL, duration: Float, degrees: Float) throws {
        func turn(_ angle: Float) -> [Float] {
            let half = angle * .pi / 360
            return [0, 0, sin(half), cos(half)]
        }
        let times: [Float] = [0, duration / 2, duration]
        func ramp(_ angle: Float) -> [Float] { turn(0) + turn(angle / 2) + turn(angle) }
        let tracks: [(node: Int, keys: [Float])] = [(1, ramp(degrees / 6)), (2, ramp(degrees)), (3, ramp(-degrees))]
        var binary = Data()
        for values in [times] + tracks.map(\.keys) {
            values.withUnsafeBufferPointer { binary.append(Data(buffer: $0)) }
        }
        let keyBytes = 16 * times.count
        let timeBytes = 4 * times.count
        var bufferViews = [["buffer": 0, "byteOffset": 0, "byteLength": timeBytes]]
        bufferViews += tracks.indices.map {
            ["buffer": 0, "byteOffset": timeBytes + keyBytes * $0, "byteLength": keyBytes]
        }
        var accessors: [[String: Any]] = [
            ["bufferView": 0, "componentType": 5126, "count": times.count, "type": "SCALAR",
             "min": [0], "max": [Double(duration)]],
        ]
        accessors += tracks.indices.map {
            ["bufferView": 1 + $0, "componentType": 5126, "count": times.count, "type": "VEC4"]
        }
        let channels: [[String: Any]] = tracks.indices.map {
            ["sampler": $0, "target": ["node": tracks[$0].node, "path": "rotation"]]
        }
        let samplers: [[String: Any]] = tracks.indices.map {
            ["input": 0, "output": 1 + $0, "interpolation": "LINEAR"]
        }
        let description: [String: Any] = [
            "asset": ["version": "2.0"],
            "scene": 0, "scenes": [["nodes": [0]]],
            "nodes": [["name": "hips", "children": [1]], ["name": "spine", "children": [2, 3]],
                      ["name": "leftUpperArm"], ["name": "rightUpperArm"]],
            "extensionsUsed": ["VRMC_vrm_animation"],
            "extensions": ["VRMC_vrm_animation": ["specVersion": "1.0", "humanoid": ["humanBones": [
                "hips": ["node": 0], "spine": ["node": 1], "leftUpperArm": ["node": 2], "rightUpperArm": ["node": 3],
            ]]]],
            "buffers": [["byteLength": binary.count]],
            "bufferViews": bufferViews,
            "accessors": accessors,
            "animations": [["channels": channels, "samplers": samplers]],
        ]
        var json = try JSONSerialization.data(withJSONObject: description, options: [.sortedKeys])
        while !json.count.isMultiple(of: 4) { json.append(0x20) }
        while !binary.count.isMultiple(of: 4) { binary.append(0) }
        var glb = Data()
        func word(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { glb.append(contentsOf: $0) } }
        word(0x46546c67); word(2); word(28 + json.count + binary.count)
        word(json.count); word(0x4e4f534a); glb.append(json)
        word(binary.count); word(0x004e4942); glb.append(binary)
        try glb.write(to: url)
    }
}
#endif
