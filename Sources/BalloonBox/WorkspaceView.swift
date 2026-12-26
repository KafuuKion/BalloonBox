import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct BalloonWorkspaceView: View {
    let documentOpenEvents: WorkspaceDocumentOpenEvents

    private enum ImportKind: Equatable {
        case model, balloon, roundOpen, vrm, vrmPhoto

        var contentTypes: [UTType] {
            switch self {
            case .model: [.usdz] + ["glb", "gltf"].compactMap { UTType(filenameExtension: $0, conformingTo: .data) }
            case .balloon: [.usdz]
            case .roundOpen: [.zip, .folder]
            case .vrm, .vrmPhoto: ["vrm", "glb"].compactMap { UTType(filenameExtension: $0, conformingTo: .data) }
            }
        }
    }

    @State private var state = SceneState()
    @State private var panelActions = WorkspacePanelActions(presets: .shared)
    @State private var panelAvailability = WorkspacePanelAvailability()
    @State private var photography = PhotoBackground()
    @State private var projectPreview = WorkspaceProjectPreview()
    private var vrm: VRMPhotoStage { state.vrm }
    @State private var filePickerVisible = false
    @State private var photoPickerVisible = false
    @State private var staticAssetCatalogVisible = false
    @State private var importKind: ImportKind = .model
    @State private var importError: String?
    @State private var sceneFileBusy = false
    @State private var initialDocument: SceneDocument?
    @State private var recovery = WorkspaceRecovery()
    @State private var sceneFileMessage: String?
    @State private var fileDrop = WorkspaceFileDrop()
    @State private var fileDropTargeted = false
    private var projectFile: SceneDocumentPanels.ProjectFile? { state.projectSession.file }
    @State private var photoExporting = false
    @State private var objectExportTask: Task<Void, Never>?
    @State private var objectExportRenderTask: Task<WorkspaceObjectExport.Result, Error>?
    @State private var objectExportIsWriting = false
    @State private var objectExportError: String?
    @State private var objectExportResult: WorkspaceObjectExport.Result?

    private var editingBusy: Bool {
        workspaceCommandsBusy || state.sceneHistory?.isLoadingImport == true || fileDrop.task != nil
    }

    private var workspaceCommandsBusy: Bool {
        recovery.isStarting || sceneFileBusy || photoPickerVisible || state.sceneHistory?.isHistoryNavigationBlocked == true ||
            (fileDrop.task != nil && state.sceneHistory?.isLoadingImport != true)
    }

    private static let systemOpenReadiness = Publishers.MergeMany(
        [NSWindow.didBecomeKeyNotification, NSWindow.didEndSheetNotification, NSApplication.didBecomeActiveNotification]
            .map { NotificationCenter.default.publisher(for: $0) }
    )

    private var canReceiveFileBatch: Bool {
        fileDrop.hasWindow && state.sceneHistory != nil && !editingBusy && !filePickerVisible &&
            !fileDrop.isReviewingDeparture && !staticAssetCatalogVisible && fileDrop.window?.attachedSheet == nil &&
            importError == nil && sceneFileMessage == nil
    }

    @ViewBuilder
    private var objectExportStatus: some View {
        if objectExportIsWriting {
            HStack {
                ProgressView("正在导出物体…").controlSize(.small)
                Button("取消") { objectExportTask?.cancel() }
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(8)
        }
    }

    private var penetratingPlacementChoices: [(id: UUID, title: String)] {
        state.workspaceRows.enumerated().compactMap { index, row in
            guard state.placementPenetrationIDs.contains(row.id), case .object(let object) = row else { return nil }
            return (object.id, "\(object.name) · 场景第\(index + 1)项")
        }
    }

    private func selectPenetratingPlacement(_ id: UUID) {
        guard state.placementPenetrationIDs.contains(id), state.listSelectionIDs != [id] else { return }
        state.edit("选择对象") { state.selectWorkspaceRows([id]) }
    }

    private func objectExportReport(_ result: WorkspaceObjectExport.Result) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(result.files.isEmpty && result.failed.isEmpty ? "没有物体可紧裁" : "物体导出结果")
                .font(.headline)
            Text("已导出 \(result.files.count) 个，跳过 \(result.skipped.count) 个，失败 \(result.failed.count) 个。")
            if !result.items.isEmpty {
                List(result.items, id: \.object.id) { item in
                    LabeledContent(item.object.name, value: item.file?.lastPathComponent
                        ?? item.failure ?? "当前画幅没有可见像素")
                }
            }
            if !result.skipped.isEmpty {
                Text("需要保留不可见物体的透明文件时，选择「整画幅」。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("完成") { objectExportResult = nil }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 440, minHeight: 270)
        // The report's only button also answers Esc, as a one-button sheet does.
        .onExitCommand { objectExportResult = nil }
    }

    private var fileDropWindow: some View {
        WorkspaceDropWindow(drop: fileDrop)
            .onReceive(Self.systemOpenReadiness) { _ in
                Task { @MainActor in updateFileReadiness() }
            }
    }

    /// The former window toolbar, floating over the viewport (BX-48): the scene toggle right of the traffic lights and
    /// the rest at the top right, as the toolbar placed them. Each group's own glass background moves the window.
    private var floatingButtonBar: some View {
        let chrome = panelActions.chrome
        return HStack(alignment: .center, spacing: 10) {
            WorkspaceGlassGroup {
                Button {
                    panelActions.toggle(.scene)
                } label: {
                    Label("场景层级", systemImage: "sidebar.left")
                }
                .help("显示或隐藏场景层级")
                .disabled(editingBusy)
            }
            WorkspaceWindowDragArea()
                .frame(minWidth: 44, maxWidth: .infinity)
                .frame(height: WorkspaceGlassGroupMetrics.height)
                .overlay {
                    Capsule().fill(.secondary.opacity(0.45)).frame(width: 34, height: 4)
                        .allowsHitTesting(false)
                }
                .help("拖动以移动窗口，双击按系统设置操作")
            if let progress = importProgress {
                WorkspaceGlassGroup { progress }
            }
            WorkspaceGlassGroup {
                if let history = state.sceneHistory {
                    ProjectHistoryButton(history: history, workspaceBusy: workspaceCommandsBusy || filePickerVisible)
                }
                projectFileMenu
                WorkspaceCameraViewsMenu(scene: state)
                    .disabled(editingBusy || filePickerVisible || (photography.showsPreview && !photography.isStudio))
                photographyMenu
                physicsToolbar
                WorkspaceLayoutMenu(actions: panelActions, presets: .shared)
                    .disabled(editingBusy || filePickerVisible)
                Button {
                    panelActions.toggle(.inspector)
                } label: {
                    Label("检查器", systemImage: "sidebar.right")
                }
                .help("显示或隐藏检查器")
                .disabled(editingBusy)
            }
        }
        .padding(.leading, chrome.titlebarLeading)
        .padding(.trailing, WorkspacePanelController.edgeInset)
        .padding(.top, max(4, chrome.titlebarCentre - WorkspaceGlassGroupMetrics.height / 2))
    }

    /// A long import or restore reports here, with the way to cancel it.
    private var importProgress: AnyView? {
        if let history = state.sceneHistory, history.isLoadingImport {
            return AnyView(HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                if let progress = history.importProgress {
                    Text(progress).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .help(progress)
                }
                Button("取消导入", systemImage: "xmark.circle") { history.cancelPendingImport() }
                    .help("正在载入文件。点按或使用⌘Z取消。")
            })
        } else if let progress = state.restoreProgress {
            return AnyView(HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(progress).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    .help(progress)
                Button(state.restoreCancelTitle, systemImage: "xmark.circle") { state.cancelPendingOpenBalloonFit() }
                    .help("取消正在进行的操作。再次打开或重新关联时会继续使用可用的拟合缓存。")
            })
        }
        return nil
    }

    /// Every way to add an object, in the scene panel's header (BX-48).
    private var addObjectMenu: some View {
        Menu {
            Button { state.edit("添加气球") { state.add(.balloon) } } label: {
                BalloonIcon.label("气球")
            }
            Button { state.edit("添加球体") { state.add(.sphere) } } label: {
                Label("球体", systemImage: SceneObject.Kind.sphere.symbol)
            }
            Button { state.edit("添加方块") { state.add(.box) } } label: {
                Label("方块", systemImage: SceneObject.Kind.box.symbol)
            }
            Divider()
            Button { chooseFile(.model) } label: {
                Label("导入3D物体…", systemImage: "square.and.arrow.down")
            }
            Button { chooseFile(.balloon) } label: {
                BalloonIcon.label("导入USDZ气球…")
            }
            Button { chooseFile(.roundOpen) } label: {
                BalloonIcon.label("导入充放气气球（Round v11、Donut、Treble）…")
            }
            Button("本机静态资产…", systemImage: "square.grid.2x2") { staticAssetCatalogVisible = true }
            Button("导入VRM人物…", systemImage: "person.crop.square") { chooseFile(.vrm) }
        } label: {
            Label("添加对象", systemImage: "plus")
        }
        .help("添加气球、预设物体，或导入3D物体、气球和人物")
    }

    private var photographyMenu: some View {
        Menu {
            Button("导入照片背景…", systemImage: "photo.badge.plus") { choosePhoto() }
            Button("导入VRM人物…", systemImage: "person.crop.square") { chooseFile(.vrmPhoto) }
            Toggle(photography.isStudio ? "显示场景摄影" : "显示固定机位预览", isOn: Binding(
                get: { photography.showsPreview },
                set: { visible in setPhotographyPreview(visible) }
            ))
            Toggle("HDR渲染", isOn: Binding(
                get: { photography.isHDREnabled },
                set: { value in state.edit("HDR渲染") { photography.setHDREnabled(value) } }
            ))
            Toggle("写实静帧", isOn: Binding(
                get: { photography.isPhotorealistic },
                set: { value in state.edit("写实静帧") { photography.setPhotorealistic(value) } }
            ))
            if let selected = state.selectedWorkspaceObjectRow, PhotoMaterialChoice.supports(selected.kind) {
                PhotoMaterialMenuPicker(scene: state, photography: photography, objectID: selected.id, kind: selected.kind,
                                        isBalloon: selected.isBalloon, usesCrystalDefault: selected.usesCrystalBalloonDefault)
            }
            if let missing = photography.unavailableDocumentPhotography, missing.resource.sha256 != nil {
                Button("重新关联照片原件…", systemImage: "link") {
                    Task { await relinkPhoto(missing) }
                }
            }
            if photography.photo != nil || photography.unavailableDocumentPhotography != nil {
                Button("移除照片背景", systemImage: "xmark") {
                    state.edit("移除照片背景") {
                        let continueScene = photography.showsPreview && (state.hasPhotographySet || !vrm.subjects.isEmpty)
                        photography.remove()
                        if continueScene { photography.presentScene(camera: state.editorCamera) }
                    }
                }
            }
            ForEach(vrm.unavailableDocumentAvatars.filter { $0.resource.sha256 != nil }, id: \.id) { missing in
                Button(SceneDocumentPanels.relinkAvatarTitle(missing, in: vrm), systemImage: "link") {
                    Task { await relinkAvatar(missing) }
                }
            }
            // One entry per missing motion file: relinking it restores everyone who saved that file.
            ForEach(vrm.unavailableMotionGroups, id: \.people[0].id) { group in
                Button(SceneDocumentPanels.relinkMotionTitle(group.file, people: group.people), systemImage: "link") {
                    Task { await relinkMotion(group.file, for: group.people[0].id) }
                }
            }
            // Like Edit > Delete, it acts on the selection and names it; the last person picked may not be the one in
            // view when several share the scene (BX-21).
            if vrm.activeID != nil {
                let selectedPerson = state.listSelectionIDs.count == 1
                    ? state.selection.flatMap { vrm.subjectIgnoringPose(withID: $0) } : nil
                Button(selectedPerson.map { "移除人物「\($0.name)」" } ?? "移除VRM人物",
                       systemImage: "person.crop.circle.badge.minus") {
                    if let id = selectedPerson?.id { state.sceneHistory?.removeSceneObject(id) }
                }
                .disabled(selectedPerson == nil)
            }
        } label: {
            Label("摄影", systemImage: "camera")
        }
        .disabled(editingBusy)
    }

    // The top status messages, solved separately from the body's long modifier chain.
    @ViewBuilder private var workspaceStatusOverlay: some View {
        let missing = state.unavailableResourceNames(photography: photography, avatarStage: vrm)
        let affectedIDs = vrm.anchorPenetrationActorIDs
        let affected = affectedIDs.isEmpty ? [] : vrm.subjects.filter { affectedIDs.contains($0.id) }
        let missingNames: String = missing.joined(separator: "、")
        let missingNote: String = photography.unavailableDocumentPhotography == nil
            ? "暂时无法读取「\(missingNames)」。可继续编辑、保存项目和导出，导出中不含缺失的内容。"
            : "暂时无法读取「\(missingNames)」。可继续编辑并保存项目。恢复背景照片后可导出照片。"
        VStack(spacing: 4) {
            if !missing.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(missingNote)
                    if let photo = photography.unavailableDocumentPhotography, let reason = photography.unavailablePhotoReason {
                        Text("照片「\(photo.resource.filename)」：\(reason)")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                .allowsHitTesting(false)
            }
            if let notice = state.physicsNotice {
                HStack {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .allowsHitTesting(false)
                    if !state.placementPenetrationIDs.isEmpty {
                        Menu("选择穿模物体") {
                            ForEach(penetratingPlacementChoices, id: \.id) { choice in
                                Button(choice.title) { selectPenetratingPlacement(choice.id) }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(editingBusy)
                    }
                }
                .font(.callout)
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                .allowsHitTesting(!state.placementPenetrationIDs.isEmpty)
            }
            if !affected.isEmpty {
                let names = affected.map(\.name).joined(separator: "、")
                Label("「\(names)」的锚点与人物碰撞体重叠。", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .allowsHitTesting(false)
            }
        }
        .padding(8)
    }

    // Kept out of the body expression so the type checker solves the panel tree in reasonable time.
    private var inspectorPanel: some View {
        WorkspaceEditingPane(availability: panelAvailability) { _ in
            ObjectInspector(state: state, photography: photography)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var sceneListPanel: some View {
        SceneObjectList(state: state, relink: { record in
            Task { await relinkResource(record) }
        }, relinkAvatar: { record in
            Task { await relinkAvatar(record) }
        }, relinkMotion: { file, id in
            Task { await relinkMotion(file, for: id) }
        }, availability: panelAvailability, addMenu: AnyView(addObjectMenu), export: exportObjects)
    }

    private var viewportPanel: some View {
        WorkspaceEditingPane(availability: panelAvailability) { canEdit in
            WorkspaceViewport(scene: state, photography: photography, vrm: vrm, projectPreview: projectPreview,
                              navigationEnabled: canEdit, isRenderingSuspended: fileDrop.isRenderingSuspended,
                              renderingIsSuspended: { fileDrop.isRenderingSuspended },
                              exporting: $photoExporting)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: fileDrop.isRenderingSuspended) { _, suspended in
                    if suspended { objectExportRenderTask?.cancel() }
                }
        }
    }

    // The body is split into stages so each modifier chain type-checks in reasonable time.
    private var workspaceStage: some View {
        WorkspacePanels(
            actions: panelActions,
            sceneList: sceneListPanel,
            viewport: viewportPanel,
            inspector: inspectorPanel
        )
        .onChange(of: !editingBusy && !filePickerVisible, initial: true) { _, canEdit in
            panelAvailability.canEdit = canEdit
        }
        .onChange(of: objectExportTask == nil && !editingBusy, initial: true) { _, canExport in
            panelAvailability.canExport = canExport
        }
        .onChange(of: !workspaceCommandsBusy && !filePickerVisible, initial: true) { _, available in
            fileDrop.editScene = available ? state : nil
        }
        .onChange(of: !editingBusy && !filePickerVisible, initial: true) { _, available in
            fileDrop.focusPanels = available ? panelActions : nil
            documentOpenEvents.refreshWorkspaceMenus()
        }
        .onChange(of: canPerformProjectCommands, initial: true) { _, available in
            fileDrop.projectFileActions = available ? projectSaveActions : nil
            documentOpenEvents.refreshWorkspaceMenus()
        }
        .onChange(of: fileDrop.isWorkspaceKey, initial: true) { _, _ in
            documentOpenEvents.refreshWorkspaceMenus()
        }
        .disabled(editingBusy)
        .background(fileDropWindow)
        .onDrop(of: [.fileURL], isTargeted: $fileDropTargeted, perform: receiveDroppedFiles)
        .overlay {
            if fileDropTargeted && canReceiveFileBatch {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(5)
                    .allowsHitTesting(false)
            }
        }
        // Messages keep to the viewport between the floating panels and below the button bar.
        .overlay(alignment: .top) {
            workspaceStatusOverlay
                .padding(.top, WorkspacePanelController.topInset - 8)
                .padding(.leading, panelActions.chrome.leading)
                .padding(.trailing, panelActions.chrome.trailing)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 0) {
                if let message = recovery.message {
                    Text(message)
                        .font(.callout)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .allowsHitTesting(false)
                }
                if let message = state.sceneHistory?.lastErrorMessage {
                    Text(message)
                        .font(.callout)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .allowsHitTesting(false)
                }
                droppedUSDZChoices
                objectExportStatus
            }
            .padding(.leading, panelActions.chrome.bottomLeading)
            .padding(.trailing, panelActions.chrome.bottomTrailing)
        }
        .overlay(alignment: .top) { floatingButtonBar }
        .sheet(item: $objectExportResult) { result in
            objectExportReport(result)
        }
        .alert("无法导出物体", isPresented: Binding(get: { objectExportError != nil }, set: {
            if !$0 { objectExportError = nil }
        })) {
            Button("好", role: .cancel) { objectExportError = nil }
        } message: {
            Text(objectExportError ?? "")
        }

        .onAppear {
            state.installActionHistory(photography: photography, panels: panelActions, preferences: .standard)
            panelActions.sceneHistory = state.sceneHistory
            fileDrop.prepareDeparture = prepareWorkspaceDeparture
            state.setWorkspaceHidden(fileDrop.isRenderingSuspended)
            fileDrop.onWorkspaceVisibilityChange = { hidden in
                state.setWorkspaceHidden(hidden)
                if hidden { checkpointOnHide() }
            }
            documentOpenEvents.workspace = fileDrop
            Task { @MainActor in documentOpenEvents.refreshWorkspaceMenus() }
            if recovery.beginStartup() {
                Task { @MainActor in await restoreWorkspaceAtStartup() }
            }
        }
        .onChange(of: documentOpenEvents.pendingBatchCount) { drainSystemOpenQueue() }
        .onChange(of: canReceiveFileBatch) { updateFileReadiness() }
        .onChange(of: state.sceneHistory?.recoveryRevision) { old, _ in
            if old != nil {
                recovery.hasWorkspaceEdits = true
                requestRecoveryCheckpoint()
            }
        }
        .onChange(of: state.inflationCompletionRevision) {
            if workspaceHasCommittedContents { requestRecoveryCheckpoint() }
        }
        .onChange(of: canCheckpointWorkspace) { _, ready in
            if ready { scheduleRecoveryCheckpoint() }
        }
        .onDisappear {
            if documentOpenEvents.workspace === fileDrop { documentOpenEvents.workspace = nil }
            fileDrop.prepareDeparture = nil
            fileDrop.projectFileActions = nil
            fileDrop.editScene = nil
            fileDrop.focusPanels = nil
            fileDrop.onWorkspaceVisibilityChange = nil
            recovery.cancelScheduled()
            fileDrop.task?.cancel()
            state.sceneHistory?.cancelPendingImport()
        }
    }

    var body: some View {
        // No title bar or toolbar: the viewport takes the whole window and the controls float over it (BX-48).
        workspaceStage
        .ignoresSafeArea()
        .fileImporter(isPresented: $filePickerVisible, allowedContentTypes: importKind.contentTypes) { result in
            handleFileImport(result)
        }
        .alert("无法导入文件", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("好", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        .sheet(isPresented: $staticAssetCatalogVisible) {
            StaticAssetCatalogSheet { asset in
                guard let history = state.sceneHistory else { throw PhotoCheckError("当前工作区还未就绪。") }
                _ = try await history.importCatalogModel(asset)
            }
        }
        .alert("场景文件", isPresented: Binding(
            get: { sceneFileMessage != nil },
            set: { if !$0 { sceneFileMessage = nil } }
        )) {
            Button("好", role: .cancel) { sceneFileMessage = nil }
        } message: {
            Text(sceneFileMessage ?? "")
        }
        .background {
            if !fileDrop.isRenderingSuspended { SimulationClock(state: state) }
        }
    }

    private func choosePhoto() {
        guard !editingBusy, !filePickerVisible else { return }
        photoPickerVisible = true
        let panel = NSOpenPanel()
        panel.title = "导入照片背景"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let adjustCamera = NSButton(checkboxWithTitle: "按照片EXIF调整相机", target: nil, action: nil)
        adjustCamera.state = .on
        adjustCamera.toolTip = "普通照片使用可核对的拍摄参数，BalloonBox成品使用导出时记录的取景。"
        adjustCamera.sizeToFit()
        panel.accessoryView = adjustCamera
        panel.isAccessoryViewDisclosed = true
        let complete: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            defer { photoPickerVisible = false }
            guard response == .OK, let url = panel.url else { return }
            state.sceneHistory?.startPhotoImport(from: url, applyCameraExif: adjustCamera.state == .on) { error in
                importError = error.localizedDescription
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: complete)
        } else {
            panel.begin(completionHandler: complete)
        }
    }

    private func handleFileImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            switch importKind {
            case .model, .balloon:
                let asBalloon = importKind == .balloon
                state.sceneHistory?.startModelImport(asBalloon ? "导入USDZ气球" : "导入3D物体", from: url, asBalloon: asBalloon) { error in
                    importError = error.localizedDescription
                }
            case .roundOpen:
                state.sceneHistory?.startRoundOpenImport(from: url) { error in
                    importError = error.localizedDescription
                }
            case .vrm, .vrmPhoto:
                state.sceneHistory?.startVRMImport(from: url, showPhotography: importKind == .vrmPhoto) { error in
                    importError = error.localizedDescription
                }
            }
        case .failure(let error):
            if (error as NSError).domain != NSCocoaErrorDomain || (error as NSError).code != NSUserCancelledError {
                importError = error.localizedDescription
            }
        }
    }

    private func chooseFile(_ kind: ImportKind) {
        guard !editingBusy else { return }
        importKind = kind
        filePickerVisible = true
    }

    private var projectFileMenu: some View {
        Menu {
            Button("新建项目", systemImage: "doc.badge.plus") { Task { await newScene() } }
            Button("打开项目…", systemImage: "folder") { Task { await openScene() } }
            Button("保存项目", systemImage: "square.and.arrow.down") { Task { await saveScene() } }
            Button("另存项目…", systemImage: "square.and.arrow.down.on.square") { Task { await saveScene(choosingFile: true) } }
            Button("从文件夹恢复原件…", systemImage: "folder") { Task { await recoverModelOriginals() } }
            Button("重新载入当前项目", systemImage: "arrow.clockwise") { Task { await openScene(reloadingCurrent: true) } }
                .disabled(projectFile == nil)
            Button("在 Finder 中显示当前项目", systemImage: "folder") { revealCurrentProject() }
                .disabled(projectFile == nil)
        } label: {
            Label("场景文件", systemImage: "doc")
        }
        .disabled(editingBusy || filePickerVisible)
    }

    private func revealCurrentProject() {
        guard let projectFile else { return }
        guard let url = projectFile.finderRevealURL else {
            sceneFileMessage = "无法定位「\(projectFile.url.lastPathComponent)」。原位置的文件已移动、删除或更换。"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private var canPerformProjectCommands: Bool {
        !editingBusy && !filePickerVisible && !staticAssetCatalogVisible && fileDrop.window?.attachedSheet == nil
    }

    private var projectSaveActions: WorkspaceProjectSaveActions {
        WorkspaceProjectSaveActions(new: { Task { await newScene() } },
                                           open: { Task { await openScene() } },
                                           save: { Task { await saveScene() } },
                                           saveAs: { Task { await saveScene(choosingFile: true) } },
                                           importOpenBalloon: { chooseFile(.roundOpen) },
                                           importPhoto: { choosePhoto() },
                                           importModel: { chooseFile(.model) },
                                           addBalloon: { state.edit("添加气球") { state.add(.balloon) } },
                                           togglePhotography: { setPhotographyPreview(!photography.showsPreview) })
    }

    private func setPhotographyPreview(_ visible: Bool) {
        state.edit("切换摄影预览") {
            if visible { photography.presentScene(camera: state.editorCamera) }
            else { photography.showsPreview = false }
        }
    }

    /// ⌘S writes over this window's project file; ⇧⌘S, or a file that can no longer take the save, opens the panel.
    private func saveScene(choosingFile: Bool = false) async {
        guard !editingBusy else { return }
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }
        _ = await writeCurrentProject(choosingFile: choosingFile)
    }

    private var canCheckpointWorkspace: Bool {
        !editingBusy && !fileDrop.isReviewingDeparture && state.sceneHistory?.hasUncommittedGesture != true
    }

    private var workspaceHasCommittedContents: Bool {
        recovery.restoredProject || recovery.hasWorkspaceEdits || (state.sceneHistory?.recoveryRevision ?? 0) > 0
    }

    private func requestRecoveryCheckpoint() {
        guard !recovery.isStarting else { return }
        recovery.needsCheckpoint = true
        scheduleRecoveryCheckpoint()
    }

    private func scheduleRecoveryCheckpoint() {
        guard canCheckpointWorkspace else { return }
        recovery.schedule {
            guard canCheckpointWorkspace else { return }
            await updateRecoveryCheckpoint()
        }
    }

    private func checkpointOnHide() {
        requestRecoveryCheckpoint()
        recovery.cancelScheduled()
        guard !editingBusy, !fileDrop.isReviewingDeparture else { return }
        Task { @MainActor in
            guard !editingBusy, !fileDrop.isReviewingDeparture else { return }
            EditsInProgress.commit()
            state.sceneHistory?.finishGesture()
            await updateRecoveryCheckpoint()
        }
    }

    private func updateRecoveryCheckpoint(duringDocumentOperation: Bool = false) async {
        do {
            try await recovery.flush {
                guard duringDocumentOperation || canCheckpointWorkspace else { return nil }
                recovery.needsCheckpoint = false
                return try makeRecoverySnapshot()
            }
        } catch is CancellationError {
            return
        } catch {
            recovery.reportWriteFailure(error)
        }
    }

    private func makeRecoverySnapshot(includingFreshProject: Bool = false) throws -> WorkspaceRecovery.Snapshot? {
        // Layout initialization and the simulation clock may advance even if a failed or deferred
        // startup restore left the user on the untouched default workspace.
        guard includingFreshProject || workspaceHasCommittedContents else { return nil }
        let session = state.projectSession
        let document = try state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout)
        let comparison = vrm.playingMotionIDs.isEmpty ? document
            : try state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout, holdingPlayback: true)
        let baseline = session.savedDocument ?? (projectFile == nil ? initialDocument : nil)
        let hasChanges = baseline.map { !comparison.hasSameSavedContents(as: $0) } ?? true
        let record = WorkspaceRecoveryRecord(target: projectFile?.recoveryLocation, embedPhoto: session.embedPhoto,
                                             compressed: session.compressed, hasUnsavedChanges: hasChanges,
                                             document: projectFile == nil && !hasChanges ? nil : document)
        return WorkspaceRecovery.Snapshot(record: record, original: session.embeddedOriginal(of: document.photography),
                                          capturePhoto: photography.photo != nil)
    }

    private func restoreWorkspaceAtStartup() async {
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            updateFileReadiness()
        }
        initialDocument = try? state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout)
        do {
            guard let restored = try await recovery.store.read() else {
                recovery.finishStartup()
                return
            }
            let record = restored.record
            guard record.hasUnsavedChanges || !documentOpenEvents.hasPendingProject else {
                recovery.finishStartup(previous: record)
                return
            }
            var file = record.target.map { SceneDocumentPanels.ProjectFile(recovering: $0) }
            let originalMatches = file?.matchesRecoveredVersion == true
            var project: SceneProjectFile?
            var diskProblem: String?
            if let located = file, !record.hasUnsavedChanges {
                do {
                    let current = SceneDocumentPanels.ProjectFile(located.url)
                    project = try await SceneProjectFile.load(from: current.url)
                    guard current.matchesRecoveredVersion else {
                        throw ProjectAttachmentArchive.ArchiveError.destinationChanged
                    }
                    file = current
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    project = nil
                    diskProblem = error.localizedDescription
                }
            }
            let useRecovery = project == nil && record.document != nil
            if let document = record.document, useRecovery {
                project = SceneProjectFile(document: document, originalPhoto: restored.original,
                                           isCompressed: record.compressed, preview: nil)
                if diskProblem != nil, let target = record.target {
                    file = SceneDocumentPanels.ProjectFile(recovering: target, allowSavingInPlace: false)
                }
            }
            guard let project else {
                if file != nil {
                    throw PhotoCheckError(diskProblem ?? "原项目已移动、更换或无法读取。")
                }
                recovery.finishStartup(previous: record)
                return
            }
            do {
                let background = try await prepareProjectPhotography(project, recovering: useRecovery)
                try await openSceneContents(project, background: background, projectURL: file?.url)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard !useRecovery, let document = record.document else { throw error }
                diskProblem = error.localizedDescription
                file = record.target.map { SceneDocumentPanels.ProjectFile(recovering: $0, allowSavingInPlace: false) }
                let fallback = SceneProjectFile(document: document, originalPhoto: restored.original,
                                                isCompressed: record.compressed, preview: nil)
                let background = try await prepareProjectPhotography(fallback, recovering: true)
                try await openSceneContents(fallback, background: background, projectURL: file?.url)
                state.projectSession.rememberEmbeddedOriginal(fallback.originalPhoto, of: fallback.document.photography)
            }
            let session = state.projectSession
            let readLatestOriginal = !useRecovery && diskProblem == nil
            let saved = if readLatestOriginal {
                try? state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout)
            } else {
                nil as SceneDocument?
            }
            session.rememberRecovery(file, savedDocument: saved,
                                     embedPhoto: readLatestOriginal ? project.originalPhoto != nil : record.embedPhoto,
                                     compressed: readLatestOriginal ? project.isCompressed : record.compressed)
            if diskProblem == nil { session.rememberEmbeddedOriginal(project.originalPhoto, of: project.document.photography) }
            var warnings: [String] = []
            if let file, useRecovery && !originalMatches || diskProblem != nil {
                warnings.append("已从自动暂存恢复「\(file.url.lastPathComponent)」。原项目已更改或无法读取，请先确认保存位置。")
            }
            if (useRecovery || diskProblem != nil), let problem = restored.attachmentProblem {
                warnings.append("自动暂存的背景原图无法读取。\(problem)")
            }
            recovery.finishStartup(previous: record, warning: warnings.isEmpty ? nil : warnings.joined(separator: "\n"),
                                   restoredProject: true)
            if readLatestOriginal && !originalMatches { requestRecoveryCheckpoint() }
        } catch {
            recovery.finishStartup(warning: "无法自动恢复上次打开的项目。暂存文件已保留。\n\(error.localizedDescription)\n\(recovery.store.checkpointURL.path)")
        }
    }

    private func prepareWorkspaceDeparture() async -> Bool {
        guard let window = fileDrop.window else { return false }
        // A dialog in this window is answered first. Show it rather than refusing without a word.
        func showOpenDialog() -> Bool {
            guard window.attachedSheet != nil || filePickerVisible || photoPickerVisible else { return false }
            fileDrop.showWorkspace()
            NSSound.beep()
            return true
        }
        if showOpenDialog() { return false }
        if let batch = fileDrop.task {
            fileDrop.showWorkspace()
            let response = await fileDrop.ask("要停止处理拖入的文件吗？",
                                              message: "关闭工作区或退出前，需要先停止处理。尚未处理的文件不会导入，已导入的内容保留在项目中。",
                                              buttons: ["停止处理", "取消"])
            guard response == .alertFirstButtonReturn else { return false }
            if fileDrop.task == batch {
                batch.cancel()
                state.sceneHistory?.cancelPendingImport()
                await batch.value
            }
        } else if let history = state.sceneHistory, history.isLoadingImport {
            fileDrop.showWorkspace()
            let response = await fileDrop.ask("要停止正在进行的导入吗？",
                                              message: "关闭工作区或退出前，需要先停止载入文件。",
                                              buttons: ["停止导入", "取消"])
            guard response == .alertFirstButtonReturn else { return false }
            history.cancelPendingImport()
        }
        guard !Task.isCancelled, !showOpenDialog() else { return false }
        guard !editingBusy else {
            fileDrop.showWorkspace()
            sceneFileMessage = "请等待正在进行的项目操作完成，再关闭工作区或退出。"
            return false
        }
        guard objectExportTask == nil else {
            fileDrop.showWorkspace()
            sceneFileMessage = "请等待物体导出结束，或在导出进度条旁取消。导出结束后再关闭工作区或退出。"
            return false
        }
        guard !photoExporting else {
            fileDrop.showWorkspace()
            sceneFileMessage = "请等待照片保存结束，或打开摄影预览并点「取消保存」。保存结束后再关闭工作区或退出。"
            return false
        }
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }
        recovery.cancelScheduled()
        EditsInProgress.commit()
        state.sceneHistory?.finishGesture()
        let hasPendingModels = !state.projectSession.modelsNeedingRole.isEmpty
        var recoveryError: Error?
        if !hasPendingModels {
            do {
                try await recovery.flush { try makeRecoverySnapshot() }
                return true
            } catch is CancellationError {
                return false
            } catch {
                recovery.reportWriteFailure(error)
                recoveryError = error
            }
        }
        fileDrop.showWorkspace()
        let message = hasPendingModels
            ? "请先选定模型类型，BalloonBox会自动暂存当前项目。也可放弃未保存的更改与待定模型。"
            : "无法自动暂存当前项目。可保存为正式项目，或放弃未保存的更改后退出。\n\(recoveryError?.localizedDescription ?? "")"
        let title = hasPendingModels ? "处理待导入的模型？" : "保存当前项目？"
        let response = await fileDrop.ask(title, message: message,
                                          buttons: [hasPendingModels ? "选择模型类型…" : "保存", "不保存", "取消"])
        guard !Task.isCancelled else { return false }
        switch response {
        case .alertFirstButtonReturn:
            do {
                guard hasPendingModels else { return await writeCurrentProject(choosingFile: false) }
                try await resolvePendingModelRolesBeforeOpeningProject(message: "请选定导入方式，或取消导入此模型，然后继续暂存。")
                try await recovery.flush { try makeRecoverySnapshot() }
                return true
            } catch is CancellationError {
                return false
            } catch {
                sceneFileMessage = error.localizedDescription
                return false
            }
        case .alertSecondButtonReturn:
            do {
                try await recovery.flush(discarding: true) {
                    let target = projectFile.flatMap { $0.matchesRecoveredVersion ? $0.recoveryLocation : nil }
                    let session = state.projectSession
                    let record = WorkspaceRecoveryRecord(target: target, embedPhoto: session.embedPhoto,
                                                         compressed: session.compressed, hasUnsavedChanges: false,
                                                         document: nil)
                    return WorkspaceRecovery.Snapshot(record: record, original: nil, capturePhoto: false)
                }
                return true
            } catch {
                sceneFileMessage = "无法更新自动恢复状态。上次暂存仍保留。\n\(error.localizedDescription)"
                return false
            }
        default:
            return false
        }
    }

    private func writeCurrentProject(choosingFile: Bool) async -> Bool {
        do {
            return try await saveCurrentProject(choosingFile: choosingFile)
        } catch is CancellationError {
            return false
        } catch {
            sceneFileMessage = "无法保存项目。\n\(error.localizedDescription)"
            return false
        }
    }

    /// False when the user cancels the panel. `incoming` is a project about to replace this one, which the save must not overwrite.
    private func saveCurrentProject(choosingFile: Bool,
                                    protecting incoming: SceneDocumentPanels.ProjectFile? = nil) async throws -> Bool {
        // ⌘S while a field or a rename still holds typed text saves it, as the window shows it (BX-21).
        EditsInProgress.commit()
        let document = try state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout)
        var chosen = choosingFile ? nil : inPlaceProjectSave(for: document)
        if chosen == nil { chosen = await chooseProjectSave(for: document) }
        guard let selection = chosen else { return false }
        if incoming?.identifies(selection.url) == true {
            throw PhotoCheckError("请选择其他文件名，保留即将打开的项目。")
        }
        try Task.checkCancellation()
        let destinationIdentity = try Self.confirmedDestination(selection.url)
        let preview = await projectPreview.captureForSave(scene: state, photography: photography)
        try Task.checkCancellation()
        let session = state.projectSession
        let embeddedOriginal = try await SceneProjectFile.write(document, to: selection.url, embedPhoto: selection.embedPhoto,
                                                              compressed: selection.compressed,
                                                              originalPhoto: session.embeddedOriginal(of: document.photography),
                                                              preview: preview, destinationIdentity: destinationIdentity)
        session.rememberEmbeddedOriginal(embeddedOriginal, of: document.photography)
        rememberProjectSave(selection, document: document, preview: preview)
        recovery.hasWorkspaceEdits = true
        await updateRecoveryCheckpoint(duringDocumentOperation: true)
        return true
    }

    /// The file a save panel just confirmed: absent for a new name, or the file the user agreed to replace.
    /// Writing checks it again, so a file that changes in between is not overwritten.
    private static func confirmedDestination(_ url: URL) throws -> ProjectAttachmentArchive.DestinationIdentity {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try ProjectAttachmentArchive.DestinationIdentity(at: url)
    }

    /// Compared with the last open or save, or with the starting scene of a window that has never had a file.
    /// A playing motion is not a change; pausing it on another frame or scrubbing is.
    private func hasUnsavedProjectChanges() -> Bool {
        EditsInProgress.commit()
        state.sceneHistory?.finishGesture()
        guard state.projectSession.modelsNeedingRole.isEmpty else { return true }
        if projectFile == nil, !workspaceHasCommittedContents { return false }
        guard let current = try? state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout,
                                                           holdingPlayback: true),
              let saved = state.projectSession.savedDocument ?? (projectFile == nil ? initialDocument : nil) else { return true }
        return !current.hasSameSavedContents(as: saved)
    }

    /// Opening another project in this window follows a document window's close: an unchanged project is
    /// replaced at once; otherwise Save, Don't Save or Cancel. With action history on, ⌘Z still returns.
    private func confirmProjectReplacement(by incoming: SceneDocumentPanels.ProjectFile? = nil,
                                           hasDependentFiles: Bool = false) async throws -> Bool {
        guard hasUnsavedProjectChanges() else { return true }
        var message = (state.sceneHistory?.limit ?? 0) > 0
            ? "不保存时，仍可用⌘Z回到当前项目。"
            : "操作历史已关闭。如果不保存，当前的更改将会丢失。"
        if hasDependentFiles { message += "\n没有打开此项目时，将跳过本批次中的姿势和场景资源。" }
        let action = incoming.map { "打开「\($0.url.lastPathComponent)」" } ?? "新建项目"
        let response = await fileDrop.ask("\(action)前，要保存当前项目的更改吗？",
                                          message: message, buttons: ["保存", "不保存", "取消"])
        try Task.checkCancellation()
        switch response {
        case .alertFirstButtonReturn?:
            do {
                if incoming == nil {
                    try await resolvePendingModelRolesBeforeOpeningProject(
                        message: "请选定导入方式，或取消导入此模型，然后继续保存。")
                }
                return try await saveCurrentProject(choosingFile: false, protecting: incoming)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw PhotoCheckError("当前项目未能保存。\n\(error.localizedDescription)")
            }
        case .alertSecondButtonReturn?:
            return true
        default:
            return false
        }
    }

    private func rememberProjectSave(_ selection: SceneDocumentPanels.SaveSelection,
                                     document: SceneDocument, preview: Data?) {
        state.retainSavedProjectPreview(preview)
        state.projectSession.rememberSave(selection, document: document)
        state.rememberSavedPlayback(of: document)
    }

    private func canEmbedProjectPhoto(_ document: SceneDocument) -> Bool {
        photography.photo != nil && document.photography?.resource.sha256 != nil
    }

    /// The same options the panel would start with, when they keep the current file's format.
    private func inPlaceProjectSave(for document: SceneDocument) -> SceneDocumentPanels.SaveSelection? {
        let session = state.projectSession
        guard let projectFile, projectFile.acceptsInPlaceSave, projectFile.matches(compressed: session.compressed) else { return nil }
        let hasPhoto = document.photography != nil
        // An embedded original that can no longer be embedded changes what the file holds.
        guard !hasPhoto || !session.embedPhoto || canEmbedProjectPhoto(document) else { return nil }
        return SceneDocumentPanels.SaveSelection(url: projectFile.url, embedPhoto: hasPhoto && session.embedPhoto,
                                                 compressed: session.compressed)
    }

    private func chooseProjectSave(for document: SceneDocument, asCopy: Bool = false) async -> SceneDocumentPanels.SaveSelection? {
        await SceneDocumentPanels.chooseSave(hasPhoto: document.photography != nil,
            canEmbedPhoto: canEmbedProjectPhoto(document),
            embedPhoto: state.projectSession.embedPhoto, compressed: state.projectSession.compressed, current: projectFile?.url,
            window: fileDrop.window, asCopy: asCopy)
    }

    private func newScene() async {
        guard !editingBusy, !filePickerVisible, !staticAssetCatalogVisible, fileDrop.window?.attachedSheet == nil else { return }
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }
        do {
            guard try await confirmProjectReplacement() else { return }
            try Task.checkCancellation()
            let fresh = SceneState()
            let document = try fresh.makeProjectDocument(photography: PhotoBackground(), panelLayout: panelActions.layout)
            let project = SceneProjectFile(document: document, originalPhoto: nil, isCompressed: false, preview: nil)
            _ = try await state.asyncEdit("新建项目") {
                try await openSceneContents(project, background: .none, projectURL: nil)
                state.isPaused = fresh.isPaused
                let baseline = try state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout)
                let session = SceneDocumentPanels.ProjectSession()
                session.rememberRecovery(nil, savedDocument: baseline, embedPhoto: false, compressed: false)
                state.projectSession = session
                try await recovery.flush(discarding: true) { try makeRecoverySnapshot(includingFreshProject: true) }
                recovery.hasWorkspaceEdits = true
                return true
            }
        } catch is CancellationError {
            return
        } catch {
            sceneFileMessage = "无法新建项目。当前项目与上次成功的暂存已保留。\n\(error.localizedDescription)"
        }
    }

    private func openScene(reloadingCurrent: Bool = false) async {
        guard !editingBusy, !filePickerVisible else { return }
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }
        let destination = if reloadingCurrent { projectFile?.url } else { await SceneDocumentPanels.chooseOpen() }
        guard let url = destination, reloadingCurrent || projectFile?.refersToOpenFile(url) != true else { return }
        let action = reloadingCurrent ? "重新载入项目" : "打开项目"
        do {
            let openedFile = SceneDocumentPanels.ProjectFile(url)
            let project = try await SceneProjectFile.load(from: url)
            try await resolvePendingModelRolesBeforeOpeningProject()
            if reloadingCurrent {
                guard try await prepareProjectReload() else { return }
            } else {
                guard try await confirmProjectReplacement(by: openedFile) else { return }
            }
            if try await !applySceneProject(project, from: openedFile, action: action, reloadingCurrent: reloadingCurrent),
               let message = state.sceneHistory?.takeErrorMessage() {
                sceneFileMessage = message
            }
        } catch is CancellationError {
            return
        } catch {
            sceneFileMessage = "无法\(action)。\n\(error.localizedDescription)"
        }
    }

    private func prepareProjectReload() async throws -> Bool {
        EditsInProgress.commit()
        let current = try state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout)
        // A saved copy keeps the frame on screen; whether anything changed ignores a playing motion.
        let held = try state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout,
                                                 holdingPlayback: true)
        let edited = state.projectSession.savedDocument.map { !held.hasSameSavedContents(as: $0) } ?? true
        let hasRedo = state.sceneHistory?.canRedo == true
        guard edited || hasRedo else { return true }

        var message = edited ? "当前项目有未保存的更改。保存副本可以保留当前构图、分栏和深度编辑。" : ""
        if hasRedo {
            if edited { message += "\n" }
            message += "重新载入后，当前可重做的操作将被丢弃。"
        }
        let response = await fileDrop.ask("重新载入当前项目？", message: message,
                                          buttons: ["保存副本并重新载入…", "重新载入", "取消"])
        switch response {
        case .alertFirstButtonReturn:
            guard let copy = await chooseProjectSave(for: current, asCopy: true) else { return false }
            if projectFile?.identifies(copy.url) == true {
                sceneFileMessage = "请选择其他文件名，保留当前项目的磁盘版本。"
                return false
            }
            // The panel has already confirmed replacing an existing file of that name.
            let destination = try Self.confirmedDestination(copy.url)
            try Task.checkCancellation()
            let preview = await projectPreview.captureForSave(scene: state, photography: photography)
            try Task.checkCancellation()
            try await WorkspaceFileDrop.saveProjectCopy(current, using: copy,
                                                         originalPhoto: state.projectSession.embeddedOriginal(of: current.photography),
                                                         preview: preview, destinationIdentity: destination)
            return true
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    @discardableResult
    private func applySceneProject(_ project: SceneProjectFile, from openedFile: SceneDocumentPanels.ProjectFile, action: String,
                                   reloadingCurrent: Bool = false) async throws -> Bool {
        let document = project.document
        let background = try await prepareProjectPhotography(project, recovering: false)
        try Task.checkCancellation()
        let existingSession = reloadingCurrent ? state.projectSession : nil
        func rememberOpen(in session: SceneDocumentPanels.ProjectSession) {
            // The file keeps embedding its original even when that copy could not be decoded and the
            // verified external file was used instead; the next save rewrites the attachment.
            session.rememberOpen(openedFile,
                                 document: try? state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout),
                                 embedPhoto: project.originalPhoto != nil, compressed: project.isCompressed)
            session.rememberEmbeddedOriginal(project.originalPhoto, of: document.photography)
        }
        // The replacement's undo boundary keeps any text typed in the previous project (BX-21).
        EditsInProgress.commit()
        let applied = try await state.asyncEdit(action) {
            try await openSceneContents(project, background: background, projectURL: openedFile.url)
            if existingSession == nil {
                let session = SceneDocumentPanels.ProjectSession()
                rememberOpen(in: session)
                state.projectSession = session
            }
            return true
        } ?? false
        if applied, let existingSession { rememberOpen(in: existingSession) }
        if applied {
            recovery.hasWorkspaceEdits = true
            await updateRecoveryCheckpoint(duringDocumentOperation: true)
        }
        return applied
    }

    private func prepareProjectPhotography(_ project: SceneProjectFile, recovering: Bool) async throws -> PhotoBackground.DocumentRestore {
        let background = try await PhotoBackground.prepareDocumentPhotography(project.document.photography,
                                                                               embeddedOriginal: project.originalPhoto)
        if !recovering, project.originalPhoto != nil, case .unavailable = background {
            throw PhotoCheckError("内嵌背景原图无法读取，也未找到经校验的外部原图。")
        }
        return background
    }

    private func openSceneContents(_ project: SceneProjectFile, background: PhotoBackground.DocumentRestore,
                                   projectURL: URL?) async throws {
        let document = project.document
        let opensPhotoPreview = document.checkpoint?.photoConfiguration?.showsPreview
            ?? document.photography?.showsPreview ?? false
        try await state.open(document, prepareWorkspaceAvatars: !opensPhotoPreview, projectURL: projectURL,
                             savedPreview: project.preview)
        photography.applyDocumentPhotography(background, workspaceCamera: state.editorCamera,
                                             configuration: document.checkpoint?.photoConfiguration)
        panelActions.restoreProjectLayout(document.checkpoint?.panelLayout)
        state.isPaused = true
    }

    private func receiveDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        guard canReceiveFileBatch, let history = state.sceneHistory, !providers.isEmpty else { return false }
        let loads = providers.map(WorkspaceDroppedFile.receive)
        startFileBatch(history: history) {
            var files: [WorkspaceDroppedFile] = []
            var failures: [String] = []
            var unsupported: [WorkspaceDroppedFile.Unsupported] = []
            for load in loads {
                for await result in load {
                    switch result {
                    case .success(let file): files.append(file)
                    case .failure(let error as WorkspaceDroppedFile.Unsupported): unsupported.append(error)
                    case .failure(let error): failures.append(error.localizedDescription)
                    }
                }
            }
            if !unsupported.isEmpty { failures.append(WorkspaceDroppedFile.Unsupported.report(unsupported)) }
            return (files, failures)
        }
        return true
    }

    private func updateFileReadiness() {
        if canReceiveFileBatch { panelActions.controller?.restoreKeyboardPaneAfterFileBatch() }
        drainSystemOpenQueue()
    }

    private func drainSystemOpenQueue() {
        guard let history = state.sceneHistory, let window = fileDrop.window else { return }
        let ready = canReceiveFileBatch && NSApp.isActive && window.isKeyWindow
        guard let batch = documentOpenEvents.takeNextBatch(ifReady: ready) else { return }
        startFileBatch(history: history) { batch }
    }

    private func startFileBatch(history: ProjectActionHistory,
                                load: @escaping @MainActor () async -> ([WorkspaceDroppedFile], [String])) {
        EditsInProgress.commit()
        panelActions.controller?.rememberKeyboardPaneForFileBatch()
        let originalSession = state.projectSession
        fileDrop.task = Task { @MainActor in
            defer { fileDrop.task = nil }
            let (files, loadFailures) = await load()
            var failures = loadFailures
            var batch = WorkspaceFileBatch(files)
            let dropBatch = UUID()
            var session = originalSession
            var importedPhoto: String?
            func skip(_ skipped: [WorkspaceDroppedFile], reason: String) {
                failures += skipped.map { "「\($0.failureName(in: files))」\n已跳过：\(reason)" }
            }
            // A message left by an earlier action is not about this batch.
            _ = history.takeErrorMessage()
            // A cancelled batch belongs to a closing window, so nothing is reported.
            batchFiles: while let file = batch.next() {
                guard !Task.isCancelled else { return }
                let name = file.failureName(in: files)
                let reportFailure: (Error) -> Void = { error in
                    failures.append("「\(name)」\n\(error.localizedDescription)")
                }
                do {
                    let kind = try await file.resolvedKind()
                    try Task.checkCancellation()
                    guard state.projectSession === session else { throw CancellationError() }
                    switch kind {
                    case .project:
                        // Declining is explained in the replacement prompt, so only failures are listed.
                        let replaced = try await replaceDroppedProject(file.url, history: history,
                                                                       hasDependentFiles: batch.hasDependentFiles)
                        if replaced { session = state.projectSession }
                        else { batch.skipDependentFiles() }
                    case .model, .glb:
                        var needsRole: ImportedModel?
                        let loading = history.startDroppedModelImport(from: file.url, dropBatch: dropBatch, onAmbiguous: {
                            needsRole = $0
                        }, onError: reportFailure)
                        if loading != nil { await history.waitForPendingImport() }
                        guard !Task.isCancelled else { return }
                        guard state.projectSession === session else { throw CancellationError() }
                        if let model = needsRole {
                            let pending = SceneDocumentPanels.ProjectSession.PendingModelRole(model: model, dropBatch: dropBatch)
                            if batch.needsModelRoleBeforeContinuing {
                                try await resolveDroppedModelRole(pending, in: session, history: history)
                            } else {
                                session.modelsNeedingRole.append(pending)
                            }
                        }
                    case .vrm:
                        let loading = history.startVRMImport(from: file.url, showPhotography: false,
                                                             preservePhotography: true, dropBatch: dropBatch, onError: reportFailure)
                        if loading != nil { await history.waitForPendingImport() }
                    case .photo:
                        // A workspace has one photo background, so later photos in the batch would only replace it.
                        if let importedPhoto {
                            skip([file], reason: "照片背景只能有一张，已导入「\(importedPhoto)」。")
                        } else if try await importDroppedPhoto(file.url, history: history, dropBatch: dropBatch,
                                                               onError: reportFailure) {
                            importedPhoto = name
                        }
                    case .pose:
                        try await replaceDroppedPose(file.url)
                    case .motion:
                        try await applyDroppedMotion(file.url)
                    }
                    guard state.projectSession === session else { throw CancellationError() }
                } catch is CancellationError {
                    guard !Task.isCancelled else { return }
                    if state.projectSession !== session {
                        skip(batch.skipRemaining(), reason: "处理期间已换到其他项目。")
                        break batchFiles
                    }
                    if file.kind == .project { batch.skipDependentFiles() }
                } catch {
                    reportFailure(error)
                    if file.kind == .project {
                        skip(batch.skipDependentFiles(), reason: "项目「\(name)」未能打开。")
                    }
                }
                // Import commits report through the history, and the next file's action would clear it.
                if let message = history.takeErrorMessage() { failures.append("「\(name)」\n\(message)") }
            }
            guard !Task.isCancelled, !failures.isEmpty else { return }
            importError = failures.joined(separator: "\n\n")
        }
    }

    private func resolvePendingModelRolesBeforeOpeningProject(
        message: String = "此文件已拖入当前项目。选定导入方式或取消后，将继续打开新项目。"
    ) async throws {
        guard let history = state.sceneHistory else { return }
        let session = state.projectSession
        while let pending = session.modelsNeedingRole.first {
            try await resolveDroppedModelRole(pending, in: session, history: history, message: message)
            session.modelsNeedingRole.removeFirst()
        }
    }

    private func resolveDroppedModelRole(_ pending: SceneDocumentPanels.ProjectSession.PendingModelRole,
                                         in session: SceneDocumentPanels.ProjectSession, history: ProjectActionHistory,
                                         message: String = "") async throws {
        let response = await fileDrop.ask("选择「\(pending.model.name)」的导入方式",
                                          message: message, buttons: ["作为3D物体", "作为气球", "取消"])
        try Task.checkCancellation()
        guard state.projectSession === session else { throw CancellationError() }
        let asBalloon: Bool
        switch response {
        case .alertFirstButtonReturn?: asBalloon = false
        case .alertSecondButtonReturn?: asBalloon = true
        case .alertThirdButtonReturn?: return
        default: throw CancellationError()
        }
        history.commitDroppedModel(pending.model, asBalloon: asBalloon, dropBatch: pending.dropBatch)
        if let message = history.takeErrorMessage() { throw PhotoCheckError(message) }
    }

    private func replaceDroppedProject(_ url: URL, history: ProjectActionHistory, hasDependentFiles: Bool) async throws -> Bool {
        if projectFile?.refersToOpenFile(url) == true { return true }
        let openedFile = SceneDocumentPanels.ProjectFile(url)
        let project = try await SceneProjectFile.load(from: url)
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }

        try await resolvePendingModelRolesBeforeOpeningProject()
        guard try await confirmProjectReplacement(by: openedFile, hasDependentFiles: hasDependentFiles) else { return false }
        try Task.checkCancellation()
        guard try await applySceneProject(project, from: openedFile, action: "替换当前项目") else {
            try Task.checkCancellation()
            throw PhotoCheckError(history.takeErrorMessage() ?? "当前工作区无法替换项目。")
        }
        return true
    }

    private func replaceDroppedPose(_ url: URL) async throws {
        let preset = try VRMPosePreset.read(from: url)
        let plan = try WorkspacePoseDropPlan(preset: preset, stage: vrm, selectedID: state.selection)

        sceneFileBusy = true
        defer { sceneFileBusy = false }

        let target: WorkspacePoseTarget
        if let preferred = plan.preferred {
            let response = await fileDrop.ask("替换「\(preferred.choiceTitle)」的当前姿势？",
                                              message: "将应用「\(url.lastPathComponent)」。替换后可用 ⌘Z 撤回。",
                                              buttons: ["替换姿势", "取消"])
            guard response == .alertFirstButtonReturn else { return }
            target = preferred
        } else {
            let picker = WorkspacePosePicker(frame: NSRect(x: 0, y: 0, width: 460, height: 26), pullsDown: false)
            picker.addItem(withTitle: "选择人物…")
            for candidate in plan.compatible { picker.addItem(withTitle: candidate.choiceTitle) }
            picker.selectItem(at: plan.selectedSourceIndex.map { $0 + 1 } ?? 0)
            let explanation = plan.manualOnlyExplanation ?? plan.unavailableMatchExplanation
                ?? "将替换所选人物的当前姿势。"
            let message = explanation + "\n可用 ⌘Z 撤回。"
            let confirm = plan.manualOnlyExplanation == nil ? "替换姿势" : "仅应用骨骼和表情"
            let response = await fileDrop.ask("为「\(url.lastPathComponent)」选择人物",
                                              message: message, buttons: [confirm, "取消"], picker: picker)
            guard response == .alertFirstButtonReturn, picker.indexOfSelectedItem > 0 else { return }
            target = plan.compatible[picker.indexOfSelectedItem - 1]
        }
        try Task.checkCancellation()
        try state.applyVRMPosePreset(preset, to: target.id, includePlayback: plan.includesPlayback)
    }

    /// Offers the same EXIF camera match as the photo panel. Returns whether the photo was installed.
    private func importDroppedPhoto(_ url: URL, history: ProjectActionHistory, dropBatch: UUID,
                                    onError: @escaping (Error) -> Void) async throws -> Bool {
        let session = state.projectSession
        let adjustCamera = NSButton(checkboxWithTitle: "按照片EXIF调整相机", target: nil, action: nil)
        adjustCamera.state = .on
        adjustCamera.toolTip = "普通照片使用可核对的拍摄参数，BalloonBox成品使用导出时记录的取景。"
        adjustCamera.sizeToFit()
        let replaces = photography.photo != nil ? "将替换当前照片背景。" : ""
        let response = await fileDrop.ask("导入「\(url.lastPathComponent)」作为照片背景？",
                                          message: replaces + "导入和相机调整可分别用 ⌘Z 撤回。",
                                          buttons: ["导入", "取消"], option: adjustCamera)
        try Task.checkCancellation()
        guard state.projectSession === session else { throw CancellationError() }
        switch response {
        case .alertFirstButtonReturn?: break
        case .alertSecondButtonReturn?: return false
        default: throw CancellationError()
        }
        var failed = false
        let loading = history.startPhotoImport(from: url, applyCameraExif: adjustCamera.state == .on, dropBatch: dropBatch) {
            failed = true
            onError($0)
        }
        if loading != nil { await history.waitForPendingImport() }
        return loading != nil && loading?.isCancelled == false && !failed
    }

    /// Like the motion panel: the selected person, the only person, or one chosen here.
    private func applyDroppedMotion(_ url: URL) async throws {
        let subjects = vrm.subjects
        guard !subjects.isEmpty else {
            throw PhotoCheckError("当前场景没有可用人物。请先导入 VRM 人物或重新关联人物原件，再拖入动作。")
        }
        sceneFileBusy = true
        defer { sceneFileBusy = false }

        let target: UUID
        if let selected = state.selection, vrm.subject(withID: selected) != nil {
            target = selected
        } else if subjects.count == 1, let only = subjects.first {
            target = only.id
        } else {
            let choices = WorkspacePoseTarget.choices(among: subjects)
            let picker = WorkspacePosePicker(frame: NSRect(x: 0, y: 0, width: 460, height: 26), pullsDown: false)
            picker.addItem(withTitle: "选择人物…")
            for choice in choices { picker.addItem(withTitle: choice.choiceTitle) }
            picker.selectItem(at: 0)
            let response = await fileDrop.ask("为「\(url.lastPathComponent)」选择人物",
                                              message: "将此动作应用到所选人物，替换其当前动作。\n可用 ⌘Z 撤回。",
                                              buttons: ["应用动作", "取消"], picker: picker)
            guard response == .alertFirstButtonReturn, picker.indexOfSelectedItem > 0 else { return }
            target = choices[picker.indexOfSelectedItem - 1].id
        }
        try Task.checkCancellation()
        try await state.asyncEdit("导入人物动作") { try await vrm.loadMotion(from: url, for: target) }
    }

    @ViewBuilder
    private var droppedUSDZChoices: some View {
        let session = state.projectSession
        if let pending = session.modelsNeedingRole.first {
            VStack(alignment: .leading, spacing: 8) {
                Text("选择「\(pending.model.name)」的导入方式")
                    .font(.callout)
                HStack {
                    Button("作为3D物体") { finishDroppedUSDZ(pending.id, in: session, asBalloon: false) }
                    Button("作为气球") { finishDroppedUSDZ(pending.id, in: session, asBalloon: true) }
                    Button("取消") { finishDroppedUSDZ(pending.id, in: session, asBalloon: nil) }
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(12)
            .disabled(editingBusy || filePickerVisible)
        }
    }

    private func finishDroppedUSDZ(_ id: UUID, in session: SceneDocumentPanels.ProjectSession, asBalloon: Bool?) {
        guard !editingBusy, !filePickerVisible, state.projectSession === session,
              let pending = session.modelsNeedingRole.first, pending.id == id else { return }
        if let asBalloon {
            guard let history = state.sceneHistory else { return }
            history.commitDroppedModel(pending.model, asBalloon: asBalloon, dropBatch: pending.dropBatch)
            guard history.lastErrorMessage == nil else { return }
        }
        session.modelsNeedingRole.removeFirst()
    }

    private func relinkPhoto(_ record: SceneDocument.Photography) async {
        guard !editingBusy, !filePickerVisible, photography.unavailableDocumentPhotography == record else { return }
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }
        guard let url = await SceneDocumentPanels.choosePhotoResource(for: record) else { return }
        do {
            let prepared = try await PhotoBackground.prepareRelinkedPhotography(record, to: url)
            try Task.checkCancellation()
            state.edit("重新关联照片背景") {
                photography.applyRelinkedPhotography(prepared, replacing: record, workspaceCamera: state.editorCamera)
            }
        } catch is CancellationError {
            return
        } catch {
            sceneFileMessage = "无法重新关联「\(record.resource.filename)」。\n\(error.localizedDescription)"
        }
    }

    private func relinkAvatar(_ record: SceneDocument.Avatar) async {
        guard !editingBusy, !filePickerVisible, vrm.unavailableAvatar(withID: record.id) == record else { return }
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }
        guard let url = await SceneDocumentPanels.chooseAvatarResource(for: record) else { return }
        do {
            try await state.asyncEdit("重新关联VRM人物") {
                try await state.relinkAvatar(id: record.id, to: url)
                if photography.showsPreview { photography.refresh() }
            }
        } catch is CancellationError {
            return
        } catch {
            sceneFileMessage = "无法重新关联「\(record.resource.filename)」。\n\(error.localizedDescription)"
        }
    }

    /// The same exact-content relink as 人物设置 offers; other people missing the same file come back in this step.
    private func relinkMotion(_ file: SceneDocument.Avatar.Motion, for id: UUID) async {
        guard !editingBusy, !filePickerVisible, vrm.unavailableMotion(for: id) == file else { return }
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }
        guard let url = await SceneDocumentPanels.chooseMotionResource(for: file),
              vrm.unavailableMotion(for: id) == file else { return }
        do {
            try await state.asyncEdit("重新关联人物动作") {
                try await vrm.relinkMotion(from: url, for: id)
                if photography.showsPreview { photography.refresh() }
            }
        } catch is CancellationError {
            return
        } catch {
            sceneFileMessage = "无法重新关联「\(file.resource.filename)」。\n\(error.localizedDescription)"
        }
    }

    private func exportObjects(_ ids: Set<UUID>, layout: ObjectExportLayout,
                               framing: ObjectExportFraming, format: ObjectExportFormat) {
        guard objectExportTask == nil, !editingBusy, !ids.isEmpty else { return }
        do {
            guard let job = try WorkspaceObjectExport.capture(selection: ids, in: state, photography: photography,
                layout: layout, framing: framing, format: format) else { return }
            let window = NSApp.keyWindow
            objectExportTask = Task { @MainActor in
                defer {
                    objectExportTask = nil
                    objectExportIsWriting = false
                }
                guard let destination = await job.chooseDestination(window: window), !Task.isCancelled else { return }
                objectExportIsWriting = true
                do {
                    var result: WorkspaceObjectExport.Result
                    while true {
                        try await waitForWorkspaceRendering { fileDrop.isRenderingSuspended }
                        let worker = Task.detached(priority: .userInitiated) { try await job.write(to: destination) }
                        objectExportRenderTask = worker
                        do {
                            result = try await withTaskCancellationHandler {
                                try await worker.value
                            } onCancel: { worker.cancel() }
                            objectExportRenderTask = nil
                            break
                        } catch {
                            objectExportRenderTask = nil
                            try Task.checkCancellation()
                            if worker.isCancelled || fileDrop.isRenderingSuspended { continue }
                            throw error
                        }
                    }
                    if Task.isCancelled || !result.skipped.isEmpty || !result.failed.isEmpty {
                        objectExportResult = result
                    }
                } catch is CancellationError {
                    return
                } catch {
                    objectExportError = error.localizedDescription
                }
            }
        } catch {
            objectExportError = error.localizedDescription
        }
    }

    private var physicsToolbar: some View {
        let key = WorkspaceKeyboardNavigation.shared.hint(for: .togglePhysics)
        return HStack {
            Button {
                state.togglePhysicsPaused()
            } label: {
                Label(
                    state.isPaused ? "继续物理" : "暂停物理",
                    systemImage: state.isPaused ? "play.fill" : "pause.fill"
                )
            }
            .disabled(editingBusy)
            .help((state.isPaused ? "继续场景物理。" : "暂停场景物理，仍可布置对象。") + key)
            physicsRelinkMenu
        }
    }

    @ViewBuilder
    private var physicsRelinkMenu: some View {
        let choices = physicsRelinkChoices
        if !choices.isEmpty {
            Menu {
                ForEach(choices, id: \.record.id) { choice in
                    Button(choice.title) { Task { await relinkPhysicsResource(choice.record) } }
                }
            } label: {
                Label("重新关联物理原件", systemImage: "link")
            }
            .disabled(editingBusy || filePickerVisible)
            .help("重新关联缺失的模型原件")
        }
    }

    private var physicsRelinkChoices: [(record: SceneDocument.Object, title: String)] {
        return state.unavailablePhysicsModels.map { record in
            let filename = record.resource?.filename ?? record.name
            let detail = state.workspaceRows.firstIndex { $0.id == record.id }.map { " · 场景第\($0 + 1)项" } ?? ""
            return (record, filename + detail)
        }
    }

    private func relinkPhysicsResource(_ record: SceneDocument.Object) async {
        guard state.unavailablePhysicsModels.contains(record) else { return }
        await relinkResource(record)
    }

    private func recoverModelOriginals() async {
        guard !editingBusy, !filePickerVisible else { return }
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }
        guard let folder = await SceneDocumentPanels.chooseModelOriginalsFolder() else { return }
        do {
            guard let count = try await state.recoverModelOriginals(in: folder) else { return }
            if count == 0 {
                sceneFileMessage = "未找到同名且内容指纹唯一匹配的USDZ原件或气球ZIP交接包。"
            } else {
                if photography.showsPreview { photography.refresh() }
                sceneFileMessage = "已恢复 \(count) 个对象的原件引用。保存项目后会记住新路径。"
            }
        } catch is CancellationError {
            return
        } catch {
            sceneFileMessage = "无法从文件夹恢复原件。\n\(error.localizedDescription)"
        }
    }

    private func relinkResource(_ record: SceneDocument.Object) async {
        guard !editingBusy, !filePickerVisible else { return }
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }
        guard let url = await SceneDocumentPanels.chooseResource(for: record, among: state.unavailableResources) else { return }
        do {
            try await state.asyncEdit("重新关联" + record.name) {
                try await state.relinkResource(id: record.id, to: url, allowUnverified: record.resource?.sha256 == nil)
                if photography.showsPreview { photography.refresh() }
            }
        } catch is CancellationError {
            return
        } catch {
            sceneFileMessage = "无法重新关联「\(record.name)」。\n\(error.localizedDescription)"
        }
    }
}

