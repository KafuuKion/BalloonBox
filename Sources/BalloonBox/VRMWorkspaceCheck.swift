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

    static func run(modelURL: URL, springURL: URL, outputDirectory: URL) async throws {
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
        try checkLayer(scene, selected: springID, balloon: balloon.id)
        try OffscreenCheck.require(springID != twist && viewport.offscreenEntity(twist) == nil && avatarRoot.parent == nil &&
                                   scene.vrm.springStepCount == 0 && springRest.native.count > 4 && springRest.native[4].positions.count == 6,
                                   "replacing the avatar removes the old root and starts the generated strand fresh")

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
        try OffscreenCheck.require(scene.selectedObject == nil && scene.workspaceObjects.map(\.id) == [balloon.id] &&
                                   viewport.offscreenAvatar == nil && viewport.offscreenEntity(balloon.id) === balloonRoot &&
                                   resumed.bridge.root.parent == nil && viewport.window == nil,
                                   "removing the avatar detaches only its UUID and native root without a window")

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
