import SwiftUI

/// Explicit modeling edit, intentionally separate from force and the run clock.
struct ImportedSurfaceSculptEditor: View {
    let scene: SceneState
    let objectID: UUID
    @Environment(\.locale) private var locale
    @State private var draft = Draft()
    @State private var actionFailed = false

    private var applied: ImportedSurfaceSculpt.Placement? { scene.importedSurfaceSculptPlacement(for: objectID) }
    private var pending: SceneState.SurfaceSculptPick? {
        guard let pick = scene.pendingSurfaceSculptPick, pick.objectID == objectID else { return nil }
        return pick
    }
    private var candidate: ImportedSurfaceSculpt.Placement? { draft.placement(locale: locale) }

    var body: some View {
        Section("直接局部塑形（试验）") {
            Text("在气球的可见表面右键选择「在此选取局部塑形点」。塑形不需要施力或开启局部试验膜。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let frame = draft.frame {
                LabeledContent(pending == nil ? "塑形点" : "新塑形点（未应用）", value: pointSummary(frame))
            }
            if draft.anchor != nil {
                inputs
                HStack {
                    Button("应用塑形") { if let candidate { commit(candidate) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(candidate == nil || candidate == applied)
                    Button("取消改动", action: reset)
                        .buttonStyle(.bordered)
                        .disabled(pending == nil && candidate == applied)
                }
                if applied != nil {
                    Button("还原塑形", role: .destructive) { commit(nil) }
                        .help("移除此物体的直接塑形，不改变持续施力设置。可撤回。")
                }
                if candidate == nil {
                    Text("请输入大于零的面积与非零位移。").font(.caption).foregroundStyle(.secondary)
                }
                Text("一次设置一个局部区域。应用后即刻改变形状，暂停也能编辑，不推进物理。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if actionFailed {
                Text("未应用塑形。请重新选点，并确保没有压具压住该表面。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: reload)
        .onChange(of: scene.importedSurfaceSculptRevision) { _, _ in reload() }
        .onChange(of: pending) { _, pick in
            guard let pick else { return }
            adopt(pick)
            actionFailed = false
        }
    }

    private var inputs: some View {
        Group {
            Picker("塑形区域", selection: $draft.shape) {
                Text("椭圆").tag(ImportedSurfaceForce.Footprint.Shape.ellipse)
                Text("矩形").tag(ImportedSurfaceForce.Footprint.Shape.rectangle)
            }
            LabeledContent("投影面积（mm²）") {
                TextField("投影面积（mm²）", text: $draft.area.text)
                    .labelsHidden().multilineTextAlignment(.trailing).monospacedDigit()
            }
            LabeledContent("本地位移（mm）") {
                HStack(spacing: 5) {
                    axis("X", $draft.x.text)
                    axis("Y", $draft.y.text)
                    axis("Z", $draft.z.text)
                }
            }
            if let frame = draft.frame {
                HStack {
                    Button("向内填 1 mm") { draft.setVector(0.001 * frame.localInward, locale: locale) }
                    Button("向外填 1 mm") { draft.setVector(-0.001 * frame.localInward, locale: locale) }
                }
                .buttonStyle(.bordered)
                .help("只填入所选表面法线方向的位移，不应用、不施力。")
            }
        }
    }

    private func axis(_ name: String, _ text: Binding<String>) -> some View {
        TextField(name, text: text)
            .accessibilityLabel("塑形位移 \(name)（毫米）")
            .monospacedDigit().frame(minWidth: 30)
    }

    private func pointSummary(_ frame: ImportedSurfaceForce.AnchorFrame) -> String {
        let p = frame.localPointMetres * 1_000
        let format = FloatingPointFormatStyle<Double>(locale: locale).precision(.fractionLength(0...2))
        return "\(p.x.formatted(format)), \(p.y.formatted(format)), \(p.z.formatted(format)) mm"
    }

    /// A balloon's surface scale, or nil for the millimetre-scale prototypes and their 3 mm, 1 mm example.
    private var scale: Double? { scene.surfaceAuthoringScale(on: objectID) }

    private func adopt(_ pick: SceneState.SurfaceSculptPick) {
        // A quarter of the default footprint radius, along the inward normal.
        let peak = scale.map { 0.25 * 0.08 * $0 } ?? 0.001
        if draft.anchor == nil { draft.setVector(peak * pick.frame.localInward, locale: locale) }
        draft.anchor = pick.anchor
        draft.frame = pick.frame
    }

    private func reload() {
        draft = Draft()
        if let applied {
            draft.anchor = applied.anchor
            draft.frame = scene.importedSurfaceSculptFrame(on: objectID, for: applied.anchor)
            draft.shape = applied.footprint.shape
            draft.aspect = applied.footprint.aspectRatio
            draft.azimuth = applied.footprint.azimuthRadians
            draft.area = Number(applied.footprint.projectedSquareMetres, scale: 1e6, locale: locale)
            draft.setVector(applied.localDisplacementMetres, locale: locale)
        } else {
            let radius = scale.map { 0.08 * $0 } ?? 0.003
            draft.area = Number(.pi * radius * radius, scale: 1e6, locale: locale)
        }
        if let pending { adopt(pending) }
        actionFailed = false
    }

    private func reset() {
        scene.clearImportedSurfaceSculptPick(on: objectID)
        reload()
    }

    private func commit(_ placement: ImportedSurfaceSculpt.Placement?) {
        guard scene.selection == objectID,
              scene.sceneHistory?.editImportedSurfaceSculpt(placement, on: objectID) == true else {
            actionFailed = true
            return
        }
        reset()
    }

    private struct Draft {
        var anchor: ImportedSurfaceForce.Anchor?
        var frame: ImportedSurfaceForce.AnchorFrame?
        var shape: ImportedSurfaceForce.Footprint.Shape = .ellipse
        // The simple editor leaves an existing footprint's aspect and azimuth unchanged.
        var aspect = 1.0
        var azimuth = 0.0
        var area = Number(0, scale: 1e6)
        var x = Number(0, scale: 1_000)
        var y = Number(0, scale: 1_000)
        var z = Number(0, scale: 1_000)

        mutating func setVector(_ vector: SIMD3<Double>, locale: Locale) {
            x = Number(vector.x, scale: 1_000, locale: locale)
            y = Number(vector.y, scale: 1_000, locale: locale)
            z = Number(vector.z, scale: 1_000, locale: locale)
        }

        func placement(locale: Locale) -> ImportedSurfaceSculpt.Placement? {
            guard let anchor, let metresSquared = area.value(locale: locale),
                  let dx = x.value(locale: locale), let dy = y.value(locale: locale), let dz = z.value(locale: locale)
            else { return nil }
            let footprint = ImportedSurfaceForce.Footprint(shape: shape, projectedSquareMetres: metresSquared,
                                                           aspectRatio: aspect, azimuthRadians: azimuth)
            let vector = SIMD3(dx, dy, dz)
            guard footprint.halfSpan != nil, vector != .zero else { return nil }
            return ImportedSurfaceSculpt.Placement(anchor: anchor, footprint: footprint, localDisplacementMetres: vector)
        }
    }

    private struct Number {
        var text: String
        let formatted: String
        let original: Double
        let scale: Double

        init(_ original: Double, scale: Double, locale: Locale = .current) {
            self.original = original
            self.scale = scale
            formatted = (original * scale).formatted(.number.locale(locale).grouping(.never).precision(.significantDigits(1...12)))
            text = formatted
        }

        func value(locale: Locale) -> Double? {
            if text == formatted { return original }
            guard let value = try? Double(text.trimmingCharacters(in: .whitespacesAndNewlines),
                                         format: .number.locale(locale), lenient: false) else { return nil }
            let stored = value / scale
            return stored.isFinite ? stored : nil
        }
    }
}
