#if BALLOONBOX_OFFSCREEN
import AppKit

@MainActor
enum WorkspacePanelHistoryCheck {
    private final class FocusView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    static func run() async throws {
        _ = NSApplication.shared
        func pane(_ view: NSView = NSView()) -> NSViewController {
            let controller = NSViewController()
            controller.view = view
            return controller
        }
        let viewport = pane(FocusView())
        let controller = WorkspacePanelController(scene: pane(), viewport: viewport, inspector: pane(),
                                                  autosaveName: "BalloonBox.Check.\(UUID())")
        controller.splitView.autosaveName = nil
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 780),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1200, height: 780))
        controller.view.layoutSubtreeIfNeeded()
        let scene = SceneState()
        let panels = WorkspacePanelActions()
        panels.controller = controller
        scene.installActionHistory(photography: PhotoBackground(), panels: panels)
        let history = try OffscreenCheck.value(scene.sceneHistory, "install the workspace history")
        panels.sceneHistory = history
        func layout(_ left: Bool, _ right: Bool = true) -> WorkspacePanelActions.Layout {
            .init(sceneVisible: left, sceneWidth: 224, inspectorVisible: right, inspectorWidth: 331)
        }
        panels.restoreLayout(layout(true))
        try OffscreenCheck.require(window.makeFirstResponder(viewport.view) && window.firstResponder === viewport.view,
                                   "focus the actual viewport pane in the hidden window")
        func shortcutAction() throws {
            let action = #selector(NSSplitViewController.toggleSidebar(_:))
            try OffscreenCheck.require(window.firstResponder?.tryToPerform(action, with: nil) == true,
                                       "route the native sidebar action from the focused pane")
        }
        func expect(_ expected: WorkspacePanelActions.Layout, line: Int = #line) throws {
            controller.view.layoutSubtreeIfNeeded()
            let actual = panels.layout
            try OffscreenCheck.require(!window.isVisible && actual == expected,
                                       "layout at line \(line): expected \(expected), got \(String(describing: actual))")
        }
        try shortcutAction()
        try expect(layout(false))
        try OffscreenCheck.require(history.rows.count == 1, "native toggleSidebar: hid the scene pane, recorded \(history.rows.count) actions")
        try await history.undo()
        try expect(layout(true))
        try await history.redo()
        try expect(layout(false))
        try shortcutAction()
        try expect(layout(true))
        try OffscreenCheck.require(history.rows.count == 2, "hiding and revealing each record one action")
        try await history.jump(to: 1)
        try expect(layout(false))
        panels.toggle(.inspector)
        try expect(layout(false, false))
        try OffscreenCheck.require(history.rows.count == 2 && !history.canRedo, "the toolbar change replaces the discarded shortcut redo")
        try await history.undo()
        try expect(layout(false))
        try await history.jump(to: 0)
        try expect(layout(true))
        print("Native sidebar history passed: hide, reveal, undo, redo and toolbar branch; both widths stayed at 224/331 points.")
        try await checkNamedLayouts()
    }

    static func checkNamedLayouts() async throws {
        let suite = "BalloonBox.Check.NamedLayout.\(UUID())"
        let preferences = try OffscreenCheck.value(UserDefaults(suiteName: suite), "open isolated layout preferences")
        defer { preferences.removePersistentDomain(forName: suite) }
        let library = WorkspaceLayoutPresets(preferences: preferences)
        let wide = WorkspacePanelActions.Layout(sceneVisible: true, sceneWidth: 260,
                                                inspectorVisible: true, inspectorWidth: 350)
        let quiet = WorkspacePanelActions.Layout(sceneVisible: false, sceneWidth: 235,
                                                 inspectorVisible: true, inspectorWidth: 314)
        try OffscreenCheck.require(library.save(name: " 模拟 ", layout: wide) &&
                                   library.save(name: "作画参考", layout: quiet) &&
                                   !library.save(name: "模拟", layout: quiet) && library.startupLayout == nil,
                                   "save distinct names without silently replacing or applying them")
        let simulation = try OffscreenCheck.value(library.preset(named: "模拟"), "find the trimmed preset name")
        let reference = try OffscreenCheck.value(library.preset(named: "作画参考"), "find the second preset")

        func controller(for actions: WorkspacePanelActions, width: CGFloat = 1200) -> WorkspacePanelController {
            func pane() -> NSViewController {
                let result = NSViewController()
                result.view = NSView()
                return result
            }
            let result = WorkspacePanelController(scene: pane(), viewport: pane(), inspector: pane(), autosaveName: nil)
            actions.controller = result
            resize(result, to: width)
            return result
        }
        func resize(_ controller: WorkspacePanelController, to width: CGFloat) {
            controller.view.frame = NSRect(x: 0, y: 0, width: width, height: 780)
            controller.splitView.adjustSubviews()
            controller.view.layoutSubtreeIfNeeded()
        }

        let first = WorkspacePanelActions(presets: library)
        let firstController = controller(for: first)
        first.restoreLayout(quiet)
        let scene = SceneState()
        let photography = PhotoBackground()
        let balloon = scene.add(.balloon)
        scene.setFixed(false, for: balloon)
        scene.installActionHistory(photography: photography, panels: first)
        let history = try OffscreenCheck.value(scene.sceneHistory, "install layout history")
        first.sceneHistory = history

        let before = try scene.makeProjectDocument(photography: photography)
        first.applyPreset(simulation)
        let applied = try scene.makeProjectDocument(photography: photography)
        try OffscreenCheck.require(first.layout == wide && history.rows.count == 1 && applied == before,
                                   "apply one layout row and keep the project state")

        let reopened = WorkspaceLayoutPresets(preferences: preferences)
        let second = WorkspacePanelActions(presets: reopened)
        let secondController = controller(for: second, width: 850)
        let narrowInspector = secondController.splitViewItems[2].viewController.view.frame.width
        resize(secondController, to: 1200)
        let wideScene = secondController.splitViewItems[0].viewController.view.frame.width
        let wideInspector = secondController.splitViewItems[2].viewController.view.frame.width
        try OffscreenCheck.require(reopened.presets == library.presets && second.layout == wide &&
                                   narrowInspector < 350 && abs(wideScene - 260) < 2 && abs(wideInspector - 350) < 2 &&
                                   secondController.view.window == nil && firstController.view.window == nil,
                                   "read startup preferences into another controller and restore widths when room returns")

        var camera = scene.editorCamera
        camera.yaw += 0.2
        scene.setViewCamera(camera)
        scene.advance(by: 0.025)
        let live = try scene.makeProjectDocument(photography: photography)
        try await history.undo()
        first.applyPreset(reference)
        let undone = try scene.makeProjectDocument(photography: photography)
        try OffscreenCheck.require(first.layout == quiet && library.startupLayout == quiet && second.layout == wide &&
                                   history.canRedo && undone == live,
                                   "undo layout alone and keep redo after reapplying the same layout")
        try await history.redo()
        let redone = try scene.makeProjectDocument(photography: photography)
        try OffscreenCheck.require(first.layout == wide && library.startupLayout == wide && redone == live,
                                   "redo layout without rewinding live camera or physics")
        var nextCamera = camera
        nextCamera.yaw += 0.1
        history.perform("改变视角") { scene.setViewCamera(nextCamera) }
        first.applyPreset(reference)
        scene.advance(by: 0.025)
        let liveAfterEdit = try scene.makeProjectDocument(photography: photography)
        try await history.jump(to: 2)
        let atProjectRow = try scene.makeProjectDocument(photography: photography)
        try OffscreenCheck.require(first.layout == wide && atProjectRow == liveAfterEdit,
                                   "jump over only a layout row and keep live state at the project row")
        try await history.jump(to: 3)
        let backAtLayout = try scene.makeProjectDocument(photography: photography)
        try OffscreenCheck.require(first.layout == quiet && backAtLayout == liveAfterEdit,
                                   "jump forward to a layout row without replaying the project")
        first.toggle(.inspector)
        try OffscreenCheck.require(library.startupLayout?.inspectorVisible == false, "remember an explicit visibility change")
        try await history.undo()
        let afterToggleUndo = try scene.makeProjectDocument(photography: photography)
        try OffscreenCheck.require(first.layout == quiet && library.startupLayout == quiet && afterToggleUndo == liveAfterEdit,
                                   "remember the undone visibility without restoring the project")
        print("Named layouts passed: save, apply, preference reread, narrow resize and layout-only undo/redo.")
    }
}
#endif
