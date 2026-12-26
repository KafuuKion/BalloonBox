import AppKit
import Darwin
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceDroppedFile {
    enum Kind: Sendable {
        // Import scene resources together before the photo's separate EXIF edit, then apply poses and motions.
        case project, model, glb, vrm, photo, pose, motion

        var batchOrder: Int {
            switch self {
            case .project: 0
            case .model, .glb, .vrm: 1
            case .photo: 2
            case .pose, .motion: 3
            }
        }
    }

    let url: URL
    let kind: Kind

    init(_ url: URL) throws {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let name = url.lastPathComponent.lowercased()
        // Check directories before extensions: a folder can itself be named like a project or model.
        // Resolve symlinks for this check so links to regular files keep working.
        let isFolder = url.hasDirectoryPath ||
            (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        if isFolder { throw Unsupported(name: url.lastPathComponent, isPackage: true) }
        if let documentKind = Self.documentKind(for: name) {
            kind = documentKind
        } else if name.hasSuffix(".usdz") || name.hasSuffix(".gltf") {
            kind = .model
        } else if name.hasSuffix(".glb") {
            kind = .glb
        } else if VRMAvatar.acceptsFilename(name) {
            kind = .vrm
        } else if name.hasSuffix(".vrma") {
            kind = .motion
        } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            // The same types the photo background panel offers.
            kind = .photo
        } else {
            throw Unsupported(name: url.lastPathComponent, isPackage: name.hasSuffix(".zip"))
        }
        self.url = url
    }

    /// A file a drop cannot take. A batch reports them together, so a drop of a whole folder's contents gives one short
    /// paragraph, and a folder or .zip points to where an inflatable balloon's handoff package is imported (BX-21).
    struct Unsupported: LocalizedError {
        let name: String
        let isPackage: Bool

        var errorDescription: String? { Self.report([self]) }

        static func report(_ files: [Unsupported]) -> String {
            let packages = files.filter(\.isPackage).map(\.name)
            let others = files.filter { !$0.isPackage }.map(\.name)
            var paragraphs: [String] = []
            if !packages.isEmpty {
                paragraphs.append(listed(packages) + "是文件夹或压缩包，不能直接拖入。充放气气球的交接包（Round v11、Donut、Treble）"
                                  + "请点按场景面板的「+」，选「导入充放气气球（Round v11、Donut、Treble）…」。")
            }
            if !others.isEmpty {
                paragraphs.append(listed(others) + "的文件类型不受支持。可以拖入项目、姿势、3D物体（USDZ、glTF、GLB）、VRM人物、VRMA动作和照片。")
            }
            return paragraphs.joined(separator: "\n\n")
        }

        private static func listed(_ names: [String]) -> String {
            let shown = names.prefix(5).map { "「\($0)」" }.joined()
            return names.count > 5 ? shown + "等 \(names.count) 项" : shown
        }
    }

    func resolvedKind() async throws -> Kind {
        guard kind == .glb else { return kind }
        let url = url
        let worker = Task.detached(priority: .userInitiated) {
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            return try StaticGLTF.containsAvatar(in: data)
        }
        let isAvatar = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        return isAvatar ? .vrm : .model
    }

    init?(systemURL: URL) {
        guard systemURL.isFileURL, !systemURL.hasDirectoryPath,
              let kind = Self.documentKind(for: systemURL.lastPathComponent.lowercased()) else { return nil }
        self.url = systemURL
        self.kind = kind
    }

    private static func documentKind(for name: String) -> Kind? {
        if name.hasSuffix(".bbproj") || name.hasSuffix(".bbprojgz") || name.hasSuffix(".balloonbox.json") {
            return .project
        }
        if name.hasSuffix(".bbpose") || name.hasSuffix(".balloonbox-pose.json") { return .pose }
        return nil
    }

    func failureName(in batch: [Self]) -> String {
        let name = url.lastPathComponent
        let hasAnotherSource = batch.contains { $0.url != url && $0.url.lastPathComponent == name }
        return hasAnotherSource ? url.path : name
    }

    static func receive(_ provider: NSItemProvider) -> AsyncStream<Result<Self, Error>> {
        let (stream, continuation) = AsyncStream.makeStream(of: Result<Self, Error>.self)
        // Request all URLs while the drop handler still owns the item providers.
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
            defer { continuation.finish() }
            if let error {
                continuation.yield(.failure(error))
                return
            }
            let url = item as? URL
                ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                ?? (item as? String).flatMap { URL(string: $0) }
            continuation.yield(Result {
                guard let url else { throw PhotoCheckError("无法读取拖入的本地文件地址。") }
                return try Self(url)
            })
        }
        return stream
    }
}

