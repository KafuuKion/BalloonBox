import Foundation

struct SceneProjectFile: Sendable {
    let document: SceneDocument
    let originalPhoto: ProjectAttachmentArchive.Photo?
    let isCompressed: Bool

    static func read(from url: URL) throws -> Self {
        guard url.isFileURL else { throw SceneDocument.DocumentError.fileURLRequired }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let decoder = JSONDecoder()
        guard let archive = try ProjectAttachmentArchive.open(at: url) else {
            return Self(document: try decoder.decode(SceneDocument.self, from: Data(contentsOf: url)),
                        originalPhoto: nil, isCompressed: false)
        }
        let document = try decoder.decode(SceneDocument.self, from: archive.readScene())
        if archive.originalPhoto != nil && document.photography?.resource.sha256 == nil {
            throw SceneDocument.DocumentError.invalidContents
        }
        return Self(document: document, originalPhoto: archive.originalPhoto, isCompressed: archive.isCompressed)
    }

    static func load(from url: URL) async throws -> Self {
        let reader = Task.detached(priority: .userInitiated) { try read(from: url) }
        return try await withTaskCancellationHandler {
            let project = try await reader.value
            try Task.checkCancellation()
            return project
        } onCancel: { reader.cancel() }
    }

    static func write(_ document: SceneDocument, to url: URL, embedPhoto: Bool, compressed: Bool,
                      originalPhoto: ProjectAttachmentArchive.Photo? = nil, preview: Data? = nil) async throws -> ProjectAttachmentArchive.Photo? {
        guard url.isFileURL else { throw SceneDocument.DocumentError.fileURLRequired }
        let worker = Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let scene = try document.encodedJSON()
            if embedPhoto, let record = document.photography {
                guard let fingerprint = record.resource.sha256 else { throw SceneDocument.DocumentError.identityUnverified }
                if let originalPhoto {
                    try ProjectAttachmentArchive.write(scene: scene, photo: .embedded(originalPhoto, fingerprint: fingerprint),
                                                       preview: preview, compressed: compressed, to: url)
                } else {
                    let source = try record.resource.resolve()
                    let sourceScoped = source.startAccessingSecurityScopedResource()
                    defer { if sourceScoped { source.stopAccessingSecurityScopedResource() } }
                    if record.resource.requiresSecurityScope && !sourceScoped { throw SceneDocument.DocumentError.scopeUnavailable }
                    try ProjectAttachmentArchive.write(scene: scene, photo: .file(source, fingerprint: fingerprint),
                                                       preview: preview, compressed: compressed, to: url)
                }
                return (try? ProjectAttachmentArchive.open(at: url))?.originalPhoto
            }
            if originalPhoto != nil, let resource = document.photography?.resource {
                try await verifyExternalPhotoBeforeRemovingAttachment(resource)
            }
            try ProjectAttachmentArchive.write(scene: scene, photo: nil, preview: preview, compressed: compressed, to: url)
            return nil
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private static func verifyExternalPhotoBeforeRemovingAttachment(_ resource: SceneDocument.Resource) async throws {
        do {
            let source = try resource.resolve()
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            guard !resource.requiresSecurityScope || scoped else { throw SceneDocument.DocumentError.scopeUnavailable }
            let digest = try await SceneDocument.Resource.fingerprint(of: source)
            guard digest == resource.sha256?.lowercased() else { throw SceneDocument.DocumentError.identityMismatch }
        } catch {
            try Task.checkCancellation()
            throw PhotoCheckError("外部背景原图不可用或内容已改变。请保留「内嵌背景原图」，或恢复外部原图后再保存。")
        }
    }
}
