import CoreGraphics
import Foundation
import ImageIO
import simd

enum D84MembraneDepthCheck {
    private static let sourceHash = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let sampledWidth = 216
    private static let sampledHeight = 288
    private static let sourceRow = 182
    private static let sourceColumns = 107...109
    private static let centerPixel = 1
    private static let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    // The middle ray is exactly normal to both faces. The neighboring rays are off axis.
    private static let intrinsics = PhotoIntrinsics(focal: [5, 15], center: [0.5, 0.5])
    private static let filmID = UUID()
    private static let propID = UUID()
    private static let frontDepth = 1.0
    private static let wallThickness = 0.004

    private struct Frame {
        let pixels: [SIMD4<Float>]
        let rays: [Int: PhotoRayEvidence]
        let visible: [Float]?

        var center: SIMD4<Float> { pixels[D84MembraneDepthCheck.centerPixel] }
        var ray: PhotoRayEvidence? { rays[D84MembraneDepthCheck.centerPixel] }
    }

    private static func box(id: UUID, front: Double, thickness: Double, color: SIMD4<UInt8>) -> PhotoObject {
        PhotoObject(mesh: .unitBox, position: [0, 1, Float(Double(camera.eye.z) - front - thickness / 2)],
                    size: [0.6, 0.6, Float(thickness)], orientation: workspaceOrientation(.zero),
                    color: color, objectID: id)
    }

    private static func render(_ photo: FixedCameraPhoto, _ objects: [PhotoObject],
                               material: PhotoMembraneMaterial? = nil, scale: Float? = nil,
                               quality: PhotoPreviewQuality = .fast) async throws -> Frame {
        let membranes = material.map { [filmID: $0] } ?? [:]
        let (image, evidence, depth) = try await renderPhotoTransmission(
            objects, membranes: membranes, camera: camera, photo: photo, depthScale: scale,
            width: sourceColumns.count, height: 1, captureEvidence: true, lighting: nil,
            captureDepth: true, intrinsics: intrinsics, editingQuality: quality)
        return Frame(pixels: (0..<image.width).map { image[$0] }, rays: evidence?.rays ?? [:], visible: depth?.metres)
    }

    private static func bitsEqual(_ first: [SIMD4<Float>], _ second: [SIMD4<Float>]) -> Bool {
        first.count == second.count && zip(first, second).allSatisfy { pair in
            pair.0.indices.allSatisfy { pair.0[$0].bitPattern == pair.1[$0].bitPattern }
        }
    }

    private static func linearSRGB(_ pixel: SIMD4<Float>) -> SIMD3<Double> {
        SIMD3<Double>(LinearPhotoImage.toLinearSRGB([pixel.x, pixel.y, pixel.z]))
    }

    private static func components<T: SIMD>(_ value: T) -> [T.Scalar] {
        value.indices.map { value[$0] }
    }

    private static func luminance(_ pixel: SIMD4<Float>) -> Float {
        simd_dot(pixel, [0.228975, 0.691739, 0.079287, 0])
    }

