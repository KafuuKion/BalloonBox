#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum VRMSpringPhotoCheck {
    private static let step = Float(VRMSpringBone.Simulation.step)
    private static let initialPosition: SIMD3<Float> = [0, 1.5, 0]
    private static let movedPosition: SIMD3<Float> = [0.24, 1.68, 0.07]
    private static let heading: Float = 17
    private static let headRoll: Float = 16
    private static let hairPart = 4
    private static let tipVertex = 4

    private struct Frames {
        let preview: RGBAImage
        let still: RGBAImage

        func hasSamePixels(as other: Self) -> Bool {
            preview.bytes == other.preview.bytes && still.bytes == other.still.bytes
        }
    }

    private struct Report: Encodable {
        let model: String
        let pauseSeconds: Double
        let stepsBeforePause: Int
        let stepsAfterWaitAndEdits: Int
        let stepsAfterZeroTimeResume: Int
        let stepsAfterFirstActiveFrame: Int
        let stepsAfterReload: Int
        let tipDropMetres: Float
        let pausedEditTipDisplacementMetres: Float
        let differenceFromRestartMetres: Float
        let maximumResumeOracleErrorMetres: Float
        let tipPositionsMetres: [String: [Float]]
        let editedPreviewPixels: Int
        let editedStillPixels: Int
    }

    static func runImported(modelURL: URL, output: URL, geometryOnly: Bool) async throws {
        let scene = SceneState()
        scene.isPaused = true
        try await scene.importVRM(from: modelURL)
        let stage = scene.vrm
        let avatar = try OffscreenCheck.value(stage.subject, "import an avatar through the workspace")
        let size = avatar.avatar.size
        scene.setPosition([0, size.y / 2, 0], for: avatar.id)
        let paused = try OffscreenCheck.value(stage.subject, "place the imported avatar")
        try OffscreenCheck.require(stage.springStepCount == 0 && stage.springError == nil,
                                   "load the author springs in the paused workspace")

        scene.isPaused = false
        for _ in 0..<12 { scene.advance(by: step) }
        scene.isPaused = true
        let advanced = try OffscreenCheck.value(stage.subject, "retain the resumed spring pose")
        let before = try paused.photoObjects().flatMap { $0.mesh.positions }
        let after = try advanced.photoObjects().flatMap { $0.mesh.positions }
        try OffscreenCheck.require(advanced.id == paused.id && advanced.position == paused.position &&
                                   advanced.rotationDegrees == paused.rotationDegrees && stage.springStepCount == 12 &&
                                   stage.springError == nil && before.count == after.count && !before.isEmpty,
                                   "resume springs at the same placement and retain the source mesh")
        let maxChange = zip(before, after).reduce(Float.zero) { max($0, simd_distance($1.0, $1.1)) }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var report: [String: Any] = [
            "sourceSHA256": try await SceneDocument.Resource.fingerprint(of: modelURL),
            "version": avatar.avatar.version.rawValue, "triangles": avatar.avatar.triangleCount,
            "stepsBefore": 0, "stepsAfter": 12, "vertices": before.count, "maximumDisplacementMetres": maxChange
        ]
        let reportURL = output.appendingPathComponent("spring-import-photo.json")
        func writeReport() throws {
            try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
                .write(to: reportURL, options: .atomic)
        }
        try writeReport()
        print("Imported VRM \(avatar.avatar.version.rawValue): \(before.count) skinned vertices, maximum spring displacement \(maxChange) m")
        if geometryOnly { return }

        let camera = WorkspaceCamera(focus: [0, size.y / 2, 0], yaw: 0, tilt: 0,
                                     distance: max(size.x, size.y) * 2.2)
        scene.setViewCamera(camera)
        let photography = PhotoBackground()
        photography.presentVRM(camera: camera)
        func capture(_ subject: VRMPhotoSubject?) async throws -> RGBAImage {
            let frame = try await photography.render(objects: [], longestEdge: 576, vrm: subject, workspaceCamera: camera)
            try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the complete imported avatar")
            return try RGBAImage(frame.image)
        }
        let empty = try await capture(nil)
        let pausedFrame = try await capture(paused)
        let advancedFrame = try await capture(advanced)
        let visiblePixels = changed(empty, pausedFrame)
        let changedPixels = changed(pausedFrame, advancedFrame)
        // MatCap shading (d000736) turns micrometre normal changes on the resting body into 1/255 rounding
        // flips across the whole figure; the second count shows the actual spring motion.
        let movedPixels = changed(pausedFrame, advancedFrame, beyond: 1)
        try write(pausedFrame, to: output.appendingPathComponent("spring-import-paused.png"))
        try write(advancedFrame, to: output.appendingPathComponent("spring-import-advanced.png"))
        report["size"] = [pausedFrame.width, pausedFrame.height]
        report["visiblePixels"] = visiblePixels
        report["changedPixels"] = changedPixels
        report["changedPixelsBeyondRounding"] = movedPixels
        try writeReport()
        print("Imported VRM \(avatar.avatar.version.rawValue): \(visiblePixels) visible pixels, \(changedPixels) pixels changed after 12 spring steps (\(movedPixels) by more than 1/255)")
    }

    static func run(modelURL: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let bytes = try Data(contentsOf: modelURL)
        let document = try VRMDocument(data: bytes)
        let rig = try VRMSpringBone.Rig(file: bytes, document: document)
        try OffscreenCheck.require(rig.segmentCount == 2 && !rig.hasColliderReferences,
                                   "the fixture has two collider-free spring segments")
        let oracle = try control(document: document, rig: rig)

        let scene = SceneState()
        let stage = scene.vrm
        if let balloon = scene.selectedObject { scene.setPosition([5, 1, 0], for: balloon.id) }
        let camera = WorkspaceCamera(focus: [0, 1.85, 0], yaw: 0, tilt: 0, distance: 3.1)
        scene.editorCamera = camera
        let photography = PhotoBackground()
        photography.presentVRM(camera: camera)
        try await stage.load(from: modelURL, rightEdge: 0)
        organize(stage, position: initialPosition)
        let subject = try OffscreenCheck.value(stage.subject, "loaded spring fixture")
        let neutral = try worldGeometry(stage)
        try OffscreenCheck.require(subject.avatar.version == .modern && subject.avatar.triangleCount == 21,
                                   "load the authored VRM 1.0 spring mesh")
        let neutralFrames = try await render(photography, scene: scene)

        for _ in 0..<14 { scene.advance(by: step) }
        scene.advance(by: step / 4)
        let falling = try worldGeometry(stage)
        let fall = neutral[hairPart][tipVertex].y - falling[hairPart][tipVertex].y
        try OffscreenCheck.require(stage.springStepCount == 14 && fall > 0 && falling[2] == neutral[2],
                                   "14 active steps lower the skinned hair tip while the face stays fixed")
        let fallingFrames = try await render(photography, scene: scene)
        try OffscreenCheck.require(changed(neutralFrames.preview, fallingFrames.preview) > 0 &&
                                   changed(neutralFrames.still, fallingFrames.still) > 0,
                                   "the running spring changes preview and still pixels")

        scene.isPaused = true
        let clock = ContinuousClock()
        let pausedAt = clock.now
        let paused = try worldGeometry(stage)
        let pausedFrames = try await render(photography, scene: scene)
        try OffscreenCheck.require(paused == falling && pausedFrames.hasSamePixels(as: fallingFrames),
                                   "pausing preserves the exact last spring state")
        try await clock.sleep(until: pausedAt.advanced(by: .seconds(20)))
        scene.advance(by: 20)
        let frozenFrames = try await render(photography, scene: scene)
        let frozen = try worldGeometry(stage)
        try OffscreenCheck.require(stage.springStepCount == 14 && frozen == paused && frozenFrames.hasSamePixels(as: pausedFrames),
                                   "the first 20 seconds and repeated renders leave the paused state unchanged")

        organize(stage, position: movedPosition)
        stage.setHeading(heading)
        stage.setAngle(headRoll, axis: 2, bone: "head")
        let edited = try worldGeometry(stage)
        let editedFrames = try await render(photography, scene: scene)
        let previewChanges = changed(frozenFrames.preview, editedFrames.preview)
        let stillChanges = changed(frozenFrames.still, editedFrames.still)
        let editDisplacement = simd_distance(edited[hairPart][tipVertex], frozen[hairPart][tipVertex])
        try OffscreenCheck.require(stage.springStepCount == 14 && editDisplacement > 0 && edited[2] != frozen[2] &&
                                   previewChanges > 0 && stillChanges > 0,
                                   "paused position, heading and head rotation update the hair, face and rendered frames")

        try await clock.sleep(until: pausedAt.advanced(by: .seconds(40)))
        scene.advance(by: 20)
        let held = try worldGeometry(stage)
        let heldSubject = try OffscreenCheck.value(stage.subject, "paused immutable snapshot")
        let heldFrames = try await render(photography, scene: scene)
        let measuredPause = pausedAt.duration(to: clock.now).components
        let wallSeconds = Double(measuredPause.seconds) + Double(measuredPause.attoseconds) / 1e18
        let heldSteps = try OffscreenCheck.value(stage.springStepCount, "paused spring counter")
        try OffscreenCheck.require(wallSeconds >= 40 && heldSteps == 14 && held == edited &&
                                   heldFrames.hasSamePixels(as: editedFrames) && scene.selectedObject?.position == [5, 1, 0],
                                   "after a real 40 second pause, renders and poses still preserve the edited state")

        scene.isPaused = false
        scene.advance(by: 0)
        let zero = try worldGeometry(stage)
        let zeroFrames = try await render(photography, scene: scene)
        let zeroSteps = try OffscreenCheck.value(stage.springStepCount, "zero-time spring counter")
        try OffscreenCheck.require(zeroSteps == 14 && zero == held && zeroFrames.hasSamePixels(as: heldFrames),
                                   "resuming without elapsed time keeps the paused frame")
        scene.advance(by: step * 3 / 4)
        let resumed = try worldGeometry(stage)
        let resumedSteps = try OffscreenCheck.value(stage.springStepCount, "resumed spring counter")
        let expected = try skinnedHair(document, pose: oracle.resumed)
        let fresh = try skinnedHair(document, pose: oracle.fresh)
        let coordinateScale = max(1, expected.map(simd_length).max() ?? 1)
        let roundoff = 128 * Float.ulpOfOne * coordinateScale
        let maxError = zip(resumed[hairPart], expected).reduce(Float.zero) { max($0, simd_distance($1.0, $1.1)) }
        let historyDifference = simd_distance(resumed[hairPart][tipVertex], fresh[tipVertex])
        try OffscreenCheck.require(resumedSteps == 15 && maxError < roundoff && historyDifference > roundoff,
                                   "the first active frame uses saved fractional time and matches a one-step solver oracle with tail history")
        let resumedFrames = try await render(photography, scene: scene)
        let priorSnapshot = try worldGeometry(heldSubject)
        try OffscreenCheck.require(changed(heldFrames.preview, resumedFrames.preview) > 0 &&
                                   changed(heldFrames.still, resumedFrames.still) > 0 &&
                                   priorSnapshot == held,
                                   "both renderers publish the first resumed step and prior snapshots keep their geometry")

        stage.remove()
        scene.advance(by: 1)
        try OffscreenCheck.require(stage.subject == nil && stage.springStepCount == nil,
                                   "removing the avatar clears the spring state")
        scene.isPaused = true
        try await stage.load(from: modelURL, rightEdge: 0)
        organize(stage, position: initialPosition)
        let reloaded = try worldGeometry(stage)
        let reloadFrames = try await render(photography, scene: scene)
        let reloadSteps = try OffscreenCheck.value(stage.springStepCount, "fresh spring counter")
        try OffscreenCheck.require(stage.subject?.id != subject.id && reloadSteps == 0 && reloaded == neutral &&
                                   reloadFrames.hasSamePixels(as: neutralFrames),
                                   "reload starts a fresh spring and restores authored pose and renders")

        for (name, frames) in [("neutral", neutralFrames), ("falling", fallingFrames), ("paused-edit", heldFrames),
                               ("resumed", resumedFrames), ("reloaded", reloadFrames)] {
            try write(frames.preview, to: output.appendingPathComponent("\(name)-preview.png"))
            try write(frames.still, to: output.appendingPathComponent("\(name)-still.png"))
        }
        let report = Report(model: modelURL.lastPathComponent, pauseSeconds: wallSeconds, stepsBeforePause: 14,
                            stepsAfterWaitAndEdits: heldSteps, stepsAfterZeroTimeResume: zeroSteps,
                            stepsAfterFirstActiveFrame: resumedSteps, stepsAfterReload: reloadSteps,
                            tipDropMetres: fall, pausedEditTipDisplacementMetres: editDisplacement,
                            differenceFromRestartMetres: historyDifference, maximumResumeOracleErrorMetres: maxError,
                            tipPositionsMetres: ["neutral": xyz(neutral[hairPart][tipVertex]), "falling": xyz(falling[hairPart][tipVertex]),
                                                 "pausedEdit": xyz(held[hairPart][tipVertex]), "resumed": xyz(resumed[hairPart][tipVertex])],
                            editedPreviewPixels: previewChanges, editedStillPixels: stillChanges)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("spring-photo-check.json"), options: .atomic)
        print("VRM spring photography: \(wallSeconds) s paused, steps 14 → \(resumedSteps), maximum oracle error \(maxError) m")
    }

    private static func organize(_ stage: VRMPhotoStage, position: SIMD3<Float>) {
        for axis in 0..<3 { stage.setPosition(position[axis], axis: axis) }
    }

    private static func worldGeometry(_ stage: VRMPhotoStage) throws -> [[SIMD3<Float>]] {
        let subject = try OffscreenCheck.value(stage.subject, "active spring fixture")
        return try worldGeometry(subject)
    }

    private static func worldGeometry(_ subject: VRMPhotoSubject) throws -> [[SIMD3<Float>]] {
        let parts = try subject.photoObjects()
        try OffscreenCheck.require(parts.count == 5 && parts[hairPart].mesh.positions.count == 6,
                                   "fixture photo geometry includes six skinned hair vertices")
        return parts.map { part in
            part.mesh.positions.map { part.position + part.orientation.act($0 * part.size) }
        }
    }

    private static func render(_ photography: PhotoBackground, scene: SceneState) async throws -> Frames {
        let subject = try OffscreenCheck.value(scene.vrm.subject, "current immutable render snapshot")
        photography.setPhotorealistic(false)
        let preview = try await photography.render(objects: scene.objects, longestEdge: 421,
                                                   mode: photography.renderMode, vrm: subject, workspaceCamera: scene.editorCamera)
        photography.setPhotorealistic(true)
        let still = try await photography.render(objects: scene.objects, longestEdge: 421,
                                                 mode: photography.renderMode, captureEvidence: true, vrm: subject,
                                                 workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(still.transmission?.rays.values.contains(where: { $0.terminalObject == subject.id }) == true,
                                   "actual product still rays hit the fixture avatar")
        return try Frames(preview: RGBAImage(preview.image), still: RGBAImage(still.image))
    }

    // Step the underlying solver on the authored fixture without SceneState, the editor stage or either renderer.
    private static func control(document: VRMDocument, rig: VRMSpringBone.Rig) throws
        -> (resumed: [simd_float4x4?], fresh: [simd_float4x4?]) {
        let head = try OffscreenCheck.value(document.humanoid["head"], "fixture head")
        let source = try primitives(document)
        let positions = source.flatMap(\.positions)
        let low = positions.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
        let high = positions.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
        let center = low + (high - low) / 2
        let neutral = rig.authoredPose(worldFromModel: placement(initialPosition, heading: 0, center: center))
        let headRotation = simd_quatf(angle: headRoll * (.pi / 180), axis: [0, 0, 1])
        let edited = rig.authoredPose(localEdits: [head: document.nodes[head].local * simd_float4x4(headRotation)],
                                      worldFromModel: placement(movedPosition, heading: heading, center: center))
        var simulation = VRMSpringBone.Simulation(rig: rig)
        for _ in 0..<14 { _ = try simulation.update(pose: neutral, elapsed: Double(step), isPaused: false) }
        _ = try simulation.update(pose: neutral, elapsed: Double(step / 4), isPaused: false)
        _ = try simulation.update(pose: edited, elapsed: 0, isPaused: true)
        let resumed = try simulation.update(pose: edited, elapsed: Double(step * 3 / 4), isPaused: false)
        var reset = VRMSpringBone.Simulation(rig: rig)
        let fresh = try reset.update(pose: edited, elapsed: Double(step), isPaused: false)
        try OffscreenCheck.require(simulation.stepCount == 15 && reset.stepCount == 1, "reference solver advances exactly one step")
        return (resumed, fresh)
    }

    private static func placement(_ position: SIMD3<Float>, heading: Float, center: SIMD3<Float>) -> simd_float4x4 {
        let orientation = simd_quatf(angle: heading * (.pi / 180), axis: [0, 1, 0])
        var transform = simd_float4x4(orientation)
        let translation = position - orientation.act(center)
        transform.columns.3 = [translation.x, translation.y, translation.z, 1]
        return transform
    }

    private static func primitives(_ document: VRMDocument) throws -> [VRMDocument.Primitive] {
        try OffscreenCheck.require(document.nodes.indices.contains(10), "fixture mesh node exists")
        let meshIndex = try OffscreenCheck.value(document.nodes[10].mesh, "fixture mesh index")
        let primitives = document.meshes[meshIndex]
        try OffscreenCheck.require(primitives.count == 5 && primitives[hairPart].positions.count == 6,
                                   "fixture mesh has five primitives and six hair vertices")
        return primitives
    }

    private static func skinnedHair(_ document: VRMDocument, pose: [simd_float4x4?]) throws -> [SIMD3<Float>] {
        let hair = try primitives(document)[hairPart]
        let skinIndex = try OffscreenCheck.value(document.nodes[10].skin, "fixture skin index")
        let skin = document.skins[skinIndex]
        let jointSet = try OffscreenCheck.value(hair.jointSets.first, "hair fixture joint weights")
        return try hair.positions.enumerated().map { index, vertex in
            try OffscreenCheck.require(jointSet.weights[index] == [1, 0, 0, 0], "fixture has one joint per hair vertex")
            let slot = jointSet.joints[index].x
            let matrix = try OffscreenCheck.value(pose[skin.joints[slot]], "reference spring joint") * skin.inverseBind[slot]
            let point = matrix * SIMD4(vertex.x, vertex.y, vertex.z, 1)
            return [point.x, point.y, point.z]
        }
    }

    private static func xyz(_ vector: SIMD3<Float>) -> [Float] { [vector.x, vector.y, vector.z] }

    /// Pixels whose largest channel difference exceeds `beyond` (in 1/255 steps).
    private static func changed(_ a: RGBAImage, _ b: RGBAImage, beyond tolerance: Int = 0) -> Int {
        (0..<(a.width * a.height)).count { pixel in
            let (p, q) = (a[pixel], b[pixel])
            return (0..<4).contains { abs(Int(p[$0]) - Int(q[$0])) > tolerance }
        }
    }

    private static func write(_ image: RGBAImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "open spring photography PNG")
        }
        CGImageDestinationAddImage(destination, try image.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write spring photography PNG")
    }
}
#endif
