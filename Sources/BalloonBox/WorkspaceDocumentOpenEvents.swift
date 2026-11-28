import AppKit
import Observation

/// AppKit can deliver a document before the workspace has its native window or history.
@MainActor
@Observable
final class WorkspaceDocumentOpenEvents: NSObject, NSApplicationDelegate {
    private var batches: [[WorkspaceDroppedFile]] = []
    var pendingBatchCount: Int { batches.count }

    func application(_ application: NSApplication, open urls: [URL]) {
        let documents = urls.compactMap(WorkspaceDroppedFile.init(systemURL:))
        if !documents.isEmpty { batches.append(documents) }
    }

    func takeNextBatch(ifReady ready: Bool) -> [WorkspaceDroppedFile]? {
        guard ready, !batches.isEmpty else { return nil }
        return batches.removeFirst()
    }
}
