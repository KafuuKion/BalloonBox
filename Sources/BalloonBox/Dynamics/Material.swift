import Foundation
import simd

/// Project about the equilibrium metric of the gas-filled shell. Shape memory is
/// co-rotational: the rest axis is never a world-space constraint on a bent neck.
final class DynamicsMaterial {
    typealias V = DynamicsPoint
    private struct Edge {
        let i, j: Int
        let rest, stiffness, mobility: Double
        var equilibrium: Double
    }
    private let gas: DynamicsGas
    private var edges: [Edge]
    private let restAreas: [Double]
    private let faceWeights: [Double]
    private let weights: [Double]
    private let frequencySquared: Double
    private var increment: [V]
    private var cachedAir: Double?
    private var compressed: [V]?
    private var supportShare = 0.0
    private var load: [Int: V] = [:]
    private var loadStep = 0.0
    private var loadPins: [Bool] = []
    private var response: [V] = []

    init(shell s: DynamicsShell) {
        gas = DynamicsGas(s)
        increment = Array(repeating: .zero, count: s.mass.count)
        var weight = s.mass
        let mass = weight.reduce(0, +)
        let pins = s.mass.indices.filter { s.anchorMask[$0] }
        // The constrained rim bears the reaction to bulk expansion. Include its
        // support in the pose fit without anchoring any part of the throat.
        for i in pins { weight[i] += 4 * mass / Double(pins.count) }
        weights = weight
        var table = [SIMD2<Int>: Int]()
        var nodes = [SIMD2<Int>]()
        var stiffness = [Double]()
        var degree = [Int](repeating: 0, count: s.mass.count)
        var integral = 0.0, area = 0.0
        var areas = [Double]()
        for (f, t) in s.triangles.enumerated() {
            let a = s.rest[Int(t.x)], b = s.rest[Int(t.y)], c = s.rest[Int(t.z)]
            let face = simd_length(simd_cross(b - a, c - a)) * 0.5
            areas.append(face)
            area += face
            integral += face * s.stiffness[f]
            for k in 0..<3 {
                let i = Int(t[k]), j = Int(t[(k + 1) % 3])
                let key = SIMD2(min(i,j), max(i,j))
                let squared = simd_distance_squared(s.rest[i], s.rest[j])
                guard squared > 0 else { continue }
                let value = s.stiffness[f] * face / (3 * squared)
                if let index = table[key] {
                    stiffness[index] += value
                } else {
                    table[key] = nodes.count
                    nodes.append(key)
                    stiffness.append(value)
                    degree[i] += 1
                    degree[j] += 1
                }
            }
        }
        restAreas = areas
        faceWeights = s.triangles.map { t in
            1.0 / Double(max(1, degree[Int(t.x)], degree[Int(t.y)], degree[Int(t.z)]))
        }
        frequencySquared = mass > 0 && area > 0 ? integral * (4 * .pi / area) / mass : 0
        edges = nodes.indices.map { k in
            let i = nodes[k].x, j = nodes[k].y
            let rest = simd_distance(s.rest[i], s.rest[j])
            return Edge(i: i, j: j, rest: rest, stiffness: stiffness[k],
                        mobility: 1 / Double(max(degree[i], degree[j])), equilibrium: rest)
        }
    }

    func measure(_ shell: DynamicsShell) { gas.measure(shell) }

    func project(_ s: DynamicsShell, dt: Double, iteration: Int, bodies: [DynamicsBody],
                 placementRemainder: (UUID) -> Double) {
        if iteration == 0 {
            let changed = cachedAir == nil || cachedAir != s.referenceAir
            if changed { gas.setReference(s) }
            let wasCompressed = compressed != nil
            compressed = BroadCompression.target(s, bodies: bodies, dt: dt,
                                                 stiffnessPerMass: 0.024 * frequencySquared,
                                                 placementRemainder: placementRemainder)
            if compressed != nil && (changed || !wasCompressed) {
                supportShare = Self.offsetMomentFraction(s)
            }
            if changed || wasCompressed || compressed != nil {
                let goal = compressed ?? s.reference
                for k in edges.indices {
                    let edge = edges[k]
                    edges[k].equilibrium = simd_distance(goal[edge.i], goal[edge.j])
                }
                cachedAir = s.referenceAir
            }
            if !s.forces.isEmpty { applyForces(s, dt: dt) }
        }
        // The final sweep corrects the post-contact cavity without reintroducing
        // elastic penetration that the contact solve has just removed.
        let sweeps = max(1, s.iterations - 1)
        if iteration >= sweeps {
            gas.project(s, dt: dt, iteration: iteration, bodies: bodies)
            return
        }
        let air = s.puffedAir > 0 ? min(1, s.air / s.puffedAir) : 1
        let taut = air * (2 - air)
        // The free balloon's pose does not describe the portion draped over
        // enclosed solids. Retain tensile edge response there, but let the
        // proportion of available gas control bulk shape memory and shear.
        let gasShare = s.air / (s.air + s.occupiedVolume)
        let h = dt * dt
        // Divide the implicit bulk correction between the material/contact sweeps.
        let scale = frequencySquared * h * (0.002 + 0.022 * taut) * gasShare * gasShare
        let fraction = 1 - pow(1 + scale, -1 / Double(sweeps))
        if var d = DynamicsFit.direction(current: s.positions, reference: compressed ?? s.reference, weights: (s.attached || s.dragging) ? weights : s.mass) {
            // A broad contact already has a pose about the rim. For an
            // eccentric shell, fitting that target as a free body again
            // pulls an overhanging patch back through the edge of the tool.
            if let support = compressed, s.attached || s.dragging, supportShare > 0 {
                for i in d.indices {
                    d[i] += supportShare * (support[i] - s.positions[i] - d[i])
                }
            }
            let supported = s.fixed.contains(true)
            projectEdges(s, direction: d, h: h, fraction: fraction, taut: taut,
                         coupled: supported && (s.occupiedVolume > 0 || bodies.contains { $0.inverseMass > 0 }))
        }
        gas.project(s, dt: dt, iteration: iteration, bodies: bodies)
    }

