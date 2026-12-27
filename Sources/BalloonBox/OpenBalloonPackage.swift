import CryptoKit
import Foundation

/// A handoff is identified by its four source meshes (legacy 2026-12-04 NPZ or unified 2026-12-27 7-family GLB),
/// independent of the zip wrapper or its location.
struct OpenBalloonPackage {
    typealias Endpoint = RoundOpenSource.Endpoint

    enum Format: Sendable {
        case npz
        case glb
    }

    enum Family: String, CaseIterable, Sendable {
        case round, donut, treble, notes, bunny, rabbitCookie, heart

        var name: String {
            switch self {
            case .round: "Round"
            case .donut: "Donut"
            case .treble: "Treble"
            case .notes: "Notes"
            case .bunny: "Bunny"
            case .rabbitCookie: "Rabbit-cookie"
            case .heart: "Heart"
            }
        }

        /// The 2026-12-04 approved NPZ handoffs, SHA-256 over D, P, N, MAX in that order.
        var approvedFingerprint: String? {
            switch self {
            case .round: "52d631383ff4b1583975fcdfd244c29c249e71c2cffbfe8cd5497b9ffc8bcc86"
            case .donut: "e46be08a96d7db1b00f7f6d0e932b126c4eee63d5ea133eec55eee4b9f8d77e9"
            case .treble: "86223e3ca3861fa7beeafacd3200214d1e17075e702a85069db701b9acea3e94"
            case .notes, .bunny, .rabbitCookie, .heart: nil
            }
        }

        func npzPath(for endpoint: Endpoint) -> String? {
            switch self {
            case .round: RoundOpenSource.fileName(endpoint)
            case .donut: String(ShellOpenSource.relativePath(.donut, endpoint).dropFirst("models/".count))
            case .treble: ShellOpenSource.relativePath(.treble, endpoint)
            case .notes, .bunny, .rabbitCookie, .heart: nil
            }
        }

        static func parseGLBPrefix(_ raw: String) -> Family? {
            let s = raw.lowercased().replacingOccurrences(of: "_", with: "-")
            if s.hasPrefix("rabbit-cookie") || s.hasPrefix("rabbitcookie") { return .rabbitCookie }
            if s.hasPrefix("round") { return .round }
            if s.hasPrefix("donut") { return .donut }
            if s.hasPrefix("treble") { return .treble }
            if s.hasPrefix("notes") { return .notes }
            if s.hasPrefix("bunny") { return .bunny }
            if s.hasPrefix("heart") { return .heart }
            return nil
        }

        var shellFamily: ShellOpenSource.Family {
            switch self {
            case .round: .round
            case .donut: .donut
            case .treble: .treble
            case .notes: .notes
            case .bunny: .bunny
            case .rabbitCookie: .rabbitCookie
            case .heart: .heart
            }
        }
    }

    enum LoadError: LocalizedError {
        case unrecognized, ambiguous, incomplete(String, String), wrongFamily(String), identityMismatch

        var errorDescription: String? {
            switch self {
            case .unrecognized:
                "请选择七族气球（Round、Donut、Treble、Notes、Bunny、Rabbit-cookie、Heart）的四态充放气交接包（ZIP 或解压后的文件夹）。"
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
    let format: Format
    let fingerprint: String
    let files: [Endpoint: Data]

    private struct Candidate {
        let path: String
        let read: () throws -> Data
    }

    private struct GLBManifestEntry: Decodable {
        let name: String
        let filename: String
    }

    static func load(from url: URL, expecting expected: String? = nil) throws -> Self {
        try Task.checkCancellation()
        var npzCandidates: [Candidate] = []
        var glbCandidates: [Candidate] = []
        var manifestCandidate: Candidate?

        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            let root = url.resolvingSymlinksInPath().standardizedFileURL
            let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
            let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])
            while let item = entries?.nextObject() as? URL {
                try Task.checkCancellation()
                let path = item.standardizedFileURL.path
                guard path.hasPrefix(base),
                      try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else { continue }
                let rel = String(path.dropFirst(base.count))
                let ext = item.pathExtension.lowercased()
                if ext == "npz" {
                    npzCandidates.append(Candidate(path: rel, read: { try Data(contentsOf: item) }))
                } else if ext == "glb" {
                    glbCandidates.append(Candidate(path: rel, read: { try Data(contentsOf: item) }))
                } else if item.lastPathComponent.uppercased() == "MANIFEST.JSON" && manifestCandidate == nil {
                    manifestCandidate = Candidate(path: rel, read: { try Data(contentsOf: item) })
                }
            }
        } else {
            let zip: ZipArchiveReader
            do {
                zip = try ZipArchiveReader(contentsOf: url)
            } catch ZipArchiveReader.ReadError.notAnArchive {
                throw LoadError.unrecognized
            }
            for entry in zip.entries {
                let lower = entry.name.lowercased()
                if lower.hasSuffix(".npz") {
                    npzCandidates.append(Candidate(path: entry.name, read: { try zip.contents(of: entry) }))
                } else if lower.hasSuffix(".glb") {
                    glbCandidates.append(Candidate(path: entry.name, read: { try zip.contents(of: entry) }))
                } else if (entry.name as NSString).lastPathComponent.uppercased() == "MANIFEST.JSON" && manifestCandidate == nil {
                    manifestCandidate = Candidate(path: entry.name, read: { try zip.contents(of: entry) })
                }
            }
        }

