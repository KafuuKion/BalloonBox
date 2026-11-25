import CryptoKit
import Foundation
import Metal
import RealityKit
import simd

@MainActor
enum ImportedBalloonCheck {
    private struct Source: Decodable {
        let dst_sha: String
        let dst_bytes: Int
        let mesh_points: Int
        let faces: Int
        let points_f32_sha: String
        let normals_f32_sha: String
        let triangles_u32_sha: String
        let bbox_world_extent: [Double]
        let relative_mouth: [Double]
    }

    private struct GeometryReport: Encodable {
        let vertices: Int
        let normals: Int
        let triangles: Int
        let nativePositionSHA256: String
        let nativeNormalSHA256: String
        let nativeOrderedTriangleSHA256: String
        let sizeMetres: [Double]
        let cloneCentreMetres: [Double]
        let mouthAnchorMetres: [Double]
        let mouthAxis: [Double]
        let nativeToPhotoMaxPositionErrorMetres: Double
        let nativeToPhotoMaxNormalError: Double
    }

    private struct PhotoReport: Encodable {
        let sizePixels: [Int]
        let cameraEyeMetres: [Double]
        let previewForegroundPixels: Int
        let stillForegroundPixels: Int
        let centreHitMetres: [Double]
        let centreRayErrorMetres: Double
    }

    private struct Report: Encodable {
        let asset: String
        let assetSHA256: String
        let metalDevice: String
        let importedCentreMetres: [Double]
        let pausedCentreMetres: [Double]
        let pausedAnglesDegrees: [Double]
        let releasedCentreMetres: [Double]
        let repinnedCentreMetres: [Double]
        let geometry: GeometryReport
        let photography: PhotoReport
    }

    static func run(asset: URL, reference: URL, outputDirectory: URL) async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let source = try JSONDecoder().decode(Source.self, from: Data(contentsOf: reference))
        let bytes = try Data(contentsOf: asset, options: .mappedIfSafe)
        let hash = sha256(bytes)
        try OffscreenCheck.require(bytes.count == source.dst_bytes && hash == source.dst_sha, "USDZ matches its source receipt")

        let scene = SceneState()
        try OffscreenCheck.require(!scene.isPaused, "workspace physics starts running")
        let id = try await scene.importModel(from: asset, asBalloon: true)
        let imported = try OffscreenCheck.value(scene.selectedObject, "selected imported balloon")
        guard case .imported(let model) = imported.kind else { throw OffscreenCheck(step: "selected USDZ preserves native model") }
        try OffscreenCheck.require(imported.id == id && imported.isBalloon && imported.fixed && !scene.isPaused,
                                   "import selects a fixed balloon without pausing physics")

        scene.advance(by: 0.1)
        try OffscreenCheck.require(scene.selectedObject?.position == imported.position, "fixed centre does not fall")
        let (geometry, mesh) = try verifyGeometry(model, source: source)
        try OffscreenCheck.require(imported.size == model.size, "balloon uses native dimensions")
        scene.setExperimentalMembrane(true, for: id)
        scene.setPhotographySet(true, for: id)
        try OffscreenCheck.require(scene.membrane(for: id) == nil && scene.selectedObject?.isPhotographySet == false,
                                   "source balloon keeps its static geometry and balloon role")

        let placed: SIMD3<Float> = [0.57, 1.31, -0.21]
        let angles: SIMD3<Float> = [5, 16, -7]
        scene.isPaused = true
        scene.setFixed(false, for: id)
        scene.setPosition(placed, for: id)
        scene.setRotation(angles, for: id)
        scene.advance(by: 0.1)
        let paused = try OffscreenCheck.value(scene.selectedObject, "placed balloon")
        try OffscreenCheck.require(!paused.fixed && paused.position == placed && paused.rotationDegrees == angles,
                                   "paused workspace permits an unfixed balloon to be placed and rotated")

