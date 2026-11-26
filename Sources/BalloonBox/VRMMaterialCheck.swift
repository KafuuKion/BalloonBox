import AppKit
import CryptoKit
import ImageIO
import Metal
import RealityKit
import UniformTypeIdentifiers
import simd

@MainActor
enum VRMMaterialCheck {
    private typealias Point = SIMD3<Float>

    private struct NativePart {
        let subject: VRMPhotoSubject
        let bridge: VRMWorkspaceEntity
        let model: ModelEntity
        let mesh: LowLevelMesh
        let photo: [PhotoObject]
        let native: [PhotoMesh]
    }

    private struct MaterialEvidence: Encodable {
        let fixtureSHA256: String
        let fixtureBytes: Int
        let fixtureParts: Int
        let previewOpaqueAlphaZeroRGB: [UInt8]
        let previewMaskHoleMatchesBoard: Bool
        let previewMaskOpaqueDiffersFromBoard: Bool
        let previewBlendLinearError: Double
        let previewOpaqueColorMultiplier: [Double]
        let stillOpaqueAlphaZeroRGB: [UInt8]
        let stillMaskHoleMatchesBoard: Bool
        let stillMaskOpaqueDiffersFromBoard: Bool
        let stillBlendLinearError: Double
        let stillOpaqueColorMultiplier: [Double]
        let twistSHA256: String
        let twistBytes: Int
        let twistParts: Int
        let twistTextureParts: Int
        let twistToonParts: Int
        let nativeTextureParts: Int
        let nativePartsWithToonSource: Int
        let textureVariationPixels: Int
        let textureUniqueColors: Int
        let samePhotoGeometryWithMaterialRemoved: Bool
        let nativeGeometryAndAttributesMatchPhoto: Bool
        let nativeMaterialsPersistAcrossPose: Bool
        let nativeTextureChangedPixels: Int
        let nativeFixtureRGBA: [[UInt8]]
        let balloonPreviewPixels: Int
        let avatarPreviewPixels: Int
        let balloonStillPixels: Int
        let avatarStillPixels: Int
        let createdWindow: Bool
    }

    private struct FixtureModeResult {
        let opaque: SIMD4<UInt8>
        let maskHoleMatchesBoard: Bool
        let maskOpaqueDiffersFromBoard: Bool
        let blendError: Double
        let vertexMultiplier: [Double]
    }

