import SwiftUI
import UniformTypeIdentifiers

struct PhotoLensControls: View {
    enum Context {
        case studio
        case flatPhoto
        case unalignedRelativePhoto
        case alignedRelativePhoto
        case registeredPhoto

        var hasRelativeDepth: Bool { self == .unalignedRelativePhoto || self == .alignedRelativePhoto }
    }

    private enum NumberField: CaseIterable {
        case aperture, focalLength, sensorWidth, sensorHeight, focus, nearClear, farClear

        static let metricFocusFields: [Self] = [.focus, .nearClear, .farClear]

        var key: WritableKeyPath<CameraLensSettings, Double> {
            switch self {
            case .aperture: \.fNumber
            case .focalLength: \.focalLengthMM
            case .sensorWidth: \.sensorWidthMM
            case .sensorHeight: \.sensorHeightMM
            case .focus: \.focusDistanceMeters
            case .nearClear: \.nearClearMeters
            case .farClear: \.farClearMeters
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .aperture: "光圈（f/）"
            case .focalLength: "焦距（毫米）"
            case .sensorWidth: "传感器宽（毫米）"
            case .sensorHeight: "传感器高（毫米）"
            case .focus: "对焦距离（米）"
            case .nearClear: "向近处扩展（米）"
            case .farClear: "向远处扩展（米）"
            }
        }

        var minimum: Double {
            switch self {
            case .aperture, .focalLength, .sensorWidth, .sensorHeight: 0.1
            case .focus, .nearClear, .farClear: 0
            }
        }

        static func strings(for settings: CameraLensSettings) -> [Self: String] {
            let decimalSeparator = Locale.current.decimalSeparator ?? "."
            return Dictionary(uniqueKeysWithValues: allCases.map { field in
                let string = String(settings[keyPath: field.key])
                    .replacingOccurrences(of: ".", with: decimalSeparator)
                return (field, string)
            })
        }
    }

    let photography: PhotoBackground
    let scene: SceneState
    let context: Context
    private var settings: CameraLensSettings { photography.lensSettings }
    private var usesRelativeFocus: Bool {
        context.hasRelativeDepth && draft.usesRelativePhotoFocus(hasAlignment: context == .alignedRelativePhoto)
    }
    let sliderEditingChanged: (Bool) -> Void
    @State private var draft: CameraLensSettings
    @State private var numbers: [NumberField: String]
    @State private var synchronizedSettings: CameraLensSettings
    @State private var showsMetricFocus = false
    @State private var showsOptics = false
    @State private var showsBokeh = false
    @State private var presetPanelOpen = false

    init(photography: PhotoBackground, scene: SceneState, context: Context,
         sliderEditingChanged: @escaping (Bool) -> Void) {
        self.photography = photography
        self.scene = scene
        self.context = context
        self.sliderEditingChanged = sliderEditingChanged
        let settings = photography.lensSettings
        _draft = State(initialValue: settings)
        _numbers = State(initialValue: NumberField.strings(for: settings))
        _synchronizedSettings = State(initialValue: settings)
    }

    var body: some View {
        let candidate = validatedSettings
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .vertical) {
                cameraAndLensEditor
                ScrollView { cameraAndLensEditor }
                    .defaultScrollAnchor(.top)
            }
            .frame(maxHeight: 540)

