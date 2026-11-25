import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoTransmissionCheck {
    private struct Pose {
        let name: String
        let z: Float
    }

    private struct Sample: Encodable {
        let pixel: [Int]
        let directPointMetres: [Double]?
        let transmittedPointMetres: [Double]
        let transmittedProjection: [Double]?
        let displacementMetres: Double?
        let wallPointsMetres: [[Double]]
        let angularChangesRadians: [Double]
        let refractiveIndices: [[Double]]
    }

    private struct PoseResult: Encodable {
        let name: String
        let boxCenterMetres: [Float]
        let boxZExtentMetres: [Float]
        let directBoxRays: Int
        let directControlMismatches: Int
        let unrefractedBoxRays: Int
        let transmittedBoxRays: Int
        let transmittedBoxRaysWithoutDirectHit: Int
        let transmittedPixelsWithoutDirectHitChangedFromMembraneOnly: Int
        let transmittedPixelsChangedFromMembraneOnly: Int
        let foregroundInteriorPixelsCompared: Int
        let foregroundColorMismatches: Int
        let minimumTransmittedInterfaces: Int?
        let maximumTransmittedInterfaces: Int?
        let greatestMeasuredDisplacementMetres: Double
        let maximumTerminalPointErrorMetres: Double
        let representativeRay: Sample?
    }

    private struct Report: Encodable {
        let asset: String
        let sha256: String
        let materialScope: String
        let triangleCount: Int
        let imageSize: [Int]
        let cameraPositionMetres: [Float]
        let fieldOfViewDegrees: Float
        let boxSizeMetres: [Float]
        let shellIntersectionsAlongBoxPathMetres: [Double]
        let terminalPointRoundoffMetres: Double
        let poses: [PoseResult]
    }

    static func run(modelURL: URL, outputDirectory: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let scene = SceneState()
        scene.isPaused = true
        let modelID = try await scene.importModel(from: modelURL)
        guard let modelObject = scene.selectedObject, case .imported(let model) = modelObject.kind else {
            throw OffscreenCheck(step: "load the Round P fixture through the workspace import")
        }
        scene.setPosition(.zero, for: modelID)
        let geometry = model.photoParts()
        let triangles = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(!geometry.isIncomplete && triangles == 279_112,
                                   "the documented Round P mesh has 279,112 available triangles")

        let boxPosition = SIMD2<Float>(0.008, 0.004)
        let boxSize = SIMD3<Float>(0.014, 0.022, 0.008)
        let shell = shellIntersections(geometry.parts, x: Double(boxPosition.x), y: Double(boxPosition.y))
        try OffscreenCheck.require(shell.count == 4, "box path crosses outer and inner triangles on both sides")
        let rear = Float(shell[0])
        let front = Float(shell[3])
        let halfDepth = boxSize.z / 2
        let poses = [
            Pose(name: "01-behind", z: -model.size.z / 2 - halfDepth - 0.002),
            Pose(name: "02-rear-wall-crossing", z: (rear + Float(shell[1])) / 2),
            Pose(name: "03-cavity", z: (Float(shell[1]) + Float(shell[2])) / 2),
            Pose(name: "04-front-wall-crossing", z: (Float(shell[2]) + front) / 2),
            Pose(name: "05-foreground", z: model.size.z / 2 + halfDepth + 0.006),
        ]

        let photography = PhotoBackground()
        var camera = WorkspaceCamera()
        camera.focus = .zero
        camera.yaw = 0
        camera.tilt = 0
        camera.distance = 0.155
        // Allow floating-point accumulation across the box and triangle intersection calculations.
        let terminalPointRoundoff = 128 * Double(camera.distance).ulp

        let edge = 201
        var background = RGBAImage(width: edge, height: edge)
        for y in 0..<edge {
            for x in 0..<edge {
                background[y * edge + x] = (x / 25 + y / 25).isMultiple(of: 2)
                    ? [245, 227, 171, 255] : [86, 58, 24, 255]
            }
        }
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let backgroundURL = outputDirectory.appendingPathComponent("background.png")
        try writePNG(background.cgImage(), to: backgroundURL)
        try await photography.load(from: backgroundURL, camera: camera)
        photography.setPhotorealistic(true)
        photography.setMembrane(true, for: modelID)

        let wall = try OffscreenCheck.value(scene.selectedObject, "centered imported membrane")
        let membrane = try await photography.render(objects: [wall], mode: photography.renderMode)
        let membraneImage = try RGBAImage(membrane.image)
        try writePNG(membrane.image, to: outputDirectory.appendingPathComponent("round-p-only.png"))
        var results: [PoseResult] = []
        for pose in poses {
            let center = SIMD3(boxPosition.x, boxPosition.y, pose.z)
            let box = SceneObject(kind: .box, name: "Opaque near target", position: center, size: boxSize)
            let plain = try await photography.render(objects: [box],
                                                     mode: photography.renderMode, captureEvidence: true)
            let rendered = try await photography.render(objects: [wall, box],
                                                        mode: photography.renderMode, captureEvidence: true)
            try OffscreenCheck.require(rendered.incompleteModels.isEmpty, "all Round P mesh parts appear in the photography path")
            let plainRays = try OffscreenCheck.value(plain.transmission, "plain control ray evidence")
            let rays = try OffscreenCheck.value(rendered.transmission, "membrane ray evidence")
            let plainImage = try RGBAImage(plain.image)
            let renderedImage = try RGBAImage(rendered.image)
            try OffscreenCheck.require(rays.width == edge && rays.height == edge && plainRays.width == edge &&
                                       plainRays.height == edge && renderedImage.width == edge && renderedImage.height == edge,
                                       "color and ray evidence retain the full fixed frame")
            let result = measure(pose: pose, box: box, camera: camera, rays: rays, plainRays: plainRays,
                                 image: renderedImage, plain: plainImage, membrane: membraneImage)
            results.append(result)
            try writePNG(plain.image, to: outputDirectory.appendingPathComponent("\(pose.name)-direct.png"))
            try writePNG(rendered.image, to: outputDirectory.appendingPathComponent("\(pose.name)-round-p.png"))
            print("\(pose.name): direct=\(result.directBoxRays), unrefracted=\(result.unrefractedBoxRays), transmitted=\(result.transmittedBoxRays), max displacement=\(result.greatestMeasuredDisplacementMetres) m")
            if pose.name == poses[0].name {
                photography.setPhotoLightingEnabled(true)
                try OffscreenCheck.require(photography.usesPhotoLighting, "the fixture supplies a photo light estimate")
                let relit = try await photography.render(objects: [wall, box], mode: photography.renderMode, captureEvidence: true)
                photography.setPhotoLightingEnabled(false)
                try OffscreenCheck.require(relit.transmission == rays, "photo lighting preserves transmission and reflection paths")
                let relitImage = try RGBAImage(relit.image)
                try OffscreenCheck.require(rays.rays.contains { pixel, ray in
                    ray.terminalObject == box.id && !ray.interfaces.isEmpty && relitImage[pixel] != renderedImage[pixel]
                }, "photo lighting changes the opaque box seen through the wall")
                let reflected = rays.rays.values.count { $0.interfaces.contains(where: \.reflected) }
                try writePNG(relit.image, to: outputDirectory.appendingPathComponent("\(pose.name)-round-p-relit.png"))
                print("Round P photo lighting: \(rays.rays.count) unchanged ray records, \(reflected) with total internal reflection")
            }
        }

        let bytes = try Data(contentsOf: modelURL, options: .mappedIfSafe)
        let sha256 = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let report = Report(asset: modelURL.lastPathComponent, sha256: sha256,
                            materialScope: "Temporary dielectric for the Round P transmission fixture",
                            triangleCount: triangles, imageSize: [edge, edge],
                            cameraPositionMetres: [0, 0, camera.distance], fieldOfViewDegrees: WorkspaceCamera.fieldOfViewDegrees,
                            boxSizeMetres: components(boxSize), shellIntersectionsAlongBoxPathMetres: shell,
                            terminalPointRoundoffMetres: terminalPointRoundoff, poses: results)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("round-p-transmission.json"), options: .atomic)

        for result in results {
            try OffscreenCheck.require(result.directBoxRays > 0 && result.directControlMismatches == 0,
                                       "\(result.name) direct control matches an independent ray/box intersection")
            try OffscreenCheck.require(result.maximumTerminalPointErrorMetres <= terminalPointRoundoff,
                                       "\(result.name) measured terminal points agree with cuboid ray intersections")
        }
        try OffscreenCheck.require(results[0].transmittedBoxRays > 0 &&
                                   (results[0].maximumTransmittedInterfaces ?? 0) >= 4 &&
                                   results[0].transmittedPixelsChangedFromMembraneOnly > 0 &&
                                   results[0].greatestMeasuredDisplacementMetres > results[0].maximumTerminalPointErrorMetres,
                                   "a target behind Round P is reached through both mesh walls at a different point from the direct ray")
        try OffscreenCheck.require(results[2].transmittedBoxRays > 0 &&
                                   results[2].minimumTransmittedInterfaces == 2 &&
                                   results[2].transmittedPixelsChangedFromMembraneOnly > 0 &&
                                   results[2].greatestMeasuredDisplacementMetres > results[2].maximumTerminalPointErrorMetres,
                                   "a cavity target is reached through the camera-side mesh wall")
        try OffscreenCheck.require(results[1].transmittedBoxRays > 0 && results[3].unrefractedBoxRays > 0,
                                   "the rear crossing retains transmission and the front crossing exposes direct target pixels")
        try OffscreenCheck.require(results[4].unrefractedBoxRays == results[4].directBoxRays &&
                                   results[4].transmittedBoxRays == 0 && results[4].foregroundInteriorPixelsCompared > 0 &&
                                   results[4].foregroundColorMismatches == 0,
                                   "a foreground target blocks the membrane before refraction")
        print("Round P fixed-camera transmission test and foreground occlusion verified without a window")
    }

    private static func measure(pose: Pose, box: SceneObject, camera: WorkspaceCamera,
                                rays: PhotoTransmissionEvidence, plainRays: PhotoTransmissionEvidence,
                                image: RGBAImage, plain: RGBAImage, membrane: RGBAImage) -> PoseResult {
        let eye = SIMD3<Double>(camera.eye)
        let width = Double(image.width)
        let height = Double(image.height)
        let focal = height * 0.5 / tan(Double(WorkspaceCamera.fieldOfViewDegrees) * .pi / 360)
        let half = SIMD3<Double>(box.size) / 2
        let lower = SIMD3<Double>(box.position) - half
        let upper = SIMD3<Double>(box.position) + half
        var direct = 0
        var mismatches = 0
        var unrefracted = 0
        var transmitted = 0
        var transmittedWithoutDirectHit = 0
        var transmittedChangedWithoutDirectHit = 0
        var transmittedPixelsChanged = 0
        var foregroundInteriorPixelsCompared = 0
        var foregroundColorMismatches = 0
        var interfaceCounts: [Int] = []
        var greatestDisplacement = 0.0
        var maximumTerminalError = 0.0
        var sample: Sample?
        let interiorOffsets: [SIMD2<Double>] = [[0.25, 0.25], [0.75, 0.25], [0.25, 0.75], [0.75, 0.75]]

        func pinholeDirection(_ x: Double, _ y: Double) -> SIMD3<Double> {
            [(x - width / 2) / focal, -(y - height / 2) / focal, -1]
        }

        for pixel in 0..<(image.width * image.height) {
            let x = pixel % image.width
            let y = pixel / image.width
            let direction = pinholeDirection(Double(x) + 0.5, Double(y) + 0.5)
            let point = boxHit(origin: eye, direction: direction, lower: lower, upper: upper)
            let isDirect = point != nil
            if isDirect { direct += 1 }
            if isDirect != (plainRays.rays[pixel]?.terminalObject == box.id) { mismatches += 1 }
            guard let ray = rays.rays[pixel], ray.terminalObject == box.id else { continue }
            guard let last = ray.interfaces.last else {
                unrefracted += 1
                if interiorOffsets.allSatisfy({ offset in
                    let subpixelRay = pinholeDirection(Double(x) + offset.x, Double(y) + offset.y)
                    return boxHit(origin: eye, direction: subpixelRay, lower: lower, upper: upper) != nil
                }) {
                    foregroundInteriorPixelsCompared += 1
                    if image[pixel] != plain[pixel] { foregroundColorMismatches += 1 }
                }
                continue
            }
            guard let hit = ray.terminalPoint, ray.interfaces.allSatisfy({ !$0.reflected }) else { continue }
            transmitted += 1
            if let predicted = boxHit(origin: last.point, direction: last.outgoing, lower: lower, upper: upper) {
                maximumTerminalError = max(maximumTerminalError, simd_distance(predicted, hit))
            } else {
                // Retain an encodable diagnostic for a ray whose outgoing segment missed the ground truth box.
                maximumTerminalError = Double.greatestFiniteMagnitude
            }
            interfaceCounts.append(ray.interfaces.count)
            let colorChanged = image[pixel] != membrane[pixel]
            if !isDirect {
                transmittedWithoutDirectHit += 1
                if colorChanged { transmittedChangedWithoutDirectHit += 1 }
            }
            if colorChanged { transmittedPixelsChanged += 1 }
            let displacement = point.map { simd_distance($0, hit) }
            if sample == nil || (displacement ?? 0) > greatestDisplacement {
                greatestDisplacement = displacement ?? 0
                sample = Sample(pixel: [x, y], directPointMetres: point.map(components),
                                transmittedPointMetres: components(hit), transmittedProjection: ray.terminalProjection.map { [$0.x, $0.y] },
                                displacementMetres: displacement, wallPointsMetres: ray.interfaces.map { components($0.point) },
                                angularChangesRadians: ray.interfaces.map {
                                    acos(max(-1, min(1, simd_dot(simd_normalize($0.incident), simd_normalize($0.outgoing)))))
                                },
                                refractiveIndices: ray.interfaces.map { [$0.fromIOR, $0.toIOR] })
            }
        }

        return PoseResult(name: pose.name, boxCenterMetres: components(box.position),
                          boxZExtentMetres: [Float(lower.z), Float(upper.z)], directBoxRays: direct,
                          directControlMismatches: mismatches, unrefractedBoxRays: unrefracted, transmittedBoxRays: transmitted,
                          transmittedBoxRaysWithoutDirectHit: transmittedWithoutDirectHit,
                          transmittedPixelsWithoutDirectHitChangedFromMembraneOnly: transmittedChangedWithoutDirectHit,
                          transmittedPixelsChangedFromMembraneOnly: transmittedPixelsChanged,
                          foregroundInteriorPixelsCompared: foregroundInteriorPixelsCompared,
                          foregroundColorMismatches: foregroundColorMismatches,
                          minimumTransmittedInterfaces: interfaceCounts.min(), maximumTransmittedInterfaces: interfaceCounts.max(),
                          greatestMeasuredDisplacementMetres: greatestDisplacement,
                          maximumTerminalPointErrorMetres: maximumTerminalError, representativeRay: sample)
    }

    private static func components<Scalar: SIMDScalar>(_ value: SIMD3<Scalar>) -> [Scalar] {
        [value.x, value.y, value.z]
    }

    // The control ray intersects an axis-aligned cuboid independently of the product's triangle tracer.
    private static func boxHit(origin: SIMD3<Double>, direction: SIMD3<Double>,
                               lower: SIMD3<Double>, upper: SIMD3<Double>) -> SIMD3<Double>? {
        var near = 0.0
        var far = Double.infinity
        for axis in 0..<3 {
            if direction[axis] == 0 {
                guard origin[axis] >= lower[axis], origin[axis] <= upper[axis] else { return nil }
                continue
            }
            let a = (lower[axis] - origin[axis]) / direction[axis]
            let b = (upper[axis] - origin[axis]) / direction[axis]
            near = max(near, min(a, b))
            far = min(far, max(a, b))
        }
        return near <= far ? origin + direction * near : nil
    }

    // Project each actual triangle onto XY and interpolate its Z on the box center's parallel trajectory.
    private static func shellIntersections(_ parts: [ImportedModel.PhotoPart], x: Double, y: Double) -> [Double] {
        var intersections: [Double] = []
        for part in parts {
            let positions = part.mesh.positions.map(SIMD3<Double>.init)
            let indices = part.mesh.indices
            for i in stride(from: 0, to: indices.count - 2, by: 3) {
                let a = positions[Int(indices[i])]
                let u = positions[Int(indices[i + 1])] - a
                let v = positions[Int(indices[i + 2])] - a
                let determinant = u.x * v.y - v.x * u.y
                guard abs(determinant) > 1e-16 else { continue }
                let b = ((x - a.x) * v.y - (y - a.y) * v.x) / determinant
                let c = (u.x * (y - a.y) - u.y * (x - a.x)) / determinant
                if b >= 0, c >= 0, b + c <= 1 {
                    intersections.append(a.z + b * u.z + c * v.z)
                }
            }
        }
        return intersections.sorted()
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "open transmission PNG destination")
        }
        CGImageDestinationAddImage(output, image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(output), "write transmission PNG")
    }
}