private struct ObjectEditorOwner: Hashable {
    let documentRevision: UUID
    let objectID: UUID
}

/// A namesake model's rounded position. Kept apart so moving an object re-evaluates this text, not the list.
private struct NamesakeModelDetail: View {
    let state: SceneState
    let rows: [SceneState.WorkspaceRow]
    let objectID: UUID

    var body: some View {
        if let detail = SceneDocumentPanels.namesakeModelDetails(in: rows, scene: state)[objectID] {
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// Each pane has its own hosting view, created once, and observes its current availability there.
@MainActor
@Observable
private final class WorkspacePanelAvailability {
    var canEdit = true
    var canExport = true
}

private struct WorkspaceEditingPane<Content: View>: View {
    let availability: WorkspacePanelAvailability
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        let canEdit = availability.canEdit
        content(canEdit).disabled(!canEdit)
    }
}

enum WorkspaceGlassGroupMetrics {
    static let height: CGFloat = 34
}

/// A capsule of glass holding a group of the floating bar's buttons. The capsule's own background moves the window.
private struct WorkspaceGlassGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 14) { content }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .controlSize(.large)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: WorkspaceGlassGroupMetrics.height)
            .background(WorkspaceWindowDragArea())
            .glassEffect(.regular, in: .capsule)
    }
}

