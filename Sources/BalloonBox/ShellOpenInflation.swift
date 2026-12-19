import Foundation
import simd

/// OPEN inflation of a mesh-based balloon (BX-43, Donut first), derived from its four approved endpoints the
/// way `RoundOpenInflation` is from Round's, with the 3D membrane in place of the axisymmetric one.
///
/// Above the puffed endpoint P the balloon is an `InflationShell`: P's outer wall above the bead, coarsened to
/// about 4000 nodes, an incompressible Gent membrane unstressed at P and holding an isothermal gas. Its
/// stiffness is a smooth field fitted once so that the equilibria at the approved Normal and MAX volumes take
/// the approved shapes (`ShellOpenFit`). The equilibria from P to MAX are solved once, in order of gas, into a
/// table that poses interpolate, so the gas can change every frame. The way on from Normal to MAX starts from the
/// fit's own Normal state, which pumping from P may not reach (Treble's snaps to it only past Normal). The display
/// (`ShellOpenDisplay`) is exact at P, Normal and MAX; the bead below the membrane stays as drawn. Below P the
/// membrane is slack, and the shape follows the volume from P to the approved deflated endpoint D.
struct ShellOpenInflation: Sendable {
    typealias Endpoint = RoundOpenSource.Endpoint

    /// Height above the bead's bottom where the membrane starts. Below it the rolled lip is the same in all
    /// four approved Donut states; above it P's neck is a straight tube, and MAX's flares from about 1.6 mm.
    static let cut = 0.00175
    static let proxyNodes = 4000
    static let stiffnessCentres = 24
    static let fitIterations = 40
    static let subdivisionLevels = 2
    /// Most the gas changes, in log, between two table samples.
    static let tableStep = 0.05

    struct Fit: Sendable {
        var limit: Double
        var iterations: Int
        /// Distances from the fitted nodes to the approved Normal and MAX surfaces, metres, sorted.
        var normalDistances: [Double]
        var maxDistances: [Double]
    }

    struct Pose: Sendable {
        /// Gas held, in cubic metres at atmospheric pressure.
        var freeAir: Double
        var volume: Double
        /// Gauge pressure in pascals; zero while slack.
        var pressure: Double
        /// 0 at P to 1 at D while slack.
        var collapse: Double
        /// The table samples around the gas and the share of the upper one; nil while slack.
        fileprivate var span: (lower: Int, upper: Int, share: Double)?
    }

    private struct Sample: Sendable {
        var air: Double
        var volume: Double
        var pressure: Double
        var positions: [SIMD3<Double>]
    }

    let family: ShellOpenSource.Family
    let shell: InflationShell
    let fit: Fit
    /// Gas held at each approved endpoint, in cubic metres at atmospheric pressure.
    private(set) var endpointAir: [Endpoint: Double]
    /// Taut equilibria from P to MAX in order of gas.
    private let samples: [Sample]
    /// The table's sample at Normal's gas reached from P; when the fit's Normal state differs, it follows at the same gas.
    private let normalIndex: Int
    private let display: ShellOpenDisplay
    /// Volume of the slack shape at evenly spaced collapse fractions, P (0) to D (1).
    private let collapseVolumes: [Double]
    /// The mouth's open area inside the neck, square metres.
    let mouthArea: Double

