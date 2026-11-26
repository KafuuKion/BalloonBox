import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoMembraneShadowCheck {
    private static let expectedSHA256 = "2613a7c0cd087e09f5f7c85eeb18eb94c51bcb67e53bb79821312b8b54a3fc4e"
    private static let frameEdge = 241

    private struct Frame {
        let image: RGBAImage
        let rays: PhotoTransmissionEvidence
    }

    private struct Variant: Encodable {
        let name: String
        let receiverShadowPixels: Int
        let meanDirectTransmission: [Double]
        let meanMembraneDistanceMetres: Double
        let changedPixelsFromNoMesh: Int
        let changedPixelsFromDisabled: Int
        let foregroundPixelsChecked: Int
        let foregroundMismatches: Int
    }

    private struct Report: Encodable {
        let asset: String
        let assetSHA256: String
        let triangleCount: Int
        let frameSize: [Int]
        let cameraPositionMetres: [Double]
        let roundPPositionMetres: [Float]
        let receiverBounds: [[Double]]
        let receiverHeightMetres: Double
        let noWindowCreated: Bool
        let disabledOutputsRepeatExactly: Bool
        let roundPBlockedByForegroundPixels: Int
        let unchangedCameraFilmPaths: Int
        let witness: Witness
        let variants: [Variant]
    }

    private struct Witness: Encodable {
        let pixel: [Int]
        let noMeshRGB: [UInt8]
        let opaqueRGB: [UInt8]
        let clearRGB: [UInt8]
        let pinkRGB: [UInt8]
        let opaqueTransmission: [Double]
        let clearTransmission: [Double]
        let pinkTransmission: [Double]
        let pinkMembraneDistanceMetres: Double
    }

    static func run(modelURL: URL, outputDirectory: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let source = try Data(contentsOf: modelURL, options: .mappedIfSafe)
        let sha = SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
        try OffscreenCheck.require(sha == expectedSHA256, "use the exact local Round P static USDZ")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let scene = SceneState()
        scene.isPaused = true
        let modelID = try await scene.importModel(from: modelURL)
        guard let imported = scene.workspaceObject(modelID), case .imported(let model) = imported.kind else {
            throw OffscreenCheck(step: "import the exact Round P model into the scene")
        }
        let triangles = model.photoParts().parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(triangles == 279_112, "load the complete source Round P mesh")
        let modelPosition = SIMD3<Float>(0, model.size.y / 2, 0)
        scene.setPosition(modelPosition, for: modelID)
        let wall = try OffscreenCheck.value(scene.workspaceObject(modelID), "grounded Round P object")
        let foreground = SceneObject(kind: .box, name: "Photo foreground swatch", position: [-0.010, 0.061, 0.051],
                                     size: [0.009, 0.009, 0.009])

        let edge = frameEdge
        let camera = WorkspaceCamera(focus: [0, model.size.y * 0.47, 0], yaw: 0, tilt: 0.62, distance: 0.155)
        let sourceLeft = SIMD2<Int>(32, 32)
        let backgroundURL = outputDirectory.appendingPathComponent("round-p-shadow-studio.png")
        let background = studioPlate(edge: edge, source: sourceLeft)
        try write(background, to: backgroundURL)
        let photography = PhotoBackground()
        try await photography.load(from: backgroundURL, camera: camera)
        photography.setPhotorealistic(true)
        let estimatedLight = try OffscreenCheck.value(photography.photoLighting, "estimate the studio key light")
        try OffscreenCheck.require(estimatedLight.source.x < 0.5 && estimatedLight.source.y < 0.5,
                                   "the studio key is above and left of the mesh")
        photography.setPhotoLightingEnabled(true)
        let receiver = try OffscreenCheck.value(
            PhotoShadowReceiver(first: [0.12, 0.42], second: [0.88, 0.98], height: -0.001),
            "construct the visible lower photo-plane receiver"
        )
        try OffscreenCheck.require(photography.setShadowReceiver(receiver), "register the photo-plane receiver with the fixed camera")

        try OffscreenCheck.require(!photography.usesMembraneShadows, "membrane shadows default to off")
        let noMesh = try await render(photography, objects: [foreground], camera: camera)
        let opaque = try await render(photography, objects: [wall, foreground], camera: camera)
        photography.setMembraneMaterial(.clear, for: modelID)
        let clearDisabled = try await render(photography, objects: [wall, foreground], camera: camera)
        photography.setMembraneMaterial(.roundPink, for: modelID)
        let pinkDisabled = try await render(photography, objects: [wall, foreground], camera: camera)

        photography.setMembraneShadowsEnabled(true)
        photography.setMembraneMaterial(.clear, for: modelID)
        let clearEnabled = try await render(photography, objects: [wall, foreground], camera: camera)
        photography.setMembraneMaterial(.roundPink, for: modelID)
        let pinkEnabled = try await render(photography, objects: [wall, foreground], camera: camera)
        let pinkWithoutForeground = try await render(photography, objects: [wall], camera: camera)
        photography.setMembraneShadowsEnabled(false)
        photography.setMembraneMaterial(.clear, for: modelID)
        let clearDisabledRepeat = try await render(photography, objects: [wall, foreground], camera: camera)
        photography.setMembraneMaterial(.roundPink, for: modelID)
        let pinkDisabledRepeat = try await render(photography, objects: [wall, foreground], camera: camera)

        try write(noMesh.image, to: outputDirectory.appendingPathComponent("round-p-shadow-no-mesh.png"))
        try write(opaque.image, to: outputDirectory.appendingPathComponent("round-p-shadow-opaque.png"))
        try write(clearDisabled.image, to: outputDirectory.appendingPathComponent("round-p-shadow-clear-disabled.png"))
        try write(pinkDisabled.image, to: outputDirectory.appendingPathComponent("round-p-shadow-pink-disabled.png"))
        try write(clearEnabled.image, to: outputDirectory.appendingPathComponent("round-p-shadow-clear-enabled.png"))
        try write(pinkEnabled.image, to: outputDirectory.appendingPathComponent("round-p-shadow-pink-enabled.png"))
        try write(pinkWithoutForeground.image, to: outputDirectory.appendingPathComponent("round-p-shadow-pink-without-foreground.png"))

        let disabledOutputsMatch = pinkDisabled.image.bytes == pinkDisabledRepeat.image.bytes &&
            clearDisabled.image.bytes == clearDisabledRepeat.image.bytes
        try OffscreenCheck.require(disabledOutputsMatch,
                                   "membrane-shadow opt-in leaves each material's disabled output byte-identical")
        try OffscreenCheck.require(noMesh.rays.rays.values.allSatisfy { ray in
            guard let shadow = ray.receiverShadow else { return true }
            return shadow.blocker == foreground.id && shadow.directLight.transmission == .zero
        }, "the no-mesh control retains ordinary shadows of the foreground only")

        let opaqueVariant = try summarize("opaque-no-override", frame: opaque, baseline: noMesh,
                                          wallID: modelID, foregroundID: foreground.id, foregroundControl: noMesh,
                                          disabledControl: nil)
        let clearOffVariant = try summarize("clear-disabled", frame: clearDisabled, baseline: noMesh,
                                            wallID: modelID, foregroundID: foreground.id, foregroundControl: noMesh,
                                            disabledControl: nil)
        let pinkOffVariant = try summarize("pink-disabled", frame: pinkDisabled, baseline: noMesh,
                                           wallID: modelID, foregroundID: foreground.id, foregroundControl: noMesh,
                                           disabledControl: nil)
        let clearOnVariant = try summarize("clear-enabled", frame: clearEnabled, baseline: noMesh,
                                           wallID: modelID, foregroundID: foreground.id, foregroundControl: clearDisabled,
                                           disabledControl: clearDisabled)
        let pinkOnVariant = try summarize("pink-enabled", frame: pinkEnabled, baseline: noMesh,
                                          wallID: modelID, foregroundID: foreground.id, foregroundControl: pinkDisabled,
                                          disabledControl: pinkDisabled)

        try OffscreenCheck.require(opaqueVariant.receiverShadowPixels > 0,
                                   "the no-override opaque Round P casts an ordinary direct shadow")
        try OffscreenCheck.require(clearOffVariant.receiverShadowPixels == 0 && pinkOffVariant.receiverShadowPixels == 0 &&
                                   clearOnVariant.receiverShadowPixels > 0 && pinkOnVariant.receiverShadowPixels > 0,
                                   "clear and pink membrane modes provide paired direct shadow evidence")
        try OffscreenCheck.require(clearOnVariant.changedPixelsFromDisabled > 0 && pinkOnVariant.changedPixelsFromDisabled > 0,
                                   "enabled membrane shadows change the registered receiver while disabled renders remain stable")
        try OffscreenCheck.require(pinkOnVariant.meanDirectTransmission[0] > pinkOnVariant.meanDirectTransmission[1] &&
                                   pinkOnVariant.meanDirectTransmission[0] > pinkOnVariant.meanDirectTransmission[2],
                                   "Round P pink membrane transmission is visibly chromatic")
        try OffscreenCheck.require(clearOnVariant.foregroundPixelsChecked > 0 && clearOnVariant.foregroundMismatches == 0 &&
                                   pinkOnVariant.foregroundPixelsChecked == clearOnVariant.foregroundPixelsChecked &&
                                   pinkOnVariant.foregroundMismatches == 0,
                                   "directly visible foreground pixels are intact across shadow modes")
        let occludedByForeground = pinkEnabled.rays.rays.count { pixel, ray in
            ray.terminalObject == foreground.id && ray.interfaces.isEmpty &&
                pinkWithoutForeground.rays.rays[pixel]?.interfaces.isEmpty == false
        }
        try OffscreenCheck.require(occludedByForeground > 0, "the foreground geometry occludes actual Round P camera paths")
        var unchangedPaths = 0
        for (off, on) in [(clearDisabled, clearEnabled), (pinkDisabled, pinkEnabled)] {
            for (pixel, ray) in off.rays.rays where !ray.interfaces.isEmpty {
                try OffscreenCheck.require(on.rays.rays[pixel] == ray, "direct shadows preserve the camera's membrane ray records")
                unchangedPaths += 1
            }
        }
        try OffscreenCheck.require(unchangedPaths > 0, "there are visible Round P camera paths to compare")
        let witness = try directShadowWitness(noMesh: noMesh, opaque: opaque, clear: clearEnabled,
                                              pink: pinkEnabled, wallID: modelID)

        let report = Report(asset: modelURL.lastPathComponent, assetSHA256: sha, triangleCount: triangles,
                            frameSize: [edge, edge], cameraPositionMetres: components(camera.eye),
                            roundPPositionMetres: [wall.position.x, wall.position.y, wall.position.z],
                            receiverBounds: [[receiver.lower.x, receiver.lower.y], [receiver.upper.x, receiver.upper.y]],
                            receiverHeightMetres: receiver.height, noWindowCreated: true,
                            disabledOutputsRepeatExactly: disabledOutputsMatch,
                            roundPBlockedByForegroundPixels: occludedByForeground, unchangedCameraFilmPaths: unchangedPaths,
                            witness: witness,
                            variants: [opaqueVariant, clearOffVariant, pinkOffVariant, clearOnVariant, pinkOnVariant])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("round-p-membrane-shadows.json"), options: .atomic)
        print("Round P membrane shadows verified without a window: clear \(clearOnVariant.receiverShadowPixels), pink \(pinkOnVariant.receiverShadowPixels)")
    }

    private static func render(_ photography: PhotoBackground, objects: [SceneObject],
                               camera: WorkspaceCamera) async throws -> Frame {
        let result = try await photography.render(objects: objects, mode: photography.renderMode,
                                                  captureEvidence: true, workspaceCamera: camera)
        let image = try RGBAImage(result.image)
        let rays = try OffscreenCheck.value(result.transmission, "Round P membrane-shadow ray evidence")
        try OffscreenCheck.require(result.incompleteModels.isEmpty && image.width == rays.width && image.height == rays.height,
                                   "photo rendering retains the full source mesh and aligned evidence")
        return Frame(image: image, rays: rays)
    }

    private static func summarize(_ name: String, frame: Frame, baseline: Frame, wallID: UUID, foregroundID: UUID,
                                  foregroundControl: Frame, disabledControl: Frame?) throws -> Variant {
        try OffscreenCheck.require(frame.rays.width == baseline.rays.width && frame.rays.height == baseline.rays.height,
                                   "all membrane-shadow variants share one fixed image frame")
        var directPixels: [(Int, PhotoDirectLightShadow)] = []
        for (pixel, ray) in frame.rays.rays {
            if let direct = ray.receiverShadow?.directLight, direct.blocker == wallID {
                directPixels.append((pixel, direct))
            }
        }
        let meanTransmission: SIMD3<Double>
        let meanDistance: Double
        if directPixels.isEmpty {
            meanTransmission = .zero
            meanDistance = 0
        } else {
            meanTransmission = directPixels.reduce(SIMD3<Double>.zero) { $0 + $1.1.transmission } / Double(directPixels.count)
            meanDistance = directPixels.reduce(0) { $0 + $1.1.membraneDistance } / Double(directPixels.count)
        }

        let changed = directPixels.count { frame.image[$0.0] != baseline.image[$0.0] }
        let disabledChanges = directPixels.count { pixel, _ in
            guard let disabledControl else { return false }
            return frame.image[pixel] != disabledControl.image[pixel]
        }

        let width = frame.image.width, height = frame.image.height
        let foregroundPixels = foregroundControl.rays.rays.keys.filter { pixel in
            let x = pixel % width, y = pixel / width
            guard x > 0, x + 1 < width, y > 0, y + 1 < height else { return false }
            // Compare fully covered pixels, away from the subpixel mix at the silhouette.
            return (-1...1).allSatisfy { dy in
                (-1...1).allSatisfy { dx in
                    let ray = foregroundControl.rays.rays[pixel + dy * width + dx]
                    return ray?.terminalObject == foregroundID && ray?.interfaces.isEmpty == true
                }
            }
        }
        let foregroundMismatch = foregroundPixels.count { pixel in
            frame.rays.rays[pixel] != foregroundControl.rays.rays[pixel] || frame.image[pixel] != foregroundControl.image[pixel]
        }

        return Variant(name: name, receiverShadowPixels: directPixels.count,
                       meanDirectTransmission: [meanTransmission.x, meanTransmission.y, meanTransmission.z],
                       meanMembraneDistanceMetres: meanDistance, changedPixelsFromNoMesh: changed,
                       changedPixelsFromDisabled: disabledChanges, foregroundPixelsChecked: foregroundPixels.count,
                       foregroundMismatches: foregroundMismatch)
    }

    private static func directShadowWitness(noMesh: Frame, opaque: Frame, clear: Frame, pink: Frame,
                                            wallID: UUID) throws -> Witness {
        var witness: Witness?
        var bestTransmission = 0.0
        let width = pink.image.width, height = pink.image.height
        for pixel in pink.rays.rays.keys.sorted() {
            let x = pixel % width, y = pixel / width
            guard let pinkHit = pink.rays.rays[pixel]?.receiverShadow, pinkHit.blocker == wallID,
                  let clearHit = clear.rays.rays[pixel]?.receiverShadow, clearHit.blocker == wallID,
                  let opaqueHit = opaque.rays.rays[pixel]?.receiverShadow, opaqueHit.blocker == wallID,
                  noMesh.rays.rays[pixel]?.receiverShadow == nil,
                  pinkHit.point == clearHit.point, pinkHit.point == opaqueHit.point,
                  opaqueHit.directLight.transmission == .zero,
                  clearHit.directLight.membraneDistance > 0,
                  clearHit.directLight.membraneDistance == pinkHit.directLight.membraneDistance,
                  clearHit.directLight.transmission.x > bestTransmission,
                  pinkHit.directLight.transmission.x > pinkHit.directLight.transmission.y,
                  pinkHit.directLight.transmission.x > pinkHit.directLight.transmission.z else { continue }
            guard x > 0, x + 1 < width, y > 0, y + 1 < height,
                  (-1...1).allSatisfy({ dy in
                      (-1...1).allSatisfy { dx in
                          let index = pixel + dy * width + dx
                          return pink.rays.rays[index]?.receiverShadow?.blocker == wallID &&
                              opaque.rays.rays[index]?.receiverShadow?.blocker == wallID
                      }
                  }) else { continue }
            let noMeshRGB = noMesh.image[pixel]
            let opaqueRGB = opaque.image[pixel]
            let clearRGB = clear.image[pixel]
            let pinkRGB = pink.image[pixel]
            guard (0..<3).allSatisfy({
                opaqueRGB[$0] < pinkRGB[$0] && pinkRGB[$0] <= clearRGB[$0] && clearRGB[$0] < noMeshRGB[$0]
            }), pinkRGB.y < clearRGB.y else { continue }
            let path = pinkHit.directLight.membraneDistance
            let predicted = clearHit.directLight.transmission * PhotoMembraneMaterial.pinkPathTransmission(distance: path)
            try OffscreenCheck.require(simd_reduce_max(simd_abs(pinkHit.directLight.transmission - predicted)) < 1e-12,
                                       "the pink film multiplies Fresnel transmission by the measured mesh path attenuation")
            bestTransmission = clearHit.directLight.transmission.x
            witness = Witness(
                pixel: [x, y],
                noMeshRGB: rgb(noMeshRGB), opaqueRGB: rgb(opaqueRGB), clearRGB: rgb(clearRGB), pinkRGB: rgb(pinkRGB),
                opaqueTransmission: components(opaqueHit.directLight.transmission),
                clearTransmission: components(clearHit.directLight.transmission),
                pinkTransmission: components(pinkHit.directLight.transmission),
                pinkMembraneDistanceMetres: path
            )
        }
        return try OffscreenCheck.value(witness, "find matched receiver pixels ordered photo, clear, pink and opaque")
    }

    private static func rgb(_ color: SIMD4<UInt8>) -> [UInt8] { [color.x, color.y, color.z] }

    private static func components(_ value: SIMD3<Double>) -> [Double] { [value.x, value.y, value.z] }

    private static func studioPlate(edge: Int, source: SIMD2<Int>) -> RGBAImage {
        var image = RGBAImage(width: edge, height: edge)
        let center = SIMD2<Double>(Double(source.x) + 0.5, Double(source.y) + 0.5)
        let radius = 28.0
        for y in 0..<edge {
            for x in 0..<edge {
                let vertical = Double(y) / Double(edge - 1)
                let grain = Double((x * 17 + y * 31) % 7) - 3
                let base = SIMD3<Double>(108 + 14 * vertical + grain,
                                         103 + 13 * vertical + grain,
                                         98 + 11 * vertical + grain)
                let distance = simd_distance(SIMD2(Double(x) + 0.5, Double(y) + 0.5), center)
                let glow = min(1, max(0, 1.8 - distance / radius))
                let color = base + (SIMD3<Double>(250, 240, 224) - base) * glow
                image[y * edge + x] = [UInt8(color.x.rounded()), UInt8(color.y.rounded()), UInt8(color.z.rounded()), 255]
            }
        }
        return image
    }

    private static func components(_ value: SIMD3<Float>) -> [Double] { [Double(value.x), Double(value.y), Double(value.z)] }

    private static func write(_ image: RGBAImage, to url: URL) throws {
        let destination = try OffscreenCheck.value(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil),
            "open Round P membrane-shadow PNG"
        )
        CGImageDestinationAddImage(destination, try image.cgImage(), nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write Round P membrane-shadow PNG")
    }
}
