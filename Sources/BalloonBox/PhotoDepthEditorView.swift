import Observation
import SwiftUI

struct PhotoDepthEditorView: View {
    private enum DisplayMode {
        case original, overlay, occlusion

        var accessibilityLabel: String {
            switch self {
            case .original: "原始照片"
            case .overlay: "照片及深度叠加"
            case .occlusion: "实时遮挡预览"
            }
        }
    }

    private enum Tool {
        case sample, paint, restore
    }

    private struct Sample {
        let point: SIMD2<Float>
        let value: Float
    }

    let photo: FixedCameraPhoto
    let photoID: UUID
    let photography: PhotoBackground
    let renderOcclusion: @MainActor () async throws -> CGImage
    let showOcclusion: () -> Void

    @State private var displayMode = DisplayMode.overlay
    @State private var tool = Tool.sample
    @State private var sample: Sample?
    @State private var rejectedSample = false
    @State private var brushDiameter = 6.0
    @State private var pointer: CGPoint?
    @State private var overlay: CGImage?
    @State private var overlayRevision: UUID?
    @State private var occlusionImage: CGImage?
    @State private var occlusionError: String?
    @State private var strokeActive = false
    @GestureState private var gestureActive = false

    private var brush: PhotoDepthBrush? {
        let radius = Float(brushDiameter / 200)
        switch tool {
        case .sample:
            return nil
        case .paint:
            return sample.map { .paint(value: $0.value, radius: radius) }
        case .restore:
            return .restore(radius: radius)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            canvas
            Divider()
            controls
        }
        .task(id: displayMode) {
            switch displayMode {
            case .original: break
            case .overlay: await updateOverlay()
            case .occlusion: await updateOcclusion()
            }
        }
        .onChange(of: gestureActive) {
            if !gestureActive { finishStroke() }
        }
        .onDisappear(perform: finishStroke)
    }

    private var canvas: some View {
        GeometryReader { geometry in
            let ratio = min(geometry.size.width / CGFloat(photo.color.width),
                            geometry.size.height / CGFloat(photo.color.height))
            let size = CGSize(width: CGFloat(photo.color.width) * ratio, height: CGFloat(photo.color.height) * ratio)
            let image = ZStack(alignment: .topLeading) {
                Image(decorative: displayMode == .occlusion ? occlusionImage ?? photo.color : photo.color, scale: 1)
                    .resizable()
                    .allowedDynamicRange(photography.isHDREnabled ? .high : .standard)
                    .frame(width: size.width, height: size.height)
                if displayMode == .overlay, let overlay {
                    Image(decorative: overlay, scale: 1)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: size.width, height: size.height)
                        .opacity(0.7)
                }
                if let sample {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 2)
                        .position(x: CGFloat(sample.point.x) * size.width, y: CGFloat(sample.point.y) * size.height)
                }
                if let pointer, brush != nil {
                    let diameter = min(size.width, size.height) * brushDiameter / 100
                    Circle()
                        .strokeBorder(.white, lineWidth: 1.5)
                        .frame(width: diameter, height: diameter)
                        .shadow(color: .black, radius: 2)
                        .position(pointer)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())

            Group {
                if tool == .sample {
                    image.gesture(SpatialTapGesture().onEnded { event in
                        takeSample(at: event.location, in: size)
                    })
                } else {
                    image.gesture(paintStroke(in: size))
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): pointer = location
                case .ended: pointer = nil
                }
            }
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .background(.black)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(displayMode.accessibilityLabel)
        .accessibilityHint(toolInstruction)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("显示", selection: $displayMode) {
                    Text("原照片").tag(DisplayMode.original)
                    Text("深度叠加").tag(DisplayMode.overlay)
                    if photography.depthScale != nil { Text("遮挡").tag(DisplayMode.occlusion) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button(photography.depthScale == nil ? "返回并对齐深度" : "完成编辑") {
                    finishStroke()
                    showOcclusion()
                }
                .help(photography.depthScale == nil
                    ? "先在摄影预览中对齐相对深度，再查看实际遮挡。"
                    : "回到摄影预览，查看编辑后的实际遮挡。")
            }
            HStack {
                Picker("深度编辑工具", selection: $tool) {
                    Text("取样").tag(Tool.sample)
                    Text("涂写深度").tag(Tool.paint)
                        .disabled(sample == nil)
                    Text("恢复原深度").tag(Tool.restore)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button("撤销一笔", systemImage: "arrow.uturn.backward") {
                    finishStroke()
                    photography.undoDepthStroke()
                }
                .disabled(strokeActive || !photography.canUndoDepthStroke)
                .keyboardShortcut("z", modifiers: .command)
            }
            HStack(spacing: 8) {
                Slider(value: $brushDiameter, in: 1...20, step: 1) {
                    Text("笔刷直径")
                }
                .frame(maxWidth: 200)
                .accessibilityValue("\(Int(brushDiameter))%")
                .help("直径占照片短边的百分比。")
                Text("\(Int(brushDiameter))%")
                    .monospacedDigit()
                    .accessibilityHidden(true)
                Spacer()
                if let sample {
                    Text(sampleLabel(sample))
                        .monospacedDigit()
                }
            }
            HStack {
                Text((displayMode == .occlusion ? occlusionError : nil) ?? toolInstruction)
                    .foregroundStyle(.secondary)
                Spacer()
                if displayMode == .overlay { depthLegend }
                if displayMode == .occlusion, occlusionImage == nil, occlusionError == nil {
                    ProgressView("正在生成遮挡预览…").controlSize(.small)
                }
            }
        }
        .font(.callout)
        .padding(12)
    }

