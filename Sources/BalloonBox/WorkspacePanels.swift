import AppKit
import Observation
import SwiftUI

enum WorkspacePanel {
    case scene, inspector
}

/// Where the floating chrome sits over the full-window viewport, for content laid out around it.
@MainActor
@Observable
final class WorkspaceChrome {
    /// The scene panel's width plus its window inset while it is shown, else 0.
    var leading: CGFloat = 0
    /// The inspector's width plus its window inset while it is shown, else 0.
    var trailing: CGFloat = 0
    /// The same leading inset, but only while the scene panel reaches down to the viewport's bottom controls.
    var bottomLeading: CGFloat = 0
    /// The same trailing inset, but only while the inspector reaches down to the bottom status messages.
    var bottomTrailing: CGFloat = 0
    /// The first point right of the window's traffic-light buttons (or the edge inset in full screen).
    var titlebarLeading: CGFloat = WorkspacePanelController.edgeInset
    /// The vertical centre of the traffic-light buttons, where the floating button bar centres itself.
    var titlebarCentre: CGFloat = 26
}

private struct WorkspaceViewportLeadingInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct WorkspacePanelFittingHeightKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (CGFloat) -> Void)? = nil
}

extension EnvironmentValues {
    /// How far the viewport's bottom-left controls move right to stay clear of the floating scene panel.
    var workspaceViewportLeadingInset: CGFloat {
        get { self[WorkspaceViewportLeadingInsetKey.self] }
        set { self[WorkspaceViewportLeadingInsetKey.self] = newValue }
    }

    /// Reports the height a floating panel's content needs; the panel grows to it until the window runs out.
    var workspacePanelFittingHeight: (@MainActor @Sendable (CGFloat) -> Void)? {
        get { self[WorkspacePanelFittingHeightKey.self] }
        set { self[WorkspacePanelFittingHeightKey.self] = newValue }
    }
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
    let chrome = WorkspaceChrome()

    init(presets: WorkspaceLayoutPresets? = nil) {
        self.presets = presets
    }

    weak var sceneHistory: ProjectActionHistory?
    weak var controller: WorkspacePanelController? {
        didSet {
            controller?.userActions = self
            guard let controller, controller !== oldValue else { return }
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
        // A legacy project has no panel layout. Use the workspace default it would get on a cold open.
        let initial = layoutBeforeFirstProject ?? layout ?? WorkspacePanelController.standardLayout
        layoutBeforeFirstProject = initial
        let restored = savedLayout ?? startupLayout ?? initial
        if savedLayout != nil || restored != layout { restoreLayout(restored) }
    }

    func restoreLayout(_ layout: Layout) {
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

    private func rememberCurrentLayout() {
        guard let presets, let layout else { return }
        presets.remember(layout)
    }

    func adjustWidth(of panel: WorkspacePanel, by delta: CGFloat) {
        guard let controller, sceneHistory?.isBusy != true else { return }
        trackDivider { controller.adjustWidth(of: panel, by: delta) }
    }

    /// Records one panel-width change, such as a whole edge drag, as a single history row.
    func trackDivider(_ track: () -> Void) {
        func resize() {
            let before = layout
            track()
            if layout != before { rememberCurrentLayout() }
        }
        if let sceneHistory { sceneHistory.performLayout("调整面板宽度", resize) }
        else { resize() }
    }

    func toggle(_ panel: WorkspacePanel) {
        guard let controller, sceneHistory?.isBusy != true else { return }
        guard let sceneHistory else {
            controller.toggle(panel)
            rememberCurrentLayout()
            return
        }
        sceneHistory.performLayout(panel == .scene ? "切换场景层级" : "切换检查器") {
            controller.toggle(panel)
            rememberCurrentLayout()
        }
    }
}

/// The viewport fills the whole window; the scene list and the inspector float over it as glass panels whose height
/// follows their content (BX-48). Each part is its own hosting view so a change in one does not lay out the others.
struct WorkspacePanels<SceneList: View, Viewport: View, Inspector: View>: NSViewControllerRepresentable {
    let actions: WorkspacePanelActions
    let sceneList: SceneList
    let viewport: Viewport
    let inspector: Inspector

    func makeNSViewController(context: Context) -> WorkspacePanelController {
        // Every pane is laid out by the controller and holds its own minimum width. A pane that published its SwiftUI
        // size would make every content change (each new photo frame while dragging) re-lay out the whole window
        // through Auto Layout, which cost the main thread most of a 120 Hz refresh.
        let actions = actions
        func host<Content: View>(_ content: Content) -> NSHostingController<Content> {
            let host = NSHostingController(rootView: content)
            host.sizingOptions = []
            // The controller places every pane itself, under the hidden title bar too.
            host.safeAreaRegions = []
            return host
        }
        let scene = host(sceneList.environment(\.workspacePanelFittingHeight) { [weak actions] height in
            actions?.controller?.setContentHeight(height, of: .scene)
        })
        let viewport = host(viewport.environment(\.workspaceChrome, actions.chrome))
        let inspector = host(inspector.environment(\.workspacePanelFittingHeight) { [weak actions] height in
            actions?.controller?.setContentHeight(height, of: .inspector)
        })
        let controller = WorkspacePanelController(scene: scene, viewport: viewport, inspector: inspector)
        actions.controller = controller
        return controller
    }

    func updateNSViewController(_ controller: WorkspacePanelController, context: Context) {
        // Each hosted view observes the same scene model directly.
        actions.controller = controller
    }

    /// The panels fill what the window offers; the window's root view holds the minimum size. Answering here keeps
    /// SwiftUI from measuring the panes' whole subtree through Auto Layout on every layout pass.
    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: WorkspacePanelController,
                      context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 1200, height: 780))
    }
}

