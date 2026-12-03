#if BALLOONBOX_OFFSCREEN
import AppKit
import Combine
import Metal
import QuartzCore
import RealityKit
import SwiftUI
import simd

/// What the real workspace actually presents in a visible, frontmost window: editing (BX-30, 60 FPS)
/// and contact physics (BX-34, 30 FPS). Unlike the other diagnostics this shows a normal window for
/// about a minute, then closes it and quits.
///
/// Rendered frames come from the viewport's post-process callback (one per frame RealityKit encodes,
/// with a pass-through blit) and the completion of that command buffer on the GPU. A display link on
/// the window, which also sends the synthetic input, gives the refresh the main thread actually saw.
@MainActor
enum OnscreenFrameRate {
    private static let measuredSeconds: Double = 5
    private static let warmUpSeconds: Double = 1

    static func run(output: URL, round: URL?, heart: URL?) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        try OffscreenCheck.require(session?["CGSSessionScreenIsLocked"] as? Bool != true,
                                   "screen is unlocked (RealityKit does not present while it is locked)")
        for url in [round, heart].compactMap(\.self) {
            try OffscreenCheck.require(FileManager.default.isReadableFile(atPath: url.path), "read \(url.path)")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let app = NSApplication.shared
        try OffscreenCheck.require(app.activationPolicy() == .regular || app.setActivationPolicy(.regular),
                                   "regular activation policy")
        // The app's own event loop, as `BalloonBoxApp.main()` runs it; the measurement is a main-actor task inside it.
        let outcome = Outcome()
        Task { @MainActor in
            do {
                try await measureWorkspace(app: app, output: output, round: round, heart: heart)
            } catch {
                outcome.error = error
            }
            outcome.finished = true
            app.stop(nil)
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                app.postEvent(wake, atStart: true)
            }
        }
        app.run()
        if let error = outcome.error { throw error }
        try OffscreenCheck.require(outcome.finished, "measurement finished")
    }

    @MainActor private final class Outcome {
        var error: Error?
        var finished = false
    }

    private static func measureWorkspace(app: NSApplication, output: URL, round: URL?, heart: URL?) async throws {
        // The same root view and minimum size as the app's workspace window.
        let controller = NSHostingController(rootView: BalloonWorkspaceView(documentOpenEvents: WorkspaceDocumentOpenEvents())
            .frame(minWidth: 850, minHeight: 560))
        controller.sizingOptions = [.minSize]
        controller.sceneBridgingOptions = [.toolbars, .title]
        let screen = try OffscreenCheck.value(NSScreen.main, "main screen")
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "BalloonBox"
        window.toolbarStyle = .unified
        window.contentViewController = controller
        let visible = screen.visibleFrame
        let size = CGSize(width: min(1600, visible.width), height: min(1000, visible.height))
        window.setFrame(CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                               width: size.width, height: size.height), display: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        app.activate()

        let driver = FrameDriver()
        driver.attach(to: window)
        let busy = MainThreadBusy()
        let observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue,
            true, Int.max
        ) { @Sendable _, activity in busy.record(activity, at: CACurrentMediaTime()) }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        // The user's own input does not reach the measured window; synthetic events go straight to it.
        let ignoredInput = driver
        let monitor = NSEvent.addLocalMonitorForEvents(matching: FrameDriver.userInput) { _ in
            ignoredInput.ignoreInput()
            return nil
        }
        defer {
            monitor.map(NSEvent.removeMonitor)
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            driver.detach()
            window.close()
        }

        var viewport: WorkspaceARView?
        for _ in 0..<100 where viewport?.offscreenSceneState == nil {
            try await Task.sleep(for: .milliseconds(100))
            viewport = window.contentView.flatMap { findViewport(in: $0) }
        }
        let arView = try OffscreenCheck.value(viewport, "workspace viewport")
        let state = try OffscreenCheck.value(arView.offscreenSceneState, "workspace scene")

        let frames = RenderLog()
        arView.renderCallbacks.postProcess = { @Sendable context in
            let now = CACurrentMediaTime()
            let recording = frames.rendered(at: now, onMain: pthread_main_np() != 0)
            if let blit = context.commandBuffer.makeBlitCommandEncoder() {
                blit.copy(from: context.sourceColorTexture, to: context.targetColorTexture)
                blit.endEncoding()
            }
            if recording {
                context.commandBuffer.addCompletedHandler { buffer in frames.completed(at: buffer.gpuEndTime, encodedAt: now) }
            }
        }
        let updates = arView.scene.subscribe(to: SceneEvents.Update.self) { @Sendable _ in
            frames.updated(at: CACurrentMediaTime())
        }
        defer {
            updates.cancel()
            arView.renderCallbacks.postProcess = nil
        }

        var report = Report(environment: environment(screen: screen, window: window, viewport: arView), scenarios: [])
        func warmUp() async throws {
            try await Task.sleep(for: .seconds(warmUpSeconds))
            for _ in 0..<100 where arView.offscreenIsPreparingMembraneViewport {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        func measure(_ name: String, _ summary: String, step: ((Double) -> Void)? = nil,
                     checks: () -> [String: String] = { [:] }) async throws {
            let start = CACurrentMediaTime()
            let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let process = processCPUSeconds()
            let fieldTexts = LiveCoordinateTextField.shownTextChanges
            frames.begin()
            busy.begin(at: start)
            driver.begin(at: start, step: step)
            try await Task.sleep(for: .seconds(measuredSeconds))
            let end = CACurrentMediaTime()
            let ticks = driver.end()
            let rendered = frames.end()
            let mainBusy = busy.end(at: end)
            let seconds = end - start
            let mainCPU = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6
            var notes = checks()
            // How often the inspector's live position and rotation fields showed a new rounded value.
            notes["inspectorFieldTextChangesPerSecond"] =
                String(format: "%.1f", Double(LiveCoordinateTextField.shownTextChanges - fieldTexts) / seconds)
            notes["windowVisible"] = "\(window.occlusionState.contains(.visible))"
            notes["windowKey"] = "\(window.isKeyWindow)"
            notes["appActive"] = "\(app.isActive)"
            notes["ignoredUserInputEvents"] = "\(ticks.ignoredInput)"
            report.scenarios.append(ScenarioResult(
                name: name, summary: summary, seconds: seconds,
                rendered: FrameSeries(times: rendered.renders, seconds: seconds),
                gpuCompleted: FrameSeries(times: rendered.gpuEnds, seconds: seconds),
                gpuLatencyMs: Stats(rendered.latencies.map { $0 * 1000 }),
                sceneUpdateFPS: Double(rendered.updates.count) / seconds,
                displayLink: FrameSeries(times: ticks.times, seconds: seconds),
                refreshPeriodMs: Stats(ticks.periods.map { $0 * 1000 })?.median,
                mainThreadCPUms: mainCPU, mainThreadCPUShare: mainCPU / (seconds * 1000),
                mainThreadCPUPerDisplayFrameMs: Stats(ticks.cpu),
                mainThreadAwakeMs: mainBusy.awake * 1000, mainThreadAwakeShare: mainBusy.awake / seconds,
                longestMainThreadAwakeMs: mainBusy.longest * 1000,
                processCPUCores: (processCPUSeconds() - process) / seconds,
                checks: notes))
            report.environment.renderThreadIsMain = frames.renderThreadIsMain
            try write(report, to: output)
        }

        // 1. Idle: the workspace as it opens (built-in balloon selected, physics running, nothing moving).
        try await warmUp()
        try await measure("idle", "Workspace as opened, physics running, no input")

        // 2. Continuous body drag of the selected balloon, one drag event per display refresh.
        let balloon = try OffscreenCheck.value(state.selectedObject, "selected built-in balloon")
        let grab = try OffscreenCheck.value(bodyPoint(of: balloon, in: arView), "a body point clear of the handles")
        let grabInWindow = arView.convert(grab, to: nil)
        try OffscreenCheck.require(hits(arView, at: grabInWindow, in: window), "the drag point reaches the viewport")
        try await warmUp()
        let radius: CGFloat = 80
        var lastDrag = grabInWindow
        var dragEvents = 0
        mouse(.leftMouseDown, at: grabInWindow, in: window)
        try await measure("drag", "Left-drag the selected balloon body in an 80 pt circle every 2 s", step: { t in
            let angle = 2 * Double.pi * t / 2
            lastDrag = CGPoint(x: grabInWindow.x - radius + radius * cos(angle), y: grabInWindow.y + radius * sin(angle))
            mouse(.leftMouseDragged, at: lastDrag, in: window)
            dragEvents += 1
        }, checks: {
            let moved = state.workspaceObject(balloon.id).map { simd_distance($0.position, balloon.position) } ?? 0
            return ["dragEvents": "\(dragEvents)", "balloonMovedMetres": String(format: "%.3f", moved),
                    "paused": "\(state.isPaused)"]
        })
        mouse(.leftMouseUp, at: lastDrag, in: window)

        // 3. Camera orbit with a middle-button drag (Blender preset), one event per display refresh.
        try OffscreenCheck.require(arView.mouseNavigation.action(buttonNumber: 2, modifiers: []) == .orbit,
                                   "middle button orbits")
        let orbitStart = arView.convert(CGPoint(x: arView.bounds.midX - 200, y: arView.bounds.midY), to: nil)
        try OffscreenCheck.require(hits(arView, at: orbitStart, in: window), "the orbit point reaches the viewport")
        try await warmUp()
        let cameraBefore = state.editorCamera
        var lastOrbit = orbitStart
        var orbitEvents = 0
        mouse(.otherMouseDown, at: orbitStart, in: window, button: 2)
        try await measure("orbit", "Middle-drag orbit, 80 pt/s sideways with a slow vertical sway", step: { t in
            lastOrbit = CGPoint(x: orbitStart.x + 80 * t, y: orbitStart.y + 60 * sin(2 * Double.pi * t / 5))
            mouse(.otherMouseDragged, at: lastOrbit, in: window, button: 2)
            orbitEvents += 1
        }, checks: { ["orbitEvents": "\(orbitEvents)"] })
        mouse(.otherMouseUp, at: lastOrbit, in: window, button: 2)
        try await Task.sleep(for: .milliseconds(100))
        let orbitIndex = report.scenarios.count - 1
        report.scenarios[orbitIndex].checks["cameraYawChangeRadians"] =
            String(format: "%.3f", abs(state.editorCamera.yaw - cameraBefore.yaw))

        // 4. Contact physics: the built-in balloon released onto a fixed box, a free box stack and two spheres.
        state.isPaused = true
        state.setViewCamera(WorkspaceCamera())
        let contact = buildContactScene(state, balloon: balloon.id)
        try await warmUp()
        let dropStart = state.workspaceObject(balloon.id)?.position.y ?? 0
        var lowest = dropStart
        var poseChanges = 0
        var poseRevision = state.objectPoseRevision
        state.isPaused = false
        try OffscreenCheck.require(!state.isPaused, "physics resumes without a placement hold")
        try await measure("physics-contact",
                          "Running: built-in balloon (unfixed) falls onto a fixed box; 3-box free stack; 2 free spheres",
                          step: { _ in
            if state.objectPoseRevision != poseRevision { poseChanges += 1 }
            poseRevision = state.objectPoseRevision
            lowest = min(lowest, state.workspaceObject(balloon.id)?.position.y ?? lowest)
        }, checks: {
            ["objects": "\(contact.count)", "displayFramesWithPoseChange": "\(poseChanges)",
             "balloonDropMetres": String(format: "%.3f", dropStart - lowest), "paused": "\(state.isPaused)"]
        })
        state.isPaused = true

        // 5. Imported balloons with the local trial membrane, fixed, a box pushed in and out while running.
        for (name, url) in [("round-p-press", round), ("heart-normal-2-press", heart)] {
            guard let url else { continue }
            try await measurePress(name, url: url, state: state, measure: measure, warmUp: warmUp)
        }
        try write(report, to: output)
        print("BalloonBox on-screen frame rate written to \(output.path)")
    }

    private static func measurePress(
        _ name: String, url: URL, state: SceneState,
        measure: @MainActor (String, String, ((Double) -> Void)?, () -> [String: String]) async throws -> Void,
        warmUp: @MainActor () async throws -> Void
    ) async throws {
        state.isPaused = true
        state.removeObjectsFromScene(Set(state.objects.map(\.id)))
        let started = CACurrentMediaTime()
        let id = try await state.importModel(from: url, asBalloon: true)
        let importSeconds = CACurrentMediaTime() - started
        let object = try OffscreenCheck.value(state.workspaceObject(id), "\(name) imported")
        let half = object.size / 2
        let center = SIMD3<Float>(0, object.position.y, 0)
        state.setPosition(center, for: id)
        state.setFixed(true, for: id)
        state.setImportedMembrane(true, for: id)
        try OffscreenCheck.require(state.importedMembraneEnabled(for: id), "\(name) local trial membrane on")
        // The tilted preset box of the balloon surface check, which the user then pushes in.
        let box = state.add(.box)
        let boxSize = try OffscreenCheck.value(state.workspaceObject(box), "\(name) box").size
        state.setRotation([0, 0, 12], for: box)
        let top = center + [0.25 * half.x, half.y + 0.5 * boxSize.y + 0.02 + 0.5 * boxSize.x * sin(12 * .pi / 180), 0]
        state.setPosition(top, for: box)
        state.setViewCamera(WorkspaceCamera(focus: center + [0, 0.25 * half.y, 0], yaw: 0.5, tilt: 0.18,
                                            distance: 4 * max(half.x, half.y)))
        try await warmUp()
        state.isPaused = false
        try OffscreenCheck.require(!state.isPaused, "\(name) physics resumes without a placement hold")
        var travel: Float = 0
        var contact: (travel: Float, time: Double)?
        // Display refreshes that found a newly published membrane shape: the press content rate.
        var membraneChanges = 0
        var membraneRevision = state.membraneGeometryRevision
        try await measure(name, "Running: \(url.lastPathComponent) fixed with the local trial membrane; a box lowered " +
                          "at 10 cm/s until it presses, then pushed 0-3 cm in and out every 2 s", { t in
            if state.membraneGeometryRevision != membraneRevision {
                membraneChanges += 1
                membraneRevision = state.membraneGeometryRevision
            }
            if let contact {
                travel = contact.travel + 0.015 * (1 - Float(cos(2 * Double.pi * (t - contact.time) / 2)))
            } else if state.importedPress(for: id) != nil {
                contact = (travel, t)
            } else {
                travel = min(0.3, Float(t) * 0.1)
            }
            state.setPosition(top - [0, travel, 0], for: box)
        }, {
            let press = state.importedPress(for: id)?.displacement ?? 0
            return ["importSeconds": String(format: "%.2f", importSeconds),
                    "sizeMillimetres": String(format: "%.0f×%.0f×%.0f", object.size.x * 1000, object.size.y * 1000,
                                              object.size.z * 1000),
                    "firstPressAtSeconds": contact.map { String(format: "%.2f", $0.time) } ?? "none",
                    "displayFramesWithMembraneChange": "\(membraneChanges)",
                    "pressAtEndMillimetres": String(format: "%.1f", press * 1000), "paused": "\(state.isPaused)"]
        })
        state.isPaused = true
    }

    private static func buildContactScene(_ state: SceneState, balloon: UUID) -> [UUID] {
        let base = state.add(.box)
        state.setPosition([0, 0.35, 0], for: base)
        state.setPosition([0, 1.6, 0], for: balloon)
        state.setFixed(false, for: balloon)
        var ids = [balloon, base]
        for level in 0..<3 {
            let box = state.add(.box)
            state.setPosition([1.6, 0.35 + Float(level) * 0.75, 0.05 * Float(level)], for: box)
            state.setFixed(false, for: box)
            ids.append(box)
        }
        let lower = state.add(.sphere)
        state.setPosition([-1.6, 0.36, 0], for: lower)
        state.setFixed(false, for: lower)
        let upper = state.add(.sphere)
        state.setPosition([-1.4, 1.4, 0], for: upper)
        state.setFixed(false, for: upper)
        return ids + [lower, upper]
    }

    // MARK: Input

    private static func mouse(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow, button: Int = 0) {
        let up = type == .leftMouseUp || type == .otherMouseUp
        guard var event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: up ? 0 : 1) else { return }
        // AppKit gives synthesized other-button events button 0; the Quartz field carries the real one.
        if button != 0, let quartz = event.cgEvent?.copy() {
            quartz.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
            event = NSEvent(cgEvent: quartz) ?? event
        }
        window.sendEvent(event)
    }

    private static func bodyPoint(of object: SceneObject, in view: WorkspaceARView) -> CGPoint? {
        for y: Float in [-0.25, -0.15, -0.35, 0.15, 0.25, 0] {
            for x: Float in [0, -0.2, 0.2] {
                guard let point = view.project(object.position + [x * object.size.x, y * object.size.y, 0]),
                      view.offscreenBodyGrab(at: point) == object.id else { continue }
                return point
            }
        }
        return nil
    }

    private static func hits(_ view: NSView, at point: CGPoint, in window: NSWindow) -> Bool {
        guard let hit = window.contentView?.hitTest(point) else { return false }
        return hit === view || hit.isDescendant(of: view)
    }

    private static func findViewport(in view: NSView) -> WorkspaceARView? {
        if let viewport = view as? WorkspaceARView { return viewport }
        return view.subviews.lazy.compactMap { findViewport(in: $0) }.first
    }

    // MARK: Report

    private static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
        return user + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }

    private static func environment(screen: NSScreen, window: NSWindow, viewport: NSView) -> Environment {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        #if DEBUG
        let configuration = "debug"
        #else
        let configuration = "release"
        #endif
        let scale = window.backingScaleFactor
        return Environment(
            configuration: configuration, variant: "BalloonBox-Offscreen (BALLOONBOX_OFFSCREEN)",
            system: ProcessInfo.processInfo.operatingSystemVersionString,
            hardware: String(decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self),
            gpu: MTLCreateSystemDefaultDevice()?.name ?? "none",
            screenName: screen.localizedName, screenMaximumFPS: screen.maximumFramesPerSecond,
            screenRefreshIntervalMs: [screen.minimumRefreshInterval * 1000, screen.maximumRefreshInterval * 1000],
            screenPoints: [screen.frame.width, screen.frame.height], backingScale: scale,
            windowPoints: [window.frame.width, window.frame.height],
            viewportPoints: [viewport.bounds.width, viewport.bounds.height],
            viewportPixels: [viewport.bounds.width * scale, viewport.bounds.height * scale],
            measuredSeconds: measuredSeconds, warmUpSeconds: warmUpSeconds, renderThreadIsMain: nil)
    }

    private static func write(_ report: Report, to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: directory.appendingPathComponent("onscreen-frame-rate.json"), options: .atomic)
        try Data(report.markdown.utf8).write(to: directory.appendingPathComponent("onscreen-frame-rate.md"), options: .atomic)
    }

    struct Environment: Codable {
        let configuration, variant, system, hardware, gpu, screenName: String
        let screenMaximumFPS: Int
        let screenRefreshIntervalMs: [Double]
        let screenPoints: [CGFloat]
        let backingScale: CGFloat
        let windowPoints, viewportPoints, viewportPixels: [CGFloat]
        let measuredSeconds, warmUpSeconds: Double
        var renderThreadIsMain: Bool?
    }

    struct Stats: Codable {
        let count: Int
        let median, p95, max: Double

        init?(_ values: [Double]) {
            guard !values.isEmpty else { return nil }
            let sorted = values.sorted()
            count = sorted.count
            median = sorted[sorted.count / 2]
            p95 = sorted[Swift.max(0, Int((0.95 * Double(sorted.count)).rounded(.up)) - 1)]
            max = sorted[sorted.count - 1]
        }
    }

    /// Timestamps of one frame source and the intervals between them.
    struct FrameSeries: Codable {
        let frames: Int
        let fps: Double
        let intervalMs: Stats?
        let over16_7ms, over33_3ms: Int
        /// The same with a quarter period of jitter allowed: a frame really missed a 60 or 30 Hz slot.
        let over20_8ms, over41_7ms: Int

        init(times: [Double], seconds: Double) {
            let intervals = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }
            frames = times.count
            fps = Double(times.count) / seconds
            intervalMs = Stats(intervals)
            over16_7ms = intervals.count(where: { $0 > 1000.0 / 60 })
            over33_3ms = intervals.count(where: { $0 > 1000.0 / 30 })
            over20_8ms = intervals.count(where: { $0 > 1.25 * 1000 / 60 })
            over41_7ms = intervals.count(where: { $0 > 1.25 * 1000 / 30 })
        }
    }

    struct ScenarioResult: Codable {
        let name, summary: String
        let seconds: Double
        let rendered, gpuCompleted: FrameSeries
        let gpuLatencyMs: Stats?
        let sceneUpdateFPS: Double
        let displayLink: FrameSeries
        let refreshPeriodMs: Double?
        let mainThreadCPUms, mainThreadCPUShare: Double
        let mainThreadCPUPerDisplayFrameMs: Stats?
        let mainThreadAwakeMs, mainThreadAwakeShare, longestMainThreadAwakeMs: Double
        let processCPUCores: Double
        var checks: [String: String]
    }

    struct Report: Codable {
        var environment: Environment
        var scenarios: [ScenarioResult]

        var markdown: String {
            let e = environment
            var lines = [
                "# BalloonBox on-screen frame rate", "",
                "- Build: \(e.configuration), \(e.variant); \(e.system); \(e.hardware), \(e.gpu)",
                "- Screen: \(e.screenName), up to \(e.screenMaximumFPS) Hz; window \(Self.size(e.windowPoints)) pt, " +
                    "viewport \(Self.size(e.viewportPoints)) pt (\(Self.size(e.viewportPixels)) px)",
                "- Each scenario: \(Int(e.warmUpSeconds)) s warm-up, \(Int(e.measuredSeconds)) s measured. Rendered = " +
                    "ARView post-process callbacks; GPU = completion of that command buffer; display link = window " +
                    "refreshes the main thread served. Render thread is main: " +
                    (e.renderThreadIsMain.map { "\($0)" } ?? "unknown"),
                "",
                "| Scenario | Rendered FPS | Frame ms median / p95 / max | >16.7 / >33.3 ms (>20.8 / >41.7) | GPU FPS | " +
                    "Display link FPS (>20.8 ms) | Main CPU per refresh ms median / p95 / max | Main awake % (longest ms) | " +
                    "Process CPU cores |",
                "|---|---|---|---|---|---|---|---|---|",
            ]
            for s in scenarios {
                let f = s.rendered
                lines.append("| \(s.name) | \(Self.number(f.fps)) | \(Self.stats(f.intervalMs)) | " +
                             "\(f.over16_7ms) / \(f.over33_3ms) (\(f.over20_8ms) / \(f.over41_7ms)) | " +
                             "\(Self.number(s.gpuCompleted.fps)) | \(Self.number(s.displayLink.fps)) " +
                             "(\(s.displayLink.over20_8ms)) | \(Self.stats(s.mainThreadCPUPerDisplayFrameMs)) | " +
                             "\(Self.number(100 * s.mainThreadAwakeShare)) (\(Self.number(s.longestMainThreadAwakeMs))) | " +
                             "\(String(format: "%.2f", s.processCPUCores)) |")
            }
            lines.append("")
            for s in scenarios {
                let checks = s.checks.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
                lines.append("- \(s.name): \(s.summary). \(checks)")
            }
            return lines.joined(separator: "\n") + "\n"
        }

        private static func size(_ values: [CGFloat]) -> String { values.map { String(format: "%.0f", $0) }.joined(separator: "×") }
        private static func number(_ value: Double) -> String { String(format: "%.1f", value) }
        private static func stats(_ stats: Stats?) -> String {
            stats.map { String(format: "%.1f / %.1f / %.1f", $0.median, $0.p95, $0.max) } ?? "–"
        }
    }
}

