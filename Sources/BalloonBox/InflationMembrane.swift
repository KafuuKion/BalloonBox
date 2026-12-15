import Foundation

/// An axisymmetric, incompressible Gent membrane closed by gas, for the inflated regime of an
/// open round balloon. The meridian runs from a fixed attachment ring (node 0) to the pole on the
/// axis (node M). Reference geometry is the unstressed shape; each element carries its own
/// effective stiffness, shear modulus times rest thickness, in newtons per metre.
struct InflationMembrane: Sendable {
    struct Material: Sendable, Equatable {
        /// Gent's limiting value of I1 − 3, the chain-extensibility limit.
        var limit: Double
    }

    /// Unknowns: r and z of nodes 1...M−1, then z of the pole.
    struct State: Sendable, Equatable {
        var r: [Double]
        var z: [Double]
    }

    struct Equilibrium: Sendable {
        var state: State
        /// Gauge pressure in pascals.
        var pressure: Double
        var volume: Double
    }

    static let atmosphere = 101_325.0
    private static let gauss: [(xi: Double, weight: Double)] = [
        (0.5 - 0.5 / 3.0.squareRoot(), 0.5), (0.5 + 0.5 / 3.0.squareRoot(), 0.5),
    ]

    let restR: [Double]
    let restZ: [Double]
    let restLength: [Double]
    var stiffness: [Double]
    var material: Material

    var nodeCount: Int { restR.count }
    var elementCount: Int { restR.count - 1 }
    private var unknownCount: Int { 2 * (nodeCount - 1) - 1 }

    init(restR: [Double], restZ: [Double], stiffness: [Double], material: Material) {
        precondition(restR.count == restZ.count && restR.count >= 3 && stiffness.count == restR.count - 1)
        self.restR = restR
        self.restZ = restZ
        restLength = (0..<(restR.count - 1)).map { hypot(restR[$0 + 1] - restR[$0], restZ[$0 + 1] - restZ[$0]) }
        self.stiffness = stiffness
        self.material = material
    }

    var rest: State { State(r: restR, z: restZ) }

    // MARK: Volume

    func volume(_ state: State) -> Double {
        var total = 0.0
        for j in 0..<elementCount {
            let ra = state.r[j], rb = state.r[j + 1]
            total += .pi / 3 * (state.z[j + 1] - state.z[j]) * (ra * ra + ra * rb + rb * rb)
        }
        return total
    }

    // MARK: Equilibria

    /// The stable equilibrium holding `freeAir` cubic metres of gas, measured at atmospheric
    /// pressure, isothermal: a local minimum of elastic energy plus the gas's free energy.
    /// No node moves more than 2 % of the shape's size plus a millimetre in one iteration, so near a
    /// snap the shape slides downhill to the nearest minimum instead of leaping to another branch.
    func equilibrium(freeAir: Double, from start: State, iterations: Int = 200) -> Equilibrium? {
        guard !Task.isCancelled else { return nil }
        var state = start
        var system = assemble(state)
        guard system.isValid, var elastic = elasticEnergy(state) else { return nil }
        let reach = 0.02 * Swift.max(start.z.max()! - start.z.min()!, 2 * start.r.max()!) + 0.001
        var damping = 0.0
        func gauge(_ volume: Double) -> Double { Self.atmosphere * (freeAir / volume - 1) }
        func gradient(of system: System) -> [Double] {
            let p = gauge(system.volume)
            return zip(system.gradient, system.volumeGradient).map { $0 - p * $1 }
        }
        func converged(_ system: System, _ gradient: [Double], tolerance: Double) -> Bool {
            norm(gradient) <= tolerance * (abs(gauge(system.volume)) + 1_000) * norm(system.volumeGradient)
        }
        var current = gradient(of: system)
        for _ in 0..<iterations {
            guard !Task.isCancelled else { return nil }
            if converged(system, current, tolerance: 1e-10) { break }
            let p = gauge(system.volume)
            var matrix = system.hessian
            matrix.add(system.volumeHessian, scale: -p)
            let alpha = Self.atmosphere * freeAir / (system.volume * system.volume)
            let diagonal = (0..<matrix.size).reduce(0) { $0 + abs(matrix.value($1, $1)) } / Double(matrix.size)
            var accepted = false
            while damping < 1e9 {
                guard !Task.isCancelled else { return nil }
                var regularized = matrix
                if damping > 0 { for i in 0..<regularized.size { regularized.add(i, i, damping * diagonal) } }
                guard let step = regularized.solveRankOne(rhs: current.map { -$0 }, u: system.volumeGradient, alpha: alpha),
                      dot(step, current) < 0 else {
                    damping = Swift.max(1e-8, damping * 10)
                    continue
                }
                let slope = dot(step, current)
                var largest = 0.0
                for node in 1..<nodeCount {
                    let dr = unknown(node, 0).map { step[$0] } ?? 0, dz = unknown(node, 1).map { step[$0] } ?? 0
                    largest = Swift.max(largest, hypot(dr, dz))
                }
                let first = Swift.min(1, reach / largest)
                var factor = first
                while factor >= first / 64 {
                    let trial = applying(step, factor: factor, to: state)
                    let trialSystem = assemble(trial)
                    if trialSystem.isValid, let trialElastic = elasticEnergy(trial) {
                        let change = trialElastic - elastic + Self.atmosphere *
                            ((trialSystem.volume - system.volume) - freeAir * log1p((trialSystem.volume - system.volume) / system.volume))
                        let trialGradient = gradient(of: trialSystem)
                        // Near convergence energy changes drown in rounding; a shrinking residual decides.
                        let roundoff = 1e-13 * (abs(elastic) + Self.atmosphere * system.volume)
                        if change <= 1e-4 * factor * slope ||
                            abs(change) <= roundoff && norm(trialGradient) < norm(current) {
                            state = trial
                            system = trialSystem
                            elastic = trialElastic
                            current = trialGradient
                            accepted = true
                            break
                        }
                    }
                    factor /= 2
                }
                if accepted {
                    damping = damping < 1e-7 ? 0 : damping / 10
                    break
                }
                damping = Swift.max(1e-8, damping * 10)
            }
            if !accepted { break }
        }
        guard converged(system, current, tolerance: 1e-6) else { return nil }
        return Equilibrium(state: state, pressure: gauge(system.volume), volume: system.volume)
    }

