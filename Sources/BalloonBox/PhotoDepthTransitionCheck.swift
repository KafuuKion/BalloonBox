import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import simd

@MainActor
enum PhotoDepthTransitionCheck {
    private static let sourceSHA = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    private static let anchor: SIMD2<Float> = [0.40, 0.72]
    private static let stepY: Float = 0.721
    private static let featherWidth: Float = 0.035
    private static let softRegion = CGRect(x: 0.675, y: 0.645, width: 0.185, height: 0.14)
    private static let hardRegion = CGRect(x: 0.214, y: 0.680, width: 0.087, height: 0.086)

    private struct Plate {
        let box: SceneObject
        let geometry: PhotoCameraGeometry
        let frontCenter: SIMD3<Double>
        let normal: SIMD3<Double>

        init(map: ScreenDepth, camera: WorkspaceCamera, stepY: Float) throws {
            geometry = try PhotoCameraGeometry(camera: camera, intrinsics: map.intrinsics,
                                               width: map.width, height: map.height)
            let projection = geometry
            func at(_ x: Double, depth: Double) -> SIMD3<Double> {
                let ray = projection.direction(for: SIMD2(x, Double(stepY)) * projection.dimensions)
                return projection.eye + ray * (depth / simd_dot(ray, projection.forward))
            }
            let left = at(0.690, depth: 1.36)
            let right = at(0.830, depth: 1.28)
            frontCenter = (left + right) / 2
            let across = SIMD3(right.x - left.x, 0, right.z - left.z)
            let direction = simd_normalize(across)
            normal = [-direction.z, 0, direction.x]
            let yaw = atan2(-direction.z, direction.x) * 180 / .pi
            let height = 0.16 * geometry.dimensions.y / geometry.focal.y * 1.32
            let thickness = 0.014
            box = SceneObject(kind: .box, name: "Slanted plate across the D84 background",
                              position: SIMD3<Float>(frontCenter - normal * thickness / 2),
                              rotationDegrees: [0, Float(yaw), 0],
                              size: [Float(simd_length(across)), Float(height), Float(thickness)])
        }

        func cameraZ(column: Int, row: Int) -> Float {
            let ray = geometry.direction(for: SIMD2(Double(column) + 0.5, Double(row) + 0.5))
            let distance = simd_dot(frontCenter - geometry.eye, normal) / simd_dot(ray, normal)
            return Float(distance * simd_dot(ray, geometry.forward))
        }
    }

    private struct Pixel: Codable {
        let cameraZ: Float
        let linearRGB: SIMD3<Float>

        func colorDelta(from other: Pixel) -> Float {
            simd_reduce_max(simd_abs(linearRGB - other.linearRGB))
        }
    }

    private struct Frame {
        let color: LinearPhotoImage
        let nativeDepth: PhotoDepthExportCheck.DecodedMap
        let renderedDepth: PhotoFrameDepth

        func pixel(_ index: Int) throws -> Pixel {
            let decoded = nativeDepth.values[index]
            let rendered = renderedDepth.metres[index]
            try OffscreenCheck.require(decoded.isFinite && abs(decoded - rendered) < 0.025,
                                       "the HEIC auxiliary depth matches the rendered visible surface at sample \(index)")
            let rgb = color[index]
            return Pixel(cameraZ: decoded, linearRGB: [rgb.x, rgb.y, rgb.z])
        }
    }

    private struct Crossing: Codable {
        let column: Int
        let hardStepRow: Int
        let softenedRow: Int
        let proofRow: Int?
        let hardStep: Pixel?
        let softened: Pixel?
    }

    private struct ColorGuideComparison: Codable {
        let point: SIMD2<Float>
        let guidedPhotoDepthMetres: Float
        let unguidedPhotoDepthMetres: Float
        let guided: Pixel
        let unguided: Pixel
    }

