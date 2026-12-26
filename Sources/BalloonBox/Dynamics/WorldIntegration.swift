import Foundation
import simd

private func increment(_ vector: DynamicsPoint) -> simd_quatd {
    let a = simd_length(vector)
    return a > 0 ? simd_quatd(angle: a, axis: vector / a) : simd_quatd(real: 1, imag: .zero)
}

private func rotationVector(_ q: simd_quatd) -> DynamicsPoint {
    let n = simd_length(q.imag)
    guard n > 0 else { return .zero }
    let angle = 2 * atan2(n, abs(q.real))
    return q.imag * ((q.real < 0 ? -angle : angle) / n)
}

/// Several constraints may correct the same pre-existing overlap repeatedly.
/// Only the part of that correction present in the final displacement is
/// geometric. Subtracting more would generate velocity from a stationary contact.
@inline(__always)
private func physicalMotion(_ displacement: DynamicsPoint, bias: DynamicsPoint) -> DynamicsPoint {
    let norm = simd_length_squared(bias)
    guard norm > 0 else { return displacement }
    let along = simd_dot(displacement, bias)
    if along <= 0 { return displacement }
    if along >= norm { return displacement - bias }
    return displacement - (along / norm) * bias
}

/// Gas inventory at one atmosphere, in cubic metres. The active pump
/// setting controls either direction, including when contact deforms the wall.
enum GasFlow {
    static func advance(_ air: Double, target: Double, rate: Double, dt: Double) -> Double {
        let delta = target - air
        let change = rate * dt
        guard change > 0 else { return air }
        return abs(delta) <= change ? target : air + (delta > 0 ? change : -change)
    }
}

extension DynamicsShell {
    func atNumericalRest(dt: Double) -> Bool {
        for i in positions.indices {
            let tolerance = 16 * Double.ulpOfOne * max(1, simd_length(positions[i]))
            if !(dt * simd_length(velocities[i]) <= tolerance) ||
                !(simd_distance(positions[i], previous[i]) <= tolerance) { return false }
        }
        return true
    }

    func updateFreedom(_ i: Int) {
        fixed[i] = ((attached || dragging) && anchorMask[i]) || anchors[i] != nil
        inverseMass[i] = fixed[i] || mass[i] == 0 ? 0 : 1 / mass[i]
        if fixed[i] { velocities[i] = .zero }
    }

    func refreshReference() {
        guard air != referenceAir else { return }
        if let sample = referenceAt?(air), sample.positions.count == positions.count {
            reference = sample.positions
            if referenceRotation.imag != .zero || referenceTranslation != .zero {
                for i in reference.indices {
                    reference[i] = referenceRotation.act(reference[i]) + referenceTranslation
                }
            }
            referencePressure = sample.pressure
        }
        referenceAir = air
    }

    private func carryReference(_ q: simd_quatd, _ t: DynamicsPoint) {
        referenceRotation = simd_normalize(q * referenceRotation)
        referenceTranslation = q.act(referenceTranslation) + t
        for i in reference.indices { reference[i] = q.act(reference[i]) + t }
    }

    func move(fraction: Double) {
        guard let goal = destination else { return }
        let newPosition = fraction == 1 ? goal.position : position + fraction * (goal.position - position)
        let newRotation = fraction == 1 ? goal.rotation : simd_slerp(rotation, goal.rotation, fraction)
        let q = simd_normalize(newRotation * rotation.inverse)
        let t = newPosition - q.act(position)
        for i in positions.indices {
            let x = q.act(positions[i]) + t
            bias[i] += x - positions[i]
            positions[i] = x
            velocities[i] = q.act(velocities[i])
        }
        carryReference(q, t)
        position = newPosition
        rotation = newRotation
        if fraction == 1 { destination = nil }
    }

