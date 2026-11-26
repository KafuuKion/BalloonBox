import CryptoKit
import Foundation
import simd

@MainActor
enum DonutNoncoaxialCheck {
    private struct Input: Decodable {
        struct StaticStage: Decodable {
            let name: String
            let world_centers_m: [String: SIMD3<Float>]
        }

        struct Jaw: Decodable {
            let orientationDegreesXYZ: SIMD3<Float>
        }

        struct Hole: Decodable {
            let actualApertureWitnessXYBBox_m: [SIMD2<Double>]
        }

        let originalCarrierSHA: String
        let originalPadSHA: String
        let pad_size_xyz_m: SIMD3<Float>
        let closest_clipped_surface_vertices_oblique_pair_m: Double
        let stages: [StaticStage]
        let jaws: [String: Jaw]
        let trueHole: Hole
    }

    private struct Waypoint: Decodable {
        let name: String
        let centers: [SIMD3<Float>]
        let travelSteps: Int
        let holdSteps: Int
        var expectedHeldPads: [Int]? = nil
    }

    private struct Box: Sendable {
        let orientation: simd_quatd
        let size: SIMD3<Double>

        var axes: [SIMD3<Double>] { [orientation.act([1, 0, 0]), orientation.act([0, 1, 0]), orientation.act([0, 0, 1])] }

        func extent(along axis: SIMD3<Double>) -> Double {
            zip(axes, [size.x, size.y, size.z]).reduce(0) { total, pair in
                total + abs(simd_dot(pair.0, axis)) * pair.1 / 2
            }
        }
    }

    private struct Sample: Encodable {
        let action: String
        let localCentersMetres: [SIMD3<Float>]
        let padSeparationLowerBoundMetres: Double
        let heldAnchorDistanceMetres: Double?
        let supportVertices: [Int]
        let sharedCommittedVertices: Int
        let editedVertices: [Int]
        var jointlyDeterminedVertices: Int?
        var projectedSharedVertices: Int?
        var verifiedHeldSteps: Int?
        var resumedInPlace: Bool?
        var contactingPads: Int?
        let sharedCandidateEditedVertices: Int?
        let candidateAnchorDistanceMetres: Double?
        let localDisplacementsMetres: [Double]
        let overlapStepRejected: Bool
        let combinedEditedVertices: Int
        let padApertureXMarginMetres: Double
        let bore: DonutObliqueBoreAudit.Measurement
    }

    private struct Report: Encodable {
        let donutSHA256: String
        let padSHA256: String
        let posesSHA256: String
        let staticReferencePatchWitnessDistanceMetres: Double
        let samples: [Sample]
    }

