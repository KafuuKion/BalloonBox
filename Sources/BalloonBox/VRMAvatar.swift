import CryptoKit
import Foundation
import Observation
import simd
import Synchronization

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

    fileprivate struct Pose: Sendable {
        let matrices: [simd_float4x4?]
        let meshNodes: [Int]
    }

    fileprivate struct SkinPose: Sendable {
        let pose: Pose
        let expressions: [String: Float]
    }

    fileprivate struct SpringInput {
        let worldMatrices: [simd_float4x4?]
        let modelFromWorld: simd_float4x4
        let meshNodes: [Int]
        let expressions: [String: Float]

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
    fileprivate let sceneResource: SceneDocument.Resource?
    fileprivate let springRig: VRMSpringBone.Rig?
    let springNotice: String?
    var version: VRMDocument.Version { document.version }
    var bones: [String] { document.humanoid.keys.sorted() }
    var expressions: [String] { document.expressions.keys.filter { document.expressions[$0]?.bindings.isEmpty == false }.sorted() }
    var supportsLookAt: Bool {
        guard let lookAt = document.lookAt, let head = document.humanoid["head"], restPose.matrices[head] != nil else { return false }
        switch lookAt.kind {
        case .bone: return ["leftEye", "rightEye"].contains { name in
            document.humanoid[name].map { restPose.matrices[$0] != nil } ?? false
        }
        case .expression: return expressions.contains { lookDirection($0) != nil }
        }
    }
    private let document: VRMDocument
    private let center: SIMD3<Float>
    private let restPose: Pose
    private let rest: [Part]

    static func load(from url: URL, sceneResource: SceneDocument.Resource? = nil) throws -> Self {
        let filename = url.lastPathComponent.lowercased()
        guard url.isFileURL, filename.hasSuffix(".vrm") || filename.hasSuffix(".vrm.glb") else { throw LoadError.extensionRequired }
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
        if document.version == .modern {
            do {
                let rig = try VRMSpringBone.Rig(file: file, document: document)
                if rig.segmentCount > 0 {
                    springRig = rig
                }
            } catch {
                springNotice = "无法使用文件中的发束声明，当前保留发束原姿态。"
            }
        }
        try Task.checkCancellation()
        let resource = sceneResource?.recordingFingerprint(digest) ?? (try? SceneDocument.Resource.capture(url, sha256: digest))
        return Self(name: name, size: size, triangleCount: rest.reduce(0) { $0 + $1.mesh.indices.count / 3 }, sceneResource: resource,
                    springRig: springRig, springNotice: springNotice,
                    document: document, center: low + size / 2, restPose: restPose, rest: rest)
    }

    fileprivate func photoObjects(edit: Edit, position: SIMD3<Float>, orientation: simd_quatf, objectID: UUID,
                                  lookTarget: SIMD3<Float>?, springPose: SkinPose?) throws -> [PhotoObject] {
        let modelTarget = lookTarget.map { center + orientation.inverse.act($0 - position) }
        let parts: [Part]
        if let springPose {
            parts = try Self.meshParts(document, pose: springPose.pose, expressions: springPose.expressions)
        } else if edit == Edit() && modelTarget == nil {
            parts = rest
        } else {
            let authored = try authoredPose(edit: edit, lookTarget: modelTarget)
            parts = try Self.meshParts(document, pose: authored.pose, expressions: authored.expressions)
        }
        return try parts.map { part in
            try Task.checkCancellation()
            var mesh = PhotoMesh(positions: part.mesh.positions.map { $0 - center }, indices: part.mesh.indices)
            mesh.normals = part.mesh.normals
            mesh.texcoords = part.mesh.texcoords
            mesh.vertexColors = part.mesh.vertexColors
            return PhotoObject(mesh: mesh, position: position, size: [1, 1, 1], orientation: orientation,
                               color: part.color, objectID: objectID, material: part.material)
        }
    }

    fileprivate func springInput(edit: Edit, position: SIMD3<Float>, orientation: simd_quatf,
                                 lookTarget: SIMD3<Float>?) throws -> SpringInput {
        let modelTarget = lookTarget.map { center + orientation.inverse.act($0 - position) }
        let authored = try authoredPose(edit: edit, lookTarget: modelTarget)
        var worldFromModel = simd_float4x4(orientation)
        worldFromModel.columns.3 = SIMD4(position - orientation.act(center), 1)
        return SpringInput(worldMatrices: authored.pose.matrices.map { $0.map { worldFromModel * $0 } },
                           modelFromWorld: worldFromModel.inverse, meshNodes: authored.pose.meshNodes,
                           expressions: authored.expressions)
    }

    private func authoredPose(edit: Edit, lookTarget: SIMD3<Float>?) throws -> SkinPose {
        var rotations = Dictionary(edit.angles.keys.sorted().compactMap { bone -> (Int, simd_quatf)? in
            guard let node = document.humanoid[bone], let angle = edit.angles[bone] else { return nil }
            return (node, workspaceOrientation(angle))
        }, uniquingKeysWith: { _, last in last })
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
        return SkinPose(pose: pose, expressions: expressions)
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
                   source.doubleSided, primitive.vertexColors == nil { material = nil }
                let posed = try deform(primitive, weights: weights, joints: joints, transform: transform, normals: material != nil)
                var mesh = PhotoMesh(positions: posed.positions, indices: primitive.indices)
                mesh.normals = posed.normals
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
        -> (positions: [SIMD3<Float>], normals: [SIMD3<Float>]?) {
        var positions = primitive.positions
        var normals = useNormals ? primitive.normals : nil
        let normalTransform = normals == nil ? nil : normalMatrix(transform)
        let jointNormals = normals == nil ? nil : joints?.map(normalMatrix)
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
            var direction = SIMD3<Float>.zero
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
                        total += weight
                    }
                }
                guard total.isFinite, total > 0 else { throw LoadError.invalidSkin }
                point = sum / total
            } else {
                point = transform * local
                if let localNormal, let normalTransform { direction = normalTransform * localNormal }
            }
            guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { throw LoadError.invalidGeometry }
            positions[index] = xyz(point)
            if normals != nil {
                let length = simd_length(direction)
                normals?[index] = length.isFinite && length > 0 ? direction / length : .zero
            }
        }
        return (positions, normals)
    }

    private static func normalMatrix(_ transform: simd_float4x4) -> simd_float3x3 {
        let linear = simd_float3x3(columns: (xyz(transform.columns.0), xyz(transform.columns.1), xyz(transform.columns.2)))
        return simd_determinant(linear) == 0 ? linear : linear.inverse.transpose
    }

    private static func xyz(_ value: SIMD4<Float>) -> SIMD3<Float> { [value.x, value.y, value.z] }
}

