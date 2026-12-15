import Foundation
import simd

/// Round v11 OPEN inflation, derived from the four approved endpoints (BX-42).
///
/// Above the puffed endpoint P the balloon is an axisymmetric Gent membrane (InflationMembrane)
/// whose unstressed shape is P, holding an isothermal ideal gas. Its stiffness varies along the
/// meridian and is fitted once so that the equilibria at the Normal and MAX volumes take the
/// approved shapes. Below P the membrane is slack; the shape follows the volume along the
/// collapse from P to the approved deflated endpoint D.
struct RoundOpenInflation: Sendable {
    /// Shear modulus times the handoff's reference wall thickness (0.270589 mm). Both are
    /// assumptions, not measured latex; they set pressures, not shapes.
    static let referenceStiffness = 0.35e6 * 0.270589e-3
    static let meridianElements = 96
    static let controlPoints = 10

    struct Fit: Sendable {
        var controls: [Double]
        var limit: Double
        var normal: InflationMembrane.Equilibrium
        var max: InflationMembrane.Equilibrium
        /// Largest distance from a fitted node to the approved meridian, metres.
        var normalError: Double
        var maxError: Double
    }

    /// Meridians from the attachment ring to the pole, (r, z) in metres.
    let puffed: [SIMD2<Double>]
    let normal: [SIMD2<Double>]
    let max: [SIMD2<Double>]
    let membrane: InflationMembrane
    let fit: Fit
    /// Gas held at each approved endpoint, in cubic metres at atmospheric pressure.
    private(set) var endpointAir: [RoundOpenSource.Endpoint: Double]
    /// The display correction at Normal and MAX, per node along the fitted meridian's tangent and outward normal.
    private let corrections: [(volume: Double, tangential: [Double], normal: [Double])]
    /// Volume of the slack shape at evenly spaced collapse fractions, P (0) to D (1).
    private var collapseVolumes: [Double]
    /// The rolled lip, rings 0..<attachmentRing, and the column angles of the attachment ring (every drawn ring's).
    private let lip: [[SIMD3<Double>]]
    let columns: [Double]
    /// D sampled on the membrane display rings by normalized meridian length and perimeter fraction.
    private let deflatedRings: [[SIMD3<Double>]]
    private let deflatedPole: SIMD3<Double>
    /// The drawn nodes at P, Normal and MAX (BX-44). Below Normal the drawing moves straight from P's to Normal's; from
    /// Normal to MAX the neck (what MAX holds within its tube) moves along the shared neck's blend by length (`profile`,
    /// each node's `fractions` of the length on Normal and MAX, and what the profile leaves out of each, `residuals`),
    /// and `weight` is how much of each node does (1 in the neck, easing to 0 above it, where the straight move is drawn).
    private let neck: (puffed: [SIMD2<Double>], normal: [SIMD2<Double>], max: [SIMD2<Double>], weight: [Double],
                       profile: CommonNeck.Profile, fractions: [SIMD2<Double>], residuals: [SIMD4<Double>])
    /// Height of the lip's outer bottom, where the shared neck's heights start.
    let lipBottom: Double

