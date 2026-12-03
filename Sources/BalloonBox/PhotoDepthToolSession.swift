import Foundation

/// Per-photo editor state retained by the workspace history.
struct PhotoDepthToolSession: Equatable {
    enum DisplayMode {
        case original, overlay, occlusion

        var accessibilityLabel: String {
            switch self {
            case .original: "原始照片"
            case .overlay: "照片及深度叠加"
            case .occlusion: "实时遮挡预览"
            }
        }
    }

    /// `occlusionMask` paints the BX-39 per-object override over the automatic depth occlusion.
    enum Tool { case sample, paint, restore, gradient, soften, occlusionMask }

    enum SelectionTool { case lasso, polygon }

    struct Sample: Equatable {
        let point: SIMD2<Float>
        let value: Float
    }

    var isEditing = false
    var displayMode = DisplayMode.overlay
    var tool = Tool.sample
    var sample: Sample?
    var gradientStart: Sample?
    var gradientEnd: Sample?
    var brushDiameter = 6.0
    var edgeSoftness = 0.0
    var softenWidth = 3.0
    var preservesGradient = false
    // Occlusion mask brush, Photoshop-style: hide (black), reveal (white) or back to automatic.
    var maskMode = PhotoOcclusionMask.Mode.hide
    var maskObjectID: UUID?
    var maskHardness = 50.0
    var maskOpacity = 100.0
    var selectionTool = SelectionTool.lasso
    var selectionHistory = PhotoDepthSelectionHistory()
    var selection: PhotoDepthSelection? {
        get { selectionHistory.current }
        set { selectionHistory.commit(newValue) }
    }
    var draftVertices: [SIMD2<Float>]?

    var gradient: PhotoDepthGradient? {
        guard let gradientStart, let gradientEnd else { return nil }
        return PhotoDepthGradient(start: gradientStart.point, startDepth: gradientStart.value,
                                  end: gradientEnd.point, endDepth: gradientEnd.value)
    }

    mutating func clearGradientSamples() {
        gradientStart = nil
        gradientEnd = nil
    }
}

extension PhotoBackground {
    func setDepthDisplayMode(_ mode: PhotoDepthToolSession.DisplayMode, photoID: UUID) {
        guard photoSourceRevision == photoID, depthTools.isEditing, depthTools.displayMode != mode,
              mode != .occlusion || depthScale != nil else { return }
        depthTools.displayMode = mode
    }

    func editDepthTools(in scene: SceneState, photoID: UUID, action: String,
                        _ update: (inout PhotoDepthToolSession) -> Void) {
        guard photoSourceRevision == photoID, depthTools.isEditing else { return }
        var result = depthTools
        update(&result)
        guard result != depthTools else { return }
        scene.edit(action) { depthTools = result }
    }

    func invertDepthSelection(in scene: SceneState, photoID: UUID) -> Bool {
        guard photoSourceRevision == photoID, depthTools.isEditing, depthTools.draftVertices == nil,
              scene.sceneHistory?.isBusy != true, let selection = depthTools.selection else { return false }
        let inverted = selection.inverted()
        editDepthTools(in: scene, photoID: photoID, action: "反选深度选区") { $0.selection = inverted }
        return depthTools.selection == inverted
    }

    func fillSelectedWithSampledDepth(in scene: SceneState, photoID: UUID) -> Bool {
        guard photoSourceRevision == photoID, depthTools.isEditing, depthTools.tool == .paint,
              depthTools.draftVertices == nil, let selection = depthTools.selection, let sample = depthTools.sample else { return false }
        let token = scene.sceneHistory?.begin("将取样深度填入选区")
        if let history = scene.sceneHistory, !history.owns(token) { return false }
        let changed = fillDepth(sample.value, in: selection)
        let committed = scene.sceneHistory?.end(token, changed: changed) ?? true
        return changed && committed
    }

    func restoreSelectedOriginalDepth(in scene: SceneState, photoID: UUID) -> Bool {
        guard photoSourceRevision == photoID, depthTools.isEditing, depthTools.tool == .restore,
              depthTools.draftVertices == nil, let selection = depthTools.selection else { return false }
        let token = scene.sceneHistory?.begin("恢复选区原深度")
        if let history = scene.sceneHistory, !history.owns(token) { return false }
        let changed = restoreOriginalDepth(in: selection)
        let committed = scene.sceneHistory?.end(token, changed: changed) ?? true
        return changed && committed
    }

    @discardableResult
    func applySelectedDepthGradient(in scene: SceneState, photoID: UUID) -> Bool {
        guard photoSourceRevision == photoID, depthTools.isEditing, depthTools.draftVertices == nil,
              let selection = depthTools.selection, let gradient = depthTools.gradient else { return false }
        let token = scene.sceneHistory?.begin("应用深度渐变")
        if let history = scene.sceneHistory, !history.owns(token) { return false }
        let feather = Float(depthTools.brushDiameter / 200) * Float(depthTools.edgeSoftness / 100)
        let changed = fillDepthGradient(gradient, selection: selection, feather: feather)
        if changed { depthTools.clearGradientSamples() }
        let committed = scene.sceneHistory?.end(token, changed: changed) ?? true
        return changed && committed
    }

    @discardableResult
    func applySelectedDepthSoftening(in scene: SceneState, photoID: UUID) -> Bool {
        guard photoSourceRevision == photoID, depthTools.isEditing, depthTools.tool == .soften,
              depthTools.draftVertices == nil, let selection = depthTools.selection else { return false }
        let token = scene.sceneHistory?.begin("应用深度柔化")
        if let history = scene.sceneHistory, !history.owns(token) { return false }
        let changed = softenDepthTransition(in: selection, width: Float(depthTools.softenWidth / 100))
        let committed = scene.sceneHistory?.end(token, changed: changed) ?? true
        return changed && committed
    }
}