struct VRMPhotoSubject: Sendable {
    private final class Geometry: Sendable {
        let parts = Mutex<[PhotoObject]?>(nil)
    }

    let id: UUID
    let avatar: VRMAvatar
    var position: SIMD3<Float> { didSet { springPose = nil } }
    var rotationDegrees: SIMD3<Float> = .zero { didSet { springPose = nil } }
    var edit = VRMAvatar.Edit() { didSet { springPose = nil } }
    var lookTarget: SIMD3<Float>? { didSet { springPose = nil } }
    var heading: Float {
        get { rotationDegrees.y }
        set { rotationDegrees.y = newValue }
    }
    var orientation: simd_quatf { workspaceOrientation(rotationDegrees) }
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

    func photoObjects() throws -> [PhotoObject] {
        try geometry.parts.withLock { parts in
            if let parts { return parts }
            let posed = try avatar.photoObjects(edit: edit, position: position, orientation: orientation, objectID: id,
                                               lookTarget: lookTarget, springPose: springPose)
            parts = posed
            return posed
        }
    }

    fileprivate func springInput() throws -> VRMAvatar.SpringInput {
        try avatar.springInput(edit: edit, position: position, orientation: orientation, lookTarget: lookTarget)
    }
}

@MainActor
@Observable
final class VRMPhotoStage {
    fileprivate struct SpringPlayback {
        var simulation: VRMSpringBone.Simulation
        var input: VRMAvatar.SpringInput

        mutating func sample(elapsed: Double, paused: Bool, refresh: Bool) throws -> VRMAvatar.SkinPose? {
            let previous = simulation.stepCount
            let world = try simulation.update(pose: input.worldMatrices, elapsed: elapsed, isPaused: paused,
                                              refreshPresentation: refresh)
            return refresh || simulation.stepCount != previous ? input.skinPose(world) : nil
        }
    }