    enum BuildError: LocalizedError {
        case unsupported(String), walls(String), noEquilibrium(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let detail): "暂不支持此气球：\(detail)。"
            case .walls(let detail): "无法从交接网格分出气球内外壁：\(detail)。"
            case .noEquilibrium(let detail): "无法求得三维膜的充气平衡：\(detail)。"
            }
        }
    }

    /// `progress` hears each stage of the derivation, in words for the person waiting.
    init(source: ShellOpenSource, log: ((String) -> Void)? = nil, cancellation: OpenBalloonFitCancellation? = nil,
         progress: ((String) -> Void)? = nil) throws {
        family = source.family
        let start = Date()
        func note(_ text: String) { log?(String(format: "%6.1f s  ", Date().timeIntervalSince(start)) + text) }

        // Walls above the cut, the outer one first, for every endpoint.
        progress?("分离内外壁")
        var outer: [Endpoint: ShellWalls.Wall] = [:]
        var puffedWalls: [ShellWalls.Wall] = []
        for endpoint in Endpoint.allCases {
            try Task.checkCancellation()
            let walls = ShellWalls.walls(of: source.shapes[endpoint]!, above: Self.cut)
            try Task.checkCancellation()
            guard walls.count >= 2 else { throw BuildError.walls("\(ShellOpenSource.stateName(endpoint)) 在气嘴以上只有 \(walls.count) 层壁") }
            outer[endpoint] = walls[0]
            if endpoint == .puffed { puffedWalls = walls }
        }
        try Self.validateVolumes(outer)
        note("walls: " + Endpoint.allCases.map { "\(ShellOpenSource.stateName($0)) \(String(format: "%.4f", outer[$0]!.volume * 1000)) L" }.joined(separator: ", "))
        let surfaces = try outer.mapValues {
            try Task.checkCancellation()
            return TriangleTree(vertices: $0.vertices, triangles: $0.triangles)
        }
        note("trees")

        // The proxy membrane: P's outer wall, even triangles of about `proxyNodes` nodes, its cut loop held.
        let puffed = puffedWalls[0]
        let edge = (2 * puffed.area / (3.0.squareRoot() * Double(Self.proxyNodes))).squareRoot()
        guard edge.isFinite, edge > 0 else { throw BuildError.walls("松弛态的膜面积无效") }
        progress?("准备求解网格")
        let proxy = try SurfaceCoarsener.coarsen(vertices: puffed.vertices, triangles: puffed.triangles, edge: edge,
                                                 onto: surfaces[.puffed]!)
        let boundary = proxy.vertices.indices.filter { proxy.boundary[$0] }
        guard boundary.count >= 3, boundary.count < proxy.vertices.count, !proxy.triangles.isEmpty else {
            throw BuildError.walls("松弛态缺少可用的气嘴边界或外壁")
        }
        let mouthCentre = boundary.reduce(SIMD3<Double>.zero) { $0 + proxy.vertices[$1] } / Double(Swift.max(boundary.count, 1))
        // The fit starts from Gent's limit at MAX's even stretch over P: both handoffs' MAX is close to P scaled
        // evenly, so the material locks about there, and from this start the fit stays where it does.
        let stretch = Foundation.cbrt(outer[.max]!.volume / outer[.puffed]!.volume)
        var base = InflationShell(rest: proxy.vertices, triangles: proxy.triangles, fixed: proxy.boundary, capCentre: mouthCentre,
                                  stiffness: [Double](repeating: RoundOpenInflation.referenceStiffness, count: proxy.triangles.count),
                                  limit: 2 * stretch * stretch + 1 / Foundation.pow(stretch, 4) - 3)
        if base.volume(base.rest) < 0 {
            base = InflationShell(rest: proxy.vertices, triangles: proxy.triangles.map { SIMD3($0.x, $0.z, $0.y) },
                                  fixed: proxy.boundary, capCentre: mouthCentre, stiffness: base.stiffness, limit: base.limit)
        }
        // Laplace's law: a region yields at a pressure set by its stiffness over its radius, so a narrow tube (a neck,
        // Treble's upper loop) needs far more than the body. The fit's derivatives see nothing of a region that has not
        // yet inflated, so it starts from stiffness in proportion to each region's inscribed radius on P, every region
        // yielding at about the same pressure, and stiffens or softens from there.
        base.stiffness = try Self.laplaceStiffness(base, surface: surfaces[.puffed]!, cancellation: cancellation)
        note("proxy: \(proxy.vertices.count) nodes, \(proxy.triangles.count) triangles, \(boundary.count) held")

        func scale(_ wall: ShellWalls.Wall) -> Double {
            let low = wall.vertices.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
            let high = wall.vertices.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
            return (high - low).max()
        }
        let targets = [Endpoint.normal, .max].map {
            ShellOpenFit.Target(surface: surfaces[$0]!, volume: outer[$0]!.volume, scale: scale(outer[$0]!))
        }
        progress?("求初始充气形")
        let fitted = try ShellOpenFit.fit(base, targets: targets, centres: Self.stiffnessCentres,
                                          iterations: Self.fitIterations, log: { note($0) },
                                          progress: { progress?($0 == 0 ? "拟合材料，求初始平衡" : "拟合材料，已完成 \($0) 轮") })
        var shell = base
        shell.stiffness = fitted.stiffness
        shell.limit = fitted.limit
        self.shell = shell
        fit = Fit(limit: fitted.limit, iterations: fitted.iterations,
                  normalDistances: fitted.distances[0].sorted(), maxDistances: fitted.distances[1].sorted())
        func air(_ e: InflationShell.Equilibrium) -> Double { e.volume * (1 + e.pressure / InflationShell.atmosphere) }
        let restVolume = shell.volume(shell.rest)

        // The table: pumped from P to Normal's gas, then from the fit's Normal state to MAX's, each sample continued from
        // the one before. Pumping from P can reach Normal on another branch than the fit's (Treble's plain lemon, which
        // snaps to the approved twist only past Normal); starting the rest of the way from the fit's state puts that
        // snap at Normal itself, where the display meets the approved shape from both sides.
        progress?("求充气路径")
        let stops = [air(fitted.equilibria[0]), air(fitted.equilibria[1])]
        var table = [Sample(air: restVolume, volume: restVolume, pressure: 0, positions: shell.rest)]
        var current = InflationShell.Equilibrium(positions: shell.rest, pressure: 0, volume: restVolume)
        var gas = restVolume
        var normalIndex = 0
        for (index, stop) in stops.enumerated() {
            if index == 1 {
                normalIndex = table.count - 1
                let fittedNormal = fitted.equilibria[0]
                let apart = zip(fittedNormal.positions, current.positions).map { simd_distance($0, $1) }.max() ?? 0
                if apart > 1e-3 {
                    note(String(format: "Normal: pumped from P %.1f mm from the fit's state; continuing from the fit's", apart * 1000))
                    current = fittedNormal
                    table.append(Sample(air: gas, volume: fittedNormal.volume, pressure: fittedNormal.pressure,
                                        positions: fittedNormal.positions))
                }
            }
            var step = Self.tableStep
            while gas < stop * (1 - 1e-12) {
                try Task.checkCancellation()
                let next = Swift.min(stop, gas * Foundation.exp(step))
                guard let found = shell.equilibrium(freeAir: next, from: current) else {
                    try Task.checkCancellation()
                    step /= 2
                    if step < 1e-4 { throw BuildError.noEquilibrium(String(format: "%.3f L 处", next * 1000)) }
                    continue
                }
                current = found
                gas = next
                table.append(Sample(air: gas, volume: found.volume, pressure: found.pressure, positions: found.positions))
                step = Swift.min(Self.tableStep, step * 2)
            }
        }
        samples = table
        self.normalIndex = normalIndex
        note("table: \(table.count) samples to \(String(format: "%.2f", gas * 1000)) L")

        endpointAir = [.puffed: restVolume, .normal: stops[0], .max: stops[1]]
        progress?("生成显示网格")
        let drawn = try Self.drawnForm(shell: shell, samples: table, normalIndex: normalIndex, source: source, outer: outer,
                                       surfaces: surfaces, innerPuffed: puffedWalls[1], cancellation: cancellation)
        display = drawn.display
        note("display: \(drawn.display.vertexCount) vertices")
        mouthArea = drawn.mouthArea
        collapseVolumes = drawn.collapseVolumes
        endpointAir[.deflated] = collapseVolumes.last!
        note("slack: D holds \(String(format: "%.4f", collapseVolumes.last! * 1000)) L")
    }

    /// A stored model with its drawn form derived again from the handoff over the stored fit and table: the last,
    /// short stage of the derivation (seconds), for a display derivation that changed while the fit did not.
    init(redrawing s: Snapshot, source: ShellOpenSource, cancellation: OpenBalloonFitCancellation? = nil) throws {
        guard let stored = ShellOpenInflation(snapshot: s), stored.family == source.family else {
            throw BuildError.unsupported("缓存的拟合与交接包不符")
        }
        family = stored.family
        shell = stored.shell
        fit = stored.fit
        samples = stored.samples
        normalIndex = stored.normalIndex
        var outer: [Endpoint: ShellWalls.Wall] = [:]
        var innerPuffed: ShellWalls.Wall?
        for endpoint in Endpoint.allCases {
            try Task.checkCancellation()
            let walls = ShellWalls.walls(of: source.shapes[endpoint]!, above: Self.cut)
            try Task.checkCancellation()
            guard walls.count >= 2 else { throw BuildError.walls("\(ShellOpenSource.stateName(endpoint)) 在气嘴以上只有 \(walls.count) 层壁") }
            outer[endpoint] = walls[0]
            if endpoint == .puffed { innerPuffed = walls[1] }
        }
        try Self.validateVolumes(outer)
        let surfaces = try outer.mapValues {
            try Task.checkCancellation()
            return TriangleTree(vertices: $0.vertices, triangles: $0.triangles)
        }
        let drawn = try Self.drawnForm(shell: shell, samples: samples, normalIndex: normalIndex, source: source, outer: outer,
                                       surfaces: surfaces, innerPuffed: innerPuffed!, cancellation: cancellation)
        display = drawn.display
        mouthArea = drawn.mouthArea
        collapseVolumes = drawn.collapseVolumes
        endpointAir = stored.endpointAir
        endpointAir[.deflated] = collapseVolumes.last!
    }

    private static func validateVolumes(_ outer: [Endpoint: ShellWalls.Wall]) throws {
        let volumes = Endpoint.allCases.map { outer[$0]!.volume }
        guard volumes.allSatisfy({ $0.isFinite && $0 > 0 }),
              zip(volumes, volumes.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw BuildError.unsupported("排空、松弛、正常和最大四态的容积须依次增加，请核对交接包内的网格")
        }
    }

    /// The drawn form over the fitted membrane and its table, the slack table and the mouth.
    private static func drawnForm(shell: InflationShell, samples table: [Sample], normalIndex: Int, source: ShellOpenSource,
                                  outer: [Endpoint: ShellWalls.Wall], surfaces: [Endpoint: TriangleTree],
                                  innerPuffed: ShellWalls.Wall, cancellation: OpenBalloonFitCancellation?) throws
        -> (display: ShellOpenDisplay, collapseVolumes: [Double], mouthArea: Double) {
        let restVolume = table[0].volume
        let lower = table[normalIndex], upper = table[normalIndex + 1 < table.count && table[normalIndex + 1].air == lower.air ? normalIndex + 1 : normalIndex]
        // Normal's registration may start from its own poses or from larger ones on the way to MAX, scaled about the mouth
        // to Normal's size: the physics can squeeze a feature at Normal that the approved shape keeps open.
        var normalStarts = [lower.positions]
        if upper.positions != lower.positions { normalStarts.append(upper.positions) }
        let firstAbove = table.firstIndex { $0.air > lower.air } ?? table.count
        for k in stride(from: firstAbove, to: table.count, by: 2) where table[k].volume < 3 * upper.volume {
            let factor = Foundation.cbrt(upper.volume / table[k].volume)
            normalStarts.append(table[k].positions.enumerated().map { shell.fixed[$0.offset] ? $0.element : $0.element * factor })
        }
        let drawn = try ShellOpenDisplay(shell: shell, source: source, cut: Self.cut, outer: outer, surfaces: surfaces,
                                         innerPuffed: innerPuffed,
                                         lowerVolumes: (restVolume, lower.volume),
                                         upper: (.init(volume: upper.volume, positions: upper.positions),
                                                 .init(volume: table.last!.volume, positions: table.last!.positions)),
                                         between: table[firstAbove..<Swift.max(firstAbove, table.count - 1)].map { .init(volume: $0.volume, positions: $0.positions) },
                                         starts: [.puffed: [shell.rest], .normal: normalStarts, .max: [table.last!.positions]],
                                         levels: Self.subdivisionLevels, cancellation: cancellation)
        // The slack table, scaled so P holds the proxy's rest volume.
        let volumes = try (0...32).map {
            try Task.checkCancellation()
            return drawn.slackVolume(collapse: Double($0) / 32)
        }
        return (drawn, volumes.map { $0 * restVolume / volumes[0] }, Double.pi * drawn.mouthRadius * drawn.mouthRadius)
    }

    /// Reference stiffness per triangle in proportion to the radius of the largest ball inside P that touches it,
    /// relative to the median, smoothed over the membrane and kept within a factor of five.
    private static func laplaceStiffness(_ shell: InflationShell, surface: TriangleTree,
                                         cancellation: OpenBalloonFitCancellation?) throws -> [Double] {
        try Task.checkCancellation()
        let x = shell.rest
        let normals = ShellOpenFit.vertexNormals(x, shell.triangles)
        let low = x.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
        let high = x.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
        let reach = (high - low).max() / 2
        var radius = [Double](repeating: 0, count: x.count)
        radius.withUnsafeMutableBufferPointer { buffer in
            let out = ShellOpenDisplay.Rows(base: buffer.baseAddress!)
            DiagnosticParallel.perform(iterations: 16) { chunk in
                for i in stride(from: chunk, to: x.count, by: 16) {
                    if cancellation?.isCancelled == true { return }
                    // The ball of radius d tangent at the node stays inside while the surface is no nearer its centre.
                    var inside = 0.0, outside = reach
                    for _ in 0..<30 {
                        let d = (inside + outside) / 2
                        let gap = surface.closest(to: x[i] - d * normals[i]).distanceSquared.squareRoot()
                        if gap >= 0.98 * d { inside = d } else { outside = d }
                    }
                    out.base[i] = Swift.max(inside, 1e-4)
                }
            }
        }
        try Task.checkCancellation()
        // Smoothed in log over the membrane's edges, so single nodes do not stand out.
        var neighbours = [[Int]](repeating: [], count: x.count)
        for t in shell.triangles {
            for k in 0..<3 { neighbours[Int(t[k])].append(Int(t[(k + 1) % 3])); neighbours[Int(t[(k + 1) % 3])].append(Int(t[k])) }
        }
        var logRadius = radius.map { Foundation.log($0) }
        for _ in 0..<4 {
            logRadius = logRadius.indices.map { i in
                (logRadius[i] + neighbours[i].reduce(0) { $0 + logRadius[$1] } / Double(Swift.max(neighbours[i].count, 1))) / 2
            }
        }
        let perTriangle = shell.triangles.map { t in (0..<3).reduce(0.0) { $0 + logRadius[Int(t[$1])] } / 3 }
        let median = perTriangle.sorted()[perTriangle.count / 2]
        return zip(shell.stiffness, perTriangle).map { $0 * Foundation.exp(Swift.min(Swift.max($1 - median, -Foundation.log(5)), Foundation.log(5))) }
    }

    // MARK: Snapshots

    /// Everything a derived model holds, as plain arrays, so it can be stored and rebuilt without the fit.
    struct Snapshot: Equatable, Sendable {
        var family: ShellOpenSource.Family
        var rest: [SIMD3<Double>]
        var triangles: [SIMD3<Int32>]
        var fixed: [Bool]
        var capCentre: SIMD3<Double>
        var stiffness: [Double]
        var limit: Double
        var fitIterations: Int
        var normalDistances: [Double]
        var maxDistances: [Double]
        /// D, P, Normal, MAX.
        var endpointAir: [Double]
        var sampleAir: [Double]
        var sampleVolume: [Double]
        var samplePressure: [Double]
        var samplePositions: [[SIMD3<Double>]]
        var collapseVolumes: [Double]
        var mouthArea: Double
        var display: ShellOpenDisplay.Snapshot
    }

    var snapshot: Snapshot {
        Snapshot(family: family, rest: shell.rest, triangles: shell.triangles, fixed: shell.fixed, capCentre: shell.capCentre,
                 stiffness: shell.stiffness, limit: shell.limit, fitIterations: fit.iterations,
                 normalDistances: fit.normalDistances, maxDistances: fit.maxDistances,
                 endpointAir: Endpoint.allCases.map { endpointAir[$0]! }, sampleAir: samples.map(\.air),
                 sampleVolume: samples.map(\.volume), samplePressure: samples.map(\.pressure),
                 samplePositions: samples.map(\.positions), collapseVolumes: collapseVolumes, mouthArea: mouthArea,
                 display: display.snapshot)
    }

    /// Rebuilds a derived model; nil when the snapshot is inconsistent.
    init?(snapshot s: Snapshot) {
        let n = s.rest.count
        guard n > 0, s.fixed.count == n, s.stiffness.count == s.triangles.count, s.endpointAir.count == Endpoint.allCases.count,
              !s.sampleAir.isEmpty, s.sampleVolume.count == s.sampleAir.count, s.samplePressure.count == s.sampleAir.count,
              s.samplePositions.count == s.sampleAir.count, s.samplePositions.allSatisfy({ $0.count == n }),
              s.collapseVolumes.count >= 2,
              s.triangles.allSatisfy({ t in (0..<3).allSatisfy { t[$0] >= 0 && Int(t[$0]) < n } }) else { return nil }
        family = s.family
        shell = InflationShell(rest: s.rest, triangles: s.triangles, fixed: s.fixed, capCentre: s.capCentre,
                               stiffness: s.stiffness, limit: s.limit)
        fit = Fit(limit: s.limit, iterations: s.fitIterations, normalDistances: s.normalDistances, maxDistances: s.maxDistances)
        endpointAir = Dictionary(uniqueKeysWithValues: zip(Endpoint.allCases, s.endpointAir))
        samples = s.sampleAir.indices.map { Sample(air: s.sampleAir[$0], volume: s.sampleVolume[$0], pressure: s.samplePressure[$0],
                                                   positions: s.samplePositions[$0]) }
        let normalAir = s.endpointAir[Endpoint.allCases.firstIndex(of: .normal)!]
        guard let normalIndex = s.sampleAir.firstIndex(where: { $0 >= normalAir * (1 - 1e-12) }) else { return nil }
        self.normalIndex = normalIndex
        guard let display = ShellOpenDisplay(snapshot: s.display, shell: shell, maxPhysics: s.samplePositions.last!, fairEye: s.family == .treble) else { return nil }
        self.display = display
        collapseVolumes = s.collapseVolumes
        mouthArea = s.mouthArea
    }

    // MARK: Poses

    /// The pose holding `freeAir`; `previous` is not needed, as poses come from the table.
    func pose(freeAir requested: Double, from previous: Pose? = nil) -> Pose? {
        let lowest = endpointAir[.deflated]!, puffedAir = endpointAir[.puffed]!
        let air = Swift.max(requested, lowest)
        if air <= puffedAir {
            var low = 0.0, high = 1.0
            for _ in 0..<50 {
                let middle = (low + high) / 2
                if collapseVolume(middle) > air { low = middle } else { high = middle }
            }
            return Pose(freeAir: air, volume: air, pressure: 0, collapse: (low + high) / 2, span: nil)
        }
        let top = samples.count - 1
        guard air <= samples[top].air * (1 + 1e-9) else {
            return Pose(freeAir: samples[top].air, volume: samples[top].volume, pressure: samples[top].pressure, collapse: 0,
                        span: (top, top, 0))
        }
        var low = 0, high = top
        while high - low > 1 {
            let middle = (low + high) / 2
            if samples[middle].air <= air { low = middle } else { high = middle }
        }
        let a = samples[low], b = samples[high]
        let share = high == low ? 0 : Swift.min(Swift.max(Foundation.log(air / a.air) / Foundation.log(b.air / a.air), 0), 1)
        return Pose(freeAir: air, volume: a.volume + share * (b.volume - a.volume),
                    pressure: a.pressure + share * (b.pressure - a.pressure), collapse: 0, span: (low, high, share))
    }

    private func collapseVolume(_ collapse: Double) -> Double {
        let x = Swift.min(Swift.max(collapse, 0), 1) * Double(collapseVolumes.count - 1)
        let k = Swift.min(Int(x), collapseVolumes.count - 2)
        return collapseVolumes[k] + (x - Double(k)) * (collapseVolumes[k + 1] - collapseVolumes[k])
    }

    /// Whether a span of the table lies from Normal on, where the display draws the physics, rather than below it.
    private func upper(_ span: (lower: Int, upper: Int, share: Double)) -> Bool { span.upper > normalIndex }

    /// The membrane nodes of a taut pose.
    func positions(_ pose: Pose) -> [SIMD3<Double>]? {
        guard let span = pose.span else { return nil }
        let a = samples[span.lower].positions, b = samples[span.upper].positions
        return a.indices.map { a[$0] + span.share * (b[$0] - a[$0]) }
    }

    // MARK: Gas flow

    /// As Round's: in at `rate`; out through the open mouth, driven by the gauge pressure, while taut; squeezed
    /// out at `rate` once slack.
    func advance(_ pose: Pose, toward target: Double, rate: Double, by interval: Double, ventScale: Double = 1) -> Pose? {
        var air = pose.freeAir
        let goal = Swift.max(target, endpointAir[.deflated]!)
        if goal > air {
            air = Swift.min(goal, air + rate * interval)
        } else if goal < air {
            if pose.pressure > 0 {
                return RoundOpenInflation.vent(pose, air: \.freeAir, pressure: \.pressure, goal: goal,
                                               puffedAir: endpointAir[.puffed]!, squeezeRate: rate, interval: interval,
                                               outflow: { pressure in
                    let speed = (2 * pressure / RoundOpenInflation.airDensity).squareRoot()
                    return RoundOpenInflation.dischargeCoefficient * mouthArea * speed
                        * (1 + pressure / InflationShell.atmosphere) * ventScale
                }, solve: { next, _ in self.pose(freeAir: next) })
            } else {
                air = Swift.max(goal, air - rate * interval)
            }
        }
        return air == pose.freeAir ? pose : self.pose(freeAir: air)
    }

    // MARK: Geometry

    /// Both walls, the bead and the joins as one closed mesh in BalloonBox axes (Y up), metres, mouth at the origin.
    func mesh(_ pose: Pose) -> PhotoMesh {
        if let nodes = positions(pose), let span = pose.span {
            return display.mesh(taut: nodes, volume: pose.volume, upper: upper(span))
        }
        return display.mesh(collapse: pose.collapse)
    }

    /// A taut pose's mesh with its drawn nodes moved by `dent`, kept outside `obstacles` (BB-D36); nil while slack.
    func mesh(_ pose: Pose, dent: [SIMD3<Double>], outside obstacles: [ShellDent.Obstacle]) -> PhotoMesh? {
        taut(pose).map { mesh($0, dent: dent, outside: obstacles) }
    }

    /// A taut pose's undented outer surface and wall thickness, which its dents start from; nil while slack.
    func taut(_ pose: Pose) -> ShellOpenDisplay.Taut? {
        guard let nodes = positions(pose), let span = pose.span else { return nil }
        return display.taut(nodes: nodes, volume: pose.volume, upper: upper(span))
    }

    func mesh(_ taut: ShellOpenDisplay.Taut, dent: [SIMD3<Double>], outside obstacles: [ShellDent.Obstacle],
              floor: ShellDent.Floor? = nil) -> PhotoMesh {
        display.mesh(taut, dent: dent, outside: obstacles, floor: floor)
    }

    func accumulateDentForceWeights(at vertex: Int, area: Double, into nodes: inout [Double]) {
        display.accumulateDentForceWeights(at: vertex, area: area, into: &nodes)
    }

    func checkFineWallStep(_ step: ShellDent.FineWallStep, from taut: ShellOpenDisplay.Taut,
                           outside obstacles: [ShellDent.Obstacle], floor: ShellDent.Floor?,
                           offset: SIMD3<Float>, scale: Float, stopped: () -> Bool) -> FineWallDecision {
        display.checkFineWallStep(step, from: taut, outside: obstacles, floor: floor, offset: offset,
                                  scale: scale, stopped: stopped)
    }

    /// A slack pose's drawn surface and rest thickness, which a wall wrapped on props starts from (BX-50); nil while taut.
    func slackTaut(_ pose: Pose, nodeCount: Int) -> ShellOpenDisplay.Taut? {
        guard positions(pose) == nil || pose.span == nil else { return nil }
        return display.slackTaut(collapse: pose.collapse, nodeCount: nodeCount)
    }

    /// Half-widths across X and Y and the height of the top above the mouth, metres, in the handoff's axes.
    func extent(_ pose: Pose) -> (halfX: Double, halfY: Double, height: Double) {
        let surface = positions(pose).map { display.outerSurface(taut: $0, volume: pose.volume, upper: upper(pose.span!)) }
            ?? display.slackSurface(collapse: pose.collapse)
        var extent = (halfX: 0.0, halfY: 0.0, height: 0.0)
        for p in surface {
            extent.halfX = Swift.max(extent.halfX, abs(p.x))
            extent.halfY = Swift.max(extent.halfY, abs(p.y))
            extent.height = Swift.max(extent.height, p.z)
        }
        return extent
    }
}

