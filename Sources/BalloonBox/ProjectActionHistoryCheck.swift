#if BALLOONBOX_OFFSCREEN
import Foundation
import simd

@MainActor
enum ProjectActionHistoryCheck {
    static func run(modelURL: URL? = nil, photoURL: URL? = nil) async throws {
        let scene = SceneState()
        let photography = PhotoBackground()
        let panels = WorkspacePanelActions()
        let unfolded = WorkspacePanelActions.Layout(sceneVisible: true, sceneWidth: 200,
                                                    inspectorVisible: true, inspectorWidth: 310)
        panels.restoreLayout(unfolded)
        let balloon = try OffscreenCheck.value(scene.selection, "the initial balloon is selected")
        let prop = scene.add(.box)
        scene.selection = balloon
        scene.setFixed(false, for: balloon)
        scene.advance(by: 1 / 100)
        scene.installActionHistory(photography: photography, panels: panels)
        let history = try OffscreenCheck.value(scene.sceneHistory, "the workspace owns an action history")
        history.setLimit(12)

        func snapshot() throws -> SceneDocument {
            try scene.makeProjectDocument(photography: photography, panelLayout: panels.layout)
        }

        /// `view` is given where a camera-only row restores just the framing and the scene keeps its live state.
        func expect(_ document: SceneDocument, view: SceneDocument? = nil, _ description: String) throws {
            let current = try snapshot()
            if view == nil, current == document { return }
            let framing = view ?? document
            let keys: [(String, Bool)] = [
                ("version", current.version == document.version), ("objects", current.objects == document.objects),
                ("selection", current.selectedID == document.selectedID), ("paused", current.isPaused == document.isPaused),
                ("camera", current.camera == framing.camera && current.selectedCameraViewID == framing.selectedCameraViewID),
                ("photo", current.photography == document.photography),
                ("avatar", current.avatar == document.avatar), ("physics", current.checkpoint == document.checkpoint)
            ]
            let mismatches = keys.filter { !$0.1 }.map { $0.0 }
            if view != nil, mismatches.isEmpty { return }
            throw OffscreenCheck(step: "\(description) [\(mismatches.joined(separator: ", "))]")
        }

        let initial = try snapshot()
        let drag = try OffscreenCheck.value(history.begin("移动方块"), "begin moving the selected prop")
        scene.selection = prop
        for offset in 1...8 {
            scene.setPosition([0.8 + Float(offset) / 100, 0.35, 0], for: prop)
        }
        history.end(drag)
        let afterDrag = try snapshot()
        try OffscreenCheck.require(history.rows.count == 1 && history.cursor == 1 && history.canUndo,
                                   "eight updates of one drag add one undoable action")
        try await history.undo()
        try expect(initial, "undo the entire drag and return selection to the original balloon")
        try await history.redo()
        try expect(afterDrag, "redo the whole drag, object placement and selection")

        let click = history.begin("点按已有选择")
        scene.advance(by: 1 / 56)
        history.end(click, changed: false)
        let beforeCamera = try snapshot()
        try OffscreenCheck.require(history.rows.count == 1 && beforeCamera != afterDrag &&
                                   beforeCamera.checkpoint?.remainder != afterDrag.checkpoint?.remainder,
                                   "a click with no edit leaves the live physics clock running without a history entry")
        var camera = scene.editorCamera
        camera.distance *= 0.75
        history.perform("缩放视角") { scene.setViewCamera(camera) }
        let afterCamera = try snapshot()
        scene.advance(by: 1 / 90)
        let nextPhysicsStep = try snapshot()
        // A view-only row restores the framing alone; objects and physics keep running (Docs/Action-History.md).
        try await history.undo()
        try expect(nextPhysicsStep, view: beforeCamera, "undo while running restores the pre-camera view and leaves the live physics where it ran")
        try await history.redo()
        try expect(nextPhysicsStep, "redo returns to the zoomed view without rewinding velocity or integrator remainder")
        scene.advance(by: 1 / 90)
        let continued = try snapshot()
        try OffscreenCheck.require(!continued.isPaused && continued.checkpoint != nextPhysicsStep.checkpoint,
                                   "the simulation keeps running after camera undo and redo")
        history.perform("相同相机值") { scene.setViewCamera(camera) }
        try OffscreenCheck.require(history.rows.count == 2, "setting an unchanged camera value consumes no undo slot")

        // Branch from an earlier row using a different type of user operation.
        try await history.jump(to: 0)
        try expect(initial, "jump directly over two actions to the starting snapshot")
        // The camera row records no physics, so the jump lands on the drag's recorded end with the zoomed view.
        try await history.jump(to: 2)
        try expect(afterDrag, view: afterCamera, "jump forward to the last recorded physical state and the camera row's view")
        try await history.undo()
        let folded = WorkspacePanelActions.Layout(sceneVisible: false, sceneWidth: 200,
                                                  inspectorVisible: true, inspectorWidth: 310)
        history.perform("收起场景层级") { panels.restoreLayout(folded) }
        let afterFold = try snapshot()
        try OffscreenCheck.require(history.rows.count == 2 && !history.canRedo && panels.layout == folded &&
                                   scene.editorCamera == beforeCamera.camera.value,
                                   "a different panel edit discards the abandoned camera redo")
        try await history.undo()
        try expect(afterDrag, view: beforeCamera, "undoing the branch restores both the panels and the physics at its starting point")
        try await history.redo()
        try expect(afterFold, "redo restores the folded panel layout")

        // A cancelled async import must never displace an existing redo branch.
        try await history.undo()
        let beforeImport = try snapshot()
        do {
            try await history.performAsync("导入模型") {
                _ = scene.add(.sphere)
                await Task.yield()
                try OffscreenCheck.require(history.isBusy, "a suspended import owns the current transaction")
                try OffscreenCheck.require(history.begin("重复操作") == nil, "a second gesture waits for the active import")
                let rejected = history.perform("重复添加") { scene.add(.box) }
                try OffscreenCheck.require(rejected == nil, "another editor cannot add an object during import")
                let rejectedAsync = await history.performAsync("重复导入") { scene.add(.sphere) }
                try OffscreenCheck.require(rejectedAsync == nil, "a second import cannot publish changes into the first")
                throw CancellationError()
            }
            throw OffscreenCheck(step: "propagate cancellation from an async import")
        } catch is CancellationError {}
        try expect(beforeImport, "cancelled import removes the partially placed object and restores the old selection")
        try OffscreenCheck.require(!history.isBusy && history.canRedo && history.rows.count == 2,
                                   "cancelled import releases the transaction and keeps redo available")
        try await history.redo()
        try expect(afterFold, "redo still restores the original branch after cancellation")

        // While in the middle of the timeline, trimming must keep the current scene reachable.
        for i in 1...6 {
            history.perform("旋转方块") { scene.setRotation([0, Float(i * 10), 0], for: prop) }
        }
        try await history.jump(to: 5)
        let beforeTrim = try snapshot()
        history.setLimit(3)
        try expect(beforeTrim, "reducing the action limit while in the middle leaves the live scene unchanged")
        let currentIndex = history.cursor
        try OffscreenCheck.require(history.rows.count == 3 && (0...3).contains(currentIndex),
                                   "the reduced history has three actions and a valid current index")
        let otherEnd = currentIndex == 0 ? history.rows.count : 0
        try await history.jump(to: otherEnd)
        try await history.jump(to: currentIndex)
        try expect(beforeTrim, "returning to the trimmed current row restores the same workspace and physical state")
        var interrupted = false
        let gesture = history.begin("继续拖动", onInterrupt: { interrupted = true })
        scene.setPosition([1.6, 0.42, 0], for: prop)
        let interruptedDrag = try snapshot()
        history.perform("点击其他物体") { scene.selection = balloon }
        history.end(gesture)
        try OffscreenCheck.require(interrupted && scene.selection == balloon, "switching controls finishes the drag before applying the click")
        try await history.undo()
        try expect(interruptedDrag, "a delayed mouse-up cannot merge the later selection into the earlier drag")
        try await history.undo()
        try expect(beforeTrim, "undoing the interrupted drag restores its original position")
        if let modelURL {
            let imported = try await history.performAsync("导入USDZ道具") { try await scene.importModel(from: modelURL) }
            let id = try OffscreenCheck.value(imported, "complete the real USDZ import")
            let importedScene = try snapshot()
            let resource = try OffscreenCheck.value(importedScene.objects.first { $0.id == id }?.resource, "bookmark for imported USDZ geometry")
            guard case .imported(let loaded)? = scene.workspaceObject(id)?.kind else {
                throw OffscreenCheck(step: "the importer installs a decoded USDZ model")
            }
            try OffscreenCheck.require(scene.selection == id && resource.sha256 != nil, "select the actual imported object and identify its source")
            try await history.undo()
            try expect(beforeTrim, "undo the entire USDZ import including object and selection")
            try await history.redo()
            try expect(importedScene, "redo the same USDZ source, UUID, placement, selection and physics")
            guard case .imported(let model)? = scene.workspaceObject(id)?.kind else {
                throw OffscreenCheck(step: "restore the imported model to the working scene")
            }
            try OffscreenCheck.require(model == loaded && !model.photoParts().parts.isEmpty,
                                       "redo reuses the same decoded USDZ and supplies its real photography geometry")
            print("Project action history passed real USDZ import, undo and redo: \(resource.filename)")
        }
        if let photoURL {
            try await history.performAsync("导入深度照片") { try await photography.load(from: photoURL, camera: scene.editorCamera) }
            let point = SIMD2<Float>(0.5, 0.5)
            let initialDepth = try OffscreenCheck.value(photography.sampleEditedDepth(at: point), "read the photo's actual central depth sample")
            let paintedDepth = initialDepth * 1.25
            let stroke = history.begin("编辑照片深度")
            try OffscreenCheck.require(photography.beginDepthStroke(.paint(value: paintedDepth, radius: 0.015), at: point),
                                       "start a stroke on the decoded photographic depth map")
            photography.moveDepthStroke(to: point + [0.01, 0])
            photography.finishDepthStroke()
            history.end(stroke)
            let repaired = try snapshot()
            try OffscreenCheck.require(photography.sampleEditedDepth(at: point) == paintedDepth && photography.canUndoDepthStroke,
                                       "the local brush changes depth and can undo its stroke")
            history.perform("撤销一笔") { photography.undoDepthStroke() }
            let erased = try snapshot()
            try OffscreenCheck.require(photography.sampleEditedDepth(at: point) == initialDepth && !photography.canUndoDepthStroke,
                                       "local undo restores the imported depth and empties the stroke stack")
            try await history.undo()
            try expect(repaired, "global undo of local undo restores the exact photo depth edits")
            try OffscreenCheck.require(photography.canUndoDepthStroke, "global undo also restores the local stroke stack")
            try await history.redo()
            try expect(erased, "globally redoing local undo restores the initial depth and source association")
            try OffscreenCheck.require(!photography.canUndoDepthStroke, "redo also restores the exhausted stroke stack")
            print("Project action history passed photographic depth stroke and interleaved local and global undo/redo: \(photoURL.lastPathComponent)")
        }
        print("Project action history passed: drag, selection, camera-only undo and redo while running, multi-step jumps, branch, cancellation and limit reduction")
        try await checkObjectResize(modelURL: modelURL)
    }