    init(source: RoundOpenSource) throws {
        try Task.checkCancellation()
        let lipBottom = source.shapes[.puffed]!.rings[..<RoundOpenSource.attachmentRing].joined().map(\.z).min()! -
            Self.wallThickness / 2
        self.lipBottom = lipBottom
        // BX-44: every family has the same neck in all four states; Round takes the Donut/Treble one, and its body is a
        // smooth curve through its rings.
        func meridian(_ endpoint: RoundOpenSource.Endpoint) -> [SIMD2<Double>] {
            let shape = source.shapes[endpoint]!
            let rings = shape.rings[RoundOpenSource.attachmentRing...].map(RoundOpenSource.meanRadiusAndHeight) +
                [SIMD2(0, shape.pole.z)]
            return CommonNeck.splice(rings, at: endpoint, lipBottom: lipBottom).curve
        }
        puffed = meridian(.puffed)
        normal = meridian(.normal)
        max = meridian(.max)
        let rest = Self.resample(puffed, count: Self.meridianElements)
        var membrane = InflationMembrane(restR: rest.map(\.x), restZ: rest.map(\.y),
                                         stiffness: Array(repeating: Self.referenceStiffness, count: Self.meridianElements),
                                         material: .init(limit: 150))
        let fit = try Self.fitStiffness(&membrane, normal: normal, max: max)
        try Task.checkCancellation()
        self.membrane = membrane
        self.fit = fit

        let corrections = [(fit.normal, normal), (fit.max, max)].map { equilibrium, target in
            let nodes = zip(equilibrium.state.r, equilibrium.state.z).map { SIMD2($0, $1) }
            var tangential: [Double] = [], outward: [Double] = []
            for (i, node) in nodes.enumerated() {
                let (t, n) = Self.frame(nodes, at: i)
                let offset = Self.closestPoint(node, on: target) - node
                tangential.append(simd_dot(offset, t))
                outward.append(simd_dot(offset, n))
            }
            return (volume: equilibrium.volume, tangential: tangential, normal: outward)
        }
        self.corrections = corrections
        let restNodes = zip(membrane.rest.r, membrane.rest.z).map { SIMD2($0, $1) }
        let restVolume = membrane.volume(membrane.rest)
        let neckNormal = Self.corrected(fit.normal, by: corrections, restVolume: restVolume)
        let neckMax = Self.corrected(fit.max, by: corrections, restVolume: restVolume)
        // Nodes up to the last one held within the tube, then a band of rest length above.
        var restLength = [0.0]
        for i in 1..<restNodes.count { restLength.append(restLength[i - 1] + simd_distance(restNodes[i], restNodes[i - 1])) }
        let neckEnd = neckMax.lastIndex { $0.y <= lipBottom + CommonNeck.maxTubeTop } ?? 0
        let neckWeight = restLength.map { s in
            let x = Swift.min(Swift.max((s - restLength[neckEnd]) / Self.neckBand, 0), 1)
            return 1 - x * x * (3 - 2 * x)
        }
        let neckTop = Swift.max(neckWeight.lastIndex { $0 > 0 } ?? 1, 1)
        let profile = CommonNeck.Profile.make(normal: Array(neckNormal[...neckTop]), max: Array(neckMax[...neckTop]))
        let residuals = profile.fractions.indices.map { i -> SIMD4<Double> in
            let f = profile.fractions[i]
            let (n, m) = (neckNormal[i] - profile.profile.point(at: f.x, toMax: 0), neckMax[i] - profile.profile.point(at: f.y, toMax: 1))
            return SIMD4(n.x, n.y, m.x, m.y)
        }
        neck = (restNodes, neckNormal, neckMax, neckWeight, profile.profile, profile.fractions, residuals)

        let puffedShape = source.shapes[.puffed]!
        lip = Array(puffedShape.rings[..<RoundOpenSource.attachmentRing])
        columns = puffedShape.rings[RoundOpenSource.attachmentRing].map { atan2($0.y, $0.x) }
        let deflated = source.shapes[.deflated]!
        let flat = CommonNeck.spliceDeflated(Array(deflated.rings[RoundOpenSource.attachmentRing...]),
                                             pole: deflated.pole, lipBottom: lipBottom)
        var lengths = [0.0]
        let pseudo = flat.rings.map(RoundOpenSource.meanRadiusAndHeight) + [SIMD2(0, flat.pole.z)]
        for k in 1..<pseudo.count { lengths.append(lengths[k - 1] + simd_distance(pseudo[k], pseudo[k - 1])) }
        let total = lengths.last!
        let fractions = Self.fractions(of: puffedShape)
        let samples = flat.rings.map { Self.perimeterSamples($0, fractions: fractions) } +
            [Array(repeating: flat.pole, count: fractions.count)]
        let rings = Self.membraneRingCount
        // Between D's rings, a smooth curve along each column rather than straight pieces (BX-44, banding).
        deflatedRings = (0..<rings).map { ring in
            let s = Double(ring) / Double(rings) * total
            var k = 0
            while k < pseudo.count - 2 && lengths[k + 1] < s { k += 1 }
            let t = Swift.min(Swift.max((s - lengths[k]) / Swift.max(lengths[k + 1] - lengths[k], 1e-15), 0), 1)
            return fractions.indices.map { j in
                let p1 = samples[k][j], p2 = samples[k + 1][j]
                let p0 = k > 0 ? samples[k - 1][j] : 2 * p1 - p2
                let p3 = k + 2 < samples.count ? samples[k + 2][j] : 2 * p2 - p1
                return CommonNeck.centripetal(p0, p1, p2, p3, at: t)
            }
        }
        deflatedPole = flat.pole

        let fixedAir = [RoundOpenSource.Endpoint.puffed: membrane.volume(membrane.rest),
                        .normal: fit.normal.volume * (1 + fit.normal.pressure / InflationMembrane.atmosphere),
                        .max: fit.max.volume * (1 + fit.max.pressure / InflationMembrane.atmosphere)]
        endpointAir = fixedAir
        collapseVolumes = []
        // The slack table needs the finished geometry above; fill it in a second pass.
        let table = (0...Self.collapseSamples).map { step in
            Self.meshVolume(self.slackMidsurface(collapse: Double(step) / Double(Self.collapseSamples)))
        }
        let scale = fixedAir[.puffed]! / table[0]
        collapseVolumes = table.map { $0 * scale }
        var air = fixedAir
        air[.deflated] = collapseVolumes.last!
        endpointAir = air
    }

    // MARK: Poses

    static let wallThickness = 0.270589e-3
    static let ringSubdivision = 2
    static var membraneRingCount: Int { meridianElements * ringSubdivision }
    private static let collapseSamples = 32

    struct Pose: Sendable {
        /// Gas held, in cubic metres at atmospheric pressure.
        var freeAir: Double
        var volume: Double
        /// Gauge pressure in pascals; zero while slack.
        var pressure: Double
        /// 0 at P to 1 at D while slack.
        var collapse: Double
        /// The membrane's state while taut; nil while slack.
        fileprivate(set) var equilibrium: InflationMembrane.Equilibrium?
    }

