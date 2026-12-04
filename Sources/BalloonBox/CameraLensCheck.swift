#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import simd

@MainActor
enum CameraLensCheck {
    private static let width = 256
    private static let testLine = SIMD2(102, 149)
    private static let height = 168
    private static let camera = WorkspaceCamera(focus: [0, 1, 0], yaw: 0, tilt: 0, distance: 3)
    private static let nearClear = SIMD2(47, 60)
    private static let farClear = SIMD2(204, 118)
    private static let nearBlur = SIMD2(49, 124)
    private static let farBlur = SIMD2(152, 128)
    private static let middle = SIMD2(127, 78)
    private static let centralPoint = SIMD2(126, 32)
    private static let edgePoint = SIMD2(227, 32)
    private static let haloPoint = SIMD2(210, 77)
    private static let occluder = SIMD2(229, 77)

    private struct PointMeasurement: Encodable {
        var intensity = 0.0
        var spread = 0.0
        var horizontal = 0.0
        var cross = 0.0
    }

    private struct Effect: Encodable {
        let name: String
        let changedPixels: Int
        let centralPoint: PointMeasurement
        let edgePoint: PointMeasurement
    }

    private struct SceneReceipt: Encodable {
        let size: [Int]
        let fNumber: Double
        let narrowNearChangedPixels: Int
        let expandedNearChangedPixels: Int
        let narrowFarChangedPixels: Int
        let expandedFarChangedPixels: Int
        let nearOnlyClearChangedPixels: [Int]
        let farOnlyClearChangedPixels: [Int]
        let nearBlurredPixels: Int
        let farBlurredPixels: Int
        let farLightVisiblePixels: Int
        let farLightPixelsOnSharpForeground: Int
        let rawDepthSHA256: String
        let baselineCentralPoint: PointMeasurement
        let baselineEdgePoint: PointMeasurement
        let controls: [Effect]
        let lineCenterIntensity: Double
        let lineRidgeIntensity: Double
    }

    private struct StudioReceipt: Encodable {
        let focalLengthMM: [Double]
        let silhouetteWidths: [Int]
    }

    private struct PhotoReceipt: Encodable {
        let sourceSHA256: String
        let auxiliarySHA256: String
        let importedRGBASHA256: String
        let unalignedPreviewLensChangedPixels: Int
        let unalignedStillLensChangedPixels: Int
        let updatedSettingsChangedPixels: Int
        let fixedPhotoPreviewAfterReframingChangedPixels: Int
        let fixedPhotoStillAfterReframingChangedPixels: Int
        let frozenPNGMatches: Bool
        let originalExportGuardPassed: Bool
        let reopenedPreviewMatches: Bool
        let reopenedStillMatches: Bool
    }

    private struct FootprintReceipt: Encodable {
        /// Six-fold orientation of the centre hexagon after a 0.4 rad blade angle, in radians.
        let bladeAngleCentreTurn: Double
        let bladeAngleLargestEdgeDifference: Float
        let swirlLargestCentreDifference: Float
        let swirlCentreOffsetPixels: [Double]
        /// The edge footprint's normalized cross moment: plain hexagon, swirled in front of and behind the focus.
        let edgeCross: [Double]
        let legacyRoundSwirlRadians: Double
    }

    private struct Receipt: Encodable {
        let scene: SceneReceipt
        let footprints: FootprintReceipt
        let studioComposition: StudioReceipt
        let relativeHEIF: PhotoReceipt
    }

    static func run(depthURL: URL, outputDirectory: URL) async throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let scene = try checkScene(outputDirectory)
        let footprints = try checkFootprints(outputDirectory)
        if !gpuMismatch.isEmpty {
            let worst = gpuMismatch.map(\.maximum).max() ?? 0, over2 = gpuMismatch.map(\.over2).max() ?? 0
            print("GPU lens: \(gpuMismatch.count) defocus passes against the CPU, at most \(over2) of \(width * height) " +
                  "pixels over 2/255, largest difference \(worst)/255")
        }
        let studio = try await checkStudioComposition(outputDirectory)
        let photo = try await checkPhoto(depthURL, outputDirectory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let receipt = try encoder.encode(Receipt(scene: scene, footprints: footprints, studioComposition: studio, relativeHEIF: photo))
        try receipt.write(to: outputDirectory.appendingPathComponent("camera-lens.json"), options: .atomic)
        print("Camera lens: same f/\(scene.fNumber), expanded near \(scene.narrowNearChangedPixels)→\(scene.expandedNearChangedPixels), far \(scene.narrowFarChangedPixels)→\(scene.expandedFarChangedPixels) changed pixels")
        print("Camera lens: \(scene.farLightVisiblePixels) visible far-light pixels, \(scene.farLightPixelsOnSharpForeground) on the sharp foreground, \(scene.controls.count) individually tested controls, frozen export and exact reopened HEIF frames")
        print(String(format: "Camera lens: blade angle turns the centre hexagon %.3f rad, edges differ by at most %g; swirl leaves the centre " +
                     "(%g, offset %.3f, %.3f px) and turns the edge cross moment %.3f → %.3f in front, %.3f behind; " +
                     "a legacy round rotation decodes as swirl %.4f",
                     footprints.bladeAngleCentreTurn, footprints.bladeAngleLargestEdgeDifference,
                     footprints.swirlLargestCentreDifference, footprints.swirlCentreOffsetPixels[0], footprints.swirlCentreOffsetPixels[1],
                     footprints.edgeCross[0], footprints.edgeCross[1], footprints.edgeCross[2], footprints.legacyRoundSwirlRadians))
    }

