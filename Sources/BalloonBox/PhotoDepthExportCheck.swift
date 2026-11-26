import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoDepthExportCheck {
    private static let camera = WorkspaceCamera(yaw: 0, tilt: 0, distance: 3)
    private static let sourceSHA = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let cube = SIMD2(0.40, 0.72)
    private static let boxOnWall = SIMD2(0.40, 0.50)
    private static let wall = SIMD2(0.70, 0.50)
    private static let corner = SIMD2(0.80, 0.20)

    private struct Placement {
        let position: SIMD3<Float>
        let size: SIMD3<Float>
        let yaw: Float

        var object: SceneObject {
            SceneObject(kind: .box, name: "Depth witness", position: position,
                        rotationDegrees: [0, yaw, 0], size: size)
        }

        // Independent ray/slab intersection. With this fixed camera the ray parameter is camera Z.
        func distance(at uv: SIMD2<Double>) -> Double? {
            let tanHalfFOV = tan(19.0 * .pi / 180)
            let ray = SIMD3((2 * uv.x - 1) * 1.5 * tanHalfFOV, (1 - 2 * uv.y) * tanHalfFOV, -1)
            let a = Double(yaw) * .pi / 180
            func unrotate(_ v: SIMD3<Double>) -> SIMD3<Double> {
                [cos(a) * v.x - sin(a) * v.z, v.y, sin(a) * v.x + cos(a) * v.z]
            }
            let origin = unrotate(SIMD3(0, 1, 3) - SIMD3<Double>(position))
            let direction = unrotate(ray)
            var entry = 0.0, exit = Double.infinity
            for axis in 0..<3 {
                let half = Double(size[axis]) / 2
                if abs(direction[axis]) < 1e-12 {
                    if abs(origin[axis]) > half { return nil }
                } else {
                    let lo = (-half - origin[axis]) / direction[axis]
                    let hi = (half - origin[axis]) / direction[axis]
                    entry = max(entry, min(lo, hi))
                    exit = min(exit, max(lo, hi))
                }
            }
            return entry < exit ? entry : nil
        }
    }

    private static let front = Placement(position: [-0.075, 1.03, 1.4], size: [0.42, 0.55, 0.30], yaw: 27)
    private static let rear = Placement(position: [0.17, 1, 0.36], size: [1.02, 0.77, 0.35], yaw: -16)

    static func write(photoURL: URL, outputDirectory: URL) async throws {
        let sha = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(sha == sourceSHA, "the unchanged D84 iPhone 15 fixture")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let background = PhotoBackground()
        try await background.load(from: photoURL, camera: camera)
        let image = try OffscreenCheck.value(background.photo, "import iPhone background")
        let projection = try PhotoCameraGeometry(camera: camera, intrinsics: image.depth?.intrinsics, width: 432, height: 576)
        let direction = projection.direction(for: SIMD2(0.40, 0.605) * projection.dimensions)
        let position = projection.eye + direction * (1.28 / simd_dot(direction, projection.forward))
        let extent = SIMD2(0.30, 0.37) * projection.dimensions / projection.focal * 1.28
        let object = SceneObject(kind: .box, name: "Box crossing real cube edge", position: SIMD3<Float>(position),
                                 size: [Float(extent.x), Float(extent.y), 0.16])
        func save(_ background: PhotoBackground, objects: [SceneObject], still: Bool, edge: Int, name: String) async throws {
            background.setPhotorealistic(still)
            let frame = try await background.render(objects: objects, longestEdge: edge, mode: background.renderMode)
            try PhotoExportSnapshot(frame: frame).writeHDRHEIC(to: outputDirectory.appendingPathComponent(name + ".heic"))
        }
        try await save(background, objects: [object], still: false, edge: 288, name: "unaligned-with-box")
        try await save(background, objects: [], still: false, edge: 288, name: "relative-photo")
        try OffscreenCheck.require(background.selectReference(at: SIMD2<Float>(cube)) && background.alignDepth(referenceMetres: 1),
                                   "align the relative photo at the cube")
        let studio = PhotoBackground()
        studio.presentScene(camera: camera)
        let light = PhotoLighting(source: [0.5, 0.5], keyColor: .one, fillColor: .one, fillFraction: 0.15, keyExposure: 16)
        studio.setPhotoLighting(light)
        studio.setPhotoLightingEnabled(true)
        for still in [false, true] {
            let mode = still ? "still" : "preview"
            try await save(background, objects: [object], still: still, edge: still ? 576 : 288, name: "iphone-" + mode)
            try await save(studio, objects: [rear.object, front.object], still: still, edge: still ? 420 : 240, name: "studio-" + mode)
        }
        let final = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(final == sha, "all writes preserve the original HEIC")
        print("Exported D84 and studio HEICs; D84 SHA-256 \(sha); writer PID \(ProcessInfo.processInfo.processIdentifier)")
    }

    // Read only ImageIO and AVFoundation's decoded auxiliary data, independent of the renderer's frame depth.
    struct DecodedMap {
        let width: Int
        let height: Int
        let values: [Float]
        let disparities: [Float]
        let accuracy: AVDepthData.Accuracy

        init?(_ source: CGImageSource, index: Int,
              types: [CFString] = [kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity]) throws {
            guard let dictionary = types.lazy.compactMap({
                CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, $0) as? [AnyHashable: Any]
            }).first else { return nil }
            let data = try AVDepthData(fromDictionaryRepresentation: dictionary)
            accuracy = data.depthDataAccuracy
            let buffer = data.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap
            width = CVPixelBufferGetWidth(buffer)
            height = CVPixelBufferGetHeight(buffer)
            values = try Self.unpack(buffer)
            disparities = try Self.unpack(data.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32).depthDataMap)
        }

        private static func unpack(_ buffer: CVPixelBuffer) throws -> [Float] {
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw PhotoCheckError("Depth read lock") }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw PhotoCheckError("Depth read address") }
            var samples: [Float] = []
            samples.reserveCapacity(width * height)
            for y in 0..<height {
                let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: Float.self)
                samples.append(contentsOf: UnsafeBufferPointer(start: row, count: width))
            }
            return samples
        }

        func index(_ uv: SIMD2<Double>) -> Int { Int(uv.y * Double(height)) * width + Int(uv.x * Double(width)) }
        func point(_ uv: SIMD2<Double>) -> Float { values[index(uv)] }
    }

    private static func open(_ url: URL) throws -> (CGImageSource, Int) {
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "read " + url.lastPathComponent)
        return (source, CGImageSourceGetPrimaryImageIndex(source))
    }

    private static func color(_ pixels: LinearPhotoImage, at uv: SIMD2<Double>) -> SIMD4<Float> {
        let pixel = Int(uv.y * Double(pixels.height)) * pixels.width + Int(uv.x * Double(pixels.width))
        return pixels[pixel]
    }

    private static func luminance(_ pixels: LinearPhotoImage, at uv: SIMD2<Double>) -> Float {
        simd_dot(color(pixels, at: uv), [0.228975, 0.691739, 0.079287, 0])
    }

    static func read(photoURL: URL, outputDirectory: URL) async throws {
        let sha = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(sha == sourceSHA, "independent reader has the same source photo")
        let (source, index) = try open(photoURL)
        let original = try OffscreenCheck.value(try DecodedMap(source, index: index), "original Apple disparity")
        let hdr = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let plate = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, hdr), "independently decode source color")
        let metres = 1 / original.point(cube)
        func readFile(_ name: String) throws -> (LinearPhotoImage, DecodedMap?) {
            let (source, index) = try open(outputDirectory.appendingPathComponent(name + ".heic"))
            let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
            let image = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, options), "decode HDR " + name)
            let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
            try OffscreenCheck.require(image.bitsPerComponent >= 10 && type?.conforms(to: .heic) == true, "HDR HEIC " + name)
            return try (LinearPhotoImage(image), DecodedMap(source, index: index))
        }
        let (unregistered, unsafeMap) = try readFile("unaligned-with-box")
        try OffscreenCheck.require(unsafeMap == nil && unregistered.width == 216, "uncalibrated relative photo with virtual geometry exports color only")
        let (_, relativeMap) = try readFile("relative-photo")
        let relative = try OffscreenCheck.value(relativeMap, "unmodified relative scale on photo-only export")
        try OffscreenCheck.require(relative.accuracy == .relative, "photo-only depth retains relative accuracy")
        for point in [cube, wall, corner] {
            try OffscreenCheck.require(abs(relative.point(point) - original.point(point)) < 0.012, "photo-only relative depth at \(point)")
        }
        print("Unaligned D84: mixed scene has color only; pure photo retains relative cube \(relative.point(cube)), wall \(relative.point(wall))")
        for still in [false, true] {
            let mode = still ? "still" : "preview"
            let (photo, photoAux) = try readFile("iphone-" + mode)
            let map = try OffscreenCheck.value(photoAux, "single HEIC includes iPhone composite depth")
            try OffscreenCheck.require(photo.width == (still ? 432 : 216) && photo.height == (still ? 576 : 288) &&
                                       map.width * photo.height == map.height * photo.width && map.accuracy == .relative, "registered iPhone depth uses scene units and retains source relative accuracy")
            let base = try LinearPhotoImage(plate, width: photo.width, height: photo.height)
            let nearColor = color(photo, at: cube)
            let cubeError = simd_reduce_max(simd_abs(nearColor - color(base, at: cube)))
            let wallChange = simd_reduce_max(simd_abs(color(photo, at: boxOnWall) - color(base, at: boxOnWall)))
            try OffscreenCheck.require(cubeError < 0.06 && nearColor.z > nearColor.x && wallChange > 0.07,
                                       "matching color/depth: photographed blue cube stays in front and virtual box covers wall; cube error \(cubeError), wall change \(wallChange)")
            for point in [cube, wall, corner] {
                let expected = original.point(point) * metres
                try OffscreenCheck.require(abs(map.point(point) - expected) < 0.04, "registered depth at original photo location \(point)")
            }
            try OffscreenCheck.require(abs(map.point(boxOnWall) - 1.20) < 0.035, "virtual front replaces real wall with 1.20 m camera Z")
            // At y=0.5 the front face spans x=0.2333...0.5533. The cube remains visible below it.
            let faceEdges = (0..<map.width).filter { x in
                let p = SIMD2((Double(x) + 0.5) / Double(map.width), 0.5)
                return (0.19...0.60).contains(p.x) && abs(map.point(p) - 1.20) < 0.04
            }
            let left = try OffscreenCheck.value(faceEdges.first, "left depth edge")
            let right = try OffscreenCheck.value(faceEdges.last, "right depth edge")
            let scale: Double = 1.28 / 1.20
            let normalizedLeft: Double = 0.5 - 0.25 * scale
            let normalizedRight: Double = 0.5 + 0.05 * scale
            let predictedLeft = Int(ceil(normalizedLeft * Double(map.width) - 0.5))
            let predictedRight = Int(floor(normalizedRight * Double(map.width) - 0.5))
            let faceError = max(abs(left - predictedLeft), abs(right - predictedRight))
            try OffscreenCheck.require(faceError <= 2,
                                       "depth face edges \(left)...\(right) vs analytic \(predictedLeft)...\(predictedRight)")
            let fromX = Int(Double(photo.width) * 0.49), toX = Int(Double(photo.width) * 0.51)
            let fromY = Int(Double(photo.height) * 0.62), toY = Int(Double(photo.height) * 0.65)
            var peak: Float = 0
            for y in fromY...toY {
                for x in fromX...toX {
                    peak = max(peak, luminance(photo, at: SIMD2((Double(x) + 0.5) / Double(photo.width), (Double(y) + 0.5) / Double(photo.height))))
                }
            }
            try OffscreenCheck.require(peak > 1.02, "real photographed highlight survives depth HEIC export")
            print("iPhone \(mode) \(photo.width)x\(photo.height): cube \(map.point(cube)), box \(map.point(boxOnWall)), wall \(map.point(wall)); box columns \(left)...\(right)/\(map.width), edge error \(faceError) pixels, photo Y \(peak)")

            let (studio, studioAux) = try readFile("studio-" + mode)
            let geom = try OffscreenCheck.value(studioAux, "single HEIC includes pure 3D depth")
            try OffscreenCheck.require(studio.width == (still ? 420 : 240) && studio.height == (still ? 280 : 160) &&
                                       geom.width * studio.height == geom.height * studio.width && geom.accuracy == .absolute, "studio depth and color use the same composition")
            var tested = 0, empty = 0, worst = 0.0
            var frontY: Float = 0
            var expectedNear: [Int] = [], decodedNear: [Int] = []
            var expectedSolid: [Int] = [], decodedSolid: [Int] = []
            for x in 0..<geom.width {
                let uv = SIMD2((Double(x) + 0.5) / Double(geom.width), (Double(geom.height / 2) + 0.5) / Double(geom.height))
                let near = front.distance(at: uv), far = rear.distance(at: uv)
                let z = Double(geom.point(uv))
                let inverseDepth = geom.disparities[geom.index(uv)]
                if near != nil { expectedNear.append(x) }
                if near != nil || far != nil { expectedSolid.append(x) }
                if inverseDepth > 1 / 2.0 { decodedNear.append(x) }
                if inverseDepth > 1 / 3.2 { decodedSolid.append(x) }
                // Sample interiors of each analytic region. Exclude subpixel silhouettes and HEVC edge samples.
                if (0.40...0.58).contains(uv.x) || (0.65...0.72).contains(uv.x) {
                    let expected = try OffscreenCheck.value(near ?? far, "analytic visible box")
                    worst = max(worst, abs(z - expected))
                    try OffscreenCheck.require(z.isFinite && abs(z - expected) < 0.05, "rotated box camera-Z at x=\(uv.x), expected \(expected), got \(z)")
                    if near != nil { frontY = max(frontY, luminance(studio, at: uv)) }
                    tested += 1
                } else if uv.x < 0.25 || uv.x > 0.82 {
                    try OffscreenCheck.require(inverseDepth == 0,
                                               "empty studio ray has zero disparity at x=\(uv.x), got \(inverseDepth)")
                    empty += 1
                }
            }
            var borderError = 0
            for (expected, decoded) in [(expectedNear, decodedNear), (expectedSolid, decodedSolid)] {
                let a = try OffscreenCheck.value(expected.first, "analytic left edge")
                let b = try OffscreenCheck.value(expected.last, "analytic right edge")
                let left = try OffscreenCheck.value(decoded.first, "decoded left edge")
                let right = try OffscreenCheck.value(decoded.last, "decoded right edge")
                borderError = max(borderError, abs(left - a), abs(right - b))
            }
            try OffscreenCheck.require(borderError <= 2, "analytic vs decoded studio edges differ by \(borderError) pixels")
            try OffscreenCheck.require(tested > 10 && empty > 10 && frontY > 1.05, "pure 3D foreground has generated HDR light and aligned depth")
            print("studio \(mode) \(studio.width)x\(studio.height): \(tested) near/far samples, max error \(worst) m, silhouette error \(borderError) pixels, \(empty) empty rays, virtual box Y \(frontY)")
        }
        print("Verified independent file read, PID \(ProcessInfo.processInfo.processIdentifier)")
    }
}