    /// The equilibrium holding `freeAir`, continued from `previous` when given.
    func pose(freeAir requested: Double, from previous: Pose? = nil) -> Pose? {
        let lowest = endpointAir[.deflated]!, puffedAir = endpointAir[.puffed]!
        let air = Swift.max(requested, lowest)
        if air <= puffedAir {
            var low = 0.0, high = 1.0
            // Volumes fall monotonically from P to D; invert the table by bisection on its interpolant.
            for _ in 0..<50 {
                let middle = (low + high) / 2
                if collapseVolume(middle) > air { low = middle } else { high = middle }
            }
            return Pose(freeAir: air, volume: air, pressure: 0, collapse: (low + high) / 2, equilibrium: nil)
        }
        var start = previous?.equilibrium ?? InflationMembrane.Equilibrium(state: membrane.rest, pressure: 0,
                                                                           volume: puffedAir)
        let startAir = previous?.equilibrium == nil ? puffedAir : previous!.freeAir
        // Large jumps go in steps no larger than a tenth in log gas.
        let steps = Swift.max(1, Int((abs(log(air / startAir)) / 0.1).rounded(.up)))
        for step in 1...steps {
            let next = startAir * pow(air / startAir, Double(step) / Double(steps))
            guard let solved = membrane.equilibrium(freeAir: next, from: start) else { return nil }
            start = solved
        }
        return Pose(freeAir: air, volume: start.volume, pressure: start.pressure, collapse: 0, equilibrium: start)
    }

    private func collapseVolume(_ collapse: Double) -> Double {
        let x = Swift.min(Swift.max(collapse, 0), 1) * Double(Self.collapseSamples)
        let k = Swift.min(Int(x), Self.collapseSamples - 1)
        return collapseVolumes[k] + (x - Double(k)) * (collapseVolumes[k + 1] - collapseVolumes[k])
    }

    // MARK: Gas flow

    /// The mouth's narrowest inner diameter in the handoff (10.53 mm), a design value.
    static let mouthArea = Double.pi * pow(0.010529411 / 2, 2)
    /// A sharp-edged orifice's discharge coefficient and sea-level air density: assumptions.
    static let dischargeCoefficient = 0.6
    static let airDensity = 1.2

    /// Open-mouth flow uses the part of the step spent above P. Only the time left after reaching P
    /// squeezes out slack air.
    private static func ventedAir(_ air: Double, goal: Double, puffedAir: Double, outflow: Double,
                                  squeezeRate: Double, interval: Double) -> Double {
        guard outflow > 0 else { return air }
        let stop = Swift.max(goal, puffedAir)
        let vented = air - outflow * interval
        if vented >= stop { return vented }
        if goal >= puffedAir { return stop }
        let slackTime = Swift.max(0, interval - (air - puffedAir) / outflow)
        return Swift.max(goal, puffedAir - squeezeRate * slackTime)
    }

    /// The pressure changes rapidly just before the membrane goes slack. Re-evaluate the outflow
    /// over four equal intervals on the step predicted to reach P.
    static func vent<State>(_ pose: State, air: KeyPath<State, Double>, pressure: KeyPath<State, Double>,
                            goal: Double, puffedAir: Double, squeezeRate: Double, interval: Double,
                            outflow: (Double) -> Double, solve: (Double, State) -> State?) -> State? {
        let initialAir = pose[keyPath: air]
        let initialFlow = outflow(pose[keyPath: pressure])
        let oneStep = ventedAir(initialAir, goal: goal, puffedAir: puffedAir, outflow: initialFlow,
                                squeezeRate: squeezeRate, interval: interval)
        guard goal <= puffedAir, initialAir - initialFlow * interval < puffedAir else {
            return oneStep == initialAir ? pose : solve(oneStep, pose)
        }

        let step = interval / 4
        var current = pose
        for _ in 0..<4 {
            let held = current[keyPath: air], gauge = current[keyPath: pressure]
            let next = gauge > 0
                ? ventedAir(held, goal: goal, puffedAir: puffedAir, outflow: outflow(gauge),
                            squeezeRate: squeezeRate, interval: step)
                : Swift.max(goal, held - squeezeRate * step)
            guard next != held else { break }
            guard let updated = solve(next, current) else { return solve(oneStep, pose) }
            current = updated
        }
        return current
    }

    /// Moves the gas toward `target`: in at `rate` (free air per second); out through the open
    /// mouth, driven by the gauge pressure, while taut; squeezed out at `rate` once slack.
    func advance(_ pose: Pose, toward target: Double, rate: Double, by interval: Double, ventScale: Double = 1) -> Pose? {
        var air = pose.freeAir
        let goal = Swift.max(target, endpointAir[.deflated]!)
        if goal > air {
            air = Swift.min(goal, air + rate * interval)
        } else if goal < air {
            if pose.pressure > 0 {
                return Self.vent(pose, air: \.freeAir, pressure: \.pressure, goal: goal, puffedAir: endpointAir[.puffed]!,
                                 squeezeRate: rate, interval: interval,
                                 outflow: { pressure in
                    let speed = (2 * pressure / Self.airDensity).squareRoot()
                    return Self.dischargeCoefficient * Self.mouthArea * speed
                        * (1 + pressure / InflationMembrane.atmosphere) * ventScale
                }, solve: { self.pose(freeAir: $0, from: $1) })
            } else {
                air = Swift.max(goal, air - rate * interval)
            }
        }
        return air == pose.freeAir ? pose : self.pose(freeAir: air, from: pose)
    }

