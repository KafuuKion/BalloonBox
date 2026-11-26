import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum ExifActionIntegrationCheck {
    static func run(source: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        scene.isPaused = true
        let photo = PhotoBackground()
        let panels = WorkspacePanelActions()
        scene.installActionHistory(photography: photo, panels: panels)
        let history = try OffscreenCheck.value(scene.sceneHistory, "install action history")
        let initialLens = photo.lensSettings
        try await scene.importPhotoWithHistory(from: source, photography: photo, applyCameraExif: true)
        let adjustedLens = photo.lensSettings
        let sourceID = photo.photoSourceRevision
        let originalDepth = try OffscreenCheck.value(photo.photo?.depth, "read the real D84 auxiliary map")
        let samples = originalDepth.values.map(\.bitPattern)
        let initialRows = history.rows.map(\.title)
        try OffscreenCheck.require(initialRows == ["导入照片背景", "按照片EXIF调整相机"] && photo.photo != nil &&
            abs(adjustedLens.focalLengthMM - 5.96) < 0.02 && abs(adjustedLens.fNumber - 1.6) < 0.01,
            "original D84 import has separate installed-background and physical-EXIF boundaries")
        try await history.undo()
        try OffscreenCheck.require(photo.photo != nil && photo.photoSourceRevision == sourceID && photo.lensSettings == initialLens &&
                                   !photo.canUndoImportedCameraAdjustment && photo.photo?.depth?.values.map(\.bitPattern) == samples,
                                   "first undo retains the photograph and every depth sample")
        try await history.undo()
        try OffscreenCheck.require(photo.photo == nil && history.cursor == 0, "second undo removes the imported background")
        try await history.redo()
        try OffscreenCheck.require(history.cursor == 1 && photo.photoSourceRevision == sourceID && photo.lensSettings == initialLens &&
                                   photo.photo?.depth?.values.map(\.bitPattern) == samples && !photo.canUndoImportedCameraAdjustment,
                                   "first redo installs the photo and depth before applying EXIF")
        try await history.redo()
        try OffscreenCheck.require(history.cursor == 2 && photo.photoSourceRevision == sourceID && photo.lensSettings == adjustedLens &&
                                   photo.photo?.depth?.values.map(\.bitPattern) == samples && photo.canUndoImportedCameraAdjustment,
                                   "second redo restores EXIF while retaining the same depth")

        var manual = adjustedLens
        manual.fNumber = 6.3
        scene.edit("调整摄影镜头") { photo.setLensSettings(manual) }
        scene.edit("撤回本次EXIF相机调整") { photo.undoImportedCameraAdjustment() }
        try OffscreenCheck.require(photo.canRedoImportedCameraAdjustment && photo.lensSettings.fNumber == 6.3 &&
            photo.lensSettings.focalLengthMM == initialLens.focalLengthMM, "selective camera undo preserves later aperture")
        try await history.undo()
        try OffscreenCheck.require(photo.canUndoImportedCameraAdjustment && photo.lensSettings == manual,
                                   "global undo of selective undo restores its own prior boundary")
        try await history.redo()
        scene.edit("重做本次EXIF相机调整") { photo.redoImportedCameraAdjustment() }
        try OffscreenCheck.require(photo.lensSettings == manual && history.rows.count == 5, "selective redo is itself reversible")

        let optOutIndex = history.rows.count
        try await scene.importPhotoWithHistory(from: source, photography: photo, applyCameraExif: false)
        try OffscreenCheck.require(history.rows.count == optOutIndex + 1 && photo.lensSettings == manual &&
                                   !photo.canUndoImportedCameraAdjustment, "opt-out creates only the photo import")
        let png = output.appendingPathComponent("no-exif.png")
        let pixels = LinearPhotoImage(width: 4, height: 4)
        let dest = try OffscreenCheck.value(CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil),
                                            "create plain PNG")
        CGImageDestinationAddImage(dest, try pixels.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(dest), "finish plain PNG")
        let previous = history.rows.count
        try await scene.importPhotoWithHistory(from: png, photography: photo, applyCameraExif: true)
        try OffscreenCheck.require(history.rows.count == previous + 1 && photo.lensSettings == manual &&
            !photo.canUndoImportedCameraAdjustment, "missing EXIF creates only the photo import")
        print("EXIF action history passed. D84 import rows=2, first undo keeps photo and depth, second removes photo, redo restores photo and optics in order. Focus=\(adjustedLens.focalLengthMM) mm, f/\(adjustedLens.fNumber). Manual aperture=\(manual.fNumber). Opt-out rows=1, absent-EXIF rows=1.")
    }
}