    /// The stable equilibrium holding `freeAir`, continued from the equilibrium `start`: the first guess
    /// follows the branch's tangent to the new gas, which keeps it in the branch's basin up to a fold.
    func equilibrium(freeAir: Double, from start: Equilibrium, iterations: Int = 200) -> Equilibrium? {
        guard !Task.isCancelled else { return nil }
        let startAir = start.volume * (1 + start.pressure / Self.atmosphere)
        var guess = start.state
        let system = assemble(start.state)
        if system.isValid {
            var matrix = system.hessian
            matrix.add(system.volumeHessian, scale: -start.pressure)
            let alpha = Self.atmosphere * startAir / (system.volume * system.volume)
            // d(state)/d(air) = atm / V · H⁻¹ ∂V, with H the full Hessian including the gas term.
            if let tangent = matrix.solveRankOne(rhs: system.volumeGradient, u: system.volumeGradient, alpha: alpha) {
                let state = start.state
                let reach = 0.02 * Swift.max(state.z.max()! - state.z.min()!, 2 * state.r.max()!) + 0.001
                var largest = 0.0
                for node in 1..<nodeCount {
                    largest = Swift.max(largest, hypot(unknown(node, 0).map { tangent[$0] } ?? 0, unknown(node, 1).map { tangent[$0] } ?? 0))
                }
                var factor = Self.atmosphere * (freeAir - startAir) / system.volume
                if abs(factor) * largest > reach { factor *= reach / (abs(factor) * largest) }
                let predicted = applying(tangent, factor: factor, to: state)
                if assemble(predicted).isValid, elasticEnergy(predicted) != nil { guess = predicted }
            }
        }
        return equilibrium(freeAir: freeAir, from: guess, iterations: iterations)
    }

    /// The stable equilibrium enclosing `target` cubic metres, found by adjusting the gas amount from `start`.
    func equilibrium(volume target: Double, from start: Equilibrium) -> Equilibrium? {
        var current = start
        var air = target * (1 + start.pressure / Self.atmosphere)
        var previous: (air: Double, volume: Double)?
        for _ in 0..<16 {
            guard let next = equilibrium(freeAir: air, from: current) else { return nil }
            current = next
            let error = next.volume - target
            if abs(error) <= 1e-9 * target { return next }
            var slope = 1 / (1 + next.pressure / Self.atmosphere)
            if let previous, abs(next.volume - previous.volume) > 1e-15 {
                let secant = (next.volume - previous.volume) / (air - previous.air)
                if secant > 0 { slope = secant }
            }
            previous = (air, next.volume)
            air -= error / slope
        }
        return nil
    }