    private var depthLegend: some View {
        HStack(spacing: 4) {
            Text("近")
            Capsule()
                .fill(LinearGradient(colors: [.orange, .cyan], startPoint: .leading, endPoint: .trailing))
                .frame(width: 36, height: 6)
            Text("远")
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("橙色较近，蓝色较远，未着色处缺少有效深度")
        .help("橙色较近，蓝色较远，未着色处缺少有效深度。")
    }

    private var toolInstruction: String {
        switch tool {
        case .sample:
            return rejectedSample ? "此处没有有效深度，请换一处取样。" : "点选深度可靠的表面，采样后可涂写到其他区域。"
        case .paint:
            return "在需要修正的区域拖动，写入采样的深度。"
        case .restore:
            return "拖过需要恢复的区域，取回照片原有的深度。"
        }
    }

    private func sampleLabel(_ sample: Sample) -> String {
        if let scale = photography.depthScale {
            let metres = (Double(sample.value) * Double(scale)).formatted(.number.precision(.significantDigits(1...5)))
            return "取样深度 \(metres)米"
        }
        let value = sample.value.formatted(.number.precision(.significantDigits(1...5)))
        return "取样深度 \(value)（相对值）"
    }

    private func normalized(_ point: CGPoint, in size: CGSize) -> SIMD2<Float>? {
        guard size.width > 0, size.height > 0 else { return nil }
        return [clamp(Float(point.x / size.width)), clamp(Float(point.y / size.height))]
    }

    private func clamp(_ value: Float) -> Float {
        min(Float(1).nextDown, max(0, value))
    }

    private func takeSample(at location: CGPoint, in size: CGSize) {
        guard photography.photoSourceRevision == photoID, let point = normalized(location, in: size) else { return }
        guard let value = photography.sampleEditedDepth(at: point) else {
            rejectedSample = true
            return
        }
        sample = Sample(point: point, value: value)
        rejectedSample = false
        tool = .paint
    }

    private func paintStroke(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { event in continueStroke(event, in: size) }
            .onEnded { event in
                if strokeActive, photography.photoSourceRevision == photoID,
                   let point = normalized(event.location, in: size) {
                    photography.moveDepthStroke(to: point)
                }
                finishStroke()
            }
    }

    private func continueStroke(_ event: DragGesture.Value, in size: CGSize) {
        guard photography.photoSourceRevision == photoID,
              let brush, let point = normalized(event.location, in: size) else { return }
        if !strokeActive, let start = normalized(event.startLocation, in: size) {
            strokeActive = photography.beginDepthStroke(brush, at: start)
        }
        if strokeActive { photography.moveDepthStroke(to: point) }
    }

    private func finishStroke() {
        guard strokeActive else { return }
        strokeActive = false
        if photography.photoSourceRevision == photoID { photography.finishDepthStroke() }
    }

    private func updateOverlay() async {
        guard displayMode == .overlay, let source = photo.depth else { return }
        for await revision in Observations({ photography.depthEditRevision }) {
            guard !Task.isCancelled, photography.photoSourceRevision == photoID else { return }
            guard revision != overlayRevision, let depth = photography.compositingDepth?.map else { continue }
            let rendering = Task.detached(priority: .userInitiated) {
                depth.depthOverlay(reference: source)
            }
            let image = await withTaskCancellationHandler {
                await rendering.value
            } onCancel: {
                rendering.cancel()
            }
            guard !Task.isCancelled, photography.photoSourceRevision == photoID else { return }
            overlay = image
            overlayRevision = revision
        }
    }

    private func updateOcclusion() async {
        guard photography.depthScale != nil else { return }
        occlusionImage = nil
        occlusionError = nil
        // Each render reads the latest depth map. Observation coalesces edits
        // made while a frame is in flight so only one preview renders at a time.
        for await _ in Observations({ (photography.depthEditRevision, photography.revision) }) {
            guard !Task.isCancelled, photography.photoSourceRevision == photoID else { return }
            do {
                let image = try await renderOcclusion()
                guard !Task.isCancelled, photography.photoSourceRevision == photoID else { return }
                occlusionImage = image
                occlusionError = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, photography.photoSourceRevision == photoID else { return }
                occlusionError = error.localizedDescription
            }
        }
    }
}
