import Foundation

extension SceneState {
    func applyVRMPosePreset(_ preset: VRMPosePreset, to id: UUID, includePlayback: Bool = true) throws {
        let prepared = try vrm.preparePosePreset(preset, to: id, includePlayback: includePlayback)
        try edit(preset.isAnchorOnly ? "应用人物锚点" : "应用人物姿势") {
            try vrm.applyPreparedPosePreset(prepared)
            if includePlayback, !preset.isAnchorOnly, preset.playback != nil {
                vrm.setSpringPaused(true, for: id)
            }
        }
    }

    /// Pausing is always possible; resuming waits until nothing blocks it.
    var canTogglePhysicsPaused: Bool { !isPaused || physicsHold?.blocksResume != true }

    func togglePhysicsPaused() {
        guard canTogglePhysicsPaused else { return }
        edit(isPaused ? "继续物理" : "暂停物理") { isPaused.toggle() }
    }

    func setVRMSpringPaused(_ paused: Bool, for id: UUID) {
        guard vrm.hasSpringPlayback(for: id), vrm.isSpringPaused(for: id) != paused else { return }
        edit(paused ? "暂停人物发束" : "继续人物发束") {
            vrm.setSpringPaused(paused, for: id)
        }
    }

    // Loop and rate are saved with the project, like the hair pause, so each is one undoable step.
    // Playing and pausing are not recorded.
    func setVRMMotionLoops(_ loops: Bool, for id: UUID) {
        guard let motion = vrm.motionIgnoringTime(for: id), motion.loops != loops else { return }
        edit(loops ? "循环播放人物动作" : "单次播放人物动作") { vrm.setMotionLoops(loops, for: id) }
    }

    func setVRMMotionSpeed(_ speed: Double, for id: UUID) {
        guard let motion = vrm.motionIgnoringTime(for: id), motion.speed != speed else { return }
        edit("调整人物动作速度") { vrm.setMotionSpeed(speed, for: id) }
    }

    func editVRMAnchors(_ anchors: [VRMPhotoStage.SurfaceAnchor], for id: UUID, action: String) throws {
        let prepared = try vrm.prepareSurfaceAnchors(anchors, for: id)
        try edit(action) { try vrm.applySurfaceAnchors(prepared) }
    }

    func enabledVRMSurfaceAnchor(onSameJointAs surface: VRMPhotoStage.SurfaceAnchor.SurfacePoint,
                                 for id: UUID) -> VRMPhotoStage.SurfaceAnchor? {
        guard let avatar = vrm.subject(withID: id)?.avatar,
              let joint = avatar.springAnchorBinding(surface)?.node else { return nil }
        return vrm.anchors(for: id).first {
            $0.isEnabled && avatar.springAnchorBinding($0.attachment)?.node == joint
        }
    }

    func placeVRMSurfaceAnchor(at surface: VRMPhotoStage.SurfaceAnchor.SurfacePoint, for id: UUID) throws {
        guard selection == id, let subject = vrm.subject(withID: id) else {
            throw VRMPosePreset.Failure.changedSubject
        }
        let existing = enabledVRMSurfaceAnchor(onSameJointAs: surface, for: id)
        guard existing?.attachment != surface, let point = try subject.surfacePosition(surface) else { return }
        let new = try vrm.makeSurfaceAnchor(surface, at: point, for: id)
        let anchors = vrm.anchors(for: id)
        if let existing {
            let moved = VRMPhotoStage.SurfaceAnchor(id: existing.id, attachment: new.attachment,
                targetInModel: new.targetInModel, isEnabled: existing.isEnabled)
            try editVRMAnchors(anchors.map { $0.id == existing.id ? moved : $0 }, for: id, action: "移动人物锚点")
        } else {
            try editVRMAnchors(anchors + [new], for: id, action: "添加人物锚点")
        }
    }

