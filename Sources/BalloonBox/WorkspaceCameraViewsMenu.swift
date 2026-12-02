import SwiftUI

struct WorkspaceCameraViewsMenu: View {
    private enum Sheet: String, Identifiable {
        case save, manage

        var id: Self { self }
    }

    let scene: SceneState

    @State private var sheet: Sheet?

    var body: some View {
        Menu {
            Button("保存当前取景…") {
                sheet = .save
            }

            if !scene.cameraViews.isEmpty {
                Divider()
                ForEach(scene.cameraViews) { view in
                    Button {
                        scene.applyCameraView(id: view.id)
                    } label: {
                        if scene.selectedCameraViewID == view.id {
                            Label(view.name, systemImage: "checkmark")
                        } else {
                            Text(view.name)
                        }
                    }
                }
            }

            Divider()
            Button("管理取景…") {
                sheet = .manage
            }
            .disabled(scene.cameraViews.isEmpty)
        } label: {
            Label("取景", systemImage: "camera.viewfinder")
        }
        .help("保存或切换当前项目的取景")
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .save: NameSheet(scene: scene)
            case .manage: ManagementSheet(scene: scene)
            }
        }
    }

    private struct NameSheet: View {
        let scene: SceneState
        @State private var name = ""
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text("保存取景").font(.headline)
                TextField("取景名称", text: $name)

                if SceneDocument.CameraView.validName(name) != nil && !scene.canSaveCameraView(named: name) {
                    Text("已有取景使用此名称。")
                        .foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("保存") {
                        if scene.saveCameraView(named: name) { dismiss() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!scene.canSaveCameraView(named: name))
                }
            }
            .padding(20)
            .frame(width: 360)
        }
    }

    private struct ManagementSheet: View {
        let scene: SceneState
        @Environment(\.dismiss) private var dismiss
        @State private var selectedID: String?
        @State private var isRenaming = false
        @State private var renameDraft = ""
        @FocusState private var renameNameFocused: Bool
        @State private var pendingDeletion: SceneDocument.CameraView?

        private var selectedView: SceneDocument.CameraView? {
            guard let selectedID else { return nil }
            return scene.cameraViews.first { $0.id == selectedID }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                Text("管理取景").font(.headline)

                Picker("已保存取景", selection: $selectedID) {
                    Text("请选择取景").tag(nil as String?)
                    ForEach(scene.cameraViews) { view in
                        Text(view.name).tag(Optional(view.id))
                    }
                }
                .onChange(of: selectedID) {
                    isRenaming = false
                }

                if let view = selectedView {
                    if isRenaming {
                        TextField("取景名称", text: $renameDraft)
                            .focused($renameNameFocused)
                            .onExitCommand { isRenaming = false }
                        if let name = SceneDocument.CameraView.validName(renameDraft), name != view.name,
                           !scene.canRenameCameraView(id: view.id, to: renameDraft) {
                            Text("已有取景使用此名称。")
                                .foregroundStyle(.red)
                        }
                        HStack {
                            Spacer()
                            Button("取消") {
                                isRenaming = false
                            }
                            .keyboardShortcut(.cancelAction)
                            Button("重命名") {
                                if scene.renameCameraView(id: view.id, to: renameDraft) {
                                    isRenaming = false
                                }
                            }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!scene.canRenameCameraView(id: view.id, to: renameDraft))
                        }
                    } else {
                        HStack {
                            Button("更新为当前取景") {
                                scene.updateCameraView(id: view.id)
                            }
                            .disabled(view.value == scene.editorCamera)
                            .help("用当前视口的构图更新「\(view.name)」")
                            Button("重命名…") {
                                renameDraft = view.name
                                isRenaming = true
                                renameNameFocused = true
                            }
                            Button("删除…", role: .destructive) {
                                pendingDeletion = view
                            }
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("完成") { dismiss() }
                        .keyboardShortcut(isRenaming ? nil : .cancelAction)
                }
            }
            .padding(20)
            .frame(width: 380)
            .confirmationDialog("删除已保存的取景？", isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ), titleVisibility: .visible, presenting: pendingDeletion) { view in
                Button("删除取景", role: .destructive) {
                    guard scene.removeCameraView(id: view.id) else { return }
                    if scene.cameraViews.isEmpty {
                        dismiss()
                    } else {
                        selectedID = nil
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { view in
                Text("将删除「\(view.name)」。")
            }
        }
    }
}
