import Synchronization

/// Shares a task's cancellation with workers called through DispatchQueue.concurrentPerform.
final class OpenBalloonFitCancellation: Sendable {
    private let requested = Mutex(false)

    var isCancelled: Bool { requested.withLock { $0 } }

    func cancel() { requested.withLock { $0 = true } }
}
