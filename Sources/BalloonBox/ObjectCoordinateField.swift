import AppKit
import Observation
import QuartzCore
import SwiftUI

struct ObjectCoordinateField<Value: BinaryFloatingPoint>: View {
    let name: String
    let value: Value
    let onCommit: (Value) -> Void
    @Environment(\.locale) private var locale
    @FocusState private var isFocused: Bool
    @State private var draft = ObjectCoordinateDraft<Value>()

    var body: some View {
        TextField(name, text: Binding(
            get: { draft.display(value, focused: isFocused, locale: locale) },
            set: {
                if isFocused { draft.replace($0, current: value, locale: locale) }
            }
        ))
        .monospacedDigit()
        .focused($isFocused)
        .onSubmit(commit)
        .onExitCommand {
            if isFocused { draft = ObjectCoordinateDraft() }
        }
        .onChange(of: isFocused) { _, focused in
            if !focused { commit() }
        }
    }

    private func commit() {
        if let edited = draft.finish(current: value, locale: locale) { onCommit(edited) }
    }
}

// The visible rounded summary is never a coordinate edit.
struct ObjectCoordinateDraft<Value: BinaryFloatingPoint> {
    private var input: String?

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
/// re-measures no layout. Display, parsing and commits follow `ObjectCoordinateField`: the rounded
/// summary while idle, full precision while focused, Return or leaving the field commits, Esc reverts.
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
    private var observation = 0
    /// A visible field follows a moving value once per display refresh, at most 60 times a second as
    /// physics publishes, however often poses change: a pointer drag publishes at the pointer's rate,
    /// and every new text costs a layout and redraw in the window's commit.
    private var refreshLink: CADisplayLink?
    private var refreshPending = false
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
            observe()
        } else if localeChanged {
            show(shown)
        }
    }

    func stopObserving() {
        observation &+= 1
        value = nil
        stopRefreshLink()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // A display link belongs to one window's display; the next change makes a new one.
        stopRefreshLink()
    }

    private func observe() {
        observation &+= 1
        let current = observation
        guard let value else { return }
        let reading = withObservationTracking { value() } onChange: { [weak self] in
            // The observed models are main-actor isolated, so this runs on the main thread while
            // the change is being made; the field reads the new value later.
            guard Thread.isMainThread else {
                Task { @MainActor [weak self] in self?.valueWillChange(observation: current) }
                return
            }
            MainActor.assumeIsolated { self?.valueWillChange(observation: current) }
        }
        show(reading)
    }

    /// One refresh per display frame however many poses were published in it. Without a visible
    /// window (no refreshes arrive) the field refreshes in the next main-actor turn instead.
    private func valueWillChange(observation current: Int) {
        guard observation == current else { return }
        guard let window, window.occlusionState.contains(.visible) else {
            Task { @MainActor [weak self] in
                guard let self, self.observation == current else { return }
                self.observe()
            }
            return
        }
        if refreshLink == nil {
            let link = displayLink(target: LiveCoordinateRefreshTarget(self),
                                   selector: #selector(LiveCoordinateRefreshTarget.refresh(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            refreshLink = link
        }
        refreshPending = true
        refreshLink?.isPaused = false
    }

    /// The link keeps running while the value changes every frame and pauses after a frame without one.
    fileprivate func refreshFromDisplay() {
        guard refreshPending else {
            refreshLink?.isPaused = true
            return
        }
        refreshPending = false
        observe()
    }

    private func stopRefreshLink() {
        refreshLink?.invalidate()
        refreshLink = nil
        guard refreshPending else { return }
        refreshPending = false
        // The change already arrived; show it now rather than wait for one that may not come.
        let current = observation
        Task { @MainActor [weak self] in
            guard let self, self.observation == current else { return }
            self.observe()
        }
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
        // Esc discards the typed value and keeps the field focused, like `ObjectCoordinateField`.
        draft = ObjectCoordinateDraft()
        showFocused()
        return true
    }
}

/// The display link retains its target; this one does not keep the field alive.
@MainActor
private final class LiveCoordinateRefreshTarget: NSObject {
    private weak var field: LiveCoordinateTextField?

    init(_ field: LiveCoordinateTextField) { self.field = field }

    @objc func refresh(_ link: CADisplayLink) {
        guard let field else {
            link.invalidate()
            return
        }
        field.refreshFromDisplay()
    }
}
