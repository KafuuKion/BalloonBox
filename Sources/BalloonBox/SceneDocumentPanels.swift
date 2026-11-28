import AppKit
import UniformTypeIdentifiers

@MainActor
enum SceneDocumentPanels {
    private static let projectType = UTType(exportedAs: "local.balloonbox.project", conformingTo: .data)
    private static let compressedProjectType = UTType(exportedAs: "local.balloonbox.project-gzip", conformingTo: .data)

    struct SaveSelection {
        let url: URL
        let embedPhoto: Bool
        let compressed: Bool
    }

    static func chooseOpen() async -> URL? {
        let panel = openPanel(title: "打开项目", type: projectType)
        panel.allowedContentTypes = [projectType, compressedProjectType, .json]
        return await selectedURL(from: panel)
    }

    static func chooseResource(for record: SceneDocument.Object) async -> URL? {
        let panel = openPanel(title: "重新关联「\(record.name)」", type: .usdz)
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
        let panel = openPanel(title: "重新关联「\(record.resource.filename)」", type: .data)
        panel.allowedContentTypes = ["vrm", "glb"].compactMap { UTType(filenameExtension: $0) }
        panel.prompt = "重新关联"
        panel.message = "请选择与原件内容相同的VRM文件。已有位置、姿势和动作不会重置。"
        return await selectedURL(from: panel)
    }

    static func choosePhotoResource(for record: SceneDocument.Photography) async -> URL? {
        let panel = openPanel(title: "重新关联「\(record.resource.filename)」", type: .image)
        panel.prompt = "重新关联"
        panel.message = "请选择原照片或内容相同的副本。现有取景、深度修正和估光不会重置。"
        return await selectedURL(from: panel)
    }

    static func chooseSave(hasPhoto: Bool, canEmbedPhoto: Bool, embedPhoto: Bool, compressed: Bool) async -> SaveSelection? {
        let panel = NSSavePanel()
        panel.title = "保存项目"
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "未命名"
        let options = SaveAccessory(panel: panel, hasPhoto: hasPhoto, canEmbedPhoto: canEmbedPhoto,
                                    embedPhoto: embedPhoto, compressed: compressed)
        guard let url = await selectedURL(from: panel) else { return nil }
        return SaveSelection(url: url, embedPhoto: options.embedPhoto.isEnabled && options.embedPhoto.state == .on,
                             compressed: options.compress.state == .on)
    }

    @MainActor
    private final class SaveAccessory: NSObject {
        private weak var panel: NSSavePanel?
        let embedPhoto = NSButton(checkboxWithTitle: "内嵌背景原图", target: nil, action: nil)
        let compress = NSButton(checkboxWithTitle: "使用 gzip 压缩项目", target: nil, action: nil)

        init(panel: NSSavePanel, hasPhoto: Bool, canEmbedPhoto: Bool, embedPhoto: Bool, compressed: Bool) {
            self.panel = panel
            super.init()
            self.embedPhoto.isEnabled = canEmbedPhoto
            self.embedPhoto.state = canEmbedPhoto && embedPhoto ? .on : .off
            self.embedPhoto.toolTip = canEmbedPhoto ? "将背景原图随项目保存，保留 HDR、深度和拍摄信息。"
                : "请先导入或重新关联可核对的背景原图。"
            compress.state = compressed ? .on : .off
            compress.toolTip = "以 .bbprojgz 保存，可在 BalloonBox 和 Finder 快照中打开。"
            compress.target = self
            compress.action = #selector(updateFormat)
            let controls = NSStackView(views: hasPhoto ? [self.embedPhoto, compress] : [compress])
            controls.orientation = .vertical
            controls.alignment = .leading
            controls.spacing = 6
            controls.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
            controls.setFrameSize(controls.fittingSize)
            panel.accessoryView = controls
            updateFormat()
        }

        @objc private func updateFormat() {
            guard let panel else { return }
            let name = panel.nameFieldStringValue
            let basename = [".bbprojgz", ".bbproj"].first { name.lowercased().hasSuffix($0) }
                .map { String(name.dropLast($0.count)) } ?? name
            let compressed = compress.state == .on
            panel.allowedContentTypes = [compressed ? compressedProjectType : projectType]
            panel.nameFieldStringValue = basename + (compressed ? ".bbprojgz" : ".bbproj")
        }
    }

    private static func openPanel(title: String, type: UTType) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = title
        panel.allowedContentTypes = [type]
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
