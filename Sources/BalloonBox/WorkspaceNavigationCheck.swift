#if BALLOONBOX_OFFSCREEN
import AppKit
import Metal
import RealityKit
import simd

@MainActor
enum WorkspaceNavigationCheck {
    private static let right = (code: UInt16(124), characters: "\u{F703}")
    private static let up = (code: UInt16(126), characters: "\u{F700}")
    private static let plus = (code: UInt16(24), characters: "+")

    static func run(photoURL: URL?, openBalloonURL: URL? = nil) async throws {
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
        let suiteName = "BalloonBox.Offscreen.Mouse.\(UUID().uuidString)"
        let suite = try OffscreenCheck.value(UserDefaults(suiteName: suiteName), "isolated navigation preferences")
        defer { suite.removePersistentDomain(forName: suiteName) }
        viewport.mouseNavigation = WorkspaceMouseNavigation(defaults: suite)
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
        // No other action separates the held pan from the zoom, so it continues the zoom's look-around row.
        try OffscreenCheck.require(window.firstResponder === editor && pannedUp.focus.y > zoomed.focus.y &&
                                   history.rows.map(\.title) == ["平移视角", "缩放视角"] && !history.canRedo,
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
        try OffscreenCheck.require(state.editorCamera == panned && field.stringValue != "42",
                                   "viewport Undo takes back the zoom and held pan together and preserves the edited field")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == camera, "the next Undo restores the pan recorded before Redo")
        try menu(.redo, in: window, history: history)
        try menu(.redo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == pannedUp, "step forward through the look-around again")

        var imported = pannedUp
        imported.yaw += 0.25
        state.applyViewCamera(imported, action: .importPhotoCamera)
        viewport.syncForOffscreenCheck(state)
        try OffscreenCheck.require(state.editorCamera == imported && !history.canRedo && history.rows.last?.title == "应用照片相机参数",
                                   "new camera application creates one independent action and branches history")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(state.editorCamera == pannedUp, "undo of a camera proposal affects only the camera pose")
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
        try await checkBlenderNavigation(viewport: viewport, window: window, scene: state, photo: photo, history: history, suite: suite)
        try checkWorkspaceKeys(viewport: viewport, window: window, field: field, scene: state, history: history, suite: suite)
        print("Workspace input: pan and zoom, one undo for key repeat, native field editing isolation, independent camera application")
        if let openBalloonURL { try await checkInflationHold(openBalloonURL) }
    }

