import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension PhotoBackground {
    static func checkWithoutWindow(fixtures: URL, output: URL) async throws {
        let scene = SceneState()
        let balloon = try OffscreenCheck.value(scene.selectedObject, "photo fixture scene balloon")
        scene.editorCamera.yaw = 0
        scene.editorCamera.tilt = 0
        scene.editorCamera.distance = 3
        scene.setPosition([0, 1, 1], for: balloon.id)
        let fixedCamera = scene.editorCamera
        let photography = PhotoBackground()
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        for name in ["depth-source.png", "rgb.heic"] {
            try await photography.load(from: fixtures.appendingPathComponent(name), camera: fixedCamera)
            let photo = try OffscreenCheck.value(photography.photo, "ordinary background import")
            try OffscreenCheck.require(photo.depth == nil && photography.showsPreview && photography.depthScale == nil,
                                       "\(name) opens as a flat background")
            let image = try await photography.render(objects: scene.objects)
            let colors = try RGBAImage(image)
            let source = try RGBAImage(photo.color)
            let changed = (0..<(colors.width * colors.height)).count { colors[$0] != source[$0] }
            try OffscreenCheck.require(image.width == photo.color.width && image.height == photo.color.height && changed > 0,
                                       "flat photo keeps its full frame and shows the Heart P3 mesh")
            if name.hasSuffix(".png") { try writePreview(image, to: output.appendingPathComponent("flat-photo.png")) }
            print("\(name): flat photo, \(image.width)x\(image.height), projected pixels=\(changed)")
        }

        for (kind, name, anchorY) in [(FixedCameraPhoto.AuxiliaryKind.depth, "depth", Float(0.24)),
                                     (.disparity, "disparity", Float(0.76))] {
            try await photography.load(from: fixtures.appendingPathComponent("\(name).heic"), camera: fixedCamera)
            let photo = try OffscreenCheck.value(photography.photo, "HEIF with auxiliary image")
            let depth = try OffscreenCheck.value(photo.depth, "usable auxiliary depth")
            try OffscreenCheck.require(photo.auxiliaryKind == kind && photography.needsDepthScale && photography.depthScale == nil,
                                       "\(name) opens with unaligned relative depth")
            scene.editorCamera.yaw += 0.5
            photography.showsPreview = false
            photography.showsPreview = true
            try OffscreenCheck.require(photography.camera == fixedCamera, "photo camera stays fixed after editing camera moves")

            let source = try RGBAImage(photo.color)
            let unaligned = try RGBAImage(await photography.render(objects: scene.objects))
            photography.selectReference(at: [0.5, anchorY])
            try OffscreenCheck.require(!photography.alignDepth(referenceMetres: 0) && photography.depthScale == nil,
                                       "invalid depth scale preserves unaligned state")
            try OffscreenCheck.require(photography.alignDepth(referenceMetres: 1.25), "single photo reference aligns scale")
            let image = try await photography.render(objects: scene.objects)
            let aligned = try RGBAImage(image)
            var foregroundRetained = 0
            var behindForeground = 0
            for pixel in 0..<(source.width * source.height) where unaligned[pixel] != source[pixel] {
                guard let sample = depth.value(x: pixel % source.width, y: pixel / source.width,
                                               colorWidth: source.width, colorHeight: source.height) else { continue }
                if sample < 1.1 {
                    try OffscreenCheck.require(aligned[pixel] == source[pixel], "near HEIF region hides the balloon")
                    behindForeground += 1
                } else if sample > 3.9 {
                    try OffscreenCheck.require(aligned[pixel] == unaligned[pixel], "balloon stays in front of far HEIF region")
                    foregroundRetained += 1
                }
            }
            try OffscreenCheck.require(behindForeground > 0 && foregroundRetained > 0,
                                       "real projected Heart P3 mesh crosses both HEIF regions")
            try writePreview(image, to: output.appendingPathComponent("\(name)-photo.png"))
            print("\(name): EXIF \(photo.orientation.rawValue), occluded=\(behindForeground), visible=\(foregroundRetained)")
        }

        let existing = photography.filename
        do {
            try await photography.load(from: fixtures.appendingPathComponent("missing-\(UUID().uuidString).png"), camera: scene.editorCamera)
            throw OffscreenCheck(step: "missing file must fail")
        } catch is PhotoCheckError {
            try OffscreenCheck.require(photography.filename == existing && photography.camera == fixedCamera,
                                       "failed import preserves the previous background")
        }
        photography.remove()
        try OffscreenCheck.require(photography.photo == nil && !photography.showsPreview && photography.depthScale == nil,
                                   "removing the background clears the session preview")
        print("Photo import, fixed camera, scale, replacement and removal verified without a window")
    }

    private static func writePreview(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "open photo PNG destination")
        }
        CGImageDestinationAddImage(destination, image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write photo PNG")
    }
}
