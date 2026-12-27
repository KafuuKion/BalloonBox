import Foundation
import simd

/// One serial owner. Commands change intent, substeps advance all interacting objects on
/// the same clock, and only the final state is published to the renderer.
final class DynamicsWorld {
    private(set) var shells: [DynamicsShell] = []
    private(set) var bodies: [DynamicsBody] = []
    private var materials: [UUID: DynamicsMaterial] = [:]
    private var mouths: [UUID: DynamicsMouth] = [:]
    private let contacts = DynamicsContacts()
    func contactMesh(for body: DynamicsBody) -> ContactMesh? {
        contacts.meshes[ObjectIdentifier(body)]
    }

    var floor: Double? {
        didSet { if floor != oldValue { wake() } }
    }
    let maxStep: Double
    private(set) var paused = false
    private(set) var time = 0.0
    private var revision: UInt64 = 0
    private var substeps = 0
    private var projected = 0
    private var unresolved = 0
    private var maxPenetration = 0.0
    private var releases: [UUID: (DynamicsPoint, DynamicsPoint)] = [:]

    init(shells: [DynamicsShell] = [], bodies: [DynamicsBody] = [], floor: Double? = nil,
         maxStep: Double = 1.0 / 120) {
        precondition(maxStep.isFinite && maxStep > 0)
        self.maxStep = maxStep
        self.floor = floor
        for body in bodies { add(body: body) }
        for shell in shells { add(shell: shell) }
    }

    func add(shell: DynamicsShell) {
        if let index = shells.firstIndex(where: { $0.id == shell.id }) {
            shells[index] = shell
            releases[shell.id] = nil
        } else {
            remove(shell.id)
            shells.append(shell)
        }
        wake()
        contacts.recheckPlacement()
        shell.refreshReference()
        let material = DynamicsMaterial(shell: shell)
        materials[shell.id] = material
        mouths[shell.id] = DynamicsMouth()
        shell.occupiedVolume = occupied(shell)
        material.measure(shell)
        revision &+= 1
    }

    func add(body: DynamicsBody) {
        remove(body.id)
        bodies.append(body)
        contacts.recheckPlacement()
        wake()
        updateOccupancy()
        revision &+= 1
    }

    private func wake() {
        for s in shells where s.asleep {
            s.asleep = false
            s.quiet = 0
        }
        for b in bodies { b.asleep = false }
    }

    // Only cache unloaded equilibrium. Contact reactions, gravity, flow and point
    // loads continue to be solved even when they happen to balance in a frame.
    private var unloaded: Bool {
        bodies.allSatisfy { $0.fixed && !$0.dragging && $0.destination == nil } &&
            shells.allSatisfy {
                $0.target == $0.air && $0.forces.isEmpty && $0.anchors.isEmpty && $0.compression.isEmpty &&
                $0.acceleration == .zero && !$0.dragging && $0.destination == nil
            }
    }

    private func remove(_ id: UUID) {
        releases[id] = nil
        mouths[id] = nil
        for mouth in mouths.values { mouth.remove(id) }
        if materials.removeValue(forKey: id) != nil {
            shells.removeAll { $0.id == id }
            for body in bodies where body.inside == id { body.inside = nil }
        }
        bodies.removeAll { $0.id == id }
    }

    private func occupied(_ shell: DynamicsShell) -> Double {
        mouths[shell.id]?.occupied(shell, bodies: bodies) ?? 0
    }

    private func updateOccupancy(measure: Bool = true) {
        for shell in shells {
            let volume = occupied(shell)
            if shell.occupiedVolume != volume {
                shell.occupiedVolume = volume
                if measure {
                    wake()
                    materials[shell.id]?.measure(shell)
                }
            }
        }
    }

