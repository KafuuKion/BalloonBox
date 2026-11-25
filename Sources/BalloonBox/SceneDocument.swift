import Foundation

struct SceneDocument: Codable, Equatable, Sendable {
    private static let identifier = "balloonbox.scene"
    private static let currentVersion = 1

    struct Object: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            case balloon, sphere, box, usdProp, usdBalloon

            var isImported: Bool { self == .usdProp || self == .usdBalloon }
            var isBalloon: Bool { self == .balloon || self == .usdBalloon }
        }

        let id: UUID
        let kind: Kind
        let name: String
        let position: SIMD3<Float>
        let rotationDegrees: SIMD3<Float>
        let size: SIMD3<Float>
        let fixed: Bool
        let isPhotographySet: Bool
        let resource: Resource?

        fileprivate var isValid: Bool {
            position.allFinite && rotationDegrees.allFinite && size.allFinite &&
            size.x >= 0 && size.y >= 0 && size.z >= 0 && (size.x > 0 || size.y > 0 || size.z > 0) &&
            (kind.isImported ? resource?.isValid == true : resource == nil && size.x > 0 && size.y > 0 && size.z > 0) &&
            (kind.isBalloon || fixed) && (!isPhotographySet || kind == .usdProp)
        }
    }

    struct Camera: Codable, Equatable, Sendable {
        let focus: SIMD3<Float>
        let yaw: Float
        let tilt: Float
        let distance: Float

        init(_ camera: WorkspaceCamera) {
            focus = camera.focus
            yaw = camera.yaw
            tilt = camera.tilt
            distance = camera.distance
        }

        var value: WorkspaceCamera {
            WorkspaceCamera(focus: focus, yaw: yaw, tilt: tilt, distance: distance)
        }

        fileprivate var isValid: Bool {
            guard focus.allFinite, yaw.isFinite, tilt.isFinite, distance.isFinite, distance > 0 else { return false }
            let eye = value.eye
            return eye.allFinite && (eye.x != focus.x || eye.z != focus.z)
        }
    }

    struct Resource: Codable, Equatable, Sendable {
        let filename: String
        private let bookmark: Data
        let requiresSecurityScope: Bool
        let sha256: String?

        fileprivate var isValid: Bool {
            let validDigest = sha256.map { digest in
                digest.utf8.count == 64 && digest.utf8.allSatisfy {
                    (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0)
                }
            } ?? true
            return !filename.isEmpty && filename == (filename as NSString).lastPathComponent && !bookmark.isEmpty && validDigest
        }

        static func capture(_ url: URL, sha256: String? = nil) throws -> Self {
            guard url.isFileURL, url.pathExtension.lowercased() == "usdz" else { throw DocumentError.fileURLRequired }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let options: URL.BookmarkCreationOptions = scoped
                ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
                : [.minimalBookmark]
            return Self(filename: url.lastPathComponent, bookmark: try url.bookmarkData(options: options),
                        requiresSecurityScope: scoped, sha256: sha256)
        }

        /// An import must hold the scope for its read when the bookmark requires it.
        func resolve() throws -> URL {
            var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting, .withoutImplicitStartAccessing]
            if requiresSecurityScope { options.insert(.withSecurityScope) }
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &stale)
            guard url.isFileURL, url.pathExtension.lowercased() == "usdz" else { throw DocumentError.fileURLRequired }
            return url
        }
    }

    enum DocumentError: LocalizedError {
        case fileURLRequired
        case wrongFormat
        case unsupportedVersion(Int)
        case invalidContents
        case scopeUnavailable
        case identityMismatch
        case identityUnverified
        case identityUnavailable

        var errorDescription: String? {
            switch self {
            case .fileURLRequired: "请选择本地文件。"
            case .wrongFormat: "此文件不是BalloonBox场景。"
            case .unsupportedVersion(let version): "当前应用无法打开版本\(version)的场景。"
            case .invalidContents: "场景文件包含无效的对象或机位。"
            case .scopeUnavailable: "无法取得此资产的读取权限。"
            case .identityMismatch: "所选文件与原资源的内容指纹不同。请选择原资源或它的逐字节副本。"
            case .identityUnverified: "这个场景的原资源缺少内容指纹。请明确确认后重新关联。"
            case .identityUnavailable: "无法读取所选文件的内容以核对身份。"
            }
        }
    }

    let format: String
    let version: Int
    let objects: [Object]
    let selectedID: UUID?
    let isPaused: Bool
    let camera: Camera

    init(objects: [Object], selectedID: UUID?, isPaused: Bool, camera: Camera) {
        format = Self.identifier
        version = Self.currentVersion
        self.objects = objects
        self.selectedID = selectedID
        self.isPaused = isPaused
        self.camera = camera
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let identifier = try values.decodeIfPresent(String.self, forKey: .format),
              identifier == Self.identifier else { throw DocumentError.wrongFormat }
        format = identifier
        version = try values.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else { throw DocumentError.unsupportedVersion(version) }
        objects = try values.decode([Object].self, forKey: .objects)
        selectedID = try values.decodeIfPresent(UUID.self, forKey: .selectedID)
        isPaused = try values.decode(Bool.self, forKey: .isPaused)
        camera = try values.decode(Camera.self, forKey: .camera)
        try validate()
    }

    static func read(from url: URL) throws -> Self {
        guard url.isFileURL else { throw DocumentError.fileURLRequired }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func write(to url: URL) throws {
        guard url.isFileURL else { throw DocumentError.fileURLRequired }
        try validate()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    func validate() throws {
        var ids: Set<UUID> = []
        guard camera.isValid, objects.allSatisfy({ $0.isValid && ids.insert($0.id).inserted }),
              selectedID.map({ ids.contains($0) }) ?? true else { throw DocumentError.invalidContents }
    }
}

private extension SIMD3 where Scalar == Float {
    var allFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}
