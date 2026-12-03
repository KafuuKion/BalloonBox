import SwiftUI

/// One inspector draft. Text and point picking never move the membrane;
/// only Apply or Clear writes the project's existing undoable force action.
struct ImportedSurfaceForceEditor: View {
    let scene: SceneState
    let objectID: UUID

    @Environment(\.locale) private var locale
    @State private var draft = Draft()
    @State private var actionFailed = false

    private var applied: ImportedSurfaceForce.Control? { scene.importedSurfaceForceControl(for: objectID) }
    private var pending: SceneState.SurfaceForcePick? {
        guard let pick = scene.pendingSurfaceForcePick, pick.objectID == objectID else { return nil }
        return pick
    }
    private var candidate: ImportedSurfaceForce.Control? { draft.control(locale: locale) }
    private var roundResponse: Bool { scene.usesRelativeImportedSurfaceForce(on: objectID) }

    var body: some View {
        // Keep one stable Form row around the draft as a viewport pick adds inputs.
        VStack(alignment: .leading, spacing: 8) {
            if let frame = draft.frame {
                LabeledContent(pending == nil ? "作用点" : "新作用点（未应用）") {
                    Text(pointSummary(frame))
                        .monospacedDigit()
                        .accessibilityLabel("本地 XYZ 坐标，毫米：\(pointSummary(frame))")
                }
            }
            Text(roundResponse ? "右键点按外膜体部，选择「在此选取局部施力点」。口卷边与内膜不选点；此开放外膜试验不求解外物接触。"
                          : "右键点按未受压的可见表面，选择「在此选取局部施力点」。作用区与压持区重叠时暂不施力。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if draft.anchor != nil {
                parameterFields
                actionButtons
                if candidate == nil {
                    Text("请输入有效数字。面积和长宽比须大于零，方向不能全为零，大小不能为负。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(scene.isPaused ? "暂停时保留当前形变；继续物理后才推进。" : "改动在「应用施力」后生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(roundResponse ? "位移参考描述持续作用稳定后的最大局部变化，不代表牛顿或压强。附近物体可能接触时暂不显示力响应。"
                              : "形变响应是原型，未按真实材质校准。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if actionFailed {
                Text("无法应用这次编辑。请在当前气球表面重新选点后再试。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: reload)
        .onChange(of: scene.importedSurfaceForceRevision) { _, _ in reload() }
        .onChange(of: pending) { _, pick in
            guard let pick else { return }
            if draft.anchor == nil {
                draft = Draft(pick: pick, roundResponse: roundResponse, scale: scene.surfaceAuthoringScale(on: objectID),
                              freePush: scene.freeBalloonDraftNewtons(on: objectID), locale: locale)
            } else {
                draft.anchor = pick.anchor
                draft.frame = pick.frame
            }
            actionFailed = false
        }
    }

    private var parameterFields: some View {
        Group {
            if roundResponse {
                if draft.units == .legacyRelative {
                    numberField("相对力度（旧版）", text: $draft.magnitude.text)
                    Button("改用稳态位移参考") { draft.useRoundPeak(locale: locale) }
                        .help("不换算旧力度；以可编辑的 2 mm 示例开始，应用后才改变作用。")
                } else {
                    numberField("稳态位移参考（mm）", text: $draft.magnitude.text)
                }
            } else {
                Picker("大小单位", selection: Binding(get: { draft.units }, set: { unit in
                    guard draft.units != unit else { return }
                    // Never reinterpret the same number as an edited amount in a different unit.
                    draft.magnitude = Number()
                    draft.units = unit
                })) {
                    Text("总力（N）").tag(Units.newtons)
                    Text("峰值牵引（Pa）").tag(Units.pascals)
                }
                .help("切换单位后请重新填写大小。")
                numberField(draft.units == .newtons ? "总力（N）" : "峰值牵引（Pa）", text: $draft.magnitude.text)
            }
            Picker("足迹形状", selection: $draft.shape) {
                Text("椭圆").tag(ImportedSurfaceForce.Footprint.Shape.ellipse)
                Text("矩形").tag(ImportedSurfaceForce.Footprint.Shape.rectangle)
            }
            numberField("投影面积（mm²）", text: $draft.area.text)
            numberField("长宽比（X:Y）", text: $draft.aspect.text)
            numberField("足迹旋转（°）", text: $draft.azimuth.text)
            LabeledContent("方向（气球本地）") {
                HStack(spacing: 5) {
                    axis("X", text: $draft.x.text)
                    axis("Y", text: $draft.y.text)
                    axis("Z", text: $draft.z.text)
                }
            }
            if let frame = draft.frame {
                Button("沿表面朝内") { draft.setDirection(frame.localInward, locale: locale) }
                    .help("只更新本地方向草稿，应用后才改变力。")
            }
        }
    }

    private var actionButtons: some View {
        Group {
            HStack {
                Button("应用施力", action: apply)
                    .buttonStyle(.borderedProminent)
                    .disabled(candidate == nil || candidate == applied)
                Button("取消改动", action: reset)
                    .disabled(pending == nil && candidate == applied)
            }
            if applied != nil {
                Button("清除施力", role: .destructive) { commit(nil) }
                    .help("删除持续力。暂停时保持当前膜形，继续物理后回弹。此操作可撤回。")
            }
        }
    }

    private func numberField(_ label: String, text: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField(label, text: text)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
        }
    }

    private func axis(_ name: String, text: Binding<String>) -> some View {
        TextField(name, text: text)
            .accessibilityLabel("施力方向 \(name)")
            .monospacedDigit()
            .frame(minWidth: 32)
    }

    private func pointSummary(_ frame: ImportedSurfaceForce.AnchorFrame) -> String {
        let point = frame.localPointMetres * 1_000
        let format = FloatingPointFormatStyle<Double>(locale: locale).precision(.fractionLength(0...2))
        return "\(point.x.formatted(format)), \(point.y.formatted(format)), \(point.z.formatted(format)) mm"
    }

    private func reload() {
        if let control = applied {
            draft = Draft(control: control,
                          frame: scene.importedSurfaceForceAnchorFrame(on: objectID, for: control.anchor), locale: locale)
            if let pending {
                draft.anchor = pending.anchor
                draft.frame = pending.frame
            }
        } else if let pending {
            draft = Draft(pick: pending, roundResponse: roundResponse, scale: scene.surfaceAuthoringScale(on: objectID),
                          freePush: scene.freeBalloonDraftNewtons(on: objectID), locale: locale)
        } else {
            draft = Draft()
        }
        actionFailed = false
    }

    private func reset() {
        scene.clearImportedSurfaceForcePick(on: objectID)
        reload()
    }

    private func apply() {
        guard let candidate else { return }
        commit(candidate)
    }

    private func commit(_ control: ImportedSurfaceForce.Control?) {
        guard scene.selection == objectID, scene.sceneHistory?.editImportedSurfaceForce(control, on: objectID) == true else {
            actionFailed = true
            return
        }
        reset()
    }

    private enum Units: Hashable { case newtons, pascals, legacyRelative, roundPeak }

    /// Display rounding of a stored value must never silently edit it when
    /// applying a change to another field. Convert only edited text.
    private struct Number {
        var text: String
        private let initialText: String
        private let original: Double?
        private let displayScale: Double

        init(_ value: Double? = nil, scale: Double = 1, locale: Locale = .current) {
            original = value
            displayScale = scale
            let format = FloatingPointFormatStyle<Double>(locale: locale).grouping(.never)
                .precision(.significantDigits(1...12))
            initialText = value.map { ($0 * scale).formatted(format) } ?? ""
            text = initialText
        }

        func value(locale: Locale) -> Double? {
            if text == initialText { return original }
            let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let displayed = try? Double(input, format: .number.locale(locale), lenient: false) else { return nil }
            let stored = displayed / displayScale
            return stored.isFinite ? stored : nil
        }
    }

    private struct Draft {
        var anchor: ImportedSurfaceForce.Anchor?
        var frame: ImportedSurfaceForce.AnchorFrame?
        var units: Units = .newtons
        var shape: ImportedSurfaceForce.Footprint.Shape = .ellipse
        var magnitude = Number()
        var area = Number()
        var aspect = Number()
        var azimuth = Number()
        var x = Number()
        var y = Number()
        var z = Number()

        init() {}

        private static let exampleRoundPeakMetres = 0.002

        /// `scale` is the balloon's surface scale in metres. Without it the draft keeps the
        /// first millimetre-scale prototype's 3 mm, 0.12 N example. `freePush` is a free balloon's
        /// gentle starting load; the deformation-sized one would throw it across the scene.
        init(pick: SceneState.SurfaceForcePick, roundResponse: Bool, scale: Double?, freePush: Double? = nil,
             locale: Locale) {
            anchor = pick.anchor
            frame = pick.frame
            // About a twelfth of the balloon, pushed in by roughly a third of that radius.
            let radius = scale.map { 0.08 * $0 } ?? 0.003
            let deformationSized: Double = scale.map { (165 * 0.08 * $0 * 100).rounded() / 100 } ?? 0.12
            let newtons = freePush ?? deformationSized
            let footprint: ImportedSurfaceForce.Footprint = roundResponse ? .roundPreview :
                .init(shape: .ellipse, projectedSquareMetres: .pi * radius * radius, aspectRatio: 1, azimuthRadians: 0)
            configure(footprint: footprint,
                      load: roundResponse ? .roundPeakMetres(Self.exampleRoundPeakMetres) : .totalNewtons(newtons),
                      direction: pick.frame.localInward, locale: locale)
        }

        init(control: ImportedSurfaceForce.Control, frame: ImportedSurfaceForce.AnchorFrame?, locale: Locale) {
            anchor = control.anchor
            self.frame = frame
            configure(footprint: control.footprint, load: control.load, direction: control.localDirection, locale: locale)
        }

        private mutating func configure(footprint: ImportedSurfaceForce.Footprint, load: ImportedSurfaceForce.Load,
                                        direction: SIMD3<Double>, locale: Locale) {
            switch load {
            case .totalNewtons: units = .newtons
            case .peakPascals: units = .pascals
            case .relativeDrive: units = .legacyRelative
            case .roundPeakMetres: units = .roundPeak
            }
            shape = footprint.shape
            magnitude = Number(load.value, scale: units == .roundPeak ? 1_000 : 1, locale: locale)
            area = Number(footprint.projectedSquareMetres, scale: 1_000_000, locale: locale)
            aspect = Number(footprint.aspectRatio, locale: locale)
            azimuth = Number(footprint.azimuthRadians, scale: 180 / .pi, locale: locale)
            setDirection(direction, locale: locale)
        }

        mutating func useRoundPeak(locale: Locale) {
            guard units == .legacyRelative else { return }
            units = .roundPeak
            magnitude = Number(Self.exampleRoundPeakMetres, scale: 1_000, locale: locale)
        }

        mutating func setDirection(_ direction: SIMD3<Double>, locale: Locale) {
            x = Number(direction.x, locale: locale)
            y = Number(direction.y, locale: locale)
            z = Number(direction.z, locale: locale)
        }

        func control(locale: Locale) -> ImportedSurfaceForce.Control? {
            guard let anchor, let strength = magnitude.value(locale: locale),
                  let squareMetres = area.value(locale: locale), let ratio = aspect.value(locale: locale),
                  let radians = azimuth.value(locale: locale),
                  let dx = x.value(locale: locale), let dy = y.value(locale: locale), let dz = z.value(locale: locale)
            else { return nil }
            let footprint = ImportedSurfaceForce.Footprint(shape: shape, projectedSquareMetres: squareMetres,
                                                           aspectRatio: ratio, azimuthRadians: radians)
            let load: ImportedSurfaceForce.Load = switch units {
            case .newtons: .totalNewtons(strength)
            case .pascals: .peakPascals(strength)
            case .legacyRelative: .relativeDrive(strength)
            case .roundPeak: .roundPeakMetres(strength)
            }
            let control = ImportedSurfaceForce.Control(anchor: anchor, footprint: footprint, localDirection: [dx, dy, dz], load: load)
            return control.isValid ? control : nil
        }
    }
}
