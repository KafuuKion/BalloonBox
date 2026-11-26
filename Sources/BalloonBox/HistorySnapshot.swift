import Foundation

/// A live action boundary. The V5 document supplies the portable representation,
/// while the session keeps decoded originals and value-semantic solver buffers.
@MainActor
struct ProjectHistorySnapshot {
    let document: SceneDocument
    private let sceneState: SceneState.HistoryState
    private let photoState: PhotoBackground.HistoryState
    private let poseLimb: VRMLimbPose.Limb?

    var isPaused: Bool { document.isPaused }

    static func capture(scene: SceneState, photography: PhotoBackground, panels: WorkspacePanelActions) throws -> Self {
        let document = try scene.makeProjectDocument(photography: photography, panelLayout: panels.layout)
        return Self(document: document, sceneState: scene.historyState(), photoState: photography.historyState(for: document.photography),
                    poseLimb: scene.vrm.selectedPoseLimb)
    }

    func hasSameState(as other: Self) -> Bool {
        document == other.document && poseLimb == other.poseLimb && sceneState.hasSameRuntimeDisposition(as: other.sceneState) &&
            photoState.hasSameEditingState(as: other.photoState)
    }

    func canShareBoundary(as other: Self) -> Bool {
        // Keep the view mode of each source available when history crosses a photo import.
        photoState.depthDisplayMode == other.photoState.depthDisplayMode && hasSameState(as: other)
    }

    /// Everything is already resident. There is no suspension, live-file reread
    /// or partial publication while the workspace switches to another action.
    func restore(scene: SceneState, photography: PhotoBackground, panels: WorkspacePanelActions) throws {
        scene.restoreHistory(sceneState, camera: document.camera.value)
        scene.vrm.selectPoseLimb(poseLimb)
        photography.restoreHistory(photoState, document: document)
        panels.restoreHistoryLayout(document.checkpoint?.panelLayout)
        let intersections = scene.revalidatePlacementAfterHistoryRestore()
        scene.finishHistoryRestore(sceneState, requestedPause: isPaused, placementBlocked: !intersections.isEmpty)
    }
}
