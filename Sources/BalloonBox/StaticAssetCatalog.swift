import CryptoKit
import Darwin
import Foundation

struct StaticAssetCatalog: Sendable {
    struct Asset: Decodable, Identifiable, Sendable {
        struct Reference: Decodable, Sendable {
            let sha256: String
            let url: URL?
            let file_name: String?
        }

        struct Recipe: Decodable, Sendable {
            let file_name: String
            let sha256: String
            let url: String
            let pipeline: String?
        }

        struct MacEvidence: Decodable, Sendable {
            let scope: String
            let native_carrier: Reference?
            let local_replay_carrier: Reference?
            let apple_carrier: Reference?
        }

        struct Route: Decodable, Sendable {
            let source: Reference
            let outputs: [Reference]?
        }

        let key: String
        let display_name: String
        let companion_to: String?
        let source: Reference
        let recipe: Recipe
        let cloud_carrier: Reference?
        let mac: MacEvidence
        let art_scope: String
        let replay_routes: [Route]?

        var id: String { key }
        var holdLabel: String? {
            if art_scope.contains("技术 HOLD") || art_scope.contains("穿插") { return "技术 HOLD" }
            if art_scope.contains("HOLD") { return "保留原 HOLD" }
            return nil
        }
        var canPrepareLocally: Bool { recipe.url.hasPrefix("./") && recipe.pipeline == nil }

        var carriers: [Reference] {
            [mac.apple_carrier, mac.local_replay_carrier, mac.native_carrier, cloud_carrier].compactMap { $0 }
        }

        func accepts(_ digest: String, usd: Bool) -> Bool {
            usd ? usdFingerprints.contains(digest) : canPrepareLocally && source.sha256 == digest
        }

        private var usdFingerprints: Set<String> {
            let routes = replay_routes ?? []
            return Set(carriers.map(\.sha256) + routes.flatMap { ($0.outputs ?? []).map(\.sha256) })
        }
    }

    struct PreparedAsset: Sendable {
        let url: URL
        let sha256: String
    }

    enum CatalogError: LocalizedError {
        case archiveUnavailable, unsupportedArchive, assetUnavailable
        case wrongAsset(matches: [String]), usdRequired, pythonRequired, replayFailed(String)

        var errorDescription: String? {
            switch self {
            case .archiveUnavailable: "原目录文件已移动、删除或无法读取。"
            case .unsupportedArchive: "这个 ZIP 与当前目录的已验证版本不符。"
            case .assetUnavailable: "所选文件已移动、删除或无法读取。"
            case .wrongAsset: "所选文件内容与此形态不符。同名文件也可能是其他版本。"
            case .usdRequired: "此资产请使用目录指定的已验证 USDZ。"
            case .pythonRequired: "未找到支持此回放的本机 Python 3 和 NumPy。可改用已验证 USDZ。"
            case .replayFailed(let detail): "无法从所选原件准备 USDZ。\n\(detail)"
            }
        }
    }

    private struct Index: Decodable {
        let schema: Int
        let assets: [Asset]
        let companion_assets: [Asset]
    }

    // The external package contains executable recovery scripts. Pin this exact local edition.
    private static let archiveDigest = "49d735f8f84163fe03bb2fc0622de558c69f33f99ffe502c6229eb73328607a8"
    private let archive: Data
    let defaults: [Asset]
    let alternatives: [Asset]
    var assets: [Asset] { defaults + alternatives }

    func restoredSelection(current: String?, recent: String?) -> String? {
        let available = assets
        for case let key? in [current, recent] {
            if available.contains(where: { $0.key == key }) { return key }
        }
        return available.first?.key
    }

