import Foundation
import simd

/// A committed physical frame in the object's coordinate system, including its scale.
/// Like SceneObject.Inflation, air is normalized to the source model. Other units are SI.
struct SceneShellState: Codable, Equatable, Sendable {
    let positions: [DynamicsPoint]
    var velocities: [DynamicsPoint]
    let thickness: [Double]
    let air: Double
    let volume: Double
    let pressure: Double
    let occupiedVolume: Double
    var inside: [UUID]
    /// Material-space strain is independent of scale and rigid placement. Its UUID
    /// identifies the original load, even after the board is removed and the shell rebounds.
    var compression: [DynamicsCompression]? = nil

    var meshPatch: SurfaceMeshPatch? = nil
    var surfaceContacts: [SurfaceContact]? = nil
    // The supporting plane in material coordinates at publication. A later
    // paused move or a restored checkpoint must retain the same footprint.
    var supportPlane: SIMD4<Double>? = nil
    // Peer support at commit time, local to this shell. A paused edit may
    // subsequently move or remove the peer before this frame is restored.
    var peerPlanes: [SIMD4<Double>]? = nil

    mutating func captureSurfaceContacts(_ world: DynamicsWorld, origin: DynamicsPoint, inverse: simd_quatd) -> [SurfaceMeshQuery] {
        let bodies = world.bodies
        var queries = [SurfaceMeshQuery]()
        guard !bodies.isEmpty, let first = positions.first else { return [] }
        var low = first, high = first
        for p in positions {
            low = simd_min(low, p)
            high = simd_max(high, p)
        }
        let bounds = ContactBounds(low: low, high: high)
        // Include room for the cubic lobes beyond the control cage.
        let padding = 0.25 * simd_reduce_max(high - low) + (thickness.max() ?? 0)
        // Where a material triangle is supported by the floor, bind the
        // display mesh to that plane before fitting the adjacent tool.
        var ground: SIMD4<Double>?
        if let floor = world.floor {
            let axis = inverse.act([0, 1, 0]), offset = origin.y - floor
            let bottom = positions.reduce(Double.infinity) { min($0, simd_dot(axis,$1) + offset) }
            if bottom >= 0 && bottom <= (thickness.max() ?? 0) * 0.5 {
                ground = SIMD4(axis,offset)
            }
        }
        var nearby = [SurfaceContact]()
        for body in bodies {
            let centre = inverse.act(body.position - origin)
            let contact: SurfaceContact
            switch body.shape {
            case .sphere(let radius):
                contact = SurfaceContact(centre: centre, half: DynamicsPoint(repeating: radius), rotation: nil)
            case .box(let half):
                contact = SurfaceContact(centre: centre, half: half, rotation: simd_normalize(inverse * body.rotation).vector)
            case .mesh:
                if let hierarchy = world.contactMesh(for: body), body.radius > 0 {
                    let query = SurfaceMeshQuery(body: body, hierarchy: hierarchy, origin: origin, inverse: inverse, ground: ground)
                    if bounds.touches(query.region, padding) { queries.append(query) }
                }
                continue
            }
            if contact.valid && bounds.touches(contact.primitive.bounds, padding) { nearby.append(contact) }
        }
        surfaceContacts = nearby.isEmpty ? nil : nearby
        return queries
    }

    func resized(by scale: Double) -> Self {
        let volumeScale = scale * scale * scale
        return Self(positions: positions.map { scale * $0 },
                    velocities: Array(repeating: .zero, count: velocities.count),
                    thickness: thickness.map { scale * $0 }, air: air, volume: volume * volumeScale,
                    pressure: pressure, occupiedVolume: occupiedVolume, inside: [], compression: compression,
                    meshPatch: meshPatch?.scaled(by: scale),
                    surfaceContacts: surfaceContacts?.map { $0.scaled(by: scale) },
                    supportPlane: supportPlane.map { SIMD4($0.x, $0.y, $0.z, $0.w * scale) },
                    peerPlanes: peerPlanes?.map { SIMD4($0.x, $0.y, $0.z, $0.w * scale) })
    }

