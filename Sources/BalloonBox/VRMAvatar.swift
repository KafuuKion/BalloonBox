import CryptoKit
import Foundation
import Observation
import simd
import Synchronization

struct VRMLocalSpringForce: Codable, Equatable, Sendable {
    let attachment: VRMPosePlaybackSnapshot.Anchor.SurfacePoint
    var directionInModel: SIMD3<Float> = [1, 0, 0]
    var magnitude: Float = 25
    var enabled: Bool?

    var isEnabled: Bool { enabled != false }

    var isValid: Bool {
        attachment.isValid && unitDirection != nil && magnitude.isFinite && magnitude >= 0
    }

    var unitDirection: SIMD3<Float>? {
        let scale = simd_reduce_max(simd_abs(directionInModel))
        guard scale > 0, directionInModel.indices.allSatisfy({ directionInModel[$0].isFinite }) else { return nil }
        return simd_normalize(directionInModel / scale)
    }
}

struct VRMAvatar: Sendable {
    struct Edit: Equatable, Sendable {
        var angles: [String: SIMD3<Float>] = [:]
        var expressions: [String: Float] = [:]
    }

    private struct Part: Sendable {
        let mesh: PhotoMesh
        let color: SIMD4<UInt8>
        let material: PhotoMaterial?
    }

    fileprivate struct Pose: Equatable, Sendable {
        let matrices: [simd_float4x4?]
        let meshNodes: [Int]
    }

    fileprivate struct SkinPose: Equatable, Sendable {
        let pose: Pose
        let expressions: [String: Float]
    }

    fileprivate struct SpringInput {
        let modelMatrices: [simd_float4x4?]
        let worldMatrices: [simd_float4x4?]
        let modelFromWorld: simd_float4x4
        let meshNodes: [Int]
        var expressions: [String: Float]

        func skinPose(_ world: [simd_float4x4?]) -> SkinPose {
            let local = world.map { $0.map { modelFromWorld * $0 } }
            return SkinPose(pose: Pose(matrices: local, meshNodes: meshNodes), expressions: expressions)
        }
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
    let modelFingerprint: String
    fileprivate let sceneResource: SceneDocument.Resource?
    fileprivate let springRig: VRMSpringBone.Rig?
    let springNotice: String?
    var version: VRMDocument.Version { document.version }
    var bones: [String] { document.humanoid.keys.sorted() }
    var expressions: [String] { document.expressions.keys.filter { document.expressions[$0]?.bindings.isEmpty == false }.sorted() }
    fileprivate var usesExpressionLookAt: Bool { document.lookAt?.kind == .expression }
    fileprivate func hasExpression(_ name: String) -> Bool { document.expressions[name]?.bindings.isEmpty == false }
    fileprivate func limbJointIndices(_ limb: VRMLimbPose.Limb) -> (root: Int, bend: Int, endpoint: Int)? {
        let bones = limb.bones
        guard let root = document.humanoid[bones.root], let bend = document.humanoid[bones.bend],
              let endpoint = document.humanoid[bones.endpoint] else { return nil }
        func contains(_ node: Int, below parent: Int) -> Bool {
            var pending = document.nodes[parent].children
            while let index = pending.popLast() {
                if index == node { return true }
                pending.append(contentsOf: document.nodes[index].children)
            }
            return false
        }
        guard contains(bend, below: root), contains(endpoint, below: bend) else { return nil }
        return (root, bend, endpoint)
    }

    var supportsLookAt: Bool {
        guard let lookAt = document.lookAt, let head = document.humanoid["head"], restPose.matrices[head] != nil else { return false }
        switch lookAt.kind {
        case .bone: return ["leftEye", "rightEye"].contains { name in
            document.humanoid[name].map { restPose.matrices[$0] != nil } ?? false
        }
        case .expression: return expressions.contains { lookDirection($0) != nil }
        }
    }
    typealias SurfaceAnchor = VRMPosePlaybackSnapshot.Anchor

    func anchorSurface(part: Int, triangle: Int, barycentric: SIMD3<Double>) -> SurfaceAnchor.SurfacePoint? {
        guard part >= 0 else { return nil }
        var offset = part
        for node in restPose.meshNodes {
            guard let mesh = document.nodes[node].mesh else { continue }
            let count = document.meshes[mesh].count
            if offset < count {
                let surface = SurfaceAnchor.SurfacePoint(node: node, primitive: offset, triangle: triangle, barycentric: barycentric)
                return springAnchorBinding(surface) == nil ? nil : surface
            }
            offset -= count
        }
        return nil
    }

    func springAnchorBinding(_ surface: SurfaceAnchor.SurfacePoint) -> (node: Int, binding: VRMSpringBone.Simulation.SurfacePin.Binding)? {
        guard surface.isValid, restPose.meshNodes.contains(surface.node),
              let mesh = document.nodes[surface.node].mesh,
              document.meshes[mesh].indices.contains(surface.primitive), let rig = springRig else { return nil }
        let primitive = document.meshes[mesh][surface.primitive]
        guard surface.triangle < primitive.indices.count / 3 else { return nil }
        let first = surface.triangle * 3
        var restPoint = SIMD3<Float>.zero
        var influences: [Int: SIMD4<Float>] = [:]
        let skin = document.nodes[surface.node].skin.map { document.skins[$0] }
        for corner in 0..<3 where surface.barycentric[corner] > 0 {
            let vertex = Int(primitive.indices[first + corner])
            guard primitive.morphs.allSatisfy({ $0?[vertex] ?? .zero == .zero }) else { return nil }
            let weight = Float(surface.barycentric[corner])
            let source = primitive.positions[vertex]
            restPoint += weight * source
            if let skin, !addSurfaceInfluences(primitive, skin: skin, vertex: vertex,
                                                weight: weight, to: &influences) { return nil }
        }
        guard let skin else {
            guard rig.simulatedJointNodes.contains(surface.node) else { return nil }
            return (surface.node, .joint(restPoint))
        }
        let joints = influences.keys.sorted()
        if joints.count == 1, let index = joints.first, rig.simulatedJointNodes.contains(skin.joints[index]) {
            let point = Self.xyz(skin.inverseBind[index] * SIMD4(restPoint, 1))
            return (skin.joints[index], .joint(point))
        }
        let nodes = joints.map { skin.joints[$0] }
        guard Set(nodes).isDisjoint(with: document.humanoid.values), let owner = rig.commonStrandHead(for: nodes) else { return nil }
        let contributions = joints.compactMap { joint -> VRMSpringBone.Simulation.SurfacePin.Contribution? in
            guard let point = influences[joint] else { return nil }
            return .init(node: skin.joints[joint], weightedPoint: point)
        }
        return (owner, .blended(contributions))
    }

    private func addSurfaceInfluences(_ primitive: VRMDocument.Primitive, skin: VRMDocument.Skin, vertex: Int,
                                      weight: Float, to influences: inout [Int: SIMD4<Float>]) -> Bool {
        var weights: [(joint: Int, value: Float)] = []
        var total: Float = 0
        for set in primitive.jointSets {
            for lane in 0..<4 where set.weights[vertex][lane] > 0 {
                let value = set.weights[vertex][lane]
                weights.append((set.joints[vertex][lane], value))
                total += value
            }
        }
        guard total.isFinite, total > 0 else { return false }
        let point = SIMD4(primitive.positions[vertex], 1)
        for (joint, value) in weights {
            let localPoint = skin.inverseBind[joint] * point
            influences[joint, default: .zero] += (weight * (value / total)) * localPoint
        }
        return true
    }

    func localForceTargets(for surface: SurfaceAnchor.SurfacePoint) -> [Int: Float]? {
        guard let rig = springRig, let binding = springAnchorBinding(surface) else { return nil }
        switch binding.binding {
        case .joint:
            return [binding.node: 1]
        case .blended(let contributions):
            var weights: [Int: Float] = [:]
            for contribution in contributions where contribution.weightedPoint.w > 0 {
                guard let head = rig.nearestSpringHead(to: contribution.node) else { return nil }
                weights[head, default: 0] += contribution.weightedPoint.w
            }
            let total = weights.keys.sorted().reduce(Float.zero) { $0 + (weights[$1] ?? 0) }
            guard total.isFinite, total > 0 else { return nil }
            return weights.mapValues { $0 / total }
        }
    }

    fileprivate func anchorContacts(_ surface: SurfaceAnchor.SurfacePoint, pose: Pose) throws -> [VRMSpringBone.Contact] {
        guard let rig = springRig, let binding = springAnchorBinding(surface) else { return [] }
        return try rig.contacts(for: binding.node, pose: pose.matrices)
    }

    fileprivate func penetratingAnchors(_ anchors: [SurfaceAnchor], skinPose: SkinPose?) throws -> Set<UUID> {
        guard let skinPose else { return [] }
        var affected: Set<UUID> = []
        for anchor in anchors where anchor.isEnabled {
            let contacts = try anchorContacts(anchor.attachment, pose: skinPose.pose)
            guard !contacts.isEmpty else { continue }
            let triangle = try posedAnchorTriangle(anchor.attachment, skinPose: skinPose)
            if contacts.contains(where: { $0.penetration(of: triangle) > 0 }) { affected.insert(anchor.id) }
        }
        return affected
    }

    fileprivate func posedAnchorTriangle(_ surface: SurfaceAnchor.SurfacePoint, skinPose: SkinPose) throws -> [SIMD3<Float>] {
        let pose = skinPose.pose
        let node = document.nodes[surface.node]
        guard let mesh = node.mesh, let transform = pose.matrices[surface.node] else { throw LoadError.invalidGeometry }
        let primitive = document.meshes[mesh][surface.primitive]
        let first = surface.triangle * 3
        let vertices = primitive.indices[first..<(first + 3)].map(Int.init)
        let triangle = VRMDocument.Primitive(positions: vertices.map { primitive.positions[$0] }, indices: [0, 1, 2],
            morphs: primitive.morphs.map { offsets in offsets.map { values in vertices.map { values[$0] } } },
            jointSets: primitive.jointSets.map { set in
                .init(joints: vertices.map { set.joints[$0] }, weights: vertices.map { set.weights[$0] })
            }, color: primitive.color, material: nil, texcoords: [:], vertexColors: nil, normals: nil)
        let joints = try node.skin.map { index in
            let skin = document.skins[index]
            return try zip(skin.joints, skin.inverseBind).map { joint, inverse in
                guard let matrix = pose.matrices[joint] else { throw LoadError.invalidSkin }
                return matrix * inverse
            }
        }
        let weights = Self.morphWeights(document, expressions: skinPose.expressions, node: surface.node, mesh: mesh)
        return try Self.deform(triangle, weights: weights, joints: joints, transform: transform, normals: false).positions
    }

    fileprivate func centeredModelPoint(_ point: SIMD3<Float>) -> SIMD3<Float> { point - center }

    func sourcePart(for surface: SurfaceAnchor.SurfacePoint) -> Int? {
        var index = 0
        for node in restPose.meshNodes {
            guard let mesh = document.nodes[node].mesh else { continue }
            if node == surface.node, document.meshes[mesh].indices.contains(surface.primitive) { return index + surface.primitive }
            index += document.meshes[mesh].count
        }
        return nil
    }

    private let document: VRMDocument
    private let center: SIMD3<Float>
    private let restPose: Pose
    private let rest: [Part]

    static func acceptsFilename(_ filename: String) -> Bool {
        let name = filename.lowercased()
        return name.hasSuffix(".vrm") || name.hasSuffix(".glb")
    }

    static func load(from url: URL, sceneResource: SceneDocument.Resource? = nil) throws -> Self {
        let filename = url.lastPathComponent.lowercased()
        guard url.isFileURL, acceptsFilename(filename) else { throw LoadError.extensionRequired }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        if sceneResource?.requiresSecurityScope == true && !hasAccess { throw SceneDocument.DocumentError.scopeUnavailable }

        let file = try Data(contentsOf: url, options: .mappedIfSafe)
        let digest = SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined()
        if let expected = sceneResource?.sha256, expected.lowercased() != digest { throw SceneDocument.DocumentError.identityMismatch }
        try Task.checkCancellation()
        let document = try VRMDocument(data: file)
        let restPose = try pose(document, rotations: [:])
        let rest = try meshParts(document, pose: restPose, expressions: [:])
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
        var springRig: VRMSpringBone.Rig?
        var springNotice: String?
        do {
            let rig = try VRMSpringBone.Rig(file: file, document: document)
            if rig.segmentCount > 0 {
                springRig = rig
            }
        } catch {
            springNotice = "无法使用文件中的发束声明，当前保留发束原姿态。"
        }
        try Task.checkCancellation()
        let resource = sceneResource?.recordingFingerprint(digest) ?? (try? SceneDocument.Resource.capture(url, sha256: digest))
        return Self(name: name, size: size, triangleCount: rest.reduce(0) { $0 + $1.mesh.indices.count / 3 },
                    modelFingerprint: digest, sceneResource: resource,
                    springRig: springRig, springNotice: springNotice,
                    document: document, center: low + size / 2, restPose: restPose, rest: rest)
    }

    /// `scale` (BX-46) enlarges the posed meshes about `position`, the rest bounds' centre. Scene points such as the
    /// look target and the photography eye come back into the original size first, so the pose itself is the same.
    fileprivate func photoObjects(edit: Edit, motionRotations: [Int: simd_quatf], position: SIMD3<Float>, orientation: simd_quatf,
                                  scale: Float, objectID: UUID, lookTarget: SIMD3<Float>?, springPose: SkinPose?,
                                  photographyEye: SIMD3<Float>? = nil, textureTime: Double = 0) throws -> [PhotoObject] {
        let modelTarget = lookTarget.map { center + orientation.inverse.act($0 - position) / scale }
        let parts: [Part]
        if let photographyEye {
            let target = center + orientation.inverse.act(photographyEye - position) / scale
            let followed = try cameraPose(edit: edit, motionRotations: motionRotations, originalTarget: modelTarget,
                                          cameraTarget: target, springPose: springPose)
            parts = try Self.meshParts(document, pose: followed.pose, expressions: followed.expressions)
        } else if let springPose {
            parts = try Self.meshParts(document, pose: springPose.pose, expressions: springPose.expressions)
        } else if edit == Edit() && motionRotations.isEmpty && modelTarget == nil {
            parts = rest
        } else {
            let authored = try authoredPose(edit: edit, motionRotations: motionRotations, lookTarget: modelTarget)
            parts = try Self.meshParts(document, pose: authored.pose, expressions: authored.expressions)
        }
        return try parts.map { part in
            try Task.checkCancellation()
            var mesh = PhotoMesh(positions: part.mesh.positions.map { ($0 - center) * scale }, indices: part.mesh.indices)
            mesh.normals = part.mesh.normals
            mesh.tangents = part.mesh.tangents
            mesh.texcoords = part.mesh.texcoords
            mesh.vertexColors = part.mesh.vertexColors
            var material = part.material
            if textureTime != 0, let animation = material?.toon?.uvAnimation {
                material?.uvDisplacement = animation.displacement(at: textureTime)
            }
            return PhotoObject(mesh: mesh, position: position, size: [1, 1, 1], orientation: orientation,
                               color: part.color, objectID: objectID, material: material)
        }
    }

    private func cameraPose(edit: Edit, motionRotations: [Int: simd_quatf], originalTarget: SIMD3<Float>?,
                            cameraTarget: SIMD3<Float>, springPose: SkinPose?) throws -> SkinPose {
        let followed = try authoredPose(edit: edit, motionRotations: motionRotations, lookTarget: cameraTarget)
        guard let springPose else { return followed }
        if document.lookAt?.kind == .expression {
            return SkinPose(pose: springPose.pose, expressions: followed.expressions)
        }

        // Replace the procedural gaze and keep the current spring displacement on each node.
        let original = try authoredPose(edit: edit, motionRotations: motionRotations, lookTarget: originalTarget)
        var matrices = springPose.pose.matrices
        for index in matrices.indices {
            guard let posed = matrices[index], let before = original.pose.matrices[index],
                  let after = followed.pose.matrices[index], before != after else { continue }
            let determinant = simd_determinant(before)
            guard determinant.isFinite, determinant != 0 else { continue }
            let correction = posed * (before.inverse * after)
            let columns = correction.columns
            if [columns.0, columns.1, columns.2, columns.3].allSatisfy({ column in
                column.indices.allSatisfy { column[$0].isFinite }
            }) {
                matrices[index] = correction
            }
        }
        return SkinPose(pose: Pose(matrices: matrices, meshNodes: springPose.pose.meshNodes), expressions: followed.expressions)
    }

    /// The springs run in person space: the person at its original size, placed at `position`. Only the look target,
    /// a scene point, is brought back into it from a scaled person (BX-46).
    fileprivate func springInput(edit: Edit, motionRotations: [Int: simd_quatf], position: SIMD3<Float>, orientation: simd_quatf,
                                 scale: Float, lookTarget: SIMD3<Float>?) throws -> SpringInput {
        let modelTarget = lookTarget.map { center + orientation.inverse.act($0 - position) / scale }
        let authored = try authoredPose(edit: edit, motionRotations: motionRotations, lookTarget: modelTarget)
        var worldFromModel = simd_float4x4(orientation)
        worldFromModel.columns.3 = SIMD4(position - orientation.act(center), 1)
        return SpringInput(modelMatrices: authored.pose.matrices,
                           worldMatrices: authored.pose.matrices.map { $0.map { worldFromModel * $0 } },
                           modelFromWorld: worldFromModel.inverse, meshNodes: authored.pose.meshNodes,
                           expressions: authored.expressions)
    }

    private func authoredPose(edit: Edit, motionRotations: [Int: simd_quatf], lookTarget: SIMD3<Float>?) throws -> SkinPose {
        var rotations = motionRotations
        for bone in edit.angles.keys.sorted() {
            guard let node = document.humanoid[bone], let angle = edit.angles[bone] else { continue }
            let authored = workspaceOrientation(angle)
            rotations[node] = motionRotations[node].map { simd_normalize($0 * authored) } ?? authored
        }
        var pose = rotations.isEmpty ? restPose : try Self.pose(document, rotations: rotations)
        var expressions = edit.expressions
        if let lookTarget, let lookAt = document.lookAt, let head = document.humanoid["head"],
           let current = pose.matrices[head], let rest = restPose.matrices[head],
           let angles = lookAt.angles(to: lookTarget, head: current, restHead: rest, version: version) {
            switch lookAt.kind {
            case .bone:
                for (name, left) in [("leftEye", true), ("rightEye", false)] {
                    guard let eye = document.humanoid[name], let restEye = restPose.matrices[eye],
                          let delta = lookAt.eyeRotation(angles, left: left, restEye: restEye) else { continue }
                    rotations[eye] = rotations[eye].map { $0 * delta } ?? delta
                }
                pose = try Self.pose(document, rotations: rotations)
            case .expression:
                expressions = gazeExpressions(lookAt.expressionWeights(angles), manual: expressions)
            }
        }
        if !document.motionConstraints.isEmpty {
            if !motionRotations.isEmpty {
                pose = try applyMotionConstraints(to: pose, rotations: rotations)
            } else {
                let editedSources = VRMLimbPose.Limb.allCases.flatMap { limb -> [Int] in
                    let bones = limb.bones
                    guard edit.angles[bones.root] != nil || edit.angles[bones.bend] != nil,
                          let joints = limbJointIndices(limb) else { return [] }
                    return [joints.root, joints.bend, joints.endpoint]
                }
                if !editedSources.isEmpty {
                    pose = try applyMotionConstraints(to: pose, rotations: rotations, sources: Set(editedSources))
                }
            }
        }
        return SkinPose(pose: pose, expressions: expressions)
    }

    private func applyMotionConstraints(to pose: Pose, rotations: [Int: simd_quatf], sources: Set<Int>? = nil) throws -> Pose {
        let identity = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        var matrices = pose.matrices
        var deltas = rotations
        for constraint in document.motionConstraints where sources?.contains(constraint.source) != false {
            let index = constraint.destination
            guard let destination = matrices[index], let source = matrices[constraint.source] else { continue }
            let parent = constraint.parent.flatMap { matrices[$0] } ?? matrix_identity_float4x4
            let local = document.nodes[index].local
            let requested: simd_quatf
            switch constraint.operation {
            case .aim(let axis):
                // Find the shortest rotation to the source in the destination's rest axes.
                let worldDirection = Self.xyz(source.columns.3 - destination.columns.3)
                let direction = Self.xyz((parent * local).inverse * SIMD4(worldDirection, 0))
                let length = simd_length(direction)
                guard length.isFinite, length > 0 else { continue }
                requested = simd_quatf(from: axis, to: direction / length)
            case .roll(let axis):
                guard let sourceRest = try? VRMAnimation.restOrientation(document.nodes[constraint.source].local),
                      let destinationRest = try? VRMAnimation.restOrientation(local) else { continue }
                let basis = destinationRest.inverse * sourceRest
                let delta = simd_normalize(basis * (deltas[constraint.source] ?? identity) * basis.inverse)
                // Remove swing so the auxiliary joint receives only roll around its axis.
                let swing = simd_quatf(from: axis, to: simd_normalize(delta.act(axis)))
                requested = simd_normalize(swing.inverse * delta)
            }
            deltas[index] = simd_slerp(identity, requested, constraint.weight)

            var subtree = [(index, parent)]
            while let (nodeIndex, worldFromParent) = subtree.popLast() {
                try Task.checkCancellation()
                let node = document.nodes[nodeIndex]
                let local = try deltas[nodeIndex].map { try Self.rotated(node.local, by: $0) } ?? node.local
                let world = worldFromParent * local
                matrices[nodeIndex] = world
                subtree.append(contentsOf: node.children.map { ($0, world) })
            }
        }
        return Pose(matrices: matrices, meshNodes: pose.meshNodes)
    }

    fileprivate struct MotionJoint: Sendable {
        let index: Int
        let restWorld: simd_quatf
    }

    fileprivate func handPoseJoints(on side: VRMHandPose.Side,
                                    motionRotations: [Int: simd_quatf]) throws -> [String: VRMHandPose.Joint] {
        let names = [side.wrist] + VRMHandPose.fingerBones(on: side, legacy: version == .legacy)
        return try motionJoints(names).compactMapValues { joint in
            guard let rest = restPose.matrices[joint.index] else { return nil }
            let children = document.nodes[joint.index].children
            let tip = children.count == 1 ? restPose.matrices[children[0]].map { Self.xyz($0.columns.3) } : nil
            return VRMHandPose.Joint(position: Self.xyz(rest.columns.3), tip: tip, restRotation: joint.restWorld,
                                     motion: motionRotations[joint.index])
        }
    }

    fileprivate func motionJoints(_ bones: [String]) throws -> [String: MotionJoint] {
        var parents = [Int?](repeating: nil, count: document.nodes.count)
        for (index, node) in document.nodes.enumerated() {
            for child in node.children { parents[child] = index }
        }
        let axes = document.version == .legacy ? simd_quatf(ix: 0, iy: 1, iz: 0, r: 0) : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        var orientations: [Int: simd_quatf] = [:]
        var mapped: [String: MotionJoint] = [:]
        for bone in bones {
            guard let index = document.humanoid[bone], restPose.matrices[index] != nil else { continue }
            var chain: [Int] = []
            var cursor: Int? = index
            while let parent = cursor, orientations[parent] == nil {
                chain.append(parent)
                cursor = parents[parent]
            }
            var orientation = cursor.flatMap { orientations[$0] } ?? axes
            for joint in chain.reversed() {
                guard let local = try? VRMAnimation.restOrientation(document.nodes[joint].local) else {
                    throw VRMPhotoStage.MotionFailure.invalidRig
                }
                orientation = simd_normalize(orientation * local)
                orientations[joint] = orientation
            }
            mapped[bone] = MotionJoint(index: index, restWorld: orientation)
        }
        guard !mapped.isEmpty else { throw VRMPhotoStage.MotionFailure.noMatchingBones }
        return mapped
    }

    private static func pose(_ document: VRMDocument, rotations: [Int: simd_quatf]) throws -> Pose {
        var world = [simd_float4x4?](repeating: nil, count: document.nodes.count)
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
            if let rotation = rotations[index] { local = try rotated(local, by: rotation) }
            let transform = parent * local
            world[index] = transform
            if node.mesh != nil { meshNodes.append(index) }
            stack.append(contentsOf: node.children.reversed().map { ($0, transform) })
        }
        return Pose(matrices: world, meshNodes: meshNodes)
    }