    private static func optics() -> CameraLensSettings {
        var lens = CameraLensSettings()
        lens.isEnabled = true
        lens.focalLengthMM = 85
        lens.fNumber = 1.2
        lens.focusDistanceMeters = 1.1
        return lens
    }

    private static func checkScene(_ output: URL) throws -> SceneReceipt {
        let projected = try projectStage()
        let sharp = try RGBAImage(PhotoOutput.sdrPNGImage(projected.color.cgImage()))
        let source = linearPixels(sharp)
        let originalDepth = fingerprint(projected.cameraDepth)
        let narrowLens = optics()
        var expanded = narrowLens
        expanded.nearClearMeters = 0.38
        expanded.farClearMeters = 0.74
        var nearOnly = narrowLens
        nearOnly.nearClearMeters = expanded.nearClearMeters
        var farOnly = narrowLens
        farOnly.farClearMeters = expanded.farClearMeters
        let narrow = try defocus(source, depth: projected.cameraDepth, lens: narrowLens)
        let full = try defocus(source, depth: projected.cameraDepth, lens: expanded)
        try save(sharp, name: "studio-pinhole", to: output)
        try save(narrow, name: "studio-narrow", to: output)
        try save(full, name: "studio-expanded", to: output)

        let narrowNear = changed(sharp, narrow, at: nearClear, radius: 7)
        let expandedNear = changed(sharp, full, at: nearClear, radius: 7)
        let narrowFar = changed(sharp, narrow, at: farClear, radius: 7)
        let expandedFar = changed(sharp, full, at: farClear, radius: 7)
        let simulatedNearOnly = try defocus(source, depth: projected.cameraDepth, lens: nearOnly)
        let simulatedFarOnly = try defocus(source, depth: projected.cameraDepth, lens: farOnly)
        let nearOnlyClearCounts = [nearClear, farClear].map { changed(sharp, simulatedNearOnly, at: $0, radius: 7) }
        let farOnlyClearCounts = [nearClear, farClear].map { changed(sharp, simulatedFarOnly, at: $0, radius: 7) }
        try OffscreenCheck.require(nearOnlyClearCounts[0] == 0 && nearOnlyClearCounts[1] >= 30 &&
                                   farOnlyClearCounts[0] >= 30 && farOnlyClearCounts[1] == 0,
                                   "near and far sharp-range controls each act on their own depth side")
        let foreground = changed(sharp, full, at: nearBlur, radius: 13)
        let background = changed(sharp, full, at: farBlur, radius: 13)
        try OffscreenCheck.require(narrowNear >= 30 && expandedNear == 0 && narrowFar >= 30 && expandedFar == 0,
                                   "expanded focus interval at constant aperture (near \(narrowNear)→\(expandedNear), far \(narrowFar)→\(expandedFar))")
        try OffscreenCheck.require(foreground >= 30 && background >= 30 &&
                                   changed(sharp, full, at: middle, radius: 6) == 0,
                                   "both outer depth zones blur with the central marker sharp (foreground \(foreground), background \(background))")

        let withoutEmitter = try projectStage(includeHaloPoint: false)
        let withoutHalo = try defocus(linearPixels(RGBAImage(PhotoOutput.sdrPNGImage(withoutEmitter.color.cgImage()))), depth: withoutEmitter.cameraDepth, lens: expanded)
        let farLightVisible = changed(withoutHalo, full, at: haloPoint, radius: 9)
        let onSharpEdge = changed(withoutHalo, full, at: occluder &- SIMD2(8, 0), radius: 4)
        try OffscreenCheck.require(farLightVisible >= 12 && onSharpEdge == 0,
                                   "a visible far light spreads up to the sharp front plate without a halo on it (\(farLightVisible), \(onSharpEdge))")
        try save(withoutHalo, name: "studio-no-far-light", to: output)

        let controlBasis = narrow
        let matte = PhotoMaterial.linearPixel(sharp[(centralPoint.y - 21) * width + centralPoint.x]).x
        let baseCentral = point(in: controlBasis, at: centralPoint, matte: matte)
        let baseEdge = point(in: controlBasis, at: edgePoint, matte: matte)
        let variants: [(String, WritableKeyPath<CameraLensSettings, Double>, Double)] = [
            ("highlight-boost", \.highlightBoost, 1), ("softness", \.softness, 0.9), ("double-line-rim", \.rim, 1),
            ("cat-eye", \.catsEye, 1), ("swirl", \.swirlRadians, .pi / 3), ("field-curvature", \.fieldCurvature, 1),
        ]
        var lineCenterIntensity = 0.0
        var lineRidgeIntensity = 0.0
        var effects: [Effect] = []
        var resultFingerprints = Set<String>()
        func record(_ name: String, lens: CameraLensSettings) throws {
            let pixels = try defocus(source, depth: projected.cameraDepth, lens: lens)
            let central = point(in: pixels, at: centralPoint, matte: matte)
            let edge = point(in: pixels, at: edgePoint, matte: matte)
            let altered = changed(controlBasis, pixels)
            let unique = resultFingerprints.insert(fingerprint(pixels.bytes)).inserted
            try OffscreenCheck.require(altered > 25 && unique, "\(name) alone produces a distinct pixel result (\(altered))")
            switch name {
            case "highlight-boost":
                try OffscreenCheck.require(central.intensity > 1.01 * baseCentral.intensity &&
                                           edge.intensity > 1.01 * baseEdge.intensity,
                                           "out-of-focus highlights gain energy at center and edge")
            case "softness":
                try OffscreenCheck.require(central.spread < baseCentral.spread, "softness reduces the center point's outer pupil energy")
            case "double-line-rim":
                let line = (-14...14).map { offset in
                    let sample = (testLine.y + offset) * width + testLine.x
                    return Double(PhotoMaterial.linearPixel(pixels[sample]).x - matte)
                }
                let plain = (-14...14).map { offset in
                    let sample = (testLine.y + offset) * width + testLine.x
                    return Double(PhotoMaterial.linearPixel(controlBasis[sample]).x - matte)
                }
                lineCenterIntensity = line[14]
                let upper = line[3...12].max() ?? 0
                let lower = line[16...25].max() ?? 0
                lineRidgeIntensity = min(upper, lower)
                try OffscreenCheck.require(central.spread > baseCentral.spread && lineRidgeIntensity > lineCenterIntensity &&
                                           plain[14] > (plain[3...9].max() ?? 0),
                                           "rim brightens both ridges on a defocused line (ridge \(lineRidgeIntensity), center \(lineCenterIntensity))")
            case "cat-eye":
                let centerSqueeze = abs(central.horizontal - baseCentral.horizontal)
                let edgeSqueeze = abs(edge.horizontal - baseEdge.horizontal)
                try OffscreenCheck.require(edgeSqueeze > centerSqueeze + 0.03, "off-axis cat-eye compression is stronger than at center")
            case "swirl":
                try OffscreenCheck.require(abs(edge.cross - baseEdge.cross) > 0.01, "swirl changes the off-axis point footprint orientation")
            case "pentagonal-swirl":
                let plain = try OffscreenCheck.value(effects.first { $0.name == "pentagonal-pupil" }, "the plain pentagon's result")
                try OffscreenCheck.require(abs(edge.cross - plain.edgePoint.cross) > 0.01,
                                           "swirl also turns a bladed pupil's off-axis footprint")
            case "field-curvature":
                let centerDifference = abs(central.spread - baseCentral.spread)
                let edgeDifference = abs(edge.spread - baseEdge.spread)
                try OffscreenCheck.require(edgeDifference > centerDifference + 0.3, "field curvature changes off-axis blur radius more strongly")
            default: break
            }
            try save(pixels, name: "studio-\(name)", to: output)
            if let gpu = gpuDefocus {
                try save(gpu.image, name: "studio-\(name)-gpu", to: output)
                print("lens control \(name): GPU against CPU, \(gpu.over2) pixels over 2/255, largest \(gpu.maximum)/255")
            }
            effects.append(Effect(name: name, changedPixels: altered, centralPoint: central, edgePoint: edge))
        }
        for (name, key, value) in variants {
            var lens = narrowLens
            lens[keyPath: key] = value
            try record(name, lens: lens)
        }
        var polygon = narrowLens
        polygon.bladeCount = 5
        try record("pentagonal-pupil", lens: polygon)
        polygon.swirlRadians = .pi / 3
        try record("pentagonal-swirl", lens: polygon)

        let finalColor = try RGBAImage(PhotoOutput.sdrPNGImage(projected.color.cgImage()))
        try OffscreenCheck.require(fingerprint(projected.cameraDepth) == originalDepth && linearPixels(finalColor) == source,
                                   "optics preserve projected raw color and camera-depth inputs")
        return SceneReceipt(size: [width, height], fNumber: narrowLens.fNumber,
                            narrowNearChangedPixels: narrowNear, expandedNearChangedPixels: expandedNear,
                            narrowFarChangedPixels: narrowFar, expandedFarChangedPixels: expandedFar,
                            nearOnlyClearChangedPixels: nearOnlyClearCounts, farOnlyClearChangedPixels: farOnlyClearCounts,
                            nearBlurredPixels: foreground, farBlurredPixels: background,
                            farLightVisiblePixels: farLightVisible, farLightPixelsOnSharpForeground: onSharpEdge,
                            rawDepthSHA256: originalDepth, baselineCentralPoint: baseCentral, baselineEdgePoint: baseEdge, controls: effects,
                            lineCenterIntensity: lineCenterIntensity, lineRidgeIntensity: lineRidgeIntensity)
    }

