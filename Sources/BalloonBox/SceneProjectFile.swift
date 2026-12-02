import Foundation

struct SceneProjectFile: Sendable {
    let document: SceneDocument
    let originalPhoto: ProjectAttachmentArchive.Photo?
    let isCompressed: Bool
    let preview: Data?

    static func read(from url: URL) throws -> Self {
        guard url.isFileURL else { throw SceneDocument.DocumentError.fileURLRequired }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let decoder = JSONDecoder()
        guard let archive = try ProjectAttachmentArchive.open(at: url) else {
            return Self(document: try decoder.decode(SceneDocument.self, from: Data(contentsOf: url)),
                        originalPhoto: nil, isCompressed: false, preview: nil)
        }
        let document = try decoder.decode(SceneDocument.self, from: archive.readScene())
        if archive.originalPhoto != nil && document.photography?.resource.sha256 == nil {
            throw SceneDocument.DocumentError.invalidContents
        }
        let preview = (try? archive.readPreview()).flatMap { data in
            ProjectPreviewSnapshot(encoded: data) == nil ? nil : data
        }
        return Self(document: document, originalPhoto: archive.originalPhoto, isCompressed: archive.isCompressed,
                    preview: preview)
    }

    static func load(from url: URL) async throws -> Self {
        try Task.checkCancellation()
        let reader = Task.detached(priority: .userInitiated) { try read(from: url) }
        return try await withTaskCancellationHandler {
            let result = await reader.result
            try Task.checkCancellation()
            return try result.get()
        } onCancel: { reader.cancel() }
    }

    static func write(_ document: SceneDocument, to url: URL, embedPhoto: Bool, compressed: Bool,
                      originalPhoto: ProjectAttachmentArchive.Photo? = nil, preview: Data? = nil,
                      destinationIdentity: ProjectAttachmentArchive.DestinationIdentity? = nil) async throws -> ProjectAttachmentArchive.Photo? {
        guard url.isFileURL else { throw SceneDocument.DocumentError.fileURLRequired }
        let worker = Task.detached(priority: .userInitiated) { () async throws -> ProjectAttachmentArchive.Photo? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let scene = try document.encodedJSON()
            if embedPhoto, let record = document.photography {
                guard let fingerprint = record.resource.sha256 else { throw SceneDocument.DocumentError.identityUnverified }
                if let originalPhoto {
                    try ProjectAttachmentArchive.write(scene: scene, photo: .embedded(originalPhoto, fingerprint: fingerprint),
                                                       preview: preview, compressed: compressed, to: url, destinationIdentity: destinationIdentity)
                } else {
                    let source = try record.resource.resolve()
                    let sourceScoped = source.startAccessingSecurityScopedResource()
                    defer { if sourceScoped { source.stopAccessingSecurityScopedResource() } }
                    if record.resource.requiresSecurityScope && !sourceScoped { throw SceneDocument.DocumentError.scopeUnavailable }
                    try ProjectAttachmentArchive.write(scene: scene, photo: .file(source, fingerprint: fingerprint),
                                                       preview: preview, compressed: compressed, to: url, destinationIdentity: destinationIdentity)
                }
                guard let savedOriginal = (try? ProjectAttachmentArchive.open(at: url))?.originalPhoto else {
                    throw PhotoCheckError("项目文件已写出，但无法重新读取内嵌背景原图。未保存的更改仍在工作区，请确认目标后重新保存。")
                }
                return savedOriginal
            }
            if originalPhoto != nil, let resource = document.photography?.resource {
                try await verifyExternalPhotoBeforeRemovingAttachment(resource)
            }
            try ProjectAttachmentArchive.write(scene: scene, photo: nil, preview: preview, compressed: compressed,
                                               to: url, destinationIdentity: destinationIdentity)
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
