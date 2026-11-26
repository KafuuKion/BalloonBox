import CoreGraphics
import CryptoKit
import Foundation
import simd

@MainActor
enum DonutImportedMembraneCheck {
    private static let donutSHA256 = "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5"
    private static let rodSHA256 = "0d5c7c641fa91fa55f2597322295ed1089f19ed7a8afd014b8ea58bda6fb3e28"
    private static let tracksSHA256 = "d0f4e877073062466a6d4fda0c227903338d2705aeccef30bb4480c98b43a575"
    private nonisolated static let centre: SIMD3<Float> = [0, 1.15, 0]
    private static let remoteRod: SIMD3<Float> = [3, 1.15, 0]
    private static let step: Float = 1 / 120
    private nonisolated static let trackSteps = 120
    private static let heldSample = 56
    private static let twoStageSHA256 = "e36b60c91c386246969b7fd8c6ef6c382a693ef48bec3b2f1b07daab3d8e3c9e"
    private static let sourceFaceSHA256 = "5ebcda4c748e4d802ca9ea8179c47dd6ca6c83d2633f8db0c89d9ccc2e6c069c"

    private struct TrackDocument: Decodable {
        struct Track: Decodable {
            let start_m: [Double]
            let end_m: [Double]

            func point(at sample: Int) -> SIMD3<Float> {
                let start = SIMD3(start_m[0], start_m[1], start_m[2])
                let end = SIMD3(end_m[0], end_m[1], end_m[2])
                return centre + SIMD3<Float>(start + Double(sample) / Double(trackSteps) * (end - start))
            }
        }

        let tracks: [String: Track]
    }

    private struct TwoStageEvidence: Decodable {
        struct Sample: Decodable {
            let rodCenterMetres: [Double]
            let touchingOutsideFaceIDs: [Int]
            let touchingCavityFaceIDs: [Int]
            let outsideOldHaloOuterFaceIDs: [Int]
        }

        struct PairedWitness: Decodable {
            let outerFace: Int
            let insideFace: Int
            let outerSourceTriangleXYZ_m: [[Double]]
            let insideSourceTriangleXYZ_m: [[Double]]
            let signedDistancesMetresFrame43: [Double]
            let signedDistancesMetresFrame44: [Double]
        }

        let samples: [String: Sample]
        let sameBarycentricWitnessOutsideOldHalo: PairedWitness
    }

    private struct SourceFaces {
        let outer: [SIMD3<Int>: Int]
        let inner: Set<SIMD3<Int>>
        let outsideEarlierHalo: Set<SIMD3<Int>>
    }

    private struct PressSample: Encodable {
        let sample: Int
        let rodLocalMetres: SIMD3<Float>
        let anchorLocalMetres: SIMD3<Double>
        let displacementMetres: Double
        let witnessAtRestLocalMetres: SIMD3<Double>?
        let witnessDeformedLocalMetres: SIMD3<Double>?
        let overlapMetres: Double?
        let nativeVertexIndices: SIMD3<Int>?
        let sourceOuterFace: Int?
        let sourceFaceOutsideEarlierHalo: Bool?
        let usesDeformedTriangle: Bool?
        let replayedWitnessErrorMetres: Double?
    }

    private struct MeshStats: Encodable {
        let movedVertices: Int
        let maxDisplacementMetres: Float
        let rmsDisplacementMetres: Double
        let peakVertexAtRestMetres: SIMD3<Float>
    }

    private struct WallPair: Encodable {
        let rayYAndZMetres: SIMD2<Float>
        let outerPositionAtRestMetres: SIMD3<Float>
        let innerPositionAtRestMetres: SIMD3<Float>
        let outerShiftMetres: SIMD3<Float>
        let innerShiftMetres: SIMD3<Float>
        let initialLayerDistanceMetres: Float
        let heldLayerDistanceMetres: Float
    }

    private struct Report: Encodable {
        let donutSHA256: String
        let rodSHA256: String
        let trackInputSHA256: String
        let twoStageInputSHA256: String?
        let nativeSourceIndicesSHA256: String
        let triangleCount: Int
        let centreMetres: SIMD3<Float>
        let centredSamples: Int
        let firstOffsetResponseSample: Int
        let heldOffsetSample: Int
        let heldRodPositionMetres: SIMD3<Float>
        let lateHoldAnchorSpreadMetres: Double
        let activePress: [PressSample]
        let held: MeshStats
        let recovered: MeshStats
        let pairedWalls: WallPair
        let restAndCentredPixelsIdentical: Bool
        let heldChangedPixels: Int
        let recoveredChangedPixels: Int
        let pausedPixelsIdentical: Bool
        let checkpointNextFrameIdentical: Bool
        let frameSize: SIMD2<Int>
    }

