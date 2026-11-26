import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import simd

@MainActor
enum PhotoDepthLassoCheck {
    private static let sourceSHA = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    private static let stroke: [SIMD2<Float>] = [[0.306, 0.72], [0.223, 0.72]]
    private static let tabletop: SIMD2<Float> = [0.243, 0.72]
    private static let wall: SIMD2<Float> = [0.4, 0.5]
    private static let edge = PhotoDepthBrushEdge(softness: 0.35, preservesGradient: true)

    // Trace the photographed outline clockwise with a small margin at the lower left.
    private static let cubeContour: [SIMD2<Float>] = [
        [0.257, 0.601], [0.357, 0.582], [0.444, 0.567], [0.551, 0.582],
        [0.675, 0.602], [0.668, 0.709], [0.659, 0.820], [0.576, 0.853],
        [0.491, 0.882], [0.392, 0.859], [0.291, 0.832], [0.231, 0.822],
        [0.248, 0.765], [0.253, 0.716], [0.253, 0.652],
    ]

    private struct Pixel: Codable {
        let cameraZ: Float
        let linearRGB: SIMD3<Float>

        func colorDelta(from other: Pixel) -> Float {
            simd_reduce_max(simd_abs(linearRGB - other.linearRGB))
        }
    }

    private struct Witness: Codable {
        let point: SIMD2<Float>
        let sourcePhotoDepthMetres: Float
        let damagedPhotoDepthMetres: Float
        let rectanglePhotoDepthMetres: Float
        let lassoPhotoDepthMetres: Float
        let original: Pixel
        let defect: Pixel
        let rectangle: Pixel
        let lasso: Pixel
    }

    private struct Receipt: Codable {
        let sourceSHA256: String
        let auxiliaryDimensions: SIMD2<Int>
        let fittedWidths: [Double]
        let gestureSamples: Int
        let lasso: [SIMD2<Float>]
        let rectangle: [SIMD2<Float>]
        let rectangleEdits: Int
        let lassoEdits: Int
        let witnesses: [String: Witness]
    }

    private struct Export {
        let color: LinearPhotoImage
        let depth: PhotoDepthExportCheck.DecodedMap

        func pixel(at point: SIMD2<Float>) throws -> Pixel {
            let normalized = SIMD2<Double>(point)
            let index = depth.index(normalized)
            let cameraZ = depth.values[index]
            try OffscreenCheck.require(cameraZ.isFinite && cameraZ > 0, "visible HEIC depth at \(point)")
            let rgba = color[index]
            return Pixel(cameraZ: cameraZ, linearRGB: [rgba.x, rgba.y, rgba.z])
        }
    }