private struct WorkspaceChromeKey: EnvironmentKey {
    static let defaultValue: WorkspaceChrome? = nil
}

extension EnvironmentValues {
    /// The floating chrome of the window this view sits in; nil outside the workspace.
    var workspaceChrome: WorkspaceChrome? {
        get { self[WorkspaceChromeKey.self] }
        set { self[WorkspaceChromeKey.self] = newValue }
    }
}

/// The flipped root of the workspace panes: the viewport fills it and the panels float above.
private final class WorkspacePanelRootView: NSView {
    weak var controller: WorkspacePanelController?

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        controller?.layoutPanes()
    }
}

/// A floating glass panel. It is a little wider than its glass on the inner side, where the width handle sits half
/// outside the glass so it does not cover the list's scroller.
final class WorkspaceFloatingPanelView: NSView {
    static let handleOverhang: CGFloat = 4
    let side: WorkspacePanel
    let content: NSView
    fileprivate let handle: WorkspacePanelEdgeHandle
    private let glass = NSGlassEffectView()

    fileprivate init(side: WorkspacePanel, content: NSView) {
        self.side = side
        self.content = content
        handle = WorkspacePanelEdgeHandle(side: side)
        super.init(frame: .zero)
        glass.cornerRadius = 16
        glass.contentView = content
        addSubview(glass)
        addSubview(handle)
        // VoiceOver finds each panel as a named group, as it found the split view's panes.
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(side == .scene ? "场景层级" : "检查器")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Workspace panels are created in code") }

    override var isFlipped: Bool { true }

    /// Clicks on the panel's own background stay in the panel rather than reaching the viewport below.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}

    var glassFrame: NSRect {
        side == .scene
            ? NSRect(x: 0, y: 0, width: bounds.width - Self.handleOverhang, height: bounds.height)
            : NSRect(x: Self.handleOverhang, y: 0, width: bounds.width - Self.handleOverhang, height: bounds.height)
    }

    override func layout() {
        super.layout()
        let glassFrame = glassFrame
        glass.frame = glassFrame
        let width: CGFloat = 2 * Self.handleOverhang
        handle.frame = NSRect(x: side == .scene ? glassFrame.maxX - Self.handleOverhang : 0, y: 12,
                              width: width, height: max(0, bounds.height - 24))
    }
}

/// The inner edge of a floating panel: drag to change the panel's width, as the split view's divider did.
fileprivate final class WorkspacePanelEdgeHandle: NSView {
    let side: WorkspacePanel
    weak var controller: WorkspacePanelController?

    init(side: WorkspacePanel) {
        self.side = side
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(side == .scene ? "场景层级宽度" : "检查器宽度")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Workspace panels are created in code") }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        controller?.trackEdgeDrag(of: side, from: event)
    }

    override func accessibilityValue() -> Any? {
        controller.map { Int($0.displayedWidth(of: side).rounded()) }
    }

    override func accessibilityValueDescription() -> String? {
        controller.map { "\(Int($0.displayedWidth(of: side).rounded()))点" }
    }

    override func accessibilityPerformIncrement() -> Bool {
        controller?.userActions?.adjustWidth(of: side, by: 20)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        controller?.userActions?.adjustWidth(of: side, by: -20)
        return true
    }
}

final class WorkspacePanelController: NSViewController {
    /// The gap between a floating panel and the window edge.
    static let edgeInset: CGFloat = 10
    /// Where the floating panels start, below the floating button bar.
    static let topInset: CGFloat = 52
    /// How much of the viewport stays clear between the panels when the window narrows.
    static let minimumClearWidth: CGFloat = 420
    /// The viewport's bottom controls; a panel reaching into this band pushes them aside.
    static let bottomControlBand: CGFloat = 64
    static let sceneWidthRange: ClosedRange<CGFloat> = 155...640
    static let inspectorWidthRange: ClosedRange<CGFloat> = 230...760
    private static let defaultSceneWidth: CGFloat = 180
    private static let defaultInspectorWidth: CGFloat = 274
    static var standardLayout: WorkspacePanelActions.Layout {
        .init(sceneVisible: true, sceneWidth: Double(defaultSceneWidth),
              inspectorVisible: true, inspectorWidth: Double(defaultInspectorWidth))
    }

    fileprivate weak var userActions: WorkspacePanelActions? {
        didSet { publishChrome() }
    }

    private let sceneController: NSViewController
    private let viewportController: NSViewController
    private let inspectorController: NSViewController
    let scenePanel: WorkspaceFloatingPanelView
    let inspectorPanel: WorkspaceFloatingPanelView
    private var preferredLayout: WorkspacePanelActions.Layout
    private var contentHeights: [WorkspacePanel: CGFloat] = [:]
    private var animatesHeightChange = false
    private var windowObservers: [NSObjectProtocol] = []
    private var keyboardPaneBeforeFileBatch: Pane?

    private enum Pane: CaseIterable {
        case scene, viewport, inspector
    }