    static func run(twistURL: URL, fixtureURL: URL, outputDirectory: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let twistData = try Data(contentsOf: twistURL, options: .mappedIfSafe)
        let twistSHA = digest(twistData)
        try OffscreenCheck.require(twistData.count == 10_776_032 &&
                                   twistSHA == "12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2",
                                   "use the pinned public Pixiv Twist VRM")
        let fixtureData = try Data(contentsOf: fixtureURL, options: .mappedIfSafe)
        let fixtureSHA = digest(fixtureData)
        try OffscreenCheck.require(fixtureData.count == 5_536 &&
                                   fixtureSHA == "e4011470cc06c2db58689e36dcad10a8fc54b74fdee21b8af9e11b959a85b805",
                                   "use the generated embedded alpha and vertex-color fixture")

        let fixture = VRMPhotoStage()
        try await fixture.load(from: fixtureURL, rightEdge: 0)
        for axis in 0..<3 { fixture.setPosition(0, axis: axis) }
        let fixtureSubject = try OffscreenCheck.value(fixture.subject, "material fixture subject")
        let fixtureParts = try fixtureSubject.photoObjects()
        try checkFixtureSource(fixtureParts)

        let frameSize = SIMD2<Int>(960, 640)
        let fixtureCamera = WorkspaceCamera(focus: [0, 1.10, 0], yaw: 0, tilt: 0, distance: 5.5)
        let fixturePhoto = PhotoBackground()
        fixturePhoto.presentScene(camera: fixtureCamera)
        let plate = try OffscreenCheck.value(fixturePhoto.previewPhoto, "fixed studio plate")
        let preview = try await fixturePhoto.render(objects: [], mode: .preview, vrm: fixtureSubject,
                                                    workspaceCamera: fixtureCamera)
        let still = try await fixturePhoto.render(objects: [], mode: .photorealistic(membranes: [:]),
                                                  vrm: fixtureSubject, workspaceCamera: fixtureCamera)
        try write(preview.image, to: outputDirectory.appendingPathComponent("material-fixture-preview.png"))
        try write(still.image, to: outputDirectory.appendingPathComponent("material-fixture-still.png"))

        let previewBoard = try projectedBoard(fixtureParts[0], camera: fixtureCamera, size: frameSize)
        let stillBoard = try await transmittedBoard(fixtureParts[0], photo: plate, camera: fixtureCamera, size: frameSize)
        let previewResult = try checkFixtureDrawing(try RGBAImage(preview.image), board: previewBoard,
                                                    parts: fixtureParts, subject: fixtureSubject,
                                                    camera: fixtureCamera, size: frameSize)
        let stillResult = try checkFixtureDrawing(try RGBAImage(still.image), board: stillBoard,
                                                  parts: fixtureParts, subject: fixtureSubject,
                                                  camera: fixtureCamera, size: frameSize)

        let workspace = SceneState()
        workspace.isPaused = true
        let workspaceCamera = WorkspaceCamera(focus: [0.65, 0.98, 0], yaw: 0, tilt: 0, distance: 3.9)
        workspace.editorCamera = workspaceCamera
        let viewport = WorkspaceARView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        try OffscreenCheck.require(viewport.window == nil, "native material path remains windowless")
        try await workspace.importVRM(from: twistURL)
        let original = try await nativeSample(viewport, scene: workspace)
        let materialCheck = try checkNativeMaterials(original)
        let balloonEntities = workspace.objects.compactMap { viewport.offscreenEntity($0.id) }
        let nativeRGB = try await VRMNativeMaterialCapture.render(entities: balloonEntities + [original.bridge.root],
                                                                  camera: workspaceCamera, width: 720, height: 480)
        let flatEntity = original.model.clone(recursive: true)
        flatEntity.transform = original.bridge.root.transform
        flatEntity.model?.materials = original.model.model?.materials.map { material in
            guard var plain = material as? PhysicallyBasedMaterial else { return material }
            plain.baseColor.texture = nil
            return plain
        } ?? []
        let nativeFlat = try await VRMNativeMaterialCapture.render(entities: balloonEntities + [flatEntity],
                                                                   camera: workspaceCamera, width: 720, height: 480)
        let nativeDifferences = (0..<(720 * 480)).count { nativeRGB[$0] != nativeFlat[$0] }
        try OffscreenCheck.require(nativeDifferences > 0, "actual RealityKit pixels change when the texture is removed from the same geometry")
        try write(nativeRGB.cgImage(), to: outputDirectory.appendingPathComponent("twist-realitykit.png"))
        let materialless = original.photo.map { object -> PhotoObject in
            var copy = object
            copy.material = nil
            return copy
        }
        let geometryMatches = samePhotoGeometry(original.photo, materialless)
        try OffscreenCheck.require(geometryMatches, "removing photo materials preserves every Twist part's world transform and geometry")

        let photography = PhotoBackground()
        photography.presentScene(camera: workspaceCamera)
        let previewStudio = try await renderPixels(photography, objects: [], camera: workspaceCamera, mode: .preview)
        let previewBalloon = try await renderPixels(photography, objects: workspace.objects, camera: workspaceCamera, mode: .preview)
        let previewAvatar = try await renderPixels(photography, objects: [], subject: original.subject,
                                                  camera: workspaceCamera, mode: .preview)
        let previewCombined = try await renderPixels(photography, objects: workspace.objects, subject: original.subject,
                                                     camera: workspaceCamera, mode: .preview)
        let stillStudio = try await renderPixels(photography, objects: [], camera: workspaceCamera,
                                                 mode: .photorealistic(membranes: [:]))
        let stillBalloon = try await renderPixels(photography, objects: workspace.objects, camera: workspaceCamera,
                                                  mode: .photorealistic(membranes: [:]))
        let stillAvatar = try await renderPixels(photography, objects: [], subject: original.subject, camera: workspaceCamera,
                                                 mode: .photorealistic(membranes: [:]))
        let stillCombined = try await renderPixels(photography, objects: workspace.objects, subject: original.subject,
                                                  camera: workspaceCamera, mode: .photorealistic(membranes: [:]))
        try write(previewCombined.image, to: outputDirectory.appendingPathComponent("twist-balloon-preview.png"))
        try write(stillCombined.image, to: outputDirectory.appendingPathComponent("twist-balloon-still.png"))
        try write(previewAvatar.image, to: outputDirectory.appendingPathComponent("twist-textured-preview.png"))

        let previewCounts = visibleCounts(studio: previewStudio.pixels, balloon: previewBalloon.pixels,
                                          avatar: previewAvatar.pixels, combined: previewCombined.pixels)
        let stillCounts = visibleCounts(studio: stillStudio.pixels, balloon: stillBalloon.pixels,
                                        avatar: stillAvatar.pixels, combined: stillCombined.pixels)
        try OffscreenCheck.require(previewCounts.balloon > 0 && previewCounts.avatar > 0 &&
                                   stillCounts.balloon > 0 && stillCounts.avatar > 0,
                                   "the same studio frame visibly contains both the balloon and textured Twist in preview and still")

        let textureComparison = try compareTextureToFlat(original.photo, camera: workspaceCamera, size: frameSize)
        try OffscreenCheck.require(textureComparison.differingPixels > 0 && textureComparison.uniqueColors > 1,
                                   "the embedded Twist textures produce visible color variation beyond its material factors")
        let posed = try await setExpressionAndSample(viewport, scene: workspace)
        let nativeStable = original.bridge === posed.bridge && original.model === posed.model && original.mesh === posed.mesh &&
            original.bridge.nativeMaterialDiagnostics == posed.bridge.nativeMaterialDiagnostics &&
            materialAttributesMatch(posed.photo, posed.native)
        try OffscreenCheck.require(nativeStable, "native texture bindings and UV/color attributes persist on the same mesh after a pose edit")

        try await workspace.importVRM(from: fixtureURL)
        let replacement = try OffscreenCheck.value(workspace.vrm.subject, "native embedded alpha fixture")
        workspace.setPosition(.zero, for: replacement.id)
        let nativeFixture = try await nativeSample(viewport, scene: workspace)
        let nativeAlpha = nativeFixture.bridge.nativeMaterialDiagnostics
        try OffscreenCheck.require(nativeAlpha.count == 5 && nativeAlpha[1].alpha == .opaque &&
                                   nativeAlpha[2].alpha == .mask && nativeAlpha[2].alphaThreshold == 0.5 &&
                                   nativeAlpha[3].alpha == .blend, "native texture parts carry authored alpha modes")
        let alphaImage = try await VRMNativeMaterialCapture.render(entities: [nativeFixture.bridge.root], camera: fixtureCamera,
                                                                   width: frameSize.x, height: frameSize.y)
        try write(alphaImage.cgImage(), to: outputDirectory.appendingPathComponent("material-fixture-realitykit.png"))
        let nativeUVSamples: [(Int, Float, Float)] = [
            (1, 0.25, 0.25), (2, 0.25, 0.25), (2, 0.25, 0.75), (3, 0.75, 0.25), (1, 0.75, 0.25),
            (1, 0.25, 0.75),
        ]
        let nativeWitnesses = try nativeUVSamples.map { part, u, v in
            try pixel(alphaImage, part: nativeFixture.photo[part], subject: nativeFixture.subject, camera: fixtureCamera,
                      size: frameSize, u: u, v: v)
        }
        let nativeOpaque = nativeWitnesses[0], nativeHole = nativeWitnesses[1]
        let nativeSolid = nativeWitnesses[2], nativeBlend = nativeWitnesses[3], nativeUnblended = nativeWitnesses[4]
        let nativeSolidReference = nativeWitnesses[5]
        try OffscreenCheck.require(nativeOpaque.x > nativeOpaque.y && nativeHole.y > nativeHole.x && nativeHole.y > nativeHole.z &&
                                   near(nativeSolid, nativeSolidReference, tolerance: 12) &&
                                   nativeBlend != nativeHole && nativeBlend != nativeUnblended,
                                   "RealityKit draws opaque RGB, exposes the rear board through MASK, and blends the translucent texel")

        let report = MaterialEvidence(
            fixtureSHA256: fixtureSHA, fixtureBytes: fixtureData.count, fixtureParts: fixtureParts.count,
            previewOpaqueAlphaZeroRGB: rgb(previewResult.opaque),
            previewMaskHoleMatchesBoard: previewResult.maskHoleMatchesBoard,
            previewMaskOpaqueDiffersFromBoard: previewResult.maskOpaqueDiffersFromBoard,
            previewBlendLinearError: previewResult.blendError, previewOpaqueColorMultiplier: previewResult.vertexMultiplier,
            stillOpaqueAlphaZeroRGB: rgb(stillResult.opaque),
            stillMaskHoleMatchesBoard: stillResult.maskHoleMatchesBoard,
            stillMaskOpaqueDiffersFromBoard: stillResult.maskOpaqueDiffersFromBoard,
            stillBlendLinearError: stillResult.blendError, stillOpaqueColorMultiplier: stillResult.vertexMultiplier,
            twistSHA256: twistSHA, twistBytes: twistData.count, twistParts: original.photo.count,
            twistTextureParts: materialCheck.textureParts, twistToonParts: materialCheck.toonParts,
            nativeTextureParts: materialCheck.nativeTextureParts, nativePartsWithToonSource: materialCheck.nativeToonParts,
            textureVariationPixels: textureComparison.differingPixels, textureUniqueColors: textureComparison.uniqueColors,
            samePhotoGeometryWithMaterialRemoved: geometryMatches, nativeGeometryAndAttributesMatchPhoto: materialCheck.geometryMatches,
            nativeMaterialsPersistAcrossPose: nativeStable, nativeTextureChangedPixels: nativeDifferences,
            nativeFixtureRGBA: nativeWitnesses.map { [$0.x, $0.y, $0.z, $0.w] },
            balloonPreviewPixels: previewCounts.balloon, avatarPreviewPixels: previewCounts.avatar,
            balloonStillPixels: stillCounts.balloon, avatarStillPixels: stillCounts.avatar, createdWindow: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("vrm-material-check.json"), options: .atomic)
        print("VRM materials: fixture alpha and vertex color passed; Twist \(materialCheck.textureParts) textures, \(nativeDifferences) RealityKit texture-dependent pixels")
    }

