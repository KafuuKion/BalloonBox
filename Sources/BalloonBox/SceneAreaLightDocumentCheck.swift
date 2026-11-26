import Foundation
import Metal

@MainActor
enum SceneAreaLightDocumentCheck {
    private static let area = PhotoKeyLightArea(diameter: 0.085, distance: 0.28)
    private static let hard = PhotoKeyLightArea(diameter: 0, distance: area.distance)
    private static let modelFingerprint = "2613a7c0cd087e09f5f7c85eeb18eb94c51bcb67e53bb79821312b8b54a3fc4e"

    private struct Frame: Codable, Equatable {
        let pngSHA256: String
        let shadowSamples: Int
        let partialShadowSamples: Int
    }

    private struct Saved: Codable {
        let process: Int32
        let photoPath: String
        let photoSHA256: String
        let projectSHA256: String
        let objectID: UUID
        let area: PhotoKeyLightArea
        let frame: Frame
        let hardFrame: Frame
    }

    private struct Reopened: Encodable {
        let writerProcess: Int32
        let readerProcess: Int32
        let photoSHA256: String
        let area: PhotoKeyLightArea
        let frame: Frame
        let legacyFrame: Frame
    }

    private struct Rejected: Encodable {
        let readerProcess: Int32
        let originalPhotoSHA256: String
        let wrongPhotoSHA256: String
        let activeArea: PhotoKeyLightArea
        let retainedProjectSHA256: String
    }

    static func save(model: URL, photo: URL, project: URL, output: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let modelSHA256 = try await SceneDocument.Resource.fingerprint(of: model)
        try OffscreenCheck.require(modelSHA256 == modelFingerprint, "use the exact source Round P USDZ")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let photoSHA256 = try await SceneDocument.Resource.fingerprint(of: photo)

        let scene = SceneState()
        scene.isPaused = true
        let objectID = try await scene.importModel(from: model)
        let object = try OffscreenCheck.value(scene.workspaceObject(objectID), "load Round P")
        guard case .imported(let mesh) = object.kind else { throw OffscreenCheck(step: "use the imported mesh") }
        let triangles = mesh.photoParts().parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(triangles == 279_112, "retain all 279,112 Round P triangles")
        scene.setPosition([0, object.size.y / 2, 0], for: objectID)
        let camera = WorkspaceCamera(focus: [0, object.size.y * 0.47, 0], yaw: 0, tilt: 0.62, distance: 0.242)
        let photography = PhotoBackground()
        try await photography.load(from: photo, camera: camera)
        photography.setPhotorealistic(true)
        let receiver = try OffscreenCheck.value(PhotoShadowReceiver(first: [0.08, 0.17], second: [0.985, 0.98], height: -0.001),
                                                "construct the calibrated floor region")
        try OffscreenCheck.require(photography.setShadowReceiver(receiver) && photography.setKeyLightArea(hard),
                                   "apply the receiver and a manual distance at zero diameter")
        let dormant = try photography.makeDocumentPhotography()?.lighting
        try OffscreenCheck.require(dormant?.enabled == false && dormant?.keyLightArea == hard,
                                   "preserve a manual distance even with lighting disabled and zero diameter")
        photography.setPhotoLightingEnabled(true)
        let hardFrame = try await render(scene, photography, to: output.appendingPathComponent("area-project-hard.png"))
        try OffscreenCheck.require(photography.setKeyLightArea(area), "set the finite disk")
        let frame = try await render(scene, photography, to: output.appendingPathComponent("area-project-before.png"))
        try OffscreenCheck.require(frame.partialShadowSamples > 0 && hardFrame.partialShadowSamples == 0 && frame.pngSHA256 != hardFrame.pngSHA256,
                                   "the saved scene has visible area penumbra rather than a hard shadow")

        let document = try scene.makeProjectDocument(photography: photography)
        let saved = try OffscreenCheck.value(document.photography, "capture the calibrated photo")
        let path = try saved.resource.resolve().resolvingSymlinksInPath().path
        try OffscreenCheck.require(document.checkpoint != nil && saved.resource.sha256 == photoSHA256 &&
                                   path == photo.resolvingSymlinksInPath().path && saved.lighting?.keyLightArea == area,
                                   "store area, original photo reference, and existing project checkpoint together")
        try document.write(to: project)
        let projectSHA256 = try await SceneDocument.Resource.fingerprint(of: project)
        let receipt = Saved(process: ProcessInfo.processInfo.processIdentifier, photoPath: path,
                            photoSHA256: photoSHA256, projectSHA256: projectSHA256, objectID: objectID,
                            area: area, frame: frame, hardFrame: hardFrame)
        try write(receipt, to: output.appendingPathComponent("area-project-save.json"))
        print("Saved the Round P area-light project with \(frame.partialShadowSamples) penumbra samples")
    }

