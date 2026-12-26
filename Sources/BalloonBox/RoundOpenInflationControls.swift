import SwiftUI

/// Inspector rows for an inflatable OPEN balloon (BX-42, BX-43): where its gas heads, how fast, and what it holds now.
/// The target slider runs evenly in log gas between the approved endpoints D, P, Normal and MAX.
struct RoundOpenInflationControls: View {
    let state: SceneState
    let objectID: UUID
    let balloon: OpenBalloon

    private static let endpoints: [(RoundOpenSource.Endpoint, String)] = [
        (.deflated, "排空"), (.puffed, "松弛"), (.normal, "正常"), (.max, "最大"),
    ]
    private static let rates: [Double] = [0.1e-3, 0.2e-3, 0.5e-3, 1e-3, 2e-3, 5e-3]

    private var marks: [Double] { Self.endpoints.map { log(balloon.air(at: $0.0)) } }

    private func position(of air: Double) -> Double {
        let value = log(air), marks = marks
        guard value > marks[0] else { return 0 }
        for k in 1..<marks.count where value <= marks[k] {
            return Double(k - 1) + (value - marks[k - 1]) / (marks[k] - marks[k - 1])
        }
        return Double(marks.count - 1)
    }

    private func air(at position: Double) -> Double {
        let marks = marks
        let k = min(max(Int(position.rounded(.down)), 0), marks.count - 2)
        let t = min(max(position - Double(k), 0), 1)
        if t == 0 { return balloon.air(at: Self.endpoints[k].0) }
        if t == 1 { return balloon.air(at: Self.endpoints[k+1].0) }
        return exp(marks[k] + t * (marks[k + 1] - marks[k]))
    }

    func holdCurrentAir() {
        // Use the displayed frame at click time. The inspector deliberately
        // does not refresh its layout on every simulation step.
        guard let gas = state.workspaceObject(objectID)?.inflation, gas.air != gas.target else { return }
        state.edit("保持当前气量") { state.setInflationTarget(gas.air, for: objectID) }
    }

    private var holdButton: some View {
        Button("保持当前气量", action: holdCurrentAir)
            .controlSize(.small)
            .help("停止这只气球的充放气。场景物理和其他气球继续运行。")
    }

    var body: some View {
        // Re-evaluate the button at arrival without tracking the changing pose.
        let _ = state.inflationCompletionRevision
        let inflation = state.workspaceObjectIgnoringPose(objectID)?.inflation
        LabeledContent("几何", value: balloon.geometryDescription)
        LabeledContent("动力学", value: "Gent弹性膜与等温气体")
        if let inflation {
            let target = Binding(get: { position(of: inflation.target) }, set: { value in
                state.setInflationTarget(air(at: value), for: objectID)
            })
            let amount = Self.litres(inflation.target * balloon.volumeScale)
            VStack(alignment: .leading, spacing: 7) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text("目标气量").fixedSize()
                        Spacer(minLength: 0)
                        Text(amount).monospacedDigit().fixedSize()
                        holdButton.fixedSize().disabled(inflation.air == inflation.target)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("目标气量", value: amount)
                        holdButton.fixedSize().disabled(inflation.air == inflation.target)
                    }
                }
                WorkspaceHistorySlider(scene: state, value: target, range: 0...Double(Self.endpoints.count - 1),
                                       title: "目标气量", action: "调整充气量")
                    .labelsHidden()
                    .accessibilityLabel("目标气量")
                    .accessibilityValue(amount)
                    .help("拖动设置目标气量。运行时按下方速率充放气。暂停或退出物理时直接显示目标状态。")
                HStack(spacing: 4) {
                    ForEach(Self.endpoints, id: \.0) { endpoint, title in
                        Button {
                            state.edit("调整充气量") { state.setInflationTarget(balloon.air(at: endpoint), for: objectID) }
                        } label: {
                            Text(title).frame(maxWidth: .infinity)
                        }
                        .help("把目标气量设为\(title)状态（\(Self.litres(balloon.air(at: endpoint) * balloon.volumeScale))）。")
                    }
                }
                .controlSize(.small)
            }
            Picker("充放气速率", selection: Binding(
                get: { inflation.rate },
                set: { rate in state.edit("调整充放气速率") { state.setInflationRate(rate, for: objectID) } }
            )) {
                ForEach(Self.rates.contains(inflation.rate) ? Self.rates : (Self.rates + [inflation.rate]).sorted(), id: \.self) { rate in
                    Text(Self.litres(rate * balloon.volumeScale) + "/s").tag(rate)
                }
            }
            .help("按所选速率充气或放气，达到目标气量时停止。")
            RoundOpenInflationReadout(state: state, objectID: objectID, balloon: balloon)
        }
        Text(balloon.dents
             ? "气量按1个标准大气压折算。固定时只握住卷口，颈部和球身仍可伸展、弯倒。解除固定后，气球随重力和碰撞移动。道具压住膜面时仍可充放气。"
             : "气量按1个标准大气压折算。解除固定后，气球随重力和碰撞移动。道具与当前外壁刚性接触，充放气继续进行。")
            .foregroundStyle(.secondary)
    }

    static func litres(_ volume: Double) -> String {
        let litres = volume * 1000
        if litres > 0 && litres < 0.001 {
            let millilitres = litres * 1000
            let format = FloatingPointFormatStyle<Double>.number.precision(.significantDigits(2))
            return "\(millilitres.formatted(format)) mL"
        }
        return "\(number(litres, digits: litres < 1 ? 3 : 2)) L"
    }

    static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }
}

