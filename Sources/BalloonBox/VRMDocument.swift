import CryptoKit
import Foundation
import simd

struct VRMDocument: Sendable {
    enum Version: String, Sendable { case legacy = "0.x", modern = "1.0" }

    struct Node: Sendable {
        let children: [Int]
        let mesh: Int?
        let skin: Int?
        let local: simd_float4x4
    }

    struct NodeConstraint: Sendable {
        enum Operation: Sendable {
            case aim(SIMD3<Float>)
            case roll(SIMD3<Float>)
        }

        let destination: Int
        let source: Int
        let parent: Int?
        let weight: Float
        let operation: Operation
    }

    struct Primitive: Sendable {
        let positions: [SIMD3<Float>]
        let indices: [UInt32]
        let morphs: [[SIMD3<Float>]?]
        let jointSets: [JointSet]
        let color: SIMD4<UInt8>
        let material: PhotoMaterial?
        let texcoords: [Int: [SIMD2<Float>]]
        let vertexColors: [SIMD4<Float>]?
        let normals: [SIMD3<Float>]?
        /// glTF TANGENT: unit XYZ and the bitangent's handedness in w.
        var tangents: [SIMD4<Float>]? = nil
    }

    struct JointSet: Sendable {
        let joints: [SIMD4<Int>]
        let weights: [SIMD4<Float>]
    }

    struct Skin: Sendable {
        let joints: [Int]
        let inverseBind: [simd_float4x4]
    }

    struct Expression: Sendable {
        struct Binding: Sendable {
            let node: Int?
            let mesh: Int?
            let target: Int
            let weight: Float
        }

        let binary: Bool
        let bindings: [Binding]
        let overrideLookAt: VRMLookAt.Override
    }

    let version: Version
    let name: String?
    let nodes: [Node]
    let sceneRoots: [Int]
    let meshes: [[Primitive]]
    let skins: [Skin]
    let humanoid: [String: Int]
    let expressions: [String: Expression]
    let lookAt: VRMLookAt?
    let motionConstraints: [NodeConstraint]

    init(data: Data) throws {
        try Task.checkCancellation()
        let chunks = try GLBChunks(data)
        let source: VRMSource
        do {
            source = try JSONDecoder().decode(VRMSource.self, from: chunks.json)
        } catch {
            throw VRMDecodeError.malformed("模型描述")
        }
        try Task.checkCancellation()
        guard source.asset.version == "2.0", source.asset.minVersion.map({ $0 <= "2.0" }) != false else {
            throw VRMDecodeError.unsupported("glTF版本")
        }
        let metadata = try source.avatar()
        let hierarchy = try source.hierarchy()
        version = metadata.version
        name = metadata.name
        humanoid = metadata.humanoid
        expressions = metadata.expressions
        lookAt = metadata.lookAt
        nodes = hierarchy.nodes
        sceneRoots = hierarchy.roots
        motionConstraints = version == .modern ? source.motionConstraints(parents: hierarchy.parents) : []
        let (geometries, bindSkins) = try data.withUnsafeBytes { raw in
            let binary = chunks.binary.map { UnsafeRawBufferPointer(rebasing: raw[$0]) }
                ?? UnsafeRawBufferPointer(start: nil, count: 0)
            var reader = try VRMGeometryReader(source: source, binary: binary)
            let meshes = try (source.meshes ?? []).map { mesh in
                try mesh.primitives.map { try reader.primitive($0) }
            }
            let skins = try (source.skins ?? []).map { try reader.skin($0) }
            return (meshes, skins)
        }
        meshes = geometries
        skins = bindSkins
        try validateReferences()
    }

    private func validateReferences() throws {
        guard humanoid.values.allSatisfy(nodes.indices.contains) else {
            throw VRMDecodeError.malformed("人形骨骼索引")
        }
        for node in nodes {
            if let mesh = node.mesh, !meshes.indices.contains(mesh) {
                throw VRMDecodeError.malformed("节点网格索引")
            }
            if let skin = node.skin {
                guard let mesh = node.mesh, skins.indices.contains(skin) else {
                    throw VRMDecodeError.malformed("节点蒙皮索引")
                }
                let jointCount = skins[skin].joints.count
                for primitive in meshes[mesh] {
                    guard !primitive.jointSets.isEmpty else { throw VRMDecodeError.malformed("蒙皮缺少顶点权重") }
                    for set in primitive.jointSets {
                        guard set.joints.allSatisfy({ simd_reduce_min($0) >= 0 && simd_reduce_max($0) < jointCount }) else {
                            throw VRMDecodeError.malformed("蒙皮关节索引")
                        }
                    }
                }
            }
        }
        for expression in expressions.values {
            for binding in expression.bindings {
                let mesh: Int?
                if let node = binding.node {
                    guard nodes.indices.contains(node) else { throw VRMDecodeError.malformed("表情节点索引") }
                    mesh = nodes[node].mesh
                } else {
                    mesh = binding.mesh
                }
                guard let mesh, meshes.indices.contains(mesh), meshes[mesh].allSatisfy({ $0.morphs.indices.contains(binding.target) }) else {
                    throw VRMDecodeError.malformed("表情网格目标索引")
                }
            }
        }
    }
}

private enum VRMDecodeError: LocalizedError {
    case malformed(String)
    case unsupported(String)
    case expansionTooLarge

    var errorDescription: String? {
        switch self {
        case .malformed(let part): "模型文件中的\(part)无效。"
        case .unsupported(let part): "当前预览不支持模型的\(part)。"
        case .expansionTooLarge: "此模型解码后的数据过大，无法生成预览。"
        }
    }
}

private struct GLBChunks {
    let json: Data
    let binary: Range<Int>?

    init(_ data: Data) throws {
        (json, binary) = try data.withUnsafeBytes { raw in
            guard raw.count >= 20, raw.u32(0) == 0x46546c67, raw.u32(4) == 2,
                  Int(raw.u32(8)) == raw.count else { throw VRMDecodeError.malformed("GLB文件头") }
            var cursor = 12
            var description: Data?
            var binaryBlock: Range<Int>?
            while cursor < raw.count {
                guard raw.count - cursor >= 8 else { throw VRMDecodeError.malformed("GLB数据块") }
                let length = Int(raw.u32(cursor))
                let type = raw.u32(cursor + 4)
                let begin = cursor + 8
                guard length % 4 == 0, length <= raw.count - begin else { throw VRMDecodeError.malformed("GLB数据块长度") }
                let end = begin + length
                switch type {
                case 0x4e4f534a: // JSON
                    guard cursor == 12 else { throw VRMDecodeError.malformed("GLB模型描述块") }
                    description = Data(raw[begin..<end])
                case 0x004e4942: // BIN
                    guard description != nil, binaryBlock == nil else { throw VRMDecodeError.malformed("GLB二进制块") }
                    binaryBlock = begin..<end
                default: break
                }
                cursor = end
            }
            guard let description else { throw VRMDecodeError.malformed("GLB模型描述块") }
            return (description, binaryBlock)
        }
    }
}

private extension UnsafeRawBufferPointer {
    func u32(_ byteOffset: Int) -> UInt32 {
        UInt32(littleEndian: loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self))
    }
}

struct StaticGLTF: Sendable {
    struct Part: Sendable {
        let mesh: PhotoMesh
        let color: SIMD4<UInt8>
        let material: PhotoMaterial
    }

    let parts: [Part]

    static func containsAvatar(in data: Data) throws -> Bool {
        let chunks = try GLBChunks(data)
        guard let root = try JSONSerialization.jsonObject(with: chunks.json) as? [String: Any] else {
            throw VRMDecodeError.malformed("模型描述")
        }
        let extensions = root["extensions"] as? [String: Any]
        return extensions?["VRMC_vrm"] != nil || extensions?["VRM"] != nil
    }

    init(glb data: Data) throws {
        let chunks = try GLBChunks(data)
        let source = try Self.readSource(chunks.json)
        guard source.images?.allSatisfy({ $0.uri.map { $0.hasPrefix("data:") } ?? true }) != false else {
            throw VRMDecodeError.unsupported("GLB的外部纹理")
        }
        parts = try data.withUnsafeBytes { raw in
            let binary = chunks.binary.map { UnsafeRawBufferPointer(rebasing: raw[$0]) }
                ?? UnsafeRawBufferPointer(start: nil, count: 0)
            var reader = try VRMGeometryReader(source: source, binary: binary)
            return try Self.decodeParts(source, reader: &reader)
        }
    }

    static func loadSeparate(from url: URL, expectedSHA256: String?) throws -> (model: Self, sha256: String) {
        let json = try Data(contentsOf: url)
        let source = try readSource(json)
        let resources = try GLTFExternalResources(source: source, json: json, directory: url.deletingLastPathComponent())
        if let expectedSHA256, resources.sha256 != expectedSHA256.lowercased() {
            throw SceneDocument.DocumentError.identityMismatch
        }
        var reader = VRMGeometryReader(source: source, external: resources)
        let parts = try withExtendedLifetime(resources) { try decodeParts(source, reader: &reader) }
        return (Self(parts: parts), resources.sha256)
    }

    private init(parts: [Part]) { self.parts = parts }

    private static func readSource(_ json: Data) throws -> VRMSource {
        let source = try JSONDecoder().decode(VRMSource.self, from: json)
        guard source.asset.version == "2.0", source.asset.minVersion.map({ $0 <= "2.0" }) != false else {
            throw VRMDecodeError.unsupported("glTF版本")
        }
        guard source.extensions?.VRMC_vrm == nil, source.extensions?.VRM == nil else {
            throw VRMDecodeError.unsupported("VRM人物。请使用「导入VRM人物」")
        }
        if let required = source.extensionsRequired, !required.isEmpty {
            throw VRMDecodeError.unsupported("必需的glTF扩展「\(required.joined(separator: "、"))」")
        }
        guard source.skins?.isEmpty != false, source.animations?.isEmpty != false else {
            throw VRMDecodeError.unsupported("骨骼或动画")
        }

        return source
    }

