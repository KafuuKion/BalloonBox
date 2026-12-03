import Foundation
import simd

struct PhotoKeyLightArea: Codable, Equatable, Sendable {
    var diameter: Double = 0
    var distance: Double = 1

    var isValid: Bool {
        diameter.isFinite && diameter >= 0 && distance.isFinite && distance > 0
    }
}

/// The points of a light's disk a photoreal frame traces for a soft shadow. Every light with a size uses the
/// same 16-point pattern, rotated per camera sample. Saving always renders with the standard tier.
enum PhotoShadowSampling {
    /// One point in each equal-area quarter of the 16-point pattern, spread around the disk. Their mean squared
    /// radius equals the full pattern's, so the penumbra keeps its width.
    static let balancedIndices = [0, 4, 11, 15]

    /// Equal-area unit-disk strata with a golden-angle offset, rotated per camera sample like the key disk.
    /// Added lights with a size trace this pattern; the 32 rows are the rotations.
    static let diskPattern: [[SIMD2<Double>]] = (0..<32).map { phase in
        let goldenAngle = Double.pi * (3 - sqrt(5.0))
        let rotation = 2 * Double.pi * Double(phase) / 32
        return (0..<16).map { index in
            let r = sqrt((Double(index) + 0.5) / 16)
            let angle = rotation + Double(index) * goldenAngle
            return SIMD2(r * cos(angle), r * sin(angle))
        }
    }

    /// All 16 points, the four above, or only the centre, which casts a hard shadow.
    static func subset<Point>(_ pattern: [Point], centre: Point, quality: PhotoPreviewQuality) -> [Point] {
        switch quality {
        case .standard: pattern
        case .balanced: balancedIndices.map { pattern[$0] }
        case .fast: [centre]
        }
    }
}

struct PhotoKeyLightDisk: Sendable {
    private static let phaseCount = 32
    private static let pointsPerPhase = 16
    private let positions: [[SIMD3<Double>]]
    let axis: SIMD3<Double>

    init?(settings: PhotoKeyLightArea, focus: SIMD3<Double>, axis: SIMD3<Double>, cameraRight: SIMD3<Double>,
          quality: PhotoPreviewQuality = .standard) {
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
            let pattern = (0..<Self.pointsPerPhase).map { index in
                let r = radius * sqrt((Double(index) + 0.5) / Double(Self.pointsPerPhase))
                let angle = rotation + Double(index) * goldenAngle
                return center + r * (cos(angle) * tangent + sin(angle) * bitangent)
            }
            return PhotoShadowSampling.subset(pattern, centre: center, quality: quality)
        }
    }

    /// Every rotation's points, in phase order, for the GPU tracer.
    var phases: [[SIMD3<Double>]] { positions }

    func points(for sample: SIMD2<Double>) -> [SIMD3<Double>] {
        // The four camera samples of a pixel use independent deterministic rotations, avoiding fixed bands.
        let x = UInt64(sample.x * 4), y = UInt64(sample.y * 4)
        let coordinate = (x &* 0x9e3779b97f4a7c15) ^ (y &* 0xbf58476d1ce4e5b9)
        let mixed = (coordinate ^ (coordinate >> 30)) &* 0x94d049bb133111eb
        let phase = (mixed ^ (mixed >> 31)) % UInt64(Self.phaseCount)
        return positions[Int(phase)]
    }
}
