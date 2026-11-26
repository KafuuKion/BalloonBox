import CryptoKit
import Foundation
import simd

@MainActor
enum DonutDoublePressCheck {
    private struct Input: Decodable {
        struct Track: Decodable {
            let centers_m: [[Double]]
            let signed_outer_gaps_m: [Double]
            let signed_inner_gaps_m: [Double]
        }

        let source_exact_pad_usdz: String
        let source_exact_donut_carrier: String
        let pad_size_xyz_m: [Double]
        let poses: [String: Track]
    }

    struct Pad {
        let key: String
        let id: UUID
        let poses: [SIMD3<Float>]
    }

    @MainActor
    struct Replay {
        let scene: SceneState
        let balloon: UUID
        let mesh: PhotoMesh
        let pads: [Pad]
        let donutDigest: String
        let padDigest: String
        let positionsDigest: String

        func place(_ indices: [Int], at stage: Int) {
            for index in indices {
                let pad = pads[index]
                scene.setPosition(origin + pad.poses[stage], for: pad.id)
            }
        }

        func tick(_ count: Int) {
            for _ in 0..<count { scene.advance(by: fixedStep) }
        }

        func move(_ indices: [Int], to stage: Int) throws {
            try OffscreenCheck.require(!scene.isPaused, "move the fixed pads while physics is running")
            let starts = try indices.map { index in
                try OffscreenCheck.value(scene.workspaceObject(pads[index].id)?.position, "read fixed pad before live drag")
            }
            for step in 1...20 {
                let t = Float(step) / 20
                for (index, start) in zip(indices, starts) {
                    let pad = pads[index]
                    let destination = origin + pad.poses[stage]
                    scene.setPosition(step == 20 ? destination : start + t * (destination - start), for: pad.id)
                }
                tick(1)
            }
            for index in indices {
                let pad = pads[index]
                try OffscreenCheck.require(scene.workspaceObject(pad.id)?.position == origin + pad.poses[stage],
                                           "the fixed \(pad.key) pad keeps the requested final pose")
            }
        }
    }

    private struct Side: Encodable {
        let pad: String
        let localCenterMetres: SIMD3<Float>
        let fixed: Bool
        let displacedVertices: Int
        let patchDisplacementMetres: Double?
        let pressAnchorMetres: SIMD3<Double>?
        let lastContactDepthMetres: Double?
    }

    private struct Moment: Encodable {
        let label: String
        let sides: [Side]
        let totalDisplacedVertices: Int
        let overlappingEdits: Bool
    }

    private struct Receipt: Encodable {
        let donutSHA256: String
        let padSHA256: String
        let positionsSHA256: String
        let stepSeconds: Double
        let moments: [Moment]
        let checks: [String: Bool]
    }

    static let fixedStep: Float = 1 / 120
    static let origin: SIMD3<Float> = [0, 1.15, 0]

    static func prepare(donut: URL, pad: URL, positions: URL) async throws -> Replay {
        let source = try Data(contentsOf: positions)
        let input = try JSONDecoder().decode(Input.self, from: source)
        let donutDigest = try digest(Data(contentsOf: donut))
        let padDigest = try digest(Data(contentsOf: pad))
        try OffscreenCheck.require(donutDigest == input.source_exact_donut_carrier &&
                                    padDigest == input.source_exact_pad_usdz, "the submitted Donut and pad bytes")
        let submittedSize = try vector(input.pad_size_xyz_m)
        let scene = SceneState()
        scene.isPaused = true
        let balloon = try await scene.importModel(from: donut, asBalloon: true)
        scene.setPosition(origin, for: balloon)
        let object = try OffscreenCheck.value(scene.workspaceObject(balloon), "the exact imported Donut")
        guard object.fixed, case .imported(let model) = object.kind, let mesh = model.localMembraneMesh else {
            throw OffscreenCheck(step: "the verified Donut mesh for both presses")
        }
        var pads: [Pad] = []
        for key in ["PositiveZ", "NegativeZ"] {
            let track = try OffscreenCheck.value(input.poses[key], "the submitted \(key) track")
            try OffscreenCheck.require(track.centers_m.count == 3 && track.signed_outer_gaps_m.count == 3 &&
                                        track.signed_inner_gaps_m.count == 3 &&
                                        track.signed_outer_gaps_m[0] > 0 && track.signed_outer_gaps_m[1] < 0 &&
                                        track.signed_outer_gaps_m[2] > 0 && track.signed_inner_gaps_m.allSatisfy { $0 > 0 },
                                        "submitted clear, exterior press and release stages for \(key)")
            let id = try await scene.importModel(from: pad)
            let tool = try OffscreenCheck.value(scene.workspaceObject(id), "load the original \(key) pad")
            try OffscreenCheck.require(tool.fixed && !tool.isBalloon && tool.rotationDegrees == .zero &&
                                        simd_distance(tool.size, submittedSize) < 2e-7, "submitted \(key) pad dimensions and role")
            pads.append(Pad(key: key, id: id, poses: try track.centers_m.map(vector)))
        }
        return Replay(scene: scene, balloon: balloon, mesh: mesh, pads: pads, donutDigest: donutDigest,
                      padDigest: padDigest, positionsDigest: digest(source))
    }

