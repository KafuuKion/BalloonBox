import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct StaticAssetCatalogSheet: View {
    let onImport: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("balloonbox.staticAssetCatalogBookmark") private var bookmark = Data()
    @State private var catalog: StaticAssetCatalog?
    @State private var selection: String?
    @State private var busy = false
    @State private var message: String?
    @State private var request: Task<Void, Never>?

    private var selected: StaticAssetCatalog.Asset? {
        catalog?.assets.first { $0.key == selection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本机静态资产").font(.headline)
                Spacer()
                Button("选择目录 ZIP…") { chooseCatalog() }.disabled(busy)
            }
            if let catalog {
                HSplitView {
                    List(selection: $selection) {
                        Section("默认形态") {
                            ForEach(catalog.defaults) { asset in
                                row(asset)
                            }
                        }
                        Section("同族另选") {
                            ForEach(catalog.alternatives) { asset in
                                row(asset)
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .frame(minWidth: 240)
                    ScrollView {
                        if let selected {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(selected.display_name).font(.title3)
                                if let parent = catalog.assets.first(where: { $0.key == selected.companion_to }) {
                                    Text("同族默认 · \(parent.display_name)").foregroundStyle(.secondary)
                                }
                                if let hold = selected.holdLabel {
                                    Label(hold, systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(.orange)
                                }
                                Text("原批准范围").font(.headline)
                                Text(selected.art_scope)
                                Text("本机验证").font(.headline)
                                Text(selected.mac.scope)
                                if let url = selected.source.url {
                                    Link("查看正式源文件", destination: url)
                                }
                                if let carrier = selected.carriers.first(where: { $0.url != nil || $0.file_name != nil }) {
                                    if let url = carrier.url {
                                        Link("查看已验证 USDZ", destination: url)
                                    }
                                    if let fileName = carrier.file_name {
                                        Text("已验证 USDZ · \(fileName)").foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                }
                                Text(selected.canPrepareLocally
                                     ? "可选择正式原件生成 USDZ，或直接导入已验证 USDZ。"
                                     : "请选择该条目已验证的 USDZ。")
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                        }
                    }
                    .frame(minWidth: 285)
                }
                .disabled(busy)
            } else {
                ContentUnavailableView("选择本机目录",
                                       systemImage: "shippingbox",
                                       description: Text("选择 BalloonBox-Current-Static-Catalog-LOCAL.zip。"))
                    .frame(maxHeight: .infinity)
            }
            if busy { ProgressView("正在读取或准备资产…").controlSize(.small) }
            if let message {
                Text(message).font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button(busy ? "取消" : "关闭", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("选取文件并导入…") { chooseModel() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || selected == nil)
            }
        }
        .padding(16)
        .frame(minWidth: 650, idealWidth: 730, minHeight: 410, idealHeight: 490)
        .task {
            guard catalog == nil, !bookmark.isEmpty else { return }
            do {
                var stale = false
                let url = try (try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withSecurityScope],
                                        relativeTo: nil, bookmarkDataIsStale: &stale))
                    ?? URL(resolvingBookmarkData: bookmark, options: [.withoutUI],
                           relativeTo: nil, bookmarkDataIsStale: &stale)
                open(url)
            } catch {
                message = "目录位置已失效。请选择目录 ZIP。"
            }
        }
        .onDisappear { request?.cancel() }
    }

    private func row(_ asset: StaticAssetCatalog.Asset) -> some View {
        HStack {
            Text(asset.display_name)
            if let hold = asset.holdLabel {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .accessibilityLabel(hold)
            }
        }
        .tag(asset.key)
    }

    private func chooseCatalog() {
        let panel = NSOpenPanel()
        panel.title = "选择 BalloonBox 本机静态资产目录"
        panel.allowedContentTypes = [.zip]
        start {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            try await load(url)
        }
    }

    private func open(_ url: URL) {
        start { try await load(url) }
    }

    private func load(_ url: URL) async throws {
        let read = try await StaticAssetCatalog.open(url)
        try Task.checkCancellation()
        catalog = read
        selection = read.assets.first?.key
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        bookmark = (try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]))
            ?? (try? url.bookmarkData(options: [.minimalBookmark])) ?? Data()
    }

    private func chooseModel() {
        guard let catalog, let asset = selected else { return }
        let panel = NSOpenPanel()
        panel.title = asset.display_name
        panel.allowedContentTypes = [.usdz]
        if asset.canPrepareLocally {
            panel.allowedContentTypes += ["glb", "fbx"].compactMap { UTType(filenameExtension: $0, conformingTo: .data) }
        }
        start {
            guard await panel.begin() == .OK, let source = panel.url else { return }
            let model = try await catalog.prepare(source, for: asset)
            try Task.checkCancellation()
            onImport(model)
            dismiss()
        }
    }

    private func start(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = nil
        request = Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch is CancellationError { return }
            catch { message = error.localizedDescription }
        }
    }
}
