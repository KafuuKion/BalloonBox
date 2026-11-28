import CryptoKit
import Foundation
import simd

/// Optional state for the exact VRM original. The portable bone and expression edits live in VRMPosePreset.
struct VRMPosePlaybackSnapshot: Codable, Equatable, Sendable {
    enum Failure: LocalizedError {
        case invalidAttachment
        case differentModel
        case differentAuthoredPose
        case incompatibleSpringRig
        case unverifiedSpringPlacement
        case unavailableAnchor
        case unsupportedSpringSurface
        case duplicateSpringAnchor

        var errorDescription: String? {
            switch self {
            case .invalidAttachment: "姿势中的发束或锚点数据无效。"
            case .differentModel: "发束和锚点需要与保存时内容相同的VRM原件。"
            case .differentAuthoredPose: "当前骨架的基础姿势与存档不同。请核对动作时点、手调骨骼和视线。"
            case .incompatibleSpringRig: "存档发束无法对应当前人物的弹簧骨链。"
            case .unverifiedSpringPlacement: "无法在当前摆位保持存档的发束形状。"
            case .unavailableAnchor: "存档中的锚点无法定位到当前人物表面。"
            case .unsupportedSpringSurface: "请选择由同一束弹簧骨控制的表面。"
            case .duplicateSpringAnchor: "同一根弹簧骨只能启用一个锚点。"
            }
        }
    }

    struct Anchor: Codable, Equatable, Sendable {
        struct SurfacePoint: Codable, Equatable, Sendable {
            /// Source node and primitive indices distinguish instances of a mesh.
            let node: Int
            let primitive: Int
            /// Triangle ordinal in the source primitive's decoded triangle list.
            let triangle: Int
            let barycentric: SIMD3<Double>

            var isValid: Bool {
                node >= 0 && primitive >= 0 && triangle >= 0 &&
                    barycentric.indices.allSatisfy { (0...1).contains(barycentric[$0]) } &&
                    abs(simd_reduce_add(barycentric) - 1) <= 8 * Double.ulpOfOne
            }
        }

        let id: UUID
        let attachment: SurfacePoint
        /// Metres in the avatar's centered model coordinates, before workspace placement.
        let targetInModel: SIMD3<Float>
        let isEnabled: Bool

        var isValid: Bool {
            attachment.isValid && targetInModel.indices.allSatisfy { targetInModel[$0].isFinite }
        }
    }

    struct Spring: Codable, Equatable, Sendable {
        /// Increment if the solver changes the meaning or order of checkpoint chains.
        private static let currentLayoutVersion = 1
        private let layoutVersion: Int
        private let modelPoseSHA256: String
        private let worldPoseSHA256: String
        let checkpoint: VRMSpringBone.Checkpoint

        init(checkpoint: VRMSpringBone.Checkpoint, authoredModelPose: [simd_float4x4?],
             authoredWorldPose: [simd_float4x4?]) throws {
            layoutVersion = Self.currentLayoutVersion
            guard authoredModelPose.count == authoredWorldPose.count else { throw Failure.invalidAttachment }
            modelPoseSHA256 = try Self.fingerprint(authoredModelPose)
            worldPoseSHA256 = try Self.fingerprint(authoredWorldPose)
            self.checkpoint = checkpoint
            guard isValid else { throw Failure.invalidAttachment }
        }

        fileprivate var isValid: Bool {
            layoutVersion == Self.currentLayoutVersion && isDigest(modelPoseSHA256) && isDigest(worldPoseSHA256) && checkpoint.isValid &&
                checkpoint.presentedOrientations.map { orientations in
                    !orientations.isEmpty && orientations.allSatisfy {
                        abs(simd_length_squared($0) - 1) <= 32 * Float.ulpOfOne
                    }
                } == true
        }