    private static func checkFixtureSource(_ parts: [PhotoObject]) throws {
        try OffscreenCheck.require(parts.count == 5 && (parts[0].material?.alphaMode ?? .opaque) == .opaque &&
                                   parts[1].material?.alphaMode == .opaque && parts[2].material?.alphaMode == .mask &&
                                   parts[3].material?.alphaMode == .blend && parts[4].material?.alphaMode == .opaque,
                                   "fixture imports one rear board and the authored OPAQUE/MASK/BLEND parts")
        try OffscreenCheck.require(parts.dropFirst().allSatisfy { $0.material?.baseColorTexture?.image.width == 2 &&
                                                                 $0.material?.baseColorTexture?.image.height == 2 &&
                                                                 $0.mesh.texcoords[0]?.count == $0.mesh.positions.count },
                                   "embedded texture dimensions and UV0 are preserved on every tile")
        try OffscreenCheck.require(parts[4].mesh.vertexColors?.count == parts[4].mesh.positions.count,
                                   "normalized COLOR_0 is preserved on the opaque multiplier tile")
    }

    private static func checkFixtureDrawing(_ image: RGBAImage, board: RGBAImage, parts: [PhotoObject],
                                            subject: VRMPhotoSubject, camera: WorkspaceCamera,
                                            size: SIMD2<Int>) throws -> FixtureModeResult {
        let opaque = try pixel(image, part: parts[1], subject: subject, camera: camera, size: size, u: 0.25, v: 0.25)
        let opaqueBase = try pixel(board, part: parts[0], subject: subject, camera: camera, size: size,
                                   point: [-1.35 - 0.18, 1.10 + 0.18, -0.15])
        try OffscreenCheck.require(opaque != opaqueBase && opaque.x > opaque.y && opaque.x > opaque.z,
                                   "OPAQUE retains RGB at the alpha-zero texel")

        let maskHole = try pixel(image, part: parts[2], subject: subject, camera: camera, size: size, u: 0.25, v: 0.25)
        let maskHoleBase = try pixel(board, part: parts[0], subject: subject, camera: camera, size: size,
                                     point: [-0.45 - 0.18, 1.10 + 0.18, -0.15])
        let maskLow = try pixel(image, part: parts[2], subject: subject, camera: camera, size: size, u: 0.75, v: 0.25)
        let maskLowBase = try pixel(board, part: parts[0], subject: subject, camera: camera, size: size,
                                    point: [-0.45 + 0.18, 1.10 + 0.18, -0.15])
        let maskSolid = try pixel(image, part: parts[2], subject: subject, camera: camera, size: size, u: 0.25, v: 0.75)
        let maskSolidBase = try pixel(board, part: parts[0], subject: subject, camera: camera, size: size,
                                      point: [-0.45 - 0.18, 1.10 - 0.18, -0.15])
        let holes = near(maskHole, maskHoleBase, tolerance: 2) && near(maskLow, maskLowBase, tolerance: 2)
        let solid = maskSolid != maskSolidBase && maskSolid.w == .max
        try OffscreenCheck.require(holes && solid, "MASK reveals the board below alpha 0.5 and draws the alpha 0.5 texel")

        let blend = try pixel(image, part: parts[3], subject: subject, camera: camera, size: size, u: 0.75, v: 0.25)
        let blendBase = try pixel(board, part: parts[0], subject: subject, camera: camera, size: size,
                                  point: [0.45 + 0.18, 1.10 + 0.18, -0.15])
        let opaqueSameTexel = try pixel(image, part: parts[1], subject: subject, camera: camera, size: size, u: 0.75, v: 0.25)
        let expected = linear(rgbVector(opaqueSameTexel)) * (64.0 / 255) + linear(rgbVector(blendBase)) * (191.0 / 255)
        let actual = linear(rgbVector(blend))
        let blendError = simd_distance(actual, expected)
        try OffscreenCheck.require(blend.w == .max && blend != blendBase && blendError < 0.025,
                                   "BLEND applies the authored fractional alpha over the rear board without opaque coverage")

        let colorTile = try pixel(image, part: parts[4], subject: subject, camera: camera, size: size, u: 0.75, v: 0.75)
        let colorSource = try pixel(image, part: parts[1], subject: subject, camera: camera, size: size, u: 0.75, v: 0.75)
        let ratios = SIMD3(actualLinear(colorTile)) / simd_max(SIMD3(actualLinear(colorSource)), .init(repeating: 0.0001))
        let expectedRatios = SIMD3<Double>(0.5, 0.8 * 128 / 255, 64 / 255)
        try OffscreenCheck.require(simd_distance(ratios, expectedRatios) < 0.035,
                                   "OPAQUE multiplies texture RGB by the material factor and normalized COLOR_0")
        return FixtureModeResult(opaque: opaque, maskHoleMatchesBoard: holes, maskOpaqueDiffersFromBoard: solid,
                                 blendError: blendError, vertexMultiplier: [ratios.x, ratios.y, ratios.z])
    }