    /// BX-46 (BB-D41): a resized box is one history row, undoes and redoes, reopens at its size, is judged by the paused
    /// crossing check at its new extents and rests on the floor at its new half height. An imported prop's scale, when given.
    private static func checkObjectResize(modelURL: URL?) async throws {
        let scene = SceneState()
        let photography = PhotoBackground()
        scene.isPaused = true
        let box = scene.add(.box)
        let other = scene.add(.box)
        scene.setPosition([3, 0.35, 0], for: box)
        scene.setPosition([4, 0.35, 0], for: other)
        // Two fixed props never meet, so a crossing is judged against a free neighbour, as for a move.
        scene.setFixed(false, for: other)
        scene.selection = box
        scene.installActionHistory(photography: photography, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "install history for resizing")
        func size(_ id: UUID) -> SIMD3<Float>? { scene.workspaceObject(id)?.size }
        let name = try OffscreenCheck.value(scene.workspaceObject(box)?.name, "name the resized box")
        let rows = history.rows.count
        let flat: SIMD3<Float> = [0.7, 0.3, 0.5]
        scene.editSize(flat, for: box)
        try OffscreenCheck.require(size(box) == flat && history.rows.count == rows + 1 &&
                                   history.rows[history.cursor - 1].title == "调整\(name)尺寸",
                                   "one committed size edit is one history row named for the object")
        scene.editSize([0.0001, 20, 0.5], for: box)
        try OffscreenCheck.require(size(box) == [0.001, 10, 0.5], "each axis is clamped to 1 mm–10 m")
        try await history.undo()
        try await history.undo()
        try OffscreenCheck.require(size(box) == SIMD3(repeating: 0.7), "undo returns the box to its added size")
        try await history.redo()
        try OffscreenCheck.require(size(box) == flat, "redo restores the resized box")

        let encoded = try JSONEncoder().encode(scene.makeProjectDocument(photography: photography))
        let reopened = SceneState()
        try await reopened.open(JSONDecoder().decode(SceneDocument.self, from: encoded))
        try OffscreenCheck.require(reopened.workspaceObject(box)?.size == flat, "save and reopen keep the resized box")

        // Paused, widening the box into its free neighbour flags both and holds physics, as a move does (BX-23).
        scene.editSize([1.8, 0.3, 0.5], for: box)
        scene.isPaused = false
        try OffscreenCheck.require(scene.isPaused && scene.penetrationHighlightIDs == [box, other] &&
                                   scene.physicsHold?.blocksResume == true,
                                   "a paused resize into another object highlights both and blocks resume")
        try await history.undo()
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty, "undoing the resize clears the hold")

