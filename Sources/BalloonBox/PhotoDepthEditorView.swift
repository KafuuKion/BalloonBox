import AppKit
import Observation
import SwiftUI

struct PhotoDepthEditorView: View {
    private typealias DisplayMode = PhotoDepthToolSession.DisplayMode
    private typealias Tool = PhotoDepthToolSession.Tool
    private typealias Sample = PhotoDepthToolSession.Sample
    private typealias SelectionTool = PhotoDepthToolSession.SelectionTool

    private static let canvasSpace = "photoDepthCanvas"
    private static let overlayOpacity = 0.7

    let scene: SceneState
    let photo: FixedCameraPhoto
    let photoID: UUID
    let photography: PhotoBackground
    let projectPreview: WorkspaceProjectPreview
    let renderOcclusion: @MainActor (Bool) async throws -> CGImage
    var isRenderingSuspended = false
    let saveBackground: () -> Void
    let cancelBackgroundSave: (() -> Void)?
    let isSavingBackground: Bool
    let backgroundSaveError: String?
    let showOcclusion: () -> Void

    private var tools: PhotoDepthToolSession { photography.depthTools }
    @State private var rejectedSample = false
    @State private var editFeedback: (message: String, tools: PhotoDepthToolSession, depth: UUID)?
    private var editMessage: String? {
        get {
            guard let feedback = editFeedback, feedback.tools == tools,
                  feedback.depth == photography.depthEditRevision else { return nil }
            return feedback.message
        }
        nonmutating set {
            editFeedback = newValue.map { ($0, tools, photography.depthEditRevision) }
        }
    }
    @State private var pointer: CGPoint?
    @State private var overlay: CGImage?
    @State private var previewOwner = UUID()
    @State private var overlayRevision: OverlayRevision?
    @State private var highlightsEdits = false
    @State private var comparesOriginalDepth = false
    @State private var occlusionFrame: (image: CGImage, useOriginalDepth: Bool)?
    @State private var occlusionError: String?
    @State private var strokeActive = false
    @State private var strokeHistoryToken: UUID?
    /// While an occlusion mask stroke is active: the object's stroke count before it began.
    @State private var maskStrokeBase: Int?
    @State private var maskDabMessage: String?
    @State private var ignoresRestOfStroke = false
    @State private var isDrawingLasso = false
    @State private var isSubtractingSelection = false
    @State private var subtractionVertices: [SIMD2<Float>]?
    @State private var lassoDraft: PhotoDepthLasso?
    @State private var lassoNeedsArea = false
    @State private var lassoHistoryToken: UUID?
    @GestureState private var lassoGestureActive = false
    @GestureState private var gestureActive = false
    @State private var canvasKeyboard = PhotoDepthCanvasKeyView()
    @State private var canvasViewport = PhotoDepthCanvasViewport()
    /// The keyboard pick cursor in normalized photo coordinates; nil until an arrow key or Return shows it.
    @State private var keyboardCursor: SIMD2<Float>?
    @State private var keyboardCursorValue = ""
    @Environment(\.appearsActive) private var appearsActive

    /// The tap picks the canvas offers now, in the order `canvasGestures` checks them.
    private enum KeyboardPick {
        case vertex, sample, gradient, maskDab
    }

    private var keyboardPick: KeyboardPick? {
        guard !isComparingOriginalOcclusion, !isDrawingLasso else { return nil }
        if draftVertices != nil { return .vertex }
        switch tools.tool {
        case .sample: return .sample
        case .gradient: return tools.gradientEnd == nil ? .gradient : nil
        case .occlusionMask: return maskTarget == nil ? nil : .maskDab
        case .paint, .restore, .soften: return nil
        }
    }

    private struct DisplayRequest: Equatable {
        let session: ObjectIdentifier
        let mode: DisplayMode
        let highlightsEdits: Bool
        let comparesOriginalDepth: Bool
        let isRenderingSuspended: Bool
    }

    private struct OverlayRevision: Equatable {
        let depth: UUID
        let highlightsEdits: Bool
    }

    private struct OcclusionInputs: Equatable, Sendable {
        let revision: UUID
        let history: Int?
        let maskDetail: Bool
        let hdr: Bool
    }

    private var draftVertices: [SIMD2<Float>]? { subtractionVertices ?? tools.draftVertices }
    private var isDrawingSelection: Bool { draftVertices != nil || isDrawingLasso }
    private var isComparingOriginalOcclusion: Bool { tools.displayMode == .occlusion && comparesOriginalDepth }
    private var canApplySelectionDepthEdit: Bool {
        !isComparingOriginalOcclusion && !strokeActive && !isDrawingSelection && scene.sceneHistory?.isBusy != true &&
            photography.photoSourceRevision == photoID
    }

    private var imageSize: CGSize { CGSize(width: photo.color.width, height: photo.color.height) }

    private var occlusionImage: CGImage? {
        guard let occlusionFrame, occlusionFrame.useOriginalDepth == comparesOriginalDepth else { return nil }
        return occlusionFrame.image
    }

    private var brush: PhotoDepthBrush? {
        let radius = Float(tools.brushDiameter / 200)
        switch tools.tool {
        case .sample, .gradient, .soften, .occlusionMask:
            return nil
        case .paint:
            return tools.sample.map { .paint(value: $0.value, radius: radius) }
        case .restore:
            return .restore(radius: radius)
        }
    }

    var body: some View {
        let display = DisplayRequest(session: ObjectIdentifier(scene.projectSession), mode: tools.displayMode,
                                     highlightsEdits: tools.displayMode == .overlay && highlightsEdits,
                                     comparesOriginalDepth: isComparingOriginalOcclusion,
                                     isRenderingSuspended: isRenderingSuspended)
        VStack(spacing: 0) {
            canvas
            Divider()
            controls
        }
        .task(id: display) {
            guard !display.isRenderingSuspended else { return }
            switch display.mode {
            case .original: break
            case .overlay: await updateOverlay(highlightingEdits: display.highlightsEdits)
            case .occlusion: await updateOcclusion(useOriginalDepth: display.comparesOriginalDepth)
            }
        }
        .onChange(of: gestureActive) { _, active in
            guard !active else { return }
            let token = strokeHistoryToken
            // A normal release also resets GestureState. Let its onEnded finish first.
            Task { @MainActor in
                guard !gestureActive, strokeHistoryToken == token else { return }
                cancelStroke()
                ignoresRestOfStroke = false
            }
        }
        .onChange(of: lassoGestureActive) { _, active in
            guard !active else { return }
            let token = lassoHistoryToken
            Task { @MainActor in
                guard !lassoGestureActive, lassoHistoryToken == token, lassoDraft?.isPaused == false else { return }
                cancelTransientSelection()
            }
        }
        .onChange(of: photoID) {
            canvasViewport = PhotoDepthCanvasViewport()
            highlightsEdits = false
            comparesOriginalDepth = false
            cancelTransientEdit()
        }
        .onChange(of: scene.sceneHistory?.cursor) {
            if (isDrawingLasso || isSubtractingSelection), !lassoGestureActive { cancelTransientSelection() }
        }
        .onChange(of: isComparingOriginalOcclusion) {
            if isComparingOriginalOcclusion { interruptForNavigation() }
        }
        .onDisappear { loseCanvasFocus() }
        .onChange(of: appearsActive) {
            if !appearsActive { loseCanvasFocus() }
        }
    }

    private var canvasImage: CGImage {
        tools.displayMode == .occlusion ? occlusionImage ?? photo.color : photo.color
    }