    /// Parallel-axis contribution to the polar moment about the mouth.
    /// Use the unloaded geometry at this gas amount. A ratio measured on the
    /// dented mesh would amplify a small tilt even under a centred load.
    private static func offsetMomentFraction(_ shell: DynamicsShell) -> Double {
        let rim = shell.mouth, x = shell.reference
        guard !rim.isEmpty else { return 0 }
        let centre = rim.reduce(V.zero) { $0 + x[Int($1)] } / Double(rim.count)
        var normal = V.zero
        for i in rim.indices {
            let a = x[Int(rim[i])] - centre
            let b = x[Int(rim[(i + 1) % rim.count])] - centre
            normal += simd_cross(a, b)
        }
        guard simd_length_squared(normal) > 0 else { return 0 }
        let axis = simd_normalize(normal)
        var first = V.zero, second = 0.0, mass = 0.0
        for i in x.indices {
            let r = simd_cross(x[i] - centre, axis)
            let m = shell.mass[i]
            first += m * r
            second += m * simd_length_squared(r)
            mass += m
        }
        return second > 0 ? simd_length_squared(first) / (mass * second) : 0
    }

    // The reference shape supplies less shear as a solid fills the chamber.
    // Replace that share of the lost in-plane response on compressed faces.
    // For J = area / restArea the incompressible wall thickens by 1/J.
    // Its equibiaxial energy is K A0 (2J + J^-2 - 3)/2. Linearizing its
    // force implicitly gives -E'/E'' = A (1-J^3)/3. This vanishes at
    // collapse as well as at rest, avoiding a singular repulsion. Area
    // gradients lie in the triangle plane, so hinges remain free to fold.
    private func projectCompression(_ s: DynamicsShell, h: Double) {
        let share = s.occupiedVolume / (s.air + s.occupiedVolume)
        let x = s.positions, inv = s.inverseMass
        for (f, t) in s.triangles.enumerated() {
            let i = Int(t.x), j = Int(t.y), k = Int(t.z)
            let u = x[j] - x[i], v = x[k] - x[i]
            let cross = simd_cross(u, v)
            let a0 = restAreas[f], squared = simd_length_squared(cross)
            guard squared > 0, squared < 4 * a0 * a0 else { continue }
            let a = 0.5 * sqrt(squared)
            let n = cross / (2 * a)
            let gj = 0.5 * simd_cross(v, n), gk = 0.5 * simd_cross(n, u)
            let gi = -(gj + gk)
            let w = inv[i] * simd_length_squared(gi) + inv[j] * simd_length_squared(gj)
                  + inv[k] * simd_length_squared(gk)
            guard w > 0 else { continue }
            let ratio = a / a0, cube = ratio * ratio * ratio
            let kh = h * s.stiffness[f]
            guard kh > 0 else { continue }
            let amount = share * faceWeights[f] * a * (1 - cube) / (3 * w + a * cube / kh)
            increment[i] += (amount * inv[i]) * gi
            increment[j] += (amount * inv[j]) * gj
            increment[k] += (amount * inv[k]) * gk
        }
    }

