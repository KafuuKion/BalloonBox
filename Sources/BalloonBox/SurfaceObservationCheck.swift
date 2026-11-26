import CryptoKit
import Foundation
import simd

@MainActor
enum SurfaceObservationCheck {
    private static let expectedSHA256 = "2613a7c0cd087e09f5f7c85eeb18eb94c51bcb67e53bb79821312b8b54a3fc4e"
    // Independent ray intersection on the matching USD triangles at the front of the mouth.
    private static let expectedLocalPoint = SIMD3<Float>(0.003911856, -0.040728456, 0.003915827)
    private static let aimLocalPoint = SIMD3<Float>(0.004, -0.041, 0)

    private struct Report: Encodable {
        let assetSHA256: String
        let triangles: Int
        let surfacePoint: SIMD3<Float>
        let localPoint: SIMD3<Float>
        let meshPointErrorMetres: Float
        let offsetFromObjectCenterMetres: Float
        let imageSize: SIMD2<Int>
        let clickedPixel: SIMD2<Double>
        let rgbaSHA256BeforeAndAfterSettingPivot: String
        let eyeBefore: SIMD3<Float>
        let eyeAfterOrbit: SIMD3<Float>
        let orbitRadiusBeforeMetres: Float
        let orbitRadiusAfterMetres: Float
        let orbitPivotPixelError: Double
    }

    static func run(asset: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        scene.isPaused = true
        let other = try OffscreenCheck.value(scene.selectedObject?.id, "the existing selected object")
        scene.setPosition([2, 1.1, 0], for: other)
        let objectID = try await scene.importModel(from: asset, asBalloon: true)
        let objectPosition = SIMD3<Float>(0.24, 0.09, -0.19)
        scene.setPosition(objectPosition, for: objectID)
        scene.setRotation([0, 17, 0], for: objectID)
        scene.selection = other
        let object = try OffscreenCheck.value(scene.workspaceObject(objectID), "the imported Round P balloon")
        guard case .imported(let model) = object.kind else { throw OffscreenCheck(step: "import the genuine Round P asset") }
        let geometry = model.photoParts()
        let triangles = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(model.sceneResource?.sha256 == expectedSHA256 && !geometry.isIncomplete &&
                                   triangles == 279_112, "use all original Round P triangles")
        let originalObjects = scene.workspaceObjects

        var camera = WorkspaceCamera(focus: object.position, yaw: 17 * .pi / 180, tilt: -0.16, distance: 0.18)
        let beforeCamera = camera
        let initialGeometry = try cameraGeometry(camera)
        let aimWorldPoint = object.position + object.orientation.act(aimLocalPoint)
        let pixel = initialGeometry.project(initialGeometry.viewPoint(SIMD3<Double>(aimWorldPoint) - initialGeometry.eye))
        let direction = SIMD3<Float>(initialGeometry.direction(for: pixel))

        let emptyDirection = SIMD3<Float>(initialGeometry.direction(for: [1, 1]))
        let emptyHit = await WorkspaceSurfacePicker.pick(in: scene, origin: camera.eye, direction: emptyDirection)
        try OffscreenCheck.require(emptyHit == nil, "leave empty space without a surface action")
        let hit = await WorkspaceSurfacePicker.pick(in: scene, origin: camera.eye, direction: direction)
        let surface = try OffscreenCheck.value(hit, "pick the actual visible Round P surface")
        try OffscreenCheck.require(surface.objectID == objectID, "pick Round P while another object is selected")
        let point = surface.point

        let localPoint = object.orientation.inverse.act(point - object.position)
        let pointError = simd_distance(localPoint, expectedLocalPoint)
        try OffscreenCheck.require(pointError < 0.00001, "select the actual off-centre mouth surface triangle")
        let radius = simd_distance(camera.eye, point)
        let photo = PhotoBackground()
        photo.presentScene(camera: beforeCamera)
        let before = try await capture(photo, scene: scene, camera: beforeCamera, output: output, name: "observation-before.png")

        camera.observationPivot = point
        scene.setViewCamera(camera)
        let picked = try await capture(photo, scene: scene, camera: camera, output: output, name: "observation-pivot.png")
        try OffscreenCheck.require(camera.eye == beforeCamera.eye && camera.orbitDirection == beforeCamera.orbitDirection &&
                                   before.bytes == picked.bytes, "assign the observation point without changing the current view")

        camera.orbit(yawDelta: 0.42, tiltDelta: 0.18)
        scene.setViewCamera(camera)
        let orbitRadius = simd_distance(camera.eye, point)
        let movedGeometry = try cameraGeometry(camera)
        let orbitPixel = movedGeometry.project(movedGeometry.viewPoint(SIMD3<Double>(point) - movedGeometry.eye))
        let pixelError = simd_distance(pixel, orbitPixel)
        try OffscreenCheck.require(simd_distance(beforeCamera.eye, camera.eye) > 0.04 &&
                                   abs(orbitRadius - radius) < 0.000002 && pixelError < 0.001,
                                   "orbit around the chosen mouth point at a steady radius with the point held in view")
        let after = try await capture(photo, scene: scene, camera: camera, output: output, name: "observation-orbit.png")
        try OffscreenCheck.require(after.bytes != before.bytes && scene.workspaceObjects == originalObjects &&
                                   scene.selection == other, "change the viewing angle while preserving models and selection")
        var framed = camera
        framed.frame(object, aspectRatio: Float(before.width) / Float(before.height))
        try OffscreenCheck.require(framed.focus == object.position && framed.observationPivot == nil,
                                   "restore whole-object framing when explicitly selected")
        let report = Report(assetSHA256: expectedSHA256, triangles: triangles, surfacePoint: point, localPoint: localPoint,
                            meshPointErrorMetres: pointError, offsetFromObjectCenterMetres: simd_length(localPoint),
                            imageSize: [before.width, before.height], clickedPixel: pixel,
                            rgbaSHA256BeforeAndAfterSettingPivot: SHA256.hash(data: Data(before.bytes)).map {
                                String(format: "%02x", $0)
                            }.joined(), eyeBefore: beforeCamera.eye, eyeAfterOrbit: camera.eye,
                            orbitRadiusBeforeMetres: radius, orbitRadiusAfterMetres: orbitRadius,
                            orbitPivotPixelError: pixelError)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("surface-observation.json"), options: .atomic)
        print("Round P mouth observation point and preserved composition verified; orbit moved around the real surface")
    }

    private static func cameraGeometry(_ camera: WorkspaceCamera) throws -> PhotoCameraGeometry {
        try PhotoCameraGeometry(camera: camera, intrinsics: nil, width: 241, height: 161)
    }

    private static func capture(_ photo: PhotoBackground, scene: SceneState, camera: WorkspaceCamera,
                                output: URL, name: String) async throws -> RGBAImage {
        let frame = try await photo.render(objects: scene.workspaceObjects, longestEdge: 241, workspaceCamera: camera)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "render the original Round P surface")
        try PhotoExportSnapshot(frame: frame).writePNG(to: output.appendingPathComponent(name))
        return try RGBAImage(frame.image)
    }
}