    func localFrame(id: UUID, scale: Double, fixed: Bool) -> DynamicsSnapshot.Shell {
        .init(id: id, position: .zero, rotation: simd_quatd(real: 1, imag: .zero),
              fixed: fixed, dragging: false, positions: positions, velocities: velocities, thickness: thickness,
              air: air * scale, target: air * scale, volume: volume, pressure: pressure,
              occupiedVolume: occupiedVolume, asleep: false, compression: compression ?? [])
    }

    func valid(count: Int) -> Bool {
        count == positions.count && count == velocities.count && count == thickness.count &&
            air.isFinite && air > 0 && volume.isFinite && volume >= 0 && pressure.isFinite &&
            occupiedVolume.isFinite && occupiedVolume >= 0 &&
            (supportPlane.map { p in
                p.w.isFinite && abs(simd_length_squared(DynamicsPoint(p.x, p.y, p.z)) - 1) < 1e-8
            } ?? true) &&
            (peerPlanes ?? []).allSatisfy { p in
                p.w.isFinite && abs(simd_length_squared(DynamicsPoint(p.x, p.y, p.z)) - 1) < 1e-8
            } &&
            (meshPatch?.valid ?? true) &&
            (surfaceContacts ?? []).allSatisfy(\.valid) &&
            (compression ?? []).allSatisfy(\.valid) &&
            thickness.allSatisfy { $0.isFinite && $0 > 0 } &&
            positions.allSatisfy { simd_length_squared($0).isFinite } &&
            velocities.allSatisfy { simd_length_squared($0).isFinite }
    }
}

struct SceneWall: Sendable {
    var state: SceneShellState
    let mesh: PhotoMesh
    let lower: SIMD3<Float>
    let upper: SIMD3<Float>

    init(state: SceneShellState, mesh: PhotoMesh, velocity: DynamicsPoint = .zero, angularVelocity: DynamicsPoint = .zero) {
        self.state = state
        if let plane = state.supportPlane {
            // The interpolated wall and the rolled lip extend beyond the
            // physical nodes. Keep their outermost points on the same plane.
            let n = DynamicsPoint(plane.x, plane.y, plane.z)
            let positions = mesh.positions.map { p in
                let x = DynamicsPoint(p)
                let distance = simd_dot(n, x) + plane.w
                return distance < 0 ? SIMD3<Float>(x - distance * n) : p
            }
            self.mesh = PhotoMesh(positions: positions, indices: mesh.indices, normals: mesh.normals,
                                  texcoords: mesh.texcoords, vertexColors: mesh.vertexColors,
                                  reversesWinding: mesh.reversesWinding, wallThickness: mesh.wallThickness,
                                  tangents: mesh.tangents, latexFaces: mesh.latexFaces)
        } else {
            self.mesh = mesh
        }
        self.velocity = velocity
        self.angularVelocity = angularVelocity
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for p in self.mesh.positions {
            low = simd_min(low, p)
            high = simd_max(high, p)
        }
        lower = low
        upper = high
    }

    var velocity = DynamicsPoint.zero
    var angularVelocity = DynamicsPoint.zero
}

extension OpenBalloon {
    func restoreDynamics(_ state: SceneShellState, object: SceneObject) -> Bool {
        guard state.air == object.inflation?.air, let asset = assetForDynamics(id: object.id),
              state.valid(count: asset.nodeCount), state.meshPatch?.stride == nil || state.meshPatch?.stride == asset.surfaceCount else { return false }
        let mesh = asset.mesh(state.localFrame(id: object.id, scale: volumeScale, fixed: object.fixed),
                              contacts: state.surfaceContacts ?? [], peerPlanes: state.peerPlanes ?? [],
                              meshPatch: state.meshPatch)
        publishDynamics(SceneWall(state: state, mesh: mesh,
                                  velocity: DynamicsPoint(object.velocity), angularVelocity: DynamicsPoint(object.angularVelocity)))
        return true
    }
}

/// Main actor converts editor resources into value types. No RealityKit entities, views
/// or mutable scene arrays cross the boundary.
struct SceneDynamicsInput: Sendable {
    struct Item: Sendable {
        enum Source: Sendable {
            case wall(OpenBalloon, SceneObject.Inflation, OpenBalloonSurfaceForce?)
            case sphere(Double)
            case box(DynamicsPoint)
            case mesh(ImportedRigidContact)
        }
        let id: UUID
        let source: Source
        var pose: MembranePose
        var startPose: MembranePose?
        let velocity: DynamicsPoint
        let angularVelocity: DynamicsPoint
        let size: DynamicsPoint
        let fixed: Bool
        let dragging: Bool
        let balloonBody: FreeBalloonDynamics.Body?
        let drive: FreeBalloonDynamics.Drive?

