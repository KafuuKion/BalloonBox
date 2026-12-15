import AppKit
import SwiftUI
import simd

/// The material menu entries for one object. Presets need a model with its own walls: an imported model, or an
/// open balloon's drawn outer and inner walls and bead.
@MainActor
enum PhotoMaterialChoice: Hashable {
    case none
    case preset(PhotoMembraneMaterial)
    case custom

    init(_ material: PhotoObjectMaterial?) {
        switch material {
        case nil, .preset(.original): self = .none
        case .preset(let preset): self = .preset(preset)
        case .custom: self = .custom
        }
    }

    static func available(for kind: SceneObject.Kind, isBalloon: Bool) -> [Self] {
        let previous: [Self] = switch kind {
        case .imported(let model):
            [.preset(.clear), .preset(.roundPink)] + (model.supportsRoundNormalH ? [.preset(.roundNormalH)] : [])
        case .roundOpen:
            [.preset(.clear), .preset(.roundPink)]
        default:
            []
        }
        return [.none] + (isBalloon ? PhotoMembraneMaterial.crystalColors.map(Self.preset) : []) + previous + [.custom]
    }

    static func available(for kind: SceneObject.Kind) -> [Self] {
        Self.available(for: kind, isBalloon: kind == .balloon || kind.roundOpenBalloon != nil)
    }

    func title(for kind: SceneObject.Kind) -> String {
        switch self {
        case .none:
            if case .imported = kind { return "原模型材质" }
            return "预览外观（不透明）"
        case .preset(let preset): return preset.title
        case .custom: return "自定义参数"
        }
    }

    static func supports(_ kind: SceneObject.Kind) -> Bool { kind != .vrm }

    /// Built-in objects are one closed surface: a balloon is a film, a prop starts as a solid. Imported models and
    /// open balloons have real walls: the latex between the outer and inner wall (and an open balloon's bead) is a
    /// closed solid, so light refracts at each wall and is absorbed along its actual path inside.
    static func singleSurface(_ kind: SceneObject.Kind) -> Bool {
        switch kind {
        case .imported, .roundOpen: false
        default: true
        }
    }

    /// The parameters a custom material starts from: the applied preset, or a kind-appropriate start.
    static func startingParameters(for kind: SceneObject.Kind, current: PhotoObjectMaterial?) -> PhotoMaterialParameters {
        let single = singleSurface(kind)
        switch current {
        case .custom(let parameters): return parameters
        case .preset(.roundPink): return PhotoMaterialStart.roundPink.parameters(singleSurface: single)
        case .preset(let preset) where preset.crystal != nil:
            return preset.crystal!.customParameters
        case nil, .preset(.original):
            switch kind {
            case .balloon: return PhotoMaterialStart.redLatex.parameters(singleSurface: true)
            case .sphere, .box: return PhotoMaterialStart.glass.parameters(singleSurface: true)
            // The same red as its preview, through its own walls: the tint lightens as they thin with the gas.
            case .roundOpen: return PhotoMaterialStart.redLatex.parameters(singleSurface: false)
            default: return PhotoMaterialStart.clear.parameters(singleSurface: false)
            }
        case .preset: return PhotoMaterialStart.clear.parameters(singleSurface: single)
        }
    }

    func material(for kind: SceneObject.Kind, current: PhotoObjectMaterial?, isBalloon: Bool = false) -> PhotoObjectMaterial? {
        switch self {
        case .none: isBalloon ? .preset(.original) : nil
        case .preset(let preset): .preset(preset)
        case .custom: .custom(Self.startingParameters(for: kind, current: current))
        }
    }
}

/// The material choice in a menu or form. Custom parameters are edited in the inspector.
struct PhotoMaterialMenuPicker: View {
    let scene: SceneState
    let photography: PhotoBackground
    let objectID: UUID
    let kind: SceneObject.Kind
    let isBalloon: Bool
    let usesCrystalDefault: Bool
    var title = "选中物体的摄影材质"

