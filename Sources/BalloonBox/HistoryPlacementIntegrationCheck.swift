import Foundation

/// Compiled against both the project action history and placement gate in the integration replay.
@MainActor
enum HistoryPlacementIntegrationCheck {
    private struct Observation: Encodable {
        let navigation: String
        let row: Int
        let paused: Bool
        let navigationMilliseconds: Double
        let highlightedIDs: [String]
        let rodCentre: SIMD3<Float>
        let fractionalStepSeconds: Float
    }

    private struct Receipt: Encodable {
        let donutSHA256: String?
        let rodSHA256: String?
        let donutID: UUID
        let rodID: UUID
        let observations: [Observation]
    }

    static func run(donut: URL, rod: URL, output: URL) async throws {
        let scene = SceneState()
        let photo = PhotoBackground()
        let panels = WorkspacePanelActions()
        let witness = try OffscreenCheck.value(scene.selection, "choose the builtin balloon as a physics witness")
        scene.setPosition([3, 2, 0], for: witness)
        scene.setFixed(false, for: witness)
        let ringID = try await scene.importModel(from: donut, asBalloon: true)
        let toolID = try await scene.importModel(from: rod)
        // Donut-local coordinates in metres. These samples use the original inner and outer walls.
        let origin = SIMD3<Float>(0, 1, 0)
        let chamber = origin + [0.0175, 0.012002504, 0]
        let crossesWalls = origin + [0.0175, 0.012002504, 0.0105]
        let throughHole = origin + [0, 0.012002504, 0]
        scene.setPosition(origin, for: ringID)
        scene.setRotation([-90, 0, 0], for: toolID)
        scene.setPosition(chamber, for: toolID)
        scene.advance(by: 1 / 96)
        scene.installActionHistory(photography: photo, panels: panels)
        let history = try OffscreenCheck.value(scene.sceneHistory, "install the production history controller")
        history.setLimit(8)

        func project() throws -> SceneDocument {
            try scene.makeProjectDocument(photography: photo, panelLayout: panels.layout)
        }

        let baseline = try project()
        let ringSource = try OffscreenCheck.value(baseline.objects.first { $0.id == ringID }?.resource, "identify Donut")
        let rodSource = try OffscreenCheck.value(baseline.objects.first { $0.id == toolID }?.resource, "identify rod")
        try OffscreenCheck.require(ringSource.sha256 == "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5" &&
                                   rodSource.sha256 == "0d5c7c641fa91fa55f2597322295ed1089f19ed7a8afd014b8ea58bda6fb3e28" &&
                                   !scene.isPaused && (baseline.checkpoint?.remainder ?? 0) > 0,
                                   "begin with original assets, a falling body and a partly accumulated physics step")
        history.perform("移动到环壁") { scene.setPosition(crossesWalls, for: toolID) }
        let crossed = try project()
        try OffscreenCheck.require(!scene.isPaused, "record a crossing placed while simulation is running")
        history.perform("将杆移入气室") { scene.setPosition(chamber, for: toolID) }
        let inside = try project()
        history.perform("移至中央孔") {
            scene.setRotation(.zero, for: toolID)
            scene.setPosition(throughHole, for: toolID)
        }
        let bore = try project()
        try OffscreenCheck.require(history.cursor == 3, "three user actions in history")

        var observations: [Observation] = []
        var started: UInt64 = 0
        func inspect(_ operation: String, row: Int, expected: SceneDocument, blocked: Bool) throws {
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            let current = try project()
            let object = try OffscreenCheck.value(scene.workspaceObject(toolID), "recover rod at recorded pose")
            let checkpoint = try OffscreenCheck.value(current.checkpoint, "read restored fractional time")
            let highlighted: Set<UUID> = blocked ? [ringID, toolID] : []
            try OffscreenCheck.require(history.cursor == row && scene.isPaused == blocked &&
                                       scene.placementPenetrationIDs == highlighted &&
                                       current.objects == expected.objects && current.selectedID == expected.selectedID &&
                                       current.camera == expected.camera && current.checkpoint == expected.checkpoint,
                                       "restore snapshot at \(operation) with expected pause, highlight, pose and clock")
            observations.append(Observation(navigation: operation, row: row, paused: scene.isPaused,
                                            navigationMilliseconds: elapsed,
                                            highlightedIDs: scene.placementPenetrationIDs.map(\.uuidString).sorted(),
                                            rodCentre: object.position, fractionalStepSeconds: checkpoint.remainder))
            if blocked {
                scene.isPaused = false
                scene.advance(by: 1 / 30)
                let held = try project()
                try OffscreenCheck.require(scene.isPaused && held == current,
                                           "reject resume while the historic wall crossing is present, without moving the witness")
            }
        }

        started = DispatchTime.now().uptimeNanoseconds
        try await history.jump(to: 1)
        try inspect("jump from bore to wall crossing", row: 1, expected: crossed, blocked: true)
        started = DispatchTime.now().uptimeNanoseconds
        try await history.undo()
        try inspect("undo to original gas chamber", row: 0, expected: baseline, blocked: false)
        started = DispatchTime.now().uptimeNanoseconds
        try await history.redo()
        try inspect("redo to wall crossing", row: 1, expected: crossed, blocked: true)
        started = DispatchTime.now().uptimeNanoseconds
        try await history.jump(to: 3)
        try inspect("jump forward to central bore", row: 3, expected: bore, blocked: false)
        started = DispatchTime.now().uptimeNanoseconds
        try await history.undo()
        try inspect("undo into gas chamber", row: 2, expected: inside, blocked: false)
        started = DispatchTime.now().uptimeNanoseconds
        try await history.undo()
        try inspect("undo into wall crossing", row: 1, expected: crossed, blocked: true)
        let restoredClock = scene.simulationClockRevision
        try OffscreenCheck.require(!history.isBusy, "the blocked history row remains freely editable")
        history.perform("手动将杆移出环壁") { scene.setPosition(chamber, for: toolID) }
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty && !history.canRedo &&
                                   scene.simulationClockRevision != restoredClock,
                                   "editing the blocked pose allows manual resume and starts a history branch")
        let witnessBefore = try OffscreenCheck.value(scene.workspaceObject(witness), "read the frozen falling body")
        scene.advance(by: 1 / 120)
        let witnessAfter = try OffscreenCheck.value(scene.workspaceObject(witness), "read the resumed falling body")
        try OffscreenCheck.require(witnessAfter.position.y < witnessBefore.position.y,
                                   "repaired placement permits an actual simulation step")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let receipt = Receipt(donutSHA256: ringSource.sha256, rodSHA256: rodSource.sha256,
                              donutID: ringID, rodID: toolID, observations: observations)
        try encoder.encode(receipt).write(to: output.appendingPathComponent("history-placement-integration.json"), options: .atomic)
        print("History and placement integration passed: undo, redo, jumps, repair and physical continuation")
    }
}
