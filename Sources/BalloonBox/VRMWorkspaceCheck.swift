import AppKit
import CryptoKit
import ImageIO
import Metal
import RealityKit
import UniformTypeIdentifiers
import simd

@MainActor
enum VRMWorkspaceCheck {
    private typealias Point = SIMD3<Float>

    private struct MatchedPose {
        let subject: VRMPhotoSubject
        let bridge: VRMWorkspaceEntity
        let model: ModelEntity
        let mesh: LowLevelMesh
        let native: [PhotoMesh]
        let worldError: Float
    }

    private struct Report: Encodable {
        let twistSHA256: String
        let twistBytes: Int
        let twistParts: Int
        let twistTriangles: Int
        let twistVertices: Int
        let maximumWorkspacePhotoVertexErrorMetres: Float
        let twistEyeDisplacementMetres: Float
        let twistArmDisplacementMetres: Float
        let twistExpressionDisplacementMetres: Float
        let twistFirstStepHairDisplacementMetres: Float
        let nativeAvatarRaycast: Bool
        let nativeBalloonRaycast: Bool
        let avatarCollisionShapes: Int
        let pausedSpringSteps: Int
        let resumedSpringSteps: Int
        let resumedHairDisplacementMetres: Float
        let capturedPhotoPixelsUnchanged: Bool
        let createdWindow: Bool
    }

    static func run(modelURL: URL, springURL: URL, outputDirectory: URL, aliciaURL: URL? = nil) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let source = try Data(contentsOf: modelURL, options: .mappedIfSafe)
        let sha = SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
        try OffscreenCheck.require(source.count == 10_776_032 && sha == "12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2",
                                   "exact published pixiv Twist sample for native verification")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let scene = SceneState()
        scene.isPaused = true
        let camera = WorkspaceCamera(focus: [0.62, 1.04, 0], yaw: 0, tilt: 0, distance: 3.85)
        scene.editorCamera = camera
        let balloon = try OffscreenCheck.value(scene.selectedObject, "Heart P3 in the shared editor scene")
        scene.setFixed(false, for: balloon.id)
        let viewport = WorkspaceARView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        try OffscreenCheck.require(viewport.window == nil, "native viewport is constructed without an AppKit window")
        try await scene.importVRM(from: modelURL)
        let rest = try await sample(viewport, scene: scene)
        let twist = rest.subject.id
        try checkLayer(scene, selected: twist, balloon: balloon.id)
        try OffscreenCheck.require(rest.subject.avatar.version == .modern && rest.subject.avatar.supportsLookAt &&
                                   rest.subject.avatar.expressions.contains("happy") && rest.subject.avatar.bones.contains("leftUpperArm"),
                                   "published Twist exposes its authored humanoid bone, gaze and expression")
        try OffscreenCheck.require(rest.native.count == 13 && rest.native[6].positions.count == 194 &&
                                   rest.native[8].positions.count == 290 && rest.native[11].positions.count == 102 &&
                                   rest.native.reduce(0, { $0 + $1.indices.count / 3 }) == 36_470,
                                   "all authored Twist primitives and the iris, eye-white and highlight parts reach RealityKit")
        let avatarRoot = rest.bridge.root
        let balloonRoot = try OffscreenCheck.value(viewport.offscreenEntity(balloon.id), "balloon render root coexists with Twist")
        try OffscreenCheck.require(balloonRoot.parent === avatarRoot.parent && viewport.offscreenEntity(twist) === avatarRoot,
                                   "balloon and VRM render under the same native object layer")
        let shapes = try OffscreenCheck.value(avatarRoot.components[CollisionComponent.self]?.shapes.count, "native VRM collision shapes")
        try OffscreenCheck.require(shapes == rest.native.count && shapes > 0, "selectable VRM bounds belong to its single UUID root")
        let picks = try checkPicking(viewport, scene: scene, avatar: rest, balloon: balloon)

        let target = rest.subject.position + [0.75, rest.subject.avatar.size.y * 0.4, 0.8]
        scene.vrm.setLookTarget(target)
        let gaze = try await sample(viewport, scene: scene)
        try sameNativeMesh(rest, gaze)
        let gazeChange = [6, 8, 11].reduce(Float.zero) { change, index in
            max(change, maximumDistance(rest.native[index].positions, gaze.native[index].positions))
        }
        try OffscreenCheck.require(gaze.subject.lookTarget == target && gazeChange > 32 * Float.ulpOfOne &&
                                   gaze.subject.poseID != rest.subject.poseID,
                                   "changing the eye target moves the native eye geometry under the same avatar identity")

        scene.vrm.setAngle(28, axis: 2, bone: "leftUpperArm")
        let posed = try await sample(viewport, scene: scene)
        try sameNativeMesh(rest, posed)
        let armChange = displacement(gaze.native, posed.native)
        try OffscreenCheck.require(armChange > 0 && posed.subject.poseID != gaze.subject.poseID,
                                   "manual Twist arm pose updates the native buffer")
        scene.vrm.setExpression("happy", weight: 1)
        let expressed = try await sample(viewport, scene: scene)
        try sameNativeMesh(rest, expressed)
        let expressionChange = displacement(posed.native, expressed.native)
        try OffscreenCheck.require(expressionChange > 0, "Twist expression changes the same resource geometry")

        let movedPosition = rest.subject.position + [0.18, 0.08, -0.09]
        let rotated: Point = [12, -17, 7]
        scene.setPosition(movedPosition, for: twist)
        scene.setRotation(rotated, for: twist)
        scene.advance(by: 20)
        let placed = try await sample(viewport, scene: scene)
        try sameNativeMesh(rest, placed)
        try OffscreenCheck.require(placed.subject.position == movedPosition && placed.subject.rotationDegrees == rotated &&
                                   scene.selectedObject?.position == movedPosition && scene.selectedObject?.rotationDegrees == rotated,
                                   "inspector-layer position and all three orientation axes edit the same paused VRM")
        try OffscreenCheck.require(scene.isPaused && scene.objects.first(where: { $0.id == balloon.id })?.position == balloon.position &&
                                   scene.objects.first(where: { $0.id == balloon.id })?.fixed == false,
                                   "the free balloon does not advance while editing the paused VRM")

        let photography = PhotoBackground()
        photography.presentVRM(camera: camera)
        let twistPreview = try await render(photography, camera: camera, objects: scene.objects, subject: placed.subject)
        try write(twistPreview.image, to: outputDirectory.appendingPathComponent("twist-workspace-photo-preview.png"))

        let step = Float(VRMSpringBone.Simulation.step)
        try OffscreenCheck.require(scene.vrm.springStepCount == 0 && scene.vrm.springError == nil,
                                   "the official avatar stays at its initial spring step through paused edits")
        try OffscreenCheck.require(placed.native[12].positions.count == 12_868, "identify the published Twist hair primitive")
        scene.isPaused = false
        scene.advance(by: step)
        scene.isPaused = true
        let twistStep = try await sample(viewport, scene: scene)
        try sameNativeMesh(rest, twistStep)
        let twistHairChange = maximumDistance(placed.native[12].positions, twistStep.native[12].positions)
        try OffscreenCheck.require(scene.vrm.springStepCount == 1 && twistHairChange > 32 * Float.ulpOfOne,
                                   "the same official character advances its authored hair in the shared mesh")

        // The separate generated asset also provides known gravity-deflected tail vertices.
        let springCamera = WorkspaceCamera(focus: [1.02, 1.38, 0], yaw: 0, tilt: 0, distance: 4.75)
        try await scene.importVRM(from: springURL)
        let springRest = try await sample(viewport, scene: scene)
        let springID = springRest.subject.id
        try OffscreenCheck.require(springID != twist && scene.selection == springID &&
                                   scene.workspaceObjects.map(\.id) == [balloon.id, twist, springID] &&
                                   viewport.offscreenEntity(twist) === avatarRoot && avatarRoot.parent != nil &&
                                   scene.vrm.subject(withID: twist)?.edit == placed.subject.edit &&
                                   scene.vrm.springStepCount == 0 && springRest.native.count > 4 && springRest.native[4].positions.count == 6,
                                   "adding the generated fixture keeps the edited Twist root and starts its own strand fresh")

        scene.isPaused = false
        for _ in 0..<8 { scene.advance(by: step) }
        scene.isPaused = true
        let frozen = try await sample(viewport, scene: scene)
        try sameNativeMesh(springRest, frozen)
        let halted = try OffscreenCheck.value(scene.vrm.springStepCount, "eight steps of the generated hair fixture")
        try OffscreenCheck.require(halted == 8 && maximumDistance(springRest.native[4].positions, frozen.native[4].positions) > 0,
                                   "the generated strand falls before selection stays paused")
        let capturedScene = scene.objects
        let captured = try await render(photography, camera: springCamera, objects: capturedScene, subject: frozen.subject)
        scene.advance(by: 20)
        viewport.syncForOffscreenCheck(scene)
        try OffscreenCheck.require(scene.vrm.springStepCount == halted && viewport.offscreenAvatarPoseID == frozen.subject.poseID &&
                                   displacement(frozen.native, frozen.bridge.readback()) == 0,
                                   "a long supplied delta leaves the actual paused RealityKit buffers unchanged")

        scene.vrm.setAngle(15, axis: 2, bone: "head")
        let edited = try await sample(viewport, scene: scene)
        try sameNativeMesh(springRest, edited)
        try OffscreenCheck.require(scene.vrm.springStepCount == halted && displacement(edited.native, frozen.native) > 0,
                                   "manual head edits still reach RealityKit while spring time is paused")
        scene.isPaused = false
        scene.advance(by: 0)
        viewport.syncForOffscreenCheck(scene)
        try OffscreenCheck.require(viewport.offscreenAvatarPoseID == edited.subject.poseID && scene.vrm.springStepCount == halted,
                                   "restoring the clock without elapsed time keeps the latest pose")
        scene.advance(by: step)
        let resumed = try await sample(viewport, scene: scene)
        try sameNativeMesh(springRest, resumed)
        let resumedSteps = try OffscreenCheck.value(scene.vrm.springStepCount, "first resumed step")
        let resumedHair = maximumDistance(edited.native[4].positions, resumed.native[4].positions)
        try OffscreenCheck.require(resumedSteps == halted + 1 && resumedHair > 0,
                                   "the resumed fixed step moves real strand vertices on the same resource")

        let repeated = try await render(photography, camera: springCamera, objects: capturedScene, subject: frozen.subject)
        let stablePhoto = captured.pixels == repeated.pixels
        try OffscreenCheck.require(stablePhoto, "a previously captured photo pose remains pixel-identical after edits and resuming")
        try write(captured.image, to: outputDirectory.appendingPathComponent("spring-paused-photo-preview.png"))
        scene.removeVRM()
        viewport.syncForOffscreenCheck(scene)
        try OffscreenCheck.require(scene.selection == twist && scene.workspaceObjects.map(\.id) == [balloon.id, twist] &&
                                   viewport.offscreenAvatar === rest.bridge && viewport.offscreenEntity(balloon.id) === balloonRoot &&
                                   resumed.bridge.root.parent == nil && viewport.window == nil,
                                   "removing the fixture selects the neighboring character and detaches only the fixture root")

