import AppKit
import Observation

enum WorkspaceNavigationCommand: String, CaseIterable, Codable, Identifiable {
    case orbitLeft = "向左环绕", orbitRight = "向右环绕", orbitUp = "向上环绕", orbitDown = "向下环绕"
    case panLeft = "向左平移", panRight = "向右平移", panUp = "向上平移", panDown = "向下平移"
    case zoomIn = "放大", zoomOut = "缩小"
    case frameSelected = "聚焦选中物体"
    case clearObservationCenter = "清除观察中心"
    // Workspace commands that share the viewport's keyboard bindings but leave the camera alone.
    case moveTool = "切换至移动工具", rotateTool = "切换至旋转工具"
    case togglePhysics = "暂停／继续物理"
    case toggleDrawingReference = "切换作画参考视图"

    var id: Self { self }

    private var direction: SIMD2<Float> {
        switch self {
        case .orbitLeft, .panLeft: [-1, 0]
        case .orbitRight, .panRight: [1, 0]
        case .orbitUp, .panUp: [0, 1]
        case .orbitDown, .panDown: [0, -1]
        default: .zero
        }
    }

    /// Nil for commands that act on the workspace rather than the view.
    var cameraAction: WorkspaceCameraAction? {
        switch self {
        case .orbitLeft, .orbitRight, .orbitUp, .orbitDown: .orbit
        case .panLeft, .panRight, .panUp, .panDown: .pan
        case .zoomIn, .zoomOut: .zoom
        case .frameSelected: .frame
        case .clearObservationCenter: .observationCenter
        case .moveTool, .rotateTool, .togglePhysics, .toggleDrawingReference: nil
        }
    }

    func apply(to camera: inout WorkspaceCamera, target: SceneObject?, viewportSize: CGSize) {
        switch self {
        case .orbitLeft, .orbitRight, .orbitUp, .orbitDown:
            let angles = direction * (Float.pi / 12)
            camera.orbit(yawDelta: angles.x, tiltDelta: angles.y)
        case .panLeft, .panRight, .panUp, .panDown:
            let offset = direction * 24
            camera.pan(horizontalPoints: offset.x, verticalPoints: offset.y,
                       viewportWidth: Float(viewportSize.width), viewportHeight: Float(viewportSize.height))
        case .zoomIn, .zoomOut:
            camera.zoom(logarithmicDelta: self == .zoomIn ? -0.12 : 0.12, target: target)
        case .frameSelected:
            guard let target, viewportSize.width.isFinite, viewportSize.height.isFinite,
                  viewportSize.width > 0, viewportSize.height > 0 else { return }
            camera.frame(target, aspectRatio: Float(viewportSize.width / viewportSize.height))
        case .clearObservationCenter:
            camera.observationPivot = nil
        case .moveTool, .rotateTool, .togglePhysics, .toggleDrawingReference:
            break
        }
    }

    @MainActor
    @discardableResult
    func perform(in scene: SceneState, viewportSize: CGSize, navigationEnabled: Bool) -> Bool {
        guard navigationEnabled, let cameraAction else { return false }
        let before = scene.editorCamera
        var next = before
        apply(to: &next, target: scene.selectedObject, viewportSize: viewportSize)
        scene.applyViewCamera(next, action: cameraAction)
        return scene.editorCamera != before
    }
}

@MainActor @Observable
final class WorkspaceKeyboardNavigation {
    struct Chord: Hashable, Codable {
        let key: String
        private let flags: UInt

        init(_ key: String, modifiers: NSEvent.ModifierFlags = []) {
            self.key = key.lowercased()
            flags = modifiers.rawValue
        }

