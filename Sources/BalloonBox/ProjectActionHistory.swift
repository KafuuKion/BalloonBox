import Foundation
import Observation

/// One timeline per workspace. Both ends matter when physics runs between gestures.
@MainActor @Observable
final class ProjectActionHistory {
    struct Row: Identifiable {
        let id: UUID
        let title: String
    }

    private struct LayoutBoundary {
        let window: WorkspacePanelActions.Layout
        let startup: WorkspacePanelActions.Layout?
    }

    private enum Boundary {
        case project(ProjectHistorySnapshot)
        case layout(LayoutBoundary)
        /// A view change only. Restoring it leaves objects, membranes, springs and physics running on.
        /// Without a background photo the studio projection camera follows the view, so it is kept alongside.
        case camera(WorkspaceCamera, studio: WorkspaceCamera?)

        var projectSnapshot: ProjectHistorySnapshot? {
            guard case let .project(snapshot) = self else { return nil }
            return snapshot
        }

        var isLayout: Bool {
            guard case .layout = self else { return false }
            return true
        }

        @MainActor var camera: WorkspaceCamera? {
            switch self {
            case let .project(snapshot): snapshot.camera
            case .layout: nil
            case let .camera(camera, _): camera
            }
        }

        @MainActor var studioCamera: WorkspaceCamera? {
            switch self {
            case let .project(snapshot): snapshot.studioCamera
            case .layout: nil
            case let .camera(_, studio): studio
            }
        }

        var layoutBoundary: LayoutBoundary? {
            guard case let .layout(layout) = self else { return nil }
            return layout
        }

        @MainActor var panelLayout: WorkspacePanelActions.Layout? {
            switch self {
            case let .project(snapshot): snapshot.document.checkpoint?.panelLayout
            case let .layout(layout): layout.window
            case .camera: nil
            }
        }
    }

    private struct Boundaries {
        let before: Boundary
        let after: Boundary
        var mergesNavigation = false
    }

    /// Camera-only rows by title. Viewport navigation merges consecutive rows, so a long
    /// look-around cannot push placements out of the limit; explicit camera edits stay one row each.
    private static let navigationTitles: Set<String> = [
        WorkspaceCameraAction.pan.rawValue, WorkspaceCameraAction.zoom.rawValue, WorkspaceCameraAction.orbit.rawValue,
        "调整视口", "环绕相机"]
    private static let cameraEditTitles: Set<String> = [
        WorkspaceCameraAction.frame.rawValue, WorkspaceCameraAction.fieldOfView.rawValue,
        WorkspaceCameraAction.observationCenter.rawValue, "聚焦选中物体"]

    struct PhotoObjectDrag {
        let token: UUID
        let initialObject: SceneObject
    }

    private struct Edit {
        let row: Row
        let before: ProjectHistorySnapshot?
        let holdsPhotographyPreview: Bool
        let photoObjectDrag: PhotoObjectDrag?
        let onInterrupt: (() -> Void)?
        let photoPlacement: (revision: UUID, objects: [SceneObject])?
    }

    private struct PendingImport {
        let id: UUID
        let task: Task<Void, Never>
    }

    private(set) var rows: [Row] = []
    private(set) var cursor = 0
    private(set) var limit: Int
    private(set) var isRestoring = false
    private(set) var isAwaitingAction = false
    private(set) var lastErrorMessage: String?
    private var inSynchronousAction = false
    private var editing = false
    private var pendingImport: PendingImport?
    var isLoadingImport: Bool { pendingImport != nil }
    var isHistoryNavigationBlocked: Bool { isRestoring || isAwaitingAction || inSynchronousAction }
    var isBusy: Bool { isHistoryNavigationBlocked || isLoadingImport }
    var holdsPhotographyPreview: Bool { editing && edit?.holdsPhotographyPreview == true }
    var photoObjectDrag: PhotoObjectDrag? { editing ? edit?.photoObjectDrag : nil }
    var canUndo: Bool { !isHistoryNavigationBlocked && (isLoadingImport || cursor > 0 || editing) }
    var canRedo: Bool { !isHistoryNavigationBlocked && cursor < rows.count }

