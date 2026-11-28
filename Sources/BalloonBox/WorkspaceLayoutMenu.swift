import SwiftUI

struct WorkspaceLayoutMenu: View {
    private struct Draft: Identifiable {
        let id = UUID()
        let operation: Operation
    }

    private enum Operation {
        case save(WorkspacePanelActions.Layout)
        case rename(WorkspaceLayoutPresets.Preset)

        var preset: WorkspaceLayoutPresets.Preset? {
            if case .rename(let preset) = self { return preset }
            return nil
        }
    }

    private static let widthStep: CGFloat = 24

    let actions: WorkspacePanelActions
    let presets: WorkspaceLayoutPresets
    @State private var draft: Draft?
    @State private var pendingDeletion: WorkspaceLayoutPresets.Preset?

    var body: some View {
        Menu {
            Button("保存当前布局…") {
                if let layout = actions.layout { draft = Draft(operation: .save(layout)) }
            }
            Button("恢复标准布局") { actions.applyStandardLayout() }
                .disabled(actions.layout == nil)
            Menu("调整面板宽度") {
                Button("加宽场景层级") { actions.adjustWidth(of: .scene, by: Self.widthStep) }
                    .disabled(actions.layout?.sceneVisible != true)
                Button("收窄场景层级") { actions.adjustWidth(of: .scene, by: -Self.widthStep) }
                    .disabled(actions.layout?.sceneVisible != true)
                Divider()
                Button("加宽检查器") { actions.adjustWidth(of: .inspector, by: Self.widthStep) }
                    .disabled(actions.layout?.inspectorVisible != true)
                Button("收窄检查器") { actions.adjustWidth(of: .inspector, by: -Self.widthStep) }
                    .disabled(actions.layout?.inspectorVisible != true)
            }
            if !presets.presets.isEmpty {
                Divider()
                ForEach(presets.presets) { preset in
                    Button { actions.applyPreset(preset) } label: { Text(preset.name) }
                }
                Divider()
                Menu("重命名布局") {
                    ForEach(presets.presets) { preset in
                        Button { draft = Draft(operation: .rename(preset)) } label: { Text(preset.name) }
                    }
                }
                Menu("删除布局") {
                    ForEach(presets.presets) { preset in
                        Button { pendingDeletion = preset } label: { Text(preset.name) }
                    }
                }
            }
        } label: {
            Label("工作区布局", systemImage: "rectangle.split.3x1")
        }
        .sheet(item: $draft) { draft in
            NameSheet(presets: presets, operation: draft.operation)
        }
        .confirmationDialog("删除已保存的布局？", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), titleVisibility: .visible, presenting: pendingDeletion) { preset in
            Button("删除布局", role: .destructive) { presets.remove(preset.id) }
            Button("取消", role: .cancel) {}
        } message: { preset in
            Text("「\(preset.name)」将从布局菜单移除。当前分栏会保留。")
        }
    }

    private struct NameSheet: View {
        let presets: WorkspaceLayoutPresets
        let operation: Operation
        @Environment(\.dismiss) private var dismiss
        @State private var name: String
        @State private var saveFailed = false

        init(presets: WorkspaceLayoutPresets, operation: Operation) {
            self.presets = presets
            self.operation = operation
            _name = State(initialValue: operation.preset?.name ?? "")
        }

        var body: some View {
            let target = operation.preset
            let existing = presets.preset(named: name)
            let duplicate = target != nil && existing != nil && existing?.id != target?.id
            VStack(alignment: .leading, spacing: 12) {
                Text(target == nil ? "保存工作区布局" : "重命名工作区布局").font(.headline)
                TextField("布局名称", text: $name)
                    .onChange(of: name) { saveFailed = false }
                if duplicate {
                    Text("已有布局使用此名称。").foregroundStyle(.red)
                } else if target == nil, let existing {
                    Text("更新会替换「\(existing.name)」已保存的分栏宽度与显示状态。")
                        .foregroundStyle(.secondary)
                }
                if saveFailed {
                    Text("无法保存布局名称。请检查名称及预设是否仍存在。").foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(target != nil ? "重命名" : existing == nil ? "保存" : "更新布局") {
                        let saved: Bool
                        switch operation {
                        case .save(let layout):
                            saved = presets.save(name: name, layout: layout, replacing: existing?.id)
                        case .rename(let preset):
                            saved = presets.rename(preset.id, to: name)
                        }
                        if saved { dismiss() }
                        else { saveFailed = true }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(duplicate || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 360)
        }
    }
}
