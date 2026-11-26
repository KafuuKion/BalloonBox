import CryptoKit
import Foundation
import simd

@MainActor
enum DonutCameraCheck {
    private static let assetSHA256 = "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5"
    private static let aspectRatio: Float = 1.5
    private static let wheelStep: Float = -0.065
    // The r866 replay receipt locates the aperture and adjacent solid ring in centered asset space.
    private static let aperture: SIMD3<Float> = [0, 0.012002504, 0]
    private static let ring: SIMD3<Float> = [0.013442916, 0.012002504, 0]

    private struct CameraTrace: Encodable {
        let startingDistanceMetres: Float
        let framed: SceneDocument.Camera
        let zoomDistancesMetres: [Float]
        let composed: SceneDocument.Camera
    }

    private struct HoleResult: Encodable {
        let imageSize: SIMD2<Int>
        let donutPixels: Int
        let witnessThroughPixels: Int
        let witnessBehindRingControlPixels: Int
        let witnessBehindRingVisiblePixels: Int
    }

    private struct DepthResult: Encodable {
        let camera: SceneDocument.Camera
        let imageSize: SIMD2<Int>
        let rgbaSHA256: String
    }

    private struct Report: Encodable {
        let assetSHA256: String
        let triangles: Int
        let assetSizeMetres: SIMD3<Float>
        let donutCamera: CameraTrace
        let heartCamera: CameraTrace
        let largerSetCamera: CameraTrace
        let hole: HoleResult
        let fixedDepth: DepthResult?
    }

    static func run(asset: URL, output: URL, depthPhoto: URL? = nil) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        scene.isPaused = true
        let heart = try OffscreenCheck.value(scene.selectedObject, "the ordinary workspace balloon")
        let importedID = try await scene.importModel(from: asset, asBalloon: true)
        let donut = try OffscreenCheck.value(scene.selectedObject, "the selected Donut P r866")
        guard case .imported(let model) = donut.kind else { throw OffscreenCheck(step: "import the genuine Donut USDZ") }
        let geometry = model.photoParts()
        let triangles = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(donut.id == importedID && donut.importedAsBalloon && donut.fixed &&
                                   model.sceneResource?.sha256 == assetSHA256 &&
                                   !geometry.isIncomplete && triangles == 911_240, "import the fixed r866 Donut and all its original faces")

        let donutTrace = try operateCamera(for: donut)
        let heartTrace = try operateCamera(for: heart)
        let largerSet = SceneObject(kind: .box, name: "Large scale camera control",
                                    position: [0, 1.11, 0], size: [2.4, 2.22, 0.44])
        let setTrace = try operateCamera(for: largerSet)
        let close = donutTrace.composed.value
        try OffscreenCheck.require(close.distance < 2 * simd_reduce_max(donut.size) &&
                                   donutTrace.framed.distance < heartTrace.framed.distance &&
                                   heartTrace.framed.distance < setTrace.framed.distance &&
                                   close.distance < heartTrace.composed.distance &&
                                   heartTrace.composed.distance < setTrace.composed.distance,
                                   "the same framing and zoom controls adapt to small, ordinary and larger targets")

