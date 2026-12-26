import Foundation
import simd

/// Fits a 3D membrane's stiffness to approved shapes (BX-43), as `RoundOpenInflation` fits Round's along its
/// meridian. Log-stiffness is a smooth field: normalized Gaussians of geodesic distance around centres spread
/// by farthest-point sampling, plus Gent's limit. For each approved endpoint the membrane is solved at that
/// endpoint's volume; Levenberg–Marquardt moves the parameters to bring every node onto the approved surface
/// along its normal. The derivatives come from the equilibrium's own Hessian at fixed volume, so each iteration
/// solves the membrane only for its trial steps.
enum ShellOpenFit {
    struct Target: Sendable {
        let surface: TriangleTree
        /// Gas volume the approved shape holds, cubic metres.
        let volume: Double
        /// Largest side of the approved shape, which scales its residuals.
        let scale: Double
        /// Gauge pressure above which the fit is penalized, pascals. The approved shapes say nothing of pressure;
        /// without a ceiling the fit can lock the material and buy shape with absurd pressure.
        var pressureCeiling = ShellOpenFit.pressureScale
    }

    struct Result: Sendable {
        var stiffness: [Double]
        var limit: Double
        /// One stable equilibrium per target, at its volume.
        var equilibria: [InflationShell.Equilibrium]
        /// Per target, the distance from each free node to the approved surface along its normal, metres.
        var distances: [[Double]]
        var iterations: Int
    }

    enum FitError: LocalizedError {
        case noEquilibrium
        var errorDescription: String? { "无法从交接的端点求得三维膜的充气平衡。" }
    }

    static let smoothness = 0.05
    /// Weight of one e-fold of pressure above a target's ceiling.
    static let pressureWeight = 2.0
    static let pressureScale = 20_000.0

    /// Geometry alone does not determine a material. Both initial fits
    /// should pay the same cost for matching an endpoint by locking it.
    /// This is a soft residual, never a bound on the pump or live pressure.
    static func pressureResidual(_ pressure: Double, scale: Double = pressureScale) -> Double {
        pressureWeight * Swift.max(0, Foundation.log(Swift.max(pressure, 1) / scale))
    }

    /// The field's parameters: log-stiffness weights at the centres and log of Gent's limit.
    private struct Parameters {
        var theta: [Double]
        var logLimit: Double
    }

