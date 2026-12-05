import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct VRMPhotoControls: View {
    let scene: SceneState
    let stage: VRMPhotoStage
    let subject: VRMPhotoSubject
    let camera: WorkspaceCamera?
    let includesPlacement: Bool
    let showsPhotoCameraFollow: Bool
    private let documentRevision: UUID
    @State private var bone: String
    @State private var expression: String
    @State private var leftHandGesture: VRMHandPose.Gesture = .rest
    @State private var rightHandGesture: VRMHandPose.Gesture = .rest
    @State private var leftHandStrength = 1.0
    @State private var rightHandStrength = 1.0
    @State private var fileActionBusy = false
    @State private var savesSpringPlayback = false
    @State private var anchorError: String?
    @State private var localForceError: String?
    @State private var swingError: String?
    private static var presentingFilePanel = false
    private static let poseExtension = "bbpose"
    private static let poseType = UTType(exportedAs: "local.balloonbox.pose", conformingTo: .data)

    init(scene: SceneState, stage: VRMPhotoStage, subject: VRMPhotoSubject, camera: WorkspaceCamera? = nil,
         includesPlacement: Bool = true, showsPhotoCameraFollow: Bool = false) {
        self.scene = scene
        documentRevision = scene.openedDocumentRevision
        self.stage = stage
        self.subject = subject
        self.camera = camera
        self.includesPlacement = includesPlacement
        self.showsPhotoCameraFollow = showsPhotoCameraFollow
        _savesSpringPlayback = State(initialValue: stage.isSpringPaused(for: subject.id))
        let avatar = subject.avatar
        _bone = State(initialValue: avatar.bones.contains("head") ? "head" : (avatar.bones.first ?? ""))
        _expression = State(initialValue: avatar.expressions.contains("happy") ? "happy" : (avatar.expressions.first ?? ""))
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("人物", value: stage.subjectIgnoringPose(withID: subject.id)?.name ?? subject.name)
                LabeledContent("格式", value: "VRM \(subject.avatar.version.rawValue)")
                if let notice = stage.springError ?? subject.avatar.springNotice {
                    Text(notice).foregroundStyle(.secondary)
                }
                if stage.hasSpringPlayback(for: subject.id) {
                    Toggle("暂停此人物发束", isOn: Binding(
                        get: { stage.isSpringPaused(for: subject.id) },
                        set: { scene.setVRMSpringPaused($0, for: subject.id) }
                    ))
                }
            }
            if includesPlacement {
                Section("位置（米）") {
                    VRMPlacementFields(scene: scene, stage: stage, id: subject.id, documentRevision: documentRevision)
                }
            }
            motionControls
            if !subject.avatar.bones.isEmpty {
                Section("姿势") {
                    Picker("骨骼", selection: $bone) {
                        ForEach(subject.avatar.bones, id: \.self) { Text(Self.boneNames[$0] ?? $0).tag($0) }
                    }
                    LabeledContent("局部旋转（度）") { boneAngleFields() }
                    Button("清除手调骨骼姿势") {
                        scene.edit("清除手调骨骼姿势") { stage.clearManualBonePose(for: subject.id) }
                    }
                    .disabled(!isActiveSubject || stage.subjectIgnoringPose?.edit.angles.isEmpty != false)
                    .help("清除关节、手势和拖动肢体的手动调整，保留表情、视线、人物位置和当前动作时点。")
                }
            }
            if stage.supportsHandPose(.left, for: subject.id) || stage.supportsHandPose(.right, for: subject.id) {
                handPoseControls
            }
            if !subject.avatar.expressions.isEmpty {
                Section("表情") {
                    Picker("表情", selection: $expression) {
                        ForEach(subject.avatar.expressions, id: \.self) { Text(Self.expressionNames[$0] ?? $0).tag($0) }
                    }
                    let id = subject.id
                    let weight = Binding<Double>(
                        get: {
                            guard isCurrentDocument else { return Double(subject.edit.expressions[expression] ?? 0) }
                            return Double(stage.subjectIgnoringPose(withID: id)?.edit.expressions[expression] ?? 0)
                        },
                        set: { value in
                            guard isCurrentDocument, stage.subject?.id == id else { return }
                            stage.setExpression(expression, weight: Float(value))
                        }
                    )
                    HStack {
                        WorkspaceHistorySlider(scene: scene, value: weight, range: 0...1, title: "强度",
                                               action: "调整表情强度", holdsPhotographyPreview: true)
                            .accessibilityLabel("表情强度")
                            .accessibilityValue(weight.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                        Text(weight.wrappedValue, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                            .accessibilityHidden(true)
                    }
                    Button("清除手调表情") {
                        scene.edit("清除手调表情") { stage.clearManualExpressions(for: subject.id) }
                    }
                    .disabled(!isActiveSubject || stage.subjectIgnoringPose?.edit.expressions.isEmpty != false)
                    .help("将手动设置的表情恢复为原值，不改变骨骼姿势、视线目标和动作时点。")
                }
            }
            let hasManualPose = !subject.avatar.bones.isEmpty || !subject.avatar.expressions.isEmpty
            let hasSpringPlayback = stage.hasSpringPlayback(for: subject.id)
            if hasManualPose {
                VRMPoseLibraryControls(scene: scene, stage: stage, subjectID: subject.id, library: .local)
                    .disabled(fileActionBusy || !isActiveSubject)
            }
            if hasManualPose || hasSpringPlayback {
                Section("姿势文件") {
                    if hasSpringPlayback {
                        Toggle("保存姿势时包含发束状态", isOn: $savesSpringPlayback)
                    }
                    HStack {
                        Button("保存姿势…", systemImage: "square.and.arrow.down", action: { savePose() })
                        Button("应用姿势…", systemImage: "folder", action: applyPose)
                    }
                    .buttonStyle(.bordered)
                    .disabled(fileActionBusy || !isActiveSubject)
                }
            }
            if hasSpringPlayback {
                if stage.isSpringPaused(for: subject.id) { springPoseControls.disabled(scene.selection != subject.id) }
                localForceControls.disabled(scene.selection != subject.id)
            }
            if !stage.anchorsIgnoringTargets(for: subject.id).isEmpty {
                surfaceAnchorControls
            }
            if subject.avatar.supportsLookAt {
                Section("视线") {
                    Toggle("看向场景目标", isOn: Binding(
                        get: { stage.subjectIgnoringPose?.lookTarget != nil },
                        set: { enabled in
                            scene.edit("设置人物视线") {
                                if enabled, let subject = stage.subject {
                                    let localTarget = SIMD3<Float>(0, subject.avatar.size.y / 3, 2)
                                    stage.setLookTarget(subject.scenePoint(fromModelOffset: localTarget))
                                } else {
                                    stage.setLookTarget(nil)
                                }
                            }
                        }
                    ))
                    if showsPhotoCameraFollow {
                        Toggle("看向摄影镜头", isOn: Binding(
                            get: { isActiveSubject && (stage.subjectIgnoringPose?.followsPhotoCamera ?? false) },
                            set: { enabled in
                                scene.edit("设置摄影镜头视线") { stage.setPhotoCameraFollow(enabled, for: subject.id) }
                            }
                        ))
                    }
                    if let camera {
                        Button("看向相机", systemImage: "camera") { scene.edit("人物看向相机") { stage.setLookTarget(camera.eye) } }
                    }
                    if stage.subjectIgnoringPose?.lookTarget != nil {
                        LabeledContent("目标位置（米）") {
                            HStack {
                                ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
                                    Text(name).foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                    lookTargetField(axis: axis, label: "目标位置（米） \(name)")
                                }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 360)
    }

    private var springPoseControls: some View {
        Section("暂停摆姿") {
            if let pick = scene.vrmSpringPosePick, pick.actor == subject.id {
                Text("拖动视口中的末端控点，或在这里调节角度。").foregroundStyle(.secondary)
                springSwingControl(pick: pick, axis: 0, title: "偏转（度）", range: -180...180)
                springSwingControl(pick: pick, axis: 1, title: "俯仰（度）", range: -90...90)
                if let swingError { Text(swingError).foregroundStyle(.secondary) }
                Button("取消选点") { scene.vrmSpringPosePick = nil }
                Text("保存时勾选「包含发束状态」可保留本次摆姿。").foregroundStyle(.secondary)
            } else {
                Text("在视口右键点选发束或配饰，选择「微调此处姿势」。").foregroundStyle(.secondary)
            }
        }
    }

    private func springSwingControl(pick: SceneState.VRMSpringPosePick, axis: Int, title: LocalizedStringKey,
                                    range: ClosedRange<Double>) -> some View {
        let value = Binding<Double>(get: {
            Double(stage.springSwingAngles(for: pick.node, actor: pick.actor)?[axis] ?? 0)
        }, set: { degrees in
            guard scene.vrmSpringPosePick == pick,
                  var angles = stage.springSwingAngles(for: pick.node, actor: pick.actor) else { return }
            angles[axis] = Float(degrees)
            do {
                try stage.setSpringSwing(angles, for: pick.node, actor: pick.actor)
                savesSpringPlayback = true
                swingError = nil
            } catch {
                swingError = error.localizedDescription
            }
        })
        return LabeledContent(title) {
            HStack {
                WorkspaceHistorySlider(scene: scene, value: value, range: range, title: title,
                                       action: "微调人物弹簧骨姿势", holdsPhotographyPreview: true)
                    .accessibilityValue(value.wrappedValue.formatted(.number.precision(.fractionLength(1))) + "°")
                Text(value.wrappedValue, format: .number.precision(.fractionLength(1))).monospacedDigit()
                    .accessibilityHidden(true)
            }
        }.id(pick.node)
    }

    private var localForceControls: some View {
        let id = subject.id
        // Dragging the arrow's end changes the draft's direction on every event. This form observes the rest of the
        // force; the direction fields read the live direction themselves, so the drag re-evaluates only them.
        let shown = scene.shownVRMSpringForceIgnoringDirection(for: id)
        let hasDraft = shown != nil && scene.vrmForceDraftIgnoringChanges?.actor == id
        return Section("弹簧骨局部施力") {
            if let force = shown {
                LabeledContent("方向（人物坐标）") {
                    HStack {
                        ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
                            Text(name).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            localForceField(axis: axis, label: "方向（人物坐标） \(name)")
                        }
                    }
                }
                HStack {
                    Text("力度（m/s²）")
                        .accessibilityHidden(true)
                    localForceField(axis: 3, label: "力度（m/s²）")
                }
                Toggle("启用施力", isOn: Binding(get: { scene.shownVRMSpringForceIgnoringDirection(for: id)?.isEnabled ?? false },
                                               set: { enabled in
                    Self.endTyping()
                    performLocalForceEdit { try scene.setVRMLocalSpringForceEnabled(enabled, for: id) }
                }))
                if hasDraft {
                    HStack {
                        Button(force.isEnabled ? "应用施力" : "保存停用设置") {
                            // A value still being typed is part of what the button applies, as in an inspector's
                            // Apply after editing a field without Return.
                            Self.endTyping()
                            performLocalForceEdit { try scene.applyVRMForceDraft(for: id) }
                        }
                        .disabled(!force.isValid)
                        Button("取消调整") {
                            // The typed value goes with the rest of the draft; the field does not bring it back later.
                            Self.endTyping()
                            guard isCurrentLocalForceOwner, scene.vrmForceDraft?.actor == id else { return }
                            scene.vrmForceDraft = nil
                        }
                    }
                } else {
                    Button("移除局部施力", role: .destructive) {
                        performLocalForceEdit {
                            try scene.editVRMLocalSpringForce(nil, for: id, action: "移除人物局部施力")
                        }
                    }
                }
                if stage.isSpringPaused(for: id) || !stage.penetratingAnchorIDs(for: id).isEmpty || scene.isPaused {
                    Text("弹簧骨暂停。启用的施力会在该人物恢复后生效。").foregroundStyle(.secondary)
                }
            }
            Text(shown == nil
                 ? "在视口右键点选支持的发束或配饰，再应用施力。"
                 : "拖动箭头末端调整方向。右键点选另一处可更改施力点。").foregroundStyle(.secondary)
            if let localForceError { Text(localForceError).foregroundStyle(.secondary) }
        }
    }

    private var isCurrentLocalForceOwner: Bool {
        isCurrentDocument && scene.selection == subject.id
    }

    private struct LocalForceFieldID: Hashable {
        let documentRevision: UUID
        let id: UUID
        /// 0–2 for the direction's axes, 3 for the magnitude.
        let axis: Int
    }

    /// One component of the local force draft, as the placement fields: the AppKit field commits as editing ends, so a
    /// value typed before a viewport click or a button reaches this person's draft while the person is still selected
    /// (BX-21). A SwiftUI field heard of the focus change only after the click had changed the selection, which also
    /// discards the draft by design.
    private func localForceField(axis: Int, label: String) -> some View {
        let id = subject.id
        return LiveCoordinateField(
            identity: LocalForceFieldID(documentRevision: documentRevision, id: id, axis: axis),
            accessibilityLabel: label,
            value: { [scene] in
                scene.shownVRMSpringForce(for: id).map { axis < 3 ? $0.directionInModel[axis] : $0.magnitude }
            }
        ) { value in
            guard isCurrentLocalForceOwner, value.isFinite, var updated = scene.shownVRMSpringForce(for: id) else { return }
            if axis < 3 { updated.directionInModel[axis] = value } else { updated.magnitude = value }
            scene.vrmForceDraft = .init(actor: id, force: updated)
        }
    }

    private struct LookTargetFieldID: Hashable {
        let documentRevision: UUID
        let id: UUID
        let axis: Int
    }

    /// One axis of this person's look target. As the placement fields, the AppKit field commits as editing ends, while
    /// this person is still the active one, so a value typed before a viewport click on another person reaches this
    /// person's gaze; a late SwiftUI commit wrote to whichever person the click had made active (BX-21).
    private func lookTargetField(axis: Int, label: String) -> some View {
        let id = subject.id
        return LiveCoordinateField(
            identity: LookTargetFieldID(documentRevision: documentRevision, id: id, axis: axis),
            accessibilityLabel: label,
            value: { [stage] in stage.subjectIgnoringPose(withID: id)?.lookTarget?[axis] }
        ) { [scene, stage, documentRevision] value in
            // `setLookTarget` writes to the active person, so the commit goes only to the person it was typed for.
            guard scene.openedDocumentRevision == documentRevision, stage.subjectIgnoringPose?.id == id,
                  value.isFinite, var point = stage.subject(withID: id)?.lookTarget, point[axis] != value else { return }
            point[axis] = value
            scene.edit("移动视线目标") { stage.setLookTarget(point) }
        }
    }

    /// Ends the key window's text editing, so a field commits what was typed before a button acts on its result.
    static func endTyping() {
        guard let window = NSApp.keyWindow, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else {
            return
        }
        window.makeFirstResponder(nil)
    }

    private func performLocalForceEdit(_ edit: () throws -> Void) {
        guard isCurrentLocalForceOwner else { return }
        do {
            try edit()
            localForceError = nil
        } catch {
            localForceError = error.localizedDescription
        }
    }

    private var surfaceAnchorControls: some View {
        // Which anchors there are. Their targets, which a marker drag in the viewport moves on every event, are
        // shown by `VRMAnchorTargetControls`, so the drag re-evaluates those rows and not this form.
        let anchors = stage.anchorsIgnoringTargets(for: subject.id)
        return Section("人物锚点") {
            ForEach(anchors, id: \.id) { anchor in
                let number = (anchors.firstIndex { $0.id == anchor.id } ?? 0) + 1
                DisclosureGroup {
                    VRMAnchorTargetControls(scene: scene, identity: [documentRevision, subject.id, anchor.id],
                                            number: number, fallback: anchor.targetInModel,
                                            target: { currentAnchor(anchor.id)?.targetInModel },
                                            set: { target, recording in
                        guard let current = currentAnchor(anchor.id) else { return }
                        setAnchor(current, target: target, recording: recording)
                    })
                    Button("移除锚点", role: .destructive) {
                        changeAnchors(stage.anchors(for: subject.id).filter { $0.id != anchor.id }, action: "移除人物锚点")
                    }
                    if stage.penetratingAnchorIDs(for: subject.id).contains(anchor.id) {
                        Label("锚点穿入人物碰撞体", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                } label: {
                    Toggle("启用锚点", isOn: Binding(
                        get: { currentAnchor(anchor.id)?.isEnabled ?? false },
                        set: { enabled in
                            guard let current = currentAnchor(anchor.id) else { return }
                            setAnchor(current, enabled: enabled)
                        }
                    ))
                    .help("在视口拖动锚点，或展开后调整坐标。")
                    .accessibilityLabel("启用锚点\(number)")
                }
            }
            Button("仅保存人物锚点…") { savePose(anchorsOnly: true) }
                .disabled(fileActionBusy || !isActiveSubject)
                .help("应用此文件时只替换同源人物的锚点。")
            if let anchorError { Text(anchorError).foregroundStyle(.secondary) }
        }
    }

    private var isCurrentDocument: Bool {
        scene.openedDocumentRevision == documentRevision
    }

    private func currentAnchor(_ id: UUID) -> VRMPhotoStage.SurfaceAnchor? {
        guard isCurrentDocument else { return nil }
        return stage.anchors(for: subject.id).first { $0.id == id }
    }

    private func setAnchor(_ anchor: VRMPhotoStage.SurfaceAnchor, target: SIMD3<Float>? = nil,
                           enabled: Bool? = nil, recording: Bool = true) {
        let updated = VRMPhotoStage.SurfaceAnchor(id: anchor.id, attachment: anchor.attachment,
            targetInModel: target ?? anchor.targetInModel, isEnabled: enabled ?? anchor.isEnabled)
        let anchors = stage.anchors(for: subject.id).map { $0.id == anchor.id ? updated : $0 }
        changeAnchors(anchors, action: enabled == nil ? "移动人物锚点" : (enabled == true ? "启用人物锚点" : "停用人物锚点"),
                      recording: recording)
    }

    private func changeAnchors(_ anchors: [VRMPhotoStage.SurfaceAnchor], action: String, recording: Bool = true) {
        guard isCurrentDocument else { return }
        do {
            if recording {
                try scene.editVRMAnchors(anchors, for: subject.id, action: action)
            } else {
                try stage.applySurfaceAnchors(stage.prepareSurfaceAnchors(anchors, for: subject.id))
            }
            anchorError = nil
        } catch {
            anchorError = error.localizedDescription
        }
    }

    private var motionControls: some View {
        let id = subject.id
        let isActive = isActiveSubject
        // The clip and its settings only. The time row observes the time, so playback re-evaluates that row alone.
        return Section("动作") {
            Button("导入VRM动作…", systemImage: "folder", action: importMotion)
            if isActive, let motion = stage.motionIgnoringTime(for: id) {
                LabeledContent("动作文件", value: motion.name)
                    .lineLimit(1)
                    .help(motion.name)
                VRMMotionTimeline(scene: scene, stage: stage, id: id)
                if motion.canPlay {
                    let playing = stage.isPlayingMotion(for: id)
                    LabeledContent("播放") {
                        HStack {
                            Button(playing ? "暂停" : "播放", systemImage: playing ? "pause.fill" : "play.fill") {
                                guard isCurrentDocument else { return }
                                stage.setMotionPlaying(!playing, for: id)
                            }
                            .help(playing ? "停在当前画面，照片使用这一帧。" : "按显示刷新播放，物理暂停时也播放。")
                            Picker("速度", selection: Binding(
                                get: { stage.motionIgnoringTime(for: id)?.speed ?? motion.speed },
                                set: { speed in
                                    guard isCurrentDocument else { return }
                                    scene.setVRMMotionSpeed(speed, for: id)
                                }
                            )) {
                                ForEach(Self.speedOptions(including: motion.speed), id: \.self) { speed in
                                    Text("\(speed, format: .number.precision(.fractionLength(0...2)))×").tag(speed)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .help("播放速度")
                        }
                    }
                    Toggle("循环播放", isOn: Binding(
                        get: { stage.motionIgnoringTime(for: id)?.loops ?? motion.loops },
                        set: { loops in
                            guard isCurrentDocument else { return }
                            scene.setVRMMotionLoops(loops, for: id)
                        }
                    ))
                }
                Button("清除动作") { scene.edit("清除人物动作") { stage.clearMotion(for: id) } }
            } else if isActive, let missing = stage.unavailableDocumentMotion {
                LabeledContent("动作文件不可用", value: missing.resource.filename)
                    .lineLimit(1)
                    .help(missing.resource.filename)
                Button("重新关联动作…", action: relinkMotion)
                Button("清除动作") { scene.edit("清除人物动作") { stage.clearMotion(for: id) } }
            }
        }
        .disabled(fileActionBusy || !isActive)
    }

    private static func speedOptions(including current: Double) -> [Double] {
        VRMPhotoStage.Motion.speeds.contains(current) ? VRMPhotoStage.Motion.speeds
            : (VRMPhotoStage.Motion.speeds + [current]).sorted()
    }

    /// Observes structure only: the character's identity and edits, not its placement or pose.
    private var isActiveSubject: Bool { stage.subjectIgnoringPose?.id == subject.id }

    private var handPoseControls: some View {
        let id = subject.id
        return Section("手势") {
            if stage.supportsHandPose(.left, for: id) {
                handPoseControls(side: .left, gesture: $leftHandGesture, strength: $leftHandStrength, id: id)
            }
            if stage.supportsHandPose(.right, for: id) {
                handPoseControls(side: .right, gesture: $rightHandGesture, strength: $rightHandStrength, id: id)
            }
        }
    }

    private func handPoseControls(side: VRMHandPose.Side, gesture: Binding<VRMHandPose.Gesture>,
                                  strength: Binding<Double>, id: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(side.label, selection: gesture) {
                ForEach(VRMHandPose.Gesture.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            HStack {
                Slider(value: strength, in: 0...1) { Text("力度") }
                    .accessibilityLabel("\(side.label)力度")
                    .accessibilityValue(strength.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                Text(strength.wrappedValue, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(minWidth: 38, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            Button("应用\(side.label)手势") {
                scene.edit("应用\(side.label)手势") {
                    stage.applyHandPose(gesture.wrappedValue, side: side, strength: Float(strength.wrappedValue), for: id)
                }
            }
            .buttonStyle(.bordered)
            .disabled(stage.subjectIgnoringPose?.id != id)
        }
    }

    private func importMotion() {
        let id = subject.id
        performFileAction(failureTitle: "无法导入VRM动作") { window in
            let panel = Self.openMotionPanel(title: "导入VRM动作", prompt: "导入")
            guard let url = await Self.selectedURL(from: panel, window: window) else { return }
            guard stage.subject?.id == id else { throw CancellationError() }
            try await scene.asyncEdit("导入人物动作") { try await stage.loadMotion(from: url, for: id) }
        }
    }

    private func relinkMotion() {
        let id = subject.id
        performFileAction(failureTitle: "无法重新关联VRM动作") { window in
            let panel = Self.openMotionPanel(title: "重新关联VRM动作", prompt: "重新关联")
            guard let url = await Self.selectedURL(from: panel, window: window) else { return }
            guard stage.subject?.id == id else { throw CancellationError() }
            try await scene.asyncEdit("重新关联人物动作") { try await stage.relinkMotion(from: url, for: id) }
        }
    }

    private static func openMotionPanel(title: String, prompt: String) -> NSOpenPanel {
        let type = UTType(filenameExtension: "vrma", conformingTo: .data) ?? .data
        return openPanel(title: title, prompt: prompt, types: [type])
    }

    private func savePose(anchorsOnly: Bool = false) {
        let id = subject.id
        performFileAction(failureTitle: "无法保存姿势") { window in
            guard let source = stage.subject(withID: id) else { throw VRMPosePreset.Failure.changedSubject }
            let preset = if anchorsOnly {
                try stage.makeAnchorOnlyPreset(for: id)
            } else {
                try stage.makePosePreset(for: id, includingSpringPlayback: savesSpringPlayback)
                    .recordingSource(modelFingerprint: source.avatar.modelFingerprint)
            }
            let panel = NSSavePanel()
            panel.title = anchorsOnly ? "仅保存人物锚点" : "保存姿势"
            panel.allowedContentTypes = [Self.poseType]
            panel.nameFieldStringValue = (anchorsOnly ? "人物锚点." : "姿势.") + Self.poseExtension
            panel.allowsOtherFileTypes = false
            panel.isExtensionHidden = false
            panel.canCreateDirectories = true
            guard let url = await Self.selectedURL(from: panel, window: window) else { return }
            try preset.write(to: url)
        }
    }

    private func applyPose() {
        let id = subject.id
        performFileAction(failureTitle: "无法应用姿势") { window in
            let panel = Self.openPanel(title: "应用姿势", prompt: "应用", types: [Self.poseType, .json])
            guard let url = await Self.selectedURL(from: panel, window: window) else { return }
            guard stage.subject?.id == id else { throw CancellationError() }
            let preset = try VRMPosePreset.read(from: url)
            try scene.applyVRMPosePreset(preset, to: id)
        }
    }

    private func performFileAction(failureTitle: String, action: @escaping @MainActor (NSWindow?) async throws -> Void) {
        guard !Self.presentingFilePanel else { return }
        Self.presentingFilePanel = true
        fileActionBusy = true
        let window = NSApp?.mainWindow ?? NSApp?.keyWindow
        Task { @MainActor in
            defer {
                Self.presentingFilePanel = false
                fileActionBusy = false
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

    private static func openPanel(title: String, prompt: String, types: [UTType]) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.allowedContentTypes = types
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel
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

    private struct BoneAngleFieldID: Hashable {
        let documentRevision: UUID
        let id: UUID
        let bone: String
        let axis: Int
    }

    /// The chosen bone's hand-set rotation, degrees, each axis read as 「局部旋转（度） X」. As the placement fields, the
    /// AppKit field commits once, as editing ends, to the bone and person it was typed for (BX-21). The SwiftUI number
    /// field wrote its binding on every keystroke: typing −30 posed the bone at −3 first and left two history rows, so
    /// ⌘Z went back to −3 instead of the angle before.
    private func boneAngleFields() -> some View {
        let id = subject.id, bone = bone
        return HStack {
            ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
                Text(name).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                LiveCoordinateField(
                    identity: BoneAngleFieldID(documentRevision: documentRevision, id: id, bone: bone, axis: axis),
                    accessibilityLabel: "局部旋转（度） \(name)",
                    value: { [stage] in stage.subjectIgnoringPose(withID: id).map { ($0.edit.angles[bone] ?? .zero)[axis] } }
                ) { [scene, stage, documentRevision] value in
                    // `setAngle` writes to the active person, so the commit goes only to the person it was typed for.
                    guard scene.openedDocumentRevision == documentRevision, stage.subjectIgnoringPose?.id == id,
                          value.isFinite, (stage.subject(withID: id)?.edit.angles[bone] ?? .zero)[axis] != value else { return }
                    scene.edit("调整骨骼姿势") { stage.setAngle(value, axis: axis, bone: bone) }
                }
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

/// The motion's time slider and readout. It observes the time, which a playing motion changes every
/// displayed frame, so only these rows follow playback. A held slider pauses playback until release.
private struct VRMMotionTimeline: View {
    let scene: SceneState
    let stage: VRMPhotoStage
    let id: UUID

    var body: some View {
        if let motion = stage.motion(for: id) {
            if motion.canPlay {
                WorkspaceHistorySlider(scene: scene, value: Binding(
                    get: { stage.motion(for: id)?.time ?? motion.time },
                    set: { stage.setMotionTime($0, for: id) }
                ), range: 0...motion.duration, title: "时点（秒）", action: "调整动作时点", holdsPhotographyPreview: true,
                   onEditingChanged: { stage.holdMotionPlayback($0, for: id) })
                .accessibilityValue("\(motion.time.formatted(.number.precision(.fractionLength(0...2))))秒，共\(motion.duration.formatted(.number.precision(.fractionLength(0...2))))秒")
            }
            Text("\(motion.time, format: .number.precision(.fractionLength(3))) / \(motion.duration, format: .number.precision(.fractionLength(0...3)))秒")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

/// One anchor's target as sliders and fields that read the live target themselves, as `VRMPlacementFields` reads the
/// position: a marker drag in the viewport re-evaluates these rows, not the person's whole form.
private struct VRMAnchorTargetControls: View {
    let scene: SceneState
    /// The project, person and anchor the fields edit. A new identity discards a typed value.
    let identity: AnyHashable
    let number: Int
    /// Shown when the anchor is no longer current (another project opened).
    let fallback: SIMD3<Float>
    let target: @MainActor () -> SIMD3<Float>?
    let set: @MainActor (_ target: SIMD3<Float>, _ recording: Bool) -> Void

    var body: some View {
        let shown = target() ?? fallback
        ForEach(0..<3) { axis in
            let name = ["X", "Y", "Z"][axis]
            let extent = max(1, ceil(Double(abs(shown[axis]))))
            WorkspaceHistorySlider(scene: scene, value: Binding(
                get: { Double((target() ?? fallback)[axis]) },
                set: { value in
                    guard var edited = target() else { return }
                    edited[axis] = Float(value)
                    set(edited, false)
                }
            ), range: -extent...extent, title: LocalizedStringKey(name), action: "移动人物锚点",
               holdsPhotographyPreview: true)
            .accessibilityLabel("锚点\(number)目标 \(name)")
        }
        HStack {
            ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
                Text(name).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                // As the placement fields: the AppKit field commits as editing ends, so a value typed before a
                // viewport click selects someone else still moves this person's anchor (BX-21). `set` names the person
                // and anchor, so the commit does not depend on the selection.
                LiveCoordinateField(identity: FieldID(owner: identity, axis: axis),
                                    accessibilityLabel: "锚点\(number)目标 \(name)",
                                    value: { [target, fallback] in (target() ?? fallback)[axis] }) { [target, set] value in
                    guard value.isFinite, var edited = target(), edited[axis] != value else { return }
                    edited[axis] = value
                    set(edited, true)
                }
            }
        }
    }

    private struct FieldID: Hashable {
        let owner: AnyHashable
        let axis: Int
    }
}


/// Placement fields that read the live position themselves, as the inspector's coordinate fields do:
/// a drag or a playing motion updates the digits without re-evaluating the surrounding controls.
private struct VRMPlacementFields: View {
    let scene: SceneState
    let stage: VRMPhotoStage
    let id: UUID
    let documentRevision: UUID

    private struct FieldID: Hashable {
        let documentRevision: UUID
        let id: UUID
        let axis: Int
    }

    var body: some View {
        HStack {
            ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
                Text(name).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                LiveCoordinateField(identity: FieldID(documentRevision: documentRevision, id: id, axis: axis),
                                    accessibilityLabel: "位置 \(name)（米）",
                                    value: { [stage, id] in stage.subject(withID: id)?.position[axis] }) { value in
                    guard isCurrent else { return }
                    scene.edit("移动人物") { stage.setPosition(value, axis: axis) }
                }
            }
        }
        LabeledContent("朝向（度）") {
            LiveCoordinateField(identity: FieldID(documentRevision: documentRevision, id: id, axis: 3),
                                accessibilityLabel: "朝向（度）",
                                value: { [stage, id] in stage.subject(withID: id)?.heading }) { value in
                guard isCurrent else { return }
                scene.edit("旋转人物") { stage.setHeading(value) }
            }
        }
    }

    private var isCurrent: Bool {
        scene.openedDocumentRevision == documentRevision && stage.subjectIgnoringPose?.id == id
    }
}
