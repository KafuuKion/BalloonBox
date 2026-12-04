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
    /// The latest drawn meshes, newest last: running contact builds the next gas's while the viewport shows the last.
    private var recentMeshes: [(air: Double, mesh: PhotoMesh)] = []
    /// Contact (BB-D33): the drawn outer wall, coarsened, for the gases it was built at, newest last.
    private var recentContacts: [(air: Double, surface: ImportedRigidContact)] = []
    /// The gas whose contact surface is being built off the main actor.
    private var preparing: Double?
    /// Set once anything asks for contact; from then on each drawn mesh also yields its contact surface.
    private var contactWanted = false
    /// Which drawn vertices the contact surface keeps, and its triangles; fixed by the model's drawn topology.
    private let contactTopology: ContactTopology

    private init(resource: SceneDocument.Resource, model: Model) throws {
        self.resource = resource
        self.model = model
        contactTopology = ContactTopology(model)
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
        if let cached = lock.withLock({ recentMeshes.last(where: { $0.air == air })?.mesh }) { return cached }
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
        // Once contact is in use, a mesh built for a new gas brings that gas's contact surface with it.
        let contact = lock.withLock({ contactWanted }) ? contactTopology.surface(of: mesh) : nil
        lock.withLock {
            recentMeshes.append((air, mesh))
            if recentMeshes.count > 2 { recentMeshes.removeFirst() }
            if let contact { remember(contact, at: air) }
        }
        return mesh
    }

    // MARK: Contact (BB-D33)

    /// The rigid contact surface at exactly `air`, in object space. Built here when not built yet: a millisecond or two
    /// from a drawn mesh already built, else that mesh's time too.
    func contactSurface(air: Double) -> ImportedRigidContact? {
        if let built = builtContactSurface(air: air) { return built }
        guard let mesh = mesh(air: air) else { return nil }
        return lock.withLock { () -> ImportedRigidContact in
            if let built = recentContacts.last(where: { $0.air == air }) { return built.surface }
            let surface = contactTopology.surface(of: mesh)
            remember(surface, at: air)
            return surface
        }
    }

    /// The contact surface at `air` if it is built; never builds.
    func builtContactSurface(air: Double) -> ImportedRigidContact? {
        lock.withLock {
            contactWanted = true
            return recentContacts.last(where: { $0.air == air })?.surface
        }
    }

    /// Builds the contact surface at `air` off the main actor, with the drawn mesh the viewport will then find ready.
    /// One build at a time: asking for another gas while one runs does nothing; ask again later.
    func prepareContactSurface(air: Double) {
        let starts = lock.withLock { () -> Bool in
            contactWanted = true
            guard preparing == nil, !recentContacts.contains(where: { $0.air == air }) else { return false }
            preparing = air
            return true
        }
        guard starts else { return }
        Task.detached(priority: .userInitiated) { [self] in
            _ = contactSurface(air: air)
            lock.withLock { preparing = nil }
        }
    }

    /// Call with the lock held.
    private func remember(_ surface: ImportedRigidContact, at air: Double) {
        recentContacts.removeAll { $0.air == air }
        recentContacts.append((air, surface))
        if recentContacts.count > 3 { recentContacts.removeFirst() }
    }

    /// Which drawn vertices the contact surface keeps, and how they join. The drawn mesh starts with the outer wall.
    /// A Donut or Treble keeps the membrane's own nodes: the drawn wall subdivides the membrane twice, and each
    /// subdivision keeps the nodes it starts from as its first vertices, now on the drawn surface. A Round keeps every
    /// fourth point around and along its meridian above the rolled lip, and the pole. The rolled lip and the inner
    /// wall are left out: the lip is a few millimetres round the fixed mouth, and the inner wall lies within 0.3 mm.
    struct ContactTopology: Sendable {
        let vertices: [Int]
        let triangles: [UInt32]

        init(_ model: Model) {
            switch model {
            case .shell(let shell):
                vertices = Array(0..<shell.shell.rest.count)
                triangles = shell.shell.triangles.flatMap { [UInt32($0.x), UInt32($0.y), UInt32($0.z)] }
            case .round(let round):
                let n = round.columnCount, stride = Self.roundStride
                let rings = Array(Swift.stride(from: round.lipRingCount, to: round.ringCount - 1, by: stride)) + [round.ringCount - 1]
                let around = Array(Swift.stride(from: 0, to: n, by: stride))
                var vertices = rings.flatMap { k in around.map { k * n + $0 } }
                vertices.append(round.ringCount * n)
                let pole = UInt32(vertices.count - 1), m = around.count
                var triangles: [UInt32] = []
                for r in 0..<rings.count {
                    for j in 0..<m {
                        let a = UInt32(r * m + j), b = UInt32(r * m + (j + 1) % m)
                        if r + 1 < rings.count {
                            let c = a + UInt32(m), d = b + UInt32(m)
                            triangles += [a, b, d, a, d, c]
                        } else {
                            triangles += [a, b, pole]
                        }
                    }
                }
                self.vertices = vertices
                self.triangles = triangles
            }
        }

        static let roundStride = 4

        /// The kept vertices of `mesh`, wound so their faces point the way the drawn outer wall's normals do.
        func surface(of mesh: PhotoMesh) -> ImportedRigidContact {
            guard let last = vertices.last, last < mesh.positions.count else { return ImportedRigidContact(meshes: []) }
            let positions = vertices.map { mesh.positions[$0] }
            var agreement: Float = 0
            if let normals = mesh.normals {
                for t in Swift.stride(from: 0, to: triangles.count, by: 3) {
                    let a = positions[Int(triangles[t])], b = positions[Int(triangles[t + 1])], c = positions[Int(triangles[t + 2])]
                    agreement += simd_dot(simd_cross(b - a, c - a), normals[vertices[Int(triangles[t])]])
                }
            }
            var contact = PhotoMesh(positions: positions, indices: triangles)
            contact.reversesWinding = agreement < 0
            return ImportedRigidContact(meshes: [contact])
        }
    }

    enum LoadError: LocalizedError {
        case unrecognized

        var errorDescription: String? {
            "所选文件不是可充放气气球的交接包。请选择 Round v11 解开态交接包，或 Donut D20 v5、Treble 解开态物理补充包（zip 或解压后的文件夹）。"
        }
    }

    /// Reads the handoff (zip or folder) and derives the model away from the main actor. Round v11 takes a
    /// second or two; a Donut's or Treble's first derivation takes minutes and is then cached by its contents. `progress`
    /// hears, from the worker, what a long derivation is doing, in words for the person waiting; `lead` says why it
    /// runs (a first import, or a project opened where this Mac has no cached fit).
    static func load(from url: URL, expecting reference: SceneDocument.Resource? = nil, lead: String = "首次导入",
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
                let model = try ShellOpenCache.model(for: source) { stage in
                    progress?("\(lead) \(source.family == .treble ? "Treble" : "Donut")，需几分钟：\(stage)")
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

    static func restore(_ reference: SceneDocument.Resource,
                        progress: (@Sendable (String) -> Void)? = nil) async throws -> OpenBalloon {
        try await load(from: reference.resolve(), expecting: reference, lead: "本机无拟合缓存，重新拟合", progress: progress)
    }
}
