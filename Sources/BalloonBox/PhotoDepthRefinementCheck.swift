import CoreGraphics
import Foundation
import ImageIO
import simd

@MainActor
enum PhotoDepthRefinementCheck {
    private static let sourceSHA = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    private static let size = SIMD2(576, 768)
    private static let start: SIMD2<Float> = [0.306, 0.72]
    private static let end: SIMD2<Float> = [0.223, 0.72]
    private static let sample: SIMD2<Float> = [0.306, 0.748]
    private static let lower: SIMD2<Float> = [0.251, 0.685]
    private static let upper: SIMD2<Float> = [0.353, 0.755]
    private static let radius: Float = 0.028
    private static let edge = PhotoDepthBrushEdge(softness: 0.35, preservesGradient: true)

    private struct Pixel: Codable {
        let cameraZ: Float
        let linearRGB: SIMD3<Float>
    }

    private struct Witness: Codable {
        let point: SIMD2<Float>
        let original: Pixel
        let defect: Pixel
        let unrestricted: Pixel
        let selection: Pixel
    }

    private struct Export {
        let frame: PhotoFrameDepth
        let color: LinearPhotoImage
        let depth: ScreenDepth

        func at(_ point: SIMD2<Float>) throws -> Pixel {
            let index = Int(point.y * Float(color.height)) * color.width + Int(point.x * Float(color.width))
            let z = try OffscreenCheck.value(depth.value(at: point), "HEIC depth at \(point)")
            let rgb = color[index]
            try OffscreenCheck.require(abs(frame.metres[index] - z) < 0.025,
                                       "HEIC contains the first visible surface at \(point): \(frame.metres[index]) vs \(z)")
            return Pixel(cameraZ: z, linearRGB: [rgb.x, rgb.y, rgb.z])
        }
    }

    static func run(photoURL: URL, output: URL) async throws {
        let sha = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(sha == sourceSHA, "use the original D84 iPhone 15 HEIC")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let background = PhotoBackground()
        try await background.load(from: photoURL, camera: camera)
        let photo = try OffscreenCheck.value(background.photo, "load the real D84 photo")
        let original = try OffscreenCheck.value(photo.depth, "read the original iPhone disparity")
        try OffscreenCheck.require(SIMD2(original.width, original.height) == size && photo.auxiliaryKind == .disparity,
                                   "the oriented D84 auxiliary map has the expected dimensions")
        let anchor: SIMD2<Float> = [0.40, 0.72]
        try OffscreenCheck.require(background.selectReference(at: anchor) && background.alignDepth(referenceMetres: 1),
                                   "register the D84 cube at one scene metre")
        let scale = try OffscreenCheck.value(background.depthScale, "registered scale")
        let box = try makeBox(original)
        background.setPhotorealistic(true)
        let clean = try await export(background, box: box, name: "original", output: output)

        // Shift a localized part of the real blue face farther back and retain its measured slope.
        // The fixture is in the saved edit layer. The HEIC source and its embedded map remain unchanged.
        let damaged = damagedMap(original, scale: scale)
        let edits = try OffscreenCheck.value(PhotoDepthEdits(source: original, edited: damaged), "fixture depth changes")
        let previouslySaved = try OffscreenCheck.value(background.makeDocumentPhotography(), "D84 file reference")
        let saved = SceneDocument.Photography(resource: previouslySaved.resource, camera: previouslySaved.camera,
                                              referencePoint: anchor, registeredScale: scale, showsPreview: true,
                                              isPhotorealistic: true, depthEdits: edits)
        let prepared = try await PhotoBackground.prepareDocumentPhotography(saved)
        background.applyDocumentPhotography(prepared, workspaceCamera: camera)
        let before = try currentMap(background)
        try OffscreenCheck.require(sameDepth(before, damaged), "load the additive local defect through the project edit layer")
        let defect = try await export(background, box: box, name: "defect", output: output)

        let target = try OffscreenCheck.value(background.sampleEditedDepth(at: sample), "sample the nearby undamaged blue face")
        try OffscreenCheck.require(target == original.value(at: sample), "the brush uses an untouched sample from that face")
        try stroke(background, target: target, selection: nil)
        let unrestricted = try currentMap(background)
        let unrestrictedFile = try await export(background, box: box, name: "unrestricted", output: output)
        background.undoDepthStroke()
        let undone = try currentMap(background)
        try OffscreenCheck.require(sameDepth(undone, before), "one undo reverses the entire unrestricted stroke")

        let selection = try OffscreenCheck.value(PhotoDepthSelection(points: [lower, [upper.x, lower.y], upper, [lower.x, upper.y]]),
                                                 "select only the blue side of the left edge")
        try stroke(background, target: target, selection: selection)
        let refined = try currentMap(background)
        let refinedFile = try await export(background, box: box, name: "selected", output: output)
        let counts = try checkDepth(original: original, before: before, unrestricted: unrestricted, after: refined, scale: scale)
        let probes = try checkExports(original: clean, defect: defect, unrestricted: unrestrictedFile, selection: refinedFile)
        let finalSHA = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(finalSHA == sha, "exporting and rereading leaves the original HEIC byte-identical")
        let receipt = Receipt(sourceSHA256: sha, dimensions: size, registeredScale: scale,
                              stroke: [start, end], selection: selection.points, sampledPhotoDepth: target,
                              counts: counts, witnesses: probes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: output.appendingPathComponent("depth-refinement.json"), options: .atomic)
        print("D84: \(counts.selectedChanged) selected samples changed, \(counts.unrestrictedOutside) outside samples protected; checked color and visible camera Z in four HDR HEICs")
    }