    /// `progress` hears the number of each finished iteration.
    static func fit(_ base: InflationShell, targets: [Target], centres centreCount: Int, iterations: Int,
                    log: ((String) -> Void)? = nil, progress: ((Int) -> Void)? = nil) throws -> Result {
        let field = try Field(base, centres: centreCount)
        let referenceStiffness = base.stiffness
        func shell(_ q: Parameters) -> InflationShell {
            var s = base
            for t in s.stiffness.indices {
                var exponent = 0.0
                for k in 0..<centreCount { exponent += q.theta[k] * field.weights[k][t] }
                s.stiffness[t] = referenceStiffness[t] * Foundation.exp(exponent)
            }
            s.limit = Foundation.exp(q.logLimit)
            return s
        }
        let free = base.rest.indices.filter { !base.fixed[$0] }
        var pumps = 0, tries = 0

        func pump(_ s: InflationShell) throws -> [InflationShell.Equilibrium]? {
            var current = InflationShell.Equilibrium(positions: s.rest, pressure: 0, volume: s.volume(s.rest))
            var air = current.volume * (1 + 1e-6)
            var result: [InflationShell.Equilibrium] = []
            for target in targets {
                var step = 0.1
                while current.volume < target.volume {
                    try Task.checkCancellation()
                    let next = air * Foundation.exp(step)
                    guard let found = s.equilibrium(freeAir: next, from: current) else {
                        try Task.checkCancellation()
                        step /= 2
                        if step < 1e-3 { return nil }
                        continue
                    }
                    if found.volume > 1.05 * target.volume && step > 0.01 { step /= 2; continue }
                    // Locked short of the target: more gas only raises the pressure.
                    guard found.pressure < InflationShell.atmosphere else { return nil }
                    current = found
                    air = next
                    step = Swift.min(0.1, step * 2)
                }
                guard let held = s.equilibrium(volume: target.volume, from: current) else {
                    try Task.checkCancellation()
                    return nil
                }
                current = held
                air = held.volume * (1 + held.pressure / InflationShell.atmosphere)
                result.append(held)
            }
            return result
        }

        struct Evaluation {
            var residuals: [Double]
            var hits: [[TriangleTree.Hit]]
            var distances: [[Double]]
        }
        func evaluate(_ q: Parameters, _ solved: [InflationShell.Equilibrium]) throws -> Evaluation {
            var residuals: [Double] = [], hits: [[TriangleTree.Hit]] = [], distances: [[Double]] = []
            for (e, target) in targets.enumerated() {
                let x = solved[e].positions
                let normals = vertexNormals(x, base.triangles)
                var h: [TriangleTree.Hit] = [], d: [Double] = []
                h.reserveCapacity(free.count)
                for (index, i) in free.enumerated() {
                    if index.isMultiple(of: 256) { try Task.checkCancellation() }
                    let hit = target.surface.closest(to: x[i])
                    let r = simd_dot(surfaceNormal(target.surface, hit.triangle, facing: normals[i]), x[i] - hit.point)
                    h.append(hit)
                    d.append(abs(r))
                    residuals.append(r / target.scale)
                }
                hits.append(h)
                distances.append(d)
            }
            for (a, b) in field.neighbours { residuals.append(smoothness * (q.theta[a] - q.theta[b])) }
            residuals.append(q.theta.reduce(0, +) / Double(centreCount))
            for (e, target) in targets.enumerated() {
                residuals.append(pressureResidual(solved[e].pressure, scale: target.pressureCeiling))
            }
            return Evaluation(residuals: residuals, hits: hits, distances: distances)
        }

        /// Columns of d(residual)/d(parameter), and per target the fixed-volume move of the nodes per parameter.
        func jacobian(_ s: InflationShell, _ solved: [InflationShell.Equilibrium], _ ev: Evaluation)
            throws -> (columns: [[Double]], moves: [[[Double]]])? {
            let count = centreCount + 1
            var columns = [[Double]](repeating: [], count: count)
            var allMoves: [[[Double]]] = []
            var pressureRows: [[Double]] = []
            for (e, target) in targets.enumerated() {
                let x = solved[e].positions
                var changes: [[Double]] = []
                for k in 0..<centreCount {
                    try Task.checkCancellation()
                    var scaled = s
                    scaled.stiffness = zip(s.stiffness, field.weights[k]).map { $0 * $1 }
                    guard let g = scaled.gradients(x) else { return nil }
                    changes.append(g.elastic)
                }
                var up = s, down = s
                up.limit = s.limit * Foundation.exp(1e-4)
                down.limit = s.limit * Foundation.exp(-1e-4)
                guard let high = up.gradients(x)?.elastic, let low = down.gradients(x)?.elastic,
                      let (moves, pressures) = s.responseHoldingVolume(at: solved[e], to: changes + [zip(high, low).map { ($0 - $1) / 2e-4 }])
                else { return nil }
                allMoves.append(moves)
                pressureRows.append(solved[e].pressure > target.pressureCeiling ? pressures.map { pressureWeight * $0 / solved[e].pressure }
                                                                                  : [Double](repeating: 0, count: count))
                let normals = vertexNormals(x, base.triangles)
                let perNode = moves.map { s.displacements($0) }
                for (row, i) in free.enumerated() {
                    let n = surfaceNormal(target.surface, ev.hits[e][row].triangle, facing: normals[i])
                    for c in 0..<count { columns[c].append(simd_dot(n, perNode[c][i]) / target.scale) }
                }
            }
            for (a, b) in field.neighbours {
                for c in 0..<count { columns[c].append(c == a ? smoothness : (c == b ? -smoothness : 0)) }
            }
            for c in 0..<count { columns[c].append(c < centreCount ? 1.0 / Double(centreCount) : 0) }
            for row in pressureRows { for c in 0..<count { columns[c].append(row[c]) } }
            return (columns, allMoves)
        }

        /// Trial parameters solved from the current ones: from the first-order fixed-volume prediction, then
        /// through halfway parameters, and last by pumping again from rest.
        func continued(from q: Parameters, _ solved: [InflationShell.Equilibrium], to trial: Parameters,
                       moves: [[[Double]]]?, depth: Int = 0) throws -> [InflationShell.Equilibrium]? {
            try Task.checkCancellation()
            let s = shell(trial)
            let delta = zip(trial.theta, q.theta).map { $0 - $1 } + [trial.logLimit - q.logLimit]
            var result: [InflationShell.Equilibrium] = []
            for (e, target) in targets.enumerated() {
                var guess = solved[e]
                if let moves, moves[e].count == delta.count {
                    var combined = [Double](repeating: 0, count: moves[e][0].count)
                    for (k, d) in delta.enumerated() where d != 0 {
                        for i in combined.indices { combined[i] += d * moves[e][k][i] }
                    }
                    guess.positions = zip(guess.positions, s.displacements(combined)).map { $0 + $1 }
                }
                guard let found = s.equilibrium(volume: target.volume, from: guess, iterations: 80) ??
                        (moves != nil ? s.equilibrium(volume: target.volume, from: solved[e], iterations: 80) : nil) else { break }
                result.append(found)
            }
            if result.count == targets.count { return result }
            if depth < 2 {
                var half = q
                half.theta = zip(q.theta, trial.theta).map { ($0 + $1) / 2 }
                half.logLimit = (q.logLimit + trial.logLimit) / 2
                if let middle = try continued(from: q, solved, to: half, moves: nil, depth: depth + 1),
                   let end = try continued(from: half, middle, to: trial, moves: nil, depth: depth + 1) { return end }
            }
            if depth == 0 { pumps += 1; return try pump(s) }
            return nil
        }

        var q = Parameters(theta: [Double](repeating: 0, count: centreCount), logLimit: Foundation.log(base.limit))
        progress?(0)
        guard var solved = try pump(shell(q)) else { throw FitError.noEquilibrium }
        var ev = try evaluate(q, solved)
        var cost = ev.residuals.reduce(0) { $0 + $1 * $1 }
        log?(String(format: "start: cost %.4e", cost))
        var damping = 1e-2
        var done = 0
        // Iterations in a row that each gained under 0.1%. Near the optimum LM steps keep failing and fall back to
        // pumping from rest (Treble: 0.03% for ten minutes), so two such iterations end the fit.
        var slow = 0
        for iteration in 0..<iterations {
            try Task.checkCancellation()
            let s = shell(q)
            guard let (columns, moves) = try jacobian(s, solved, ev) else { break }
            let count = columns.count
            var normal = [[Double]](repeating: [Double](repeating: 0, count: count), count: count)
            var rhs = [Double](repeating: 0, count: count)
            for a in 0..<count {
                rhs[a] = -dot(columns[a], ev.residuals)
                for b in a..<count { normal[a][b] = dot(columns[a], columns[b]); normal[b][a] = normal[a][b] }
            }
            var improved = false
            let before = cost
            let started = Date()
            (pumps, tries) = (0, 0)
            while damping < 1e6 {
                try Task.checkCancellation()
                var m = normal
                for a in 0..<count { m[a][a] = m[a][a] * (1 + damping) + 1e-12 }
                guard let step = solveDense(m, rhs) else { damping *= 10; continue }
                var trial = q
                for k in 0..<centreCount { trial.theta[k] += Swift.max(-0.5, Swift.min(0.5, step[k])) }
                trial.logLimit += Swift.max(-0.5, Swift.min(0.5, step[centreCount]))
                tries += 1
                if let trialSolved = try continued(from: q, solved, to: trial, moves: moves) {
                    let trialEv = try evaluate(trial, trialSolved)
                    let trialCost = trialEv.residuals.reduce(0) { $0 + $1 * $1 }
                    if trialCost < cost {
                        (q, solved, ev, cost) = (trial, trialSolved, trialEv, trialCost)
                        damping = Swift.max(damping / 3, 1e-6)
                        improved = true
                        break
                    }
                }
                damping *= 10
            }
            done = iteration + 1
            progress?(done)
            log?(String(format: "iteration %d: cost %.4e, limit %.0f, pressures %@ kPa, %d trials, %d pumps, %.1f s", iteration, cost,
                        Foundation.exp(q.logLimit), solved.map { String(format: "%.2f", $0.pressure / 1000) }.joined(separator: "/"),
                        tries, pumps, Date().timeIntervalSince(started)))
            guard improved else { break }
            slow = before - cost < 1e-3 * before ? slow + 1 : 0
            if slow == 2 { break }
        }
        try Task.checkCancellation()
        let s = shell(q)
        return Result(stiffness: s.stiffness, limit: s.limit, equilibria: solved, distances: ev.distances, iterations: done)
    }

