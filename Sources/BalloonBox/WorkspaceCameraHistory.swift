import Foundation

enum WorkspaceCameraAction: String {
    case pan = "平移视角"
    case zoom = "缩放视角"
    case orbit = "环绕观察"
    case frame = "聚焦视角"
    case fieldOfView = "调整相机视角"
    case observationCenter = "设置观察中心"
    case importPhotoCamera = "应用照片相机参数"
}

@MainActor
final class WorkspaceCameraHistory {
    let undoManager = UndoManager()
    private let undoTarget = NSObject()

    init() { undoManager.groupsByEvent = false }

    func record(_ action: WorkspaceCameraAction, from previous: WorkspaceCamera, to current: WorkspaceCamera,
                in scene: SceneState) {
        guard previous != current else { return }
        undoManager.beginUndoGrouping()
        register(action, restoring: previous, reverse: current, in: scene)
        undoManager.endUndoGrouping()
    }

    private func register(_ action: WorkspaceCameraAction, restoring camera: WorkspaceCamera,
                          reverse: WorkspaceCamera, in scene: SceneState) {
        undoManager.registerUndo(withTarget: undoTarget) { [weak self, weak scene] _ in
            MainActor.assumeIsolated {
                guard let self, let scene else { return }
                self.register(action, restoring: reverse, reverse: camera, in: scene)
                scene.setViewCamera(camera)
            }
        }
        undoManager.setActionName(action.rawValue)
    }

    func clear() { undoManager.removeAllActions() }
}