    /// BX-51, as in BalloonSpace 2D: in the Blender preset, Option-left held on a running inflatable balloon pumps it and
    /// Shift-Option empties it; Shift mid-hold turns it round; release keeps the gas reached, all as one history row.
    /// Option-left from empty space still zooms, Maya's Option-left still orbits, and paused nothing is pumped.
    private static func checkInflationHold(_ url: URL) async throws {
        let balloon = try await OpenBalloon.load(from: url)
        let scene = SceneState()
        scene.isPaused = true
        scene.installActionHistory(photography: PhotoBackground(), panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "action history for the inflation hold")
        let id = scene.placeOpenBalloon(balloon)
        let placed = try OffscreenCheck.value(scene.workspaceObject(id), "placed inflatable balloon")
        let normal = try OffscreenCheck.value(placed.inflation, "placed balloon's gas")
        // Aim at the middle of the drawn Normal wall, which the viewport's picking box follows.
        let mesh = try OffscreenCheck.value(balloon.mesh(air: normal.air), "Normal wall mesh")
        let lower = mesh.positions.reduce(SIMD3<Float>(repeating: .infinity)) { simd_min($0, $1) }
        let upper = mesh.positions.reduce(SIMD3<Float>(repeating: -.infinity)) { simd_max($0, $1) }
        let middle = placed.position + (lower + upper) / 2
        var camera = scene.editorCamera
        camera.focus = middle
        camera.distance = simd_reduce_max(upper - lower) * 4
        camera.observationPivot = nil
        scene.setViewCamera(camera)
        let frame = NSRect(x: 0, y: 0, width: 620, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let viewport = WorkspaceARView(frame: frame)
        let suiteName = "BalloonBox.Offscreen.Inflate.\(UUID().uuidString)"
        let suite = try OffscreenCheck.value(UserDefaults(suiteName: suiteName), "isolated navigation preferences")
        defer { suite.removePersistentDomain(forName: suiteName) }
        viewport.mouseNavigation = WorkspaceMouseNavigation(defaults: suite)
        window.contentView = viewport
        viewport.syncForOffscreenCheck(scene)
        viewport.layoutSubtreeIfNeeded()
        try OffscreenCheck.require(window.makeFirstResponder(viewport) && !history.canUndo, "focus a fresh viewport")
        let onBalloon = try OffscreenCheck.value(viewport.project(middle), "project the inflatable balloon")
        let maximum = balloon.air(at: .max), empty = balloon.air(at: .deflated)
        func gas() -> SceneObject.Inflation? { scene.workspaceObject(id)?.inflation }
        func run(_ seconds: Double) { for _ in 0..<Int(seconds * 60) { scene.advance(by: 1.0 / 60) } }
        func press(_ flags: NSEvent.ModifierFlags, at point: CGPoint) throws {
            try pointer(.leftMouseDown, at: point, flags: flags, viewport: viewport, window: window)
        }
        func release(_ flags: NSEvent.ModifierFlags, at point: CGPoint) throws {
            try pointer(.leftMouseUp, at: point, flags: flags, viewport: viewport, window: window)
        }
        func modifiers(_ flags: NSEvent.ModifierFlags) throws {
            let event = try OffscreenCheck.value(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56), "create native Shift change")
            viewport.flagsChanged(with: event)
        }

        scene.isPaused = false
        let row = history.cursor
        try press(.option, at: onBalloon)
        try OffscreenCheck.require(gas()?.target == maximum, "Option-left on the balloon heads its gas for MAX")
        run(0.5)
        let pumped = try OffscreenCheck.value(gas(), "pumped gas")
        try OffscreenCheck.require(pumped.air > normal.air, "holding the button pumps gas in")
        try modifiers([.option, .shift])
        try OffscreenCheck.require(gas()?.target == empty, "pressing Shift mid-hold turns to emptying")
        // Moving the pointer while held neither zooms nor stops the hold.
        try pointer(.leftMouseDragged, at: CGPoint(x: onBalloon.x + 40, y: onBalloon.y + 40), flags: [.option, .shift],
                    viewport: viewport, window: window)
        run(0.25)
        let emptied = try OffscreenCheck.value(gas(), "emptied gas")
        try OffscreenCheck.require(emptied.air < pumped.air && emptied.target == empty && scene.editorCamera == camera,
                                   "the held balloon lets gas out, and the camera stays put")
        try modifiers(.option)
        try OffscreenCheck.require(gas()?.target == maximum, "releasing Shift mid-hold pumps again")
        try release(.option, at: onBalloon)
        let released = try OffscreenCheck.value(gas(), "released gas")
        try OffscreenCheck.require(released.target == released.air && history.cursor == row + 1 &&
                                   history.rows.last?.title == "充气", "release stops at the gas reached, as one 充气 row")
        run(0.25)
        try OffscreenCheck.require(gas()?.air == released.air, "nothing moves the gas after release")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(gas() == normal, "one undo restores the gas from before the hold")

        try press([.option, .shift], at: onBalloon)
        run(0.25)
        try release([.option, .shift], at: onBalloon)
        let deflated = try OffscreenCheck.value(gas(), "deflated gas")
        try OffscreenCheck.require(deflated.air < normal.air && deflated.target == deflated.air &&
                                   history.rows.last?.title == "放气", "Shift-Option-left held lets gas out as one 放气 row")
        try menu(.undo, in: window, history: history)

        // Undo while the button is still down ends the hold; the late release does nothing.
        try press(.option, at: onBalloon)
        run(0.25)
        try menu(.undo, in: window, history: history)
        try release(.option, at: onBalloon)
        run(0.25)
        try OffscreenCheck.require(gas() == normal && !history.canUndo, "Undo mid-hold takes back the whole hold")

        scene.isPaused = true
        try press(.option, at: onBalloon)
        try release(.option, at: onBalloon)
        try OffscreenCheck.require(gas() == normal && !history.canUndo, "paused, an Option-click on the balloon changes nothing")

        // Started on empty space, an Option drag zooms even when it ends over the balloon.
        let up: CGFloat = viewport.isFlipped ? -1 : 1
        let away = CGPoint(x: onBalloon.x - 30, y: onBalloon.y - 90 * up)
        let beforeZoom = scene.editorCamera
        try press(.option, at: away)
        try pointer(.leftMouseDragged, at: CGPoint(x: away.x, y: away.y + 45 * up), flags: .option, viewport: viewport, window: window)
        try pointer(.leftMouseDragged, at: onBalloon, flags: .option, viewport: viewport, window: window)
        try release(.option, at: onBalloon)
        try OffscreenCheck.require(scene.editorCamera.distance < beforeZoom.distance && gas() == normal &&
                                   history.rows.last?.title == WorkspaceCameraAction.zoom.rawValue,
                                   "Option-left from empty space zooms across the balloon and leaves its gas alone")
        try menu(.undo, in: window, history: history)
        viewport.syncForOffscreenCheck(scene)

        scene.isPaused = false
        viewport.mouseNavigation.select(.maya)
        let beforeOrbit = scene.editorCamera
        let side = CGPoint(x: onBalloon.x + 30, y: onBalloon.y)
        try press(.option, at: onBalloon)
        try pointer(.leftMouseDragged, at: side, flags: .option, viewport: viewport, window: window)
        try release(.option, at: side)
        try OffscreenCheck.require(scene.editorCamera.yaw != beforeOrbit.yaw && gas()?.target == normal.target,
                                   "Maya's Option-left on the balloon still orbits without pumping")
        scene.isPaused = true
        let litres = RoundOpenInflationControls.litres
        print("Option-left inflation hold (BX-51): \(litres(normal.air)) pumped to \(litres(pumped.air)), Shift turned it down to \(litres(emptied.air)), one row; Shift-Option empties; Undo mid-hold, paused click, empty-space zoom and Maya orbit pass.")
    }