    static func run(donut: URL, rod: URL, tracks: URL, output: URL, evidence: URL? = nil) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let data = try Data(contentsOf: tracks)
        let trackDigest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try OffscreenCheck.require(trackDigest == tracksSHA256, "use the original cloud-linked track document")
        let path = try JSONDecoder().decode(TrackDocument.self, from: data)
        let centred = try OffscreenCheck.value(path.tracks["centred"], "the original centred Donut track")
        let offset = try OffscreenCheck.value(path.tracks["offset"], "the original offset Donut track")

        let scene = SceneState()
        scene.isPaused = true
        let donutID = try await scene.importModel(from: donut, asBalloon: true)
        let rodID = try await scene.importModel(from: rod)
        scene.setPosition(centre, for: donutID)
        scene.setPosition(remoteRod, for: rodID)
        scene.selection = donutID
        let body = try object(scene, id: donutID)
        let rest = try sourceMesh(body, sha: donutSHA256, faces: 911_240, balloon: true)
        _ = try sourceMesh(object(scene, id: rodID), sha: rodSHA256, faces: 3_072, balloon: false)
        let indexDigest = rest.indices.withUnsafeBytes { sha256(Data($0)) }
        let sourceFaces = try evidence.map { try verifiedSourceFaces($0, mesh: rest, offset: offset, indexDigest: indexDigest) }

        let camera = WorkspaceCamera(focus: centre + [0.00727786, 0.01200251, -0.00349742],
                                     yaw: -0.52, tilt: -0.18, distance: 0.075)
        scene.setViewCamera(camera)
        let photo = PhotoBackground()
        photo.presentScene(camera: camera)
        scene.setImportedMembrane(true, for: donutID)
        let restFrame = try await render(photo, scene: scene, id: donutID, output: output, name: "membrane-rest.png")
        try OffscreenCheck.require(scene.importedMembraneSurfaces[donutID] == nil,
                                   "activation preserves all rest mesh coordinates without a contacting rod")

        scene.isPaused = false
        for sample in 0...trackSteps {
            scene.setPosition(centred.point(at: sample), for: rodID)
            scene.advance(by: step)
            try OffscreenCheck.require(scene.importedMembraneSurfaces[donutID] == nil,
                                       "the original through-hole centre path leaves the membrane at rest at sample \(sample)")
        }
        let centredFrame = try await render(photo, scene: scene, id: donutID, output: output, name: "membrane-centred.png")
        try OffscreenCheck.require(restFrame.bytes == centredFrame.bytes,
                                   "every balloon-only pixel remains identical after the full centred track")

