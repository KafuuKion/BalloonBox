import CoreGraphics
import Foundation
import ImageIO
import simd

extension PhotoBackground {
    static func checkRealPhotoDepthWithoutWindow(photo url: URL, output: URL,
                                                transformedFullEdge: Bool = false) async throws {
        let expectedFingerprint = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
        let fingerprint = try await SceneDocument.Resource.fingerprint(of: url)
        try OffscreenCheck.require(fingerprint == expectedFingerprint, "unmodified iPhone 15 IMG_1277.HEIC")

        let fixedCamera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
        let photography = PhotoBackground()
        try await photography.load(from: url, camera: fixedCamera)
        let photo = try OffscreenCheck.value(photography.photo, "import the iPhone photo")
        let depth = try OffscreenCheck.value(photo.depth, "read its embedded relative disparity")
        try OffscreenCheck.require(photo.color.width == 3024 && photo.color.height == 4032 && photo.orientation == .up &&
                                   depth.width == 576 && depth.height == 768 && photo.auxiliaryKind == .disparity &&
                                   photography.needsDepthScale && photography.depthScale == nil && photography.showsPreview,
                                   "preserve the portrait color and auxiliary frames and await scale alignment")
        let intrinsics = try OffscreenCheck.value(depth.intrinsics, "read calibrated focal length for the portrait frame")
        let focalPixels: Float = 6165.5425
        let expectedFocal = SIMD2(focalPixels / 3024, focalPixels / 4032)
        try OffscreenCheck.require(simd_length(intrinsics.focal - expectedFocal) < 0.001 &&
                                   simd_length(intrinsics.center - SIMD2(repeating: 0.5)) < 0.001,
                                   "use portrait focal axes and the centered principal point for a transposed reference frame")

        let width = 432
        let height = 576
        let geometry = try PhotoCameraGeometry(camera: fixedCamera, intrinsics: intrinsics, width: width, height: height)
        let source = try LinearPhotoImage(photo.color, width: width, height: height)
        // Place a virtual box across the photographed cube's top edge. Its front and back
        // are 1.20 and 1.36 scene metres from the camera after the test's relative-depth alignment.
        let objectCenter = SIMD2(0.40, 0.605) * geometry.dimensions
        let objectDepth = 1.28
        let ray = geometry.direction(for: objectCenter)
        let position = geometry.eye + ray * (objectDepth / simd_dot(ray, geometry.forward))
        let size = SIMD2(0.30, 0.37) * geometry.dimensions / geometry.focal * objectDepth
        let object = SceneObject(kind: .box, name: "Depth witness box", position: SIMD3<Float>(position),
                                 size: [Float(size.x), Float(size.y), 0.16])

        if transformedFullEdge {
            try await checkTransformedDepthEdge(photography, photo: photo, depth: depth, object: object, output: output)
            let finalFingerprint = try await SceneDocument.Resource.fingerprint(of: url)
            try OffscreenCheck.require(finalFingerprint == fingerprint, "preserve the original HEIC")
            return
        }

        let modes: [(String, RenderMode)] = [("preview", .preview), ("still", .photorealistic(membranes: [:]))]
        var unalignedFrames: [Frame] = []
        for (_, mode) in modes {
            unalignedFrames.append(try await photography.render(objects: [object], longestEdge: height, mode: mode))
        }
        // The blue face of the photographed Rubik's cube is assigned one scene metre. The file stores
        // relative disparity; this scale and the virtual box's distance are test values.
        let anchor: SIMD2<Float> = [0.40, 0.72]
        try OffscreenCheck.require(photography.selectReference(at: anchor) && photography.alignDepth(referenceMetres: 1),
                                   "align the relative depth to the photographed cube's blue face")
        let scale = try OffscreenCheck.value(photography.depthScale, "registered relative depth scale")
        let reference = try OffscreenCheck.value(photography.reference, "registered blue face reference")
        let anchorDepth = try OffscreenCheck.value(photography.alignedReferenceMetres, "registered reference distance")
        try OffscreenCheck.require(abs(anchorDepth - 1) < 0.000001, "assign the test anchor one scene metre")
        let swatches = try RGBAImage(source.cgImage())
        let nearColor = swatches[Int(0.72 * Double(height)) * width + Int(0.40 * Double(width))]
        let farColor = swatches[Int(0.50 * Double(height)) * width + Int(0.40 * Double(width))]
        try OffscreenCheck.require(Int(nearColor.z) > Int(nearColor.x) + 30 && farColor.y > 70 &&
                                   abs(Int(farColor.x) - Int(farColor.z)) < 35,
                                   "identify the photographed blue cube face and the gray wall in the color frame")

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let sourceFrame = try await photography.render(objects: [], longestEdge: height)
        let sourceFramePixels = try LinearPhotoImage(sourceFrame.image)
        try OffscreenCheck.require(source == sourceFramePixels,
                                   "empty render exactly preserves the resized extended-linear photo")
        try PhotoExportSnapshot(frame: sourceFrame).writePNG(to: output.appendingPathComponent("source.png"))
        print("iPhone 15 IMG_1277.HEIC \(fingerprint) | color 3024x4032 EXIF 1 | relative disparity 576x768")
        print("Portrait focal \(intrinsics.focal), center \(intrinsics.center) | cube anchor \(anchor), raw relative depth \(reference.depth), scale \(scale), assigned 1 scene metre")

        var alignedFrames: [Frame] = []
        for (_, mode) in modes {
            alignedFrames.append(try await photography.render(objects: [object], longestEdge: height, mode: mode))
        }
        var movedCamera = fixedCamera
        movedCamera.yaw = 0.5
        movedCamera.tilt = 0.2
        movedCamera.distance = 4
        photography.showsPreview = false
        photography.presentScene(camera: movedCamera)
        try OffscreenCheck.require(photography.camera == fixedCamera && photography.showsPreview,
                                   "reopen the same imported camera after moving the workspace camera")

        for ((name, mode), (unalignedFrame, alignedFrame)) in zip(modes, zip(unalignedFrames, alignedFrames)) {
            let reopenedFrame = try await photography.render(objects: [object], longestEdge: height, mode: mode,
                                                             workspaceCamera: movedCamera)
            let unaligned = try LinearPhotoImage(unalignedFrame.image)
            let aligned = try LinearPhotoImage(alignedFrame.image)
            let reopened = try LinearPhotoImage(reopenedFrame.image)
            try OffscreenCheck.require(aligned.width == width && aligned.height == height &&
                                       unaligned.width == width && unaligned.height == height &&
                                       reopened.width == width && reopened.height == height,
                                       "\(name) preserves the entire 3:4 photo frame")
            try OffscreenCheck.require(aligned == reopened, "\(name) is pixel-identical after workspace camera changes")
            let foreground = try checkRealPhotoRegion(
                x: 0.36..<0.44, y: 0.68..<0.75, hidesObject: true, source: source,
                unaligned: unaligned, aligned: aligned, depth: depth, scale: scale, mode: name)
            let background = try checkRealPhotoRegion(
                x: 0.36..<0.44, y: 0.47..<0.53, hidesObject: false, source: source,
                unaligned: unaligned, aligned: aligned, depth: depth, scale: scale, mode: name)
            try PhotoExportSnapshot(frame: unalignedFrame).writePNG(to: output.appendingPathComponent("\(name)-unaligned.png"))
            try PhotoExportSnapshot(frame: alignedFrame).writePNG(to: output.appendingPathComponent("\(name)-aligned.png"))
            print("\(name) \(width)x\(height): cube occludes \(foreground) pixels, box remains over gray wall at \(background) pixels; fixed camera pixel-identical")
        }
        let finalFingerprint = try await SceneDocument.Resource.fingerprint(of: url)
        try OffscreenCheck.require(finalFingerprint == fingerprint, "the original photo bytes stay intact")
    }

