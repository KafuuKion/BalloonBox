import Foundation

/// A live action boundary. The V5 document supplies the portable representation,
/// while the session keeps decoded originals and value-semantic solver buffers.
@MainActor
struct ProjectHistorySnapshot {
    let document: SceneDocument
    private let editorCamera: WorkspaceCamera
    private let sceneState: SceneState.HistoryState
    private let projectSession: SceneDocumentPanels.ProjectSession
    private let photoState: PhotoBackground.HistoryState
    private let poseLimb: VRMLimbPose.Limb?
    /// The photography camera while no background photo is set; a camera-only row restores it with the view.
    let studioCamera: PhotoBackground.StudioCameraState?

    var isPaused: Bool { document.isPaused }
    var camera: WorkspaceCamera { editorCamera }
    var selection: UUID? { document.selectedID }

    static func capture(scene: SceneState, photography: PhotoBackground, panels: WorkspacePanelActions) throws -> Self {
        let document = try scene.makeHistoryDocument(photography: photography, panelLayout: panels.layout)
        return Self(document: document, editorCamera: scene.editorCamera, sceneState: scene.historyState(),
                    projectSession: scene.projectSession,
                    photoState: photography.historyState(for: document.photography),
                    poseLimb: scene.vrm.selectedPoseLimb, studioCamera: photography.studioCameraForHistory)
    }

    func hasSameState(as other: Self) -> Bool {
        projectSession === other.projectSession && document == other.document &&
            editorCamera == other.editorCamera && poseLimb == other.poseLimb &&
            sceneState.hasSameRuntimeDisposition(as: other.sceneState) &&
            photoState.hasSameEditingState(as: other.photoState)
    }

    func hasSamePhotoEditing(as other: Self) -> Bool {
        (studioCamera == nil) == (other.studioCamera == nil) && photoState.hasSameEditingState(as: other.photoState)
    }

    func canShareBoundary(as other: Self) -> Bool {
        // Keep the view mode of each source available when history crosses a photo import.
        photoState.depthDisplayMode == other.photoState.depthDisplayMode && hasSameState(as: other) &&
            sceneState.sharesMotionTimelines(with: other.sceneState)
    }

    /// Everything is already resident. There is no suspension, live-file reread
    /// or partial publication while the workspace switches to another action.
    func restore(scene: SceneState, photography: PhotoBackground, panels: WorkspacePanelActions) throws {
        scene.restoreHistory(sceneState, camera: editorCamera,
                             preservingVRMForceDraft: scene.projectSession === projectSession)
        scene.projectSession = projectSession
        scene.vrm.selectPoseLimb(poseLimb)
        photography.restoreHistory(photoState, document: document)
        panels.restoreHistoryLayout(document.checkpoint?.panelLayout)
        let intersections = scene.revalidatePlacementAfterHistoryRestore()
        scene.finishHistoryRestore(sceneState, requestedPause: isPaused, placementBlocked: !intersections.isEmpty)
    }
}
