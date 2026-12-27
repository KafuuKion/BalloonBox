import CoreGraphics
import Foundation
import Observation
import Synchronization
#if BALLOONBOX_OFFSCREEN
import QuartzCore
#endif

/// Retains prepared photographic inputs for automatic previews.
final class PhotoPreviewCache: Sendable {
    struct Inputs: Sendable {
        let cache: PhotoPreviewCache
        let depthRevision: UUID
    }

    private struct Entry {
        let source: CGImage
        let raster: LinearPhotoImage
    }

    private let entry = Mutex<Entry?>(nil)
    private let lensRange = Mutex<(UUID, ClosedRange<Double>)?>(nil)
    private let depthEdges = Mutex<(UUID, PhotoOcclusionSampling.EdgeFlags)?>(nil)
    let rayScene = PhotoRaySceneCache()

    func raster(for source: CGImage, width: Int, height: Int) throws -> LinearPhotoImage {
        let cached = entry.withLock { entry -> LinearPhotoImage? in
            guard let entry, entry.source === source,
                  entry.raster.width == width, entry.raster.height == height else { return nil }
            return entry.raster
        }
        if let cached { return cached }
        let raster = try LinearPhotoImage(source, width: width, height: height)
        entry.withLock { $0 = Entry(source: source, raster: raster) }
        return raster
    }

    func occlusionEdges(for depth: ScreenDepth, revision: UUID) -> PhotoOcclusionSampling.EdgeFlags {
        let cached = depthEdges.withLock { $0?.0 == revision ? $0?.1 : nil }
        if let cached { return cached }
        let edges = PhotoOcclusionSampling.EdgeFlags(depth)
        depthEdges.withLock { $0 = (revision, edges) }
        return edges
    }

    func relativeLensRange(for depth: ScreenDepth, revision: UUID) -> ClosedRange<Double> {
        let cached = lensRange.withLock { $0?.0 == revision ? $0?.1 : nil }
        if let cached { return cached }
        let range = CameraLensFrame.relativeInverseRange(depth)
        lensRange.withLock { $0 = (revision, range) }
        return range
    }
}

enum PhotoPreviewQuality: String, CaseIterable, Codable, Sendable {
    case standard, balanced, fast

    var label: String {
        switch self {
        case .standard: "标准"
        case .balanced: "均衡"
        case .fast: "流畅"
        }
    }

    var editingLongestEdge: Int? { self == .standard ? nil : 960 }

    func displayNote(lens: Bool, photorealistic: Bool) -> String? {
        guard self != .standard else { return nil }
        var effects: [String] = []
        if lens { effects.append(self == .balanced ? "简化景深" : "暂不显示景深") }
        if photorealistic { effects.append(self == .balanced ? "每像素双采样，软阴影简化" : "每像素单采样，硬阴影") }
        guard !effects.isEmpty else { return nil }
        return "编辑预览" + effects.joined(separator: "，") + "。保存时使用完整效果。"
    }
}

/// Capture the pose and photographic settings seen when Save was chosen. For a
/// simplified editing frame, run the same request with full optics and sampling.
enum PhotoPreviewOutput: Sendable {
    case ready(PhotoExportSnapshot, PhotoBackground.RenderRequest)
    case render(PhotoBackground.RenderRequest)

    private var request: PhotoBackground.RenderRequest {
        switch self {
        case .ready(_, let request), .render(let request): request
        }
    }

    var mode: PhotoBackground.RenderMode { request.mode }
    var hasCaptureMetadata: Bool { request.hasCaptureMetadata }

    var knownDepth: Bool? {
        if case .ready(let frame, _) = self { return frame.depth != nil }
        return nil
    }

    func snapshot(captureLayers: Bool = false) async throws -> PhotoExportSnapshot {
        let request: PhotoBackground.RenderRequest
        switch self {
        case .ready(let frame, let original):
            if !captureLayers { return frame }
            request = original
        case .render(let original):
            request = original
        }
        return try await request.exportSnapshot(captureLayers: captureLayers)
    }
}