private struct SceneObjectList: View {
    let state: SceneState
    let relink: (SceneDocument.Object) -> Void
    let relinkAvatar: (SceneDocument.Avatar) -> Void
    let relinkMotion: (SceneDocument.Avatar.Motion, UUID) -> Void
    let availability: WorkspacePanelAvailability
    let addMenu: AnyView
    let export: (Set<UUID>, ObjectExportLayout, ObjectExportFraming, ObjectExportFormat) -> Void
    @Environment(\.workspacePanelFittingHeight) private var reportHeight
    @State private var headerHeight: CGFloat = 0
    @State private var rowsHeight: CGFloat = 0
    private var canExport: Bool { availability.canExport }

    /// The row being renamed in place, as in the Finder and Blender's outliner.
    @State private var renaming: ObjectEditorOwner?
    @State private var renameDraft = ""
    @FocusState private var renameFocused: Bool
    @State private var listFocus = SceneListFocus()

    private func isRenaming(_ id: UUID) -> Bool {
        renaming == ObjectEditorOwner(documentRevision: state.openedDocumentRevision, objectID: id)
    }

    /// This window's rename among the edits a save or close commits first.
    private struct RenameEdit: Hashable { let scene: ObjectIdentifier }
    private var renameEdit: RenameEdit { RenameEdit(scene: ObjectIdentifier(state)) }

