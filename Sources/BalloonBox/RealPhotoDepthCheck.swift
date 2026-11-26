import CoreGraphics
import Foundation
import ImageIO
import simd

extension PhotoBackground {
    static func checkRealPhotoDepthWithoutWindow(photo url: URL, output: URL) async throws {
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
