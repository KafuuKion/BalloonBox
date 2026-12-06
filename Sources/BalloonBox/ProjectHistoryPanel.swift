import SwiftUI

struct ProjectHistoryButton: View {
    let history: ProjectActionHistory
    let workspaceBusy: Bool
    @State private var isPresented = false

    var body: some View {
        Button("操作历史", systemImage: "clock.arrow.circlepath") {
            // A typed field value becomes its row now, not a late commit after a jump that drops the redo rows (BX-21).
            LiveCoordinateTextField.commitPendingEdits()
            history.finishGesture()
            isPresented = true
        }
        .help("查看操作历史或调整保留步数")
        .disabled(workspaceBusy || history.isHistoryNavigationBlocked)
        .popover(isPresented: $isPresented) {
            ProjectHistoryPanel(history: history, workspaceBusy: workspaceBusy)
        }
    }
}

private struct ProjectHistoryPanel: View {
    let history: ProjectActionHistory
    let workspaceBusy: Bool
    @State private var limitText: String
    @State private var navigating = false
    @State private var failure: String?
    @FocusState private var historyFocused: Bool

    init(history: ProjectActionHistory, workspaceBusy: Bool) {
        self.history = history
        self.workspaceBusy = workspaceBusy
        _limitText = State(initialValue: String(history.limit))
    }

    private var blocked: Bool { workspaceBusy || history.isHistoryNavigationBlocked }
    private var busy: Bool { blocked || navigating }
    private var proposedLimit: Int? {
        let text = limitText.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .widthInsensitive, locale: nil)
        guard let number = Int(text), number >= 0 else { return nil }
        return number
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("操作历史").font(.headline)
                Spacer()
                Button("撤回", systemImage: "arrow.uturn.backward") {
                    navigate { try await history.undo() }
                }
                .disabled(!history.canUndo)
                Button("重做", systemImage: "arrow.uturn.forward") {
                    navigate { try await history.redo() }
                }
                .disabled(!history.canRedo)
                Button("回到最新", action: returnToLatest)
                    .disabled(!history.canRedo)
                    .help("跳到最新的操作（历史列表中按 End）")
            }
            if history.rows.isEmpty {
                Text(history.limit == 0 ? "操作记录已关闭" : "还没有可撤回的操作")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                let currentID = history.cursor > 0 ? history.rows[history.cursor - 1].id : nil
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            entry("最早保留的状态", id: nil, current: currentID == nil)
                            ForEach(history.rows.enumerated(), id: \.element.id) { index, row in
                                entry("\(index + 1). \(row.title)", id: row.id, current: row.id == currentID)
                            }
                        }
                    }
                    .onAppear { scroll.scrollTo(currentID?.uuidString ?? "start") }
                    .onChange(of: currentID) { _, id in scroll.scrollTo(id?.uuidString ?? "start") }
                }
                .frame(height: min(CGFloat(history.rows.count + 1) * 29, 230))
                .focusable()
                .focused($historyFocused)
                .onKeyPress(.end, phases: .down) { press in
                    guard !busy, history.canRedo,
                          press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
                    returnToLatest()
                    return .handled
                }
                .accessibilityLabel("历史记录")
            }
            Divider()
            HStack {
                Text("保留步数")
                TextField("保留步数", text: $limitText)
                    .labelsHidden()
                    .onSubmit { applyLimit() }
                Button("应用", action: applyLimit)
                    .disabled(proposedLimit == nil || proposedLimit == history.limit)
            }
            .disabled(history.isLoadingImport)
            if proposedLimit == nil {
                Text("请输入有效的非负整数。").foregroundStyle(.secondary)
            } else if proposedLimit == 0 && history.limit != 0 {
                Text("设为0会清空历史并停止记录。").foregroundStyle(.secondary)
            } else if let limit = proposedLimit, limit < history.rows.count {
                Text("应用后将保留\(limit)步，超出的记录会移除。").foregroundStyle(.secondary)
            }
            if let failure { Text(failure).foregroundStyle(.secondary) }
        }
        .disabled(blocked)
        .padding()
        .frame(width: 320)
        .onAppear { historyFocused = !history.rows.isEmpty }
        .onChange(of: history.limit) { _, newValue in limitText = String(newValue) }
    }

    private func entry(_ title: String, id: UUID?, current: Bool) -> some View {
        Button {
            navigate {
                history.finishGesture()
                if let id {
                    guard let index = history.rows.firstIndex(where: { $0.id == id }) else { return }
                    try await history.jump(to: index + 1)
                } else {
                    try await history.jump(to: 0)
                }
            }
        } label: {
            HStack {
                Image(systemName: "checkmark").opacity(current ? 1 : 0)
                    .accessibilityHidden(true)
                Text(title).lineLimit(2)
                Spacer()
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 26)
            .background(current ? Color.accentColor.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(current ? "当前位置" : "")
        .accessibilityAddTraits(current ? .isSelected : [])
        .id(id?.uuidString ?? "start")
    }

    private func returnToLatest() {
        guard !busy, history.canRedo else { return }
        historyFocused = true
        navigate { try await history.jump(to: history.rows.count) }
    }

    private func navigate(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        navigating = true
        failure = nil
        Task { @MainActor in
            defer { navigating = false }
            guard !blocked else { return }
            do { try await operation() }
            catch { failure = error.localizedDescription }
        }
    }

    private func applyLimit() {
        guard !busy, !history.isLoadingImport, let limit = proposedLimit else { return }
        history.setLimit(limit)
        limitText = String(history.limit)
    }
}