    private struct Footprint {
        var intensity = 0.0
        var offset = SIMD2<Double>.zero
        var cross = 0.0
        var sixFold = 0.0
    }

    /// One emitter's footprint in a linear frame: centroid offset, normalized cross moment and six-fold orientation.
    private static func footprint(_ pixels: [SIMD4<Float>], at location: SIMD2<Int>) -> Footprint {
        var result = Footprint()
        var spread = 0.0, cosine = 0.0, sine = 0.0
        for y in -16...16 {
            for x in -16...16 {
                let strength = Double(pixels[(location.y + y) * width + location.x + x].x)
                guard strength > 0 else { continue }
                result.intensity += strength
                result.offset += SIMD2(Double(x), Double(y)) * strength
                spread += Double(x * x + y * y) * strength
                result.cross += Double(x * y) * strength
                guard x != 0 || y != 0 else { continue }
                let angle = 6 * atan2(Double(y), Double(x))
                cosine += strength * cos(angle)
                sine += strength * sin(angle)
            }
        }
        result.offset /= max(result.intensity, 1e-9)
        // As `point`: the cross moment over intensity times the mean squared radius.
        result.cross /= max(spread, 1e-9)
        result.sixFold = atan2(sine, cosine) / 6
        return result
    }

    /// The largest difference between two emitters' 33×33 footprints.
    private static func largestDifference(_ first: [SIMD4<Float>], at a: SIMD2<Int>, _ second: [SIMD4<Float>],
                                          at b: SIMD2<Int>) -> Float {
        var largest: Float = 0
        for y in -16...16 {
            for x in -16...16 {
                let p = first[(a.y + y) * width + a.x + x], q = second[(b.y + y) * width + b.x + x]
                largest = max(largest, abs(p - q).max())
            }
        }
        return largest
    }

