import AppKit
import SwiftUI

struct WorkspaceDepthUndo {
    let photography: PhotoBackground
    let photoID: UUID
}

private struct WorkspaceDepthUndoKey: FocusedValueKey {
    typealias Value = WorkspaceDepthUndo
}

extension FocusedValues {
    var workspaceDepthUndo: WorkspaceDepthUndo? {
        get { self[WorkspaceDepthUndoKey.self] }
        set { self[WorkspaceDepthUndoKey.self] = newValue }
    }
}

@MainActor
enum WorkspaceUndoCommand: String {
    case undo, redo

    @discardableResult
    func perform(in keyWindow: NSWindow?, depth: WorkspaceDepthUndo? = nil) -> Bool {
        guard let keyWindow else { return false }
        let window = keyWindow.attachedSheet ?? keyWindow
        guard let responder = window.firstResponder else { return false }
        let action = Selector(rawValue + ":")
        if responder is NSText || responder is NSControl || window is NSPanel || window.sheetParent != nil || window !== keyWindow {
            // A native editor keeps its shortcut even when its local history is empty.
            return responder.tryToPerform(action, with: nil)
        }
        if let depth, depth.photography.showsPreview, depth.photoID == depth.photography.photoSourceRevision {
            guard self == .undo else { return false }
            depth.photography.finishDepthStroke()
            guard depth.photography.canUndoDepthStroke else { return false }
            depth.photography.undoDepthStroke()
            return true
        }
        return responder.tryToPerform(action, with: nil)
    }
}

struct WorkspaceUndoCommands: Commands {
    @FocusedValue(\.workspaceDepthUndo) private var depth

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("撤回") { WorkspaceUndoCommand.undo.perform(in: NSApp.keyWindow, depth: depth) }
                .keyboardShortcut("z", modifiers: .command)
            Button("重做") { WorkspaceUndoCommand.redo.perform(in: NSApp.keyWindow, depth: depth) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
    }
}
