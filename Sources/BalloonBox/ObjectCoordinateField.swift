import AppKit
import Observation
import QuartzCore
import SwiftUI

// The visible rounded summary is never a coordinate edit.
struct ObjectCoordinateDraft<Value: BinaryFloatingPoint> {
    private var input: String?

    /// Whether text was typed that is not yet committed or discarded.
    var hasInput: Bool { input != nil }

    func display(_ value: Value, focused: Bool, locale: Locale) -> String {
        if let input { return input }
        let style = FloatingPointFormatStyle<Value>(locale: locale)
        let digits = Value.significandBitCount <= Float.significandBitCount ? 9 : 17
        return (focused
            ? style.grouping(.never).precision(.significantDigits(1...digits))
            : style.precision(.fractionLength(0...3))).format(value)
    }

    mutating func replace(_ text: String, current: Value, locale: Locale) {
        guard text != display(current, focused: true, locale: locale) else { return }
        input = text
    }

    mutating func finish(current: Value, locale: Locale) -> Value? {
        defer { input = nil }
        guard let input else { return nil }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let format = FloatingPointFormatStyle<Value>(locale: locale)
        guard let match = try? format.consuming(text, startingAt: text.startIndex, in: text.startIndex..<text.endIndex),
              match.upperBound == text.endIndex,
              match.output.isFinite, match.output != current else { return nil }
        return match.output
    }
}

/// A coordinate that a drag or a running step changes on every frame. The field reads the live
/// value itself, as the viewport applies poses, so a moving object re-evaluates no SwiftUI view and
/// re-measures no layout. The rounded summary shows while idle, full precision while focused; Return or leaving the
/// field commits, as editing ends, so a value typed before a click that changes the selection still reaches its owner;
/// Esc reverts.
struct LiveCoordinateField: NSViewRepresentable {
    /// What the field shows. A new identity discards a draft and observes the new value.
    let identity: AnyHashable
    let accessibilityLabel: String
    /// Called with observation tracking: a change to anything it reads refreshes the field.
    let value: @MainActor () -> Float?
    let onCommit: @MainActor (Float) -> Void

    func makeNSView(context: Context) -> LiveCoordinateFieldView { LiveCoordinateFieldView() }

    func updateNSView(_ view: LiveCoordinateFieldView, context: Context) {
        view.field.isEnabled = context.environment.isEnabled
        view.field.setAccessibilityLabel(accessibilityLabel)
        view.field.configure(identity: identity, locale: context.environment.locale, value: value, onCommit: onCommit)
    }

    static func dismantleNSView(_ view: LiveCoordinateFieldView, coordinator: ()) {
        view.field.stopObserving()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: LiveCoordinateFieldView, context: Context) -> CGSize? {
        // Fills the row like a text field. The height never depends on the digits shown.
        CGSize(width: proposal.width ?? LiveCoordinateFieldView.idealWidth, height: view.field.lineHeight)
    }
}

/// Holds the text field 2 pt wider on each side, as SwiftUI places its own text fields,
/// so the right-aligned digits line up with the other rows' values.
final class LiveCoordinateFieldView: NSView {
    static let idealWidth: CGFloat = 96
    let field = LiveCoordinateTextField()

    init() {
        super.init(frame: .zero)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("created in code") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: field.lineHeight) }
    override func invalidateIntrinsicContentSize() {}

    override func layout() {
        super.layout()
        field.frame = bounds.insetBy(dx: -2, dy: 0)
    }
}

final class LiveCoordinateTextField: NSTextField, NSTextFieldDelegate {
    private(set) var lineHeight: CGFloat = 16
    private var identity: AnyHashable?
    private var locale = Locale.current
    private var value: (@MainActor () -> Float?)?
    private var onCommit: (@MainActor (Float) -> Void)?
    private var shown: Float?
    private var draft = ObjectCoordinateDraft<Float>()
    private lazy var refresh = LiveDisplayRefresh(view: self)
    #if BALLOONBOX_OFFSCREEN
    /// Rounded values the fields have shown, for the on-screen frame-rate diagnostic.
    static var shownTextChanges = 0
    #endif

    init() {
        super.init(frame: .zero)
        // The configuration SwiftUI gives a labelled text field in a grouped form.
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        alignment = .right
        lineBreakMode = .byClipping
        font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        cell?.isScrollable = true
        cell?.wraps = false
        delegate = self
        stringValue = "0"
        lineHeight = ceil(cell?.cellSize.height ?? 16)
        stringValue = ""
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("created in code") }

