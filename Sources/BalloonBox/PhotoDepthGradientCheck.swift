import CoreGraphics
import Foundation
import ImageIO
import simd

@MainActor
enum PhotoDepthGradientCheck {
    private static let sourceSHA = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    private static let size = SIMD2(576, 768)
    private static let start = SIMD2(426, 568)
    private static let end = SIMD2(518, 737)
    private static let nearToFarBoxFront: Float = 1.075
    private static let selectionPoints: [SIMD2<Float>] = [[0.734, 0.778], [0.874, 0.778], [0.920, 0.926], [0.760, 0.926]]
    private static let slopePixels: [SIMD2<Int>] = [[450, 615], [464, 637], [478, 661], [495, 690]]

    private struct DepthProbe: Codable {
        let pixel: SIMD2<Int>
        let fraction: Double
        let sourceDepth: Float
        let flattenedDepth: Float
        let interpolatedDepth: Double
        let repairedDepth: Float
    }

    private struct VisibleSurface: Codable {
        let displayDepth: Float
        let displayRGB: SIMD3<Float>
        let heicDepth: Float
        let heicRGB: SIMD3<Float>
    }

    private struct OcclusionProbe: Codable {
        let pixel: SIMD2<Int>
        let original: VisibleSurface
        let defect: VisibleSurface
        let repaired: VisibleSurface
    }

    private struct Receipt: Codable {
        let sourceSHA256: String
        let dimensions: SIMD2<Int>
        let registeredScale: Float
        let samplePixels: [SIMD2<Int>]
        let sampleDepths: [Float]
        let selection: [SIMD2<Float>]
        let changedSamples: Int
        let preservedOutsideSamples: Int
        let undoRestoredDefect: Bool
        let depthProbes: [DepthProbe]
        let occlusion: [String: OcclusionProbe]
    }

    private struct RenderedFrame {
        let depth: PhotoFrameDepth
        let display: LinearPhotoImage
        let heicDepth: ScreenDepth
        let heicColor: LinearPhotoImage

        @MainActor
        func witness(_ pixel: SIMD2<Int>) throws -> VisibleSurface {
            let index = pixel.y * depth.width + pixel.x
            let exported = try OffscreenCheck.value(heicDepth.value(at: PhotoDepthGradientCheck.normalized(pixel)),
                                                    "decode exported depth at \(pixel)")
            let drawn = depth.metres[index]
            let displayRGB = display[index]
            let heicRGB = heicColor[index]
            try OffscreenCheck.require(abs(drawn - exported) < 0.015,
                                       "HEIC depth agrees with the visible surface at \(pixel): \(drawn) vs \(exported)")
            return VisibleSurface(displayDepth: drawn, displayRGB: [displayRGB.x, displayRGB.y, displayRGB.z],
                                  heicDepth: exported, heicRGB: [heicRGB.x, heicRGB.y, heicRGB.z])
        }
    }