    // MARK: Geometry

    /// Fractions of the perimeter at P's columns, measured from azimuth −π.
    private static func fractions(of puffed: RoundOpenSource.Shape) -> [Double] {
        puffed.rings[RoundOpenSource.attachmentRing].map { (atan2($0.y, $0.x) + .pi) / (2 * .pi) }
    }

    /// Points along a closed ring (ordered by azimuth from −π) at the given perimeter fractions.
    private static func perimeterSamples(_ ring: [SIMD3<Double>], fractions: [Double]) -> [SIMD3<Double>] {
        // Start the perimeter at the ring's crossing of azimuth −π, between its last and first points.
        let first = ring[0], last = ring[ring.count - 1]
        let a0 = atan2(first.y, first.x) + 2 * .pi, a1 = atan2(last.y, last.x)
        let t = a0 > a1 ? (Double.pi - a1) / (a0 - a1) : 0
        let start = last + t * (first - last)
        let loop = [start] + ring + [start]
        var lengths = [0.0]
        for k in 1..<loop.count { lengths.append(lengths[k - 1] + simd_distance(loop[k], loop[k - 1])) }
        let total = lengths.last!
        var k = 0
        return fractions.map { fraction in
            let s = fraction * total
            while k < loop.count - 2 && lengths[k + 1] < s { k += 1 }
            let u = Swift.min(Swift.max((s - lengths[k]) / Swift.max(lengths[k + 1] - lengths[k], 1e-15), 0), 1)
            return loop[k] + u * (loop[k + 1] - loop[k])
        }
    }

    /// Unit tangent and outward normal of a meridian polyline at node `i`.
    private static func frame(_ nodes: [SIMD2<Double>], at i: Int) -> (SIMD2<Double>, SIMD2<Double>) {
        let a = nodes[Swift.max(i - 1, 0)], b = nodes[Swift.min(i + 1, nodes.count - 1)]
        let t = simd_normalize(b - a)
        return (t, SIMD2(t.y, -t.x))
    }

    private static func closestPoint(_ point: SIMD2<Double>, on curve: [SIMD2<Double>]) -> SIMD2<Double> {
        var best = curve[0]
        var distance = Double.infinity
        for i in 0..<(curve.count - 1) {
            let a = curve[i], edge = curve[i + 1] - a
            let t = Swift.min(Swift.max(simd_dot(point - a, edge) / Swift.max(simd_length_squared(edge), 1e-18), 0), 1)
            let candidate = a + t * edge
            if simd_distance(candidate, point) < distance {
                distance = simd_distance(candidate, point)
                best = candidate
            }
        }
        return best
    }

    /// Rest length over which the neck's straight morph hands over to the membrane.
    static let neckBand = 0.010

    /// The drawn meridian nodes (BX-44, BX-59): straight from P's to Normal's, then from Normal's to MAX's, paced by size
    /// (the cube root of the volume), as Donut's and Treble's are below Normal (BB-D43); between Normal and MAX the neck
    /// moves along the shared neck's blend by length at the same pace. The drawing is a function of the volume alone.
    /// Above Normal it used to be the equilibrium plus the display correction, but the membrane has a soft mode that
    /// moves gas between the neck and the lower body at nearly the same pressure (Normal's two ends of it differ by
    /// 12 Pa): gas pumped across Normal holds the wall about 30 mm along it from where a pose solved straight to that gas
    /// does, and the drawing jumped by that much, the neck a quarter of the way to MAX's, in the frame it crossed.
    func displayedNodes(_ equilibrium: InflationMembrane.Equilibrium) -> [SIMD2<Double>] {
        let restVolume = endpointAir[.puffed]!
        let volume = equilibrium.volume, normalVolume = corrections[0].volume, maxVolume = corrections[1].volume
        if volume <= normalVolume {
            let w = Swift.min(Swift.max((cbrt(volume) - cbrt(restVolume)) / (cbrt(normalVolume) - cbrt(restVolume)), 0), 1)
            return zip(neck.puffed, neck.normal).map { $0 + w * ($1 - $0) }
        }
        let toMax = Swift.min(Swift.max((cbrt(volume) - cbrt(normalVolume)) / (cbrt(maxVolume) - cbrt(normalVolume)), 0), 1)
        let nodes = zip(neck.normal, neck.max).map { $0 + toMax * ($1 - $0) }
        return nodes.indices.map { i in
            let w = neck.weight[i]
            guard w > 0, i < neck.fractions.count else { return nodes[i] }
            let f = neck.fractions[i], r = neck.residuals[i]
            let morph = neck.profile.point(at: f.x + toMax * (f.y - f.x), toMax: toMax) +
                (1 - toMax) * SIMD2(r.x, r.y) + toMax * SIMD2(r.z, r.w)
            return nodes[i] + w * (morph - nodes[i])
        }
    }

