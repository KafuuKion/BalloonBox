#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

/// Photoreal materials on the built-in Heart, a glass sphere and an optional imported balloon, several
/// coloured lights, and their save, reopen and undo, rendered without a window on a floor in front of
/// a row of stripes.
@MainActor
enum PhotoMaterialLightCheck {
    @MainActor
    struct Stage {
        let scene: SceneState
        let photography: PhotoBackground
        let heart: UUID
        let glass: UUID
        let round: UUID?
        /// The floor and stripes are render-only set pieces with their own sizes.
        let setPieces: [SceneObject]
        /// A small imported balloon is checked in its own close view.
        let closeUp: WorkspaceCamera?

        var floor: UUID { setPieces[0].id }
        var stripes: Set<UUID> { Set(setPieces.dropFirst().map(\.id)) }
        var objects: [SceneObject] { scene.objects + setPieces }
    }

    struct Frame {
        let image: CGImage
        let rgba: RGBAImage
        let linear: LinearPhotoImage
        let rays: PhotoTransmissionEvidence?

        /// SHA-256 of the half-float linear pixels, independent of PNG encoding.
        var digest: String {
            var hasher = SHA256()
            for index in 0..<(linear.width * linear.height) {
                var pixel = linear[index]
                withUnsafeBytes(of: &pixel) { hasher.update(bufferPointer: $0) }
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    static let longestEdge = 480

    static func run(output: URL, roundModel: URL?) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await checkFilmReflectsPassedSurface()
        let stage = try await makeStage(roundModel: roundModel)
        let defaults = try await renderDefaults(stage, output: output)
        try await checkFeatures(stage, defaults: defaults, output: output)
    }

    /// A single-sided VRM-style surface seen from behind lets the camera ray pass; a thin film behind it must
    /// still show that surface's front in its reflection (the two-sided cloth rule keeps passed faces out of
    /// later hits from the same point only).
    static func checkFilmReflectsPassedSurface() async throws {
        let camera = WorkspaceCamera(focus: [0, 1, 0], yaw: 0.3, tilt: 0.1, distance: 4)
        let forward = simd_normalize(camera.focus - camera.eye)
        func quad(at distance: Float, facing normal: SIMD3<Float>, id: UUID, material: PhotoMaterial?) -> PhotoObject {
            let mesh = PhotoMesh(positions: [[-0.5, -0.5, 0], [0.5, -0.5, 0], [0.5, 0.5, 0], [-0.5, 0.5, 0]],
                                 indices: [0, 1, 2, 0, 2, 3], normals: Array(repeating: [0, 0, 1], count: 4))
            return PhotoObject(mesh: mesh, position: camera.eye + distance * forward, size: [2, 2, 2],
                               orientation: simd_quatf(from: [0, 0, 1], to: normal), color: [255, 255, 255, 255],
                               objectID: id, material: material)
        }
        let surfaceID = UUID(), filmID = UUID()
        var surface = PhotoMaterial()
        surface.baseColorFactor = [1, 0, 0, 1]
        let objects = [quad(at: 1.5, facing: forward, id: surfaceID, material: surface),
                       quad(at: 2.5, facing: -forward, id: filmID, material: nil)]
        let film = PhotoMaterialParameters(surfaceColor: .one, opacity: 0, absorptionColor: .one, absorptionDensity: 0,
                                           filmThicknessMM: 0.1, refractiveIndex: 1.5, roughness: 0)
        let (width, height) = (64, 48)
        let space = try OffscreenCheck.value(CGColorSpace(name: CGColorSpace.sRGB), "sRGB")
        let context = try OffscreenCheck.value(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), "plate context")
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let plate = FixedCameraPhoto(color: try OffscreenCheck.value(context.makeImage(), "plate"), depth: nil,
                                     auxiliaryKind: nil, orientation: .up, auxiliaryUnavailable: false)
        let (_, evidence, _) = try await renderPhotoTransmission(objects, membranes: [filmID: .custom(film)], camera: camera,
            photo: plate, depthScale: nil, width: width, height: height, captureEvidence: true, lighting: nil)
        let rays = try OffscreenCheck.value(evidence, "film ray evidence").rays.values
        let crossing = rays.filter { !$0.interfaces.isEmpty }.count
        let reflecting = rays.filter { $0.reflections.contains { $0.terminalObject == surfaceID } }.count
        print("film behind a passed surface: \(reflecting) of \(crossing) film rays see the surface in reflection")
        try OffscreenCheck.require(crossing > 0 && reflecting > crossing / 4,
                                   "a thin film reflects a surface the camera ray passed from behind")
    }