struct WorkspaceFileBatch {
    private var remaining: ArraySlice<WorkspaceDroppedFile>

    init(_ files: [WorkspaceDroppedFile]) {
        let ordered = files.enumerated().sorted { left, right in
            let lhs = left.element.kind.batchOrder
            let rhs = right.element.kind.batchOrder
            return lhs == rhs ? left.offset < right.offset : lhs < rhs
        }
        remaining = ArraySlice(ordered.map(\.element))
    }

    var hasDependentFiles: Bool { remaining.contains { $0.kind != .project } }
    var needsModelRoleBeforeContinuing: Bool {
        remaining.contains { $0.kind == .photo || $0.kind == .pose || $0.kind == .motion }
    }

    mutating func next() -> WorkspaceDroppedFile? { remaining.popFirst() }

    /// The files that were waiting on a project, so a report can name them.
    @discardableResult
    mutating func skipDependentFiles() -> [WorkspaceDroppedFile] {
        let skipped = remaining.filter { $0.kind != .project }
        remaining.removeAll { $0.kind != .project }
        return skipped
    }

    mutating func skipRemaining() -> [WorkspaceDroppedFile] {
        defer { remaining.removeAll() }
        return Array(remaining)
    }
}

struct WorkspacePoseTarget: Identifiable {
    let id: UUID
    let name: String
    let choiceTitle: String
}

extension WorkspacePoseTarget {
    /// A person as listed in a drop prompt. Positions tell apart people who share a name.
    @MainActor
    init(_ subject: VRMPhotoSubject, number: Int, showsPosition: Bool, selectedID: UUID?) {
        let name = subject.name
        var detail = "人物 \(number)"
        if showsPosition {
            let coordinates = [subject.position.x, subject.position.y, subject.position.z].map {
                $0.formatted(.number.precision(.fractionLength(2)))
            }
            detail += " · X \(coordinates[0]) Y \(coordinates[1]) Z \(coordinates[2]) 米"
        }
        if selectedID == subject.id { detail += " · 当前选中" }
        self.init(id: subject.id, name: name, choiceTitle: "\(name)（\(detail)）")
    }

    @MainActor
    static func choices(among subjects: [VRMPhotoSubject]) -> [WorkspacePoseTarget] {
        let nameCounts = Dictionary(grouping: subjects, by: \.name).mapValues(\.count)
        return subjects.enumerated().map { index, subject in
            WorkspacePoseTarget(subject, number: index + 1, showsPosition: nameCounts[subject.name, default: 0] > 1,
                                selectedID: nil)
        }
    }
}

struct WorkspacePoseDropPlan {
    let compatible: [WorkspacePoseTarget]
    let preferred: WorkspacePoseTarget?
    let selectedSourceIndex: Int?
    let includesPlayback: Bool
    let manualOnlyExplanation: String?
    let unavailableMatchExplanation: String?