@MainActor
@Observable
final class PhotoPreviewDelivery {
    struct Revision: Equatable {
        let session: ObjectIdentifier
        let source: UUID
        let quality: PhotoPreviewQuality
        let previewSize: PhotoPreviewSize?
        private let studioOutputSize: PhotoPreviewSize?
        let background: UUID
        private(set) var avatar: UUID?
        /// Playing frames are sampled like spring steps. Starting playback resumes sampling, and
        /// pausing renders the held frame.
        let playingMotions: [UUID]
        let membraneMembership: UUID
        let camera: WorkspaceCamera
        let unavailableResourceNames: [String]
        // Other missing resources are absent from the photograph. A missing background has nothing to save.
        let backgroundUnavailable: Bool

        @MainActor init(scene: SceneState, photography: PhotoBackground, vrm: VRMPhotoStage,
                        previewSize: PhotoPreviewSize? = nil, observeAvatar: Bool = true) {
            session = ObjectIdentifier(scene.projectSession)
            self.previewSize = previewSize
            studioOutputSize = photography.studioOutputSize
            source = photography.photoSourceRevision
            // Observe camera changes even when they do not change the photo projection.
            if photography.isStudio { _ = scene.viewCameraRevision }
            quality = photography.editingPreviewQuality
            background = photography.revision
            avatar = observeAvatar ? vrm.revision : nil
            playingMotions = vrm.playingMotionIDs
            membraneMembership = scene.membraneMembershipRevision
            camera = photography.renderingCamera(workspaceCamera: scene.editorCamera)
            unavailableResourceNames = scene.unavailableResourceNames(photography: photography, avatarStage: vrm)
            backgroundUnavailable = photography.unavailableDocumentPhotography != nil
        }

        func forMovingObject(_ object: SceneObject) -> Self {
            // A root transform changes the VRM revision on every pointer sample.
            // That movement is coalesced by the gesture, just as other object placement is.
            guard object.kind == .vrm else { return self }
            return ignoringAvatar
        }

        private var ignoringAvatar: Self {
            var revision = self
            revision.avatar = nil
            return revision
        }

        func hasSameSource(as other: Self) -> Bool {
            session == other.session && source == other.source
        }

        func matchesDisplay(_ other: Self) -> Bool {
            self == (avatar == nil ? other.ignoringAvatar : other)
        }

        func matchesExceptAvatar(_ other: Self) -> Bool { ignoringAvatar.matchesDisplay(other) }
    }

    @MainActor
    struct SimulationSample {
        private let avatarPoses: [UUID]
        private let membraneGeometry: UUID
        private let openRevisions: [UUID: Int]
        let openSurfaces: [UUID: PhotoMesh]
        let objects: [SceneObject]
        let avatars: [VRMPhotoSubject]

        init(scene: SceneState, vrm: VRMPhotoStage) {
            // Photo geometry changes behind this observable surface revision, including imported presses.
            _ = scene.membraneSurfaceRevision
            _ = scene.membraneSurfaces
            membraneGeometry = scene.membraneGeometryRevision
            avatars = vrm.subjects
            avatarPoses = avatars.map(\.poseID)
            objects = scene.objects
            // A pressure release changes the geometry even at constant gas and pose.
            // Keep this immutable sample paired with its original rigid transforms until rendering.
            var revisions = [UUID: Int](), surfaces = [UUID: PhotoMesh]()
            for object in objects {
                guard let balloon = object.kind.roundOpenBalloon, let air = object.inflation?.air else { continue }
                let sample = balloon.viewportSample(air: air)
                revisions[object.id] = sample.revision
                surfaces[object.id] = sample.dentMesh
            }
            openRevisions = revisions
            openSurfaces = surfaces
        }

        func matchesRenderedContent(_ other: SimulationSample) -> Bool {
            membraneGeometry == other.membraneGeometry && openRevisions == other.openRevisions &&
                avatarPoses == other.avatarPoses &&
                objects.elementsEqual(other.objects) { a, b in
                    a.id == b.id && a.kind == b.kind && a.name == b.name && a.size == b.size &&
                        a.position == b.position && a.rotationDegrees == b.rotationDegrees && a.inflation?.air == b.inflation?.air
                }
        }
    }

