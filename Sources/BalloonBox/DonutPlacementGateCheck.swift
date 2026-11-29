import Foundation
import simd

@MainActor
enum DonutPlacementGateCheck {
    private static let donutSHA = "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5"
    private static let rodSHA = "0d5c7c641fa91fa55f2597322295ed1089f19ed7a8afd014b8ea58bda6fb3e28"
    private static let base = SIMD3<Float>(0, 1.15, 0)
    private static let y: Float = 0.012002504
    private static let inside = SIMD3<Float>(0.0175, y, 0)
    private static let exterior = SIMD3<Float>(0.0175, y, 0.018)
    private static let crossing = SIMD3<Float>(0.0175, y, 0.0105)
    private static let turned = SIMD3<Float>(-90, 0, 0)

    private struct Pose: Encodable, Equatable {
        let position: SIMD3<Float>
        let rotation: SIMD3<Float>
        init(_ object: SceneObject) { position = object.position; rotation = object.rotationDegrees }
    }

    private struct Report: Encodable {
        let donutSHA256: String
        let rodSHA256: String
        let donutTriangles: Int
        let rodTriangles: Int
        let partialPose: Pose
        let pausedPlacementAffectedObjectCount: Int
        let blockedPoseUnchanged: Bool
        let clearedByUserPlacement: Bool
        let fullyInAirClearOpenAndSealed: Bool
        let centralBoreClear: Bool
        let viewportAffectedObjectCount: Int
        let viewportClearedCount: Int
        let exactTangencyClear: Bool
        let penetratedSheetAndCoincidentSolidsDetected: Bool
        let triangulationSeamDetected: Bool
        let deformedSurfaceTakesPrecedence: Bool
        let fromCleanContactRunningPressMetres: Double
        let historyRestorePaused: Bool
        let projectRestorePausedAndMarked: Bool
    }

    static func run(donut: URL, rod: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try checkFiniteControls()
        let scene = SceneState()
        scene.isPaused = true
        // Keep only the tested pair: the default Heart shares the Donut origin (see ba062bb).
        scene.removeObjectFromScene(try OffscreenCheck.value(scene.selection, "read the default Heart"))
        let balloonID = try await scene.importModel(from: donut, asBalloon: true)
        let rodID = try await scene.importModel(from: rod)
        try verify(scene, id: balloonID, sha: donutSHA, triangles: 911_240)
        try verify(scene, id: rodID, sha: rodSHA, triangles: 3_072)
        scene.setPosition(base, for: balloonID)
        let expected: Set<UUID> = [balloonID, rodID]

        func place(_ local: SIMD3<Float>, rotation: SIMD3<Float> = turned) {
            scene.setPosition(base + local, for: rodID)
            scene.setRotation(rotation, for: rodID)
        }

        func pairPose() throws -> (Pose, Pose) {
            let balloon = try OffscreenCheck.value(scene.workspaceObject(balloonID), "read the original Donut")
            let rod = try OffscreenCheck.value(scene.workspaceObject(rodID), "read the placed rod")
            return (Pose(balloon), Pose(rod))
        }

        place(crossing)
        await Task.yield()
        let blocked = try pairPose()
        try OffscreenCheck.require(scene.placementPenetrationIDs == expected &&
                                   blocked.1.position == base + crossing && blocked.1.rotation == turned,
                                   "paused placement accepts the exact crossing pose and marks only the actual pair")
        let highlighted = try WorkspaceARView.placementHighlightIDsForOffscreenCheck(scene: scene)
        try OffscreenCheck.require(highlighted == expected, "render an outline only for the two affected objects")

        scene.isPaused = false
        try OffscreenCheck.require(scene.isPaused, "no physical step can begin at the crossing")
        scene.advance(by: 0.05)
        let frozen = try pairPose()
        try OffscreenCheck.require(blocked == frozen, "the blocked pause leaves the user pose unchanged")
        let saved = output.appendingPathComponent("crossing-placement.balloonbox.json")
        try scene.makeDocument(includingCheckpoint: true).write(to: saved)

        place(inside)
        await Task.yield()
        try OffscreenCheck.require(scene.placementPenetrationIDs.isEmpty, "manual reposition clears the indicators")
        let cleared = try WorkspaceARView.placementHighlightIDsForOffscreenCheck(scene: scene)
        try OffscreenCheck.require(cleared.isEmpty, "remove the actual outlines once the rod is clear")
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused, "whole rod in the actual gas cavity can resume")

