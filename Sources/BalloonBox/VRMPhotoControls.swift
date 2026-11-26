import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct VRMPhotoControls: View {
    let stage: VRMPhotoStage
    let subject: VRMPhotoSubject
    let camera: WorkspaceCamera?
    let includesPlacement: Bool
    @State private var bone: String
    @State private var expression: String
    @State private var poseFileBusy = false
    private static var presentingPoseFilePanel = false

    init(stage: VRMPhotoStage, subject: VRMPhotoSubject, camera: WorkspaceCamera? = nil, includesPlacement: Bool = true) {
        self.stage = stage
        self.subject = subject
        self.camera = camera
        self.includesPlacement = includesPlacement
        let avatar = subject.avatar
        _bone = State(initialValue: avatar.bones.contains("head") ? "head" : (avatar.bones.first ?? ""))
        _expression = State(initialValue: avatar.expressions.contains("happy") ? "happy" : (avatar.expressions.first ?? ""))
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("人物", value: subject.avatar.name)
                LabeledContent("格式", value: "VRM \(subject.avatar.version.rawValue)")
                if let notice = stage.springError ?? subject.avatar.springNotice {
                    Text(notice).foregroundStyle(.secondary)
                }
            }
            if includesPlacement {
                Section("位置（米）") {
                    axisFields(
                        value: { stage.subject?.position[$0] ?? 0 },
                        set: { stage.setPosition($1, axis: $0) }
                    )
                    TextField("朝向（度）", value: Binding<Float>(
                        get: { stage.subject?.heading ?? 0 }, set: { stage.setHeading($0) }
                    ), format: .number.precision(.fractionLength(0...2)))
                }
            }
            if !subject.avatar.bones.isEmpty {
                Section("姿势") {
                    Picker("骨骼", selection: $bone) {
                        ForEach(subject.avatar.bones, id: \.self) { Text(Self.boneNames[$0] ?? $0).tag($0) }
                    }
                    LabeledContent("局部旋转（度）") {
                        axisFields(
                            value: { (stage.subject?.edit.angles[bone] ?? .zero)[$0] },
                            set: { stage.setAngle($1, axis: $0, bone: bone) }
                        )
                    }
                }
            }
            if !subject.avatar.expressions.isEmpty {
                Section("表情") {
                    Picker("表情", selection: $expression) {
                        ForEach(subject.avatar.expressions, id: \.self) { Text(Self.expressionNames[$0] ?? $0).tag($0) }
                    }
                    let weight = Binding<Double>(
                        get: { Double(stage.subject?.edit.expressions[expression] ?? 0) },
                        set: { stage.setExpression(expression, weight: Float($0)) }
                    )
                    HStack {
                        Slider(value: weight, in: 0...1) { Text("强度") }
                        Text(weight.wrappedValue, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                    }
                }
            }
            if !subject.avatar.bones.isEmpty || !subject.avatar.expressions.isEmpty {
                Section("姿势文件") {
                    HStack {
                        Button("保存姿势…", systemImage: "square.and.arrow.down", action: savePose)
                        Button("应用姿势…", systemImage: "folder", action: applyPose)
                    }
                    .buttonStyle(.bordered)
                    .disabled(poseFileBusy || stage.subject?.id != subject.id)
                }
            }
            if subject.avatar.supportsLookAt {
                Section("视线") {
                    Toggle("看向场景目标", isOn: Binding(
                        get: { stage.subject?.lookTarget != nil },
                        set: { enabled in
                            if enabled, let subject = stage.subject {
                                let localTarget = SIMD3<Float>(0, subject.avatar.size.y / 3, 2)
                                stage.setLookTarget(subject.position + subject.orientation.act(localTarget))
                            } else {
                                stage.setLookTarget(nil)
                            }
                        }
                    ))
                    if let camera {
                        Button("看向相机", systemImage: "camera") { stage.setLookTarget(camera.eye) }
                    }
                    if stage.subject?.lookTarget != nil {
                        LabeledContent("目标位置（米）") {
                            axisFields(
                                value: { stage.subject?.lookTarget?[$0] ?? 0 },
                                set: { axis, coordinate in
                                    guard var point = stage.subject?.lookTarget else { return }
                                    point[axis] = coordinate
                                    stage.setLookTarget(point)
                                }
                            )
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 360)
    }

    private func savePose() {
        let id = subject.id
        performPoseFileAction(failureTitle: "无法保存姿势") { window in
            let preset = try stage.makePosePreset(for: id)
            let panel = NSSavePanel()
            panel.title = "保存姿势"
            panel.nameFieldStringValue = "姿势.balloonbox-pose.json"
            panel.allowedContentTypes = [.json]
            panel.allowsOtherFileTypes = false
            panel.isExtensionHidden = false
            panel.canCreateDirectories = true
            guard let url = await Self.selectedURL(from: panel, window: window) else { return }
            try preset.write(to: url)
        }
    }

    private func applyPose() {
        let id = subject.id
        performPoseFileAction(failureTitle: "无法应用姿势") { window in
            let panel = NSOpenPanel()
            panel.title = "应用姿势"
            panel.prompt = "应用"
            panel.allowedContentTypes = [.json]
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            guard let url = await Self.selectedURL(from: panel, window: window) else { return }
            try stage.applyPosePreset(VRMPosePreset.read(from: url), to: id)
        }
    }

    private func performPoseFileAction(failureTitle: String, action: @escaping @MainActor (NSWindow?) async throws -> Void) {
        guard !Self.presentingPoseFilePanel else { return }
        Self.presentingPoseFilePanel = true
        poseFileBusy = true
        let window = NSApp?.mainWindow ?? NSApp?.keyWindow
        Task { @MainActor in
            defer {
                Self.presentingPoseFilePanel = false
                poseFileBusy = false
            }
            do {
                try await action(window)
            } catch is CancellationError {
                return
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = failureTitle
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "好")
                if let window, window.isVisible {
                    _ = await alert.beginSheetModal(for: window)
                } else {
                    _ = alert.runModal()
                }
            }
        }
    }

    private static func selectedURL(from panel: NSSavePanel, window: NSWindow?) async -> URL? {
        let response: NSApplication.ModalResponse
        if let window, window.isVisible {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        return response == .OK ? panel.url : nil
    }

    private func axisFields(value: @escaping (Int) -> Float, set: @escaping (Int, Float) -> Void) -> some View {
        HStack {
            ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
                Text(name).foregroundStyle(.secondary)
                TextField(name, value: Binding(get: { value(axis) }, set: { set(axis, $0) }),
                          format: .number.precision(.fractionLength(0...2)))
                    .labelsHidden()
                    .accessibilityLabel(name)
                    .monospacedDigit()
            }
        }
    }

    private static let boneNames = [
        "hips": "髋部", "spine": "脊柱", "chest": "胸部", "upperChest": "上胸", "neck": "颈部", "head": "头部",
        "leftShoulder": "左肩", "leftUpperArm": "左上臂", "leftLowerArm": "左前臂", "leftHand": "左手",
        "rightShoulder": "右肩", "rightUpperArm": "右上臂", "rightLowerArm": "右前臂", "rightHand": "右手",
        "leftUpperLeg": "左大腿", "leftLowerLeg": "左小腿", "leftFoot": "左脚",
        "rightUpperLeg": "右大腿", "rightLowerLeg": "右小腿", "rightFoot": "右脚",
    ]

    private static let expressionNames = [
        "neutral": "中性", "happy": "开心", "joy": "开心", "sad": "难过", "sorrow": "难过",
        "angry": "生气", "relaxed": "放松", "fun": "放松", "surprised": "惊讶", "blink": "闭眼",
    ]
}