    // A new value redraws the field only; its size does not follow the digits.
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: lineHeight) }
    override func invalidateIntrinsicContentSize() {}

    func configure(identity: AnyHashable, locale: Locale, value: @escaping @MainActor () -> Float?,
                   onCommit: @escaping @MainActor (Float) -> Void) {
        self.value = value
        self.onCommit = onCommit
        let localeChanged = self.locale != locale
        self.locale = locale
        if self.identity != identity {
            self.identity = identity
            draft = ObjectCoordinateDraft()
            refresh.start { [weak self] in
                guard let self, let value = self.value else { return }
                self.show(value())
            }
        } else if localeChanged {
            show(shown)
        }
    }

    func stopObserving() {
        value = nil
        refresh.stop()
    }

    /// Whether the field holds typed text it has not committed. Without it, undo and redo go to the project, as in an
    /// inspector: after Return the field stays focused, and the next ⌘Z takes back the value just committed.
    var holdsTypedValue: Bool { draft.hasInput }

    /// Commits typed text as Return does and keeps the field focused, so a save, close, project switch or history
    /// jump includes the value the field shows, as a document commits the edit in progress before saving (BX-21).
    func commitTypedValue() {
        guard draft.hasInput, let current = value?() ?? shown else { return }
        if let edited = draft.finish(current: current, locale: locale) { onCommit?(edited) }
        draft = ObjectCoordinateDraft()
        shown = value?() ?? shown
        showFocused()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        refresh.windowWillChange()
    }

    private func show(_ reading: Float?) {
        guard let reading else { return }
        shown = reading
        guard let editor = currentEditor() as? NSTextView else {
            let text = draft.display(reading, focused: false, locale: locale)
            if stringValue != text {
                stringValue = text
                #if BALLOONBOX_OFFSCREEN
                Self.shownTextChanges += 1
                #endif
            }
            return
        }
        // Typed text stays; otherwise the focused field follows the live value at full precision.
        let text = draft.display(reading, focused: true, locale: locale)
        guard editor.string != text else { return }
        let length = (editor.string as NSString).length
        let selectedAll = length > 0 && editor.selectedRange() == NSRange(location: 0, length: length)
        editor.string = text
        let newLength = (text as NSString).length
        editor.setSelectedRange(selectedAll ? NSRange(location: 0, length: newLength) : NSRange(location: newLength, length: 0))
    }

    private func showFocused() {
        guard let shown, let editor = currentEditor() as? NSTextView else { return }
        editor.string = draft.display(shown, focused: true, locale: locale)
        editor.selectAll(nil)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        showFocused()
        return true
    }

    override func textDidChange(_ notification: Notification) {
        if let shown, let editor = currentEditor() { draft.replace(editor.string, current: shown, locale: locale) }
        super.textDidChange(notification)
    }

    override func textDidEndEditing(_ notification: Notification) {
        let current = value?() ?? shown
        if let current, let edited = draft.finish(current: current, locale: locale) { onCommit?(edited) }
        draft = ObjectCoordinateDraft()
        super.textDidEndEditing(notification)
        // Return keeps the field focused; leaving it shows the rounded summary of the committed value.
        shown = value?() ?? shown
        if currentEditor() != nil {
            showFocused()
        } else if let shown {
            stringValue = draft.display(shown, focused: false, locale: locale)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        // Esc discards the typed value and keeps the field focused.
        draft = ObjectCoordinateDraft()
        showFocused()
        return true
    }
}

/// Edits typed but not yet committed, which a save, close, project switch or history jump commits first, as a document
/// asks its editors to commit before saving (NSEditor `commitEditing`, BX-21). A focused coordinate field is found
/// through the first responder; another editor, such as an in-place rename, registers while it is open.
@MainActor
enum EditsInProgress {
    private static var commits: [AnyHashable: @MainActor () -> Void] = [:]

    /// `commit` ends the edit with what was typed, as acting elsewhere would; it replaces any earlier one of `owner`.
    static func register(_ owner: AnyHashable, commit: @escaping @MainActor () -> Void) { commits[owner] = commit }

    static func end(_ owner: AnyHashable) { commits[owner] = nil }

    /// Commits the edits in progress in every window and popover.
    static func commit() {
        for window in NSApp?.windows ?? [] {
            guard let responder = window.firstResponder else { continue }
            let field = ((responder as? NSTextView)?.delegate as? LiveCoordinateTextField) ?? (responder as? LiveCoordinateTextField)
            field?.commitTypedValue()
        }
        // Each commit ends its own registration.
        for commit in Array(commits.values) { commit() }
    }
}

/// Shows a value a running step or drag changes on every frame in an AppKit view inside a SwiftUI form. The view
/// reads the live value itself, so a change redraws that view only and re-evaluates no SwiftUI view or form layout.
/// A visible view follows the value once per display refresh, at most 60 times a second, however often it changes:
/// a pointer drag publishes at the pointer's rate, and every new text costs a redraw in the window's commit.
@MainActor
final class LiveDisplayRefresh {
    private weak var view: NSView?
    private var show: (@MainActor () -> Void)?
    private var observation = 0
    private var link: CADisplayLink?
    private var pending = false

    init(view: NSView) { self.view = view }

    /// Calls `show` now and again after anything it read through observation tracking changes.
    func start(_ show: @escaping @MainActor () -> Void) {
        self.show = show
        observe()
    }

    func stop() {
        observation &+= 1
        show = nil
        stopLink()
    }