    private static func checkWorkspaceKeys(viewport: WorkspaceARView, window: NSWindow, field: NSTextField,
                                           scene: SceneState, history: ProjectActionHistory, suite: UserDefaults) throws {
        let keyG = (code: UInt16(5), characters: "g")
        let keyR = (code: UInt16(15), characters: "r")
        let keyF = (code: UInt16(3), characters: "f")
        let keyP = (code: UInt16(35), characters: "p")
        let keypadPeriod = (code: UInt16(65), characters: ".")
        let keypadFour = (code: UInt16(86), characters: "4")
        let rowFour = (code: UInt16(21), characters: "4")
        let delete = (code: UInt16(51), characters: "\u{7F}")
        let keys = WorkspaceKeyboardNavigation(defaults: suite)
        viewport.keyboardNavigation = keys
        try OffscreenCheck.require(keys.label(for: .frameSelected) == "数字键盘 . / F" && keys.label(for: .moveTool) == "G" &&
                                   keys.label(for: .rotateTool) == "R" && keys.label(for: .togglePhysics) == "P" &&
                                   keys.label(for: .orbitLeft) == "数字键盘 4", "the settings list the default workspace keys")
        let balloon = try OffscreenCheck.value(scene.objects.first(where: \.isBalloon), "balloon for workspace keys")
        scene.selection = balloon.id
        viewport.syncForOffscreenCheck(scene)
        try OffscreenCheck.require(window.makeFirstResponder(viewport) && scene.transformTool == .move,
                                   "focus the viewport with the move tool")
        try OffscreenCheck.require(viewport.isAccessibilityElement() && viewport.accessibilityLabel() == "场景视口" &&
                                   (viewport.accessibilityValue() as? String)?.contains("「\(balloon.name)」") == true,
                                   "VoiceOver reads the focused viewport with the selected object's name")
        func press(_ key: (code: UInt16, characters: String), flags: NSEvent.ModifierFlags = []) throws {
            try send(.keyDown, key, flags: flags, in: window)
            try send(.keyDown, key, flags: flags, isRepeat: true, in: window)
            try send(.keyUp, key, flags: flags, in: window)
        }

        let toolRow = history.cursor
        try press(keyR)
        try OffscreenCheck.require(scene.transformTool == .rotate && history.cursor == toolRow + 1 &&
                                   history.rows.last?.title == "切换至旋转工具", "a held R chooses the rotate tool once")
        try press(keyG)
        try OffscreenCheck.require(scene.transformTool == .move && history.cursor == toolRow + 2, "G returns to the move tool")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(scene.transformTool == .rotate, "undo the G tool change")
        try menu(.redo, in: window, history: history)
        try OffscreenCheck.require(scene.transformTool == .move, "redo the G tool change")

        field.selectText(nil)
        let editor = try OffscreenCheck.value(field.currentEditor() as? NSTextView, "type into a focused field")
        let typed = editor.string
        let paused = scene.isPaused
        let camera = scene.editorCamera
        for key in [keyR, keyP, keyF] { try send(.keyDown, key, in: window) }
        try OffscreenCheck.require(scene.transformTool == .move && scene.isPaused == paused && scene.editorCamera == camera &&
                                   editor.string != typed && history.cursor == toolRow + 2,
                                   "R, P and F type into a focused text field without workspace commands")
        try OffscreenCheck.require(window.makeFirstResponder(viewport), "return focus to the viewport for workspace keys")

        var away = scene.editorCamera
        away.focus = balloon.position + SIMD3<Float>(1.5, 0.4, 0)
        scene.setViewCamera(away)
        viewport.syncForOffscreenCheck(scene)
        let frameKeys: [((code: UInt16, characters: String), NSEvent.ModifierFlags)] = [(keypadPeriod, .numericPad), (keyF, [])]
        for (key, flags) in frameKeys {
            let row = history.cursor
            try press(key, flags: flags)
            try OffscreenCheck.require(scene.editorCamera.focus == balloon.position && history.cursor == row + 1 &&
                                       history.rows.last?.title == WorkspaceCameraAction.frame.rawValue,
                                       "\(flags.isEmpty ? "" : "keypad ")\(key.characters) frames the selection in one step")
            try menu(.undo, in: window, history: history)
            try OffscreenCheck.require(scene.editorCamera == away, "undo framing by key")
            viewport.syncForOffscreenCheck(scene)
        }

        try send(.keyDown, rowFour, in: window)
        try send(.keyUp, rowFour, in: window)
        try OffscreenCheck.require(scene.editorCamera == away, "the number row 4 leaves the camera alone")
        try press(keypadFour, flags: .numericPad)
        let orbited = scene.editorCamera
        try OffscreenCheck.require(orbited.yaw != away.yaw && orbited.focus == away.focus && orbited.distance == away.distance &&
                                   history.rows.last?.title == WorkspaceCameraAction.orbit.rawValue, "keypad 4 orbits as in Blender")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(scene.editorCamera == away, "undo the keypad orbit")
        viewport.syncForOffscreenCheck(scene)

        try OffscreenCheck.require(scene.canTogglePhysicsPaused, "the check scene can switch physics")
        try press(keyP)
        try OffscreenCheck.require(scene.isPaused == !paused && history.rows.last?.title == (paused ? "继续物理" : "暂停物理"),
                                   "a held P switches physics once")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(scene.isPaused == paused, "undo the physics switch")

        let box = scene.add(.box)
        let sphere = scene.add(.sphere)
        scene.setPosition([1.4, 0.3, 0.9], for: box)
        scene.setPosition([-1.4, 0.3, 0.9], for: sphere)
        scene.selectWorkspaceRows([box, sphere])
        viewport.syncForOffscreenCheck(scene)
        let objects = scene.workspaceObjects.count
        let removalRow = history.cursor
        try send(.keyDown, delete, in: window)
        try send(.keyDown, delete, isRepeat: true, in: window)
        try send(.keyUp, delete, in: window)
        try OffscreenCheck.require(scene.workspaceObject(box) == nil && scene.workspaceObject(sphere) == nil &&
                                   scene.workspaceObjects.count == objects - 2 && history.cursor == removalRow + 1,
                                   "Delete in the viewport removes the whole selection in one step")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(scene.workspaceObject(box) != nil && scene.workspaceObject(sphere) != nil &&
                                   scene.listSelectionIDs == [box, sphere], "one undo restores both objects and the selection")

        try keys.setShortcut(.init("t"), for: .moveTool)
        let refused = (try? keys.setShortcut(.init("r"), for: .togglePhysics)) == nil
        try OffscreenCheck.require(refused && WorkspaceKeyboardNavigation(defaults: suite).label(for: .moveTool) == "T",
                                   "a rebound key persists and a key owned by another action is refused")
        scene.selection = balloon.id
        viewport.syncForOffscreenCheck(scene)
        try press(keyR)
        try press(keyG)
        try OffscreenCheck.require(scene.transformTool == .rotate, "the replaced G no longer chooses a tool")
        try press((17, "t"))
        try OffscreenCheck.require(scene.transformTool == .move, "the rebound T chooses the move tool")
        keys.restoreDefaults()

        viewport.viewPreferences = suite
        viewport.syncForOffscreenCheck(scene)
        try OffscreenCheck.require(viewport.offscreenShowsOverlays && keys.label(for: .toggleDrawingReference) == "⌥⇧Z",
                                   "the workspace starts with its ground, grid and handles")
        let placed = scene.workspaceObjects
        let framing = scene.editorCamera
        let referenceRow = history.cursor
        let overlaysKey = (code: UInt16(6), characters: "Z")
        try press(overlaysKey, flags: [.option, .shift])
        viewport.syncForOffscreenCheck(scene)
        try OffscreenCheck.require(suite.bool(forKey: SceneViewport.drawingReferencePreference) && !viewport.offscreenShowsOverlays &&
                                   viewport.offscreenEntity(balloon.id)?.isEnabledInHierarchy == true &&
                                   scene.workspaceObjects == placed && scene.editorCamera == framing && history.cursor == referenceRow,
                                   "a held Shift-Option-Z hides the overlays once and leaves models, scene, camera and history alone")
        try press(overlaysKey, flags: [.option, .shift])
        viewport.syncForOffscreenCheck(scene)
        try OffscreenCheck.require(!suite.bool(forKey: SceneViewport.drawingReferencePreference) && viewport.offscreenShowsOverlays,
                                   "Shift-Option-Z shows the overlays again")
        viewport.viewPreferences = .standard
        print("Workspace keys: G/R tools, keypad period and F framing, keypad orbit, P physics, viewport Delete of a multi-selection, field isolation, rebinding, Shift-Option-Z drawing reference view")
    }