    private static func checkTransformedDepthEdge(_ photography: PhotoBackground, photo: FixedCameraPhoto,
                                                  depth: ScreenDepth, object: SceneObject, output: URL) async throws {
        let box = SceneObject(kind: .box, name: object.name, position: object.position,
                              rotationDegrees: [0, 0, 14], size: object.size * [0.92, 0.92, 1])
        var workspaceCamera = photography.camera
        workspaceCamera.yaw = 0.5
        workspaceCamera.distance = 4
        let mode = RenderMode.photorealistic(membranes: [:])
        let unalignedFrame = try await photography.render(objects: [box], mode: mode, workspaceCamera: workspaceCamera)
        try OffscreenCheck.require(photography.selectReference(at: [0.40, 0.72]) &&
                                   photography.alignDepth(referenceMetres: 1), "align the D84 cube")
        let scale = try OffscreenCheck.value(photography.depthScale, "registered D84 depth scale")
        let frame = try await photography.render(objects: [box], mode: mode, workspaceCamera: workspaceCamera)
        let source = try LinearPhotoImage(photo.color)
        let unaligned = try LinearPhotoImage(unalignedFrame.image)
        let aligned = try LinearPhotoImage(frame.image)
        let width = source.width, height = source.height
        try OffscreenCheck.require(width == 3024 && height == 4032 && source.width == aligned.width &&
                                   source.height == aligned.height && unaligned.width == width && unaligned.height == height,
                                   "maintain the original iPhone frame after rotating and scaling the box")
        let near = try checkRealPhotoRegion(x: 0.38..<0.42, y: 0.70..<0.73, hidesObject: true, source: source,
                                           unaligned: unaligned, aligned: aligned, depth: depth, scale: scale, mode: "full")
        let far = try checkRealPhotoRegion(x: 0.38..<0.42, y: 0.48..<0.51, hidesObject: false, source: source,
                                          unaligned: unaligned, aligned: aligned, depth: depth, scale: scale, mode: "full")
        try OffscreenCheck.require(photography.compositingDepth?.map.values.map(\.bitPattern) == depth.values.map(\.bitPattern),
                                   "preserve every source auxiliary sample")

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let snapshot = PhotoExportSnapshot(frame: frame)
        let sdrURL = output.appendingPathComponent("d84-transformed.png")
        let hdrURL = output.appendingPathComponent("d84-transformed.heic")
        try snapshot.writePNG(to: sdrURL, includeCaptureMetadata: false)
        try snapshot.writeHDRHEIC(to: hdrURL, includeCaptureMetadata: false)
        let sdr = try OffscreenCheck.value(CGImageSourceCreateWithURL(sdrURL as CFURL, nil), "open the SDR PNG")
        let hdr = try OffscreenCheck.value(CGImageSourceCreateWithURL(hdrURL as CFURL, nil), "open the HDR HEIC")
        let index = CGImageSourceGetPrimaryImageIndex(hdr)
        let rgb = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(hdr, index,
            [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary), "decode HDR color")
        let sdrRGB = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(sdr, 0, nil), "decode SDR color")
        let map = try OffscreenCheck.value(try PhotoDepthExportCheck.DecodedMap(hdr, index: index), "decode HEIC disparity")
        let visible = try OffscreenCheck.value(frame.depth, "read the composed depth")
        try OffscreenCheck.require(rgb.bitsPerComponent == 10 && rgb.colorSpace?.name == CGColorSpace.itur_2100_PQ &&
                                   rgb.width == width && rgb.height == height && sdrRGB.width == width && sdrRGB.height == height &&
                                   map.width == width && map.height == height, "read both original-size color renditions and aligned PQ disparity")
        let peakImage = try LinearPhotoImage(rgb, width: 432, height: 576)
        let peak = (0..<(432 * 576)).reduce(Float.zero) {
            max($0, max(peakImage[$1].x, peakImage[$1].y, peakImage[$1].z))
        }
        try OffscreenCheck.require(peak > 1, "preserve the actual iPhone HDR headroom after encoding")
        let linearSDR = try LinearPhotoImage(sdrRGB)
        let linearHDR = try LinearPhotoImage(rgb)
        for point in [SIMD2(0.40, 0.72), SIMD2(0.40, 0.50)] {
            let i = Int(point.y * Double(height)) * width + Int(point.x * Double(width))
            let colorError = simd_reduce_max(simd_abs(linearHDR[i] - aligned[i]))
            try OffscreenCheck.require(colorError < 0.075 && abs(map.values[i] - visible.metres[i]) < 0.025 &&
                                       simd_reduce_max(SIMD3(linearSDR[i].x, linearSDR[i].y, linearSDR[i].z)) > 0,
                                       "retain encoded color and visible depth at an interior witness")
            print("D84 witness \(point): HDR color error \(colorError), depth \(visible.metres[i]) -> \(map.values[i])")
        }
        print("D84 transformed 14° and 0.92×: \(near) hidden and \(far) visible pixels; \(width)×\(height) SDR and 10-bit PQ disparity; linear HDR peak \(peak)")
    }

    private static func checkRealPhotoRegion(x: Range<Double>, y: Range<Double>, hidesObject: Bool, source: LinearPhotoImage,
                                            unaligned: LinearPhotoImage, aligned: LinearPhotoImage, depth: ScreenDepth,
                                            scale: Float, mode: String) throws -> Int {
        let width = source.width
        let height = source.height
        var count = 0
        let region = hidesObject ? "blue cube face" : "gray wall"
        for row in Int(y.lowerBound * Double(height))..<Int(y.upperBound * Double(height)) {
            for column in Int(x.lowerBound * Double(width))..<Int(x.upperBound * Double(width)) {
                let pixel = row * width + column
                let rawDepth = try OffscreenCheck.value(depth.value(x: column, y: row, colorWidth: width, colorHeight: height),
                                                       "\(region) contains valid embedded depth")
                let cameraDepth = rawDepth * scale
                // Keep 5 cm or more between each verified real surface and the virtual box's depth interval.
                try OffscreenCheck.require(hidesObject ? cameraDepth < 1.15 : cameraDepth > 1.41,
                                           "\(region) lies on the expected side of the box")
                try OffscreenCheck.require(unaligned[pixel] != source[pixel], "\(mode) draws the unaligned box over the \(region)")
                try OffscreenCheck.require(aligned[pixel] == (hidesObject ? source[pixel] : unaligned[pixel]),
                                           "\(mode) depth comparison at \(region) (\(column), \(row))")
                count += 1
            }
        }
        try OffscreenCheck.require(count > 1_000, "\(mode) verifies a patch of the photographed \(region)")
        return count
    }
}