    static func makeStage(roundModel: URL?) async throws -> Stage {
        let scene = SceneState()
        scene.isPaused = true
        let heart = try OffscreenCheck.value(scene.selectedObject?.id, "the built-in Heart")
        scene.setPosition([-0.62, 0.64, 0.2], for: heart)
        let glass = scene.add(.sphere)
        scene.setPosition([0, 0.4, 0.35], for: glass)
        var round: UUID?
        var closeUp: WorkspaceCamera?
        if let roundModel {
            let id = try await scene.importModel(from: roundModel)
            let size = try OffscreenCheck.value(scene.workspaceObject(id)?.size, "the imported balloon's size")
            let position = SIMD3<Float>(0.62, size.y / 2 + 0.12, 0.6)
            scene.setPosition(position, for: id)
            closeUp = WorkspaceCamera(focus: position, yaw: 0, tilt: 0.25, distance: max(0.3, simd_reduce_max(size) * 5))
            round = id
        }
        scene.editorCamera = WorkspaceCamera(focus: [0, 0.55, 0], yaw: 0, tilt: 0.3, distance: 3)
        let floor = SceneObject(kind: .box, name: "Floor", position: [0, -0.05, 0], size: [4, 0.1, 3])
        let stripes = (0..<7).map { index in
            SceneObject(kind: .box, name: "Stripe \(index)", position: [Float(index - 3) * 0.32, 0.75, -0.7],
                        size: [0.1, 1.5, 0.1])
        }
        let photography = PhotoBackground()
        photography.presentScene(camera: scene.editorCamera)
        return Stage(scene: scene, photography: photography, heart: heart, glass: glass, round: round,
                     setPieces: [floor] + stripes, closeUp: closeUp)
    }

    /// Scenes without added lights or edited materials. Their pixels must match the build before the light
    /// list and editable materials, except the lit lightweight preview, which now shows traced shadows.
    static func renderDefaults(_ stage: Stage, output: URL) async throws -> [String: Frame] {
        let photography = stage.photography
        var frames: [String: Frame] = [:]
        func capture(_ name: String, camera: WorkspaceCamera? = nil) async throws {
            let frame = try await render(stage, camera: camera, evidence: photography.isPhotorealistic)
            frames[name] = frame
            try write(frame, to: output.appendingPathComponent("default-\(name).png"))
            print("default \(name) linear-sha256=\(frame.digest)")
        }
        photography.setPhotorealistic(true)
        photography.setPhotoLightingEnabled(false)
        try await capture("photoreal-unlit")
        photography.setPhotoLightingEnabled(true)
        try await capture("photoreal-lit")
        if let round = stage.round, let closeUp = stage.closeUp {
            try await capture("closeup-photoreal-lit", camera: closeUp)
            photography.setMembraneMaterial(.roundPink, for: round)
            try await capture("closeup-photoreal-lit-round-pink", camera: closeUp)
            photography.setMembraneShadowsEnabled(true)
            try await capture("closeup-photoreal-lit-round-pink-membrane-shadows", camera: closeUp)
            photography.setMembraneShadowsEnabled(false)
            photography.setMembraneMaterial(.clear, for: round)
            photography.setPhotoLightingEnabled(false)
            try await capture("closeup-photoreal-unlit-round-clear", camera: closeUp)
            photography.setMembraneMaterial(nil, for: round)
        }
        photography.setPhotorealistic(false)
        photography.setPhotoLightingEnabled(false)
        try await capture("preview-unlit")
        photography.setPhotoLightingEnabled(true)
        try await capture("preview-lit")
        return frames
    }

