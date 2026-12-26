import AVFoundation
import CoreGraphics
import Foundation
import Observation
import simd

@MainActor
@Observable
final class PhotoBackground {
    enum RenderMode: Sendable {
        case preview
        case photorealistic(membranes: [UUID: PhotoObjectMaterial])

        var label: String {
            switch self {
            case .preview: "轻量预览"
            case .photorealistic: "写实静帧"
            }
        }
    }

    struct Frame: Sendable {
        /// The frame's pixels as the pane presents them, and the master and SDR images made from them on demand.
        let display: PhotoFrameImage
        let depth: PhotoFrameDepth?
        let captureMetadata: PhotoCaptureMetadata?
        let hdrEnabled: Bool
        let sourceURL: URL?
        let sourceResource: SceneDocument.Resource?
        let mode: RenderMode
        let incompleteModels: [String]
        let transmission: PhotoTransmissionEvidence?
        // The photographed surface used for this frame's occlusion, frozen with the color result.
        let photoDepth: PhotoDepthSnapshot?
        var cameraGeometry: PhotoCameraGeometry? = nil
        var layerExport: PhotoLayerExport? = nil
        // Object exports replay this frame's lens on the selected objects alone.
        var objectLens: PhotoObjectLens? = nil

        var projectionIntrinsics: PhotoIntrinsics? {
            cameraGeometry.map { geometry in
                PhotoIntrinsics(focal: SIMD2<Float>(geometry.focal / geometry.dimensions),
                                center: SIMD2<Float>(geometry.center / geometry.dimensions),
                                screenOrientation: geometry.screenOrientation)
            }
        }

        /// The HDR master saves and exports read. A display frame makes it on first use, exactly as before.
        var image: CGImage { display.masterImage }
        /// The SDR image the pane used to draw; the pane now presents `display` with the same tone curve.
        var sdrImage: CGImage { display.sdrImage }

        func presentationImage(hdrEnabled: Bool) -> CGImage { hdrEnabled ? image : sdrImage }
        var displayImage: CGImage { presentationImage(hdrEnabled: hdrEnabled) }
    }

    struct LensInput: Sendable {
        let display: PhotoFrameImage
        let camera: PhotoCameraGeometry
        let photoDepth: PhotoDepthSnapshot?

        var hdr: CGImage { display.masterImage }
        var sdr: CGImage { display.sdrImage }
    }

    typealias LensInputHandler = @MainActor @Sendable (LensInput) -> Void

    struct RenderRequest: Sendable {
        fileprivate let photo: FixedCameraPhoto
        fileprivate let photoDepth: PhotoDepthSnapshot?
        fileprivate let photoObjects: [PhotoObject]
        fileprivate let incompleteModels: [String]
        let layerSubjects: [PhotoLayerSubject]
        fileprivate let camera: WorkspaceCamera
        fileprivate let avatars: [VRMPhotoSubject]
        let mode: RenderMode
        fileprivate let captureEvidence: Bool
        fileprivate let lighting: PhotoLighting?
        fileprivate let keyLightArea: PhotoKeyLightArea
        fileprivate let membraneShadows: Bool
        fileprivate let receiver: PhotoShadowReceiver?
        fileprivate let sourceURL: URL?
        fileprivate let sourceResource: SceneDocument.Resource?
        fileprivate let hdrEnabled: Bool
        fileprivate let lens: CameraLensSettings
        fileprivate let fixedPhoto: Bool
        fileprivate let recordedIntrinsics: PhotoIntrinsics?
        fileprivate let useProjectionScale: Bool
        // The studio's plate is a flat color. Its output frame comes from the user or the window.
        fileprivate var studioOutputSize: PhotoPreviewSize? = nil
        // BX-39: occlusion blur strength and painted masks, and the original depth the blur is measured against.
        fileprivate var occlusion = PhotoOcclusionSettings()
        fileprivate var originalDepth: ScreenDepth? = nil
        fileprivate var previewCrystalMaterials: [UUID: PhotoCrystalLatex] = [:]

        /// The fluid tier keeps hard depth edges, like its sharp lens. Painted masks apply on every tier.
        private func occlusionRefinement(editingQuality: PhotoPreviewQuality, depthScale: Float?) -> PhotoOcclusionRefinement {
            let measures = fixedPhoto && occlusion.blurStrength > 0 && editingQuality != .fast && depthScale != nil
            let model = measures ? originalDepth.flatMap { PhotoDefocusModel.cached(color: photo.color, depth: $0) } : nil
            return PhotoOcclusionRefinement(settings: fixedPhoto ? occlusion : PhotoOcclusionSettings(), model: model,
                                            refinesEdges: fixedPhoto && depthScale != nil && photo.depth != nil)
        }

        var nativeSize: PhotoPreviewSize { studioOutputSize ?? PhotoPreviewSize(photo.color) }
        var hasCaptureMetadata: Bool { photo.captureMetadata != nil }

        func checkObjectExportDestination(_ destination: URL) throws {
            guard let original = (try? sourceResource?.resolve()) ?? sourceURL else { return }
            let source = original.standardizedFileURL.resolvingSymlinksInPath()
            let target = destination.standardizedFileURL.resolvingSymlinksInPath()
            let sourceID = try? source.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
            let targetID = try? target.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
            guard source.path != target.path && !(sourceID?.isEqual(targetID) ?? false) else {
                throw PhotoCheckError("请选择其他文件名，保留导入的照片原件。")
            }
        }

        /// Render the final photograph in this request's mode, size and lens, capturing layers
        /// for the given subjects only. Other objects stay in the plate as holdouts.
        func objectLayerRenderer(subjects: [PhotoLayerSubject]) async throws -> PhotoObjectLayerRenderer {
            guard !subjects.isEmpty else { throw PhotoCheckError("请选择要导出的场景物体。") }
            let frame = try await renderFrame(captureLayers: true, objectSubjects: subjects, requiresSDRPresentation: false)
            return try PhotoObjectLayerRenderer(frame: frame)
        }

        func posedPhotoObjects() throws -> [PhotoObject] {
            let objects = if previewCrystalMaterials.isEmpty {
                photoObjects
            } else {
                try photoObjects.flatMap { object in
                    try Task.checkCancellation()
                    return object.objectID.flatMap { previewCrystalMaterials[$0] }?.previewParts(of: object) ?? [object]
                }
            }
            return objects + (try avatars.flatMap { try $0.photoObjects(photographyEye: camera.eye) })
        }

        func projectionIntrinsics(for size: PhotoPreviewSize) -> PhotoIntrinsics? {
            CameraLensFrame.intrinsics(lens, fixedPhoto: fixedPhoto, recorded: recordedIntrinsics,
                                       width: size.width, height: size.height,
                                       equivalentFocalLengthMM: camera.equivalentFocalLengthMM)
        }

