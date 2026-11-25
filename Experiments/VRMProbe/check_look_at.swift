import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@main
enum CheckLookAt {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    static func main() async throws {
        guard CommandLine.arguments.count == 3 else {
            throw Failure(message: "Usage: check_look_at <fixture-directory> <output-directory>")
        }
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for version in [1, 0] {
            for mode in ["bone", "expression"] {
                try await check(fixtures: fixtures, output: output, version: version, bone: mode == "bone")
            }
        }
        let nonlinear = VRMLookAt.Range(input: 100, output: 20, curve: [0, 0, 0, 0, 1, 1, 0, 0])
        try require(abs(nonlinear.map(25) - 3.125) < 0.0001, "legacy cubic keyframe interpolation")
        let zero = VRMLookAt.Range(input: 0, output: 12)
        try require(zero.map(0) == 0 && zero.map(15) == 12, "VRM 1.0 zero input range")
        try checkHeadFrame()
    }

    @MainActor
    private static func check(fixtures: URL, output: URL, version: Int, bone: Bool) async throws {
        let name = "look-\(bone ? "bone" : "expression")-\(version)"
        let stage = VRMPhotoStage()
        try await stage.load(from: fixtures.appendingPathComponent("\(name).vrm"), rightEdge: 0)
        stage.setPosition(0, axis: 0)
        stage.setPosition(0, axis: 1)
        stage.setPosition(0, axis: 2)
        guard let subject = stage.subject else { throw Failure(message: "\(name): import failed") }
        try require(subject.avatar.supportsLookAt && subject.lookTarget == nil, "\(name): starts with the source pose")
        let neutral = try subject.photoObjects()
        try require(neutral.count == 6, "\(name): expected pupil meshes")

        let fixtureHead: SIMD3<Float> = [0, 1.20, 0]
        let modernOrigin: SIMD3<Float> = [1.245, 2.35, 0]
        let center: SIMD3<Float> = [1.25, 1.70, 0.10]
        let origin = (version == 1 ? modernOrigin : fixtureHead) - center
        try near(neutral[4].mesh.positions[0], [0.18, 0.65, 0.10], "\(name): neutral left pupil")
        try near(neutral[5].mesh.positions[0], [-0.19, 0.65, 0.10], "\(name): neutral right pupil")

        let previousRevision = stage.revision
        stage.setLookTarget(origin + [1, 0, 1])
        try require(stage.revision != previousRevision, "\(name): changes request a new preview")
        let left = try geometry(stage)
        try unchangedBody(neutral, left, name)
        try near(shift(left, from: neutral, pupil: 4), bone ? yaw(30) : [0.064, 0, 0], "\(name): left gaze left pupil")
        try near(shift(left, from: neutral, pupil: 5), bone ? yaw(10) : [0.064, 0, 0], "\(name): left gaze right pupil")
        stage.setLookTarget(origin + [-1, 0, 1])
        let right = try geometry(stage)
        try near(shift(right, from: neutral, pupil: 4), bone ? yaw(-10) : [-0.048, 0, 0], "\(name): right gaze left pupil")
        try near(shift(right, from: neutral, pupil: 5), bone ? yaw(-30) : [-0.048, 0, 0], "\(name): right gaze right pupil")
        stage.setLookTarget(origin + [0, 1, 1])
        let up = try geometry(stage)
        try near(shift(up, from: neutral, pupil: 4), bone ? pitch(-20) : [0, 0.06, 0], "\(name): up gaze")
        stage.setLookTarget(origin + [0, -1, 1])
        let down = try geometry(stage)
        try near(shift(down, from: neutral, pupil: 5), bone ? pitch(8) : [0, -0.016, 0], "\(name): down gaze")

        if version == 1 && !bone {
            stage.setExpression("happy", weight: 0.5)
            stage.setLookTarget(origin + [1, 0, 1])
            let blended = try geometry(stage)
            try near(shift(blended, from: neutral, pupil: 4), [0.032, 0, 0], "VRM 1.0 happy attenuates procedural gaze")
            stage.setExpression("happy", weight: 0)
        }

        let position: SIMD3<Float> = [0.5, 0.8, -0.25]
        let heading: Float = 24
        let orientation = simd_quatf(angle: heading * (.pi / 180), axis: [0, 1, 0])
        stage.setHeading(heading)
        for axis in 0..<3 { stage.setPosition(position[axis], axis: axis) }
        stage.setLookTarget(position + orientation.act(origin + [1, 0, 1]))
        let moved = try geometry(stage)
        try near(moved[4].mesh.positions[0], left[4].mesh.positions[0], "\(name): world target follows placement and heading")
        stage.setAngle(25, axis: 2, bone: "leftUpperArm")
        let posed = try geometry(stage)
        stage.setLookTarget(nil)
        let restored = try geometry(stage)
        try require(posed[0].mesh.positions == restored[0].mesh.positions && restored[0].mesh.positions != neutral[0].mesh.positions,
                    "\(name): clearing gaze preserves the manual pose")
        try near(restored[4].mesh.positions[0], neutral[4].mesh.positions[0], "\(name): clearing gaze restores the pupil")

        let camera = WorkspaceCamera(focus: [0, 0.25, 0], yaw: 0, tilt: 0, distance: 4.25)
        let neutralPixels = try projectPhotoObjects(neutral, camera: camera, intrinsics: nil, width: 640, height: 480).color
        let leftPixels = try projectPhotoObjects(left, camera: camera, intrinsics: nil, width: 640, height: 480).color
        let changed = (0..<(neutralPixels.width * neutralPixels.height)).count { neutralPixels[$0] != leftPixels[$0] }
        try require(changed > 0, "\(name): steering gaze changes projected pixels")
        try write(neutralPixels, to: output.appendingPathComponent("\(name)-neutral.png"))
        try write(leftPixels, to: output.appendingPathComponent("\(name)-left.png"))
        print("\(name): four directions, default pose, world target and \(changed) changed pixels")
    }

