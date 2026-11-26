import CryptoKit
import Foundation
import simd

struct VRMAnimation: Sendable {
    enum Failure: LocalizedError {
        case invalidFile
        case unsupportedVersion(String)
        case invalidHierarchy
        case invalidTrack
        case unsupportedInterpolation(String)
        case noBoneRotations

        var errorDescription: String? {
            switch self {
            case .invalidFile: "无法读取此VRM动作文件。"
            case .unsupportedVersion(let version): "当前摄影暂不支持VRM动作版本\(version)。"
            case .invalidHierarchy: "VRM动作的骨骼层级或静止方向无效。"
            case .invalidTrack: "VRM动作的骨骼旋转关键帧无效。"
            case .unsupportedInterpolation(let mode): "当前摄影暂不支持VRM动作的\(mode)插值。"
            case .noBoneRotations: "此VRM动作没有可用于摄影的骨骼旋转。"
            }
        }
    }

    private struct Description: Decodable {
        struct Extensions: Decodable {
            struct Motion: Decodable {
                struct Humanoid: Decodable {
                    struct Bone: Decodable { let node: Int }
                    let humanBones: [String: Bone]
                }
                let specVersion: String?
                let humanoid: Humanoid?
            }
            let VRMC_vrm_animation: Motion?
        }

        struct Clip: Decodable {
            struct Channel: Decodable {
                struct Target: Decodable { let node: Int?; let path: String }
                let sampler: Int
                let target: Target
            }
            struct Sampler: Decodable {
                let input: Int
                let output: Int
                let interpolation: String?
            }
            let channels: [Channel]
            let samplers: [Sampler]
        }

        let extensions: Extensions?
        let animations: [Clip]?
    }

    private struct Track: Sendable {
        let times: [Float]
        let keys: [simd_quatf]
        let stepped: Bool

        func rotation(at time: Double) -> simd_quatf {
            guard time > Double(times[0]) else { return keys[0] }
            let last = times.count - 1
            guard time < Double(times[last]) else { return keys[last] }
            var lower = 0, upper = last
            while upper - lower > 1 {
                let middle = lower + (upper - lower) / 2
                if time < Double(times[middle]) { upper = middle } else { lower = middle }
            }
            if stepped { return keys[lower] }
            let start = Double(times[lower]), end = Double(times[upper])
            return simd_slerp(keys[lower], keys[upper], Float((time - start) / (end - start)))
        }
    }

    private let tracks: [String: Track]
    let boneNames: [String]
    let duration: Double

    static func load(from url: URL, sceneResource: SceneDocument.Resource?) throws -> (clip: Self, resource: SceneDocument.Resource?) {
        try Task.checkCancellation()
        guard url.isFileURL, sceneResource != nil || url.pathExtension.lowercased() == "vrma" else { throw Failure.invalidFile }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if sceneResource?.requiresSecurityScope == true && !scoped { throw SceneDocument.DocumentError.scopeUnavailable }
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let sceneResource, sceneResource.sha256?.lowercased() != digest { throw SceneDocument.DocumentError.identityMismatch }
        let clip = try Self(glb: data)
        try Task.checkCancellation()
        return (clip, sceneResource ?? (try? SceneDocument.Resource.capture(url, sha256: digest)))
    }

    func rotations(at time: Double) -> [String: simd_quatf] {
        let time = time.isFinite ? min(duration, max(0, time)) : 0
        return tracks.mapValues { $0.rotation(at: time) }
    }

