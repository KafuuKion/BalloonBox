import CryptoKit
import Foundation

@MainActor
enum SceneDocumentCheck {
    private static let heartSHA256 = "0630bc3eb36967ec4b4d719177d44dae5972a68db6ce1783ee39f1ca87647a91"

    private struct Placement: Codable, Equatable {
        let id: UUID
        let name: String
        let role: String
        let position: SIMD3<Float>
        let rotationDegrees: SIMD3<Float>
        let size: SIMD3<Float>
        let fixed: Bool
        let photographySet: Bool

        init(_ object: SceneObject) {
            id = object.id
            name = object.name
            role = switch object.kind {
            case .balloon: "built-in balloon"
            case .sphere: "sphere"
            case .box: "box"
            case .imported: object.isBalloon ? "imported balloon" : "imported prop"
            case .vrm: "VRM"
            }
            position = object.position
            rotationDegrees = object.rotationDegrees
            size = object.size
            fixed = object.fixed
            photographySet = object.isPhotographySet
        }
    }

    private struct Camera: Codable, Equatable {
        let focus: SIMD3<Float>
        let yaw: Float
        let tilt: Float
        let distance: Float

        init(_ camera: WorkspaceCamera) {
            focus = camera.focus
            yaw = camera.yaw
            tilt = camera.tilt
            distance = camera.distance
        }
    }

    private struct Preview: Codable, Equatable {
        let width: Int
        let height: Int
        let pixelSHA256: String

        init(_ pixels: RGBAImage) {
            width = pixels.width
            height = pixels.height
            pixelSHA256 = SceneDocumentCheck.sha256(Data(pixels.bytes))
        }
    }

    private struct SaveReceipt: Codable {
        let writerPID: Int32
        let sceneBytes: Int
        let sceneSHA256: String
        let assetBytes: Int
        let assetSHA256: String
        let heartID: UUID
        let freeBalloonID: UUID
        let objects: [Placement]
        let camera: Camera
        let preview: Preview
        let previewWithoutHeart: Preview
        let heartChangedPixels: Int
    }

