import Foundation

struct VRMPosePreset: Codable, Equatable, Sendable {
    enum Failure: LocalizedError {
        case changedSubject
        case invalidFile
        case unsupportedVersion(Int)
        case unsupportedChannels([String])

        var errorDescription: String? {
            switch self {
            case .changedSubject:
                "当前人物已更换，请重新选择要保存或应用姿势的人物。"
            case .invalidFile:
                "无法读取此BalloonBox姿势文件。请检查骨骼角度和表情强度。"
            case .unsupportedVersion(let version):
                "当前应用无法打开版本\(version)的姿势文件。"
            case .unsupportedChannels(let names):
                "当前人物缺少姿势中使用的骨骼或表情（\(names.joined(separator: "、"))）。"
            }
        }
    }

    private let version: Int
    let angles: [String: SIMD3<Float>]
    let expressions: [String: Float]
    let sourceSubjectID: UUID?
    let modelSHA256: String?

    init(edit: VRMAvatar.Edit, sourceSubjectID: UUID? = nil, modelSHA256: String? = nil) {
        version = 1
        self.sourceSubjectID = sourceSubjectID
        self.modelSHA256 = modelSHA256
        angles = edit.angles.filter { $0.value != .zero }
        expressions = edit.expressions.filter { $0.value != 0 }
    }

    func recordingSource(subjectID: UUID, modelSHA256: String) -> Self {
        Self(edit: VRMAvatar.Edit(angles: angles, expressions: expressions),
             sourceSubjectID: subjectID, modelSHA256: modelSHA256)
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
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    func edit(for avatar: VRMAvatar) throws -> VRMAvatar.Edit {
        try validate()
        let missingBones = Set(angles.keys).subtracting(avatar.bones)
        let missingExpressions = Set(expressions.keys).subtracting(avatar.expressions)
        let missing = missingBones.union(missingExpressions)
        guard missing.isEmpty else { throw Failure.unsupportedChannels(missing.sorted()) }
        return VRMAvatar.Edit(angles: angles, expressions: expressions)
    }

    private func validate() throws {
        guard version == 1 else { throw Failure.unsupportedVersion(version) }
        guard modelSHA256.map({ hash in
            hash.utf8.count == 64 && hash.lowercased().utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }) ?? true,
              angles.keys.allSatisfy({ !$0.isEmpty }), expressions.keys.allSatisfy({ !$0.isEmpty }),
              angles.values.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }),
              expressions.values.allSatisfy({ (0...1).contains($0) }) else { throw Failure.invalidFile }
    }
}