    /// How far a volume is toward Normal and toward MAX, by log volume from P.
    private static func weights(_ volume: Double, corrections: [(volume: Double, tangential: [Double], normal: [Double])],
                                restVolume: Double) -> (Double, Double) {
        let logV = log(volume)
        let (first, second) = (corrections[0].volume, corrections[1].volume)
        if volume <= first {
            return (Swift.max(0, (logV - log(restVolume)) / (log(first) - log(restVolume))), 0)
        } else if volume <= second {
            let t = (logV - log(first)) / (log(second) - log(first))
            return (1 - t, t)
        }
        return (0, 1)
    }

    /// The equilibrium's nodes plus the display correction for its volume.
    private static func corrected(_ equilibrium: InflationMembrane.Equilibrium,
                                  by corrections: [(volume: Double, tangential: [Double], normal: [Double])],
                                  restVolume: Double) -> [SIMD2<Double>] {
        let nodes = zip(equilibrium.state.r, equilibrium.state.z).map { SIMD2($0, $1) }
        let weights = weights(equilibrium.volume, corrections: corrections, restVolume: restVolume)
        let (first, second) = (corrections[0], corrections[1])
        return nodes.enumerated().map { i, node in
            let (t, n) = frame(nodes, at: i)
            let along = weights.0 * first.tangential[i] + weights.1 * second.tangential[i]
            let out = weights.0 * first.normal[i] + weights.1 * second.normal[i]
            var corrected = node + along * t + out * n
            if i == nodes.count - 1 { corrected.x = 0 }
            return corrected
        }
    }

    /// The pole height of each endpoint as Round now draws it (BX-44 moved the body above the shared neck).
    func approvedHeight(_ endpoint: RoundOpenSource.Endpoint) -> Double {
        switch endpoint {
        case .deflated: deflatedPole.z
        case .puffed: puffed.last!.y
        case .normal: normal.last!.y
        case .max: max.last!.y
        }
    }

    /// Catmull–Rom points between meridian nodes at the display rings, then the pole.
    private static func displayMeridian(_ nodes: [SIMD2<Double>]) -> [SIMD2<Double>] {
        var result: [SIMD2<Double>] = []
        let last = nodes.count - 1
        for i in 0..<last {
            let p0 = nodes[Swift.max(i - 1, 0)], p1 = nodes[i], p2 = nodes[i + 1], p3 = nodes[Swift.min(i + 2, last)]
            for step in 0..<ringSubdivision {
                let t = Double(step) / Double(ringSubdivision)
                let t2 = t * t, t3 = t2 * t
                let a = 2 * p1
                let b = p2 - p0
                let c = 2 * p0 - 5 * p1 + 4 * p2 - p3
                let d = 3 * p1 - p0 - 3 * p2 + p3
                result.append(0.5 * (a + b * t + c * t2 + d * t3))
            }
        }
        result.append(nodes[last])
        return result
    }

    /// The membrane's midsurface rings (display resolution) and pole, in the handoff's axes.
    private func midsurface(_ pose: Pose) -> (rings: [[SIMD3<Double>]], pole: SIMD3<Double>) {
        guard let equilibrium = pose.equilibrium else { return slackMidsurface(collapse: pose.collapse) }
        let meridian = Self.displayMeridian(displayedNodes(equilibrium))
        return lathe(meridian)
    }

    private func lathe(_ meridian: [SIMD2<Double>]) -> (rings: [[SIMD3<Double>]], pole: SIMD3<Double>) {
        // Each column's turn once, not once a ring (a pumped dent builds the mesh at every new gas, BB-D37).
        let turns = columns.map { SIMD2(cos($0), sin($0)) }
        let rings = meridian.dropLast().map { point in turns.map { SIMD3(point.x * $0.x, point.x * $0.y, point.y) } }
        return (rings, SIMD3(0, 0, meridian.last!.y))
    }

    private func slackMidsurface(collapse: Double) -> (rings: [[SIMD3<Double>]], pole: SIMD3<Double>) {
        let rest = zip(membrane.restR, membrane.restZ).map { SIMD2($0, $1) }
        let puffedShape = lathe(Self.displayMeridian(rest))
        guard collapse > 0 else { return puffedShape }
        let rings = zip(puffedShape.rings, deflatedRings).map { p, d in zip(p, d).map { $0 + collapse * ($1 - $0) } }
        return (rings, puffedShape.pole + collapse * (deflatedPole - puffedShape.pole))
    }

    /// Volume enclosed by the membrane and the disk across its attachment ring.
    private static func meshVolume(_ surface: (rings: [[SIMD3<Double>]], pole: SIMD3<Double>)) -> Double {
        let rings = surface.rings
        let origin = rings[0].reduce(SIMD3<Double>.zero, +) / Double(rings[0].count)
        var total = 0.0
        func add(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) {
            total += simd_dot(a - origin, simd_cross(b - origin, c - origin)) / 6
        }
        let n = rings[0].count
        for k in 0..<rings.count {
            let lower = rings[k]
            for j in 0..<n {
                let j1 = (j + 1) % n
                if k + 1 < rings.count {
                    let upper = rings[k + 1]
                    add(lower[j], lower[j1], upper[j1])
                    add(lower[j], upper[j1], upper[j])
                } else {
                    add(lower[j], lower[j1], surface.pole)
                }
            }
        }
        return abs(total)
    }

