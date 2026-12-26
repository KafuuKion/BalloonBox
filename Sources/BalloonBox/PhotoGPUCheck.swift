#if BALLOONBOX_OFFSCREEN
import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

/// BX-41 diagnostic: the same photoreal requests traced on the CPU and on the GPU, per editing tier and for the
/// saved export. Writes both PNGs and an amplified difference, and reports pixel differences and frame times.
@MainActor
enum PhotoGPUCheck {
    private struct Comparison: Encodable {
        var scene = ""
        var tier = ""
        var size: [Int] = []
        var cpuMilliseconds: [Double] = []
        var gpuMilliseconds: [Double] = []
        var meanAbsolute: [Double] = []
        var p99: [Int] = []
        var maximum: [Int] = []
        var over2: Double = 0
        var over8: Double = 0
        var depthMismatch: Double?
    }

    private struct Scenario {
        let name: String
        let request: PhotoBackground.RenderRequest
        let depthRevision: UUID
        /// A drag of one object: the request with that object moved by a step.
        var drag: Drag? = nil
        /// A normalized photo point on an in-focus occluding edge, for crops.
        var edge: SIMD2<Float>? = nil
        /// An open balloon's traced silhouette, which its PSD layer and object exports must cover.
        var silhouette: OpenSilhouette? = nil
    }

    /// The export-size pixels whose camera ray meets the open balloon first (all its latex is optical, so any ray
    /// with an interface), those on its lowest centimetre (the bead and neck), and those crossing four interfaces:
    /// outer and inner wall in front, inner and outer wall behind.
    private struct OpenSilhouette {
        let name: String
        let width: Int
        let height: Int
        let pixels: Set<Int>
        let bead: Set<Int>
        let through: Set<Int>
    }

    private struct Drag {
        let moving: UUID
        let request: @MainActor (Int) throws -> PhotoBackground.RenderRequest
    }