    static func run(donut: URL, pad: URL, positions: URL, output: URL, trajectory: URL?, jointOpenSupport: Bool = false) async throws {
        let poseData = try Data(contentsOf: positions)
        let input = try JSONDecoder().decode(Input.self, from: poseData)
        let donutDigest = try sha(Data(contentsOf: donut))
        let padDigest = try sha(Data(contentsOf: pad))
        try OffscreenCheck.require(donutDigest == input.originalCarrierSHA && padDigest == input.originalPadSHA,
                                   "load the submitted original Donut and rectangular pad bytes")

        let keys = ["PositiveZ", "Oblique"]
        let center = DonutDoublePressCheck.origin
        let dt = DonutDoublePressCheck.fixedStep
        let scene = SceneState()
        scene.isPaused = true
        let balloon = try await scene.importModel(from: donut, asBalloon: true)
        scene.setPosition(center, for: balloon)
        let donutObject = try OffscreenCheck.value(scene.workspaceObject(balloon), "read the original Donut")
        guard case .imported(let model) = donutObject.kind, let mesh = model.localMembraneMesh else {
            throw OffscreenCheck(step: "use the checked original Donut wall")
        }
        var importedPads: [UUID] = []
        var importedBoxes: [Box] = []
        for key in keys {
            let id = try await scene.importModel(from: pad)
            let jaw = try OffscreenCheck.value(input.jaws[key], "read the submitted \(key) rotation")
            scene.setRotation(jaw.orientationDegreesXYZ, for: id)
            let object = try OffscreenCheck.value(scene.workspaceObject(id), "read the two imported fixed pads")
            try OffscreenCheck.require(object.fixed && !object.isBalloon &&
                                       simd_distance(object.size, input.pad_size_xyz_m) < 2e-7,
                                       "use the actual rectangular press dimensions and fixed role")
            importedPads.append(id)
            importedBoxes.append(Box(orientation: MembranePose(object).rotation, size: SIMD3<Double>(object.size)))
        }
        let shell = try OffscreenCheck.value(model.rigidContact, "read the original collision shell")
        let padObjects = try importedPads.map { try OffscreenCheck.value(scene.workspaceObject($0), "read fixed pad") }
        let padShapes = try padObjects.map { object in
            guard case .imported(let prop) = object.kind, let shape = prop.rigidContact else {
                throw OffscreenCheck(step: "read the original collision pad")
            }
            return shape
        }
        let pads = importedPads
        let boxes = importedBoxes
        let xExtents = boxes.map { $0.extent(along: [1, 0, 0]) }
        let expectedNames = ["01-clear", "02-oblique-both-exteriors", "03-oblique-out-positive-held"]
        let aperture = input.trueHole.actualApertureWitnessXYBBox_m
        try OffscreenCheck.require(input.stages.map(\.name) == expectedNames && aperture.count == 2,
                                   "use the three original cloud stages and exact aperture bounds")
        let bore = DonutObliqueBoreAudit(apertureBounds: aperture, mesh: mesh)
        let submitted = try input.stages.map { stage in
            try keys.map { try OffscreenCheck.value(stage.world_centers_m[$0], "read original \($0) pose") }
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var samples: [Sample] = []

        @MainActor func place(_ poses: [SIMD3<Float>]) {
            for (id, position) in zip(pads, poses) { scene.setPosition(position, for: id) }
        }

        @MainActor func centers() throws -> [SIMD3<Float>] {
            try pads.map { try OffscreenCheck.value(scene.workspaceObject($0)?.position, "read an actual pad pose") }
        }

        func apertureMargin(_ positions: [SIMD3<Float>]) -> Double {
            let first = Double(positions[0].x - center.x) - xExtents[0]
            let second = Double(positions[1].x - center.x) - xExtents[1]
            return min(first, second) - aperture[1].x
        }

        @MainActor func restart() throws {
            scene.isPaused = true
            scene.setImportedMembrane(false, for: balloon)
            scene.setImportedMembrane(true, for: balloon)
            try OffscreenCheck.require(scene.enableDoublePressPrototype(for: balloon, tools: pads, jointOpenSupport: jointOpenSupport), "enable two local open press channels")
            place(submitted[0].map { center + $0 })
            scene.isPaused = false
            try OffscreenCheck.require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty,
                                       "continue from the actual submitted clean pose")
        }

        @MainActor func evidence(_ action: String, gap: Double, includeCandidate: Bool = false,
                                 verifiedHeldSteps: Int? = nil, resumedInPlace: Bool? = nil) throws -> Sample {
            let prototype = try OffscreenCheck.value(scene.doublePressPrototype(for: balloon), "read separate press states")
            let states = try pads.map { try OffscreenCheck.value(prototype.presses[$0], "read a local press state") }
            let supports = states.map { Set($0.activePressVertices.map(\.index)) }
            let edits = states.map { Set(($0.surface?.edits ?? []).map(\.index)) }
            let actual = scene.importedMembraneSurfaces[balloon]
            let anchors = states.compactMap { $0.surface?.anchor }
            var sharedCandidate: Int?
            var candidateAnchorDistance: Double?
            if includeCandidate || prototype.hasOverlappingEdits {
                var candidates: [Set<Int>] = []
                var candidateAnchors: [SIMD3<Double>] = []
                let object = try OffscreenCheck.value(scene.workspaceObject(balloon), "read donor for the first candidate step")
                for (id, previous) in zip(pads, states) {
                    let tool = try OffscreenCheck.value(scene.workspaceObject(id), "read tool for the actual candidate")
                    let witness = scene.importedMembraneContact(on: object, with: tool, loadedPatch: previous.loadedPressPatch)
                    var proposed = previous
                    proposed.advance(contact: witness, supportRadius: 0.75 * Double(simd_reduce_min(tool.size)), by: Double(dt))
                    candidates.append(Set((proposed.surface?.edits ?? []).map(\.index)))
                    if let anchor = proposed.surface?.anchor { candidateAnchors.append(anchor) }
                }
                sharedCandidate = candidates[0].intersection(candidates[1]).count
                if candidateAnchors.count == 2 {
                    candidateAnchorDistance = simd_distance(candidateAnchors[0], candidateAnchors[1])
                }
            }
            let poses = try centers()
            let apertureMeasurement = bore.measure(actual)
            var result = Sample(action: action, localCentersMetres: poses.map { $0 - center },
                                padSeparationLowerBoundMetres: gap,
                                heldAnchorDistanceMetres: anchors.count == 2 ? simd_distance(anchors[0], anchors[1]) : nil,
                                supportVertices: supports.map(\.count), sharedCommittedVertices: edits[0].intersection(edits[1]).count,
                                editedVertices: edits.map(\.count), sharedCandidateEditedVertices: sharedCandidate,
                                candidateAnchorDistanceMetres: candidateAnchorDistance,
                                localDisplacementsMetres: states.map { $0.checkpoint.displacement },
                                overlapStepRejected: prototype.hasOverlappingEdits, combinedEditedVertices: actual?.edits.count ?? 0,
                                padApertureXMarginMetres: apertureMargin(poses), bore: apertureMeasurement)
            if jointOpenSupport {
                let singles = states.map { state in
                    Dictionary(uniqueKeysWithValues: (state.surface?.edits ?? []).map { ($0.index, $0.position) })
                }
                let published = actual?.edits ?? []
                let ids = Set(published.map(\.index))
                try OffscreenCheck.require(ids.count == published.count && ids == Set(prototype.collisionPositions.keys) &&
                    published.allSatisfy { prototype.collisionPositions[$0.index] == $0.position },
                    "publish unique final membrane vertices at the collision positions in \(action)")
                result.verifiedHeldSteps = verifiedHeldSteps
                result.resumedInPlace = resumedInPlace
                result.contactingPads = prototype.contacts.count
                result.projectedSharedVertices = prototype.sharedOpenSupportVertexCount
                result.jointlyDeterminedVertices = (actual?.edits ?? []).filter { edit in
                    guard !prototype.finiteCorrectedVertexIDs.contains(edit.index),
                          let first = singles[0][edit.index], let second = singles[1][edit.index] else { return false }
                    let p = edit.position
                    let precision = simd_length(SIMD3<Double>(Double(p.x.ulp), Double(p.y.ulp), Double(p.z.ulp)))
                    return min(simd_distance(SIMD3<Double>(p), SIMD3<Double>(first)),
                               simd_distance(SIMD3<Double>(p), SIMD3<Double>(second))) > precision
                }.count
            } else {
                try OffscreenCheck.require(result.combinedEditedVertices == edits[0].union(edits[1]).count,
                                           "publish the edited source membrane vertices once")
            }
            samples.append(result)
            let report = Report(donutSHA256: donutDigest, padSHA256: padDigest, posesSHA256: sha(poseData),
                                staticReferencePatchWitnessDistanceMetres: input.closest_clipped_surface_vertices_oblique_pair_m,
                                samples: samples)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: output.appendingPathComponent(jointOpenSupport ? "donut-joint-support.json" : "donut-noncoaxial.json"), options: .atomic)
            try OffscreenCheck.require(apertureMeasurement.apertureRayIntersections == 0 &&
                                       apertureMeasurement.shellControlRayIntersections > 0 && result.padApertureXMarginMetres > 0 &&
                                       (apertureMeasurement.nearestEditedTriangleXMetres ?? .infinity) > aperture[1].x,
                                       "preserve the original projected aperture in \(action)")
            return result
        }

