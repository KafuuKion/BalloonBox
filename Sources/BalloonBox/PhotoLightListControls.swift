import AppKit
import SwiftUI
import simd

/// The row selected in the light list. The estimated key and fill are always the first two rows.
enum PhotoLightSelection: Hashable {
    case key, fill
    case light(UUID)
}

/// A lights panel in the style of an outliner: one row per light with its visibility switch,
/// then add, duplicate and delete for the selected row.
struct PhotoLightList: View {
    let scene: SceneState
    let photography: PhotoBackground
    @Binding var selection: PhotoLightSelection
    /// The row with keyboard focus, reached with Tab under Full Keyboard Access; a click only selects.
    @FocusState private var focusedRow: PhotoLightSelection?

    var body: some View {
        let lighting = photography.photoLighting
        VStack(alignment: .leading, spacing: 4) {
            Text("灯光").font(.headline)
            row(.key, title: photography.isStudio ? "主光（摄影棚）" : "主光（照片估光）", image: "sun.max.fill",
                enabled: lighting?.keyEnabled ?? true) { enabled in
                scene.edit(enabled ? "打开主光" : "关闭主光") { photography.setEstimatedLight(key: enabled) }
            }
            row(.fill, title: "补光（环境）", image: "circle.lefthalf.filled", enabled: lighting?.fillEnabled ?? true) { enabled in
                scene.edit(enabled ? "打开补光" : "关闭补光") { photography.setEstimatedLight(fill: enabled) }
            }
            ForEach(lighting?.lights ?? []) { light in
                row(.light(light.id), title: "\(light.name) · \(light.kind.title)", image: light.kind.systemImage,
                    enabled: light.isEnabled) { enabled in
                    var changed = light
                    changed.isEnabled = enabled
                    scene.edit(enabled ? "打开灯光" : "关闭灯光") { photography.updateLight(changed) }
                }
            }
            HStack {
                Menu {
                    ForEach(PhotoLight.Kind.allCases) { kind in
                        Button(kind.title, systemImage: kind.systemImage) {
                            let added = scene.edit("添加\(kind.title)") {
                                photography.addLight(kind, camera: scene.editorCamera)
                            }
                            if let id = added ?? nil { selection = .light(id) }
                        }
                    }
                } label: {
                    Label("添加灯光", systemImage: "plus")
                }
                .fixedSize()
                .help("新灯光对准当前相机焦点，并打开摄影灯光。")
                Button("复制", systemImage: "plus.square.on.square") {
                    let copied: UUID?? = switch selection {
                    case .key: scene.edit("复制主光") { photography.duplicateKeyLight(workspaceCamera: scene.editorCamera) }
                    case .light(let id): scene.edit("复制灯光") { photography.duplicateLight(id) }
                    case .fill: nil
                    }
                    if let id = copied ?? nil { selection = .light(id) }
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel(selection == .key ? "复制主光" : "复制灯光")
                .disabled(selection == .fill)
                .help(selection == .key ? "把当前主光复制为独立灯光，不再跟随照片估光。" : "复制选中的灯光。")
                Button("删除", systemImage: "minus") {
                    if case .light(let id) = selection { remove(id) }
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("删除灯光")
                .disabled({ if case .light = selection { false } else { true } }())
                .help("主光和补光不可删除，可关闭。")
            }
        }
        .onChange(of: lighting?.lights.map(\.id)) { _, ids in
            if case .light(let id) = selection, ids?.contains(id) != true { selection = .key }
        }
        // As in the Finder, ⌫ deletes the selected light when no row has keyboard focus (a clicked row is
        // selected, not focused) and no text is being edited in the popover. The key and fill stay.
        .background(PhotoLightDeleteKey(isActive: focusedRow == nil) {
            if case .light(let id) = selection { remove(id) }
        })
    }

    /// Removes an added light and selects the row that takes its place, as in an outliner.
    private func remove(_ id: UUID) {
        let lights = photography.photoLighting?.lights ?? []
        let index = lights.firstIndex { $0.id == id }
        scene.edit("删除灯光") { photography.removeLight(id) }
        let remaining = photography.photoLighting?.lights ?? []
        if let index, !remaining.isEmpty {
            selection = .light(remaining[min(index, remaining.count - 1)].id)
        } else {
            selection = .key
        }
    }

    private func row(_ value: PhotoLightSelection, title: String, image: String, enabled: Bool,
                     toggle: @escaping @MainActor (Bool) -> Void) -> some View {
        HStack(spacing: 6) {
            Toggle(title, isOn: Binding(get: { enabled }, set: { value in toggle(value) }))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .help(enabled ? "关闭此灯" : "打开此灯")
            // A plain button, so Tab with Full Keyboard Access and VoiceOver select the row as a click does.
            Button { selection = value } label: {
                Label(title, systemImage: image)
                    .foregroundStyle(enabled ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .focused($focusedRow, equals: value)
            .onscreenCheckFrame("light row " + title)
            .accessibilityAddTraits(selection == value ? .isSelected : [])
            .accessibilityHint("在下方编辑此灯")
            Spacer()
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .background(selection == value ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture { selection = value }
        // A focused row (Full Keyboard Access) takes Delete itself: it removes that added light like the minus
        // button and does nothing on the key and fill, which can only be switched off. Handling it here
        // also keeps the key from reaching the scene list behind this popover.
        .onDeleteCommand {
            if case .light(let id) = value { remove(id) }
        }
    }
}

/// ⌫ (or forward delete) without modifiers while the light popover shows, `isActive` and no text is being edited.
/// `delete` removes the selected added light, if any.
private struct PhotoLightDeleteKey: NSViewRepresentable {
    var isActive: Bool
    var delete: @MainActor () -> Void

    func makeNSView(context: Context) -> KeyMonitor { KeyMonitor() }

    func updateNSView(_ view: KeyMonitor, context: Context) {
        view.isActive = isActive
        view.delete = delete
    }

    static func dismantleNSView(_ view: KeyMonitor, coordinator: ()) {
        view.stopMonitoring()
        view.delete = nil
    }

    final class KeyMonitor: NSView {
        var isActive = false
        var delete: (@MainActor () -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handles(event) == true ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// A click on a row does not make the popover the key window: AppKit sends the key to the workspace window
        /// under it (the popover's parent, whose first responder is then the popover), so keys aimed at either count.
        private func handles(_ event: NSEvent) -> Bool {
            guard let key = event.specialKey, [.delete, .backspace, .deleteForward].contains(key),
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  let window, window.isVisible, let target = NSApp.window(withWindowNumber: event.windowNumber),
                  target === window || target === window.parent,
                  !(target.firstResponder is NSText), !(window.firstResponder is NSText) else { return false }
            // The key and fill only switch off; either way ⌫ stays in the popover, away from the scene behind it.
            // Consume repeats for both deletion paths; the first press and text editing keep their existing paths.
            if event.isARepeat { return true }
            guard isActive else { return false }
            delete?()
            return true
        }
    }
}

/// Edits one added light as a draft. 应用 records one undoable step.
struct PhotoLightEditor: View {
    let scene: SceneState
    let photography: PhotoBackground
    let applied: PhotoLight
    @State private var draft: PhotoLight

    init(scene: SceneState, photography: PhotoBackground, applied: PhotoLight) {
        self.scene = scene
        self.photography = photography
        self.applied = applied
        _draft = State(initialValue: applied)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("名称", text: $draft.name)
            Picker("类型", selection: Binding(
                get: { draft.kind },
                set: { kind in
                    guard kind != draft.kind else { return }
                    draft.kind = kind
                    draft.size = kind.defaultSize
                    if kind == .area, simd_length_squared(draft.target - draft.position) == 0 {
                        draft.target = SIMD3<Double>(scene.editorCamera.focus)
                    }
                }
            )) {
                ForEach(PhotoLight.Kind.allCases) { Text($0.title).tag($0) }
            }
            switch draft.kind {
            case .directional:
                angle("方位角（度）", value: $draft.azimuthDegrees, in: -180...180)
                angle("仰角（度）", value: $draft.elevationDegrees, in: -90...90)
                Text("方位角从 +Z 向 +X 转。平行光照亮整个场景，没有衰减。")
                    .foregroundStyle(.secondary)
            case .point, .area:
                vector("位置（米）", $draft.position)
                if draft.kind == .area {
                    vector("对准（米）", $draft.target)
                    Button("对准相机焦点") { draft.target = SIMD3<Double>(scene.editorCamera.focus) }
                }
                Text("强度为光轴上 1 米处的照度，按距离平方衰减。")
                    .foregroundStyle(.secondary)
            }
            ColorPicker("颜色", selection: Binding {
                Color(.sRGB, red: draft.color.x, green: draft.color.y, blue: draft.color.z)
            } set: { color in
                guard let rgb = NSColor(color).usingColorSpace(.extendedSRGB) else { return }
                draft.color = [Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent)]
            }, supportsOpacity: false)
            number("强度", value: $draft.intensity)
                .help("1 使正对的白色漫反射表面达到 SDR 白。")
            number(draft.kind.sizeLabel, value: $draft.size)
                .help("0 为硬阴影。越大阴影越柔和、反射的灯形越大。")
            Toggle("投射阴影", isOn: $draft.castsShadows)
            HStack {
                Button("还原") { draft = applied }
                    .disabled(draft == applied)
                Spacer()
                Button("应用") {
                    scene.edit("调整灯光") { photography.updateLight(draft) }
                }
                .disabled(draft == applied || !draft.isValid)
            }
        }
        .onChange(of: applied) { previous, value in draft = Self.rebased(draft, from: previous, to: value) }
    }

    /// The list's on/off switch is not part of this draft: switching the light keeps the edits in progress and 应用 keeps
    /// the switch, as an inspector keeps a pending edit when another control changes the same object (BX-21). Undo, redo
    /// and 应用 show the light as it now is.
    private static func rebased(_ draft: PhotoLight, from previous: PhotoLight, to applied: PhotoLight) -> PhotoLight {
        var switched = previous
        switched.isEnabled = applied.isEnabled
        guard switched == applied else { return applied }
        var kept = draft
        kept.isEnabled = applied.isEnabled
        return kept
    }

    private func angle(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range) { Text(title) }
                    .labelsHidden()
                    .accessibilityValue(value.wrappedValue.formatted(.number.precision(.fractionLength(0...1))) + "°")
                TextField(title, value: value, format: .number.precision(.fractionLength(0...1)))
                    .labelsHidden()
                    .frame(width: 52)
            }
        }
    }

    private func number(_ title: String, value: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField(title, value: value, format: .number)
                .labelsHidden()
                .frame(width: 80)
        }
    }

    private func vector(_ title: String, _ value: Binding<SIMD3<Double>>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { axis in
                    TextField(["X", "Y", "Z"][axis], value: Binding(
                        get: { value.wrappedValue[axis] },
                        set: { value.wrappedValue[axis] = $0 }
                    ), format: .number.precision(.fractionLength(0...3)))
                    .frame(width: 54)
                    .accessibilityLabel("\(title) \(["X", "Y", "Z"][axis])")
                }
            }
        }
    }
}
