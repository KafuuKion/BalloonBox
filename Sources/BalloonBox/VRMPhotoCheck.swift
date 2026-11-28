import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum VRMPhotoCheck {
    static func run(fixtures: URL, output: URL, depthPhoto: URL?) async throws {
        if (try? fixtures.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            if fixtures.pathExtension.lowercased() == "vrma" {
                let model = try OffscreenCheck.value(depthPhoto, "provide the official Twist VRM for the motion project save")
                let document = output.appendingPathComponent("vrm-motion.balloonbox.json")
                try await VRMMotionDocumentCheck.save(model: model, motion: fixtures, document: document, output: output)
                return
            }
            if fixtures.lastPathComponent.hasSuffix(".balloonbox.json") {
                if depthPhoto?.lastPathComponent == "--expect-missing" {
                    try await VRMMotionDocumentCheck.reopenMissing(document: fixtures, output: output)
                } else {
                    try await VRMMotionDocumentCheck.reopen(document: fixtures, output: output)
                }
                return
            }
            let source = try OffscreenCheck.value(depthPhoto, "provide a photo or a VRM animation for the Twist check")
            if source.lastPathComponent == "--hand-poses" {
                try await VRMHandPoseCheck.run(model: fixtures, output: output)
            } else if source.pathExtension.lowercased() == "vrma" {
                try await VRMAnimationCheck.run(model: fixtures, motion: source, output: output)
            } else {
                try await VRMPosePresetCheck.run(model: fixtures, photo: source, output: output)
            }
            return
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let scene = SceneState()
        scene.isPaused = true
        let balloon = try OffscreenCheck.value(scene.selectedObject, "Heart P3 balloon")
        scene.setFixed(false, for: balloon.id)
        let camera = WorkspaceCamera(focus: [0, 1.50, 0], yaw: 0, tilt: 0, distance: 5.10)
        scene.editorCamera = camera
        let photography = PhotoBackground()
        let stage = scene.vrm
        var modernCombined: [UInt8]?
        for (file, version, expression) in [("pose-1", VRMDocument.Version.modern, "happy"),
                                             ("pose-0", VRMDocument.Version.legacy, "joy")] {
            try await stage.load(from: fixtures.appendingPathComponent("\(file).vrm"), rightEdge: 0.32)
            photography.presentVRM(camera: scene.editorCamera)
            let subject = try OffscreenCheck.value(stage.subject, "VRM loaded via the photography import")
            try OffscreenCheck.require(subject.avatar.version == version && subject.avatar.triangleCount == 17 &&
                                       subject.avatar.expressions.contains(expression), "fixture version, surface, and expression")
            try OffscreenCheck.require(simd_distance(subject.avatar.size, [1.50, 1.80, 0.08]) < 0.0001 &&
                                       subject.position.x > 0.32 && photography.camera == camera,
                                       "VRM source scale and camera placement")
            stage.setPosition(0.46, axis: 0)
            stage.setPosition(1.50, axis: 1)
            stage.setPosition(1.25, axis: 2)

            let (front, overlap) = try await checkOverlap(scene: scene, stage: stage, photography: photography, inFront: true)
            try write(front.image, file: "\(file)-front", output: output)
            stage.setPosition(-1.25, axis: 2)
            let (behind, hidden) = try await checkOverlap(scene: scene, stage: stage, photography: photography, inFront: false)
            try write(behind.image, file: "\(file)-behind", output: output)
            stage.setPosition(1.25, axis: 2)

            let rest = try vertices(stage)
            try near(rest[0].mesh.positions[0], [-0.25, -0.70, -0.04], "rest arm vertex")
            stage.setExpression(expression, weight: 0.5)
            let half = try vertices(stage)
            try near(half[3].mesh.positions[8] - rest[3].mesh.positions[8], [0, -0.05, 0], "sparse mouth morph at 50%")
            stage.setExpression(expression, weight: 1)
            let expressed = try await photography.render(objects: scene.objects, vrm: stage.subject)
            try near(try vertices(stage)[0].mesh.positions[0], [-0.25, -0.70, 0.46], "full expression arm vertex")
            stage.setExpression(expression, weight: 0)
            stage.setAngle(90, axis: 2, bone: "leftUpperArm")
            let posed = try await photography.render(objects: scene.objects, vrm: stage.subject)
            try near(try vertices(stage)[0].mesh.positions[0], [-1.25, 0.30, -0.04], "manual arm pose vertex")
            stage.setExpression(expression, weight: 1)
            let combined = try await photography.render(objects: scene.objects, vrm: stage.subject)
            try near(try vertices(stage)[0].mesh.positions[0], [-1.25, 0.30, 0.46], "combined pose and expression arm vertex")
            let original = try RGBAImage(front.image)
            let colored = try RGBAImage(expressed.image)
            let posedPixels = try RGBAImage(posed.image)
            let changed = try RGBAImage(combined.image)
            try OffscreenCheck.require(original.bytes != colored.bytes && original.bytes != posedPixels.bytes &&
                                       changed.bytes != posedPixels.bytes && changed.bytes != colored.bytes,
                                       "expression and pose each change the rendered scene")
            if let modernCombined {
                try OffscreenCheck.require(modernCombined == changed.bytes, "VRM 0.x and 1.0 share the expected orientation and bindings")
            } else {
                modernCombined = changed.bytes
            }
            scene.editorCamera.yaw = 0.2
            scene.advance(by: 0.05)
            try OffscreenCheck.require(scene.isPaused && scene.selectedObject?.position == balloon.position && photography.camera == camera,
                                       "edits while paused preserve balloon position and the fixed camera")
            scene.editorCamera = camera
            try write(combined.image, file: "\(file)-pose-expression", output: output)
            print("VRM \(version.rawValue): \(subject.avatar.triangleCount) triangles, visible overlap=\(overlap), hidden overlap=\(hidden), pose and expression passed")
        }

        if let depthPhoto {
            try await checkPhotoDepth(depthPhoto, camera: camera, vrm: stage.subject, output: output)
        }
        let posed = try OffscreenCheck.value(stage.subject, "posed VRM for the static photo")
        try await checkStillOcclusion(posed: posed, camera: camera, photoURL: depthPhoto, output: output)

        let previous = stage.subject?.id
        let revision = stage.revision
        let bytes = try Data(contentsOf: fixtures.appendingPathComponent("pose-1.vrm"))
        let wrapped = output.appendingPathComponent("fixture.vrm.glb")
        try bytes.write(to: wrapped)
        let wrappedVersion = try VRMAvatar.load(from: wrapped).version
        try OffscreenCheck.require(wrappedVersion == .modern, "supported double-extension VRM")
        let truncated = output.appendingPathComponent("truncated.vrm")
        try bytes.dropLast().write(to: truncated)
        var rejected = false
        do {
            try await stage.load(from: truncated, rightEdge: 0)
        } catch {
            rejected = true
        }
        try OffscreenCheck.require(rejected && stage.subject?.id == previous && stage.subjects.count == 2 && stage.revision == revision,
                                   "truncated VRM leaves both imported portraits intact")
        stage.remove()
        try OffscreenCheck.require(stage.subjects.count == 1 && stage.subject?.avatar.version == .modern,
                                   "removing the active legacy VRM leaves the earlier modern portrait")
        stage.remove()
        try OffscreenCheck.require(stage.subject == nil, "removing the last VRM clears the portrait")
    }

    private static func vertices(_ stage: VRMPhotoStage) throws -> [PhotoObject] {
        let subject = try OffscreenCheck.value(stage.subject, "active VRM")
        let objects = try subject.photoObjects()
        try OffscreenCheck.require(objects.count == 4 && objects[0].mesh.positions.count == 3 &&
                                   objects[3].mesh.positions.count > 8, "VRM fixture primitive layout")
        return objects
    }

    private static func checkOverlap(scene: SceneState, stage: VRMPhotoStage, photography: PhotoBackground,
                                     inFront: Bool) async throws -> (PhotoBackground.Frame, Int) {
        let frame = try await photography.render(objects: scene.objects, vrm: stage.subject)
        let both = try RGBAImage(frame.image)
        let studio = try RGBAImage(await photography.render(objects: []).image)
        let avatar = try RGBAImage(await photography.render(objects: [], vrm: stage.subject).image)
        let balloon = try RGBAImage(await photography.render(objects: scene.objects).image)
        var overlap = 0
        var avatarOnly = 0
        var balloonOnly = 0
        for pixel in 0..<(studio.width * studio.height) {
            let hasAvatar = avatar[pixel] != studio[pixel]
            let hasBalloon = balloon[pixel] != studio[pixel]
            if hasAvatar && hasBalloon {
                overlap += 1
                let closer = inFront ? avatar[pixel] : balloon[pixel]
                try OffscreenCheck.require(both[pixel] == closer, "nearer object wins at shared camera pixel")
            } else if hasAvatar {
                avatarOnly += 1
                try OffscreenCheck.require(both[pixel] == avatar[pixel], "portrait remains visible outside the overlap")
            } else if hasBalloon {
                balloonOnly += 1
                try OffscreenCheck.require(both[pixel] == balloon[pixel], "balloon remains visible outside the overlap")
            }
        }
        try OffscreenCheck.require(overlap > 100 && avatarOnly > 100 && balloonOnly > 100,
                                   "both subjects and overlap are visible (overlap \(overlap), avatar \(avatarOnly), balloon \(balloonOnly))")
        return (frame, overlap)
    }

    private static func checkPhotoDepth(_ url: URL, camera: WorkspaceCamera, vrm: VRMPhotoSubject?, output: URL) async throws {
        let photography = PhotoBackground()
        try await photography.load(from: url, camera: camera)
        let photo = try OffscreenCheck.value(photography.photo, "HEIF for VRM depth comparison")
        let depth = try OffscreenCheck.value(photo.depth, "HEIF registered depth")
        let source = try RGBAImage(photo.color)
        let unaligned = try RGBAImage(await photography.render(objects: [], vrm: vrm).image)
        try OffscreenCheck.require(photography.selectReference(at: [0.5, 0.24]) &&
                                   photography.alignDepth(referenceMetres: 2.2), "align known near HEIF plane")
        let frame = try await photography.render(objects: [], vrm: vrm)
        let aligned = try RGBAImage(frame.image)
        var near = 0
        var far = 0
        for pixel in 0..<(source.width * source.height) where unaligned[pixel] != source[pixel] {
            guard let sample = depth.value(x: pixel % source.width, y: pixel / source.width,
                                           colorWidth: source.width, colorHeight: source.height) else { continue }
            if sample < 1.1 {
                try OffscreenCheck.require(aligned[pixel] == source[pixel], "HEIF near depth hides VRM")
                near += 1
            } else if sample > 3.9 {
                try OffscreenCheck.require(aligned[pixel] == unaligned[pixel], "VRM stays in front of far HEIF depth")
                far += 1
            }
        }
        try OffscreenCheck.require(near > 0 && far > 0, "avatar overlaps both depth regions")
        try write(frame.image, file: "vrm-photo-depth", output: output)
        print("VRM and HEIF depth: photo hides \(near) avatar pixels, preserves \(far) avatar pixels")
    }

    private static func checkStillOcclusion(posed: VRMPhotoSubject, camera: WorkspaceCamera,
                                           photoURL: URL?, output: URL) async throws {
        let arm = try OffscreenCheck.value(try posed.photoObjects().first, "posed triangle of the fixture's left arm")
        let vertices = arm.mesh.positions
        let localCenter = vertices.reduce(SIMD3<Float>.zero, +) / Float(vertices.count)
        let armCenter = arm.position + arm.orientation.act(localCenter * arm.size)
        var camera = camera
        camera.focus.x = armCenter.x
        camera.focus.y = armCenter.y
        let target = SceneObject(kind: .box, name: "Still occlusion target",
                                 position: armCenter + (armCenter - camera.eye) * 0.12, size: [0.18, 0.18, 0.18])
        let photography = PhotoBackground()
        if let photoURL {
            try await photography.load(from: photoURL, camera: camera)
        } else {
            photography.presentVRM(camera: camera)
        }
        photography.setPhotorealistic(true)
        var restArm = posed
        restArm.edit.angles.removeValue(forKey: "leftUpperArm")
        let longestEdge: Int? = photoURL == nil ? 256 : nil
        let restFrame = try await photography.render(objects: [target], longestEdge: longestEdge, mode: photography.renderMode,
                                                     captureEvidence: true, vrm: restArm)
        let posedFrame = try await photography.render(objects: [target], longestEdge: longestEdge, mode: photography.renderMode,
                                                      captureEvidence: true, vrm: posed)
        let restRays = try OffscreenCheck.value(restFrame.transmission, "rest arm static rays")
        let posedRays = try OffscreenCheck.value(posedFrame.transmission, "posed arm static rays")
        let restImage = try RGBAImage(restFrame.image)
        let posedImage = try RGBAImage(posedFrame.image)
        var covered = 0
        for (pixel, before) in restRays.rays where restImage[pixel] != posedImage[pixel] {
            let after = posedRays.rays[pixel]?.terminalObject
            if before.terminalObject == target.id && after == posed.id { covered += 1 }
        }
        try OffscreenCheck.require(covered > 0, "the posed arm occludes the target in the static photo")
        try write(restFrame.image, file: "vrm-static-rest-arm", output: output)
        try write(posedFrame.image, file: "vrm-static-posed-arm", output: output)
        print("VRM static photo: posed arm covers \(covered) target pixels")
    }

    private static func near(_ actual: SIMD3<Float>, _ expected: SIMD3<Float>, _ message: String) throws {
        try OffscreenCheck.require(simd_distance(actual, expected) < 0.0001, "\(message): \(actual), expected \(expected)")
    }

    private static func write(_ image: CGImage, file: String, output: URL) throws {
        let url = output.appendingPathComponent(file).appendingPathExtension("png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "create VRM preview PNG")
        }
        CGImageDestinationAddImage(destination, image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write VRM preview PNG")
    }
}