    /// BX-20: the blade angle and the swirl are separate controls. Nine bright emitters in front of the focus, on a
    /// sharp black ground, each leave exactly their pupil's kernel; a second pass puts every pixel behind the focus.
    private static func checkFootprints(_ output: URL) throws -> FootprintReceipt {
        let centre = SIMD2(128, 84), edge = SIMD2(232, 84), corner = SIMD2(232, 146)
        let emitters = [22, 84, 146].flatMap { y in [24, 128, 232].map { SIMD2($0, y) } }
        func probe(_ name: String, lens: CameraLensSettings, behindFocus: Bool = false) throws -> [SIMD4<Float>] {
            var source = [SIMD4<Float>](repeating: [0, 0, 0, 1], count: width * height)
            // The ground at the focus distance, or everything at the emitters' depth behind it.
            var depth = [Float](repeating: behindFocus ? 3.5 : Float(optics().focusDistanceMeters), count: width * height)
            for point in emitters {
                source[point.y * width + point.x] = [300, 300, 300, 1]
                if !behindFocus { depth[point.y * width + point.x] = 0.68 }
            }
            let result = try defocusPair(source, depth: depth, lens: lens)
            try save(result.image, name: "footprint-\(name)", to: output)
            if let gpu = gpuDefocus {
                print("lens footprint \(name): GPU against CPU, \(gpu.over2) pixels over 2/255, largest \(gpu.maximum)/255")
            }
            return result.linear
        }
        var hexagon = optics()
        hexagon.bladeCount = 6
        let plain = try probe("hexagon", lens: hexagon)

        // The blade angle turns every polygon alike: the centre turns, the edge and corner stay copies of it.
        var turned = hexagon
        turned.rotationRadians = 0.4
        let bladeAngle = try probe("hexagon-blade-angle", lens: turned)
        var turn = footprint(bladeAngle, at: centre).sixFold - footprint(plain, at: centre).sixFold
        turn -= (turn / (.pi / 3)).rounded() * .pi / 3
        let edgeDifference = max(largestDifference(bladeAngle, at: edge, bladeAngle, at: centre),
                                 largestDifference(bladeAngle, at: corner, bladeAngle, at: centre))
        try OffscreenCheck.require(abs(turn - 0.4) < 0.1 && edgeDifference < 1e-4 && footprint(plain, at: edge).cross.magnitude < 0.01,
                                   "blade angle turns the centre polygon (\(turn) rad) and leaves off-axis footprints unstretched (\(edgeDifference))")

        // The swirl stretches off-axis footprints of a bladed pupil too; the centre polygon stays as it was.
        var swirled = hexagon
        swirled.swirlRadians = .pi / 3
        let swirl = try probe("hexagon-swirl", lens: swirled)
        let swirlBehind = try probe("hexagon-swirl-behind-focus", lens: swirled, behindFocus: true)
        let centreDifference = largestDifference(swirl, at: centre, plain, at: centre)
        let centreOffset = footprint(swirl, at: centre).offset
        let edgeCross = [footprint(plain, at: edge).cross, footprint(swirl, at: edge).cross, footprint(swirlBehind, at: edge).cross]
        try OffscreenCheck.require(centreDifference < 1e-4 && abs(centreOffset).max() < 0.05,
                                   "swirl keeps the centre footprint a centred, unstretched polygon (\(centreDifference), \(centreOffset))")
        try OffscreenCheck.require(abs(edgeCross[1]) > 0.05 && abs(edgeCross[2]) > 0.05 && edgeCross[1] * edgeCross[2] < 0,
                                   "swirl turns the bladed edge footprint, opposite in front of and behind the focus (\(edgeCross))")

        // Lens files and projects from before the split: a round pupil's rotation was its swirl.
        func legacy(_ lens: CameraLensSettings, _ name: String) throws -> CameraLensSettings {
            var settings = try OffscreenCheck.value(JSONSerialization.jsonObject(with: JSONEncoder().encode(lens)) as? [String: Any],
                                                    "encode the \(name) lens as JSON")
            try OffscreenCheck.require(settings.removeValue(forKey: "swirlRadians") != nil, "write the \(name) lens without a swirl")
            let url = output.appendingPathComponent("legacy-\(name)-lens.json")
            try JSONSerialization.data(withJSONObject: ["version": 1, "settings": settings], options: [.prettyPrinted, .sortedKeys])
                .write(to: url, options: .atomic)
            return try PhotoLensPreset.read(from: url).settings
        }
        var oldRound = optics()
        oldRound.rotationRadians = .pi / 3
        var round = optics()
        round.swirlRadians = .pi / 3
        let readRound = try legacy(oldRound, "round"), readHexagon = try legacy(turned, "hexagon")
        var reshaped = readRound
        reshaped.bladeCount = 6
        try OffscreenCheck.require(readRound == round && reshaped == swirled && readHexagon == turned,
                                   "a legacy round rotation becomes the swirl and stays one on a bladed pupil; a bladed rotation stays the blade angle")
        let roundSwirl = try probe("round-swirl", lens: round)
        try OffscreenCheck.require(abs(footprint(roundSwirl, at: edge).cross) > 0.05, "the round pupil keeps its off-axis swirl")
        var both = turned
        both.swirlRadians = -0.7
        let presetURL = output.appendingPathComponent("blade-angle-and-swirl-lens.json")
        try PhotoLensPreset(settings: both).write(to: presetURL)
        let reread = try PhotoLensPreset.read(from: presetURL).settings
        try OffscreenCheck.require(reread == both, "a lens file keeps both angles")
        return FootprintReceipt(bladeAngleCentreTurn: turn, bladeAngleLargestEdgeDifference: edgeDifference,
                                swirlLargestCentreDifference: centreDifference, swirlCentreOffsetPixels: [centreOffset.x, centreOffset.y],
                                edgeCross: edgeCross, legacyRoundSwirlRadians: readRound.swirlRadians)
    }

