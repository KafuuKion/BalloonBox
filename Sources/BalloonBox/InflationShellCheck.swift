#if BALLOONBOX_OFFSCREEN
import Foundation
import simd

/// `--offscreen-shell-check`: the 3D membrane (BX-43) against the axisymmetric Round v11 model it must
/// reproduce. The fitted Round meridian is revolved into rings of triangles with the same stiffness
/// along it. First both models solve the same gas from the same shape, which must give the same
/// equilibrium; then each follows the gas on its own from P to MAX, as a balloon being pumped would.
enum InflationShellCheck {
    static func run(round url: URL, output: URL) throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let source = try RoundOpenSource.load(from: url)
        let model = try RoundOpenInflation(source: source)
        let membrane = model.membrane
        let segments = 48
        let shell = revolved(membrane, segments: segments)
        var lines = ["# 3D membrane check against the axisymmetric Round v11", "",
                     "- \(shell.rest.count) nodes, \(shell.triangles.count) triangles, \(shell.unknownCount) unknowns; " +
                     "\(segments) segments around, \(membrane.elementCount) along the meridian"]
        var failures: [String] = []

        // Derivatives against central differences, at the rest shape stretched by a smooth bulge.
        var bent = shell.rest
        for i in bent.indices where !shell.fixed[i] {
            let p = bent[i]
            bent[i] = p * (1.3 + 0.1 * sin(7 * p.z)) + SIMD3(0.002 * sin(40 * p.y), 0.002 * cos(31 * p.x), 0)
        }
        var generator = SystemRandomNumberGenerator()
        let direction = (0..<shell.unknownCount).map { _ in Double.random(in: -1...1, using: &generator) * 1e-3 }
        if let errors = shell.derivativeErrors(at: bent, direction: direction) {
            lines.append(String(format: "- derivatives against central differences: energy %.1e, volume %.1e, Hessian %.1e, volume Hessian %.1e",
                                errors.energy, errors.volume, errors.hessian, errors.volumeHessian))
            if max(errors.energy, errors.volume, errors.hessian, errors.volumeHessian) > 1e-4 { failures.append("derivatives") }
        } else {
            failures.append("derivative state invalid")
        }

        func compare(_ positions: [SIMD3<Double>], _ state: InflationMembrane.State) -> (worst: Double, asymmetry: Double) {
            var worst = 0.0, asymmetry = 0.0
            for j in 1..<membrane.nodeCount {
                let ring = j == membrane.nodeCount - 1 ? [shell.rest.count - 1] : (0..<segments).map { j * segments + $0 }
                var radii: [Double] = []
                for node in ring {
                    let p = positions[node]
                    radii.append(hypot(p.x, p.y))
                    worst = max(worst, hypot(radii.last! - state.r[j], p.z - state.z[j]))
                }
                asymmetry = max(asymmetry, radii.max()! - radii.min()!)
            }
            // The pole has no ring; its distance from the axis is the asymmetry there.
            let pole = positions[shell.rest.count - 1]
            return (worst, max(asymmetry, 2 * hypot(pole.x, pole.y)))
        }
        // Paths continue from equilibria, so each step starts from the branch's tangent.
        typealias Meridian = InflationMembrane.Equilibrium
        func height(_ state: InflationMembrane.State) -> Double { state.z.max()! - state.z.min()! }
        func height(_ positions: [SIMD3<Double>]) -> Double {
            positions.reduce(0) { Swift.max($0, $1.z) } - positions.reduce(0) { Swift.min($0, $1.z) }
        }
        let solve: (Double, Meridian) -> Meridian? = { membrane.equilibrium(freeAir: $0, from: $1) }
        let move: (Meridian, Meridian) -> Double = { a, b in
            zip(zip(a.state.r, a.state.z), zip(b.state.r, b.state.z)).map { hypot($0.0 - $1.0, $0.1 - $1.1) }.max()!
        }
        let restMeridian = Meridian(state: membrane.rest, pressure: 0, volume: membrane.volume(membrane.rest))

