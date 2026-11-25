import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoRoundPinkCheck {
    private typealias Point = SIMD3<Double>

    private struct Swatch {
        let points: [SIMD3<Float>]
        let faceCounts: [Int]
        let indices: [Int]
        let color: SIMD3<Float>
    }

    private struct Witness: Encodable {
        let pixel: [Int]
        let clearRGB: [UInt8]
        let pinkRGB: [UInt8]
        let clearThroughput: [Double]
        let pinkThroughput: [Double]
        let predictedPinkThroughput: [Double]
        let pinkFilmDistanceMetres: Double
        let independentlyMeasuredDistanceMetres: Double
        let fourInterfacePointsMetres: [[Double]]
        let actualRearHitMetres: [Double]
    }

    private struct Report: Encodable {
        let assetSHA256: String
        let triangleCount: Int
        let frameSize: [Int]
        let cameraMetres: [Double]
        let reflectionPropCenterMetres: [Double]
        let matchedFourInterfaceRearRays: Int
        let changedBeautyPixels: Int
        let firstBouncePropHits: Int
        let pinkPixelsChangedByReflectionCard: Int
        let directPropHits: Int
        let foregroundInteriorPixelsChecked: Int
        let differingForegroundPixels: Int
        let previewPixelsEqual: Bool
        let witness: Witness
    }

    static func run(modelURL: URL, outputDirectory: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let data = try Data(contentsOf: modelURL, options: .mappedIfSafe)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try OffscreenCheck.require(sha == "2613a7c0cd087e09f5f7c85eeb18eb94c51bcb67e53bb79821312b8b54a3fc4e",
                                   "use the exact Round P static USDZ")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let fixtureDirectory = try fixtureDirectory(in: FileManager.default.temporaryDirectory)
        let scene = SceneState()
        scene.isPaused = true
        let wall = try await load(modelURL, into: scene, position: .zero)
        guard case .imported(let round) = wall.kind else { throw OffscreenCheck(step: "load the real Round P membrane") }
        let geometry = round.photoParts()
        let triangles = geometry.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        try OffscreenCheck.require(!geometry.isIncomplete && triangles == 279_112,
                                   "load all 279,112 real Round P triangles")
        let rearURL = try writeAsset("Stripe", parts: rearStrip(), in: fixtureDirectory)
        let rear = try await load(rearURL, into: scene, position: [-0.033, 0.006, -0.066])
        let photography = PhotoBackground()
        let camera = WorkspaceCamera(focus: .zero, yaw: 0, tilt: 0, distance: 0.155)
        let edge = 213
        let background = fixtureDirectory.appendingPathComponent("studio.png")
        try writePNG(studioPlate(edge: edge).cgImage(), to: background)
        try await photography.load(from: background, camera: camera)
        photography.setPhotorealistic(true)
        photography.setMembraneMaterial(.clear, for: wall.id)
        let sceneWithoutProp = [wall, rear]
        let before = try await render(photography, objects: sceneWithoutProp)

        let highlight = SIMD2<Double>(0.57, 0.35) * Double(edge)
        let launch = try OffscreenCheck.value(before.evidence.rays.compactMap { pixel, trace -> (Double, PhotoRayInterface)? in
            guard let entry = trace.interfaces.first, entry.fromIOR == 1, !entry.reflected,
                  entry.reflectedDirection.z > 0 else { return nil }
            let xy = SIMD2<Double>(Double(pixel % edge) + 0.5, Double(pixel / edge) + 0.5)
            return (simd_length_squared(xy - highlight), entry)
        }.min(by: { $0.0 < $1.0 })?.1, "a camera-facing first reflection aimed toward the studio card")
        let reflectionZ = Double(camera.eye.z) + 0.068
        let propPoint = launch.point + launch.reflectedDirection * ((reflectionZ - launch.point.z) / launch.reflectedDirection.z)
        let lightURL = try writeAsset("SoftCard", parts: lightCard(), in: fixtureDirectory)
        let prop = try await load(lightURL, into: scene, position: SIMD3<Float>(propPoint))
        try OffscreenCheck.require(prop.position.z - prop.size.z / 2 > camera.eye.z,
                                   "white reflection card is fully behind the camera plane")

        let set = sceneWithoutProp + [prop]
        let clear = try await render(photography, objects: set)
        photography.setMembraneMaterial(.roundPink, for: wall.id)
        let pink = try await render(photography, objects: set)
        let pinkWithoutCard = try RGBAImage(await photography.render(objects: sceneWithoutProp, mode: photography.renderMode).image)
        try OffscreenCheck.require(clear.evidence.width == edge && clear.evidence.height == edge &&
                                   pink.evidence.width == edge && pink.evidence.height == edge, "same fixed photo frame")
        let directProp = [clear, pink].reduce(0) { count, frame in
            count + frame.evidence.rays.values.count { $0.interfaces.isEmpty && $0.terminalObject == prop.id }
        }
        try OffscreenCheck.require(directProp == 0, "the reflection card produces no direct foreground occlusion")

        let four = clear.evidence.rays.filter { throughBothWalls($0.value, rear: rear.id) }
        try OffscreenCheck.require(!four.isEmpty, "four real membrane interfaces connect the lens to rear stripe geometry")
        var paired: [Witness] = []
        for index in four.keys.sorted() {
            guard let clearRay = four[index], let pinkRay = pink.evidence.rays[index],
                  let hit = clearRay.terminalPoint, let clearWeight = clearRay.terminalThroughput,
                  let pinkWeight = pinkRay.terminalThroughput else { throw OffscreenCheck(step: "matched rear ray transport evidence") }
            let points = clearRay.interfaces.map(\.point)
            let distance = simd_distance(points[0], points[1]) + simd_distance(points[2], points[3])
            let extinction = -distance * PhotoMembraneMaterial.pinkAbsorptionPerMetre
            let unscattered = 1 - PhotoMembraneMaterial.pinkSurfaceShare
            let predicted = clearWeight * (unscattered * unscattered) * Point(exp(extinction.x), exp(extinction.y), exp(extinction.z))
            try OffscreenCheck.require(samePrimaryPath(clearRay, pinkRay) && clearRay.membraneDistance == 0 &&
                                       distance > 0 && abs(distance - pinkRay.membraneDistance) <= 128 * Double.ulpOfOne &&
                                       positive(clearWeight) && positive(pinkWeight) &&
                                       simd_distance(predicted, pinkWeight) <= 128 * Double.ulpOfOne,
                                       "pink and clear reach the same rear surface while pink records both finite wall paths")
            paired.append(Witness(pixel: [index % edge, index / edge], clearRGB: rgb(clear.color[index]),
                                  pinkRGB: rgb(pink.color[index]), clearThroughput: values(clearWeight),
                                  pinkThroughput: values(pinkWeight), predictedPinkThroughput: values(predicted),
                                  pinkFilmDistanceMetres: pinkRay.membraneDistance,
                                  independentlyMeasuredDistanceMetres: distance, fourInterfacePointsMetres: points.map(values),
                                  actualRearHitMetres: values(hit)))
        }
        let representative = try OffscreenCheck.value(paired.max(by: { $0.pinkFilmDistanceMetres < $1.pinkFilmDistanceMetres }),
                                                       "representative shared pink/clear ray")

        let reflected = clear.evidence.rays.keys.sorted().filter { index in
            guard let clearRay = clear.evidence.rays[index], let pinkRay = pink.evidence.rays[index],
                  let baseRay = before.evidence.rays[index], samePrimaryPath(clearRay, pinkRay),
                  samePrimaryPath(clearRay, baseRay), let entry = clearRay.interfaces.first,
                  let a = firstCardHit(clearRay, card: prop.id), let b = firstCardHit(pinkRay, card: prop.id),
                  let point = a.terminalPoint, point == b.terminalPoint, point.z > Double(camera.eye.z) else { return false }
            return simd_distance(simd_normalize(point - entry.point), entry.reflectedDirection) < 128 * sqrt(Double.ulpOfOne)
                && clear.color[index] != before.color[index]
        }
        let changedReflection = reflected.count { pink.color[$0] != pinkWithoutCard[$0] }
        try OffscreenCheck.require(changedReflection > 0, "the same off-camera first reflection changes the pink still")

        var foreground = rear
        foreground.position.z = round.size.z / 2 + 0.008
        let frontSet = [wall, foreground, prop]
        let pinkFront = try await render(photography, objects: frontSet, longestEdge: 137)
        photography.setMembraneMaterial(.clear, for: wall.id)
        let clearFront = try await render(photography, objects: frontSet, longestEdge: 137)
        let foregroundPixels = try compareForeground(clearFront, pinkFront, owner: foreground.id)

        let previewClear = try RGBAImage(await photography.render(objects: set, mode: .preview).image)
        photography.setMembraneMaterial(.roundPink, for: wall.id)
        let previewPink = try RGBAImage(await photography.render(objects: set, mode: .preview).image)
        try OffscreenCheck.require(previewClear.bytes == previewPink.bytes, "material switch leaves the editing preview identical")
        let changedBeauty = (0..<(edge * edge)).count { clear.color[$0] != pink.color[$0] }
        try OffscreenCheck.require(changedBeauty > 0, "pink and clear produce distinct stills in the fixed setup")

        try writePNG(clear.color.cgImage(), to: outputDirectory.appendingPathComponent("round-p-clear-beauty.png"))
        try writePNG(pink.color.cgImage(), to: outputDirectory.appendingPathComponent("round-p-pink-beauty.png"))
        let report = Report(assetSHA256: sha, triangleCount: triangles, frameSize: [edge, edge], cameraMetres: values(Point(camera.eye)),
                            reflectionPropCenterMetres: values(Point(prop.position)), matchedFourInterfaceRearRays: paired.count,
                            changedBeautyPixels: changedBeauty, firstBouncePropHits: reflected.count,
                            pinkPixelsChangedByReflectionCard: changedReflection, directPropHits: directProp,
                            foregroundInteriorPixelsChecked: foregroundPixels, differingForegroundPixels: 0,
                            previewPixelsEqual: true, witness: representative)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("round-p-pink-check.json"), options: .atomic)
        print("Round P pink: \(paired.count) paired through-wall rear rays, \(reflected.count) first reflection rays, \(changedReflection) changed reflection pixels, \(foregroundPixels) unchanged foreground pixels")
    }

    private static func render(_ photo: PhotoBackground, objects: [SceneObject], longestEdge: Int? = nil) async throws
        -> (color: RGBAImage, evidence: PhotoTransmissionEvidence) {
        let frame = try await photo.render(objects: objects, longestEdge: longestEdge, mode: photo.renderMode, captureEvidence: true)
        try OffscreenCheck.require(frame.incompleteModels.isEmpty, "real photo renderer includes all studio geometry")
        return try (RGBAImage(frame.image), OffscreenCheck.value(frame.transmission, "actual photo ray evidence"))
    }

    private static func throughBothWalls(_ ray: PhotoRayEvidence, rear: UUID) -> Bool {
        ray.terminalObject == rear && ray.interfaces.count == 4 && ray.interfaces.allSatisfy { !$0.reflected }
            && ray.interfaces.enumerated().allSatisfy { $0.isMultiple(of: 2) ? $1.fromIOR == 1 && $1.toIOR > 1 : $1.fromIOR > 1 && $1.toIOR == 1 }
    }

    private static func samePrimaryPath(_ a: PhotoRayEvidence, _ b: PhotoRayEvidence) -> Bool {
        a.interfaces == b.interfaces && a.terminalObject == b.terminalObject && a.terminalPoint == b.terminalPoint
    }

    private static func firstCardHit(_ ray: PhotoRayEvidence, card: UUID) -> PhotoRayReflectionEvidence? {
        ray.reflections.first { $0.firstInterface == 0 && $0.interfaceCount == 1 && $0.terminalObject == card && $0.weight > 0 }
    }

    private static func positive(_ vector: Point) -> Bool {
        vector.indices.allSatisfy { vector[$0].isFinite && vector[$0] > 0 }
    }

    private static func compareForeground(_ clear: (color: RGBAImage, evidence: PhotoTransmissionEvidence),
                                          _ pink: (color: RGBAImage, evidence: PhotoTransmissionEvidence), owner: UUID) throws -> Int {
        let a = clear.evidence.rays.filter { $0.value.terminalObject == owner && $0.value.interfaces.isEmpty }
        let b = pink.evidence.rays.filter { $0.value.terminalObject == owner && $0.value.interfaces.isEmpty }
        try OffscreenCheck.require(!a.isEmpty && a.keys.sorted() == b.keys.sorted() && a.allSatisfy { index, ray in
            guard let corresponding = b[index] else { return false }
            return samePrimaryPath(ray, corresponding)
        }, "the same moved opaque object directly occludes the pink and clear membranes")
        let width = clear.evidence.width, height = clear.evidence.height
        let interiors = a.keys.filter { index in
            let x = index % width, y = index / width
            return x > 0 && x < width - 1 && y > 0 && y < height - 1 &&
                (-1...1).allSatisfy { dy in (-1...1).allSatisfy { dx in a[index + dy * width + dx] != nil } }
        }
        try OffscreenCheck.require(!interiors.isEmpty && interiors.allSatisfy { clear.color[$0] == pink.color[$0] },
                                   "opaque foreground pixels do not inherit film tint")
        return interiors.count
    }

    private static func studioPlate(edge: Int) -> RGBAImage {
        var image = RGBAImage(width: edge, height: edge)
        for y in 0..<edge {
            for x in 0..<edge {
                let point = SIMD2<Double>(Double(x), Double(y)) / Double(edge - 1)
                let falloff = exp(-1.7 * simd_length_squared(point - [0.44, 0.34]))
                let grey = UInt8((50 + 13 * falloff).rounded())
                image[y * edge + x] = [grey, grey, grey, 255]
            }
        }
        return image
    }

    private static func rearStrip() -> [Swatch] {
        let count = 15, w: Float = 0.072, halfHeight: Float = 0.011
        return (0..<count).map { index in
            let left = w * (Float(index) / Float(count) - 0.5)
            let right = left + w / Float(count)
            return Swatch(points: [[left, -halfHeight, 0], [right, -halfHeight, 0], [right, halfHeight, 0], [left, halfHeight, 0]],
                          faceCounts: [4], indices: [0, 1, 2, 3], color: index.isMultiple(of: 2) ? [0.34, 0.67, 0.68] : [0.07, 0.11, 0.12])
        }
    }

    private static func lightCard() -> [Swatch] {
        let count = 32
        let shades: [SIMD3<Float>] = [[1.0, 0.98, 0.94], [0.90, 0.89, 0.86], [0.70, 0.69, 0.66], [0.48, 0.48, 0.46]]
        return shades.enumerated().map { i, shade in
            let diskRadius = [Float(0.61), 0.76, 0.89, 1][i]
            let z = Float(i) * 0.0001 - 0.00015
            let points = (0..<count).map { index -> SIMD3<Float> in
                let angle = 2 * Float.pi * Float(index) / Float(count)
                return [0.041 * diskRadius * cos(angle), 0.032 * diskRadius * sin(angle), z]
            }
            return Swatch(points: points, faceCounts: [count], indices: Array(0..<count), color: shade)
        }
    }

    private static func fixtureDirectory(in parent: URL) throws -> URL {
        let url = parent.appendingPathComponent("studio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private static func load(_ url: URL, into scene: SceneState, position: SIMD3<Float>) async throws -> SceneObject {
        let id = try await scene.importModel(from: url)
        scene.setPosition(position, for: id)
        return try OffscreenCheck.value(scene.selectedObject, "selected \(url.lastPathComponent)")
    }

    private static func writeAsset(_ name: String, parts: [Swatch], in directory: URL) throws -> URL {
        let source = directory.appendingPathComponent(name + ".usda")
        let output = directory.appendingPathComponent(name + ".usdz")
        var text = """
        #usda 1.0
        (
            defaultPrim = "\(name)"
            metersPerUnit = 1
            upAxis = "Y"
        )
        def Xform "\(name)" {
        """ + "\n"
        for (index, part) in parts.enumerated() {
            let color = part.color
            let points = part.points.map { "(\($0.x), \($0.y), \($0.z))" }.joined(separator: ", ")
            let counts = part.faceCounts.map(String.init).joined(separator: ", ")
            let indices = part.indices.map(String.init).joined(separator: ", ")
            text += """
                def Material "Tint\(index)" {
                    token outputs:surface.connect = </\(name)/Tint\(index)/PBR.outputs:surface>
                    def Shader "PBR" {
                        uniform token info:id = "UsdPreviewSurface"
                        color3f inputs:diffuseColor = (\(color.x), \(color.y), \(color.z))
                        float inputs:roughness = 1
                        token outputs:surface
                    }
                }
                def Mesh "Swatch\(index)" (prepend apiSchemas = ["MaterialBindingAPI"]) {
                    uniform token subdivisionScheme = "none"
                    bool doubleSided = true
                    rel material:binding = </\(name)/Tint\(index)>
                    point3f[] points = [\(points)]
                    int[] faceVertexCounts = [\(counts)]
                    int[] faceVertexIndices = [\(indices)]
                }
            """ + "\n"
        }
        try (text + "}\n").write(to: source, atomically: true, encoding: .utf8)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/usdzip")
        zip.currentDirectoryURL = directory
        zip.arguments = ["--arkitAsset", source.lastPathComponent, output.lastPathComponent]
        let log = Pipe()
        zip.standardOutput = log
        zip.standardError = log
        try zip.run()
        let diagnostics = log.fileHandleForReading.readDataToEndOfFile()
        zip.waitUntilExit()
        if zip.terminationStatus != 0 { throw PhotoCheckError(String(decoding: diagnostics, as: UTF8.self)) }
        return output
    }

    private static func values(_ v: Point) -> [Double] { [v.x, v.y, v.z] }
    private static func rgb(_ v: SIMD4<UInt8>) -> [UInt8] { [v.x, v.y, v.z] }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        let output = try OffscreenCheck.value(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil),
                                              "open Round P pink photography PNG")
        CGImageDestinationAddImage(output, image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(output), "write Round P pink photography PNG")
    }
}
