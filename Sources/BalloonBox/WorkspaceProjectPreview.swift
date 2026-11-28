import AppKit
import RealityKit

@MainActor
final class WorkspaceProjectPreview {
    struct Photograph {
        let image: CGImage
        let source: ProjectPreviewSnapshot.Source
    }

    weak var viewport: ARView?
    var photograph: Photograph?

    func capture(prefersPhotography: Bool) async -> ProjectPreviewSnapshot? {
        if prefersPhotography, let photograph {
            return ProjectPreviewSnapshot(capturing: photograph.image, source: photograph.source)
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