        var activePress: [PressSample] = []
        for sample in 0...heldSample {
            scene.setPosition(offset.point(at: sample), for: rodID)
            let tool = try object(scene, id: rodID)
            let previous = scene.importedMembraneSurfaces[donutID]
            let contact = scene.importedMembraneContact(on: body, with: tool)
            scene.advance(by: step)
            if let surface = scene.importedMembraneSurfaces[donutID] {
                let key = contact.map { triangleKey($0.vertexIndices) }
                let mapped = key.flatMap { sourceFaces?.outer[$0] }
                if let key, let sourceFaces {
                    try OffscreenCheck.require(!sourceFaces.inner.contains(key),
                                               "a source-paired inner triangle is never selected as the force witness")
                }
                let witnessError = contact.map { replayedWitnessError($0, before: previous, source: rest) }
                if let contact, let witnessError {
                    let largest = simd_reduce_max(simd_abs(contact.contact.point))
                    let rounding = Double(Float(largest).ulp) * 64
                    try OffscreenCheck.require(witnessError <= rounding,
                                               "the chosen witness reconstructs on the current deformed source triangle")
                }
                activePress.append(PressSample(sample: sample, rodLocalMetres: tool.position - centre,
                    anchorLocalMetres: surface.anchor, displacementMetres: surface.amplitude,
                    witnessAtRestLocalMetres: contact?.restPoint, witnessDeformedLocalMetres: contact?.contact.point,
                    overlapMetres: contact?.contact.depth, nativeVertexIndices: contact?.vertexIndices,
                    sourceOuterFace: mapped,
                    sourceFaceOutsideEarlierHalo: key.flatMap { sourceFaces?.outsideEarlierHalo.contains($0) },
                    usesDeformedTriangle: contact?.usesDeformedTriangle, replayedWitnessErrorMetres: witnessError))
            }
        }
        let first = try OffscreenCheck.value(activePress.first, "the offset rod first presses the real membrane")
        let last = try OffscreenCheck.value(activePress.last, "the offset rod maintains the active press")
        let responseSample = first.sample
        try OffscreenCheck.require((42...44).contains(responseSample) && activePress.map(\.sample) == Array(responseSample...heldSample),
                                   "the original rod path maintains one loaded patch across its slide")
        try OffscreenCheck.require(last.anchorLocalMetres != first.anchorLocalMetres && activePress.contains {
            $0.sample > responseSample && $0.usesDeformedTriangle == true &&
                $0.witnessDeformedLocalMetres != $0.witnessAtRestLocalMetres
        }, "the anchor moves during the press and actual deformed exterior triangles supply contact")
        if sourceFaces != nil {
            try OffscreenCheck.require(activePress.contains {
                $0.sample >= 43 && $0.sourceOuterFace != nil && $0.sourceFaceOutsideEarlierHalo == true
            }, "the moving exterior witness reaches a source triangle beyond the earlier halo")
        }
        var heldAnchors: [SIMD3<Double>] = []
        for _ in 0..<24 {
            scene.advance(by: step)
            let surface = try OffscreenCheck.value(scene.importedMembraneSurfaces[donutID],
                                                   "holding the rod keeps the contact region loaded")
            heldAnchors.append(surface.anchor)
        }
        let finalAnchor = heldAnchors[heldAnchors.count - 1]
        let holdSpread = heldAnchors.suffix(12).map { simd_distance($0, finalAnchor) }.max() ?? 0
        let heldRodPosition = try object(scene, id: rodID).position
        try OffscreenCheck.require(heldRodPosition == offset.point(at: heldSample),
                                   "keep the original fixed rod in the held offset pose")
        let heldMesh = currentMesh(scene, id: donutID, rest: rest)
        let held = try meshStats(from: rest, to: heldMesh)
        print("Held at sample \(heldSample) after onset \(responseSample). Peak movement \(held.maxDisplacementMetres) m near \(held.peakVertexAtRestMetres).")
        let pair = try pairedWalls(rest: rest, held: heldMesh)
        let heldFrame = try await render(photo, scene: scene, id: donutID, output: output, name: "membrane-pressed.png")
        let heldChanged = changedPixels(restFrame, heldFrame)
        try OffscreenCheck.require(held.movedVertices > 0 && held.maxDisplacementMetres > 0 && heldChanged > 0,
                                   "holding the real offset rod changes actual Donut surface vertices and photographic pixels")

        scene.isPaused = true
        scene.advance(by: 12 * step)
        let pausedMesh = currentMesh(scene, id: donutID, rest: rest)
        let pausedFrame = try await render(photo, scene: scene, id: donutID, output: output, name: "membrane-paused.png")
        try OffscreenCheck.require(pausedMesh.positions == heldMesh.positions && pausedFrame.bytes == heldFrame.bytes,
                                   "pausing retains the exact pressed outer and inner surfaces and photo pixels")

        scene.isPaused = false
        scene.advance(by: 0.75 * step)
        let checkpointURL = output.appendingPathComponent("donut-membrane-held.balloonbox.json")
        let document = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(document.checkpoint?.remainder == 0.75 * step &&
                                   document.checkpoint?.importedMembraneProps == [rodID],
                                   "save a fractional step and the exact rod dependency alongside the pressed patch")
        try document.write(to: checkpointURL)
        let reopened = SceneState()
        try await reopened.open(SceneDocument.read(from: checkpointURL))
        let reopenedRest = try sourceMesh(object(reopened, id: donutID), sha: donutSHA256, faces: 911_240, balloon: true)
        try OffscreenCheck.require(reopened.isPaused && reopenedRest.positions == rest.positions &&
                                   currentMesh(reopened, id: donutID, rest: reopenedRest).positions == heldMesh.positions,
                                   "reopening the project preserves the actual pressed geometry")

        for state in [scene, reopened] {
            state.setPosition(offset.point(at: heldSample + 1), for: rodID)
            state.isPaused = false
            state.advance(by: 0.5 * step)
        }
        let continuous = currentMesh(scene, id: donutID, rest: rest)
        let fromFile = currentMesh(reopened, id: donutID, rest: reopenedRest)
        try OffscreenCheck.require(continuous.positions != heldMesh.positions && continuous.positions == fromFile.positions &&
                                   scene.importedMembraneSurfaces[donutID] != nil,
                                   "the first real pressed movement after reopening matches the uninterrupted scene")

