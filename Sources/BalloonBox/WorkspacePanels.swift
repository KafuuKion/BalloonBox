import AppKit
import SwiftUI

enum WorkspacePanel {
    case scene, inspector
}

@MainActor
final class WorkspacePanelActions {
    struct Layout: Codable, Equatable, Sendable {
        let sceneVisible: Bool
        let sceneWidth: Double
        let inspectorVisible: Bool
        let inspectorWidth: Double

        var isValid: Bool {
            sceneWidth.isFinite && sceneWidth > 0 && inspectorWidth.isFinite && inspectorWidth > 0
        }
    }

    weak var sceneHistory: ProjectActionHistory?
    weak var controller: WorkspacePanelController? {
        didSet {
            controller?.userActions = self
            guard let controller, let pendingLayout else { return }
            self.pendingLayout = nil
            controller.restoreLayout(pendingLayout)
        }
    }
    func restoreHistoryLayout(_ layout: Layout?) {
        if let layout {
            if self.layout != layout { restoreLayout(layout) }
        } else {
            pendingLayout = nil
        }
    }

    private var pendingLayout: Layout?

    var layout: Layout? { controller?.layout ?? pendingLayout }

    func restoreLayout(_ layout: Layout) {
        if let controller {
            controller.restoreLayout(layout)
        } else {
            pendingLayout = layout
        }
    }

    func trackDivider(_ track: () -> Void) {
        guard let history = sceneHistory else {
            track()
            return
        }
        guard !history.isRestoring, !history.isAwaitingAction,
              let token = history.begin("调整面板宽度") else { return }
        let before = layout
        track()
        controller?.view.layoutSubtreeIfNeeded()
        history.end(token, changed: layout != before)
    }