    private static func decodeParts(_ source: VRMSource, reader: inout VRMGeometryReader) throws -> [Part] {
        let hierarchy = try source.hierarchy()
        let meshes = source.meshes ?? []
        var decoded: [Int: [VRMDocument.Primitive]] = [:]
        var result: [Part] = []
        var pending = hierarchy.roots.reversed().map { ($0, matrix_identity_float4x4) }
        while let (index, parent) = pending.popLast() {
            try Task.checkCancellation()
            let node = hierarchy.nodes[index]
            let transform = parent * node.local
            pending.append(contentsOf: node.children.reversed().map { ($0, transform) })
            guard let meshIndex = node.mesh else { continue }
            guard meshes.indices.contains(meshIndex) else { throw VRMDecodeError.malformed("节点网格索引") }
            guard node.skin == nil else { throw VRMDecodeError.unsupported("节点蒙皮") }
            let primitives: [VRMDocument.Primitive]
            if let cached = decoded[meshIndex] {
                primitives = cached
            } else {
                primitives = try meshes[meshIndex].primitives.map { primitive in
                    guard primitive.targets?.isEmpty != false else { throw VRMDecodeError.unsupported("网格变形目标") }
                    return try reader.primitive(primitive)
                }
                decoded[meshIndex] = primitives
            }
            let (x, y, z, _) = transform.columns
            let linear = simd_float3x3(Self.xyz(x), Self.xyz(y), Self.xyz(z))
            let determinant = simd_determinant(linear)
            let normalTransform = determinant.isFinite && determinant != 0 ? linear.inverse.transpose : nil
            for primitive in primitives {
                try reader.charge(count: primitive.positions.count, byteStride: MemoryLayout<SIMD3<Float>>.stride * 2)
                let positions = primitive.positions.map { Self.xyz(transform * SIMD4($0, 1)) }
                guard positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else {
                    throw VRMDecodeError.malformed("场景空间顶点坐标")
                }
                let normals = normalTransform.flatMap { matrix in
                    primitive.normals?.map { matrix * $0 }
                }.flatMap { normals in
                    normals.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite } ? normals : nil
                }
                // Tangents turn with the surface; a mirroring node also mirrors the bitangent.
                let tangents = normals == nil ? nil : primitive.tangents?.map { tangent -> SIMD4<Float> in
                    let turned = linear * Self.xyz(tangent)
                    let length = simd_length(turned)
                    return length > 0 && length.isFinite ? SIMD4(turned / length, determinant < 0 ? -tangent.w : tangent.w) : .zero
                }
                let photoMesh = PhotoMesh(positions: positions, indices: primitive.indices, normals: normals,
                                         texcoords: primitive.texcoords, vertexColors: primitive.vertexColors,
                                         reversesWinding: determinant < 0, tangents: tangents)
                result.append(Part(mesh: photoMesh, color: primitive.material == nil ? [255, 255, 255, 255] : primitive.color,
                                   material: primitive.material ?? PhotoMaterial()))
            }
        }
        return result
    }

    private static func xyz(_ value: SIMD4<Float>) -> SIMD3<Float> { [value.x, value.y, value.z] }
}

