import CoreGraphics
import Foundation
import Observation
import Synchronization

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
        if photorealistic { effects.append(self == .balanced ? "每像素双采样" : "每像素单采样") }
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
        let frame = try await request.render(captureLayers: captureLayers)
        return PhotoExportSnapshot(frame: frame)
    }
}

@MainActor
@Observable
final class PhotoPreviewDelivery {
    struct Revision: Equatable {
        let source: UUID
        let quality: PhotoPreviewQuality
        let previewSize: PhotoPreviewSize?
        let background: UUID
        private(set) var avatar: UUID?
        let membraneMembership: UUID
        let camera: WorkspaceCamera
        let unavailableResourceNames: [String]

        @MainActor init(scene: SceneState, photography: PhotoBackground, vrm: VRMPhotoStage,
                        previewSize: PhotoPreviewSize? = nil) {
            self.previewSize = previewSize
            source = photography.photoSourceRevision
            // Observe camera changes even when they do not change the photo projection.
            if photography.isStudio { _ = scene.viewCameraRevision }
            quality = photography.editingPreviewQuality
            background = photography.revision
            avatar = vrm.revision
            membraneMembership = scene.membraneMembershipRevision
            camera = photography.renderingCamera(workspaceCamera: scene.editorCamera)
            unavailableResourceNames = scene.unavailableResourceNames(photography: photography, avatarStage: vrm)
        }

        func forMovingObject(_ object: SceneObject) -> Self {
            // A root transform changes the VRM revision on every pointer sample.
            // That movement is coalesced by the gesture, just as other object placement is.
            guard object.kind == .vrm else { return self }
            var revision = self
            revision.avatar = nil
            return revision
        }
    }

    @MainActor
    struct SimulationSample {
        private let springSteps: [UUID: Int]
        var hasSpringPlayback: Bool { !springSteps.isEmpty }
        private let avatarPoses: [UUID]
        private let membraneGeometry: UUID
        private let objects: [SceneObject]

        init(scene: SceneState, vrm: VRMPhotoStage) {
            springSteps = vrm.springStepCounts
            avatarPoses = vrm.subjects.map(\.poseID)
            membraneGeometry = scene.membraneGeometryRevision
            objects = scene.objects
        }

        func hasChanged(scene: SceneState, vrm: VRMPhotoStage) -> Bool {
            if scene.membraneGeometryRevision != membraneGeometry { return true }
            guard vrm.springStepCounts != springSteps else { return false }
            // A spring tick also used to refresh other moving objects in the same photo.
            return vrm.subjects.map(\.poseID) != avatarPoses || scene.objects != objects
        }

        func matchesRenderedContent(_ other: SimulationSample) -> Bool {
            membraneGeometry == other.membraneGeometry && avatarPoses == other.avatarPoses && objects == other.objects
        }
    }

    enum Presentation {
        case developingLens(PhotoBackground.LensInput)
        case objectPreview(PhotoBackground.Frame)
        case pendingObjectPose(PhotoBackground.Frame)
        case complete(PhotoBackground.Frame, PhotoPreviewOutput)

        func image(hdrEnabled: Bool) -> CGImage {
            switch self {
            case .developingLens(let input): hdrEnabled ? input.hdr : input.sdr
            case .objectPreview(let frame), .pendingObjectPose(let frame), .complete(let frame, _): frame.presentationImage(hdrEnabled: hdrEnabled)
            }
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
    }

