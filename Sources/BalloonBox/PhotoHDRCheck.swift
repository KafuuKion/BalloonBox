import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoHDRCheck {
    private static let fingerprint = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let edge = 288
    private static let p3Luminance = SIMD4<Float>(0.228975, 0.691739, 0.079287, 0)
    private static let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private static let meter = CIContext(options: [.workingColorSpace: linearSRGB, .workingFormat: CIFormat.RGBAf, .useSoftwareRenderer: true])

    // Independent color-managed readback in extended sRGB. A negative RGB channel identifies
    // chromaticities outside sRGB even after scaling the highlight down to SDR white.
    private static func pixels(_ image: CGImage, longestEdge: Int? = nil) -> [SIMD4<Float>] {
        let ratio = min(1, Double(longestEdge ?? max(image.width, image.height)) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * ratio).rounded()))
        let height = max(1, Int((Double(image.height) * ratio).rounded()))
        let ci = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: Double(width) / Double(image.width),
                                                                          y: Double(height) / Double(image.height)))
        var result = [SIMD4<Float>](repeating: .zero, count: width * height)
        result.withUnsafeMutableBytes {
            meter.render(ci, toBitmap: $0.baseAddress!, rowBytes: width * 16, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                         format: .RGBAf, colorSpace: linearSRGB)
        }
        return result
    }

    private static func maximumLuminance(_ samples: [SIMD4<Float>]) -> Float {
        samples.reduce(0) { max($0, simd_dot($1, [0.2126, 0.7152, 0.0722, 0])) }
    }

    private static func widePixels(_ samples: [SIMD4<Float>]) -> Int {
        samples.count { min($0.x, $0.y, $0.z) < -0.003 }
    }

    private static func render(_ photo: PhotoBackground, _ objects: [SceneObject], still: Bool, evidence: Bool = false) async throws -> PhotoBackground.Frame {
        photo.setPhotorealistic(still)
        return try await photo.render(objects: objects, longestEdge: edge, mode: photo.renderMode, captureEvidence: evidence)
    }

    private static func decodeHDRFile(_ url: URL) throws -> (CGImage, Int) {
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "read exported HEIC")
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let decoded = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, options), "system HDR decode of export")
        let bits = (properties?[kCGImagePropertyDepth as String] as? NSNumber)?.intValue ?? 0
        try OffscreenCheck.require(type?.conforms(to: .heic) == true && bits >= 10, "genuine 10-bit or higher HEIC")
        return (decoded, bits)
    }

    static func readExport(url: URL) throws {
        let (decoded, bits) = try decodeHDRFile(url)
        let samples = pixels(decoded, longestEdge: 576)
        let peak = maximumLuminance(samples)
        let wide = widePixels(samples)
        try OffscreenCheck.require(peak > 1.05 && wide > 50, "independent system HDR decode retains highlights and colors outside sRGB")
        print("\(url.lastPathComponent): \(decoded.width)x\(decoded.height), \(bits)-bit; \(samples.count) independently sampled pixels, peak Y \(peak), \(wide) outside-sRGB pixels, reader PID \(ProcessInfo.processInfo.processIdentifier)")
    }

    private static func checkExport(_ frame: PhotoBackground.Frame, url: URL, photoPixel: Int, objectPixel: Int) throws {
        let snapshot = PhotoExportSnapshot(frame: frame)
        try snapshot.writeHDRHEIC(to: url)
        let (decoded, bits) = try decodeHDRFile(url)
        let original = pixels(frame.image)
        let samples = pixels(decoded)
        try OffscreenCheck.require(decoded.width == frame.image.width && decoded.height == frame.image.height,
                                   "export is a 10-bit or higher HEIC matching the selected composition")
        let averageError = zip(original, samples).reduce(0.0) { sum, pair in
            let d = simd_abs(pair.0 - pair.1)
            return sum + Double(d.x + d.y + d.z)
        } / Double(samples.count * 3)
        let peak = maximumLuminance(samples)
        try OffscreenCheck.require(peak > 1.05 && averageError < 0.06 && widePixels(samples) > 50,
                                   "system HDR decode preserves scene content and real highlights, peak \(peak), mean error \(averageError)")
        let decodedP3 = try LinearPhotoImage(decoded)
        let photoY = simd_dot(decodedP3[photoPixel], p3Luminance)
        let objectY = simd_dot(decodedP3[objectPixel], p3Luminance)
        try OffscreenCheck.require(min(photoY, objectY) > 1, "system HEIC decode retains both selected highlights")
        print("\(url.lastPathComponent) photo Y \(photoY), box Y \(objectY)")
        let png = url.deletingPathExtension().appendingPathExtension("png")
        try snapshot.writePNG(to: png)
        let pngSource = try OffscreenCheck.value(CGImageSourceCreateWithURL(png as CFURL, nil), "open explicit SDR PNG")
        let sdr = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(pngSource, 0, nil), "decode explicit SDR PNG")
        let pngPeak = maximumLuminance(pixels(sdr))
        try OffscreenCheck.require((CGImageSourceGetType(pngSource) as String?) == UTType.png.identifier &&
                                   sdr.colorSpace?.name == CGColorSpace.sRGB && sdr.bitsPerComponent == 8 &&
                                   sdr.width == frame.image.width && sdr.height == frame.image.height &&
                                   pngPeak > 0.1 && pngPeak <= 1.005, "explicit SDR PNG keeps frame dimensions and SDR luminance")
        print("\(url.lastPathComponent): \(decoded.width)x\(decoded.height), \(bits)-bit, peak Y \(peak), mean linear RGB error \(averageError), \(widePixels(samples)) outside-sRGB pixels")
    }

    private static func reopened(_ document: SceneDocument) async throws -> (SceneState, PhotoBackground) {
        let scene = SceneState()
        let background = PhotoBackground()
        let prepared = try await PhotoBackground.prepareDocumentPhotography(document.photography)
        try await scene.open(document)
        background.applyDocumentPhotography(prepared, workspaceCamera: scene.editorCamera,
                                            configuration: document.checkpoint?.photoConfiguration)
        return (scene, background)
    }

    static func fullResolution(projectURL: URL, outputURL: URL) async throws {
        let document = try SceneDocument.read(from: projectURL)
        let (scene, photo) = try await reopened(document)
        try OffscreenCheck.require(!photo.isHDREnabled && photo.isPhotorealistic && photo.usesPhotoLighting &&
                                   document.photography?.resource.sha256 == fingerprint, "reopen the saved D84 project with HDR off")
        let frame = try await photo.render(objects: scene.objects, mode: photo.renderMode)
        try OffscreenCheck.require(frame.image.width == 3024 && frame.image.height == 4032, "full original iPhone portrait frame")
        let masterY = maximumLuminance(pixels(frame.image, longestEdge: 576))
        let displayY = maximumLuminance(pixels(frame.displayImage, longestEdge: 576))
        try OffscreenCheck.require(masterY > 1.05 && displayY <= 1.005 && displayY > 0.1, "full-size HDR master and SDR presentation")
        try PhotoExportSnapshot(frame: frame).writeHDRHEIC(to: outputURL)
        print("Full-resolution still \(frame.image.width)x\(frame.image.height), sampled HDR master Y \(masterY), SDR display Y \(displayY), writer PID \(ProcessInfo.processInfo.processIdentifier)")
    }

    private struct AdaptiveWitness: Codable {
        let x: Int
        let y: Int
        let metres: Float
    }

    static func writeAdaptiveFullFrame(original: URL, directory: URL) async throws {
        let originalSHA = try await SceneDocument.Resource.fingerprint(of: original)
        try OffscreenCheck.require(originalSHA == fingerprint, "match the original D84 photo")
        let existing = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try OffscreenCheck.require(existing.isEmpty, "choose an empty output directory")
        let photo = PhotoBackground()
        try await photo.load(from: original, camera: WorkspaceCamera(yaw: 0, tilt: 0, distance: 3))
        photo.setHDREnabled(false)
        photo.setPhotorealistic(true)
        try OffscreenCheck.require(photo.selectReference(at: [0.4, 0.72]) && photo.alignDepth(referenceMetres: 1),
                                   "register the background at the measured cube")
        let box = SceneObject(kind: .box, name: "Foreground", position: [0, 1.04, 2.02],
                              rotationDegrees: [0, 16, 0], size: [0.21, 0.22, 0.12])
        let request = try photo.prepareRender(objects: [box], mode: photo.renderMode)
        let frame = try await request.render()
        let depth = try OffscreenCheck.value(frame.depth, "full composite depth")
        try OffscreenCheck.require(frame.image.width == 3024 && frame.image.height == 4032 &&
                                   depth.width == frame.image.width && depth.height == frame.image.height &&
                                   depth.isRelative && depth.relativeDepthIsInSceneMetres, "full portrait with registered depth")
        let masterPeak = maximumLuminance(pixels(frame.image, longestEdge: 576))
        let displayPeak = maximumLuminance(pixels(frame.displayImage, longestEdge: 576))
        try OffscreenCheck.require(masterPeak > 1.03 && (0.1...1.005).contains(displayPeak), "HDR master while display is SDR")
        let coordinates: [(Int, Int)] = [(331, 799), (1571, 1643), (1425, 1922), (1695, 1729), (2603, 2493), (1209, 2903)]
        let witnesses = coordinates.map { x, y in AdaptiveWitness(x: x, y: y, metres: depth.metres[y*depth.width+x]) }
        try OffscreenCheck.require(witnesses.allSatisfy { $0.metres.isFinite && $0.metres > 0 } &&
                                   witnesses[1].metres < witnesses[0].metres &&
                                   witnesses[1].metres < witnesses[4].metres, "distinct foreground and background samples")
        print("Full still \(depth.width)x\(depth.height), HDR master Y \(masterPeak), SDR display Y \(displayPeak)")
        let snapshot = PhotoExportSnapshot(frame: frame)
        for include in [false, true] {
            let url = directory.appendingPathComponent(include ? "full-exif-on.heic" : "full-exif-off.heic")
            try snapshot.writeAdaptiveHEIC(to: url, includeCaptureMetadata: include)
            print("Wrote \(url.lastPathComponent)")
        }
        try JSONEncoder().encode(witnesses).write(to: directory.appendingPathComponent("depth-witnesses.json"), options: .withoutOverwriting)
        let after = try await SceneDocument.Resource.fingerprint(of: original)
        try OffscreenCheck.require(after == originalSHA, "preserve original HEIC")
        print("Writer PID \(ProcessInfo.processInfo.processIdentifier), D84 SHA-256 \(after)")
    }

    static func readAdaptiveFullFrame(original: URL, directory: URL) throws {
        let witnesses = try JSONDecoder().decode([AdaptiveWitness].self, from: Data(contentsOf: directory.appendingPathComponent("depth-witnesses.json")))
        func captureDate(_ properties: [String: Any]?) -> String? {
            (properties?[kCGImagePropertyExifDictionary as String] as? [String: Any])?[kCGImagePropertyExifDateTimeOriginal as String] as? String
        }
        let input = try OffscreenCheck.value(CGImageSourceCreateWithURL(original as CFURL, nil), "read original")
        let originalProperties = CGImageSourceCopyPropertiesAtIndex(input, CGImageSourceGetPrimaryImageIndex(input), nil) as? [String: Any]
        let originalDate = try OffscreenCheck.value(captureDate(originalProperties), "source EXIF capture date")
        for include in [false, true] {
            let url = directory.appendingPathComponent(include ? "full-exif-on.heic" : "full-exif-off.heic")
            let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "read full HEIC")
            let index = CGImageSourceGetPrimaryImageIndex(source)
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            let bits = (properties?[kCGImagePropertyDepth as String] as? NSNumber)?.intValue
            try OffscreenCheck.require(bits == 8 &&
                                       CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kCGImageAuxiliaryDataTypeISOGainMap) != nil &&
                                       captureDate(properties) == (include ? originalDate : nil) &&
                                       (PhotoCaptureMetadata(properties: properties) != nil) == include, "ISO gain and source EXIF choice")
            let expanded = CIImage(cgImageSource: source, index: index, options: [.expandToHDR: true])
            let sdr = CIImage(cgImageSource: source, index: index, options: [.expandToHDR: false])
            let colorContext = CIContext(options: [.workingColorSpace: linearSRGB])
            func peak(_ image: CIImage) -> Float {
                let scale = 1.0 / 7
                let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                var result = [SIMD4<Float>](repeating: .zero, count: 432*576)
                result.withUnsafeMutableBytes {
                    colorContext.render(small, toBitmap: $0.baseAddress!, rowBytes: 432*16,
                                        bounds: CGRect(x: 0, y: 0, width: 432, height: 576), format: .RGBAf, colorSpace: linearSRGB)
                }
                return maximumLuminance(result)
            }
            let hdrPeak = peak(expanded), sdrPeak = peak(sdr)
            try OffscreenCheck.require(expanded.extent.size == CGSize(width: 3024, height: 4032) &&
                                       expanded.contentHeadroom > 1 && hdrPeak > 1.03 && hdrPeak - sdrPeak > 0.03 &&
                                       (0.1...1.02).contains(sdrPeak), "full picture with expanded highlights and SDR base")
            let map = try OffscreenCheck.value(try PhotoDepthExportCheck.DecodedMap(source, index: index), "Apple auxiliary depth")
            try OffscreenCheck.require(map.width == 3024 && map.height == 4032 && map.accuracy == .relative, "same depth raster and sensor accuracy")
            let reopened = try FixedCameraPhoto.load(from: url)
            try OffscreenCheck.require(reopened.isRenderedComposite && reopened.renderedProjection != nil &&
                                       reopened.relativeDepthIsInSceneMetres, "reopen recorded registration")
            let valid = map.disparities.count { $0.isFinite && $0 > 0 }
            try OffscreenCheck.require(valid == 3024*4032, "every depth sample decodes")
            print("\(url.lastPathComponent) capture EXIF \(include), ISO HDR headroom \(expanded.contentHeadroom), linear Y \(hdrPeak) vs SDR \(sdrPeak), \(valid) disparity samples")
            for witness in witnesses {
                let depth = 1 / map.disparities[witness.y*map.width+witness.x]
                try OffscreenCheck.require(depth.isFinite && abs(depth - witness.metres) < 0.035, "aligned foreground and background witness")
                print("  (\(witness.x),\(witness.y)) camera-Z \(witness.metres) m → \(depth) m")
            }
        }
        print("Cold reader PID \(ProcessInfo.processInfo.processIdentifier)")
    }

    private static func protectSource(of png: URL) async throws {
        // Exercise writes only against a small disposable export and an alias to it.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("original.png")
        let alias = folder.appendingPathComponent("same-file.heic")
        try FileManager.default.copyItem(at: png, to: original)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: original)
        let originalBytes = try Data(contentsOf: original)
        let photo = PhotoBackground()
        try await photo.load(from: original, camera: WorkspaceCamera())
        let frame = try await render(photo, [], still: false)
        let snapshot = PhotoExportSnapshot(frame: frame)
        for destination in [original, alias] {
            do {
                try snapshot.writeHDRHEIC(to: destination)
                throw PhotoCheckError("Original-file protection accepted the disposable source as an export destination.")
            } catch let error as PhotoCheckError where error.localizedDescription.contains("保留导入的照片原件") {}
        }
        let intact = try Data(contentsOf: original)
        try OffscreenCheck.require(originalBytes == intact, "original path and symbolic link both preserve the imported file")
    }

    static func run(photoURL: URL, outputDirectory: URL) async throws {
        let sourceSHA = try await SceneDocument.Resource.fingerprint(of: photoURL)
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(photoURL as CFURL, nil), "original iPhone HEIC")
        let gainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, CGImageSourceGetPrimaryImageIndex(source),
                                                              kCGImageAuxiliaryDataTypeHDRGainMap)
        try OffscreenCheck.require(sourceSHA == fingerprint && gainMap != nil, "original iPhone 15 HEIC and its HDR gain map")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
        let scene = SceneState()
        scene.isPaused = true
        scene.setViewCamera(camera)
        let balloon = try OffscreenCheck.value(scene.selectedObject, "initial balloon")
        scene.setPosition([-20, 1, 0], for: balloon.id)
        let box = scene.add(.box)
        // Its front face is 1.2 metres from the camera and crosses the cube/wall boundary.
        scene.setPosition([0.22, 0.75, 1.45], for: box)
        let photo = PhotoBackground()
        try await photo.load(from: photoURL, camera: camera)
        let imported = try OffscreenCheck.value(photo.photo, "loaded iPhone photo")
        let depth = try OffscreenCheck.value(imported.depth, "embedded disparity")
        try OffscreenCheck.require(photo.isHDREnabled && !photo.isPhotorealistic &&
                                   imported.color.width == 3024 && imported.color.height == 4032 &&
                                   imported.auxiliaryKind == .disparity && depth.width == 576 && depth.height == 768,
                                   "default HDR, oriented original resolution and registered disparity")
        let empty = try await render(photo, [], still: false)
        let sourcePixels = pixels(empty.image)
        let originalPeak = maximumLuminance(sourcePixels)
        let outside = widePixels(sourcePixels)
        try OffscreenCheck.require(originalPeak > 1.05 && outside > 100, "real highlights and colors outside sRGB in the imported image")
        print("iPhone 15 \(sourceSHA), disparity \(depth.width)x\(depth.height); \(empty.image.width)x\(empty.image.height) imported peak Y \(originalPeak), \(outside) outside-sRGB pixels")

        var unaligned: [[SIMD4<Float>]] = []
        for still in [false, true] {
            unaligned.append(pixels(try await render(photo, scene.objects, still: still).image))
        }
        try OffscreenCheck.require(photo.selectReference(at: [0.40, 0.72]) && photo.alignDepth(referenceMetres: 1),
                                   "align the real blue cube surface at one scene metre")
        for (i, still) in [false, true].enumerated() {
            let aligned = pixels(try await render(photo, scene.objects, still: still).image)
            var hidden = 0, visible = 0
            for p in aligned.indices where unaligned[i][p] != sourcePixels[p] {
                if aligned[p] == sourcePixels[p] { hidden += 1 }
                if aligned[p] == unaligned[i][p] { visible += 1 }
            }
            try OffscreenCheck.require(hidden > 100 && visible > 100, "HDR composition respects real depth in \(photo.renderMode.label)")
            print("\(photo.renderMode.label): \(hidden) hidden pixels, \(visible) visible")
        }
        photo.setPhotoLightingEnabled(true)
        photo.setMembraneShadowsEnabled(true)
        let initial = try await render(photo, scene.objects, still: true)
        var edited = try OffscreenCheck.value(photo.photoLighting, "estimate lighting from HDR original")
        edited.source = [0.18, 0.29]
        let red = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
        let extended = try OffscreenCheck.value(red.usingColorSpace(.extendedSRGB), "wide-gamut color-picker edit")
        edited.keyColor = [extended.redComponent, extended.greenComponent, extended.blueComponent]
        edited.fillColor = [0.3, 0.1, 1]
        edited.fillFraction = 0.33
        edited.keyExposure = 16
        photo.setHDREnabled(false)
        photo.setPhotoLighting(edited)
        let stored = try OffscreenCheck.value(photo.photoLighting, "edited lighting during SDR presentation")
        try OffscreenCheck.require(min(stored.keyColor.x, stored.keyColor.y, stored.keyColor.z) < 0 && stored.keyExposure == 16,
                                   "SDR presentation retains a Display P3 light tint and HDR light intensity")
        photo.setHDREnabled(true)
        let editedStill = try await render(photo, scene.objects, still: true, evidence: true)
        let changes = zip(pixels(initial.image), pixels(editedStill.image)).count { $0.0 != $0.1 }
        try OffscreenCheck.require(changes > 100, "editing real-photo lighting changes shaded scene pixels")
        let evidence = try OffscreenCheck.value(editedStill.transmission, "rays identifying the virtual box and original plate")
        let p3 = try LinearPhotoImage(editedStill.image)
        let before = try LinearPhotoImage(initial.image)
        var objectPeak: Float = 0, platePeak: Float = 0
        var objectPixel = 0, platePixel = 0
        let plate = try LinearPhotoImage(empty.image)
        for p in 0..<(p3.width * p3.height) {
            let ray = evidence.rays[p]
            let y = simd_dot(p3[p], p3Luminance)
            if ray == nil && p3[p] == plate[p] && y > platePeak {
                platePeak = y
                platePixel = p
            } else if ray?.terminalObject == box && simd_dot(before[p], p3Luminance) < 1 && y > objectPeak &&
                        p > 0 && p + 1 < p3.width * p3.height &&
                        evidence.rays[p - 2]?.terminalObject == box && evidence.rays[p + 2]?.terminalObject == box &&
                        evidence.rays[p - 2 * p3.width]?.terminalObject == box && evidence.rays[p + 2 * p3.width]?.terminalObject == box {
                objectPeak = y
                objectPixel = p
            }
        }
        try OffscreenCheck.require(objectPeak > 1.05 && platePeak > 1.05,
                                   "edited virtual box and real photo each exceed SDR white, box \(objectPeak), photo \(platePeak)")
        print("ray-identified box (\(objectPixel % p3.width),\(objectPixel / p3.width)) Y \(objectPeak), photo (\(platePixel % p3.width),\(platePixel / p3.width)) Y \(platePeak)")
        print("lighting edit changed \(changes) still pixels")

        var masters: [[SIMD4<Float>]] = []
        for still in [false, true] {
            let name = still ? "still" : "preview"
            let on = try await render(photo, scene.objects, still: still)
            let master = pixels(on.image)
            masters.append(master)
            try OffscreenCheck.require(maximumLuminance(master) > 1.05 && maximumLuminance(pixels(on.displayImage)) > 1.05,
                                       "\(name) HDR master and HDR presentation retain real highlights")
            photo.setHDREnabled(false)
            let off = try await render(photo, scene.objects, still: still)
            let sdr = pixels(off.displayImage)
            try OffscreenCheck.require(widePixels(master) > 50 && master == pixels(off.image) && maximumLuminance(sdr) <= 1.005 && sdr != master,
                                       "\(name) SDR presentation retains the entire original HDR master")
            try checkExport(off, url: outputDirectory.appendingPathComponent("\(name)-while-sdr.heic"),
                            photoPixel: platePixel, objectPixel: objectPixel)
            photo.setHDREnabled(true)
            let again = try await render(photo, scene.objects, still: still)
            try OffscreenCheck.require(pixels(again.displayImage) == pixels(on.displayImage), "\(name) re-enabled image exactly reproduced")
        }

        photo.setHDREnabled(false)
        try await protectSource(of: outputDirectory.appendingPathComponent("preview-while-sdr.png"))
        let sceneURL = outputDirectory.appendingPathComponent("hdr-off.balloonbox.json")
        let saved = try scene.makeProjectDocument(photography: photo)
        try saved.write(to: sceneURL)
        let document = try SceneDocument.read(from: sceneURL)
        let (restoredScene, restored) = try await reopened(document)
        let savedPath = try document.photography?.resource.resolve().standardizedFileURL.resolvingSymlinksInPath()
        try OffscreenCheck.require(!restored.isHDREnabled && restored.isPhotorealistic && restoredScene.isPaused &&
                                   restored.photoLighting == photo.photoLighting && restored.usesPhotoLighting && restored.usesMembraneShadows &&
                                   restored.depthScale == photo.depthScale && document.photography?.resource.sha256 == sourceSHA &&
                                   savedPath == photoURL.standardizedFileURL.resolvingSymlinksInPath(),
                                   "reopen the saved SDR presentation, lighting edit, original photo reference and depth scale")
        restored.setHDREnabled(true)
        for (i, still) in [false, true].enumerated() {
            let frame = try await render(restored, restoredScene.objects, still: still)
            try OffscreenCheck.require(pixels(frame.image) == masters[i] && maximumLuminance(pixels(frame.displayImage)) > 1.05,
                                       "saved-off project reproduces the complete re-enabled \(restored.renderMode.label)")
        }

        var json = try OffscreenCheck.value(JSONSerialization.jsonObject(with: Data(contentsOf: sceneURL)) as? [String: Any], "scene JSON")
        var checkpoint = try OffscreenCheck.value(json["checkpoint"] as? [String: Any], "checkpoint JSON")
        var config = try OffscreenCheck.value(checkpoint["photoConfiguration"] as? [String: Any], "photography configuration JSON")
        try OffscreenCheck.require(config.removeValue(forKey: "hdrEnabled") as? Bool == false, "saved-off field is explicit")
        checkpoint["photoConfiguration"] = config
        json["checkpoint"] = checkpoint
        let old = try JSONDecoder().decode(SceneDocument.self, from: JSONSerialization.data(withJSONObject: json))
        let (_, legacy) = try await reopened(old)
        try OffscreenCheck.require(legacy.isHDREnabled, "older project without the field defaults to HDR")
        let finalSHA = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(finalSHA == sourceSHA, "source container remains byte-identical")
        print("Re-enabled both saved frames exactly; legacy project defaults to HDR; final source SHA-256 \(finalSHA)")
    }
}
