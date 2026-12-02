#if BALLOONBOX_OFFSCREEN
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import simd

@MainActor
enum NotchedRampCheck {
    private static let step: Float = 1 / 120
    private static let fixedY: Float = 1.44
    private static let laneZ: Float = -0.975
    private static let rampAtRest: SIMD3<Float> = [0, 1.10, 0]
    private static let rampPressed: SIMD3<Float> = [0, 1.23, 0]
    private static let rampForDrop: SIMD3<Float> = [0, 0.8, 0]
    private static let dropStart: SIMD3<Float> = [0, 2.0, 0]

    private struct Workspace {
        let scene: SceneState
        let balloon: UUID
        let ramp: UUID
        let model: ImportedModel
    }

    private struct ImportEvidence: Encodable {
        let meshParts: Int
        let triangleCount: Int
        let boxProxyCount: Int
        let gapWidthMetres: Float
        let slopeNormal: [Float]
        let aggregateHullSupportPointMetres: [Float]
        let aggregateHullContactCenterYMetres: Float
    }

    private struct DragEvidence: Encodable {
        let centerMetres: [Float]
        let cageRMSMetres: Double
        let slopeNormalDisplacementMetres: Float
        let movedDisplayVertices: Int
        let stepCount: Int
    }

    private struct DropEvidence: Encodable {
        let releaseCenterMetres: [Float]
        let firstFreeStepYMetres: Float
        let finalCenterMetres: [Float]
        let firstBelowHullStep: Int?
        let firstLateralResponseCenterMetres: [Float]?
        let cageRMSMetres: Double?
    }

    private struct Report: Encodable {
        let asset: String
        let sha256: String
        let imported: ImportEvidence
        let rampPivotStartMetres: [Float]
        let rampPivotPressedMetres: [Float]
        let slopingLane: DragEvidence
        let gapLane: DragEvidence
        let pausedStep: Int
        let resumedStep: Int
        let reboundCageRMSMetres: Double
        let membraneGapDrop: DropEvidence
        let defaultGapDrop: DropEvidence
        let membraneSlopeDrop: DropEvidence
        let defaultSlopeDrop: DropEvidence
        let photoDifferentPixelsAtSameRampPose: Int
        let photoDimensions: [Int]
    }

    static func run(modelURL: URL, outputDirectory: URL) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let slope = try await load(modelURL)
        let initial = try object(slope, slope.balloon)
        let imported = try inspect(slope.model, radius: initial.collisionRadius)
        let (rest, pressed) = try drag(slope, z: laneZ)
        let slopeResult = try dragEvidence(slope, rest: rest, pressed: pressed, normal: SIMD3<Float>(imported.slopeNormal))
        try OffscreenCheck.require(slopeResult.cageRMSMetres > 0.002 && slopeResult.slopeNormalDisplacementMetres > 0.02 &&
                                   slopeResult.movedDisplayVertices > 0 && pressed.usesHeartDisplay &&
                                   pressed.displayMesh.indices == rest.displayMesh.indices,
                                   "moving the imported incline deforms the cage toward its slope normal and the shared Heart surface")

        let gap = try await load(modelURL)
        let (gapRest, gapPressed) = try drag(gap, z: 0)
        let gapResult = try dragEvidence(gap, rest: gapRest, pressed: gapPressed, normal: SIMD3<Float>(imported.slopeNormal))
        try OffscreenCheck.require(gapResult.cageRMSMetres < 0.000001 && gapResult.movedDisplayVertices == 0 &&
                                   gapResult.stepCount == slopeResult.stepCount,
                                   "the identical drag across the gap leaves the vertices at rest")

