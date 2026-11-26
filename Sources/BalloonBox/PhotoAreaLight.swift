import Foundation
import simd

struct PhotoKeyLightArea: Codable, Equatable, Sendable {
    var diameter: Double = 0
    var distance: Double = 1

    var isValid: Bool {
        diameter.isFinite && diameter >= 0 && distance.isFinite && distance > 0
    }
}

struct PhotoKeyLightDisk: Sendable {
    private static let phaseCount = 32
    private static let pointsPerPhase = 16
    private let positions: [[SIMD3<Double>]]
    let axis: SIMD3<Double>

    init?(settings: PhotoKeyLightArea, focus: SIMD3<Double>, axis: SIMD3<Double>, cameraRight: SIMD3<Double>) {
        guard settings.isValid, settings.diameter > 0 else { return nil }
        let center = focus + settings.distance * axis
        let tangent = simd_normalize(cameraRight - simd_dot(cameraRight, axis) * axis)
        let bitangent = simd_cross(axis, tangent)
        let radius = settings.diameter / 2
        self.axis = axis
        // Equal-area radial strata with a golden-angle offset spread the samples over the disk.
        let goldenAngle = Double.pi * (3 - sqrt(5.0))
        positions = (0..<Self.phaseCount).map { phase in
            let rotation = 2 * Double.pi * Double(phase) / Double(Self.phaseCount)
            return (0..<Self.pointsPerPhase).map { index in
                let r = radius * sqrt((Double(index) + 0.5) / Double(Self.pointsPerPhase))
                let angle = rotation + Double(index) * goldenAngle
                return center + r * (cos(angle) * tangent + sin(angle) * bitangent)
            }
        }
    }

    func points(for sample: SIMD2<Double>) -> [SIMD3<Double>] {
        // The four camera samples of a pixel use independent deterministic rotations, avoiding fixed bands.
        let x = UInt64(sample.x * 4), y = UInt64(sample.y * 4)
        let coordinate = (x &* 0x9e3779b97f4a7c15) ^ (y &* 0xbf58476d1ce4e5b9)
        let mixed = (coordinate ^ (coordinate >> 30)) &* 0x94d049bb133111eb
        let phase = (mixed ^ (mixed >> 31)) % UInt64(Self.phaseCount)
        return positions[Int(phase)]
    }
}
