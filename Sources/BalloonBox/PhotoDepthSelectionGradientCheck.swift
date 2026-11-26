import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import simd

@MainActor
enum PhotoDepthSelectionGradientCheck {
    private static let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    private static let size = SIMD2(576, 768)
    private static let blue: [SIMD2<Float>] = [[0.251, 0.685], [0.353, 0.685], [0.353, 0.755], [0.251, 0.755]]
    private static let table: [SIMD2<Float>] = [[0.734, 0.778], [0.874, 0.778], [0.920, 0.926], [0.760, 0.926]]

    static func run(photoURL: URL, output: URL) async throws {
        let sha = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(sha == "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef", "original D84 photo")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let photo = PhotoBackground()
        try await photo.load(from: photoURL, camera: camera)
        let original = try OffscreenCheck.value(photo.photo?.depth, "D84 original depth")
        try OffscreenCheck.require(SIMD2(original.width, original.height) == size, "D84 auxiliary dimensions")
        let anchor: SIMD2<Float> = [0.40, 0.72]
        try OffscreenCheck.require(photo.selectReference(at: anchor) && photo.alignDepth(referenceMetres: 1), "align the cube face to one scene metre")
        let scale = try OffscreenCheck.value(photo.depthScale, "registered depth scale")
        let start = uv([426, 568]), end = uv([518, 737])
        let startDepth = try OffscreenCheck.value(original.value(at: start), "sample the far tabletop")
        let endDepth = try OffscreenCheck.value(original.value(at: end), "sample the near tabletop")
        var defect = PhotoDepthRefinementCheck.damagedMap(original, scale: scale)
        for index in defect.values.indices where contains(uv([index % size.x, index / size.x]), in: table) {
            defect.replaceSample(at: index, with: startDepth)
        }
        let reference = try OffscreenCheck.value(photo.makeDocumentPhotography(), "D84 photo reference")
        let fixture = SceneDocument.Photography(resource: reference.resource, camera: reference.camera, referencePoint: anchor,
            registeredScale: scale, showsPreview: true, isPhotorealistic: true,
            depthEdits: try OffscreenCheck.value(PhotoDepthEdits(source: original, edited: defect), "save both prepared defects"))
        photo.applyDocumentPhotography(try await PhotoBackground.prepareDocumentPhotography(fixture), workspaceCamera: camera)
        let before = try map(photo)
        let target = try OffscreenCheck.value(photo.sampleEditedDepth(at: [0.306, 0.748]), "sample the undamaged blue face")
        let blueSelection = try OffscreenCheck.value(PhotoDepthSelection(points: blue), "blue face selection")
        try OffscreenCheck.require(photo.beginDepthStroke(.paint(value: target, radius: 0.028), at: [0.306, 0.72],
            selection: blueSelection, edge: PhotoDepthBrushEdge(softness: 0.35, preservesGradient: true)), "begin the clipped repair")
        photo.moveDepthStroke(to: [0.223, 0.72])
        photo.finishDepthStroke()
        let brushed = try map(photo)
        let brushCount = try changed(from: before, to: brushed, within: blue)

        let tableSelection = try OffscreenCheck.value(PhotoDepthSelection(points: table), "tabletop selection")
        let gradient = try OffscreenCheck.value(PhotoDepthGradient(start: start, startDepth: startDepth, end: end, endDepth: endDepth), "two-point tabletop gradient")
        try OffscreenCheck.require(photo.fillDepthGradient(gradient, selection: tableSelection), "apply the gradient after the brush")
        let repaired = try map(photo)
        let gradientCount = try changed(from: brushed, to: repaired, within: table)
        try OffscreenCheck.require(brushCount > 1000 && gradientCount > 8000, "both operations changed their own region")
        photo.undoDepthStroke()
        let undone = try map(photo)
        try OffscreenCheck.require(sameDepth(undone.values, brushed.values) && photo.canUndoDepthStroke,
                                   "one undo restores the brush without reverting it")
        try OffscreenCheck.require(photo.fillDepthGradient(gradient, selection: tableSelection), "restore the gradient before saving")

        let boxes = try [PhotoDepthRefinementCheck.makeBox(original), PhotoDepthGradientCheck.makeBox(original)]
        let objects = boxes.map {
            SceneDocument.Object(id: $0.id, kind: .box, name: $0.name, position: $0.position, rotationDegrees: .zero,
                                 size: $0.size, fixed: true, isPhotographySet: false, resource: nil)
        }
        let scene = SceneState()
        try await scene.open(SceneDocument(objects: objects, selectedID: nil, isPaused: true, camera: .init(camera)))
        let frame = try await photo.render(objects: scene.objects, longestEdge: size.y, mode: photo.renderMode)
        let depth = try OffscreenCheck.value(frame.depth, "combined visible camera depth")
        let projectURL = output.appendingPathComponent("selection-gradient.balloonbox.json")
        try scene.makeProjectDocument(photography: photo).write(to: projectURL)
        let saved = try SceneDocument.read(from: projectURL)
        let reopened = SceneState()
        try await reopened.open(saved)
        let restored = PhotoBackground()
        restored.applyDocumentPhotography(try await PhotoBackground.prepareDocumentPhotography(saved.photography),
            workspaceCamera: reopened.editorCamera, configuration: saved.checkpoint?.photoConfiguration)
        let restoredMap = try map(restored)
        let resumedFrame = try await restored.render(objects: reopened.objects, longestEdge: size.y, mode: restored.renderMode)
        let resumedDepth = try OffscreenCheck.value(resumedFrame.depth, "restored visible camera depth")
        let linear = try LinearPhotoImage(frame.image)
        let resumedColor = try LinearPhotoImage(resumedFrame.image)
        try OffscreenCheck.require(saved.version == 5 && sameDepth(restoredMap.values, repaired.values) &&
            sameDepth(depth.metres, resumedDepth.metres) && linear == resumedColor,
            "version 5 retains both edits and renders identical HDR color and visible depths")

        let heic = output.appendingPathComponent("selection-gradient.heic")
        try PhotoExportSnapshot(frame: resumedFrame).writeHDRHEIC(to: heic, includeCaptureMetadata: false)
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(heic as CFURL, nil), "open the exported HEIC")
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let hdr = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let primary = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, hdr), "decode the HEIC primary")
        let aux = try OffscreenCheck.value(try PhotoDepthExportCheck.DecodedMap(source, index: index,
            types: [kCGImageAuxiliaryDataTypeDisparity]), "decode the same HEIC's auxiliary disparity")
        try OffscreenCheck.require(primary.bitsPerComponent == 10 && primary.colorSpace?.name == CGColorSpace.itur_2100_PQ &&
            SIMD2(primary.width, primary.height) == size && SIMD2(aux.width, aux.height) == size && aux.accuracy == .relative,
            "one 10-bit PQ HEIC with matching registered relative disparity")
        let decodedColor = try LinearPhotoImage(primary)
        let highlights = stride(from: 0, to: size.x * size.y, by: 59).reduce(Float(0)) {
            max($0, simd_dot(decodedColor[$1], [0.228975, 0.691739, 0.079287, 0]))
        }
        try OffscreenCheck.require(highlights > 1.05, "export retains a highlight above SDR white")
        let witnesses: [(String, SIMD2<Float>, Float)] = [
            ("selectedBluePhoto", [0.289, 0.72], 1.047), ("unselectedBlueVirtualBox", [0.229, 0.72], 1.20),
            ("gradientNearTable", uv([495, 690]), 0.978), ("gradientFarVirtualBox", uv([450, 615]), 1.075),
            ("unselectedTable", uv([397, 671]), 1.022),
        ]
        var depths: [String: [Float]] = [:]
        for (name, point, expected) in witnesses {
            let pixel = aux.index(SIMD2<Double>(point))
            let visible = resumedDepth.metres[pixel], exported = aux.values[pixel]
            try OffscreenCheck.require(abs(visible - expected) < 0.035 && abs(visible - exported) < 0.025,
                "\(name) shows expected depth \(expected), scene \(visible), HEIC \(exported)")
            depths[name] = [visible, exported]
        }
        let finalSHA = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(finalSHA == sha, "edit and export preserve the D84 original")
        let result: [String: Any] = ["sourceSHA256": sha, "projectVersion": saved.version,
            "brushedSamples": brushCount, "gradientSamples": gradientCount, "outsideSelectionChanges": 0,
            "undoRetainsBrush": true, "reopenedHDRAndVisibleDepthIdentical": true, "HEICColorSpace": "Rec. 2100 PQ 10-bit",
            "sampledHEICPeakLuminance": highlights, "sceneAndHEICDepths": depths]
        let report = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try report.write(to: output.appendingPathComponent("selection-gradient.json"), options: .atomic)
        print("Selected brush \(brushCount), gradient \(gradientCount); five visible depths confirmed in one reopened HDR HEIC")
    }

    private static func uv(_ pixel: SIMD2<Int>) -> SIMD2<Float> {
        (SIMD2<Float>(pixel) + 0.5) / SIMD2<Float>(size)
    }

    private static func contains(_ point: SIMD2<Float>, in polygon: [SIMD2<Float>]) -> Bool {
        polygon.indices.allSatisfy { index in
            let edge = polygon[(index + 1) % polygon.count] - polygon[index]
            let offset = point - polygon[index]
            return edge.x * offset.y - edge.y * offset.x >= -0.000001
        }
    }

    private static func changed(from before: ScreenDepth, to after: ScreenDepth, within polygon: [SIMD2<Float>]) throws -> Int {
        var count = 0
        for index in before.values.indices where before.values[index].bitPattern != after.values[index].bitPattern {
            try OffscreenCheck.require(contains(uv([index % size.x, index / size.x]), in: polygon), "sample changed outside its active polygon")
            count += 1
        }
        return count
    }

    private static func map(_ photo: PhotoBackground) throws -> ScreenDepth {
        try OffscreenCheck.value(photo.compositingDepth?.map, "active photo depth map")
    }

    private static func sameDepth(_ first: [Float], _ second: [Float]) -> Bool {
        first.count == second.count && zip(first, second).allSatisfy { $0.bitPattern == $1.bitPattern }
    }
}
