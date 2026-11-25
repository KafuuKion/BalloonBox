import AppKit
import UniformTypeIdentifiers

@MainActor
enum SceneDocumentPanels {
    static func chooseOpen() async -> URL? {
        let panel = NSOpenPanel()
        panel.title = "打开场景"
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        return await selectedURL(from: panel)
    }

    static func chooseSave() async -> URL? {
        let panel = NSSavePanel()
        panel.title = "保存场景"
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "未命名.balloonbox.json"
        return await selectedURL(from: panel)
    }

    private static func selectedURL(from panel: NSSavePanel) async -> URL? {
        let response: NSApplication.ModalResponse
        if let window = NSApp?.keyWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        return response == .OK ? panel.url : nil
    }
}
