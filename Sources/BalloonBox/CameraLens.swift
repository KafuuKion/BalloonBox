import Foundation

struct CameraLensSettings: Codable, Equatable, Sendable {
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
    var rotationRadians = 0.0
    var softness = 0.0
    var rim = 0.0
    var catsEye = 0.0
    var highlightBoost = 0.0

    func usesRelativePhotoFocus(hasAlignment: Bool) -> Bool {
        !hasAlignment || alignedFocusUsesSceneDistance != true
    }

    var isValid: Bool {
        (0.1...128).contains(fNumber) && (0.1...2_000).contains(focalLengthMM) &&
        (0.1...1_000).contains(sensorWidthMM) && (0.1...1_000).contains(sensorHeightMM) &&
        (0.001...100_000).contains(focusDistanceMeters) &&
        [nearClearMeters, farClearMeters].allSatisfy { (0...100_000).contains($0) } &&
        [relativeFocus, relativeNearClear, relativeFarClear, softness, rim, catsEye].allSatisfy { (0...1).contains($0) } &&
        (-1...1).contains(fieldCurvature) && (0...4).contains(highlightBoost) && rotationRadians.isFinite &&
        (bladeCount == 0 || (3...32).contains(bladeCount))
    }

    // Rotate the sensor with the frame. Crop the sensor to fill the raster.
    func focalPixels(width: Int, height: Int, resolvedFocalPixels: Double? = nil) -> Double {
        if let resolvedFocalPixels, resolvedFocalPixels.isFinite, resolvedFocalPixels > 0 { return resolvedFocalPixels }
        let longSide = max(0.1, max(sensorWidthMM, sensorHeightMM))
        let shortSide = max(0.1, min(sensorWidthMM, sensorHeightMM))
        let scale = max(Double(max(width, height)) / longSide, Double(min(width, height)) / shortSide)
        return max(0.1, focalLengthMM) * scale
    }

    // Quadratic image height, measured in square pixels and normalized at the corner.
    private func curvature(x: Double, y: Double, width: Int, height: Int) -> Double {
        guard fieldCurvature != 0 else { return 0 }
        let w = Double(width), h = Double(height)
        let dx = (2 * x - 1) * w, dy = (2 * y - 1) * h
        return max(-1, min(1, fieldCurvature)) * (dx * dx + dy * dy) / max(1, w * w + h * h)
    }

    // A positive CoC radius belongs to the foreground. Apply the sharp interval
    // before scaling by aperture so its two boundaries remain independently editable.
    func metricRadiusPixels(depthMeters: Double, x: Double, y: Double, width: Int, height: Int,
                            resolvedFocalPixels: Double? = nil) -> Double {
        guard isEnabled, depthMeters > 0, width > 0, height > 0 else { return 0 }
        let focalMeters = max(0.1, focalLengthMM) / 1000
        let minimumFocus = focalMeters * 1.01
        let focus = max(minimumFocus, focusDistanceMeters / (1 + 0.5 * curvature(x: x, y: y, width: width, height: height)))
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
                              resolvedFocalPixels: Double? = nil) -> Double {
        guard isEnabled, proximity.isFinite, width > 0, height > 0 else { return 0 }
        let focus = min(1, max(0, relativeFocus + 0.5 * curvature(x: x, y: y, width: width, height: height)))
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