    var body: some View {
        let choices = PhotoMaterialChoice.available(for: kind, isBalloon: isBalloon)
        Picker(title, selection: Binding(
            get: {
                let choice = PhotoMaterialChoice(photography.resolvedMaterial(for: objectID, usesCrystalDefault: usesCrystalDefault))
                return choices.contains(choice) ? choice : .none
            },
            set: { choice in
                guard choices.contains(choice) else { return }
                let current = photography.resolvedMaterial(for: objectID, usesCrystalDefault: usesCrystalDefault)
                guard choice != PhotoMaterialChoice(current) else { return }
                let material = choice.material(for: kind, current: current, isBalloon: isBalloon)
                scene.edit("修改摄影材质") { photography.setPhotoMaterial(material, for: objectID) }
            }
        )) {
            ForEach(choices, id: \.self) { choice in
                Text(choice.title(for: kind)).tag(choice)
            }
        }
        .help(isBalloon ? "水晶乳胶可在场景和轻量预览中查看。透明膜、旧预设和自定义参数用于写实静帧。"
                        : "用于写实静帧。自定义参数在检查器的「材质」中编辑。")
    }
}

/// Inspector section for the selected object's photoreal material.
struct PhotoMaterialSection: View {
    let scene: SceneState
    let photography: PhotoBackground
    let objectID: UUID
    let kind: SceneObject.Kind
    let isBalloon: Bool
    let usesCrystalDefault: Bool