    static func render(_ stage: Stage, objects: [SceneObject]? = nil, photography: PhotoBackground? = nil,
                       camera: WorkspaceCamera? = nil, evidence: Bool = false) async throws -> Frame {
        let photography = photography ?? stage.photography
        let frame = try await photography.render(objects: objects ?? stage.objects, longestEdge: longestEdge,
                                                 mode: photography.renderMode, captureEvidence: evidence,
                                                 workspaceCamera: camera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render every part of the stage")
        return Frame(image: frame.image, rgba: try RGBAImage(frame.image), linear: try LinearPhotoImage(frame.image),
                     rays: frame.transmission)
    }

    static func write(_ frame: Frame, to url: URL) throws {
        try write(frame.image, to: url)
    }

    static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "open material and light PNG destination")
        }
        CGImageDestinationAddImage(destination, try PhotoOutput.sdrPNGImage(image), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write material and light PNG")
    }
}

// MARK: - Light list and editable materials

extension PhotoMaterialLightCheck {
    private struct Report: Encodable {
        var dimensions: [Int] = []
        var defaults: [String: String] = [:]
        var lights: [String: Int] = [:]
        var materials: [String: [Double]] = [:]
        var reopenedDigest = ""
        var previewMilliseconds: [String: Double] = [:]
        var exportDigests: [String: String] = [:]
    }

