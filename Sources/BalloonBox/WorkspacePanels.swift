import AppKit
import SwiftUI

enum WorkspacePanel {
    case scene, inspector
}

@MainActor
final class WorkspacePanelActions {
    weak var controller: WorkspacePanelController?

    func toggle(_ panel: WorkspacePanel) {
        controller?.toggle(panel)
    }
}

struct WorkspacePanels<SceneList: View, Viewport: View, Inspector: View>: NSViewControllerRepresentable {
    let actions: WorkspacePanelActions
    let sceneList: SceneList
    let viewport: Viewport
    let inspector: Inspector

    func makeNSViewController(context: Context) -> WorkspacePanelController {
        let controller = WorkspacePanelController(
            scene: NSHostingController(rootView: sceneList),
            viewport: NSHostingController(rootView: viewport),
            inspector: NSHostingController(rootView: inspector)
        )
        actions.controller = controller
        return controller
    }

    func updateNSViewController(_ controller: WorkspacePanelController, context: Context) {
        // Each hosted view observes the same scene model directly.
        actions.controller = controller
    }
}

final class WorkspacePanelController: NSSplitViewController {
    private let scenePanel: NSSplitViewItem
    private let viewportPanel: NSSplitViewItem
    private let inspectorPanel: NSSplitViewItem

    init(scene: NSViewController, viewport: NSViewController, inspector: NSViewController,
         autosaveName: NSSplitView.AutosaveName = "BalloonBox.Workspace.Panels") {
        scenePanel = NSSplitViewItem(sidebarWithViewController: scene)
        viewportPanel = NSSplitViewItem(viewController: viewport)
        inspectorPanel = NSSplitViewItem(inspectorWithViewController: inspector)
        super.init(nibName: nil, bundle: nil)

        scenePanel.minimumThickness = 155
        scenePanel.maximumThickness = 280
        scenePanel.preferredThicknessFraction = 180.0 / 1200
        scenePanel.canCollapseFromWindowResize = false
        scenePanel.collapseBehavior = .preferResizingSiblingsWithFixedSplitView

        viewportPanel.minimumThickness = 420
        viewportPanel.holdingPriority = .defaultLow

        inspectorPanel.minimumThickness = 230
        inspectorPanel.maximumThickness = 380
        inspectorPanel.preferredThicknessFraction = 274.0 / 1200
        inspectorPanel.collapseBehavior = .preferResizingSiblingsWithFixedSplitView

        addSplitViewItem(scenePanel)
        addSplitViewItem(viewportPanel)
        addSplitViewItem(inspectorPanel)
        splitView.autosaveName = autosaveName
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Workspace panels are created in code") }

    func toggle(_ panel: WorkspacePanel) {
        switch panel {
        case .scene: scenePanel.isCollapsed.toggle()
        case .inspector: inspectorPanel.isCollapsed.toggle()
        }
    }
}

extension WorkspacePanelController {
    static func checkWithoutWindow() throws {
        let name = "BalloonBox.Offscreen.Workspace.\(UUID().uuidString)"
        var controllers: [WorkspacePanelController] = []
        defer {
            for controller in controllers { controller.splitView.autosaveName = nil }
            let preferences = UserDefaults.standard
            for key in preferences.dictionaryRepresentation().keys where key.hasSuffix(name) {
                preferences.removeObject(forKey: key)
            }
        }

        func plainPane() -> NSViewController {
            let controller = NSViewController()
            controller.view = NSView()
            return controller
        }

        func makePanels() -> WorkspacePanelController {
            let controller = WorkspacePanelController(scene: plainPane(), viewport: plainPane(), inspector: plainPane(),
                                                      autosaveName: name)
            controller.view.frame = NSRect(x: 0, y: 0, width: 1200, height: 780)
            controller.view.layoutSubtreeIfNeeded()
            controller.splitView.adjustSubviews()
            controllers.append(controller)
            return controller
        }

        func width(_ item: NSSplitViewItem) -> CGFloat { item.viewController.view.frame.width }

        let original = makePanels()
        try OffscreenCheck.require(!original.scenePanel.isCollapsed && !original.inspectorPanel.isCollapsed,
                                   "fresh workspace shows both panels")
        original.splitView.setPosition(232, ofDividerAt: 0)
        original.splitView.setPosition(1200 - 330 - original.splitView.dividerThickness, ofDividerAt: 1)
        original.view.layoutSubtreeIfNeeded()
        let sceneWidth = width(original.scenePanel)
        let inspectorWidth = width(original.inspectorPanel)
        try OffscreenCheck.require(sceneWidth > 200 && inspectorWidth > 300, "both native dividers resize their panels")

        let actions = WorkspacePanelActions()
        actions.controller = original
        actions.toggle(.scene)
        original.view.layoutSubtreeIfNeeded()
        try OffscreenCheck.require(original.scenePanel.isCollapsed && !original.inspectorPanel.isCollapsed,
                                   "scene toggle leaves inspector in place")
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        let reopened = makePanels()
        try OffscreenCheck.require(reopened.scenePanel.isCollapsed && !reopened.inspectorPanel.isCollapsed,
                                   "restored workspace remembers scene visibility")
        actions.controller = reopened
        actions.toggle(.scene)
        reopened.view.layoutSubtreeIfNeeded()
        try OffscreenCheck.require(!reopened.scenePanel.isCollapsed && abs(width(reopened.scenePanel) - sceneWidth) < 2 &&
                                   abs(width(reopened.inspectorPanel) - inspectorWidth) < 2,
                                   "restored workspace remembers both divider widths")

        actions.toggle(.inspector)
        reopened.view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let inspectorHidden = makePanels()
        try OffscreenCheck.require(inspectorHidden.inspectorPanel.isCollapsed && !inspectorHidden.scenePanel.isCollapsed,
                                   "restored workspace remembers inspector visibility independently")
        actions.controller = inspectorHidden
        actions.toggle(.inspector)
        inspectorHidden.view.layoutSubtreeIfNeeded()
        try OffscreenCheck.require(abs(width(inspectorHidden.inspectorPanel) - inspectorWidth) < 2 &&
                                   controllers.allSatisfy({ $0.view.window == nil }),
                                   "inspector width restores without creating a window")
        print("Workspace divider widths restored: scene \(sceneWidth), inspector \(inspectorWidth) points")
        print("Both panel visibility states restored independently without a window")
    }
}