        /// The depth editor delivers the fixed plate itself at native size, without scene optics.
        func editedBackgroundSnapshot() async throws -> PhotoExportSnapshot {
            guard fixedPhoto, let photoDepth else { throw PhotoCheckError("当前照片没有可保存的深度。") }
            let size = nativeSize
            let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: projectionIntrinsics(for: size),
                                                   width: size.width, height: size.height)
            let projection = PhotoIntrinsics(focal: SIMD2<Float>(geometry.focal / geometry.dimensions),
                                             center: SIMD2<Float>(geometry.center / geometry.dimensions),
                                             screenOrientation: geometry.screenOrientation)
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                // Keep the camera's auxiliary grid for a reusable background. Expanding
                // it to the color raster hides its sample boundaries from the reimport's renderer.
                let map = photoDepth.map
                let empty = [Float](repeating: .infinity, count: map.values.count)
                guard let depth = try PhotoFrameDepth.composited(photo: photo, depthScale: photoDepth.scale,
                    width: map.width, height: map.height, virtualDepth: empty) else {
                    throw PhotoCheckError("当前照片没有可保存的深度。")
                }
                return PhotoExportSnapshot(editedBackground: photo.color, depth: depth,
                                           captureMetadata: photo.captureMetadata, projection: projection,
                                           sourceURL: sourceURL, sourceResource: sourceResource)
            }
            return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        }

        func render(longestEdge: Int? = nil, previewSize: PhotoPreviewSize? = nil,
                    editingQuality: PhotoPreviewQuality = .standard,
                    previewInputs: PhotoPreviewCache.Inputs? = nil,
                    recordsPreviewDepth: Bool = true,
                    onPreviewLensInput: LensInputHandler? = nil, captureLayers: Bool = false,
                    dragProjection: PhotoDragProjection? = nil) async throws -> Frame {
            try await renderFrame(longestEdge: longestEdge, previewSize: previewSize, editingQuality: editingQuality,
                                  previewInputs: previewInputs, recordsPreviewDepth: recordsPreviewDepth,
                                  onPreviewLensInput: onPreviewLensInput, captureLayers: captureLayers,
                                  dragProjection: dragProjection, requiresSDRPresentation: true)
        }

        func exportSnapshot(captureLayers: Bool) async throws -> PhotoExportSnapshot {
            let frame = try await renderFrame(captureLayers: captureLayers, requiresSDRPresentation: false)
            return PhotoExportSnapshot(frame: frame)
        }

        private func renderFrame(longestEdge: Int? = nil, previewSize: PhotoPreviewSize? = nil,
                                 editingQuality: PhotoPreviewQuality = .standard,
                                 previewInputs: PhotoPreviewCache.Inputs? = nil,
                                 recordsPreviewDepth: Bool = true,
                                 onPreviewLensInput: LensInputHandler? = nil, captureLayers: Bool = false,
                                 objectSubjects: [PhotoLayerSubject]? = nil,
                                 dragProjection: PhotoDragProjection? = nil,
                                 requiresSDRPresentation: Bool) async throws -> Frame {
            try Task.checkCancellation()
            let size = previewSize ?? nativeSize.limited(to: longestEdge)
            guard let bytes = size.renderStorageBytes else { throw PhotoCheckError("摄影分辨率无效。") }
            // Ask the renderer's allocator before committing the explicit preview request to Swift buffers.
            if previewSize != nil, size != nativeSize {
                guard let allocation = malloc(bytes) else { throw PhotoCheckError("无法分配此分辨率的摄影画面，请调小预览尺寸。") }
                free(allocation)
            }
            let depthScale = photoDepth?.scale
            let (width, height) = (size.width, size.height)
            if captureLayers {
                // An object PNG has no PSD canvas limit. Its PSD writer checks the exported crop.
                if objectSubjects == nil { try PhotoPSD.checkCanvas(width: width, height: height) }
                guard incompleteModels.isEmpty else {
                    throw PhotoCheckError("以下物体的摄影网格不完整：" + incompleteModels.joined(separator: "、"))
                }
            }
            let intrinsics = projectionIntrinsics(for: size)
            let cameraGeometry = try PhotoCameraGeometry(camera: camera, intrinsics: intrinsics, width: width, height: height)
            let focalPixels = useProjectionScale ? cameraGeometry.focal.x : nil
            let developsLens = lens.isEnabled && editingQuality != .fast
            let hasCommonLensDepth = photo.depth?.accuracy != .relative || depthScale != nil
            let worker = Task.detached(priority: .userInitiated) { [self] () async throws -> Frame in
                let started = ContinuousClock.now
                let renderObjects = try posedPhotoObjects()
                let layerCapture = captureLayers ? PhotoLayerCapture(subjects: objectSubjects ?? layerSubjects) : nil
                let depthEdges: PhotoOcclusionSampling.EdgeFlags? = if let previewInputs, let depth = photo.depth, depthScale != nil,
                    PhotoOcclusionSampling.supports(map: depth, width: width, height: height) {
                    previewInputs.cache.occlusionEdges(for: depth, revision: previewInputs.depthRevision)
                } else {
                    nil
                }
                // Small previews share the same plate during editing and after release.
                // Large previews and final exports stay outside this cache.
                let background: LinearPhotoImage? = if size == size.limited(to: PhotoPreviewQuality.fast.editingLongestEdge) {
                    try previewInputs?.cache.raster(for: photo.color, width: width, height: height)
                } else {
                    nil
                }
                var image: LinearPhotoImage
                var depth: PhotoFrameDepth?
                let evidence: PhotoTransmissionEvidence?
                // A lens over unaligned relative depth focuses on the nearest virtual surface of each pixel.
                let lensNeedsVirtualDepth = developsLens && !hasCommonLensDepth
                var lensVirtualDepth: [Float]?
                /// That depth from the GPU raster of these objects when it can draw them, otherwise from the CPU's.
                func nearestVirtualDepth() async throws -> [Float] {
                    if let gpu = PhotoGPUPreview.route(objects: renderObjects) {
                        do {
                            return try await gpu.nearestVirtualDepth(objects: renderObjects, frame: cameraGeometry, photo: photo,
                                                                     plate: background)
                        } catch {
                            if error is CancellationError || Task.isCancelled { throw error }
                            PhotoGPU.log("lens depth GPU failed, using the CPU: \(error)")
                        }
                    }
                    return try projectPhotoObjects(renderObjects, camera: camera, intrinsics: intrinsics, width: width,
                                                   height: height, lighting: lighting).nearestVirtualDepth
                }
                let occlusion = occlusionRefinement(editingQuality: editingQuality, depthScale: depthScale)
                switch mode {
                case .preview:
                    let recordsDepth = recordsPreviewDepth || (developsLens && hasCommonLensDepth)
                    // BX-41: raster, shadows, composite and matte on the GPU (BB-D26), with PSD layers (BB-D29).
                    if let gpu = PhotoGPUPreview.route(objects: renderObjects) {
                        do {
                            var request = PhotoGPUPreview.Request(
                                objects: renderObjects, frame: cameraGeometry, lighting: lighting,
                                shadows: lighting != nil && editingQuality != .fast, sceneCache: previewInputs?.cache.rayScene,
                                photo: photo, depthScale: depthScale, preparedPlate: background, occlusion: occlusion,
                                recordsDepth: recordsDepth || layerCapture != nil)
                            request.recordsVirtualDepth = lensNeedsVirtualDepth
                            if let layerCapture {
                                (image, depth, lensVirtualDepth) = try await gpu.render(request, capture: layerCapture,
                                                                                        sourceObjects: renderObjects, lighting: lighting)
                            } else {
                                (image, depth, lensVirtualDepth) = try await gpu.render(request)
                            }
                            evidence = nil
                            break
                        } catch {
                            // As for photoreal frames, a GPU failure other than cancellation renders this frame on the CPU.
                            if error is CancellationError || Task.isCancelled { throw error }
                            PhotoGPU.log("preview GPU failed, this frame uses the CPU: \(error)")
                        }
                    }
                    let cpuStarted = ContinuousClock.now
                    var surface: ProjectedSurface
                    if let dragProjection, layerCapture == nil {
                        surface = try dragProjection.project(renderObjects, camera: camera, intrinsics: intrinsics,
                                                             width: width, height: height, lighting: lighting)
                    } else {
                        surface = try projectPhotoObjects(renderObjects, camera: camera, intrinsics: intrinsics,
                                                          width: width, height: height, lighting: lighting,
                                                          ownersByID: layerCapture?.indices)
                    }
                    try Task.checkCancellation()
                    // The fluid tier keeps clear composition without traced shadows. Saved output uses the standard tier.
                    if let lighting, editingQuality != .fast {
                        surface = try previewShadowedSurface(surface, objects: renderObjects, camera: camera,
                                                             intrinsics: intrinsics, width: width, height: height,
                                                             lighting: lighting, sceneCache: previewInputs?.cache.rayScene)
                        try Task.checkCancellation()
                    }
                    let plate = occlusion.isActive ? try background ?? LinearPhotoImage(photo.color, width: width, height: height)
                        : background
                    // With the colour edge refinement the matte places the occlusion edge (BB-D26).
                    let refinesEdges = occlusion.edgeGuide(photo: photo, depthScale: depthScale, width: width, height: height) != nil
                    (image, depth) = try compositePreview(photo, surface: surface, depthScale: depthScale,
                                                          background: plate, depthEdges: depthEdges, layerCapture: layerCapture,
                                                          recordsVisibleDepth: recordsDepth, guidesEdges: !refinesEdges)
                    let cpuComposited = ContinuousClock.now
                    if occlusion.isActive, let plate {
                        try Task.checkCancellation()
                        let objectDepth = try photoOcclusionObjectDepths(renderObjects, masks: occlusion.paintedMasks,
                                                                         camera: camera, intrinsics: intrinsics,
                                                                         width: width, height: height)
                        let photograph = PhotoOcclusionRefinement.Photograph(width: width, height: height, photo: photo,
                                                                             depthScale: depthScale, plate: plate)
                        if let matte = occlusion.matte(photograph: photograph, virtualDepth: surface.nearestVirtualDepth,
                                                       objectDepth: objectDepth) {
                            var layers = layerCapture?.result.withLock { $0?.pixels }
                            let indices = layerCapture?.indices
                            let projected = surface
                            var visibleDepth = depth?.metres ?? []
                            matte.apply(to: &image, plate: plate, layers: &layers, depth: &visibleDepth,
                                        photograph: photograph) { pixel in
                                projected.unoccludedPreview(pixel, plate: plate, indices: indices)
                            }
                            depth?.metres = visibleDepth
                            if let layers {
                                layerCapture?.result.withLock {
                                    $0?.pixels = layers
                                    if let depth { $0?.depth = depth }
                                }
                            }
                        }
                    }
                    if lensNeedsVirtualDepth { lensVirtualDepth = surface.nearestVirtualDepth }
                    if PhotoGPU.logsTimings {
                        func ms(_ duration: Duration) -> String { String(format: "%.1f", duration / .milliseconds(1)) }
                        PhotoGPU.log("CPU preview \(width)x\(height): raster+composite \(ms(cpuComposited - cpuStarted)) ms, " +
                                     "matte \(ms(ContinuousClock.now - cpuComposited)) ms")
                    }
                    evidence = nil
                case .photorealistic(let membranes):
                    (image, evidence, depth) = try await renderPhotoTransmission(
                        renderObjects, membranes: membranes, camera: camera, photo: photo, depthScale: depthScale,
                        width: width, height: height, captureEvidence: captureEvidence, lighting: lighting,
                        receiver: receiver, membraneShadows: membraneShadows, keyLightArea: keyLightArea, captureDepth: true,
                        intrinsics: intrinsics, editingQuality: editingQuality, sceneCache: previewInputs?.cache.rayScene,
                        depthEdges: depthEdges, layerCapture: layerCapture, preparedBackground: background,
                        occlusionMatte: occlusion.isActive ? occlusion : nil
                    )
                }
                try Task.checkCancellation()
                let rendered = ContinuousClock.now
                let layerExport = layerCapture.flatMap { capture in
                    capture.result.withLock { $0 }.map {
                        PhotoLayerExport(subjects: capture.subjects, capture: $0, sharp: image, hasLens: developsLens)
                    }
                }
                // BX-41 stage 4 (BB-D28): a frame the pane shows keeps its pixels for the pane to present directly.
                // Its master and SDR image are made when something reads them, by the same conversions as before.
                let presents = requiresSDRPresentation
                let unlensed: CGImage? = developsLens || !presents ? try image.cgImage() : nil
                var linear = unlensed
                let converted = ContinuousClock.now
                var objectLens: PhotoObjectLens?
                if developsLens, let sharp = unlensed {
                    if case .preview = mode, let onPreviewLensInput {
                        // Show the actual occlusion composite while the lens is processing
                        // this same image. Failure to present the interim cannot fail a photo.
                        if let interim = try? PhotoFrameImage.display(image) {
                            try Task.checkCancellation()
                            await onPreviewLensInput(LensInput(display: interim, camera: cameraGeometry,
                                                               photoDepth: photoDepth))
                        }
                        try Task.checkCancellation()
                    }
                    // Use the same nearest visible samples as the composite and its depth export.
                    let lensDepth = hasCommonLensDepth ? depth : nil
                    var virtualDepth: [Float]?
                    if lensDepth == nil {
                        let started = ContinuousClock.now
                        if let lensVirtualDepth {
                            virtualDepth = lensVirtualDepth
                        } else {
                            virtualDepth = try await nearestVirtualDepth()
                        }
                        if PhotoGPU.logsTimings {
                            PhotoGPU.log(String(format: "lens virtual depth %dx%d: %.1f ms", width, height,
                                                (ContinuousClock.now - started) / .milliseconds(1)))
                        }
                    }
                    let relativeRange: ClosedRange<Double>? = if let previewInputs, let depth = photo.depth, depth.accuracy == .relative,
                                                                 lens.usesRelativePhotoFocus(hasAlignment: depthScale != nil) {
                        previewInputs.cache.relativeLensRange(for: depth, revision: previewInputs.depthRevision)
                    } else {
                        nil
                    }
                    if objectSubjects != nil {
                        objectLens = PhotoObjectLens(visibleDepth: lensDepth, virtualDepth: virtualDepth, photoDepth: photo.depth,
                                                     depthScale: depthScale, lens: lens, focalPixels: focalPixels,
                                                     relativeRange: relativeRange,
                                                     opticalCenter: cameraGeometry.center / cameraGeometry.dimensions)
                    }
                    linear = try CameraLensFrame.apply(to: sharp, visibleDepth: lensDepth, virtualDepth: virtualDepth,
                                                       photoDepth: photo.depth,
                                                       depthScale: depthScale, lens: lens, extendedOutput: true,
                                                       resolvedFocalPixels: focalPixels, simplifiedBokeh: editingQuality == .balanced,
                                                       preparedRelativeRange: relativeRange,
                                                       opticalCenter: cameraGeometry.center / cameraGeometry.dimensions)
                }
                let lensDone = ContinuousClock.now
                let display: PhotoFrameImage
                if presents {
                    // A lens that changed nothing returns the sharp image, whose pixels the renderer still holds.
                    if let linear, linear !== unlensed {
                        display = try PhotoFrameImage.display(linear)
                    } else {
                        display = try PhotoFrameImage.display(image)
                    }
                    // Saving an output-quality frame reads its master on the main actor; make it here, off it.
                    if editingQuality == .standard && size == nativeSize { _ = try display.master }
                    // With HDR off, the pane maps this headroom with the SDR curve; sample it here, off the main actor.
                    if !hdrEnabled, let device = PhotoFrameImage.device {
                        _ = PhotoSDRToneCurve.table(headroom: display.headroom, device: device)
                    }
                } else if let linear {
                    display = try PhotoFrameImage.master(linear)
                } else {
                    preconditionFailure("an export frame converts its image")
                }
                let deliveredDepth: PhotoFrameDepth? = if case .preview = mode, !recordsPreviewDepth { nil } else { depth }
                if PhotoGPU.logsTimings {
                    func ms(_ duration: Duration) -> String { String(format: "%.1f", duration / .milliseconds(1)) }
                    PhotoGPU.log("frame \(width)x\(height) \(editingQuality.rawValue) \(mode.label): render \(ms(rendered - started)) ms, " +
                                 "lens and output \(ms(ContinuousClock.now - rendered)) ms (image \(ms(converted - rendered)), " +
                                 "lens \(ms(lensDone - converted)), \(presents ? "display" : "HDR") \(ms(ContinuousClock.now - lensDone)), " +
                                 "headroom \(String(format: "%.3f", display.headroom)))")
                }
                return Frame(display: display, depth: deliveredDepth, captureMetadata: photo.captureMetadata,
                             hdrEnabled: hdrEnabled, sourceURL: sourceURL, sourceResource: sourceResource, mode: mode,
                             incompleteModels: incompleteModels, transmission: evidence, photoDepth: photoDepth,
                             cameraGeometry: cameraGeometry, layerExport: layerExport, objectLens: objectLens)
            }
            return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        }
    }

    struct Reference {
        let point: SIMD2<Float>
        let depth: Float
    }

    struct LoadedPhoto {
        let photo: FixedCameraPhoto
        let sourceURL: URL?
        let lighting: PhotoLighting?
        let resource: SceneDocument.Resource?
    }

    enum DocumentRestore {
        case none
        case available(SceneDocument.Photography, LoadedPhoto, Reference?, PhotoShadowReceiver?, ScreenDepth?)
        case unavailable(SceneDocument.Photography, reason: String?)
    }

    private(set) var photo: FixedCameraPhoto?
    private(set) var filename = ""
    private(set) var camera = WorkspaceCamera()
    private(set) var reference: Reference?
    private(set) var registeredScale: Float?
    private(set) var photoSourceRevision = UUID()
    private(set) var depthEditRevision = UUID()
    @ObservationIgnored private var depthEditing = PhotoDepthEditing()
    @ObservationIgnored private var depthTransitionGuide: (source: CGImage, raster: LinearPhotoImage)?
    @ObservationIgnored private var savedDepthEdits: (revision: UUID, edits: PhotoDepthEdits?)?
    var depthTools = PhotoDepthToolSession()
    var activeStrokeChangesDepth: Bool { depthEditing.strokeChangesDepth }
    /// BX-39: the photo's occlusion blur strength and per-object painted masks. Saved with the photo record.
    private(set) var occlusionSettings = PhotoOcclusionSettings()
    @ObservationIgnored private var occlusionStroke: (objectID: UUID, startsNewPath: Bool)?

    var showsObjectEditor = false

    private(set) var unavailableDocumentPhotography: SceneDocument.Photography?
    private(set) var unavailablePhotoReason: String?
    private var photoResource: SceneDocument.Resource?
    private var sourceURL: URL?
    // Scene-only lighting is opt-in. Keep its settings when switching to a photo background.
    private static let studioLight = PhotoLighting(source: [0.32, 0.26], keyColor: .one, fillColor: .one,
                                                  fillFraction: 0.25)
    private var savedStudioLight: SceneDocument.Photography.Lighting?
    private var initialPhotoLighting: PhotoLighting? = PhotoBackground.studioLight
    private(set) var photoLighting: PhotoLighting? = PhotoBackground.studioLight
    private(set) var usesPhotoLighting = false
    private(set) var keyLightArea = PhotoKeyLightArea()
    private(set) var usesMembraneShadows = false
    private(set) var shadowReceiver: PhotoShadowReceiver?
    private(set) var revision = UUID()
    private(set) var photoMaterials: [UUID: PhotoObjectMaterial] = [:]
    private(set) var isHDREnabled = true
    private(set) var isPhotorealistic = false
    private(set) var lensSettings = CameraLensSettings()
    private var importedCameraAdjustment: PhotoCameraAdjustment?
    private var manualPhotoFraming = false
    private var studioFramingIsIndependent = false
    private var savedStudioFocalLengthMM: Double?
    private var usesRecordedLensScale = false
    private var matchingRenderedProjection = false
    @ObservationIgnored private var pendingImport: UUID?

    var editingPreviewQuality: PhotoPreviewQuality = .standard {
        didSet {
            if editingPreviewQuality != oldValue { refresh() }
        }
    }
    private(set) var editingPreviewSize: PhotoPreviewSize?
    /// The measured photography area at the studio's aspect ratio. Session only, not saved in the project.
    private(set) var studioWindowSize: PhotoPreviewSize?
    var showsPreview = false

    static let studioCanvas = studioPhoto.map { PhotoPreviewSize($0.color) } ?? PhotoPreviewSize(width: 960, height: 640)

    /// Without a photographed raster, the studio saves and exports at the manual size,
    /// otherwise at the current preview area. Preview quality tiers do not change it.
    var studioOutputSize: PhotoPreviewSize? {
        isStudio ? editingPreviewSize ?? studioWindowSize : nil
    }

    func setStudioWindowSize(_ size: PhotoPreviewSize?) {
        guard let size = size.map(limitedEditingSize), size.renderStorageBytes != nil, studioWindowSize != size else { return }
        studioWindowSize = size
    }

    /// The largest manual preview, or studio frame, at the current background's aspect ratio.
    var editingPreviewLimit: PhotoPreviewSize? {
        if let photo {
            // Save always renders the photographed pixels. A preview may supersample them up to twice.
            let native = PhotoPreviewSize(photo.color)
            let edge = max(native.longestEdge, min(2 * native.longestEdge, native.memoryLimitedLongestEdge))
            return native.scaled(toLongestEdge: edge)
        }
        guard isStudio else { return nil }
        let canvas = Self.studioCanvas
        return canvas.scaled(toLongestEdge: min(PhotoPreviewSize.studioLongestEdgeLimit, canvas.memoryLimitedLongestEdge))
    }

    /// Applied when typed, restored from a project or replayed from history.
    func limitedEditingSize(_ size: PhotoPreviewSize) -> PhotoPreviewSize {
        size.limited(to: editingPreviewLimit?.longestEdge ?? size.memoryLimitedLongestEdge)
    }

    var renderMode: RenderMode { isPhotorealistic ? .photorealistic(membranes: photoMaterials) : .preview }
    var previewPhoto: FixedCameraPhoto? { photo ?? (showsPreview ? Self.studioPhoto : nil) }

    var isStudio: Bool { photo == nil && unavailableDocumentPhotography == nil }

    var needsDepthScale: Bool { photo?.depth?.accuracy == .relative }

    var depthScale: Float? {
        if photo?.depth?.accuracy == .absolute { return 1 }
        return registeredScale ?? (photo?.relativeDepthIsInSceneMetres == true ? 1 : nil)
    }

    var compositingDepth: PhotoDepthSnapshot? {
        _ = depthEditRevision
        guard let map = depthEditing.edited ?? photo?.depth else { return nil }
        return PhotoDepthSnapshot(map: map, scale: depthScale)
    }

    var canUndoDepthStroke: Bool {
        _ = depthEditRevision
        return depthEditing.canUndo
    }

    /// The oldest depth edits no longer have their own 撤销一笔 step.
    var mergedEarlierDepthStrokes: Bool {
        _ = depthEditRevision
        return depthEditing.mergedEarlierEdits
    }

    func sampleEditedDepth(at point: SIMD2<Float>) -> Float? {
        compositingDepth?.map.value(at: point)
    }

    @discardableResult
    func beginDepthStroke(_ brush: PhotoDepthBrush, at point: SIMD2<Float>,
                          selection: PhotoDepthSelection? = nil, edge: PhotoDepthBrushEdge = .init(),
                          offsetAnchor: SIMD2<Float>? = nil) -> Bool {
        guard let source = photo?.depth,
              depthEditing.begin(brush, at: point, source: source, selection: selection, edge: edge,
                                 offsetAnchor: offsetAnchor) else { return false }
        updateDepthEdits()
        return true
    }

    func moveDepthStroke(to point: SIMD2<Float>) {
        guard let source = photo?.depth, depthEditing.move(to: point, source: source) else { return }
        updateDepthEdits()
    }

    func breakDepthStrokePath() { depthEditing.breakStrokePath() }

    func finishDepthStroke() { depthEditing.finish() }

    func cancelDepthStroke(in scene: SceneState, photoID: UUID, historyToken: UUID?) {
        guard scene.sceneHistory?.owns(historyToken) ?? true else { return }
        if photoSourceRevision == photoID, depthEditing.cancel() { updateDepthEdits() }
        scene.sceneHistory?.end(historyToken, changed: false)
    }

    func fillDepth(_ value: Float, in selection: PhotoDepthSelection) -> Bool {
        guard let source = photo?.depth, depthEditing.fill(value, in: selection, source: source) else { return false }
        updateDepthEdits()
        return true
    }

    func restoreOriginalDepth(in selection: PhotoDepthSelection) -> Bool {
        guard let source = photo?.depth,
              depthEditing.restoreOriginal(in: selection, source: source) else { return false }
        updateDepthEdits()
        return true
    }

    @discardableResult
    func fillDepthGradient(_ gradient: PhotoDepthGradient, selection: PhotoDepthSelection, feather: Float = 0) -> Bool {
        guard let source = photo?.depth,
              depthEditing.fillGradient(gradient, selection: selection, feather: feather, source: source) else { return false }
        updateDepthEdits()
        return true
    }

    @discardableResult
    func softenDepthTransition(in selection: PhotoDepthSelection, width: Float) -> Bool {
        guard let photo, let source = photo.depth else { return false }
        let size = PhotoPreviewSize(width: source.width, height: source.height)
        let color: LinearPhotoImage
        if let guide = depthTransitionGuide, guide.source === photo.color,
           guide.raster.width == size.width, guide.raster.height == size.height {
            color = guide.raster
        } else {
            guard let raster = try? LinearPhotoImage(photo.color, width: size.width, height: size.height) else { return false }
            color = raster
            // Retain one small registered guide, like the editing preview plate.
            if size == size.limited(to: PhotoPreviewQuality.fast.editingLongestEdge) {
                depthTransitionGuide = (photo.color, raster)
            }
        }
        guard depthEditing.softenTransition(in: selection, width: width, source: source, color: color) else { return false }
        updateDepthEdits()
        return true
    }

    func undoDepthStroke() {
        if depthEditing.undo() { updateDepthEdits() }
    }

    private func updateDepthEdits() {
        depthEditRevision = UUID()
        refresh()
    }

    // MARK: BX-39 occlusion blur and painted masks

    func occlusionMask(for objectID: UUID) -> PhotoOcclusionMask? { occlusionSettings.masks[objectID] }

    func setOcclusionBlurStrength(_ value: Float) {
        let range = PhotoOcclusionSettings.strengthRange
        let strength = min(range.upperBound, max(range.lowerBound, value))
        guard photo != nil, strength.isFinite, strength != occlusionSettings.blurStrength else { return }
        occlusionSettings.blurStrength = strength
        refresh()
    }

    func setOcclusionFeather(_ fraction: Float, for objectID: UUID) {
        guard photo != nil, fraction.isFinite else { return }
        var mask = occlusionSettings.masks[objectID] ?? PhotoOcclusionMask(objectID: objectID)
        let previous = mask.featherFraction
        mask.featherFraction = fraction
        guard mask.featherFraction != previous else { return }
        storeOcclusionMask(mask)
    }

    @discardableResult
    func clearOcclusionMask(for objectID: UUID) -> Bool {
        guard occlusionSettings.masks[objectID]?.strokes.isEmpty == false else { return false }
        var mask = occlusionSettings.masks[objectID]!
        mask.strokes = []
        storeOcclusionMask(mask)
        return true
    }

    @discardableResult
    func beginOcclusionStroke(on objectID: UUID, mode: PhotoOcclusionMask.Mode, diameter: Float, hardness: Float,
                              opacity: Float, at point: SIMD2<Float>) -> Bool {
        occlusionStroke = nil
        let stroke = PhotoOcclusionMask.Stroke(mode: mode, diameter: diameter, hardness: hardness, opacity: opacity,
                                               points: [point])
        guard photo != nil, PhotoDepthEditing.contains(point), stroke.isValid else { return false }
        var mask = occlusionSettings.masks[objectID] ?? PhotoOcclusionMask(objectID: objectID)
        mask.strokes.append(stroke)
        occlusionStroke = (objectID, false)
        storeOcclusionMask(mask)
        return true
    }

    func moveOcclusionStroke(to point: SIMD2<Float>) {
        guard let active = occlusionStroke, let photo, PhotoDepthEditing.contains(point),
              var mask = occlusionSettings.masks[active.objectID], var stroke = mask.strokes.last else { return }
        if active.startsNewPath {
            // Leaving the photo ends the drawn path. The stroke goes on where the pointer returns.
            stroke.points = [point]
            mask.strokes.append(stroke)
            occlusionStroke = (active.objectID, false)
        } else {
            // Points closer than a twentieth of the brush diameter add nothing visible.
            let size = SIMD2(Float(photo.color.width), Float(photo.color.height))
            let short = min(size.x, size.y)
            guard let last = stroke.points.last,
                  simd_distance(last * size, point * size) >= max(0.5, 0.05 * stroke.diameter * short) else { return }
            stroke.points.append(point)
            mask.strokes[mask.strokes.count - 1] = stroke
        }
        storeOcclusionMask(mask)
    }

    func breakOcclusionStrokePath() {
        if let active = occlusionStroke { occlusionStroke = (active.objectID, true) }
    }

    func finishOcclusionStroke() { occlusionStroke = nil }

    /// Removes the paths the active stroke added.
    func cancelOcclusionStroke(strokeCount: Int) {
        guard let active = occlusionStroke, var mask = occlusionSettings.masks[active.objectID] else { return }
        occlusionStroke = nil
        mask.strokes.removeLast(max(0, min(mask.strokes.count, mask.strokes.count - strokeCount)))
        storeOcclusionMask(mask)
    }

    private func storeOcclusionMask(_ mask: PhotoOcclusionMask) {
        occlusionSettings.masks[mask.objectID] = mask.isEmpty ? nil : mask
        refresh()
    }

    var alignedReferenceMetres: Double? {
        guard let reference, let registeredScale else { return nil }
        return Double(reference.depth) * Double(registeredScale)
    }

    var modeLabel: String {
        if photo == nil { return "摄影棚" }
        if photo?.depth != nil {
            if needsDepthScale {
                if registeredScale != nil { return "已按参考点对齐相对深度" }
                if photo?.relativeDepthIsInSceneMetres == true { return "沿用成品的深度对齐" }
                return "相对深度待对齐"
            }
            return "使用照片深度"
        }
        if photo?.auxiliaryCropUnregistered == true { return "裁切深度未配准" }
        return photo?.auxiliaryUnavailable == true ? "辅助图无法使用，按平面显示" : "平面背景"
    }

    func presentVRM(camera: WorkspaceCamera) {
        presentScene(camera: showsPreview ? self.camera : camera)
    }

    func presentScene(camera: WorkspaceCamera) {
        if isStudio {
            let focal = self.camera.equivalentFocalLengthMM
            self.camera = Self.projectionCamera(camera)
            if studioFramingIsIndependent { self.camera.equivalentFocalLengthMM = focal }
        }
        showsPreview = true
        PhotoGPUPreview.prewarm()
        refresh()
    }

    func load(from url: URL, camera: WorkspaceCamera, applyCameraExif: Bool = true,
              beforeCameraAdjustment: (() -> Void)? = nil) async throws {
        let request = UUID()
        pendingImport = request
        defer { if pendingImport == request { pendingImport = nil } }
        let loaded = try await Self.readPhoto(from: url)
        try Task.checkCancellation()
        guard pendingImport == request else { throw CancellationError() }
        if installImportedPhoto(loaded, camera: camera), applyCameraExif {
            applyImportedCameraAdjustment(beforeApplying: beforeCameraAdjustment)
        }
    }

    static func prepareImport(from url: URL) async throws -> LoadedPhoto {
        try await readPhoto(from: url)
    }

    func installImportedPhoto(_ loaded: LoadedPhoto, camera: WorkspaceCamera) -> Bool {
        pendingImport = nil
        if let current = sourceURL, let incoming = loaded.sourceURL,
           current.standardizedFileURL.resolvingSymlinksInPath() == incoming.standardizedFileURL.resolvingSymlinksInPath(),
           let fingerprint = photoResource?.sha256?.lowercased(), fingerprint == loaded.resource?.sha256?.lowercased() {
            if !showsPreview { presentScene(camera: camera) }
            return false
        }
        if isStudio {
            savedStudioLight = documentLighting()
            savedStudioFocalLengthMM = studioFramingIsIndependent ? self.camera.equivalentFocalLengthMM : nil
            usesPhotoLighting = false
        }
        install(loaded, camera: camera)
        usesRecordedLensScale = registeredCameraIntrinsics != nil
        showsPreview = true
        refresh()
        return true
    }

    func remove() {
        pendingImport = nil
        let returnsToStudio = !isStudio
        if isStudio { savedStudioLight = documentLighting() }
        install(nil, camera: camera)
        if returnsToStudio && studioFramingIsIndependent { camera.equivalentFocalLengthMM = savedStudioFocalLengthMM }
        savedStudioFocalLengthMM = nil
        restoreStudioLighting()
        showsPreview = false
        refresh()
    }

    func makeDocumentPhotography() throws -> SceneDocument.Photography? {
        if let unavailableDocumentPhotography { return unavailableDocumentPhotography }
        guard let photo else { return nil }
        guard let photoResource else {
            throw PhotoCheckError("无法保存「\(filename)」的原文件引用，请重新导入照片背景。")
        }
        let lighting = documentLighting()
        let receiver = shadowReceiver.map {
            SceneDocument.Photography.Receiver(lower: $0.lower, upper: $0.upper, height: $0.height)
        }
        let depthEdits: PhotoDepthEdits?
        if let savedDepthEdits, savedDepthEdits.revision == depthEditRevision {
            depthEdits = savedDepthEdits.edits
        } else {
            depthEdits = photo.depth.flatMap { source in
                depthEditing.edited.flatMap { PhotoDepthEdits(source: source, edited: $0) }
            }
            savedDepthEdits = (depthEditRevision, depthEdits)
        }
        let occlusionMasks = occlusionSettings.masks.values.filter { !$0.isEmpty }
            .sorted { $0.objectID.uuidString < $1.objectID.uuidString }
        let referenceDepth: Float? = reference.flatMap { sample in
            Self.originalReference(in: photo, at: sample.point)?.depth == sample.depth ? nil : sample.depth
        }
        if photoResource.sha256 == nil && (depthEdits != nil || referenceDepth != nil) {
            throw PhotoCheckError("无法核对「\(filename)」的原文件内容。请重新导入原照片，再保存深度修正或对齐设置。")
        }
        if photoResource.sha256 == nil && (lighting != nil || receiver != nil) {
            throw PhotoCheckError("无法核对「\(filename)」的原文件内容。请重新导入原照片，再保存估光和接收面。")
        }
        return SceneDocument.Photography(resource: photoResource, camera: SceneDocument.Camera(camera),
                                         referencePoint: reference?.point, registeredScale: registeredScale,
                                         showsPreview: showsPreview, isPhotorealistic: isPhotorealistic,
                                         lighting: lighting, receiver: receiver, depthEdits: depthEdits,
                                         referenceDepth: referenceDepth,
                                         matchingRenderedProjection: matchingRenderedProjection ? true : nil,
                                         occlusionMasks: occlusionMasks.isEmpty ? nil : occlusionMasks,
                                         occlusionBlur: occlusionSettings.blurStrength == 1 ? nil : occlusionSettings.blurStrength)
    }

    private func documentLighting() -> SceneDocument.Photography.Lighting? {
        let area = keyLightArea == PhotoKeyLightArea() ? nil : keyLightArea
        return photoLighting.flatMap { settings in
            guard usesPhotoLighting || settings != initialPhotoLighting || area != nil else { return nil }
            return SceneDocument.Photography.Lighting(enabled: usesPhotoLighting, source: settings.source,
                keyColor: settings.keyColor, fillColor: settings.fillColor, fillFraction: settings.fillFraction,
                keyLightArea: area, groundDirection: settings.groundDirection,
                keyExposure: settings.keyExposure == 1 ? nil : settings.keyExposure,
                fillGain: settings.fillGain == 1 ? nil : settings.fillGain,
                keyEnabled: settings.keyEnabled ? nil : false, fillEnabled: settings.fillEnabled ? nil : false,
                lights: settings.lights.isEmpty ? nil : settings.lights)
        }
    }

    private func applyLighting(_ lighting: SceneDocument.Photography.Lighting) {
        photoLighting = PhotoLighting(source: lighting.source, keyColor: lighting.keyColor,
                                      fillColor: lighting.fillColor, fillFraction: lighting.fillFraction,
                                      groundDirection: lighting.groundDirection, keyExposure: lighting.keyExposure ?? 1,
                                      fillGain: lighting.fillGain ?? 1, keyEnabled: lighting.keyEnabled ?? true,
                                      fillEnabled: lighting.fillEnabled ?? true, lights: lighting.lights ?? [])
        keyLightArea = lighting.keyLightArea ?? PhotoKeyLightArea()
        usesPhotoLighting = lighting.enabled
    }

    private func restoreStudioLighting() {
        initialPhotoLighting = Self.studioLight
        photoLighting = Self.studioLight
        if let savedStudioLight { applyLighting(savedStudioLight) }
    }

    struct HistoryState {
        fileprivate let sourceID: UUID
        fileprivate let restore: DocumentRestore
        fileprivate let editing: PhotoDepthEditing
        fileprivate let editingID: UUID
        fileprivate let tools: PhotoDepthToolSession
        fileprivate let cameraAdjustment: PhotoCameraAdjustment?
        fileprivate let matchesRenderedProjection: Bool

        var depthDisplayMode: PhotoDepthToolSession.DisplayMode { tools.displayMode }

        func hasSameEditingState(as other: Self) -> Bool {
            var tools = self.tools
            tools.displayMode = other.depthDisplayMode
            return sourceID == other.sourceID && tools == other.tools && cameraAdjustment == other.cameraAdjustment &&
                matchesRenderedProjection == other.matchesRenderedProjection && editing.hasSameStrokeHistory(as: other.editing)
        }
    }

    func historyState(for record: SceneDocument.Photography?) -> HistoryState {
        let restore: DocumentRestore
        if let record, let photo {
            let loaded = LoadedPhoto(photo: photo, sourceURL: sourceURL, lighting: initialPhotoLighting,
                                     resource: photoResource)
            restore = .available(record, loaded, reference, shadowReceiver, nil)
        } else if let record {
            restore = .unavailable(record, reason: unavailablePhotoReason)
        } else {
            restore = .none
        }
        return HistoryState(sourceID: photoSourceRevision, restore: restore, editing: depthEditing,
                            editingID: depthEditRevision, tools: depthTools, cameraAdjustment: importedCameraAdjustment,
                            matchesRenderedProjection: matchingRenderedProjection)
    }

    func restoreHistory(_ state: HistoryState, document: SceneDocument) {
        let displayMode = photoSourceRevision == state.sourceID ? depthTools.displayMode : state.depthDisplayMode
        applyDocumentPhotography(state.restore, workspaceCamera: document.camera.value,
                                 configuration: document.checkpoint?.photoConfiguration)
        // The decoded source and edited samples retain their copy-on-write arrays.
        // Restoring the source identity keeps an open depth editor on the same photo.
        importedCameraAdjustment = state.cameraAdjustment
        matchingRenderedProjection = state.matchesRenderedProjection
        var tools = state.tools
        tools.displayMode = displayMode == .occlusion && depthScale == nil ? .overlay : displayMode
        depthTools = tools
        depthEditing = state.editing
        photoSourceRevision = state.sourceID
        depthEditRevision = state.editingID
        savedDepthEdits = (state.editingID, document.photography?.depthEdits)
    }

    static func prepareDocumentPhotography(_ saved: SceneDocument.Photography?,
                                           embeddedOriginal: ProjectAttachmentArchive.Photo? = nil) async throws -> DocumentRestore {
        guard let saved else { return .none }
        if let embeddedOriginal, let fingerprint = saved.resource.sha256 {
            do {
                let loaded = try await readEmbeddedPhoto(embeddedOriginal, resource: saved.resource, fingerprint: fingerprint)
                return try restoreDocumentPhotography(saved, loaded: loaded)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A damaged attachment can still be recovered from the verified original reference.
            }
        }
        do {
            if saved.resource.sha256 == nil && (saved.lighting != nil || saved.receiver != nil ||
                                                saved.depthEdits != nil || saved.referenceDepth != nil) {
                return .unavailable(saved, reason: "旧项目未记录照片内容指纹，无法安全恢复已有的深度或光照校准。")
            }
            let loaded = try await readPhoto(from: saved.resource.resolve(), savedResource: saved.resource)
            return try restoreDocumentPhotography(saved, loaded: loaded)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .unavailable(saved, reason: error.localizedDescription)
        }
    }

    static func prepareRelinkedPhotography(_ saved: SceneDocument.Photography, to url: URL) async throws -> DocumentRestore {
        guard let digest = saved.resource.sha256 else { throw SceneDocument.DocumentError.identityUnverified }
        let resource = try SceneDocument.Resource.capture(url, sha256: digest)
        let loaded = try await readPhoto(from: url, savedResource: resource)
        return try restoreDocumentPhotography(saved, loaded: loaded)
    }

    private static func restoreDocumentPhotography(_ saved: SceneDocument.Photography,
                                                    loaded: LoadedPhoto) throws -> DocumentRestore {
        let reference: Reference?
        if let point = saved.referencePoint, let value = saved.referenceDepth {
            guard loaded.photo.depth?.accuracy == .relative else { throw SceneDocument.DocumentError.invalidContents }
            reference = Reference(point: point, depth: value)
        } else {
            reference = saved.referencePoint.flatMap { originalReference(in: loaded.photo, at: $0) }
        }
        if saved.referencePoint != nil && reference == nil { throw SceneDocument.DocumentError.invalidContents }
        var editedDepth: ScreenDepth?
        if let edits = saved.depthEdits {
            guard let depth = loaded.photo.depth, let edited = edits.applying(to: depth) else { throw SceneDocument.DocumentError.invalidContents }
            editedDepth = edited
        }
        var receiver: PhotoShadowReceiver?
        if let region = saved.receiver {
            // Reframing can move a saved selection across the horizon. The renderer tests each ray.
            guard let registered = PhotoShadowReceiver(first: region.lower, second: region.upper, height: region.height) else {
                throw SceneDocument.DocumentError.invalidContents
            }
            receiver = registered
        }
        return .available(saved, loaded, reference, receiver, editedDepth)
    }

    func applyRelinkedPhotography(_ restored: DocumentRestore, replacing saved: SceneDocument.Photography,
                                  workspaceCamera: WorkspaceCamera) {
        guard unavailableDocumentPhotography == saved, case .available = restored else { return }
        let configuration = makeDocumentConfiguration()
        applyDocumentPhotography(restored, workspaceCamera: workspaceCamera, configuration: configuration)
    }

    func makeDocumentConfiguration() -> SceneDocument.PhotoConfiguration {
        var materials: [SceneDocument.PhotoConfiguration.Material] = []
        var balloonMaterials: [SceneDocument.PhotoConfiguration.Material] = []
        var customMaterials: [SceneDocument.PhotoConfiguration.CustomMaterial] = []
        for (id, material) in photoMaterials {
            switch material {
            case .preset(let preset):
                if preset.isBalloonAppearance { balloonMaterials.append(.init(objectID: id, value: preset)) }
                else { materials.append(.init(objectID: id, value: preset)) }
            case .custom(let parameters): customMaterials.append(.init(objectID: id, parameters: parameters))
            }
        }
        materials.sort { $0.objectID.uuidString < $1.objectID.uuidString }
        balloonMaterials.sort { $0.objectID.uuidString < $1.objectID.uuidString }
        customMaterials.sort { $0.objectID.uuidString < $1.objectID.uuidString }
        return SceneDocument.PhotoConfiguration(camera: SceneDocument.Camera(camera), showsPreview: showsPreview,
                                                isPhotorealistic: isPhotorealistic, materials: materials, hdrEnabled: isHDREnabled,
                                                membraneShadows: usesMembraneShadows ? true : nil,
                                                studioLighting: isStudio ? documentLighting() : savedStudioLight,
                                                lens: lensSettings == CameraLensSettings() ? nil : lensSettings,
                                                importedCameraAdjustment: (photoResource ?? unavailableDocumentPhotography?.resource)?.sha256 != nil ? importedCameraAdjustment : nil,
                                                usesRecordedLensScale: usesRecordedLensScale ? true : nil,
                                                manualPhotoFraming: manualPhotoFraming ? true : nil,
                                                editingPreviewQuality: editingPreviewQuality == .standard ? nil : editingPreviewQuality,
                                                editingPreviewSize: editingPreviewSize,
                                                studioFramingIsIndependent: studioFramingIsIndependent ? true : nil,
                                                savedStudioFocalLengthMM: savedStudioFocalLengthMM,
                                                showsObjectEditor: showsObjectEditor ? true : nil,
                                                customMaterials: customMaterials.isEmpty ? nil : customMaterials,
                                                balloonMaterials: balloonMaterials.isEmpty ? nil : balloonMaterials)
    }

    func setEditingPreviewSize(_ size: PhotoPreviewSize?) {
        let size = size.map(limitedEditingSize)
        guard editingPreviewSize != size, size == nil || size?.renderStorageBytes != nil else { return }
        editingPreviewSize = size
        refresh()
    }

    func setLensSettings(_ settings: CameraLensSettings) {
        guard settings.isValid, settings != lensSettings else { return }
        importedCameraAdjustment?.releaseManualEdits(from: lensSettings, to: settings)
        if importedCameraAdjustment?.hasChanges == false { importedCameraAdjustment = nil }
        lensSettings = settings
        refresh()
    }

    var registeredCameraIntrinsics: PhotoIntrinsics? {
        guard let photo else { return nil }
        return photo.depth?.intrinsics ?? (photo.depth != nil ? photo.renderedProjection : nil)
    }

    private static func photoIntrinsics(_ photo: FixedCameraPhoto, matchingRenderedProjection: Bool) -> PhotoIntrinsics? {
        photo.depth?.intrinsics ?? ((photo.depth != nil || matchingRenderedProjection) ? photo.renderedProjection : nil)
    }

    var effectivePhotoIntrinsics: PhotoIntrinsics? {
        photo.flatMap { Self.photoIntrinsics($0, matchingRenderedProjection: matchingRenderedProjection) }
    }

    func cameraAngleSourceLabel(for camera: WorkspaceCamera) -> String {
        if photo?.depth?.intrinsics != nil { return "照片深度标定" }
        if registeredCameraIntrinsics != nil { return "成品画面与深度的投影" }
        if matchingRenderedProjection { return "成品渲染视角" }
        if manualPhotoFraming { return camera.equivalentFocalLengthMM == nil ? "自动取景" : "手动设置" }
        if isStudio && studioFramingIsIndependent && camera.equivalentFocalLengthMM != nil { return "手动设置" }
        if importedCameraAdjustment?.framing != nil && importedCameraAdjustment?.undone == false { return "照片EXIF" }
        if isStudio && camera.equivalentFocalLengthMM == nil && lensSettings.isEnabled { return "景深镜头与传感器" }
        return isStudio ? "工作区相机" : "导入时的相机"
    }

    struct StudioCameraState: Equatable {
        let camera: WorkspaceCamera
        let independentFraming: Bool
    }

    var studioCameraForHistory: StudioCameraState? {
        isStudio ? .init(camera: camera, independentFraming: studioFramingIsIndependent) : nil
    }

    func restoreStudioCamera(_ studio: StudioCameraState) {
        guard let current = studioCameraForHistory, current != studio else { return }
        camera = studio.camera
        studioFramingIsIndependent = studio.independentFraming
        refresh()
    }

    @discardableResult
    func setEquivalentFocalLengthMM(_ value: Double?) -> Bool {
        guard registeredCameraIntrinsics == nil, value.map(WorkspaceCamera.isValidEquivalentFocalLength) != false else { return false }
        if isStudio {
            guard !studioFramingIsIndependent || camera.equivalentFocalLengthMM != value else { return true }
            camera.equivalentFocalLengthMM = value
            studioFramingIsIndependent = true
            refresh()
            return true
        }
        guard camera.equivalentFocalLengthMM != value || matchingRenderedProjection else { return true }
        camera.equivalentFocalLengthMM = value
        manualPhotoFraming = photo != nil
        matchingRenderedProjection = false
        importedCameraAdjustment?.adoptsRenderedProjection = false
        importedCameraAdjustment?.framing = nil
        if importedCameraAdjustment?.hasChanges == false { importedCameraAdjustment = nil }
        refresh()
        return true
    }

    var canUndoImportedCameraAdjustment: Bool { photo != nil && importedCameraAdjustment?.undone == false }
    var canRedoImportedCameraAdjustment: Bool { photo != nil && importedCameraAdjustment?.undone == true }

    /// A history recorder can checkpoint the installed photograph before this single camera operation.
    @discardableResult
    func applyImportedCameraAdjustment(beforeApplying: (() -> Void)? = nil) -> Bool {
        guard importedCameraAdjustment == nil, let photo,
              let change = PhotoCameraAdjustment(photo: photo, camera: camera, lens: lensSettings) else { return false }
        beforeApplying?()
        change.apply(to: &camera, lens: &lensSettings, undo: false)
        matchingRenderedProjection = change.adoptsRenderedProjection
        importedCameraAdjustment = change
        refresh()
        return true
    }

    @discardableResult
    func undoImportedCameraAdjustment() -> Bool { restoreImportedCameraAdjustment(undo: true) }

    @discardableResult
    func redoImportedCameraAdjustment() -> Bool { restoreImportedCameraAdjustment(undo: false) }

    private func restoreImportedCameraAdjustment(undo: Bool) -> Bool {
        guard photo != nil, var change = importedCameraAdjustment, change.undone != undo else { return false }
        change.apply(to: &camera, lens: &lensSettings, undo: undo)
        if change.adoptsRenderedProjection { matchingRenderedProjection = !undo }
        change.undone = undo
        importedCameraAdjustment = change
        refresh()
        return true
    }

    func applyDocumentPhotography(_ restored: DocumentRestore, workspaceCamera: WorkspaceCamera,
                                  configuration: SceneDocument.PhotoConfiguration? = nil) {
        pendingImport = nil
        isHDREnabled = configuration?.hdrEnabled ?? true
        lensSettings = configuration?.lens ?? CameraLensSettings()
        editingPreviewQuality = configuration?.editingPreviewQuality ?? .standard
        usesMembraneShadows = configuration?.membraneShadows ?? false
        usesPhotoLighting = false
        savedStudioLight = configuration?.studioLighting
        switch restored {
        case .none:
            install(nil, camera: workspaceCamera)
            restoreStudioLighting()
            showsPreview = false
            isPhotorealistic = false
        case .available(let saved, let loaded, let reference, let receiver, let editedDepth):
            install(loaded, camera: saved.camera.value)
            depthEditing = PhotoDepthEditing(edited: editedDepth)
            occlusionSettings = PhotoOcclusionSettings(blurStrength: saved.occlusionBlur ?? 1,
                masks: Dictionary((saved.occlusionMasks ?? []).map { ($0.objectID, $0) }, uniquingKeysWith: { first, _ in first }))
            matchingRenderedProjection = saved.resource.sha256 != nil && saved.matchingRenderedProjection == true &&
                loaded.photo.renderedProjection != nil
            self.reference = reference
            registeredScale = saved.registeredScale
            if let lighting = saved.lighting { applyLighting(lighting) }
            shadowReceiver = receiver
            showsPreview = saved.showsPreview
            isPhotorealistic = saved.isPhotorealistic
        case .unavailable(let saved, let reason):
            install(nil, camera: saved.camera.value)
            unavailableDocumentPhotography = saved
            unavailablePhotoReason = reason
            showsPreview = saved.showsPreview
            isPhotorealistic = saved.isPhotorealistic
        }
        if photo != nil || unavailableDocumentPhotography != nil {
            if case .available(let saved, _, _, _, _) = restored, saved.resource.sha256 != nil {
                importedCameraAdjustment = configuration?.importedCameraAdjustment
            } else if case .unavailable(let saved, _) = restored, saved.resource.sha256 != nil {
                importedCameraAdjustment = configuration?.importedCameraAdjustment
            }
            usesRecordedLensScale = configuration?.usesRecordedLensScale ?? false
            manualPhotoFraming = configuration?.manualPhotoFraming ?? false
        }
        var restoredMaterials = Dictionary(uniqueKeysWithValues: (configuration?.materials ?? []).map {
            ($0.objectID, PhotoObjectMaterial.preset($0.value))
        })
        for entry in configuration?.balloonMaterials ?? [] { restoredMaterials[entry.objectID] = .preset(entry.value) }
        for custom in configuration?.customMaterials ?? [] { restoredMaterials[custom.objectID] = .custom(custom.parameters) }
        photoMaterials = restoredMaterials
        studioFramingIsIndependent = configuration?.studioFramingIsIndependent == true
        savedStudioFocalLengthMM = !isStudio && studioFramingIsIndependent ? configuration?.savedStudioFocalLengthMM : nil
        showsObjectEditor = !isStudio && configuration?.showsObjectEditor == true
        if let configuration {
            if isStudio { camera = Self.projectionCamera(configuration.camera.value) }
            showsPreview = configuration.showsPreview
            isPhotorealistic = configuration.isPhotorealistic
            // An oversized saved size would stall every reopen. Restore it within this Mac's limit.
            if let size = configuration.editingPreviewSize.map(limitedEditingSize), size.renderStorageBytes != nil {
                editingPreviewSize = size
            }
        }
        if isPhotorealistic { PhotoGPU.prewarm() }
        if showsPreview { PhotoGPUPreview.prewarm() }
        refresh()
    }

    private func install(_ loaded: LoadedPhoto?, camera: WorkspaceCamera) {
        editingPreviewSize = nil
        showsObjectEditor = false
        depthTools = PhotoDepthToolSession()
        importedCameraAdjustment = nil
        manualPhotoFraming = false
        usesRecordedLensScale = false
        matchingRenderedProjection = false
        if depthTransitionGuide?.source !== loaded?.photo.color {
            depthTransitionGuide = nil
        }
        photo = loaded?.photo
        sourceURL = loaded?.sourceURL
        filename = loaded?.resource?.filename ?? loaded?.sourceURL?.lastPathComponent ?? ""
        self.camera = Self.projectionCamera(camera)
        photoResource = loaded?.resource
        unavailableDocumentPhotography = nil
        unavailablePhotoReason = nil
        reference = nil
        registeredScale = nil
        depthEditing = PhotoDepthEditing()
        depthEditRevision = UUID()
        occlusionSettings = PhotoOcclusionSettings()
        occlusionStroke = nil
        shadowReceiver = nil
        keyLightArea = PhotoKeyLightArea()
        initialPhotoLighting = loaded?.lighting
        photoLighting = loaded?.lighting
        usesPhotoLighting = usesPhotoLighting && photoLighting != nil
        photoSourceRevision = UUID()
        if loaded != nil { PhotoGPUPreview.prewarm() }
    }

    private static func readEmbeddedPhoto(_ original: ProjectAttachmentArchive.Photo, resource: SceneDocument.Resource,
                                          fingerprint: String) async throws -> LoadedPhoto {
        let worker = Task.detached(priority: .userInitiated) {
            try original.withOriginalFile(verifying: fingerprint) { url in
                let photo = try FixedCameraPhoto.load(from: url)
                try Task.checkCancellation()
                return (photo, PhotoLighting.estimate(from: photo.color))
            }
        }
        let (photo, lighting) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        return LoadedPhoto(photo: photo, sourceURL: nil, lighting: lighting, resource: resource)
    }

    private static func readPhoto(from url: URL, savedResource: SceneDocument.Resource? = nil) async throws -> LoadedPhoto {
        guard url.isFileURL else { throw SceneDocument.DocumentError.fileURLRequired }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if savedResource?.requiresSecurityScope == true && !scoped { throw SceneDocument.DocumentError.scopeUnavailable }

        let expected = savedResource?.sha256?.lowercased()
        var digest = try? await SceneDocument.Resource.fingerprint(of: url)
        try Task.checkCancellation()
        if let expected {
            guard let digest else { throw SceneDocument.DocumentError.identityUnavailable }
            guard digest == expected else { throw SceneDocument.DocumentError.identityMismatch }
        }
        let worker = Task.detached(priority: .userInitiated) {
            let photo = try FixedCameraPhoto.load(from: url)
            try Task.checkCancellation()
            return (photo, PhotoLighting.estimate(from: photo.color))
        }
        let (photo, lighting) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        if let initialDigest = digest {
            let afterDecode = try? await SceneDocument.Resource.fingerprint(of: url)
            try Task.checkCancellation()
            if afterDecode != initialDigest {
                if expected != nil { throw SceneDocument.DocumentError.identityMismatch }
                digest = nil
            }
        }
        let reference = savedResource?.recordingFingerprint(digest) ??
            (try? SceneDocument.Resource.capture(url, sha256: digest))
        return LoadedPhoto(photo: photo, sourceURL: url, lighting: lighting, resource: reference)
    }

    @discardableResult
    func selectReference(at point: SIMD2<Float>) -> Bool {
        guard let reference = currentDepthReference(at: point) else { return false }
        if let previous = self.reference, previous.point == reference.point, previous.depth == reference.depth {
            return false
        }
        self.reference = reference
        if registeredScale != nil {
            registeredScale = nil
            refresh()
        }
        return true
    }

    @discardableResult
    func selectReference(at point: SIMD2<Float>, previewWidth: Int, previewHeight: Int) -> Bool {
        guard let center = photo?.depth?.sampleCenter(at: point, colorWidth: previewWidth,
                                                      colorHeight: previewHeight) else { return false }
        // Re-alignment and reopening keep this auxiliary cell even if the preview size changes.
        return selectReference(at: center)
    }

    private func currentDepthReference(at point: SIMD2<Float>) -> Reference? {
        guard let depth = depthEditing.edited ?? photo?.depth, depth.accuracy == .relative,
              let sample = depth.value(at: point) else { return nil }
        return Reference(point: point, depth: sample)
    }

    // Older projects without a recorded reference value sampled through the original color raster.
    private static func originalReference(in photo: FixedCameraPhoto, at point: SIMD2<Float>) -> Reference? {
        guard let depth = photo.depth, depth.accuracy == .relative,
              point.x >= 0, point.x < 1, point.y >= 0, point.y < 1 else { return nil }
        let x = Int(point.x * Float(photo.color.width))
        let y = Int(point.y * Float(photo.color.height))
        guard x < photo.color.width, y < photo.color.height,
              let sample = depth.value(x: x, y: y, colorWidth: photo.color.width, colorHeight: photo.color.height) else { return nil }
        return Reference(point: point, depth: sample)
    }

    @discardableResult
    func alignDepth(referenceMetres: Double?) -> Bool {
        guard let referenceMetres, let previous = reference,
              let current = currentDepthReference(at: previous.point) else { return false }
        let scale = Float(referenceMetres) / current.depth
        guard scale.isFinite, scale > 0 else { return false }
        if current.depth != previous.depth { reference = current }
        if registeredScale != scale {
            registeredScale = scale
            refresh()
        }
        return true
    }

    func refresh() { revision = UUID() }

    func setHDREnabled(_ enabled: Bool) {
        isHDREnabled = enabled
    }

    func setPhotorealistic(_ enabled: Bool) {
        isPhotorealistic = enabled
        if enabled { PhotoGPU.prewarm() }
        refresh()
    }

    #if BALLOONBOX_OFFSCREEN
    func setMembrane(_ enabled: Bool, for object: UUID) {
        setMembraneMaterial(enabled ? .clear : nil, for: object)
    }
    #endif

    func setMembraneMaterial(_ material: PhotoMembraneMaterial?, for object: UUID) {
        setPhotoMaterial(material.map(PhotoObjectMaterial.preset), for: object)
    }

    func setPhotoMaterial(_ material: PhotoObjectMaterial?, for object: UUID) {
        if case .custom(let parameters) = material, !parameters.isValid { return }
        guard photoMaterials[object] != material else { return }
        photoMaterials[object] = material
        refresh()
    }

    func resolvedMaterial(for id: UUID, usesCrystalDefault: Bool) -> PhotoObjectMaterial? {
        photoMaterials[id] ?? (usesCrystalDefault ? .preset(.defaultCrystal) : nil)
    }

    // MARK: Light list

    private func editLights(_ change: (inout PhotoLighting) -> Void) {
        guard var settings = photoLighting else { return }
        change(&settings)
        setPhotoLighting(settings)
    }

    /// Adds a light aimed at the camera focus and turns the scene lighting on, since added lights need it.
    @discardableResult
    func addLight(_ kind: PhotoLight.Kind, camera: WorkspaceCamera) -> UUID? {
        guard photoLighting != nil else { return nil }
        let light = PhotoLight.placed(kind, name: nextLightName(), camera: camera)
        editLights { $0.lights.append(light) }
        setPhotoLightingEnabled(true)
        return photoLighting?.lights.contains(where: { $0.id == light.id }) == true ? light.id : nil
    }

    @discardableResult
    func duplicateLight(_ id: UUID) -> UUID? {
        guard let lights = photoLighting?.lights, let index = lights.firstIndex(where: { $0.id == id }) else { return nil }
        let copy = lights[index].duplicated(name: nextLightName())
        editLights { $0.lights.insert(copy, at: index + 1) }
        return copy.id
    }

    /// Copies the estimated key into an independent light that no longer follows the photo estimate.
    @discardableResult
    func duplicateKeyLight(workspaceCamera: WorkspaceCamera?) -> UUID? {
        guard let settings = photoLighting, let source = previewPhoto else { return nil }
        let camera = renderingCamera(workspaceCamera: workspaceCamera)
        guard let geometry = try? PhotoCameraGeometry(camera: camera, intrinsics: photo.flatMap {
            Self.photoIntrinsics($0, matchingRenderedProjection: matchingRenderedProjection)
        }, width: source.color.width, height: source.color.height) else { return nil }
        var keyOnly = settings
        keyOnly.lights = []
        keyOnly.keyEnabled = true
        let shading = PhotoLighting.Shading(keyOnly, camera: geometry)
        let swatch = PhotoLight.swatch(for: shading.keyRadiance)
        let focus = SIMD3<Double>(camera.focus)
        var light = PhotoLight(name: nextLightName(), kind: keyLightArea.diameter > 0 ? .area : .directional,
                               azimuthDegrees: 0, elevationDegrees: 45,
                               position: focus + keyLightArea.distance * shading.worldDirection, target: focus,
                               color: swatch.color, intensity: swatch.intensity, size: keyLightArea.diameter)
        light.setDirection(shading.worldDirection)
        if light.kind == .area {
            // On its axis the disk keeps the key's illuminance at the focus.
            light.intensity *= keyLightArea.distance * keyLightArea.distance
        } else {
            light.size = PhotoLight.Kind.directional.defaultSize
        }
        guard light.isValid else { return nil }
        editLights { $0.lights.insert(light, at: 0) }
        return light.id
    }

    func removeLight(_ id: UUID) {
        guard photoLighting?.lights.contains(where: { $0.id == id }) == true else { return }
        editLights { $0.lights.removeAll { $0.id == id } }
    }

    func updateLight(_ light: PhotoLight) {
        guard light.isValid, let index = photoLighting?.lights.firstIndex(where: { $0.id == light.id }) else { return }
        editLights { $0.lights[index] = light }
    }

    func setEstimatedLight(key: Bool? = nil, fill: Bool? = nil) {
        editLights { settings in
            if let key { settings.keyEnabled = key }
            if let fill { settings.fillEnabled = fill }
        }
    }

    private func nextLightName() -> String {
        let names = Set(photoLighting?.lights.map(\.name) ?? [])
        var number = (photoLighting?.lights.count ?? 0) + 1
        while names.contains("灯光 \(number)") { number += 1 }
        return "灯光 \(number)"
    }

    func setPhotoLightingEnabled(_ enabled: Bool) {
        let enabled = enabled && photoLighting != nil
        guard usesPhotoLighting != enabled else { return }
        usesPhotoLighting = enabled
        refresh()
    }

    func setMembraneShadowsEnabled(_ enabled: Bool) {
        guard usesMembraneShadows != enabled else { return }
        usesMembraneShadows = enabled
        refresh()
    }

    func setPhotoLighting(_ settings: PhotoLighting) {
        guard photoLighting != nil, let settings = settings.clamped(), settings != photoLighting else { return }
        photoLighting = settings
        refresh()
    }

    /// Restores the estimated key and fill. Added lights stay in the list.
    func resetPhotoLighting() {
        if let initialPhotoLighting {
            setPhotoLighting(photoLighting?.replacingEstimate(with: initialPhotoLighting) ?? initialPhotoLighting)
        }
        setKeyLightArea(PhotoKeyLightArea())
    }

    @discardableResult
    func applyGroundShadowDirection(from contact: SIMD2<Double>, to shadow: SIMD2<Double>) -> Bool {
        guard usesPhotoLighting, let photo, let shadowReceiver, var settings = photoLighting,
              let geometry = try? PhotoCameraGeometry(camera: camera, intrinsics: Self.photoIntrinsics(photo, matchingRenderedProjection: matchingRenderedProjection),
                                                      width: photo.color.width, height: photo.color.height),
              simd_length_squared((contact - shadow) * geometry.dimensions) >= 1,
              let foot = shadowReceiver.groundPoint(at: contact, camera: geometry),
              let end = shadowReceiver.groundPoint(at: shadow, camera: geometry),
              let heading = PhotoLighting.unitGroundDirection([foot.x - end.x, foot.z - end.z]) else { return false }
        settings.groundDirection = heading
        setPhotoLighting(settings)
        return true
    }

    func clearGroundShadowDirection() {
        guard var settings = photoLighting, settings.groundDirection != nil else { return }
        settings.groundDirection = nil
        setPhotoLighting(settings)
    }

    @discardableResult
    func setKeyLightArea(_ area: PhotoKeyLightArea) -> Bool {
        guard area.isValid else { return false }
        if keyLightArea != area {
            keyLightArea = area
            refresh()
        }
        return true
    }

    @discardableResult
    func setShadowReceiver(_ receiver: PhotoShadowReceiver?) -> Bool {
        if let receiver {
            guard let photo, Self.receiverIsVisible(receiver, in: photo, camera: camera, matchingRenderedProjection: matchingRenderedProjection) else { return false }
        }
        if shadowReceiver != receiver {
            shadowReceiver = receiver
            refresh()
        }
        return true
    }

    private static func receiverIsVisible(_ receiver: PhotoShadowReceiver, in photo: FixedCameraPhoto,
                                          camera: WorkspaceCamera, matchingRenderedProjection: Bool) -> Bool {
        guard let geometry = try? PhotoCameraGeometry(camera: camera, intrinsics: Self.photoIntrinsics(photo, matchingRenderedProjection: matchingRenderedProjection),
                                                      width: photo.color.width, height: photo.color.height) else { return false }
        return receiver.isVisible(from: geometry)
    }

    private static func projectionCamera(_ camera: WorkspaceCamera) -> WorkspaceCamera {
        var projection = camera
        projection.observationPivot = nil
        return projection
    }

    func renderingCamera(workspaceCamera: WorkspaceCamera?) -> WorkspaceCamera {
        var projection = Self.projectionCamera(isStudio ? workspaceCamera ?? camera : camera)
        if isStudio && studioFramingIsIndependent {
            projection.equivalentFocalLengthMM = camera.equivalentFocalLengthMM
        }
        return projection
    }

    func prepareRender(objects: [SceneObject], mode: RenderMode = .preview,
                       captureEvidence: Bool = false, vrm: VRMPhotoSubject? = nil,
                       workspaceCamera: WorkspaceCamera? = nil,
                       membraneSurfaces: [UUID: MembraneSnapshot] = [:],
                       importedMembranes: [UUID: ImportedMembraneSurface] = [:]) throws -> RenderRequest {
        try prepareRender(objects: objects, mode: mode, captureEvidence: captureEvidence,
                          avatars: vrm.map { [$0] } ?? [], workspaceCamera: workspaceCamera,
                          membraneSurfaces: membraneSurfaces, importedMembranes: importedMembranes)
    }

    func hasProjectionBlurScale(workspaceCamera: WorkspaceCamera?) -> Bool {
        usesRecordedLensScale || matchingRenderedProjection ||
            renderingCamera(workspaceCamera: workspaceCamera).equivalentFocalLengthMM != nil
    }

    func prepareRender(objects: [SceneObject], mode: RenderMode = .preview,
                       captureEvidence: Bool = false, avatars: [VRMPhotoSubject],
                       allowHiddenStudio: Bool = false, workspaceCamera: WorkspaceCamera? = nil,
                       membraneSurfaces: [UUID: MembraneSnapshot] = [:],
                       importedMembranes: [UUID: ImportedMembraneSurface] = [:],
                       openSurfaces: [UUID: PhotoMesh]? = nil, useOriginalDepth: Bool = false) throws -> RenderRequest {
        try Task.checkCancellation()
        guard let source = previewPhoto ?? (allowHiddenStudio && isStudio ? Self.studioPhoto : nil) else {
            throw PhotoCheckError("请先导入照片背景。")
        }
        let photoDepth = useOriginalDepth ? source.depth.map { PhotoDepthSnapshot(map: $0, scale: depthScale) } : compositingDepth
        let (photoObjects, incompleteModels) = try Self.photoObjects(for: objects, membraneSurfaces: membraneSurfaces,
                                                                    importedMembranes: importedMembranes, openSurfaces: openSurfaces)
        let fixedPhoto = photo != nil
        let photo = source.replacingDepth(photoDepth?.map)
        let camera = renderingCamera(workspaceCamera: workspaceCamera)
        let recordedIntrinsics = Self.photoIntrinsics(photo, matchingRenderedProjection: matchingRenderedProjection)
        let useProjectionScale = lensSettings.usesLensDimensionsForBlur != true &&
            hasProjectionBlurScale(workspaceCamera: workspaceCamera)
        var subjects = objects.map { PhotoLayerSubject(id: $0.id, name: $0.name) }
        for vrm in avatars where !objects.contains(where: { $0.id == vrm.id }) {
            subjects.append(PhotoLayerSubject(id: vrm.id, name: vrm.name))
        }
        var appliedMode = mode
        var previews: [UUID: PhotoCrystalLatex] = [:]
        switch mode {
        case .preview:
            for object in objects where object.isBalloon {
                let material = resolvedMaterial(for: object.id, usesCrystalDefault: object.usesCrystalBalloonDefault)
                if case .preset(let preset) = material { previews[object.id] = preset.crystal }
            }
        case .photorealistic(var materials):
            for object in objects where object.usesCrystalBalloonDefault && materials[object.id] == nil {
                materials[object.id] = .preset(.defaultCrystal)
            }
            appliedMode = .photorealistic(membranes: materials)
        }
        var request = RenderRequest(photo: photo, photoDepth: photoDepth,
                             photoObjects: photoObjects, incompleteModels: incompleteModels, layerSubjects: subjects,
                             camera: camera, avatars: avatars, mode: appliedMode,
                             captureEvidence: captureEvidence, lighting: usesPhotoLighting ? photoLighting : nil,
                             keyLightArea: keyLightArea, membraneShadows: usesMembraneShadows,
                             receiver: fixedPhoto ? shadowReceiver : nil, sourceURL: sourceURL,
                             sourceResource: photoResource, hdrEnabled: isHDREnabled, lens: lensSettings,
                             fixedPhoto: fixedPhoto, recordedIntrinsics: recordedIntrinsics,
                             useProjectionScale: useProjectionScale)
        request.studioOutputSize = studioOutputSize
        request.previewCrystalMaterials = previews
        if fixedPhoto {
            request.occlusion = occlusionSettings
            request.originalDepth = source.depth
        }
        return request
    }

    #if BALLOONBOX_OFFSCREEN
    func render(objects: [SceneObject], longestEdge: Int? = nil, mode: RenderMode = .preview,
                captureEvidence: Bool = false, vrm: VRMPhotoSubject? = nil,
                workspaceCamera: WorkspaceCamera? = nil,
                membraneSurfaces: [UUID: MembraneSnapshot] = [:],
                importedMembranes: [UUID: ImportedMembraneSurface] = [:],
                onPreviewLensInput: LensInputHandler? = nil) async throws -> Frame {
        let request = try prepareRender(objects: objects, mode: mode, captureEvidence: captureEvidence, vrm: vrm,
                                        workspaceCamera: workspaceCamera, membraneSurfaces: membraneSurfaces,
                                        importedMembranes: importedMembranes)
        return try await request.render(longestEdge: longestEdge, onPreviewLensInput: onPreviewLensInput)
    }
    #endif

    private static let studioPhoto: FixedCameraPhoto? = {
        let color = CGColor(srgbRed: 0.14, green: 0.18, blue: 0.23, alpha: 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 960, height: 640, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 960, height: 640))
        guard let image = context.makeImage() else { return nil }
        return FixedCameraPhoto(color: image, depth: nil, auxiliaryKind: nil, orientation: .up, auxiliaryUnavailable: false)
    }()

    private static let heart = Result<PhotoMesh, Error> {
        let geometry = try HeartPreviewMesh.loadGeometry()
        let lower = geometry.positions.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
        let upper = geometry.positions.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
        return PhotoMesh(positions: geometry.positions.map { $0 / (upper - lower) }, indices: geometry.indices)
    }

    static func photoObjects(for objects: [SceneObject], membraneSurfaces: [UUID: MembraneSnapshot],
                             importedMembranes: [UUID: ImportedMembraneSurface] = [:],
                             openSurfaces: [UUID: PhotoMesh]? = nil)
        throws -> ([PhotoObject], [String]) {
        var projection: [PhotoObject] = []
        var incomplete: [String] = []
        for object in objects {
            try Task.checkCancellation()
            let mesh: PhotoMesh
            let color: SIMD4<UInt8>
            var size = object.size
            var opticalStretch = 1.0
            switch object.kind {
            case .balloon:
                if let surface = membraneSurfaces[object.id] {
                    mesh = surface.displayMesh
                    size = .one
                } else if let sculpt = importedMembranes[object.id],
                          let rest = HeartPreviewMesh.sculptMesh(size: object.size) {
                    var displayed = sculpt.deform(rest)
                    // Keep the regular Heart photo's geometric normal convention.
                    displayed.normals = nil
                    mesh = displayed
                    size = .one
                } else {
                    mesh = try heart.get()
                }
                color = [240, 69, 84, 255]
            case .sphere:
                mesh = .unitSphere
                color = [76, 166, 184, 255]
            case .box:
                mesh = .unitBox
                color = [105, 130, 176, 255]
            case .vrm:
                continue  // The immutable VRM snapshot supplies its geometry to this render.
            case .roundOpen(let balloon):
                guard let air = object.inflation?.air,
                      let surface = openSurfaces?[object.id] ??
                        (openSurfaces == nil ? balloon.mesh(air: air) : balloon.undentedMesh(air: air)) else {
                    incomplete.append(object.name)
                    continue
                }
                mesh = surface
                opticalStretch = balloon.opticalStretch(air: air)
                size = .one
                color = [240, 69, 84, 255]
            case .imported(let model):
                let geometry = model.photoParts()
                if geometry.isIncomplete { incomplete.append(object.name) }
                let surface = importedMembranes[object.id]
                // A deformed shell numbers all parts' vertices in this same order.
                var vertexOffset = 0
                projection.append(contentsOf: geometry.parts.map { part in
                    let offset = vertexOffset
                    vertexOffset += part.mesh.positions.count
                    if let rounded = surface?.roundPad, let roles = rounded.basis.photoRoles,
                       part.roundNormalHRoles != nil, part.opaqueFaceRanges.isEmpty {
                        return PhotoObject(mesh: rounded.displayedMesh(), position: object.position, size: .one,
                            orientation: object.orientation, color: part.color, objectID: object.id,
                            material: part.material, roundNormalHRoles: roles)
                    }
                    return PhotoObject(mesh: surface?.deform(part.mesh, vertexOffset: offset) ?? part.mesh,
                        position: object.position, size: .one, orientation: object.orientation, color: part.color,
                        objectID: object.id, material: part.material, opaqueFaceRanges: part.opaqueFaceRanges,
                        roundNormalHRoles: part.roundNormalHRoles)
                })
                continue
            }
            projection.append(PhotoObject(mesh: mesh, position: object.position, size: size,
                                          orientation: object.orientation, color: color, objectID: object.id,
                                          opticalStretch: opticalStretch))
        }
        return (projection, incomplete)
    }
}
