import SwiftUI

struct VRMArmDragOverlay: View {
    private struct ActiveDrag {
        let snapshot: VRMArmPose.Snapshot
        let solver: VRMArmPose.Drag
        let solution: VRMArmPose.Solution?
    }

    let snapshot: VRMArmPose.Snapshot
    let camera: PhotoCameraGeometry
    let width: CGFloat
    let height: CGFloat
    let apply: @MainActor (VRMArmPose.Snapshot, VRMArmPose.Solution) -> Void

    @State private var activeDrag: ActiveDrag?
    @State private var cancelledDrag = false

    private var canvas: SIMD2<Double> { [Double(width), Double(height)] }

    var body: some View {
        let wrist = activeDrag?.solution?.wrist ?? snapshot.chain.wrist
        let shoulderPoint = VRMArmPose.project(snapshot.chain.shoulder.position, camera: camera, canvas: canvas)
        let elbow = activeDrag?.solution?.elbow ?? snapshot.chain.elbow.position
        let elbowPoint = VRMArmPose.project(elbow, camera: camera, canvas: canvas)
        let wristPoint = VRMArmPose.project(wrist, camera: camera, canvas: canvas)

        ZStack(alignment: .topLeading) {
            if let activeDrag, let shoulderPoint, let elbowPoint, let wristPoint {
                Path { path in
                    path.move(to: point(shoulderPoint))
                    path.addLine(to: point(elbowPoint))
                    path.addLine(to: point(wristPoint))
                }
                .stroke(activeDrag.solution?.isClamped == true ? Color.orange : Color.cyan,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .allowsHitTesting(false)

                jointMarker(at: shoulderPoint, radius: 5, color: .white)
                    .allowsHitTesting(false)
                jointMarker(at: elbowPoint, radius: 5, color: .cyan)
                    .allowsHitTesting(false)
            }

            if let wristPoint, (activeDrag != nil || ((0...Double(width)).contains(wristPoint.x) &&
                                                      (0...Double(height)).contains(wristPoint.y))) {
                Circle()
                    .fill(activeDrag?.solution?.isClamped == true ? Color.orange : Color.white)
                    .overlay(Circle().stroke(Color.black.opacity(0.75), lineWidth: 2))
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
                    .position(point(wristPoint))
                    .gesture(dragGesture)
                    .accessibilityLabel("拖动手腕")
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .coordinateSpace(name: "vrmArmPhotoCanvas")
        .onChange(of: snapshot.revision) {
            if activeDrag != nil { cancelledDrag = true }
            activeDrag = nil
        }
        .onDisappear { activeDrag = nil }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("vrmArmPhotoCanvas"))
            .onChanged { value in update(translation: value.translation) }
            .onEnded { value in finish(translation: value.translation) }
    }

    private func update(translation: CGSize) {
        guard !cancelledDrag else { return }
        let current: ActiveDrag
        if let activeDrag {
            current = activeDrag
        } else {
            guard let solver = VRMArmPose.Drag(snapshot: snapshot, camera: camera) else { return }
            current = ActiveDrag(snapshot: snapshot, solver: solver, solution: nil)
        }
        let shift = SIMD2<Double>(Double(translation.width), Double(translation.height))
        let solution = current.solver.solution(translation: shift, canvas: canvas)
        activeDrag = ActiveDrag(snapshot: current.snapshot, solver: current.solver, solution: solution)
    }

    private func finish(translation: CGSize) {
        cancelledDrag = false
        let current = activeDrag
        activeDrag = nil
        guard let current,
              let solution = current.solver.solution(
                translation: SIMD2<Double>(Double(translation.width), Double(translation.height)), canvas: canvas
              ) else { return }
        apply(current.snapshot, solution)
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
