import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoAreaLightCheck {
    private static let edge = 241
    private static let assetSHA256 = "2613a7c0cd087e09f5f7c85eeb18eb94c51bcb67e53bb79821312b8b54a3fc4e"

    private struct Frame {
        let image: RGBAImage
        let rays: PhotoTransmissionEvidence
        let seconds: Double
    }

    private struct Render: Encodable {
        let name: String
        let diameterMetres: Double
        let distanceMetres: Double
        let elapsedSeconds: Double
        let shadowCentres: Int
        let partiallyOccludedCentres: Int
        let filmCentres: Int
        let meanFilmDirectTransmission: [Double]?
    }

    private struct Report: Encodable {
        let assetSHA256: String
        let triangles: Int
        let frameSize: [Int]
        let cameraPosition: [Double]
        let sourcePhotoUnchanged: Bool
        let zeroDiameterRestoresHard: Bool
        let noGeometryPreservesPhoto: Bool
        let unchangedCameraFilmPaths: Int
        let borderPixels: Int
        let shadowMarginPixels: Double
        let receiverHeightMetres: Double
        let nearContactEdge: EdgeProfile
        let fartherEdge: EdgeProfile
        let renders: [Render]
    }

    private struct FloorSample {
        let along: Double
        let across: Double
        let visibility: Double
    }

    private struct EdgeProfile: Encodable {
        let alongMillimetres: Double
        let bandHalfWidthMillimetres: Double
        let tenPercentLimitMillimetres: Double
        let ninetyPercentLimitMillimetres: Double
        let transitionWidthMillimetres: Double
    }

    static func run(modelURL: URL, outputDirectory: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let digest = try sha256(modelURL)
        try OffscreenCheck.require(digest == assetSHA256, "use the exact Round P USDZ")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let scene = SceneState()
        scene.isPaused = true
        let modelID = try await scene.importModel(from: modelURL)
        let imported = try OffscreenCheck.value(scene.workspaceObject(modelID), "load the Round P workspace object")
        guard case .imported(let model) = imported.kind else { throw OffscreenCheck(step: "load the original USDZ mesh") }
        let parts = model.photoParts()
        let triangleCount = parts.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(!parts.isIncomplete && triangleCount == 279_112, "load all source Round P triangles")
        scene.setPosition([0, model.size.y / 2, 0], for: modelID)
        let wall = try OffscreenCheck.value(scene.workspaceObject(modelID), "ground the Round P object")

        let camera = WorkspaceCamera(focus: [0, model.size.y * 0.47, 0], yaw: 0, tilt: 0.62, distance: 0.242)
        let receiver = try OffscreenCheck.value(
            PhotoShadowReceiver(first: [0.08, 0.17], second: [0.985, 0.98], height: -0.001), "define the floor on the fixed photo")
        let source = plate()
        let photo = outputDirectory.appendingPathComponent("round-p-area-source.png")
        try write(source, to: photo)
        let sourceHash = try sha256(photo)
        let photography = PhotoBackground()
        try await photography.load(from: photo, camera: camera)
        photography.setPhotorealistic(true)
        photography.setPhotoLightingEnabled(true)
        try OffscreenCheck.require(photography.usesPhotoLighting && photography.setShadowReceiver(receiver),
                                   "register the real floor with an estimated key and fill")
        let defaultArea = photography.keyLightArea
        try OffscreenCheck.require(defaultArea.diameter == 0, "the key has zero diameter on the default photo")
        let hard = try await render(photography, objects: [wall], camera: camera)
        let small = PhotoKeyLightArea(diameter: 0.035, distance: 0.28)
        let large = PhotoKeyLightArea(diameter: 0.085, distance: small.distance)
        photography.setKeyLightArea(small)
        let smallDisk = try await render(photography, objects: [wall], camera: camera)
        photography.setKeyLightArea(large)
        let largeDisk = try await render(photography, objects: [wall], camera: camera)
        let noGeometry = try await render(photography, objects: [], camera: camera)
        photography.setMembraneMaterial(.roundPink, for: modelID)
        photography.setMembraneShadowsEnabled(true)
        let largePink = try await render(photography, objects: [wall], camera: camera)
        let zero = PhotoKeyLightArea(diameter: 0, distance: large.distance)
        photography.setKeyLightArea(zero)
        let hardPink = try await render(photography, objects: [wall], camera: camera)
        photography.setMembraneShadowsEnabled(false)
        photography.setMembraneMaterial(nil, for: modelID)
        let zeroDisk = try await render(photography, objects: [wall], camera: camera)

        let variants = [("hard", hard, defaultArea), ("small-disk", smallDisk, small), ("large-disk", largeDisk, large),
                        ("hard-pink", hardPink, zero), ("large-pink", largePink, large)]
        for (name, frame, _) in variants {
            try write(frame.image, to: outputDirectory.appendingPathComponent("round-p-area-\(name).png"))
        }
        let summaries = variants.map { summarize($0.0, frame: $0.1, settings: $0.2, owner: modelID) }
        try OffscreenCheck.require(summaries[0].shadowCentres > 0 && summaries[0].partiallyOccludedCentres == 0 &&
                                   summaries[1].partiallyOccludedCentres > 0 &&
                                   summaries[2].partiallyOccludedCentres > summaries[1].partiallyOccludedCentres,
                                   "a larger physical source widens the opaque Round P penumbra")
        if let film = summaries.last?.meanFilmDirectTransmission {
            try OffscreenCheck.require(film[0] > film[1] && film[0] > film[2], "area light retains pink direct transmission")
        } else {
            throw OffscreenCheck(step: "measure actual pink membrane path lengths from the disk")
        }
        let unchangedPaths = hardPink.rays.rays.filter { !$0.value.interfaces.isEmpty }
        try OffscreenCheck.require(!unchangedPaths.isEmpty && unchangedPaths.allSatisfy { largePink.rays.rays[$0.key] == $0.value },
                                   "finite direct rays preserve the camera's membrane, reflection, and depth paths")
        let hardRestored = hard.image.bytes == zeroDisk.image.bytes && hard.rays == zeroDisk.rays
        try OffscreenCheck.require(hardRestored && noGeometry.image.bytes == source.bytes,
                                   "zero diameter restores hard output and an unblocked floor preserves the source")
        var borderPixels = Set<Int>()
        for index in 0..<edge {
            borderPixels.insert(index)
            borderPixels.insert((edge - 1) * edge + index)
            borderPixels.insert(index * edge)
            borderPixels.insert(index * edge + edge - 1)
        }
        try OffscreenCheck.require(borderPixels.allSatisfy { pixel in variants.allSatisfy { $0.1.image[pixel] == source[pixel] } },
                                   "all four edges outside the floor receiver preserve the source")
        let shadowMargins = largeDisk.rays.rays.compactMap { pixel, ray -> Double? in
            guard ray.receiverShadow?.blocker == modelID else { return nil }
            let x = Double(pixel % edge) + 0.5, y = Double(pixel / edge) + 0.5
            let lower = receiver.lower * Double(edge), upper = receiver.upper * Double(edge)
            return min(x - lower.x, upper.x - x, y - lower.y, upper.y - y)
        }
        let shadowMargin = try OffscreenCheck.value(shadowMargins.min(), "locate the projected shadow inside the selected floor")
        try OffscreenCheck.require(shadowMargin > 2, "the fixture contains the full soft shadow within the selected floor")
        let sourceUnchanged = try sha256(photo) == sourceHash
        try OffscreenCheck.require(sourceUnchanged, "the original photo file is unchanged")
        let samples = try saveShadowSamples(largeDisk, receiver: receiver, owner: modelID, camera: camera,
            settings: try OffscreenCheck.value(photography.photoLighting, "read active estimate"),
            to: outputDirectory.appendingPathComponent("round-p-area-shadow-samples.csv"))
        let nearContact = try edgeProfile(samples, alongMillimetres: 0)
        let fartherEdge = try edgeProfile(samples, alongMillimetres: 40)
        try OffscreenCheck.require(fartherEdge.transitionWidthMillimetres > nearContact.transitionWidthMillimetres,
                                   "the same Round P shadow has a wider transition farther from the floor contact")

        let report = Report(assetSHA256: digest, triangles: triangleCount, frameSize: [edge, edge],
            cameraPosition: [Double(camera.eye.x), Double(camera.eye.y), Double(camera.eye.z)], sourcePhotoUnchanged: sourceUnchanged,
            zeroDiameterRestoresHard: hardRestored, noGeometryPreservesPhoto: noGeometry.image.bytes == source.bytes,
            unchangedCameraFilmPaths: unchangedPaths.count, borderPixels: borderPixels.count, shadowMarginPixels: shadowMargin,
            receiverHeightMetres: receiver.height,
            nearContactEdge: nearContact, fartherEdge: fartherEdge,
            renders: summaries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("round-p-area-light.json"), options: .atomic)
        print("Round P area key verified without a window: transition widths \(nearContact.transitionWidthMillimetres) / \(fartherEdge.transitionWidthMillimetres) mm")
    }

    private static func render(_ photography: PhotoBackground, objects: [SceneObject], camera: WorkspaceCamera) async throws -> Frame {
        let start = ContinuousClock.now
        let rendered = try await photography.render(objects: objects, mode: photography.renderMode,
                                                    captureEvidence: true, workspaceCamera: camera)
        let duration = start.duration(to: .now).components
        let rays = try OffscreenCheck.value(rendered.transmission, "capture receiver paths from the actual still")
        try OffscreenCheck.require(rendered.incompleteModels.isEmpty, "the complete Round P mesh enters the render")
        return Frame(image: try RGBAImage(rendered.image), rays: rays,
                     seconds: Double(duration.seconds) + Double(duration.attoseconds) / 1e18)
    }

    private static func summarize(_ name: String, frame: Frame, settings: PhotoKeyLightArea, owner: UUID) -> Render {
        let shadows = frame.rays.rays.values.compactMap { $0.receiverShadow?.directLight }.filter { $0.blocker == owner }
        let partial = shadows.count { shadow in
            guard let area = shadow.area else { return false }
            return area.occludedSamples > 0 && area.occludedSamples < area.sampleCount
        }
        let film = shadows.filter { $0.membraneDistance > 0 }
        let mean = film.reduce(SIMD3<Double>.zero) { $0 + $1.transmission } / Double(max(1, film.count))
        return Render(name: name, diameterMetres: settings.diameter, distanceMetres: settings.distance, elapsedSeconds: frame.seconds,
                      shadowCentres: shadows.count, partiallyOccludedCentres: partial, filmCentres: film.count,
                      meanFilmDirectTransmission: film.isEmpty ? nil : [mean.x, mean.y, mean.z])
    }

    private static func saveShadowSamples(_ frame: Frame, receiver: PhotoShadowReceiver, owner: UUID, camera: WorkspaceCamera,
                                          settings: PhotoLighting, to url: URL) throws -> [FloorSample] {
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: nil, width: edge, height: edge)
        let light = PhotoLighting.Shading(settings, camera: geometry).direction
        let axis = light.x * geometry.right + light.y * geometry.up + light.z * geometry.forward
        let away = simd_normalize(SIMD2(-axis.x, -axis.z))
        let across = SIMD2(-away.y, away.x)
        var csv = "pixel_x,pixel_y,along_metres,across_metres,unoccluded_fraction\n"
        var samples: [FloorSample] = []
        for y in 0..<edge {
            for x in 0..<edge {
                let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                let ray = frame.rays.rays[y * edge + x]
                guard ray?.terminalObject == nil, receiver.contains(p / geometry.dimensions) else { continue }
                let direction = geometry.direction(for: p)
                guard let distance = receiver.distance(from: geometry.eye, along: direction) else { continue }
                let point = geometry.eye + distance * direction
                let ground = SIMD2(point.x, point.z)
                let shadow = ray?.receiverShadow?.directLight
                let fraction = shadow?.blocker == owner ? shadow?.area?.unoccludedFraction ?? 0 : 1
                let sample = FloorSample(along: simd_dot(ground, away), across: simd_dot(ground, across), visibility: fraction)
                samples.append(sample)
                csv += "\(x),\(y),\(sample.along),\(sample.across),\(sample.visibility)\n"
            }
        }
        try csv.write(to: url, atomically: true, encoding: .utf8)
        return samples
    }

    private static func edgeProfile(_ samples: [FloorSample], alongMillimetres: Double) throws -> EdgeProfile {
        let halfWidth = 1.7
        let band = samples.filter { $0.across >= 0 && abs(1000 * $0.along - alongMillimetres) <= halfWidth }
        let ten = try OffscreenCheck.value(band.filter { $0.visibility <= 0.1 }.map(\.across).max(), "measure the 10% light limit")
        let ninety = try OffscreenCheck.value(band.filter { $0.visibility <= 0.9 }.map(\.across).max(), "measure the 90% light limit")
        return EdgeProfile(alongMillimetres: alongMillimetres, bandHalfWidthMillimetres: halfWidth,
                           tenPercentLimitMillimetres: 1000 * ten, ninetyPercentLimitMillimetres: 1000 * ninety,
                           transitionWidthMillimetres: 1000 * (ninety - ten))
    }

    private static func plate() -> RGBAImage {
        var image = RGBAImage(width: edge, height: edge)
        for y in 0..<edge {
            for x in 0..<edge {
                let vertical = Double(y) / Double(edge - 1)
                let base = SIMD3(108 + 14 * vertical, 103 + 13 * vertical, 98 + 11 * vertical)
                let distance = simd_length(SIMD2(Double(x) - 32, Double(y) - 32))
                let glow = min(1, max(0, 1.8 - distance / 28))
                let rgb = base + (SIMD3<Double>(250, 240, 224) - base) * glow
                image[y * edge + x] = [UInt8(rgb.x.rounded()), UInt8(rgb.y.rounded()), UInt8(rgb.z.rounded()), 255]
            }
        }
        return image
    }

    private static func sha256(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func write(_ image: RGBAImage, to url: URL) throws {
        let output = try OffscreenCheck.value(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil), "open PNG output")
        CGImageDestinationAddImage(output, try image.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(output), "save Round P area light still")
    }
}
