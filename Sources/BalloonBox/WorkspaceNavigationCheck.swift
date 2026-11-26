import AppKit
import Metal
import simd

@MainActor
enum WorkspaceNavigationCheck {
    private static let right = (code: UInt16(124), characters: "\u{F703}")
    private static let up = (code: UInt16(126), characters: "\u{F700}")
    private static let plus = (code: UInt16(24), characters: "+")

    static func run(photoURL: URL?) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let state = SceneState()
        state.isPaused = true
        let photo = PhotoBackground()
        state.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(state.sceneHistory, "global action history")
        let camera = state.editorCamera
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let container = NSView(frame: frame)
        let viewport = WorkspaceARView(frame: NSRect(x: 0, y: 0, width: 620, height: 600))
        let field = NSTextField(frame: NSRect(x: 630, y: 500, width: 145, height: 26))
        field.stringValue = "42"
        container.addSubview(viewport)
        container.addSubview(field)
        window.contentView = container
        try OffscreenCheck.require(!window.isVisible, "the native test window stays offscreen")
        viewport.syncForOffscreenCheck(state)
        try OffscreenCheck.require(window.makeFirstResponder(viewport), "focus the real camera view")
        try OffscreenCheck.require(!history.canUndo, "new workspace starts with empty action history")

        try send(.keyDown, right, flags: [.numericPad, .function], in: window)
        try send(.keyDown, right, flags: [.numericPad, .function], isRepeat: true, in: window)
        try send(.keyDown, right, flags: [.numericPad, .function], isRepeat: true, in: window)
        try send(.keyUp, right, flags: [.numericPad, .function], in: window)
        let panned = state.editorCamera
        let screenRight = SIMD3<Float>(cos(camera.yaw), 0, -sin(camera.yaw))
        let points = (panned.focus - camera.focus) / camera.distance * (600 / (2 * tan(19 * .pi / 180)))
        try OffscreenCheck.require(simd_length(points - 72 * screenRight) < 0.001 && history.rows.last?.title == "平移视角",
                                   "three real key events pan the angled camera by 72 screen points")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == camera && !history.canUndo && history.canRedo,
                                   "one native Undo returns before the full key repeat")
        try menu(.redo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == panned && window.firstResponder === viewport,
                                   "native Redo restores the pan without losing viewport focus")

        try send(.keyDown, plus, flags: [.shift], in: window)
        // Shift may go up first. Closing the history action follows the physical key release.
        try send(.keyUp, (plus.code, "="), in: window)
        let zoomed = state.editorCamera
        try OffscreenCheck.require(zoomed.distance < panned.distance && zoomed.focus == panned.focus && history.rows.last?.title == "缩放视角",
                                   "zoom is a distinct action following a pan")

        try send(.keyDown, up, flags: [.numericPad, .function], in: window)
        let pannedUp = state.editorCamera
        field.selectText(nil)
        let editor = try OffscreenCheck.value(field.currentEditor() as? NSTextView, "actual field editor owns keyboard focus")
        try OffscreenCheck.require(window.firstResponder === editor && pannedUp.focus.y > zoomed.focus.y &&
                                   history.rows.last?.title == "平移视角",
                                   "releasing navigation focus commits the held pan and yields to text editing")
        try send(.keyUp, up, in: window)
        try send(.keyDown, right, flags: [.numericPad, .function], in: window)
        try send(.keyDown, (18, "1"), in: window)
        try OffscreenCheck.require(state.editorCamera == pannedUp && editor.string != "42", "arrows and typing go to text while editing")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == pannedUp && editor.string == "42", "native Undo changes the text only")
        try menu(.redo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == pannedUp && editor.string != "42", "native Redo changes the text only")

        try OffscreenCheck.require(window.makeFirstResponder(viewport), "return focus to the viewport")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == zoomed && field.stringValue != "42", "viewport Undo preserves the edited field")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == panned, "the next Undo restores the independent zoom step")
        try menu(.redo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == zoomed, "step forward to the zoom again")

        var imported = zoomed
        imported.yaw += 0.25
        state.applyViewCamera(imported, action: .importPhotoCamera)
        viewport.syncForOffscreenCheck(state)
        try OffscreenCheck.require(state.editorCamera == imported && !history.canRedo && history.rows.last?.title == "应用照片相机参数",
                                   "new camera application creates one independent action and branches history")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == zoomed, "undo of a camera proposal affects only the camera pose")
        let beforeLens = state.editorCamera
        state.applyViewFocalLength(85)
        state.applyViewFocalLength(85)
        viewport.syncForOffscreenCheck(state)
        let telephoto = state.editorCamera
        try OffscreenCheck.require(history.rows.last?.title == "调整相机视角" && telephoto.equivalentFocalLengthMM == 85,
                                   "one optical framing edit records its own action")
        try send(.keyDown, right, flags: [.numericPad, .function], in: window)
        try send(.keyUp, right, flags: [.numericPad, .function], in: window)
        let focalPixels = Float(hypot(Double(viewport.bounds.width), Double(viewport.bounds.height)) * 85 / hypot(36, 24))
        let screenShift = simd_length(state.editorCamera.focus - telephoto.focus) * focalPixels / telephoto.distance
        try OffscreenCheck.require(abs(screenShift - 24) < 0.001, "85mm camera pans the requested 24 screen points")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == telephoto, "undo only the telephoto pan")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == beforeLens, "a single undo restores the complete earlier projection")
        try menu(.redo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == telephoto, "redo restores the complete edited projection")
        viewport.syncForOffscreenCheck(state, navigationEnabled: false)
        try OffscreenCheck.require(window.firstResponder !== viewport,
                                   "photography or a blocked workspace yields the viewport's keyboard and undo focus")
        try OffscreenCheck.require(window.makeFirstResponder(nil), "focus studio photography outside a native field")
        let revision = state.viewCameraRevision
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == beforeLens && state.viewCameraRevision != revision,
                                   "studio undo restores framing and publishes a new studio render revision")
        try menu(.redo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == telephoto, "studio redo reapplies telephoto framing")
        if let photoURL { try await checkPhotoFocus(photoURL, in: window, field: field, scene: state, photo: photo, history: history) }

        state.edit("添加球体") { _ = state.add(.sphere) }
        let count = state.objects.count
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.objects.count == count - 1, "workspace shortcut reaches a non-camera edit")
        try menu(.redo, in: window, history: history)
        try OffscreenCheck.require(state.objects.count == count, "redo restores the added object")
        print("Workspace input: pan and zoom, one undo for key repeat, native field editing isolation, independent camera application")
    }

    private static func checkPhotoFocus(_ url: URL, in window: NSWindow, field: NSTextField, scene: SceneState,
                                        photo: PhotoBackground, history: ProjectActionHistory) async throws {
        let camera = scene.editorCamera
        try await photo.load(from: url, camera: camera)
        let point: SIMD2<Float> = [0.40, 0.72]
        let initial = try OffscreenCheck.value(photo.sampleEditedDepth(at: point), "read the visible original photo depth")
        let token = history.begin("涂写深度")
        try OffscreenCheck.require(photo.beginDepthStroke(.paint(value: initial * 1.2, radius: 0.02), at: point),
                                   "paint a stroke in the photo editor")
        photo.finishDepthStroke()
        history.end(token)
        let edited = photo.sampleEditedDepth(at: point)
        try OffscreenCheck.require(edited != initial, "the production brush changed the sampled depth")

        field.selectText(nil)
        let editor = try OffscreenCheck.value(field.currentEditor() as? NSTextView, "focus a field with depth editing open")
        let originalText = editor.string
        try send(.keyDown, (18, "1"), in: window)
        try OffscreenCheck.require(editor.string != originalText && WorkspaceUndoCommand.undo.perform(in: window, history: history) &&
                                   editor.string == originalText && photo.sampleEditedDepth(at: point) == edited,
                                   "native field undo takes priority over an active photo stroke history")

        try OffscreenCheck.require(window.makeFirstResponder(nil), "leave the text field for photo editing")
        try OffscreenCheck.require(!WorkspaceUndoCommand.redo.perform(in: window, history: history) &&
                                   WorkspaceUndoCommand.undo.perform(in: window, history: history) &&
                                   photo.sampleEditedDepth(at: point) == initial && scene.editorCamera == camera,
                                   "a photo-only undo restores depth without touching the camera")
        try OffscreenCheck.require(WorkspaceUndoCommand.redo.perform(in: window, history: history) &&
                                   photo.sampleEditedDepth(at: point) == edited, "redo restores the photo stroke on the global timeline")
        print("Photo editor input: focused text undo takes priority, depth undo preserves the workspace camera")
    }

    private static func send(_ type: NSEvent.EventType, _ key: (code: UInt16, characters: String),
                             flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false, in window: NSWindow) throws {
        let event = try OffscreenCheck.value(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: isRepeat, keyCode: key.code),
            "create native keyboard event")
        window.sendEvent(event)
    }

    private static func menu(_ edit: WorkspaceUndoCommand, in window: NSWindow, history: ProjectActionHistory) throws {
        try OffscreenCheck.require(edit.perform(in: window, history: history), "dispatch the standard native \(edit) action")
    }
}