    private struct ReopenReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let camera: Camera
        let objects: [Placement]
        let selectedID: UUID?
        let paused: Bool
        let unavailableResources: Int
        let preview: Preview
        let retainedMissingEntryOnSave: Bool?
        let fixedBalloonEdit: SIMD3<Float>?
        let freeBalloonDropMetres: Float?
    }

    static func save(asset: URL, sceneFile: URL, outputDirectory: URL) async throws {
        let source = try Data(contentsOf: asset, options: .mappedIfSafe)
        let assetHash = sha256(source)
        try OffscreenCheck.require(assetHash == heartSHA256, "use the exact Heart Normal #2 fixture")
        let scene = SceneState()
        scene.isPaused = true
        let freeBalloon = try OffscreenCheck.value(scene.selectedObject, "default balloon")
        scene.setPosition([-0.48, 1.35, 0], for: freeBalloon.id)
        scene.setRotation([5, 13, -2], for: freeBalloon.id)
        scene.setFixed(false, for: freeBalloon.id)
        let sphere = scene.add(.sphere)
        scene.setPosition([0.72, 0.48, -0.13], for: sphere)
        let box = scene.add(.box)
        scene.setPosition([-0.73, 0.36, -0.23], for: box)
        scene.setRotation([0, 27, 0], for: box)
        let heart = try await scene.importModel(from: asset, asBalloon: true)
        scene.setPosition([0.45, 1.24, 0.02], for: heart)
        scene.setRotation([-6, 19, 8], for: heart)
        scene.setViewCamera(WorkspaceCamera(focus: [0, 0.93, -0.07], yaw: -0.12, tilt: 0.14, distance: 2.65))
        try OffscreenCheck.require(scene.selectedObject?.id == heart, "the imported Heart remains selected")
        try verifyHeart(try OffscreenCheck.value(scene.selectedObject, "exact imported Heart"))

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try scene.makeDocument().write(to: sceneFile)
        let saved = try Data(contentsOf: sceneFile)
        try OffscreenCheck.require(saved.count < source.count, "the scene file contains a reference to the larger asset")
        let full = try await render(scene, objects: scene.objects, to: outputDirectory.appendingPathComponent("scene-before.png"))
        let withoutHeart = try await render(scene, objects: scene.objects.filter { $0.id != heart })
        let changed = (0..<(full.width * full.height)).count { full[$0] != withoutHeart[$0] }
        try OffscreenCheck.require(changed > 0, "the source Heart is visible in the saved composition")

        let receipt = SaveReceipt(writerPID: ProcessInfo.processInfo.processIdentifier, sceneBytes: saved.count,
                                  sceneSHA256: sha256(saved), assetBytes: source.count, assetSHA256: assetHash, heartID: heart,
                                  freeBalloonID: freeBalloon.id, objects: scene.objects.map(Placement.init),
                                  camera: Camera(scene.editorCamera), preview: Preview(full),
                                  previewWithoutHeart: Preview(withoutHeart), heartChangedPixels: changed)
        try write(receipt, to: outputDirectory.appendingPathComponent("scene-save.json"))
        print("Saved \(receipt.objects.count) objects in \(saved.count) bytes; Heart changes \(changed) preview pixels")
    }

    static func reopen(sceneFile: URL, outputDirectory: URL, expectMissing: Bool) async throws {
        let data = try Data(contentsOf: outputDirectory.appendingPathComponent("scene-save.json"))
        let saved = try JSONDecoder().decode(SaveReceipt.self, from: data)
        let pid = ProcessInfo.processInfo.processIdentifier
        try OffscreenCheck.require(pid != saved.writerPID, "the scene reopened in another process")
        let unchangedFile = try Data(contentsOf: sceneFile)
        try OffscreenCheck.require(sha256(unchangedFile) == saved.sceneSHA256, "reopen reads the same saved scene")

        let document = try SceneDocument.read(from: sceneFile)
        let scene = SceneState()
        try await scene.open(document)
        let restored = scene.objects.map(Placement.init)
        let expected = expectMissing ? saved.objects.filter { $0.id != saved.heartID } : saved.objects
        let selectedID = scene.selectedObject?.id
        let paused = scene.isPaused
        let missing = scene.unavailableResources.count
        let camera = Camera(scene.editorCamera)
        try OffscreenCheck.require(restored == expected && camera == saved.camera && paused,
                                   "restore expected object identities, roles, placement, pinning, camera and pause")
        try OffscreenCheck.require(missing == (expectMissing ? 1 : 0), "the missing asset status matches this run")

        let stem = expectMissing ? "scene-resource-missing" : "scene-reopened"
        let pixels = try await render(scene, objects: scene.objects, to: outputDirectory.appendingPathComponent(stem + ".png"))
        let preview = Preview(pixels)
        try OffscreenCheck.require(preview == (expectMissing ? saved.previewWithoutHeart : saved.preview),
                                   "reopened composition matches every pixel of the saved reference")

        var retainedMissing: Bool?
        var edited: SIMD3<Float>?
        var drop: Float?
        if expectMissing {
            try OffscreenCheck.require(selectedID != saved.heartID, "the unavailable Heart is not an editable live selection")
            let destination = outputDirectory.appendingPathComponent("scene-resource-retained.balloonbox.json")
            try scene.makeDocument().write(to: destination)
            let resaved = try SceneDocument.read(from: destination)
            let original = try OffscreenCheck.value(document.objects.first { $0.id == saved.heartID }, "missing source record")
            let retained = try OffscreenCheck.value(resaved.objects.first { $0.id == saved.heartID }, "retained source record")
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let recordPreserved = try encoder.encode(original) == encoder.encode(retained)
            try OffscreenCheck.require(Set(resaved.objects.map(\.id)) == Set(document.objects.map(\.id)) &&
                                       recordPreserved,
                                       "saving with a missing resource preserves its original record and every other object")
            retainedMissing = true
        } else {
            try OffscreenCheck.require(selectedID == saved.heartID, "the original Heart selection is restored")
            let heart = try OffscreenCheck.value(scene.selectedObject, "restored Heart selection")
            try verifyHeart(heart)
            let freeBalloon = try OffscreenCheck.value(scene.workspaceObject(saved.freeBalloonID), "restored free balloon")
            let position = heart.position + SIMD3<Float>(0.13, 0.06, -0.03)
            scene.setPosition(position, for: heart.id)
            scene.advance(by: 0.1)
            try OffscreenCheck.require(scene.workspaceObject(heart.id)?.position == position &&
                                       scene.workspaceObject(freeBalloon.id)?.position == freeBalloon.position,
                                       "the reopened scene remains editable while physics is paused")
            scene.isPaused = false
            scene.advance(by: 0.12)
            let released = try OffscreenCheck.value(scene.workspaceObject(freeBalloon.id), "free balloon after resuming")
            try OffscreenCheck.require(released.position.y < freeBalloon.position.y &&
                                       scene.workspaceObject(heart.id)?.position == position,
                                       "resuming drops the free balloon while the edited Heart stays fixed")
            edited = position
            drop = freeBalloon.position.y - released.position.y
        }

        let receipt = ReopenReceipt(readerPID: pid, writerPID: saved.writerPID, camera: camera, objects: restored,
                                    selectedID: selectedID, paused: paused, unavailableResources: missing,
                                    preview: preview, retainedMissingEntryOnSave: retainedMissing,
                                    fixedBalloonEdit: edited, freeBalloonDropMetres: drop)
        try write(receipt, to: outputDirectory.appendingPathComponent(stem + ".json"))
        print("Reopened \(expected.count) objects in process \(pid), missing \(missing), exact preview pixels")
    }

    private static func verifyHeart(_ object: SceneObject) throws {
        guard case .imported(let model) = object.kind else { throw OffscreenCheck(step: "Heart retains its imported geometry") }
        let geometry = model.photoParts()
        let vertices = geometry.parts.reduce(0) { $0 + $1.mesh.positions.count }
        let triangles = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(object.isBalloon && object.fixed && object.size == model.size &&
                                   !geometry.isIncomplete && vertices == 370_690 && triangles == 741_376,
                                   "the fixed Heart retains its complete native mesh and metre-scale dimensions")
    }

    private static func render(_ scene: SceneState, objects: [SceneObject], to url: URL? = nil) async throws -> RGBAImage {
        let photo = PhotoBackground()
        photo.presentScene(camera: scene.editorCamera)
        let frame = try await photo.render(objects: objects, longestEdge: 241, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "all present models render")
        if let url { try PhotoExportSnapshot(frame: frame).writePNG(to: url) }
        return try RGBAImage(frame.image)
    }

    private static func write<T: Encodable>(_ receipt: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: url, options: .atomic)
    }

    nonisolated private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
