#if BALLOONBOX_OFFSCREEN
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoSetCheck {
    private struct Box {
        let lower: SIMD3<Double>
        let upper: SIMD3<Double>
    }

    private struct Rendered {
        let image: RGBAImage
        let rays: PhotoTransmissionEvidence
    }

    private struct CameraResult: Encodable {
        let name: String
        let eyeMetres: [Double]
        let centerPixel: [Int]
        let centerOwner: String
        let centerHitMetres: [Double]
        let dimensions: [Int]
        let setRays: Int
        let balloonRaysWithoutSet: Int
        let balloonRaysThroughAperture: Int
        let balloonRaysOccludedBySet: Int
        let maximumSetPointErrorMetres: Double
    }

    private struct Report: Encodable {
        let asset: String
        let components: Int
        let triangles: Int
        let assetDimensionsMetres: [Double]
        let roleRestored: Bool
        let cameras: [CameraResult]
    }

    // These are the authored local bounds after moving the asset pivot from y=1.11 m to zero.
    private static let boxes = [
        Box(lower: [-1.2, -1.11, -0.22], upper: [-0.2, 0.69, 0.22]),
        Box(lower: [0.2, -1.11, -0.22], upper: [1.2, 0.69, 0.22]),
        Box(lower: [-1.2, 0.69, -0.22], upper: [1.2, 1.11, 0.22]),
    ]

    static func run(modelURL: URL, outputDirectory: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let scene = SceneState()
        scene.isPaused = true
        let originalBalloon = try OffscreenCheck.value(scene.selectedObject, "default Heart P3 in the scene")
        let focus: SIMD3<Float> = [0, 1.13, -1.15]
        scene.setPosition(focus, for: originalBalloon.id)
        let balloon = try OffscreenCheck.value(scene.selectedObject, "positioned Heart P3")
        let setID = try await scene.importModel(from: modelURL)
        scene.setPosition([0, 1.11, 0], for: setID)
        scene.setRotation([0, 7, 0], for: setID)
        guard let prop = scene.selectedObject, prop.id == setID, case .imported(let model) = prop.kind else {
            throw OffscreenCheck(step: "ordinary workspace import selects the PhotoSet USDZ")
        }
        let geometry = model.photoParts()
        let components = geometry.parts.count
        let triangles = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(!geometry.isIncomplete && components == 3 && triangles == 36 &&
                                   simd_distance(model.size, [2.4, 2.22, 0.44]) < 0.00001,
                                   "read the three authored fixture meshes in metres")
        try OffscreenCheck.require(!scene.hasPhotographySet && !prop.isPhotographySet,
                                   "a normal USDZ import starts as a prop")

        scene.setPhotographySet(true, for: setID)
        let set = try OffscreenCheck.value(scene.selectedObject, "selected photography set")
        try OffscreenCheck.require(scene.isPaused && scene.hasPhotographySet && set.isPhotographySet &&
                                   scene.selection == setID && set.id == prop.id && set.kind == prop.kind &&
                                   set.position == prop.position && set.rotationDegrees == prop.rotationDegrees &&
                                   set.size == prop.size && scene.objects.count == 2,
                                   "setting the photography role preserves the selected source and edited transform")

        let front = WorkspaceCamera(focus: focus, yaw: 0, tilt: 0, distance: 4.8)
        let side = WorkspaceCamera(focus: focus, yaw: 0.23, tilt: 0, distance: 4.8)
        scene.editorCamera = front
        let photography = PhotoBackground()
        photography.presentScene(camera: scene.editorCamera)
        try OffscreenCheck.require(photography.showsPreview && photography.photo == nil,
                                   "the 3D scene presents the studio without an imported photo")
        photography.setPhotorealistic(true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        var results: [CameraResult] = []
        var previousImage: RGBAImage?
        for (name, camera, centerShouldShowBalloon) in [("front", front, true), ("side", side, false)] {
            scene.editorCamera = camera
            let combined = try await still(photography, objects: scene.objects, camera: scene.editorCamera)
            let isolated = PhotoBackground()
            isolated.presentScene(camera: camera)
            isolated.setPhotorealistic(true)
            let balloonOnly = try await still(isolated, objects: [balloon], camera: camera)
            let setOnly = try await still(isolated, objects: [set], camera: camera)
            let result = try verify(name: name, camera: camera, set: set, balloon: balloon,
                                    combined: combined, balloonOnly: balloonOnly, setOnly: setOnly,
                                    centerShouldShowBalloon: centerShouldShowBalloon)
            if let previousImage {
                try OffscreenCheck.require(previousImage.bytes != combined.image.bytes, "the same 3D scene changes with workspace camera")
            }
            previousImage = combined.image
            results.append(result)
            try write(combined.image, to: outputDirectory.appendingPathComponent("\(name)-scene.png"))
            try write(balloonOnly.image, to: outputDirectory.appendingPathComponent("\(name)-balloon-control.png"))
            try write(setOnly.image, to: outputDirectory.appendingPathComponent("\(name)-set-control.png"))

            photography.setPhotorealistic(false)
            isolated.setPhotorealistic(false)
            let scenePreview = try await preview(photography, objects: scene.objects, camera: scene.editorCamera)
            let foreground = centerShouldShowBalloon ? balloon : set
            let isolatedPreview = try await preview(isolated, objects: [foreground], camera: camera)
            try OffscreenCheck.require(scenePreview[scenePreview.width * scenePreview.height / 2] ==
                                       isolatedPreview[isolatedPreview.width * isolatedPreview.height / 2],
                                       "\(name) lightweight preview has the same center occlusion")
            try write(scenePreview, to: outputDirectory.appendingPathComponent("\(name)-preview.png"))
            photography.setPhotorealistic(true)
            print("\(name) camera: \(result.balloonRaysThroughAperture) balloon rays visible, \(result.balloonRaysOccludedBySet) blocked, center=\(result.centerOwner)")
        }

        scene.setPhotographySet(false, for: setID)
        let restored = !scene.hasPhotographySet && scene.selection == setID && scene.selectedObject == prop
        try OffscreenCheck.require(restored && scene.objects.first(where: { $0.id == balloon.id }) == balloon,
                                   "restoring the prop preserves both subjects and selection")
        let report = Report(asset: modelURL.lastPathComponent, components: components, triangles: triangles,
                            assetDimensionsMetres: coordinates(SIMD3<Double>(model.size)), roleRestored: restored,
                            cameras: results)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("photo-set.json"), options: .atomic)
        print("PhotoSet USDZ and two workspace cameras verified without a window")
    }

    private static func still(_ photography: PhotoBackground, objects: [SceneObject],
                              camera: WorkspaceCamera) async throws -> Rendered {
        let frame = try await photography.render(objects: objects, longestEdge: 241, mode: photography.renderMode,
                                                  captureEvidence: true, workspaceCamera: camera)
        let image = try RGBAImage(frame.image)
        let rays = try OffscreenCheck.value(frame.transmission, "photorealistic center ray evidence")
        try OffscreenCheck.require(frame.incompleteModels.isEmpty && rays.width == image.width && rays.height == image.height,
                                   "complete product frame and ray evidence")
        return Rendered(image: image, rays: rays)
    }

    private static func preview(_ photography: PhotoBackground, objects: [SceneObject],
                                camera: WorkspaceCamera) async throws -> RGBAImage {
        let frame = try await photography.render(objects: objects, longestEdge: 241, mode: photography.renderMode,
                                                  workspaceCamera: camera)
        return try RGBAImage(frame.image)
    }

    private static func verify(name: String, camera: WorkspaceCamera, set: SceneObject, balloon: SceneObject,
                               combined: Rendered, balloonOnly: Rendered, setOnly: Rendered,
                               centerShouldShowBalloon: Bool) throws -> CameraResult {
        let width = combined.rays.width
        let height = combined.rays.height
        let eye = SIMD3<Double>(camera.eye)
        let target = SIMD3<Double>(camera.focus)
        let forward = simd_normalize(target - eye)
        let right = simd_normalize(simd_cross(forward, [0, 1, 0]))
        let up = simd_cross(right, forward)
        let focal = Double(height) * 0.5 / tan(Double(WorkspaceCamera.fieldOfViewDegrees) * .pi / 360)
        let rotation = simd_quatd(angle: Double(set.rotationDegrees.y) * .pi / 180, axis: [0, 1, 0])
        let setOrigin = SIMD3<Double>(set.position)
        let localEye = rotation.inverse.act(eye - setOrigin)
        let geometryPointTolerance = Double(Float.ulpOfOne) * simd_length(setOrigin) * 64

        var setHits = 0
        var balloonHits = 0
        var visible = 0
        var blocked = 0
        var maxPointError = 0.0
        for pixel in 0..<(width * height) {
            let x = (Double(pixel % width) + 0.5 - Double(width) / 2) / focal
            let y = (Double(height) / 2 - Double(pixel / width) - 0.5) / focal
            let direction = simd_normalize(forward + x * right + y * up)
            let localDirection = rotation.inverse.act(direction)
            let boxDepth = boxes.compactMap { hit($0, from: localEye, direction: localDirection) }.min()
            let expectedSet = boxDepth.map { eye + direction * $0 }
            let isolatedSet = setOnly.rays.rays[pixel]
            let isolatedBalloon = balloonOnly.rays.rays[pixel]
            let actual = combined.rays.rays[pixel]
            let balloonDepth = isolatedBalloon?.terminalPoint.map { simd_distance(eye, $0) }
            if let expectedSet {
                setHits += 1
                let observed = try OffscreenCheck.value(isolatedSet?.terminalPoint, "\(name) set control hit at pixel \(pixel)")
                try OffscreenCheck.require(isolatedSet?.terminalObject == set.id, "set control keeps the imported owner")
                maxPointError = max(maxPointError, simd_distance(observed, expectedSet))
            } else {
                try OffscreenCheck.require(isolatedSet == nil, "\(name) set aperture has no surface at pixel \(pixel)")
            }
            if balloonDepth != nil { balloonHits += 1 }
            let setInFront = boxDepth.map { $0 < (balloonDepth ?? .infinity) } ?? false
            let expected = setInFront ? isolatedSet : isolatedBalloon
            let pointsMatch: Bool
            if let actualPoint = actual?.terminalPoint, let expectedPoint = expected?.terminalPoint {
                pointsMatch = simd_distance(actualPoint, expectedPoint) <= geometryPointTolerance
            } else {
                pointsMatch = actual?.terminalPoint == expected?.terminalPoint
            }
            try OffscreenCheck.require(actual?.terminalObject == expected?.terminalObject && pointsMatch,
                                       "\(name) combined scene selects the nearer source surface at pixel \(pixel)")
            if balloonDepth != nil {
                if setInFront { blocked += 1 }
                else { visible += 1 }
            }
        }
        try OffscreenCheck.require(maxPointError <= geometryPointTolerance && setHits > 0 && visible > 0 && blocked > 0,
                                   "\(name) camera matches authored surfaces and shows partial aperture occlusion")

        let center = height / 2 * width + width / 2
        let centerRay = try OffscreenCheck.value(combined.rays.rays[center], "center of the \(name) composition")
        let centerHit = try OffscreenCheck.value(centerRay.terminalPoint, "center point of the \(name) composition")
        try OffscreenCheck.require(balloonOnly.rays.rays[center]?.terminalObject == balloon.id &&
                                   centerRay.terminalObject == (centerShouldShowBalloon ? balloon.id : set.id) &&
                                   combined.image[center] == (centerShouldShowBalloon ? balloonOnly.image[center] : setOnly.image[center]),
                                   "\(name) center color agrees with the nearest geometry")
        return CameraResult(name: name, eyeMetres: coordinates(eye), centerPixel: [width / 2, height / 2],
                            centerOwner: centerShouldShowBalloon ? "balloon" : "set", centerHitMetres: coordinates(centerHit),
                            dimensions: [width, height], setRays: setHits, balloonRaysWithoutSet: balloonHits,
                            balloonRaysThroughAperture: visible, balloonRaysOccludedBySet: blocked,
                            maximumSetPointErrorMetres: maxPointError)
    }

    private static func hit(_ box: Box, from origin: SIMD3<Double>, direction: SIMD3<Double>) -> Double? {
        var near = 0.0
        var far = Double.infinity
        for axis in 0..<3 {
            if direction[axis] == 0 {
                guard origin[axis] >= box.lower[axis], origin[axis] <= box.upper[axis] else { return nil }
                continue
            }
            let first = (box.lower[axis] - origin[axis]) / direction[axis]
            let second = (box.upper[axis] - origin[axis]) / direction[axis]
            near = max(near, min(first, second))
            far = min(far, max(first, second))
        }
        return near <= far ? near : nil
    }

    private static func coordinates(_ vector: SIMD3<Double>) -> [Double] { [vector.x, vector.y, vector.z] }

    private static func write(_ image: RGBAImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "open photo set PNG destination")
        }
        CGImageDestinationAddImage(destination, try image.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write photo set PNG")
    }
}
#endif
