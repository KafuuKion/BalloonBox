import AppKit
import Observation

enum WorkspaceMenuCommand: String {
    case new = "新建项目"
    case open = "打开项目…"
    case openBalloon = "导入充放气气球（Round v11、Donut、Treble）…"
    case photo = "导入照片背景…"
    case model = "导入3D物体…"
    case addBalloon = "添加气球"
    case save = "保存项目"
    case saveAs = "另存项目…"
    case photography = "显示或隐藏摄影预览"
    case focusNext = "聚焦下一工作区区域"
    case focusPrevious = "聚焦上一工作区区域"
    case toggleScene = "显示或隐藏场景层级"
    case toggleInspector = "显示或隐藏检查器"

    var isPanelCommand: Bool {
        switch self {
        case .focusNext, .focusPrevious, .toggleScene, .toggleInspector: true
        default: false
        }
    }
}

/// AppKit can deliver a document before the workspace has its native window or history.
@MainActor
@Observable
final class WorkspaceDocumentOpenEvents: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    typealias Batch = (files: [WorkspaceDroppedFile], failures: [String])

    private var batches: [Batch] = []
    weak var workspace: WorkspaceFileDrop?
    @ObservationIgnored private var terminationPending = false

    var keyWorkspace: WorkspaceFileDrop? {
        guard let workspace, workspace.isWorkspaceKey, !workspace.isRenderingSuspended,
              let window = workspace.window, window.isKeyWindow else { return nil }
        return workspace
    }

    /// The workspace uses independent hosting views. Validate these scene commands against the native key window.
    func refreshWorkspaceMenus() {
        for item in NSApp.mainMenu?.items ?? [] {
            guard let menu = item.submenu else { continue }
            for commandItem in menu.items {
                guard let command = WorkspaceMenuCommand(rawValue: commandItem.title) else { continue }
                commandItem.target = self
                commandItem.action = #selector(workspaceMenuAction(_:))
                commandItem.isEnabled = canPerformWorkspaceMenuCommand(command)
            }
        }
    }

    private func canPerformWorkspaceMenuCommand(_ command: WorkspaceMenuCommand) -> Bool {
        guard let workspace = keyWorkspace, workspace.window?.attachedSheet == nil else { return false }
        return command.isPanelCommand ? workspace.focusPanels != nil : workspace.projectFileActions != nil
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let command = WorkspaceMenuCommand(rawValue: menuItem.title) else { return false }
        return canPerformWorkspaceMenuCommand(command)
    }

    @objc private func workspaceMenuAction(_ sender: NSMenuItem) {
        guard let command = WorkspaceMenuCommand(rawValue: sender.title) else { return }
        performWorkspaceMenuCommand(command)
    }

    func performWorkspaceMenuCommand(_ command: WorkspaceMenuCommand) {
        guard let workspace = keyWorkspace, workspace.window?.attachedSheet == nil else { return }
        let project = workspace.projectFileActions
        let panels = workspace.focusPanels
        switch command {
        case .new: project?.new()
        case .open: project?.open()
        case .openBalloon: project?.importOpenBalloon()
        case .photo: project?.importPhoto()
        case .model: project?.importModel()
        case .addBalloon: project?.addBalloon()
        case .save: project?.save()
        case .saveAs: project?.saveAs()
        case .photography: project?.togglePhotography()
        case .focusNext: panels?.moveKeyboardFocus(in: workspace.window, forward: true)
        case .focusPrevious: panels?.moveKeyboardFocus(in: workspace.window, forward: false)
        case .toggleScene: panels?.toggle(.scene)
        case .toggleInspector: panels?.toggle(.inspector)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Ordering out the workspace can trigger the single-window scene's automatic quit.
        // Keep a suspended window alive so it can be shown with its current project.
        guard let workspace, workspace.window != nil else { return true }
        return !workspace.isRenderingSuspended
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationPending { return .terminateLater }
        guard let workspace else { return .terminateNow }
        terminationPending = true
        Task { @MainActor in
            let allowed = await workspace.reviewDeparture()
            terminationPending = false
            sender.reply(toApplicationShouldTerminate: allowed)
        }
        return .terminateLater
    }
    var pendingBatchCount: Int { batches.count }
    var hasPendingProject: Bool { batches.contains { $0.files.contains { $0.kind == .project } } }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let workspace, workspace.isRenderingSuspended {
            workspace.showWorkspace()
            return false
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let localFiles = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
        guard !localFiles.isEmpty else { return }
        if workspace?.isRenderingSuspended == true { workspace?.showWorkspace() }
        let batch = localFiles.reduce(into: Batch(files: [], failures: [])) { batch, url in
            if let document = WorkspaceDroppedFile(systemURL: url) {
                batch.files.append(document)
            } else {
                batch.failures.append("「\(url.lastPathComponent)」\n文件扩展名不受支持。请恢复项目或姿势文件原来的扩展名（如 .bbproj、.bbprojgz 或 .bbpose），然后重新打开。")
            }
        }
        batches.append(batch)
    }

    func takeNextBatch(ifReady ready: Bool) -> Batch? {
        guard ready, !batches.isEmpty else { return nil }
        return batches.removeFirst()
    }
}