    private static func meshParts(_ document: VRMDocument, pose: Pose, expressions: [String: Float]) throws -> [Part] {
        var jointsBySkin: [Int: [simd_float4x4]] = [:]
        var parts: [Part] = []
        for index in pose.meshNodes {
            try Task.checkCancellation()
            let node = document.nodes[index]
            guard let mesh = node.mesh, let transform = pose.matrices[index] else { continue }
            let joints: [simd_float4x4]?
            if let index = node.skin, let cached = jointsBySkin[index] {
                joints = cached
            } else if let index = node.skin {
                let skin = document.skins[index]
                let matrices = try zip(skin.joints, skin.inverseBind).map { node, inverse in
                    guard let global = pose.matrices[node] else { throw LoadError.invalidSkin }
                    return global * inverse
                }
                jointsBySkin[index] = matrices
                joints = matrices
            } else {
                joints = nil
            }
            let weights = morphWeights(document, expressions: expressions, node: index, mesh: mesh)
            for primitive in document.meshes[mesh] {
                var material = primitive.material ?? (primitive.vertexColors == nil ? nil : PhotoMaterial())
                if let source = material, source.baseColorTexture == nil, source.toon == nil, source.alphaMode == .opaque,
                   source.doubleSided, source.normalMap == nil, source.emission == nil, primitive.vertexColors == nil {
                    material = nil
                }
                let posed = try deform(primitive, weights: weights, joints: joints, transform: transform, normals: material != nil)
                var mesh = PhotoMesh(positions: posed.positions, indices: primitive.indices)
                mesh.normals = posed.normals
                mesh.tangents = posed.tangents
                mesh.texcoords = primitive.texcoords
                mesh.vertexColors = primitive.vertexColors
                parts.append(Part(mesh: mesh, color: primitive.color, material: material))
            }
        }
        return parts
    }