    init(description: Data, nodes: [VRMDocument.Node], readTimes: (Int) throws -> [Float],
         readRotations: (Int) throws -> [SIMD4<Float>]) throws {
        let source: Description
        do {
            source = try JSONDecoder().decode(Description.self, from: description)
        } catch {
            throw Failure.invalidFile
        }
        guard let motion = source.extensions?.VRMC_vrm_animation else { throw Failure.invalidFile }
        // Some GLB exporters omit the version. Validate their channels against the 1.0 layout.
        if let version = motion.specVersion, version != "1.0" { throw Failure.unsupportedVersion(version) }
        guard let clip = source.animations?.first, let bones = motion.humanoid?.humanBones else { throw Failure.noBoneRotations }
        var boneByNode: [Int: String] = [:]
        for (name, bone) in bones {
            guard nodes.indices.contains(bone.node), boneByNode[bone.node] == nil, !name.isEmpty else {
                throw Failure.invalidHierarchy
            }
            boneByNode[bone.node] = name
        }

        var parents = [Int?](repeating: nil, count: nodes.count)
        for (index, node) in nodes.enumerated() {
            for child in node.children { parents[child] = index }
        }
        let identity = simd_quatf(angle: 0, axis: [0, 1, 0])
        var restRotations: [Int: simd_quatf] = [:]
        func restRotation(_ index: Int?) throws -> simd_quatf {
            var chain: [Int] = []
            var cursor = index
            while let node = cursor, restRotations[node] == nil {
                chain.append(node)
                cursor = parents[node]
            }
            var world = cursor.flatMap { restRotations[$0] } ?? identity
            for node in chain.reversed() {
                world = simd_normalize(world * (try Self.restOrientation(nodes[node].local)))
                restRotations[node] = world
            }
            return world
        }

        var tracks: [String: Track] = [:]
        var cachedTimes: [Int: [Float]] = [:]
        for channel in clip.channels {
            guard channel.target.path == "rotation", let node = channel.target.node,
                  let bone = boneByNode[node] else { continue }
            guard clip.samplers.indices.contains(channel.sampler), tracks[bone] == nil else { throw Failure.invalidTrack }
            let sampler = clip.samplers[channel.sampler]
            let mode = sampler.interpolation ?? "LINEAR"
            guard mode == "LINEAR" || mode == "STEP" else { throw Failure.unsupportedInterpolation(mode) }
            let times: [Float]
            if let cached = cachedTimes[sampler.input] {
                times = cached
            } else {
                times = try readTimes(sampler.input)
                guard let first = times.first, first >= 0, times.allSatisfy(\.isFinite),
                      zip(times, times.dropFirst()).allSatisfy({ $0 < $1 }) else { throw Failure.invalidTrack }
                cachedTimes[sampler.input] = times
            }
            let rawKeys = try readRotations(sampler.output)
            guard rawKeys.count == times.count else { throw Failure.invalidTrack }
            let parent = try restRotation(parents[node])
            let inverseRest = try restRotation(node).inverse
            // Convert local source rotations into the common axes of a VRM rest pose.
            let keys = try rawKeys.map { raw -> simd_quatf in
                let length = simd_length(raw)
                guard length.isFinite, length > 0 else { throw Failure.invalidTrack }
                return simd_normalize(parent * simd_quatf(vector: raw / length) * inverseRest)
            }
            tracks[bone] = Track(times: times, keys: keys, stepped: mode == "STEP")
        }
        guard let end = tracks.values.compactMap({ $0.times.last }).max() else { throw Failure.noBoneRotations }
        self.tracks = tracks
        boneNames = tracks.keys.sorted()
        duration = Double(end)
    }

    static func restOrientation(_ transform: simd_float4x4) throws -> simd_quatf {
        let columns = [transform.columns.0, transform.columns.1, transform.columns.2]
        let axes = try columns.map { column -> SIMD3<Float> in
            let vector = SIMD3(column.x, column.y, column.z)
            let length = simd_length(vector)
            guard length.isFinite, length > 0 else { throw Failure.invalidHierarchy }
            return vector / length
        }
        let rotation = simd_float3x3(columns: (axes[0], axes[1], axes[2]))
        guard abs(simd_determinant(rotation) - 1) < 0.001,
              abs(simd_dot(axes[0], axes[1])) < 0.001,
              abs(simd_dot(axes[0], axes[2])) < 0.001,
              abs(simd_dot(axes[1], axes[2])) < 0.001 else { throw Failure.invalidHierarchy }
        return simd_normalize(simd_quatf(rotation))
    }
}
