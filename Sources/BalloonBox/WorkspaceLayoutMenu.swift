import SwiftUI

struct WorkspaceLayoutMenu: View {
    private struct Draft: Identifiable {
        let id = UUID()
        let layout: WorkspacePanelActions.Layout
    }

    let actions: WorkspacePanelActions
    let presets: WorkspaceLayoutPresets
    @State private var draft: Draft?

    var body: some View {
        Menu {
            Button("保存当前布局…") {
                if let layout = actions.layout { draft = Draft(layout: layout) }
            }
            if !presets.presets.isEmpty {
                Divider()
                ForEach(presets.presets) { preset in
                    Button { actions.applyPreset(preset) } label: { Text(preset.name) }
                }
            }
        } label: {
            Label("工作区布局", systemImage: "rectangle.split.3x1")
        }
        .sheet(item: $draft) { draft in
            NameSheet(presets: presets, layout: draft.layout)
        }
    }

    private struct NameSheet: View {
        let presets: WorkspaceLayoutPresets
        let layout: WorkspacePanelActions.Layout
        @Environment(\.dismiss) private var dismiss
        @State private var name = ""
        @State private var saveFailed = false

        var body: some View {
            let existing = presets.preset(named: name)
            VStack(alignment: .leading, spacing: 12) {
                Text("保存工作区布局").font(.headline)
                TextField("布局名称", text: $name)
                    .onChange(of: name) { saveFailed = false }
                if let existing {
                    Text("更新会替换「\(existing.name)」已保存的分栏宽度与显示状态。")
                        .foregroundStyle(.secondary)
                }
                if saveFailed {
                    Text("无法保存此布局。请输入有效名称。").foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(existing == nil ? "保存" : "更新布局") {
                        if presets.save(name: name, layout: layout, replacing: existing?.id) { dismiss() }
                        else { saveFailed = true }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 360)
        }
    }
}