    /// A free inflation pose ceases to describe a patch stretched over a
    /// solid. Measure local dilation by the trace of the edge metric, so a
    /// narrow but long triangle still carries its tensile load. Only the
    /// free-shape predictor loses weight. Elasticity and pressure stay live.
    func referenceShare(relativeTo unloaded: [DynamicsPoint]) -> [Double]? {
        guard occupiedVolume > 0 else { return nil }
        var share = [Double](repeating: 1, count: positions.count)
        for t in triangles {
            let i = Int(t.x), j = Int(t.y), k = Int(t.z)
            let a = positions[i], b = positions[j], c = positions[k]
            let x = unloaded[i], y = unloaded[j], z = unloaded[k]
            let metric = simd_distance_squared(a,b) + simd_distance_squared(b,c) + simd_distance_squared(c,a)
            let free = simd_distance_squared(x,y) + simd_distance_squared(y,z) + simd_distance_squared(z,x)
            guard metric > free else { continue }
            // Quadratic strain energy has zero slope at equilibrium.
            // Normalize by the unloaded metric to keep it scale independent.
            let excess = metric - free
            let ratio = (free * free) / (free * free + excess * excess)
            share[i] = min(share[i],ratio)
            share[j] = min(share[j],ratio)
            share[k] = min(share[k],ratio)
        }
        return share
    }

    /// Integrate displacements relative to the equilibrium surface as its gas
    /// inventory changes. The old deformations survive. Contact sees the full
    /// swept trajectory, while a blocked expansion does not get pumped twice.
    private func advanceGas(dt: Double) {
        let previousAir = air
        air = GasFlow.advance(air, target: target, rate: rate, dt: dt)
        guard air != previousAir else { return }
        let old = reference
        refreshReference()
        guard referenceAt != nil else { return }
        // The same gas-volume change moves a larger chamber a shorter
        // distance. Estimate its area ratio before solving the actual pressure.
        let gas = 0.5 * (previousAir + air)
        let scale = occupiedVolume > 0 ? pow(gas / (gas + occupiedVolume), 2.0 / 3.0) : 1
        let share = referenceShare(relativeTo: old)
        if attached || dragging {
            let turn = sameGeometry(as: old) ? nil :
                DynamicsFit.turnAboutRim(from: old, to: positions, weights: mass, rim: mouth)
            for i in positions.indices where inverseMass[i] > 0 {
                let d = (share?[i] ?? 1) * (reference[i] - old[i])
                let before = positions[i]
                if let turn {
                    positions[i] += scale * turn.act(d)
                } else if scale != 1 {
                    positions[i] += scale * d
                } else {
                    positions[i] = reference[i] + (before - old[i])
                }
                bias[i] += positions[i] - before
            }
        } else {
            // A freely flying balloon cannot translate or acquire angular
            // momentum from a change of its internal reference coordinates.
            var d = reference
            for i in d.indices { d[i] = scale * (share?[i] ?? 1) * (d[i] - old[i]) }
            guard DynamicsFit.removeRigid(&d, current: positions, weights: mass) else { return }
            for i in positions.indices where inverseMass[i] > 0 {
                positions[i] += d[i]
                bias[i] += d[i]
            }
        }
    }

    /// A save/reopen round trip goes through object coordinates. Allow just
    /// floating-point rotation/translation noise, keeping real dents intact.
    private func sameGeometry(as other: [DynamicsPoint]) -> Bool {
        if positions == other { return true }
        for i in positions.indices {
            let scale = max(1, simd_length_squared(positions[i]))
            let epsilon = 32 * Double.ulpOfOne
            guard simd_distance_squared(positions[i], other[i]) <= epsilon * epsilon * scale else { return false }
        }
        return true
    }

    var unloadedReference: Bool {
        attached && !dragging && referenceAt != nil && occupiedVolume == 0 && compression.isEmpty &&
            forces.isEmpty && anchors.isEmpty && acceleration == .zero
    }

    var followsReference: Bool { unloadedReference && sameGeometry(as: reference) }

