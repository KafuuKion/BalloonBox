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
    }
}