    private func apply(_ cmd: DynamicsCommand) {
        switch cmd {
        case let .pause(value):
            if paused && !value { contacts.recheckPlacement() }
            paused = value
            if paused { commitEdits() }
        case let .remove(id):
            remove(id)
            wake()
        case let .inflate(id, target, rate):
            guard let s = shells.first(where: { $0.id == id }), target.isFinite, target >= 0, rate.isFinite else { return }
            s.target = target
            s.rate = abs(rate)
        case let .force(id, node, value):
            guard let s = shells.first(where: { $0.id == id }), s.positions.indices.contains(node),
                  simd_length_squared(value).isFinite else { return }
            s.forces[node] = value == .zero ? nil : value
        case let .clearForces(id):
            shells.first { $0.id == id }?.forces.removeAll(keepingCapacity: true)
        case let .pin(id, node, target):
            guard let s = shells.first(where: { $0.id == id }), s.positions.indices.contains(node) else { return }
            if let target, !simd_length_squared(target).isFinite { return }
            wake()
            s.anchors[node] = target
            s.updateFreedom(node)
            if paused, let target { s.positions[node] = target }
        case let .fix(id, fixed):
            if let b = bodies.first(where: { $0.id == id }) {
                if b.fixed != fixed {
                    if !fixed { contacts.recheckPlacement() }
                    wake()
                }
                b.fixed = fixed
                if fixed { b.velocity = .zero; b.angularVelocity = .zero }
            }
            if let s = shells.first(where: { $0.id == id }), s.attached != fixed {
                wake()
                s.attached = fixed
                for i in s.fixed.indices where s.anchorMask[i] { s.updateFreedom(i) }
            }
        case let .move(id, p, q):
            let n = simd_length_squared(q.vector)
            guard simd_length_squared(p).isFinite, n.isFinite, n > 0 else { return }
            wake()
            releases[id] = nil
            if let b = bodies.first(where: { $0.id == id }) {
                b.dragging = true
                b.destination = (p, simd_normalize(q))
                if paused { b.move(fraction: 1) }
            }
            if let s = shells.first(where: { $0.id == id }) {
                if !s.dragging {
                    s.dragging = true
                    if !s.attached {
                        _ = DynamicsFit.removeRigid(&s.velocities, current: s.positions, weights: s.mass)
                        for i in s.fixed.indices where s.anchorMask[i] { s.updateFreedom(i) }
                    }
                }
                s.destination = (p, simd_normalize(q))
                if paused { s.move(fraction: 1) }
            }
        case let .release(id, velocity, spin):
            guard simd_length_squared(velocity).isFinite, simd_length_squared(spin).isFinite else { return }
            wake()
            releases[id] = (velocity, spin)
            if paused { finishReleases() }
        }
    }

    private func commitEdits() {
        if bodies.contains(where: { $0.destination != nil }) ||
            shells.contains(where: { $0.destination != nil || !$0.anchors.isEmpty }) {
            contacts.recheckPlacement()
        }
        for b in bodies { b.move(fraction: 1) }
        for s in shells {
            s.move(fraction: 1)
            for (i, target) in s.anchors { s.positions[i] = target }
        }
        finishReleases()
    }

    private func finishReleases() {
        for (id, (velocity, spin)) in releases {
            if let b = bodies.first(where: { $0.id == id }) {
                b.dragging = false
                b.velocity = b.fixed ? .zero : velocity
                b.angularVelocity = b.fixed ? .zero : spin
            }
            if let s = shells.first(where: { $0.id == id }) {
                s.dragging = false
                if !s.attached {
                    for i in s.fixed.indices where s.anchorMask[i] { s.updateFreedom(i) }
                    _ = DynamicsFit.removeRigid(&s.velocities, current: s.positions, weights: s.mass)
                    for i in s.positions.indices where !s.fixed[i] {
                        s.velocities[i] += velocity + simd_cross(spin, s.positions[i] - s.position)
                    }
                }
            }
        }
        releases.removeAll(keepingCapacity: true)
    }

    private func disjointSweeps() -> Bool {
        guard shells.count > 1 else { return true }
        var bounds: [ContactBounds] = []
        for s in shells {
            var low = s.positions[0], high = low
            for i in s.positions.indices {
                let radius = 0.5 * s.thickness[i]
                low = simd_min(low, simd_min(s.previous[i], s.positions[i]) - radius)
                high = simd_max(high, simd_max(s.previous[i], s.positions[i]) + radius)
            }
            let box = ContactBounds(low: low, high: high)
            guard !bounds.contains(where: { $0.touches(box, 0) }) else { return false }
            bounds.append(box)
        }
        return true
    }

    private func relaxingSurfaces() -> Bool {
        !shells.isEmpty && !contacts.hasActivity &&
            shells.allSatisfy({ $0.nearUnloadedSurface() }) && disjointSweeps()
    }

    /// The unloaded asset paths already describe the two sides of a folded
    /// membrane. Re-solving their own thickness gap on every frame pushes the
    /// thin D pose away from equilibrium. Any loading or shell-shell encounter
    /// goes straight back to full material and self-contact projection.
    private func freeFlow(dt: Double) -> Bool {
        guard !shells.isEmpty, shells.allSatisfy({ $0.followsReference }) else { return false }
        for s in shells {
            materials[s.id]?.measure(s)
            guard abs(s.pressure - s.referencePressure) <= 1e-10 * s.atmosphere else { return false }
        }
        guard disjointSweeps() else { return false }
        if let floor {
            for b in bodies where b.inverseMass > 0 && b.position.y - b.radius < floor {
                for _ in 0..<3 { b.support(on: floor, dt: dt) }
            }
        }
        contacts.projectExternal(shells: shells, bodies: bodies, floor: floor, dt: dt)
        return !contacts.hasActivity
    }