private struct GLTFExternalResources {
    enum Failure: LocalizedError {
        case unsupportedPath(String)
        case unavailable(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedPath(let uri):
                "glTF 引用了模型文件夹之外或无法识别的资源「\(uri)」。"
            case .unavailable(let uri):
                "无法读取 glTF 的配套资源「\(uri)」。请检查文件及其相对路径。"
            }
        }
    }

    let buffers: [NSData]
    let images: [Int: Data]
    let sha256: String

    init(source: VRMSource, json: Data, directory: URL) throws {
        let base = directory.standardizedFileURL.resolvingSymlinksInPath()
        let folder = base.pathComponents
        var files: [URL: Data] = [:]
        var digest = SHA256()
        digest.update(data: Data("BalloonBox glTF external resources v1".utf8))

        func include(_ bytes: Data) {
            var length = UInt64(bytes.count).littleEndian
            withUnsafeBytes(of: &length) { digest.update(bufferPointer: $0) }
            digest.update(data: bytes)
        }

        func read(_ uri: String) throws -> Data {
            try Task.checkCancellation()
            guard let relative = URLComponents(string: uri), relative.scheme == nil, relative.host == nil,
                  relative.query == nil, relative.fragment == nil, !relative.path.isEmpty,
                  !relative.path.hasPrefix("/"), !relative.path.contains("\0") else {
                throw Failure.unsupportedPath(uri)
            }
            let target = base.appendingPathComponent(relative.path).standardizedFileURL.resolvingSymlinksInPath()
            guard target.pathComponents.starts(with: folder) else { throw Failure.unsupportedPath(uri) }
            if let prior = files[target] { return prior }
            guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let bytes = try? Data(contentsOf: target) else { throw Failure.unavailable(uri) }
            files[target] = bytes
            return bytes
        }

        include(json)
        buffers = try (source.buffers ?? []).map { definition in
            guard let uri = definition.uri else { throw VRMDecodeError.malformed("glTF缓冲区URI") }
            let bytes: Data
            if uri.hasPrefix("data:") {
                let segments = uri.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                guard segments.count == 2, segments[0].hasSuffix(";base64"),
                      let decoded = Data(base64Encoded: String(segments[1])) else {
                    throw VRMDecodeError.malformed("内嵌缓冲区")
                }
                bytes = decoded
            } else {
                bytes = try read(uri)
                include(bytes)
            }
            guard definition.byteLength >= 0, bytes.count >= definition.byteLength else {
                throw VRMDecodeError.malformed("glTF缓冲区长度")
            }
            return bytes as NSData
        }
        var externalImages: [Int: Data] = [:]
        for (index, image) in (source.images ?? []).enumerated() {
            guard let uri = image.uri, !uri.hasPrefix("data:") else { continue }
            guard image.bufferView == nil else { throw VRMDecodeError.malformed("纹理图像有多个来源") }
            let bytes = try read(uri)
            include(bytes)
            externalImages[index] = bytes
        }
        images = externalImages
        sha256 = digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension VRMAnimation {
    init(glb data: Data) throws {
        try Task.checkCancellation()
        let chunks = try GLBChunks(data)
        let source: VRMSource
        do {
            source = try JSONDecoder().decode(VRMSource.self, from: chunks.json)
        } catch {
            throw Failure.invalidFile
        }
        guard source.asset.version == "2.0", source.asset.minVersion.map({ $0 <= "2.0" }) != false else {
            throw Failure.invalidFile
        }
        let hierarchy = try source.hierarchy()
        self = try data.withUnsafeBytes { raw in
            let binary = chunks.binary.map { UnsafeRawBufferPointer(rebasing: raw[$0]) }
                ?? UnsafeRawBufferPointer(start: nil, count: 0)
            var reader = try VRMGeometryReader(source: source, binary: binary)
            return try VRMAnimation(description: chunks.json, nodes: hierarchy.nodes,
                readTimes: { try reader.animationTimes($0) },
                readRotations: { try reader.animationQuaternions($0) })
        }
    }
}

private struct VRMSource: Decodable {
    struct Asset: Decodable { let version: String; let minVersion: String? }
    struct Scene: Decodable { let nodes: [Int]? }
    struct Node: Decodable {
        struct Extensions: Decodable {
            struct NodeConstraint: Decodable {
                struct Constraint: Decodable {
                    enum AimAxis: String, Decodable {
                        case positiveX = "PositiveX", negativeX = "NegativeX"
                        case positiveY = "PositiveY", negativeY = "NegativeY"
                        case positiveZ = "PositiveZ", negativeZ = "NegativeZ"

                        var vector: SIMD3<Float> {
                            switch self {
                            case .positiveX: SIMD3(1, 0, 0)
                            case .negativeX: SIMD3(-1, 0, 0)
                            case .positiveY: SIMD3(0, 1, 0)
                            case .negativeY: SIMD3(0, -1, 0)
                            case .positiveZ: SIMD3(0, 0, 1)
                            case .negativeZ: SIMD3(0, 0, -1)
                            }
                        }
                    }

                    enum RollAxis: String, Decodable {
                        case x = "X", y = "Y", z = "Z"

                        var vector: SIMD3<Float> {
                            switch self {
                            case .x: SIMD3(1, 0, 0)
                            case .y: SIMD3(0, 1, 0)
                            case .z: SIMD3(0, 0, 1)
                            }
                        }
                    }

                    struct Aim: Decodable {
                        let source: Int
                        let weight: Float?
                        let aimAxis: AimAxis
                    }

                    struct Roll: Decodable {
                        let source: Int
                        let weight: Float?
                        let rollAxis: RollAxis
                    }

                    let source: Int
                    let weight: Float
                    let operation: VRMDocument.NodeConstraint.Operation

                    private enum CodingKeys: String, CodingKey { case aim, roll, rotation }

                    init(from decoder: Decoder) throws {
                        let fields = try decoder.container(keyedBy: CodingKeys.self)
                        guard fields.contains(.aim) != fields.contains(.roll), !fields.contains(.rotation) else {
                            throw VRMDecodeError.unsupported("节点约束类型")
                        }
                        if let aim = try fields.decodeIfPresent(Aim.self, forKey: .aim) {
                            source = aim.source
                            weight = aim.weight ?? 1
                            operation = .aim(aim.aimAxis.vector)
                        } else {
                            let roll = try fields.decode(Roll.self, forKey: .roll)
                            source = roll.source
                            weight = roll.weight ?? 1
                            operation = .roll(roll.rollAxis.vector)
                        }
                    }
                }

                let specVersion: String
                let constraint: Constraint
            }

            let nodeConstraint: NodeConstraint?

            private enum CodingKeys: String, CodingKey { case nodeConstraint = "VRMC_node_constraint" }

            init(from decoder: Decoder) {
                let fields = try? decoder.container(keyedBy: CodingKeys.self)
                nodeConstraint = try? fields?.decode(NodeConstraint.self, forKey: .nodeConstraint)
            }
        }

        let children: [Int]?
        let mesh: Int?
        let skin: Int?
        let matrix: [Float]?
        let translation: [Float]?
        let rotation: [Float]?
        let scale: [Float]?
        let extensions: Extensions?

        func transform() throws -> simd_float4x4 {
            if let matrix {
                guard translation == nil, rotation == nil, scale == nil, matrix.count == 16,
                      matrix.allSatisfy(\.isFinite), matrix[3] == 0, matrix[7] == 0,
                      matrix[11] == 0, matrix[15] == 1 else { throw VRMDecodeError.malformed("节点变换矩阵") }
                return simd_float4x4(columns: (
                    SIMD4(matrix[0], matrix[1], matrix[2], matrix[3]), SIMD4(matrix[4], matrix[5], matrix[6], matrix[7]),
                    SIMD4(matrix[8], matrix[9], matrix[10], matrix[11]), SIMD4(matrix[12], matrix[13], matrix[14], matrix[15])
                ))
            }
            let t = translation ?? [0, 0, 0]
            let r = rotation ?? [0, 0, 0, 1]
            let s = scale ?? [1, 1, 1]
            guard t.count == 3, r.count == 4, s.count == 3,
                  t.allSatisfy(\.isFinite), r.allSatisfy(\.isFinite), s.allSatisfy(\.isFinite) else {
                throw VRMDecodeError.malformed("节点位移、旋转或缩放")
            }
            let quaternion = SIMD4(r[0], r[1], r[2], r[3])
            let length = simd_length(quaternion)
            guard length.isFinite, length > 0 else { throw VRMDecodeError.malformed("节点旋转") }
            let orientation = simd_float4x4(simd_quatf(vector: quaternion / length))
            return simd_float4x4(columns: (orientation.columns.0 * s[0], orientation.columns.1 * s[1],
                                           orientation.columns.2 * s[2], SIMD4(t[0], t[1], t[2], 1)))
        }
    }

    struct Buffer: Decodable { let uri: String?; let byteLength: Int }
    struct BufferView: Decodable {
        struct Extensions: Decodable {
            struct Marker: Decodable {}
            let EXT_meshopt_compression: Marker?
        }
        let buffer: Int
        let byteOffset: Int?
        let byteLength: Int
        let byteStride: Int?
        let extensions: Extensions?
    }

    struct Accessor: Decodable {
        struct Sparse: Decodable {
            struct Indices: Decodable { let bufferView: Int; let byteOffset: Int?; let componentType: Int }
            struct Values: Decodable { let bufferView: Int; let byteOffset: Int? }
            let count: Int
            let indices: Indices
            let values: Values
        }
        let bufferView: Int?
        let byteOffset: Int?
        let componentType: Int
        let normalized: Bool?
        let count: Int
        let type: String
        let sparse: Sparse?
    }

    struct Mesh: Decodable { let primitives: [Primitive] }
    struct Primitive: Decodable {
        struct Extensions: Decodable {
            struct Marker: Decodable {}
            let KHR_draco_mesh_compression: Marker?
        }
        let attributes: [String: Int]
        let indices: Int?
        let material: Int?
        let mode: Int?
        let targets: [[String: Int]]?
        let extensions: Extensions?
    }
    struct Skin: Decodable { let joints: [Int]; let inverseBindMatrices: Int? }
    /// `KHR_texture_transform` on a texture reference. Its `texCoord`, when present, replaces the reference's own.
    struct TextureTransformExtension: Decodable {
        let offset: [Float]?
        let rotation: Float?
        let scale: [Float]?
        let texCoord: Int?
    }
    struct TextureExtensions: Decodable {
        let KHR_texture_transform: TextureTransformExtension?
    }
    struct TextureReference: Decodable {
        let index: Int
        let texCoord: Int?
        var extensions: TextureExtensions? = nil
    }
    /// A glTF texture info with a `scale`: the MToon `shadingShiftTexture` (default scale 1).
    struct ScaledTextureReference: Decodable {
        let index: Int
        let texCoord: Int?
        let scale: Float?
        var extensions: TextureExtensions? = nil
    }
    struct NormalTextureReference: Decodable {
        let index: Int
        let texCoord: Int?
        let scale: Float?
        var extensions: TextureExtensions? = nil
    }

    struct Material: Decodable {
        struct PBR: Decodable {
            let baseColorFactor: [Float]?
            let baseColorTexture: TextureReference?
        }

        struct Extensions: Decodable {
            struct Toon: Decodable {
                let shadeColorFactor: [Float]?
                let shadeMultiplyTexture: TextureReference?
                let shadingShiftFactor: Float?
                let shadingShiftTexture: ScaledTextureReference?
                let shadingToonyFactor: Float?
                let outlineWidthMode: String?
                let outlineWidthFactor: Float?
                let outlineWidthMultiplyTexture: TextureReference?
                let outlineColorFactor: [Float]?
                let outlineLightingMixFactor: Float?
                let matcapFactor: [Float]?
                let matcapTexture: TextureReference?
                let parametricRimColorFactor: [Float]?
                let parametricRimFresnelPowerFactor: Float?
                let parametricRimLiftFactor: Float?
                let rimMultiplyTexture: TextureReference?
                let rimLightingMixFactor: Float?
                let giEqualizationFactor: Float?
                let transparentWithZWrite: Bool?
                let renderQueueOffsetNumber: Int?
                let uvAnimationMaskTexture: TextureReference?
                let uvAnimationScrollXSpeedFactor: Float?
                let uvAnimationScrollYSpeedFactor: Float?
                let uvAnimationRotationSpeedFactor: Float?

                private enum CodingKeys: String, CodingKey {
                    case shadeColorFactor, shadeMultiplyTexture, shadingShiftFactor, shadingShiftTexture, shadingToonyFactor
                    case outlineWidthMode, outlineWidthFactor, outlineWidthMultiplyTexture, outlineColorFactor
                    case outlineLightingMixFactor
                    case matcapFactor, matcapTexture, parametricRimColorFactor, parametricRimFresnelPowerFactor
                    case parametricRimLiftFactor, rimMultiplyTexture, rimLightingMixFactor, giEqualizationFactor
                    case transparentWithZWrite, renderQueueOffsetNumber
                    case uvAnimationMaskTexture, uvAnimationScrollXSpeedFactor, uvAnimationScrollYSpeedFactor
                    case uvAnimationRotationSpeedFactor
                }

                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    shadeColorFactor = try c.decodeIfPresent([Float].self, forKey: .shadeColorFactor)
                    shadeMultiplyTexture = try c.decodeIfPresent(TextureReference.self, forKey: .shadeMultiplyTexture)
                    shadingShiftFactor = try c.decodeIfPresent(Float.self, forKey: .shadingShiftFactor)
                    // A malformed shift texture only loses the texture.
                    shadingShiftTexture = try? c.decode(ScaledTextureReference.self, forKey: .shadingShiftTexture)
                    shadingToonyFactor = try c.decodeIfPresent(Float.self, forKey: .shadingToonyFactor)
                    // A malformed outline only loses the outline, not the character.
                    outlineWidthMode = try? c.decode(String.self, forKey: .outlineWidthMode)
                    outlineWidthFactor = try? c.decode(Float.self, forKey: .outlineWidthFactor)
                    outlineWidthMultiplyTexture = try? c.decode(TextureReference.self, forKey: .outlineWidthMultiplyTexture)
                    outlineColorFactor = try? c.decode([Float].self, forKey: .outlineColorFactor)
                    outlineLightingMixFactor = try? c.decode(Float.self, forKey: .outlineLightingMixFactor)
                    // So do a malformed MatCap, rim, GI equalization or depth-write order.
                    matcapFactor = try? c.decode([Float].self, forKey: .matcapFactor)
                    matcapTexture = try? c.decode(TextureReference.self, forKey: .matcapTexture)
                    parametricRimColorFactor = try? c.decode([Float].self, forKey: .parametricRimColorFactor)
                    parametricRimFresnelPowerFactor = try? c.decode(Float.self, forKey: .parametricRimFresnelPowerFactor)
                    parametricRimLiftFactor = try? c.decode(Float.self, forKey: .parametricRimLiftFactor)
                    rimMultiplyTexture = try? c.decode(TextureReference.self, forKey: .rimMultiplyTexture)
                    rimLightingMixFactor = try? c.decode(Float.self, forKey: .rimLightingMixFactor)
                    giEqualizationFactor = try? c.decode(Float.self, forKey: .giEqualizationFactor)
                    transparentWithZWrite = try? c.decode(Bool.self, forKey: .transparentWithZWrite)
                    renderQueueOffsetNumber = try? c.decode(Int.self, forKey: .renderQueueOffsetNumber)
                    uvAnimationMaskTexture = try? c.decode(TextureReference.self, forKey: .uvAnimationMaskTexture)
                    uvAnimationScrollXSpeedFactor = try? c.decode(Float.self, forKey: .uvAnimationScrollXSpeedFactor)
                    uvAnimationScrollYSpeedFactor = try? c.decode(Float.self, forKey: .uvAnimationScrollYSpeedFactor)
                    uvAnimationRotationSpeedFactor = try? c.decode(Float.self, forKey: .uvAnimationRotationSpeedFactor)
                }
            }
            struct EmissiveStrength: Decodable { let emissiveStrength: Float? }
            struct EmissiveMultiplier: Decodable { let emissiveMultiplier: Float? }
            let VRMC_materials_mtoon: Toon?
            let KHR_materials_emissive_strength: EmissiveStrength?
            /// Archived, superseded by KHR_materials_emissive_strength; still found in VRM 1.0 files from early exporters.
            let VRMC_materials_hdr_emissiveMultiplier: EmissiveMultiplier?

            private enum CodingKeys: String, CodingKey {
                case VRMC_materials_mtoon, KHR_materials_emissive_strength, VRMC_materials_hdr_emissiveMultiplier
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                VRMC_materials_mtoon = try c.decodeIfPresent(Toon.self, forKey: .VRMC_materials_mtoon)
                KHR_materials_emissive_strength = try? c.decode(EmissiveStrength.self, forKey: .KHR_materials_emissive_strength)
                VRMC_materials_hdr_emissiveMultiplier = try? c.decode(EmissiveMultiplier.self,
                                                                       forKey: .VRMC_materials_hdr_emissiveMultiplier)
            }

            /// The factor applied to `emissiveFactor`, which glTF otherwise limits to 1.
            var emissiveScale: Float {
                let scale = KHR_materials_emissive_strength?.emissiveStrength ?? VRMC_materials_hdr_emissiveMultiplier?.emissiveMultiplier ?? 1
                return scale.isFinite && scale >= 0 ? scale : 1
            }
        }
        let pbrMetallicRoughness: PBR?
        let normalTexture: NormalTextureReference?
        let emissiveFactor: [Float]?
        let emissiveTexture: TextureReference?
        let alphaMode: String?
        let alphaCutoff: Float?
        let doubleSided: Bool?
        let extensions: Extensions?

        private enum CodingKeys: String, CodingKey {
            case pbrMetallicRoughness, normalTexture, emissiveFactor, emissiveTexture, alphaMode, alphaCutoff
            case doubleSided, extensions
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pbrMetallicRoughness = try c.decodeIfPresent(PBR.self, forKey: .pbrMetallicRoughness)
            // A malformed normal map only loses the bumps, not the material.
            normalTexture = try? c.decode(NormalTextureReference.self, forKey: .normalTexture)
            emissiveFactor = try c.decodeIfPresent([Float].self, forKey: .emissiveFactor)
            emissiveTexture = try c.decodeIfPresent(TextureReference.self, forKey: .emissiveTexture)
            alphaMode = try c.decodeIfPresent(String.self, forKey: .alphaMode)
            alphaCutoff = try c.decodeIfPresent(Float.self, forKey: .alphaCutoff)
            doubleSided = try c.decodeIfPresent(Bool.self, forKey: .doubleSided)
            extensions = try c.decodeIfPresent(Extensions.self, forKey: .extensions)
        }
    }

    struct Texture: Decodable { let source: Int?; let sampler: Int? }

    struct TextureImage: Decodable {
        let bufferView: Int?
        let mimeType: String?
        let uri: String?
    }

    struct Sampler: Decodable {
        let magFilter: Int?
        let minFilter: Int?
        let wrapS: Int?
        let wrapT: Int?
    }

    struct Extensions: Decodable {
        struct Modern: Decodable {
            struct Meta: Decodable { let name: String? }
            struct Humanoid: Decodable {
                struct Bone: Decodable { let node: Int }
                let humanBones: [String: Bone]
            }
            struct Expressions: Decodable {
                struct Entry: Decodable {
                    struct Binding: Decodable { let node: Int; let index: Int; let weight: Float }
                    let isBinary: Bool?
                    let morphTargetBinds: [Binding]?
                    let overrideLookAt: VRMLookAt.Override

                    private enum CodingKeys: String, CodingKey { case isBinary, morphTargetBinds, overrideLookAt }

                    init(from decoder: Decoder) throws {
                        let container = try decoder.container(keyedBy: CodingKeys.self)
                        isBinary = try container.decodeIfPresent(Bool.self, forKey: .isBinary)
                        morphTargetBinds = try container.decodeIfPresent([Binding].self, forKey: .morphTargetBinds)
                        overrideLookAt = (try? container.decode(VRMLookAt.Override.self, forKey: .overrideLookAt)) ?? .none
                    }
                }
                let preset: [String: Entry]?
                let custom: [String: Entry]?
            }
            let specVersion: String
            let meta: Meta?
            let humanoid: Humanoid
            let expressions: Expressions?
            let lookAt: LookAt?

            struct LookAt: Decodable {
                struct RangeMap: Decodable {
                    let inputMaxValue: Float?
                    let outputScale: Float?
                }
                let type: String?
                let offsetFromHeadBone: [Float]?
                let rangeMapHorizontalInner: RangeMap?
                let rangeMapHorizontalOuter: RangeMap?
                let rangeMapVerticalUp: RangeMap?
                let rangeMapVerticalDown: RangeMap?

                func model() -> VRMLookAt? {
                    let kind: VRMLookAt.Kind
                    switch type ?? "bone" {
                    case "bone": kind = .bone
                    case "expression": kind = .expression
                    default: return nil
                    }
                    let offset = offsetFromHeadBone ?? [0, 0.06, 0]
                    guard offset.count == 3, offset.allSatisfy(\.isFinite) else { return nil }
                    func range(_ raw: RangeMap?) -> VRMLookAt.Range? {
                        let input = raw?.inputMaxValue ?? 90
                        let output = raw?.outputScale ?? 10
                        guard input.isFinite, (0...180).contains(input), output.isFinite else { return nil }
                        return .init(input: input, output: output)
                    }
                    guard let inner = range(rangeMapHorizontalInner),
                          let outer = range(rangeMapHorizontalOuter),
                          let up = range(rangeMapVerticalUp),
                          let down = range(rangeMapVerticalDown) else { return nil }
                    return VRMLookAt(kind: kind, offset: SIMD3(offset[0], offset[1], offset[2]),
                                     inner: inner, outer: outer, up: up, down: down)
                }

            }

            private enum CodingKeys: String, CodingKey { case specVersion, meta, humanoid, expressions, lookAt }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                specVersion = try c.decode(String.self, forKey: .specVersion)
                meta = try c.decodeIfPresent(Meta.self, forKey: .meta)
                humanoid = try c.decode(Humanoid.self, forKey: .humanoid)
                expressions = try c.decodeIfPresent(Expressions.self, forKey: .expressions)
                // Optional gaze metadata must not make otherwise valid geometry fail to load.
                lookAt = try? c.decode(LookAt.self, forKey: .lookAt)
            }
        }
        struct Legacy: Decodable {
            struct Meta: Decodable { let title: String? }
            struct MaterialProperties: Decodable {
                let shader: String?
                let floatProperties: [String: Float]?
                let vectorProperties: [String: [Float]]?
                let textureProperties: [String: Int]?
                let renderQueue: Int?

                private enum CodingKeys: String, CodingKey {
                    case shader, floatProperties, vectorProperties, textureProperties, renderQueue
                }

                init(from decoder: Decoder) throws {
                    let values = try decoder.container(keyedBy: CodingKeys.self)
                    shader = try values.decodeIfPresent(String.self, forKey: .shader)
                    floatProperties = try values.decodeIfPresent([String: Float].self, forKey: .floatProperties)
                    vectorProperties = try values.decodeIfPresent([String: [Float]].self, forKey: .vectorProperties)
                    textureProperties = try values.decodeIfPresent([String: Int].self, forKey: .textureProperties)
                    renderQueue = try? values.decode(Int.self, forKey: .renderQueue)
                }
            }
            struct Humanoid: Decodable {
                struct Bone: Decodable { let bone: String; let node: Int }
                let humanBones: [Bone]
            }
            struct BlendShapes: Decodable {
                struct Group: Decodable {
                    struct Binding: Decodable { let mesh: Int; let index: Int; let weight: Float }
                    let presetName: String?
                    let name: String?
                    let isBinary: Bool?
                    let binds: [Binding]?
                }
                let blendShapeGroups: [Group]?
            }
            struct FirstPerson: Decodable {
                struct DegreeMap: Decodable {
                    let curve: [Float]?
                    let xRange: Float?
                    let yRange: Float?
                }
                let lookAtTypeName: String?
                let lookAtHorizontalInner: DegreeMap?
                let lookAtHorizontalOuter: DegreeMap?
                let lookAtVerticalUp: DegreeMap?
                let lookAtVerticalDown: DegreeMap?

                func model() -> VRMLookAt? {
                    let kind: VRMLookAt.Kind
                    switch lookAtTypeName ?? "Bone" {
                    case "Bone": kind = .bone
                    case "BlendShape": kind = .expression
                    default: return nil
                    }
                    func range(_ raw: DegreeMap?) -> VRMLookAt.Range? {
                        let input = raw?.xRange ?? 90
                        let output = raw?.yRange ?? 10
                        guard input.isFinite, input >= 0, output.isFinite else { return nil }
                        let curve = raw?.curve.flatMap { $0.isEmpty ? nil : $0 }
                        if let curve {
                            guard curve.count.isMultiple(of: 4), curve.allSatisfy(\.isFinite),
                                  stride(from: 4, to: curve.count, by: 4).allSatisfy({ curve[$0] > curve[$0 - 4] }) else { return nil }
                        }
                        return .init(input: max(0.001, input), output: output, curve: curve)
                    }
                    guard let inner = range(lookAtHorizontalInner),
                          let outer = range(lookAtHorizontalOuter),
                          let up = range(lookAtVerticalUp),
                          let down = range(lookAtVerticalDown) else { return nil }
                    // UniVRM 0.x looks from the head. Its first-person offset locates the HMD.
                    return VRMLookAt(kind: kind, offset: .zero, inner: inner,
                                     outer: outer, up: up, down: down)
                }
            }
            let meta: Meta?
            let humanoid: Humanoid
            let blendShapeMaster: BlendShapes?
            let firstPerson: FirstPerson?
            let materialProperties: [MaterialProperties?]?

            private enum CodingKeys: String, CodingKey { case meta, humanoid, blendShapeMaster, firstPerson, materialProperties }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                meta = try c.decodeIfPresent(Meta.self, forKey: .meta)
                humanoid = try c.decode(Humanoid.self, forKey: .humanoid)
                blendShapeMaster = try c.decodeIfPresent(BlendShapes.self, forKey: .blendShapeMaster)
                firstPerson = try? c.decode(FirstPerson.self, forKey: .firstPerson)
                materialProperties = try? c.decode([MaterialProperties?].self, forKey: .materialProperties)
            }
        }
        let VRMC_vrm: Modern?
        let VRM: Legacy?
    }

    let asset: Asset
    let scene: Int?
    let scenes: [Scene]?
    let nodes: [Node]
    let buffers: [Buffer]?
    let bufferViews: [BufferView]?
    let accessors: [Accessor]?
    let meshes: [Mesh]?
    let skins: [Skin]?
    let materials: [Material]?
    let textures: [Texture]?
    let images: [TextureImage]?
    let samplers: [Sampler]?
    let extensions: Extensions?
    struct AnimationMarker: Decodable {}
    let animations: [AnimationMarker]?
    let extensionsRequired: [String]?

    func hierarchy() throws -> (nodes: [VRMDocument.Node], roots: [Int], parents: [Int?]) {
        var parents = Array<Int?>(repeating: nil, count: nodes.count)
        let converted = try nodes.enumerated().map { index, node in
            let children = node.children ?? []
            for child in children {
                guard nodes.indices.contains(child), parents[child] == nil else {
                    throw VRMDecodeError.malformed("节点层级索引")
                }
                parents[child] = index
            }
            return try VRMDocument.Node(children: children, mesh: node.mesh, skin: node.skin, local: node.transform())
        }
        let parentless = parents.indices.filter { parents[$0] == nil }
        var traverse = parentless
        var visited = 0
        while let node = traverse.popLast() {
            visited += 1
            traverse.append(contentsOf: converted[node].children)
        }
        guard visited == nodes.count else { throw VRMDecodeError.malformed("节点层级循环") }
        guard let scenes, !scenes.isEmpty else {
            guard scene == nil else { throw VRMDecodeError.malformed("场景索引") }
            return (converted, parentless, parents)
        }
        let index = scene ?? 0
        guard scenes.indices.contains(index) else { throw VRMDecodeError.malformed("场景索引") }
        let roots = scenes[index].nodes ?? []
        guard Set(roots).count == roots.count, roots.allSatisfy({ parents.indices.contains($0) && parents[$0] == nil }) else {
            throw VRMDecodeError.malformed("场景根节点索引")
        }
        return (converted, roots, parents)
    }

    func motionConstraints(parents: [Int?]) -> [VRMDocument.NodeConstraint] {
        var constraints: [Int: VRMDocument.NodeConstraint] = [:]
        for (destination, node) in nodes.enumerated() {
            guard let metadata = node.extensions?.nodeConstraint, metadata.specVersion == "1.0" else { continue }
            let constraint = metadata.constraint
            guard nodes.indices.contains(constraint.source), constraint.source != destination,
                  constraint.weight.isFinite, (0...1).contains(constraint.weight) else { continue }
            constraints[destination] = .init(destination: destination, source: constraint.source,
                                             parent: parents[destination], weight: constraint.weight,
                                             operation: constraint.operation)
        }
        guard !constraints.isEmpty else { return [] }

        // Each constrained ancestor depends on its own nearest constrained ancestor.
        var constrainedAncestors = Array<Int?>(repeating: nil, count: nodes.count)
        var pending = parents.indices.filter { parents[$0] == nil }
        while let index = pending.popLast() {
            let ancestor = constraints[index] == nil ? constrainedAncestors[index] : index
            for child in nodes[index].children ?? [] {
                constrainedAncestors[child] = ancestor
                pending.append(child)
            }
        }

        var dependents: [Int: [Int]] = [:]
        var remaining: [Int: Int] = [:]
        var ready: [Int] = []
        for destination in constraints.keys.sorted() {
            guard let constraint = constraints[destination] else { continue }
            let sourceDependency = constraints[constraint.source] == nil
                ? constrainedAncestors[constraint.source] : constraint.source
            let dependencies = Set([sourceDependency, constrainedAncestors[destination]].compactMap { $0 })
            remaining[destination] = dependencies.count
            for dependency in dependencies {
                dependents[dependency, default: []].append(destination)
            }
            if dependencies.isEmpty { ready.append(destination) }
        }

        // Cycles and constraints that depend on them retain their imported transforms.
        var ordered: [VRMDocument.NodeConstraint] = []
        var next = 0
        while next < ready.count {
            let destination = ready[next]
            next += 1
            if let constraint = constraints[destination] { ordered.append(constraint) }
            for dependent in dependents[destination] ?? [] {
                remaining[dependent, default: 0] -= 1
                if remaining[dependent] == 0 { ready.append(dependent) }
            }
        }
        return ordered
    }

    struct Avatar {
        let version: VRMDocument.Version
        let name: String?
        let humanoid: [String: Int]
        let expressions: [String: VRMDocument.Expression]
        let lookAt: VRMLookAt?
    }

    func avatar() throws -> Avatar {
        var expressions: [String: VRMDocument.Expression] = [:]
        if let modern = extensions?.VRMC_vrm {
            guard modern.specVersion == "1.0" else { throw VRMDecodeError.unsupported("VRM版本\(modern.specVersion)") }
            let groups = (modern.expressions?.preset ?? [:]).merging(modern.expressions?.custom ?? [:]) { preset, _ in preset }
            for (name, group) in groups {
                let bindings = try (group.morphTargetBinds ?? []).map { binding in
                    guard (0...1).contains(binding.weight) else { throw VRMDecodeError.malformed("表情权重") }
                    return VRMDocument.Expression.Binding(node: binding.node, mesh: nil, target: binding.index, weight: binding.weight)
                }
                if !bindings.isEmpty { expressions[name] = .init(binary: group.isBinary ?? false, bindings: bindings, overrideLookAt: group.overrideLookAt) }
            }
            return Avatar(version: .modern, name: modern.meta?.name,
                          humanoid: modern.humanoid.humanBones.mapValues(\.node), expressions: expressions,
                          lookAt: modern.lookAt?.model())
        }
        if let legacy = extensions?.VRM {
            for group in legacy.blendShapeMaster?.blendShapeGroups ?? [] {
                let preset = group.presetName
                guard let name = preset.flatMap({ !$0.isEmpty && $0.lowercased() != "unknown" ? $0 : nil }) ?? group.name,
                      !name.isEmpty else { continue }
                let bindings = try (group.binds ?? []).map { binding in
                    guard (0...100).contains(binding.weight) else { throw VRMDecodeError.malformed("表情权重") }
                    return VRMDocument.Expression.Binding(node: nil, mesh: binding.mesh, target: binding.index, weight: binding.weight / 100)
                }
                if !bindings.isEmpty { expressions[name] = .init(binary: group.isBinary ?? false, bindings: bindings, overrideLookAt: .none) }
            }
            var bones: [String: Int] = [:]
            for bone in legacy.humanoid.humanBones { bones[bone.bone] = bone.node }
            return Avatar(version: .legacy, name: legacy.meta?.title, humanoid: bones, expressions: expressions,
                          lookAt: legacy.firstPerson?.model())
        }
        throw VRMDecodeError.malformed("VRM扩展")
    }
}

