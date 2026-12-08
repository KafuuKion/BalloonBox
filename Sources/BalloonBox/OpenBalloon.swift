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
    /// The wall dents where props press (BB-D36): Donut and Treble with their fitted membrane, Round with its
    /// axisymmetric one turned about its axis (BB-D38).
    private let dentModel: ShellDent?
    /// What a dented mesh at a gas is drawn from: a Donut's or Treble's undented surface, or a Round's undented mesh
    /// (object space).
    private enum DentDrawing {
        case shell(ShellOpenDisplay.Taut)
        case round(PhotoMesh)
    }
    /// Dent bases at the gases solved for, newest last.
    private var dentBases: [(air: Double, base: ShellDent.Base, drawing: DentDrawing)] = []
    /// The dent the scene shows, the newest dent solved (the next solve starts from it), and the newest request with
    /// its outcome once solved.
    private var shownDent: Dent?
    private var lastDent: ShellDent.Dent?
    /// The undented wall of the last solve that found the props clear of it (BX-50): the next solve starts from it when
    /// no dent is shown, so a wall closing on a prop (one inside it, as the gas goes out) starts from where it stood
    /// clear of it. Kept when a later solve finds no state clear of the props.
    private var lastResting: ShellDent.Dent?
    /// The last wall solved around a prop inside it (BX-50), kept through solves that find no state and through the wall
    /// shown undented meanwhile, so the next solve still starts with the prop inside. It holds a prop only while that
    /// prop's centre is inside it.
    private var lastWrap: ShellDent.Dent?
    private var dentRequest: (key: [Double], air: Double, obstacles: [ShellDent.Obstacle], floor: ShellDent.Floor?,
                              budget: Double, outcome: DentOutcome?)?
    private var dentSolving = false
    /// Changes whenever the shown dent does, so a view drawn for an earlier one knows to redraw.
    private var dentRevision = 0
    /// The key of what the scene shows: the shown dent's, or that of the last request found clear.
    private var shownKey: [Double]?
    /// Solving time, seconds, spent since the shown wall on drives of held props the time limit cut short (`solveDent`).
    private var unreachedSeconds = 0.0

    private init(resource: SceneDocument.Resource, model: Model) throws {
        self.resource = resource
        self.model = model
        let dentModel: ShellDent
        switch model {
        case .shell(let shell): dentModel = ShellDent(shell: shell.shell)
        case .round(let round): dentModel = ShellDent(shell: round.dentShell())
        }
        self.dentModel = dentModel
        contactTopology = ContactTopology(model, dent: dentModel.shell)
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

    /// Both walls in object space (Y up, metres, mouth at `mouth`), dented when the shown dent is at this gas.
    func mesh(air: Double) -> PhotoMesh? {
        if let dented = lock.withLock({ shownDent?.air == air ? shownDent?.mesh : nil }) { return dented }
        return undentedMesh(air: air)
    }

    /// Both walls at `air` without a dent.
    func undentedMesh(air: Double) -> PhotoMesh? {
        if let cached = lock.withLock({ recentMeshes.last(where: { $0.air == air })?.mesh }) { return cached }
        guard let pose = pose(air: air) else { return nil }
        let local: PhotoMesh
        switch (model, pose.state) {
        case (.round(let round), .round(let p)): local = profiled("undented mesh") { round.mesh(p) }
        case (.shell(let shell), .shell(let p)): local = profiled("undented mesh") { shell.mesh(p) }
        default: return nil
        }
        let mouth = mouth
        var mesh = PhotoMesh(positions: local.positions.map { $0 + mouth }, indices: local.indices)
        mesh.normals = local.normals
        mesh.wallThickness = local.wallThickness
        // Once contact is in use, a mesh built for a new gas brings that gas's contact surface with it.
        let contact = lock.withLock({ contactWanted }) ? profiled("undented contact") { contactTopology.surface(of: mesh) } : nil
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
        guard let mesh = undentedMesh(air: air) else { return nil }
        return lock.withLock { () -> ImportedRigidContact in
            if let built = recentContacts.last(where: { $0.air == air }) { return built.surface }
            let surface = contactTopology.surface(of: mesh)
            remember(surface, at: air)
            return surface
        }
    }

    /// The contact surface at `air` if it is built; never builds. The shown dent's at its gas.
    func builtContactSurface(air: Double) -> ImportedRigidContact? {
        lock.withLock {
            contactWanted = true
            if let shownDent, shownDent.air == air { return shownDent.contact }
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

    // MARK: Dents (BB-D36)

    /// A dent the scene can show: the membrane at `air` pressed by `obstacles`, its drawn mesh and contact surface.
    struct Dent: Sendable {
        let air: Double
        /// What the scene asked for: the gas, the balloon's pose and its props' placements, flattened.
        let key: [Double]
        let result: ShellDent.Dent
        /// Per prop asked for, a free prop's step as a rigid body (BB-D39); nil for the rest, and for every prop when the
        /// free props were left out (the wall did not hold them).
        let motions: [ShellDent.Motion?]
        let mesh: PhotoMesh
        let contact: ImportedRigidContact
        /// The solve's wall-clock time with its mesh and contact surface, seconds.
        let seconds: Double
        /// Of that, the dent solve's own (with the base at a new gas), seconds.
        let solveSeconds: Double
        /// A drape (`ShellDent.wrap`, BX-50): the wall laid on the props as they stood, with no forces between them, so a
        /// free prop inside it is held where it lies until a solved wall comes back (BB-D52).
        var draped = false
    }

    /// Whether the wall shown at `air` is a drape (BB-D52).
    func drapes(at air: Double) -> Bool { lock.withLock { shownDent?.air == air && shownDent?.draped == true } }

    enum DentOutcome: Sendable {
        case dent(Dent)
        /// The props are clear of the undented wall: nothing to press. `dropped`: the free props were left out, the wall
        /// giving way under them, and nothing else pressed it.
        case clear(air: Double, key: [Double], dropped: Bool = false, shifts: [SIMD3<Double>] = [])
        /// The balloon at this gas could not be built (no pose or no mesh for it); props never cause it (BX-49).
        case failed(air: Double, key: [Double])

        var key: [Double] {
            switch self { case .dent(let d): d.key; case .clear(_, let key, _, _), .failed(_, let key): key }
        }

        /// The gas the wall shown with it stands for: the gas asked for, or one the pump has not left yet while the wall
        /// catches up with it (`solveDent`). The scene publishes this gas with it.
        var air: Double {
            switch self { case .dent(let d): d.air; case .clear(let air, _, _, _), .failed(let air, _): air }
        }
    }

    /// Whether props dent this balloon's wall: all three families do.
    var dents: Bool { dentModel != nil }

    /// The shown dent and a count that changes with it.
    var shown: (dent: Dent?, revision: Int) { lock.withLock { (shownDent, dentRevision) } }

    var shownDentKey: [Double]? { lock.withLock { shownKey } }

    /// Object space (Y up, origin at the MAX box's centre) to the membrane's frame (handoff axes, mouth at the origin).
    func membranePoint(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let q = p - SIMD3<Double>(mouth)
        return [q.x, -q.z, q.y]
    }

    static func membraneDirection(_ v: SIMD3<Double>) -> SIMD3<Double> { [v.x, -v.z, v.y] }

    /// The membrane's frame back to object space, for directions (a proper rotation, so turns too).
    static func objectDirection(_ v: SIMD3<Double>) -> SIMD3<Double> { [v.x, v.z, -v.y] }

    /// The scene's floor (world height zero, the rigid step's) under this balloon placed at `frame`, in the membrane's
    /// frame (BB-D49).
    func dentFloor(at frame: MembranePose) -> ShellDent.Floor {
        let up = Self.membraneDirection(frame.rotation.inverse.act([0, 1, 0]))
        return ShellDent.Floor(normal: up, height: simd_dot(up, membranePoint(frame.local([0, 0, 0]))))
    }

    /// A prop placed at `origin` turned by `rotation` in object space, as the dent solve takes it.
    func dentObstacle(box half: SIMD3<Double>, origin: SIMD3<Double>, rotation: simd_quatd) -> ShellDent.Obstacle {
        let axes = simd_double3x3(columns: (Self.membraneDirection(rotation.act([1, 0, 0])), Self.membraneDirection(rotation.act([0, 1, 0])),
                                            Self.membraneDirection(rotation.act([0, 0, 1]))))
        return ShellDent.Obstacle(.box(centre: membranePoint(origin), axes: axes, half: half))
    }

    func dentObstacle(sphere radius: Double, origin: SIMD3<Double>) -> ShellDent.Obstacle {
        ShellDent.Obstacle(.sphere(centre: membranePoint(origin), radius: radius))
    }

    func dentObstacle(vertices: [SIMD3<Float>], triangles: [SIMD3<Int32>], origin: SIMD3<Double>, rotation: simd_quatd) -> ShellDent.Obstacle {
        let placed = vertices.map { membranePoint(origin + rotation.act(SIMD3<Double>($0))) }
        return ShellDent.Obstacle(.mesh(.init(vertices: placed, triangles: triangles)))
    }

    /// Solves off the main actor the dent at `air` pressed by `obstacles` (membrane frame) over `floor`, starting from the
    /// newest dent solved. Asking again with the same key does nothing; a new key while a solve runs waits for it, and
    /// only the newest request is solved next. The outcome waits in `dentOutcome(for:)`. `budget` bounds the solve's time.
    func requestDent(air: Double, obstacles: [ShellDent.Obstacle], floor: ShellDent.Floor? = nil, key: [Double],
                     budget: Double = OpenBalloon.dentBudget) {
        let starts = lock.withLock { () -> Bool in
            guard dentModel != nil, dentRequest?.key != key else { return false }
            dentRequest = (key, air, obstacles, floor, budget, nil)
            guard !dentSolving else { return false }
            dentSolving = true
            return true
        }
        guard starts else { return }
        Task.detached(priority: .userInitiated) { [self] in
            while true {
                let next = lock.withLock { () -> (key: [Double], air: Double, obstacles: [ShellDent.Obstacle], floor: ShellDent.Floor?,
                                                  budget: Double)? in
                    if let request = dentRequest, request.outcome == nil {
                        return (request.key, request.air, request.obstacles, request.floor, request.budget)
                    }
                    dentSolving = false
                    return nil
                }
                guard let next else { return }
                let outcome = solveDent(air: next.air, obstacles: next.obstacles, floor: next.floor, key: next.key, budget: next.budget)
                lock.withLock { if dentRequest?.key == next.key { dentRequest?.outcome = outcome } }
            }
        }
    }

    /// The outcome of the request with `key`, once solved.
    func dentOutcome(for key: [Double]) -> DentOutcome? {
        lock.withLock { dentRequest?.key == key ? dentRequest?.outcome : nil }
    }

    /// Shows `outcome`'s dent, or the undented wall for a clear one. A failed one changes nothing.
    func show(_ outcome: DentOutcome) {
        lock.withLock {
            switch outcome {
            case .dent(let dent):
                shownDent = dent
                shownKey = dent.key
                dentRevision &+= 1
            case .clear(_, let key, _, _):
                if shownDent != nil { dentRevision &+= 1 }
                shownDent = nil
                shownKey = key
                lastDent = nil
            case .failed:
                break
            }
        }
    }

    /// Keeps the shown dent, now standing for `key`, and solves on from it (a further round that found none, BB-D49).
    func keepShownDent(as key: [Double]) {
        lock.withLock {
            guard let shownDent else { return }
            shownKey = key
            lastDent = shownDent.result
        }
    }

    /// The wall the scene shows (BB-D52): the dent, none for the undented wall, and the key of the request it answers.
    /// An undo step keeps it, so the wall comes back with the props and the gas it was shown with.
    struct ShownWall: Sendable {
        let dent: Dent?
        let key: [Double]?
    }

    var shownWall: ShownWall { lock.withLock { ShownWall(dent: shownDent, key: shownKey) } }

    /// Shows `wall` again (undo, redo, a reopened project; BB-D52), and the next solve starts from it, as from the dent
    /// it was: a wall wrapping a prop inside keeps it inside. A solve still running for the state left is not shown.
    func restore(_ wall: ShownWall) {
        let wraps = wall.dent.map { dent in dentModel?.enclosed(dent.result.obstacles, by: dent.result.wall).contains(true) == true } ?? false
        lock.withLock {
            if shownDent != nil || wall.dent != nil { dentRevision &+= 1 }
            shownDent = wall.dent
            shownKey = wall.key
            unreachedSeconds = 0
            lastDent = wall.dent?.result
            lastResting = nil
            lastWrap = wraps ? wall.dent?.result : nil
            if !dentSolving { dentRequest = nil }
        }
    }

    /// The shown wall's membrane nodes (membrane frame, metres) when a dent is shown at `air`, for a saved project
    /// (BB-D52); nil when the undented wall is shown.
    func savedWall(air: Double) -> [SIMD3<Float>]? {
        lock.withLock { shownDent?.air == air ? shownDent?.result.wall.map(SIMD3<Float>.init) : nil }
    }

    /// Shows a saved wall, `nodes` as `savedWall` gave them, at `air` around `obstacles` (a reopened project, BB-D52):
    /// the wall shown when the project was saved, wrapping or dented by the props as it was. False when the nodes do not
    /// fit this balloon's membrane or the balloon at that gas cannot be built.
    @discardableResult
    func restoreWall(air: Double, nodes: [SIMD3<Float>], obstacles: [ShellDent.Obstacle]) -> Bool {
        guard let dentModel, nodes.count == dentModel.shell.rest.count, let pose = pose(air: air),
              let (drawn, drawing) = dentBase(air: air, pose: pose).map({ ($0.base.drawn, $0.drawing) }) ?? slackDrawing(air: air, pose: pose)
        else { return false }
        let wall = nodes.map(SIMD3<Double>.init)
        let displacement = wall.indices.map { wall[$0] - drawn[$0] }
        guard let mesh = dentedMesh(drawing, displacement: displacement, outside: obstacles) else { return false }
        let result = dentModel.resting(wall: wall, displacement: displacement, obstacles: obstacles)
        // Shown as laid on the props, as a drape is, until the next solve: a prop inside it stays where it was saved.
        let dent = Dent(air: air, key: [], result: result, motions: [ShellDent.Motion?](repeating: nil, count: obstacles.count),
                        mesh: mesh, contact: contactSurface(wall: wall, mesh: mesh), seconds: 0, solveSeconds: 0,
                        draped: dentModel.enclosed(obstacles, by: wall).contains(true))
        restore(ShownWall(dent: dent, key: nil))
        return true
    }

    /// Drops the shown dent: the wall is drawn undented.
    func clearDent() {
        lock.withLock {
            if shownDent != nil { dentRevision &+= 1 }
            shownDent = nil
            shownKey = nil
            unreachedSeconds = 0
            lastDent = nil
            lastResting = nil
            lastWrap = nil
            dentRequest = dentSolving ? dentRequest : nil
        }
    }

    /// The dent base at `air`, built once, with the undented drawn surface every dented mesh at that gas starts from.
    /// Nil while slack.
    private func dentBase(air: Double, pose: Pose) -> (base: ShellDent.Base, drawing: DentDrawing)? {
        if let known = lock.withLock({ dentBases.last(where: { $0.air == air }) }) { return (known.base, known.drawing) }
        guard let dentModel else { return nil }
        let base: ShellDent.Base, drawing: DentDrawing
        switch (model, pose.state) {
        case (.shell(let shell), .shell(let p)):
            guard let physics = shell.positions(p), let taut = profiled("taut", { shell.taut(p) }) else { return nil }
            base = profiled("base") { dentModel.base(physics: physics, drawn: taut.drawnNodes, freeAir: p.freeAir) }
            drawing = .shell(taut)
        case (.round(let round), .round(let p)):
            guard let physics = round.dentPhysics(p), let mesh = undentedMesh(air: air) else { return nil }
            let drawn = contactTopology.vertices.map { membranePoint(SIMD3<Double>(mesh.positions[$0])) }
            // The turned membrane's polygon rings hold a little less than the axisymmetric surface; its gas is the
            // amount that gives the same pressure in it, so the dented pressure continues the one shown undented.
            let gas = dentModel.shell.volume(physics) * (1 + p.pressure / InflationShell.atmosphere)
            base = profiled("base") { dentModel.base(physics: physics, drawn: drawn, freeAir: gas) }
            drawing = .round(mesh)
        default:
            return nil
        }
        lock.withLock {
            dentBases.append((air, base, drawing))
            if dentBases.count > 2 { dentBases.removeFirst() }
        }
        return (base, drawing)
    }

    /// The most solving time, seconds, the wall shown and its gas wait for drives of held props cut short (`solveDent`)
    /// before one is shown as it got: the pump slows there but never stops.
    static let driveWait = 6.0

    private func solveDent(air: Double, obstacles: [ShellDent.Obstacle], floor: ShellDent.Floor?, key: [Double], budget: Double)
        -> DentOutcome {
        let began = Date()
        guard let dentModel, let pose = profiled("pose", { self.pose(air: air) }) else { return .failed(air: air, key: key) }
        guard let based = profiled("base", { self.dentBase(air: air, pose: pose) }) else {
            return slackOutcome(air: air, pose: pose, obstacles: obstacles, key: key, began: began)
        }
        let (base, drawing) = based
        var start = lock.withLock { lastDent ?? lastWrap ?? lastResting }
        let asked = obstacles.count
        var obstacles = obstacles
        // Nothing a prop does stops the gas (BX-49). Props held in place (fixed or dragged) press as far as the wall lets
        // them, the balloon bending over on its free neck (BX-53); one the time limit left short of a prop's place is
        // shown too, and the next solve carries on from it. Only when no state clear of them is found does the
        // wall show without a dent, crossing them, which a pause then marks (BX-23).
        // A wall around a prop (BX-50) the solve cannot follow, the gas going out faster than it finds the wall wrapping
        // it, is draped on it from the wall last shown instead, as when slack: the prop stays inside, and the next solve
        // starts from the drape. So too a wall last shown around a free prop inside it (BB-D52), before any solve wrapped it.
        let wrap = lock.withLock { lastWrap } ?? start.flatMap { dentModel.enclosed(obstacles, by: $0.wall).contains(true) ? $0 : nil }
        // As the gas comes back, a wall around props inside it lets go of them once the wall the gas draws keeps each on
        // its side without crossing it (BB-D52), as the undented wall lets go of a fixed prop it clears: the solve starts
        // afresh from that wall, and where it finds no dent, a free prop rests on it in the rigid step. As the gas goes
        // out, the wall closing on them keeps holding them (BB-D47).
        let rising = lock.withLock { shownDent.map { air > $0.air } ?? false }
        let unwrapShifts = rising ? wrap.flatMap { dentModel.unwrapShifts(obstacles, of: $0.wall, drawn: base.drawn) } : nil
        let unwrapped = unwrapShifts != nil
        if unwrapped {
            start = nil
        }
        func draped() -> DentOutcome? {
            guard let wrap else { return nil }
            return wrapped(air: air, key: key, drawn: base.drawn, drawing: drawing, from: wrap.wall, obstacles: obstacles, began: began)
        }
        // A newer request (the props or gas moved on) ends this solve at its next step; what it reached is kept as the
        // next solve's start (`lastDent`), and its outcome, for a key no longer asked, is dropped.
        let superseded = { [self] in lock.withLock { dentRequest.map { $0.key != key } ?? false } }
        let result: ShellDent.Dent?
        do {
            result = try dentModel.solve(base: base, obstacles: obstacles, floor: floor, start: start, budget: budget,
                                         driving: Self.dentBudget, stop: superseded)
        } catch {
            if let shifts = unwrapShifts, obstacles.allSatisfy({ !$0.isHeld }) {
                let shifted = obstacles.indices.map { obstacles[$0].placed(.init(shift: shifts[$0])) }
                let resting = dentModel.resting(wall: base.drawn, obstacles: shifted)
                lock.withLock {
                    lastDent = nil
                    lastResting = resting
                    lastWrap = nil
                }
                return .clear(air: air, key: key, dropped: false, shifts: shifts)
            } else if unwrapped, let around = wrap,
                      let continued = try? dentModel.solve(base: base, obstacles: obstacles, floor: floor, start: around,
                                                             budget: budget, driving: Self.dentBudget, stop: superseded) {
                result = continued
            } else {
                if let outcome = draped() { return outcome }
                // A free prop the wall does not hold up is left to the rigid step; the held props still press.
                let held = obstacles.filter(\.isHeld)
                guard held.count < obstacles.count, !held.isEmpty else {
                    lock.withLock { lastDent = nil }
                    return .clear(air: air, key: key, dropped: held.count < asked)
                }
                obstacles = held
                do {
                    result = try dentModel.solve(base: base, obstacles: held, floor: floor, start: start, budget: budget,
                                                 driving: Self.dentBudget, stop: superseded)
                } catch {
                    lock.withLock { lastDent = nil }
                    return .clear(air: air, key: key, dropped: true)
                }
            }
        }
        guard let result else {
            // Clear of an undented wall that keeps each prop on its side: a wall around a prop lets go of it here.
            let resting = dentModel.resting(wall: base.drawn, obstacles: obstacles)
            lock.withLock {
                lastDent = nil
                lastResting = resting
                lastWrap = nil
            }
            return .clear(air: air, key: key, dropped: obstacles.count < asked)
        }
        let motions = obstacles.count == asked ? result.motions : [ShellDent.Motion?](repeating: nil, count: asked)
        // The drawn wall keeps out of the props where the solve left them: a body where its step took it.
        let solved = result.obstacles
        let wraps = dentModel.enclosed(result.obstacles, by: result.wall).contains(true)
        lock.withLock {
            lastDent = result
            lastResting = nil
            lastWrap = wraps ? result : nil
        }
        let solveSeconds = Date().timeIntervalSince(began)
        // A prop held in place that the time limit left short of its place, driven in from outside the wall (a solve
        // started over from the undented wall, deep in): the wall clears the prop where the drive left it and may cross it
        // where it is, so it is not shown (BX-49). The wall and the gas shown stay, the pump waiting there, marked
        // unsettled so the scene asks again, and the next solve drives the prop on from where this one left it
        // (`lastDent`) rather than backing it out again. After `driveWait` seconds of such drives the one reached is
        // shown, as before, so the gas does not stop.
        let kept = lock.withLock { () -> Dent? in
            guard !result.reached, obstacles.allSatisfy(\.isHeld), unreachedSeconds < Self.driveWait, let shown = shownDent else {
                unreachedSeconds = 0
                return nil
            }
            unreachedSeconds += solveSeconds
            return shown
        }
        if let kept {
            var unsettled = kept.result
            unsettled.converged = false
            return .dent(Dent(air: kept.air, key: key, result: unsettled, motions: [ShellDent.Motion?](repeating: nil, count: asked),
                              mesh: kept.mesh, contact: kept.contact, seconds: Date().timeIntervalSince(began),
                              solveSeconds: solveSeconds, draped: kept.draped))
        }
        guard let mesh = profiled("mesh", { dentedMesh(drawing, displacement: result.displacement, outside: solved, floor: result.floor) }) else {
            return .failed(air: air, key: key)
        }
        // The contact surface takes the solved nodes themselves, so a prop meets exactly the wall the solve kept it off.
        let contact = profiled("contact") {
            contactSurface(wall: base.drawn.indices.map { base.drawn[$0] + result.displacement[$0] }, mesh: mesh)
        }
        return .dent(Dent(air: air, key: key, result: result, motions: motions, mesh: mesh, contact: contact,
                          seconds: Date().timeIntervalSince(began), solveSeconds: solveSeconds))
    }

    /// The wall `drawing` draws displaced by `displacement`, each prop in `outside` left outside it, and a Round's kept over
    /// `floor` (BB-D49), the floor its nodes were solved against.
    private func dentedMesh(_ drawing: DentDrawing, displacement: [SIMD3<Double>], outside: [ShellDent.Obstacle],
                            floor: ShellDent.Floor? = nil) -> PhotoMesh? {
        switch (model, drawing) {
        case (.shell(let shell), .shell(let taut)):
            let local = shell.mesh(taut, dent: displacement, outside: outside)
            let mouth = mouth
            var moved = PhotoMesh(positions: local.positions.map { $0 + mouth }, indices: local.indices)
            moved.normals = local.normals
            moved.wallThickness = local.wallThickness
            return moved
        case (.round(let round), .round(let undented)):
            return round.dentedMesh(undented, mouth: mouth, dent: displacement, outside: outside, floor: floor)
        default:
            return nil
        }
    }

    /// The contact surface on the membrane's nodes at `wall` (membrane frame), with the drawn mesh's normals.
    private func contactSurface(wall: [SIMD3<Double>], mesh: PhotoMesh) -> ImportedRigidContact {
        let mouth = mouth
        let rows = wall.map { h in SIMD3<Float>(Float(h.x), Float(h.z), Float(-h.y)) + mouth }
        return contactTopology.surface(nodes: rows, normals: mesh.normals.map { normals in contactTopology.vertices.map { normals[$0] } })
    }

    /// The wall draped on the props from `start` toward where `drawn` puts it (`ShellDent.wrap`, BX-50), shown as a dent
    /// the next solve starts from. Props are held where they are; a free one presses with its weight in the rigid step.
    /// Nil when the props hold no node off its drawn place.
    private func wrapped(air: Double, key: [Double], drawn: [SIMD3<Double>], drawing: DentDrawing, from start: [SIMD3<Double>],
                         obstacles: [ShellDent.Obstacle], began: Date) -> DentOutcome? {
        guard let dentModel, let wall = profiled("wrap", { dentModel.wrap(drawn: drawn, from: start, obstacles: obstacles) }) else {
            return nil
        }
        let displacement = wall.indices.map { wall[$0] - drawn[$0] }
        guard let mesh = dentedMesh(drawing, displacement: displacement, outside: obstacles) else { return nil }
        let contact = contactSurface(wall: wall, mesh: mesh)
        let result = dentModel.resting(wall: wall, displacement: displacement, obstacles: obstacles)
        let wraps = dentModel.enclosed(obstacles, by: wall).contains(true)
        lock.withLock {
            lastDent = result
            lastResting = nil
            lastWrap = wraps ? result : nil
        }
        let seconds = Date().timeIntervalSince(began)
        return .dent(Dent(air: air, key: key, result: result, motions: [ShellDent.Motion?](repeating: nil, count: obstacles.count),
                          mesh: mesh, contact: contact, seconds: seconds, solveSeconds: seconds, draped: true))
    }

    /// Slack (below P) the membrane has no equilibrium to dent: it is draped on the props from the wall last shown
    /// (`ShellDent.wrap`, BX-50), so a prop inside the balloon stays wrapped as the gas goes out, and the wall lets go of
    /// it as the gas comes back. Props are held where they are; a free one presses with its weight in the rigid step.
    private func slackOutcome(air: Double, pose: Pose, obstacles: [ShellDent.Obstacle], key: [Double], began: Date) -> DentOutcome {
        guard let dentModel, undentedMesh(air: air) != nil else {
            lock.withLock { lastDent = nil }
            return .clear(air: air, key: key)
        }
        guard let (drawn, drawing) = slackDrawing(air: air, pose: pose) else { return .failed(air: air, key: key) }
        let start = lock.withLock { (lastDent ?? lastWrap ?? lastResting)?.wall } ?? drawn
        if let outcome = wrapped(air: air, key: key, drawn: drawn, drawing: drawing, from: start, obstacles: obstacles, began: began) {
            return outcome
        }
        let resting = dentModel.resting(wall: drawn, obstacles: obstacles)
        lock.withLock {
            lastDent = nil
            lastResting = resting
            lastWrap = nil
        }
        return .clear(air: air, key: key)
    }

    /// Where a slack balloon (below P) draws its membrane's nodes, and what its dented mesh is drawn from.
    private func slackDrawing(air: Double, pose: Pose) -> (drawn: [SIMD3<Double>], drawing: DentDrawing)? {
        guard let undented = undentedMesh(air: air) else { return nil }
        let drawn = contactTopology.vertices.map { membranePoint(SIMD3<Double>(undented.positions[$0])) }
        switch (model, pose.state) {
        case (.shell(let shell), .shell(let p)):
            guard let taut = shell.slackTaut(p, nodeCount: drawn.count) else { return nil }
            return (drawn, .shell(taut))
        case (.round, .round):
            return (drawn, .round(undented))
        default:
            return nil
        }
    }

    /// A dent solve's time limit, seconds: the result is then the last iterate, clear of the props. The gas is published
    /// with its dent (lockstep), so this bounds how long a running inflation can wait for one.
    static let dentBudget = 1.0
    /// The time limit of a solve for props held in place and the gas (BX-34): the wall is shown as far as it got, and the
    /// next solve carries on from there, as interactive simulators take a fixed number of solver iterations a frame
    /// instead of solving each frame to the end. Held still, it is solved on in rounds this long, so a drag or a gas
    /// begun meanwhile waits at most one of them.
    static let motionBudget = 0.1

    #if BALLOONBOX_OFFSCREEN
    /// Whether the shown dent's wall encloses a prop's centre (BX-50).
    func shownDentWraps() -> Bool {
        guard let dentModel, let dent = shown.dent else { return false }
        return dentModel.enclosed(dent.result.obstacles, by: dent.result.wall).contains(true)
    }

    /// What a shown dent is checked against: the same gas and props solved afresh from the undented wall, to a tolerance
    /// a thousand times tighter. Call with no solve running.
    func referenceDent(for dent: Dent) -> ShellDent.Dent? {
        guard let dentModel, let pose = pose(air: dent.air), let based = dentBase(air: dent.air, pose: pose) else { return nil }
        return try? dentModel.solve(base: based.base, obstacles: dent.result.obstacles, floor: dent.result.floor, budget: 10,
                                    tolerance: 1e-9, leaning: dent.result.loose)
    }
    #endif

    /// Which drawn vertices the contact surface keeps, and how they join: the dent membrane's nodes as drawn, so the
    /// rigid wall, the dent solve and a dented wall share one surface. The drawn mesh starts with the outer wall.
    /// A Donut or Treble keeps the membrane's own nodes: the drawn wall subdivides the membrane twice, and each
    /// subdivision keeps the nodes it starts from as its first vertices, now on the drawn surface. A Round keeps the
    /// turned membrane's (BB-D38): every meridian node's ring (every second drawn ring) above the rolled lip at every
    /// fourth column, and the pole. The rolled lip and the inner wall are left out: the lip is a few millimetres round
    /// the fixed mouth, and the inner wall lies within 0.3 mm.
    struct ContactTopology: Sendable {
        let vertices: [Int]
        let triangles: [UInt32]

        init(_ model: Model, dent: InflationShell) {
            switch model {
            case .shell: vertices = Array(0..<dent.rest.count)
            case .round(let round): vertices = round.dentDrawnVertices
            }
            triangles = dent.triangles.flatMap { [UInt32($0.x), UInt32($0.y), UInt32($0.z)] }
        }

        /// The kept vertices of `mesh`, wound so their faces point the way the drawn outer wall's normals do.
        func surface(of mesh: PhotoMesh) -> ImportedRigidContact {
            guard let last = vertices.last, last < mesh.positions.count else { return ImportedRigidContact(meshes: []) }
            return surface(nodes: vertices.map { mesh.positions[$0] }, normals: mesh.normals.map { normals in vertices.map { normals[$0] } })
        }

        /// The surface through `positions`, one per kept vertex, with the drawn normals there.
        func surface(nodes positions: [SIMD3<Float>], normals: [SIMD3<Float>]?) -> ImportedRigidContact {
            var agreement: Float = 0
            if let normals {
                for t in Swift.stride(from: 0, to: triangles.count, by: 3) {
                    let a = positions[Int(triangles[t])], b = positions[Int(triangles[t + 1])], c = positions[Int(triangles[t + 2])]
                    agreement += simd_dot(simd_cross(b - a, c - a), normals[Int(triangles[t])])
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