    private func turnAngle(from a: simd_quatd, to b: simd_quatd) -> Double {
        let delta = b * a.inverse
        return 2 * atan2(simd_length(delta.imag), abs(delta.real))
    }

    @discardableResult
    func step(dt: Double, commands: [DynamicsCommand] = []) -> DynamicsSnapshot {
        revision &+= 1
        projected = 0
        unresolved = 0
        maxPenetration = 0
        substeps = 0
        for command in commands { apply(command) }
        updateOccupancy()
        for b in bodies { b.contactImpulse = .zero; b.contactAngularImpulse = .zero }
        guard !paused, dt > 0, dt.isFinite else {
            commitEdits()
            updateOccupancy()
            return snapshot()
        }
        if unloaded && shells.allSatisfy({ $0.asleep }) && bodies.allSatisfy({ $0.asleep }) {
            time += dt
            return snapshot()
        }
        wake()
        // A release accompanying the last pointer sample takes effect after its sweep.
        let pending = releases.filter { id, _ in
            bodies.contains { $0.id == id && $0.destination != nil } ||
                shells.contains { $0.id == id && $0.destination != nil }
        }
        for id in pending.keys { releases[id] = nil }
        finishReleases()
        releases = pending

        // Translating contacts sweep line segments. A rotated surface follows an arc,
        // so split turns until the chord error is small relative to the feature width.
        // Frame times often originate in Float. Avoid an extra pass for 60 Hz
        // represented as 0.0166666675359 while still integrating the entire dt.
        let scaled = dt / maxStep
        var count = scaled - scaled * Double(Float.ulpOfOne)
        for body in bodies {
            let angle: Double
            if let goal = body.destination {
                angle = turnAngle(from: body.rotation, to: goal.rotation)
            } else if body.inverseMass > 0 {
                // One complete revolution visits every orientation about this
                // axis. Repeated turns in a single integration interval add
                // no new orientations to its envelope. Keep the full spin
                // in predict/recover, including for fast saved projectiles.
                let sweep = dt * simd_length(body.angularVelocity)
                angle = min(sweep, 2 * .pi * ceil(scaled))
            } else { continue }
            var width = body.radius
            if case let .box(half) = body.shape { width = simd_reduce_min(half) }
            let ratio = body.radius > 0 ? width / body.radius : 1
            let angularStep = 2 * acos(1 - 0.02 * ratio)
            if angularStep > 0 { count = max(count, angle / angularStep) }
        }
        for shell in shells {
            if let goal = shell.destination {
                count = max(count, turnAngle(from: shell.rotation, to: goal.rotation) / 0.2)
            }
        }
        substeps = max(1, Int(ceil(count)))
        let h = dt / Double(substeps)
        let rounds = max(1, shells.map(\.iterations).max() ?? 3)
        var impulses = [(DynamicsPoint, DynamicsPoint)](repeating: (.zero, .zero), count: bodies.count)
        for left in (1...substeps).reversed() {
            let fraction = 1 / Double(left)
            for b in bodies { b.predict(dt: h, fraction: fraction) }
            for s in shells { s.predict(dt: h, fraction: fraction) }
            updateOccupancy(measure: false)
            contacts.begin(shells: shells, bodies: bodies, floor: floor, dt: h)
            let inBalance = freeFlow(dt: h)
            if !inBalance {
                // Keep integrating the actual material and gas through a residual
                // turn. Only the redundant thickness response on the known free
                // surface is omitted. Multiple shells keep their cross checks.
                var relaxing = relaxingSurfaces()
                for iteration in 0..<rounds {
                    for s in shells {
                        materials[s.id]?.project(s, dt: h, iteration: iteration, bodies: bodies) { body in
                            contacts.placementRemainder(shell: s.id, body: body, dt: h)
                        }
                    }
                    if relaxing {
                        relaxing = relaxingSurfaces()
                        if relaxing {
                            contacts.projectExternal(shells: shells, bodies: bodies, floor: floor, dt: h)
                            relaxing = !contacts.hasActivity
                        }
                    }
                    if !relaxing {
                        contacts.project(shells: shells, bodies: bodies, floor: floor, dt: h, iteration: iteration)
                    }
                    if let floor {
                        for b in bodies where b.inverseMass > 0 { b.support(on: floor, dt: h) }
                    }
                }
                // Only the final substep publishes its residuals. All
                // substeps still project every contact and count its motion.
                contacts.finish(shells: shells, bodies: bodies, floor: floor, dt: h, report: left == 1)
            }
            updateOccupancy(measure: inBalance)
            projected += contacts.projected
            unresolved = contacts.unresolved
            maxPenetration = contacts.maxPenetration
            for (i, b) in bodies.enumerated() {
                b.recover(dt: h)
                impulses[i].0 += b.contactImpulse
                impulses[i].1 += b.contactAngularImpulse
            }
            for s in shells {
                if !inBalance, let material = materials[s.id] {
                    material.measure(s)
                    if let floor {
                        // Contact changes the area of the incident faces. Their new
                        // thickness can put the outside of the wall below its support.
                        // Feed the correction into this step's velocity as well.
                        var previous = Double.infinity
                        while true {
                            var correction = 0.0
                            for i in s.positions.indices where s.inverseMass[i] > 0 {
                                let dy = floor + 0.5 * s.thickness[i] - s.positions[i].y
                                if dy > 0 {
                                    s.positions[i].y += dy
                                    correction = max(correction, dy)
                                }
                            }
                            if correction == 0 { break }
                            material.measure(s)
                            if correction <= 1e-9 { break }
                            if correction >= previous {
                                // At a tight crease the local lift can compress the
                                // same face further. A freely falling, isolated shell
                                // can take up the remaining support as a rigid shift,
                                // preserving its face areas and gas volume exactly.
                                if !s.attached && !s.dragging && s.anchors.isEmpty &&
                                    shells.count == 1 && bodies.isEmpty {
                                    var lift = 0.0
                                    for i in s.positions.indices {
                                        lift = max(lift, floor + 0.5 * s.thickness[i] - s.positions[i].y)
                                    }
                                    if lift > 0 {
                                        for i in s.positions.indices {
                                            s.positions[i].y += lift
                                            s.bias[i].y += lift
                                        }
                                    }
                                }
                                break
                            }
                            previous = correction
                        }
                    }
                }
                s.recover(dt: h)
            }
        }
        for (i, b) in bodies.enumerated() {
            b.contactImpulse = impulses[i].0
            b.contactAngularImpulse = impulses[i].1
        }
        finishReleases()
        let canRest = projected == 0 && unresolved == 0 && unloaded
        var settled = canRest
        for shell in shells {
            if !canRest {
                shell.quiet = 0
            } else if !shell.atNumericalRest(dt: h) {
                shell.quiet = shell.restsWithinWall(dt: h) ? shell.quiet + dt : 0
                if shell.quiet * shell.velocityDamping < 1 { settled = false }
            }
        }
        if settled {
            for s in shells {
                s.asleep = true
                // Discard only the sub-resolution tail on entry to sleep. A
                // later flow command or file reopen must not replay that tail.
                for i in s.velocities.indices { s.velocities[i] = .zero }
            }
            for b in bodies { b.asleep = true }
        }
        time += dt
        return snapshot()
    }