    static func run(photoURL: URL, output: URL) async throws {
        let sha = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(sha == sourceSHA, "use the byte-identical D84 iPhone 15 photo")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let background = PhotoBackground()
        try await background.load(from: photoURL, camera: camera)
        let photo = try OffscreenCheck.value(background.photo, "load the D84 portrait")
        let original = try OffscreenCheck.value(photo.depth, "load the D84 auxiliary depth")
        let dimensions = SIMD2(original.width, original.height)
        try OffscreenCheck.require(photo.auxiliaryKind == .disparity && dimensions == SIMD2(576, 768),
                                   "the oriented auxiliary disparity has the expected dimensions")

        let portrait = CGSize(width: photo.color.width, height: photo.color.height)
        let small = try layout(imageSize: portrait, viewport: CGSize(width: 432, height: 576))
        let large = try layout(imageSize: portrait, viewport: CGSize(width: 1100, height: 852))
        try OffscreenCheck.require(small.imageFrame.minX == 0 && large.imageFrame.minX > 100 &&
                                   large.imageFrame.width > small.imageFrame.width,
                                   "the same fitted portrait uses a larger scale and a horizontal margin")
        let trace = continuousTrace(cubeContour, stepsPerEdge: 24)
        let lasso = try select(trace, layout: small, map: original)
        let largeLasso = try select(trace, layout: large, map: original)
        let rectangle = try enclosingRectangle(for: lasso)
        try OffscreenCheck.require(lasso.points.count >= 6 && lasso.points.count < trace.count && lasso == largeLasso,
                                   "one continuous outline selects the same contour at both fitted scales")

        let anchor: SIMD2<Float> = [0.40, 0.72]
        try OffscreenCheck.require(background.selectReference(at: anchor) && background.alignDepth(referenceMetres: 1),
                                   "register the photographed cube at one metre")
        let scale = try OffscreenCheck.value(background.depthScale, "D84 registered scale")
        let box = try PhotoDepthRefinementCheck.makeBox(original)
        background.setPhotorealistic(true)
        let clean = try await export(background, box: box, name: "original", to: output, dimensions: dimensions)

        // Add the known local departure from the measured blue face to a copy of the imported map.
        let damaged = PhotoDepthRefinementCheck.damagedMap(original, scale: scale)
        let edits = try OffscreenCheck.value(PhotoDepthEdits(source: original, edited: damaged), "local depth defect")
        let saved = try OffscreenCheck.value(background.makeDocumentPhotography(), "D84 photo reference")
        let fixture = SceneDocument.Photography(resource: saved.resource, camera: saved.camera,
                                                referencePoint: anchor, registeredScale: scale, showsPreview: true,
                                                isPhotorealistic: true, depthEdits: edits)
        let prepared = try await PhotoBackground.prepareDocumentPhotography(fixture)
        background.applyDocumentPhotography(prepared, workspaceCamera: camera)
        try verifyMap(background, equals: damaged, step: "load the copied and damaged auxiliary map")
        let defect = try await export(background, box: box, name: "defect", to: output, dimensions: dimensions)
        let target = try OffscreenCheck.value(background.sampleEditedDepth(at: [0.306, 0.748]),
                                              "sample the intact area of the blue face")

        try paint(background, target: target, selection: rectangle)
        let rectangularDepth = try currentMap(background)
        let rectangleFile = try await export(background, box: box, name: "rectangle", to: output, dimensions: dimensions)
        background.undoDepthStroke()
        try verifyMap(background, equals: damaged, step: "undo rectangle paint back to the same defect")

        try paint(background, target: target, selection: lasso)
        let correctedDepth = try currentMap(background)
        let lassoFile = try await export(background, box: box, name: "lasso", to: output, dimensions: dimensions)
        background.undoDepthStroke()
        try verifyMap(background, equals: damaged, step: "undo the lasso paint without losing the defect fixture")
        try paint(background, target: target, selection: largeLasso)
        try verifyMap(background, equals: correctedDepth, step: "both fitted canvas sizes paint the same auxiliary samples")

        let rectangleEdits = changedSamples(damaged, rectangularDepth)
        let lassoEdits = changedSamples(damaged, correctedDepth)
        try OffscreenCheck.require(lassoEdits > 500 && rectangleEdits > lassoEdits + 100,
                                   "the rectangle paints additional samples: rectangle \(rectangleEdits), lasso \(lassoEdits)")
        func witness(at point: SIMD2<Float>) throws -> Witness {
            let depths = try [original, damaged, rectangularDepth, correctedDepth].map {
                try OffscreenCheck.value($0.value(at: point), "photo depth at \(point)") * scale
            }
            return try Witness(point: point, sourcePhotoDepthMetres: depths[0], damagedPhotoDepthMetres: depths[1],
                               rectanglePhotoDepthMetres: depths[2], lassoPhotoDepthMetres: depths[3],
                               original: clean.pixel(at: point), defect: defect.pixel(at: point),
                               rectangle: rectangleFile.pixel(at: point), lasso: lassoFile.pixel(at: point))
        }
        let blueFace = try witness(at: [0.289, stroke[0].y])
        let blueFaceNearEdge = try witness(at: [0.280, stroke[0].y])
        let neighbor = try witness(at: tabletop)
        let wallControl = try witness(at: wall)
        for pixel in [blueFace, blueFaceNearEdge] {
            try OffscreenCheck.require(pixel.damagedPhotoDepthMetres - pixel.sourcePhotoDepthMetres > 0.24 &&
                                       abs(pixel.lasso.cameraZ - pixel.original.cameraZ) < 0.025 &&
                                       abs(pixel.rectangle.cameraZ - pixel.lasso.cameraZ) < 0.025 &&
                                       pixel.defect.cameraZ - pixel.lasso.cameraZ > 0.11 &&
                                       pixel.lasso.linearRGB.z - pixel.lasso.linearRGB.x > 0.04 &&
                                       pixel.lasso.colorDelta(from: pixel.original) < 0.05 &&
                                       pixel.lasso.colorDelta(from: pixel.defect) > 0.07,
                                       "both corrections reveal the real blue face in HEIC color and depth at \(pixel.point): \(pixel)")
        }
        try OffscreenCheck.require(neighbor.lassoPhotoDepthMetres == neighbor.sourcePhotoDepthMetres &&
                                   neighbor.rectanglePhotoDepthMetres < neighbor.lassoPhotoDepthMetres - 0.10 &&
                                   abs(neighbor.lasso.cameraZ - neighbor.original.cameraZ) < 0.025 &&
                                   neighbor.lasso.cameraZ - neighbor.rectangle.cameraZ > 0.10 &&
                                   neighbor.lasso.colorDelta(from: neighbor.original) < 0.05 &&
                                   neighbor.lasso.colorDelta(from: neighbor.rectangle) > 0.07,
                                   "the rectangular outline exposes a false tabletop occluder and the lasso preserves both channels: \(neighbor)")
        try OffscreenCheck.require(wallControl.lassoPhotoDepthMetres == wallControl.sourcePhotoDepthMetres &&
                                   abs(wallControl.original.cameraZ - wallControl.lasso.cameraZ) < 0.025 &&
                                   wallControl.original.colorDelta(from: wallControl.lasso) < 0.05,
                                   "the wall control retains its photo depth and exported visible surface")
        let finalSHA = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(finalSHA == sha, "all four exports preserve the D84 source")
        let receipt = Receipt(sourceSHA256: sha, auxiliaryDimensions: dimensions,
                              fittedWidths: [small, large].map { Double($0.imageFrame.width) },
                              gestureSamples: trace.count, lasso: lasso.points, rectangle: rectangle.points,
                              rectangleEdits: rectangleEdits, lassoEdits: lassoEdits,
                              witnesses: ["blueFace": blueFace, "blueFaceNearEdge": blueFaceNearEdge,
                                          "neighboringTabletop": neighbor, "wallControl": wallControl])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: output.appendingPathComponent("depth-lasso.json"), options: .atomic)
        print("D84 lasso: \(trace.count) drag samples at two fitted scales, \(lassoEdits) lasso samples and \(rectangleEdits) rectangle samples edited; verified HDR HEIC color and visible depth")
    }

    static func checkOriented(photoURL: URL) async throws {
        let background = PhotoBackground()
        try await background.load(from: photoURL, camera: camera)
        let photo = try OffscreenCheck.value(background.photo, "import the EXIF 7 mirrored disparity fixture")
        let original = try OffscreenCheck.value(photo.depth, "read the oriented auxiliary depth")
        let (width, height) = (photo.color.width, photo.color.height)
        try OffscreenCheck.require(photo.orientation == .rightMirrored && photo.auxiliaryKind == .disparity &&
                                   width == 128 && height == 192 && original.width == 64 && original.height == 96,
                                   "EXIF 7 import orients the portrait and the half-resolution auxiliary raster together")
        let image = try RGBAImage(photo.color)
        let markerColor = image[159 * width + 103]
        let mirroredColor = image[159 * width + 24]
        try OffscreenCheck.require(markerColor.x > 195 && markerColor.y > 165 && markerColor.z < 135 &&
                                   mirroredColor.y < 115, "verify the asymmetric yellow marker in oriented primary color")
        let marker: SIMD2<Float> = [103.5 / 128, 159.5 / 192]
        let mirrored: SIMD2<Float> = [24.5 / 128, 159.5 / 192]
        let near = try OffscreenCheck.value(original.value(at: marker), "near depth aligned to the yellow marker")
        let far = try OffscreenCheck.value(original.value(at: [0.2, 0.25]), "far depth in the upper blue half")
        try OffscreenCheck.require(abs(near - 1) < 0.05 && abs(far - 4) < 0.08 &&
                                   original.value(at: mirrored) == near, "portrait color and auxiliary orientation align")
        let fitted = try layout(imageSize: CGSize(width: width, height: height),
                                viewport: CGSize(width: 700, height: 480))
        let contour: [SIMD2<Float>] = [[0.761, 0.796], [0.840, 0.794], [0.858, 0.849], [0.773, 0.867]]
        let selection = try select(continuousTrace(contour, stepsPerEdge: 6), layout: fitted, map: original)
        let fittedMarker = try OffscreenCheck.value(fitted.normalized(viewportPoint: fitted.viewportPoint(for: marker)),
                                                    "map the marker on the fitted portrait")
        try OffscreenCheck.require(background.beginDepthStroke(.paint(value: far, radius: 0.72), at: fittedMarker,
                                                               selection: selection), "paint at the oriented marker")
        background.finishDepthStroke()
        let edited = try currentMap(background)
        try OffscreenCheck.require(edited.value(at: marker) == far && edited.value(at: mirrored) == near &&
                                   changedSamples(original, edited) > 4,
                                   "the lasso changes the marker depth while a reachable mirrored sample stays intact")
        print("EXIF 7: oriented marker (103,159) changes from \(near) to \(far); mirrored sample (24,159) stays \(near)")
    }

    private static func layout(imageSize: CGSize, viewport: CGSize) throws -> PhotoDepthCanvasLayout {
        try OffscreenCheck.value(PhotoDepthCanvasLayout(imageSize: imageSize, viewport: viewport), "fit the oriented portrait")
    }

    private static func continuousTrace(_ contour: [SIMD2<Float>], stepsPerEdge: Int) -> [SIMD2<Float>] {
        contour.indices.flatMap { index in
            let start = contour[index]
            let end = contour[(index + 1) % contour.count]
            return (0..<stepsPerEdge).map { sample in
                start + (end - start) * (Float(sample) / Float(stepsPerEdge))
            }
        } + [contour[0]]
    }

    private static func select(_ trace: [SIMD2<Float>], layout: PhotoDepthCanvasLayout, map: ScreenDepth) throws -> PhotoDepthSelection {
        var lasso = PhotoDepthLasso(rasterWidth: map.width, rasterHeight: map.height)
        for point in trace {
            let viewPoint = layout.viewportPoint(for: point)
            lasso.append(try OffscreenCheck.value(layout.normalized(viewportPoint: viewPoint), "map the fitted drag sample"))
        }
        return try OffscreenCheck.value(lasso.selection(), "close the continuous trace")
    }

    private static func enclosingRectangle(for selection: PhotoDepthSelection) throws -> PhotoDepthSelection {
        let lower = selection.points.reduce(selection.points[0], simd_min)
        let upper = selection.points.reduce(selection.points[0], simd_max)
        return try OffscreenCheck.value(PhotoDepthSelection(points: [lower, [upper.x, lower.y], upper, [lower.x, upper.y]]),
                                        "construct the lasso's bounding rectangle")
    }

    private static func paint(_ background: PhotoBackground, target: Float, selection: PhotoDepthSelection) throws {
        try OffscreenCheck.require(background.beginDepthStroke(.paint(value: target, radius: 0.028), at: stroke[0],
                                                               selection: selection, edge: edge),
                                   "begin the comparison stroke on the damaged face")
        background.moveDepthStroke(to: stroke[1])
        background.finishDepthStroke()
    }

    private static func changedSamples(_ first: ScreenDepth, _ second: ScreenDepth) -> Int {
        zip(first.values, second.values).reduce(0) { $0 + ($1.0.bitPattern == $1.1.bitPattern ? 0 : 1) }
    }

    private static func currentMap(_ background: PhotoBackground) throws -> ScreenDepth {
        try OffscreenCheck.value(background.compositingDepth?.map, "read the active auxiliary raster")
    }

    private static func verifyMap(_ background: PhotoBackground, equals expected: ScreenDepth, step: String) throws {
        let actual = try currentMap(background)
        try OffscreenCheck.require(actual.width == expected.width && actual.height == expected.height &&
                                   changedSamples(actual, expected) == 0, step)
    }

    private static func export(_ background: PhotoBackground, box: SceneObject, name: String, to output: URL,
                               dimensions: SIMD2<Int>) async throws -> Export {
        let frame = try await background.render(objects: [box], longestEdge: dimensions.y, mode: background.renderMode)
        let renderedDepth = try OffscreenCheck.value(frame.depth, "render the visible depth for \(name)")
        let url = output.appendingPathComponent(name + ".heic")
        try PhotoExportSnapshot(frame: frame).writeHDRHEIC(to: url)
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "reopen \(name) HEIC")
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let primary = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, options), "decode \(name) HDR color")
        let decoded = try OffscreenCheck.value(try PhotoDepthExportCheck.DecodedMap(source, index: index),
                                               "decode \(name) native HEIC auxiliary depth")
        try OffscreenCheck.require(frame.incompleteModels.isEmpty && renderedDepth.isRelative && decoded.accuracy == .relative &&
                                   SIMD2(primary.width, primary.height) == dimensions && SIMD2(decoded.width, decoded.height) == dimensions &&
                                   primary.bitsPerComponent == 10 && primary.colorSpace?.name == CGColorSpace.itur_2100_PQ,
                                   "verify matching 10-bit PQ color and registered auxiliary depth from \(name)")
        return try Export(color: LinearPhotoImage(primary), depth: decoded)
    }
}