    var body: some View {
        let current = photography.resolvedMaterial(for: objectID, usesCrystalDefault: usesCrystalDefault)
        Section("材质") {
            PhotoMaterialMenuPicker(scene: scene, photography: photography, objectID: objectID, kind: kind, isBalloon: isBalloon,
                                    usesCrystalDefault: usesCrystalDefault, title: "外观")
            if case .custom(let parameters) = current {
                Text("自定义参数用于摄影的写实静帧。")
                    .foregroundStyle(.secondary)
                PhotoMaterialEditor(scene: scene, photography: photography, objectID: objectID, applied: parameters,
                                    singleSurface: PhotoMaterialChoice.singleSurface(kind))
                    .id(objectID)
            } else if case .preset(let preset) = current, preset.crystal != nil {
                Text("场景和轻量预览显示颜色与透明度。摄影的写实静帧会计算每层乳胶的透光和反射。")
                    .foregroundStyle(.secondary)
            } else if case .preset(let preset) = current, preset != .original {
                Text(photography.isPhotorealistic ? "只影响写实静帧。轻量预览保留原外观。"
                     : "只影响写实静帧。在「摄影」开启「写实静帧」后可查看。")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct PhotoMaterialEditor: View {
    let scene: SceneState
    let photography: PhotoBackground
    let objectID: UUID
    let applied: PhotoMaterialParameters
    let singleSurface: Bool
    @State private var draft: PhotoMaterialParameters
    @State private var thicknessText: String

    init(scene: SceneState, photography: PhotoBackground, objectID: UUID, applied: PhotoMaterialParameters, singleSurface: Bool) {
        self.scene = scene
        self.photography = photography
        self.objectID = objectID
        self.applied = applied
        self.singleSurface = singleSurface
        _draft = State(initialValue: applied)
        _thicknessText = State(initialValue: Self.format(applied.filmThicknessMM ?? PhotoMaterialParameters.defaultFilmMM))
    }

    private static func format(_ value: Double) -> String {
        value.formatted(.number.precision(.significantDigits(1...4)))
    }

    private var parsedThickness: Double? {
        let separator = Locale.current.decimalSeparator ?? "."
        return Double(thicknessText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: separator, with: "."))
            .flatMap { PhotoMaterialParameters.thicknessRangeMM.contains($0) ? $0 : nil }
    }

    private var candidate: PhotoMaterialParameters? {
        var result = draft
        if result.filmThicknessMM != nil {
            guard let thickness = parsedThickness else { return nil }
            result.filmThicknessMM = thickness
        }
        return result.clamped()
    }

    var body: some View {
        Menu("从预设开始") {
            ForEach(PhotoMaterialStart.allCases) { start in
                Button(start.title) {
                    draft = start.parameters(singleSurface: singleSurface)
                    thicknessText = Self.format(draft.filmThicknessMM ?? PhotoMaterialParameters.defaultFilmMM)
                }
            }
        }
        ColorPicker("表面颜色", selection: color(\.surfaceColor), supportsOpacity: false)
        slider("不透明度", value: $draft.opacity, in: 0...1)
            .help("未被镜面反射的光在每层膜表面散射的份额。0 为完全透明，1 只显示表面颜色。充放气气球按膜的真实壁厚：此值对应正常充气的壁厚，充得越大、膜越薄越透，放气后壁厚、几乎不透。")
        ColorPicker("吸收颜色（每毫米）", selection: color(\.absorptionColor), supportsOpacity: false)
            .help("白光在材质内走过 1 毫米后保留的颜色。")
        LabeledContent("吸收强度") {
            HStack {
                Slider(value: $draft.absorptionDensity, in: 0...10) { Text("吸收强度") }
                    .labelsHidden()
                    .accessibilityValue(draft.absorptionDensity.formatted(.number.precision(.significantDigits(1...3))))
                TextField("吸收强度", value: $draft.absorptionDensity, format: .number.precision(.significantDigits(1...3)))
                    .labelsHidden()
                    .frame(width: 56)
            }
        }
        .help("吸收颜色按每毫米计算。实心道具较厚时可输入 0.01 以下的小值，例如 0.002。")
        Picker("膜厚", selection: Binding(
            get: { draft.filmThicknessMM != nil },
            set: { film in draft.filmThicknessMM = film ? parsedThickness ?? PhotoMaterialParameters.defaultFilmMM : nil }
        )) {
            Text(singleSurface ? "实心（按闭合表面）" : "按模型内外壁").tag(false)
            Text("薄膜（指定厚度）").tag(true)
        }
        .help("薄膜在每次穿过表面时计算双面反射和膜内吸收，光线方向不变。按模型计算时，光在内外壁或实心体内折射。")
        if draft.filmThicknessMM != nil {
            LabeledContent("膜厚（毫米）") {
                TextField("膜厚（毫米）", text: $thicknessText)
                    .labelsHidden()
                    .frame(width: 80)
            }
        }
        slider("折射率", value: $draft.refractiveIndex, in: 1...2.5, digits: 3)
        slider("粗糙度", value: $draft.roughness, in: 0...1)
            .help("0 为镜面。粗糙度扩大灯光高光，并使场景反射变模糊。")
        HStack {
            Button("还原") {
                draft = applied
                thicknessText = Self.format(applied.filmThicknessMM ?? PhotoMaterialParameters.defaultFilmMM)
            }
            .disabled(draft == applied)
            Spacer()
            Button("应用") {
                guard let candidate else { return }
                scene.edit("调整摄影材质") { photography.setPhotoMaterial(.custom(candidate), for: objectID) }
            }
            .disabled(candidate == nil || candidate == applied)
        }
        .onChange(of: applied) { _, value in
            draft = value
            thicknessText = Self.format(value.filmThicknessMM ?? PhotoMaterialParameters.defaultFilmMM)
        }
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, digits: Int = 2) -> some View {
        let display = value.wrappedValue.formatted(.number.precision(.fractionLength(digits)))
        return LabeledContent(title) {
            HStack {
                Slider(value: value, in: range) { Text(title) }
                    .labelsHidden()
                    .accessibilityValue(display)
                Text(display)
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }

    private func color(_ key: WritableKeyPath<PhotoMaterialParameters, SIMD3<Double>>) -> Binding<Color> {
        Binding {
            let value = draft[keyPath: key]
            return Color(.sRGB, red: value.x, green: value.y, blue: value.z)
        } set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            draft[keyPath: key] = simd_clamp([Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent)],
                                             .zero, .one)
        }
    }
}
