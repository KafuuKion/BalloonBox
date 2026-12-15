import Darwin
import Foundation
import Observation

struct WorkspaceRecoveryRecord: Codable, Sendable {
    var version = 1
    let target: SceneDocumentPanels.ProjectLocation?
    let embedPhoto: Bool
    let compressed: Bool
    let hasUnsavedChanges: Bool
    let document: SceneDocument?
    var photoDigest: String?

    func matches(_ earlier: Self) -> Bool {
        guard target == earlier.target, embedPhoto == earlier.embedPhoto, compressed == earlier.compressed,
              hasUnsavedChanges == earlier.hasUnsavedChanges else { return false }
        switch (document, earlier.document) {
        case let (current?, saved?): return current.hasSameSavedContents(as: saved)
        case (nil, nil): return true
        default: return false
        }
    }
}

/// One writer owns this workspace's recovery files. The atomic record is published only once its
/// attachments exist. An original photo is copied at most once per content fingerprint.
actor WorkspaceRecoveryStore {
    struct Restored: Sendable {
        let record: WorkspaceRecoveryRecord
        let original: ProjectAttachmentArchive.Photo?
        let attachmentProblem: String?
    }

    nonisolated let directory: URL
    nonisolated var checkpointURL: URL { directory.appending(path: "Current.json") }
    private var lastKnownVersion = ProjectAttachmentArchive.DestinationIdentity.absent

    private var photosDirectory: URL { directory.appending(path: "Photos", directoryHint: .isDirectory) }

    init(directory: URL = WorkspaceRecoveryStore.defaultDirectory()) {
        self.directory = directory
    }

    static func defaultDirectory() -> URL {
        if let path = ProcessInfo.processInfo.environment["BBOX_WORKSPACE_RECOVERY_DIRECTORY"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return URL.applicationSupportDirectory.appending(path: "BalloonBox/Workspace Recovery", directoryHint: .isDirectory)
    }

    func read() throws -> Restored? {
        try withDirectoryLock {
            lastKnownVersion = try ProjectAttachmentArchive.DestinationIdentity(at: checkpointURL)
            guard lastKnownVersion != .absent else {
                pruneAttachments(keeping: nil)
                return nil
            }
            let record = try JSONDecoder().decode(WorkspaceRecoveryRecord.self, from: Data(contentsOf: checkpointURL))
            guard record.version == 1 else { throw PhotoCheckError("自动暂存文件的版本无法读取。") }
            try record.document?.validate()
            guard let digest = record.photoDigest else {
                pruneAttachments(keeping: nil)
                return Restored(record: record, original: nil, attachmentProblem: nil)
            }
            guard let expected = record.document?.photography?.resource.sha256, digest == expected.lowercased(),
                  validDigest(digest) else { throw SceneDocument.DocumentError.invalidContents }
            pruneAttachments(keeping: digest)
            do {
                return Restored(record: record, original: try attachment(digest), attachmentProblem: nil)
            } catch {
                return Restored(record: record, original: nil, attachmentProblem: error.localizedDescription)
            }
        }
    }

    func write(_ record: WorkspaceRecoveryRecord, original: ProjectAttachmentArchive.Photo?,
               capturePhoto: Bool) throws -> (record: WorkspaceRecoveryRecord, photoProblem: String?) {
        try withDirectoryLock {
            guard try ProjectAttachmentArchive.DestinationIdentity(at: checkpointURL) == lastKnownVersion else {
                throw PhotoCheckError("另一个BalloonBox窗口已更新自动暂存。请手动保存此窗口的项目。")
            }
            try record.document?.validate()
            var saved = record
            var photoProblem: String?
            if let resource = record.document?.photography?.resource,
               let digest = resource.sha256?.lowercased(), validDigest(digest) {
                if (try? attachment(digest)) != nil {
                    saved.photoDigest = digest
                } else if original != nil || capturePhoto {
                    do {
                        try writeAttachment(for: resource, digest: digest, original: original)
                        saved.photoDigest = digest
                    } catch {
                        if original != nil { throw error }
                        // Keep scene edits and the photo reference even if the external file has moved.
                        photoProblem = "自动暂存已保存场景。无法备份背景原图「\(resource.filename)」，重开时将从原位置读取。"
                    }
                }
            }
            let data = try JSONEncoder().encode(saved)
            try data.write(to: checkpointURL, options: .atomic)
            lastKnownVersion = try ProjectAttachmentArchive.DestinationIdentity(at: checkpointURL)
            pruneAttachments(keeping: saved.photoDigest)
            return (saved, photoProblem)
        }
    }

    private func withDirectoryLock<T>(_ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let descriptor = Darwin.open(directory.appending(path: ".workspace.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return try operation()
    }

    private func pruneAttachments(keeping digest: String?) {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: photosDirectory, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for file in files {
            let name = file.lastPathComponent
            guard name.hasPrefix("Photo-"), name.hasSuffix(".bbproj"),
                  validDigest(String(name.dropFirst(6).dropLast(7))),
                  name != digest.map({ "Photo-\($0).bbproj" }),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            try? manager.removeItem(at: file)
        }
    }

    private func validDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func attachmentURL(_ digest: String) -> URL {
        photosDirectory.appending(path: "Photo-\(digest).bbproj")
    }

    private func attachment(_ digest: String) throws -> ProjectAttachmentArchive.Photo {
        guard let original = try ProjectAttachmentArchive.open(at: attachmentURL(digest))?.originalPhoto else {
            throw PhotoCheckError("自动暂存的背景原图无法读取。")
        }
        return original
    }

    private func writeAttachment(for resource: SceneDocument.Resource, digest: String,
                                 original: ProjectAttachmentArchive.Photo?) throws {
        try FileManager.default.createDirectory(at: photosDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        func write(_ photo: ProjectAttachmentArchive.PhotoInput) throws {
            try ProjectAttachmentArchive.write(scene: Data("{}".utf8), photo: photo, preview: nil,
                                               compressed: false, to: attachmentURL(digest))
        }
        if let original {
            do {
                try write(.embedded(original, fingerprint: digest))
                return
            } catch let error as ProjectAttachmentArchive.ArchiveError where error == .invalidArchive || error == .originalChanged {
                // A verified external original can replace an unreadable attachment.
            }
        }
        let url = try resource.resolve()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard !resource.requiresSecurityScope || scoped else { throw SceneDocument.DocumentError.scopeUnavailable }
        try write(.file(url, fingerprint: digest))
    }
}

@MainActor @Observable
final class WorkspaceRecovery {
    struct Snapshot {
        let record: WorkspaceRecoveryRecord
        let original: ProjectAttachmentArchive.Photo?
        let capturePhoto: Bool
    }

    let store = WorkspaceRecoveryStore()
    private(set) var isStarting = true
    private(set) var restoredProject = false
    private(set) var message: String?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var writing: Task<Void, Error>?
    @ObservationIgnored private var previous: WorkspaceRecoveryRecord?
    @ObservationIgnored var hasWorkspaceEdits = false
    @ObservationIgnored var needsCheckpoint = false

    func beginStartup() -> Bool {
        guard !started else { return false }
        started = true
        return true
    }

    func finishStartup(previous: WorkspaceRecoveryRecord? = nil, warning: String? = nil, restoredProject: Bool = false) {
        self.previous = previous
        self.restoredProject = restoredProject
        message = warning
        isStarting = false
    }

    func schedule(_ action: @escaping @MainActor () async -> Void) {
        guard needsCheckpoint, scheduled == nil else { return }
        scheduled = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(900)) }
            catch { return }
            scheduled = nil
            await action()
        }
    }

    func cancelScheduled() {
        scheduled?.cancel()
        scheduled = nil
    }

    func flush(discarding: Bool = false, _ capture: @MainActor () throws -> Snapshot?) async throws {
        // Re-evaluate the workspace only after the preceding write. This also orders a hide, save,
        // project replacement, or quit that happens while a background write is still running.
        while let writing { _ = await writing.result }
        try Task.checkCancellation()
        guard let snapshot = try capture() else { return }
        if !discarding, !hasWorkspaceEdits, snapshot.record.document == nil, snapshot.record.target == nil { return }
        if let previous, snapshot.record.matches(previous),
           previous.photoDigest != nil || snapshot.original == nil && !snapshot.capturePhoto { return }
        let writing = Task { @MainActor in
            defer { self.writing = nil }
            let result = try await store.write(snapshot.record, original: snapshot.original,
                                               capturePhoto: snapshot.capturePhoto)
            previous = result.record
            message = result.photoProblem
        }
        self.writing = writing
        try await writing.value
    }

    func reportWriteFailure(_ error: Error) {
        message = "无法自动暂存项目。上一次成功的暂存仍保留。\n\(error.localizedDescription)"
    }
}