        scene.setPosition(remoteRod, for: rodID)
        for _ in 0..<120 { scene.advance(by: step) }
        let recovered = try meshStats(from: rest, to: currentMesh(scene, id: donutID, rest: rest))
        let recoveredFrame = try await render(photo, scene: scene, id: donutID, output: output, name: "membrane-recovered.png")
        let recoveredChanged = changedPixels(restFrame, recoveredFrame)
        try OffscreenCheck.require(recovered.movedVertices == 0 && recoveredChanged == 0 &&
                                   scene.importedMembraneSurfaces[donutID] == nil,
                                   "withdrawal restores the original mesh and balloon-only pixels")
        let finalObject = try object(scene, id: donutID)
        let reopenedObject = try object(reopened, id: donutID)
        try OffscreenCheck.require(finalObject == body && reopenedObject.position == centre && reopenedObject.fixed,
                                   "the fixed Donut centre, pose, and original model survive the view deformation")

        let report = Report(donutSHA256: donutSHA256, rodSHA256: rodSHA256, trackInputSHA256: trackDigest,
                            twoStageInputSHA256: sourceFaces == nil ? nil : twoStageSHA256,
                            nativeSourceIndicesSHA256: indexDigest, triangleCount: rest.indices.count / 3,
                            centreMetres: centre, centredSamples: trackSteps + 1,
                            firstOffsetResponseSample: responseSample, heldOffsetSample: heldSample,
                            heldRodPositionMetres: heldRodPosition, lateHoldAnchorSpreadMetres: holdSpread,
                            activePress: activePress, held: held, recovered: recovered,
                            pairedWalls: pair, restAndCentredPixelsIdentical: true, heldChangedPixels: heldChanged,
                            recoveredChangedPixels: recoveredChanged, pausedPixelsIdentical: true,
                            checkpointNextFrameIdentical: true, frameSize: [restFrame.width, restFrame.height])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("donut-imported-membrane.json"), options: .atomic)
        print("Donut fixed centre. \(held.movedVertices) moved vertices and \(heldChanged) changed pixels under load, \(recoveredChanged) after withdrawal.")
    }

    private static func sha256(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func triangleKey(_ indices: SIMD3<Int>) -> SIMD3<Int> {
        let sorted = [indices.x, indices.y, indices.z].sorted()
        return SIMD3(sorted[0], sorted[1], sorted[2])
    }

    private static func verifiedSourceFaces(_ url: URL, mesh: PhotoMesh, offset: TrackDocument.Track,
                                             indexDigest: String) throws -> SourceFaces {
        let data = try Data(contentsOf: url)
        try OffscreenCheck.require(sha256(data) == twoStageSHA256 && indexDigest == sourceFaceSHA256,
                                   "authenticate the two-stage evidence and prove original native triangle order")
        let evidence = try JSONDecoder().decode(TwoStageEvidence.self, from: data)
        let earlier = try OffscreenCheck.value(evidence.samples["43"], "source support at sample 43")
        let later = try OffscreenCheck.value(evidence.samples["44"], "source support at sample 44")
        let pair = evidence.sameBarycentricWitnessOutsideOldHalo
        func indices(_ face: Int) -> SIMD3<Int> {
            SIMD3(Int(mesh.indices[3 * face]), Int(mesh.indices[3 * face + 1]), Int(mesh.indices[3 * face + 2]))
        }
        func matches(_ face: Int, coordinates: [[Double]]) -> Bool {
            let ids = indices(face)
            return zip([ids.x, ids.y, ids.z], coordinates).allSatisfy { index, point in
                let source = SIMD3(Float(point[0]), Float(point[1]), Float(point[2]))
                return simd_distance(mesh.positions[index], source) < 4 * Float(0.015).ulp
            }
        }
        try OffscreenCheck.require(matches(pair.outerFace, coordinates: pair.outerSourceTriangleXYZ_m) &&
                                   matches(pair.insideFace, coordinates: pair.insideSourceTriangleXYZ_m),
                                   "read back the source outer and inner triangles beyond the earlier halo")
        for (frame, sample) in [(43, earlier), (44, later)] {
            let rod = SIMD3(sample.rodCenterMetres[0], sample.rodCenterMetres[1], sample.rodCenterMetres[2])
            try OffscreenCheck.require(simd_distance(SIMD3<Double>(offset.point(at: frame) - centre), rod) < 1e-7,
                                       "the signed run and source support use the same original rod poses")
        }
        try OffscreenCheck.require(earlier.touchingCavityFaceIDs.isEmpty &&
                                   later.touchingCavityFaceIDs.contains(pair.insideFace) &&
                                   later.outsideOldHaloOuterFaceIDs.contains(pair.outerFace) &&
                                   pair.signedDistancesMetresFrame43[1] > 0 && pair.signedDistancesMetresFrame44[1] < 0,
                                   "the supplied two-stage geometry covers both walls beyond the previous halo")
        let outer = Set(earlier.touchingOutsideFaceIDs + later.touchingOutsideFaceIDs)
        return SourceFaces(outer: Dictionary(uniqueKeysWithValues: outer.map { (triangleKey(indices($0)), $0) }),
                           inner: Set(later.touchingCavityFaceIDs.map { triangleKey(indices($0)) }),
                           outsideEarlierHalo: Set((earlier.outsideOldHaloOuterFaceIDs + later.outsideOldHaloOuterFaceIDs)
                            .map { triangleKey(indices($0)) }))
    }

    private static func replayedWitnessError(_ witness: ImportedRigidContact.SurfaceContact,
                                              before: ImportedMembraneSurface?, source: PhotoMesh) -> Double {
        let ids = witness.vertexIndices
        let a = SIMD3<Double>(source.positions[ids.x])
        let b = SIMD3<Double>(source.positions[ids.y])
        let c = SIMD3<Double>(source.positions[ids.z])
        let edge = b - a
        let other = c - a
        let relative = witness.restPoint - a
        let dotAA = simd_dot(edge, edge), dotAB = simd_dot(edge, other), dotBB = simd_dot(other, other)
        let denominator = dotAA * dotBB - dotAB * dotAB
        let u = (dotBB * simd_dot(relative, edge) - dotAB * simd_dot(relative, other)) / denominator
        let v = (dotAA * simd_dot(relative, other) - dotAB * simd_dot(relative, edge)) / denominator
        func moved(_ index: Int) -> SIMD3<Double> {
            SIMD3<Double>(before?.edits.first { $0.index == index }?.position ?? source.positions[index])
        }
        let expected = (1 - u - v) * moved(ids.x) + u * moved(ids.y) + v * moved(ids.z)
        return simd_distance(expected, witness.contact.point)
    }

    private static func object(_ scene: SceneState, id: UUID) throws -> SceneObject {
        try OffscreenCheck.value(scene.workspaceObject(id), "the actual imported Donut or rod")
    }

    private static func sourceMesh(_ body: SceneObject, sha: String, faces: Int, balloon: Bool) throws -> PhotoMesh {
        guard case .imported(let model) = body.kind else { throw OffscreenCheck(step: "import the actual USDZ") }
        let geometry = model.photoParts()
        try OffscreenCheck.require(body.fixed && body.isBalloon == balloon && model.sceneResource?.sha256 == sha &&
                                   !geometry.isIncomplete && geometry.parts.count == 1,
                                   "use the original complete single-part native Donut or rod meshes and roles")
        let mesh = geometry.parts[0].mesh
        try OffscreenCheck.require(mesh.indices.count == faces * 3, "maintain the full original triangle count")
        return mesh
    }

    private static func currentMesh(_ scene: SceneState, id: UUID, rest: PhotoMesh) -> PhotoMesh {
        scene.importedMembraneSurfaces[id]?.deform(rest) ?? rest
    }

    private static func render(_ photo: PhotoBackground, scene: SceneState, id: UUID,
                               output: URL, name: String) async throws -> RGBAImage {
        let frame = try await photo.render(objects: [object(scene, id: id)], longestEdge: 721,
                                           workspaceCamera: scene.editorCamera,
                                           importedMembranes: scene.importedMembraneSurfaces)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the actual Donut mesh through product photography")
        try PhotoExportSnapshot(frame: frame).writePNG(to: output.appendingPathComponent(name))
        return try RGBAImage(frame.image)
    }

    private static func changedPixels(_ left: RGBAImage, _ right: RGBAImage) -> Int {
        (0..<(left.width * left.height)).count { left[$0] != right[$0] }
    }

    private static func meshStats(from rest: PhotoMesh, to frame: PhotoMesh) throws -> MeshStats {
        try OffscreenCheck.require(rest.indices == frame.indices && rest.positions.count == frame.positions.count,
                                   "preserve the original face connectivity and vertex count")
        var count = 0
        var maxSquared: Float = 0
        var total = 0.0
        var peak = SIMD3<Float>.zero
        for (initial, final) in zip(rest.positions, frame.positions) where initial != final {
            let squared = simd_length_squared(final - initial)
            count += 1
            total += Double(squared)
            if squared > maxSquared {
                maxSquared = squared
                peak = initial
            }
        }
        return MeshStats(movedVertices: count, maxDisplacementMetres: sqrt(maxSquared),
                         rmsDisplacementMetres: sqrt(total / Double(rest.positions.count)), peakVertexAtRestMetres: peak)
    }

    private struct Probe {
        let indices: SIMD3<Int>
        let weights: SIMD3<Float>
        let point: SIMD3<Float>

        func position(in mesh: PhotoMesh) -> SIMD3<Float> {
            weights.x * mesh.positions[indices.x] + weights.y * mesh.positions[indices.y] +
                weights.z * mesh.positions[indices.z]
        }
    }

    // Trace a +X ray from inside the true hole. The first two close opposite-facing
    // crossings are the outer and inner surfaces at this one piece of actual film.
    private static func pairedWalls(rest: PhotoMesh, held: PhotoMesh) throws -> WallPair {
        let ordinates: [SIMD2<Float>] = [
            [0.012075, -0.00027], [0.012075, -0.00273], [0.012075, -0.00363],
            [0.0117, 0.00019], [0.0117, -0.00173], [0.012375, -0.00213]
        ]
        var best: (strength: Float, pair: WallPair)?
        for yz in ordinates {
            let origin = SIMD3<Float>(0, yz.x, yz.y)
            let direction = SIMD3<Float>(1, 0, 0)
            var hits: [Probe] = []
            for index in stride(from: 0, to: rest.indices.count - 2, by: 3) {
                let ids = SIMD3(Int(rest.indices[index]), Int(rest.indices[index + 1]), Int(rest.indices[index + 2]))
                let a = rest.positions[ids.x], b = rest.positions[ids.y], c = rest.positions[ids.z]
                guard max(a.x, b.x, c.x) >= 0, min(a.x, b.x, c.x) < 0.012,
                      yz.x >= min(a.y, b.y, c.y), yz.x <= max(a.y, b.y, c.y),
                      yz.y >= min(a.z, b.z, c.z), yz.y <= max(a.z, b.z, c.z) else { continue }
                let edgeU = b - a
                let edgeV = c - a
                let p = simd_cross(direction, edgeV)
                let determinant = simd_dot(edgeU, p)
                guard determinant != 0 else { continue }
                let relative = origin - a
                let u = simd_dot(relative, p) / determinant
                let q = simd_cross(relative, edgeU)
                let v = simd_dot(direction, q) / determinant
                let x = simd_dot(edgeV, q) / determinant
                guard x > 0, u >= 0, v >= 0, u + v <= 1 else { continue }
                let weights = SIMD3(1 - u - v, u, v)
                let point = weights.x * a + weights.y * b + weights.z * c
                if !hits.contains(where: { abs($0.point.x - x) < 1e-7 }) {
                    hits.append(Probe(indices: ids, weights: weights, point: point))
                }
            }
            hits.sort { $0.point.x < $1.point.x }
            guard hits.count >= 2 else { continue }
            let outer = hits[0], inner = hits[1]
            let originalDistance = inner.point.x - outer.point.x
            guard (0.00018...0.00026).contains(originalDistance) else { continue }
            let outerHeld = outer.position(in: held), innerHeld = inner.position(in: held)
            let outerShift = outerHeld - outer.point, innerShift = innerHeld - inner.point
            let heldDistance = innerHeld.x - outerHeld.x
            let strength = min(outerShift.x, innerShift.x)
            guard strength > 0 && heldDistance > 0 && strength > (best?.strength ?? 0) else { continue }
            best = (strength, WallPair(rayYAndZMetres: yz, outerPositionAtRestMetres: outer.point,
                                       innerPositionAtRestMetres: inner.point, outerShiftMetres: outerShift,
                                       innerShiftMetres: innerShift, initialLayerDistanceMetres: originalDistance,
                                       heldLayerDistanceMetres: heldDistance))
        }
        return try OffscreenCheck.value(best?.pair, "both walls of the same real Donut film area move inward without crossing")
    }
}
