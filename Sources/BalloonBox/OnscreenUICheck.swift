#if BALLOONBOX_OFFSCREEN
import AppKit
import Metal
import QuartzCore
import SwiftUI
import simd

/// `--onscreen-ui-check <output-directory> <depth-photo> [hdr-photo]`
///
/// Interactions only a visible, active window receives: hidden windows get no SwiftUI clicks and cannot become
/// key. Like `--onscreen-frame-rate` it shows the real workspace in front, here for about half a minute, and
/// drives it with NSEvents posted to the app's event queue: its own run loop dispatches them through
/// `NSApp.sendEvent`, so gesture recognizers, local monitors, key equivalents, mouse-tracking loops and the
/// responder chain handle them as they handle the user's. Run it while the Mac is idle. Each item is
/// reported pass or fail with what was observed, and the command fails if any item fails. With an HDR photo it
/// also reads back what the photo pane's Metal layer presents with HDR on and off, and the display's EDR headroom.
@MainActor
enum OnscreenUICheck {
    struct Item: Codable {
        let name: String
        var passed: Bool
        var observed: String
    }

    struct Report: Codable {
        var system: String
        var screen: String
        var fullKeyboardAccess: Bool
        var items: [Item] = []
        var edr: [String: String] = [:]

        var markdown: String {
            var lines = ["# BalloonBox on-screen UI check", "", "- \(system); \(screen); Full Keyboard Access (system setting): " +
                         "\(fullKeyboardAccess)", "", "| Item | Result | Observed |", "|---|---|---|"]
            for item in items {
                lines.append("| \(item.name) | \(item.passed ? "pass" : "FAIL") | " +
                             item.observed.replacingOccurrences(of: "|", with: "/") + " |")
            }
            if !edr.isEmpty {
                lines += ["", "## EDR", ""]
                lines += edr.sorted { $0.key < $1.key }.map { "- \($0.key): \($0.value)" }
            }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    private final class Outcome {
        var failed: [String] = []
    }

    /// With the system's Full Keyboard Access on, the light rows are reached with Tab; otherwise they are clicked,
    /// as a pointer user does. (Neither a volatile nor a launch-argument `AppleKeyboardUIMode` turns it on.)
    static func run(output: URL, photo: URL, hdrPhoto: URL?) throws {
        let outcome = Outcome()
        try OnscreenFrameRate.runInAppEventLoop(output: output, inputs: [photo] + [hdrPhoto].compactMap(\.self)) { app in
            outcome.failed = try await check(app: app, output: output, photo: photo, hdrPhoto: hdrPhoto)
        }
        try OffscreenCheck.require(outcome.failed.isEmpty, "on-screen UI items (failed: \(outcome.failed.joined(separator: ", ")))")
    }

    private static func check(app: NSApplication, output: URL, photo: URL, hdrPhoto: URL?) async throws -> [String] {
        // Without the front (another app's alert, say) only the EDR reading runs: it needs a visible window, not a key one.
        let (window, screen) = try await OnscreenFrameRate.showWorkspace(app: app, mustBeActive: false)
        let active = window.isKeyWindow
        let frontmost = NSWorkspace.shared.frontmostApplication?.localizedName ?? "another app"
        let input = SyntheticInput()
        input.install()
        let exportFolder = output.appendingPathComponent("object-export", isDirectory: true)
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        WorkspaceObjectExport.offscreenDestinationFolder = exportFolder
        defer {
            WorkspaceObjectExport.offscreenDestinationFolder = nil
            input.remove()
            for other in NSApp.windows where other !== window && other.isVisible { other.close() }
            window.close()
        }
        var viewport: WorkspaceARView?
        for _ in 0..<100 where viewport?.offscreenSceneState == nil {
            try await Task.sleep(for: .milliseconds(100))
            viewport = window.contentView.flatMap { OnscreenFrameRate.findViewport(in: $0) }
        }
        let state = try OffscreenCheck.value(viewport?.offscreenSceneState, "workspace scene")
        let history = try OffscreenCheck.value(state.sceneHistory, "workspace history")
        state.isPaused = true

        var report = Report(system: ProcessInfo.processInfo.operatingSystemVersionString,
                            screen: "\(screen.localizedName), up to \(screen.maximumFramesPerSecond) Hz",
                            fullKeyboardAccess: NSApp.isFullKeyboardAccessEnabled)
        func record(_ name: String, _ body: () async throws -> (Bool, String)) async {
            let released = input.releasedTrackingLoops
            var item: Item
            do {
                let (passed, observed) = try await body()
                item = Item(name: name, passed: passed, observed: observed)
            } catch {
                item = Item(name: name, passed: false, observed: "\(error.localizedDescription)")
            }
            if input.releasedTrackingLoops > released {
                item.passed = false
                item.observed += "; a control kept tracking the mouse after its release and the watchdog ended it"
            }
            report.items.append(item)
            try? write(report, to: output)
            print("\(item.passed ? "pass" : "FAIL") \(name): \(item.observed)")
            fflush(stdout)
        }
        let ui = WorkspaceUI(window: window, state: state, input: input)
        // An interaction runs only with the window key; otherwise it is reported as not run.
        func interaction(_ name: String, _ body: () async throws -> (Bool, String)) async {
            guard active else {
                report.items.append(Item(name: name, passed: false,
                                         observed: "not run: \(frontmost) kept the front, so the window could not become key"))
                return
            }
            await record(name, body)
        }

        // 1. Scene list: double-click renames in place; Return commits, Esc cancels. 2. The row's 「重命名」.
        await interaction("scene-list double-click rename, Return commits") {
            try await ui.renameByDoubleClick(row: 0, typing: "4242", finish: .return)
        }
        await interaction("scene-list double-click rename, Esc cancels") {
            try await ui.renameByDoubleClick(row: 0, typing: "9999", finish: .escape)
        }
        await interaction("scene-list right-click 重命名") {
            try await ui.renameFromContextMenu(row: 0, typing: "5151")
        }

        // The photography scenes below use the depth photo, registered as the frame-rate run does.
        var importError: Error?
        let task = try OffscreenCheck.value(history.startPhotoImport(from: photo, applyCameraExif: true) { importError = $0 },
                                            "start the photo import")
        await task.value
        if let importError { throw importError }
        let photography = history.offscreenPhotography
        // The photo pane's own keyboard pick, while the relative depth still needs its reference point.
        if photography.needsDepthScale {
            try await Task.sleep(for: .milliseconds(500))
            await interaction("photo pane keyboard pick matches a click (depth reference)") {
                try await ui.photoKeyboardPickMatchesClick(photography: photography)
            }
        }
        if photography.needsDepthScale {
            try OffscreenCheck.require(state.edit("选择深度参考点") { photography.selectReference(at: [0.42, 0.62]) } == true,
                                       "pick the depth reference")
            try OffscreenCheck.require(state.edit("对齐照片深度") { photography.alignDepth(referenceMetres: 2) } == true,
                                       "align the photo depth")
        }
        try await Task.sleep(for: .milliseconds(500))

        // 3. The photography light list: ⌫ deletes the focused added light, or without Full Keyboard Access (no row
        // can be focused) the clicked one, as in the Finder (decision 11); on the key and fill it does nothing.
        let row = NSApp.isFullKeyboardAccessEnabled ? "focused" : "clicked (Full Keyboard Access off)"
        await interaction("light list ⌫ on a \(row) added light") {
            try await ui.deleteFocusedLight(photography: photography)
        }
        await interaction("light list ⌫ on the \(row) key and fill rows") {
            try await ui.deleteOnEstimatedLights(photography: photography)
        }
        await ui.closePopovers()

        // 4. The depth editor: keyboard cursor pick against a click, then an occlusion mask stroke and its undo.
        await interaction("depth canvas keyboard pick matches a click") {
            try await ui.keyboardPickMatchesClick(photography: photography)
        }
        await interaction("depth editor occlusion mask stroke, then undo") {
            try await ui.maskStrokeAndUndo(photography: photography)
        }
        await ui.closeDepthEditor(photography: photography)

        // 5. The object export result sheet closes with Esc.
        await interaction("object export result sheet closes with Esc") {
            try await ui.exportResultSheetEsc()
        }

        // 6. EDR: what the photo pane presents with HDR on and off, on this display.
        if let hdrPhoto {
            await record("photo pane EDR presentation (HDR on / off)") {
                try await ui.checkEDR(photo: hdrPhoto, history: history, screen: screen)
            }
            report.edr = ui.edrNotes
        }
        try write(report, to: output)
        print("BalloonBox on-screen UI check written to \(output.path)")
        return report.items.filter { !$0.passed }.map(\.name)
    }

    private static func write(_ report: Report, to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: directory.appendingPathComponent("onscreen-ui-check.json"), options: .atomic)
        try Data(report.markdown.utf8).write(to: directory.appendingPathComponent("onscreen-ui-check.md"), options: .atomic)
    }
}

/// Events made here, posted to the app's queue as the window server's are. The user's own input is not held back:
/// with an input method active, AppKit re-creates key presses on their way to the text system, so a filter on
/// these events' identity also drops the check's own keys. Run it while the Mac is idle.
@MainActor
private final class SyntheticInput {
    private var lastTimestamp: TimeInterval = 0
    private var eventNumber = 0x5B00

