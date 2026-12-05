import AppKit
import SwiftUI

private struct WorkspaceEditSceneKey: FocusedValueKey {
    typealias Value = SceneState
}

extension FocusedValues {
    var workspaceEditScene: SceneState? {
        get { self[WorkspaceEditSceneKey.self] }
        set { self[WorkspaceEditSceneKey.self] = newValue }
    }
}

@MainActor
enum WorkspaceUndoCommand: String {
    case undo, redo

    @discardableResult
    func perform(in keyWindow: NSWindow?, history: ProjectActionHistory?) -> Bool {
        guard let keyWindow else { return false }
        let window = keyWindow.attachedSheet ?? keyWindow
        guard let responder = window.firstResponder else { return false }
        let action = Selector(rawValue + ":")
        let navigatingDuringImport = history?.isLoadingImport == true
        if window is NSPanel || window.sheetParent != nil || window !== keyWindow ||
            (!navigatingDuringImport && WorkspaceKeyboardFocus.isTextEditing(responder) &&
             !WorkspaceKeyboardFocus.isIdleCoordinateField(responder)) {
            // A native editor keeps its shortcut even when its local history is empty.
            return responder.tryToPerform(action, with: nil)
        }
        guard let history else { return false }
        do {
            switch self {
            case .undo:
                guard history.canUndo else { return false }
                try history.undoNow()
            case .redo:
                guard history.canRedo else { return false }
                try history.redoNow()
            }
            return true
        } catch { return false }
    }
}

@MainActor
enum WorkspaceSceneSelectionCommand {
    @discardableResult
    static func remove(in window: NSWindow?, event: NSEvent?, scene: SceneState) -> Bool {
        guard canHandle(in: window),
              event?.isARepeat != true, let history = scene.sceneHistory else { return false }
        return history.removeSceneObjects(scene.listSelectionIDs)
    }

    static func cancel(in window: NSWindow?, scene: SceneState) {
        guard canHandle(in: window), !scene.listSelectionIDs.isEmpty else { return }
        scene.edit("取消选择") { scene.selectWorkspaceRows([]) }
    }

    private static func canHandle(in window: NSWindow?) -> Bool {
        guard let window, !(window is NSPanel), window.sheetParent == nil, window.attachedSheet == nil,
              let responder = window.firstResponder else { return false }
        return !WorkspaceKeyboardFocus.isTextEditing(responder)
    }
}

@MainActor
private enum WorkspaceKeyboardFocus {
    static func isTextEditing(_ responder: NSResponder) -> Bool {
        if responder is NSText { return true }
        if let field = responder as? NSTextField {
            return field.isEditable || field.isSelectable
        }
        return (responder as? NSControl)?.currentEditor() != nil
    }

    /// A focused inspector number field with nothing typed since it last committed. Its text history holds nothing a
    /// person would take back there, so ⌘Z after Return undoes the committed value, as in Keynote's or Xcode's inspector.
    static func isIdleCoordinateField(_ responder: NSResponder) -> Bool {
        let field = ((responder as? NSTextView)?.delegate as? LiveCoordinateTextField) ?? (responder as? LiveCoordinateTextField)
        return field.map { !$0.holdsTypedValue } ?? false
    }
}

struct WorkspaceUndoCommands: Commands {
    @FocusedValue(\.workspaceEditScene) private var scene

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("撤回") { WorkspaceUndoCommand.undo.perform(in: NSApp.keyWindow, history: scene?.sceneHistory) }
                .keyboardShortcut("z", modifiers: .command)
            Button("重做") { WorkspaceUndoCommand.redo.perform(in: NSApp.keyWindow, history: scene?.sceneHistory) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
    }
}