    private struct Counts: Codable {
        let selectedChanged: Int
        let unrestrictedOutside: Int
        let selectedOutside: Int
        let originalSlopeMetres: Float
        let selectedSlopeMetres: Float
        let interiorShiftMetres: Float
        let featherShiftMetres: Float
    }

    private struct Receipt: Codable {
        let sourceSHA256: String
        let dimensions: SIMD2<Int>
        let registeredScale: Float
        let stroke: [SIMD2<Float>]
        let selection: [SIMD2<Float>]
        let sampledPhotoDepth: Float
        let counts: Counts
        let witnesses: [String: Witness]
    }

    private static func stroke(_ photo: PhotoBackground, target: Float, selection: PhotoDepthSelection?) throws {
        try OffscreenCheck.require(photo.beginDepthStroke(.paint(value: target, radius: radius), at: start,
                                                          selection: selection, edge: edge), "begin on the blue face")
        photo.moveDepthStroke(to: end)
        photo.finishDepthStroke()
    }

    private static func currentMap(_ photo: PhotoBackground) throws -> ScreenDepth {
        try OffscreenCheck.value(photo.compositingDepth?.map, "read the active photo depth map")
    }

    private static func sameDepth(_ first: ScreenDepth, _ second: ScreenDepth) -> Bool {
        first.width == second.width && first.height == second.height &&
            zip(first.values, second.values).allSatisfy { $0.bitPattern == $1.bitPattern }
    }

    private static func center(_ index: Int) -> SIMD2<Float> {
        [ (Float(index % size.x) + 0.5) / Float(size.x), (Float(index / size.x) + 0.5) / Float(size.y) ]
    }

    private static func damagedMap(_ original: ScreenDepth, scale: Float) -> ScreenDepth {
        var damaged = original
        for index in original.values.indices where original.values[index].isFinite {
            let p = center(index)
            guard p.x > lower.x, p.x < 0.346, abs(p.y - start.y) < 0.022 else { continue }
            let x = min(1, (p.x - lower.x) / 0.011, (0.346 - p.x) / 0.01)
            let y = min(1, (0.022 - abs(p.y - start.y)) / 0.010)
            let weight = x * x * (3 - 2 * x) * y * y * (3 - 2 * y)
            damaged.replaceSample(at: index, with: original.values[index] + weight * 0.26 / scale)
        }
        return damaged
    }

    private static func checkDepth(original: ScreenDepth, before: ScreenDepth, unrestricted: ScreenDepth,
                                   after: ScreenDepth, scale: Float) throws -> Counts {
        var selectedChanged = 0, selectedOutside = 0, unrestrictedOutside = 0
        for index in before.values.indices {
            let p = center(index)
            let inside = p.x > lower.x && p.x < upper.x && p.y > lower.y && p.y < upper.y
            let changed = before.values[index].bitPattern != after.values[index].bitPattern
            if changed { selectedChanged += 1 }
            if !inside {
                if changed { selectedOutside += 1 }
                if before.values[index].bitPattern != unrestricted.values[index].bitPattern { unrestrictedOutside += 1 }
            }
        }
        try OffscreenCheck.require(selectedOutside == 0 && unrestrictedOutside > 100 && selectedChanged > 500,
                                   "same stroke reaches both sides, but constraining it preserves every outside sample")
        let nearEdge: SIMD2<Float> = [0.266, start.y]
        let feather: SIMD2<Float> = [0.256, start.y]
        func value(_ map: ScreenDepth, _ p: SIMD2<Float>) throws -> Float {
            try OffscreenCheck.value(map.value(at: p), "depth at \(p)") * scale
        }
        let sourceSlope = try value(original, nearEdge) - value(original, start)
        let refinedSlope = try value(after, nearEdge) - value(after, start)
        let interior = try value(before, start) - value(after, start)
        let soft = try value(before, feather) - value(after, feather)
        try OffscreenCheck.require(abs(sourceSlope) > 0.009 && abs(sourceSlope - refinedSlope) < 0.00001 &&
                                   abs(interior - 0.26) < 0.015 && soft > 0.02 && soft < interior * 0.8,
                                   "the blue face recovers its original slope and feathers inward at the selection edge: \(sourceSlope), \(refinedSlope), \(interior), \(soft)")
        return Counts(selectedChanged: selectedChanged, unrestrictedOutside: unrestrictedOutside, selectedOutside: selectedOutside,
                      originalSlopeMetres: sourceSlope, selectedSlopeMetres: refinedSlope, interiorShiftMetres: interior, featherShiftMetres: soft)
    }