    /// Follows the volume from the rest shape (or `start`) to `target` in steps even in log volume.
    func continuation(to target: Double, from start: Equilibrium? = nil, steps: Int = 48) -> Equilibrium? {
        var current = start ?? Equilibrium(state: rest, pressure: 0, volume: volume(rest))
        let first = current.volume
        for step in 1...steps {
            let fraction = Double(step) / Double(steps)
            guard let next = equilibrium(volume: first * pow(target / first, fraction), from: current) else { return nil }
            current = next
        }
        return current
    }

    /// Principal stretches per element: meridional, and hoop at the element's middle.
    func stretches(_ state: State) -> [(meridional: Double, hoop: Double)] {
        (0..<elementCount).map { j in
            let l = hypot(state.r[j + 1] - state.r[j], state.z[j + 1] - state.z[j])
            let r0 = (restR[j] + restR[j + 1]) / 2
            let r = (state.r[j] + state.r[j + 1]) / 2
            return (l / restLength[j], r0 > 0 ? r / r0 : 1)
        }
    }

    // MARK: Energy and derivatives

    private struct System {
        var gradient: [Double]
        var hessian: BandMatrix
        var volume: Double
        var volumeGradient: [Double]
        var volumeHessian: BandMatrix
        var isValid: Bool
    }

    private func elasticEnergy(_ state: State) -> Double? {
        var total = 0.0
        for j in 0..<elementCount {
            let l = hypot(state.r[j + 1] - state.r[j], state.z[j + 1] - state.z[j])
            let l1 = l / restLength[j]
            for point in Self.gauss {
                let r0 = (1 - point.xi) * restR[j] + point.xi * restR[j + 1]
                let r = (1 - point.xi) * state.r[j] + point.xi * state.r[j + 1]
                guard l1 > 0, r > 0, r0 > 0, let w = gent(l1, r / r0) else { return nil }
                total += stiffness[j] * restLength[j] * point.weight * 2 * .pi * r0 * w.value
            }
        }
        return total
    }

    private struct Gent {
        var value, d1, d2, d11, d12, d22: Double
    }

    /// Gent strain energy per unit shear modulus for an incompressible membrane in principal stretches.
    private func gent(_ l1: Double, _ l2: Double) -> Gent? {
        let inverse = 1 / (l1 * l1 * l2 * l2)
        let i1 = l1 * l1 + l2 * l2 + inverse
        let g = GentTail.log(1 - (i1 - 3) / material.limit)
        let wp = -0.5 * g.first
        let wpp = 0.5 * g.second / material.limit
        let i1a = 2 * l1 - 2 * inverse / l1
        let i1b = 2 * l2 - 2 * inverse / l2
        let i1aa = 2 + 6 * inverse / (l1 * l1)
        let i1bb = 2 + 6 * inverse / (l2 * l2)
        let i1ab = 4 * inverse / (l1 * l2)
        return Gent(value: 0.5 * material.limit * g.value, d1: wp * i1a, d2: wp * i1b,
                    d11: wpp * i1a * i1a + wp * i1aa, d12: wpp * i1a * i1b + wp * i1ab,
                    d22: wpp * i1b * i1b + wp * i1bb)
    }

    /// The global unknown of node `node`'s radius (component 0) or height (component 1).
    private func unknown(_ node: Int, _ component: Int) -> Int? {
        if node == 0 { return nil }
        if node == nodeCount - 1 { return component == 0 ? nil : unknownCount - 1 }
        return 2 * (node - 1) + component
    }