        init?(event: NSEvent) {
            guard event.type == .keyDown, let key = event.charactersIgnoringModifiers, !key.isEmpty else { return nil }
            var modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command, .function, .numericPad])
            // AppKit supplies Fn and keypad flags for arrows and function keys.
            if event.specialKey != nil { modifiers.subtract([.function, .numericPad]) }
            self.init(key, modifiers: modifiers)
        }

        private var modifiers: NSEvent.ModifierFlags { .init(rawValue: flags) }

        var label: String {
            let prefixes: [(NSEvent.ModifierFlags, String)] = [
                (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
                (.function, "Fn+"), (.numericPad, "数字键盘 ")
            ]
            let name: String
            switch key {
            case "\u{F700}": name = "↑"
            case "\u{F701}": name = "↓"
            case "\u{F702}": name = "←"
            case "\u{F703}": name = "→"
            case "\u{7F}", "\u{8}": name = "⌫"
            case "\u{F728}": name = "⌦"
            case "\u{1B}": name = "Esc"
            case "\t", "\u{19}": name = "Tab"
            case "\r", "\n", "\u{3}": name = "Return"
            case " ": name = "空格"
            default:
                if key.unicodeScalars.count == 1, let value = key.unicodeScalars.first?.value,
                   (0xF704...0xF726).contains(value) {
                    name = "F\(value - 0xF703)"
                } else {
                    name = key.uppercased()
                }
            }
            return prefixes.filter { modifiers.contains($0.0) }.map(\.1).joined() + name
        }

        // Canvas shortcuts ignore keypad/Fn flags, while navigation bindings retain them.
        var viewportAliasChord: Chord {
            guard modifiers.contains(.command), ["0", "=", "+", "-"].contains(key) else { return self }
            return Chord(key, modifiers: modifiers.subtracting([.numericPad, .function]))
        }

        // The same table supplies the recorder's conflict name and the priority of old bindings.
        fileprivate var reservation: (action: String, allowsExistingBinding: Bool)? {
            switch viewportAliasChord {
            case Chord("z", modifiers: .command): ("撤回", false)
            case Chord("z", modifiers: [.command, .shift]): ("重做", false)
            case Chord("a", modifiers: .command): ("全选", false)
            case Chord("s", modifiers: .command): ("保存项目", false)
            case Chord("s", modifiers: [.command, .shift]): ("项目另存为", false)
            case Chord("n", modifiers: .command): ("新建项目", false)
            case Chord("w", modifiers: .command), Chord("h", modifiers: .command): ("隐藏工作区", false)
            case Chord("o", modifiers: .command): ("打开项目", true)
            case Chord("o", modifiers: [.command, .shift]): ("导入充放气气球", true)
            case Chord("o", modifiers: [.command, .option]): ("导入照片背景", true)
            case Chord("m", modifiers: [.command, .shift]): ("导入3D物体", true)
            case Chord("b", modifiers: [.command, .shift]): ("添加气球", true)
            case Chord("p", modifiers: [.command, .option]): ("显示或隐藏摄影预览", true)
            case Chord("s", modifiers: [.command, .option]): ("显示或隐藏场景层级", false)
            case Chord("i", modifiers: [.command, .option]): ("显示或隐藏检查器", false)
            case Chord("d", modifiers: .command): ("取消选择", true)
            case Chord("0", modifiers: .command): ("聚焦选中物体", true)
            case Chord("=", modifiers: .command), Chord("+", modifiers: .command),
                 Chord("=", modifiers: [.command, .shift]), Chord("+", modifiers: [.command, .shift]): ("放大视口", true)
            case Chord("-", modifiers: .command): ("缩小视口", true)
            case Chord("\u{F709}"), Chord("\u{F709}", modifiers: .shift): ("切换工作区焦点", false)
            case Chord("\t"), Chord("\t", modifiers: .shift),
                 Chord("\u{19}"), Chord("\u{19}", modifiers: .shift): ("切换键盘焦点", false)
            case Chord("\u{7F}"), Chord("\u{8}"), Chord("\u{F728}"): ("移除选中物体", false)
            case Chord("\u{1B}"): ("取消当前动作", false)
            default: nil
            }
        }

    }

    private struct Conflict: LocalizedError {
        let key: Chord
        let action: String

        var errorDescription: String? { "「\(key.label)」已用于「\(action)」。" }
    }

    private static let originals: [WorkspaceNavigationCommand: [Chord]] = [
        // Blender's keypad orbit; the keypad flag keeps the number row free.
        .orbitLeft: [Chord("4", modifiers: .numericPad)], .orbitRight: [Chord("6", modifiers: .numericPad)],
        .orbitUp: [Chord("8", modifiers: .numericPad)], .orbitDown: [Chord("2", modifiers: .numericPad)],
        .panUp: [Chord("\u{F700}")], .panDown: [Chord("\u{F701}")],
        .panLeft: [Chord("\u{F702}")], .panRight: [Chord("\u{F703}")],
        .zoomIn: [Chord("="), Chord("+"), Chord("=", modifiers: .shift), Chord("+", modifiers: .shift),
                  Chord("+", modifiers: .numericPad), Chord("=", modifiers: .numericPad)],
        .zoomOut: [Chord("-"), Chord("-", modifiers: .numericPad)],
        // Blender's View Selected is keypad period. F (as in Maya) covers keyboards without a keypad.
        .frameSelected: [Chord(".", modifiers: .numericPad), Chord("f")],
        // Blender's G (grab) and R (rotate) choose the matching tool.
        .moveTool: [Chord("g")], .rotateTool: [Chord("r")],
        // Space would also press a focused button under Full Keyboard Access, so pausing uses P.
        .togglePhysics: [Chord("p")],
        // Blender's Shift-Option-Z toggles viewport overlays.
        .toggleDrawingReference: [Chord("z", modifiers: [.shift, .option])]
    ]
    static let shared = WorkspaceKeyboardNavigation()
    private static let preferenceKey = "workspace.cameraKeyboard"
    @ObservationIgnored private let defaults: UserDefaults
    private var overrides: [WorkspaceNavigationCommand: [Chord]] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.preferenceKey),
           let saved = try? JSONDecoder().decode([WorkspaceNavigationCommand: [Chord]].self, from: data) {
            overrides = saved
        }
    }

    var hasOverrides: Bool { !overrides.isEmpty }

    func chords(for command: WorkspaceNavigationCommand) -> [Chord] {
        overrides[command] ?? Self.originals[command] ?? []
    }

    func label(for command: WorkspaceNavigationCommand) -> String {
        if command == .zoomIn, overrides[command] == nil { return "= / +" }
        if command == .zoomOut, overrides[command] == nil { return "-" }
        let keys = chords(for: command)
        return keys.isEmpty ? "未设置" : keys.map(\.label).joined(separator: " / ")
    }

    /// A help-text suffix naming the current viewport key, or nothing when the command has none.
    func hint(for command: WorkspaceNavigationCommand) -> String {
        chords(for: command).isEmpty ? "" : "视口快捷键：\(label(for: command))。"
    }

    func command(for event: NSEvent) -> WorkspaceNavigationCommand? {
        guard let chord = Chord(event: event), chord.reservation?.allowsExistingBinding != false else { return nil }
        return owner(of: chord)
    }

    /// Only existing navigation bindings count; reserved commands are checked separately when recording.
    func hasAssignedShortcut(_ chord: Chord) -> Bool { owner(of: chord) != nil }

    func setShortcut(_ chord: Chord?, for command: WorkspaceNavigationCommand) throws {
        if let chord {
            if let reserved = chord.reservation?.action ?? Self.menuOwner(of: chord, in: NSApp?.mainMenu) {
                throw Conflict(key: chord, action: reserved)
            }
            if let existing = owner(of: chord), existing != command {
                throw Conflict(key: chord, action: existing.rawValue)
            }
        }
        var updated = overrides
        let keys = chord.map { [$0] } ?? []
        updated[command] = keys == (Self.originals[command] ?? []) ? nil : keys
        guard updated != overrides else { return }
        defaults.set(try JSONEncoder().encode(updated), forKey: Self.preferenceKey)
        overrides = updated
    }

    func restoreDefaults() {
        defaults.removeObject(forKey: Self.preferenceKey)
        overrides = [:]
    }

    private func owner(of chord: Chord) -> WorkspaceNavigationCommand? {
        WorkspaceNavigationCommand.allCases.first { chords(for: $0).contains(chord) }
    }

    private static func menuOwner(of chord: Chord, in menu: NSMenu?) -> String? {
        for item in menu?.items ?? [] {
            if !item.keyEquivalent.isEmpty,
               Chord(item.keyEquivalent, modifiers: item.keyEquivalentModifierMask) == chord { return item.title }
            if let owner = menuOwner(of: chord, in: item.submenu) { return owner }
        }
        return nil
    }
}
