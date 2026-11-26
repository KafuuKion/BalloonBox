import Foundation

@MainActor
enum PropCheckpointCheck {
    private static let step: Float = 1 / 120
    private static let resumeDelta: Float = step / 2

    private struct Motion: Codable, Equatable {
        let fixed: Bool
        let position: SIMD3<Float>
        let rotationDegrees: SIMD3<Float>
        let velocity: SIMD3<Float>
        let angularVelocity: SIMD3<Float>

        init(_ object: SceneObject) {
            fixed = object.fixed
            position = object.position
            rotationDegrees = object.rotationDegrees
            velocity = object.velocity
            angularVelocity = object.angularVelocity
        }
    }

    private struct Receipt: Encodable {
        let rodID: UUID
        let sourceSHA256: String
        let version: Int
        let checkpointRemainderSeconds: Float
        let resumeDeltaSeconds: Float
        let saved: Motion
        let next: Motion
        let rejectedVersions: [Int]
        let historyActions: [String]
    }

    static func run(rodURL: URL, output: URL) async throws {
        let files = FileManager.default
        let fixtureFolder = output.appendingPathComponent("prop-checkpoint-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: fixtureFolder, withIntermediateDirectories: true)
        let importedURL = fixtureFolder.appendingPathComponent(rodURL.lastPathComponent)
        try files.copyItem(at: rodURL, to: importedURL)

        let scene = SceneState()
        let photography = PhotoBackground()
        scene.isPaused = true
        let rodID = try await scene.importModel(from: importedURL)
        scene.setPosition([2, 1.5, -1], for: rodID)
        scene.setRotation([8, 22, 33], for: rodID)
        let fixedProject = try scene.makeProjectDocument(photography: photography)
        let rod = try OffscreenCheck.value(fixedProject.objects.first { $0.id == rodID }, "saved USDZ rod")
        let fingerprint = try OffscreenCheck.value(rod.resource?.sha256, "rod source fingerprint")
        try OffscreenCheck.require(rod.fixed && scene.workspaceObject(rodID)?.supportsFixing == true &&
                                   fixedProject.version == 2, "the imported rod starts fixed and uses the existing project format")

        let movingRod = SceneDocument.Object(id: rod.id, kind: rod.kind, name: rod.name, position: rod.position,
                                             rotationDegrees: rod.rotationDegrees, size: rod.size, fixed: false,
                                             isPhotographySet: rod.isPhotographySet, resource: rod.resource)
        let movingObjects = fixedProject.objects.map { $0.id == rodID ? movingRod : $0 }
        let motion = SceneDocument.Checkpoint.Body(objectID: rodID, velocity: [0.32, -0.21, 0.12],
                                                   angularVelocity: [0.7, 1.9, -0.8])
        let phase = step * 0.75
        let start = SceneDocument(objects: movingObjects, selectedID: rodID, isPaused: true, camera: fixedProject.camera,
                                  checkpoint: .init(remainder: phase, bodies: [motion], membranes: [], platforms: [],
                                                    photoConfiguration: nil, panelLayout: nil))
        try await scene.open(start)
        scene.isPaused = false
        let active = try scene.makeProjectDocument(photography: photography)
        let saved = try capture(scene, rodID)
        try OffscreenCheck.require(!scene.isPaused && active.version == 7 && active.checkpoint?.bodies == [motion] &&
                                   active.checkpoint?.remainder == phase && saved.velocity == motion.velocity &&
                                   saved.angularVelocity == motion.angularVelocity, "save the released rod with both nonzero velocities and the solver phase")

        let projectURL = fixtureFolder.appendingPathComponent("released.balloonbox.json")
        try active.write(to: projectURL)
        let onDisk = try SceneDocument.read(from: projectURL)
        try OffscreenCheck.require(onDisk == active, "V7 project reads back exactly")

        let reopened = SceneState()
        try await reopened.open(onDisk)
        let reopenedState = try capture(reopened, rodID)
        try OffscreenCheck.require(reopened.isPaused && reopenedState == saved && reopened.selection == rodID,
                                   "reopen paused with the same released rod, pose, velocities and selection")

        scene.advance(by: resumeDelta)
        let next = try capture(scene, rodID)
        try OffscreenCheck.require(next.position != saved.position && next.rotationDegrees != saved.rotationDegrees,
                                   "a half-step of elapsed time crosses the saved phase boundary and moves and rotates the rod")
        try resume(reopened, rodID: rodID, expecting: next)

        try Data("replacement without the bookmarked rod".utf8).write(to: importedURL, options: .atomic)
        let missing = SceneState()
        try await missing.open(onDisk)
        missing.isPaused = false
        try OffscreenCheck.require(missing.isPaused && missing.workspaceObject(rodID) == nil &&
                                   missing.physicsResumeBlockers.map(\.id) == [rodID],
                                   "an unavailable dynamic source blocks continuation and retains the original rod row")

        let missingURL = fixtureFolder.appendingPathComponent("missing.balloonbox.json")
        try missing.makeProjectDocument(photography: photography).write(to: missingURL)
        let resaved = try SceneDocument.read(from: missingURL)
        try OffscreenCheck.require(resaved.version == 7 && resaved.objects == onDisk.objects &&
                                   resaved.selectedID == rodID && resaved.checkpoint?.bodies == [motion] &&
                                   resaved.checkpoint?.remainder == phase,
                                   "saving while missing preserves the source, pose, velocities, selection and phase")
        let relinked = SceneState()
        try await relinked.open(resaved)
        try await relinked.relinkResource(id: rodID, to: rodURL)
        let relinkedState = try capture(relinked, rodID)
        try OffscreenCheck.require(relinked.isPaused && relinked.physicsResumeBlockers.isEmpty &&
                                   relinked.selection == rodID && relinkedState == saved,
                                   "relink the exact source and restore both velocities with the original pose")
        try resume(relinked, rodID: rodID, expecting: next)

        let historyActions = try checkHistory(scene, rodID: rodID, name: rod.name)
        let rejectedVersions = try checkLegacyHeaders(objects: movingObjects, selectedID: rodID, camera: fixedProject.camera)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let receipt = Receipt(rodID: rodID, sourceSHA256: fingerprint, version: onDisk.version,
                              checkpointRemainderSeconds: phase, resumeDeltaSeconds: resumeDelta,
                              saved: saved, next: next, rejectedVersions: rejectedVersions, historyActions: historyActions)
        try encoder.encode(receipt).write(to: output.appendingPathComponent("prop-checkpoint.json"), options: .atomic)
        print("V7 prop checkpoint restored and resumed with both velocities; missing-source save, relink and action history passed.")
    }

    private static func capture(_ scene: SceneState, _ rodID: UUID) throws -> Motion {
        Motion(try OffscreenCheck.value(scene.workspaceObject(rodID), "live imported rod"))
    }

    private static func resume(_ scene: SceneState, rodID: UUID, expecting expected: Motion) throws {
        scene.isPaused = false
        scene.advance(by: resumeDelta)
        let actual = try capture(scene, rodID)
        try OffscreenCheck.require(!scene.isPaused && actual == expected,
                                   "the next fixed step matches uninterrupted translation and rotation exactly")
    }

    private static func checkHistory(_ scene: SceneState, rodID: UUID, name: String) throws -> [String] {
        scene.isPaused = true
        let photography = PhotoBackground()
        let panels = WorkspacePanelActions()
        scene.installActionHistory(photography: photography, panels: panels)
        let history = try OffscreenCheck.value(scene.sceneHistory, "workspace action history")
        history.setLimit(4)
        let moving = try capture(scene, rodID)

        scene.edit("固定\(name)") { scene.setFixed(true, for: rodID) }
        let fixed = try capture(scene, rodID)
        try OffscreenCheck.require(fixed.fixed && fixed.position == moving.position &&
                                   fixed.rotationDegrees == moving.rotationDegrees &&
                                   fixed.velocity == .zero && fixed.angularVelocity == .zero,
                                   "fixing retains the current pose and stops both kinds of motion")
        try history.undoNow()
        let afterUndo = try capture(scene, rodID)
        try OffscreenCheck.require(history.rows.count == 1 && history.cursor == 0 && afterUndo == moving,
                                   "one Undo restores the released rod and both saved velocities")
        try history.redoNow()
        let afterRedo = try capture(scene, rodID)
        try OffscreenCheck.require(history.cursor == 1 && afterRedo == fixed,
                                   "one Redo fixes the rod again at the same pose")

        scene.edit("解除\(name)固定") { scene.setFixed(false, for: rodID) }
        let released = try capture(scene, rodID)
        try history.undoNow()
        let undoRelease = try capture(scene, rodID)
        try history.redoNow()
        let redoRelease = try capture(scene, rodID)
        try OffscreenCheck.require(!released.fixed && released.position == fixed.position &&
                                   released.rotationDegrees == fixed.rotationDegrees &&
                                   released.velocity == .zero && released.angularVelocity == .zero &&
                                   history.rows.count == 2 && history.cursor == 2 &&
                                   undoRelease == fixed && redoRelease == released,
                                   "releasing is one independent action and starts from rest")
        return history.rows.map(\.title)
    }

    private static func checkLegacyHeaders(objects: [SceneDocument.Object], selectedID: UUID,
                                           camera: SceneDocument.Camera) throws -> [Int] {
        // Omit the angular-velocity field so that only the explicit free prop requires V7.
        let layout = SceneDocument(objects: objects, selectedID: selectedID, isPaused: true, camera: camera)
        let json = try OffscreenCheck.value(JSONSerialization.jsonObject(with: JSONEncoder().encode(layout)) as? [String: Any],
                                           "released prop as a scene JSON object")
        var forged = json
        for version in 1...6 {
            forged["version"] = version
            do {
                _ = try JSONDecoder().decode(SceneDocument.self, from: JSONSerialization.data(withJSONObject: forged))
                throw OffscreenCheck(step: "reject a released prop in legacy format V\(version)")
            } catch SceneDocument.DocumentError.invalidContents {}
        }
        return Array(1...6)
    }
}