    /// `gpuOnly` times the GPU frames alone, for timing runs after a comparison has checked the pixels.
    /// `only` keeps the scenes whose names start with it; `previewsOnly` skips the full-size exports.
    /// `layers` compares the PSD and object exports of each scene instead (BX-41 stage 5), in the mode `lightweight` picks.
    /// Each of `openBalloons` (a Round v11, Donut or Treble OPEN handoff) adds its walled photoreal checks and scenes.
    static func run(output: URL, roundModel: URL, vrm: URL?, photo: URL?, cpuExports: Bool, gpuOnly: Bool = false,
                    only: String? = nil, previewsOnly: Bool = false, lightweight: Bool = false,
                    edgePhotos: [URL] = [], layers: Bool = false, openBalloons: [URL] = []) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        guard PhotoGPU.shared != nil else { throw PhotoCheckError("这台机器没有可用的GPU光线追踪。") }
        var scenarios = try await studioScenarios(roundModel: roundModel, photoreal: !lightweight)
        if let vrm { scenarios.append(try await vrmScenario(vrm, photoreal: !lightweight)) }
        if let photo { scenarios.append(try await photoScenario(photo, photoreal: !lightweight)) }
        if !lightweight {
            for url in openBalloons { scenarios += try await openBalloonScenarios(url, output: output, layers: layers) }
        }
        if !lightweight, !layers, let vrm, let photo {
            // A photoreal frame's lens over unaligned relative depth focuses on the GPU raster's virtual depth.
            scenarios.append(try await vrmPhotoScenario(vrm, photo: photo, lens: .bladed, aligned: false, photoreal: true))
        }
        if layers {
            // Painted BX-39 masks over a soft occlusion edge, in both modes.
            for url in edgePhotos { scenarios.append(try await edgeScenario(url, painted: true, photoreal: !lightweight)) }
            if let only { scenarios.removeAll { !$0.name.hasPrefix(only) } }
            var report: [LayerComparison] = []
            for scenario in scenarios {
                report += try await layerComparisons(scenario, output: output, gpuOnly: gpuOnly)
                if let silhouette = scenario.silhouette {
                    try checkOpenLayers(scenario.name, silhouette, output: output, gpuOnly: gpuOnly)
                }
            }
            PhotoGPU.diagnosticPreference.withLock { $0 = .automatic }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try encoder.encode(report).write(to: output.appendingPathComponent("layer-compare.json"), options: .atomic)
            print("PSD and object-export layers compared without a window: \(report.count) files in \(output.path)")
            return
        }
        if lightweight {
            for url in edgePhotos { scenarios.append(try await edgeScenario(url)) }
            if let first = edgePhotos.first { scenarios.append(try await edgeScenario(first, painted: true)) }
            if let vrm, let photo {
                // Blended VRM 0.x materials over a depth photo, without and with the lens (BX-41 stage 3).
                scenarios.append(try await vrmPhotoScenario(vrm, photo: photo, lens: nil))
                scenarios.append(try await vrmPhotoScenario(vrm, photo: photo, lens: .round))
                scenarios.append(try await vrmPhotoScenario(vrm, photo: photo, lens: .bladed))
                // The lens over the portrait's relative depth before it is aligned: it focuses on the virtual surfaces.
                scenarios.append(try await vrmPhotoScenario(vrm, photo: photo, lens: .bladed, aligned: false))
            }
        }
        if let only { scenarios.removeAll { !$0.name.hasPrefix(only) } }
        var report: [Comparison] = []
        for scenario in scenarios {
            if lightweight {
                report += try await lightweightComparisons(scenario, output: output, previewsOnly: previewsOnly, gpuOnly: gpuOnly)
                continue
            }
            let size = scenario.request.nativeSize.limited(to: 960)
            for quality in [PhotoPreviewQuality.fast, .balanced, .standard] {
                report.append(gpuOnly ? try await timeGPU(scenario, tier: quality.rawValue, size: size, quality: quality, output: output)
                    : try await compare(scenario, tier: quality.rawValue, size: size, quality: quality, output: output))
            }
            if gpuOnly {
                try await cancelLatency(scenario, size: size)
                try await checkHDRDepth(scenario, output: output)
            }
            if previewsOnly { continue }
            if !gpuOnly, cpuExports || scenario.request.nativeSize == size {
                report.append(try await compare(scenario, tier: "export", size: nil, quality: .standard, output: output))
            } else {
                report.append(try await timeGPU(scenario, tier: "export", size: nil, quality: .standard, output: output))
            }
        }
        PhotoGPU.diagnosticPreference.withLock { $0 = .automatic }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("gpu-compare.json"), options: .atomic)
        print("Photoreal CPU and GPU compared without a window: \(report.count) frames in \(output.path)")
    }

    // MARK: Scenes

    private static func addLight(_ kind: PhotoLight.Kind, _ photography: PhotoBackground, camera: WorkspaceCamera,
                                 _ edit: (inout PhotoLight) -> Void) throws {
        let id = try OffscreenCheck.value(photography.addLight(kind, camera: camera), "add a \(kind.rawValue) light")
        var light = try OffscreenCheck.value(photography.photoLighting?.lights.first { $0.id == id }, "the new light")
        edit(&light)
        photography.updateLight(light)
    }

    private static func addThreeLights(_ photography: PhotoBackground, camera: WorkspaceCamera, focus: SIMD3<Double>) throws {
        try addLight(.point, photography, camera: camera) {
            $0.position = focus + [-1.2, 1.1, 1.0]
            $0.color = [1, 0.22, 0.18]
            $0.intensity = 2.2
        }
        try addLight(.area, photography, camera: camera) {
            $0.position = focus + [1.3, 0.9, 0.7]
            $0.target = focus + [0, -0.2, 0]
            $0.color = [0.25, 1, 0.3]
            $0.intensity = 2.2
            $0.size = 0.5
        }
        try addLight(.directional, photography, camera: camera) {
            $0.azimuthDegrees = 200
            $0.elevationDegrees = 55
            $0.color = [0.3, 0.45, 1]
            $0.intensity = 0.9
        }
    }

    /// The material-and-light stage: three coloured lights, a latex film Heart, a solid glass sphere and the
    /// imported Round P balloon with its preset walls and coloured membrane shadows, seen wide and close.
    private static func studioScenarios(roundModel: URL, photoreal: Bool) async throws -> [Scenario] {
        let stage = try await PhotoMaterialLightCheck.makeStage(roundModel: roundModel)
        let photography = stage.photography
        photography.setPhotorealistic(photoreal)
        photography.setPhotoLightingEnabled(true)
        try addThreeLights(photography, camera: stage.scene.editorCamera, focus: [0, 0.55, 0])
        let heartKind = try OffscreenCheck.value(stage.scene.workspaceObject(stage.heart)?.kind, "the Heart kind")
        var latex = PhotoMaterialChoice.startingParameters(for: heartKind, current: nil)
        latex.opacity = 0.35
        photography.setPhotoMaterial(.custom(latex), for: stage.heart)
        let glassKind = try OffscreenCheck.value(stage.scene.workspaceObject(stage.glass)?.kind, "the sphere kind")
        photography.setPhotoMaterial(.custom(PhotoMaterialChoice.startingParameters(for: glassKind, current: nil)), for: stage.glass)
        let round = try OffscreenCheck.value(stage.round, "the imported Round P balloon")
        photography.setMembraneMaterial(.roundPink, for: round)
        photography.setMembraneShadowsEnabled(true)
        let wide = try photography.prepareRender(objects: stage.objects, mode: photography.renderMode)
        let close = try photography.prepareRender(objects: stage.objects, mode: photography.renderMode,
                                                  workspaceCamera: stage.closeUp)
        let prefix = photoreal ? "" : "preview-"
        return [Scenario(name: prefix + "studio-three-lights", request: wide, depthRevision: photography.depthEditRevision),
                Scenario(name: prefix + "round-p-closeup", request: close, depthRevision: photography.depthEditRevision)]
    }

    /// What the light passing straight through both walls of an open balloon (four refractions, none reflected,
    /// ending on the wall behind) carries, over the rays of one CPU evidence render. Its green and blue against red
    /// is the wall's tint alone: Fresnel and the surface layer take the same share of every channel.
    private struct WallPass: Encodable {
        var rays = 0
        var latexMicrons = 0.0
        var greenOverRed = 0.0
        var blueOverRed = 0.0
        /// Mean 8-bit sRGB of those pixels in the same render.
        var pixelRGB: [Double] = []
    }

    private struct OpenBalloonReport: Encodable {
        var family = ""
        var latexCubicCentimetres: [String: Double] = [:]
        /// Area-weighted median wall thickness, µm (BX-56).
        var wallMicrons: [String: Double] = [:]
        var previewOpaqueRays = 0
        var pink: [String: WallPass] = [:]
        var customStart: [String: WallPass] = [:]
        var projectBytes = 0
    }

    /// BX-05 × BX-42/43: an open balloon's drawn outer and inner walls and its bead are one closed latex solid, traced
    /// as walls like an imported balloon's. Checks the menu and the walled custom start, the mesh's outward winding,
    /// that the original appearance stays available, a preset survives undo, redo, save and reopen, and (CPU ray evidence) that
    /// light through both walls is less tinted at MAX than at Normal because the walls are thinner. Returns the Round P
    /// pink preset at Normal and at MAX in front of a wall and stripes, over a floor with membrane shadows, for the
    /// CPU and GPU comparison. With `layers`, each also carries its traced export-size silhouette.
    private static func openBalloonScenarios(_ url: URL, output: URL, layers: Bool = false) async throws -> [Scenario] {
        let balloon = try await OpenBalloon.load(from: url)
        let family: String
        switch balloon.model {
        case .round: family = "round"
        case .shell(let shell): family = shell.family.rawValue
        }
        let scene = SceneState()
        scene.isPaused = true
        if let heart = scene.selectedObject?.id { scene.removeObjectFromScene(heart) }
        let id = scene.placeOpenBalloon(balloon)
        let envelope = balloon.envelope
        let centre = SIMD3<Float>(0, 0.1 + envelope.y / 2, 0)
        scene.setPosition(centre, for: id)
        let back = -(envelope.z / 2 + 0.25)
        let wall = SceneObject(kind: .box, name: "Wall", position: [0, 0.9, back - 0.3], size: [3, 1.8, 0.1])
        let setPieces = [SceneObject(kind: .box, name: "Floor", position: [0, -0.05, 0], size: [3, 0.1, 3]), wall] +
            (0..<7).map { index in
                SceneObject(kind: .sphere, name: "Stripe \(index)", position: [Float(index - 3) * 0.16, 0.5, back],
                            size: [0.05, 1.0, 0.05])
            }
        let camera = WorkspaceCamera(focus: centre, yaw: 0.35, tilt: 0.12, distance: max(1, envelope.y * 2.4))
        scene.editorCamera = camera
        let photography = PhotoBackground()
        photography.presentScene(camera: camera)
        photography.setPhotorealistic(true)
        photography.setPhotoLightingEnabled(true)
        photography.setMembraneShadowsEnabled(true)
        var report = OpenBalloonReport(family: family)

        // The menu: the walled presets (not Normal H, whose face roles belong to one carrier), and a walled start.
        let kind = try OffscreenCheck.value(scene.workspaceObject(id)?.kind, "the open balloon's kind")
        let choices = PhotoMaterialChoice.available(for: kind, isBalloon: true)
        try OffscreenCheck.require(choices == [.none, .preset(.crystalPink), .preset(.crystalYellow), .preset(.crystalBlue), .preset(.clearPink),
                                               .preset(.clear), .preset(.roundPink), .custom] &&
                                   !PhotoMaterialChoice.singleSurface(kind), "an open balloon offers crystal and legacy walled presets")
        try OffscreenCheck.require(scene.workspaceObject(id)?.usesCrystalBalloonDefault == true &&
                                   photography.resolvedMaterial(for: id, usesCrystalDefault: true) == .preset(.crystalPink) &&
                                   PhotoMaterialChoice.none.material(for: kind, current: .preset(.crystalPink), isBalloon: true) == .preset(.original),
                                   "new balloons start pink and choosing the original appearance records a separate choice")
        let start = PhotoMaterialChoice.startingParameters(for: kind, current: nil)
        try OffscreenCheck.require(start == PhotoMaterialStart.redLatex.parameters(singleSurface: false) &&
                                   PhotoMaterialChoice.startingParameters(for: kind, current: .preset(.roundPink)).filmThicknessMM == nil,
                                   "an open balloon's custom material starts as latex through its own walls")

        // Both tracers decide entering and leaving the latex from the winding: the solid must face outward.
        for endpoint in [RoundOpenSource.Endpoint.normal, .max] {
            let mesh = try OffscreenCheck.value(balloon.mesh(air: balloon.air(at: endpoint)), "the \(endpoint.rawValue) mesh")
            let p = mesh.positions.map(SIMD3<Double>.init)
            var volume = 0.0
            for i in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                volume += simd_dot(p[Int(mesh.indices[i])], simd_cross(p[Int(mesh.indices[i + 1])], p[Int(mesh.indices[i + 2])])) / 6
            }
            report.latexCubicCentimetres[endpoint.rawValue] = volume * 1e6
            let walls = try OffscreenCheck.value(mesh.wallThickness, "the \(endpoint.rawValue) mesh's wall thickness")
            try OffscreenCheck.require(walls.count == mesh.positions.count && walls.allSatisfy { $0 > 0 },
                                       "every vertex of the \(endpoint.rawValue) walls knows its thickness")
            // Area-weighted, as the camera sees the wall: the densely meshed neck would dominate a vertex median.
            var faces: [(thickness: Double, area: Double)] = []
            for i in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                let a = Int(mesh.indices[i]), b = Int(mesh.indices[i + 1]), c = Int(mesh.indices[i + 2])
                faces.append((Double(walls[a] + walls[b] + walls[c]) / 3, simd_length(simd_cross(p[b] - p[a], p[c] - p[a])) / 2))
            }
            faces.sort { $0.thickness < $1.thickness }
            let half = faces.reduce(0) { $0 + $1.area } / 2
            var covered = 0.0
            report.wallMicrons[endpoint.rawValue] = (faces.first { covered += $0.area; return covered >= half }?.thickness ?? .nan) * 1e6
            try OffscreenCheck.require(volume > 0, "the \(endpoint.rawValue) walls enclose positive latex")
        }

        // Undo and redo through the workspace history snapshot, then save and reopen.
        let panels = WorkspacePanelActions()
        let pink = try OffscreenCheck.value(PhotoMaterialChoice.preset(.roundPink).material(for: kind, current: nil), "the pink choice")
        let before = try ProjectHistorySnapshot.capture(scene: scene, photography: photography, panels: panels)
        photography.setPhotoMaterial(pink, for: id)
        let after = try ProjectHistorySnapshot.capture(scene: scene, photography: photography, panels: panels)
        try before.restore(scene: scene, photography: photography, panels: panels)
        try OffscreenCheck.require(photography.photoMaterials[id] == nil &&
                                   photography.resolvedMaterial(for: id, usesCrystalDefault: scene.workspaceObject(id)?.usesCrystalBalloonDefault == true) == .preset(.crystalPink),
                                   "undo restores the implicit crystal choice")
        try after.restore(scene: scene, photography: photography, panels: panels)
        try OffscreenCheck.require(photography.photoMaterials[id] == pink, "redo puts it back")
        let file = output.appendingPathComponent("open-\(family)-material.bbproj")
        try scene.makeProjectDocument(photography: photography, panelLayout: panels.layout).write(to: file)
        report.projectBytes = try Data(contentsOf: file).count
        let document = try SceneDocument.read(from: file)
        try OffscreenCheck.require(document.checkpoint?.photoConfiguration?.materials.contains { $0.objectID == id && $0.value == .roundPink } == true,
                                   "the project records the open balloon's preset")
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
        try OffscreenCheck.require(reopenedScene.workspaceObject(id)?.kind.roundOpenBalloon != nil && reopened.photoMaterials[id] == pink,
                                   "reopen keeps the open balloon and its preset")

        func evidence(_ material: PhotoObjectMaterial?, at endpoint: RoundOpenSource.Endpoint, name: String)
            async throws -> (PhotoTransmissionEvidence, RGBAImage) {
            photography.setPhotoMaterial(material, for: id)
            scene.setInflationTarget(balloon.air(at: endpoint), for: id)
            let frame = try await photography.render(objects: scene.objects + setPieces, longestEdge: 240,
                                                     mode: .photorealistic(membranes: photography.photoMaterials),
                                                     captureEvidence: true)
            try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the open balloon")
            try write(frame.image, to: output.appendingPathComponent("open-\(family)-\(name)-\(endpoint.rawValue)-evidence.png"))
            return (try OffscreenCheck.value(frame.transmission, "\(name) ray evidence"), try RGBAImage(frame.image))
        }
        func wallPass(_ material: PhotoObjectMaterial, at endpoint: RoundOpenSource.Endpoint, name: String) async throws -> WallPass {
            let (rays, image) = try await evidence(material, at: endpoint, name: name)
            let through = rays.rays.filter { _, ray in
                ray.terminalObject == wall.id && ray.interfaces.count == 4 && !ray.interfaces.contains(where: \.reflected)
            }
            func median(_ values: [Double]) -> Double { values.isEmpty ? .nan : values.sorted()[values.count / 2] }
            let throughputs = through.values.compactMap(\.terminalThroughput).filter { $0.x > 0 }
            let pixels = Array(through.keys)
            let sum = pixels.reduce(SIMD3<Double>.zero) { sum, index in
                let pixel = image[index]
                return sum + SIMD3(Double(pixel.x), Double(pixel.y), Double(pixel.z))
            } / Double(max(1, pixels.count))
            return WallPass(rays: through.count, latexMicrons: median(through.values.map(\.membraneDistance)) * 1e6,
                            greenOverRed: median(throughputs.map { $0.y / $0.x }), blueOverRed: median(throughputs.map { $0.z / $0.x }),
                            pixelRGB: [sum.x, sum.y, sum.z])
        }

        // Explicitly returning to the original appearance stops camera rays on the opaque outer wall.
        let (preview, _) = try await evidence(.preset(.original), at: .normal, name: "preview")
        let opaque = preview.rays.values.filter { $0.terminalObject == id }
        report.previewOpaqueRays = opaque.count
        try OffscreenCheck.require(opaque.count > 500 && opaque.allSatisfy(\.interfaces.isEmpty), "the preview appearance stays opaque")

        // Thinner walls pass light with less tint: more transmission in green and blue against red.
        for endpoint in [RoundOpenSource.Endpoint.puffed, .normal, .max] {
            report.pink[endpoint.rawValue] = try await wallPass(pink, at: endpoint, name: "pink")
        }
        for endpoint in [RoundOpenSource.Endpoint.normal, .max] {
            report.customStart[endpoint.rawValue] = try await wallPass(.custom(start), at: endpoint, name: "custom-start")
        }
        for passes in [report.pink, report.customStart] {
            let normal = try OffscreenCheck.value(passes["normal"], "the Normal pass"), max = try OffscreenCheck.value(passes["max"], "the MAX pass")
            try OffscreenCheck.require(normal.rays > 100 && max.rays > 100 && max.latexMicrons < normal.latexMicrons &&
                                       max.greenOverRed > normal.greenOverRed && max.blueOverRed > normal.blueOverRed,
                                       "the walls pass more light at MAX than at Normal")
        }
        // BX-56: the pink preset's share follows the wall's thickness, so slack P latex (tens of times Normal's) hides
        // what is behind it.
        let puffed = try OffscreenCheck.value(report.pink["puffed"], "the P pass")
        let pinkNormal = try OffscreenCheck.value(report.pink["normal"], "the Normal pass")
        try OffscreenCheck.require(puffed.rays * 20 < pinkNormal.rays, "slack P walls let almost no light through")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        try encoder.encode(report).write(to: output.appendingPathComponent("open-\(family).json"), options: .atomic)
        func line(_ pass: WallPass?) -> String {
            guard let pass else { return "-" }
            return String(format: "%d rays, latex %.1f µm, G/R %.4f, B/R %.4f, pixels (%.1f, %.1f, %.1f)", pass.rays, pass.latexMicrons,
                          pass.greenOverRed, pass.blueOverRed, pass.pixelRGB[0], pass.pixelRGB[1], pass.pixelRGB[2])
        }
        print("open \(family): latex \(report.latexCubicCentimetres.map { "\($0.key) \(String(format: "%.3f", $0.value)) cm³" }.sorted()), " +
              "wall median \(report.wallMicrons.map { "\($0.key) \(String(format: "%.2f", $0.value)) µm" }.sorted()), " +
              "preview opaque rays \(report.previewOpaqueRays), project \(report.projectBytes) bytes")
        for endpoint in ["puffed", "normal", "max"] { print("  pink \(endpoint): \(line(report.pink[endpoint]))") }
        for endpoint in ["normal", "max"] { print("  custom start \(endpoint): \(line(report.customStart[endpoint]))") }

        photography.setPhotoMaterial(pink, for: id)
        var scenarios: [Scenario] = []
        for endpoint in [RoundOpenSource.Endpoint.normal, .max] {
            scene.setInflationTarget(balloon.air(at: endpoint), for: id)
            let request = try photography.prepareRender(objects: scene.objects + setPieces, mode: photography.renderMode)
            let name = "open-\(family)-pink-\(endpoint.rawValue)"
            var scenario = Scenario(name: name, request: request, depthRevision: photography.depthEditRevision)
            if layers {
                let frame = try await photography.render(objects: scene.objects + setPieces, mode: photography.renderMode,
                                                         captureEvidence: true)
                let rays = try OffscreenCheck.value(frame.transmission, "\(name) export-size ray evidence")
                try write(frame.image, to: output.appendingPathComponent("\(name)-export-evidence.png"))
                let object = try OffscreenCheck.value(scene.workspaceObject(id), "the open balloon")
                let mesh = try OffscreenCheck.value(balloon.mesh(air: balloon.air(at: endpoint)), "the \(endpoint.rawValue) mesh")
                let lowest = Double(object.position.y) + Double(mesh.positions.map(\.y).min() ?? 0)
                let hits = rays.rays.filter { !$0.value.interfaces.isEmpty }
                scenario.silhouette = OpenSilhouette(
                    name: object.name, width: rays.width, height: rays.height, pixels: Set(hits.keys),
                    bead: Set(hits.filter { $0.value.interfaces[0].point.y < lowest + 0.01 }.keys),
                    through: Set(hits.filter { $0.value.interfaces.count >= 4 }.keys))
            }
            scenarios.append(scenario)
        }
        return scenarios
    }

    /// A user VRM with MToon textures and outlines beside a film balloon, under the key, fill and two lights.
    private static func vrmScenario(_ url: URL, photoreal: Bool) async throws -> Scenario {
        let scene = SceneState()
        scene.isPaused = true
        let balloon = try OffscreenCheck.value(scene.selectedObject?.id, "the built-in Heart")
        scene.setPosition([-0.45, 0.9, 0.3], for: balloon)
        let camera = WorkspaceCamera(focus: [0.3, 0.85, 0], yaw: 0.15, tilt: 0.08, distance: 3.2)
        scene.editorCamera = camera
        let photography = PhotoBackground()
        try await scene.vrm.load(from: url, rightEdge: -0.1)
        photography.presentVRM(camera: camera)
        photography.setPhotorealistic(photoreal)
        photography.setPhotoLightingEnabled(true)
        try addLight(.point, photography, camera: camera) {
            $0.position = [-1.0, 1.8, 1.4]
            $0.color = [1, 0.85, 0.7]
            $0.intensity = 2
            $0.size = 0.15
        }
        try addLight(.directional, photography, camera: camera) {
            $0.azimuthDegrees = 150
            $0.elevationDegrees = 40
            $0.color = [0.6, 0.7, 1]
            $0.intensity = 0.6
        }
        let kind = try OffscreenCheck.value(scene.workspaceObject(balloon)?.kind, "the Heart kind")
        photography.setPhotoMaterial(.custom(PhotoMaterialChoice.startingParameters(for: kind, current: nil)), for: balloon)
        let subject = try OffscreenCheck.value(scene.vrm.subject, "the loaded VRM")
        let request = try photography.prepareRender(objects: scene.objects, mode: photography.renderMode, vrm: subject)
        return Scenario(name: (photoreal ? "" : "preview-") + "vrm-" + url.deletingPathExtension().lastPathComponent,
                        request: request, depthRevision: photography.depthEditRevision)
    }

    /// A real iPhone portrait with depth: aligned depth, three lights, a film Heart, glass, an opaque box,
    /// the registered ground receiver and the soft photo occlusion.
    private static func photoScenario(_ url: URL, photoreal: Bool) async throws -> Scenario {
        let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
        let photography = PhotoBackground()
        try await photography.load(from: url, camera: camera)
        photography.setHDREnabled(true)
        try OffscreenCheck.require(photography.photo?.depth != nil, "the portrait carries depth")
        if photography.needsDepthScale {
            try OffscreenCheck.require(photography.selectReference(at: [0.4, 0.72]) && photography.alignDepth(referenceMetres: 1),
                                       "align the portrait's depth")
        }
        let view = photography.camera
        let eye = SIMD3<Double>(view.eye), forward = simd_normalize(SIMD3<Double>(view.focus) - eye)
        let right = simd_normalize(simd_cross(forward, [0, 1, 0])), up = simd_cross(right, forward)
        func place(_ distance: Double, _ x: Double, _ y: Double) -> SIMD3<Float> {
            SIMD3<Float>(eye + distance * forward + x * right + y * up)
        }
        let scene = SceneState()
        scene.isPaused = true
        let heart = try OffscreenCheck.value(scene.selectedObject?.id, "the built-in Heart")
        scene.setPosition(place(1.25, -0.18, -0.12), for: heart)
        let glass = scene.add(.sphere)
        scene.setPosition(place(1.05, 0.2, -0.3), for: glass)
        let box = SceneObject(kind: .box, name: "Box", position: place(1.6, 0.05, -0.55), size: [0.35, 0.3, 0.3])
        photography.setPhotorealistic(photoreal)
        photography.setPhotoLightingEnabled(true)
        try addThreeLights(photography, camera: view, focus: SIMD3<Double>(place(1.3, 0, -0.2)))
        let heartKind = try OffscreenCheck.value(scene.workspaceObject(heart)?.kind, "the Heart kind")
        var latex = PhotoMaterialChoice.startingParameters(for: heartKind, current: nil)
        latex.opacity = 0.4
        photography.setPhotoMaterial(.custom(latex), for: heart)
        let glassKind = try OffscreenCheck.value(scene.workspaceObject(glass)?.kind, "the sphere kind")
        photography.setPhotoMaterial(.custom(PhotoMaterialChoice.startingParameters(for: glassKind, current: nil)), for: glass)
        let ground = Float(eye.y) - 1.1
        if let receiver = PhotoShadowReceiver(first: [0.05, 0.8], second: [0.95, 0.995], height: Double(ground)),
           photography.setShadowReceiver(receiver) {
            print("iPhone scene: registered ground receiver at y=\(ground)")
        } else {
            print("iPhone scene: the ground receiver is not visible from this camera")
        }
        photography.setOcclusionBlurStrength(0.6)
        let request = try photography.prepareRender(objects: scene.objects + [box], mode: photography.renderMode)
        var scenario = Scenario(name: (photoreal ? "" : "preview-") + "iphone-portrait", request: request,
                                depthRevision: photography.depthEditRevision)
        // The drag moves the heart sideways a few millimetres per pointer sample.
        let objects = scene.objects
        let sideways = SIMD3<Float>(right)
        scenario.drag = Drag(moving: heart) { step in
            let moved = objects.map { object -> SceneObject in
                guard object.id == heart else { return object }
                var copy = object
                copy.position += sideways * (0.004 * Float(step))
                return copy
            }
            return try photography.prepareRender(objects: moved + [box], mode: photography.renderMode)
        }
        return scenario
    }

    enum LensChoice {
        /// A round pupil with the box-spread balanced tier: metric focus, soft edge, double edge, cat's eye,
        /// highlight gain, field curvature and a near and far clear range.
        case round
        /// A bladed, rotated pupil, which the balanced tier scatters: relative focus, soft and double edges.
        case bladed

        var settings: CameraLensSettings {
            var lens = CameraLensSettings()
            lens.isEnabled = true
            switch self {
            case .round:
                lens.alignedFocusUsesSceneDistance = true
                lens.fNumber = 1.8
                lens.focalLengthMM = 50
                lens.focusDistanceMeters = 1.3
                lens.nearClearMeters = 0.05
                lens.farClearMeters = 0.1
                lens.softness = 0.35
                lens.rim = 0.4
                lens.catsEye = 0.6
                lens.highlightBoost = 1.5
                lens.fieldCurvature = 0.3
            case .bladed:
                lens.fNumber = 1.4
                lens.focalLengthMM = 35
                lens.relativeFocus = 0.75
                lens.relativeNearClear = 0.02
                lens.relativeFarClear = 0.05
                lens.bladeCount = 6
                lens.rotationRadians = 0.4
                lens.softness = 0.2
                lens.rim = 0.3
                lens.catsEye = 0.3
                lens.highlightBoost = 1
                lens.fieldCurvature = -0.2
            }
            return lens
        }
    }

    /// A user VRM 0.x (blended and depth-writing MToon: eyelashes, bangs, outlines) standing in a real iPhone
    /// portrait with aligned depth, partly behind the photographed person, with the photo's occlusion blur.
    private static func vrmPhotoScenario(_ url: URL, photo: URL, lens: LensChoice?, aligned: Bool = true,
                                         photoreal: Bool = false) async throws -> Scenario {
        let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
        let photography = PhotoBackground()
        try await photography.load(from: photo, camera: camera)
        photography.setHDREnabled(true)
        try OffscreenCheck.require(photography.photo?.depth != nil, "the portrait carries depth")
        if aligned, photography.needsDepthScale {
            try OffscreenCheck.require(photography.selectReference(at: [0.4, 0.72]) && photography.alignDepth(referenceMetres: 1),
                                       "align the portrait's depth")
        }
        if !aligned { try OffscreenCheck.require(photography.needsDepthScale, "the portrait's depth is relative and unaligned") }
        let view = photography.camera
        let eye = SIMD3<Double>(view.eye), forward = simd_normalize(SIMD3<Double>(view.focus) - eye)
        let right = simd_normalize(simd_cross(forward, [0, 1, 0])), up = simd_cross(right, forward)
        let scene = SceneState()
        scene.isPaused = true
        try await scene.vrm.load(from: url, rightEdge: -0.1)
        var subject = try OffscreenCheck.value(scene.vrm.subject, "the loaded VRM")
        // About 1.25 m away, a little right of centre and lowered so the head sits mid-frame, facing the camera.
        let centre = eye + 1.25 * forward + 0.12 * right - 0.45 * up
        subject.position = SIMD3<Float>(centre)
        subject.heading = Float(atan2(-forward.x, -forward.z) * 180 / .pi)
        photography.setPhotoLightingEnabled(true)
        try addLight(.point, photography, camera: view) {
            $0.position = centre + 0.9 * up - 0.6 * right - 0.6 * forward
            $0.color = [1, 0.85, 0.7]
            $0.intensity = 1.5
            $0.size = 0.15
        }
        photography.setOcclusionBlurStrength(0.6)
        photography.setPhotorealistic(photoreal)
        var name = (photoreal ? "photoreal-" : "") + "vrm-photo-" + url.deletingPathExtension().lastPathComponent
        if let lens {
            photography.setLensSettings(lens.settings)
            name = (lens == .round ? "lens-round-" : "lens-bladed-") + (aligned ? "" : "unaligned-") + name
        }
        let request = try photography.prepareRender(objects: [], mode: photography.renderMode, avatars: [subject])
        var scenario = Scenario(name: name, request: request, depthRevision: photography.depthEditRevision)
        // The drag moves the person sideways a few millimetres per pointer sample.
        let placed = subject
        let sideways = SIMD3<Float>(right)
        scenario.drag = Drag(moving: placed.id) { step in
            var moved = placed
            moved.position += sideways * (0.004 * Float(step))
            return try photography.prepareRender(objects: [], mode: photography.renderMode, avatars: [moved])
        }
        return scenario
    }

    /// BX-39 at full size: a balloon half behind an in-focus occluding edge of a real depth photo (the pug's head,
    /// the rim of the tea glass), where the depth map is about a fifth of the photo's resolution.
    private static func edgeScenario(_ url: URL, painted: Bool = false, photoreal: Bool = false) async throws -> Scenario {
        let camera = WorkspaceCamera(focus: .zero, yaw: 0, tilt: 0, distance: 6)
        let photography = PhotoBackground()
        try await photography.load(from: url, camera: camera, applyCameraExif: false)
        photography.setHDREnabled(true)
        let source = try OffscreenCheck.value(photography.photo, "loaded photo")
        let depth = try OffscreenCheck.value(source.depth, "photo depth")
        // Going down each central column, the first strong far-to-near jump; keep the strongest.
        var best: (point: SIMD2<Float>, ratio: Float)?
        for column in stride(from: Float(0.3), through: 0.7, by: 0.01) {
            let x = min(depth.width - 1, Int(column * Float(depth.width)))
            for y in Int(0.15 * Float(depth.height))..<Int(0.85 * Float(depth.height)) {
                let far = depth.values[y * depth.width + x], near = depth.values[(y + 2) * depth.width + x]
                guard far.isFinite, near.isFinite, far > 0, near > 0, near < 0.75 * far else { continue }
                let point = SIMD2(column, (Float(y + 2) + 0.5) / Float(depth.height))
                if best == nil || far / near > best!.ratio { best = (point, far / near) }
                break
            }
        }
        let edge = try OffscreenCheck.value(best?.point, "an occluding edge in \(url.lastPathComponent)")
        try OffscreenCheck.require(photography.selectReference(at: edge) && photography.alignDepth(referenceMetres: 1.2),
                                   "align the depth at the occluder")
        let scene = SceneState()
        scene.isPaused = true
        let balloon = try OffscreenCheck.value(scene.selectedObject?.id, "the built-in balloon")
        let size = PhotoPreviewSize(source.color)
        let request = try photography.prepareRender(objects: scene.objects, avatars: [])
        let geometry = try PhotoCameraGeometry(camera: photography.renderingCamera(workspaceCamera: nil),
                                               intrinsics: request.projectionIntrinsics(for: size),
                                               width: size.width, height: size.height)
        let direction = geometry.direction(for: SIMD2(Double(edge.x) * Double(size.width), Double(edge.y) * Double(size.height)))
        let position = geometry.eye + 1.5 / simd_dot(direction, geometry.forward) * direction
        scene.setPosition(SIMD3<Float>(position), for: balloon)
        photography.setPhotoLightingEnabled(true)
        photography.setPhotorealistic(photoreal)
        var name = (photoreal ? "real-" : "") + "edge-" + url.deletingPathExtension().lastPathComponent
        if painted {
            // A hide stroke across the balloon and a reveal one over the occluder, with feather (BX-39 masks).
            _ = photography.beginOcclusionStroke(on: balloon, mode: .hide, diameter: 0.04, hardness: 0.5, opacity: 1,
                                                 at: edge + SIMD2(-0.03, -0.05))
            photography.moveOcclusionStroke(to: edge + SIMD2(0.03, -0.04))
            photography.finishOcclusionStroke()
            _ = photography.beginOcclusionStroke(on: balloon, mode: .reveal, diameter: 0.03, hardness: 0.8, opacity: 0.7,
                                                 at: edge + SIMD2(0.01, 0.02))
            photography.finishOcclusionStroke()
            photography.setOcclusionFeather(0.002, for: balloon)
            name += "-painted"
        }
        print("\(name): occluding edge at \(edge), balloon 1.5 m from the camera, 0.3 m behind the occluder")
        var scenario = Scenario(name: name, request: try photography.prepareRender(objects: scene.objects, avatars: []),
                                depthRevision: photography.depthEditRevision)
        scenario.edge = edge
        let objects = scene.objects
        let sideways = SIMD3<Float>(geometry.right)
        scenario.drag = Drag(moving: balloon) { step in
            let moved = objects.map { object -> SceneObject in
                guard object.id == balloon else { return object }
                var copy = object
                copy.position += sideways * (0.003 * Float(step))
                return copy
            }
            return try photography.prepareRender(objects: moved, avatars: [])
        }
        return scenario
    }

    // MARK: Lightweight preview

    /// CPU against GPU for the lightweight preview: each tier at 960, a drag, the full-size frame, the export and,
    /// on an occluding edge, crops of both devices.
    private static func lightweightComparisons(_ scenario: Scenario, output: URL, previewsOnly: Bool,
                                               gpuOnly: Bool = false) async throws -> [Comparison] {
        var report: [Comparison] = []
        let size = scenario.request.nativeSize.limited(to: 960)
        func measure(_ tier: String, _ size: PhotoPreviewSize?, _ quality: PhotoPreviewQuality) async throws -> Comparison {
            gpuOnly ? try await timeGPU(scenario, tier: tier, size: size, quality: quality, output: output)
                : try await compare(scenario, tier: tier, size: size, quality: quality, output: output)
        }
        for quality in [PhotoPreviewQuality.fast, .balanced, .standard] {
            report.append(try await measure(quality.rawValue, size, quality))
        }
        if let drag = scenario.drag {
            report.append(try await timeDrag(scenario, drag: drag, size: size, devices: gpuOnly ? [.gpu] : [.gpu, .cpu]))
        }
        guard !previewsOnly else { return report }
        // The complete frame at full size on the standard tier, and the saved export.
        report.append(try await measure("full-size", scenario.request.nativeSize, .standard))
        report.append(try await measure("export", nil, .standard))
        if gpuOnly { return report }
        if let edge = scenario.edge {
            // BBOX_OCCLUSION_EDGE=off and BBOX_OCCLUSION_DECONTAMINATE=off name the crops of the earlier edges.
            let suffix = (PhotoOcclusionRefinement.diagnosticEdgeRefinement ? "" : "-before") +
                (PhotoOcclusionRefinement.diagnosticDecontamination ? "" : "-nodecontaminate")
            for device in [PhotoRenderDevicePreference.cpu, .gpu] {
                PhotoGPU.diagnosticPreference.withLock { $0 = device }
                let image = try await scenario.request.exportSnapshot(captureLayers: false).image
                try writeCrop(image, around: edge, half: 90, scale: 4,
                              to: output.appendingPathComponent("\(scenario.name)-edge-\(device.rawValue)\(suffix).png"))
                let inputs = PhotoPreviewCache.Inputs(cache: PhotoPreviewCache(), depthRevision: scenario.depthRevision)
                let preview = try await scenario.request.render(previewSize: size, editingQuality: .standard,
                                                                previewInputs: inputs).image
                try writeCrop(preview, around: edge, half: 40, scale: 6,
                              to: output.appendingPathComponent("\(scenario.name)-edge960-\(device.rawValue)\(suffix).png"))
            }
        }
        return report
    }

    /// A drag on the fluid tier: one object moves a little for every frame, through the drag projection.
    private static func timeDrag(_ scenario: Scenario, drag: Drag, size: PhotoPreviewSize,
                                 devices: [PhotoRenderDevicePreference] = [.gpu, .cpu]) async throws -> Comparison {
        var result = Comparison()
        result.scene = scenario.name
        result.tier = "drag"
        result.size = [size.width, size.height]
        for device in devices {
            PhotoGPU.diagnosticPreference.withLock { $0 = device }
            let inputs = PhotoPreviewCache.Inputs(cache: PhotoPreviewCache(), depthRevision: scenario.depthRevision)
            let projection = PhotoDragProjection(movingID: drag.moving)
            var times: [Double] = []
            for step in 0..<20 {
                let request = try drag.request(step)
                let start = ContinuousClock.now
                _ = try await request.render(previewSize: size, editingQuality: .fast, previewInputs: inputs,
                                             recordsPreviewDepth: false, dragProjection: projection)
                times.append((ContinuousClock.now - start) / .milliseconds(1))
            }
            if device == .gpu {
                result.gpuMilliseconds = Array(times.dropFirst(4))
            } else {
                result.cpuMilliseconds = Array(times.dropFirst(4))
            }
        }
        print(summary(result))
        return result
    }

    private static func writeCrop(_ image: CGImage, around point: SIMD2<Float>, half: Int, scale: Int, to url: URL) throws {
        let x = Int(point.x * Float(image.width)), y = Int(point.y * Float(image.height))
        let rect = CGRect(x: max(0, x - half), y: max(0, y - half), width: 2 * half, height: 2 * half)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let cropped = try OffscreenCheck.value(PhotoOutput.sdrPNGImage(image).cropping(to: rect), "crop \(url.lastPathComponent)")
        let width = cropped.width * scale, height = cropped.height * scale
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw OffscreenCheck(step: "crop context")
        }
        context.interpolationQuality = .none
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        try write(try OffscreenCheck.value(context.makeImage(), "scaled crop"), to: url, sdr: false)
    }

    // MARK: Layers (BX-41 stage 5)

    /// One exported file on both devices, read back: per-channel differences on the 0–255 scale over every layer
    /// (colour premultiplied by the layer's alpha and sRGB-encoded, alpha and the editable mask linear; R, G, B, A,
    /// mask), layer records that differ, each device's time and a digest of the GPU file.
    private struct LayerComparison: Encodable {
        var scene = ""
        var file = ""
        var cpuMilliseconds: Double?
        var gpuMilliseconds: Double = 0
        var layers: [String] = []
        var mismatches: [String] = []
        var meanAbsolute: [Double] = []
        var p99: [Int] = []
        var maximum: [Int] = []
        var over2: Double = 0
        var over8: Double = 0
        var maskOver2: Double = 0
        var gpuDigest = ""
    }

    private struct ChannelStats {
        var histograms = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 5)
        var sums = [Double](repeating: 0, count: 5)
        var count = 0, over2 = 0, over8 = 0, maskOver2 = 0

        mutating func add(_ a: [Double], _ b: [Double]) {
            var largest = 0.0
            for channel in 0..<5 {
                let d = abs(a[channel] - b[channel])
                histograms[channel][min(255, Int(d.rounded()))] += 1
                sums[channel] += d
                if channel < 4 { largest = max(largest, d) }
            }
            count += 1
            if largest > 2 { over2 += 1 }
            if largest > 8 { over8 += 1 }
            if abs(a[4] - b[4]) > 2 { maskOver2 += 1 }
        }

        mutating func merge(_ other: Self) {
            for channel in 0..<5 {
                for value in 0..<256 { histograms[channel][value] += other.histograms[channel][value] }
                sums[channel] += other.sums[channel]
            }
            count += other.count
            over2 += other.over2
            over8 += other.over8
            maskOver2 += other.maskOver2
        }

        func percentile(_ channel: Int, _ fraction: Double) -> Int {
            let target = Int((Double(count) * fraction).rounded(.up))
            var seen = 0
            for (value, n) in histograms[channel].enumerated() {
                seen += n
                if seen >= target { return value }
            }
            return 255
        }

        var mean: [Double] { sums.map { count == 0 ? 0 : $0 / Double(count) } }
        var maximum: [Int] { histograms.map { histogram in histogram.lastIndex { $0 > 0 } ?? 0 } }

        var summary: String {
            "\(count) px, mean \(mean.map { String(format: "%.4f", $0) }.joined(separator: "/")), " +
            "p99 \((0..<5).map { String(percentile($0, 0.99)) }.joined(separator: "/")), " +
            "max \(maximum.map(String.init).joined(separator: "/")), >2/255 \(over2), >8/255 \(over8), mask >2/255 \(maskOver2)"
        }

        func fill(_ result: inout LayerComparison) {
            result.meanAbsolute = mean
            result.p99 = (0..<5).map { percentile($0, 0.99) }
            result.maximum = maximum
            result.over2 = count == 0 ? 0 : Double(over2) / Double(count)
            result.over8 = count == 0 ? 0 : Double(over8) / Double(count)
            result.maskOver2 = count == 0 ? 0 : Double(maskOver2) / Double(count)
        }
    }

    /// The scene's full PSD, then its object exports from one capture (`objectLayerRenderer`): one object as a
    /// tight PNG, all objects merged as a PNG and as a canvas PSD, and each object as a tight PSD (batch), on the GPU
    /// and then the CPU. `gpuOnly` writes and digests the GPU files alone, for comparing processes.
    private static func layerComparisons(_ scenario: Scenario, output: URL, gpuOnly: Bool) async throws -> [LayerComparison] {
        let subjects = scenario.request.layerSubjects
        let objects = subjects.map { WorkspaceObjectExport.Object(id: $0.id, name: $0.name) }
        try OffscreenCheck.require(!objects.isEmpty, "\(scenario.name) has objects to export")
        func milliseconds(since start: ContinuousClock.Instant) -> Double { (ContinuousClock.now - start) / .milliseconds(1) }
        var times: [String: [PhotoRenderDevicePreference: Double]] = [:]
        var files: [String] = []
        // Untimed: compile the GPU libraries, as the preview has done before an export in the app.
        PhotoGPU.diagnosticPreference.withLock { $0 = .gpu }
        _ = try await scenario.request.render(longestEdge: 240, captureLayers: true)
        for device in gpuOnly ? [PhotoRenderDevicePreference.gpu] : [.gpu, .cpu] {
            PhotoGPU.diagnosticPreference.withLock { $0 = device }
            let folder = output.appendingPathComponent("\(scenario.name)-\(device.rawValue)", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var started = ContinuousClock.now
            let snapshot = try await scenario.request.exportSnapshot(captureLayers: true)
            let rendered = milliseconds(since: started)
            started = ContinuousClock.now
            try snapshot.writePSD(to: folder.appendingPathComponent("frame.psd"), includeCaptureMetadata: false)
            times["frame.psd", default: [:]][device] = rendered + milliseconds(since: started)
            print("\(scenario.name) \(device.rawValue) PSD: render \(Int(rendered)) ms, write \(Int(milliseconds(since: started))) ms")

            started = ContinuousClock.now
            let renderer = try await scenario.request.objectLayerRenderer(subjects: subjects)
            let capture = milliseconds(since: started)
            func export(_ name: String, _ chosen: [WorkspaceObjectExport.Object], _ format: ObjectExportFormat,
                        _ framing: ObjectExportFraming) throws {
                let start = ContinuousClock.now
                try format.encode(chosen, from: renderer, framing: framing, to: folder.appendingPathComponent(name))
                // Each export action renders its own capture, so its time includes one capture.
                times[name, default: [:]][device] = capture + milliseconds(since: start)
            }
            // The first object with visible pixels, as a tight PNG.
            for object in objects {
                do {
                    try export("single.png", [object], .png, .tight)
                    break
                } catch PhotoObjectLayerError.noVisiblePixels {
                    continue
                }
            }
            try export("merged.png", objects, .png, .tight)
            try export("merged.psd", objects, .psd, .canvas)
            let batchStart = ContinuousClock.now
            for (index, object) in objects.enumerated() {
                do {
                    try ObjectExportFormat.psd.encode([object], from: renderer, framing: .tight,
                                                      to: folder.appendingPathComponent("batch-\(index).psd"))
                } catch PhotoObjectLayerError.noVisiblePixels {
                    continue
                }
            }
            times["batch.psd", default: [:]][device] = capture + milliseconds(since: batchStart)
            print("\(scenario.name) \(device.rawValue) object capture \(Int(capture)) ms")
            if device == .gpu {
                files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted()
            }
        }
        var report: [LayerComparison] = []
        for file in files {
            var result = LayerComparison()
            result.scene = scenario.name
            result.file = file
            let timing = file.hasPrefix("batch-") ? "batch.psd" : file
            result.gpuMilliseconds = times[timing]?[.gpu] ?? 0
            result.cpuMilliseconds = times[timing]?[.cpu]
            let gpuURL = output.appendingPathComponent("\(scenario.name)-gpu/\(file)")
            result.gpuDigest = SHA256.hash(data: try Data(contentsOf: gpuURL)).map { String(format: "%02x", $0) }.joined()
            if !gpuOnly {
                let cpuURL = output.appendingPathComponent("\(scenario.name)-cpu/\(file)")
                let stats = file.hasSuffix(".psd") ? try comparePSD(cpu: cpuURL, gpu: gpuURL, into: &result)
                    : try comparePNG(cpu: cpuURL, gpu: gpuURL, into: &result)
                stats.fill(&result)
            }
            let cpuTime = result.cpuMilliseconds.map { "\(Int($0)) ms" } ?? "-"
            print("\(scenario.name) \(file): CPU \(cpuTime), GPU \(Int(result.gpuMilliseconds)) ms, " +
                  "digest \(result.gpuDigest.prefix(16))" + (result.mismatches.isEmpty ? "" : ", records differ: \(result.mismatches)"))
            for line in result.layers { print("  \(line)") }
            report.append(result)
        }
        return report
    }

    /// The open balloon's own layer in the full PSD and the canvas object PSD, read back in canvas pixels, must cover
    /// its traced silhouette, bead and through-both-walls pixels; its tight object PSD and PNG must hold about as many
    /// covered pixels in about the silhouette's box.
    private static func checkOpenLayers(_ scene: String, _ silhouette: OpenSilhouette, output: URL, gpuOnly: Bool) throws {
        let threshold: Float = 0.5 / 255
        var box = PhotoPixelBounds(top: .max, left: .max, bottom: .min, right: .min)
        for pixel in silhouette.pixels { box.include(x: pixel % silhouette.width, y: pixel / silhouette.width) }
        print("\(scene) silhouette: \(silhouette.pixels.count) px, bead \(silhouette.bead.count), " +
              "through both walls \(silhouette.through.count), box \(box.width)x\(box.height) at (\(box.left), \(box.top))")
        try OffscreenCheck.require(silhouette.pixels.count > 1000 && silhouette.bead.count > 20 && silhouette.through.count > 100,
                                   "\(scene) traces the balloon, its bead and both walls")
        for device in gpuOnly ? ["gpu"] : ["gpu", "cpu"] {
            let folder = output.appendingPathComponent("\(scene)-\(device)", isDirectory: true)
            for file in ["frame.psd", "merged.psd"] {
                let psd = try PSDReader(url: folder.appendingPathComponent(file))
                try OffscreenCheck.require(psd.width == silhouette.width && psd.height == silhouette.height, "\(file) is the frame's canvas")
                let layer = try OffscreenCheck.value(psd.layers.first { $0.name == silhouette.name }, "\(file) has a \(silhouette.name) layer")
                let b = layer.bounds
                var alpha = [Float](repeating: 0, count: psd.width * psd.height)
                for y in b.top..<b.bottom {
                    for x in b.left..<b.right where (0..<psd.width).contains(x) && (0..<psd.height).contains(y) {
                        let i = (y - b.top) * b.width + x - b.left
                        alpha[y * psd.width + x] = (layer.channels[-1]?[i] ?? 1) * (layer.channels[-2]?[i] ?? 1)
                    }
                }
                func covered(_ pixels: Set<Int>) -> Double {
                    Double(pixels.count { alpha[$0] > threshold }) / Double(max(1, pixels.count))
                }
                let outside = alpha.indices.count { alpha[$0] > threshold && !silhouette.pixels.contains($0) }
                let mean = silhouette.pixels.reduce(0.0) { $0 + Double(alpha[$1]) } / Double(silhouette.pixels.count)
                let (all, bead, through) = (covered(silhouette.pixels), covered(silhouette.bead), covered(silhouette.through))
                print(String(format: "  %@ %@ layer %dx%d at (%d, %d): covers %.4f of the silhouette, bead %.4f, " +
                             "both walls %.4f, mean alpha %.3f, %d covered px outside", device, file, b.width, b.height,
                             b.left, b.top, all, bead, through, mean, outside))
                try OffscreenCheck.require(all > 0.99 && bead > 0.99 && through > 0.99,
                                           "\(device) \(file) covers the open balloon's silhouette, bead and walls")
            }
            let tight = try PSDReader(url: folder.appendingPathComponent("batch-0.psd"))
            let layer = try OffscreenCheck.value(tight.layers.first { $0.name == silhouette.name }, "batch-0.psd is the balloon")
            let alphas = layer.channels[-1] ?? []
            let masks = layer.channels[-2] ?? []
            let tightCovered = alphas.indices.count { alphas[$0] * (masks.isEmpty ? 1 : masks[$0]) > threshold }
            let png = try RGBAImage(try { () throws -> CGImage in
                let url = folder.appendingPathComponent("single.png")
                let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "open single.png")
                return try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, 0, nil), "decode single.png")
            }())
            let pngCovered = (0..<(png.width * png.height)).count { png[$0].w > 0 }
            print("  \(device) batch-0.psd \(tight.width)x\(tight.height), \(tightCovered) covered px; " +
                  "single.png \(png.width)x\(png.height), \(pngCovered) covered px")
            for (count, width, height, file) in [(tightCovered, tight.width, tight.height, "batch-0.psd"),
                                                 (pngCovered, png.width, png.height, "single.png")] {
                try OffscreenCheck.require(count >= silhouette.pixels.count * 99 / 100 && abs(width - box.width) <= 4 &&
                                           abs(height - box.height) <= 4, "\(device) \(file) holds the open balloon")
            }
        }
    }

    private static func comparePSD(cpu: URL, gpu: URL, into result: inout LayerComparison) throws -> ChannelStats {
        let a = try PSDReader(url: cpu), b = try PSDReader(url: gpu)
        try OffscreenCheck.require(a.width == b.width && a.height == b.height, "\(result.file) canvases match")
        if a.layers.count != b.layers.count { result.mismatches.append("layers \(a.layers.count) vs \(b.layers.count)") }
        func encoded(_ value: Float) -> Double {
            let v = Double(min(1, max(0, value)))
            return 255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055)
        }
        func sample(_ layer: PSDReader.Layer, _ x: Int, _ y: Int) -> [Double] {
            let bounds = layer.bounds
            guard (bounds.top..<bounds.bottom).contains(y), (bounds.left..<bounds.right).contains(x) else { return [0, 0, 0, 0, 0] }
            let i = (y - bounds.top) * bounds.width + x - bounds.left
            let alpha = layer.channels[-1]?[i] ?? 1
            let rgb = (0..<3).map { encoded((layer.channels[Int16($0)]?[i] ?? 0) * alpha) }
            return rgb + [255 * Double(alpha), 255 * Double(layer.channels[-2]?[i] ?? 0)]
        }
        var total = ChannelStats()
        for (p, q) in zip(a.layers, b.layers) {
            if p.name != q.name || p.hidden != q.hidden { result.mismatches.append("layer \(p.name) vs \(q.name)") }
            if p.bounds.top != q.bounds.top || p.bounds.left != q.bounds.left || p.bounds.bottom != q.bounds.bottom ||
                p.bounds.right != q.bounds.right {
                result.mismatches.append("\(p.name) bounds \(p.bounds) vs \(q.bounds)")
            }
            if Set(p.channels.keys) != Set(q.channels.keys) { result.mismatches.append("\(p.name) channels differ") }
            var stats = ChannelStats()
            let area = p.bounds.union(q.bounds)
            for y in area.top..<area.bottom {
                for x in area.left..<area.right { stats.add(sample(p, x, y), sample(q, x, y)) }
            }
            result.layers.append("\(p.name): \(stats.summary)")
            total.merge(stats)
        }
        var merged = ChannelStats()
        for (u, v) in zip(a.merged, b.merged) {
            merged.add((0..<3).map { encoded(u[$0]) } + [255 * Double(u.w), 0], (0..<3).map { encoded(v[$0]) } + [255 * Double(v.w), 0])
        }
        result.layers.append("merged: \(merged.summary)")
        return total
    }

    private static func comparePNG(cpu: URL, gpu: URL, into result: inout LayerComparison) throws -> ChannelStats {
        func load(_ url: URL) throws -> CGImage {
            let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "open \(url.lastPathComponent)")
            return try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, 0, nil), "decode \(url.lastPathComponent)")
        }
        let p = try load(cpu), q = try load(gpu)
        if p.width != q.width || p.height != q.height {
            result.mismatches.append("size \(p.width)x\(p.height) vs \(q.width)x\(q.height)")
            return ChannelStats()
        }
        let a = try RGBAImage(p), b = try RGBAImage(q)
        var stats = ChannelStats()
        for pixel in 0..<(a.width * a.height) {
            let u = SIMD4<Double>(a[pixel]), v = SIMD4<Double>(b[pixel])
            stats.add([u.x, u.y, u.z, u.w, 0], [v.x, v.y, v.z, v.w, 0])
        }
        result.layers.append("pixels: \(stats.summary)")
        return stats
    }

    // MARK: Rendering

    private static func image(_ frame: PhotoBackground.Frame) throws -> CGImage { frame.image }

    private static func render(_ scenario: Scenario, device: PhotoRenderDevicePreference, size: PhotoPreviewSize?,
                               quality: PhotoPreviewQuality, inputs: PhotoPreviewCache.Inputs,
                               runs: Int) async throws -> (CGImage, PhotoFrameDepth?, [Double]) {
        PhotoGPU.diagnosticPreference.withLock { $0 = device }
        var times: [Double] = []
        var last: (CGImage, PhotoFrameDepth?)?
        var firstPixels: Data?
        var repeatsDiffer = 0
        for _ in 0..<runs {
            let start = ContinuousClock.now
            if let size {
                let frame = try await scenario.request.render(previewSize: size, editingQuality: quality, previewInputs: inputs)
                last = (frame.image, frame.depth)
            } else {
                let snapshot = try await scenario.request.exportSnapshot(captureLayers: false)
                last = (snapshot.image, snapshot.depth)
            }
            times.append((ContinuousClock.now - start) / .milliseconds(1))
            // The same request must render the same pixels every time.
            let pixels = last?.0.dataProvider?.data as Data?
            if let firstPixels { if pixels != firstPixels { repeatsDiffer += 1 } } else { firstPixels = pixels }
        }
        if repeatsDiffer > 0 {
            print("\(scenario.name) \(device.rawValue) \(quality.rawValue): \(repeatsDiffer) of \(runs - 1) repeats differ from the first")
        }
        let (image, depth) = try OffscreenCheck.value(last, "a rendered frame")
        return (image, depth, times)
    }

    private static func compare(_ scenario: Scenario, tier: String, size: PhotoPreviewSize?, quality: PhotoPreviewQuality,
                                output: URL) async throws -> Comparison {
        let inputs = PhotoPreviewCache.Inputs(cache: PhotoPreviewCache(), depthRevision: scenario.depthRevision)
        // The first frame of each device prepares its caches and, on the GPU, compiles the tracer.
        let export = size == nil
        let gpu = try await render(scenario, device: .gpu, size: size, quality: quality, inputs: inputs, runs: export ? 2 : 4)
        let cpu = try await render(scenario, device: .cpu, size: size, quality: quality, inputs: inputs,
                                   runs: export || quality == .standard ? 1 : 2)
        var result = try difference(cpu: cpu.0, gpu: gpu.0, name: "\(scenario.name)-\(tier)", output: output)
        result.scene = scenario.name
        result.tier = tier
        result.cpuMilliseconds = cpu.2
        result.gpuMilliseconds = Array(gpu.2.dropFirst())
        if let a = cpu.1, let b = gpu.1, a.metres.count == b.metres.count {
            var mismatched = 0
            for (x, y) in zip(a.metres, b.metres) where x.isFinite != y.isFinite || (x.isFinite && abs(x - y) > 1e-3 * max(1, x)) {
                mismatched += 1
            }
            result.depthMismatch = Double(mismatched) / Double(a.metres.count)
        }
        print(summary(result))
        return result
    }

    /// BX-15 and BX-16 through the GPU tracer: a standard-quality frame saved as HDR HEIC keeps its highlights and
    /// wide colours on an independent system decode and carries a readable depth map of the composition.
    private static func checkHDRDepth(_ scenario: Scenario, output: URL) async throws {
        PhotoGPU.diagnosticPreference.withLock { $0 = .gpu }
        let frame = try await scenario.request.render(longestEdge: 960)
        let depth = try OffscreenCheck.value(frame.depth, "\(scenario.name) GPU frame depth")
        let heic = output.appendingPathComponent("\(scenario.name)-gpu-hdr.heic")
        try PhotoExportSnapshot(frame: frame).writeHDRHEIC(to: heic, includeCaptureMetadata: false)
        // Only a camera photo carries colours outside sRGB. A studio scene with sRGB materials checks the HDR container.
        let photographic = scenario.request.hasCaptureMetadata
        try PhotoHDRCheck.readExport(url: heic, masterHasHighlights: photographic && frame.image.calculatedContentHeadroom > 1.05)
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(heic as CFURL, nil), "open GPU HEIC")
        let index = CGImageSourceGetPrimaryImageIndex(source)
        var map: ScreenDepth?
        for kind in [kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypeDepth] where map == nil {
            if let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kind) as? [AnyHashable: Any] {
                map = try ScreenDepth(AVDepthData(fromDictionaryRepresentation: info))
            }
        }
        let saved = try OffscreenCheck.value(map, "\(scenario.name) GPU HEIC depth")
        // A studio plate has no depth, so only the objects carry samples. The file keeps the frame's coverage.
        let finite = saved.values.count { $0.isFinite && $0 > 0 }
        let rendered = depth.metres.count { $0.isFinite && $0 > 0 }
        let scale = Double(saved.values.count) / Double(max(1, depth.metres.count))
        try OffscreenCheck.require(finite > 0 && abs(Double(finite) - Double(rendered) * scale) <= 0.05 * Double(rendered) * scale,
                                   "the GPU frame's HEIC carries its depth samples")
        print("\(scenario.name) HDR+depth: \(frame.image.width)x\(frame.image.height) headroom " +
              "\(String(format: "%.2f", frame.image.calculatedContentHeadroom)), frame depth \(depth.width)x\(depth.height) " +
              "(\(depth.metres.count { $0.isFinite }) finite), HEIC depth \(saved.width)x\(saved.height) (\(finite) finite)")
    }

    /// An editing frame dropped for a newer one: cancel a standard-tier trace after 150 ms, then time how long the
    /// cancelled task takes to end and how long the next fluid-tier frame takes behind it.
    private static func cancelLatency(_ scenario: Scenario, size: PhotoPreviewSize) async throws {
        PhotoGPU.diagnosticPreference.withLock { $0 = .gpu }
        let inputs = PhotoPreviewCache.Inputs(cache: PhotoPreviewCache(), depthRevision: scenario.depthRevision)
        let request = scenario.request
        _ = try await request.render(previewSize: size, editingQuality: .fast, previewInputs: inputs)
        var idle = ContinuousClock.now
        _ = try await request.render(previewSize: size, editingQuality: .fast, previewInputs: inputs)
        let alone = (ContinuousClock.now - idle) / .milliseconds(1)
        let task = Task.detached {
            try await request.render(previewSize: size, editingQuality: .standard, previewInputs: inputs)
        }
        try await Task.sleep(for: .milliseconds(150))
        let cancelled = ContinuousClock.now
        task.cancel()
        let outcome = await task.result
        let ended = (ContinuousClock.now - cancelled) / .milliseconds(1)
        idle = ContinuousClock.now
        _ = try await request.render(previewSize: size, editingQuality: .fast, previewInputs: inputs)
        let next = (ContinuousClock.now - idle) / .milliseconds(1)
        let state = if case .failure(let error) = outcome, error is CancellationError { "cancelled" } else { "finished" }
        print("\(scenario.name) cancel: standard frame \(state) \(Int(ended.rounded())) ms after cancel; " +
              "next fast frame \(Int(next.rounded())) ms (alone \(Int(alone.rounded())) ms)")
    }

    private static func timeGPU(_ scenario: Scenario, tier: String, size: PhotoPreviewSize?, quality: PhotoPreviewQuality,
                                output: URL) async throws -> Comparison {
        let inputs = PhotoPreviewCache.Inputs(cache: PhotoPreviewCache(), depthRevision: scenario.depthRevision)
        let gpu = try await render(scenario, device: .gpu, size: size, quality: quality, inputs: inputs, runs: size == nil ? 3 : 5)
        try write(gpu.0, to: output.appendingPathComponent("\(scenario.name)-\(tier)-gpu.png"))
        var result = Comparison()
        result.scene = scenario.name
        result.tier = tier
        result.size = [gpu.0.width, gpu.0.height]
        result.gpuMilliseconds = Array(gpu.2.dropFirst())
        print(summary(result))
        return result
    }

    private static func summary(_ result: Comparison) -> String {
        func ms(_ values: [Double]) -> String {
            values.isEmpty ? "-" : String(Int(values.sorted()[values.count / 2].rounded()))
        }
        let channels = result.meanAbsolute.map { String(format: "%.4f", $0) }.joined(separator: "/")
        return "\(result.scene) \(result.tier) \(result.size.map(String.init).joined(separator: "x")): " +
            "CPU \(ms(result.cpuMilliseconds)) ms, GPU \(ms(result.gpuMilliseconds)) ms; mean |d| RGB \(channels), " +
            "p99 \(result.p99), max \(result.maximum), >2/255 \(String(format: "%.4f%%", 100 * result.over2)), " +
            ">8/255 \(String(format: "%.4f%%", 100 * result.over8))" +
            (result.depthMismatch.map { String(format: ", depth mismatch %.4f%%", 100 * $0) } ?? "")
    }

    private static func difference(cpu: CGImage, gpu: CGImage, name: String, output: URL) throws -> Comparison {
        let a = try RGBAImage(PhotoOutput.sdrPNGImage(cpu))
        let b = try RGBAImage(PhotoOutput.sdrPNGImage(gpu))
        try OffscreenCheck.require(a.width == b.width && a.height == b.height, "CPU and GPU frames share a size")
        let count = a.width * a.height
        var histograms = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 3)
        var sums = [Int](repeating: 0, count: 3)
        var over2 = 0, over8 = 0
        var bytes = [UInt8](repeating: 255, count: count * 4)
        for pixel in 0..<count {
            let p = SIMD4<Int>(truncatingIfNeeded: a[pixel]), q = SIMD4<Int>(truncatingIfNeeded: b[pixel])
            var largest = 0
            for channel in 0..<3 {
                let d = abs(p[channel] - q[channel])
                histograms[channel][d] += 1
                sums[channel] += d
                largest = max(largest, d)
                bytes[pixel * 4 + channel] = UInt8(min(255, d * 16))
            }
            if largest > 2 { over2 += 1 }
            if largest > 8 { over8 += 1 }
        }
        let amplified = try RGBAImage(cgImage: bytes, width: a.width, height: a.height)
        try write(cpu, to: output.appendingPathComponent("\(name)-cpu.png"))
        try write(gpu, to: output.appendingPathComponent("\(name)-gpu.png"))
        try write(try amplified.cgImage(), to: output.appendingPathComponent("\(name)-diff16x.png"), sdr: false)
        func percentile(_ histogram: [Int], _ fraction: Double) -> Int {
            let target = Int((Double(count) * fraction).rounded(.up))
            var seen = 0
            for (value, n) in histogram.enumerated() {
                seen += n
                if seen >= target { return value }
            }
            return 255
        }
        var result = Comparison()
        result.size = [a.width, a.height]
        result.meanAbsolute = sums.map { Double($0) / Double(count) }
        result.p99 = histograms.map { percentile($0, 0.99) }
        result.maximum = histograms.map { histogram in histogram.lastIndex { $0 > 0 } ?? 0 }
        result.over2 = Double(over2) / Double(count)
        result.over8 = Double(over8) / Double(count)
        return result
    }

    private static func write(_ image: CGImage, to url: URL, sdr: Bool = true) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "open \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(destination, sdr ? try PhotoOutput.sdrPNGImage(image) : image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write \(url.lastPathComponent)")
    }
}

private extension RGBAImage {
    init(cgImage bytes: [UInt8], width: Int, height: Int) throws {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw PhotoCheckError("无法生成差异图。")
        }
        try self.init(image)
    }
}
#endif