    private static func checkStudioComposition(_ output: URL) async throws -> StudioReceipt {
        let photography = PhotoBackground()
        photography.presentScene(camera: camera)
        let subject = SceneObject(kind: .box, name: "Studio lens target", position: [0, 1, 0.6], size: [0.6, 0.44, 0.2])
        var lens = optics()
        lens.nearClearMeters = 100
        lens.farClearMeters = 100
        let focalLengths = [50.0, 85.0]
        var widths: [Int] = []
        for focalLength in focalLengths {
            lens.focalLengthMM = focalLength
            photography.setLensSettings(lens)
            let background = try await photography.render(objects: [], longestEdge: width, workspaceCamera: camera)
            let composed = try await photography.render(objects: [subject], longestEdge: width, workspaceCamera: camera)
            let empty = try RGBAImage(background.image)
            let filled = try RGBAImage(composed.image)
            let rowStart = (filled.height / 2) * filled.width
            widths.append((rowStart..<(rowStart + filled.width)).count { empty[$0] != filled[$0] })
            try PhotoExportSnapshot(frame: composed).writePNG(to: output.appendingPathComponent("studio-focal-\(Int(focalLength))mm.png"))
        }
        try OffscreenCheck.require(widths[0] > 0 && Double(widths[1]) > 1.6 * Double(widths[0]) && photography.camera == camera,
                                   "longer focal length enlarges the studio silhouette at the same camera and f-number (\(widths))")
        return StudioReceipt(focalLengthMM: focalLengths, silhouetteWidths: widths)
    }