    private static func projectedBoard(_ object: PhotoObject, camera: WorkspaceCamera, size: SIMD2<Int>) throws -> RGBAImage {
        let surface = try projectPhotoObjects([object], camera: camera, intrinsics: nil, width: size.x, height: size.y)
        return try RGBAImage(surface.color.cgImage())
    }

    private static func transmittedBoard(_ object: PhotoObject, photo: FixedCameraPhoto, camera: WorkspaceCamera,
                                         size: SIMD2<Int>) async throws -> RGBAImage {
        let (pixels, _, _) = try await renderPhotoTransmission([object], membranes: [:], camera: camera, photo: photo,
                                                            depthScale: nil, width: size.x, height: size.y,
                                                            captureEvidence: false, lighting: nil)
        return try RGBAImage(pixels.cgImage())
    }

    private static func pixel(_ image: RGBAImage, part: PhotoObject, subject: VRMPhotoSubject,
                              camera: WorkspaceCamera, size: SIMD2<Int>, u: Float, v: Float) throws -> SIMD4<UInt8> {
        guard part.mesh.positions.count == 4 else { throw OffscreenCheck(step: "fixture quad vertex coordinates") }
        let x = part.mesh.positions.reduce(Float.zero) { $0 + $1.x } / 4
        let y = part.mesh.positions.reduce(Float.zero) { $0 + $1.y } / 4
        let local = SIMD3(x + (u - 0.5) * 0.72, y + (0.5 - v) * 0.72, part.mesh.positions.map(\.z).reduce(0, +) / 4)
        return try pixel(image, part: part, subject: subject, camera: camera, size: size, localPoint: local)
    }

