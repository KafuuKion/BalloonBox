import Foundation
import simd

@MainActor
enum DonutCombinedMotionCheck {
    private static let axis = SIMD3<Double>(0, 1, 0)
    private static let start = SIMD3<Float>(-4.404081e-10, 0.012002504, -0.018)
    private static let translation = SIMD3<Double>(0, 0, 0.036)

    private struct Pose: Encodable {
        let position: SIMD3<Float>
        let rodAxis: SIMD3<Float>
    }

    private struct Stroke: Encodable {
        let yawDegrees: [Double]
        let acceptedFraction: Double
        let initial: Pose
        let actual: Pose
        let midpointContactMetres: Double?
        let poseJustPastStopContactMetres: Double?
        let seconds: Double
    }

    private struct Report: Encodable {
        let donutSHA256: String
        let rodSHA256: String
        let donutTriangles: Int
        let rodTriangles: Int
        let translationMetres: SIMD3<Double>
        let free: Stroke
        let blocked: Stroke
        let pureRotationFraction: Double
        let pureTranslationFraction: Double
    }

    static func run(donut: URL, rod: URL, output: URL) async throws {
        let scene = SceneState()
        scene.isPaused = true
        let balloonID = try await scene.importModel(from: donut, asBalloon: true)
        let rodID = try await scene.importModel(from: rod)
        let (ring, ringID, ringFaces, ringSHA) = try mesh(in: scene, id: balloonID)
        let (tool, toolID, toolFaces, toolSHA) = try mesh(in: scene, id: rodID)
        try OffscreenCheck.require(ringFaces == 911_240 &&
                                   ringSHA == "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5" &&
                                   toolFaces == 3_072 &&
                                   toolSHA == "0d5c7c641fa91fa55f2597322295ed1089f19ed7a8afd014b8ea58bda6fb3e28",
                                   "load both full original triangle meshes")
        scene.setPosition(.zero, for: ringID)

        func position(_ fraction: Double) -> SIMD3<Float> {
            SIMD3<Float>(SIMD3<Double>(start) + fraction * translation)
        }
        func yaw(_ from: Double, _ to: Double, _ fraction: Double) -> Double { from + (to - from) * fraction }
        func place(_ position: SIMD3<Float>, angle: Double) {
            scene.setPosition(position, for: toolID)
            scene.setRotation([0, Float(angle), 0], for: toolID)
        }
        func object() throws -> SceneObject {
            try OffscreenCheck.value(scene.workspaceObject(toolID), "read the original rod pose")
        }
        func depth(at rod: SceneObject) -> Double? {
            let pose = MembranePose(rod)
            return ring.contact(with: tool, obstacleOrigin: pose.origin, obstacleRotation: pose.rotation)?.depth
        }
        func sample(_ fraction: Double, _ from: Double, _ to: Double) throws -> Double? {
            place(position(fraction), angle: yaw(from, to, fraction))
            return depth(at: try object())
        }
        func pose(_ object: SceneObject) -> Pose {
            Pose(position: object.position, rodAxis: object.orientation.act([0, 0, 1]))
        }

        func replay(from: Double, to: Double, expectContact: Bool) throws -> Stroke {
            let startDepth = try sample(0, from, to)
            let endDepth = try sample(1, from, to)
            let midpoint = try sample(0.5, from, to)
            try OffscreenCheck.require(startDepth == nil && endDepth == nil &&
                                       (midpoint != nil) == expectContact,
                                       "true combined endpoints are clear and the specified midpoint has the expected contact")
            place(start, angle: from)
            let initial = pose(try object())
            let timer = ProcessInfo.processInfo.systemUptime
            let accepted = scene.transformRigidly(translation: translation, axis: axis,
                                                   radians: (to - from) * .pi / 180, for: toolID)
            let elapsed = ProcessInfo.processInfo.systemUptime - timer
            let applied = try object()
            let actual = pose(applied)
            let finalDegrees = yaw(from, to, accepted) * .pi / 180
            let expectedAxis = SIMD3<Float>(Float(sin(finalDegrees)), 0, Float(cos(finalDegrees)))
            try OffscreenCheck.require(actual.position == position(accepted) &&
                                       simd_distance(actual.rodAxis, expectedAxis) < 8 * Float.ulpOfOne &&
                                       applied.fixed && depth(at: applied) == nil,
                                       "the accepted translation and rotation are applied at one clear pose")
            let pastStop: Double?
            if expectContact {
                try OffscreenCheck.require(accepted > 0 && accepted < 0.5,
                                           "the motion stops at an intermediate contact, fraction \(accepted)")
                pastStop = try sample(accepted + 0.0001, from, to)
                try OffscreenCheck.require(pastStop != nil, "the original meshes overlap just beyond the stop")
            } else {
                try OffscreenCheck.require(accepted == 1, "the free stroke passes all the way through the bore")
                pastStop = nil
            }
            return Stroke(yawDegrees: [from, to], acceptedFraction: accepted, initial: initial,
                          actual: actual, midpointContactMetres: midpoint,
                          poseJustPastStopContactMetres: pastStop, seconds: elapsed)
        }

        scene.isPaused = false
        let free = try replay(from: 45, to: -45, expectContact: false)
        let blocked = try replay(from: 135, to: 45, expectContact: true)
        place(start, angle: 135)
        let pureRotation = scene.transformRigidly(translation: .zero, axis: axis, radians: -.pi / 2, for: toolID)
        place(start, angle: 135)
        let pureTranslation = scene.transformRigidly(translation: translation, axis: axis, radians: 0, for: toolID)
        let translated = try object()
        try OffscreenCheck.require(pureRotation == 1 && pureTranslation == 1 && translated.position == position(1),
                                   "both degenerate commands still use the pure edit paths")

        let report = Report(donutSHA256: ringSHA, rodSHA256: toolSHA, donutTriangles: ringFaces,
                            rodTriangles: toolFaces, translationMetres: translation, free: free,
                            blocked: blocked, pureRotationFraction: pureRotation,
                            pureTranslationFraction: pureTranslation)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("donut-combined-motion.json"), options: .atomic)
        print("Donut combined motion: free=\(free.acceptedFraction), blocked=\(blocked.acceptedFraction)")
    }

    private static func mesh(in scene: SceneState, id: UUID) throws -> (ImportedRigidContact, UUID, Int, String) {
        guard case .imported(let model)? = scene.workspaceObject(id)?.kind, let mesh = model.rigidContact,
              let sha = model.sceneResource?.sha256 else {
            throw OffscreenCheck(step: "read original rigid triangle index and asset fingerprint")
        }
        let geo = model.photoParts()
        try OffscreenCheck.require(!geo.isIncomplete, "import all original geometry")
        return (mesh, id, geo.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }, sha)
    }
}
