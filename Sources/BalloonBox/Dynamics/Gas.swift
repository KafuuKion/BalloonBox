import Foundation
import simd

/// Isothermal gas in a moving triangulated chamber. The inventory is a volume at one atmosphere.
/// The cap is a fan to the mean mouth position, so every cap tetrahedron has zero signed volume
/// about that origin. The moving origin's derivative is the cap's share of the pressure reaction.
final class DynamicsGas {
    private var gradient: [DynamicsPoint]
    private var direction: [DynamicsPoint]
    private var smoothed: [DynamicsPoint]
    private var beforeContact: [DynamicsPoint] = []
    private let stencil: [Double]
    private var areas: [Double]
    private let latex: [Double]
    private let innerOffset: Double
    private var multiplier = 0.0
    private var referenceVolume = 0.0
    private let standardPressure = 101325.0

    init(_ shell: DynamicsShell) {
        let n = shell.rest.count
        gradient = Array(repeating: .zero, count: n)
        direction = gradient
        smoothed = gradient
        areas = Array(repeating: 0, count: n)
        var material = areas, incidence = areas
        for t in shell.triangles {
            let a = Int(t.x), b = Int(t.y), c = Int(t.z)
            let x = shell.rest[a], y = shell.rest[b], z = shell.rest[c]
            let share = simd_length(simd_cross(y - x, z - x)) * shell.referenceThickness / 6
            incidence[a] += 3
            incidence[b] += 3
            incidence[c] += 3
            material[a] += share
            material[b] += share
            material[c] += share
        }
        stencil = incidence.map { $0 > 0 ? 1 / $0 : 0 }
        latex = material
        // Thin-shell volume measured at the midsurface includes half the incompressible latex.
        innerOffset = 0.5 * material.reduce(0, +)
    }

    private func origin(_ x: [DynamicsPoint], _ mouth: [Int32]) -> DynamicsPoint {
        guard !mouth.isEmpty else { return x[0] }
        var o = DynamicsPoint.zero
        for i in mouth { o += x[Int(i)] }
        return o / Double(mouth.count)
    }

    func setReference(_ shell: DynamicsShell) {
        let x = shell.reference, o = origin(x, shell.mouth)
        var sum = 0.0
        for t in shell.triangles {
            let a = x[Int(t.x)] - o, b = x[Int(t.y)] - o, c = x[Int(t.z)] - o
            sum += simd_dot(a, simd_cross(b, c))
        }
        referenceVolume = abs(sum) / 6 - innerOffset
    }

    private func geometry(_ shell: DynamicsShell, projecting: Bool) -> Double {
        let x = shell.positions, o = origin(x, shell.mouth)
        for i in areas.indices {
            areas[i] = 0
            if projecting { gradient[i] = .zero }
        }
        var total = 0.0
        for t in shell.triangles {
            let i = Int(t.x), j = Int(t.y), k = Int(t.z)
            let a = x[i] - o, b = x[j] - o, c = x[k] - o
            let normal = simd_cross(b - a, c - a)
            let share = simd_length(normal) / 6
            areas[i] += share
            areas[j] += share
            areas[k] += share
            total += simd_dot(a, normal)
            if projecting {
                gradient[i] += simd_cross(b, c)
                gradient[j] += simd_cross(c, a)
                gradient[k] += simd_cross(a, b)
            }
        }
        let sign = total < 0 ? -1.0 / 6 : 1.0 / 6
        var reaction = DynamicsPoint.zero
        for i in x.indices {
            if areas[i] > 0 && latex[i] > 0 { shell.thickness[i] = latex[i] / areas[i] }
            if projecting {
                gradient[i] *= sign
                reaction -= gradient[i]
            }
        }
        if projecting && !shell.mouth.isEmpty {
            reaction /= Double(shell.mouth.count)
            for v in shell.mouth { gradient[Int(v)] += reaction }
        }
        return abs(total) / 6 - innerOffset - shell.occupiedVolume
    }

    func measure(_ shell: DynamicsShell) {
        let volume = geometry(shell, projecting: false)
        shell.volume = max(0, volume)
        shell.pressure = volume > 0 ? standardPressure * shell.air / volume - shell.atmosphere : .infinity
    }

    /// Signed distance from the membrane's inner face to an enclosed solid.
    /// A negative gap is a trial overlap, still handled by the contact solver.
    private func clearance(_ p: DynamicsPoint, around body: DynamicsBody)
        -> (gap: Double, normal: DynamicsPoint)? {
        switch body.shape {
        case .sphere(let radius):
            let v = p - body.position
            let r = simd_length(v)
            guard r > 0 else { return nil }
            return (r - radius, v / r)
        case .box(let half):
            let local = body.rotation.inverse.act(p - body.position)
            let v = local - simd_clamp(local, -half, half)
            let r = simd_length(v)
            if r > 0 { return (r, body.rotation.act(v / r)) }
            let slack = half - simd_abs(local)
            let axis = slack.x < slack.y ? (slack.x < slack.z ? 0 : 2) : (slack.y < slack.z ? 1 : 2)
            var n = DynamicsPoint.zero
            n[axis] = local[axis] < 0 ? -1 : 1
            return (-slack[axis], body.rotation.act(n))
        case .mesh:
            // Non-convex mesh gaps use actual surface contact reactions.
            return nil
        }
    }

