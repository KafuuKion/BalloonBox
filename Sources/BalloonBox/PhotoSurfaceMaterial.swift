import Foundation
import simd

/// Editable photoreal parameters for a balloon film or a transparent prop.
/// Colours are display sRGB swatches. The renderer converts them to linear light.
struct PhotoMaterialParameters: Codable, Equatable, Hashable, Sendable {
    /// Swatch of the diffusely scattering surface layer.
    var surfaceColor: SIMD3<Double>
    /// Share of the light that is not specularly reflected and scatters at each wall instead of passing through.
    var opacity: Double
    /// Colour that white light keeps after travelling 1 mm inside the material at density 1.
    var absorptionColor: SIMD3<Double>
    /// Multiplier on the absorption optical depth. Zero does not absorb.
    var absorptionDensity: Double
    /// A thin film of this thickness at every crossing, in millimetres. Nil follows the mesh:
    /// paired inner and outer walls, or a solid for a single closed surface.
    var filmThicknessMM: Double?
    var refractiveIndex: Double
    /// Perceptual roughness. Zero reflects the lights only as large as they are.
    var roughness: Double

    static let thicknessRangeMM = 0.001...50.0
    static let refractiveIndexRange = 1.0...3.0
    static let densityRange = 0.0...100.0

    var isValid: Bool {
        func swatch(_ color: SIMD3<Double>) -> Bool { color.indices.allSatisfy { (0...1).contains(color[$0]) } }
        return swatch(surfaceColor) && swatch(absorptionColor) && (0...1).contains(opacity) &&
            Self.densityRange.contains(absorptionDensity) && Self.refractiveIndexRange.contains(refractiveIndex) &&
            (0...1).contains(roughness) && filmThicknessMM.map(Self.thicknessRangeMM.contains) != false
    }

    /// Clamps picker and text input into the stored ranges. Non-finite input is rejected.
    func clamped() -> Self? {
        let values = [opacity, absorptionDensity, refractiveIndex, roughness, filmThicknessMM ?? 1]
        guard values.allSatisfy(\.isFinite), surfaceColor.indices.allSatisfy({ surfaceColor[$0].isFinite }),
              absorptionColor.indices.allSatisfy({ absorptionColor[$0].isFinite }) else { return nil }
        func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double { min(range.upperBound, max(range.lowerBound, value)) }
        return Self(surfaceColor: simd_clamp(surfaceColor, .zero, .one), opacity: clamp(opacity, 0...1),
                    absorptionColor: simd_clamp(absorptionColor, .zero, .one),
                    absorptionDensity: clamp(absorptionDensity, Self.densityRange),
                    filmThicknessMM: filmThicknessMM.map { clamp($0, Self.thicknessRangeMM) },
                    refractiveIndex: clamp(refractiveIndex, Self.refractiveIndexRange), roughness: clamp(roughness, 0...1))
    }

    /// Absorption coefficient in linear sRGB per metre. A black channel saturates at an optical depth of 40 per mm.
    var absorptionPerMetre: SIMD3<Double> {
        let transmitted = SIMD3(PhotoLighting.linear(absorptionColor.x), PhotoLighting.linear(absorptionColor.y),
                                PhotoLighting.linear(absorptionColor.z))
        let depth = SIMD3<Double>(transmitted.indices.map { min(40, -log(max(transmitted[$0], exp(-40)))) })
        return depth * absorptionDensity * 1000
    }

    /// Blinn-Phong exponent equivalent of the roughness, or infinity for a polished surface.
    var lobeExponent: Double {
        let alpha = roughness * roughness
        return alpha > 0 ? max(0, 2 / (alpha * alpha) - 2) : .infinity
    }

    static let defaultFilmMM = 0.08
}

/// A starting point the editor offers. Each fills every parameter.
enum PhotoMaterialStart: String, CaseIterable, Identifiable, Sendable {
    case clear, roundPink, redLatex, glass

    var id: Self { self }

    var title: String {
        switch self {
        case .clear: PhotoMembraneMaterial.clear.title
        case .roundPink: PhotoMembraneMaterial.roundPink.title
        case .redLatex: "红色乳胶薄膜"
        case .glass: "透明玻璃"
        }
    }

    /// Built-in balloons are a single closed surface. Their film thickness cannot come from the mesh.
    func parameters(singleSurface: Bool) -> PhotoMaterialParameters {
        let film = singleSurface ? PhotoMaterialParameters.defaultFilmMM : nil
        switch self {
        case .clear:
            return .init(surfaceColor: .one, opacity: 0, absorptionColor: .one, absorptionDensity: 0,
                         filmThicknessMM: film, refractiveIndex: 1.5, roughness: 0)
        case .roundPink:
            // Exactly the preset's per-metre absorption, expressed as its 1 mm transmittance.
            let transmitted = PhotoMembraneMaterial.pinkAbsorptionPerMetre.indices.map {
                PhotoLighting.srgb(exp(-PhotoMembraneMaterial.pinkAbsorptionPerMetre[$0] / 1000))
            }
            let swatch = PhotoMembraneMaterial.pinkSwatch
            return .init(surfaceColor: SIMD3(Double(swatch.x), Double(swatch.y), Double(swatch.z)) / 255,
                         opacity: PhotoMembraneMaterial.pinkSurfaceShare,
                         absorptionColor: SIMD3(transmitted[0], transmitted[1], transmitted[2]), absorptionDensity: 1,
                         filmThicknessMM: film, refractiveIndex: 1.5, roughness: 0)
        case .redLatex:
            // A starting appearance, not a measured latex. Thin rubber is mostly translucent red.
            return .init(surfaceColor: SIMD3(240, 69, 84) / 255, opacity: 0.55,
                         absorptionColor: SIMD3(0.95, 0.18, 0.24), absorptionDensity: 1,
                         filmThicknessMM: singleSurface ? 0.1 : nil, refractiveIndex: 1.52, roughness: 0.35)
        case .glass:
            // Clear, like a plain glass shader. Absorption is per millimetre, so even a faint tint at density 1
            // would turn a solid prop tens of centimetres across black. Tint it with a small density instead.
            return .init(surfaceColor: .one, opacity: 0, absorptionColor: .one, absorptionDensity: 0,
                         filmThicknessMM: nil, refractiveIndex: 1.5, roughness: 0)
        }
    }
}