    private static func checkPhoto(_ depthURL: URL, _ output: URL) async throws -> PhotoReceipt {
        let sourceData = try Data(contentsOf: depthURL)
        let photo = PhotoBackground()
        let scene = SceneState()
        scene.isPaused = true
        scene.setViewCamera(camera)
        let balloon = try OffscreenCheck.value(scene.selectedObject, "HEIF check scene balloon")
        scene.setPosition([0, 1, 1], for: balloon.id)
        try await photo.load(from: depthURL, camera: camera)
        let imported = try OffscreenCheck.value(photo.photo, "import the existing oriented depth HEIF fixture")
        let auxiliary = try OffscreenCheck.value(imported.depth, "read the HEIF auxiliary depth")
        let auxiliaryHash = fingerprint(auxiliary.values)
        let rawPixelsHash = try fingerprint(RGBAImage(imported.color).bytes)
        let relativeReference: SIMD2<Float> = [0.5, 0.24]
        let sceneCamera = WorkspaceCamera(focus: [0.12, 1.05, 0.3], yaw: 0.47, tilt: 0.16, distance: 3.5)
        scene.setViewCamera(sceneCamera)
        try OffscreenCheck.require(photo.needsDepthScale && photo.depthScale == nil &&
                                   imported.orientation.rawValue == 6 && imported.color.width == 128 && imported.color.height == 192,
                                   "load the EXIF 6 relative-depth fixture without a metric calibration")
        let stillMode = PhotoBackground.RenderMode.photorealistic(membranes: [:])
        let legacyPreview = try await photo.render(objects: [], workspaceCamera: scene.editorCamera)
        let legacyStill = try await photo.render(objects: [], mode: stillMode, workspaceCamera: scene.editorCamera)

        var clearLens = optics()
        clearLens.nearClearMeters = 100
        clearLens.farClearMeters = 100
        clearLens.relativeNearClear = 1
        clearLens.relativeFarClear = 1
        photo.setLensSettings(clearLens)
        let originalPreview = try await photo.render(objects: scene.objects, workspaceCamera: scene.editorCamera)
        let originalStill = try await photo.render(objects: scene.objects, mode: stillMode, workspaceCamera: scene.editorCamera)
        clearLens.focalLengthMM = 157
        clearLens.sensorWidthMM = 52
        clearLens.sensorHeightMM = 34
        photo.setLensSettings(clearLens)
        let reframedPreview = try await photo.render(objects: scene.objects, workspaceCamera: scene.editorCamera)
        let reframedStill = try await photo.render(objects: scene.objects, mode: stillMode, workspaceCamera: scene.editorCamera)
        let fixedPreviewChanges = try changed(RGBAImage(originalPreview.image), RGBAImage(reframedPreview.image))
        let fixedStillChanges = try changed(RGBAImage(originalStill.image), RGBAImage(reframedStill.image))
        try OffscreenCheck.require(fixedPreviewChanges == 0 && fixedStillChanges == 0 && photo.camera == camera,
                                   "fixed HEIF projection ignores lens focal and sensor changes in both modes")

        var lens = optics()
        lens.relativeFocus = 0.52
        lens.relativeNearClear = 0.03
        lens.relativeFarClear = 0.08
        lens.bladeCount = 5
        lens.rotationRadians = 0.41
        lens.swirlRadians = -0.5
        lens.highlightBoost = 0.5
        lens.softness = 0.45
        lens.rim = 0.37
        lens.catsEye = 0.56
        lens.fieldCurvature = 0.26
        photo.setLensSettings(lens)
        let relativePreview = try await photo.render(objects: [], workspaceCamera: scene.editorCamera)
        let relativeStill = try await photo.render(objects: [], mode: stillMode, workspaceCamera: scene.editorCamera)
        let relativePreviewChanges = try changed(RGBAImage(legacyPreview.image), RGBAImage(relativePreview.image))
        let relativeStillChanges = try changed(RGBAImage(legacyStill.image), RGBAImage(relativeStill.image))
        try OffscreenCheck.require(relativePreviewChanges > 10 && relativeStillChanges > 10 && photo.depthScale == nil,
                                   "the unregistered relative photo blurs in both product render modes (\(relativePreviewChanges), \(relativeStillChanges))")
        try PhotoExportSnapshot(frame: relativePreview).writePNG(to: output.appendingPathComponent("relative-unaligned-preview.png"))
        try PhotoExportSnapshot(frame: relativeStill).writePNG(to: output.appendingPathComponent("relative-unaligned-still.png"))

        try OffscreenCheck.require(photo.selectReference(at: relativeReference) && photo.alignDepth(referenceMetres: 1.25),
                                   "register the existing relative source's near reference")
        let alignedScale = photo.depthScale
        photo.setPhotorealistic(true)
        let preview = try await photo.render(objects: scene.objects, workspaceCamera: scene.editorCamera)
        let still = try await photo.render(objects: scene.objects, mode: photo.renderMode, workspaceCamera: scene.editorCamera)
        let frozen = PhotoExportSnapshot(frame: still)
        let document = try scene.makeProjectDocument(photography: photo)
        let documentURL = output.appendingPathComponent("camera-lens.balloonbox.json")
        try document.write(to: documentURL)

        var adjusted = lens
        adjusted.fNumber = 8
        photo.setLensSettings(adjusted)
        let altered = try await photo.render(objects: scene.objects, mode: photo.renderMode, workspaceCamera: scene.editorCamera)
        let settingChanges = try changed(RGBAImage(still.image), RGBAImage(altered.image))
        try OffscreenCheck.require(settingChanges > 10, "editing the lens after capture changes the next frame")
        let frozenURL = output.appendingPathComponent("relative-frozen.png")
        try frozen.writePNG(to: frozenURL)
        let png = try OffscreenCheck.value(CGImageSourceCreateWithURL(frozenURL as CFURL, nil), "read the frozen PNG")
        let decoded = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(png, 0, nil), "decode the frozen PNG")
        let frozenMatches = try RGBAImage(PhotoOutput.sdrPNGImage(still.image)).bytes == RGBAImage(decoded).bytes
        try OffscreenCheck.require(frozenMatches, "the exported PNG retains the exact earlier lens frame")

        let read = try SceneDocument.read(from: documentURL)
        let reopenedScene = SceneState()
        let reopenedPhoto = PhotoBackground()
        let restored = try await PhotoBackground.prepareDocumentPhotography(read.photography)
        try await reopenedScene.open(read)
        reopenedPhoto.applyDocumentPhotography(restored, workspaceCamera: reopenedScene.editorCamera,
                                               configuration: read.checkpoint?.photoConfiguration)
        try OffscreenCheck.require(reopenedPhoto.lensSettings == lens && reopenedPhoto.camera == camera &&
                                   reopenedScene.editorCamera == sceneCamera && reopenedPhoto.reference?.point == relativeReference &&
                                   reopenedPhoto.depthScale == alignedScale && reopenedPhoto.isPhotorealistic,
                                   "reopen all lens controls, fixed photo camera, and saved relative-depth alignment")
        let reopenedPreview = try await reopenedPhoto.render(objects: reopenedScene.objects, workspaceCamera: reopenedScene.editorCamera)
        let reopenedStill = try await reopenedPhoto.render(objects: reopenedScene.objects, mode: reopenedPhoto.renderMode,
                                                           workspaceCamera: reopenedScene.editorCamera)
        let previewMatches = try RGBAImage(preview.image).bytes == RGBAImage(reopenedPreview.image).bytes
        let stillMatches = try RGBAImage(still.image).bytes == RGBAImage(reopenedStill.image).bytes
        try OffscreenCheck.require(previewMatches && stillMatches, "reopened project reproduces exact preview and still pixels")
        try PhotoExportSnapshot(frame: reopenedPreview).writePNG(to: output.appendingPathComponent("relative-reopened-preview.png"))
        try PhotoExportSnapshot(frame: reopenedStill).writePNG(to: output.appendingPathComponent("relative-reopened-still.png"))

