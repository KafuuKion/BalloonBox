import Foundation
import simd

/// A placed inflatable OPEN balloon (BX-42 Round v11, BX-43 Donut and Treble): the model derived from its handoff, the
/// reference to that handoff, and the last solved pose and mesh so running steps and redraws continue from
/// them. Scene objects keep only the gas amounts; this object is shared by their history snapshots.
final class OpenBalloon: Equatable, @unchecked Sendable {
    enum Model: Sendable {
        /// Round v11: the axisymmetric membrane, solved per pose.
        case round(RoundOpenInflation)
        /// Donut, Treble: the 3D membrane, its equilibria tabled once.
        case shell(ShellOpenInflation)
    }

    struct Pose: Sendable {
        fileprivate enum State: Sendable {
            case round(RoundOpenInflation.Pose)
            case shell(ShellOpenInflation.Pose)
        }
        fileprivate let state: State

        /// Gas held, in cubic metres at atmospheric pressure.
        var freeAir: Double {
            switch state { case .round(let p): p.freeAir; case .shell(let p): p.freeAir }
        }
        var volume: Double {
            switch state { case .round(let p): p.volume; case .shell(let p): p.volume }
        }
        /// Gauge pressure in pascals; zero while slack.
        var pressure: Double {
            switch state { case .round(let p): p.pressure; case .shell(let p): p.pressure }
        }
    }

    let resource: SceneDocument.Resource
    let model: Model
    /// Full extents of the MAX balloon. The object's origin is the centre of this box, so the
    /// mouth sits fixed at its bottom centre while the balloon fills and empties above it.
    let envelope: SIMD3<Float>
    private let lock = NSLock()
    /// The latest solved poses, newest last. The running step, the inspector and a mesh build in the
    /// background ask for nearby amounts at once; each finds its own here instead of re-solving.
    private var recentPoses: [Pose] = []
    private var lastMesh: (air: Double, mesh: PhotoMesh)?

    private init(resource: SceneDocument.Resource, model: Model) throws {
        self.resource = resource
        self.model = model
        switch model {
        case .round(let round):
            guard let max = round.pose(freeAir: round.endpointAir[.max]!) else {
                throw PhotoCheckError("无法求解交接包的最大充气状态。")
            }
            let extent = round.extent(max)
            envelope = SIMD3(Float(extent.width), Float(extent.height), Float(extent.width))
        case .shell(let shell):
            guard let max = shell.pose(freeAir: shell.endpointAir[.max]!) else {
                throw PhotoCheckError("无法求解交接包的最大充气状态。")
            }
            // Handoff X stays X; its depth Y becomes the scene's Z.
            let extent = shell.extent(max)
            envelope = SIMD3(Float(2 * extent.halfX), Float(extent.height), Float(2 * extent.halfY))
        }
    }

    var displayName: String {
        switch model {
        case .round: "Round v11（解开）"
        case .shell(let shell): shell.family == .treble ? "Treble（解开）" : "Donut D20 v5（解开）"
        }
    }

    /// What the drawn surface is, for the inspector.
    var geometryDescription: String {
        switch model {
        case .round: "Round v11 OPEN 中面＋壁厚"
        case .shell(let shell): (shell.family == .treble ? "Treble" : "Donut D20 v5") + " OPEN 外壁膜＋壁厚，气嘴卷边按 P 原样"
        }
    }

    /// The mouth in object space.
    var mouth: SIMD3<Float> { [0, -envelope.y / 2, 0] }

    static func == (lhs: OpenBalloon, rhs: OpenBalloon) -> Bool { lhs === rhs }

    /// The gas held at each approved endpoint, cubic metres at atmospheric pressure.
    func air(at endpoint: RoundOpenSource.Endpoint) -> Double {
        switch model {
        case .round(let round): round.endpointAir[endpoint]!
        case .shell(let shell): shell.endpointAir[endpoint]!
        }
    }

    func pose(air: Double) -> Pose? {
        lock.withLock { cachedPose(air: air) }
    }

    /// One running step of the gas toward `target`; returns the new amount, or nil when no equilibrium was found.
    func advance(air: Double, toward target: Double, rate: Double, by interval: Double) -> Pose? {
        lock.withLock {
            guard let current = cachedPose(air: air) else { return nil }
            let next: Pose?
            switch (model, current.state) {
            case (.round(let round), .round(let pose)):
                next = round.advance(pose, toward: target, rate: rate, by: interval).map { Pose(state: .round($0)) }
            case (.shell(let shell), .shell(let pose)):
                next = shell.advance(pose, toward: target, rate: rate, by: interval).map { Pose(state: .shell($0)) }
            default:
                next = nil
            }
            if let next { remember(next) }
            return next
        }
    }