        // Same gas, same start: each target's axisymmetric equilibrium revolved is where the 3D solve begins.
        let puffed = model.endpointAir[.puffed]! * (1 + 1e-6)
        let targets: [(String, Double)] = [("peak", 0.2e-3), ("", 1e-3), ("", 3e-3), ("Normal", model.endpointAir[.normal]!),
                                           ("", 25e-3), ("99 % of MAX", 0.99 * model.endpointAir[.max]!)]
        lines += ["", "## Same gas from the same shape", "",
                  "| gas (L) | axisymmetric p (Pa) / V (L) | 3D p (Pa) / V (L) | worst node off the meridian (mm) | ring asymmetry (mm) | 3D solve (s) |",
                  "|---|---|---|---|---|---|"]
        var axisymmetric = restMeridian
        var air = puffed
        var record = PathRecord()
        for (name, target) in targets {
            guard let reached = follow(axisymmetric, air: &air, to: target, jump: { 0.06 * height($0.state) + 0.001 },
                                       solve: solve, move: move, record: &record) else {
                failures.append(String(format: "axisymmetric model has no equilibrium near %.3f L", air * 1000))
                break
            }
            axisymmetric = reached
            let started = Date()
            guard let spatial = shell.equilibrium(freeAir: air, from: revolvedPositions(reached.state, segments: segments)) else {
                failures.append(String(format: "no 3D equilibrium at %.3f L", air * 1000))
                continue
            }
            let seconds = Date().timeIntervalSince(started)
            let (worst, asymmetry) = compare(spatial.positions, reached.state)
            lines.append(String(format: "| %@ %.3f | %.0f / %.3f | %.0f / %.3f | %.2f | %.2f | %.2f |", name, air * 1000,
                                reached.pressure, reached.volume * 1000, spatial.pressure, spatial.volume * 1000,
                                worst * 1000, asymmetry * 1000, seconds))
            if worst > 0.005 * height(reached.state) + 0.002 { failures.append(String(format: "%.3f L departs from the meridian", air * 1000)) }
            if asymmetry > 0.0005 { failures.append(String(format: "%.3f L loses symmetry", air * 1000)) }
        }

        // Each model on its own from P to past MAX, as a pump would. A step whose shape moves too far is
        // halved; one that still moves far at the smallest step is a snap, where the balloon jumps to
        // another branch. Round v11's neck snaps within a fraction of a percent of MAX's gas.
        let maxAir = model.endpointAir[.max]!
        lines += ["", "## Each model pumped from P to 102 % of MAX on its own", ""]
        var axisymmetricRecord = PathRecord()
        var axisymmetricStops: [Meridian] = []
        air = puffed
        var meridian: Meridian? = restMeridian
        for target in [0.99 * maxAir, 1.02 * maxAir] {
            meridian = meridian.flatMap { follow($0, air: &air, to: target, smallest: 0.001, jump: { 0.06 * height($0.state) + 0.001 },
                                                 solve: solve, move: move, record: &axisymmetricRecord) }
            if let meridian { axisymmetricStops.append(meridian) }
        }
        var shellRecord = PathRecord()
        var shellStops: [InflationShell.Equilibrium] = []
        var worstAsymmetry = (0.0, 0.0)
        air = puffed
        let started = Date()
        var spatial: InflationShell.Equilibrium? = InflationShell.Equilibrium(positions: shell.rest, pressure: 0, volume: shell.volume(shell.rest))
        for target in [0.99 * maxAir, 1.02 * maxAir] {
            spatial = spatial.flatMap {
                follow($0, air: &air, to: target, smallest: 0.001, jump: { 0.06 * height($0.positions) + 0.001 },
                       solve: { shell.equilibrium(freeAir: $0, from: $1) },
                       move: { a, b in zip(a.positions, b.positions).map { simd_distance($0, $1) }.max()! },
                       record: &shellRecord) { air, reached in
                    let x = reached.positions
                    var asymmetry = 0.0
                    for j in 1..<(membrane.nodeCount - 1) {
                        let radii = (0..<segments).map { k -> Double in hypot(x[j * segments + k].x, x[j * segments + k].y) }
                        asymmetry = Swift.max(asymmetry, radii.max()! - radii.min()!)
                    }
                    asymmetry = Swift.max(asymmetry, 2 * hypot(x.last!.x, x.last!.y))
                    if asymmetry > worstAsymmetry.1 { worstAsymmetry = (air, asymmetry) }
                }
            }
            if let spatial { shellStops.append(spatial) }
        }
        let seconds = Date().timeIntervalSince(started)
        func snaps(_ record: PathRecord) -> String {
            record.snaps.isEmpty ? "none" : record.snaps.map { String(format: "%.3f L (%.0f mm)", $0.air * 1000, $0.move * 1000) }.joined(separator: ", ")
        }
        lines += [String(format: "- MAX holds %.3f L", maxAir * 1000),
                  "- axisymmetric: \(axisymmetricRecord.steps) steps; snaps at \(snaps(axisymmetricRecord))",
                  String(format: "- 3D: %d steps in %.1f s; snaps at %@", shellRecord.steps, seconds, snaps(shellRecord)),
                  String(format: "- 3D ring asymmetry along the way: largest %.2f mm, at %.3f L", worstAsymmetry.1 * 1000, worstAsymmetry.0 * 1000)]
        if axisymmetricStops.count == 2, shellStops.count == 2 {
            for (name, (a, b)) in zip(["99 % of MAX", "102 % of MAX"], zip(axisymmetricStops, shellStops)) {
                let (worst, _) = compare(b.positions, a.state)
                lines.append(String(format: "- at %@ the two paths end %.2f mm apart", name, worst * 1000))
                if worst > 0.005 * height(a.state) + 0.002 { failures.append("the pumped models part at \(name)") }
            }
        } else {
            failures.append("a model did not get past MAX on its own")
        }
        let paired = axisymmetricRecord.snaps.count == shellRecord.snaps.count &&
            zip(axisymmetricRecord.snaps, shellRecord.snaps).allSatisfy { abs(log($0.air / $1.air)) < 0.01 }
        if !paired { failures.append("the models snap at different gas") }
        if worstAsymmetry.1 > 0.001 { failures.append("the pumped 3D balloon loses symmetry") }

