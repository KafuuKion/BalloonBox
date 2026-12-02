#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import Foundation
import ImageIO

@MainActor
enum WorkspaceObjectExportCheck {
    static func run(to directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let scene = SceneState()
        let photo = PhotoBackground()
        let panels = WorkspacePanelActions()
        scene.installActionHistory(photography: photo, panels: panels)
        scene.isPaused = true
        let balloon = try OffscreenCheck.value(scene.selection, "start with the product's default object")
        scene.setPosition([10, 10, 0], for: balloon)
        scene.setViewCamera(WorkspaceCamera(focus: [0, 1, 0], yaw: 0, tilt: 0, distance: 3))
        let box = scene.add(.box)
        scene.setPosition([0.04, 1, 0.7], for: box)
        let sphere = scene.add(.sphere)
        scene.setPosition([-0.28, 1, 0.22], for: sphere)

        scene.edit("选择对象") { scene.selectWorkspaceRows([box]) }
        scene.edit("选择对象") { scene.selectWorkspaceRows([box, sphere]) }
        try OffscreenCheck.require(scene.selection == box && scene.listSelectionIDs == [box, sphere],
                                   "keep the inspector's primary object when adding a native list selection")
        let history = try OffscreenCheck.value(scene.sceneHistory, "use actual project selection history")
        try await history.undo()
        try OffscreenCheck.require(scene.selection == box && scene.listSelectionIDs == [box], "undo only the added selection")
        try await history.redo()
        try OffscreenCheck.require(scene.selection == box && scene.listSelectionIDs == [box, sphere], "restore the set on redo")

        let capture = try photo.prepareRender(objects: scene.objects, avatars: scene.vrm.subjects,
                                              allowHiddenStudio: true, workspaceCamera: scene.editorCamera)
        let objects: [WorkspaceObjectExport.Object] = [.init(id: box, name: "Object"), .init(id: sphere, name: "Object")]
        func job(_ objects: [WorkspaceObjectExport.Object], _ layout: ObjectExportLayout,
                 _ framing: ObjectExportFraming) -> WorkspaceObjectExport {
            .init(request: capture, objects: objects, layout: layout, framing: framing, format: .png)
        }
        let first = directory.appendingPathComponent("single.png")
        _ = try await job([objects[0]], .merged, .canvas).write(to: first)
        scene.setPosition([8, 8, 0], for: box)
        let afterMove = try OffscreenCheck.value(scene.workspaceObject(box), "current workspace placement differs from frozen capture")

        let merged = directory.appendingPathComponent("merged.png")
        _ = try await job(objects, .merged, .canvas).write(to: merged)
        let cropped = directory.appendingPathComponent("merged-tight.png")
        _ = try await job(objects, .merged, .tight).write(to: cropped)
        let batch = directory.appendingPathComponent("batch", isDirectory: true)
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        let existing = batch.appendingPathComponent("Object.png")
        let marker = Data("existing file".utf8)
        try marker.write(to: existing, options: .withoutOverwriting)
        let files = try await job(objects, .separate, .canvas).write(to: batch).files
        let preservedBytes = try Data(contentsOf: existing)
        try OffscreenCheck.require(files.map(\.lastPathComponent) == ["Object-2.png", "Object-3.png"] && preservedBytes == marker,
                                   "batch keeps an existing file and disambiguates repeated object names")

        let x = try bitmap(first)
        let y = try bitmap(files[1])
        let a = try bitmap(merged)
        let tight = try bitmap(cropped)
        try OffscreenCheck.require(x.width == 960 && x.height == 640 && a.width == x.width && a.height == x.height &&
                                   y.width == x.width && y.height == x.height, "all whole frames use the studio camera canvas")
        var foreground = 0, transparent = 0
        for i in 0..<(a.width * a.height) {
            let front = x[i].w
            let rear = y[i].w
            try OffscreenCheck.require(front == 0 || rear == 0, "the nearer selected opaque object masks the other layer")
            try OffscreenCheck.require(a[i].w == max(front, rear), "merged and individual PNGs agree on visible coverage")
            foreground += a[i].w > 0 ? 1 : 0
            transparent += a[i].w == 0 ? 1 : 0
        }
        let renderer = try await capture.objectLayerRenderer(subjects: objects.map { PhotoLayerSubject(id: $0.id, name: $0.name) })
        let layer = try renderer.render([box, sphere], includesDepth: true)
        let bounds = try OffscreenCheck.value(layer.visibleBounds, "alpha boundary of the selected meshes")
        let depth = try OffscreenCheck.value(layer.visibleDepth, "selected depths for writers that request them")
        try OffscreenCheck.require(foreground > 0 && transparent > 0 && tight.width == Int(bounds.width) &&
                                   tight.height == Int(bounds.height) && depth.metres.count(where: \.isFinite) == foreground,
                                   "crop to the union of actual visible alpha and retain matching selected depth")
        let frozenSingle = try bitmap(files[0])
        try OffscreenCheck.require((0..<(x.width * x.height)).allSatisfy { x[$0] == frozenSingle[$0] } &&
                                   scene.workspaceObject(box) == afterMove && scene.listSelectionIDs == [box, sphere] &&
                                   !photo.showsPreview, "all files use the captured pose and leave selection, camera and workspace alone")
        let movedCapture = try photo.prepareRender(objects: scene.objects, avatars: scene.vrm.subjects,
                                                   allowHiddenStudio: true, workspaceCamera: scene.editorCamera)
        let mixedFolder = directory.appendingPathComponent("mixed-tight", isDirectory: true)
        try FileManager.default.createDirectory(at: mixedFolder, withIntermediateDirectories: true)
        let mixedJob = WorkspaceObjectExport(request: movedCapture, objects: objects, layout: .separate,
                                             framing: .tight, format: .png)
        let mixed = try await mixedJob.write(to: mixedFolder)
        try OffscreenCheck.require(mixed.items.map(\.object.id) == [box, sphere] &&
                                   mixed.skipped.map(\.object.id) == [box] &&
                                   mixed.files == [mixedFolder.appendingPathComponent("Object.png")],
                                   "skip the out-of-frame object and publish the sphere in the same tight batch")

        let cancelledFolder = directory.appendingPathComponent("cancelled", isDirectory: true)
        try FileManager.default.createDirectory(at: cancelledFolder, withIntermediateDirectories: true)
        let rows = history.rows.map(\.id), cursor = history.cursor
        let cancelled = Task { try await mixedJob.write(to: cancelledFolder) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            throw OffscreenCheck(step: "the cancelled batch completed")
        } catch is CancellationError {}
        let remaining = try FileManager.default.contentsOfDirectory(atPath: cancelledFolder.path)
        try OffscreenCheck.require(remaining.isEmpty && history.rows.map(\.id) == rows && history.cursor == cursor &&
                                   scene.selection == box && scene.listSelectionIDs == [box, sphere],
                                   "cancelled export leaves the destination, selection and history as they were")
        print("Selected PNG: one and two visible objects, \(foreground) foreground and \(transparent) transparent pixels; tight \(tight.width)×\(tight.height); duplicate names protected")
    }

    private static func bitmap(_ url: URL) throws -> RGBAImage {
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "reopen exported PNG")
        let image = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, 0, nil), "decode exported PNG alpha")
        return try RGBAImage(image)
    }
}
#endif
