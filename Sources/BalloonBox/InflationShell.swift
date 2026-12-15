import Accelerate
import Foundation
import simd

/// A membrane on a triangle mesh closed by gas (BX-43): the 3D form of `InflationMembrane`, for any
/// family's shape. Each triangle is an incompressible Gent membrane whose rest shape is the reference
/// state; fixed nodes hold the membrane at the mouth; the gas is isothermal and set by its free air.
/// Equilibria minimize elastic energy plus the gas's free energy with damped Newton steps on a sparse
/// LDLᵀ factorization and a rank-one gas term, as the axisymmetric model does with its band matrix.
struct InflationShell: Sendable {
    struct Equilibrium: Sendable {
        var positions: [SIMD3<Double>]
        /// Gauge pressure in pascals.
        var pressure: Double
        var volume: Double
    }

    static let atmosphere = InflationMembrane.atmosphere

    let rest: [SIMD3<Double>]
    /// Counter-clockwise seen from outside the gas.
    let triangles: [SIMD3<Int32>]
    let fixed: [Bool]
    /// Shear modulus times rest thickness per triangle, newtons per metre.
    var stiffness: [Double]
    /// Gent's limiting value of I1 − 3.
    var limit: Double

    /// Where the fan that closes the mouth meets: the volume counts the gas up to it.
    let capCentre: SIMD3<Double>
    /// The volume the fixed nodes close off at the mouth: the fan from their boundary to `capCentre`.
    private let capVolume: Double
    private let weights: [Weights]
    private let restArea: [Double]
    private let unknown: [Int32]
    let unknownCount: Int
    private let columnStarts: [Int]
    private let rowIndices: [Int32]
    /// Per triangle, 81 value slots of its 9 × 9 block (row-major over node·3 + axis), −1 where not stored.
    private let slots: [Int32]
    private let diagonalSlots: [Int]

    /// F's columns as weights on the triangle's three nodes: F_a = Σₙ w_a[n] xₙ.
    private struct Weights: Sendable {
        var first: SIMD3<Double>
        var second: SIMD3<Double>
    }

    init(rest: [SIMD3<Double>], triangles: [SIMD3<Int32>], fixed: [Bool], capCentre: SIMD3<Double>,
         stiffness: [Double], limit: Double) {
        precondition(rest.count == fixed.count && stiffness.count == triangles.count)
        self.rest = rest
        self.triangles = triangles
        self.fixed = fixed
        self.stiffness = stiffness
        self.limit = limit
        self.capCentre = capCentre

        var weights: [Weights] = []
        var areas: [Double] = []
        weights.reserveCapacity(triangles.count)
        for t in triangles {
            let x0 = rest[Int(t.x)], e1 = rest[Int(t.y)] - x0, e2 = rest[Int(t.z)] - x0
            let u = simd_normalize(e1)
            let normal = simd_cross(e1, e2)
            let v = simd_normalize(simd_cross(simd_normalize(normal), u))
            // Rest edges in the triangle's own plane; G is the inverse of [e1 e2] there.
            let a = simd_dot(e1, u), b = simd_dot(e2, u), c = simd_dot(e1, v), d = simd_dot(e2, v)
            let det = a * d - b * c
            let g00 = d / det, g01 = -b / det, g10 = -c / det, g11 = a / det
            weights.append(Weights(first: [-(g00 + g10), g00, g10], second: [-(g01 + g11), g01, g11]))
            areas.append(simd_length(normal) / 2)
        }
        self.weights = weights
        restArea = areas

        // The fan over the open boundary, oriented to continue the surface outward.
        var directed = Set<SIMD2<Int32>>()
        for t in triangles { for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] { directed.insert([a, b]) } }
        var cap = 0.0
        for t in triangles {
            for edge in [SIMD2(t.x, t.y), SIMD2(t.y, t.z), SIMD2(t.z, t.x)] where !directed.contains([edge.y, edge.x]) {
                cap += simd_dot(rest[Int(edge.y)], simd_cross(rest[Int(edge.x)], capCentre)) / 6
            }
        }
        capVolume = cap

