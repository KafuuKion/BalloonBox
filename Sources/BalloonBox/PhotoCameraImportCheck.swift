import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoCameraImportCheck {
    private static let sha = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    private static let box = SceneObject(kind: .box, name: "Framing witness", position: [0, 1, 1],
                                         size: [0.38, 0.42, 0.16])

    private static func properties(_ url: URL) throws -> [String: Any] {
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "open " + url.lastPathComponent)
        return try OffscreenCheck.value(CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil)
            as? [String: Any], "read primary image properties")
    }

    // Measure both dimensions of the projected box from actual rendered pixels.
    private static func checkFraming(_ photo: PhotoBackground, width: Int, height: Int,
                                     focalPixels: Double, label: String) async throws {
        let expected = SIMD2(0.38, 0.42) * (focalPixels / 1.92)
        for still in [false, true] {
            let mode: PhotoBackground.RenderMode = still ? .photorealistic(membranes: [:]) : .preview
            let plain = try await photo.render(objects: [], longestEdge: height, mode: mode)
            let placed = try await photo.render(objects: [box], longestEdge: height, mode: mode)
            try OffscreenCheck.require(placed.image.width == width && placed.image.height == height,
                                       "\(label) full oriented source aspect")
            let base = try LinearPhotoImage(plain.image), final = try LinearPhotoImage(placed.image)
            var minX = width, minY = height, maxX = -1, maxY = -1
            for y in 0..<height {
                for x in 0..<width {
                    let p = y * width + x
                    if simd_reduce_max(simd_abs(base[p] - final[p])) > 0.008 {
                        minX = min(minX, x); maxX = max(maxX, x)
                        minY = min(minY, y); maxY = max(maxY, y)
                    }
                }
            }
            let size = SIMD2(Double(maxX - minX + 1), Double(maxY - minY + 1))
            try OffscreenCheck.require(abs(size.x - expected.x) < 2.1 && abs(size.y - expected.y) < 2.1 &&
                abs(minX + maxX + 1 - width) <= 2 && abs(minY + maxY + 1 - height) <= 2,
                "\(label) \(mode.label): box \(size) pixels vs independent pinhole \(expected)")
            print("\(label) \(mode.label) \(width)x\(height), box \(Int(size.x))x\(Int(size.y)) px")
        }
    }

    private static func reopen(_ file: URL) async throws -> PhotoBackground {
        let scene = SceneState(), photo = PhotoBackground()
        let stored = try SceneDocument.read(from: file)
        let background = try await PhotoBackground.prepareDocumentPhotography(stored.photography)
        try await scene.open(stored)
        photo.applyDocumentPhotography(background, workspaceCamera: scene.editorCamera,
                                       configuration: stored.checkpoint?.photoConfiguration)
        return photo
    }

    private static func verifyHEICChoices(_ photo: PhotoBackground, output: URL) async throws {
        photo.setHDREnabled(false)
        let frame = try await photo.render(objects: [], longestEdge: 288)
        let snapshot = PhotoExportSnapshot(frame: frame)
        var first: LinearPhotoImage?
        for include in [true, false] {
            let url = output.appendingPathComponent("d84-exif-" + (include ? "on" : "off") + ".heic")
            try snapshot.writeHDRHEIC(to: url, includeCaptureMetadata: include)
            let exif = try properties(url)[kCGImagePropertyExifDictionary as String] as? [String: Any]
            let f = exif?["FocalLength"] as? NSNumber
            try OffscreenCheck.require(include ? abs((f?.doubleValue ?? 0) - 5.96) < 0.05 : f == nil,
                                       "capture EXIF choice is independent of import optics and HDR display")
            let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "read exported HEIC")
            let i = CGImageSourceGetPrimaryImageIndex(source)
            let opts = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
            let cg = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, i, opts), "decode HDR HEIC")
            let pixels = try LinearPhotoImage(cg)
            let peak = (0..<(pixels.width * pixels.height)).reduce(Float(0)) {
                max($0, simd_dot(pixels[$1], [0.228975, 0.691739, 0.079287, 0]))
            }
            try OffscreenCheck.require(peak > 1.02 && (first == nil || pixels == first), "same measured HDR pixels with either export option")
            first = pixels
        }
    }

    static func run(photoURL: URL, outputDirectory: URL) async throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let sourceSHA = try await SceneDocument.Resource.fingerprint(of: photoURL)
        let info = try properties(photoURL)[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let sourceF = try OffscreenCheck.value((info?["FocalLength"] as? NSNumber)?.doubleValue, "original focal length")
        let sourceN = try OffscreenCheck.value((info?["FNumber"] as? NSNumber)?.doubleValue, "original f-number")
        let sourceEq = try OffscreenCheck.value((info?["FocalLenIn35mmFilm"] as? NSNumber)?.doubleValue, "original 35 mm equivalent")
        try OffscreenCheck.require(sourceSHA == sha && abs(sourceF - 5.96) < 0.05 && abs(sourceN - 1.6) < 0.01,
                                   "original iPhone 15 D84 source and physical optics")
        let scene = SceneState()
        scene.isPaused = true
        scene.setViewCamera(camera)
        let photo = PhotoBackground()
        var before = CameraLensSettings()
        before.fNumber = 4
        before.focalLengthMM = 40
        before.focusDistanceMeters = 1.8
        photo.setLensSettings(before)
        var checkpointCount = 0
        var preAdjustmentIsInstalled = false
        try await photo.load(from: photoURL, camera: camera, beforeCameraAdjustment: {
            checkpointCount += 1
            preAdjustmentIsInstalled = photo.photo != nil && photo.camera == camera && photo.lensSettings == before
        })
        try OffscreenCheck.require(checkpointCount == 1 && preAdjustmentIsInstalled,
                                   "history checkpoints the installed original plate exactly once before optics change")
        let applied = photo.lensSettings
        try OffscreenCheck.require(abs(applied.focalLengthMM - sourceF) < 0.01 && abs(applied.fNumber - sourceN) < 0.01 &&
                                   applied.focusDistanceMeters == before.focusDistanceMeters,
                                   "default import applies real focal length and aperture, retaining manual focus")
        // AVDepthData gives 6165.5425 pixels on this oriented 3024x4032 original.
        let calibrated = 6165.5425 * 288.0 / 4032.0
        try OffscreenCheck.require(!photo.setEquivalentFocalLengthMM(85), "calibrated plate rejects a competing manual FOV")
        try await checkFraming(photo, width: 216, height: 288, focalPixels: calibrated, label: "D84 calibrated")
        var manual = applied
        manual.fNumber = 7.1
        manual.focusDistanceMeters = 1.37
        manual.relativeFocus = 0.71
        photo.setLensSettings(manual)
        var light = try OffscreenCheck.value(photo.photoLighting, "editable D84 lighting")
        light.keyExposure = 2.5
        photo.setPhotoLighting(light)
        photo.setPhotoLightingEnabled(true)
        photo.setHDREnabled(false)
        let saved = outputDirectory.appendingPathComponent("d84-adjusted.balloonbox.json")
        try scene.makeProjectDocument(photography: photo).write(to: saved)
        let restored = try await reopen(saved)
        try OffscreenCheck.require(restored.camera == photo.camera && restored.lensSettings == manual, "project reopens adjusted optics")
        try OffscreenCheck.require(restored.undoImportedCameraAdjustment() && !restored.undoImportedCameraAdjustment(),
                                   "reopened project exposes exactly one import adjustment")
        var expected = before
        expected.fNumber = manual.fNumber
        expected.focusDistanceMeters = manual.focusDistanceMeters
        expected.relativeFocus = manual.relativeFocus
        try OffscreenCheck.require(restored.lensSettings == expected && restored.camera == camera &&
                                   restored.photoLighting == photo.photoLighting && restored.usesPhotoLighting && !restored.isHDREnabled,
                                   "undo restores imported fields and preserves later aperture/focus/lighting/HDR edits")
        try OffscreenCheck.require(restored.redoImportedCameraAdjustment() && !restored.redoImportedCameraAdjustment() &&
                                   restored.lensSettings == manual && restored.camera == photo.camera,
                                   "redo independently restores only the imported fields")
        var refocused = restored.lensSettings
        refocused.focalLengthMM = 6
        refocused.isEnabled = true
        restored.setLensSettings(refocused)
        let physicalFile = outputDirectory.appendingPathComponent("d84-6mm.balloonbox.json")
        try scene.makeProjectDocument(photography: restored).write(to: physicalFile)
        let refocusedPhoto = try await reopen(physicalFile)
        let bokeh = try await refocusedPhoto.render(objects: [box], longestEdge: 288, mode: .photorealistic(membranes: [:]), captureEvidence: true)
        let hits = try OffscreenCheck.value(bokeh.transmission, "center rays from the saved 6mm lens").rays.filter { $0.value.terminalObject == box.id }.keys
        let columns = Set(hits.map { $0 % bokeh.image.width }), rows = Set(hits.map { $0 / bokeh.image.width })
        try OffscreenCheck.require(refocusedPhoto.lensSettings.focalLengthMM == 6 && refocusedPhoto.lensSettings.isEnabled &&
                                   refocusedPhoto.makeDocumentConfiguration().usesRecordedLensScale == true &&
                                   abs(Double(columns.count) - calibrated * 0.38 / 1.92) < 2 &&
                                   abs(Double(rows.count) - calibrated * 0.42 / 1.92) < 2,
                                   "manual 5.96 to 6mm depth-of-field change retains saved calibration for rays: \(columns.count)x\(rows.count)")
        print("D84 reopened manual 6mm depth of field: \(columns.count)x\(rows.count) calibrated central-ray coverage")
        let depthAndLens = try await reopen(saved)
        let anchor = SIMD2<Float>(0.40, 0.72)
        let raw = try OffscreenCheck.value(depthAndLens.sampleEditedDepth(at: anchor), "source reference depth")
        try OffscreenCheck.require(depthAndLens.beginDepthStroke(.paint(value: raw * 1.25, radius: 0.012), at: anchor),
                                   "paint the actual registration point")
        depthAndLens.finishDepthStroke()
        let corrected = try OffscreenCheck.value(depthAndLens.sampleEditedDepth(at: anchor), "edited reference depth")
        try OffscreenCheck.require(corrected != raw && depthAndLens.selectReference(at: anchor) &&
                                   depthAndLens.alignDepth(referenceMetres: 1), "align the corrected reference")
        let combined = outputDirectory.appendingPathComponent("d84-corrected-reference-and-camera.balloonbox.json")
        let combinedDocument = try scene.makeProjectDocument(photography: depthAndLens)
        try OffscreenCheck.require(combinedDocument.photography?.referenceDepth == corrected &&
                                   combinedDocument.checkpoint?.photoConfiguration?.importedCameraAdjustment != nil,
                                   "save corrected depth and the independent EXIF action in one project")
        try combinedDocument.write(to: combined)
        let reopenedBoth = try await reopen(combined)
        try OffscreenCheck.require(reopenedBoth.undoImportedCameraAdjustment() && reopenedBoth.reference?.depth == corrected &&
                                   reopenedBoth.sampleEditedDepth(at: anchor) == corrected &&
                                   reopenedBoth.depthScale == depthAndLens.depthScale && reopenedBoth.lensSettings.focalLengthMM == before.focalLengthMM,
                                   "camera undo after reopening keeps corrected depth and registered scale")
        print("Joint project reopened: corrected reference \(raw) -> \(corrected), retained scale \(reopenedBoth.depthScale ?? 0) after camera undo")
        let optOut = PhotoBackground()
        optOut.setLensSettings(before)
        try await optOut.load(from: photoURL, camera: camera, applyCameraExif: false)
        try OffscreenCheck.require(optOut.lensSettings == before && optOut.camera == camera && !optOut.undoImportedCameraAdjustment(),
                                   "explicit opt-out has no undo action")
        try await checkFraming(optOut, width: 216, height: 288, focalPixels: calibrated, label: "D84 opted out, calibrated")
        try await verifyHEICChoices(optOut, output: outputDirectory)
        print("D84 physical \(sourceF) mm, equivalent \(sourceEq) mm, f/\(sourceN). Adjusted/opt-out projections retain calibration.")
        try await checkFlat(scene: scene, output: outputDirectory, before: before)
    }

    private static func flat(_ output: URL, name: String, exif: [String: Any]?, mismatch: Bool = false) throws -> URL {
        var plate = RGBAImage(width: 240, height: 160)
        for y in 0..<160 {
            for x in 0..<240 {
                plate[y * 240 + x] = [UInt8(100 + y / 4), UInt8(160 + x / 8), 70, 255]
            }
        }
        let encoded = NSMutableData()
        let type: UTType = exif == nil ? .png : .jpeg
        let destination = try OffscreenCheck.value(CGImageDestinationCreateWithData(encoded, type.identifier as CFString, 1, nil),
                                                   "create a small flat source")
        let options: [String: Any] = exif.map { [kCGImagePropertyOrientation as String: 6,
                                                 kCGImagePropertyExifDictionary as String: $0] } ?? [:]
        CGImageDestinationAddImage(destination, try plate.cgImage(), options as CFDictionary)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "encode flat camera fixture")
        var bytes = encoded as Data
        if mismatch {
            // ImageIO corrects contradictory EXIF dimensions while encoding. Change only the TIFF
            // ExifImageWidth LONG entry in this freshly generated test JPEG, then independently reread it.
            let entry = Data([0xa0, 0x02, 0, 4, 0, 0, 0, 1, 0, 0, 0, 240])
            let match = try OffscreenCheck.value(bytes.range(of: entry), "the generated JPEG stores ExifImageWidth as a big-endian LONG")
            try OffscreenCheck.require(bytes.range(of: entry, in: match.upperBound..<bytes.endIndex) == nil, "unique EXIF dimension entry")
            bytes.replaceSubrange((match.upperBound - 4)..<match.upperBound, with: [0, 0, 3, 32])
        }
        let url = output.appendingPathComponent(name).appendingPathExtension(exif == nil ? "png" : "jpg")
        try bytes.write(to: url, options: .atomic)
        let props = try properties(url)
        if let exif {
            let read = try OffscreenCheck.value(props[kCGImagePropertyExifDictionary as String] as? [String: Any], "actual encoded EXIF")
            try OffscreenCheck.require((props[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue == 6 &&
                (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue == 240 &&
                (read["PixelXDimension"] as? NSNumber)?.intValue == (mismatch ? 800 : 240) &&
                (read["FocalLenIn35mmFilm"] as? NSNumber)?.intValue == exif["FocalLenIn35mmFilm"] as? Int,
                "rotated JPEG fixture dimensions and selected EXIF fields")
        }
        return url
    }

    private static func checkFlat(scene: SceneState, output: URL, before: CameraLensSettings) async throws {
        let telephoto = PhotoBackground()
        let teleURL = try flat(output, name: "optical-telephoto", exif: ["FocalLength": 539, "FocalLenIn35mmFilm": 3000])
        try await telephoto.load(from: teleURL, camera: camera)
        try OffscreenCheck.require(telephoto.camera.equivalentFocalLengthMM == 3000 && telephoto.lensSettings.focalLengthMM == 539,
                                   "a 3000mm-equivalent optical zoom remains distinct from its 539mm physical lens")
        let all: [String: Any] = ["FocalLength": 14, "FocalLenIn35mmFilm": 72, "FNumber": 2.8, "SubjectDistance": 2.35]
        let url = try flat(output, name: "rotated", exif: all)
        let photo = PhotoBackground()
        photo.setLensSettings(before)
        try await photo.load(from: url, camera: camera)
        let focal = 72 * hypot(160.0, 240.0) / hypot(36.0, 24.0)
        let fallback = 120 / tan(19.0 * .pi / 180)
        try OffscreenCheck.require(photo.camera.equivalentFocalLengthMM == 72 && photo.lensSettings.focalLengthMM == 14 &&
                                   abs(photo.lensSettings.fNumber - 2.8) < 0.001 && abs(photo.lensSettings.focusDistanceMeters - 2.35) < 0.001 && photo.photo?.depth == nil,
                                   "reliable oriented flat EXIF sets projection and physical optics")
        try await checkFraming(photo, width: 160, height: 240, focalPixels: focal, label: "flat 72 mm equivalent")
        let unverifiedFile = output.appendingPathComponent("old-unverified-resource.balloonbox.json")
        try scene.makeProjectDocument(photography: photo).write(to: unverifiedFile)
        var json = try OffscreenCheck.value(JSONSerialization.jsonObject(with: Data(contentsOf: unverifiedFile)) as? [String: Any], "stored EXIF project")
        var record = try OffscreenCheck.value(json["photography"] as? [String: Any], "stored photograph")
        var resource = try OffscreenCheck.value(record["resource"] as? [String: Any], "stored file reference")
        try OffscreenCheck.require(resource.removeValue(forKey: "sha256") != nil, "old reference fixture drops its fingerprint")
        record["resource"] = resource
        json["photography"] = record
        try JSONSerialization.data(withJSONObject: json).write(to: unverifiedFile, options: .atomic)
        let unverified = try await reopen(unverifiedFile)
        try OffscreenCheck.require(unverified.photo != nil && unverified.camera == photo.camera && unverified.lensSettings == photo.lensSettings &&
                                   !unverified.undoImportedCameraAdjustment() && !unverified.redoImportedCameraAdjustment(),
                                   "unverified old reference retains saved camera values without adopting an old photo's action")
        try await checkFraming(unverified, width: 160, height: 240, focalPixels: focal, label: "unverified resource, saved camera")
        try OffscreenCheck.require(photo.undoImportedCameraAdjustment() && photo.lensSettings == before, "undo flat projection and optics")
        try await checkFraming(photo, width: 160, height: 240, focalPixels: fallback, label: "flat undo")
        try OffscreenCheck.require(photo.redoImportedCameraAdjustment(), "independent redo of flat calibration")
        try await checkFraming(photo, width: 160, height: 240, focalPixels: focal, label: "flat redo")

        let excluded = PhotoBackground()
        excluded.setLensSettings(before)
        try await excluded.load(from: url, camera: camera, applyCameraExif: false)
        try OffscreenCheck.require(excluded.lensSettings == before && excluded.camera == camera && !excluded.undoImportedCameraAdjustment(),
                                   "flat camera import can be disabled")
        try await checkFraming(excluded, width: 160, height: 240, focalPixels: fallback, label: "flat opt-out")
        // Layout-only projects already supported a photo bookmark and camera, before EXIF import settings existed.
        let legacyFile = output.appendingPathComponent("old-photo-layout.balloonbox.json")
        try scene.makeDocument(photography: excluded.makeDocumentPhotography()).write(to: legacyFile)
        let legacy = try await reopen(legacyFile)
        try OffscreenCheck.require(legacy.camera == camera && legacy.lensSettings == CameraLensSettings() &&
                                   !legacy.undoImportedCameraAdjustment(), "opening an old document does not infer a fresh import action")
        try await checkFraming(legacy, width: 160, height: 240, focalPixels: fallback, label: "legacy reopening")
        for badDimensions in [false, true] {
            let name = badDimensions ? "conflicting-dimensions" : "missing-equivalent"
            let args: [String: Any] = badDimensions ? all : ["FocalLength": 14, "FNumber": 2.8]
            let partialURL = try flat(output, name: name, exif: args, mismatch: badDimensions)
            let partial = PhotoBackground()
            partial.setLensSettings(before)
            try await partial.load(from: partialURL, camera: camera)
            try OffscreenCheck.require(partial.lensSettings.focalLengthMM == 14 &&
                                       abs(partial.lensSettings.fNumber - 2.8) < 0.001 && partial.camera == camera,
                                       "\(name) retains independent physical values and prior view")
            try await checkFraming(partial, width: 160, height: 240, focalPixels: fallback, label: name)
        }
        var refocused = photo.lensSettings
        refocused.focusDistanceMeters = 1.55
        photo.setLensSettings(refocused)
        var retained = before
        retained.focusDistanceMeters = 1.55
        try OffscreenCheck.require(photo.setEquivalentFocalLengthMM(44) && photo.undoImportedCameraAdjustment() &&
                                   photo.camera.equivalentFocalLengthMM == 44 && photo.lensSettings == retained,
                                   "later manual reframing and focus survive undoing the remaining imported physical optics")
        try await checkFraming(photo, width: 160, height: 240, focalPixels: 44 * hypot(160, 240) / hypot(36, 24),
                               label: "retained manual equivalent")
        try await checkReimport(photo, before: before, output: output)
        let plain = try flat(output, name: "no-exif", exif: nil)
        let lastLens = photo.lensSettings
        try await photo.load(from: plain, camera: camera)
        try OffscreenCheck.require(photo.lensSettings == lastLens && photo.camera == camera && !photo.undoImportedCameraAdjustment(),
                                   "new photo without EXIF preserves settings and drops previous photo's undo action")
    }
    private static func checkReimport(_ photo: PhotoBackground, before: CameraLensSettings, output: URL) async throws {
        // Leave the central framing target clear on the composited background. A separate
        // off-centre box supplies identifiable finite depth in the exported HEIC.
        let side = SceneObject(kind: .box, name: "Exported side box", position: [0.43, 0.96, 0.70], size: [0.16, 0.14, 0.18])
        let frame = try await photo.render(objects: [side], longestEdge: 240)
        let snapshot = PhotoExportSnapshot(frame: frame)
        let focal = 44 * hypot(160.0, 240.0) / hypot(36.0, 24.0)
        let incoming = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3, equivalentFocalLengthMM: 35)
        let incomingPixels = focal * 35 / 44
        for include in [true, false] {
            let label = include ? "on" : "off"
            for isDepth in [true, false] {
                let format = isDepth ? "heic" : "png"
                let url = output.appendingPathComponent("flat-finished-exif-" + label).appendingPathExtension(format)
                if isDepth {
                    try snapshot.writeHDRHEIC(to: url, includeCaptureMetadata: include)
                } else {
                    try snapshot.writePNG(to: url, includeCaptureMetadata: include)
                }
                let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "read finished frame directly")
                let metadata = try OffscreenCheck.value(CGImageSourceCopyMetadataAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil),
                                                        "system ImageIO reads finished-frame XMP")
                let encoded = try OffscreenCheck.value(CGImageMetadataCopyStringValueWithPath(metadata, nil, "bbphoto:RenderedFrame" as CFString) as String?,
                                                       "output camera metadata independent of capture EXIF")
                let record = try OffscreenCheck.value(JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any], "read frame record")
                let xy = try OffscreenCheck.value(record["focal"] as? [Double], "read normalized focal axes")
                try OffscreenCheck.require(xy.count == 2 && abs(hypot(36.0, 24.0) / hypot(1 / xy[0], 1 / xy[1]) - 44) < 0.001,
                                           "file itself independently records the 44 mm rendered frame")
                let props = try properties(url)[kCGImagePropertyExifDictionary as String] as? [String: Any]
                let equivalent = (props?["FocalLenIn35mmFilm"] as? NSNumber)?.intValue
                try OffscreenCheck.require(include ? equivalent == 72 : equivalent == nil,
                                           "capture-EXIF switch controls only original background equivalent")
                let imported = PhotoBackground()
                imported.setLensSettings(before)
                try await imported.load(from: url, camera: incoming)
                let finished = try OffscreenCheck.value(imported.photo, "reopened composition")
                let recorded = try OffscreenCheck.value(finished.renderedProjection, "finished image projection survives either EXIF setting")
                let measured = hypot(36.0, 24.0) / hypot(1 / Double(recorded.focal.x), 1 / Double(recorded.focal.y))
                try OffscreenCheck.require(abs(measured - 44) < 0.001 && imported.lensSettings == before &&
                                           (finished.depth != nil) == isDepth,
                                           "reimport final 44mm geometry independently of original 72mm, f/2.8 and physical 14mm")
                if let depth = finished.depth {
                    let x = Int(80 + focal * 0.43 / 2.21), y = Int(120 + focal * 0.04 / 2.21)
                    let z = depth.value(x: x, y: y, colorWidth: 160, colorHeight: 240)
                    try OffscreenCheck.require(z.map { abs($0 - 2.21) < 0.04 } == true && !imported.canUndoImportedCameraAdjustment,
                                               "reimported HEIC depth is registered at the baked box under the 44mm projection")
                }
                try await checkFraming(imported, width: 160, height: 240, focalPixels: focal, label: "reimport " + format + " " + label)
                if !isDepth {
                    try OffscreenCheck.require(imported.undoImportedCameraAdjustment() && imported.camera == incoming &&
                                               imported.lensSettings == before, "PNG undo releases only the 44mm view selection")
                    try await checkFraming(imported, width: 160, height: 240, focalPixels: incomingPixels, label: "reimport PNG undo " + label)
                    let optedOut = PhotoBackground()
                    optedOut.setLensSettings(before)
                    try await optedOut.load(from: url, camera: incoming, applyCameraExif: false)
                    try OffscreenCheck.require(optedOut.camera == incoming && optedOut.lensSettings == before &&
                                               !optedOut.canUndoImportedCameraAdjustment, "PNG opt-out preserves the incoming camera and lens")
                    try await checkFraming(optedOut, width: 160, height: 240, focalPixels: incomingPixels, label: "reimport PNG opt-out " + label)
                }
            }
        }
    }

}