    private func beginRename(_ id: UUID) {
        guard let object = state.workspaceObjectIgnoringPose(id) else { return }
        renameDraft = object.name
        renaming = ObjectEditorOwner(documentRevision: state.openedDocumentRevision, objectID: id)
        // ⌘S, ⌘W, ⌘Q or a history jump keeps the typed name: menu commands leave the field focused, and the Finder
        // likewise commits a rename when you act elsewhere (BX-21).
        EditsInProgress.register(renameEdit) { commitRename() }
    }

    /// Return or leaving the field keeps the name, as in the Finder; an empty name keeps the old one.
    private func commitRename() {
        guard let target = renaming else { return }
        renaming = nil
        EditsInProgress.end(renameEdit)
        guard state.openedDocumentRevision == target.documentRevision else { return }
        state.renameObject(target.objectID, to: renameDraft)
    }

    private func cancelRename() {
        renaming = nil
        EditsInProgress.end(renameEdit)
    }

    /// The floating panel's header holds the title and the add menu; the panel is as tall as header and rows until
    /// the window runs out, and then the rows scroll (BX-48).
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("场景")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                addMenu
                    .labelStyle(.iconOnly)
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .menuIndicator(.hidden)
                    .fixedSize()
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.vertical, 11)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            list
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                } action: { _, height in
                    rowsHeight = height
                }
        }
        .onChange(of: headerHeight + rowsHeight, initial: true) { _, height in
            if headerHeight > 0 { reportHeight?(height.rounded(.up)) }
        }
        .disabled(!availability.canEdit)
    }

    private var list: some View {
        let rows = state.workspaceRows
        let namesakes = SceneDocumentPanels.namesakeModelIDs(in: rows)
        let documentRevision = state.openedDocumentRevision
        return List(selection: Binding(get: { state.listSelectionIDs }, set: { selected in
            guard availability.canEdit, state.openedDocumentRevision == documentRevision,
                  state.listSelectionIDs != selected else { return }
            state.edit("选择对象") { state.selectWorkspaceRows(selected) }
        })) {
            if rows.isEmpty {
                Text("场景为空。点按 + 添加对象，或把文件拖进窗口。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
            }
            ForEach(rows) { row in
                switch row {
                case .object(let object):
                    let springPaused = object.kind == .vrm && state.vrm.isSpringPaused(for: object.id)
                    let editingName = isRenaming(object.id)
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                if editingName {
                                    TextField(object.kind == .vrm ? "人物名称" : "对象名称", text: $renameDraft)
                                        .focused($renameFocused)
                                        .onSubmit(commitRename)
                                        .onExitCommand(perform: cancelRename)
                                        .task { renameFocused = true }
                                } else {
                                    Text(object.name)
                                }
                                if namesakes.contains(object.id) {
                                    NamesakeModelDetail(state: state, rows: rows, objectID: object.id)
                                }
                            }
                        } icon: {
                            if object.isPhotographySet {
                                Image(systemName: "theatermasks")
                            } else if object.isBalloon {
                                BalloonIcon.image
                            } else {
                                Image(systemName: object.kind.symbol)
                            }
                        }
                        if state.listSelectionIDs.count > 1, state.selection == object.id {
                            Image(systemName: "scope")
                                .foregroundStyle(.secondary)
                                .help("主选中物体：用于视口与检查器")
                                .accessibilityLabel("主选中物体")
                        }
                        Spacer(minLength: 4)
                        if object.fixed {
                            Image(systemName: "pin.fill")
                                .foregroundStyle(.secondary)
                                .help(object.isBalloon ? "几何中心已固定" : "已固定")
                                .accessibilityLabel(object.isBalloon ? "几何中心已固定" : "已固定")
                        }
                        if !object.physicsEnabled {
                            Image(systemName: "circle.slash")
                                .foregroundStyle(.secondary)
                                .help("已退出物理：不受重力、不碰撞，摄影照常显示")
                                .accessibilityLabel("已退出物理")
                        }
                        if springPaused {
                            Image(systemName: "pause.fill")
                                .foregroundStyle(.secondary)
                                .help("此人物的发束已独立暂停")
                                .accessibilityLabel("此人物的发束已独立暂停")
                        }
                        if state.penetrationHighlightIDs.contains(object.id) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .help(object.kind == .vrm ? "锚点穿入人物碰撞体" : "与其他物体穿入")
                                .accessibilityLabel(object.kind == .vrm ? "锚点穿入人物碰撞体" : "与其他物体穿入")
                        }
                    }
                    .accessibilityElement(children: editingName ? .contain : .combine)
                    .accessibilityValue(object.isPhotographySet ? "摄影布景" : object.isBalloon ? "气球" : "")
                    .tag(object.id)

                case .unavailable(let record):
                    let original = SceneDocumentPanels.modelOriginalLocation(for: record, among: state.unavailableResources)
                    unavailableRow(record.name, id: record.id, canRelink: true, isBalloon: record.kind.isBalloon,
                                   original: original) {
                        relink(record)
                    }
                case .unavailableAvatar(let record):
                    unavailableRow(SceneDocumentPanels.unavailableAvatarName(record, in: state.vrm), id: record.id,
                                   canRelink: record.resource.sha256 != nil) {
                        relinkAvatar(record)
                    }
                }
            }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if ids.count == 1, let id = ids.first, let object = state.workspaceObjectIgnoringPose(id), object.supportsFixing {
                let fixed = !object.fixed
                let title = if object.isBalloon {
                    fixed ? "固定几何中心" : "解除几何中心固定"
                } else {
                    fixed ? "固定" : "解除固定"
                }
                Button(title, systemImage: fixed ? "pin" : "pin.slash") {
                    state.editFixed(fixed, for: id)
                }
                .disabled(!state.canSetFixed(fixed, for: object))
            }
            if ids.count == 1, let id = ids.first, let object = state.workspaceObjectIgnoringPose(id),
               object.supportsPhysicsToggle {
                let enable = !object.physicsEnabled
                Button(enable ? "参与物理" : "退出物理", systemImage: enable ? "atom" : "circle.slash") {
                    state.editPhysicsEnabled(enable, for: id)
                }
                .disabled(!state.canSetPhysicsEnabled(enable, for: object))
            }
            if !ids.isEmpty {
                if ids.count == 1, let id = ids.first, state.vrm.hasSpringPlayback(for: id) {
                    let paused = state.vrm.isSpringPaused(for: id)
                    Button(paused ? "继续此人物发束" : "暂停此人物发束",
                           systemImage: paused ? "play" : "pause") {
                        state.setVRMSpringPaused(!paused, for: id)
                    }
                }
                if ids.count == 1, let id = ids.first, let motion = state.vrm.unavailableMotion(for: id),
                   motion.resource.sha256 != nil {
                    Button("重新关联动作「\(motion.resource.filename)」…", systemImage: "link") {
                        relinkMotion(motion, id)
                    }
                }
                Menu("导出物体", systemImage: "square.and.arrow.up") {
                    if ids.count == 1 {
                        exportFormats(ids, layout: .merged)
                    } else {
                        Menu("合并为一张") { exportFormats(ids, layout: .merged) }
                        Menu("分别导出") { exportFormats(ids, layout: .separate) }
                    }
                }
                .disabled(!canExport)
                if ids.count == 1, let id = ids.first, state.workspaceObjectIgnoringPose(id) != nil {
                    Button("重命名", systemImage: "pencil") { beginRename(id) }
                }
                removeButton(ids)
            }
        } primaryAction: { ids in
            // Double-clicking a row renames it in place, as in the Finder and Blender's outliner.
            if ids.count == 1, let id = ids.first { beginRename(id) }
        }
        .onChange(of: renameFocused) { _, focused in
            // Clicking elsewhere keeps the typed name, as the Finder does.
            if !focused { commitRename() }
        }
        .onChange(of: state.listSelectionIDs) {
            // Selecting another row ends the rename, as in the Finder.
            if let target = renaming, state.listSelectionIDs != [target.objectID] { commitRename() }
        }
        .onChange(of: state.openedDocumentRevision) { cancelRename() }
        // The panel stays while the window is open; a closing window has already committed or discarded the name.
        .onDisappear { EditsInProgress.end(renameEdit) }
        .onDeleteCommand {
            guard availability.canEdit, listFocus.isFocused else { return }
            WorkspaceSceneSelectionCommand.remove(in: NSApp.keyWindow, event: NSApp.currentEvent, scene: state)
        }
        .onExitCommand {
            guard availability.canEdit, listFocus.isFocused else { return }
            WorkspaceSceneSelectionCommand.cancel(in: NSApp.keyWindow, scene: state)
        }
        .background {
            SceneListBackspace(focus: listFocus, removeSelection: { window, event in
                availability.canEdit && WorkspaceSceneSelectionCommand.remove(in: window, event: event, scene: state)
            }, clearSelection: { window in
                guard availability.canEdit else { return }
                WorkspaceSceneSelectionCommand.cancel(in: window, scene: state)
            })
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .accessibilityLabel("场景对象")
    }

    @ViewBuilder
    private func exportFormats(_ ids: Set<UUID>, layout: ObjectExportLayout) -> some View {
        exportFrames(ids, layout: layout, format: .png, showsFormat: true)
        Menu(ObjectExportFormat.psd.label) { exportFrames(ids, layout: layout, format: .psd, showsFormat: false) }
    }

    private func exportFrames(_ ids: Set<UUID>, layout: ObjectExportLayout, format: ObjectExportFormat,
                              showsFormat: Bool) -> some View {
        ForEach(ObjectExportFraming.allCases.reversed(), id: \.self) { framing in
            let title = showsFormat ? format.label + " · " + framing.label : framing.label
            Button(title + "…") { export(ids, layout, framing, format) }
        }
    }

    private func unavailableRow(_ name: String, id: UUID, canRelink: Bool, isBalloon: Bool = false,
                                original: SceneDocumentPanels.ModelOriginalLocation? = nil,
                                relink: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(name)
            } icon: {
                if isBalloon {
                    BalloonIcon.image
                } else {
                    Image(systemName: "exclamationmark.triangle")
                }
            }
            .lineLimit(1)
            .help(name)
            .accessibilityLabel(isBalloon ? Text("气球 \(name)") : Text(name))
            if let original {
                Text(original.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(original.detail)
            }
            HStack {
                if isBalloon {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text("资源未找到").foregroundStyle(.secondary)
                if canRelink {
                    Spacer(minLength: 4)
                    Button("重新关联…", action: relink).buttonStyle(.link)
                }
            }
            .font(.caption)
        }
        .selectionDisabled()
        .contextMenu { removeButton([id]) }
    }

    private func removeButton(_ ids: Set<UUID>) -> some View {
        let title = ids.count == 1 ? "从场景移除" : "从场景移除 \(ids.count) 项"
        return Button(title, systemImage: "minus.circle", role: .destructive) {
            state.sceneHistory?.removeSceneObjects(ids)
        }
    }
}