        lines += ["", failures.isEmpty ? "Result: pass" : "Result: FAIL — " + failures.joined(separator: "; ")]
        try (lines.joined(separator: "\n") + "\n").write(to: output.appending(path: "shell-check.md"), atomically: true, encoding: .utf8)
        print(lines.joined(separator: "\n"))
        guard failures.isEmpty else { throw PhotoCheckError("3D membrane check failed") }
    }

    struct PathRecord {
        var steps = 0
        var snaps: [(air: Double, move: Double)] = []
    }

    /// Follows the gas from `start` (an equilibrium at `air`) up to `target` in steps even in log gas,
    /// halving a step that fails or moves the shape more than `jump`; at the smallest step a jump is a snap.
    static func follow<State>(_ start: State, air: inout Double, to target: Double, step: Double = 0.1, smallest: Double = 0.004,
                              jump: (State) -> Double, solve: (Double, State) -> State?, move: (State, State) -> Double,
                              record: inout PathRecord, visit: (Double, State) -> Void = { _, _ in }) -> State? {
        var state = start
        var stride = step
        while air < target * (1 - 1e-12) {
            let next = min(target, air * exp(stride))
            guard let reached = solve(next, state) else {
                guard stride > smallest else { return nil }
                stride /= 2
                continue
            }
            let moved = move(state, reached)
            if moved > jump(state) {
                if stride > smallest {
                    stride /= 2
                    continue
                }
                record.snaps.append((next, moved))
            }
            state = reached
            air = next
            record.steps += 1
            visit(air, reached)
            stride = min(step, stride * 2)
        }
        return state
    }

    /// The meridian turned about Z: ring j takes nodes j·segments ..< (j + 1)·segments; ring 0 is the
    /// fixed attachment, the last node the pole.
    static func revolved(_ membrane: InflationMembrane, segments: Int) -> InflationShell {
        let rings = membrane.nodeCount - 1
        let rest = revolvedPositions(membrane.rest, segments: segments)
        let fixed = rest.indices.map { $0 < segments }
        let pole = Int32(rest.count - 1)
        var triangles: [SIMD3<Int32>] = []
        var stiffness: [Double] = []
        func node(_ j: Int, _ k: Int) -> Int32 { Int32(j * segments + (k % segments)) }
        for j in 0..<rings {
            for k in 0..<segments {
                if j < rings - 1 {
                    triangles += [[node(j, k), node(j, k + 1), node(j + 1, k)], [node(j, k + 1), node(j + 1, k + 1), node(j + 1, k)]]
                    stiffness += [membrane.stiffness[j], membrane.stiffness[j]]
                } else {
                    triangles.append([node(j, k), node(j, k + 1), pole])
                    stiffness.append(membrane.stiffness[j])
                }
            }
        }
        return InflationShell(rest: rest, triangles: triangles, fixed: fixed, capCentre: [0, 0, membrane.restZ[0]],
                              stiffness: stiffness, limit: membrane.material.limit)
    }

    static func revolvedPositions(_ state: InflationMembrane.State, segments: Int) -> [SIMD3<Double>] {
        var positions: [SIMD3<Double>] = []
        for j in 0..<(state.r.count - 1) {
            for k in 0..<segments {
                let angle = 2 * Double.pi * Double(k) / Double(segments)
                positions.append([state.r[j] * cos(angle), state.r[j] * sin(angle), state.z[j]])
            }
        }
        positions.append([0, 0, state.z.last!])
        return positions
    }
}
#endif