        scene.isPaused = false
        scene.advance(by: 0.1)
        let released = try OffscreenCheck.value(scene.selectedObject, "released balloon")
        try OffscreenCheck.require(released.position.x == placed.x && released.position.y < placed.y &&
                                   released.position.z == placed.z && released.rotationDegrees == angles,
                                   "resumed physics lets the unfixed balloon fall")
        scene.setFixed(true, for: id)
        scene.advance(by: 0.1)
        let repinned = try OffscreenCheck.value(scene.selectedObject, "fixed balloon after resuming")
        try OffscreenCheck.require(repinned.fixed && repinned.position == released.position && repinned.kind == imported.kind,
                                   "fixing the centre again preserves the same native source")

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let photo = try await verifyPhotography(repinned, mesh: mesh, outputDirectory: outputDirectory)
        let report = Report(asset: asset.lastPathComponent, assetSHA256: hash, metalDevice: device.name,
                            importedCentreMetres: coordinates(imported.position), pausedCentreMetres: coordinates(paused.position),
                            pausedAnglesDegrees: coordinates(paused.rotationDegrees), releasedCentreMetres: coordinates(released.position),
                            repinnedCentreMetres: coordinates(repinned.position), geometry: geometry, photography: photo)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("imported-balloon.json"), options: .atomic)
        print("Imported balloon: \(geometry.vertices) vertices, \(geometry.triangles) triangles, \(photo.stillForegroundPixels) still pixels, centre ray error \(photo.centreRayErrorMetres) m")
    }

    private static func verifyGeometry(_ model: ImportedModel, source: Source) throws -> (GeometryReport, PhotoMesh) {
        let tolerance: Float = 2e-6
        let expectedSize = try vector(source.bbox_world_extent)
        let expectedMouth = try vector(source.relative_mouth)
        let clone = model.makeEntity()
        let bounds = clone.visualBounds(relativeTo: clone)
        try OffscreenCheck.require(simd_distance(model.size, expectedSize) < tolerance &&
                                   simd_distance(bounds.extents, expectedSize) < tolerance && simd_length(bounds.center) < tolerance,
                                   "native USDZ uses source metres and a centred visual pivot")

        var meshNodes: [Entity] = []
        var mouthNodes: [Entity] = []
        var pending = [clone]
        while let node = pending.popLast() {
            if node.components[ModelComponent.self] != nil { meshNodes.append(node) }
            if node.name == "MouthAnchor" { mouthNodes.append(node) }
            pending.append(contentsOf: node.children)
        }
        try OffscreenCheck.require(meshNodes.count == 1 && mouthNodes.count == 1, "native clone contains the mesh and its independent mouth anchor")
        let body = meshNodes[0], mouth = mouthNodes[0]
        let mouthPosition = mouth.position(relativeTo: clone)
        let axis = mouth.transformMatrix(relativeTo: clone).columns.1
        let mouthAxis = simd_normalize(SIMD3(axis.x, axis.y, axis.z))
        try OffscreenCheck.require(mouth !== body && mouth.parent === body.parent &&
                                   mouth.components[ModelComponent.self] == nil &&
                                   simd_distance(mouthPosition, expectedMouth) < tolerance &&
                                   simd_distance(mouthAxis, [0, 1, 0]) < tolerance,
                                   "MouthAnchor is a non-mesh sibling at its source pose")

        let component = try OffscreenCheck.value(body.components[ModelComponent.self], "native mesh component")
        let contents = component.mesh.contents
        try OffscreenCheck.require(contents.instances.count == 1, "native source has one mesh instance")
        let instance = try OffscreenCheck.value(contents.instances.first, "native mesh instance")
        let nativeModel = try OffscreenCheck.value(contents.models.first { $0.id == instance.model }, "native model")
        try OffscreenCheck.require(nativeModel.parts.count == 1, "native mesh has one part")
        let part = try OffscreenCheck.value(nativeModel.parts.first, "native mesh part")
        let nativePositions = part.positions.elements
        let nativeNormals = try OffscreenCheck.value(part.normals?.elements, "native normals")
        let nativeIndices = try OffscreenCheck.value(part.triangleIndices?.elements, "native triangle indices")
        let photoParts = model.photoParts()
        try OffscreenCheck.require(!photoParts.isIncomplete && photoParts.parts.count == 1, "complete photo geometry for the native model")
        let mesh = photoParts.parts[0].mesh
        let normals = try OffscreenCheck.value(mesh.normals, "photography normals")
        try OffscreenCheck.require(nativePositions.count == source.mesh_points && nativePositions.count == mesh.positions.count &&
                                   nativeNormals.count == source.mesh_points && nativeNormals.count == normals.count &&
                                   nativeIndices.count == source.faces * 3 && mesh.indices == nativeIndices &&
                                   nativeIndices.allSatisfy { $0 < nativePositions.count },
                                   "native and photography preserve all source vertices, normals and valid ordered triangles")
        let positionHash = packedSHA256(nativePositions.flatMap { [$0.x, $0.y, $0.z] })
        let normalHash = packedSHA256(nativeNormals.flatMap { [$0.x, $0.y, $0.z] })
        let triangleHash = packedSHA256(nativeIndices)
        try OffscreenCheck.require(positionHash == source.points_f32_sha && normalHash == source.normals_f32_sha &&
                                   triangleHash == source.triangles_u32_sha,
                                   "native ordered positions, normals and oriented triangles exactly match the source mesh")

        let transform = body.transformMatrix(relativeTo: clone) * instance.transform
        let (x, y, z, _) = transform.columns
        let linear = simd_float3x3([x.x, x.y, x.z], [y.x, y.y, y.z], [z.x, z.y, z.z])
        let normalTransform = linear.inverse.transpose
        var maxPositionError: Float = 0
        var maxNormalError: Float = 0
        for index in nativePositions.indices {
            let point = nativePositions[index]
            let local = transform * SIMD4(point.x, point.y, point.z, 1)
            maxPositionError = max(maxPositionError, simd_distance(mesh.positions[index], [local.x, local.y, local.z]))
            maxNormalError = max(maxNormalError, simd_distance(normals[index], normalTransform * nativeNormals[index]))
        }
        try OffscreenCheck.require(maxPositionError < tolerance && maxNormalError < tolerance,
                                   "photography reads the same transformed vertices and normals as the clone")
        return (GeometryReport(vertices: nativePositions.count, normals: nativeNormals.count, triangles: nativeIndices.count / 3,
                               nativePositionSHA256: positionHash, nativeNormalSHA256: normalHash,
                               nativeOrderedTriangleSHA256: triangleHash,
                               sizeMetres: coordinates(model.size), cloneCentreMetres: coordinates(bounds.center),
                               mouthAnchorMetres: coordinates(mouthPosition), mouthAxis: coordinates(mouthAxis),
                               nativeToPhotoMaxPositionErrorMetres: Double(maxPositionError),
                               nativeToPhotoMaxNormalError: Double(maxNormalError)), mesh)
    }

    private static func verifyPhotography(_ balloon: SceneObject, mesh: PhotoMesh, outputDirectory: URL) async throws -> PhotoReport {
        let camera = WorkspaceCamera(focus: balloon.position, yaw: 0.43, tilt: 0.07, distance: 0.86)
        let photography = PhotoBackground()
        photography.presentScene(camera: camera)
        let empty = try await photography.render(objects: [], longestEdge: 241)
        let preview = try await photography.render(objects: [balloon], longestEdge: 241)
        photography.setPhotorealistic(true)
        let still = try await photography.render(objects: [balloon], longestEdge: 241, mode: photography.renderMode, captureEvidence: true)
        let background = try RGBAImage(empty.image)
        let light = try RGBAImage(preview.image)
        let realistic = try RGBAImage(still.image)
        let width = background.width, height = background.height
        let count = width * height, centre = width * (height / 2) + width / 2
        try OffscreenCheck.require(light.width == width && light.height == height && realistic.width == width && realistic.height == height &&
                                   preview.incompleteModels.isEmpty && still.incompleteModels.isEmpty,
                                   "both photography modes render the complete same-camera balloon")
        let previewPixels = (0..<count).count { light[$0] != background[$0] }
        let stillPixels = (0..<count).count { realistic[$0] != background[$0] }
        try OffscreenCheck.require(previewPixels > 100 && stillPixels > 100 && light[centre] != background[centre],
                                   "the balloon is visible in both renders")

        let rays = try OffscreenCheck.value(still.transmission, "still centre ray evidence")
        let hit = try OffscreenCheck.value(rays.rays[centre], "ray hits the balloon")
        let measured = try OffscreenCheck.value(hit.terminalPoint, "rendered hit position")
        let projection = try PhotoCameraGeometry(camera: camera, intrinsics: nil, width: width, height: height)
        let sample: SIMD2<Double> = [Double(width / 2) + 0.5, Double(height / 2) + 0.5]
        let expected = try OffscreenCheck.value(closestHit(mesh, balloon: balloon, eye: projection.eye, direction: projection.direction(for: sample)),
                                                "independent triangle intersection on native geometry")
        let error = simd_distance(measured, expected)
        try OffscreenCheck.require(hit.terminalObject == balloon.id && error < 0.000002,
                                   "photographic centre ray matches the native mesh at the edited scene pose")
        for (frame, name) in [(preview, "heart-normal-preview.png"), (still, "heart-normal-still.png")] {
            try PhotoExportSnapshot(frame: frame).writePNG(to: outputDirectory.appendingPathComponent(name))
        }
        return PhotoReport(sizePixels: [width, height], cameraEyeMetres: coordinates(camera.eye),
                           previewForegroundPixels: previewPixels, stillForegroundPixels: stillPixels,
                           centreHitMetres: [measured.x, measured.y, measured.z], centreRayErrorMetres: error)
    }

    private static func closestHit(_ mesh: PhotoMesh, balloon: SceneObject, eye: SIMD3<Double>,
                                   direction: SIMD3<Double>) -> SIMD3<Double>? {
        let inv = simd_quatd(vector: SIMD4<Double>(balloon.orientation.vector)).normalized.inverse
        let origin = inv.act(eye - SIMD3<Double>(balloon.position))
        let ray = inv.act(direction)
        var nearest = Double.infinity
        for index in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = SIMD3<Double>(mesh.positions[Int(mesh.indices[index])])
            let u = SIMD3<Double>(mesh.positions[Int(mesh.indices[index + 1])]) - a
            let v = SIMD3<Double>(mesh.positions[Int(mesh.indices[index + 2])]) - a
            let normal = simd_cross(u, v)
            let denominator = simd_dot(ray, normal)
            if abs(denominator) < 1e-15 { continue }
            let distance = simd_dot(a - origin, normal) / denominator
            if distance <= 0 || distance >= nearest { continue }
            let relative = origin + distance * ray - a
            let lengthSquared = simd_length_squared(normal)
            let b = simd_dot(simd_cross(relative, v), normal) / lengthSquared
            let c = simd_dot(simd_cross(u, relative), normal) / lengthSquared
            if b >= 0 && c >= 0 && b + c <= 1 { nearest = distance }
        }
        return nearest.isFinite ? eye + nearest * direction : nil
    }

    private static func vector(_ values: [Double]) throws -> SIMD3<Float> {
        try OffscreenCheck.require(values.count == 3 && values.allSatisfy(\.isFinite), "source receipt contains coordinates")
        return [Float(values[0]), Float(values[1]), Float(values[2])]
    }

    private static func coordinates(_ point: SIMD3<Float>) -> [Double] {
        [Double(point.x), Double(point.y), Double(point.z)]
    }

    private static func packedSHA256<T>(_ values: [T]) -> String {
        values.withUnsafeBytes { sha256(Data($0)) }
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
