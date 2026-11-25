import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@main
enum CheckSpringBone {
    typealias Matrices = [simd_float4x4?]
    typealias Simulation = VRMSpringBone.Simulation

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            throw Failure(message: "Usage: check_spring_bone <fixture-directory> <output-directory>")
        }
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for name in ["spring-world", "spring-centered"] {
            try check(name: name, fixtures: fixtures, output: output)
        }
    }

    @MainActor
    private static func check(name: String, fixtures: URL, output: URL) throws {
        let file = try Data(contentsOf: fixtures.appendingPathComponent("\(name).vrm"))
        let document = try VRMDocument(data: file)
        let rig = try VRMSpringBone.Rig(file: file, document: document)
        try require(rig.segmentCount == 2 && !rig.hasColliderReferences, "\(name) has two collider-free segments")
        guard let head = document.humanoid["head"] else { throw Failure(message: "missing fixture head") }
        let authored = rig.authoredPose()
        let scene = SceneState()
        var simulation = Simulation(rig: rig)
        let neutral = try simulation.update(pose: authored, elapsed: 0, isPaused: scene.isPaused)
        let neutralHair = try mesh(document, neutral, primitive: 4)
        try near(neutralHair.mesh.positions[4], [1.5, 2.5, 0.13], "fixture skinned neutral tip")

        var before = neutral
        for _ in 0..<14 {
            before = try simulation.update(pose: authored, elapsed: Simulation.step, isPaused: scene.isPaused)
        }
        let fallingHair = try mesh(document, before, primitive: 4)
        let fall = neutralHair.mesh.positions[4].y - fallingHair.mesh.positions[4].y
        try require(fall > 0.04, "gravity moves the hair surface down by more than 4 cm in the fixture")
        try lengths(before)
        try require(try mesh(document, before, primitive: 0).mesh.positions == mesh(document, neutral, primitive: 0).mesh.positions,
                    "spring leaves vertices outside the chain unchanged")

        _ = try simulation.update(pose: authored, elapsed: Simulation.step / 4, isPaused: scene.isPaused)
        var noWait = simulation
        scene.isPaused = true
        let frozen = try simulation.update(pose: authored, elapsed: 20, isPaused: scene.isPaused)
        let frozenHair = try mesh(document, frozen, primitive: 4)
        try require(frozenHair.mesh.positions == fallingHair.mesh.positions && simulation.stepCount == 14,
                    "no integration or geometry drift after paused time with a fixed head")

        var editedHead = document.nodes[head].local
        editedHead.columns.3 += [0.22, 0.19, 0, 0]
        editedHead *= simd_float4x4(simd_quatf(angle: .pi / 11, axis: [0, 0, 1]))
        let edited = rig.authoredPose(localEdits: [head: editedHead])
        let delta = try value(edited[head]) * value(authored[head]).inverse
        let moved = try simulation.update(pose: edited, elapsed: 20, isPaused: scene.isPaused)
        let movedHair = try mesh(document, moved, primitive: 4)
        for (vertex, current) in zip(frozenHair.mesh.positions, movedHair.mesh.positions) {
            try near(current, point(delta, vertex), "paused head transports dynamically deflected hair")
        }
        let frozenFace = try mesh(document, frozen, primitive: 2).mesh.positions
        let movedFace = try mesh(document, moved, primitive: 2).mesh.positions
        for (vertex, current) in zip(frozenFace, movedFace) {
            try near(current, point(delta, vertex), "paused head edit moves the skinned face with the hair")
        }
        try require(simd_distance(frozenHair.mesh.positions[4], movedHair.mesh.positions[4]) > 0.12 && simulation.stepCount == 14,
                    "paused editor movement changes visible geometry while stopping the simulation clock")
        _ = try noWait.update(pose: edited, elapsed: 0, isPaused: scene.isPaused)

        scene.isPaused = false
        let preview = try simulation.update(pose: edited, elapsed: 0, isPaused: scene.isPaused)
        try require(try mesh(document, preview, primitive: 4).mesh.positions == movedHair.mesh.positions && simulation.stepCount == 14,
                    "resuming with zero active time shows the last paused pose")
        let resumed = try simulation.update(pose: edited, elapsed: Simulation.step * 3 / 4, isPaused: scene.isPaused)
        let noWaitResumed = try noWait.update(pose: edited, elapsed: Simulation.step * 3 / 4, isPaused: scene.isPaused)
        let resumedHair = try mesh(document, resumed, primitive: 4)
        try require(try resumedHair.mesh.positions == mesh(document, noWaitResumed, primitive: 4).mesh.positions && simulation.stepCount == 15,
                    "resume uses saved fractional time, integrates once, and never catches up 40 paused seconds")
        var reset = Simulation(rig: rig)
        let resetHair = try mesh(document, reset.update(pose: edited, elapsed: Simulation.step, isPaused: false), primitive: 4)
        try require(simd_distance(resumedHair.mesh.positions[4], resetHair.mesh.positions[4]) > 0.05,
                    "one resumed step keeps the pre-pause tail history")
        try lengths(resumed)

        let rebound = try checkGravityAndReturn(rig: rig, authored: authored, centered: name == "spring-centered")
        let camera = WorkspaceCamera(focus: [0.98, 2.50, 0.13], yaw: 0, tilt: 0, distance: 3.00)
        for (state, pose, hair) in [("neutral", neutral, neutralHair), ("gravity", before, fallingHair),
                                    ("paused-edit", moved, movedHair), ("resumed", resumed, resumedHair)] {
            let face = try [mesh(document, pose, primitive: 2), mesh(document, pose, primitive: 3)]
            let image = try projectPhotoObjects(face + [hair], camera: camera, intrinsics: nil, width: 512, height: 384).color
            try require((0..<(image.width * image.height)).contains { image[$0].w != 0 }, "\(name) \(state) hair appears in projection")
            let path = output.appendingPathComponent("\(name)-\(state).png")
            try write(image, to: path)
        }
        print("\(name): skinned tip fell \(fall) m, head edit during 40 s pause, resumed one step, recovery \(rebound) m")
    }

    private static func checkGravityAndReturn(rig: VRMSpringBone.Rig, authored: Matrices, centered: Bool) throws -> Float {
        var spring = Simulation(rig: rig)
        var settled = authored
        for _ in 0..<320 { settled = try spring.update(pose: authored, elapsed: Simulation.step, isPaused: false) }
        let settledTip = try position(settled[23])
        let movedBy: SIMD3<Float> = [0, 0.32, 0.30]
        var offset = matrix_identity_float4x4
        offset.columns.3 += SIMD4(movedBy.x, movedBy.y, movedBy.z, 0)
        let moved = rig.authoredPose(worldFromModel: offset)
        let first = try spring.update(pose: moved, elapsed: Simulation.step, isPaused: false)
        let expected = settledTip + movedBy
        let initialError = try simd_distance(position(first[23]), expected)
        var final = first
        for _ in 0..<240 { final = try spring.update(pose: moved, elapsed: Simulation.step, isPaused: false) }
        let finalError = try simd_distance(position(final[23]), expected)
        try lengths(final)
        if centered {
            try require(initialError < 0.0001 && finalError < 0.0001, "center-space history follows an active root translation")
        } else {
            try require(initialError > 0.12 && finalError < 0.002, "world-space hair lags an active edit, then springs back to equilibrium")
        }
        return initialError - finalError
    }

    private static func mesh(_ document: VRMDocument, _ pose: Matrices, primitive: Int) throws -> PhotoObject {
        // Use the actual fixture mesh, inverse-bind matrices and weights with the solver output.
        let meshNode = document.nodes[10]
        guard let meshIndex = meshNode.mesh, let skinIndex = meshNode.skin else { throw Failure(message: "missing fixture mesh") }
        let source = document.meshes[meshIndex][primitive]
        let skin = document.skins[skinIndex]
        let positions = try source.positions.enumerated().map { i, vertex in
            var skinned = SIMD3<Float>.zero
            var total: Float = 0
            for set in source.jointSets {
                for lane in 0..<4 where set.weights[i][lane] > 0 {
                    let joint = set.joints[i][lane]
                    let transform = try value(pose[skin.joints[joint]]) * skin.inverseBind[joint]
                    let weight = set.weights[i][lane]
                    skinned += point(transform, vertex) * weight
                    total += weight
                }
            }
            return skinned / total
        }
        return PhotoObject(mesh: PhotoMesh(positions: positions, indices: source.indices), position: .zero,
                           size: [1, 1, 1], orientation: simd_quatf(angle: 0, axis: [0, 1, 0]), color: source.color)
    }

    private static func lengths(_ pose: Matrices) throws {
        let a = try position(pose[21])
        let b = try position(pose[22])
        let c = try position(pose[23])
        try require(abs(simd_distance(a, b) - 0.30) < 0.0001 && abs(simd_distance(b, c) - 0.28) < 0.0001,
                    "dynamic and posed segments retain their authored lengths")
    }

    private static func value(_ matrix: simd_float4x4?) throws -> simd_float4x4 {
        guard let matrix else { throw Failure(message: "missing fixture node transform") }
        return matrix
    }

    private static func position(_ matrix: simd_float4x4?) throws -> SIMD3<Float> {
        try point(value(matrix), .zero)
    }

    private static func point(_ matrix: simd_float4x4, _ p: SIMD3<Float>) -> SIMD3<Float> {
        let v = matrix * SIMD4(p.x, p.y, p.z, 1)
        return [v.x, v.y, v.z]
    }

    private static func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ message: String) throws {
        try require(simd_distance(a, b) < 0.0001, "\(message): \(a), expected \(b)")
    }

    private static func require(_ valid: Bool, _ message: String) throws {
        guard valid else { throw Failure(message: message) }
    }

    private static func write(_ pixels: RGBAImage, to path: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(path as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure(message: "Could not write SpringBone PNG")
        }
        CGImageDestinationAddImage(destination, try pixels.cgImage(), nil)
        try require(CGImageDestinationFinalize(destination), "finalize SpringBone PNG")
    }
}
