import Foundation
import Observation
import simd

struct VRMAvatar: Sendable {
    struct Edit: Equatable, Sendable {
        var angles: [String: SIMD3<Float>] = [:]
        var expressions: [String: Float] = [:]
    }

    private struct Part: Sendable {
        let mesh: PhotoMesh
        let color: SIMD4<UInt8>
    }

    enum LoadError: LocalizedError {
        case extensionRequired, invalidSkin, noGeometry, invalidGeometry

        var errorDescription: String? {
            switch self {
            case .extensionRequired: "请选择本地VRM文件。"
            case .invalidSkin: "此VRM的骨骼与蒙皮数据不完整。"
            case .noGeometry: "此VRM没有可用于摄影的三角面。"
            case .invalidGeometry: "此VRM的变形网格含有无效坐标。"
            }
        }
    }

    let name: String
    let size: SIMD3<Float>
    let triangleCount: Int
    var version: VRMDocument.Version { document.version }
    var bones: [String] { document.humanoid.keys.sorted() }
    var expressions: [String] { document.expressions.keys.filter { document.expressions[$0]?.bindings.isEmpty == false }.sorted() }
    private let document: VRMDocument
    private let center: SIMD3<Float>
    private let rest: [Part]

    static func load(from url: URL) throws -> Self {
        let filename = url.lastPathComponent.lowercased()
        guard url.isFileURL, filename.hasSuffix(".vrm") || filename.hasSuffix(".vrm.glb") else { throw LoadError.extensionRequired }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }

        let document = try VRMDocument(data: Data(contentsOf: url, options: .mappedIfSafe))
        let rest = try deform(document, edit: Edit())
        var low = SIMD3<Float>(repeating: .infinity)
        var high = SIMD3<Float>(repeating: -.infinity)
        for part in rest {
            low = part.mesh.positions.reduce(low, simd_min)
            high = part.mesh.positions.reduce(high, simd_max)
        }
        let size = high - low
        guard !rest.isEmpty, simd_reduce_max(size) > 0, size.indices.allSatisfy({ size[$0].isFinite }) else {
            throw LoadError.noGeometry
        }
        let stem = url.deletingPathExtension()
        let defaultName = filename.hasSuffix(".vrm.glb") ? stem.deletingPathExtension().lastPathComponent : stem.lastPathComponent
        let name = document.name.flatMap { $0.isEmpty ? nil : $0 } ?? defaultName
        return Self(name: name, size: size, triangleCount: rest.reduce(0) { $0 + $1.mesh.indices.count / 3 },
                    document: document, center: low + size / 2, rest: rest)
    }

    func photoObjects(edit: Edit, position: SIMD3<Float>, heading: Float, objectID: UUID) throws -> [PhotoObject] {
        let parts = edit == Edit() ? rest : try Self.deform(document, edit: edit)
        let orientation = simd_quatf(angle: heading * (.pi / 180), axis: [0, 1, 0])
        return try parts.map { part in
            try Task.checkCancellation()
            let mesh = PhotoMesh(positions: part.mesh.positions.map { $0 - center }, indices: part.mesh.indices)
            return PhotoObject(mesh: mesh, position: position, size: [1, 1, 1], orientation: orientation,
                               color: part.color, objectID: objectID)
        }
    }

    private static func deform(_ document: VRMDocument, edit: Edit) throws -> [Part] {
        var world = [simd_float4x4?](repeating: nil, count: document.nodes.count)
        let rotations = Dictionary(edit.angles.keys.sorted().compactMap { bone -> (Int, SIMD3<Float>)? in
            guard let node = document.humanoid[bone], let angle = edit.angles[bone] else { return nil }
            return (node, angle)
        }, uniquingKeysWith: { _, last in last })

        // VRM files are Y-up and use metres. Legacy avatars face -Z.
        let axes = document.version == .legacy
            ? simd_float4x4(diagonal: [-1, 1, -1, 1]) : matrix_identity_float4x4
        var stack = document.sceneRoots.reversed().map { ($0, axes) }
        var meshNodes = [Int]()
        while let (index, parent) = stack.popLast() {
            try Task.checkCancellation()
            guard world[index] == nil else { throw LoadError.invalidSkin }
            let node = document.nodes[index]
            var local = node.local
            if let angles = rotations[index] { local = try rotated(local, by: angles) }
            let transform = parent * local
            world[index] = transform
            if node.mesh != nil { meshNodes.append(index) }
            stack.append(contentsOf: node.children.reversed().map { ($0, transform) })
        }

        var jointsBySkin: [Int: [simd_float4x4]] = [:]
        var parts: [Part] = []
        for index in meshNodes {
            try Task.checkCancellation()
            let node = document.nodes[index]
            guard let mesh = node.mesh, let transform = world[index] else { continue }
            let joints: [simd_float4x4]?
            if let index = node.skin, let cached = jointsBySkin[index] {
                joints = cached
            } else if let index = node.skin {
                let skin = document.skins[index]
                let matrices = try zip(skin.joints, skin.inverseBind).map { node, inverse in
                    guard let global = world[node] else { throw LoadError.invalidSkin }
                    return global * inverse
                }
                jointsBySkin[index] = matrices
                joints = matrices
            } else {
                joints = nil
            }
            let weights = morphWeights(document, edit: edit, node: index, mesh: mesh)
            for primitive in document.meshes[mesh] {
                let positions = try deform(primitive, weights: weights, joints: joints, transform: transform)
                let tint = SIMD4(primitive.color.x, primitive.color.y, primitive.color.z, UInt8.max)
                parts.append(Part(mesh: PhotoMesh(positions: positions, indices: primitive.indices), color: tint))
            }
        }
        return parts
    }

    private static func rotated(_ matrix: simd_float4x4, by angles: SIMD3<Float>) throws -> simd_float4x4 {
        let radians = angles * (.pi / 180)
        let rotation = simd_quatf(angle: radians.z, axis: [0, 0, 1])
            * simd_quatf(angle: radians.y, axis: [0, 1, 0])
            * simd_quatf(angle: radians.x, axis: [1, 0, 0])
        let scale = SIMD4(simd_length(xyz(matrix.columns.0)), simd_length(xyz(matrix.columns.1)),
                          simd_length(xyz(matrix.columns.2)), 1)
        guard scale.indices.allSatisfy({ scale[$0].isFinite && scale[$0] > 0 }) else { throw LoadError.invalidSkin }
        // Insert the manual rotation in joint-local axes between rest rotation and scale.
        return matrix * simd_float4x4(diagonal: 1 / scale) * simd_float4x4(rotation) * simd_float4x4(diagonal: scale)
    }

    private static func morphWeights(_ document: VRMDocument, edit: Edit, node: Int, mesh: Int) -> [Int: Float] {
        var result: [Int: Float] = [:]
        for name in edit.expressions.keys.sorted() {
            guard let value = edit.expressions[name], let expression = document.expressions[name] else { continue }
            let amount: Float = expression.binary ? (value > 0.5 ? 1 : 0) : value
            for binding in expression.bindings {
                let matches = document.version == .modern ? binding.node == node : binding.mesh == mesh
                if matches, amount != 0 { result[binding.target, default: 0] += amount * binding.weight }
            }
        }
        return result
    }

    private static func deform(_ primitive: VRMDocument.Primitive, weights: [Int: Float], joints: [simd_float4x4]?,
                               transform: simd_float4x4) throws -> [SIMD3<Float>] {
        var positions = primitive.positions
        for index in weights.keys.sorted() {
            guard primitive.morphs.indices.contains(index), let offset = primitive.morphs[index], let weight = weights[index] else { continue }
            for vertex in positions.indices {
                if vertex.isMultiple(of: 2048) { try Task.checkCancellation() }
                positions[vertex] += weight * offset[vertex]
            }
        }
        for index in positions.indices {
            if index.isMultiple(of: 2048) { try Task.checkCancellation() }
            let local = SIMD4(positions[index].x, positions[index].y, positions[index].z, 1)
            let point: SIMD4<Float>
            if let joints {
                var sum = SIMD4<Float>.zero
                var total: Float = 0
                for set in primitive.jointSets {
                    for lane in 0..<4 where set.weights[index][lane] > 0 {
                        let joint = set.joints[index][lane]
                        guard joints.indices.contains(joint) else { throw LoadError.invalidSkin }
                        let weight = set.weights[index][lane]
                        sum += weight * (joints[joint] * local)
                        total += weight
                    }
                }
                guard total.isFinite, total > 0 else { throw LoadError.invalidSkin }
                point = sum / total
            } else {
                point = transform * local
            }
            guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { throw LoadError.invalidGeometry }
            positions[index] = xyz(point)
        }
        return positions
    }

    private static func xyz(_ value: SIMD4<Float>) -> SIMD3<Float> { [value.x, value.y, value.z] }
}

