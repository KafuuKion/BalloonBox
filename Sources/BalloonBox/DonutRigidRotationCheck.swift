import CryptoKit
import Foundation
import simd

@MainActor
enum DonutRigidRotationCheck {
    private static let donutSHA = "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5"
    private static let rodSHA = "0d5c7c641fa91fa55f2597322295ed1089f19ed7a8afd014b8ea58bda6fb3e28"
    private static let tracksSHA = "e68d0246e0962aba68a0c9889d08b82af07367fd244c1b0a29bd2a669ae4586a"

    private struct Tracks: Decodable {
        struct Path: Decodable { let endpointYRotationDegrees: [Double] }
        struct Motions: Decodable { let axialFree: Path; let intermediateContact: Path }
        let fixedPivotMetres: [Double]
        let motionTracks: Motions
    }

    private struct Result: Encodable {
        struct Turn: Encodable {
            let initialDegrees: Double
            let requestedDegrees: Double
            let acceptedFraction: Double
            let finalDegrees: Double
            let durationSeconds: Double
        }
        let donutSHA256: String
        let rodSHA256: String
        let tracksSHA256: String
        let donutTriangles: Int
        let rodTriangles: Int
        let rodPivotMetres: SIMD3<Float>
        let midpointContactDepthMetres: Double
        let finalPoseClear: Bool
        let endpointsClear: Bool
        let free: Turn
        let contact: Turn
        let repeatedTurnDegrees: Double?
        let retreatTurnDegrees: Double?
        let contactStart: ContactStart?
    }

    private struct ContactStart: Encodable {
        let exactYawDegrees: Double
        let exactInwardBlockingFraction: Double
        let exactOutwardClear: Bool
        let outwardThenContactFraction: Double
        let storedStart: StoredStart

        struct StoredStart: Encodable {
            let yawDegrees: Double
            let overlapMetres: Double
            let inwardTurnDegrees: Double
            let outwardTurnDegrees: Double
        }
    }

    static func run(donut: URL, rod: URL, tracks: URL, output: URL) async throws {
        let trackData = try Data(contentsOf: tracks)
        let trackDigest = SHA256.hash(data: trackData).map { String(format: "%02x", $0) }.joined()
        try OffscreenCheck.require(trackDigest == tracksSHA, "the fixed-centre rotation receipt")
        let receipt = try JSONDecoder().decode(Tracks.self, from: trackData)
        let free = receipt.motionTracks.axialFree.endpointYRotationDegrees
        let contact = receipt.motionTracks.intermediateContact.endpointYRotationDegrees
        let coordinates = receipt.fixedPivotMetres
        try OffscreenCheck.require(coordinates.count == 3 && free.count == 2 && contact.count == 2,
                                   "both original angular commands and their pivot")
        let pivot = SIMD3<Float>(Float(coordinates[0]), Float(coordinates[1]), Float(coordinates[2]))
        let scene = SceneState()
        scene.isPaused = true
        let donutID = try await scene.importModel(from: donut, asBalloon: true)
        let rodID = try await scene.importModel(from: rod)
        let donutFaces = try verifyMesh(scene, id: donutID, sha: donutSHA, expectedTriangles: 911_240)
        let rodFaces = try verifyMesh(scene, id: rodID, sha: rodSHA, expectedTriangles: 3_072)
        scene.setPosition(.zero, for: donutID)
        scene.setPosition(pivot, for: rodID)

        func place(at angle: Double) { scene.setRotation([0, Float(angle), 0], for: rodID) }
        func exactContact() throws -> ImportedRigidContact.Contact? {
            try rigidContact(scene, donut: donutID, rod: rodID)
        }

        for endpoint in Set(free + contact).sorted() {
            place(at: endpoint)
            let clear = try exactContact() == nil
            try OffscreenCheck.require(clear, "the original endpoint at \(endpoint)° is clear")
        }
        place(at: (contact[0] + contact[1]) / 2)
        let midDepth = try OffscreenCheck.value(exactContact()?.depth, "the true-mesh midpoint contact")
        try OffscreenCheck.require(midDepth > 0, "the true-mesh midpoint contact depth")

        scene.isPaused = false
        place(at: free[0])
        let freeTurn = command(scene, rod: rodID, from: free[0], to: free[1])
        try OffscreenCheck.require(freeTurn.acceptedFraction == 1, "the free turn is accepted in full")
        try verifyPose(scene, rod: rodID, at: freeTurn.finalDegrees, pivot: pivot)

        place(at: contact[0])
        let contactTurn = command(scene, rod: rodID, from: contact[0], to: contact[1])
        try verifyPose(scene, rod: rodID, at: contactTurn.finalDegrees, pivot: pivot)
        let stoppedClear = try exactContact() == nil
        var repeated: Double?
        var retreat: Double?
        var contactStart: ContactStart?
#if !RIGID_ROTATION_BASELINE
        // The independently certified clear prefix ends at the lower fraction;
        // the original polygon rod has crossed a source vertex by the upper one.
        let fraction = contactTurn.acceptedFraction
        try OffscreenCheck.require(fraction >= 0.3180418014526367 - 0.00001 && fraction <= 0.321 + 0.00001,
                                   "native fraction \(fraction) falls within the polygon contact bracket")
        let axis = SIMD3<Double>(0, 1, 0)
        let attempt = scene.rotateAroundFixedCenter(axis: axis, radians: -.pi / 2, for: rodID)
        let back = scene.rotateAroundFixedCenter(axis: axis, radians: .pi / 18, for: rodID)
        repeated = attempt * 180 / .pi
        retreat = back * 180 / .pi
        try OffscreenCheck.require(abs(attempt) <= 16 * Double(Float.ulpOfOne) && back == .pi / 18,
                                   "repeated input remains stopped and reverse input moves away")
        scene.isPaused = true
        place(at: contact[0])
        let pausedTurn = command(scene, rod: rodID, from: contact[0], to: contact[1])
        try OffscreenCheck.require(pausedTurn.acceptedFraction == 1, "paused editing remains available")
        contactStart = try checkContactStart(scene, donut: donutID, rod: rodID,
                                             pivot: pivot, contact: contact)
#endif
        try OffscreenCheck.require(stoppedClear, "the applied pose is clear of penetration")

        let report = Result(donutSHA256: donutSHA, rodSHA256: rodSHA, tracksSHA256: trackDigest,
                            donutTriangles: donutFaces, rodTriangles: rodFaces, rodPivotMetres: pivot,
                            midpointContactDepthMetres: midDepth, finalPoseClear: stoppedClear, endpointsClear: true,
                            free: freeTurn, contact: contactTurn, repeatedTurnDegrees: repeated, retreatTurnDegrees: retreat,
                            contactStart: contactStart)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("donut-rigid-rotation.json"), options: .atomic)
        print("Donut rigid rotation replay: free=\(freeTurn.acceptedFraction), contact=\(contactTurn.acceptedFraction), stop=\(contactTurn.finalDegrees)°")
    }

