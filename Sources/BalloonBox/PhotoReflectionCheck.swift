import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoReflectionCheck {
    private struct FresnelSample: Encodable {
        let pixel: [Int]
        let incidenceDegrees: Double
        let reflectance: Double
    }

    private struct Witness: Encodable {
        let pixel: [Int]
        let beforeRGB: [UInt8]
        let afterRGB: [UInt8]
        let membranePointMetres: [Double]
        let reflectedDirection: [Double]
        let reflectedPropHitMetres: [Double]
        let transmittedBoardHitMetres: [Double]
        let transmissionInterfaceCount: Int
        let reflectionInterfaceCount: Int
        let reflectionWeight: Double
        let fresnelReflectance: Double
        let reflectedDirectionError: Double
    }

    private struct Report: Encodable {
        let asset: String
        let sha256: String
        let triangleCount: Int
        let imageSize: [Int]
        let cameraPositionMetres: [Double]
        let reflectedPropCenterMetres: [Double]
        let rearBoardCenterMetres: [Double]
        let primaryBoardRaysThroughBothWalls: Int
        let primaryRaysWithTotalInternalReflection: Int
        let primaryRaysHittingPropDirectly: Int
        let firstBouncePropRaysWithUnchangedTransmission: Int
        let warmerPixelsWithReflectedProp: Int
        let firstBounceRaysBlockedByNearerObject: Int
        let nearNormal: FresnelSample
        let nearGrazing: FresnelSample
        let representativePixel: Witness
    }

    static func run(modelURL: URL, outputDirectory: URL) async throws {
        let bytes = try Data(contentsOf: modelURL, options: .mappedIfSafe)
        let sha256 = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try OffscreenCheck.require(sha256 == "2613a7c0cd087e09f5f7c85eeb18eb94c51bcb67e53bb79821312b8b54a3fc4e",
                                   "use the exact Round P static USDZ for the reflection fixture")
        let scene = SceneState()
        scene.isPaused = true
        let modelID = try await scene.importModel(from: modelURL)
        scene.setPosition(.zero, for: modelID)
        let wall = try OffscreenCheck.value(scene.selectedObject, "centred Round P workspace object")
        guard case .imported(let model) = wall.kind else {
            throw OffscreenCheck(step: "load Round P through the native workspace import")
        }
        let mesh = model.photoParts()
        let triangles = mesh.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(!mesh.isIncomplete && triangles == 279_112,
                                   "all 279,112 Round P triangles enter the optical fixture")

        let edge = 161
        let photography = PhotoBackground()
        let camera = WorkspaceCamera(focus: .zero, yaw: 0, tilt: 0, distance: 0.155)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        var background = RGBAImage(width: edge, height: edge)
        for pixel in 0..<(edge * edge) { background[pixel] = [62, 62, 62, 255] }
        let backgroundURL = outputDirectory.appendingPathComponent("background.png")
        try writePNG(background.cgImage(), to: backgroundURL)
        try await photography.load(from: backgroundURL, camera: camera)
        photography.setPhotorealistic(true)
        photography.setMembrane(true, for: modelID)

        let board = SceneObject(kind: .box, name: "Blue rear board",
                                position: [0, 0, -model.size.z / 2 - 0.04], size: [0.24, 0.24, 0.01])
        let before = try await photography.render(objects: [wall, board], mode: photography.renderMode, captureEvidence: true)
        let beforeRays = try OffscreenCheck.value(before.transmission, "baseline membrane and rear board rays")
        let baseline = try RGBAImage(before.image)
        let transmitted = beforeRays.rays.filter { _, ray in
            ray.terminalObject == board.id && ray.interfaces.count >= 4 && ray.interfaces.allSatisfy { !$0.reflected }
        }
        let propZ = 0.212
        let launch = try OffscreenCheck.value(transmitted.keys.sorted().compactMap { pixel -> PhotoRayInterface? in
            guard let front = transmitted[pixel]?.interfaces.first, front.reflectedDirection.z > 0.8 else { return nil }
            return front
        }.max(by: { $0.incidenceCosine < $1.incidenceCosine }), "camera-facing first reflection on a through-wall ray")
        let aimedCenter = launch.point + launch.reflectedDirection * ((propZ - launch.point.z) / launch.reflectedDirection.z)
        let prop = SceneObject(kind: .balloon, name: "Red reflected prop", position: SIMD3<Float>(aimedCenter),
                               size: [0.105, 0.125, 0.034])
        try OffscreenCheck.require(prop.position.z - prop.size.z / 2 > camera.eye.z,
                                   "the red prop is entirely behind the camera plane")
        let after = try await photography.render(objects: [wall, board, prop], mode: photography.renderMode, captureEvidence: true)
        let afterRays = try OffscreenCheck.value(after.transmission, "same frame with the off-axis red prop")
        let reflected = try RGBAImage(after.image)
        try OffscreenCheck.require(before.incompleteModels.isEmpty && after.incompleteModels.isEmpty &&
                                   beforeRays.width == edge && beforeRays.height == edge &&
                                   afterRays.width == edge && afterRays.height == edge,
                                   "both renders include the complete imported mesh at the same fixed size")
        let directHits = afterRays.rays.values.count { $0.terminalObject == prop.id && $0.interfaces.isEmpty }
        try OffscreenCheck.require(directHits == 0, "the primary camera rays cannot see the red prop directly")

        var witnessed: [(pixel: Int, ray: PhotoRayEvidence, branch: PhotoRayReflectionEvidence, gain: Int)] = []
        var propHits = 0
        for pixel in transmitted.keys.sorted() {
            guard let ray = afterRays.rays[pixel], ray.terminalObject == board.id,
                  let previous = transmitted[pixel], ray.terminalPoint == previous.terminalPoint,
                  ray.interfaces == previous.interfaces,
                  let branch = ray.reflections.first(where: {
                      $0.firstInterface == 0 && $0.interfaceCount == 1 && $0.terminalObject == prop.id && $0.weight > 0
                  }) else { continue }
            propHits += 1
            let beforeRGB = baseline[pixel], afterRGB = reflected[pixel]
            let redChange = Int(afterRGB.x) - Int(beforeRGB.x)
            let blueChange = Int(afterRGB.z) - Int(beforeRGB.z)
            if beforeRGB.z > beforeRGB.x && redChange > 0 && redChange > blueChange {
                witnessed.append((pixel, ray, branch, redChange - blueChange))
            }
        }
        let sample = try OffscreenCheck.value(witnessed.max(by: { $0.gain < $1.gain }),
                                              "a reflected red prop warms a pixel still transmitting to the blue board")
        let front = try OffscreenCheck.value(sample.ray.interfaces.first, "representative first membrane event")
        let reflectionHit = try OffscreenCheck.value(sample.branch.terminalPoint, "reflection point on the red prop")
        let transmissionHit = try OffscreenCheck.value(sample.ray.terminalPoint, "transmission point on the blue board")
        let directionError = simd_distance(simd_normalize(reflectionHit - front.point), front.reflectedDirection)
        try OffscreenCheck.require(reflectionHit.z > Double(camera.eye.z) && directionError < 1e-8 &&
                                   abs(sample.branch.weight - front.fresnelReflectance) < 1e-12,
                                   "the first-bounce terminal point and weight follow the recorded Fresnel branch")

        let blockerZ = (Double(camera.eye.z) + reflectionHit.z) / 2
        let blockerPosition = front.point + front.reflectedDirection * ((blockerZ - front.point.z) / front.reflectedDirection.z)
        let blocker = SceneObject(kind: .box, name: "Reflection occluder", position: SIMD3<Float>(blockerPosition),
                                  size: [0.025, 0.032, 0.006])
        let occluded = try await photography.render(objects: [wall, board, prop, blocker],
                                                     mode: photography.renderMode, captureEvidence: true)
        let blockedRays = try OffscreenCheck.value(occluded.transmission, "reflection blocker ray evidence")
        let blocked = try RGBAImage(occluded.image)
        let blockedCount = witnessed.count { sample in
            guard let ray = blockedRays.rays[sample.pixel], ray.terminalObject == board.id,
                  ray.terminalPoint == sample.ray.terminalPoint, ray.interfaces == sample.ray.interfaces else { return false }
            return ray.reflections.contains { $0.firstInterface == 0 && $0.interfaceCount == 1 && $0.terminalObject == blocker.id }
                && !ray.reflections.contains { $0.firstInterface == 0 && $0.interfaceCount == 1 && $0.terminalObject == prop.id }
                && blocked[sample.pixel].x < reflected[sample.pixel].x
        }
        try OffscreenCheck.require(blocker.position.z - blocker.size.z / 2 > camera.eye.z && blockedCount > 0,
                                   "a nearer off-camera object occludes the prop only along reflected paths")

        let incident = beforeRays.rays.keys.sorted().compactMap { pixel -> (Int, PhotoRayInterface)? in
            guard let entry = beforeRays.rays[pixel]?.interfaces.first, entry.fromIOR == 1, entry.toIOR > 1,
                  !entry.reflected, entry.incidenceCosine.isFinite, entry.fresnelReflectance.isFinite else { return nil }
            return (pixel, entry)
        }
        let normal = try OffscreenCheck.value(incident.max(by: { $0.1.incidenceCosine < $1.1.incidenceCosine }),
                                              "near-normal air-to-membrane incidence from the frame")
        let grazing = try OffscreenCheck.value(incident.min(by: { $0.1.incidenceCosine < $1.1.incidenceCosine }),
                                               "near-grazing air-to-membrane incidence from the frame")
        try OffscreenCheck.require(normal.1.incidenceCosine - grazing.1.incidenceCosine > 0.1 &&
                                   grazing.1.fresnelReflectance > normal.1.fresnelReflectance &&
                                   normal.1.fresnelReflectance > 0 && grazing.1.fresnelReflectance <= 1,
                                   "Fresnel reflection grows from normal to grazing incidence on the real mesh")

        let witness = Witness(pixel: [sample.pixel % edge, sample.pixel / edge], beforeRGB: rgb(baseline[sample.pixel]),
                              afterRGB: rgb(reflected[sample.pixel]), membranePointMetres: components(front.point),
                              reflectedDirection: components(front.reflectedDirection), reflectedPropHitMetres: components(reflectionHit),
                              transmittedBoardHitMetres: components(transmissionHit), transmissionInterfaceCount: sample.ray.interfaces.count,
                              reflectionInterfaceCount: sample.branch.interfaceCount, reflectionWeight: sample.branch.weight,
                              fresnelReflectance: front.fresnelReflectance, reflectedDirectionError: directionError)
        let tir = beforeRays.rays.values.count { $0.interfaces.contains(where: \.reflected) }
        try OffscreenCheck.require(tir > 0 && beforeRays.rays.values.allSatisfy { ray in
            ray.interfaces.allSatisfy { !$0.reflected || ($0.fresnelReflectance == 1 && $0.outgoing == $0.reflectedDirection) }
        }, "total internal reflection carries all energy down the reflected continuation")
        let report = Report(asset: modelURL.lastPathComponent, sha256: sha256, triangleCount: triangles, imageSize: [edge, edge],
                            cameraPositionMetres: components(SIMD3<Double>(camera.eye)),
                            reflectedPropCenterMetres: components(SIMD3<Double>(prop.position)),
                            rearBoardCenterMetres: components(SIMD3<Double>(board.position)),
                            primaryBoardRaysThroughBothWalls: transmitted.count, primaryRaysWithTotalInternalReflection: tir,
                            primaryRaysHittingPropDirectly: directHits, firstBouncePropRaysWithUnchangedTransmission: propHits,
                            warmerPixelsWithReflectedProp: witnessed.count, firstBounceRaysBlockedByNearerObject: blockedCount,
                            nearNormal: fresnelSample(normal, edge: edge),
                            nearGrazing: fresnelSample(grazing, edge: edge), representativePixel: witness)
        try writePNG(before.image, to: outputDirectory.appendingPathComponent("round-p-without-reflected-prop.png"))
        try writePNG(after.image, to: outputDirectory.appendingPathComponent("round-p-with-reflected-prop.png"))
        try writePNG(occluded.image, to: outputDirectory.appendingPathComponent("round-p-reflection-occluded.png"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("round-p-reflection.json"), options: .atomic)
        print("Round P reflection: \(propHits) first bounces with unchanged transmission, \(witnessed.count) warmer pixels, \(blockedCount) reflected rays occluded; Fresnel \(normal.1.fresnelReflectance) → \(grazing.1.fresnelReflectance)")
    }

    private static func fresnelSample(_ sample: (Int, PhotoRayInterface), edge: Int) -> FresnelSample {
        let cosine = min(1, max(0, sample.1.incidenceCosine))
        return FresnelSample(pixel: [sample.0 % edge, sample.0 / edge], incidenceDegrees: acos(cosine) * 180 / .pi,
                             reflectance: sample.1.fresnelReflectance)
    }

    private static func components(_ value: SIMD3<Double>) -> [Double] { [value.x, value.y, value.z] }

    private static func rgb(_ value: SIMD4<UInt8>) -> [UInt8] { [value.x, value.y, value.z] }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        let output = try OffscreenCheck.value(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil),
                                              "open the Round P reflection PNG output")
        CGImageDestinationAddImage(output, image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(output), "save the Round P reflection PNG")
    }
}
