#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import Foundation
import ImageIO
import Metal
import RealityKit
import UniformTypeIdentifiers
import simd

@MainActor
enum MembranePhotoCheck {
    private static let step: Float = 1 / 120
    private static let center: SIMD3<Float> = [0, 1.3, 0]
    private static let startFace: Float = -0.30
    private static let pressedFace: Float = -0.20
    private static let longestEdge = 601

    private struct Frames {
        let preview: RGBAImage
        let still: RGBAImage
        let rays: PhotoTransmissionEvidence

        func hasSamePixels(as other: Self) -> Bool {
            preview.bytes == other.preview.bytes && still.bytes == other.still.bytes
        }
    }

    private struct Outline: Encodable {
        let previewPixels: Int
        let stillCenterRays: Int
        let previewLeftEdge: Int
        let stillLeftEdge: Int
    }

    private struct OutlineSamples {
        let preview: Set<Int>
        let still: Set<Int>

        func describe(width: Int) -> Outline {
            Outline(previewPixels: preview.count, stillCenterRays: still.count,
                    previewLeftEdge: preview.map { $0 % width }.min() ?? width,
                    stillLeftEdge: still.map { $0 % width }.min() ?? width)
        }
    }

    private struct Report: Encodable {
        let asset: String
        let frameDimensions: [Int]
        let cameraEyeMetres: [Float]
        let balloonCenterMetres: [Float]
        let padFaceStartMetres: Float
        let padFacePressedMetres: Float
        let experimentalCageVertices: Int
        let displayVertices: Int
        let displayTriangles: Int
        let outlines: [String: Outline]
        let isolatedPreviewOutlinePixelsChanged: Int
        let isolatedStillOutlineRaysChanged: Int
        let pressureSidePreviewPixelsVacated: Int
        let pressureSideStillRaysVacated: Int
        let sameScenePreviewPixelsChanged: Int
        let sameSceneStillPixelsChanged: Int
        let sameSceneStillBalloonRaysWithChangedHit: Int
        let cageRMSMetres: [String: Double]
        let stepCounts: [String: Int]
        let switchingOffRestoresHeart: Bool
    }

