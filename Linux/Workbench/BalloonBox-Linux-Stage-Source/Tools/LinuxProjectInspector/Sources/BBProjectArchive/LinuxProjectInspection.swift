import Foundation

/// Read-only display data for the cloud desktop shell. Does not load or modify scene assets.
public struct LinuxProjectInspection: Encodable, Sendable {
    public let format: String
    public let sceneBytes: Int
    public let embeddedOriginal: Bool
    public let preview: Preview?
    public let photo: ProjectPhotoReference?
    public let savedPhysics: NativeSavedPhysics?

    public struct Preview: Encodable, Sendable {
        public let width: UInt32
        public let height: UInt32
        public let source: UInt8
        public let png: Data
        enum CodingKeys: String, CodingKey { case width, height, source }
    }

    public static func open(_ url: URL) throws -> Self {
        let suffix = url.pathExtension.lowercased()
        if suffix == "bbstage" || suffix == "bbstagegz" {
            let scene = try StaticStageDocument.sceneData(at: url)
            let document = try StaticStageDocument.decodeScene(scene)
            return Self(format: suffix, sceneBytes: scene.count,
                        embeddedOriginal: document.background?.embeddedPhoto != nil,
                        preview: document.viewportPreviewPNG.flatMap { decodePNG($0, source: 5) },
                        photo: document.background.map {
                            ProjectPhotoReference(filename: ($0.asset as NSString).lastPathComponent, sha256: $0.sourceSHA256)
                        }, savedPhysics: nil)
        }
        if let archive = try ProjectAttachmentArchive.open(at: url) {
            let scene = try archive.readScene()
            let original = try JSONSerialization.jsonObject(with: scene) as? [String: Any]
            let preview = try archive.readPreview().map { data in
                guard let decoded = decodePreview(data) else {
                    throw ProjectAttachmentArchive.ArchiveError.invalidArchive
                }
                return decoded
            }
            return Self(format: archive.isCompressed ? "bbprojgz" : "bbproj",
                        sceneBytes: scene.count, embeddedOriginal: archive.originalPhoto != nil, preview: preview,
                        photo: ProjectPhotoReference.nativeScene(scene), savedPhysics: NativeSavedPhysics(scene: original))
        }
        let scene = try Data(contentsOf: url)
        guard let original = try JSONSerialization.jsonObject(with: scene) as? [String: Any] else {
            throw ProjectAttachmentArchive.ArchiveError.invalidArchive
        }
        return Self(format: "legacy-json", sceneBytes: scene.count, embeddedOriginal: false, preview: nil,
                    photo: ProjectPhotoReference.nativeScene(scene), savedPhysics: NativeSavedPhysics(scene: original))
    }

    private static func decodePreview(_ data: Data) -> Preview? {
        // Production preview envelope: version + source, followed by original PNG.
        guard data.count > 2, data[0] == 1, (1...4).contains(data[1]) else { return nil }
        return decodePNG(Data(data.dropFirst(2)), source: data[1])
    }

    private static func decodePNG(_ data: Data, source: UInt8) -> Preview? {
        let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        guard data.count >= 33, data.prefix(8).elementsEqual(signature),
              data[12..<16].elementsEqual("IHDR".utf8) else { return nil }
        func dimension(at start: Int) -> UInt32 {
            data[start..<(start + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        let width = dimension(at: 16), height = dimension(at: 20)
        guard width != 0, height != 0 else { return nil }
        return Preview(width: width, height: height, source: source, png: data)
    }
}