/// Whether the scene list itself has keyboard focus. SwiftUI can deliver the list's Delete and Escape
/// commands while focus is elsewhere: an unhandled key in a popover (the photography lights) travels
/// through the popover's anchor into this window, whose focused view is still the list. As in the
/// Finder, Delete acts only on the focused view, so those commands must not touch the scene selection.
@MainActor
private final class SceneListFocus {
    weak var monitor: SceneListBackspace.KeyMonitor?

    var isFocused: Bool { monitor?.listHasKeyboardFocus() == true }
}

private struct SceneListBackspace: NSViewRepresentable {
    let focus: SceneListFocus
    let removeSelection: (NSWindow, NSEvent) -> Bool
    let clearSelection: (NSWindow) -> Void

    func makeNSView(context: Context) -> KeyMonitor { KeyMonitor() }

    func updateNSView(_ view: KeyMonitor, context: Context) {
        view.removeSelection = removeSelection
        view.clearSelection = clearSelection
        focus.monitor = view
    }

    static func dismantleNSView(_ view: KeyMonitor, coordinator: ()) {
        view.stopMonitoring()
        view.removeSelection = nil
        view.clearSelection = nil
    }

    final class KeyMonitor: NSView {
        var removeSelection: ((NSWindow, NSEvent) -> Bool)?
        var clearSelection: ((NSWindow) -> Void)?
        private var monitor: Any?

