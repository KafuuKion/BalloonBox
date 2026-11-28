import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct StaticAssetCatalogSheet: View {
    let onImport: @MainActor (StaticAssetCatalog.PreparedAsset) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("balloonbox.staticAssetCatalogBookmark") private var bookmark = Data()
    @AppStorage("balloonbox.staticAssetCatalogSelection") private var recentSelection: String?
    @State private var catalog: StaticAssetCatalog?
    @State private var selection: String?
    @State private var busy = false
    @State private var failure: Failure?

    private struct Failure {
        enum Retry {
            case catalog(URL?)
            case asset(StaticAssetCatalog.Asset, URL)
        }

        let error: Error
        let retry: Retry
    }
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
            if let failure { recovery(failure) }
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
                start { await load(url) }
            } catch {
                failure = Failure(error: StaticAssetCatalog.CatalogError.archiveUnavailable, retry: .catalog(nil))
            }
        }
        .onChange(of: selection) { _, key in recordSelection(key) }
        .onDisappear { request?.cancel() }
    }

    private func recordSelection(_ key: String?) {
        if let key { recentSelection = key }
        if case .asset(let asset, _) = failure?.retry, asset.key != key {
            failure = nil
        }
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

    private func recovery(_ failure: Failure) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(failure.error.localizedDescription, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .textSelection(.enabled)
            HStack {
                switch failure.retry {
                case .catalog(let previous):
                    Button("重新关联目录…") { chooseCatalog(near: previous) }
                case .asset(let asset, let source):
                    Button("重新选择「\(asset.display_name)」的文件…") {
                        chooseModel(near: source)
                    }
                    if case .wrongAsset(let matches) = failure.error as? StaticAssetCatalog.CatalogError,
                       matches.count == 1,
                       let catalog, let match = catalog.assets.first(where: { $0.key == matches.first }) {
                        Button("改选「\(match.display_name)」并导入") {
                            selection = match.key
                            recordSelection(match.key)
                            start { await importFile(source, for: match, in: catalog) }
                        }
                    }
                }
            }
        }
        .disabled(busy)
    }

    private func chooseCatalog(near previous: URL? = nil) {
        let panel = NSOpenPanel()
        panel.title = "选择 BalloonBox 本机静态资产目录"
        panel.prompt = previous == nil ? "打开目录" : "重新关联"
        panel.message = "选择 BalloonBox-Current-Static-Catalog-LOCAL.zip。"
        panel.allowedContentTypes = [.zip]
        panel.directoryURL = previous?.deletingLastPathComponent()
        start {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            await load(url)
        }
    }

    private func load(_ url: URL) async {
        do {
            let read = try await StaticAssetCatalog.open(url)
            try Task.checkCancellation()
            catalog = read
            selection = read.restoredSelection(current: selection, recent: recentSelection)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            bookmark = (try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]))
                ?? (try? url.bookmarkData(options: [.minimalBookmark])) ?? Data()
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            failure = Failure(error: error, retry: .catalog(url))
        }
    }

    private func chooseModel(near previous: URL? = nil) {
        guard let catalog, let asset = selected else { return }
        let panel = NSOpenPanel()
        panel.title = asset.display_name
        panel.prompt = "选取并导入"
        panel.allowedContentTypes = [.usdz]
        panel.directoryURL = previous?.deletingLastPathComponent()
        if asset.canPrepareLocally {
            panel.allowedContentTypes += ["glb", "fbx"].compactMap { UTType(filenameExtension: $0, conformingTo: .data) }
        }
        panel.message = asset.canPrepareLocally
            ? "选择此形态的正式原件或已验证 USDZ。"
            : "选择此形态的已验证 USDZ。"
        start {
            guard await panel.begin() == .OK, let source = panel.url else { return }
            await importFile(source, for: asset, in: catalog)
        }
    }

    private func importFile(_ source: URL, for asset: StaticAssetCatalog.Asset, in catalog: StaticAssetCatalog) async {
        do {
            let prepared = try await catalog.prepare(source, for: asset)
            try Task.checkCancellation()
            try await onImport(prepared)
            dismiss()
        } catch is CancellationError {
            return
        } catch {
            failure = Failure(error: error, retry: .asset(asset, source))
        }
    }

    private func start(_ action: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        busy = true
        request = Task { @MainActor in
            defer { busy = false }
            await action()
        }
    }
}
