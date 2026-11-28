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
    let choiceTitle: String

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

struct WorkspacePoseDropPlan {
    let compatible: [WorkspacePoseTarget]
    let preferred: WorkspacePoseTarget?

    init(preset: VRMPosePreset, subjects: [VRMPhotoSubject], selectedID: UUID?) throws {
        guard !subjects.isEmpty else {
            throw PhotoCheckError("当前场景没有可用人物。请先导入 VRM 人物或重新关联人物原件，再拖入姿势。")
        }

        let nameCounts = Dictionary(grouping: subjects, by: \.avatar.name).mapValues(\.count)
        let checked = subjects.enumerated().map { index, subject in
            let name = subject.avatar.name
            var detail = "人物 \(index + 1)"
            if nameCounts[name, default: 0] > 1 {
                let coordinates = [subject.position.x, subject.position.y, subject.position.z].map {
                    $0.formatted(.number.precision(.fractionLength(2)))
                }
                detail += " · X \(coordinates[0]) Y \(coordinates[1]) Z \(coordinates[2]) 米"
            }
            if selectedID == subject.id { detail += " · 当前选中" }
            let target = WorkspacePoseTarget(id: subject.id, name: name, modelSHA256: subject.avatar.modelFingerprint,
                                             choiceTitle: "\(name)（\(detail)）")
            return (target: target, edit: Result { try preset.edit(for: subject.avatar) })
        }

        compatible = checked.compactMap { candidate in
            if case .success = candidate.edit { return candidate.target }
            return nil
        }
        guard !compatible.isEmpty else {
            if checked.count == 1, let only = checked.first { _ = try only.edit.get() }
            throw PhotoCheckError("场景中的可用人物缺少此姿势需要的骨骼或表情。请选择兼容的 VRM 人物并导入后再试。")
        }

        // Resolve identity across the whole registry before filtering for compatibility.
        // An ambiguous identity still requires a choice even if some candidates cannot use the pose.
        let match = WorkspacePoseTarget.preferred(in: checked.map(\.target), for: preset)
        preferred = compatible.first { $0.id == match?.id }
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
