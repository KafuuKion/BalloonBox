import AppKit
import Observation

@MainActor
@Observable
final class WorkspaceMouseNavigation {
    enum Action: String, CaseIterable, Codable, Hashable {
        case orbit, pan, zoom

        var label: String {
            switch self {
            case .orbit: "环绕"
            case .pan: "平移"
            case .zoom: "缩放"
            }
        }

        var cameraAction: WorkspaceCameraAction {
            switch self {
            case .orbit: .orbit
            case .pan: .pan
            case .zoom: .zoom
            }
        }
    }

    enum Preset: String, CaseIterable, Codable, Hashable {
        case blender, maya, custom

        var label: String {
            switch self {
            case .blender: "Blender"
            case .maya: "Maya"
            case .custom: "自定义"
            }
        }
    }

    enum Button: Int, CaseIterable, Codable, Hashable {
        case left = 0, middle = 2, right = 1

        var label: String {
            switch self {
            case .left: "左键"
            case .middle: "中键"
            case .right: "右键"
            }
        }
    }

    struct Modifiers: OptionSet, Codable, Hashable {
        let rawValue: UInt8
        static let shift = Self(rawValue: 1 << 0)
        static let control = Self(rawValue: 1 << 1)
        static let option = Self(rawValue: 1 << 2)
        fileprivate static let supported: Self = [.shift, .control, .option]

        init(rawValue: UInt8) { self.rawValue = rawValue }

        var keyNames: [String] {
            var names: [String] = []
            if contains(.control) { names.append("Control") }
            if contains(.option) { names.append("Option") }
            if contains(.shift) { names.append("Shift") }
            return names
        }