    private struct Receipt: Codable {
        let sourceSHA256: String
        let auxiliarySize: SIMD2<Int>
        let softness: Float
        let crossings: [Crossing]
        let hardEdgeBefore: [Pixel]
        let hardEdgeAfter: [Pixel]
        let tabletopColorGuideComparison: ColorGuideComparison
        let unguidedExport: String
        let selectedHardEditCount: Int
        let selectedSoftEditCount: Int
    }

    static func run(photoURL: URL, output: URL) async throws {
        let sha = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(sha == sourceSHA, "use the unchanged D84 iPhone source")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let background = PhotoBackground()
        try await background.load(from: photoURL, camera: camera)
        let photo = try OffscreenCheck.value(background.photo, "import the actual D84 portrait")
        let original = try OffscreenCheck.value(photo.depth, "import the D84 auxiliary disparity")
        let size = SIMD2(original.width, original.height)
        try OffscreenCheck.require(size == SIMD2(576, 768) && photo.auxiliaryKind == .disparity,
                                   "orient and decode the original D84 auxiliary image")
        try OffscreenCheck.require(background.selectReference(at: anchor) && background.alignDepth(referenceMetres: 1),
                                   "register the photographed cube at one metre")
        let scale = try OffscreenCheck.value(background.depthScale, "get the registered depth scale")
        let saved = try OffscreenCheck.value(background.makeDocumentPhotography(), "get the source photo reference")

        // Seed a horizontal depth error inside the naturally soft wall-to-table transition.
        var damaged = original
        for index in damaged.values.indices where damaged.values[index].isFinite {
            let p = point(index, size: size)
            guard (0.675..<0.860).contains(p.x) && (0.655..<0.782).contains(p.y) else { continue }
            let edgeBlend = min(1, (p.x - 0.675) / 0.014, (0.860 - p.x) / 0.014,
                                (p.y - 0.655) / 0.012, (0.782 - p.y) / 0.012)
            let weight = edgeBlend * edgeBlend * (3 - 2 * edgeBlend)
            let target: Float = p.y < stepY ? 1.40 : 1.25
            damaged.replaceSample(at: index, with: original.values[index] * (1 - weight) + target / scale * weight)
        }
        let copiedEdits = try OffscreenCheck.value(PhotoDepthEdits(source: original, edited: damaged), "record the local hard step")
        let fixture = SceneDocument.Photography(resource: saved.resource, camera: saved.camera,
                                                referencePoint: anchor, registeredScale: scale, showsPreview: true,
                                                isPhotorealistic: true, depthEdits: copiedEdits)
        let prepared = try await PhotoBackground.prepareDocumentPhotography(fixture)
        background.applyDocumentPhotography(prepared, workspaceCamera: camera)
        let before = try activeMap(background)
        try OffscreenCheck.require(sameDepth(before, damaged), "restore the seeded defect in the copy")

        let plate = try Plate(map: original, camera: camera, stepY: stepY)
        let box = try PhotoDepthRefinementCheck.makeBox(original)
        let objects = [box, plate.box]
        let hardStep = try await export(background, objects: objects, name: "hard-step", output: output, size: size)
        let softSelection = try selection(softRegion)
        let scene = SceneState()
        background.depthTools.isEditing = true
        background.depthTools.tool = .soften
        background.depthTools.softenWidth = Double(featherWidth) * 100
        background.depthTools.selection = softSelection
        scene.installActionHistory(photography: background, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "install the depth editor workspace timeline")
        let photoID = background.photoSourceRevision
        try OffscreenCheck.require(background.applySelectedDepthSoftening(in: scene, photoID: photoID),
                                   "soften the depth surrounding the real defocused wall/table transition")
        let afterSoft = try activeMap(background)
        let softCount = try checkIsolation(before: before, after: afterSoft, inside: softRegion, size: size)
        let hardContour = try selection(hardRegion)
        var lasso = PhotoDepthLasso(rasterWidth: size.x, rasterHeight: size.y)
        for point in hardContour.points { lasso.append(point) }
        let hardSelection = try OffscreenCheck.value(lasso.selection(), "close the lasso across the real cube edge")
        background.editDepthTools(in: scene, photoID: photoID, action: "完成套索选区") { $0.selection = hardSelection }
        try OffscreenCheck.require(background.applySelectedDepthSoftening(in: scene, photoID: photoID),
                                   "apply the same tool across the real cube edge")
        let softenedMap = try activeMap(background)
        let hardCount = try checkIsolation(before: afterSoft, after: softenedMap, inside: hardRegion, size: size)
        let sourceMap = try OffscreenCheck.value(background.photo?.depth, "read the immutable imported auxiliary depth")
        try OffscreenCheck.require(sameDepth(sourceMap, original), "keep every imported auxiliary sample unchanged")
        let softened = try await export(background, objects: objects, name: "softened", output: output, size: size)
        let crossings = try checkSlantedPlate(plate, size: size, old: hardStep, new: softened)

        let edgePoints: [SIMD2<Float>] = [[0.243, 0.72], [0.258, 0.72]]
        let edgeBefore = try edgePoints.map { try hardStep.pixel(index($0, size: size)) }
        let edgeAfter = try edgePoints.map { try softened.pixel(index($0, size: size)) }
        let table = index(edgePoints[0], size: size)
        let blue = index(edgePoints[1], size: size)
        try OffscreenCheck.require((softenedMap.values[table] - softenedMap.values[blue]) * scale > 0.15 &&
                                   abs(edgeAfter[0].cameraZ - 1.20) < 0.025 && edgeAfter[0].cameraZ - edgeAfter[1].cameraZ > 0.10 &&
                                   edgeAfter[1].linearRGB.z - edgeAfter[1].linearRGB.x > 0.04 &&
                                   zip(edgeBefore, edgeAfter).allSatisfy { $0.0.colorDelta(from: $0.1) < 0.055 },
                                   "the selected hard edge retains blue-face and tabletop occlusion: \(edgeBefore), \(edgeAfter)")

        // Keep the kernel, its width and the selection. A constant guide removes only the color-dependent attenuation.
        var controlEdit = PhotoDepthEditing(edited: afterSoft)
        let constantGuide = LinearPhotoImage(width: size.x, height: size.y)
        let didEditControl = controlEdit.softenTransition(in: hardSelection, width: featherWidth,
                                                          source: original, color: constantGuide)
        try OffscreenCheck.require(didEditControl, "run the same hard-edge filter with constant color weights")
        let controlMap = try OffscreenCheck.value(controlEdit.edited, "read the no-color-guide control")
        _ = try checkIsolation(before: afterSoft, after: controlMap, inside: hardRegion, size: size)
        let controlEdits = try OffscreenCheck.value(PhotoDepthEdits(source: original, edited: controlMap),
                                                   "save both edits for the no-color-guide control")
        let controlFixture = SceneDocument.Photography(resource: fixture.resource, camera: fixture.camera,
                                                       referencePoint: anchor, registeredScale: scale, showsPreview: true,
                                                       isPhotorealistic: true, depthEdits: controlEdits)
        let preparedControl = try await PhotoBackground.prepareDocumentPhotography(controlFixture)
        let controlBackground = PhotoBackground()
        controlBackground.applyDocumentPhotography(preparedControl, workspaceCamera: camera)
        let restoredControl = try activeMap(controlBackground)
        try OffscreenCheck.require(sameDepth(restoredControl, controlMap), "restore the comparison depth map")
        let controlName = "without-color-guide"
        let control = try await export(controlBackground, objects: objects, name: controlName, output: output, size: size)
        let tableControl = try control.pixel(table)
        let comparison = ColorGuideComparison(point: edgePoints[0],
                                              guidedPhotoDepthMetres: softenedMap.values[table] * scale,
                                              unguidedPhotoDepthMetres: controlMap.values[table] * scale,
                                              guided: edgeAfter[0], unguided: tableControl)
        try OffscreenCheck.require(comparison.guidedPhotoDepthMetres > 1.22 &&
                                   comparison.unguidedPhotoDepthMetres < 1.20 &&
                                   abs(tableControl.cameraZ - comparison.unguidedPhotoDepthMetres) < 0.025 &&
                                   tableControl.cameraZ < edgeAfter[0].cameraZ &&
                                   tableControl.colorDelta(from: edgeAfter[0]) > 0.07,
                                   "constant color weights expose the tabletop in native HEIC; the color guide keeps the virtual surface: \(comparison)")

        try OffscreenCheck.require(history.rows.map(\.title) == ["应用深度柔化", "完成套索选区", "应用深度柔化"],
                                   "record each edit and the selection change once in workspace history")
        try await history.undo()
        let undoHard = try activeMap(background)
        try OffscreenCheck.require(sameDepth(undoHard, afterSoft) && background.depthTools.selection == hardSelection,
                                   "one undo restores just the last depth softening")
        try await history.undo()
        let undoSelection = try activeMap(background)
        try OffscreenCheck.require(sameDepth(undoSelection, afterSoft) && background.depthTools.selection == softSelection,
                                   "undo the selection while preserving the first softened depth map")
        try await history.undo()
        let undoSoft = try activeMap(background)
        try OffscreenCheck.require(sameDepth(undoSoft, before), "undo the soft-edge edit back to the complete fixture")
        for _ in 0..<3 { try await history.redo() }
        let redone = try activeMap(background)
        try OffscreenCheck.require(sameDepth(redone, softenedMap) && background.depthTools.selection == hardSelection,
                                   "redo restores both edits and the selected region bit for bit")
        let endingSHA = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(endingSHA == sha, "keep the original HEIC byte-identical")

        let receipt = Receipt(sourceSHA256: sha, auxiliarySize: size, softness: featherWidth, crossings: crossings,
                              hardEdgeBefore: edgeBefore, hardEdgeAfter: edgeAfter,
                              tabletopColorGuideComparison: comparison, unguidedExport: controlName + ".heic",
                              selectedHardEditCount: hardCount, selectedSoftEditCount: softCount)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: output.appendingPathComponent("depth-transition.json"), options: .atomic)
        print("D84 depth transition: original crossing rows \(crossings.map(\.hardStepRow)), softened \(crossings.map(\.softenedRow)); verified hard cube edge and HEIC color/depth")
        print("D84 depth transition history restored both edits and both selections bit for bit.")
    }

    private static func checkSlantedPlate(_ plate: Plate, size: SIMD2<Int>, old: Frame, new: Frame) throws -> [Crossing] {
        let rows = Int(0.685 * Float(size.y))...Int(0.762 * Float(size.y))
        let columns: [Float] = [0.718, 0.758, 0.805]
        let checks = try columns.map { u in
            let x = Int(u * Float(size.x))
            func onPlate(_ frame: Frame, row: Int) -> Bool {
                abs(frame.renderedDepth.metres[row * size.x + x] - plate.cameraZ(column: x, row: row)) < 0.0004
            }
            let oldRow = try OffscreenCheck.value(rows.first { !onPlate(old, row: $0) },
                                                  "find the horizontal front-face cutoff")
            let newRow = try OffscreenCheck.value(rows.first { !onPlate(new, row: $0) },
                                                  "find the softened front-face cutoff")
            let changedRows = rows.filter { onPlate(old, row: $0) != onPlate(new, row: $0) }
            let proofRow = changedRows.max {
                let i = $0 * size.x + x
                let j = $1 * size.x + x
                return abs(old.renderedDepth.metres[i] - new.renderedDepth.metres[i]) <
                    abs(old.renderedDepth.metres[j] - new.renderedDepth.metres[j])
            }
            let sample = proofRow.map { $0 * size.x + x }
            return try Crossing(column: x, hardStepRow: oldRow, softenedRow: newRow, proofRow: proofRow,
                                hardStep: sample.map { try old.pixel($0) }, softened: sample.map { try new.pixel($0) })
        }
        let first = checks[0]
        let last = checks[checks.count - 1]
        let expectedRow = Int((stepY * Float(size.y) - 0.5).rounded(.up))
        try OffscreenCheck.require(checks.allSatisfy { abs($0.hardStepRow - expectedRow) <= 1 } &&
                                   first.softenedRow < first.hardStepRow && last.softenedRow > last.hardStepRow &&
                                   zip(checks, checks.dropFirst()).allSatisfy { $0.0.softenedRow < $0.1.softenedRow },
                                   "one horizontal cutoff becomes a slanted occlusion contour across the virtual plate: \(checks)")
        for witness in [first, last] {
            let before = try OffscreenCheck.value(witness.hardStep, "find the before-edit surface switch")
            let after = try OffscreenCheck.value(witness.softened, "find the after-edit surface switch")
            try OffscreenCheck.require(abs(before.cameraZ - after.cameraZ) > 0.012 &&
                                       before.colorDelta(from: after) > 0.045,
                                       "visible color and registered depth both switch surfaces in the exported HEIC: \(witness)")
        }
        return checks
    }

    private static func checkIsolation(before: ScreenDepth, after: ScreenDepth, inside region: CGRect,
                                       size: SIMD2<Int>) throws -> Int {
        var count = 0
        for index in before.values.indices where before.values[index].bitPattern != after.values[index].bitPattern {
            let p = point(index, size: size)
            try OffscreenCheck.require(region.contains(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))) &&
                                       before.values[index].isFinite && before.values[index] > 0,
                                       "edit only valid samples inside the active selection")
            count += 1
        }
        try OffscreenCheck.require(count > 0, "apply a depth edit")
        return count
    }

    private static func point(_ index: Int, size: SIMD2<Int>) -> SIMD2<Float> {
        [(Float(index % size.x) + 0.5) / Float(size.x), (Float(index / size.x) + 0.5) / Float(size.y)]
    }

    private static func index(_ point: SIMD2<Float>, size: SIMD2<Int>) -> Int {
        Int(point.y * Float(size.y)) * size.x + Int(point.x * Float(size.x))
    }

    private static func selection(_ region: CGRect) throws -> PhotoDepthSelection {
        let (left, right) = (Float(region.minX), Float(region.maxX))
        let (top, bottom) = (Float(region.minY), Float(region.maxY))
        return try OffscreenCheck.value(PhotoDepthSelection(points: [[left, top], [right, top], [right, bottom], [left, bottom]]),
                                        "construct a selection crossing the edge")
    }

    private static func activeMap(_ background: PhotoBackground) throws -> ScreenDepth {
        try OffscreenCheck.value(background.compositingDepth?.map, "read the edited depth")
    }

    private static func sameDepth(_ first: ScreenDepth, _ second: ScreenDepth) -> Bool {
        first.width == second.width && first.height == second.height &&
            zip(first.values, second.values).allSatisfy { $0.bitPattern == $1.bitPattern }
    }

    private static func export(_ background: PhotoBackground, objects: [SceneObject], name: String,
                               output: URL, size: SIMD2<Int>) async throws -> Frame {
        let frame = try await background.render(objects: objects, longestEdge: size.y, mode: background.renderMode)
        let rendered = try OffscreenCheck.value(frame.depth, "retain the visible depth for \(name)")
        let url = output.appendingPathComponent(name + ".heic")
        try PhotoExportSnapshot(frame: frame).writeHDRHEIC(to: url)
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "open the native HEIC \(name)")
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let color = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, options), "read the 10-bit primary")
        let depth = try OffscreenCheck.value(try PhotoDepthExportCheck.DecodedMap(source, index: index), "read the auxiliary data")
        try OffscreenCheck.require(frame.incompleteModels.isEmpty && SIMD2(color.width, color.height) == size &&
                                   SIMD2(depth.width, depth.height) == size && depth.accuracy == .relative &&
                                   color.bitsPerComponent == 10 && color.colorSpace?.name == CGColorSpace.itur_2100_PQ,
                                   "use the production HDR HEIC export with aligned relative depth for \(name)")
        return try Frame(color: LinearPhotoImage(color), nativeDepth: depth, renderedDepth: rendered)
    }
}
