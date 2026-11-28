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