        fileprivate func prepare(rig: VRMSpringBone.Rig, modelPose: [simd_float4x4?],
                                 worldPose: [simd_float4x4?], pins: [Int: VRMSpringBone.Simulation.SurfacePin]) throws -> VRMSpringBone.Simulation {
            guard try Self.fingerprint(modelPose) == modelPoseSHA256 else { throw Failure.differentAuthoredPose }
            let needsRebase = try Self.fingerprint(worldPose) != worldPoseSHA256
            let initial = needsRebase ? VRMSpringBone.Checkpoint(
                stepCount: checkpoint.stepCount, remainder: checkpoint.remainder, rebaseOnResume: true,
                chains: checkpoint.chains, presentedOrientations: checkpoint.presentedOrientations
            ) : checkpoint
            // The ordered chains, tails per chain and presented segment count are checked by the solver.
            var simulation: VRMSpringBone.Simulation
            do {
                simulation = try .init(rig: rig, checkpoint: initial)
                try simulation.setSurfacePins(pins, rebase: false)
                _ = try simulation.displayedPose(worldPose)
            } catch {
                throw Failure.incompatibleSpringRig
            }
            if needsRebase {
                var preview = simulation
                do {
                    _ = try preview.update(pose: worldPose, elapsed: 0, isPaused: true)
                } catch {
                    throw Failure.unverifiedSpringPlacement
                }
                guard let captured = checkpoint.presentedOrientations,
                      let rebased = preview.checkpoint.presentedOrientations,
                      captured.count == rebased.count,
                      zip(captured, rebased).allSatisfy({ a, b in
                          // Quaternions q and -q represent the same orientation.
                          min(simd_length(a - b), simd_length(a + b)) <= 0.0001
                      }) else { throw Failure.unverifiedSpringPlacement }
            }
            return simulation
        }

        private static func fingerprint(_ matrices: [simd_float4x4?]) throws -> String {
            var bytes = Data()
            for matrix in matrices {
                guard let matrix else {
                    bytes.append(0)
                    continue
                }
                bytes.append(1)
                for column in [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3] {
                    for lane in column.indices {
                        let value = column[lane]
                        guard value.isFinite else { throw Failure.invalidAttachment }
                        var word = (value == 0 ? UInt32(0) : value.bitPattern).littleEndian
                        withUnsafeBytes(of: &word) { bytes.append(contentsOf: $0) }
                    }
                }
            }
            return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }
    }

    let modelSHA256: String
    let spring: Spring?
    let anchors: [Anchor]

    init(modelSHA256: String, spring: Spring? = nil, anchors: [Anchor] = []) throws {
        self.modelSHA256 = modelSHA256.lowercased()
        self.spring = spring
        self.anchors = anchors
        try validate()
    }

    func validate() throws {
        guard Self.isDigest(modelSHA256), spring != nil || !anchors.isEmpty,
              spring?.isValid != false, anchors.allSatisfy(\.isValid),
              Set(anchors.map(\.id)).count == anchors.count else { throw Failure.invalidAttachment }
    }

    /// Prepare before changing the subject. Call with the candidate's authored matrices after applying manual edits.
    /// The caller installs the result paused for this subject and displays it with Simulation.displayedPose.
    func prepareSpring(modelSHA256: String?, rig: VRMSpringBone.Rig?,
                       authoredModelPose: [simd_float4x4?], authoredWorldPose: [simd_float4x4?],
                       pins: [Int: VRMSpringBone.Simulation.SurfacePin] = [:]) throws -> VRMSpringBone.Simulation? {
        try verifyModel(modelSHA256)
        guard let spring else { return nil }
        guard let rig else { throw Failure.incompatibleSpringRig }
        return try spring.prepare(rig: rig, modelPose: authoredModelPose, worldPose: authoredWorldPose, pins: pins)
    }

    /// The caller resolves the original triangle against the active model, including disabled anchors.
    func resolvedAnchors(modelSHA256: String?, containsSurfacePoint: (Anchor.SurfacePoint) -> Bool) throws -> [Anchor] {
        try verifyModel(modelSHA256)
        guard anchors.allSatisfy({ containsSurfacePoint($0.attachment) }) else { throw Failure.unavailableAnchor }
        return anchors
    }

    private func verifyModel(_ matchedSHA256: String?) throws {
        try validate()
        guard matchedSHA256?.lowercased() == modelSHA256 else { throw Failure.differentModel }
    }

    private static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