    @ObservationIgnored private unowned let scene: SceneState
    @ObservationIgnored private let photography: PhotoBackground
    @ObservationIgnored private let panels: WorkspacePanelActions
    @ObservationIgnored private let preferences: UserDefaults?
    @ObservationIgnored private var boundaries: [Boundaries] = []
    @ObservationIgnored private var edit: Edit?

    private static let preferenceKey = "BalloonBox.history.actionLimit"
    init(scene: SceneState, photography: PhotoBackground, panels: WorkspacePanelActions, preferences: UserDefaults?) {
        self.scene = scene
        self.photography = photography
        self.panels = panels
        self.preferences = preferences
        self.limit = max(0, preferences?.object(forKey: Self.preferenceKey) as? Int ?? 32)
    }

    func reportFileImportFailures(_ failures: [String]) {
        if !failures.isEmpty { lastErrorMessage = failures.joined(separator: "\n\n") }
    }

    private func snapshot() throws -> ProjectHistorySnapshot {
        try ProjectHistorySnapshot.capture(scene: scene, photography: photography, panels: panels)
    }

    private func restore(project: ProjectHistorySnapshot?, windowLayout: WorkspacePanelActions.Layout? = nil,
                         rememberedLayout: LayoutBoundary? = nil) throws {
        isRestoring = true
        defer { isRestoring = false }
        try project?.restore(scene: scene, photography: photography, panels: panels)
        if let windowLayout { panels.restoreHistoryLayout(windowLayout) }
        if let rememberedLayout { panels.restoreStartupLayoutInHistory(rememberedLayout.startup) }
    }

    private func restore(_ boundary: Boundary) throws {
        switch boundary {
        case let .project(snapshot): try restore(project: snapshot)
        case let .layout(layout): try restore(project: nil, windowLayout: layout.window, rememberedLayout: layout)
        case let .camera(camera, studio): restore(camera: camera, studio: studio)
        }
    }

    private func restore(camera: WorkspaceCamera, studio: WorkspaceCamera?) {
        isRestoring = true
        defer { isRestoring = false }
        scene.setViewCamera(camera)
        if let studio { photography.restoreStudioCamera(studio) }
    }

    /// The view at a history position: the latest recorded camera at or before it.
    private func viewBoundary(at position: Int) -> Boundary? {
        for index in stride(from: position - 1, through: 0, by: -1) where boundaries[index].after.camera != nil {
            return boundaries[index].after
        }
        return boundaries.lazy.map(\.before).first { $0.camera != nil }
    }

    func owns(_ token: UUID?) -> Bool { token != nil && edit?.row.id == token && !isBusy }

    /// Finish pointer/brush bookkeeping before taking another action's starting checkpoint.
    func finishGesture() {
        guard let current = edit, !isBusy else { return }
        current.onInterrupt?()
        if edit?.row.id == current.row.id { end(current.row.id) }
    }

    @discardableResult
    func begin(_ title: String, holdsPhotographyPreview: Bool = false, onInterrupt: (() -> Void)? = nil) -> UUID? {
        beginEdit(title, holdsPhotographyPreview: holdsPhotographyPreview, onInterrupt: onInterrupt, needsRollback: false)
    }

    func beginCancellable(_ title: String, previewing object: SceneObject? = nil, holdsPhotographyPreview: Bool,
                          onInterrupt: @escaping () -> Void) -> UUID? {
        beginEdit(title, holdsPhotographyPreview: holdsPhotographyPreview, previewObject: object,
                  onInterrupt: onInterrupt, needsRollback: true)
    }

    func cancel(_ token: UUID?) {
        guard owns(token), let current = edit, current.before != nil else { return }
        rollback(current)
    }

