import Foundation

struct CameraLensSettings: Codable, Equatable, Sendable {
    static let highlightBoostRange = 0.0...4.0

    var isEnabled = false
    // An absent setting keeps the established relative focus of aligned photographs.
    var alignedFocusUsesSceneDistance: Bool? = nil
    var fNumber = 2.8
    var focalLengthMM = 50.0
    var sensorWidthMM = 36.0
    var sensorHeightMM = 24.0
    // Existing projects keep the projection's pixel scale where available.
    var usesLensDimensionsForBlur: Bool? = nil
    var focusDistanceMeters = 2.0
    var nearClearMeters = 0.0
    var farClearMeters = 0.0

    // Relative inverse depth is normalized per photograph: 0 far, 1 near.
    var relativeFocus = 0.5
    var relativeNearClear = 0.0
    var relativeFarClear = 0.0
    var fieldCurvature = 0.0

    var bladeCount = 0
    /// The blade polygon's angle, the same across the frame. A round pupil keeps it unused.
    var rotationRadians = 0.0
    /// Off-axis swirl for every pupil shape: turns the field stretch away from the radial direction.
    var swirlRadians = 0.0
    var softness = 0.0
    var rim = 0.0
    var catsEye = 0.0
    var highlightBoost = 0.0

    // Encoding is synthesized from these keys; decoding (below) also reads files from before `swirlRadians`.
    enum CodingKeys: String, CodingKey {
        case isEnabled, alignedFocusUsesSceneDistance, fNumber, focalLengthMM, sensorWidthMM, sensorHeightMM
        case usesLensDimensionsForBlur, focusDistanceMeters, nearClearMeters, farClearMeters
        case relativeFocus, relativeNearClear, relativeFarClear, fieldCurvature
        case bladeCount, rotationRadians, swirlRadians, softness, rim, catsEye, highlightBoost
    }

    func usesRelativePhotoFocus(hasAlignment: Bool) -> Bool {
        !hasAlignment || alignedFocusUsesSceneDistance != true
    }

    var isValid: Bool {
        (0.1...128).contains(fNumber) && (0.1...2_000).contains(focalLengthMM) &&
        (0.1...1_000).contains(sensorWidthMM) && (0.1...1_000).contains(sensorHeightMM) &&
        (0.001...100_000).contains(focusDistanceMeters) &&
        [nearClearMeters, farClearMeters].allSatisfy { (0...100_000).contains($0) } &&
        [relativeFocus, relativeNearClear, relativeFarClear, softness, rim, catsEye].allSatisfy { (0...1).contains($0) } &&
        (-1...1).contains(fieldCurvature) && Self.highlightBoostRange.contains(highlightBoost) && rotationRadians.isFinite &&
        swirlRadians.isFinite && (bladeCount == 0 || (3...32).contains(bladeCount))
    }

    // Rotate the sensor with the frame. Crop the sensor to fill the raster.
    func focalPixels(width: Int, height: Int, resolvedFocalPixels: Double? = nil) -> Double {
        if let resolvedFocalPixels, resolvedFocalPixels.isFinite, resolvedFocalPixels > 0 { return resolvedFocalPixels }
        let longSide = max(0.1, max(sensorWidthMM, sensorHeightMM))
        let shortSide = max(0.1, min(sensorWidthMM, sensorHeightMM))
        let scale = max(Double(max(width, height)) / longSide, Double(min(width, height)) / shortSide)
        return max(0.1, focalLengthMM) * scale
    }

    // Measure field height from the projected optical axis in square pixels.
    // The farthest corner normalizes the field even when a crop cuts off the axis.
    private func curvature(x: Double, y: Double, width: Int, height: Int, opticalCenter: SIMD2<Double>) -> Double {
        guard fieldCurvature != 0 else { return 0 }
        let w = Double(width), h = Double(height)
        let dx = (x - opticalCenter.x) * w, dy = (y - opticalCenter.y) * h
        let farX = max(abs(opticalCenter.x), abs(1 - opticalCenter.x)) * w
        let farY = max(abs(opticalCenter.y), abs(1 - opticalCenter.y)) * h
        return max(-1, min(1, fieldCurvature)) * (dx * dx + dy * dy) / max(1, farX * farX + farY * farY)
    }

    func focused(on depth: Double, relative: Bool, x: Double, y: Double, width: Int, height: Int,
                 opticalCenter: SIMD2<Double>) -> Self? {
        var lens = self
        let shift = 0.5 * curvature(x: x, y: y, width: width, height: height, opticalCenter: opticalCenter)
        if relative {
            let center = depth - shift
            lens.relativeFocus = min(1, max(0, center))
            guard (0...1).contains(center) ||
                lens.relativeRadiusPixels(proximity: depth, x: x, y: y, width: width, height: height, opticalCenter: opticalCenter) == 0 else { return nil }
        } else {
            guard depth >= focalLengthMM / 1000 * 1.01 else { return nil }
            lens.focusDistanceMeters = depth * (1 + shift)
        }
        return lens.isValid ? lens : nil
    }

