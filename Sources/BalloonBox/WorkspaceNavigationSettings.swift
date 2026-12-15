import AppKit
import SwiftUI

private typealias MouseNavigation = WorkspaceMouseNavigation

struct WorkspaceNavigationSettings: View {
    private let navigation: MouseNavigation
    private let keyboardNavigation: WorkspaceKeyboardNavigation
    @State private var command = WorkspaceNavigationCommand.panLeft
    @State private var recording: WorkspaceNavigationCommand?
    @State private var shortcutError: String?
    @AppStorage(TransformTool.combinedControlsPreference) private var combinesMoveAndRotate = false
    @State private var draft: MouseNavigation.Mapping
    @State private var saveError: String?

    init(navigation: WorkspaceMouseNavigation = .shared, keyboardNavigation: WorkspaceKeyboardNavigation = .shared) {
        self.navigation = navigation
        self.keyboardNavigation = keyboardNavigation
        _draft = State(initialValue: navigation.custom)
    }

    private static let modifierChoices: [MouseNavigation.Modifiers] = [
        [], .shift, .option, .control, [.option, .shift], [.control, .shift],
        [.control, .option], [.control, .option, .shift],
    ]

    static func viewportHelp(for navigation: WorkspaceMouseNavigation) -> String {
        let mapping = navigation.active
        let leftDrags = navigation.preset == .blender ? "Shift+左键拖动平移，Option+左键拖动缩放；Option+左键按住运行中的充放气气球充气，Shift+Option放气。" : ""
        return "\(mapping[.orbit].displayName)拖动环绕，\(mapping[.pan].displayName)拖动平移。\(leftDrags)" +
            "触控板双指滑动环绕，Shift+双指滑动平移，滚轮或捏合缩放。"
    }

    private var draftError: String? {
        do {
            try draft.validate()
            return nil
        } catch {
            let message = error.localizedDescription
            guard case let .duplicate(chord, _, _)? = error as? MouseNavigation.BindingError else { return message }
            if let applied = navigation.action(for: chord) {
                return "\(message)当前生效的操作是「\(applied.label)」。"
            }
            return "\(message)该组合当前空闲。"
        }
    }

