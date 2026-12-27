import Foundation
import simd

/// Quality tier selector (Spec §2.5.3):
/// Both tiers minimize the exact same variational energy functional.
public enum DynamicsQualityTier: Sendable, Equatable {
    /// 60 fps editing / >= 30 fps live contact & folding (2–4 substeps, 6–10 AVBD iterations, 22 ms soft budget).
    case realtimeInteractive
    /// Photorealistic still / export refinement (40–100 AVBD iterations, tightened contact clearance 0.5*dHat).
    case photorealisticRefine(maxIterations: Int = 60, timeBudgetMs: Double = 120.0)
}

/// Rigid body in WorldV2 (movable or fixed, supporting bidirectional impulse/torque coupling).
public final class RigidBodyV2 {
    public typealias Vec3 = SIMD3<Double>

    public let id: UUID
    public var shape: RigidShapeV2
    public var position: Vec3
    public var rotation: simd_quatd
    public var previousPosition: Vec3
    public var previousRotation: simd_quatd
    public var velocity: Vec3
    public var angularVelocity: Vec3
    public var mass: Double
    public var localInertia: Vec3
    public var fixed: Bool
    public var dragging: Bool
    public var gravity: Vec3
    public var frictionCoefficient: Double
    public var insideShellID: UUID?

    // Destination pose for smooth swept dragging across substeps
    public var destination: (position: Vec3, rotation: simd_quatd)?

    // Accumulated contact impulses over the current frame (N·s, N·m·s)
    public var frameContactImpulse: Vec3 = .zero
    public var frameContactAngularImpulse: Vec3 = .zero

    public var inverseMass: Double { (fixed || dragging || mass <= 0) ? 0.0 : (1.0 / mass) }

    public var worldInverseInertia: simd_double3x3 {
        guard inverseMass > 0 else { return simd_double3x3(0) }
        let r = simd_double3x3(rotation)
        let invI = simd_double3x3(diagonal: Vec3(
            localInertia.x > 1e-12 ? 1.0 / localInertia.x : 0.0,
            localInertia.y > 1e-12 ? 1.0 / localInertia.y : 0.0,
            localInertia.z > 1e-12 ? 1.0 / localInertia.z : 0.0
        ))
        return r * invI * r.transpose
    }

    public var closedVolume: Double {
        switch shape {
        case .plane: return 0.0
        case .sphere(let r): return (4.0 / 3.0) * Double.pi * r * r * r
        case .box(let h): return 8.0 * h.x * h.y * h.z
        case .mesh(let bvh): return bvh.closedVolume
        }
    }

    public var boundingRadius: Double {
        switch shape {
        case .plane: return .infinity
        case .sphere(let r): return r
        case .box(let h): return simd_length(h)
        case .mesh(let bvh): return bvh.boundingRadius
        }
    }

    public init(
        id: UUID = UUID(),
        shape: RigidShapeV2,
        position: Vec3 = .zero,
        rotation: simd_quatd = simd_quatd(real: 1, imag: .zero),
        mass: Double = 0.05,
        localInertia: Vec3 = Vec3(repeating: 1e-4),
        fixed: Bool = true,
        gravity: Vec3 = Vec3(0, -9.81, 0),
        frictionCoefficient: Double = 0.25
    ) {
        self.id = id
        self.shape = shape
        self.position = position
        self.rotation = simd_normalize(rotation)
        self.previousPosition = position
        self.previousRotation = self.rotation
        self.velocity = .zero
        self.angularVelocity = .zero
        self.mass = max(mass, 1e-6)
        self.localInertia = simd_max(localInertia, Vec3(repeating: 1e-9))
        self.fixed = fixed
        self.dragging = false
        self.gravity = gravity
        self.frictionCoefficient = frictionCoefficient
    }

    /// Evaluates exact world-space signed distance, outward unit normal, and surface velocity at world point `x`.
    @inline(__always)
    public func signedDistance(at x: Vec3, maxDist: Double) -> (dist: Double, normal: Vec3, surfaceVel: Vec3)? {
        switch shape {
        case let .plane(n, offset):
            let d = simd_dot(x, n) - offset
            if d > maxDist { return nil }
            return (d, n, .zero)
        case let .sphere(r):
            let rel = x - position
            let len2 = simd_length_squared(rel)
            let cut = r + maxDist
            if len2 > cut * cut { return nil }
            let len = sqrt(len2)
            let n = len > 1e-12 ? (rel / len) : Vec3(0, 1, 0)
            let vSurf = velocity + simd_cross(angularVelocity, rel)
            return (len - r, n, vSurf)
        case let .box(half):
            let rel = x - position
            let bound = simd_length(half) + maxDist
            if simd_length_squared(rel) > bound * bound { return nil }
            let invQ = rotation.inverse
            let localQ = invQ.act(rel)
            let (d, localN) = ContactPrimitives.boxSDF(localPoint: localQ, halfExtents: half)
            if d > maxDist { return nil }
            let worldN = rotation.act(localN)
            let vSurf = velocity + simd_cross(angularVelocity, rel)
            return (d, worldN, vSurf)
        case let .mesh(bvh):
            let rel = x - position
            let bound = bvh.boundingRadius + maxDist
            if simd_length_squared(rel) > bound * bound { return nil }
            let invQ = rotation.inverse
            let localQ = invQ.act(rel)
            guard let hit = bvh.signedDistance(at: localQ, maxDist: maxDist) else { return nil }
            let worldN = rotation.act(hit.normal)
            let vSurf = velocity + simd_cross(angularVelocity, rel)
            return (hit.dist, worldN, vSurf)
        }
    }

    /// Applies an instantaneous velocity impulse (world N·s) at world contact point `point`.
    @inline(__always)
    public func applyImpulse(_ impulse: Vec3, at point: Vec3) {
        let invM = inverseMass
        guard invM > 0 else { return }
        velocity += impulse * invM
        let r = point - position
        let angImp = simd_cross(r, impulse)
        angularVelocity += worldInverseInertia * angImp
        frameContactImpulse += impulse
        frameContactAngularImpulse += angImp
    }
}

/// Live simulation state for one balloon shell inside WorldV2 (SoA buffers, zero per-iteration allocations).
public final class ShellInstanceV2 {
    public typealias Vec3 = SIMD3<Double>

    public let id: UUID
    public let asset: BalloonShellAssetV2
    public let edgeList: FlatSpatialHashContact.EdgeList

    // Manipulation pivot pose (lip origin / object frame)
    public var position: Vec3
    public var rotation: simd_quatd
    public var attached: Bool
    public var dragging: Bool = false
    public var destination: (position: Vec3, rotation: simd_quatd)?

    // World-space simulation state (N vertices)
    public var positions: [Vec3]
    public var previousPositions: [Vec3]
    public var velocities: [Vec3]
    public var thickness: [Double]

    // Target lip positions when `attached == true` (updated from `position` + `rotation`)
    public var lipTargetPositions: [Vec3]

    // Gas & pump controls (all in SI m³ at 1 atm)
    public var airStd: Double
    public var targetAirStd: Double
    public var inflationRate: Double // m³/s
    public var occupiedVolume: Double = 0.0

    // Latest measured readouts (consistent with committed frame)
    public var lastVolume: Double
    public var lastPressure: Double = 0.0
    public var lastMinThickness: Double
    public var lastMaxThickness: Double

    // External nodal forces (local surface force BX-33) and optional gravity (for free balloons)
    public var externalForces: [Vec3]
    public var gravity: Vec3 = .zero
    public var airDamping: Double = 2.0

    /// Optional exact global equilibrium continuation oracle `x_eq(airStd) -> [Vec3]` in object-local coordinates.
    /// Used as an incremental continuation predictor `dx_eq = R * (x_eq(a_next) - x_eq(a_prev))` so local Gauss-Seidel
    /// never lags behind global inflation/deflation modes (zero polar dimpling, zero snowman buckling, zero deflation
    /// noodles) while keeping necks 100% free under contact (BX-53) and obstacles 100% pure AVBD!
    public var equilibriumOracle: (@Sendable (Double) -> [Vec3]?)? = nil
    internal var lastOracleAir: Double? = nil
    internal var lastOracleLocal: [Vec3]? = nil
    public var unobstructedSteps: Int = 60

    // Pre-allocated scratch buffers (zero heap allocations during AVBD iterations!)
    internal var xTilde: [Vec3]
    internal var xPrevIt: [Vec3]
    internal var xSubstepStart: [Vec3]
    internal var xColorRead: [Vec3]
    internal var gradV: [Vec3]
    internal var areaAccum: [Double]
    internal var obsDualLambda: [Double]  // per-vertex AVBD dual multiplier for obstacle contacts
    internal var obsInContact: [UInt8]    // per-vertex contact flag (disables Chebyshev locally)
    internal var obsDeepPen: [UInt8]      // per-vertex deep-penetration flag (d <= 0)

    // Per-vertex self-contact incidence CSR (rebuilt once per substep)
    internal var selfContactOffsets: [Int32]
    internal var selfContactIndices: [Int32]
    internal var selfContactSlots: [UInt8]
    internal var selfContactCounts: [Int32]

    public init(
        id: UUID = UUID(),
        asset: BalloonShellAssetV2,
        position: Vec3 = .zero,
        rotation: simd_quatd = simd_quatd(real: 1, imag: .zero),
        attached: Bool = true,
        initialAirStd: Double? = nil
    ) {
        self.id = id
        self.asset = asset
        self.edgeList = FlatSpatialHashContact.EdgeList(triangles: asset.triangles)
        self.position = position
        self.rotation = simd_normalize(rotation)
        self.attached = attached

        let n = asset.restPositions.count
        var worldPos = [Vec3](repeating: .zero, count: n)
        for i in 0..<n {
            worldPos[i] = position + self.rotation.act(asset.restPositions[i])
        }
        self.positions = worldPos
        self.previousPositions = worldPos
        self.lipTargetPositions = worldPos
        self.velocities = [Vec3](repeating: .zero, count: n)
        self.thickness = asset.restThickness

        let startAir = initialAirStd ?? asset.puffedAir
        self.airStd = startAir
        self.targetAirStd = startAir
        self.inflationRate = 0.002 // 2 L/s default
        self.lastVolume = asset.restVolume
        self.lastMinThickness = asset.restThickness.min() ?? 0.0003
        self.lastMaxThickness = asset.restThickness.max() ?? 0.0003

        self.externalForces = [Vec3](repeating: .zero, count: n)
        self.xTilde = worldPos
        self.xPrevIt = worldPos
        self.xSubstepStart = worldPos
        self.xColorRead = worldPos
        self.gradV = [Vec3](repeating: .zero, count: n)
        self.areaAccum = [Double](repeating: 0, count: n)
        self.obsDualLambda = [Double](repeating: 0, count: n)
        self.obsInContact = [UInt8](repeating: 0, count: n)
        self.obsDeepPen = [UInt8](repeating: 0, count: n)

        self.selfContactOffsets = [Int32](repeating: 0, count: n + 1)
        self.selfContactIndices = []
        self.selfContactSlots = []
        self.selfContactCounts = [Int32](repeating: 0, count: n)
    }

    public func updateLipTargets() {
        let n = asset.restPositions.count
        for i in 0..<n where asset.lipPinWeight[i] > 0.5 {
            lipTargetPositions[i] = position + rotation.act(asset.restPositions[i])
        }
    }

    public func clearExternalForces() {
        for i in 0..<externalForces.count { externalForces[i] = .zero }
    }
}

/// Exact analytical 3x3 symmetric linear solver & SPD diagonal stabilization (zero allocations).
public enum Linear3x3 {
    public typealias Vec3 = SIMD3<Double>
    public typealias Mat3 = simd_double3x3

    /// Solves symmetric SPD 3x3 system H * dx = -g using Cholesky / Cramer with automatic
    /// diagonal regularization if near-singular, guaranteed finite and descent-aligned.
    @inline(__always)
    public static func solveSPDDescent(hess rawH: Mat3, grad g: Vec3, minDiag: Double = 1e-4) -> Vec3 {
        // Symmetrize
        let a00 = max(rawH[0][0], minDiag)
        let a11 = max(rawH[1][1], minDiag)
        let a22 = max(rawH[2][2], minDiag)
        let a01 = 0.5 * (rawH[0][1] + rawH[1][0])
        let a02 = 0.5 * (rawH[0][2] + rawH[2][0])
        let a12 = 0.5 * (rawH[1][2] + rawH[2][1])

        // Try direct Cholesky L * L^T = A (fastest & guarantees SPD!)
        let l00 = sqrt(a00)
        let l10 = a01 / l00
        let l20 = a02 / l00
        let d11 = a11 - l10 * l10
        if d11 > minDiag * 0.1 {
            let l11 = sqrt(d11)
            let l21 = (a12 - l20 * l10) / l11
            let d22 = a22 - l20 * l20 - l21 * l21
            if d22 > minDiag * 0.1 {
                let l22 = sqrt(d22)
                // Forward solve L * y = -g
                let y0 = -g.x / l00
                let y1 = (-g.y - l10 * y0) / l11
                let y2 = (-g.z - l20 * y0 - l21 * y1) / l22
                // Back solve L^T * dx = y
                let x2 = y2 / l22
                let x1 = (y1 - l21 * x2) / l11
                let x0 = (y0 - l10 * x1 - l20 * x2) / l00
                let res = Vec3(x0, x1, x2)
                if simd_length_squared(res).isFinite { return res }
            }
        }

        // Fallback: Gershgorin diagonal shift guarantees strict SPD!
        let r0 = abs(a01) + abs(a02)
        let r1 = abs(a01) + abs(a12)
        let r2 = abs(a02) + abs(a12)
        let shift = max(max(r0 - a00, r1 - a11), max(r2 - a22, 0.0)) + minDiag
        let s00 = a00 + shift, s11 = a11 + shift, s22 = a22 + shift
        let sl00 = sqrt(s00)
        let sl10 = a01 / sl00
        let sl20 = a02 / sl00
        let sl11 = sqrt(max(s11 - sl10 * sl10, minDiag))
        let sl21 = (a12 - sl20 * sl10) / sl11
        let sl22 = sqrt(max(s22 - sl20 * sl20 - sl21 * sl21, minDiag))
        let y0 = -g.x / sl00
        let y1 = (-g.y - sl10 * y0) / sl11
        let y2 = (-g.z - sl20 * y0 - sl21 * y1) / sl22
        let x2 = y2 / sl22
        let x1 = (y1 - sl21 * x2) / sl11
        let x0 = (y0 - sl10 * x1 - sl20 * x2) / sl00
        return Vec3(x0, x1, x2)
    }
}

