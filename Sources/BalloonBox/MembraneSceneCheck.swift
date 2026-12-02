#if BALLOONBOX_OFFSCREEN
import Foundation
import Metal
import RealityKit
import simd

@MainActor
enum MembraneSceneCheck {
    private static let radius = 0.24
    private static let step: Float = 1 / 120
    private static let lift = SIMD3<Double>(0, 1, 0)
    private static let shellCenterInRadii = SIMD3<Double>(1.534212207006699, -0.7682932972534104, 0)
    private static let missDirection = SIMD3<Double>(0.9831043062186406, 0.18304623212283025, 0)
    private static let startAngle = -42.218274279979845
    private static let endAngle = -43.52035761331317
    private static let startOffset = 0.12384027122127418
    private static let endOffset = 0.12765971566571865

    private struct Pose: Encodable {
        let positionMetres: [Float]
        let rotationDegrees: [Float]

        init(_ object: SceneObject) {
            positionMetres = [object.position.x, object.position.y, object.position.z]
            rotationDegrees = [object.rotationDegrees.x, object.rotationDegrees.y, object.rotationDegrees.z]
        }
    }

    @MainActor private struct Fixture {
        let centeredPivot: SIMD3<Double>
        let authoredCenter: SIMD3<Double>
        let edge: [SIMD3<Double>]

        var worldShellCenter: SIMD3<Double> {
            (edge[0] + edge[1]) / 2 + authoredCenter + lift + radius * shellCenterInRadii
        }

        func objectPose(fraction: Double) -> (position: SIMD3<Float>, angle: Float) {
            let degrees = startAngle + fraction * (endAngle - startAngle)
            let z = radius * (startOffset + fraction * (endOffset - startOffset))
            let rotation = simd_quatd(angle: degrees * .pi / 180, axis: [0, 0, 1])
            let worldPivot = centeredPivot + authoredCenter + lift + [0, 0, z]
            return (SIMD3<Float>(worldPivot - rotation.act(centeredPivot)), Float(degrees))
        }

        func worldEdge(fraction: Double) -> [SIMD3<Double>] {
            let degrees = startAngle + fraction * (endAngle - startAngle)
            let z = radius * (startOffset + fraction * (endOffset - startOffset))
            let rotation = simd_quatd(angle: degrees * .pi / 180, axis: [0, 0, 1])
            let worldPivot = centeredPivot + authoredCenter + lift + [0, 0, z]
            return edge.map { worldPivot + rotation.act($0 - centeredPivot) }
        }
    }

    private struct Setup {
        let scene: SceneState
        let balloonID: UUID
        let padID: UUID
        let fixture: Fixture
        let start: Pose
    }

    private struct ContactRecord: Encodable {
        let fraction: Double
        let witnessFraction: Double
        let pointMetres: [Double]
        let penetrationMetres: Double
        let residualMetres: Double
    }

    private struct Report: Encodable {
        let asset: String
        let radiusMetres: Double
        let fixedStepSeconds: Float
        let vertices: Int
        let triangles: Int
        let nativeMeshVertices: Int
        let nativeMeshTriangles: Int
        let authoredEdgeEndpointsMetres: [[Double]]
        let balloonCenterMetres: [Double]
        let start: Pose
        let afterRotationEdit: Pose
        let pending: Pose
        let completed: Pose
        let releaseEnd: Pose
        let geometricEntryFraction: Double
        let geometricExitFraction: Double
        let contact: ContactRecord
        let stepCounts: [String: Int]
        let stepEndRMSMetres: Double
        let nearSideRMSMetres: Double
        let farSideRMSMetres: Double
        let releasePeakRMSMetres: Double
        let releaseEndRMSMetres: Double
        let shiftedControlRMSMetres: Double
        let releasedCenterFallMetres: Double
    }