    /// Call with the lock held.
    private func cachedPose(air: Double) -> Pose? {
        if let known = recentPoses.last(where: { $0.freeAir == air }) { return known }
        let pose: Pose?
        switch model {
        case .round(let round):
            let nearest = recentPoses.min { abs(log($0.freeAir / air)) < abs(log($1.freeAir / air)) }
            var from: RoundOpenInflation.Pose?
            if case .round(let p)? = nearest?.state { from = p }
            pose = round.pose(freeAir: air, from: from).map { Pose(state: .round($0)) }
        case .shell(let shell):
            pose = shell.pose(freeAir: air).map { Pose(state: .shell($0)) }
        }
        if let pose { remember(pose) }
        return pose
    }

    private func remember(_ pose: Pose) {
        recentPoses.append(pose)
        if recentPoses.count > 4 { recentPoses.removeFirst() }
    }

    /// Both walls in object space (Y up, metres, mouth at `mouth`).
    func mesh(air: Double) -> PhotoMesh? {
        if let cached = lock.withLock({ lastMesh?.air == air ? lastMesh?.mesh : nil }) { return cached }
        guard let pose = pose(air: air) else { return nil }
        let local: PhotoMesh
        switch (model, pose.state) {
        case (.round(let round), .round(let p)): local = round.mesh(p)
        case (.shell(let shell), .shell(let p)): local = shell.mesh(p)
        default: return nil
        }
        let mouth = mouth
        var mesh = PhotoMesh(positions: local.positions.map { $0 + mouth }, indices: local.indices)
        mesh.normals = local.normals
        lock.withLock { lastMesh = (air, mesh) }
        return mesh
    }

    enum LoadError: LocalizedError {
        case unrecognized

        var errorDescription: String? {
            "所选文件不是可充放气气球的交接包。请选择 Round v11 解开态交接包，或 Donut D20 v5 解开态物理补充包（zip 或解压后的文件夹）。"
        }
    }

    /// Reads the handoff (zip or folder) and derives the model away from the main actor. Round v11 takes a
    /// second or two; a Donut's or Treble's first derivation takes minutes and is then cached by its contents. `progress`
    /// hears, from the worker, what a long derivation is doing, in words for the person waiting.
    static func load(from url: URL, expecting reference: SceneDocument.Resource? = nil,
                     progress: (@Sendable (String) -> Void)? = nil) async throws -> OpenBalloon {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if reference?.requiresSecurityScope == true && !scoped { throw SceneDocument.DocumentError.scopeUnavailable }
        let worker = Task.detached(priority: .userInitiated) { () throws -> (String, Model) in
            do {
                let source = try RoundOpenSource.load(from: url)
                try Task.checkCancellation()
                return (source.fingerprint, .round(try RoundOpenInflation(source: source)))
            } catch RoundOpenSource.LoadError.missing {
                let source: ShellOpenSource
                do {
                    source = try ShellOpenSource.load(from: url)
                } catch ShellOpenSource.LoadError.missing {
                    throw LoadError.unrecognized
                }
                try Task.checkCancellation()
                // Treble's physics solves, but its display still tears at the upper loop and the inner fold.
                guard source.family != .treble else {
                    throw ShellOpenInflation.BuildError.unsupported("Treble 上环与内折处的显示修正尚未完成（BX-43 按 Round → Donut → Treble 推进）")
                }
                let model = try ShellOpenCache.model(for: source) { stage in
                    progress?("首次导入 \(source.family == .treble ? "Treble" : "Donut")，需几分钟：\(stage)")
                }
                return (source.fingerprint, .shell(model))
            }
        }
        let (fingerprint, model) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        if let expected = reference?.sha256, expected.lowercased() != fingerprint {
            throw SceneDocument.DocumentError.identityMismatch
        }
        return try OpenBalloon(resource: try reference ?? .capture(url, sha256: fingerprint), model: model)
    }

    static func restore(_ reference: SceneDocument.Resource) async throws -> OpenBalloon {
        try await load(from: reference.resolve(), expecting: reference)
    }
}
