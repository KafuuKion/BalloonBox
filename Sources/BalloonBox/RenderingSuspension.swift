import Observation

/// Wait without a timer while a hidden workspace cannot start another render.
@MainActor
func waitForWorkspaceRendering(_ isSuspended: @escaping @MainActor () -> Bool) async throws {
    for await suspended in Observations({ isSuspended() }) {
        try Task.checkCancellation()
        if !suspended { return }
    }
    try Task.checkCancellation()
}
