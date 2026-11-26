import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceViewport: View {
    let scene: SceneState
    let photography: PhotoBackground
    let vrm: VRMPhotoStage

    var body: some View {
        ZStack {
            SceneViewport(state: scene)
                .opacity(photography.showsPreview ? 0 : 1)
                .allowsHitTesting(!photography.showsPreview)
                .accessibilityHidden(photography.showsPreview)
            if photography.showsPreview {
                PhotoPreviewView(scene: scene, photography: photography, vrm: vrm)
            }
        }
    }
}

private struct PhotoPreviewView: View {
    private struct Revision: Equatable {
        let background: UUID
        let avatar: UUID
        let membraneMembership: UUID
    }

    private struct RenderedFrame {
        let revision: Revision
        let frame: PhotoBackground.Frame
    }

    private struct ReceiverDraft {
        let photoID: UUID
        var first: SIMD2<Double>?
        var second: SIMD2<Double>?
        var heightText = ""
        var rejected = false

        var receiver: PhotoShadowReceiver? {
            let decimalSeparator = Locale.current.decimalSeparator ?? "."
            let value = heightText.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: decimalSeparator, with: ".")
            guard let first, let second, let height = Double(value), height.isFinite else { return nil }
            return PhotoShadowReceiver(first: first, second: second, height: height)
        }
    }

    let scene: SceneState
    let photography: PhotoBackground
    let vrm: VRMPhotoStage
    @State private var rendered: RenderedFrame?
    @State private var renderingError: String?
    @State private var exportError: String?
    @State private var referenceMetres: Double?
    @State private var rendering = false
    @State private var exporting = false
    @State private var showsVRMControls = false
    @State private var showsLightingControls = false
    @State private var receiverDraft: ReceiverDraft?

    private var canEditReceiver: Bool { photography.photo != nil && photography.isPhotorealistic }
    private var isEditingReceiver: Bool { canEditReceiver && receiverDraft?.photoID == photography.photoSourceRevision }

    private var renderRevision: Revision {
        Revision(background: photography.revision, avatar: vrm.revision,
                 membraneMembership: scene.membraneMembershipRevision)
    }

    var body: some View {
        if let photo = photography.previewPhoto {
            let revision = renderRevision
            let frame = rendered?.revision == revision ? rendered?.frame : nil
            VStack(spacing: 0) {
                photoFrame(isEditingReceiver ? photo.color : frame?.image ?? photo.color)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(photography.filename.isEmpty ? (scene.hasPhotographySet ? "3D布景" : "摄影棚") : photography.filename,
                              systemImage: photography.photo == nil ? "camera" : "photo")
                            .lineLimit(1)
                        Spacer()
                        if photography.photo != nil {
                            Text(photography.modeLabel)
                                .foregroundStyle(.secondary)
                        }
                        if photography.isPhotorealistic && photography.photo != nil {
                            Button("照片估光", systemImage: "lightbulb") { showsLightingControls.toggle() }
                                .popover(isPresented: $showsLightingControls) {
                                    if let lighting = photography.photoLighting {
                                        PhotoLightingControls(photography: photography, lighting: lighting)
                                            .id(photography.photoSourceRevision)
                                    } else {
                                        Text("照片中没有明显的主亮区。")
                                            .padding()
                                    }
                                }
                        }
                        if canEditReceiver {
                            Button("局部接收面", systemImage: "rectangle.dashed", action: beginReceiverEdit)
                                .disabled(isEditingReceiver)
                        }
                        if let subject = vrm.subject {
                            Button("人物设置", systemImage: "person.crop.square") { showsVRMControls.toggle() }
                                .popover(isPresented: $showsVRMControls) {
                                    VRMPhotoControls(stage: vrm, subject: subject).id(subject.id)
                                }
                        }
                        Button(photography.isPhotorealistic ? "重新渲染" : "更新预览",
                               systemImage: "arrow.clockwise", action: photography.refresh)
                    }
                    HStack {
                        if let frame {
                            Text("\(frame.image.width)×\(frame.image.height)")
                                .foregroundStyle(.secondary)
                        } else if rendering {
                            ProgressView("正在生成\(photography.renderMode.label)…")
                                .controlSize(.small)
                        }
                        Spacer()
                        if exporting {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel("正在保存PNG")
                        }
                        Button("保存\((frame?.mode ?? photography.renderMode).label)PNG…",
                               systemImage: "square.and.arrow.down") {
                            guard !isEditingReceiver, let frame, revision == renderRevision else { return }
                            savePNG(PhotoExportSnapshot(frame: frame))
                        }
                        .disabled(frame == nil || exporting || isEditingReceiver)
                    }
                    if photography.isPhotorealistic {
                        let applied = Set(scene.objects.compactMap { photography.membraneMaterials[$0.id] })
                        if !applied.isEmpty {
                            Text(PhotoMembraneMaterial.allCases.filter(applied.contains).map(\.title).joined(separator: "、"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if isEditingReceiver {
                        receiverControls
                    } else if photography.needsDepthScale {
                        HStack {
                            Text("点选照片上的参考点")
                            TextField("相机深度（米）", value: $referenceMetres, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 126)
                            Button("对齐深度") { photography.alignDepth(referenceMetres: referenceMetres) }
                                .disabled(photography.reference == nil || !(referenceMetres.map { $0.isFinite && $0 > 0 } ?? false))
                        }
                    }
                    if let models = frame?.incompleteModels, !models.isEmpty {
                        Text("\(models.joined(separator: "、"))的部分几何无法预览。")
                            .foregroundStyle(.secondary)
                    }
                    if let renderingError {
                        Text(renderingError).foregroundStyle(.secondary)
                    }
                    if let exportError {
                        Text("保存PNG失败。\(exportError)").foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .padding(12)
            }
            .onChange(of: photography.photoSourceRevision, initial: true) {
                receiverDraft = nil
                referenceMetres = photography.alignedReferenceMetres
            }
            .onChange(of: photography.isPhotorealistic) {
                if !photography.isPhotorealistic { receiverDraft = nil }
            }
            .task(id: revision) {
                if rendered?.revision != revision { rendered = nil }
                renderingError = nil
                rendering = true
                defer { if !Task.isCancelled { rendering = false } }
                do {
                    let still = photography.isPhotorealistic
                    let mode = photography.renderMode
                    repeat {
                        let step = vrm.springStepCount
                        let membraneRevision = scene.membraneGeometryRevision
                        let snapshot = vrm.subject
                        let frame = try await photography.render(objects: scene.objects,
                            longestEdge: still ? nil : 960, mode: mode,
                            vrm: snapshot, workspaceCamera: scene.editorCamera, membraneSurfaces: scene.membraneSurfaces,
                            importedMembranes: scene.importedMembraneSurfaces)
                        try Task.checkCancellation()
                        rendered = RenderedFrame(revision: revision, frame: frame)
                        if still || (step == nil && !scene.hasActiveMembranes) { break }
                        // Finish one preview before sampling the latest pose. Simulation ticks don't
                        // cancel renders or resample a requested still.
                        while vrm.springStepCount == step && scene.membraneGeometryRevision == membraneRevision {
                            try await Task.sleep(for: .milliseconds(16))
                        }
                    } while !Task.isCancelled
                } catch is CancellationError {
                    return
                } catch {
                    if !Task.isCancelled { renderingError = error.localizedDescription }
                }
            }
        }
    }

    private func savePNG(_ snapshot: PhotoExportSnapshot) {
        exportError = nil
        exporting = true
        let panel = NSSavePanel()
        panel.title = "保存\(snapshot.mode.label)PNG"
        panel.allowedContentTypes = [.png]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "BalloonBox-\(snapshot.mode.label).png"

        let complete: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else {
                exporting = false
                return
            }
            Task { @MainActor in
                defer { exporting = false }
                do {
                    try await Task.detached(priority: .userInitiated) { try snapshot.writePNG(to: url) }.value
                } catch {
                    exportError = error.localizedDescription
                }
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: complete)
        } else {
            panel.begin(completionHandler: complete)
        }
    }

    private func photoFrame(_ image: CGImage) -> some View {
        GeometryReader { geometry in
            let ratio = min(geometry.size.width / CGFloat(image.width), geometry.size.height / CGFloat(image.height))
            let width = CGFloat(image.width) * ratio
            let height = CGFloat(image.height) * ratio
            let photo = ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: width, height: height)
                if isEditingReceiver {
                    receiverOutline(width: width, height: height)
                        .allowsHitTesting(false)
                } else if let reference = photography.reference {
                    Circle()
                        .strokeBorder(.white, lineWidth: 2)
                        .frame(width: 12, height: 12)
                        .shadow(radius: 2)
                        .position(x: CGFloat(reference.point.x) * width, y: CGFloat(reference.point.y) * height)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
            Group {
                if isEditingReceiver {
                    photo.gesture(receiverSelection(width: width, height: height))
                } else {
                    photo.gesture(SpatialTapGesture().onEnded { event in
                        guard width > 0, height > 0, !isEditingReceiver else { return }
                        let point = SIMD2(Float(event.location.x / width), Float(event.location.y / height))
                        if photography.selectReference(at: point) { referenceMetres = nil }
                    }, including: photography.needsDepthScale ? .all : .none)
                }
            }
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .background(.black)
        .accessibilityLabel(isEditingReceiver ? "局部接收面选区" : "固定机位照片预览")
    }

    private var receiverControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("在照片上点选对角两点，或拖动选框。")
                .foregroundStyle(.secondary)
            HStack {
                TextField("水平高度（米）", text: Binding(
                    get: { receiverDraft?.heightText ?? "" },
                    set: {
                        receiverDraft?.heightText = $0
                        receiverDraft?.rejected = false
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .frame(width: 136)
                Button("应用") {
                    guard isEditingReceiver, let receiver = receiverDraft?.receiver else { return }
                    if photography.setShadowReceiver(receiver) {
                        receiverDraft = nil
                    } else {
                        receiverDraft?.rejected = true
                    }
                }
                .disabled(receiverDraft?.receiver == nil)
                Button("取消") { receiverDraft = nil }
                if photography.shadowReceiver != nil {
                    Button("移除接收面") {
                        guard isEditingReceiver, photography.setShadowReceiver(nil) else { return }
                        receiverDraft = nil
                    }
                }
            }
            if receiverDraft?.rejected == true {
                Text("选区无法落在该高度的水平面上，请调整范围或高度。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func beginReceiverEdit() {
        var draft = ReceiverDraft(photoID: photography.photoSourceRevision)
        if let receiver = photography.shadowReceiver {
            draft.first = receiver.lower
            draft.second = receiver.upper
            draft.heightText = String(receiver.height).replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
        }
        receiverDraft = draft
    }

    @ViewBuilder
    private func receiverOutline(width: CGFloat, height: CGFloat) -> some View {
        if let first = receiverDraft?.first {
            if let second = receiverDraft?.second {
                Rectangle()
                    .strokeBorder(.white, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    .frame(width: abs(first.x - second.x) * width, height: abs(first.y - second.y) * height)
                    .position(x: (first.x + second.x) * width / 2, y: (first.y + second.y) * height / 2)
                    .shadow(color: .black, radius: 2)
            } else {
                Circle()
                    .strokeBorder(.white, lineWidth: 2)
                    .frame(width: 8, height: 8)
                    .position(x: first.x * width, y: first.y * height)
                    .shadow(color: .black, radius: 2)
            }
        }
    }

    private func receiverSelection(width: CGFloat, height: CGFloat) -> some Gesture {
        func photoPoint(_ point: CGPoint) -> SIMD2<Double> {
            [min(1, max(0, point.x / width)), min(1, max(0, point.y / height))]
        }

        func drag(_ event: DragGesture.Value) {
            guard isEditingReceiver, width > 0, height > 0 else { return }
            receiverDraft?.first = photoPoint(event.startLocation)
            receiverDraft?.second = photoPoint(event.location)
            receiverDraft?.rejected = false
        }

        return DragGesture()
            .onChanged(drag)
            .onEnded(drag)
            .exclusively(before: SpatialTapGesture().onEnded { event in
                guard isEditingReceiver, width > 0, height > 0 else { return }
                let point = photoPoint(event.location)
                if receiverDraft?.first == nil || receiverDraft?.second != nil {
                    receiverDraft?.first = point
                    receiverDraft?.second = nil
                } else {
                    receiverDraft?.second = point
                }
                receiverDraft?.rejected = false
            })
    }
}

private struct PhotoLightingControls: View {
    private struct AreaDraft {
        var diameter: String
        var distance: String

        init(_ area: PhotoKeyLightArea) {
            let separator = Locale.current.decimalSeparator ?? "."
            diameter = String(area.diameter).replacingOccurrences(of: ".", with: separator)
            distance = String(area.distance).replacingOccurrences(of: ".", with: separator)
        }

        var area: PhotoKeyLightArea? {
            let separator = Locale.current.decimalSeparator ?? "."
            func number(_ text: String) -> Double? {
                Double(text.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: separator, with: "."))
            }
            guard let diameter = number(diameter), let distance = number(distance) else { return nil }
            let area = PhotoKeyLightArea(diameter: diameter, distance: distance)
            return area.isValid ? area : nil
        }
    }

    let photography: PhotoBackground
    @State private var draft: PhotoLighting
    @State private var areaDraft: AreaDraft

    init(photography: PhotoBackground, lighting: PhotoLighting) {
        self.photography = photography
        _draft = State(initialValue: lighting)
        _areaDraft = State(initialValue: AreaDraft(photography.keyLightArea))
    }

    var body: some View {
        let area = areaDraft.area
        VStack(alignment: .leading, spacing: 12) {
            Toggle("使用照片估光", isOn: Binding(
                get: { photography.usesPhotoLighting },
                set: { photography.setPhotoLightingEnabled($0) }
            ))
            Text("按主亮区初估相对方向与色调。")
                .foregroundStyle(.secondary)
            Toggle("透明膜投下阴影", isOn: Binding(
                get: { photography.usesMembraneShadows },
                set: { photography.setMembraneShadowsEnabled($0) }
            ))
            .disabled(!photography.usesPhotoLighting)
            Group {
                Slider(value: $draft.source.x) { Text("主亮区左右") }
                Slider(value: $draft.source.y) { Text("主亮区上下") }
                ColorPicker("主光色调", selection: tint(\.keyColor), supportsOpacity: false)
                ColorPicker("补光色调", selection: tint(\.fillColor), supportsOpacity: false)
                Slider(value: $draft.fillFraction) { Text("补光比例") }
                LabeledContent("主光直径（米）") {
                    TextField("主光直径（米）", text: $areaDraft.diameter)
                        .labelsHidden()
                        .frame(width: 80)
                }
                LabeledContent("主光距离（米）") {
                    TextField("主光距离（米）", text: $areaDraft.distance)
                        .labelsHidden()
                        .frame(width: 80)
                }
                Text("距离从相机对准点量起。直径为0时使用硬光。")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("还原初估") {
                        photography.resetPhotoLighting()
                        if let lighting = photography.photoLighting { draft = lighting }
                        areaDraft = AreaDraft(photography.keyLightArea)
                    }
                    Spacer()
                    Button("应用") {
                        guard let area else { return }
                        photography.setPhotoLighting(draft)
                        photography.setKeyLightArea(area)
                        areaDraft = AreaDraft(photography.keyLightArea)
                    }
                    .disabled(area == nil || (draft == photography.photoLighting && area == photography.keyLightArea))
                }
            }
            .disabled(!photography.usesPhotoLighting)
        }
        .padding(16)
        .frame(width: 292)
        .onChange(of: photography.photoLighting) {
            if let lighting = photography.photoLighting { draft = lighting }
        }
        .onChange(of: photography.keyLightArea) {
            areaDraft = AreaDraft(photography.keyLightArea)
        }
    }

    private func tint(_ key: WritableKeyPath<PhotoLighting, SIMD3<Double>>) -> Binding<Color> {
        Binding {
            let color = draft[keyPath: key]
            return Color(.sRGB, red: color.x, green: color.y, blue: color.z)
        } set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            draft[keyPath: key] = [Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent)]
        }
    }
}