/// The photoreal material assigned to one scene object.
enum PhotoObjectMaterial: Equatable, Hashable, Sendable {
    /// An unmodified research preset for a model with real walls: an imported model or an open balloon.
    case preset(PhotoMembraneMaterial)
    case custom(PhotoMaterialParameters)

    var title: String {
        switch self {
        case .preset(let preset): preset.title
        case .custom: "自定义写实材质"
        }
    }
}

/// Render constants resolved once per frame for a surface with a photoreal material.
struct PhotoMembraneOptics: Equatable, Sendable {
    /// Kept for the authored Round Normal H face roles.
    let preset: PhotoMembraneMaterial?
    let ior: Double
    let surfaceShare: Double
    let surfaceAlbedo: SIMD3<Double>
    /// Opaque parts of the same model (knot, mouth) use this swatch. Nil keeps the authored colour.
    let swatch: SIMD4<UInt8>?
    let absorptionPerMetre: SIMD3<Double>
    /// Metres. Nil traces the mesh walls.
    let filmThickness: Double?
    /// Nil does not reflect the lights. Infinity reflects them only as large as they are.
    let lightLobe: Double?
    /// GGX alpha for glossy reflections of the scene. Zero is a mirror.
    let roughnessAlpha: Double

    init(_ material: PhotoObjectMaterial) {
        switch material {
        case .preset(let preset):
            self.preset = preset
            ior = 1.5
            roughnessAlpha = 0
            filmThickness = nil
            if preset == .roundPink {
                surfaceShare = PhotoMembraneMaterial.pinkSurfaceShare
                surfaceAlbedo = PhotoMembraneMaterial.pinkSurfaceAlbedo
                swatch = PhotoMembraneMaterial.pinkSwatch
                absorptionPerMetre = PhotoMembraneMaterial.pinkAbsorptionPerMetre
            } else {
                surfaceShare = 0
                surfaceAlbedo = .zero
                swatch = nil
                absorptionPerMetre = .zero
            }
            lightLobe = preset == .clear ? nil : .infinity
        case .custom(let parameters):
            preset = nil
            ior = parameters.refractiveIndex
            surfaceShare = parameters.opacity
            surfaceAlbedo = SIMD3(PhotoLighting.linear(parameters.surfaceColor.x), PhotoLighting.linear(parameters.surfaceColor.y),
                                  PhotoLighting.linear(parameters.surfaceColor.z))
            let bytes = (simd_clamp(parameters.surfaceColor, .zero, .one) * 255).rounded(.toNearestOrAwayFromZero)
            swatch = SIMD4(UInt8(bytes.x), UInt8(bytes.y), UInt8(bytes.z), 255)
            absorptionPerMetre = parameters.absorptionPerMetre
            filmThickness = parameters.filmThicknessMM.map { $0 / 1000 }
            lightLobe = parameters.lobeExponent
            roughnessAlpha = parameters.roughness * parameters.roughness
        }
    }

    /// Wall thickness at which `surfaceShare` holds, metres: Round v11's wall at 正常, the area-weighted median
    /// that `--offscreen-photo-gpu-check` reports (BX-56).
    static let referenceWallThickness = 7.44e-6

    /// The scattering share of a real wall `thickness` thick (BX-56). The share leaves the straight path as in a
    /// scattering volume, so what passes unscattered falls as exp(−σh): stretched, thinner latex shows more of what
    /// is behind it, and slack latex hardly any. Without a thickness the share stays as set.
    func surfaceShare(thickness: Double?) -> Double {
        guard let thickness, thickness > 0, surfaceShare > 0, surfaceShare < 1 else { return surfaceShare }
        return 1 - pow(1 - surfaceShare, thickness / Self.referenceWallThickness)
    }

    var isCustom: Bool { preset == nil }
    /// Geometric walls carry absorption between paired crossings.
    var absorbsBetweenWalls: Bool { filmThickness == nil && absorptionPerMetre != .zero }

    static func pathTransmission(distance: Double, absorption: SIMD3<Double>) -> SIMD3<Double> {
        let extinction = -distance * absorption
        return [exp(extinction.x), exp(extinction.y), exp(extinction.z)]
    }

    /// Combines the reflected lobe of a light of the given angular size with the material's roughness lobe.
    func reflectionLobe(emitter: Double) -> Double {
        guard let lightLobe else { return 0 }
        if lightLobe == .infinity { return emitter }
        if emitter == .infinity { return lightLobe }
        return 1 / (1 / max(emitter, 1e-6) + 1 / max(lightLobe, 1e-6))
    }
}