        let photo = try await photograph(slope, rest: rest, pressed: pressed, outputDirectory: outputDirectory)
        let (pausedStep, resumedStep, rebound) = try checkPauseAndRebound(slope, pressed: pressed)
        let hullY = imported.aggregateHullContactCenterYMetres
        let membraneGapDrop = try drop(await load(modelURL), membrane: true, z: 0, hullY: hullY)
        let defaultGapDrop = try drop(await load(modelURL), membrane: false, z: 0, hullY: hullY)
        let membraneSlopeDrop = try drop(await load(modelURL), membrane: true, z: laneZ, hullY: hullY)
        let defaultSlopeDrop = try drop(await load(modelURL), membrane: false, z: laneZ, hullY: hullY)
        let gapDrops = [membraneGapDrop, defaultGapDrop]
        try OffscreenCheck.require(gapDrops.allSatisfy {
            abs($0.finalCenterMetres[1] - initial.collisionRadius) < 0.005 &&
                $0.firstBelowHullStep != nil && $0.firstLateralResponseCenterMetres == nil
        } && membraneGapDrop.cageRMSMetres.map { $0 < 0.000001 } == true && defaultGapDrop.cageRMSMetres == nil,
                                   "both released balloons pass through the native gap and settle on the floor")
        let slopeNormal = SIMD3<Float>(imported.slopeNormal)
        for slopeDrop in [membraneSlopeDrop, defaultSlopeDrop] {
            let response = try OffscreenCheck.value(slopeDrop.firstLateralResponseCenterMetres, "the free center responding to the finite slope")
            let distance = simd_dot(slopeNormal, SIMD3<Float>(response) - rampForDrop)
            try OffscreenCheck.require(response[0] < 0 && abs(distance - initial.collisionRadius) < 0.001,
                                       "the released sphere contacts and moves down the native slope")
        }