        scene.setViewCamera(close)
        let photo = PhotoBackground()
        photo.presentScene(camera: scene.editorCamera)
        let hole = try await checkHole(donut: donut, photo: photo, camera: scene.editorCamera, output: output)
        let fixedDepth: DepthResult?
        if let depthPhoto {
            fixedDepth = try await checkFixedDepth(depthPhoto, heart: heart, changedCamera: close, output: output)
        } else {
            fixedDepth = nil
        }
        let report = Report(assetSHA256: assetSHA256, triangles: triangles, assetSizeMetres: donut.size,
                            donutCamera: donutTrace, heartCamera: heartTrace, largerSetCamera: setTrace,
                            hole: hole, fixedDepth: fixedDepth)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("donut-camera.json"), options: .atomic)
        print("Donut close-up at \(close.distance * 1000) mm: \(hole.witnessThroughPixels) witness pixels through the hole; none behind the ring")
    }

    private static func operateCamera(for object: SceneObject) throws -> CameraTrace {
        var camera = WorkspaceCamera(yaw: 0, tilt: 0)
        let startingDistance = camera.distance
        camera.frame(object, aspectRatio: aspectRatio)
        let framed = SceneDocument.Camera(camera)
        var samples = [camera.distance]
        for _ in 0..<5 {
            let previous = camera.distance
            camera.zoom(logarithmicDelta: wheelStep, target: object)
            try OffscreenCheck.require(camera.distance > 0 && camera.distance < previous && camera.focus == object.position,
                                       "each ordinary wheel increment approaches the framed target smoothly")
            samples.append(camera.distance)
        }
        let close = SceneDocument.Camera(camera)
        camera.zoom(logarithmicDelta: -wheelStep, target: object)
        try OffscreenCheck.require(abs(camera.distance - samples[samples.count - 2]) <= 4 * camera.distance.ulp,
                                   "a wheel increment out retraces the preceding increment at each scale")
        return CameraTrace(startingDistanceMetres: startingDistance, framed: framed,
                           zoomDistancesMetres: samples, composed: close)
    }

    private static func checkHole(donut: SceneObject, photo: PhotoBackground, camera: WorkspaceCamera,
                                  output: URL) async throws -> HoleResult {
        let apertureWitness = witness(behind: donut.position + aperture, eye: camera.eye)
        let ringWitness = witness(behind: donut.position + ring, eye: camera.eye)
        let empty = try await render([], photo: photo, camera: camera)
        let donutOnly = try await render([donut], photo: photo, camera: camera, to: output.appendingPathComponent("donut-only.png"))
        let isolatedAperture = try await render([apertureWitness], photo: photo, camera: camera)
        let isolatedRing = try await render([ringWitness], photo: photo, camera: camera)
        let through = try await render([donut, apertureWitness], photo: photo, camera: camera,
                                       to: output.appendingPathComponent("donut-through-hole.png"))
        let behind = try await render([donut, ringWitness], photo: photo, camera: camera,
                                      to: output.appendingPathComponent("donut-behind-ring.png"))

        let pixels = 0..<(empty.width * empty.height)
        let aperturePixels = pixels.filter { isolatedAperture[$0] != empty[$0] }
        let ringPixels = pixels.filter { isolatedRing[$0] != empty[$0] }
        let changedThrough = pixels.filter { through[$0] != donutOnly[$0] }
        let changedBehind = pixels.filter { behind[$0] != donutOnly[$0] }
        let donutPixels = pixels.count(where: { donutOnly[$0] != empty[$0] })
        try OffscreenCheck.require(donutPixels > 0 && !aperturePixels.isEmpty && !ringPixels.isEmpty &&
                                   changedThrough == aperturePixels && changedBehind.isEmpty &&
                                   aperturePixels.allSatisfy { through[$0] == isolatedAperture[$0] },
                                   "the blue witness is visible only through the real aperture and fully hidden by the ring")
        return HoleResult(imageSize: [empty.width, empty.height], donutPixels: donutPixels,
                          witnessThroughPixels: changedThrough.count, witnessBehindRingControlPixels: ringPixels.count,
                          witnessBehindRingVisiblePixels: changedBehind.count)
    }

    private static func witness(behind target: SIMD3<Float>, eye: SIMD3<Float>) -> SceneObject {
        let ray = target - eye
        let position = target + (0.04 / -ray.z) * ray
        return SceneObject(kind: .box, name: "4 mm witness", position: position, size: .init(repeating: 0.004))
    }

    private static func render(_ objects: [SceneObject], photo: PhotoBackground, camera: WorkspaceCamera,
                               to url: URL? = nil) async throws -> RGBAImage {
        let frame = try await photo.render(objects: objects, longestEdge: 241, workspaceCamera: camera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render all geometry through product photography")
        if let url { try PhotoExportSnapshot(frame: frame).writePNG(to: url) }
        return try RGBAImage(frame.image)
    }

    private static func checkFixedDepth(_ url: URL, heart original: SceneObject, changedCamera: WorkspaceCamera,
                                        output: URL) async throws -> DepthResult {
        let fixed = WorkspaceCamera(focus: [0, 1, 0], yaw: 0, tilt: 0, distance: 3)
        let photo = PhotoBackground()
        try await photo.load(from: url, camera: fixed)
        try OffscreenCheck.require(photo.photo?.depth != nil, "load the known fixed-camera depth HEIF")
        if photo.needsDepthScale {
            try OffscreenCheck.require(photo.selectReference(at: [0.5, 0.24]) && photo.alignDepth(referenceMetres: 1.25),
                                       "register the relative-depth fixture")
        }
        var heart = original
        heart.position = [0, 1, 1]
        let before = try await render([heart], photo: photo, camera: fixed)
        let background = try await render([], photo: photo, camera: fixed)
        photo.presentScene(camera: changedCamera)
        let after = try await render([heart], photo: photo, camera: changedCamera,
                                     to: output.appendingPathComponent("fixed-depth-camera.png"))
        try OffscreenCheck.require(changedCamera != fixed && photo.camera == fixed &&
                                   before.bytes != background.bytes && before.bytes == after.bytes,
                                   "the loaded HEIF keeps its camera and nonempty composition while the workspace approaches a subject")
        let rgbaDigest = SHA256.hash(data: Data(after.bytes)).map { String(format: "%02x", $0) }.joined()
        return DepthResult(camera: SceneDocument.Camera(photo.camera), imageSize: [after.width, after.height],
                           rgbaSHA256: rgbaDigest)
    }
}
