import AppKit
import Metal
import RealityKit
import simd

@MainActor
enum PropFixingCheck {
    private static let step: Float = 1 / 120
    private static let centre: SIMD3<Float> = [0, 1.15, 0]
    private static let pressStart = centre + [0.045, 0.012002505, 0]
    private static let pressTravel: Float = -0.006
    private static let camera = WorkspaceCamera(focus: centre + [0.016, 0.012, 0],
                                                yaw: 0, tilt: 0, distance: 0.160)

    private struct Report: Encodable {
        let donutSHA256: String
        let pressSHA256: String
        let rodSHA256: String
        let handleTravelMetres: Float
        let editedMembraneVertices: Int
        let heldPressMillimetres: Double
        let releasedPressOutwardMillimetres: Float
        let rotatedWhileFixedDegrees: Float
        let airborneFallMetres: Float
        let rodSupportYMetres: Float
        let onSupportAngularSpeed: Float
        let previewOccludingPixels: Int
        let photorealisticOccludingPixels: Int
    }

    static func run(donut: URL, press: URL, rod: URL, output: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let application = NSApplication.shared
        try OffscreenCheck.require(application.activationPolicy() == .prohibited ||
                                   application.setActivationPolicy(.prohibited), "disable desktop activation")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let scene = SceneState()
        try await scene.open(SceneDocument(objects: [], selectedID: nil, isPaused: true, camera: .init(camera)))
        let donutID = try await scene.importModel(from: donut, asBalloon: true)
        let pressID = try await scene.importModel(from: press)
        scene.setPosition(centre, for: donutID)
        scene.setPosition(pressStart, for: pressID)
        let balloon = try object(donutID, in: scene)
        let pressObject = try object(pressID, in: scene)
        let donutSHA = try sourceSHA(balloon, verifying: "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5")
        let pressSHA = try sourceSHA(pressObject)
        try OffscreenCheck.require(balloon.fixed && balloon.importedAsBalloon && pressObject.fixed &&
                                   pressObject.supportsFixing && !pressObject.isBalloon &&
                                   simd_distance(pressObject.size, .init(repeating: 0.024)) < 1e-6,
                                   "import the exact Donut and a fixed 24 mm USDZ prop using their ordinary roles")

        scene.setImportedMembrane(true, for: donutID)
        let (held, surface) = try pressWithViewport(scene, donutID: donutID, pressID: pressID)
        try OffscreenCheck.require(scene.workspaceObject(donutID)?.position == centre,
                                   "the Donut centre stays pinned while the real membrane deforms")

        scene.setFixed(false, for: pressID)
        advance(scene, ticks: 2)
        let released = try object(pressID, in: scene)
        let outward = released.position.x - held.position.x
        try OffscreenCheck.require(!released.fixed && outward > 0.00001 &&
                                   scene.workspaceObject(donutID)?.position == centre,
                                   "release the loaded press and observe outward displacement in metres: \(outward)")
        scene.setFixed(true, for: pressID)
        let releasedSurface = scene.importedMembraneSurfaces[donutID]

        // Keep editing enabled while the preview clock and held membrane are frozen.
        scene.isPaused = true
        scene.setPosition(pressStart, for: pressID)
        scene.rotateAroundFixedCenter(axis: [0, 1, 0], radians: .pi / 6, for: pressID)
        advance(scene, ticks: 8)
        let turned = try object(pressID, in: scene)
        try OffscreenCheck.require(turned.fixed && turned.position == pressStart &&
                                   abs(turned.rotationDegrees.y - 30) < 0.01 &&
                                   scene.importedMembraneSurfaces[donutID] == releasedSurface,
                                   "a fixed press still moves and rotates while paused, with the membrane frozen")

        scene.setPosition(centre + [0.016, 0.012, 0.045], for: pressID)
        scene.setRotation(.zero, for: pressID)
        let frontPress = try object(pressID, in: scene)
        let photo = PhotoBackground()
        photo.presentScene(camera: camera)
        scene.setImportedMembrane(false, for: donutID)
        let fixedPreview = try await render([balloon, frontPress], photo: photo, mode: .preview)
        let fixedStill = try await render([balloon, frontPress], photo: photo, mode: .photorealistic(membranes: [:]))
        scene.setFixed(false, for: pressID)
        advance(scene, ticks: 8)
        let freePress = try object(pressID, in: scene)
        try OffscreenCheck.require(scene.isPaused && !freePress.fixed && freePress.position == frontPress.position &&
                                   freePress.rotationDegrees == frontPress.rotationDegrees,
                                   "releasing a prop does not change global pause or the placed pose")
        let previewPixels = try await checkOcclusion(balloon: balloon, press: freePress, fixed: fixedPreview, photo: photo,
                                                     mode: .preview, image: output.appendingPathComponent("occlusion-preview.png"))
        let stillPixels = try await checkOcclusion(balloon: balloon, press: freePress, fixed: fixedStill, photo: photo,
                                                   mode: .photorealistic(membranes: [:]),
                                                   image: output.appendingPathComponent("occlusion-still.png"))
        scene.setFixed(true, for: pressID)
        scene.setPosition([0.9, 1.5, 0.4], for: pressID)

        let (rodSHA, fall, resting) = try await checkRod(in: scene, rod: rod)
        try await PropCheckpointCheck.run(rodURL: rod, output: output)

        let report = Report(donutSHA256: donutSHA, pressSHA256: pressSHA, rodSHA256: rodSHA,
                            handleTravelMetres: held.position.x - pressStart.x,
                            editedMembraneVertices: surface.edits.count, heldPressMillimetres: surface.amplitude * 1000,
                            releasedPressOutwardMillimetres: outward * 1000,
                            rotatedWhileFixedDegrees: turned.rotationDegrees.y,
                            airborneFallMetres: fall, rodSupportYMetres: resting.position.y,
                            onSupportAngularSpeed: simd_length(resting.angularVelocity), previewOccludingPixels: previewPixels,
                            photorealisticOccludingPixels: stillPixels)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("prop-fixing.json"), options: .atomic)
        print("Prop fixing: viewport handle pressed the Donut membrane; original rod fell and contacted the support; \(previewPixels)/\(stillPixels) occluding pixels")
    }

    static func runRod(rod: URL, output: URL) async throws {
        let scene = SceneState()
        scene.isPaused = true
        let (_, distance, resting) = try await checkRod(in: scene, rod: rod)
        try await PropCheckpointCheck.run(rodURL: rod, output: output)
        print("Original rod fall \(distance) m, supported centre \(resting.position.y) m.")
    }

    private static func checkRod(in scene: SceneState, rod: URL) async throws -> (String, Float, SceneObject) {
        let rodID = try await scene.importModel(from: rod)
        let rodInitial = try object(rodID, in: scene)
        let rodSHA = try sourceSHA(rodInitial, verifying: "0d5c7c641fa91fa55f2597322295ed1089f19ed7a8afd014b8ea58bda6fb3e28")
        try OffscreenCheck.require(rodInitial.fixed && rodInitial.supportsFixing && !rodInitial.isBalloon &&
                                   simd_distance(rodInitial.size, [0.004, 0.004, 0.014]) < 1e-6,
                                   "import the original 4 mm round-tipped rod as a fixed USDZ prop")
        let supportID = scene.add(.box)
        scene.setPosition([0.56, 0.50, 0.35], for: supportID)
        let support = try object(supportID, in: scene)
        let supportTop = support.position.y + support.size.y / 2
        let suspended: SIMD3<Float> = [support.position.x, supportTop + 0.14, support.position.z]
        scene.setPosition(suspended, for: rodID)
        scene.selection = rodID

        scene.isPaused = false
        advance(scene, ticks: 10)
        let stillFixed = try object(rodID, in: scene)
        try OffscreenCheck.require(!scene.isPaused && stillFixed.position == suspended && stillFixed.velocity == .zero,
                                   "a fixed rod suspended above the support holds in the running scene")
        scene.setFixed(false, for: rodID)
        advance(scene, ticks: 10)
        let falling = try object(rodID, in: scene)
        let fall = suspended.y - falling.position.y
        let elapsed = 10 * step
        let exactDrop = 0.5 * 9.81 * elapsed * elapsed
        // Semi-implicit integration over substeps stays inside the one-step error bound.
        let maximumDrop = exactDrop + 0.5 * 9.81 * elapsed * step
        try OffscreenCheck.require(!falling.fixed && !scene.isPaused && fall >= exactDrop - 0.000001 && fall <= maximumDrop + 0.000001 &&
                                   abs(falling.position.x - suspended.x) < 1e-6 &&
                                   abs(falling.position.z - suspended.z) < 1e-6 && abs(falling.velocity.y + 9.81 * elapsed) < 0.00001 &&
                                   falling.rotationDegrees == stillFixed.rotationDegrees && falling.angularVelocity == .zero,
                                   "released rod free fall, observed displacement \(fall) m, velocity \(falling.velocity) m/s and angular velocity \(falling.angularVelocity)")

        let restingHeight = supportTop + rodInitial.size.y / 2
        var lowestRodY = falling.position.y
        var peakDrift: Float = 0
        var peakSpin: Float = 0
        for _ in 0..<350 {
            advance(scene, ticks: 1)
            let current = try object(rodID, in: scene)
            lowestRodY = min(lowestRodY, current.position.y)
            let displacement = current.position - suspended
            peakDrift = max(peakDrift, hypot(displacement.x, displacement.z))
            peakSpin = max(peakSpin, simd_length(current.angularVelocity))
        }
        let resting = try object(rodID, in: scene)
        try OffscreenCheck.require(lowestRodY >= restingHeight - 0.00002 && abs(resting.position.y - restingHeight) < 0.00002 &&
                                   peakDrift < 0.00002 && peakSpin < 0.05 && simd_length(resting.velocity) < 0.001 &&
                                   scene.workspaceObject(supportID)?.position == support.position,
                                   "original rod support after 3 s: lowest centre \(lowestRodY), final \(resting.position), peak drift \(peakDrift) m, peak spin \(peakSpin) rad/s")
        scene.setFixed(true, for: rodID)
        let repinned = try object(rodID, in: scene)
        advance(scene, ticks: 10)
        try OffscreenCheck.require(repinned.fixed && repinned.position == resting.position &&
                                   repinned.velocity == .zero && repinned.angularVelocity == .zero &&
                                   scene.workspaceObject(rodID)?.position == repinned.position && !scene.isPaused,
                                   "refixing keeps the current pose and stops dynamic motion without pausing the scene")

        scene.setPosition(suspended, for: rodID)
        scene.setRotation([16, 28, 3], for: rodID)
        scene.setFixed(false, for: rodID)
        var tiltedPeakSpin: Float = 0
        for _ in 0..<24 {
            advance(scene, ticks: 1)
            tiltedPeakSpin = max(tiltedPeakSpin, simd_length(try object(rodID, in: scene).angularVelocity))
        }
        try OffscreenCheck.require(tiltedPeakSpin > 1, "the tilted rod gains angular velocity from its off-centre impact")
        print("Original rod support over 3 s: metres \(resting.position.y), peak drift \(peakDrift) m, peak spin \(peakSpin) rad/s, tilted impact spin \(tiltedPeakSpin) rad/s.")
        return (rodSHA, fall, resting)
    }

    private static func pressWithViewport(_ scene: SceneState, donutID: UUID, pressID: UUID) throws
        -> (SceneObject, ImportedMembraneSurface) {
        let frame = NSRect(x: 0, y: 0, width: 874, height: 640)
        let viewport = WorkspaceARView(frame: frame)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = viewport
        scene.selection = pressID
        viewport.syncForOffscreenCheck(scene)
        try OffscreenCheck.require(!window.isVisible, "work through native viewport events in a hidden window")
        let press = try object(pressID, in: scene)
        let radius = press.size.x * 0.76
        let first = try OffscreenCheck.value(viewport.project(press.position + [0.34 * radius, 0, 0]), "project the X handle base")
        let last = try OffscreenCheck.value(viewport.project(press.position + [1.10 * radius, 0, 0]), "project the X handle tip")
        let dx = last.x - first.x
        let dy = last.y - first.y
        let start = CGPoint(x: first.x + dx * 0.75, y: first.y + dy * 0.75)
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused, "start physical simulation at a clear placement")
        try mouse(.leftMouseDown, at: start, viewport: viewport, window: window)
        var end = start
        for tick in 1...20 {
            let fraction = CGFloat(pressTravel / (0.76 * radius)) * CGFloat(tick) / 20
            end = CGPoint(x: start.x + dx * fraction, y: start.y + dy * fraction)
            try mouse(.leftMouseDragged, at: end, viewport: viewport, window: window)
            advance(scene, ticks: 1)
        }
        try mouse(.leftMouseUp, at: end, viewport: viewport, window: window)
        advance(scene, ticks: 52)
        let held = try object(pressID, in: scene)
        let membrane = try OffscreenCheck.value(scene.importedMembraneSurfaces[donutID], "observe the deformed original Donut mesh")
        try OffscreenCheck.require(held.fixed && held.velocity == .zero && held.angularVelocity == .zero &&
                                   simd_distance(held.position, pressStart + [pressTravel, 0, 0]) < 0.00003 &&
                                   membrane.amplitude > 0.0005 && !membrane.edits.isEmpty,
                                   "dragging the real X handle holds a fixed press at the requested displacement under membrane load")
        return (held, membrane)
    }

    private static func mouse(_ type: NSEvent.EventType, at point: CGPoint, viewport: WorkspaceARView,
                              window: NSWindow) throws {
        let event = try OffscreenCheck.value(NSEvent.mouseEvent(with: type, location: viewport.convert(point, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0), "create real AppKit mouse event")
        switch type {
        case .leftMouseDown: viewport.mouseDown(with: event)
        case .leftMouseDragged: viewport.mouseDragged(with: event)
        case .leftMouseUp: viewport.mouseUp(with: event)
        default: throw OffscreenCheck(step: "send a supported viewport mouse event")
        }
    }

    private static func checkOcclusion(balloon: SceneObject, press: SceneObject, fixed: PhotoBackground.Frame,
                                       photo: PhotoBackground, mode: PhotoBackground.RenderMode, image: URL) async throws -> Int {
        let composite = try await render([balloon, press], photo: photo, mode: mode)
        let balloonOnly = try await render([balloon], photo: photo, mode: mode)
        let pressOnly = try await render([press], photo: photo, mode: mode)
        let depth = try OffscreenCheck.value(composite.depth?.metres, "read the combined depth buffer")
        let fixedDepth = try OffscreenCheck.value(fixed.depth?.metres, "read the fixed prop depth buffer")
        let balloonDepth = try OffscreenCheck.value(balloonOnly.depth?.metres, "read the Donut depth buffer")
        let pressDepth = try OffscreenCheck.value(pressOnly.depth?.metres, "read the press depth buffer")
        let pixels = try RGBAImage(composite.sdrImage)
        let fixedPixels = try RGBAImage(fixed.sdrImage)
        let balloonPixels = try RGBAImage(balloonOnly.sdrImage)
        let overlap = depth.indices.filter { pressDepth[$0].isFinite && balloonDepth[$0].isFinite && pressDepth[$0] < balloonDepth[$0] }
        try OffscreenCheck.require(!overlap.isEmpty && depth == fixedDepth && pixels.bytes == fixedPixels.bytes &&
                                   overlap.allSatisfy { abs(depth[$0] - pressDepth[$0]) < 1e-6 } &&
                                   overlap.contains { pixels[$0] != balloonPixels[$0] },
                                   "the front press actually occludes the Donut and fixed and released poses render identically")
        try PhotoExportSnapshot(frame: composite).writePNG(to: image)
        return overlap.count
    }

    private static func render(_ objects: [SceneObject], photo: PhotoBackground,
                               mode: PhotoBackground.RenderMode) async throws -> PhotoBackground.Frame {
        let frame = try await photo.render(objects: objects, longestEdge: 241, mode: mode, workspaceCamera: camera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the actual USDZ geometry")
        return frame
    }

    private static func sourceSHA(_ object: SceneObject, verifying expected: String? = nil) throws -> String {
        guard case .imported(let model) = object.kind, let digest = model.sceneResource?.sha256,
              expected == nil || digest == expected else {
            throw OffscreenCheck(step: "identify the original USDZ file for \(object.name)")
        }
        return digest
    }

    private static func object(_ id: UUID, in scene: SceneState) throws -> SceneObject {
        try OffscreenCheck.value(scene.workspaceObject(id), "read the current scene object")
    }

    private static func advance(_ scene: SceneState, ticks: Int) {
        for _ in 0..<ticks { scene.advance(by: step) }
    }
}