    /// `legacyAutosaveName` reads the split-view widths older versions saved, for a workspace without a startup layout.
    init(scene: NSViewController, viewport: NSViewController, inspector: NSViewController,
         legacyAutosaveName: String? = "BalloonBox.Workspace.Panels") {
        sceneController = scene
        viewportController = viewport
        inspectorController = inspector
        scenePanel = WorkspaceFloatingPanelView(side: .scene, content: scene.view)
        inspectorPanel = WorkspaceFloatingPanelView(side: .inspector, content: inspector.view)
        preferredLayout = legacyAutosaveName.flatMap(Self.legacyLayout) ?? Self.standardLayout
        super.init(nibName: nil, bundle: nil)
        scenePanel.handle.controller = self
        inspectorPanel.handle.controller = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Workspace panels are created in code") }

    override func loadView() {
        let root = WorkspacePanelRootView(frame: NSRect(x: 0, y: 0, width: 1200, height: 780))
        root.controller = self
        view = root
        for child in [viewportController, sceneController, inspectorController] { addChild(child) }
        root.addSubview(viewportController.view)
        root.addSubview(scenePanel)
        root.addSubview(inspectorPanel)
        applyVisibility()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        animatesHeightChange = true
        guard windowObservers.isEmpty, let window = view.window else { return }
        let names: [Notification.Name] = [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                                          NSWindow.didResizeNotification]
        windowObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.publishChrome() }
            }
        }
        publishChrome()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        animatesHeightChange = false
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers = []
    }

    /// The menu bar's sidebar command (⌃⌘S) toggles the scene panel through the same recorded action as the button.
    @objc func toggleSidebar(_ sender: Any?) {
        if let userActions { userActions.toggle(.scene) } else { toggle(.scene) }
    }

    @objc func toggleInspector(_ sender: Any?) {
        if let userActions { userActions.toggle(.inspector) } else { toggle(.inspector) }
    }

    var layout: WorkspacePanelActions.Layout? { preferredLayout }

    /// The panels as shown now: a narrow window can show narrower panels than the remembered layout.
    var measuredLayout: WorkspacePanelActions.Layout {
        .init(sceneVisible: !scenePanel.isHidden, sceneWidth: Double(displayedWidth(of: .scene)),
              inspectorVisible: !inspectorPanel.isHidden, inspectorWidth: Double(displayedWidth(of: .inspector)))
    }

    func restoreLayout(_ layout: WorkspacePanelActions.Layout) {
        guard layout.isValid else { return }
        let focusedPane = view.window.flatMap { keyboardPane(in: $0) }
        preferredLayout = layout
        applyVisibility()
        layoutPanes()
        handOffKeyboardFocus(from: focusedPane)
    }

    func toggle(_ panel: WorkspacePanel) {
        let layout = preferredLayout
        restoreLayout(.init(sceneVisible: panel == .scene ? !layout.sceneVisible : layout.sceneVisible,
                            sceneWidth: layout.sceneWidth,
                            inspectorVisible: panel == .inspector ? !layout.inspectorVisible : layout.inspectorVisible,
                            inspectorWidth: layout.inspectorWidth))
    }

    fileprivate func adjustWidth(of panel: WorkspacePanel, by delta: CGFloat) {
        guard isShown(panel) else { return }
        setPreferredWidth(displayedWidth(of: panel) + delta, of: panel)
    }

    /// Follows an edge drag through mouse-up, as NSSplitView tracks its divider, so the whole drag is one history row.
    fileprivate func trackEdgeDrag(of panel: WorkspacePanel, from event: NSEvent) {
        guard let window = view.window, isShown(panel), userActions?.sceneHistory?.isBusy != true else { return }
        let startX = event.locationInWindow.x
        let startWidth = displayedWidth(of: panel)
        let track = { [self] in
            var moved = false
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let delta = next.locationInWindow.x - startX
                // A click that never moves changes nothing, as on a split view's divider.
                moved = moved || delta != 0
                if moved {
                    setPreferredWidth(startWidth + (panel == .scene ? delta : -delta), of: panel)
                    view.displayIfNeeded()
                }
                if next.type == .leftMouseUp { break }
            }
        }
        if let userActions { userActions.trackDivider(track) } else { track() }
    }

    func setContentHeight(_ height: CGFloat, of panel: WorkspacePanel) {
        guard height.isFinite, height >= 0, abs((contentHeights[panel] ?? -1) - height) >= 0.5 else { return }
        contentHeights[panel] = height
        layoutPanes(animated: animatesHeightChange)
    }

    private func setPreferredWidth(_ width: CGFloat, of panel: WorkspacePanel) {
        let range = panel == .scene ? Self.sceneWidthRange : Self.inspectorWidthRange
        // Like the split view's divider, a drag stops where the viewport would lose its clear middle.
        let other = panel == .scene ? (isShown(.inspector) ? displayedWidth(of: .inspector) : 0)
            : (isShown(.scene) ? displayedWidth(of: .scene) : 0)
        let room = view.bounds.width - 2 * Self.edgeInset - Self.minimumClearWidth - other
        let clamped = Double(min(max(min(width, room), range.lowerBound), range.upperBound))
        let layout = preferredLayout
        // The edge sets the widths shown, as a split view's divider does. While a narrow window narrows both panels,
        // the other one keeps the width it shows; keeping its wider remembered width would let it take back what this
        // edge gives up, so the edge would not follow the pointer.
        func kept(_ side: WorkspacePanel, remembered: Double) -> Double {
            guard isShown(side) else { return remembered }
            let shown = Double(displayedWidth(of: side))
            return shown < remembered - 0.5 ? shown : remembered
        }
        preferredLayout = panel == .scene
            ? .init(sceneVisible: layout.sceneVisible, sceneWidth: clamped, inspectorVisible: layout.inspectorVisible,
                    inspectorWidth: kept(.inspector, remembered: layout.inspectorWidth))
            : .init(sceneVisible: layout.sceneVisible, sceneWidth: kept(.scene, remembered: layout.sceneWidth),
                    inspectorVisible: layout.inspectorVisible, inspectorWidth: clamped)
        layoutPanes()
    }

    private func isShown(_ panel: WorkspacePanel) -> Bool {
        panel == .scene ? preferredLayout.sceneVisible : preferredLayout.inspectorVisible
    }

    /// The width a panel shows at the current window width. When both panels do not fit beside the viewport's clear
    /// middle, both give up the same share of their width above the minimum, as the split view did.
    func displayedWidth(of panel: WorkspacePanel) -> CGFloat {
        let layout = preferredLayout
        let scene = min(max(CGFloat(layout.sceneWidth), Self.sceneWidthRange.lowerBound), Self.sceneWidthRange.upperBound)
        let inspector = min(max(CGFloat(layout.inspectorWidth), Self.inspectorWidthRange.lowerBound),
                            Self.inspectorWidthRange.upperBound)
        let room = view.bounds.width - 2 * Self.edgeInset - Self.minimumClearWidth
        let sceneExtra = scene - Self.sceneWidthRange.lowerBound
        let inspectorExtra = inspector - Self.inspectorWidthRange.lowerBound
        let shownExtra = (layout.sceneVisible ? sceneExtra : 0) + (layout.inspectorVisible ? inspectorExtra : 0)
        let shownMinimum = (layout.sceneVisible ? Self.sceneWidthRange.lowerBound : 0)
            + (layout.inspectorVisible ? Self.inspectorWidthRange.lowerBound : 0)
        let fraction = min(1, max(0, room - shownMinimum) / max(1, shownExtra))
        return panel == .scene
            ? Self.sceneWidthRange.lowerBound + sceneExtra * fraction
            : Self.inspectorWidthRange.lowerBound + inspectorExtra * fraction
    }

    private func applyVisibility() {
        scenePanel.isHidden = !preferredLayout.sceneVisible
        inspectorPanel.isHidden = !preferredLayout.inspectorVisible
    }

    fileprivate func layoutPanes(animated: Bool = false) {
        guard isViewLoaded else { return }
        let bounds = view.bounds
        viewportController.view.frame = bounds
        let available = max(0, bounds.height - Self.topInset - Self.edgeInset)
        func frame(for panel: WorkspacePanel) -> NSRect {
            let width = displayedWidth(of: panel)
            // Until the content reports its height, the panel takes the room it has.
            let height = min(available, contentHeights[panel] ?? available).rounded()
            let x = panel == .scene ? Self.edgeInset
                : bounds.maxX - Self.edgeInset - width - WorkspaceFloatingPanelView.handleOverhang
            return NSRect(x: x.rounded(), y: Self.topInset, width: (width + WorkspaceFloatingPanelView.handleOverhang).rounded(),
                          height: height)
        }
        for (panel, view) in [(WorkspacePanel.scene, scenePanel), (.inspector, inspectorPanel)] {
            let target = frame(for: panel)
            guard view.frame != target else { continue }
            // Only a height change from new content glides; window resizes and edge drags follow at once.
            if animated, view.frame.width == target.width, view.frame.minX == target.minX, view.window?.isVisible == true {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.15
                    context.allowsImplicitAnimation = true
                    view.animator().frame = target
                }
            } else {
                view.frame = target
            }
        }
        publishChrome()
    }

    private func publishChrome() {
        guard isViewLoaded, let chrome = userActions?.chrome else { return }
        let bounds = view.bounds
        let bottomLimit = bounds.height - Self.bottomControlBand
        func inset(_ panel: WorkspacePanel, _ view: NSView) -> (full: CGFloat, bottom: CGFloat) {
            guard !view.isHidden else { return (0, 0) }
            let full = (Self.edgeInset + displayedWidth(of: panel)).rounded()
            let reachesBottom = Self.topInset + (contentHeights[panel] ?? .infinity) > bottomLimit
            return (full, reachesBottom ? full : 0)
        }
        let scene = inset(.scene, scenePanel)
        let inspector = inset(.inspector, inspectorPanel)
        if chrome.leading != scene.full { chrome.leading = scene.full }
        if chrome.bottomLeading != scene.bottom { chrome.bottomLeading = scene.bottom }
        if chrome.trailing != inspector.full { chrome.trailing = inspector.full }
        if chrome.bottomTrailing != inspector.bottom { chrome.bottomTrailing = inspector.bottom }

        // The traffic lights stay in the hidden title bar; full screen moves them out of this window.
        var leading = Self.edgeInset
        var centre: CGFloat = 26
        if let window = view.window, !window.styleMask.contains(.fullScreen),
           let zoom = window.standardWindowButton(.zoomButton), zoom.window === window, let superview = zoom.superview,
           !zoom.isHidden {
            let frame = view.convert(superview.convert(zoom.frame, to: nil), from: nil)
            leading = frame.maxX + 14
            centre = frame.midY
        }
        if chrome.titlebarLeading != leading.rounded() { chrome.titlebarLeading = leading.rounded() }
        if chrome.titlebarCentre != centre.rounded() { chrome.titlebarCentre = centre.rounded() }
    }

    func moveKeyboardFocus(forward: Bool) {
        guard let window = view.window else { return }
        let panes: [Pane] = forward ? [.scene, .viewport, .inspector] : [.inspector, .viewport, .scene]
        let current = keyboardPane(in: window)
        if let index = panes.firstIndex(where: { $0 == current }) {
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
        if isHidden(pane) {
            handOffKeyboardFocus(from: pane)
        } else {
            focus([pane] + Pane.allCases.filter { $0 != pane }, in: window)
        }
    }

    private func content(of pane: Pane) -> NSView {
        switch pane {
        case .scene: sceneController.view
        case .viewport: viewportController.view
        case .inspector: inspectorController.view
        }
    }

    private func isHidden(_ pane: Pane) -> Bool {
        switch pane {
        case .scene: scenePanel.isHidden
        case .viewport: false
        case .inspector: inspectorPanel.isHidden
        }
    }

    private func keyboardPane(in window: NSWindow) -> Pane? {
        guard let responder = window.firstResponder as? NSView else { return nil }
        for pane in Pane.allCases {
            let content = content(of: pane)
            if responder.isDescendant(of: content) { return pane }
            if let fieldEditor = responder as? NSTextView, fieldEditor.isFieldEditor,
               let field = fieldEditor.delegate as? NSView, field.isDescendant(of: content) {
                return pane
            }
        }
        return nil
    }

    private func handOffKeyboardFocus(from pane: Pane?) {
        guard let pane, isHidden(pane), let window = view.window, window.attachedSheet == nil else { return }
        let otherSide: Pane = pane == .scene ? .inspector : .scene
        focus([otherSide, .viewport], in: window)
    }

    private func focus(_ panes: [Pane], in window: NSWindow) {
        window.recalculateKeyViewLoop()
        for pane in panes where !isHidden(pane) {
            let content = content(of: pane)
            // Start at the first native control in the pane, skipping the hosting view itself.
            if let control = content.nextValidKeyView, control !== content, control.isDescendant(of: content),
               window.makeFirstResponder(control), keyboardPane(in: window) == pane {
                return
            }
        }
    }

    /// The widths and visibility an older version's NSSplitView saved under `name`, if any.
    private static func legacyLayout(_ name: String) -> WorkspacePanelActions.Layout? {
        guard let frames = UserDefaults.standard.array(forKey: "NSSplitView Subview Frames \(name)") as? [String],
              frames.count == 3 else { return nil }
        func pane(_ index: Int) -> (width: Double, hidden: Bool)? {
            let parts = frames[index].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 5, let width = Double(parts[2]), width.isFinite, width > 0 else { return nil }
            return (width, parts[4] == "YES")
        }
        guard let scene = pane(0), let inspector = pane(2) else { return nil }
        return .init(sceneVisible: !scene.hidden, sceneWidth: scene.width,
                     inspectorVisible: !inspector.hidden, inspectorWidth: inspector.width)
    }
}