    enum Presentation {
        case developingLens(PhotoBackground.LensInput)
        case objectPreview(PhotoBackground.Frame)
        case pendingObjectPose(PhotoBackground.Frame)
        case complete(PhotoBackground.Frame, PhotoPreviewOutput)

        /// What the pane presents (BB-D28).
        var display: PhotoFrameImage {
            switch self {
            case .developingLens(let input): input.display
            case .objectPreview(let frame), .pendingObjectPose(let frame), .complete(let frame, _): frame.display
            }
        }

        /// The CGImage the pane drew before BB-D28, made on first use. The pane itself presents `display`.
        func image(hdrEnabled: Bool) -> CGImage {
            hdrEnabled ? display.masterImage : display.sdrImage
        }

        var cameraGeometry: PhotoCameraGeometry? {
            switch self {
            case .developingLens(let input): input.camera
            case .objectPreview(let frame), .pendingObjectPose(let frame), .complete(let frame, _): frame.cameraGeometry
            }
        }

        var photographDepth: PhotoDepthSnapshot? {
            switch self {
            case .developingLens(let input): input.photoDepth
            case .objectPreview(let frame), .pendingObjectPose(let frame), .complete(let frame, _): frame.photoDepth
            }
        }

        var isDevelopingLens: Bool {
            if case .developingLens = self { return true }
            return false
        }

        var isPendingObjectPose: Bool {
            if case .pendingObjectPose = self { return true }
            return false
        }

        var frame: PhotoBackground.Frame? {
            switch self {
            case .developingLens: nil
            case .objectPreview(let frame), .pendingObjectPose(let frame), .complete(let frame, _): frame
            }
        }
    }

    private struct DragFrame {
        let token: UUID
        let revision: Revision
        let object: SceneObject
        let sample: SimulationSample
        let frame: PhotoBackground.Frame
    }

    @MainActor
    private struct DragSample {
        let object: SceneObject
        let simulation: SimulationSample
    }

    private var dragFrame: DragFrame?

    private var displayed: (revision: Revision, presentation: Presentation)?

    private var lastCompleted: (revision: Revision, presentation: Presentation)?

    @ObservationIgnored private var lastRenderedContent: (sample: SimulationSample, useOutputSize: Bool)?
    @ObservationIgnored private var previewCache = PhotoPreviewCache()

    func visible(for revision: Revision, preferCompleted: Bool, dragToken: UUID? = nil) -> Presentation? {
        if let dragToken, let dragFrame, dragFrame.token == dragToken, dragFrame.revision == revision {
            return .objectPreview(dragFrame.frame)
        }
        let current = displayed.flatMap { revision.matchesDisplay($0.revision) ? $0.presentation : nil }
        // A released drag can already show the current pose before its settled
        // render finishes. Keep that pose when the next gesture starts.
        if case .objectPreview? = current { return current }
        // So can the sharp composite of a settling lens render, and the last drag frame of a
        // release still settling is newer than the completed frame from before that drag.
        // Until the new drag's first frame, keep the newest pose rather than step back.
        if dragToken != nil, let current { return current }
        if !preferCompleted, let current { return current }
        if let lastCompleted, lastCompleted.revision.hasSameSource(as: revision) {
            return lastCompleted.presentation
        }
        return current
    }

    func visible(for revision: Revision) -> Presentation? {
        visible(for: revision, preferCompleted: false)
    }

    func finished(for revision: Revision) -> PhotoBackground.Frame? {
        guard displayed?.revision == revision, case .complete(let frame, _) = displayed?.presentation else { return nil }
        return frame
    }

