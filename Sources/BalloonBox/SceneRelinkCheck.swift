import CryptoKit
import Foundation

@MainActor
enum SceneRelinkCheck {
    private static let heartSHA256 = "0630bc3eb36967ec4b4d719177d44dae5972a68db6ce1783ee39f1ca87647a91"

    private struct Preview: Codable, Equatable {
        let width: Int
        let height: Int
        let pixelSHA256: String
    }

    private struct SourceReceipt: Decodable {
        let writerPID: Int32
        let sceneSHA256: String
        let assetSHA256: String
        let heartID: UUID
        let preview: Preview
        let previewWithoutHeart: Preview
    }

    private struct RelinkReceipt: Codable {
        let sourceWriterPID: Int32
        let relinkPID: Int32
        let documentSHA256: String
        let heartID: UUID
        let assetSHA256: String
        let wrongAssetSHA256: String
        let replacementPath: String
        let heartSlot: Int
        let otherImportedID: UUID
        let missingObjects: Int
        let restoredObjects: Int
        let position: SIMD3<Float>
        let rotationDegrees: SIMD3<Float>
        let fixed: Bool
        let selectedID: UUID?
        let missingPreview: Preview
        let restoredPreview: Preview
        let sameNameRejected: Bool
        let legacyRequiredConfirmation: Bool
        let legacyAdoptedFingerprint: Bool
    }

    private struct ReopenReceipt: Encodable {
        let readerPID: Int32
        let relinkPID: Int32
        let heartID: UUID
        let restoredObjects: Int
        let selectedID: UUID?
        let assetSHA256: String
        let replacementPath: String
        let preview: Preview
    }

