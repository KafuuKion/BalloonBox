import Foundation
import Synchronization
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
    private let sourceEnvelope: SIMD3<Float>
    let scale: Float
    var envelope: SIMD3<Float> { sourceEnvelope * scale }
    var lengthScale: Double { Double(scale) }
    var volumeScale: Double { lengthScale * lengthScale * lengthScale }
    private let lock = NSLock()
    /// The latest solved poses, newest last. The running step, the inspector and a mesh build in the
    /// background ask for nearby amounts at once; each finds its own here instead of re-solving.
    private var recentPoses: [Pose] = []
    /// The latest drawn meshes, newest last: running contact builds the next gas's while the viewport shows the last.
    private var recentMeshes: [(air: Double, source: PhotoMesh, scene: PhotoMesh)] = []
    /// Contact (BB-D33): the drawn outer wall, coarsened, for the gases it was built at, newest last.
    private var recentContacts: [(air: Double, surface: ImportedRigidContact)] = []
    /// The gas whose contact surface is being built off the main actor.
    private var preparing: Double?
    /// Set once anything asks for contact; from then on each drawn mesh also yields its contact surface.
    private var contactWanted = false
    /// Which drawn vertices the contact surface keeps, and its triangles; fixed by the model's drawn topology.
    private let contactTopology: ContactTopology
    let surfaceCreases: SurfaceCreases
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
    // Reuse fitted curves and stencils when the user stops the pump, pauses,
    // repositions a tool or undoes an edit. They depend only on source and scale.
    private var dynamicsAsset: (id: UUID, asset: AssetShell)?
    func assetForDynamics(id: UUID) -> AssetShell? {
        if let cached = lock.withLock({ dynamicsAsset }), cached.id == id { return cached.asset }
        guard let asset = AssetShell(self, id: id) else { return nil }
        lock.withLock { dynamicsAsset = (id, asset) }
        return asset
    }

    private var committed: SceneWall?
    private var committedContact: ImportedRigidContact?
    var dynamicsState: SceneShellState? { lock.withLock { committed?.state } }
    var dynamicsBounds: (lower: SIMD3<Float>, upper: SIMD3<Float>)? {
        lock.withLock { committed.map { ($0.lower, $0.upper) } }
    }

    /// Publish one immutable mesh for inspection, photography, hit testing and the viewport.
    func publishDynamics(_ wall: SceneWall?) {
        lock.withLock {
            committed = wall
            committedContact = nil
            shownDent = nil
            shownKey = nil
            shownTools = []
            dentRevision &+= 1
        }
    }

    /// Leaving physics keeps the deformed shape but ends all motion, including
    /// the per-node momentum which is absent from the editor's rigid velocity fields.
    func stopDynamics() {
        lock.withLock {
            guard let count = committed?.state.velocities.count else { return }
            committed?.state.velocities = Array(repeating: .zero, count: count)
            committed?.velocity = .zero
            committed?.angularVelocity = .zero
        }
    }

    private var shownDent: Dent?
    private var lastDent: ShellDent.Dent?
    private var shownTools: [UUID] = []
    private var lastDentTools: [UUID] = []
    private var lastDentWasWaypoint = false
    /// The undented wall of the last solve that found the props clear of it (BX-50): the next solve starts from it when
    /// no dent is shown, so a wall closing on a prop (one inside it, as the gas goes out) starts from where it stood
    /// clear of it. Kept when a later solve finds no state clear of the props.
    private var lastResting: ShellDent.Dent?
    /// The last wall solved around a prop inside it (BX-50), kept through solves that find no state and through the wall
    /// shown undented meanwhile, so the next solve still starts with the prop inside. It holds a prop only while that
    /// prop's centre is inside it.
    private var lastWrap: ShellDent.Dent?
    /// Reuse a traction distribution for successive Newton slices at unchanged gas and settings.
    private struct ResolvedSurfaceForce: Sendable {
        let air: Double
        let control: OpenBalloonSurfaceForce
        let nodalForces: [Int: SIMD3<Double>]
        let vertexAreas: [Int: Double]
        let area: Double
        let totalNewtons: SIMD3<Double>

        func resultant(in mesh: PhotoMesh) -> OpenBalloonSurfaceForce.Resultant {
            let point = vertexAreas.keys.sorted().reduce(SIMD3<Double>.zero) { sum, i in
                sum + (vertexAreas[i]! / area) * SIMD3<Double>(mesh.positions[i])
            }
            return .init(localPoint: point, localNewtons: totalNewtons)
        }
    }
    private var recentSurfaceForces: [ResolvedSurfaceForce] = []
    private struct DentRequest {
        let id = UUID()
        let key: [Double]
        let air: Double
        let fromAir: Double
        let obstacles: [ShellDent.Obstacle]
        let tools: [UUID]
        let supportedInside: [Int]
        let recedingInside: [Int]
        let rigidInside: [Int]
        let floor: ShellDent.Floor?
        let surfaceForce: OpenBalloonSurfaceForce?
        let budget: Double
        let interactive: Bool
        let draggingTool: Bool
        var outcome: DentOutcome?
    }
    private var dentRequest: DentRequest?
    private var dentSolving = false
    /// Changes whenever the shown dent does, so a view drawn for an earlier one knows to redraw.
    private var dentRevision = 0
    /// The key of what the scene shows: the shown dent's, or that of the last request found clear.
    private var shownKey: [Double]?

    private init(resource: SceneDocument.Resource, model: Model) throws {
        self.resource = resource
        self.model = model
        scale = 1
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
            surfaceCreases = SurfaceCreases(round.mesh(max), retained: contactTopology.vertices,
                                             normalAir: round.endpointAir[.normal]!)
            let extent = round.extent(max)
            sourceEnvelope = SIMD3(Float(extent.width), Float(extent.height), Float(extent.width))
        case .shell(let shell):
            guard let max = shell.pose(freeAir: shell.endpointAir[.max]!) else {
                throw PhotoCheckError("无法求解交接包的最大充气状态。")
            }
            // Handoff X stays X; its depth Y becomes the scene's Z.
            surfaceCreases = SurfaceCreases(shell.mesh(max), retained: contactTopology.vertices,
                                             normalAir: shell.endpointAir[.normal]!)
            let extent = shell.extent(max)
            sourceEnvelope = SIMD3(Float(2 * extent.halfX), Float(extent.height), Float(2 * extent.halfY))
        }
    }

    private init(source: OpenBalloon, scale: Float) {
        resource = source.resource
        model = source.model
        sourceEnvelope = source.sourceEnvelope
        contactTopology = source.contactTopology
        surfaceCreases = source.surfaceCreases
        dentModel = source.dentModel
        self.scale = scale
    }

    /// The fitted geometry is immutable and shared. A new size has its own shown wall and solver history.
    func scaled(to factor: Float) -> OpenBalloon {
        factor == scale ? self : placed(scale: factor)
    }

    func placed(scale: Float) -> OpenBalloon { OpenBalloon(source: self, scale: scale) }

    var displayName: String {
        switch model {
        case .round: "Round v11（解开）"
        case .shell(let shell): "\(shell.family.displayName)（解开）"
        }
    }

    /// What the drawn surface is, for the inspector.
    var geometryDescription: String {
        switch model {
        case .round: "Round v11 OPEN 中面＋壁厚"
        case .shell(let shell): "\(shell.family.displayName) OPEN 外壁膜＋壁厚，气嘴卷边按 P 原样"
        }
    }

    /// The mouth in object space.
    var mouth: SIMD3<Float> { sourceMouth * scale }
    private var sourceMouth: SIMD3<Float> { [0, -sourceEnvelope.y / 2, 0] }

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

    func gasReadout(air: Double) -> (volume: Double, pressure: Double)? {
        if let state = dynamicsState, state.air == air { return (state.volume, state.pressure) }
        if let dent = lock.withLock({ shownDent }), dent.air == air, dent.surfaceForce != nil, !dent.draped {
            return (dent.result.volume * volumeScale, dent.result.pressure)
        }
        return pose(air: air).map { ($0.volume * volumeScale, $0.pressure) }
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
        if let mesh = viewportSample(air: air).dentMesh { return mesh }
        return undentedMesh(air: air)
    }

    /// A viewport can use a dent immediately. If it needs to build an undented mesh, this revision
    /// belongs to the same selection of the display source and can be checked after that work.
    func viewportSample(air: Double) -> (revision: Int, dentMesh: PhotoMesh?) {
        lock.withLock {
            if let committed, committed.state.air == air { return (dentRevision, committed.mesh) }
            return (dentRevision, shownDent?.air == air ? shownDent?.mesh : nil)
        }
    }

    /// Both walls at `air` without a dent.
    func undentedMesh(air: Double) -> PhotoMesh? {
        undentedMeshes(air: air)?.scene
    }

    /// Exact mid-surface node positions of the unobstructed equilibrium at `air` in object-local coordinates,
    /// used purely as an incremental continuation predictor in `BalloonAVBD` (zero family special cases).
    func equilibriumMidSurfaceNodes(air: Double, vertices: [Int], stride: Int) -> [DynamicsPoint]? {
        guard let mesh = undentedMeshes(air: air)?.scene,
              mesh.positions.count >= 2 * stride else { return nil }
        return vertices.map { i in
            (DynamicsPoint(mesh.positions[i]) + DynamicsPoint(mesh.positions[i + stride])) * 0.5
        }
    }

    private func sourceMesh(_ pose: Pose) -> PhotoMesh? {
        let local: PhotoMesh
        switch (model, pose.state) {
        case (.round(let round), .round(let p)): local = profiled("undented mesh") { round.mesh(p) }
        case (.shell(let shell), .shell(let p)): local = profiled("undented mesh") { shell.mesh(p) }
        default: return nil
        }
        return local
    }

    private func undentedMeshes(air: Double) -> (source: PhotoMesh, scene: PhotoMesh)? {
        if let cached = lock.withLock({ recentMeshes.last(where: { $0.air == air }) }) {
            return (cached.source, cached.scene)
        }
        guard let pose = pose(air: air) else { return nil }
        guard let local = sourceMesh(pose) else { return nil }
        let source = local.scaled(by: 1, offset: sourceMouth)
        var mesh = sceneMesh(source)
        if mesh.normals != nil {
            surfaceCreases.shade(&mesh.normals!, weight: surfaceCreases.weight(air: air))
        }
        // Once contact is in use, a mesh built for a new gas brings that gas's contact surface with it.
        let contact = lock.withLock({ contactWanted }) ? profiled("undented contact") { contactTopology.surface(of: mesh) } : nil
        lock.withLock {
            recentMeshes.append((air, source, mesh))
            if recentMeshes.count > 2 { recentMeshes.removeFirst() }
            if let contact { remember(contact, at: air) }
        }
        return (source, mesh)
    }

    private func sceneMesh(_ source: PhotoMesh) -> PhotoMesh {
        source.scaled(by: scale)
    }

    /// The decimated wall used for prop contact omits the rolled lip. Ground the released
    /// balloon on the displayed mesh, including that lip. Translation changes no local support.
    @MainActor private var groundSupport: (token: UInt64, up: SIMD3<Double>, point: SIMD3<Double>)?

    @MainActor
    func floorSupport(air: Double, contactToken: UInt64, localUp: SIMD3<Double>) -> SIMD3<Double>? {
        if let previous = groundSupport, previous.token == contactToken, previous.up == localUp {
            return previous.point
        }
        guard let mesh = mesh(air: air), !mesh.positions.isEmpty else { return nil }
        var height = Double.infinity
        var total = SIMD3<Double>.zero
        var count = 0
        // Average a level set of supporting vertices so a horizontal rolled rim resting on its
        // entire circumference does not tip around an arbitrary first vertex.
        let tolerance = Double(envelope.y.ulp) * 2
        for position in mesh.positions {
            let point = SIMD3<Double>(position)
            let y = simd_dot(point, localUp)
            guard y <= height + tolerance else { continue }
            if y < height - tolerance {
                total = .zero
                count = 0
            }
            height = min(height, y)
            total += point
            count += 1
        }
        guard count > 0 else { return nil }
        let center = total / Double(count)
        let point = center + (height - simd_dot(center, localUp)) * localUp
        groundSupport = (contactToken, localUp, point)
        return point
    }

    // MARK: Contact (BB-D33)

    /// The rigid contact surface at exactly `air`, in object space. Built here when not built yet: a millisecond or two
    /// from a drawn mesh already built, else that mesh's time too. Disable the shown dent only to validate an
    /// undented candidate before making it current.
    func contactSurface(air: Double, useShownDent: Bool = true) -> ImportedRigidContact? {
        if let built = builtContactSurface(air: air, useShownDent: useShownDent) { return built }
        guard let mesh = undentedMesh(air: air) else { return nil }
        return lock.withLock { () -> ImportedRigidContact in
            if let built = recentContacts.last(where: { $0.air == air }) { return built.surface }
            let surface = contactTopology.surface(of: mesh)
            remember(surface, at: air)
            return surface
        }
    }

    /// The contact surface at `air` if it is built; never builds. The shown dent's at its gas.
    func builtContactSurface(air: Double, useShownDent: Bool = true) -> ImportedRigidContact? {
        lock.withLock {
            contactWanted = true
            if useShownDent, let committed, committed.state.air == air {
                if committedContact == nil { committedContact = contactTopology.surface(of: committed.mesh) }
                return committedContact
            }
            if useShownDent, let shownDent, shownDent.air == air { return shownDent.contact }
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
        var usesProjectedContact = false
        var continuesToolPath = false
        var surfaceForce: OpenBalloonSurfaceForce? = nil
        var forceResultant: OpenBalloonSurfaceForce.Resultant? = nil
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
        sourceMembranePoint(p / lengthScale)
    }

    private func sourceMembranePoint(_ p: SIMD3<Double>) -> SIMD3<Double> {
        Self.membraneDirection(p - SIMD3<Double>(sourceMouth))
    }

    static func membraneDirection(_ v: SIMD3<Double>) -> SIMD3<Double> { [v.x, -v.z, v.y] }

    /// The membrane's frame back to object space, for directions (a proper rotation, so turns too).
    static func objectDirection(_ v: SIMD3<Double>) -> SIMD3<Double> { [v.x, v.z, -v.y] }

    func surfaceForceAnchor(for triangle: WorkspaceSurfacePicker.Hit.Triangle, air: Double) -> OpenBalloonSurfaceForce.Anchor? {
        guard triangle.partIndex == 0 else { return nil }
        let anchor = OpenBalloonSurfaceForce.Anchor(face: triangle.sourceFace, corners: triangle.corners,
                                                    barycentric: triangle.barycentric)
        return surfaceForceFrame(for: anchor, air: air) == nil ? nil : anchor
    }

    func surfaceForceFrame(for anchor: OpenBalloonSurfaceForce.Anchor, air: Double) -> ImportedSurfaceForce.AnchorFrame? {
        mesh(air: air).flatMap { anchor.frame(in: $0) }
    }

    /// P is the stress-free reference for the shell. Lower amounts only have an authored collapse surface.
    func supportsSurfaceForce(at air: Double) -> Bool { air >= self.air(at: .puffed) }

    private func resolvedSurfaceForce(_ control: OpenBalloonSurfaceForce, air: Double, nodeCount: Int,
                                      stopped: () -> Bool) -> ResolvedSurfaceForce? {
        if let cached = lock.withLock({ recentSurfaceForces.last(where: { $0.air == air && $0.control == control }) }) {
            return cached
        }
        guard control.isValid, let mesh = undentedMesh(air: air), !stopped(),
              let patch = control.patch(in: mesh, stopped: stopped),
              let magnitude = control.load.totalNewtons(effectiveSquareMetres: patch.area),
              let unit = ImportedSurfaceForce.Control.unit(control.localDirection) else { return nil }
        var weights = [Double](repeating: 0, count: nodeCount)
        for vertex in patch.vertexAreas.keys.sorted() {
            let area = patch.vertexAreas[vertex]!
            switch model {
            case .shell(let shell): shell.accumulateDentForceWeights(at: vertex, area: area, into: &weights)
            case .round(let round): round.accumulateDentForceWeights(at: vertex, area: area, into: &weights)
            }
        }
        // The solver uses the reference-sized membrane with the same stress law at every scene scale.
        // Virtual work therefore uses the world load divided by the scene-to-reference area ratio.
        let intensity = magnitude / patch.area / (lengthScale * lengthScale)
        guard intensity.isFinite else { return nil }
        let direction = Self.membraneDirection(unit)
        var forces: [Int: SIMD3<Double>] = [:]
        for node in weights.indices where weights[node] != 0 {
            let load = (intensity * weights[node]) * direction
            guard simd_reduce_max(simd_abs(load)).isFinite else { return nil }
            forces[node] = load
        }
        let resolved = ResolvedSurfaceForce(air: air, control: control, nodalForces: forces,
                                            vertexAreas: patch.vertexAreas, area: patch.area,
                                            totalNewtons: magnitude * unit)
        lock.withLock {
            recentSurfaceForces.append(resolved)
            if recentSurfaceForces.count > 2 { recentSurfaceForces.removeFirst() }
        }
        return resolved
    }

    func surfaceForceResultant(for control: OpenBalloonSurfaceForce, air: Double) -> OpenBalloonSurfaceForce.Resultant? {
        lock.withLock {
            guard let shownDent, shownDent.air == air, shownDent.surfaceForce == control else { return nil }
            return shownDent.forceResultant
        }
    }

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
        return ShellDent.Obstacle(.box(centre: membranePoint(origin), axes: axes, half: half / lengthScale))
    }

    func dentObstacle(sphere radius: Double, origin: SIMD3<Double>) -> ShellDent.Obstacle {
        ShellDent.Obstacle(.sphere(centre: membranePoint(origin), radius: radius / lengthScale))
    }

    func dentObstacle(vertices: [SIMD3<Float>], triangles: [SIMD3<Int32>], origin: SIMD3<Double>, rotation: simd_quatd) -> ShellDent.Obstacle {
        let placed = vertices.map { membranePoint(origin + rotation.act(SIMD3<Double>($0))) }
        return ShellDent.Obstacle(.mesh(.init(vertices: placed, triangles: triangles)))
    }

    var hasRoundMembrane: Bool {
        if case .round = model { return true }
        return false
    }

    /// Solves off the main actor the dent at `air` pressed by `obstacles` (membrane frame) over `floor`, starting from the
    /// newest dent solved. Asking again with the same key does nothing; a new key while a solve runs waits for it, and
    /// only the newest request is solved next. The outcome waits in `dentOutcome(for:)`. `budget` bounds the solve's time.
    func requestDent(air: Double, fromAir: Double, obstacles: [ShellDent.Obstacle], tools: [UUID] = [],
                     supportedInside: [Int] = [], recedingInside: [Int] = [], rigidInside: [Int] = [],
                     floor: ShellDent.Floor? = nil,
                     surfaceForce: OpenBalloonSurfaceForce? = nil, key: [Double],
                     budget: Double = OpenBalloon.dentBudget, interactive: Bool = false, draggingTool: Bool = false, continuing: Bool = false) {
        let starts = lock.withLock { () -> Bool in
            guard dentModel != nil, dentRequest?.key != key || (continuing && dentRequest?.outcome != nil) else { return false }
            dentRequest = DentRequest(key: key, air: air, fromAir: fromAir, obstacles: obstacles, tools: tools,
                                      supportedInside: supportedInside, recedingInside: recedingInside,
                                      rigidInside: rigidInside, floor: floor, surfaceForce: surfaceForce,
                                      budget: budget, interactive: interactive, draggingTool: draggingTool)
            guard !dentSolving else { return false }
            dentSolving = true
            return true
        }
        guard starts else { return }
        Task.detached(priority: .userInitiated) { [self] in
            while true {
                let next = lock.withLock { () -> DentRequest? in
                    if let request = dentRequest, request.outcome == nil { return request }
                    dentSolving = false
                    return nil
                }
                guard let next else { return }
                let outcome = solveDent(next)
                lock.withLock { if dentRequest?.id == next.id { dentRequest?.outcome = outcome } }
            }
        }
    }

    /// The outcome of the request with `key`, once solved.
    func dentOutcome(for key: [Double]) -> DentOutcome? {
        lock.withLock { dentRequest?.key == key ? dentRequest?.outcome : nil }
    }

    /// The next solve starts from the wall the scene still has, even if an earlier solve just finished.
    func cancelDentRequest() {
        lock.withLock {
            guard dentRequest != nil else { return }
            dentRequest = nil
            lastDent = shownDent?.result
            lastDentTools = shownTools
            lastDentWasWaypoint = shownDent?.continuesToolPath == true
            lastResting = nil
            lastWrap = shownDent?.draped == true ? shownDent?.result : nil
        }
    }

    /// Shows `outcome`'s dent, or the undented wall for a clear one. A failed one changes nothing.
    func show(_ outcome: DentOutcome) {
        lock.withLock {
            switch outcome {
            case .dent(let dent):
                shownDent = dent
                shownKey = dent.key
                shownTools = lastDentTools
                dentRevision &+= 1
            case .clear(_, let key, _, _):
                if shownDent != nil { dentRevision &+= 1 }
                shownDent = nil
                shownKey = key
                shownTools = []
                lastDent = nil
                lastDentTools = []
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
            lastDentTools = shownTools
            lastDentWasWaypoint = shownDent.continuesToolPath
        }
    }

    /// The wall the scene shows (BB-D52): the dent, none for the undented wall, and the key of the request it answers.
    /// An undo step keeps it, so the wall comes back with the props and the gas it was shown with.
    struct ShownWall: Sendable {
        let dent: Dent?
        let key: [Double]?
        var tools: [UUID] = []
        var dynamics: SceneWall? = nil
    }

    var shownWall: ShownWall { lock.withLock { ShownWall(dent: shownDent, key: shownKey, tools: shownTools, dynamics: committed) } }

    /// Shows `wall` again (undo, redo, a reopened project; BB-D52), and the next solve starts from it, as from the dent
    /// it was: a wall wrapping a prop inside keeps it inside. A solve still running for the state left is not shown.
    func restore(_ wall: ShownWall) {
        lock.withLock {
            if shownDent != nil || wall.dent != nil || committed != nil || wall.dynamics != nil { dentRevision &+= 1 }
            committed = wall.dynamics
            committedContact = nil
            shownDent = wall.dent
            shownKey = wall.key
            shownTools = wall.tools
            lastDent = wall.dent?.result
            lastDentTools = wall.tools
            lastDentWasWaypoint = wall.dent?.continuesToolPath == true
            lastResting = nil
            lastWrap = wall.dent?.draped == true ? wall.dent?.result : nil
            dentRequest = nil
        }
    }

    /// The shown wall's membrane nodes (membrane frame, metres) when a dent is shown at `air`, for a saved project
    /// (BB-D52); nil when the undented wall is shown.
    func savedWall(air: Double) -> [SIMD3<Float>]? {
        lock.withLock {
            guard let dent = shownDent, dent.air == air else { return nil }
            if dent.usesProjectedContact {
                return contactTopology.vertices.map { SIMD3<Float>(membranePoint(SIMD3<Double>(dent.mesh.positions[$0]))) }
            }
            return dent.result.wall.map(SIMD3<Float>.init)
        }
    }

    /// Shows a saved wall, `nodes` as `savedWall` gave them, at `air` around `obstacles` (a reopened project, BB-D52):
    /// the wall shown when the project was saved, wrapping or dented by the props as it was. False when the nodes do not
    /// fit this balloon's membrane or the balloon at that gas cannot be built.
    @discardableResult
    func restoreWall(air: Double, nodes: [SIMD3<Float>], obstacles: [ShellDent.Obstacle],
                     tools: [UUID] = [], floor: ShellDent.Floor? = nil) -> Bool {
        guard let dentModel, nodes.count == dentModel.shell.rest.count, let pose = pose(air: air) else { return false }
        let taut = dentBase(air: air, pose: pose)
        guard let (drawn, drawing) = taut.map({ ($0.base.drawn, $0.drawing) }) ?? slackDrawing(air: air, pose: pose)
        else { return false }
        let wall = nodes.map(SIMD3<Double>.init)
        let displacement = wall.indices.map { wall[$0] - drawn[$0] }
        let drawingFloor = taut == nil ? nil : floor
        guard let mesh = dentedMesh(drawing, displacement: displacement, outside: obstacles, floor: drawingFloor) else { return false }
        var result = dentModel.resting(wall: wall, displacement: displacement, obstacles: obstacles)
        result.floor = drawingFloor
        // Shown as laid on the props, as a drape is, until the next solve: a prop inside it stays where it was saved.
        let dent = Dent(air: air, key: [], result: result, motions: [ShellDent.Motion?](repeating: nil, count: obstacles.count),
                        mesh: mesh, contact: contactSurface(wall: wall, mesh: mesh), seconds: 0, solveSeconds: 0,
                        draped: dentModel.enclosed(obstacles, by: wall).contains(true))
        // The next held-tool move can continue from the restored wall only when the IDs
        // correspond to the solver's actual obstacles, in the same order.
        let matchedTools = tools.count == result.obstacles.count ? tools : []
        restore(ShownWall(dent: dent, key: nil, tools: matchedTools))
        return true
    }

    /// Drops the shown dent: the wall is drawn undented.
    func clearDent() {
        lock.withLock {
            if shownDent != nil { dentRevision &+= 1 }
            shownDent = nil
            shownKey = nil
            shownTools = []
            lastDent = nil
            lastDentTools = []
            lastResting = nil
            lastWrap = nil
            dentRequest = nil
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
            guard let physics = round.dentPhysics(p), let mesh = undentedMeshes(air: air)?.source else { return nil }
            let drawn = contactTopology.vertices.map { sourceMembranePoint(SIMD3<Double>(mesh.positions[$0])) }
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

    private func solveDent(_ request: DentRequest) -> DentOutcome {
        let began = Date()
        let (air, key, floor, budget) = (request.air, request.key, request.floor, request.budget)
        let driving = request.interactive ? budget : Self.dentBudget
        let asked = request.obstacles.count
        var obstacles = request.obstacles
        let superseded = { [self] in lock.withLock { dentRequest?.id != request.id } }
        guard let dentModel, let pose = profiled("pose", { self.pose(air: air) }) else { return .failed(air: air, key: key) }
        let (previous, startingTools, wasWaypoint) = lock.withLock {
            (lastDent ?? lastWrap ?? lastResting, lastDent == nil ? [] : lastDentTools, lastDent != nil && lastDentWasWaypoint)
        }
        var start = previous
        // After a pause or restore an undented wall can already enclose a prop. Preserve its side when the first
        // requested gas would otherwise put the undented wall across it (or entirely on the other side).
        if start == nil, request.fromAir != air, let from = self.pose(air: request.fromAir),
           let wall = dentBase(air: request.fromAir, pose: from)?.0.drawn ?? slackDrawing(air: request.fromAir, pose: from)?.drawn,
           dentModel.enclosed(obstacles, by: wall).contains(true) {
            start = dentModel.resting(wall: wall, obstacles: obstacles)
        }
        guard !superseded() else { return .failed(air: air, key: key) }
        let based: (base: ShellDent.Base, drawing: DentDrawing)? = profiled("base") {
            if let taut = self.dentBase(air: air, pose: pose) { return taut }
            // At P, the exact endpoint is kept as a collapsed-pose sentinel by the inflation table.
            // Its stress-free shell is available independently and can carry a local load at zero gauge pressure.
            guard request.surfaceForce != nil, air == self.air(at: .puffed),
                  let (drawn, drawing) = slackDrawing(air: air, pose: pose) else { return nil }
            let rest = dentModel.shell.rest
            return (base: dentModel.base(physics: rest, drawn: drawn, freeAir: dentModel.shell.volume(rest)), drawing: drawing)
        }
        guard let based else {
            return slackOutcome(request, pose: pose, start: start, began: began)
        }
        var base = based.base
        let drawing = based.drawing
        let resolvedForce: ResolvedSurfaceForce?
        if let control = request.surfaceForce {
            guard let resolved = resolvedSurfaceForce(control, air: air, nodeCount: base.physics.count, stopped: superseded)
            else { return .failed(air: air, key: key) }
            base.localForces = resolved.nodalForces
            resolvedForce = resolved
        } else {
            resolvedForce = nil
        }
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
        // A free enclosed prop can stand clear of the reference shape because the shown dent supports it.
        // Start from that loaded wall only while the same prop still has a supporting contact with it.
        let shownSupport = lock.withLock { () -> ShellDent.Dent? in
            guard !request.supportedInside.isEmpty, let shownDent, !shownDent.draped, !shownDent.usesProjectedContact,
                  shownDent.air == request.fromAir, shownTools == request.tools else { return nil }
            return shownDent.result
        }
        let continuesSupport = shownSupport.map { dent in
            if dentModel.supportsLoadedProps(request.supportedInside, on: dent, at: base, obstacles: obstacles) { return true }
            guard case .round = model else { return false }
            if dent.reached, dent.forces.count == obstacles.count,
               request.rigidInside.contains(where: { simd_dot(dent.forces[$0], obstacles[$0].load) > 0 }) {
                return true
            }
            guard !request.recedingInside.isEmpty else { return false }
            return dentModel.canResumeRecedingSupport(request.recedingInside, on: dent, at: base, obstacles: obstacles)
        } ?? false
        if continuesSupport {
            start = shownSupport
        } else if unwrapped {
            start = nil
        }
        func draped() -> DentOutcome? {
            guard let wrap else { return nil }
            return wrapped(request, drawn: base.drawn, drawing: drawing, from: wrap.wall, obstacles: obstacles, began: began)
        }
        // An interrupted solve ends at its next step without changing the next solve's starting wall.
        let sameHeldTools = startingTools == request.tools && request.tools.count == obstacles.count && obstacles.allSatisfy(\.isHeld)
        let result: ShellDent.Dent?
        var reachedToolPose = true
        // Check one step in an idle, same-gas refinement. The coarse solve gets its usual interactive budget;
        // this short, separately cancellable slice also serves any prefix checks after a witnessed crossing.
        var sawFineWallCrossing = false
        let fineWall: ShellDent.FineWallCheck?
        if case .shell(let shell) = model, case .shell(let taut) = drawing, sameHeldTools,
           air == request.fromAir, !request.interactive {
            let held = obstacles
            let (offset, scale) = (sourceMouth, self.scale)
            let clock = ContinuousClock()
            var checkUntil: ContinuousClock.Instant?
            fineWall = { step, afterCrossing in
                guard checkUntil == nil || afterCrossing else { return .unsupported }
                let deadline = checkUntil ?? clock.now + .milliseconds(150)
                checkUntil = deadline
                let decision = shell.checkFineWallStep(step, from: taut, outside: held, floor: floor, offset: offset,
                                                       scale: scale, stopped: { clock.now >= deadline || superseded() })
                if decision == .newCrossing { sawFineWallCrossing = true }
                countProfiled("fine wall: \(decision)", 1)
                return decision
            }
        } else {
            fineWall = nil
        }
        do {
            if sameHeldTools, wrap == nil, let start,
               let waypoint = Self.driveHeldTools(dentModel, base: base, floor: floor, from: start,
                                                  to: obstacles, budget: driving, stop: superseded,
                                                  beforeSolve: true, settlePrevious: wasWaypoint) {
                result = waypoint
                reachedToolPose = false
            } else {
                // During a held translation, take the first Newton step and resample the tool.
                // ShellDent still validates both ends and CCD. A backed-out tool retains its
                // full drive time, and the first stationary refinement resumes the usual slice.
                let moving = request.draggingTool && sameHeldTools && wrap == nil && request.surfaceForce == nil &&
                    air == request.fromAir && start?.reached == true && start?.obstacles.count == obstacles.count &&
                    zip(obstacles, start?.obstacles ?? []).contains { tool, old in
                        tool.translation(from: old).map { $0 != .zero } == true
                    }
                result = try dentModel.solve(base: base, obstacles: obstacles, floor: floor, start: start,
                                             budget: moving ? 0 : budget, driving: driving,
                                             continuesSupport: continuesSupport, stop: superseded,
                                             fineWall: fineWall)
            }
        } catch {
            guard !superseded() else { return .failed(air: air, key: key) }
            if sameHeldTools, wrap == nil, let start,
               let waypoint = Self.driveHeldTools(dentModel, base: base, floor: floor, from: start,
                                                  to: obstacles, budget: driving, stop: superseded) {
                result = waypoint
                reachedToolPose = false
            } else if request.surfaceForce == nil, let shifts = unwrapShifts, obstacles.allSatisfy({ !$0.isHeld }) {
                let shifted = obstacles.indices.map { obstacles[$0].placed(.init(shift: shifts[$0])) }
                let resting = dentModel.resting(wall: base.drawn, obstacles: shifted)
                lock.withLock {
                    guard dentRequest?.id == request.id else { return }
                    lastDent = nil
                    lastResting = resting
                    lastWrap = nil
                }
                return .clear(air: air, key: key, dropped: false, shifts: shifts)
            } else if unwrapped, let around = wrap,
                      let continued = try? dentModel.solve(base: base, obstacles: obstacles, floor: floor, start: around,
                                                             budget: budget, driving: driving, stop: superseded) {
                result = continued
            } else {
                if let outcome = draped() { return outcome }
                // A free prop the wall does not hold up is left to the rigid step; the held props still press.
                let held = obstacles.filter(\.isHeld)
                // The solver returns nil for a clear wall. A failed held-tool step supplies no clear wall to show.
                if held.count == obstacles.count { return .failed(air: air, key: key) }
                guard held.count < obstacles.count, !held.isEmpty || request.surfaceForce != nil else {
                    lock.withLock { if dentRequest?.id == request.id { lastDent = nil } }
                    return .clear(air: air, key: key, dropped: held.count < asked)
                }
                obstacles = held
                do {
                    result = try dentModel.solve(base: base, obstacles: held, floor: floor, start: start, budget: budget,
                                                 driving: driving, stop: superseded)
                } catch {
                    return .failed(air: air, key: key)
                }
            }
        }
        guard !superseded() else { return .failed(air: air, key: key) }
        guard let result else {
            // Clear of an undented wall that keeps each prop on its side: a wall around a prop lets go of it here.
            let resting = dentModel.resting(wall: base.drawn, obstacles: obstacles)
            lock.withLock {
                guard dentRequest?.id == request.id else { return }
                lastDent = nil
                lastResting = resting
                lastWrap = nil
            }
            return .clear(air: air, key: key, dropped: obstacles.count < asked)
        }
        // A stationary local load with no admissible progress keeps the wall already on screen. A same-gas
        // failure stops the current refinement in SceneState until the force, inflation or placement changes.
        if sawFineWallCrossing, asked == 0, let force = request.surfaceForce, !result.converged,
           lock.withLock({
               guard let shownDent, shownDent.air == air, shownDent.surfaceForce == force,
                     !shownDent.draped, !shownDent.usesProjectedContact else { return false }
               return shownDent.result.wall == result.wall
           }) {
            return .failed(air: air, key: key)
        }
        let motions = obstacles.count == asked ? result.motions : [ShellDent.Motion?](repeating: nil, count: asked)
        // A time-sliced drive can leave a held tool short of its place. Use the existing drawing projection to keep the
        // candidate wall outside the tool at its requested pose, and let the scene verify the projected contact before
        // taking it. A free body's obstacle still follows its solved motion.
        let projected = !reachedToolPose || !result.reached
        let solved = !projected ? result.obstacles : zip(result.obstacles, obstacles).map { solved, asked in
            asked.isHeld ? asked : solved
        }
        let wraps = dentModel.enclosed(result.obstacles, by: result.wall).contains(true)
        lock.withLock {
            guard dentRequest?.id == request.id else { return }
            lastDent = result
            lastDentTools = solved.count == request.tools.count ? request.tools : []
            lastDentWasWaypoint = !reachedToolPose
            lastResting = nil
            lastWrap = wraps ? result : nil
        }
        let solveSeconds = Date().timeIntervalSince(began)
        guard let mesh = profiled("mesh", { dentedMesh(drawing, displacement: result.displacement, outside: solved, floor: result.floor) }) else {
            return .failed(air: air, key: key)
        }
        // A projected wall must use the projected nodes for contact as well as drawing.
        let contact = profiled("contact") {
            if projected { return contactTopology.surface(of: mesh) }
            return contactSurface(wall: base.drawn.indices.map { base.drawn[$0] + result.displacement[$0] }, mesh: mesh)
        }
        var dent = Dent(air: air, key: key, result: result, motions: motions, mesh: mesh, contact: contact,
                        seconds: Date().timeIntervalSince(began), solveSeconds: solveSeconds)
        dent.usesProjectedContact = projected
        dent.continuesToolPath = !reachedToolPose
        dent.surfaceForce = request.surfaceForce
        dent.forceResultant = resolvedForce?.resultant(in: mesh)
        return .dent(dent)
    }

    /// Continue a large placement edit from an admissible wall. Only geometry-identical translations are eligible.
    /// The supported 5 mm increments come from the deep, floor-supported Round press. Each uses the regular solver.
    private static func driveHeldTools(_ model: ShellDent, base: ShellDent.Base, floor: ShellDent.Floor?,
                                       from start: ShellDent.Dent, to tools: [ShellDent.Obstacle], budget: Double,
                                       stop: @escaping () -> Bool, beforeSolve: Bool = false,
                                       settlePrevious: Bool = false) -> ShellDent.Dent? {
        guard tools.count == start.obstacles.count else { return nil }
        let travel = zip(tools, start.obstacles).compactMap { $0.translation(from: $1) }
        guard travel.count == tools.count, let longest = travel.map({ simd_length($0) }).max() else { return nil }
        let step = 0.005
        let settling = settlePrevious && !start.converged
        if beforeSolve {
            guard longest > step || settling, tools.indices.contains(where: { i in
                travel[i] != .zero && start.wall.contains(where: tools[i].contains)
            }) else { return nil }
        }
        let deadline = Date().addingTimeInterval(budget)
        if settling, !stop(),
           let relaxed = try? model.solve(base: base, obstacles: start.obstacles, floor: floor, start: start,
                                          budget: budget, driving: budget, stop: stop),
           relaxed.converged || zip(relaxed.wall, start.wall).contains(where: { simd_distance($0, $1) > ShellDent.rest }) {
            return relaxed
        }
        if beforeSolve && longest <= step { return nil }
        var fraction = min(0.5, step / longest)
        while longest * fraction >= ShellDent.reach, !stop() {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return nil }
            let placed = tools.indices.map { tools[$0].placed(.init(shift: (fraction - 1) * travel[$0])) }
            if let result = try? model.solve(base: base, obstacles: placed, floor: floor, start: start,
                                             budget: remaining, driving: remaining, stop: stop) {
                return result
            }
            fraction *= 0.5
        }
        return nil
    }

    /// The wall `drawing` draws displaced by `displacement`, each prop in `outside` left outside it, and kept over
    /// `floor` (BB-D49), the floor its nodes were solved against.
    private func dentedMesh(_ drawing: DentDrawing, displacement: [SIMD3<Double>], outside: [ShellDent.Obstacle],
                            floor: ShellDent.Floor? = nil) -> PhotoMesh? {
        switch (model, drawing) {
        case (.shell(let shell), .shell(let taut)):
            let local = shell.mesh(taut, dent: displacement, outside: outside, floor: floor)
            return sceneMesh(local.scaled(by: 1, offset: sourceMouth))
        case (.round(let round), .round(let undented)):
            return sceneMesh(round.dentedMesh(undented, mouth: sourceMouth, dent: displacement, outside: outside, floor: floor))
        default:
            return nil
        }
    }

    /// The contact surface on the membrane's nodes at `wall` (membrane frame), with the drawn mesh's normals.
    private func contactSurface(wall: [SIMD3<Double>], mesh: PhotoMesh) -> ImportedRigidContact {
        let mouth = mouth
        let rows = wall.map { h in SIMD3<Float>(Float(h.x), Float(h.z), Float(-h.y)) * scale + mouth }
        return contactTopology.surface(nodes: rows, normals: mesh.normals.map { normals in contactTopology.vertices.map { normals[$0] } })
    }

    /// The wall draped on the props from `start` toward where `drawn` puts it (`ShellDent.wrap`, BX-50), shown as a dent
    /// the next solve starts from. Props are held where they are; a free one presses with its weight in the rigid step.
    /// Nil when the props hold no node off its drawn place.
    private func wrapped(_ request: DentRequest, drawn: [SIMD3<Double>], drawing: DentDrawing, from start: [SIMD3<Double>],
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
            guard dentRequest?.id == request.id else { return }
            lastDent = result
            lastDentTools = obstacles.count == request.tools.count ? request.tools : []
            lastDentWasWaypoint = false
            lastResting = nil
            lastWrap = wraps ? result : nil
        }
        let seconds = Date().timeIntervalSince(began)
        return .dent(Dent(air: request.air, key: request.key, result: result, motions: [ShellDent.Motion?](repeating: nil, count: obstacles.count),
                          mesh: mesh, contact: contact, seconds: seconds, solveSeconds: seconds, draped: true))
    }

    /// Slack (below P) the membrane has no equilibrium to dent: it is draped on the props from the wall last shown
    /// (`ShellDent.wrap`, BX-50), so a prop inside the balloon stays wrapped as the gas goes out, and the wall lets go of
    /// it as the gas comes back. Props are held where they are; a free one presses with its weight in the rigid step.
    private func slackOutcome(_ request: DentRequest, pose: Pose, start: ShellDent.Dent?, began: Date) -> DentOutcome {
        let (air, key, obstacles) = (request.air, request.key, request.obstacles)
        guard let dentModel, undentedMesh(air: air) != nil else {
            lock.withLock { if dentRequest?.id == request.id { lastDent = nil } }
            return .clear(air: air, key: key)
        }
        guard let (drawn, drawing) = slackDrawing(air: air, pose: pose) else { return .failed(air: air, key: key) }
        if let outcome = wrapped(request, drawn: drawn, drawing: drawing, from: start?.wall ?? drawn, obstacles: obstacles, began: began) {
            return outcome
        }
        let resting = dentModel.resting(wall: drawn, obstacles: obstacles)
        lock.withLock {
            guard dentRequest?.id == request.id else { return }
            lastDent = nil
            lastResting = resting
            lastWrap = nil
        }
        return .clear(air: air, key: key)
    }

    /// Where a slack balloon (below P) draws its membrane's nodes, and what its dented mesh is drawn from.
    private func slackDrawing(air: Double, pose: Pose) -> (drawn: [SIMD3<Double>], drawing: DentDrawing)? {
        guard let undented = undentedMeshes(air: air)?.source else { return nil }
        let drawn = contactTopology.vertices.map { sourceMembranePoint(SIMD3<Double>(undented.positions[$0])) }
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

    private struct RoundFit: Sendable {
        let fingerprint: String
        let model: RoundOpenInflation
    }

    /// The last accepted Round fit in this process. Every placed balloon still owns its live state.
    private static let recentRoundFit = Mutex<RoundFit?>(nil)
    private static var roundFitCacheEnabled: Bool {
        ProcessInfo.processInfo.environment["BBOX_SHELL_CACHE"] != "off"
    }

    struct PreparedLoad: Sendable {
        let balloon: OpenBalloon
        fileprivate let cache: ShellOpenCache.PendingWrite?

        func publishCache() {
            guard !Task.isCancelled else { return }
            cache?.publish()
            if OpenBalloon.roundFitCacheEnabled, case .round(let model) = balloon.model,
               let fingerprint = balloon.resource.sha256?.lowercased() {
                OpenBalloon.recentRoundFit.withLock { $0 = RoundFit(fingerprint: fingerprint, model: model) }
            }
        }
    }

    /// Reads the handoff (zip or folder) and derives the model away from the main actor. Round v11 takes a
    /// second or two; a Donut's or Treble's first derivation takes minutes and is then cached by its contents. `progress`
    /// hears, from the worker, what a long derivation is doing, in words for the person waiting; `lead` says why it
    /// runs (a first import, or a project opened where this Mac has no cached fit).
    static func prepare(from url: URL, expecting reference: SceneDocument.Resource? = nil,
                        expectedSHA256: String? = nil, lead: String = "导入",
                        progress: (@Sendable (String) -> Void)? = nil) async throws -> PreparedLoad {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if reference?.requiresSecurityScope == true && !scoped { throw SceneDocument.DocumentError.scopeUnavailable }
        let cancellation = OpenBalloonFitCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            progress?("核对充放气交接包")
            let package = try OpenBalloonPackage.load(from: url, expecting: reference?.sha256 ?? expectedSHA256)
            let resource = try reference?.recordingFingerprint(package.fingerprint) ?? .capture(url, sha256: package.fingerprint)
            let model: Model
            let cache: ShellOpenCache.PendingWrite?
            if package.format == .npz && package.family == .round {
                if roundFitCacheEnabled, let fitted = recentRoundFit.withLock({ entry in
                    entry?.fingerprint == package.fingerprint ? entry?.model : nil
                }) {
                    model = .round(fitted)
                } else {
                    let source = try RoundOpenSource.decode(package)
                    progress?("\(lead) Round v11 · 拟合材料")
                    model = .round(try RoundOpenInflation(source: source))
                }
                cache = nil
            } else {
                let prepared = try ShellOpenCache.prepareModel(for: package, cancellation: cancellation) { stage in
                    progress?("\(lead) \(package.family.name) · \(stage)")
                }
                model = .shell(prepared.model)
                cache = prepared.cache
            }
            try Task.checkCancellation()
            let balloon = try OpenBalloon(resource: resource, model: model)
            try Task.checkCancellation()
            return PreparedLoad(balloon: balloon, cache: cache)
        }
        let prepared = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
            cancellation.cancel()
        }
        try Task.checkCancellation()
        return prepared
    }

    static func load(from url: URL, progress: (@Sendable (String) -> Void)? = nil) async throws -> OpenBalloon {
        let prepared = try await prepare(from: url, progress: progress)
        try Task.checkCancellation()
        prepared.publishCache()
        return prepared.balloon
    }

    static func prepareRestore(_ reference: SceneDocument.Resource,
                               progress: (@Sendable (String) -> Void)?) async throws -> PreparedLoad {
        try await prepare(from: reference.resolve(), expecting: reference, lead: "重新拟合", progress: progress)
    }
}