struct VRMPhotoSubject: Sendable {
    let id = UUID()
    let avatar: VRMAvatar
    var position: SIMD3<Float>
    var heading: Float = 0
    var edit = VRMAvatar.Edit()

    func photoObjects() throws -> [PhotoObject] {
        try avatar.photoObjects(edit: edit, position: position, heading: heading, objectID: id)
    }
}

@MainActor
@Observable
final class VRMPhotoStage {
    private(set) var subject: VRMPhotoSubject?
    private(set) var revision = UUID()

    func load(from url: URL, rightEdge: Float) async throws {
        let worker = Task.detached(priority: .userInitiated) { try VRMAvatar.load(from: url) }
        let avatar = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        subject = VRMPhotoSubject(avatar: avatar, position: [rightEdge + 0.20 + avatar.size.x / 2, avatar.size.y / 2, 0])
        revision = UUID()
    }

    func remove() {
        subject = nil
        revision = UUID()
    }

    func setPosition(_ value: Float, axis: Int) {
        guard value.isFinite, (0..<3).contains(axis), subject != nil else { return }
        subject?.position[axis] = value
        revision = UUID()
    }

    func setHeading(_ value: Float) {
        guard value.isFinite, subject != nil else { return }
        subject?.heading = value
        revision = UUID()
    }

    func setExpression(_ name: String, weight: Float) {
        guard weight.isFinite, subject?.avatar.expressions.contains(name) == true else { return }
        subject?.edit.expressions[name] = weight == 0 ? nil : min(1, max(0, weight))
        revision = UUID()
    }

    func setAngle(_ degrees: Float, axis: Int, bone: String) {
        guard degrees.isFinite, (0..<3).contains(axis), subject?.avatar.bones.contains(bone) == true else { return }
        var angles = subject?.edit.angles[bone] ?? .zero
        angles[axis] = degrees
        subject?.edit.angles[bone] = angles == .zero ? nil : angles
        revision = UUID()
    }
}
