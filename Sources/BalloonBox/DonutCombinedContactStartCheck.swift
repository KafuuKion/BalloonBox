import Foundation
import simd

@MainActor
enum DonutCombinedContactStartCheck {
    private static let donutSHA = "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5"
    private static let rodSHA = "0d5c7c641fa91fa55f2597322295ed1089f19ed7a8afd014b8ea58bda6fb3e28"
    private static let initialCentre = SIMD3<Float>(-4.404081e-10, 0.012002504, -0.018)
    private static let approach = SIMD3<Double>(0, 0, 0.036)
    private static let axis = SIMD3<Double>(0, 1, 0)
    private static let turn = -Double.pi / 2
    private static let retreat = SIMD3<Double>(0, 0, -0.00015)
    private static let retreatTurn = Double.pi / 360

    private struct Report: Encodable {
        let donutSHA256: String
        let rodSHA256: String
        let donutTriangles: Int
        let rodTriangles: Int
        let boundaryFractionOnOriginalApproach: Double
        let exactCentreMetres: SIMD3<Double>
        let exactYawDegrees: Double
        let exactRetreatClears: Bool
        let exactInwardBlockFraction: Double
        let exactRecontactAfterOpening: Double
        let storedCentreMetres: SIMD3<Float>
        let storedYawDegrees: Float
        let initialStoredContactDepthMetres: Double
        let retreatCommandMetres: SIMD3<Double>
        let retreatCommandDegrees: Double
        let nativeRetreatAcceptedFraction: Double
        let nativeInwardAcceptedFraction: Double
        let nativeRetreatFinalCentreMetres: SIMD3<Float>
    }