    // A positive CoC radius belongs to the foreground. Apply the sharp interval
    // before scaling by aperture so its two boundaries remain independently editable.
    func metricRadiusPixels(depthMeters: Double, x: Double, y: Double, width: Int, height: Int,
                            resolvedFocalPixels: Double? = nil, opticalCenter: SIMD2<Double> = [0.5, 0.5]) -> Double {
        guard isEnabled, depthMeters > 0, width > 0, height > 0 else { return 0 }
        let focalMeters = max(0.1, focalLengthMM) / 1000
        let minimumFocus = focalMeters * 1.01
        let focus = max(minimumFocus, focusDistanceMeters / (1 + 0.5 * curvature(x: x, y: y, width: width, height: height, opticalCenter: opticalCenter)))
        let near = max(minimumFocus, focus - max(0, nearClearMeters))
        let far = focus + max(0, farClearMeters)
        let boundary = min(far, max(near, depthMeters))
        let inverseDepthError = 1 / depthMeters - 1 / boundary
        let apertureRadius = focalMeters / (2 * max(0.1, fNumber))
        // Entrance pupil in metres from the physical lens. The independent projected focal
        // length converts angular blur to pixels, including any known sensor crop.
        let fx = focalPixels(width: width, height: height, resolvedFocalPixels: resolvedFocalPixels)
        return apertureRadius * fx * focus / (focus - focalMeters) * inverseDepthError
    }

    func relativeRadiusPixels(proximity: Double, x: Double, y: Double, width: Int, height: Int,
                              resolvedFocalPixels: Double? = nil, opticalCenter: SIMD2<Double> = [0.5, 0.5]) -> Double {
        guard isEnabled, proximity.isFinite, width > 0, height > 0 else { return 0 }
        let focus = min(1, max(0, relativeFocus + 0.5 * curvature(x: x, y: y, width: width, height: height, opticalCenter: opticalCenter)))
        let near = min(1, focus + max(0, relativeNearClear))
        let far = max(0, focus - max(0, relativeFarClear))
        let p = min(1, max(0, proximity))
        let error = p - min(near, max(far, p))
        // Artistic image-space gain for the full relative range at f/1.
        // No conversion of relative photograph depths into scene meters.
        let fx = focalPixels(width: width, height: height, resolvedFocalPixels: resolvedFocalPixels)
        return error * 0.04 * fx / max(0.1, fNumber)
    }
}

extension CameraLensSettings {
    /// Projects, checkpoints and lens files written before the swirl had its own key used
    /// `rotationRadians` for both: the blade angle of a bladed pupil, the swirl of a round one.
    /// Such a round pupil's angle moves to the swirl, so changing the shape later keeps each meaning.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        alignedFocusUsesSceneDistance = try values.decodeIfPresent(Bool.self, forKey: .alignedFocusUsesSceneDistance)
        fNumber = try values.decode(Double.self, forKey: .fNumber)
        focalLengthMM = try values.decode(Double.self, forKey: .focalLengthMM)
        sensorWidthMM = try values.decode(Double.self, forKey: .sensorWidthMM)
        sensorHeightMM = try values.decode(Double.self, forKey: .sensorHeightMM)
        usesLensDimensionsForBlur = try values.decodeIfPresent(Bool.self, forKey: .usesLensDimensionsForBlur)
        focusDistanceMeters = try values.decode(Double.self, forKey: .focusDistanceMeters)
        nearClearMeters = try values.decode(Double.self, forKey: .nearClearMeters)
        farClearMeters = try values.decode(Double.self, forKey: .farClearMeters)
        relativeFocus = try values.decode(Double.self, forKey: .relativeFocus)
        relativeNearClear = try values.decode(Double.self, forKey: .relativeNearClear)
        relativeFarClear = try values.decode(Double.self, forKey: .relativeFarClear)
        fieldCurvature = try values.decode(Double.self, forKey: .fieldCurvature)
        bladeCount = try values.decode(Int.self, forKey: .bladeCount)
        rotationRadians = try values.decode(Double.self, forKey: .rotationRadians)
        softness = try values.decode(Double.self, forKey: .softness)
        rim = try values.decode(Double.self, forKey: .rim)
        catsEye = try values.decode(Double.self, forKey: .catsEye)
        highlightBoost = try values.decode(Double.self, forKey: .highlightBoost)
        if let swirl = try values.decodeIfPresent(Double.self, forKey: .swirlRadians) {
            swirlRadians = swirl
        } else if bladeCount < 3 {
            swirlRadians = rotationRadians
            rotationRadians = 0
        }
    }
}

/// The portable lens file contains optics only and can be applied as one edit.
struct PhotoLensPreset: Codable {
    private let version: Int
    let settings: CameraLensSettings

    init(settings: CameraLensSettings) {
        version = 1
        self.settings = settings
    }

    static func read(from url: URL) throws -> Self {
        guard url.isFileURL else { throw PhotoCheckError("请选择本机镜头设置文件。") }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let preset = try? JSONDecoder().decode(Self.self, from: data),
              preset.version == 1, preset.settings.isValid else {
            throw PhotoCheckError("无法读取此 BalloonBox 镜头设置文件。")
        }
        return preset
    }

    func write(to url: URL) throws {
        guard url.isFileURL, settings.isValid else { throw PhotoCheckError("无法保存此 BalloonBox 镜头设置。") }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    @MainActor
    func apply(to photography: PhotoBackground, in scene: SceneState, sourceID: UUID) throws {
        guard photography.photoSourceRevision == sourceID else { throw CancellationError() }
        scene.edit("载入镜头设置") { photography.setLensSettings(settings) }
    }
}
