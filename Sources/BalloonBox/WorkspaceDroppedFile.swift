import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceDroppedFile {
    enum Kind {
        // Establish the project before adding assets, and resolve poses after importing characters.
        case project, model, vrm, pose

        var batchOrder: Int {
            switch self {
            case .project: 0
            case .model, .vrm: 1
            case .pose: 2
            }
        }
    }

    let url: URL
    let kind: Kind

    init(_ url: URL) throws {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".bbproj") || name.hasSuffix(".bbprojgz") || name.hasSuffix(".balloonbox.json") {
            kind = .project
        } else if name.hasSuffix(".bbpose") || name.hasSuffix(".balloonbox-pose.json") {
            kind = .pose
        } else if name.hasSuffix(".usdz") {
            kind = .model
        } else if name.hasSuffix(".vrm") || name.hasSuffix(".vrm.glb") {
            kind = .vrm
        } else {
            throw PhotoCheckError("「\(url.lastPathComponent)」的文件类型不受支持。")
        }
        self.url = url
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
            let url = item as? URL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
            continuation.yield(Result {
                guard let url else { throw PhotoCheckError("无法读取拖入的本地文件地址。") }
                return try Self(url)
            })
        }
        return stream
    }
}

struct WorkspacePoseTarget: Identifiable {
    let id: UUID
    let name: String
    let modelSHA256: String?

    static func preferred(in targets: [Self], for preset: VRMPosePreset) -> Self? {
        let hash = preset.modelSHA256?.lowercased()
        let sameModel = targets.filter { hash != nil && $0.modelSHA256?.lowercased() == hash }
        if let sourceID = preset.sourceSubjectID,
           let source = (hash == nil ? targets : sameModel).first(where: { $0.id == sourceID }) {
            return source
        }
        return sameModel.count == 1 ? sameModel.first : nil
    }
}

@MainActor
@Observable
final class WorkspaceFileDrop {
    @ObservationIgnored weak var window: NSWindow?
    var task: Task<Void, Never>?
    var modelsNeedingRole: [ImportedModel] = []

    func ask(_ title: String, message: String, buttons: [String],
             picker: WorkspacePosePicker? = nil) async -> NSApplication.ModalResponse? {
        guard let window, !Task.isCancelled else { return nil }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.accessoryView = picker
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
        selectItem(at: 0)
        selectionChanged()
    }

    @objc private func selectionChanged() {
        confirm?.isEnabled = indexOfSelectedItem > 0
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

    final class Reader: NSView {
        weak var drop: WorkspaceFileDrop?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { drop?.window = window }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
