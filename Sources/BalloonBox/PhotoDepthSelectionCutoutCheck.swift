import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import simd

@MainActor
enum PhotoDepthSelectionCutoutCheck {
    private static let sourceSHA = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    private static let anchor: SIMD2<Float> = [0.40, 0.72]
    private static let strokeStart: SIMD2<Float> = [0.306, 0.72]
    private static let strokeEnd: SIMD2<Float> = [0.223, 0.72]
    private static let blue: SIMD2<Float> = [0.289, 0.72]
    private static let tabletop: SIMD2<Float> = [0.243, 0.72]
    private static let samplePoint: SIMD2<Float> = [0.306, 0.748]

    private struct Pixel: Codable {
        let cameraZ: Float
        let linearRGB: SIMD3<Float>

        func colorDelta(from other: Self) -> Float {
            simd_reduce_max(simd_abs(linearRGB - other.linearRGB))
        }
    }

    private struct Witness: Codable {
        let point: SIMD2<Float>
        let originalPhotoDepth: Float
        let preexistingPhotoDepth: Float
        let uncutPhotoDepth: Float
        let cutoutPhotoDepth: Float
        let uncutHEIC: Pixel
        let cutoutHEIC: Pixel
    }

    private struct Receipt: Codable {
        let sourceSHA256: String
        let dimensions: SIMD2<Int>
        let outer: [SIMD2<Float>]
        let excluded: [SIMD2<Float>]
        let tabletop: Witness
        let blueFace: Witness
        let controlChangedCoreSamples: Int
        let historyActions: [String]
    }

    private struct Reopened {
        let color: LinearPhotoImage
        let depth: PhotoDepthExportCheck.DecodedMap
        let frame: PhotoFrameDepth

        func pixel(_ index: Int) throws -> Pixel {
            let z = depth.values[index]
            try OffscreenCheck.require(z.isFinite && abs(z - frame.metres[index]) < 0.025,
                                       "native HEIC disparity reads back the same visible surface")
            let rgba = color[index]
            return Pixel(cameraZ: z, linearRGB: [rgba.x, rgba.y, rgba.z])
        }
    }