/// Splitting an approved double-walled mesh into its walls above the mouth (BX-43).
enum ShellWalls {
    struct Wall: Sendable {
        var vertices: [SIMD3<Double>]
        /// Oriented so the volume the wall closes with a fan across its cut loop is positive.
        var triangles: [SIMD3<Int32>]
        var volume: Double
        var area: Double
        /// Whether the source's triangles had to be turned over for that.
        var flipped: Bool
    }

    /// The pieces of the mesh above `cut` (faces with every corner at or above it), largest closed volume first.
    /// Above a balloon's bead the outer and inner walls separate; pieces of under 100 faces are dropped.
    static func walls(of shape: ShellOpenSource.Shape, above cut: Double) -> [Wall] {
        let v = shape.vertices
        let kept = shape.triangles.filter { v[Int($0.x)].z >= cut && v[Int($0.y)].z >= cut && v[Int($0.z)].z >= cut }
        return pieces(vertices: v, triangles: kept).filter { $0.count >= 100 }.compactMap { wall(vertices: v, triangles: $0) }
            .sorted { $0.volume > $1.volume }
    }

    /// The faces with any corner below `cut`: the bead, joined to the walls along their cut loops.
    static func bead(of shape: ShellOpenSource.Shape, below cut: Double) -> (vertices: [SIMD3<Double>], triangles: [SIMD3<Int32>]) {
        let v = shape.vertices
        let kept = shape.triangles.filter { v[Int($0.x)].z < cut || v[Int($0.y)].z < cut || v[Int($0.z)].z < cut }
        return compact(vertices: v, triangles: kept)
    }

