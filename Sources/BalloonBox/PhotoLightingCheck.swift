import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoLightingCheck {
    private static let sourceRadius = 15

    private struct Fixture {
        let name: String
        let sourcePixel: SIMD2<Int>
        let color: SIMD4<UInt8>
    }

    private struct Frame {
        let image: RGBAImage
        let rays: PhotoTransmissionEvidence
    }

    private struct Reading: Encodable {
        let source: [Double]
        let keyColor: [Double]
        let fillColor: [Double]
        let fillFraction: Double
        let leftMeanRGB: [Double]
        let rightMeanRGB: [Double]
        let leftMinusRightLuma: Double
        let redToBlueRatio: Double
        let changedInteriorPixels: Int
    }

    private struct Report: Encodable {
        let dimensions: [Int]
        let geometryRays: Int
        let leftInteriorPixels: Int
        let rightInteriorPixels: Int
        let sourcePixels: [String: [Int]]
        let defaults: [String: [Double]]
        let frames: [String: Reading]
        let depth: Depth?
    }

    private struct Depth: Encodable {
        let dimensions: [Int]
        let photoForegroundPixels: Int
        let visibleObjectPixels: Int
    }

    static func run(output: URL, depthPhoto: URL?) async throws {
        try checkCompactHDRHighlight()
        let edge = 161
        let sphere = SceneObject(kind: .sphere, name: "Lighting fixture sphere", position: [0, 1, 0],
                                 size: SIMD3(repeating: 1.3))
        let camera = WorkspaceCamera(focus: sphere.position, yaw: 0, tilt: 0, distance: 3.4)
        let left = SIMD2<Int>(27, 39)
        let right = SIMD2(edge - 1 - left.x, left.y)
        let warm: SIMD4<UInt8> = [250, 180, 92, 255]
        let cool: SIMD4<UInt8> = [101, 188, 250, 255]
        let fixtures = [
            Fixture(name: "warm-left", sourcePixel: left, color: warm),
            Fixture(name: "warm-right", sourcePixel: right, color: warm),
            Fixture(name: "cool-left", sourcePixel: left, color: cool),
            Fixture(name: "cool-right", sourcePixel: right, color: cool),
        ]
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let photography = PhotoBackground()
        photography.setPhotorealistic(true)
        var control: Frame?
        var leftPixels: [Int] = []
        var rightPixels: [Int] = []
        var readings: [String: Reading] = [:]

        for fixture in fixtures {
            let input = output.appendingPathComponent("\(fixture.name)-input.png")
            let source = background(size: edge, fixture: fixture)
            try write(source, to: input)
            try await photography.load(from: input, camera: camera)
            let estimate = try OffscreenCheck.value(photography.photoLighting, "estimated photo lighting settings")
            let sourceCenter = SIMD2(Double(fixture.sourcePixel.x) + 0.5, Double(fixture.sourcePixel.y) + 0.5)
            try OffscreenCheck.require(simd_distance(estimate.source * Double(edge), sourceCenter) <= Double(sourceRadius),
                                       "\(fixture.name) source estimate falls inside the authored highlight")
            let otherSource = fixture.sourcePixel.x < edge / 2 ? right : left
            let backgroundChecks = [0, edge - 1, edge * edge - 1, fixture.sourcePixel.y * edge + fixture.sourcePixel.x,
                                    otherSource.y * edge + otherSource.x]
            try OffscreenCheck.require(photography.camera == camera, "lighting fixtures share the fixed camera")

            if control == nil {
                try OffscreenCheck.require(!photography.usesPhotoLighting, "photo lighting starts disabled")
                let neutral = try await render(photography, sphere: sphere)
                control = neutral
                (leftPixels, rightPixels) = interiorSamples(neutral.rays, sphere: sphere)
                try OffscreenCheck.require(!leftPixels.isEmpty && leftPixels.count == rightPixels.count,
                                           "mirror-image interior sample regions lie on the same sphere")
                try checkBackground(neutral, source: source, samples: backgroundChecks)
                try write(neutral.image, to: output.appendingPathComponent("lighting-disabled.png"))
            }
            let neutral = try OffscreenCheck.value(control, "disabled lighting control")

            photography.setPhotoLightingEnabled(true)
            let lit = try await render(photography, sphere: sphere)
            try checkGeometry(lit.rays, matches: neutral.rays)
            try checkBackground(lit, source: source, samples: backgroundChecks)
            readings[fixture.name] = reading(lit, comparedWith: neutral, lighting: estimate, left: leftPixels, right: rightPixels)
            try write(lit.image, to: output.appendingPathComponent("\(fixture.name)-rendered.png"))

            if fixture.name == "warm-left" {
                var edited = estimate
                edited.source.x = 1 - estimate.source.x
                photography.setPhotoLighting(edited)
                let applied = try OffscreenCheck.value(photography.photoLighting, "applied light source edit")
                try OffscreenCheck.require(applied == edited, "manual source edit preserves the estimated colors and fill")
                let modified = try await render(photography, sphere: sphere)
                try checkGeometry(modified.rays, matches: neutral.rays)
                try checkBackground(modified, source: source, samples: backgroundChecks)
                readings["edited-source"] = reading(modified, comparedWith: neutral, lighting: applied,
                                                    left: leftPixels, right: rightPixels)
                try write(modified.image, to: output.appendingPathComponent("edited-source-rendered.png"))

                photography.resetPhotoLighting()
                let restored = try await render(photography, sphere: sphere)
                try OffscreenCheck.require(photography.photoLighting == estimate && restored.image.bytes == lit.image.bytes,
                                           "reset restores the photo estimate and its rendered pixels")

                photography.setPhotoLightingEnabled(false)
                let disabled = try await render(photography, sphere: sphere)
                try OffscreenCheck.require(disabled.image.bytes == neutral.image.bytes,
                                           "disabling restores the original shading and photo pixels")
                try checkGeometry(disabled.rays, matches: neutral.rays)
            }
        }

        let neutral = try OffscreenCheck.value(control, "disabled lighting control")
        let depth: Depth?
        if let depthPhoto {
            depth = try await checkDepth(depthPhoto, photography: photography, sphere: sphere, camera: camera, output: output)
        } else {
            depth = nil
        }
        let report = Report(dimensions: [edge, edge], geometryRays: neutral.rays.rays.count,
                            leftInteriorPixels: leftPixels.count, rightInteriorPixels: rightPixels.count,
                            sourcePixels: Dictionary(uniqueKeysWithValues: fixtures.map { ($0.name, [$0.sourcePixel.x, $0.sourcePixel.y]) }),
                            defaults: ["leftMeanRGB": channels(mean(neutral.image, indices: leftPixels)),
                                       "rightMeanRGB": channels(mean(neutral.image, indices: rightPixels))],
                            frames: readings, depth: depth)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: output.appendingPathComponent("photo-lighting.json"), options: .atomic)

        for temperature in ["warm", "cool"] {
            let left = try OffscreenCheck.value(readings["\(temperature)-left"], "left source")
            let right = try OffscreenCheck.value(readings["\(temperature)-right"], "right source")
            try OffscreenCheck.require(left.source[0] < 0.5 && right.source[0] > 0.5,
                                       "\(temperature) photo estimates select opposite sides")
            try OffscreenCheck.require(left.leftMinusRightLuma > 0 && right.leftMinusRightLuma < 0,
                                       "\(temperature) photo lighting follows the estimated side")
        }
        for side in ["left", "right"] {
            let warm = try OffscreenCheck.value(readings["warm-\(side)"], "warm render")
            let cool = try OffscreenCheck.value(readings["cool-\(side)"], "cool render")
            try OffscreenCheck.require(warm.keyColor[0] > warm.keyColor[2] && cool.keyColor[2] > cool.keyColor[0] &&
                                       warm.redToBlueRatio > cool.redToBlueRatio,
                                       "\(side) photo lighting transfers the warm and cool color differences")
        }
        let edited = try OffscreenCheck.value(readings["edited-source"], "edited lighting source")
        try OffscreenCheck.require(edited.leftMinusRightLuma < 0 &&
                                   readings.values.allSatisfy { $0.changedInteriorPixels > 0 },
                                   "moving only the light source changes interior shading on the same photo and geometry")
        print("Fixed-camera photo lighting verified without a window: \(neutral.rays.rays.count) geometry rays, \(leftPixels.count + rightPixels.count) interior samples")
    }

    static func runHDR(photoURL: URL, filmURL: URL, output: URL) async throws {
        try checkCompactHDRHighlight()
        print("Compact HDR highlight and isolated-sample control passed.")
        let digest = try await SceneDocument.Resource.fingerprint(of: photoURL)
        let expected = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
        try OffscreenCheck.require(digest == expected, "authenticate the original D84 HDR HEIC")
        let film = try await ImportedModel.load(from: filmURL)
        let membrane = SceneObject(kind: .imported(film), name: film.name, position: .zero, size: film.size)
        let target = SceneObject(kind: .box, name: "Transmitted light target",
                                 position: [0.008, 0.004, -film.size.z / 2 - 0.006],
                                 size: [0.014, 0.022, 0.008])
        let camera = WorkspaceCamera(focus: .zero, yaw: 0, tilt: 0, distance: 0.155)
        let photo = PhotoBackground()
        try await photo.load(from: photoURL, camera: camera, applyCameraExif: false)
        let estimate = try OffscreenCheck.value(photo.photoLighting, "estimate light from the unmodified iPhone photo")
        try OffscreenCheck.require(photo.selectReference(at: [0.40, 0.72]) && photo.alignDepth(referenceMetres: 0.65),
                                   "register the real photograph behind the test subject")
        photo.setMembraneMaterial(.roundPink, for: membrane.id)
        photo.setPhotorealistic(true)
        func render() async throws -> PhotoBackground.Frame {
            try await photo.render(objects: [membrane, target], longestEdge: 160, mode: photo.renderMode,
                                   captureEvidence: true)
        }
        func sameProjection(_ lhs: PhotoBackground.Frame, _ rhs: PhotoBackground.Frame) -> Bool {
            guard let first = lhs.cameraGeometry, let second = rhs.cameraGeometry else { return false }
            return first.eye == second.eye && first.right == second.right && first.up == second.up &&
                first.forward == second.forward && first.dimensions == second.dimensions &&
                first.focal == second.focal && first.center == second.center
        }

        let neutral = try await render()
        photo.setPhotoLightingEnabled(true)
        let lit = try await render()
        let neutralRays = try OffscreenCheck.value(neutral.transmission, "control optical paths")
        let litRays = try OffscreenCheck.value(lit.transmission, "estimated-light optical paths")
        let controlPixels = try RGBAImage(neutral.sdrImage)
        let litPixels = try RGBAImage(lit.sdrImage)
        let controlMaster = try LinearPhotoImage(neutral.image)
        let master = try LinearPhotoImage(lit.image)
        let transmitted = litRays.rays.filter { !$0.value.interfaces.isEmpty && $0.value.terminalObject == target.id }
        let changed = transmitted.keys.filter { index in
            (0..<3).contains { abs(Int(controlPixels[index][$0]) - Int(litPixels[index][$0])) >= 8 }
        }.count
        // Ray evidence samples pixel centers. Exclude the outline band where a subpixel may hit film.
        let width = master.width
        let offsets = [-width - 1, -width, -width + 1, -1, 0, 1, width - 1, width, width + 1]
        let uncovered = (width..<(width * (master.height - 1))).filter { index in
            let column = index % width
            return column > 0 && column < width - 1 && offsets.allSatisfy { offset in
                litRays.rays[index + offset] == nil && neutralRays.rays[index + offset] == nil
            }
        }
        let fixedFrame = photo.camera == camera && sameProjection(neutral, lit)
        let sameDepth = neutral.depth?.metres == lit.depth?.metres
        let preservedPixels = uncovered.count { controlMaster[$0] == master[$0] }
        let samePaths = transmitted.allSatisfy { index, ray in
            let control = neutralRays.rays[index]
            return control?.interfaces == ray.interfaces && control?.terminalObject == ray.terminalObject &&
                control?.terminalThroughput == ray.terminalThroughput
        }
        print("D84 estimate position \(estimate.source), key RGB \(estimate.keyColor), exposure \(estimate.keyExposure); \(changed)/\(transmitted.count) transmitted pixels changed by at least 8 levels")
        print("D84 fixed projection \(fixedFrame), visible depth match \(sameDepth), transmission path match \(samePaths); uncovered linear pixels \(preservedPixels)/\(uncovered.count)")
        try OffscreenCheck.require(fixedFrame && sameDepth && samePaths && !uncovered.isEmpty &&
                                   preservedPixels == uncovered.count && changed > 0 && lit.incompleteModels.isEmpty,
                                   "estimated light changes the visible object through film while preserving optical paths, fixed frame and exposed plate pixels")

        photo.setHDREnabled(false)
        let sdr = try await render()
        let offMaster = try LinearPhotoImage(sdr.image)
        let luma = SIMD4<Float>(0.228975, 0.691739, 0.079287, 0)
        let peak = (0..<(master.width * master.height)).reduce(Float.zero) { max($0, simd_dot(master[$1], luma)) }
        let sdrView = try LinearPhotoImage(sdr.displayImage)
        photo.setHDREnabled(true)
        let restored = try LinearPhotoImage(sdr.presentationImage(hdrEnabled: photo.isHDREnabled))
        let finalDigest = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(peak > 1.05 && master == offMaster && sdrView != master && restored == master &&
                                   photo.photoLighting == estimate && sameProjection(sdr, lit) &&
                                   sdr.depth?.metres == lit.depth?.metres && finalDigest == digest,
                                   "SDR presentation and re-enabling HDR preserve the estimated light, HDR master, depth and original file")

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try PhotoExportSnapshot(frame: neutral).writePNG(to: output.appendingPathComponent("01-estimate-off.png"),
                                                         includeCaptureMetadata: false)
        try PhotoExportSnapshot(frame: lit).writePNG(to: output.appendingPathComponent("02-estimate-on.png"),
                                                     includeCaptureMetadata: false)
        let receipt: [String: Any] = [
            "sourceSHA256": digest, "size": [master.width, master.height], "hdrPeakY": peak,
            "estimate": ["position": [estimate.source.x, estimate.source.y], "keyRGB": channels(estimate.keyColor),
                         "fillRGB": channels(estimate.fillColor), "keyExposure": estimate.keyExposure,
                         "fillFraction": estimate.fillFraction],
            "throughFilmPixels": transmitted.count, "throughFilmChangedAtLeast8Levels": changed,
            "uncoveredPhotoPixelsUnchanged": uncovered.count,
            "hdrMasterAndDepthIdenticalWithHDRDisplayOff": true,
        ]
        let data = try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output.appendingPathComponent("hdr-lighting.json"), options: .atomic)
        print("D84 retained peak Y \(peak); \(uncovered.count) uncovered photo pixels unchanged; original SHA-256 \(digest)")
    }

    private static func checkCompactHDRHighlight() throws {
        let width = 80
        let height = 60
        var thumbnail = LinearPhotoImage(width: width, height: height)
        for index in 0..<(width * height) { thumbnail[index] = [0.375, 0.375, 0.375, 1] }

        let patch = (12..<16).flatMap { row in (9..<15).map { row * width + $0 } }
        // Set a colored patch above reference white, occupying only 0.5% of the image.
        for index in patch { thumbnail[index] = [4, 2, 0.5, 1] }
        let hdr = try OffscreenCheck.value(PhotoLighting.estimate(from: thumbnail.cgImage()),
                                           "detect a compact HDR highlight above a uniform background")
        let center = SIMD2(12.0 / Double(width), 14.0 / Double(height))
        try OffscreenCheck.require(simd_distance(hdr.source, center) < 0.025 &&
                                   hdr.keyExposure > 2 && hdr.keyColor.x > hdr.keyColor.z,
                                   "retain the HDR highlight position, relative intensity and warm tint")

        for index in patch { thumbnail[index] = [0.375, 0.375, 0.375, 1] }
        thumbnail[patch[0]] = [4, 2, 0.5, 1]
        let isolated = try thumbnail.cgImage()
        try OffscreenCheck.require(PhotoLighting.estimate(from: isolated) == nil,
                                   "ignore an isolated HDR sample on a uniform background")
    }

    private static func background(size: Int, fixture: Fixture) -> RGBAImage {
        var image = RGBAImage(width: size, height: size)
        for y in 0..<size {
            for x in 0..<size {
                let dx = x - fixture.sourcePixel.x
                let dy = y - fixture.sourcePixel.y
                image[y * size + x] = dx * dx + dy * dy <= sourceRadius * sourceRadius ? fixture.color : [39, 39, 39, 255]
            }
        }
        return image
    }

    private static func interiorSamples(_ evidence: PhotoTransmissionEvidence, sphere: SceneObject) -> ([Int], [Int]) {
        let center = Double(evidence.width - 1) / 2
        let rowCenter = Double(evidence.height - 1) / 2
        let horizontal = center * 0.25...center * 0.50
        let vertical = rowCenter * 0.22
        var left: [Int] = []
        var right: [Int] = []
        for (pixel, hit) in evidence.rays.sorted(by: { $0.key < $1.key }) where hit.terminalObject == sphere.id {
            let dx = Double(pixel % evidence.width) - center
            let dy = Double(pixel / evidence.width) - rowCenter
            guard horizontal.contains(abs(dx)), abs(dy) <= vertical else { continue }
            if dx < 0 { left.append(pixel) }
            else { right.append(pixel) }
        }
        return (left, right)
    }

    private static func reading(_ frame: Frame, comparedWith control: Frame, lighting: PhotoLighting,
                                left: [Int], right: [Int]) -> Reading {
        let leftRGB = mean(frame.image, indices: left)
        let rightRGB = mean(frame.image, indices: right)
        let rgb = leftRGB + rightRGB
        let changed = (left + right).count { frame.image[$0] != control.image[$0] }
        let luma = SIMD3(0.2126, 0.7152, 0.0722)
        return Reading(source: [lighting.source.x, lighting.source.y], keyColor: channels(lighting.keyColor),
                       fillColor: channels(lighting.fillColor), fillFraction: lighting.fillFraction,
                       leftMeanRGB: channels(leftRGB), rightMeanRGB: channels(rightRGB),
                       leftMinusRightLuma: simd_dot(leftRGB - rightRGB, luma),
                       redToBlueRatio: rgb.x / max(1, rgb.z), changedInteriorPixels: changed)
    }

    private static func render(_ photography: PhotoBackground, sphere: SceneObject) async throws -> Frame {
        let frame = try await photography.render(objects: [sphere], mode: photography.renderMode, captureEvidence: true)
        let image = try RGBAImage(frame.image)
        let rays = try OffscreenCheck.value(frame.transmission, "per-pixel lighting geometry evidence")
        try OffscreenCheck.require(image.width == rays.width && image.height == rays.height && frame.incompleteModels.isEmpty,
                                   "render and evidence use the same complete frame")
        return Frame(image: image, rays: rays)
    }

    private static func checkGeometry(_ current: PhotoTransmissionEvidence, matches control: PhotoTransmissionEvidence) throws {
        try OffscreenCheck.require(current.width == control.width && current.height == control.height &&
                                   current.rays.count == control.rays.count, "lighting preserves frame size and geometry coverage")
        for (pixel, baseline) in control.rays {
            let sample = current.rays[pixel]
            try OffscreenCheck.require(sample?.terminalObject == baseline.terminalObject &&
                                       sample?.terminalPoint == baseline.terminalPoint &&
                                       sample?.terminalProjection == baseline.terminalProjection &&
                                       sample?.interfaces.isEmpty == true,
                                       "lighting preserves sphere ownership, intersection point and projection")
        }
    }

    private static func checkBackground(_ frame: Frame, source: RGBAImage, samples: [Int]) throws {
        try OffscreenCheck.require(samples.allSatisfy { frame.rays.rays[$0] == nil && frame.image[$0] == source[$0] },
                                   "background pixels preserve exact photo RGB, including the visible source")
    }

    private static func checkDepth(_ url: URL, photography: PhotoBackground, sphere: SceneObject,
                                   camera: WorkspaceCamera, output: URL) async throws -> Depth {
        try await photography.load(from: url, camera: camera)
        photography.setPhotoLightingEnabled(false)
        let unaligned = try await render(photography, sphere: sphere)
        try OffscreenCheck.require(photography.selectReference(at: [0.5, 0.24]) &&
                                   photography.alignDepth(referenceMetres: 1.3), "align the known near HEIF plane")
        let control = try await render(photography, sphere: sphere)
        photography.setPhotoLightingEnabled(true)
        let lit = try await render(photography, sphere: sphere)
        try checkGeometry(lit.rays, matches: control.rays)
        let photo = try OffscreenCheck.value(photography.photo, "depth photo")
        let depth = try OffscreenCheck.value(photo.depth, "registered photo depth")
        let source = try RGBAImage(photo.color)
        var near = 0
        var visible = 0
        for pixel in 0..<(source.width * source.height) {
            if lit.rays.rays[pixel]?.terminalObject == sphere.id { visible += 1 }
            let x = pixel % source.width
            let y = pixel / source.width
            guard unaligned.rays.rays[pixel]?.terminalObject == sphere.id,
                  let value = depth.value(x: x, y: y, colorWidth: source.width, colorHeight: source.height), value < 1.1 else {
                continue
            }
            try OffscreenCheck.require(lit.rays.rays[pixel] == nil && lit.image[pixel] == source[pixel],
                                       "near registered photo depth still hides the virtual sphere")
            near += 1
        }
        try OffscreenCheck.require(near > 0 && visible > 0, "the registered photo and the virtual sphere both contribute")
        try write(lit.image, to: output.appendingPathComponent("photo-depth-lighting.png"))
        return Depth(dimensions: [source.width, source.height], photoForegroundPixels: near, visibleObjectPixels: visible)
    }

    private static func mean(_ image: RGBAImage, indices: [Int]) -> SIMD3<Double> {
        let sum = indices.reduce(SIMD3<Double>.zero) { sum, index in
            let pixel = image[index]
            return sum + SIMD3(Double(pixel.x), Double(pixel.y), Double(pixel.z))
        }
        return sum / Double(indices.count)
    }

    private static func channels(_ vector: SIMD3<Double>) -> [Double] { [vector.x, vector.y, vector.z] }

    private static func write(_ image: RGBAImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "open photo lighting PNG destination")
        }
        CGImageDestinationAddImage(destination, try image.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write photo lighting PNG")
    }
}
