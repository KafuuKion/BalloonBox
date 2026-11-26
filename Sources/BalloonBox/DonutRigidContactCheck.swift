import CryptoKit
import Foundation
import simd

@MainActor
enum DonutRigidContactCheck {
    private static let step: Float = 1 / 120
    private static let frameCount = 120
    private static let positionTolerance: Float = 2e-7
    private static let farRod: SIMD3<Float> = [3, 2, 0]
    private static let donutSHA256 = "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5"
    private static let rodSHA256 = "0d5c7c641fa91fa55f2597322295ed1089f19ed7a8afd014b8ea58bda6fb3e28"
    private static let tracksSHA256 = "d0f4e877073062466a6d4fda0c227903338d2705aeccef30bb4480c98b43a575"

    private struct Tracks: Decodable {
        struct Track: Decodable {
            let start_m: [Double]
            let end_m: [Double]
            let analytical_min_surface_gap_m: Double?
            let analytical_first_contact_fraction: Double?

            func position(at fraction: Double) -> SIMD3<Double> {
                let start = SIMD3(start_m[0], start_m[1], start_m[2])
                let end = SIMD3(end_m[0], end_m[1], end_m[2])
                return start + fraction * (end - start)
            }
        }

        let tracks: [String: Track]
    }

    private struct Motion: Equatable, Encodable {
        let position: SIMD3<Float>
        let velocity: SIMD3<Float>

        init(_ object: SceneObject) {
            position = object.position
            velocity = object.velocity
        }
    }

    private struct Asset: Encodable {
        let sha256: String
        let triangles: Int
        let sizeMetres: SIMD3<Float>
    }

    private struct InitialStep: Encodable {
        let rodPositionMetres: SIMD3<Float>
        let motion: Motion
        let extraDisplacementMetres: Float
    }

    private struct Frame: Encodable {
        let sample: Int
        let rodPositionMetres: SIMD3<Float>
        let body: Motion
        let control: Motion
        let extraDisplacementMetres: Float
    }

    private struct TrackResult: Encodable {
        let analyticalMinGapMetres: Double?
        let analyticalFirstContactFraction: Double?
        let firstResponseSample: Int?
        let maxResponseMetres: Float
        let frames: [Frame]
    }

    private struct PlatformResult: Encodable {
        let triangles: Int
        let topContactCentreYMetres: Float
        let gapLandingCentreYMetres: Float
    }

    private struct ReversedResult: Encodable {
        let sample: Int
        let centredCorrectionMetres: Float
        let offsetCorrectionMetres: Float
    }

    private struct Report: Encodable {
        let donut: Asset
        let rod: Asset
        let trackInputSHA256: String
        let stepSeconds: Float
        let isolatedInitialStep: Motion
        let centredInitialStep: InitialStep
        let offsetInitialStep: InitialStep
        let centred: TrackResult
        let offset: TrackResult
        let reversedImportedRoles: ReversedResult
        let ordinaryRotatedPlatform: PlatformResult
    }