/// Frames the viewport rendered, written from RealityKit's render thread.
private final class RenderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recording = false
    private var renders: [Double] = []
    private var gpuEnds: [Double] = []
    private var latencies: [Double] = []
    private var updates: [Double] = []
    private var firstThreadIsMain: Bool?

    var renderThreadIsMain: Bool? { lock.withLock { firstThreadIsMain } }

    func begin() {
        lock.withLock {
            recording = true
            renders = []
            gpuEnds = []
            latencies = []
            updates = []
        }
    }

    func end() -> (renders: [Double], gpuEnds: [Double], latencies: [Double], updates: [Double]) {
        lock.withLock {
            recording = false
            return (renders, gpuEnds.sorted(), latencies, updates)
        }
    }

    func rendered(at time: Double, onMain: Bool) -> Bool {
        lock.withLock {
            if firstThreadIsMain == nil { firstThreadIsMain = onMain }
            if recording { renders.append(time) }
            return recording
        }
    }

    func completed(at gpuEnd: Double, encodedAt time: Double) {
        lock.withLock {
            guard recording, gpuEnd > 0 else { return }
            gpuEnds.append(gpuEnd)
            latencies.append(gpuEnd - time)
        }
    }

    func updated(at time: Double) {
        lock.withLock { if recording { updates.append(time) } }
    }
}