    private static func checkFeatures(_ stage: Stage, defaults: [String: Frame], output: URL) async throws {
        let scene = stage.scene
        let photography = stage.photography
        let panels = WorkspacePanelActions()
        var report = Report()
        report.defaults = defaults.mapValues(\.digest)

        // A default studio writes none of the new keys, so it saves as before and older apps read it unchanged.
        let plain = try JSONEncoder().encode(photography.makeDocumentConfiguration())
        let plainText = String(decoding: plain, as: UTF8.self)
        try OffscreenCheck.require(["\"lights\"", "\"keyEnabled\"", "\"fillEnabled\"", "\"customMaterials\""]
            .allSatisfy { !plainText.contains($0) }, "a scene without added lights or materials keeps the earlier keys")

        photography.setPhotorealistic(true)
        photography.setPhotoLightingEnabled(true)
        let ownership = try OffscreenCheck.value(defaults["photoreal-lit"], "the default lit photoreal scene")
        let rays = try OffscreenCheck.value(ownership.rays, "ray ownership of the default photoreal scene")
        report.dimensions = [ownership.rgba.width, ownership.rgba.height]
        func pixels(of id: UUID, in evidence: PhotoTransmissionEvidence = rays) -> [Int] {
            evidence.rays.filter { $0.value.terminalObject == id && $0.value.interfaces.isEmpty }.map(\.key).sorted()
        }
        let floorPixels = pixels(of: stage.floor)
        let heartPixels = pixels(of: stage.heart)
        let glassPixels = pixels(of: stage.glass)
        try OffscreenCheck.require(floorPixels.count > 1000 && heartPixels.count > 500 && glassPixels.count > 500,
                                   "the floor, Heart and sphere are each visible")
        let before = try ProjectHistorySnapshot.capture(scene: scene, photography: photography, panels: panels)

        // Three coloured lights: a warm point at the front left, a green area light at the front right and a
        // blue directional light from behind. Each casts its own shadow.
        let point = try addLight(.point, photography, camera: scene.editorCamera) {
            $0.position = [-1.2, 1.6, 1.0]
            $0.color = [1, 0.22, 0.18]
            $0.intensity = 2.2
        }
        let area = try addLight(.area, photography, camera: scene.editorCamera) {
            $0.position = [1.3, 1.4, 0.7]
            $0.target = [0, 0.35, 0]
            $0.color = [0.25, 1, 0.3]
            $0.intensity = 2.2
            $0.size = 0.5
        }
        let sun = try addLight(.directional, photography, camera: scene.editorCamera) {
            $0.azimuthDegrees = 200
            $0.elevationDegrees = 55
            $0.color = [0.3, 0.45, 1]
            $0.intensity = 0.9
        }
        let copy = try OffscreenCheck.value(photography.duplicateLight(area), "duplicate the area light")
        try OffscreenCheck.require(photography.photoLighting?.lights.map(\.id) == [point, area, copy, sun],
                                   "the duplicate follows its source in the list")
        photography.removeLight(copy)
        let lights = try OffscreenCheck.value(photography.photoLighting?.lights, "the light list")
        try OffscreenCheck.require(lights.map(\.id) == [point, area, sun] && Set(lights.map(\.name)).count == 3 &&
                                   photography.usesPhotoLighting && photography.photoLighting?.keyEnabled == true,
                                   "add, duplicate and remove lights after the estimated key and fill")

        let lit = try await render(stage)
        try write(lit, to: output.appendingPathComponent("three-lights.png"))
        setShadows(false, photography)
        let unshadowed = try await render(stage)
        try write(unshadowed, to: output.appendingPathComponent("three-lights-no-shadows.png"))
        setShadows(true, photography)
        let shadows = shadowSplit(lit: lit.rgba, open: unshadowed.rgba, pixels: floorPixels)
        report.lights = shadows
        try OffscreenCheck.require(shadows["brighter"] == 0 && shadows["darker", default: 0] > 400 &&
                                   ["red", "green", "blue"].allSatisfy { shadows[$0, default: 0] > 40 },
                                   "each coloured light casts its own shadow on the floor")
        let floorLit = mean(lit.rgba, floorPixels), floorDefault = mean(defaults["photoreal-lit"]?.rgba ?? lit.rgba, floorPixels)
        try OffscreenCheck.require(simd_reduce_add(floorLit) > simd_reduce_add(floorDefault) + 20,
                                   "the added lights brighten the floor")

        photography.setEstimatedLight(key: false, fill: false)
        let addedOnly = try await render(stage)
        try write(addedOnly, to: output.appendingPathComponent("three-lights-key-fill-off.png"))
        photography.setEstimatedLight(key: true, fill: true)
        try OffscreenCheck.require(simd_reduce_add(mean(addedOnly.rgba, floorPixels)) < simd_reduce_add(floorLit),
                                   "switching off the estimated key and fill leaves only the added lights")

        // The lightweight preview approximates each light's shadow with one traced ray per coarse grid point.
        photography.setPhotorealistic(false)
        let preview = try await render(stage)
        try write(preview, to: output.appendingPathComponent("preview-three-lights.png"))
        setShadows(false, photography)
        let previewOpen = try await render(stage)
        setShadows(true, photography)
        let previewShadows = shadowSplit(lit: preview.rgba, open: previewOpen.rgba, pixels: floorPixels)
        report.lights.merge(previewShadows.map { ("preview-\($0.key)", $0.value) }) { $1 }
        try OffscreenCheck.require(previewShadows["brighter"] == 0 && previewShadows["darker", default: 0] > 400,
                                   "the lightweight preview shows the added lights' shadows")
        photography.setPhotorealistic(true)

        // Photoreal editing time on each preview tier with the three lights, and the saved image at full quality.
        try await timeTiers(stage, name: "three-lights", output: output, report: &report)
        if let round = stage.round, let closeUp = stage.closeUp {
            // A see-through film's coloured shadow walks every membrane crossing on each shadow ray.
            photography.setMembraneMaterial(.roundPink, for: round)
            photography.setMembraneShadowsEnabled(true)
            try await timeTiers(stage, name: "closeup-film-shadows", camera: closeUp, output: output, report: &report)
            photography.setMembraneShadowsEnabled(false)
            photography.setMembraneMaterial(nil, for: round)
        }

        // Editable materials. Every start comes from the editor's own defaults for that kind of object.
        let heartKind = try OffscreenCheck.value(scene.workspaceObject(stage.heart)?.kind, "the Heart kind")
        let glassKind = try OffscreenCheck.value(scene.workspaceObject(stage.glass)?.kind, "the sphere kind")
        try OffscreenCheck.require(PhotoMaterialChoice.available(for: heartKind).contains(.custom) &&
                                   PhotoMaterialChoice.available(for: glassKind).contains(.custom) &&
                                   !PhotoMaterialChoice.supports(.vrm), "built-in balloons and props offer custom materials")
        var latex = PhotoMaterialChoice.startingParameters(for: heartKind, current: nil)
        try OffscreenCheck.require(latex == PhotoMaterialStart.redLatex.parameters(singleSurface: true) &&
                                   latex.filmThicknessMM != nil, "a built-in balloon starts as a thin latex film")
        latex.opacity = 0.35
        photography.setPhotoMaterial(.custom(latex), for: stage.heart)
        let glass = PhotoMaterialChoice.startingParameters(for: glassKind, current: nil)
        try OffscreenCheck.require(glass.filmThicknessMM == nil && glass.refractiveIndex == 1.5,
                                   "a built-in prop starts as solid glass")
        photography.setPhotoMaterial(.custom(glass), for: stage.glass)
        var tinted: PhotoMaterialParameters?
        if let round = stage.round {
            var parameters = PhotoMaterialStart.glass.parameters(singleSurface: false)
            parameters.surfaceColor = [0.55, 0.75, 1]
            parameters.opacity = 0.15
            parameters.absorptionColor = [0.45, 0.7, 1]
            parameters.absorptionDensity = 2
            parameters.refractiveIndex = 1.45
            parameters.roughness = 0.15
            photography.setPhotoMaterial(.custom(parameters), for: round)
            tinted = parameters
        }
        let invalid = PhotoMaterialParameters(surfaceColor: .one, opacity: 2, absorptionColor: .one, absorptionDensity: 0,
                                              filmThicknessMM: nil, refractiveIndex: 1.5, roughness: 0)
        photography.setPhotoMaterial(.custom(invalid), for: stage.glass)
        try OffscreenCheck.require(photography.photoMaterials[stage.glass] == .custom(glass),
                                   "out-of-range material parameters are not applied")

        let materials = try await render(stage, evidence: true)
        try write(materials, to: output.appendingPathComponent("materials-three-lights.png"))
        let evidence = try OffscreenCheck.value(materials.rays, "material ray evidence")
        // Transparency: rays through the Heart end on what is behind it. A thin film does not bend them.
        let heartThrough = heartPixels.filter { pixel in
            guard let ray = evidence.rays[pixel], let first = ray.interfaces.first else { return false }
            return ray.terminalObject != stage.heart && first.outgoing == first.incident
        }
        // Refraction: the solid glass sphere bends rays at its first surface.
        let glassBent = glassPixels.filter { pixel in
            guard let first = evidence.rays[pixel]?.interfaces.first else { return false }
            return simd_dot(simd_normalize(first.incident), simd_normalize(first.outgoing)) < cos(2 * Double.pi / 180)
        }
        let heartColor = mean(materials.rgba, heartPixels), glassColor = mean(materials.rgba, glassPixels)
        report.materials["heart-mean-rgb"] = [heartColor.x, heartColor.y, heartColor.z]
        report.materials["glass-mean-rgb"] = [glassColor.x, glassColor.y, glassColor.z]
        report.materials["heart-see-through-fraction"] = [Double(heartThrough.count) / Double(heartPixels.count)]
        report.materials["glass-bent-fraction"] = [Double(glassBent.count) / Double(glassPixels.count)]
        try OffscreenCheck.require(Double(heartThrough.count) > 0.6 * Double(heartPixels.count) &&
                                   heartColor.x > heartColor.y + 20 && heartColor.x > heartColor.z + 20,
                                   "the latex Heart is a red, see-through film")
        try OffscreenCheck.require(Double(glassBent.count) > 0.5 * Double(glassPixels.count),
                                   "the glass sphere refracts what is behind it")
        if let round = stage.round, let closeUp = stage.closeUp {
            let closeOwnership = try OffscreenCheck.value(defaults["closeup-photoreal-lit"]?.rays, "the close view's ray ownership")
            let roundPixels = pixels(of: round, in: closeOwnership)
            let close = try await render(stage, camera: closeUp, evidence: true)
            try write(close, to: output.appendingPathComponent("closeup-materials-three-lights.png"))
            let closeEvidence = try OffscreenCheck.value(close.rays, "close material ray evidence")
            let roundThrough = roundPixels.filter {
                closeEvidence.rays[$0].map { !$0.interfaces.isEmpty && $0.terminalObject != round } == true
            }
            let roundColor = mean(close.rgba, roundPixels)
            report.materials["round-mean-rgb"] = [roundColor.x, roundColor.y, roundColor.z]
            report.materials["round-see-through-fraction"] = [Double(roundThrough.count) / Double(max(1, roundPixels.count))]
            try OffscreenCheck.require(roundPixels.count > 300 && Double(roundThrough.count) > 0.4 * Double(roundPixels.count) &&
                                       roundColor.z > roundColor.x + 10, "the imported balloon shows its blue tinted film")
        }
        photography.updateLight({ var light = lights[0]; light.isEnabled = false; return light }())
        photography.updateLight({ var light = lights[1]; light.isEnabled = false; return light }())
        photography.updateLight({ var light = lights[2]; light.isEnabled = false; return light }())
        let materialsKey = try await render(stage)
        try write(materialsKey, to: output.appendingPathComponent("materials-key-fill.png"))
        for light in lights { photography.updateLight(light) }

        // Save, reopen in fresh state, and render the same pixels.
        let file = output.appendingPathComponent("materials-lights.bbproj")
        try scene.makeProjectDocument(photography: photography, panelLayout: panels.layout).write(to: file)
        let text = try String(contentsOf: file, encoding: .utf8)
        try OffscreenCheck.require(text.contains("\"customMaterials\"") && text.contains("\"lights\""),
                                   "the project records the materials and the light list")
        let document = try SceneDocument.read(from: file)
        let reopenedScene = SceneState()
        let reopened = PhotoBackground()
        do {
            reopenedScene.beginDocumentOperation()
            defer { reopenedScene.endDocumentOperation() }
            let backdrop = try await PhotoBackground.prepareDocumentPhotography(document.photography)
            try await reopenedScene.open(document, projectURL: file)
            let configuration = try OffscreenCheck.value(document.checkpoint?.photoConfiguration, "the saved photo configuration")
            reopened.applyDocumentPhotography(backdrop, workspaceCamera: reopenedScene.editorCamera, configuration: configuration)
        }
        try OffscreenCheck.require(reopened.photoMaterials == photography.photoMaterials &&
                                   reopened.photoLighting == photography.photoLighting &&
                                   reopened.usesPhotoLighting && reopened.isPhotorealistic &&
                                   reopened.makeDocumentConfiguration() == photography.makeDocumentConfiguration(),
                                   "reopen restores every material and light")
        if let round = stage.round, let tinted {
            try OffscreenCheck.require(reopened.photoMaterials[round] == .custom(tinted), "reopen keeps the imported balloon's film")
        }
        let restored = try await render(stage, objects: reopenedScene.objects + stage.setPieces, photography: reopened,
                                        evidence: true)
        try write(restored, to: output.appendingPathComponent("materials-three-lights-reopened.png"))
        report.reopenedDigest = restored.digest
        try OffscreenCheck.require(restored.linear == materials.linear, "the reopened project renders the same pixels")

        // Undo and redo through the workspace history snapshot.
        let edited = try ProjectHistorySnapshot.capture(scene: scene, photography: photography, panels: panels)
        try before.restore(scene: scene, photography: photography, panels: panels)
        try OffscreenCheck.require(photography.photoLighting?.lights.isEmpty == true && photography.photoMaterials.isEmpty,
                                   "undo removes the lights and materials")
        let undone = try await render(stage, evidence: true)
        try OffscreenCheck.require(undone.linear == ownership.linear, "undo renders the default scene again")
        try edited.restore(scene: scene, photography: photography, panels: panels)
        try OffscreenCheck.require(photography.photoLighting?.lights == lights &&
                                   photography.photoMaterials == reopened.photoMaterials, "redo restores them")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("material-light.json"), options: .atomic)
        print("Photo materials and lights verified without a window: floor shadows \(shadows), " +
              "Heart see-through \(heartThrough.count)/\(heartPixels.count), glass bent \(glassBent.count)/\(glassPixels.count)")
    }

    /// Each tier renders at its editing size with the preview cache the app keeps. The first render of a tier
    /// prepares that cache and is left out of the median. Saving always renders at full quality.
    private static func timeTiers(_ stage: Stage, name: String, camera: WorkspaceCamera? = nil, output: URL,
                                  report: inout Report) async throws {
        let photography = stage.photography
        let request = try photography.prepareRender(objects: stage.objects, mode: photography.renderMode,
                                                    workspaceCamera: camera)
        let inputs = PhotoPreviewCache.Inputs(cache: PhotoPreviewCache(), depthRevision: photography.depthEditRevision)
        for quality in PhotoPreviewQuality.allCases {
            let size = request.nativeSize.limited(to: quality.editingLongestEdge)
            var milliseconds: [Double] = []
            var frame: PhotoBackground.Frame?
            for _ in 0..<4 {
                let start = ContinuousClock.now
                frame = try await request.render(previewSize: size, editingQuality: quality, previewInputs: inputs)
                milliseconds.append((ContinuousClock.now - start) / .milliseconds(1))
            }
            let median = milliseconds.dropFirst().sorted()[1]
            report.previewMilliseconds["\(name)-\(quality.rawValue)"] = median
            print("\(name) \(quality.rawValue) preview \(size.width)x\(size.height) ms " +
                  "\(milliseconds.map { Int($0.rounded()) }) median \(Int(median.rounded()))")
            if let frame { try write(frame.image, to: output.appendingPathComponent("\(name)-preview-\(quality.rawValue).png")) }
        }
        let start = ContinuousClock.now
        let saved = try await request.exportSnapshot(captureLayers: false)
        let elapsed = (ContinuousClock.now - start) / .milliseconds(1)
        try saved.writePNG(to: output.appendingPathComponent("\(name)-export.png"), includeCaptureMetadata: false)
        let bytes = try OffscreenCheck.value(saved.image.dataProvider?.data as Data?, "the saved image's pixels")
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        report.exportDigests[name] = digest
        print("\(name) export \(saved.image.width)x\(saved.image.height) ms \(Int(elapsed.rounded())) pixel-sha256=\(digest)")
    }

    private static func addLight(_ kind: PhotoLight.Kind, _ photography: PhotoBackground, camera: WorkspaceCamera,
                                 _ edit: (inout PhotoLight) -> Void) throws -> UUID {
        let id = try OffscreenCheck.value(photography.addLight(kind, camera: camera), "add a \(kind.rawValue) light")
        var light = try OffscreenCheck.value(photography.photoLighting?.lights.first { $0.id == id }, "the new light")
        try OffscreenCheck.require(light.isValid && light.kind == kind, "a new \(kind.rawValue) light is valid")
        edit(&light)
        photography.updateLight(light)
        try OffscreenCheck.require(photography.photoLighting?.lights.first { $0.id == id } == light, "apply the light edit")
        return id
    }

    private static func setShadows(_ enabled: Bool, _ photography: PhotoBackground) {
        for var light in photography.photoLighting?.lights ?? [] {
            light.castsShadows = enabled
            photography.updateLight(light)
        }
    }

    /// Floor pixels darkened by shadows, split by the channel that lost the most light.
    private static func shadowSplit(lit: RGBAImage, open: RGBAImage, pixels: [Int]) -> [String: Int] {
        var result = ["darker": 0, "brighter": 0, "red": 0, "green": 0, "blue": 0]
        for pixel in pixels {
            let a = SIMD4<Int>(truncatingIfNeeded: lit[pixel]), b = SIMD4<Int>(truncatingIfNeeded: open[pixel])
            let loss = SIMD3(b.x - a.x, b.y - a.y, b.z - a.z)
            if simd_reduce_min(loss) < -1 { result["brighter", default: 0] += 1 }
            guard simd_reduce_max(loss) >= 8 else { continue }
            result["darker", default: 0] += 1
            if loss.x > 2 * max(loss.y, loss.z) { result["red", default: 0] += 1 }
            if loss.y > 2 * max(loss.x, loss.z) { result["green", default: 0] += 1 }
            if loss.z > 2 * max(loss.x, loss.y) { result["blue", default: 0] += 1 }
        }
        return result
    }

    private static func mean(_ image: RGBAImage, _ pixels: [Int]) -> SIMD3<Double> {
        guard !pixels.isEmpty else { return .zero }
        let sum = pixels.reduce(SIMD3<Double>.zero) { sum, index in
            let pixel = image[index]
            return sum + SIMD3(Double(pixel.x), Double(pixel.y), Double(pixel.z))
        }
        return sum / Double(pixels.count)
    }
}
#endif
