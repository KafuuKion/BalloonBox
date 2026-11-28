import SwiftUI

private typealias MouseNavigation = WorkspaceMouseNavigation

private extension MouseNavigation.Modifiers {
    var keyNames: [String] {
        var names: [String] = []
        if contains(.control) { names.append("Control") }
        if contains(.option) { names.append("Option") }
        if contains(.shift) { names.append("Shift") }
        return names
    }
}

private extension MouseNavigation.Chord {
    var displayName: String { (modifiers.keyNames + [button.label]).joined(separator: "+") }
}

struct WorkspaceNavigationSettings: View {
    private let navigation: MouseNavigation
    @AppStorage(TransformTool.combinedControlsPreference) private var combinesMoveAndRotate = false
    @State private var draft: MouseNavigation.Mapping
    @State private var saveError: String?

    init(navigation: WorkspaceMouseNavigation = .shared) {
        self.navigation = navigation
        _draft = State(initialValue: navigation.custom)
    }

    private static let modifierChoices: [MouseNavigation.Modifiers] = [
        [], .shift, .option, .control, [.option, .shift], [.control, .shift],
        [.control, .option], [.control, .option, .shift],
    ]

    static func viewportHelp(for mapping: WorkspaceMouseNavigation.Mapping) -> String {
        "\(mapping[.orbit].displayName)拖动环绕，\(mapping[.pan].displayName)拖动平移。触控板双指滑动环绕，Shift+双指滑动平移，滚轮或捏合缩放。"
    }

    private var draftError: String? {
        do {
            try draft.validate()
            return nil
        } catch {
            return error.localizedDescription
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
                     ? "第四鼠标键（Mouse4）与中键使用相同绑定。也可用Option+左键拖动环绕。"
                     : "第四鼠标键（Mouse4）与中键使用相同绑定。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("触控板与滚轮") {
                Text("双指滑动环绕，Shift+双指滑动平移。捏合、滚轮或按住Control或Command双指上下滑动可缩放。")
            }
            Button("恢复默认导航设置") {
                navigation.restoreDefaults()
                draft = navigation.custom
                saveError = nil
            }
            .disabled(navigation.preset == .blender && navigation.custom == .blender && draft == .blender)
            .help("恢复Blender预设并重置自定义绑定")
        }
        .formStyle(.grouped)
        .frame(width: 500, height: navigation.preset == .custom ? 510 : 440)
        .onAppear { draft = navigation.custom }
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