        init?(_ object: SceneObject, held: UUID?, force: OpenBalloonSurfaceForce?,
              drive: FreeBalloonDynamics.Drive? = nil) {
            guard object.participatesInPhysics else { return nil }
            switch object.kind {
            case .roundOpen(let balloon):
                guard let gas = object.inflation else { return nil }
                source = .wall(balloon, gas, force)
            case .sphere: source = .sphere(Double(object.collisionRadius))
            case .box: source = .box(DynamicsPoint(object.size) / 2)
            case .imported(let model):
                if let shape = model.rigidContact, !shape.isEmpty {
                    source = .mesh(shape)
                } else if object.importedAsBalloon {
                    source = .sphere(Double(object.collisionRadius))
                } else { return nil }
            case .balloon: source = .sphere(Double(object.collisionRadius))
            case .vrm: return nil
            }
            id = object.id
            pose = MembranePose(object)
            velocity = DynamicsPoint(object.velocity)
            angularVelocity = DynamicsPoint(object.angularVelocity)
            size = DynamicsPoint(object.size)
            balloonBody = object.isBalloon && object.inflation == nil ? FreeBalloonDynamics.body(size: object.size) : nil
            self.drive = drive
            fixed = object.fixed
            dragging = held == object.id
        }

        func body(inside: UUID?) -> DynamicsBody? {
            let shape: DynamicsShape
            let mass: Double
            let inertia: DynamicsPoint
            if case .sphere(let r) = source {
                shape = .sphere(radius: r)
                mass = 4 * .pi * r * r * r / 3
                inertia = DynamicsPoint(repeating: mass * 0.4 * r * r)
            } else {
                switch source {
                case .box(let half): shape = .box(half: half)
                case .mesh(let mesh):
                    shape = .mesh(vertices: mesh.surfaceVertices.map { DynamicsPoint($0) }, triangles: mesh.surfaceTriangles)
                default: return nil
                }
                // Same mass, box inertia and editor pivot as the existing rigid-prop tool.
                let d = simd_max(size, DynamicsPoint(repeating: 0.001))
                mass = d.x * d.y * d.z
                let s = d * d
                inertia = (mass / 12) * DynamicsPoint(s.y + s.z, s.x + s.z, s.x + s.y)
            }
            return DynamicsBody(id: id, shape: shape, position: pose.origin, rotation: pose.rotation,
                                mass: balloonBody?.mass ?? mass,
                                inertia: balloonBody.map { 1 / $0.localInverseInertia } ?? inertia,
                                fixed: fixed, inside: inside,
                                velocity: velocity, angularVelocity: angularVelocity)
        }
    }

    let items: [Item]
    let dt: Double
    let reset: Bool
    /// Initial placement only. During a sweep the world owns which side a body is on.
    let inside: [UUID: UUID]
}

struct SceneDynamicsResult: Sendable {
    let snapshot: DynamicsSnapshot
    let walls: [UUID: SceneWall]
}