    private enum CameraMotion { case orbit, pan, zoom }

    private static func checkBlenderNavigation(viewport: WorkspaceARView, window: NSWindow, scene: SceneState,
                                               photo: PhotoBackground, history: ProjectActionHistory, suite: UserDefaults) async throws {
        let balloon = try OffscreenCheck.value(scene.objects.first(where: \.isBalloon), "initial balloon for a real move handle")
        scene.selection = balloon.id
        var initial = scene.editorCamera
        initial.focus = balloon.position
        initial.distance = 5
        initial.observationPivot = nil
        scene.setViewCamera(initial)
        photo.showsPreview = false
        if photo.needsDepthScale {
            try OffscreenCheck.require(photo.selectReference(at: [0.42, 0.68]) && photo.alignDepth(referenceMetres: 1),
                                       "register the original relative photo depth at a valid sample")
        }
        let fixedPhoto = try photo.makeDocumentPhotography()
        let fixedCamera = photo.camera
        let fixedDepth = photo.sampleEditedDepth(at: [0.40, 0.72])
        let projectedBefore = fixedPhoto == nil ? nil : try await registrationPoint(balloon.position, scene: scene, photo: photo)
        viewport.syncForOffscreenCheck(scene)
        viewport.layoutSubtreeIfNeeded()
        try OffscreenCheck.require(window.makeFirstResponder(viewport) && initial.equivalentFocalLengthMM == 85,
                                   "begin pointer navigation in the actual 85mm workspace view")

        func checkEdit(_ description: String, _ motion: CameraMotion, title: WorkspaceCameraAction? = nil, _ action: () async throws -> Void) async throws {
            let before = scene.editorCamera
            let start = history.cursor
            try await action()
            let after = scene.editorCamera
            let turned = before.yaw != after.yaw || before.tilt != after.tilt
            let translated = before.focus != after.focus
            let nearer = after.distance < before.distance
            let matches: Bool = switch motion {
            case .orbit: turned && !translated && after.distance == before.distance
            case .pan: !turned && translated && after.distance == before.distance
            case .zoom: !turned && !translated && nearer
            }
            try OffscreenCheck.require(matches && after.equivalentFocalLengthMM == before.equivalentFocalLengthMM &&
                                       history.cursor == start + 1 && history.rows.count == history.cursor &&
                                       (title == nil || history.rows.last?.title == title?.rawValue) &&
                                       scene.workspaceObject(balloon.id) == balloon && scene.selection == balloon.id,
                                       "\(description) makes the expected camera move and precisely one history item")
            try menu(.undo, in: window, history: history)
            try OffscreenCheck.require(scene.editorCamera == before && history.cursor == start, "undo all packets of \(description)")
            try menu(.redo, in: window, history: history)
            try OffscreenCheck.require(scene.editorCamera == after, "redo the exact endpoint of \(description)")
            viewport.syncForOffscreenCheck(scene)
        }

        func mouseDrag(_ button: Int, _ downFlags: NSEvent.ModifierFlags,
                       continuedFlags: NSEvent.ModifierFlags? = nil, at start: CGPoint = CGPoint(x: 290, y: 245)) throws {
            let types: (NSEvent.EventType, NSEvent.EventType, NSEvent.EventType) = switch button {
            case 0: (.leftMouseDown, .leftMouseDragged, .leftMouseUp)
            case 1: (.rightMouseDown, .rightMouseDragged, .rightMouseUp)
            default: (.otherMouseDown, .otherMouseDragged, .otherMouseUp)
            }
            let up: CGFloat = viewport.isFlipped ? -1 : 1
            func sendMouse(_ type: NSEvent.EventType, _ dx: CGFloat, _ dy: CGFloat, _ flags: NSEvent.ModifierFlags) throws {
                let point = CGPoint(x: start.x + dx, y: start.y + dy * up)
                try pointer(type, button: button, at: point, flags: flags, viewport: viewport, window: window)
            }
            try sendMouse(types.0, 0, 0, downFlags)
            try sendMouse(types.1, 17, 11, downFlags)
            try sendMouse(types.1, 35, 18, continuedFlags ?? downFlags)
            try sendMouse(types.2, 35, 18, continuedFlags ?? downFlags)
        }
        try await checkEdit("ordinary middle drag", .orbit, title: .orbit) { try mouseDrag(2, [], continuedFlags: [.shift]) }
        try await checkEdit("Shift-middle drag", .pan, title: .pan) { try mouseDrag(2, [.shift], continuedFlags: []) }
        try await checkEdit("Control-middle drag", .zoom, title: .zoom) { try mouseDrag(2, [.control], continuedFlags: []) }
        let bindings = viewport.mouseNavigation
        let initialMap = bindings.active
        func delegatesMiddle(_ flags: [NSEvent.ModifierFlags]) -> Bool {
            flags.allSatisfy { bindings.action(buttonNumber: 2, modifiers: $0) == bindings.action(buttonNumber: 3, modifiers: $0) }
        }
        try OffscreenCheck.require(bindings.preset == .blender && delegatesMiddle([[], .shift, .control]),
                                   "Mouse 4 shares all Blender middle-button bindings")
        try await checkEdit("Mouse 4 on Blender Shift-pan", .pan, title: .pan) { try mouseDrag(3, .shift) }
        let sphere = try OffscreenCheck.value(scene.objects.first(where: { $0.kind == .sphere }), "an unselected sphere")
        func spherePoint() throws -> CGPoint {
            try OffscreenCheck.value(viewport.project(sphere.position), "project an unselected object for mouse input")
        }

        // BX-45: Blender's Shift-left pans and Option-left zooms, but only once the pointer moves.
        typealias Chord = WorkspaceMouseNavigation.Chord
        try OffscreenCheck.require(bindings.action(buttonNumber: 0, modifiers: .shift) == nil &&
                                   bindings.action(buttonNumber: 0, modifiers: .option) == nil &&
                                   bindings.action(for: Chord(button: .left, modifiers: .shift)) == .pan &&
                                   bindings.action(for: Chord(button: .left, modifiers: .option)) == .zoom &&
                                   bindings.leftDragAction(modifiers: .control) == nil &&
                                   bindings.leftDragAction(modifiers: [.shift, .option]) == nil,
                                   "Blender's Shift- and Option-left wait for a drag; Control-left stays the context click")
        try await checkEdit("Blender Shift-left drag starting on another object", .pan, title: .pan) {
            try mouseDrag(0, .shift, continuedFlags: [], at: spherePoint())
        }
        try await checkEdit("Blender Option-left drag upward, Shift pressed mid-drag", .zoom, title: .zoom) {
            try mouseDrag(0, .option, continuedFlags: [.option, .shift], at: spherePoint())
        }
        let clickCamera = scene.editorCamera
        let clickPoint = try spherePoint()
        try pointer(.leftMouseDown, at: clickPoint, flags: .shift, viewport: viewport, window: window)
        try pointer(.leftMouseDragged, at: CGPoint(x: clickPoint.x + 2, y: clickPoint.y), flags: .shift, viewport: viewport, window: window)
        try pointer(.leftMouseUp, at: CGPoint(x: clickPoint.x + 2, y: clickPoint.y), flags: .shift, viewport: viewport, window: window)
        try OffscreenCheck.require(scene.selection == sphere.id && scene.editorCamera == clickCamera &&
                                   scene.workspaceObject(sphere.id) == sphere,
                                   "a Shift-click that stays under the drag threshold selects the object as before")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(scene.selection == balloon.id, "undo the Shift-click selection")
        viewport.syncForOffscreenCheck(scene)

        let unbound = ForwardedButtons()
        let next = viewport.nextResponder
        viewport.nextResponder = unbound
        defer { if viewport.nextResponder === unbound { viewport.nextResponder = next } }
        let beforeUnbound = scene.editorCamera
        let unboundRow = history.cursor
        try mouseDrag(4, [])
        viewport.nextResponder = next
        try OffscreenCheck.require(bindings.action(buttonNumber: 4, modifiers: []) == nil &&
                                   scene.editorCamera == beforeUnbound && history.cursor == unboundRow &&
                                   unbound.buttons == [4, 4, 4, 4], "physical button 4 forwards its entire unbound event sequence")

        bindings.select(.maya)
        try OffscreenCheck.require(delegatesMiddle([[], .option, .shift, .control]), "Mouse 4 also follows Maya's middle-button modifiers")
        try OffscreenCheck.require(bindings.leftDragAction(modifiers: .shift) == nil &&
                                   bindings.action(buttonNumber: 0, modifiers: .option) == .orbit,
                                   "Maya keeps its own Option-left orbit and has no Shift-left pan")
        try await checkEdit("Maya Option-left above the other object", .orbit, title: .orbit) {
            try mouseDrag(0, .option, at: spherePoint())
        }
        try await checkEdit("Maya Option-middle", .pan, title: .pan) { try mouseDrag(2, .option, at: spherePoint()) }
        try await checkEdit("Maya Option-Mouse 4", .pan, title: .pan) { try mouseDrag(3, .option, at: spherePoint()) }
        try await checkEdit("Maya Option-right", .zoom, title: .zoom) { try mouseDrag(1, .option, at: spherePoint()) }
        var custom = bindings.custom
        custom[.orbit] = .init(button: .middle, modifiers: [.shift, .option])
        try bindings.setCustom(custom)
        try OffscreenCheck.require(WorkspaceMouseNavigation(defaults: suite).preset == .custom &&
                                   WorkspaceMouseNavigation(defaults: suite).action(buttonNumber: 3, modifiers: [.shift, .option]) == .orbit,
                                   "reopen the custom middle modifier and use it on Mouse 4")
        try await checkEdit("custom Shift-Option-Mouse 4", .orbit, title: .orbit) { try mouseDrag(3, [.shift, .option]) }
        let customCamera = scene.editorCamera
        let customObjects = scene.workspaceObjects
        let customCursor = history.cursor
        try mouseDrag(0, .option, continuedFlags: [], at: spherePoint())
        try OffscreenCheck.require(scene.editorCamera == customCamera && scene.workspaceObjects == customObjects &&
                                   scene.selection == balloon.id && history.cursor == customCursor,
                                   "the old Maya Option-left chord cannot select, move or orbit in the custom preset")
        custom[.orbit] = .init(button: .left, modifiers: .option)
        try bindings.setCustom(custom)
        try await checkEdit("custom Option-left over an unselected object", .orbit, title: .orbit) {
            try mouseDrag(0, .option, at: spherePoint())
        }
        bindings.restoreDefaults()
        let restored = WorkspaceMouseNavigation(defaults: suite)
        try OffscreenCheck.require(restored.preset == .blender && restored.active == initialMap,
                                   "restoring defaults persists the original Blender bindings")

        try await checkEdit("a burst of mouse-wheel ticks", .zoom) {
            let cursor = history.cursor
            for _ in 0..<3 { try scroll(viewport, units: .line, vertical: 1) }
            // A physical wheel supplies no phase. Wait for the product's real end-of-burst timer.
            for _ in 0..<30 where history.cursor == cursor { try await Task.sleep(for: .milliseconds(50)) }
        }

        func trackpad(_ flags: CGEventFlags = []) throws {
            try scroll(viewport, units: .pixel, vertical: 3, horizontal: 5, phase: .began, flags: flags)
            try scroll(viewport, units: .pixel, vertical: 6, horizontal: 8, phase: .changed, flags: flags)
            try scroll(viewport, units: .pixel, vertical: 0, phase: .ended, flags: flags)
            try scroll(viewport, units: .pixel, vertical: 2, horizontal: 4, momentum: .begin, flags: flags)
            try scroll(viewport, units: .pixel, vertical: 0, momentum: .end, flags: flags)
        }
        try await checkEdit("two-finger orbit including momentum", .orbit) { try trackpad() }
        try await checkEdit("Shift two-finger pan including momentum", .pan) { try trackpad(.maskShift) }
        try await checkEdit("Control two-finger zoom", .zoom) { try trackpad(.maskControl) }
        try await checkEdit("pinch packets through the magnification handler", .zoom) {
            viewport.handleMagnification(0.05, phase: .began)
            let pinched = scene.editorCamera
            try scroll(viewport, units: .pixel, vertical: 9, horizontal: 7, momentum: .begin)
            try OffscreenCheck.require(scene.editorCamera == pinched, "late two-finger momentum yields to the new pinch")
            viewport.handleMagnification(0.07, phase: .changed)
            viewport.handleMagnification(0, phase: .ended)
        }

        let beforeHandle = scene.editorCamera
        let beforeHandleRow = history.cursor
        // Aim close to the tip of the visible Y handle, above the selected balloon.
        let handleWorld = balloon.position + SIMD3<Float>(0, simd_reduce_max(balloon.size) * 0.70, 0)
        let handle = try OffscreenCheck.value(viewport.project(handleWorld), "project the balloon's visible Y move handle")
        let end = CGPoint(x: handle.x, y: handle.y + 24)
        try pointer(.leftMouseDown, at: handle, viewport: viewport, window: window)
        try pointer(.leftMouseDragged, at: end, viewport: viewport, window: window)
        try pointer(.leftMouseUp, at: end, viewport: viewport, window: window)
        let moved = try OffscreenCheck.value(scene.selectedObject, "moved balloon")
        try OffscreenCheck.require(moved.id == balloon.id && moved.position.x == balloon.position.x &&
                                   moved.position.z == balloon.position.z && moved.position.y != balloon.position.y &&
                                   scene.editorCamera == beforeHandle && history.cursor == beforeHandleRow + 1,
                                   "left dragging the visible Y handle still moves only the selected object's Y coordinate")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(scene.workspaceObject(balloon.id) == balloon, "undo the left-handle move")
        viewport.syncForOffscreenCheck(scene)
        for flags: NSEvent.ModifierFlags in [.option, .shift] {
            let row = history.cursor
            try pointer(.leftMouseDown, at: handle, flags: flags, viewport: viewport, window: window)
            try pointer(.leftMouseDragged, at: end, flags: flags, viewport: viewport, window: window)
            try pointer(.leftMouseUp, at: end, flags: flags, viewport: viewport, window: window)
            let dragged = try OffscreenCheck.value(scene.selectedObject, "balloon after a modified handle drag")
            try OffscreenCheck.require(dragged.id == balloon.id && dragged.position.y != balloon.position.y &&
                                       dragged.position.x == balloon.position.x && scene.editorCamera == beforeHandle &&
                                       history.cursor == row + 1,
                                       "a \(flags == .option ? "Option" : "Shift")-left drag that starts on the Y handle still moves the handle, not the camera")
            try menu(.undo, in: window, history: history)
            try OffscreenCheck.require(scene.workspaceObject(balloon.id) == balloon, "undo the modified handle drag")
            viewport.syncForOffscreenCheck(scene)
        }

        let size = viewport.bounds.size
        let beforeDisabledMenu = history.cursor
        try OffscreenCheck.require(!WorkspaceNavigationCommand.orbitLeft.perform(in: scene, viewportSize: size, navigationEnabled: false) &&
                                   history.cursor == beforeDisabledMenu, "disabled navigation menu leaves history alone")
        try await checkEdit("menu orbit", .orbit) {
            try OffscreenCheck.require(WorkspaceNavigationCommand.orbitLeft.perform(in: scene, viewportSize: size, navigationEnabled: true),
                                       "run the displayed orbit command")
        }
        try await checkEdit("menu pan", .pan) {
            try OffscreenCheck.require(WorkspaceNavigationCommand.panRight.perform(in: scene, viewportSize: size, navigationEnabled: true),
                                       "run the displayed pan command")
        }
        try await checkEdit("menu zoom", .zoom) {
            try OffscreenCheck.require(WorkspaceNavigationCommand.zoomIn.perform(in: scene, viewportSize: size, navigationEnabled: true),
                                       "run the displayed zoom command")
        }
        let beforeFrame = scene.editorCamera
        let beforeFrameRow = history.cursor
        try OffscreenCheck.require(WorkspaceNavigationCommand.frameSelected.perform(in: scene, viewportSize: size, navigationEnabled: true) &&
                                   scene.editorCamera.focus == balloon.position &&
                                   scene.editorCamera.equivalentFocalLengthMM == beforeFrame.equivalentFocalLengthMM &&
                                   history.cursor == beforeFrameRow + 1, "frame the selected balloon from the menu in one step")
        try menu(.undo, in: window, history: history)
        try OffscreenCheck.require(scene.editorCamera == beforeFrame, "undo Frame Selected without changing focal length")
        scene.selection = nil
        try OffscreenCheck.require(!WorkspaceNavigationCommand.frameSelected.perform(in: scene, viewportSize: size, navigationEnabled: true) &&
                                   history.cursor == beforeFrameRow && history.canRedo, "no selected object leaves the Frame Selected redo available")
        scene.selection = balloon.id
        if let fixedPhoto {
            let after = try photo.makeDocumentPhotography()
            try OffscreenCheck.require(after == fixedPhoto && photo.camera == fixedCamera &&
                                       photo.sampleEditedDepth(at: [0.40, 0.72]) == fixedDepth && !window.isVisible,
                                       "navigation preserves the fixed photographic camera, source, depth registration and edited sample")
            photo.showsPreview = true
            let returned = try await registrationPoint(balloon.position, scene: scene, photo: photo)
            try OffscreenCheck.require(returned == projectedBefore, "return to the identical projected subject pixel and composited foreground depth")
            print("Fixed photo \(fixedPhoto.resource.filename): subject pixel \(returned.pixel), composited depth \(returned.depth) scene metres, unchanged after returning to the preview")
            photo.showsPreview = false
        }
        print("Mouse navigation passed Blender (incl. Shift/Option-left drags, Shift-click threshold, handle priority), Maya, custom bindings, Mouse 4, Mouse 5 forwarding and isolated preferences.")
        print("Wheel, two-finger phases and momentum, pinch handler, left Y handle and Frame Selected passed at 85mm equivalent.")
    }