    static func run(donut: URL, pad: URL, positions: URL, output: URL) async throws {
        let replay = try await prepare(donut: donut, pad: pad, positions: positions)
        let (scene, balloon, mesh, pads) = (replay.scene, replay.balloon, replay.mesh, replay.pads)
        var moments: [Moment] = []
        var checks: [String: Bool] = [:]

        func setup(prototype: Bool) throws {
            scene.isPaused = true
            scene.setImportedMembrane(false, for: balloon)
            scene.setImportedMembrane(true, for: balloon)
            try OffscreenCheck.require(scene.importedMembraneEnabled(for: balloon), "enable the open Donut local membrane")
            if prototype {
                try OffscreenCheck.require(scene.enableDoublePressPrototype(for: balloon, tools: pads.map(\.id)),
                                            "enable two independent press regions")
            }
            replay.place(Array(pads.indices), at: 0)
            scene.isPaused = false
            try OffscreenCheck.require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty,
                                        "continue from the submitted clear approach pose")
        }

        @discardableResult
        func snapshot(_ label: String) throws -> Moment {
            let combined = scene.importedMembraneSurfaces[balloon]
            let prototype = scene.doublePressPrototype(for: balloon)
            let sides = try pads.enumerated().map { index, pad in
                let tool = try OffscreenCheck.value(scene.workspaceObject(pad.id), "read fixed pad \(pad.key)")
                let press = prototype?.presses[pad.id]
                let count: Int
                if let press {
                    count = press.surface?.edits.count ?? 0
                } else {
                    let sign: Float = index == 0 ? 1 : -1
                    count = combined?.edits.filter { mesh.positions[$0.index].z * sign > 0 }.count ?? 0
                }
                return Side(pad: pad.key, localCenterMetres: tool.position - origin, fixed: tool.fixed,
                            displacedVertices: count, patchDisplacementMetres: press?.checkpoint.displacement,
                            pressAnchorMetres: press?.checkpoint.anchor,
                            lastContactDepthMetres: prototype?.contacts[pad.id]?.witness.contact.depth)
            }
            let moment = Moment(label: label, sides: sides, totalDisplacedVertices: combined?.edits.count ?? 0,
                                overlappingEdits: prototype?.hasOverlappingEdits ?? false)
            moments.append(moment)
            return moment
        }

        func held(_ moment: Moment) -> Bool {
            !moment.overlappingEdits && moment.sides.allSatisfy { $0.fixed && $0.displacedVertices > 0 } &&
                (moment.sides[0].pressAnchorMetres?.z ?? 0) > 0 &&
                (moment.sides[1].pressAnchorMetres?.z ?? 0) < 0 &&
                moment.totalDisplacedVertices == moment.sides.reduce(0) { $0 + $1.displacedVertices }
        }

        try setup(prototype: false)
        try replay.move([0, 1], to: 1)
        replay.tick(96)
        let baseline = try snapshot("single-patch baseline, both original targets")
        checks["baselineOnlyOneSide"] = baseline.sides.filter { $0.displacedVertices > 0 }.count == 1

        for sequence in [[0, 1], [1, 0]] {
            try setup(prototype: true)
            let first = sequence[0]
            let second = sequence[1]
            try replay.move([first], to: 1)
            replay.tick(72)
            let one = try snapshot("\(pads[first].key) first alone")
            checks["\(pads[first].key)FirstAlone"] = one.sides[first].displacedVertices > 0 &&
                one.sides[second].displacedVertices == 0
            try replay.move([second], to: 1)
            replay.tick(96)
            let both = try snapshot("\(pads[first].key) first, then both held")
            checks["\(pads[first].key)FirstBothHeld"] = held(both)
            try replay.move([first], to: 2)
            replay.tick(132)
            let remaining = try snapshot("\(pads[first].key) released, opposite pad held")
            checks["\(pads[first].key)IndependentRelease"] = remaining.sides[first].displacedVertices == 0 &&
                remaining.sides[second].displacedVertices > 0
            try replay.move([second], to: 2)
            replay.tick(132)
            let rest = try snapshot("\(pads[first].key) sequence both released")
            checks["\(pads[first].key)SequenceRest"] = rest.totalDisplacedVertices == 0
        }

        try setup(prototype: true)
        try replay.move([0, 1], to: 1)
        replay.tick(96)
        let together = try snapshot("both pads moved in each live step and held")
        checks["simultaneousHold"] = held(together)
        try replay.move([0, 1], to: 2)
        replay.tick(132)
        let clear = try snapshot("simultaneous release")
        checks["simultaneousRest"] = clear.totalDisplacedVertices == 0
        checks["allSupportEditsDisjoint"] = moments.allSatisfy { !$0.overlappingEdits }
        checks["allPadsRemainFixed"] = moments.flatMap(\.sides).allSatisfy(\.fixed)
        scene.isPaused = true
        scene.isPaused = false
        checks["cleanReleaseResumes"] = !scene.isPaused && scene.placementPenetrationIDs.isEmpty

        let receipt = Receipt(donutSHA256: replay.donutDigest, padSHA256: replay.padDigest, positionsSHA256: replay.positionsDigest,
                              stepSeconds: Double(fixedStep), moments: moments, checks: checks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try encoder.encode(receipt).write(to: output.appendingPathComponent("donut-double-press.json"))
        let failures = checks.keys.filter { checks[$0] == false }.sorted()
        try OffscreenCheck.require(failures.isEmpty, "opposed pad replay: \(failures.joined(separator: ", "))")
        print("Original opposed pads: sequential both orders, simultaneous hold and release passed")
    }

    private static func vector(_ components: [Double]) throws -> SIMD3<Float> {
        try OffscreenCheck.require(components.count == 3 && components.allSatisfy { Float($0).isFinite },
                                    "a finite three-component submitted pose")
        return SIMD3(Float(components[0]), Float(components[1]), Float(components[2]))
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