    private static func rotated(_ matrix: simd_float4x4, by rotation: simd_quatf) throws -> simd_float4x4 {
        let scale = SIMD4(simd_length(xyz(matrix.columns.0)), simd_length(xyz(matrix.columns.1)),
                          simd_length(xyz(matrix.columns.2)), 1)
        guard scale.indices.allSatisfy({ scale[$0].isFinite && scale[$0] > 0 }) else { throw LoadError.invalidSkin }
        // Insert the manual rotation in joint-local axes between rest rotation and scale.
        return matrix * simd_float4x4(diagonal: 1 / scale) * simd_float4x4(rotation) * simd_float4x4(diagonal: scale)
    }

    private func lookDirection(_ name: String) -> VRMLookAt.Direction? {
        version == .modern ? VRMLookAt.Direction(rawValue: name) : VRMLookAt.Direction(legacyName: name)
    }

    private func gazeExpressions(_ gaze: [VRMLookAt.Direction: Float], manual: [String: Float]) -> [String: Float] {
        var suppression: Float = 0
        for name in manual.keys.sorted() where lookDirection(name) == nil {
            guard let expression = document.expressions[name], let value = manual[name] else { continue }
            let weight = Self.effectiveWeight(value, expression: expression)
            switch expression.overrideLookAt {
            case .none: break
            case .block: if weight > 0 { suppression = 1 }
            case .blend: suppression += weight
            }
        }
        let multiplier = max(0, 1 - suppression)
        var result = manual
        for (name, expression) in document.expressions {
            guard let direction = lookDirection(name) else { continue }
            let weight = (gaze[direction] ?? 0) * multiplier
            result[name] = weight > 0 && (!expression.binary || suppression == 0) ? weight : nil
        }
        return result
    }

    private static func effectiveWeight(_ value: Float, expression: VRMDocument.Expression) -> Float {
        expression.binary ? (value > 0.5 ? 1 : 0) : value
    }

    private static func morphWeights(_ document: VRMDocument, expressions: [String: Float], node: Int, mesh: Int) -> [Int: Float] {
        var result: [Int: Float] = [:]
        for name in expressions.keys.sorted() {
            guard let value = expressions[name], let expression = document.expressions[name] else { continue }
            let amount = effectiveWeight(value, expression: expression)
            for binding in expression.bindings {
                let matches = document.version == .modern ? binding.node == node : binding.mesh == mesh
                if matches, amount != 0 { result[binding.target, default: 0] += amount * binding.weight }
            }
        }
        return result
    }

    private static func deform(_ primitive: VRMDocument.Primitive, weights: [Int: Float], joints: [simd_float4x4]?,
                               transform: simd_float4x4, normals useNormals: Bool) throws
        -> (positions: [SIMD3<Float>], normals: [SIMD3<Float>]?, tangents: [SIMD4<Float>]?) {
        var positions = primitive.positions
        var normals = useNormals ? primitive.normals : nil
        var tangents = normals == nil ? nil : primitive.tangents
        let normalTransform = normals == nil ? nil : normalMatrix(transform)
        let jointNormals = normals == nil ? nil : joints?.map(normalMatrix)
        // Tangents lie in the surface and move with it, as positions do.
        let tangentTransform = tangents == nil ? nil : linearPart(transform)
        let jointTangents = tangents == nil ? nil : joints?.map(linearPart)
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
            let localNormal = normals?[index]
            let localTangent = tangents.map { xyz($0[index]) }
            var direction = SIMD3<Float>.zero
            var along = SIMD3<Float>.zero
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
                        if let localNormal, let jointNormals { direction += weight * (jointNormals[joint] * localNormal) }
                        if let localTangent, let jointTangents { along += weight * (jointTangents[joint] * localTangent) }
                        total += weight
                    }
                }
                guard total.isFinite, total > 0 else { throw LoadError.invalidSkin }
                point = sum / total
            } else {
                point = transform * local
                if let localNormal, let normalTransform { direction = normalTransform * localNormal }
                if let localTangent, let tangentTransform { along = tangentTransform * localTangent }
            }
            guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { throw LoadError.invalidGeometry }
            positions[index] = xyz(point)
            if normals != nil {
                let length = simd_length(direction)
                normals?[index] = length.isFinite && length > 0 ? direction / length : .zero
            }
            if let handedness = tangents?[index].w {
                let length = simd_length(along)
                tangents?[index] = length.isFinite && length > 0 ? SIMD4(along / length, handedness) : .zero
            }
        }
        return (positions, normals, tangents)
    }

    private static func normalMatrix(_ transform: simd_float4x4) -> simd_float3x3 {
        let linear = linearPart(transform)
        return simd_determinant(linear) == 0 ? linear : linear.inverse.transpose
    }

    private static func linearPart(_ transform: simd_float4x4) -> simd_float3x3 {
        simd_float3x3(columns: (xyz(transform.columns.0), xyz(transform.columns.1), xyz(transform.columns.2)))
    }

    private static func xyz(_ value: SIMD4<Float>) -> SIMD3<Float> { [value.x, value.y, value.z] }
}

struct VRMPhotoSubject: Sendable {
    struct WorkspaceFrame: Sendable {
        let mesh: VRMWorkspaceEntity.PreparedFrame
        let parts: [PhotoObject]
    }

    private final class Geometry: Sendable {
        let parts = Mutex<[PhotoObject]?>(nil)
        let initialWorkspaceFrame = Mutex<WorkspaceFrame?>(nil)
        let photography = Mutex<(eye: SIMD3<Float>, parts: [PhotoObject])?>(nil)
    }

    let id: UUID
    let avatar: VRMAvatar
    /// A name the user gave this person. Nil shows the file's own name; never used to match poses or files.
    fileprivate(set) var customName: String?
    /// What lists, menus and exported layers call this person.
    var name: String { customName ?? avatar.name }
    var position: SIMD3<Float> { didSet { springPose = nil } }
    var rotationDegrees: SIMD3<Float> = .zero { didSet { springPose = nil } }
    var edit = VRMAvatar.Edit() { didSet { springPose = nil } }
    fileprivate var motionRotations: [Int: simd_quatf] = [:] { didSet { springPose = nil } }
    // Changed together with motionRotations, which invalidates both geometry and material snapshots.
    fileprivate var textureTime: Double = 0
    var lookTarget: SIMD3<Float>? { didSet { springPose = nil } }
    /// BX-46: the uniform scale of this person relative to its VRM as imported (BB-D41). Every person computation —
    /// the pose, springs and their colliders, look-at, anchors, the local force and limb chains — stays at the original
    /// size in person space, which matches the scene at `position`; `scenePoint(fromPerson:)` and the posed meshes apply
    /// the scale about `position`, and `personPoint(fromScene:)` takes scene inputs back. A scaled person therefore
    /// behaves as the original scaled about its centre.
    fileprivate(set) var scale: Float = 1 { didSet { springPose = nil } }
    fileprivate(set) var followsPhotoCamera = false
    var heading: Float {
        get { rotationDegrees.y }
        set { rotationDegrees.y = newValue }
    }
    var orientation: simd_quatf { workspaceOrientation(rotationDegrees) }
    /// The rest extents at this person's scale.
    var size: SIMD3<Float> { avatar.size * scale }
    func scenePoint(fromPerson point: SIMD3<Float>) -> SIMD3<Float> { position + scale * (point - position) }
    func personPoint(fromScene point: SIMD3<Float>) -> SIMD3<Float> { position + (point - position) / scale }
    /// An anchor target or other centred model offset, as a scene point.
    func scenePoint(fromModelOffset offset: SIMD3<Float>) -> SIMD3<Float> { position + scale * orientation.act(offset) }
    func modelOffset(fromScene point: SIMD3<Float>) -> SIMD3<Float> { orientation.inverse.act(point - position) / scale }
    private(set) var poseID = UUID()
    private var geometry = Geometry()
    fileprivate var springPose: VRMAvatar.SkinPose? {
        didSet {
            poseID = UUID()
            geometry = Geometry()
        }
    }

    init(id: UUID = UUID(), avatar: VRMAvatar, position: SIMD3<Float>) {
        self.id = id
        self.avatar = avatar
        self.position = position
    }

    // Together these two cover every field a view can show; a new field belongs to at least one.
    /// Placement and the presented pose. Every edit to the pose's inputs also replaces `poseID`.
    fileprivate func hasSamePose(as other: Self) -> Bool {
        poseID == other.poseID && position == other.position && rotationDegrees == other.rotationDegrees && scale == other.scale
    }

    /// Identity, the avatar and the authored edits that controls show.
    fileprivate func hasSameStructure(as other: Self) -> Bool {
        id == other.id && avatar.modelFingerprint == other.avatar.modelFingerprint && avatar.name == other.avatar.name &&
            customName == other.customName && avatar.size == other.avatar.size && scale == other.scale &&
            avatar.sceneResource == other.avatar.sceneResource &&
            edit == other.edit && lookTarget == other.lookTarget && followsPhotoCamera == other.followsPhotoCamera
    }

    // Posed triangles are a render cache and can be rebuilt from this exact pose.
    fileprivate func historyCopy() -> Self {
        var copy = self
        copy.geometry = Geometry()
        return copy
    }

    #if BALLOONBOX_OFFSCREEN
    func authorContacts(on surface: VRMAvatar.SurfaceAnchor.SurfacePoint) throws -> [VRMSpringBone.Contact] {
        guard let springPose else { return [] }
        return try avatar.anchorContacts(surface, pose: springPose.pose).map { contact in
            VRMSpringBone.Contact(node: contact.node, start: avatar.centeredModelPoint(contact.start),
                                  end: avatar.centeredModelPoint(contact.end), radius: contact.radius, kind: contact.kind)
        }
    }

    func localForceMarker(at surface: VRMAvatar.SurfaceAnchor.SurfacePoint) throws
        -> (position: SIMD3<Float>, normal: SIMD3<Float>)? {
        guard let springPose else { return nil }
        let vertices = try avatar.posedAnchorTriangle(surface, skinPose: springPose)
        let normal = simd_normalize(simd_cross(vertices[1] - vertices[0], vertices[2] - vertices[0]))
        let source = (0..<3).reduce(SIMD3<Float>.zero) { $0 + Float(surface.barycentric[$1]) * vertices[$1] }
        return (scenePoint(fromModelOffset: avatar.centeredModelPoint(source)), orientation.act(normal))
    }
    #endif

    func surfacePosition(_ surface: VRMAvatar.SurfaceAnchor.SurfacePoint) throws -> SIMD3<Float>? {
        guard surface.isValid, let index = avatar.sourcePart(for: surface) else { return nil }
        let part = try photoObjects()[index]
        guard surface.triangle < part.mesh.indices.count / 3 else { return nil }
        let first = surface.triangle * 3
        let point = (0..<3).reduce(SIMD3<Float>.zero) { sum, corner in
            sum + Float(surface.barycentric[corner]) * part.mesh.positions[Int(part.mesh.indices[first + corner])]
        }
        return part.position + part.orientation.act(point * part.size)
    }

    fileprivate mutating func applyMotionFrame(_ motion: VRMPhotoStage.Motion?) {
        textureTime = motion?.time ?? 0
        motionRotations = motion?.localRotations() ?? [:]
    }

    func prepareWorkspaceFrame() throws -> WorkspaceFrame {
        let parts = try photoObjects()
        return WorkspaceFrame(mesh: try VRMWorkspaceEntity.prepare(parts: parts), parts: parts)
    }

    static func prepareInitialWorkspaceFrames(_ subjects: [Self]) async {
        for subject in subjects {
            guard !Task.isCancelled else { return }
            if let frame = try? subject.prepareWorkspaceFrame() {
                subject.geometry.initialWorkspaceFrame.withLock { $0 = frame }
            }
        }
    }

    func takeInitialWorkspaceFrame() -> WorkspaceFrame? {
        geometry.initialWorkspaceFrame.withLock { frame in
            let prepared = frame
            frame = nil
            return prepared
        }
    }

    func photoObjects(photographyEye: SIMD3<Float>? = nil) throws -> [PhotoObject] {
        if followsPhotoCamera, let photographyEye, photographyEye != lookTarget {
            if let cached = geometry.photography.withLock({ $0 }), cached.eye == photographyEye {
                return cached.parts
            }
            let posed = try avatar.photoObjects(edit: edit, motionRotations: motionRotations, position: position, orientation: orientation,
                                               scale: scale, objectID: id, lookTarget: lookTarget, springPose: springPose,
                                               photographyEye: photographyEye, textureTime: textureTime)
            try Task.checkCancellation()
            // A fixed photograph keeps the same eye while its exposure, focus or depth is edited.
            geometry.photography.withLock { $0 = (photographyEye, posed) }
            return posed
        }
        return try geometry.parts.withLock { parts in
            if let parts { return parts }
            let posed = try avatar.photoObjects(edit: edit, motionRotations: motionRotations, position: position, orientation: orientation, scale: scale,
                                               objectID: id, lookTarget: lookTarget, springPose: springPose, textureTime: textureTime)
            parts = posed
            return posed
        }
    }

    fileprivate func springInput() throws -> VRMAvatar.SpringInput {
        try avatar.springInput(edit: edit, motionRotations: motionRotations, position: position, orientation: orientation,
                               scale: scale, lookTarget: lookTarget)
    }
}