/// Decode each handoff's storage convention once. Only indexed triangles,
/// pressure samples and material coordinates cross into the simulation.
extension OpenBalloon {
    struct MaterialInput {
        let shell: InflationShell
        let thickness, opening: Double
        let outerRest: Bool
        let vertices: [Int]
        let stride: Int
        let sampling: AssetSurface.Sampling
        let curve: [SIMD2<Double>]
        let keys: [(Pose, PhotoMesh)]
        let template: PhotoMesh
    }

    func materialInput() -> MaterialInput? {
        let shell: InflationShell, wall: Double, opening: Double
        let sampling: AssetSurface.Sampling, vertices: [Int], stride: Int
        let outerRest: Bool
        let samples: [Double]?
        switch model {
        case .round(let source):
            shell = source.dentShell()
            wall = RoundOpenInflation.wallThickness
            opening = RoundOpenInflation.mouthArea
            outerRest = false
            vertices = source.dentDrawnVertices
            stride = source.ringCount * source.columnCount + 1
            sampling = .rings(columns: source.columnCount, segments: source.dentSegments,
                              rings: source.membrane.nodeCount - 1, lip: source.lipRingCount,
                              along: RoundOpenInflation.ringSubdivision, around: RoundOpenInflation.dentColumnStride)
            samples = nil
        case .shell(let source):
            shell = source.shell
            let snapshot = source.snapshot
            wall = snapshot.display.restThickness
            opening = source.mouthArea
            outerRest = true
            let stencil = SubdivisionStencil(nodeCount: shell.rest.count, triangles: shell.triangles,
                                              boundary: shell.fixed, levels: snapshot.display.levels)
            sampling = .subdivision(stencil)
            vertices = Array(shell.rest.indices)
            stride = stencil.vertexCount
            samples = snapshot.sampleAir
        }
        let endpoints = Set(RoundOpenSource.Endpoint.allCases.map { air(at: $0) })
        let start = air(at: .puffed), end = air(at: .max) * 1.05
        let curveAir = samples ?? {
            // A continuous source has no stored pressure knots. Sample in
            // log-volume, the same variable used for interpolation in the world.
            let count = max(1, Int(ceil(log(end / start) / 0.025)))
            return (1...count).map { start * pow(end / start, Double($0) / Double(count)) }
        }()
        var curve = [SIMD2<Double>](), keys = [(Pose, PhotoMesh)]()
        var template: PhotoMesh?
        for value in endpoints.union(curveAir).sorted() {
            guard let pose = pose(air: value) else { return nil }
            curve.append([volumeScale * value, pose.pressure])
            if endpoints.contains(value) {
                guard let mesh = sourceMesh(pose) else { return nil }
                keys.append((pose, mesh))
                if value == start { template = mesh.scaled(by: scale, offset: mouth) }
            }
        }
        guard let template else { return nil }
        return MaterialInput(shell: shell, thickness: wall, opening: opening, outerRest: outerRest,
                             vertices: vertices, stride: stride, sampling: sampling,
                             curve: curve, keys: keys, template: template)
    }
}
