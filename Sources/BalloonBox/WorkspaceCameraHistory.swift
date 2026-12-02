import Foundation
import simd

enum WorkspaceCameraAction: String {
    case pan = "平移视角"
    case zoom = "缩放视角"
    case orbit = "环绕观察"
    case frame = "聚焦视角"
    case fieldOfView = "调整相机视角"
    case observationCenter = "调整观察中心"
    case importPhotoCamera = "应用照片相机参数"
    case recallView = "切换取景"
}

extension SceneObject {
    @MainActor
    var authoredMouthInWorkspace: SIMD3<Float>? {
        guard importedAsBalloon, case .imported(let model) = kind,
              let point = model.authoredMouthPosition else { return nil }
        return position + orientation.act(point)
    }
}

extension SceneState {
    func useAuthoredMouthAsObservationCenter(for id: UUID) {
        guard let mouth = workspaceObject(id)?.authoredMouthInWorkspace else { return }
        var camera = editorCamera
        camera.observationPivot = mouth
        applyViewCamera(camera, action: .observationCenter)
    }
}
