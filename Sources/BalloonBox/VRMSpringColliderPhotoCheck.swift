#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum VRMSpringColliderPhotoCheck {
    private typealias Point = SIMD3<Float>
    private typealias Geometry = [[Point]]

    private enum Strand: Int, CaseIterable {
        case sphere = 4, capsule, unassigned

        var name: String {
            switch self {
            case .sphere: "sphere"
            case .capsule: "capsule"
            case .unassigned: "unassigned"
            }
        }
    }

    private struct Clearance {
        let gap: Float
        let shaftParameter: Float?
    }

    private struct Frames {
        let preview: RGBAImage
        let still: RGBAImage

        func changes(from other: Self) -> [Int] {
            [VRMSpringColliderPhotoCheck.changed(preview, other.preview),
             VRMSpringColliderPhotoCheck.changed(still, other.still)]
        }
    }

    private struct Report: Encodable {
        let model: String
        let control: String
        let steps: [String: Int]
        let colliderRadiusMetres: Float
        let tailRadiusMetres: Float
        let registeredMinimumGapsMetres: [String: Float]
        let controlMinimumGapsMetres: [String: Float]
        let capsuleShaftParameterAtContact: Float
        let unassignedVerticesStayedExact: Bool
        let pausedRigidTransformMaximumErrorMetres: Float
        let pausedClearanceMaximumErrorMetres: Float
        let resumedMinimumRegisteredGapMetres: Float
        let firstStepMaximumVertexMotionMetres: Float
        let matchedFirstStepWithoutWait: Bool
        let firstStepDifferenceFromRestartMetres: Float
        let changedPixels: [String: [String: Int]]
    }

    private static let step = Float(VRMSpringBone.Simulation.step)
    private static let ticks = 24
    private static let head: Point = [0, 1.2, 0]
    private static let radius: Float = 0.08
    private static let tailRadius: Float = 0.018

    static func run(modelURL: URL, controlURL: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let center = try authoredCenter(modelURL)
        let scene = try await load(modelURL, position: center)
        let control = try await load(controlURL, position: center)
        let authored = try geometry(scene.vrm)
        let authoredControl = try geometry(control.vrm)
        try OffscreenCheck.require(authored == authoredControl, "collider and control mesh match at rest")
        let roundoff = max(1, authored.flatMap { $0 }.map(simd_length).max() ?? 1) * 256 * Float.ulpOfOne
        for (strand, y, z) in [(Strand.sphere, Float(2.55), Float(0.13)), (.capsule, 2.28, 0.17), (.unassigned, 2.02, 0.21)] {
            let midpoints = tails(authored, strand: strand)
            try OffscreenCheck.require(simd_distance(midpoints[0], [1.22, y, z]) < roundoff &&
                                       simd_distance(midpoints[1], [1.50, y, z]) < roundoff,
                                       "\(strand.name) mesh row centers are the two authored solver tails")
        }

        var activeSamples: [[Clearance]] = []
        var controlSamples: [[Clearance]] = []
        for _ in 0..<ticks {
            scene.advance(by: step)
            control.advance(by: step)
            let current = try geometry(scene.vrm)
            let free = try geometry(control.vrm)
            try OffscreenCheck.require(current[Strand.unassigned.rawValue] == free[Strand.unassigned.rawValue],
                                       "an unassigned collider does not change its neighboring strand at any step")
            activeSamples.append(Strand.allCases.flatMap { separations(current, strand: $0) })
            controlSamples.append(Strand.allCases.flatMap { separations(free, strand: $0) })
        }
        try verifyClock(scene.vrm, steps: ticks)
        try verifyClock(control.vrm, steps: ticks)

        var activeMinimums: [String: Float] = [:]
        var controlMinimums: [String: Float] = [:]
        for (index, strand) in Strand.allCases.enumerated() {
            let entries = (index * 2)..<(index * 2 + 2)
            let active = activeSamples.flatMap { $0[entries] }.map(\.gap).min() ?? .infinity
            let free = controlSamples.flatMap { $0[entries] }.map(\.gap).min() ?? .infinity
            activeMinimums[strand.name] = active
            controlMinimums[strand.name] = free
            try OffscreenCheck.require(free < -roundoff, "independent \(strand.name) negative control crosses the collider margin")
            if strand == .unassigned {
                try OffscreenCheck.require(active == free, "unassigned sphere permits the same penetration in both runs")
            } else {
                try OffscreenCheck.require(abs(active) <= roundoff, "registered \(strand.name) tails reach contact and avoid penetration, minimum gap \(active) m")
            }
        }
        let capsuleSamples = activeSamples.flatMap { $0[2..<4] }
        let shaftContact = capsuleSamples.first { sample in
            guard let t = sample.shaftParameter else { return false }
            return abs(sample.gap) <= roundoff && t > roundoff && t < 1 - roundoff
        }
        let shaft = try OffscreenCheck.value(shaftContact?.shaftParameter, "capsule shaft interior contact")

        let photography = PhotoBackground()
        photography.presentVRM(camera: scene.editorCamera)
        let contactFrames = try await render(photography, scene: scene)
        let freeFrames = try await render(photography, scene: control)
        let contactPixels = contactFrames.changes(from: freeFrames)
        try OffscreenCheck.require(contactPixels.allSatisfy { $0 > 0 }, "registered collisions affect both actual photography modes")

        scene.advance(by: step / 4)
        let running = try geometry(scene.vrm)
        scene.isPaused = true
        scene.advance(by: 30)
        let frozen = try geometry(scene.vrm)
        let frozenFrames = try await render(photography, scene: scene)
        try verifyClock(scene.vrm, steps: ticks)
        try OffscreenCheck.require(frozen == running && frozenFrames.changes(from: contactFrames) == [0, 0],
                                   "pausing and large supplied elapsed time preserve both mesh and rendered contact exactly")

        let position = center + Point(0.22, 0.12, 0.07)
        let heading: Float = 14
        let roll: Float = 11
        let yawRotation = simd_quatf(angle: heading * .pi / 180, axis: [0, 1, 0])
        let headRotation = simd_quatf(angle: roll * .pi / 180, axis: [0, 0, 1])
        func transport(_ point: Point) -> Point {
            position + yawRotation.act(head + headRotation.act(point - head) - center)
        }
        place(scene.vrm, position: position, heading: heading, roll: roll)
        let edited = try geometry(scene.vrm)
        let editedSnapshot = try OffscreenCheck.value(scene.vrm.subject, "immutable paused contact snapshot")
        let editedFrames = try await render(photography, scene: scene)
        scene.advance(by: 30)
        let held = try geometry(scene.vrm)
        try verifyClock(scene.vrm, steps: ticks)
        let rigidError = Strand.allCases.reduce(Float.zero) { error, strand in
            max(error, maximumDistance(held[strand.rawValue], frozen[strand.rawValue].map(transport)))
        }
        let clearanceError = Strand.allCases.flatMap { strand in
            zip(separations(frozen, strand: strand), separations(held, strand: strand, transform: transport)).map {
                abs($0.gap - $1.gap)
            }
        }.max() ?? .infinity
        let editPixels = editedFrames.changes(from: frozenFrames)
        try OffscreenCheck.require(edited == held && rigidError < roundoff && clearanceError < roundoff &&
                                   editPixels.allSatisfy { $0 > 0 },
                                   "paused head and subject edits transport the held tails and colliders rigidly, with no physics advancement")

        scene.isPaused = false
        scene.advance(by: 0)
        let zeroTime = try geometry(scene.vrm)
        try verifyClock(scene.vrm, steps: ticks)
        try OffscreenCheck.require(zeroTime == held, "resuming with zero elapsed time preserves the exact contact mesh")
        scene.advance(by: step * 3 / 4)
        let resumed = try geometry(scene.vrm)
        try verifyClock(scene.vrm, steps: ticks + 1)
        let resumedFrames = try await render(photography, scene: scene)
        let resumedPixels = resumedFrames.changes(from: editedFrames)
        let prior = try geometry(editedSnapshot)
        let resumedGap = [Strand.sphere, .capsule].flatMap { separations(resumed, strand: $0, transform: transport) }
            .map(\.gap).min() ?? -.infinity
        let resumedMotion = Strand.allCases.map { maximumDistance(resumed[$0.rawValue], held[$0.rawValue]) }
            .max() ?? .infinity
        try OffscreenCheck.require(resumedGap >= -roundoff, "the first resumed step keeps registered tails outside the colliders")

        let noWait = try await load(modelURL, position: center)
        for _ in 0..<ticks { noWait.advance(by: step) }
        noWait.advance(by: step / 4)
        noWait.isPaused = true
        place(noWait.vrm, position: position, heading: heading, roll: roll)
        noWait.isPaused = false
        noWait.advance(by: step * 3 / 4)
        try verifyClock(noWait.vrm, steps: ticks + 1)
        let unwaited = try geometry(noWait.vrm)
        try OffscreenCheck.require(resumed == unwaited, "paused elapsed time does not change the first resumed step")

        let fresh = try await load(modelURL, position: position, heading: heading, roll: roll)
        fresh.advance(by: step)
        try verifyClock(fresh.vrm, steps: 1)
        let restarted = try geometry(fresh.vrm)
        let resumeDifference = Strand.allCases.reduce(Float.zero) { difference, strand in
            max(difference, maximumDistance(resumed[strand.rawValue], restarted[strand.rawValue]))
        }
        try OffscreenCheck.require(prior == held && resumedPixels.allSatisfy { $0 > 0 } && resumeDifference > roundoff,
                                   "one resumed step reaches both renderers without resetting history or mutating the paused snapshot")

        for (name, frames) in [("registered", contactFrames), ("control", freeFrames), ("paused-edit", editedFrames), ("resumed", resumedFrames)] {
            try write(frames.preview, to: output.appendingPathComponent("\(name)-preview.png"))
            try write(frames.still, to: output.appendingPathComponent("\(name)-still.png"))
        }
        let report = Report(model: modelURL.lastPathComponent, control: controlURL.lastPathComponent,
                            steps: ["beforePause": ticks, "paused": ticks, "zeroTimeResume": ticks, "firstActiveStep": ticks + 1],
                            colliderRadiusMetres: radius, tailRadiusMetres: tailRadius,
                            registeredMinimumGapsMetres: activeMinimums, controlMinimumGapsMetres: controlMinimums,
                            capsuleShaftParameterAtContact: shaft, unassignedVerticesStayedExact: true,
                            pausedRigidTransformMaximumErrorMetres: rigidError, pausedClearanceMaximumErrorMetres: clearanceError,
                            resumedMinimumRegisteredGapMetres: resumedGap, firstStepMaximumVertexMotionMetres: resumedMotion,
                            matchedFirstStepWithoutWait: true,
                            firstStepDifferenceFromRestartMetres: resumeDifference,
                            changedPixels: ["registeredVsControl": pixelCounts(contactPixels), "pausedEdit": pixelCounts(editPixels),
                                            "firstActiveStep": pixelCounts(resumedPixels)])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("spring-collider-photo-check.json"), options: .atomic)
        print("VRM spring collider photography: sphere gap \(activeMinimums["sphere"] ?? .nan) m, capsule gap \(activeMinimums["capsule"] ?? .nan) m, shaft t \(shaft), steps \(ticks) → \(ticks + 1)")
    }

    private static func authoredCenter(_ url: URL) throws -> Point {
        let document = try VRMDocument(data: Data(contentsOf: url))
        try OffscreenCheck.require(document.version == .modern && document.humanoid["head"] == 5 &&
                                   document.nodes.indices.contains(10), "authored fixture nodes")
        let mesh = try OffscreenCheck.value(document.nodes[10].mesh, "authored fixture mesh")
        let positions = document.meshes[mesh].flatMap(\.positions)
        let low = positions.reduce(Point(repeating: .infinity), simd_min)
        let high = positions.reduce(Point(repeating: -.infinity), simd_max)
        return low + (high - low) / 2
    }

    private static func load(_ url: URL, position: Point, heading: Float = 0, roll: Float = 0) async throws -> SceneState {
        let scene = SceneState()
        scene.isPaused = true
        if let balloon = scene.selectedObject { scene.setPosition([5, 1, 0], for: balloon.id) }
        scene.editorCamera = WorkspaceCamera(focus: [0.46, 1.73, 0], yaw: 0, tilt: 0, distance: 3.6)
        try await scene.vrm.load(from: url, rightEdge: 0)
        place(scene.vrm, position: position, heading: heading, roll: roll)
        scene.isPaused = false
        try verifyClock(scene.vrm, steps: 0)
        return scene
    }

    private static func place(_ stage: VRMPhotoStage, position: Point, heading: Float, roll: Float) {
        for axis in 0..<3 { stage.setPosition(position[axis], axis: axis) }
        stage.setHeading(heading)
        stage.setAngle(roll, axis: 2, bone: "head")
    }

    private static func verifyClock(_ stage: VRMPhotoStage, steps: Int) throws {
        try OffscreenCheck.require(stage.springError == nil && stage.springStepCount == steps,
                                   "spring clock has \(steps) steps and no playback error, actual \(String(describing: stage.springStepCount)): \(stage.springError ?? "none")")
    }

    private static func geometry(_ stage: VRMPhotoStage) throws -> Geometry {
        try geometry(OffscreenCheck.value(stage.subject, "collider fixture subject"))
    }

    private static func geometry(_ subject: VRMPhotoSubject) throws -> Geometry {
        let parts = try subject.photoObjects()
        try OffscreenCheck.require(parts.count == 7 && Strand.allCases.allSatisfy { parts[$0.rawValue].mesh.positions.count == 6 },
                                   "native photo geometry has three six-vertex strands")
        return parts.map { part in
            part.mesh.positions.map { part.position + part.orientation.act($0 * part.size) }
        }
    }

    private static func tails(_ geometry: Geometry, strand: Strand) -> [Point] {
        let strip = geometry[strand.rawValue]
        return [(strip[2] + strip[3]) / 2, (strip[4] + strip[5]) / 2]
    }

    private static func separations(_ geometry: Geometry, strand: Strand, transform: (Point) -> Point = { $0 }) -> [Clearance] {
        let tip = tails(geometry, strand: strand)
        switch strand {
        case .sphere, .unassigned:
            let center = transform(strand == .sphere ? [1.19, 2.41, 0.13] : [1.19, 1.88, 0.21])
            return tip.map { Clearance(gap: simd_distance($0, center) - radius - tailRadius, shaftParameter: nil) }
        case .capsule:
            let start = transform([1.19, 2.14, 0.06])
            let vector = transform([1.19, 2.14, 0.28]) - start
            return tip.map { point in
                let parameter = min(1, max(0, simd_dot(point - start, vector) / simd_length_squared(vector)))
                let closest = start + parameter * vector
                return Clearance(gap: simd_distance(point, closest) - radius - tailRadius, shaftParameter: parameter)
            }
        }
    }

    private static func maximumDistance(_ a: [Point], _ b: [Point]) -> Float {
        zip(a, b).reduce(Float.zero) { max($0, simd_distance($1.0, $1.1)) }
    }

    private static func render(_ photography: PhotoBackground, scene: SceneState) async throws -> Frames {
        let subject = try OffscreenCheck.value(scene.vrm.subject, "current VRM snapshot")
        photography.setPhotorealistic(false)
        let preview = try await photography.render(objects: scene.objects, longestEdge: 448, mode: photography.renderMode,
                                                   vrm: subject, workspaceCamera: scene.editorCamera)
        photography.setPhotorealistic(true)
        let still = try await photography.render(objects: scene.objects, longestEdge: 448, mode: photography.renderMode,
                                                 captureEvidence: true, vrm: subject, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(still.transmission?.rays.values.contains(where: { $0.terminalObject == subject.id }) == true,
                                   "photography still rays terminate on the fixture")
        return try Frames(preview: RGBAImage(preview.image), still: RGBAImage(still.image))
    }

    private nonisolated static func changed(_ a: RGBAImage, _ b: RGBAImage) -> Int {
        (0..<(a.width * a.height)).count { a[$0] != b[$0] }
    }

    private static func pixelCounts(_ pair: [Int]) -> [String: Int] { ["preview": pair[0], "still": pair[1]] }

    private static func write(_ image: RGBAImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "open spring collider photography PNG")
        }
        CGImageDestinationAddImage(destination, try image.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write spring collider photography PNG")
    }
}
#endif