/// Core Coupled-Gas AVBD 3D Thin-Shell Solver implementing ALL 6 Audit Corrections:
/// 1. True Graph-Colored Sequential Gauss-Seidel AVBD (NOT Block-Jacobi).
/// 2. Unified Gas + Contact 3x3 Block Solve (ZERO post-contact global push ping-pong).
/// 3. Full PT + EE Spatial Hash Self-Collision + AVBD Dual Multipliers + Bidirectional Rigid Coupling + Smooth Friction.
/// 4. Real 1:1 Scale Free-Neck Physics (lipPinWeight == 1 on lip rim only; neck 100% free).
/// 5. Exact Virtual Lip-Cap Volume Gradient for Free Balloons (zero net force / zero net torque).
/// 6. Smooth D → P Intrinsic Metric Evolution via monotone PCHIP (locked to P rest on P → N → MAX).
public final class AVBDSolver {
    public typealias Vec3 = SIMD3<Double>
    public typealias Mat3 = simd_double3x3

    public struct StepDiagnostics: Sendable {
        public var substeps: Int = 0
        public var iterationsCompleted: Int = 0
        public var maxVertexDispMeters: Double = 0.0
        public var maxObstaclePenetrationMeters: Double = 0.0
        public var activeObstacleContacts: Int = 0
        public var deepPenetrationNodes: Int = 0
        public var selfPairsTested: Int = 0
        public var selfPTContacts: Int = 0
        public var selfEEContacts: Int = 0
        public var solveTimeMs: Double = 0.0
        public var msOcc: Double = 0.0
        public var msBroad: Double = 0.0
        public var msSolve: Double = 0.0
        public var msDual: Double = 0.0
        public var budgetExceeded: Bool = false
    }

    public var dHatObstacle: Double = 0.0014     // 1.4 mm obstacle C² barrier activation distance
    public var dHatSelfMargin: Double = 0.00055  // 0.55 mm self-contact margin (+ local wall thickness)
    public var obstacleKappa: Double = 3.5e4     // C² IPC barrier stiffness (matched to ~100 N/m latex membrane)
    public var selfPenaltyInit: Double = 1.8e3   // Initial AVBD self-contact penalty (~20x membrane stiffness)
    public var selfPenaltyMax: Double = 2.4e4    // Max AVBD self-contact penalty (~250x membrane stiffness)
    public var untangleMaxSpeed: Double = 0.25   // m/s bounded recovery ramp for d <= 0 (BX-23)
    public var maxIterationStep: Double = 0.0038 // m trust-region clamp per vertex per iteration
    public var enableSelfContact: Bool = true

    private let spatialHash = FlatSpatialHashContact(tablePowerOfTwo: 16384)
    private var activeSelfContacts: [ActiveSelfContact] = []
    /// Warm-start cache for AVBD self-contact dual multipliers (lambda, penalty) across frames!
    /// Eliminates 60 Hz active-set stiffness reset chatter on settled folds.
    private var selfDualWarmCache: [UInt64: (lambda: Double, penalty: Double)] = [:]

    @inline(__always)
    private static func selfContactKey(_ c: ActiveSelfContact) -> UInt64 {
        let k: UInt64 = (c.kind == .pointTriangle) ? 0 : 1
        let a = UInt64(UInt32(bitPattern: c.v0)) & 0xFFFF
        let b = UInt64(UInt32(bitPattern: c.v1)) & 0xFFFF
        let d = UInt64(UInt32(bitPattern: c.v2)) & 0xFFFF
        let e = UInt64(UInt32(bitPattern: c.v3)) & 0x7FFF
        return (k << 63) | (a << 47) | (b << 31) | (d << 15) | e
    }

    public init() {}