    private struct RegistrationPoint: Equatable {
        let pixel: SIMD2<Double>
        let depth: Float
    }

    private static func registrationPoint(_ subject: SIMD3<Float>, scene: SceneState, photo: PhotoBackground) async throws -> RegistrationPoint {
        let frame = try await photo.render(objects: scene.objects, longestEdge: 96, mode: .preview, workspaceCamera: scene.editorCamera)
        let geometry = try OffscreenCheck.value(frame.cameraGeometry, "read the real preview camera")
        let depth = try OffscreenCheck.value(frame.depth, "read the actual nearest-depth buffer")
        let point = geometry.viewPoint(SIMD3<Double>(subject) - geometry.eye)
        let pixel = geometry.project(point)
        try OffscreenCheck.require(point.z > PhotoCameraGeometry.nearDepth &&
                                   pixel.x >= 0 && pixel.x < Double(depth.width) && pixel.y >= 0 && pixel.y < Double(depth.height),
                                   "a point on the selected subject projects inside the preview")
        let sample = depth.metres[Int(pixel.y) * depth.width + Int(pixel.x)]
        try OffscreenCheck.require(sample.isFinite && sample > 0, "the projected pixel has a finite visible depth")
        return RegistrationPoint(pixel: pixel, depth: sample)
    }

