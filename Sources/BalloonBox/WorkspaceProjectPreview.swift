import AppKit
import RealityKit

@MainActor
final class WorkspaceProjectPreview {
    struct Photograph: Equatable {
        let sourceID: UUID
        /// A presented frame's CGImage is made only if a save captures it.
        let content: PhotoPaneContent
        let source: ProjectPreviewSnapshot.Source
        var isDepthEditing = false
        var awaitingComposition = false
        var overlay: CGImage? = nil
        var overlayOpacity: CGFloat = 1

        init(sourceID: UUID, image: CGImage, source: ProjectPreviewSnapshot.Source, isDepthEditing: Bool = false,
             awaitingComposition: Bool = false, overlay: CGImage? = nil, overlayOpacity: CGFloat = 1) {
            self.init(sourceID: sourceID, content: .image(image), source: source, isDepthEditing: isDepthEditing,
                      awaitingComposition: awaitingComposition, overlay: overlay, overlayOpacity: overlayOpacity)
        }

        init(sourceID: UUID, content: PhotoPaneContent, source: ProjectPreviewSnapshot.Source, isDepthEditing: Bool = false,
             awaitingComposition: Bool = false, overlay: CGImage? = nil, overlayOpacity: CGFloat = 1) {
            self.sourceID = sourceID
            self.content = content
            self.source = source
            self.isDepthEditing = isDepthEditing
            self.awaitingComposition = awaitingComposition
            self.overlay = overlay
            self.overlayOpacity = overlayOpacity
        }

        /// The image a save captures: what the pane drew before BB-D28 presented frames directly.
        var image: CGImage { content.image }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.sourceID == rhs.sourceID && lhs.content.isSame(as: rhs.content) && lhs.source == rhs.source &&
                lhs.isDepthEditing == rhs.isDepthEditing && lhs.awaitingComposition == rhs.awaitingComposition &&
                lhs.overlay === rhs.overlay && lhs.overlayOpacity == rhs.overlayOpacity
        }
    }

    weak var viewport: ARView?
    private var photograph: (owner: UUID, value: Photograph, preview: ProjectPreviewSnapshot?)?

    func show(_ photograph: Photograph, from owner: UUID) {
        let preview = self.photograph?.value == photograph ? self.photograph?.preview : nil
        self.photograph = (owner, photograph, preview)
    }

    func clearPhotograph(from owner: UUID) {
        if photograph?.owner == owner { photograph = nil }
    }

    func captureForSave(scene: SceneState, photography: PhotoBackground) async -> Data? {
        guard scene.unavailableResourceNames(photography: photography, avatarStage: scene.vrm).isEmpty else {
            return scene.savedProjectPreview
        }
        if photography.showsPreview {
            let editingDepth = photography.photo?.depth != nil && photography.depthTools.isEditing
            if let photograph = photograph?.value, photograph.sourceID == photography.photoSourceRevision,
               photograph.isDepthEditing == editingDepth {
                if photograph.awaitingComposition, let saved = scene.savedProjectPreview { return saved }
                if let preview = self.photograph?.preview { return preview.encoded() }
                let preview = ProjectPreviewSnapshot(capturing: photograph.image, source: photograph.source,
                                                     overlay: photograph.overlay, overlayOpacity: photograph.overlayOpacity)
                self.photograph?.preview = preview
                return preview?.encoded()
            }
            // Hold the last saved composition while the canvas is only showing its source image.
            if let saved = scene.savedProjectPreview { return saved }
            guard let image = photography.previewPhoto?.color else { return nil }
            return ProjectPreviewSnapshot(capturing: image, source: .photography)?.encoded()
        }
        let saved = scene.savedProjectPreview
        guard let viewport, let window = viewport.window, !viewport.isHiddenOrHasHiddenAncestor,
              viewport.bounds.width > 0, viewport.bounds.height > 0 else { return saved }
        let documentRevision = scene.openedDocumentRevision
        let image = await Self.currentViewportImage(from: viewport)
        guard scene.openedDocumentRevision == documentRevision, self.viewport === viewport,
              viewport.window === window else { return nil }
        guard let image else { return saved }
        return ProjectPreviewSnapshot(capturing: image, source: .viewport)?.encoded() ?? saved
    }

    /// Use RealityKit's existing view capture, the same API as the hidden-window viewport check.
    private static func currentViewportImage(from viewport: ARView) async -> CGImage? {
        await withCheckedContinuation { continuation in
            var finished = false
            let timeout = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard !finished else { return }
                finished = true
                continuation.resume(returning: nil)
            }
            viewport.snapshot(saveToHDR: false) { image in
                guard !finished else { return }
                finished = true
                timeout.cancel()
                continuation.resume(returning: image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            }
        }
    }
}