    /// After a plate retreats the shell can still be turning about the lip.
    /// Compare in that moving frame without rotating, resetting or pinning
    /// the simulated nodes. The position error must fit inside the wall and
    /// every triangle must still present the same side of the material.
    func nearUnloadedSurface() -> Bool {
        guard unloadedReference, !mouth.isEmpty else { return false }
        if sameGeometry(as: reference) { return true }
        guard let turn = DynamicsFit.turnAboutRim(from: reference, to: positions, weights: mass,
                                                 rim: mouth) else { return false }
        var a = DynamicsPoint.zero, b = DynamicsPoint.zero
        for index in mouth {
            a += reference[Int(index)]
            b += positions[Int(index)]
        }
        let offset = (b - turn.act(a)) / Double(mouth.count)
        for i in positions.indices {
            let error = simd_distance_squared(positions[i], turn.act(reference[i]) + offset)
            let radius = (fixed[i] ? 1.0 : 0.5) * thickness[i]
            guard error <= radius * radius else { return false }
        }
        for face in triangles {
            let i = Int(face.x), j = Int(face.y), k = Int(face.z)
            let x = simd_cross(positions[j] - positions[i], positions[k] - positions[i])
            let r = simd_cross(reference[j] - reference[i], reference[k] - reference[i])
            guard simd_dot(x, turn.act(r)) > 0 else { return false }
        }
        return true
    }

    func restsWithinWall(dt: Double) -> Bool {
        guard unloadedReference && velocityDamping > 0 else { return false }
        // A decaying residual velocity travels v/damping before settling.
        // Sleep only after this and the observed motion stay below the same
        // small fraction of the local wall for an entire damping time.
        for i in positions.indices {
            let distance = thickness[i] * 0.05
            let speed = velocityDamping * distance
            if simd_length_squared(velocities[i]) > speed * speed ||
                simd_distance_squared(positions[i], previous[i]) > (speed * dt) * (speed * dt) {
                return false
            }
        }
        return nearUnloadedSurface()
    }

    func predict(dt: Double, fraction: Double) {
        let decay = exp(-velocityDamping * dt)
        for i in positions.indices {
            previous[i] = positions[i]
            bias[i] = .zero
        }
        move(fraction: fraction)
        advanceGas(dt: dt)
        // Distributed persistent point loads are assembled by the implicit material solve.
        if !attached && !dragging,
           let motion = DynamicsFit.rigidMotion(velocities, current: positions, weights: mass) {
            // Preserve the preview's free-flight model. Internal damping acts on
            // deformation only, so releasing a moving balloon does not kill its throw.
            let rho = 1.2
            let displaced = volume + occupiedVolume
            let radius = cbrt(3 * displaced / (4 * Double.pi))
            let area = Double.pi * radius * radius
            let gasMass = rho * (air + 0.5 * displaced)
            let totalMass = mass.reduce(0, +) + gasMass
            let drag = 0.5 * rho * 0.47 * area / totalMass
            let inertia = motion.meanInertia + 0.4 * gasMass * radius * radius
            let spinDrag = 0.5 * rho * pow(radius, 5) / inertia
            let linear = motion.mean + dt * acceleration
            let velocity = linear / (1 + drag * simd_length(linear) * dt)
            let rotationDecay = exp(-1.5 * dt) / (1 + spinDrag * simd_length(motion.spin) * dt)
            let spinChange = (rotationDecay - decay) * motion.spin
            let change = velocity - decay * motion.mean
            for i in positions.indices where inverseMass[i] > 0 {
                let turn = simd_cross(spinChange, positions[i] - motion.centre)
                positions[i] += dt * (decay * velocities[i] + change + turn)
            }
        } else {
            for i in positions.indices where inverseMass[i] > 0 {
                positions[i] += dt * (decay * velocities[i] + dt * acceleration)
            }
        }
        for (i, target) in anchors { positions[i] += fraction * (target - positions[i]) }
    }

    func recover(dt: Double) {
        for i in positions.indices {
            let movement = positions[i] - previous[i]
            velocities[i] = fixed[i] ? .zero : physicalMotion(movement, bias: bias[i]) / dt
        }
        if !attached && !dragging,
           let (q, t) = DynamicsFit.poseChange(from: previous, to: positions, weights: mass) {
            position = q.act(position) + t
            rotation = simd_normalize(q * rotation)
            carryReference(q, t)
        }
    }
}