    private func assemble(_ state: State) -> System {
        let n = unknownCount
        var gradient = [Double](repeating: 0, count: n)
        var hessian = BandMatrix(size: n, bandwidth: 3)
        var volumeGradient = [Double](repeating: 0, count: n)
        var volumeHessian = BandMatrix(size: n, bandwidth: 3)
        var totalVolume = 0.0
        var valid = true
        for j in 0..<elementCount {
            let ra = state.r[j], za = state.z[j], rb = state.r[j + 1], zb = state.z[j + 1]
            let map = [unknown(j, 0), unknown(j, 1), unknown(j + 1, 0), unknown(j + 1, 1)]
            var g = [Double](repeating: 0, count: 4)
            var h = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 4)

            let dr = rb - ra, dz = zb - za
            let l = hypot(dr, dz)
            let l0 = restLength[j]
            let l1 = l / l0
            let dl1 = [-dr / (l * l0), -dz / (l * l0), dr / (l * l0), dz / (l * l0)]
            // Second derivative of l / l0 with respect to (ra, za, rb, zb).
            let block = [[(1 / l - dr * dr / (l * l * l)) / l0, (-dr * dz / (l * l * l)) / l0],
                         [(-dr * dz / (l * l * l)) / l0, (1 / l - dz * dz / (l * l * l)) / l0]]
            for point in Self.gauss {
                let r0 = (1 - point.xi) * restR[j] + point.xi * restR[j + 1]
                let r = (1 - point.xi) * ra + point.xi * rb
                guard l > 0, r > 0, let w = gent(l1, r / r0) else {
                    valid = false
                    continue
                }
                let a = stiffness[j] * l0 * point.weight * 2 * .pi * r0
                let dl2 = [(1 - point.xi) / r0, 0, point.xi / r0, 0]
                for p in 0..<4 {
                    g[p] += a * (w.d1 * dl1[p] + w.d2 * dl2[p])
                    for q in 0..<4 {
                        var value = w.d11 * dl1[p] * dl1[q] + w.d12 * (dl1[p] * dl2[q] + dl2[p] * dl1[q]) +
                            w.d22 * dl2[p] * dl2[q]
                        let sign: Double = (p < 2) == (q < 2) ? 1 : -1
                        value += w.d1 * sign * block[p % 2][q % 2]
                        h[p][q] += a * value
                    }
                }
            }

            let third = Double.pi / 3
            let sum = ra * ra + ra * rb + rb * rb
            totalVolume += third * dz * sum
            let dv = [third * dz * (2 * ra + rb), -third * sum, third * dz * (ra + 2 * rb), third * sum]
            var hv = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 4)
            hv[0][0] = 2 * third * dz
            hv[2][2] = 2 * third * dz
            hv[0][2] = third * dz; hv[2][0] = third * dz
            hv[0][1] = -third * (2 * ra + rb); hv[1][0] = hv[0][1]
            hv[0][3] = third * (2 * ra + rb); hv[3][0] = hv[0][3]
            hv[2][1] = -third * (ra + 2 * rb); hv[1][2] = hv[2][1]
            hv[2][3] = third * (ra + 2 * rb); hv[3][2] = hv[2][3]

            for p in 0..<4 {
                guard let row = map[p] else { continue }
                gradient[row] += g[p]
                volumeGradient[row] += dv[p]
                for q in 0..<4 {
                    guard let column = map[q] else { continue }
                    hessian.add(row, column, h[p][q])
                    volumeHessian.add(row, column, hv[p][q])
                }
            }
        }
        return System(gradient: gradient, hessian: hessian, volume: totalVolume, volumeGradient: volumeGradient,
                      volumeHessian: volumeHessian, isValid: valid && totalVolume > 0)
    }

    private func applying(_ step: [Double], factor: Double, to state: State) -> State {
        var next = state
        for node in 1..<nodeCount {
            if let i = unknown(node, 0) { next.r[node] += factor * step[i] }
            if let i = unknown(node, 1) { next.z[node] += factor * step[i] }
        }
        return next
    }

    private func maxAbs(_ values: [Double]) -> Double { values.reduce(0) { max($0, abs($1)) } }
    private func maxAbs(_ state: State) -> Double { max(maxAbs(state.r), maxAbs(state.z)) }
    private func norm(_ values: [Double]) -> Double { values.reduce(0) { $0 + $1 * $1 }.squareRoot() }
    private func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }
}

/// A symmetric banded matrix with an unpivoted LDLᵀ factorization.
struct BandMatrix: Sendable {
    let size: Int
    let bandwidth: Int
    /// Row-major storage of the columns row − bandwidth ... row + bandwidth.
    private var values: [Double]
    private var width: Int { 2 * bandwidth + 1 }

    init(size: Int, bandwidth: Int) {
        self.size = size
        self.bandwidth = bandwidth
        values = [Double](repeating: 0, count: size * (2 * bandwidth + 1))
    }

    private func slot(_ row: Int, _ column: Int) -> Int? {
        let offset = column - row + bandwidth
        guard offset >= 0, offset < width, column >= 0, column < size else { return nil }
        return row * width + offset
    }

    mutating func add(_ row: Int, _ column: Int, _ value: Double) {
        guard let index = slot(row, column) else { preconditionFailure("outside the band") }
        values[index] += value
    }

    mutating func add(_ other: BandMatrix, scale: Double) {
        for i in values.indices { values[i] += scale * other.values[i] }
    }

    func value(_ row: Int, _ column: Int) -> Double { slot(row, column).map { values[$0] } ?? 0 }