#if !RIGID_ROTATION_BASELINE
    private static func checkContactStart(_ scene: SceneState, donut: UUID, rod: UUID,
                                          pivot: SIMD3<Float>, contact: [Double]) throws -> ContactStart {
        scene.setRotation([0, Float(contact[0]), 0], for: rod)
        let rodObject = try OffscreenCheck.value(scene.workspaceObject(rod), "read the original rotating rod")
        guard case .imported(let rodModel) = rodObject.kind, let moving = rodModel.rigidContact,
              case .imported(let donutModel)? = scene.workspaceObject(donut)?.kind,
              let stationary = donutModel.rigidContact else {
            throw OffscreenCheck(step: "load original triangle indices for the contact boundary")
        }
        let axis = SIMD3<Double>(0, 1, 0)
        let initial = MembranePose(rodObject).rotation
        func sweep(from orientation: simd_quatd, radians: Double) -> ImportedRotationContact.Result {
            ImportedRotationContact.sweep(moving: moving, stationary: stationary, pivot: SIMD3<Double>(pivot),
                                          orientation: orientation, axis: axis, radians: radians)
        }
        let travel = (contact[1] - contact[0]) * .pi / 180
        let fraction = try OffscreenCheck.value(sweep(from: initial, radians: travel).blockingFraction,
                                               "find the original polygon contact")
        let exact = simd_quatd(angle: travel * fraction, axis: axis) * initial
        let rodAxis = exact.act([0, 0, 1])
        let yaw = atan2(rodAxis.x, rodAxis.z) * 180 / .pi
        let command = Double.pi / 360
        let outward = sweep(from: exact, radians: command)
        let inward = sweep(from: exact, radians: -command)
        try OffscreenCheck.require(outward.beganAtContact && outward.blockingFraction == nil &&
                                   inward.beganAtContact && inward.blockingFraction == 0,
                                   "the exact polygon contact opens outward and blocks inward")
        let again = sweep(from: exact, radians: .pi)
        let recontact = try OffscreenCheck.value(again.blockingFraction, "later original-mesh contact on the same pair")
        try OffscreenCheck.require(again.beganAtContact && recontact > 0.5 && recontact < 1,
                                   "the same pair can block again after the opening")

        func placeStored(_ yaw: Float) { scene.setRotation([0, yaw, 0], for: rod) }
        var stored = Float(yaw)
        placeStored(stored)
        if try rigidContact(scene, donut: donut, rod: rod) == nil {
            stored = stored.nextDown
            placeStored(stored)
        }
        scene.isPaused = false
        let depth = try OffscreenCheck.value(rigidContact(scene, donut: donut, rod: rod)?.depth,
                                             "read the nearest overlapped Float placement of the same contact")
        let inwardTurn = scene.rotateAroundFixedCenter(axis: axis, radians: -command, for: rod)
        try verifyPose(scene, rod: rod, at: Double(stored), pivot: pivot)
        placeStored(stored)
        let outwardTurn = scene.rotateAroundFixedCenter(axis: axis, radians: command, for: rod)
        let cleared = try rigidContact(scene, donut: donut, rod: rod) == nil
        try OffscreenCheck.require(inwardTurn == 0 && outwardTurn == command && cleared,
                                   "placed contact at \(stored)° blocks inward and fully retreats")
        try verifyPose(scene, rod: rod, at: Double(stored) + 0.5, pivot: pivot)
        let storedStart = ContactStart.StoredStart(yawDegrees: Double(stored), overlapMetres: depth,
                                                  inwardTurnDegrees: inwardTurn * 180 / .pi,
                                                  outwardTurnDegrees: outwardTurn * 180 / .pi)
        return ContactStart(exactYawDegrees: yaw, exactInwardBlockingFraction: 0,
                            exactOutwardClear: outward.blockingFraction == nil,
                            outwardThenContactFraction: recontact, storedStart: storedStart)
    }