    /// Call as the view moves to another window: a display link belongs to one window's display, and the next
    /// change makes a new one.
    func windowWillChange() { stopLink() }

    private func observe() {
        observation &+= 1
        let current = observation
        guard let show else { return }
        withObservationTracking { show() } onChange: { [weak self] in
            // The observed models are main-actor isolated, so this runs on the main thread while
            // the change is being made; the view reads the new value later.
            guard Thread.isMainThread else {
                Task { @MainActor [weak self] in self?.valueWillChange(observation: current) }
                return
            }
            MainActor.assumeIsolated { self?.valueWillChange(observation: current) }
        }
    }

    /// One refresh per display frame however many changes were published in it. Without a visible
    /// window (no refreshes arrive) the view refreshes in the next main-actor turn instead.
    private func valueWillChange(observation current: Int) {
        guard observation == current else { return }
        guard let window = view?.window, window.occlusionState.contains(.visible), let view else {
            Task { @MainActor [weak self] in
                guard let self, self.observation == current else { return }
                self.observe()
            }
            return
        }
        if link == nil {
            let link = view.displayLink(target: LiveDisplayRefreshTarget(self),
                                        selector: #selector(LiveDisplayRefreshTarget.refresh(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        pending = true
        link?.isPaused = false
    }

    /// The link keeps running while the value changes every frame and pauses after a frame without one.
    fileprivate func refreshFromDisplay() {
        guard pending else {
            link?.isPaused = true
            return
        }
        pending = false
        observe()
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        guard pending else { return }
        pending = false
        // The change already arrived; show it now rather than wait for one that may not come.
        let current = observation
        Task { @MainActor [weak self] in
            guard let self, self.observation == current else { return }
            self.observe()
        }
    }
}

/// The display link retains its target; this one does not keep the refresh alive.
@MainActor
private final class LiveDisplayRefreshTarget: NSObject {
    private weak var refresh: LiveDisplayRefresh?

    init(_ refresh: LiveDisplayRefresh) { self.refresh = refresh }

    @objc func refresh(_ link: CADisplayLink) {
        guard let refresh else {
            link.invalidate()
            return
        }
        refresh.refreshFromDisplay()
    }
}

/// A read-only value a running step changes on every frame, such as an inflating balloon's gas. Like
/// `LiveCoordinateField`, it reads the value itself, so the change redraws this text only.
struct LiveReadoutText: NSViewRepresentable {
    /// What the text shows. A new identity observes the new value.
    let identity: AnyHashable
    /// The widest text expected, which sets the ideal width, so a long row label keeps the value on its line.
    let widest: String
    /// Called with observation tracking: a change to anything it reads refreshes the text.
    let text: @MainActor () -> String

    func makeNSView(context: Context) -> LiveReadoutLabel { LiveReadoutLabel() }

    func updateNSView(_ view: LiveReadoutLabel, context: Context) {
        view.configure(identity: identity, text: text)
    }

    static func dismantleNSView(_ view: LiveReadoutLabel, coordinator: ()) {
        view.stopObserving()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: LiveReadoutLabel, context: Context) -> CGSize? {
        // Fills the row's value column. Neither size depends on the text shown.
        guard let width = proposal.width, width.isFinite else {
            return CGSize(width: view.width(of: widest), height: view.lineHeight)
        }
        return CGSize(width: width, height: view.lineHeight)
    }
}

final class LiveReadoutLabel: NSTextField {
    private(set) var lineHeight: CGFloat = 16
    private var identity: AnyHashable?
    private var text: (@MainActor () -> String)?
    private lazy var refresh = LiveDisplayRefresh(view: self)
    #if BALLOONBOX_OFFSCREEN
    /// Texts the readouts have shown, for the on-screen frame-rate diagnostic.
    static var shownTextChanges = 0
    #endif

    init() {
        super.init(frame: .zero)
        // A grouped form's value: right-aligned secondary text, digits of one width so a moving number stays put.
        isEditable = false
        isSelectable = true
        isBordered = false
        isBezeled = false
        drawsBackground = false
        alignment = .right
        lineBreakMode = .byTruncatingTail
        textColor = .secondaryLabelColor
        font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        cell?.wraps = false
        stringValue = "0"
        lineHeight = ceil(cell?.cellSize.height ?? 16)
        stringValue = ""
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("created in code") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: lineHeight) }
    override func invalidateIntrinsicContentSize() {}

    func width(of text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font as Any]).width) + 4
    }

    func configure(identity: AnyHashable, text: @escaping @MainActor () -> String) {
        self.text = text
        guard self.identity != identity else { return }
        self.identity = identity
        refresh.start { [weak self] in
            guard let self, let text = self.text?() else { return }
            if self.stringValue != text {
                self.stringValue = text
                #if BALLOONBOX_OFFSCREEN
                Self.shownTextChanges += 1
                #endif
            }
        }
    }

    func stopObserving() {
        text = nil
        refresh.stop()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        refresh.windowWillChange()
    }
}