    static func run(donut: URL, rod: URL, tracks: URL, platform: URL, output: URL) async throws {
        let trackData = try Data(contentsOf: tracks)
        let digest = SHA256.hash(data: trackData).map { String(format: "%02x", $0) }.joined()
        try OffscreenCheck.require(digest == tracksSHA256, "read the cloud-linked original track inputs")
        let inputs = try JSONDecoder().decode(Tracks.self, from: trackData)
        let centred = try OffscreenCheck.value(inputs.tracks["centred"], "the centred source track")
        let offset = try OffscreenCheck.value(inputs.tracks["offset"], "the offset source track")
        let scene = SceneState()
        scene.isPaused = true
        let donutID = try await scene.importModel(from: donut, asBalloon: true)
        let rodID = try await scene.importModel(from: rod)
        let donutAsset = try asset(in: scene, id: donutID, sha: donutSHA256, triangleCount: 911_240, isBalloon: true)
        let rodAsset = try asset(in: scene, id: rodID, sha: rodSHA256, triangleCount: 3_072, isBalloon: false)
        try OffscreenCheck.require(simd_distance(rodAsset.sizeMetres, [0.004, 0.004, 0.014]) < 1e-7,
                                   "retain the original round-tip rod dimensions")

        let initialCentre = SIMD3<Double>(0, 1.15, 0)
        func firstStep(at rodPosition: SIMD3<Float>) throws -> Motion {
            place(scene, active: donutID, at: SIMD3<Float>(initialCentre), rod: rodID, at: rodPosition)
            scene.advance(by: step)
            return try motion(in: scene, id: donutID)
        }
        let isolated = try firstStep(at: farRod)
        func initialStep(on track: Tracks.Track) throws -> InitialStep {
            let rodPosition = SIMD3<Float>(initialCentre + track.position(at: 0))
            let body = try firstStep(at: rodPosition)
            try OffscreenCheck.require(body == isolated,
                                       "the first near-track step matches the out-of-reach control at \(rodPosition), got \(body.position) vs \(isolated.position)")
            return InitialStep(rodPositionMetres: rodPosition, motion: body,
                               extraDisplacementMetres: simd_distance(body.position, isolated.position))
        }
        let centredInitialStep = try initialStep(on: centred)
        let offsetInitialStep = try initialStep(on: offset)

        // Move the fixtures together with the gravity-only control, retaining the precise relative source path.
        // The test starts high enough for the entire sweep to finish clear of the scene floor.
        let elevatedCentre = SIMD3<Float>(0, 2, 0)
        place(scene, active: donutID, at: elevatedCentre, rod: rodID, at: farRod)
        let control = try (0...frameCount).map { _ in
            scene.advance(by: step)
            return try motion(in: scene, id: donutID)
        }
        let centredResult = try follow(centred, scene: scene, active: donutID, rod: rodID,
                                       start: elevatedCentre, control: control)
        let offsetResult = try follow(offset, scene: scene, active: donutID, rod: rodID,
                                      start: elevatedCentre, control: control)
        try OffscreenCheck.require(centredResult.firstResponseSample == nil &&
                                   centredResult.frames.allSatisfy { $0.body == $0.control },
                                   "the whole centred traversal remains identical to the gravity control, first response \(String(describing: centredResult.firstResponseSample)), max \(centredResult.maxResponseMetres) m")
        let nominalFraction = try OffscreenCheck.value(offset.analytical_first_contact_fraction,
                                                       "the original offset first contact fraction")
        let nominalSample = Int(ceil(nominalFraction * Double(frameCount)))
        let firstContact = try OffscreenCheck.value(offsetResult.firstResponseSample,
                                                    "the offset rod produces a real rigid contact response")
        try OffscreenCheck.require((nominalSample...nominalSample + 1).contains(firstContact),
                                   "the offset response starts at sampled contact \(nominalSample) or the next sample, got \(firstContact)")
        try OffscreenCheck.require(offsetResult.frames[..<firstContact].allSatisfy { $0.body == $0.control } &&
                                   offsetResult.frames[firstContact].extraDisplacementMetres > positionTolerance,
                                   "the offset approach stays clear until the contact pushes the active body")

        let reversed = try await checkReversedRoles(donut: donut, rod: rod, centred: centred, offset: offset,
                                                    sample: min(frameCount, firstContact + 2))
        let platformResult = try await checkPlatform(platform)
        let report = Report(donut: donutAsset, rod: rodAsset, trackInputSHA256: digest, stepSeconds: step,
                            isolatedInitialStep: isolated, centredInitialStep: centredInitialStep,
                            offsetInitialStep: offsetInitialStep, centred: centredResult, offset: offsetResult,
                            reversedImportedRoles: reversed,
                            ordinaryRotatedPlatform: platformResult)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("donut-rigid-contact.json"), options: .atomic)
        print("Both first steps match the free control; centred clears, offset contacts at sample \(firstContact), split platform supports the ordinary balloon.")
    }

    private static func checkReversedRoles(donut: URL, rod: URL, centred: Tracks.Track, offset: Tracks.Track,
                                           sample: Int) async throws -> ReversedResult {
        let scene = SceneState()
        scene.isPaused = true
        let obstacle = try await scene.importModel(from: donut)
        let active = try await scene.importModel(from: rod, asBalloon: true)
        let centre = SIMD3<Double>(0, 1.15, 0)
        let fraction = Double(sample) / Double(frameCount)

        func advance(from position: SIMD3<Float>, obstaclePosition: SIMD3<Float>) throws -> Motion {
            place(scene, active: active, at: position, rod: obstacle, at: obstaclePosition)
            scene.advance(by: step)
            return try motion(in: scene, id: active)
        }

        func correction(at target: SIMD3<Double>) throws -> Float {
            let nominalPosition = SIMD3<Float>(target)
            let gravityCalibration = try advance(from: nominalPosition, obstaclePosition: farRod)
            let start = nominalPosition - (gravityCalibration.position - nominalPosition)
            let free = try advance(from: start, obstaclePosition: farRod)
            let placed = try advance(from: start, obstaclePosition: SIMD3<Float>(centre))
            return simd_distance(placed.position, free.position)
        }

        let centredCorrection = try correction(at: centre + centred.position(at: fraction))
        let offsetCorrection = try correction(at: centre + offset.position(at: fraction))
        try OffscreenCheck.require(centredCorrection == 0 && offsetCorrection > positionTolerance,
                                   "the same meshes retain clearance and contact when imported with reversed roles")
        return ReversedResult(sample: sample, centredCorrectionMetres: centredCorrection,
                              offsetCorrectionMetres: offsetCorrection)
    }

    private static func place(_ scene: SceneState, active: UUID, at activePosition: SIMD3<Float>,
                              rod: UUID, at rodPosition: SIMD3<Float>) {
        scene.isPaused = true
        scene.setFixed(true, for: active)
        scene.setPosition(activePosition, for: active)
        scene.setPosition(rodPosition, for: rod)
        scene.setFixed(false, for: active)
        scene.isPaused = false
    }

    private static func follow(_ track: Tracks.Track, scene: SceneState, active: UUID, rod: UUID,
                               start: SIMD3<Float>, control: [Motion]) throws -> TrackResult {
        place(scene, active: active, at: start, rod: rod, at: farRod)
        var frames: [Frame] = []
        for (sample, comparison) in control.enumerated() {
            let fraction = Double(sample) / Double(frameCount)
            let rodPosition = SIMD3<Float>(SIMD3<Double>(comparison.position) + track.position(at: fraction))
            scene.setPosition(rodPosition, for: rod)
            scene.advance(by: step)
            let actualRod = try OffscreenCheck.value(scene.workspaceObject(rod), "the prescribed rigid rod remains in the scene")
            try OffscreenCheck.require(actualRod.fixed && actualRod.position == rodPosition,
                                       "the prescribed rigid rod retains each commanded pose")
            let body = try motion(in: scene, id: active)
            frames.append(Frame(sample: sample, rodPositionMetres: actualRod.position, body: body, control: comparison,
                                extraDisplacementMetres: simd_distance(body.position, comparison.position)))
        }
        return TrackResult(analyticalMinGapMetres: track.analytical_min_surface_gap_m,
                           analyticalFirstContactFraction: track.analytical_first_contact_fraction,
                           firstResponseSample: frames.first(where: { $0.extraDisplacementMetres > positionTolerance })?.sample,
                           maxResponseMetres: frames.map(\.extraDisplacementMetres).max() ?? 0, frames: frames)
    }

    private static func checkPlatform(_ url: URL) async throws -> PlatformResult {
        let scene = SceneState()
        scene.isPaused = true
        let active = try OffscreenCheck.value(scene.selectedObject, "the ordinary workspace balloon")
        let platformID = try await scene.importModel(from: url)
        let platform = try OffscreenCheck.value(scene.workspaceObject(platformID), "the ordinary two-pad USDZ")
        guard case .imported(let model) = platform.kind else { throw OffscreenCheck(step: "load the ordinary USDZ") }
        let mesh = model.photoParts()
        let triangles = mesh.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(!mesh.isIncomplete && triangles == 24 && mesh.parts.count == 2,
                                   "use the full original ContactPads geometry")
        let tallPad = try OffscreenCheck.value(mesh.parts.first { part in
            part.mesh.positions.allSatisfy { $0.x < 0 }
        }, "the original taller ContactPads component")
        let vertices = tallPad.mesh.positions
        let low = vertices.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
        let high = vertices.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
        let y = platform.size.y / 2
        let rotation: SIMD3<Float> = [0, 33, 0]
        scene.setPosition([0, y, 0], for: platformID)
        scene.setRotation(rotation, for: platformID)
        let pad = workspaceOrientation(rotation).act((low + high) / 2)
        func drop(x: Float, z: Float) throws -> Motion {
            scene.isPaused = true
            scene.setFixed(true, for: active.id)
            scene.setPosition([x, 2, z], for: active.id)
            scene.setFixed(false, for: active.id)
            scene.isPaused = false
            for _ in 0..<240 { scene.advance(by: step) }
            return try motion(in: scene, id: active.id)
        }
        let supported = try drop(x: pad.x, z: pad.z)
        let gap = try drop(x: 0, z: 0)
        try OffscreenCheck.require(abs(supported.position.y - (y + high.y + active.collisionRadius)) < 0.005 &&
                                   abs(gap.position.y - active.collisionRadius) < 0.005,
                                   "the rotated higher pad still supports the balloon and the component gap remains open")
        return PlatformResult(triangles: triangles, topContactCentreYMetres: supported.position.y,
                              gapLandingCentreYMetres: gap.position.y)
    }

    private static func asset(in scene: SceneState, id: UUID, sha: String, triangleCount: Int,
                              isBalloon: Bool) throws -> Asset {
        let object = try OffscreenCheck.value(scene.workspaceObject(id), "the original imported USDZ")
        guard case .imported(let model) = object.kind else { throw OffscreenCheck(step: "use genuine native imported geometry") }
        let mesh = model.photoParts()
        let count = mesh.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(object.isBalloon == isBalloon && object.fixed && model.sceneResource?.sha256 == sha &&
                                   !mesh.isIncomplete && count == triangleCount, "preserve original role, source hash, and triangle count")
        return Asset(sha256: sha, triangles: count, sizeMetres: object.size)
    }

    private static func motion(in scene: SceneState, id: UUID) throws -> Motion {
        Motion(try OffscreenCheck.value(scene.workspaceObject(id), "the active original balloon"))
    }
}