    func toggle(_ panel: WorkspacePanel) {
        guard let controller else { return }
        guard let sceneHistory else {
            controller.toggle(panel)
            return
        }
        guard !sceneHistory.isRestoring, !sceneHistory.isAwaitingAction else { return }
        sceneHistory.perform(panel == .scene ? "切换场景层级" : "切换检查器") {
            controller.toggle(panel)
            controller.view.layoutSubtreeIfNeeded()
        }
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

// NSSplitView tracks a divider through mouse-up inside mouseDown. Layout callbacks also
// fire for window resizes and restored projects, so they cannot identify user edits.
private final class WorkspaceDividerView: NSSplitView {
    weak var actions: WorkspacePanelActions?

    override func mouseDown(with event: NSEvent) {
        if let actions {
            actions.trackDivider { super.mouseDown(with: event) }
        } else {
            super.mouseDown(with: event)
        }
    }
}

final class WorkspacePanelController: NSSplitViewController {
    fileprivate weak var userActions: WorkspacePanelActions? {
        didSet { dividerView.actions = userActions }
    }
    private let dividerView = WorkspaceDividerView(frame: .zero)
    private static let defaultSceneWidth: CGFloat = 180
    private static let defaultInspectorWidth: CGFloat = 274
    private let scenePanel: NSSplitViewItem
    private let viewportPanel: NSSplitViewItem
    private let inspectorPanel: NSSplitViewItem
    private var pendingLayout: WorkspacePanelActions.Layout?

    init(scene: NSViewController, viewport: NSViewController, inspector: NSViewController,
         autosaveName: NSSplitView.AutosaveName = "BalloonBox.Workspace.Panels") {
        scenePanel = NSSplitViewItem(sidebarWithViewController: scene)
        viewportPanel = NSSplitViewItem(viewController: viewport)
        inspectorPanel = NSSplitViewItem(inspectorWithViewController: inspector)
        super.init(nibName: nil, bundle: nil)

        dividerView.isVertical = true
        dividerView.dividerStyle = .thin
        splitView = dividerView

        scenePanel.minimumThickness = 155
        scenePanel.maximumThickness = 280
        scenePanel.preferredThicknessFraction = Self.defaultSceneWidth / 1200
        scenePanel.canCollapseFromWindowResize = false
        scenePanel.collapseBehavior = .preferResizingSiblingsWithFixedSplitView

        viewportPanel.minimumThickness = 420
        viewportPanel.holdingPriority = .defaultLow

        inspectorPanel.minimumThickness = 230
        inspectorPanel.maximumThickness = 380
        inspectorPanel.preferredThicknessFraction = Self.defaultInspectorWidth / 1200
        inspectorPanel.collapseBehavior = .preferResizingSiblingsWithFixedSplitView

        addSplitViewItem(scenePanel)
        addSplitViewItem(viewportPanel)
        addSplitViewItem(inspectorPanel)
        splitView.autosaveName = autosaveName
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Workspace panels are created in code") }

    override func toggleSidebar(_ sender: Any?) {
        guard let userActions, userActions.sceneHistory != nil else {
            super.toggleSidebar(sender)
            return
        }
        // Use the toolbar's synchronous layout change when recording the native shortcut.
        userActions.toggle(.scene)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        applyPendingLayout()
    }

    var layout: WorkspacePanelActions.Layout? {
        if let pendingLayout { return pendingLayout }
        let sceneWidth = scenePanel.viewController.view.frame.width
        let inspectorWidth = inspectorPanel.viewController.view.frame.width
        return WorkspacePanelActions.Layout(
            sceneVisible: !scenePanel.isCollapsed, sceneWidth: Double(sceneWidth > 0 ? sceneWidth : Self.defaultSceneWidth),
            inspectorVisible: !inspectorPanel.isCollapsed,
            inspectorWidth: Double(inspectorWidth > 0 ? inspectorWidth : Self.defaultInspectorWidth)
        )
    }

    func restoreLayout(_ layout: WorkspacePanelActions.Layout) {
        guard layout.isValid else { return }
        pendingLayout = layout
        applyPendingLayout()
    }

    private func applyPendingLayout() {
        guard let layout = pendingLayout, isViewLoaded, splitView.bounds.width >= viewportPanel.minimumThickness else { return }
        pendingLayout = nil

        // Size hidden panes while they have room, so their width is also restored the next time they are shown.
        if !layout.sceneVisible {
            inspectorPanel.isCollapsed = true
            restoreSceneWidth(layout.sceneWidth)
            scenePanel.isCollapsed = true
        }
        if !layout.inspectorVisible {
            scenePanel.isCollapsed = true
            restoreInspectorWidth(layout.inspectorWidth)
            inspectorPanel.isCollapsed = true
        }
        if layout.sceneVisible { restoreSceneWidth(layout.sceneWidth) }
        if layout.inspectorVisible { restoreInspectorWidth(layout.inspectorWidth) }
        if layout.sceneVisible && layout.inspectorVisible { restoreSceneWidth(layout.sceneWidth) }
    }

    private func restoreSceneWidth(_ width: Double) {
        scenePanel.isCollapsed = false
        view.layoutSubtreeIfNeeded()
        let pane = scenePanel.viewController.view
        let contentOrigin = splitView.convert(pane.bounds, from: pane).minX
        setDividerPosition(contentOrigin + CGFloat(width), at: 0)
        view.layoutSubtreeIfNeeded()
    }

    private func restoreInspectorWidth(_ width: Double) {
        inspectorPanel.isCollapsed = false
        view.layoutSubtreeIfNeeded()
        setDividerPosition(splitView.bounds.maxX - CGFloat(width), at: 1)
        view.layoutSubtreeIfNeeded()
    }

    private func setDividerPosition(_ position: CGFloat, at index: Int) {
        let lower = splitView.minPossiblePositionOfDivider(at: index)
        let upper = splitView.maxPossiblePositionOfDivider(at: index)
        splitView.setPosition(min(max(position, lower), upper), ofDividerAt: index)
    }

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
        let projectName = "\(name).Project"
        var controllers: [WorkspacePanelController] = []
        defer {
            for controller in controllers { controller.splitView.autosaveName = nil }
            let preferences = UserDefaults.standard
            for key in preferences.dictionaryRepresentation().keys where key.hasSuffix(name) || key.hasSuffix(projectName) {
                preferences.removeObject(forKey: key)
            }
        }

        func plainPane() -> NSViewController {
            let controller = NSViewController()
            controller.view = NSView()
            return controller
        }

        func makePanels(autosaveName: NSSplitView.AutosaveName = name, width: CGFloat = 1200) -> WorkspacePanelController {
            let controller = WorkspacePanelController(scene: plainPane(), viewport: plainPane(), inspector: plainPane(),
                                                      autosaveName: autosaveName)
            controller.view.frame = NSRect(x: 0, y: 0, width: width, height: 780)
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
        let savedLayout = try OffscreenCheck.value(actions.layout, "workspace layout can be saved")
        let decodedLayout = try JSONDecoder().decode(WorkspacePanelActions.Layout.self, from: JSONEncoder().encode(savedLayout))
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

        let projectActions = WorkspacePanelActions()
        projectActions.controller = inspectorHidden
        let visibleLayout = WorkspacePanelActions.Layout(sceneVisible: true, sceneWidth: 242,
                                                         inspectorVisible: true, inspectorWidth: 312)
        projectActions.restoreLayout(visibleLayout)
        try OffscreenCheck.require(projectActions.layout == visibleLayout, "project layout restores both visible dividers")

        let narrowWorkspace = makePanels(autosaveName: projectName, width: 850)
        let narrowActions = WorkspacePanelActions()
        narrowActions.restoreLayout(decodedLayout)
        narrowActions.controller = narrowWorkspace
        try OffscreenCheck.require(narrowWorkspace.scenePanel.isCollapsed && !narrowWorkspace.inspectorPanel.isCollapsed &&
                                   abs(width(narrowWorkspace.inspectorPanel) - inspectorWidth) < 2 &&
                                   abs(width(narrowWorkspace.scenePanel) - sceneWidth) < 2,
                                   "project layout restores both widths and visibility in a narrower workspace")
        let importedLayout = WorkspacePanelActions.Layout(sceneVisible: true, sceneWidth: 242,
                                                          inspectorVisible: false, inspectorWidth: 312)
        narrowActions.restoreLayout(importedLayout)
        try OffscreenCheck.require(!narrowWorkspace.scenePanel.isCollapsed && narrowWorkspace.inspectorPanel.isCollapsed &&
                                   abs(width(narrowWorkspace.scenePanel) - 242) < 2 &&
                                   abs(width(narrowWorkspace.inspectorPanel) - 312) < 2 && narrowWorkspace.view.window == nil,
                                   "project layout restores the opposite visibility and both saved widths")
        print("Workspace divider widths restored: scene \(sceneWidth), inspector \(inspectorWidth) points")
        print("Both panel visibility states and widths restored from preferences and project settings without a window")
    }
}
