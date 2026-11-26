import Foundation

extension SceneState {
    func importPhotoWithHistory(from url: URL, photography: PhotoBackground, applyCameraExif: Bool) async throws {
        let installed = try await asyncEdit("导入照片背景") {
            try await photography.load(from: url, camera: editorCamera, applyCameraExif: false)
            return photography.photoSourceRevision
        }
        guard applyCameraExif, let installed, installed == photography.photoSourceRevision, !Task.isCancelled else { return }
        edit("按照片EXIF调整相机") { photography.applyImportedCameraAdjustment() }
    }
}
