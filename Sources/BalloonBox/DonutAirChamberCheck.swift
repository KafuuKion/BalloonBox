import Foundation
import simd

@MainActor
enum DonutAirChamberCheck {
    private static let centre: SIMD3<Float> = [0, 1.15, 0]
    private static let startX: Float = 0.045
    private static let heldX: Float = 0.039
    private static let step: Float = 1 / 120

    private struct Sample: Encodable {
        let volumeML: Double
        let gaugePressureKPa: Double
        let pressOnlyVolumeML: Double
        let outwardFarMM: Float
        let localPressMM: Double
        let editedVertices: Int
    }

    private struct Report: Encodable {
        let referenceVolumeML: Double
        let chargedVolumeML: Double
        let open: Sample
        let sealed: Sample
        let farOutlineExtensionPixels: Int
        let fixedCentreAndPausedEditing: Bool
        let openCheckpointVersion: Int
        let sealedCheckpointVersion: Int
        let exactResume: Bool
        let releasedVolumeML: Double
        let releasedGaugePressureKPa: Double
    }

    static func run(donut: URL, press: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        scene.isPaused = true
        let id = try await scene.importModel(from: donut, asBalloon: true)
        let toolID = try await scene.importModel(from: press)
        scene.setPosition(centre, for: id)
        scene.setPosition(toolPosition(x: startX), for: toolID)
        let camera = WorkspaceCamera(focus: centre + [0.007, 0, 0], yaw: -0.06, tilt: 0.10, distance: 0.145)
        scene.setViewCamera(camera)
        scene.selection = id
        let balloon = try object(id, in: scene)
        let tool = try object(toolID, in: scene)
        guard case .imported(let source) = balloon.kind, let mesh = source.localMembraneMesh,
              case .imported(let pressModel) = tool.kind, pressModel.rigidContact != nil else {
            throw OffscreenCheck(step: "load the verified Donut and a solid USDZ press")
        }
        try OffscreenCheck.require(balloon.fixed && mesh.indices.count == 911_240 * 3 &&
                                   simd_length(tool.size - SIMD3(repeating: 0.024)) < 1e-6,
                                   "use the full fixed-centre Donut and the 24 mm press")
        let farIndex = try OffscreenCheck.value(mesh.positions.indices.min { mesh.positions[$0].x < mesh.positions[$1].x },
                                                "find the original opposite exterior extremum")
        scene.setImportedMembrane(true, for: id)
        try OffscreenCheck.require(!scene.importedAirChamberIsSealed(for: id), "leave the original gas mouth open by default")
        let ready = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(scene.importedMembraneContact(on: balloon, with: tool) == nil,
                                   "start the broad press clear of the balloon")

        holdPress(in: scene, id: toolID)
        let openSurface = try OffscreenCheck.value(scene.importedMembraneSurfaces[id], "deform the original double wall while open")
        try writePositions(openSurface, to: output.appendingPathComponent("open-held-positions.bin"))
        let openFrame = try await render(scene, id: id, toolID: toolID, output: output, filename: "open-held.png")
        let openProject = try scene.makeDocument(includingCheckpoint: true)
        let openFile = output.appendingPathComponent("open-held.balloonbox.json")
        try openProject.write(to: openFile)
        let openReadback = try SceneDocument.read(from: openFile)
        try OffscreenCheck.require(openProject.version == 3 && openReadback == openProject,
                                   "retain the version 3 checkpoint for the open membrane")
        try OffscreenCheck.require(scene.setImportedAirChamberSealed(true, for: id), "seal the held scene at its current volume")
        let openAir = try OffscreenCheck.value(scene.importedAirState(for: id), "read the original open cavity volume at sealing")
        try OffscreenCheck.require(abs(openAir.gaugePressure) < 1e-8 && scene.importedMembraneSurfaces[id] == openSurface,
                                   "seal at ambient pressure without changing the held geometry")
        let open = sample(openAir, surface: openSurface, rest: mesh, farIndex: farIndex)

        try await scene.open(ready)
        try OffscreenCheck.require(scene.setImportedAirChamberSealed(true, for: id), "explicitly seal the same chamber at rest")
        let rest = try OffscreenCheck.value(scene.importedAirState(for: id), "connect the closed inner wall to the pressure state")
        let charge = try OffscreenCheck.value(rest.chargeVolume, "retain the amount of trapped air")
        try OffscreenCheck.require(abs(rest.referenceVolume - 45.573562691e-6) < 2e-12 && rest.volume == charge &&
                                   rest.gaugePressure == 0 && scene.importedMembraneSurfaces[id] == nil,
                                   "bind to the measured r866 volume without inflating its rest shape")
        holdPress(in: scene, id: toolID)
        let sealedSurface = try OffscreenCheck.value(scene.importedMembraneSurfaces[id], "produce live sealed geometry under the same broad press")
        let sealedAir = try OffscreenCheck.value(scene.importedAirState(for: id), "read held air state")
        let sealed = sample(sealedAir, surface: sealedSurface, rest: mesh, farIndex: farIndex)
        try OffscreenCheck.require(openAir.volume < sealedAir.volume && sealedAir.volume < charge && sealedAir.gaugePressure > 0 &&
                                   sealed.outwardFarMM > open.outwardFarMM && scene.workspaceObject(id)?.position == centre,
                                   "partition lost volume into real far-wall motion and finite compression while the centre stays fixed")
        try writePositions(sealedSurface, to: output.appendingPathComponent("sealed-held-positions.bin"))
        let sealedFrame = try await render(scene, id: id, toolID: toolID, output: output, filename: "sealed-held.png")
        let farOutlineExtension = Self.outlineExtension(open: openFrame, sealed: sealedFrame)
        try OffscreenCheck.require(farOutlineExtension > 0, "show the far boundary moving outward in the unchanged product camera")

        let editedToolPosition = toolPosition(x: heldX + 0.0003)
        scene.setPosition(editedToolPosition, for: toolID)
        scene.advance(by: 4 * step)
        try OffscreenCheck.require(scene.isPaused && scene.importedMembraneSurfaces[id] == sealedSurface &&
                                   scene.importedAirState(for: id) == sealedAir &&
                                   scene.workspaceObject(toolID)?.position == editedToolPosition,
                                   "edit the held tool pose while freezing geometry and air state")
        let saved = try scene.makeDocument(includingCheckpoint: true)
        let savedFile = output.appendingPathComponent("sealed-held.balloonbox.json")
        try saved.write(to: savedFile)
        try OffscreenCheck.require(saved.version == 4, "store active gas state in the version 4 project checkpoint")
        scene.isPaused = false
        scene.advance(by: step)
        scene.isPaused = true
        let next = try scene.makeDocument(includingCheckpoint: true)
        let nextSurface = scene.importedMembraneSurfaces[id]
        let nextAir = scene.importedAirState(for: id)

        try await scene.open(SceneDocument.read(from: savedFile))
        try OffscreenCheck.require(scene.isPaused && scene.importedAirChamberIsSealed(for: id) &&
                                   scene.importedMembraneSurfaces[id] == sealedSurface && scene.importedAirState(for: id) == sealedAir &&
                                   scene.workspaceObject(toolID)?.position == editedToolPosition,
                                   "reconstruct the exact held state and the edited press pose from disk")
        scene.isPaused = false
        scene.advance(by: step)
        scene.isPaused = true
        let resumed = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(resumed.checkpoint == next.checkpoint && scene.importedMembraneSurfaces[id] == nextSurface &&
                                   scene.importedAirState(for: id) == nextAir,
                                   "resume to the same next gas and membrane solution")
        scene.setPosition(toolPosition(x: startX), for: toolID)
        scene.isPaused = false
        for _ in 0..<96 { scene.advance(by: step) }
        scene.isPaused = true
        let released = try OffscreenCheck.value(scene.importedAirState(for: id), "retain the same trapped air after releasing the press")
        try OffscreenCheck.require(abs(released.volume - charge) < 1e-10 && abs(released.gaugePressure) < 1 &&
                                   scene.workspaceObject(id)?.position == centre,
                                   "rebound towards the sealed equilibrium with the fixed centre")

        let report = Report(referenceVolumeML: rest.referenceVolume * 1e6, chargedVolumeML: charge * 1e6,
                            open: open, sealed: sealed, farOutlineExtensionPixels: farOutlineExtension,
                            fixedCentreAndPausedEditing: true, openCheckpointVersion: openProject.version,
                            sealedCheckpointVersion: saved.version, exactResume: true,
                            releasedVolumeML: released.volume * 1e6, releasedGaugePressureKPa: released.gaugePressure / 1e3)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("donut-air-chamber.json"), options: .atomic)
        print("Donut air chamber: open \(open.volumeML) mL, sealed \(sealed.volumeML) mL, far outline +\(farOutlineExtension) px")
    }

    private static func toolPosition(x: Float) -> SIMD3<Float> { centre + [x, 0.012002505, 0] }

    private static func holdPress(in scene: SceneState, id: UUID) {
        scene.isPaused = false
        for tick in 1...20 {
            scene.setPosition(toolPosition(x: startX + (heldX - startX) * Float(tick) / 20), for: id)
            scene.advance(by: step)
        }
        for _ in 0..<52 { scene.advance(by: step) }
        scene.isPaused = true
    }

    private static func object(_ id: UUID, in scene: SceneState) throws -> SceneObject {
        try OffscreenCheck.value(scene.workspaceObject(id), "read the imported object")
    }

    private static func sample(_ air: ImportedLocalMembrane.AirState, surface: ImportedMembraneSurface,
                               rest: PhotoMesh, farIndex: Int) -> Sample {
        let original = rest.positions[farIndex]
        let actual = surface.edits.first { $0.index == farIndex }?.position ?? original
        return Sample(volumeML: air.volume * 1e6, gaugePressureKPa: air.gaugePressure / 1e3,
                      pressOnlyVolumeML: air.pressOnlyVolume * 1e6, outwardFarMM: (original.x - actual.x) * 1e3,
                      localPressMM: surface.amplitude * 1e3, editedVertices: surface.edits.count)
    }

    private static func writePositions(_ surface: ImportedMembraneSurface, to url: URL) throws {
        var words: [UInt32] = []
        words.reserveCapacity(surface.edits.count * 4)
        for vertex in surface.edits.sorted(by: { $0.index < $1.index }) {
            words.append(UInt32(vertex.index).littleEndian)
            words.append(vertex.position.x.bitPattern.littleEndian)
            words.append(vertex.position.y.bitPattern.littleEndian)
            words.append(vertex.position.z.bitPattern.littleEndian)
        }
        try words.withUnsafeBytes { try Data($0).write(to: url, options: .atomic) }
    }

    private static func render(_ scene: SceneState, id: UUID, toolID: UUID, output: URL, filename: String) async throws -> RGBAImage {
        let photo = PhotoBackground()
        photo.presentScene(camera: scene.editorCamera)
        let frame = try await photo.render(objects: [object(id, in: scene), object(toolID, in: scene)],
                                           longestEdge: 960, workspaceCamera: scene.editorCamera,
                                           importedMembranes: scene.importedMembraneSurfaces)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the actual press and deformed Donut in the product camera")
        try PhotoExportSnapshot(frame: frame).writePNG(to: output.appendingPathComponent(filename))
        return try RGBAImage(frame.image)
    }

    private static func outlineExtension(open: RGBAImage, sealed: RGBAImage) -> Int {
        let background = open[0]
        let halfWidth = open.width / 2
        return (0..<open.height).reduce(0) { peak, row in
            let start = row * open.width
            let window = 0..<halfWidth
            guard let openX = window.first(where: { open[start + $0] != background }),
                  let sealedX = window.first(where: { sealed[start + $0] != background }) else { return peak }
            return max(peak, openX - sealedX)
        }
    }
}
