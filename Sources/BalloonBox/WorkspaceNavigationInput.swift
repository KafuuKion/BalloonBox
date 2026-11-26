import AppKit

enum WorkspaceNavigationCommand: String, CaseIterable, Identifiable {
    case orbitLeft = "向左环绕", orbitRight = "向右环绕", orbitUp = "向上环绕", orbitDown = "向下环绕"
    case panLeft = "向左平移", panRight = "向右平移", panUp = "向上平移", panDown = "向下平移"
    case zoomIn = "放大", zoomOut = "缩小"
    case frameSelected = "聚焦选中物体"

    var id: Self { self }

    private var direction: SIMD2<Float> {
        switch self {
        case .orbitLeft, .panLeft: [-1, 0]
        case .orbitRight, .panRight: [1, 0]
        case .orbitUp, .panUp: [0, 1]
        case .orbitDown, .panDown: [0, -1]
        case .zoomIn, .zoomOut, .frameSelected: .zero
        }
    }

    @MainActor
    @discardableResult
    func perform(in scene: SceneState, viewportSize: CGSize, navigationEnabled: Bool) -> Bool {
        guard navigationEnabled else { return false }
        let before = scene.editorCamera
        var next = before
        let action: WorkspaceCameraAction
        switch self {
        case .orbitLeft, .orbitRight, .orbitUp, .orbitDown:
            let angles = direction * (Float.pi / 12)
            next.orbit(yawDelta: angles.x, tiltDelta: angles.y)
            action = .orbit
        case .panLeft, .panRight, .panUp, .panDown:
            let offset = direction * 24
            next.pan(horizontalPoints: offset.x, verticalPoints: offset.y,
                     viewportWidth: Float(viewportSize.width), viewportHeight: Float(viewportSize.height))
            action = .pan
        case .zoomIn, .zoomOut:
            next.zoom(logarithmicDelta: self == .zoomIn ? -0.12 : 0.12, target: scene.selectedObject)
            action = .zoom
        case .frameSelected:
            guard let target = scene.selectedObject, viewportSize.width.isFinite, viewportSize.height.isFinite,
                  viewportSize.width > 0, viewportSize.height > 0 else { return false }
            next.frame(target, aspectRatio: Float(viewportSize.width / viewportSize.height))
            action = .frame
        }
        scene.applyViewCamera(next, action: action)
        return scene.editorCamera != before
    }
}

enum WorkspaceNavigationKey {
    case left, right, up, down, zoomIn, zoomOut

    init?(event: NSEvent) {
        guard event.type == .keyDown || event.type == .keyUp else { return nil }
        let modifiers = event.modifierFlags
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }

        let characters = event.charactersIgnoringModifiers
        if characters == "+" || characters == "=" {
            self = .zoomIn
            return
        }
        guard !modifiers.contains(.shift) else { return nil }
        if characters == "-" {
            self = .zoomOut
            return
        }

        switch event.specialKey {
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        case .upArrow: self = .up
        case .downArrow: self = .down
        default: return nil
        }
    }
}