        let guardedURL = output.appendingPathComponent("protected-input-copy-\(UUID().uuidString).heic")
        try sourceData.write(to: guardedURL, options: .atomic)
        let guardPhoto = PhotoBackground()
        try await guardPhoto.load(from: guardedURL, camera: camera)
        let guardedFrame = try await guardPhoto.render(objects: [])
        do {
            try PhotoExportSnapshot(frame: guardedFrame).writePNG(to: guardedURL)
            throw OffscreenCheck(step: "PNG export overwrote its imported HEIF source copy")
        } catch is PhotoCheckError {
            let intact = try Data(contentsOf: guardedURL) == sourceData
            try OffscreenCheck.require(intact, "the source protection leaves the HEIF copy byte-identical")
        }

        let reopened = try OffscreenCheck.value(reopenedPhoto.photo, "read the original fixture from its saved resource reference")
        let reopenedDepth = try OffscreenCheck.value(reopened.depth, "read the unchanged auxiliary depth on reopen")
        let unchangedFile = try sourceData == Data(contentsOf: depthURL)
        let unchangedColor = try rawPixelsHash == fingerprint(RGBAImage(reopened.color).bytes)
        try OffscreenCheck.require(unchangedFile && unchangedColor && auxiliaryHash == fingerprint(reopenedDepth.values) &&
                                   reopenedDepth.accuracy == auxiliary.accuracy && reopened.orientation == imported.orientation,
                                   "lens changes neither the HEIF source bytes, oriented RGB, nor original relative auxiliary values")
        return PhotoReceipt(sourceSHA256: fingerprint(sourceData), auxiliarySHA256: auxiliaryHash, importedRGBASHA256: rawPixelsHash,
                            unalignedPreviewLensChangedPixels: relativePreviewChanges, unalignedStillLensChangedPixels: relativeStillChanges,
                            updatedSettingsChangedPixels: settingChanges,
                            fixedPhotoPreviewAfterReframingChangedPixels: fixedPreviewChanges,
                            fixedPhotoStillAfterReframingChangedPixels: fixedStillChanges,
                            frozenPNGMatches: frozenMatches, originalExportGuardPassed: true, reopenedPreviewMatches: previewMatches, reopenedStillMatches: stillMatches)
    }

    private static func projectStage(includeHaloPoint: Bool = true) throws -> ProjectedSurface {
        let lens = optics()
        let focal = lens.focalPixels(width: width, height: height)
        let intrinsics = PhotoIntrinsics(focal: [Float(focal) / Float(width), Float(focal) / Float(height)], center: [0.5, 0.5])
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: intrinsics, width: width, height: height)

        // Closed native box meshes at specified camera-space distances. Their
        // dimensions compensate for perspective so the image targets align.
        func plate(_ point: SIMD2<Int>, pixels: SIMD2<Double>, depth: Double, rgb: SIMD3<UInt8>,
                   bright: Bool = false) -> PhotoObject {
            let thickness = 0.003
            let sample = SIMD2(Double(point.x) + 0.5, Double(point.y) + 0.5)
            let offset = (sample - geometry.center) / geometry.focal * depth
            let position = geometry.eye + geometry.right * offset.x - geometry.up * offset.y +
                geometry.forward * (depth + thickness / 2)
            let size = SIMD2<Float>(pixels / geometry.focal * depth)
            let white = bright ? PhotoMaterial(doubleSided: true, toon: .init(shadeColorFactor: .one)) : nil
            return PhotoObject(mesh: .unitBox, position: SIMD3<Float>(position), size: [size.x, size.y, Float(thickness)],
                               orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), color: SIMD4(rgb, 255), material: white)
        }
        let light: SIMD3<UInt8> = [255, 255, 255]
        var objects = [
            plate([128, 84], pixels: [270, 180], depth: 5.5, rgb: [20, 20, 20]),
            plate(nearClear, pixels: [24, 20], depth: 0.75, rgb: [230, 57, 32]),
            plate(farClear, pixels: [24, 20], depth: 1.65, rgb: [223, 151, 26]),
            plate(nearBlur, pixels: [22, 18], depth: 0.54, rgb: [245, 64, 28]),
            plate(farBlur, pixels: [22, 18], depth: 3.5, rgb: [129, 67, 210]),
            plate(middle, pixels: [22, 14], depth: 1.1, rgb: [38, 196, 106]),
            plate(centralPoint, pixels: [5, 5], depth: 3.5, rgb: light, bright: true),
            plate(edgePoint, pixels: [5, 5], depth: 3.5, rgb: light, bright: true),
            plate(testLine, pixels: [35, 1], depth: 3.5, rgb: light, bright: true),
            plate(occluder, pixels: [29, 23], depth: 1.1, rgb: [45, 174, 205]),
        ]
        if includeHaloPoint { objects.append(plate(haloPoint, pixels: [5, 5], depth: 3.5, rgb: light, bright: true)) }
        return try projectPhotoObjects(objects, camera: camera, intrinsics: intrinsics, width: width, height: height)
    }

    private static func linearPixels(_ image: RGBAImage) -> [SIMD4<Float>] {
        (0..<(image.width * image.height)).map { PhotoMaterial.linearPixel(image[$0]) }
    }

    /// BX-41: each defocus also runs on the GPU lens; its 8-bit result and the pixels that differ from the CPU's.
    private static var gpuDefocus: (image: RGBAImage, over2: Int, maximum: Int)?
    private static var gpuMismatch: [(over2: Int, maximum: Int)] = []

    private static func defocus(_ source: [SIMD4<Float>], depth: [Float], lens: CameraLensSettings) throws -> RGBAImage {
        try defocusPair(source, depth: depth, lens: lens).image
    }

    /// The CPU defocus as 8-bit evidence and in linear values.
    private static func defocusPair(_ source: [SIMD4<Float>], depth: [Float],
                                    lens: CameraLensSettings) throws -> (image: RGBAImage, linear: [SIMD4<Float>]) {
        let linear = try OffscreenCheck.value(CameraLensRender.apply(source, depth: depth, relative: false,
                                                                     width: width, height: height, lens: lens),
                                             "finish metric defocus pass")
        let cpu = encoded(linear)
        gpuDefocus = nil
        if let gpu = CameraLensGPU.route() {
            let blurred = try OffscreenCheck.value(CameraLensRender.apply(source, depth: depth, relative: false, width: width,
                                                                          height: height, lens: lens, gpu: gpu),
                                                   "finish the GPU metric defocus pass")
            let image = encoded(blurred)
            var over2 = 0, maximum = 0
            for index in 0..<(width * height) {
                let a = SIMD4<Int>(truncatingIfNeeded: cpu[index]), b = SIMD4<Int>(truncatingIfNeeded: image[index])
                let largest = max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z), abs(a.w - b.w))
                maximum = max(maximum, largest)
                if largest > 2 { over2 += 1 }
            }
            gpuDefocus = (image, over2, maximum)
            gpuMismatch.append((over2, maximum))
        }
        return (cpu, linear)
    }

    private static func encoded(_ linear: [SIMD4<Float>]) -> RGBAImage {
        var pixels = RGBAImage(width: width, height: height)
        for index in linear.indices {
            let pixel = linear[index]
            let alpha = min(1, max(0, pixel.w))
            guard alpha > 0 else { continue }
            func channel(_ value: Float) -> UInt8 {
                let encoded = (255 * PhotoLighting.srgb(Double(min(1, max(0, value / alpha))))).rounded()
                return UInt8((encoded * Double(alpha)).rounded())
            }
            pixels[index] = [channel(pixel.x), channel(pixel.y), channel(pixel.z), UInt8((255 * alpha).rounded())]
        }
        return pixels
    }

    private static func point(in image: RGBAImage, at location: SIMD2<Int>, matte: Float) -> PointMeasurement {
        var result = PointMeasurement()
        for y in -16...16 {
            for x in -16...16 {
                let index = (location.y + y) * image.width + location.x + x
                let color = PhotoMaterial.linearPixel(image[index])
                let neutral = min(color.x, color.y, color.z)
                let strength = max(0, Double(neutral - matte))
                result.intensity += strength
                result.spread += Double(x * x + y * y) * strength
                result.horizontal += Double(x * x - y * y) * strength
                result.cross += Double(x * y) * strength
            }
        }
        result.spread /= max(result.intensity, 0.001)
        result.horizontal /= max(result.intensity * result.spread, 0.001)
        result.cross /= max(result.intensity * result.spread, 0.001)
        return result
    }

    private static func changed(_ first: RGBAImage, _ second: RGBAImage, at center: SIMD2<Int>? = nil,
                                radius: Int = 0) -> Int {
        guard let center else { return (0..<(first.width * first.height)).count { first[$0] != second[$0] } }
        let x = (center.x - radius)...(center.x + radius)
        let y = (center.y - radius)...(center.y + radius)
        return y.reduce(0) { count, row in
            count + x.count { column in
                let index = row * first.width + column
                return first[index] != second[index]
            }
        }
    }

    private static func save(_ pixels: RGBAImage, name: String, to output: URL) throws {
        let url = output.appendingPathComponent("\(name).png")
        let destination = try OffscreenCheck.value(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil),
                                                   "open \(name) evidence image")
        CGImageDestinationAddImage(destination, try pixels.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write \(name) evidence image")
    }

    private static func fingerprint(_ bytes: [UInt8]) -> String { fingerprint(Data(bytes)) }
    private static func fingerprint(_ values: [Float]) -> String { values.withUnsafeBytes { fingerprint(Data($0)) } }
    private static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