    private func projectEdges(_ s: DynamicsShell, direction d: [V], h: Double,
                              fraction: Double, taut: Double, coupled: Bool) {
        let inv = s.inverseMass
        let share = s.referenceShare(relativeTo: compressed ?? s.reference)
        for i in increment.indices {
            increment[i] = inv[i] > 0 ? (fraction * (share?[i] ?? 1)) * d[i] : .zero
        }
        if s.occupiedVolume > 0 { projectCompression(s, h: h) }
        if coupled {
            if s.supportMobility.isEmpty {
                s.supportMobility = Array(repeating: 0, count: inv.count)
            } else {
                for i in inv.indices {
                    s.supportMobility[i] = 0
                }
            }
        }
        // Smooth relative displacements, not positions. This leaves the reference
        // curvature and any rigid motion intact, including near a small eyelet.
        let shear = (0.14 + 0.34 * taut) * s.air / (s.air + s.occupiedVolume)
        for edge in edges {
            let i = edge.i, j = edge.j
            let w = inv[i] + inv[j]
            guard w > 0 else { continue }
            let r = s.positions[j] - s.positions[i]
            let length = simd_length(r)
            let target = s.air < s.puffedAir ? max(edge.rest, edge.equilibrium) : edge.equilibrium
            var change = shear * (d[i] - d[j])
            if length > target {
                // Isotropic equivalent of Gent I1-3 with an incompressible wall.
                // Continue the derivative of -log(q) linearly through q=0 (BX-54).
                let lambda = length / edge.rest
                let l2 = lambda * lambda
                let q = 1 - (2 * l2 + 1 / (l2 * l2) - 3) / s.limit
                let tail = 0.004
                let hardening = q >= tail ? 1 / q : (2 - q / tail) / tail
                let gain = edge.stiffness * h * w * hardening
                let compliance = gain / (1 + gain)
                if coupled {
                    // A transverse displacement sees stiffness equal to the
                    // edge tension divided by length. Eliminate its neighbour
                    // in the implicit step: a free mass m follows by t/(m+t)
                    // and contributes that fraction of its inertia. A pin
                    // contributes the full t. A slack link carries no load.
                    let t = h * edge.stiffness * (1 - target / length)
                    let a = s.mass[i], b = s.mass[j]
                    s.supportMobility[i] += inv[j] == 0 ? t : t * b / (b + t)
                    s.supportMobility[j] += inv[i] == 0 ? t : t * a / (a + t)
                }
                let pull = (1 - shear) * compliance * (1 - target / length)
                change += pull * r
            }
            let pair = (edge.mobility / w) * change
            increment[i] += inv[i] * pair
            increment[j] -= inv[j] * pair
        }
        if !s.attached && !s.dragging && s.anchors.isEmpty {
            // Pairwise shear is equal and opposite but generally non-central.
            // Remove its torque when no external support can supply a reaction.
            _ = DynamicsFit.removeRigid(&increment, current: s.positions, weights: s.mass)
        }
        for i in s.positions.indices where inv[i] > 0 { s.positions[i] += increment[i] }
        if coupled {
            for i in inv.indices {
                let added = s.supportMobility[i]
                s.supportMobility[i] = inv[i] > 0 ? 1 / (s.mass[i] + added) : 0
            }
        }
    }

    /// Implicit point-load predictor. A nodal force can otherwise move a tiny
    /// triangle across the whole chamber in a single explicit prediction.
    /// (M/h² + L) u = f, where L is the material graph Laplacian. Reuse this
    /// linear response during a sustained load; contact and gas remain live.
    private func applyForces(_ s: DynamicsShell, dt: Double) {
        if load != s.forces || loadStep != dt || loadPins != s.fixed {
            load = s.forces
            loadStep = dt
            loadPins = s.fixed
            response = forceResponse(s, dt: dt)
        }
        if !s.attached && !s.dragging && s.anchors.isEmpty {
            // Diffusion distributes the point load over the membrane. Match its
            // total force and torque to the actual application point each step.
            increment = response
            for (i, f) in load where s.positions.indices.contains(i) {
                increment[i] -= (dt * dt * s.inverseMass[i]) * f
            }
            _ = DynamicsFit.removeRigid(&increment, current: s.positions, weights: s.mass)
            for (i, f) in load where s.positions.indices.contains(i) {
                increment[i] += (dt * dt * s.inverseMass[i]) * f
            }
            for i in s.positions.indices { s.positions[i] += increment[i] }
        } else {
            for i in s.positions.indices where s.inverseMass[i] > 0 { s.positions[i] += response[i] }
        }
    }

    private func forceResponse(_ s: DynamicsShell, dt: Double) -> [V] {
        let inertia = s.mass.map { $0 / (dt * dt) }
        var diagonal = inertia
        for e in edges {
            diagonal[e.i] += e.stiffness
            diagonal[e.j] += e.stiffness
        }
        var x = [V](repeating: .zero, count: inertia.count)
        var r = x, p = x, ap = x
        var rho = 0.0
        for (i, f) in load where inertia.indices.contains(i) && s.inverseMass[i] > 0 {
            r[i] = f
            p[i] = f / diagonal[i]
            rho += simd_dot(f, p[i])
        }
        let tolerance = rho * 1e-10
        for _ in 0..<128 {
            if rho <= tolerance { break }
            for i in inertia.indices { ap[i] = inertia[i] * p[i] }
            for e in edges {
                let flux = e.stiffness * (p[e.i] - p[e.j])
                ap[e.i] += flux
                ap[e.j] -= flux
            }
            var curvature = 0.0
            for i in inertia.indices { curvature += simd_dot(p[i], ap[i]) }
            guard curvature > 0 else { break }
            let alpha = rho / curvature
            var next = 0.0
            for i in inertia.indices where s.inverseMass[i] > 0 {
                x[i] += alpha * p[i]
                r[i] -= alpha * ap[i]
                next += simd_length_squared(r[i]) / diagonal[i]
            }
            let beta = next / rho
            for i in inertia.indices where s.inverseMass[i] > 0 {
                p[i] = r[i] / diagonal[i] + beta * p[i]
            }
            rho = next
        }
        return x
    }
}