extension DynamicsBody {
    func move(fraction: Double) {
        guard let goal = destination else { return }
        if fraction == 1 {
            position = goal.position
            rotation = goal.rotation
            destination = nil
        } else {
            position += fraction * (goal.position - position)
            rotation = simd_slerp(rotation, goal.rotation, fraction)
        }
        velocity = .zero
        angularVelocity = .zero
    }

    func predict(dt: Double, fraction: Double) {
        previousPosition = position
        previousRotation = rotation
        bias = .zero
        angularBias = .zero
        contactImpulse = .zero
        contactAngularImpulse = .zero
        if dragging {
            move(fraction: fraction)
        } else if !fixed {
            if let integrateVelocity {
                integrateVelocity(self, dt)
            } else {
                velocity += dt * (gravity + force / mass)
                angularVelocity += dt * (inverseInertia * torque)
            }
            position += dt * velocity
            rotation = simd_normalize(increment(dt * angularVelocity) * rotation)
        }
    }

    func recover(dt: Double) {
        guard inverseMass > 0 else {
            velocity = .zero
            angularVelocity = .zero
            return
        }
        let displacement = position - previousPosition
        let turn: DynamicsPoint
        let predicted = dt * angularVelocity
        if simd_length_squared(predicted) >= Double.pi * .pi {
            // Quaternion logarithms give the shortest arc. Recover the
            // contact correction relative to the predicted orientation so
            // that whole turns are not silently discarded.
            let goal = simd_normalize(increment(predicted) * previousRotation)
            turn = predicted + rotationVector(rotation * goal.inverse)
        } else {
            turn = rotationVector(rotation * previousRotation.inverse)
        }
        let motion = physicalMotion(displacement, bias: bias)
        let spin = physicalMotion(turn, bias: angularBias)
        // Account for the realized part of the contact correction in feedback,
        // without applying any second impulse to the actual body.
        if bias != .zero { contactImpulse += (mass / dt) * (motion - (displacement - bias)) }
        if angularBias != .zero {
            let offset = spin - (turn - angularBias)
            contactAngularImpulse += rotation.act(inertia * rotation.inverse.act(offset)) / dt
        }
        velocity = motion / dt
        angularVelocity = spin / dt
    }

    /// Position impulses at actual support points with Coulomb friction. The previous
    /// surface point is the same material point, so a sphere can roll without slip.
    func support(on floor: Double, dt: Double) {
        guard position.y - radius < floor else { return }
        let up = DynamicsPoint(0, 1, 0)
        func contact(_ local: DynamicsPoint) {
            let r = rotation.act(local)
            let depth = floor - position.y - r.y
            guard depth > 0 else { return }
            let inv = inverseInertia
            let arm = simd_cross(r, up)
            let normal = depth / (inverseMass + simd_dot(arm, inv * arm))
            let slip = position - previousPosition + r - previousRotation.act(local)
            let tangent = DynamicsPoint(slip.x, 0, slip.z)
            let length = simd_length(tangent)
            var correction = normal * up
            if length > 0 {
                let direction = tangent / length
                let lever = simd_cross(r, direction)
                let mobility = inverseMass + simd_dot(lever, inv * lever)
                correction -= direction * min(length / mobility, 0.45 * normal)
            }
            let angular = simd_cross(r, correction)
            position += inverseMass * correction
            rotation = simd_normalize(increment(inv * angular) * rotation)
            contactImpulse += correction / dt
            contactAngularImpulse += angular / dt
        }
        switch shape {
        case let .sphere(radius):
            contact(rotation.inverse.act(-radius * up))
        case let .box(half):
            // A level face supports the centre directly. Sequential corners alone
            // introduce a small artificial spin even when a flat box is at rest.
            let down = rotation.inverse.act(-up)
            if simd_reduce_max(simd_abs(down)) == 1 {
                contact(down * half)
            }
            for i in [0, 7, 5, 2, 3, 4, 6, 1] {
                contact(DynamicsPoint(i & 1 == 0 ? -half.x : half.x,
                                      i & 2 == 0 ? -half.y : half.y,
                                      i & 4 == 0 ? -half.z : half.z))
            }
        case let .mesh(vertices, _):
            for vertex in vertices { contact(vertex) }
        }
    }
}