    func editVRMLocalSpringForce(_ force: VRMLocalSpringForce?, for id: UUID, action: String) throws {
        let prepared = try vrm.prepareLocalSpringForce(force, for: id)
        try edit(action) { try vrm.applyLocalSpringForce(prepared) }
    }

    func placeVRMLocalSpringForce(at hit: WorkspaceSurfacePicker.Hit) throws {
        let id = hit.objectID
        guard selection == id, let subject = vrm.subject(withID: id),
              let surface = subject.avatar.anchorSurface(part: hit.triangle.partIndex, triangle: hit.triangle.sourceFace,
                                                        barycentric: hit.triangle.barycentric) else {
            throw VRMSpringBone.Failure.invalidForceTarget
        }
        let current = vrmForceDraft?.actor == id ? vrmForceDraft?.force : vrm.localSpringForce(for: id)
        var force = VRMLocalSpringForce(attachment: surface)
        if let current {
            force.directionInModel = current.directionInModel
            force.magnitude = current.magnitude
            force.enabled = current.enabled
        }
        vrmForceDraft = VRMForceDraft(actor: id, force: force)
    }

    func setVRMLocalSpringForceEnabled(_ enabled: Bool, for id: UUID) throws {
        guard selection == id, var force = shownVRMSpringForce(for: id) else {
            throw VRMPosePreset.Failure.changedSubject
        }
        guard force.isEnabled != enabled else { return }
        force.enabled = enabled ? nil : false
        if vrmForceDraft?.actor == id {
            vrmForceDraft = VRMForceDraft(actor: id, force: force)
        } else {
            try editVRMLocalSpringForce(force, for: id, action: enabled ? "启用人物局部施力" : "停用人物局部施力")
        }
    }

    func applyVRMForceDraft(for id: UUID) throws {
        guard selection == id, let draft = vrmForceDraft, draft.actor == id else {
            throw VRMPosePreset.Failure.changedSubject
        }
        try editVRMLocalSpringForce(draft.force, for: id, action: "应用人物局部施力")
        if vrm.localSpringForce(for: id) == draft.force { vrmForceDraft = nil }
    }

    func shownVRMSpringForce(for id: UUID) -> VRMLocalSpringForce? {
        vrmForceDraft?.actor == id ? vrmForceDraft?.force : vrm.localSpringForce(for: id)
    }

    /// Like `shownVRMSpringForce(for:)`, observing all but a draft's direction, which dragging the arrow's end changes.
    /// The returned direction is current but untracked.
    func shownVRMSpringForceIgnoringDirection(for id: UUID) -> VRMLocalSpringForce? {
        _ = vrmForceDraftStructureRevision
        let draft = vrmForceDraftIgnoringChanges
        return draft?.actor == id ? draft?.force : vrm.localSpringForce(for: id)
    }

    func selectVRMSpringPose(at hit: WorkspaceSurfacePicker.Hit) throws {
        let id = hit.objectID
        guard selection == id, let subject = vrm.subject(withID: id),
              let surface = subject.avatar.anchorSurface(part: hit.triangle.partIndex, triangle: hit.triangle.sourceFace,
                                                        barycentric: hit.triangle.barycentric),
              let joint = subject.avatar.springAnchorBinding(surface) else {
            throw VRMSpringBone.Failure.invalidForceTarget
        }
        guard vrm.springSwingAngles(for: joint.node, actor: id) != nil else {
            throw VRMSpringBone.Failure.springPoseRequiresPause
        }
        vrmSpringPosePick = VRMSpringPosePick(actor: id, node: joint.node, surface: surface)
    }

    @discardableResult
    func edit<Result>(_ label: String, _ action: () throws -> Result) rethrows -> Result? {
        guard let sceneHistory else { return try action() }
        return try sceneHistory.perform(label, action)
    }

    @discardableResult
    func asyncEdit<Result>(_ label: String, _ action: @MainActor () async throws -> Result) async rethrows -> Result? {
        guard let sceneHistory else { return try await action() }
        return try await sceneHistory.performAsync(label, action)
    }
}