    // MARK: The stiffness field

    /// Centres spread evenly over the rest surface by geodesic distance along its edges, and each triangle's
    /// normalized Gaussian weights on them.
    private struct Field {
        var weights: [[Double]]
        /// Pairs of centres closer than 2.2 spacings, which the fit keeps alike.
        var neighbours: [(Int, Int)]

        init(_ shell: InflationShell, centres count: Int) throws {
            let rest = shell.rest, triangles = shell.triangles
            var adjacency = [[(Int, Double)]](repeating: [], count: rest.count)
            var seen = Set<SIMD2<Int32>>()
            var area = 0.0
            for t in triangles {
                area += simd_length(simd_cross(rest[Int(t.y)] - rest[Int(t.x)], rest[Int(t.z)] - rest[Int(t.x)])) / 2
                for k in 0..<3 {
                    let a = t[k], b = t[(k + 1) % 3]
                    guard seen.insert(a < b ? [a, b] : [b, a]).inserted else { continue }
                    let d = simd_distance(rest[Int(a)], rest[Int(b)])
                    adjacency[Int(a)].append((Int(b), d))
                    adjacency[Int(b)].append((Int(a), d))
                }
            }
            func distances(from source: Int) -> [Double] {
                var result = [Double](repeating: .infinity, count: rest.count)
                result[source] = 0
                var heap = [(Double, Int)]()
                heap.append((0, source))
                while let top = heap.first {
                    let last = heap.removeLast()
                    if !heap.isEmpty {
                        heap[0] = last
                        var i = 0
                        while true {
                            let l = 2 * i + 1, r = l + 1
                            var m = i
                            if l < heap.count && heap[l].0 < heap[m].0 { m = l }
                            if r < heap.count && heap[r].0 < heap[m].0 { m = r }
                            if m == i { break }
                            heap.swapAt(i, m)
                            i = m
                        }
                    }
                    let (d, u) = top
                    guard d <= result[u] else { continue }
                    for (v, w) in adjacency[u] where d + w < result[v] {
                        result[v] = d + w
                        heap.append((d + w, v))
                        var c = heap.count - 1
                        while c > 0 && heap[c].0 < heap[(c - 1) / 2].0 { heap.swapAt(c, (c - 1) / 2); c = (c - 1) / 2 }
                    }
                }
                return result
            }
            // The first centre sits at the mouth; each next one is the node farthest from all before it.
            var centres = [shell.fixed.firstIndex(of: true) ?? 0]
            var fields = [distances(from: centres[0])]
            var nearest = fields[0]
            while centres.count < count {
                try Task.checkCancellation()
                let next = nearest.indices.max { nearest[$0] < nearest[$1] }!
                centres.append(next)
                fields.append(distances(from: next))
                nearest = zip(nearest, fields.last!).map { Swift.min($0, $1) }
            }
            let sigma = (area / Double(count)).squareRoot()
            weights = [[Double]](repeating: [Double](repeating: 0, count: triangles.count), count: count)
            for (index, t) in triangles.enumerated() {
                var raw = (0..<count).map { k -> Double in
                    let d = (fields[k][Int(t.x)] + fields[k][Int(t.y)] + fields[k][Int(t.z)]) / 3 / sigma
                    return Foundation.exp(-d * d)
                }
                let total = raw.reduce(0, +)
                raw = raw.map { $0 / Swift.max(total, 1e-300) }
                for k in 0..<count { weights[k][index] = raw[k] }
            }
            neighbours = []
            for a in 0..<count {
                for b in (a + 1)..<count where fields[a][centres[b]] < 2.2 * sigma { neighbours.append((a, b)) }
            }
        }
    }