@MainActor
@Observable
final class VRMPhotoStage {
    enum MotionFailure: LocalizedError {
        case changedSubject
        case noMatchingBones
        case invalidRig

        var errorDescription: String? {
            switch self {
            case .changedSubject: "当前人物已更换，请重新选择要应用动作的人物。"
            case .noMatchingBones: "当前人物没有可应用这段动作的骨骼。"
            case .invalidRig: "当前人物的骨骼变换无法用于此动作。"
            }
        }
    }

    struct Motion {
        /// Playback rates offered in the controls. Documents may hold any rate in `speedRange`.
        static let speeds: [Double] = [0.25, 0.5, 1, 1.5, 2]
        static let speedRange: ClosedRange<Double> = 0.1...4

        let name: String
        fileprivate let resource: SceneDocument.Resource?
        fileprivate let clip: VRMAnimation
        fileprivate let joints: [String: VRMAvatar.MotionJoint]
        /// One loaded clip. Observers that ignore the playing time compare this, not the clip.
        private let identity = UUID()
        /// Renewed when an edit (a scrub) sets the time; playback frames keep it.
        fileprivate var timeEdit = UUID()
        fileprivate(set) var time: Double
        fileprivate(set) var loops = true
        fileprivate(set) var speed = 1.0
        var duration: Double { clip.duration }
        var canPlay: Bool { duration.isFinite && duration > 0 }

        /// Everything the controls show except the time, which a playing motion changes every frame.
        fileprivate func hasSameStructure(as other: Self) -> Bool {
            identity == other.identity && loops == other.loops && speed == other.speed
        }

        /// The same clip, with no scrub between the two: only playback moved its time. Loop and rate may differ.
        fileprivate func sharesTimeline(with other: Self) -> Bool {
            identity == other.identity && timeEdit == other.timeEdit
        }

        /// `time` replaces the current time, as the unsaved-changes check does for a playing motion.
        fileprivate func documentRecord(at time: Double? = nil) -> SceneDocument.Avatar.Motion? {
            resource.map { SceneDocument.Avatar.Motion(resource: $0, time: time ?? self.time, loops: loops, speed: speed) }
        }

        fileprivate func localRotations() -> [Int: simd_quatf] {
            let values = clip.rotations(at: time)
            var rotations: [Int: simd_quatf] = [:]
            for bone in joints.keys.sorted() {
                guard let value = values[bone], let joint = joints[bone] else { continue }
                // Convert the normalized rotation back into this avatar's rest bone axes.
                let rest = joint.restWorld
                rotations[joint.index] = simd_normalize(rest.inverse * value * rest)
            }
            return rotations
        }
    }

    typealias SurfaceAnchor = VRMPosePlaybackSnapshot.Anchor

    fileprivate struct SpringPlayback {
        var simulation: VRMSpringBone.Simulation
        var input: VRMAvatar.SpringInput
        var forceNodes: Set<Int> = []

        mutating func setLocalForce(_ force: VRMLocalSpringForce?, for subject: VRMPhotoSubject) throws {
            var next: [Int: Float] = [:]
            var acceleration = SIMD3<Float>.zero
            if let force {
                guard force.isValid, let direction = force.unitDirection else { throw VRMSpringBone.Failure.invalidAcceleration }
                guard let targets = subject.avatar.localForceTargets(for: force.attachment) else {
                    throw VRMSpringBone.Failure.invalidForceTarget
                }
                next = targets
                if force.isEnabled { acceleration = subject.orientation.act(direction * force.magnitude) }
            }
            for old in forceNodes where next[old] == nil {
                try simulation.setExternalAcceleration(.zero, forJointNode: old)
            }
            for (node, weight) in next {
                try simulation.setExternalAcceleration(acceleration * weight, forJointNode: node)
            }
            forceNodes = Set(next.keys)
        }

        static func surfacePins(_ anchors: [SurfaceAnchor], for subject: VRMPhotoSubject) throws -> [Int: VRMSpringBone.Simulation.SurfacePin] {
            var pins: [Int: VRMSpringBone.Simulation.SurfacePin] = [:]
            for anchor in anchors {
                guard anchor.isValid, let joint = subject.avatar.springAnchorBinding(anchor.attachment) else {
                    throw VRMPosePlaybackSnapshot.Failure.unsupportedSpringSurface
                }
                if anchor.isEnabled {
                    guard pins[joint.node] == nil else { throw VRMPosePlaybackSnapshot.Failure.duplicateSpringAnchor }
                    let target = subject.position + subject.orientation.act(anchor.targetInModel)
                    pins[joint.node] = .init(binding: joint.binding, target: target)
                }
            }
            return pins
        }

        mutating func setAnchors(_ anchors: [SurfaceAnchor], for subject: VRMPhotoSubject, rebase: Bool = true) throws {
            try simulation.setSurfacePins(Self.surfacePins(anchors, for: subject), rebase: rebase)
        }

        func displayedPose() throws -> VRMAvatar.SkinPose {
            input.skinPose(try simulation.displayedPose(input.worldMatrices))
        }

        mutating func sample(elapsed: Double, paused: Bool, refresh: Bool) throws -> VRMAvatar.SkinPose? {
            let previous = simulation.stepCount
            let world = try simulation.update(pose: input.worldMatrices, elapsed: elapsed, isPaused: paused,
                                              refreshPresentation: refresh)
            return refresh || simulation.stepCount != previous ? input.skinPose(world) : nil
        }
    }

    fileprivate struct UnavailableMotion {
        let record: SceneDocument.Avatar.Motion
        var checkpoint: VRMSpringBone.Checkpoint?
    }

    /// What a playing motion stands for in the unsaved-changes check: its time and spring checkpoint when play
    /// started or the project was last saved. Playback is transport, like a media player's, not an edit.
    fileprivate struct PlaybackBaseline {
        let time: Double
        let springCheckpoint: VRMSpringBone.Checkpoint?
        /// False once the simulation has run since: stepped springs are a physics change and compare as they are.
        var holdsSpring: Bool
    }

    struct DocumentAvatarRestore {
        fileprivate let id: UUID
        fileprivate var subject: VRMPhotoSubject?
        fileprivate var motion: Motion?
        fileprivate var unavailableMotion: UnavailableMotion?
        fileprivate var spring: SpringPlayback?
        fileprivate var springError: String?
        fileprivate var unavailable: SceneDocument.Avatar?
        fileprivate var selectedPoseLimb: VRMLimbPose.Limb?
        fileprivate var anchors: [SurfaceAnchor] = []
        fileprivate var penetratingAnchorIDs: Set<UUID> = []
        fileprivate var localForce: VRMLocalSpringForce?
        /// History only: the baseline of a motion that was playing at this boundary.
        fileprivate var playbackBaseline: PlaybackBaseline?
    }

    struct HistoryState {
        fileprivate let avatars: [DocumentAvatarRestore]
        fileprivate let activeID: UUID?

        func hasSameRuntimeDisposition(as other: Self) -> Bool {
            activeID == other.activeID &&
                avatars.map(\.unavailable) == other.avatars.map(\.unavailable) &&
                avatars.map { $0.unavailableMotion?.record } == other.avatars.map { $0.unavailableMotion?.record } &&
                avatars.map(\.springError) == other.avatars.map(\.springError)
        }

        /// A scrub renews the timeline token even when it ends where it began, so a boundary taken before
        /// it must not stand in for one taken after (BX-40 keeps playback only on a shared timeline).
        func sharesMotionTimelines(with other: Self) -> Bool {
            avatars.map { $0.motion?.timeEdit } == other.avatars.map { $0.motion?.timeEdit }
        }
    }

    @Observable
    fileprivate final class Character {
        @ObservationIgnored private var subjectStorage: VRMPhotoSubject?
        /// Changes with the subject's identity, avatar or authored edits.
        private(set) var subjectStructureRevision = 0
        /// Changes with the placement or presented pose: what a drag, a motion or a spring step changes.
        private(set) var subjectPoseRevision = 0

        /// Reading this observes the whole subject. Readers that show no placement or pose read
        /// `subjectIgnoringPose`; the workspace viewport applies poses itself.
        var subject: VRMPhotoSubject? {
            get {
                _ = subjectStructureRevision
                _ = subjectPoseRevision
                return subjectStorage
            }
            set {
                let previous = subjectStorage
                subjectStorage = newValue
                switch (previous, newValue) {
                case (nil, nil):
                    break
                case let (previous?, next?):
                    if !previous.hasSameStructure(as: next) { subjectStructureRevision &+= 1 }
                    if !previous.hasSamePose(as: next) { subjectPoseRevision &+= 1 }
                default:
                    subjectStructureRevision &+= 1
                    subjectPoseRevision &+= 1
                }
            }
        }

        /// The current subject, observing its structure only. Its placement and pose are current but untracked.
        var subjectIgnoringPose: VRMPhotoSubject? {
            _ = subjectStructureRevision
            return subjectStorage
        }

        @ObservationIgnored private var motionStorage: Motion?
        /// Changes with the clip, its loop or its rate.
        private(set) var motionStructureRevision = 0
        /// Changes with the motion time: a scrub or each playing frame.
        private(set) var motionTimeRevision = 0

        /// Reading this observes the motion time too. Controls that show no time read `motionIgnoringTime`.
        var motion: Motion? {
            get {
                _ = motionStructureRevision
                _ = motionTimeRevision
                return motionStorage
            }
            set {
                let previous = motionStorage
                motionStorage = newValue
                switch (previous, newValue) {
                case (nil, nil):
                    break
                case let (previous?, next?):
                    if !previous.hasSameStructure(as: next) { motionStructureRevision &+= 1 }
                    if previous.time != next.time { motionTimeRevision &+= 1 }
                default:
                    motionStructureRevision &+= 1
                    motionTimeRevision &+= 1
                }
            }
        }

        /// The current motion, observing its clip and settings only. Its time is current but untracked.
        var motionIgnoringTime: Motion? {
            _ = motionStructureRevision
            return motionStorage
        }

        /// Playback is not an edit. Documents and relinking install new characters, so they open paused.
        /// History carries it over when the restored state keeps the clip and no scrub intervenes (BX-40).
        var isPlayingMotion = false
        /// A held time slider owns the time; playback continues from the released time.
        @ObservationIgnored var holdsMotionPlayback = false
        /// Read only while the motion plays. An edit, including a scrub, drops it.
        @ObservationIgnored var playbackBaseline: PlaybackBaseline?
        var unavailableMotion: UnavailableMotion?
        var springError: String?
        let unavailable: SceneDocument.Avatar?
        var selectedPoseLimb: VRMLimbPose.Limb?
        @ObservationIgnored private var anchorStorage: [SurfaceAnchor]
        /// Changes when an anchor is added, removed, reattached or switched on or off.
        private(set) var anchorStructureRevision = 0
        /// Changes when an anchor's target moves: what a marker drag changes on every event.
        private(set) var anchorTargetRevision = 0

        /// Reading this observes the targets too. Views that show no target read `anchorsIgnoringTargets`;
        /// the workspace viewport follows anchors itself.
        var anchors: [SurfaceAnchor] {
            get {
                _ = anchorStructureRevision
                _ = anchorTargetRevision
                return anchorStorage
            }
            set {
                let previous = anchorStorage
                anchorStorage = newValue
                if previous.map(\.id) != newValue.map(\.id) || previous.map(\.attachment) != newValue.map(\.attachment) ||
                    previous.map(\.isEnabled) != newValue.map(\.isEnabled) {
                    anchorStructureRevision &+= 1
                }
                if previous.map(\.targetInModel) != newValue.map(\.targetInModel) { anchorTargetRevision &+= 1 }
            }
        }

        /// The current anchors, observing which there are but not where their targets are.
        var anchorsIgnoringTargets: [SurfaceAnchor] {
            _ = anchorStructureRevision
            return anchorStorage
        }

        /// The current anchors, unobserved.
        var anchorsIgnoringChanges: [SurfaceAnchor] { anchorStorage }
        var penetratingAnchorIDs: Set<UUID>
        var localForce: VRMLocalSpringForce?
        @ObservationIgnored var spring: SpringPlayback?
        @ObservationIgnored var motionLoadID = UUID()

        let id: UUID

        init(_ restored: DocumentAvatarRestore) {
            id = restored.id
            subjectStorage = restored.subject
            motionStorage = restored.motion
            unavailableMotion = restored.unavailableMotion
            spring = restored.spring
            springError = restored.springError
            unavailable = restored.unavailable
            anchorStorage = restored.anchors
            penetratingAnchorIDs = restored.penetratingAnchorIDs
            localForce = restored.localForce
            if let limb = restored.selectedPoseLimb, subject?.avatar.limbJointIndices(limb) != nil {
                selectedPoseLimb = limb
            }
        }

        func historyState() -> DocumentAvatarRestore {
            DocumentAvatarRestore(id: id, subject: subject?.historyCopy(), motion: motion, unavailableMotion: unavailableMotion,
                                  spring: spring, springError: springError, unavailable: unavailable,
                                  selectedPoseLimb: selectedPoseLimb, anchors: anchors,
                                  penetratingAnchorIDs: penetratingAnchorIDs, localForce: localForce,
                                  playbackBaseline: isPlayingMotion ? playbackBaseline : nil)
        }

        var documentSpringCheckpoint: VRMSpringBone.Checkpoint? {
            unavailableMotion == nil ? spring?.simulation.checkpoint : unavailableMotion?.checkpoint
        }

        /// `holdingPlayback` reads a playing motion at its baseline, for the unsaved-changes check only.
        func documentRecord(includingCheckpoint: Bool, holdingPlayback: Bool = false) throws -> SceneDocument.Avatar {
            guard let subject else {
                guard let unavailable else { throw SceneDocument.DocumentError.invalidContents }
                return unavailable
            }
            guard let resource = subject.avatar.sceneResource else {
                throw PhotoCheckError("无法保存「\(subject.name)」的原文件引用，请重新导入该VRM。")
            }
            let held = holdingPlayback && isPlayingMotion ? playbackBaseline : nil
            var motionRecord = unavailableMotion?.record
            if let motion {
                guard let record = motion.documentRecord(at: held?.time) else {
                    throw PhotoCheckError("无法保存「\(motion.name)」的原文件引用，请重新导入该VRM动作。")
                }
                motionRecord = record
            }
            let checkpoint: VRMSpringBone.Checkpoint?
            if !includingCheckpoint {
                checkpoint = nil
            } else if let held, held.holdsSpring {
                checkpoint = held.springCheckpoint
            } else {
                checkpoint = documentSpringCheckpoint
            }
            return SceneDocument.Avatar(id: subject.id, resource: resource, name: subject.customName, position: subject.position,
                                        rotationDegrees: subject.rotationDegrees, angles: subject.edit.angles,
                                        expressions: subject.edit.expressions, lookTarget: subject.lookTarget,
                                        springCheckpoint: checkpoint, motion: motionRecord,
                                        followsPhotoCamera: subject.followsPhotoCamera ? true : nil,
                                        selectedPoseLimb: selectedPoseLimb,
                                        springPaused: spring?.simulation.isLocallyPaused == true ? true : nil,
                                        anchors: anchors.isEmpty ? nil : anchors, springForce: localForce,
                                        scale: subject.scale == 1 ? nil : subject.scale)
        }
    }