    private static func makeBox(_ original: ScreenDepth) throws -> SceneObject {
        let projection = try PhotoCameraGeometry(camera: camera, intrinsics: original.intrinsics, width: size.x, height: size.y)
        let direction = projection.direction(for: SIMD2(0.36, 0.605) * projection.dimensions)
        let position = projection.eye + direction * (1.28 / simd_dot(direction, projection.forward))
        let extent = SIMD2(0.41, 0.37) * projection.dimensions / projection.focal * 1.28
        return SceneObject(kind: .box, name: "Box behind the blue cube", position: SIMD3<Float>(position),
                           size: [Float(extent.x), Float(extent.y), 0.16])
    }

    private static func export(_ photo: PhotoBackground, box: SceneObject, name: String, output: URL) async throws -> Export {
        let frame = try await photo.render(objects: [box], longestEdge: size.y, mode: photo.renderMode)
        let depth = try OffscreenCheck.value(frame.depth, "composited frame depth for \(name)")
        try OffscreenCheck.require(frame.incompleteModels.isEmpty && depth.isRelative && SIMD2(depth.width, depth.height) == size,
                                   "each production frame contains the virtual box and registered photo depth")
        let url = output.appendingPathComponent(name + ".heic")
        try PhotoExportSnapshot(frame: frame).writeHDRHEIC(to: url)
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "open \(name) HEIC from disk")
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let primary = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, options), "decode 10-bit HDR primary")
        let readback = try FixedCameraPhoto.load(from: url)
        let map = try OffscreenCheck.value(readback.depth, "decode the auxiliary depth from the same HEIC")
        try OffscreenCheck.require(primary.bitsPerComponent == 10 && primary.colorSpace?.name == CGColorSpace.itur_2100_PQ &&
                                   SIMD2(primary.width, primary.height) == size && SIMD2(map.width, map.height) == size &&
                                   map.accuracy == .relative && readback.auxiliaryKind == .disparity,
                                   "native ImageIO reads a 10-bit PQ frame with aligned relative disparity")
        return try Export(frame: depth, color: LinearPhotoImage(primary), depth: map)
    }

    private static func checkExports(original: Export, defect: Export, unrestricted: Export, selection: Export) throws -> [String: Witness] {
        func witness(_ point: SIMD2<Float>) throws -> Witness {
            try Witness(point: point, original: original.at(point), defect: defect.at(point),
                        unrestricted: unrestricted.at(point), selection: selection.at(point))
        }
        func colorDelta(_ first: Pixel, _ second: Pixel) -> Float {
            simd_reduce_max(simd_abs(first.linearRGB - second.linearRGB))
        }
        let inside = try witness([0.289, start.y])
        let outside = try witness([0.229, start.y])
        let selectedBorder = try witness([0.258, start.y])
        let border = try witness([0.243, start.y])
        let cube = try witness([0.4, start.y])
        let wall = try witness([0.4, 0.5])
        try OffscreenCheck.require(inside.selection.cameraZ < 1.10 && abs(inside.defect.cameraZ - 1.20) < 0.025 &&
                                   abs(inside.selection.cameraZ - inside.original.cameraZ) < 0.02 &&
                                   inside.selection.linearRGB.z > inside.selection.linearRGB.x + 0.04 &&
                                   colorDelta(inside.selection, inside.original) < 0.05 && colorDelta(inside.selection, inside.defect) > 0.07,
                                   "corrected blue face occludes the virtual box in the actual HEIC color and depth: \(inside)")
        try OffscreenCheck.require(abs(outside.selection.cameraZ - 1.20) < 0.025 &&
                                   outside.unrestricted.cameraZ < 1.12 && colorDelta(outside.unrestricted, outside.selection) > 0.07,
                                   "without a selection the same stroke brings the tabletop in front of the virtual box: \(outside)")
        try OffscreenCheck.require(border.selection.cameraZ - selectedBorder.selection.cameraZ > 0.10 &&
                                   colorDelta(border.selection, selectedBorder.selection) > 0.07 &&
                                   selectedBorder.selection.linearRGB.z > selectedBorder.selection.linearRGB.x + 0.04,
                                   "the two sides close to the real cube silhouette retain different visible surfaces: \(selectedBorder), \(border)")
        for unchanged in [outside, border, cube, wall] {
            try OffscreenCheck.require(abs(unchanged.selection.cameraZ - unchanged.original.cameraZ) < 0.02 &&
                                       colorDelta(unchanged.selection, unchanged.original) < 0.05,
                                       "edge or occlusion control keeps its original camera Z and color: \(unchanged)")
        }
        return ["correctedBlueFace": inside, "unselectedTabletop": outside, "selectedEdge": selectedBorder, "unselectedEdge": border,
                "nearCubeControl": cube, "farWallControl": wall]
    }
}
