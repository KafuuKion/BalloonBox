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

    private let presets: WorkspaceLayoutPresets?

    init(presets: WorkspaceLayoutPresets? = nil) {
        self.presets = presets
    }

    weak var sceneHistory: ProjectActionHistory?
    weak var controller: WorkspacePanelController? {
        didSet {
            controller?.userActions = self
            guard let controller, controller !== oldValue else { return }
            if presets != nil { controller.preservePreferredWidths() }
            if let initial = pendingLayout ?? presets?.startupLayout {
                pendingLayout = nil
                restoreLayout(initial)
            }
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
    private var layoutBeforeFirstProject: Layout?

    var layout: Layout? { controller?.layout ?? pendingLayout }
    var startupLayout: Layout? { presets?.startupLayout }

    func moveKeyboardFocus(in window: NSWindow?, forward: Bool) {
        guard let window, window.attachedSheet == nil, controller?.view.window === window else { return }
        controller?.moveKeyboardFocus(forward: forward)
    }

    func restoreProjectLayout(_ savedLayout: Layout?) {
        // A legacy project has no split layout. Use the workspace default it would get on a cold open.
        let initial = layoutBeforeFirstProject ?? layout ?? WorkspacePanelController.standardLayout
        layoutBeforeFirstProject = initial
        let restored = savedLayout ?? startupLayout ?? initial
        if savedLayout != nil || restored != layout { restoreLayout(restored) }
    }

    func restoreLayout(_ layout: Layout) {
        stopLegacyAutosave()
        if let controller {
            controller.restoreLayout(layout)
        } else {
            pendingLayout = layout
        }
    }

    func applyPreset(_ preset: WorkspaceLayoutPresets.Preset) {
        applyUserLayout(preset.layout, title: "应用布局「\(preset.name)」")
    }

    func applyStandardLayout() {
        applyUserLayout(WorkspacePanelController.standardLayout, title: "恢复标准布局")
    }

    private func applyUserLayout(_ target: Layout, title: String) {
        guard target.isValid, layout != nil, sceneHistory?.isBusy != true else { return }
        func apply() {
            restoreLayout(target)
            rememberCurrentLayout()
        }
        if let sceneHistory {
            sceneHistory.performLayout(title, apply)
        } else {
            apply()
        }
    }

    func restoreStartupLayoutInHistory(_ layout: Layout?) {
        presets?.remember(layout)
    }

    private func stopLegacyAutosave() {
        // AppKit still supplies the initial layout for older preferences.
        // A project restore in this window must not write back to that slot.
        if presets != nil { controller?.splitView.autosaveName = nil }
    }

    private func rememberCurrentLayout() {
        guard let presets, let layout else { return }
        presets.remember(layout)
    }

    func adjustWidth(of panel: WorkspacePanel, by delta: CGFloat) {
        guard let controller, sceneHistory?.isBusy != true else { return }
        trackDivider { controller.adjustWidth(of: panel, by: delta) }
    }

    func trackDivider(_ track: () -> Void) {
        func resize() {
            let before = layout
            let measured = controller?.measuredLayout
            stopLegacyAutosave()
            track()
            controller?.view.layoutSubtreeIfNeeded()
            if let measured { controller?.finishDividerDrag(from: measured) }
            if layout != before { rememberCurrentLayout() }
        }
        if let sceneHistory { sceneHistory.performLayout("调整面板宽度", resize) }
        else { resize() }
    }

    func toggle(_ panel: WorkspacePanel) {
        guard let controller, sceneHistory?.isBusy != true else { return }
        stopLegacyAutosave()
        guard let sceneHistory else {
            controller.toggle(panel)
            rememberCurrentLayout()
            return
        }
        sceneHistory.performLayout(panel == .scene ? "切换场景层级" : "切换检查器") {
            controller.toggle(panel)
            controller.view.layoutSubtreeIfNeeded()
            rememberCurrentLayout()
        }
    }
}

struct WorkspacePanels<SceneList: View, Viewport: View, Inspector: View>: NSViewControllerRepresentable {
    let actions: WorkspacePanelActions
    let sceneList: SceneList
    let viewport: Viewport
    let inspector: Inspector

    func makeNSViewController(context: Context) -> WorkspacePanelController {
        // The split view sizes the panes and holds their minimum widths. A pane that published its SwiftUI size
        // would make every content change (each new photo frame while dragging) re-lay out the whole window
        // through Auto Layout, which cost the main thread most of a 120 Hz refresh.
        let scene = NSHostingController(rootView: sceneList)
        let viewport = NSHostingController(rootView: viewport)
        let inspector = NSHostingController(rootView: inspector)
        scene.sizingOptions = []
        viewport.sizingOptions = []
        inspector.sizingOptions = []
        let controller = WorkspacePanelController(scene: scene, viewport: viewport, inspector: inspector)
        actions.controller = controller
        return controller
    }

    func updateNSViewController(_ controller: WorkspacePanelController, context: Context) {
        // Each hosted view observes the same scene model directly.
        actions.controller = controller
    }

    /// The panels fill what the window offers; the window's root view holds the minimum size. Answering here keeps
    /// SwiftUI from measuring the split view's whole subtree through Auto Layout on every layout pass.
    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: WorkspacePanelController,
                      context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 1200, height: 780))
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
    static var standardLayout: WorkspacePanelActions.Layout {
        .init(sceneVisible: true, sceneWidth: Double(defaultSceneWidth),
              inspectorVisible: true, inspectorWidth: Double(defaultInspectorWidth))
    }

    private let scenePanel: NSSplitViewItem
    private let viewportPanel: NSSplitViewItem
    private let inspectorPanel: NSSplitViewItem
    private var pendingLayout: WorkspacePanelActions.Layout?
    private var preferredLayout: WorkspacePanelActions.Layout?
    private var lastAppliedWidth: CGFloat?
    private var isApplyingLayout = false
    private var preservesPreferredWidths = false
    private weak var keyboardPaneBeforeFileBatch: NSSplitViewItem?

    init(scene: NSViewController, viewport: NSViewController, inspector: NSViewController,
         autosaveName: NSSplitView.AutosaveName? = "BalloonBox.Workspace.Panels") {
        scenePanel = NSSplitViewItem(sidebarWithViewController: scene)
        viewportPanel = NSSplitViewItem(viewController: viewport)
        inspectorPanel = NSSplitViewItem(inspectorWithViewController: inspector)
        super.init(nibName: nil, bundle: nil)

        dividerView.isVertical = true
        dividerView.dividerStyle = .thin
        splitView = dividerView

        scenePanel.minimumThickness = 155
        scenePanel.maximumThickness = 640
        scenePanel.preferredThicknessFraction = Self.defaultSceneWidth / 1200
        scenePanel.canCollapseFromWindowResize = false
        scenePanel.collapseBehavior = .preferResizingSiblingsWithFixedSplitView

        viewportPanel.minimumThickness = 420
        viewportPanel.holdingPriority = .defaultLow

        inspectorPanel.minimumThickness = 230
        inspectorPanel.maximumThickness = 760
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
        pendingLayout ?? preferredLayout ?? measuredLayout
    }

    fileprivate var measuredLayout: WorkspacePanelActions.Layout {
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
        if preservesPreferredWidths { preferredLayout = layout }
        pendingLayout = layout
        applyPendingLayout()
    }

    fileprivate func preservePreferredWidths() {
        preservesPreferredWidths = true
        inspectorPanel.canCollapseFromWindowResize = false
    }

    private func applyPendingLayout() {
        let width = splitView.bounds.width
        guard !isApplyingLayout, isViewLoaded, width >= viewportPanel.minimumThickness,
              let layout = pendingLayout ?? (lastAppliedWidth != width ? preferredLayout : nil) else { return }
        isApplyingLayout = true
        defer { isApplyingLayout = false }
        pendingLayout = nil
        lastAppliedWidth = width
        let focusedPane = view.window.flatMap { keyboardPane(in: $0) }
        defer { handOffKeyboardFocus(from: focusedPane) }

        var sceneWidth = layout.sceneWidth
        var inspectorWidth = layout.inspectorWidth
        if preservesPreferredWidths && layout.sceneVisible && layout.inspectorVisible {
            let sceneMinimum = Double(scenePanel.minimumThickness)
            let inspectorMinimum = Double(inspectorPanel.minimumThickness)
            let sceneExtra = max(0, min(sceneWidth, Double(scenePanel.maximumThickness)) - sceneMinimum)
            let inspectorExtra = max(0, min(inspectorWidth, Double(inspectorPanel.maximumThickness)) - inspectorMinimum)
            let available = max(0, Double(width - viewportPanel.minimumThickness - 2 * splitView.dividerThickness)
                                - sceneMinimum - inspectorMinimum)
            let fraction = min(1, available / max(1, sceneExtra + inspectorExtra))
            sceneWidth = sceneMinimum + sceneExtra * fraction
            inspectorWidth = inspectorMinimum + inspectorExtra * fraction
        }

        if preservesPreferredWidths {
            // The preferred layout already remembers hidden widths. Only collapse panes
            // that will stay hidden, so controls in the other pane keep their focus.
            if !layout.sceneVisible { scenePanel.isCollapsed = true }
            if !layout.inspectorVisible { inspectorPanel.isCollapsed = true }
        } else {
            // Record hidden widths in the split view for layouts using its native autosave.
            if !layout.sceneVisible {
                inspectorPanel.isCollapsed = true
                restoreSceneWidth(sceneWidth)
                scenePanel.isCollapsed = true
            }
            if !layout.inspectorVisible {
                scenePanel.isCollapsed = true
                restoreInspectorWidth(inspectorWidth)
                inspectorPanel.isCollapsed = true
            }
        }
        if layout.sceneVisible { restoreSceneWidth(sceneWidth) }
        if layout.inspectorVisible { restoreInspectorWidth(inspectorWidth) }
        if layout.sceneVisible && layout.inspectorVisible { restoreSceneWidth(sceneWidth) }
    }

    fileprivate func finishDividerDrag(from before: WorkspacePanelActions.Layout) {
        guard preservesPreferredWidths else { return }
        view.layoutSubtreeIfNeeded()
        let after = measuredLayout
        guard before != after else { return }
        let previous = preferredLayout ?? before
        preferredLayout = WorkspacePanelActions.Layout(
            sceneVisible: after.sceneVisible,
            sceneWidth: after.sceneVisible && (!before.sceneVisible || before.sceneWidth != after.sceneWidth)
                ? after.sceneWidth : previous.sceneWidth,
            inspectorVisible: after.inspectorVisible,
            inspectorWidth: after.inspectorVisible && (!before.inspectorVisible || before.inspectorWidth != after.inspectorWidth)
                ? after.inspectorWidth : previous.inspectorWidth)
        lastAppliedWidth = splitView.bounds.width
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

    func moveKeyboardFocus(forward: Bool) {
        guard let window = view.window else { return }
        let panes = forward ? [scenePanel, viewportPanel, inspectorPanel] : [inspectorPanel, viewportPanel, scenePanel]
        let current = keyboardPane(in: window)
        if let index = panes.firstIndex(where: { $0 === current }) {
            focus(Array(panes.dropFirst(index + 1)) + Array(panes.prefix(index)), in: window)
        } else {
            focus(panes, in: window)
        }
    }

    func rememberKeyboardPaneForFileBatch() {
        if keyboardPaneBeforeFileBatch == nil, let window = view.window {
            keyboardPaneBeforeFileBatch = keyboardPane(in: window)
        }
    }

    func restoreKeyboardPaneAfterFileBatch() {
        guard let pane = keyboardPaneBeforeFileBatch, let window = view.window,
              window.attachedSheet == nil else { return }
        keyboardPaneBeforeFileBatch = nil
        // Disabling the workspace for file I/O can leave the window itself as first responder.
        guard window.firstResponder == nil || window.firstResponder === window else { return }
        if pane.isCollapsed {
            handOffKeyboardFocus(from: pane)
        } else {
            let panes = [scenePanel, viewportPanel, inspectorPanel]
            focus([pane] + panes.filter { $0 !== pane }, in: window)
        }
    }

    private func keyboardPane(in window: NSWindow) -> NSSplitViewItem? {
        guard let responder = window.firstResponder as? NSView else { return nil }
        for pane in [scenePanel, viewportPanel, inspectorPanel] {
            let content = pane.viewController.view
            if responder.isDescendant(of: content) { return pane }
            if let fieldEditor = responder as? NSTextView, fieldEditor.isFieldEditor,
               let field = fieldEditor.delegate as? NSView, field.isDescendant(of: content) {
                return pane
            }
        }
        return nil
    }

    private func handOffKeyboardFocus(from pane: NSSplitViewItem?) {
        guard let pane, pane.isCollapsed, let window = view.window, window.attachedSheet == nil else { return }
        let otherSide = pane === scenePanel ? inspectorPanel : scenePanel
        focus([otherSide, viewportPanel], in: window)
    }

    private func focus(_ panes: [NSSplitViewItem], in window: NSWindow) {
        window.recalculateKeyViewLoop()
        for pane in panes where !pane.isCollapsed {
            let content = pane.viewController.view
            // Start at the first native control in the pane, skipping the hosting view itself.
            if let control = content.nextValidKeyView, control !== content, control.isDescendant(of: content),
               window.makeFirstResponder(control), keyboardPane(in: window) === pane {
                return
            }
        }
    }

    fileprivate func adjustWidth(of panel: WorkspacePanel, by delta: CGFloat) {
        view.layoutSubtreeIfNeeded()
        switch panel {
        case .scene:
            guard !scenePanel.isCollapsed else { return }
            let view = scenePanel.viewController.view
            let edge = splitView.convert(view.bounds, from: view).maxX
            setDividerPosition(edge + delta, at: 0)
        case .inspector:
            guard !inspectorPanel.isCollapsed else { return }
            let view = inspectorPanel.viewController.view
            let edge = splitView.convert(view.bounds, from: view).minX
            setDividerPosition(edge - delta, at: 1)
        }
    }

    private func setDividerPosition(_ position: CGFloat, at index: Int) {
        let lower = splitView.minPossiblePositionOfDivider(at: index)
        let upper = splitView.maxPossiblePositionOfDivider(at: index)
        splitView.setPosition(min(max(position, lower), upper), ofDividerAt: index)
    }

    func toggle(_ panel: WorkspacePanel) {
        if preservesPreferredWidths, let layout {
            restoreLayout(.init(sceneVisible: panel == .scene ? !layout.sceneVisible : layout.sceneVisible,
                                sceneWidth: layout.sceneWidth,
                                inspectorVisible: panel == .inspector ? !layout.inspectorVisible : layout.inspectorVisible,
                                inspectorWidth: layout.inspectorWidth))
            return
        }
        let focusedPane = view.window.flatMap { keyboardPane(in: $0) }
        switch panel {
        case .scene: scenePanel.isCollapsed.toggle()
        case .inspector: inspectorPanel.isCollapsed.toggle()
        }
        handOffKeyboardFocus(from: focusedPane)
    }
}

private struct WorkspaceFocusPanelsKey: FocusedValueKey {
    typealias Value = WorkspacePanelActions
}

extension FocusedValues {
    var workspaceFocusPanels: WorkspacePanelActions? {
        get { self[WorkspaceFocusPanelsKey.self] }
        set { self[WorkspaceFocusPanelsKey.self] = newValue }
    }
}

struct WorkspaceFocusCommands: Commands {
    private static let f6 = KeyEquivalent("\u{F709}")
    @FocusedValue(\.workspaceFocusPanels) private var panels

    var body: some Commands {
        CommandMenu("工作区") {
            Button("聚焦下一工作区区域") { panels?.moveKeyboardFocus(in: NSApp.keyWindow, forward: true) }
                .keyboardShortcut(Self.f6, modifiers: [])
                .disabled(panels == nil)
            Button("聚焦上一工作区区域") { panels?.moveKeyboardFocus(in: NSApp.keyWindow, forward: false) }
                .keyboardShortcut(Self.f6, modifiers: .shift)
                .disabled(panels == nil)
        }
    }
}

#if BALLOONBOX_OFFSCREEN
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
#endif