    func focus(at point: SIMD2<Double>, in frame: PhotoBackground.Frame, for revision: Revision, scene: SceneState,
               photography: PhotoBackground, vrm: VRMPhotoStage) async -> Bool {
        let session = scene.projectSession
        func isCurrent() -> Bool {
            scene.projectSession === session && Self.isShowingComposition(photography) &&
                scene.sceneHistory?.holdsPhotographyPreview != true &&
                revision == Revision(scene: scene, photography: photography, vrm: vrm, previewSize: revision.previewSize)
        }
        let lens = photography.lensSettings
        guard lens.isEnabled, isCurrent(), let depth = frame.depth else { return false }
        let photograph = frame.photoDepth
        let opticalCenter = frame.cameraGeometry.map { $0.center / $0.dimensions } ?? [0.5, 0.5]
        let inputs = PhotoPreviewCache.Inputs(cache: previewCache, depthRevision: photography.depthEditRevision)
        let result = await Task.detached {
            CameraLensFrame.focus(at: point, visibleDepth: depth, photograph: photograph, lens: lens,
                                  previewInputs: inputs, opticalCenter: opticalCenter)
        }.value
        guard !Task.isCancelled, isCurrent(), let result else { return false }
        guard result != lens else { return true }
        return scene.edit("点按对焦") {
            photography.setLensSettings(result)
            return true
        } == true
    }

    func output(for revision: Revision) -> PhotoPreviewOutput? {
        guard !revision.backgroundUnavailable, displayed?.revision == revision,
              case .complete(_, let output) = displayed?.presentation else { return nil }
        return output
    }

    func captureForSave(scene: SceneState, photography: PhotoBackground, vrm: VRMPhotoStage,
                        revision: Revision) throws -> PhotoPreviewOutput? {
        guard Self.isShowingComposition(photography), scene.sceneHistory?.holdsPhotographyPreview != true,
              !revision.backgroundUnavailable else { return nil }
        let sample = SimulationSample(scene: scene, vrm: vrm)
        if lastRenderedContent?.sample.matchesRenderedContent(sample) == true,
           let output = output(for: revision) { return output }
        return .render(try makeRequest(scene: scene, photography: photography, sample: sample, camera: revision.camera))
    }

    func isDevelopingLens(for revision: Revision) -> Bool {
        displayed?.revision == revision && displayed?.presentation.isDevelopingLens == true
    }

    private static func samePose(_ a: SceneObject, _ b: SceneObject) -> Bool {
        a.position == b.position && a.rotationDegrees == b.rotationDegrees
    }

    private static func isShowingComposition(_ photography: PhotoBackground) -> Bool {
        photography.showsPreview && (photography.photo?.depth == nil || !photography.depthTools.isEditing)
    }

