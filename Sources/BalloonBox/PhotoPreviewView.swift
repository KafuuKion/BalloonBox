import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceViewport: View {
    let scene: SceneState
    @Bindable var photography: PhotoBackground
    let vrm: VRMPhotoStage
    let projectPreview: WorkspaceProjectPreview
    let navigationEnabled: Bool
    var isRenderingSuspended = false
    var renderingIsSuspended: @MainActor () -> Bool = { false }
    @Binding var exporting: Bool

    @State private var photoSelectionSource: UUID?
    @State private var delivery = PhotoPreviewDelivery()
    @State private var exportError: String?
    @State private var cancellableExportTask: Task<Void, Never>?
    @State private var exportRenderTask: Task<PhotoExportSnapshot, Error>?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.workspaceChrome) private var chrome

    var body: some View {
        let showsPhoto = photography.showsPreview
        let editingDepth = photography.photo?.depth != nil && photography.depthTools.isEditing
        let selectingOnPhoto = photoSelectionSource == photography.photoSourceRevision
        let showsBoth = showsPhoto && photography.photo != nil && photography.showsObjectEditor &&
            !editingDepth && !selectingOnPhoto
        // The 3D viewport runs under the floating panels and button bar. The photography pane is a framed photo with
        // its own controls, so it keeps to the area the panels leave free (BX-48).
        let photoInsets = EdgeInsets(top: showsBoth ? 0 : WorkspacePanelController.topInset, leading: chrome?.leading ?? 0,
                                     bottom: 0, trailing: chrome?.trailing ?? 0)
        let viewportLeading = showsBoth ? chrome?.leading ?? 0 : chrome?.bottomLeading ?? 0
        VStack(spacing: 0) {
            if showsBoth && !isRenderingSuspended {
                SceneViewport(state: scene, navigationEnabled: navigationEnabled,
                              onObjectTransformEnded: { token in
                    let size = delivery.previewSize(forDrag: token)
                    let previous = PhotoPreviewDelivery.Revision(scene: scene, photography: photography, vrm: vrm, previewSize: size)
                    photography.refresh()
                    if let token {
                        let next = PhotoPreviewDelivery.Revision(scene: scene, photography: photography, vrm: vrm, previewSize: size)
                        delivery.retainCommittedDragFrame(token: token, currentObject: scene.workspaceObject,
                                                         previous: previous, next: next, sample: .init(scene: scene, vrm: vrm))
                    }
                }, projectPreview: projectPreview, photoMaterials: photography.photoMaterials)
                .environment(\.workspaceViewportLeadingInset, viewportLeading)
            } else if !showsPhoto && !isRenderingSuspended {
                SceneViewport(state: scene, navigationEnabled: navigationEnabled, projectPreview: projectPreview,
                              photoMaterials: photography.photoMaterials)
                    .environment(\.workspaceViewportLeadingInset, viewportLeading)
            }
            if showsBoth { Divider() }
            if showsPhoto {
                PhotoPreviewView(scene: scene, photography: photography, vrm: vrm,
                                 delivery: delivery, projectPreview: projectPreview,
                                 isRenderingSuspended: isRenderingSuspended,
                                 renderingIsSuspended: renderingIsSuspended,
                                 showsObjectEditor: $photography.showsObjectEditor,
                                 photoSelectionSource: $photoSelectionSource, exportError: $exportError,
                                 exporting: $exporting, cancellableExportTask: $cancellableExportTask,
                                 exportRenderTask: $exportRenderTask)
                    .padding(photoInsets)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { area in
            // While the photography pane is hidden, an object export from the studio uses this window area.
            guard !photography.showsPreview else { return }
            photography.setStudioWindowSize(PhotoBackground.studioCanvas.windowPixels(in: area, displayScale: displayScale))
        }
        .onChange(of: showsPhoto) { _, visible in
            if !visible { photoSelectionSource = nil }
        }
        .onChange(of: photography.photoSourceRevision) { photoSelectionSource = nil }
        .onChange(of: isRenderingSuspended) { _, suspended in
            if suspended { exportRenderTask?.cancel() }
        }
    }
}

private struct PhotoPreviewView: View {
    private enum RenderTask: Equatable {
        case normal(PhotoPreviewDelivery.Revision)
        case objectDrag(UUID, PhotoPreviewDelivery.Revision)
        case held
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

    private struct GroundShadowDraft {
        let photoID: UUID
        var contact: SIMD2<Double>?
        var shadow: SIMD2<Double>?
        var error: String?
    }

    let scene: SceneState
    let photography: PhotoBackground
    let vrm: VRMPhotoStage
    let delivery: PhotoPreviewDelivery
    let projectPreview: WorkspaceProjectPreview
    let isRenderingSuspended: Bool
    let renderingIsSuspended: @MainActor () -> Bool
    @Binding var showsObjectEditor: Bool
    @Binding var photoSelectionSource: UUID?
    @Binding var exportError: String?
    @Binding var exporting: Bool
    @Binding var cancellableExportTask: Task<Void, Never>?
    @Binding var exportRenderTask: Task<PhotoExportSnapshot, Error>?
    @State private var previewOwner = UUID()
    @Environment(\.appearsActive) private var windowActive
    @Environment(\.displayScale) private var displayScale
    @State private var studioWindowSource: UUID?
    @State private var studioWindowTask: Task<Void, Never>?
    @State private var windowPreviewSize: PhotoPreviewSize?
    @State private var showsPreviewSize = false
    @State private var previewWidth = ""
    @State private var previewHeight = ""
    @State private var pendingPreviewSize: PhotoPreviewSize?
    @State private var outputSizeRevision: PhotoPreviewDelivery.Revision?
    @State private var renderingError: String?
    @State private var referenceMetres: Double?
    @State private var rendering = false
    @State private var showsVRMControls = false
    private var poseLimb: VRMLimbPose.Limb? { vrm.selectedPoseLimb }
    @State private var showsLightingControls = false
    @State private var showsLensControls = false
    @State private var adjustingLightingSlider = false
    @State private var adjustingLensSlider = false
    @State private var receiverDraft: ReceiverDraft?
    @State private var groundShadowDraft: GroundShadowDraft?
    @State private var isPickingFocus = false
    @State private var rejectedFocus = false
    @State private var focusTask: Task<Void, Never>?
    @State private var pickKeyboard = PhotoPickKeyboardController()
    /// The keyboard pick cursor in normalized photo coordinates; nil until an arrow key or Return shows it.
    @State private var keyboardCursor: SIMD2<Double>?

    /// The point picks the photo offers now, in the order the photo's gestures check them.
    private enum PhotoPick {
        case receiver, groundShadow, focus, reference
    }

    private var photoPick: PhotoPick? {
        if isEditingReceiver { return .receiver }
        if isEditingGroundShadow { return .groundShadow }
        if isPickingFocus { return .focus }
        if let poseLimb, vrm.supportsLimbPose(poseLimb) { return nil }
        return photography.needsDepthScale ? .reference : nil
    }

    private var canEditReceiver: Bool { photography.photo != nil && photography.isPhotorealistic }
    private var isEditingReceiver: Bool { canEditReceiver && receiverDraft?.photoID == photography.photoSourceRevision }
    private var canCalibrateGroundShadow: Bool {
        canEditReceiver && photography.usesPhotoLighting && photography.photoLighting != nil && photography.shadowReceiver != nil
    }
    private var isEditingGroundShadow: Bool {
        canCalibrateGroundShadow && groundShadowDraft?.photoID == photography.photoSourceRevision
    }
    private var isSelectingOnPhoto: Bool { isEditingReceiver || isEditingGroundShadow }
    private var canEditDepth: Bool { photography.photo?.depth != nil }
    private var isEditingDepth: Bool {
        canEditDepth && photography.depthTools.isEditing
    }

    private var lensContext: PhotoLensControls.Context {
        guard let photo = photography.photo else { return .studio }
        guard photo.depth != nil else { return .flatPhoto }
        guard photography.needsDepthScale else { return .registeredPhoto }
        return photography.depthScale == nil ? .unalignedRelativePhoto : .alignedRelativePhoto
    }

    private var renderRevision: PhotoPreviewDelivery.Revision {
        // The studio frame follows the settled preview area. Lighter tiers only draw a smaller preview of it.
        let studio = photography.isStudio
            ? photography.studioWindowSize?.limited(to: photography.editingPreviewQuality.editingLongestEdge) : nil
        // A held preview shows its last frame or the separate coalesced drag preview. Reobserve the avatar when
        // the gesture ends, so pointer samples do not rebuild this pane and the final pose is still rendered.
        let history = scene.sceneHistory
        let movingObject = history?.photoObjectDrag?.initialObject
        let suppressAvatar = history?.holdsPhotographyPreview == true && (movingObject == nil || movingObject?.kind == .vrm)
        return .init(scene: scene, photography: photography, vrm: vrm,
                     previewSize: photography.editingPreviewSize ?? studio, observeAvatar: !suppressAvatar)
    }

    var body: some View {
        previewContent
            .onChange(of: photography.photoSourceRevision, initial: true) {
                showsPreviewSize = false
                receiverDraft = nil
                groundShadowDraft = nil
                keyboardCursor = nil
                cancelFocusPick()
                referenceMetres = photography.alignedReferenceMetres
            }
            .onChange(of: photoPick == nil) { _, none in
                // With no pick left, the canvas gives keyboard focus back, as the focus pick always has.
                guard none else { return }
                keyboardCursor = nil
                pickKeyboard.releaseFocus()
            }
            .onChange(of: photography.alignedReferenceMetres) {
                referenceMetres = photography.alignedReferenceMetres
            }
            .onChange(of: isSelectingOnPhoto) { _, selecting in
                cancelFocusPick()
                if !selecting { photoSelectionSource = nil }
            }
            .onChange(of: isEditingDepth) { cancelFocusPick() }
            .onChange(of: photography.lensSettings.isEnabled) { _, enabled in
                if !enabled { cancelFocusPick() }
            }
            .onDisappear { cancelFocusPick() }
    }

    @ViewBuilder
    private var previewContent: some View {
        if isEditingDepth, let photo = photography.photo {
            let sourceID = photography.photoSourceRevision
            depthEditor(for: photo, sourceID: sourceID).id(sourceID)
        } else if isRenderingSuspended {
            Color.clear
        } else {
            compositionPreview
        }
    }

    private func depthEditor(for photo: FixedCameraPhoto, sourceID: UUID) -> PhotoDepthEditorView {
        let cancel: (() -> Void)? = cancellableExportTask == nil ? nil : { cancelPhotoExport() }
        return PhotoDepthEditorView(scene: scene, photo: photo, photoID: sourceID,
                                    photography: photography, projectPreview: projectPreview, renderOcclusion: renderDepthOcclusion,
                                    isRenderingSuspended: isRenderingSuspended,
                                    saveBackground: { saveEditedBackground(sourceID: sourceID) }, cancelBackgroundSave: cancel,
                                    isSavingBackground: exporting, backgroundSaveError: exportError, showOcclusion: {
            photography.editDepthTools(in: scene, photoID: sourceID, action: "关闭深度编辑") {
                $0.draftVertices = nil
                $0.isEditing = false
            }
        })
    }

    private func renderDepthOcclusion(useOriginalDepth: Bool) async throws -> CGImage {
        let source = photography.photoSourceRevision
        let request = try photography.prepareRender(objects: scene.objects, avatars: vrm.subjects,
            workspaceCamera: scene.editorCamera, membraneSurfaces: scene.membraneSurfaces,
            importedMembranes: scene.importedMembraneSurfaces, useOriginalDepth: useOriginalDepth)
        // Painting an occlusion mask needs the edge detail the brush works on.
        let edge = photography.depthTools.tool == .occlusionMask ? 1280 : 576
        let frame = try await request.render(longestEdge: edge)
        // The depth canvas draws a CGImage. Make it off the main actor, where the renderer used to make it.
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return frame.displayImage
        }
        let image = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, photography.showsPreview, isEditingDepth, photography.photoSourceRevision == source else {
            throw CancellationError()
        }
        return image
    }

    @ViewBuilder
    private var compositionPreview: some View {
        if let photo = photography.previewPhoto {
            let sourceSize = PhotoPreviewSize(photo.color)
            let revision = renderRevision
            let editing = scene.sceneHistory?.holdsPhotographyPreview == true
            let drag = scene.sceneHistory?.photoObjectDrag
            let previewRevision = drag.map { revision.forMovingObject($0.initialObject) } ?? revision
            let pausesSimulation = !photography.isPhotorealistic && (adjustingLensSlider || adjustingLightingSlider)
            let task: RenderTask = if let drag { .objectDrag(drag.token, previewRevision) }
                else if editing || pausesSimulation || isSelectingOnPhoto { .held }
                else { .normal(revision) }
            let visible = delivery.visible(for: previewRevision, preferCompleted: editing, dragToken: drag?.token)
            let frame = delivery.finished(for: revision)
            // A rendered frame is presented from its pixels (BB-D28); selections on the photo show the photo itself.
            let shown: PhotoPaneContent = if !isSelectingOnPhoto, let display = visible?.display {
                .frame(display, hdrEnabled: photography.isHDREnabled)
            } else {
                .image(photo.color)
            }
            #if BALLOONBOX_OFFSCREEN
            let _ = PhotoPreviewProbe.active?.evaluated(shown.identity)
            #endif
            let source: ProjectPreviewSnapshot.Source = if isSelectingOnPhoto || visible == nil {
                .photography
            } else if visible?.isDevelopingLens == true {
                .photographyDeveloping
            } else {
                frame == nil ? .photographyPreviousFrame : .photography
            }
            let awaitingComposition = !isSelectingOnPhoto && (frame == nil || editing || drag != nil)
            let snapshot = WorkspaceProjectPreview.Photograph(sourceID: revision.source, content: shown, source: source,
                                                               awaitingComposition: awaitingComposition)
            VStack(spacing: 0) {
                photoFrame(shown, sourceSize: sourceSize, poseCamera: visible?.cameraGeometry,
                           photographDepth: visible?.photographDepth, revision: revision,
                           focusFrame: awaitingComposition ? nil : frame)
                    .id(revision.source)
                    .onChange(of: snapshot, initial: true) { projectPreview.show(snapshot, from: previewOwner) }
                    .onDisappear { projectPreview.clearPhotograph(from: previewOwner) }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(photography.filename.isEmpty ? (scene.hasPhotographySet ? "3D布景" : "摄影棚") : photography.filename,
                              systemImage: photography.photo == nil ? "camera" : "photo")
                            .lineLimit(1)
                        Spacer()
                        if photography.photo != nil {
                            Toggle(isOn: $showsObjectEditor) {
                                Label("3D物体编辑", systemImage: "move.3d")
                            }
                            .toggleStyle(.button)
                            .labelStyle(.iconOnly)
                            .help("同时查看3D物体调整和固定机位照片")
                            .disabled(isSelectingOnPhoto || editing)
                            Text(photography.modeLabel)
                                .foregroundStyle(.secondary)
                        }
                        if photography.unavailableDocumentPhotography == nil {
                            Button(photography.isStudio ? "摄影棚灯光" : "照片估光", systemImage: "lightbulb") { showsLightingControls.toggle() }
                                .disabled(isEditingGroundShadow)
                                .onscreenCheckFrame("lighting button")
                                .popover(isPresented: $showsLightingControls) {
                                    if let lighting = photography.photoLighting {
                                        PhotoLightingControls(scene: scene, photography: photography, lighting: lighting,
                                            canCalibrateGroundShadow: canCalibrateGroundShadow && !isEditingReceiver,
                                            sliderEditingChanged: { adjustingLightingSlider = $0 },
                                            startGroundShadowCalibration: beginGroundShadowEdit)
                                            .onDisappear { adjustingLightingSlider = false }
                                            .id(photography.photoSourceRevision)
                                    } else {
                                        Text("照片中没有明显的主亮区。")
                                            .padding()
                                    }
                                }
                        }
                        if canEditReceiver {
                            Button("局部接收面", systemImage: "rectangle.dashed", action: beginReceiverEdit)
                                .disabled(isSelectingOnPhoto)
                        }
                        // The controls read live values from the stage; this snapshot gives them identity and avatar.
                        if let subject = vrm.subjectIgnoringPose {
                            Button("人物设置", systemImage: "person.crop.square") { showsVRMControls.toggle() }
                                .popover(isPresented: $showsVRMControls) {
                                    VStack {
                                        if vrm.subjectsIgnoringPose.count > 1 {
                                            Picker("人物", selection: Binding(get: { vrm.activeID }, set: { id in
                                                guard let id, vrm.activeID != id else { return }
                                                scene.edit("选择人物") { scene.selection = id }
                                            })) {
                                                ForEach(vrm.subjectsIgnoringPose, id: \.id) { character in
                                                    let namesakes = vrm.subjectsIgnoringPose.filter { $0.name == character.name }
                                                    let index = namesakes.firstIndex { $0.id == character.id } ?? 0
                                                    let name = character.name
                                                    Text(namesakes.count > 1 ? "\(name) · \(index + 1)" : name).tag(Optional(character.id))
                                                }
                                            }
                                            .padding([.top, .horizontal])
                                        }
                                        VRMPhotoControls(scene: scene, stage: vrm, subject: subject, showsPhotoCameraFollow: true)
                                            .id(subject.id)
                                    }
                                }
                        }
                        poseLimbPicker
                        Button("镜头", systemImage: "camera.aperture") { showsLensControls.toggle() }
                            .disabled(isSelectingOnPhoto)
                            .popover(isPresented: $showsLensControls) {
                                PhotoLensControls(photography: photography, scene: scene, context: lensContext,
                                                  sliderEditingChanged: { adjustingLensSlider = $0 })
                                    .onDisappear { adjustingLensSlider = false }
                                    .id(photography.photoSourceRevision)
                            }
                        if photography.lensSettings.isEnabled {
                            Toggle(isOn: Binding(get: { isPickingFocus }, set: { setFocusPicking($0) })) {
                                Label("点按对焦", systemImage: "scope")
                            }
                            .toggleStyle(.button)
                            .labelStyle(.iconOnly)
                            .help("点按摄影画面中的可见表面对焦")
                            .disabled(!isPickingFocus && (isSelectingOnPhoto || editing || frame?.depth == nil))
                        }
                        refreshControl
                    }
                    HStack {
                        Picker("编辑预览质量", selection: Binding(get: { photography.editingPreviewQuality }, set: { quality in
                            guard quality != photography.editingPreviewQuality else { return }
                            scene.edit("调整编辑预览质量") { photography.editingPreviewQuality = quality }
                        })) {
                            ForEach(PhotoPreviewQuality.allCases, id: \.self) { quality in
                                Text(quality.label).tag(quality)
                            }
                        }
                        .pickerStyle(.menu)
                        .fixedSize()
                        .help("均衡保留简化景深，流畅显示清晰构图。写实摄影在编辑时还会减少每像素采样和软阴影采样。")
                        if !editing {
                            let displayedSize = frame.map { PhotoPreviewSize(width: $0.display.width, height: $0.display.height) }
                                ?? revision.previewSize
                                ?? sourceSize.limited(to: revision.quality.editingLongestEdge)
                            previewSizeControl(displayed: displayedSize, source: sourceSize)
                        }
                        if editing {
                            Text(drag == nil ? "编辑完成后更新摄影画面" : "正在预览物体位置").foregroundStyle(.secondary)
                        } else if frame == nil && rendering && delivery.isDevelopingLens(for: revision) {
                            ProgressView("正在计算景深…").controlSize(.small)
                        } else if frame == nil && rendering {
                            ProgressView("正在生成\(photography.renderMode.label)…")
                                .controlSize(.small)
                        }
                        Spacer()
                        if canEditDepth {
                            Button("编辑深度", systemImage: "paintbrush.pointed", action: beginDepthEdit)
                                .disabled(isSelectingOnPhoto)
                                .onscreenCheckFrame("depth edit button")
                        }
                        if exporting {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel("正在保存照片")
                            if cancellableExportTask != nil {
                                Button("取消保存", action: cancelPhotoExport)
                            }
                        }
                        Menu("保存\((frame?.mode ?? photography.renderMode).label)…", systemImage: "square.and.arrow.down") {
                            ForEach(PhotoExportFormat.allCases, id: \.self) { format in
                                Button("\(format.label(hasDepth: delivery.output(for: revision)?.knownDepth))…") {
                                    guard revision == renderRevision, !exporting, !isSelectingOnPhoto else { return }
                                    do {
                                        guard let output = try delivery.captureForSave(
                                            scene: scene, photography: photography, vrm: vrm, revision: revision
                                        ) else { return }
                                        save(output, format: format)
                                    } catch {
                                        exportError = error.localizedDescription
                                    }
                                }
                            }
                        }
                        .disabled(editing || revision.backgroundUnavailable || exporting || isSelectingOnPhoto)
                    }
                    if outputSizeRevision != revision, let note = revision.quality.displayNote(
                        lens: photography.lensSettings.isEnabled, photorealistic: photography.isPhotorealistic) {
                        Text(note).foregroundStyle(.secondary)
                    }
                    if photography.isPhotorealistic {
                        // Materials belong to object identities; reading poses here would redraw the toolbar every frame.
                        let applied = scene.objectsIgnoringPose.compactMap { object -> String? in
                            let material = photography.resolvedMaterial(for: object.id, usesCrystalDefault: object.usesCrystalBalloonDefault)
                            return material == .preset(.original) ? nil : material?.title
                        }
                        if !applied.isEmpty {
                            Text(Array(NSOrderedSet(array: applied)).compactMap { $0 as? String }.joined(separator: "、"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if isEditingReceiver {
                        receiverControls
                    } else if isEditingGroundShadow {
                        groundShadowControls
                    } else if isPickingFocus {
                        HStack {
                            Text(rejectedFocus ? "此处无法对焦。请选择另一处可见表面。" : "点按画面中的可见表面对焦。")
                                .foregroundStyle(.secondary)
                            Button("取消", action: cancelFocusPick)
                        }
                    } else if photography.needsDepthScale {
                        HStack {
                            Text("点选前景或背景的表面内部")
                                .help("避开轮廓。参考点被虚拟物体盖住时，可先移开该物体。")
                            TextField("相机深度（米）", value: $referenceMetres, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 126)
                                .help("输入沿相机朝向到参考点的深度。试排时可指定一个场景距离。")
                            Button("对齐深度") {
                                scene.edit("对齐照片深度") { _ = photography.alignDepth(referenceMetres: referenceMetres) }
                            }
                                .disabled(photography.reference == nil || !(referenceMetres.map { $0.isFinite && $0 > 0 } ?? false))
                                .help("对齐后，照片中较近的表面会挡住其后的虚拟物体。")
                        }
                    }
                    if photo.auxiliaryCropUnregistered {
                        Text("当前按平面合成。重新导入未裁切原图可恢复照片深度。")
                            .foregroundStyle(.secondary)
                    }
                    if let frame, frame.depth == nil, photography.needsDepthScale && photography.depthScale == nil {
                        Text("对齐照片深度后，可将照片和虚拟前景的深度写入同一张HDR HEIC。")
                            .foregroundStyle(.secondary)
                    }
                    if !revision.unavailableResourceNames.isEmpty {
                        Text(revision.backgroundUnavailable ? "重新关联背景照片后可保存照片。"
                             : "缺失的「\(revision.unavailableResourceNames.joined(separator: "、"))」不会出现在保存的照片和导出的物体中。")
                            .foregroundStyle(.secondary)
                    }
                    if let models = frame?.incompleteModels, !models.isEmpty {
                        Text("\(models.joined(separator: "、"))的部分几何无法预览。")
                            .foregroundStyle(.secondary)
                    }
                    if let renderingError {
                        Text(renderingError).foregroundStyle(.secondary)
                    }
                    if let exportError {
                        Text("保存照片失败。\(exportError)").foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .padding(12)
            }
            .onChange(of: photography.isPhotorealistic) {
                if !photography.isPhotorealistic { receiverDraft = nil }
            }
            .onChange(of: canCalibrateGroundShadow) {
                if !canCalibrateGroundShadow { groundShadowDraft = nil }
            }
            .onChange(of: windowActive) { _, active in
                if !active {
                    adjustingLensSlider = false
                    adjustingLightingSlider = false
                }
            }
            // Input samples keep one task identity. The drag renderer takes the latest pose after each frame.
            .task(id: task) { await renderPreview(task, drag: drag) }
        }
    }

    private func renderPreview(_ task: RenderTask, drag: ProjectActionHistory.PhotoObjectDrag?) async {
        guard !Task.isCancelled else { return }
        rendering = false
        defer { if !Task.isCancelled { rendering = false } }
        do {
            switch task {
            case .held:
                return
            case .objectDrag(_, let revision):
                guard let drag else { return }
                renderingError = nil
                try await delivery.renderObjectDrag(scene: scene, photography: photography, vrm: vrm,
                                                    revision: revision, drag: drag)
            case .normal(let revision):
                // Establish the studio frame from the laid-out preview area.
                if photography.isStudio && revision.previewSize == nil { return }
                renderingError = nil
                let fullSize = outputSizeRevision == revision
                let still = fullSize || photography.isPhotorealistic
                let samples = Observations { PhotoPreviewDelivery.SimulationSample(scene: scene, vrm: vrm) }
                // Finish one frame before taking the next sample. A settled scene needs no timer.
                for await sample in samples {
                    try Task.checkCancellation()
                    if !delivery.canReuseCompleted(for: revision, sample: sample, useOutputSize: fullSize) {
                        if !rendering { rendering = true }
                        try await delivery.render(scene: scene, photography: photography, vrm: vrm,
                                                  revision: revision, useOutputSize: fullSize, sample: sample)
                    }
                    if still { break }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, photography.showsPreview, !isEditingDepth else { return }
            let current = renderRevision
            switch task {
            case .normal(let revision) where revision == current:
                renderingError = error.localizedDescription
            case .objectDrag(let token, let revision) where token == scene.sceneHistory?.photoObjectDrag?.token && revision == current:
                renderingError = error.localizedDescription
            default:
                break
            }
        }
    }

    private var refreshControl: some View {
        PhotoRefreshControl(model: ObjectIdentifier(photography), photorealistic: photography.isPhotorealistic,
                            standard: photography.editingPreviewQuality == .standard,
                            refresh: photography.refresh, requestOutputSize: requestOutputSize)
            .equatable()
    }

    private func previewSizeControl(displayed: PhotoPreviewSize, source: PhotoPreviewSize) -> some View {
        Button {
            previewWidth = String(displayed.width)
            previewHeight = String(displayed.height)
            pendingPreviewSize = displayed
            showsPreviewSize = true
        } label: {
            Label("\(displayed.width)×\(displayed.height)", systemImage: "arrow.up.left.and.arrow.down.right")
        }
        .accessibilityLabel("预览分辨率：\(displayed.width)×\(displayed.height) 像素")
        .popover(isPresented: $showsPreviewSize) {
            let windowSize = windowPreviewSize
            VStack(alignment: .leading, spacing: 10) {
                Text(photography.isStudio ? "摄影棚分辨率" : "预览分辨率").font(.headline)
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("宽（像素）")
                        TextField("宽（像素）", text: Binding(get: { previewWidth }, set: { text in
                            previewWidth = text
                            pendingPreviewSize = Int(text).flatMap { source.resized(width: $0) }
                            if let pendingPreviewSize { previewHeight = String(pendingPreviewSize.height) }
                        }))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("高（像素）")
                        TextField("高（像素）", text: Binding(get: { previewHeight }, set: { text in
                            previewHeight = text
                            pendingPreviewSize = Int(text).flatMap { source.resized(height: $0) }
                            if let pendingPreviewSize { previewWidth = String(pendingPreviewSize.width) }
                        }))
                    }
                }
                .textFieldStyle(.roundedBorder)
                .onSubmit { applyManualPreviewSize() }
                Text(photography.isStudio
                     ? "宽高按摄影棚画幅联动。保存照片和导出物体使用此尺寸；恢复默认后跟随预览区域。"
                     : "宽高随原画幅联动。保存照片时使用原画幅的完整像素。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let windowPreviewSize {
                    Text("当前预览区域：\(windowPreviewSize.width)×\(windowPreviewSize.height) 像素")
                        .monospacedDigit()
                }
                if let limit = photography.editingPreviewLimit {
                    if let pendingPreviewSize, pendingPreviewSize.longestEdge > limit.longestEdge {
                        let applied = photography.limitedEditingSize(pendingPreviewSize)
                        Text("超出本机上限，应用时改为 \(applied.width)×\(applied.height) 像素。")
                            .monospacedDigit()
                    } else {
                        Text("本机上限：\(limit.width)×\(limit.height) 像素")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("恢复默认") { applyPreviewSize(nil) }
                    Button("应用窗口尺寸") { if let windowSize { applyPreviewSize(windowSize) } }
                        .disabled(windowSize == nil)
                    Button("应用") { applyManualPreviewSize() }
                        .disabled(pendingPreviewSize.map(photography.limitedEditingSize)?.renderStorageBytes == nil)
                }
            }
            .padding(12)
            .frame(width: 360)
        }
    }

    /// Without a manual size the studio frame follows the window. Apply the first layout
    /// at once, and a resize after it settles so dragging does not restart the render.
    private func followStudioWindow(_ size: PhotoPreviewSize?) {
        studioWindowTask?.cancel()
        studioWindowTask = nil
        let source = photography.photoSourceRevision
        let first = studioWindowSource != source
        studioWindowSource = source
        guard let size, photography.studioWindowSize != size else { return }
        if first || photography.studioWindowSize == nil {
            photography.setStudioWindowSize(size)
            return
        }
        studioWindowTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, photography.photoSourceRevision == source else { return }
            photography.setStudioWindowSize(size)
        }
    }

    private func applyManualPreviewSize() {
        guard let size = pendingPreviewSize.map(photography.limitedEditingSize), size.renderStorageBytes != nil else { return }
        applyPreviewSize(size)
    }

    private func applyPreviewSize(_ size: PhotoPreviewSize?) {
        let size = size.map(photography.limitedEditingSize)
        let returnsFromOutputSize = outputSizeRevision == renderRevision
        outputSizeRevision = nil
        showsPreviewSize = false
        if returnsFromOutputSize && photography.editingPreviewSize == size {
            photography.refresh()
        } else if let history = scene.sceneHistory {
            history.changePhotoPreviewSize(to: size)
        } else {
            photography.setEditingPreviewSize(size)
        }
    }

    private func requestOutputSize() {
        let revision = renderRevision
        let sample = PhotoPreviewDelivery.SimulationSample(scene: scene, vrm: vrm)
        if delivery.needsOutputSizeRender(for: revision, sample: sample, requested: outputSizeRevision,
                                          previousFailed: renderingError != nil) {
            renderingError = nil
            photography.refresh()
        }
        outputSizeRevision = renderRevision
    }

    private func beginDepthEdit() {
        guard canEditDepth, !isSelectingOnPhoto else { return }
        exportError = nil
        showsLensControls = false
        showsLightingControls = false
        showsVRMControls = false
        scene.edit("打开深度编辑") { photography.depthTools.isEditing = true }
    }

    private func saveEditedBackground(sourceID: UUID) {
        guard photography.photoSourceRevision == sourceID, let photo = photography.photo, !exporting else { return }
        do {
            let request = try photography.prepareRender(objects: [])
            savePhoto(format: .heic, title: "保存修正的背景 · HDR HEIC", filename: "BalloonBox-深度修正版.heic",
                      hasMetadata: photo.captureMetadata != nil) {
                try await request.editedBackgroundSnapshot()
            }
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func save(_ output: PhotoPreviewOutput, format: PhotoExportFormat) {
        savePhoto(format: format, title: "保存\(output.mode.label) · \(format.label(hasDepth: output.knownDepth))",
                  filename: "BalloonBox-\(output.mode.label).\(format.filenameExtension)",
                  hasMetadata: output.hasCaptureMetadata) {
            try await output.snapshot(captureLayers: format == .psd)
        }
    }

    private func cancelPhotoExport() {
        cancellableExportTask?.cancel()
        cancellableExportTask = nil
    }

    private func savePhoto(format: PhotoExportFormat, title: String, filename: String, hasMetadata: Bool,
                           makeSnapshot: @escaping @MainActor () async throws -> PhotoExportSnapshot) {
        exportError = nil
        exporting = true
        let panel = NSSavePanel()
        panel.title = title
        panel.allowedContentTypes = [format.type]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        let options = PhotoExportOptions(format: format, hasMetadata: hasMetadata)
        panel.accessoryView = options
        panel.nameFieldStringValue = filename

        let complete: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else {
                exporting = false
                return
            }
            let includeMetadata = options.includesCaptureMetadata
            let encoding = options.encoding
            let saveTask = Task { @MainActor in
                defer {
                    cancellableExportTask = nil
                    exporting = false
                }
                do {
                    var snapshot: PhotoExportSnapshot
                    while true {
                        try await waitForWorkspaceRendering(renderingIsSuspended)
                        let worker = Task { @MainActor in try await makeSnapshot() }
                        exportRenderTask = worker
                        do {
                            snapshot = try await withTaskCancellationHandler {
                                try await worker.value
                            } onCancel: { worker.cancel() }
                            exportRenderTask = nil
                            break
                        } catch {
                            exportRenderTask = nil
                            try Task.checkCancellation()
                            if worker.isCancelled || renderingIsSuspended() { continue }
                            throw error
                        }
                    }
                    try Task.checkCancellation()
                    let completedSnapshot = snapshot
                    let encoder = Task.detached(priority: .userInitiated) {
                        switch encoding {
                        case .heic(let quality):
                            try completedSnapshot.writeHDRHEIC(to: url, includeCaptureMetadata: includeMetadata, quality: quality)
                        case .adaptiveHEIC(let quality):
                            try completedSnapshot.writeAdaptiveHEIC(to: url, includeCaptureMetadata: includeMetadata, quality: quality)
                        case .jpeg(let quality):
                            try completedSnapshot.writeJPEG(to: url, includeCaptureMetadata: includeMetadata, quality: quality)
                        case .png(let compression):
                            try completedSnapshot.writePNG(to: url, includeCaptureMetadata: includeMetadata, compression: compression)
                        case .hdrPNG(let compression):
                            try completedSnapshot.writePNG(to: url, includeCaptureMetadata: includeMetadata,
                                                  compression: compression, hdr: true)
                        case .psd:
                            try completedSnapshot.writePSD(to: url, includeCaptureMetadata: includeMetadata)
                        }
                    }
                    try await withTaskCancellationHandler {
                        try await encoder.value
                    } onCancel: {
                        encoder.cancel()
                    }
                } catch is CancellationError {
                    return
                } catch {
                    exportError = error.localizedDescription
                }
            }
            cancellableExportTask = saveTask
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: complete)
        } else {
            panel.begin(completionHandler: complete)
        }
    }

    @ViewBuilder
    private var poseLimbPicker: some View {
        let available = VRMLimbPose.Limb.allCases.filter(vrm.supportsLimbPose)
        if !available.isEmpty {
            Picker("拖动摆姿", selection: Binding(get: { poseLimb }, set: { target in
                guard poseLimb != target else { return }
                scene.edit("选择摆姿部位") { vrm.selectPoseLimb(target) }
            })) {
                Text("关闭").tag(VRMLimbPose.Limb?.none)
                ForEach(available) { limb in Text(limb.label).tag(Optional(limb)) }
            }
            .pickerStyle(.menu)
            .disabled(isSelectingOnPhoto)
            .help("选择手腕或腿，再拖动画面中的手腕、脚踝或膝盖。")
        }
    }

    private func setFocusPicking(_ active: Bool) {
        if active {
            isPickingFocus = true
            pickKeyboard.takeFocus(restoringOnRelease: true)
        } else {
            cancelFocusPick()
        }
    }

    private func cancelFocusPick() {
        clearFocusPick()
        pickKeyboard.releaseFocus()
    }

    private func clearFocusPick() {
        focusTask?.cancel()
        focusTask = nil
        isPickingFocus = false
        rejectedFocus = false
    }

    private func pickFocus(at point: SIMD2<Double>, frame: PhotoBackground.Frame?, revision: PhotoPreviewDelivery.Revision,
                           announces: Bool = false) {
        guard focusTask == nil else { return }
        let rejection = "此处无法对焦。请选择另一处可见表面。"
        guard let frame else {
            rejectedFocus = true
            if announces { PhotoKeyboardPickCommand.announce(rejection) }
            return
        }
        rejectedFocus = false
        focusTask = Task {
            let focused = await delivery.focus(at: point, in: frame, for: revision, scene: scene, photography: photography, vrm: vrm)
            guard !Task.isCancelled else { return }
            focusTask = nil
            if focused { cancelFocusPick() } else { rejectedFocus = true }
            if announces { PhotoKeyboardPickCommand.announce(focused ? "已对焦" : rejection) }
        }
    }

    /// Everything a click or the keyboard picks on the photo goes through here, so the keyboard cursor
    /// picks exactly what a click at its location would. Returns what VoiceOver reads after a keyboard pick.
    @discardableResult
    private func pickOnPhoto(_ pick: PhotoPick, at location: CGPoint, size: CGSize, image: PhotoPaneContent,
                             focusFrame: PhotoBackground.Frame?, revision: PhotoPreviewDelivery.Revision,
                             fromKeyboard: Bool = false) -> String? {
        let (width, height) = (size.width, size.height)
        guard width > 0, height > 0 else { return nil }
        switch pick {
        case .receiver:
            guard isEditingReceiver else { return nil }
            let point: SIMD2<Double> = [min(1, max(0, location.x / width)), min(1, max(0, location.y / height))]
            let first = receiverDraft?.first == nil || receiverDraft?.second != nil
            if first {
                receiverDraft?.first = point
                receiverDraft?.second = nil
            } else {
                receiverDraft?.second = point
            }
            receiverDraft?.rejected = false
            return first ? "已选取选区第一个角" : "已选取选区对角"
        case .groundShadow:
            selectGroundShadowPoint([location.x / width, location.y / height])
            if let error = groundShadowDraft?.error { return error }
            return groundShadowDraft?.shadow == nil ? "已选取接触点" : "已选取影点"
        case .focus:
            pickFocus(at: [location.x / width, location.y / height], frame: focusFrame, revision: revision,
                      announces: fromKeyboard)
            return nil // Focusing finishes later and announces its own result.
        case .reference:
            guard !isSelectingOnPhoto else { return nil }
            let point = SIMD2(Float(location.x / width), Float(location.y / height))
            if scene.edit("选择深度参考点", {
                photography.selectReference(at: point, previewWidth: image.width, previewHeight: image.height)
            }) == true {
                referenceMetres = nil
                return "已选取深度参考点"
            }
            return "参考点未改变。此处没有有效深度，或与当前参考点相同。"
        }
    }

    /// Moves the keyboard cursor in photo points, kept on the photo. The first move only shows it in the
    /// middle of the photo, so the key that reveals it does not also move it.
    private func moveKeyboardCursor(by delta: CGSize, size: CGSize) -> Bool {
        guard photoPick != nil, size.width > 0, size.height > 0 else { return false }
        var location = keyboardCursor.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            ?? CGPoint(x: size.width / 2, y: size.height / 2)
        if keyboardCursor != nil {
            location.x += delta.width
            location.y += delta.height
        }
        // Half a point inside the far edges, where a click still lands on the photo.
        location.x = min(max(location.x, 0), size.width - 0.5)
        location.y = min(max(location.y, 0), size.height - 0.5)
        keyboardCursor = [location.x / size.width, location.y / size.height]
        return true
    }

    private func pickAtKeyboardCursor(size: CGSize, reveal: Bool, image: PhotoPaneContent, focusFrame: PhotoBackground.Frame?,
                                      revision: PhotoPreviewDelivery.Revision) -> Bool {
        guard let pick = photoPick else { return false }
        guard let keyboardCursor else { return reveal && moveKeyboardCursor(by: .zero, size: size) }
        let location = CGPoint(x: keyboardCursor.x * size.width, y: keyboardCursor.y * size.height)
        if let result = pickOnPhoto(pick, at: location, size: size, image: image, focusFrame: focusFrame,
                                    revision: revision, fromKeyboard: true) {
            PhotoKeyboardPickCommand.announce(result)
        }
        return true
    }

    /// Esc does what the mode's own 取消 does; with only the depth reference to pick, it hides the cursor.
    private func cancelKeyboardPick() -> Bool {
        guard let pick = photoPick else { return false }
        switch pick {
        case .receiver: receiverDraft = nil
        case .groundShadow: groundShadowDraft = nil
        case .focus: cancelFocusPick()
        case .reference:
            guard keyboardCursor != nil else { return false }
        }
        keyboardCursor = nil
        return true
    }

    private var keyboardPickLabel: String {
        switch photoPick {
        case .receiver: "局部接收面选区"
        case .groundShadow: "地面投影校正选点"
        case .focus: "点按对焦"
        case .reference, nil: "深度参考点选取"
        }
    }

    private var keyboardPickHelp: String {
        let instruction = switch photoPick {
        case .receiver: "在照片上点选对角两点，或拖动选框。"
        case .groundShadow: groundShadowDraft?.contact == nil ? "在接收面内点选物体与地面的接触点。" : "在接收面内点选同一物体的地面影点。"
        case .focus: "点按摄影画面中的可见表面对焦，按 Esc 取消。"
        case .reference, nil: "点选前景或背景的表面内部，作为深度参考点。"
        }
        return instruction + PhotoKeyboardPickCommand.hint
    }

    /// A rendered frame is presented from its Metal buffer (BB-D28). The photo itself, and any frame without a
    /// buffer on the presentation device, is drawn as a CGImage as before.
    @ViewBuilder
    private func shownImage(_ content: PhotoPaneContent) -> some View {
        if case .frame(let frame, let hdr) = content, PhotoFrameView.canPresent(frame) {
            PhotoFrameView(frame: frame, hdr: hdr)
        } else {
            Image(decorative: content.image, scale: 1)
                .allowedDynamicRange(photography.isHDREnabled ? .high : .standard)
                .resizable()
        }
    }

    private func photoFrame(_ image: PhotoPaneContent, sourceSize: PhotoPreviewSize, poseCamera: PhotoCameraGeometry?,
                            photographDepth: PhotoDepthSnapshot?, revision: PhotoPreviewDelivery.Revision,
                            focusFrame: PhotoBackground.Frame?) -> some View {
        let screenScale = displayScale
        return GeometryReader { geometry in
            let fitted = sourceSize.fitted(in: geometry.size)
            let (width, height) = (fitted.width, fitted.height)
            let photo = ZStack(alignment: .topLeading) {
                shownImage(image)
                    .frame(width: width, height: height)
                if isEditingReceiver {
                    receiverOutline(width: width, height: height)
                        .allowsHitTesting(false)
                } else if isEditingGroundShadow {
                    groundShadowOutline(width: width, height: height)
                        .allowsHitTesting(false)
                } else if let reference = photography.reference {
                    Circle()
                        .strokeBorder(.white, lineWidth: 2)
                        .frame(width: 12, height: 12)
                        .shadow(radius: 2)
                        .position(x: CGFloat(reference.point.x) * width, y: CGFloat(reference.point.y) * height)
                        .allowsHitTesting(false)
                }
                if let poseLimb, !isSelectingOnPhoto, !isPickingFocus, let poseCamera, let pose = vrm.limbPoseSnapshot(poseLimb) {
                    VRMLimbDragOverlay(scene: scene, snapshot: pose, camera: poseCamera, width: width, height: height,
                                       photographDepth: photographDepth)
                        .id(poseLimb)
                }
                if photoPick != nil, let keyboardCursor {
                    PhotoKeyboardPickMark()
                        .position(x: keyboardCursor.x * width, y: keyboardCursor.y * height)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
            let size = CGSize(width: width, height: height)
            let tap = { (pick: PhotoPick) in
                SpatialTapGesture().onEnded { event in
                    pickOnPhoto(pick, at: event.location, size: size, image: image, focusFrame: focusFrame, revision: revision)
                }
            }
            ZStack(alignment: .topLeading) {
                // Outside the branches below, so switching picks keeps this view and its keyboard focus.
                PhotoPickKeyboard(
                    controller: pickKeyboard, isActive: photoPick != nil, label: keyboardPickLabel,
                    help: keyboardPickHelp,
                    value: photoPick != nil ? keyboardCursor.map(PhotoKeyboardPickCommand.position) ?? "" : "",
                    move: { delta, size in moveKeyboardCursor(by: delta, size: size) },
                    pick: { size, reveal in
                        pickAtKeyboardCursor(size: size, reveal: reveal, image: image, focusFrame: focusFrame, revision: revision)
                    },
                    cancel: cancelKeyboardPick,
                    focusLost: {
                        keyboardCursor = nil
                        if isPickingFocus { clearFocusPick() }
                    })
                .frame(width: width, height: height)
                if isEditingReceiver {
                    photo.gesture(receiverSelection(size: size, image: image, focusFrame: focusFrame, revision: revision))
                } else if isEditingGroundShadow {
                    photo.gesture(tap(.groundShadow))
                } else if isPickingFocus {
                    photo.gesture(tap(.focus))
                } else if let poseLimb, vrm.supportsLimbPose(poseLimb) {
                    photo
                } else {
                    photo.gesture(tap(.reference), including: photography.needsDepthScale ? .all : .none)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            // A click on a photo that offers a pick gives it keyboard focus, as on the depth canvas.
            .simultaneousGesture(TapGesture().onEnded {
                if photoPick != nil, photoPick != .focus { pickKeyboard.takeFocus(restoringOnRelease: false) }
            }, including: photoPick != nil ? .all : .none)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .onGeometryChange(for: PhotoPreviewSize?.self) { proxy in
            sourceSize.windowPixels(in: proxy.size, displayScale: screenScale)
        } action: { size in
            windowPreviewSize = size
            if photography.isStudio { followStudioWindow(size) }
        }
        .onDisappear { studioWindowTask?.cancel() }
        .background(.black)
        .accessibilityLabel(isEditingReceiver ? "局部接收面选区" :
            isEditingGroundShadow ? "地面投影校正选点" : "固定机位照片预览")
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
                    if scene.edit("设置局部接收面", { photography.setShadowReceiver(receiver) }) == true {
                        receiverDraft = nil
                    } else {
                        receiverDraft?.rejected = true
                    }
                }
                .disabled(receiverDraft?.receiver == nil)
                Button("取消") { receiverDraft = nil }
                if photography.shadowReceiver != nil {
                    Button("移除接收面") {
                        guard isEditingReceiver, scene.edit("移除局部接收面", { photography.setShadowReceiver(nil) }) == true else { return }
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
        guard canEditReceiver, !isSelectingOnPhoto else { return }
        photoSelectionSource = photography.photoSourceRevision
        var draft = ReceiverDraft(photoID: photography.photoSourceRevision)
        if let receiver = photography.shadowReceiver {
            draft.first = receiver.lower
            draft.second = receiver.upper
            draft.heightText = String(receiver.height).replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
        }
        receiverDraft = draft
        // As the focus pick does, the photo takes keyboard focus so arrow keys can place the corners.
        pickKeyboard.takeFocus(restoringOnRelease: true)
    }

    @ViewBuilder
    private func receiverOutline(width: CGFloat, height: CGFloat) -> some View {
        if let first = receiverDraft?.first {
            if let second = receiverDraft?.second {
                receiverBounds(first, second, width: width, height: height)
            } else {
                Circle()
                    .strokeBorder(.white, lineWidth: 2)
                    .frame(width: 8, height: 8)
                    .position(x: first.x * width, y: first.y * height)
                    .shadow(color: .black, radius: 2)
            }
        }
    }

    private func receiverBounds(_ first: SIMD2<Double>, _ second: SIMD2<Double>, width: CGFloat, height: CGFloat) -> some View {
        Rectangle()
            .strokeBorder(.white, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
            .frame(width: abs(first.x - second.x) * width, height: abs(first.y - second.y) * height)
            .position(x: (first.x + second.x) * width / 2, y: (first.y + second.y) * height / 2)
            .shadow(color: .black, radius: 2)
    }

    private func receiverSelection(size: CGSize, image: PhotoPaneContent, focusFrame: PhotoBackground.Frame?,
                                   revision: PhotoPreviewDelivery.Revision) -> some Gesture {
        let (width, height) = (size.width, size.height)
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
                pickOnPhoto(.receiver, at: event.location, size: size, image: image, focusFrame: focusFrame, revision: revision)
            })
    }

    private func beginGroundShadowEdit() {
        guard canCalibrateGroundShadow, !isSelectingOnPhoto else { return }
        photoSelectionSource = photography.photoSourceRevision
        showsLightingControls = false
        groundShadowDraft = GroundShadowDraft(photoID: photography.photoSourceRevision)
        pickKeyboard.takeFocus(restoringOnRelease: true)
    }

    private func selectGroundShadowPoint(_ point: SIMD2<Double>) {
        guard isEditingGroundShadow, let receiver = photography.shadowReceiver else { return }
        guard receiver.contains(point) else {
            groundShadowDraft?.error = "请在局部接收面内取点。"
            return
        }
        groundShadowDraft?.error = nil
        if groundShadowDraft?.contact == nil || groundShadowDraft?.shadow != nil {
            groundShadowDraft?.contact = point
            groundShadowDraft?.shadow = nil
        } else if groundShadowDraft?.contact == point {
            groundShadowDraft?.error = "影点需要和接触点分开。"
        } else {
            groundShadowDraft?.shadow = point
        }
    }

    private var groundShadowControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            if groundShadowDraft?.contact == nil {
                Text("在接收面内点选物体与地面的接触点。")
            } else if groundShadowDraft?.shadow == nil {
                Text("在接收面内点选同一物体的地面影点。")
            }
            HStack {
                Button("应用投影校正") {
                    guard isEditingGroundShadow, let draft = groundShadowDraft,
                          let contact = draft.contact, let shadow = draft.shadow else { return }
                    if scene.edit("校正地面投影", { photography.applyGroundShadowDirection(from: contact, to: shadow) }) == true {
                        groundShadowDraft = nil
                    } else {
                        groundShadowDraft?.error = "无法用这两点校正，请重新选点。"
                    }
                }
                .disabled(groundShadowDraft?.shadow == nil)
                Button("取消") { groundShadowDraft = nil }
            }
            if let error = groundShadowDraft?.error {
                Text(error).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func groundShadowOutline(width: CGFloat, height: CGFloat) -> some View {
        if let receiver = photography.shadowReceiver {
            receiverBounds(receiver.lower, receiver.upper, width: width, height: height)
        }
        if let contact = groundShadowDraft?.contact {
            let start = CGPoint(x: contact.x * width, y: contact.y * height)
            if let shadow = groundShadowDraft?.shadow {
                let end = CGPoint(x: shadow.x * width, y: shadow.y * height)
                Path { line in
                    line.move(to: start)
                    line.addLine(to: end)
                }
                .stroke(.white, lineWidth: 2)
                .shadow(color: .black, radius: 2)
                Circle()
                    .strokeBorder(.white, lineWidth: 2)
                    .frame(width: 12, height: 12)
                    .position(end)
                    .shadow(color: .black, radius: 2)
            }
            Circle()
                .fill(.white)
                .frame(width: 8, height: 8)
                .position(start)
                .shadow(color: .black, radius: 2)
        }
    }
}

/// Lets `PhotoPreviewView` move keyboard focus to the photo's current key view, whichever view SwiftUI made.
@MainActor
final class PhotoPickKeyboardController {
    fileprivate weak var view: PhotoPickKeyboardView?

    /// `restoringOnRelease` gives focus back to the previous responder when the pick ends, as the focus pick does.
    func takeFocus(restoringOnRelease: Bool) { view?.takeFocus(restoringOnRelease: restoringOnRelease) }
    func releaseFocus() { view?.releaseFocus() }
}

private struct PhotoPickKeyboard: NSViewRepresentable {
    let controller: PhotoPickKeyboardController
    let isActive: Bool
    let label: String
    let help: String
    let value: String
    let move: (CGSize, CGSize) -> Bool
    let pick: (CGSize, Bool) -> Bool
    let cancel: () -> Bool
    let focusLost: () -> Void

    func makeNSView(context: Context) -> PhotoPickKeyboardView {
        let view = PhotoPickKeyboardView()
        controller.view = view
        return view
    }

    func updateNSView(_ view: PhotoPickKeyboardView, context: Context) {
        controller.view = view
        view.isActive = isActive
        view.setAccessibilityLabel(label)
        view.setAccessibilityHelp(help)
        if (view.accessibilityValue() as? String ?? "") != value {
            view.setAccessibilityValue(value)
            NSAccessibility.post(element: view, notification: .valueChanged)
        }
        view.move = move
        view.pick = pick
        view.cancel = cancel
        view.focusLost = focusLost
    }

    static func dismantleNSView(_ view: PhotoPickKeyboardView, coordinator: ()) {
        view.move = nil
        view.pick = nil
        view.cancel = nil
        view.focusLost = nil
    }
}

/// Keyboard focus for picking points on the photo. It accepts focus only while the photo offers a pick:
/// the focus pick, receiver corners, ground-shadow points or the depth reference.
final class PhotoPickKeyboardView: NSView {
    fileprivate var isActive = false
    fileprivate var move: ((CGSize, CGSize) -> Bool)?
    fileprivate var pick: ((CGSize, Bool) -> Bool)?
    fileprivate var cancel: (() -> Bool)?
    fileprivate var focusLost: (() -> Void)?
    private weak var previousResponder: NSResponder?
    private var takingFocus = false
    private var releasing = false

    override var acceptsFirstResponder: Bool { isActive || takingFocus }
    override var canBecomeKeyView: Bool { isActive }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // Holds keyboard focus only while picking, so VoiceOver then reads what the next click or key does.
    override func isAccessibilityElement() -> Bool { isActive }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    // As the 3D viewport does: with Full Keyboard Access, keyboard focus shows the system focus ring.
    override var focusRingMaskBounds: NSRect { NSApp?.isFullKeyboardAccessEnabled == true ? bounds : .zero }
    override func drawFocusRingMask() { bounds.fill() }

    func takeFocus(restoringOnRelease: Bool) {
        guard let window, window.firstResponder !== self else { return }
        let previous = window.firstResponder
        takingFocus = true
        defer { takingFocus = false }
        if window.makeFirstResponder(self) { previousResponder = restoringOnRelease ? previous : nil }
    }

    func releaseFocus() {
        let previous = previousResponder
        previousResponder = nil
        guard let window, window.firstResponder === self else { return }
        releasing = true
        defer { releasing = false }
        if !window.makeFirstResponder(previous) { window.makeFirstResponder(nil) }
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        previousResponder = nil
        if !releasing { focusLost?() }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard window?.firstResponder === self, isActive,
              let command = PhotoKeyboardPickCommand(event, spacePicks: true) else {
            super.keyDown(with: event)
            return
        }
        let handled = switch command {
        case .move(let delta): move?(delta, bounds.size) == true
        case .pick: event.isARepeat || pick?(bounds.size, true) == true
        case .cancel: cancel?() == true
        }
        if !handled { super.keyDown(with: event) }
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

    let scene: SceneState
    let photography: PhotoBackground
    let canCalibrateGroundShadow: Bool
    let sliderEditingChanged: (Bool) -> Void
    let startGroundShadowCalibration: () -> Void
    @State private var draft: PhotoLighting
    @State private var areaDraft: AreaDraft
    @State private var selection = PhotoLightSelection.key

    init(scene: SceneState, photography: PhotoBackground, lighting: PhotoLighting, canCalibrateGroundShadow: Bool,
         sliderEditingChanged: @escaping (Bool) -> Void, startGroundShadowCalibration: @escaping () -> Void) {
        self.scene = scene
        self.photography = photography
        self.canCalibrateGroundShadow = canCalibrateGroundShadow
        self.sliderEditingChanged = sliderEditingChanged
        self.startGroundShadowCalibration = startGroundShadowCalibration
        _draft = State(initialValue: lighting)
        _areaDraft = State(initialValue: AreaDraft(photography.keyLightArea))
    }

    var body: some View {
        let area = areaDraft.area
        VStack(alignment: .leading, spacing: 12) {
            Toggle(photography.isStudio ? "使用摄影棚灯光" : "使用照片估光", isOn: Binding(
                get: { photography.usesPhotoLighting },
                set: { enabled in scene.edit("切换摄影灯光") { photography.setPhotoLightingEnabled(enabled) } }
            ))
            if photography.photo != nil {
                Text("按主亮区初估相对方向与色调。")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("按地面投影校正主光", action: startGroundShadowCalibration)
                        .disabled(!canCalibrateGroundShadow)
                        .help(canCalibrateGroundShadow ? "点选物体的接触点和同一物体的地面影点。" : "先设置局部接收面并启用照片估光。")
                    if photography.photoLighting?.groundDirection != nil {
                        Button("清除地面校正") { scene.edit("清除地面校正") { photography.clearGroundShadowDirection() } }
                    }
                }
            }
            Toggle("透明膜投下阴影", isOn: Binding(
                get: { photography.usesMembraneShadows },
                set: { enabled in scene.edit("切换透明膜阴影") { photography.setMembraneShadowsEnabled(enabled) } }
            ))
            .disabled(!photography.usesPhotoLighting)
            Divider()
            PhotoLightList(scene: scene, photography: photography, selection: $selection)
            Divider()
            if case .light(let id) = selection, let light = photography.photoLighting?.lights.first(where: { $0.id == id }) {
                PhotoLightEditor(scene: scene, photography: photography, applied: light)
                    .id(id)
                    .disabled(!photography.usesPhotoLighting)
            } else {
                estimatedLightControls(area: area)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onChange(of: photography.photoLighting) { previous, lighting in
            guard let lighting else { return }
            // The list's on/off switches and the added lights are not part of this draft, and 应用 takes them as they
            // are: switching a light, or adding, editing or removing one, keeps the key and fill edits in progress (BX-21).
            var keyAndFillBefore = previous
            keyAndFillBefore?.lights = lighting.lights
            keyAndFillBefore?.keyEnabled = lighting.keyEnabled
            keyAndFillBefore?.fillEnabled = lighting.fillEnabled
            draft.lights = lighting.lights
            draft.keyEnabled = lighting.keyEnabled
            draft.fillEnabled = lighting.fillEnabled
            guard keyAndFillBefore != lighting else { return }
            var lightWithNewDirection = keyAndFillBefore
            lightWithNewDirection?.groundDirection = lighting.groundDirection
            if lightWithNewDirection == lighting {
                // A pending manual horizontal move must still override ground calibration on Apply.
                draft.groundDirection = draft.source.x == lighting.source.x ? lighting.groundDirection : nil
            } else {
                draft = lighting
            }
        }
        .onChange(of: photography.keyLightArea) {
            areaDraft = AreaDraft(photography.keyLightArea)
        }
    }

    // The estimated key and fill share one draft and one 应用 step, as before the light list.
    @ViewBuilder
    private func estimatedLightControls(area: PhotoKeyLightArea?) -> some View {
            Group {
              if selection == .key {
                Slider(value: Binding(
                    get: { draft.source.x },
                    set: {
                        draft.source.x = $0
                        let applied = photography.photoLighting
                        draft.groundDirection = applied?.source.x == $0 ? applied?.groundDirection : nil
                    }
                ), onEditingChanged: sliderEditingChanged) { Text(photography.isStudio ? "主光左右" : "主亮区左右") }
                .accessibilityValue(Self.fraction(draft.source.x))
                Slider(value: $draft.source.y, onEditingChanged: sliderEditingChanged) { Text(photography.isStudio ? "主光上下" : "主亮区上下") }
                    .accessibilityValue(Self.fraction(draft.source.y))
                LabeledContent("主光相对强度") {
                    TextField("主光相对强度", value: $draft.keyExposure, format: .number)
                        .labelsHidden()
                        .frame(width: 80)
                }
                ColorPicker("主光色调", selection: tint(\.keyColor), supportsOpacity: false)
              }
              if selection == .fill {
                ColorPicker("补光色调", selection: tint(\.fillColor), supportsOpacity: false)
              }
                Slider(value: $draft.fillFraction, onEditingChanged: sliderEditingChanged) { Text("补光配比") }
                    .accessibilityValue(Self.fraction(draft.fillFraction))
                LabeledContent("补光强度倍率") {
                    TextField("补光强度倍率", value: $draft.fillGain, format: .number)
                        .labelsHidden()
                        .frame(width: 80)
                }
                .help("1 保留当前补光，0 关闭补光。调整倍率时主光强度不变。")
              if selection == .key {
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
              }
                HStack {
                    Button(photography.isStudio ? "恢复默认灯光" : "还原初估") {
                        scene.edit("还原摄影灯光") { photography.resetPhotoLighting() }
                        if let lighting = photography.photoLighting { draft = lighting }
                        areaDraft = AreaDraft(photography.keyLightArea)
                    }
                    Spacer()
                    Button("应用") {
                        guard let area else { return }
                        scene.edit("调整摄影灯光") {
                            var applied = draft
                            applied.lights = photography.photoLighting?.lights ?? draft.lights
                            applied.keyEnabled = photography.photoLighting?.keyEnabled ?? draft.keyEnabled
                            applied.fillEnabled = photography.photoLighting?.fillEnabled ?? draft.fillEnabled
                            photography.setPhotoLighting(applied)
                            _ = photography.setKeyLightArea(area)
                        }
                        areaDraft = AreaDraft(photography.keyLightArea)
                    }
                    .disabled(area == nil || draft.clamped() == nil || (draft == photography.photoLighting && area == photography.keyLightArea))
                }
            }
            .disabled(!photography.usesPhotoLighting)
    }

    /// These sliders show no number, so VoiceOver reads their position as a percentage of the range.
    private static func fraction(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func tint(_ key: WritableKeyPath<PhotoLighting, SIMD3<Double>>) -> Binding<Color> {
        Binding {
            let color = draft[keyPath: key]
            return Color(.sRGB, red: color.x, green: color.y, blue: color.z)
        } set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.extendedSRGB) else { return }
            draft[keyPath: key] = [Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent)]
        }
    }
}

/// The pane's refresh button, or on the lighter tiers a split button that can also make the complete frame.
/// The pane's body runs for every new photo frame; compared by what it shows, the control is left alone then
/// instead of rebuilding its AppKit button (and re-laying out the window) on every frame. The actions reach live
/// models and view state, so an earlier copy of them stays correct.
private struct PhotoRefreshControl: View, Equatable {
    let model: ObjectIdentifier
    let photorealistic: Bool
    let standard: Bool
    let refresh: () -> Void
    let requestOutputSize: () -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.model == b.model && a.photorealistic == b.photorealistic && a.standard == b.standard
    }

    var body: some View {
        let title = photorealistic ? "重新渲染" : "更新预览"
        if standard {
            Button(title, systemImage: "arrow.clockwise", action: refresh)
        } else {
            Menu {
                Button("更新编辑预览", action: refresh)
                Button("生成完整画面", action: requestOutputSize)
            } label: {
                Label(title, systemImage: "arrow.clockwise")
            } primaryAction: {
                if photorealistic { requestOutputSize() } else { refresh() }
            }
        }
    }
}

extension View {
    /// Diagnostic builds record where this control is shown, so `--onscreen-ui-check` can click it as the user does:
    /// without an assistive client SwiftUI exposes no accessibility tree to find it by. Other builds leave it as is.
    @ViewBuilder
    func onscreenCheckFrame(_ name: String) -> some View {
        #if BALLOONBOX_OFFSCREEN
        background(OnscreenControlMarker(name: name))
        #else
        self
        #endif
    }
}