private struct VRMGeometryReader {
    enum Component: Int {
        case byte = 5121, short = 5123, word = 5125, float = 5126

        var size: Int {
            switch self {
            case .byte: 1
            case .short: 2
            case .word, .float: 4
            }
        }

        func unsigned(from raw: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
            switch self {
            case .byte: UInt32(raw[offset])
            case .short: UInt32(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
            case .word, .float: raw.u32(offset)
            }
        }

        func floating(from raw: UnsafeRawBufferPointer, at offset: Int) -> Float {
            let bits = unsigned(from: raw, at: offset)
            switch self {
            case .float: return Float(bitPattern: bits)
            case .byte: return Float(bits) / 255
            case .short: return Float(bits) / 65_535
            case .word: return Float(bits) / Float(UInt32.max)
            }
        }
    }

    struct Storage {
        let start: Int
        let stride: Int
        let component: Component
        let raw: UnsafeRawBufferPointer

        func unsigned(_ row: Int, _ column: Int = 0) -> UInt32 {
            component.unsigned(from: raw, at: start + row * stride + column * component.size)
        }

        func floating(_ row: Int, _ column: Int) -> Float {
            component.floating(from: raw, at: start + row * stride + column * component.size)
        }

        func vector4(_ row: Int, offset: Int = 0) -> SIMD4<Float> {
            SIMD4(floating(row, offset), floating(row, offset + 1), floating(row, offset + 2), floating(row, offset + 3))
        }
    }

