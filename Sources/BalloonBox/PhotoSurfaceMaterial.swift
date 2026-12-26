import Foundation
import simd

extension OpenBalloon {
    /// One continuous interpolation between the two approved appearances. No solver state is changed.
    func opticalStretch(air current: Double) -> Double {
        let slack = air(at: .puffed), full = air(at: .normal)
        guard full > slack else { return current > slack ? 1 : 0 }
        let t = min(1, max(0, (current - slack) / (full - slack)))
        return t * t * (3 - 2 * t)
    }
}

/// A stretched latex sheet transmits coloured light along the incident ray. The two surfaces of a
/// sheet are much closer together than the camera can resolve, while the front and rear sheets remain separate.
struct PhotoCrystalLatex: Equatable, Sendable {
    let transmission: SIMD3<Double>
    let body: SIMD3<Double>
    let roll: SIMD3<Double>

    static let ior = 1.46
    var roughness = 0.14
    var isClearPink = false

    // Shared 2026-12-26 palette. The white interface passes light to an absorbing wall.
    // Keep the roll separate, and interpolate the positive absorption density in log space.
    static let relaxedAbsorption = (1 - SIMD3<Double>(0.967816174, 0.047619049, 0.476678401)) * 1157.1766
    static func clearPink(stretch t: Double) -> Self {
        let relaxed = SIMD3<Double>(0.967816174, 0.047619049, 0.476678401)
        let inflated = SIMD3<Double>(0.983989358, 0.047619049, 0.604189992)
        let density = 1157.1766 * pow(22000 / 1157.1766, t)
        let sigma = (1 - (relaxed + (inflated - relaxed) * t)) * density
        let transmittance = PhotoMembraneOptics.pathTransmission(distance: PhotoMembraneOptics.referenceWallThickness,
                                                                  absorption: sigma)
        return Self(transmission: transmittance, body: [1, 0.42, 0.65], roll: [0.98, 0.045, 0.25],
                    roughness: 0.12 - 0.075 * t, isClearPink: true)
    }

    func resolved(stretch: Double) -> Self {
        isClearPink ? Self.clearPink(stretch: stretch) : self
    }

    /// The estimated photographic key is a vertical softbox on the crystal surface.
    static func keyReflection(towards reflected: SIMD3<Double>, light: SIMD3<Double>) -> Double {
        guard simd_dot(reflected, light) > 0 else { return 0 }
        let horizontal = simd_length_squared(SIMD2(light.x, light.z))
        let across = horizontal > 1e-6 ? SIMD3(-light.z, 0, light.x) / sqrt(horizontal) : SIMD3(1, 0, 0)
        let x = simd_dot(reflected, across)
        let y = simd_dot(reflected, simd_cross(light, across))
        // Concentrate the same softbox energy into a clearer reflected highlight.
        return 14 * exp(-230 * x * x - 42 * y * y)
    }

    var absorptionPerMetre: SIMD3<Double> {
        SIMD3(-log(transmission.x), -log(transmission.y), -log(transmission.z)) / PhotoMembraneOptics.referenceWallThickness
    }

    struct Lobes {
        let through: Double
        let tint: SIMD3<Double>
        let diffuse: Double
        let diffuseRGB: SIMD3<Double>
        let gloss: Double
        let distance: Double
    }

    func lobes(cosine: Double, thickness: Double?, isRoll: Bool, absorption: SIMD3<Double>) -> Lobes {
        let c = min(1, abs(cosine))
        let eta = Self.ior
        let ct = sqrt(max(0, 1 - (1 - c * c) / (eta * eta)))
        let s = (c - eta * ct) / (c + eta * ct)
        let p = (eta * c - ct) / (eta * c + ct)
        let fresnel = (s * s + p * p) * 0.5
        let gloss = (2 * fresnel / (1 + fresnel)) * (isRoll ? 0.9 : 1)
        let wall = thickness ?? PhotoMembraneOptics.referenceWallThickness
        let length = wall / ct
        if isClearPink {
            let share = isRoll ? 0.55 : 1.0
            let tint = PhotoMembraneOptics.pathTransmission(distance: length, absorption: isRoll ? Self.relaxedAbsorption : absorption)
            return Lobes(through: (1 - gloss) * share, tint: isRoll ? tint * roll : tint,
                         diffuse: (1 - gloss) * (1 - share), diffuseRGB: isRoll ? roll : .one, gloss: gloss, distance: length)
        }
        let grazing = 1 / ct - 1
        let scatter = isRoll ? 0.985 : 1 - exp(-(0.05 + 7 * grazing * grazing) * wall / PhotoMembraneOptics.referenceWallThickness)
        return Lobes(through: (1 - gloss) * (1 - scatter),
                     tint: PhotoMembraneOptics.pathTransmission(distance: length, absorption: absorption),
                     diffuse: (1 - gloss) * scatter, diffuseRGB: isRoll ? roll : body, gloss: gloss, distance: length)
    }