    /// Wall thickness at the display rings, thinned by the membrane's areal stretch.
    private func thickness(_ pose: Pose) -> [Double] {
        let count = Self.membraneRingCount + 1
        guard let equilibrium = pose.equilibrium else { return Array(repeating: Self.wallThickness, count: count) }
        let stretches = membrane.stretches(equilibrium.state).map { $0.meridional * $0.hoop }
        return (0..<count).map { ring in
            let element = Swift.min(ring / Self.ringSubdivision, stretches.count - 1)
            return Self.wallThickness / Swift.max(stretches[element], 1e-6)
        }
    }

    /// Height of the top of the balloon above the mouth, and its widest diameter, metres.
    func extent(_ pose: Pose) -> (height: Double, width: Double) {
        let surface = midsurface(pose)
        var width = 0.0
        for ring in surface.rings {
            for p in ring { width = Swift.max(width, 2 * Swift.max(abs(p.x), abs(p.y))) }
        }
        return (surface.pole.z, width)
    }

    /// The drawn grid of `mesh`: points per ring, rings of the rolled lip, and rings in all. Each wall lists its rings
    /// from the lip up, then its pole; the outer wall comes first.
    var columnCount: Int { columns.count }
    var lipRingCount: Int { lip.count }
    var ringCount: Int { lip.count + Self.membraneRingCount }

    /// Both walls and the rim end as one closed mesh in BalloonBox axes (Y up), metres, mouth at the origin. Built at
    /// every new gas a pumped dent reaches (BB-D37), so it writes straight into its arrays.
    func mesh(_ pose: Pose) -> PhotoMesh {
        let surface = midsurface(pose)
        let rings = lip + surface.rings
        let lipCount = lip.count
        let membraneThickness = thickness(pose)
        let n = columns.count
        let ringCount = rings.count
        // Midsurface normals from central differences along the ring and the meridian.
        var normals = [SIMD3<Double>](repeating: .zero, count: ringCount * n)
        for k in 0..<ringCount {
            let ring = rings[k], lower = rings[Swift.max(k - 1, 0)]
            let upper = k + 1 < ringCount ? rings[k + 1] : nil
            for j in 0..<n {
                let around = ring[j + 1 < n ? j + 1 : 0] - ring[j > 0 ? j - 1 : n - 1]
                let up = (upper?[j] ?? surface.pole) - lower[j]
                let normal = simd_cross(around, up)
                normals[k * n + j] = simd_length_squared(normal) > 0 ? simd_normalize(normal) : .zero
            }
        }
        // Orient so the widest ring's normals point away from the axis.
        let widest = (0..<ringCount).max { simd_length_squared(rings[$0][0]) < simd_length_squared(rings[$1][0]) }!
        let probe = rings[widest][0]
        let sign: Double = simd_dot(normals[widest * n], SIMD3(probe.x, probe.y, 0)) >= 0 ? 1 : -1
        let poleNormal = SIMD3<Double>(0, 0, 1)

        let wallSize = ringCount * n + 1
        var positions = [SIMD3<Float>](repeating: .zero, count: 2 * wallSize)
        var vertexNormals = [SIMD3<Float>](repeating: .zero, count: 2 * wallSize)
        var walls = [Float](repeating: 0, count: 2 * wallSize)
        func app(_ v: SIMD3<Double>) -> SIMD3<Float> { SIMD3<Float>(Float(v.x), Float(v.z), Float(-v.y)) }
        for (w, wall) in [1.0, -1.0].enumerated() {
            for k in 0..<ringCount {
                let h = k < lipCount ? Self.wallThickness : membraneThickness[Swift.min(k - lipCount, membraneThickness.count - 1)]
                let ring = rings[k]
                for j in 0..<n {
                    let normal = sign * normals[k * n + j]
                    positions[w * wallSize + k * n + j] = app(ring[j] + wall * h / 2 * normal)
                    vertexNormals[w * wallSize + k * n + j] = app(wall * normal)
                    walls[w * wallSize + k * n + j] = Float(h)
                }
            }
            positions[w * wallSize + ringCount * n] = app(surface.pole + wall * membraneThickness.last! / 2 * poleNormal)
            vertexNormals[w * wallSize + ringCount * n] = app(wall * poleNormal)
            walls[w * wallSize + ringCount * n] = Float(membraneThickness.last!)
        }
        func index(_ wall: Int, _ k: Int, _ j: Int) -> UInt32 {
            UInt32(wall * wallSize + (k == ringCount ? ringCount * n : k * n + (j + n) % n))
        }
        // Choose the winding that makes the outer wall's faces agree with its outward normals.
        let a = positions[Int(index(0, widest, 0))], b = positions[Int(index(0, widest, 1))]
        let c = positions[Int(index(0, widest + 1, 0))]
        let outwardWinding = simd_dot(simd_cross(b - a, c - a), vertexNormals[Int(index(0, widest, 0))]) > 0
        let count = 2 * (6 * (ringCount - 1) * n + 3 * n) + 6 * n
        let indices = [UInt32](unsafeUninitializedCapacity: count) { buffer, written in
            var at = 0
            func put(_ v: UInt32) { buffer[at] = v; at += 1 }
            for wall in 0..<2 {
                let flip = (wall == 0) != outwardWinding
                for k in 0..<ringCount {
                    for j in 0..<n {
                        let p00 = index(wall, k, j), p01 = index(wall, k, j + 1), p10 = index(wall, k + 1, j), p11 = index(wall, k + 1, j + 1)
                        if k + 1 == ringCount {
                            if flip { put(p00); put(p10); put(p01) } else { put(p00); put(p01); put(p10) }
                        } else if flip {
                            put(p00); put(p10); put(p11); put(p00); put(p11); put(p01)
                        } else {
                            put(p00); put(p01); put(p11); put(p00); put(p11); put(p10)
                        }
                    }
                }
            }
            // The material end at the rim joins the two walls.
            let rimFlip = !outwardWinding
            for j in 0..<n {
                let o0 = index(0, 0, j), o1 = index(0, 0, j + 1), i0 = index(1, 0, j), i1 = index(1, 0, j + 1)
                if rimFlip { put(o0); put(o1); put(i1); put(o0); put(i1); put(i0) } else { put(o0); put(i1); put(o1); put(o0); put(i0); put(i1) }
            }
            precondition(at == count)
            written = at
        }
        let sideFaces = (count / 3 - 2 * n) / 2
        let lipFaces = 2 * Swift.max(0, lipCount - 1) * n
        let faces = PhotoMesh.LatexFaces(innerWall: sideFaces..<(2 * sideFaces), rolledLip: [
            0..<lipFaces, sideFaces..<(sideFaces + lipFaces), (2 * sideFaces)..<(count / 3)
        ])
        return PhotoMesh(positions: positions, indices: indices, normals: vertexNormals, wallThickness: walls, latexFaces: faces)
    }