        // 1. Legacy 2026-12-04 NPZ packages (exact path & SHA-256 compatibility)
        let npzFamilies = Family.allCases.compactMap { family -> (Family, [[Candidate]])? in
            let matches = Endpoint.allCases.map { endpoint -> [Candidate] in
                guard let path = family.npzPath(for: endpoint) else { return [] }
                return npzCandidates.filter { $0.path == path || $0.path.hasSuffix("/" + path) }
            }
            return matches.allSatisfy(\.isEmpty) ? nil : (family, matches)
        }
        if let (family, matches) = npzFamilies.first {
            let expected = expected?.lowercased()
            if let expected, let recordedFamily = Family.allCases.first(where: { $0.approvedFingerprint == expected }),
               recordedFamily != family {
                throw LoadError.identityMismatch
            }
            guard npzFamilies.count == 1, matches.allSatisfy({ $0.count <= 1 }) else { throw LoadError.ambiguous }
            return try finalize(family: family, format: .npz, matches: matches, expected: expected)
        }

        // 2. Unified 2026-12-27 7-family GLB packages (MANIFEST.json or 4-state GLB filenames)
        if !glbCandidates.isEmpty {
            if let manifestCandidate,
               let manifestData = try? manifestCandidate.read(),
               let entries = try? JSONDecoder().decode([GLBManifestEntry].self, from: manifestData),
               !entries.isEmpty {
                var detectedFamily: Family?
                var byEndpoint: [Endpoint: [Candidate]] = [:]
                for entry in entries {
                    guard let parsed = parseGLBState(entry.name) ?? parseGLBState(entry.filename) else { continue }
                    if let existing = detectedFamily, existing != parsed.family { throw LoadError.ambiguous }
                    detectedFamily = parsed.family
                    let matched = glbCandidates.filter {
                        ($0.path as NSString).lastPathComponent == entry.filename || $0.path == entry.filename
                    }
                    byEndpoint[parsed.endpoint, default: []].append(contentsOf: matched)
                }
                if let family = detectedFamily {
                    let matches = Endpoint.allCases.map { byEndpoint[$0] ?? [] }
                    guard matches.allSatisfy({ $0.count <= 1 }) else { throw LoadError.ambiguous }
                    return try finalize(family: family, format: .glb, matches: matches, expected: expected?.lowercased())
                }
            }

            // Filename fallback without MANIFEST.json
            var detectedFamily: Family?
            var byEndpoint: [Endpoint: [Candidate]] = [:]
            for c in glbCandidates {
                let base = (c.path as NSString).lastPathComponent
                guard let parsed = parseGLBState(base) else { continue }
                if let existing = detectedFamily, existing != parsed.family { throw LoadError.ambiguous }
                detectedFamily = parsed.family
                byEndpoint[parsed.endpoint, default: []].append(c)
            }
            if let family = detectedFamily {
                let matches = Endpoint.allCases.map { byEndpoint[$0] ?? [] }
                guard matches.allSatisfy({ $0.count <= 1 }) else { throw LoadError.ambiguous }
                return try finalize(family: family, format: .glb, matches: matches, expected: expected?.lowercased())
            }
        }

        throw LoadError.unrecognized
    }

    private static func parseGLBState(_ raw: String) -> (family: Family, endpoint: Endpoint)? {
        let stem = (raw as NSString).deletingPathExtension.lowercased().replacingOccurrences(of: "_", with: "-")
        guard let family = Family.parseGLBPrefix(stem) else { return nil }
        let prefix: String
        switch family {
        case .rabbitCookie: prefix = stem.hasPrefix("rabbit-cookie") ? "rabbit-cookie" : "rabbitcookie"
        case .round: prefix = "round"
        case .donut: prefix = "donut"
        case .treble: prefix = "treble"
        case .notes: prefix = "notes"
        case .bunny: prefix = "bunny"
        case .heart: prefix = "heart"
        }
        let rest = String(stem.dropFirst(prefix.count))
        let tokens = rest.split(separator: "-").map(String.init)
        guard let stateToken = tokens.first else { return nil }
        switch stateToken {
        case "d", "deflated": return (family, .deflated)
        case "p", "puffed": return (family, .puffed)
        case "n", "normal": return (family, .normal)
        case "max": return (family, .max)
        default: return nil
        }
    }

    private static func finalize(family: Family, format: Format, matches: [[Candidate]], expected: String?) throws -> Self {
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
        } else if format == .npz,
                  let known = Family.allCases.first(where: { $0.approvedFingerprint == fingerprint }), known != family {
            // Recognize a known payload even when all of its files have been renamed as another family.
            throw LoadError.wrongFamily(known.name)
        }
        return Self(family: family, format: format, fingerprint: fingerprint, files: files)
    }
}
