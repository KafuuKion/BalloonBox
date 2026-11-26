import CoreGraphics
import CoreImage
import CryptoKit
import Foundation
import ImageIO
import simd

@MainActor
enum PhotoPreviewDeliveryCheck {
    private struct Bitmap: Encodable, Equatable {
        let size: [Int]
        let sha256: String
        let bitsPerComponent: Int
        let colorSpace: String?
        let headroom: Float
        let peakLinearRGB: Float
    }

    private struct Depth: Encodable, Equatable {
        let size: [Int]
        let validSamples: Int
        let sha256: String
        let isRelative: Bool
        let scale: Float?
    }

    private struct FrameReceipt: Encodable, Equatable {
        let hdrMaster: Bitmap
        let sdr: Bitmap
        let visibleDepth: Depth
        let editedPhotoDepth: Depth
        let camera: [Double]
        let hdrDisplayEnabled: Bool
        let mode: String
        let incompleteModels: [String]
        let sourcePath: String?
        let hasCaptureMetadata: Bool
    }

    private static let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private static let readback = CIContext(options: [
        .workingColorSpace: linearSRGB,
        .workingFormat: CIFormat.RGBAf,
        .useSoftwareRenderer: true,
        .cacheIntermediates: false
    ])

    private static func openProject(_ document: SceneDocument) async throws -> (SceneState, PhotoBackground) {
        let scene = SceneState()
        let photo = PhotoBackground()
        scene.beginDocumentOperation()
        defer { scene.endDocumentOperation() }
        let backdrop = try await PhotoBackground.prepareDocumentPhotography(document.photography)
        try await scene.open(document)
        photo.applyDocumentPhotography(backdrop, workspaceCamera: scene.editorCamera,
                                       configuration: document.checkpoint?.photoConfiguration)
        return (scene, photo)
    }

    private struct ImageDifference: Encodable {
        let meanAbsoluteRGB: Double
        let rootMeanSquareRGB: Double
        let changedPixels: Int
        let meanAbsoluteAdjacentLumaDifference: Double
    }

    private struct QualityMeasurement: Encodable {
        let quality: PhotoPreviewQuality
        let deliveryCompleteMS: Double
        let diagnosticReadbackAndPNGMS: Double
        let frame: FrameReceipt
        let differenceFromStandard: ImageDifference
        let differenceFromPinhole: ImageDifference
        let poseHandles: [String: [Double]]
    }

    private struct QualityReport: Encodable {
        let projectSHA256: String
        let legacyDefault: PhotoPreviewQuality
        let samples: [QualityMeasurement]
        let lensInputHDR: Bitmap
        let lensInputSDR: Bitmap
        let avatarUndoMS: Double
        let avatarRedoMS: Double
        let checks: [String]
        let reloadedQuality: PhotoPreviewQuality
        let lockedOutput: ExportReceipt
        let studio: StudioReport
    }