    static func run(modelURL: URL, outputDirectory: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let setup = try await prepare(modelURL, shifted: false)
        let scene = setup.scene
        let rest = try snapshot(setup)
        let center = SIMD3<Double>(try object(setup, id: setup.balloonID).position)
        let points = rest.positions.map { center + SIMD3<Double>($0) }
        let fixture = setup.fixture

        func geometricHit(_ fraction: Double) -> Bool {
            intersects(fixture.worldEdge(fraction: fraction), vertices: points, indices: rest.indices)
        }
        try OffscreenCheck.require(!geometricHit(0) && geometricHit(0.25) && !geometricHit(0.5) && !geometricHit(1),
                                   "native finite geometry enters and leaves between the start and half step")
        let entry = boundary(0, 0.25, startingInside: false, hit: geometricHit)
        let exit = boundary(0.25, 0.5, startingInside: true, hit: geometricHit)
        let startStep = rest.stepCount
        let afterRotation = try commandEnd(setup, resting: rest)
        let pending = try object(setup, id: setup.padID)
        let pendingPose = Pose(pending)
        scene.advance(by: step)
        let moved = try snapshot(setup)
        let completed = try object(setup, id: setup.padID)
        let contact = try OffscreenCheck.value(moved.contact, "finite shared edge contacts the membrane in one scene tick")
        let localScale = simd_reduce_max(simd_abs(SIMD3<Float>(center)))
        let pointRoundoff = 64 * Double(max(1, localScale).ulp)
        let firstEdge = fixture.worldEdge(fraction: contact.fraction)
        let edgeDistance = distance(contact.point, to: firstEdge)
        try OffscreenCheck.require(moved.stepCount == startStep + 1 && completed.id == pending.id &&
                                   completed.position == pending.position && completed.rotationDegrees == pending.rotationDegrees,
                                   "the fixed step consumes the full commanded transform")
        try OffscreenCheck.require(contact.obstacleID == setup.padID && contact.fraction > 0 && contact.fraction < 0.25 &&
                                   contact.witnessFraction >= contact.fraction && contact.witnessFraction < 0.5 &&
                                   (entry...exit).contains(contact.witnessFraction) && edgeDistance <= pointRoundoff,
                                   "witness \(contact.fraction)/\(contact.witnessFraction) belongs to the finite edge crossing \(entry)...\(exit)")
        try OffscreenCheck.require(contact.penetration > contact.residual && contact.residual >= 0,
                                   "the finite face response decreases the witnessed penetration")
        let anchored = try object(setup, id: setup.balloonID)
        try OffscreenCheck.require(anchored.fixed && SIMD3<Double>(anchored.position) == center,
                                   "the fixed center stays in place while the membrane deforms")
        let localDisplacement = zip(rest.positions, moved.positions).map { simd_distance(SIMD3<Double>($0), SIMD3<Double>($1)) }
        let near = rms(localDisplacement, vertices: rest.positions) { Double($0.x) < -0.60 * radius }
        let far = rms(localDisplacement, vertices: rest.positions) { Double($0.x) > 0.70 * radius }
        let rearCount = rest.positions.count { Double($0.x) > 0.70 * radius }
        try OffscreenCheck.require(moved.maximumDisplacement > 0 && moved.rmsDisplacement > 0 && near > far &&
                                   rearCount == 23 && far == 0,
                                   "the contact produces localized deformation around the shared edge")
        let native = try moved.makeMesh().contents
        let nativeParts = native.models.flatMap { Array($0.parts) }
        let nativeVertices = nativeParts.flatMap { $0.positions.elements }
        let nativeIndices = nativeParts.reduce(0) { $0 + ($1.triangleIndices?.count ?? 0) }
        try OffscreenCheck.require(Set(nativeVertices) == Set(moved.positions) && nativeIndices == moved.indices.count,
                                   "the native diagnostic cage preserves the solved local vertices and triangles")

        var releasePeak = moved.rmsDisplacement
        // Continue the authored withdrawal while sampling the membrane on each workspace tick.
        for tick in 1...144 {
            setPad(setup, fraction: 1 + Double(tick) / 144)
            scene.advance(by: step)
            releasePeak = max(releasePeak, try snapshot(setup).rmsDisplacement)
        }
        let released = try snapshot(setup)
        let releasePose = Pose(try object(setup, id: setup.padID))
        try OffscreenCheck.require(released.stepCount == moved.stepCount + 144 &&
                                   released.rmsDisplacement < releasePeak &&
                                   moved.rmsDisplacement > 0,
                                   "local deformation rebounds while the obstacle finishes its withdrawal")

        let miss = try await prepare(modelURL, shifted: true)
        let missedRest = try snapshot(miss)
        let missedCenter = SIMD3<Double>(try object(miss, id: miss.balloonID).position)
        let missedPoints = missedRest.positions.map { missedCenter + SIMD3<Double>($0) }
        try OffscreenCheck.require((0...128).allSatisfy {
            !intersects(miss.fixture.worldEdge(fraction: Double($0) / 128),
                        vertices: missedPoints, indices: missedRest.indices)
        }, "the lateral control is separated across the sampled path")
        _ = try commandEnd(miss, resting: missedRest)
        miss.scene.advance(by: step)
        let missedEnd = try snapshot(miss)
        try OffscreenCheck.require(missedEnd.contact == nil && missedEnd.positions == missedRest.positions,
                                   "the shifted path produces no contact or deformation")

        scene.isPaused = true
        scene.setPosition([4, 3, 0], for: setup.padID)
        scene.setRotation([0, 0, 27], for: setup.padID)
        let freeStart = anchored.position + [0, 0.30, 0]
        scene.setPosition(freeStart, for: setup.balloonID)
        scene.setFixed(false, for: setup.balloonID)
        let placed = try snapshot(setup)
        scene.advance(by: 12 * step)
        let frozen = try snapshot(setup)
        let frozenObject = try object(setup, id: setup.balloonID)
        try OffscreenCheck.require(placed.stepCount == frozen.stepCount && frozen.positions == placed.positions &&
                                   frozenObject.position == freeStart && !frozenObject.fixed,
                                   "pause allows moving both objects and unpinning without integrating the membrane")
        scene.isPaused = false
        scene.advance(by: step)
        let freeEnd = try object(setup, id: setup.balloonID)
        try OffscreenCheck.require(freeEnd.position.y < freeStart.y, "after unpinning and resuming, gravity moves the center")
        scene.setFixed(true, for: setup.balloonID)
        scene.advance(by: step)
        let pinnedAgain = try object(setup, id: setup.balloonID)
        try OffscreenCheck.require(pinnedAgain.fixed && pinnedAgain.position == freeEnd.position,
                                   "repinning stops center motion")
        scene.setExperimentalMembrane(false, for: setup.balloonID)
        try OffscreenCheck.require(scene.membrane(for: setup.balloonID) == nil, "the optional membrane can be switched off")

        let report = Report(asset: modelURL.lastPathComponent, radiusMetres: radius, fixedStepSeconds: step,
                            vertices: rest.positions.count, triangles: rest.indices.count / 3,
                            nativeMeshVertices: nativeVertices.count, nativeMeshTriangles: nativeIndices / 3,
                            authoredEdgeEndpointsMetres: fixture.edge.map { xyz($0 + fixture.authoredCenter) },
                            balloonCenterMetres: xyz(center), start: setup.start, afterRotationEdit: afterRotation,
                            pending: pendingPose, completed: Pose(completed), releaseEnd: releasePose,
                            geometricEntryFraction: entry, geometricExitFraction: exit,
                            contact: ContactRecord(fraction: contact.fraction, witnessFraction: contact.witnessFraction,
                                                   pointMetres: xyz(contact.point), penetrationMetres: contact.penetration,
                                                   residualMetres: contact.residual),
                            stepCounts: ["beforeMotion": startStep, "afterMotion": moved.stepCount,
                                         "afterRelease": released.stepCount, "pausedBefore": placed.stepCount,
                                         "pausedAfter": frozen.stepCount],
                            stepEndRMSMetres: moved.rmsDisplacement, nearSideRMSMetres: near, farSideRMSMetres: far,
                            releasePeakRMSMetres: releasePeak, releaseEndRMSMetres: released.rmsDisplacement,
                            shiftedControlRMSMetres: missedEnd.rmsDisplacement,
                            releasedCenterFallMetres: Double(freeStart.y - freeEnd.position.y))
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("membrane-scene.json"), options: .atomic)
        print("Finite membrane: entered at \(contact.fraction), active step \(startStep) → \(moved.stepCount), separated control and rebound passed")
    }

    private static func prepare(_ modelURL: URL, shifted: Bool) async throws -> Setup {
        let scene = SceneState()
        let balloon = try OffscreenCheck.value(scene.selectedObject, "the default Heart P3 workspace object")
        try OffscreenCheck.require(balloon.fixed && scene.membrane(for: balloon.id) == nil, "experiment starts disabled")
        scene.isPaused = true
        let padID = try await scene.importModel(from: modelURL)
        guard let pad = scene.selectedObject, case .imported(let model) = pad.kind else {
            throw OffscreenCheck(step: "select the native ContactPads import")
        }
        let fixture = try readFixture(model)
        let start = fixture.objectPose(fraction: 0)
        scene.setPosition(start.position, for: padID)
        scene.setRotation([0, 0, start.angle], for: padID)
        let offset = shifted ? 0.001 * radius * missDirection : .zero
        scene.setPosition(SIMD3<Float>(fixture.worldShellCenter + offset), for: balloon.id)
        scene.setExperimentalMembrane(true, for: balloon.id)
        let setup = Setup(scene: scene, balloonID: balloon.id, padID: padID, fixture: fixture,
                          start: Pose(try OffscreenCheck.value(scene.selectedObject, "placed ContactPads")))
        let initial = try snapshot(setup)
        try OffscreenCheck.require(initial.positions.count == 162 && initial.indices.count == 960 &&
                                   initial.indices.allSatisfy { Int($0) < initial.positions.count },
                                   "experimental membrane uses the authored 162-vertex test sphere topology")
        scene.advance(by: 4 * step)
        let frozen = try snapshot(setup)
        try OffscreenCheck.require(initial.stepCount == frozen.stepCount && initial.positions == frozen.positions,
                                   "placing the imported obstacle and membrane under pause does not advance them")
        scene.isPaused = false
        scene.advance(by: step)
        let ready = try snapshot(setup)
        try OffscreenCheck.require(ready.contact == nil && ready.positions == frozen.positions,
                                   "the first active tick starts from the paused placement without a stale sweep")
        return setup
    }

    private static func readFixture(_ model: ImportedModel) throws -> Fixture {
        let geometry = model.photoParts()
        try OffscreenCheck.require(!geometry.isIncomplete && geometry.parts.count == 2 &&
                                   simd_distance(model.size, [1.92, 0.56, 0.8]) < 0.00001,
                                   "ContactPads has two native finite meshes and the expected visual bounds")
        let left = try OffscreenCheck.value(geometry.parts.first(where: {
            $0.mesh.positions.allSatisfy { $0.x < 0 }
        }), "the native TallPad is left of the overall pivot")
        let vertices = left.mesh.positions.map(SIMD3<Double>.init)
        let lower = vertices.reduce(SIMD3<Double>(repeating: .infinity), simd_min)
        let upper = vertices.reduce(SIMD3<Double>(repeating: -.infinity), simd_max)
        let edge = vertices.filter { $0.x == upper.x && $0.y == upper.y }.sorted { $0.z < $1.z }
        try OffscreenCheck.require(vertices.count == 8 && left.mesh.indices.count == 36 && edge.count == 2,
                                   "read the two endpoints of the real top and right shared edge")
        // The fixture source starts at y=0. The editor centers the aggregate bounds at the origin.
        let authoredCenter = SIMD3<Double>(0, Double(model.size.y) / 2, 0)
        return Fixture(centeredPivot: (lower + upper) / 2, authoredCenter: authoredCenter, edge: edge)
    }

    private static func commandEnd(_ setup: Setup, resting: MembraneSnapshot) throws -> Pose {
        let originalPad = try object(setup, id: setup.padID)
        let end = setup.fixture.objectPose(fraction: 1)
        setup.scene.setRotation([0, 0, end.angle], for: setup.padID)
        let rotationOnly = try object(setup, id: setup.padID)
        setup.scene.setPosition(end.position, for: setup.padID)
        let combined = try object(setup, id: setup.padID)
        let waiting = try snapshot(setup)
        try OffscreenCheck.require(rotationOnly.position == originalPad.position && rotationOnly.rotationDegrees.z == end.angle &&
                                   combined.position == end.position && combined.rotationDegrees == rotationOnly.rotationDegrees &&
                                   waiting.stepCount == resting.stepCount && waiting.positions == resting.positions,
                                   "rotation and translation commands update placement before one combined numerical sweep")
        return Pose(rotationOnly)
    }

    private static func setPad(_ setup: Setup, fraction: Double) {
        let pose = setup.fixture.objectPose(fraction: fraction)
        setup.scene.setPosition(pose.position, for: setup.padID)
        setup.scene.setRotation([0, 0, pose.angle], for: setup.padID)
    }

    private static func snapshot(_ setup: Setup) throws -> MembraneSnapshot {
        try OffscreenCheck.value(setup.scene.membrane(for: setup.balloonID), "active membrane snapshot")
    }

    private static func object(_ setup: Setup, id: UUID) throws -> SceneObject {
        try OffscreenCheck.value(setup.scene.objects.first { $0.id == id }, "workspace object with stable ID")
    }

    private static func intersects(_ edge: [SIMD3<Double>], vertices: [SIMD3<Double>], indices: [UInt32]) -> Bool {
        let direction = edge[1] - edge[0]
        for index in stride(from: 0, to: indices.count, by: 3) {
            let a = vertices[Int(indices[index])]
            let u = vertices[Int(indices[index + 1])] - a
            let v = vertices[Int(indices[index + 2])] - a
            let transverse = simd_cross(direction, v)
            let determinant = simd_dot(u, transverse)
            guard abs(determinant) > Double.ulpOfOne else { continue }
            let origin = edge[0] - a
            let b = simd_dot(origin, transverse) / determinant
            let cross = simd_cross(origin, u)
            let c = simd_dot(direction, cross) / determinant
            let along = simd_dot(v, cross) / determinant
            if b >= 0, c >= 0, b + c <= 1, along >= 0, along <= 1 { return true }
        }
        return false
    }

    private static func boundary(_ start: Double, _ end: Double, startingInside: Bool,
                                 hit: (Double) -> Bool) -> Double {
        var lower = start
        var upper = end
        for _ in 0..<24 {
            let middle = (lower + upper) / 2
            if hit(middle) == startingInside { lower = middle }
            else { upper = middle }
        }
        return (lower + upper) / 2
    }

    private static func distance(_ point: SIMD3<Double>, to edge: [SIMD3<Double>]) -> Double {
        let direction = edge[1] - edge[0]
        let fraction = simd_dot(point - edge[0], direction) / simd_length_squared(direction)
        return simd_distance(point, edge[0] + min(1, max(0, fraction)) * direction)
    }

    private static func rms(_ displacement: [Double], vertices: [SIMD3<Float>],
                            within cluster: (SIMD3<Float>) -> Bool) -> Double {
        let group = zip(displacement, vertices).compactMap { cluster($1) ? $0 : nil }
        return sqrt(group.reduce(0) { $0 + $1 * $1 } / Double(max(1, group.count)))
    }

    private static func xyz(_ vector: SIMD3<Double>) -> [Double] { [vector.x, vector.y, vector.z] }
}
#endif
