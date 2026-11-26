import CryptoKit
import Foundation

@MainActor
enum DonutSealedResumeCheck {
    private struct Geometry: Codable, Equatable {
        let volume: Double
        let coordinateAndSummationBound: Double
        let movedMouthVertices: Int

        init(_ measurement: DonutOpposedVolumeAudit.Measurement) {
            volume = measurement.volume
            coordinateAndSummationBound = measurement.coordinateAndSummationBound
            movedMouthVertices = measurement.movedMouthVertices
        }
    }

    private struct Stage: Codable, Equatable {
        let name: String
        let air: ImportedLocalMembrane.AirState
        let perSideLocalDisplacementsMetres: [Double]
        let pressOnlyGeometry: Geometry
        let sealedGeometry: Geometry
    }

    private struct Resume: Decodable {
        let version: Int
        let savedRemainderSeconds: Float
        let nextRemainderSeconds: Float
        let exactReopenPoseGeometryGasAndCheckpoint: Bool
        let exactFirstPhysicalStep: Bool
        let exactHistoryRestore: Bool
    }

    private struct Receipt: Decodable {
        let donutSHA256: String
        let padSHA256: String
        let independentTriangleCount: Int
        let independentMouthCutVertexCount: Int
        let stages: [Stage]
        let resume: Resume
    }

    private struct Result: Encodable {
        let projectSHA256: String
        let signedReceiptSHA256: String
        let version: Int
        let originalResourcesAvailable: Bool
        let exactSavedObjectsAndCheckpoint: Bool
        let matchesSignedAirAndIndependentGeometry: Bool
        let savedRemainderSeconds: Float
        let nextRemainderSeconds: Float
        let stages: [Stage]
    }