        /// The key window's first responder is this list's table.
        func listHasKeyboardFocus() -> Bool {
            guard let window, window.isKeyWindow, let table = window.firstResponder as? NSTableView else { return false }
            return ownsTable(table)
        }

        /// The table sits in the same floating panel as this monitor, the list's background.
        private func ownsTable(_ table: NSTableView) -> Bool {
            var ancestor: NSView? = self
            while let view = ancestor {
                if view is WorkspaceFloatingPanelView { return table.isDescendant(of: view) }
                ancestor = view.superview
            }
            return false
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handlesKey(event) == true ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handlesKey(_ event: NSEvent) -> Bool {
            guard let window, window.isKeyWindow, window.attachedSheet == nil, window.sheetParent == nil,
                  !(window is NSPanel), event.windowNumber == window.windowNumber,
                  let table = window.firstResponder as? NSTableView, ownsTable(table) else { return false }
            let chord = WorkspaceKeyboardNavigation.Chord(event: event)
            if chord == WorkspaceKeyboardNavigation.Chord("d", modifiers: .command),
               !WorkspaceKeyboardNavigation.shared.hasAssignedShortcut(.init("d", modifiers: .command)) {
                if !event.isARepeat { clearSelection?(window) }
                return true
            }
            guard event.specialKey == .delete || event.specialKey == .backspace,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
            return removeSelection?(window, event) == true
        }
    }
}

#if BALLOONBOX_OFFSCREEN
@MainActor
enum OffscreenInspectorOptions {
    /// Opens a balloon's anchor rows as they appear, for the layout check: its hidden window routes no click to a
    /// disclosure chevron, which SwiftUI draws without a view of its own.
    static var opensAnchorRows = false
}
#endif

private struct ObjectInspector: View {
    let state: SceneState
    let photography: PhotoBackground
    @State private var showsAvatarControls = false
    @State private var airChamberFailure: UUID?
    @Environment(\.workspacePanelFittingHeight) private var reportHeight