    // MARK: Fitting

    enum FitError: LocalizedError {
        case noEquilibrium

        var errorDescription: String? { "无法从交接的四个端点求得充气平衡。" }
    }

    private static func stiffness(controls: [Double], count: Int) -> [Double] {
        (0..<count).map { j in
            let s = (Double(j) + 0.5) / Double(count) * Double(controls.count - 1)
            let k = Swift.min(Int(s), controls.count - 2)
            let t = s - Double(k)
            return referenceStiffness * exp((1 - t) * controls[k] + t * controls[k + 1])
        }
    }

    /// Fits log-stiffness at evenly spaced control points along the rest meridian, and the
    /// Gent limit, by Levenberg–Marquardt on the distance of each node to the approved meridians.
    private static func fitStiffness(_ membrane: inout InflationMembrane, normal: [SIMD2<Double>],
                                     max: [SIMD2<Double>]) throws -> Fit {
        let normalVolume = volume(normal), maxVolume = volume(max)
        let restVolume = membrane.volume(membrane.rest)
        guard restVolume.isFinite, normalVolume.isFinite, maxVolume.isFinite,
              restVolume > 0, restVolume < normalVolume, normalVolume < maxVolume else {
            throw RoundOpenSource.LoadError.unexpected("松弛、正常和最大三态的容积须依次增加")
        }
        let normalScale = normal.map(\.x).max()!, maxScale = max.map(\.x).max()!
        var parameters = [Double](repeating: 0, count: controlPoints) + [log(150.0)]

        func configured(_ parameters: [Double]) -> InflationMembrane {
            var copy = membrane
            copy.stiffness = stiffness(controls: Array(parameters.prefix(controlPoints)), count: meridianElements)
            copy.material.limit = exp(parameters[controlPoints])
            return copy
        }
        func solve(_ model: InflationMembrane, from base: (InflationMembrane.Equilibrium, InflationMembrane.Equilibrium)?)
            -> (InflationMembrane.Equilibrium, InflationMembrane.Equilibrium)? {
            if let base,
               let n = model.equilibrium(volume: normalVolume, from: base.0),
               let m = model.equilibrium(volume: maxVolume, from: base.1) {
                return (n, m)
            }
            guard let n = model.continuation(to: normalVolume, steps: 60),
                  let m = model.continuation(to: maxVolume, from: n, steps: 30) else { return nil }
            return (n, m)
        }
        func residuals(_ parameters: [Double], _ solved: (InflationMembrane.Equilibrium, InflationMembrane.Equilibrium))
            -> [Double] {
            var values: [Double] = []
            for (equilibrium, target, scale) in [(solved.0, normal, normalScale), (solved.1, max, maxScale)] {
                for (r, z) in zip(equilibrium.state.r, equilibrium.state.z) {
                    values.append(signedDistance(SIMD2(r, z), to: target) / scale)
                }
            }
            // Keep the stiffness smooth along the meridian, and its mean at the reference value:
            // shapes at fixed volumes cannot tell an overall scale.
            let controls = parameters.prefix(controlPoints)
            for k in 1..<(controlPoints - 1) {
                values.append(0.02 * (controls[k - 1] - 2 * controls[k] + controls[k + 1]))
            }
            values.append(controls.reduce(0, +) / Double(controlPoints))
            return values
        }

        guard var solved = solve(configured(parameters), from: nil) else {
            try Task.checkCancellation()
            throw FitError.noEquilibrium
        }
        var current = residuals(parameters, solved)
        var damping = 1e-2
        for _ in 0..<40 {
            try Task.checkCancellation()
            let cost = current.reduce(0) { $0 + $1 * $1 }
            var jacobian = [[Double]](repeating: [], count: parameters.count)
            for p in parameters.indices {
                var shifted = parameters
                shifted[p] += 1e-4
                guard let probe = solve(configured(shifted), from: solved) else {
                    try Task.checkCancellation()
                    throw FitError.noEquilibrium
                }
                jacobian[p] = zip(residuals(shifted, probe), current).map { ($0 - $1) / 1e-4 }
            }
            var improved = false
            while damping < 1e8 {
                try Task.checkCancellation()
                let count = parameters.count
                var normalMatrix = [[Double]](repeating: [Double](repeating: 0, count: count), count: count)
                var rhs = [Double](repeating: 0, count: count)
                for a in 0..<count {
                    rhs[a] = -zip(jacobian[a], current).reduce(0) { $0 + $1.0 * $1.1 }
                    for b in 0..<count { normalMatrix[a][b] = zip(jacobian[a], jacobian[b]).reduce(0) { $0 + $1.0 * $1.1 } }
                    normalMatrix[a][a] *= 1 + damping
                    normalMatrix[a][a] += 1e-12
                }
                guard let step = solveDense(normalMatrix, rhs) else { damping *= 10; continue }
                let trial = zip(parameters, step).map { $0 + Swift.max(-0.5, Swift.min(0.5, $1)) }
                if let trialSolved = solve(configured(trial), from: solved) {
                    let trialResiduals = residuals(trial, trialSolved)
                    if trialResiduals.reduce(0, { $0 + $1 * $1 }) < cost {
                        parameters = trial
                        solved = trialSolved
                        current = trialResiduals
                        damping = Swift.max(damping / 3, 1e-6)
                        improved = true
                        break
                    }
                }
                damping *= 10
            }
            if !improved || cost - current.reduce(0, { $0 + $1 * $1 }) < 1e-10 { break }
        }
        try Task.checkCancellation()
        membrane = configured(parameters)
        func worst(_ equilibrium: InflationMembrane.Equilibrium, _ target: [SIMD2<Double>]) -> Double {
            zip(equilibrium.state.r, equilibrium.state.z).map { abs(signedDistance(SIMD2($0, $1), to: target)) }.max() ?? 0
        }
        return Fit(controls: Array(parameters.prefix(controlPoints)), limit: exp(parameters[controlPoints]),
                   normal: solved.0, max: solved.1, normalError: worst(solved.0, normal), maxError: worst(solved.1, max))
    }