    static func relink(sceneFile: URL, wrongURL: URL, replacementURL: URL, outputDirectory: URL) async throws {
        let before = try read(SourceReceipt.self, from: outputDirectory.appendingPathComponent("scene-save.json"))
        let pid = ProcessInfo.processInfo.processIdentifier
        try OffscreenCheck.require(pid != before.writerPID, "the relink uses a separate process")
        let originalBytes = try Data(contentsOf: sceneFile)
        try OffscreenCheck.require(digest(originalBytes) == before.sceneSHA256, "relink starts from the signed save receipt")
        let sourceDocument = try SceneDocument.read(from: sceneFile)
        let heart = try record(before.heartID, in: sourceDocument)
        let resource = try OffscreenCheck.value(heart.resource, "source Heart resource")
        let originalPath = try canonical(resource.resolve())
        let replacementPath = canonical(replacementURL)
        let selectedBytes = try Data(contentsOf: replacementURL, options: .mappedIfSafe)
        let wrongHash = try digest(Data(contentsOf: wrongURL, options: .mappedIfSafe))
        try OffscreenCheck.require(resource.sha256 == heartSHA256 && before.assetSHA256 == heartSHA256 &&
                                   digest(selectedBytes) == heartSHA256 && replacementPath != originalPath,
                                   "the original and the rebuilt asset use the exact Heart fingerprint at different paths")
        try OffscreenCheck.require(wrongURL.lastPathComponent == resource.filename && wrongHash != heartSHA256,
                                   "the wrong candidate has the original filename but different bytes")
        // Give the target a nonterminal slot and keep another local reference well outside the camera.
        let witnessScene = SceneState()
        let otherImportedID = try await witnessScene.importModel(from: wrongURL)
        witnessScene.setPosition([100, 0.5, -1], for: otherImportedID)
        let otherImported = try record(otherImportedID, in: witnessScene.makeDocument())
        try OffscreenCheck.require(otherImported.resource?.sha256 == wrongHash, "the wrong candidate is a valid independent USDZ source")
        let heartSlot = 1
        var ordered = sourceDocument.objects.filter { $0.id != heart.id }
        try OffscreenCheck.require(!ordered.isEmpty, "the source fixture has an object before Heart")
        ordered.insert(heart, at: heartSlot)
        ordered.append(otherImported)
        let original = SceneDocument(objects: ordered, selectedID: sourceDocument.selectedID, isPaused: sourceDocument.isPaused,
                                     camera: sourceDocument.camera)

        let scene = SceneState()
        try await scene.open(original)
        let availableBefore = scene.objects
        let missing = scene.unavailableResources.count
        try OffscreenCheck.require(scene.unavailableResources == [heart] &&
                                   availableBefore.map(\.id) == original.objects.filter { $0.id != heart.id }.map(\.id),
                                   "the missing Heart retains its original record and all other objects open")
        let missingPreview = try await render(scene, to: outputDirectory.appendingPathComponent("scene-relink-missing.png"))
        try OffscreenCheck.require(missingPreview == before.previewWithoutHeart, "missing scene matches the original camera without Heart")

        for allowUnverified in [false, true] {
            do {
                try await scene.relinkResource(id: heart.id, to: wrongURL, allowUnverified: allowUnverified)
                throw OffscreenCheck(step: "reject a same-name candidate with a different known fingerprint")
            } catch SceneDocument.DocumentError.identityMismatch {
                let afterRejection = try scene.makeDocument()
                try OffscreenCheck.require(afterRejection == original && scene.objects == availableBefore &&
                                           scene.unavailableResources == [heart],
                                           "rejection leaves the object record, placement, and other objects unchanged")
            }
        }

        try await scene.relinkResource(id: heart.id, to: replacementURL)
        let updated = try verifyRelink(scene, original: original, heart: heart, replacementPath: replacementPath)
        try OffscreenCheck.require(scene.objects.filter { $0.id != heart.id } == availableBefore,
                                   "the verified relink preserves the other live objects")
        let restoredPreview = try await render(scene, to: outputDirectory.appendingPathComponent("scene-relinked.png"))
        try OffscreenCheck.require(restoredPreview == before.preview, "verified relink restores the original composition pixel for pixel")
        let linkedDocument = outputDirectory.appendingPathComponent("scene-relinked.balloonbox.json")
        try updated.write(to: linkedDocument)
        let documentSHA256 = try digest(Data(contentsOf: linkedDocument))

        let legacy = try legacyDocument(from: originalBytes, heartID: heart.id)
        let oldHeart = try record(heart.id, in: legacy)
        let legacyScene = SceneState()
        try await legacyScene.open(legacy)
        try OffscreenCheck.require(oldHeart.resource?.sha256 == nil && legacyScene.unavailableResources == [oldHeart],
                                   "version-1 records without a digest remain readable and retain the missing object")
        do {
            try await legacyScene.relinkResource(id: heart.id, to: replacementURL)
            throw OffscreenCheck(step: "a legacy scene must explicitly confirm the unknown identity")
        } catch SceneDocument.DocumentError.identityUnverified {
            let retainedLegacy = try legacyScene.makeDocument()
            try OffscreenCheck.require(retainedLegacy == legacy, "declining unverified association preserves the legacy source record")
        }
        try await legacyScene.relinkResource(id: heart.id, to: replacementURL, allowUnverified: true)
        let upgraded = try verifyRelink(legacyScene, original: legacy, heart: oldHeart, replacementPath: replacementPath)
        try upgraded.write(to: outputDirectory.appendingPathComponent("scene-relinked-legacy.balloonbox.json"))

        let receipt = RelinkReceipt(sourceWriterPID: before.writerPID, relinkPID: pid, documentSHA256: documentSHA256,
                                    heartID: heart.id, assetSHA256: heartSHA256, wrongAssetSHA256: wrongHash,
                                    replacementPath: replacementPath, heartSlot: heartSlot, otherImportedID: otherImportedID,
                                    missingObjects: missing,
                                    restoredObjects: scene.objects.count, position: heart.position,
                                    rotationDegrees: heart.rotationDegrees, fixed: heart.fixed, selectedID: scene.selection,
                                    missingPreview: missingPreview, restoredPreview: restoredPreview, sameNameRejected: true,
                                    legacyRequiredConfirmation: true, legacyAdoptedFingerprint: true)
        try write(receipt, to: outputDirectory.appendingPathComponent("scene-relink.json"))
        print("Rejected a same-name USDZ, restored Heart \(heart.id), and saved \(scene.objects.count) objects; legacy requires confirmation")
    }