        // Free, the flattened box settles on the floor at its new half height: the collider follows the size.
        scene.setFixed(false, for: box)
        for _ in 0..<480 { scene.advance(by: 1 / 120) }
        let rest = try OffscreenCheck.value(scene.workspaceObject(box)?.position.y, "read the settled box")
        try OffscreenCheck.require(abs(rest - flat.y / 2) < 0.001, "the resized box rests at \(rest) m, not \(flat.y / 2) m")

        if let modelURL {
            let imported = try await history.performAsync("导入USDZ道具") { try await scene.importModel(from: modelURL) }
            let id = try OffscreenCheck.value(imported, "import the USDZ prop to resize")
            guard case .imported(let source)? = scene.workspaceObject(id)?.kind,
                  let sourceBounds = source.rigidContact?.nodes.first?.bounds else {
                throw OffscreenCheck(step: "the imported prop has a rigid contact index")
            }
            scene.isPaused = true
            scene.editScale(2, for: id)
            guard case .imported(let doubled)? = scene.workspaceObject(id)?.kind, doubled.scale == 2,
                  let bounds = doubled.rigidContact?.nodes.first?.bounds else {
                throw OffscreenCheck(step: "a 200% scale makes a scaled model")
            }
            let parts = doubled.photoParts().parts.flatMap(\.mesh.positions)
            let extent = parts.reduce(SIMD3<Float>(repeating: -.infinity)) { simd_max($0, $1) } -
                parts.reduce(SIMD3<Float>(repeating: .infinity)) { simd_min($0, $1) }
            try OffscreenCheck.require(size(id) == source.size * 2 && bounds.upper == sourceBounds.upper * 2 &&
                                       bounds.lower == sourceBounds.lower * 2 &&
                                       simd_length(extent - source.size * 2) < 1e-4,
                                       "size, contact index and photography parts all double")
            let saved = try scene.makeProjectDocument(photography: photography)
            try OffscreenCheck.require(saved.objects.first { $0.id == id }?.scale == 2, "the document records the scale")
            let again = SceneState()
            try await again.open(JSONDecoder().decode(SceneDocument.self, from: JSONEncoder().encode(saved)))
            try OffscreenCheck.require(again.workspaceObject(id)?.size == source.size * 2, "reopen restores the scaled prop")
            try await history.undo()
            try OffscreenCheck.require(size(id) == source.size, "undo returns the prop to its imported size")
        }
        print("Object resize passed: box size row, clamp, undo and redo, reopen, paused crossing, rest height" +
              (modelURL == nil ? "" : ", imported prop scale with contact, photography and reopen"))
    }

    static func checkNamedCameraViewSelection() async throws {
        let scene = SceneState()
        let photography = PhotoBackground()
        scene.installActionHistory(photography: photography, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "install history for saved camera views")

        var framing = scene.editorCamera
        framing.observationPivot = SIMD3(0.21, 0.34, -0.17)
        scene.setViewCamera(framing)
        try OffscreenCheck.require(scene.saveCameraView(named: "前景构图"), "save a named view with its pivot")
        let view = try OffscreenCheck.value(scene.cameraViews.first, "retrieve the named view")
        var otherFraming = framing
        otherFraming.distance *= 0.75
        scene.setViewCamera(otherFraming)
        try OffscreenCheck.require(scene.applyCameraView(id: view.id) && scene.selectedCameraViewID == view.id,
                                   "mark the chosen camera view")

        let document = try scene.makeProjectDocument(photography: photography)
        let encoded = try JSONEncoder().encode(document)
        let reopened = SceneState()
        try await reopened.open(JSONDecoder().decode(SceneDocument.self, from: encoded))
        try OffscreenCheck.require(reopened.selectedCameraViewID == view.id && reopened.editorCamera == framing,
                                   "reopen the chosen view, framing and pivot")
        try await history.undo()
        try OffscreenCheck.require(scene.selectedCameraViewID == nil && scene.editorCamera == otherFraming,
                                   "undo returns to unnamed framing")
        try await history.redo()
        try OffscreenCheck.require(scene.selectedCameraViewID == view.id && scene.editorCamera == framing,
                                   "redo restores both camera and chosen name")
        print("Named camera view passed: selection, round trip, pivot, undo and redo")
    }
}
#endif
