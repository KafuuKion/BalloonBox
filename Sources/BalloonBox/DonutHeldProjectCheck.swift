import CryptoKit
import Foundation

/// The writer and reader run in separate processes. The reference file is used only for comparison.
@MainActor
enum DonutHeldProjectCheck {
    enum Order: String {
        case frontFirst = "front-first"
        case obliqueFirst = "oblique-first"

        var firstPad: Int { self == .frontFirst ? 0 : 1 }
    }

    private struct Waypoint: Decodable {
        let centers: [SIMD3<Float>]
        let travelSteps: Int
        let holdSteps: Int
        let expectedHeldPads: [Int]?
    }

    private static func route(_ url: URL, order: Order) throws -> (approach: [Waypoint], withdrawal: Waypoint) {
        let path = try JSONDecoder().decode([Waypoint].self, from: Data(contentsOf: url))
        let first = order == .frontFirst ? 4 : 8
        try OffscreenCheck.require(path.count == 12 && path[first].expectedHeldPads == [order.firstPad]
            && path[first + 1].expectedHeldPads == [0, 1] && path[first + 1].holdSteps == 160
            && path[first + 2].expectedHeldPads == [1 - order.firstPad]
            && path[first + 2].centers.count == 2, "use the submitted two-order held-pad route")
        return (Array(path.prefix(4)) + Array(path[first..<(first + 2)]), path[first + 2])
    }

    private struct Pose: Codable, Equatable {
        let id: UUID
        let position: SIMD3<Float>
        let rotation: SIMD3<Float>
        let fixed: Bool
    }

    private struct State: Codable, Equatable {
        let poses: [Pose]
        let meshDigest: String
        let vertexCount: Int
        let localDisplacements: [Double]
        let sharedVertices: Int
        let correctedVertices: Int
    }

    private struct Reference: Codable {
        let writerPID: Int32
        let held: State
        let firstStep: State
        let afterWithdrawal: State
    }

    private static let origin = SIMD3<Float>(0, 1.15, 0)
    private static let step: Float = 1 / 120

    private static func sample(_ scene: SceneState, _ id: UUID, _ tools: [UUID]) throws -> State {
        let solver = try OffscreenCheck.value(
            scene.doublePressPrototype(for: id), "reopen the two physical press channels")
        let surface = try OffscreenCheck.value(
            scene.importedMembraneSurfaces[id], "read the actual published held membrane")
        try OffscreenCheck.require(surface == solver.surface, "publish the solver geometry to the scene")
        let press = try tools.map {
            try OffscreenCheck.value(solver.presses[$0], "read loaded press by stable project ID")
        }
        let poses = try ([id] + tools).map { objectID in
            let o = try OffscreenCheck.value(scene.workspaceObject(objectID), "read a restored fixed object")
            return Pose(id: o.id, position: o.position, rotation: o.rotationDegrees, fixed: o.fixed)
        }
        var bytes = Data()
        for edit in surface.edits.sorted(by: { $0.index < $1.index }) {
            withUnsafeBytes(of: UInt32(edit.index).littleEndian) { bytes.append(contentsOf: $0) }
            bytes.append(edit.normal == nil ? 0 : 1)
            for vector in [edit.position, edit.normal].compactMap({ $0 }) {
                for axis in 0..<3 {
                    withUnsafeBytes(of: vector[axis].bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
                }
            }
        }
        guard case .imported(let model)? = scene.workspaceObject(id)?.kind, let mesh = model.localMembraneMesh else {
            throw OffscreenCheck(step: "verify the original aperture geometry")
        }
        let bore = DonutObliqueBoreAudit(
            apertureBounds: [[-0.0067214587, 0.005281045], [0.0067214578, 0.018723962]], mesh: mesh)
        let rays = bore.measure(surface)
        try OffscreenCheck.require(
            bore.preservesProjectedAperture(surface) && rays.apertureRayIntersections == 0
                && rays.shellControlRayIntersections > 0 && poses.allSatisfy(\.fixed),
            "preserve the original bore and fixed roles")
        return State(
            poses: poses, meshDigest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
            vertexCount: surface.edits.count, localDisplacements: press.map { $0.checkpoint.displacement },
            sharedVertices: solver.sharedOpenSupportVertexCount,
            correctedVertices: solver.finiteCorrectedVertexIDs.count)
    }

    private static func drag(_ scene: SceneState, _ ids: [UUID], to targets: [SIMD3<Float>], frames: Int, hold: Int)
        throws
    {
        try OffscreenCheck.require(
            frames > 0 && hold >= 0 && ids.count == targets.count
                && targets.allSatisfy { target in target.indices.allSatisfy { target[$0].isFinite } },
            "read a valid fixed-pad trajectory")
        let starts = try ids.map { try OffscreenCheck.value(scene.workspaceObject($0)?.position, "read live pad pose") }
        for i in 1...frames {
            for (j, id) in ids.enumerated() {
                let target = origin + targets[j]
                scene.setPosition(
                    i == frames ? target : starts[j] + Float(i) / Float(frames) * (target - starts[j]), for: id)
            }
            scene.advance(by: step)
        }
        for _ in 0..<hold { scene.advance(by: step) }
    }

    private static func withdraw(_ scene: SceneState, _ id: UUID, _ tools: [UUID], order: Order,
                                 along waypoint: Waypoint) throws -> State {
        let removed = order.firstPad
        let retained = 1 - removed
        try drag(scene, [tools[removed]], to: [waypoint.centers[removed]],
                 frames: waypoint.travelSteps, hold: waypoint.holdSteps)
        let state = try sample(scene, id, tools)
        try OffscreenCheck.require(
            state.localDisplacements[removed] == 0 && state.localDisplacements[retained] > 0
                && scene.doublePressPrototype(for: id)?.finiteFaceContacts[tools[retained]] != nil,
            "remove one pad and retain actual finite support at the other")
        return state
    }

    static func write(donut: URL, pad: URL, trajectory: URL, order: Order, output: URL) async throws {
        let plan = try route(trajectory, order: order)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        scene.isPaused = true
        let id = try await scene.importModel(from: donut, asBalloon: true)
        let front = try await scene.importModel(from: pad)
        let oblique = try await scene.importModel(from: pad)
        let tools = [front, oblique]
        scene.setPosition(origin, for: id)
        scene.setRotation([0, 100, 0], for: oblique)
        scene.setPosition(origin + [0.020820449, 0.012002504, 0.013499192], for: front)
        scene.setPosition(origin + [0.031039586, 0.013702505, -0.003791022], for: oblique)
        scene.setImportedMembrane(true, for: id)
        try OffscreenCheck.require(
            scene.enableDoublePressPrototype(for: id, tools: tools, jointOpenSupport: true),
            "enable joint open membrane")
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused, "resume from the submitted clear scene")
        for stage in plan.approach {
            try drag(scene, tools, to: stage.centers, frames: stage.travelSteps, hold: stage.holdSteps)
        }
        let held = try sample(scene, id, tools)
        try OffscreenCheck.require(
            held.sharedVertices > 0 && held.correctedVertices > 0
                && scene.doublePressPrototype(for: id)?.finiteFaceContacts.count == 2,
            "save during verified bilateral contact")
        scene.advance(by: step / 2)
        let document = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(document.version == 9 && document.checkpoint?.remainder == step / 2,
                                   "save the V9 project and partial physics step")
        try document.write(to: output.appendingPathComponent("held.balloonbox.json"))
        scene.advance(by: step / 2)
        let first = try sample(scene, id, tools)
        let released = try withdraw(scene, id, tools, order: order, along: plan.withdrawal)
        let ref = Reference(
            writerPID: ProcessInfo.processInfo.processIdentifier, held: held, firstStep: first,
            afterWithdrawal: released)
        try JSONEncoder().encode(ref).write(to: output.appendingPathComponent("control.json"), options: .atomic)
    }