    private struct DragFrame {
        let token: UUID
        let revision: Revision
        let object: SceneObject
        let frame: PhotoBackground.Frame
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
        let current = displayed?.revision == revision ? displayed?.presentation : nil
        if !preferCompleted, let current { return current }
        if let lastCompleted, lastCompleted.revision.source == revision.source {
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

    func output(for revision: Revision) -> PhotoPreviewOutput? {
        guard revision.unavailableResourceNames.isEmpty, displayed?.revision == revision,
              case .complete(_, let output) = displayed?.presentation else { return nil }
        return output
    }

    func captureForSave(scene: SceneState, photography: PhotoBackground, vrm: VRMPhotoStage,
                        revision: Revision) throws -> PhotoPreviewOutput? {
        guard photography.showsPreview, scene.sceneHistory?.holdsPhotographyPreview != true,
              revision.unavailableResourceNames.isEmpty else { return nil }
        let sample = SimulationSample(scene: scene, vrm: vrm)
        if lastRenderedContent?.sample.matchesRenderedContent(sample) == true,
           let output = output(for: revision) { return output }
        return .render(try makeRequest(scene: scene, photography: photography, vrm: vrm, camera: revision.camera))
    }

    func isDevelopingLens(for revision: Revision) -> Bool {
        displayed?.revision == revision && displayed?.presentation.isDevelopingLens == true
    }

    private static func samePose(_ a: SceneObject, _ b: SceneObject) -> Bool {
        a.position == b.position && a.rotationDegrees == b.rotationDegrees
    }

    func renderObjectDrag(scene: SceneState, photography: PhotoBackground, vrm: VRMPhotoStage, revision: Revision,
                          drag: ProjectActionHistory.PhotoObjectDrag) async throws {
        func isCurrent() -> Bool {
            !Task.isCancelled && scene.sceneHistory?.photoObjectDrag?.token == drag.token &&
                revision == Revision(scene: scene, photography: photography, vrm: vrm,
                                     previewSize: revision.previewSize).forMovingObject(drag.initialObject)
        }
        var sampledObject = drag.initialObject
        let inputs = PhotoPreviewCache.Inputs(cache: previewCache, depthRevision: photography.depthEditRevision)
        let objectID = drag.initialObject.id
        let token = drag.token
        let changes = Observations<Void, Never>.untilFinished {
            guard scene.sceneHistory?.photoObjectDrag?.token == token,
                  scene.workspaceObject(objectID) != nil else { return .finish }
            return .next(())
        }
        // Read the latest pose when ready for a frame. Changes during rendering
        // are coalesced, and a stationary pointer does not need a timer.
        for await _ in changes {
            guard isCurrent(), let object = scene.workspaceObject(objectID) else { return }
            guard !Self.samePose(sampledObject, object) else { continue }
            let request = try photography.prepareRender(objects: scene.objects, mode: .preview,
                avatars: vrm.subjects, workspaceCamera: revision.camera, membraneSurfaces: scene.membraneSurfaces,
                importedMembranes: scene.importedMembraneSurfaces)
            // Keep the lightweight photo canvas and depth projection. Skip costly optics while moving.
            let size = (revision.previewSize ?? request.nativeSize).limited(to: PhotoPreviewQuality.fast.editingLongestEdge)
            let frame = try await request.render(previewSize: size, editingQuality: .fast,
                                                 previewInputs: inputs, recordsPreviewDepth: false)
            guard isCurrent() else { throw CancellationError() }
            dragFrame = DragFrame(token: drag.token, revision: revision, object: object, frame: frame)
            sampledObject = object
        }
    }

    func previewSize(forDrag token: UUID?) -> PhotoPreviewSize? {
        guard let token, dragFrame?.token == token else { return nil }
        return dragFrame?.revision.previewSize
    }

    func retainCommittedDragFrame(token: UUID, currentObject: (UUID) -> SceneObject?, previous: Revision, next: Revision) {
        guard let dragFrame, dragFrame.token == token else { return }
        self.dragFrame = nil
        guard dragFrame.revision == previous.forMovingObject(dragFrame.object), previous.source == next.source,
              let object = currentObject(dragFrame.object.id) else { return }
        let preview: Presentation = Self.samePose(dragFrame.object, object)
            ? .objectPreview(dragFrame.frame) : .pendingObjectPose(dragFrame.frame)
        displayed = (next, preview)
    }

    func canReuseCompleted(for revision: Revision, sample: SimulationSample, useOutputSize: Bool) -> Bool {
        guard finished(for: revision) != nil, let lastRenderedContent,
              lastRenderedContent.useOutputSize == useOutputSize else { return false }
        return lastRenderedContent.sample.matchesRenderedContent(sample)
    }

    private func makeRequest(scene: SceneState, photography: PhotoBackground, vrm: VRMPhotoStage,
                             camera: WorkspaceCamera) throws -> PhotoBackground.RenderRequest {
        try photography.prepareRender(objects: scene.objects, mode: photography.renderMode,
            avatars: vrm.subjects, workspaceCamera: camera, membraneSurfaces: scene.membraneSurfaces,
            importedMembranes: scene.importedMembraneSurfaces)
    }

    func render(scene: SceneState, photography: PhotoBackground, vrm: VRMPhotoStage, revision: Revision,
                useOutputSize: Bool = false) async throws {
        func isCurrent() -> Bool {
            !Task.isCancelled && scene.sceneHistory?.holdsPhotographyPreview != true &&
                revision == Revision(scene: scene, photography: photography, vrm: vrm, previewSize: revision.previewSize)
        }
        guard isCurrent() else { throw CancellationError() }
        dragFrame = nil
        if displayed?.revision.source != revision.source {
            displayed = nil
            lastCompleted = nil
            lastRenderedContent = nil
            previewCache = PhotoPreviewCache()
        }
        // On simulation ticks keep the finished lens image until its replacement is
        // complete. An explicit revision change should show the new composition early.
        var onLensInput: PhotoBackground.LensInputHandler?
        let needsCommittedPose = if case .pendingObjectPose = displayed?.presentation { true } else { false }
        if displayed?.revision != revision || needsCommittedPose {
            onLensInput = { input in
                guard isCurrent() else { return }
                self.displayed = (revision, .developingLens(input))
            }
        }
        let renderedSample = SimulationSample(scene: scene, vrm: vrm)
        let request = try makeRequest(scene: scene, photography: photography, vrm: vrm, camera: revision.camera)
        let quality: PhotoPreviewQuality = useOutputSize ? .standard : revision.quality
        let inputs = useOutputSize ? nil : PhotoPreviewCache.Inputs(cache: previewCache, depthRevision: photography.depthEditRevision)
        let size = useOutputSize ? request.nativeSize : revision.previewSize ?? request.nativeSize.limited(to: quality.editingLongestEdge)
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
    }
}
