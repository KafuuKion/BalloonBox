import Foundation

@MainActor
enum DonutSealedOpposedCheck {
    private struct Stage: Encodable {
        let name: String
        let air: ImportedLocalMembrane.AirState
        let perSideLocalDisplacementsMetres: [Double]
        let perSideGeometry: [DonutOpposedVolumeAudit.Measurement]
        let pressOnlyGeometry: DonutOpposedVolumeAudit.Measurement
        let sealedGeometry: DonutOpposedVolumeAudit.Measurement
    }

    private struct Resume: Encodable {
        let version: Int
        let savedRemainderSeconds: Float
        let nextRemainderSeconds: Float
        let exactReopenPoseGeometryGasAndCheckpoint: Bool
        let exactFirstPhysicalStep: Bool
        let exactHistoryRestore: Bool
    }

    private struct Report: Encodable {
        let donutSHA256: String
        let padSHA256: String
        let posesSHA256: String
        let independentTriangleCount: Int
        let independentMouthCutVertexCount: Int
        let stages: [Stage]
        let resume: Resume?
        let reopenedExistingVersion4: Bool?
    }

    static func run(donut: URL, pad: URL, positions: URL, output: URL, legacy: URL?) async throws {
        let replay = try await DonutDoublePressCheck.prepare(donut: donut, pad: pad, positions: positions)
        let (scene, balloon) = (replay.scene, replay.balloon)
        let tools = replay.pads.map(\.id)
        let step = DonutDoublePressCheck.fixedStep
        let audit = try OffscreenCheck.value(DonutOpposedVolumeAudit(mesh: replay.mesh),
                                             "rebuild the verified inner wall and numerical cap independently")
        let reference = audit.measure([])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var stages: [Stage] = []
        var resume: Resume?
        var legacyPassed: Bool?

        func writeReport() throws {
            let report = Report(donutSHA256: replay.donutDigest, padSHA256: replay.padDigest,
                                posesSHA256: replay.positionsDigest, independentTriangleCount: audit.triangleCount,
                                independentMouthCutVertexCount: audit.cutVertexCount, stages: stages,
                                resume: resume, reopenedExistingVersion4: legacyPassed)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: output.appendingPathComponent("donut-sealed-opposed.json"), options: .atomic)
        }

        @discardableResult
        func sample(_ name: String) throws -> Stage {
            let prototype = try OffscreenCheck.value(scene.doublePressPrototype(for: balloon), "read both fixed press states")
            let air = try OffscreenCheck.value(scene.importedAirState(for: balloon), "read the single shared sealed air state")
            let local = tools.map { prototype.presses[$0]?.surface }
            let localGeometry = audit.measure(local.compactMap { $0 })
            let sealedGeometry = audit.measure([scene.importedMembraneSurfaces[balloon]].compactMap { $0 })
            let sides = local.map { audit.measure([$0].compactMap { $0 }) }
            let stage = Stage(name: name, air: air,
                              perSideLocalDisplacementsMetres: local.map { $0?.amplitude ?? 0 },
                              perSideGeometry: sides, pressOnlyGeometry: localGeometry, sealedGeometry: sealedGeometry)
            stages.append(stage)
            try writeReport()
            try OffscreenCheck.require(!prototype.hasOverlappingEdits && !prototype.chamberStepRejected &&
                                       scene.workspaceObject(balloon)?.position == DonutDoublePressCheck.origin &&
                                       ([balloon] + tools).allSatisfy { scene.workspaceObject($0)?.fixed == true },
                                       "use disjoint press fields and fixed poses in \(name)")
            try OffscreenCheck.require(abs(air.pressOnlyVolume - localGeometry.volume) <=
                                        reference.coordinateAndSummationBound + localGeometry.coordinateAndSummationBound &&
                                       abs(air.volume - sealedGeometry.volume) <=
                                        reference.coordinateAndSummationBound + sealedGeometry.coordinateAndSummationBound &&
                                       sealedGeometry.movedMouthVertices == 0,
                                       "independently integrate the actual deformed cavity and untouched mouth in \(name)")
            return stage
        }

