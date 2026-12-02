import Foundation
import Glibc

/// Only the filename and identity are portable; never resolve an Apple bookmark here.
public struct ProjectPhotoReference: Codable, Sendable {
    public let filename: String
    public let sha256: String?

    var fingerprint: String? {
        guard let sha256, sha256.utf8.count == 64, sha256.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        return sha256.lowercased()
    }

    private struct Scene: Decodable {
        struct Photography: Decodable { let resource: ProjectPhotoReference }
        let photography: Photography?
    }

    static func nativeScene(_ json: Data) -> Self? {
        try? JSONDecoder().decode(Scene.self, from: json).photography?.resource
    }
}

/// Explicitly portable subset of SceneDocument.Photography, not the native scene or its bookmarks.
public struct NativeBackgroundTransfer: Encodable, Sendable {
    let filename: String
    let sourceSHA256: String
    let camera: Camera?

    struct Camera: Codable, Sendable {
        let focus: [Double]
        let yaw: Double
        let tilt: Double
        let distance: Double
        let equivalentFocalLengthMM: Double?

        var usable: Bool {
            focus.count == 3 && focus.allSatisfy(\.isFinite) && yaw.isFinite && tilt.isFinite &&
                distance.isFinite && distance > 0 &&
                (equivalentFocalLengthMM.map { $0.isFinite && $0 > 0 } ?? true)
        }
    }

    fileprivate struct Scene: Decodable {
        struct Photography: Decodable {
            let resource: ProjectPhotoReference
            let camera: Camera?
            private enum CodingKeys: CodingKey { case resource, camera }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                resource = try fields.decode(ProjectPhotoReference.self, forKey: .resource)
                camera = try? fields.decode(Camera.self, forKey: .camera)
            }
        }

        let format: String
        let photography: Photography?
    }
}

extension LinuxProjectInspection {
    private enum OriginalError: LocalizedError {
        case absent, unknownIdentity, changed

        var errorDescription: String? {
            switch self {
            case .absent: "项目没有内嵌原片；不会读取外部引用。"
            case .unknownIdentity: "项目没有可核对的原片指纹，未写出副本。"
            case .changed: "原片与项目记录或已打开的项目不一致，未写出副本。"
            }
        }
    }

    /// Recover original bytes, not an image decoded from a preview or forwarded from an external path.
    public static func saveEmbeddedOriginal(from project: URL, to destination: URL, observed: String? = nil) throws {
        let ext = project.pathExtension.lowercased()
        if ext == "bbstage" || ext == "bbstagegz" {
            let document = try StaticStageDocument.decodeScene(StaticStageDocument.sceneData(at: project))
            guard let record = document.background, let original = record.embeddedPhoto else {
                throw OriginalError.absent
            }
            let identity = try confirmedIdentity(ProjectPhotoReference(filename: "", sha256: record.sourceSHA256), observed)
            let digest = LinuxSHA256()
            digest.update(data: original)
            guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == identity else {
                throw OriginalError.changed
            }
            try writeVerifiedFile(destination) { try $0.write(contentsOf: original) }
            return
        }
        guard let archive = try ProjectAttachmentArchive.open(at: project),
              let embedded = archive.originalPhoto else { throw OriginalError.absent }
        let identity = try confirmedIdentity(ProjectPhotoReference.nativeScene(archive.readScene()), observed)
        try writeVerifiedFile(destination) { output in
            try embedded.copy(verifying: identity) { try output.write(contentsOf: $0) }
        }
    }

    /// Move a verified embedded original to a private staging path for an explicit UI import.
    /// Read the file and its matching camera from the same archive; no external fallback.
    public static func transferNativeBackground(from project: URL, to stagedOriginal: URL) throws -> NativeBackgroundTransfer {
        guard let archive = try ProjectAttachmentArchive.open(at: project),
              let embedded = archive.originalPhoto else { throw OriginalError.absent }
        let scene = try JSONDecoder().decode(NativeBackgroundTransfer.Scene.self, from: archive.readScene())
        guard scene.format == "balloonbox.scene", let photo = scene.photography else {
            throw ProjectAttachmentArchive.ArchiveError.invalidArchive
        }
        let name = photo.resource.filename
        guard !name.isEmpty, ![".", ".."].contains(name), name == (name as NSString).lastPathComponent,
              !name.contains("\0") else { throw ProjectAttachmentArchive.ArchiveError.invalidArchive }
        let identity = try confirmedIdentity(photo.resource, nil)
        try writeVerifiedFile(stagedOriginal) { output in
            try embedded.copy(verifying: identity) { try output.write(contentsOf: $0) }
        }
        let camera = photo.camera.flatMap { $0.usable ? $0 : nil }
        return NativeBackgroundTransfer(filename: name, sourceSHA256: identity, camera: camera)
    }

    private static func confirmedIdentity(_ record: ProjectPhotoReference?, _ observed: String?) throws -> String {
        guard let identity = record?.fingerprint else { throw OriginalError.unknownIdentity }
        if let observed, identity != observed.lowercased() {
            throw OriginalError.changed
        }
        return identity
    }

    private static func writeVerifiedFile(_ destination: URL, _ write: (FileHandle) throws -> Void) throws {
        let manager = FileManager.default
        let folder = destination.deletingLastPathComponent()
            .appendingPathComponent(".bb-original-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let staged = folder.appendingPathComponent("original")
        guard manager.createFile(atPath: staged.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: staged)
        defer { try? output.close() }
        try write(output)
        try output.close()
        // Publish only after verification, and never replace a late-arriving destination.
        guard link(staged.path, destination.path) == 0 else {
            if errno == EEXIST { throw CocoaError(.fileWriteFileExists) }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