actor SceneDynamics {
    private var world = DynamicsWorld(floor: 0)
    private var assets = [UUID: AssetShell]()
    private var last = [UUID: MembranePose]()
    private var held = Set<UUID>()
    private var loaded = Set<UUID>()
    private var forceIncidence = [UUID: OpenBalloonSurfaceForce.Incidence]()

    private func rebuild(_ input: SceneDynamicsInput) {
        assets.removeAll()
        last.removeAll()
        held.removeAll()
        loaded.removeAll()
        forceIncidence.removeAll()
        world = DynamicsWorld(floor: 0)
        var initial = input.items
        for index in initial.indices {
            if let pose = initial[index].startPose {
                initial[index].pose = pose
                last[initial[index].id] = pose
            }
        }
        for item in initial {
            if let body = item.body(inside: input.inside[item.id]) { world.add(body: body) }
        }
        for item in initial {
            guard case let .wall(balloon, gas, _) = item.source, let asset = balloon.assetForDynamics(id: item.id) else { continue }
            let shell = asset.makeShell(air: gas.air)
            if let saved = balloon.dynamicsState, saved.air == gas.air, saved.positions.count == shell.positions.count {
                shell.positions = saved.positions
                shell.velocities = saved.velocities
                shell.thickness = saved.thickness
                shell.compression = saved.compression ?? []
            } else if let old = balloon.shown.dent, old.air == gas.air {
                // V23 and earlier saved drawn walls. Start from the middle of the two
                // displayed surfaces so a wrapped object isn't left outside on resume.
                let positions = asset.middle(of: old.mesh)
                if positions.count == shell.positions.count { shell.positions = positions }
            }
            shell.position = item.pose.origin
            shell.rotation = item.pose.rotation
            shell.referenceRotation = shell.rotation
            shell.referenceTranslation = shell.position
            shell.positions = shell.positions.map(item.pose.world)
            shell.previous = shell.positions
            shell.reference = shell.reference.map(item.pose.world)
            shell.velocities = shell.velocities.map { item.pose.rotation.act($0) }
            shell.referenceAir = nil
            assets[item.id] = asset
            world.add(shell: shell)
        }
    }

    private func applyForce(_ force: OpenBalloonSurfaceForce, item: SceneDynamicsInput.Item,
                            balloon: OpenBalloon, air: Double, into commands: inout [DynamicsCommand]) {
        guard let asset = assets[item.id], let shell = world.shells.first(where: { $0.id == item.id }),
              let mesh = balloon.mesh(air: air),
              let patch = force.patch(in: mesh, incidence: &forceIncidence[item.id, default: .init()], stopped: { false }),
              let magnitude = force.load.totalNewtons(effectiveSquareMetres: patch.area),
              let direction = ImportedSurfaceForce.Control.unit(force.localDirection) else { return }
        var weights = [Double](repeating: 0, count: shell.positions.count)
        for vertex in patch.vertexAreas.keys.sorted() {
            asset.accumulateForce(at: vertex, weight: patch.vertexAreas[vertex]!, into: &weights)
        }
        let load = item.pose.rotation.act(direction) * (magnitude / patch.area)
        for i in weights.indices where weights[i] != 0 {
            commands.append(.force(id: item.id, node: i, value: weights[i] * load))
        }
        loaded.insert(item.id)
    }

    func step(_ input: SceneDynamicsInput) -> SceneDynamicsResult {
        if input.reset { rebuild(input) }
        var commands = [DynamicsCommand]()
        for item in input.items {
            let id = item.id
            let moved = last[id].map { $0 != item.pose } ?? false
            last[id] = item.pose
            commands.append(.fix(id: id, fixed: item.fixed))
            if moved || (item.dragging && !held.contains(id)) {
                if let shell = world.shells.first(where: { $0.id == id }), !shell.attached {
                    // Editor placement stops inherited translation and spin without suppressing local deformation.
                    _ = DynamicsFit.removeRigid(&shell.velocities, current: shell.positions, weights: shell.mass)
                }
                commands.append(.move(id: id, position: item.pose.origin, rotation: item.pose.rotation))
            }
            if item.dragging {
                held.insert(id)
            } else if held.remove(id) != nil || moved {
                commands.append(.release(id: id, velocity: item.velocity, angularVelocity: item.angularVelocity))
            }
            if let model = item.balloonBody, let body = world.bodies.first(where: { $0.id == id }) {
                body.integrateVelocity = { [drive = item.drive] body, dt in
                    FreeBalloonDynamics.advanceVelocity(body: model, drive: drive,
                                                        position: body.position, rotation: body.rotation,
                                                        velocity: &body.velocity, spin: &body.angularVelocity, dt: dt)
                }
            }
            if case let .wall(balloon, gas, force) = item.source {
                commands.append(.inflate(id: id, target: gas.target * balloon.volumeScale, rate: gas.rate * balloon.volumeScale))
                if loaded.remove(id) != nil { commands.append(.clearForces(id: id)) }
                if let force { applyForce(force, item: item, balloon: balloon, air: gas.air, into: &commands) }
                world.shells.first(where: { $0.id == id })?.acceleration = item.fixed || item.dragging ? .zero : [0, -Double(FreeBalloonDynamics.previewGravity), 0]
            }
        }
        let snapshot = world.step(dt: input.dt, commands: commands)
        var walls = [UUID: SceneWall]()
        if snapshot.substeps == 0 { return SceneDynamicsResult(snapshot: snapshot, walls: walls) }
        // Use only separating planes certified by the physical contact pass.
        // No projection for interlocking shells, a curved contact without a
        // common support, or unresolved crossings of the material cage.
        var peerPlanes = [UUID: [SIMD4<Double>]]()
        func record(_ plane: SIMD4<Double>, for shell: DynamicsSnapshot.Shell) {
            let n = DynamicsPoint(plane.x, plane.y, plane.z)
            let normal = shell.rotation.inverse.act(n)
            let offset = plane.w + simd_dot(n, shell.position)
            peerPlanes[shell.id, default: []].append(SIMD4(normal, offset))
        }
        for (index, a) in snapshot.shells.enumerated() {
            for b in snapshot.shells.dropFirst(index + 1) {
                if let plane = DynamicsSelfContact.supportPlane(a, b) {
                    record(plane, for: a)
                    record(-plane, for: b)
                }
            }
        }
        for shell in snapshot.shells {
            guard let asset = assets[shell.id], let item = input.items.first(where: { $0.id == shell.id }),
                  case let .wall(balloon, gas, _) = item.source else { continue }
            let local = shell.rotation.inverse
            var state = SceneShellState(
                positions: shell.positions.map { local.act($0 - shell.position) },
                velocities: shell.velocities.map { local.act($0) },
                thickness: shell.thickness,
                air: shell.air == shell.target ? gas.target : shell.air / balloon.volumeScale,
                volume: shell.volume, pressure: shell.pressure, occupiedVolume: shell.occupiedVolume,
                inside: snapshot.bodies.compactMap { $0.inside == shell.id ? $0.id : nil },
                compression: shell.compression.isEmpty ? nil : shell.compression)
            if !shell.fixed && !shell.dragging, let floor = world.floor,
               shell.positions.indices.contains(where: { shell.positions[$0].y - 0.5 * shell.thickness[$0] <= floor + 1e-9 }) {
                state.supportPlane = SIMD4(local.act([0, 1, 0]), shell.position.y - floor)
            }
            state.peerPlanes = peerPlanes[shell.id]
            let queries = state.captureSurfaceContacts(world, origin: shell.position, inverse: local)
            if let plane = queries.first?.ground {
                state.peerPlanes = (state.peerPlanes ?? []) + [plane]
            }
            let mesh = asset.mesh(state.localFrame(id: shell.id, scale: balloon.volumeScale, fixed: shell.fixed),
                                  contacts: state.surfaceContacts ?? [], peerPlanes: state.peerPlanes ?? [],
                                  queries: queries, capture: { state.meshPatch = $0 })
            // The rim can be held well above the floor while another part
            // of the same wall touches down. Preserve intentional placements
            // below the floor, and bound only the drawing's overshoot.
            if state.supportPlane == nil, let floor = world.floor {
                let up = local.act([0, 1, 0]), h = shell.position.y - floor
                if mesh.positions.contains(where: { simd_dot(up, DynamicsPoint($0)) + h < 0 }),
                   shell.positions.allSatisfy({ $0.y >= floor }) {
                    state.supportPlane = SIMD4(up, h)
                }
            }
            var wall = SceneWall(state: state, mesh: mesh)
            if !shell.fixed && !shell.dragging, let body = world.shells.first(where: { $0.id == shell.id }),
               let motion = DynamicsFit.rigidMotion(shell.velocities, current: shell.positions, weights: body.mass) {
                wall.velocity = motion.mean + simd_cross(motion.spin, shell.position - motion.centre)
                wall.angularVelocity = motion.spin
            }
            walls[shell.id] = wall
        }
        return SceneDynamicsResult(snapshot: snapshot, walls: walls)
    }

    /// Record the editor's round trip to Float and Euler angles. Don't feed float round-off
    /// back into the next physics step as a series of explicit drag commands.
    func acknowledge(_ poses: [UUID: MembranePose]) {
        for (id, pose) in poses { last[id] = pose }
    }
}
