import Foundation
import simd

/// Whole-body motion a free balloon takes from its own sustained local force (BX-33) and its enabled
/// anchors (BX-07), in the scene's metre, second and +Y-up frame.
///
/// The shell keeps deforming as on a fixed balloon; this adds what the free body feels:
/// - The force's resultant acts at its patch centre on the rest shell. Point and direction are in the
///   balloon's frame, so a push rides with the balloon like a hand on its skin: one through the centre
///   only drifts it, an off-centre one also turns it.
/// - Each enabled anchor holds its material point toward the anchor's world target with a soft
///   point constraint (a critically damped spring at `anchorFrequency`, solved implicitly so several
///   stiff anchors stay stable). One anchor is a pin the balloon can swing about; two or more also
///   hold its orientation. The local patch still closes the remaining gap, so the anchored skin
///   reaches the target exactly while the body hangs a few millimetres off it.
/// - While driven (or still turning) the balloon meets quadratic air drag and damped spin. Without a
///   drive or spin it keeps the existing preview fall untouched, so free balloons in earlier scenes
///   move as before.
/// The legacy preview and the mixed OPEN world share this velocity update. Each runs its own
/// pose and contact integration exactly once.
enum FreeBalloonDynamics {
    typealias Point = SIMD3<Double>

    struct Anchor: Equatable, Sendable {
        let localPoint: Point
        let worldTarget: Point
    }

    /// What drives one free balloon this step. Anchor targets are fixed during a step; the force's
    /// resultant is read per step since the force advances in the same loop.
    struct Drive: Equatable, Sendable {
        var load: ImportedSurfaceForce.BodyLoad?
        var anchors: [Anchor]
    }

    /// Engineering estimates, not measured material values:
    /// - effective mass of the balloon's bounding ellipsoid: the enclosed air, about half the displaced
    ///   air moving with it (a sphere's added mass), and a latex skin of 14 g/m² (a 28 cm party balloon's
    ///   3.5 g over its inflated area), so a 28 cm balloon comes to about 24 g and a 9 cm one to 1 g;
    /// - sphere drag coefficient over the equal-volume sphere's frontal area;
    /// - spin damping of 1.5 per second, faster than the 0.45 of a dense prop, plus form drag on the turning
    ///   shell, torque 0.5 rho R^5 omega² for its equal-volume radius R, which bounds the spin a strong
    ///   off-centre push can give a light balloon;
    /// - a contact takes 18 % of the spin, as the preview contact takes 18 % of the sliding speed;
    /// - anchors at 5 Hz, critically damped, relative to the body's response at the anchored point: under
    ///   the preview's 2.6 m/s² fall one anchor above the centre settles g / (2 pi f)² = 2.6 mm off its
    ///   target, and anchors beside it a few millimetres, as the body can also tip about them.
    static let airDensity = 1.2
    static let airMassPerDisplacedAir = 1.5
    static let skinKilogramsPerSquareMetre = 0.014
    static let dragCoefficient = 0.47
    static let spinDampingPerSecond = 1.5
    static let spinDragCoefficient = 0.5
    static let contactSpinKept: Float = 0.82
    static let anchorFrequency = 5.0
    static let anchorDampingRatio = 1.0
    /// Gauss-Seidel passes over several anchors. One anchor is exact in a single pass.
    static let anchorPasses = 4
    /// Below this spin (radians per second) an undriven balloon stops turning and returns to the
    /// existing preview fall.
    static let restingSpin = 1e-4

    /// The preview's downward acceleration for a free balloon, in m/s²: an air-filled balloon's small
    /// net weight over its effective mass. The plain preview fall uses the same value.
    static let previewGravity: Float = 2.6

    struct Body: Sendable {
        let mass: Double
        let localInverseInertia: Point
        /// 0.5 rho Cd A / m: the speed-squared drag deceleration per unit speed.
        let dragPerMetre: Double
        /// The spin-squared form drag's angular deceleration per unit spin, over the mean moment of inertia.
        let spinDragPerRadian: Double
    }

    /// A gentle starting load for a new force on a free balloon: twice its preview weight, which drifts
    /// it at a walking pace against air drag. A fixed balloon's draft keeps the deformation-sized load.
    static func gentlePushNewtons(size: SIMD3<Float>) -> Double {
        let newtons = 2 * body(size: size).mass * Double(previewGravity)
        let digits = pow(10, 2 - floor(log10(newtons)))
        return (newtons * digits).rounded() / digits
    }

    static func body(size: SIMD3<Float>) -> Body {
        let half = simd_max(Point(size) / 2, Point(repeating: 0.0005))
        let volume = 4 / 3 * Double.pi * half.x * half.y * half.z
        // Knud Thomsen's ellipsoid surface approximation, within about 1 %.
        let p = 1.6075
        let mean = (pow(half.x * half.y, p) + pow(half.x * half.z, p) + pow(half.y * half.z, p)) / 3
        let surface = 4 * Double.pi * pow(mean, 1 / p)
        let mass = airMassPerDisplacedAir * airDensity * volume + skinKilogramsPerSquareMetre * surface
        let square = half * half
        // Solid ellipsoid of the same mass about its centre.
        let inertia = mass / 5 * Point(square.y + square.z, square.x + square.z, square.x + square.y)
        let radius = cbrt(half.x * half.y * half.z)
        let area = Double.pi * radius * radius
        let meanInertia = (inertia.x + inertia.y + inertia.z) / 3
        return Body(mass: mass, localInverseInertia: 1 / inertia,
                    dragPerMetre: 0.5 * airDensity * dragCoefficient * area / mass,
                    spinDragPerRadian: spinDragCoefficient * airDensity * pow(radius, 5) / meanInertia)
    }

