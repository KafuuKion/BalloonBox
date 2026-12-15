import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum SceneDocumentPanels {
    private enum Format: String, CaseIterable {
        case project = "bbproj"
        case gzip = "bbprojgz"

        var contentType: UTType {
            let identifier = self == .gzip ? "local.balloonbox.project-gzip" : "local.balloonbox.project"
            return UTType(exportedAs: identifier, conformingTo: .data)
        }

        var suffix: String { "." + rawValue }
    }

    struct SaveSelection {
        let url: URL
        let embedPhoto: Bool
        let compressed: Bool
    }

    struct ProjectLocation: Codable, Equatable, Sendable {
        let url: URL
        let bookmark: Data?
        let diskVersion: ProjectAttachmentArchive.DestinationIdentity?
    }

    /// One open document across edits. Save As updates its target without changing its history identity.
    @MainActor @Observable
    final class ProjectSession {
        struct PendingModelRole {
            let id = UUID()
            let model: ImportedModel
            let dropBatch: UUID
        }

        var modelsNeedingRole: [PendingModelRole] = []
        private(set) var file: ProjectFile?
        private(set) var savedDocument: SceneDocument?
        private(set) var embedPhoto = false
        private(set) var compressed = false
        /// Background originals this project has read from or written into its file, by content fingerprint.
        /// Undo and redo bring back earlier photos, not earlier files, so these stay outside history snapshots.
        @ObservationIgnored private var embeddedOriginals: [String: ProjectAttachmentArchive.Photo] = [:]

        func rememberEmbeddedOriginal(_ original: ProjectAttachmentArchive.Photo?, of photography: SceneDocument.Photography?) {
            guard let original, let fingerprint = photography?.resource.sha256?.lowercased() else { return }
            embeddedOriginals[fingerprint] = original
        }

        func embeddedOriginal(of photography: SceneDocument.Photography?) -> ProjectAttachmentArchive.Photo? {
            photography?.resource.sha256.flatMap { embeddedOriginals[$0.lowercased()] }
        }

        func rememberOpen(_ file: ProjectFile, document: SceneDocument?, embedPhoto: Bool, compressed: Bool) {
            self.file = file
            savedDocument = document
            self.embedPhoto = embedPhoto
            self.compressed = compressed
        }

        func rememberSave(_ selection: SaveSelection, document: SceneDocument) {
            rememberOpen(ProjectFile(selection.url), document: document,
                         embedPhoto: document.photography == nil ? embedPhoto : selection.embedPhoto,
                         compressed: selection.compressed)
        }

        func rememberRecovery(_ file: ProjectFile?, savedDocument: SceneDocument?, embedPhoto: Bool, compressed: Bool) {
            self.file = file
            self.savedDocument = savedDocument
            self.embedPhoto = embedPhoto
            self.compressed = compressed
        }
    }

    /// The project file a workspace window opened or last saved, with the file identity it had then.
    struct ProjectFile {
        let url: URL
        let recoveryLocation: ProjectLocation
        private let identity: (any NSCopying & NSSecureCoding & NSObjectProtocol)?

        init(_ url: URL) {
            self.url = url
            identity = Self.identity(of: url)
            recoveryLocation = ProjectLocation(url: url, bookmark: try? url.bookmarkData(options: .minimalBookmark),
                                               diskVersion: Self.diskVersion(of: url))
        }

        init(recovering location: ProjectLocation, allowSavingInPlace: Bool = true) {
            let relocated = location.bookmark.flatMap { bookmark -> URL? in
                var stale = false
                return try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                relativeTo: nil, bookmarkDataIsStale: &stale)
            }
            if let relocated, let expected = location.diskVersion, Self.diskVersion(of: relocated) == expected {
                url = relocated
            } else {
                url = location.url
            }
            recoveryLocation = ProjectLocation(url: url, bookmark: location.bookmark, diskVersion: location.diskVersion)
            identity = allowSavingInPlace && location.diskVersion != nil && location.diskVersion == Self.diskVersion(of: url)
                ? Self.identity(of: url) : nil
        }

        func identifies(_ candidate: URL) -> Bool {
            url.standardizedFileURL == candidate.standardizedFileURL || refersToOpenFile(candidate)
        }

        func refersToOpenFile(_ candidate: URL) -> Bool {
            guard let identity, let candidate = Self.identity(of: candidate) else { return false }
            return identity.isEqual(candidate)
        }

        var finderRevealURL: URL? { hasCurrentIdentity ? url : nil }

        private var hasCurrentIdentity: Bool { refersToOpenFile(url) }

        var matchesRecoveredVersion: Bool {
            guard let expected = recoveryLocation.diskVersion else { return false }
            return hasCurrentIdentity && Self.diskVersion(of: url) == expected
        }

        /// A Finder move or rename, deletion, another file at the same path, or a read-only file
        /// or folder all send the save back to the panel.
        var acceptsInPlaceSave: Bool {
            guard matchesRecoveredVersion else { return false }
            return FileManager.default.isWritableFile(atPath: url.path) &&
                FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path)
        }

        /// Whether writing with these options keeps the file's extension and container format.
        func matches(compressed: Bool) -> Bool {
            url.lastPathComponent.lowercased().hasSuffix((compressed ? Format.gzip : Format.project).suffix)
        }

        private static func identity(of url: URL) -> (any NSCopying & NSSecureCoding & NSObjectProtocol)? {
            // A fresh URL avoids resource values cached before the file moved.
            let fresh = URL(fileURLWithPath: url.path)
            guard let values = try? fresh.resourceValues(forKeys: [.fileResourceIdentifierKey, .isRegularFileKey]),
                  values.isRegularFile == true else { return nil }
            return values.fileResourceIdentifier
        }

        private static func diskVersion(of url: URL) -> ProjectAttachmentArchive.DestinationIdentity? {
            guard url.isFileURL else { return nil }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let version = try? ProjectAttachmentArchive.DestinationIdentity(at: url), version != .absent else { return nil }
            return version
        }
    }

    /// When several missing actors share a file name, the saved position tells them apart; nil keeps the file name alone.
    /// The pose picker numbers available people differently, so no person number is shown here. Same-named
    /// actors whose rounded positions also match get a missing-list sequence number such as「#1」.
    static func unavailableAvatarDetail(_ record: SceneDocument.Avatar, in stage: VRMPhotoStage) -> String? {
        let name = savedAvatarName(record)
        let namesakes = stage.unavailableDocumentAvatars.filter { savedAvatarName($0) == name }
        return unavailableNamesakeDetail(id: record.id, position: record.position,
                                         namesakes: namesakes.map { (id: $0.id, position: $0.position) })
    }

    private static func unavailableNamesakeDetail(id: UUID, position: SIMD3<Float>,
                                                  namesakes: [(id: UUID, position: SIMD3<Float>)]) -> String? {
        guard namesakes.count > 1 else { return nil }
        let rounded = roundedPosition(position)
        let samePlace = namesakes.filter { roundedPosition($0.position) == rounded }
        let sequence = samePlace.count > 1 ? samePlace.firstIndex(where: { $0.id == id }).map { " · #\($0 + 1)" } : nil
        return "X \(rounded[0]) Y \(rounded[1]) Z \(rounded[2]) 米" + (sequence ?? "")
    }

    /// Imported models, and VRM people, that share a name, such as several copies of one file.
    private static func namesakeModelGroups(in rows: [SceneState.WorkspaceRow]) -> [[SceneState.WorkspaceObjectRow]] {
        let models = rows.compactMap { row -> SceneState.WorkspaceObjectRow? in
            guard case .object(let object) = row else { return nil }
            switch object.kind {
            case .imported, .vrm: return object
            default: return nil
            }
        }
        let groups = Dictionary(grouping: models) { NamesakeKey(isPerson: $0.kind == .vrm, name: $0.name) }
        return groups.values.filter { $0.count > 1 }
    }

    private struct NamesakeKey: Hashable {
        let isPerson: Bool
        let name: String
    }

    /// The models whose rows show a position; this reads no pose.
    static func namesakeModelIDs(in rows: [SceneState.WorkspaceRow]) -> Set<UUID> {
        Set(namesakeModelGroups(in: rows).joined().map(\.id))
    }

    static func namesakeModelDetails(in rows: [SceneState.WorkspaceRow], scene: SceneState) -> [UUID: String] {
        var details: [UUID: String] = [:]
        for namesakes in namesakeModelGroups(in: rows) {
            let objects = namesakes.compactMap { scene.workspaceObject($0.id) }
            let byPosition = Dictionary(grouping: objects) { roundedPosition($0.position) }
            for (position, objects) in byPosition {
                for (index, object) in objects.enumerated() {
                    let suffix = objects.count > 1 ? " · #\(index + 1)" : ""
                    details[object.id] = "X \(position[0]) Y \(position[1]) Z \(position[2]) 米" + suffix
                }
            }
        }
        return details
    }

    private static func roundedPosition(_ position: SIMD3<Float>) -> [String] {
        [position.x, position.y, position.z].map {
            $0.formatted(.number.precision(.fractionLength(2)))
        }
    }

    /// A missing person's saved name, else its file name.
    static func savedAvatarName(_ record: SceneDocument.Avatar) -> String {
        record.name.flatMap(SceneState.validObjectName) ?? record.resource.filename
    }

    static func unavailableAvatarName(_ record: SceneDocument.Avatar, in stage: VRMPhotoStage) -> String {
        savedAvatarName(record) + (unavailableAvatarDetail(record, in: stage).map { "（\($0)）" } ?? "")
    }

    /// A renamed person's entry also names the file to find.
    static func relinkAvatarTitle(_ record: SceneDocument.Avatar, in stage: VRMPhotoStage) -> String {
        let name = savedAvatarName(record)
        let file = name == record.resource.filename ? "" : "的原件「\(record.resource.filename)」"
        return "重新关联「\(name)」" + file + (unavailableAvatarDetail(record, in: stage).map { "（\($0)）" } ?? "") + "…"
    }

    /// Name without the project suffix, for a panel that adds the chosen format's suffix.
    static func basename(of url: URL) -> String {
        let name = url.lastPathComponent
        let suffixes = Format.allCases.map(\.suffix) + [".balloonbox.json", ".json"]
        return suffixes.first { name.lowercased().hasSuffix($0) }.map { String(name.dropLast($0.count)) } ?? name
    }

    static func suggestedSaveName(current: URL?, asCopy: Bool) -> String {
        let name = current.map(basename) ?? "未命名"
        guard asCopy else { return name }
        let copy = name + " 副本"
        guard let folder = current?.deletingLastPathComponent() else { return copy }
        var candidate = copy
        var suffix = 2
        while Format.allCases.contains(where: {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate + $0.suffix).path)
        }) {
            candidate = copy + " " + String(suffix)
            suffix += 1
        }
        return candidate
    }

    static func chooseOpen() async -> URL? {
        let types = Format.allCases.map(\.contentType) + [.json]
        return await selectedURL(from: openPanel(title: "打开项目", types: types))
    }

    static func chooseModelOriginalsFolder() async -> URL? {
        let panel = openPanel(title: "从文件夹恢复原件", types: [])
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "查找原件"
        panel.message = "请选择存放 USDZ 原件的文件夹。只采用文件名与内容指纹一致的唯一原件。"
        return await selectedURL(from: panel)
    }

    struct ModelOriginalLocation {
        let filename: String
        let savedURL: URL?
        let namesakeDetail: String?

        var displayFilename: String { qualified(filename) }

        var summary: String {
            guard let folder = savedURL?.deletingLastPathComponent().lastPathComponent,
                  !folder.isEmpty else { return displayFilename }
            return folder + "/" + displayFilename
        }

        var detail: String { qualified(savedURL?.path ?? filename) }

        private func qualified(_ name: String) -> String {
            name + (namesakeDetail.map { "（\($0)）" } ?? "")
        }
    }

    static func modelOriginalLocation(for record: SceneDocument.Object,
                                      among missing: [SceneDocument.Object]) -> ModelOriginalLocation? {
        guard let resource = record.resource else { return nil }
        let namesakes = missing.filter { $0.resource?.filename == resource.filename }
        let detail = unavailableNamesakeDetail(id: record.id, position: record.position,
                                              namesakes: namesakes.map { (id: $0.id, position: $0.position) })
        return ModelOriginalLocation(filename: resource.filename, savedURL: resource.bookmarkedFileURL,
                                     namesakeDetail: detail)
    }

    static func chooseResource(for record: SceneDocument.Object, among missing: [SceneDocument.Object]) async -> URL? {
        let extensionName = record.resource.map { ($0.filename as NSString).pathExtension.lowercased() } ?? "usdz"
        let type = UTType(filenameExtension: extensionName, conformingTo: .data) ?? .usdz
        let location = modelOriginalLocation(for: record, among: missing)
        let roundOpen = record.kind == .roundOpenBalloon
        let panel = openPanel(title: "重新关联「\(location?.displayFilename ?? record.name)」",
                              types: roundOpen ? [.zip, .folder] : [type])
        if roundOpen {
            // An OPEN handoff is a zip or its unpacked folder (BX-42, BX-43).
            panel.canChooseDirectories = true
            panel.prompt = "重新关联"
            panel.message = "请选择与原件内容相同的充放气交接包（zip 或解压后的文件夹）。气量和速率保持不变。"
        } else if record.resource?.sha256 == nil {
            panel.prompt = "确认关联"
            panel.message = "此场景没有原资源的内容校验值，无法核对所选文件。确认关联会把所选文件用于原对象。"
        } else if extensionName == "gltf" {
            panel.prompt = "重新关联"
            panel.message = "请选择与原件一致的 glTF，保留它引用的缓冲区和图像及其相对路径。"
        } else {
            panel.prompt = "重新关联"
            panel.message = "请选择与原资源内容相同的文件。"
        }
        if let savedURL = location?.savedURL {
            panel.message += "\n\n文稿记录的原文件位置\n" + savedURL.path
            let folder = savedURL.deletingLastPathComponent()
            if (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                panel.directoryURL = folder
            }
        }
        return await selectedURL(from: panel)
    }

    static func chooseAvatarResource(for record: SceneDocument.Avatar) async -> URL? {
        let types = ["vrm", "glb"].compactMap { UTType(filenameExtension: $0) }
        let panel = openPanel(title: "重新关联「\(record.resource.filename)」", types: types)
        panel.prompt = "重新关联"
        panel.message = "请选择与原件内容相同的VRM文件。已有位置、姿势和动作不会重置。"
        return await selectedURL(from: panel)
    }

    /// One entry relinks everyone missing this motion file; it names who uses it.
    static func relinkMotionTitle(_ file: SceneDocument.Avatar.Motion, people: [VRMPhotoSubject]) -> String {
        var names: [String] = []
        for name in people.map(\.name) where !names.contains(name) { names.append(name) }
        let listed = names.prefix(3).joined(separator: "、")
        let users = names.count == people.count && names.count <= 3 ? listed : listed + " 等 \(people.count) 人"
        return "重新关联动作「\(file.resource.filename)」（\(users)）…"
    }

    static func chooseMotionResource(for file: SceneDocument.Avatar.Motion) async -> URL? {
        let type = UTType(filenameExtension: "vrma", conformingTo: .data) ?? .data
        let panel = openPanel(title: "重新关联「\(file.resource.filename)」", types: [type])
        panel.prompt = "重新关联"
        panel.message = "请选择与原件内容相同的VRM动作。各人物保存的时点、循环和速度不会重置。"
        return await selectedURL(from: panel)
    }

    static func choosePhotoResource(for record: SceneDocument.Photography) async -> URL? {
        let panel = openPanel(title: "重新关联「\(record.resource.filename)」", types: [.image])
        panel.prompt = "重新关联"
        panel.message = "请选择原照片或内容相同的副本。现有取景、深度修正和估光不会重置。"
        return await selectedURL(from: panel)
    }

    /// `current` is the window's project file; the panel starts in its folder with its name.
    static func chooseSave(hasPhoto: Bool, canEmbedPhoto: Bool, embedPhoto: Bool, compressed: Bool,
                           current: URL? = nil, window: NSWindow? = nil, asCopy: Bool = false) async -> SaveSelection? {
        let panel = NSSavePanel()
        panel.title = asCopy ? "保存项目副本" : "保存项目"
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = suggestedSaveName(current: current, asCopy: asCopy)
        if let current { panel.directoryURL = current.deletingLastPathComponent() }
        let options = SaveAccessory(panel: panel, hasPhoto: hasPhoto, canEmbedPhoto: canEmbedPhoto,
                                    embedPhoto: embedPhoto, compressed: compressed)
        guard let url = await selectedURL(from: panel, window: window) else { return nil }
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
            var options: [NSView] = [compress]
            if hasPhoto {
                let originalInfo = NSTextField(labelWithString: "内嵌时保留原图的 EXIF 和已有地点信息。照片导出设置只对成片生效。")
                originalInfo.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                originalInfo.textColor = .secondaryLabelColor
                options = [self.embedPhoto, originalInfo, compress]
            }
            let controls = NSStackView(views: options)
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
            let basename = Format.allCases.map(\.suffix).first { name.lowercased().hasSuffix($0) }
                .map { String(name.dropLast($0.count)) } ?? name
            let format: Format = compress.state == .on ? .gzip : .project
            panel.allowedContentTypes = [format.contentType]
            panel.nameFieldStringValue = basename.isEmpty ? "" : basename + format.suffix
        }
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

    private static func selectedURL(from panel: NSSavePanel, window: NSWindow? = nil) async -> URL? {
        let response: NSApplication.ModalResponse
        if let window = window ?? NSApp?.keyWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        return response == .OK ? panel.url : nil
    }
}

