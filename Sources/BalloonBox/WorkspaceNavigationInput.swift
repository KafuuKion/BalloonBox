import AppKit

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