    static func run(project: URL, receipt: URL, output: URL) async throws {
        let projectDigest = try digest(Data(contentsOf: project))
        let receiptBytes = try Data(contentsOf: receipt)
        let receiptDigest = digest(receiptBytes)
        let signed = try JSONDecoder().decode(Receipt.self, from: receiptBytes)
        let saved = try SceneDocument.read(from: project)
        let checkpoint = try OffscreenCheck.value(saved.checkpoint, "read the V8 physics checkpoint")
        let entry = try OffscreenCheck.value(checkpoint.importedDoublePresses?.first, "read the sealed double press checkpoint")
        let tools = entry.state.presses.map(\.toolID)
        let halfStep = DonutDoublePressCheck.fixedStep / 2
        try OffscreenCheck.require(
            saved.version == 8 && signed.resume.version == saved.version && !saved.isPaused &&
            signed.resume.exactReopenPoseGeometryGasAndCheckpoint && signed.resume.exactFirstPhysicalStep &&
            signed.resume.exactHistoryRestore && checkpoint.importedDoublePresses?.count == 1 &&
            entry.state.chamber != nil && tools.count == 2 && signed.resume.savedRemainderSeconds == halfStep &&
            checkpoint.remainder == halfStep && signed.resume.nextRemainderSeconds == 0,
            "read an active V8 sealed checkpoint with two pads and one saved half timestep"
        )
        let objects = Dictionary(uniqueKeysWithValues: saved.objects.map { ($0.id, $0) })
        try OffscreenCheck.require(objects[entry.objectID]?.resource?.sha256 == signed.donutSHA256 &&
                                   tools.allSatisfy { objects[$0]?.resource?.sha256 == signed.padSHA256 } &&
                                   ([entry.objectID] + tools).allSatisfy { objects[$0]?.fixed == true },
                                   "bind the fixed Donut and both fixed pads to the signed source fingerprints")

        let savedStageName = "both tools clear, saved during rebound before the next step"
        let nextStageName = "uninterrupted first rebound step"
        let signedSaved = try OffscreenCheck.value(signed.stages.first { $0.name == savedStageName }, savedStageName)
        let signedNext = try OffscreenCheck.value(signed.stages.first { $0.name == nextStageName }, nextStageName)

        let scene = SceneState()
        try await scene.open(saved)
        let reopened = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(scene.isPaused && scene.placementPenetrationIDs.isEmpty &&
                                   scene.unavailableResources.isEmpty && scene.physicsResumeBlockers.isEmpty,
                                   "reopen paused with the original resources and both poses clear")
        try OffscreenCheck.require(reopened.version == saved.version && reopened.objects == saved.objects &&
                                   reopened.checkpoint == checkpoint,
                                   "retain the same V8 objects, resource references, and physical checkpoint")
        let balloon = try OffscreenCheck.value(scene.workspaceObject(entry.objectID), "read the reopened Donut")
        guard case .imported(let model) = balloon.kind, let mesh = model.localMembraneMesh else {
            throw OffscreenCheck(step: "load the verified source mesh from the original bookmark")
        }
        let audit = try OffscreenCheck.value(DonutOpposedVolumeAudit(mesh: mesh), "independently build the Donut cavity")
        try OffscreenCheck.require(audit.triangleCount == signed.independentTriangleCount &&
                                   audit.cutVertexCount == signed.independentMouthCutVertexCount,
                                   "recover the signed closed-cavity topology")
        let reference = audit.measure([])

        func sample(_ expected: Stage) throws -> (Stage, ImportedMembraneSurface) {
            let prototype = try OffscreenCheck.value(scene.doublePressPrototype(for: entry.objectID), "read both presses")
            let air = try OffscreenCheck.value(scene.importedAirState(for: entry.objectID), "read shared sealed air")
            let surface = try OffscreenCheck.value(scene.importedMembraneSurfaces[entry.objectID], "read the deformed shared wall")
            let local = tools.map { prototype.presses[$0]?.surface }
            let pressOnly = audit.measure(local.compactMap { $0 })
            let sealed = audit.measure([surface])
            let measured = Stage(name: expected.name, air: air, perSideLocalDisplacementsMetres: local.map { $0?.amplitude ?? 0 },
                                 pressOnlyGeometry: Geometry(pressOnly), sealedGeometry: Geometry(sealed))
            try OffscreenCheck.require(!prototype.hasOverlappingEdits && !prototype.chamberStepRejected &&
                                       scene.placementPenetrationIDs.isEmpty && scene.unavailableResources.isEmpty &&
                                       scene.physicsResumeBlockers.isEmpty,
                                       "keep the sealed experiment clear and every original resource available")
            try OffscreenCheck.require(measured == expected && sealed.movedMouthVertices == 0 &&
                                       abs(air.pressOnlyVolume - pressOnly.volume) <=
                                       reference.coordinateAndSummationBound + pressOnly.coordinateAndSummationBound &&
                                       abs(air.volume - sealed.volume) <=
                                       reference.coordinateAndSummationBound + sealed.coordinateAndSummationBound,
                                       "match the signed air, local presses, and independently integrated cavity in \(expected.name)")
            return (measured, surface)
        }

        let (before, beforeSurface) = try sample(signedSaved)
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused, "resume explicitly from the reopened project")
        scene.advance(by: halfStep)
        let (next, nextSurface) = try sample(signedNext)
        let continued = try scene.makeDocument(includingCheckpoint: true)
        let nextCheckpoint = try OffscreenCheck.value(continued.checkpoint, "read the first advanced V8 checkpoint")
        try OffscreenCheck.require(continued.version == saved.version && continued.objects == saved.objects &&
                                   nextCheckpoint.remainder == signed.resume.nextRemainderSeconds &&
                                   next.air != before.air && next.air.chargeVolume == before.air.chargeVolume &&
                                   nextSurface != beforeSurface,
                                   "complete one fixed step with changing wall and air, conserved charge, and zero remainder")

        let result = Result(projectSHA256: projectDigest, signedReceiptSHA256: receiptDigest, version: continued.version,
                            originalResourcesAvailable: true, exactSavedObjectsAndCheckpoint: true,
                            matchesSignedAirAndIndependentGeometry: true, savedRemainderSeconds: checkpoint.remainder,
                            nextRemainderSeconds: nextCheckpoint.remainder, stages: [before, next])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(result).write(to: output.appendingPathComponent("donut-sealed-resume.json"), options: .atomic)
        print("V8 sealed Donut: saved rebound and first physical step match the prior signed result")
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