    private func beginEdit(_ title: String, holdsPhotographyPreview: Bool = false,
                           previewObject: SceneObject? = nil,
                           onInterrupt: (() -> Void)? = nil, needsRollback: Bool) -> UUID? {
        guard !isBusy else { return nil }
        finishGesture()
        do {
            var before = limit > 0 || needsRollback ? try snapshot() : nil
            // Coalesce identical boundary storage, while retaining intervening physics when it differs.
            if cursor > 0, let captured = before, let previous = boundaries[cursor - 1].after.projectSnapshot,
               captured.canShareBoundary(as: previous) {
                before = previous
            }
            let row = Row(id: UUID(), title: title)
            // Held viewport gestures already refresh once in their release handler.
            let photoPlacement = !holdsPhotographyPreview && photography.showsPreview ? (photography.revision, scene.objects) : nil
            edit = Edit(row: row, before: before, holdsPhotographyPreview: holdsPhotographyPreview,
                        photoObjectDrag: previewObject.map { PhotoObjectDrag(token: row.id, initialObject: $0) },
                        onInterrupt: onInterrupt, photoPlacement: photoPlacement)
            editing = true
            lastErrorMessage = nil
            return row.id
        } catch {
            lastErrorMessage = "无法记录此操作。\(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    func end(_ token: UUID?, changed: Bool = true) -> Bool {
        guard !isBusy, let current = edit, current.row.id == token else { return false }
        edit = nil
        editing = false
        guard changed else { return true }
        do {
            if limit > 0, let before = current.before {
                let after = try snapshot()
                let title = current.row.title
                let navigation = Self.navigationTitles.contains(title)
                // A camera row restores the view and the studio projection camera only, so any
                // other photography change (such as a background photo's framing) needs a project row.
                if navigation || Self.cameraEditTitles.contains(title), before.camera != after.camera,
                   before.selection == after.selection, before.hasSamePhotoEditing(as: after) {
                    appendCamera(current.row, before: before, after: after, navigation: navigation)
                } else if !before.hasSameState(as: after) {
                    append(current.row, before: .project(before), after: .project(after))
                }
            }
            refreshPhoto(after: current)
            return true
        } catch {
            lastErrorMessage = "无法记录此操作。\(error.localizedDescription)"
            rollback(current)
            return false
        }
    }

    private func refreshPhoto(after edit: Edit) {
        guard let previous = edit.photoPlacement, photography.showsPreview, previous.revision == photography.revision else { return }
        let samePlacement = previous.objects.elementsEqual(scene.objects) { before, after in
            before.id == after.id && before.kind == after.kind && before.position == after.position &&
                before.rotationDegrees == after.rotationDegrees && before.size == after.size
        }
        if !samePlacement { photography.refresh() }
    }

    private func rollback(_ current: Edit) {
        edit = nil
        editing = false
        guard let before = current.before else { return }
        do { try restore(project: before) }
        catch { lastErrorMessage = "无法恢复操作开始前的状态。\(error.localizedDescription)" }
    }

    @discardableResult
    func perform<T>(_ title: String, _ action: () throws -> T) rethrows -> T? {
        guard let token = beginEdit(title, needsRollback: true), let current = edit else { return nil }
        inSynchronousAction = true
        do {
            let result = try action()
            inSynchronousAction = false
            return end(token) ? result : nil
        } catch {
            inSynchronousAction = false
            rollback(current)
            throw error
        }
    }

    func performLayout(_ title: String, _ action: () -> Void) {
        guard !isBusy else { return }
        finishGesture()
        let before = panels.layout
        let startupBefore = panels.startupLayout
        lastErrorMessage = nil
        inSynchronousAction = true
        action()
        inSynchronousAction = false
        guard limit > 0, let before, let after = panels.layout, before != after else { return }
        append(Row(id: UUID(), title: title),
               before: .layout(LayoutBoundary(window: before, startup: startupBefore)),
               after: .layout(LayoutBoundary(window: after, startup: panels.startupLayout)))
    }

    /// A single undoable authoring action, whether picking, changing parameters, or clearing.
    @discardableResult
    func editImportedSurfaceForce(_ control: ImportedSurfaceForce.Control?, on id: UUID) -> Bool {
        if scene.importedSurfaceForceControl(for: id) == control { return scene.workspaceObject(id) != nil }
        let title = control == nil ? "清除局部施力" : "编辑局部施力"
        return perform(title) { scene.setImportedSurfaceForce(control, on: id) } ?? false
    }

    /// Direct displacement is an authored shape, not a simulation or force action.
    @discardableResult
    func editImportedSurfaceSculpt(_ placement: ImportedSurfaceSculpt.Placement?, on id: UUID) -> Bool {
        if scene.importedSurfaceSculptPlacement(for: id) == placement { return scene.workspaceObject(id) != nil }
        return perform(placement == nil ? "还原局部塑形" : "设置局部塑形") {
            scene.setImportedSurfaceSculpt(placement, on: id)
        } ?? false
    }

    func removeSceneObject(_ id: UUID) {
        removeSceneObjects([id])
    }

    @discardableResult
    func removeSceneObjects(_ ids: Set<UUID>) -> Bool {
        let removable = ids.filter { scene.removableObjectName($0) != nil }
        guard !removable.isEmpty else { return false }
        let title: String
        if removable.count == 1, let id = removable.first, let name = scene.removableObjectName(id) {
            title = "从场景移除「\(name)」"
        } else {
            title = "从场景移除 \(removable.count) 项"
        }
        return perform(title) {
            scene.removeObjectsFromScene(removable)
            for id in removable { photography.setMembraneMaterial(nil, for: id) }
            return true
        } ?? false
    }

    func startModelImport(_ title: String, from url: URL, asBalloon: Bool, onError: @escaping (Error) -> Void) {
        startImport(load: {
            let model = try await ImportedModel.load(from: url)
            let ready = asBalloon ? try await model.prepareMembraneViewport() : nil
            return (model: model, ready: ready)
        }, commit: { history, imported in
            history.perform(title) {
                history.scene.placeImportedModel(imported.model, asBalloon: asBalloon, ready: imported.ready)
            }
        }, onError: onError)
    }

    func importCatalogModel(_ asset: StaticAssetCatalog.PreparedAsset) async throws -> UUID {
        var result: Result<UUID, Error>?
        let task = startImport(load: {
            let model = try await ImportedModel.loadReplacement(from: asset.url, expectedSHA256: asset.sha256, allowUnverified: false)
            return (model: model, ready: try await model.prepareMembraneViewport())
        }, commit: { history, imported in
            guard let id = history.perform("从本机资产目录导入", {
                history.scene.placeImportedModel(imported.model, asBalloon: true, ready: imported.ready)
            }) else {
                throw PhotoCheckError(history.lastErrorMessage ?? "当前工作区无法导入资产。")
            }
            result = .success(id)
        }, onError: { result = .failure($0) })
        guard let task else { throw PhotoCheckError("当前工作区正在处理另一项操作。请稍后重试。") }

        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard let result else { throw CancellationError() }
        return try result.get()
    }

    @discardableResult
    func startDroppedModelImport(from url: URL, onAmbiguous: @escaping (ImportedModel) -> Void,
                                 onError: @escaping (Error) -> Void) -> Task<Void, Never>? {
        startImport(load: {
            let model = try await ImportedModel.load(from: url)
            let ready = model.isKnownBalloonAsset ? try await model.prepareMembraneViewport() : nil
            return (model: model, ready: ready)
        }, commit: { history, imported in
            let (model, ready) = imported
            if ["glb", "gltf"].contains(url.pathExtension.lowercased()) {
                history.commitDroppedModel(model, asBalloon: false)
                return
            }
            if model.isKnownBalloonAsset {
                history.commitDroppedModel(model, asBalloon: true, ready: ready)
                return
            }
            let roles = Set(history.scene.objects.compactMap { object -> Bool? in
                guard case .imported(let placed) = object.kind, model.hasSameSource(as: placed) else { return nil }
                return object.importedAsBalloon
            })
            if roles.count == 1, let role = roles.first {
                history.commitDroppedModel(model, asBalloon: role)
            } else {
                onAmbiguous(model)
            }
        }, onError: onError)
    }

    func commitDroppedModel(_ model: ImportedModel, asBalloon: Bool,
                            ready: ImportedModel.PreparedMembraneViewport? = nil) {
        perform(asBalloon ? "导入USDZ气球" : "导入3D物体") {
            scene.placeImportedModel(model, asBalloon: asBalloon, ready: ready)
        }
    }

    @discardableResult
    func startVRMImport(from url: URL, showPhotography: Bool, preservePhotography: Bool = false,
                        onError: @escaping (Error) -> Void) -> Task<Void, Never>? {
        startImport(load: { try await VRMPhotoStage.prepareImport(from: url) }, commit: { history, avatar in
            try history.perform("导入VRM人物") {
                try history.scene.placeImportedVRM(avatar)
                if showPhotography { history.photography.presentVRM(camera: history.scene.editorCamera) }
                else if !preservePhotography { history.photography.showsPreview = false }
            }
        }, onError: onError)
    }

    @discardableResult
    func startPhotoImport(from url: URL, applyCameraExif: Bool, onError: @escaping (Error) -> Void) -> Task<Void, Never>? {
        startImport(load: { try await PhotoBackground.prepareImport(from: url) }, commit: { history, photo in
            let installed = history.perform("导入照片背景") {
                history.photography.installImportedPhoto(photo, camera: history.scene.editorCamera)
                return history.photography.photoSourceRevision
            }
            if applyCameraExif, installed == history.photography.photoSourceRevision {
                history.perform("按照片EXIF调整相机") { history.photography.applyImportedCameraAdjustment() }
            }
        }, onError: onError)
    }

    @discardableResult
    private func startImport<Asset>(load: @escaping @MainActor () async throws -> Asset,
                                    commit: @escaping (ProjectActionHistory, Asset) throws -> Void,
                                    onError: @escaping (Error) -> Void) -> Task<Void, Never>? {
        // Only the accepted result can enter a history transaction. Cancel releases the workspace immediately.
        guard !isBusy else { return nil }
        finishGesture()
        let id = UUID()
        scene.beginDocumentOperation()
        let task = Task { @MainActor [weak self] in
            let prepared: Result<Asset, Error>
            do {
                prepared = .success(try await load())
            } catch {
                prepared = .failure(error)
            }
            guard let self, self.finishImport(id), !Task.isCancelled else { return }
            do {
                try commit(self, prepared.get())
            } catch is CancellationError {
                return
            } catch {
                onError(error)
            }
        }
        pendingImport = PendingImport(id: id, task: task)
        return task
    }

    func cancelPendingImport() {
        guard let pendingImport, finishImport(pendingImport.id) else { return }
        pendingImport.task.cancel()
    }

    private func finishImport(_ id: UUID) -> Bool {
        guard pendingImport?.id == id else { return false }
        pendingImport = nil
        scene.endDocumentOperation()
        return true
    }

    @discardableResult
    func performAsync<T>(_ title: String, _ action: @MainActor () async throws -> T) async rethrows -> T? {
        guard let token = beginEdit(title, needsRollback: true), let current = edit else { return nil }
        isAwaitingAction = true
        scene.beginDocumentOperation()
        defer { scene.endDocumentOperation() }
        do {
            let result = try await action()
            isAwaitingAction = false
            if Task.isCancelled { rollback(current); return nil }
            return end(token) ? result : nil
        } catch {
            isAwaitingAction = false
            rollback(current)
            throw error
        }
    }

    func setLimit(_ count: Int) {
        guard count >= 0, !isBusy, count != limit else { return }
        finishGesture()
        limit = count
        preferences?.set(count, forKey: Self.preferenceKey)
        trim()
    }

    private func append(_ row: Row, before: Boundary, after: Boundary, mergesNavigation: Bool = false) {
        if cursor < rows.count {
            rows.removeSubrange(cursor...)
            boundaries.removeSubrange(cursor...)
        }
        boundaries.append(Boundaries(before: before, after: after, mergesNavigation: mergesNavigation))
        rows.append(row)
        cursor = rows.count
        trim()
    }

    /// Consecutive navigation extends the newest navigation row; any other row breaks the run.
    private func appendCamera(_ row: Row, before: ProjectHistorySnapshot, after: ProjectHistorySnapshot, navigation: Bool) {
        let end = Boundary.camera(after.camera, studio: after.studioCamera)
        if navigation, cursor == rows.count, cursor > 0, boundaries[cursor - 1].mergesNavigation,
           case .camera = boundaries[cursor - 1].after {
            boundaries[cursor - 1] = Boundaries(before: boundaries[cursor - 1].before, after: end,
                                                mergesNavigation: true)
            return
        }
        append(row, before: .camera(before.camera, studio: before.studioCamera), after: end, mergesNavigation: navigation)
    }

    private func trim() {
        let excess = rows.count - limit
        guard excess > 0 else { return }
        let discardLeft = min(cursor, excess)
        rows.removeFirst(discardLeft)
        boundaries.removeFirst(discardLeft)
        cursor -= discardLeft
        rows.removeLast(excess - discardLeft)
        boundaries.removeLast(excess - discardLeft)
    }

    func undoNow() throws {
        if isLoadingImport {
            cancelPendingImport()
            return
        }
        guard !isBusy else { return }
        finishGesture()
        guard cursor > 0 else { return }
        try restore(boundaries[cursor - 1].before)
        cursor -= 1
    }

    func redoNow() throws {
        guard !isHistoryNavigationBlocked, !isLoadingImport || canRedo else { return }
        cancelPendingImport()
        finishGesture()
        guard cursor < rows.count else { return }
        try restore(boundaries[cursor].after)
        cursor += 1
    }

    func undo() async throws { try Task.checkCancellation(); try undoNow() }
    func redo() async throws { try Task.checkCancellation(); try redoNow() }

    /// A selected project row denotes its recorded end when crossing project edits.
    func jump(to position: Int) async throws {
        try Task.checkCancellation()
        guard !isHistoryNavigationBlocked else { return }
        if isLoadingImport, !boundaries.isEmpty, (0...rows.count).contains(position) {
            cancelPendingImport()
        }
        finishGesture()
        guard !boundaries.isEmpty, (0...rows.count).contains(position) else { return }
        let target = position == 0 ? boundaries[0].before : boundaries[position - 1].after
        if position == cursor {
            try restore(target)
            return
        }

        let crossed = boundaries[min(position, cursor)..<max(position, cursor)]
        let project: ProjectHistorySnapshot?
        let rememberedLayout: LayoutBoundary?
        if position > cursor {
            project = crossed.reversed().lazy.compactMap { $0.after.projectSnapshot }.first
            rememberedLayout = crossed.reversed().lazy.compactMap { $0.after.layoutBoundary }.first
        } else {
            let firstUndone = crossed.lazy.compactMap { $0.before.projectSnapshot }.first
            project = firstUndone.map { target.projectSnapshot ?? $0 }
            rememberedLayout = crossed.lazy.compactMap { $0.before.layoutBoundary }.first
        }
        // A project snapshot can restore this window without changing the
        // startup preference. Only crossed layout actions restore that preference.
        let windowLayout: WorkspacePanelActions.Layout?
        if rememberedLayout != nil || target.isLayout {
            windowLayout = target.panelLayout ?? (project == nil ? crossed.first?.before.panelLayout : nil)
        } else {
            windowLayout = nil
        }
        try restore(project: project, windowLayout: windowLayout, rememberedLayout: rememberedLayout)
        let crossesCamera = crossed.contains { boundary in
            if case .camera = boundary.before { return true }
            return false
        }
        if crossesCamera, let view = viewBoundary(at: position), let camera = view.camera {
            restore(camera: camera, studio: view.studioCamera)
        }
        cursor = position
    }
}

extension SceneState {
    func installActionHistory(photography: PhotoBackground, panels: WorkspacePanelActions,
                              preferences: UserDefaults? = nil) {
        guard sceneHistory == nil else { return }
        let history = ProjectActionHistory(scene: self, photography: photography, panels: panels, preferences: preferences)
        sceneHistory = history
    }
}