/// Wall time the main run loop spent awake (not waiting for input), from its own observer.
private final class MainThreadBusy: @unchecked Sendable {
    // Main thread only.
    private var awakeSince: Double?
    private var recording = false
    private var awake: Double = 0
    private var longest: Double = 0

    func begin(at now: Double) {
        awake = 0
        longest = 0
        awakeSince = now
        recording = true
    }

    func end(at now: Double) -> (awake: Double, longest: Double) {
        if let awakeSince { add(now - awakeSince) }
        recording = false
        return (awake, longest)
    }

    func record(_ activity: CFRunLoopActivity, at now: Double) {
        if activity.contains(.afterWaiting) {
            awakeSince = now
        } else if activity.contains(.beforeWaiting), let awakeSince {
            add(now - awakeSince)
            self.awakeSince = nil
        }
    }

    private func add(_ span: Double) {
        guard recording else { return }
        awake += span
        longest = max(longest, span)
    }
}

/// The window's display link: records each refresh the main thread served and the main-thread CPU
/// spent since the previous one, and sends one input step.
@MainActor
private final class FrameDriver: NSObject {
    static let userInput: NSEvent.EventTypeMask = [
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
        .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseMoved, .mouseEntered, .mouseExited,
        .scrollWheel, .keyDown, .keyUp, .flagsChanged, .magnify, .swipe, .rotate, .beginGesture, .endGesture,
        .smartMagnify, .pressure, .gesture, .directTouch, .cursorUpdate, .tabletPoint, .tabletProximity,
    ]
    private var link: CADisplayLink?
    private var lastCPU: UInt64 = 0
    private var start: Double?
    private var step: ((Double) -> Void)?
    private var times: [Double] = []
    private var cpu: [Double] = []
    private var periods: [Double] = []
    private var ignoredInput = 0

    func attach(to window: NSWindow) {
        let link = window.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        lastCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    }

    func detach() {
        link?.invalidate()
        link = nil
    }

    func begin(at time: Double, step: ((Double) -> Void)?) {
        times = []
        cpu = []
        periods = []
        ignoredInput = 0
        start = time
        self.step = step
    }

    func end() -> (times: [Double], cpu: [Double], periods: [Double], ignoredInput: Int) {
        start = nil
        step = nil
        return (times, Array(cpu.dropFirst()), periods, ignoredInput)
    }

    func ignoreInput() {
        if start != nil { ignoredInput += 1 }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if start != nil {
            times.append(now)
            cpu.append(Double(thread - lastCPU) / 1e6)
            periods.append(link.duration)
        }
        lastCPU = thread
        if let start { step?(now - start) }
    }
}
#endif