        scene.isPaused = true
        scene.setImportedMembrane(true, for: balloonID)
        try OffscreenCheck.require(scene.setImportedAirChamberSealed(true, for: balloonID), "seal original cavity while paused")
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty,
                                   "whole rod in the sealed chamber can also resume")
        scene.advance(by: 1 / 120)
        scene.isPaused = true
        place([0, y, 0], rotation: .zero)
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty,
                                   "the open through-hole remains clear even with sealed air")
        scene.setImportedMembrane(false, for: balloonID)

        place(exterior)
        let stopped = scene.transformRigidly(translation: SIMD3<Double>(inside - exterior), axis: [0, 0, 1],
                                              radians: .pi / 18, for: rodID)
        try OffscreenCheck.require(stopped > 0 && stopped < 0.5, "reach the undamaged outer contact from a clear approach")
        scene.isPaused = true
        scene.setImportedMembrane(true, for: balloonID)
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty,
                                   "a clear contact-side start allows a running press")
        let stoppedRod = try OffscreenCheck.value(scene.workspaceObject(rodID), "read the safe press start")
        scene.setPosition(stoppedRod.position - [0, 0, 0.00012], for: rodID)
        scene.advance(by: 1 / 120)
        let amplitude = scene.importedMembraneSurfaces[balloonID]?.amplitude ?? 0
        try OffscreenCheck.require(amplitude > 0, "a deliberate live exterior press still deforms the original wall")
        scene.setImportedMembrane(false, for: balloonID)

        place(crossing)
        let exactHistoryPose = try pairPose()
        let history = scene.revalidatePlacementAfterHistoryRestore()
        try OffscreenCheck.require(history == expected && scene.isPaused,
                                   "the shared history hook automatically pauses a restored crossing")
        scene.advance(by: 1 / 120)
        let historyAfter = try pairPose()
        try OffscreenCheck.require(historyAfter == exactHistoryPose, "history pause leaves both saved poses intact")

        place(inside)
        scene.isPaused = false
        try await scene.open(SceneDocument.read(from: saved))
        let restored = try pairPose()
        try OffscreenCheck.require(restored == blocked && scene.isPaused && scene.placementPenetrationIDs == expected,
                                   "opening a real project restores and marks its crossing without changing it")

        let report = Report(donutSHA256: donutSHA, rodSHA256: rodSHA, donutTriangles: 911_240, rodTriangles: 3_072,
                            partialPose: blocked.1, pausedPlacementAffectedObjectCount: expected.count,
                            blockedPoseUnchanged: blocked == frozen, clearedByUserPlacement: true,
                            fullyInAirClearOpenAndSealed: true, centralBoreClear: true,
                            viewportAffectedObjectCount: highlighted.count, viewportClearedCount: cleared.count,
                            exactTangencyClear: true, penetratedSheetAndCoincidentSolidsDetected: true,
                            triangulationSeamDetected: true, deformedSurfaceTakesPrecedence: true, fromCleanContactRunningPressMetres: amplitude,
                            historyRestorePaused: true, projectRestorePausedAndMarked: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("donut-placement-gate.json"), options: .atomic)
        print("Placement gate: real crossing blocked; exact tangency, gas and bore open; history and project reload mark exact poses")
    }

    static func runHistoryPlacement(donut: URL, rod: URL) async throws {
        let scene = SceneState()
        scene.isPaused = true
        // Keep only the tested pair: the default Heart shares the Donut origin (see ba062bb).
        scene.removeObjectFromScene(try OffscreenCheck.value(scene.selection, "read the default Heart"))
        let balloonID = try await scene.importModel(from: donut, asBalloon: true)
        let rodID = try await scene.importModel(from: rod)
        try verify(scene, id: balloonID, sha: donutSHA, triangles: 911_240)
        try verify(scene, id: rodID, sha: rodSHA, triangles: 3_072)
        scene.setPosition(base, for: balloonID)
        scene.setPosition(base + inside, for: rodID)
        scene.setRotation(turned, for: rodID)
        let witnessID = scene.add(.balloon)
        scene.setPosition([3, 2, 0], for: witnessID)
        scene.setFixed(false, for: witnessID)

        func snapshot() throws -> SceneDocument {
            try scene.makeDocument(includingCheckpoint: true)
        }

        func witness() throws -> SceneObject {
            try OffscreenCheck.value(scene.workspaceObject(witnessID), "read the separate falling balloon")
        }

        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused, "the rod starts clear of both walls")
        let seed: Float = 3.0 / 4096
        let slice: Float = 1.0 / 256
        scene.advance(by: seed)
        // Install the crossing pose as a restore caller would before the shared finalizer.
        scene.setPosition(base + crossing, for: rodID)
        let saved = try snapshot()
        try OffscreenCheck.require(saved.checkpoint?.remainder == seed && !saved.isPaused,
                                   "capture a running crossing state with a nonzero fractional step")
        let affected: Set<UUID> = [balloonID, rodID]
        let marked = scene.revalidatePlacementAfterHistoryRestore()
        try OffscreenCheck.require(marked == affected && scene.isPaused, "the finalizer pauses and marks the restored pair")
        scene.isPaused = false
        scene.advance(by: 0.05)
        let blocked = try snapshot()
        try OffscreenCheck.require(blocked.isPaused && blocked.objects == saved.objects && blocked.checkpoint == saved.checkpoint,
                                   "attempted resume at the crossing preserves the exact saved poses and checkpoint")

        try await scene.open(saved)
        let reopened = try snapshot()
        try OffscreenCheck.require(reopened.isPaused && scene.placementPenetrationIDs == affected &&
                                   reopened.objects == saved.objects && reopened.checkpoint == saved.checkpoint,
                                   "opening the checkpoint restores the exact crossing and fractional step")

        scene.setPosition(base + inside, for: rodID)
        scene.isPaused = false
        let resumed = try snapshot()
        let stationary = try witness()
        try OffscreenCheck.require(!resumed.isPaused && scene.placementPenetrationIDs.isEmpty &&
                                   resumed.checkpoint?.remainder == seed,
                                   "moving the rod clear and resuming preserves the separate balloon's pending step")

        // Both slices together are shorter than one 120 Hz tick, but with the saved phase they cross it.
        scene.advance(by: slice)
        let first = try snapshot()
        let beforeTick = try witness()
        try OffscreenCheck.require(first.checkpoint?.remainder == seed + slice &&
                                   beforeTick.position == stationary.position && beforeTick.velocity == stationary.velocity,
                                   "the first substep advances only the clock accumulator")
        scene.advance(by: slice)
        let second = try snapshot()
        let afterTick = try witness()
        let expectedRemainder = seed + slice + slice - (1.0 / 120)
        try OffscreenCheck.require(second.checkpoint?.remainder == expectedRemainder &&
                                   afterTick.position.y < stationary.position.y && afterTick.velocity.y < stationary.velocity.y,
                                   "the second substep runs one fixed tick at the restored phase")
        print("Donut history placement passed: saved remainder \(seed) s, resumed remainder \(expectedRemainder) s after one fixed tick")
    }

    private static func checkFiniteControls() throws {
        let sheet = ImportedRigidContact(meshes: [
            PhotoMesh(positions: [[-2, -2, 0], [2, -2, 0], [0, 2, 0]], indices: [0, 1, 2])
        ])
        let cube = ImportedRigidContact(meshes: [.unitBox])
        let identity = simd_quatd(angle: 0, axis: [0, 1, 0])
        let sheetContact = sheet.hasPlacementPenetration(with: cube, obstacleOrigin: [0, 0, 0.5], obstacleRotation: identity)
        let boxFaceContact = cube.hasPlacementPenetration(with: cube, obstacleOrigin: [0, 0, 1], obstacleRotation: identity)
        try OffscreenCheck.require(!sheetContact && !boxFaceContact, "clean tangency includes coincident opposing faces")
        try OffscreenCheck.require(sheet.hasPlacementPenetration(with: cube, obstacleOrigin: .zero, obstacleRotation: identity) &&
                                   cube.hasPlacementPenetration(with: cube, obstacleOrigin: .zero, obstacleRotation: identity),
                                   "actual crossing and coincident closed volumes both count")
        let seamed = boxWithMiddleSeam()
        let broadSheet = ImportedRigidContact(meshes: [
            PhotoMesh(positions: [[-6, -6, 0], [6, -6, 0], [-6, 6, 0]], indices: [0, 1, 2])
        ])
        try OffscreenCheck.require(broadSheet.hasPlacementPenetration(with: seamed, obstacleOrigin: .zero,
                                                                    obstacleRotation: identity) &&
                                   !broadSheet.hasPlacementPenetration(with: seamed, obstacleOrigin: [0, 0, 1],
                                                                     obstacleRotation: identity),
                                   "an aligned side seam counts only if the sheet enters actual closed material")
        let displaced: [Int: SIMD3<Float>] = [0: [-2, -2, 1], 1: [2, -2, 1], 2: [0, 2, 1]]
        let leavesOriginal = sheet.hasPlacementPenetration(with: cube, obstacleOrigin: .zero,
                                                           obstacleRotation: identity, positions: displaced)
        let entersDeformed = sheet.hasPlacementPenetration(with: cube, obstacleOrigin: [0, 0, 1],
                                                          obstacleRotation: identity, positions: displaced)
        try OffscreenCheck.require(!leavesOriginal && entersDeformed,
                                   "the collision check follows deformed geometry both away from and beyond the old wall")
    }

    private static func boxWithMiddleSeam() -> ImportedRigidContact {
        let corners: [SIMD2<Float>] = [[-1, -1], [1, -1], [1, 1], [-1, 1]]
        let positions = [-1.0 as Float, 0, 1].flatMap { z in corners.map { SIMD3($0.x, $0.y, z) } }
        var indices: [UInt32] = [0, 2, 1, 0, 3, 2, 8, 9, 10, 8, 10, 11]
        for layer in 0..<2 {
            for corner in 0..<4 {
                let first = UInt32(4 * layer + corner)
                let next = UInt32(4 * layer + (corner + 1) % 4)
                indices += [first, next, next + 4, first, next + 4, first + 4]
            }
        }
        return ImportedRigidContact(meshes: [PhotoMesh(positions: positions, indices: indices)])
    }

    private static func verify(_ scene: SceneState, id: UUID, sha: String, triangles: Int) throws {
        guard case .imported(let model)? = scene.workspaceObject(id)?.kind,
              model.sceneResource?.sha256 == sha, model.rigidContact != nil else {
            throw OffscreenCheck(step: "import exact indexed originals")
        }
        let geometry = model.photoParts()
        let count = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(!geometry.isIncomplete && count == triangles, "preserve original triangle count")
    }
}