    let source: VRMSource
    let binary: UnsafeRawBufferPointer
    private let external: GLTFExternalResources?
    private var expandedBytes = 0
    private var materials: [Int: PhotoMaterial] = [:]
    private var images: [Int: PhotoTextureImage] = [:]

    init(source: VRMSource, binary: UnsafeRawBufferPointer) throws {
        self.source = source
        external = nil
        if let firstBuffer = source.buffers?.first, firstBuffer.uri == nil {
            let size = firstBuffer.byteLength
            guard size >= 0, size <= binary.count, binary.count - size <= 3 else {
                throw VRMDecodeError.malformed("GLB缓冲区长度")
            }
            self.binary = UnsafeRawBufferPointer(rebasing: binary[..<size])
        } else {
            self.binary = binary
        }
    }

    init(source: VRMSource, external: GLTFExternalResources) {
        self.source = source
        self.external = external
        binary = UnsafeRawBufferPointer(start: nil, count: 0)
    }

    mutating func animationTimes(_ accessor: Int) throws -> [Float] {
        try values(accessor, type: "SCALAR", width: 1, allowed: [.float], zero: Float(0)) { data, row in
            data.floating(row, 0)
        }
    }

    mutating func animationQuaternions(_ accessor: Int) throws -> [SIMD4<Float>] {
        try values(accessor, type: "VEC4", width: 4, allowed: [.float], zero: SIMD4<Float>.zero) { data, row in
            data.vector4(row)
        }
    }

    mutating func primitive(_ primitive: VRMSource.Primitive) throws -> VRMDocument.Primitive {
        guard (primitive.mode ?? 4) == 4 else { throw VRMDecodeError.unsupported("非三角形网格") }
        guard primitive.extensions?.KHR_draco_mesh_compression == nil else { throw VRMDecodeError.unsupported("Draco压缩网格") }
        guard let position = primitive.attributes["POSITION"] else { throw VRMDecodeError.malformed("网格顶点") }
        let positions = try vector3(position)
        let indices: [UInt32]
        if let accessor = primitive.indices {
            indices = try values(accessor, type: "SCALAR", width: 1, allowed: [.byte, .short, .word], zero: UInt32(0)) {
                $0.unsigned($1)
            }
        } else {
            try charge(count: positions.count, byteStride: MemoryLayout<UInt32>.stride)
            indices = positions.indices.map(UInt32.init)
        }
        guard indices.count >= 3, indices.count.isMultiple(of: 3),
              indices.allSatisfy({ Int($0) < positions.count }) else { throw VRMDecodeError.malformed("三角形顶点索引") }
        let morphs = try (primitive.targets ?? []).map { attributes -> [SIMD3<Float>]? in
            guard let index = attributes["POSITION"] else { return nil }
            let delta = try vector3(index)
            guard delta.count == positions.count else { throw VRMDecodeError.malformed("表情变形顶点数量") }
            return delta
        }
        let jointSets = try influences(primitive.attributes, vertexCount: positions.count)
        let material = try material(primitive.material)
        let texcoords = try textureCoordinates(primitive.attributes, vertexCount: positions.count)
        let colors = try primitive.attributes["COLOR_0"].map { try vertexColors($0, vertexCount: positions.count) }
        let normals = try primitive.attributes["NORMAL"].map { try vector3($0) }
        guard normals.map({ $0.count == positions.count }) != false else { throw VRMDecodeError.malformed("顶点法线数量") }
        // Tangents matter only to a normal map. Malformed ones fall back to tangents derived from the UVs.
        let tangents = material?.normalMap == nil || normals == nil ? nil : primitive.attributes["TANGENT"].flatMap {
            try? values($0, type: "VEC4", width: 4, allowed: [.float], zero: SIMD4<Float>.zero) { data, row in data.vector4(row) }
        }.flatMap { $0.count == positions.count && $0.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite } ? $0 : nil }
        return VRMDocument.Primitive(positions: positions, indices: indices, morphs: morphs,
                                     jointSets: jointSets, color: color(material?.baseColorFactor), material: material,
                                     texcoords: texcoords, vertexColors: colors, normals: normals, tangents: tangents)
    }