    // The same object can offer several inspector drafts. Their Form
    // identities must remain distinct while each resets at a new object.
    private enum InspectorDraftID: Hashable {
        case doublePress(UUID)
        case sculpt(UUID)
        case force(UUID)
    }

    private struct AnchorFieldID: Hashable {
        let owner: ObjectEditorOwner
        let index: Int
        let axis: Int
    }

    /// A disclosure group that starts collapsed, as a plain one; the layout check opens it in its hidden window.
    private struct AnchorRowDisclosure<Content: View, Label: View>: View {
        let content: Content
        let label: Label
        @State private var isExpanded: Bool

        init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
            self.content = content()
            self.label = label()
            #if BALLOONBOX_OFFSCREEN
            _isExpanded = State(initialValue: OffscreenInspectorOptions.opensAnchorRows)
            #else
            _isExpanded = State(initialValue: false)
            #endif
        }

        var body: some View {
            DisclosureGroup(isExpanded: $isExpanded) { content } label: { label }
        }
    }

    private func localMembraneToggle(for object: SceneObject) -> some View {
        // Only the Donut P r866 carrier keeps its asset-specific membrane; every other balloon
        // uses the general sheet press, which is not that family's validated balloon physics.
        let general: Bool = if case .imported(let model) = object.kind { !model.isDonutCarrier } else { true }
        return Toggle(general ? "局部试验膜（通用近似）" : "局部试验膜", isOn: Binding(
            get: { state.importedMembraneEnabled(for: object.id) },
            set: { value in state.edit("切换局部试验膜") { state.setImportedMembrane(value, for: object.id) } }
        ))
        .disabled(!object.fixed)
        .help(general
              ? "固定中心时，道具压住气球，原网格局部按道具表面凹陷，移开后回弹。这是通用几何近似，不代表该款气球已验证的物理。3D视口和摄影使用同一形变。"
              : "固定中心时，导入道具或预设球体、方块压住气球，原网格局部随之凹陷，移开后回弹。3D视口和摄影使用同一形变。")
    }

