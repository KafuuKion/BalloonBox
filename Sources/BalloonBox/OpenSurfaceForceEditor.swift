import SwiftUI
import simd

struct OpenSurfaceForceEditor: View {
    let scene: SceneState
    let objectID: UUID
    @Environment(\.locale) private var locale
    @State private var anchor: OpenBalloonSurfaceForce.Anchor?
    @State private var frame: ImportedSurfaceForce.AnchorFrame?
    @State private var x = "0"
    @State private var y = "-1"
    @State private var z = "0"
    @State private var magnitude = "0.05"
    @State private var area = "100"
    @State private var aspect = "1"
    @State private var angle = "0"
    @State private var shape = ImportedSurfaceForce.Footprint.Shape.ellipse
    @State private var pressure = false
    @State private var failed = false

    private var pending: SceneState.OpenSurfaceForcePick? {
        guard let pick = scene.pendingOpenSurfaceForcePick, pick.objectID == objectID else { return nil }
        return pick
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("右键点按气球表面，选择「在此选取局部施力点」。")
                .font(.caption).foregroundStyle(.secondary)
            if let frame {
                let point = frame.localPointMetres * 1000
                Text(String(format: "作用点：%.2f, %.2f, %.2f mm", point.x, point.y, point.z))
                    .font(.caption)
            }
            if anchor != nil {
                Picker("大小单位", selection: Binding(get: { pressure }, set: { value in
                    if pressure != value { pressure = value; magnitude = "" }
                })) {
                    Text("总力（N）").tag(false)
                    Text("峰值牵引（Pa）").tag(true)
                }
                numberField(pressure ? "峰值牵引（Pa）" : "总力（N）", text: $magnitude)
                numberField("方向 X（气球本地）", text: $x)
                numberField("方向 Y（气球本地）", text: $y)
                numberField("方向 Z（气球本地）", text: $z)
                if let frame { Button("沿表面朝内") { setDirection(frame.localInward) } }
                Picker("足迹形状", selection: $shape) {
                    Text("椭圆").tag(ImportedSurfaceForce.Footprint.Shape.ellipse)
                    Text("矩形").tag(ImportedSurfaceForce.Footprint.Shape.rectangle)
                }
                numberField("投影面积（mm²）", text: $area)
                numberField("长宽比（X:Y）", text: $aspect)
                numberField("足迹旋转（°）", text: $angle)
                HStack {
                    Button("应用施力") { apply() }.buttonStyle(.borderedProminent)
                    Button("取消改动") { reset() }
                    Button("清除施力") { commit(nil) }
                        .disabled(scene.openSurfaceForceControl(for: objectID) == nil)
                }
                Text(scene.isPaused ? "暂停时保留当前形变；继续物理后推进。" : "改动在「应用施力」后生效。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let object = scene.workspaceObject(objectID), let balloon = object.kind.roundOpenBalloon,
               let air = object.inflation?.air, !balloon.supportsSurfaceForce(at: air) {
                Text("低于松弛端点时暂不施力，充气达到松弛端点后恢复。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if failed { Text("请输入有效数值并重新选点。").font(.caption).foregroundStyle(.secondary) }
        }
        .onAppear { reload() }
        .onChange(of: pending) { _, pick in
            guard let pick else { return }
            usePick(pick)
        }
        .onChange(of: scene.importedSurfaceForceRevision) { _, _ in reload() }
    }

    private func numberField(_ label: String, text: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField(label, text: text).labelsHidden().multilineTextAlignment(.trailing).monospacedDigit()
        }
    }

    private func format(_ number: Double) -> String {
        number.formatted(FloatingPointFormatStyle<Double>(locale: locale).grouping(.never).precision(.significantDigits(1...17)))
    }

    private func parse(_ text: String) -> Double? {
        try? Double(text.trimmingCharacters(in: .whitespacesAndNewlines), format: .number.locale(locale), lenient: false)
    }

    private func setDirection(_ direction: SIMD3<Double>) {
        x = format(direction.x); y = format(direction.y); z = format(direction.z)
    }

    private func usePick(_ pick: SceneState.OpenSurfaceForcePick) {
        anchor = pick.anchor; frame = pick.frame
        setDirection(pick.frame.localInward)
        failed = false
    }

    private func resetDefaults() {
        anchor = nil; frame = nil
        setDirection(SIMD3(0, -1, 0))
        magnitude = format(0.05); area = format(100); aspect = format(1); angle = format(0)
        shape = .ellipse; pressure = false; failed = false
    }

    private func reset() {
        scene.clearOpenSurfaceForcePick(on: objectID)
        reload()
    }

    private func reload() {
        guard let force = scene.openSurfaceForceControl(for: objectID) else {
            resetDefaults()
            if let pending { usePick(pending) }
            return
        }
        anchor = force.anchor
        if let object = scene.workspaceObject(objectID), let balloon = object.kind.roundOpenBalloon, let air = object.inflation?.air {
            frame = balloon.surfaceForceFrame(for: force.anchor, air: air)
        }
        setDirection(force.localDirection)
        magnitude = format(force.load.value)
        if case .peakPascals = force.load { pressure = true } else { pressure = false }
        shape = force.footprint.shape; area = format(force.footprint.projectedSquareMetres * 1_000_000)
        aspect = format(force.footprint.aspectRatio); angle = format(force.footprint.azimuthRadians * 180 / .pi)
        if let pending { usePick(pending) }
        failed = false
    }

    private func apply() {
        guard let anchor, let x = parse(x), let y = parse(y), let z = parse(z),
              let n = parse(magnitude), let a = parse(area), let ratio = parse(aspect), let degrees = parse(angle) else { failed = true; return }
        let footprint = ImportedSurfaceForce.Footprint(shape: shape, projectedSquareMetres: a / 1_000_000,
                                                       aspectRatio: ratio, azimuthRadians: degrees * .pi / 180)
        let force = OpenBalloonSurfaceForce(anchor: anchor, footprint: footprint, localDirection: SIMD3(x, y, z),
                                            load: pressure ? .peakPascals(n) : .totalNewtons(n))
        commit(force)
    }

    private func commit(_ force: OpenBalloonSurfaceForce?) {
        failed = scene.selection != objectID || scene.sceneHistory?.editOpenSurfaceForce(force, on: objectID) != true
        if !failed { reset() }
    }
}