    @MainActor
    init(preset: VRMPosePreset, stage: VRMPhotoStage, selectedID: UUID?) throws {
        let source = preset.sourceModelFingerprint?.lowercased()
        let missingMatches = source.map { fingerprint in
            stage.unavailableDocumentAvatars.filter { $0.resource.sha256?.lowercased() == fingerprint }
        } ?? []
        let missingSource = missingMatches.first
        let subjects = stage.subjects
        guard !subjects.isEmpty else {
            if let missingSource {
                throw PhotoCheckError("请从场景层级重新关联「\(SceneDocumentPanels.savedAvatarName(missingSource))」，再应用此姿势。")
            }
            throw PhotoCheckError("当前场景没有可用人物。请先导入 VRM 人物或重新关联人物原件，再拖入姿势。")
        }

        let matches = source.map { stage.poseSubjects(matching: $0) } ?? []
        if preset.isAnchorOnly, matches.isEmpty {
            if let missingSource {
                throw PhotoCheckError("请从场景层级重新关联「\(SceneDocumentPanels.savedAvatarName(missingSource))」，再应用这些锚点。")
            }
            throw VRMPosePlaybackSnapshot.Failure.differentModel
        }
        includesPlayback = preset.playback != nil && !matches.isEmpty
        if preset.playback != nil && matches.isEmpty {
            manualOnlyExplanation = missingSource.map {
                "重新关联「\(SceneDocumentPanels.savedAvatarName($0))」后可应用完整姿势。也可以选择兼容人物，只应用骨骼和表情。"
            } ?? "只有同源人物能恢复发束与锚点。可以选择兼容人物，只应用骨骼和表情。"
        } else {
            manualOnlyExplanation = nil
        }
        let needsSourceChoice = !matches.isEmpty && matches.count + missingMatches.count > 1
        unavailableMatchExplanation = if needsSourceChoice, !missingMatches.isEmpty {
            "同源人物「\(missingMatches.map(SceneDocumentPanels.savedAvatarName).joined(separator: "、"))」暂不可用。可先从场景层级重新关联，或选择仍可用的人物。"
        } else if let missingSource, matches.isEmpty, preset.playback == nil {
            "此姿势的来源人物「\(SceneDocumentPanels.savedAvatarName(missingSource))」暂不可用。可先从场景层级重新关联，或选择兼容人物。"
        } else {
            nil
        }
        let requiredIDs = needsSourceChoice || includesPlayback ? Set(matches.map(\.id)) : nil
        let nameCounts = Dictionary(grouping: subjects, by: \.name).mapValues(\.count)
        let checked: [(target: WorkspacePoseTarget, channels: Result<Void, Error>)] = subjects.enumerated().compactMap {
            index, subject in
            guard requiredIDs?.contains(subject.id) != false else { return nil }
            let target = WorkspacePoseTarget(subject, number: index + 1,
                                             showsPosition: needsSourceChoice || nameCounts[subject.name, default: 0] > 1,
                                             selectedID: selectedID)
            return (target: target, channels: Result { try preset.checkChannels(for: subject.avatar) })
        }

        compatible = checked.compactMap { candidate in
            if case .success = candidate.channels { return candidate.target }
            return nil
        }
        guard !compatible.isEmpty else {
            if let missingSource {
                throw PhotoCheckError("请从场景层级重新关联「\(SceneDocumentPanels.savedAvatarName(missingSource))」，再应用此姿势。")
            }
            if preset.playback != nil && matches.isEmpty { throw VRMPosePlaybackSnapshot.Failure.differentModel }
            if checked.count == 1, let only = checked.first { try only.channels.get() }
            throw PhotoCheckError("场景中的可用人物缺少此姿势需要的骨骼或表情。请选择兼容的 VRM 人物并导入后再试。")
        }

        preferred = !needsSourceChoice && matches.count == 1 ? compatible.first { $0.id == matches[0].id } : nil
        selectedSourceIndex = if matches.count > 1, let selectedID {
            compatible.firstIndex { $0.id == selectedID }
        } else {
            nil
        }
    }
}