    static func reopen(project: URL, output: URL, wrongPhoto: Bool) async throws {
        let original = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: output.appendingPathComponent("area-project-save.json")))
        let pid = ProcessInfo.processInfo.processIdentifier
        let projectSHA256 = try await SceneDocument.Resource.fingerprint(of: project)
        try OffscreenCheck.require(pid != original.process && projectSHA256 == original.projectSHA256,
                                   "reopen the exact saved file in a different process")
        let document = try SceneDocument.read(from: project)
        let stored = try OffscreenCheck.value(document.photography, "read the saved photography")
        let resource = try stored.resource.resolve()
        let hash = try await SceneDocument.Resource.fingerprint(of: resource)
        try OffscreenCheck.require(resource.resolvingSymlinksInPath().path == original.photoPath &&
                                   stored.resource.sha256 == original.photoSHA256 && stored.lighting?.keyLightArea == original.area,
                                   "keep the same original photo reference and stored area")

        let scene = SceneState()
        let photography = PhotoBackground()
        photography.setKeyLightArea(.init(diameter: 0.02, distance: 0.4))
        let photo = try await PhotoBackground.prepareDocumentPhotography(stored)
        try await scene.open(document)
        photography.applyDocumentPhotography(photo, workspaceCamera: scene.editorCamera,
                                              configuration: document.checkpoint?.photoConfiguration)
        try OffscreenCheck.require(scene.workspaceObject(original.objectID) != nil, "restore the original Round P object")
        if wrongPhoto {
            try OffscreenCheck.require(hash != original.photoSHA256 && photography.photo == nil && photography.keyLightArea == .init() &&
                                       !photography.usesPhotoLighting && photography.unavailableDocumentPhotography == stored,
                                       "withhold the saved area and lighting when a readable replacement has the wrong hash")
            let kept = try scene.makeProjectDocument(photography: photography)
            try OffscreenCheck.require(kept.photography == stored, "resaving retains the calibrated original photo reference")
            let retained = output.appendingPathComponent("area-project-rejected-copy.balloonbox.json")
            try kept.write(to: retained)
            let retainedHash = try await SceneDocument.Resource.fingerprint(of: retained)
            try write(Rejected(readerProcess: pid, originalPhotoSHA256: original.photoSHA256, wrongPhotoSHA256: hash,
                               activeArea: photography.keyLightArea, retainedProjectSHA256: retainedHash),
                      to: output.appendingPathComponent("area-project-wrong-photo.json"))
            print("Rejected the replacement photo and retained the original calibrated reference")
            return
        }

        try OffscreenCheck.require(hash == original.photoSHA256 && photography.keyLightArea == original.area && photography.usesPhotoLighting &&
                                   photography.camera == stored.camera.value && photography.shadowReceiver != nil,
                                   "restore the exact disk on the registered original photo")
        let frame = try await render(scene, photography, to: output.appendingPathComponent("area-project-reopened.png"))
        try OffscreenCheck.require(frame == original.frame && frame.partialShadowSamples > 0,
                                   "the independent process restores the same rendered penumbra and PNG")

        let legacy = try olderDocument(from: project)
        let legacyBackground = try await PhotoBackground.prepareDocumentPhotography(legacy.photography)
        photography.applyDocumentPhotography(legacyBackground, workspaceCamera: scene.editorCamera,
                                              configuration: legacy.checkpoint?.photoConfiguration)
        try OffscreenCheck.require(photography.keyLightArea == .init(), "an older document without area restores the legacy default")
        let legacyFrame = try await render(scene, photography, to: output.appendingPathComponent("area-project-legacy.png"))
        try OffscreenCheck.require(legacyFrame == original.hardFrame, "an older project renders the same directional shadow")
        try write(Reopened(writerProcess: original.process, readerProcess: pid, photoSHA256: hash, area: original.area,
                           frame: frame, legacyFrame: legacyFrame), to: output.appendingPathComponent("area-project-reopened.json"))
        print("Restored \(frame.partialShadowSamples) penumbra samples in process \(pid); legacy hard output also matched")
    }

    private static func render(_ scene: SceneState, _ photography: PhotoBackground, to url: URL) async throws -> Frame {
        let frame = try await photography.render(objects: scene.objects, mode: photography.renderMode,
                                                  captureEvidence: true, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render all original mesh parts")
        let rays = try OffscreenCheck.value(frame.transmission, "read the registered receiver rays")
        let shadows = rays.rays.values.compactMap(\.receiverShadow)
        let partial = shadows.count { shadow in
            guard let area = shadow.directLight.area else { return false }
            return area.occludedSamples > 0 && area.occludedSamples < area.sampleCount
        }
        try PhotoExportSnapshot(frame: frame).writePNG(to: url)
        return Frame(pngSHA256: try await SceneDocument.Resource.fingerprint(of: url), shadowSamples: shadows.count,
                     partialShadowSamples: partial)
    }

    private static func olderDocument(from project: URL) throws -> SceneDocument {
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: project))
        var json = try OffscreenCheck.value(raw as? [String: Any], "read the scene JSON object")
        var photo = try OffscreenCheck.value(json["photography"] as? [String: Any], "read the photo JSON object")
        var lighting = try OffscreenCheck.value(photo["lighting"] as? [String: Any], "read the lighting JSON object")
        lighting.removeValue(forKey: "keyLightArea")
        photo["lighting"] = lighting
        json["photography"] = photo
        return try JSONDecoder().decode(SceneDocument.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private static func write(_ record: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: url, options: .atomic)
    }
}
