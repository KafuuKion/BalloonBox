import SwiftUI

struct VRMPoseLibraryControls: View {
    let scene: SceneState
    let stage: VRMPhotoStage
    let subjectID: UUID
    let library: VRMPoseLibrary

    @State private var selectedID: String?
    @State private var renamingID: String?
    @State private var renameText = ""
    @State private var errorMessage: String?

    private var entries: [VRMPoseLibrary.Entry] { library.entries }

    private var selectedEntry: VRMPoseLibrary.Entry? {
        entries.first { $0.id == selectedID }
    }

    var body: some View {
        Section("姿势列表") {
            if entries.isEmpty {
                Text("还没有保存的姿势。")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(entries) { entry in
                            poseRow(entry)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 160)
            }

            HStack {
                Button("保存当前姿势", systemImage: "plus", action: capture)
                    .disabled(stage.subjectIgnoringPose?.id != subjectID)
                Spacer(minLength: 4)
                Button("应用", systemImage: "checkmark", action: applySelected)
                    .disabled(selectedEntry == nil || stage.subjectIgnoringPose?.id != subjectID)
                Button("复制", systemImage: "plus.square.on.square", action: duplicateSelected)
                    .disabled(selectedEntry == nil)
            }
            .buttonStyle(.bordered)

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { reload() }
        .onChange(of: entries) { reconcileSelection() }
    }

    @ViewBuilder
    private func poseRow(_ entry: VRMPoseLibrary.Entry) -> some View {
        HStack(spacing: 6) {
            if renamingID == entry.id {
                TextField("姿势名称", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitRename)
                    .onExitCommand(perform: cancelRename)
                Button("完成", systemImage: "checkmark", action: commitRename)
                    .labelStyle(.iconOnly)
                    .help("完成改名")
                    .accessibilityLabel("完成改名")
                Button("取消", systemImage: "xmark", action: cancelRename)
                    .labelStyle(.iconOnly)
                    .help("取消改名")
                    .accessibilityLabel("取消改名")
            } else {
                Button {
                    selectedID = entry.id
                    errorMessage = nil
                } label: {
                    HStack {
                        Text(entry.name)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if selectedID == entry.id {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedID == entry.id ? .isSelected : [])
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(selectedID == entry.id ? Color.accentColor.opacity(0.12) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))

                Button("改名", systemImage: "pencil") { beginRename(entry) }
                    .labelStyle(.iconOnly)
                    .help("改名")
                    .accessibilityLabel("改名「\(entry.name)」")
                    .buttonStyle(.borderless)
            }
        }
    }

    private func reload() {
        do {
            try library.reload()
            reconcileSelection()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reconcileSelection() {
        if selectedEntry == nil { selectedID = entries.first?.id }
        if let renamingID, !entries.contains(where: { $0.id == renamingID }) { cancelRename() }
    }

    private func capture() {
        guard stage.subject?.id == subjectID else { return }
        do {
            let entry = try library.capture(from: stage, for: subjectID)
            beginRename(entry)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applySelected() {
        guard stage.subject?.id == subjectID, let entry = selectedEntry else { return }
        do {
            try scene.edit("应用人物姿势") { try library.apply(entry, to: stage, for: subjectID) }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func duplicateSelected() {
        guard let entry = selectedEntry else { return }
        do {
            let duplicate = try library.duplicate(entry)
            beginRename(duplicate)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func beginRename(_ entry: VRMPoseLibrary.Entry) {
        selectedID = entry.id
        renamingID = entry.id
        renameText = entry.name
        errorMessage = nil
    }

    private func commitRename() {
        guard let id = renamingID, let entry = entries.first(where: { $0.id == id }) else { return }
        do {
            let renamed = try library.rename(entry, to: renameText)
            selectedID = renamed.id
            cancelRename()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func cancelRename() {
        renamingID = nil
        renameText = ""
        errorMessage = nil
    }
}
