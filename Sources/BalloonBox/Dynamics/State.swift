import Foundation
import simd

typealias DynamicsPoint = SIMD3<Double>
typealias DynamicsTriangle = SIMD3<Int32>

/// Elastic memory of a broad support. The source identifies the face that
/// loaded this mode. It may already have left the scene during relaxation.
struct DynamicsCompression: Codable, Sendable, Equatable {
    var id: UUID
    var face: Int
    var axis: DynamicsPoint
    var strain: Double
    var rate = 0.0

    var valid: Bool {
        (0..<6).contains(face) && strain.isFinite && strain >= 0 && rate.isFinite &&
            abs(simd_length_squared(axis) - 1) <= 64 * Double(Float.ulpOfOne)
    }
}

struct DynamicsReference: Sendable {
    var positions: [DynamicsPoint]
    var pressure: Double
}

/// World-space SI throughout. Mesh vertices on bodies are relative to their centre of mass.
enum DynamicsShape: Sendable {
    case sphere(radius: Double)
    case box(half: DynamicsPoint)
    case mesh(vertices: [DynamicsPoint], triangles: [DynamicsTriangle])
}

enum DynamicsCommand: Sendable {
    case pause(Bool)
    case inflate(id: UUID, target: Double, rate: Double)
    case fix(id: UUID, fixed: Bool)
    case move(id: UUID, position: DynamicsPoint, rotation: simd_quatd)
    case release(id: UUID, velocity: DynamicsPoint = .zero, angularVelocity: DynamicsPoint = .zero)
    case force(id: UUID, node: Int, value: DynamicsPoint)
    case clearForces(id: UUID)
    case pin(id: UUID, node: Int, target: DynamicsPoint?)
    case remove(UUID)
}

/// One owner on the physics worker. The immutable topology survives all steps.
final class DynamicsShell {
    let id: UUID
    let rest: [DynamicsPoint]
    let triangles: [DynamicsTriangle]
    let stiffness: [Double]
    let limit: Double
    let referenceThickness: Double
    let mass: [Double]
    let mouth: [Int32]
    let mouthArea: Double
    let puffedAir: Double
    let atmosphere = 101325.0
    let anchorMask: [Bool]
    /// Pose of the manipulation pivot. Asset geometry and references arrive in world space.
    var position = DynamicsPoint.zero
    var rotation = simd_quatd(real: 1, imag: .zero)
    var fixed: [Bool]
    var attached = true
    var dragging = false
    var destination: (position: DynamicsPoint, rotation: simd_quatd)?
    var referenceRotation = simd_quatd(real: 1, imag: .zero)
    var referenceTranslation = DynamicsPoint.zero
    var inverseMass: [Double]
    // Derived from the current load during the material sweeps. Never
    // retained across integration steps or written into a saved scene.
    var supportMobility = [Double]()
    var positions: [DynamicsPoint]
    var previous: [DynamicsPoint]
    var velocities: [DynamicsPoint]
    var bias: [DynamicsPoint]
    var thickness: [Double]
    var reference: [DynamicsPoint]
    var referencePressure = 0.0
    var referenceAt: ((Double) -> DynamicsReference?)?
    var air: Double
    var target: Double
    var rate = 0.001
    var occupiedVolume = 0.0
    var compression: [DynamicsCompression] = []
    var roll: DynamicsRoll?
    var pressure = 0.0
    var volume = 0.0
    var iterations = 3
    var forces: [Int: DynamicsPoint] = [:]
    var anchors: [Int: DynamicsPoint] = [:]
    var asleep = false
    var quiet = 0.0
    var referenceAir: Double?
    var acceleration = DynamicsPoint.zero
    var velocityDamping = 20.0

    init(id: UUID, rest: [DynamicsPoint], triangles: [DynamicsTriangle], stiffness: [Double],
         limit: Double, referenceThickness: Double, positions: [DynamicsPoint], fixed: [Bool],
         air: Double, mouth: [Int32] = [], mouthArea: Double = 0, puffedAir: Double = 0,
         density: Double = 930) {
        precondition(rest.count == positions.count && !rest.isEmpty && rest.count == fixed.count)
        precondition(triangles.count == stiffness.count && !triangles.isEmpty)
        precondition(referenceThickness > 0 && density > 0 && limit > 0 && air > 0)
        self.id = id
        self.rest = rest
        self.triangles = triangles
        self.stiffness = stiffness
        self.limit = limit
        self.referenceThickness = referenceThickness
        self.positions = positions
        previous = positions
        reference = positions
        self.fixed = fixed
        anchorMask = fixed
        attached = fixed.contains(true)
        self.air = air
        target = air
        self.mouth = mouth
        self.mouthArea = mouthArea
        self.puffedAir = puffedAir
        velocities = Array(repeating: .zero, count: rest.count)
        bias = velocities
        thickness = Array(repeating: referenceThickness, count: rest.count)
        var masses = [Double](repeating: 0, count: rest.count)
        for t in triangles {
            let a = Int(t.x), b = Int(t.y), c = Int(t.z)
            let area = simd_length(simd_cross(rest[b] - rest[a], rest[c] - rest[a])) * 0.5
            let share = density * referenceThickness * area / 3
            masses[a] += share
            masses[b] += share
            masses[c] += share
        }
        mass = masses
        inverseMass = masses.indices.map { fixed[$0] || masses[$0] <= 0 ? 0 : 1 / masses[$0] }
    }
}

