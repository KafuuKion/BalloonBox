import Foundation

/// Portable inventory for an unmodified native archive, not a Linux scene.
public struct NativeHandoff: Encodable {
    public let version: Int
    public let paused: Bool?
    public let resources: [Resource]
    public let authored: [String: Int]

    public struct Resource: Encodable {
        let role: String
        let filename: String
        let sourceSHA256: String
        let embedded: Bool
    }

    enum Failure: LocalizedError {
        case nativeRequired
        case invalidResource(String)
        var errorDescription: String? {
            switch self {
            case .nativeRequired: "需要含原生场景的 .bbproj 或 .bbprojgz 项目。"
            case let .invalidResource(role): "项目中 \(role) 缺少可核对的原件名称或 SHA-256。"
            }
        }
    }

    /// Read the same verified archive as the eventual package, without
    /// resolving or printing macOS security bookmarks.
    public static func inspect(_ url: URL) throws -> Self {
        guard ["bbproj", "bbprojgz"].contains(url.pathExtension.lowercased()),
              let archive = try ProjectAttachmentArchive.open(at: url),
              let scene = try JSONSerialization.jsonObject(with: archive.readScene()) as? [String: Any],
              scene["format"] as? String == "balloonbox.scene", let version = scene["version"] as? Int else {
            throw Failure.nativeRequired
        }
        var resources: [Resource] = []
        func scan(_ value: Any, at path: [String]) throws {
            if let list = value as? [Any] {
                for (index, item) in list.enumerated() { try scan(item, at: path + [String(index)]) }
                return
            }
            guard let node = value as? [String: Any] else { return }
            for key in node.keys.sorted() {
                if key == "resource" {
                    let role = (path + [key]).joined(separator: ".")
                    guard let link = node[key] as? [String: Any], let filename = link["filename"] as? String,
                          !filename.isEmpty, ![".", ".."].contains(filename),
                          filename == (filename as NSString).lastPathComponent,
                          !filename.contains("\\"), !filename.contains("\0"),
                          let identity = ProjectPhotoReference(filename: filename,
                            sha256: link["sha256"] as? String).fingerprint else { throw Failure.invalidResource(role) }
                    let embedded = path == ["photography"] && archive.originalPhoto != nil
                    if embedded { try archive.originalPhoto?.copy(verifying: identity) { _ in } }
                    resources.append(Resource(role: role, filename: filename, sourceSHA256: identity, embedded: embedded))
                } else if key != "bookmark", let child = node[key] {
                    try scan(child, at: path + [key])
                }
            }
        }
        try scan(scene, at: [])
        let checkpoint = scene["checkpoint"] as? [String: Any] ?? [:]
        let families = ["bodies", "membranes", "platforms", "importedMembranes", "importedDoublePresses",
                        "importedSurfaceForces", "parkedSurfaceForces", "importedSurfaceSculpts",
                        "importedSurfaceAnchors", "roundHeldPads"]
        let authored = [String: Int](uniqueKeysWithValues: families.compactMap { name in
            guard let rows = checkpoint[name] as? [Any], !rows.isEmpty else { return nil }
            return (name, rows.count)
        })
        return Self(version: version, paused: scene["isPaused"] as? Bool, resources: resources, authored: authored)
    }
}
