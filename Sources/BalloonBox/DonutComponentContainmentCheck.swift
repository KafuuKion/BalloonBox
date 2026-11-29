import Foundation
import simd

/// Exercises a solid component contained in the wall without crossing either wall surface.
@MainActor
enum DonutComponentContainmentCheck {
    private static let donutSHA = "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5"
    private static let fixtureSHA = "8101115880fdf9ac3d34e5783198000de900bc1b4789396bf81971c47d158790"
    private static let base = SIMD3<Float>(0, 1.15, 0)
    private static let anchorOffsetX: Float = 0.1024875
    private static let anchor = SIMD3<Float>(0.0175, 0.012002468, 0.0111575)

    private struct Pose: Encodable, Equatable {
        let position: SIMD3<Float>
        let rotation: SIMD3<Float>
        init(_ object: SceneObject) { position = object.position; rotation = object.rotationDegrees }
    }
    private struct Result: Encodable {
        let penetrationIDs: [String]
        let pausedAfterResumeAttempt: Bool
        let poseFrozen: Bool
        let resumed: Bool
        let pose: Pose
    }
    private struct Report: Encodable {
        let donutSHA256: String
        let fixtureSHA256: String
        let donutTriangles: Int
        let fixtureTriangles: Int
        let aggregateRebaseAnchorOffsetMetres: Float
        let embeddedComponentCenterRelativeToDonutMetres: SIMD3<Float>
        let containedInWall: Result
        let fullGas: Result
        let centralBore: Result
    }

    static func run(donut: URL, fixture: URL, output: URL) async throws {
        let scene = SceneState()
        scene.isPaused = true
        // The new scene's default Heart sits at the Donut's origin. Its sphere proxy
        // also counts as a balloon since ba062bb, so keep only the two tested assets.
        let defaultHeart = try OffscreenCheck.value(scene.selection, "read the default Heart")
        scene.removeObjectFromScene(defaultHeart)
        let donutID = try await scene.importModel(from: donut, asBalloon: true)
        let fixtureID = try await scene.importModel(from: fixture)
        let donutTriangles = try verify(scene, id: donutID, sha: donutSHA, expected: 911_240)
        let fixtureTriangles = try verify(scene, id: fixtureID, sha: fixtureSHA, expected: 24, singlePhotoPart: true)
        scene.setPosition(base, for: donutID)

        let embedded = try await runCase(scene, donut: donutID, fixture: fixtureID,
                                   anchor: anchor, expectPenetration: true)
        let gas = try await runCase(scene, donut: donutID, fixture: fixtureID,
                              anchor: SIMD3<Float>(anchor.x, anchor.y, 0), expectPenetration: false)
        let bore = try await runCase(scene, donut: donutID, fixture: fixtureID,
                               anchor: SIMD3<Float>(0, anchor.y, 0), expectPenetration: false)
        let report = Report(donutSHA256: donutSHA, fixtureSHA256: fixtureSHA,
                            donutTriangles: donutTriangles, fixtureTriangles: fixtureTriangles,
                            aggregateRebaseAnchorOffsetMetres: anchorOffsetX,
                            embeddedComponentCenterRelativeToDonutMetres: anchor, containedInWall: embedded,
                            fullGas: gas, centralBore: bore)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("donut-component-containment.json"), options: .atomic)
        print("Donut disconnected component containment passed: embedded tool is blocked, gas and bore clear")
    }

    private static func runCase(_ scene: SceneState, donut: UUID, fixture: UUID,
                                anchor: SIMD3<Float>, expectPenetration: Bool) async throws -> Result {
        scene.isPaused = true
        // ImportedModel recentres the fixture aggregate at x=.1025; this keeps
        // the 50 µm anchor box at the requested world coordinate.
        scene.setPosition(base + anchor + SIMD3<Float>(anchorOffsetX, 0, 0), for: fixture)
        scene.setRotation(.zero, for: fixture)
        await Task.yield()
        let ids = scene.placementPenetrationIDs
        let expected = expectPenetration ? Set([donut, fixture]) : []
        try OffscreenCheck.require(ids == expected, expectPenetration
                                   ? "the disconnected anchor contained in the Donut wall marks both objects"
                                   : "the disconnected anchor is clear in this volume")
        let before = try poses(scene, donut: donut, fixture: fixture)
        scene.isPaused = false
        try OffscreenCheck.require(scene.isPaused == expectPenetration, "resume only when the component is clear")
        scene.advance(by: 0.05)
        let after = try poses(scene, donut: donut, fixture: fixture)
        if expectPenetration {
            try OffscreenCheck.require(before == after, "blocked component placement remains frozen")
        }
        return Result(penetrationIDs: ids.map(\.uuidString).sorted(),
                      pausedAfterResumeAttempt: scene.isPaused,
                      poseFrozen: before == after, resumed: !scene.isPaused,
                      pose: after.fixture)
    }

    private static func poses(_ scene: SceneState, donut: UUID, fixture: UUID) throws -> (donut: Pose, fixture: Pose) {
        let d = try OffscreenCheck.value(scene.workspaceObject(donut), "read Donut pose")
        let f = try OffscreenCheck.value(scene.workspaceObject(fixture), "read fixture pose")
        return (Pose(d), Pose(f))
    }

    private static func verify(_ scene: SceneState, id: UUID, sha: String, expected: Int,
                               singlePhotoPart: Bool = false) throws -> Int {
        guard case .imported(let model)? = scene.workspaceObject(id)?.kind,
              let digest = model.sceneResource?.sha256, let _ = model.rigidContact else {
            throw OffscreenCheck(step: "read imported triangle index")
        }
        let geometry = model.photoParts()
        let triangles = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(digest == sha && !geometry.isIncomplete && triangles == expected &&
                                   (!singlePhotoPart || geometry.parts.count == 1),
                                   "asset hash and complete source triangles")
        return triangles
    }
}