    mutating func skin(_ skin: VRMSource.Skin) throws -> VRMDocument.Skin {
        guard !skin.joints.isEmpty, Set(skin.joints).count == skin.joints.count,
              skin.joints.allSatisfy(source.nodes.indices.contains) else { throw VRMDecodeError.malformed("蒙皮关节") }
        let matrices: [simd_float4x4]
        if let accessor = skin.inverseBindMatrices {
            matrices = try values(accessor, type: "MAT4", width: 16, allowed: [.float], zero: simd_float4x4()) { available, row in
                simd_float4x4(columns: (available.vector4(row), available.vector4(row, offset: 4),
                                       available.vector4(row, offset: 8), available.vector4(row, offset: 12)))
            }
            guard matrices.count == skin.joints.count, matrices.allSatisfy({ matrix in
                let (a, b, c, d) = matrix.columns
                return [a, b, c, d].allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite }
            }) else { throw VRMDecodeError.malformed("逆绑定矩阵") }
        } else {
            try charge(count: skin.joints.count, byteStride: MemoryLayout<simd_float4x4>.stride)
            matrices = Array(repeating: matrix_identity_float4x4, count: skin.joints.count)
        }
        return VRMDocument.Skin(joints: skin.joints, inverseBind: matrices)
    }

    private mutating func vector3(_ index: Int) throws -> [SIMD3<Float>] {
        let vectors = try values(index, type: "VEC3", width: 3, allowed: [.float], zero: SIMD3<Float>.zero) { available, row in
            SIMD3(available.floating(row, 0), available.floating(row, 1), available.floating(row, 2))
        }
        guard vectors.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else {
            throw VRMDecodeError.malformed("顶点坐标")
        }
        return vectors
    }

    private mutating func influences(_ attributes: [String: Int], vertexCount: Int) throws -> [VRMDocument.JointSet] {
        let joints = attributes.keys.filter { $0.hasPrefix("JOINTS_") }.sorted()
        guard joints.count == attributes.keys.filter({ $0.hasPrefix("WEIGHTS_") }).count else {
            throw VRMDecodeError.malformed("关节及权重配对")
        }
        return try joints.map { key in
            let suffix = key.dropFirst("JOINTS_".count)
            guard let layer = Int(suffix), layer >= 0, let jointAccessor = attributes[key],
                  let weightAccessor = attributes["WEIGHTS_" + suffix] else {
                throw VRMDecodeError.malformed("关节及权重配对")
            }
            let joints = try values(jointAccessor, type: "VEC4", width: 4, allowed: [.byte, .short], zero: SIMD4<Int>.zero) { available, row in
                SIMD4(Int(available.unsigned(row, 0)), Int(available.unsigned(row, 1)),
                      Int(available.unsigned(row, 2)), Int(available.unsigned(row, 3)))
            }
            let weights = try values(weightAccessor, type: "VEC4", width: 4, allowed: [.byte, .short, .float],
                                     zero: SIMD4<Float>.zero, normalizeIntegers: true) { available, row in
                available.vector4(row)
            }
            guard joints.count == vertexCount, weights.count == vertexCount,
                  weights.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) && (0...1).contains($0.z) && (0...1).contains($0.w) }) else {
                throw VRMDecodeError.malformed("关节及权重数据")
            }
            return VRMDocument.JointSet(joints: joints, weights: weights)
        }
    }

    private mutating func textureCoordinates(_ attributes: [String: Int], vertexCount: Int) throws -> [Int: [SIMD2<Float>]] {
        var result: [Int: [SIMD2<Float>]] = [:]
        for key in attributes.keys.filter({ $0.hasPrefix("TEXCOORD_") }).sorted() {
            guard let set = Int(key.dropFirst("TEXCOORD_".count)), set >= 0, result[set] == nil,
                  let index = attributes[key] else { throw VRMDecodeError.malformed("纹理坐标编号") }
            let coordinates = try values(index, type: "VEC2", width: 2, allowed: [.byte, .short, .float],
                                         zero: SIMD2<Float>.zero, normalizeIntegers: true) { data, row in
                SIMD2(data.floating(row, 0), data.floating(row, 1))
            }
            guard coordinates.count == vertexCount, coordinates.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
                throw VRMDecodeError.malformed("顶点纹理坐标")
            }
            result[set] = coordinates
        }
        return result
    }

    private mutating func vertexColors(_ index: Int, vertexCount: Int) throws -> [SIMD4<Float>] {
        guard let accessors = source.accessors, accessors.indices.contains(index) else {
            throw VRMDecodeError.malformed("顶点颜色索引")
        }
        let type = accessors[index].type
        guard type == "VEC3" || type == "VEC4" else { throw VRMDecodeError.malformed("顶点颜色格式") }
        let width = type == "VEC3" ? 3 : 4
        let defaultAlpha: Float = width == 3 ? 1 : 0
        let colors = try values(index, type: type, width: width, allowed: [.byte, .short, .float],
                                zero: SIMD4<Float>(0, 0, 0, defaultAlpha), normalizeIntegers: true) { data, row in
            SIMD4(data.floating(row, 0), data.floating(row, 1), data.floating(row, 2),
                  width == 3 ? 1 : data.floating(row, 3))
        }
        guard colors.count == vertexCount, colors.allSatisfy({ color in
            color.indices.allSatisfy { (0...1).contains(color[$0]) }
        }) else { throw VRMDecodeError.malformed("顶点颜色数据") }
        return colors
    }

    private mutating func material(_ index: Int?) throws -> PhotoMaterial? {
        guard let index else { return nil }
        if let cached = materials[index] { return cached }
        guard let definitions = source.materials, definitions.indices.contains(index) else {
            throw VRMDecodeError.malformed("网格材质索引")
        }
        let definition = definitions[index]
        let components = definition.pbrMetallicRoughness?.baseColorFactor ?? [1, 1, 1, 1]
        guard components.count == 4, components.allSatisfy({ (0...1).contains($0) }) else {
            throw VRMDecodeError.malformed("材质基础颜色")
        }
        let mode: PhotoMaterial.AlphaMode
        switch definition.alphaMode ?? "OPAQUE" {
        case "OPAQUE": mode = .opaque
        case "MASK": mode = .mask
        case "BLEND": mode = .blend
        default: throw VRMDecodeError.malformed("材质透明模式")
        }
        let cutoff = definition.alphaCutoff ?? 0.5
        guard cutoff.isFinite, cutoff >= 0 else { throw VRMDecodeError.malformed("透明裁切阈值") }
        var baseColorTexture = try texture(definition.pbrMetallicRoughness?.baseColorTexture)
        let modernToon = try definition.extensions?.VRMC_materials_mtoon.map { properties -> PhotoMaterial.Toon in
            let shade = properties.shadeColorFactor ?? [0, 0, 0]
            let shift = properties.shadingShiftFactor ?? 0
            let toony = properties.shadingToonyFactor ?? 0.9
            guard shade.count == 3, shade.allSatisfy({ (0...1).contains($0) }),
                  (-1...1).contains(shift), (0...1).contains(toony) else {
                throw VRMDecodeError.malformed("MToon明暗颜色或参数")
            }
            let giEqualization = properties.giEqualizationFactor.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } ?? 0.9
            var toon = try PhotoMaterial.Toon(shadeColorFactor: SIMD3(shade[0], shade[1], shade[2]),
                                              shadeTexture: texture(properties.shadeMultiplyTexture), shift: shift, toony: toony,
                                              giEqualization: giEqualization)
            if let reference = properties.shadingShiftTexture, (reference.scale ?? 1).isFinite,
               let map = try? texture(.init(index: reference.index, texCoord: reference.texCoord, extensions: reference.extensions)) {
                toon.shadingMap = .init(texture: map, mode: .shift, strength: reference.scale ?? 1)
            }
            toon.matcap = modernMatCap(properties)
            toon.rim = modernRim(properties, hasMatcap: toon.matcap != nil)
            let speed = SIMD3(properties.uvAnimationScrollXSpeedFactor ?? 0,
                              properties.uvAnimationScrollYSpeedFactor ?? 0,
                              properties.uvAnimationRotationSpeedFactor ?? 0)
            if speed != .zero, speed.indices.allSatisfy({ speed[$0].isFinite }) {
                toon.uvAnimation = .init(speed: speed, mask: try? texture(properties.uvAnimationMaskTexture), legacy: false)
            }
            if mode == .blend, properties.transparentWithZWrite == true {
                // MToon 1.0 draws these after MASK, from Unity queue 2501 plus an offset of 0 to 9.
                toon.writesTransparentDepth = true
                toon.transparentRenderQueue = 2501 + min(9, max(0, properties.renderQueueOffsetNumber ?? 0))
            }
            return toon
        }
        let legacy = modernToon == nil ? legacyMToon(at: index) : nil
        let legacyTransform = legacy.flatMap(legacyTextureTransform)
        if baseColorTexture == nil, let index = legacy?.textureProperties?["_MainTex"] {
            baseColorTexture = try? texture(.init(index: index, texCoord: 0))
        }
        baseColorTexture = applyingLegacyTransform(baseColorTexture, legacyTransform)
        let toon = modernToon ?? legacy.flatMap { legacyToon($0, baseTexture: baseColorTexture, alphaMode: mode, uvTransform: legacyTransform) }
        var emission: PhotoMaterial.Emission?
        if let legacy {
            emission = legacyEmission(legacy, uvTransform: legacyTransform)
        } else if let color = definition.emissiveFactor, color.count == 3,
                  color.allSatisfy({ (0...1).contains($0) }), color.contains(where: { $0 > 0 }) {
            emission = .init(factor: SIMD3(color[0], color[1], color[2]) * (definition.extensions?.emissiveScale ?? 1),
                             texture: try texture(definition.emissiveTexture))
        }
        var outline: PhotoMaterial.Outline?
        if let modern = definition.extensions?.VRMC_materials_mtoon {
            outline = modernOutline(modern)
        } else if let legacy {
            outline = legacyOutline(legacy, uvTransform: legacyTransform)
        }
        var result = PhotoMaterial(baseColorFactor: SIMD4(components[0], components[1], components[2], components[3]),
                                   baseColorTexture: baseColorTexture, alphaMode: mode, alphaCutoff: cutoff,
                                   doubleSided: definition.doubleSided ?? false, toon: toon, emission: emission,
                                   outline: outline)
        result.normalMap = normalMap(definition, legacy: legacy, uvTransform: legacyTransform)
        materials[index] = result
        return result
    }

    /// glTF `normalTexture` with its `scale`. MToon 0.x keeps its own `_BumpMap` and `_BumpScale`, read with the
    /// main texture coordinates, and UniVRM also writes the glTF field. A broken reference only loses the bumps.
    private mutating func normalMap(_ definition: VRMSource.Material,
                                    legacy: VRMSource.Extensions.Legacy.MaterialProperties?,
                                    uvTransform: PhotoTextureTransform?) -> PhotoMaterial.NormalMap? {
        let map: PhotoTexture?
        let scale: Float
        if let bump = legacy?.textureProperties?["_BumpMap"] {
            map = try? texture(.init(index: bump, texCoord: 0))
            scale = legacy?.floatProperties?["_BumpScale"] ?? 1
        } else if let reference = definition.normalTexture {
            map = try? texture(.init(index: reference.index, texCoord: reference.texCoord, extensions: reference.extensions))
            scale = reference.scale ?? 1
        } else {
            return nil
        }
        guard let map = applyingLegacyTransform(map, uvTransform), scale.isFinite else { return nil }
        return .init(texture: map, scale: scale)
    }

    /// The MToon 0.x properties of a material, when the file is VRM 0.x and the material uses MToon.
    private func legacyMToon(at index: Int) -> VRMSource.Extensions.Legacy.MaterialProperties? {
        guard source.extensions?.VRMC_vrm == nil,
              let materials = source.extensions?.VRM?.materialProperties, materials.indices.contains(index),
              let properties = materials[index], properties.shader == "VRM/MToon" else { return nil }
        return properties
    }

    /// UniVRM stores `[offsetX, offsetY, scaleX, scaleY]` in `vectorProperties._MainTex`.
    /// `_MainTex_ST` describes the same Unity transform in scale-first order.
    private func legacyTextureTransform(_ properties: VRMSource.Extensions.Legacy.MaterialProperties) -> PhotoTextureTransform? {
        let offset: SIMD2<Float>, scale: SIMD2<Float>
        if let st = properties.vectorProperties?["_MainTex_ST"], st.count == 4, st.allSatisfy(\.isFinite) {
            offset = SIMD2(st[2], st[3])
            scale = SIMD2(st[0], st[1])
        } else if let values = properties.vectorProperties?["_MainTex"], values.count == 4, values.allSatisfy(\.isFinite) {
            offset = SIMD2(values[0], values[1])
            scale = SIMD2(values[2], values[3])
        } else {
            return nil
        }
        let flippedY = 1 - offset.y - scale.y
        guard flippedY.isFinite else { return nil }
        let transform = PhotoTextureTransform(offset: SIMD2(offset.x, flippedY), rotation: 0, scale: scale)
        return transform == .identity ? nil : transform
    }

    private func applyingLegacyTransform(_ texture: PhotoTexture?, _ transform: PhotoTextureTransform?) -> PhotoTexture? {
        guard var texture, let transform, texture.transform == .identity else { return texture }
        texture.transform = transform
        return texture
    }

    private mutating func modernOutline(_ properties: VRMSource.Material.Extensions.Toon) -> PhotoMaterial.Outline? {
        let factor = properties.outlineWidthFactor ?? 0
        guard factor.isFinite, factor > 0 else { return nil }
        let width: PhotoMaterial.Outline.Width
        switch properties.outlineWidthMode ?? "none" {
        case "worldCoordinates": width = .world(factor)
        case "screenCoordinates": width = .screen(factor, scaledMaxDistance: nil)
        default: return nil
        }
        let color = properties.outlineColorFactor ?? [0, 0, 0]
        let mix = properties.outlineLightingMixFactor ?? 1
        guard color.count == 3, color.allSatisfy({ $0.isFinite && $0 >= 0 }), mix.isFinite else { return nil }
        // VRM 1.0 multiplies the width by the texture's green channel.
        let mask = properties.outlineWidthMultiplyTexture.flatMap { try? texture($0) }
        return .init(width: width, widthTexture: mask, widthChannel: 1,
                     color: SIMD3(color[0], color[1], color[2]), lightingMix: min(1, max(0, mix)))
    }

    private mutating func legacyOutline(_ properties: VRMSource.Extensions.Legacy.MaterialProperties,
                                        uvTransform: PhotoTextureTransform?) -> PhotoMaterial.Outline? {
        let floats = properties.floatProperties ?? [:]
        let value = floats["_OutlineWidth"] ?? 0.5
        guard value.isFinite, value > 0 else { return nil }
        let width: PhotoMaterial.Outline.Width
        switch floats["_OutlineWidthMode"] ?? 0 {
        case 1:
            // Centimetres along the normal.
            width = .world(value * 0.01)
        case 2:
            // The 0.x shader offsets clip space by 0.01 × width, which is half that fraction of the screen height,
            // and stops widening the outline beyond the scaled maximum distance.
            let limit = floats["_OutlineScaledMaxDistance"] ?? 1
            width = .screen(value * 0.005, scaledMaxDistance: limit.isFinite && limit > 0 ? limit : 1)
        default:
            return nil
        }
        let color = properties.vectorProperties?["_OutlineColor"] ?? [0, 0, 0, 1]
        guard color.count >= 3, color.prefix(3).allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        // 0.x colors are stored in sRGB, as with _ShadeColor. Fixed color mode ignores lighting.
        let linear = SIMD3((0..<3).map { Float(PhotoLighting.linear(Double(color[$0]))) })
        let mix = floats["_OutlineColorMode"] == 1 ? floats["_OutlineLightingMix"] ?? 1 : 0
        guard mix.isFinite else { return nil }
        // The 0.x shader reads the red channel of the width texture with the main texture coordinates.
        let mask = properties.textureProperties?["_OutlineWidthTexture"].flatMap {
            try? texture(.init(index: $0, texCoord: 0))
        }
        return .init(width: width, widthTexture: applyingLegacyTransform(mask, uvTransform), widthChannel: 0,
                     color: linear, lightingMix: min(1, max(0, mix)))
    }

    /// VRM 1.0 `matcapTexture` times `matcapFactor`. A black factor adds nothing.
    private mutating func modernMatCap(_ properties: VRMSource.Material.Extensions.Toon) -> PhotoMaterial.MatCap? {
        let factor = properties.matcapFactor ?? [1, 1, 1]
        guard factor.count == 3, factor.allSatisfy({ $0.isFinite && $0 >= 0 }), factor.contains(where: { $0 > 0 }),
              var map = properties.matcapTexture.flatMap({ try? texture($0) }) else { return nil }
        // The MatCap is read by view-space normal, not by a mesh UV, so a UV transform has nothing to act on.
        map.transform = .identity
        return .init(texture: map, factor: SIMD3(factor[0], factor[1], factor[2]), uvScale: 0.495)
    }

    /// VRM 1.0 parametric rim. Its mask and lighting mix also apply to the MatCap, so a MatCap alone keeps it.
    private mutating func modernRim(_ properties: VRMSource.Material.Extensions.Toon, hasMatcap: Bool) -> PhotoMaterial.Rim? {
        let color = properties.parametricRimColorFactor ?? [0, 0, 0]
        let power = properties.parametricRimFresnelPowerFactor ?? 5
        let lift = properties.parametricRimLiftFactor ?? 0
        let mix = properties.rimLightingMixFactor ?? 1
        guard color.count == 3, color.allSatisfy({ $0.isFinite && $0 >= 0 }), power.isFinite, lift.isFinite, mix.isFinite,
              hasMatcap || color.contains(where: { $0 > 0 }) else { return nil }
        let mask = properties.rimMultiplyTexture.flatMap { try? texture($0) }
        return .init(color: SIMD3(color[0], color[1], color[2]), fresnelPower: power, lift: lift, texture: mask,
                     lightingMix: min(1, max(0, mix)), includesMatcap: true)
    }

    /// MToon 0.x `_RimColor` (sRGB, as UniVRM migrates it), `_RimTexture`, `_RimFresnelPower`, `_RimLift` and
    /// `_RimLightingMix`. The 0.x shader adds `_SphereAdd` outside the rim, unmasked and unlit.
    private mutating func legacyRim(_ properties: VRMSource.Extensions.Legacy.MaterialProperties,
                                    uvTransform: PhotoTextureTransform?) -> PhotoMaterial.Rim? {
        let color = properties.vectorProperties?["_RimColor"] ?? [0, 0, 0, 1]
        let floats = properties.floatProperties ?? [:]
        let power = floats["_RimFresnelPower"] ?? 1
        let lift = floats["_RimLift"] ?? 0
        let mix = floats["_RimLightingMix"] ?? 0
        guard color.count >= 3, color.prefix(3).allSatisfy({ $0.isFinite && $0 >= 0 }), color.prefix(3).contains(where: { $0 > 0 }),
              power.isFinite, lift.isFinite, mix.isFinite else { return nil }
        let linear = SIMD3((0..<3).map { Float(PhotoLighting.linear(Double(color[$0]))) })
        let mask = properties.textureProperties?["_RimTexture"].flatMap { try? texture(.init(index: $0, texCoord: 0)) }
        return .init(color: linear, fresnelPower: power, lift: lift, texture: applyingLegacyTransform(mask, uvTransform),
                     lightingMix: min(1, max(0, mix)), includesMatcap: false)
    }

    /// MToon 0.x emission, used as VRM 1.0 uses emissiveFactor and emissiveTexture.
    private mutating func legacyEmission(_ properties: VRMSource.Extensions.Legacy.MaterialProperties,
                                         uvTransform: PhotoTextureTransform?) -> PhotoMaterial.Emission? {
        // UniVRM reads the HDR _EmissionColor as linear when it migrates 0.x MToon to 1.0 emissiveFactor.
        let color = properties.vectorProperties?["_EmissionColor"] ?? [0, 0, 0, 1]
        guard color.count >= 3, color.prefix(3).allSatisfy({ $0.isFinite && $0 >= 0 }),
              color.prefix(3).contains(where: { $0 > 0 }) else { return nil }
        let map = properties.textureProperties?["_EmissionMap"].flatMap { try? texture(.init(index: $0, texCoord: 0)) }
        return .init(factor: SIMD3(color[0], color[1], color[2]), texture: applyingLegacyTransform(map, uvTransform))
    }

    private mutating func legacyToon(_ properties: VRMSource.Extensions.Legacy.MaterialProperties,
                                     baseTexture: PhotoTexture?, alphaMode: PhotoMaterial.AlphaMode,
                                     uvTransform: PhotoTextureTransform?) -> PhotoMaterial.Toon? {
        let shade = properties.vectorProperties?["_ShadeColor"] ?? [0.97, 0.81, 0.86, 1]
        let shadeLimit = properties.floatProperties?["_ShadeShift"] ?? 0
        let legacyToony = properties.floatProperties?["_ShadeToony"] ?? 0.9
        guard shade.count == 4, shade.prefix(3).allSatisfy({ (0...1).contains($0) }),
              (-1...1).contains(shadeLimit), (0...1).contains(legacyToony) else { return nil }

        // UniVRM migrates the 0.x shade and lit bounds to a midpoint shift and a transition width.
        let litLimit = 1 + (shadeLimit - 1) * legacyToony
        let tint = SIMD3(Float(PhotoLighting.linear(Double(shade[0]))),
                         Float(PhotoLighting.linear(Double(shade[1]))),
                         Float(PhotoLighting.linear(Double(shade[2]))))
        let shadeIndex = properties.textureProperties?["_ShadeTexture"]
        let shadeTexture = applyingLegacyTransform(try? texture(shadeIndex.map { .init(index: $0, texCoord: 0) }), uvTransform)
        let sphereIndex = properties.textureProperties?["_SphereAdd"]
        let sphereTexture = try? texture(sphereIndex.map { .init(index: $0, texCoord: 0) })
        let floats = properties.floatProperties ?? [:]
        let gradeRate = floats["_ShadingGradeRate"].flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } ?? 1
        let gradeMap: PhotoMaterial.Toon.ShadingMap?
        if gradeRate > 0, let index = properties.textureProperties?["_ShadingGradeTexture"],
           let map = applyingLegacyTransform(try? texture(.init(index: index, texCoord: 0)), uvTransform) {
            gradeMap = .init(texture: map, mode: .legacyGrade, strength: gradeRate)
        } else {
            gradeMap = nil
        }
        let indirectIntensity = floats["_IndirectLightIntensity"] ?? 0.1
        let giEqualization = indirectIntensity.isFinite ? min(1, max(0, 1 - indirectIntensity)) : 0.9
        let rawAttenuation = floats["_LightColorAttenuation"] ?? 0
        let lightColorAttenuation = rawAttenuation.isFinite ? min(1, max(0, rawAttenuation)) : 0
        let writesDepth = alphaMode == .blend && floats["_BlendMode"] == 3
            && floats["_ZWrite"] == 1
        let uvSpeed = SIMD3(floats["_UvAnimScrollX"] ?? 0, -(floats["_UvAnimScrollY"] ?? 0),
                            (floats["_UvAnimRotation"] ?? 0) * (2 * Float.pi))
        var uvAnimation: PhotoMaterial.Toon.UVAnimation?
        if uvSpeed != .zero, uvSpeed.indices.allSatisfy({ uvSpeed[$0].isFinite }) {
            let maskReference = properties.textureProperties?["_UvAnimMaskTexture"].map { VRMSource.TextureReference(index: $0, texCoord: 0) }
            let mask = applyingLegacyTransform(try? texture(maskReference), uvTransform)
            uvAnimation = .init(speed: uvSpeed, mask: mask, legacy: true)
        }
        return PhotoMaterial.Toon(shadeColorFactor: tint, shadeTexture: shadeTexture ?? baseTexture,
                                  shift: -(shadeLimit + litLimit) / 2, shadingMap: gradeMap,
                                  toony: 1 - (litLimit - shadeLimit) / 2,
                                  giEqualization: giEqualization, lightColorAttenuation: lightColorAttenuation,
                                  matcap: sphereTexture.map { .init(texture: $0) },
                                  rim: legacyRim(properties, uvTransform: uvTransform),
                                  writesTransparentDepth: writesDepth,
                                  transparentRenderQueue: properties.renderQueue.flatMap { $0 >= 0 ? $0 : nil },
                                  uvAnimation: uvAnimation)
    }

    private mutating func texture(_ reference: VRMSource.TextureReference?) throws -> PhotoTexture? {
        guard let reference else { return nil }
        guard let textures = source.textures, textures.indices.contains(reference.index), (reference.texCoord ?? 0) >= 0 else {
            throw VRMDecodeError.malformed("材质纹理引用")
        }
        let definition = textures[reference.index]
        let sampler: VRMSource.Sampler?
        if let index = definition.sampler {
            guard let samplers = source.samplers, samplers.indices.contains(index) else {
                throw VRMDecodeError.malformed("纹理采样器索引")
            }
            sampler = samplers[index]
        } else {
            sampler = nil
        }
        // The shared texture uses a single base-level filter. Keep the authored
        // magnification filter, or the per-level minification filter if absent.
        let magnification = sampler?.magFilter
        let minification = sampler?.minFilter
        guard magnification.map({ [9728, 9729].contains($0) }) != false,
              minification.map({ [9728, 9729, 9984, 9985, 9986, 9987].contains($0) }) != false else {
            throw VRMDecodeError.malformed("纹理采样滤镜")
        }
        let filter: PhotoTexture.Filter = switch magnification ?? minification ?? 9729 {
        case 9728, 9984, 9986: .nearest
        default: .linear
        }
        let wrapS = try wrap(sampler?.wrapS)
        let wrapT = try wrap(sampler?.wrapT)
        guard let index = definition.source, let image = try image(index) else { return nil }
        var texture = PhotoTexture(image: image, texCoord: reference.texCoord ?? 0, wrapS: wrapS, wrapT: wrapT, filter: filter)
        if let transform = reference.extensions?.KHR_texture_transform {
            // The extension's own texCoord wins over the reference's.
            texture.texCoord = transform.texCoord ?? texture.texCoord
            let offset = transform.offset ?? [0, 0], scale = transform.scale ?? [1, 1], rotation = transform.rotation ?? 0
            guard texture.texCoord >= 0, offset.count == 2, scale.count == 2,
                  ([rotation] + offset + scale).allSatisfy(\.isFinite) else {
                throw VRMDecodeError.malformed("纹理变换扩展")
            }
            texture.transform = .init(offset: SIMD2(offset[0], offset[1]), rotation: rotation, scale: SIMD2(scale[0], scale[1]))
        }
        return texture
    }

    private func wrap(_ value: Int?) throws -> PhotoTexture.Wrap {
        switch value ?? 10497 {
        case 33071: .clamped
        case 33648: .mirrored
        case 10497: .repeated
        default: throw VRMDecodeError.malformed("纹理坐标边界模式")
        }
    }

    private mutating func image(_ index: Int) throws -> PhotoTextureImage? {
        if let cached = images[index] { return cached }
        guard let definitions = source.images, definitions.indices.contains(index) else {
            throw VRMDecodeError.malformed("纹理图像索引")
        }
        let definition = definitions[index]
        let data: Data
        if let image = external?.images[index] {
            guard image.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) ||
                  image.starts(with: [0xff, 0xd8, 0xff]) else {
                throw VRMDecodeError.unsupported("glTF纹理图像格式")
            }
            data = image
        } else if let view = definition.bufferView {
            guard definition.uri == nil else { throw VRMDecodeError.malformed("纹理图像有多个来源") }
            guard let mimeType = definition.mimeType else { throw VRMDecodeError.malformed("纹理图像类型") }
            guard ["image/png", "image/jpeg"].contains(mimeType) else { return nil }
            let buffer = try bufferView(view)
            guard buffer.description.byteStride == nil else { throw VRMDecodeError.malformed("纹理图像缓冲区") }
            data = Data(buffer.raw[buffer.start..<(buffer.start + buffer.description.byteLength)])
        } else if let uri = definition.uri, uri.hasPrefix("data:") {
            let segments = uri.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
            guard segments.count == 2 else { throw VRMDecodeError.malformed("内嵌纹理图像") }
            guard ["data:image/png;base64", "data:image/jpeg;base64"].contains(segments[0].lowercased()) else { return nil }
            guard let decoded = Data(base64Encoded: String(segments[1])), !decoded.isEmpty else {
                throw VRMDecodeError.malformed("内嵌纹理图像")
            }
            data = decoded
        } else {
            return nil
        }
        try Task.checkCancellation()
        let decoded = try PhotoTextureImage(data: data) { byteCount in
            try charge(count: byteCount, byteStride: 1)
        }
        images[index] = decoded
        return decoded
    }

    private func color(_ factor: SIMD4<Float>?) -> SIMD4<UInt8> {
        guard let factor else { return SIMD4(162, 169, 185, 255) }
        func srgb(_ x: Double) -> UInt8 {
            let display = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
            return UInt8((display * 255).rounded())
        }
        // Existing consumers of the flat proxy still receive its opaque sRGB tint.
        return SIMD4(srgb(Double(factor.x)), srgb(Double(factor.y)), srgb(Double(factor.z)), 255)
    }

    mutating func charge(count: Int, byteStride: Int) throws {
        // Bound the combined geometry and texture allocations, including sparse
        // accessors whose declared counts need no dense input bytes.
        let maximum = 512 * 1024 * 1024
        guard count <= (maximum - expandedBytes) / byteStride else { throw VRMDecodeError.expansionTooLarge }
        expandedBytes += count * byteStride
    }

    private mutating func values<Element>(
        _ index: Int, type: String, width: Int, allowed: [Component], zero: Element, normalizeIntegers: Bool = false,
        read: (Storage, Int) -> Element
    ) throws -> [Element] {
        try Task.checkCancellation()
        guard let accessors = source.accessors, accessors.indices.contains(index) else { throw VRMDecodeError.malformed("数据访问器索引") }
        let accessor = accessors[index]
        guard accessor.count > 0 else { throw VRMDecodeError.malformed("数据访问器数量") }
        guard accessor.type == type, let component = Component(rawValue: accessor.componentType), allowed.contains(component),
              (accessor.normalized ?? false) == (normalizeIntegers && component != .float) else {
            throw VRMDecodeError.unsupported("网格数据格式")
        }
        try charge(count: accessor.count, byteStride: MemoryLayout<Element>.stride)
        var decoded: [Element]
        if let view = accessor.bufferView {
            let storage = try storage(view, offset: accessor.byteOffset ?? 0, count: accessor.count,
                                      width: width, component: component, packed: false)
            decoded = try (0..<accessor.count).map { row in
                if row.isMultiple(of: 2048) { try Task.checkCancellation() }
                return read(storage, row)
            }
        } else {
            guard (accessor.byteOffset ?? 0) == 0 else { throw VRMDecodeError.malformed("缺少数据视图的访问器偏移") }
            decoded = Array(repeating: zero, count: accessor.count)
        }
        if let sparse = accessor.sparse {
            guard sparse.count > 0, sparse.count <= accessor.count,
                  let indexType = Component(rawValue: sparse.indices.componentType), indexType != .float else {
                throw VRMDecodeError.malformed("稀疏访问器索引")
            }
            let rows = try storage(sparse.indices.bufferView, offset: sparse.indices.byteOffset ?? 0, count: sparse.count,
                                   width: 1, component: indexType, packed: true)
            let updates = try storage(sparse.values.bufferView, offset: sparse.values.byteOffset ?? 0, count: sparse.count,
                                      width: width, component: component, packed: true)
            var previous = -1
            for record in 0..<sparse.count {
                if record.isMultiple(of: 2048) { try Task.checkCancellation() }
                let row = Int(rows.unsigned(record))
                guard row > previous, row < decoded.count else { throw VRMDecodeError.malformed("稀疏访问器索引顺序或范围") }
                decoded[row] = read(updates, record)
                previous = row
            }
        }
        return decoded
    }

    private func bufferView(_ index: Int) throws -> (description: VRMSource.BufferView, start: Int, raw: UnsafeRawBufferPointer) {
        guard let views = source.bufferViews, views.indices.contains(index) else { throw VRMDecodeError.malformed("缓冲区视图索引") }
        let view = views[index]
        guard let buffers = source.buffers, buffers.indices.contains(view.buffer) else { throw VRMDecodeError.malformed("缓冲区索引") }
        let raw: UnsafeRawBufferPointer
        if let external {
            let bytes = external.buffers[view.buffer]
            raw = UnsafeRawBufferPointer(start: bytes.bytes, count: buffers[view.buffer].byteLength)
        } else {
            guard view.buffer == 0, buffers[0].uri == nil else { throw VRMDecodeError.unsupported("外部缓冲区") }
            raw = binary
        }
        guard view.extensions?.EXT_meshopt_compression == nil else { throw VRMDecodeError.unsupported("Meshopt压缩缓冲区") }
        let start = view.byteOffset ?? 0
        guard start >= 0, start <= raw.count, view.byteLength > 0, view.byteLength <= raw.count - start else {
            throw VRMDecodeError.malformed("缓冲区字节范围")
        }
        return (view, start, raw)
    }

    private func storage(_ index: Int, offset: Int, count: Int, width: Int, component: Component, packed: Bool) throws -> Storage {
        let (view, start, raw) = try bufferView(index)
        let rowBytes = width * component.size
        let stride = view.byteStride ?? rowBytes
        guard offset >= 0, offset <= view.byteLength, rowBytes <= view.byteLength - offset, stride >= rowBytes,
              count - 1 <= (view.byteLength - offset - rowBytes) / stride,
              view.byteStride.map({ !packed && (4...252).contains($0) && $0.isMultiple(of: 4) }) != false else {
            throw VRMDecodeError.malformed("访问器字节范围")
        }
        return Storage(start: start + offset, stride: stride, component: component, raw: raw)
    }
}
