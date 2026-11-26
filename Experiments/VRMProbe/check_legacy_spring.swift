import Foundation
import simd

@main
enum CheckLegacySpring {
    typealias Simulation = VRMSpringBone.Simulation

    @MainActor
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else {
            throw Failure(message: "Usage: check_legacy_spring <fixture-directory>")
        }
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
        func url(_ name: String) -> URL { fixtures.appendingPathComponent("\(name).vrm") }
        func rig(_ name: String) throws -> (VRMDocument, VRMSpringBone.Rig) {
            let file = try Data(contentsOf: url(name))
            let document = try VRMDocument(data: file)
            return (document, try VRMSpringBone.Rig(file: file, document: document))
        }
        let (document, contact) = try rig("legacy-contact")
        let (_, control) = try rig("legacy-control")
        try require(document.version == .legacy && contact.segmentCount == 5 && contact.hasColliderReferences,
                    "legacy branch, two terminal leaves and standalone accessory")
        try require(control.segmentCount == 5 && !control.hasColliderReferences, "matching unbound control")
        let (_, modern) = try rig("spring-world")
        try require(modern.segmentCount == 2 && !modern.hasColliderReferences, "modern terminal marker remains static")

        var placement = simd_float4x4(simd_quatf(ix: 0, iy: 1, iz: 0, r: 0))
        placement.columns.3 = [0.1, 0.2, -0.3, 1]
        let authored = contact.authoredPose(worldFromModel: placement)
        var withContact = Simulation(rig: contact)
        var withoutContact = Simulation(rig: control)
        _ = try withContact.update(pose: authored, elapsed: Simulation.step, isPaused: false)
        let controlPose = try withoutContact.update(pose: authored, elapsed: Simulation.step, isPaused: false)
        let actual = withContact.checkpoint.chains.compactMap { $0?.tails }
        let unbound = withoutContact.checkpoint.chains.compactMap { $0?.tails }
        try require(actual.map(\.count) == [4, 1], "one state per root with four branch heads and one accessory head")
        let head = authored[try checked(document.humanoid["head"])]
        let sphere = point(try checked(head), [1.22, 1.35, 0.17])
        let center = try checked(authored[0])
        let gap = simd_distance(point(center, actual[0][0].current), sphere) - 0.125
        let controlGap = simd_distance(point(center, unbound[0][0].current), sphere) - 0.125
        try require(abs(gap) < 0.00001 && controlGap < -0.05, "Z-converted sphere and authored radii affect only linked hair")
        try require(actual[1] == unbound[1], "unlinked accessory is unchanged by the collision group")
        let accessory = try checked(authored.last ?? nil)
        let origin = point(accessory, .zero)
        let leafTail = unbound[1][0]
        try require(abs(simd_distance(leafTail.previous, origin) - 0.07) < 0.00001 && leafTail.current.z > leafTail.previous.z,
                    "rotated accessory leaf has a 7 cm tail and takes positive world-Z gravity")
        let expectedAxis = simd_normalize(origin - point(try checked(head), .zero))
        try require(simd_distance(leafTail.previous, origin + 0.07 * expectedAxis) < 0.00001,
                    "rotated leaf follows the parent-to-leaf rest axis")
        let branch = document.nodes.count - 2
        try require(try checked(authored[branch]).columns.0 != checked(controlPose[branch]).columns.0,
                    "the second branch is solved")
        let (_, descendantCenter) = try rig("legacy-descendant-center")
        var descendant = Simulation(rig: descendantCenter)
        _ = try descendant.update(pose: authored, elapsed: Simulation.step, isPaused: false)
        let descendantTail = try checked(descendant.checkpoint.chains.compactMap { $0 }.first?.tails.first)
        try require(simd_length(descendantTail.previous) < 0.00001,
                    "a descendant center stores the previous tail in its authored frame")

        let stage = VRMPhotoStage()
        try await stage.load(from: url("legacy-control"), rightEdge: 0)
        let beforeStep = try vertices(stage)
        stage.advance(by: Simulation.step)
        let active = try vertices(stage)
        try require(stage.springStepCount == 1 && active != beforeStep, "real import advances the shared skinned geometry")
        stage.setPaused(true)
        stage.advance(by: 40)
        let pausedVertices = try vertices(stage)
        try require(stage.springStepCount == 1 && pausedVertices == active, "pause retains displayed vertices and step")
        let history = stage.historyState()
        stage.setPosition(4, axis: 0)
        let edited = stage.historyState()
        let moved = try checked(stage.subject).position
        stage.applyHistory(history)
        let undoneVertices = try vertices(stage)
        try require(stage.springStepCount == 1 && undoneVertices == active && stage.subject?.position != moved,
                    "history restore recovers the authored placement and spring presentation")
        stage.applyHistory(edited)
        try require(stage.springStepCount == 1 && stage.subject?.position == moved, "redo restores the paused edit")
        let saved = try checked(stage.makeDocumentAvatar(includingCheckpoint: true))
        let encoded = try JSONEncoder().encode(saved)
        let record = try JSONDecoder().decode(SceneDocument.Avatar.self, from: encoded)
        let restored = try await VRMPhotoStage.prepareDocumentAvatar(record, paused: true)
        let reopened = VRMPhotoStage()
        reopened.applyDocumentAvatar(restored, paused: true)
        let reopenedVertices = try vertices(reopened)
        let savedVertices = try vertices(stage)
        try require(reopened.springStepCount == 1 && reopenedVertices == savedVertices, "serialized checkpoint reopens exactly")
        let fallback = VRMPhotoStage()
        try await fallback.load(from: url("legacy-invalid"), rightEdge: 0)
        try require(fallback.springStepCount == nil && fallback.subject?.avatar.springNotice != nil,
                    "bad group falls back to the authored model")
        try await fallback.load(from: url("legacy-absent"), rightEdge: 0)
        try require(fallback.springStepCount == nil && fallback.subject?.avatar.springNotice == nil,
                    "absent metadata remains silent")
        print("Legacy branch and accessory: 5 segments; sphere gap \(gap) m, unbound \(controlGap) m; pause/history/reopen and 1.0 control passed")
    }

    @MainActor
    private static func vertices(_ stage: VRMPhotoStage) throws -> [SIMD3<Float>] {
        try checked(stage.subject).photoObjects().flatMap { $0.mesh.positions }
    }

    private static func point(_ matrix: simd_float4x4, _ v: SIMD3<Float>) -> SIMD3<Float> {
        let p = matrix * SIMD4(v.x, v.y, v.z, 1)
        return [p.x, p.y, p.z]
    }

    private static func checked<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure(message: "Missing expected fixture or scene data") }
        return value
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw Failure(message: message) }
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}

// Standalone declarations for unrelated workspace and preview records that the avatar check never reads.
enum WorkspacePanelActions {
    struct Layout: Codable, Equatable, Sendable {
        var isValid: Bool { fatalError("The spring check does not open workspace panel records") }
    }
}
enum PhotoPreviewQuality: String, Codable, Sendable { case standard }
enum PhotoMembraneMaterial: String, Codable, Sendable { case clear, roundPink }
struct SceneObject {
    let position: SIMD3<Float>
    let orientation: simd_quatf
}
