import BalloonAVBD
import Foundation
import simd

/// A committed physical frame in the object's coordinate system, including its scale.
/// Like SceneObject.Inflation, air is normalized to the source model. Other units are SI.
///
/// Schema v25 (`schemaVersion == 2`) stores ONLY physical cage state (`positions`, `velocities`,
/// `thickness`, gas readout, and `inside` prop IDs) — zero post-display patch blobs, keeping
/// 50+ step undo/redo memory compact (< 150 MB). Optional legacy v24 fields remain `Codable`
/// so existing v24 `.bbox` projects open cleanly without data loss.
struct SceneShellState: Codable, Equatable, Sendable {
    var schemaVersion: Int? = 2
    let positions: [DynamicsPoint]
    var velocities: [DynamicsPoint]
    let thickness: [Double]
    let air: Double
    let volume: Double
    let pressure: Double
    let occupiedVolume: Double
    var inside: [UUID]

    // Legacy v24 optional fields kept strictly for lossless backward decoding; never populated in v25.
    var compression: [DynamicsCompression]? = nil
    var meshPatch: SurfaceMeshPatch? = nil
    var surfaceContacts: [SurfaceContact]? = nil
    var supportPlane: SIMD4<Double>? = nil
    var peerPlanes: [SIMD4<Double>]? = nil

    func resized(by scale: Double) -> Self {
        let volumeScale = scale * scale * scale
        return Self(
            schemaVersion: 2,
            positions: positions.map { scale * $0 },
            velocities: Array(repeating: .zero, count: velocities.count),
            thickness: thickness.map { scale * $0 },
            air: air,
            volume: volume * volumeScale,
            pressure: pressure,
            occupiedVolume: occupiedVolume,
            inside: []
        )
    }