    private var canvas: some View {
        let snapshot = WorkspaceProjectPreview.Photograph(
            sourceID: photoID, image: canvasImage, source: .photography, isDepthEditing: true,
            overlay: tools.displayMode == .overlay ? overlay : nil, overlayOpacity: Self.overlayOpacity
        )
        return GeometryReader { geometry in
            if let layout = canvasViewport.layout(imageSize: imageSize, viewport: geometry.size) {
                ZStack {
                    fittedImage(using: layout).allowsHitTesting(false)
                    canvasGestures(using: layout)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
            }
        }
        .coordinateSpace(name: Self.canvasSpace)
        .background(.black)
        .background(PhotoDepthCanvasKeyboard(view: canvasKeyboard, label: tools.displayMode.accessibilityLabel,
                                            hint: canvasHint, value: shownKeyboardCursorValue, handleKey: handleCanvasKey,
                                            onFocusLost: { loseCanvasFocus(keepingPausedLasso: true) },
                                            onNavigationStart: interruptForNavigation,
                                            navigate: moveCanvas, fit: fitCanvas, samplePoint: temporarySamplePoint,
                                            sampleDepth: sampleBrushDepth, invertSelection: invertSelection, clearSelection: clearSelection,
                                            moveCursor: moveKeyboardCursor, pickAtCursor: pickAtKeyboardCursor))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded {
            if !canvasKeyboard.suppressesEditing { canvasKeyboard.takeFocus() }
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tools.displayMode.accessibilityLabel)
        .accessibilityValue(shownKeyboardCursorValue)
        .accessibilityHint(canvasHint)
        .onChange(of: snapshot, initial: true) { projectPreview.show(snapshot, from: previewOwner) }
        .onDisappear { projectPreview.clearPhotograph(from: previewOwner) }
        .help("滚轮、捏合或按⌘+／⌘-缩放。放大后可按住空格拖动或双指滑动平移。按⌘0回到整张照片。" +
              (keyboardPick == nil ? "" : "\n" + PhotoKeyboardPickCommand.hint))
    }

    private var canvasHint: String {
        keyboardPick == nil ? toolInstruction : toolInstruction + " " + PhotoKeyboardPickCommand.hint
    }

    private var shownKeyboardCursorValue: String {
        keyboardPick != nil && keyboardCursor != nil ? keyboardCursorValue : ""
    }

    /// Moves the keyboard cursor in canvas points, kept on the visible photo. The first move only shows it,
    /// in the middle of the visible photo, so the key that reveals it does not also move it.
    private func moveKeyboardCursor(by delta: CGSize, viewport: CGSize) -> Bool {
        guard keyboardPick != nil, let layout = canvasViewport.layout(imageSize: imageSize, viewport: viewport) else {
            return false
        }
        let visible = layout.visibleFrame
        var location = keyboardCursor.map(layout.viewportPoint) ?? CGPoint(x: visible.midX, y: visible.midY)
        if keyboardCursor != nil, visible.contains(location) {
            location.x += delta.width
            location.y += delta.height
        }
        // Stay on the visible photo, half a point inside its far edges, where a click still lands.
        location.x = min(max(location.x, visible.minX), visible.maxX - 0.5)
        location.y = min(max(location.y, visible.minY), visible.maxY - 0.5)
        guard let point = layout.normalized(viewportPoint: location) else { return false }
        keyboardCursor = point
        keyboardCursorValue = describeKeyboardCursor(point, using: layout)
        return true
    }

    /// Picks at the keyboard cursor exactly as a click at the cursor's canvas location would. Without a
    /// visible cursor, `reveal` shows it first instead of picking at a point the user has not seen.
    private func pickAtKeyboardCursor(viewport: CGSize, reveal: Bool) -> Bool {
        guard let pick = keyboardPick, let layout = canvasViewport.layout(imageSize: imageSize, viewport: viewport) else {
            return false
        }
        guard let cursor = keyboardCursor, case let location = layout.viewportPoint(for: cursor),
              layout.visibleFrame.contains(location) else {
            return reveal && moveKeyboardCursor(by: .zero, viewport: viewport)
        }
        let before = (tools: tools, rejected: rejectedSample)
        switch pick {
        case .vertex: addSelectionVertex(at: location, using: layout)
        case .sample: takeSample(at: location, using: layout)
        case .gradient: takeGradientSample(at: location, using: layout)
        case .maskDab: paintMaskDab(at: location, using: layout)
        }
        keyboardCursorValue = describeKeyboardCursor(cursor, using: layout)
        PhotoKeyboardPickCommand.announce(keyboardPickResult(pick, changed: tools != before.tools || rejectedSample != before.rejected))
        return true
    }

    private func keyboardPickResult(_ pick: KeyboardPick, changed: Bool) -> String {
        switch pick {
        case .sample:
            if rejectedSample { return "此处没有有效深度，请换一处取样。" }
            return tools.sample.map { "已取样：" + depthDescription($0) } ?? "未取样"
        case .gradient:
            if let editMessage { return editMessage }
            if let end = tools.gradientEnd { return "已选取渐变终点：" + depthDescription(end) }
            return tools.gradientStart.map { "已选取渐变起点：" + depthDescription($0) } ?? "未取点"
        case .vertex:
            guard changed else { return "未添加顶点" }
            return "已添加第 \(draftVertices?.count ?? 0) 个顶点"
        case .maskDab:
            return maskDabMessage ?? "遮挡蒙版没有变化"
        }
    }

    private func describeKeyboardCursor(_ point: SIMD2<Float>, using layout: PhotoDepthCanvasLayout) -> String {
        var text = PhotoKeyboardPickCommand.position(SIMD2(Double(point.x), Double(point.y)))
        if let sample = depthSamplePoint(at: layout.viewportPoint(for: point), using: layout) {
            text += photography.sampleEditedDepth(at: sample).map { "，此处深度 " + depthDescription(Sample(point: sample, value: $0)) }
                ?? "，此处没有有效深度"
        }
        return text
    }

    private func fittedImage(using layout: PhotoDepthCanvasLayout) -> some View {
        let size = layout.imageFrame.size
        return ZStack(alignment: .topLeading) {
            Image(decorative: canvasImage, scale: 1)
                .resizable()
                .allowedDynamicRange(photography.isHDREnabled ? .high : .standard)
                .frame(width: size.width, height: size.height)
            if tools.displayMode == .overlay, overlayRevision?.highlightsEdits == highlightsEdits, let overlay {
                Image(decorative: overlay, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: size.width, height: size.height)
                    .opacity(Self.overlayOpacity)
            }
            selectionOutline(in: size)
            if tools.tool == .gradient {
                gradientGuide(in: size)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if tools.tool != .soften, let sample = tools.sample {
                Image(systemName: "plus.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 2)
                    .accessibilityHidden(true)
                    .position(x: CGFloat(sample.point.x) * size.width, y: CGFloat(sample.point.y) * size.height)
            }
            if !isComparingOriginalOcclusion, let pointer, layout.visibleFrame.contains(pointer),
               brush != nil || (tools.tool == .occlusionMask && maskTarget != nil), !isDrawingSelection,
               !canvasKeyboard.isNavigating {
                let diameter = min(size.width, size.height) * tools.brushDiameter / 100
                Circle()
                    .strokeBorder(.white, lineWidth: 1.5)
                    .frame(width: diameter, height: diameter)
                    .shadow(color: .black, radius: 2)
                    .position(x: pointer.x - layout.imageFrame.minX, y: pointer.y - layout.imageFrame.minY)
            }
            if keyboardPick != nil, let keyboardCursor {
                PhotoKeyboardPickMark()
                    .position(x: CGFloat(keyboardCursor.x) * size.width, y: CGFloat(keyboardCursor.y) * size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .position(x: layout.imageFrame.midX, y: layout.imageFrame.midY)
    }

    private func canvasGestures(using layout: PhotoDepthCanvasLayout) -> some View {
        let surface = Rectangle().fill(.clear).contentShape(Rectangle())
        return Group {
            if isComparingOriginalOcclusion {
                surface
            } else if isDrawingLasso {
                surface.gesture(drawLasso(using: layout))
            } else if draftVertices != nil {
                surface.gesture(SpatialTapGesture(coordinateSpace: .named(Self.canvasSpace)).onEnded { event in
                    addSelectionVertex(at: event.location, using: layout)
                })
            } else if tools.tool == .sample {
                surface.gesture(SpatialTapGesture(coordinateSpace: .named(Self.canvasSpace)).onEnded { event in
                    takeSample(at: event.location, using: layout)
                })
            } else if tools.tool == .gradient {
                surface.gesture(SpatialTapGesture(coordinateSpace: .named(Self.canvasSpace)).onEnded { event in
                    takeGradientSample(at: event.location, using: layout)
                })
            } else if tools.tool == .soften {
                surface
            } else {
                surface.gesture(paintStroke(using: layout))
            }
        }
        .onContinuousHover(coordinateSpace: .named(Self.canvasSpace)) { phase in
            switch phase {
            case .active(let location): pointer = location
            case .ended: pointer = nil
            }
        }
    }

    private func gradientGuide(in size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            if let gradientStart = tools.gradientStart {
                let start = CGPoint(x: CGFloat(gradientStart.point.x) * size.width,
                                    y: CGFloat(gradientStart.point.y) * size.height)
                if let gradientEnd = tools.gradientEnd {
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
                        .accessibilityHidden(true)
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
            .accessibilityHidden(true)
            .position(point)
    }

    @ViewBuilder
    private func selectionOutline(in size: CGSize) -> some View {
        if tools.draftVertices == nil, let selection = tools.selection {
            if selection.hasInversion {
                compositeSelectionOutline(selection, in: size)
            } else {
                outlineView(selection.points, in: size, closed: true, showsVertices: false)
                ForEach(selection.operations.indices, id: \.self) { index in
                    if case .subtract(let points) = selection.operations[index] {
                        outlineView(points, in: size, closed: true, showsVertices: false, isSubtraction: true)
                    }
                }
            }
        }
        if let vertices = draftVertices, !vertices.isEmpty {
            outlineView(vertices, in: size, closed: false, showsVertices: true, isSubtraction: isSubtractingSelection)
        }
        if let draft = lassoDraft, !draft.points.isEmpty {
            outlineView(draft.points, in: size, closed: false, showsVertices: false,
                        isSubtraction: isSubtractingSelection)
        }
    }

    private func compositeSelectionOutline(_ selection: PhotoDepthSelection, in size: CGSize) -> some View {
        Canvas { context, _ in
            func polygon(_ points: [SIMD2<Float>]) -> Path {
                Path { path in
                    path.addLines(points.map { CGPoint(x: CGFloat($0.x) * size.width, y: CGFloat($0.y) * size.height) })
                    path.closeSubpath()
                }
            }
            let photo = Path(CGRect(origin: .zero, size: size))
            let region = selection.operations.reduce(polygon(selection.points)) { current, operation in
                switch operation {
                case .subtract(let points): current.subtracting(polygon(points), eoFill: true)
                case .invert: photo.subtracting(current, eoFill: true)
                }
            }
            context.fill(photo.subtracting(region, eoFill: true), with: .color(.black.opacity(0.22)),
                         style: FillStyle(eoFill: true))
            context.stroke(region, with: .color(.black.opacity(0.8)), lineWidth: 3)
            context.stroke(region, with: .color(.white), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func outlineView(_ vertices: [SIMD2<Float>], in size: CGSize, closed: Bool, showsVertices: Bool,
                             isSubtraction: Bool = false) -> some View {
        Canvas { context, _ in
            let points = vertices.map { CGPoint(x: CGFloat($0.x) * size.width, y: CGFloat($0.y) * size.height) }
            var outline = Path()
            outline.addLines(points)
            if closed { outline.closeSubpath() }
            context.stroke(outline, with: .color(.black.opacity(0.8)), lineWidth: 3)
            let color: Color = isSubtraction ? .orange : .white
            context.stroke(outline, with: .color(color), style: StrokeStyle(
                lineWidth: 1.5, dash: closed ? (isSubtraction ? [2, 3] : [5, 4]) : []
            ))
            if showsVertices {
                for point in points {
                    let marker = Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                    context.fill(marker, with: .color(color))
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
                Picker("显示", selection: Binding(get: { tools.displayMode },
                                                  set: { photography.setDepthDisplayMode($0, photoID: photoID) })) {
                    Text("原照片").tag(DisplayMode.original)
                    Text("深度叠加").tag(DisplayMode.overlay)
                    if photography.depthScale != nil { Text("遮挡").tag(DisplayMode.occlusion) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if isSavingBackground {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("正在保存背景…")
                    if let cancelBackgroundSave {
                        Button("取消保存", action: cancelBackgroundSave)
                    }
                }
                Button("保存背景…") {
                    finishStroke()
                    saveBackground()
                }
                .disabled(isSavingBackground || strokeActive || isDrawingSelection)
                .help("将照片和当前修正的深度保存为原尺寸HDR HEIC。")
                if canvasViewport.zoom > 1 {
                    Button("适合窗口", action: fitCanvas)
                        .help("回到整张照片。画布有焦点时也可按⌘0。")
                }
                Button(photography.depthScale == nil ? "返回并对齐深度" : "完成编辑") {
                    cancelTransientEdit()
                    showOcclusion()
                }
                .help(photography.depthScale == nil
                    ? "先在摄影预览中对齐相对深度，再查看实际遮挡。"
                    : "回到摄影预览，查看编辑后的实际遮挡。")
            }
            Group {
                HStack {
                    ViewThatFits(in: .horizontal) {
                        depthToolPicker
                        depthToolPicker.controlSize(.small)
                    }
                    Spacer()
                    // Mask strokes undo through the project history (⌘Z), like any other edit.
                    if tools.tool != .occlusionMask {
                        Button("撤销一笔", systemImage: "arrow.uturn.backward") {
                            cancelStroke()
                            guard photography.canUndoDepthStroke, scene.sceneHistory?.isBusy != true else { return }
                            let token = scene.sceneHistory?.begin("撤销一笔深度修正")
                            guard canEdit(with: token) else { return }
                            photography.undoDepthStroke()
                            scene.sceneHistory?.end(token, changed: true)
                            editMessage = nil
                        }
                        .disabled(strokeActive || !photography.canUndoDepthStroke)
                        .fixedSize()
                    }
                }
                if photography.mergedEarlierDepthStrokes {
                    Text("较早的深度修正已合并，不能再逐笔撤销。可在「操作历史」中回到更早的步骤。")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if tools.tool == .occlusionMask {
                    maskControls
                } else {
                    selectionControls
                    if tools.tool == .gradient { gradientControls }
                    if tools.tool == .soften {
                        softenControls
                    } else {
                        brushControls
                    }
                }
            }
            .disabled(isComparingOriginalOcclusion)
            if let backgroundSaveError {
                Text("保存背景失败。\(backgroundSaveError)").foregroundStyle(.secondary)
            }
            HStack {
                Text((tools.displayMode == .occlusion ? occlusionError : nil) ?? toolInstruction)
                    .foregroundStyle(.secondary)
                Spacer()
                if tools.displayMode == .overlay {
                    depthLegend
                    Toggle("紫色标出修正", isOn: $highlightsEdits)
                        .toggleStyle(.checkbox)
                        .fixedSize()
                        .help("将当前深度与照片原始深度不同的区域标成紫色。")
                }
                if tools.displayMode == .occlusion {
                    Toggle("对照原始深度", isOn: $comparesOriginalDepth)
                        .toggleStyle(.checkbox)
                        .fixedSize()
                        .help("使用原始深度计算遮挡，沿用当前机位和对齐比例。取消勾选以查看修正后的遮挡。")
                    if occlusionImage == nil, occlusionError == nil {
                        ProgressView().controlSize(.small).accessibilityLabel("正在生成遮挡预览")
                    }
                }
            }
        }
        .font(.callout)
        .padding(12)
    }

    private var depthToolPicker: some View {
        Picker("深度编辑工具", selection: Binding(get: { tools.tool }, set: { tool in selectTool(tool) })) {
            Text("取样").tag(Tool.sample)
            Text("涂写深度").tag(Tool.paint)
                .disabled(tools.sample == nil)
            Text("恢复原深度").tag(Tool.restore)
            Text("两点渐变").tag(Tool.gradient)
            Text("柔化深度").tag(Tool.soften)
            Text("遮挡蒙版").tag(Tool.occlusionMask)
                .disabled(photography.depthScale == nil)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .disabled(isDrawingSelection)
        .help("照片画布获得焦点时，按I切到取样，按B切到涂写深度。「遮挡蒙版」在对齐深度后可用。")
    }

    private func selectTool(_ tool: Tool) {
        editTools("选择深度工具") { session in
            session.tool = tool
            // Paint the mask on the composite it changes, as on a Photoshop layer mask.
            if tool == .occlusionMask, photography.depthScale != nil { session.displayMode = .occlusion }
        }
    }

    @ViewBuilder
    private var brushControls: some View {
        HStack(spacing: 8) {
            WorkspaceHistorySlider(scene: scene, value: sliderValue(\.brushDiameter), range: 1...20,
                                   title: "笔刷直径", action: "调整深度笔刷直径", step: 1)
            .frame(maxWidth: 200)
            .accessibilityValue("\(Int(tools.brushDiameter))%")
            .help((tools.tool == .gradient ? "笔刷半径与柔化百分比共同决定渐变的边缘过渡宽度。"
                                     : "直径占照片短边的百分比。") + "画布有焦点时按[或]调整。")
            Text("\(Int(tools.brushDiameter))%")
                .monospacedDigit()
                .accessibilityHidden(true)
            Spacer()
            if tools.tool != .gradient, let sample = tools.sample {
                Text("取样深度 \(depthDescription(sample))")
                    .monospacedDigit()
                if tools.tool == .paint, tools.selection != nil {
                    Button("填入选区", action: fillSelectedDepth)
                        .disabled(!canApplySelectionDepthEdit)
                        .help("将选区内的样点统一设为取样深度。照片画布获得焦点时可按Return填入。")
                }
            }
        }
        .disabled(isDrawingSelection)
        HStack(spacing: 8) {
            WorkspaceHistorySlider(scene: scene, value: sliderValue(\.edgeSoftness), range: 0...100,
                                   title: "边缘柔化", action: "调整深度笔刷边缘柔化", step: 1)
            .frame(maxWidth: 200)
            .accessibilityValue("\(Int(tools.edgeSoftness))%")
            .help("让深度在笔刷和选区的边缘向内过渡。")
            Text("\(Int(tools.edgeSoftness))%")
                .monospacedDigit()
                .accessibilityHidden(true)
            Spacer()
            if tools.tool == .restore, tools.selection != nil {
                Button("恢复选区原深度", action: restoreSelectedDepth)
                    .disabled(!canApplySelectionDepthEdit)
                    .help("将选区内的深度恢复为照片原值，可撤销。")
            } else {
                Toggle("保留深度起伏", isOn: setting(\.preservesGradient, action: "切换保留深度起伏"))
                    .disabled(tools.tool != .paint)
                    .help("涂写时保留局部深度差异，同时移向取样深度。")
            }
        }
        .disabled(isDrawingSelection)
    }

    private var selectionControls: some View {
        HStack {
            if let vertices = draftVertices {
                let candidate = PhotoDepthSelection(points: vertices)
                Button(isSubtractingSelection ? "完成扣除" : "完成选区") {
                    guard let candidate else { return }
                    if isSubtractingSelection {
                        if let result = selectionAfterDrawing(candidate) {
                            editTools("扣除深度选区") { $0.selection = result }
                        }
                        cancelTransientSelection()
                    } else {
                        editTools("完成深度选区") {
                            $0.selection = candidate
                            $0.draftVertices = nil
                        }
                    }
                    editMessage = nil
                }
                .disabled(candidate == nil)
                Button("取消绘制") {
                    if isSubtractingSelection {
                        cancelTransientSelection()
                    } else {
                        editTools("取消绘制深度选区") { $0.draftVertices = nil }
                    }
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Text(isSubtractingSelection ? "正在绘制扣除区域 · \(vertices.count)个顶点"
                                            : "正在绘制选区 · \(vertices.count)个顶点")
                    .foregroundStyle(.secondary)
            } else if isDrawingLasso {
                Button("取消绘制", action: cancelTransientSelection)
                    .keyboardShortcut(.cancelAction)
                if lassoDraft?.isPaused == true, tools.displayMode == .occlusion, occlusionError != nil {
                    Text(toolInstruction)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                Picker("选区工具", selection: setting(\.selectionTool, action: "选择深度选区工具")) {
                    Text("套索").tag(SelectionTool.lasso)
                    Text("多边形").tag(SelectionTool.polygon)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Button(tools.selection == nil ? "绘制选区" : "重绘选区") { beginSelectionDraft() }
                    .help("限定深度涂写、恢复、渐变和柔化的范围。")
                if tools.selection != nil {
                    Button("扣除选区") { beginSelectionDraft(subtracting: true) }
                        .help("用当前选区工具圈出要排除的区域。")
                    Button("反选") { _ = invertSelection() }
                        .disabled(!canApplySelectionDepthEdit)
                        .help("交换选中区域和未选中区域。画布有焦点时也可按⌘⇧I。")
                    Button("清除选区") { _ = clearSelection() }
                        .disabled(!canApplySelectionDepthEdit)
                        .help("清除当前选区。画布有焦点时也可按⌘D。")
                }
                Spacer()
                Button("撤销选区") {
                    editTools("撤销深度选区") { $0.selectionHistory.undo() }
                    editMessage = nil
                }
                .disabled(strokeActive || !tools.selectionHistory.canUndo)
            }
        }
    }

    private func beginSelectionDraft(subtracting: Bool = false) {
        cancelStroke()
        editMessage = nil
        guard tools.isEditing, photography.photoSourceRevision == photoID,
              scene.sceneHistory?.isBusy != true,
              !subtracting || tools.selection != nil else { return }
        isSubtractingSelection = subtracting
        switch tools.selectionTool {
        case .lasso:
            isDrawingLasso = true
        case .polygon:
            if subtracting {
                subtractionVertices = []
            } else {
                editTools("开始绘制深度选区") { $0.draftVertices = [] }
            }
        }
    }

    private func invertSelection() -> Bool {
        guard !canvasKeyboard.isNavigating, canApplySelectionDepthEdit,
              photography.invertDepthSelection(in: scene, photoID: photoID) else { return false }
        editMessage = nil
        return true
    }

    private func clearSelection() -> Bool {
        guard tools.isEditing, tools.tool != .occlusionMask, tools.selection != nil,
              !canvasKeyboard.isNavigating, canApplySelectionDepthEdit else { return false }
        editTools("清除深度选区") { $0.selection = nil }
        editMessage = nil
        return true
    }

    private func selectionAfterDrawing(_ contour: PhotoDepthSelection) -> PhotoDepthSelection? {
        if !isSubtractingSelection { return contour }
        guard let selection = tools.selection, let depth = photo.depth else { return nil }
        return selection.subtracting(contour, rasterWidth: depth.width, rasterHeight: depth.height)
    }

    private func cancelTransientSelection() {
        finishLassoDraft()
        isDrawingLasso = false
        lassoNeedsArea = false
        isSubtractingSelection = false
        subtractionVertices = nil
    }

    private func cancelTransientEdit() {
        cancelStroke()
        cancelTransientSelection()
    }

    private func loseCanvasFocus(keepingPausedLasso: Bool = false) {
        canvasKeyboard.releaseSpace()
        keyboardCursor = nil
        cancelStroke()
        if !keepingPausedLasso || lassoDraft?.isPaused != true { cancelTransientSelection() }
    }

    private func interruptForNavigation() {
        cancelStroke()
        lassoDraft?.pause()
        pointer = nil
    }

    private func moveCanvas(_ motion: PhotoDepthCanvasViewport.Motion, viewport: CGSize) {
        canvasViewport.move(motion, imageSize: imageSize, viewport: viewport)
    }

    private func fitCanvas() {
        guard canvasViewport.zoom > 1 else { return }
        canvasKeyboard.releaseSpace()
        interruptForNavigation()
        canvasViewport = PhotoDepthCanvasViewport()
    }

    private func finishLassoDraft(changed: Bool = false) {
        lassoDraft = nil
        scene.sceneHistory?.end(lassoHistoryToken, changed: changed)
        lassoHistoryToken = nil
    }

    private func commitLassoSelection(_ candidate: PhotoDepthSelection) {
        if let result = selectionAfterDrawing(candidate) {
            let changed = tools.selection != result
            photography.depthTools.selection = result
            finishLassoDraft(changed: changed)
        }
        cancelTransientSelection()
        editMessage = nil
    }

    private var gradientControls: some View {
        HStack(spacing: 8) {
            Button("重选取样点", action: resetGradient)
                .disabled(tools.gradientStart == nil)
            Button("应用渐变", action: applyGradient)
                .disabled(tools.selection == nil || tools.gradient == nil)
            Spacer()
            if let gradientStart = tools.gradientStart {
                Text(tools.gradientEnd.map { "\(depthDescription(gradientStart)) → \(depthDescription($0))" }
                     ?? depthDescription(gradientStart))
                    .monospacedDigit()
            }
        }
        .disabled(isDrawingSelection)
    }

    private var softenControls: some View {
        let minimumWidth = photo.depth.map { min(1, 100 / Double(min($0.width, $0.height))) } ?? 1
        let widthLabel = (tools.softenWidth / 100).formatted(.percent.precision(.fractionLength(0...2)))
        return HStack(spacing: 8) {
            WorkspaceHistorySlider(scene: scene, value: sliderValue(\.softenWidth), range: minimumWidth...12,
                                   title: "过渡宽度", action: "调整深度过渡宽度", step: min(0.5, minimumWidth))
            .frame(maxWidth: 200)
            .accessibilityValue(widthLabel)
            .help("宽度占深度图短边的百分比。处理细边时，可将有效宽度缩至一个深度样点。")
            Text(widthLabel)
                .monospacedDigit()
                .accessibilityHidden(true)
            Spacer()
            Button("应用柔化", action: applySoftening)
                .disabled(tools.selection == nil || strokeActive || scene.sceneHistory?.isBusy == true ||
                          photography.photoSourceRevision != photoID)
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
        if isComparingOriginalOcclusion { return "原始深度对照。取消勾选后继续编辑。" }
        if let vertices = draftVertices {
            if vertices.count >= 3, PhotoDepthSelection(points: vertices) == nil {
                return "请点选能围成一个区域的顶点。"
            }
            return isSubtractingSelection
                ? "依次点选要扣除区域的至少3个顶点，再点「完成扣除」。"
                : "在照片上依次点选至少3个顶点，再点「完成选区」。"
        }
        if isDrawingLasso {
            if lassoDraft?.isPaused == true { return "再次拖动可续画。轮廓已有面积时，按Return完成。" }
            if isSubtractingSelection { return "按住拖动，圈出要扣除的区域后松开鼠标。" }
            if lassoNeedsArea { return "请围出一个有面积的区域，再松开鼠标。" }
            return "在照片上按住并拖动，沿边缘围出选区后松开鼠标。"
        }
        switch tools.tool {
        case .sample:
            return rejectedSample ? "此处没有有效深度，请换一处取样。" : "点选深度可靠的表面，采样后可涂写到其他区域。"
        case .paint:
            return editMessage ?? "拖动以涂写深度。按住Option点选照片可更换取样。"
        case .restore:
            return editMessage ?? "拖过需要恢复的区域，取回照片原有的深度。"
        case .gradient:
            if let editMessage { return editMessage }
            if tools.selection == nil { return "应用渐变前须先绘制选区。可在照片任意位置取样。" }
            if tools.gradientEnd != nil { return "确认两点的方向和深度后，点「应用渐变」。" }
            if tools.gradientStart != nil { return "点选渐变终点，取样该处深度。" }
            return "点选渐变起点，取样该处深度。"
        case .soften:
            if let editMessage { return editMessage }
            if tools.selection == nil { return "应用柔化前须先绘制选区。" }
            return "按照片颜色柔化选区内的深度过渡。"
        case .occlusionMask:
            guard let target = maskTarget else { return "场景中没有可绘制遮挡蒙版的物体。" }
            let name = scene.objects.first { $0.id == target }?.name ?? ""
            switch tools.maskMode {
            case .hide: return "拖动让照片挡住「\(name)」。按X切换隐藏与显示，每一笔可用⌘Z撤销。"
            case .reveal: return "拖动让「\(name)」露在照片前。按X切换隐藏与显示，每一笔可用⌘Z撤销。"
            case .restore: return "拖过要恢复深度自动遮挡的区域。每一笔可用⌘Z撤销。"
            }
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
        guard !canvasKeyboard.suppressesEditing, tools.gradientEnd == nil, photography.photoSourceRevision == photoID,
              let point = depthSamplePoint(at: location, using: layout) else { return }
        guard let value = photography.sampleEditedDepth(at: point) else {
            editMessage = "此处没有有效深度，请换一处取样。"
            return
        }
        let picked = Sample(point: point, value: value)
        if let gradientStart = tools.gradientStart {
            guard let map = photo.depth, map.sampleCoordinate(at: gradientStart.point) != map.sampleCoordinate(at: picked.point),
                  PhotoDepthGradient(start: gradientStart.point, startDepth: gradientStart.value,
                                     end: picked.point, endDepth: picked.value) != nil else {
                editMessage = "请点选与起点分开的渐变终点。"
                return
            }
            editTools("选取深度渐变终点") { $0.gradientEnd = picked }
        } else {
            editTools("选取深度渐变起点") { $0.gradientStart = picked }
        }
        editMessage = nil
    }

    private func resetGradient() {
        editTools("清除深度渐变取样点") { $0.clearGradientSamples() }
        editMessage = nil
    }

    private func applyGradient() {
        guard !isComparingOriginalOcclusion else { return }
        cancelStroke()
        guard !isDrawingSelection else { return }
        guard photography.applySelectedDepthGradient(in: scene, photoID: photoID) else {
            editMessage = "选区内没有可应用的深度变化。"
            return
        }
        editMessage = "渐变已应用，可撤销一笔。"
    }

    private func handleCanvasKey(_ key: String) -> Bool {
        if key == "\u{1b}", strokeActive || isDrawingLasso || isSubtractingSelection {
            cancelTransientEdit()
            return true
        }
        if key == "\u{1b}", keyboardPick != nil, keyboardCursor != nil {
            keyboardCursor = nil
            return true
        }
        guard !isComparingOriginalOcclusion, !canvasKeyboard.isNavigating else { return false }
        if key == "\r" || key == "\u{3}", isDrawingLasso, let draft = lassoDraft, draft.isPaused {
            if tools.isEditing, photography.photoSourceRevision == photoID, canEdit(with: lassoHistoryToken),
               let candidate = draft.closedSelection() {
                commitLassoSelection(candidate)
            }
            return true
        }
        guard canApplySelectionDepthEdit else { return false }
        switch key {
        case "[", "]":
            guard tools.isEditing, tools.tool == .paint || tools.tool == .restore ||
                    tools.tool == .gradient || tools.tool == .occlusionMask else { return false }
            let diameter = max(1, min(20, tools.brushDiameter + (key == "[" ? -1 : 1)))
            if diameter != tools.brushDiameter {
                editTools("调整深度笔刷直径") { $0.brushDiameter = diameter }
            }
        case "i":
            rejectedSample = false
            editTools("选择深度工具") { $0.tool = .sample }
        case "b" where tools.sample != nil:
            editTools("选择深度工具") { $0.tool = .paint }
        case "x" where tools.tool == .occlusionMask && tools.maskMode != .restore:
            // Photoshop's X swaps black and white while painting a layer mask.
            editTools("切换遮挡蒙版画笔") { $0.maskMode = $0.maskMode == .hide ? .reveal : .hide }
        case "\r", "\u{3}":
            guard tools.tool == .paint, tools.sample != nil, tools.selection != nil else { return false }
            fillSelectedDepth()
        default:
            return false
        }
        return true
    }

    private func fillSelectedDepth() {
        guard canApplySelectionDepthEdit else { return }
        if photography.fillSelectedWithSampledDepth(in: scene, photoID: photoID) {
            editMessage = "已填入取样深度，可撤销一笔。"
        } else {
            editMessage = scene.sceneHistory?.lastErrorMessage ?? "选区内的深度没有变化。"
        }
    }

    private func restoreSelectedDepth() {
        guard canApplySelectionDepthEdit else { return }
        if photography.restoreSelectedOriginalDepth(in: scene, photoID: photoID) {
            editMessage = "选区深度已恢复，可撤销一笔。"
        } else {
            editMessage = scene.sceneHistory?.lastErrorMessage ?? "选区内已是原始深度。"
        }
    }

    private func applySoftening() {
        guard !isComparingOriginalOcclusion, tools.tool == .soften, !isDrawingSelection, tools.selection != nil,
              photography.photoSourceRevision == photoID, scene.sceneHistory?.isBusy != true else { return }
        cancelStroke()
        if photography.applySelectedDepthSoftening(in: scene, photoID: photoID) {
            editMessage = "柔化已应用，可撤销一笔。"
        } else {
            editMessage = "选区内没有可柔化的深度变化。"
        }
    }

    private func takeSample(at location: CGPoint, using layout: PhotoDepthCanvasLayout) {
        guard !canvasKeyboard.suppressesEditing, photography.photoSourceRevision == photoID, let point = depthSamplePoint(at: location, using: layout) else { return }
        sampleBrushDepth(at: point)
    }

    private func temporarySamplePoint(at location: CGPoint, viewport: CGSize) -> SIMD2<Float>? {
        guard tools.isEditing, tools.tool == .paint, canApplySelectionDepthEdit,
              let layout = canvasViewport.layout(imageSize: imageSize, viewport: viewport),
              layout.visibleFrame.contains(location) else { return nil }
        return depthSamplePoint(at: location, using: layout)
    }

    private func sampleBrushDepth(at point: SIMD2<Float>) {
        guard let value = photography.sampleEditedDepth(at: point) else {
            rejectedSample = true
            if tools.tool == .paint { editMessage = "此处没有有效深度，请换一处取样。" }
            return
        }
        editTools("采样笔刷深度") { tools in
            tools.sample = Sample(point: point, value: value)
            tools.tool = .paint
        }
        rejectedSample = false
        editMessage = nil
    }

    private func depthSamplePoint(at location: CGPoint, using layout: PhotoDepthCanvasLayout) -> SIMD2<Float>? {
        guard let depth = photo.depth else { return nil }
        let image = canvasImage
        // The overlay already shows the auxiliary depth cells directly.
        let displayedRaster = tools.displayMode == .overlay ? nil : SIMD2(image.width, image.height)
        return layout.depthSamplePoint(at: location, depth: depth, displayedRaster: displayedRaster)
    }

    private func addSelectionVertex(at location: CGPoint, using layout: PhotoDepthCanvasLayout) {
        guard !canvasKeyboard.suppressesEditing, layout.visibleFrame.contains(location),
              photography.photoSourceRevision == photoID, let point = layout.normalized(viewportPoint: location),
              let vertices = draftVertices, vertices.last != point else { return }
        if isSubtractingSelection {
            subtractionVertices?.append(point)
        } else {
            editTools("添加深度选区顶点") { $0.draftVertices?.append(point) }
        }
    }

    private func editTools(_ action: String, _ update: (inout PhotoDepthToolSession) -> Void) {
        guard !isComparingOriginalOcclusion else { return }
        photography.editDepthTools(in: scene, photoID: photoID, action: action, update)
    }

    private func setting<Value>(_ path: WritableKeyPath<PhotoDepthToolSession, Value>, action: String) -> Binding<Value> {
        Binding(get: { tools[keyPath: path] },
                set: { value in editTools(action) { $0[keyPath: path] = value } })
    }

    private func sliderValue(_ path: WritableKeyPath<PhotoDepthToolSession, Double>) -> Binding<Double> {
        Binding(get: { tools[keyPath: path] }, set: { value in
            guard photography.photoSourceRevision == photoID, tools.isEditing else { return }
            photography.depthTools[keyPath: path] = value
        })
    }

    private func drawLasso(using layout: PhotoDepthCanvasLayout) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.canvasSpace))
            .updating($lassoGestureActive) { _, active, _ in active = true }
            .onChanged { event in
                guard !canvasKeyboard.suppressesEditing, isDrawingLasso, tools.isEditing, photography.photoSourceRevision == photoID,
                      let map = photo.depth, let point = layout.normalized(viewportPoint: event.location) else { return }
                if lassoDraft?.isPaused == true {
                    guard canEdit(with: lassoHistoryToken), layout.visibleFrame.contains(event.startLocation),
                          let start = layout.normalized(viewportPoint: event.startLocation) else { return }
                    canvasKeyboard.takeFocus()
                    lassoDraft?.resume(from: start, to: point)
                    return
                }
                if lassoDraft == nil, layout.visibleFrame.contains(event.startLocation),
                   let start = layout.normalized(viewportPoint: event.startLocation) {
                    canvasKeyboard.takeFocus()
                    let action = isSubtractingSelection ? "扣除深度选区" : "完成套索选区"
                    lassoHistoryToken = scene.sceneHistory?.begin(action) { cancelTransientSelection() }
                    guard canEdit(with: lassoHistoryToken), tools.isEditing,
                          photography.photoSourceRevision == photoID else {
                        cancelTransientSelection()
                        return
                    }
                    lassoDraft = PhotoDepthLasso(rasterWidth: map.width, rasterHeight: map.height)
                    lassoDraft?.append(start)
                    lassoNeedsArea = false
                }
                lassoDraft?.append(point)
            }
            .onEnded { event in
                // The release of a press interrupted by the Hand tool closes that press only.
                guard lassoDraft?.isPaused != true else { return }
                guard !canvasKeyboard.suppressesEditing, isDrawingLasso, tools.isEditing, canEdit(with: lassoHistoryToken),
                      photography.photoSourceRevision == photoID,
                      let point = layout.normalized(viewportPoint: event.location),
                      var draft = lassoDraft else {
                    finishLassoDraft()
                    return
                }
                draft.append(point)
                guard let candidate = draft.selection() else {
                    if isSubtractingSelection {
                        cancelTransientSelection()
                    } else {
                        finishLassoDraft()
                        lassoNeedsArea = true
                    }
                    return
                }
                commitLassoSelection(candidate)
            }
    }

    private func paintStroke(using layout: PhotoDepthCanvasLayout) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.canvasSpace))
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { event in continueStroke(event, using: layout) }
            .onEnded { event in
                if strokeActive, canEdit(with: strokeHistoryToken), photography.photoSourceRevision == photoID,
                   let point = layout.normalized(viewportPoint: event.location, clampOutside: false) {
                    if maskStrokeBase != nil { photography.moveOcclusionStroke(to: point) }
                    else { photography.moveDepthStroke(to: point) }
                }
                finishStroke()
                ignoresRestOfStroke = false
            }
    }

    private func continueStroke(_ event: DragGesture.Value, using layout: PhotoDepthCanvasLayout) {
        if tools.tool == .occlusionMask {
            continueMaskStroke(event, using: layout)
            return
        }
        guard !isComparingOriginalOcclusion, !canvasKeyboard.suppressesEditing, !ignoresRestOfStroke, tools.isEditing, !isDrawingSelection, photography.photoSourceRevision == photoID,
              let brush else { return }
        if !strokeActive {
            guard let start = layout.normalized(viewportPoint: event.startLocation, clampOutside: false) else { return }
            canvasKeyboard.takeFocus()
            let edge = PhotoDepthBrushEdge(softness: Float(tools.edgeSoftness / 100), preservesGradient: tools.preservesGradient)
            strokeHistoryToken = scene.sceneHistory?.begin(tools.tool == .restore ? "恢复局部深度" : "涂写深度",
                                                           onInterrupt: cancelStroke)
            guard canEdit(with: strokeHistoryToken) else {
                ignoresRestOfStroke = true
                return
            }
            let offsetAnchor = edge.preservesGradient && tools.displayMode == .occlusion
                ? depthSamplePoint(at: event.startLocation, using: layout) : nil
            strokeActive = photography.beginDepthStroke(brush, at: start, selection: tools.selection, edge: edge,
                                                        offsetAnchor: offsetAnchor)
            if !strokeActive {
                scene.sceneHistory?.end(strokeHistoryToken, changed: false)
                strokeHistoryToken = nil
            }
        }
        guard strokeActive, canEdit(with: strokeHistoryToken) else { return }
        if let point = layout.normalized(viewportPoint: event.location, clampOutside: false) {
            photography.moveDepthStroke(to: point)
        } else {
            photography.breakDepthStrokePath()
        }
    }

    private func canEdit(with token: UUID?) -> Bool {
        scene.sceneHistory?.owns(token) ?? true
    }

    private func finishStroke() {
        guard strokeActive else { return }
        guard !isComparingOriginalOcclusion, photography.photoSourceRevision == photoID else {
            cancelStroke()
            return
        }
        strokeActive = false
        defer { strokeHistoryToken = nil }
        guard canEdit(with: strokeHistoryToken) else { return }
        if maskStrokeBase != nil {
            maskStrokeBase = nil
            photography.finishOcclusionStroke()
            scene.sceneHistory?.end(strokeHistoryToken, changed: true)
            return
        }
        let changed = photography.activeStrokeChangesDepth
        photography.finishDepthStroke()
        scene.sceneHistory?.end(strokeHistoryToken, changed: changed)
    }

    private func cancelStroke() {
        guard strokeActive else { return }
        strokeActive = false
        ignoresRestOfStroke = true
        if let base = maskStrokeBase {
            maskStrokeBase = nil
            if canEdit(with: strokeHistoryToken), photography.photoSourceRevision == photoID {
                photography.cancelOcclusionStroke(strokeCount: base)
            }
            scene.sceneHistory?.end(strokeHistoryToken, changed: false)
        } else {
            photography.cancelDepthStroke(in: scene, photoID: photoID, historyToken: strokeHistoryToken)
        }
        strokeHistoryToken = nil
    }

    // MARK: BX-39 occlusion mask

    /// The object whose mask the brush paints: the chosen one, else the selected object, else the first.
    private var maskTarget: UUID? {
        if let id = tools.maskObjectID, scene.objects.contains(where: { $0.id == id }) { return id }
        if let id = scene.selection, scene.objects.contains(where: { $0.id == id }) { return id }
        return scene.objects.first?.id
    }

    private func maskStroke(at point: SIMD2<Float>, on target: UUID) -> Bool {
        photography.beginOcclusionStroke(on: target, mode: tools.maskMode, diameter: Float(tools.brushDiameter / 100),
                                         hardness: Float(tools.maskHardness / 100),
                                         opacity: Float(tools.maskOpacity / 100), at: point)
    }

    private func continueMaskStroke(_ event: DragGesture.Value, using layout: PhotoDepthCanvasLayout) {
        guard !isComparingOriginalOcclusion, !canvasKeyboard.suppressesEditing, !ignoresRestOfStroke, tools.isEditing,
              !isDrawingSelection, photography.photoSourceRevision == photoID, let target = maskTarget else { return }
        if !strokeActive {
            guard let start = layout.normalized(viewportPoint: event.startLocation, clampOutside: false) else { return }
            canvasKeyboard.takeFocus()
            strokeHistoryToken = scene.sceneHistory?.begin("涂写遮挡蒙版", onInterrupt: cancelStroke)
            guard canEdit(with: strokeHistoryToken) else {
                ignoresRestOfStroke = true
                return
            }
            let base = photography.occlusionMask(for: target)?.strokes.count ?? 0
            strokeActive = maskStroke(at: start, on: target)
            if strokeActive {
                maskStrokeBase = base
            } else {
                scene.sceneHistory?.end(strokeHistoryToken, changed: false)
                strokeHistoryToken = nil
            }
        }
        guard strokeActive, canEdit(with: strokeHistoryToken) else { return }
        if let point = layout.normalized(viewportPoint: event.location, clampOutside: false) {
            photography.moveOcclusionStroke(to: point)
        } else {
            photography.breakOcclusionStrokePath()
        }
    }

    /// A keyboard pick paints one dab, the same as a click with the brush at the cursor.
    private func paintMaskDab(at location: CGPoint, using layout: PhotoDepthCanvasLayout) {
        maskDabMessage = nil
        guard !canvasKeyboard.suppressesEditing, canApplySelectionDepthEdit, let target = maskTarget,
              let point = layout.normalized(viewportPoint: location) else { return }
        let token = scene.sceneHistory?.begin("涂写遮挡蒙版")
        guard canEdit(with: token) else { return }
        let painted = maskStroke(at: point, on: target)
        photography.finishOcclusionStroke()
        scene.sceneHistory?.end(token, changed: painted)
        guard painted else { return }
        maskDabMessage = switch tools.maskMode {
        case .hide: "已在光标处隐藏物体"
        case .reveal: "已在光标处显示物体"
        case .restore: "已在光标处恢复自动遮挡"
        }
    }

    private var maskControls: some View {
        let target = maskTarget
        let mask = target.flatMap { photography.occlusionMask(for: $0) }
        let short = Double(min(photo.color.width, photo.color.height))
        let feather = Double(mask?.featherFraction ?? 0) * 100
        let featherLabel = feather == 0 ? "关" : String(format: "%.1f%%（约%.0f像素）", feather, feather / 100 * short)
        let strength = Double(photography.occlusionSettings.blurStrength) * 100
        let strengthLabel = strength == 100 ? "自动" : strength == 0 ? "关" : "\(Int(strength.rounded()))%"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("蒙版物体", selection: Binding(get: { target }, set: { id in
                    editTools("选择遮挡蒙版物体") { $0.maskObjectID = id }
                })) {
                    ForEach(scene.objects, id: \.id) { object in
                        Text(object.name).tag(Optional(object.id))
                    }
                }
                .fixedSize()
                .help("遮挡蒙版按物体保存。导出PSD时，它与自动遮挡一起写入该物体图层的蒙版。")
                Picker("蒙版画笔", selection: setting(\.maskMode, action: "选择遮挡蒙版画笔")) {
                    Text("隐藏").tag(PhotoOcclusionMask.Mode.hide)
                    Text("显示").tag(PhotoOcclusionMask.Mode.reveal)
                    Text("自动").tag(PhotoOcclusionMask.Mode.restore)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("蒙版画笔")
                .help("隐藏：照片挡住物体。显示：物体露在照片前。自动：恢复按深度遮挡。画布有焦点时按X切换隐藏与显示。")
                Spacer()
                Button("清除蒙版") {
                    guard let target, !strokeActive else { return }
                    _ = scene.edit("清除遮挡蒙版") { photography.clearOcclusionMask(for: target) }
                }
                .disabled(mask?.strokes.isEmpty != false || strokeActive || scene.sceneHistory?.isBusy == true)
                .help("移除此物体涂写的全部笔画，回到按深度自动遮挡。可撤销。")
            }
            HStack(spacing: 8) {
                WorkspaceHistorySlider(scene: scene, value: sliderValue(\.brushDiameter), range: 1...20,
                                       title: "笔刷直径", action: "调整遮挡蒙版笔刷直径", step: 1)
                .frame(maxWidth: 160)
                .accessibilityValue("\(Int(tools.brushDiameter))%")
                .help("直径占照片短边的百分比。画布有焦点时按[或]调整。")
                Text("\(Int(tools.brushDiameter))%").monospacedDigit().accessibilityHidden(true)
                WorkspaceHistorySlider(scene: scene, value: sliderValue(\.maskHardness), range: 0...100,
                                       title: "硬度", action: "调整遮挡蒙版笔刷硬度", step: 1)
                .frame(maxWidth: 160)
                .accessibilityValue("\(Int(tools.maskHardness))%")
                .help("笔刷中心不衰减部分占半径的比例。0%边缘最柔和。")
                Text("\(Int(tools.maskHardness))%").monospacedDigit().accessibilityHidden(true)
                WorkspaceHistorySlider(scene: scene, value: sliderValue(\.maskOpacity), range: 1...100,
                                       title: "不透明度", action: "调整遮挡蒙版笔刷不透明度", step: 1)
                .frame(maxWidth: 160)
                .accessibilityValue("\(Int(tools.maskOpacity))%")
                .help("一笔能达到的最大强度。同一笔内来回涂不会叠加。")
                Text("\(Int(tools.maskOpacity))%").monospacedDigit().accessibilityHidden(true)
            }
            HStack(spacing: 8) {
                WorkspaceHistorySlider(scene: scene, value: Binding(get: { feather }, set: { value in
                    guard let target else { return }
                    photography.setOcclusionFeather(Float(value / 100), for: target)
                }), range: 0...5, title: "蒙版羽化", action: "调整遮挡蒙版羽化", step: 0.1)
                .frame(maxWidth: 160)
                .disabled(target == nil)
                .accessibilityValue(featherLabel)
                .help("对此物体的整个遮挡蒙版（含自动遮挡和涂写）做高斯柔化，随时可改。占照片短边的百分比。")
                Text(featherLabel).monospacedDigit().accessibilityHidden(true)
                Spacer()
                WorkspaceHistorySlider(scene: scene, value: Binding(get: { strength }, set: { value in
                    photography.setOcclusionBlurStrength(Float(value / 100))
                }), range: 0...300, title: "遮挡虚化", action: "调整遮挡虚化", step: 5)
                .frame(maxWidth: 160)
                .accessibilityValue(strength == 100 ? "自动，100%" : strengthLabel)
                .help("按照片本身的景深虚化遮挡边缘：照片中已失焦的部分挡住物体时，边缘随之变柔，对焦清晰处保持锐利。自动为100%，0%关闭。")
                Text(strengthLabel).monospacedDigit().accessibilityHidden(true)
                Button("自动") {
                    _ = scene.edit("恢复自动遮挡虚化") { photography.setOcclusionBlurStrength(1) }
                }
                .disabled(strength == 100)
                .help("恢复按照片测得的遮挡虚化。")
            }
        }
        .disabled(isDrawingSelection)
    }


    private func updateOverlay(highlightingEdits: Bool) async {
        guard tools.displayMode == .overlay, let source = photo.depth else { return }
        var colorRange: (near: Float, far: Float)?
        for await revision in Observations({ photography.depthEditRevision }) {
            guard !Task.isCancelled, photography.photoSourceRevision == photoID else { return }
            let renderedRevision = OverlayRevision(depth: revision, highlightsEdits: highlightingEdits)
            guard renderedRevision != overlayRevision, let depth = photography.compositingDepth?.map else { continue }
            let previousRange = colorRange
            let rendering = Task.detached(priority: .userInitiated) {
                let range = previousRange ?? source.depthOverlayColorRange
                let image = depth.depthOverlay(reference: source, highlightingEdits: highlightingEdits, colorRange: range)
                return (image, range)
            }
            let (image, range) = await withTaskCancellationHandler {
                await rendering.value
            } onCancel: {
                rendering.cancel()
            }
            guard !Task.isCancelled, photography.photoSourceRevision == photoID else { return }
            colorRange = range
            overlay = image
            overlayRevision = renderedRevision
        }
    }

    private func updateOcclusion(useOriginalDepth: Bool) async {
        guard photography.depthScale != nil else { return }
        occlusionFrame = nil
        occlusionError = nil
        let session = scene.projectSession
        func isActive() -> Bool {
            !Task.isCancelled && scene.projectSession === session && photography.photoSourceRevision == photoID &&
                tools.displayMode == .occlusion && isComparingOriginalOcclusion == useOriginalDepth
        }
        func inputs() -> OcclusionInputs {
            OcclusionInputs(revision: photography.revision, history: scene.sceneHistory?.cursor,
                            maskDetail: tools.tool == .occlusionMask, hdr: photography.isHDREnabled)
        }
        // Each render reads the latest depth map. Observation coalesces edits
        // made while a frame is in flight so only one preview renders at a time.
        for await requested in Observations({ inputs() }) {
            guard isActive() else { return }
            do {
                let image = try await renderOcclusion(useOriginalDepth)
                guard isActive() else { return }
                let current = inputs()
                // A completed stroke, history move or display change supersedes the frame. During an active
                // stroke, successive snapshots still provide feedback even when the pointer is moving faster.
                guard requested.history == current.history, requested.maskDetail == current.maskDetail,
                      requested.hdr == current.hdr, requested.revision == current.revision || strokeActive else { continue }
                occlusionFrame = (image, useOriginalDepth)
                occlusionError = nil
            } catch is CancellationError {
                return
            } catch {
                guard isActive() else { return }
                guard requested == inputs() else { continue }
                occlusionError = error.localizedDescription
            }
        }
    }
}

private struct PhotoDepthCanvasKeyboard: NSViewRepresentable {
    let view: PhotoDepthCanvasKeyView
    /// What VoiceOver reads when Tab or a click gives the canvas keyboard focus, as for the SwiftUI canvas.
    let label: String
    let hint: String
    /// The keyboard pick cursor's position and the depth under it; empty while no cursor shows.
    let value: String
    let handleKey: (String) -> Bool
    let onFocusLost: () -> Void
    let onNavigationStart: () -> Void
    let navigate: (PhotoDepthCanvasViewport.Motion, CGSize) -> Void
    let fit: () -> Void
    let samplePoint: (CGPoint, CGSize) -> SIMD2<Float>?
    let sampleDepth: (SIMD2<Float>) -> Void
    let invertSelection: () -> Bool
    let clearSelection: () -> Bool
    let moveCursor: (CGSize, CGSize) -> Bool
    let pickAtCursor: (CGSize, Bool) -> Bool

    func makeNSView(context: Context) -> PhotoDepthCanvasKeyView { view }

    func updateNSView(_ view: PhotoDepthCanvasKeyView, context: Context) {
        view.setAccessibilityLabel("深度编辑画布：" + label)
        view.setAccessibilityHelp(hint)
        if (view.accessibilityValue() as? String ?? "") != value {
            view.setAccessibilityValue(value)
            NSAccessibility.post(element: view, notification: .valueChanged)
        }
        view.handleKey = handleKey
        view.onFocusLost = onFocusLost
        view.onNavigationStart = onNavigationStart
        view.navigate = navigate
        view.fit = fit
        view.samplePoint = samplePoint
        view.sampleDepth = sampleDepth
        view.invertSelection = invertSelection
        view.clearSelection = clearSelection
        view.moveCursor = moveCursor
        view.pickAtCursor = pickAtCursor
    }

    static func dismantleNSView(_ view: PhotoDepthCanvasKeyView, coordinator: ()) {
        view.handleKey = nil
        view.onFocusLost = nil
        view.onNavigationStart = nil
        view.navigate = nil
        view.fit = nil
        view.samplePoint = nil
        view.sampleDepth = nil
        view.invertSelection = nil
        view.clearSelection = nil
        view.moveCursor = nil
        view.pickAtCursor = nil
    }
}

final class PhotoDepthCanvasKeyView: NSView {
    private static let shortcutModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    private static let clickTolerance: CGFloat = 3

    private struct PointerPress {
        var location: CGPoint
        let forwardedDown: Bool
        var sampleOrigin: CGPoint?
    }

    fileprivate var handleKey: ((String) -> Bool)?
    fileprivate var onFocusLost: (() -> Void)?
    fileprivate var onNavigationStart: (() -> Void)?
    fileprivate var navigate: ((PhotoDepthCanvasViewport.Motion, CGSize) -> Void)?
    fileprivate var fit: (() -> Void)?
    fileprivate var samplePoint: ((CGPoint, CGSize) -> SIMD2<Float>?)?
    fileprivate var sampleDepth: ((SIMD2<Float>) -> Void)?
    fileprivate var invertSelection: (() -> Bool)?
    fileprivate var clearSelection: (() -> Bool)?
    /// Moves the keyboard pick cursor by a canvas-point delta in a canvas of the given size.
    fileprivate var moveCursor: ((CGSize, CGSize) -> Bool)?
    /// Picks at the keyboard cursor; the flag lets Return show a hidden cursor first.
    fileprivate var pickAtCursor: ((CGSize, Bool) -> Bool)?
    private var monitor: Any?
    private var holdsSpace = false
    /// Whether the held Space panned or zoomed. A Space tap that did neither picks at the keyboard cursor.
    private var spaceNavigated = false
    private var press: PointerPress?
    private(set) var suppressesEditing = false

    var isNavigating: Bool { holdsSpace || (press != nil && suppressesEditing) }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    // As the 3D viewport does: with Full Keyboard Access, keyboard focus shows the system focus ring.
    override var focusRingMaskBounds: NSRect { NSApp?.isFullKeyboardAccessEnabled == true ? bounds : .zero }
    override func drawFocusRingMask() { bounds.fill() }

    /// A keyboard pick is not part of any pointer press, so a finished press no longer suppresses editing.
    private func pickWithKeyboard(reveal: Bool) -> Bool {
        guard press == nil, !holdsSpace, let pickAtCursor else { return false }
        suppressesEditing = false
        return pickAtCursor(bounds.size, reveal)
    }

    // The SwiftUI canvas owns all pointer input, including the click that gives this view focus.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        holdsSpace = false
        press = nil
        suppressesEditing = false
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .magnify]) {
            [weak self] event in
            guard let self else { return event }
            return self.routePointerEvent(event)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if holdsSpace { addCursorRect(bounds, cursor: press == nil ? .openHand : .closedHand) }
    }

    func takeFocus() {
        guard let window, window.firstResponder !== self else { return }
        window.makeFirstResponder(self)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onFocusLost?()
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        performCanvasShortcut(event) || super.performKeyEquivalent(with: event)
    }

    private func performCanvasShortcut(_ event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true, window?.firstResponder === self, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let modifiers = event.modifierFlags.intersection(Self.shortcutModifiers)
        if key == "0", modifiers == .command, let fit {
            if !event.isARepeat { fit() }
            return true
        }
        if (key == "=" || key == "+"), (modifiers == .command || modifiers == [.command, .shift]), let navigate {
            interruptPress()
            navigate(.zoom(1.2, at: CGPoint(x: bounds.midX, y: bounds.midY)), bounds.size)
            return true
        }
        if key == "-", modifiers == .command, let navigate {
            interruptPress()
            navigate(.zoom(1 / 1.2, at: CGPoint(x: bounds.midX, y: bounds.midY)), bounds.size)
            return true
        }
        if key == "d", modifiers == .command, let clearSelection {
            return event.isARepeat || clearSelection()
        }
        if key == "i", modifiers == [.command, .shift], let invertSelection {
            return event.isARepeat || invertSelection()
        }
        return false
    }

    override func keyDown(with event: NSEvent) {
        if performCanvasShortcut(event) { return }
        if window?.firstResponder === self, event.charactersIgnoringModifiers == "\u{1b}", press?.sampleOrigin != nil {
            press?.sampleOrigin = nil
            return
        }
        if window?.firstResponder === self, let command = PhotoKeyboardPickCommand(event, spacePicks: false) {
            switch command {
            case .move(let delta):
                if press == nil, !holdsSpace, moveCursor?(delta, bounds.size) == true { return }
            case .pick:
                if !event.isARepeat, pickWithKeyboard(reveal: true) { return }
            case .cancel:
                break // The canvas's Esc handling below cancels a stroke or selection first, then hides the cursor.
            }
        }
        guard window?.firstResponder === self,
              event.modifierFlags.intersection(Self.shortcutModifiers).isEmpty,
              let characters = event.charactersIgnoringModifiers else {
            super.keyDown(with: event)
            return
        }
        if characters == " " {
            if !holdsSpace, !event.isARepeat {
                holdsSpace = true
                spaceNavigated = false
                interruptPress()
                window?.invalidateCursorRects(for: self)
            }
            return
        }
        if (!event.isARepeat || characters == "[" || characters == "]"), handleKey?(characters.lowercased()) == true { return }
        super.keyDown(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        if event.modifierFlags.intersection(Self.shortcutModifiers) != .option { press?.sampleOrigin = nil }
        super.flagsChanged(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if holdsSpace, event.charactersIgnoringModifiers == " " {
            holdsSpace = false
            window?.invalidateCursorRects(for: self)
            // Holding Space pans with the pointer; tapping it picks at a cursor already shown, as Return does.
            if !spaceNavigated, window?.firstResponder === self { _ = pickWithKeyboard(reveal: false) }
        } else {
            super.keyUp(with: event)
        }
    }

    func releaseSpace() {
        holdsSpace = false
        press?.sampleOrigin = nil
        if press != nil { suppressesEditing = true }
        window?.invalidateCursorRects(for: self)
    }

    private func interruptPress() {
        press?.sampleOrigin = nil
        if press != nil { suppressesEditing = true }
        onNavigationStart?()
    }

    func routePointerEvent(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window, let navigate else { return event }
        let point = convert(event.locationInWindow, from: nil)
        if holdsSpace, [.leftMouseDown, .scrollWheel, .magnify].contains(event.type) { spaceNavigated = true }
        switch event.type {
        case .leftMouseDown:
            press = nil
            guard bounds.contains(point) else { return event }
            let sampling = !holdsSpace && event.modifierFlags.intersection(Self.shortcutModifiers) == .option &&
                samplePoint?(point, bounds.size) != nil
            suppressesEditing = holdsSpace || sampling
            press = PointerPress(location: point, forwardedDown: !suppressesEditing, sampleOrigin: sampling ? point : nil)
            if !suppressesEditing { return event }
            if sampling { takeFocus() }
            if holdsSpace { window.invalidateCursorRects(for: self) }
        case .leftMouseDragged:
            guard let previous = press?.location else { return event }
            press?.location = point
            if let origin = press?.sampleOrigin, hypot(point.x - origin.x, point.y - origin.y) > Self.clickTolerance {
                press?.sampleOrigin = nil
            }
            if holdsSpace { navigate(.pan(CGSize(width: point.x - previous.x, height: point.y - previous.y)), bounds.size) }
            if !suppressesEditing { return event }
        case .leftMouseUp:
            guard let completed = press else { return event }
            press = nil
            if holdsSpace { window.invalidateCursorRects(for: self) }
            // A press that reached SwiftUI needs its release to close the old recognizer.
            if completed.forwardedDown { return event }
            if let origin = completed.sampleOrigin, window.firstResponder === self,
               event.modifierFlags.intersection(Self.shortcutModifiers) == .option,
               hypot(point.x - origin.x, point.y - origin.y) <= Self.clickTolerance,
               let sample = samplePoint?(point, bounds.size) {
                sampleDepth?(sample)
            }
        case .scrollWheel:
            return scrollCanvas(with: event, at: point) ? nil : event
        case .magnify:
            guard bounds.contains(point), event.magnification != 0 else { return event }
            interruptPress()
            navigate(.zoom(1 + event.magnification, at: point), bounds.size)
        default:
            return event
        }
        return nil
    }

    func scrollCanvas(with event: NSEvent, at point: CGPoint) -> Bool {
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        guard let navigate, bounds.contains(point), dx != 0 || dy != 0 else { return false }
        if !event.momentumPhase.isEmpty, press?.forwardedDown == true, !suppressesEditing { return true }
        interruptPress()
        if event.hasPreciseScrollingDeltas {
            navigate(.pan(CGSize(width: dx, height: -dy)), bounds.size)
        } else {
            let delta = max(-10, min(10, dy == 0 ? dx : dy))
            navigate(.zoom(exp(delta * 0.12), at: point), bounds.size)
        }
        return true
    }
}