/// File actions of the focused workspace window; nil while it is busy or a picker is open.
struct WorkspaceProjectSaveActions {
    let new: @MainActor () -> Void
    let open: @MainActor () -> Void
    let save: @MainActor () -> Void
    let saveAs: @MainActor () -> Void
    let importOpenBalloon: @MainActor () -> Void
    let importPhoto: @MainActor () -> Void
    let importModel: @MainActor () -> Void
    let addBalloon: @MainActor () -> Void
    let togglePhotography: @MainActor () -> Void
}

private struct WorkspaceProjectSaveKey: FocusedValueKey {
    typealias Value = WorkspaceProjectSaveActions
}

extension FocusedValues {
    var workspaceProjectSave: WorkspaceProjectSaveActions? {
        get { self[WorkspaceProjectSaveKey.self] }
        set { self[WorkspaceProjectSaveKey.self] = newValue }
    }
}

struct WorkspaceProjectFileCommands: Commands {
    @FocusedValue(\.workspaceProjectSave) private var actions

    private func shortcut(_ key: String, modifiers: NSEvent.ModifierFlags,
                          swiftModifiers: EventModifiers) -> KeyboardShortcut? {
        guard !WorkspaceKeyboardNavigation.shared.hasAssignedShortcut(.init(key, modifiers: modifiers)),
              let character = key.first else { return nil }
        return KeyboardShortcut(KeyEquivalent(character), modifiers: swiftModifiers)
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建项目") { actions?.new() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(actions == nil)
        }
        CommandGroup(after: .newItem) {
            Button("打开项目…") { actions?.open() }
                .keyboardShortcut(shortcut("o", modifiers: .command, swiftModifiers: .command))
                .disabled(actions == nil)
            Divider()
            Button("导入充放气气球（Round v11、Donut、Treble）…") { actions?.importOpenBalloon() }
                .keyboardShortcut(shortcut("o", modifiers: [.command, .shift], swiftModifiers: [.command, .shift]))
                .disabled(actions == nil)
            Button("导入照片背景…") { actions?.importPhoto() }
                .keyboardShortcut(shortcut("o", modifiers: [.command, .option], swiftModifiers: [.command, .option]))
                .disabled(actions == nil)
            Button("导入3D物体…") { actions?.importModel() }
                .keyboardShortcut(shortcut("m", modifiers: [.command, .shift], swiftModifiers: [.command, .shift]))
                .disabled(actions == nil)
            Button("添加气球") { actions?.addBalloon() }
                .keyboardShortcut(shortcut("b", modifiers: [.command, .shift], swiftModifiers: [.command, .shift]))
                .disabled(actions == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("保存项目") { actions?.save() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(actions == nil)
            Button("另存项目…") { actions?.saveAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(actions == nil)
        }
        CommandMenu("摄影") {
            Button("显示或隐藏摄影预览") { actions?.togglePhotography() }
                .keyboardShortcut(shortcut("p", modifiers: [.command, .option], swiftModifiers: [.command, .option]))
                .disabled(actions == nil)
        }
    }
}