    static func run(photoURL: URL, output: URL) async throws {
        let sha = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(sha == sourceSHA, "use the original D84 iPhone 15 HEIC")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let background = PhotoBackground()
        try await background.load(from: photoURL, camera: camera)
        let photo = try OffscreenCheck.value(background.photo, "load the D84 photo")
        let original = try OffscreenCheck.value(photo.depth, "read the D84 auxiliary map")
        try OffscreenCheck.require(SIMD2(original.width, original.height) == size && photo.auxiliaryKind == .disparity,
                                   "the oriented D84 map is a 576 × 768 disparity map")
        let anchor: SIMD2<Float> = [0.40, 0.72]
        try OffscreenCheck.require(background.selectReference(at: anchor) && background.alignDepth(referenceMetres: 1),
                                   "register the cube face to one scene metre")
        let scale = try OffscreenCheck.value(background.depthScale, "registered depth scale")
        let box = try makeBox(original)
        background.setPhotorealistic(true)
        let clean = try await render(background, box: box, name: "original", output: output)

        let selection = try OffscreenCheck.value(PhotoDepthSelection(points: selectionPoints), "select the tabletop patch")
        let originalStart = try OffscreenCheck.value(original.value(at: normalized(start)), "source depth above the patch")
        let originalEnd = try OffscreenCheck.value(original.value(at: normalized(end)), "source depth below the patch")
        try OffscreenCheck.require(!inside(normalized(start)) && !inside(normalized(end)) &&
                                   (originalStart - originalEnd) * scale > 0.30,
                                   "both samples are outside the defect on the sloped tabletop")
        var flattened = original
        for y in 0..<size.y {
            for x in 0..<size.x where inside(normalized([x, y])) {
                flattened.replaceSample(at: index([x, y]), with: originalStart)
            }
        }
        let edits = try OffscreenCheck.value(PhotoDepthEdits(source: original, edited: flattened), "flatten the bounded patch")
        let reference = try OffscreenCheck.value(background.makeDocumentPhotography(), "reference to the original photo")
        let fixture = SceneDocument.Photography(resource: reference.resource, camera: reference.camera, referencePoint: anchor,
                                                registeredScale: scale, showsPreview: true, isPhotorealistic: true, depthEdits: edits)
        let prepared = try await PhotoBackground.prepareDocumentPhotography(fixture)
        background.applyDocumentPhotography(prepared, workspaceCamera: camera)
        let before = try currentDepth(background)
        try OffscreenCheck.require(equalSamples(before, flattened) && !background.canUndoDepthStroke,
                                   "the saved fixture supplies the flat defect and starts with empty undo history")
        let defect = try await render(background, box: box, name: "flat-defect", output: output)

        let startDepth = try OffscreenCheck.value(background.sampleEditedDepth(at: normalized(start)), "sample the far tabletop")
        let endDepth = try OffscreenCheck.value(background.sampleEditedDepth(at: normalized(end)), "sample the near tabletop")
        try OffscreenCheck.require(startDepth == originalStart && endDepth == originalEnd,
                                   "both displayed picks read untouched tabletop depth")
        let gradient = try OffscreenCheck.value(PhotoDepthGradient(start: normalized(start), startDepth: startDepth,
                                                                  end: normalized(end), endDepth: endDepth),
                                                "create a gradient from the two tabletop picks")
        try OffscreenCheck.require(background.fillDepthGradient(gradient, selection: selection) && background.canUndoDepthStroke,
                                   "apply the gradient as one edit")
        let repaired = try currentDepth(background)
        let changed = try checkMap(before: before, repaired: repaired, startDepth: startDepth, endDepth: endDepth)
        let points = try (slopePixels + [[461, 673]]).map { pixel in
            let fraction = projectedFraction(pixel)
            let expected = interpolate(fraction, startDepth: startDepth, endDepth: endDepth)
            let source = original.values[index(pixel)]
            let actual = repaired.values[index(pixel)]
            try OffscreenCheck.require(abs(source - actual) * scale < 0.04, "repaired surface follows the nearby real tabletop at \(pixel)")
            return DepthProbe(pixel: pixel, fraction: fraction, sourceDepth: source, flattenedDepth: before.values[index(pixel)],
                              interpolatedDepth: expected, repairedDepth: actual)
        }
        for (far, near) in zip(points.prefix(slopePixels.count), points.dropFirst().prefix(slopePixels.count - 1)) {
            try OffscreenCheck.require(far.repairedDepth > near.repairedDepth && far.flattenedDepth == near.flattenedDepth,
                                       "the flat defect becomes a monotone slope along the gradient")
        }

        let corrected = try await render(background, box: box, name: "gradient", output: output)
        let occlusion = try checkOcclusion(original: clean, defect: defect, repaired: corrected, map: repaired, scale: scale)
        background.undoDepthStroke()
        let undone = try currentDepth(background)
        let undoRestored = equalSamples(undone, before) && !background.canUndoDepthStroke
        try OffscreenCheck.require(undoRestored, "one undo restores every sample of the saved flat defect")
        let referencePoint = normalized(slopePixels[slopePixels.count - 1])
        let editedReference = try OffscreenCheck.value(undone.value(at: referencePoint), "edited reference sample")
        let embeddedReference = try OffscreenCheck.value(original.value(at: referencePoint), "embedded reference sample")
        try OffscreenCheck.require(abs(editedReference - embeddedReference) > 0.03 &&
                                    background.selectReference(at: referencePoint) && background.alignDepth(referenceMetres: 2),
                                    "explicitly align on the corrected depth after changing the reference point")
        let editedScale = try OffscreenCheck.value(background.depthScale, "scale from the edited reference")
        let savedReference = try OffscreenCheck.value(background.makeDocumentPhotography(), "save the edited reference")
        try OffscreenCheck.require(abs(editedReference * editedScale - 2) < 0.00001 &&
                                    savedReference.referenceDepth == editedReference,
                                    "scale to the entered distance and preserve the captured depth in the project")
        let finalSHA = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(finalSHA == sha, "the source HEIC retains its original fingerprint")

        let receipt = Receipt(sourceSHA256: sha, dimensions: size, registeredScale: scale, samplePixels: [start, end],
                              sampleDepths: [startDepth, endDepth], selection: selectionPoints, changedSamples: changed,
                              preservedOutsideSamples: size.x * size.y - changed, undoRestoredDefect: undoRestored,
                              depthProbes: points, occlusion: occlusion)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: output.appendingPathComponent("depth-gradient.json"), options: .atomic)
        print("D84: \(changed) tabletop depths follow the two-point gradient; one undo restores the defect; display and HDR HEIC agree on both visible surfaces")
    }

    static func runRealignedProject(project: URL, output: URL) async throws {
        let source = try SceneDocument.read(from: project)
        let savedPhoto = try OffscreenCheck.value(source.photography, "read the edited D84 project photo")
        try OffscreenCheck.require(source.version == 5 && savedPhoto.resource.sha256 == sourceSHA && savedPhoto.depthEdits != nil,
                                   "load the earlier signed D84 brush and gradient project")
        let scene = SceneState()
        try await scene.open(source)
        let background = PhotoBackground()
        background.applyDocumentPhotography(try await PhotoBackground.prepareDocumentPhotography(savedPhoto),
            workspaceCamera: scene.editorCamera, configuration: source.checkpoint?.photoConfiguration)
        let pixel = slopePixels[slopePixels.count - 1], point = normalized(pixel)
        let raw = try OffscreenCheck.value(background.photo?.depth?.value(at: point), "embedded tabletop sample")
        let edited = try OffscreenCheck.value(background.sampleEditedDepth(at: point), "repaired tabletop sample")
        try OffscreenCheck.require(raw != edited && background.selectReference(at: point) && background.alignDepth(referenceMetres: 2),
                                   "select an already repaired tabletop point and align it to two scene metres")
        let scale = try OffscreenCheck.value(background.depthScale, "scale using the repaired point")

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let url = output.appendingPathComponent("corrected-reference.balloonbox.json")
        try scene.makeProjectDocument(photography: background).write(to: url)
        let read = try SceneDocument.read(from: url)
        try OffscreenCheck.require(read.version == 6 && read.photography?.referenceDepth == edited &&
                                   read.photography?.depthEdits == savedPhoto.depthEdits && read.objects == source.objects,
                                   "the new project retains both previous edits, the new reference and the scene objects")
        let reopened = SceneState()
        try await reopened.open(read)
        let restored = PhotoBackground()
        restored.applyDocumentPhotography(try await PhotoBackground.prepareDocumentPhotography(read.photography),
            workspaceCamera: reopened.editorCamera, configuration: read.checkpoint?.photoConfiguration)
        try OffscreenCheck.require(restored.depthScale == scale && restored.sampleEditedDepth(at: point) == edited,
                                   "reopen with the same repaired sample and registered scale")
        // Isolate the photographed surface so a virtual object cannot hide the reference point.
        let frame = try await render(restored, box: nil, name: "corrected-reference", output: output)
        let witness = try frame.witness(pixel)
        try OffscreenCheck.require(abs(witness.displayDepth - 2) < 0.015 && abs(witness.heicDepth - 2) < 0.015,
                                   "the repaired reference is two scene metres in the reopened HDR frame and the exported HEIC")
        let result: [String: Any] = ["projectVersion": read.version, "sourcePhotoSHA256": sourceSHA,
            "referencePixel": [pixel.x, pixel.y], "embeddedSample": raw, "correctedSample": edited,
            "requestedSceneMetres": 2, "registeredScale": scale, "embeddedAtCurrentScale": raw * scale,
            "frameSceneMetres": witness.displayDepth, "heicSceneMetres": witness.heicDepth]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output.appendingPathComponent("corrected-reference.json"), options: .atomic)
        print("Corrected D84 reference in reopened v\(read.version): frame \(witness.displayDepth), HDR HEIC \(witness.heicDepth) scene metres")
    }

    private static func currentDepth(_ background: PhotoBackground) throws -> ScreenDepth {
        try OffscreenCheck.value(background.compositingDepth?.map, "read the active photographic surface")
    }

    private static func equalSamples(_ first: ScreenDepth, _ second: ScreenDepth) -> Bool {
        first.width == second.width && first.height == second.height &&
            zip(first.values, second.values).allSatisfy { $0.bitPattern == $1.bitPattern }
    }

    private static func index(_ pixel: SIMD2<Int>) -> Int {
        pixel.y * size.x + pixel.x
    }

    private static func normalized(_ pixel: SIMD2<Int>) -> SIMD2<Float> {
        (SIMD2<Float>(pixel) + 0.5) / SIMD2<Float>(size)
    }

    // For this convex fixture, a point is inside when it lies to the same side of every edge.
    private static func inside(_ point: SIMD2<Float>) -> Bool {
        for i in selectionPoints.indices {
            let a = selectionPoints[i]
            let b = selectionPoints[(i + 1) % selectionPoints.count]
            let edge = b - a
            let delta = point - a
            if edge.x * delta.y - edge.y * delta.x < 0 { return false }
        }
        return true
    }

    private static func projectedFraction(_ pixel: SIMD2<Int>) -> Double {
        // Both picks are already auxiliary pixel centres. Their half-pixel offsets cancel in these differences.
        let origin = SIMD2<Double>(start)
        let axis = SIMD2<Double>(end) - origin
        let offset = SIMD2<Double>(pixel) - origin
        return min(1, max(0, simd_dot(offset, axis) / simd_dot(axis, axis)))
    }

    private static func interpolate(_ fraction: Double, startDepth: Float, endDepth: Float) -> Double {
        1 / ((1 - fraction) / Double(startDepth) + fraction / Double(endDepth))
    }

    private static func checkMap(before: ScreenDepth, repaired: ScreenDepth, startDepth: Float, endDepth: Float) throws -> Int {
        var changed = 0
        for y in 0..<size.y {
            for x in 0..<size.x {
                let pixel = SIMD2(x, y)
                let position = index(pixel)
                let previous = before.values[position]
                let actual = repaired.values[position]
                if inside(normalized(pixel)) {
                    let expected = interpolate(projectedFraction(pixel), startDepth: startDepth, endDepth: endDepth)
                    try OffscreenCheck.require(abs(Double(actual) - expected) < 0.000002 && previous.bitPattern != actual.bitPattern,
                                               "selected depth at \(pixel) follows reciprocal interpolation: \(actual) vs \(expected)")
                    changed += 1
                } else {
                    try OffscreenCheck.require(previous.bitPattern == actual.bitPattern,
                                               "outside depth remains bit-identical at \(pixel)")
                }
            }
        }
        try OffscreenCheck.require(changed > 8_000, "the full selected tabletop patch was repaired")
        return changed
    }

    static func makeBox(_ depth: ScreenDepth) throws -> SceneObject {
        let projection = try PhotoCameraGeometry(camera: camera, intrinsics: depth.intrinsics, width: size.x, height: size.y)
        let front = Double(nearToFarBoxFront)
        let thickness: Double = 0.06
        let direction = projection.direction(for: SIMD2(0.824, 0.85) * projection.dimensions)
        let position = projection.eye + direction * (front / simd_dot(direction, projection.forward)) + projection.forward * (thickness / 2)
        let extent = SIMD2(0.15, 0.23) * projection.dimensions / projection.focal * front
        return SceneObject(kind: .box, name: "Virtual box crossing the tabletop depth", position: SIMD3<Float>(position),
                           size: [Float(extent.x), Float(extent.y), Float(thickness)])
    }

    private static func render(_ photo: PhotoBackground, box: SceneObject?, name: String, output: URL) async throws -> RenderedFrame {
        let frame = try await photo.render(objects: box.map { [$0] } ?? [], longestEdge: size.y, mode: photo.renderMode)
        let depth = try OffscreenCheck.value(frame.depth, "render visible camera depths for \(name)")
        try OffscreenCheck.require(depth.isRelative && frame.incompleteModels.isEmpty &&
                                   SIMD2(depth.width, depth.height) == size, "render registered depth and the complete virtual box")
        let url = output.appendingPathComponent(name + ".heic")
        try PhotoExportSnapshot(frame: frame).writeHDRHEIC(to: url)
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "open \(name) HEIC")
        let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let primary = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options),
                                               "decode \(name) HDR primary from disk")
        let readback = try FixedCameraPhoto.load(from: url)
        let map = try OffscreenCheck.value(readback.depth, "decode \(name) auxiliary depth from disk")
        try OffscreenCheck.require(primary.bitsPerComponent == 10 && primary.colorSpace?.name == CGColorSpace.itur_2100_PQ &&
                                   SIMD2(primary.width, primary.height) == size && SIMD2(map.width, map.height) == size &&
                                   map.accuracy == .relative && readback.auxiliaryKind == .disparity,
                                   "exported HEIC contains aligned 10-bit PQ color and relative disparity")
        return try RenderedFrame(depth: depth, display: LinearPhotoImage(frame.displayImage),
                                 heicDepth: map, heicColor: LinearPhotoImage(primary))
    }

    private static func checkOcclusion(original: RenderedFrame, defect: RenderedFrame, repaired: RenderedFrame,
                                       map: ScreenDepth, scale: Float) throws -> [String: OcclusionProbe] {
        func witness(_ pixel: SIMD2<Int>) throws -> OcclusionProbe {
            try OcclusionProbe(pixel: pixel, original: original.witness(pixel), defect: defect.witness(pixel), repaired: repaired.witness(pixel))
        }
        func colorDelta(_ first: SIMD3<Float>, _ second: SIMD3<Float>) -> Float {
            simd_reduce_max(simd_abs(first - second))
        }
        let far = try witness(slopePixels[0])
        let near = try witness(slopePixels[slopePixels.count - 1])
        let outside = try witness([397, 671])
        let nearTable = map.values[index(near.pixel)] * scale
        let farTable = map.values[index(far.pixel)] * scale
        try OffscreenCheck.require(nearTable + 0.06 < nearToFarBoxFront && farTable - 0.04 > nearToFarBoxFront &&
                                   abs(near.defect.displayDepth - nearToFarBoxFront) < 0.002 &&
                                   abs(near.repaired.displayDepth - nearTable) < 0.002 &&
                                   abs(near.repaired.heicDepth - nearTable) < 0.015 &&
                                   colorDelta(near.repaired.displayRGB, near.original.displayRGB) < 0.005 &&
                                   colorDelta(near.repaired.heicRGB, near.original.heicRGB) < 0.05 &&
                                   colorDelta(near.repaired.displayRGB, near.defect.displayRGB) > 0.07 &&
                                   colorDelta(near.repaired.heicRGB, near.defect.heicRGB) > 0.07,
                                   "the restored near tabletop hides the virtual box in both display and HEIC: \(near)")
        try OffscreenCheck.require(abs(far.repaired.displayDepth - nearToFarBoxFront) < 0.002 &&
                                   abs(far.repaired.heicDepth - nearToFarBoxFront) < 0.015 &&
                                   colorDelta(far.repaired.displayRGB, far.defect.displayRGB) < 0.005 &&
                                   colorDelta(far.repaired.heicRGB, far.defect.heicRGB) < 0.05,
                                   "the same virtual box remains visible over the farther tabletop in display and HEIC: \(far)")
        try OffscreenCheck.require(outside.repaired.displayDepth == outside.original.displayDepth &&
                                   abs(outside.repaired.heicDepth - outside.original.heicDepth) < 0.015 &&
                                   colorDelta(outside.repaired.displayRGB, outside.original.displayRGB) < 0.005 &&
                                   colorDelta(outside.repaired.heicRGB, outside.original.heicRGB) < 0.05,
                                   "an unselected tabletop point keeps its displayed and exported color and depth: \(outside)")
        return ["nearTableOccludesBox": near, "boxOccludesFarTable": far, "unselectedTable": outside]
    }
}
