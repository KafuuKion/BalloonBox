import Foundation
import simd

typealias DynamicsPoint = SIMD3<Double>
typealias DynamicsTriangle = SIMD3<Int32>

/// Gas inventory at one atmosphere, in cubic metres. The active pump
/// setting controls either direction, including when contact deforms the wall.
enum GasFlow {
    static func advance(_ air: Double, target: Double, rate: Double, dt: Double) -> Double {
        let delta = target - air
        let change = rate * dt
        guard change > 0 else { return air }
        return abs(delta) <= change ? target : air + (delta > 0 ? change : -change)
    }
}

/// Legacy v24 broad-support elastic memory record kept strictly for backward Codable decoding.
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
