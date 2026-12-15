import Foundation

/// Synchronous app-managed loops can use fewer workers in the offscreen build.
enum DiagnosticParallel {
    @inline(__always)
    static func perform(iterations: Int, execute: @Sendable (Int) -> Void) {
        #if BALLOONBOX_OFFSCREEN
        if let workerLimit {
            precondition(iterations >= 0)
            guard iterations > 0 else { return }
            if Thread.current.threadDictionary[activeKey] != nil {
                for index in 0..<iterations { execute(index) }
            } else if workerLimit == 2 && iterations > 1 && extraLane.try() {
                defer { extraLane.unlock() }
                let middle = iterations / 2 + iterations % 2
                DispatchQueue.concurrentPerform(iterations: 2) { lane in
                    run(lane == 0 ? 0..<middle : middle..<iterations, execute)
                }
            } else {
                run(0..<iterations, execute)
            }
            return
        }
        #endif
        DispatchQueue.concurrentPerform(iterations: iterations, execute: execute)
    }

    #if BALLOONBOX_OFFSCREEN
    static let workerLimit: Int? = {
        switch ProcessInfo.processInfo.environment["BBOX_DIAGNOSTIC_WORKERS"] {
        case "1": 1
        case "2": 2
        default: nil
        }
    }()

    // Only one call can split in two. A contending caller keeps making progress on its own thread.
    private static let extraLane = NSLock()
    private static let activeKey = "local.balloonbox.diagnosticParallel.active"

    private static func run(_ indices: Range<Int>, _ execute: (Int) -> Void) {
        let thread = Thread.current.threadDictionary
        thread[activeKey] = true
        defer { thread.removeObject(forKey: activeKey) }
        for index in indices { execute(index) }
    }
    #endif
}
