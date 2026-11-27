import Foundation

extension SceneState {
    func importPhotoWithHistory(from url: URL, photography: PhotoBackground, applyCameraExif: Bool) async throws {
        guard let sceneHistory else {
            return try await photography.load(from: url, camera: editorCamera, applyCameraExif: applyCameraExif)
        }
        try Task.checkCancellation()
        var failure: Error?
        guard let task = sceneHistory.startPhotoImport(from: url, applyCameraExif: applyCameraExif, onError: { failure = $0 }) else { return }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        if let failure { throw failure }
    }
}
