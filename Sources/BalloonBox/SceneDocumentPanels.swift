import AppKit
import UniformTypeIdentifiers

@MainActor
enum SceneDocumentPanels {
    private static let projectExtension = "bbproj"
    private static let projectType = UTType(filenameExtension: projectExtension)!

    static func chooseOpen() async -> URL? {
        await selectedURL(from: openPanel(title: "打开项目", types: [projectType, .json]))
    }

    static func chooseResource(for record: SceneDocument.Object) async -> URL? {
        let panel = openPanel(title: "重新关联「\(record.name)」", types: [.usdz])
        if record.resource?.sha256 == nil {
            panel.prompt = "确认关联"
            panel.message = "此场景没有原资源的内容校验值，无法核对所选文件。确认关联会把所选USDZ用于原对象。"
        } else {
            panel.prompt = "重新关联"
            panel.message = "请选择与原资源内容相同的USDZ。"
        }
        return await selectedURL(from: panel)
    }

    static func chooseAvatarResource(for record: SceneDocument.Avatar) async -> URL? {
        let panel = openPanel(title: "重新关联「\(record.resource.filename)」", types: ["vrm", "glb"].compactMap { UTType(filenameExtension: $0) })
        panel.prompt = "重新关联"
        panel.message = "请选择与原件内容相同的VRM文件。已有位置、姿势和动作不会重置。"
        return await selectedURL(from: panel)
    }

    static func choosePhotoResource(for record: SceneDocument.Photography) async -> URL? {
        let panel = openPanel(title: "重新关联「\(record.resource.filename)」", types: [.image])
        panel.prompt = "重新关联"
        panel.message = "请选择原照片或内容相同的副本。现有取景、深度修正和估光不会重置。"
        return await selectedURL(from: panel)
    }

    static func chooseSave() async -> URL? {
        let panel = NSSavePanel()
        panel.title = "保存项目"
        panel.allowedContentTypes = [projectType]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "未命名.\(projectExtension)"
        return await selectedURL(from: panel)
    }

    private static func openPanel(title: String, types: [UTType]) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = title
        panel.allowedContentTypes = types
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        return panel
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