/// The window's own drag area behind the floating button bar: drag to move the window, double-click for the
/// system's title-bar double-click action, as on the title bar this window no longer shows.
struct WorkspaceWindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                WorkspaceWindowDragArea.performTitlebarDoubleClick(in: window)
            } else {
                window.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}

    static func performTitlebarDoubleClick(in window: NSWindow) {
        // System Settings › Desktop & Dock › "Double-click a window's title bar to".
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.miniaturize(nil)
        case "None": break
        default: window.zoom(nil)
        }
    }

    /// The workspace window's title bar: hidden, with the content under it and the traffic lights kept.
    static func configure(_ window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = nil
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
            Divider()
            // The floating panels have no split view, so the system's sidebar item may not appear; these keep
            // the documented ⌥⌘S and add ⌥⌘I, the inspector key of Pages and Keynote.
            Button("显示或隐藏场景层级") { panels?.toggle(.scene) }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(panels == nil)
            Button("显示或隐藏检查器") { panels?.toggle(.inspector) }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(panels == nil)
        }
    }
}

#if BALLOONBOX_OFFSCREEN
extension WorkspacePanelController {
    /// Pane frames, visibility and widths without a window, then (with `snapshotURL`) the real workspace drawn
    /// in a hidden window so the floating panels can be looked at.
    static func checkWithoutWindow(snapshotURL: URL? = nil) async throws {
        func plainPane() -> NSViewController {
            let controller = NSViewController()
            controller.view = NSView()
            return controller
        }
        func makePanels(width: CGFloat = 1200, height: CGFloat = 780) -> WorkspacePanelController {
            let controller = WorkspacePanelController(scene: plainPane(), viewport: plainPane(), inspector: plainPane(),
                                                      legacyAutosaveName: nil)
            controller.view.frame = NSRect(x: 0, y: 0, width: width, height: height)
            controller.view.layoutSubtreeIfNeeded()
            return controller
        }
        func resize(_ controller: WorkspacePanelController, width: CGFloat, height: CGFloat = 780) {
            controller.view.frame = NSRect(x: 0, y: 0, width: width, height: height)
            controller.view.layoutSubtreeIfNeeded()
        }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1.5 }