    static func run(photoURL: URL, output: URL, modelURL: URL?) async throws {
        let sha = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(sha == sourceHash, "unchanged D84 iPhone 15 HEIC")
        let original = try FixedCameraPhoto.load(from: photoURL)
        try OffscreenCheck.require(original.color.width == 3024 && original.color.height == 4032 &&
                                   original.auxiliaryKind == .disparity, "native HDR primary and oriented disparity")
        let sourceDepth = try OffscreenCheck.value(original.depth, "D84 registered auxiliary depth")
        let sourceImage = try LinearPhotoImage(original.color, width: sampledWidth, height: sampledHeight)

        // Copy three original color/depth pairs from the known HDR highlight row. Reuse the
        // oriented map storage and put each retained sample at the lookup for its cropped pixel.
        var cropDepth = sourceDepth
        var cropColor = LinearPhotoImage(width: sourceColumns.count, height: 1)
        var blackColor = LinearPhotoImage(width: sourceColumns.count, height: 1)
        var rawDepths: [Float] = []
        let cropRow = cropDepth.height / 2
        for (pixel, column) in sourceColumns.enumerated() {
            let value = try OffscreenCheck.value(sourceDepth.value(x: column, y: sourceRow,
              colorWidth: sampledWidth, colorHeight: sampledHeight), "D84 highlight depth at \(column),\(sourceRow)")
            let cropColumn = (2 * pixel + 1) * cropDepth.width / (2 * sourceColumns.count)
            cropDepth.replaceSample(at: cropRow * cropDepth.width + cropColumn, with: value)
            rawDepths.append(value)
            cropColor[pixel] = sourceImage[sourceRow * sampledWidth + column]
            blackColor[pixel] = [0, 0, 0, 1]
        }
        let photo = FixedCameraPhoto(color: try cropColor.cgImage(), depth: cropDepth, auxiliaryKind: .disparity,
                                    orientation: .up, auxiliaryUnavailable: false)
        let black = FixedCameraPhoto(color: try blackColor.cgImage(), depth: cropDepth, auxiliaryKind: .disparity,
                                     orientation: .up, auxiliaryUnavailable: false)
        let film = box(id: filmID, front: frontDepth, thickness: wallThickness, color: [255, 255, 255, 255])
        let propFront = 1.10
        let prop = box(id: propID, front: propFront, thickness: 0.01, color: [30, 235, 72, 255])
        func scale(to depth: Double) -> Float { Float(depth) / rawDepths[centerPixel] }

        let nearScale = scale(to: 0.85)
        let insideScale = scale(to: frontDepth + wallThickness * 0.25)
        let rearScale = scale(to: 1.025)
        let farScale = scale(to: 1.25)
        let insideDepth = Double(rawDepths[centerPixel]) * Double(insideScale)
        let inWallDepths = rawDepths.map { Double($0) * Double(insideScale) }
        try OffscreenCheck.require(inWallDepths.allSatisfy { frontDepth < $0 && $0 < frontDepth + wallThickness },
                                   "measured D84 samples lie inside the analytic wall after alignment")

        let noFilm = try await render(photo, [], scale: nearScale)
        let frontPhoto = try await render(photo, [film, prop], material: .roundPink, scale: nearScale, quality: .standard)
        let clear = try await render(photo, [film], material: .clear, scale: farScale)
        let partial = try await render(photo, [film], material: .roundPink, scale: insideScale)
        let partialBlack = try await render(black, [film], material: .roundPink, scale: insideScale)
        let rearPhoto = try await render(photo, [film], material: .roundPink, scale: rearScale, quality: .standard)
        let hiddenProp = try await render(photo, [film, prop], material: .roundPink, scale: rearScale, quality: .standard)
        let farPhoto = try await render(photo, [film, prop], material: .roundPink, scale: farScale)
        let unlimited = try await render(photo, [film, prop], material: .roundPink)
        let opaqueBehind = try await render(photo, [prop], scale: rearScale)

        let coplanar = box(id: propID, front: frontDepth, thickness: wallThickness, color: [30, 235, 72, 255])
        let direct = try await render(photo, [coplanar], scale: farScale)
        let coplanarA = try await render(photo, [film, coplanar], material: .roundPink, scale: farScale)
        let coplanarB = try await render(photo, [coplanar, film], material: .roundPink, scale: farScale)

        // At normal incidence R=0.04. The part entering the wall carries (1-R)*(1-0.91).
        // Subtract the RGBA-half black control before comparing analytic absorption in linear sRGB.
        let length = insideDepth - frontDepth
        let reflection = 0.04
        let surface = (1 - reflection) * 0.91
        let entered = (1 - reflection) * (1 - 0.91)
        let extinction = SIMD3<Double>(85, 740, 490)
        let expectedWall = SIMD3(exp(-extinction.x * length), exp(-extinction.y * length), exp(-extinction.z * length))
        let expectedSlope = SIMD3<Double>(repeating: 1 - surface) + entered * (expectedWall - 1)
        let fullWall = SIMD3(exp(-extinction.x * wallThickness), exp(-extinction.y * wallThickness),
                            exp(-extinction.z * wallThickness))
        let expectedPropThroughput = (1 - reflection) * entered * fullWall
        let actualPropThroughput = farPhoto.ray?.terminalThroughput ?? .zero
        let input = linearSRGB(noFilm.center)
        let partialDelta = linearSRGB(partial.center) - linearSRGB(partialBlack.center)
        let observedSlope = partialDelta / input
        let residual = simd_reduce_max(simd_abs(observedSlope - expectedSlope))
        let nearDepths = rawDepths.map { $0 * nearScale }
        let croppedPixels = (0..<cropColor.width).map { cropColor[$0] }
        let checks: [String: Bool] = [
            "coplanarOpaqueStopsFilmInBothObjectOrders": bitsEqual(direct.pixels, coplanarA.pixels) &&
                bitsEqual(direct.pixels, coplanarB.pixels) && coplanarA.ray?.interfaces.count == 0 &&
                coplanarB.ray?.interfaces.count == 0 && coplanarA.ray?.terminalObject == propID &&
                coplanarB.ray?.terminalObject == propID,
            "realHDRInputAboveWhite": luminance(noFilm.center) > 1.05 && simd_reduce_min(simd_abs(input)) > 0.1
                && bitsEqual(noFilm.pixels, croppedPixels),
            "registeredForegroundRGBAAndDepthExactlyPreserved": bitsEqual(noFilm.pixels, frontPhoto.pixels)
                && frontPhoto.rays.isEmpty && frontPhoto.visible == nearDepths,
            "clearFilmPreservesHDRHighlight": luminance(clear.center) > 1.05 && bitsEqual(noFilm.pixels, clear.pixels)
                && clear.ray?.interfaces.count == 2,
            "primaryEndsInsideFilm": partial.ray?.interfaces.count == 1
                && abs((partial.ray?.membraneDistance ?? 0) - length) < 0.000002,
            "partialWallAbsorbsEachChannel": residual < 0.003
                && simd_reduce_max(observedSlope) < (1 - surface)
                && observedSlope.y < observedSlope.z && observedSlope.z < observedSlope.x,
            "registeredRearPhotoHidesOpaquePropWithoutFilm": bitsEqual(opaqueBehind.pixels, noFilm.pixels)
                && opaqueBehind.rays.isEmpty,
            "registeredRearPhotoHidesOpaquePropAfterRefraction": bitsEqual(hiddenProp.pixels, rearPhoto.pixels)
                && hiddenProp.rays.count == sourceColumns.count
                && hiddenProp.rays.values.allSatisfy { $0.interfaces.count == 2 && $0.terminalObject == nil },
            "farAndUnboundedKeepExistingPropTransmission": bitsEqual(farPhoto.pixels, unlimited.pixels)
                && farPhoto.rays.count == sourceColumns.count && unlimited.rays.count == sourceColumns.count
                && farPhoto.rays.values.allSatisfy { $0.interfaces.count == 2 && $0.terminalObject == propID }
                && unlimited.rays.values.allSatisfy { $0.interfaces.count == 2 && $0.terminalObject == propID }
                && farPhoto.ray?.terminalThroughput == unlimited.ray?.terminalThroughput
                && simd_reduce_max(simd_abs(actualPropThroughput - expectedPropThroughput)) < 0.00001
                && !bitsEqual(rearPhoto.pixels, unlimited.pixels),
        ]

        let finiteSlopes: [Any] = observedSlope.indices.map { i in
            if observedSlope[i].isFinite { return observedSlope[i] }
            return NSNull()
        }
        let receipt: [String: Any] = [
            "fixture": "D84 camera-Z over an analytic plane-parallel film; the Round P material coefficients are used on a box, with no asset or physics acceptance",
            "sourceSHA256": sha,
            "sourceDimensions": [original.color.width, original.color.height],
            "photoSampling": ["dimensions": [sampledWidth, sampledHeight], "row": sourceRow,
                              "columns": Array(sourceColumns), "highlightXY": [108, sourceRow]],
            "sourceAuxiliaryDimensions": [sourceDepth.width, sourceDepth.height],
            "sourceRawDepth": rawDepths,
            "alignmentScale": ["front": nearScale, "inside": insideScale, "rear": rearScale, "far": farScale],
            "fixtureCameraZMeters": ["filmFront": frontDepth, "filmBack": frontDepth + wallThickness,
                                     "propFront": propFront, "insidePlate": insideDepth],
            "standardFourSubpixelSamplesFor": ["foreground color and depth", "opaque prop behind registered photo"],
            "extendedLinearDisplayP3Half": ["noFilm": noFilm.pixels.map(components), "frontPhoto": frontPhoto.pixels.map(components),
                "clearFilm": clear.pixels.map(components), "partialPink": partial.pixels.map(components),
                "partialBlackControl": partialBlack.pixels.map(components), "rearNoProp": rearPhoto.pixels.map(components),
                "rearWithProp": hiddenProp.pixels.map(components), "farWithProp": farPhoto.pixels.map(components),
                "unboundedWithProp": unlimited.pixels.map(components)],
            "centerLuminance": ["noFilm": luminance(noFilm.center), "clearFilm": luminance(clear.center),
                                "partialPink": luminance(partial.center)],
            "partialFilmPathMeters": ["expected": length, "observed": partial.ray?.membraneDistance ?? 0],
            "partialExtendedLinearSRGB": ["inputRGB": components(input), "deltaRGB": components(partialDelta),
                 "wallTransmissionRGB": components(expectedWall), "expectedPhotoSlopeRGB": components(expectedSlope),
                 "observedPhotoSlopeRGB": finiteSlopes] as [String: Any],
            "centerInterfaceCount": ["front": frontPhoto.ray?.interfaces.count ?? 0, "inside": partial.ray?.interfaces.count ?? 0,
                                     "rear": hiddenProp.ray?.interfaces.count ?? 0, "far": farPhoto.ray?.interfaces.count ?? 0,
                                     "unbounded": unlimited.ray?.interfaces.count ?? 0],
            "centerPropThroughput": ["expectedRGB": components(expectedPropThroughput),
                                     "observedRGB": components(actualPropThroughput)],
            "centerPropTerminal": ["behindRegisteredPlate": hiddenProp.ray?.terminalObject == propID,
                                   "inFrontOfFarPlate": farPhoto.ray?.terminalObject == propID,
                                   "withoutDepthCutoff": unlimited.ray?.terminalObject == propID],
            "checks": checks,
        ]
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let url = output.appendingPathComponent("d84-membrane-depth.json")
        let json = try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: url, options: .atomic)
        let failures = checks.filter { !$0.value }.keys.sorted()
        try OffscreenCheck.require(failures.isEmpty, "D84 membrane checks: \(failures.joined(separator: ", ")); receipt: \(url.path)")
        if let modelURL { try await checkImportedRoll(modelURL, photo: photo, black: black, output: output) }
        try await checkHEIC(photoURL, output: output)
        print("D84 membrane depth: \(checks.count) checks passed; \(url.path)")
    }

    @MainActor
    private static func checkHEIC(_ url: URL, output: URL) async throws {
        let photography = PhotoBackground()
        try await photography.load(from: url, camera: camera, applyCameraExif: false)
        let xy = SIMD2<Float>(108.5 / Float(sampledWidth), 182.5 / Float(sampledHeight))
        try OffscreenCheck.require(photography.selectReference(at: xy) && photography.alignDepth(referenceMetres: 0.85),
                                   "align D84 highlight ahead of the test wall")
        let wall = SceneObject(kind: .box, name: "Film slab", position: [0, 1, 1.998], size: [1.8, 1.8, 0.004])
        photography.setPhotorealistic(true)
        photography.setMembraneMaterial(.roundPink, for: wall.id)
        let frame = try await photography.render(objects: [wall], longestEdge: sampledHeight, mode: photography.renderMode)
        let original = try OffscreenCheck.value(photography.photo, "imported D84")
        let source = try LinearPhotoImage(original.color, width: sampledWidth, height: sampledHeight)
        let rendered = try LinearPhotoImage(frame.image)
        let index = sourceRow * sampledWidth + 108
        let master = rendered[index]
        let depth = try OffscreenCheck.value(frame.depth, "exportable visible depth")
        try OffscreenCheck.require(bitsEqual([source[index]], [master]) && luminance(master) > 1 &&
                                   frame.image.width == sampledWidth && frame.image.height == sampledHeight,
                                   "preserve the same real highlight in the product frame")
        let file = output.appendingPathComponent("d84-film.heic")
        try PhotoExportSnapshot(frame: frame).writeHDRHEIC(to: file, includeCaptureMetadata: true)
        let reader = try OffscreenCheck.value(CGImageSourceCreateWithURL(file as CFURL, nil), "reopen HEIC")
        let primary = CGImageSourceGetPrimaryImageIndex(reader)
        let hdr = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let encoded = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(reader, primary, hdr), "decode PQ")
        let decoded = try LinearPhotoImage(encoded)
        let map = try OffscreenCheck.value(try PhotoDepthExportCheck.DecodedMap(reader, index: primary), "read back disparity")
        let finalSourceSHA = try await SceneDocument.Resource.fingerprint(of: url)
        let props = CGImageSourceCopyPropertiesAtIndex(reader, primary, nil) as? [String: Any]
        let tiff = props?[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let model = tiff?["Model"] as? String
        let expectedModel = (frame.captureMetadata?.imageProperties[kCGImagePropertyTIFFDictionary as String] as? [String: Any])?["Model"] as? String
        let passed = finalSourceSHA == sourceHash && encoded.bitsPerComponent == 10 &&
            encoded.colorSpace?.name == CGColorSpace.itur_2100_PQ && luminance(decoded[index]) > 1 &&
            map.width == sampledWidth && map.height == sampledHeight &&
            abs(map.values[index] - depth.metres[index]) < 0.01 && expectedModel != nil && model == expectedModel
        let receipt: [String: Any] = ["passed": passed, "sourceSHA256AfterExport": finalSourceSHA,
            "encodedSHA256": try await SceneDocument.Resource.fingerprint(of: file),
            "size": [map.width, map.height], "bits": encoded.bitsPerComponent, "colorSpace": encoded.colorSpace?.name as String? ?? "",
            "sourceModel": expectedModel ?? "", "exportModel": model ?? "",
            "linearHighlightBeforeEncoding": components(master), "linearHighlightAfterDecoding": components(decoded[index]),
            "frameDepth": depth.metres[index], "decodedDepth": map.values[index]]
        try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted,.sortedKeys])
            .write(to: output.appendingPathComponent("heic-readback.json"), options: .atomic)
        try OffscreenCheck.require(passed, "preserve original D84, 10-bit PQ, visible disparity, camera metadata and HDR highlight")
    }

    @MainActor
    private static func checkImportedRoll(_ url: URL, photo: FixedCameraPhoto, black: FixedCameraPhoto,
                                          output: URL) async throws {
        let scene = SceneState()
        scene.isPaused = true
        let id = try await scene.importModel(from: url)
        scene.setPosition(.zero, for: id)
        let object = try OffscreenCheck.value(scene.selectedObject, "Round P import selected")
        let (objects, missing) = try PhotoBackground.photoObjects(for: [object], membraneSurfaces: [:])
        let mesh = try OffscreenCheck.value(objects.first, "real photographic mesh")
        let face = 113380   // First rolled face on the archived rear_true_roll witness.
        try OffscreenCheck.require(missing.isEmpty && objects.count == 1 && mesh.isOpaqueFace(face) &&
                                   !mesh.isOpaqueFace(65825), "identified real roll and wall")
        let corners = mesh.mesh.indices[3 * face ..< 3 * face + 3].map {
            mesh.position + mesh.orientation.act(mesh.mesh.positions[Int($0)] * mesh.size)
        }
        let target = (corners[0] + corners[1] + corners[2]) / 3
        let camera = WorkspaceCamera(focus: target, yaw: 0, tilt: 0, distance: 0.2)
        func shot(_ plate: FixedCameraPhoto) async throws -> (SIMD4<Float>, PhotoRayEvidence?) {
            let (image, rays, _) = try await renderPhotoTransmission(objects, membranes: [id: .roundPink],
                camera: camera, photo: plate, depthScale: nil, width: 3, height: 1, captureEvidence: true,
                lighting: nil, intrinsics: intrinsics, editingQuality: .fast)
            return (image[centerPixel], rays?.rays[centerPixel])
        }
        let (brightColor, brightRay) = try await shot(photo)
        let (blackColor, blackRay) = try await shot(black)
        let passed = brightRay?.terminalObject == id && blackRay?.terminalObject == id &&
            brightRay?.interfaces.count == 0 && blackRay?.interfaces.count == 0 &&
            brightRay?.terminalPoint.map { simd_distance($0, SIMD3<Double>(target)) < 0.000001 } == true &&
            bitsEqual([brightColor], [blackColor])
        let receipt: [String: Any] = ["passed": passed, "sourceFace": face, "target": components(target),
            "brightPlateResult": components(brightColor), "blackPlateResult": components(blackColor),
            "beforeStopInterfaces": brightRay?.interfaces.count ?? -1]
        try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("round-p-roll-stop.json"), options: .atomic)
        try OffscreenCheck.require(passed, "authored Round P roll terminates before the bright plate")
    }

}