    private var characters: [UUID: Character] = [:]
    private var order: [UUID] = []
    private(set) var activeID: UUID?
    private var active: Character? { activeID.flatMap { characters[$0] } }
    var subject: VRMPhotoSubject? { active?.subject }
    /// The active subject, observing its structure only; its placement and pose are current but untracked.
    var subjectIgnoringPose: VRMPhotoSubject? { active?.subjectIgnoringPose }
    var characterIDs: [UUID] { order }
    var subjects: [VRMPhotoSubject] { order.compactMap { characters[$0]?.subject } }
    /// Like `subjects`, observing each character's identity and edits but not its placement or pose.
    var subjectsIgnoringPose: [VRMPhotoSubject] { order.compactMap { characters[$0]?.subjectIgnoringPose } }
    var selectedPoseLimb: VRMLimbPose.Limb? { active?.selectedPoseLimb }
    var motion: Motion? { active?.motion }
    /// Observes the motion time, which changes on every playing frame. Only views that show the time read this.
    func motion(for id: UUID) -> Motion? { characters[id]?.motion }
    /// The motion's clip and settings; its time is current but untracked.
    func motionIgnoringTime(for id: UUID) -> Motion? { characters[id]?.motionIgnoringTime }
    func isPlayingMotion(for id: UUID) -> Bool { characters[id]?.isPlayingMotion == true }
    /// Characters whose motion is playing, in scene order.
    var playingMotionIDs: [UUID] { order.filter { characters[$0]?.isPlayingMotion == true } }
    /// Counts displayed playback frames, so photography can sample a playing motion as it does spring steps.
    @ObservationIgnored private(set) var motionFrameCount = 0
    var unavailableDocumentMotion: SceneDocument.Avatar.Motion? { active?.unavailableMotion?.record }
    #if BALLOONBOX_OFFSCREEN
    var unavailableDocumentAvatar: SceneDocument.Avatar? { active?.unavailable ?? unavailableDocumentAvatars.first }
    #endif
    var unavailableDocumentAvatars: [SceneDocument.Avatar] { order.compactMap { characters[$0]?.unavailable } }
    var unavailableResourceNames: [String] {
        order.compactMap { id in
            guard let character = characters[id] else { return nil }
            return character.unavailable?.resource.filename ?? character.unavailableMotion?.record.resource.filename
        }
    }
    /// Changes with any avatar edit, including each drag event's placement.
    private(set) var revision = UUID() {
        didSet {
            if !isApplyingSubjectEdit { springStateRevision &+= 1 }
            // Playing frames leave this unchanged. Anything that does change it, a scrub included, is an edit.
            for character in characters.values where character.playbackBaseline != nil { character.playbackBaseline = nil }
        }
    }
    /// Changes with `revision` except for subject edits (`applyEdit`) and anchor moves, which keep each character's
    /// spring playback and its local pause. Spring status views read this, so a drag skips them.
    private var springStateRevision = 0
    @ObservationIgnored private var isApplyingSubjectEdit = false
    var springError: String? { active?.springError }
    #if BALLOONBOX_OFFSCREEN
    var springStepCount: Int? { active?.spring?.simulation.stepCount }
    #endif
    var springStepCounts: [UUID: Int] { characters.compactMapValues { $0.spring?.simulation.stepCount } }
    @ObservationIgnored private var isPaused = false

    func subject(withID id: UUID) -> VRMPhotoSubject? { characters[id]?.subject }
    /// Like `subject(withID:)`, observing the subject's structure only; its placement and pose are current but untracked.
    func subjectIgnoringPose(withID id: UUID) -> VRMPhotoSubject? { characters[id]?.subjectIgnoringPose }
    func unavailableAvatar(withID id: UUID) -> SceneDocument.Avatar? { characters[id]?.unavailable }
    func contains(_ id: UUID) -> Bool { characters[id] != nil }

    func hasSpringPlayback(for id: UUID) -> Bool {
        _ = springStateRevision
        return characters[id]?.spring != nil
    }

    func isSpringPaused(for id: UUID) -> Bool {
        _ = springStateRevision
        return characters[id]?.spring?.simulation.isLocallyPaused == true
    }

    func setSpringPaused(_ paused: Bool, for id: UUID) {
        guard let character = characters[id], let current = character.spring?.simulation.isLocallyPaused,
              current != paused else { return }
        character.spring?.simulation.setLocallyPaused(paused)
        revision = UUID()
    }

    struct SpringTailEdit {
        let actor: UUID
        let node: Int
        let frame: VRMSpringBone.Simulation.SwingDragFrame
        fileprivate let subject: VRMPhotoSubject
        fileprivate let playback: SpringPlayback
        fileprivate let penetratingAnchorIDs: Set<UUID>
        fileprivate let unavailableMotion: UnavailableMotion?
    }

    func beginSpringTailEdit(for node: Int, actor id: UUID) throws -> SpringTailEdit? {
        guard let entry = characters[id], entry.subject != nil, entry.spring != nil else { return nil }
        // The drag restores this pose on every event. Grabbing a tail holds a playing motion's frame.
        if entry.isPlayingMotion { entry.isPlayingMotion = false }
        guard let subject = entry.subject, let playback = entry.spring,
              let frame = try playback.simulation.swingDragFrame(for: node, authored: playback.input.worldMatrices) else { return nil }
        // The drag works in the scene; the swing angles only read directions, which a uniform scale keeps.
        return SpringTailEdit(actor: id, node: node, frame: frame.scaled(about: subject.position, by: subject.scale), subject: subject,
                              playback: playback, penetratingAnchorIDs: entry.penetratingAnchorIDs,
                              unavailableMotion: entry.unavailableMotion)
    }

    func updateSpringTail(_ edit: SpringTailEdit, toward target: SIMD3<Float>?) throws {
        guard let entry = characters[edit.actor], let current = entry.subject, entry.spring?.simulation.isLocallyPaused == true,
              current.position == edit.subject.position, current.rotationDegrees == edit.subject.rotationDegrees,
              current.scale == edit.subject.scale else {
            throw VRMSpringBone.Failure.springPoseRequiresPause
        }
        if let target, let angles = edit.frame.angles(toward: target),
           angles != edit.playback.simulation.swingAngles(for: edit.node) {
            try publishSpringPose(angles, for: edit.node, character: entry, subject: edit.subject, playback: edit.playback)
        } else if current.poseID != edit.subject.poseID {
            entry.subject = edit.subject
            entry.spring = edit.playback
            if entry.penetratingAnchorIDs != edit.penetratingAnchorIDs { entry.penetratingAnchorIDs = edit.penetratingAnchorIDs }
            entry.unavailableMotion = edit.unavailableMotion
            publishPausedSpringRevision()
        }
    }

    func springTailChanged(_ edit: SpringTailEdit) -> Bool { characters[edit.actor]?.subject?.poseID != edit.subject.poseID }

    /// In scene coordinates, at the person's scale. Observes the person's structure only: the workspace viewport reads
    /// this while SwiftUI updates it and follows the presented pose itself.
    func displayedSpringSegment(for node: Int, actor id: UUID) throws -> (head: SIMD3<Float>, tail: SIMD3<Float>)? {
        guard let character = characters[id], let subject = character.subjectIgnoringPose, let playback = character.spring,
              let segment = try playback.simulation.displayedSegment(for: node, authored: playback.input.worldMatrices) else { return nil }
        return (subject.scenePoint(fromPerson: segment.head), subject.scenePoint(fromPerson: segment.tail))
    }

    func springSwingAngles(for node: Int, actor id: UUID) -> SIMD2<Float>? {
        _ = revision
        guard let solver = characters[id]?.spring?.simulation, solver.isLocallyPaused else { return nil }
        return solver.swingAngles(for: node)
    }

    func setSpringSwing(_ angles: SIMD2<Float>, for node: Int, actor id: UUID) throws {
        guard let character = characters[id], let subject = character.subject, let playback = character.spring else {
            throw VRMSpringBone.Failure.invalidForceTarget
        }
        try publishSpringPose(angles, for: node, character: character, subject: subject, playback: playback)
    }

    private func publishSpringPose(_ angles: SIMD2<Float>, for node: Int, character: Character,
                                   subject: VRMPhotoSubject, playback: SpringPlayback) throws {
        guard playback.simulation.swingAngles(for: node) != angles else { return }
        var subject = subject
        var playback = playback
        try playback.simulation.setPausedSwing(angles, for: node, authored: playback.input.worldMatrices)
        subject.springPose = try playback.displayedPose()
        let penetrations = try subject.avatar.penetratingAnchors(character.anchorsIgnoringChanges, skinPose: subject.springPose)
        // A hair tail drag comes through here on every event. Write observed fields only when they change, and keep the
        // spring status views: posing a paused joint keeps the person's spring playback and its local pause.
        if character.unavailableMotion?.checkpoint != nil { character.unavailableMotion?.checkpoint = nil }
        character.spring = playback
        character.subject = subject
        if character.penetratingAnchorIDs != penetrations { character.penetratingAnchorIDs = penetrations }
        publishPausedSpringRevision()
    }

    /// A paused joint's new pose is an edit (`revision`) that leaves the spring status alone, as subject edits do.
    private func publishPausedSpringRevision() {
        isApplyingSubjectEdit = true
        revision = UUID()
        isApplyingSubjectEdit = false
    }

    func localSpringForce(for id: UUID) -> VRMLocalSpringForce? { characters[id]?.localForce }

    struct PreparedLocalForce {
        fileprivate let id: UUID
        fileprivate let poseID: UUID
        fileprivate let force: VRMLocalSpringForce?
        fileprivate let playback: SpringPlayback
    }

    func prepareLocalSpringForce(_ force: VRMLocalSpringForce?, for id: UUID) throws -> PreparedLocalForce {
        guard let character = characters[id], let subject = character.subject, var playback = character.spring else {
            throw VRMSpringBone.Failure.invalidForceTarget
        }
        try playback.setLocalForce(force, for: subject)
        return PreparedLocalForce(id: id, poseID: subject.poseID, force: force, playback: playback)
    }

    func applyLocalSpringForce(_ prepared: PreparedLocalForce) throws {
        guard let character = characters[prepared.id], character.subject?.poseID == prepared.poseID else {
            throw VRMPosePreset.Failure.changedSubject
        }
        guard character.localForce != prepared.force else { return }
        character.localForce = prepared.force
        character.spring = prepared.playback
    }

    var anchorPenetrationActorIDs: Set<UUID> {
        Set(characters.values.filter { !$0.penetratingAnchorIDs.isEmpty }.map(\.id))
    }

    func penetratingAnchorIDs(for id: UUID) -> Set<UUID> { characters[id]?.penetratingAnchorIDs ?? [] }

    func anchors(for id: UUID) -> [SurfaceAnchor] { characters[id]?.anchors ?? [] }
    /// Like `anchors(for:)`, observing which anchors there are but not their targets, which a marker drag moves.
    func anchorsIgnoringTargets(for id: UUID) -> [SurfaceAnchor] { characters[id]?.anchorsIgnoringTargets ?? [] }
    /// The current anchors, unobserved: for the workspace viewport, which follows them itself.
    func anchorsIgnoringChanges(for id: UUID) -> [SurfaceAnchor] { characters[id]?.anchorsIgnoringChanges ?? [] }