    static func run(donut: URL, rod: URL, output: URL) async throws {
        let scene = SceneState()
        scene.isPaused = true
        let donutID = try await scene.importModel(from: donut, asBalloon: true)
        let rodID = try await scene.importModel(from: rod)
        let fixed = try checkedMesh(scene, id: donutID, sha: donutSHA, count: 911_240)
        let moving = try checkedMesh(scene, id: rodID, sha: rodSHA, count: 3_072)
        scene.setPosition(.zero, for: donutID)
        scene.setPosition(initialCentre, for: rodID)
        scene.setRotation([0, 135, 0], for: rodID)

        func rodObject() throws -> SceneObject {
            try OffscreenCheck.value(scene.workspaceObject(rodID), "read the live rod pose")
        }
        let initial = MembranePose(try rodObject())
        func query(at pose: MembranePose, translation: SIMD3<Double>, radians: Double) -> ImportedRotationContact.Result {
            ImportedRotationContact.sweep(moving: moving, stationary: fixed, pivot: pose.origin,
                                           orientation: pose.rotation, axis: axis, radians: radians,
                                           translation: translation)
        }
        func staticContact(_ object: SceneObject) -> ImportedRigidContact.Contact? {
            let pose = MembranePose(object)
            return fixed.contact(with: moving, obstacleOrigin: pose.origin, obstacleRotation: pose.rotation)
        }

        // Calibrate a new start at the exact finite witness rather than the
        // previous stroke's backed-off Float stop.
        let hit = try OffscreenCheck.value(query(at: initial, translation: approach, radians: turn).blockingFraction,
                                           "locate the actual edge / face boundary on the original meshes")
        let atContact = MembranePose(origin: initial.origin + approach * hit,
                                     rotation: simd_quatd(angle: turn * hit, axis: axis) * initial.rotation)
        let exactAxis = atContact.rotation.act([0, 0, 1])
        let exactYaw = atan2(exactAxis.x, exactAxis.z) * 180 / .pi
        let away = query(at: atContact, translation: retreat, radians: retreatTurn)
        let inward = query(at: atContact, translation: -retreat, radians: -retreatTurn)
        try OffscreenCheck.require(away.beganAtContact && away.blockingFraction == nil &&
                                   inward.beganAtContact && inward.blockingFraction == 0,
                                   "true initial mixed contact opens outward and blocks inward (\(away), \(inward))")
        let cleared = MembranePose(origin: atContact.origin + retreat,
                                    rotation: simd_quatd(angle: retreatTurn, axis: axis) * atContact.rotation)
        let returning = query(at: cleared, translation: -2 * retreat, radians: -2 * retreatTurn)
        let recontact = try OffscreenCheck.value(returning.blockingFraction, "find the recontact on the return stroke")
        try OffscreenCheck.require(!returning.beganAtContact && abs(recontact - 0.5) < 1e-8,
                                   "the pair contacts again on a subsequent mixed stroke (\(returning))")

        var centre = SIMD3<Float>(atContact.origin)
        let yaw = Float(exactYaw)
        scene.setRotation([0, yaw, 0], for: rodID)
        scene.setPosition(centre, for: rodID)
        var stored = try rodObject()
        var tinyOverlap = staticContact(stored)?.depth
        // Keep the same stored yaw and find the first inward Z placement the
        // scene can represent as contact, adjacent to the calculated boundary.
        for _ in 0..<128 {
            if tinyOverlap != nil { break }
            centre.z = centre.z.nextUp
            scene.setPosition(centre, for: rodID)
            stored = try rodObject()
            tinyOverlap = staticContact(stored)?.depth
        }
        let storedDepth = try OffscreenCheck.value(tinyOverlap,
                                                  "find an adjacent stored contact from \(atContact.origin), yaw \(exactYaw)")

        scene.isPaused = false
        let acceptedInward = scene.transformRigidly(translation: -retreat, axis: axis, radians: -retreatTurn, for: rodID)
        let inwardPose = try rodObject()
        try OffscreenCheck.require(acceptedInward == 0 && inwardPose == stored,
                                   "inward from the stored contact keeps the whole initial pose")
        let acceptedRetreat = scene.transformRigidly(translation: retreat, axis: axis, radians: retreatTurn, for: rodID)
        let final = try rodObject()
        let expectedRotation = simd_quatd(angle: retreatTurn, axis: axis) * MembranePose(stored).rotation
        let restoredAxis = MembranePose(final).rotation.act([0, 0, 1])
        try OffscreenCheck.require(acceptedRetreat == 1 && final.fixed && staticContact(final) == nil &&
                                   final.position == SIMD3<Float>(SIMD3<Double>(centre) + retreat) &&
                                   simd_distance(restoredAxis, expectedRotation.act([0, 0, 1])) < 8 * Double(Float.ulpOfOne),
                                   "outward from the stored contact applies both requested changes and clears (\(acceptedRetreat))")
        let report = Report(donutSHA256: donutSHA, rodSHA256: rodSHA, donutTriangles: 911_240, rodTriangles: 3_072,
                            boundaryFractionOnOriginalApproach: hit, exactCentreMetres: atContact.origin,
                            exactYawDegrees: exactYaw, exactRetreatClears: away.blockingFraction == nil,
                            exactInwardBlockFraction: inward.blockingFraction ?? 1, exactRecontactAfterOpening: recontact,
                            storedCentreMetres: centre, storedYawDegrees: yaw,
                            initialStoredContactDepthMetres: storedDepth, retreatCommandMetres: retreat,
                            retreatCommandDegrees: retreatTurn * 180 / .pi, nativeRetreatAcceptedFraction: acceptedRetreat,
                            nativeInwardAcceptedFraction: acceptedInward, nativeRetreatFinalCentreMetres: final.position)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("donut-combined-contact-start.json"), options: .atomic)
        print("Mixed contact start from original meshes: outside \(acceptedRetreat), inward \(acceptedInward), later contact \(recontact)")
    }

    private static func checkedMesh(_ scene: SceneState, id: UUID, sha: String, count: Int) throws -> ImportedRigidContact {
        guard case .imported(let model)? = scene.workspaceObject(id)?.kind, let mesh = model.rigidContact else {
            throw OffscreenCheck(step: "read the original mesh index")
        }
        let geometry = model.photoParts()
        let triangles = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(model.sceneResource?.sha256 == sha && !geometry.isIncomplete && triangles == count,
                                   "retain original mesh hash and triangle count")
        return mesh
    }
}