    func renderObjectDrag(scene: SceneState, photography: PhotoBackground, vrm: VRMPhotoStage, revision: Revision,
                          drag: ProjectActionHistory.PhotoObjectDrag) async throws {
        func isCurrent() -> Bool {
            !Task.isCancelled && Self.isShowingComposition(photography) && scene.sceneHistory?.photoObjectDrag?.token == drag.token &&
                revision == Revision(scene: scene, photography: photography, vrm: vrm,
                                     previewSize: revision.previewSize, observeAvatar: drag.initialObject.kind != .vrm)
        }
        guard isCurrent() else { throw CancellationError() }
        let inputs = PhotoPreviewCache.Inputs(cache: previewCache, depthRevision: photography.depthEditRevision)
        let objectID = drag.initialObject.id
        let projection = PhotoDragProjection(movingID: objectID)
        let token = drag.token
        // If a new grab interrupts refinement, or settings changed during the gesture, prepare a fresh frame immediately.
        let shown = displayed.flatMap { revision.matchesDisplay($0.revision) ? $0.presentation : nil }
        var previous = shown?.isPendingObjectPose == false ? SimulationSample(scene: scene, vrm: vrm) : nil
        var first = true
        let changes = Observations<DragSample, Never>.untilFinished {
            guard scene.sceneHistory?.photoObjectDrag?.token == token,
                  let object = scene.workspaceObject(objectID) else { return .finish }
            return .next(DragSample(object: object, simulation: SimulationSample(scene: scene, vrm: vrm)))
        }
        // Read the latest pose when ready for a frame. Changes during rendering
        // are coalesced, including animation or physics while a pointer is stationary.
        for await change in changes {
            guard isCurrent() else { return }
            let object = change.object
            let sample = change.simulation
            let movedBeforeFirstSample = first && !Self.samePose(drag.initialObject, object)
            first = false
            guard movedBeforeFirstSample || previous?.matchesRenderedContent(sample) != true else { continue }
            #if BALLOONBOX_OFFSCREEN
            let probeStart = CACurrentMediaTime()
            #endif
            let (request, size) = try lightweightRequest(scene: scene, photography: photography, sample: sample, revision: revision)
            #if BALLOONBOX_OFFSCREEN
            let probe = PhotoPreviewProbe.active?.requested(.drag, pose: scene.objectPoseRevision, at: probeStart,
                                                            prepareSeconds: CACurrentMediaTime() - probeStart)
            #endif
            let frame = try await request.render(previewSize: size, editingQuality: .fast,
                                                 previewInputs: inputs, recordsPreviewDepth: false, dragProjection: projection)
            #if BALLOONBOX_OFFSCREEN
            if let probe { PhotoPreviewProbe.active?.finished(probe, frames: [frame.display], accepted: false) }
            #endif
            guard isCurrent() else { throw CancellationError() }
            // If the pointer returned to the displayed pose, do not replace it
            // with the intervening pose or render the displayed pose again.
            if let dragFrame, dragFrame.token == token, dragFrame.revision == revision,
               dragFrame.sample.matchesRenderedContent(SimulationSample(scene: scene, vrm: vrm)) {
                continue
            }
            dragFrame = DragFrame(token: token, revision: revision, object: object, sample: sample, frame: frame)
            previous = sample
            #if BALLOONBOX_OFFSCREEN
            if let probe { PhotoPreviewProbe.active?.finished(probe, frames: [frame.display], accepted: true) }
            #endif
        }
    }

    private static func dragSize(_ revision: Revision, native: PhotoPreviewSize) -> PhotoPreviewSize {
        (revision.previewSize ?? native).limited(to: PhotoPreviewQuality.fast.editingLongestEdge)
    }

    /// The drag pipeline: the lightweight photo canvas and depth projection at drag size, without costly optics.
    private func lightweightRequest(scene: SceneState, photography: PhotoBackground, sample: SimulationSample,
                                    revision: Revision) throws -> (PhotoBackground.RenderRequest, PhotoPreviewSize) {
        let request = try photography.prepareRender(objects: sample.objects, mode: .preview,
            avatars: sample.avatars, workspaceCamera: revision.camera, membraneSurfaces: scene.membraneSurfaces,
            importedMembranes: scene.importedMembraneSurfaces, openSurfaces: sample.openSurfaces)
        return (request, Self.dragSize(revision, native: request.nativeSize))
    }

    /// A release can leave its last drag frame on screen, a pose behind the committed one. Render the
    /// committed pose through the drag pipeline and show it until a complete frame replaces it.
    private func showCommittedPose(scene: SceneState, photography: PhotoBackground, sample: SimulationSample,
                                   revision: Revision,
                                   isCurrent: () -> Bool) async throws {
        guard let shown = displayed, shown.presentation.isPendingObjectPose else { return }
        #if BALLOONBOX_OFFSCREEN
        let probeStart = CACurrentMediaTime()
        #endif
        let (request, size) = try lightweightRequest(scene: scene, photography: photography, sample: sample, revision: revision)
        #if BALLOONBOX_OFFSCREEN
        let probe = PhotoPreviewProbe.active?.requested(.quick, pose: scene.objectPoseRevision, at: probeStart,
                                                        prepareSeconds: CACurrentMediaTime() - probeStart)
        #endif
        let inputs = PhotoPreviewCache.Inputs(cache: previewCache, depthRevision: photography.depthEditRevision)
        let frame: PhotoBackground.Frame
        do {
            frame = try await request.render(previewSize: size, editingQuality: .fast, previewInputs: inputs,
                                             recordsPreviewDepth: false)
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            return // Failure to present the interim cannot fail the complete frame.
        }
        // A newer grab, pose or frame supersedes this one.
        let shows = isCurrent() && displayed?.revision == shown.revision && displayed?.presentation.isPendingObjectPose == true
        if shows { displayed = (shown.revision, .objectPreview(frame)) }
        #if BALLOONBOX_OFFSCREEN
        if let probe { PhotoPreviewProbe.active?.finished(probe, frames: [frame.display], accepted: shows) }
        #endif
        guard isCurrent() else { throw CancellationError() }
    }