    static func runQuality(sceneFile: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let document = try SceneDocument.read(from: sceneFile)
        let projectSHA = try await SceneDocument.Resource.fingerprint(of: sceneFile)
        try OffscreenCheck.require(document.version == 5 && document.checkpoint?.photoConfiguration?.editingPreviewQuality == nil &&
                                   document.photography?.depthEdits != nil && document.avatar?.motion != nil,
                                   "use the legacy V5 project with depth edits and VRMA")
        let (scene, photo) = try await openProject(document)
        let defaultQuality = photo.editingPreviewQuality
        try OffscreenCheck.require(defaultQuality == .standard && scene.isPaused && scene.unavailableResources.isEmpty &&
                                   photo.showsPreview && !photo.isPhotorealistic && photo.lensSettings.isEnabled,
                                   "reopen the intact legacy V5 project in standard lens preview")
        let avatar = try OffscreenCheck.value(scene.vrm.subject, "restored VRMA avatar")
        let panels = WorkspacePanelActions()
        if let layout = document.checkpoint?.panelLayout { panels.restoreLayout(layout) }
        scene.installActionHistory(photography: photo, panels: panels)
        let history = try OffscreenCheck.value(scene.sceneHistory, "real workspace history")
        let delivery = PhotoPreviewDelivery()
        let clock = ContinuousClock()

        func revision() -> PhotoPreviewDelivery.Revision {
            PhotoPreviewDelivery.Revision(scene: scene, photography: photo, vrm: scene.vrm)
        }
        func changeQuality(_ quality: PhotoPreviewQuality) {
            scene.edit("调整编辑预览质量") { photo.editingPreviewQuality = quality }
        }
        func moveAvatar() {
            scene.edit("移动VRM人物") { scene.setPosition(avatar.position + SIMD3(0.20, -0.05, 0.15), for: avatar.id) }
        }
        let frozen = try photo.prepareRender(objects: scene.objects, mode: .preview, vrm: scene.vrm.subject,
            workspaceCamera: scene.editorCamera, membraneSurfaces: scene.membraneSurfaces,
            importedMembranes: scene.importedMembraneSurfaces)
        let edge = try OffscreenCheck.value(frozen.outputLongestEdge, "standard lightweight frame size")
        let posePoints: [String: SIMD3<Float>] = try Dictionary(uniqueKeysWithValues:
            VRMLimbPose.Limb.allCases.flatMap { limb in
                let pose = try OffscreenCheck.value(scene.vrm.limbPoseSnapshot(limb), "restored posed limb " + limb.rawValue)
                let endpoint = (limb.bones.endpoint, pose.chain.endpoint.position)
                return limb.isLeg ? [endpoint, (limb.bones.bend, pose.chain.bend.position)] : [endpoint]
            })
        var deliveryTimings: [PhotoPreviewQuality: Double] = [:]
        func sample(_ requested: PhotoPreviewDelivery.Revision) async throws -> PhotoBackground.Frame {
            let start = clock.now
            try await delivery.render(scene: scene, photography: photo, vrm: scene.vrm, revision: requested)
            deliveryTimings[requested.quality] = milliseconds(start.duration(to: clock.now))
            let frame = try OffscreenCheck.value(delivery.finished(for: requested), "complete displayed frame")
            let displayed = frame.presentationImage(hdrEnabled: photo.isHDREnabled)
            try OffscreenCheck.require(delivery.visible(for: requested)?.image(hdrEnabled: photo.isHDREnabled) === displayed &&
                                       delivery.output(for: requested) != nil, "display the requested completed quality and enable Save")
            return frame
        }
        func checkOpenVRMActionBoundary(_ requested: PhotoPreviewDelivery.Revision,
                                        baseline: PhotoBackground.Frame) async throws {
            let layoutToken = try OffscreenCheck.value(history.begin("调整面板宽度"), "open a normal history action")
            let layoutHoldsPreview = history.holdsPhotographyPreview
            let layoutEnded = history.end(layoutToken, changed: false)
            try OffscreenCheck.require(layoutEnded && !layoutHoldsPreview, "unrelated history actions keep photography active")
            let limb = VRMLimbPose.Limb.leftArm
            let previousLimb = scene.vrm.selectedPoseLimb
            defer { scene.vrm.selectPoseLimb(previousLimb) }
            scene.vrm.selectPoseLimb(limb)
            let initial = try OffscreenCheck.value(scene.vrm.limbPoseSnapshot(limb), "snapshot the historical VRM drag")
            let geometry = try OffscreenCheck.value(baseline.cameraGeometry, "reuse the displayed photo camera")
            let solver = try OffscreenCheck.value(VRMLimbPose.Drag(snapshot: initial, camera: geometry),
                                                  "start the historical VRM drag solver")
            let before = try OffscreenCheck.value(scene.vrm.limbPoseSnapshot(limb), "record the untouched VRM skeleton")
            let beforeImage = delivery.visible(for: requested)?.image(hdrEnabled: photo.isHDREnabled)
            let action = try OffscreenCheck.value(
                VRMLimbPoseAction(scene: scene, snapshot: initial, handle: .endpoint),
                "hold the real VRM history action")
            defer { action.cancel() }
            try OffscreenCheck.require(history.holdsPhotographyPreview, "hold photography inside the VRM history boundary")
            do {
                try await delivery.render(scene: scene, photography: photo, vrm: scene.vrm, revision: requested)
                throw OffscreenCheck(step: "render during an open VRM action")
            } catch is CancellationError {}
            try OffscreenCheck.require(delivery.visible(for: requested)?.image(hdrEnabled: photo.isHDREnabled) === beforeImage &&
                                       delivery.finished(for: requested) != nil && delivery.output(for: requested) != nil,
                                       "reject the open-action render before creating a request")
            for translation in [SIMD2<Double>(18, -7), SIMD2<Double>(-12, 5), SIMD2<Double>(4, 9)] {
                try OffscreenCheck.require(solver.solution(translation: translation, canvas: geometry.dimensions) != nil,
                                           "solve a held VRM drag sample")
            }
            let after = try OffscreenCheck.value(scene.vrm.limbPoseSnapshot(limb), "read the untouched VRM skeleton")
            try OffscreenCheck.require(after.chain.root.position == before.chain.root.position &&
                                       after.chain.bend.position == before.chain.bend.position &&
                                       after.chain.endpoint.position == before.chain.endpoint.position &&
                                       after.chain.root.manualAngles == before.chain.root.manualAngles &&
                                       after.chain.bend.manualAngles == before.chain.bend.manualAngles,
                                       "preview drag samples do not publish the real skeleton")
            action.cancel()
            try OffscreenCheck.require(!history.holdsPhotographyPreview, "cancel the VRM action boundary")
        }

        // Time the synchronous history operations with no renderer running.
        moveAvatar()
        let moved = try OffscreenCheck.value(scene.vrm.subject?.position, "moved avatar")
        try OffscreenCheck.require(moved != avatar.position, "apply a real avatar move")
        let restoredStart = clock.now
        try history.undoNow()
        let undoMS = milliseconds(restoredStart.duration(to: clock.now))
        try OffscreenCheck.require(scene.vrm.subject?.position == avatar.position, "undo restores the original placement")
        let redoStart = clock.now
        try history.redoNow()
        let redoMS = milliseconds(redoStart.duration(to: clock.now))
        try OffscreenCheck.require(scene.vrm.subject?.position == moved, "redo restores the moved placement")
        try history.undoNow()
        try OffscreenCheck.require(scene.vrm.subject?.position == avatar.position, "return to the original pose for the fast frame")

        let standardRevision = revision()
        let standardFrame = try await sample(standardRevision)
        try await checkOpenVRMActionBoundary(standardRevision, baseline: standardFrame)
        let standardOutput = try OffscreenCheck.value(delivery.output(for: standardRevision), "lock the standard export reference")
        let standardImage = delivery.visible(for: standardRevision)?.image(hdrEnabled: photo.isHDREnabled)
        changeQuality(.balanced)
        let balancedRevision = revision()
        try OffscreenCheck.require(balancedRevision != standardRevision &&
                                   delivery.visible(for: balancedRevision)?.image(hdrEnabled: photo.isHDREnabled) === standardImage &&
                                   delivery.output(for: balancedRevision) == nil,
                                   "keep standard visible while the balanced frame is pending and disable Save")
        let balancedFrame = try await sample(balancedRevision)

        moveAvatar()
        let obsoleteRevision = revision()
        var oldFinished = false
        let obsolete = Task {
            defer { oldFinished = true }
            try await delivery.render(scene: scene, photography: photo, vrm: scene.vrm, revision: obsoleteRevision)
        }
        defer { obsolete.cancel() }
        while !oldFinished && !delivery.isDevelopingLens(for: obsoleteRevision) {
            try await Task.sleep(for: .milliseconds(1))
        }
        try OffscreenCheck.require(delivery.isDevelopingLens(for: obsoleteRevision), "start rendering the moved avatar before superseding it")
        try history.undoNow()
        obsolete.cancel()

        changeQuality(.fast)
        try history.undoNow()
        try OffscreenCheck.require(photo.editingPreviewQuality == .balanced, "undo the quality selection")
        try history.redoNow()
        try OffscreenCheck.require(photo.editingPreviewQuality == .fast, "redo the quality selection")
        let fastRevision = revision()
        try OffscreenCheck.require(delivery.visible(for: fastRevision) != nil && delivery.output(for: fastRevision) == nil,
                                   "retain the last same-source preview while changing to fast")
        let fastFrame = try await sample(fastRevision)
        do {
            try await obsolete.value
            throw OffscreenCheck(step: "superseded render incorrectly completed")
        } catch is CancellationError {
            let fastFrame = try OffscreenCheck.value(delivery.finished(for: fastRevision), "fast frame after stale render ends")
            try OffscreenCheck.require(delivery.finished(for: obsoleteRevision) == nil &&
                                       delivery.visible(for: fastRevision)?.image(hdrEnabled: photo.isHDREnabled) === fastFrame.displayImage,
                                       "superseded rendering cannot replace the fast image or become saveable")
        }
        // Capture the standard pre-lens composite once for the pixel comparison.
        var standardInput: PhotoBackground.LensInput?
        _ = try await frozen.render(longestEdge: edge, editingQuality: .standard) { standardInput = $0 }
        let pinhole = try OffscreenCheck.value(standardInput, "the standard tier's pre-lens composite")
        let lensInputHDR = try bitmap(pinhole.hdr)
        let lensInputSDR = try bitmap(pinhole.sdr)
        let pinholePixels = try comparisonPixels(pinhole.sdr)
        let reference = try comparisonPixels(standardFrame.sdrImage)
        let samples = try [(PhotoPreviewQuality.standard, standardFrame), (.balanced, balancedFrame), (.fast, fastFrame)].map { quality, frame in
            let started = clock.now
            let frameReceipt = try receipt(frame, expectedEdge: edge)
            let camera = try OffscreenCheck.value(frame.cameraGeometry, "camera used for the pose handles")
            let poseHandles = try posePoints.mapValues { point in
                let pixel = try OffscreenCheck.value(VRMLimbPose.project(point, camera: camera, canvas: camera.dimensions),
                                                     "project a restored pose handle using the displayed camera")
                return [pixel.x, pixel.y]
            }
            try writePreviewPNG(frame.sdrImage, to: output.appendingPathComponent("editing-" + quality.rawValue + ".png"))
            let pixels = quality == .standard ? reference : try comparisonPixels(frame.sdrImage)
            return try QualityMeasurement(quality: quality,
                deliveryCompleteMS: OffscreenCheck.value(deliveryTimings[quality], "completed delivery timing"),
                diagnosticReadbackAndPNGMS: milliseconds(started.duration(to: clock.now)),
                frame: frameReceipt,
                differenceFromStandard: imageDifference(pixels, comparedWith: reference, width: frame.image.width),
                differenceFromPinhole: imageDifference(pixels, comparedWith: pinholePixels, width: frame.image.width),
                poseHandles: poseHandles)
        }
        let standard = samples[0], balanced = samples[1], fast = samples[2]
        try OffscreenCheck.require(samples.allSatisfy {
            $0.frame.mode == standard.frame.mode && $0.frame.hdrDisplayEnabled == standard.frame.hdrDisplayEnabled &&
                $0.frame.sdr.size == [720, 960] && $0.frame.hdrMaster.size == [720, 960] &&
                $0.frame.hdrMaster.colorSpace == standard.frame.hdrMaster.colorSpace &&
                $0.frame.hdrMaster.headroom > 1 && $0.frame.hdrMaster.peakLinearRGB > 1 &&
                $0.frame.visibleDepth == standard.frame.visibleDepth && $0.frame.editedPhotoDepth == standard.frame.editedPhotoDepth &&
                $0.frame.camera == standard.frame.camera && $0.poseHandles == standard.poseHandles
        }, "all three frames preserve the full-size HDR, visible and edited depth, camera and pose handles")
        try OffscreenCheck.require(balanced.differenceFromStandard.changedPixels > 0 &&
                                   balanced.differenceFromPinhole.changedPixels > 0 &&
                                   fast.differenceFromStandard.changedPixels > 0 &&
                                   fast.frame.hdrMaster == lensInputHDR && fast.frame.sdr == lensInputSDR,
                                   "balanced visibly develops depth of field and fast exactly matches the real pre-lens composite")
        try writePreviewPNG(pinhole.sdr, to: output.appendingPathComponent("editing-pinhole.png"))

        let savedURL = output.appendingPathComponent("quality.balloonbox.json")
        scene.beginDocumentOperation()
        do {
            defer { scene.endDocumentOperation() }
            try scene.makeProjectDocument(photography: photo, panelLayout: panels.layout).write(to: savedURL)
        }
        let saved = try SceneDocument.read(from: savedURL)
        let (reopened, reopenedPhoto) = try await openProject(saved)
        try OffscreenCheck.require(saved.version == 5 && reopenedPhoto.editingPreviewQuality == .fast &&
                                   reopenedPhoto.makeDocumentConfiguration() == photo.makeDocumentConfiguration() &&
                                   reopened.vrm.subject?.position == avatar.position && reopened.unavailableResources.isEmpty &&
                                   reopened.isPaused, "reopen the saved quality and paused V5 composition")

        let locked = try OffscreenCheck.value(delivery.output(for: fastRevision), "lock Save from the completed fast preview")
        moveAvatar()
        changeQuality(.balanced)
        scene.edit("写实静帧") { photo.setPhotorealistic(true) }
        try OffscreenCheck.require(scene.vrm.subject?.position == moved && photo.editingPreviewQuality == .balanced &&
                                   photo.isPhotorealistic && delivery.output(for: revision()) == nil,
                                   "change pose, quality and mode while the previous Save is locked")
        let snapshot = try await locked.snapshot()
        let savedDepth = try OffscreenCheck.value(snapshot.depth, "full-size locked depth")
        let lockedDepth = depthReceipt(width: savedDepth.width, height: savedDepth.height, samples: savedDepth.metres,
                                       relative: savedDepth.isRelative, scale: nil)
        let lockedHDR = try bitmap(snapshot.image)
        try OffscreenCheck.require(lockedHDR == standard.frame.hdrMaster &&
                                   lockedDepth == standard.frame.visibleDepth &&
                                   snapshot.mode.label == standard.frame.mode && snapshot.captureMetadata != nil,
                                   "locked Save uses the original pose, lens, mode, size and depth")
        try history.undoNow()
        try history.undoNow()
        try history.undoNow()
        try OffscreenCheck.require(scene.vrm.subject?.position == avatar.position && photo.editingPreviewQuality == .fast &&
                                   !photo.isPhotorealistic, "return the live scene to its original pose and preview mode")

        let exported = try exportReceipt(snapshot, prefix: "locked-fast", output: output)
        try OffscreenCheck.require(exported.png.size == standard.frame.sdr.size &&
                                   exported.heic.size == standard.frame.hdrMaster.size &&
                                   exported.disparitySize == standard.frame.visibleDepth.size,
                                   "reopen the original-size PNG, 10-bit HDR HEIC and aligned disparity")
        let baselineExport = try exportReceipt(try await standardOutput.snapshot(), prefix: "standard", output: output)
        try OffscreenCheck.require(exported == baselineExport, "the locked fast export matches standard PNG, HDR HEIC and disparity")

        let studio = try await smallStudioQuality(output: output)
        let report = QualityReport(projectSHA256: projectSHA, legacyDefault: defaultQuality,
                                   samples: samples, lensInputHDR: lensInputHDR,
                                   lensInputSDR: lensInputSDR, avatarUndoMS: undoMS, avatarRedoMS: redoMS,
                                   checks: ["retained prior frame", "superseded render rejected", "avatar undo and redo",
                                            "quality undo and redo", "saved project reopened", "locked full-size export",
                                            "identical depth, camera, and pose handles at 720×960",
                                            "fast matches the standard pre-lens HDR and SDR composite",
                                            "native-size photorealistic editing and a separate standard export"],
                                   reloadedQuality: reopenedPhoto.editingPreviewQuality, lockedOutput: exported,
                                   studio: studio)
        try encoder.encode(report).write(to: output.appendingPathComponent("preview-quality.json"), options: .atomic)
    }