    static func run(modelURL: URL, outputDirectory: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let scene = SceneState()
        scene.isPaused = true
        let balloon = try OffscreenCheck.value(scene.selectedObject, "default balloon")
        let id = balloon.id
        let padID = try await scene.importModel(from: modelURL)
        let pad = try object(scene, id: padID)
        guard case .imported(let model) = pad.kind else { throw OffscreenCheck(step: "native ContactPads import") }
        let rightFace = try tallPadFace(model)
        scene.setPosition(center, for: id)
        scene.setFixed(false, for: id)
        let unpinned = try object(scene, id: id)
        try OffscreenCheck.require(!unpinned.fixed, "paused positioning allows unpinning")
        scene.setFixed(true, for: id)
        scene.setRotation([6, 0, 0], for: padID)
        setFace(startFace, localFace: rightFace, scene: scene, id: padID)
        let camera = WorkspaceCamera(focus: center, yaw: 0, tilt: 0, distance: 1.85)
        scene.editorCamera = camera
        let photo = PhotoBackground()
        photo.presentScene(camera: camera)
        let ordinary = try await render(photo, scene: scene, objects: [try object(scene, id: id)])
        let studio = try await render(photo, scene: scene, objects: [])
        scene.setExperimentalMembrane(true, for: id)
        let rest = try surface(scene, id: id)
        let restOnly = try await render(photo, scene: scene, objects: [try object(scene, id: id)])
        let restScene = try await render(photo, scene: scene, objects: scene.objects)
        let restSamples = try silhouette(restOnly, studio: studio, id: id)
        let ordinarySamples = try silhouette(ordinary, studio: studio, id: id)
        let width = restOnly.still.width
        let restOutline = restSamples.describe(width: width)
        try OffscreenCheck.require(restSamples.preview == ordinarySamples.preview && restSamples.still == ordinarySamples.still &&
                                   rest.rmsDisplacement == 0, "the experimental rest shape preserves the Heart P3 outline")

        scene.isPaused = false
        for tick in 1...12 {
            let face = startFace + Float(tick) / 12 * (pressedFace - startFace)
            setFace(face, localFace: rightFace, scene: scene, id: padID)
            scene.advance(by: step)
        }
        for _ in 0..<12 { scene.advance(by: step) }
        let pressed = try surface(scene, id: id)
        let fixed = try object(scene, id: id)
        try OffscreenCheck.require(fixed.position == center && fixed.fixed && pressed.stepCount == rest.stepCount + 24 &&
                                   pressed.positions != rest.positions && pressed.rmsDisplacement > rest.rmsDisplacement,
                                   "the finite face deforms the membrane in the workspace while the center remains fixed")
        let pressedOnly = try await render(photo, scene: scene, objects: [fixed])
        let pressedScene = try await render(photo, scene: scene, objects: scene.objects)
        let pressedControl = try await render(photo, scene: scene, objects: scene.objects, override: [id: rest])
        let pressedSamples = try silhouette(pressedOnly, studio: studio, id: id)
        let pressedOutline = pressedSamples.describe(width: width)
        let previewOutlineChanges = pressedSamples.preview.symmetricDifference(restSamples.preview).count
        let stillOutlineChanges = pressedSamples.still.symmetricDifference(restSamples.still).count
        let previewVacated = restSamples.preview.subtracting(pressedSamples.preview).count { $0 % width < width / 2 }
        let stillVacated = restSamples.still.subtracting(pressedSamples.still).count { $0 % width < width / 2 }
        try OffscreenCheck.require(previewOutlineChanges > 0 && stillOutlineChanges > 0 &&
                                   previewVacated > 0 && stillVacated > 0,
                                   "both renderers show the pressure side retreating in the isolated outline")
        let scenePreviewChanges = changed(pressedControl.preview, pressedScene.preview)
        let sceneStillChanges = changed(pressedControl.still, pressedScene.still)
        let rayChanges = changedHits(pressedControl.rays, pressedScene.rays, id: id)
        try OffscreenCheck.require(scenePreviewChanges > 0 && sceneStillChanges > 0 && rayChanges > 0,
                                   "with identical props and camera, the live membrane changes visible scene color and ray hits")
        let display = pressed.displayMesh
        let native = try pressed.makeDisplayMesh().contents
        let nativeParts = native.models.flatMap { Array($0.parts) }
        let nativeVertices = nativeParts.flatMap { $0.positions.elements }
        let nativeIndices = nativeParts.reduce(0) { $0 + ($1.triangleIndices?.count ?? 0) }
        try OffscreenCheck.require(Set(nativeVertices) == Set(display.positions) && nativeIndices == display.indices.count,
                                   "the native viewport mesh preserves the same display positions and triangle count")

        scene.isPaused = true
        scene.advance(by: 12 * step)
        let frozen = try surface(scene, id: id)
        let frozenOnly = try await render(photo, scene: scene, objects: [fixed])
        let frozenScene = try await render(photo, scene: scene, objects: scene.objects)
        try OffscreenCheck.require(frozen.positions == pressed.positions && frozen.stepCount == pressed.stepCount &&
                                   frozen.displayMesh.positions == display.positions && frozenOnly.hasSamePixels(as: pressedOnly) &&
                                   frozenScene.hasSamePixels(as: pressedScene),
                                   "pause holds geometry and every preview and still pixel")

        scene.isPaused = false
        for tick in 1...12 {
            let face = pressedFace + Float(tick) / 12 * (startFace - pressedFace)
            setFace(face, localFace: rightFace, scene: scene, id: padID)
            scene.advance(by: step)
        }
        var reboundPeak = try surface(scene, id: id).rmsDisplacement
        for _ in 0..<40 {
            for _ in 0..<12 { scene.advance(by: step) }
            reboundPeak = max(reboundPeak, try surface(scene, id: id).rmsDisplacement)
        }
        let settled = try surface(scene, id: id)
        let settledOnly = try await render(photo, scene: scene, objects: [try object(scene, id: id)])
        let settledScene = try await render(photo, scene: scene, objects: scene.objects)
        let settledSamples = try silhouette(settledOnly, studio: studio, id: id)
        let settledOutline = settledSamples.describe(width: width)
        try OffscreenCheck.require(settled.rmsDisplacement < pressed.rmsDisplacement && settled.rmsDisplacement < reboundPeak &&
                                   settledSamples.preview.symmetricDifference(restSamples.preview).count < previewOutlineChanges &&
                                   settledSamples.still.symmetricDifference(restSamples.still).count < stillOutlineChanges,
                                   "releasing the pad restores the outline toward its rest shape in preview and still")
        let prior = try await render(photo, scene: scene, objects: [fixed], override: [id: pressed])
        try OffscreenCheck.require(prior.hasSamePixels(as: pressedOnly),
                                   "captured pressed snapshots remain immutable through rebound")
        scene.setExperimentalMembrane(false, for: id)
        let fallback = try await render(photo, scene: scene, objects: [try object(scene, id: id)])
        let ordinaryRestored = ordinary.hasSamePixels(as: fallback)
        try OffscreenCheck.require(scene.membrane(for: id) == nil && ordinaryRestored && photo.camera == camera,
                                   "turning the experiment off restores the original Heart P3 image at the same fixed camera")

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        for (label, isolated, combined) in [("rest", restOnly, restScene), ("pressed", pressedOnly, pressedScene),
                                           ("rebound", settledOnly, settledScene)] {
            try write(isolated.preview, to: outputDirectory.appendingPathComponent("\(label)-isolated-preview.png"))
            try write(isolated.still, to: outputDirectory.appendingPathComponent("\(label)-isolated-still.png"))
            try write(combined.preview, to: outputDirectory.appendingPathComponent("\(label)-scene-preview.png"))
            try write(combined.still, to: outputDirectory.appendingPathComponent("\(label)-scene-still.png"))
        }
        try write(pressedControl.still, to: outputDirectory.appendingPathComponent("pressed-scene-rest-surface-control.png"))
        let report = Report(asset: modelURL.lastPathComponent, frameDimensions: [width, restOnly.still.height],
                            cameraEyeMetres: xyz(camera.eye), balloonCenterMetres: xyz(center),
                            padFaceStartMetres: startFace, padFacePressedMetres: pressedFace,
                            experimentalCageVertices: pressed.positions.count, displayVertices: display.positions.count,
                            displayTriangles: display.indices.count / 3,
                            outlines: ["rest": restOutline, "pressed": pressedOutline, "rebound": settledOutline],
                            isolatedPreviewOutlinePixelsChanged: previewOutlineChanges,
                            isolatedStillOutlineRaysChanged: stillOutlineChanges,
                            pressureSidePreviewPixelsVacated: previewVacated, pressureSideStillRaysVacated: stillVacated,
                            sameScenePreviewPixelsChanged: scenePreviewChanges, sameSceneStillPixelsChanged: sceneStillChanges,
                            sameSceneStillBalloonRaysWithChangedHit: rayChanges,
                            cageRMSMetres: ["rest": rest.rmsDisplacement, "pressed": pressed.rmsDisplacement,
                                            "releasePeak": reboundPeak, "rebound": settled.rmsDisplacement],
                            stepCounts: ["rest": rest.stepCount, "pressed": pressed.stepCount,
                                         "paused": frozen.stepCount, "rebound": settled.stepCount],
                            switchingOffRestoresHeart: ordinaryRestored)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("membrane-photo.json"), options: .atomic)
        print("Membrane photography: \(previewOutlineChanges) changed preview outline pixels, \(stillOutlineChanges) still center rays; pause, rebound and fixed-camera fallback passed")
    }

    private static func tallPadFace(_ model: ImportedModel) throws -> Float {
        let geometry = model.photoParts()
        try OffscreenCheck.require(!geometry.isIncomplete && geometry.parts.count == 2, "two imported platform components")
        let tall = try OffscreenCheck.value(geometry.parts.first {
            $0.mesh.positions.allSatisfy { $0.x < 0 }
        }, "native TallPad geometry")
        let face = try OffscreenCheck.value(tall.mesh.positions.map(\.x).max(), "native TallPad right face")
        try OffscreenCheck.require(abs(face + 0.54) <= 4 * Float.ulpOfOne, "the face agrees with the centered source bounds")
        return face
    }

    private static func setFace(_ position: Float, localFace: Float, scene: SceneState, id: UUID) {
        // The roll leaves this face perpendicular to world X.
        scene.setPosition([position - localFace, 1.34, -0.22], for: id)
    }

    private static func object(_ scene: SceneState, id: UUID) throws -> SceneObject {
        try OffscreenCheck.value(scene.objects.first { $0.id == id }, "workspace object")
    }

    private static func surface(_ scene: SceneState, id: UUID) throws -> MembraneSnapshot {
        try OffscreenCheck.value(scene.membrane(for: id), "current membrane snapshot")
    }

    private static func render(_ photo: PhotoBackground, scene: SceneState, objects: [SceneObject],
                               override: [UUID: MembraneSnapshot]? = nil) async throws -> Frames {
        let surfaces = override ?? scene.membraneSurfaces
        photo.setPhotorealistic(false)
        let preview = try await photo.render(objects: objects, longestEdge: longestEdge, mode: photo.renderMode,
                                             workspaceCamera: scene.editorCamera, membraneSurfaces: surfaces)
        photo.setPhotorealistic(true)
        let still = try await photo.render(objects: objects, longestEdge: longestEdge, mode: photo.renderMode,
                                           captureEvidence: true, workspaceCamera: scene.editorCamera, membraneSurfaces: surfaces)
        let rays = try OffscreenCheck.value(still.transmission, "still center ray evidence")
        try OffscreenCheck.require(preview.incompleteModels.isEmpty && still.incompleteModels.isEmpty &&
                                   preview.image.width == rays.width && preview.image.height == rays.height &&
                                   still.image.width == rays.width && still.image.height == rays.height,
                                   "both renderers share the complete fitted camera frame")
        return try Frames(preview: RGBAImage(preview.image), still: RGBAImage(still.image), rays: rays)
    }

    private static func silhouette(_ frames: Frames, studio: Frames, id: UUID) throws -> OutlineSamples {
        let preview = Set((0..<(frames.preview.width * frames.preview.height)).filter { frames.preview[$0] != studio.preview[$0] })
        let still = Set(frames.rays.rays.compactMap { $0.value.terminalObject == id ? $0.key : nil })
        try OffscreenCheck.require(!preview.isEmpty && !still.isEmpty, "isolated experimental balloon occupies the frame")
        return OutlineSamples(preview: preview, still: still)
    }

    private static func changedHits(_ a: PhotoTransmissionEvidence, _ b: PhotoTransmissionEvidence, id: UUID) -> Int {
        (0..<(a.width * a.height)).count { index in
            let before = a.rays[index]
            let after = b.rays[index]
            guard before?.terminalObject == id || after?.terminalObject == id else { return false }
            return before?.terminalObject != after?.terminalObject || before?.terminalPoint != after?.terminalPoint
        }
    }

    private static func changed(_ a: RGBAImage, _ b: RGBAImage) -> Int {
        (0..<(a.width * a.height)).count { a[$0] != b[$0] }
    }

    private static func xyz(_ value: SIMD3<Float>) -> [Float] { [value.x, value.y, value.z] }

    private static func write(_ image: RGBAImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "open membrane photography output")
        }
        CGImageDestinationAddImage(destination, try image.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write membrane photography PNG")
    }
}
#endif
