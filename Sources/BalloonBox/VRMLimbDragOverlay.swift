import SwiftUI
import simd

struct VRMLimbDragOverlay: View {
    private struct ActiveDrag {
        let action: VRMLimbPoseAction
        let solver: VRMLimbPose.Drag
        let handle: VRMLimbPose.Handle
        let solution: VRMLimbPose.Solution?
        let bendOffset: SIMD2<Double>
        let endpointOffset: SIMD2<Double>
    }

    let scene: SceneState
    let snapshot: VRMLimbPose.Snapshot
    let camera: PhotoCameraGeometry
    let width: CGFloat
    let height: CGFloat

    @State private var activeDrag: ActiveDrag?
    @State private var cancelledDrag = false
    @GestureState private var pointerDown = false
    @Environment(\.appearsActive) private var windowActive

    private var canvas: SIMD2<Double> { [Double(width), Double(height)] }

    var body: some View {
        let bend = activeDrag?.solution?.bend ?? snapshot.chain.bend.position
        let endpoint = activeDrag?.solution?.endpoint ?? snapshot.chain.endpoint.position
        let rootPoint = VRMLimbPose.project(snapshot.chain.root.position, camera: camera, canvas: canvas)
        let bendPoint = VRMLimbPose.project(bend, camera: camera, canvas: canvas)
        let endpointPoint = VRMLimbPose.project(endpoint, camera: camera, canvas: canvas)
        let offsets = activeDrag.map { ($0.bendOffset, $0.endpointOffset) }
            ?? displayOffsets(bend: bendPoint, endpoint: endpointPoint)
        let bendDisplayPoint = bendPoint.map { $0 + offsets.0 }
        let endpointDisplayPoint = endpointPoint.map { $0 + offsets.1 }

        ZStack(alignment: .topLeading) {
            if let activeDrag, let rootPoint, let bendPoint, let endpointPoint {
                Path { path in
                    path.move(to: point(rootPoint))
                    path.addLine(to: point(bendPoint))
                    path.addLine(to: point(endpointPoint))
                }
                .stroke(activeDrag.solution?.isClamped == true ? Color.orange : Color.cyan,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .allowsHitTesting(false)

                jointMarker(at: rootPoint, radius: 5, color: .white)
                    .allowsHitTesting(false)
            }

            if snapshot.limb.isLeg, let bendPoint, let bendDisplayPoint,
               activeDrag != nil || isInside(bendPoint) {
                offsetLeader(from: bendPoint, to: bendDisplayPoint)
                if snapshot.chain.canMoveBend {
                    limbHandle(at: bendDisplayPoint, kind: .bend, radius: 10)
                } else {
                    jointMarker(at: bendDisplayPoint, radius: 9, color: .yellow)
                        .allowsHitTesting(false)
                }
            }

            if let endpointPoint, let endpointDisplayPoint,
               activeDrag != nil || isInside(endpointPoint) {
                offsetLeader(from: endpointPoint, to: endpointDisplayPoint)
                limbHandle(at: endpointDisplayPoint, kind: .endpoint, radius: 12)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .coordinateSpace(name: "vrmLimbPhotoCanvas")
        .onChange(of: snapshot.revision) { interruptDrag() }
        .onChange(of: canvas) { interruptDrag() }
        .onChange(of: windowActive) { _, active in if !active { interruptDrag() } }
        .onChange(of: pointerDown) { _, down in
            if !down {
                interruptDrag()
                cancelledDrag = false
            }
        }
        .onDisappear { interruptDrag() }
    }

    private func limbHandle(at location: SIMD2<Double>, kind: VRMLimbPose.Handle, radius: CGFloat) -> some View {
        Circle()
            .fill(handleColor(kind: kind))
            .overlay(Circle().stroke(Color.black.opacity(0.8), lineWidth: 2))
            .frame(width: radius * 2, height: radius * 2)
            .contentShape(Circle())
            .position(point(location))
            .gesture(dragGesture(for: kind))
            .accessibilityLabel(kind == .bend ? "拖动膝部" : (snapshot.limb.isLeg ? "拖动脚部" : "拖动手腕"))
    }

    private func dragGesture(for handle: VRMLimbPose.Handle) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("vrmLimbPhotoCanvas"))
            .updating($pointerDown) { _, active, _ in active = true }
            .onChanged { value in update(translation: value.translation, handle: handle) }
            .onEnded { value in finish(translation: value.translation, handle: handle) }
    }

    private func update(translation: CGSize, handle: VRMLimbPose.Handle) {
        guard !cancelledDrag else { return }
        let current: ActiveDrag
        if let activeDrag {
            current = activeDrag
        } else {
            guard windowActive,
                  let solver = VRMLimbPose.Drag(snapshot: snapshot, camera: camera, handle: handle),
                  let action = VRMLimbPoseAction(scene: scene, snapshot: snapshot, handle: handle,
                                                 onInterrupt: interruptDrag) else { return }
            let initialBend = VRMLimbPose.project(snapshot.chain.bend.position, camera: camera, canvas: canvas)
            let initialEndpoint = VRMLimbPose.project(snapshot.chain.endpoint.position, camera: camera, canvas: canvas)
            let offsets = displayOffsets(bend: initialBend, endpoint: initialEndpoint)
            current = ActiveDrag(action: action, solver: solver, handle: handle, solution: nil,
                                 bendOffset: offsets.0, endpointOffset: offsets.1)
        }
        guard current.handle == handle else { return }
        let solution = current.solver.solution(
            translation: SIMD2<Double>(Double(translation.width), Double(translation.height)), canvas: canvas
        )
        activeDrag = ActiveDrag(action: current.action, solver: current.solver,
                                handle: current.handle, solution: solution,
                                bendOffset: current.bendOffset, endpointOffset: current.endpointOffset)
    }

    private func finish(translation: CGSize, handle: VRMLimbPose.Handle) {
        let current = activeDrag
        activeDrag = nil
        defer { cancelledDrag = false }
        guard let current else { return }
        guard !cancelledDrag, windowActive, current.handle == handle,
              let solution = current.solver.solution(
                translation: SIMD2<Double>(Double(translation.width), Double(translation.height)), canvas: canvas
              ) else {
            current.action.cancel()
            return
        }
        current.action.commit(solution)
    }

    private func interruptDrag() {
        guard let current = activeDrag else { return }
        activeDrag = nil
        cancelledDrag = true
        current.action.cancel()
    }

    private func separationOffsets(bend: SIMD2<Double>?, endpoint: SIMD2<Double>?) -> (SIMD2<Double>, SIMD2<Double>) {
        guard snapshot.limb.isLeg, let bend, let endpoint else { return (.zero, .zero) }
        let radiusSum = 22.0
        guard simd_distance(bend, endpoint) < radiusSum + 4 else {
            return (.zero, .zero)
        }
        let difference = endpoint - bend
        let direction: SIMD2<Double>
        if simd_length_squared(difference) > 0.0001 {
            direction = simd_normalize(SIMD2(-difference.y, difference.x))
        } else {
            direction = [0, 1]
        }
        let offset = direction * 13
        return (-offset, offset)
    }

    private func offsetLeader(from anchor: SIMD2<Double>, to display: SIMD2<Double>) -> some View {
        Path { path in
            path.move(to: point(anchor))
            path.addLine(to: point(display))
        }
        .stroke(Color.white.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        .allowsHitTesting(false)
    }

    private func isInside(_ point: SIMD2<Double>) -> Bool {
        point.x >= 0 && point.y >= 0 && point.x <= Double(width) && point.y <= Double(height)
    }

    private func displayOffsets(bend: SIMD2<Double>?, endpoint: SIMD2<Double>?) -> (SIMD2<Double>, SIMD2<Double>) {
        let separation = separationOffsets(bend: bend, endpoint: endpoint)
        func visibleOffset(_ anchor: SIMD2<Double>?, _ offset: SIMD2<Double>, radius: Double) -> SIMD2<Double> {
            guard let anchor else { return .zero }
            let margin = simd_min(canvas / 2, SIMD2(repeating: radius))
            return simd_min(simd_max(anchor + offset, margin), canvas - margin) - anchor
        }
        return (visibleOffset(bend, separation.0, radius: 10), visibleOffset(endpoint, separation.1, radius: 12))
    }

    private func handleColor(kind: VRMLimbPose.Handle) -> Color {
        if activeDrag?.handle == kind {
            return activeDrag?.solution?.isClamped == true ? .orange : .cyan
        }
        return kind == .bend ? .yellow : .white
    }

    private func point(_ value: SIMD2<Double>) -> CGPoint {
        CGPoint(x: value.x, y: value.y)
    }

    private func jointMarker(at value: SIMD2<Double>, radius: CGFloat, color: Color) -> some View {
        Circle()
            .fill(color)
            .overlay(Circle().stroke(Color.black.opacity(0.75), lineWidth: 1.5))
            .frame(width: radius * 2, height: radius * 2)
            .position(point(value))
    }
}

/// During a drag only the projected handle moves. The real joints are published on release.
@MainActor
final class VRMLimbPoseAction {
    private let scene: SceneState
    private let snapshot: VRMLimbPose.Snapshot
    private let token: UUID?
    private var ended = false

    init?(scene: SceneState, snapshot: VRMLimbPose.Snapshot, handle: VRMLimbPose.Handle,
          onInterrupt: (() -> Void)? = nil) {
        guard scene.vrm.selectedPoseLimb == snapshot.limb, scene.vrm.subject?.id == snapshot.subjectID,
              scene.vrm.revision == snapshot.revision,
              handle == .endpoint || (snapshot.limb.isLeg && snapshot.chain.canMoveBend) else { return nil }
        let joint = handle == .bend ? "膝盖" : (snapshot.limb.isLeg ? "脚踝" : "手腕")
        let side = (snapshot.limb == .leftLeg || snapshot.limb == .leftArm) ? "左" : "右"
        let token = scene.sceneHistory?.begin("拖动" + side + joint, onInterrupt: onInterrupt)
        guard scene.sceneHistory == nil || token != nil else { return nil }
        self.scene = scene
        self.snapshot = snapshot
        self.token = token
    }

    func cancel() {
        guard !ended else { return }
        ended = true
        scene.sceneHistory?.end(token, changed: false)
    }

    @discardableResult
    func commit(_ solution: VRMLimbPose.Solution) -> Bool {
        guard !ended else { return false }
        ended = true
        let history = scene.sceneHistory
        guard history?.owns(token) ?? true else { return false }
        let before = scene.vrm.subject?.edit.angles
        let applied = scene.vrm.selectedPoseLimb == snapshot.limb && scene.vrm.applyLimbPose(snapshot, solution: solution)
        let changed = applied && before != scene.vrm.subject?.edit.angles
        let recorded = history?.end(token, changed: changed) ?? true
        return changed && recorded
    }
}