        let panels = makePanels()
        let actions = WorkspacePanelActions()
        actions.controller = panels
        let viewport = panels.viewportController.view.frame
        try OffscreenCheck.require(viewport == panels.view.bounds && !panels.scenePanel.isHidden && !panels.inspectorPanel.isHidden,
                                   "the viewport fills the window and both panels float over it")
        let scene = panels.scenePanel.frame
        let inspector = panels.inspectorPanel.frame
        try OffscreenCheck.require(near(scene.minX, edgeInset) && near(scene.minY, topInset) &&
                                   near(inspector.maxX, 1200 - edgeInset) && near(inspector.minY, topInset) &&
                                   near(panels.scenePanel.glassFrame.width, defaultSceneWidth) &&
                                   near(panels.inspectorPanel.glassFrame.width, defaultInspectorWidth),
                                   "panels sit inset below the button bar at their standard widths: \(scene), \(inspector)")

        panels.setContentHeight(180, of: .scene)
        panels.setContentHeight(5000, of: .inspector)
        try OffscreenCheck.require(near(panels.scenePanel.frame.height, 180) &&
                                   near(panels.inspectorPanel.frame.maxY, 780 - edgeInset),
                                   "a short list keeps a short panel; a long inspector stops at the window and scrolls")
        try OffscreenCheck.require(actions.chrome.leading == edgeInset + defaultSceneWidth && actions.chrome.bottomLeading == 0 &&
                                   actions.chrome.bottomTrailing == edgeInset + defaultInspectorWidth,
                                   "viewport controls move aside only for a panel that reaches the bottom")
        panels.setContentHeight(0, of: .scene)
        try OffscreenCheck.require(panels.scenePanel.frame.height == 0 || panels.scenePanel.frame.height < 1,
                                   "an empty report shrinks the panel")
        panels.setContentHeight(96, of: .scene)