        scene.setImportedMembrane(true, for: balloon)
        try OffscreenCheck.require(scene.enableDoublePressPrototype(for: balloon, tools: tools), "enable both fixed pads at rest")
        replay.place([0, 1], at: 0)
        try OffscreenCheck.require(scene.setImportedAirChamberSealed(true, for: balloon), "seal the experiment at the clean original cavity")
        let rest = try sample("sealed rest, original clear approach")
        let charge = try OffscreenCheck.value(rest.air.chargeVolume, "record the shared gas charge")
        try OffscreenCheck.require(rest.air.volume == charge && rest.air.gaugePressure == 0 &&
                                   scene.importedMembraneSurfaces[balloon] == nil, "seal at equilibrium with the original mesh")
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty, "resume from both clean poses")

        try replay.move([0, 1], to: 1)
        replay.tick(132)
        let held = try sample("both pads held")
        let individualLosses = held.perSideGeometry.map { reference.volume - $0.volume }
        let integratedLoss = reference.volume - held.pressOnlyGeometry.volume
        let integrationBound = reference.coordinateAndSummationBound + held.pressOnlyGeometry.coordinateAndSummationBound +
            held.perSideGeometry.map(\.coordinateAndSummationBound).reduce(0, +)
        try OffscreenCheck.require(held.perSideLocalDisplacementsMetres.allSatisfy { $0 > 0 } &&
                                   individualLosses.allSatisfy { $0 > integrationBound } &&
                                   abs(individualLosses.reduce(0, +) - integratedLoss) <= integrationBound &&
                                   held.air.pressOnlyVolume < held.air.volume && held.air.volume < charge &&
                                   held.air.gaugePressure > 0,
                                   "combine both measured contractions and apply one expansion response")

        try replay.move([0], to: 2)
        replay.tick(132)
        let one = try sample("positive pad released, negative pad still held")
        try OffscreenCheck.require(one.perSideLocalDisplacementsMetres[0] == 0 && one.perSideLocalDisplacementsMetres[1] > 0 &&
                                   one.air.pressOnlyVolume > held.air.pressOnlyVolume && one.air.volume > held.air.volume &&
                                   one.air.gaugePressure > 0 && one.air.gaugePressure < held.air.gaugePressure,
                                   "restore the positive-side contribution while the negative pad keeps its load")

        // At the end of the second drag, the tools are clear and the physical wall is still relaxing.
        replay.place([1], at: 2)
        try OffscreenCheck.require(scene.revalidatePlacementAfterHistoryRestore().isEmpty && !scene.isPaused,
                                   "the saved withdrawing pose is genuinely clear")
        scene.advance(by: step / 2)
        let before = try sample("both tools clear, saved during rebound before the next step")
        let beforeGeometry = scene.importedMembraneSurfaces[balloon]
        let saved = try scene.makeDocument(includingCheckpoint: true)
        let history = scene.historyState()
        let savedRemainder = try OffscreenCheck.value(saved.checkpoint?.remainder, "store the half-completed timestep")
        let project = output.appendingPathComponent("sealed-opposed-rebound.balloonbox.json")
        try saved.write(to: project)
        let fromDisk = try SceneDocument.read(from: project)
        try OffscreenCheck.require(fromDisk == saved && saved.version == 8 && !saved.isPaused && beforeGeometry != nil &&
                                   savedRemainder == step / 2 && before.air.gaugePressure > 0,
                                   "save both press records, active sealed gas and a half step in the temporary project")

        scene.advance(by: step / 2)
        let uninterrupted = try sample("uninterrupted first rebound step")
        let uninterruptedGeometry = scene.importedMembraneSurfaces[balloon]
        let uninterruptedDocument = try scene.makeDocument(includingCheckpoint: true)
        let nextRemainder = try OffscreenCheck.value(uninterruptedDocument.checkpoint?.remainder, "complete one fixed timestep")
        try OffscreenCheck.require(uninterrupted.air != before.air && uninterruptedGeometry != beforeGeometry && nextRemainder == 0,
                                   "the comparison advances one real step with a changing wall and gas state")

        scene.setImportedMembrane(false, for: balloon)
        try OffscreenCheck.require(scene.doublePressPrototype(for: balloon) == nil,
                                   "switch away from the experiment before restoring history")
        scene.restoreHistory(history, camera: saved.camera.value)
        let historyIntersections = scene.revalidatePlacementAfterHistoryRestore()
        scene.finishHistoryRestore(history, requestedPause: saved.isPaused, placementBlocked: !historyIntersections.isEmpty)
        try OffscreenCheck.require(scene.placementPenetrationIDs.isEmpty &&
                                   scene.importedAirState(for: balloon) == before.air &&
                                   scene.importedMembraneSurfaces[balloon] == beforeGeometry,
                                   "restore the combined wall and gas before evaluating the shared placement gate")
        let restoredHistory = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(restoredHistory == saved,
                                   "restore the same objects, experimental state, and timestep in history")

        try await scene.open(fromDisk)
        let reopened = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(scene.isPaused && scene.placementPenetrationIDs.isEmpty && scene.physicsResumeBlockers.isEmpty,
                                   "open at the usual project pause with clear poses and all original resources")
        try OffscreenCheck.require(reopened.objects == saved.objects && reopened.checkpoint == saved.checkpoint,
                                   "restore the exact fixed poses and saved half timestep")
        try OffscreenCheck.require(scene.importedAirState(for: balloon) == before.air &&
                                   scene.importedMembraneSurfaces[balloon] == beforeGeometry,
                                   "restore the same shared gas state and deformed vertices before advancing")
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty,
                                   "continue explicitly from the reopened clear project")
        scene.advance(by: step / 2)
        let continued = try sample("first physical step after reopening")
        let continuedDocument = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(continuedDocument == uninterruptedDocument && continued.air == uninterrupted.air &&
                                   scene.importedMembraneSurfaces[balloon] == uninterruptedGeometry,
                                   "continue to the identical physical state without a restore jump")
        resume = Resume(version: saved.version, savedRemainderSeconds: savedRemainder, nextRemainderSeconds: nextRemainder,
                        exactReopenPoseGeometryGasAndCheckpoint: true, exactFirstPhysicalStep: true, exactHistoryRestore: true)
        try writeReport()

        replay.tick(240)
        let released = try sample("both pads released and settled")
        try OffscreenCheck.require(released.air == rest.air && scene.importedMembraneSurfaces[balloon] == nil &&
                                   stages.allSatisfy { $0.air.chargeVolume == charge },
                                   "recover original cavity and pressure while preserving the trapped gas charge")

        if let legacy {
            let version4 = try SceneDocument.read(from: legacy)
            let entry = try OffscreenCheck.value(version4.checkpoint?.importedMembranes?.first, "read the existing single-pad V4 project")
            try OffscreenCheck.require(version4.version == 4 && entry.state.chamber != nil,
                                       "use the actual earlier sealed project")
            try await scene.open(version4)
            let replayed = try scene.makeDocument(includingCheckpoint: true)
            try OffscreenCheck.require(replayed.version == 4 && replayed.checkpoint == version4.checkpoint &&
                                       scene.importedAirChamberIsSealed(for: entry.objectID) &&
                                       scene.importedMembraneSurfaces[entry.objectID]?.amplitude == entry.state.displacement,
                                       "reopen the earlier single-pad gas checkpoint and its held geometry")
            legacyPassed = true
        }
        try writeReport()
        print("Sealed opposed Donut: both volume contributions, separate releases and exact disk continuation passed")
    }
}