        var unknown = [Int32](repeating: -1, count: rest.count)
        var count = 0
        for node in rest.indices where !fixed[node] {
            unknown[node] = Int32(count)
            count += 3
        }
        self.unknown = unknown
        unknownCount = count

        // Lower triangle of the scalar pattern, column by column.
        var columns = [Set<Int32>](repeating: [], count: count)
        for t in triangles {
            for n in 0..<3 {
                let rowBase = unknown[Int(t[n])]
                guard rowBase >= 0 else { continue }
                for m in 0..<3 {
                    let columnBase = unknown[Int(t[m])]
                    guard columnBase >= 0 else { continue }
                    for i in 0..<3 { for j in 0..<3 where rowBase + Int32(i) >= columnBase + Int32(j) {
                        columns[Int(columnBase) + j].insert(rowBase + Int32(i))
                    } }
                }
            }
        }
        var starts = [0]
        var rows: [Int32] = []
        var position: [Int: [Int32: Int32]] = [:]
        var diagonals = [Int](repeating: 0, count: count)
        for column in 0..<count {
            var lookup: [Int32: Int32] = [:]
            for row in columns[column].sorted() {
                lookup[row] = Int32(rows.count)
                if Int(row) == column { diagonals[column] = rows.count }
                rows.append(row)
            }
            position[column] = lookup
            starts.append(rows.count)
        }
        columnStarts = starts
        rowIndices = rows
        diagonalSlots = diagonals
        var slots = [Int32](repeating: -1, count: triangles.count * 81)
        for (index, t) in triangles.enumerated() {
            for n in 0..<3 { for m in 0..<3 {
                let rowBase = unknown[Int(t[n])], columnBase = unknown[Int(t[m])]
                guard rowBase >= 0, columnBase >= 0 else { continue }
                for i in 0..<3 { for j in 0..<3 {
                    let row = rowBase + Int32(i), column = columnBase + Int32(j)
                    guard row >= column else { continue }
                    slots[index * 81 + (n * 3 + i) * 9 + m * 3 + j] = position[Int(column)]![row]!
                } }
            } }
        }
        self.slots = slots
    }

    // MARK: Volume

    func volume(_ x: [SIMD3<Double>]) -> Double {
        var total = capVolume
        for t in triangles { total += simd_dot(x[Int(t.x)], simd_cross(x[Int(t.y)], x[Int(t.z)])) / 6 }
        return total
    }

    // MARK: Equilibria

    /// The stable equilibrium holding `freeAir`, continued from the equilibrium `start`: the first guess
    /// follows the branch's tangent to the new gas, which keeps it in the branch's basin up to a fold.
    func equilibrium(freeAir: Double, from start: Equilibrium, iterations: Int = 400) -> Equilibrium? {
        guard !Task.isCancelled else { return nil }
        let startAir = start.volume * (1 + start.pressure / Self.atmosphere)
        var guess = start.positions
        if let system = assemble(start.positions) {
            var matrix = system.hessian
            for i in matrix.indices { matrix[i] -= start.pressure * system.volumeHessian[i] }
            let alpha = Self.atmosphere * startAir / (system.volume * system.volume)
            // d(positions)/d(air) = atm / V · H⁻¹ ∂V, with H the full Hessian including the gas term.
            if let tangent = solveRankOne(matrix, rhs: system.volumeGradient, u: system.volumeGradient, alpha: alpha) {
                var largest = 0.0
                for i in stride(from: 0, to: tangent.count, by: 3) {
                    largest = Swift.max(largest, tangent[i] * tangent[i] + tangent[i + 1] * tangent[i + 1] + tangent[i + 2] * tangent[i + 2])
                }
                var factor = Self.atmosphere * (freeAir - startAir) / system.volume
                let reach = self.reach(start.positions)
                if abs(factor) * largest.squareRoot() > reach { factor *= reach / (abs(factor) * largest.squareRoot()) }
                let predicted = applying(tangent, factor: factor, to: start.positions)
                if assemble(predicted) != nil { guess = predicted }
            }
        }
        return equilibrium(freeAir: freeAir, from: guess, iterations: iterations)
    }

    /// 2 % of the shape's largest side plus a millimetre: the most any node moves in one iteration.
    private func reach(_ x: [SIMD3<Double>]) -> Double {
        let low = x.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
        let high = x.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
        return 0.02 * (high - low).max() + 0.001
    }

    /// The stable equilibrium holding `freeAir` cubic metres of gas at atmospheric pressure, from `start`.
    /// No node moves more than 2 % of the shape's size plus a millimetre in one iteration, so near a
    /// snap the shape slides downhill to the nearest minimum instead of leaping to another branch.
    func equilibrium(freeAir: Double, from start: [SIMD3<Double>], iterations: Int = 400) -> Equilibrium? {
        var x = start
        guard var system = assemble(x) else { return nil }
        let reach = self.reach(start)
        var damping = 0.0
        func gauge(_ volume: Double) -> Double { Self.atmosphere * (freeAir / volume - 1) }
        func residual(_ s: System) -> [Double] {
            let p = gauge(s.volume)
            return zip(s.gradient, s.volumeGradient).map { $0 - p * $1 }
        }
        func converged(_ s: System, _ g: [Double], tolerance: Double) -> Bool {
            norm(g) <= tolerance * (abs(gauge(s.volume)) + 1_000) * norm(s.volumeGradient)
        }
        var current = residual(system)
        for _ in 0..<iterations {
            guard !Task.isCancelled else { return nil }
            if converged(system, current, tolerance: 1e-9) { break }
            let p = gauge(system.volume)
            var matrix = system.hessian
            for i in matrix.indices { matrix[i] -= p * system.volumeHessian[i] }
            let alpha = Self.atmosphere * freeAir / (system.volume * system.volume)
            let diagonal = diagonalSlots.reduce(0) { $0 + abs(matrix[$1]) } / Double(max(diagonalSlots.count, 1))
            var accepted = false
            while damping < 1e9 {
                guard !Task.isCancelled else { return nil }
                var regularized = matrix
                if damping > 0 { for slot in diagonalSlots { regularized[slot] += damping * diagonal } }
                guard let step = solveRankOne(regularized, rhs: current.map { -$0 }, u: system.volumeGradient, alpha: alpha),
                      dot(step, current) < 0 else {
                    damping = Swift.max(1e-8, damping * 10)
                    continue
                }
                let slope = dot(step, current)
                var largest = 0.0
                for i in stride(from: 0, to: step.count, by: 3) {
                    largest = Swift.max(largest, step[i] * step[i] + step[i + 1] * step[i + 1] + step[i + 2] * step[i + 2])
                }
                let first = Swift.min(1, reach / largest.squareRoot())
                var factor = first
                while factor >= first / 64 {
                    guard !Task.isCancelled else { return nil }
                    let trial = applying(step, factor: factor, to: x)
                    if let trialSystem = assemble(trial) {
                        let change = trialSystem.energy - system.energy + Self.atmosphere *
                            ((trialSystem.volume - system.volume) - freeAir * log1p((trialSystem.volume - system.volume) / system.volume))
                        let trialResidual = residual(trialSystem)
                        let roundoff = 1e-13 * (abs(system.energy) + Self.atmosphere * system.volume)
                        if change <= 1e-4 * factor * slope || abs(change) <= roundoff && norm(trialResidual) < norm(current) {
                            x = trial
                            system = trialSystem
                            current = trialResidual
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
        return Equilibrium(positions: x, pressure: gauge(system.volume), volume: system.volume)
    }

    /// The stable equilibrium enclosing `volume`, continued from `start`, which may be an equilibrium of other
    /// stiffnesses: it is first re-solved here at its own free air, then Newton steps on the free air, with
    /// dV/dF from the branch's tangent, each at most doubling or halving it. Nil when no stable equilibrium
    /// holds that volume on the branch (it lies past a fold) or a step finds none.
    func equilibrium(volume target: Double, from start: Equilibrium, iterations: Int = 400) -> Equilibrium? {
        let startAir = start.volume * (1 + start.pressure / Self.atmosphere)
        guard var current = equilibrium(freeAir: startAir, from: start.positions, iterations: iterations) else { return nil }
        for _ in 0..<40 {
            guard !Task.isCancelled else { return nil }
            if abs(current.volume - target) <= 1e-7 * target { return current }
            // A gauge pressure of an atmosphere is far past any latex: the membrane locks short of this volume.
            guard current.pressure < Self.atmosphere else { return nil }
            let air = current.volume * (1 + current.pressure / Self.atmosphere)
            guard let slope = volumeSlope(at: current), slope > 0 else { return nil }
            let next = Swift.min(Swift.max(air + (target - current.volume) / slope, air / 2), air * 2)
            var change = next - air
            var found: Equilibrium?
            while found == nil && abs(change) > 1e-9 * air {
                guard !Task.isCancelled else { return nil }
                found = equilibrium(freeAir: air + change, from: current, iterations: iterations)
                if found == nil { change /= 2 }
            }
            guard let found else { return nil }
            current = found
        }
        return abs(current.volume - target) <= 1e-6 * target ? current : nil
    }

    /// dV/dF along the stable branch through `equilibrium`: atm/V · ∂Vᵀ H⁻¹ ∂V.
    func volumeSlope(at equilibrium: Equilibrium) -> Double? {
        let air = equilibrium.volume * (1 + equilibrium.pressure / Self.atmosphere)
        guard let gradient = gradients(equilibrium.positions)?.volume,
              let tangent = response(at: equilibrium, freeAir: air,
                                     to: [gradient.map { -Self.atmosphere / equilibrium.volume * $0 }])?.first else { return nil }
        return dot(gradient, tangent)
    }

    // MARK: Sensitivities

    /// How a stable equilibrium moves when the residual's explicit dependence on some input changes: for
    /// each column b = ∂(residual)/∂(input), the move over the unknowns is −H⁻¹ b, with H the full Hessian
    /// including the gas term. Nil unless H is positive definite.
    func response(at equilibrium: Equilibrium, freeAir: Double, to changes: [[Double]]) -> [[Double]]? {
        guard let system = assemble(equilibrium.positions) else { return nil }
        let p = Self.atmosphere * (freeAir / system.volume - 1)
        var matrix = system.hessian
        for i in matrix.indices { matrix[i] -= p * system.volumeHessian[i] }
        let alpha = Self.atmosphere * freeAir / (system.volume * system.volume)
        return solveRankOne(matrix, rhs: changes.map { $0.map { -$0 } }, u: system.volumeGradient, alpha: alpha)
    }

    /// As `response(at:freeAir:to:)` with the volume held instead of the free air: each move gets the multiple
    /// of the branch's tangent that cancels its change of volume. Also each input's change of the gauge pressure:
    /// with dV the move's change of volume at fixed air and a = dV/dF along the branch, dp = −atm · dV / (a · V).
    func responseHoldingVolume(at equilibrium: Equilibrium, to changes: [[Double]]) -> (moves: [[Double]], pressures: [Double])? {
        let air = equilibrium.volume * (1 + equilibrium.pressure / Self.atmosphere)
        guard let gradient = gradients(equilibrium.positions)?.volume,
              var moves = response(at: equilibrium, freeAir: air,
                                   to: changes + [gradient.map { -Self.atmosphere / equilibrium.volume * $0 }]) else { return nil }
        let tangent = moves.removeLast()
        let along = dot(gradient, tangent)
        guard along > 0 else { return nil }
        var pressures: [Double] = []
        let held = moves.map { move in
            let grown = dot(gradient, move)
            pressures.append(-Self.atmosphere * grown / (along * equilibrium.volume))
            let share = grown / along
            return zip(move, tangent).map { $0 - share * $1 }
        }
        return (held, pressures)
    }

    /// The elastic energy's gradient and the volume's gradient over the unknowns at `x`.
    func gradients(_ x: [SIMD3<Double>]) -> (elastic: [Double], volume: [Double])? {
        assemble(x).map { ($0.gradient, $0.volumeGradient) }
    }

    /// A vector over the unknowns as a move of every node (fixed nodes stay).
    func displacements(_ unknowns: [Double]) -> [SIMD3<Double>] {
        rest.indices.map { node in
            let base = Int(unknown[node])
            return base < 0 ? .zero : SIMD3(unknowns[base], unknowns[base + 1], unknowns[base + 2])
        }
    }

    // MARK: Energy and derivatives

    private struct System {
        var energy: Double
        var gradient: [Double]
        var hessian: [Double]
        var volume: Double
        var volumeGradient: [Double]
        var volumeHessian: [Double]
    }

    /// Elastic energy, the volume, and their first and second derivatives; nil for a flipped triangle. Past Gent's limit
    /// the stiffening carries on as `GentTail` (BX-54).
    private func assemble(_ x: [SIMD3<Double>]) -> System? {
        guard !Task.isCancelled else { return nil }
        var system = System(energy: 0, gradient: [Double](repeating: 0, count: unknownCount),
                            hessian: [Double](repeating: 0, count: rowIndices.count), volume: capVolume,
                            volumeGradient: [Double](repeating: 0, count: unknownCount),
                            volumeHessian: [Double](repeating: 0, count: rowIndices.count))
        var gradient = [SIMD3<Double>](repeating: .zero, count: 3)
        var volumeGradient = [SIMD3<Double>](repeating: .zero, count: 3)
        var hessian = [Double](repeating: 0, count: 81)
        var volumeHessian = [Double](repeating: 0, count: 81)
        for (index, t) in triangles.enumerated() {
            if index.isMultiple(of: 256), Task.isCancelled { return nil }
            let p = [x[Int(t.x)], x[Int(t.y)], x[Int(t.z)]]
            let w = weights[index]
            let f0 = w.first.x * p[0] + w.first.y * p[1] + w.first.z * p[2]
            let f1 = w.second.x * p[0] + w.second.y * p[1] + w.second.z * p[2]
            let c11 = simd_dot(f0, f0), c22 = simd_dot(f1, f1), c12 = simd_dot(f0, f1)
            let j = c11 * c22 - c12 * c12
            guard j > 1e-18 else { return nil }
            let i1 = c11 + c22 + 1 / j
            let g = GentTail.log(1 - (i1 - 3) / limit)
            let scale = stiffness[index] * restArea[index]
            system.energy += scale * 0.5 * limit * g.value
            let w1 = scale * -0.5 * g.first, w2 = scale * 0.5 * g.second / limit
            // I1 against (C11, C22, C12), first and second derivatives.
            let dj = SIMD3(c22, c11, -2 * c12)
            let di = SIMD3(1 - c22 / (j * j), 1 - c11 / (j * j), 2 * c12 / (j * j))
            var hi = [[Double]](repeating: [0, 0, 0], count: 3)
            for a in 0..<3 { for b in 0..<3 { hi[a][b] = 2 * dj[a] * dj[b] / (j * j * j) } }
            hi[0][1] -= 1 / (j * j); hi[1][0] -= 1 / (j * j); hi[2][2] += 2 / (j * j)
            let wa = [w.first.x, w.first.y, w.first.z], wb = [w.second.x, w.second.y, w.second.z]
            // dC/dxₙ for C11, C22, C12.
            var dc = [[SIMD3<Double>]](repeating: [.zero, .zero, .zero], count: 3)
            for n in 0..<3 {
                dc[n][0] = 2 * wa[n] * f0
                dc[n][1] = 2 * wb[n] * f1
                dc[n][2] = wa[n] * f1 + wb[n] * f0
                gradient[n] = di[0] * dc[n][0] + di[1] * dc[n][1] + di[2] * dc[n][2]
            }
            for n in 0..<3 { for m in 0..<3 {
                let s = di[0] * 2 * wa[n] * wa[m] + di[1] * 2 * wb[n] * wb[m] + di[2] * (wa[n] * wb[m] + wb[n] * wa[m])
                for r in 0..<3 { for c in 0..<3 {
                    var value = w2 * gradient[n][r] * gradient[m][c]
                    var second = 0.0
                    for a in 0..<3 { for b in 0..<3 { second += hi[a][b] * dc[n][a][r] * dc[m][b][c] } }
                    value += w1 * (second + (r == c ? s : 0))
                    hessian[(n * 3 + r) * 9 + m * 3 + c] = value
                } }
            } }
            for n in 0..<3 { gradient[n] *= w1 }

            system.volume += simd_dot(p[0], simd_cross(p[1], p[2])) / 6
            volumeGradient[0] = simd_cross(p[1], p[2]) / 6
            volumeGradient[1] = simd_cross(p[2], p[0]) / 6
            volumeGradient[2] = simd_cross(p[0], p[1]) / 6
            for i in volumeHessian.indices { volumeHessian[i] = 0 }
            // ∂²V/∂xₙ∂xₙ₊₁ = −[xₙ₊₂]ₓ / 6, cyclically; the transposes below the diagonal.
            for n in 0..<3 {
                let m = (n + 1) % 3, k = p[(n + 2) % 3]
                let block = [[0, k.z, -k.y], [-k.z, 0, k.x], [k.y, -k.x, 0]]
                for r in 0..<3 { for c in 0..<3 {
                    volumeHessian[(n * 3 + r) * 9 + m * 3 + c] = block[r][c] / 6
                    volumeHessian[(m * 3 + c) * 9 + n * 3 + r] = block[r][c] / 6
                } }
            }

            for n in 0..<3 {
                let base = unknown[Int(t[n])]
                guard base >= 0 else { continue }
                for r in 0..<3 {
                    system.gradient[Int(base) + r] += gradient[n][r]
                    system.volumeGradient[Int(base) + r] += volumeGradient[n][r]
                }
            }
            for k in 0..<81 {
                let slot = slots[index * 81 + k]
                guard slot >= 0 else { continue }
                system.hessian[Int(slot)] += hessian[k]
                system.volumeHessian[Int(slot)] += volumeHessian[k]
            }
        }
        return system.volume > 0 ? system : nil
    }

    private func applying(_ step: [Double], factor: Double, to x: [SIMD3<Double>]) -> [SIMD3<Double>] {
        var next = x
        for node in x.indices {
            let base = Int(unknown[node])
            guard base >= 0 else { continue }
            next[node] += factor * SIMD3(step[base], step[base + 1], step[base + 2])
        }
        return next
    }

    /// Solves (K + alpha · u uᵀ) x = rhs with K's lower triangle in `values`; nil unless that matrix is
    /// positive definite, so a step never heads for a saddle. K's negative eigenvalues are the negative
    /// pivots of its unpivoted LDLᵀ (Sylvester's law of inertia). The gas term can lift at most one: past
    /// the pressure peak K has one, the volume mode, and the sum is definite when 1 + alpha · uᵀK⁻¹u < 0.
    private func solveRankOne(_ values: [Double], rhs: [Double], u: [Double], alpha: Double) -> [Double]? {
        solveRankOne(values, rhs: [rhs], u: u, alpha: alpha)?.first
    }

    /// The same for several right-hand sides with one factorization.
    private func solveRankOne(_ values: [Double], rhs: [[Double]], u: [Double], alpha: Double) -> [[Double]]? {
        guard !Task.isCancelled else { return nil }
        var values = values
        var starts = columnStarts
        var rows = rowIndices
        let n = unknownCount
        return starts.withUnsafeMutableBufferPointer { starts in
            rows.withUnsafeMutableBufferPointer { rows in
                values.withUnsafeMutableBufferPointer { values -> [[Double]]? in
                    var attributes = SparseAttributes_t()
                    attributes.triangle = SparseLowerTriangle
                    attributes.kind = SparseSymmetric
                    let structure = SparseMatrixStructure(rowCount: Int32(n), columnCount: Int32(n),
                                                          columnStarts: starts.baseAddress!, rowIndices: rows.baseAddress!,
                                                          attributes: attributes, blockSize: 1)
                    let factor = SparseFactor(SparseFactorizationLDLTUnpivoted,
                                              SparseMatrix_Double(structure: structure, data: values.baseAddress!))
                    defer { SparseCleanup(factor) }
                    guard !Task.isCancelled, factor.status == SparseStatusOK else { return nil }
                    let d = SparseCreateSubfactor(SparseSubfactorD, factor)
                    defer { SparseCleanup(d) }
                    var pivots = [Double](repeating: 1, count: n)
                    pivots.withUnsafeMutableBufferPointer {
                        SparseMultiply(d, DenseVector_Double(count: Int32(n), data: $0.baseAddress!))
                    }
                    let negative = pivots.reduce(0) { $0 + ($1 < 0 ? 1 : 0) }
                    guard negative <= 1 else { return nil }
                    func solve(_ b: [Double]) -> [Double] {
                        var b = b
                        var x = [Double](repeating: 0, count: n)
                        b.withUnsafeMutableBufferPointer { b in
                            x.withUnsafeMutableBufferPointer { x in
                                SparseSolve(factor, DenseVector_Double(count: Int32(n), data: b.baseAddress!),
                                            DenseVector_Double(count: Int32(n), data: x.baseAddress!))
                            }
                        }
                        return x
                    }
                    let w = solve(u)
                    let denominator = 1 + alpha * dot(u, w)
                    guard negative == 0 ? denominator > 0 : denominator < 0 else { return nil }
                    var results: [[Double]] = []
                    for b in rhs {
                        guard !Task.isCancelled else { return nil }
                        let y = solve(b)
                        let scale = alpha * dot(u, y) / denominator
                        let result = zip(y, w).map { $0 - scale * $1 }
                        guard result.allSatisfy(\.isFinite) else { return nil }
                        results.append(result)
                    }
                    return results
                }
            }
        }
    }

    private func norm(_ values: [Double]) -> Double { values.reduce(0) { $0 + $1 * $1 }.squareRoot() }
    private func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }

    #if BALLOONBOX_OFFSCREEN
    /// Relative errors of the analytic gradients and Hessians against central differences along `direction`.
    func derivativeErrors(at x: [SIMD3<Double>], direction: [Double]) -> (energy: Double, volume: Double,
                                                                         hessian: Double, volumeHessian: Double)? {
        // The Hessians' differences of gradients take a short step; the energy's and volume's, sums over every
        // triangle that cancel to a small difference, a wider one, which keeps their rounding (about √n·ε of the
        // total) well under the check's tolerance (at 1e-7 it read 3e-6 to 2e-4 by direction).
        let step = 1e-7, wide = 1e-5
        guard let centre = assemble(x), let plus = assemble(applying(direction, factor: step, to: x)),
              let minus = assemble(applying(direction, factor: -step, to: x)),
              let farPlus = assemble(applying(direction, factor: wide, to: x)),
              let farMinus = assemble(applying(direction, factor: -wide, to: x)) else { return nil }
        func relative(_ a: Double, _ b: Double) -> Double { abs(a - b) / Swift.max(abs(a), abs(b), 1e-30) }
        func product(_ values: [Double]) -> [Double] {
            var y = [Double](repeating: 0, count: unknownCount)
            for column in 0..<unknownCount {
                for slot in columnStarts[column]..<columnStarts[column + 1] {
                    let row = Int(rowIndices[slot])
                    y[row] += values[slot] * direction[column]
                    if row != column { y[column] += values[slot] * direction[row] }
                }
            }
            return y
        }
        func vectorError(_ analytic: [Double], _ numeric: [Double]) -> Double {
            norm(zip(analytic, numeric).map { $0 - $1 }) / Swift.max(norm(analytic), norm(numeric), 1e-30)
        }
        let numericHessian = zip(plus.gradient, minus.gradient).map { ($0 - $1) / (2 * step) }
        let numericVolumeHessian = zip(plus.volumeGradient, minus.volumeGradient).map { ($0 - $1) / (2 * step) }
        return (relative(dot(centre.gradient, direction), (farPlus.energy - farMinus.energy) / (2 * wide)),
                relative(dot(centre.volumeGradient, direction), (farPlus.volume - farMinus.volume) / (2 * wide)),
                vectorError(product(centre.hessian), numericHessian),
                vectorError(product(centre.volumeHessian), numericVolumeHessian))
    }
    #endif
}