        // Hide, show and remembered widths: what the toolbar toggles and the edge drag change.
        actions.adjustWidth(of: .scene, by: 52)
        actions.adjustWidth(of: .inspector, by: 56)
        try OffscreenCheck.require(near(panels.displayedWidth(of: .scene), 232) && near(panels.displayedWidth(of: .inspector), 330),
                                   "both panel edges resize their panels")
        actions.toggle(.scene)
        try OffscreenCheck.require(panels.scenePanel.isHidden && !panels.inspectorPanel.isHidden && actions.chrome.leading == 0,
                                   "scene toggle leaves the inspector in place and frees the viewport's left side")
        let savedLayout = try OffscreenCheck.value(actions.layout, "workspace layout can be saved")
        let decodedLayout = try JSONDecoder().decode(WorkspacePanelActions.Layout.self, from: JSONEncoder().encode(savedLayout))
        actions.toggle(.scene)
        try OffscreenCheck.require(!panels.scenePanel.isHidden && near(panels.displayedWidth(of: .scene), 232),
                                   "showing the scene panel again keeps its width")
        actions.toggle(.scene)
        actions.toggle(.inspector)
        try OffscreenCheck.require(panels.scenePanel.isHidden && panels.inspectorPanel.isHidden &&
                                   panels.viewportController.view.frame == panels.view.bounds,
                                   "with both panels hidden the viewport keeps the whole window")

        // Narrow and small windows: both panels give up width; a short window still shows the panel top.
        let narrow = makePanels(width: 850, height: 560)
        let narrowActions = WorkspacePanelActions()
        narrowActions.restoreLayout(.init(sceneVisible: true, sceneWidth: 400, inspectorVisible: true, inspectorWidth: 500))
        narrowActions.controller = narrow
        let shown = narrow.displayedWidth(of: .scene) + narrow.displayedWidth(of: .inspector)
        try OffscreenCheck.require(near(850 - 2 * edgeInset - shown, minimumClearWidth) &&
                                   narrow.displayedWidth(of: .scene) >= sceneWidthRange.lowerBound &&
                                   narrow.layout?.sceneWidth == 400 && narrow.layout?.inspectorWidth == 500,
                                   "a narrow window narrows both panels and keeps the remembered widths")
        resize(narrow, width: 1600)
        try OffscreenCheck.require(near(narrow.displayedWidth(of: .scene), 400) && near(narrow.displayedWidth(of: .inspector), 500),
                                   "the remembered widths return when the window widens")
        // An edge moved while the window narrows both panels follows the pointer, as a split view's divider does; the
        // other panel stays as shown.
        resize(narrow, width: 1100)
        narrowActions.restoreLayout(.init(sceneVisible: true, sceneWidth: 300, inspectorVisible: true, inspectorWidth: 400))
        let shownScene = narrow.displayedWidth(of: .scene)
        let shownInspector = narrow.displayedWidth(of: .inspector)
        narrowActions.adjustWidth(of: .scene, by: -20)
        try OffscreenCheck.require(shownScene < 300 && near(narrow.displayedWidth(of: .scene), shownScene - 20) &&
                                   near(narrow.displayedWidth(of: .inspector), shownInspector),
                                   "narrowing the scene panel by 20 pt from \(shownScene) gives " +
                                   "\(narrow.displayedWidth(of: .scene)) and keeps the inspector at \(shownInspector): " +
                                   "\(narrow.displayedWidth(of: .inspector))")
        narrowActions.restoreLayout(decodedLayout)
        try OffscreenCheck.require(narrow.scenePanel.isHidden && !narrow.inspectorPanel.isHidden &&
                                   near(narrow.displayedWidth(of: .inspector), 330) && narrow.view.window == nil,
                                   "a project layout restores visibility and widths without a window")
        print("Floating panels: viewport fills the window; panels inset \(edgeInset) pt below \(topInset) pt, " +
              "height follows content up to the window, widths shrink for narrow windows and return")