    private final class ForwardedButtons: NSResponder {
        var buttons: [Int] = []
        override func otherMouseDown(with event: NSEvent) { buttons.append(event.buttonNumber) }
        override func otherMouseDragged(with event: NSEvent) { buttons.append(event.buttonNumber) }
        override func otherMouseUp(with event: NSEvent) { buttons.append(event.buttonNumber) }
    }

    private static func pointer(_ type: NSEvent.EventType, button: Int = 0, at point: CGPoint,
                                flags: NSEvent.ModifierFlags = [], viewport: WorkspaceARView, window: NSWindow) throws {
        let source = try OffscreenCheck.value(NSEvent.mouseEvent(with: type, location: viewport.convert(point, to: nil), modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 0), "create native pointer event")
        let cg = try OffscreenCheck.value(source.cgEvent, "native mouse event backing")
        cg.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        let event = try OffscreenCheck.value(NSEvent(cgEvent: cg), "native mouse event with its physical button number")
        try OffscreenCheck.require(event.buttonNumber == button && event.type == type, "preserve the actual button and event type")
        switch type {
        case .leftMouseDown: viewport.mouseDown(with: event)
        case .leftMouseDragged: viewport.mouseDragged(with: event)
        case .leftMouseUp: viewport.mouseUp(with: event)
        case .rightMouseDown: viewport.rightMouseDown(with: event)
        case .rightMouseDragged: viewport.rightMouseDragged(with: event)
        case .rightMouseUp: viewport.rightMouseUp(with: event)
        case .otherMouseDown: viewport.otherMouseDown(with: event)
        case .otherMouseDragged: viewport.otherMouseDragged(with: event)
        case .otherMouseUp: viewport.otherMouseUp(with: event)
        default: throw OffscreenCheck(step: "unsupported pointer event")
        }
    }

    private static func scroll(_ viewport: WorkspaceARView, units: CGScrollEventUnit, vertical: Int32, horizontal: Int32 = 0,
                               phase: CGScrollPhase? = nil, momentum: CGMomentumScrollPhase? = nil, flags: CGEventFlags = []) throws {
        let cg = try OffscreenCheck.value(CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2,
            wheel1: vertical, wheel2: horizontal, wheel3: 0), "create native wheel event")
        cg.flags = flags
        if let phase { cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
        if let momentum { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue)) }
        let event = try OffscreenCheck.value(NSEvent(cgEvent: cg), "native scroll wheel from Core Graphics")
        try OffscreenCheck.require(event.type == .scrollWheel && event.hasPreciseScrollingDeltas == (units == .pixel) &&
                                   (!event.phase.isEmpty) == (phase != nil) && (!event.momentumPhase.isEmpty) == (momentum != nil),
                                   "deliver the requested native device precision, phase and momentum")
        viewport.scrollWheel(with: event)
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
#endif
