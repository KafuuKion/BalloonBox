import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct BalloonWorkspaceView: View {
    let documentOpenEvents: WorkspaceDocumentOpenEvents

    private enum ImportKind: Equatable {
        case model, balloon, vrm, vrmPhoto

        var contentTypes: [UTType] {
            switch self {
            case .model: [.usdz] + ["glb", "gltf"].compactMap { UTType(filenameExtension: $0, conformingTo: .data) }
            case .balloon: [.usdz]
            case .vrm, .vrmPhoto: ["vrm", "glb"].compactMap { UTType(filenameExtension: $0, conformingTo: .data) }
            }
        }
    }

    @State private var state = SceneState()
    @State private var panelActions = WorkspacePanelActions(presets: .shared)
    @State private var photography = PhotoBackground()
    @State private var projectPreview = WorkspaceProjectPreview()
    private var vrm: VRMPhotoStage { state.vrm }
    @State private var filePickerVisible = false
    @State private var photoPickerVisible = false
    @State private var staticAssetCatalogVisible = false
    @State private var importKind: ImportKind = .model
    @State private var importError: String?
    @State private var sceneFileBusy = false
    @State private var sceneFileMessage: String?
    @State private var fileDrop = WorkspaceFileDrop()
    @State private var fileDropTargeted = false
    @State private var embedProjectPhoto = false
    @State private var compressProjectFile = false
    /// The file ⌘S writes over in this window.
    @State private var projectFile: SceneDocumentPanels.ProjectFile?
    @State private var savedProjectDocument: SceneDocument?
    @State private var objectExportTask: Task<Void, Never>?
    @State private var objectExportIsWriting = false
    @State private var objectExportError: String?
    @State private var objectExportResult: WorkspaceObjectExport.Result?

    private var editingBusy: Bool {
        workspaceCommandsBusy || state.sceneHistory?.isLoadingImport == true || fileDrop.task != nil
    }

    private var workspaceCommandsBusy: Bool {
        sceneFileBusy || photoPickerVisible || state.sceneHistory?.isHistoryNavigationBlocked == true
    }

    private static let systemOpenReadiness = Publishers.MergeMany(
        [NSWindow.didBecomeKeyNotification, NSWindow.didEndSheetNotification, NSApplication.didBecomeActiveNotification]
            .map { NotificationCenter.default.publisher(for: $0) }
    )

    private var canReceiveFileBatch: Bool {
        fileDrop.hasWindow && state.sceneHistory != nil && !editingBusy && !filePickerVisible &&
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

    private func objectExportReport(_ result: WorkspaceObjectExport.Result) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(result.files.isEmpty && result.failed.isEmpty ? "没有物体可紧裁" : "批量导出结果")
                .font(.headline)
            Text("已导出 \(result.files.count) 个，跳过 \(result.skipped.count) 个，失败 \(result.failed.count) 个。")
            List(result.items, id: \.object.id) { item in
                    LabeledContent(item.object.name, value: item.file?.lastPathComponent
                        ?? item.failure ?? "当前画幅没有可见像素")
            }
            Text("需要保留不可见物体的透明文件时，选择「整画幅」。")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("完成") { objectExportResult = nil }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 440, minHeight: 270)
    }

    private var fileDropWindow: some View {
        WorkspaceDropWindow(drop: fileDrop)
            .focusedSceneValue(\.workspaceProjectSave, projectSaveActions)
            .onReceive(Self.systemOpenReadiness) { _ in
                Task { @MainActor in updateFileReadiness() }
            }
    }

    var body: some View {
        WorkspacePanels(
            actions: panelActions,
            sceneList: SceneObjectList(state: state, relink: { record in
                Task { await relinkResource(record) }
            }, relinkAvatar: { record in
                Task { await relinkAvatar(record) }
            }, canExport: objectExportTask == nil && !editingBusy, export: exportObjects),
            viewport: WorkspaceViewport(scene: state, photography: photography, vrm: vrm, projectPreview: projectPreview,
                                        navigationEnabled: !editingBusy && !filePickerVisible)
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity),
            inspector: ObjectInspector(state: state)
                .frame(idealWidth: 274, maxWidth: .infinity, maxHeight: .infinity)
        )
        .focusedSceneValue(\.workspaceEditScene, workspaceCommandsBusy || filePickerVisible ? nil : state)
        .focusedSceneValue(\.workspaceFocusPanels, editingBusy || filePickerVisible ? nil : panelActions)
        .disabled(editingBusy)
        .background(fileDropWindow)
        .onDrop(of: [.fileURL], isTargeted: $fileDropTargeted, perform: receiveDroppedFiles)
        .overlay {
            if fileDropTargeted && !editingBusy && !filePickerVisible {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(5)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            let missing = state.unavailableResourceNames(photography: photography, avatarStage: vrm)
            let affectedIDs = vrm.anchorPenetrationActorIDs
            let affected = affectedIDs.isEmpty ? [] : vrm.subjects.filter { affectedIDs.contains($0.id) }
            VStack(spacing: 4) {
                if !missing.isEmpty {
                    Text("暂时无法读取「\(missing.joined(separator: "、"))」。可继续编辑并保存项目。恢复资源后可导出照片。")
                        .font(.callout)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
                if state.isPaused, let hold = state.physicsHold {
                    Label(hold.message, systemImage: "pause.circle")
                        .font(.callout)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
                if !affected.isEmpty {
                    let names = affected.map { $0.avatar.name }.joined(separator: "、")
                    Label("「\(names)」的弹簧骨因锚点穿入暂停。可移开或停用锚点。", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(8)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            if let message = state.sceneHistory?.lastErrorMessage {
                Text(message)
                    .font(.callout)
                    .padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) { droppedUSDZChoices }
        .overlay(alignment: .bottom) { objectExportStatus }
        .sheet(item: $objectExportResult) { result in
            objectExportReport(result)
        }
        .alert("无法导出物体", isPresented: Binding(get: { objectExportError != nil }, set: {
            if !$0 { objectExportError = nil }
        })) {
            Button("好") { objectExportError = nil }
        } message: {
            Text(objectExportError ?? "")
        }

        .onAppear {
            state.installActionHistory(photography: photography, panels: panelActions, preferences: .standard)
            panelActions.sceneHistory = state.sceneHistory
            drainSystemOpenQueue()
        }
        .onChange(of: documentOpenEvents.pendingBatchCount) { drainSystemOpenQueue() }
        .onChange(of: canReceiveFileBatch) { updateFileReadiness() }
        .onDisappear {
            fileDrop.task?.cancel()
            state.sceneHistory?.cancelPendingImport()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let history = state.sceneHistory {
                    ProjectHistoryButton(history: history, workspaceBusy: workspaceCommandsBusy || filePickerVisible)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                if let history = state.sceneHistory, history.isLoadingImport {
                    Button("取消导入", systemImage: "xmark.circle") { history.cancelPendingImport() }
                        .help("正在载入文件。点按或使用⌘Z取消。")
                }
            }
            ToolbarItem(placement: .navigation) {
                Button {
                    panelActions.toggle(.scene)
                } label: {
                    Label("场景层级", systemImage: "sidebar.left")
                }
                .help("显示或隐藏场景层级")
                .disabled(editingBusy)
            }
            ToolbarItem(placement: .navigation) {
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
                    Button("本机静态资产…", systemImage: "square.grid.2x2") { staticAssetCatalogVisible = true }
                    Button("导入VRM人物…", systemImage: "person.crop.square") { chooseFile(.vrm) }
                    } label: {
                    Label("添加对象", systemImage: "plus")
                }
                .disabled(editingBusy)
            }
            ToolbarItem(placement: .primaryAction) { projectFileMenu }
            ToolbarItem(placement: .primaryAction) {
                WorkspaceCameraViewsMenu(scene: state)
                    .disabled(editingBusy || filePickerVisible || (photography.showsPreview && !photography.isStudio))
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("导入照片背景…", systemImage: "photo.badge.plus") { choosePhoto() }
                    Button("导入VRM人物…", systemImage: "person.crop.square") { chooseFile(.vrmPhoto) }
                    Toggle(photography.isStudio ? "显示场景摄影" : "显示固定机位预览", isOn: Binding(
                        get: { photography.showsPreview },
                        set: { visible in
                            state.edit("切换摄影预览") {
                                if visible { photography.presentScene(camera: state.editorCamera) }
                                else { photography.showsPreview = false }
                            }
                        }
                    ))
                    Toggle("HDR渲染", isOn: Binding(
                        get: { photography.isHDREnabled },
                        set: { value in state.edit("HDR渲染") { photography.setHDREnabled(value) } }
                    ))
                    Toggle("写实静帧", isOn: Binding(
                        get: { photography.isPhotorealistic },
                        set: { value in state.edit("写实静帧") { photography.setPhotorealistic(value) } }
                    ))
                    if let selected = state.selectedObject, case .imported(let model) = selected.kind {
                        let hasExactH = model.supportsRoundNormalH
                        Picker("选中USDZ的摄影材质", selection: Binding(
                            get: {
                                let selectedMaterial = photography.membraneMaterials[selected.id]
                                return selectedMaterial == .roundNormalH && !hasExactH ? nil : selectedMaterial
                            },
                            set: { value in
                                guard value != .roundNormalH || hasExactH else { return }
                                state.edit("修改摄影材质") { photography.setMembraneMaterial(value, for: selected.id) }
                            }
                        )) {
                            Text("原模型材质").tag(nil as PhotoMembraneMaterial?)
                            ForEach(PhotoMembraneMaterial.allCases.filter { $0 != .roundNormalH || hasExactH }) { material in
                                Text(material.title).tag(Optional(material))
                            }
                        }
                        .help("用于有内外壁的网格，仅影响写实静帧。")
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
                    if let avatarID = vrm.activeID {
                        Button("移除VRM人物", systemImage: "person.crop.circle.badge.minus") {
                            state.sceneHistory?.removeSceneObject(avatarID)
                        }
                    }
                } label: {
                    Label("摄影", systemImage: "camera")
                }
                .disabled(editingBusy)
            }
            ToolbarItem(placement: .primaryAction) {
                let hold = state.isPaused ? state.physicsHold : nil
                Button {
                    state.edit(state.isPaused ? "继续物理" : "暂停物理") { state.isPaused.toggle() }
                } label: {
                    Label(
                        state.isPaused ? "继续物理" : "暂停物理",
                        systemImage: state.isPaused ? "play.fill" : "pause.fill"
                    )
                }
                .disabled(editingBusy || hold?.blocksResume == true)
                .help(hold?.message ?? (state.isPaused ? "继续场景物理" : "暂停场景物理，仍可布置对象"))
            }
            ToolbarItem(placement: .primaryAction) {
                WorkspaceLayoutMenu(actions: panelActions, presets: .shared)
                    .disabled(editingBusy || filePickerVisible)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    panelActions.toggle(.inspector)
                } label: {
                    Label("检查器", systemImage: "sidebar.right")
                }
                .help("显示或隐藏检查器")
                .disabled(editingBusy)
            }
        }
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
        .task { await runSimulation() }
    }

    private func runSimulation() async {
        let clock = ContinuousClock()
        var lastFrame = clock.now
        var deadline = lastFrame
        var revision = state.simulationClockRevision
        while !Task.isCancelled {
            // Keep a 60 Hz cadence: the step's own work no longer adds to the wait.
            // After a long step, still leave the main actor half a frame for input and drawing.
            deadline = max(deadline + .nanoseconds(16_666_667), clock.now + .milliseconds(8))
            do {
                try await clock.sleep(until: deadline, tolerance: .milliseconds(1))
            } catch {
                return
            }
            let frame = clock.now
            let elapsed = (frame - lastFrame).components
            let duration = Float(elapsed.seconds) + Float(elapsed.attoseconds) * 1e-18
            let currentRevision = state.simulationClockRevision
            if revision == currentRevision { state.advance(by: min(duration, 0.05)) }
            revision = currentRevision
            lastFrame = frame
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
            Button("打开项目…", systemImage: "folder") { Task { await openScene() } }
            Button("保存项目", systemImage: "square.and.arrow.down") { Task { await saveScene() } }
            Button("另存项目…", systemImage: "square.and.arrow.down.on.square") { Task { await saveScene(choosingFile: true) } }
            Button("重新载入当前项目", systemImage: "arrow.clockwise") { Task { await openScene(reloadingCurrent: true) } }
                .disabled(projectFile == nil)
        } label: {
            Label("场景文件", systemImage: "doc")
        }
        .disabled(editingBusy || filePickerVisible)
    }

    private var projectSaveActions: WorkspaceProjectSaveActions? {
        guard !editingBusy, !filePickerVisible else { return nil }
        return WorkspaceProjectSaveActions(save: { Task { await saveScene() } },
                                           saveAs: { Task { await saveScene(choosingFile: true) } })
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
        do {
            let document = try state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout)
            let preview = await projectPreview.capture(photography: photography)?.encoded()
            var chosen = choosingFile ? nil : inPlaceProjectSave(for: document)
            if chosen == nil { chosen = await chooseProjectSave(for: document) }
            guard let selection = chosen else { return }
            let embeddedOriginal = try await SceneProjectFile.write(document, to: selection.url, embedPhoto: selection.embedPhoto,
                                                                  compressed: selection.compressed,
                                                                  originalPhoto: photography.embeddedOriginal, preview: preview)
            photography.retainEmbeddedOriginal(embeddedOriginal)
            rememberProjectSave(selection, document: document)
        } catch is CancellationError {
            return
        } catch {
            sceneFileMessage = "无法保存项目。\n\(error.localizedDescription)"
        }
    }

    private func rememberProjectSave(_ selection: SceneDocumentPanels.SaveSelection, document: SceneDocument) {
        if document.photography != nil { embedProjectPhoto = selection.embedPhoto }
        compressProjectFile = selection.compressed
        projectFile = SceneDocumentPanels.ProjectFile(selection.url)
        savedProjectDocument = document
    }

    private func canEmbedProjectPhoto(_ document: SceneDocument) -> Bool {
        photography.photo != nil && document.photography?.resource.sha256 != nil
    }

    /// The same options the panel would start with, when they keep the current file's format.
    private func inPlaceProjectSave(for document: SceneDocument) -> SceneDocumentPanels.SaveSelection? {
        guard let projectFile, projectFile.acceptsInPlaceSave, projectFile.matches(compressed: compressProjectFile) else { return nil }
        let hasPhoto = document.photography != nil
        // An embedded original that can no longer be embedded changes what the file holds.
        guard !hasPhoto || !embedProjectPhoto || canEmbedProjectPhoto(document) else { return nil }
        return SceneDocumentPanels.SaveSelection(url: projectFile.url, embedPhoto: hasPhoto && embedProjectPhoto,
                                                 compressed: compressProjectFile)
    }

    private func chooseProjectSave(for document: SceneDocument) async -> SceneDocumentPanels.SaveSelection? {
        await SceneDocumentPanels.chooseSave(hasPhoto: document.photography != nil,
            canEmbedPhoto: canEmbedProjectPhoto(document),
            embedPhoto: embedProjectPhoto, compressed: compressProjectFile, current: projectFile?.url,
            window: fileDrop.window)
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
        guard let url = destination, reloadingCurrent || projectFile?.identifies(url) != true else { return }
        let action = reloadingCurrent ? "重新载入项目" : "打开项目"
        do {
            let project = try await SceneProjectFile.load(from: url)
            if reloadingCurrent, try await !prepareProjectReload() { return }
            try await resolvePendingModelRolesBeforeOpeningProject()
            if try await !applySceneProject(project, from: url, action: action),
               let message = state.sceneHistory?.lastErrorMessage {
                sceneFileMessage = message
            }
        } catch is CancellationError {
            return
        } catch {
            sceneFileMessage = "无法\(action)。\n\(error.localizedDescription)"
        }
    }

    private func prepareProjectReload() async throws -> Bool {
        let current = try state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout)
        let edited = savedProjectDocument != current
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
            guard let copy = await chooseProjectSave(for: current) else { return false }
            if projectFile?.identifies(copy.url) == true {
                sceneFileMessage = "请选择其他文件名，保留当前项目的磁盘版本。"
                return false
            }
            let preview = await projectPreview.capture(photography: photography)?.encoded()
            try Task.checkCancellation()
            try await WorkspaceFileDrop.saveProjectCopy(current, using: copy,
                                                         originalPhoto: photography.embeddedOriginal, preview: preview)
            return true
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    @discardableResult
    private func applySceneProject(_ project: SceneProjectFile, from url: URL, action: String) async throws -> Bool {
        let document = project.document
        let background = try await PhotoBackground.prepareDocumentPhotography(document.photography,
                                                                               embeddedOriginal: project.originalPhoto)
        if project.originalPhoto != nil, case .unavailable = background {
            throw PhotoCheckError("内嵌背景原图无法读取，也未找到经校验的外部原图。")
        }
        try Task.checkCancellation()
        let opensPhotoPreview = document.checkpoint?.photoConfiguration?.showsPreview
            ?? document.photography?.showsPreview ?? false
        let applied = try await state.asyncEdit(action) {
            try await state.open(document, prepareWorkspaceAvatars: !opensPhotoPreview, projectURL: url)
            photography.applyDocumentPhotography(background, workspaceCamera: state.editorCamera,
                                                 configuration: document.checkpoint?.photoConfiguration)
            if let layout = document.checkpoint?.panelLayout { panelActions.restoreLayout(layout) }
            state.isPaused = true
            return true
        } ?? false
        if applied {
            embedProjectPhoto = photography.embeddedOriginal != nil
            compressProjectFile = project.isCompressed
            projectFile = SceneDocumentPanels.ProjectFile(url)
            savedProjectDocument = try? state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout)
        }
        return applied
    }

    private func receiveDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        guard canReceiveFileBatch, let history = state.sceneHistory, !providers.isEmpty else { return false }
        let loads = providers.map(WorkspaceDroppedFile.receive)
        startFileBatch(history: history) {
            var files: [WorkspaceDroppedFile] = []
            var failures: [String] = []
            for load in loads {
                for await result in load {
                    switch result {
                    case .success(let file): files.append(file)
                    case .failure(let error): failures.append(error.localizedDescription)
                    }
                }
            }
            return (files, failures)
        }
        return true
    }

    private func updateFileReadiness() {
        if !editingBusy { panelActions.controller?.restoreKeyboardPaneAfterFileBatch() }
        drainSystemOpenQueue()
    }

    private func drainSystemOpenQueue() {
        guard let history = state.sceneHistory, let window = fileDrop.window else { return }
        let ready = canReceiveFileBatch && NSApp.isActive && window.isKeyWindow && window.attachedSheet == nil
        guard let batch = documentOpenEvents.takeNextBatch(ifReady: ready) else { return }
        startFileBatch(history: history) { batch }
    }

    private func startFileBatch(history: ProjectActionHistory,
                                load: @escaping @MainActor () async -> ([WorkspaceDroppedFile], [String])) {
        panelActions.controller?.rememberKeyboardPaneForFileBatch()
        fileDrop.task = Task { @MainActor in
            defer { fileDrop.task = nil }
            let (files, loadFailures) = await load()
            var failures = loadFailures
            var batch = WorkspaceFileBatch(files)
            var didReplaceProject = false
            while let file = batch.next() {
                guard !Task.isCancelled else { return }
                let reportFailure: (Error) -> Void = { error in
                    failures.append("「\(file.failureName(in: files))」\n\(error.localizedDescription)")
                }
                do {
                    switch try await file.resolvedKind() {
                    case .project:
                        let replaced = try await replaceDroppedProject(file.url, history: history,
                                                                       hasDependentFiles: batch.hasDependentFiles)
                        if replaced {
                            didReplaceProject = true
                        } else {
                            batch.skipDependentFiles()
                        }
                    case .model, .glb:
                        var needsRole: ImportedModel?
                        let loading = history.startDroppedModelImport(from: file.url, onAmbiguous: {
                            needsRole = $0
                        }, onError: reportFailure)
                        await loading?.value
                        if let model = needsRole {
                            if batch.hasPendingPose {
                                try await resolveDroppedModelRole(model, history: history)
                            } else {
                                fileDrop.modelsNeedingRole.append(model)
                            }
                        }
                    case .vrm:
                        let loading = history.startVRMImport(from: file.url, showPhotography: false,
                                                             preservePhotography: true, onError: reportFailure)
                        await loading?.value
                    case .pose:
                        try await replaceDroppedPose(file.url)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    reportFailure(error)
                    if file.kind == .project, !didReplaceProject, !batch.hasPendingProject {
                        batch.skipDependentFiles()
                    }
                }
            }
            history.reportFileImportFailures(failures)
        }
    }

    private func resolvePendingModelRolesBeforeOpeningProject() async throws {
        guard let history = state.sceneHistory else { return }
        while let model = fileDrop.modelsNeedingRole.first {
            try await resolveDroppedModelRole(model, history: history,
                                               message: "此文件已拖入当前项目。选定导入方式或取消后，将继续打开新项目。")
            fileDrop.modelsNeedingRole.removeFirst()
        }
    }

    private func resolveDroppedModelRole(_ model: ImportedModel, history: ProjectActionHistory,
                                         message: String = "") async throws {
        let response = await fileDrop.ask("选择「\(model.name)」的导入方式",
                                          message: message, buttons: ["作为3D物体", "作为气球", "取消"])
        try Task.checkCancellation()
        switch response {
        case .alertFirstButtonReturn?: history.commitDroppedModel(model, asBalloon: false)
        case .alertSecondButtonReturn?: history.commitDroppedModel(model, asBalloon: true)
        default: break
        }
    }

    private func replaceDroppedProject(_ url: URL, history: ProjectActionHistory, hasDependentFiles: Bool) async throws -> Bool {
        if projectFile?.identifies(url) == true { return true }
        let project = try await SceneProjectFile.load(from: url)
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }

        try await resolvePendingModelRolesBeforeOpeningProject()
        let canKeepInHistory = history.limit > 0
        let buttons = canKeepInHistory ? ["保存副本并替换…", "替换", "取消"] : ["保存副本并替换…", "取消"]
        var message = canKeepInHistory
            ? "保存副本可保留当前项目的未保存编辑。直接替换后，可用 ⌘Z 回到当前项目。"
            : "当前操作历史已关闭。请先将当前项目保存为新副本。"
        if hasDependentFiles { message += "\n取消替换将跳过本批次中的姿势和场景资源。" }
        let response = await fileDrop.ask("用「\(url.lastPathComponent)」替换当前项目？",
                                          message: message, buttons: buttons)
        if response == .alertFirstButtonReturn {
            let copy = try state.makeProjectDocument(photography: photography, panelLayout: panelActions.layout)
            let embeddedOriginal = photography.embeddedOriginal
            let preview = await projectPreview.capture(photography: photography)?.encoded()
            guard let selection = await chooseProjectSave(for: copy)
            else { return false }
            try Task.checkCancellation()
            try await WorkspaceFileDrop.saveProjectCopy(copy, using: selection, originalPhoto: embeddedOriginal,
                                                     preview: preview)
            rememberProjectSave(selection, document: copy)
        } else if response != .alertSecondButtonReturn || !canKeepInHistory {
            return false
        }
        try Task.checkCancellation()
        return try await applySceneProject(project, from: url, action: "替换当前项目")
    }

    private func replaceDroppedPose(_ url: URL) async throws {
        let preset = try VRMPosePreset.read(from: url)
        let plan = try WorkspacePoseDropPlan(preset: preset, stage: vrm, selectedID: state.selection)

        sceneFileBusy = true
        defer { sceneFileBusy = false }

        let target: WorkspacePoseTarget
        if let preferred = plan.preferred {
            let response = await fileDrop.ask("替换「\(preferred.name)」的当前姿势？",
                                              message: "将应用「\(url.lastPathComponent)」。替换后可用 ⌘Z 撤回。",
                                              buttons: ["替换姿势", "取消"])
            guard response == .alertFirstButtonReturn else { return }
            target = preferred
        } else {
            let picker = WorkspacePosePicker(frame: NSRect(x: 0, y: 0, width: 460, height: 26), pullsDown: false)
            picker.addItem(withTitle: "选择人物…")
            for candidate in plan.compatible { picker.addItem(withTitle: candidate.choiceTitle) }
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

    @ViewBuilder
    private var droppedUSDZChoices: some View {
        if let model = fileDrop.modelsNeedingRole.first {
            VStack(alignment: .leading, spacing: 8) {
                Text("选择「\(model.name)」的导入方式")
                    .font(.callout)
                HStack {
                    Button("作为3D物体") { finishDroppedUSDZ(asBalloon: false) }
                    Button("作为气球") { finishDroppedUSDZ(asBalloon: true) }
                    Button("取消") { finishDroppedUSDZ(asBalloon: nil) }
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(12)
            .disabled(editingBusy || filePickerVisible)
        }
    }

    private func finishDroppedUSDZ(asBalloon: Bool?) {
        guard !editingBusy, !filePickerVisible, let model = fileDrop.modelsNeedingRole.first else { return }
        if let asBalloon {
            guard let history = state.sceneHistory else { return }
            history.commitDroppedModel(model, asBalloon: asBalloon)
            guard history.lastErrorMessage == nil else { return }
        }
        fileDrop.modelsNeedingRole.removeFirst()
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

    private func exportObjects(_ ids: Set<UUID>, layout: ObjectExportLayout,
                               framing: ObjectExportFraming, format: ObjectExportFormat) {
        guard objectExportTask == nil, !editingBusy, !ids.isEmpty else { return }
        let objects = state.workspaceRows.compactMap { row -> WorkspaceObjectExport.Object? in
            guard case .object(let object) = row, ids.contains(object.id) else { return nil }
            return .init(id: object.id, name: object.name)
        }
        guard objects.count == ids.count else { return }
        do {
            let missing = state.unavailableResourceNames(photography: photography, avatarStage: vrm)
            guard missing.isEmpty else {
                throw PhotoCheckError("请先重新关联：" + missing.joined(separator: "、"))
            }
            let request = try photography.prepareRender(objects: state.objects, avatars: vrm.subjects,
                allowHiddenStudio: true, workspaceCamera: state.editorCamera, membraneSurfaces: state.membraneSurfaces,
                importedMembranes: state.importedMembraneSurfaces)
            let job = WorkspaceObjectExport(request: request, objects: objects, layout: layout,
                                            framing: framing, format: format)
            let window = NSApp.keyWindow
            objectExportTask = Task { @MainActor in
                defer {
                    objectExportTask = nil
                    objectExportIsWriting = false
                }
                guard let destination = await job.chooseDestination(window: window), !Task.isCancelled else { return }
                objectExportIsWriting = true
                let worker = Task.detached(priority: .userInitiated) { try job.write(to: destination) }
                do {
                    let result = try await withTaskCancellationHandler {
                        try await worker.value
                    } onCancel: { worker.cancel() }
                    if !Task.isCancelled, !result.skipped.isEmpty || !result.failed.isEmpty { objectExportResult = result }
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

    private func relinkResource(_ record: SceneDocument.Object) async {
        guard !editingBusy, !filePickerVisible else { return }
        sceneFileBusy = true
        state.beginDocumentOperation()
        defer {
            state.endDocumentOperation()
            sceneFileBusy = false
        }
        guard let url = await SceneDocumentPanels.chooseResource(for: record) else { return }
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

private struct SceneObjectList: View {
    let state: SceneState
    let relink: (SceneDocument.Object) -> Void
    let relinkAvatar: (SceneDocument.Avatar) -> Void
    let canExport: Bool
    let export: (Set<UUID>, ObjectExportLayout, ObjectExportFraming, ObjectExportFormat) -> Void

    var body: some View {
        List(selection: Binding(get: { state.listSelectionIDs }, set: { selected in
            guard state.listSelectionIDs != selected else { return }
            state.edit("选择对象") { state.selectWorkspaceRows(selected) }
        })) {
            ForEach(state.workspaceRows) { row in
                switch row {
                case .object(let object):
                    let springPaused = object.kind == .vrm && state.vrm.isSpringPaused(for: object.id)
                    HStack {
                        Label {
                            Text(object.name)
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
                        if springPaused {
                            Image(systemName: "pause.fill")
                                .foregroundStyle(.secondary)
                                .help("此人物的发束已独立暂停")
                                .accessibilityLabel("此人物的发束已独立暂停")
                        }
                        if state.penetrationHighlightIDs.contains(object.id) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .accessibilityLabel(object.kind == .vrm ? "锚点穿入人物碰撞体" : "与其他物体穿入")
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(object.isPhotographySet ? "摄影布景" : object.isBalloon ? "气球" : "")
                    .tag(object.id)

                case .unavailable(let record):
                    unavailableRow(record.name, id: record.id, canRelink: true) { relink(record) }
                case .unavailableAvatar(let record):
                    unavailableRow(SceneDocumentPanels.unavailableAvatarName(record, in: state.vrm), id: record.id,
                                   canRelink: record.resource.sha256 != nil) {
                        relinkAvatar(record)
                    }
                }
            }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if !ids.isEmpty {
                Menu("导出物体", systemImage: "square.and.arrow.up") {
                    if ids.count == 1 {
                        exportFormats(ids, layout: .merged)
                    } else {
                        Menu("合并为一张") { exportFormats(ids, layout: .merged) }
                        Menu("分别导出") { exportFormats(ids, layout: .separate) }
                    }
                }
                .disabled(!canExport)
                removeButton(ids)
            }
        }
        .onDeleteCommand {
            WorkspaceSceneDeleteCommand.perform(in: NSApp.keyWindow, event: NSApp.currentEvent, scene: state)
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
        .frame(idealWidth: 180)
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

    private func unavailableRow(_ name: String, id: UUID, canRelink: Bool, relink: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(name, systemImage: "exclamationmark.triangle")
                .lineLimit(1)
                .help(name)
            HStack {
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

private struct ObjectInspector: View {
    let state: SceneState
    @State private var showsAvatarControls = false
    @State private var airChamberFailure: UUID?

    // The same object can offer several inspector drafts. Their Form
    // identities must remain distinct while each resets at a new object.
    private enum InspectorDraftID: Hashable {
        case doublePress(UUID)
        case sculpt(UUID)
        case force(UUID)
    }

    private func chamberFailureMessage(for id: UUID) -> String {
        let tools = state.doublePressTrialToolIDs(for: id)
        if tools.contains(where: { state.workspaceObject($0) == nil }) {
            return "请先在场景列表中重新关联缺少的压具。"
        }
        if state.importedMembraneSurfaces[id] != nil {
            return "请先撤开压具，待膜恢复原形后再切换气室。"
        }
        return "无法建立当前试验气室。请检查压具与原网格。"
    }

    var body: some View {
        if let object = state.selectedObject {
            Form {
                Section {
                    LabeledContent("对象", value: object.name)
                    if object.kind == .vrm, state.vrm.hasSpringPlayback(for: object.id) {
                        LabeledContent("此人物发束", value: state.vrm.isSpringPaused(for: object.id) ? "已独立暂停" : "跟随场景物理")
                    }
                    if object.isBalloon {
                        if case .imported(let model) = object.kind {
                            LabeledContent("几何", value: "原始USDZ网格")
                            LabeledContent("动力学", value: "刚体平移")
                            LabeledContent("USDZ道具接触", value: model.rigidContact == nil ? "无可用三角面" : "原网格三角面")
                            if model.localMembraneMesh != nil {
                                Toggle("局部试验膜", isOn: Binding(
                                    get: { state.importedMembraneEnabled(for: object.id) },
                                    set: { value in state.edit("切换局部试验膜") { state.setImportedMembrane(value, for: object.id) } }
                                ))
                                .disabled(!object.fixed)
                                .help("固定中心时，可用导入的USDZ道具压动原网格的局部内外膜。")
                                if state.importedMembraneEnabled(for: object.id) {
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
                                LabeledContent("膜形变", value: "此网格尚未接入")
                            }
                        } else {
                            let membrane = state.membraneDisplaySurfaces[object.id]
                            LabeledContent("几何", value: membrane.map { $0.usesHeartDisplay ? "Heart P3试验形变" : "试验三角膜" }
                                           ?? SceneViewport.balloonGeometryName)
                            LabeledContent("材质", value: "预览材质")
                            LabeledContent("动力学", value: membrane == nil ? "几何代理" : "有限面膜形变 · 中心代理")
                            Toggle("试验膜碰撞", isOn: Binding(
                                get: { state.membraneDisplaySurfaces[object.id] != nil },
                                set: { value in state.edit("切换试验膜碰撞") { state.setExperimentalMembrane(value, for: object.id) } }
                            ))
                            .help("使用可识别的导入闭合凸面求解试验膜接触。3D视口和摄影共用形变轮廓。")
                        }
                    } else if case .imported(let model) = object.kind {
                        LabeledContent("格式", value: "USDZ")
                        Toggle("用作摄影布景", isOn: Binding(
                            get: { state.objects.first(where: { $0.id == object.id })?.isPhotographySet ?? false },
                            set: { value in state.edit("切换摄影布景") { state.setPhotographySet(value, for: object.id) } }
                        ))
                        .help("在布景表面拖动可环绕相机。从层级选中后可用手柄或检查器调整布景。")
                        let coverage = state.importedMembraneCoverage(for: object.id)
                        let surfaces = coverage.isComplete ? "导入凸面" : "部分导入凸面"
                        LabeledContent("刚性碰撞", value: model.rigidContact == nil ? "无可用三角面" : "原网格三角面")
                        if coverage.hasSolids { LabeledContent("试验膜接触", value: surfaces) }
                    }
                    if object.supportsFixing {
                        Toggle(object.isBalloon ? "固定几何中心" : "固定", isOn: Binding(
                            get: { state.workspaceObject(object.id)?.fixed ?? object.fixed },
                            set: { value in
                                let action = value ? "固定\(object.name)" : "解除\(object.name)固定"
                                state.edit(action) { state.setFixed(value, for: object.id) }
                            }
                        ))
                        .help(object.isBalloon ? "解除固定后，此气球受重力和场景碰撞影响。"
                              : "固定后仍可手动移动和旋转。解除固定后，道具受重力和场景碰撞影响。")
                    }
                }
                if state.canEditImportedSurfaceSculpt(on: object.id),
                   object.kind != .balloon || SceneViewport.canAuthorBuiltinHeartSculpt {
                    ImportedSurfaceSculptEditor(scene: state, objectID: object.id)
                        .id(InspectorDraftID.sculpt(object.id))
                }
                if state.canEditImportedSurfaceForce(on: object.id) {
                    Section("局部持续施力（试验）") {
                        ImportedSurfaceForceEditor(scene: state, objectID: object.id)
                    }
                    .id(InspectorDraftID.force(object.id))
                } else if state.parkedImportedSurfaceForces[object.id] != nil {
                    Section("局部持续施力（试验）") {
                        Label("已停放，暂不作用。重新固定气球，需要时开启局部试验膜，即恢复原设置。",
                              systemImage: "parkingsign.circle")
                            .foregroundStyle(.secondary)
                    }
                }
                if state.supportsSurfaceAnchor(on: object.id) {
                    Section("局部锚点（试验）") {
                        if let anchor = state.importedSurfaceAnchor(on: object.id) {
                            Toggle("启用锚点", isOn: Binding(
                                get: { state.importedSurfaceAnchor(on: object.id)?.isEnabled ?? false },
                                set: { enabled in
                                    state.edit(enabled ? "启用局部锚点" : "禁用局部锚点") {
                                        state.setSurfaceAnchorEnabled(enabled, on: object.id)
                                    }
                                }
                            ))
                            ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
                                ObjectCoordinateField(name: name, value: anchor.worldTargetMetres[axis]) { value in
                                    guard state.selection == object.id,
                                          let live = state.importedSurfaceAnchor(on: object.id) else { return }
                                    var target = live.worldTargetMetres
                                    target[axis] = value
                                    guard target != live.worldTargetMetres else { return }
                                    state.edit("移动局部锚点") { state.moveSurfaceAnchor(on: object.id, to: target) }
                                }
                                .accessibilityLabel("锚点世界位置 \(name)（米）")
                            }
                            .id(object.id)
                            if !state.canSolveSurfaceAnchor(on: object.id) {
                                Text("封闭气室或双压具试验期间保留锚点，切回单压具开放膜后恢复固定。")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(anchor.isEnabled ? "拖动锚点可移动固定的局部膜。"
                                     : "拖动锚点只移动标记。再次启用会把同一块局部膜固定到新位置。")
                                    .foregroundStyle(.secondary)
                            }
                            Button("移除锚点", role: .destructive) {
                                state.edit("移除局部锚点") { state.removeSurfaceAnchor(on: object.id) }
                            }
                        } else if state.canSolveSurfaceAnchor(on: object.id) {
                            Text("右键点按气球表面，选择「在此添加局部锚点」。")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("位置（米）") {
                    coordinates(for: object, rotation: false)
                }
                Section("旋转（度）") {
                    coordinates(for: object, rotation: true)
                }
                if object.kind == .vrm, let subject = state.vrm.subject(withID: object.id) {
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
        } else {
            ContentUnavailableView("未选择对象", systemImage: "cursorarrow.click")
        }
    }

    private func coordinates(for object: SceneObject, rotation: Bool) -> some View {
        ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { axis, name in
            ObjectCoordinateField(
                name: name,
                value: (rotation ? object.rotationDegrees : object.position)[axis]
            ) { value in
                guard value.isFinite, let current = state.workspaceObject(object.id) else { return }
                if rotation {
                    var angles = current.rotationDegrees
                    guard angles[axis] != value else { return }
                    angles[axis] = value
                    state.edit("旋转" + current.name) { state.setRotation(angles, for: object.id) }
                } else {
                    var position = current.position
                    guard position[axis] != value else { return }
                    position[axis] = value
                    state.edit("移动" + current.name) { state.setPosition(position, for: object.id) }
                }
            }
            .accessibilityLabel("\(rotation ? "旋转" : "位置") \(name)")
        }
        .id(object.id)
    }
}

private extension SceneObject.Kind {
    var symbol: String {
        switch self {
        case .balloon: BalloonIcon.fallbackSymbol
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
            Text("解除绑定前，请移开两件压具，等待膜恢复原形，打开试验气室并暂停。")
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
                        failure = applied == true ? nil : "请撤开压具、等待膜恢复原形，保持气室开放并暂停后再绑定。"
                    }
                    .disabled(!state.isPaused || first == second ||
                        !candidates.contains { $0.id == first } || !candidates.contains { $0.id == second })
                    Text("暂停并绑定。进行封闭双压具试验时，请在压入之前将「试验气室」设为封闭。")
                        .foregroundStyle(.secondary)
                }
            }
        }
        if let failure { Text(failure).foregroundStyle(.secondary) }
    }

    private func boundTool(_ id: UUID, at index: Int) -> some View {
        let title = index == 0 ? "第一件压具" : "第二件压具"
        return LabeledContent(title) {
            if state.workspaceObject(id) != nil {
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
        if let object = state.workspaceObject(id), let index = state.workspaceRows.firstIndex(where: { $0.id == id }) {
            return object.name + " · 场景第" + String(index + 1) + "项"
        }
        return state.unavailableResources.first(where: { $0.id == id })?.name ?? "未找到压具"
    }
}