    func previewOpacity(thickness: Double?, isRoll: Bool = false) -> Float {
        if isRoll { return 1 }
        let wall = thickness ?? PhotoMembraneOptics.referenceWallThickness
        if isClearPink {
            // The raster preview composites one colour over the background. Match green attenuation
            // through two walls and retain a small contribution from the two interfaces.
            return Float(1 - 0.88 * exp(-2 * wall * absorptionPerMetre.y))
        }
        let density = wall / PhotoMembraneOptics.referenceWallThickness
        // Approximate the apparent colour and rear wall with the rasterizer's single-channel alpha.
        return Float(1 - exp(-0.27 * density))
    }

    func previewParts(of object: PhotoObject) -> [PhotoObject] {
        let mesh = object.mesh
        let latex = resolved(stretch: object.opticalStretch)
        func part(_ indices: [UInt32], isRoll: Bool) -> PhotoObject {
            let tint = SIMD3<Float>(isRoll ? roll : body)
            let opacity = latex.previewOpacity(thickness: mesh.representativeWallThickness, isRoll: isRoll)
            let material = PhotoMaterial(baseColorFactor: SIMD4(tint, opacity), alphaMode: isRoll ? .opaque : .blend,
                                         doubleSided: true)
            let surface = PhotoMesh(positions: mesh.positions, indices: indices, normals: mesh.normals,
                                    reversesWinding: mesh.reversesWinding)
            return PhotoObject(mesh: surface, position: object.position, size: object.size, orientation: object.orientation,
                               color: object.color, objectID: object.objectID, material: material)
        }
        guard mesh.latexFaces != nil || object.roundNormalHRoles != nil || !object.opaqueFaceRanges.isEmpty else {
            return [part(mesh.indices, isRoll: false)]
        }
        var bodyIndices: [UInt32] = []
        var rollIndices: [UInt32] = []
        for face in 0..<(mesh.indices.count / 3) {
            let start = 3 * face
            let indices = mesh.indices[start..<(start + 3)]
            switch object.crystalRole(for: face) {
            case .body: bodyIndices.append(contentsOf: indices)
            case .roll: rollIndices.append(contentsOf: indices)
            case .innerControl: break
            }
        }
        return [bodyIndices.isEmpty ? nil : part(bodyIndices, isRoll: false),
                rollIndices.isEmpty ? nil : part(rollIndices, isRoll: true)].compactMap { $0 }
    }

    var customParameters: PhotoMaterialParameters {
        func toSRGB(_ linear: SIMD3<Double>) -> SIMD3<Double> {
            [PhotoLighting.srgb(linear.x), PhotoLighting.srgb(linear.y), PhotoLighting.srgb(linear.z)]
        }
        let absorbed = PhotoMembraneOptics.pathTransmission(distance: 0.001, absorption: absorptionPerMetre / 10)
        return .init(surfaceColor: toSRGB(body), opacity: isClearPink ? 0 : 0.035, absorptionColor: toSRGB(absorbed), absorptionDensity: 10,
                     filmThicknessMM: PhotoMembraneOptics.referenceWallThickness * 1000,
                     refractiveIndex: Self.ior, roughness: roughness)
    }
}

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
    let crystal: PhotoCrystalLatex?

    init(_ material: PhotoObjectMaterial, stretch: Double = 1) {
        switch material {
        case .preset(let preset):
            self.preset = preset
            crystal = preset.crystal?.resolved(stretch: stretch)
            if let crystal {
                ior = PhotoCrystalLatex.ior
                surfaceShare = 0
                surfaceAlbedo = crystal.body
                swatch = nil
                absorptionPerMetre = crystal.absorptionPerMetre
                filmThickness = nil
                let roughness = crystal.roughness
                roughnessAlpha = roughness * roughness
                lightLobe = 2 / (roughnessAlpha * roughnessAlpha) - 2
                return
            }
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
            crystal = nil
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
