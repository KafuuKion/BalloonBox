#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoReceiverCheck {
    private static let edge = 241
    private static let receiver = PhotoShadowReceiver(first: [0.12, 0.54], second: [0.88, 0.94], height: 0)!

    private struct Frame {
        let image: RGBAImage
        let rays: PhotoTransmissionEvidence
    }

    private struct Scenario: Encodable {
        let name: String
        let source: [Double]
        let sourceSHA256: String
        let sourceUnchanged: Bool
        let shadowPixels: Int
        let changedShadowPixels: Int
        let shadowCentroidX: Double
        let minimumShadowMultiplier: Double
        let pixelsOutsideReceiver: Int
        let outsideReceiverMismatches: Int
        let unchangedForegroundPixels: Int
        let noBlockerPhotoPixelsUnchanged: Bool
        let defaultAndClearedReceiverMatch: Bool
    }

    private struct Depth: Encodable {
        let frameSize: [Int]
        let accuracy: String
        let unchangedNearPhotoPixels: Int
        let shadowPixelsOccludedByDepth: Int
        let visibleShadowPixels: Int
        let sourceSHA256: String
        let sourceUnchanged: Bool
    }

    private struct Report: Encodable {
        let frameSize: [Int]
        let cameraPosition: [Float]
        let receiverBounds: [[Double]]
        let receiverHeight: Double
        let blockerID: String
        let noWindowCreated: Bool
        let scenarios: [Scenario]
        let depth: Depth?
    }

    static func run(outputDirectory: URL, depthPhoto: URL?) async throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let camera = WorkspaceCamera(focus: [0, 0.16, 0], yaw: 0, tilt: 0.19, distance: 3.5)
        let blocker = SceneObject(kind: .box, name: "Photo receiver shadow blocker", position: [0, 0.32, 0],
                                  size: [0.30, 0.64, 0.30])
        let leftPoint = SIMD2<Int>(32, 34)
        let rightPoint = SIMD2<Int>(edge - 1 - leftPoint.x, leftPoint.y)
        let leftURL = outputDirectory.appendingPathComponent("receiver-source-left.png")
        let rightURL = outputDirectory.appendingPathComponent("receiver-source-right.png")
        let leftImage = floorPhoto(source: leftPoint)
        let rightImage = floorPhoto(source: rightPoint)
        try write(leftImage, to: leftURL)
        try write(rightImage, to: rightURL)

        let photography = PhotoBackground()
        photography.setPhotorealistic(true)
        let leftLighting = try await estimate(photography, photo: leftURL, camera: camera)
        let rightLighting = try await estimate(photography, photo: rightURL, camera: camera)
        try OffscreenCheck.require(leftLighting.source.x < 0.5 && rightLighting.source.x > 0.5,
                                   "mirrored neutral studio photos estimate lights on opposite sides")

        let left = try await runScenario(name: "estimated-left", photoURL: leftURL, source: leftImage,
                                         lighting: leftLighting, photography: photography, camera: camera, blocker: blocker,
                                         outputDirectory: outputDirectory)
        let right = try await runScenario(name: "estimated-right", photoURL: rightURL, source: rightImage,
                                          lighting: rightLighting, photography: photography, camera: camera, blocker: blocker,
                                          outputDirectory: outputDirectory)
        var movedLighting = leftLighting
        movedLighting.source = rightLighting.source
        let moved = try await runScenario(name: "same-photo-moved-right", photoURL: leftURL, source: leftImage,
                                          lighting: movedLighting, photography: photography, camera: camera, blocker: blocker,
                                          outputDirectory: outputDirectory)
        let centerX = Double(edge) / 2
        try OffscreenCheck.require(left.shadowCentroidX > centerX && right.shadowCentroidX < centerX &&
                                   moved.shadowCentroidX < centerX && moved.sourceSHA256 == left.sourceSHA256,
                                   "moving only the light direction on the same source photo moves its receiver shadow")

        let depth: Depth?
        if let depthPhoto {
            depth = try await runDepth(photoURL: depthPhoto, lighting: leftLighting, photography: photography,
                                       camera: camera, blocker: blocker, outputDirectory: outputDirectory)
        } else {
            depth = nil
        }

        let report = Report(frameSize: [edge, edge],
                            cameraPosition: [camera.eye.x, camera.eye.y, camera.eye.z],
                            receiverBounds: [[receiver.lower.x, receiver.lower.y], [receiver.upper.x, receiver.upper.y]],
                            receiverHeight: receiver.height, blockerID: blocker.id.uuidString,
                            noWindowCreated: true, scenarios: [left, right, moved], depth: depth)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("photo-receiver.json"), options: .atomic)
        print("Photo receiver shadows verified without a window: \(left.shadowPixels) / \(right.shadowPixels) / \(moved.shadowPixels) shadow pixels")
    }

    private static func estimate(_ photography: PhotoBackground, photo: URL, camera: WorkspaceCamera) async throws -> PhotoLighting {
        try await photography.load(from: photo, camera: camera)
        photography.setPhotorealistic(true)
        return try OffscreenCheck.value(photography.photoLighting, "estimate light from a synthetic studio photo")
    }

    private static func runScenario(name: String, photoURL: URL, source: RGBAImage, lighting: PhotoLighting,
                                    photography: PhotoBackground, camera: WorkspaceCamera, blocker: SceneObject,
                                    outputDirectory: URL) async throws -> Scenario {
        let sourceHashBefore = try hash(photoURL)
        try await photography.load(from: photoURL, camera: camera)
        photography.setPhotorealistic(true)
        photography.setPhotoLighting(lighting)
        photography.setPhotoLightingEnabled(true)
        try OffscreenCheck.require(photography.camera == camera && photography.setShadowReceiver(nil),
                                   "the no-receiver baseline uses the fixed source camera")
        let baseline = try await render(photography, objects: [blocker], camera: camera)
        try OffscreenCheck.require(baseline.rays.rays.values.allSatisfy({ $0.receiverShadow == nil }),
                                   "the default output has no receiver evidence")
        try OffscreenCheck.require(photography.setShadowReceiver(receiver), "the localized plane is visible in the fixed photo")
        let withReceiver = try await render(photography, objects: [blocker], camera: camera)
        let withoutBlocker = try await render(photography, objects: [], camera: camera)
        try OffscreenCheck.require(photography.setShadowReceiver(nil), "clear the registered plane")
        let cleared = try await render(photography, objects: [blocker], camera: camera)
        try OffscreenCheck.require(baseline.image.bytes == cleared.image.bytes,
                                   "clearing the receiver restores the default output byte for byte")
        let sourceHashAfter = try hash(photoURL)
        try OffscreenCheck.require(sourceHashBefore == sourceHashAfter, "rendering leaves the source photo file unchanged")

        var shadowPixels: [Int] = []
        var changedShadow = 0
        var outsideCount = 0
        var outsideMismatches = 0
        var foregroundPixels = 0
        var minimumMultiplier = 1.0
        for pixel in 0..<(withReceiver.image.width * withReceiver.image.height) {
            let x = pixel % withReceiver.image.width
            let y = pixel / withReceiver.image.width
            let intersectsReceiver = receiverIntersectsPixel(x: x, y: y, width: withReceiver.image.width,
                                                             height: withReceiver.image.height)
            let baselineRay = baseline.rays.rays[pixel]
            let receiverRay = withReceiver.rays.rays[pixel]
            if let receiverShadow = receiverRay?.receiverShadow {
                try OffscreenCheck.require(receiver.contains([Double(x) + 0.5, Double(y) + 0.5] /
                                                                  SIMD2(Double(withReceiver.image.width), Double(withReceiver.image.height))),
                                           "receiver evidence remains inside its registered image rectangle")
                try OffscreenCheck.require(receiverShadow.blocker == blocker.id,
                                           "the localized shadow records the actual scene blocker")
                minimumMultiplier = min(minimumMultiplier, simd_reduce_min(receiverShadow.linearMultiplier))
                shadowPixels.append(pixel)
                if withReceiver.image[pixel] != baseline.image[pixel] { changedShadow += 1 }
            }
            if !intersectsReceiver {
                outsideCount += 1
                if withReceiver.image[pixel] != baseline.image[pixel] { outsideMismatches += 1 }
            }
            if baselineRay?.terminalObject == blocker.id {
                foregroundPixels += 1
                try OffscreenCheck.require(withReceiver.image[pixel] == baseline.image[pixel] &&
                                           receiverRay?.terminalObject == blocker.id,
                                           "the foreground blocker remains unchanged over the photo shadow receiver")
            }
            if !intersectsReceiver {
                try OffscreenCheck.require(withoutBlocker.image[pixel] == source[pixel],
                                           "pixels outside the scene object and receiver preserve the source photo")
            }
        }
        try OffscreenCheck.require(!shadowPixels.isEmpty && changedShadow > 0 && minimumMultiplier < 1,
                                   "the localized receiver records and renders the blocker shadow")
        try OffscreenCheck.require(outsideCount > 0 && outsideMismatches == 0,
                                   "pixels wholly outside the selected receive rectangle stay byte-identical")
        try OffscreenCheck.require(foregroundPixels > 0,
                                   "the scene contains visible foreground pixels over the photo receiver")
        try OffscreenCheck.require(withoutBlocker.image.bytes == source.bytes,
                                   "a receiver with no blocker leaves the photo unchanged")
        try checkPhotoCorners(withReceiver, source: source)

        let centroid = Double(shadowPixels.reduce(0) { $0 + $1 % withReceiver.image.width }) / Double(shadowPixels.count)
        let settings = try OffscreenCheck.value(photography.photoLighting, "active receiver light settings")
        let scenario = Scenario(name: name, source: [settings.source.x, settings.source.y],
                                sourceSHA256: sourceHashBefore, sourceUnchanged: sourceHashBefore == sourceHashAfter,
                                shadowPixels: shadowPixels.count, changedShadowPixels: changedShadow,
                                shadowCentroidX: centroid, minimumShadowMultiplier: minimumMultiplier,
                                pixelsOutsideReceiver: outsideCount,
                                outsideReceiverMismatches: outsideMismatches,
                                unchangedForegroundPixels: foregroundPixels,
                                noBlockerPhotoPixelsUnchanged: withoutBlocker.image.bytes == source.bytes,
                                defaultAndClearedReceiverMatch: baseline.image.bytes == cleared.image.bytes)
        try write(baseline.image, to: outputDirectory.appendingPathComponent("\(name)-default.png"))
        try write(withReceiver.image, to: outputDirectory.appendingPathComponent("\(name)-receiver.png"))
        try write(withoutBlocker.image, to: outputDirectory.appendingPathComponent("\(name)-no-blocker.png"))
        return scenario
    }

    private static func runDepth(photoURL: URL, lighting: PhotoLighting, photography: PhotoBackground,
                                 camera: WorkspaceCamera, blocker: SceneObject,
                                 outputDirectory: URL) async throws -> Depth {
        let sourceHashBefore = try hash(photoURL)
        try await photography.load(from: photoURL, camera: camera)
        photography.setPhotorealistic(true)
        try OffscreenCheck.require(photography.photo?.depth != nil && photography.photoLighting != nil,
                                   "optional receiver occlusion input is a depth photo with a light estimate")
        photography.setPhotoLighting(lighting)
        photography.setPhotoLightingEnabled(true)
        let depthReceiver = try OffscreenCheck.value(
            PhotoShadowReceiver(first: [receiver.lower.x, 0.35], second: receiver.upper, height: receiver.height),
            "the same known plane on the fixed depth photo"
        )
        var depthBlocker = blocker
        // Let the unoccluded shadow straddle the depth discontinuity in the fixture.
        depthBlocker.position.z = -0.53
        let unaligned: Frame?
        if photography.needsDepthScale {
            try OffscreenCheck.require(photography.setShadowReceiver(depthReceiver), "register the depth photo receive plane")
            unaligned = try await render(photography, objects: [depthBlocker], camera: camera)
            try OffscreenCheck.require(photography.setShadowReceiver(nil), "disable the receiver for the aligned control")
            try OffscreenCheck.require(photography.selectReference(at: [0.5, 0.24]) &&
                                       photography.alignDepth(referenceMetres: 1.3), "align the known near HEIF region")
        } else {
            unaligned = nil
        }
        let alignedControl = try await render(photography, objects: [depthBlocker], camera: camera)
        try OffscreenCheck.require(photography.setShadowReceiver(depthReceiver), "the depth photo supports the registered receive plane")
        let frame = try await render(photography, objects: [depthBlocker], camera: camera)
        if let unaligned { try write(unaligned.image, to: outputDirectory.appendingPathComponent("depth-photo-unaligned-receiver.png")) }
        try write(alignedControl.image, to: outputDirectory.appendingPathComponent("depth-photo-default.png"))
        try write(frame.image, to: outputDirectory.appendingPathComponent("depth-photo-receiver.png"))
        let photo = try OffscreenCheck.value(photography.photo, "read the registered depth source")
        let source = try RGBAImage(photo.color)
        let depthMap = try OffscreenCheck.value(photo.depth, "registered depth data")
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: depthMap.intrinsics,
                                               width: source.width, height: source.height)
        var nearOccluded = 0
        var suppressedShadow = 0
        var visibleShadow = 0
        for pixel in 0..<(source.width * source.height) {
            let x = pixel % source.width, y = pixel / source.width
            let direction = geometry.direction(for: [Double(x) + 0.5, Double(y) + 0.5])
            guard receiverIntersectsPixel(x: x, y: y, width: source.width, height: source.height, receiver: depthReceiver),
                  let rawDepth = depthMap.value(x: x, y: y, colorWidth: source.width, colorHeight: source.height),
                  let shadowPlaneDistance = depthReceiver.distance(from: geometry.eye, along: direction) else {
                continue
            }
            let receiverDepth = shadowPlaneDistance * simd_dot(direction, geometry.forward)
            let photoDepth = Double(photography.depthScale ?? 1) * Double(rawDepth)
            if photoDepth < receiverDepth {
                try OffscreenCheck.require(frame.rays.rays[pixel]?.receiverShadow == nil && frame.image[pixel] == alignedControl.image[pixel],
                                           "near registered photo depth occludes the receive-plane shadow")
                if frame.image[pixel] == source[pixel] { nearOccluded += 1 }
                if unaligned?.rays.rays[pixel]?.receiverShadow?.blocker == depthBlocker.id,
                   frame.image[pixel] == source[pixel] { suppressedShadow += 1 }
            } else if frame.rays.rays[pixel]?.receiverShadow?.blocker == depthBlocker.id {
                visibleShadow += 1
            }
        }
        try OffscreenCheck.require(nearOccluded > 0 && visibleShadow > 0 && (unaligned == nil || suppressedShadow > 0),
                                   "registered near/far depth preserves foreground and visible receiver shadow")
        let sourceHashAfter = try hash(photoURL)
        try OffscreenCheck.require(sourceHashBefore == sourceHashAfter, "depth source photo remains unchanged")
        return Depth(frameSize: [source.width, source.height], accuracy: String(describing: depthMap.accuracy),
                     unchangedNearPhotoPixels: nearOccluded, shadowPixelsOccludedByDepth: suppressedShadow,
                     visibleShadowPixels: visibleShadow, sourceSHA256: sourceHashBefore,
                     sourceUnchanged: sourceHashBefore == sourceHashAfter)
    }

    private static func receiverIntersectsPixel(x: Int, y: Int, width: Int, height: Int,
                                                receiver: PhotoShadowReceiver = PhotoReceiverCheck.receiver) -> Bool {
        let lowerX = Double(x) / Double(width), upperX = Double(x + 1) / Double(width)
        let lowerY = Double(y) / Double(height), upperY = Double(y + 1) / Double(height)
        return upperX > receiver.lower.x && lowerX < receiver.upper.x &&
            upperY > receiver.lower.y && lowerY < receiver.upper.y
    }

    private static func checkPhotoCorners(_ frame: Frame, source: RGBAImage) throws {
        let corners = [0, source.width - 1, source.width * source.height - 1, (source.height - 1) * source.width]
        for pixel in corners where !receiverIntersectsPixel(x: pixel % source.width, y: pixel / source.width,
                                                            width: source.width, height: source.height) {
            try OffscreenCheck.require(frame.image[pixel] == source[pixel], "photo corners outside the receive area remain unchanged")
        }
    }

    private static func render(_ photography: PhotoBackground, objects: [SceneObject], camera: WorkspaceCamera) async throws -> Frame {
        let result = try await photography.render(objects: objects, mode: photography.renderMode,
                                                  captureEvidence: true, workspaceCamera: camera)
        let image = try RGBAImage(result.image)
        let rays = try OffscreenCheck.value(result.transmission, "per-pixel registered photo receiver evidence")
        try OffscreenCheck.require(result.incompleteModels.isEmpty && image.width == rays.width && image.height == rays.height,
                                   "photo image and ray evidence share complete frame geometry")
        return Frame(image: image, rays: rays)
    }

    private static func floorPhoto(source: SIMD2<Int>) -> RGBAImage {
        var image = RGBAImage(width: edge, height: edge)
        let center = SIMD2<Double>(Double(source.x) + 0.5, Double(source.y) + 0.5)
        for y in 0..<edge {
            for x in 0..<edge {
                let vertical = Double(y) / Double(edge - 1)
                let grain = Double((x * 17 + y * 31) % 7) - 3
                let base = SIMD3<Double>(108 + 14 * vertical + grain,
                                         103 + 13 * vertical + grain,
                                         98 + 11 * vertical + grain)
                let distance = simd_distance(SIMD2(Double(x) + 0.5, Double(y) + 0.5), center)
                let glow = min(1, max(0, 1.8 - distance / 28))
                let color = base + (SIMD3<Double>(250, 240, 224) - base) * glow
                image[y * edge + x] = [UInt8(color.x.rounded()), UInt8(color.y.rounded()), UInt8(color.z.rounded()), 255]
            }
        }
        return image
    }

    private static func hash(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func write(_ image: RGBAImage, to url: URL) throws {
        let destination = try OffscreenCheck.value(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil),
            "open photo receiver output image"
        )
        CGImageDestinationAddImage(destination, try image.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write photo receiver image")
    }
}
#endif