        let allPoses = [rest, gaze, posed, expressed, placed, twistStep, springRest, frozen, edited, resumed]
        let report = Report(twistSHA256: sha, twistBytes: source.count, twistParts: rest.native.count,
                            twistTriangles: rest.native.reduce(0) { $0 + $1.indices.count / 3 },
                            twistVertices: rest.native.reduce(0) { $0 + $1.positions.count },
                            maximumWorkspacePhotoVertexErrorMetres: allPoses.map(\.worldError).max() ?? 0,
                            twistEyeDisplacementMetres: gazeChange, twistArmDisplacementMetres: armChange,
                            twistExpressionDisplacementMetres: expressionChange,
                            twistFirstStepHairDisplacementMetres: twistHairChange, nativeAvatarRaycast: picks.avatar,
                            nativeBalloonRaycast: picks.balloon, avatarCollisionShapes: shapes, pausedSpringSteps: halted,
                            resumedSpringSteps: resumedSteps, resumedHairDisplacementMetres: resumedHair,
                            capturedPhotoPixelsUnchanged: stablePhoto, createdWindow: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("vrm-workspace-check.json"), options: .atomic)
        print("VRM workspace: \(report.twistTriangles) Twist triangles, mesh parity \(report.maximumWorkspacePhotoVertexErrorMetres) m, spring \(halted) → \(resumedSteps), raycast avatar=\(picks.avatar) balloon=\(picks.balloon)")
        if let aliciaURL { try await checkMultipleAvatars(twistURL: modelURL, aliciaURL: aliciaURL, output: outputDirectory) }
    }

    private static func checkMultipleAvatars(twistURL: URL, aliciaURL: URL, output: URL) async throws {
        let scene = SceneState()
        scene.isPaused = true
        let photo = PhotoBackground()
        let panels = WorkspacePanelActions()
        scene.installActionHistory(photography: photo, panels: panels, preferences: nil)
        let history = try OffscreenCheck.value(scene.sceneHistory, "undoable production VRM imports")
        let balloon = try OffscreenCheck.value(scene.selectedObject, "existing scene object")
        scene.setPosition([0, 0.6, -0.72], for: balloon.id)
        let camera = WorkspaceCamera(focus: [0, 0.9, 0], yaw: 0, tilt: 0, distance: 4.8)
        scene.setViewCamera(camera)

        func add(_ url: URL) async throws -> VRMPhotoSubject {
            let changeCount = history.rows.count
            var failure: Error?
            let task = try OffscreenCheck.value(history.startVRMImport(from: url, showPhotography: false) { failure = $0 },
                                                "start VRM import from the workspace history")
            await task.value
            if let failure { throw failure }
            try OffscreenCheck.require(history.rows.count == changeCount + 1, "record one history step for each import")
            return try OffscreenCheck.value(scene.vrm.subject, "imported VRM is active")
        }

        let alicia = try await add(aliciaURL)
        try OffscreenCheck.require(alicia.avatar.version == .legacy &&
                                   alicia.avatar.modelFingerprint == "237bb02efadf8c13a114af91dd8e860173081457dee87017e51011c448d05dc2",
                                   "pinned Alicia Solid original exported by UniVRM 0.51")
        scene.edit("摆放 Alicia") {
            scene.setPosition([-0.63, alicia.avatar.size.y / 2, 0], for: alicia.id)
            scene.vrm.setAngle(19, axis: 2, bone: "leftUpperArm")
            scene.vrm.setExpression("joy", weight: 0.6)
        }
        let legacy = try scene.makeProjectDocument(photography: photo)
        let twist = try await add(twistURL)
        try OffscreenCheck.require(scene.workspaceRows.map(\.id) == [balloon.id, alicia.id, twist.id] &&
                                   scene.vrm.subject(withID: alicia.id)?.edit.expressions == ["joy": 0.6] &&
                                   scene.vrm.poseSubjects(matching: alicia.avatar.modelFingerprint).map(\.id) == [alicia.id] &&
                                   scene.vrm.poseSubjects(matching: String(repeating: "0", count: 64)).isEmpty,
                                   "second import adds a layer and keeps Alicia's expression and source identity")
        try await history.undo()
        try OffscreenCheck.require(scene.vrm.subject?.id == alicia.id && scene.vrm.subjects.count == 1,
                                   "undo the second import while keeping Alicia")
        try await history.redo()
        try OffscreenCheck.require(scene.vrm.subject?.id == twist.id && scene.vrm.subjects.count == 2,
                                   "redo import restores exactly the same Twist instance")
        scene.edit("摆放 Twist") {
            scene.setPosition([0.63, twist.avatar.size.y / 2, 0], for: twist.id)
            scene.setRotation([0, 12, 0], for: twist.id)
            scene.vrm.setAngle(-23, axis: 2, bone: "leftUpperArm")
            scene.vrm.setExpression("happy", weight: 0.75)
        }
        let viewport = WorkspaceARView(frame: NSRect(x: 0, y: 0, width: 360, height: 240))
        let modernNative = try await sample(viewport, scene: scene)
        scene.selection = alicia.id
        let legacyNative = try await sample(viewport, scene: scene)
        try OffscreenCheck.require(viewport.offscreenEntity(alicia.id) === legacyNative.bridge.root &&
                                   viewport.offscreenEntity(twist.id) === modernNative.bridge.root &&
                                   legacyNative.bridge.root.parent === modernNative.bridge.root.parent && viewport.window == nil,
                                   "both real characters have separate native roots in the shared viewport")
        for actor in [legacyNative, modernNative] {
            let hit = actor.mesh.parts.lazy.compactMap { part -> UUID? in
                let target = point(actor.bridge.root.transform.matrix, part.bounds.center)
                return viewport.offscreenPick(origin: target + [0, 0, 3], direction: [0, 0, -1])
            }.first { $0 == actor.subject.id }
            try OffscreenCheck.require(hit == actor.subject.id && scene.vrm.subject?.id == actor.subject.id,
                                       "picking each character selects its own editing state")
        }

        let clone = try await add(twistURL)
        try OffscreenCheck.require(clone.id != twist.id &&
                                   scene.vrm.poseSubjects(matching: twist.avatar.modelFingerprint).map(\.id) == [twist.id, clone.id],
                                   "same-source twins have distinct instance IDs and both require consideration")
        try await history.undo()
        let editedTwist = try OffscreenCheck.value(scene.vrm.subject(withID: twist.id), "Twist survives undo of its twin")
        let editedAlicia = try OffscreenCheck.value(scene.vrm.subject(withID: alicia.id), "Alicia retains her own edits")
        try OffscreenCheck.require(editedTwist.edit.angles["leftUpperArm"] == [0, 0, -23] &&
                                   editedAlicia.edit.angles["leftUpperArm"] == [0, 0, 19],
                                   "the two characters preserve opposite edits on the same named bone")

        photo.presentVRM(camera: camera)
        func render(_ scene: SceneState, avatars: [VRMPhotoSubject], mode: PhotoBackground.RenderMode) async throws
            -> (CGImage, [UInt8]) {
            let request = try photo.prepareRender(objects: scene.objects, mode: mode, avatars: avatars, workspaceCamera: camera)
            let frame = try await request.render(longestEdge: 164)
            return (frame.image, try RGBAImage(frame.image).bytes)
        }
        let doc = try scene.makeProjectDocument(photography: photo)
        let project = output.appendingPathComponent("two-characters.balloonbox.json")
        try doc.write(to: project)
        let data = try Data(contentsOf: project)
        let reopenedDocument = try SceneDocument.read(from: project)
        try OffscreenCheck.require(data.count < 1_000_000 && reopenedDocument.avatars.map(\.id) == [alicia.id, twist.id] &&
                                   reopenedDocument.avatars.map { $0.resource.sha256 } ==
                                       [alicia.avatar.modelFingerprint, twist.avatar.modelFingerprint],
                                   "saved project carries independent references to both source models")
        let reopened = SceneState()
        try await reopened.open(reopenedDocument)
        try OffscreenCheck.require(reopened.vrm.subject?.id == scene.vrm.subject?.id &&
                                   reopened.vrm.subjects.map(\.edit) == scene.vrm.subjects.map(\.edit),
                                   "reopen restores both manual poses and selected character")
        let oldProject = output.appendingPathComponent("one-character.balloonbox.json")
        try legacy.write(to: oldProject)
        let restoredLegacy = SceneState()
        try await restoredLegacy.open(SceneDocument.read(from: oldProject))
        try OffscreenCheck.require(legacy.version < reopenedDocument.version && restoredLegacy.vrm.subjects.map(\.id) == [alicia.id],
                                   "read the earlier single avatar document format")

        for (label, mode): (String, PhotoBackground.RenderMode) in [("preview", .preview), ("still", .photorealistic(membranes: [:]))] {
            let both = try await render(scene, avatars: scene.vrm.subjects, mode: mode)
            let onlyAlicia = try await render(scene, avatars: [editedAlicia], mode: mode)
            let onlyTwist = try await render(scene, avatars: [editedTwist], mode: mode)
            let afterReopen = try await render(reopened, avatars: reopened.vrm.subjects, mode: mode)
            let bothVisible = both.1 != onlyAlicia.1 && both.1 != onlyTwist.1
            let restoredExactly = both.1 == afterReopen.1
            try OffscreenCheck.require(bothVisible && restoredExactly,
                                       "each character contributes to \(label) and the saved project reopens pixel-identically")
            try write(both.0, to: output.appendingPathComponent("alicia-and-twist-\(label).png"))
        }

        let targeted = VRMPosePreset(edit: .init(angles: ["leftUpperArm": [0, 0, 31]]))
        try scene.edit("应用 Alicia 姿势") { try scene.vrm.applyPosePreset(targeted, to: alicia.id) }
        try OffscreenCheck.require(scene.vrm.subject?.id == twist.id &&
                                   scene.vrm.subject(withID: alicia.id)?.edit.angles["leftUpperArm"] == [0, 0, 31] &&
                                   scene.vrm.subject(withID: twist.id)?.edit == editedTwist.edit,
                                   "explicitly applying a pose to an inactive character preserves the selected character")
        try await history.undo()

        try await checkMissingAvatar(data, missingID: alicia.id, survivingID: twist.id, original: aliciaURL)
        history.removeSceneObject(alicia.id)
        viewport.syncForOffscreenCheck(scene)
        try OffscreenCheck.require(scene.vrm.subjects.map(\.id) == [twist.id] &&
                                   viewport.offscreenEntity(alicia.id) == nil && viewport.offscreenEntity(twist.id) === modernNative.bridge.root,
                                   "removing Alicia leaves Twist and its native root in place")
        try await history.undo()
        try OffscreenCheck.require(scene.vrm.subjects.map(\.id) == [alicia.id, twist.id] &&
                                   scene.vrm.subjects.map(\.edit) == [editedAlicia.edit, editedTwist.edit],
                                   "undo removal restores both actors with their original IDs and independent edits")
        try await history.redo()
        try OffscreenCheck.require(scene.vrm.subjects.map(\.id) == [twist.id] && scene.vrm.subject?.edit == editedTwist.edit,
                                   "redo removal keeps the other character's edits")
        print("Alicia + Twist: independent native picking, poses and undo, identical reopened preview and still, \(data.count)-byte project")
    }

    private static func checkMissingAvatar(_ project: Data, missingID: UUID, survivingID: UUID, original: URL) async throws {
        var json = try OffscreenCheck.value(JSONSerialization.jsonObject(with: project) as? [String: Any],
                                           "read saved project data")
        var actors = try OffscreenCheck.value(json["avatars"] as? [[String: Any]], "read both saved actor records")
        var resource = try OffscreenCheck.value(actors[0]["resource"] as? [String: Any], "read Alicia's original file reference")
        resource["bookmark"] = Data("unresolvable bookmark".utf8).base64EncodedString()
        actors[0]["resource"] = resource
        json["avatars"] = actors
        let data = try JSONSerialization.data(withJSONObject: json)
        let document = try JSONDecoder().decode(SceneDocument.self, from: data)
        let scene = SceneState()
        try await scene.open(document)
        let retained = try scene.makeDocument(includingCheckpoint: true)
        try OffscreenCheck.require(scene.vrm.subject?.id == survivingID && scene.workspaceRows.contains(where: { $0.id == missingID }) &&
                                   scene.vrm.unavailableAvatar(withID: missingID) == document.avatars[0] &&
                                   retained.avatars[0] == document.avatars[0],
                                   "retaining an unavailable actor leaves the other actor available and preserves the missing reference")
        do {
            try SceneDocument(objects: document.objects, selectedID: nil, isPaused: true, camera: document.camera,
                                  avatars: [document.avatars[0], document.avatars[0]], activeAvatarID: missingID).validate()
            throw OffscreenCheck(step: "a project accepted the same scene ID twice")
        } catch SceneDocument.DocumentError.invalidContents {}
        try await scene.relinkAvatar(id: missingID, to: original)
        try OffscreenCheck.require(scene.vrm.subjects.map(\.id) == [missingID, survivingID] &&
                                   scene.vrm.subject(withID: missingID)?.edit.expressions == ["joy": 0.6] &&
                                   scene.vrm.subject?.id == survivingID,
                                   "relinking the exact original restores only the missing actor in place")
    }

    static func checkActorPlayback(project: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        let document = try SceneDocument.read(from: project)
        try await scene.open(document)
        let alicia = try OffscreenCheck.value(scene.vrm.subjects.first { $0.avatar.version == .legacy }, "Alicia from the real two-actor project")
        let twist = try OffscreenCheck.value(scene.vrm.subjects.first { $0.avatar.version == .modern }, "Twist from the same project")
        let balloon = try OffscreenCheck.value(scene.objects.first, "scene balloon")
        let photo = PhotoBackground()
        scene.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "production action history")
        let step = Float(VRMSpringBone.Simulation.step)

        scene.selection = alicia.id
        scene.setFixed(false, for: balloon.id)
        scene.isPaused = false
        scene.advance(by: step * 9)
        scene.edit("给 Alicia 转头") { scene.vrm.setAngle(22, axis: 1, bone: "head") }
        scene.advance(by: step * 7)

        func positions(_ scene: SceneState, id: UUID) throws -> [[SIMD3<Float>]] {
            let actor = try OffscreenCheck.value(scene.vrm.subject(withID: id), "actor still in the scene")
            return try actor.photoObjects().map { $0.mesh.positions }
        }

        let captured = try positions(scene, id: alicia.id)
        let presetURL = output.appendingPathComponent("Alicia-with-spring.bbpose")
        try scene.vrm.makePosePreset(for: alicia.id, includingSpringPlayback: true).write(to: presetURL)
        let preset = try VRMPosePreset.read(from: presetURL)
        let spring = try OffscreenCheck.value(preset.playback?.spring?.checkpoint, "read the real captured hair state")
        let matches = preset.sourceModelFingerprint.map(scene.vrm.poseSubjects(matching:)) ?? []
        try OffscreenCheck.require(matches.map(\.id) == [alicia.id] && spring.stepCount > 0,
                                   "source matching identifies the saved actor while hair has advanced")
        scene.edit("改为另一姿势") { scene.vrm.setAngle(-14, axis: 1, bone: "head") }
        scene.advance(by: step * 5)
        let before = try scene.makeProjectDocument(photography: photo)
        let beforePose = try positions(scene, id: alicia.id)
        try scene.applyVRMPosePreset(preset, to: alicia.id)
        let after = try scene.makeProjectDocument(photography: photo)
        let restoredPose = try positions(scene, id: alicia.id)
        let aliciaRecord = try OffscreenCheck.value(after.avatars.first { $0.id == alicia.id }, "Alicia persisted state")
        try OffscreenCheck.require(restoredPose == captured && restoredPose != beforePose &&
                                   aliciaRecord.springCheckpoint?.chains == spring.chains &&
                                   aliciaRecord.springCheckpoint?.remainder == spring.remainder &&
                                   scene.vrm.isSpringPaused(for: alicia.id) && !scene.vrm.isSpringPaused(for: twist.id) &&
                                   !scene.isPaused && before.avatars.last == after.avatars.last && before.objects == after.objects,
                                   "file application restores Alicia's shown pose, tails and fractional step without touching Twist or the scene")
        try await history.undo()
        let undone = try scene.makeProjectDocument(photography: photo)
        try OffscreenCheck.require(undone == before && !scene.vrm.isSpringPaused(for: alicia.id),
                                   "one undo restores the prior pose, running state and tails")
        try await history.redo()
        let redone = try scene.makeProjectDocument(photography: photo)
        try OffscreenCheck.require(redone == after, "redo restores the exact imported hair and local pause")

        scene.edit("微调 Alicia") { scene.vrm.setAngle(25, axis: 1, bone: "head") }
        let adjusted = try positions(scene, id: alicia.id)
        let otherStep = scene.vrm.springStepCounts[twist.id] ?? 0
        let balloonPosition = scene.workspaceObject(balloon.id)?.position
        scene.advance(by: step * 5)
        let frozen = try positions(scene, id: alicia.id)
        let checkpoint = try scene.makeProjectDocument(photography: photo)
        try OffscreenCheck.require(adjusted != captured && frozen == adjusted && scene.vrm.springStepCounts[alicia.id] == spring.stepCount &&
                                   (scene.vrm.springStepCounts[twist.id] ?? 0) > otherStep &&
                                   scene.workspaceObject(balloon.id)?.position != balloonPosition &&
                                   checkpoint.avatars.first { $0.id == alicia.id }?.springCheckpoint?.presentedOrientations ==
                                       spring.presentedOrientations,
                                   "paused actor remains editable while its hair shape holds and Twist and the balloon advance")

        let savedProject = output.appendingPathComponent("Alicia-paused-with-Twist.balloonbox.json")
        try checkpoint.write(to: savedProject)
        let reopened = SceneState()
        try await reopened.open(SceneDocument.read(from: savedProject))
        let reopenedPose = try positions(reopened, id: alicia.id)
        try OffscreenCheck.require(reopenedPose == adjusted && reopened.vrm.isSpringPaused(for: alicia.id) &&
                                   !reopened.vrm.isSpringPaused(for: twist.id),
                                   "durable project checkpoint retains only the selected actor's pause")
        reopened.isPaused = false
        let reopenedOther = reopened.vrm.springStepCounts[twist.id] ?? 0
        reopened.advance(by: step)
        try OffscreenCheck.require(reopened.vrm.springStepCounts[alicia.id] == spring.stepCount &&
                                   (reopened.vrm.springStepCounts[twist.id] ?? 0) > reopenedOther,
                                   "resuming the scene keeps the imported hair frozen")
        reopened.vrm.setSpringPaused(false, for: alicia.id)
        reopened.advance(by: step)
        try OffscreenCheck.require(reopened.vrm.springStepCounts[alicia.id] == spring.stepCount + 1,
                                   "explicitly resuming Alicia advances exactly one step")
        let presetBytes = try Data(contentsOf: presetURL).count
        print("Alicia actor playback: \(presetBytes)-byte pose restored step \(spring.stepCount); undo, isolated edit, save and resume passed")
    }

    static func checkSurfaceAnchors(project: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        try await scene.open(SceneDocument.read(from: project))
        let actors = scene.vrm.subjects
        try OffscreenCheck.require(actors.count == 2 && actors.contains(where: { $0.avatar.version == .legacy }) &&
                                   actors.contains(where: { $0.avatar.version == .modern }),
                                   "real Alicia and Twist are in the same scene")
        let photo = PhotoBackground()
        scene.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "production undo history")
        let tolerance: Float = 0.00002
        let step = Float(VRMSpringBone.Simulation.step)
        let centroid = SIMD3<Double>(repeating: 1.0 / 3.0)

        func witness(_ actor: VRMPhotoSubject) throws -> VRMPhotoStage.SurfaceAnchor.SurfacePoint? {
            for (index, part) in try actor.photoObjects().enumerated() {
                for face in 0..<(part.mesh.indices.count / 3) {
                    if let surface = actor.avatar.anchorSurface(part: index, triangle: face, barycentric: centroid) {
                        return surface
                    }
                }
            }
            return nil
        }

        func point(_ scene: SceneState, _ id: UUID, _ anchor: VRMPhotoStage.SurfaceAnchor) throws -> SIMD3<Float> {
            let actor = try OffscreenCheck.value(scene.vrm.subject(withID: id), "owner of the selected surface")
            return try OffscreenCheck.value(actor.surfacePosition(anchor.attachment), "actual skinned triangle point")
        }

        func verify(_ scene: SceneState, _ id: UUID, _ anchor: VRMPhotoStage.SurfaceAnchor) throws -> Float {
            let actor = try OffscreenCheck.value(scene.vrm.subject(withID: id), "owner of the selected surface")
            let world = actor.position + actor.orientation.act(anchor.targetInModel)
            let actual = try point(scene, id, anchor)
            let error = simd_distance(world, actual)
            try OffscreenCheck.require(error < tolerance, "the real surface point follows its anchor within floating-point error")
            return error
        }

        scene.isPaused = false
        scene.advance(by: step * 4)
        var receipts: [(actor: VRMPhotoSubject, pin: VRMPhotoStage.SurfaceAnchor, error: Float)] = []
        for actor in actors {
            let current = try OffscreenCheck.value(scene.vrm.subject(withID: actor.id), "active real actor snapshot")
            guard let surface = try witness(current) else {
                print("No rigid spring surface found on \(actor.avatar.name)")
                continue
            }
            let original = try OffscreenCheck.value(current.surfacePosition(surface), "first eligible triangle centre")
            let pin = try scene.vrm.makeSurfaceAnchor(surface, at: original, for: actor.id)
            let other = try OffscreenCheck.value(actors.first { $0.id != actor.id }, "other actor")
            let otherPose = scene.vrm.subject(withID: other.id)?.poseID
            let edit = VRMPhotoStage.SurfaceAnchor(id: pin.id, attachment: surface,
                targetInModel: pin.targetInModel + [0.047, 0.023, -0.018], isEnabled: true)
            func trianglePositions() throws -> [SIMD3<Float>] {
                let subject = try OffscreenCheck.value(scene.vrm.subject(withID: actor.id), "triangle owner")
                return try (0..<3).map { corner in
                    var weights = SIMD3<Double>.zero
                    weights[corner] = 1
                    let vertex = VRMPhotoStage.SurfaceAnchor.SurfacePoint(node: surface.node, primitive: surface.primitive,
                                                                         triangle: surface.triangle, barycentric: weights)
                    return try OffscreenCheck.value(subject.surfacePosition(vertex), "actual skinned triangle corner")
                }
            }
            try scene.editVRMAnchors([pin], for: actor.id, action: "添加人物锚点")
            let beforeDrag = try trianglePositions()
            try scene.editVRMAnchors([edit], for: actor.id, action: "拖动人物锚点")
            let afterDrag = try trianglePositions()
            let expected = current.orientation.act(edit.targetInModel - pin.targetInModel)
            let translationError = zip(beforeDrag, afterDrag).map { simd_length($1 - $0 - expected) }.max() ?? .infinity
            try OffscreenCheck.require(translationError < tolerance, "all three points of the held surface translate together")
            let error = try verify(scene, actor.id, edit)
            let moved = try point(scene, actor.id, edit)
            try OffscreenCheck.require(simd_distance(moved, original) > 0.05 &&
                                       scene.vrm.subject(withID: other.id)?.poseID == otherPose,
                                       "dragging holds the selected region and leaves the other actor untouched")
            try await history.undo()
            _ = try verify(scene, actor.id, pin)
            try await history.redo()
            _ = try verify(scene, actor.id, edit)

            scene.vrm.setSpringPaused(true, for: actor.id)
            let disabled = VRMPhotoStage.SurfaceAnchor(id: pin.id, attachment: surface,
                                                       targetInModel: edit.targetInModel, isEnabled: false)
            try scene.editVRMAnchors([disabled], for: actor.id, action: "停用发束锚点")
            let unpinned = try point(scene, actor.id, disabled)
            let detached = VRMPhotoStage.SurfaceAnchor(id: pin.id, attachment: surface,
                targetInModel: disabled.targetInModel + [0.033, -0.016, 0.025], isEnabled: false)
            try scene.editVRMAnchors([detached], for: actor.id, action: "拖动停用的发束锚点")
            let unmoved = try point(scene, actor.id, detached)
            try OffscreenCheck.require(unpinned == unmoved, "moving a disabled target leaves every affected coordinate unchanged")
            let final = VRMPhotoStage.SurfaceAnchor(id: pin.id, attachment: surface,
                                                   targetInModel: detached.targetInModel, isEnabled: true)
            try scene.editVRMAnchors([final], for: actor.id, action: "重新启用发束锚点")
            let enabledError = try verify(scene, actor.id, final)
            let anchoredStep = scene.vrm.springStepCounts[actor.id]
            let otherStep = scene.vrm.springStepCounts[other.id] ?? 0
            scene.advance(by: step * 4)
            try OffscreenCheck.require(scene.vrm.springStepCounts[actor.id] == anchoredStep &&
                                       (scene.vrm.springStepCounts[other.id] ?? 0) > otherStep,
                                       "local pause holds the anchored actor while the other progresses")
            scene.vrm.setSpringPaused(false, for: actor.id)
            scene.advance(by: step * 4)
            _ = try verify(scene, actor.id, final)

            let presetURL = output.appendingPathComponent("pinned-\(actor.avatar.version.rawValue).bbpose")
            try scene.vrm.makePosePreset(for: actor.id, includingSpringPlayback: true).write(to: presetURL)
            try scene.editVRMAnchors([], for: actor.id, action: "移除发束锚点")
            let preset = try VRMPosePreset.read(from: presetURL)
            let previousPlacement = try OffscreenCheck.value(scene.vrm.subject(withID: actor.id)?.position, "actor placement")
            let movedPlacement = previousPlacement + [0, 0.11, -0.07]
            scene.setPosition(movedPlacement, for: actor.id)
            try scene.applyVRMPosePreset(preset, to: actor.id)
            try OffscreenCheck.require(scene.vrm.subject(withID: actor.id)?.position == movedPlacement,
                                       "pose application preserves the recipient actor's changed placement")
            _ = try verify(scene, actor.id, final)
            try OffscreenCheck.require(scene.vrm.anchors(for: actor.id) == [final], "real pose file restores the exact anchor")
            scene.vrm.setSpringPaused(false, for: actor.id)
            receipts.append((actor, final, max(error, enabledError, translationError)))
        }

        let file = output.appendingPathComponent("anchored-actors.balloonbox.json")
        try scene.makeProjectDocument(photography: photo).write(to: file)
        let reopened = SceneState()
        try await reopened.open(SceneDocument.read(from: file))
        for receipt in receipts {
            try OffscreenCheck.require(reopened.vrm.anchors(for: receipt.actor.id) == [receipt.pin],
                                       "project restores the pin under the same actor ID")
            _ = try verify(reopened, receipt.actor.id, receipt.pin)
            let surface = receipt.pin.attachment
            print("\(receipt.actor.avatar.name): node \(surface.node), primitive \(surface.primitive), triangle \(surface.triangle), maximum drag error \(receipt.error) m")
        }
        try OffscreenCheck.require(!receipts.isEmpty, "at least one real actor supplies an eligible spring surface")
    }

    static func checkBlendedAnchor(project: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let document = try SceneDocument.read(from: project)
        let scene = SceneState()
        let reference = SceneState()
        try await scene.open(document)
        try await reference.open(document)
        let actor = try OffscreenCheck.value(scene.vrm.subjects.first { $0.avatar.version == .modern }, "published Twist")
        let neighbor = try OffscreenCheck.value(scene.vrm.subjects.first { $0.id != actor.id }, "Alicia in the same workspace")
        let stage = scene.vrm
        typealias Surface = VRMPhotoStage.SurfaceAnchor.SurfacePoint
        let centroid = SIMD3<Double>(repeating: 1.0 / 3.0)
        let tolerance: Float = 0.00002

        func visiblyBlendedSurface() async throws -> Surface? {
            let parts = try actor.photoObjects()
            var attempts = 0
            for (part, geometry) in parts.enumerated().reversed() {
                for face in 0..<(geometry.mesh.indices.count / 3) {
                    guard let surface = actor.avatar.anchorSurface(part: part, triangle: face, barycentric: centroid),
                          actor.avatar.springAnchorBinding(surface)?.binding.isBlended == true,
                          let point = try actor.surfacePosition(surface) else { continue }
                    for direction: SIMD3<Float> in [[0, 0, 1], [0, 0, -1], [1, 0, 0], [-1, 0, 0]] {
                        attempts += 1
                        let rayStart = point + 0.7 * direction
                        if let hit = await WorkspaceSurfacePicker.pick(in: scene, origin: rayStart, direction: -direction,
                                                                      minimumDistance: 0.03, maximumDistance: 0.75),
                           hit.objectID == actor.id,
                           let selected = actor.avatar.anchorSurface(part: hit.triangle.partIndex,
                               triangle: hit.triangle.sourceFace, barycentric: hit.triangle.barycentric),
                           actor.avatar.springAnchorBinding(selected)?.binding.isBlended == true {
                            return selected
                        }
                        if attempts == 40 { return nil }
                    }
                }
            }
            return nil
        }

        let picked = try await visiblyBlendedSurface()
        let surface = try OffscreenCheck.value(picked, "a visible blended hair surface selected by a workspace ray")
        let binding = try OffscreenCheck.value(actor.avatar.springAnchorBinding(surface), "actual source skin binding")
        guard case .blended(let influences) = binding.binding, influences.count > 1 else {
            throw OffscreenCheck(step: "expected at least two contributing bones")
        }

        func current(_ scene: SceneState, for id: UUID) throws -> VRMPhotoSubject {
            try OffscreenCheck.value(scene.vrm.subject(withID: id), "actor in current scene")
        }

        func point(_ scene: SceneState, _ surface: Surface) throws -> SIMD3<Float> {
            try OffscreenCheck.value(current(scene, for: actor.id).surfacePosition(surface), "source triangle in posed mesh")
        }

        let sourceIndex = try OffscreenCheck.value(actor.avatar.sourcePart(for: surface), "source hair mesh")
        let partCount = try actor.photoObjects().count
        try OffscreenCheck.require(sourceIndex == partCount - 1, "visible selected part is Twist's original Hair primitive")
        let before = try current(scene, for: actor.id).photoObjects()
        let photo = PhotoBackground()
        scene.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "anchor edit history")
        let original = try stage.makeSurfaceAnchor(surface, at: point(scene, surface), for: actor.id)
        // Choose the ordinary drag above the author's collider group, independently of the UI warning.
        let authoredContacts = try actor.authorContacts(on: surface)
        let upperLimit = authoredContacts.map { max($0.start.y, $0.end.y) + $0.radius }.max() ?? original.targetInModel.y
        let offset = SIMD3<Float>(0.037, max(0.022, upperLimit + 0.035 - original.targetInModel.y), -0.017)
        let moved = VRMPhotoStage.SurfaceAnchor(id: original.id, attachment: surface,
                                               targetInModel: original.targetInModel + offset, isEnabled: true)
        let otherPose = neighbor.poseID
        try scene.editVRMAnchors([moved], for: actor.id, action: "移动混合权重发束")
        let after = try current(scene, for: actor.id).photoObjects()
        let delta = actor.orientation.act(offset)
        let target = actor.position + actor.orientation.act(moved.targetInModel)
        let selectedPoint = try point(scene, surface)
        let heldError = simd_distance(target, selectedPoint)
        try OffscreenCheck.require(heldError < tolerance && stage.subject(withID: neighbor.id)?.poseID == otherPose &&
                                   scene.penetrationHighlightIDs.isEmpty,
                                   "the clear mixed point hits the target and the other actor stays exact")
        for corner in 0..<3 {
            var weights = SIMD3<Double>.zero
            weights[corner] = 1
            let vertex = Surface(node: surface.node, primitive: surface.primitive, triangle: surface.triangle, barycentric: weights)
            let movedVertex = try point(scene, vertex)
            let originalVertex = try point(reference, vertex)
            try OffscreenCheck.require(simd_distance(movedVertex - originalVertex, delta) < tolerance,
                                       "all points on the selected blended triangle translate together")
        }
        let oldHair = before[sourceIndex].mesh.positions
        let newHair = after[sourceIndex].mesh.positions
        let unchangedHair = zip(oldHair, newHair).filter { $0 == $1 }.count
        try OffscreenCheck.require(before.dropLast().map { $0.mesh.positions } == after.dropLast().map { $0.mesh.positions } &&
                                   unchangedHair > 0 && unchangedHair < oldHair.count,
                                   "body and face stay exact, with untouched vertices elsewhere on the same hair mesh")
        try await history.undo()
        let undone = try point(scene, surface)
        let originalPoint = try point(reference, surface)
        try OffscreenCheck.require(undone == originalPoint, "one undo restores the same posed triangle")
        try await history.redo()

        scene.isPaused = false
        reference.isPaused = false
        let step = Float(VRMSpringBone.Simulation.step)
        scene.advance(by: step * 7)
        reference.advance(by: step * 7)
        let simulated = try point(scene, surface)
        try OffscreenCheck.require(simd_distance(simulated, target) < tolerance, "the mixed triangle stays anchored while its strand bends")
        let anchored = try scene.makeProjectDocument(photography: photo)
        let unanchored = try reference.makeProjectDocument(photography: photo)
        try OffscreenCheck.require(anchored.avatars.map(\.springCheckpoint) == unanchored.avatars.map(\.springCheckpoint),
                                   "anchored display leaves both actors' ordinary spring integration exactly intact")
        let disabled = VRMPhotoStage.SurfaceAnchor(id: moved.id, attachment: surface,
                                                   targetInModel: moved.targetInModel + [0, 0.015, 0], isEnabled: false)
        try scene.editVRMAnchors([disabled], for: actor.id, action: "停用锚点")
        let unsupportedTarget = try point(scene, surface)
        let ordinary = try point(reference, surface)
        try OffscreenCheck.require(unsupportedTarget == ordinary, "disabling releases only the display constraint")
        try scene.editVRMAnchors([moved], for: actor.id, action: "启用锚点")

        let poseFile = output.appendingPathComponent("Twist-blended-anchor.bbpose")
        try stage.makePosePreset(for: actor.id, includingSpringPlayback: true).write(to: poseFile)
        try scene.editVRMAnchors([], for: actor.id, action: "移除锚点")
        try scene.applyVRMPosePreset(VRMPosePreset.read(from: poseFile), to: actor.id)
        let posePoint = try point(scene, surface)
        try OffscreenCheck.require(simd_distance(posePoint, target) < tolerance && stage.isSpringPaused(for: actor.id),
                                   "pose file restores the mixed target and pauses just its actor")
        let file = output.appendingPathComponent("Twist-blended-anchor.balloonbox.json")
        try scene.makeProjectDocument(photography: photo).write(to: file)
        let reopened = SceneState()
        try await reopened.open(SceneDocument.read(from: file))
        let afterReopen = try point(reopened, surface)
        try OffscreenCheck.require(afterReopen == posePoint && reopened.vrm.anchors(for: actor.id) == [moved],
                                   "the saved project restores the same triangle and actor-owned anchor")
        print("Twist Hair visible pick: node \(surface.node), primitive \(surface.primitive), triangle \(surface.triangle), bones \(influences.map(\.node)); error \(heldError) m; \(unchangedHair)/\(oldHair.count) Hair vertices unchanged")
    }

    static func checkAnchorContact(project: URL, output: URL, checkNativeOutline: Bool) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        try await scene.open(SceneDocument.read(from: project))
        let photo = PhotoBackground()
        scene.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "undoable anchor edits")
        let actors = scene.vrm.subjects
        let twist = try OffscreenCheck.value(actors.first { $0.avatar.version == .modern }, "real Twist")
        let alicia = try OffscreenCheck.value(actors.first { $0.avatar.version == .legacy }, "real Alicia")
        let balloon = try OffscreenCheck.value(scene.objects.first, "existing balloon in the dual-actor scene")
        scene.setFixed(false, for: balloon.id)
        let hair = VRMPhotoStage.SurfaceAnchor.SurfacePoint(node: 2, primitive: 0, triangle: 331,
                                                          barycentric: SIMD3(repeating: 1.0 / 3))
        let binding = try OffscreenCheck.value(twist.avatar.springAnchorBinding(hair), "real blended hair surface")
        try OffscreenCheck.require(binding.binding.isBlended, "two source bones")
        let contacts = try twist.authorContacts(on: hair)
        let head = try OffscreenCheck.value(contacts.first { $0.node == 25 && $0.start == $0.end }, "Twist's author Head sphere")
        let chest = try OffscreenCheck.value(contacts.first { $0.node == 23 && $0.start != $0.end }, "author UpperChest capsule")
        let point = try OffscreenCheck.value(twist.surfacePosition(hair), "actual posed hair triangle")
        let anchor = try scene.vrm.makeSurfaceAnchor(hair, at: point, for: twist.id)

        func move(_ target: SIMD3<Float>, enabled: Bool = true) throws {
            let moved = VRMPhotoStage.SurfaceAnchor(id: anchor.id, attachment: hair, targetInModel: target, isEnabled: enabled)
            try scene.editVRMAnchors([moved], for: twist.id, action: enabled ? "移动人物锚点" : "停用人物锚点")
        }

        func posedTriangle(in workspace: SceneState) throws -> [SIMD3<Float>] {
            let actor = try OffscreenCheck.value(workspace.vrm.subject(withID: twist.id), "actual actor on screen")
            return try (0..<3).map { corner in
                var barycentric = SIMD3<Double>.zero
                barycentric[corner] = 1
                let surface = VRMPhotoStage.SurfaceAnchor.SurfacePoint(node: hair.node, primitive: hair.primitive,
                                                                     triangle: hair.triangle, barycentric: barycentric)
                let worldPoint = try OffscreenCheck.value(actor.surfacePosition(surface), "actual skinned corner")
                return actor.orientation.inverse.act(worldPoint - actor.position)
            }
        }

        let upperLimit = contacts.map { max($0.start.y, $0.end.y) + $0.radius }.max() ?? head.start.y
        let outside = SIMD3(head.start.x, upperLimit + 0.035, head.start.z)
        try move(outside)
        let safePose = try posedTriangle(in: scene)
        try OffscreenCheck.require(scene.isPaused && scene.penetrationHighlightIDs.isEmpty, "clear paused drag has no warning")
        try move(head.start)
        let insidePose = try posedTriangle(in: scene)
        let depth = head.penetration(of: insidePose)
        let affected = scene.vrm.penetratingAnchorIDs(for: twist.id)
        let currentTwist = try OffscreenCheck.value(scene.vrm.subject(withID: twist.id), "Twist after the move")
        let unchangedContacts = try currentTwist.authorContacts(on: hair) == contacts
        try OffscreenCheck.require(depth > head.radius / 2 && unchangedContacts && scene.isPaused &&
                                   affected == [anchor.id] && scene.penetrationHighlightIDs == [twist.id] &&
                                   scene.placementPenetrationIDs.isEmpty,
                                   "the real triangle enters an unchanged sphere, and only its owner is highlighted")
        if checkNativeOutline {
            let actualOutlines = try WorkspaceARView.placementHighlightIDsForOffscreenCheck(scene: scene)
            try OffscreenCheck.require(actualOutlines == [twist.id], "the native viewport outlines the affected actor only")
        }

        try await history.undo()
        let undonePose = try posedTriangle(in: scene)
        try OffscreenCheck.require(undonePose == safePose && scene.penetrationHighlightIDs.isEmpty,
                                   "one undo restores the prior anchor and its clear pose")
        try await history.redo()
        let redonePose = try posedTriangle(in: scene)
        try OffscreenCheck.require(redonePose == insidePose && scene.penetrationHighlightIDs == [twist.id],
                                   "redo restores the authored overlap and the nonmodal warning")

        let projectFile = output.appendingPathComponent("held-author-contact.balloonbox.json")
        try scene.makeProjectDocument(photography: photo).write(to: projectFile)
        let reopened = SceneState()
        try await reopened.open(SceneDocument.read(from: projectFile))
        let reopenedPose = try posedTriangle(in: reopened)
        try OffscreenCheck.require(reopenedPose == insidePose && reopened.penetrationHighlightIDs == [twist.id] &&
                                   reopened.vrm.anchors(for: twist.id) == scene.vrm.anchors(for: twist.id),
                                   "reopen recomputes the same warning without altering the stored target")
        let beforeSteps = scene.vrm.springStepCounts
        let balloonPosition = scene.workspaceObject(balloon.id)?.position
        scene.edit("继续物理") { scene.isPaused = false }
        let step = Float(VRMSpringBone.Simulation.step)
        scene.advance(by: step * 6)
        let runningPose = try posedTriangle(in: scene)
        try OffscreenCheck.require(!scene.isPaused && runningPose == insidePose &&
                                   scene.vrm.springStepCounts[twist.id] == beforeSteps[twist.id] &&
                                   (scene.vrm.springStepCounts[alicia.id] ?? 0) > (beforeSteps[alicia.id] ?? 0) &&
                                   scene.workspaceObject(balloon.id)?.position != balloonPosition,
                                   "global resume advances Alicia and the balloon while Twist holds the exact edited frame")

        try move(head.start, enabled: false)
        let releasedPose = try posedTriangle(in: scene)
        try OffscreenCheck.require(scene.penetrationHighlightIDs.isEmpty && releasedPose != insidePose,
                                   "disabling the anchor releases its target and clears the warning")
        scene.advance(by: step * 4)
        let releasedTwist = scene.vrm.springStepCounts[twist.id] ?? 0
        try OffscreenCheck.require(releasedTwist > (beforeSteps[twist.id] ?? 0), "the released actor resumes")
        try move(head.start)
        try OffscreenCheck.require(scene.penetrationHighlightIDs == [twist.id], "reenabling the same target recomputes the warning")
        let held = try posedTriangle(in: scene)
        let normal = simd_normalize(simd_cross(held[1] - held[0], held[2] - held[0]))
        let tangent = held.map { $0 + head.radius * normal }
        try OffscreenCheck.require(head.penetration(of: tangent) == 0, "the original sphere and actual pinned triangle may touch without penetrating")

        try move((chest.start + chest.end) / 2)
        let capsulePose = try posedTriangle(in: scene)
        let capsuleDepth = chest.penetration(of: capsulePose)
        try OffscreenCheck.require(capsuleDepth > chest.radius / 2 && scene.penetrationHighlightIDs == [twist.id],
                                   "the same actual triangle also detects the author's capsule")
        try move(outside)
        scene.advance(by: step * 4)
        try OffscreenCheck.require(scene.penetrationHighlightIDs.isEmpty && (scene.vrm.springStepCounts[twist.id] ?? 0) > releasedTwist,
                                   "dragging out of the author's collider removes the warning and the actor advances")
        let legacy = try OffscreenCheck.value(scene.vrm.subject(withID: alicia.id), "Alicia after the neighboring edit")
        let skirt = VRMPhotoStage.SurfaceAnchor.SurfacePoint(node: 3, primitive: 0, triangle: 617,
                                                           barycentric: SIMD3(repeating: 1.0 / 3))
        let skirtPoint = try OffscreenCheck.value(legacy.surfacePosition(skirt), "Alicia's real skirt triangle")
        let legacyContacts = try legacy.authorContacts(on: skirt)
        let legacySphere = try OffscreenCheck.value(legacyContacts.first { $0.start == $0.end && $0.radius > 0 },
                                                    "the skirt's original VRM 0.x collision group")
        let legacyPin = try scene.vrm.makeSurfaceAnchor(skirt, at: skirtPoint, for: alicia.id)
        let movedSkirt = VRMPhotoStage.SurfaceAnchor(id: legacyPin.id, attachment: skirt,
                                                    targetInModel: legacySphere.start, isEnabled: true)
        try scene.editVRMAnchors([movedSkirt], for: alicia.id, action: "拖动 Alicia 裙摆锚点")
        let pinnedLegacy = try OffscreenCheck.value(scene.vrm.subject(withID: alicia.id), "Alicia with one active anchor")
        let actualSkirt = try OffscreenCheck.value(pinnedLegacy.surfacePosition(skirt), "actual pinned skirt point")
        let legacyWorldCenter = legacy.position + legacy.orientation.act(legacySphere.start)
        let legacyDepth = legacySphere.radius - simd_distance(actualSkirt, legacyWorldCenter)
        let unchangedLegacy = try pinnedLegacy.authorContacts(on: skirt) == legacyContacts
        let legacySteps = scene.vrm.springStepCounts
        scene.advance(by: step * 4)
        try OffscreenCheck.require(legacyDepth > legacySphere.radius / 2 && unchangedLegacy &&
                                   scene.penetrationHighlightIDs == [alicia.id] &&
                                   scene.vrm.springStepCounts[alicia.id] == legacySteps[alicia.id] &&
                                   (scene.vrm.springStepCounts[twist.id] ?? 0) > (legacySteps[twist.id] ?? 0),
                                   "legacy author spheres hold only the overlapping skirt actor")
        print("Twist actual hair triangle 331: author sphere overlap \(depth) m; author capsule overlap \(capsuleDepth) m")
        print("Alicia actual skirt triangle 617: author sphere node \(legacySphere.node) overlap \(legacyDepth) m")
        print("Each overlapping actor held independently. Global resume, native outline option, undo, redo, tangent, release and re-open passed.")
    }

    private static func forceHit(in scene: SceneState, actorID: UUID, avoiding excluded: Set<Int>) async throws
        -> (hit: WorkspaceSurfacePicker.Hit, viewAxis: SIMD3<Float>) {
        let subject = try OffscreenCheck.value(scene.vrm.subject(withID: actorID), "source actor in the scene")
        let centroid = SIMD3<Double>(repeating: 1.0 / 3.0)
        let parts = try subject.photoObjects()
        var tries = 0
        for (part, geometry) in parts.enumerated().reversed() {
            for face in 0..<(geometry.mesh.indices.count / 3) {
                guard let sample = subject.avatar.anchorSurface(part: part, triangle: face, barycentric: centroid),
                      let targets = subject.avatar.localForceTargets(for: sample), excluded.isDisjoint(with: targets.keys),
                      let point = try subject.surfacePosition(sample) else { continue }
                for axis: SIMD3<Float> in [[0, 0, 1], [1, 0, 0], [0, 0, -1], [-1, 0, 0]] {
                    tries += 1
                    if let hit = await WorkspaceSurfacePicker.pick(in: scene, origin: point + 0.7 * axis, direction: -axis,
                                                                  minimumDistance: 0.03, maximumDistance: 0.75),
                       hit.objectID == actorID, hit.triangle.partIndex == parts.count - 1,
                       let surface = subject.avatar.anchorSurface(part: hit.triangle.partIndex,
                           triangle: hit.triangle.sourceFace, barycentric: hit.triangle.barycentric),
                       let actual = subject.avatar.localForceTargets(for: surface), excluded.isDisjoint(with: actual.keys) {
                        return (hit, axis)
                    }
                    if tries == 64 { throw OffscreenCheck(step: "select another visible author hair strand with the workspace ray") }
                }
            }
        }
        throw OffscreenCheck(step: "select a real force surface")
    }

    static func checkActorLocalForce(project: URL, output: URL, checkNative: Bool = false) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let input = try SceneDocument.read(from: project)
        let scene = SceneState()
        let reference = SceneState()
        try await scene.open(input)
        try await reference.open(input)
        let photo = PhotoBackground()
        scene.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "production undo history")
        let actors = scene.vrm.subjects
        let twist = try OffscreenCheck.value(actors.first { $0.avatar.version == .modern }, "actual Twist original")
        let alicia = try OffscreenCheck.value(actors.first { $0.avatar.version == .legacy }, "actual Alicia original")
        scene.selection = twist.id
        typealias Surface = VRMPhotoStage.SurfaceAnchor.SurfacePoint
        let centroid = SIMD3<Double>(repeating: 1.0 / 3.0)

        func actor(in workspace: SceneState, id: UUID) throws -> VRMPhotoSubject {
            try OffscreenCheck.value(workspace.vrm.subject(withID: id), "source actor in the scene")
        }

        let before = try actor(in: scene, id: twist.id).photoObjects()
        let picked = try await forceHit(in: scene, actorID: twist.id, avoiding: [])
        if checkNative {
            guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
            let app = NSApplication.shared
            try OffscreenCheck.require(app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited),
                                       "native workspace stays offscreen")
            let viewport = WorkspaceARView(frame: NSRect(x: 0, y: 0, width: 540, height: 360))
            let direction = -picked.viewAxis
            let origin = picked.hit.point + 0.7 * picked.viewAxis
            let yaw = atan2(picked.viewAxis.x, picked.viewAxis.z)
            scene.setViewCamera(WorkspaceCamera(focus: picked.hit.point, yaw: yaw, tilt: 0, distance: 0.7))
            _ = try await sample(viewport, scene: scene)
            let visible = await viewport.pickDisplayedSurface(in: scene, origin: origin, direction: direction)
            try OffscreenCheck.require(visible?.objectID == twist.id, "the ray selects the actual visible actor")
            let native = try OffscreenCheck.value(viewport.offscreenEntity(twist.id), "native Twist root")
            native.isEnabled = false
            let hidden = await viewport.pickDisplayedSurface(in: scene, origin: origin, direction: direction)
            try OffscreenCheck.require(hidden?.objectID != twist.id, "a hidden actor is excluded from depth selection")
            native.isEnabled = true
            let blocker = scene.add(.box)
            scene.setPosition(origin + 0.45 * direction, for: blocker)
            scene.selection = twist.id
            viewport.syncForOffscreenCheck(scene)
            let occluder = await viewport.pickDisplayedSurface(in: scene, origin: origin, direction: direction)
            try OffscreenCheck.require(occluder?.objectID == blocker, "the foreground object receives the same ray")
            do {
                let actual = try OffscreenCheck.value(occluder, "foreground object")
                try scene.placeVRMLocalSpringForce(at: actual)
                throw OffscreenCheck(step: "rejected wrong owner for applying local force")
            } catch VRMSpringBone.Failure.invalidForceTarget {}
            try OffscreenCheck.require(scene.vrmForceDraft == nil && scene.vrm.localSpringForce(for: twist.id) == nil,
                                       "the foreground click writes no draft or load to Twist")
            scene.removeObjectFromScene(blocker)
            viewport.syncForOffscreenCheck(scene)
            let visiblePick = try OffscreenCheck.value(visible, "visible native source surface")
            try scene.placeVRMLocalSpringForce(at: visiblePick)
            viewport.syncForOffscreenCheck(scene)
            let arrow = try OffscreenCheck.value(viewport.offscreenForceArrow, "native draft force arrow on the posed hair")
            try OffscreenCheck.require(simd_dot(arrow.orientation.act([0, 1, 0]), twist.orientation.act([1, 0, 0])) > 0.999,
                                       "displayed arrow follows actor-local force direction")
            scene.selection = alicia.id
            viewport.syncForOffscreenCheck(scene)
            try OffscreenCheck.require(viewport.offscreenForceArrow == nil && scene.vrmForceDraft == nil,
                                       "selecting the other actor clears the draft and arrow")
            scene.selection = twist.id
            scene.setViewCamera(input.camera.value)
            print("Native viewport: Twist selected, hidden Twist excluded, foreground box receives ray, draft arrow aligned.")
        }
        let priorActions = history.rows.count
        try scene.placeVRMLocalSpringForce(at: picked.hit)
        var force = try OffscreenCheck.value(scene.vrmForceDraft?.force, "the normal viewport action stages a load")
        let originalNodes = try OffscreenCheck.value(twist.avatar.localForceTargets(for: force.attachment), "author skin weights")
        force.directionInModel = [1, 0, 0]
        force.magnitude = 55
        scene.vrmForceDraft = .init(actor: twist.id, force: force)
        try OffscreenCheck.require(scene.vrm.localSpringForce(for: twist.id) == nil && history.rows.count == priorActions,
                                   "selection and parameter edits append no action and do not write a load")
        try scene.applyVRMForceDraft(for: twist.id)
        try OffscreenCheck.require(history.rows.count == priorActions + 1, "apply records one joint action")
        try await history.undo()
        try OffscreenCheck.require(scene.vrm.localSpringForce(for: twist.id) == nil && scene.vrmForceDraft == nil,
                                   "one undo removes the whole force")
        try await history.redo()
        let still = try actor(in: scene, id: twist.id)
        let marker = try OffscreenCheck.value(still.localForceMarker(at: force.attachment), "surface marker")
        let actual = try OffscreenCheck.value(still.surfacePosition(force.attachment), "actual skinned pick point")
        let stillMeshes = try still.photoObjects().map { $0.mesh.positions }
        try OffscreenCheck.require(stillMeshes == before.map { $0.mesh.positions } &&
                                   simd_distance(marker.position, actual) < 0.00001,
                                   "applying force while paused draws a marker without moving the mesh")

        scene.isPaused = false
        reference.isPaused = false
        let step = Float(VRMSpringBone.Simulation.step)
        scene.advance(by: step * 8)
        reference.advance(by: step * 8)
        let posed = try actor(in: scene, id: twist.id).photoObjects()
        let ordinary = try actor(in: reference, id: twist.id).photoObjects()
        let loadedHair = try OffscreenCheck.value(posed.last, "original Twist hair mesh")
        let freeHair = try OffscreenCheck.value(ordinary.last, "unforced hair mesh at the same time")
        let hairDisplacement = maximumDistance(loadedHair.mesh.positions, freeHair.mesh.positions)
        let other = try scene.makeProjectDocument(photography: photo).avatars.first { $0.id == alicia.id }
        let referenceOther = try reference.makeProjectDocument(photography: photo).avatars.first { $0.id == alicia.id }
        try OffscreenCheck.require(hairDisplacement > 0.001 &&
                                   posed.dropLast().map { $0.mesh.positions } == ordinary.dropLast().map { $0.mesh.positions } &&
                                   other?.springCheckpoint == referenceOther?.springCheckpoint,
                                   "real hair moves while the face, clothes and other actor stay exact")

        let movedHit = try await forceHit(in: scene, actorID: twist.id, avoiding: Set(originalNodes.keys))
        try scene.placeVRMLocalSpringForce(at: movedHit.hit)
        try OffscreenCheck.require(scene.vrm.localSpringForce(for: twist.id) == force,
                                   "repicking leaves the applied force on its original strand until apply")
        try scene.applyVRMForceDraft(for: twist.id)
        let moved = try OffscreenCheck.value(scene.vrm.localSpringForce(for: twist.id), "repicked force location")
        try OffscreenCheck.require(moved.attachment != force.attachment && moved.directionInModel == force.directionInModel &&
                                   moved.magnitude == force.magnitude,
                                   "moving the point to a different actual strand keeps force settings")
        try await history.undo()
        try OffscreenCheck.require(scene.vrm.localSpringForce(for: twist.id) == force, "undo restores the prior point")
        try await history.redo()
        var edited = moved
        edited.directionInModel = [-1, 0, 0]
        edited.magnitude = 43
        try scene.editVRMLocalSpringForce(edited, for: twist.id, action: "反向调整人物施力")
        try await history.undo()
        try OffscreenCheck.require(scene.vrm.localSpringForce(for: twist.id) == moved, "one undo restores the previous direction and strength")
        try await history.redo()

        let file = output.appendingPathComponent("actors-local-force.balloonbox.json")
        try scene.makeProjectDocument(photography: photo).write(to: file)
        let reopened = SceneState()
        try await reopened.open(SceneDocument.read(from: file))
        try OffscreenCheck.require(reopened.vrm.localSpringForce(for: twist.id) == edited &&
                                   reopened.vrm.localSpringForce(for: alicia.id) == nil,
                                   "reopen keeps the load on the owning actor")
        reopened.isPaused = false
        scene.advance(by: step)
        reopened.advance(by: step)
        let continued = try scene.makeProjectDocument(photography: photo)
        let restored = try reopened.makeProjectDocument(photography: photo)
        try OffscreenCheck.require(continued.avatars == restored.avatars,
                                   "first resumed step is exact and no force remains on the previous strand")

        scene.vrm.setSpringPaused(true, for: twist.id)
        let paused = scene.vrm.springStepCounts
        scene.advance(by: step * 4)
        try OffscreenCheck.require(scene.vrm.springStepCounts[twist.id] == paused[twist.id] &&
                                   (scene.vrm.springStepCounts[alicia.id] ?? 0) > (paused[alicia.id] ?? 0),
                                   "the loaded actor's pause does not stop the other actor")
        scene.vrm.setSpringPaused(false, for: twist.id)

        let hair = Surface(node: 2, primitive: 0, triangle: 331, barycentric: centroid)
        let currentTwist = try actor(in: scene, id: twist.id)
        let head = try OffscreenCheck.value(currentTwist.authorContacts(on: hair).first { $0.node == 25 }, "authored head sphere")
        let hairPoint = try OffscreenCheck.value(currentTwist.surfacePosition(hair), "actual hair point")
        let anchor = try scene.vrm.makeSurfaceAnchor(hair, at: hairPoint, for: twist.id)
        let inside = VRMPhotoStage.SurfaceAnchor(id: anchor.id, attachment: hair, targetInModel: head.start, isEnabled: true)
        try scene.editVRMAnchors([inside], for: twist.id, action: "把锚点拖入碰撞体")
        let blocked = scene.vrm.springStepCounts
        scene.advance(by: step * 4)
        try OffscreenCheck.require(scene.penetrationHighlightIDs == [twist.id] &&
                                   scene.vrm.springStepCounts[twist.id] == blocked[twist.id] &&
                                   (scene.vrm.springStepCounts[alicia.id] ?? 0) > (blocked[alicia.id] ?? 0) &&
                                   scene.vrm.localSpringForce(for: twist.id) == edited,
                                   "an anchor conflict holds the loaded actor and leaves the configured force available")
        try scene.editVRMAnchors([], for: twist.id, action: "移除冲突锚点")
        let poseFile = output.appendingPathComponent("Twist-while-driven.bbpose")
        try scene.vrm.makePosePreset(for: twist.id, includingSpringPlayback: true).write(to: poseFile)
        let poseJSON = try String(contentsOf: poseFile, encoding: .utf8)
        let preset = try VRMPosePreset.read(from: poseFile)
        try scene.applyVRMPosePreset(preset, to: twist.id)
        try OffscreenCheck.require(!poseJSON.contains("springForce") && scene.vrm.localSpringForce(for: twist.id) == edited,
                                   "the portable pose stores the shown spring state without copying project force settings")
        var disabled = edited
        disabled.enabled = false
        try scene.setVRMLocalSpringForceEnabled(false, for: twist.id)
        let disabledProject = try scene.makeProjectDocument(photography: photo)
        let disabledFile = output.appendingPathComponent("actors-disabled-force.balloonbox.json")
        try disabledProject.write(to: disabledFile)
        let decoded = try SceneDocument.read(from: disabledFile)
        try OffscreenCheck.require(decoded.avatars.first { $0.id == twist.id }?.springForce == disabled,
                                   "disabled force remembers its point and settings in the same version")
        let actionsBeforeRepick = history.rows.count
        try scene.placeVRMLocalSpringForce(at: picked.hit)
        let disabledDraft = try OffscreenCheck.value(scene.shownVRMSpringForce(for: twist.id), "repicked draft in the inspector")
        try OffscreenCheck.require(!disabledDraft.isEnabled && disabledDraft.attachment == force.attachment,
                                   "repicking identifies the new strand and shows the inherited disabled setting")
        try scene.setVRMLocalSpringForceEnabled(true, for: twist.id)
        let enabledDraft = try OffscreenCheck.value(scene.shownVRMSpringForce(for: twist.id), "enabled draft in the inspector")
        try OffscreenCheck.require(enabledDraft.isEnabled && enabledDraft.attachment == disabledDraft.attachment &&
                                   scene.vrm.localSpringForce(for: twist.id) == disabled &&
                                   history.rows.count == actionsBeforeRepick,
                                   "toggling an uncommitted repick leaves the applied load and history alone")
        scene.vrmForceDraft = nil
        try OffscreenCheck.require(scene.shownVRMSpringForce(for: twist.id) == disabled,
                                   "cancel keeps the original strand disabled")
        try scene.placeVRMLocalSpringForce(at: picked.hit)
        try scene.setVRMLocalSpringForceEnabled(true, for: twist.id)
        try scene.applyVRMForceDraft(for: twist.id)
        try OffscreenCheck.require(scene.vrm.localSpringForce(for: twist.id) == enabledDraft && scene.vrmForceDraft == nil &&
                                   history.rows.count == actionsBeforeRepick + 1,
                                   "one apply commits both the new strand and its enabled state")
        try await history.undo()
        try OffscreenCheck.require(scene.vrm.localSpringForce(for: twist.id) == disabled,
                                   "one undo restores the previous strand and its disabled state")
        try await history.undo()
        try OffscreenCheck.require(scene.vrm.localSpringForce(for: twist.id) == edited, "undo re-enables the stored force")
        try scene.editVRMLocalSpringForce(nil, for: twist.id, action: "移除人物局部施力")
        try OffscreenCheck.require(scene.vrm.localSpringForce(for: twist.id) == nil, "remove clears the force")
        try await history.undo()
        try OffscreenCheck.require(scene.vrm.localSpringForce(for: twist.id) == edited, "undo restores the removed force")
        print("Twist actual hair changed by \(hairDisplacement * 1_000) mm; picked segments \(originalNodes.keys.sorted()).")
        print("Reposition, direction and strength, undo/redo, project next step, independent pause/contact, and pose separation passed.")
    }

    static func checkPausedSpringPosing(project: URL, output: URL, checkNative: Bool) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        try await scene.open(SceneDocument.read(from: project))
        let photo = PhotoBackground()
        scene.installActionHistory(photography: photo, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "workspace history")
        let actors = scene.vrm.subjects
        let twist = try OffscreenCheck.value(actors.first { $0.avatar.version == .modern }, "Twist original")
        let alicia = try OffscreenCheck.value(actors.first { $0.avatar.version == .legacy }, "Alicia original")
        scene.selection = twist.id
        scene.isPaused = false
        let step = Float(VRMSpringBone.Simulation.step)
        scene.advance(by: step * 6)
        scene.vrm.setSpringPaused(true, for: twist.id)

        func current(_ scene: SceneState) throws -> VRMPhotoSubject {
            try OffscreenCheck.value(scene.vrm.subject(withID: twist.id), "Twist in the workspace")
        }

        let subject = try current(scene)
        let probe = VRMPhotoStage.SurfaceAnchor.SurfacePoint(node: 2, primitive: 0, triangle: 331,
                                                            barycentric: SIMD3(repeating: 1.0 / 3))
        let center = try OffscreenCheck.value(subject.surfacePosition(probe), "real source hair surface")
        let viewport: WorkspaceARView?
        if checkNative {
            guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
            let app = NSApplication.shared
            try OffscreenCheck.require(app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited),
                                       "work without a visible window")
            let native = WorkspaceARView(frame: NSRect(x: 0, y: 0, width: 540, height: 360))
            _ = try await sample(native, scene: scene)
            viewport = native
        } else {
            viewport = nil
        }
        let parts = try subject.photoObjects()
        var picked: WorkspaceSurfacePicker.Hit?
        for axis: SIMD3<Float> in [[0, 0, 1], [1, 0, 0], [0, 0, -1], [-1, 0, 0]] {
            let origin = center + 0.7 * axis
            let hit: WorkspaceSurfacePicker.Hit?
            if let viewport {
                hit = await viewport.pickDisplayedSurface(in: scene, origin: origin, direction: -axis)
            } else {
                hit = await WorkspaceSurfacePicker.pick(in: scene, origin: origin, direction: -axis)
            }
            guard let hit, hit.objectID == twist.id, hit.triangle.partIndex == parts.count - 1,
                  subject.avatar.anchorSurface(part: hit.triangle.partIndex, triangle: hit.triangle.sourceFace,
                                               barycentric: hit.triangle.barycentric) != nil else { continue }
            picked = hit
            break
        }
        let hit = try OffscreenCheck.value(picked, "visible hair wins the same workspace ray")
        try scene.selectVRMSpringPose(at: hit)
        let selection = try OffscreenCheck.value(scene.selectedVRMSpringPosePick, "surface resolves to a real spring bone")
        let contacts = try subject.authorContacts(on: selection.surface)
        let upperLimit = contacts.map { max($0.start.y, $0.end.y) + $0.radius }.max() ?? 0
        let target = SIMD3<Float>(0, upperLimit + 0.13, 0)
        let held = VRMPhotoStage.SurfaceAnchor(id: UUID(), attachment: selection.surface, targetInModel: target, isEnabled: true)
        try scene.editVRMAnchors([held], for: twist.id, action: "固定发束末端")

        func segment() throws -> (head: SIMD3<Float>, tail: SIMD3<Float>) {
            try OffscreenCheck.value(scene.vrm.displayedSpringSegment(for: selection.node, actor: twist.id), "real displayed spring segment")
        }
        let beforeMeshes = try current(scene).photoObjects().map { $0.mesh.positions }
        let beforeBone = try segment()
        let beforePose = simd_distance(beforeBone.head, beforeBone.tail)
        let beforeSteps = scene.vrm.springStepCounts
        let beforeAngles = try OffscreenCheck.value(scene.vrm.springSwingAngles(for: selection.node, actor: twist.id), "current swing control")
        let token = try OffscreenCheck.value(history.begin("微调人物弹簧骨姿势", holdsPhotographyPreview: true), "one slider gesture")
        var angles = beforeAngles
        angles.y += beforeAngles.y < 45 ? 8 : -8
        try scene.vrm.setSpringSwing(angles, for: selection.node, actor: twist.id)
        angles.y += beforeAngles.y < 45 ? 11 : -11
        try scene.vrm.setSpringSwing(angles, for: selection.node, actor: twist.id)
        try OffscreenCheck.require(history.end(token), "one undoable swing gesture")
        let edited = try current(scene)
        let afterMeshes = try edited.photoObjects().map { $0.mesh.positions }
        let afterBone = try segment()
        let lengthError = abs(beforePose - simd_distance(afterBone.head, afterBone.tail))
        let beforeHair = try OffscreenCheck.value(beforeMeshes.last, "Twist hair mesh")
        let afterHair = try OffscreenCheck.value(afterMeshes.last, "posed Twist hair mesh")
        let drift = maximumDistance(beforeHair, afterHair)
        let pinPoint = try OffscreenCheck.value(edited.surfacePosition(selection.surface), "active displayed anchor")
        let pinError = simd_distance(pinPoint, edited.position + edited.orientation.act(target))
        try OffscreenCheck.require(lengthError < 0.000002 && drift > 0.001 && pinError < 0.00002 &&
                                   beforeMeshes.dropLast() == afterMeshes.dropLast() &&
                                   scene.vrm.springStepCounts == beforeSteps && scene.vrm.localSpringForce(for: twist.id) == nil,
                                   "direct paused swing moves only hair, preserves segment length and keeps the anchor fixed")
        scene.advance(by: step * 4)
        try OffscreenCheck.require(scene.vrm.springStepCounts[twist.id] == beforeSteps[twist.id] &&
            (scene.vrm.springStepCounts[alicia.id] ?? 0) > (beforeSteps[alicia.id] ?? 0),
            "Alicia continues while Twist keeps the edited frame")

        try await history.undo()
        let undone = try current(scene).photoObjects().map { $0.mesh.positions }
        try OffscreenCheck.require(undone == beforeMeshes, "undo restores the exact pre-gesture mesh")
        try await history.redo()
        let redone = try current(scene).photoObjects().map { $0.mesh.positions }
        try OffscreenCheck.require(redone == afterMeshes, "redo restores the exact posed mesh")
        let poseFile = output.appendingPathComponent("Twist-paused-swing.bbpose")
        try scene.vrm.makePosePreset(for: twist.id, includingSpringPlayback: true).write(to: poseFile)
        try scene.vrm.setSpringSwing(beforeAngles, for: selection.node, actor: twist.id)
        try scene.applyVRMPosePreset(VRMPosePreset.read(from: poseFile), to: twist.id)
        let reapplied = try current(scene).photoObjects().map { $0.mesh.positions }
        try OffscreenCheck.require(reapplied == afterMeshes, "standalone pose reapplies the actual posed hair")
        let file = output.appendingPathComponent("paused-swing-project.balloonbox.json")
        try scene.makeProjectDocument(photography: photo).write(to: file)
        let reopened = SceneState()
        try await reopened.open(SceneDocument.read(from: file))
        let restored = try current(reopened).photoObjects().map { $0.mesh.positions }
        try OffscreenCheck.require(restored == afterMeshes && reopened.vrm.isSpringPaused(for: twist.id) &&
                                   reopened.vrm.anchors(for: twist.id) == [held], "reopen restores the local pause, mesh and anchor")

        scene.vrm.setSpringPaused(false, for: twist.id)
        reopened.isPaused = false
        reopened.vrm.setSpringPaused(false, for: twist.id)
        scene.advance(by: step)
        reopened.advance(by: step)
        let continued = try current(scene).photoObjects().map { $0.mesh.positions }
        let continuedAfterReopen = try current(reopened).photoObjects().map { $0.mesh.positions }
        try OffscreenCheck.require(continued == continuedAfterReopen, "the next step continues exactly after re-open")
        print("Twist live spring node \(selection.node): hair changed \(drift * 1_000) mm; bone-length error \(lengthError) m; anchor error \(pinError) m.")
        print("Alicia continued. One slider gesture, exact undo/redo, pose application, project re-open and resumed step passed.")
    }

    private static func sample(_ viewport: WorkspaceARView, scene: SceneState) async throws -> MatchedPose {
        let subject = try OffscreenCheck.value(scene.vrm.subject, "immutable current photo and editor pose")
        viewport.syncForOffscreenCheck(scene)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while viewport.offscreenAvatarPoseID != subject.poseID && clock.now < deadline {
            if let error = viewport.offscreenAvatarError { throw OffscreenCheck(step: "native VRM mesh update: \(error)") }
            try await Task.sleep(for: .milliseconds(8))
        }
        try OffscreenCheck.require(viewport.offscreenAvatarPoseID == subject.poseID, "native viewport reaches the same requested pose ID")
        let bridge = try OffscreenCheck.value(viewport.offscreenAvatar, "native VRM bridge")
        let nativeModel = try OffscreenCheck.value(bridge.modelEntities.first, "RealityKit VRM ModelEntity")
        let component = try OffscreenCheck.value(nativeModel.model, "RealityKit VRM ModelComponent")
        let mesh = try OffscreenCheck.value(component.mesh.lowLevelMesh, "native allocated vertex/index buffers")
        let allocation = try OffscreenCheck.value(bridge.allocatedMesh, "vertex buffer allocation used by the bridge")
        let expected = try subject.photoObjects()
        let native = bridge.readback()
        try OffscreenCheck.require(bridge.id == subject.id && bridge.root.name == subject.id.uuidString &&
                                   nativeModel.parent === bridge.root && bridge.modelEntities.count == 1 &&
                                   mesh.parts.count == expected.count && native.count == expected.count &&
                                   component.materials.count == expected.count && !native.isEmpty,
                                   "real native draw parts and shared photography parts have one common lookup identity")
        let world = nativeModel.transformMatrix(relativeTo: nil)
        let roundoff = 128 * Float.ulpOfOne * max(1, simd_length(subject.position), simd_length(subject.avatar.size))
        try OffscreenCheck.require(simd_distance(bridge.root.position, subject.position) < roundoff &&
                                   abs(abs(simd_dot(bridge.root.orientation.vector, subject.orientation.vector)) - 1) < roundoff,
                                   "native UUID root takes photography world position and orientation")
        var maxError: Float = 0
        for (index, part) in expected.enumerated() {
            let actual = native[index]
            try OffscreenCheck.require(actual.indices == part.mesh.indices && actual.positions.count == part.mesh.positions.count,
                                       "real mesh part \(index) index ordering and vertex counts match the source snapshot")
            let tint: NSColor
            if part.material != nil {
                tint = try OffscreenCheck.value((component.materials[index] as? PhysicallyBasedMaterial)?.baseColor.tint,
                                                  "native authored VRM base tint")
            } else {
                tint = try OffscreenCheck.value((component.materials[index] as? SimpleMaterial)?.color.tint,
                                                  "native legacy VRM base tint")
            }
            let color = try OffscreenCheck.value(tint.usingColorSpace(.sRGB), "RealityKit base tint in sRGB")
            let actualColor = SIMD4<Float>(Float(color.redComponent), Float(color.greenComponent),
                                           Float(color.blueComponent), Float(color.alphaComponent)) * 255
            try OffscreenCheck.require(simd_distance(actualColor, SIMD4<Float>(part.color)) < 128 * Float.ulpOfOne * 255,
                                       "the native material uses the shared base color")
            for (uploaded, input) in zip(actual.positions, part.mesh.positions) {
                let reference = part.position + part.orientation.act(input * part.size)
                maxError = max(maxError, simd_distance(point(world, uploaded), reference))
            }
        }
        try OffscreenCheck.require(maxError < roundoff, "native world-space vertices match the current photo snapshot at floating-point roundoff")
        return MatchedPose(subject: subject, bridge: bridge, model: nativeModel, mesh: allocation, native: native, worldError: maxError)
    }

    private static func checkLayer(_ scene: SceneState, selected: UUID, balloon: UUID) throws {
        try OffscreenCheck.require(scene.selection == selected && scene.selectedObject?.id == selected && scene.selectedObject?.kind == .vrm &&
                                   scene.workspaceObjects.map(\.id) == [balloon, selected] && scene.objects.map(\.id) == [balloon],
                                   "layer and selection have one shared VRM UUID alongside the real balloon")
    }

    private static func sameNativeMesh(_ a: MatchedPose, _ b: MatchedPose) throws {
        try OffscreenCheck.require(a.subject.id == b.subject.id && a.bridge === b.bridge && a.model === b.model && a.mesh === b.mesh,
                                   "what moves is the original native mesh, preserving the UUID and GPU resource")
    }

    private static func checkPicking(_ viewport: WorkspaceARView, scene: SceneState, avatar: MatchedPose, balloon: SceneObject) throws
        -> (avatar: Bool, balloon: Bool) {
        defer { scene.selection = avatar.subject.id }
        scene.selection = balloon.id
        let avatarTargets = avatar.mesh.parts.map { point(avatar.bridge.root.transform.matrix, $0.bounds.center) }
        func guess(_ point: Point) -> UUID? {
            viewport.offscreenPick(origin: point + [0, 0, 3], direction: [0, 0, -1])
        }
        let avatarHits = avatarTargets.compactMap(guess)
        let avatarSelection = scene.selection
        let balloonHit = guess(balloon.position)
        try OffscreenCheck.require(!avatarHits.isEmpty && avatarHits.allSatisfy { $0 == avatar.subject.id } && balloonHit == balloon.id,
                                   "native raycasts hit both objects and resolve to their correct shared owners")
        try OffscreenCheck.require(avatarSelection == avatar.subject.id && scene.selection == balloon.id,
                                   "native picks change the same layer selection in both directions")
        return (!avatarHits.isEmpty, balloonHit != nil)
    }

    private static func point(_ matrix: simd_float4x4, _ position: Point) -> Point {
        let vector = matrix * SIMD4(position, 1)
        return [vector.x, vector.y, vector.z]
    }

    private static func displacement(_ a: [PhotoMesh], _ b: [PhotoMesh]) -> Float {
        zip(a, b).reduce(0) { max($0, maximumDistance($1.0.positions, $1.1.positions)) }
    }

    private static func maximumDistance(_ a: [Point], _ b: [Point]) -> Float {
        zip(a, b).reduce(0) { max($0, simd_distance($1.0, $1.1)) }
    }

    private static func render(_ photography: PhotoBackground, camera: WorkspaceCamera, objects: [SceneObject], subject: VRMPhotoSubject) async throws
        -> (image: CGImage, pixels: [UInt8]) {
        let frame = try await photography.render(objects: objects, longestEdge: 520, vrm: subject, workspaceCamera: camera)
        return (frame.image, try RGBAImage(frame.image).bytes)
    }

    private static func write(_ image: CGImage, to url: URL) throws {
        let file = try OffscreenCheck.value(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil),
                                            "create VRM workspace photo preview PNG")
        CGImageDestinationAddImage(file, image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(file), "write VRM workspace photo preview PNG")
    }
}