    /// After the preview contact pass: a balloon it moved loses part of its spin to the contact.
    static func touched(_ balloon: inout SceneObject, before: SceneObject) {
        guard balloon.position != before.position || balloon.velocity != before.velocity else { return }
        balloon.angularVelocity *= contactSpinKept
    }

    /// Whether the balloon needs this model this step: a force or anchor acts, or it is still turning.
    static func isDriven(_ balloon: SceneObject, by drive: Drive?) -> Bool {
        drive != nil || balloon.angularVelocity != .zero
    }

    /// Gravity, the force, drag and anchors on velocity, then the pose. The caller runs the existing
    /// contact pass afterwards.
    @MainActor
    static func integrate(_ balloon: inout SceneObject, step: Float, drive: Drive?) {
        let dt = Double(step)
        let body = body(size: balloon.size)
        let pose = MembranePose(balloon)
        let rotation = pose.rotation
        var velocity = Point(balloon.velocity)
        var spin = Point(balloon.angularVelocity)
        advanceVelocity(body: body, drive: drive, position: pose.origin, rotation: rotation,
                        velocity: &velocity, spin: &spin, dt: dt)
        let position = pose.origin + velocity * dt
        balloon.position = SIMD3<Float>(position)
        balloon.velocity = SIMD3<Float>(velocity)
        balloon.angularVelocity = SIMD3<Float>(spin)
        let speed = simd_length(spin)
        if speed > 0 {
            let turned = simd_normalize(simd_quatd(angle: speed * dt, axis: spin / speed) * rotation)
            balloon.rotationDegrees = SceneState.rotationDegrees(for: turned)
        }
    }

    static func advanceVelocity(body: Body, drive: Drive?, position: Point, rotation: simd_quatd,
                                velocity: inout Point, spin: inout Point, dt: Double) {
        velocity.y -= Double(previewGravity) * dt
        guard drive != nil || spin != .zero else { return }
        let inverseInertia = worldInverseInertia(body.localInverseInertia, rotation)
        if let load = drive?.load {
            let force = rotation.act(load.localNewtons)
            let arm = rotation.act(load.localPoint)
            velocity += force * (dt / body.mass)
            spin += inverseInertia * simd_cross(arm, force) * dt
        }
        // Implicit in speed, so a large push or a fast fall cannot reverse the motion.
        velocity /= 1 + body.dragPerMetre * simd_length(velocity) * dt
        spin *= exp(-spinDampingPerSecond * dt) / (1 + body.spinDragPerRadian * simd_length(spin) * dt)
        if let anchors = drive?.anchors, !anchors.isEmpty {
            holdAnchors(anchors, body: body, position: position, rotation: rotation,
                        inverseInertia: inverseInertia, velocity: &velocity, spin: &spin, dt: dt)
        }
        if drive == nil, simd_length(spin) < restingSpin { spin = .zero }
    }

    private static func worldInverseInertia(_ local: Point, _ rotation: simd_quatd) -> simd_double3x3 {
        let basis = simd_double3x3(rotation)
        return basis * simd_double3x3(diagonal: local) * basis.transpose
    }

    private static func cross(_ v: Point) -> simd_double3x3 {
        simd_double3x3(rows: [Point(0, -v.z, v.y), Point(v.z, 0, -v.x), Point(-v.y, v.x, 0)])
    }

    /// Soft point constraints in the form of Box2D's soft step (Catto): a spring and damper given as a
    /// frequency and damping ratio, solved on velocity with the step's implicit coefficients. The
    /// equilibrium sag under gravity g is g / omega², independent of mass and time step.
    private static func holdAnchors(_ anchors: [Anchor], body: Body, position: Point, rotation: simd_quatd,
                                    inverseInertia: simd_double3x3, velocity: inout Point, spin: inout Point,
                                    dt: Double) {
        let omega = 2 * Double.pi * anchorFrequency
        let zeta = anchorDampingRatio
        let a = dt * omega * (2 * zeta + dt * omega)
        let biasRate = omega / (2 * zeta + dt * omega)
        let massScale = a / (1 + a)
        let impulseScale = 1 / (1 + a)
        let identity = matrix_identity_double3x3
        struct Row {
            let arm: Point
            let bias: Point
            let effectiveMass: simd_double3x3
            var total = Point.zero
        }
        var rows: [Row] = anchors.compactMap { anchor in
            let arm = rotation.act(anchor.localPoint)
            let error = position + arm - anchor.worldTarget
            let skew = cross(arm)
            let response = (1 / body.mass) * identity - skew * inverseInertia * skew
            guard abs(response.determinant) > 0 else { return nil }
            return Row(arm: arm, bias: biasRate * error, effectiveMass: response.inverse)
        }
        let passes = rows.count == 1 ? 1 : anchorPasses
        for _ in 0..<passes {
            for index in rows.indices {
                let row = rows[index]
                let pointVelocity = velocity + simd_cross(spin, row.arm)
                let impulse = -massScale * (row.effectiveMass * (pointVelocity + row.bias)) - impulseScale * row.total
                rows[index].total += impulse
                velocity += impulse / body.mass
                spin += inverseInertia * simd_cross(row.arm, impulse)
            }
        }
    }
}