    var body: some View {
        Form {
            Section("物体变换") {
                Toggle("合并移动和旋转控件", isOn: $combinesMoveAndRotate)
                    .help("在选中物体上同时显示移动轴和旋转环")
            }
            Section("视图导航") {
                Picker("鼠标预设", selection: Binding(get: { navigation.preset }, set: { preset in
                    navigation.select(preset)
                    draft = navigation.custom
                    saveError = nil
                })) {
                    ForEach(MouseNavigation.Preset.allCases, id: \.self) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                .pickerStyle(.segmented)

                ForEach(MouseNavigation.Action.allCases, id: \.self) { action in
                    if navigation.preset == .custom {
                        LabeledContent(action.label) { chordEditor(for: action) }
                    } else {
                        LabeledContent(action.label, value: navigation.active[action].displayName + "拖动")
                    }
                }

                if navigation.preset == .custom {
                    if let message = draftError ?? saveError {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                    Button("应用自定义绑定") {
                        do {
                            try navigation.setCustom(draft)
                            saveError = nil
                        } catch {
                            saveError = error.localizedDescription
                        }
                    }
                    .disabled(draftError != nil || draft == navigation.custom)
                }
                Text(navigation.preset == .blender
                     ? "第四鼠标键（Mouse4）与中键使用相同绑定。也可用Shift+左键拖动平移、Option+左键拖动缩放（触控板按下拖动同样有效）；在物体上按下后拖动同样移动镜头，在变换轴上按下仍拖动轴。物理运行时，Option+左键按住充放气气球是充气、加Shift是放气（同BalloonSpace 2D），按住期间按下或松开Shift换向，松开停在当前气量。"
                     : "第四鼠标键（Mouse4）与中键使用相同绑定。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            keyboardShortcuts
            Section("触控板与滚轮") {
                Text("双指滑动环绕，Shift+双指滑动平移。捏合、滚轮或按住Control或Command双指上下滑动可缩放。")
            }
            Button("恢复默认鼠标设置") {
                navigation.restoreDefaults()
                draft = navigation.custom
                saveError = nil
            }
            .disabled(navigation.preset == .blender && navigation.custom == .blender && draft == .blender)
            .help("恢复Blender预设并重置自定义绑定")
        }
        .formStyle(.grouped)
        .frame(width: 500, height: navigation.preset == .custom ? 550 : 480)
        .onAppear { draft = navigation.custom }
    }

    private var keyboardShortcuts: some View {
        Section("视口键盘快捷键") {
            Picker("动作", selection: $command) {
                ForEach(WorkspaceNavigationCommand.allCases.filter { $0.cameraAction != nil }) { action in
                    Text(action.rawValue).tag(action)
                }
                Divider()
                ForEach(WorkspaceNavigationCommand.allCases.filter { $0.cameraAction == nil }) { action in
                    Text(action.rawValue).tag(action)
                }
            }
            .onChange(of: command) {
                recording = nil
                shortcutError = nil
            }
            LabeledContent("快捷键", value: keyboardNavigation.label(for: command))
            HStack {
                Button("录入快捷键…") {
                    recording = command
                    shortcutError = nil
                }
                .disabled(recording != nil)
                Button("清除") { assign(nil, to: command) }
                    .disabled(keyboardNavigation.chords(for: command).isEmpty || recording != nil)
                Spacer()
                Button("恢复默认键盘") {
                    recording = nil
                    shortcutError = nil
                    keyboardNavigation.restoreDefaults()
                }
                .disabled(!keyboardNavigation.hasOverrides)
            }
            if let recording {
                Text("按下键或组合，按 Esc 取消。")
                    .background(CameraShortcutRecorder(command: recording.rawValue) { event in
                        self.recording = nil
                        if let chord = WorkspaceKeyboardNavigation.Chord(event: event), chord != WorkspaceKeyboardNavigation.Chord("\u{1B}") {
                            assign(chord, to: recording)
                        }
                    })
            }
            if let shortcutError {
                Label(shortcutError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
            Text("点按视口后生效，在文本框中输入时不触发。空格会按下键盘焦点所在的按钮，所以暂停／继续物理默认用 P。")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("视口中可用⌘=／⌘+放大、⌘-缩小、⌘0聚焦选中物体；视口或场景层级中可用⌘D取消选择。已有导航绑定占用时沿用原绑定。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func assign(_ chord: WorkspaceKeyboardNavigation.Chord?, to command: WorkspaceNavigationCommand) {
        do {
            try keyboardNavigation.setShortcut(chord, for: command)
            shortcutError = nil
        } catch {
            shortcutError = error.localizedDescription
        }
    }

    private func chordEditor(for action: MouseNavigation.Action) -> some View {
        HStack(spacing: 8) {
            Picker("修饰键", selection: Binding(get: { draft[action].modifiers.rawValue }, set: { raw in
                draft[action].modifiers = .init(rawValue: raw)
                saveError = nil
            })) {
                ForEach(Self.modifierChoices.indices, id: \.self) { index in
                    let modifiers = Self.modifierChoices[index]
                    Text(modifiers.isEmpty ? "无修饰键" : modifiers.keyNames.joined(separator: "+"))
                        .tag(modifiers.rawValue)
                }
            }
            .accessibilityLabel(action.label + "修饰键")
            Picker("鼠标按钮", selection: Binding(get: { draft[action].button }, set: { button in
                draft[action].button = button
                saveError = nil
            })) {
                ForEach(MouseNavigation.Button.allCases, id: \.self) { button in
                    Text(button.label).tag(button)
                }
            }
            .accessibilityLabel(action.label + "鼠标按钮")
        }
        .labelsHidden()
    }
}

private struct CameraShortcutRecorder: NSViewRepresentable {
    /// The action being recorded, which VoiceOver reads when the recorder takes keyboard focus.
    let command: String
    let onKey: (NSEvent) -> Void

    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        view.onKey = onKey
        view.setAccessibilityLabel("「\(command)」的快捷键")
        return view
    }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.onKey = onKey
        view.setAccessibilityLabel("「\(command)」的快捷键")
    }

    final class RecorderView: NSView {
        var onKey: ((NSEvent) -> Void)?
        override var acceptsFirstResponder: Bool { true }

        // The recorder holds keyboard focus while it waits, so it is the element VoiceOver lands on.
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .group }
        override func accessibilityRoleDescription() -> String? { "快捷键录入" }
        override func accessibilityHelp() -> String? { "按下键或组合，按 Esc 取消。" }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { @MainActor [weak self] in
                guard let self else { return }
                window?.makeFirstResponder(self)
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.type == .keyDown else { return false }
            return record(event)
        }

        override func keyDown(with event: NSEvent) {
            if !record(event) { super.keyDown(with: event) }
        }

        private func record(_ event: NSEvent) -> Bool {
            guard let onKey else { return false }
            if !event.isARepeat { onKey(event) }
            return true
        }
    }
}