        fileprivate init?(eventFlags: NSEvent.ModifierFlags) {
            // Ignore key-lock state and device-specific bits. Leave system chords
            // such as Command and Fn to AppKit.
            let flags = eventFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad])
            guard flags.subtracting([.shift, .control, .option]).isEmpty else { return nil }
            self = []
            if flags.contains(.shift) { insert(.shift) }
            if flags.contains(.control) { insert(.control) }
            if flags.contains(.option) { insert(.option) }
        }
    }

    struct Chord: Codable, Hashable {
        var button: Button
        var modifiers: Modifiers = []

        var displayName: String { (modifiers.keyNames + [button.label]).joined(separator: "+") }
    }

    enum BindingError: LocalizedError {
        case unsupported(Action)
        case systemContextMenu(Action)
        case optionRequired(Action, Button)
        case duplicate(Chord, Action, Action)

        var errorDescription: String? {
            switch self {
            case .unsupported(let action):
                "「\(action.label)」可使用Shift、Control和Option组合。"
            case .systemContextMenu(let action):
                "Control+左键用于macOS快捷菜单。请为「\(action.label)」选择其他组合。"
            case .optionRequired(let action, let button):
                "「\(action.label)」使用\(button.label)时需要Option，以保留物体选择和快捷菜单。"
            case .duplicate(let chord, let first, let second):
                "「\(first.label)」和「\(second.label)」都使用了\(chord.displayName)。请更换其中一项的组合。"
            }
        }
    }

    struct Mapping: Codable, Equatable {
        var orbit: Chord
        var pan: Chord
        var zoom: Chord

        static let blender = Self(orbit: Chord(button: .middle), pan: Chord(button: .middle, modifiers: .shift),
                                  zoom: Chord(button: .middle, modifiers: .control))
        static let maya = Self(orbit: Chord(button: .left, modifiers: .option),
                               pan: Chord(button: .middle, modifiers: .option),
                               zoom: Chord(button: .right, modifiers: .option))

        subscript(_ action: Action) -> Chord {
            get {
                switch action {
                case .orbit: orbit
                case .pan: pan
                case .zoom: zoom
                }
            }
            set {
                switch action {
                case .orbit: orbit = newValue
                case .pan: pan = newValue
                case .zoom: zoom = newValue
                }
            }
        }

        func validate() throws {
            var owners: [Chord: Action] = [:]
            for action in Action.allCases {
                let chord = self[action]
                guard chord.modifiers.isSubset(of: .supported) else { throw BindingError.unsupported(action) }
                if chord.button == .left && chord.modifiers.contains(.control) {
                    throw BindingError.systemContextMenu(action)
                }
                if chord.button != .middle && !chord.modifiers.contains(.option) {
                    throw BindingError.optionRequired(action, chord.button)
                }
                if let first = owners.updateValue(action, forKey: chord) {
                    throw BindingError.duplicate(chord, first, action)
                }
            }
        }
    }

    private struct Configuration: Codable, Equatable {
        var version: Int
        var preset: Preset
        var custom: Mapping
        static let initial = Self(version: 1, preset: .blender, custom: .blender)
    }

    static let shared = WorkspaceMouseNavigation()
    static let preferenceKey = "workspace.mouseNavigation"
    @ObservationIgnored private let defaults: UserDefaults
    private var configuration: Configuration

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.preferenceKey),
           let stored = try? JSONDecoder().decode(Configuration.self, from: data),
           stored.version == Configuration.initial.version,
           (try? stored.custom.validate()) != nil {
            configuration = stored
        } else {
            configuration = .initial
        }
    }

    var preset: Preset { configuration.preset }
    var custom: Mapping { configuration.custom }
    var active: Mapping {
        switch preset {
        case .blender: .blender
        case .maya: .maya
        case .custom: custom
        }
    }

    func select(_ preset: Preset) {
        var next = configuration
        next.preset = preset
        save(next)
    }

    func setCustom(_ mapping: Mapping) throws {
        try mapping.validate()
        var next = configuration
        next.custom = mapping
        next.preset = .custom
        save(next)
    }

    func restoreDefaults() {
        defaults.removeObject(forKey: Self.preferenceKey)
        configuration = .initial
    }

    private func save(_ next: Configuration) {
        guard next != configuration else { return }
        // All fields are validated enums, integers or their fixed-size records.
        guard let data = try? JSONEncoder().encode(next) else { return }
        defaults.set(data, forKey: Self.preferenceKey)
        configuration = next
    }

    func action(buttonNumber: Int, modifiers: NSEvent.ModifierFlags) -> Action? {
        // AppKit numbers the first side button (Mouse4) as 3. It follows the
        // current middle-button binding including all of its modifier keys.
        guard let button = Button(rawValue: buttonNumber == 3 ? Button.middle.rawValue : buttonNumber),
              let modifiers = Modifiers(eventFlags: modifiers) else { return nil }
        // Immediate press-to-navigate chords only; `leftDragAction` covers the thresholded ones.
        let bindings = active
        let chord = Chord(button: button, modifiers: modifiers)
        return Action.allCases.first { bindings[$0] == chord }
    }

    func action(for chord: Chord) -> Action? {
        let bindings = active
        return Action.allCases.first { bindings[$0] == chord } ?? leftDragAction(for: chord)
    }

    /// Fixed left-button chords of the Blender preset (BX-45): Shift pans and Option zooms. They are not
    /// part of any `Mapping`, so a custom preset neither inherits nor collides with them. Unlike mapped
    /// chords they start navigation only once the pointer has moved, so a Shift-click still selects and a
    /// press on a transform handle still edits.
    static let blenderLeftDrags: [Chord: Action] = [
        Chord(button: .left, modifiers: .shift): .pan,
        Chord(button: .left, modifiers: .option): .zoom
    ]

    func leftDragAction(for chord: Chord) -> Action? {
        preset == .blender ? Self.blenderLeftDrags[chord] : nil
    }

    func leftDragAction(modifiers: NSEvent.ModifierFlags) -> Action? {
        guard let modifiers = Modifiers(eventFlags: modifiers) else { return nil }
        return leftDragAction(for: Chord(button: .left, modifiers: modifiers))
    }

    /// Blender preset only (BX-51, as in BalloonSpace 2D): Option-left held on an inflatable balloon inflates it,
    /// Shift-Option-left deflates it. Elsewhere Option-left keeps its zoom drag; Maya and custom presets keep navigating.
    func leftPressInflates(modifiers: NSEvent.ModifierFlags) -> Bool {
        guard preset == .blender, let modifiers = Modifiers(eventFlags: modifiers) else { return false }
        return modifiers == .option || modifiers == [.option, .shift]
    }
}