    func previewSize(forDrag token: UUID?) -> PhotoPreviewSize? {
        guard let token else { return nil }
        if let dragFrame, dragFrame.token == token { return dragFrame.revision.previewSize }
        // Released before its first drag frame: the frame still shown keeps its size.
        return displayed?.revision.previewSize
    }

    func retainCommittedDragFrame(token: UUID, currentObject: (UUID) -> SceneObject?, previous: Revision, next: Revision,
                                  sample: SimulationSample? = nil) {
        guard let dragFrame, dragFrame.token == token else {
            // Released before the drag's first frame. Keep the newest frame shown, pending the
            // committed pose, instead of falling back to an older completed frame.
            if let shown = displayed, previous.matchesExceptAvatar(shown.revision), previous.hasSameSource(as: next),
               let frame = shown.presentation.frame {
                displayed = (next, .pendingObjectPose(frame))
            }
            return
        }
        self.dragFrame = nil
        guard dragFrame.revision == previous.forMovingObject(dragFrame.object), previous.hasSameSource(as: next),
              let object = currentObject(dragFrame.object.id) else { return }
        let matches = sample.map(dragFrame.sample.matchesRenderedContent) ?? Self.samePose(dragFrame.object, object)
        let preview: Presentation = matches
            ? .objectPreview(dragFrame.frame) : .pendingObjectPose(dragFrame.frame)
        displayed = (next, preview)
    }

    func canReuseCompleted(for revision: Revision, sample: SimulationSample, useOutputSize: Bool) -> Bool {
        guard finished(for: revision) != nil, let lastRenderedContent,
              lastRenderedContent.useOutputSize == useOutputSize else { return false }
        return lastRenderedContent.sample.matchesRenderedContent(sample)
    }

    func needsOutputSizeRender(for revision: Revision, sample: SimulationSample,
                               requested: Revision?, previousFailed: Bool) -> Bool {
        if requested == revision, !previousFailed, finished(for: revision) == nil { return false }
        return !canReuseCompleted(for: revision, sample: sample, useOutputSize: true)
    }

    private func makeRequest(scene: SceneState, photography: PhotoBackground, sample: SimulationSample,
                             camera: WorkspaceCamera, refinedOpenSurfaces: [UUID: PhotoMesh] = [:]) throws -> PhotoBackground.RenderRequest {
        var openSurfaces = sample.openSurfaces
        for (id, mesh) in refinedOpenSurfaces { openSurfaces[id] = mesh }
        return try photography.prepareRender(objects: sample.objects, mode: photography.renderMode,
            avatars: sample.avatars, workspaceCamera: camera, membraneSurfaces: scene.membraneSurfaces,
            importedMembranes: scene.importedMembraneSurfaces, openSurfaces: openSurfaces)
    }

