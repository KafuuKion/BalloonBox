import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import simd

@MainActor
enum PhotoDepthEditCheck {
    private static let photoSHA256 = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let fixedCamera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    private static let workspaceCamera = WorkspaceCamera(yaw: 0.5, tilt: 0.2, distance: 4)
    private static let width = 432
    private static let height = 576
    private static let anchor: SIMD2<Float> = [0.40, 0.72]
    private static let cubeSample: SIMD2<Float> = [0.37, 0.72]
    private static let wallSample: SIMD2<Float> = [0.40, 0.50]
    private static let strokeStart: SIMD2<Float> = [0.39, 0.70]
    private static let strokeEnd: SIMD2<Float> = [0.42, 0.70]
    private static let radius: Float = 0.012

    private struct RenderReceipt: Codable, Equatable {
        let previewRGBA: String
        let stillRGBA: String
    }

    private struct SaveReceipt: Codable {
        let writerPID: Int32
        let photoSHA256: String
        let sceneSHA256: String
        let version: Int
        let depthDimensions: SIMD2<Int>
        let originalDepthSHA256: String
        let wrongDepthSHA256: String
        let repairedDepthSHA256: String
        let registeredScale: Float
        let sampledCubeDepth: Float
        let sampledWallDepth: Float
        let paintedDepthCells: Int
        let repairedDepthCells: Int
        let pixelsRestoredPerMode: Int
        let baseline: RenderReceipt
        let wrong: RenderReceipt
        let repaired: RenderReceipt
    }

    private struct ReopenReceipt: Encodable {
        let readerPID: Int32
        let writerPID: Int32
        let photoSHA256: String
        let sceneSHA256: String
        let depthSHA256: String
        let registeredScale: Float
        let renders: RenderReceipt
    }

    private struct Frames {
        let preview: RGBAImage
        let still: RGBAImage
        let depth: PhotoDepthSnapshot

        @MainActor var receipt: RenderReceipt {
            RenderReceipt(previewRGBA: PhotoDepthEditCheck.digest(Data(preview.bytes)),
                          stillRGBA: PhotoDepthEditCheck.digest(Data(still.bytes)))
        }
    }