    func snapshot() -> DynamicsSnapshot {
        DynamicsSnapshot(revision: revision, time: time, paused: paused, shells: shells.map {
            .init(id: $0.id, position: $0.position, rotation: $0.rotation, fixed: $0.attached,
                  dragging: $0.dragging, positions: $0.positions, velocities: $0.velocities,
                  thickness: $0.thickness, air: $0.air, target: $0.target, volume: $0.volume,
                  pressure: $0.pressure, occupiedVolume: $0.occupiedVolume, asleep: $0.asleep,
                  compression: $0.compression)
        }, bodies: bodies.map {
            .init(id: $0.id, position: $0.position, rotation: $0.rotation, velocity: $0.velocity,
                  angularVelocity: $0.angularVelocity, contactImpulse: $0.contactImpulse,
                  contactAngularImpulse: $0.contactAngularImpulse, inside: $0.inside, fixed: $0.fixed,
                  dragging: $0.dragging, asleep: $0.asleep)
        }, substeps: substeps, projected: projected, unresolved: unresolved, maxPenetration: maxPenetration)
    }
}

actor DynamicsWorker {
    private let world: DynamicsWorld
    init(world: sending DynamicsWorld) { self.world = world }
    func snapshot() -> DynamicsSnapshot { world.snapshot() }
    func step(dt: Double, commands: [DynamicsCommand] = []) -> DynamicsSnapshot {
        world.step(dt: dt, commands: commands)
    }
}