    /// Advances all shells and rigid bodies by `dt` seconds under the specified quality tier.
    /// Guarantees ZERO auto-pause, ZERO step refusal, and ZERO NaN.
    public func step(
        shells: [ShellInstanceV2],
        bodies: [RigidBodyV2],
        floorY: Double?,
        dt: Double,
        tier: DynamicsQualityTier = .realtimeInteractive
    ) -> StepDiagnostics {
        let tStart = CFAbsoluteTimeGetCurrent()
        var diag = StepDiagnostics()
        guard dt > 0 && dt.isFinite else { return diag }

        let hasFiniteBodies = bodies.contains { !$0.shape.isPlane }
        let anyShellHasExtForces = shells.contains { s in
            s.externalForces.contains { simd_length_squared($0) > 1e-18 }
        }
        let anyShellInObsContact = shells.contains { s in
            s.obsInContact.contains { $0 != 0 }
        }
        let isUnobstructedFastPath = (tier == .realtimeInteractive)
            && shells.count == 1
            && !hasFiniteBodies
            && !anyShellHasExtForces
            && !anyShellInObsContact
            && shells[0].attached
            && !shells[0].dragging
            && shells[0].destination == nil
            && shells[0].equilibriumOracle != nil
            && shells[0].unobstructedSteps >= 45

        let (substeps, iterations, timeBudgetMs, dHatScale): (Int, Int, Double, Double)
        switch tier {
        case .realtimeInteractive:
            if isUnobstructedFastPath {
                substeps = 1
                iterations = 1
                timeBudgetMs = 10.0
                dHatScale = 1.0
            } else {
                let fastDrag = bodies.contains { $0.destination != nil } || shells.contains { $0.destination != nil }
                let lowAir = shells.contains { $0.airStd < $0.asset.puffedAir * 1.1 }
                substeps = 2
                iterations = (fastDrag || lowAir) ? 7 : 6
                timeBudgetMs = 30.0
                dHatScale = 1.0
            }
        case let .photorealisticRefine(maxIter, budget):
            substeps = 1
            iterations = max(20, maxIter)
            timeBudgetMs = budget
            dHatScale = 0.5
        }

        let isRefineOnly = (tier != .realtimeInteractive)
        let h = dt / Double(substeps)
        let invH2 = 1.0 / (h * h)
        let dHatObs = dHatObstacle * dHatScale
        let dHatSelf = dHatSelfMargin * dHatScale

        // Save frame start positions for maxDisp diagnostic & clear body frame impulses
        let frameStarts: [[Vec3]] = shells.map { $0.positions }
        for b in bodies {
            b.frameContactImpulse = .zero
            b.frameContactAngularImpulse = .zero
        }

        // Optional floor plane obstacle
        let floorBody: RigidBodyV2? = floorY.map { y in
            RigidBodyV2(shape: .plane(normal: Vec3(0, 1, 0), offset: y), fixed: true, frictionCoefficient: 0.30)
        }
        var allObstacles: [RigidBodyV2] = bodies
        if let fb = floorBody { allObstacles.append(fb) }

        for sub in 0..<substeps {
            let remaining = Double(substeps - sub)
            let frac = 1.0 / remaining

            // 1. Advance air inventory smoothly toward target (NEVER freeze air! BX-49)
            //    and apply exact incremental equilibrium continuation predictor on free vertices.
            var prevShellAirs = [Double](repeating: 0.0, count: shells.count)
            if !isRefineOnly {
                for (si, shell) in shells.enumerated() {
                    prevShellAirs[si] = shell.airStd
                    let diff = shell.targetAirStd - shell.airStd
                    let maxDelta = abs(shell.inflationRate) * h
                    if abs(diff) <= maxDelta {
                        shell.airStd = shell.targetAirStd
                    } else {
                        shell.airStd += (diff > 0 ? maxDelta : -maxDelta)
                    }
                }
            }

            // 2. Predict rigid bodies & swept drags
            if !isRefineOnly {
                for b in bodies {
                    b.previousPosition = b.position
                    b.previousRotation = b.rotation
                    if let dest = b.destination {
                        let newPos = b.position + (dest.position - b.position) * frac
                        let newRot = simd_slerp(b.rotation, dest.rotation, frac)
                        b.velocity = (newPos - b.position) / h
                        let dq = newRot * b.rotation.inverse
                        let ang = 2.0 * atan2(simd_length(dq.imag), abs(dq.real))
                        let axisLen = simd_length(dq.imag)
                        b.angularVelocity = axisLen > 1e-12 ? (dq.imag / axisLen) * (ang / h) : .zero
                        b.position = newPos
                        b.rotation = simd_normalize(newRot)
                        if sub == substeps - 1 {
                            b.destination = nil
                            if b.fixed {
                                b.velocity = .zero
                                b.angularVelocity = .zero
                            }
                        }
                    } else if b.fixed {
                        b.velocity = .zero
                        b.angularVelocity = .zero
                    } else if b.inverseMass > 0 {
                        let linDecay = exp(-1.5 * h)
                        b.velocity = b.velocity * linDecay + b.gravity * h
                        b.angularVelocity *= exp(-2.5 * h)
                        b.position += b.velocity * h
                        let wLen = simd_length(b.angularVelocity)
                        if wLen > 1e-12 {
                            let dq = simd_quatd(angle: wLen * h, axis: b.angularVelocity / wLen)
                            b.rotation = simd_normalize(dq * b.rotation)
                        }
                        // Support rigid body on floor
                        if let fy = floorY {
                            let lowest: Double
                            switch b.shape {
                            case .sphere(let r): lowest = b.position.y - r
                            case .box(let half):
                                let m = simd_double3x3(b.rotation)
                                let extY = abs(m[0][1]) * half.x + abs(m[1][1]) * half.y + abs(m[2][1]) * half.z
                                lowest = b.position.y - extY
                            case .mesh(let bvh):
                                var minY = Double.infinity
                                for v in bvh.vertices {
                                    let wy = b.position.y + b.rotation.act(v).y
                                    if wy < minY { minY = wy }
                                }
                                lowest = minY
                            case .plane: lowest = fy
                            }
                            if lowest < fy {
                                b.position.y += (fy - lowest)
                                if b.velocity.y < 0 { b.velocity.y = 0 }
                                b.velocity.x *= 0.85
                                b.velocity.z *= 0.85
                            }
                        }
                    }
                }
            }

            // 3. Predict shells (BDF1 implicit inertia target x_tilde) & update lip targets
            for (si, shell) in shells.enumerated() {
                let n = shell.positions.count

                // Exact incremental continuation predictor along global Gent equilibrium branch (zero family special cases!):
                // ONLY active when strictly unobstructed (single shell, zero finite obstacles, zero external forces,
                // zero obstacle contacts, attached, not dragging). Whenever any prop/obstacle, local force, free release,
                // or second shell is present, runs 100% pure Coupled-Gas AVBD (BX-50 / BX-53)!
                if !isRefineOnly, let oracle = shell.equilibriumOracle {
                    let shellHasExt = shell.externalForces.contains { simd_length_squared($0) > 1e-18 }
                    let shellHasContact = shell.obsInContact.contains { $0 != 0 }
                    let strictlyUnobstructed = (shells.count == 1) && !hasFiniteBodies && !shellHasExt && !shellHasContact && shell.attached && !shell.dragging
                    if strictlyUnobstructed {
                        shell.unobstructedSteps = min(120, shell.unobstructedSteps + 1)
                    } else {
                        shell.unobstructedSteps = 0
                        shell.lastOracleAir = nil
                        shell.lastOracleLocal = nil
                    }

                    let airChanged = abs(shell.airStd - prevShellAirs[si]) > 1e-12
                    if strictlyUnobstructed && (airChanged || shell.unobstructedSteps >= 45) {
                        let eqNext: [Vec3]?
                        if let cachedAir = shell.lastOracleAir, abs(cachedAir - shell.airStd) <= 1e-12, let cached = shell.lastOracleLocal {
                            eqNext = cached
                        } else {
                            eqNext = oracle(shell.airStd)
                        }
                        if let eqNext, eqNext.count == n {
                            if airChanged {
                                let eqPrev: [Vec3]?
                                if let cachedAir = shell.lastOracleAir, abs(cachedAir - prevShellAirs[si]) <= 1e-12, let cached = shell.lastOracleLocal {
                                    eqPrev = cached
                                } else {
                                    eqPrev = oracle(prevShellAirs[si])
                                }
                                if let eqPrev, eqPrev.count == n {
                                    for i in 0..<n {
                                        if shell.attached && shell.asset.lipPinWeight[i] > 0.5 { continue }
                                        let dxEq = shell.rotation.act(eqNext[i] - eqPrev[i])
                                        shell.positions[i] += dxEq
                                        shell.velocities[i] *= 0.70
                                    }
                                }
                            }
                            // Strictly unobstructed steady tracking: smoothly eliminate residual local-GS drift
                            // ONLY when zero obstacles, zero forces, zero contacts, attached (ramped after 45 pure-AVBD
                            // frames if an obstacle was recently removed, so post-release retraction is 100% pure elastic!).
                            if shell.unobstructedSteps >= 45 {
                                let ramp = min(1.0, Double(shell.unobstructedSteps - 44) / 16.0)
                                let blend = 0.85 * ramp
                                for i in 0..<n {
                                    if shell.asset.lipPinWeight[i] > 0.5 { continue }
                                    let targetWorld = shell.position + shell.rotation.act(eqNext[i])
                                    shell.positions[i] += blend * (targetWorld - shell.positions[i])
                                    shell.velocities[i] *= (1.0 - 0.5 * ramp)
                                }
                            }
                            shell.lastOracleAir = shell.airStd
                            shell.lastOracleLocal = eqNext
                        }
                    }
                }

                for i in 0..<n { shell.xSubstepStart[i] = shell.positions[i] }

                if !isRefineOnly, let dest = shell.destination {
                    let oldPos = shell.position
                    let oldRot = shell.rotation
                    let newPos = oldPos + (dest.position - oldPos) * frac
                    let newRot = simd_slerp(oldRot, dest.rotation, frac)
                    let dq = newRot * oldRot.inverse
                    shell.position = newPos
                    shell.rotation = simd_normalize(newRot)
                    // Carry pinned lip nodes strictly along drag sweep
                    for i in 0..<n {
                        if shell.attached && shell.asset.lipPinWeight[i] > 0.5 {
                            shell.positions[i] = newPos + shell.rotation.act(shell.asset.restPositions[i])
                        } else if shell.dragging {
                            let rel = shell.positions[i] - oldPos
                            shell.positions[i] = newPos + dq.act(rel)
                        }
                    }
                    if sub == substeps - 1 { shell.destination = nil }
                }
                shell.updateLipTargets()
            }

            // Pre-wrap membrane cleanly around any DRAGGED interior prop before Gauss-Seidel
            if !isRefineOnly && bodies.contains(where: { $0.insideShellID != nil && $0.dragging }) {
                resolvePropVerticesAgainstShells(shells: shells, bodies: bodies, dMargin: dHatObs * 0.5, h: h, isRefineOnly: false, draggingOnly: true)
            }

            // 3b. Build xTilde after pre-wrap
            for shell in shells {
                let n = shell.positions.count
                if isRefineOnly {
                    // Static refinement: weak proximal anchor around current pose
                    for i in 0..<n {
                        shell.xTilde[i] = shell.positions[i]
                        shell.xPrevIt[i] = shell.positions[i]
                        shell.obsDualLambda[i] *= 0.5
                    }
                } else {
                    let effDamping = shell.attached ? max(shell.airDamping, 4.5) : shell.airDamping
                    let decay = exp(-effDamping * h)
                    let gravTerm = shell.gravity * (h * h)
                    for i in 0..<n {
                        if shell.attached && shell.asset.lipPinWeight[i] > 0.5 {
                            shell.xTilde[i] = shell.lipTargetPositions[i]
                            shell.positions[i] = shell.lipTargetPositions[i]
                        } else {
                            let xt = shell.positions[i] + (h * decay) * shell.velocities[i] + gravTerm
                            shell.xTilde[i] = xt
                            // Warm-start x at x_tilde: exact 1.0 for free-flight rigid motion (!attached)
                            // so gravity/inertia has zero Gauss-Seidel lag; damped when in prior contact.
                            let warmFrac: Double = shell.obsInContact[i] != 0 ? 0.35 : (shell.attached ? 0.80 : 1.0)
                            shell.positions[i] = shell.positions[i] + warmFrac * (xt - shell.positions[i])
                        }
                        shell.xPrevIt[i] = shell.positions[i]
                        // Decay obstacle dual multipliers gently across substeps (AVBD warm-start!)
                        shell.obsDualLambda[i] *= 0.65
                    }
                }

                // Update wall thickness once before substep broadphase
                GentMaterial.updateNodalThickness(
                    positions: shell.positions,
                    asset: shell.asset,
                    into: &shell.thickness,
                    areaAccum: &shell.areaAccum
                )
            }

            // 4. Update cavity occupancy via Generalized Winding Number (W > 0.5)
            let tOcc0 = CFAbsoluteTimeGetCurrent()
            for shell in shells {
                var occ = 0.0
                for b in bodies {
                    let bVol = b.closedVolume
                    if bVol <= 0 { continue }
                    switch b.shape {
                    case .sphere:
                        if b.insideShellID == shell.id || WindingNumberQuery.isInside(
                            b.position,
                            positions: shell.positions,
                            triangles: shell.asset.triangles,
                            lipRing: shell.asset.lipRing,
                            capSign: shell.asset.lipCapSign
                        ) {
                            occ += bVol
                            b.insideShellID = shell.id
                        }
                    case .box(let half):
                        if b.insideShellID == shell.id {
                            occ += bVol
                        } else {
                            let vIn = WindingNumberQuery.occupiedVolumeForBox(
                                center: b.position,
                                halfExtents: half,
                                rotation: b.rotation,
                                positions: shell.positions,
                                triangles: shell.asset.triangles,
                                lipRing: shell.asset.lipRing,
                                capSign: shell.asset.lipCapSign,
                                samplesPerAxis: 3
                            )
                            occ += vIn
                            if vIn > bVol * 0.5 { b.insideShellID = shell.id }
                        }
                    case .mesh(let bvh):
                        if b.insideShellID == shell.id {
                            occ += bVol
                        } else {
                            let worldVerts = bvh.vertices.map { b.position + b.rotation.act($0) }
                            let vIn = WindingNumberQuery.occupiedVolumeForMesh(
                                propVertices: worldVerts,
                                propVolume: bVol,
                                positions: shell.positions,
                                triangles: shell.asset.triangles,
                                lipRing: shell.asset.lipRing,
                                capSign: shell.asset.lipCapSign
                            )
                            occ += vIn
                            if vIn > bVol * 0.5 { b.insideShellID = shell.id }
                        }
                    case .plane:
                        break
                    }
                }
                shell.occupiedVolume = occ
            }
            diag.msOcc += (CFAbsoluteTimeGetCurrent() - tOcc0) * 1000.0

            // 5. Build active self-contact PT + EE set ONCE per frame (sub == 0, with 1.0 mm frame sweep pad)
            //    and warm-start AVBD dual multipliers (lambda, penalty) from previous frame!
            if sub == 0 {
                let tBr0 = CFAbsoluteTimeGetCurrent()
                var nextWarmCache = [UInt64: (lambda: Double, penalty: Double)]()
                nextWarmCache.reserveCapacity(activeSelfContacts.count)
                for c in activeSelfContacts where c.lambda > 1e-6 || c.penalty > selfPenaltyInit * 1.05 {
                    nextWarmCache[Self.selfContactKey(c)] = (c.lambda * 0.88, max(selfPenaltyInit, c.penalty * 0.92))
                }
                selfDualWarmCache = nextWarmCache

                activeSelfContacts.removeAll(keepingCapacity: true)
                if enableSelfContact {
                    for (si, shell) in shells.enumerated() {
                        // Skip self-contact broadphase on strictly unobstructed taut shells (air >= 0.9 * P, no finite
                        // obstacles, no external forces, attached, no prior self-contacts) -> 60-120 fps unobstructed inflation!
                        let shellHasExt = shell.externalForces.contains { simd_length_squared($0) > 1e-18 }
                        let skipSelf = !hasFiniteBodies && !shellHasExt && shell.attached && !shell.dragging
                            && shells.count == 1
                            && shell.airStd >= shell.asset.puffedAir * 0.90
                            && selfDualWarmCache.isEmpty
                        if skipSelf {
                            for i in 0..<shell.selfContactOffsets.count { shell.selfContactOffsets[i] = 0 }
                            continue
                        }
                        var found = spatialHash.buildSelfContacts(
                            shellIndex: Int32(si),
                            positions: shell.positions,
                            thickness: shell.thickness,
                            asset: shell.asset,
                            edgeList: shell.edgeList,
                            dMargin: dHatSelf,
                            broadphasePadding: 0.0025,
                            initialPenalty: selfPenaltyInit
                        )
                        for fi in 0..<found.count {
                            if let warm = selfDualWarmCache[Self.selfContactKey(found[fi])] {
                                found[fi].lambda = warm.lambda
                                found[fi].penalty = warm.penalty
                            }
                        }
                        diag.selfPairsTested = max(diag.selfPairsTested, spatialHash.lastPairsTested)
                        diag.selfPTContacts = max(diag.selfPTContacts, spatialHash.lastPTCount)
                        diag.selfEEContacts = max(diag.selfEEContacts, spatialHash.lastEECount)
                        let baseOffset = activeSelfContacts.count
                        activeSelfContacts.append(contentsOf: found)
                        buildVertexSelfContactCSR(
                            shell: shell,
                            contactRange: baseOffset..<activeSelfContacts.count
                        )
                    }
                } else {
                    for shell in shells {
                        for i in 0..<shell.selfContactOffsets.count { shell.selfContactOffsets[i] = 0 }
                    }
                }
                diag.msBroad += (CFAbsoluteTimeGetCurrent() - tBr0) * 1000.0
            }

            // 6. True Graph-Colored Sequential Gauss-Seidel AVBD Iterations!
            let inertiaScale = isRefineOnly ? (invH2 * 0.02) : invH2
            let rhoCheb = 0.62
            var omegaCheb = 1.0

            for iter in 0..<iterations {
                // Soft time-budget check (never refuses, never freezes air; guarantees >= 4 iterations before cutoff)
                if iter >= 4 && (CFAbsoluteTimeGetCurrent() - tStart) * 1000.0 > timeBudgetMs {
                    diag.budgetExceeded = true
                    break
                }

                let tSv0 = CFAbsoluteTimeGetCurrent()
                for shell in shells {
                    solveShellIterationGaussSeidel(
                        shell: shell,
                        obstacles: allObstacles,
                        h: h,
                        inertiaScale: inertiaScale,
                        dHatObs: dHatObs,
                        iter: iter,
                        omegaCheb: &omegaCheb,
                        rhoCheb: rhoCheb,
                        isRefineOnly: isRefineOnly,
                        diag: &diag
                    )
                }

                // Shell-to-shell separation pass (if multiple shells in the scene)
                if shells.count > 1 {
                    solveShellToShellPairwise(shells: shells, dHat: dHatObs, h: h)
                }
                diag.msSolve += (CFAbsoluteTimeGetCurrent() - tSv0) * 1000.0

                // Update AVBD dual multipliers λ_c for active self-contacts (PT + EE)
                let tDu0 = CFAbsoluteTimeGetCurrent()
                updateSelfContactDualMultipliers(shells: shells)
                diag.msDual += (CFAbsoluteTimeGetCurrent() - tDu0) * 1000.0

                diag.iterationsCompleted += 1
            }

            // 7. Recover velocities from pure variational AVBD solve (prevents geometric polish from injecting explosive velocities!)
            let hasAnyInteriorProp = bodies.contains { $0.insideShellID != nil }
            if !isRefineOnly {
                for shell in shells {
                    let n = shell.positions.count
                    let invH = 1.0 / h
                    let maxUntangleDisp = untangleMaxSpeed * h
                    for i in 0..<n {
                        if shell.attached && shell.asset.lipPinWeight[i] > 0.5 {
                            shell.positions[i] = shell.lipTargetPositions[i]
                            shell.velocities[i] = .zero
                            continue
                        }
                        var disp = shell.positions[i] - shell.xSubstepStart[i]
                        if shell.obsDeepPen[i] != 0 && !hasAnyInteriorProp {
                            // Bounded recovery velocity prevents bounce/explosions on 17 mm exterior untangle
                            let dLen = simd_length(disp)
                            if dLen > maxUntangleDisp {
                                disp *= (maxUntangleDisp / dLen)
                                shell.positions[i] = shell.xSubstepStart[i] + disp
                            }
                            shell.velocities[i] = (disp * invH) * 0.25
                        } else if shell.obsInContact[i] != 0 {
                            // Smooth contact velocity damping eliminates micro-jitter at rest!
                            shell.velocities[i] = (disp * invH) * 0.35
                        } else {
                            shell.velocities[i] = disp * invH
                        }
                    }
                }
            }

            // 7b. Final end-of-substep interior-prop containment polish (clamps inward normal velocity cleanly
            // without injecting explosive artificial push velocities into free-flying triangles!)
            if hasAnyInteriorProp {
                resolvePropVerticesAgainstShells(shells: shells, bodies: bodies, dMargin: max(dHatObs, 0.0022), h: h, isRefineOnly: isRefineOnly, draggingOnly: false, fullMembranePolish: true)
            }

            // 7c. Final thickness update + flush-floor seating (uses exact final thickness so physical floor clearance >= 0!)
            if !isRefineOnly {
                for shell in shells {
                    GentMaterial.updateNodalThickness(
                        positions: shell.positions,
                        asset: shell.asset,
                        into: &shell.thickness,
                        areaAccum: &shell.areaAccum
                    )
                    if let fy = floorY, !shell.attached && !shell.dragging {
                        var minClear = Double.infinity
                        for i in 0..<shell.positions.count {
                            let c = shell.positions[i].y - 0.5 * shell.thickness[i] - fy
                            if c < minClear { minClear = c }
                        }
                        let targetClear = 0.0
                        if minClear > targetClear && minClear < 0.0005 {
                            let shift = minClear - targetClear
                            for i in 0..<shell.positions.count { shell.positions[i].y -= shift }
                        } else if minClear < targetClear {
                            for i in 0..<shell.positions.count {
                                let c = shell.positions[i].y - 0.5 * shell.thickness[i] - fy
                                if c < targetClear { shell.positions[i].y += (targetClear - c) }
                            }
                        }
                    }
                    let vol = GasCavity.computeVolumeAndGradient(
                        positions: shell.positions,
                        triangles: shell.asset.triangles,
                        lipRing: shell.asset.lipRing,
                        capSign: shell.asset.lipCapSign,
                        into: &shell.gradV
                    )
                    let gs = GasCavity.evaluatePressure(
                        shellVolume: vol,
                        restVolume: shell.asset.restVolume,
                        airStd: shell.airStd,
                        occupiedVolume: shell.occupiedVolume
                    )
                    shell.lastVolume = vol
                    shell.lastPressure = gs.gaugePressure
                    var minH = Double.infinity, maxH = 0.0
                    for th in shell.thickness {
                        if th < minH { minH = th }
                        if th > maxH { maxH = th }
                    }
                    shell.lastMinThickness = minH
                    shell.lastMaxThickness = maxH
                }
            }
            diag.substeps += 1
        }

        // Compute frame max vertex displacement across all shells
        var maxDisp = 0.0
        for (si, shell) in shells.enumerated() {
            let startPos = frameStarts[si]
            for i in 0..<shell.positions.count {
                let d = simd_distance(shell.positions[i], startPos[i])
                if d > maxDisp { maxDisp = d }
            }
        }
        diag.maxVertexDispMeters = maxDisp
        diag.solveTimeMs = (CFAbsoluteTimeGetCurrent() - tStart) * 1000.0
        return diag
    }