        @discardableResult
        @MainActor func move(_ waypoint: Waypoint, pauseOnArrival: Bool = false) throws -> Sample {
            let starts = try centers()
            let ends = waypoint.centers.map { center + $0 }
            try OffscreenCheck.require(ends.count == 2 && waypoint.travelSteps > 0 && waypoint.holdSteps >= 0 &&
                                       ends.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite } && !scene.isPaused,
                                       "use a finite pair of live motion tracks")
            let gap = separatingGap(boxes: boxes, from: starts, to: ends)
            try OffscreenCheck.require(gap > 0 && min(apertureMargin(starts), apertureMargin(ends)) > 0,
                                       "keep the boxes separate and the bore clear along \(waypoint.name)")
            let dualHold = jointOpenSupport && waypoint.expectedHeldPads == [0, 1]
            let carrierFrame = MembranePose(donutObject)
            func verifyHeldStep(_ prototype: ImportedDoublePressMembrane) throws {
                try OffscreenCheck.require(prototype.contacts.count == 2 && prototype.sharedOpenSupportVertexCount > 0 &&
                    !prototype.hasOverlappingEdits, "keep both pads supporting the shared membrane in \(waypoint.name)")
                for i in pads.indices {
                    let penetrates = shell.hasPlacementPenetration(with: padShapes[i],
                        obstacleOrigin: carrierFrame.local(SIMD3<Double>(ends[i])),
                        obstacleRotation: carrierFrame.rotation.inverse * boxes[i].orientation,
                        positions: prototype.collisionPositions)
                    try OffscreenCheck.require(!penetrates, "clear the original placement gate for held pad \(i + 1)")
                }
            }
            var verifiedSteps = 0
            var recordedFirstRejection = false
            for frame in 1...(waypoint.travelSteps + waypoint.holdSteps) {
                if frame <= waypoint.travelSteps {
                    let time = Float(frame) / Float(waypoint.travelSteps)
                    place(zip(starts, ends).map { start, end in frame == waypoint.travelSteps ? end : start + time * (end - start) })
                }
                if pauseOnArrival && frame == waypoint.travelSteps {
                    scene.isPaused = true
                    let pausedSurface = scene.importedMembraneSurfaces[balloon]
                    let pausedState = scene.doublePressPrototype(for: balloon)?.checkpoint
                    scene.advance(by: dt)
                    try OffscreenCheck.require(scene.importedMembraneSurfaces[balloon] == pausedSurface &&
                                               scene.doublePressPrototype(for: balloon)?.checkpoint == pausedState,
                                               "freeze the actual membrane during pause")
                    scene.isPaused = false
                    try OffscreenCheck.require(!scene.isPaused, "resume after both pads are withdrawn")
                }
                scene.advance(by: dt)
                try OffscreenCheck.require(bore.preservesProjectedAperture(scene.importedMembraneSurfaces[balloon]),
                                           "keep edited triangles outside the aperture in each physical step")
                if dualHold && frame > waypoint.travelSteps {
                    try verifyHeldStep(OffscreenCheck.value(scene.doublePressPrototype(for: balloon), "read held membrane"))
                    verifiedSteps += 1
                }
                if !recordedFirstRejection && scene.doublePressPrototype(for: balloon)?.hasOverlappingEdits == true {
                    _ = try evidence("\(waypoint.name), first rejected physical step \(frame)", gap: gap)
                    recordedFirstRejection = true
                }
            }
            let actual = try centers()
            try OffscreenCheck.require(actual == ends, "preserve both user-entered fixed pad poses")
            if dualHold {
                scene.isPaused = true
                let frozen = scene.importedMembraneSurfaces[balloon]
                let checkpoint = scene.doublePressPrototype(for: balloon)?.checkpoint
                scene.advance(by: dt)
                try OffscreenCheck.require(scene.importedMembraneSurfaces[balloon] == frozen &&
                    scene.doublePressPrototype(for: balloon)?.checkpoint == checkpoint, "freeze the loaded membrane")
                scene.isPaused = false
                try OffscreenCheck.require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty,
                                           "resume with both pads held")
                scene.advance(by: dt)
                try verifyHeldStep(OffscreenCheck.value(scene.doublePressPrototype(for: balloon), "read resumed membrane"))
                let resumedCenters = try centers()
                try OffscreenCheck.require(resumedCenters == ends, "keep both held pads in place through resume")
            }
            let sample = try evidence(waypoint.name, gap: gap, includeCandidate: true,
                verifiedHeldSteps: dualHold ? verifiedSteps : nil, resumedInPlace: dualHold ? true : nil)
            if jointOpenSupport, let expected = waypoint.expectedHeldPads {
                let prototype = try OffscreenCheck.value(scene.doublePressPrototype(for: balloon), "read held contacts")
                let contacts = pads.indices.filter { prototype.contacts[pads[$0]] != nil }
                let edited = pads.indices.filter { sample.editedVertices[$0] > 0 }
                try OffscreenCheck.require(contacts == expected && edited == expected &&
                    (!expected.isEmpty || sample.combinedEditedVertices == 0) &&
                    (!dualHold || (sample.jointlyDeterminedVertices ?? 0) > 0),
                    "retain exactly the expected loaded pads and membrane in \(waypoint.name)")
            }
            return sample
        }

        try restart()
        let clear = try centers()
        _ = try evidence("submitted approach, two clear pads", gap: separatingGap(boxes: boxes, from: clear, to: clear))
        let loaded = try move(Waypoint(name: "submitted noncoaxial live hold", centers: submitted[1], travelSteps: 20, holdSteps: 96))
        try OffscreenCheck.require(loaded.editedVertices.allSatisfy { $0 > 0 } && loaded.sharedCommittedVertices == 0 &&
                                   !loaded.overlapStepRejected, "two separately loaded regions at the submitted 100 degree pose")
        let released = try move(Waypoint(name: "submitted oblique withdrawal, front held", centers: submitted[2], travelSteps: 20, holdSteps: 132))
        try OffscreenCheck.require(released.editedVertices[0] > 0 && released.editedVertices[1] == 0,
                                   "release the oblique pad while the front patch remains pressed")
        if let trajectory {
            let path = try JSONDecoder().decode([Waypoint].self, from: Data(contentsOf: trajectory))
            try restart()
            let start = samples.count
            for (i, waypoint) in path.enumerated() {
                try move(waypoint, pauseOnArrival: jointOpenSupport && i == path.count - 1)
            }
            let closer = samples[start...]
            if jointOpenSupport {
                try OffscreenCheck.require(closer.contains { ($0.jointlyDeterminedVertices ?? 0) > 0 && $0.contactingPads == 2 && !$0.overlapStepRejected } &&
                                           closer.contains { $0.editedVertices[0] > 0 && $0.editedVertices[1] == 0 } &&
                                           closer.contains { $0.editedVertices[1] > 0 && $0.editedVertices[0] == 0 } &&
                                           closer.last?.combinedEditedVertices == 0,
                                           "commit joint support, preserve independent release and settle both pads")
                return
            }
            let conflict = try OffscreenCheck.value(closer.firstIndex {
                $0.overlapStepRejected && ($0.sharedCandidateEditedVertices ?? 0) > 0
            }, "find an actual shared candidate step on the closer path")
            try OffscreenCheck.require(closer[..<conflict].contains { $0.editedVertices[0] == 0 && $0.editedVertices[1] > 0 } &&
                                       closer[conflict...].allSatisfy { $0.sharedCommittedVertices == 0 } &&
                                       closer[conflict...].contains { $0.editedVertices[0] > 0 && $0.editedVertices[1] == 0 && !$0.overlapStepRejected },
                                       "withdraw the previously loaded oblique pad and continue the front press after shared support")
        }
        print("Donut noncoaxial pads: actual 100-degree trajectory and unique committed edits recorded")
    }

    private static func separatingGap(boxes: [Box], from: [SIMD3<Float>], to: [SIMD3<Float>]) -> Double {
        let axesA = boxes[0].axes
        let axesB = boxes[1].axes
        let crossAxes = axesA.flatMap { first in axesB.map { simd_cross(first, $0) } }
        let start = SIMD3<Double>(from[1]) - SIMD3<Double>(from[0])
        let finish = SIMD3<Double>(to[1]) - SIMD3<Double>(to[0])
        // Fixed orientation makes each signed projection linear along the segment.
        return (axesA + axesB + crossAxes).reduce(-Double.infinity) { best, raw in
            let length = simd_length(raw)
            guard length > 0 else { return best }
            let axis = raw / length
            let width = boxes[0].extent(along: axis) + boxes[1].extent(along: axis)
            let a = simd_dot(start, axis)
            let b = simd_dot(finish, axis)
            return max(best, max(min(a, b), min(-a, -b)) - width)
        }
    }

    private static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
