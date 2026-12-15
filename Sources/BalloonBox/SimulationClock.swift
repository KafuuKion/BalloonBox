import AppKit
import QuartzCore
import SwiftUI

/// Steps the scene from the display refresh of the window that shows it, so every displayed
/// frame receives exactly one state update instead of a timer's beat against the display.
struct SimulationClock: NSViewRepresentable {
    let state: SceneState

    func makeNSView(context: Context) -> SimulationClockView { SimulationClockView() }

    func updateNSView(_ view: SimulationClockView, context: Context) { view.state = state }

    static func dismantleNSView(_ view: SimulationClockView, coordinator: ()) { view.stop() }
}

final class SimulationClockView: NSView {
    weak var state: SceneState? {
        didSet {
            guard state !== oldValue else { return }
            lastFrame = nil
            revision = nil
        }
    }

    private var link: CADisplayLink?
    private var fallback: Task<Void, Never>?
    private var lastFrame: CFTimeInterval?
    private var revision: UUID?
    private var lastStepEnd: CFTimeInterval = 0
    private var lastStepDuration: CFTimeInterval = 0
    /// The last time the display link was seen alive: its last callback, or the end of the step it ran.
    private var lastDisplayFrame: CFTimeInterval = 0

    /// The former timer's cap on one update's elapsed time.
    private static let longestUpdate: CFTimeInterval = 0.05
    /// After a step longer than a refresh, the main actor keeps this long for input and drawing,
    /// as the former timer did. Shorter steps run on every refresh.
    private static let idleAfterStep: CFTimeInterval = 0.008
    private static let refreshBudget: CFTimeInterval = 1.0 / 60
    /// While no display frame arrives (an occluded or minimised window), keep the former 60 Hz timer.
    private static let fallbackInterval: Duration = .nanoseconds(16_666_667)
    private static let displaySilence: CFTimeInterval = 0.05

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(displayFrame(_:)))
        // Physics publishes at most 60 times a second, as before, also on faster displays.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
        lastDisplayFrame = CACurrentMediaTime()
        fallback = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.fallbackInterval, tolerance: .milliseconds(1))
                guard let self, !Task.isCancelled else { return }
                let now = CACurrentMediaTime()
                // Only when no refresh arrives at all: a long step delays the next refresh, it does not stop it.
                if now - self.lastDisplayFrame > Self.displaySilence,
                   now - self.lastStepEnd >= Self.idleAfterStep {
                    self.step(at: now)
                }
            }
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
        fallback?.cancel()
        fallback = nil
        lastFrame = nil
        revision = nil
        lastStepEnd = 0
        lastStepDuration = 0
    }

    @objc private func displayFrame(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        lastDisplayFrame = now
        if lastStepDuration > Self.refreshBudget, now - lastStepEnd < Self.idleAfterStep { return }
        // Successive target times differ by whole display frames, so the fixed substeps divide evenly.
        step(at: link.targetTimestamp)
        // A long step only delays the next refresh; the fallback timer must not take it for silence.
        lastDisplayFrame = CACurrentMediaTime()
    }

    private func step(at frame: CFTimeInterval) {
        let start = CACurrentMediaTime()
        guard let state else { return }
        guard let lastFrame else {
            self.lastFrame = frame
            revision = state.simulationClockRevision
            return
        }
        guard frame > lastFrame else { return }
        let elapsed = Float(min(frame - lastFrame, Self.longestUpdate))
        // Motions play on display time, also while physics is paused. They pose the characters
        // first, so this frame's spring step follows the new pose.
        state.advanceMotionPlayback(by: elapsed)
        let currentRevision = state.simulationClockRevision
        // A pause, resume or restore starts a new physics clock: its first frame does not advance.
        if revision == currentRevision { state.advance(by: elapsed) }
        revision = currentRevision
        self.lastFrame = frame
        lastStepEnd = CACurrentMediaTime()
        lastStepDuration = lastStepEnd - start
    }
}
