import Foundation
import simd

@MainActor
enum PhotoGroundLightCheck {
    private struct Sample {
        let name: String
        let sha256: String
        let contactPixel: SIMD2<Double>
        let shadowPixel: SIMD2<Double>
        let renderingSide: Double
    }

    private struct Report: Encodable {
        let file: String
        let sourceSHA256: String
        let contactPixel: [Double]
        let shadowPixel: [Double]
        let estimatedSource: [Double]
        let groundDirectionXZ: [Double]
        let manualElevationDegrees: Double
        let calibratedElevationDegrees: Double
        let virtualContactX: Double
        let estimatedShadowCentroidX: Double?
        let calibratedShadowCentroidX: Double
        let calibratedShadowPixels: Int
        let sameCameraAndManualLightSettings: Bool
        let originalAndClearUnchanged: Bool
    }

    static func run(inputDirectory: URL, outputDirectory: URL) async throws {
        // Picked by inspecting the visible post and its cast shadow in each JPEG.
        let samples = [
            Sample(name: "key-left", sha256: "b276f285f3f97daa574c76e1c0a4e68f5c8628551e33d77025e1aff1251f924f",
                   contactPixel: [282, 291], shadowPixel: [320, 289], renderingSide: 1),
            Sample(name: "key-right", sha256: "e34603b2a56ddb9cf99a41a06305a24c5db928c5a3a098ff1fac03f5e889426e",
                   contactPixel: [282, 291], shadowPixel: [240, 289], renderingSide: -1)
        ]
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        // Same position and aim for both fixtures. Plain JPEGs use the existing camera projection.
        let rise: Float = 1.09, run: Float = 2.67
        let camera = WorkspaceCamera(focus: [0, 0.22, -0.31], yaw: 0, tilt: atan2(rise, run), distance: hypot(rise, run))
        let receiver = try OffscreenCheck.value(PhotoShadowReceiver(first: [0.065, 0.64], second: [0.95, 0.985], height: 0),
                                                "set the known flat floor inside both source photos")
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: nil, width: 512, height: 384)
        let virtualContact = SIMD2<Double>(0.42, 0.89)
        let position = try OffscreenCheck.value(receiver.groundPoint(at: virtualContact, camera: geometry), "place the virtual box on the floor")
        let box = SceneObject(kind: .box, name: "Virtual floor calibration box",
                              position: [Float(position.x), 0.14, Float(position.z)], size: [0.14, 0.28, 0.14])
        var reports: [Report] = []
        for sample in samples {
            let source = inputDirectory.appendingPathComponent("\(sample.name)-photo.jpg")
            let report = try await verify(sample, source: source, output: outputDirectory, camera: camera, geometry: geometry,
                                          floor: receiver, box: box, virtualContactX: virtualContact.x * 512)
            reports.append(report)
            print("\(sample.name): source x=\(report.estimatedSource[0]), calibrated shadow x=\(report.calibratedShadowCentroidX)")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(reports).write(to: outputDirectory.appendingPathComponent("ground-key-report.json"), options: .atomic)
    }