    // MARK: Helpers

    static func vertexNormals(_ x: [SIMD3<Double>], _ triangles: [SIMD3<Int32>]) -> [SIMD3<Double>] {
        var n = [SIMD3<Double>](repeating: .zero, count: x.count)
        for t in triangles {
            let c = simd_cross(x[Int(t.y)] - x[Int(t.x)], x[Int(t.z)] - x[Int(t.x)])
            for k in 0..<3 { n[Int(t[k])] += c }
        }
        return n.map { simd_length_squared($0) > 0 ? simd_normalize($0) : $0 }
    }

    /// The approved surface's unit normal at a triangle, turned to agree with `facing`.
    private static func surfaceNormal(_ surface: TriangleTree, _ triangle: Int, facing: SIMD3<Double>) -> SIMD3<Double> {
        guard triangle >= 0 else { return facing }
        let t = surface.triangles[triangle], v = surface.vertices
        let n = simd_cross(v[Int(t.y)] - v[Int(t.x)], v[Int(t.z)] - v[Int(t.x)])
        guard simd_length_squared(n) > 0 else { return facing }
        let unit = simd_normalize(n)
        return simd_dot(unit, facing) < 0 ? -unit : unit
    }

    private static func dot(_ a: [Double], _ b: [Double]) -> Double {
        var total = 0.0
        for i in a.indices { total += a[i] * b[i] }
        return total
    }

    private static func solveDense(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        var m = matrix, x = rhs
        let n = rhs.count
        for k in 0..<n {
            var pivot = k
            for i in k..<n where abs(m[i][k]) > abs(m[pivot][k]) { pivot = i }
            guard abs(m[pivot][k]) > 1e-300 else { return nil }
            m.swapAt(k, pivot)
            x.swapAt(k, pivot)
            for i in (k + 1)..<n {
                let f = m[i][k] / m[k][k]
                guard f != 0 else { continue }
                for j in k..<n { m[i][j] -= f * m[k][j] }
                x[i] -= f * x[k]
            }
        }
        for k in stride(from: n - 1, through: 0, by: -1) {
            var sum = x[k]
            for j in (k + 1)..<n { sum -= m[k][j] * x[j] }
            x[k] = sum / m[k][k]
        }
        return x
    }
}