    func makeSurfaceAnchor(_ attachment: SurfaceAnchor.SurfacePoint, at worldPoint: SIMD3<Float>,
                           for id: UUID) throws -> SurfaceAnchor {
        guard let subject = subject(withID: id), subject.avatar.springAnchorBinding(attachment) != nil else {
            throw VRMPosePlaybackSnapshot.Failure.unsupportedSpringSurface
        }
        return SurfaceAnchor(id: UUID(), attachment: attachment,
            targetInModel: subject.modelOffset(fromScene: worldPoint), isEnabled: true)
    }

    struct PreparedSurfaceAnchors {
        fileprivate let id: UUID
        fileprivate let startingPoseID: UUID
        fileprivate let anchors: [SurfaceAnchor]
        fileprivate let playback: SpringPlayback
        fileprivate let displayed: VRMAvatar.SkinPose?
        fileprivate let penetratingAnchorIDs: Set<UUID>
    }

    func prepareSurfaceAnchors(_ anchors: [SurfaceAnchor], for id: UUID) throws -> PreparedSurfaceAnchors {
        guard let character = characters[id], let subject = character.subject, var playback = character.spring,
              Set(anchors.map(\.id)).count == anchors.count else { throw VRMPosePlaybackSnapshot.Failure.invalidAttachment }
        try playback.setAnchors(anchors, for: subject)
        let oldPins = character.anchors.filter(\.isEnabled)
        let newPins = anchors.filter(\.isEnabled)
        let displayed = oldPins == newPins ? nil : try playback.displayedPose()
        let penetrations = displayed == nil ? character.penetratingAnchorIDs :
            try subject.avatar.penetratingAnchors(anchors, skinPose: displayed)
        return PreparedSurfaceAnchors(id: id, startingPoseID: subject.poseID, anchors: anchors,
                                      playback: playback, displayed: displayed, penetratingAnchorIDs: penetrations)
    }

    func applySurfaceAnchors(_ prepared: PreparedSurfaceAnchors) throws {
        guard let character = characters[prepared.id], var subject = character.subject,
              subject.poseID == prepared.startingPoseID else { throw VRMPosePreset.Failure.changedSubject }
        guard character.anchors != prepared.anchors else { return }
        // A marker drag comes through here on every event. Write observed fields only when they change, and keep
        // the spring status views: moving anchors keeps the person's spring playback and its local pause.
        character.anchors = prepared.anchors
        if character.penetratingAnchorIDs != prepared.penetratingAnchorIDs {
            character.penetratingAnchorIDs = prepared.penetratingAnchorIDs
        }
        character.spring = prepared.playback
        if let displayed = prepared.displayed {
            subject.springPose = displayed
            if character.springError != nil { character.springError = nil }
            character.subject = subject
            isApplyingSubjectEdit = true
            revision = UUID()
            isApplyingSubjectEdit = false
        }
    }

    // A model fingerprint can identify a source asset shared by several characters.
    func poseSubjects(matching modelFingerprint: String) -> [VRMPhotoSubject] {
        subjects.filter { $0.avatar.modelFingerprint == modelFingerprint.lowercased() }
    }

    func selectSubject(_ id: UUID) {
        guard activeID != id, contains(id) else { return }
        activeID = id
    }

    /// A valid name that differs from the file's own; the file's name itself, or nothing usable, is no custom name.
    fileprivate static func customName(_ name: String?, for avatar: VRMAvatar) -> String? {
        guard let name = name.flatMap(SceneState.validObjectName), name != avatar.name else { return nil }
        return name
    }

    /// Renames one person. The name is for display only: poses, drops and relinks still match by file content.
    @discardableResult
    func renameSubject(_ id: UUID, to input: String) -> Bool {
        guard let character = characters[id], var subject = character.subject,
              let name = SceneState.validObjectName(input), name != subject.name else { return false }
        subject.customName = Self.customName(name, for: subject.avatar)
        character.subject = subject
        revision = UUID()
        return true
    }

    func load(from url: URL, rightEdge: Float) async throws {
        let avatar = try await Self.prepareImport(from: url)
        try Task.checkCancellation()
        try installImportedAvatar(avatar, rightEdge: rightEdge)
    }

    static func prepareImport(from url: URL) async throws -> VRMAvatar {
        try await readAvatar(from: url)
    }

    var rightEdge: Float {
        subjects.reduce(0) { edge, subject in
            let localX = subject.orientation.inverse.act([1, 0, 0])
            let halfWidth = simd_dot(simd_abs(localX), subject.size) / 2
            return max(edge, subject.position.x + halfWidth)
        }
    }

    @discardableResult
    func installImportedAvatar(_ avatar: VRMAvatar, rightEdge: Float) throws -> UUID {
        let edge = max(rightEdge, self.rightEdge)
        let subject = VRMPhotoSubject(avatar: avatar, position: [edge + 0.20 + avatar.size.x / 2, avatar.size.y / 2, 0])
        let restored = try Self.prepareSubject(subject, paused: isPaused)
        let character = Character(restored)
        order.append(subject.id)
        characters[subject.id] = character
        activeID = subject.id
        revision = UUID()
        return subject.id
    }

    func makeDocumentAvatars(includingCheckpoint: Bool = false, holdingPlayback: Bool = false) throws -> [SceneDocument.Avatar] {
        try order.compactMap {
            try characters[$0]?.documentRecord(includingCheckpoint: includingCheckpoint, holdingPlayback: holdingPlayback)
        }
    }

    /// After a save, a playing motion stands for the time and springs the file now holds.
    func rememberSavedPlayback(_ saved: [SceneDocument.Avatar]) {
        let records = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for character in characters.values where character.isPlayingMotion {
            character.playbackBaseline = records[character.id].flatMap { record in
                record.motion.map { PlaybackBaseline(time: $0.time, springCheckpoint: record.springCheckpoint, holdsSpring: isPaused) }
            }
        }
    }

    private static func prepareDocumentAvatar(_ saved: SceneDocument.Avatar, paused: Bool) async throws -> DocumentAvatarRestore {
        do {
            let avatar = try await readAvatar(from: saved.resource.resolve(), sceneResource: saved.resource)
            return try await restoreDocumentAvatar(saved, avatar: avatar, paused: paused)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return DocumentAvatarRestore(id: saved.id, unavailable: saved)
        }
    }

    static func prepareRelinkedAvatar(_ saved: SceneDocument.Avatar, to url: URL, paused: Bool) async throws -> DocumentAvatarRestore {
        guard let digest = saved.resource.sha256 else { throw SceneDocument.DocumentError.identityUnverified }
        let reference = try SceneDocument.Resource.capture(url, sha256: digest)
        let avatar = try await readAvatar(from: url, sceneResource: reference)
        return try await restoreDocumentAvatar(saved, avatar: avatar, paused: paused)
    }

    private static func restoreDocumentAvatar(_ saved: SceneDocument.Avatar, avatar: VRMAvatar,
                                              paused: Bool) async throws -> DocumentAvatarRestore {
        try Task.checkCancellation()
        guard Set(saved.angles.keys).isSubset(of: avatar.bones),
              Set(saved.expressions.keys).isSubset(of: avatar.expressions),
              saved.lookTarget == nil || avatar.supportsLookAt else { throw SceneDocument.DocumentError.invalidContents }
        var subject = VRMPhotoSubject(id: saved.id, avatar: avatar, position: saved.position)
        subject.customName = Self.customName(saved.name, for: avatar)
        subject.rotationDegrees = saved.rotationDegrees
        subject.scale = saved.scale ?? 1
        subject.edit = VRMAvatar.Edit(angles: saved.angles, expressions: saved.expressions)
        subject.lookTarget = saved.lookTarget
        subject.followsPhotoCamera = saved.followsPhotoCamera == true && avatar.supportsLookAt
        var motion: Motion?
        var unavailableMotion: UnavailableMotion?
        if let record = saved.motion {
            do {
                let loaded = try await readMotion(from: record.resource.resolve(), avatar: avatar,
                                                  sceneResource: record.resource, saved: record)
                subject.applyMotionFrame(loaded)
                motion = loaded
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                unavailableMotion = UnavailableMotion(record: record, checkpoint: saved.springCheckpoint)
            }
        }
        // The spring checkpoint was captured against the combined motion and manual pose.
        let checkpoint = unavailableMotion == nil ? saved.springCheckpoint : nil
        var restored = try prepareSubject(subject, paused: paused, checkpoint: checkpoint,
                                          locallyPaused: saved.springPaused == true, anchors: saved.anchors ?? [],
                                          localForce: saved.springForce)
        restored.motion = motion
        restored.unavailableMotion = unavailableMotion
        restored.selectedPoseLimb = saved.selectedPoseLimb
        return restored
    }

    static func prepareDocumentAvatars(_ saved: [SceneDocument.Avatar], paused: Bool) async throws -> [DocumentAvatarRestore] {
        var restored: [DocumentAvatarRestore] = []
        for avatar in saved {
            restored.append(try await prepareDocumentAvatar(avatar, paused: paused))
        }
        return restored
    }

    static func restoredWorkspaceSubjects(_ restored: [DocumentAvatarRestore]) -> [VRMPhotoSubject] {
        restored.compactMap(\.subject)
    }

    func historyState() -> HistoryState {
        HistoryState(avatars: order.compactMap { characters[$0]?.historyState() }, activeID: activeID)
    }

    /// Playback is transport, not an edit (BX-40). A person keeps the current time and playing state when the
    /// restored state has the same clip and no scrub lies between; everything else, loop and rate included,
    /// is restored, and the springs follow the restored physics. A changed or cleared clip, a scrub, or a person
    /// who leaves or returns restores the recorded time, paused.
    func applyHistory(_ state: HistoryState) {
        let live = characters
        let restored = state.avatars.map { record in
            var record = record
            record.subject = record.subject?.historyCopy()
            return record
        }
        applyDocumentAvatars(restored, activeID: state.activeID, paused: true)
        for record in state.avatars {
            guard let previous = live[record.id], let character = characters[record.id],
                  let current = previous.motionIgnoringTime, let target = character.motionIgnoringTime,
                  current.sharesTimeline(with: target) else { continue }
            // The unsaved-changes baseline stands for the restored state, never for a later live one: the
            // boundary's own baseline if it was playing, otherwise the restored time and springs before the
            // kept frame re-poses them.
            let restoredBaseline = record.playbackBaseline ??
                PlaybackBaseline(time: target.time, springCheckpoint: character.documentSpringCheckpoint, holdsSpring: true)
            showMotionFrame(at: current.time, on: character, recordsRevision: false)
            character.holdsMotionPlayback = previous.holdsMotionPlayback
            character.isPlayingMotion = previous.isPlayingMotion
            character.playbackBaseline = previous.isPlayingMotion ? restoredBaseline : nil
        }
    }

    func applyDocumentAvatars(_ restored: [DocumentAvatarRestore], activeID: UUID?, paused: Bool) {
        let installed = restored.map(Character.init)
        self.order = installed.map(\.id)
        self.characters = Dictionary(uniqueKeysWithValues: installed.map { ($0.id, $0) })
        self.activeID = activeID.flatMap { subject(withID: $0) == nil ? nil : $0 } ?? defaultActiveID
        isPaused = paused
        revision = UUID()
    }

    func applyRelinkedAvatar(_ restored: DocumentAvatarRestore) {
        let character = Character(restored)
        characters[character.id] = character
        if active?.subject == nil { activeID = character.id }
        revision = UUID()
    }

    private var defaultActiveID: UUID? {
        order.last { characters[$0]?.subject != nil } ?? order.last
    }

