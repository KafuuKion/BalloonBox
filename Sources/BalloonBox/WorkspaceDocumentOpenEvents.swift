import AppKit
import Observation

/// AppKit can deliver a document before the workspace has its native window or history.
@MainActor
@Observable
final class WorkspaceDocumentOpenEvents: NSObject, NSApplicationDelegate {
    typealias Batch = (files: [WorkspaceDroppedFile], failures: [String])

    private var batches: [Batch] = []
    @ObservationIgnored weak var workspace: WorkspaceFileDrop?
    @ObservationIgnored private var terminationPending = false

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