    private static func comparisonPixels(_ image: CGImage) throws -> [SIMD4<Float>] {
        let pixels = readPixels(image)
        try OffscreenCheck.require(pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite },
                                   "read finite linear sRGB pixels at the actual display dimensions")
        return pixels
    }

    private static func imageDifference(_ pixels: [SIMD4<Float>], comparedWith reference: [SIMD4<Float>],
                                        width: Int) -> ImageDifference {
        let luma = SIMD4<Float>(0.2126, 0.7152, 0.0722, 0)
        var absolute = 0.0
        var squared = 0.0
        var changed = 0
        var adjacent = 0.0
        var adjacentPairs = 0
        for index in pixels.indices {
            let pixel = pixels[index]
            let delta = pixel - reference[index]
            absolute += Double(abs(delta.x) + abs(delta.y) + abs(delta.z))
            squared += Double(delta.x * delta.x + delta.y * delta.y + delta.z * delta.z)
            if delta.x != 0 || delta.y != 0 || delta.z != 0 { changed += 1 }
            if index % width != 0 {
                adjacent += Double(abs(simd_dot(pixel - pixels[index - 1], luma)))
                adjacentPairs += 1
            }
            if index >= width {
                adjacent += Double(abs(simd_dot(pixel - pixels[index - width], luma)))
                adjacentPairs += 1
            }
        }
        let channels = Double(pixels.count * 3)
        return ImageDifference(meanAbsoluteRGB: absolute / channels, rootMeanSquareRGB: (squared / channels).squareRoot(),
                               changedPixels: changed, meanAbsoluteAdjacentLumaDifference: adjacent / Double(adjacentPairs))
    }

    private static func writePreviewPNG(_ image: CGImage, to url: URL) throws {
        let file = try OffscreenCheck.value(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil),
                                          "write the actual SDR editing composition")
        CGImageDestinationAddImage(file, image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(file), "finish the observed editing PNG")
    }

    private struct StudioReport: Encodable {
        let editing: [String: Bitmap]
        let fastDifferenceFromStandard: ImageDifference
        let balancedDifferenceFromStandard: ImageDifference
        let fastRenderMS: Double
        let balancedRenderMS: Double
        let standardRenderMS: Double
        let fastShadowPixelsAt240: Int
        let fastUnshadowedReceiverPixelsAt240: Int
        let saved: Bitmap
        let savedPNGSHA256: String
    }

    private static func smallStudioQuality(output: URL) async throws -> StudioReport {
        let scene = SceneState()
        scene.isPaused = true
        let initialBalloon = try OffscreenCheck.value(scene.objects.first, "default studio balloon")
        scene.setPosition([10, 10, 10], for: initialBalloon.id)
        let receiver = scene.add(.box)
        scene.setPosition([0, 0.35, 0], for: receiver)
        let blocker = scene.add(.sphere)
        let camera = WorkspaceCamera(focus: [0, 0.9, 0.35], yaw: 0, tilt: 0.45, distance: 3.8)
        scene.setViewCamera(camera)
        let photo = PhotoBackground()
        photo.presentScene(camera: camera)
        photo.setPhotorealistic(true)
        photo.setPhotoLightingEnabled(true)
        let light = try OffscreenCheck.value(photo.photoLighting, "use the studio key light")
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: nil, width: 960, height: 640)
        let towardKey = PhotoLighting.Shading(light, camera: geometry).worldDirection
        scene.setPosition([0, 0.7, 0] + 1.4 * SIMD3<Float>(towardKey), for: blocker)

        let delivery = PhotoPreviewDelivery()
        let clock = ContinuousClock()
        var frames: [PhotoPreviewQuality: PhotoBackground.Frame] = [:]
        var editing: [String: Bitmap] = [:]
        var renderMS: [PhotoPreviewQuality: Double] = [:]
        var lockedFast: PhotoPreviewOutput?
        var standardOutput: PhotoPreviewOutput?
        for quality in PhotoPreviewQuality.allCases {
            photo.editingPreviewQuality = quality
            let revision = PhotoPreviewDelivery.Revision(scene: scene, photography: photo, vrm: scene.vrm)
            let start = clock.now
            try await delivery.render(scene: scene, photography: photo, vrm: scene.vrm, revision: revision)
            renderMS[quality] = milliseconds(start.duration(to: clock.now))
            let frame = try OffscreenCheck.value(delivery.finished(for: revision), "completed studio editing frame")
            let chosen = try OffscreenCheck.value(delivery.output(for: revision), "available studio export")
            try OffscreenCheck.require([frame.image.width, frame.image.height] == [960, 640] &&
                                       frame.mode.label == photo.renderMode.label && frame.depth != nil,
                                       "photorealistic editing uses the original studio dimensions and visible depth")
            switch (quality, chosen) {
            case (.standard, .ready): standardOutput = chosen
            case (.balanced, .render): break
            case (.fast, .render): lockedFast = chosen
            default: throw OffscreenCheck(step: "a native-size draft must still require a fresh standard export")
            }
            frames[quality] = frame
            editing[quality.rawValue] = try bitmap(frame.sdrImage)
            try writePreviewPNG(frame.sdrImage, to: output.appendingPathComponent("studio-editing-" + quality.rawValue + ".png"))
        }
        let standard = try OffscreenCheck.value(frames[.standard], "reference studio editing frame")
        let balanced = try OffscreenCheck.value(frames[.balanced], "balanced studio editing frame")
        let fast = try OffscreenCheck.value(frames[.fast], "fast studio editing frame")
        let standardPixels = try comparisonPixels(standard.sdrImage)
        let fastDifference = try imageDifference(comparisonPixels(fast.sdrImage), comparedWith: standardPixels, width: 960)
        let balancedDifference = try imageDifference(comparisonPixels(balanced.sdrImage), comparedWith: standardPixels, width: 960)
        try OffscreenCheck.require(fastDifference.changedPixels > 0 && balancedDifference.changedPixels > 0 &&
                                   editing[PhotoPreviewQuality.fast.rawValue] != editing[PhotoPreviewQuality.balanced.rawValue] &&
                                   fast.projectionIntrinsics?.focal == standard.projectionIntrinsics?.focal &&
                                   balanced.projectionIntrinsics?.focal == standard.projectionIntrinsics?.focal &&
                                   fast.projectionIntrinsics?.center == standard.projectionIntrinsics?.center &&
                                   balanced.projectionIntrinsics?.center == standard.projectionIntrinsics?.center,
                                   "all studio tiers retain the same camera and produce distinct native-size color results")

        // Capture shadow rays at a small size to keep diagnostic storage separate from full-size editing.
        let shadowRequest = try photo.prepareRender(objects: scene.objects, mode: photo.renderMode,
                                                    captureEvidence: true, workspaceCamera: camera)
        let shadowFrame = try await shadowRequest.render(longestEdge: 240, editingQuality: .fast)
        let evidence = try OffscreenCheck.value(shadowFrame.transmission, "capture the fast tier's actual key-shadow rays")
        let clearRequest = try photo.prepareRender(objects: scene.objects.filter { $0.id != blocker },
            mode: photo.renderMode, captureEvidence: true, workspaceCamera: camera)
        let clearFrame = try await clearRequest.render(longestEdge: 240, editingQuality: .fast)
        let clearRays = try OffscreenCheck.value(clearFrame.transmission, "trace the same receiver without its blocker")
        let shadowColor = try RGBAImage(shadowFrame.sdrImage)
        let clearColor = try RGBAImage(clearFrame.sdrImage)
        var shadowPixels = 0, litPixels = 0
        for (pixel, ray) in evidence.rays where ray.terminalObject == receiver {
            guard let control = clearRays.rays[pixel], control.terminalObject == receiver,
                  control.terminalPoint == ray.terminalPoint else { continue }
            if ray.keyShadowBlocker == blocker && shadowColor[pixel] != clearColor[pixel] {
                shadowPixels += 1
            } else if ray.keyShadowBlocker == nil && control.keyShadowBlocker == nil && shadowColor[pixel] == clearColor[pixel] {
                litPixels += 1
            }
        }
        try OffscreenCheck.require(shadowPixels > 0 && litPixels > 0,
            "one-ray editing shows the blocker's real shadow and unchanged unshadowed receiver; counts \(shadowPixels), \(litPixels)")

        // Save the locked fast composition after a live edit. Its bytes must match the standard reference.
        let locked = try OffscreenCheck.value(lockedFast, "lock studio Save while editing at fast quality")
        let reference = try OffscreenCheck.value(standardOutput, "lock original studio standard output")
        let blockerPosition = try OffscreenCheck.value(scene.workspaceObject(blocker)?.position, "studio blocker placement")
        scene.setPosition(blockerPosition + [0.3, 0, 0], for: blocker)
        let snapshot = try await locked.snapshot()
        let baseline = try await reference.snapshot()
        let savedHDR = try bitmap(snapshot.image)
        let referenceHDR = try bitmap(baseline.image)
        try OffscreenCheck.require(savedHDR == referenceHDR &&
                                   snapshot.depth?.metres.map(\.bitPattern) == baseline.depth?.metres.map(\.bitPattern),
                                   "the locked fast export rerenders standard HDR and depth for the original studio placement")
        let url = output.appendingPathComponent("studio-full.png")
        let baselineURL = output.appendingPathComponent("studio-standard.png")
        try snapshot.writePNG(to: url, includeCaptureMetadata: false)
        try baseline.writePNG(to: baselineURL, includeCaptureMetadata: false)
        let bytes = try Data(contentsOf: url)
        let baselineBytes = try Data(contentsOf: baselineURL)
        try OffscreenCheck.require(bytes == baselineBytes, "the fast Save writes the actual standard PNG bytes")
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "reopen generated studio PNG")
        let decoded = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, 0, nil), "decode generated studio PNG")
        let saved = try bitmap(decoded)
        try OffscreenCheck.require(saved.size == [960, 640], "save original-size studio output")

        // The explicit full-size action also produces a ready standard frame while the editing selection stays fast.
        scene.setPosition(blockerPosition, for: blocker)
        let revision = PhotoPreviewDelivery.Revision(scene: scene, photography: photo, vrm: scene.vrm)
        try await delivery.render(scene: scene, photography: photo, vrm: scene.vrm, revision: revision, useOutputSize: true)
        let generated = try OffscreenCheck.value(delivery.finished(for: revision), "generated full-size studio display")
        let chosen = try OffscreenCheck.value(delivery.output(for: revision), "save generated studio display")
        guard case .ready = chosen else { throw OffscreenCheck(step: "explicit full-size studio render must be ready to save") }
        let generatedHDR = try bitmap(generated.image)
        try OffscreenCheck.require(generatedHDR == referenceHDR && photo.editingPreviewQuality == .fast,
                                   "generate the standard studio frame at native size while retaining the fast editing selection")
        return try StudioReport(editing: editing, fastDifferenceFromStandard: fastDifference,
                            balancedDifferenceFromStandard: balancedDifference,
                            fastRenderMS: OffscreenCheck.value(renderMS[.fast], "fast studio timing"),
                            balancedRenderMS: OffscreenCheck.value(renderMS[.balanced], "balanced studio timing"),
                            standardRenderMS: OffscreenCheck.value(renderMS[.standard], "standard studio timing"),
                            fastShadowPixelsAt240: shadowPixels, fastUnshadowedReceiverPixelsAt240: litPixels,
                            saved: saved, savedPNGSHA256: bytes.withUnsafeBytes { digest($0) })
    }

    private static func receipt(_ frame: PhotoBackground.Frame, sdr: Bitmap? = nil, expectedEdge: Int = 960) throws -> FrameReceipt {
        let depth = try OffscreenCheck.value(frame.depth, "actual visible-surface depth")
        let plate = try OffscreenCheck.value(frame.photoDepth, "edited plate used by the completed frame")
        let camera = try OffscreenCheck.value(frame.cameraGeometry, "completed frame camera geometry")
        let visible = depthReceipt(width: depth.width, height: depth.height, samples: depth.metres,
                                   relative: depth.isRelative, scale: nil)
        let edited = depthReceipt(width: plate.map.width, height: plate.map.height, samples: plate.map.values,
                                  relative: plate.map.accuracy == .relative, scale: plate.scale)
        try OffscreenCheck.require(visible.validSamples > 0 && edited.validSamples > 0 && edited.scale != nil &&
                                   visible.size == [frame.image.width, frame.image.height] &&
                                   visible.size == [frame.sdrImage.width, frame.sdrImage.height] &&
                                   max(frame.image.width, frame.image.height) == expectedEdge && frame.incompleteModels.isEmpty,
                                   "render both color images with registered edited depth and complete geometry at the expected size")
        return try FrameReceipt(hdrMaster: bitmap(frame.image), sdr: sdr ?? bitmap(frame.sdrImage),
                                visibleDepth: visible, editedPhotoDepth: edited,
                                camera: [camera.eye.x, camera.eye.y, camera.eye.z, camera.right.x, camera.right.y, camera.right.z,
                                         camera.forward.x, camera.forward.y, camera.forward.z, camera.up.x, camera.up.y, camera.up.z,
                                         camera.dimensions.x, camera.dimensions.y, camera.focal.x, camera.focal.y,
                                         camera.center.x, camera.center.y],
                                hdrDisplayEnabled: frame.hdrEnabled, mode: frame.mode.label,
                                incompleteModels: frame.incompleteModels, sourcePath: frame.sourceURL?.path,
                                hasCaptureMetadata: frame.captureMetadata != nil)
    }

    private struct ExportReceipt: Encodable, Equatable {
        let png: Bitmap
        let heic: Bitmap
        let disparitySHA256: String
        let disparitySize: [Int]
    }

    private static func exportReceipt(_ snapshot: PhotoExportSnapshot, prefix: String, output: URL) throws -> ExportReceipt {
        let pngURL = output.appendingPathComponent(prefix + ".png")
        let heicURL = output.appendingPathComponent(prefix + ".heic")
        try snapshot.writePNG(to: pngURL, includeCaptureMetadata: true)
        try snapshot.writeHDRHEIC(to: heicURL, includeCaptureMetadata: true)
        let png = try OffscreenCheck.value(CGImageSourceCreateWithURL(pngURL as CFURL, nil), "reopen PNG")
        let heic = try OffscreenCheck.value(CGImageSourceCreateWithURL(heicURL as CFURL, nil), "reopen HEIC")
        let primary = CGImageSourceGetPrimaryImageIndex(heic)
        let hdr = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let pngImage = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(png, 0, nil), "decode PNG pixels")
        let hdrImage = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(heic, primary, hdr), "decode HDR pixels")
        let disparity = try OffscreenCheck.value(try PhotoDepthExportCheck.DecodedMap(heic, index: primary,
            types: [kCGImageAuxiliaryDataTypeDisparity]), "decode auxiliary disparity")
        try OffscreenCheck.require(hdrImage.bitsPerComponent == 10 && hdrImage.colorSpace?.name == CGColorSpace.itur_2100_PQ &&
            disparity.width == hdrImage.width && disparity.height == hdrImage.height,
            "retain the 10-bit PQ image and its aligned disparity")
        return try ExportReceipt(png: bitmap(pngImage), heic: bitmap(hdrImage),
            disparitySHA256: disparity.disparities.withUnsafeBytes { digest($0) }, disparitySize: [disparity.width, disparity.height])
    }

    private static func readPixels(_ image: CGImage) -> [SIMD4<Float>] {
        let width = image.width
        let height = image.height
        var pixels = [SIMD4<Float>](repeating: SIMD4(repeating: .nan), count: width * height)
        pixels.withUnsafeMutableBytes { bytes in
            readback.render(CIImage(cgImage: image), toBitmap: bytes.baseAddress!, rowBytes: width * 16,
                            bounds: CGRect(x: 0, y: 0, width: width, height: height),
                            format: .RGBAf, colorSpace: linearSRGB)
        }
        return pixels
    }

    private static func bitmap(_ image: CGImage) throws -> Bitmap {
        // Materialize deferred SDR conversion and keep values above reference white in the HDR master.
        let pixels = try comparisonPixels(image)
        let peak = pixels.reduce(Float(0)) { max($0, max($1.x, max($1.y, $1.z))) }
        try OffscreenCheck.require(peak > 0, "materialized bitmap contains actual color")
        return Bitmap(size: [image.width, image.height], sha256: pixels.withUnsafeBytes { digest($0) },
                      bitsPerComponent: image.bitsPerComponent, colorSpace: image.colorSpace?.name.map { $0 as String },
                      headroom: image.contentHeadroom, peakLinearRGB: peak)
    }

    private static func depthReceipt(width: Int, height: Int, samples: [Float], relative: Bool, scale: Float?) -> Depth {
        Depth(size: [width, height], validSamples: samples.count { $0.isFinite && $0 > 0 },
              sha256: samples.withUnsafeBytes { digest($0) }, isRelative: relative, scale: scale)
    }

    private static func digest(_ bytes: UnsafeRawBufferPointer) -> String {
        SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }
}