    private static func readAvatar(from url: URL, sceneResource: SceneDocument.Resource? = nil) async throws -> VRMAvatar {
        let worker = Task.detached(priority: .userInitiated) { try VRMAvatar.load(from: url, sceneResource: sceneResource) }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    /// A new import starts at 0, looping at 1×; a saved record restores its time, loop and rate.
    private static func readMotion(from url: URL, avatar: VRMAvatar, sceneResource: SceneDocument.Resource? = nil,
                                   saved: SceneDocument.Avatar.Motion? = nil) async throws -> Motion {
        let loaded = try await readClip(from: url, sceneResource: sceneResource)
        try Task.checkCancellation()
        return try motion(loaded, from: url, avatar: avatar, saved: saved)
    }

    private static func readClip(from url: URL, sceneResource: SceneDocument.Resource?) async throws
        -> (clip: VRMAnimation, resource: SceneDocument.Resource?) {
        let worker = Task.detached(priority: .userInitiated) { try VRMAnimation.load(from: url, sceneResource: sceneResource) }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private static func motion(_ loaded: (clip: VRMAnimation, resource: SceneDocument.Resource?), from url: URL,
                               avatar: VRMAvatar, saved: SceneDocument.Avatar.Motion?) throws -> Motion {
        let time = saved?.time ?? 0
        guard (0...loaded.clip.duration).contains(time) else { throw SceneDocument.DocumentError.invalidContents }
        let joints = try avatar.motionJoints(loaded.clip.boneNames)
        return Motion(name: loaded.resource?.filename ?? url.lastPathComponent, resource: loaded.resource,
                      clip: loaded.clip, joints: joints, time: time, loops: saved?.isLooping ?? true,
                      speed: saved?.playbackSpeed ?? 1)
    }

    private static func prepareSubject(_ snapshot: VRMPhotoSubject, paused: Bool,
                                       checkpoint: VRMSpringBone.Checkpoint? = nil,
                                       locallyPaused: Bool = false,
                                       anchors: [SurfaceAnchor] = [], localForce: VRMLocalSpringForce? = nil) throws -> DocumentAvatarRestore {
        var subject = snapshot
        var restored = DocumentAvatarRestore(id: snapshot.id, anchors: anchors, localForce: localForce)
        if localForce != nil && subject.avatar.springRig == nil { throw VRMSpringBone.Failure.invalidForceTarget }
        if !anchors.isEmpty && subject.avatar.springRig == nil {
            throw VRMPosePlaybackSnapshot.Failure.unsupportedSpringSurface
        }
        if let checkpoint {
            guard let rig = subject.avatar.springRig else { throw VRMSpringBone.Failure.invalidCheckpoint }
            var simulation = try VRMSpringBone.Simulation(rig: rig, checkpoint: checkpoint)
            if locallyPaused { simulation.setLocallyPaused(true) }
            let input = try subject.springInput()
            var playback = SpringPlayback(simulation: simulation, input: input)
            try playback.setAnchors(anchors, for: subject, rebase: false)
            try playback.setLocalForce(localForce, for: subject)
            subject.springPose = try playback.displayedPose()
            restored.spring = playback
        } else if let rig = subject.avatar.springRig {
            do {
                var initial = SpringPlayback(simulation: VRMSpringBone.Simulation(rig: rig), input: try subject.springInput())
                try initial.setAnchors(anchors, for: subject)
                try initial.setLocalForce(localForce, for: subject)
                subject.springPose = try initial.sample(elapsed: 0, paused: paused, refresh: true)
                if locallyPaused { initial.simulation.setLocallyPaused(true) }
                restored.spring = initial
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if !anchors.isEmpty || localForce != nil { throw error }
                restored.springError = error.localizedDescription
            }
        }
        restored.subject = subject
        restored.penetratingAnchorIDs = try subject.avatar.penetratingAnchors(anchors, skinPose: subject.springPose)
        return restored
    }

    func remove() {
        if let activeID { remove(activeID) }
    }

    func remove(_ id: UUID) {
        guard characters.removeValue(forKey: id) != nil else { return }
        order.removeAll { $0 == id }
        if activeID == id { activeID = defaultActiveID }
        revision = UUID()
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if !paused {
            for character in characters.values where character.playbackBaseline?.holdsSpring == true {
                character.playbackBaseline?.holdsSpring = false
            }
        }
        // Preserve the exact displayed snapshots until an edit or a fixed simulation step.
        updateSprings(elapsed: 0)
    }

    func advance(by elapsed: Double) {
        guard !isPaused else { return }
        updateSprings(elapsed: elapsed)
    }

    private func updateSprings(elapsed: Double) {
        for character in characters.values {
            guard var playback = character.spring, var snapshot = character.subject,
                  !playback.simulation.isLocallyPaused, character.penetratingAnchorIDs.isEmpty,
                  character.springError == nil else { continue }
            do {
                let posed = try playback.sample(elapsed: elapsed, paused: isPaused, refresh: false)
                character.spring = playback
                if let posed {
                    // Fallback spring steps leave the authored checkpoint available for relinking.
                    // Checkpoints advance even when the presented skeleton is identical.
                    guard posed != snapshot.springPose else { continue }
                    let penetrations = try snapshot.avatar.penetratingAnchors(character.anchors, skinPose: posed)
                    if character.penetratingAnchorIDs != penetrations { character.penetratingAnchorIDs = penetrations }
                    snapshot.springPose = posed
                    character.subject = snapshot
                }
            } catch {
                character.springError = error.localizedDescription
            }
        }
    }

    /// `recordsRevision: false` presents a playing motion frame. It changes the pose like a spring step and
    /// leaves `revision`, which marks edits for photography and limb dragging, as it was.
    private func applyEdit(to target: Character? = nil, recordsRevision: Bool = true, _ edit: (inout VRMPhotoSubject) -> Void) {
        guard let character = target ?? active, var snapshot = character.subject else { return }
        edit(&snapshot)
        // Write observed fields only when they change: each drag event comes through here, and
        // even an optional-chained no-op write notifies every view that reads the field.
        if character.unavailableMotion?.checkpoint != nil { character.unavailableMotion?.checkpoint = nil }
        if var playback = character.spring {
            do {
                playback.input = try snapshot.springInput()
                try playback.setAnchors(character.anchors, for: snapshot)
                try playback.setLocalForce(character.localForce, for: snapshot)
                snapshot.springPose = character.penetratingAnchorIDs.isEmpty
                    ? try playback.sample(elapsed: 0, paused: isPaused, refresh: true) : try playback.displayedPose()
                let penetrations = try snapshot.avatar.penetratingAnchors(character.anchors, skinPose: snapshot.springPose)
                if character.penetratingAnchorIDs != penetrations { character.penetratingAnchorIDs = penetrations }
                character.spring = playback
                if character.springError != nil { character.springError = nil }
            } catch {
                character.springError = error.localizedDescription
            }
        }
        character.subject = snapshot
        guard recordsRevision else { return }
        isApplyingSubjectEdit = true
        revision = UUID()
        isApplyingSubjectEdit = false
    }

    func setPosition(_ value: Float, axis: Int) {
        guard (0..<3).contains(axis), var position = subject?.position else { return }
        position[axis] = value
        setPosition(position)
    }

    func setPosition(_ position: SIMD3<Float>, for id: UUID? = nil) {
        guard let id = id ?? activeID, let character = characters[id], let subject = character.subject,
              position.indices.allSatisfy({ position[$0].isFinite }), subject.position != position else { return }
        applyEdit(to: character) { $0.position = position }
    }

    func setHeading(_ value: Float) {
        guard var rotation = subject?.rotationDegrees else { return }
        rotation.y = value
        setRotation(rotation)
    }

    func setRotation(_ rotation: SIMD3<Float>, for id: UUID? = nil) {
        guard let id = id ?? activeID, let character = characters[id], let subject = character.subject,
              rotation.indices.allSatisfy({ rotation[$0].isFinite }), subject.rotationDegrees != rotation else { return }
        applyEdit(to: character) { $0.rotationDegrees = rotation }
    }

    /// BX-46: the person's uniform scale, already clamped by the caller, which also records the history row. Person
    /// space is unchanged, so the springs keep their state; a look target, being a scene point, is re-aimed.
    func setScale(_ scale: Float, for id: UUID) {
        guard scale.isFinite, scale > 0, let character = characters[id], let subject = character.subject,
              subject.scale != scale else { return }
        applyEdit(to: character) { $0.scale = scale }
    }

    func setLookTarget(_ target: SIMD3<Float>?) {
        guard let current = subject, current.avatar.supportsLookAt, current.lookTarget != target,
              target.map({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) != false else { return }
        applyEdit { $0.lookTarget = target }
    }

    func setPhotoCameraFollow(_ enabled: Bool, for id: UUID) {
        guard let character = characters[id], var snapshot = character.subject, snapshot.avatar.supportsLookAt,
              snapshot.followsPhotoCamera != enabled else { return }
        snapshot.followsPhotoCamera = enabled
        character.subject = snapshot
        revision = UUID()
    }

    func setExpression(_ name: String, weight: Float) {
        guard weight.isFinite, let snapshot = subject, snapshot.avatar.hasExpression(name) else { return }
        var expressions = snapshot.edit.expressions
        expressions[name] = weight == 0 ? nil : min(1, max(0, weight))
        setManualExpressions(expressions, for: snapshot.id)
    }

    func clearManualExpressions(for id: UUID) {
        setManualExpressions([:], for: id)
    }

    private func setManualExpressions(_ expressions: [String: Float], for id: UUID) {
        guard let character = characters[id], var snapshot = character.subject,
              snapshot.edit.expressions != expressions else { return }
        if (snapshot.lookTarget != nil && snapshot.avatar.usesExpressionLookAt) || character.springError != nil {
            applyEdit(to: character) { $0.edit.expressions = expressions }
            return
        }

        // Morph weights leave the bone transforms and the current spring simulation intact.
        let pose = snapshot.springPose?.pose
        snapshot.edit.expressions = expressions
        if let pose { snapshot.springPose = .init(pose: pose, expressions: snapshot.edit.expressions) }
        character.spring?.input.expressions = snapshot.edit.expressions
        character.subject = snapshot
        revision = UUID()
    }

    func selectPoseLimb(_ limb: VRMLimbPose.Limb?) {
        if let limb, !supportsLimbPose(limb) { return }
        active?.selectedPoseLimb = limb
    }

    func supportsLimbPose(_ limb: VRMLimbPose.Limb) -> Bool { subjectIgnoringPose?.avatar.limbJointIndices(limb) != nil }

    /// None while the active character's motion plays: its joints move every frame and playback frames
    /// leave `revision` unchanged. The handles return at the held frame.
    func limbPoseSnapshot(_ limb: VRMLimbPose.Limb) -> VRMLimbPose.Snapshot? {
        guard active?.isPlayingMotion != true, let subject, let indices = subject.avatar.limbJointIndices(limb), let input = try? subject.springInput() else { return nil }
        func joint(_ index: Int, _ name: String, needsRotation: Bool = true) -> VRMLimbPose.Joint? {
            guard let matrix = input.worldMatrices[index] else { return nil }
            let rotation = needsRotation ? try? VRMAnimation.restOrientation(matrix) : workspaceOrientation(.zero)
            guard let rotation else { return nil }
            let origin = matrix.columns.3
            // The chain is solved in the scene; a uniform scale keeps every angle the solver reads (BX-46).
            return VRMLimbPose.Joint(position: subject.scenePoint(fromPerson: SIMD3(origin.x, origin.y, origin.z)), rotation: rotation,
                                     manualAngles: subject.edit.angles[name] ?? .zero)
        }
        let bones = limb.bones
        guard let root = joint(indices.root, bones.root), let bend = joint(indices.bend, bones.bend),
              let endpoint = joint(indices.endpoint, bones.endpoint, needsRotation: limb.isLeg) else { return nil }
        let chain = VRMLimbPose.Chain(root: root, bend: bend, endpoint: endpoint, keepsEndpointOrientation: limb.isLeg)
        return VRMLimbPose.Snapshot(subjectID: subject.id, revision: revision, limb: limb, chain: chain,
                                    forward: subject.orientation.act([0, 0, 1]))
    }

    @discardableResult
    func applyLimbPose(_ snapshot: VRMLimbPose.Snapshot, solution: VRMLimbPose.Solution) -> Bool {
        func finite(_ angles: SIMD3<Float>) -> Bool { angles.x.isFinite && angles.y.isFinite && angles.z.isFinite }
        guard active?.isPlayingMotion != true, let subject, snapshot.subjectID == subject.id, snapshot.revision == revision,
              finite(solution.rootAngles), finite(solution.bendAngles), solution.endpointAngles.map(finite) != false else { return false }
        let bones = snapshot.limb.bones
        var angles = subject.edit.angles
        if solution.rootAngles != snapshot.chain.root.manualAngles {
            angles[bones.root] = solution.rootAngles == .zero ? nil : solution.rootAngles
        }
        if solution.bendAngles != snapshot.chain.bend.manualAngles {
            angles[bones.bend] = solution.bendAngles == .zero ? nil : solution.bendAngles
        }
        if let foot = solution.endpointAngles, foot != snapshot.chain.endpoint.manualAngles {
            angles[bones.endpoint] = foot == .zero ? nil : foot
        }
        if angles != subject.edit.angles { applyEdit { $0.edit.angles = angles } }
        return true
    }

    func makePosePreset(for id: UUID, includingSpringPlayback: Bool = false) throws -> VRMPosePreset {
        guard let character = characters[id], let subject = character.subject else {
            throw VRMPosePreset.Failure.changedSubject
        }
        let anchors = character.anchors
        guard includingSpringPlayback || !anchors.isEmpty else { return VRMPosePreset(edit: subject.edit) }
        var saved: VRMPosePlaybackSnapshot.Spring?
        if includingSpringPlayback {
            guard let spring = character.spring, character.springError == nil else {
                throw VRMPosePlaybackSnapshot.Failure.incompatibleSpringRig
            }
            saved = try VRMPosePlaybackSnapshot.Spring(checkpoint: spring.simulation.checkpoint,
                authoredModelPose: spring.input.modelMatrices, authoredWorldPose: spring.input.worldMatrices)
        }
        let playback = try VRMPosePlaybackSnapshot(modelSHA256: subject.avatar.modelFingerprint, spring: saved, anchors: anchors)
        return VRMPosePreset(edit: subject.edit, playback: playback)
    }

    func makeAnchorOnlyPreset(for id: UUID) throws -> VRMPosePreset {
        guard let character = characters[id], let subject = character.subject else { throw VRMPosePreset.Failure.changedSubject }
        return try VRMPosePreset(anchors: character.anchors, modelSHA256: subject.avatar.modelFingerprint)
    }

    struct PreparedPosePreset {
        fileprivate enum Contents {
            case anchors(PreparedSurfaceAnchors)
            case manual(VRMAvatar.Edit)
            case playback(VRMPhotoSubject, SpringPlayback, [SurfaceAnchor], Set<UUID>)
        }
        fileprivate let contents: Contents
        fileprivate let id: UUID
        fileprivate let startingPoseID: UUID
    }

    func preparePosePreset(_ preset: VRMPosePreset, to id: UUID, includePlayback: Bool = true) throws -> PreparedPosePreset {
        guard let character = characters[id], var subject = character.subject else { throw VRMPosePreset.Failure.changedSubject }
        let startingPoseID = subject.poseID
        func prepared(_ contents: PreparedPosePreset.Contents) -> PreparedPosePreset {
            PreparedPosePreset(contents: contents, id: id, startingPoseID: startingPoseID)
        }
        if preset.isAnchorOnly {
            guard includePlayback, let playback = preset.playback else { throw VRMPosePreset.Failure.playbackRequiresValidation }
            let anchors = try playback.resolvedAnchors(modelSHA256: subject.avatar.modelFingerprint) {
                subject.avatar.springAnchorBinding($0) != nil
            }
            return try prepared(.anchors(prepareSurfaceAnchors(anchors, for: id)))
        }
        let edit = try preset.manualEdit(for: subject.avatar)
        guard includePlayback, let playback = preset.playback else { return prepared(.manual(edit)) }
        if playback.spring != nil && character.unavailableMotion != nil {
            throw VRMPosePlaybackSnapshot.Failure.differentAuthoredPose
        }
        // A full playback payload records the complete anchor list, including an empty list.
        let anchors = try playback.resolvedAnchors(modelSHA256: subject.avatar.modelFingerprint) {
            subject.avatar.springAnchorBinding($0) != nil
        }
        subject.edit = edit
        let input = try subject.springInput()
        let pins = try SpringPlayback.surfacePins(anchors, for: subject)
        let simulation = try playback.prepareSpring(modelSHA256: subject.avatar.modelFingerprint,
            rig: subject.avatar.springRig, authoredModelPose: input.modelMatrices, authoredWorldPose: input.worldMatrices, pins: pins)
        guard let solver = simulation ?? character.spring?.simulation else {
            throw VRMPosePlaybackSnapshot.Failure.incompatibleSpringRig
        }
        var staged = SpringPlayback(simulation: solver, input: input)
        if simulation != nil {
            staged.simulation.setLocallyPaused(true)
        } else {
            try staged.simulation.setSurfacePins(pins, rebase: true)
        }
        try staged.setLocalForce(character.localForce, for: subject)
        subject.springPose = try staged.displayedPose()
        let penetrations = try subject.avatar.penetratingAnchors(anchors, skinPose: subject.springPose)
        return prepared(.playback(subject, staged, anchors, penetrations))
    }

    func applyPreparedPosePreset(_ prepared: PreparedPosePreset) throws {
        guard let character = characters[prepared.id], let subject = character.subject,
              subject.poseID == prepared.startingPoseID else { throw VRMPosePreset.Failure.changedSubject }
        switch prepared.contents {
        case let .anchors(anchors):
            try applySurfaceAnchors(anchors)
        case let .manual(edit):
            if subject.edit != edit { applyEdit(to: character) { $0.edit = edit } }
        case let .playback(restored, playback, anchors, penetrations):
            var snapshot = restored
            snapshot.followsPhotoCamera = subject.followsPhotoCamera
            if subject.edit != snapshot.edit || character.anchors.filter(\.isEnabled) != anchors.filter(\.isEnabled) {
                character.unavailableMotion?.checkpoint = nil
            }
            character.spring = playback
            character.anchors = anchors
            character.penetratingAnchorIDs = penetrations
            character.springError = nil
            character.subject = snapshot
            revision = UUID()
        }
    }

    func applyPosePreset(_ preset: VRMPosePreset, to id: UUID) throws {
        try applyPreparedPosePreset(preparePosePreset(preset, to: id))
    }

    func loadMotion(from url: URL, for id: UUID) async throws {
        guard let character = characters[id], let subject = character.subject else { throw MotionFailure.changedSubject }
        let loadID = UUID()
        character.motionLoadID = loadID
        let clipMotion = try await Self.readMotion(from: url, avatar: subject.avatar)
        try Task.checkCancellation()
        guard characters[id] === character, character.motionLoadID == loadID else { throw CancellationError() }
        // Importing or dropping the very file this person's motion is missing relinks it, keeping the saved
        // time, loop, rate and springs instead of starting the clip over.
        if let missing = character.unavailableMotion?.record.resource.sha256?.lowercased(),
           clipMotion.resource?.sha256?.lowercased() == missing {
            try await relinkMotion(from: url, for: id)
            return
        }
        // A new clip opens paused at its first frame, as the scrub-only import did.
        if character.isPlayingMotion { character.isPlayingMotion = false }
        applyEdit(to: character) { $0.applyMotionFrame(clipMotion) }
        character.motion = clipMotion
        character.unavailableMotion = nil
    }

    /// Relinks the person's missing motion to the original file or a byte-identical copy. Other people missing
    /// the same file relink in the same step, as people do when their VRM is relinked, each at its own saved
    /// time, loop, rate and springs.
    func relinkMotion(from url: URL, for id: UUID) async throws {
        guard let chosen = characters[id], chosen.subject != nil,
              let saved = chosen.unavailableMotion?.record else { throw MotionFailure.changedSubject }
        guard let digest = saved.resource.sha256?.lowercased() else { throw SceneDocument.DocumentError.identityUnverified }
        guard url.pathExtension.lowercased() == "vrma" else { throw VRMAnimation.Failure.invalidFile }
        let reference = try SceneDocument.Resource.capture(url, sha256: digest)
        let missing = order.compactMap { characters[$0] }.filter { character in
            character === chosen || (character.subject != nil &&
                character.unavailableMotion?.record.resource.sha256?.lowercased() == digest)
        }
        let loadID = UUID()
        for character in missing { character.motionLoadID = loadID }
        // One read verifies the content fingerprint for everyone.
        let loaded = try await Self.readClip(from: url, sceneResource: reference)
        try Task.checkCancellation()
        guard characters[id] === chosen, chosen.motionLoadID == loadID,
              chosen.unavailableMotion?.record == saved else { throw CancellationError() }

        var restored: [DocumentAvatarRestore] = []
        for character in missing {
            guard characters[character.id] === character, character.motionLoadID == loadID,
                  let record = character.unavailableMotion, var current = character.subject else { continue }
            do {
                let motion = try Self.motion(loaded, from: url, avatar: current.avatar, saved: record.record)
                current.applyMotionFrame(motion)
                var next = try Self.prepareSubject(current, paused: isPaused, checkpoint: record.checkpoint,
                                                   locallyPaused: character.spring?.simulation.isLocallyPaused == true,
                                                   anchors: character.anchors, localForce: character.localForce)
                next.motion = motion
                next.selectedPoseLimb = character.selectedPoseLimb
                restored.append(next)
            } catch let error where character !== chosen && !(error is CancellationError) {
                continue // Another person whose saved motion no longer fits stays missing; the chosen one still relinks.
            }
        }
        for entry in restored { applyRelinkedAvatar(entry) }
    }

    /// The saved motion this person cannot read, if any.
    func unavailableMotion(for id: UUID) -> SceneDocument.Avatar.Motion? {
        guard let character = characters[id], character.subjectIgnoringPose != nil else { return nil }
        return character.unavailableMotion?.record
    }

    /// Available people whose saved motion is missing, grouped by the motion file's content. Relinking one
    /// person restores the others in the same group, so each group needs one relink entry.
    var unavailableMotionGroups: [(file: SceneDocument.Avatar.Motion, people: [VRMPhotoSubject])] {
        var groups: [(file: SceneDocument.Avatar.Motion, people: [VRMPhotoSubject])] = []
        for id in order {
            guard let character = characters[id], let subject = character.subjectIgnoringPose,
                  let record = character.unavailableMotion?.record,
                  let digest = record.resource.sha256?.lowercased() else { continue }
            if let index = groups.firstIndex(where: { $0.file.resource.sha256?.lowercased() == digest }) {
                groups[index].people.append(subject)
            } else {
                groups.append((record, [subject]))
            }
        }
        return groups
    }

    func setMotionTime(_ time: Double, for id: UUID) {
        guard let character = characters[id] else { return }
        showMotionFrame(at: time, on: character, recordsRevision: true)
    }

    private func showMotionFrame(at time: Double, on character: Character, recordsRevision: Bool) {
        guard var current = character.motion, time.isFinite else { return }
        let bounded = min(current.duration, max(0, time))
        guard current.time != bounded else { return }
        current.time = bounded
        if recordsRevision { current.timeEdit = UUID() }
        applyEdit(to: character, recordsRevision: recordsRevision) { $0.applyMotionFrame(current) }
        character.motion = current
    }

    /// Starting or stopping is not an edit. A one-shot motion that has finished starts over, as media players do.
    func setMotionPlaying(_ playing: Bool, for id: UUID) {
        guard let character = characters[id] else { return }
        guard playing else {
            if character.isPlayingMotion { character.isPlayingMotion = false }
            return
        }
        guard !character.isPlayingMotion, character.subject != nil, let motion = character.motion, motion.canPlay else { return }
        character.holdsMotionPlayback = false
        // Recorded before a finished motion starts over, so it stands for the end frame the project holds.
        character.playbackBaseline = PlaybackBaseline(time: motion.time, springCheckpoint: character.documentSpringCheckpoint,
                                                      holdsSpring: isPaused)
        if !motion.loops && motion.time >= motion.duration {
            showMotionFrame(at: 0, on: character, recordsRevision: false)
            motionFrameCount &+= 1
        }
        character.isPlayingMotion = true
    }

    func setMotionLoops(_ loops: Bool, for id: UUID) {
        guard let character = characters[id], var motion = character.motion, motion.loops != loops else { return }
        motion.loops = loops
        character.motion = motion
    }

    func setMotionSpeed(_ speed: Double, for id: UUID) {
        guard Motion.speedRange.contains(speed), let character = characters[id], var motion = character.motion,
              motion.speed != speed else { return }
        motion.speed = speed
        character.motion = motion
    }

    /// While a time slider is held, the slider sets the time and playback waits.
    func holdMotionPlayback(_ held: Bool, for id: UUID) {
        characters[id]?.holdsMotionPlayback = held
    }

    /// Advances each playing motion by displayed time. A motion is not physics (BX-03): the global pause
    /// leaves it playing. Spring bones follow each frame under their own global and per-character pause.
    func advanceMotions(by elapsed: Double) {
        guard elapsed.isFinite, elapsed > 0 else { return }
        for id in order {
            guard let character = characters[id], character.isPlayingMotion, !character.holdsMotionPlayback else { continue }
            guard character.subject != nil, let motion = character.motion, motion.canPlay else {
                character.isPlayingMotion = false
                continue
            }
            var time = motion.time + elapsed * motion.speed
            let finished = !motion.loops && time >= motion.duration
            if motion.loops && time >= motion.duration { time = time.truncatingRemainder(dividingBy: motion.duration) }
            showMotionFrame(at: time, on: character, recordsRevision: false)
            motionFrameCount &+= 1
            if finished { character.isPlayingMotion = false }
        }
    }

    func clearMotion(for id: UUID) {
        guard let character = characters[id] else { return }
        character.motionLoadID = UUID()
        if character.isPlayingMotion { character.isPlayingMotion = false }
        if character.motion != nil { applyEdit(to: character) { $0.applyMotionFrame(nil) } }
        character.motion = nil
        character.unavailableMotion = nil
    }

    func clearManualBonePose(for id: UUID) {
        guard let character = characters[id], let subject = character.subject, !subject.edit.angles.isEmpty else { return }
        applyEdit(to: character) { $0.edit.angles.removeAll() }
    }

    func setAngle(_ degrees: Float, axis: Int, bone: String) {
        guard degrees.isFinite, (0..<3).contains(axis), subject?.avatar.bones.contains(bone) == true else { return }
        var angles = subject?.edit.angles[bone] ?? .zero
        angles[axis] = degrees
        applyEdit { $0.edit.angles[bone] = angles == .zero ? nil : angles }
    }

    func supportsHandPose(_ side: VRMHandPose.Side, for id: UUID) -> Bool {
        guard let subject = subjectIgnoringPose, subject.id == id else { return false }
        return VRMHandPose.supports(side, bones: subject.avatar.bones)
    }

    func applyHandPose(_ gesture: VRMHandPose.Gesture, side: VRMHandPose.Side, strength: Float, for id: UUID) {
        guard let subject, strength.isFinite, supportsHandPose(side, for: id) else { return }
        let legacy = subject.avatar.version == .legacy
        var edit = subject.edit
        if gesture == .rest || strength <= 0 {
            for bone in VRMHandPose.fingerBones(on: side, legacy: legacy) { edit.angles[bone] = nil }
        } else {
            guard let joints = try? subject.avatar.handPoseJoints(on: side, motionRotations: subject.motionRotations) else { return }
            let angles = VRMHandPose.angles(for: gesture, side: side, strength: min(strength, 1), legacy: legacy, joints: joints)
            for (bone, rotation) in angles { edit.angles[bone] = rotation == .zero ? nil : rotation }
        }
        if edit != subject.edit { applyEdit { $0.edit = edit } }
    }
}
