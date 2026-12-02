#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import simd

extension PhotoBackground {
    static func checkWithoutWindow(fixtures: URL, output: URL, models: [URL]) async throws {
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
            let image = try await photography.render(objects: scene.objects).image
            let colors = try LinearPhotoImage(image)
            let source = try LinearPhotoImage(photo.color)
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
            photography.presentScene(camera: scene.editorCamera)
            try OffscreenCheck.require(photography.camera == fixedCamera, "photo camera stays fixed after editing camera moves")

            let unaligned = try LinearPhotoImage(await photography.render(objects: scene.objects,
                                                                  workspaceCamera: scene.editorCamera).image)
            photography.selectReference(at: [0.5, anchorY])
            try OffscreenCheck.require(!photography.alignDepth(referenceMetres: 0) && photography.depthScale == nil,
                                       "invalid depth scale preserves unaligned state")
            try OffscreenCheck.require(photography.alignDepth(referenceMetres: 1.25), "single photo reference aligns scale")
            let image = try await photography.render(objects: scene.objects, workspaceCamera: scene.editorCamera).image
            let (occluded, visible) = try checkOcclusion(photo: photo, depth: depth, unaligned: unaligned, image: image)
            if kind == .depth {
                let mode = RenderMode.photorealistic(membranes: [:])
                let bound = try await photography.render(objects: scene.objects, mode: mode)
                let reopened = try await photography.render(objects: scene.objects, mode: mode,
                                                            workspaceCamera: scene.editorCamera)
                let samePixels = try LinearPhotoImage(bound.image) == LinearPhotoImage(reopened.image)
                try OffscreenCheck.require(samePixels,
                                           "registered HEIF still keeps the imported camera after editor orbit")
            }
            try writePreview(image, to: output.appendingPathComponent("\(name)-photo.png"))
            print("\(name): EXIF \(photo.orientation.rawValue), occluded=\(occluded), visible=\(visible)")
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

        for model in models {
            guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
            try await checkImportedPhoto(model: model, photoURL: fixtures.appendingPathComponent("depth.heic"), output: output)
        }
    }

    private static func checkImportedPhoto(model url: URL, photoURL: URL, output: URL) async throws {
        let scene = SceneState()
        scene.isPaused = true
        let balloon = try OffscreenCheck.value(scene.selectedObject, "photo model fixture scene balloon")
        scene.setPosition([20, 1, 1], for: balloon.id)
        let id = try await scene.importModel(from: url)
        guard let imported = scene.selectedObject, case .imported(let model) = imported.kind, imported.id == id else {
            throw OffscreenCheck(step: "selected imported USDZ fixture")
        }
        let geometry = model.photoParts()
        try OffscreenCheck.require(!geometry.isIncomplete && !geometry.parts.isEmpty, "read USDZ triangle geometry")
        var lower = SIMD3<Float>(repeating: .infinity)
        var upper = SIMD3<Float>(repeating: -.infinity)
        for part in geometry.parts {
            lower = part.mesh.positions.reduce(lower, simd_min)
            upper = part.mesh.positions.reduce(upper, simd_max)
        }
        try OffscreenCheck.require(simd_length((upper - lower) - imported.size) < simd_length(imported.size) * 0.0001 &&
                                   simd_length(upper + lower) < simd_length(imported.size) * 0.0001,
                                   "photo mesh uses the centered import bounds in metres")

        let distance = max(2, simd_reduce_max(imported.size) * 3)
        scene.editorCamera.yaw = 0
        scene.editorCamera.tilt = 0
        scene.editorCamera.distance = distance + 1
        scene.setPosition([0, 1, 1], for: id)
        let photography = PhotoBackground()
        try await photography.load(from: photoURL, camera: scene.editorCamera)
        let photo = try OffscreenCheck.value(photography.photo, "photo for imported geometry")
        let depth = try OffscreenCheck.value(photo.depth, "photo for imported geometry has auxiliary depth")
        let flat = try await photography.render(objects: scene.objects)
        let unaligned = try LinearPhotoImage(flat.image)
        try OffscreenCheck.require(flat.incompleteModels.isEmpty, "native photo renders every fixture part")
        if url.deletingPathExtension().lastPathComponent == "ContactPads" {
            let source = try LinearPhotoImage(photo.color)
            let centerX = source.width / 2
            let center = (source.height / 2) * source.width + centerX
            let painted = (0..<(source.width * source.height)).filter { unaligned[$0] != source[$0] }
            try OffscreenCheck.require(unaligned[center] == source[center] &&
                                       painted.contains { $0 % source.width < centerX } &&
                                       painted.contains { $0 % source.width > centerX },
                                       "separate transformed pads leave the photo visible through the gap")
        }
        try OffscreenCheck.require(photography.selectReference(at: [0.5, 0.24]) &&
                                   photography.alignDepth(referenceMetres: Double(distance) * 0.625),
                                   "align known relative depth for the imported fixture")
        let aligned = try await photography.render(objects: scene.objects)
        let (occluded, visible) = try checkOcclusion(photo: photo, depth: depth, unaligned: unaligned, image: aligned.image)
        try writePreview(flat.image, to: output.appendingPathComponent("\(model.name)-flat-photo.png"))
        try writePreview(aligned.image, to: output.appendingPathComponent("\(model.name)-depth-photo.png"))
        scene.setPosition([distance * 0.12, 1, 1], for: id)
        scene.setRotation([12, 18, 0], for: id)
        let moved = try LinearPhotoImage(await photography.render(objects: scene.objects).image)
        let original = try LinearPhotoImage(aligned.image)
        try OffscreenCheck.require(moved != original, "photo refresh uses the edited USDZ pose")
        let faces = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        print("\(model.name): parts=\(geometry.parts.count), triangles=\(faces), occluded=\(occluded), visible=\(visible)")
    }

    private static func checkOcclusion(photo: FixedCameraPhoto, depth: ScreenDepth, unaligned: LinearPhotoImage,
                                       image: CGImage) throws -> (occluded: Int, visible: Int) {
        let source = try LinearPhotoImage(photo.color)
        let aligned = try LinearPhotoImage(image)
        var occluded = 0
        var visible = 0
        for pixel in 0..<(source.width * source.height) where unaligned[pixel] != source[pixel] {
            guard let sample = depth.value(x: pixel % source.width, y: pixel / source.width,
                                           colorWidth: source.width, colorHeight: source.height) else { continue }
            if sample < 1.1 {
                try OffscreenCheck.require(aligned[pixel] == source[pixel], "near HEIF region hides the projected mesh")
                occluded += 1
            } else if sample > 3.9 {
                try OffscreenCheck.require(aligned[pixel] == unaligned[pixel], "mesh stays in front of far HEIF region")
                visible += 1
            }
        }
        try OffscreenCheck.require(occluded > 0 && visible > 0, "projected mesh crosses both HEIF regions")
        return (occluded, visible)
    }

    private static func writePreview(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "open photo PNG destination")
        }
        CGImageDestinationAddImage(destination, try PhotoOutput.sdrPNGImage(image), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write photo PNG")
    }
}
#endif