@MainActor
@Observable
final class WorkspaceFileDrop {
    @ObservationIgnored private(set) weak var window: NSWindow?
    private(set) var hasWindow = false
    var task: Task<Void, Never>?
    @ObservationIgnored var prepareDeparture: (@MainActor () async -> Bool)?
    @ObservationIgnored var onWorkspaceVisibilityChange: (@MainActor (Bool) -> Void)?
    private(set) var isRenderingSuspended = false
    private(set) var isReviewingDeparture = false
    @ObservationIgnored private var closeDelegate: WorkspaceCloseDelegate?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var windowObservers: [NSObjectProtocol] = []
    @ObservationIgnored private weak var windowReader: NSView?
    private(set) var isWorkspaceKey = false
    var projectFileActions: WorkspaceProjectSaveActions?
    var editScene: SceneState?
    var focusPanels: WorkspacePanelActions?

    private func setSuspended(_ suspended: Bool) {
        guard isRenderingSuspended != suspended else { return }
        isRenderingSuspended = suspended
        onWorkspaceVisibilityChange?(suspended)
    }

    func hideWorkspace() {
        guard let window else { return }
        let hasSheet = window.attachedSheet != nil
        if !hasSheet { window.makeFirstResponder(nil) }
        setSuspended(true)
        // AppKit hides an attached sheet with its parent while keeping the modal session attached.
        window.orderOut(nil)
    }

    func showWorkspace() {
        guard let window else { return }
        NSApp.unhide(nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        setSuspended(false)
    }

    func reviewDeparture() async -> Bool {
        guard !isReviewingDeparture, let prepareDeparture else { return false }
        isReviewingDeparture = true
        defer { isReviewingDeparture = false }
        return await prepareDeparture()
    }

    func updateWindow(_ window: NSWindow?) {
        guard self.window !== window || (window == nil && (keyMonitor != nil || !windowObservers.isEmpty)) else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers.removeAll()
        // Keep SwiftUI's own window delegate handling in place.
        if let previousWindow = self.window, let closeDelegate, previousWindow.delegate === closeDelegate {
            previousWindow.delegate = closeDelegate.downstream
        }
        self.window = window
        hasWindow = window != nil
        isWorkspaceKey = window?.isKeyWindow == true
        closeDelegate = window.map { window in
            let delegate = WorkspaceCloseDelegate(workspace: self, downstream: window.delegate)
            window.delegate = delegate
            return delegate
        }
        guard let window else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.willCloseNotification, NSApplication.willHideNotification,
                     NSApplication.didUnhideNotification] {
            let object: Any? = name == NSApplication.willHideNotification || name == NSApplication.didUnhideNotification ? nil : window
            windowObservers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
                let name = note.name
                MainActor.assumeIsolated { self?.visibilityChanged(name) }
            })
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handlesWorkspaceShortcut(event) == true ? nil : event
        }
    }

    func updateWindow(_ window: NSWindow?, from reader: NSView) {
        if let window {
            windowReader = reader
            updateWindow(window)
        } else if windowReader === reader {
            windowReader = nil
            updateWindow(nil)
        }
    }

    private func handlesWorkspaceShortcut(_ event: NSEvent) -> Bool {
        guard shouldHideWorkspace(forKey: event.charactersIgnoringModifiers, modifiers: event.modifierFlags,
                                  targetWindow: event.window ?? NSApp.keyWindow) else { return false }
        hideWorkspace()
        return true
    }

    /// Shared by the native key monitor and a window-level routing check.
    func shouldHideWorkspace(forKey characters: String?, modifiers: NSEvent.ModifierFlags,
                             targetWindow: NSWindow?) -> Bool {
        guard modifiers.intersection([.command, .shift, .control, .option]) == .command,
              let key = characters?.lowercased(), key == "w" || key == "h" else { return false }
        var target = targetWindow
        // Save and open panels retain their own close shortcut, even when attached to the workspace.
        if key == "w", target is NSSavePanel { return false }
        while let sheetParent = target?.sheetParent { target = sheetParent }
        return target != nil && target === window
    }

    private func visibilityChanged(_ name: Notification.Name) {
        if name == NSWindow.didResignKeyNotification {
            isWorkspaceKey = false
            return
        }
        if name == NSWindow.didBecomeKeyNotification { isWorkspaceKey = true }
        if name == NSWindow.willCloseNotification {
            windowReader = nil
            updateWindow(nil)
        } else if name == NSWindow.didMiniaturizeNotification || name == NSApplication.willHideNotification {
            if window?.isVisible == true || name == NSWindow.didMiniaturizeNotification { setSuspended(true) }
        } else if !NSApp.isHidden, window?.isVisible == true, window?.isMiniaturized == false {
            setSuspended(false)
        }
    }

    /// Writes a copy without changing the window's project. `destinationIdentity` is what the save panel confirmed:
    /// absent for a new name, or the existing file the user agreed to replace. Any other file found there is kept.
    static func saveProjectCopy(_ document: SceneDocument, using selection: SceneDocumentPanels.SaveSelection,
                                originalPhoto: ProjectAttachmentArchive.Photo?, preview: Data?,
                                destinationIdentity: ProjectAttachmentArchive.DestinationIdentity = .absent) async throws {
        // The archive is completed beside the destination and published in one operation.
        _ = try await SceneProjectFile.write(document, to: selection.url, embedPhoto: selection.embedPhoto,
                                             compressed: selection.compressed, originalPhoto: originalPhoto, preview: preview,
                                             destinationIdentity: destinationIdentity)
    }

    func ask(_ title: String, message: String, buttons: [String],
             picker: WorkspacePosePicker? = nil, option: NSButton? = nil) async -> NSApplication.ModalResponse? {
        guard let window, !Task.isCancelled else { return nil }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.accessoryView = picker ?? option
        for name in buttons {
            let button = alert.addButton(withTitle: name)
            if name == "取消" { button.keyEquivalent = "\u{1b}" }
        }
        if let picker { picker.requireSelection(before: alert.buttons[0]) }
        return await alert.beginSheetModal(for: window)
    }
}

