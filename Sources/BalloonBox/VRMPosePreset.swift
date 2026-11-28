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

    private let version: Int
    let angles: [String: SIMD3<Float>]
    let expressions: [String: Float]
    let playback: VRMPosePlaybackSnapshot?
    var sourceModelFingerprint: String? { playback?.modelSHA256 }

    init(edit: VRMAvatar.Edit, playback: VRMPosePlaybackSnapshot? = nil) {
        version = playback == nil ? 1 : 2
        self.playback = playback
        angles = edit.angles.filter { $0.value != .zero }
        expressions = edit.expressions.filter { $0.value != 0 }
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
        try validate()
        let missingBones = Set(angles.keys).subtracting(avatar.bones)
        let missingExpressions = Set(expressions.keys).subtracting(avatar.expressions)
        let missing = missingBones.union(missingExpressions)
        guard missing.isEmpty else { throw Failure.unsupportedChannels(missing.sorted()) }
        return VRMAvatar.Edit(angles: angles, expressions: expressions)
    }

    private func validate() throws {
        guard version == 1 || version == 2 else { throw Failure.unsupportedVersion(version) }
        guard (version == 2) == (playback != nil) else { throw Failure.invalidFile }
        try playback?.validate()
        guard angles.keys.allSatisfy({ !$0.isEmpty }), expressions.keys.allSatisfy({ !$0.isEmpty }),
              angles.values.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }),
              expressions.values.allSatisfy({ (0...1).contains($0) }) else { throw Failure.invalidFile }
    }
}