    func project(_ shell: DynamicsShell, dt: Double, iteration: Int, bodies: [DynamicsBody]) {
        if iteration == 0 { multiplier = 0 }
        let finishing = iteration >= max(1, shell.iterations - 1)
        defer {
            if iteration + 1 == shell.iterations - 1 { beforeContact = shell.positions }
            if finishing { beforeContact = [] }
        }
        var volume = geometry(shell, projecting: true)
        // Lump the gas inertia on the *current* surface. A tiny material patch
        // dilating under pressure entrains more gas as its area grows. Using
        // only dry mass here would let its acceleration grow with the area
        // ratio and concentrate the whole volume projection on a single fold.
        let area = areas.reduce(0, +)
        guard area > 0 else { return }
        let airDensity = 1.204  // kg/m³ at one atmosphere and 20 °C
        let gasPerArea = airDensity * shell.air / area
        for i in gradient.indices {
            let movingMass = shell.mass[i] + gasPerArea * areas[i]
            direction[i] = shell.inverseMass[i] > 0 ? gradient[i] / movingMass : .zero
        }
        // Pressure must recruit a continuous patch even at long, narrow polar
        // triangles. Interpolate the displacement field through face centroids;
        // keep the exact volume derivative for the scalar solve below.
        for i in smoothed.indices { smoothed[i] = .zero }
        for t in shell.triangles {
            let i = Int(t.x), j = Int(t.y), k = Int(t.z)
            let sum = direction[i] + direction[j] + direction[k]
            smoothed[i] += sum
            smoothed[j] += sum
            smoothed[k] += sum
        }
        for i in direction.indices where shell.inverseMass[i] > 0 {
            direction[i] = smoothed[i] * stencil[i]
        }
        if shell.occupiedVolume > 0 {
            // As the gas layer thins, pressure cannot displace the membrane
            // through a solid. Model the next contact reaction in the cavity
            // Jacobian. Redistribute suction to open pockets in proportion to
            // their local clearance instead of pulling the whole shell through
            // the object and letting collision correction push it back out.
            let solids = bodies.filter { $0.inside == shell.id }
            let occupied = shell.occupiedVolume / (shell.occupiedVolume + shell.air)
            let meanGap = (shell.air + innerOffset) / area
            var overlap = 0.0
            for i in direction.indices where shell.inverseMass[i] > 0 {
                var distance = Double.infinity
                var n = DynamicsPoint.zero
                for body in solids {
                    if let support = clearance(shell.positions[i], around: body), support.gap < distance {
                        distance = support.gap
                        n = support.normal
                    }
                }
                guard distance.isFinite else { continue }
                let gap = distance - 0.5 * shell.thickness[i]
                if gap < 0 { overlap -= gap * simd_dot(gradient[i], n) }
                let component = simd_dot(direction[i], n)
                if component > 0 && volume > shell.air {
                    let free = max(0, gap)
                    let blocked = occupied * meanGap / (meanGap + free)
                    direction[i] -= blocked * component * n
                }
            }
            volume += overlap
        }
        if !shell.attached && !shell.dragging && shell.anchors.isEmpty {
            // The gas has no independent rigid state. Keep its internal pressure
            // from translating or spinning a freely moving membrane.
            _ = DynamicsFit.removeRigid(&direction, current: shell.positions, weights: shell.mass)
        }
        let inventory = standardPressure * shell.air
        // Edge strains are measured about the inflated material metric, which already carries
        // the pressure of the free shape. Below P there is no tensile prestress.
        var opposing = shell.atmosphere
        if shell.air > shell.puffedAir && shell.referenceAt != nil && referenceVolume > 0 {
            opposing = max(opposing, inventory / referenceVolume)
        }
        // Solve the positive-volume root for the pressure impulse in the linearized
        // cavity: (lambda + dLambda + dt² Popp)(V + mobility dLambda) = dt² nRT.
        let h = dt * dt
        let b = multiplier + h * opposing
        let q = h * inventory
        if finishing && !beforeContact.isEmpty {
            // The preceding contact correction is a one-sided support normal.
            // Retain tangential motion and motion away from a separating support.
            let residual = q - b * volume
            for i in direction.indices {
                let reaction = shell.positions[i] - beforeContact[i]
                let component = simd_dot(direction[i], reaction)
                if residual * component < 0 {
                    direction[i] -= (component / simd_length_squared(reaction)) * reaction
                }
            }
        }
        var mobility = 0.0
        for i in gradient.indices { mobility += simd_dot(gradient[i], direction[i]) }
        guard mobility > 0 else { return }
        let sum = volume + mobility * b
        let difference = volume - mobility * b
        let root = sqrt(difference * difference + 4 * mobility * q)
        let delta = sum >= 0 ? 2 * (q - b * volume) / (root + sum) : (root - sum) / (2 * mobility)
        guard delta.isFinite else { return }
        multiplier += delta
        for i in gradient.indices where shell.inverseMass[i] > 0 {
            shell.positions[i] += delta * direction[i]
        }
    }
}
