import Foundation

extension SceneState {
    func applyVRMPosePreset(_ preset: VRMPosePreset, to id: UUID, includePlayback: Bool = true) throws {
        let prepared = try vrm.preparePosePreset(preset, to: id, includePlayback: includePlayback)
        try edit("应用人物姿势") {
            try vrm.applyPreparedPosePreset(prepared)
            vrm.setSpringPaused(true, for: id)
        }
    }

    func editVRMAnchors(_ anchors: [VRMPhotoStage.SurfaceAnchor], for id: UUID, action: String) throws {
        let prepared = try vrm.prepareSurfaceAnchors(anchors, for: id)
        try edit(action) { try vrm.applySurfaceAnchors(prepared) }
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