    static func open(_ url: URL) async throws -> Self {
        try await background {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let size: Int?
            do { size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize }
            catch { throw CatalogError.archiveUnavailable }
            guard size == 286_192 else { throw CatalogError.unsupportedArchive }
            let archive: Data
            do { archive = try Data(contentsOf: url) }
            catch { throw CatalogError.archiveUnavailable }
            guard sha(archive) == archiveDigest else { throw CatalogError.unsupportedArchive }
            return try withScratchDirectory { scratch in
                let zip = scratch.appending(path: "catalog.zip")
                try archive.write(to: zip, options: .withoutOverwriting)
                let indexURL = scratch.appending(path: "index.json")
                try run("/usr/bin/unzip", ["-p", zip.path, "catalog.json"], output: indexURL, in: scratch)
                let index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: indexURL))
                guard index.schema == 1 else { throw CatalogError.unsupportedArchive }
                return Self(archive: archive, defaults: index.assets, alternatives: index.companion_assets)
            }
        }
    }

    func prepare(_ source: URL, for asset: Asset, library: URL? = nil) async throws -> PreparedAsset {
        let catalog = self
        return try await Self.background {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let digest: String
            do { digest = try Self.fingerprint(source) }
            catch is CancellationError { throw CancellationError() }
            catch { throw CatalogError.assetUnavailable }
            let usd = source.pathExtension.lowercased() == "usdz"
            if !usd && asset.source.sha256 == digest && !asset.canPrepareLocally {
                throw CatalogError.usdRequired
            }
            guard asset.accepts(digest, usd: usd) else {
                let matches = catalog.assets.filter { $0.accepts(digest, usd: usd) }.map(\.key)
                throw CatalogError.wrongAsset(matches: matches)
            }
            if usd { return PreparedAsset(url: source, sha256: digest) }
            return try Self.withScratchDirectory { scratch in
                let zip = scratch.appending(path: "catalog.zip")
                try catalog.archive.write(to: zip, options: .withoutOverwriting)
                let recipe = scratch.appending(path: asset.recipe.file_name)
                let script = scratch.appending(path: "catalog.py")
                let index = scratch.appending(path: "catalog.json")
                for file in [recipe, script, index] {
                    try Self.run("/usr/bin/unzip", ["-p", zip.path, file.lastPathComponent], output: file, in: scratch)
                }
                guard try Self.fingerprint(recipe) == asset.recipe.sha256 else { throw CatalogError.unsupportedArchive }
                let python = try Self.findPython(in: scratch)
                let result = scratch.appending(path: "prepared.usdz")
                try Self.run(python, ["-I", script.path, "build", source.path, recipe.path, result.path, "--asset", asset.key],
                             output: nil, in: scratch)
                try Task.checkCancellation()

                // Existing projects refer to the returned file, so keep each distinct output once.
                let storage = try library ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                                    appropriateFor: nil, create: true)
                    .appending(path: "BalloonBox/StaticAssets", directoryHint: .isDirectory)
                let resultDigest = try Self.fingerprint(result)
                let folder = storage.appending(path: resultDigest, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = folder.appending(path: asset.display_name + ".usdz")
                let staging = folder.appending(path: ".\(UUID().uuidString).usdz")
                defer { try? FileManager.default.removeItem(at: staging) }
                try FileManager.default.copyItem(at: result, to: staging)
                try Task.checkCancellation()
                if link(staging.path, target.path) != 0 {
                    let code = errno
                    guard code == EEXIST, try Self.fingerprint(target) == resultDigest else {
                        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                    }
                }
                return PreparedAsset(url: target, sha256: resultDigest)
            }
        }
    }

    private static func background<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        let worker = Task.detached(priority: .userInitiated) { try body() }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private static func withScratchDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let root = FileManager.default.temporaryDirectory.appending(path: "BalloonBox-Asset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        return try body(root)
    }

    private static func findPython(in scratch: URL) throws -> String {
        for path in ["/usr/local/bin/python3", "/opt/homebrew/bin/python3"] where FileManager.default.isExecutableFile(atPath: path) {
            if (try? run(path, ["-I", "-c", "import numpy"], output: nil, in: scratch)) != nil { return path }
            try Task.checkCancellation()
        }
        throw CatalogError.pythonRequired
    }

    private static func run(_ path: String, _ arguments: [String], output: URL?, in scratch: URL) throws {
        try Task.checkCancellation()
        let logURL = scratch.appending(path: "process.log")
        try Data().write(to: logURL)
        let log = try FileHandle(forWritingTo: logURL)
        let stdout: FileHandle
        if let output {
            try Data().write(to: output, options: .withoutOverwriting)
            stdout = try FileHandle(forWritingTo: output)
        } else {
            stdout = log
        }
        defer {
            if output != nil { try? stdout.close() }
            try? log.close()
        }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: path)
        tool.arguments = arguments
        tool.currentDirectoryURL = scratch
        tool.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": scratch.path]
        tool.standardOutput = stdout
        tool.standardError = log
        try tool.run()
        while tool.isRunning {
            if Task.isCancelled {
                tool.terminate()
                tool.waitUntilExit()
                throw CancellationError()
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard tool.terminationStatus == 0 else {
            let reader = try FileHandle(forReadingFrom: logURL)
            defer { try? reader.close() }
            let length = try reader.seekToEnd()
            try reader.seek(toOffset: length > 1600 ? length - 1600 : 0)
            let detail = String(decoding: try reader.readToEnd() ?? Data(), as: UTF8.self)
            throw CatalogError.replayFailed(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func fingerprint(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return hex(hash.finalize())
    }

    private static func sha(_ bytes: Data) -> String { hex(SHA256.hash(data: bytes)) }
    private static func hex(_ hash: SHA256.Digest) -> String {
        hash.map { String(format: "%02x", $0) }.joined()
    }
}
