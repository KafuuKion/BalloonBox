#if BALLOONBOX_OFFSCREEN
import AVFoundation
import CoreGraphics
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
    }

    private struct Drag {
        let moving: UUID
        let request: @MainActor (Int) throws -> PhotoBackground.RenderRequest
    }

    /// `gpuOnly` times the GPU frames alone, for timing runs after a comparison has checked the pixels.
    /// `only` keeps the scenes whose names start with it; `previewsOnly` skips the full-size exports.
    static func run(output: URL, roundModel: URL, vrm: URL?, photo: URL?, cpuExports: Bool, gpuOnly: Bool = false,
                    only: String? = nil, previewsOnly: Bool = false, lightweight: Bool = false,
                    edgePhotos: [URL] = []) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        guard PhotoGPU.shared != nil else { throw PhotoCheckError("这台机器没有可用的GPU光线追踪。") }
        var scenarios = try await studioScenarios(roundModel: roundModel, photoreal: !lightweight)
        if let vrm { scenarios.append(try await vrmScenario(vrm, photoreal: !lightweight)) }
        if let photo { scenarios.append(try await photoScenario(photo, photoreal: !lightweight)) }
        if lightweight {
            for url in edgePhotos { scenarios.append(try await edgeScenario(url)) }
            if let first = edgePhotos.first { scenarios.append(try await edgeScenario(first, painted: true)) }
            if let vrm, let photo {
                // Blended VRM 0.x materials over a depth photo, without and with the lens (BX-41 stage 3).
                scenarios.append(try await vrmPhotoScenario(vrm, photo: photo, lens: nil))
                scenarios.append(try await vrmPhotoScenario(vrm, photo: photo, lens: .round))
                scenarios.append(try await vrmPhotoScenario(vrm, photo: photo, lens: .bladed))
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
    private static func vrmPhotoScenario(_ url: URL, photo: URL, lens: LensChoice?) async throws -> Scenario {
        let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
        let photography = PhotoBackground()
        try await photography.load(from: photo, camera: camera)
        photography.setHDREnabled(true)
        try OffscreenCheck.require(photography.photo?.depth != nil, "the portrait carries depth")
        if photography.needsDepthScale {
            try OffscreenCheck.require(photography.selectReference(at: [0.4, 0.72]) && photography.alignDepth(referenceMetres: 1),
                                       "align the portrait's depth")
        }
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
        var name = "vrm-photo-" + url.deletingPathExtension().lastPathComponent
        if let lens {
            photography.setLensSettings(lens.settings)
            name = (lens == .round ? "lens-round-" : "lens-bladed-") + name
        }
        let request = try photography.prepareRender(objects: [], avatars: [subject])
        var scenario = Scenario(name: name, request: request, depthRevision: photography.depthEditRevision)
        // The drag moves the person sideways a few millimetres per pointer sample.
        let placed = subject
        let sideways = SIMD3<Float>(right)
        scenario.drag = Drag(moving: placed.id) { step in
            var moved = placed
            moved.position += sideways * (0.004 * Float(step))
            return try photography.prepareRender(objects: [], avatars: [moved])
        }
        return scenario
    }

    /// BX-39 at full size: a balloon half behind an in-focus occluding edge of a real depth photo (the pug's head,
    /// the rim of the tea glass), where the depth map is about a fifth of the photo's resolution.
    private static func edgeScenario(_ url: URL, painted: Bool = false) async throws -> Scenario {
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
        var name = "edge-" + url.deletingPathExtension().lastPathComponent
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