    struct DocumentAvatarRestore {
        fileprivate var subject: VRMPhotoSubject?
        fileprivate var spring: SpringPlayback?
        fileprivate var springError: String?
        fileprivate var unavailable: SceneDocument.Avatar?
    }

    private(set) var subject: VRMPhotoSubject?
    private(set) var revision = UUID()
    private(set) var springError: String?
    private(set) var unavailableDocumentAvatar: SceneDocument.Avatar?
    @ObservationIgnored private var spring: SpringPlayback?
    @ObservationIgnored private var isPaused = false
    var springStepCount: Int? { spring?.simulation.stepCount }

    func load(from url: URL, rightEdge: Float) async throws {
        let avatar = try await Self.readAvatar(from: url)
        try Task.checkCancellation()
        let subject = VRMPhotoSubject(avatar: avatar, position: [rightEdge + 0.20 + avatar.size.x / 2, avatar.size.y / 2, 0])
        let restored = try Self.prepareSubject(subject, paused: isPaused)
        applyDocumentAvatar(restored, paused: isPaused)
    }

    func makeDocumentAvatar(includingCheckpoint: Bool = false) throws -> SceneDocument.Avatar? {
        guard let subject else { return unavailableDocumentAvatar }
        guard let resource = subject.avatar.sceneResource else {
            throw PhotoCheckError("无法保存「\(subject.avatar.name)」的原文件引用，请重新导入该VRM。")
        }
        return SceneDocument.Avatar(id: subject.id, resource: resource, position: subject.position,
                                    rotationDegrees: subject.rotationDegrees, angles: subject.edit.angles,
                                    expressions: subject.edit.expressions, lookTarget: subject.lookTarget,
                                    springCheckpoint: includingCheckpoint ? spring?.simulation.checkpoint : nil)
    }

    static func prepareDocumentAvatar(_ saved: SceneDocument.Avatar?, paused: Bool) async throws -> DocumentAvatarRestore {
        guard let saved else { return DocumentAvatarRestore() }
        do {
            let avatar = try await readAvatar(from: saved.resource.resolve(), sceneResource: saved.resource)
            try Task.checkCancellation()
            guard Set(saved.angles.keys).isSubset(of: avatar.bones),
                  Set(saved.expressions.keys).isSubset(of: avatar.expressions),
                  saved.lookTarget == nil || avatar.supportsLookAt else { return DocumentAvatarRestore(unavailable: saved) }
            var subject = VRMPhotoSubject(id: saved.id, avatar: avatar, position: saved.position)
            subject.rotationDegrees = saved.rotationDegrees
            subject.edit = VRMAvatar.Edit(angles: saved.angles, expressions: saved.expressions)
            subject.lookTarget = saved.lookTarget
            return try prepareSubject(subject, paused: paused, checkpoint: saved.springCheckpoint)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return DocumentAvatarRestore(unavailable: saved)
        }
    }

    func applyDocumentAvatar(_ restored: DocumentAvatarRestore, paused: Bool) {
        isPaused = paused
        subject = restored.subject
        spring = restored.spring
        springError = restored.springError
        unavailableDocumentAvatar = restored.unavailable
        revision = UUID()
    }