    static func read(project: URL, reference: URL, trajectory: URL, order: Order, output: URL) async throws {
        let plan = try route(trajectory, order: order)
        let scene = SceneState()
        let document = try SceneDocument.read(from: project)
        try await scene.open(document)
        let id = try OffscreenCheck.value(
            document.objects.first { $0.kind == .usdBalloon }?.id, "read saved balloon ID")
        let tools = document.objects.filter { $0.kind == .usdProp }.sorted {
            $0.rotationDegrees.y < $1.rotationDegrees.y
        }.map(\.id)
        let ref = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: reference))
        try OffscreenCheck.require(
            document.version == 9 && ref.writerPID != ProcessInfo.processInfo.processIdentifier
                && tools.count == 2 && scene.isPaused
                && scene.placementPenetrationIDs.isEmpty && scene.physicsResumeBlockers.isEmpty,
            "independent paused reopening at original held poses with both resources")
        let reopenedDocument = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(
            reopenedDocument.checkpoint == document.checkpoint && reopenedDocument.objects == document.objects,
            "restore the complete project physics checkpoint and fixed objects")
        let held = try sample(scene, id, tools)
        try OffscreenCheck.require(held == ref.held, "reload identical mesh, corrections, poses and press states")
        scene.isPaused = false
        try OffscreenCheck.require(
            !scene.isPaused && document.checkpoint?.remainder == step / 2, "explicit continue from held half step")
        scene.advance(by: step / 2)
        let first = try sample(scene, id, tools)
        let advancedDocument = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(advancedDocument.checkpoint?.remainder == 0, "consume the saved half step")
        try OffscreenCheck.require(first == ref.firstStep, "continue to identical first physical step")
        let released = try withdraw(scene, id, tools, order: order, along: plan.withdrawal)
        let retainedPose = held.poses[2 - order.firstPad]
        try OffscreenCheck.require(
            released == ref.afterWithdrawal && released.poses[2 - order.firstPad] == retainedPose,
            "retain the fixed supporting pad through single withdrawal")
        let report: [String: Any] = [
            "version": document.version, "order": order.rawValue, "writerPID": ref.writerPID,
            "readerPID": ProcessInfo.processInfo.processIdentifier, "heldVertices": held.vertexCount,
            "shared": held.sharedVertices,
            "finiteCorrected": held.correctedVertices, "reloadedMeshSHA256": held.meshDigest,
            "nextMeshSHA256": first.meshDigest,
            "afterReleaseSHA256": released.meshDigest, "remainingDisplacementMetres": released.localDisplacements,
            "remainingEditedVertices": released.vertexCount, "matchesUninterrupted": true, "boreClear": true,
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(
            to: output, options: .atomic)
    }
}
