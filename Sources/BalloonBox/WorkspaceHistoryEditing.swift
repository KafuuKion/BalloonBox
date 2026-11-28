import Foundation

extension SceneState {
    func applyVRMPosePreset(_ preset: VRMPosePreset, to id: UUID, includePlayback: Bool = true) throws {
        let prepared = try vrm.preparePosePreset(preset, to: id, includePlayback: includePlayback)
        try edit("应用人物姿势") { try vrm.applyPreparedPosePreset(prepared) }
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
        let current = vrm.localSpringForce(for: id)
        var force = VRMLocalSpringForce(attachment: surface)
        if let current {
            force.directionInModel = current.directionInModel
            force.magnitude = current.magnitude
        }
        try editVRMLocalSpringForce(force, for: id, action: current == nil ? "添加人物局部施力" : "移动人物施力点")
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