@MainActor
final class WorkspacePosePicker: NSPopUpButton {
    private weak var confirm: NSButton?

    func requireSelection(before confirm: NSButton) {
        self.confirm = confirm
        target = self
        action = #selector(selectionChanged)
        selectionChanged()
    }

    @objc private func selectionChanged() {
        confirm?.isEnabled = indexOfSelectedItem > 0
    }
}

@MainActor
private final class WorkspaceCloseDelegate: NSObject, NSWindowDelegate {
    private weak var workspace: WorkspaceFileDrop?
    // Objective-C calls NSObject's forwarding hooks without actor annotations.
    // AppKit owns the downstream delegate and dispatches its window callbacks on the main thread.
    nonisolated(unsafe) private(set) weak var downstream: (any NSWindowDelegate)?
    private var approved = false

    init(workspace: WorkspaceFileDrop, downstream: (any NSWindowDelegate)?) {
        self.workspace = workspace
        self.downstream = downstream
    }

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || downstream?.responds(to: selector) == true
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        if let downstream, downstream.responds(to: selector) { return downstream }
        return super.forwardingTarget(for: selector)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if approved { return downstream?.windowShouldClose?(sender) ?? true }
        guard let workspace else { return downstream?.windowShouldClose?(sender) ?? true }
        Task { @MainActor [weak self, weak sender] in
            guard await workspace.reviewDeparture(), let self, let sender,
                  sender.delegate === self else { return }
            approved = true
            defer { approved = false }
            sender.performClose(nil)
        }
        return false
    }
}

/// The workspace can accept a drop on a window that wasn't key when dragging began.
struct WorkspaceDropWindow: NSViewRepresentable {
    let drop: WorkspaceFileDrop

    func makeNSView(context: Context) -> Reader {
        let reader = Reader()
        reader.drop = drop
        return reader
    }

    func updateNSView(_ view: Reader, context: Context) {}

    static func dismantleNSView(_ view: Reader, coordinator: ()) {
        view.drop?.updateWindow(nil, from: view)
        view.drop = nil
    }

    final class Reader: NSView {
        weak var drop: WorkspaceFileDrop?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // SwiftUI observes readiness after the native view finishes updating.
            Task { @MainActor [weak self] in
                guard let self else { return }
                drop?.updateWindow(window, from: self)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