    private static func verify(_ sample: Sample, source: URL, output: URL, camera: WorkspaceCamera,
                               geometry: PhotoCameraGeometry, floor: PhotoShadowReceiver,
                               box: SceneObject, virtualContactX: Double) async throws -> Report {
        let originalSHA256 = try await SceneDocument.Resource.fingerprint(of: source)
        try OffscreenCheck.require(originalSHA256 == sample.sha256, "use the exact original JPEG")
        let photography = PhotoBackground()
        try await photography.load(from: source, camera: camera)
        photography.setPhotorealistic(true)
        let plate = try OffscreenCheck.value(photography.photo, "read the unchanged source photo")
        try OffscreenCheck.require(plate.color.width == 512 && plate.color.height == 384 && !photography.usesPhotoLighting,
                                   "the original photo comes in with the lighting feature still off")
        let estimated = try OffscreenCheck.value(photography.photoLighting, "use the product's original estimate")
        let contact = (sample.contactPixel + 0.5) / geometry.dimensions
        let shadow = (sample.shadowPixel + 0.5) / geometry.dimensions
        photography.setPhotoLightingEnabled(true)
        try OffscreenCheck.require(!photography.applyGroundShadowDirection(from: contact, to: shadow),
                                   "no placement is inferred without a registered floor")
        try OffscreenCheck.require(photography.setShadowReceiver(floor), "register the visible floor")
        let defaultFrame = try await render(photography, box: box, camera: camera)
        try PhotoExportSnapshot(frame: defaultFrame).writePNG(to: output.appendingPathComponent("\(sample.name)-estimated.png"))

        var manual = estimated
        manual.source.y = 0.22
        manual.keyColor = [1, 0.85, 0.72]
        photography.setPhotoLighting(manual)
        let area = PhotoKeyLightArea(diameter: 0, distance: 0.28)
        photography.setKeyLightArea(area)
        let manualDirection = PhotoLighting.Shading(manual, camera: geometry).worldDirection
        let manualFrame = try await render(photography, box: box, camera: camera)
        try OffscreenCheck.require(!photography.applyGroundShadowDirection(from: contact, to: contact) &&
                                   !photography.applyGroundShadowDirection(from: contact, to: contact + [0.25 / 512, 0]) &&
                                   !photography.applyGroundShadowDirection(from: contact, to: [0.01, 0.01]) &&
                                   photography.photoLighting == manual,
                                   "reject the same point and points outside the floor while retaining the settings")
        try OffscreenCheck.require(photography.applyGroundShadowDirection(from: contact, to: shadow),
                                   "apply the visible contact and shadow points through the product action")
        let calibrated = try OffscreenCheck.value(photography.photoLighting, "retain the manually calibrated light")
        let heading = try OffscreenCheck.value(calibrated.groundDirection, "apply a horizontal direction")
        var retained = calibrated
        retained.groundDirection = nil
        let calibratedDirection = PhotoLighting.Shading(calibrated, camera: geometry).worldDirection
        let sameSettings = retained == manual && photography.keyLightArea == area && photography.camera == camera &&
            manualDirection.y == calibratedDirection.y
        try OffscreenCheck.require(sameSettings, "preserve camera, elevation, key/fill colors and source size")

        let calibratedFrame = try await render(photography, box: box, camera: camera)
        try PhotoExportSnapshot(frame: calibratedFrame).writePNG(to: output.appendingPathComponent("\(sample.name)-calibrated.png"))
        let defaultPixels = try shadowPixels(defaultFrame, blocker: box.id)
        let calibratedPixels = try shadowPixels(calibratedFrame, blocker: box.id)
        let calibratedCenter = try OffscreenCheck.value(centroidX(calibratedPixels), "find a visible virtual ground shadow")
        // This expected side is an assertion only. The renderer received the two visual taps above.
        try OffscreenCheck.require(sample.renderingSide * (calibratedCenter - virtualContactX) > 0 &&
                                   sample.renderingSide * heading.x < 0,
                                   "the virtual shadow extends toward the same side as the selected physical shadow")

        let saved = try OffscreenCheck.value(photography.makeDocumentPhotography(), "save the calibrated photo reference")
        let record = try JSONDecoder().decode(SceneDocument.Photography.self, from: JSONEncoder().encode(saved))
        let restored = try await PhotoBackground.prepareDocumentPhotography(record)
        let restoredPhotography = PhotoBackground()
        restoredPhotography.applyDocumentPhotography(restored, workspaceCamera: WorkspaceCamera())
        try OffscreenCheck.require(restoredPhotography.photoLighting == calibrated && restoredPhotography.camera == camera &&
                                   record.resource.sha256 == originalSHA256, "restore the light direction only with its original photo")

        photography.clearGroundShadowDirection()
        let cleared = try await render(photography, box: box, camera: camera)
        let restoredManualPixels = try RGBAImage(manualFrame.image).bytes == RGBAImage(cleared.image).bytes
        let unchangedSource = try await SceneDocument.Resource.fingerprint(of: source) == originalSHA256
        let originalPixels = try RGBAImage(plate.color)
        let newPixels = try RGBAImage(calibratedFrame.image)
        let corners = [0, 511, 383 * 512, 384 * 512 - 1]
        let unchanged = unchangedSource && restoredManualPixels && photography.photoLighting == manual &&
            corners.allSatisfy { originalPixels[$0] == newPixels[$0] }
        try OffscreenCheck.require(unchanged, "leave the source and corners unchanged and restore the exact manual output on clearing")
        return Report(file: source.lastPathComponent, sourceSHA256: originalSHA256,
                      contactPixel: [sample.contactPixel.x, sample.contactPixel.y], shadowPixel: [sample.shadowPixel.x, sample.shadowPixel.y],
                      estimatedSource: [estimated.source.x, estimated.source.y], groundDirectionXZ: [heading.x, heading.y],
                      manualElevationDegrees: asin(manualDirection.y) * 180 / .pi,
                      calibratedElevationDegrees: asin(calibratedDirection.y) * 180 / .pi,
                      virtualContactX: virtualContactX, estimatedShadowCentroidX: centroidX(defaultPixels),
                      calibratedShadowCentroidX: calibratedCenter, calibratedShadowPixels: calibratedPixels.count,
                      sameCameraAndManualLightSettings: sameSettings, originalAndClearUnchanged: unchanged)
    }

    private static func render(_ photography: PhotoBackground, box: SceneObject, camera: WorkspaceCamera) async throws -> PhotoBackground.Frame {
        try await photography.render(objects: [box], mode: photography.renderMode, captureEvidence: true, workspaceCamera: camera)
    }

    private static func shadowPixels(_ frame: PhotoBackground.Frame, blocker: UUID) throws -> [Int] {
        let evidence = try OffscreenCheck.value(frame.transmission, "capture real shadow rays")
        return evidence.rays.compactMap { pixel, ray in ray.receiverShadow?.blocker == blocker ? pixel : nil }
    }

    private static func centroidX(_ pixels: [Int]) -> Double? {
        guard !pixels.isEmpty else { return nil }
        return Double(pixels.reduce(0) { $0 + $1 % 512 }) / Double(pixels.count) + 0.5
    }
}
