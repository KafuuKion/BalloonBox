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
        case sample, paint, restore, gradient, soften
    }

    private enum SelectionTool {
        case lasso, polygon
    }

    private static let canvasSpace = "photoDepthCanvas"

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
    @State private var softenWidth = 3.0
    @State private var softenMessage: String?
    @State private var brushDiameter = 6.0
    @State private var edgeSoftness = 0.0
    @State private var preservesGradient = false
    @State private var selectionTool = SelectionTool.lasso
    @State private var selectionHistory = PhotoDepthSelectionHistory()
    @State private var draftVertices: [SIMD2<Float>]?
    @State private var isDrawingLasso = false
    @State private var lassoDraft: PhotoDepthLasso?
    @State private var lassoNeedsArea = false
    @State private var pointer: CGPoint?
    @State private var overlay: CGImage?
    @State private var overlayRevision: UUID?
    @State private var occlusionImage: CGImage?
    @State private var occlusionError: String?
    @State private var strokeActive = false
    @GestureState private var gestureActive = false
    @GestureState private var lassoGestureActive = false

    private var selection: PhotoDepthSelection? { selectionHistory.current }
    private var isDrawingSelection: Bool { draftVertices != nil || isDrawingLasso }

    private var brush: PhotoDepthBrush? {
        let radius = Float(brushDiameter / 200)
        switch tool {
        case .sample, .gradient, .soften:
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
        .onChange(of: lassoGestureActive) {
            if !lassoGestureActive { lassoDraft = nil }
        }
        .onChange(of: photoID) {
            cancelSelectionDraft()
            selectionHistory = PhotoDepthSelectionHistory()
            softenMessage = nil
        }
        .onChange(of: tool) { softenMessage = nil }
        .onChange(of: softenWidth) { softenMessage = nil }
        .onDisappear {
            finishStroke()
            cancelSelectionDraft()
        }
    }

    private var canvas: some View {
        GeometryReader { geometry in
            if let layout = PhotoDepthCanvasLayout(
                imageSize: CGSize(width: CGFloat(photo.color.width), height: CGFloat(photo.color.height)),
                viewport: geometry.size
            ) {
                fittedImage(using: layout)
            }
        }
        .coordinateSpace(name: Self.canvasSpace)
        .background(.black)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(displayMode.accessibilityLabel)
        .accessibilityHint(toolInstruction)
    }

    private func fittedImage(using layout: PhotoDepthCanvasLayout) -> some View {
        let size = layout.imageFrame.size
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
            } else if tool != .soften, let sample {
                Image(systemName: "plus.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 2)
                    .position(x: CGFloat(sample.point.x) * size.width, y: CGFloat(sample.point.y) * size.height)
            }
            if let pointer, brush != nil, !isDrawingSelection {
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

        return Group {
            if isDrawingLasso {
                image.gesture(drawLasso(using: layout))
            } else if draftVertices != nil {
                image.gesture(SpatialTapGesture(coordinateSpace: .named(Self.canvasSpace)).onEnded { event in
                    addSelectionVertex(at: event.location, using: layout)
                })
            } else if tool == .sample {
                image.gesture(SpatialTapGesture(coordinateSpace: .named(Self.canvasSpace)).onEnded { event in
                    takeSample(at: event.location, using: layout)
                })
            } else if tool == .gradient {
                image.gesture(SpatialTapGesture(coordinateSpace: .named(Self.canvasSpace)).onEnded { event in
                    takeGradientSample(at: event.location, using: layout)
                })
            } else if tool == .soften {
                image
            } else {
                image.gesture(paintStroke(using: layout))
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): pointer = location
            case .ended: pointer = nil
            }
        }
        .position(x: layout.imageFrame.midX, y: layout.imageFrame.midY)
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
        if let outline = draftVertices ?? selection?.points, !outline.isEmpty {
            outlineView(outline, in: size, closed: draftVertices == nil, showsVertices: draftVertices != nil)
        }
        if let draft = lassoDraft, !draft.points.isEmpty {
            outlineView(draft.points, in: size, closed: false, showsVertices: false)
        }
    }

    private func outlineView(_ vertices: [SIMD2<Float>], in size: CGSize, closed: Bool, showsVertices: Bool) -> some View {
        Canvas { context, _ in
            let points = vertices.map { CGPoint(x: CGFloat($0.x) * size.width, y: CGFloat($0.y) * size.height) }
            var outline = Path()
            outline.addLines(points)
            if closed { outline.closeSubpath() }
            context.stroke(outline, with: .color(.black.opacity(0.8)), lineWidth: 3)
            context.stroke(outline, with: .color(.white), style: StrokeStyle(
                lineWidth: 1.5, dash: closed ? [5, 4] : []
            ))
            if showsVertices {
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
                    Text("柔化深度").tag(Tool.soften)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(isDrawingSelection)
                Spacer()
                Button("撤销一笔", systemImage: "arrow.uturn.backward") {
                    finishStroke()
                    photography.undoDepthStroke()
                    gradientMessage = nil
                    softenMessage = nil
                }
                .disabled(strokeActive || !photography.canUndoDepthStroke)
                .keyboardShortcut("z", modifiers: .command)
            }
            selectionControls
            if tool == .gradient { gradientControls }
            if tool == .soften {
                softenControls
            } else {
                brushControls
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

    @ViewBuilder
    private var brushControls: some View {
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
        .disabled(isDrawingSelection)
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
        .disabled(isDrawingSelection)
    }

    private var selectionControls: some View {
        HStack {
            if isDrawingSelection {
                if let vertices = draftVertices {
                    let candidate = PhotoDepthSelection(points: vertices)
                    Button("完成选区") {
                        guard let candidate else { return }
                        commitSelection(candidate)
                    }
                    .disabled(candidate == nil)
                }
                Button("取消绘制", action: cancelSelectionDraft)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if let vertices = draftVertices {
                    Text("正在绘制选区 · \(vertices.count)个顶点")
                        .foregroundStyle(.secondary)
                }
            } else {
                Picker("选区工具", selection: $selectionTool) {
                    Text("套索").tag(SelectionTool.lasso)
                    Text("多边形").tag(SelectionTool.polygon)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Button(selection == nil ? "绘制选区" : "重绘选区", action: beginSelectionDraft)
                    .help("限定深度涂写、恢复、渐变和柔化的范围。")
                if selection != nil {
                    Button("清除选区") { commitSelection(nil) }
                }
                Spacer()
                Button("撤销选区") {
                    selectionHistory.undo()
                    gradientMessage = nil
                    softenMessage = nil
                }
                .disabled(strokeActive || !selectionHistory.canUndo)
            }
        }
    }

    private func beginSelectionDraft() {
        finishStroke()
        gradientMessage = nil
        softenMessage = nil
        switch selectionTool {
        case .lasso: isDrawingLasso = true
        case .polygon: draftVertices = []
        }
    }

    private func cancelSelectionDraft() {
        draftVertices = nil
        isDrawingLasso = false
        lassoDraft = nil
        lassoNeedsArea = false
    }

    private func commitSelection(_ selection: PhotoDepthSelection?) {
        guard photography.photoSourceRevision == photoID else { return }
        finishStroke()
        selectionHistory.commit(selection)
        gradientMessage = nil
        softenMessage = nil
        cancelSelectionDraft()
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
        .disabled(isDrawingSelection)
    }

    private var softenControls: some View {
        let widthLabel = (softenWidth / 100).formatted(.percent.precision(.fractionLength(0...1)))
        return HStack(spacing: 8) {
            Slider(value: $softenWidth, in: 1...12, step: 0.5) {
                Text("过渡宽度")
            }
            .frame(maxWidth: 200)
            .accessibilityValue(widthLabel)
            .help("宽度占深度图短边的百分比。")
            Text(widthLabel)
                .monospacedDigit()
                .accessibilityHidden(true)
            Spacer()
            Button("应用柔化", action: applySoftening)
                .disabled(selection == nil || strokeActive || photography.photoSourceRevision != photoID)
        }
        .disabled(isDrawingSelection)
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
        if isDrawingLasso {
            return lassoNeedsArea ? "请拖出能围成区域的轮廓，再试一次。" : "按住并沿轮廓拖动，松开后自动闭合。"
        }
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
        case .soften:
            if let softenMessage { return softenMessage }
            if selection == nil { return "应用柔化前须先绘制选区。" }
            return "按照片颜色柔化选区内的深度过渡。"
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

    private func takeGradientSample(at location: CGPoint, using layout: PhotoDepthCanvasLayout) {
        guard gradientEnd == nil, photography.photoSourceRevision == photoID,
              let point = layout.normalized(viewportPoint: location) else { return }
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
        guard !isDrawingSelection, photography.photoSourceRevision == photoID, let selection, let gradient else { return }
        finishStroke()
        let feather = Float(brushDiameter / 200) * Float(edgeSoftness / 100)
        guard photography.fillDepthGradient(gradient, selection: selection, feather: feather) else {
            gradientMessage = "选区内没有可应用的深度变化。"
            return
        }
        resetGradient()
        gradientMessage = "渐变已应用，可撤销一笔。"
    }

    private func applySoftening() {
        guard tool == .soften, !isDrawingSelection, photography.photoSourceRevision == photoID,
              let selection else { return }
        finishStroke()
        let width = Float(softenWidth / 100)
        if photography.softenDepthTransition(in: selection, width: width) {
            softenMessage = "柔化已应用，可撤销一笔。"
        } else {
            softenMessage = "选区内没有可柔化的深度变化。"
        }
    }

    private func takeSample(at location: CGPoint, using layout: PhotoDepthCanvasLayout) {
        guard photography.photoSourceRevision == photoID, let point = layout.normalized(viewportPoint: location) else { return }
        guard let value = photography.sampleEditedDepth(at: point) else {
            rejectedSample = true
            return
        }
        sample = Sample(point: point, value: value)
        rejectedSample = false
        tool = .paint
    }

    private func addSelectionVertex(at location: CGPoint, using layout: PhotoDepthCanvasLayout) {
        guard photography.photoSourceRevision == photoID, let point = layout.normalized(viewportPoint: location),
              draftVertices?.last != point else { return }
        draftVertices?.append(point)
    }

    private func drawLasso(using layout: PhotoDepthCanvasLayout) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.canvasSpace))
            .updating($lassoGestureActive) { _, active, _ in active = true }
            .onChanged { event in
                guard isDrawingLasso, photography.photoSourceRevision == photoID,
                      let map = photo.depth, let point = layout.normalized(viewportPoint: event.location) else { return }
                if lassoDraft == nil, let start = layout.normalized(viewportPoint: event.startLocation) {
                    lassoDraft = PhotoDepthLasso(rasterWidth: map.width, rasterHeight: map.height)
                    lassoDraft?.append(start)
                    lassoNeedsArea = false
                }
                lassoDraft?.append(point)
            }
            .onEnded { event in
                guard isDrawingLasso, photography.photoSourceRevision == photoID,
                      let point = layout.normalized(viewportPoint: event.location),
                      var draft = lassoDraft else { return }
                draft.append(point)
                lassoDraft = nil
                guard let candidate = draft.selection() else {
                    lassoNeedsArea = true
                    return
                }
                commitSelection(candidate)
            }
    }

    private func paintStroke(using layout: PhotoDepthCanvasLayout) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.canvasSpace))
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { event in continueStroke(event, using: layout) }
            .onEnded { event in
                if strokeActive, photography.photoSourceRevision == photoID,
                   let point = layout.normalized(viewportPoint: event.location) {
                    photography.moveDepthStroke(to: point)
                }
                finishStroke()
            }
    }

    private func continueStroke(_ event: DragGesture.Value, using layout: PhotoDepthCanvasLayout) {
        guard !isDrawingSelection, photography.photoSourceRevision == photoID,
              let brush, let point = layout.normalized(viewportPoint: event.location) else { return }
        if !strokeActive, let start = layout.normalized(viewportPoint: event.startLocation) {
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
