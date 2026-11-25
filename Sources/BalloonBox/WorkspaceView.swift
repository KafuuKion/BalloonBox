import SwiftUI

struct BalloonWorkspaceView: View {
    @State private var state = SceneState()
    @State private var inspectorVisible = true

    var body: some View {
        @Bindable var state = state

        HSplitView {
            List(state.objects, selection: $state.selection) { object in
                Label(object.name, systemImage: object.kind.symbol)
                    .tag(object.id)
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top, spacing: 0) {
                Text("场景")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
            }
            .accessibilityLabel("场景对象")
            .frame(minWidth: 155, idealWidth: 180, maxWidth: 280)

            SceneViewport(state: state)
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .inspector(isPresented: $inspectorVisible) {
            ObjectInspector(state: state)
                .inspectorColumnWidth(min: 230, ideal: 274, max: 380)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Menu {
                    Button { state.add(.balloon) } label: {
                        Label("气球", systemImage: SceneObject.Kind.balloon.symbol)
                    }
                    Button { state.add(.sphere) } label: {
                        Label("球体", systemImage: SceneObject.Kind.sphere.symbol)
                    }
                    Button { state.add(.box) } label: {
                        Label("方块", systemImage: SceneObject.Kind.box.symbol)
                    }
                } label: {
                    Label("添加对象", systemImage: "plus")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    state.isPaused.toggle()
                } label: {
                    Label(
                        state.isPaused ? "继续物理" : "暂停物理",
                        systemImage: state.isPaused ? "play.fill" : "pause.fill"
                    )
                }
                .help(state.isPaused ? "继续场景物理" : "暂停场景物理，仍可布置对象")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    inspectorVisible.toggle()
                } label: {
                    Label("检查器", systemImage: "sidebar.right")
                }
                .help(inspectorVisible ? "隐藏检查器" : "显示检查器")
            }
        }
        .task {
            let clock = ContinuousClock()
            var lastFrame = clock.now
            while !Task.isCancelled {
                do {
                    try await clock.sleep(for: .milliseconds(16))
                } catch {
                    return
                }
                let frame = clock.now
                let elapsed = (frame - lastFrame).components
                let duration = Float(elapsed.seconds) + Float(elapsed.attoseconds) * 1e-18
                state.advance(by: min(duration, 0.05))
                lastFrame = frame
            }
        }
    }
}

private struct ObjectInspector: View {
    let state: SceneState

    var body: some View {
        if let object = state.objects.first(where: { $0.id == state.selection }) {
            Form {
                Section {
                    LabeledContent("对象", value: object.name)
                    if object.kind == .balloon {
                        LabeledContent("几何", value: SceneViewport.balloonGeometryName)
                        LabeledContent("材质", value: "预览材质")
                        LabeledContent("动力学", value: "几何代理")
                        Toggle("固定几何中心", isOn: Binding(
                            get: { state.objects.first(where: { $0.id == object.id })?.fixed ?? true },
                            set: { state.setFixed($0, for: object.id) }
                        ))
                        .help("解除固定后，此气球受重力和场景碰撞影响")
                    }
                }
                Section("位置（米）") {
                    coordinates(for: object, rotation: false)
                }
                Section("旋转（度）") {
                    coordinates(for: object, rotation: true)
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("未选择对象", systemImage: "cursorarrow.click")
        }
    }

    private func coordinates(for object: SceneObject, rotation: Bool) -> some View {
        ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
            TextField(name, value: Binding(
                get: {
                    let current = state.objects.first(where: { $0.id == object.id }) ?? object
                    return (rotation ? current.rotationDegrees : current.position)[axis]
                },
                set: { value in
                    guard let current = state.objects.first(where: { $0.id == object.id }) else { return }
                    if rotation {
                        var angles = current.rotationDegrees
                        angles[axis] = value
                        state.setRotation(angles, for: object.id)
                    } else {
                        var position = current.position
                        position[axis] = value
                        state.setPosition(position, for: object.id)
                    }
                }
            ), format: .number.precision(.fractionLength(0...3)))
            .monospacedDigit()
            .accessibilityLabel("\(rotation ? "旋转" : "位置") \(name)")
        }
    }
}

private extension SceneObject.Kind {
    var symbol: String {
        switch self {
        case .balloon: "balloon"
        case .sphere: "circle"
        case .box: "cube"
        }
    }
}