    func install() { startWatchdog() }

    func remove() {
        watchdog?.invalidate()
        watchdog = nil
    }

    private func timestamp() -> TimeInterval {
        lastTimestamp = max(ProcessInfo.processInfo.systemUptime, lastTimestamp + 0.000_001)
        return lastTimestamp
    }

    /// A mouse event. As the hardware numbers them, a press and the drags and release that follow share one number.
    func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow, clicks: Int = 1) throws -> NSEvent {
        let up = [.leftMouseUp, .rightMouseUp].contains(type)
        if [.leftMouseDown, .rightMouseDown].contains(type) { eventNumber += 1 }
        return try OffscreenCheck.value(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                           timestamp: timestamp(), windowNumber: window.windowNumber,
                                                           context: nil, eventNumber: eventNumber, clickCount: clicks,
                                                           pressure: up ? 0 : 1), "mouse event")
    }

    /// Events go into the app's queue in order, as the window server delivers them; the app's own run loop
    /// dispatches them, and a control tracking the mouse after a press takes the release from the queue.
    private func post(_ event: NSEvent) {
        if [.leftMouseDown, .leftMouseDragged].contains(event.type), let window = event.window {
            pressed = (event.locationInWindow, window)
        } else if event.type == .leftMouseUp {
            pressed = nil
        }
        NSApp.postEvent(event, atStart: false)
    }

    /// A click (or double click) at a point of a window.
    func click(at point: CGPoint, in window: NSWindow, count: Int = 1) async throws {
        for clicks in 1...count {
            post(try mouseEvent(.leftMouseDown, at: point, in: window, clicks: clicks))
            try await Task.sleep(for: .milliseconds(30))
            post(try mouseEvent(.leftMouseUp, at: point, in: window, clicks: clicks))
            try await Task.sleep(for: .milliseconds(clicks < count ? 60 : 200))
        }
    }

    /// A press, a drag through `points` one per display refresh, and a release.
    func drag(_ points: [CGPoint], in window: NSWindow) async throws {
        guard let first = points.first, let last = points.last else { return }
        post(try mouseEvent(.leftMouseDown, at: first, in: window))
        for point in points.dropFirst() {
            try await Task.sleep(for: .milliseconds(16))
            post(try mouseEvent(.leftMouseDragged, at: point, in: window))
        }
        try await Task.sleep(for: .milliseconds(16))
        post(try mouseEvent(.leftMouseUp, at: last, in: window))
        try await Task.sleep(for: .milliseconds(200))
    }

    // MARK: Watchdog

    /// Where the left button is held by these events, for the watchdog.
    private var pressed: (point: CGPoint, window: NSWindow)?
    private var watchdog: Timer?
    private var trackingSince: Double?
    private var lastTrackingTick = 0.0
    /// Mouse-tracking loops the watchdog ended, reported so a stuck control is never hidden.
    private(set) var releasedTrackingLoops = 0

    /// A timer that runs only while a mouse-tracking loop runs. One that waits more than two seconds for a release
    /// these events never send gets one, so the check reports the control instead of hanging.
    private func startWatchdog() {
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchdogTick() }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        watchdog = timer
    }

    private func watchdogTick() {
        let now = CACurrentMediaTime()
        if now - lastTrackingTick > 0.4 { trackingSince = now }
        lastTrackingTick = now
        guard let since = trackingSince, now - since > 2, let pressed,
              let up = try? mouseEvent(.leftMouseUp, at: pressed.point, in: pressed.window) else { return }
        releasedTrackingLoops += 1
        trackingSince = nil
        post(up)
    }

    enum Key {
        case characters(String), tab, backTab, delete, returnKey, escape, left, right, up, down

        var event: (characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags) {
            switch self {
            case .characters(let text): (text, 0, [])
            case .tab: ("\t", 48, [])
            case .backTab: ("\u{19}", 48, [.shift])
            case .delete: ("\u{7f}", 51, [])
            case .returnKey: ("\r", 36, [])
            case .escape: ("\u{1b}", 53, [])
            case .left: (String(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!), 123, [.numericPad, .function])
            case .right: (String(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!), 124, [.numericPad, .function])
            case .down: (String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!), 125, [.numericPad, .function])
            case .up: (String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!), 126, [.numericPad, .function])
            }
        }
    }

    /// One key press to the key window. Typed text is sent one character per key, digits only, so an input
    /// method that is active (the user's Pinyin, say) passes it through as it does the user's digits.
    func press(_ key: Key, shift: Bool = false) async throws {
        let window = try OffscreenCheck.value(NSApp.keyWindow, "a key window for the key press")
        let (characters, code, base) = key.event
        let modifiers = shift ? base.union(.shift) : base
        let parts: [String] = if case .characters = key { characters.map(String.init) } else { [characters] }
        for part in parts {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try OffscreenCheck.value(NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: modifiers, timestamp: timestamp(),
                    windowNumber: window.windowNumber, context: nil, characters: part,
                    charactersIgnoringModifiers: part, isARepeat: false, keyCode: code), "key event")
                post(event)
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(80))
    }
}