            Divider()
            HStack {
                Button("恢复景深默认值") {
                    var defaults = CameraLensSettings()
                    defaults.isEnabled = draft.isEnabled
                    replaceDraft(with: defaults)
                }
                .disabled(!draft.isEnabled)
                Menu("设置文件") {
                    Button("保存已应用的设置…", action: saveLensPreset)
                    Button("载入镜头设置…", action: loadLensPreset)
                }
                .disabled(presetPanelOpen)
                Spacer()
                Button("应用景深") {
                    guard let candidate else { return }
                    applyDraft(candidate)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(candidate == nil || candidate == settings)
            }
        }
        .padding(16)
        .frame(width: 380)
        .onChange(of: settings) { synchronizeDraft() }
    }

    private var cameraAndLensEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            PhotoCameraAngleControls(photography: photography, scene: scene, changeImportedCamera: changeImportedCamera)
            Divider()
            Toggle("启用景深", isOn: $draft.isEnabled)
                .font(.headline)
            if draft.isEnabled {
                editor
                if validatedSettings == nil {
                    Text("请核对镜头数值。米制对焦距离须至少为焦距的1.01倍，清晰范围扩展可为0。")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            numberField(.aperture)
                .help("光圈值越小，焦外虚化越明显。")

            VStack(alignment: .leading, spacing: 6) {
                Text("对焦与焦内范围").font(.headline)
                if context == .alignedRelativePhoto {
                    Picker("对焦依据", selection: Binding(
                        get: { draft.alignedFocusUsesSceneDistance == true },
                        set: { draft.alignedFocusUsesSceneDistance = $0 ? true : nil }
                    )) {
                        Text("照片相对深度").tag(false)
                        Text("对齐后的场景距离").tag(true)
                    }
                }
                if usesRelativeFocus {
                    Text("照片相对深度从0%（远）到100%（近）。")
                        .foregroundStyle(.secondary)
                    slider("照片对焦位置", value: $draft.relativeFocus)
                    slider("向近处扩展", value: $draft.relativeNearClear)
                    slider("向远处扩展", value: $draft.relativeFarClear)
                    if context == .unalignedRelativePhoto {
                        DisclosureGroup("虚拟物体对焦", isExpanded: $showsMetricFocus) {
                            metricFocus
                                .padding(.top, 6)
                        }
                    }
                } else {
                    metricFocus
                    if context == .flatPhoto {
                        Text("当前背景按平面显示，景深作用于虚拟物体。")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            DisclosureGroup("景深焦距与传感器", isExpanded: $showsOptics) {
                VStack(alignment: .leading, spacing: 6) {
                    numberField(.focalLength)
                    numberField(.sensorWidth)
                    numberField(.sensorHeight)
                    if photography.hasProjectionBlurScale(workspaceCamera: scene.editorCamera) {
                        Toggle("用镜头与传感器计算虚化", isOn: Binding(
                            get: { draft.usesLensDimensionsForBlur == true },
                            set: { draft.usesLensDimensionsForBlur = $0 ? true : nil }
                        ))
                        .help("启用后，虚化按这里设置的焦距与传感器尺寸计算，取景与深度对齐沿用相机标定。")
                        if draft.usesLensDimensionsForBlur != true {
                            Text("当前虚化使用取景的像素比例。")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if context != .studio {
                        Text("这些参数用于计算虚化。原片中已有的虚化会保留。")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 6)
            }

            DisclosureGroup("高级散景", isExpanded: $showsBokeh) {
                bokeh
                    .padding(.top, 6)
            }
        }
    }

    private var metricFocus: some View {
        VStack(alignment: .leading, spacing: 6) {
            numberField(.focus)
            numberField(.nearClear)
            numberField(.farClear)
        }
    }

    private var bokeh: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("光圈形状", selection: $draft.bladeCount) {
                Text("圆形").tag(0)
                ForEach(3...32, id: \.self) { count in
                    Text("\(count)片叶片").tag(count)
                }
            }
            .pickerStyle(.menu)
            if draft.bladeCount >= 3 {
                // Kept while a round shape is chosen, so switching back restores it.
                slider("叶片角度", value: degrees(\.rotationRadians), range: -180...180, step: 1, degrees: true)
                    .help("转动叶片形成的多边形光斑，全画面一致。")
            }
            slider("焦外高光增益", value: $draft.highlightBoost, range: CameraLensSettings.highlightBoostRange)
            slider("柔边", value: $draft.softness)
                .help("柔化焦外光斑的边缘。")
            slider("焦外二线性", value: $draft.rim)
                .help("增强焦外光斑的边缘，使虚化线条形成双边。")
            slider("口径蚀", value: $draft.catsEye)
                .help("让画面边缘的焦外光斑呈猫眼形。")
            slider("焦外旋转", value: degrees(\.swirlRadians), range: -180...180, step: 1, degrees: true)
                .help("压扁画面边缘的焦外光斑，压扁方向从径向转过此角度，形成绕画面中心的旋转感；越靠边越明显，前景与背景方向相反。圆形和多边形光斑都适用，中央光斑不变形。")
            slider("像场弯曲", value: $draft.fieldCurvature, range: -1...1)
                .help("正值使画面边缘的焦点靠近相机，负值使其远离。")
        }
    }

    private func numberField(_ field: NumberField) -> some View {
        LabeledContent(field.title) {
            TextField(field.title, text: Binding(
                get: { numbers[field, default: ""] },
                set: { numbers[field] = $0 }
            ))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 84)
        }
    }

    private func slider(_ title: LocalizedStringKey, value: Binding<Double>,
                        range: ClosedRange<Double> = 0...1, step: Double = 0.01,
                        degrees: Bool = false) -> some View {
        let display = degrees
            ? value.wrappedValue.formatted(.number.precision(.fractionLength(0))) + "°"
            : value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        return HStack {
            Slider(value: value, in: range, step: step, onEditingChanged: sliderEditingChanged) { Text(title) }
                .accessibilityValue(Text(display))
            Text(display)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private func degrees(_ key: WritableKeyPath<CameraLensSettings, Double>) -> Binding<Double> {
        Binding(get: { draft[keyPath: key] * 180 / .pi },
                set: { draft[keyPath: key] = $0 * .pi / 180 })
    }

    private var validatedSettings: CameraLensSettings? {
        guard draft.isEnabled else {
            var disabled = settings
            disabled.isEnabled = false
            return disabled
        }
        let opticalFields = NumberField.allCases.filter { !NumberField.metricFocusFields.contains($0) }
        guard let optics = applyingNumbers(opticalFields, to: draft) else { return nil }
        let metric = validMetricFocus(in: optics)
        if !usesRelativeFocus || context == .unalignedRelativePhoto { return metric }
        return metric ?? (optics.isValid ? optics : nil)
    }

    private func applyingNumbers(_ fields: [NumberField], to settings: CameraLensSettings) -> CameraLensSettings? {
        var result = settings
        let decimalSeparator = Locale.current.decimalSeparator ?? "."
        for field in fields {
            guard let string = numbers[field],
                  let value = Double(string.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: decimalSeparator, with: ".")),
                  value.isFinite, value >= field.minimum else { return nil }
            result[keyPath: field.key] = value
        }
        return result
    }

    private func validMetricFocus(in settings: CameraLensSettings) -> CameraLensSettings? {
        guard let result = applyingNumbers(NumberField.metricFocusFields, to: settings),
              result.focusDistanceMeters >= result.focalLengthMM * 0.00101,
              (result.focusDistanceMeters + result.farClearMeters).isFinite,
              result.isValid else { return nil }
        return result
    }

    private func applyDraft(_ candidate: CameraLensSettings) {
        // Incomplete metric input can stay pending while the relative basis is applied.
        let keepMetricDraft = candidate.isEnabled && context == .alignedRelativePhoto && usesRelativeFocus &&
            validMetricFocus(in: candidate) == nil
        let pending = keepMetricDraft ? numbers.filter { NumberField.metricFocusFields.contains($0.key) } : [:]
        scene.edit("调整摄影镜头") { photography.setLensSettings(candidate) }
        replaceDraft(with: settings)
        numbers.merge(pending) { _, typed in typed }
        synchronizedSettings = settings
    }

    private func replaceDraft(with settings: CameraLensSettings) {
        draft = settings
        numbers = NumberField.strings(for: settings)
    }

    private func synchronizeDraft() {
        guard settings != synchronizedSettings else { return }
        replaceDraft(with: settings)
        synchronizedSettings = settings
    }

    private func saveLensPreset() {
        let preset = PhotoLensPreset(settings: settings)
        let panel = NSSavePanel()
        panel.title = "保存已应用的镜头设置"
        panel.nameFieldStringValue = "BalloonBox-镜头设置.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        runPresetPanel(panel) { try preset.write(to: $0) }
    }

    private func loadLensPreset() {
        let sourceID = photography.photoSourceRevision
        let session = scene.projectSession
        let panel = NSOpenPanel()
        panel.title = "载入镜头设置"
        panel.prompt = "载入"
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        runPresetPanel(panel) { url in
            guard scene.projectSession === session else { throw CancellationError() }
            let preset = try PhotoLensPreset.read(from: url)
            try preset.apply(to: photography, in: scene, sourceID: sourceID)
            synchronizeDraft()
        }
    }

    private func runPresetPanel(_ panel: NSSavePanel, action: @escaping @MainActor (URL) throws -> Void) {
        guard !presetPanelOpen else { return }
        presetPanelOpen = true
        let window = NSApp?.mainWindow ?? NSApp?.keyWindow
        Task { @MainActor in
            defer { presetPanelOpen = false }
            let response = if let window, window.isVisible {
                await panel.beginSheetModal(for: window)
            } else {
                await panel.begin()
            }
            guard response == .OK, let url = panel.url else { return }
            do {
                try action(url)
            } catch is CancellationError {
                return
            } catch {
                let alert = NSAlert()
                alert.messageText = "镜头设置文件操作失败"
                alert.informativeText = error.localizedDescription
                if let window, window.isVisible {
                    _ = await alert.beginSheetModal(for: window)
                } else {
                    _ = alert.runModal()
                }
            }
        }
    }

    private func changeImportedCamera(undo: Bool) {
        synchronizeDraft()
        let label = undo ? "撤回本次EXIF相机调整" : "重做本次EXIF相机调整"
        guard scene.edit(label, {
            undo ? photography.undoImportedCameraAdjustment() : photography.redoImportedCameraAdjustment()
        }) == true else { return }

        // Keep pending edits to fields outside this EXIF operation.
        let updated = settings
        let displayed = NumberField.strings(for: updated)
        for field in NumberField.allCases where synchronizedSettings[keyPath: field.key] != updated[keyPath: field.key] {
            draft[keyPath: field.key] = updated[keyPath: field.key]
            numbers[field] = displayed[field]
        }
        synchronizedSettings = updated
    }
}

private struct PhotoCameraAngleControls: View {
    private enum EntryUnit { case focalLength, verticalAngle }

    let photography: PhotoBackground
    let scene: SceneState
    let changeImportedCamera: (_ undo: Bool) -> Void
    @State private var unit = EntryUnit.focalLength
    @State private var input = ""
    // Preserve the value behind rounded display text while changing entry units.
    @State private var convertedEquivalent: Double?
    @State private var rejected = false

    private var camera: WorkspaceCamera {
        photography.renderingCamera(workspaceCamera: scene.editorCamera)
    }
    private var usesCalibration: Bool { photography.registeredCameraIntrinsics != nil }
    private var aspect: Double? {
        guard let frame = photography.previewPhoto?.color else { return nil }
        return Double(frame.width) / Double(frame.height)
    }

    private var verticalAngle: Double? {
        guard let photo = photography.previewPhoto, let aspect else { return nil }
        let intrinsics = CameraLensFrame.intrinsics(photography.lensSettings, fixedPhoto: photography.photo != nil,
            recorded: photography.effectivePhotoIntrinsics, width: photo.color.width, height: photo.color.height,
            equivalentFocalLengthMM: camera.equivalentFocalLengthMM)
        guard let intrinsics else { return camera.verticalFieldOfViewDegrees(aspectRatio: aspect) }
        let center = Double(intrinsics.center.y), focal = Double(intrinsics.focal.y)
        return (atan(center / focal) + atan((1 - center) / focal)) * 180 / .pi
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("取景依据") {
                if let angle = verticalAngle {
                    Text(photography.cameraAngleSourceLabel(for: camera) + "，垂直" + number(angle) + "°")
                } else { Text(photography.cameraAngleSourceLabel(for: camera)) }
            }
            if let exif = photography.photo?.cameraExif {
                let fields = [exif.focalLengthMM.map { "焦距" + number($0) + "毫米" },
                              exif.equivalent35MM.map { "35mm等效" + number($0) + "毫米" },
                              exif.fNumber.map { "f/" + number($0) }]
                    .compactMap { $0 }
                if !fields.isEmpty {
                    LabeledContent(photography.photo?.isRenderedComposite == true ? "背景原片记录" : "原片镜头") {
                        Text(fields.joined(separator: "，"))
                    }
                        .font(.caption)
                }
            }
            if !usesCalibration {
                HStack {
                    Picker("取景输入单位", selection: $unit) {
                        Text("35mm等效焦距（毫米）").tag(EntryUnit.focalLength)
                        Text("垂直视角（度）").tag(EntryUnit.verticalAngle)
                    }
                    .labelsHidden()
                    TextField("自动", text: Binding(get: { input }, set: { text in
                        convertedEquivalent = nil
                        input = text
                        rejected = false
                    }))
                        .accessibilityLabel(unit == .focalLength ? "35mm等效焦距，毫米" : "垂直视角，度")
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 68)
                    Button("应用取景", action: apply)
                        .disabled(!canApply)
                }
                if rejected || (!trimmed.isEmpty && requestedFocalLength(in: unit) == nil) {
                    Text("请输入当前画幅下等效焦距1至65535毫米范围内的值，或留空使用自动取景。")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            if photography.canUndoImportedCameraAdjustment {
                Button("撤回本次EXIF相机调整") {
                    changeImportedCamera(true)
                    syncInput()
                }
            } else if photography.canRedoImportedCameraAdjustment {
                Button("重做本次EXIF相机调整") {
                    changeImportedCamera(false)
                    syncInput()
                }
            }
        }
        .onChange(of: camera.equivalentFocalLengthMM, initial: true) { syncInput() }
        .onChange(of: photography.isStudio ? scene.viewCameraRevision : nil) { syncInput() }
        .onChange(of: unit) { previous, next in
            if trimmed.isEmpty { return }
            guard let equivalent = requestedFocalLength(in: previous) else {
                syncInput()
                return
            }
            convertedEquivalent = equivalent
            input = formattedInput(equivalent, unit: next)
            rejected = false
        }
    }

    private var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func requestedFocalLength(in unit: EntryUnit) -> Double? {
        if let convertedEquivalent { return convertedEquivalent }
        if trimmed == formattedInput(camera.equivalentFocalLengthMM, unit: unit) { return camera.equivalentFocalLengthMM }
        guard let value = Double(trimmed.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")) else { return nil }
        switch unit {
        case .focalLength: return WorkspaceCamera.isValidEquivalentFocalLength(value) ? value : nil
        case .verticalAngle:
            guard let aspect else { return nil }
            return WorkspaceCamera.equivalentFocalLengthMM(verticalFieldOfViewDegrees: value, aspectRatio: aspect)
        }
    }

    private var canApply: Bool {
        let current = camera.equivalentFocalLengthMM
        if trimmed.isEmpty { return current != nil }
        guard let value = requestedFocalLength(in: unit) else { return false }
        return value != current
    }

    private func number(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
    }

    private func formattedInput(_ equivalent: Double?, unit: EntryUnit) -> String {
        guard let equivalent else { return "" }
        if unit == .focalLength { return number(equivalent) }
        // The current photo may have an off-center projection rather than a symmetric field.
        if equivalent == camera.equivalentFocalLengthMM, let verticalAngle { return number(verticalAngle) }
        guard let aspect else { return "" }
        var proposed = camera
        proposed.equivalentFocalLengthMM = equivalent
        return number(proposed.verticalFieldOfViewDegrees(aspectRatio: aspect))
    }

    private func syncInput() {
        convertedEquivalent = nil
        input = formattedInput(camera.equivalentFocalLengthMM, unit: unit)
        rejected = false
    }

    private func apply() {
        guard canApply else { return }
        let value = requestedFocalLength(in: unit)
        guard scene.edit(WorkspaceCameraAction.fieldOfView.rawValue, {
            photography.setEquivalentFocalLengthMM(value)
        }) == true else {
            rejected = true
            return
        }
        syncInput()
    }
}