#endif

    private static func verifyMesh(_ scene: SceneState, id: UUID, sha: String, expectedTriangles: Int) throws -> Int {
        guard case .imported(let model)? = scene.workspaceObject(id)?.kind else {
            throw OffscreenCheck(step: "import exact mesh")
        }
        let geometry = model.photoParts()
        let count = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(model.sceneResource?.sha256 == sha && !geometry.isIncomplete && count == expectedTriangles,
                                   "retain the original mesh hash and triangle count")
        return count
    }

    private static func rigidContact(_ scene: SceneState, donut: UUID, rod: UUID) throws -> ImportedRigidContact.Contact? {
        guard let donutObject = scene.workspaceObject(donut), let rodObject = scene.workspaceObject(rod),
              case .imported(let donutModel) = donutObject.kind, case .imported(let rodModel) = rodObject.kind,
              let donutMesh = donutModel.rigidContact, let rodMesh = rodModel.rigidContact else {
            throw OffscreenCheck(step: "load the original rigid indices")
        }
        let frame = MembranePose(donutObject)
        let tool = MembranePose(rodObject)
        return donutMesh.contact(with: rodMesh, obstacleOrigin: frame.local(tool.origin),
                                 obstacleRotation: frame.rotation.inverse * tool.rotation)
    }

    private static func command(_ scene: SceneState, rod: UUID, from: Double, to: Double) -> Result.Turn {
        let request = (to - from) * .pi / 180
        let start = ProcessInfo.processInfo.systemUptime
#if RIGID_ROTATION_BASELINE
        scene.setRotation([0, Float(to), 0], for: rod)
        let accepted = request
#else
        let accepted = scene.rotateAroundFixedCenter(axis: [0, 1, 0], radians: request, for: rod)
#endif
        return Result.Turn(initialDegrees: from, requestedDegrees: to, acceptedFraction: accepted / request,
                           finalDegrees: from + accepted * 180 / .pi,
                           durationSeconds: ProcessInfo.processInfo.systemUptime - start)
    }

    private static func verifyPose(_ scene: SceneState, rod: UUID, at degrees: Double, pivot: SIMD3<Float>) throws {
        let object = try OffscreenCheck.value(scene.workspaceObject(rod), "read the commanded rod")
        let radians = Float(degrees * .pi / 180)
        let expected = SIMD3<Float>(sin(radians), 0, cos(radians))
        let actual = object.orientation.act(SIMD3<Float>(0, 0, 1))
        try OffscreenCheck.require(object.fixed && object.velocity == .zero && object.position == pivot &&
                                   simd_distance(actual, expected) < 8 * Float.ulpOfOne,
                                   "the original pivot and accepted rod axis are applied to the scene")
    }
}