    // MARK: Curves

    static func resample(_ curve: [SIMD2<Double>], count: Int) -> [SIMD2<Double>] {
        var lengths = [0.0]
        for i in 1..<curve.count { lengths.append(lengths.last! + simd_distance(curve[i], curve[i - 1])) }
        let total = lengths.last!
        var result: [SIMD2<Double>] = []
        var k = 0
        for i in 0...count {
            let s = total * Double(i) / Double(count)
            while k < curve.count - 2 && lengths[k + 1] < s { k += 1 }
            let t = (s - lengths[k]) / Swift.max(lengths[k + 1] - lengths[k], 1e-15)
            result.append(curve[k] + Swift.min(Swift.max(t, 0), 1) * (curve[k + 1] - curve[k]))
        }
        result[count] = curve.last!
        return result
    }

    /// The volume of revolution under a meridian, closed by the disk at its first point.
    static func volume(_ curve: [SIMD2<Double>]) -> Double {
        var total = 0.0
        for i in 0..<(curve.count - 1) {
            let a = curve[i].x, b = curve[i + 1].x
            total += .pi / 3 * (curve[i + 1].y - curve[i].y) * (a * a + a * b + b * b)
        }
        return total
    }

    /// Distance to a meridian, positive outside (away from the axis side of its travel direction).
    static func signedDistance(_ point: SIMD2<Double>, to curve: [SIMD2<Double>]) -> Double {
        var best = Double.infinity
        var sign = 1.0
        for i in 0..<(curve.count - 1) {
            let a = curve[i], b = curve[i + 1]
            let edge = b - a
            let t = Swift.min(Swift.max(simd_dot(point - a, edge) / Swift.max(simd_length_squared(edge), 1e-18), 0), 1)
            let offset = point - (a + t * edge)
            let distance = simd_length(offset)
            if distance < best {
                best = distance
                // Travelling up the meridian, the outside is to the right: normal (dz, −dr).
                sign = simd_dot(offset, SIMD2(edge.y, -edge.x)) >= 0 ? 1 : -1
            }
        }
        return sign * best
    }

    private static func solveDense(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        var a = matrix
        var b = rhs
        let n = b.count
        for k in 0..<n {
            guard let pivot = (k..<n).max(by: { abs(a[$0][k]) < abs(a[$1][k]) }), abs(a[pivot][k]) > 0 else { return nil }
            a.swapAt(k, pivot)
            b.swapAt(k, pivot)
            for i in (k + 1)..<n {
                let factor = a[i][k] / a[k][k]
                for j in k..<n { a[i][j] -= factor * a[k][j] }
                b[i] -= factor * b[k]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for k in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[k]
            for j in (k + 1)..<n { sum -= a[k][j] * x[j] }
            x[k] = sum / a[k][k]
        }
        return x.allSatisfy(\.isFinite) ? x : nil
    }
}