    private static func checkHeadFrame() throws {
        let range = VRMLookAt.Range(input: 45, output: 20)
        let look = VRMLookAt(kind: .bone, offset: [0, 0.06, 0.1], inner: range, outer: range, up: range, down: range)
        let rest = simd_float4x4(simd_quatf(angle: .pi / 6, axis: [0, 1, 0]))
        let current = simd_float4x4(simd_quatf(angle: .pi / 9, axis: [0, 1, 0])) * rest
        let origin = current * SIMD4(0, 0.06, 0.1, 1)
        let target = SIMD3(origin.x + 1, origin.y, origin.z + 1)
        guard let result = look.angles(to: target, head: current, restHead: rest, version: .modern) else {
            throw Failure(message: "expected the configured head frame")
        }
        try require(simd_distance(result, [25, 0]) < 0.0001, "head tracks its edited orientation without rest rotation bias")
    }

    @MainActor
    private static func geometry(_ stage: VRMPhotoStage) throws -> [PhotoObject] {
        guard let subject = stage.subject else { throw Failure(message: "missing live VRM subject") }
        return try subject.photoObjects()
    }

    private static func unchangedBody(_ original: [PhotoObject], _ edited: [PhotoObject], _ name: String) throws {
        try require(zip(original.prefix(4), edited.prefix(4)).allSatisfy { before, after in before.mesh.positions == after.mesh.positions },
                    "\(name): only pupils changed")
    }

    private static func shift(_ items: [PhotoObject], from baseline: [PhotoObject], pupil: Int) -> SIMD3<Float> {
        items[pupil].mesh.positions[0] - baseline[pupil].mesh.positions[0]
    }

    private static func yaw(_ angle: Float) -> SIMD3<Float> {
        let value = angle * (.pi / 180)
        return 0.12 * [sin(value), 0, cos(value) - 1]
    }

    private static func pitch(_ angle: Float) -> SIMD3<Float> {
        let value = angle * (.pi / 180)
        return 0.12 * [0, -sin(value), cos(value) - 1]
    }

    private static func near(_ actual: SIMD3<Float>, _ expected: SIMD3<Float>, _ message: String) throws {
        try require(simd_distance(actual, expected) < 0.0001, "\(message), got \(actual), expected \(expected)")
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message: message) }
    }

    private static func write(_ pixels: RGBAImage, to url: URL) throws {
        guard let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure(message: "could not create the LookAt image output")
        }
        CGImageDestinationAddImage(target, try pixels.cgImage(), nil)
        try require(CGImageDestinationFinalize(target), "could not write LookAt image")
    }
}