        if let snapshotURL { try await snapshotWorkspace(to: snapshotURL) }
    }

    /// Draws the real workspace in a hidden window, with a few scene objects and one selected, and saves it as PNG.
    private static func snapshotWorkspace(to url: URL) async throws {
        _ = NSApplication.shared
        let root = BalloonWorkspaceView(documentOpenEvents: WorkspaceDocumentOpenEvents())
            .frame(minWidth: 850, minHeight: 560)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        WorkspaceWindowDragArea.configure(window)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1200, height: 780))
        defer { window.close() }
        func settle(_ seconds: Double = 0.6) async throws {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                host.view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        try await settle()
        let controller = try OffscreenCheck.value(host.view.firstDescendant(of: WorkspacePanelRootView.self)?.controller,
                                                  "the workspace panels in the window")
        let sceneHeight = controller.scenePanel.frame.height
        let available = 780 - topInset - edgeInset
        try OffscreenCheck.require(!window.isVisible && sceneHeight > 40 && sceneHeight < available &&
                                   controller.viewportController.view.frame.size == NSSize(width: 1200, height: 780),
                                   "the scene panel fits its rows (\(sceneHeight) of \(available) pt) over a full-window viewport")
        let content = try OffscreenCheck.value(window.contentView, "window content")
        let image = try OffscreenCheck.value(content.bitmapImageRepForCachingDisplay(in: content.bounds), "window bitmap")
        content.cacheDisplay(in: content.bounds, to: image)
        let png = try OffscreenCheck.value(image.representation(using: .png, properties: [:]), "window PNG")
        try png.write(to: url, options: .atomic)
        print("Workspace window drawn without showing it: \(image.pixelsWide) × \(image.pixelsHigh), " +
              "scene panel \(Int(sceneHeight)) pt high, inspector \(Int(controller.inspectorPanel.frame.height)) pt")
        try await checkPanelsOverViewport(controller, window: window, settle: settle)
    }

    /// Cross checks that need the real panels over the real viewport (BX-21): the gizmo does not light under a panel,
    /// and a typed size reaches its object however its field loses focus.
    private static func checkPanelsOverViewport(_ controller: WorkspacePanelController, window: NSWindow,
                                                settle: (Double) async throws -> Void) async throws {
        let viewport = try OffscreenCheck.value(controller.viewportController.view.firstDescendant(of: WorkspaceARView.self),
                                                "the 3D viewport")
        let state = try OffscreenCheck.value(viewport.offscreenSceneState, "workspace scene")
        let history = try OffscreenCheck.value(state.sceneHistory, "workspace history")
        state.isPaused = true
        let selected = try OffscreenCheck.value(state.selectedObject, "the selected default object")

        // BX-46: as an AppKit field sends its action when editing ends, the typed size goes to the object it was typed
        // for, also when a viewport click selects another object or starts a camera drag in the same event.
        _ = state.edit("添加方块") { state.add(.box) }
        let box = try OffscreenCheck.value(state.selectedObject, "the added box")
        try await settle(0.6)
        func textFields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { subview in (subview as? NSTextField).map { [$0] } ?? [] } +
                view.subviews.flatMap { textFields(in: $0) }
        }
        func field(_ name: String) throws -> NSTextField {
            let fields = textFields(in: controller.inspectorPanel)
            return try OffscreenCheck.value(fields.first {
                $0.placeholderString == name || $0.accessibilityLabel() == name
            }, "the field \(name) among \(fields.map { "\($0.placeholderString ?? "")|\($0.accessibilityLabel() ?? "")" })")
        }
        func type(_ text: String, into name: String) async throws -> NSTextView {
            let target = try field(name)
            try OffscreenCheck.require(window.makeFirstResponder(target), "focus \(name)")
            try await settle(0.2)
            let editor = try OffscreenCheck.value(target.currentEditor() as? NSTextView, "the field editor of \(name)")
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            try await settle(0.2)
            return editor
        }
        func width() -> Float? { state.workspaceObject(box.id)?.size.x }
        let widthName = "宽（X，毫米）"

        try await type("250", into: widthName).insertTab(nil)
        try await settle(0.3)
        try OffscreenCheck.require(width() == 0.25, "Tab commits the typed width: \(width() ?? -1)")
        _ = try await type("300", into: widthName)
        // What a left press on another object does first: the viewport takes focus, then selects that object.
        window.makeFirstResponder(viewport)
        state.selection = selected.id
        try await settle(0.3)
        try OffscreenCheck.require(width() == 0.3, "clicking another object in the viewport commits the typed width: \(width() ?? -1)")
        state.selection = box.id
        try await settle(0.6)
        _ = try await type("350", into: widthName)
        // A press on the background starts a camera drag after taking focus.
        window.makeFirstResponder(viewport)
        let drag = history.begin("环绕视图")
        try await settle(0.3)
        try OffscreenCheck.require(width() == 0.35 && history.owns(drag),
                                   "the typed width commits without ending the camera drag: \(width() ?? -1), drag kept \(history.owns(drag))")
        history.end(drag, changed: false)
        let rows = history.rows.count
        let editor = try await type("999", into: widthName)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        window.makeFirstResponder(viewport)
        _ = try await type("abc", into: widthName)
        window.makeFirstResponder(viewport)
        try await settle(0.3)
        try OffscreenCheck.require(width() == 0.35 && history.rows.count == rows, "Esc and text that is not a number change nothing")
        print("Size fields: Tab, a click on another object and a camera drag commit the typed width to its box; Esc and text do not")
        try await checkAnchorFields(controller, window: window, viewport: viewport, state: state, history: history,
                                    other: box.id, field: field, typeInto: type, settle: settle)

        // BX-47 × BX-48: tracking areas follow the viewport's rect, not what floats over it.
        state.selection = selected.id
        try await settle(0.6)
        let clear = try OffscreenCheck.value(viewport.offscreenSelectedArrowInWindow, "the Y arrow in the clear middle")
        try OffscreenCheck.require(viewport.offscreenHoverLights(atWindowPoint: clear), "the Y arrow lights in the clear middle")
        let inspector = controller.inspectorPanel.convert(controller.inspectorPanel.glassFrame, to: nil).insetBy(dx: 24, dy: 24)
        // Slide the object right until its arrow is under the inspector (secant steps; the view is in perspective).
        var previous = (offset: Float(0), x: clear.x)
        var offset: Float = 0.1
        var covered = clear
        for _ in 0..<8 {
            state.setPosition(selected.position + [offset, 0, 0], for: selected.id)
            try await settle(0.3)
            covered = try OffscreenCheck.value(viewport.offscreenSelectedArrowInWindow, "the moved Y arrow")
            if inspector.contains(covered) { break }
            let perMetre = (covered.x - previous.x) / CGFloat(offset - previous.offset)
            try OffscreenCheck.require(perMetre > 1, "moving the object right moves its arrow right on screen")
            previous = (offset, covered.x)
            offset += Float((inspector.midX - covered.x) / perMetre)
        }
        try OffscreenCheck.require(inspector.contains(covered), "the Y arrow \(covered) lies under the inspector \(inspector)")
        try OffscreenCheck.require(!viewport.offscreenHoverLights(atWindowPoint: covered),
                                   "the pointer over the inspector does not light the arrow under it")
        state.setPosition(selected.position, for: selected.id)
        try await settle(0.3)
        print("Panels over the viewport: the Y arrow lights in the clear middle, not under the inspector")
    }

    /// BX-21: a balloon anchor's world target typed in the inspector reaches that balloon's anchor however its field
    /// loses focus, as the size fields do; Esc keeps it, and undo right after a commit takes the move back.
    private static func checkAnchorFields(_ controller: WorkspacePanelController, window: NSWindow,
                                          viewport: WorkspaceARView, state: SceneState, history: ProjectActionHistory,
                                          other: UUID, field: (String) throws -> NSTextField,
                                          typeInto: (String, String) async throws -> NSTextView,
                                          settle: (Double) async throws -> Void) async throws {
        _ = state.edit("添加气球") { state.add(.balloon) }
        let balloon = try OffscreenCheck.value(state.selectedObject, "the added balloon")
        let top = try OffscreenCheck.value(await WorkspaceSurfacePicker.pick(
            in: state, origin: balloon.position + [0, balloon.size.y / 2 + 1, 0], direction: [0, -1, 0],
            visibleIDs: [balloon.id]), "a surface pick on the balloon's top")
        // The anchor's row opens as it appears: the hidden window routes no click to its disclosure chevron.
        OffscreenInspectorOptions.opensAnchorRows = true
        defer { OffscreenInspectorOptions.opensAnchorRows = false }
        try OffscreenCheck.require(state.edit("添加局部锚点", { state.addSurfaceAnchor(at: top) }) == true,
                                   "an anchor on the balloon's top")
        try await settle(0.6)
        let xName = "锚点1世界位置 X（米）"
        _ = try field(xName)
        func x() -> Double? { state.importedSurfaceAnchor(on: balloon.id, at: 0)?.worldTargetMetres.x }
        func near(_ value: Double?, _ target: Double) -> Bool { value.map { abs($0 - target) < 1e-6 } ?? false }
        // Targets a few centimetres beside where the anchor was added, written as typed.
        let start = try OffscreenCheck.value(x(), "the new anchor's X")
        func typed(_ offset: Double) -> (text: String, value: Double) {
            let text = String(format: "%.3f", start + offset)
            return (text, Double(Float(text) ?? .nan))
        }

        let first = typed(0.05), second = typed(0.07)
        _ = try await typeInto(first.text, xName)
        // A press on another object in the viewport takes focus first, then selects it.
        window.makeFirstResponder(viewport)
        state.selection = other
        try await settle(0.3)
        try OffscreenCheck.require(near(x(), first.value), "clicking another object commits the typed anchor X: \(x() ?? -1)")
        state.selection = balloon.id
        try await settle(0.6)
        let rows = history.rows.count
        // Return commits and keeps the field focused; undo right after takes the move back, as in an inspector.
        try await typeInto(second.text, xName).insertNewline(nil)
        try await settle(0.3)
        try OffscreenCheck.require(near(x(), second.value) && history.rows.count == rows + 1,
                                   "Return commits the typed anchor X as one history row: \(x() ?? -1)")
        // ⌘Z with the field still focused and nothing typed since Return.
        try OffscreenCheck.require(WorkspaceUndoCommand.undo.perform(in: window, history: history), "undo from the field")
        try await settle(0.3)
        let undone = x()
        let shown = try field(xName).currentEditor()?.string ?? ""
        window.makeFirstResponder(viewport)
        try await settle(0.3)
        try OffscreenCheck.require(near(undone, first.value) && near(x(), first.value) &&
                                   Float(shown).map { abs(Double($0) - first.value) < 1e-6 } == true,
                                   "undo right after Return takes the anchor X back to \(first.value): \(undone ?? -1), " +
                                   "the field shows \(shown), after leaving it \(x() ?? -1)")
        let committed = x()
        let editor = try await typeInto(typed(0.09).text, xName)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        window.makeFirstResponder(viewport)
        state.selection = other
        try await settle(0.3)
        try OffscreenCheck.require(x() == committed, "Esc keeps the anchor X: \(x() ?? -1)")
        print("Anchor fields: a click on another object and Return commit the typed X to its balloon's anchor; " +
              "⌘Z right after Return takes it back; Esc does not commit")
    }
}

private extension NSView {
    func firstDescendant<T: NSView>(of type: T.Type) -> T? {
        for subview in subviews {
            if let match = subview as? T ?? subview.firstDescendant(of: type) { return match }
        }
        return nil
    }
}
#endif