    static func reopen(sceneFile: URL, outputDirectory: URL) async throws {
        let relink = try read(RelinkReceipt.self, from: outputDirectory.appendingPathComponent("scene-relink.json"))
        let pid = ProcessInfo.processInfo.processIdentifier
        try OffscreenCheck.require(pid != relink.relinkPID && pid != relink.sourceWriterPID,
                                   "reopen uses a process independent of both save and relink")
        let data = try Data(contentsOf: sceneFile)
        try OffscreenCheck.require(digest(data) == relink.documentSHA256, "reopen uses the just-saved relink document")
        let document = try SceneDocument.read(from: sceneFile)
        let heart = try record(relink.heartID, in: document)
        let otherImported = try record(relink.otherImportedID, in: document)
        let reference = try OffscreenCheck.value(heart.resource, "reopened Heart reference")
        let path = try canonical(reference.resolve())
        let scene = SceneState()
        try await scene.open(document)
        let restored = try scene.makeDocument()
        try OffscreenCheck.require(scene.unavailableResources.isEmpty && restored == document &&
                                   scene.objects.map(\.id) == document.objects.map(\.id) &&
                                   scene.objects.firstIndex(where: { $0.id == relink.heartID }) == relink.heartSlot &&
                                   scene.objects.count == relink.restoredObjects && scene.selection == relink.selectedID &&
                                   path == relink.replacementPath && reference.sha256 == relink.assetSHA256 &&
                                   heart.position == relink.position && heart.rotationDegrees == relink.rotationDegrees &&
                                   heart.fixed == relink.fixed,
                                   "the new process opens the replacement bookmark with the original object and pose")
        try OffscreenCheck.require(otherImported.resource?.sha256 == relink.wrongAssetSHA256 &&
                                   otherImported.position == [100, 0.5, -1],
                                   "the unrelated import preserves its reference and placement in the new process")
        let preview = try await render(scene, to: outputDirectory.appendingPathComponent("scene-relink-reopened.png"))
        try OffscreenCheck.require(preview == relink.restoredPreview, "the new process reproduces the original camera pixels")
        let receipt = ReopenReceipt(readerPID: pid, relinkPID: relink.relinkPID, heartID: heart.id,
                                    restoredObjects: scene.objects.count, selectedID: scene.selection,
                                    assetSHA256: relink.assetSHA256, replacementPath: path, preview: preview)
        try write(receipt, to: outputDirectory.appendingPathComponent("scene-relink-reopened.json"))
        print("Reopened \(scene.objects.count) objects in process \(pid) with the new bookmark and identical composition")
    }

    private static func verifyRelink(_ scene: SceneState, original: SceneDocument, heart: SceneDocument.Object,
                                     replacementPath: String) throws -> SceneDocument {
        let updated = try scene.makeDocument()
        let recovered = try record(heart.id, in: updated)
        let link = try OffscreenCheck.value(recovered.resource, "relinked Heart resource")
        let loadedPath = try canonical(link.resolve())
        let expected = SceneDocument.Object(id: heart.id, kind: heart.kind, name: heart.name, position: heart.position,
                                            rotationDegrees: heart.rotationDegrees, size: heart.size, fixed: heart.fixed,
                                            isPhotographySet: heart.isPhotographySet, resource: link)
        try OffscreenCheck.require(scene.unavailableResources.isEmpty && link.sha256 == heartSHA256 &&
                                   loadedPath == replacementPath && updated.selectedID == original.selectedID &&
                                   scene.selection == original.selectedID && scene.isPaused == original.isPaused &&
                                   scene.editorCamera == original.camera.value &&
                                   scene.objects.map(\.id) == original.objects.map(\.id) &&
                                   updated.objects == original.objects.map { $0.id == heart.id ? expected : $0 },
                                   "relink preserves original UUID, slot, role, pose, camera, selection, and other references")
        return updated
    }

    private static func legacyDocument(from bytes: Data, heartID: UUID) throws -> SceneDocument {
        guard var json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              var objects = json["objects"] as? [[String: Any]],
              let index = objects.firstIndex(where: { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == heartID }),
              var link = objects[index]["resource"] as? [String: Any],
              link.removeValue(forKey: "sha256") != nil else {
            throw OffscreenCheck(step: "make a legacy fixture with only the optional fingerprint removed")
        }
        objects[index]["resource"] = link
        json["objects"] = objects
        return try JSONDecoder().decode(SceneDocument.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private static func record(_ id: UUID, in document: SceneDocument) throws -> SceneDocument.Object {
        try OffscreenCheck.value(document.objects.first { $0.id == id }, "object \(id) in the scene document")
    }

    private static func render(_ scene: SceneState, to url: URL) async throws -> Preview {
        let photo = PhotoBackground()
        photo.presentScene(camera: scene.editorCamera)
        let frame = try await photo.render(objects: scene.objects, longestEdge: 241, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "all available models render")
        try PhotoExportSnapshot(frame: frame).writePNG(to: url)
        let image = try RGBAImage(frame.image)
        return Preview(width: image.width, height: image.height, pixelSHA256: digest(Data(image.bytes)))
    }

    private static func canonical(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
