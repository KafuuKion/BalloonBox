#if BALLOONBOX_OFFSCREEN
import Foundation

@MainActor
enum WorkspaceEditorHistoryCheck {
    static func run(depthPhoto: URL) async throws {
        let scene = SceneState()
        let originalCamera = scene.editorCamera
        let photography = PhotoBackground()
        let panels = WorkspacePanelActions()
        scene.installActionHistory(photography: photography, panels: panels)
        let history = try OffscreenCheck.value(scene.sceneHistory, "install editor history")
        try await scene.asyncEdit("导入照片背景") { try await photography.load(from: depthPhoto, camera: originalCamera) }
        guard photography.needsDepthScale else { throw OffscreenCheck(step: "use a relative-depth background") }
        let point = SIMD2<Float>(0.5, 0.24)
        try OffscreenCheck.require(scene.edit("选择深度参考点", { photography.selectReference(at: point) }) == true,
                                   "choose an actual depth reference on the loaded photograph")
        let beforeAlign = try scene.makeProjectDocument(photography: photography)
        let selectionRows = history.rows.count
        let invalid = scene.edit("对齐照片深度") { photography.alignDepth(referenceMetres: -0.5) }
        try OffscreenCheck.require(invalid == false && history.rows.count == selectionRows && photography.depthScale == nil,
                                   "an invalid entered distance creates no action")
        let applied = scene.edit("对齐照片深度") { photography.alignDepth(referenceMetres: 1.25) }
        let afterAlign = try scene.makeProjectDocument(photography: photography)
        try OffscreenCheck.require(applied == true && history.rows.count == selectionRows + 1,
                                   "one valid distance commits exactly one action")
        try await history.undo()
        let undone = try scene.makeProjectDocument(photography: photography)
        try OffscreenCheck.require(undone == beforeAlign && photography.alignedReferenceMetres == nil,
                                   "undo restores the reference point before alignment")

        let corruptFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".heic")
        try Data("damaged image".utf8).write(to: corruptFile, options: .atomic)
        defer { try? FileManager.default.removeItem(at: corruptFile) }
        let rowIDs = history.rows.map(\.id)
        var rejected = false
        do {
            try await scene.asyncEdit("导入照片背景") { try await photography.load(from: corruptFile, camera: originalCamera) }
        } catch { rejected = true }
        let afterFailure = try scene.makeProjectDocument(photography: photography)
        try OffscreenCheck.require(rejected && afterFailure == beforeAlign && history.rows.map(\.id) == rowIDs && history.canRedo,
                                   "a damaged replacement photo preserves the original reference, settings and redo")
        try await history.redo()
        let redone = try scene.makeProjectDocument(photography: photography)
        try OffscreenCheck.require(redone == afterAlign && abs((photography.alignedReferenceMetres ?? 0) - 1.25) < 0.0001,
                                   "redo restores the same registered depth and visible distance")
        print("Workspace editor history passed depth registration, invalid distance, failed photo replacement and redo")
    }
}
#endif
