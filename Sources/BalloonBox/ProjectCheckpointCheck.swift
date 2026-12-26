#if BALLOONBOX_OFFSCREEN
import CryptoKit
import Foundation
import simd

@MainActor
enum ProjectCheckpointCheck {
    private static let step: Float = 1 / 120
    private static let resumeDelta = step / 2
    private static let center: SIMD3<Float> = [0, 1.3, 0]
    private static let startFace: Float = -0.30
    private static let pressedFace: Float = -0.20
    private static let camera = WorkspaceCamera(focus: [0.3, 1.42, -0.1], yaw: 0.26, tilt: 0.12, distance: 3.4)
    private static let layout = WorkspacePanelActions.Layout(sceneVisible: false, sceneWidth: 224,
                                                              inspectorVisible: true, inspectorWidth: 331)

    private struct Fixtures: Codable {
        let body: UUID
        let shell: UUID
        let platform: UUID
        let avatar: UUID
    }

    private struct Motion: Codable, Equatable {
        let bodyPosition: SIMD3<Float>
        let bodyVelocity: SIMD3<Float>
        let shellFixed: Bool
        let shellCenter: SIMD3<Float>
        let membraneSteps: Int
        let cageVertices: Int
        let cageSHA256: String
        let displayMeshSHA256: String
        let membraneRMSMetres: Double
        let springSteps: Int
        let skinnedHair: [SIMD3<Float>]
    }

    private struct SaveReceipt: Codable {
        let writerPID: Int32
        let sceneSHA256: String
        let fixtures: Fixtures
        let resumeDeltaSeconds: Float
        let savedRemainderSeconds: Float
        let photoConfiguration: SceneDocument.PhotoConfiguration
        let panelLayout: WorkspacePanelActions.Layout
        let platformBaselineOrigin: SIMD3<Double>
        let platformPendingOrigin: SIMD3<Double>
        let rest: Motion
        let paused: Motion
        let referenceNext: Motion
    }

