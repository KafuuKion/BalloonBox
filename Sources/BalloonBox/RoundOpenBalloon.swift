import Foundation
import simd

/// A placed Round v11 OPEN balloon (BX-42): the model derived from the handoff, the reference to
/// that handoff, and the last solved pose and mesh so running steps and redraws continue from them.
/// Scene objects keep only the gas amounts; this object is shared by their history snapshots.
final class RoundOpenBalloon: Equatable, @unchecked Sendable {
    static let displayName = "Round v11（解开）"

    let resource: SceneDocument.Resource
    let model: RoundOpenInflation
    /// Full extents of the MAX balloon. The object's origin is the centre of this box, so the
    /// mouth sits fixed at its bottom centre while the balloon fills and empties above it.
    let envelope: SIMD3<Float>
    private let lock = NSLock()
    /// The latest solved poses, newest last. The running step, the inspector and a mesh build in the
    /// background ask for nearby amounts at once; each finds its own here instead of re-solving.
    private var recentPoses: [RoundOpenInflation.Pose] = []
    private var lastMesh: (air: Double, mesh: PhotoMesh)?

    private init(resource: SceneDocument.Resource, model: RoundOpenInflation) throws {
        self.resource = resource
        self.model = model
        guard let max = model.pose(freeAir: model.endpointAir[.max]!) else {
            throw PhotoCheckError("无法求解交接包的最大充气状态。")
        }
        let extent = model.extent(max)
        envelope = SIMD3(Float(extent.width), Float(extent.height), Float(extent.width))
    }

    /// The mouth in object space.
    var mouth: SIMD3<Float> { [0, -envelope.y / 2, 0] }

    static func == (lhs: RoundOpenBalloon, rhs: RoundOpenBalloon) -> Bool { lhs === rhs }

    /// The gas held at each approved endpoint, cubic metres at atmospheric pressure.
    func air(at endpoint: RoundOpenSource.Endpoint) -> Double { model.endpointAir[endpoint]! }

    func pose(air: Double) -> RoundOpenInflation.Pose? {
        lock.withLock { cachedPose(air: air) }
    }

    /// One running step of the gas toward `target`; returns the new amount, or nil when no equilibrium was found.
    func advance(air: Double, toward target: Double, rate: Double, by interval: Double) -> RoundOpenInflation.Pose? {
        lock.withLock {
            guard let current = cachedPose(air: air),
                  let next = model.advance(current, toward: target, rate: rate, by: interval) else { return nil }
            remember(next)
            return next
        }
    }

    /// Call with the lock held.
    private func cachedPose(air: Double) -> RoundOpenInflation.Pose? {
        if let known = recentPoses.last(where: { $0.freeAir == air }) { return known }
        let nearest = recentPoses.min { abs(log($0.freeAir / air)) < abs(log($1.freeAir / air)) }
        guard let pose = model.pose(freeAir: air, from: nearest) else { return nil }
        remember(pose)
        return pose
    }

    private func remember(_ pose: RoundOpenInflation.Pose) {
        recentPoses.append(pose)
        if recentPoses.count > 4 { recentPoses.removeFirst() }
    }

    /// Both walls in object space (Y up, metres, mouth at `mouth`).
    func mesh(air: Double) -> PhotoMesh? {
        if let cached = lock.withLock({ lastMesh?.air == air ? lastMesh?.mesh : nil }) { return cached }
        guard let pose = pose(air: air) else { return nil }
        let local = model.mesh(pose)
        let mouth = mouth
        var mesh = PhotoMesh(positions: local.positions.map { $0 + mouth }, indices: local.indices)
        mesh.normals = local.normals
        lock.withLock { lastMesh = (air, mesh) }
        return mesh
    }

    /// Reads the handoff (zip or folder) and derives the model away from the main actor.
    static func load(from url: URL, expecting reference: SceneDocument.Resource? = nil) async throws -> RoundOpenBalloon {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if reference?.requiresSecurityScope == true && !scoped { throw SceneDocument.DocumentError.scopeUnavailable }
        let worker = Task.detached(priority: .userInitiated) { () throws -> (String, RoundOpenInflation) in
            let source = try RoundOpenSource.load(from: url)
            try Task.checkCancellation()
            return (source.fingerprint, try RoundOpenInflation(source: source))
        }
        let (fingerprint, model) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        if let expected = reference?.sha256, expected.lowercased() != fingerprint {
            throw SceneDocument.DocumentError.identityMismatch
        }
        return try RoundOpenBalloon(resource: try reference ?? .capture(url, sha256: fingerprint), model: model)
    }

    static func restore(_ reference: SceneDocument.Resource) async throws -> RoundOpenBalloon {
        try await load(from: reference.resolve(), expecting: reference)
    }
}