        let report = Report(asset: modelURL.lastPathComponent, sha256: try sha256(modelURL), imported: imported,
                            rampPivotStartMetres: xyz(rampAtRest), rampPivotPressedMetres: xyz(rampPressed),
                            slopingLane: slopeResult, gapLane: gapResult, pausedStep: pausedStep, resumedStep: resumedStep,
                            reboundCageRMSMetres: rebound, membraneGapDrop: membraneGapDrop, defaultGapDrop: defaultGapDrop,
                            membraneSlopeDrop: membraneSlopeDrop, defaultSlopeDrop: defaultSlopeDrop,
                            photoDifferentPixelsAtSameRampPose: photo.changed, photoDimensions: photo.dimensions)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: outputDirectory.appendingPathComponent("notched-ramp.json"), options: .atomic)
        print("Notched ramp: default and membrane balloons reached the floor through the gap at \(defaultGapDrop.finalCenterMetres[1]) / \(membraneGapDrop.finalCenterMetres[1]) m; both responded to the native slope")
    }

    private static func load(_ url: URL) async throws -> Workspace {
        let scene = SceneState()
        scene.isPaused = true
        let balloon = try OffscreenCheck.value(scene.selectedObject?.id, "default balloon")
        let ramp = try await scene.importModel(from: url)
        let object = try OffscreenCheck.value(scene.selectedObject, "selected USDZ")
        guard object.id == ramp, case .imported(let model) = object.kind else {
            throw OffscreenCheck(step: "import the notched ramp into the product scene")
        }
        return Workspace(scene: scene, balloon: balloon, ramp: ramp, model: model)
    }

    private static func inspect(_ model: ImportedModel, radius: Float) throws -> ImportEvidence {
        let geometry = model.photoParts()
        try OffscreenCheck.require(!geometry.isIncomplete && geometry.parts.count == 1 && model.proxies.count == 1,
                                   "both wedges are imported as one USDZ mesh and one aggregate box")
        let mesh = geometry.parts[0].mesh
        let points = Set(mesh.positions)
        try OffscreenCheck.require(points.count == 12 && mesh.indices.count == 48, "read back twelve vertices and sixteen triangles")
        let innerZ = try OffscreenCheck.value(points.map { abs($0.z) }.min(), "inner cap Z")
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let triangle = mesh.indices[i..<(i + 3)].map { mesh.positions[Int($0)] }
            try OffscreenCheck.require(triangle.allSatisfy { $0.z >= innerZ } || triangle.allSatisfy { $0.z <= -innerZ },
                                       "each imported triangle belongs to one side of the gap")
        }
        try OffscreenCheck.require(innerZ > radius, "the native gap clears the preview center sphere")
        let negativeCap = points.filter { $0.z == -innerZ }
        let low = try OffscreenCheck.value(negativeCap.min { $0.x < $1.x }, "low endpoint of imported slope")
        let high = try OffscreenCheck.value(negativeCap.max { $0.y < $1.y }, "high endpoint of imported slope")
        let tangent = high - low
        let normal = simd_normalize(SIMD3<Float>(-tangent.y, tangent.x, 0))
        try OffscreenCheck.require(simd_distance(normal, simd_normalize([-0.5, 1, 0])) < 0.000001,
                                   "the native incline agrees with the fixture")
        try OffscreenCheck.require(points.allSatisfy { simd_dot(normal, $0 - low) <= 0.000001 },
                                   "the plane supports every native vertex and therefore their aggregate convex hull")

        // The projection of the center sphere onto the extended slope falls between two real slopes.
        // Its midpoint is in the aggregate convex hull, even though it is in the native gap.
        let supportX = -radius * normal.x
        let along = (supportX - low.x) / tangent.x
        let near = low + along * tangent
        let far = SIMD3(near.x, near.y, -near.z)
        let support = (near + far) * 0.5
        try OffscreenCheck.require((0...1).contains(along) && points.contains([low.x, low.y, innerZ]) &&
                                   points.contains([high.x, high.y, innerZ]), "the hull support comes from two physical slope segments")
        let hullCenter = support + radius * normal + rampForDrop
        return ImportEvidence(meshParts: geometry.parts.count, triangleCount: mesh.indices.count / 3,
                              boxProxyCount: model.proxies.count, gapWidthMetres: 2 * innerZ, slopeNormal: xyz(normal),
                              aggregateHullSupportPointMetres: xyz(support + rampForDrop),
                              aggregateHullContactCenterYMetres: hullCenter.y)
    }

    private static func drag(_ workspace: Workspace, z: Float) throws -> (MembraneSnapshot, MembraneSnapshot) {
        let scene = workspace.scene
        let center = SIMD3<Float>(0, fixedY, z)
        scene.setPosition(center, for: workspace.balloon)
        scene.setPosition(rampAtRest, for: workspace.ramp)
        scene.setExperimentalMembrane(true, for: workspace.balloon)
        let rest = try snapshot(workspace)
        scene.isPaused = false
        scene.beginManipulation(for: workspace.ramp)
        for tick in 1...18 {
            let position = rampAtRest + (Float(tick) / 18) * (rampPressed - rampAtRest)
            scene.setPosition(position, for: workspace.ramp)
            scene.advance(by: step)
        }
        scene.endManipulation(for: workspace.ramp)
        for _ in 0..<6 { scene.advance(by: step) }
        let balloon = try object(workspace, workspace.balloon)
        let ramp = try object(workspace, workspace.ramp)
        let pressed = try snapshot(workspace)
        try OffscreenCheck.require(balloon.fixed && balloon.position == center && ramp.position == rampPressed && pressed.stepCount == 24,
                                   "the drag releases the prop at the final pose while the balloon center stays fixed")
        return (rest, pressed)
    }

    private static func dragEvidence(_ workspace: Workspace, rest: MembraneSnapshot, pressed: MembraneSnapshot,
                                     normal: SIMD3<Float>) throws -> DragEvidence {
        let normalDisplacement = zip(pressed.positions, rest.positions).map { simd_dot($0 - $1, normal) }.max() ?? 0
        let movingDisplayVertices = zip(pressed.displayMesh.positions, rest.displayMesh.positions).count { $0 != $1 }
        return DragEvidence(centerMetres: xyz(try object(workspace, workspace.balloon).position),
                            cageRMSMetres: pressed.rmsDisplacement, slopeNormalDisplacementMetres: normalDisplacement,
                            movedDisplayVertices: movingDisplayVertices, stepCount: pressed.stepCount)
    }

    private static func checkPauseAndRebound(_ workspace: Workspace, pressed: MembraneSnapshot) throws -> (Int, Int, Double) {
        let scene = workspace.scene
        let center = try object(workspace, workspace.balloon).position
        scene.isPaused = true
        scene.setFixed(false, for: workspace.balloon)
        let free = try object(workspace, workspace.balloon)
        scene.beginManipulation(for: workspace.ramp)
        scene.setPosition(rampAtRest, for: workspace.ramp)
        scene.endManipulation(for: workspace.ramp)
        scene.advance(by: 0.1)
        let stillFree = try object(workspace, workspace.balloon)
        let ramp = try object(workspace, workspace.ramp)
        let frozen = try snapshot(workspace)
        try OffscreenCheck.require(!free.fixed && !stillFree.fixed && stillFree.position == center &&
                                   ramp.position == rampAtRest && frozen.stepCount == pressed.stepCount &&
                                   frozen.positions == pressed.positions && frozen.displayMesh.positions == pressed.displayMesh.positions,
                                   "pause freezes the released center and membrane while allowing prop movement and fixed changes")
        scene.setFixed(true, for: workspace.balloon)
        scene.isPaused = false
        scene.advance(by: step)
        let resumed = try snapshot(workspace)
        try OffscreenCheck.require(resumed.stepCount == frozen.stepCount + 1, "resume advances exactly one effective step")
        for _ in 0..<240 { scene.advance(by: step) }
        let rebound = try snapshot(workspace)
        let fixed = try object(workspace, workspace.balloon)
        try OffscreenCheck.require(fixed.fixed && fixed.position == center && rebound.rmsDisplacement < pressed.rmsDisplacement,
                                   "the released slope lets the membrane rebound with the center still fixed")
        return (frozen.stepCount, resumed.stepCount, rebound.rmsDisplacement)
    }

    private static func drop(_ workspace: Workspace, membrane: Bool, z: Float, hullY: Float) throws -> DropEvidence {
        let scene = workspace.scene
        let start = SIMD3<Float>(dropStart.x, dropStart.y, z)
        scene.setPosition(rampForDrop, for: workspace.ramp)
        scene.setExperimentalMembrane(membrane, for: workspace.balloon)
        scene.setFixed(false, for: workspace.balloon)
        scene.isPaused = false
        scene.beginManipulation(for: workspace.balloon)
        scene.setPosition(start, for: workspace.balloon)
        scene.advance(by: step)
        let held = try object(workspace, workspace.balloon)
        try OffscreenCheck.require(!held.fixed && held.position == start, "an unpinned ball stays in hand until drag release")
        scene.endManipulation(for: workspace.balloon)
        scene.advance(by: step)
        let first = try object(workspace, workspace.balloon)
        try OffscreenCheck.require(first.position.y < held.position.y, "gravity advances the released center")
        var belowHull: Int?
        var lateralResponse: [Float]?
        for tick in 2...300 {
            scene.advance(by: step)
            let center = try object(workspace, workspace.balloon).position
            if belowHull == nil, center.y < hullY - 0.001 { belowHull = tick }
            if lateralResponse == nil, abs(center.x - start.x) > 0.00001 { lateralResponse = xyz(center) }
        }
        let final = try object(workspace, workspace.balloon)
        return DropEvidence(releaseCenterMetres: xyz(held.position), firstFreeStepYMetres: first.position.y,
                            finalCenterMetres: xyz(final.position), firstBelowHullStep: belowHull,
                            firstLateralResponseCenterMetres: lateralResponse,
                            cageRMSMetres: scene.membrane(for: workspace.balloon)?.rmsDisplacement)
    }

    private static func photograph(_ workspace: Workspace, rest: MembraneSnapshot, pressed: MembraneSnapshot,
                                   outputDirectory: URL) async throws -> (changed: Int, dimensions: [Int]) {
        let camera = WorkspaceCamera(focus: [0, 1.1, -0.25], yaw: -2.7, tilt: 0.23, distance: 3.8)
        let photo = PhotoBackground()
        photo.presentScene(camera: camera)
        photo.setPhotorealistic(true)
        let control = try await photo.render(objects: workspace.scene.objects, longestEdge: 481, mode: photo.renderMode,
                                             membraneSurfaces: [workspace.balloon: rest])
        let live = try await photo.render(objects: workspace.scene.objects, longestEdge: 481, mode: photo.renderMode,
                                          membraneSurfaces: [workspace.balloon: pressed])
        let before = try RGBAImage(control.image)
        let after = try RGBAImage(live.image)
        try OffscreenCheck.require(control.incompleteModels.isEmpty && live.incompleteModels.isEmpty &&
                                   before.width == after.width && before.height == after.height, "both fixed-camera props loaded and matched")
        let changed = (0..<(after.width * after.height)).count { before[$0] != after[$0] }
        try OffscreenCheck.require(changed > 20, "the shared deformation changes visible pixels with identical prop and camera poses")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try writePNG(control.image, to: outputDirectory.appendingPathComponent("slope-rest-surface-control.png"))
        try writePNG(live.image, to: outputDirectory.appendingPathComponent("slope-pressed.png"))
        return (changed, [after.width, after.height])
    }

    private static func object(_ workspace: Workspace, _ id: UUID) throws -> SceneObject {
        try OffscreenCheck.value(workspace.scene.objects.first { $0.id == id }, "workspace object \(id)")
    }

    private static func snapshot(_ workspace: Workspace) throws -> MembraneSnapshot {
        try OffscreenCheck.value(workspace.scene.membrane(for: workspace.balloon), "current test membrane")
    }

    private static func xyz(_ value: SIMD3<Float>) -> [Float] { [value.x, value.y, value.z] }

    private static func sha256(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        let destination = try OffscreenCheck.value(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil),
                                                   "open notched ramp PNG")
        CGImageDestinationAddImage(destination, image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write notched ramp PNG")
    }
}
#endif
