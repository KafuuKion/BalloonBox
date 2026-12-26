#if BALLOONBOX_OFFSCREEN
import AppKit
import Combine
import Metal
import QuartzCore
import RealityKit
import SwiftUI
import simd

/// Rendering throughput in a visible, frontmost workspace window: editing (BX-30, 60 FPS)
/// and contact physics (BX-34, 30 FPS). Unlike the other diagnostics this shows a normal window for
/// about a minute, then closes it and quits.
///
/// Rendered frames come from the viewport's post-process callback (one per frame RealityKit encodes,
/// with a pass-through blit) and the completion of that command buffer on the GPU. A display link on
/// the window, which also sends the synthetic input, gives the refresh the main thread actually saw.
/// Neither GPU completion nor a display link confirms that a particular drawable was presented.
@MainActor
enum OnscreenFrameRate {
    private static let measuredSeconds: Double = 5
    private static let warmUpSeconds: Double = 1

    /// With `photo`, only the photography scenario runs: that depth photo as the fixed-camera
    /// background, the 3D object editor beside it, and a balloon dragged at each preview tier.
    /// With `roundOpen`, only the Round v11 OPEN scenario runs (BX-42): pumped, then released.
    static func run(output: URL, round: URL?, heart: URL?, photo: URL? = nil, roundOpen: URL? = nil) async throws {
        try runInAppEventLoop(output: output, inputs: [round, heart, photo, roundOpen].compactMap(\.self)) { app in
            try await measureWorkspace(app: app, output: output, round: round, heart: heart, photo: photo,
                                       roundOpen: roundOpen)
        }
    }