/// The workspace window's controls: the scene list's table rows, and SwiftUI controls where the diagnostic build
/// recorded them on screen.
@MainActor
private final class WorkspaceUI {
    let window: NSWindow
    let state: SceneState
    let input: SyntheticInput
    private(set) var edrNotes: [String: String] = [:]

    init(window: NSWindow, state: SceneState, input: SyntheticInput) {
        self.window = window
        self.state = state
        self.input = input
    }

    private static func wait(_ seconds: Double = 2, until condition: () -> Bool) async -> Bool {
        let start = CACurrentMediaTime()
        while !condition() {
            if CACurrentMediaTime() - start > seconds { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    // MARK: Scene list

    private func sceneTable() throws -> NSTableView {
        let rows = state.workspaceRows.count
        let tables = descendants(of: try OffscreenCheck.value(window.contentView, "content view"), as: NSTableView.self)
            .filter { $0.numberOfRows == rows && $0.window === window }
        return try OffscreenCheck.value(tables.min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX },
                                        "the scene list table (\(rows) rows)")
    }

    private func rowCenter(_ row: Int, in table: NSTableView) -> CGPoint {
        let rect = table.convert(table.rect(ofRow: row), to: nil)
        return CGPoint(x: rect.minX + min(60, rect.width / 2), y: rect.midY)
    }

    /// The field editor of a text field in the scene list: the in-place rename field.
    private var fieldEditor: NSTextView? {
        guard let editor = window.firstResponder as? NSTextView, let field = editor.delegate as? NSView,
              let table = try? sceneTable(), field.isDescendant(of: table) else { return nil }
        return editor
    }

    enum Finish { case `return`, escape }

    /// What has keyboard focus, briefly: the rename field, or the first responder's class.
    private func focusName() -> String {
        if fieldEditor != nil { return "rename field" }
        return window.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "none"
    }

    /// Text fields shown in the scene list (the rename field while it is open).
    private func listTextFields() -> Int {
        guard let table = try? sceneTable() else { return 0 }
        return descendants(of: table, as: NSTextField.self).count { $0.isEditable }
    }

    /// Focus and rename-field changes over `seconds`, for the report.
    private func trace(_ seconds: Double, until done: () -> Bool) async -> String {
        var states: [String] = []
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < seconds {
            let state = "\(focusName()), \(listTextFields()) field(s)"
            if states.last?.hasSuffix(state) != true {
                states.append(String(format: "+%.0f ms %@", (CACurrentMediaTime() - start) * 1000, state))
            }
            if done() { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return states.joined(separator: " → ")
    }

    /// Types into the focused rename field, replacing its text as the selected name is replaced in the Finder.
    private func type(_ text: String) async throws -> String {
        let editor = try OffscreenCheck.value(fieldEditor, "the rename field has keyboard focus")
        let selectedAll = editor.selectedRange() == NSRange(location: 0, length: (editor.string as NSString).length)
        if !selectedAll { editor.selectAll(nil) }
        var keys: [String] = []
        for character in text {
            try await input.press(.characters(String(character)))
            keys.append("\(character)→\(focusName()) \"\(editor.string)\"")
        }
        return "name selected on focus: \(selectedAll); keys \(keys.joined(separator: ", "))"
    }

    func renameByDoubleClick(row: Int, typing text: String, finish: Finish) async throws -> (Bool, String) {
        let table = try sceneTable()
        let id = state.workspaceRows[row].id
        let before = try OffscreenCheck.value(state.workspaceObject(id), "row object").name
        try await input.click(at: rowCenter(row, in: table), in: window, count: 2)
        let opened = await trace(2) { fieldEditor != nil }
        guard fieldEditor != nil else {
            var recognizers: [String] = []
            var view: NSView? = table
            while let current = view {
                recognizers += current.gestureRecognizers.map { String(describing: Swift.type(of: $0)) }
                view = current.superview
            }
            return (false, "no rename field kept focus after the double-click; focus and fields: \(opened); table " +
                    "doubleAction \(table.doubleAction.map(NSStringFromSelector) ?? "nil"), clickedRow \(table.clickedRow), " +
                    "gesture recognizers up the hierarchy \(recognizers)")
        }
        let typed = try await type(text)
        try await input.press(finish == .return ? .returnKey : .escape)
        _ = await Self.wait(1) { fieldEditor == nil }
        let after = state.workspaceObject(id)?.name ?? "?"
        let expected = finish == .return ? text : before
        let fieldGone = fieldEditor == nil
        return (after == expected && fieldGone,
                "\(typed); after \(finish == .return ? "Return" : "Esc"): name \"\(before)\" → \"\(after)\", " +
                "field closed: \(fieldGone), list selection \(state.listSelectionIDs == [id] ? "on the row" : "changed")")
    }

    func renameFromContextMenu(row: Int, typing text: String) async throws -> (Bool, String) {
        let table = try sceneTable()
        let id = state.workspaceRows[row].id
        let before = try OffscreenCheck.value(state.workspaceObject(id), "row object").name
        let event = try input.mouseEvent(.rightMouseDown, at: rowCenter(row, in: table), in: window)
        let menu = try OffscreenCheck.value(table.menu(for: event), "the row's context menu")
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.delegate?.menuWillOpen?(menu)
        let titles = menu.items.map(\.title).filter { !$0.isEmpty }
        guard let index = menu.items.firstIndex(where: { $0.title == "重命名" }) else {
            menu.delegate?.menuDidClose?(menu)
            return (false, "no 「重命名」 in the menu: \(titles)")
        }
        menu.performActionForItem(at: index)
        menu.delegate?.menuDidClose?(menu)
        guard await Self.wait(until: { fieldEditor != nil }) else {
            return (false, "「重命名」 was chosen but no rename field took focus; menu \(titles)")
        }
        let typed = try await type(text)
        try await input.press(.returnKey)
        _ = await Self.wait(1) { fieldEditor == nil }
        let after = state.workspaceObject(id)?.name ?? "?"
        return (after == text, "menu \(titles); \(typed); after Return: name \"\(before)\" → \"\(after)\"")
    }

    // MARK: Photography lights

    private func openLightPopover() async throws -> NSWindow {
        if let popover = visiblePopover() { return popover }
        try await input.click(at: controlCenter("lighting button", in: window), in: window)
        guard await Self.wait(until: { visiblePopover()?.isKeyWindow == true }) else {
            throw OffscreenCheck(step: "the lighting popover opens and becomes key (popover \(visiblePopover() != nil))")
        }
        return try OffscreenCheck.value(visiblePopover(), "lighting popover")
    }

    private func visiblePopover() -> NSWindow? {
        NSApp.windows.first { $0 !== window && $0.isVisible && String(describing: Swift.type(of: $0)).contains("Popover") }
    }

    func closePopovers() async {
        guard let popover = visiblePopover() else { return }
        try? await input.press(.escape)
        if !(await Self.wait(1) { visiblePopover() == nil }) { popover.close() }
        _ = await Self.wait(1) { window.isKeyWindow }
    }

    /// Tabs through the key window until keyboard focus is on an element whose label contains `label`.
    private func tabToFocus(_ label: String, backwards: Bool = false, limit: Int = 40) async throws -> [String] {
        var seen: [String] = []
        for _ in 0..<limit {
            if let focused = focusedLabel(), focused.contains(label) { return seen + [focused] }
            try await input.press(backwards ? .backTab : .tab)
            seen.append(focusedLabel() ?? "–")
        }
        throw OffscreenCheck(step: "Tab reaches 「\(label)」 (focus went \(seen.suffix(12).joined(separator: " → ")))")
    }

    private func focusedLabel() -> String? {
        guard let focused = NSApp.accessibilityFocusedUIElement as? NSObject else { return nil }
        let element = focused as? NSAccessibilityProtocol
        let parts = [element?.accessibilityLabel(), element?.accessibilityTitle(), element?.accessibilityValue() as? String]
        return parts.compactMap(\.self).filter { !$0.isEmpty }.first
    }

    private func sceneObjectIDs() -> [UUID] { state.objects.map(\.id) }

    /// With Full Keyboard Access, Tab to the row (keyboard focus on it); without, click its button as a pointer user does.
    private func reachRow(_ title: String, in popover: NSWindow, backwards: Bool = false) async throws -> String {
        if NSApp.isFullKeyboardAccessEnabled {
            let path = try await tabToFocus(title, backwards: backwards)
            return "Tab focused 「\(path.last ?? "")」 after \(path.count - 1) presses"
        }
        try await input.click(at: controlCenter("light row " + title, in: popover), in: popover)
        return "clicked 「\(title)」 (Full Keyboard Access off: the row is selected, not focused)"
    }

    func deleteFocusedLight(photography: PhotoBackground) async throws -> (Bool, String) {
        let added = try OffscreenCheck.value(state.edit("添加点光") {
            photography.addLight(.point, camera: state.editorCamera)
        } ?? nil, "add a point light")
        let light = try OffscreenCheck.value(photography.photoLighting?.lights.first { $0.id == added }, "the added light")
        // An object picked in the scene list first, as before opening the lights. While the popover shows, the workspace
        // window's first responder is the popover window, so the list cannot take the ⌫ that AppKit sends there.
        let table = try sceneTable()
        try await input.click(at: rowCenter(0, in: table), in: window)
        _ = await Self.wait(1) { window.firstResponder === table }
        let listFocused = window.firstResponder === table
        let objects = sceneObjectIDs()
        let selection = state.listSelectionIDs
        let popover = try await openLightPopover()
        let reached = try await reachRow("\(light.name) · \(light.kind.title)", in: popover)
        try await input.press(.delete)
        _ = await Self.wait(1) { photography.photoLighting?.lights.contains { $0.id == added } != true }
        let removed = photography.photoLighting?.lights.contains { $0.id == added } != true
        let untouched = sceneObjectIDs() == objects && state.listSelectionIDs == selection
        let observed = "scene list focused after the row click: \(listFocused), with the popover open: " +
            "\(window.firstResponder === table) (\(focusName())); " +
            "\(reached); after ⌫ the light " + (removed ? "was deleted" : "remained") +
            "; scene objects \(untouched ? "unchanged" : "CHANGED") (\(objects.count) → \(sceneObjectIDs().count)), " +
            "popover still open: \(visiblePopover() != nil)"
        if !removed { _ = state.edit("删除灯光") { photography.removeLight(added) } }
        return (removed && untouched, observed)
    }

    func deleteOnEstimatedLights(photography: PhotoBackground) async throws -> (Bool, String) {
        // An added light stays, so a wrongly routed ⌫ would have something to delete.
        let kept = try OffscreenCheck.value(state.edit("添加平行光") {
            photography.addLight(.directional, camera: state.editorCamera)
        } ?? nil, "add a directional light")
        let popover = try await openLightPopover()
        let objects = sceneObjectIDs()
        var notes: [String] = []
        var passed = true
        for title in [photography.isStudio ? "主光（摄影棚）" : "主光（照片估光）", "补光（环境）"] {
            let lighting = photography.photoLighting
            let reached = try await reachRow(title, in: popover, backwards: true)
            try await input.press(.delete)
            try await Task.sleep(for: .milliseconds(200))
            let after = photography.photoLighting
            let same = after?.lights.map(\.id) == lighting?.lights.map(\.id) && after?.keyEnabled == lighting?.keyEnabled &&
                after?.fillEnabled == lighting?.fillEnabled && sceneObjectIDs() == objects
            passed = passed && same && visiblePopover() != nil
            notes.append("\(reached); ⌫ " + (same ? "changed nothing" : "CHANGED the lights or scene"))
        }
        _ = state.edit("删除灯光") { photography.removeLight(kept) }
        return (passed, notes.joined(separator: "; "))
    }

    // MARK: Depth editor

    private func canvasKeyView() -> PhotoDepthCanvasKeyView? {
        window.contentView.flatMap { descendants(of: $0, as: PhotoDepthCanvasKeyView.self).first }
    }

    private func openDepthEditor(photography: PhotoBackground, tool: PhotoDepthToolSession.Tool) async throws -> PhotoDepthCanvasKeyView {
        if !photography.depthTools.isEditing {
            try await input.click(at: controlCenter("depth edit button", in: window), in: window)
        }
        guard await Self.wait(until: { photography.depthTools.isEditing && canvasKeyView()?.window != nil }) else {
            throw OffscreenCheck(step: "the depth editor opens (editing \(photography.depthTools.isEditing))")
        }
        photography.editDepthTools(in: state, photoID: photography.photoSourceRevision, action: "选择深度工具") {
            $0.tool = tool
            $0.sample = nil
        }
        try await Task.sleep(for: .milliseconds(300))
        return try OffscreenCheck.value(canvasKeyView(), "depth canvas")
    }

    func closeDepthEditor(photography: PhotoBackground) async {
        photography.editDepthTools(in: state, photoID: photography.photoSourceRevision, action: "关闭深度编辑") {
            $0.draftVertices = nil
            $0.isEditing = false
        }
        _ = await Self.wait(1) { canvasKeyView() == nil }
    }

    func keyboardPickMatchesClick(photography: PhotoBackground) async throws -> (Bool, String) {
        let canvas = try await openDepthEditor(photography: photography, tool: .sample)
        let middle = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        // A click gives the canvas keyboard focus, as the user's first click does.
        func sampleText() -> String {
            photography.depthTools.sample.map { String(format: "(%.4f, %.4f)", $0.point.x, $0.point.y) } ?? "none"
        }
        func focusText() -> String { window.firstResponder === canvas ? "canvas" : focusName() }
        // Taking a sample switches to the brush, as an eyedropper does; the user picks 取样 again before the next one.
        func chooseSampleTool() async throws {
            photography.editDepthTools(in: state, photoID: photography.photoSourceRevision, action: "选择取样") {
                $0.tool = .sample
                $0.sample = nil
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        var steps: [String] = []
        try await input.click(at: canvas.convert(middle, to: nil), in: window)
        steps.append("click → sample \(sampleText()), tool \(photography.depthTools.tool), focus \(focusText())")
        guard window.firstResponder === canvas else { return (false, steps.joined(separator: "; ")) }
        try await chooseSampleTool()
        // An arrow shows the cursor in the middle of the visible photo; three Shift+→ and five ↓ move it 30, 5 pt.
        try await input.press(.right)
        for _ in 0..<3 { try await input.press(.right, shift: true) }
        for _ in 0..<5 { try await input.press(.down) }
        steps.append("arrows → \(canvas.accessibilityValue() as? String ?? "no cursor")")
        try await input.press(.returnKey)
        let keyboard = photography.depthTools.sample
        steps.append("Return → sample \(sampleText()), focus \(focusText())")
        try await chooseSampleTool()
        let spot = CGPoint(x: middle.x + 30, y: middle.y + 5)
        try await input.click(at: canvas.convert(spot, to: nil), in: window)
        let clicked = photography.depthTools.sample
        steps.append("click at +30, +5 pt → sample \(sampleText()), focus \(focusText())")
        guard let keyboard, let clicked else { return (false, steps.joined(separator: "; ")) }
        let distance = simd_distance(keyboard.point, clicked.point)
        let pixels = distance * Float(max(canvas.bounds.width, canvas.bounds.height))
        return (pixels < 1.5 && abs(keyboard.value - clicked.value) < 1e-3,
                steps.joined(separator: "; ") + String(format: "; depth %.4f vs %.4f; apart %.2f pt", keyboard.value,
                                                       clicked.value, pixels))
    }

    /// The depth reference picked with the photo pane's keyboard cursor lands where a click at the same spot does.
    func photoKeyboardPickMatchesClick(photography: PhotoBackground) async throws -> (Bool, String) {
        let view = try OffscreenCheck.value(window.contentView.flatMap { descendants(of: $0, as: PhotoPickKeyboardView.self).first },
                                            "the photo pane's pick view")
        let middle = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let spot = CGPoint(x: middle.x + 30, y: middle.y + 5)
        func referenceText() -> String {
            photography.reference.map { String(format: "(%.4f, %.4f)", $0.point.x, $0.point.y) } ?? "none"
        }
        func focusText() -> String { window.firstResponder === view ? "photo" : focusName() }
        var steps: [String] = []
        // A click on the photo picks there and gives the photo keyboard focus.
        try await input.click(at: view.convert(middle, to: nil), in: window)
        _ = await Self.wait(1) { window.firstResponder === view && photography.reference != nil }
        let atMiddle = photography.reference?.point
        steps.append("click → reference \(referenceText()), focus \(focusText())")
        guard window.firstResponder === view, atMiddle != nil else { return (false, steps.joined(separator: "; ")) }
        // An arrow shows the cursor in the middle of the photo; three Shift+→ and five ↓ move it 30, 5 pt.
        try await input.press(.right)
        for _ in 0..<3 { try await input.press(.right, shift: true) }
        for _ in 0..<5 { try await input.press(.down) }
        steps.append("arrows → \(view.accessibilityValue() as? String ?? "no cursor")")
        try await input.press(.returnKey)
        _ = await Self.wait(1) { photography.reference?.point != atMiddle }
        let keyboard = photography.reference?.point
        steps.append("Return → reference \(referenceText()), focus \(focusText())")
        // Back to the middle, then a click where the keys went.
        try await input.click(at: view.convert(middle, to: nil), in: window)
        _ = await Self.wait(1) { photography.reference?.point == atMiddle }
        try await input.click(at: view.convert(spot, to: nil), in: window)
        _ = await Self.wait(1) { photography.reference?.point != atMiddle }
        let clicked = photography.reference?.point
        steps.append("click at +30, +5 pt → reference \(referenceText())")
        guard let keyboard, let clicked, keyboard != atMiddle else { return (false, steps.joined(separator: "; ")) }
        let apart = hypot(Double(keyboard.x - clicked.x) * view.bounds.width, Double(keyboard.y - clicked.y) * view.bounds.height)
        return (apart < 1.5, steps.joined(separator: "; ") + String(format: "; apart %.2f pt", apart))
    }

    func maskStrokeAndUndo(photography: PhotoBackground) async throws -> (Bool, String) {
        let canvas = try await openDepthEditor(photography: photography, tool: .occlusionMask)
        let target = try OffscreenCheck.value(photography.depthTools.maskObjectID ?? state.selection ?? state.objects.first?.id,
                                              "a mask object")
        let before = photography.occlusionMask(for: target)?.strokes.count ?? 0
        let points = (0...12).map { step in
            canvas.convert(CGPoint(x: canvas.bounds.midX - 60 + CGFloat(step) * 10, y: canvas.bounds.midY + CGFloat(step)), to: nil)
        }
        try await input.drag(points, in: window)
        let painted = photography.occlusionMask(for: target)?.strokes.count ?? 0
        let undone = WorkspaceUndoCommand.undo.perform(in: NSApp.keyWindow, history: state.sceneHistory)
        _ = await Self.wait(1) { (photography.occlusionMask(for: target)?.strokes.count ?? 0) == before }
        let after = photography.occlusionMask(for: target)?.strokes.count ?? 0
        return (painted == before + 1 && undone && after == before,
                "mask strokes \(before) → \(painted) after the drag; ⌘Z (the menu command's action) handled: \(undone); " +
                "strokes after undo \(after); depth editor still open: \(photography.depthTools.isEditing)")
    }

    // MARK: Object export

    /// Chooses an item of a scene row's context menu through its submenus, as the user does.
    private func chooseFromContextMenu(row id: UUID, _ path: [String]) throws {
        let table = try sceneTable()
        let row = try OffscreenCheck.value(state.workspaceRows.firstIndex { $0.id == id }, "the object's row")
        var menu = try OffscreenCheck.value(table.menu(for: input.mouseEvent(.rightMouseDown, at: rowCenter(row, in: table), in: window)),
                                            "the row's context menu")
        var opened: [NSMenu] = []
        defer { opened.reversed().forEach { $0.delegate?.menuDidClose?($0) } }
        for (step, title) in path.enumerated() {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.delegate?.menuWillOpen?(menu)
            opened.append(menu)
            let index = try OffscreenCheck.value(menu.items.firstIndex { $0.title == title }, "「\(title)」 in \(menu.items.map(\.title))")
            if step == path.count - 1 {
                menu.performActionForItem(at: index)
            } else {
                menu = try OffscreenCheck.value(menu.items[index].submenu, "the 「\(title)」 submenu")
            }
        }
    }

    /// Waits for a sheet on the workspace, presses Esc and reports whether it closed. Return (the default button)
    /// closes one that stays, so the rest of the check runs on the workspace.
    private func escapeSheet() async throws -> (closed: Bool, observed: String) {
        guard await Self.wait(30, until: { window.attachedSheet != nil }) else { return (false, "no sheet appeared") }
        let sheet = try OffscreenCheck.value(window.attachedSheet, "sheet")
        _ = await Self.wait(1) { sheet.isKeyWindow }
        try await Task.sleep(for: .milliseconds(200))
        let kind = sheet is NSPanel ? "alert" : "sheet"
        let texts = sheet.contentView.map { descendants(of: $0, as: NSTextField.self).map(\.stringValue).filter { !$0.isEmpty } } ?? []
        let responder = sheet.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "none"
        try await input.press(.escape)
        let closed = await Self.wait(2) { window.attachedSheet == nil }
        var observed = "\(kind) \(texts.prefix(3)) (key: \(sheet.isKeyWindow || closed), first responder \(responder)); Esc " +
            (closed ? "closed it" : "did NOT close it")
        if !closed {
            try await input.press(.returnKey)
            let returned = await Self.wait(2) { window.attachedSheet == nil }
            observed += ", Return " + (returned ? "did" : "did not either")
            if !returned, let open = window.attachedSheet { window.endSheet(open) }
        }
        return (closed, observed)
    }

    func exportResultSheetEsc() async throws -> (Bool, String) {
        // A box out of the photo's view: alone, 仅物体（紧裁） has nothing to write and says so in an alert; exported
        // separately with the balloon, the box is skipped and the result sheet lists both.
        let balloon = try OffscreenCheck.value(state.selectedObject?.id, "the selected balloon")
        let box = state.add(.box)
        state.setPosition([0, 400, 0], for: box)
        defer { state.removeObjectsFromScene([box]) }
        let tight = "\(ObjectExportFormat.png.label) · \(ObjectExportFraming.tight.label)…"
        state.edit("选择对象") { state.selectWorkspaceRows([box]) }
        try await Task.sleep(for: .milliseconds(300))
        try chooseFromContextMenu(row: box, ["导出物体", tight])
        let alert = try await escapeSheet()
        state.edit("选择对象") { state.selectWorkspaceRows([balloon, box]) }
        try await Task.sleep(for: .milliseconds(300))
        try chooseFromContextMenu(row: box, ["导出物体", "分别导出", tight])
        let result = try await escapeSheet()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: WorkspaceObjectExport.offscreenDestinationFolder?.path ?? ""))?
            .count ?? 0
        return (alert.closed && result.closed, "one invisible object: \(alert.observed). The balloon and the box exported " +
                "separately (\(files) file(s) written): \(result.observed)")
    }

    // MARK: EDR

    func checkEDR(photo: URL, history: ProjectActionHistory, screen: NSScreen) async throws -> (Bool, String) {
        var notes: [String: String] = [:]
        defer { edrNotes = notes }
        let photography = history.offscreenPhotography
        var importError: Error?
        let task = try OffscreenCheck.value(history.startPhotoImport(from: photo, applyCameraExif: false) { importError = $0 },
                                            "start the HDR photo import")
        await task.value
        if let importError { throw importError }
        // The finished frame, after the pane has settled on its layout.
        guard await Self.wait(20, until: {
            frameView().flatMap { $0.frameImage }.map { $0.headroom > 1 } == true
        }) else {
            throw OffscreenCheck(step: "the photo pane shows an HDR frame (headroom \(frameView()?.frameImage?.headroom ?? 0))")
        }
        try await Task.sleep(for: .seconds(1))
        var readings: [(hdr: Bool, values: DrawableValues?)] = []
        var view = try OffscreenCheck.value(frameView(), "photo frame view")
        // The pane's view, found again before each change: SwiftUI may replace it when the layout changes.
        func hook() throws {
            view = try OffscreenCheck.value(frameView(), "photo frame view")
            let shown = view
            (shown.layer as? CAMetalLayer)?.framebufferOnly = false
            shown.onPresent = { _, texture in readings.append((shown.hdr, DrawableValues(texture))) }
        }
        defer { view.onPresent = nil }
        func present(hdr: Bool) async throws -> (Bool, DrawableValues?) {
            try hook()
            let count = readings.count
            state.edit(hdr ? "打开HDR" : "关闭HDR") { photography.setHDREnabled(hdr) }
            let shown = await Self.wait(10) { readings.count > count && readings.last?.hdr == hdr }
            return (shown, readings.last?.values)
        }
        var layer: CAMetalLayer { (view.layer as? CAMetalLayer) ?? CAMetalLayer() }
        func layerState() -> String {
            "EDR \(layer.wantsExtendedDynamicRangeContent), contentsHeadroom \(String(format: "%.2f", layer.contentsHeadroom)), " +
                "range \(layer.preferredDynamicRange.rawValue), toneMap \(layer.toneMapMode.rawValue)"
        }
        func screenState() -> String {
            String(format: "current %.2f, potential %.2f, reference %.2f", screen.maximumExtendedDynamicRangeColorComponentValue,
                   screen.maximumPotentialExtendedDynamicRangeColorComponentValue,
                   screen.maximumReferenceExtendedDynamicRangeColorComponentValue)
        }
        notes["frameHeadroom"] = String(format: "%.2f", view.frameImage?.headroom ?? 0)
        let (offShown, off) = try await present(hdr: false)
        try await Task.sleep(for: .milliseconds(600))
        notes["hdrOff.layer"] = layerState()
        notes["hdrOff.drawable"] = off?.summary ?? "not read back"
        notes["hdrOff.screenHeadroom"] = screenState()
        let (onShown, on) = try await present(hdr: true)
        // The display raises its headroom for EDR content over a few frames; keep the highest value seen.
        var headroomShown = screen.maximumExtendedDynamicRangeColorComponentValue
        let polled = CACurrentMediaTime()
        while CACurrentMediaTime() - polled < 1.5 {
            try await Task.sleep(for: .milliseconds(50))
            headroomShown = max(headroomShown, screen.maximumExtendedDynamicRangeColorComponentValue)
        }
        notes["hdrOn.layer"] = layerState()
        notes["hdrOn.drawable"] = on?.summary ?? "not read back"
        notes["hdrOn.screenHeadroom"] = screenState() + String(format: "; highest current value over 1.5 s %.2f", headroomShown)
        let hdrPassed = onShown && layer.wantsExtendedDynamicRangeContent && layer.contentsHeadroom > 1 &&
            (on?.maximum ?? 0) > 1.01
        let sdrPassed = offShown && (off?.maximum ?? 2) <= 1.0005
        return (hdrPassed && sdrPassed,
                "HDR on: \(on?.summary ?? "no present"), \(layerState()), display current headroom up to " +
                String(format: "%.2f", headroomShown) + "; HDR off: \(off?.summary ?? "no present")")
    }

    private func frameView() -> PhotoFrameLayerView? {
        window.contentView.flatMap { descendants(of: $0, as: PhotoFrameLayerView.self).first { $0.window != nil } }
    }

    // MARK: Finding controls

    private func descendants<View: NSView>(of root: NSView, as type: View.Type) -> [View] {
        var found: [View] = []
        var stack = [root]
        while let view = stack.popLast() {
            if let match = view as? View { found.append(match) }
            stack.append(contentsOf: view.subviews)
        }
        return found
    }

    /// The centre of a control tagged with `onscreenCheckFrame`, in the window that shows it.
    private func controlCenter(_ name: String, in shown: NSWindow) throws -> CGPoint {
        let marker = try OffscreenCheck.value(OnscreenControlMarker.views[name]?.view, "where 「\(name)」 is shown")
        try OffscreenCheck.require(marker.window === shown, "「\(name)」 is in the expected window")
        let frame = marker.convert(marker.bounds, to: nil)
        return CGPoint(x: frame.midX, y: frame.midY)
    }
}

/// A view behind a tagged control that tells `--onscreen-ui-check` where the control is in its window.
struct OnscreenControlMarker: NSViewRepresentable {
    final class Reference {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    final class MarkerView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }

    @MainActor static var views: [String: Reference] = [:]
    let name: String

    func makeNSView(context: Context) -> MarkerView { MarkerView() }

    func updateNSView(_ view: MarkerView, context: Context) {
        Self.views[name] = Reference(view)
    }
}

/// The largest component and how much of a presented `rgba16Float` drawable lies above SDR white.
private struct DrawableValues {
    let maximum: Float
    let aboveWhite: Double
    let atWhite: Double
    let size: (Int, Int)

    var summary: String {
        String(format: "%d×%d drawable, max %.3f, %.2f%% of pixels above 1.0, %.2f%% at 1.0", size.0, size.1, maximum,
               aboveWhite * 100, atWhite * 100)
    }

    init?(_ texture: MTLTexture) {
        guard !texture.isFramebufferOnly, texture.pixelFormat == .rgba16Float,
              let queue = PhotoFramePresenter.shared?.queue else { return nil }
        let width = texture.width, height = texture.height
        let row = width * 8
        guard let buffer = texture.device.makeBuffer(length: row * height, options: .storageModeShared),
              let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: row, destinationBytesPerImage: row * height)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let values = buffer.contents().bindMemory(to: Float16.self, capacity: width * height * 4)
        var maximum: Float = 0
        var above = 0, white = 0
        for pixel in 0..<(width * height) {
            let peak = max(Float(values[pixel * 4]), Float(values[pixel * 4 + 1]), Float(values[pixel * 4 + 2]))
            maximum = max(maximum, peak)
            if peak > 1.001 { above += 1 } else if peak >= 0.999 { white += 1 }
        }
        self.maximum = maximum
        aboveWhite = Double(above) / Double(width * height)
        atWhite = Double(white) / Double(width * height)
        size = (width, height)
    }
}
#endif
