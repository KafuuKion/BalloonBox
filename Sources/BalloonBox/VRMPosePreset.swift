import Foundation

struct VRMPosePreset: Codable, Equatable, Sendable {
    enum Failure: LocalizedError {
        case changedSubject
        case invalidFile
        case unsupportedVersion(Int)
        case unsupportedChannels([String])
        case playbackRequiresValidation

        var errorDescription: String? {
            switch self {
            case .changedSubject:
                "当前人物已更换，请重新选择要保存或应用姿势的人物。"
            case .invalidFile:
                "无法读取此BalloonBox姿势文件。请检查骨骼角度和表情强度。"
            case .unsupportedVersion(let version):
                "当前应用无法打开版本\(version)的姿势文件。"
            case .playbackRequiresValidation:
                "此姿势含有发束或锚点。请在能够核对人物原件和附件的入口应用。"
            case .unsupportedChannels(let names):
                "当前人物缺少姿势中使用的骨骼或表情（\(names.joined(separator: "、"))）。"
            }
        }
    }

    private enum Scope: String, Codable, Sendable { case anchorsOnly }

    private let scope: Scope?
    var isAnchorOnly: Bool { scope == .anchorsOnly }
    private let version: Int
    let angles: [String: SIMD3<Float>]
    let expressions: [String: Float]
    let playback: VRMPosePlaybackSnapshot?
    private let modelSHA256: String?
    var sourceModelFingerprint: String? { playback?.modelSHA256 ?? modelSHA256 }

    init(edit: VRMAvatar.Edit, playback: VRMPosePlaybackSnapshot? = nil, modelSHA256: String? = nil) {
        scope = nil
        version = playback == nil ? 1 : 2
        self.playback = playback
        self.modelSHA256 = playback == nil ? modelSHA256 : nil
        angles = edit.angles.filter { $0.value != .zero }
        expressions = edit.expressions.filter { $0.value != 0 }
    }

    init(anchors: [VRMPosePlaybackSnapshot.Anchor], modelSHA256: String) throws {
        version = 3
        scope = .anchorsOnly
        playback = try VRMPosePlaybackSnapshot(modelSHA256: modelSHA256, anchors: anchors)
        self.modelSHA256 = nil
        angles = [:]
        expressions = [:]
    }

    func recordingSource(modelFingerprint: String) -> Self {
        guard playback == nil else { return self }
        return Self(edit: VRMAvatar.Edit(angles: angles, expressions: expressions), modelSHA256: modelFingerprint)
    }

    static func read(from url: URL) throws -> Self {
        guard url.isFileURL else { throw Failure.invalidFile }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let preset: Self
        do {
            preset = try JSONDecoder().decode(Self.self, from: data)
        } catch is DecodingError {
            throw Failure.invalidFile
        }
        try preset.validate()
        return preset
    }

    func write(to url: URL) throws {
        guard url.isFileURL else { throw Failure.invalidFile }
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = playback == nil ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    func edit(for avatar: VRMAvatar) throws -> VRMAvatar.Edit {
        guard playback == nil else { throw Failure.playbackRequiresValidation }
        return try manualEdit(for: avatar)
    }

    /// Use for a validated playback transaction or an explicit choice to apply only bones and expressions.
    func manualEdit(for avatar: VRMAvatar) throws -> VRMAvatar.Edit {
        guard !isAnchorOnly else { throw Failure.playbackRequiresValidation }
        try checkChannels(for: avatar)
        return VRMAvatar.Edit(angles: angles, expressions: expressions)
    }

    func checkChannels(for avatar: VRMAvatar) throws {
        try validate()
        let missingBones = Set(angles.keys).subtracting(avatar.bones)
        let missingExpressions = Set(expressions.keys).subtracting(avatar.expressions)
        let missing = missingBones.union(missingExpressions)
        guard missing.isEmpty else { throw Failure.unsupportedChannels(missing.sorted()) }
    }

    private func validate() throws {
        switch version {
        case 1, 2:
            guard scope == nil, (version == 2) == (playback != nil) else { throw Failure.invalidFile }
        case 3:
            guard isAnchorOnly, let playback, playback.spring == nil, !playback.anchors.isEmpty,
                  modelSHA256 == nil, angles.isEmpty, expressions.isEmpty else { throw Failure.invalidFile }
        default:
            throw Failure.unsupportedVersion(version)
        }
        try playback?.validate()
        guard modelSHA256.map({ hash in
            hash.utf8.count == 64 && hash.lowercased().utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
                (playback.map { $0.modelSHA256.lowercased() == hash.lowercased() } ?? true)
        }) ?? true,
              angles.keys.allSatisfy({ !$0.isEmpty }), expressions.keys.allSatisfy({ !$0.isEmpty }),
              angles.values.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }),
              expressions.values.allSatisfy({ (0...1).contains($0) }) else { throw Failure.invalidFile }
    }
}