    /// The balloon's anchors as a list, like the actor anchors in 人物设置: each row enables its anchor,
    /// and expands to its world target and removal. Anchors are added from the viewport's context menu.
    private func surfaceAnchorSection(for object: SceneObject) -> some View {
        let anchors = state.importedSurfaceAnchors(on: object.id)
        let live = state.workspaceObjectIgnoringPose(object.id) ?? object
        let owner = ObjectEditorOwner(documentRevision: state.openedDocumentRevision, objectID: object.id)
        return Section("局部锚点（试验）") {
            ForEach(Array(anchors.enumerated()), id: \.offset) { index, _ in
                AnchorRowDisclosure {
                    ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
                        HStack {
                            // The field's own label names the anchor, axis and unit, so VoiceOver reads it once.
                            Text(name)
                                .accessibilityHidden(true)
                            // As the position fields: the AppKit field commits as editing ends, so a value typed before
                            // a viewport click selects another object still moves this balloon's anchor (BX-21).
                            LiveCoordinateField(
                                identity: AnchorFieldID(owner: owner, index: index, axis: axis),
                                accessibilityLabel: "锚点\(index + 1)世界位置 \(name)（米）",
                                value: { [state] in
                                    state.importedSurfaceAnchor(on: owner.objectID, at: index)
                                        .map { Float($0.worldTargetMetres[axis]) }
                                }
                            ) { [state] value in
                                guard state.openedDocumentRevision == owner.documentRevision, value.isFinite,
                                      let current = state.importedSurfaceAnchor(on: owner.objectID, at: index) else { return }
                                var target = current.worldTargetMetres
                                target[axis] = Double(value)
                                guard target != current.worldTargetMetres else { return }
                                state.edit("移动局部锚点") { state.moveSurfaceAnchor(on: owner.objectID, at: index, to: target) }
                            }
                        }
                    }
                    Button("移除锚点", role: .destructive) {
                        state.edit("移除局部锚点") { state.removeSurfaceAnchor(on: object.id, at: index) }
                    }
                } label: {
                    Toggle("锚点 \(index + 1)", isOn: Binding(
                        get: { state.importedSurfaceAnchor(on: object.id, at: index)?.isEnabled ?? false },
                        set: { enabled in
                            state.edit(enabled ? "启用局部锚点" : "禁用局部锚点") {
                                state.setSurfaceAnchorEnabled(enabled, on: object.id, at: index)
                            }
                        }
                    ))
                    .help("勾选即启用。在视口拖动锚点，或展开后输入世界坐标、移除。")
                }
            }
            .id(object.id)
            if !state.canSolveSurfaceAnchor(on: object.id) {
                Text("封闭气室或双压具试验期间保留锚点，切回单压具开放膜后恢复固定。")
                    .foregroundStyle(.secondary)
            } else if anchors.isEmpty {
                Text("右键点按气球表面，选择「在此添加局部锚点」。")
                    .foregroundStyle(.secondary)
            } else {
                Text("拖动启用的锚点会带动固定的局部膜；拖动停用的锚点只移动标记，再次启用时把同一块局部膜固定到新位置。右键点按表面可再添加锚点。")
                    .foregroundStyle(.secondary)
                if !live.fixed {
                    Text(live.physicsEnabled
                         ? "自由气球由启用的锚点牵住：一个锚点时可绕它摆动，两个以上时朝向也被稳住。全部停用后气球照常下落。"
                         : "已退出物理：锚点只保持局部形状，不牵动气球。")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func chamberFailureMessage(for id: UUID) -> String {
        let tools = state.doublePressTrialToolIDs(for: id)
        if tools.contains(where: { state.workspaceObjectIgnoringPose($0) == nil }) {
            return "请先在场景列表中重新关联缺少的压具。"
        }
        if state.importedMembraneSurfaces[id] != nil {
            return "请先撤开压具，待膜恢复原形后再切换气室。"
        }
        return "无法建立当前试验气室。请检查压具与原网格。"
    }

    var body: some View {
        // ObjectPoseFields shows the pose; this form observes the object's other fields only.
        if let object = state.selectedObjectIgnoringPose {
            Form {
                Section {
                    nameEditor(for: object)
                    if object.kind == .vrm, state.vrm.hasSpringPlayback(for: object.id) {
                        LabeledContent("此人物发束", value: state.vrm.isSpringPaused(for: object.id) ? "已独立暂停" : "跟随场景物理")
                    }
                    if object.isBalloon {
                        if case .roundOpen(let balloon) = object.kind {
                            RoundOpenInflationControls(state: state, objectID: object.id, balloon: balloon)
                        } else if case .imported(let model) = object.kind {
                            LabeledContent("几何", value: "原始USDZ网格")
                            if object.authoredMouthInWorkspace != nil {
                                Button("以气嘴为观察中心") {
                                    state.useAuthoredMouthAsObservationCenter(for: object.id)
                                }
                            }
                            LabeledContent("动力学", value: "刚体平移")
                            LabeledContent("USDZ道具接触", value: model.rigidContact == nil ? "无可用三角面" : "原网格三角面")
                            if state.supportsImportedMembrane(on: object.id) {
                                localMembraneToggle(for: object)
                                if model.isDonutCarrier, state.importedMembraneEnabled(for: object.id) {
                                    DoublePressTrialSetup(state: state, balloonID: object.id)
                                        .id(InspectorDraftID.doublePress(object.id))
                                    Picker("试验气室", selection: Binding(
                                        get: { state.importedAirChamberIsSealed(for: object.id) },
                                        set: { sealed in
                                            let applied = state.edit("设置试验气室") {
                                                state.setImportedAirChamberSealed(sealed, for: object.id, requireJointTrial: true)
                                            }
                                            airChamberFailure = applied == true ? nil : object.id
                                        }
                                    )) {
                                        Text("开放").tag(false)
                                        Text("封闭").tag(true)
                                    }
                                    .help("封闭时以当前内壁围成的体积封存气体，数值封盖只用于计算。")
                                    if let air = state.importedAirState(for: object.id) {
                                        LabeledContent("气室容积", value: "\((air.volume * 1e6).formatted(.number.precision(.fractionLength(3)))) mL")
                                        LabeledContent("相对气压", value: "\((air.gaugePressure / 1000).formatted(.number.precision(.fractionLength(3)))) kPa")
                                    }
                                    if airChamberFailure == object.id {
                                        Text(chamberFailureMessage(for: object.id))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } else {
                                LabeledContent("膜形变", value: "需要完整的静态三角网格")
                            }
                        } else {
                            let membrane = state.membraneDisplaySurfaces[object.id]
                            LabeledContent("几何", value: membrane.map { $0.usesHeartDisplay ? "Heart P3试验形变" : "试验三角膜" }
                                           ?? SceneViewport.balloonGeometryName)
                            LabeledContent("动力学", value: membrane == nil ? "几何代理" : "有限面膜形变 · 中心代理")
                            if SceneViewport.canAuthorBuiltinHeartSculpt, state.supportsImportedMembrane(on: object.id) {
                                localMembraneToggle(for: object)
                            }
                            Toggle("试验膜碰撞", isOn: Binding(
                                get: { state.membraneDisplaySurfaces[object.id] != nil },
                                set: { value in state.edit("切换试验膜碰撞") { state.setExperimentalMembrane(value, for: object.id) } }
                            ))
                            .disabled(!state.canSetExperimentalMembrane(true, for: object.id) && membrane == nil)
                            .help("整体试验膜，只与可识别的导入闭合凸面求接触。与局部试验膜二选一。")
                        }
                    } else if case .imported(let model) = object.kind {
                        LabeledContent("格式", value: "USDZ")
                        Toggle("用作摄影布景", isOn: Binding(
                            get: { state.objectsIgnoringPose.first(where: { $0.id == object.id })?.isPhotographySet ?? false },
                            set: { value in state.edit("切换摄影布景") { state.setPhotographySet(value, for: object.id) } }
                        ))
                        .help("在布景表面拖动可环绕相机。从层级选中后可用手柄或检查器调整布景。")
                        let coverage = state.importedMembraneCoverage(for: object.id)
                        let surfaces = coverage.isComplete ? "导入凸面" : "部分导入凸面"
                        LabeledContent("刚性碰撞", value: model.rigidContact == nil ? "无可用三角面" : "原网格三角面")
                        if coverage.hasSolids { LabeledContent("试验膜接触", value: surfaces) }
                    }
                    if object.supportsFixing {
                        let fixedLabel = object.kind.roundOpenBalloon != nil ? "固定卷口" : (object.isBalloon ? "固定几何中心" : "固定")
                        Toggle(fixedLabel, isOn: Binding(
                            get: { state.workspaceObjectIgnoringPose(object.id)?.fixed ?? object.fixed },
                            set: { state.editFixed($0, for: object.id) }
                        ))
                        .help(state.isBoundToDoublePressTrial(object.id)
                              ? "解除固定时一并解除双压具绑定。撤回可恢复绑定和原有压力。"
                              : "固定时仍可手动移动和旋转。解除固定并参与物理后，物体受重力和碰撞影响。")
                    }
                    if object.supportsPhysicsToggle {
                        let enabled = state.workspaceObjectIgnoringPose(object.id)?.physicsEnabled ?? object.physicsEnabled
                        Toggle("参与物理", isOn: Binding(
                            get: { enabled },
                            set: { state.editPhysicsEnabled($0, for: object.id) }
                        ))
                        .disabled(enabled && !state.canSetPhysicsEnabled(false, for: object))
                        .help("关闭后停在原处，保留摄影效果。物体不受力、不阻挡其他物体，也不参与穿模检查。")
                    }
                }
                if state.canEditImportedSurfaceSculpt(on: object.id),
                   object.kind != .balloon || SceneViewport.canAuthorBuiltinHeartSculpt {
                    ImportedSurfaceSculptEditor(scene: state, objectID: object.id)
                        .id(InspectorDraftID.sculpt(object.id))
                }
                if object.kind.roundOpenBalloon != nil {
                    Section("局部持续施力（试验）") { OpenSurfaceForceEditor(scene: state, objectID: object.id) }
                        .id(InspectorDraftID.force(object.id))
                }
                if state.canEditImportedSurfaceForce(on: object.id) {
                    Section("局部持续施力（试验）") {
                        ImportedSurfaceForceEditor(scene: state, objectID: object.id)
                        if let live = state.workspaceObjectIgnoringPose(object.id), !live.fixed {
                            Text(live.physicsEnabled
                                 ? "自由气球：持续力照常使局部变形，并以合力推动、以偏心力矩转动整个气球，遇空气阻力。作用点和方向随气球转动。约 0.05 N 已能让气球缓慢漂移。"
                                 : "已退出物理：保留设置，不变形也不推动气球。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .id(InspectorDraftID.force(object.id))
                } else if state.parkedImportedSurfaceForces[object.id] != nil {
                    Section("局部持续施力（试验）") {
                        if state.canResumeParkedImportedSurfaceForce(on: object.id) {
                            Label("已停放，暂不作用。旧版在解除固定时停放了施力。", systemImage: "parkingsign.circle")
                                .foregroundStyle(.secondary)
                            Button("恢复施力") {
                                state.edit("恢复局部持续施力") { state.resumeParkedImportedSurfaceForce(on: object.id) }
                            }
                            .help("恢复后，持续力照常使局部变形，并以合力和力矩推动这个自由气球。也可重新固定气球再恢复。")
                        } else {
                            Label("已停放，暂不作用。关闭整体试验膜即恢复原设置。",
                                  systemImage: "parkingsign.circle")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if state.supportsSurfaceAnchor(on: object.id) {
                    surfaceAnchorSection(for: object)
                }
                if PhotoMaterialChoice.supports(object.kind) {
                    PhotoMaterialSection(scene: state, photography: photography, objectID: object.id, kind: object.kind,
                                         isBalloon: object.isBalloon, usesCrystalDefault: object.usesCrystalBalloonDefault)
                }
                Section("位置（米）") {
                    ObjectPoseFields(state: state, objectID: object.id, rotation: false)
                }
                Section("旋转（度）") {
                    ObjectPoseFields(state: state, objectID: object.id, rotation: true)
                }
                ObjectSizeSection(state: state, object: object)
                // The controls read live values from the stage; this snapshot gives them identity and avatar.
                if object.kind == .vrm, let subject = state.vrm.subjectIgnoringPose(withID: object.id) {
                    Section {
                        Button("人物设置", systemImage: "person.crop.square") { showsAvatarControls = true }
                            .popover(isPresented: $showsAvatarControls) {
                                VRMPhotoControls(scene: state, stage: state.vrm, subject: subject, camera: state.editorCamera,
                                                 includesPlacement: false).id(subject.id)
                            }
                        Button("移除VRM人物", role: .destructive) {
                            state.sceneHistory?.removeSceneObject(object.id)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // The floating inspector is as tall as this form until the window runs out, then the form scrolls.
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
            } action: { _, height in
                reportHeight?(height.rounded(.up))
            }
        } else {
            ContentUnavailableView("未选择对象", systemImage: "cursorarrow.click")
                .frame(height: 150)
                .onAppear { reportHeight?(150) }
        }
    }

    private func nameEditor(for object: SceneObject) -> some View {
        let owner = ObjectEditorOwner(documentRevision: state.openedDocumentRevision, objectID: object.id)
        return ObjectNameEditor(name: object.name, isPerson: object.kind == .vrm) { name in
            guard state.openedDocumentRevision == owner.documentRevision,
                  state.selection == owner.objectID else { return false }
            return state.renameObject(owner.objectID, to: name)
        }
        .id(owner)
    }
}

/// The selected object's position or rotation. Neither the inspector nor this view reads a pose:
/// each field shows the exact live value itself, so a drag or a running step re-evaluates no view.
private struct ObjectPoseFields: View {
    let state: SceneState
    let objectID: UUID
    let rotation: Bool

    private struct FieldID: Hashable {
        let owner: ObjectEditorOwner
        let rotation: Bool
        let axis: Int
    }

    var body: some View {
        // A reopened project or restored snapshot may contain the same object ID.
        let owner = ObjectEditorOwner(documentRevision: state.openedDocumentRevision, objectID: objectID)
        ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
            // One row like a labelled text field: the field takes the width after the label.
            HStack {
                // The field's own label names the axis and unit, so VoiceOver reads it once.
                Text(name)
                    .accessibilityHidden(true)
                LiveCoordinateField(
                    identity: FieldID(owner: owner, rotation: rotation, axis: axis),
                    accessibilityLabel: rotation ? "旋转 \(name)（度）" : "位置 \(name)（米）",
                    value: { [state, rotation] in
                        state.workspaceObject(owner.objectID).map { (rotation ? $0.rotationDegrees : $0.position)[axis] }
                    }
                ) { [state, rotation] value in
                    guard state.openedDocumentRevision == owner.documentRevision, value.isFinite,
                          let current = state.workspaceObject(owner.objectID) else { return }
                    if rotation {
                        var angles = current.rotationDegrees
                        guard angles[axis] != value else { return }
                        angles[axis] = value
                        state.edit("旋转" + current.name) { state.setRotation(angles, for: owner.objectID) }
                    } else {
                        var position = current.position
                        guard position[axis] != value else { return }
                        position[axis] = value
                        state.edit("移动" + current.name) { state.setPosition(position, for: owner.objectID) }
                    }
                }
            }
        }
        .id(owner)
    }
}

/// BX-46: the selected object's size, as Blender's Dimensions and Unity's Inspector Scale (BB-D41). A box edits each
/// axis and a sphere its diameter, in millimetres. Other objects use uniform scale with the resulting extents shown.
/// Each committed field is one history row.
private struct ObjectSizeSection: View {
    let state: SceneState
    let object: SceneObject

    private struct FieldID: Hashable {
        let owner: ObjectEditorOwner
        /// 0–2 for a box axis or a sphere's diameter, 3 for a uniform scale.
        let axis: Int
    }

    var body: some View {
        let owner = ObjectEditorOwner(documentRevision: state.openedDocumentRevision, objectID: object.id)
        Section("尺寸") {
            switch state.resizing(of: object) {
            case .box:
                ForEach(Array(["宽（X，毫米）", "高（Y，毫米）", "深（Z，毫米）"].enumerated()), id: \.offset) { axis, name in
                    field(name, owner: owner, axis: axis)
                }
            case .sphere:
                field("直径（毫米）", owner: owner, axis: 0)
            case .uniform:
                field("缩放（%）", owner: owner, axis: 3)
                let extentLabel = object.kind.roundOpenBalloon == nil ? "外形尺寸（毫米）" : "最大外形尺寸（毫米）"
                LabeledContent(extentLabel, value: Self.dimensions(object.size))
            }
        }
        .id(owner)
    }

    /// The position and rotation rows' AppKit field. It commits as editing ends, as an NSTextField sends its action, so
    /// a value typed before a click that selects another object or starts a viewport drag still reaches this object; a
    /// SwiftUI field hears of the focus change only at the next update, after that click has changed the selection.
    private func field(_ name: String, owner: ObjectEditorOwner, axis: Int) -> some View {
        HStack {
            // The field's own label names the dimension and unit, so VoiceOver reads it once.
            Text(name)
                .accessibilityHidden(true)
            LiveCoordinateField(
                identity: FieldID(owner: owner, axis: axis),
                accessibilityLabel: name,
                value: { [state] in
                    guard let object = state.workspaceObjectIgnoringPose(owner.objectID) else { return nil }
                    if case .uniform(let scale) = state.resizing(of: object) { return scale * 100 }
                    return object.size[min(axis, 2)] * 1000
                }
            ) { [state] value in
                guard state.openedDocumentRevision == owner.documentRevision,
                      let current = state.workspaceObjectIgnoringPose(owner.objectID) else { return }
                switch state.resizing(of: current) {
                case .box:
                    var size = current.size
                    size[min(axis, 2)] = value / 1000
                    state.editSize(size, for: owner.objectID)
                case .sphere:
                    state.editSize(SIMD3(repeating: value / 1000), for: owner.objectID)
                case .uniform:
                    state.editScale(value / 100, for: owner.objectID)
                }
            }
        }
    }

    private static func dimensions(_ size: SIMD3<Float>) -> String {
        (0..<3).map { (size[$0] * 1000).formatted(.number.precision(.fractionLength(0...1))) }.joined(separator: " × ")
    }
}

private struct ObjectNameEditor: View {
    let name: String
    var isPerson = false
    let rename: (String) -> Bool
    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    private var title: String { isPerson ? "人物" : "对象" }

    var body: some View {
        if isEditing {
            TextField(title + "名称", text: $draft)
                .focused($nameFocused)
                .onSubmit(applyName)
                .onExitCommand { isEditing = false }
            HStack {
                Spacer()
                Button("取消") { isEditing = false }
                Button("应用", action: applyName)
                    .disabled(SceneState.validObjectName(draft) == nil)
            }
            .buttonStyle(.borderless)
        } else {
            LabeledContent(title) {
                HStack(spacing: 6) {
                    Text(name)
                        .lineLimit(1)
                    Button("重命名" + title, systemImage: "pencil") {
                        draft = name
                        isEditing = true
                        nameFocused = true
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(isPerson ? "重命名人物。姿势和原件仍按文件内容匹配。" : "重命名对象")
                }
            }
        }
    }

    private func applyName() {
        guard let proposed = SceneState.validObjectName(draft) else { return }
        if proposed == name || rename(proposed) { isEditing = false }
    }
}

private extension SceneObject.Kind {
    var symbol: String {
        switch self {
        case .balloon, .roundOpen: BalloonIcon.fallbackSymbol
        case .sphere: "circle"
        case .box: "cube"
        case .imported: "cube.transparent"
        case .vrm: "person.crop.square"
        }
    }
}

private struct DoublePressTrialSetup: View {
    let state: SceneState
    let balloonID: UUID
    @State private var first: UUID?
    @State private var second: UUID?
    @State private var failure: String?

    var body: some View {
        let assigned = state.doublePressTrialToolIDs(for: balloonID)
        if assigned.count == 2 {
            if let trial = state.doublePressPrototype(for: balloonID) {
                let mode = trial.usesPairedWallExperiment ? "同片内外双壁（V17 试验）"
                    : trial.usesJointSealedSupport ? "封闭双压具（V10 试验）"
                    : trial.usesOpenPadSupport ? "开放双压具（V9）" : "双压具（旧版）"
                LabeledContent("双压具模式", value: mode)
                if let issue = trial.pairedWallIssue {
                    Text(issue.message).foregroundStyle(.secondary)
                }
            }
            ForEach(assigned.indices, id: \.self) { index in
                boundTool(assigned[index], at: index)
            }
            if state.doublePressPrototype(for: balloonID)?.usesPairedWallExperiment == true {
                Text("本次试验只承接已配对的内外壁与轴向移动。保存会保留两件压具和膜的物理状态，重开后保持暂停。")
                    .foregroundStyle(.secondary)
            } else {
                Text("运行物理后，可用移动或旋转手柄压入或移开任一压具。可在持压时用「场景文件」保存，重开后仍暂停。")
                    .foregroundStyle(.secondary)
            }
            Button("解除双压具绑定") {
                let applied = state.edit("解除双压具绑定") { state.removeDoublePressTrial(for: balloonID) }
                failure = applied == true ? nil : "试验仍在接触。请移开压具后再试。"
                if applied == true {
                    first = nil
                    second = nil
                }
            }
            .disabled(!state.canRemoveDoublePressTrial(for: balloonID))
            Text("解除绑定前，请移开两件压具，等待膜恢复原形，打开试验气室。")
                .foregroundStyle(.secondary)
        } else {
            let candidates = state.doublePressTrialCandidates()
            DisclosureGroup("双压具试验") {
                if candidates.count < 2 {
                    Text("请先导入两个闭合长方体 USDZ 压具，并分别开启「固定」。")
                        .foregroundStyle(.secondary)
                } else {
                    toolPicker("第一件压具", selection: $first, candidates: candidates)
                    toolPicker("第二件压具", selection: $second, candidates: candidates)
                    Button("绑定这两件压具") {
                        guard let first, let second else { return }
                        let applied = state.edit("绑定双压具试验") {
                            state.configureDoublePressTrial(for: balloonID, tools: [first, second])
                        }
                        failure = applied == true ? nil : "请撤开压具、等待膜恢复原形，保持气室开放后再绑定。"
                    }
                    .disabled(first == second ||
                        !candidates.contains { $0.id == first } || !candidates.contains { $0.id == second })
                    Text("进行封闭双压具试验时，请在压入之前将「试验气室」设为封闭。")
                        .foregroundStyle(.secondary)
                }
            }
        }
        if let failure { Text(failure).foregroundStyle(.secondary) }
    }

    private func boundTool(_ id: UUID, at index: Int) -> some View {
        let title = index == 0 ? "第一件压具" : "第二件压具"
        return LabeledContent(title) {
            if state.workspaceObjectIgnoringPose(id) != nil {
                Button(label(for: id)) {
                    state.edit("选择压具") { state.selection = id }
                }
                .buttonStyle(.link)
                .help("在场景中选中这件压具")
            } else {
                Text(label(for: id) + "（未关联）").foregroundStyle(.secondary)
            }
        }
    }

    private func toolPicker(_ title: String, selection: Binding<UUID?>, candidates: [SceneObject]) -> some View {
        Picker(title, selection: selection) {
            Text("请选择").tag(UUID?.none)
            ForEach(candidates) { object in
                Text(label(for: object.id)).tag(Optional(object.id))
            }
        }
    }

    private func label(for id: UUID) -> String {
        if let object = state.workspaceObjectIgnoringPose(id), let index = state.workspaceRows.firstIndex(where: { $0.id == id }) {
            return object.name + " · 场景第" + String(index + 1) + "项"
        }
        return state.unavailableResources.first(where: { $0.id == id })?.name ?? "未找到压具"
    }
}
