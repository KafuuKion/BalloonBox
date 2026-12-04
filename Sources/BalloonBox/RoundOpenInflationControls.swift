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
        let value = log(max(air, 1e-12)), marks = marks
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
        return exp(marks[k] + t * (marks[k + 1] - marks[k]))
    }

    var body: some View {
        let inflation = state.workspaceObjectIgnoringPose(objectID)?.inflation
        LabeledContent("几何", value: balloon.geometryDescription)
        LabeledContent("动力学", value: "Gent膜＋等温气体（准静态）")
        if let inflation {
            let target = Binding(get: { position(of: inflation.target) }, set: { value in
                state.setInflationTarget(air(at: value), for: objectID)
            })
            WorkspaceHistorySlider(scene: state, value: target, range: 0...Double(Self.endpoints.count - 1),
                                   title: "目标气量", action: "调整充气量")
                .help("排空、松弛、正常、最大四个刻度是交接包中视觉已通过的四个状态，中间按气量对数均匀分布。运行物理时以下方速率充放气；暂停或退出物理时直接变为目标气量。")
            HStack {
                ForEach(Self.endpoints, id: \.0) { endpoint, title in
                    Button(title) {
                        state.edit("调整充气量") { state.setInflationTarget(balloon.air(at: endpoint), for: objectID) }
                    }
                    .help("把目标气量设为交接包的\(title)状态（\(Self.litres(balloon.air(at: endpoint)))）。")
                }
            }
            .controlSize(.small)
            Picker("充放气速率", selection: Binding(
                get: { inflation.rate },
                set: { rate in state.edit("调整充放气速率") { state.setInflationRate(rate, for: objectID) } }
            )) {
                ForEach(Self.rates.contains(inflation.rate) ? Self.rates : (Self.rates + [inflation.rate]).sorted(), id: \.self) { rate in
                    Text("\(Self.number(rate * 1000, digits: rate < 1e-3 ? 1 : 0)) L/s").tag(rate)
                }
            }
            .help("充气按此速率泵入空气；气嘴开放时，球内气压按孔口流量放气，不快于此速率。气球松弛后按此速率挤出余气。")
            RoundOpenInflationReadout(state: state, objectID: objectID, balloon: balloon)
        }
        Text(balloon.dents
             ? "气嘴固定，卷边不变形。道具压在膜上会把膜压凹，腔体变小、气压升高：固定道具压进膜里或挡在鼓起的膜前，自由道具的重量压在上面；再压下去膜会折叠或整只气球弯倒时（不模拟），或气量在松弛以下时，按刚性墙处理，固定道具挡住充放气。膜不与人物或其他气球碰撞，也不受重力下垂。孔口流量系数0.6、空气密度1.2 kg/m³为假设值。"
             : "气嘴固定。道具按膜的外壁刚性接触：自由道具被托住或推开，固定道具挡住充放气；膜不因接触凹陷，不与人物或其他气球碰撞，也不受重力下垂。孔口流量系数0.6、空气密度1.2 kg/m³为假设值。")
            .foregroundStyle(.secondary)
    }

    static func litres(_ air: Double) -> String { "\(number(air * 1000, digits: air < 1e-3 ? 3 : 2)) L" }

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
        row("当前气量（1个大气压）", widest: "88.888 L") { inflation, _ in RoundOpenInflationControls.litres(inflation.air) }
        row("内部容积", widest: "88.888 L") { _, pose in pose.map { RoundOpenInflationControls.litres($0.volume) } ?? "—" }
        row("相对气压", widest: "−88.88 kPa") { _, pose in
            pose.map { "\(RoundOpenInflationControls.number($0.pressure / 1000, digits: 2)) kPa" } ?? "—"
        }
        row("状态", widest: "被固定道具挡住") { [self] inflation, pose in status(inflation, pose: pose) }
            .help("被固定道具挡住时，移开道具、解除固定或把目标气量调回去即可继续。")
    }

    private func row(_ title: String, widest: String,
                     _ text: @escaping @MainActor (SceneObject.Inflation, OpenBalloon.Pose?) -> String) -> some View {
        LabeledContent(title) {
            LiveReadoutText(identity: Row(objectID: objectID, balloon: ObjectIdentifier(balloon), name: title),
                            widest: widest) {
                [state, objectID, balloon] in
                guard let inflation = state.workspaceObject(objectID)?.inflation else { return "" }
                return text(inflation, balloon.pose(air: inflation.air))
            }
        }
    }

    private func status(_ inflation: SceneObject.Inflation, pose: OpenBalloon.Pose?) -> String {
        guard pose != nil else { return "无法求解此气量" }
        if inflation.air == inflation.target { return pose?.pressure == 0 ? "松弛静止" : "稳定" }
        let live = !state.isPaused && (state.workspaceObjectIgnoringPose(objectID)?.participatesInPhysics ?? false)
        guard live else { return "等待物理运行" }
        if state.inflationStoppedIDs.contains(objectID) { return "被固定道具挡住" }
        return inflation.target > inflation.air ? "充气中" : "放气中"
    }
}
