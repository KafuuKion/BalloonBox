#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import QuartzCore

/// Which photography frame the preview pane shows, and the object pose each frame was rendered
/// from. Only `--onscreen-frame-rate --photo` installs it; the shipped app has no probe.
///
/// Frames are tagged with `SceneState.objectPoseRevision` read when their render request is made.
/// A frame counts as shown when the pane's body hands a different frame (or the bare photo) to SwiftUI;
/// the pane's Metal layer presents it with that run-loop turn's commit (BB-D28).
@MainActor
final class PhotoPreviewProbe {
    enum Kind: String, Codable {
        /// A lightweight drag frame from `renderObjectDrag`, also when retained after release.
        case drag
        /// A drag-pipeline frame of the released pose, shown after a release (or an early grab) until the next frame.
        case quick
        /// The sharp composite a lens render shows before its depth of field is ready.
        case lensInput
        /// A finished editing (or full-size) frame.
        case complete
    }

    struct Tag {
        let pose: Int
        let kind: Kind
        let width: Int
        let height: Int
    }

    struct Shown {
        let time: Double
        let tag: Tag?
    }

    struct Render {
        let kind: Kind
        let pose: Int
        let requested: Double
        /// Main-thread time spent preparing the request (copying the scene into a render request).
        let prepareSeconds: Double
        var ready: Double?
        var accepted = false
    }

    static var active: PhotoPreviewProbe?

    private var tags: [ObjectIdentifier: Tag] = [:]
    private var lastImage: ObjectIdentifier?
    private(set) var shown: [Shown] = []
    private(set) var renders: [Render] = []
    private(set) var bodyEvaluations = 0

    var lastShown: Shown? { shown.last }

    /// A render request was made from the scene at `pose`. Returns its index for `finished`.
    func requested(_ kind: Kind, pose: Int, at time: Double, prepareSeconds: Double) -> Int {
        renders.append(Render(kind: kind, pose: pose, requested: time, prepareSeconds: prepareSeconds))
        return renders.count - 1
    }

    /// The render finished. `frames` were delivered for presentation when `accepted`.
    func finished(_ index: Int, frames: [PhotoFrameImage], accepted: Bool, kind: Kind? = nil) {
        guard renders.indices.contains(index) else { return }
        renders[index].ready = CACurrentMediaTime()
        renders[index].accepted = renders[index].accepted || accepted
        guard accepted else { return }
        let render = renders[index]
        for frame in frames {
            tags[ObjectIdentifier(frame)] = Tag(pose: render.pose, kind: kind ?? render.kind,
                                                width: frame.width, height: frame.height)
        }
    }

    /// The pane's body evaluated with this frame, or with the bare photo (a CGImage).
    func evaluated(_ content: AnyObject) {
        bodyEvaluations += 1
        let id = ObjectIdentifier(content)
        guard id != lastImage else { return }
        lastImage = id
        shown.append(Shown(time: CACurrentMediaTime(), tag: tags[id]))
    }
}
#endif