    /// Faces grouped by shared corners.
    static func pieces(vertices: [SIMD3<Double>], triangles: [SIMD3<Int32>]) -> [[SIMD3<Int32>]] {
        var parent = [Int32](0..<Int32(vertices.count))
        func find(_ a: Int32) -> Int32 {
            var a = a
            while parent[Int(a)] != a { parent[Int(a)] = parent[Int(parent[Int(a)])]; a = parent[Int(a)] }
            return a
        }
        for (index, t) in triangles.enumerated() {
            if index.isMultiple(of: 4096), Task.isCancelled { return [] }
            let a = find(t.x)
            parent[Int(find(t.y))] = a
            parent[Int(find(t.z))] = a
        }
        var groups: [Int32: [SIMD3<Int32>]] = [:]
        for (index, t) in triangles.enumerated() {
            if index.isMultiple(of: 4096), Task.isCancelled { return [] }
            groups[find(t.x), default: []].append(t)
        }
        return groups.keys.sorted().map { groups[$0]! }
    }

    static func compact(vertices: [SIMD3<Double>], triangles: [SIMD3<Int32>]) -> (vertices: [SIMD3<Double>], triangles: [SIMD3<Int32>]) {
        var map = [Int32](repeating: -1, count: vertices.count)
        var kept: [SIMD3<Double>] = []
        var faces: [SIMD3<Int32>] = []
        faces.reserveCapacity(triangles.count)
        for t in triangles {
            var f = t
            for k in 0..<3 {
                if map[Int(t[k])] < 0 { map[Int(t[k])] = Int32(kept.count); kept.append(vertices[Int(t[k])]) }
                f[k] = map[Int(t[k])]
            }
            faces.append(f)
        }
        return (kept, faces)
    }

