import SwiftUI

struct PhotoLensControls: View {
    enum Context {
        case studio
        case flatPhoto
        case unalignedRelativePhoto
        case alignedRelativePhoto
        case registeredPhoto

        var usesRelativeFocus: Bool { self == .unalignedRelativePhoto || self == .alignedRelativePhoto }
    }

    private enum NumberField: CaseIterable {
        case aperture, focalLength, sensorWidth, sensorHeight, focus, nearClear, farClear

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

    let settings: CameraLensSettings
    let context: Context
    let apply: (CameraLensSettings) -> Void
    @State private var draft: CameraLensSettings
    @State private var numbers: [NumberField: String]
    @State private var showsMetricFocus = false
    @State private var showsOptics = false
    @State private var showsBokeh = false

    init(settings: CameraLensSettings, context: Context, apply: @escaping (CameraLensSettings) -> Void) {
        self.settings = settings
        self.context = context
        self.apply = apply
        _draft = State(initialValue: settings)
        _numbers = State(initialValue: NumberField.strings(for: settings))
    }

    var body: some View {
        let candidate = validatedSettings
        VStack(alignment: .leading, spacing: 12) {
            Toggle("启用景深", isOn: $draft.isEnabled)
                .font(.headline)

            if draft.isEnabled {
                ViewThatFits(in: .vertical) {
                    editor
                    ScrollView { editor }
                        .defaultScrollAnchor(.top)
                }
                .frame(maxHeight: 440)
                if candidate == nil {
                    Text("请核对镜头数值。米制对焦距离须至少为焦距的1.01倍，清晰范围扩展可为0。")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Divider()
            HStack {
                Button("恢复默认值") {
                    var defaults = CameraLensSettings()
                    defaults.isEnabled = draft.isEnabled
                    replaceDraft(with: defaults)
                }
                .disabled(!draft.isEnabled)
                Spacer()
                Button("应用") {
                    guard let candidate else { return }
                    apply(candidate)
                    replaceDraft(with: candidate)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(candidate == nil || candidate == settings)
            }
        }
        .padding(16)
        .frame(width: 380)
        .onChange(of: settings) { replaceDraft(with: settings) }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            numberField(.aperture)
                .help("光圈值越小，焦外虚化越明显。")

            VStack(alignment: .leading, spacing: 6) {
                Text("对焦与焦内范围").font(.headline)
                if context.usesRelativeFocus {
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

            DisclosureGroup("焦距与传感器", isExpanded: $showsOptics) {
                VStack(alignment: .leading, spacing: 6) {
                    numberField(.focalLength)
                    numberField(.sensorWidth)
                    numberField(.sensorHeight)
                    if context != .studio {
                        Text("照片沿用原构图。景深处理以原图已有细节为基础。")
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
            slider("焦外高光增益", value: $draft.highlightBoost)
            slider("柔边", value: $draft.softness)
                .help("柔化焦外光斑的边缘。")
            slider("焦外二线性", value: $draft.rim)
                .help("增强焦外光斑的边缘，使虚化线条形成双边。")
            slider("口径蚀", value: $draft.catsEye)
                .help("让画面边缘的焦外光斑呈猫眼形。")
            slider("焦外旋转", value: rotationDegrees, range: -180...180, step: 1, degrees: true)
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
            Slider(value: value, in: range, step: step) { Text(title) }
                .accessibilityValue(Text(display))
            Text(display)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private var rotationDegrees: Binding<Double> {
        Binding(get: { draft.rotationRadians * 180 / .pi },
                set: { draft.rotationRadians = $0 * .pi / 180 })
    }

    private var validatedSettings: CameraLensSettings? {
        guard draft.isEnabled else {
            var disabled = settings
            disabled.isEnabled = false
            return disabled
        }
        var result = draft
        let decimalSeparator = Locale.current.decimalSeparator ?? "."
        for field in NumberField.allCases {
            if context == .alignedRelativePhoto, [.focus, .nearClear, .farClear].contains(field) { continue }
            guard let string = numbers[field],
                  let value = Double(string.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: decimalSeparator, with: ".")),
                  value.isFinite, value >= field.minimum else { return nil }
            result[keyPath: field.key] = value
        }
        if context != .alignedRelativePhoto {
            guard result.focusDistanceMeters >= result.focalLengthMM * 0.00101,
                  (result.focusDistanceMeters + result.farClearMeters).isFinite else { return nil }
        }
        return result.isValid ? result : nil
    }

    private func replaceDraft(with settings: CameraLensSettings) {
        draft = settings
        numbers = NumberField.strings(for: settings)
    }
}