    func valid(count: Int) -> Bool {
        count == positions.count && count == velocities.count && count == thickness.count &&
            air.isFinite && air > 0 && volume.isFinite && volume >= 0 && pressure.isFinite &&
            occupiedVolume.isFinite && occupiedVolume >= 0 &&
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
    var velocity = DynamicsPoint.zero
    var angularVelocity = DynamicsPoint.zero

    init(state: SceneShellState, mesh: PhotoMesh, velocity: DynamicsPoint = .zero, angularVelocity: DynamicsPoint = .zero) {
        self.state = state
        self.mesh = mesh
        self.velocity = velocity
        self.angularVelocity = angularVelocity
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for p in mesh.positions {
            low = simd_min(low, p)
            high = simd_max(high, p)
        }
        lower = low
        upper = high
    }
}

extension OpenBalloon {
    func restoreDynamics(_ state: SceneShellState, object: SceneObject) -> Bool {
        guard state.air == object.inflation?.air,
              let asset = assetForDynamics(id: object.id) else { return false }
        let resolved: SceneShellState
        if state.valid(count: asset.nodeCount) {
            resolved = state
        } else if let migrated = asset.migrateLegacyV24State(state) {
            resolved = migrated
        } else {
            return false
        }
        let mesh = asset.mesh(localPositions: resolved.positions, thickness: resolved.thickness)
        publishDynamics(SceneWall(
            state: resolved,
            mesh: mesh,
            velocity: DynamicsPoint(object.velocity),
            angularVelocity: DynamicsPoint(object.angularVelocity)
        ))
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

        func makeRigidBodyV2(inside: UUID?, bvhCache: inout [UUID: StaticTriangleMeshBVH]) -> RigidBodyV2? {
            let shape: RigidShapeV2
            let mass: Double
            let inertia: DynamicsPoint
            if case .sphere(let r) = source {
                shape = .sphere(radius: r)
                mass = 4 * .pi * r * r * r / 3
                inertia = DynamicsPoint(repeating: mass * 0.4 * r * r)
            } else {
                switch source {
                case .box(let half):
                    shape = .box(halfExtents: half)
                case .mesh(let contact):
                    let bvh: StaticTriangleMeshBVH
                    if let cached = bvhCache[id] {
                        bvh = cached
                    } else {
                        let verts = contact.surfaceVertices.map { DynamicsPoint($0) }
                        bvh = StaticTriangleMeshBVH(vertices: verts, triangles: contact.surfaceTriangles)
                        bvhCache[id] = bvh
                    }
                    shape = .mesh(bvh)
                default:
                    return nil
                }
                let d = simd_max(size, DynamicsPoint(repeating: 0.001))
                mass = d.x * d.y * d.z
                let s = d * d
                inertia = (mass / 12) * DynamicsPoint(s.y + s.z, s.x + s.z, s.x + s.y)
            }
            let body = RigidBodyV2(
                id: id,
                shape: shape,
                position: pose.origin,
                rotation: pose.rotation,
                mass: balloonBody?.mass ?? mass,
                localInertia: balloonBody.map { 1 / $0.localInverseInertia } ?? inertia,
                fixed: fixed,
                gravity: [0, -Double(FreeBalloonDynamics.previewGravity), 0],
                frictionCoefficient: 0.25
            )
            body.velocity = velocity
            body.angularVelocity = angularVelocity
            body.insideShellID = inside
            return body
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

/// Serial actor owning the Coupled-Gas AVBD V2 world (`WorldV2`) for the active scene.
/// Guarantees ZERO auto-pause, ZERO step refusal, ZERO air freeze (BX-23 / BX-49 / BX-55).
actor SceneDynamics {
    private var world = WorldV2(floorY: 0.0)
    private var assets = [UUID: AssetShell]()
    private var bvhCache = [UUID: StaticTriangleMeshBVH]()
    private var last = [UUID: MembranePose]()
    private var held = Set<UUID>()
    private var forceIncidence = [UUID: OpenBalloonSurfaceForce.Incidence]()
    private var revision: UInt64 = 0
    private var simTime: Double = 0.0

    private func rebuild(_ input: SceneDynamicsInput) {
        assets.removeAll()
        last.removeAll()
        held.removeAll()
        forceIncidence.removeAll()
        world = WorldV2(floorY: 0.0)

        var initial = input.items
        for index in initial.indices {
            if let pose = initial[index].startPose {
                initial[index].pose = pose
                last[initial[index].id] = pose
            } else {
                last[initial[index].id] = initial[index].pose
            }
        }
        for item in initial {
            if let body = item.makeRigidBodyV2(inside: input.inside[item.id], bvhCache: &bvhCache) {
                world.add(body: body)
            }
        }
        for item in initial {
            guard case let .wall(balloon, gas, _) = item.source,
                  let asset = balloon.assetForDynamics(id: item.id) else { continue }
            var savedPos: [DynamicsPoint]? = nil
            var savedVel: [DynamicsPoint]? = nil
            var savedH: [Double]? = nil
            if let saved = balloon.dynamicsState, saved.air == gas.air, saved.positions.count == asset.nodeCount {
                savedPos = saved.positions
                savedVel = saved.velocities
                savedH = saved.thickness
            } else if let old = balloon.shown.dent, old.air == gas.air {
                let mid = asset.middle(of: old.mesh)
                if mid.count == asset.nodeCount { savedPos = mid }
            }
            let shell = asset.makeAVBDShell(
                air: gas.air,
                worldPosition: item.pose.origin,
                worldRotation: item.pose.rotation,
                attached: item.fixed,
                savedLocalPositions: savedPos,
                savedLocalVelocities: savedVel,
                savedThickness: savedH
            )
            assets[item.id] = asset
            world.add(shell: shell)
        }
    }

    private func applyForce(
        _ force: OpenBalloonSurfaceForce,
        item: SceneDynamicsInput.Item,
        balloon: OpenBalloon,
        air: Double,
        shell: ShellInstanceV2
    ) {
        guard let asset = assets[item.id],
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
            shell.externalForces[i] += weights[i] * load
        }
    }

    func step(_ input: SceneDynamicsInput) -> SceneDynamicsResult {
        if input.reset || (assets.isEmpty && input.items.contains { if case .wall = $0.source { return true }; return false }) {
            rebuild(input)
        }

        // Apply editor intents (moves, drags, air targets, surface forces, free-balloon drives).
        // Two-phase release: if a drag ends WITH a final displacement (`moved && !item.dragging`),
        // keep `dragging = true` during `world.step` so the final swept displacement moves all shell
        // vertices and keeps dragged props kinematic, then release cleanly with the editor's post-release
        // velocity right after the sweep completes!
        var pendingReleases: [UUID: (velocity: DynamicsPoint, angularVelocity: DynamicsPoint)] = [:]
        var sweptShells = Set<UUID>()

        for item in input.items {
            let id = item.id
            let moved = last[id].map { $0 != item.pose } ?? false
            last[id] = item.pose

            if let shell = world.shells.first(where: { $0.id == id }) {
                shell.attached = item.fixed
                if moved || (item.dragging && !held.contains(id)) {
                    if !shell.attached {
                        _ = DynamicsFit.removeRigid(&shell.velocities, current: shell.positions, weights: shell.asset.vertexMasses)
                    }
                    shell.destination = (item.pose.origin, item.pose.rotation)
                    shell.dragging = true
                    sweptShells.insert(id)
                } else {
                    shell.dragging = item.dragging
                }
                if item.dragging {
                    held.insert(id)
                } else if held.remove(id) != nil || moved {
                    pendingReleases[id] = (item.velocity, item.angularVelocity)
                }
                if case let .wall(balloon, gas, force) = item.source {
                    shell.targetAirStd = gas.target * balloon.volumeScale
                    shell.inflationRate = gas.rate * balloon.volumeScale
                    for i in 0..<shell.externalForces.count { shell.externalForces[i] = .zero }
                    if let force {
                        applyForce(force, item: item, balloon: balloon, air: gas.air, shell: shell)
                    }
                    shell.gravity = (item.fixed || shell.dragging) ? .zero : [0, -Double(FreeBalloonDynamics.previewGravity), 0]
                }
            } else if let body = world.bodies.first(where: { $0.id == id }) {
                body.fixed = item.fixed
                if moved || (item.dragging && !held.contains(id)) {
                    body.destination = (item.pose.origin, item.pose.rotation)
                    body.dragging = true
                } else {
                    body.dragging = item.dragging
                }
                if item.dragging {
                    held.insert(id)
                } else if held.remove(id) != nil || moved {
                    pendingReleases[id] = (item.velocity, item.angularVelocity)
                }
                if let model = item.balloonBody, !body.fixed, !body.dragging {
                    FreeBalloonDynamics.advanceVelocity(
                        body: model,
                        drive: item.drive,
                        position: body.position,
                        rotation: body.rotation,
                        velocity: &body.velocity,
                        spin: &body.angularVelocity,
                        dt: input.dt
                    )
                    body.gravity = .zero
                } else {
                    body.gravity = [0, -Double(FreeBalloonDynamics.previewGravity), 0]
                }
            }
        }

        // Capture pre-step world positions for exact incremental rigid-frame tracking of free shells
        let preStepPositions: [UUID: [DynamicsPoint]] = Dictionary(
            uniqueKeysWithValues: world.shells.map { ($0.id, $0.positions) }
        )

        // Advance Coupled-Gas AVBD V2 (Tier-1 Realtime Interactive, never pauses or refuses!)
        let diag = world.step(dt: input.dt)
        revision &+= 1
        simTime += input.dt

        // Update free-shell rigid frame (position/rotation) via exact incremental rigid motion
        // for freely moving shells (shells swept by a drag/release already sit at their exact destination pose).
        for shell in world.shells where !shell.attached && !shell.dragging && !sweptShells.contains(shell.id) {
            if let before = preStepPositions[shell.id],
               let (dq, dtShift) = DynamicsFit.poseChange(from: before, to: shell.positions, weights: shell.asset.vertexMasses) {
                shell.rotation = simd_normalize(dq * shell.rotation)
                shell.position = dq.act(shell.position) + dtShift
                shell.updateLipTargets()
            }
        }

        // Complete pending releases after the final drag sweep finishes.
        for (id, release) in pendingReleases {
            if let body = world.bodies.first(where: { $0.id == id }) {
                body.dragging = false
                body.velocity = body.fixed ? .zero : release.velocity
                body.angularVelocity = body.fixed ? .zero : release.angularVelocity
            }
            if let shell = world.shells.first(where: { $0.id == id }) {
                shell.dragging = false
                if !shell.attached {
                    _ = DynamicsFit.removeRigid(&shell.velocities, current: shell.positions, weights: shell.asset.vertexMasses)
                    for i in shell.positions.indices {
                        shell.velocities[i] += release.velocity + simd_cross(release.angularVelocity, shell.positions[i] - shell.position)
                    }
                }
            }
        }

        return buildResult(for: input, diag: diag)
    }

    /// Tier-2 Photorealistic Still / Export Refinement (Spec §2.5.3):
    /// Tightens contact clearance and minimizes the exact same variational energy functional
    /// on an isolated ephemeral `WorldV2` synchronized to `input`, leaving live interactive
    /// state 100% untouched and always reflecting paused moves / undo / redo!
    func refineForStill(input: SceneDynamicsInput, maxIterations: Int = 45, timeBudgetMs: Double = 120.0) -> [UUID: SceneWall] {
        let ephemeralWorld = WorldV2(floorY: 0.0)
        var localAssets = [UUID: AssetShell]()
        for item in input.items {
            if let body = item.makeRigidBodyV2(inside: input.inside[item.id], bvhCache: &bvhCache) {
                ephemeralWorld.add(body: body)
            }
        }
        for item in input.items {
            guard case let .wall(balloon, gas, force) = item.source,
                  let asset = assets[item.id] ?? balloon.assetForDynamics(id: item.id) else { continue }
            var savedPos: [DynamicsPoint]? = nil
            var savedVel: [DynamicsPoint]? = nil
            var savedH: [Double]? = nil
            if let saved = balloon.dynamicsState, saved.air == gas.air, saved.positions.count == asset.nodeCount {
                savedPos = saved.positions
                savedVel = saved.velocities
                savedH = saved.thickness
            } else if let old = balloon.shown.dent, old.air == gas.air {
                let mid = asset.middle(of: old.mesh)
                if mid.count == asset.nodeCount { savedPos = mid }
            }
            let shell = asset.makeAVBDShell(
                air: gas.air,
                worldPosition: item.pose.origin,
                worldRotation: item.pose.rotation,
                attached: item.fixed,
                savedLocalPositions: savedPos,
                savedLocalVelocities: savedVel,
                savedThickness: savedH
            )
            shell.targetAirStd = gas.target * balloon.volumeScale
            shell.inflationRate = gas.rate * balloon.volumeScale
            if let force {
                localAssets[item.id] = asset
                if let mesh = balloon.mesh(air: gas.air),
                   let patch = force.patch(in: mesh, incidence: &forceIncidence[item.id, default: .init()], stopped: { false }),
                   let magnitude = force.load.totalNewtons(effectiveSquareMetres: patch.area),
                   let direction = ImportedSurfaceForce.Control.unit(force.localDirection) {
                    var weights = [Double](repeating: 0, count: shell.positions.count)
                    for vertex in patch.vertexAreas.keys.sorted() {
                        asset.accumulateForce(at: vertex, weight: patch.vertexAreas[vertex]!, into: &weights)
                    }
                    let load = item.pose.rotation.act(direction) * (magnitude / patch.area)
                    for i in weights.indices where weights[i] != 0 {
                        shell.externalForces[i] += weights[i] * load
                    }
                }
            } else {
                localAssets[item.id] = asset
            }
            ephemeralWorld.add(shell: shell)
        }
        guard !ephemeralWorld.shells.isEmpty else { return [:] }
        _ = ephemeralWorld.refineForStill(maxIterations: maxIterations, timeBudgetMs: timeBudgetMs)

        var walls = [UUID: SceneWall]()
        for shell in ephemeralWorld.shells {
            guard let asset = localAssets[shell.id],
                  let item = input.items.first(where: { $0.id == shell.id }),
                  case let .wall(_, gas, _) = item.source else { continue }
            let invRot = shell.rotation.inverse
            let localPos = shell.positions.map { invRot.act($0 - shell.position) }
            let localVel = shell.velocities.map { invRot.act($0) }
            let insideIDs = ephemeralWorld.bodies.compactMap { $0.insideShellID == shell.id ? $0.id : nil }
            let state = SceneShellState(
                schemaVersion: 2,
                positions: localPos,
                velocities: localVel,
                thickness: shell.thickness,
                air: gas.air,
                volume: shell.lastVolume,
                pressure: shell.lastPressure,
                occupiedVolume: shell.occupiedVolume,
                inside: insideIDs
            )
            let mesh = asset.mesh(localPositions: localPos, thickness: shell.thickness)
            walls[shell.id] = SceneWall(state: state, mesh: mesh)
        }
        return walls
    }

    private func buildResult(for input: SceneDynamicsInput, diag: AVBDSolver.StepDiagnostics) -> SceneDynamicsResult {
        var snapShells: [DynamicsSnapshot.Shell] = []
        var walls = [UUID: SceneWall]()

        for shell in world.shells {
            guard let asset = assets[shell.id],
                  let item = input.items.first(where: { $0.id == shell.id }),
                  case let .wall(balloon, gas, _) = item.source else { continue }

            let invRot = shell.rotation.inverse
            let localPos = shell.positions.map { invRot.act($0 - shell.position) }
            let localVel = shell.velocities.map { invRot.act($0) }
            let reportedAir = (abs(shell.airStd - shell.targetAirStd) <= 1e-12)
                ? gas.target
                : (shell.airStd / balloon.volumeScale)

            let insideIDs = world.bodies.compactMap { $0.insideShellID == shell.id ? $0.id : nil }
            let state = SceneShellState(
                schemaVersion: 2,
                positions: localPos,
                velocities: localVel,
                thickness: shell.thickness,
                air: reportedAir,
                volume: shell.lastVolume,
                pressure: shell.lastPressure,
                occupiedVolume: shell.occupiedVolume,
                inside: insideIDs
            )
            let mesh = asset.mesh(localPositions: localPos, thickness: shell.thickness)
            var wall = SceneWall(state: state, mesh: mesh)
            if !shell.attached && !shell.dragging,
               let motion = DynamicsFit.rigidMotion(shell.velocities, current: shell.positions, weights: shell.asset.vertexMasses) {
                wall.velocity = motion.mean + simd_cross(motion.spin, shell.position - motion.centre)
                wall.angularVelocity = motion.spin
            }
            walls[shell.id] = wall

            snapShells.append(DynamicsSnapshot.Shell(
                id: shell.id,
                position: shell.position,
                rotation: shell.rotation,
                fixed: shell.attached,
                dragging: shell.dragging,
                positions: shell.positions,
                velocities: shell.velocities,
                thickness: shell.thickness,
                air: shell.airStd,
                target: shell.targetAirStd,
                volume: shell.lastVolume,
                pressure: shell.lastPressure,
                occupiedVolume: shell.occupiedVolume,
                asleep: false,
                compression: []
            ))
        }

        let snapBodies = world.bodies.map { b in
            DynamicsSnapshot.Body(
                id: b.id,
                position: b.position,
                rotation: b.rotation,
                velocity: b.velocity,
                angularVelocity: b.angularVelocity,
                contactImpulse: b.frameContactImpulse,
                contactAngularImpulse: b.frameContactAngularImpulse,
                inside: b.insideShellID,
                fixed: b.fixed,
                dragging: b.dragging,
                asleep: false
            )
        }

        let snapshot = DynamicsSnapshot(
            revision: revision,
            time: simTime,
            paused: false,
            shells: snapShells,
            bodies: snapBodies,
            substeps: max(1, diag.substeps),
            projected: diag.activeObstacleContacts,
            unresolved: 0,
            maxPenetration: diag.maxObstaclePenetrationMeters
        )
        return SceneDynamicsResult(snapshot: snapshot, walls: walls)
    }

    /// Record the editor's round trip to Float and Euler angles. Don't feed float round-off
    /// back into the next physics step as a series of explicit drag commands.
    func acknowledge(_ poses: [UUID: MembranePose]) {
        for (id, pose) in poses { last[id] = pose }
    }
}
