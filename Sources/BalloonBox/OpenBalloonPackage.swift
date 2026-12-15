import CryptoKit
import Foundation

/// A handoff is identified by its four source NPZs, independent of the zip wrapper or its location.
struct OpenBalloonPackage {
    typealias Endpoint = RoundOpenSource.Endpoint

    enum Family: CaseIterable {
        case round, donut, treble

        var name: String {
            switch self {
            case .round: "Round v11"
            case .donut: "Donut D20 v5"
            case .treble: "Treble"
            }
        }

        /// The 2026-12-04 approved handoffs, SHA-256 over D, P, N, MAX in that order.
        var approvedFingerprint: String {
            switch self {
            case .round: "52d631383ff4b1583975fcdfd244c29c249e71c2cffbfe8cd5497b9ffc8bcc86"
            case .donut: "e46be08a96d7db1b00f7f6d0e932b126c4eee63d5ea133eec55eee4b9f8d77e9"
            case .treble: "86223e3ca3861fa7beeafacd3200214d1e17075e702a85069db701b9acea3e94"
            }
        }

        func path(for endpoint: Endpoint) -> String {
            switch self {
            case .round: RoundOpenSource.fileName(endpoint)
            case .donut: String(ShellOpenSource.relativePath(.donut, endpoint).dropFirst("models/".count))
            case .treble: ShellOpenSource.relativePath(.treble, endpoint)
            }
        }
    }

    enum LoadError: LocalizedError {
        case unrecognized, ambiguous, incomplete(String, String), wrongFamily(String), identityMismatch

        var errorDescription: String? {
            switch self {
            case .unrecognized:
                "请选择 Round v11、Donut D20 v5 或 Treble 解开态的充放气交接包（ZIP 或解压后的文件夹）。"
            case .ambiguous:
                "所选文件含有多套或重复的充放气网格。请选择只含一套四态网格的原件。"
            case .incomplete(let family, let state):
                "\(family) 交接包缺少\(state)网格。请选择含排空、松弛、正常和最大四态的完整原件。"
            case .wrongFamily(let family):
                "交接包的网格属于\(family)。请选择保留原有四态文件名的交接包。"
            case .identityMismatch:
                "所选交接包的四态网格与项目保存的原件不符。请选择项目使用的交接包。"
            }
        }
    }

    let family: Family
    let fingerprint: String
    let files: [Endpoint: Data]

    private struct Candidate {
        let path: String
        let read: () throws -> Data
    }

    static func load(from url: URL, expecting expected: String? = nil) throws -> Self {
        try Task.checkCancellation()
        let candidates: [Candidate]
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            let root = url.resolvingSymlinksInPath().standardizedFileURL
            let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
            let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])
            var files: [Candidate] = []
            while let item = entries?.nextObject() as? URL {
                try Task.checkCancellation()
                let path = item.standardizedFileURL.path
                guard item.pathExtension == "npz", path.hasPrefix(base),
                      try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else { continue }
                files.append(Candidate(path: String(path.dropFirst(base.count)), read: { try Data(contentsOf: item) }))
            }
            candidates = files
        } else {
            let zip: ZipArchiveReader
            do {
                zip = try ZipArchiveReader(contentsOf: url)
            } catch ZipArchiveReader.ReadError.notAnArchive {
                throw LoadError.unrecognized
            }
            candidates = zip.entries.filter { $0.name.hasSuffix(".npz") }.map { entry in
                Candidate(path: entry.name, read: { try zip.contents(of: entry) })
            }
        }

        let families = Family.allCases.compactMap { family -> (Family, [[Candidate]])? in
            let matches = Endpoint.allCases.map { endpoint in
                let path = family.path(for: endpoint)
                return candidates.filter { $0.path == path || $0.path.hasSuffix("/" + path) }
            }
            return matches.allSatisfy(\.isEmpty) ? nil : (family, matches)
        }
        guard let (family, matches) = families.first else { throw LoadError.unrecognized }
        let expected = expected?.lowercased()
        if let expected, let recordedFamily = Family.allCases.first(where: { $0.approvedFingerprint == expected }),
           recordedFamily != family {
            throw LoadError.identityMismatch
        }
        guard families.count == 1, matches.allSatisfy({ $0.count <= 1 }) else { throw LoadError.ambiguous }

        for (endpoint, candidates) in zip(Endpoint.allCases, matches) where candidates.isEmpty {
            let title: String
            switch endpoint {
            case .deflated: title = "排空"
            case .puffed: title = "松弛"
            case .normal: title = "正常"
            case .max: title = "最大"
            }
            throw LoadError.incomplete(family.name, title)
        }
        var files: [Endpoint: Data] = [:]
        var digest = SHA256()
        for (endpoint, candidates) in zip(Endpoint.allCases, matches) {
            try Task.checkCancellation()
            let data = try candidates[0].read()
            digest.update(data: data)
            files[endpoint] = data
        }
        try Task.checkCancellation()
        let fingerprint = digest.finalize().map { String(format: "%02x", $0) }.joined()
        if let expected {
            guard fingerprint == expected else { throw LoadError.identityMismatch }
        } else if let known = Family.allCases.first(where: { $0.approvedFingerprint == fingerprint }), known != family {
            // Recognize a known payload even when all of its files have been renamed as another family.
            throw LoadError.wrongFamily(known.name)
        }
        return Self(family: family, fingerprint: fingerprint, files: files)
    }
}