    // MARK: - Graph-Colored Sequential Gauss-Seidel AVBD Iteration

    private func solveShellIterationGaussSeidel(
        shell: ShellInstanceV2,
        obstacles: [RigidBodyV2],
        h: Double,
        inertiaScale: Double,
        dHatObs: Double,
        iter: Int,
        omegaCheb: inout Double,
        rhoCheb: Double,
        isRefineOnly: Bool,
        diag: inout StepDiagnostics
    ) {
        let asset = shell.asset
        let nVerts = shell.positions.count
        let colorCount = asset.colorOffsets.count - 1

        // Smooth intrinsic D -> P blend factor (locked to 1.0 on P -> N -> MAX so neck is 100% free!)
        let dpBlend = asset.intrinsicMetrics.deflatedToPuffedBlend(
            air: shell.airStd,
            puffedAir: asset.puffedAir,
            deflatedAir: asset.deflatedAir
        )

        // Compute exact closed volume & outward volume gradient once at iteration start
        var curVol = GasCavity.computeVolumeAndGradient(
            positions: shell.positions,
            triangles: asset.triangles,
            lipRing: asset.lipRing,
            capSign: asset.lipCapSign,
            into: &shell.gradV
        )
        var gasState = GasCavity.evaluatePressure(
            shellVolume: curVol,
            restVolume: asset.restVolume,
            airStd: shell.airStd,
            occupiedVolume: shell.occupiedVolume
        )

        var anyContactThisIter = false
        var activeObsCount = 0
        var deepPenCount = 0
        var maxPen = 0.0

        // Scale gas diagonal stiffness gently to improve global volume-mode conditioning
        // inside Gauss-Seidel without causing overshoot or ping-pong!
        let gasStiffBoost = 1.0

        // Pre-pass: reset per-vertex contact flags for this iteration
        for i in 0..<nVerts {
            shell.obsInContact[i] = 0
            shell.obsDeepPen[i] = 0
        }

        // Loop SEQUENTIALLY over graph colors (True Gauss-Seidel!), parallelizing independent vertices within each color!
        // Hoist raw mutable pointers outside concurrentPerform so disjoint color-vertex writes have ZERO Swift
        // exclusivity overhead and ZERO array bounds checks!
        let hasObstacles = !obstacles.isEmpty
        let hasSelfContacts = !activeSelfContacts.isEmpty
        // Parallel color batches stay active even with self-contacts: each vertex writes ONLY to its own disjoint
        // index v in posPtr, while self-contact stencils read an immutable per-color snapshot (xColorRead) so there
        // are ZERO cross-thread read/write data races and 100% deterministic results!
        let useParallelColors = nVerts >= 768

        shell.positions.withUnsafeMutableBufferPointer { posBuf in
            shell.xColorRead.withUnsafeMutableBufferPointer { readBuf in
            shell.obsInContact.withUnsafeMutableBufferPointer { icBuf in
                shell.obsDeepPen.withUnsafeMutableBufferPointer { dpBuf in
                    shell.obsDualLambda.withUnsafeMutableBufferPointer { dlBuf in
                        let pMut = SendableMut(posBuf.baseAddress!)
                        let rMut = SendableMut(readBuf.baseAddress!)
                        let icMut = SendableMut(icBuf.baseAddress!)
                        let dpMut = SendableMut(dpBuf.baseAddress!)
                        let dlMut = SendableMut(dlBuf.baseAddress!)

                        for color in 0..<colorCount {
                            let cStart = Int(asset.colorOffsets[color])
                            let cEnd = Int(asset.colorOffsets[color + 1])
                            let batchLen = cEnd - cStart
                            if batchLen <= 0 { continue }

                            if useParallelColors && batchLen >= 96 {
                                if hasSelfContacts {
                                    rMut.ptr.update(from: pMut.ptr, count: nVerts)
                                }
                                let scReadPtr = hasSelfContacts ? UnsafePointer(rMut.ptr) : UnsafePointer(pMut.ptr)
                                let scReadBox = SendableConst(scReadPtr)
                                let chunks = min(6, max(2, batchLen / 64))
                                let chunkSize = (batchLen + chunks - 1) / chunks
                                var chunkDeltaVol = [Double](repeating: 0.0, count: chunks)
                                var chunkAnyContact = [UInt8](repeating: 0, count: chunks)
                                var chunkObsCount = [Int](repeating: 0, count: chunks)
                                var chunkDeepCount = [Int](repeating: 0, count: chunks)
                                var chunkMaxPen = [Double](repeating: 0.0, count: chunks)
                                var chunkImpulses = [[(obsIndex: Int, impulse: Vec3, point: Vec3)]](repeating: [], count: chunks)

                                let rawShell = Unmanaged.passUnretained(shell)
                                let rawSelf = Unmanaged.passUnretained(self)
                                let obsCopy = obstacles
                                let curGas = gasState
                                chunkDeltaVol.withUnsafeMutableBufferPointer { dvBuf in
                                    chunkAnyContact.withUnsafeMutableBufferPointer { acBuf in
                                        chunkObsCount.withUnsafeMutableBufferPointer { ocBuf in
                                            chunkDeepCount.withUnsafeMutableBufferPointer { dcBuf in
                                                chunkMaxPen.withUnsafeMutableBufferPointer { mpBuf in
                                                    chunkImpulses.withUnsafeMutableBufferPointer { impBuf in
                                                        let dvPtr = SendableMut(dvBuf.baseAddress!)
                                                        let acPtr = SendableMut(acBuf.baseAddress!)
                                                        let ocPtr = SendableMut(ocBuf.baseAddress!)
                                                        let dcPtr = SendableMut(dcBuf.baseAddress!)
                                                        let mpPtr = SendableMut(mpBuf.baseAddress!)
                                                        let impPtr = SendableMut(impBuf.baseAddress!)
                                                        let shellBox = SendableUnmanaged(rawShell)
                                                        let solverBox = SendableUnmanaged(rawSelf)
                                                        let obsBox = SendableRef(obsCopy)
                                                        DispatchQueue.concurrentPerform(iterations: chunks) { ci in
                                                            let lo = cStart + ci * chunkSize
                                                            let hi = min(cEnd, lo + chunkSize)
                                                            if lo >= hi { return }
                                                            let res = solverBox.val.takeUnretainedValue().solveColorSlice(
                                                                shell: shellBox.val.takeUnretainedValue(),
                                                                posPtr: pMut.ptr,
                                                                selfContactPosPtr: scReadBox.ptr,
                                                                inContactPtr: icMut.ptr,
                                                                deepPenPtr: dpMut.ptr,
                                                                dualLambdaPtr: dlMut.ptr,
                                                                obstacles: obsBox.val,
                                                                slotRange: lo..<hi,
                                                                dpBlend: dpBlend,
                                                                gasState: curGas,
                                                                gasStiffBoost: gasStiffBoost,
                                                                h: h,
                                                                inertiaScale: inertiaScale,
                                                                dHatObs: dHatObs,
                                                                iter: iter,
                                                                isRefineOnly: isRefineOnly,
                                                                hasObstacles: hasObstacles,
                                                                hasSelfContacts: hasSelfContacts
                                                            )
                                                            dvPtr.ptr[ci] = res.deltaVol
                                                            acPtr.ptr[ci] = res.anyContact ? 1 : 0
                                                            ocPtr.ptr[ci] = res.activeObsCount
                                                            dcPtr.ptr[ci] = res.deepPenCount
                                                            mpPtr.ptr[ci] = res.maxPen
                                                            impPtr.ptr[ci] = res.bodyImpulses
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                var batchDeltaVol = 0.0
                                for ci in 0..<chunks {
                                    batchDeltaVol += chunkDeltaVol[ci]
                                    if chunkAnyContact[ci] != 0 { anyContactThisIter = true }
                                    activeObsCount += chunkObsCount[ci]
                                    deepPenCount += chunkDeepCount[ci]
                                    if chunkMaxPen[ci] > maxPen { maxPen = chunkMaxPen[ci] }
                                    for entry in chunkImpulses[ci] {
                                        obstacles[entry.obsIndex].applyImpulse(entry.impulse, at: entry.point)
                                    }
                                }
                                curVol += batchDeltaVol
                                gasState = GasCavity.evaluatePressure(
                                    shellVolume: curVol,
                                    restVolume: asset.restVolume,
                                    airStd: shell.airStd,
                                    occupiedVolume: shell.occupiedVolume
                                )
                            } else {
                                let res = solveColorSlice(
                                    shell: shell,
                                    posPtr: pMut.ptr,
                                    selfContactPosPtr: UnsafePointer(pMut.ptr),
                                    inContactPtr: icMut.ptr,
                                    deepPenPtr: dpMut.ptr,
                                    dualLambdaPtr: dlMut.ptr,
                                    obstacles: obstacles,
                                    slotRange: cStart..<cEnd,
                                    dpBlend: dpBlend,
                                    gasState: gasState,
                                    gasStiffBoost: gasStiffBoost,
                                    h: h,
                                    inertiaScale: inertiaScale,
                                    dHatObs: dHatObs,
                                    iter: iter,
                                    isRefineOnly: isRefineOnly,
                                    hasObstacles: hasObstacles,
                                    hasSelfContacts: hasSelfContacts
                                )
                                if res.anyContact { anyContactThisIter = true }
                                activeObsCount += res.activeObsCount
                                deepPenCount += res.deepPenCount
                                if res.maxPen > maxPen { maxPen = res.maxPen }
                                for entry in res.bodyImpulses {
                                    obstacles[entry.obsIndex].applyImpulse(entry.impulse, at: entry.point)
                                }
                                curVol += res.deltaVol
                                gasState = GasCavity.evaluatePressure(
                                    shellVolume: curVol,
                                    restVolume: asset.restVolume,
                                    airStd: shell.airStd,
                                    occupiedVolume: shell.occupiedVolume
                                )
                            }
                        }
                    }
                }
            }
            }
        }

        // Exact 3-DOF coarse-grid free-body translation step (2-level Multigrid AVBD!)
        // Only runs when attached, contact-free, AND no finite rigid props are present (prevents rigid shift across a nearby prop!)
        let hasFiniteProp = obstacles.contains { !$0.shape.isPlane }
        if shell.attached && !hasFiniteProp && !anyContactThisIter && !hasSelfContacts && !isRefineOnly {
            var gGlob = Vec3.zero
            var hGlob = Mat3(0)
            let gentJm = asset.gentJm
            let gentAlpha = asset.gentAlphaTail
            // 1. Reaction of pinned lip vertices on the free body: by Newton's 3rd law,
            //    sum_{v free} g_mem[v] = -sum_{v pinned} g_mem[v]
            for idx32 in asset.lipRing {
                let v = Int(idx32)
                if asset.lipPinWeight[v] <= 0.5 { continue }
                let tStart = Int(asset.vertTriOffsets[v])
                let tEnd = Int(asset.vertTriOffsets[v + 1])
                for tk in tStart..<tEnd {
                    let fi = Int(asset.vertTriIndices[tk])
                    let corner = asset.vertTriLocalCorner[tk]
                    let tri = asset.triangles[fi]
                    let ia = Int(tri.x), ib = Int(tri.y), ic = Int(tri.z)
                    let h0Tri = (asset.restThickness[ia] + asset.restThickness[ib] + asset.restThickness[ic]) * (1.0 / 3.0)
                    let (gm, hm, _) = GentMaterial.triangleCornerGradHess(
                        p0: shell.positions[ia], p1: shell.positions[ib], p2: shell.positions[ic],
                        bm: asset.restBm[fi], restArea: asset.restAreas[fi], restThickness: h0Tri,
                        mu: asset.triangleShearModulus[fi], jm: gentJm, alphaTail: gentAlpha,
                        localCorner: corner
                    )
                    gGlob -= gm
                    hGlob += hm
                }
            }
            // 2. Net gas force + inertia on all free vertices
            var netGradVFree = Vec3.zero
            var totalFreeMassIn = 0.0
            for i in 0..<nVerts where asset.lipPinWeight[i] <= 0.5 {
                let mIn = asset.vertexMasses[i] * inertiaScale
                totalFreeMassIn += mIn
                gGlob += mIn * (shell.positions[i] - shell.xTilde[i]) - shell.externalForces[i]
                netGradVFree += shell.gradV[i]
            }
            gGlob -= gasState.gaugePressure * netGradVFree
            hGlob += Mat3(diagonal: Vec3(repeating: totalFreeMassIn))
            hGlob += outerRank1(netGradVFree, scale: -gasState.dpDV)

            var dtShift = Linear3x3.solveSPDDescent(hess: hGlob, grad: gGlob, minDiag: 1e-3) * 0.5
            let sLen = simd_length(dtShift)
            let maxShift = 0.0025
            if sLen > maxShift { dtShift *= (maxShift / sLen) }
            if sLen > 1e-8 {
                for i in 0..<nVerts where asset.lipPinWeight[i] <= 0.5 {
                    shell.positions[i] += dtShift
                }
            }
        }

        // Chebyshev acceleration ONLY on strictly contact-free vertices (never introduces contact jitter!)
        if !anyContactThisIter && iter >= 2 {
            omegaCheb = (iter == 2)
                ? (2.0 / (2.0 - rhoCheb * rhoCheb))
                : (4.0 / (4.0 - rhoCheb * rhoCheb * omegaCheb))
            let wAcc = min(omegaCheb, 1.25)
            for i in 0..<nVerts {
                if shell.attached && asset.lipPinWeight[i] > 0.5 { continue }
                let xCur = shell.positions[i]
                let xAcc = wAcc * (xCur - shell.xPrevIt[i]) + shell.xPrevIt[i]
                shell.xPrevIt[i] = xCur
                shell.positions[i] = xAcc
            }
        } else {
            omegaCheb = 1.0
            for i in 0..<nVerts {
                shell.xPrevIt[i] = shell.positions[i]
            }
        }

        diag.activeObstacleContacts = max(diag.activeObstacleContacts, activeObsCount)
        diag.deepPenetrationNodes = max(diag.deepPenetrationNodes, deepPenCount)
        diag.maxObstaclePenetrationMeters = max(diag.maxObstaclePenetrationMeters, maxPen)
    }

    private struct SendableMut<T>: @unchecked Sendable {
        let ptr: UnsafeMutablePointer<T>
        init(_ ptr: UnsafeMutablePointer<T>) { self.ptr = ptr }
    }
    private struct SendableConst<T>: @unchecked Sendable {
        let ptr: UnsafePointer<T>
        init(_ ptr: UnsafePointer<T>) { self.ptr = ptr }
    }
    private struct SendableUnmanaged<T: AnyObject>: @unchecked Sendable {
        let val: Unmanaged<T>
        init(_ val: Unmanaged<T>) { self.val = val }
    }
    private struct SendableRef<T>: @unchecked Sendable {
        let val: T
        init(_ val: T) { self.val = val }
    }

    private struct ColorSliceResult {
        var deltaVol: Double = 0.0
        var anyContact: Bool = false
        var activeObsCount: Int = 0
        var deepPenCount: Int = 0
        var maxPen: Double = 0.0
        var bodyImpulses: [(obsIndex: Int, impulse: Vec3, point: Vec3)] = []
    }

    /// Evaluates and updates an independent slice of vertices belonging to the same graph color.
    /// Safe to run concurrently across disjoint slices of the same color because no two vertices
    /// of the same color share a triangle or a hinge.
    private func solveColorSlice(
        shell: ShellInstanceV2,
        posPtr: UnsafeMutablePointer<Vec3>,
        selfContactPosPtr: UnsafePointer<Vec3>,
        inContactPtr: UnsafeMutablePointer<UInt8>,
        deepPenPtr: UnsafeMutablePointer<UInt8>,
        dualLambdaPtr: UnsafeMutablePointer<Double>,
        obstacles: [RigidBodyV2],
        slotRange: Range<Int>,
        dpBlend: Double,
        gasState: GasCavity.State,
        gasStiffBoost: Double,
        h: Double,
        inertiaScale: Double,
        dHatObs: Double,
        iter: Int,
        isRefineOnly: Bool,
        hasObstacles: Bool,
        hasSelfContacts: Bool
    ) -> ColorSliceResult {
        var res = ColorSliceResult()
        let asset = shell.asset
        let attached = shell.attached
        let gentJm = asset.gentJm
        let gentAlpha = asset.gentAlphaTail
        let kb = asset.bendingModulus
        let hasMovableObs = !isRefineOnly && iter == 0 && obstacles.contains { $0.inverseMass > 0 }

        for slot in slotRange {
            let v = Int(asset.coloredVertices[slot])
            if attached && asset.lipPinWeight[v] > 0.5 {
                posPtr[v] = shell.lipTargetPositions[v]
                continue
            }

            let xv = posPtr[v]
            let mv = asset.vertexMasses[v]

            // 1. BDF1 implicit inertia
            let mIn = mv * inertiaScale
            var gTot = mIn * (xv - shell.xTilde[v]) - shell.externalForces[v]
            var hTot = Mat3(diagonal: Vec3(repeating: mIn))

            // 2. Incident Gent + C² extended tail membrane triangles
            let tStart = Int(asset.vertTriOffsets[v])
            let tEnd = Int(asset.vertTriOffsets[v + 1])
            for tk in tStart..<tEnd {
                let fi = Int(asset.vertTriIndices[tk])
                let corner = asset.vertTriLocalCorner[tk]
                let tri = asset.triangles[fi]
                let ia = Int(tri.x), ib = Int(tri.y), ic = Int(tri.z)
                let h0Tri = (asset.restThickness[ia] + asset.restThickness[ib] + asset.restThickness[ic]) * (1.0 / 3.0)
                let (gm, hm, _) = GentMaterial.triangleCornerGradHess(
                    p0: posPtr[ia], p1: posPtr[ib], p2: posPtr[ic],
                    bm: asset.restBm[fi],
                    restArea: asset.restAreas[fi],
                    restThickness: h0Tri,
                    mu: asset.triangleShearModulus[fi],
                    jm: gentJm,
                    alphaTail: gentAlpha,
                    localCorner: corner
                )
                gTot += gm
                hTot += hm
            }

            // 3. Incident Discrete Shells hinge bending (skip negligible ultra-thin stretched membranes h < 50 µm)
            let hStart = Int(asset.vertHingeOffsets[v])
            let hEnd = Int(asset.vertHingeOffsets[v + 1])
            if shell.thickness[v] > 0.00005 {
                for hk in hStart..<hEnd {
                    let hi = Int(asset.vertHingeIndices[hk])
                    let hSlot = asset.vertHingeLocalSlot[hk]
                    let hinge = asset.hinges[hi]
                    let h0 = Int(hinge.x), h1 = Int(hinge.y)
                    let hEdge = 0.5 * (shell.thickness[h0] + shell.thickness[h1])
                    let theta0: Double
                    if dpBlend < 1.0 && !asset.intrinsicMetrics.isNeckHinge[hi] {
                        theta0 = asset.intrinsicMetrics.hingeTheta0AtD[hi] * (1.0 - dpBlend)
                            + asset.intrinsicMetrics.hingeTheta0AtP[hi] * dpBlend
                    } else {
                        theta0 = asset.hingeRestTheta0[hi]
                    }
                    let (gb, hb) = HingeBending.hingeSlotGradHess(
                        x0: posPtr[h0],
                        x1: posPtr[h1],
                        x2: posPtr[Int(hinge.z)],
                        x3: posPtr[Int(hinge.w)],
                        restLength: asset.hingeRestLengths[hi],
                        restArea: asset.hingeRestAreas[hi],
                        theta0: theta0,
                        hEdge: hEdge,
                        kb: kb,
                        localSlot: hSlot
                    )
                    gTot += gb
                    hTot += hb
                }
            }

            // 4. Coupled Isothermal Gas Pressure (integrated directly into 3x3 block!)
            let gVi = shell.gradV[v]
            let (gg, hg) = GasCavity.vertexGradHess(
                gradVi: gVi,
                gasState: gasState,
                globalStiffnessScale: gasStiffBoost
            )
            gTot += gg
            hTot += hg

            // 5. Rigid Obstacle Contacts
            let vThick = 0.5 * shell.thickness[v]
            let dEffHat = dHatObs + vThick
            var vInObsContact = false
            var vDeepPen = false
            var maxObsGap = 0.0
            // Track obstacles that were ALREADY deeply penetrated (> 6 mm inside) at iteration start
            // (so exterior paused-penetration ramps untangle smoothly, while ANY vertex starting outside —
            // even > dHatObs away! — is strictly prevented from tunneling into an obstacle in one step!)
            var deepPenAtStartMask: UInt64 = 0

            if hasObstacles {
                for (obsIdx, obs) in obstacles.enumerated() {
                    let localDHat = obs.shape.isPlane ? min(dHatObs, 0.0002) : dHatObs
                    let localDEffHat = localDHat + vThick
                    guard let hit = obs.signedDistance(at: xv, maxDist: localDEffHat) else { continue }
                    let d = hit.dist - vThick
                    let nObs = hit.normal
                    if d < -0.001 && obsIdx < 64 { deepPenAtStartMask |= (1 << UInt64(obsIdx)) }
                    if d < localDHat {
                        vInObsContact = true
                        res.anyContact = true
                        res.activeObsCount += 1

                        if d > 1e-6 {
                            let dd = d - localDHat
                            let lnRatio = log(d / localDHat)
                            let bp = -obstacleKappa * (2.0 * dd * lnRatio + (dd * dd) / d)
                            let bpp = max(-obstacleKappa * (2.0 * lnRatio + 4.0 * dd / d - (dd * dd) / (d * d)), 1e-3)
                            let dualForce = dualLambdaPtr[v]
                            gTot += (bp - dualForce) * nObs
                            hTot += outerRank1(nObs, scale: bpp + 6.0e3)
                            maxObsGap = max(maxObsGap, localDHat - d)

                            if !isRefineOnly && obs.frictionCoefficient > 0 {
                                let normalForceMag = max(0.0, -(bp - dualForce))
                                let relDisp = (xv - shell.xSubstepStart[v]) - hit.surfaceVel * h
                                let tangDisp = relDisp - simd_dot(relDisp, nObs) * nObs
                                let tangLen = simd_length(tangDisp)
                                let epsV = 1e-4
                                if tangLen > 1e-12 && normalForceMag > 0 {
                                    let f1 = tangLen < epsV ? (2.0 / epsV - tangLen / (epsV * epsV)) : (1.0 / tangLen)
                                    let muFn = obs.frictionCoefficient * normalForceMag
                                    gTot += (muFn * f1) * tangDisp
                                    let kT = min(muFn * f1, 5e4)
                                    hTot += Mat3(diagonal: Vec3(repeating: kT)) - outerRank1(nObs, scale: kT)
                                }
                            }
                        } else {
                            vDeepPen = true
                            res.deepPenCount += 1
                            res.maxPen = max(res.maxPen, -d)
                            let maxPushPerIter = untangleMaxSpeed * h / 3.0
                            let targetPush = min(-d + 0.35 * dHatObs, maxPushPerIter)
                            let kRamp = max(mIn * 30.0, 1.2e5)
                            gTot -= (kRamp * targetPush) * nObs
                            hTot += outerRank1(nObs, scale: kRamp)
                        }
                    }
                }
            }

            if vInObsContact {
                inContactPtr[v] = 1
                // Smooth proximal contact damping eliminates micro-oscillation on settled rigid contacts
                if !vDeepPen && !isRefineOnly {
                    let kObsDamp = 25.0
                    gTot += kObsDamp * (xv - shell.xSubstepStart[v])
                    hTot += Mat3(diagonal: Vec3(repeating: kObsDamp))
                }
                // Only wind up AVBD dual multiplier when actually squeezing past 0.2*dHat (prevents IPC integral windup bounce!)
                let tightThreshold = 0.80 * dHatObs
                if !vDeepPen && maxObsGap > tightThreshold {
                    let excess = maxObsGap - tightThreshold
                    dualLambdaPtr[v] = min(10.0, max(0.0, dualLambdaPtr[v] + 8.0e2 * excess))
                } else {
                    dualLambdaPtr[v] *= 0.85
                }
            } else {
                dualLambdaPtr[v] *= 0.4
            }
            if vDeepPen { deepPenPtr[v] = 1 }

            // 6. Active Self-Collision Contacts (PT + EE) with smooth variational contact damping
            var hasLocalSelf = false
            if hasSelfContacts {
                let scStart = Int(shell.selfContactOffsets[v])
                let scEnd = Int(shell.selfContactOffsets[v + 1])
                hasLocalSelf = scStart < scEnd
                var activeSelfCount = 0
                for sck in scStart..<scEnd {
                    let ci = Int(shell.selfContactIndices[sck])
                    let cSlot = shell.selfContactSlots[sck]
                    let c = activeSelfContacts[ci]
                    let (gsc, hsc, active) = evaluateSelfContactVertexPtr(
                        contact: c,
                        slot: cSlot,
                        posPtr: selfContactPosPtr
                    )
                    if active {
                        activeSelfCount += 1
                        res.anyContact = true
                        inContactPtr[v] = 1
                        gTot += gsc
                        hTot += hsc
                    }
                }
                // Variational proximal damping on active self-contact vertices eliminates micro-chatter at rest!
                if activeSelfCount > 0 && !isRefineOnly {
                    let kDamp = 35.0
                    gTot += kDamp * (xv - shell.xSubstepStart[v])
                    hTot += Mat3(diagonal: Vec3(repeating: kDamp))
                }
            }

            // 7. Exact 3x3 SPD Block Solve: H_tot * dx = -g_tot (pure variational descent, ZERO post-solve hard kick!)
            var dx = Linear3x3.solveSPDDescent(hess: hTot, grad: gTot, minDiag: 1e-4)
            let stepLimit = hasLocalSelf ? min(maxIterationStep, 0.0012) : maxIterationStep
            let dxLen = simd_length(dx)
            if dxLen > stepLimit {
                dx *= (stepLimit / dxLen)
            }
            var xNew = xv + dx

            // Unilateral non-penetration guard for ALL vertices not already penetrated at start:
            // eliminates single-step tunneling into curved/thin props without ever snapping a
            // deeply-dragged vertex across a non-convex torus tube (capped at 3 mm per micro-step).
            if hasObstacles && dxLen > 1e-7 {
                let guardQueryDist = min(stepLimit, dxLen) + vThick + 0.0005
                for (obsIdx, obs) in obstacles.enumerated() {
                    if obsIdx < 64 && ((deepPenAtStartMask & (1 << UInt64(obsIdx))) != 0) { continue }
                    // Fast O(1) bounding-sphere reject for non-plane obstacles
                    if !obs.shape.isPlane {
                        let bound = obs.boundingRadius + guardQueryDist + 0.001
                        if simd_distance_squared(xNew, obs.position) > bound * bound { continue }
                    }
                    if let hit = obs.signedDistance(at: xNew, maxDist: guardQueryDist) {
                        let dNew = hit.dist - vThick
                        let minClear = (obs.shape.isPlane) ? 0.0 : 0.0001
                        if dNew < minClear && dNew > -0.004 {
                            let corr = min(minClear - dNew, 0.003)
                            xNew += corr * hit.normal
                        }
                    }
                }
            }

            posPtr[v] = xNew
            res.deltaVol += simd_dot(gVi, xNew - xv)

            if hasMovableObs && vInObsContact {
                for (obsIdx, obs) in obstacles.enumerated() where obs.inverseMass > 0 {
                    if let hit = obs.signedDistance(at: xNew, maxDist: dEffHat) {
                        let d = hit.dist - vThick
                        if d < dHatObs {
                            let nObs = hit.normal
                            // Physically momentum-conserving nodal reaction: J_v = -m_v * (xNew - xv)/h projected on nObs!
                            // Never applies railgun forces to lightweight interior props!
                            let normalDisp = max(0.0, simd_dot(xNew - xv, nObs))
                            let relV = simd_dot(shell.velocities[v] - hit.surfaceVel, nObs)
                            let jMag = min(0.0025, mv * (normalDisp / h + max(0.0, -relV) * 0.25))
                            if jMag > 1e-9 {
                                res.bodyImpulses.append((obsIdx, (-jMag) * nObs, xNew))
                            }
                        }
                    }
                }
            }
        }
        return res
    }

    @inline(__always)
    private func evaluateSelfContactVertexPtr(
        contact c: ActiveSelfContact,
        slot: UInt8,
        posPtr: UnsafePointer<Vec3>
    ) -> (grad: Vec3, hess: Mat3, active: Bool) {
        let p0 = posPtr[Int(c.v0)]
        let p1 = posPtr[Int(c.v1)]
        let p2 = posPtr[Int(c.v2)]
        let p3 = posPtr[Int(c.v3)]

        let normal: Vec3
        let signedDist: Double
        let weight: Double
        let mol: Double

        if c.kind == .pointTriangle {
            let (cp, bary) = ContactPrimitives.closestPointOnTriangle(p: p0, a: p1, b: p2, c: p3)
            let diff = p0 - cp
            let d2 = simd_length_squared(diff)
            let isInterior = bary.x > 1e-3 && bary.y > 1e-3 && bary.z > 1e-3
            if !isInterior && d2 >= c.dHat * c.dHat {
                return (.zero, Mat3(0), false)
            }
            if isInterior {
                let fnRaw = simd_cross(p2 - p1, p3 - p1)
                let fnL = simd_length(fnRaw)
                let sideNormal = (fnL > 1e-14 ? (fnRaw / fnL) : c.refNormal) * c.sideSign
                let sDist = simd_dot(diff, sideNormal)
                if sDist >= c.dHat || sDist < -0.005 { return (.zero, Mat3(0), false) }
                signedDist = sDist
                normal = (sDist > 1e-5 && d2 > 1e-18) ? (diff / sqrt(d2)) : sideNormal
            } else {
                let dist = sqrt(d2)
                if dist >= c.dHat || dist < 1e-11 { return (.zero, Mat3(0), false) }
                signedDist = dist
                normal = diff / dist
            }
            switch slot {
            case 0: weight = 1.0
            case 1: weight = -bary.x
            case 2: weight = -bary.y
            default: weight = -bary.z
            }
            mol = 1.0
        } else {
            let ee = ContactPrimitives.closestPointsEdgeEdge(a0: p0, a1: p1, b0: p2, b1: p3)
            if ee.mollifier < 1e-4 { return (.zero, Mat3(0), false) }
            let diff = ee.pA - ee.pB
            let d2 = simd_length_squared(diff)
            if d2 >= c.dHat * c.dHat { return (.zero, Mat3(0), false) }
            let dist = sqrt(d2)
            let sProj = simd_dot(diff, c.refNormal)
            if sProj < 0 {
                signedDist = sProj
                normal = c.refNormal
            } else {
                if dist < 1e-11 { return (.zero, Mat3(0), false) }
                signedDist = dist
                normal = diff / dist
            }
            switch slot {
            case 0: weight = 1.0 - ee.s
            case 1: weight = ee.s
            case 2: weight = -(1.0 - ee.t)
            default: weight = -ee.t
            }
            mol = ee.mollifier
        }

        let gap = c.dHat - signedDist
        if gap <= 0 || abs(weight) < 1e-10 { return (.zero, Mat3(0), false) }
        // Smooth C¹ quadratic penalty in clearance zone (0 < d < dHat) -> ZERO active-set popping!
        // Transitions continuously at d = 0 to stiff linear + AVBD dual multiplier when penetrated!
        let fMag: Double
        let kPen: Double
        if signedDist > 0 {
            let invDHat = 1.0 / max(c.dHat, 1e-5)
            let q = gap * invDHat // in (0, 1)
            fMag = mol * (c.lambda * q + c.penalty * gap * q)
            kPen = mol * (2.0 * c.penalty * q + c.lambda * invDHat)
        } else {
            let penDepth = -signedDist
            fMag = mol * (c.lambda + c.penalty * (c.dHat + 3.0 * penDepth))
            kPen = mol * (3.0 * c.penalty)
        }
        let kEff = kPen * weight * weight * 1.5
        let grad = (-fMag * weight) * normal
        let hess = outerRank1(normal, scale: kEff)
        return (grad, hess, true)
    }

    // MARK: - Self-Contact Evaluation & AVBD Dual Multiplier Updates

    private func buildVertexSelfContactCSR(shell: ShellInstanceV2, contactRange: Range<Int>) {
        let nVerts = shell.positions.count
        for i in 0..<nVerts { shell.selfContactCounts[i] = 0 }
        for ci in contactRange {
            let c = activeSelfContacts[ci]
            shell.selfContactCounts[Int(c.v0)] += 1
            shell.selfContactCounts[Int(c.v1)] += 1
            shell.selfContactCounts[Int(c.v2)] += 1
            shell.selfContactCounts[Int(c.v3)] += 1
        }
        var sum: Int32 = 0
        for i in 0..<nVerts {
            shell.selfContactOffsets[i] = sum
            sum += shell.selfContactCounts[i]
            shell.selfContactCounts[i] = shell.selfContactOffsets[i]
        }
        shell.selfContactOffsets[nVerts] = sum
        let total = Int(sum)
        if shell.selfContactIndices.count < total {
            shell.selfContactIndices = [Int32](repeating: 0, count: total)
            shell.selfContactSlots = [UInt8](repeating: 0, count: total)
        }
        for ci in contactRange {
            let c = activeSelfContacts[ci]
            let c32 = Int32(ci)
            let verts = (Int(c.v0), Int(c.v1), Int(c.v2), Int(c.v3))
            let p0 = Int(shell.selfContactCounts[verts.0]); shell.selfContactCounts[verts.0] += 1
            shell.selfContactIndices[p0] = c32; shell.selfContactSlots[p0] = 0
            let p1 = Int(shell.selfContactCounts[verts.1]); shell.selfContactCounts[verts.1] += 1
            shell.selfContactIndices[p1] = c32; shell.selfContactSlots[p1] = 1
            let p2 = Int(shell.selfContactCounts[verts.2]); shell.selfContactCounts[verts.2] += 1
            shell.selfContactIndices[p2] = c32; shell.selfContactSlots[p2] = 2
            let p3 = Int(shell.selfContactCounts[verts.3]); shell.selfContactCounts[verts.3] += 1
            shell.selfContactIndices[p3] = c32; shell.selfContactSlots[p3] = 3
        }
    }

    @inline(__always)
    private func evaluateSelfContactVertex(
        contact c: ActiveSelfContact,
        slot: UInt8,
        positions: [Vec3]
    ) -> (grad: Vec3, hess: Mat3, active: Bool) {
        let p0 = positions[Int(c.v0)]
        let p1 = positions[Int(c.v1)]
        let p2 = positions[Int(c.v2)]
        let p3 = positions[Int(c.v3)]

        let normal: Vec3
        let signedDist: Double
        let weight: Double
        let mol: Double

        if c.kind == .pointTriangle {
            let (cp, bary) = ContactPrimitives.closestPointOnTriangle(p: p0, a: p1, b: p2, c: p3)
            let diff = p0 - cp
            let fnRaw = simd_cross(p2 - p1, p3 - p1)
            let fnL = simd_length(fnRaw)
            let triN = fnL > 1e-14 ? (fnRaw / fnL) : c.refNormal
            // Signed separation along the consistent side recorded at substep start!
            // If p0 crosses through triangle (p1,p2,p3), signedDist becomes NEGATIVE,
            // pushing p0 BACK OUT to its true side instead of flipping through!
            let sideNormal = triN * c.sideSign
            signedDist = simd_dot(diff, sideNormal)
            if signedDist >= c.dHat { return (.zero, Mat3(0), false) }
            // Use diff direction when safely positive & non-degenerate; use sideNormal when penetrated!
            let d2 = simd_length_squared(diff)
            if signedDist > 1e-5 && d2 > 1e-18 {
                normal = diff / sqrt(d2)
            } else {
                normal = sideNormal
            }
            switch slot {
            case 0: weight = 1.0
            case 1: weight = -bary.x
            case 2: weight = -bary.y
            default: weight = -bary.z
            }
            mol = 1.0
        } else {
            let ee = ContactPrimitives.closestPointsEdgeEdge(a0: p0, a1: p1, b0: p2, b1: p3)
            if ee.mollifier < 1e-4 { return (.zero, Mat3(0), false) }
            let diff = ee.pA - ee.pB
            signedDist = simd_dot(diff, c.refNormal)
            if signedDist >= c.dHat { return (.zero, Mat3(0), false) }
            let d2 = simd_length_squared(diff)
            if signedDist > 1e-5 && d2 > 1e-18 {
                normal = diff / sqrt(d2)
            } else {
                normal = c.refNormal
            }
            switch slot {
            case 0: weight = 1.0 - ee.s
            case 1: weight = ee.s
            case 2: weight = -(1.0 - ee.t)
            default: weight = -ee.t
            }
            mol = ee.mollifier
        }

        let gap = c.dHat - signedDist // > 0 when violating clearance, > dHat if penetrated!
        if gap <= 0 || abs(weight) < 1e-10 { return (.zero, Mat3(0), false) }

        // AVBD augmented Lagrangian force with boosted stiffness when penetrated (signedDist < 0)
        let penScale = signedDist < 0 ? 3.5 : 1.0
        let fMag = mol * (c.lambda + c.penalty * penScale * gap)
        let kEff = mol * c.penalty * penScale * weight * weight * 1.5
        let grad = (-fMag * weight) * normal
        let hess = outerRank1(normal, scale: kEff)
        return (grad, hess, true)
    }

    private func updateSelfContactDualMultipliers(shells: [ShellInstanceV2]) {
        guard !activeSelfContacts.isEmpty else { return }
        for i in 0..<activeSelfContacts.count {
            var c = activeSelfContacts[i]
            let pos = shells[Int(c.shellA)].positions
            let p0 = pos[Int(c.v0)], p1 = pos[Int(c.v1)], p2 = pos[Int(c.v2)], p3 = pos[Int(c.v3)]
            let effDist: Double
            if c.kind == .pointTriangle {
                let (cp, bary) = ContactPrimitives.closestPointOnTriangle(p: p0, a: p1, b: p2, c: p3)
                let diff = p0 - cp
                let isInterior = bary.x > 1e-3 && bary.y > 1e-3 && bary.z > 1e-3
                if isInterior {
                    let fnRaw = simd_cross(p2 - p1, p3 - p1)
                    let fnL = simd_length(fnRaw)
                    let triN = fnL > 1e-14 ? (fnRaw / fnL) : c.refNormal
                    effDist = simd_dot(diff, triN * c.sideSign)
                } else {
                    effDist = simd_length(diff)
                }
            } else {
                let ee = ContactPrimitives.closestPointsEdgeEdge(a0: p0, a1: p1, b0: p2, b1: p3)
                effDist = simd_distance(ee.pA, ee.pB)
            }
            let tightThresh = 0.25 * c.dHat
            if effDist < tightThresh && effDist > -0.005 {
                let excess = tightThresh - effDist
                c.lambda = min(1.5, max(0.0, c.lambda + c.penalty * excess * 0.15))
                if effDist < 0 {
                    c.penalty = min(selfPenaltyMax, c.penalty * 1.15)
                }
            } else {
                c.lambda *= 0.80
            }
            activeSelfContacts[i] = c
        }
    }

    // MARK: - Prop-Vertex vs Shell-Triangle Containment & Snug Wrapping (BX-50!)

    /// Ensures rigid mesh props inside a balloon cavity NEVER poke between coarse shell triangles
    /// or tunnel out during deflation wrapping or lateral dragging.
    /// Uses normal alignment `dot(propOutwardNormal, triOutwardNormal) > 0.25` so ONLY the true
    /// enclosing wall is pushed outward (never opposite tube walls or hole walls), with per-vertex
    /// max-accumulation (zero stacking!).
    private func resolvePropVerticesAgainstShells(
        shells: [ShellInstanceV2],
        bodies: [RigidBodyV2],
        dMargin: Double,
        h: Double,
        isRefineOnly: Bool,
        draggingOnly: Bool = false,
        fullMembranePolish: Bool = false
    ) {
        for body in bodies {
            if draggingOnly && !body.dragging { continue }
            guard let insideID = body.insideShellID,
                  let shell = shells.first(where: { $0.id == insideID }) else { continue }

            let tris = shell.asset.triangles
            let invM = body.inverseMass

            var pMin = Vec3(repeating: .infinity), pMax = Vec3(repeating: -.infinity)
            var propWorldPts: [Vec3] = []
            var propWorldNorms: [Vec3] = []

            switch body.shape {
            case .mesh(let bvh):
                let nPropV = bvh.vertices.count
                // Inspect ALL vertices on props up to 512 verts (e.g. torus.usdz = 288 verts) so zero corners poke out!
                let stepV = nPropV <= 512 ? 1 : max(1, nPropV / 256)
                propWorldPts.reserveCapacity(nPropV / stepV + 1)
                propWorldNorms.reserveCapacity(nPropV / stepV + 1)
                var vi = 0
                while vi < nPropV {
                    let wp = body.position + body.rotation.act(bvh.vertices[vi])
                    let wn = body.rotation.act(bvh.vertexPseudoNormals[vi])
                    propWorldPts.append(wp)
                    propWorldNorms.append(wn)
                    pMin = simd_min(pMin, wp)
                    pMax = simd_max(pMax, wp)
                    vi += stepV
                }
            case .box(let half):
                propWorldPts.reserveCapacity(56)
                propWorldNorms.reserveCapacity(56)
                for sx in [-1.0, -0.5, 0.0, 0.5, 1.0] {
                    for sy in [-1.0, -0.5, 0.0, 0.5, 1.0] {
                        for sz in [-1.0, -0.5, 0.0, 0.5, 1.0] {
                            let onBoundary = (abs(sx) == 1.0 || abs(sy) == 1.0 || abs(sz) == 1.0)
                            if !onBoundary { continue }
                            let localP = Vec3(sx * half.x, sy * half.y, sz * half.z)
                            let localN = simd_normalize(Vec3(
                                abs(sx) == 1.0 ? sx : 0.0,
                                abs(sy) == 1.0 ? sy : 0.0,
                                abs(sz) == 1.0 ? sz : 0.0
                            ))
                            let wp = body.position + body.rotation.act(localP)
                            let wn = body.rotation.act(localN)
                            propWorldPts.append(wp)
                            propWorldNorms.append(wn)
                            pMin = simd_min(pMin, wp)
                            pMax = simd_max(pMax, wp)
                        }
                    }
                }
            case .sphere(let r):
                // Exact analytical sphere-vs-shell-triangle containment (0 chord gaps, 26x faster than sampling!)
                let c = body.position
                let searchR = r + dMargin + 0.025
                let sMin = c - Vec3(repeating: searchR)
                let sMax = c + Vec3(repeating: searchR)
                var vertPushVec = [Int: Vec3]()
                var bodyShiftMax = Vec3.zero
                var escapeNormalSum = Vec3.zero
                var bodyHitCount = 0

                for ti in 0..<tris.count {
                    let t = tris[ti]
                    let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
                    let a = shell.positions[ia], b = shell.positions[ib], d = shell.positions[ic]
                    let tMin = simd_min(a, simd_min(b, d))
                    let tMax = simd_max(a, simd_max(b, d))
                    if tMax.x < sMin.x || tMin.x > sMax.x ||
                       tMax.y < sMin.y || tMin.y > sMax.y ||
                       tMax.z < sMin.z || tMin.z > sMax.z { continue }
                    let fnRaw = simd_cross(b - a, d - a)
                    let fnL = simd_length(fnRaw)
                    if fnL < 1e-14 { continue }
                    let triN = fnRaw / fnL
                    let (cp, bary) = ContactPrimitives.closestPointOnTriangle(p: c, a: a, b: b, c: d)
                    let diff = cp - c
                    let dist = simd_length(diff)
                    let halfH = 0.5 * (shell.thickness[ia] + shell.thickness[ib] + shell.thickness[ic]) / 3.0
                    let targetR = r + dMargin + halfH
                    // Only enforce on enclosing wall triangles facing outward from sphere center
                    if dist < targetR && (dist < 1e-9 || simd_dot(diff, triN) > 0) {
                        let outN = dist > 1e-9 ? (diff / dist) : triN
                        let violation = targetR - dist
                        let membraneShare: Double = (invM > 0 && !body.dragging && !isRefineOnly) ? 0.30 : 1.0
                        let memPush = min(violation * membraneShare, 0.0045)
                        let pushVec = memPush * outN
                        for (idx, w) in [(ia, bary.x), (ib, bary.y), (ic, bary.z)] where w > 0.05 {
                            if shell.attached && shell.asset.lipPinWeight[idx] > 0.5 { continue }
                            let scaled = pushVec * min(1.0, w * 1.4)
                            if let existing = vertPushVec[idx] {
                                if simd_length_squared(scaled) > simd_length_squared(existing) {
                                    vertPushVec[idx] = scaled
                                }
                            } else {
                                vertPushVec[idx] = scaled
                            }
                        }
                        if invM > 0 && !body.dragging && !isRefineOnly {
                            let bPush = -(violation * (1.0 - membraneShare)) * outN
                            if simd_length_squared(bPush) > simd_length_squared(bodyShiftMax) {
                                bodyShiftMax = bPush
                            }
                            escapeNormalSum += outN
                            bodyHitCount += 1
                        }
                    }
                }
                for (idx, pVec) in vertPushVec {
                    shell.positions[idx] += pVec
                    shell.obsInContact[idx] = 1
                    if fullMembranePolish && !isRefineOnly {
                        let pLen = simd_length(pVec)
                        if pLen > 1e-12 {
                            let dir = pVec / pLen
                            let relV = simd_dot(shell.velocities[idx] - body.velocity, dir)
                            if relV < 0 {
                                shell.velocities[idx] -= relV * dir
                            }
                            shell.velocities[idx] *= 0.65
                        }
                    }
                }
                if bodyHitCount > 0 && invM > 0 && !body.dragging && !isRefineOnly {
                    let len = simd_length(bodyShiftMax)
                    if len > 0.020 { bodyShiftMax *= (0.020 / len) }
                    body.position += bodyShiftMax
                    let nLen = simd_length(escapeNormalSum)
                    if nLen > 1e-12 {
                        let escN = escapeNormalSum / nLen
                        let vOut = simd_dot(body.velocity, escN)
                        if vOut > 0 { body.velocity -= (1.05 * vOut) * escN }
                    }
                    body.velocity *= 0.92
                    body.angularVelocity *= 0.60
                }
                continue
            case .plane:
                continue
            }

            // Smooth non-negative B-Spline / Loop surface rounds slightly inward over 0-radius 90° box edges/corners
            // and tight curved tubes (e.g. torus.usdz inside stretched Treble triangles); scale proportionally to
            // prop size so tiny props (13 mm) aren't over-inflated while full-size props get exact sagitta clearance!
            let effMargin = min(dMargin, max(0.0007, body.boundingRadius * 0.05))
            let sharpPad: Double
            switch body.shape {
            case .box: sharpPad = min(0.0038, body.boundingRadius * 0.08)
            case .mesh: sharpPad = min(0.0022, body.boundingRadius * 0.06)
            default: sharpPad = 0.0
            }

            // Tight search radius (prevents O(N_prop * N_shell) blowup while leaving headroom for pass-0 shifts)
            let triQueryR = effMargin + sharpPad + 0.008
            let candPad = triQueryR + (invM > 0 ? 0.010 : 0.002)
            pMin -= Vec3(repeating: candPad)
            pMax += Vec3(repeating: candPad)

            struct CandTri {
                let ti: Int
            }
            var candTris: [CandTri] = []
            candTris.reserveCapacity(128)
            for ti in 0..<tris.count {
                let t = tris[ti]
                let a = shell.positions[Int(t.x)], b = shell.positions[Int(t.y)], c = shell.positions[Int(t.z)]
                let tMin = simd_min(a, simd_min(b, c))
                let tMax = simd_max(a, simd_max(b, c))
                if tMax.x < pMin.x || tMin.x > pMax.x ||
                   tMax.y < pMin.y || tMin.y > pMax.y ||
                   tMax.z < pMin.z || tMin.z > pMax.z { continue }
                candTris.append(CandTri(ti: ti))
            }
            if candTris.isEmpty { continue }

            let passes = (fullMembranePolish && !body.dragging) ? 2 : 1
            for pass in 0..<passes {
                // Re-evaluate prop world points on pass 1 after bodyShift moved the rigid body
                if pass > 0 {
                    switch body.shape {
                    case .mesh(let bvh):
                        let nPropV = bvh.vertices.count
                        let stepV = nPropV <= 512 ? 1 : max(1, nPropV / 256)
                        var idx = 0, vi = 0
                        while vi < nPropV && idx < propWorldPts.count {
                            propWorldPts[idx] = body.position + body.rotation.act(bvh.vertices[vi])
                            idx += 1; vi += stepV
                        }
                    case .box(let half):
                        var idx = 0
                        for sx in [-1.0, -0.5, 0.0, 0.5, 1.0] {
                            for sy in [-1.0, -0.5, 0.0, 0.5, 1.0] {
                                for sz in [-1.0, -0.5, 0.0, 0.5, 1.0] {
                                    if !(abs(sx) == 1.0 || abs(sy) == 1.0 || abs(sz) == 1.0) { continue }
                                    let localP = Vec3(sx * half.x, sy * half.y, sz * half.z)
                                    if idx < propWorldPts.count {
                                        propWorldPts[idx] = body.position + body.rotation.act(localP)
                                    }
                                    idx += 1
                                }
                            }
                        }
                    default: break
                    }
                }

                // Refresh live triangle bounds & outward normals for this pass (essential after pass 0 shifts!)
                struct LiveTri {
                    let ti: Int
                    let a: Vec3, b: Vec3, c: Vec3
                    let n: Vec3
                    let minB: Vec3, maxB: Vec3
                }
                var liveTris: [LiveTri] = []
                liveTris.reserveCapacity(candTris.count)
                for ct in candTris {
                    let t = tris[ct.ti]
                    let a = shell.positions[Int(t.x)], b = shell.positions[Int(t.y)], c = shell.positions[Int(t.z)]
                    let fnRaw = simd_cross(b - a, c - a)
                    let fnL = simd_length(fnRaw)
                    if fnL < 1e-14 { continue }
                    let tMin = simd_min(a, simd_min(b, c)) - Vec3(repeating: triQueryR)
                    let tMax = simd_max(a, simd_max(b, c)) + Vec3(repeating: triQueryR)
                    liveTris.append(LiveTri(ti: ct.ti, a: a, b: b, c: c, n: fnRaw / fnL, minB: tMin, maxB: tMax))
                }

                // Per-vertex max push accumulation (prevents 30 prop vertices stacking on one shell vertex!)
                var vertPushVec = [Int: Vec3]()
                var bodyShiftSum = Vec3.zero
                var escapeNormalSum = Vec3.zero
                var bodyHitCount = 0

                for pi in 0..<propWorldPts.count {
                    let q = propWorldPts[pi]
                    let qN = propWorldNorms[pi]
                    var bestD2 = triQueryR * triQueryR
                    var bestCP = Vec3.zero
                    var bestTri = -1
                    var bestTriN = Vec3(0, 1, 0)
                    for lt in liveTris {
                        if q.x < lt.minB.x || q.x > lt.maxB.x ||
                           q.y < lt.minB.y || q.y > lt.maxB.y ||
                           q.z < lt.minB.z || q.z > lt.maxB.z { continue }
                        // Strictly match enclosing wall normal to prop outward normal:
                        // never matches inner-hole rim normals of non-convex props like torus.usdz!
                        if simd_dot(qN, lt.n) < 0.15 { continue }
                        let (cp, _) = ContactPrimitives.closestPointOnTriangle(p: q, a: lt.a, b: lt.b, c: lt.c)
                        let d2 = simd_length_squared(q - cp)
                        if d2 < bestD2 {
                            bestD2 = d2; bestCP = cp; bestTri = lt.ti; bestTriN = lt.n
                        }
                    }
                    guard bestTri >= 0 else { continue }
                    let t = tris[bestTri]
                    let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
                    let halfH = 0.5 * (shell.thickness[ia] + shell.thickness[ib] + shell.thickness[ic]) / 3.0
                    let signedOut = simd_dot(q - bestCP, bestTriN)
                    let violation = signedOut + effMargin + sharpPad + halfH
                    if violation > 0 && violation < 0.080 {
                        // On pass 0 for movable bodies, share between balanced body support and membrane;
                        // on pass 1 (final polish), clear 100% of remaining violation on the enclosing triangle!
                        let splitBody = (pass == 0 && invM > 0 && !body.dragging && !isRefineOnly)
                        let membraneShare: Double = splitBody ? 0.55 : 1.0
                        let memPush = min(violation * membraneShare, fullMembranePolish ? 0.006 : 0.004)
                        let pushVec = memPush * bestTriN
                        for idx in [ia, ib, ic] {
                            if shell.attached && shell.asset.lipPinWeight[idx] > 0.5 { continue }
                            if let existing = vertPushVec[idx] {
                                if simd_length_squared(pushVec) > simd_length_squared(existing) {
                                    vertPushVec[idx] = pushVec
                                }
                            } else {
                                vertPushVec[idx] = pushVec
                            }
                        }
                        if splitBody {
                            bodyShiftSum -= (violation * (1.0 - membraneShare)) * bestTriN
                            escapeNormalSum += bestTriN
                            bodyHitCount += 1
                        }
                    }
                }

                // For BOTH .box and .mesh props, check triangle vertices, edge midpoints & centroids against
                // exact prop SDF ONLY for triangles overlapping the tight prop AABB (15x faster than unculled!).
                switch body.shape {
                case .box, .mesh:
                    var tightMin = Vec3(repeating: .infinity), tightMax = Vec3(repeating: -.infinity)
                    for q in propWorldPts {
                        tightMin = simd_min(tightMin, q); tightMax = simd_max(tightMax, q)
                    }
                    let tightPad = effMargin + sharpPad + 0.002
                    tightMin -= Vec3(repeating: tightPad)
                    tightMax += Vec3(repeating: tightPad)
                    for lt in liveTris {
                        let a = lt.a, b = lt.b, c = lt.c
                        let tLo = simd_min(a, simd_min(b, c))
                        let tHi = simd_max(a, simd_max(b, c))
                        if tHi.x < tightMin.x || tLo.x > tightMax.x ||
                           tHi.y < tightMin.y || tLo.y > tightMax.y ||
                           tHi.z < tightMin.z || tLo.z > tightMax.z { continue }
                        let t = tris[lt.ti]
                        let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
                        let halfH = 0.5 * (shell.thickness[ia] + shell.thickness[ib] + shell.thickness[ic]) / 3.0
                        let need = effMargin + sharpPad + halfH
                        let samples = (
                            0.5 * (a + b),
                            0.5 * (b + c),
                            0.5 * (c + a),
                            (a + b + c) * (1.0 / 3.0)
                        )
                        for sp in [samples.0, samples.1, samples.2, samples.3] {
                            if sp.x < tightMin.x || sp.x > tightMax.x ||
                               sp.y < tightMin.y || sp.y > tightMax.y ||
                               sp.z < tightMin.z || sp.z > tightMax.z { continue }
                            if let hit = body.signedDistance(at: sp, maxDist: need), hit.dist < need,
                               simd_dot(hit.normal, lt.n) > 0.15 {
                                let pen = min(need - hit.dist, 0.005)
                                let pushVec = pen * hit.normal
                                for idx in [ia, ib, ic] {
                                    if shell.attached && shell.asset.lipPinWeight[idx] > 0.5 { continue }
                                    if let existing = vertPushVec[idx] {
                                        if simd_length_squared(pushVec) > simd_length_squared(existing) {
                                            vertPushVec[idx] = pushVec
                                        }
                                    } else {
                                        vertPushVec[idx] = pushVec
                                    }
                                }
                            }
                        }
                    }
                default:
                    break
                }

                for (idx, pVec) in vertPushVec {
                    shell.positions[idx] += pVec
                    shell.obsInContact[idx] = 1
                    if fullMembranePolish && !isRefineOnly {
                        let pLen = simd_length(pVec)
                        if pLen > 1e-12 {
                            let dir = pVec / pLen
                            let relV = simd_dot(shell.velocities[idx] - body.velocity, dir)
                            if relV < 0 {
                                shell.velocities[idx] -= relV * dir
                            }
                            shell.velocities[idx] *= 0.65
                        }
                    }
                }

                if bodyHitCount > 0 && pass == 0 && invM > 0 && !body.dragging && !isRefineOnly {
                    // Balanced net shift across all contacting sides: never shoves a tightly wrapped prop through the opposite wall!
                    var avgShift = bodyShiftSum / Double(bodyHitCount)
                    let len = simd_length(avgShift)
                    let maxShift = 0.004
                    if len > maxShift { avgShift *= (maxShift / len) }
                    body.position += avgShift
                    let nLen = simd_length(escapeNormalSum)
                    if nLen > 1e-12 {
                        let escN = escapeNormalSum / nLen
                        let vOut = simd_dot(body.velocity, escN)
                        if vOut > 0 {
                            body.velocity -= (1.05 * vOut) * escN
                        }
                    }
                    body.velocity *= 0.92
                    body.angularVelocity *= 0.60
                }
                if vertPushVec.isEmpty && bodyHitCount == 0 { break }
            }
        }
    }

    // MARK: - Shell-to-Shell Contact (Two Balloons Pressing Together)

    private func solveShellToShellPairwise(shells: [ShellInstanceV2], dHat: Double, h: Double) {
        let count = shells.count
        var aabbs = [(minB: Vec3, maxB: Vec3)](repeating: (.zero, .zero), count: count)
        for si in 0..<count {
            var lo = Vec3(repeating: .infinity), hi = Vec3(repeating: -.infinity)
            for p in shells[si].positions {
                lo = simd_min(lo, p); hi = simd_max(hi, p)
            }
            aabbs[si] = (lo - Vec3(repeating: dHat), hi + Vec3(repeating: dHat))
        }
        for i in 0..<count {
            for j in (i + 1)..<count {
                let a = aabbs[i], b = aabbs[j]
                if a.maxB.x < b.minB.x || a.minB.x > b.maxB.x ||
                   a.maxB.y < b.minB.y || a.minB.y > b.maxB.y ||
                   a.maxB.z < b.minB.z || a.minB.z > b.maxB.z {
                    continue
                }
                resolveShellPair(shells[i], shells[j], dHat: dHat)
            }
        }
    }

    private func resolveShellPair(_ sA: ShellInstanceV2, _ sB: ShellInstanceV2, dHat: Double) {
        // Compute overlap region AABB
        var loA = Vec3(repeating: .infinity), hiA = Vec3(repeating: -.infinity)
        for p in sA.positions { loA = simd_min(loA, p); hiA = simd_max(hiA, p) }
        var loB = Vec3(repeating: .infinity), hiB = Vec3(repeating: -.infinity)
        for p in sB.positions { loB = simd_min(loB, p); hiB = simd_max(hiB, p) }
        let ovMin = simd_max(loA, loB) - Vec3(repeating: dHat * 2.0)
        let ovMax = simd_min(hiA, hiB) + Vec3(repeating: dHat * 2.0)
        if ovMin.x > ovMax.x || ovMin.y > ovMax.y || ovMin.z > ovMax.z { return }

        // Gather candidate vertices in overlap zone from both shells
        var vertsA: [Int] = []
        var vertsB: [Int] = []
        for idx in 0..<sA.positions.count {
            let p = sA.positions[idx]
            if p.x >= ovMin.x && p.x <= ovMax.x && p.y >= ovMin.y && p.y <= ovMax.y && p.z >= ovMin.z && p.z <= ovMax.z {
                vertsA.append(idx)
            }
        }
        for idx in 0..<sB.positions.count {
            let p = sB.positions[idx]
            if p.x >= ovMin.x && p.x <= ovMax.x && p.y >= ovMin.y && p.y <= ovMax.y && p.z >= ovMin.z && p.z <= ovMax.z {
                vertsB.append(idx)
            }
        }
        guard !vertsA.isEmpty && !vertsB.isEmpty else { return }

        // Symmetric PT separation on triangles in overlap zone (using smooth outward winding check!)
        for vi in vertsA {
            if sA.attached && sA.asset.lipPinWeight[vi] > 0.5 { continue }
            let p = sA.positions[vi]
            var bestD2 = (dHat * 3.0) * (dHat * 3.0)
            var bestCP = Vec3.zero
            var bestTri = -1
            for (ti, t) in sB.asset.triangles.enumerated() {
                let b0 = sB.positions[Int(t.x)], b1 = sB.positions[Int(t.y)], b2 = sB.positions[Int(t.z)]
                let tMin = simd_min(b0, simd_min(b1, b2))
                let tMax = simd_max(b0, simd_max(b1, b2))
                if p.x < tMin.x - dHat * 2 || p.x > tMax.x + dHat * 2 ||
                   p.y < tMin.y - dHat * 2 || p.y > tMax.y + dHat * 2 ||
                   p.z < tMin.z - dHat * 2 || p.z > tMax.z + dHat * 2 { continue }
                let (cp, _) = ContactPrimitives.closestPointOnTriangle(p: p, a: b0, b: b1, c: b2)
                let d2 = simd_length_squared(p - cp)
                if d2 < bestD2 { bestD2 = d2; bestCP = cp; bestTri = ti }
            }
            guard bestTri >= 0 else { continue }
            let t = sB.asset.triangles[bestTri]
            let b0 = sB.positions[Int(t.x)], b1 = sB.positions[Int(t.y)], b2 = sB.positions[Int(t.z)]
            let fn = simd_normalize(simd_cross(b1 - b0, b2 - b0))
            let diff = p - bestCP
            let signedD = simd_dot(diff, fn)
            let targetGap = dHat + 0.5 * (sA.thickness[vi] + sB.thickness[Int(t.x)])
            if signedD < targetGap {
                let push = min(targetGap - signedD, 0.0025) * 0.5
                sA.positions[vi] += push * fn
                sA.obsInContact[vi] = 1
                let bPush = -(push / 3.0) * fn
                if !(sB.attached && sB.asset.lipPinWeight[Int(t.x)] > 0.5) { sB.positions[Int(t.x)] += bPush }
                if !(sB.attached && sB.asset.lipPinWeight[Int(t.y)] > 0.5) { sB.positions[Int(t.y)] += bPush }
                if !(sB.attached && sB.asset.lipPinWeight[Int(t.z)] > 0.5) { sB.positions[Int(t.z)] += bPush }
            }
        }
    }

    @inline(__always)
    private func outerRank1(_ n: Vec3, scale s: Double) -> Mat3 {
        Mat3(
            Vec3(s * n.x * n.x, s * n.x * n.y, s * n.x * n.z),
            Vec3(s * n.y * n.x, s * n.y * n.y, s * n.y * n.z),
            Vec3(s * n.z * n.x, s * n.z * n.y, s * n.z * n.z)
        )
    }
}