    private static func readAvatar(from url: URL, sceneResource: SceneDocument.Resource? = nil) async throws -> VRMAvatar {
        let worker = Task.detached(priority: .userInitiated) { try VRMAvatar.load(from: url, sceneResource: sceneResource) }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private static func prepareSubject(_ snapshot: VRMPhotoSubject, paused: Bool,
                                       checkpoint: VRMSpringBone.Checkpoint? = nil) throws -> DocumentAvatarRestore {
        var subject = snapshot
        var restored = DocumentAvatarRestore()
        if let checkpoint {
            guard let rig = subject.avatar.springRig else { throw VRMSpringBone.Failure.invalidCheckpoint }
            let simulation = try VRMSpringBone.Simulation(rig: rig, checkpoint: checkpoint)
            let input = try subject.springInput()
            let pose = try simulation.displayedPose(input.worldMatrices)
            subject.springPose = input.skinPose(pose)
            restored.spring = SpringPlayback(simulation: simulation, input: input)
        } else if let rig = subject.avatar.springRig {
            do {
                var initial = SpringPlayback(simulation: VRMSpringBone.Simulation(rig: rig), input: try subject.springInput())
                subject.springPose = try initial.sample(elapsed: 0, paused: paused, refresh: true)
                restored.spring = initial
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                restored.springError = error.localizedDescription
            }
        }
        restored.subject = subject
        return restored
    }

    func remove() {
        applyDocumentAvatar(DocumentAvatarRestore(), paused: isPaused)
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        // Preserve the exact displayed snapshot until an edit or a fixed simulation step.
        updateSpring(elapsed: 0)
    }

    func advance(by elapsed: Double) {
        guard !isPaused else { return }
        updateSpring(elapsed: elapsed)
    }

    private func updateSpring(elapsed: Double) {
        guard var playback = spring, var snapshot = subject, springError == nil else { return }
        do {
            let posed = try playback.sample(elapsed: elapsed, paused: isPaused, refresh: false)
            spring = playback
            if let posed {
                snapshot.springPose = posed
                subject = snapshot
            }
        } catch {
            springError = error.localizedDescription
        }
    }

    private func applyEdit(_ edit: (inout VRMPhotoSubject) -> Void) {
        guard var snapshot = subject else { return }
        edit(&snapshot)
        if var playback = spring {
            do {
                playback.input = try snapshot.springInput()
                snapshot.springPose = try playback.sample(elapsed: 0, paused: isPaused, refresh: true)
                spring = playback
                springError = nil
            } catch {
                springError = error.localizedDescription
            }
        }
        subject = snapshot
        revision = UUID()
    }

    func setPosition(_ value: Float, axis: Int) {
        guard (0..<3).contains(axis), var position = subject?.position else { return }
        position[axis] = value
        setPosition(position)
    }

    func setPosition(_ position: SIMD3<Float>) {
        guard position.indices.allSatisfy({ position[$0].isFinite }), subject?.position != position else { return }
        applyEdit { $0.position = position }
    }

    func setHeading(_ value: Float) {
        guard var rotation = subject?.rotationDegrees else { return }
        rotation.y = value
        setRotation(rotation)
    }

    func setRotation(_ rotation: SIMD3<Float>) {
        guard rotation.indices.allSatisfy({ rotation[$0].isFinite }), subject?.rotationDegrees != rotation else { return }
        applyEdit { $0.rotationDegrees = rotation }
    }

    func setLookTarget(_ target: SIMD3<Float>?) {
        guard let current = subject, current.avatar.supportsLookAt, current.lookTarget != target,
              target.map({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) != false else { return }
        applyEdit { $0.lookTarget = target }
    }

    func setExpression(_ name: String, weight: Float) {
        guard weight.isFinite, subject?.avatar.expressions.contains(name) == true else { return }
        applyEdit { $0.edit.expressions[name] = weight == 0 ? nil : min(1, max(0, weight)) }
    }

    func makePosePreset(for id: UUID) throws -> VRMPosePreset {
        guard let subject, subject.id == id else { throw VRMPosePreset.Failure.changedSubject }
        return VRMPosePreset(edit: subject.edit)
    }

    func applyPosePreset(_ preset: VRMPosePreset, to id: UUID) throws {
        guard let subject, subject.id == id else { throw VRMPosePreset.Failure.changedSubject }
        let edit = try preset.edit(for: subject.avatar)
        guard subject.edit != edit else { return }
        applyEdit { $0.edit = edit }
    }

    func setAngle(_ degrees: Float, axis: Int, bone: String) {
        guard degrees.isFinite, (0..<3).contains(axis), subject?.avatar.bones.contains(bone) == true else { return }
        var angles = subject?.edit.angles[bone] ?? .zero
        angles[axis] = degrees
        applyEdit { $0.edit.angles[bone] = angles == .zero ? nil : angles }
    }
}
