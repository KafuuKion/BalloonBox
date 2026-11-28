import AppKit
import RealityKit

@MainActor
final class WorkspaceProjectPreview {
    struct Photograph: Equatable {
        let sourceID: UUID
        let image: CGImage
        let source: ProjectPreviewSnapshot.Source
        var isDepthEditing = false
        var overlay: CGImage? = nil
        var overlayOpacity: CGFloat = 1

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.sourceID == rhs.sourceID && lhs.image === rhs.image && lhs.source == rhs.source &&
                lhs.isDepthEditing == rhs.isDepthEditing &&
                lhs.overlay === rhs.overlay && lhs.overlayOpacity == rhs.overlayOpacity
        }
    }

    weak var viewport: ARView?
    private var photograph: (owner: UUID, value: Photograph)?

    func show(_ photograph: Photograph, from owner: UUID) {
        self.photograph = (owner, photograph)
    }

    func clearPhotograph(from owner: UUID) {
        if photograph?.owner == owner { photograph = nil }
    }

    func capture(photography: PhotoBackground) async -> ProjectPreviewSnapshot? {
        if photography.showsPreview {
            let editingDepth = photography.photo?.depth != nil && photography.depthTools.isEditing
            if let photograph = photograph?.value, photograph.sourceID == photography.photoSourceRevision,
               photograph.isDepthEditing == editingDepth {
                return ProjectPreviewSnapshot(capturing: photograph.image, source: photograph.source,
                                              overlay: photograph.overlay, overlayOpacity: photograph.overlayOpacity)
            }
            // The new canvas shows its source image before a matching frame is registered.
            guard let image = photography.previewPhoto?.color else { return nil }
            return ProjectPreviewSnapshot(capturing: image, source: .photography)
        }
        guard let viewport, viewport.window != nil, !viewport.isHiddenOrHasHiddenAncestor,
              viewport.bounds.width > 0, viewport.bounds.height > 0,
              let image = await Self.currentViewportImage(from: viewport) else { return nil }
        return ProjectPreviewSnapshot(capturing: image, source: .viewport)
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
