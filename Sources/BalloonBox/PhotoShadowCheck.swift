#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoShadowCheck {
    private struct Frame {
        let image: RGBAImage
        let rays: PhotoTransmissionEvidence
    }

    private struct Scenario: Encodable {
        let name: String
        let estimatedSource: [Double]
        let shadowRayCount: Int
        let shadowPixelsDarkened: Int
        let shadowCentroidX: Double
        let receiverPixelsUnaffected: Int
        let receiverPixelsMismatched: Int
        let backgroundSamplesUnchanged: Int
    }

    private struct Report: Encodable {
        let frameSize: [Int]
        let cameraPosition: [Float]
        let receiverID: String
        let blockerID: String
        let noWindowCreated: Bool
        let scenarios: [Scenario]
        let fillOnlyShadowPixelsRetainingColor: Int
        let depth: Depth?
    }

    private struct Depth: Encodable {
        let frameSize: [Int]
        let photographOccludedPixels: Int
        let visibleReceiverShadowRays: Int
    }

    private struct Result {
        let report: Scenario
        let blocked: Frame
    }

    static func run(outputDirectory: URL, depthPhoto: URL?) async throws {
        let edge = 161
        let receiver = SceneObject(kind: .box, name: "Shadow receiver", position: [0, 0, 0],
                                   size: [1.7, 0.12, 1.35])
        let blocker = SceneObject(kind: .box, name: "Mounted shadow blocker", position: [0, 0.38, 0],
                                  size: [0.30, 0.64, 0.30])
        let camera = WorkspaceCamera(focus: [0, 0.16, 0], yaw: 0, tilt: 0.19, distance: 3.5)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let leftSource = SIMD2<Int>(10, 10)
        let rightSource = SIMD2<Int>(edge - 1 - leftSource.x, leftSource.y)
        let leftURL = outputDirectory.appendingPathComponent("shadow-source-left.png")
        let rightURL = outputDirectory.appendingPathComponent("shadow-source-right.png")
        let leftImage = background(size: edge, source: leftSource)
        let rightImage = background(size: edge, source: rightSource)
        try write(leftImage, to: leftURL)
        try write(rightImage, to: rightURL)

        let photography = PhotoBackground()
        photography.setPhotorealistic(true)
        let leftEstimate = try await estimate(photography, image: leftURL, camera: camera)
        let rightEstimate = try await estimate(photography, image: rightURL, camera: camera)
        try OffscreenCheck.require(leftEstimate.source.x < 0.5 && rightEstimate.source.x > 0.5,
                                   "the paired synthetic photos estimate key lights on opposite sides")

        var results: [Scenario] = []
        let left = try await renderPair(name: "estimated-left", photo: leftURL, settings: leftEstimate,
                                        photography: photography, receiver: receiver, blocker: blocker,
                                        camera: camera, sourceImage: leftImage, outputDirectory: outputDirectory)
        results.append(left.report)
        let right = try await renderPair(name: "estimated-right", photo: rightURL, settings: rightEstimate,
                                         photography: photography, receiver: receiver, blocker: blocker,
                                         camera: camera, sourceImage: rightImage, outputDirectory: outputDirectory)
        results.append(right.report)

        var manual = leftEstimate
        manual.source = rightEstimate.source
        let edited = try await renderPair(name: "manual-right-on-left-photo", photo: leftURL, settings: manual,
                                          photography: photography, receiver: receiver, blocker: blocker,
                                          camera: camera, sourceImage: leftImage, outputDirectory: outputDirectory)
        results.append(edited.report)

        var fillOnly = leftEstimate
        fillOnly.keyColor = .zero
        try await photography.load(from: leftURL, camera: camera)
        photography.setPhotorealistic(true)
        photography.setPhotoLighting(fillOnly)
        photography.setPhotoLightingEnabled(true)
        let fillFrame = try await render(photography, objects: [receiver, blocker], camera: camera)
        let fillShadowCandidates = left.blocked.rays.rays.compactMap { pixel, ray -> Int? in
            guard ray.terminalObject == receiver.id, ray.keyShadowBlocker == blocker.id,
                  let region = neighborhood(pixel, width: edge, height: edge), region.allSatisfy({
                      left.blocked.rays.rays[$0]?.terminalObject == receiver.id &&
                          left.blocked.rays.rays[$0]?.keyShadowBlocker == blocker.id
                  }) else { return nil }
            return pixel
        }
        let fillShadowPixels = fillShadowCandidates.filter {
            let color = fillFrame.image[$0]
            return color == left.blocked.image[$0] && Int(color.x) + Int(color.y) + Int(color.z) > 0
        }
        try OffscreenCheck.require(!fillShadowCandidates.isEmpty && fillShadowPixels.count == fillShadowCandidates.count,
                                   "fill light retains visible color in the cast shadow")
        try write(fillFrame.image, to: outputDirectory.appendingPathComponent("fill-only-shadow.png"))

        let centerX = Double(edge) / 2
        try OffscreenCheck.require(left.report.shadowRayCount > 0 && right.report.shadowRayCount > 0 &&
                                   left.report.shadowCentroidX > centerX && right.report.shadowCentroidX < centerX,
                                   "opposite estimated lights move the mounted box's receiver shadow to opposite sides")
        try OffscreenCheck.require(edited.report.shadowRayCount > 0 && edited.report.shadowCentroidX < centerX,
                                   "manual source placement moves the receiver shadow to the opposite side")

        let depthStats: Depth?
        if let depthPhoto {
            depthStats = try await renderDepthPair(depthPhoto, settings: leftEstimate, photography: photography,
                                                   receiver: receiver, blocker: blocker, camera: camera,
                                                   outputDirectory: outputDirectory)
        } else {
            depthStats = nil
        }
        let report = Report(frameSize: [edge, edge],
                            cameraPosition: [camera.eye.x, camera.eye.y, camera.eye.z],
                            receiverID: receiver.id.uuidString, blockerID: blocker.id.uuidString,
                            noWindowCreated: true, scenarios: results,
                            fillOnlyShadowPixelsRetainingColor: fillShadowPixels.count,
                            depth: depthStats)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("photo-shadows.json"), options: .atomic)
        print("Photo shadows verified without a window: \(results.map(\.shadowRayCount)) receiver rays")
    }

    private static func estimate(_ photography: PhotoBackground, image: URL, camera: WorkspaceCamera) async throws -> PhotoLighting {
        try await photography.load(from: image, camera: camera)
        photography.setPhotorealistic(true)
        return try OffscreenCheck.value(photography.photoLighting, "estimate key light from the synthetic source photo")
    }

    private static func renderPair(name: String, photo: URL, settings: PhotoLighting,
                                   photography: PhotoBackground, receiver: SceneObject, blocker: SceneObject,
                                   camera: WorkspaceCamera, sourceImage: RGBAImage,
                                   outputDirectory: URL) async throws -> Result {
        try await photography.load(from: photo, camera: camera)
        photography.setPhotorealistic(true)
        photography.setPhotoLighting(settings)
        photography.setPhotoLightingEnabled(true)
        let blocked = try await render(photography, objects: [receiver, blocker], camera: camera)
        let clear = try await render(photography, objects: [receiver], camera: camera)
        let report = try compare(name: name, settings: settings, blocked: blocked, clear: clear,
                                 receiver: receiver, blocker: blocker, sourceImage: sourceImage)
        try write(blocked.image, to: outputDirectory.appendingPathComponent("\(name)-blocked.png"))
        try write(clear.image, to: outputDirectory.appendingPathComponent("\(name)-clear.png"))
        return Result(report: report, blocked: blocked)
    }

    private static func renderDepthPair(_ url: URL, settings: PhotoLighting, photography: PhotoBackground,
                                        receiver: SceneObject, blocker: SceneObject, camera: WorkspaceCamera,
                                        outputDirectory: URL) async throws -> Depth {
        try await photography.load(from: url, camera: camera)
        photography.setPhotorealistic(true)
        let photo = try OffscreenCheck.value(photography.photo, "loaded depth photo")
        try OffscreenCheck.require(photo.depth != nil && photography.photoLighting != nil,
                                   "the optional HEIF contains camera depth and a usable light estimate")
        photography.setPhotoLighting(settings)
        photography.setPhotoLightingEnabled(true)
        let objects = [receiver, blocker]
        let beforeAlignment = try await render(photography, objects: objects, camera: camera)
        if photography.needsDepthScale {
            try OffscreenCheck.require(photography.selectReference(at: [0.5, 0.24]) &&
                                       photography.alignDepth(referenceMetres: 1.3), "align the known near HEIF plane")
        }
        let aligned = try await render(photography, objects: objects, camera: camera)
        let source = try RGBAImage(photo.color)
        let hidden = beforeAlignment.rays.rays.keys.filter { aligned.rays.rays[$0] == nil }
        try OffscreenCheck.require(!hidden.isEmpty && hidden.allSatisfy { aligned.image[$0] == source[$0] } &&
                                   aligned.rays.rays.values.contains { $0.terminalObject == receiver.id },
                                   "registered depth restores original photo pixels and leaves visible receiver geometry")
        let shadows = aligned.rays.rays.values.count { $0.terminalObject == receiver.id && $0.keyShadowBlocker == blocker.id }
        try write(aligned.image, to: outputDirectory.appendingPathComponent("depth-shadow.png"))
        return Depth(frameSize: [source.width, source.height], photographOccludedPixels: hidden.count,
                     visibleReceiverShadowRays: shadows)
    }

    private static func compare(name: String, settings: PhotoLighting, blocked: Frame, clear: Frame,
                                receiver: SceneObject, blocker: SceneObject,
                                sourceImage: RGBAImage) throws -> Scenario {
        try pairedGeometry(blocked, clear, receiver: receiver)
        let width = blocked.rays.width
        let height = blocked.rays.height
        try OffscreenCheck.require(width == sourceImage.width && height == sourceImage.height &&
                                   blocked.image.width == width && clear.image.width == width,
                                   "shadow images and center-ray evidence share the photo frame")

        var shadowPixels: [Int] = []
        var changed = 0
        var unshadowed = 0
        var mismatches = 0
        for (pixel, ray) in blocked.rays.rays where ray.terminalObject == receiver.id {
            guard let control = clear.rays.rays[pixel], control.terminalObject == receiver.id,
                  control.terminalPoint == ray.terminalPoint else { continue }
            if ray.keyShadowBlocker == blocker.id {
                shadowPixels.append(pixel)
                if blocked.image[pixel] != clear.image[pixel] { changed += 1 }
            } else if let region = neighborhood(pixel, width: width, height: height), region.allSatisfy({
                blocked.rays.rays[$0]?.terminalObject == receiver.id && blocked.rays.rays[$0]?.keyShadowBlocker == nil &&
                    clear.rays.rays[$0]?.terminalObject == receiver.id
            }) {
                unshadowed += 1
                if blocked.image[pixel] != clear.image[pixel] { mismatches += 1 }
            }
        }
        try OffscreenCheck.require(!shadowPixels.isEmpty && changed > 0,
                                   "the mounted blocker is recorded on receiver rays and changes their image pixels")
        try OffscreenCheck.require(unshadowed > 0 && mismatches == 0,
                                   "unshadowed receiver rays retain their no-blocker color")

        let brightest = (0..<(sourceImage.width * sourceImage.height)).max { lhs, rhs in
            let a = sourceImage[lhs], b = sourceImage[rhs]
            return Int(a.x) + Int(a.y) + Int(a.z) < Int(b.x) + Int(b.y) + Int(b.z)
        }
        let backgroundSamples = Array(Set([0, width - 1, width * height - 1, (height - 1) * width] + [brightest].compactMap { $0 }))
        for pixel in backgroundSamples {
            try OffscreenCheck.require(blocked.rays.rays[pixel] == nil && clear.rays.rays[pixel] == nil &&
                                       blocked.image[pixel] == sourceImage[pixel] && clear.image[pixel] == sourceImage[pixel],
                                       "uncovered synthetic photo pixels remain unchanged")
        }
        let centroid = Double(shadowPixels.reduce(0) { $0 + $1 % width }) / Double(shadowPixels.count)
        return Scenario(name: name, estimatedSource: [settings.source.x, settings.source.y],
                        shadowRayCount: shadowPixels.count, shadowPixelsDarkened: changed,
                        shadowCentroidX: centroid, receiverPixelsUnaffected: unshadowed,
                        receiverPixelsMismatched: mismatches, backgroundSamplesUnchanged: backgroundSamples.count)
    }

    private static func neighborhood(_ pixel: Int, width: Int, height: Int) -> [Int]? {
        let x = pixel % width, y = pixel / width
        guard x > 0, x < width - 1, y > 0, y < height - 1 else { return nil }
        return (-1...1).flatMap { dy in (-1...1).map { dx in pixel + dy * width + dx } }
    }

    private static func pairedGeometry(_ blocked: Frame, _ clear: Frame, receiver: SceneObject) throws {
        try OffscreenCheck.require(blocked.rays.width == clear.rays.width && blocked.rays.height == clear.rays.height,
                                   "blocker and control keep the same frame dimensions")
        for (pixel, ray) in clear.rays.rays where ray.terminalObject == receiver.id {
            guard let current = blocked.rays.rays[pixel], current.terminalObject == receiver.id else { continue }
            try OffscreenCheck.require(current.terminalPoint == ray.terminalPoint,
                                       "the blocker does not change matching receiver intersections")
        }
    }

    private static func render(_ photography: PhotoBackground, objects: [SceneObject],
                               camera: WorkspaceCamera) async throws -> Frame {
        let frame = try await photography.render(objects: objects, mode: photography.renderMode,
                                                  captureEvidence: true, workspaceCamera: camera)
        let image = try RGBAImage(frame.image)
        let rays = try OffscreenCheck.value(frame.transmission, "per-pixel key-shadow evidence")
        try OffscreenCheck.require(frame.incompleteModels.isEmpty && image.width == rays.width && image.height == rays.height,
                                   "production photo renderer returns full geometry and aligned evidence")
        return Frame(image: image, rays: rays)
    }

    private static func background(size: Int, source: SIMD2<Int>) -> RGBAImage {
        var image = RGBAImage(width: size, height: size)
        let radius = 16.0
        let center = SIMD2<Double>(Double(source.x) + 0.5, Double(source.y) + 0.5)
        let dark = SIMD3<Double>(32, 35, 43)
        let bright = SIMD3<Double>(248, 238, 222)
        for y in 0..<size {
            for x in 0..<size {
                let distance = simd_distance(SIMD2(Double(x) + 0.5, Double(y) + 0.5), center)
                let amount = max(0, 1 - distance / radius)
                let falloff = amount * amount
                let rgb = dark + (bright - dark) * falloff
                image[y * size + x] = [UInt8(rgb.x.rounded()), UInt8(rgb.y.rounded()), UInt8(rgb.z.rounded()), 255]
            }
        }
        return image
    }

    private static func write(_ image: RGBAImage, to url: URL) throws {
        let destination = try OffscreenCheck.value(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil),
            "open photo shadow PNG destination"
        )
        CGImageDestinationAddImage(destination, try image.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write photo shadow PNG")
    }
}
#endif
