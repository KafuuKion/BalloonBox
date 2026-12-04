import Foundation

/// An image-space geometric pupil. The renderer normalizes the sampled weights
/// to unit energy: optical vignetting changes the blur shape, not scene exposure.
struct CameraBokehPupil {
    private let normals: [SIMD2<Float>]
    private let inverseApothem: Float
    private let softness: Float
    private let rim: Float
    private let clipOffset: SIMD2<Float>
    private let axis: SIMD2<Float>
    private let squeeze: Float

    /// Field is sensor displacement divided by half its diagonal (corner length 1).
    /// Positive defocus denotes a foreground emitter. Zero blades selects a circle.
    /// The blade angle turns the polygon alike across the frame; the swirl acts off axis on every shape.
    /// Behind the focus both turn the opposite way.
    init(bladeCount: Int, softness: Float, rim: Float, catsEye: Float,
         bladeRadians: Float, swirlRadians: Float, field: SIMD2<Float>, defocusSign: Float) {
        self.softness = min(1, max(0, softness))
        self.rim = min(1, max(0, rim))
        let fieldLength = hypot(field.x, field.y)
        let fieldStrength = min(1, fieldLength)
        let radial = fieldLength > 0 ? field / fieldLength : SIMD2<Float>(1, 0)
        let sign: Float = defocusSign < 0 ? -1 : 1
        let swirl = swirlRadians * sign
        let cs = cos(swirl), sn = sin(swirl)
        axis = SIMD2(radial.x * cs - radial.y * sn, radial.x * sn + radial.y * cs)
        // A mild off-axis astigmatic stretch along the radial direction turned by the swirl
        // gives a rotating defocus footprint. Pupils at the centre of the field stay unstretched.
        squeeze = 1 + 0.55 * fieldStrength * abs(sin(swirl))
        clipOffset = radial * Self.catEyeOffset(amount: catsEye, fieldStrength: fieldStrength)
        if bladeCount >= 3 {
            let count = min(32, bladeCount)
            let angle = bladeRadians * sign
            inverseApothem = 1 / cos(.pi / Float(count))
            normals = (0..<count).map { index in
                let theta = angle + Float(index) * 2 * .pi / Float(count)
                return SIMD2(cos(theta), sin(theta))
            }
        } else {
            normals = []
            inverseApothem = 1
        }
    }

    static func catEyeOffset(amount: Float, fieldStrength: Float) -> Float {
        0.55 * min(1, max(0, amount)) * fieldStrength
    }

    static func featherWidth(softness: Float) -> Float { 0.45 * min(1, max(0, softness)) }

    static let rimCentre: Float = 0.82
    static let rimHalfWidth: Float = 0.14

    static func rimWeight(at radius: Float, amount: Float) -> Float {
        let band = max(0, 1 - abs(radius - rimCentre) / rimHalfWidth)
        return 1 - 0.72 * amount + 4 * amount * band * band
    }

    static func feathered(_ weight: Float, at radius: Float, width: Float) -> Float {
        guard width > 0 else { return weight }
        let edge = min(1, (1 - radius) / width)
        return weight * edge * edge * (3 - 2 * edge)
    }

    func weight(at unitOffset: SIMD2<Float>) -> Float {
        let along = unitOffset.x * axis.x + unitOffset.y * axis.y
        let p = unitOffset + axis * (along * (squeeze - 1))
        let a = p + clipOffset, b = p - clipOffset
        var radiusSquared = max(a.x * a.x + a.y * a.y, b.x * b.x + b.y * b.y)
        guard radiusSquared < 1 else { return 0 }
        if !normals.isEmpty {
            var support: Float = 0
            for normal in normals {
                support = max(support, normal.x * p.x + normal.y * p.y)
            }
            support *= inverseApothem
            radiusSquared = max(radiusSquared, support * support)
            guard radiusSquared < 1 else { return 0 }
        }
        if softness == 0 && rim == 0 { return 1 }
        let radius = sqrt(radiusSquared)
        // Redistribute energy toward the pupil perimeter. A defocused line
        // samples this annulus twice and develops a pair of parallel ridges.
        return Self.feathered(Self.rimWeight(at: radius, amount: rim), at: radius,
                              width: Self.featherWidth(softness: softness))
    }

    /// Apply to straight, scene-linear RGB before the defocused contribution
    /// is multiplied by coverage. One is reference white, not a channel limit.
    static func boosted(_ linearRGB: SIMD3<Float>, amount: Float) -> SIMD3<Float> {
        let luminance = 0.2126 * linearRGB.x + 0.7152 * linearRGB.y + 0.0722 * linearRGB.z
        let excess = max(0, luminance - 0.72)
        let strength = min(Float(CameraLensSettings.highlightBoostRange.upperBound), max(0, amount))
        let gain = 1 + strength * (excess / (0.75 + excess))
        return linearRGB * gain
    }
}