    struct Factors {
        /// lower[i][i − k] is L[i][k] for the k within the band below the diagonal.
        fileprivate var lower: [[Double]]
        fileprivate var pivots: [Double]
        fileprivate let bandwidth: Int

        /// The matrix's negative eigenvalues, by Sylvester's law of inertia.
        var negativePivots: Int { pivots.reduce(0) { $0 + ($1 < 0 ? 1 : 0) } }

        func solve(_ rhs: [Double]) -> [Double]? {
            let n = pivots.count, b = bandwidth
            var x = rhs
            for i in 0..<n { for k in Swift.max(0, i - b)..<i { x[i] -= lower[i][i - k] * x[k] } }
            for i in 0..<n { x[i] /= pivots[i] }
            for i in stride(from: n - 1, through: 0, by: -1) {
                for k in (i + 1)..<Swift.min(n, i + b + 1) { x[i] -= lower[k][k - i] * x[k] }
            }
            return x.allSatisfy(\.isFinite) ? x : nil
        }
    }

    /// LDLᵀ with 1 × 1 pivots in order, which keeps the band. Nil when a pivot vanishes.
    func factorized() -> Factors? {
        let n = size, b = bandwidth
        var lower = [[Double]](repeating: [Double](repeating: 0, count: b + 1), count: n)
        for i in 0..<n { for k in Swift.max(0, i - b)...i { lower[i][i - k] = value(i, k) } }
        var pivots = [Double](repeating: 0, count: n)
        for j in 0..<n {
            var pivot = lower[j][0]
            for k in Swift.max(0, j - b)..<j { pivot -= lower[j][j - k] * lower[j][j - k] * pivots[k] }
            guard pivot != 0, pivot.isFinite else { return nil }
            pivots[j] = pivot
            guard j < n - 1 else { break }
            for i in (j + 1)...Swift.min(n - 1, j + b) {
                var sum = lower[i][i - j]
                for k in Swift.max(0, i - b)..<j { sum -= lower[i][i - k] * lower[j][j - k] * pivots[k] }
                lower[i][i - j] = sum / pivot
            }
        }
        return Factors(lower: lower, pivots: pivots, bandwidth: b)
    }

    /// Solves (self + alpha · u uᵀ) x = rhs; nil unless that sum is positive definite, so a Newton step
    /// never heads for a saddle. The rank-one term can lift at most one negative eigenvalue: past a
    /// pressure peak `self` has one, and the sum is definite when 1 + alpha · uᵀ self⁻¹ u < 0. The
    /// count and the solves come from one factorization, so they agree even while `self` is nearly
    /// singular, as it is at every pressure peak or trough.
    func solveRankOne(rhs: [Double], u: [Double], alpha: Double) -> [Double]? {
        guard let factors = factorized(), factors.negativePivots <= 1,
              let y = factors.solve(rhs), let w = factors.solve(u) else { return nil }
        let uy = zip(u, y).reduce(0) { $0 + $1.0 * $1.1 }
        let uw = zip(u, w).reduce(0) { $0 + $1.0 * $1.1 }
        let denominator = 1 + alpha * uw
        guard factors.negativePivots == 0 ? denominator > 0 : denominator < 0 else { return nil }
        let scale = alpha * uy / denominator
        return zip(y, w).map { $0 - scale * $1 }
    }
}

/// Gent's stiffening term −ln q, q = 1 − (I1 − 3)/Jm, carried past `start` by its second-order Taylor polynomial
/// (BX-54): latex may stretch past Gent's limit, its resistance rising fast but finitely, as BalloonSpace 2D caps its
/// hardening factor (`LatexLaw.hardeningClamped`, read only) instead of letting it reach infinity. Short of `start` it is
/// −ln q exactly, so a state stretched less than that (every fitted shape) is unchanged; past it the energy, its slope
/// and its curvature in q stay continuous, and the tension keeps growing (the extended log barrier of modified-barrier
/// methods, Ben-Tal and Zibulevsky 1997). Returns −ln q and its first and second derivatives against q.
enum GentTail {
    /// Where the tail starts: the tension 1/q times the unhardened one, 250 as BalloonSpace 2D's cap (1/(1 − 0.999⁴)).
    static let start = 0.004

    @inline(__always)
    static func log(_ q: Double) -> (value: Double, first: Double, second: Double) {
        if q >= start { return (-Foundation.log(q), -1 / q, 1 / (q * q)) }
        let d = q - start
        return (-Foundation.log(start) - d / start + d * d / (2 * start * start), -1 / start + d / (start * start),
                1 / (start * start))
    }
}