    static func run(photoURL: URL, output: URL) async throws {
        let sourceSHA = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(sourceSHA == Self.sourceSHA, "use the unchanged D84 iPhone 15 HEIC")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let background = PhotoBackground()
        try await background.load(from: photoURL, camera: camera)
        let photo = try OffscreenCheck.value(background.photo, "import the actual D84 portrait")
        let original = try OffscreenCheck.value(photo.depth, "decode the oriented D84 auxiliary depth")
        let size = SIMD2(original.width, original.height)
        try OffscreenCheck.require(size == SIMD2(576, 768) && photo.auxiliaryKind == .disparity,
                                   "use the oriented iPhone disparity raster")
        try OffscreenCheck.require(background.selectReference(at: anchor) && background.alignDepth(referenceMetres: 1),
                                   "register the blue cube at one scene metre")
        let scale = try OffscreenCheck.value(background.depthScale, "registered photo depth scale")
        let saved = try OffscreenCheck.value(background.makeDocumentPhotography(), "retain the original photo reference")
        let box = try PhotoDepthRefinementCheck.makeBox(original)

        // Stage the preexisting edits: a local blue-face defect and a valid prior tabletop correction.
        var fixtureMap = PhotoDepthRefinementCheck.damagedMap(original, scale: scale)
        for index in fixtureMap.values.indices {
            let p = center(index, size: size)
            if (0.238..<0.248).contains(p.x) && (0.713..<0.727).contains(p.y) {
                fixtureMap.replaceSample(at: index, with: 1.31 / scale)
            }
        }
        let edits = try OffscreenCheck.value(PhotoDepthEdits(source: original, edited: fixtureMap), "stage the two prior edits")
        let document = SceneDocument.Photography(resource: saved.resource, camera: saved.camera,
                                                   referencePoint: anchor, registeredScale: scale, showsPreview: true,
                                                   isPhotorealistic: true, depthEdits: edits)
        let prepared = try await PhotoBackground.prepareDocumentPhotography(document)
        background.applyDocumentPhotography(prepared, workspaceCamera: camera)
        let before = try activeMap(background)
        try OffscreenCheck.require(sameDepth(before, fixtureMap), "load the blue defect and saved tabletop correction")

        let outerPoints: [SIMD2<Float>] = [[0.20, 0.66], [0.367, 0.66], [0.367, 0.78], [0.20, 0.78]]
        let outer = try OffscreenCheck.value(PhotoDepthSelection(points: outerPoints), "draw one outer selection crossing cube and table")
        let carvePoints: [SIMD2<Float>] = [[0.215, 0.695], [0.25, 0.696], [0.252, 0.744], [0.216, 0.745]]
        var lasso = PhotoDepthLasso(rasterWidth: size.x, rasterHeight: size.y)
        for point in carvePoints + [carvePoints[0]] { lasso.append(point) }
        let contour = try OffscreenCheck.value(lasso.selection(), "close the inner tabletop lasso")
        let cutout = try OffscreenCheck.value(outer.subtracting(contour, rasterWidth: size.x, rasterHeight: size.y),
                                              "subtract the tabletop contour from the same outer selection")

        let scene = SceneState()
        let target = try OffscreenCheck.value(background.sampleEditedDepth(at: samplePoint), "sample intact blue depth")
        background.depthTools.isEditing = true
        background.depthTools.tool = .paint
        background.depthTools.sample = .init(point: samplePoint, value: target)
        background.depthTools.brushDiameter = 5.6
        background.depthTools.edgeSoftness = 35
        background.depthTools.preservesGradient = true
        background.depthTools.selection = outer
        scene.installActionHistory(photography: background, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "start the workspace timeline with the outer selection")
        let photoID = background.photoSourceRevision

        try paint(background, history: history)
        let uncutMap = try activeMap(background)
        let uncutHEIC = try await export(background, box: box, size: size, to: output.appendingPathComponent("without-cutout.heic"))
        try await history.undo()
        try verify(background, selection: outer, depth: before, "undo the control stroke before making the cutout")

        background.editDepthTools(in: scene, photoID: photoID, action: "扣除深度选区") { $0.selection = cutout }
        try verify(background, selection: cutout, depth: before, "subtract the inner contour without changing current depth")
        try paint(background, history: history)
        let cutoutMap = try activeMap(background)
        let cutoutHEIC = try await export(background, box: box, size: size, to: output.appendingPathComponent("with-cutout.heic"))

        var protectedCore = 0
        for index in before.values.indices {
            let p = center(index, size: size)
            guard (0.220..<0.247).contains(p.x), (0.702..<0.740).contains(p.y) else { continue }
            try OffscreenCheck.require(cutoutMap.values[index].bitPattern == before.values[index].bitPattern,
                                       "protect previously edited and untouched tabletop samples inside the cutout")
            if uncutMap.values[index].bitPattern != before.values[index].bitPattern { protectedCore += 1 }
        }
        try OffscreenCheck.require(protectedCore > 100, "the control stroke was wide enough to reach the cutout")

        func witness(_ point: SIMD2<Float>) throws -> Witness {
            let index = Int(point.y * Float(size.y)) * size.x + Int(point.x * Float(size.x))
            return try Witness(point: point, originalPhotoDepth: original.values[index] * scale,
                               preexistingPhotoDepth: before.values[index] * scale, uncutPhotoDepth: uncutMap.values[index] * scale,
                               cutoutPhotoDepth: cutoutMap.values[index] * scale,
                               uncutHEIC: uncutHEIC.pixel(index), cutoutHEIC: cutoutHEIC.pixel(index))
        }
        let tableProof = try witness(tabletop)
        let blueProof = try witness(blue)
        try OffscreenCheck.require(abs(tableProof.preexistingPhotoDepth - 1.31) < 0.002 &&
                                   tableProof.preexistingPhotoDepth != tableProof.originalPhotoDepth &&
                                   tableProof.cutoutPhotoDepth == tableProof.preexistingPhotoDepth &&
                                   tableProof.uncutPhotoDepth < 1.15 &&
                                   abs(tableProof.cutoutHEIC.cameraZ - 1.20) < 0.025 &&
                                   abs(tableProof.uncutHEIC.cameraZ - tableProof.uncutPhotoDepth) < 0.025 &&
                                   tableProof.cutoutHEIC.cameraZ - tableProof.uncutHEIC.cameraZ > 0.10 &&
                                   tableProof.cutoutHEIC.colorDelta(from: tableProof.uncutHEIC) > 0.07,
                                   "only the uncut stroke falsely exposes the table in HEIC color and visible depth: \(tableProof)")
        try OffscreenCheck.require(blueProof.preexistingPhotoDepth > 1.24 &&
                                   abs(blueProof.cutoutPhotoDepth - blueProof.originalPhotoDepth) < 0.025 &&
                                   abs(blueProof.cutoutHEIC.cameraZ - blueProof.cutoutPhotoDepth) < 0.025 &&
                                   abs(blueProof.uncutHEIC.cameraZ - blueProof.cutoutHEIC.cameraZ) < 0.025 &&
                                   blueProof.cutoutHEIC.linearRGB.z - blueProof.cutoutHEIC.linearRGB.x > 0.04 &&
                                   blueProof.cutoutHEIC.colorDelta(from: blueProof.uncutHEIC) < 0.05,
                                   "the same brush still reveals the corrected blue face through both exports: \(blueProof)")

        let actions = history.rows.map(\.title)
        try OffscreenCheck.require(actions == ["扣除深度选区", "涂写深度"], "record each product action once after branching")
        try await history.undo()
        try verify(background, selection: cutout, depth: before, "first undo removes the paint and retains the cutout")
        try await history.undo()
        try verify(background, selection: outer, depth: before, "second undo restores the uncut selection and prior depth")
        try await history.redo()
        try verify(background, selection: cutout, depth: before, "redo restores just the cutout")
        try await history.redo()
        try verify(background, selection: cutout, depth: cutoutMap, "redo reproduces the exact cutout paint")
        let imported = try OffscreenCheck.value(background.photo?.depth, "read the original auxiliary raster after redo")
        let endingSHA = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(sameDepth(imported, original) && endingSHA == sourceSHA,
                                   "preserve every original depth bit and the entire D84 HEIC")

        let receipt = Receipt(sourceSHA256: sourceSHA, dimensions: size, outer: outer.points, excluded: contour.points,
                              tabletop: tableProof, blueFace: blueProof, controlChangedCoreSamples: protectedCore,
                              historyActions: actions)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: output.appendingPathComponent("depth-selection-cutout.json"), options: .atomic)
        print("D84 cutout: preserved \(protectedCore) tabletop samples touched by the control; corrected blue face in both HEICs; undo and redo match")
    }

    private static func paint(_ background: PhotoBackground, history: ProjectActionHistory) throws {
        let tools = background.depthTools
        let sample = try OffscreenCheck.value(tools.sample, "retrieve the same sampled paint depth")
        let token = history.begin("涂写深度")
        try OffscreenCheck.require(history.owns(token), "begin one workspace paint action")
        let edge = PhotoDepthBrushEdge(softness: Float(tools.edgeSoftness / 100), preservesGradient: tools.preservesGradient)
        let brush = PhotoDepthBrush.paint(value: sample.value, radius: Float(tools.brushDiameter / 200))
        try OffscreenCheck.require(background.beginDepthStroke(brush, at: strokeStart, selection: tools.selection, edge: edge),
                                   "begin on the damaged blue face")
        background.moveDepthStroke(to: strokeEnd)
        let changed = background.activeStrokeChangesDepth
        background.finishDepthStroke()
        try OffscreenCheck.require(changed && history.end(token, changed: changed), "commit the same single paint stroke")
    }

    private static func center(_ index: Int, size: SIMD2<Int>) -> SIMD2<Float> {
        [(Float(index % size.x) + 0.5) / Float(size.x), (Float(index / size.x) + 0.5) / Float(size.y)]
    }

    private static func activeMap(_ background: PhotoBackground) throws -> ScreenDepth {
        try OffscreenCheck.value(background.compositingDepth?.map, "read the edited photo depth")
    }

    private static func sameDepth(_ first: ScreenDepth, _ second: ScreenDepth) -> Bool {
        first.width == second.width && first.height == second.height &&
            zip(first.values, second.values).allSatisfy { $0.0.bitPattern == $0.1.bitPattern }
    }

    private static func verify(_ background: PhotoBackground, selection: PhotoDepthSelection,
                               depth: ScreenDepth, _ step: String) throws {
        let current = try activeMap(background)
        try OffscreenCheck.require(background.depthTools.selection == selection && sameDepth(current, depth), step)
    }

    private static func export(_ background: PhotoBackground, box: SceneObject, size: SIMD2<Int>,
                               to url: URL) async throws -> Reopened {
        let frame = try await background.render(objects: [box], longestEdge: size.y, mode: background.renderMode)
        let renderedDepth = try OffscreenCheck.value(frame.depth, "render the complete visible depth")
        try PhotoExportSnapshot(frame: frame).writeHDRHEIC(to: url)
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "reopen the HEIC from disk")
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let primary = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, options), "read the HEIC primary")
        let decoded = try OffscreenCheck.value(try PhotoDepthExportCheck.DecodedMap(source, index: index),
                                               "read the HEIC native auxiliary depth")
        try OffscreenCheck.require(frame.incompleteModels.isEmpty && renderedDepth.isRelative &&
                                   decoded.accuracy == .relative && SIMD2(primary.width, primary.height) == size &&
                                   SIMD2(decoded.width, decoded.height) == size && primary.bitsPerComponent == 10 &&
                                   primary.colorSpace?.name == CGColorSpace.itur_2100_PQ,
                                   "the output carries aligned relative depth and a Rec. 2100 PQ 10-bit primary")
        return try Reopened(color: LinearPhotoImage(primary), depth: decoded, frame: renderedDepth)
    }
}