    static func save(photoURL: URL, sceneFile: URL, output: URL) async throws {
        try OffscreenCheck.require(photoURL.standardizedFileURL.resolvingSymlinksInPath() !=
                                   sceneFile.standardizedFileURL.resolvingSymlinksInPath(),
                                   "the project output is separate from the source photo")
        let hash = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(hash == photoSHA256, "use the original D84 iPhone 15 IMG_1277.HEIC")
        let photography = PhotoBackground()
        try await photography.load(from: photoURL, camera: fixedCamera)
        let photo = try OffscreenCheck.value(photography.photo, "import the D84 photograph")
        let original = try OffscreenCheck.value(photo.depth, "read the original relative depth map")
        try OffscreenCheck.require(photo.orientation == .up && photo.auxiliaryKind == .disparity &&
                                   photo.color.width == 3024 && photo.color.height == 4032 &&
                                   original.width == 576 && original.height == 768 && photography.needsDepthScale,
                                   "retain the oriented D84 picture and embedded disparity")
        try OffscreenCheck.require(photography.selectReference(at: anchor) && photography.alignDepth(referenceMetres: 1),
                                   "align the embedded depth using the D84 blue-face anchor")
        let scale = try OffscreenCheck.value(photography.depthScale, "the registered relative-depth scale")
        let scene = try await makeScene(original)
        photography.setPhotorealistic(true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let source = try RGBAImage(photo.color, width: width, height: height)
        let nearColor = source[pixel(cubeSample)], farColor = source[pixel(wallSample)]
        try OffscreenCheck.require(Int(nearColor.z) > Int(nearColor.x) + 30 && farColor.y > 70 &&
                                   abs(Int(farColor.x) - Int(farColor.z)) < 35,
                                   "the two depth samples come from the actual blue cube and gray wall")
        let baseline = try await render(scene, photography: photography, stage: "original", output: output)
        let wallDepth = try sampledDepth(photography, at: wallSample)
        let cubeDepth = try sampledDepth(photography, at: cubeSample)
        let anchorDepth = try sampledDepth(photography, at: anchor)
        try OffscreenCheck.require(cubeDepth * scale < 1.15 && wallDepth * scale > 1.41 &&
                                   !photography.canUndoDepthStroke, "the original surfaces straddle the virtual box")

        try OffscreenCheck.require(photography.beginDepthStroke(.paint(value: wallDepth, radius: radius), at: strokeStart),
                                   "begin the intentionally incorrect stroke")
        photography.moveDepthStroke(to: strokeEnd)
        let wrong = try depthSnapshot(photography)
        let affected = try changedCells(original, wrong.map)
        let targetWrong = try sampledDepth(photography, at: strokeEnd)
        let untouchedCube = try sampledDepth(photography, at: cubeSample)
        let untouchedWall = try sampledDepth(photography, at: wallSample)
        let untouchedAnchor = try sampledDepth(photography, at: anchor)
        try OffscreenCheck.require(targetWrong == wallDepth && untouchedCube == cubeDepth && untouchedWall == wallDepth &&
                                   untouchedAnchor == anchorDepth && wrong.scale == scale && photography.canUndoDepthStroke &&
                                   !affected.isEmpty && affected.allSatisfy { isLocal($0, in: original) },
                                   "a normal brush stroke applies the wrong far depth only within the cube patch")
        let wrongFrames = try await render(scene, photography: photography, stage: "wrong", output: output)
        photography.finishDepthStroke()
        try exportDepthOverlay(wrong.map, original: original, stage: "wrong", output: output)

        // Sample the nearby untouched cube after the wrong edit, as a user would in the repair tool.
        try stroke(.paint(value: untouchedCube, radius: radius), in: photography)
        let repaired = try depthSnapshot(photography)
        let repairedCells = try changedCells(original, repaired.map)
        let targetRepaired = try sampledDepth(photography, at: strokeEnd)
        try OffscreenCheck.require(targetRepaired == untouchedCube && !repairedCells.isEmpty &&
                                   repairedCells.allSatisfy(affected.contains) && repaired.scale == scale,
                                   "the sampled repair changes only the painted patch in the stored map")
        let repairedFrames = try await render(scene, photography: photography, stage: "repaired", output: output)
        try exportDepthOverlay(repaired.map, original: original, stage: "repaired", output: output)
        try OffscreenCheck.require(depthDigest(wrongFrames.depth.map) == depthDigest(wrong.map) &&
                                   depthDigest(wrongFrames.depth.map) != depthDigest(repairedFrames.depth.map),
                                   "an already rendered frame keeps its wrong depth snapshot after the repair")
        let previewPixels = try checkPixels(source: source, depth: original, affected: affected,
                                            baseline: baseline.preview, wrong: wrongFrames.preview, repaired: repairedFrames.preview)
        let stillPixels = try checkPixels(source: source, depth: original, affected: affected,
                                          baseline: baseline.still, wrong: wrongFrames.still, repaired: repairedFrames.still)
        try OffscreenCheck.require(previewPixels == stillPixels, "both render modes restore the same foreground pixels")

        let wrongHash = depthDigest(wrong.map), repairedHash = depthDigest(repaired.map)
        photography.undoDepthStroke()
        let undone = try depthSnapshot(photography)
        try OffscreenCheck.require(depthDigest(undone.map) == wrongHash, "undo reinstates the previous incorrect stroke")
        try stroke(.paint(value: untouchedCube, radius: radius), in: photography)
        let repainted = try depthSnapshot(photography)
        try OffscreenCheck.require(depthDigest(repainted.map) == repairedHash, "reapplying the sampled stroke restores the repaired map")
        try stroke(.restore(radius: radius), in: photography)
        let restored = try depthSnapshot(photography)
        let originalHash = depthDigest(original)
        try OffscreenCheck.require(depthDigest(restored.map) == originalHash, "the restore brush recovers exact embedded depth values")
        let uneditedProject = try scene.makeProjectDocument(photography: photography)
        try uneditedProject.validate()
        try OffscreenCheck.require(uneditedProject.version == 2 && uneditedProject.photography?.depthEdits == nil,
                                   "a project with no remaining corrections uses the previous format")
        photography.undoDepthStroke()
        let undoRestore = try depthSnapshot(photography)
        let sourceAfterEdits = try OffscreenCheck.value(photography.photo?.depth, "retain the embedded depth after edits")
        try OffscreenCheck.require(depthDigest(undoRestore.map) == repairedHash && depthDigest(sourceAfterEdits) == originalHash,
                                   "undo restore reinstates the repair and leaves the embedded map intact")

        let document = try scene.makeProjectDocument(photography: photography)
        let savedPhoto = try OffscreenCheck.value(document.photography, "the project stores its original photo reference")
        let savedEdits = try OffscreenCheck.value(savedPhoto.depthEdits, "the project stores the local correction")
        let resolvedPhoto = try savedPhoto.resource.resolve().standardizedFileURL.resolvingSymlinksInPath()
        try OffscreenCheck.require(document.version > 1 && document.checkpoint != nil && savedPhoto.resource.sha256 == hash &&
                                   savedEdits.width == original.width && savedEdits.height == original.height &&
                                   savedEdits.runs.reduce(0) { $0 + $1.count } == repairedCells.count &&
                                   resolvedPhoto == photoURL.standardizedFileURL.resolvingSymlinksInPath(),
                                   "save the sparse correction with the versioned project checkpoint and original D84 bookmark and hash")
        try document.write(to: sceneFile)
        let sceneHash = try digest(Data(contentsOf: sceneFile))
        let hashAfterSave = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(hashAfterSave == hash, "the editing and saving pass keeps the source HEIC byte-identical")
        let receipt = SaveReceipt(writerPID: ProcessInfo.processInfo.processIdentifier, photoSHA256: hash,
                                  sceneSHA256: sceneHash, version: document.version,
                                  depthDimensions: [original.width, original.height], originalDepthSHA256: originalHash,
                                  wrongDepthSHA256: wrongHash, repairedDepthSHA256: repairedHash, registeredScale: scale,
                                  sampledCubeDepth: cubeDepth, sampledWallDepth: wallDepth, paintedDepthCells: affected.count,
                                  repairedDepthCells: repairedCells.count, pixelsRestoredPerMode: previewPixels,
                                  baseline: baseline.receipt, wrong: wrongFrames.receipt, repaired: repairedFrames.receipt)
        try write(receipt, to: output.appendingPathComponent("depth-edit-save.json"))
        print("D84 repaired \(previewPixels) foreground pixels in each render mode using \(cubeDepth) sampled from the blue cube")
    }

    static func runEditorHistory(photoURL: URL) async throws {
        let hash = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(hash == photoSHA256, "use the original D84 iPhone 15 IMG_1277.HEIC")
        let photography = PhotoBackground()
        try await photography.load(from: photoURL, camera: fixedCamera)
        let source = try OffscreenCheck.value(photography.photo?.depth, "read the real D84 depth map")
        try OffscreenCheck.require(photography.selectReference(at: anchor) && photography.alignDepth(referenceMetres: 1),
                                   "register the D84 cube face for editing")
        let scene = try await makeScene(source)
        let wall = try sampledDepth(photography, at: wallSample)
        let cube = try sampledDepth(photography, at: cubeSample)
        try stroke(.paint(value: wall, radius: radius), in: photography)
        try stroke(.paint(value: cube, radius: radius), in: photography)
        let repaired = try depthSnapshot(photography)
        try OffscreenCheck.require(depthDigest(repaired.map) != depthDigest(source), "start with an edited D84 map")
        try await checkEditorHistory(scene: scene, photography: photography, startingDepth: depthDigest(repaired.map))
    }

    private static func checkEditorHistory(scene: SceneState, photography: PhotoBackground, startingDepth: String) async throws {
        scene.installActionHistory(photography: photography, panels: WorkspacePanelActions())
        let history = try OffscreenCheck.value(scene.sceneHistory, "install the D84 workspace timeline")
        let id = photography.photoSourceRevision
        let points: [SIMD2<Float>] = [[0.38, 0.68], [0.44, 0.68], [0.44, 0.74], [0.38, 0.74]]
        let selection = try OffscreenCheck.value(PhotoDepthSelection(points: points), "select the blue face")
        let first = PhotoDepthToolSession.Sample(point: cubeSample, value: try sampledDepth(photography, at: cubeSample))
        let second = PhotoDepthToolSession.Sample(point: wallSample, value: try sampledDepth(photography, at: wallSample))
        func edit(_ title: String, _ action: (inout PhotoDepthToolSession) -> Void) {
            photography.editDepthTools(in: scene, photoID: id, action: title, action)
        }
        func currentDepth() throws -> String { try depthDigest(depthSnapshot(photography).map) }

        scene.edit("编辑深度") { photography.depthTools.isEditing = true }
        edit("开始绘制深度选区") { $0.draftVertices = [] }
        for point in points { edit("添加深度选区顶点") { $0.draftVertices?.append(point) } }
        let draftRow = history.cursor
        let draft = photography.depthTools
        edit("完成深度选区") { $0.selection = selection; $0.draftVertices = nil }
        edit("选择深度工具") { $0.tool = .gradient }
        edit("选取深度渐变起点") { $0.gradientStart = first }
        edit("选取深度渐变终点") { $0.gradientEnd = second }
        edit("调整深度笔刷边缘柔化") { $0.edgeSoftness = 25 }
        let ready = photography.depthTools
        let before = history.rows.count
        let applied = photography.applySelectedDepthGradient(in: scene, photoID: id)
        let paintedDepth = try currentDepth()
        let painted = photography.depthTools
        try OffscreenCheck.require(applied && history.rows.count == before + 1 && paintedDepth != startingDepth &&
                                   painted.gradientStart == nil && painted.gradientEnd == nil,
                                   "one gradient action changes the D84 samples and consumes both editor anchors")
        try await history.undo()
        let undoneDepth = try currentDepth()
        try OffscreenCheck.require(photography.depthTools == ready && undoneDepth == startingDepth,
                                   "undo restores the active selection, brush settings, two anchors and every D84 depth bit")
        try await history.redo()
        let redoneDepth = try currentDepth()
        try OffscreenCheck.require(photography.depthTools == painted && redoneDepth == paintedDepth,
                                   "redo restores the edited map and finished gradient tools together")
        try await history.jump(to: draftRow)
        let draftDepth = try currentDepth()
        try OffscreenCheck.require(photography.depthTools == draft && draftDepth == startingDepth,
                                   "jump directly to the unfinished blue-face selection on the same photograph")
        print("D84 editor history restored four draft vertices, both gradient anchors and exact depth samples.")
    }

    static func reopen(sceneFile: URL, output: URL) async throws {
        let saved = try JSONDecoder().decode(SaveReceipt.self, from: Data(contentsOf: output.appendingPathComponent("depth-edit-save.json")))
        let pid = ProcessInfo.processInfo.processIdentifier
        let sceneHash = try digest(Data(contentsOf: sceneFile))
        try OffscreenCheck.require(pid != saved.writerPID && sceneHash == saved.sceneSHA256,
                                   "reopen the same saved project in a separate process")
        let document = try SceneDocument.read(from: sceneFile)
        let photography = PhotoBackground()
        let scene = SceneState()
        let prepared = try await PhotoBackground.prepareDocumentPhotography(document.photography)
        try await scene.open(document)
        photography.applyDocumentPhotography(prepared, workspaceCamera: scene.editorCamera,
                                             configuration: document.checkpoint?.photoConfiguration)
        let roundTrip = try scene.makeProjectDocument(photography: photography)
        let snapshot = try depthSnapshot(photography)
        let original = try OffscreenCheck.value(photography.photo?.depth, "reopen the D84 embedded depth map")
        let anchorDepth = try sampledDepth(photography, at: anchor)
        let targetDepth = try sampledDepth(photography, at: strokeEnd)
        let mapHash = depthDigest(snapshot.map)
        try OffscreenCheck.require(document.version == saved.version && roundTrip == document && scene.isPaused &&
                                   scene.editorCamera == workspaceCamera && photography.camera == fixedCamera &&
                                   photography.showsPreview && photography.isPhotorealistic && !photography.canUndoDepthStroke &&
                                   snapshot.scale == saved.registeredScale &&
                                   SIMD2(snapshot.map.width, snapshot.map.height) == saved.depthDimensions &&
                                   depthDigest(original) == saved.originalDepthSHA256 && mapHash == saved.repairedDepthSHA256 &&
                                   targetDepth == saved.sampledCubeDepth && abs(anchorDepth * saved.registeredScale - 1) < 1e-6,
                                   "the standard project reopen restores a separate edited map, alignment, cameras and scene objects")
        let frames = try await render(scene, photography: photography, stage: "reopened", output: output)
        try OffscreenCheck.require(frames.receipt == saved.repaired && frames.receipt == saved.baseline && frames.receipt != saved.wrong,
                                   "both reopened renders match the repaired foreground and unchanged controls pixel for pixel")
        let resource = try OffscreenCheck.value(document.photography?.resource, "read the original source bookmark")
        let sourceHash = try await SceneDocument.Resource.fingerprint(of: resource.resolve())
        try OffscreenCheck.require(sourceHash == saved.photoSHA256 && sourceHash == photoSHA256,
                                   "the reopened source HEIC has its original SHA-256")
        let receipt = ReopenReceipt(readerPID: pid, writerPID: saved.writerPID, photoSHA256: sourceHash,
                                    sceneSHA256: sceneHash, depthSHA256: mapHash, registeredScale: saved.registeredScale,
                                    renders: frames.receipt)
        try write(receipt, to: output.appendingPathComponent("depth-edit-reopened.json"))
        print("D84 reopened with identical repaired depth and both repaired renders in process \(pid)")
    }

    private static func makeScene(_ depth: ScreenDepth) async throws -> SceneState {
        // Same D84 box and framing as the original real-photo occlusion check.
        let geometry = try PhotoCameraGeometry(camera: fixedCamera, intrinsics: depth.intrinsics, width: width, height: height)
        let ray = geometry.direction(for: SIMD2(0.40, 0.605) * geometry.dimensions)
        let position = geometry.eye + ray * (1.28 / simd_dot(ray, geometry.forward))
        let size = SIMD2(0.30, 0.37) * geometry.dimensions / geometry.focal * 1.28
        let box = SceneDocument.Object(id: UUID(), kind: .box, name: "Depth witness box", position: SIMD3<Float>(position),
                                       rotationDegrees: .zero, size: [Float(size.x), Float(size.y), 0.16], fixed: true,
                                       isPhotographySet: false, resource: nil)
        let seed = SceneDocument(objects: [box], selectedID: box.id, isPaused: true, camera: SceneDocument.Camera(workspaceCamera))
        let scene = SceneState()
        try await scene.open(seed)
        return scene
    }

    private static func stroke(_ brush: PhotoDepthBrush, in photography: PhotoBackground) throws {
        try OffscreenCheck.require(photography.beginDepthStroke(brush, at: strokeStart), "begin a local depth brush stroke")
        photography.moveDepthStroke(to: strokeEnd)
        photography.finishDepthStroke()
    }

    private static func sampledDepth(_ photography: PhotoBackground, at point: SIMD2<Float>) throws -> Float {
        try OffscreenCheck.value(photography.sampleEditedDepth(at: point), "sample a valid depth at \(point)")
    }

    private static func depthSnapshot(_ photography: PhotoBackground) throws -> PhotoDepthSnapshot {
        try OffscreenCheck.value(photography.compositingDepth, "use the current compositing depth map")
    }

    private static func render(_ scene: SceneState, photography: PhotoBackground, stage: String, output: URL) async throws -> Frames {
        let preview = try await photography.render(objects: scene.objects, longestEdge: height, mode: .preview,
                                                   workspaceCamera: scene.editorCamera)
        let still = try await photography.render(objects: scene.objects, longestEdge: height, mode: photography.renderMode,
                                                 workspaceCamera: scene.editorCamera)
        let depth = try depthSnapshot(photography)
        let previewDepth = try OffscreenCheck.value(preview.photoDepth, "the preview retains its render-time depth")
        let stillDepth = try OffscreenCheck.value(still.photoDepth, "the still retains its render-time depth")
        let mapHash = depthDigest(depth.map)
        let sampleX = Int(strokeEnd.x * Float(width))
        let sampleY = Int(strokeEnd.y * Float(height))
        let metricDepth = depth.cameraDepth(x: sampleX, y: sampleY, width: width, height: height)
        try OffscreenCheck.require(preview.incompleteModels.isEmpty && still.incompleteModels.isEmpty &&
                                   preview.image.width == width && preview.image.height == height &&
                                   still.image.width == width && still.image.height == height,
                                   "both modes render every object in the full oriented D84 frame")
        try OffscreenCheck.require(previewDepth.scale == depth.scale && stillDepth.scale == depth.scale &&
                                   depthDigest(previewDepth.map) == mapHash && depthDigest(stillDepth.map) == mapHash &&
                                   metricDepth != nil &&
                                   previewDepth.cameraDepth(x: sampleX, y: sampleY, width: width, height: height) == metricDepth &&
                                   stillDepth.cameraDepth(x: sampleX, y: sampleY, width: width, height: height) == metricDepth,
                                   "both frames retain the current compositing map and scale")
        try PhotoExportSnapshot(frame: preview).writePNG(to: output.appendingPathComponent("\(stage)-preview.png"))
        try PhotoExportSnapshot(frame: still).writePNG(to: output.appendingPathComponent("\(stage)-still.png"))
        return try Frames(preview: RGBAImage(preview.image), still: RGBAImage(still.image), depth: previewDepth)
    }

    private static func exportDepthOverlay(_ depth: ScreenDepth, original: ScreenDepth, stage: String, output: URL) throws {
        let image = try OffscreenCheck.value(depth.depthOverlay(reference: original), "render the depth editor overlay")
        let frame = PhotoBackground.Frame(image: image, depth: nil, captureMetadata: nil, sdrImage: image,
                                          hdrEnabled: false, sourceURL: nil, sourceResource: nil,
                                          mode: .preview, incompleteModels: [], transmission: nil, photoDepth: nil)
        try PhotoExportSnapshot(frame: frame).writePNG(to: output.appendingPathComponent("\(stage)-depth-overlay.png"))
    }

    private static func checkPixels(source: RGBAImage, depth: ScreenDepth, affected: Set<Int>,
                                    baseline: RGBAImage, wrong: RGBAImage, repaired: RGBAImage) throws -> Int {
        let wall = pixel(wallSample), neighboringCube = pixel(cubeSample)
        try OffscreenCheck.require(baseline[wall] != source[wall] && wrong[wall] == baseline[wall] &&
                                   baseline[neighboringCube] == source[neighboringCube] &&
                                   wrong[neighboringCube] == source[neighboringCube] && repaired.bytes == baseline.bytes,
                                   "preserve the unpainted gray-wall box and blue-cube occlusion across the full frame")
        var restored = 0
        for y in 0..<height {
            let depthRow = (2 * y + 1) * depth.height / (2 * height)
            for x in 0..<width {
                let depthColumn = (2 * x + 1) * depth.width / (2 * width)
                let target = y * width + x
                if affected.contains(depthRow * depth.width + depthColumn) {
                    try OffscreenCheck.require(baseline[target] == source[target] && wrong[target] != source[target] &&
                                               repaired[target] == source[target],
                                               "foreground pixels independently reveal the wrong stroke and its sampled repair")
                    restored += 1
                } else {
                    try OffscreenCheck.require(wrong[target] == baseline[target], "the wrong stroke changes only its projected footprint")
                }
            }
        }
        try OffscreenCheck.require(restored > 100, "verify a visible patch of over 100 repaired foreground pixels")
        return restored
    }

    private static func pixel(_ point: SIMD2<Float>) -> Int {
        Int(point.y * Float(height)) * width + Int(point.x * Float(width))
    }

    private static func changedCells(_ original: ScreenDepth, _ edited: ScreenDepth) throws -> Set<Int> {
        try OffscreenCheck.require(original.width == edited.width && original.height == edited.height &&
                                   original.values.count == edited.values.count, "edits retain the oriented depth raster dimensions")
        return Set(original.values.indices.filter { original.values[$0].bitPattern != edited.values[$0].bitPattern })
    }

    private static func isLocal(_ index: Int, in map: ScreenDepth) -> Bool {
        let x = (Float(index % map.width) + 0.5) / Float(map.width)
        let y = (Float(index / map.width) + 0.5) / Float(map.height)
        return (0.376...0.434).contains(x) && (0.685...0.715).contains(y)
    }

    private static func depthDigest(_ depth: ScreenDepth) -> String {
        depth.values.withUnsafeBytes { digest(Data($0)) }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func write<T: Encodable>(_ receipt: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: url, options: .atomic)
    }
}