    private static func wall(vertices: [SIMD3<Double>], triangles: [SIMD3<Int32>]) -> Wall? {
        guard !Task.isCancelled else { return nil }
        let (v, f) = compact(vertices: vertices, triangles: triangles)
        // Close the piece with a fan from its open loops' centroid.
        var directed = Set<SIMD2<Int32>>()
        for (index, t) in f.enumerated() {
            if index.isMultiple(of: 4096), Task.isCancelled { return nil }
            directed.insert([t.x, t.y]); directed.insert([t.y, t.z]); directed.insert([t.z, t.x])
        }
        var centre = SIMD3<Double>.zero, count = 0.0
        for t in f {
            for e in [SIMD2(t.x, t.y), SIMD2(t.y, t.z), SIMD2(t.z, t.x)] where !directed.contains([e.y, e.x]) {
                centre += v[Int(e.x)]; count += 1
            }
        }
        if count > 0 { centre /= count }
        var volume = 0.0, area = 0.0
        for t in f {
            let a = v[Int(t.x)] - centre, b = v[Int(t.y)] - centre, c = v[Int(t.z)] - centre
            volume += simd_dot(a, simd_cross(b, c)) / 6
            area += simd_length(simd_cross(b - a, c - a)) / 2
        }
        let flipped = volume < 0
        return Wall(vertices: v, triangles: flipped ? f.map { SIMD3($0.x, $0.z, $0.y) } : f, volume: abs(volume),
                    area: area, flipped: flipped)
    }
}