final class DynamicsBody {
    let id: UUID
    let shape: DynamicsShape
    let mass: Double
    let inertia: DynamicsPoint
    let volume: Double
    let radius: Double
    var position: DynamicsPoint
    var rotation: simd_quatd
    var previousPosition: DynamicsPoint
    var previousRotation: simd_quatd
    var velocity: DynamicsPoint
    var angularVelocity: DynamicsPoint
    var contactImpulse = DynamicsPoint.zero
    var contactAngularImpulse = DynamicsPoint.zero
    var bias = DynamicsPoint.zero
    var angularBias = DynamicsPoint.zero
    var inside: UUID?
    var fixed: Bool
    var dragging = false
    var asleep = false
    var quiet = 0.0
    /// Optional velocity law for free bodies with their own weight, drag and point constraints.
    var integrateVelocity: ((DynamicsBody, Double) -> Void)?
    var gravity = DynamicsPoint(0, -9.81, 0)
    var force = DynamicsPoint.zero
    var torque = DynamicsPoint.zero
    var destination: (position: DynamicsPoint, rotation: simd_quatd)?
    var inverseMass: Double { fixed || dragging ? 0 : 1 / mass }
    var inverseInertia: simd_double3x3 {
        guard inverseMass > 0 else { return simd_double3x3(diagonal: .zero) }
        let r = simd_double3x3(rotation)
        return r * simd_double3x3(diagonal: 1 / inertia) * r.transpose
    }

    init(id: UUID, shape: DynamicsShape, position: DynamicsPoint,
         rotation: simd_quatd = simd_quatd(real: 1, imag: .zero),
         mass: Double, inertia: DynamicsPoint, fixed: Bool = false, inside: UUID? = nil,
         velocity: DynamicsPoint = .zero, angularVelocity: DynamicsPoint = .zero) {
        precondition(mass > 0 && simd_reduce_min(inertia) > 0)
        self.id = id
        self.shape = shape
        self.mass = mass
        self.inertia = inertia
        self.position = position
        self.rotation = simd_normalize(rotation)
        previousPosition = position
        previousRotation = self.rotation
        self.fixed = fixed
        self.inside = inside
        self.velocity = velocity
        self.angularVelocity = angularVelocity
        switch shape {
        case .sphere(let r):
            radius = r
            volume = 4 * .pi * r * r * r / 3
        case .box(let h):
            radius = simd_length(h)
            volume = 8 * h.x * h.y * h.z
        case .mesh(let x, let triangles):
            radius = x.reduce(0.0) { max($0, simd_length($1)) }
            var v = 0.0
            for t in triangles { v += simd_dot(x[Int(t.x)], simd_cross(x[Int(t.y)], x[Int(t.z)])) / 6 }
            volume = abs(v)
        }
    }
}

struct DynamicsSnapshot: Sendable {
    struct Shell: Sendable {
        let id: UUID
        let position: DynamicsPoint
        let rotation: simd_quatd
        let fixed: Bool
        let dragging: Bool
        let positions: [DynamicsPoint]
        let velocities: [DynamicsPoint]
        let thickness: [Double]
        let air: Double
        let target: Double
        let volume: Double
        let pressure: Double
        let occupiedVolume: Double
        let asleep: Bool
        let compression: [DynamicsCompression]
    }
    struct Body: Sendable {
        let id: UUID
        let position: DynamicsPoint
        let rotation: simd_quatd
        let velocity: DynamicsPoint
        let angularVelocity: DynamicsPoint
        /// Contact impulse summed over this step, world N·s.
        let contactImpulse: DynamicsPoint
        let contactAngularImpulse: DynamicsPoint
        let inside: UUID?
        let fixed: Bool
        let dragging: Bool
        let asleep: Bool
    }
    let revision: UInt64
    let time: Double
    let paused: Bool
    let shells: [Shell]
    let bodies: [Body]
    let substeps: Int
    let projected: Int
    let unresolved: Int
    let maxPenetration: Double
}