    func render(scene: SceneState, photography: PhotoBackground, vrm: VRMPhotoStage, revision: Revision,
                useOutputSize: Bool = false, sample: SimulationSample? = nil) async throws {
        func isCurrent() -> Bool {
            !Task.isCancelled && Self.isShowingComposition(photography) && scene.sceneHistory?.holdsPhotographyPreview != true &&
                revision == Revision(scene: scene, photography: photography, vrm: vrm, previewSize: revision.previewSize)
        }
        guard isCurrent() else { throw CancellationError() }
        dragFrame = nil
        if displayed?.revision.hasSameSource(as: revision) != true {
            displayed = nil
            lastCompleted = nil
            lastRenderedContent = nil
            previewCache = PhotoPreviewCache()
        }
        #if BALLOONBOX_OFFSCREEN
        let probeStart = CACurrentMediaTime()
        let probePose = scene.objectPoseRevision
        #endif
        let renderedSample = sample ?? SimulationSample(scene: scene, vrm: vrm)
        let quality: PhotoPreviewQuality = useOutputSize ? .standard : revision.quality
        let refinedOpen: [UUID: PhotoMesh]
        if photography.isPhotorealistic && quality != .fast && renderedSample.objects.contains(where: { $0.inflation != nil }) {
            refinedOpen = await scene.refinedOpenSurfacesForStill(objects: renderedSample.objects)
            guard isCurrent() else { throw CancellationError() }
        } else {
            refinedOpen = [:]
        }
        let request = try makeRequest(scene: scene, photography: photography, sample: renderedSample,
                                      camera: revision.camera, refinedOpenSurfaces: refinedOpen)
        #if BALLOONBOX_OFFSCREEN
        let prepareSeconds = CACurrentMediaTime() - probeStart
        #endif
        let inputs = useOutputSize ? nil : PhotoPreviewCache.Inputs(cache: previewCache, depthRevision: photography.depthEditRevision)
        let size = useOutputSize ? request.nativeSize : revision.previewSize ?? request.nativeSize.limited(to: quality.editingLongestEdge)
        // Before a complete frame larger than a drag frame, show the released pose at drag size,
        // then refine it, as photo editors swap a quick preview for the full-resolution one.
        var showsQuickFrame = false
        if !useOutputSize, displayed?.revision == revision, size != Self.dragSize(revision, native: request.nativeSize) {
            try await showCommittedPose(scene: scene, photography: photography, sample: renderedSample, revision: revision,
                                        isCurrent: isCurrent)
            if displayed?.revision == revision, case .objectPreview = displayed?.presentation { showsQuickFrame = true }
        }
        #if BALLOONBOX_OFFSCREEN
        // Time the complete render from its own start, after any quick frame.
        let probe = PhotoPreviewProbe.active?.requested(.complete, pose: probePose, at: CACurrentMediaTime() - prepareSeconds,
                                                        prepareSeconds: prepareSeconds)
        #endif
        // On simulation ticks keep the finished lens image until its replacement is
        // complete. An explicit revision change should show the new composition early.
        var onLensInput: PhotoBackground.LensInputHandler?
        let needsCommittedPose = displayed?.presentation.isPendingObjectPose == true
        // The quick frame has no lens, so the full-size sharp composite still replaces it early.
        if displayed?.revision != revision || needsCommittedPose || showsQuickFrame {
            onLensInput = { input in
                guard isCurrent() else { return }
                #if BALLOONBOX_OFFSCREEN
                if let probe {
                    PhotoPreviewProbe.active?.finished(probe, frames: [input.display], accepted: true, kind: .lensInput)
                }
                #endif
                self.displayed = (revision, .developingLens(input))
            }
        }
        let frame: PhotoBackground.Frame
        do {
            frame = try await request.render(previewSize: size, editingQuality: quality, previewInputs: inputs,
                                             onPreviewLensInput: onLensInput)
        } catch {
            if isCurrent(), displayed?.revision == revision, displayed?.presentation.isDevelopingLens == true {
                displayed = lastCompleted
            }
            throw error
        }
        guard isCurrent() else { throw CancellationError() }
        // An editing frame can match the output dimensions and still have simplified optics.
        let output: PhotoPreviewOutput = quality == .standard && size == request.nativeSize
            ? .ready(PhotoExportSnapshot(frame: frame), request)
            : .render(request)
        let completed = (revision: revision, presentation: Presentation.complete(frame, output))
        lastRenderedContent = (renderedSample, useOutputSize)
        lastCompleted = completed
        displayed = completed
        #if BALLOONBOX_OFFSCREEN
        if let probe { PhotoPreviewProbe.active?.finished(probe, frames: [frame.display], accepted: true) }
        #endif
    }
}