    /// Checks the screen and inputs, then runs `work` inside the app's own event loop and quits when it ends.
    /// Shared with `OnscreenUICheck`.
    static func runInAppEventLoop(output: URL, inputs: [URL],
                                  _ work: @escaping @MainActor (NSApplication) async throws -> Void) throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        try OffscreenCheck.require(session?["CGSSessionScreenIsLocked"] as? Bool != true,
                                   "screen is unlocked (RealityKit does not present while it is locked)")
        for url in inputs {
            try OffscreenCheck.require(FileManager.default.isReadableFile(atPath: url.path), "read \(url.path)")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let app = NSApplication.shared
        try OffscreenCheck.require(app.activationPolicy() == .regular || app.setActivationPolicy(.regular),
                                   "regular activation policy")
        // The app's own event loop, as `BalloonBoxApp.main()` runs it; the work is a main-actor task inside it.
        let outcome = Outcome()
        Task { @MainActor in
            do {
                try await work(app)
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

    /// The real workspace in a visible window in front, key and active (or only visible, when `mustBeActive` is
    /// false and another app keeps the front). Shared with `OnscreenUICheck`.
    static func showWorkspace(app: NSApplication, mustBeActive: Bool = true) async throws -> (window: NSWindow, screen: NSScreen) {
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
        WorkspaceWindowDragArea.configure(window)
        window.contentViewController = controller
        let visible = screen.visibleFrame
        let size = CGSize(width: min(1600, visible.width), height: min(1000, visible.height))
        window.setFrame(CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                               width: size.width, height: size.height), display: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        app.activate()
        // macOS may leave another app active while the user works in it. The first click on an
        // inactive window only activates it, so a run there would measure nothing.
        let activationStart = CACurrentMediaTime()
        while !window.isKeyWindow, CACurrentMediaTime() - activationStart < 5 {
            try await Task.sleep(for: .milliseconds(50))
        }
        if mustBeActive { try requireActive(window) }
        return (window, screen)
    }

    private static func measureWorkspace(app: NSApplication, output: URL, round: URL?, heart: URL?,
                                         photo: URL?, roundOpen: URL?) async throws {
        let (window, screen) = try await showWorkspace(app: app)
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
        var arView = try OffscreenCheck.value(viewport, "workspace viewport")
        let state = try OffscreenCheck.value(arView.offscreenSceneState, "workspace scene")

        let frames = RenderLog()
        var updates: (any Cancellable)?
        // The photography layout replaces the viewport; the frame log follows the one in the window.
        func attach(_ view: WorkspaceARView) {
            let mount = frames.advanceViewportGeneration()
            arView.renderCallbacks.postProcess = nil
            updates?.cancel()
            arView = view
            view.renderCallbacks.postProcess = { @Sendable context in
                let now = CACurrentMediaTime()
                let submission = frames.rendered(at: now, onMain: pthread_main_np() != 0, mount: mount)
                if let blit = context.commandBuffer.makeBlitCommandEncoder() {
                    blit.copy(from: context.sourceColorTexture, to: context.targetColorTexture)
                    blit.endEncoding()
                }
                if let submission {
                    context.commandBuffer.addCompletedHandler { buffer in
                        frames.completed(at: buffer.gpuEndTime, encodedAt: now, submission: submission)
                    }
                }
            }
            updates = view.scene.subscribe(to: SceneEvents.Update.self) { @Sendable _ in
                frames.updated(at: CACurrentMediaTime(), mount: mount)
            }
        }
        attach(arView)
        defer {
            _ = frames.advanceViewportGeneration()
            updates?.cancel()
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
            let fieldTexts = LiveCoordinateTextField.shownTextChanges, readoutTexts = LiveReadoutLabel.shownTextChanges
            frames.begin(at: start)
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
            // How often the inspector's live readouts, such as an inflating balloon's gas, showed new text.
            notes["inspectorReadoutTextChangesPerSecond"] =
                String(format: "%.1f", Double(LiveReadoutLabel.shownTextChanges - readoutTexts) / seconds)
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

        if let photo {
            try await measurePhotoDrag(photo, state: state, window: window, measure: measure, viewport: {
                var found: WorkspaceARView?
                for _ in 0..<100 {
                    found = window.contentView.flatMap { findViewport(in: $0) }
                    if let found, found.offscreenSceneState === state, found.window === window { break }
                    found = nil
                    try await Task.sleep(for: .milliseconds(50))
                }
                let view = try OffscreenCheck.value(found, "workspace viewport beside the photo")
                if view !== arView {
                    attach(view)
                    report.environment = environment(screen: screen, window: window, viewport: view)
                }
                return view
            }, annotate: { result in
                report.scenarios[report.scenarios.count - 1].photoPreview = result
                try write(report, to: output)
            })
            try write(report, to: output)
            print("BalloonBox on-screen photography frame rate written to \(output.path)")
            return
        }

        if let roundOpen {
            try await measureInflation(roundOpen, state: state, viewport: arView, output: output, measure: measure,
                                       warmUp: warmUp)
            try write(report, to: output)
            print("BalloonBox on-screen inflation frame rate written to \(output.path)")
            return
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
            try await measurePress(name, url: url, state: state, viewport: arView, measure: measure, warmUp: warmUp)
        }
        try write(report, to: output)
        print("BalloonBox on-screen frame rate written to \(output.path)")
    }

    private static func measurePress(
        _ name: String, url: URL, state: SceneState, viewport: WorkspaceARView,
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
        // Every 30th refresh while pressed: does the viewport show the state's surface? Checked in a main-actor job
        // queued after any pending membrane apply, so only an apply that never comes counts against it.
        var refreshes = 0
        let tally = ViewportTally()
        try await measure(name, "Running: \(url.lastPathComponent) fixed with the local trial membrane; a box lowered " +
                          "at 10 cm/s until it presses, then pushed 0-3 cm in and out every 2 s", { t in
            refreshes += 1
            if contact != nil, refreshes % 30 == 0 {
                Task { @MainActor in
                    let current = state.importedMembraneSurfacesIgnoringChanges[id]
                    tally.sampled += 1
                    if current != nil, viewport.shownImportedMembraneSurface(for: id) == current { tally.shown += 1 }
                }
            }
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
                    "viewportShowsCurrentMembrane": "\(tally.shown)/\(tally.sampled) sampled refreshes",
                    "pressAtEndMillimetres": String(format: "%.1f", press * 1000), "paused": "\(state.isPaused)"]
        })
        state.isPaused = true
        try OffscreenCheck.require(tally.sampled > 0 && tally.shown * 2 >= tally.sampled,
                                   "\(name): the viewport follows the running press (\(tally.shown)/\(tally.sampled) sampled refreshes)")
    }

    /// BX-42: the Round v11 OPEN balloon, selected so the inspector's live readout runs too, pumped
    /// from its slack state at 5 L/s while physics runs, then let go toward empty.
    private static func measureInflation(
        _ url: URL, state: SceneState, viewport: WorkspaceARView, output: URL,
        measure: @MainActor (String, String, ((Double) -> Void)?, () -> [String: String]) async throws -> Void,
        warmUp: @MainActor () async throws -> Void
    ) async throws {
        state.isPaused = true
        state.removeObjectsFromScene(Set(state.objects.map(\.id)))
        let started = CACurrentMediaTime()
        let balloon = try await OpenBalloon.load(from: url)
        let loadSeconds = CACurrentMediaTime() - started
        let id = state.placeOpenBalloon(balloon)
        state.selection = id
        state.setInflationTarget(balloon.air(at: .puffed), for: id)
        state.setInflationRate(5e-3, for: id)
        let object = try OffscreenCheck.value(state.workspaceObject(id), "Round v11 placed")
        state.setViewCamera(WorkspaceCamera(focus: object.position, yaw: 0.5, tilt: 0.15,
                                            distance: 2.2 * max(object.size.x, object.size.y)))
        try await warmUp()
        state.isPaused = false
        try OffscreenCheck.require(!state.isPaused, "Round v11 physics resumes")

        // The third pass pumps again with a free box on the floor just beside the balloon, which it meets as it grows:
        // any free prop puts the gas on the contact lockstep (BB-D33), where each step waits for its contact wall to be
        // built off the main actor.
        let addFreeProp = { @MainActor () -> Void in
            state.isPaused = true
            let box = state.add(.box)
            if let placed = state.workspaceObject(id), let size = state.workspaceObject(box)?.size {
                state.setPosition([placed.position.x + placed.size.x / 2 + size.x / 2 + 0.01, size.y / 2, placed.position.z], for: box)
            }
            state.setFixed(false, for: box)
            // Adding a prop selects it; keep the balloon selected so its inspector readout runs as in the first passes.
            state.selection = id
            state.isPaused = false
        }
        // The fourth pass lets the gas out to Normal, then rests a fixed box on the top and pumps toward MAX: the wall
        // dents under it (BB-D36), each new dent solved off the main actor, and the gas never waits on it (BX-49).
        let addFixedPropOnTop = { @MainActor () -> Void in
            state.isPaused = true
            state.removeObjectsFromScene(Set(state.objects.map(\.id)).subtracting([id]))
            // Paused, the gas goes straight to the target.
            state.setInflationTarget(balloon.air(at: .normal), for: id)
            let box = state.add(.box)
            if let placed = state.workspaceObject(id), let size = state.workspaceObject(box)?.size,
               let wall = balloon.contactSurface(air: balloon.air(at: .normal)) {
                // 2 mm above the Normal wall's highest point, which the growing wall then presses into.
                var top = SIMD3<Double>(repeating: -.infinity)
                for face in wall.triangles.indices {
                    let t = wall[face]
                    for p in [t.a, t.b, t.c] where p.y > top.y { top = p }
                }
                state.setPosition([placed.position.x + Float(top.x), placed.position.y + Float(top.y) + size.y / 2 + 0.002,
                                   placed.position.z + Float(top.z)], for: box)
            }
            state.setFixed(true, for: box)
            state.selection = id
            state.isPaused = false
        }
        // The last column: whether the gas moves on most refreshes, so the viewport's lag behind it can be required.
        // Under the fixed box it moves in a few steps, each published once its dent is solved.
        for (name, target, summary, setup, movesSteadily) in [
            ("round-open-inflate", balloon.air(at: .max), "Running: open balloon pumped from slack toward MAX at 5 L/s", nil, true),
            ("round-open-release", balloon.air(at: .deflated), "Running: the pumped balloon let go toward empty, mouth open", nil,
             true),
            ("round-open-inflate-free-prop", balloon.air(at: .max),
             "Running: pumped from slack toward MAX at 5 L/s with a free box beside it (contact lockstep)", addFreeProp, true),
            ("round-open-inflate-fixed-prop-on-top", balloon.air(at: .max),
             "Running: pumped from Normal toward MAX at 5 L/s under a fixed box resting on the top (dent or hold)",
             addFixedPropOnTop, false),
        ] as [(String, Double, String, (@MainActor () -> Void)?, Bool)] {
            setup?()
            state.setInflationTarget(target, for: id)
            let before = state.workspaceObject(id)?.inflation?.air ?? 0
            var changes = 0
            var last = before
            var refreshes = 0, sampledAt = 0
            var lags: [Double] = []
            // Dents shown (BX-34: content updates while contact changes), first to last.
            var revision = balloon.shown.revision
            var dentTimes: [Date] = []
            try await measure(name, summary, { _ in
                refreshes += 1
                let shown = balloon.shown
                if shown.revision != revision, shown.dent != nil { dentTimes.append(Date()) }
                revision = shown.revision
                let air = state.workspaceObject(id)?.inflation?.air ?? last
                let step = abs(air - last)
                if air != last { changes += 1 }
                last = air
                // The mesh is built in the background, so the viewport trails the gas; measure by how many refreshes.
                // The first change at least 30 refreshes after the last sample: under the lockstep the gas does not
                // change on every refresh, so a fixed stride can miss every change.
                if refreshes - sampledAt >= 30, step > 0, let shown = viewport.shownRoundOpenAir(for: id) {
                    lags.append(abs(air - shown) / step)
                    sampledAt = refreshes
                }
            }, {
                let sorted = lags.sorted()
                return ["loadSeconds": String(format: "%.2f", loadSeconds),
                        "gasLitres": String(format: "%.3f → %.3f", before * 1000, last * 1000),
                        "displayFramesWithGasChange": "\(changes)",
                        "dentsShown": dentTimes.count < 2 ? "\(dentTimes.count)" : String(
                            format: "%d, %.1f per second", dentTimes.count,
                            Double(dentTimes.count - 1) / dentTimes.last!.timeIntervalSince(dentTimes.first!)),
                        "viewportTrailsGasByRefreshes": sorted.isEmpty ? "unsampled" : String(
                            format: "median %.1f, max %.1f over %d samples", sorted[sorted.count / 2], sorted.last!, sorted.count),
                        "paused": "\(state.isPaused)"]
            })
            if name == "round-open-inflate", let content = viewport.window?.contentView,
               let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                // The inspector's live readout as it stood at the end of the pass (the 3D view draws blank here).
                content.cacheDisplay(in: content.bounds, to: image)
                try image.representation(using: .png, properties: [:])?
                    .write(to: output.appending(path: "round-open-inflate-inspector.png"))
                var texts: [String] = [], stack = [content]
                while let view = stack.popLast() {
                    if view is LiveReadoutLabel || view is LiveCoordinateTextField { texts.append((view as! NSTextField).stringValue) }
                    stack.append(contentsOf: view.subviews)
                }
                try OffscreenCheck.require(texts.count >= 10 && !texts.contains(""),
                                           "the gas readouts and position and rotation fields show values: \(texts)")
            }
            let median = lags.sorted().dropFirst(lags.count / 2).first ?? .infinity
            try OffscreenCheck.require(movesSteadily ? changes > 0 && median <= 3 : changes > 0,
                                       "\(name): the viewport follows the gas within 3 refreshes (median \(median))")
        }
        state.isPaused = true
    }

    @MainActor private final class ViewportTally {
        var sampled = 0
        var shown = 0
    }

    // MARK: Photography

    /// The placement of the 2026-12-03 iPhone photo pipeline check, in normalized image coordinates
    /// (top-left origin): relative depth registered on the near subject, the balloon behind its edge.
    private static let photoReference = SIMD2<Float>(0.42, 0.62)
    private static let photoReferenceMetres = 2.0
    private static let photoBalloon = SIMD2<Double>(0.66, 0.58)
    /// After the long drag, the balloon is grabbed again this soon, while the release render may still run.
    private static let regrabDelay: Duration = .milliseconds(120)

    /// A depth photo as the fixed-camera background with the 3D object editor beside it. At each
    /// preview tier the balloon's body is dragged in the editor for the measured seconds, one event
    /// per display refresh, released, grabbed again shortly after, moved for half a second and released.
    private static func measurePhotoDrag(
        _ url: URL, state: SceneState, window: NSWindow,
        measure: @MainActor (String, String, ((Double) -> Void)?, () -> [String: String]) async throws -> Void,
        viewport: @MainActor () async throws -> WorkspaceARView,
        annotate: @MainActor (PhotoPreviewResult) throws -> Void
    ) async throws {
        let history = try OffscreenCheck.value(state.sceneHistory, "workspace history")
        let photography = history.offscreenPhotography
        let probe = PhotoPreviewProbe()
        PhotoPreviewProbe.active = probe
        defer { PhotoPreviewProbe.active = nil }

        // Import as the open panel does, including the EXIF camera match.
        var importError: Error?
        let importStart = CACurrentMediaTime()
        let task = try OffscreenCheck.value(history.startPhotoImport(from: url, applyCameraExif: true) { importError = $0 },
                                            "start the photo import")
        await task.value
        if let importError { throw importError }
        let importSeconds = CACurrentMediaTime() - importStart
        let photo = try OffscreenCheck.value(photography.previewPhoto, "imported photo")
        try OffscreenCheck.require(photo.depth != nil && photography.showsPreview, "a depth photo as the fixed-camera background")
        let balloon = try OffscreenCheck.value(state.selectedObject, "selected built-in balloon")
        if photography.needsDepthScale {
            try OffscreenCheck.require(state.edit("选择深度参考点") { photography.selectReference(at: photoReference) } == true,
                                       "pick the depth reference")
            try OffscreenCheck.require(state.edit("对齐照片深度") {
                photography.alignDepth(referenceMetres: photoReferenceMetres)
            } == true, "align the photo depth")
        }
        let scale = try OffscreenCheck.value(photography.depthScale, "registered depth scale")
        let behind = try OffscreenCheck.value(photography.sampleEditedDepth(at: SIMD2<Float>(photoBalloon)),
                                              "photo depth behind the balloon") * scale
        let balloonDepth = Float(photoReferenceMetres) + 0.5 * (behind - Float(photoReferenceMetres))
        let plate = try await photography.render(objects: [], longestEdge: 640, workspaceCamera: state.editorCamera)
        let geometry = try OffscreenCheck.value(plate.cameraGeometry, "photo camera geometry")
        let direction = geometry.direction(for: photoBalloon * geometry.dimensions)
        let world = SIMD3<Float>(geometry.eye + direction * (Double(balloonDepth) / simd_dot(direction, geometry.forward)))
        try OffscreenCheck.require(state.edit("移动气球") { state.setPosition(world, for: balloon.id) } != nil,
                                   "place the balloon behind the subject")
        // The editor looks through the photo's camera, so the balloon sits where the photo shows it.
        state.setViewCamera(photography.renderingCamera(workspaceCamera: state.editorCamera))
        photography.showsObjectEditor = true
        _ = try await viewport()

        let native = PhotoPreviewSize(photo.color)
        func settle(_ tier: PhotoPreviewQuality) async throws -> Double {
            let start = CACurrentMediaTime()
            let expected = native.limited(to: tier.editingLongestEdge)
            while CACurrentMediaTime() - start < 60 {
                if history.photoObjectDrag == nil, let tag = probe.lastShown?.tag, tag.kind == .complete,
                   tag.pose == state.objectPoseRevision, tag.width == expected.width, tag.height == expected.height {
                    return CACurrentMediaTime() - start
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw OffscreenCheck(step: "settle the \(tier.rawValue) photo frame at the current pose")
        }
        func grabPoint(in view: WorkspaceARView) throws -> CGPoint {
            let object = try OffscreenCheck.value(state.workspaceObject(balloon.id), "the balloon")
            let point = view.convert(try OffscreenCheck.value(bodyPoint(of: object, in: view), "a body point of the balloon"),
                                     to: nil)
            try OffscreenCheck.require(hits(view, at: point, in: window), "the grab point reaches the editor beside the photo")
            return point
        }

        let radius: CGFloat = 60
        for tier in PhotoPreviewQuality.allCases {
            if photography.editingPreviewQuality != tier {
                state.edit("调整编辑预览质量") { photography.editingPreviewQuality = tier }
            }
            let settleBefore = try await settle(tier)
            try await Task.sleep(for: .milliseconds(400))
            let view = try await viewport()
            let log = PhotoDragLog(probe: probe, state: state)
            let grab = try grabPoint(in: view)
            log.grab = log.event()
            mouse(.leftMouseDown, at: grab, in: window)
            if history.photoObjectDrag == nil {
                try requireActive(window)
                try await Task.sleep(for: .milliseconds(50))
                let late = history.photoObjectDrag != nil
                let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
                throw OffscreenCheck(step: "the body drag starts a photo object drag (\(tier.rawValue); busy=\(history.isBusy) " +
                                     "loading=\(history.isLoadingImport) blocked=\(history.isHistoryNavigationBlocked) " +
                                     "startedLate=\(late) windowKey=\(window.isKeyWindow) appActive=\(NSApp.isActive) " +
                                     "frontmost=\(frontmost) \(view.offscreenPointerDiagnostic))")
            }
            var last = grab
            var dragEvents = 0
            log.dragStart = CACurrentMediaTime()
            try await measure("photo-drag-\(tier.rawValue)",
                              "\(tier.label) tier: left-drag the balloon in the 3D editor beside the depth photo, " +
                                "a \(Int(radius)) pt circle every 2.5 s", { t in
                let angle = 2 * Double.pi * t / 2.5
                last = CGPoint(x: grab.x - radius + radius * cos(angle), y: grab.y + radius * sin(angle))
                mouse(.leftMouseDragged, at: last, in: window)
                dragEvents += 1
                log.notePose()
                log.sampleShownAge()
            }, {
                ["dragEvents": "\(dragEvents)", "paused": "\(state.isPaused)", "lensEnabled": "\(photography.lensSettings.isEnabled)",
                 "hdr": "\(photography.isHDREnabled)", "photoPixels": "\(native.width)×\(native.height)",
                 "importSeconds": String(format: "%.2f", importSeconds),
                 "settleBeforeDragSeconds": String(format: "%.2f", settleBefore)]
            })
            log.dragEnd = CACurrentMediaTime()
            mouse(.leftMouseUp, at: last, in: window)
            log.release = log.event()
            try await Task.sleep(for: regrabDelay)

            let again = try grabPoint(in: view)
            log.regrab = log.event()
            mouse(.leftMouseDown, at: again, in: window)
            var point = again
            for step in 1...30 {
                try await Task.sleep(for: .milliseconds(16))
                point = CGPoint(x: again.x + CGFloat(step) * 1.5, y: again.y)
                mouse(.leftMouseDragged, at: point, in: window)
                log.notePose()
            }
            mouse(.leftMouseUp, at: point, in: window)
            log.finalRelease = log.event()
            _ = try await settle(tier)
            log.end = CACurrentMediaTime()
            try annotate(log.result(tier: tier))
        }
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

    static func requireActive(_ window: NSWindow) throws {
        guard !window.isKeyWindow else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication?.localizedName ?? "another app"
        throw OffscreenCheck(step: "the measured window is active (\(frontmost) is in front; run again while the Mac is idle)")
    }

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

    static func findViewport(in view: NSView) -> WorkspaceARView? {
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
        var photoPreview: PhotoPreviewResult? = nil
    }

    /// The photo pane around one gesture edge: what it showed, and the first different frame after it.
    struct PhotoEdge: Codable {
        /// `SceneState.objectPoseRevision` at the event.
        let pose: Int
        let shownPoseBefore: Int?
        let shownKindBefore: String?
        let firstNewFramePose: Int?
        let firstNewFrameKind: String?
        let firstNewFrameMs: Double?
        /// Grab: the first new frame is not older than the pose at the grab. Release: it shows the released pose.
        let firstNewFrameCorrect: Bool?
        /// Release: until the pane first shows the released pose (0 when it already did).
        let msToCurrentPose: Double?
    }

    struct PhotoPreviewResult: Codable {
        let tier: String
        let dragFrameSize, settledFrameSize: [Int]?
        let dragSeconds: Double
        let poseChangesPerSecond: Double
        /// Different drag frames the photo pane showed during the drag.
        let photoFramesShown: Int
        let photoFramesShownPerSecond: Double
        /// From the drag event that made a pose to the pane showing a frame rendered from it.
        let poseToShownMs: Stats?
        /// At each display refresh during the drag, how long ago the pose the pane shows was current.
        let shownPoseAgeMs: Stats?
        let firstDragFrameMs: Double?
        let dragRenderRequests, dragRendersShown: Int
        let dragRenderMs: Stats?
        /// Main-thread time to turn the scene into each render request.
        let prepareOnMainMs: Stats?
        let paneBodyEvaluationsPerSecond: Double
        /// A frame from an older pose replaced a newer one, from the first grab until the final settle.
        let staleFrameRegressions: Int
        /// The pane fell back to the bare photo.
        let untaggedFramesShown: Int
        let regressions: [String]
        let grab, release, regrab, finalRelease: PhotoEdge
        let finalReleaseToSettledMs: Double?
        let settledRenderMs: Stats?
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
            let photo = scenarios.compactMap(\.photoPreview)
            if !photo.isEmpty {
                lines += [
                    "", "## Photo preview during the drag", "",
                    "Frames are tagged with the object pose revision they were rendered from. Shown = the photo pane " +
                        "evaluated with a different image. Edges: the first different frame after the event, ✓ when it " +
                        "is not older (grab) or shows the released pose (release).", "",
                    "| Tier | Drag / settled px | Shown FPS (poses/s) | Pose→shown ms median / p95 / max | Shown pose age ms " +
                        "median / p95 | Drag render ms median / p95 (shown/requested) | Main prepare ms median / max | " +
                        "Stale | Grab / release / re-grab / final | Release→pose ms (final) | Final→settled ms | " +
                        "Settled render ms median / max | Pane bodies/s |",
                    "|---|---|---|---|---|---|---|---|---|---|---|---|---|",
                ]
                for p in photo {
                    func mark(_ edge: PhotoEdge) -> String {
                        guard let correct = edge.firstNewFrameCorrect else { return "–" }
                        return (correct ? "✓ " : "✗ ") + (edge.firstNewFrameKind ?? "")
                    }
                    let sizes = [p.dragFrameSize, p.settledFrameSize].map { $0.map { "\($0[0])×\($0[1])" } ?? "–" }
                    lines.append("| \(p.tier) | \(sizes.joined(separator: " / ")) | " +
                                 "\(Self.number(p.photoFramesShownPerSecond)) (\(Self.number(p.poseChangesPerSecond))) | " +
                                 "\(Self.stats(p.poseToShownMs)) | " +
                                 (p.shownPoseAgeMs.map { String(format: "%.1f / %.1f", $0.median, $0.p95) } ?? "–") + " | " +
                                 (p.dragRenderMs.map { String(format: "%.1f / %.1f", $0.median, $0.p95) } ?? "–") +
                                 " (\(p.dragRendersShown)/\(p.dragRenderRequests)) | " +
                                 (p.prepareOnMainMs.map { String(format: "%.2f / %.2f", $0.median, $0.max) } ?? "–") + " | " +
                                 "\(p.staleFrameRegressions + p.untaggedFramesShown) | " +
                                 [p.grab, p.release, p.regrab, p.finalRelease].map(mark).joined(separator: " / ") + " | " +
                                 [p.release, p.finalRelease].map { $0.msToCurrentPose.map(Self.number) ?? "–" }
                                    .joined(separator: " (") + ") | " +
                                 (p.finalReleaseToSettledMs.map(Self.number) ?? "–") + " | " +
                                 (p.settledRenderMs.map { String(format: "%.0f / %.0f", $0.median, $0.max) } ?? "–") + " | " +
                                 "\(Self.number(p.paneBodyEvaluationsPerSecond)) |")
                }
                for p in photo where !p.regressions.isEmpty {
                    lines.append("- \(p.tier) stale frames: " + p.regressions.joined(separator: "; "))
                }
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

/// One preview tier of the photography drag: the pose each drag event made, and the probe's record
/// of rendered and shown photo frames, read back into a result.
@MainActor
private final class PhotoDragLog {
    struct Event {
        let time: Double
        let pose: Int
        let shownIndex: Int
        let renderIndex: Int
    }

    private let probe: PhotoPreviewProbe
    private let state: SceneState
    private var poseTimes: [(pose: Int, time: Double)] = []
    private var ages: [Double] = []
    private var bodyEvaluations: (start: Int, end: Int) = (0, 0)
    var grab, release, regrab, finalRelease: Event?
    var dragStart = 0.0 { didSet { bodyEvaluations.start = probe.bodyEvaluations } }
    var dragEnd = 0.0 { didSet { bodyEvaluations.end = probe.bodyEvaluations } }
    var end = 0.0

    init(probe: PhotoPreviewProbe, state: SceneState) {
        self.probe = probe
        self.state = state
        notePose()
    }

    func event() -> Event {
        notePose()
        return Event(time: CACurrentMediaTime(), pose: state.objectPoseRevision, shownIndex: probe.shown.count,
                     renderIndex: probe.renders.count)
    }

    func notePose() {
        let pose = state.objectPoseRevision
        if poseTimes.last?.pose != pose { poseTimes.append((pose, CACurrentMediaTime())) }
    }

    func sampleShownAge() {
        guard let pose = probe.lastShown?.tag?.pose, let made = poseTime(pose) else { return }
        ages.append((CACurrentMediaTime() - made) * 1000)
    }

    /// When the pose a frame was rendered from was made by a drag event (or the latest one before it).
    private func poseTime(_ pose: Int) -> Double? { poseTimes.last { $0.pose <= pose }?.time }

    private func edge(_ event: Event, until limit: Double, release: Bool) -> OnscreenFrameRate.PhotoEdge {
        let before = event.shownIndex > 0 ? probe.shown[event.shownIndex - 1].tag : nil
        let after = probe.shown[event.shownIndex...].filter { $0.time <= limit }
        let first = after.first
        let correct: Bool? = first.map { shown in
            guard let pose = shown.tag?.pose else { return false }
            return release ? pose == event.pose : pose >= event.pose
        }
        var current: Double?
        if release {
            current = before?.pose == event.pose ? 0
                : after.first { $0.tag?.pose == event.pose }.map { ($0.time - event.time) * 1000 }
        }
        return .init(pose: event.pose, shownPoseBefore: before?.pose, shownKindBefore: before?.kind.rawValue,
                     firstNewFramePose: first?.tag?.pose, firstNewFrameKind: first.map { $0.tag?.kind.rawValue ?? "photo" },
                     firstNewFrameMs: first.map { ($0.time - event.time) * 1000 }, firstNewFrameCorrect: correct,
                     msToCurrentPose: current)
    }

    func result(tier: PhotoPreviewQuality) -> OnscreenFrameRate.PhotoPreviewResult {
        guard let grab, let release, let regrab, let finalRelease else { preconditionFailure("incomplete drag log") }
        let shown = Array(probe.shown[grab.shownIndex...])
        let seconds = dragEnd - dragStart
        let dragShown = shown.filter { $0.time >= dragStart && $0.time <= dragEnd && $0.tag?.kind == .drag }
        let latencies = dragShown.compactMap { shown -> Double? in
            guard let pose = shown.tag?.pose, pose > grab.pose, let made = poseTime(pose) else { return nil }
            return (shown.time - made) * 1000
        }
        let firstMove = poseTimes.first { $0.pose > grab.pose }?.time
        let firstDrag = dragShown.first?.time
        let dragRenders = probe.renders[grab.renderIndex..<release.renderIndex].filter { $0.kind == .drag }
        let settledRenders = probe.renders[grab.renderIndex...].filter { $0.kind == .complete && $0.accepted }

        var newest = grab.shownIndex > 0 ? probe.shown[grab.shownIndex - 1].tag?.pose ?? Int.min : Int.min
        var stale: [String] = []
        var untagged = 0
        for frame in shown {
            guard let tag = frame.tag else {
                untagged += 1
                continue
            }
            if tag.pose < newest {
                stale.append(String(format: "+%.0f ms %@ pose %d after %d", (frame.time - grab.time) * 1000,
                                    tag.kind.rawValue, tag.pose, newest))
            }
            newest = max(newest, tag.pose)
        }
        let settled = shown.first { $0.time > finalRelease.time && $0.tag?.kind == .complete && $0.tag?.pose == finalRelease.pose }
        let dragTag = dragShown.last?.tag
        let settledTag = settled?.tag
        return .init(
            tier: tier.rawValue, dragFrameSize: dragTag.map { [$0.width, $0.height] },
            settledFrameSize: settledTag.map { [$0.width, $0.height] }, dragSeconds: seconds,
            poseChangesPerSecond: Double(poseTimes.count { $0.time >= dragStart && $0.time <= dragEnd }) / seconds,
            photoFramesShown: dragShown.count, photoFramesShownPerSecond: Double(dragShown.count) / seconds,
            poseToShownMs: OnscreenFrameRate.Stats(latencies),
            shownPoseAgeMs: OnscreenFrameRate.Stats(ages),
            firstDragFrameMs: firstMove.flatMap { move in firstDrag.map { ($0 - move) * 1000 } },
            dragRenderRequests: dragRenders.count, dragRendersShown: dragRenders.count { $0.accepted },
            dragRenderMs: OnscreenFrameRate.Stats(dragRenders.compactMap { render in render.ready.map { ($0 - render.requested) * 1000 } }),
            prepareOnMainMs: OnscreenFrameRate.Stats(dragRenders.map { $0.prepareSeconds * 1000 }),
            paneBodyEvaluationsPerSecond: Double(bodyEvaluations.end - bodyEvaluations.start) / seconds,
            staleFrameRegressions: stale.count, untaggedFramesShown: untagged, regressions: stale,
            grab: edge(grab, until: release.time, release: false),
            release: edge(release, until: regrab.time, release: true),
            regrab: edge(regrab, until: finalRelease.time, release: false),
            finalRelease: edge(finalRelease, until: end, release: true),
            finalReleaseToSettledMs: settled.map { ($0.time - finalRelease.time) * 1000 },
            settledRenderMs: OnscreenFrameRate.Stats(settledRenders.compactMap { render in render.ready.map { ($0 - render.requested) * 1000 } }))
    }
}

/// Frames the viewport rendered, written from RealityKit's render thread.
private final class RenderLog: @unchecked Sendable {
    struct Submission: Sendable {
        let interval: UInt64
        let mount: UInt64
    }

    private let lock = NSLock()
    private var recording = false
    private var interval: UInt64 = 0
    private var mountGeneration: UInt64 = 0
    private var startTime: Double = 0
    private var renders: [Double] = []
    private var gpuEnds: [Double] = []
    private var latencies: [Double] = []
    private var updates: [Double] = []
    private var firstThreadIsMain: Bool?

    var renderThreadIsMain: Bool? { lock.withLock { firstThreadIsMain } }

    func advanceViewportGeneration() -> UInt64 {
        lock.withLock {
            mountGeneration &+= 1
            return mountGeneration
        }
    }

    func begin(at time: Double) {
        lock.withLock {
            interval &+= 1
            startTime = time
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

    func rendered(at time: Double, onMain: Bool, mount: UInt64) -> Submission? {
        lock.withLock {
            guard mount == mountGeneration else { return nil }
            if firstThreadIsMain == nil { firstThreadIsMain = onMain }
            // A callback that entered before begin must not join its new interval just by waiting for the lock.
            guard recording, time >= startTime else { return nil }
            renders.append(time)
            return Submission(interval: interval, mount: mount)
        }
    }

    func completed(at gpuEnd: Double, encodedAt time: Double, submission: Submission) {
        lock.withLock {
            // GPU completion is a diagnostic sample, not a frame presentation.
            guard recording, submission.interval == interval,
                  submission.mount == mountGeneration, gpuEnd > 0 else { return }
            gpuEnds.append(gpuEnd)
            latencies.append(gpuEnd - time)
        }
    }

    func updated(at time: Double, mount: UInt64) {
        lock.withLock {
            guard recording, mount == mountGeneration, time >= startTime else { return }
            updates.append(time)
        }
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
