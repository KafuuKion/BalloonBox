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
        case sample, paint, restore, gradient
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
    @State private var gradientStart: Sample?
    @State private var gradientEnd: Sample?
    @State private var gradientMessage: String?
    @State private var brushDiameter = 6.0
    @State private var edgeSoftness = 0.0
    @State private var preservesGradient = false
    @State private var selection: PhotoDepthSelection?
    @State private var draftVertices: [SIMD2<Float>]?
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
        case .sample, .gradient:
            return nil
        case .paint:
            return sample.map { .paint(value: $0.value, radius: radius) }
        case .restore:
            return .restore(radius: radius)
        }
    }

    private var gradient: PhotoDepthGradient? {
        guard let gradientStart, let gradientEnd else { return nil }
        return PhotoDepthGradient(start: gradientStart.point, startDepth: gradientStart.value,
                                  end: gradientEnd.point, endDepth: gradientEnd.value)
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
                selectionOutline(in: size)
                if tool == .gradient {
                    gradientGuide(in: size)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else if let sample {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 2)
                        .position(x: CGFloat(sample.point.x) * size.width, y: CGFloat(sample.point.y) * size.height)
                }
                if let pointer, brush != nil, draftVertices == nil {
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
                if draftVertices != nil {
                    image.gesture(SpatialTapGesture().onEnded { event in
                        addSelectionVertex(at: event.location, in: size)
                    })
                } else if tool == .sample {
                    image.gesture(SpatialTapGesture().onEnded { event in
                        takeSample(at: event.location, in: size)
                    })
                } else if tool == .gradient {
                    image.gesture(SpatialTapGesture().onEnded { event in
                        takeGradientSample(at: event.location, in: size)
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

    private func gradientGuide(in size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            if let gradientStart {
                let start = CGPoint(x: CGFloat(gradientStart.point.x) * size.width,
                                    y: CGFloat(gradientStart.point.y) * size.height)
                if let gradientEnd {
                    let end = CGPoint(x: CGFloat(gradientEnd.point.x) * size.width,
                                      y: CGFloat(gradientEnd.point.y) * size.height)
                    let line = Path { $0.addLines([start, end]) }
                    line.stroke(.black, lineWidth: 3)
                    line.stroke(.yellow, lineWidth: 1.5)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.yellow)
                        .shadow(color: .black, radius: 2)
                        .rotationEffect(.radians(atan2(end.y - start.y, end.x - start.x)))
                        .position(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                    gradientMarker(2, at: end)
                }
                gradientMarker(1, at: start)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func gradientMarker(_ number: Int, at point: CGPoint) -> some View {
        Text("\(number)")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: 16, height: 16)
            .background(.yellow, in: Circle())
            .overlay { Circle().strokeBorder(.black, lineWidth: 1) }
            .position(point)
    }

    @ViewBuilder
    private func selectionOutline(in size: CGSize) -> some View {
        if let vertices = draftVertices ?? selection?.points, !vertices.isEmpty {
            Canvas { context, _ in
                let points = vertices.map { CGPoint(x: CGFloat($0.x) * size.width, y: CGFloat($0.y) * size.height) }
                var outline = Path()
                outline.addLines(points)
                if draftVertices == nil { outline.closeSubpath() }
                context.stroke(outline, with: .color(.black.opacity(0.8)), lineWidth: 3)
                context.stroke(outline, with: .color(.white), style: StrokeStyle(
                    lineWidth: 1.5, dash: draftVertices == nil ? [5, 4] : []
                ))
                if draftVertices != nil {
                    for point in points {
                        let marker = Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                        context.fill(marker, with: .color(.white))
                        context.stroke(marker, with: .color(.black), lineWidth: 1)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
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
                    Text("两点渐变").tag(Tool.gradient)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(draftVertices != nil)
                Spacer()
                Button("撤销一笔", systemImage: "arrow.uturn.backward") {
                    finishStroke()
                    photography.undoDepthStroke()
                    gradientMessage = nil
                }
                .disabled(strokeActive || !photography.canUndoDepthStroke)
                .keyboardShortcut("z", modifiers: .command)
            }
            selectionControls
            if tool == .gradient { gradientControls }
            HStack(spacing: 8) {
                Slider(value: $brushDiameter, in: 1...20, step: 1) {
                    Text("笔刷直径")
                }
                .frame(maxWidth: 200)
                .accessibilityValue("\(Int(brushDiameter))%")
                .help(tool == .gradient ? "笔刷半径与柔化百分比共同决定渐变的边缘过渡宽度。"
                                        : "直径占照片短边的百分比。")
                Text("\(Int(brushDiameter))%")
                    .monospacedDigit()
                    .accessibilityHidden(true)
                Spacer()
                if tool != .gradient, let sample {
                    Text("取样深度 \(depthDescription(sample))")
                        .monospacedDigit()
                }
            }
            .disabled(draftVertices != nil)
            HStack(spacing: 8) {
                Slider(value: $edgeSoftness, in: 0...100, step: 1) {
                    Text("边缘柔化")
                }
                .frame(maxWidth: 200)
                .accessibilityValue("\(Int(edgeSoftness))%")
                .help("让深度在笔刷和选区的边缘向内过渡。")
                Text("\(Int(edgeSoftness))%")
                    .monospacedDigit()
                    .accessibilityHidden(true)
                Spacer()
                Toggle("保留深度起伏", isOn: $preservesGradient)
                    .disabled(tool != .paint)
                    .help("涂写时保留局部深度差异，同时移向取样深度。")
            }
            .disabled(draftVertices != nil)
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

    private var selectionControls: some View {
        HStack {
            if let vertices = draftVertices {
                let candidate = PhotoDepthSelection(points: vertices)
                Button("完成选区") {
                    guard let candidate else { return }
                    selection = candidate
                    draftVertices = nil
                }
                .disabled(candidate == nil)
                Button("取消绘制") { draftVertices = nil }
                Spacer()
                Text("正在绘制选区 · \(vertices.count)个顶点")
                    .foregroundStyle(.secondary)
            } else {
                Button(selection == nil ? "绘制选区" : "重绘选区", systemImage: "lasso") {
                    finishStroke()
                    gradientMessage = nil
                    draftVertices = []
                }
                .help("在照片中依次点选顶点，限定深度涂写、恢复和渐变的范围。")
                if selection != nil {
                    Button("清除选区") {
                        selection = nil
                        gradientMessage = nil
                    }
                    Spacer()
                    Text("选区已启用")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var gradientControls: some View {
        HStack(spacing: 8) {
            Button("重选取样点", action: resetGradient)
                .disabled(gradientStart == nil)
            Button("应用渐变", action: applyGradient)
                .disabled(selection == nil || gradient == nil)
            Spacer()
            if let gradientStart {
                Text(gradientEnd.map { "\(depthDescription(gradientStart)) → \(depthDescription($0))" }
                     ?? depthDescription(gradientStart))
                    .monospacedDigit()
            }
        }
        .disabled(draftVertices != nil)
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
        if let vertices = draftVertices {
            if vertices.count >= 3, PhotoDepthSelection(points: vertices) == nil {
                return "请点选能围成一个区域的顶点。"
            }
            return "在照片上依次点选至少3个顶点，再点「完成选区」。"
        }
        switch tool {
        case .sample:
            return rejectedSample ? "此处没有有效深度，请换一处取样。" : "点选深度可靠的表面，采样后可涂写到其他区域。"
        case .paint:
            return "在需要修正的区域拖动，写入采样的深度。"
        case .restore:
            return "拖过需要恢复的区域，取回照片原有的深度。"
        case .gradient:
            if let gradientMessage { return gradientMessage }
            if selection == nil { return "应用渐变前须先绘制选区。可在照片任意位置取样。" }
            if gradientEnd != nil { return "确认两点的方向和深度后，点「应用渐变」。" }
            if gradientStart != nil { return "点选渐变终点，取样该处深度。" }
            return "点选渐变起点，取样该处深度。"
        }
    }

    private func depthDescription(_ sample: Sample) -> String {
        if let scale = photography.depthScale {
            let metres = (Double(sample.value) * Double(scale)).formatted(.number.precision(.significantDigits(1...5)))
            return "\(metres)米"
        }
        let value = sample.value.formatted(.number.precision(.significantDigits(1...5)))
        return "\(value)（相对值）"
    }

    private func takeGradientSample(at location: CGPoint, in size: CGSize) {
        guard gradientEnd == nil, photography.photoSourceRevision == photoID,
              let point = normalized(location, in: size) else { return }
        guard let value = photography.sampleEditedDepth(at: point) else {
            gradientMessage = "此处没有有效深度，请换一处取样。"
            return
        }
        let picked = Sample(point: point, value: value)
        if let gradientStart {
            guard let map = photo.depth, map.sampleCoordinate(at: gradientStart.point) != map.sampleCoordinate(at: picked.point),
                  PhotoDepthGradient(start: gradientStart.point, startDepth: gradientStart.value,
                                     end: picked.point, endDepth: picked.value) != nil else {
                gradientMessage = "请点选与起点分开的渐变终点。"
                return
            }
            gradientEnd = picked
        } else {
            gradientStart = picked
        }
        gradientMessage = nil
    }

    private func resetGradient() {
        gradientStart = nil
        gradientEnd = nil
        gradientMessage = nil
    }

    private func applyGradient() {
        guard draftVertices == nil, photography.photoSourceRevision == photoID, let selection, let gradient else { return }
        finishStroke()
        let feather = Float(brushDiameter / 200) * Float(edgeSoftness / 100)
        guard photography.fillDepthGradient(gradient, selection: selection, feather: feather) else {
            gradientMessage = "选区内没有可应用的深度变化。"
            return
        }
        resetGradient()
        gradientMessage = "渐变已应用，可撤销一笔。"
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

    private func addSelectionVertex(at location: CGPoint, in size: CGSize) {
        guard photography.photoSourceRevision == photoID, let point = normalized(location, in: size),
              draftVertices?.last != point else { return }
        draftVertices?.append(point)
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
        guard draftVertices == nil, photography.photoSourceRevision == photoID,
              let brush, let point = normalized(event.location, in: size) else { return }
        if !strokeActive, let start = normalized(event.startLocation, in: size) {
            let edge = PhotoDepthBrushEdge(softness: Float(edgeSoftness / 100), preservesGradient: preservesGradient)
            strokeActive = photography.beginDepthStroke(brush, at: start, selection: selection, edge: edge)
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