/// The live gas and pressure. Its numbers change on every running step, so each reads the moving pose itself
/// (`LiveReadoutText`) and the inspector neither re-evaluates nor re-lays out its form as the gas moves.
private struct RoundOpenInflationReadout: View {
    let state: SceneState
    let objectID: UUID
    let balloon: OpenBalloon

    private struct Row: Hashable {
        let objectID: UUID
        let balloon: ObjectIdentifier
        let name: String
    }

    var body: some View {
        let largestGas = balloon.air(at: .max) * balloon.volumeScale * 1.05
        let widestGas = largestGas >= 1 ? RoundOpenInflationControls.litres(largestGas) : "0.00888 mL"
        row("当前气量", widest: widestGas) { inflation in
            RoundOpenInflationControls.litres(inflation.air * balloon.volumeScale)
        }
        row("气体体积", widest: widestGas) { [balloon] inflation in
            balloon.gasReadout(air: inflation.air).map { RoundOpenInflationControls.litres($0.volume) } ?? "—"
        }
        .help("当前压力下气体所占的体积。腔内物体占用的空间已扣除。")
        if state.objectsIgnoringPose.contains(where: { $0.inflation == nil && $0.participatesInPhysics }) {
            row("腔内占用", widest: widestGas) { [balloon] inflation in
                guard let wall = balloon.dynamicsState, wall.air == inflation.air else { return "—" }
                return RoundOpenInflationControls.litres(wall.occupiedVolume)
            }
            .help("上一物理帧中，物体进入气球内部的部分所占的体积。")
        }
        row("相对气压", widest: "−88.88 kPa") { [balloon] inflation in
            balloon.gasReadout(air: inflation.air).map {
                "\(RoundOpenInflationControls.number($0.pressure / 1000, digits: 2)) kPa"
            } ?? "—"
        }
        row("状态", widest: "等待物理运行") { [self] in status($0) }
    }

    private func row(_ title: String, widest: String,
                     _ text: @escaping @MainActor (SceneObject.Inflation) -> String) -> some View {
        LabeledContent(title) {
            LiveReadoutText(identity: Row(objectID: objectID, balloon: ObjectIdentifier(balloon), name: title),
                            widest: widest) {
                [state, objectID] in
                guard let inflation = state.workspaceObject(objectID)?.inflation else { return "" }
                return text(inflation)
            }
        }
    }

    private func status(_ inflation: SceneObject.Inflation) -> String {
        if inflation.air == inflation.target { return "已达目标气量" }
        let live = !state.isPaused && (state.workspaceObjectIgnoringPose(objectID)?.participatesInPhysics ?? false)
        guard live else { return "等待物理运行" }
        return inflation.target > inflation.air ? "充气中" : "放气中"
    }
}