    private struct ReopenReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let sceneSHA256: String
        let fixtures: Fixtures
        let resumeDeltaSeconds: Float
        let savedRemainderSeconds: Float
        let photoConfiguration: SceneDocument.PhotoConfiguration
        let panelLayout: WorkspacePanelActions.Layout
        let paused: Motion
        let next: Motion
    }

    private struct RelinkReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let sceneSHA256: String
        let platformID: UUID
        let isPhotographySet: Bool
        let originalUSDZSHA256: String
        let wrongUSDZSHA256: String
        let relinkedPath: String
        let sceneRemainderSeconds: Float
        let springRemainderSeconds: Double
        let blocked: Motion
        let relinkedPaused: Motion
        let next: Motion
    }

    static func save(modelURL: URL, vrmURL: URL, sceneFile: URL, outputDirectory: URL) async throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let scene = SceneState()
        scene.isPaused = true
        let shell = try OffscreenCheck.value(scene.selectedObject?.id, "the fixed membrane balloon")
        scene.setPosition(center, for: shell)
        let body = scene.add(.balloon)
        scene.setPosition([5, 2, 0], for: body)
        scene.setFixed(false, for: body)
        let platform = try await scene.importModel(from: modelURL)
        let mounted = try OffscreenCheck.value(scene.workspaceObject(platform), "the imported ContactPads workspace object")
        guard case .imported(let model) = mounted.kind else { throw OffscreenCheck(step: "load ContactPads as an imported model") }
        let geometry = model.photoParts()
        try OffscreenCheck.require(!geometry.isIncomplete && geometry.parts.count == 2, "use both complete ContactPads components")
        let tall = try OffscreenCheck.value(geometry.parts.first {
            $0.mesh.positions.allSatisfy { $0.x < 0 }
        }, "the native TallPad mesh")
        let rightFace = try OffscreenCheck.value(tall.mesh.positions.map(\.x).max(), "the TallPad right face")
        try OffscreenCheck.require(abs(rightFace + 0.54) <= 4 * Float.ulpOfOne, "use the original TallPad centered source geometry")
        scene.setPhotographySet(true, for: platform)
        scene.setRotation([6, 0, 0], for: platform)
        func moveFace(_ x: Float) {
            scene.setPosition([x - rightFace, 1.34, -0.22], for: platform)
        }
        moveFace(startFace)
        scene.setExperimentalMembrane(true, for: shell)
        let coverage = scene.importedMembraneCoverage(for: platform)
        try OffscreenCheck.require(coverage.hasSolids && coverage.isComplete, "the live membrane uses imported finite collision geometry")

        try await scene.importVRM(from: vrmURL)
        let avatar = try OffscreenCheck.value(scene.vrm.subject?.id, "the active two-segment spring avatar")
        scene.setPosition([0, 1.5, 0], for: avatar)
        scene.selection = shell
        scene.setViewCamera(camera)
        let photography = PhotoBackground()
        photography.setPhotorealistic(true)
        photography.presentScene(camera: scene.editorCamera)
        photography.setMembraneMaterial(.roundPink, for: platform)
        let panels = WorkspacePanelActions()
        panels.restoreLayout(layout)
        let fixtures = Fixtures(body: body, shell: shell, platform: platform, avatar: avatar)
        let rest = try motion(scene, fixtures: fixtures)
        try OffscreenCheck.require(rest.bodyVelocity == .zero && rest.membraneSteps == 0 &&
                                   rest.membraneRMSMetres == 0 && rest.springSteps == 0,
                                   "start with resting dynamics before the press, fall and hair motion")

        scene.isPaused = false
        func move(from start: Float, to end: Float) {
            for tick in 1...12 {
                moveFace(start + Float(tick) / 12 * (end - start))
                scene.advance(by: step)
            }
        }
        move(from: startFace, to: pressedFace)
        for _ in 0..<12 { scene.advance(by: step) }
        let pressed = try motion(scene, fixtures: fixtures)
        try OffscreenCheck.require(pressed.membraneRMSMetres > 0 &&
                                   pressed.cageSHA256 != rest.cageSHA256 && pressed.displayMeshSHA256 != rest.displayMeshSHA256,
                                   "the original imported platform visibly deforms the fixed balloon")
        move(from: pressedFace, to: startFace)
        scene.advance(by: step)
        let active = try motion(scene, fixtures: fixtures)
        try OffscreenCheck.require(active.bodyVelocity.y < 0 && active.bodyPosition.y < rest.bodyPosition.y &&
                                   active.membraneSteps == 37 && active.membraneRMSMetres > 0 &&
                                   active.cageSHA256 != pressed.cageSHA256 &&
                                   active.springSteps == 37 && active.skinnedHair != rest.skinnedHair,
                                   "capture an actual moving body, rebounding shell and deflected skinned hair")

        scene.advance(by: step * 0.75)
        moveFace(-0.23)
        let pendingPlatform = try OffscreenCheck.value(scene.workspaceObject(platform), "the platform's pending move")
        let pendingOrigin = MembranePose(pendingPlatform).origin
        let paused: Motion
        let remainder: Float
        let photoConfiguration: SceneDocument.PhotoConfiguration
        let baselineOrigin: SIMD3<Double>
        do {
            scene.beginDocumentOperation()
            defer { scene.endDocumentOperation() }
            scene.advance(by: 1)
            paused = try motion(scene, fixtures: fixtures)
            try OffscreenCheck.require(paused == active,
                                       "substep time and an elapsed second during capture leave the displayed state frozen")
            let document = try scene.makeProjectDocument(photography: photography, panelLayout: panels.layout)
            let checkpoint = try OffscreenCheck.value(document.checkpoint, "the whole-project dynamics checkpoint")
            remainder = checkpoint.remainder
            photoConfiguration = try OffscreenCheck.value(checkpoint.photoConfiguration, "the no-background studio configuration")
            let baseline = try OffscreenCheck.value(checkpoint.platforms.first { $0.objectID == platform },
                                                    "the contact platform's last solved pose")
            baselineOrigin = baseline.origin
            try OffscreenCheck.require(remainder > resumeDelta && remainder < step,
                                       "save a live fractional step that matters to the first resumed update")
            try OffscreenCheck.require(baselineOrigin != pendingOrigin && checkpoint.panelLayout == layout,
                                       "save the pending collision pose change and current workspace panel layout")
            try OffscreenCheck.require(document.photography == nil && photoConfiguration.showsPreview &&
                                       photoConfiguration.isPhotorealistic && photoConfiguration.camera.value == camera &&
                                       photoConfiguration.materials == [.init(objectID: platform, value: .roundPink)],
                                       "save the active studio view, camera, and imported object's photography material")
            try document.write(to: sceneFile)
        }
        let sceneHash = try digest(Data(contentsOf: sceneFile))
        try OffscreenCheck.require(!scene.isPaused, "ending capture restores the original running state")
        let next = try resume(scene, fixtures: fixtures, paused: paused)
        let receipt = SaveReceipt(writerPID: ProcessInfo.processInfo.processIdentifier, sceneSHA256: sceneHash,
                                  fixtures: fixtures, resumeDeltaSeconds: resumeDelta, savedRemainderSeconds: remainder,
                                  photoConfiguration: photoConfiguration, panelLayout: layout,
                                  platformBaselineOrigin: baselineOrigin, platformPendingOrigin: pendingOrigin,
                                  rest: rest, paused: paused, referenceNext: next)
        try write(receipt, to: outputDirectory.appendingPathComponent("project-checkpoint-save.json"))
        print("Saved a falling body, rebounding membrane, and active VRM springs; recorded the original branch's first resumed step")
    }

    static func reopen(sceneFile: URL, outputDirectory: URL, expectWrongUSDZ: Bool = false,
                       exactRelinkURL: URL? = nil) async throws {
        let receiptURL = outputDirectory.appendingPathComponent("project-checkpoint-save.json")
        let original = try JSONDecoder().decode(SaveReceipt.self, from: Data(contentsOf: receiptURL))
        let pid = ProcessInfo.processInfo.processIdentifier
        let sceneHash = try digest(Data(contentsOf: sceneFile))
        try OffscreenCheck.require(pid != original.writerPID && sceneHash == original.sceneSHA256,
                                   "reopen the original saved checkpoint in an independent process")
        let document = try SceneDocument.read(from: sceneFile)
        let checkpoint = try OffscreenCheck.value(document.checkpoint, "the decoded checkpoint")
        try OffscreenCheck.require(checkpoint.remainder == original.savedRemainderSeconds &&
                                   resumeDelta == original.resumeDeltaSeconds,
                                   "the saved fractional step and the resumed update are the same")
        let scene = SceneState()
        let photography = PhotoBackground()
        let panels = WorkspacePanelActions()
        let panelLayout = try OffscreenCheck.value(checkpoint.panelLayout, "the saved workspace panel layout")
        do {
            scene.beginDocumentOperation()
            defer { scene.endDocumentOperation() }
            let backdrop = try await PhotoBackground.prepareDocumentPhotography(document.photography)
            try await scene.open(document)
            photography.applyDocumentPhotography(backdrop, workspaceCamera: scene.editorCamera,
                                                 configuration: checkpoint.photoConfiguration)
            panels.restoreLayout(panelLayout)
        }
        let photoConfiguration = photography.makeDocumentConfiguration()
        try OffscreenCheck.require(photoConfiguration == original.photoConfiguration &&
                                   photography.showsPreview && photography.isPhotorealistic &&
                                   photography.photo == nil && photography.camera == camera &&
                                   photography.photoMaterials[original.fixtures.platform] == .preset(.roundPink),
                                   "independently restore the no-background studio and its imported object's material")
        func snapshot() throws -> SceneDocument {
            try scene.makeProjectDocument(photography: photography, panelLayout: panels.layout)
        }
        let saved = try snapshot()
        if expectWrongUSDZ || exactRelinkURL != nil {
            let platform = try OffscreenCheck.value(document.objects.first { $0.id == original.fixtures.platform },
                                                    "the original saved platform")
            let reference = try OffscreenCheck.value(platform.resource, "the platform's original bookmark")
            let resolved = try reference.resolve()
            let actual = try await SceneDocument.Resource.fingerprint(of: resolved)
            try OffscreenCheck.require(actual != reference.sha256 && resolved.lastPathComponent == reference.filename,
                                       "the bookmarked USDZ still resolves to a same-name file with different bytes")
            try OffscreenCheck.require(scene.isPaused && scene.unavailableResources == [platform] &&
                                       scene.workspaceObject(platform.id) == nil && !scene.importedMembraneCoverage(for: platform.id).hasSolids &&
                                       saved.objects == document.objects && saved.checkpoint == document.checkpoint && saved.avatar == document.avatar,
                                       "reject the wrong collision geometry but preserve original reference, configuration, and physics for resave")
            try saved.write(to: outputDirectory.appendingPathComponent("project-checkpoint-retained.balloonbox.json"))
            if let exactRelinkURL {
                try await verifyPhysicalRelink(scene, original: original, record: platform, wrongURL: resolved,
                                               exactURL: exactRelinkURL, outputDirectory: outputDirectory, snapshot: snapshot)
                return
            }
            print("Rejected the same-name USDZ and retained the original collision state and bookmark")
            return
        }
        let platform = try OffscreenCheck.value(scene.workspaceObject(original.fixtures.platform), "the restored contact platform")
        let baseline = checkpoint.platforms.first { $0.objectID == platform.id }
        try OffscreenCheck.require(baseline?.origin == original.platformBaselineOrigin &&
                                   MembranePose(platform).origin == original.platformPendingOrigin &&
                                   panels.layout == original.panelLayout,
                                   "restore the pending collision sweep and project panel state")
        try OffscreenCheck.require(scene.isPaused && saved.objects == document.objects && saved.camera == document.camera &&
                                   saved.checkpoint == document.checkpoint && saved.selectedID == document.selectedID &&
                                   saved.avatar == document.avatar && scene.selection == original.fixtures.shell,
                                   "reopen paused with the complete original checkpoint, workspace objects and selection")
        scene.advance(by: 1)
        let paused = try motion(scene, fixtures: original.fixtures)
        try compare(paused, original.paused, phase: "restored paused state")
        let next = try resume(scene, fixtures: original.fixtures, paused: paused)
        try compare(next, original.referenceNext, phase: "first resumed step")
        let receipt = ReopenReceipt(readerPID: pid, writerPID: original.writerPID, sceneSHA256: sceneHash,
                                    fixtures: original.fixtures, resumeDeltaSeconds: resumeDelta,
                                    savedRemainderSeconds: checkpoint.remainder, photoConfiguration: photoConfiguration,
                                    panelLayout: panelLayout, paused: paused, next: next)
        try write(receipt, to: outputDirectory.appendingPathComponent("project-checkpoint-reopened.json"))
        print("Reopened the checkpoint in process \(pid); the first genuine step matches the original live continuation")
    }

    private static func verifyPhysicalRelink(_ scene: SceneState, original: SaveReceipt, record: SceneDocument.Object,
                                             wrongURL: URL, exactURL: URL, outputDirectory: URL,
                                             snapshot: () throws -> SceneDocument) async throws {
        let frozen = try snapshot()
        let checkpoint = try OffscreenCheck.value(frozen.checkpoint, "the waiting physics checkpoint")
        let springs = try OffscreenCheck.value(frozen.avatar?.springCheckpoint, "the waiting spring history")
        let expectedSHA = try OffscreenCheck.value(record.resource?.sha256, "the original physical USDZ identity")
        let wrongSHA = try await SceneDocument.Resource.fingerprint(of: wrongURL)
        let exactSHA = try await SceneDocument.Resource.fingerprint(of: exactURL)
        let wrongModel = try await ImportedModel.load(from: wrongURL)
        let exactPath = exactURL.standardizedFileURL.resolvingSymlinksInPath()
        try OffscreenCheck.require(wrongSHA != expectedSHA && exactSHA == expectedSHA &&
                                   exactPath != wrongURL.standardizedFileURL.resolvingSymlinksInPath() &&
                                   !wrongModel.photoParts().parts.isEmpty && record.isPhotographySet &&
                                   scene.unavailablePhysicsModels == [record] && checkpoint.remainder > 0 && springs.remainder > 0,
                                   "identify the missing physical platform even when tagged as a photography set")

        // Exercise playback in a separate scene so the exact-relink comparison below
        // still starts at the original checkpoint with untouched spring remainders.
        let running = SceneState()
        try await running.open(frozen)
        running.isPaused = false
        running.advance(by: 1 / 60)
        try OffscreenCheck.require(!running.isPaused && running.unavailablePhysicsModels == [record],
                                   "a missing platform does not stop the other objects")
        let blocked = try motion(scene, fixtures: original.fixtures)
        try compare(blocked, original.paused, phase: "untouched checkpoint before relink")
        do {
            try await scene.relinkResource(id: record.id, to: wrongURL)
            throw OffscreenCheck(step: "reject the genuine same-name USDZ with different bytes")
        } catch SceneDocument.DocumentError.identityMismatch {
            let afterWrongRelink = try snapshot()
            try OffscreenCheck.require(scene.isPaused && scene.unavailablePhysicsModels == [record] && afterWrongRelink == frozen,
                                       "reject the wrong USDZ and retain the original state and unavailable row")
        }

        try await scene.relinkResource(id: record.id, to: exactURL)
        scene.advance(by: 1)
        let relinkedPaused = try motion(scene, fixtures: original.fixtures)
        let relinked = try snapshot()
        let restored = try OffscreenCheck.value(relinked.objects.first { $0.id == record.id }, "restored physical platform record")
        let reference = try OffscreenCheck.value(restored.resource, "relinked exact USDZ reference")
        let restoredURL = try reference.resolve().standardizedFileURL.resolvingSymlinksInPath()
        let expected = SceneDocument.Object(id: record.id, kind: record.kind, name: record.name,
                                            position: record.position, rotationDegrees: record.rotationDegrees, size: record.size,
                                            fixed: record.fixed, isPhotographySet: record.isPhotographySet, resource: reference)
        let coverage = scene.importedMembraneCoverage(for: record.id)
        try OffscreenCheck.require(scene.isPaused && scene.unavailablePhysicsModels.isEmpty && scene.unavailableResources.isEmpty &&
                                   reference.sha256 == expectedSHA && restoredURL == exactPath && restored == expected &&
                                   coverage.hasSolids && coverage.isComplete &&
                                   relinked.checkpoint == checkpoint && relinked.avatar == frozen.avatar &&
                                   relinked.objects.map(\.id) == frozen.objects.map(\.id) && relinked.selectedID == frozen.selectedID,
                                   "restore the exact asset and pending contact data, and wait for explicit resume")
        try compare(relinkedPaused, blocked, phase: "paused state after exact USDZ relink")
        let next = try resume(scene, fixtures: original.fixtures, paused: relinkedPaused)
        try compare(next, original.referenceNext, phase: "first physical step after exact USDZ relink")
        let receipt = RelinkReceipt(readerPID: ProcessInfo.processInfo.processIdentifier, writerPID: original.writerPID,
                                    sceneSHA256: original.sceneSHA256, platformID: record.id, isPhotographySet: record.isPhotographySet,
                                    originalUSDZSHA256: expectedSHA, wrongUSDZSHA256: wrongSHA, relinkedPath: exactPath.path,
                                    sceneRemainderSeconds: checkpoint.remainder, springRemainderSeconds: springs.remainder,
                                    blocked: blocked, relinkedPaused: relinkedPaused, next: next)
        try write(receipt, to: outputDirectory.appendingPathComponent("project-checkpoint-relinked.json"))
        print("Blocked physics with the original USDZ unavailable, then reproduced the original first step after explicit resume")
    }

    private static func compare(_ restored: Motion, _ expected: Motion, phase: String) throws {
        if restored == expected { return }
        let encoder = JSONEncoder()
        let actual = try JSONSerialization.jsonObject(with: encoder.encode(restored)) as? [String: NSObject] ?? [:]
        let reference = try JSONSerialization.jsonObject(with: encoder.encode(expected)) as? [String: NSObject] ?? [:]
        let mismatches = reference.keys.filter { actual[$0] != reference[$0] }.sorted().joined(separator: ", ")
        throw OffscreenCheck(step: "match the \(phase) (differing fields: \(mismatches))")
    }

    private static func resume(_ scene: SceneState, fixtures: Fixtures, paused: Motion) throws -> Motion {
        scene.isPaused = false
        scene.advance(by: 0)
        let unchanged = try motion(scene, fixtures: fixtures)
        try OffscreenCheck.require(unchanged == paused, "zero-time resume leaves the paused frame intact")
        scene.advance(by: resumeDelta)
        let next = try motion(scene, fixtures: fixtures)
        try OffscreenCheck.require(next.bodyPosition.y < paused.bodyPosition.y && next.bodyVelocity.y < paused.bodyVelocity.y &&
                                   next.shellFixed && next.shellCenter == paused.shellCenter &&
                                   next.membraneSteps == paused.membraneSteps + 1 && next.cageSHA256 != paused.cageSHA256 &&
                                   next.displayMeshSHA256 != paused.displayMeshSHA256 &&
                                   next.springSteps == paused.springSteps + 1 && next.skinnedHair != paused.skinnedHair,
                                   "half a step plus the saved remainder advances all three real simulations")
        return next
    }

    private static func motion(_ scene: SceneState, fixtures: Fixtures) throws -> Motion {
        let body = try OffscreenCheck.value(scene.workspaceObject(fixtures.body), "the original free balloon")
        let shell = try OffscreenCheck.value(scene.workspaceObject(fixtures.shell), "the original fixed balloon")
        let surface = try OffscreenCheck.value(scene.membrane(for: fixtures.shell), "the solved membrane")
        let springSteps = try OffscreenCheck.value(scene.vrm.springStepCount, "the running VRM spring history")
        let subject = try OffscreenCheck.value(scene.vrm.subject, "the skinned VRM subject")
        let parts = try subject.photoObjects()
        try OffscreenCheck.require(!body.fixed && shell.fixed && shell.position == center &&
                                   surface.positions.count == 162 && surface.indices.count == 960 && surface.usesHeartDisplay &&
                                   subject.id == fixtures.avatar && scene.vrm.springError == nil &&
                                   parts.count == 5 && parts[4].mesh.positions.count == 6,
                                   "sample the live free body, fixed balloon's cage and Heart display mesh, and actual six spring vertices")
        let hair = parts[4]
        let worldHair = hair.mesh.positions.map { hair.position + hair.orientation.act($0 * hair.size) }
        let encoder = JSONEncoder()
        return try Motion(bodyPosition: body.position, bodyVelocity: body.velocity, shellFixed: shell.fixed, shellCenter: shell.position,
                          membraneSteps: surface.stepCount, cageVertices: surface.positions.count,
                          cageSHA256: digest(encoder.encode(surface.positions)),
                          displayMeshSHA256: digest(encoder.encode(surface.displayMesh.positions)),
                          membraneRMSMetres: surface.rmsDisplacement, springSteps: springSteps, skinnedHair: worldHair)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func write(_ receipt: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: url, options: .atomic)
    }
}
#endif