    private static func pixel(_ image: RGBAImage, part: PhotoObject, subject: VRMPhotoSubject,
                              camera: WorkspaceCamera, size: SIMD2<Int>, point: Point) throws -> SIMD4<UInt8> {
        try pixel(image, part: part, subject: subject, camera: camera, size: size, localPoint: point - [0, 1.10, 0])
    }

    private static func pixel(_ image: RGBAImage, part: PhotoObject, subject: VRMPhotoSubject,
                              camera: WorkspaceCamera, size: SIMD2<Int>, localPoint: Point) throws -> SIMD4<UInt8> {
        let world = part.position + part.orientation.act(localPoint * part.size)
        let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: nil, width: size.x, height: size.y)
        let offset = SIMD3<Double>(world) - geometry.eye
        let screen = geometry.project(geometry.viewPoint(offset))
        let x = Int(screen.x.rounded(.down)), y = Int(screen.y.rounded(.down))
        guard x >= 0, x < image.width, y >= 0, y < image.height else { throw OffscreenCheck(step: "projected fixture witness inside frame") }
        return image[y * image.width + x]
    }

    private static func checkNativeMaterials(_ sample: NativePart) throws -> (textureParts: Int, toonParts: Int, nativeTextureParts: Int, nativeToonParts: Int, geometryMatches: Bool) {
        let diagnostics = sample.bridge.nativeMaterialDiagnostics
        try OffscreenCheck.require(sample.photo.count == 13 && sample.native.count == sample.photo.count &&
                                   diagnostics.count == sample.photo.count && diagnostics.allSatisfy({ $0.alpha == .opaque }),
                                   "all 13 native Twist parts use authored opaque materials")
        let textureParts = sample.photo.indices.filter { sample.photo[$0].material?.baseColorTexture != nil }
        let toonParts = sample.photo.indices.filter { sample.photo[$0].material?.toon != nil }
        let nativeTextureParts = diagnostics.filter { $0.textureSize != nil }
        let nativeToonParts = diagnostics.filter(\.sourceHasToon)
        try OffscreenCheck.require(!textureParts.isEmpty && !toonParts.isEmpty &&
                                   nativeTextureParts.count >= textureParts.count && nativeToonParts.count == toonParts.count &&
                                   nativeTextureParts.allSatisfy({ $0.kind == .physicallyBased && $0.alpha == .opaque &&
                                                                  $0.textureSize.map({ $0.x > 0 && $0.y > 0 }) == true &&
                                                                  $0.uvIndex != nil && $0.wrapS != nil && $0.wrapT != nil &&
                                                                  $0.minFilter != nil && $0.magFilter != nil }),
                                   "real RealityKit materials bind embedded textures, UV sets and sampler state")
        let nativeGeometryMatches = materialAttributesMatch(sample.photo, sample.native)
        try OffscreenCheck.require(nativeGeometryMatches, "uploaded UV and vertex-color buffers match the photo mesh")
        for index in textureParts {
            guard let diagnostic = diagnostics.first(where: { $0.index == index }),
                  let texture = sample.photo[index].material?.baseColorTexture else {
                throw OffscreenCheck(step: "match source and native texture part indices")
            }
            try OffscreenCheck.require(diagnostic.uvIndex == texture.texCoord && diagnostic.textureSize == [texture.image.width, texture.image.height],
                                       "native material uses the source texture and its authored TEXCOORD index")
        }
        return (textureParts.count, toonParts.count, nativeTextureParts.count, nativeToonParts.count, nativeGeometryMatches)
    }

    private static func nativeSample(_ viewport: WorkspaceARView, scene: SceneState) async throws -> NativePart {
        let subject = try OffscreenCheck.value(scene.vrm.subject, "active Twist subject")
        viewport.syncForOffscreenCheck(scene)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(15))
        while viewport.offscreenAvatarPoseID != subject.poseID && clock.now < deadline {
            if let error = viewport.offscreenAvatarError { throw OffscreenCheck(step: "native textured mesh update: \(error)") }
            try await Task.sleep(for: .milliseconds(8))
        }
        try OffscreenCheck.require(viewport.offscreenAvatarPoseID == subject.poseID,
                                   "native viewport reaches the same requested textured pose")
        let bridge = try OffscreenCheck.value(viewport.offscreenAvatar, "native RealityKit VRM bridge")
        let model = try OffscreenCheck.value(bridge.modelEntities.first, "native textured ModelEntity")
        let component = try OffscreenCheck.value(model.model, "native textured ModelComponent")
        let mesh = try OffscreenCheck.value(component.mesh.lowLevelMesh, "native textured LowLevelMesh")
        let allocation = try OffscreenCheck.value(bridge.allocatedMesh, "retained native mesh allocation")
        let photo = try subject.photoObjects()
        let native = bridge.readback()
        try OffscreenCheck.require(viewport.window == nil && bridge.id == subject.id && model.parent === bridge.root &&
                                   component.materials.count == photo.count && mesh.parts.count == photo.count && native.count == photo.count,
                                   "one no-window RealityKit entity contains every shared photo material part")
        for (expected, uploaded) in zip(photo, native) {
            try OffscreenCheck.require(expected.mesh.positions == uploaded.positions && expected.mesh.indices == uploaded.indices,
                                       "native vertices and indices match the immutable photo part")
        }
        return NativePart(subject: subject, bridge: bridge, model: model, mesh: allocation, photo: photo, native: native)
    }

    private static func setExpressionAndSample(_ viewport: WorkspaceARView, scene: SceneState) async throws -> NativePart {
        let before = try OffscreenCheck.value(scene.vrm.subject, "Twist before expression edit")
        scene.vrm.setExpression("happy", weight: 0.5)
        let after = try await nativeSample(viewport, scene: scene)
        try OffscreenCheck.require(before.id == after.subject.id && before.poseID != after.subject.poseID,
                                   "the same avatar identity receives a changed expression pose")
        return after
    }

    private static func materialAttributesMatch(_ photo: [PhotoObject], _ native: [PhotoMesh]) -> Bool {
        guard photo.count == native.count else { return false }
        return zip(photo, native).allSatisfy { expected, actual in
            let coords = expected.mesh.texcoords.allSatisfy { set, values in
                actual.texcoords[set] == values.map { SIMD2($0.x, 1 - $0.y) }
            }
            let colors = expected.mesh.vertexColors.map { $0 == actual.vertexColors } ??
                (actual.vertexColors?.allSatisfy { $0 == .one } == true)
            return coords && colors
        }
    }

    private static func samePhotoGeometry(_ textured: [PhotoObject], _ materialless: [PhotoObject]) -> Bool {
        guard textured.count == materialless.count else { return false }
        return zip(textured, materialless).allSatisfy { a, b in
            a.position == b.position && a.orientation == b.orientation && a.size == b.size &&
                a.mesh.positions == b.mesh.positions && a.mesh.indices == b.mesh.indices && a.color == b.color
        }
    }

    private static func compareTextureToFlat(_ objects: [PhotoObject], camera: WorkspaceCamera,
                                             size: SIMD2<Int>) throws -> (differingPixels: Int, uniqueColors: Int) {
        let textured = try RGBAImage(projectPhotoObjects(objects, camera: camera, intrinsics: nil,
                                                          width: size.x, height: size.y).color.cgImage())
        let materialless = objects.map { object -> PhotoObject in
            var copy = object
            copy.material = nil
            return copy
        }
        let flat = try RGBAImage(projectPhotoObjects(materialless, camera: camera, intrinsics: nil,
                                                      width: size.x, height: size.y).color.cgImage())
        var changed = 0
        var colors = Set<UInt32>()
        for index in 0..<(size.x * size.y) where textured[index] != flat[index] {
            changed += 1
            let pixel = textured[index]
            colors.insert(UInt32(pixel.x) << 16 | UInt32(pixel.y) << 8 | UInt32(pixel.z))
        }
        return (changed, colors.count)
    }

    private static func renderPixels(_ photography: PhotoBackground, objects: [SceneObject], subject: VRMPhotoSubject? = nil,
                                     camera: WorkspaceCamera, mode: PhotoBackground.RenderMode) async throws
        -> (image: CGImage, pixels: RGBAImage) {
        let frame = try await photography.render(objects: objects, mode: mode, vrm: subject,
                                                 workspaceCamera: camera)
        return (frame.image, try RGBAImage(frame.image))
    }

    private static func visibleCounts(studio: RGBAImage, balloon: RGBAImage, avatar: RGBAImage,
                                      combined: RGBAImage) -> (balloon: Int, avatar: Int) {
        var balloonVisible = 0
        var avatarVisible = 0
        for index in 0..<(studio.width * studio.height) {
            if balloon[index] != studio[index] && combined[index] != studio[index] { balloonVisible += 1 }
            if avatar[index] != studio[index] && combined[index] != studio[index] { avatarVisible += 1 }
        }
        return (balloonVisible, avatarVisible)
    }

    private static func near(_ a: SIMD4<UInt8>, _ b: SIMD4<UInt8>, tolerance: UInt8) -> Bool {
        (0..<4).allSatisfy { abs(Int(a[$0]) - Int(b[$0])) <= Int(tolerance) }
    }

    private static func rgbVector(_ color: SIMD4<UInt8>) -> SIMD3<Double> {
        SIMD3(Double(color.x), Double(color.y), Double(color.z))
    }

    private static func linear(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(PhotoLighting.linear(rgb.x / 255), PhotoLighting.linear(rgb.y / 255), PhotoLighting.linear(rgb.z / 255))
    }

    private static func actualLinear(_ color: SIMD4<UInt8>) -> SIMD3<Double> {
        SIMD3(PhotoLighting.linear(Double(color.x) / 255), PhotoLighting.linear(Double(color.y) / 255),
              PhotoLighting.linear(Double(color.z) / 255))
    }

    private static func rgb(_ color: SIMD4<UInt8>) -> [UInt8] { [color.x, color.y, color.z] }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private static func write(_ image: CGImage, to url: URL) throws {
        let destination = try OffscreenCheck.value(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil),
                                                   "create VRM material output image")
        CGImageDestinationAddImage(destination, image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write VRM material output image")
    }
}
