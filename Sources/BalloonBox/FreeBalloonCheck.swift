#if BALLOONBOX_OFFSCREEN
import AppKit
import Foundation
import Metal
import simd

/// Free imported balloons under their own sustained force and anchors (BX-33, BX-07), on any static
/// USDZ balloon: a push drifts the balloon into a fixed box and deforms its shell; an off-centre push
/// turns it; one anchor holds it against gravity and releasing it lets it fall; two anchors carry it to
/// moved targets, go through undo and redo, save as V22 and reopen to the same state and next steps.
/// Taking the balloon out of physics (BX-38) keeps its sculpt and stops all of it.
@MainActor
enum FreeBalloonCheck {
    private static let step: Float = 1 / 120

    static func run(outputDirectory: URL, balloons: [URL]) async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let application = NSApplication.shared
        try OffscreenCheck.require(application.activationPolicy() == .prohibited ||
                                   application.setActivationPolicy(.prohibited), "activation policy")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        for url in balloons {
            let name = url.deletingPathExtension().lastPathComponent
            try await checkForce(url, name: name)
            try await checkAnchor(url, name: name)
            try await checkTwoAnchors(url, name: name, output: outputDirectory)
        }
        print("BalloonBox free balloon check passed")
    }

    /// A fresh paused scene with the balloon free at 1.6 m and selected; the default Heart moved aside.
    private static func scene(with url: URL, history: Bool = false) async throws -> (SceneState, UUID) {
        let scene = SceneState()
        scene.isPaused = true
        if let heart = scene.selection { scene.setPosition([-8, 1.15, 0], for: heart) }
        if history { scene.installActionHistory(photography: PhotoBackground(), panels: WorkspacePanelActions()) }
        let id = try await scene.importModel(from: url, asBalloon: true)
        scene.setPosition([0, 1.6, 0], for: id)
        scene.selection = id
        scene.setFixed(false, for: id)
        try OffscreenCheck.require(scene.workspaceObject(id)?.fixed == false, "balloon is free")
        return (scene, id)
    }

    private static func object(_ scene: SceneState, _ id: UUID) throws -> SceneObject {
        try OffscreenCheck.value(scene.workspaceObject(id), "balloon object")
    }

    private static func hit(_ scene: SceneState, _ id: UUID, from origin: SIMD3<Float>,
                            along direction: SIMD3<Float>) async throws -> WorkspaceSurfacePicker.Hit {
        let hit = try OffscreenCheck.value(await WorkspaceSurfacePicker.pick(in: scene, origin: origin, direction: direction,
                                                                             visibleIDs: [id]), "surface pick")
        try OffscreenCheck.require(hit.objectID == id, "pick lands on the balloon")
        return hit
    }

    /// Steps the running scene and returns each step's wall time in milliseconds.
    @discardableResult
    private static func run(_ scene: SceneState, steps: Int, each: (() throws -> Void)? = nil) rethrows -> [Double] {
        var times: [Double] = []
        for _ in 0..<steps {
            let started = Date()
            scene.advance(by: step)
            times.append(Date().timeIntervalSince(started) * 1000)
            try each?()
        }
        return times
    }

    private static func timing(_ values: [Double]) -> String {
        let sorted = values.sorted()
        return String(format: "step median %.3f ms, p95 %.3f ms, max %.3f ms", sorted[sorted.count / 2],
                      sorted[sorted.count * 95 / 100], sorted.last ?? 0)
    }

    /// The anchored material point on the rest shell, in the balloon's local metres.
    private static func materialPoint(_ anchor: ImportedSurfaceAnchor.Checkpoint, on object: SceneObject) throws
        -> SIMD3<Double> {
        let mesh = try OffscreenCheck.value(SceneState.balloonShell(for: object), "balloon shell").surface.mesh
        let corners = anchor.source.corners, weights = anchor.source.barycentric
        return (0..<3).reduce(SIMD3<Double>.zero) { $0 + weights[$1] * SIMD3<Double>(mesh.positions[corners[$1]]) }
    }

    private static func anchorErrors(_ scene: SceneState, _ id: UUID) throws -> [Double] {
        let object = try object(scene, id)
        let pose = MembranePose(object)
        return try scene.importedSurfaceAnchors(on: id).map { anchor in
            simd_distance(pose.world(try materialPoint(anchor, on: object)), anchor.worldTargetMetres)
        }
    }

    /// The largest displacement of a displayed vertex within `radius` of a rest point.
    private static func shift(_ scene: SceneState, _ id: UUID, near point: SIMD3<Double>, within radius: Double) throws -> Double {
        let object = try object(scene, id)
        let mesh = try OffscreenCheck.value(SceneState.balloonShell(for: object), "balloon shell").surface.mesh
        var latest: [Int: SIMD3<Float>] = [:]
        for edit in scene.importedMembraneSurfaces[id]?.edits ?? [] { latest[edit.index] = edit.position }
        return latest.reduce(0) { largest, entry in
            let rest = SIMD3<Double>(mesh.positions[entry.key])
            guard simd_distance(rest, point) <= radius else { return largest }
            return max(largest, simd_distance(SIMD3<Double>(entry.value), rest))
        }
    }

    private static func turnedDegrees(from start: SceneObject, to end: SceneObject) -> Double {
        let a = MembranePose(start).rotation, b = MembranePose(end).rotation
        return 2 * acos(min(1, abs(simd_dot(a.vector, b.vector)))) * 180 / .pi
    }

    private static func checkForce(_ url: URL, name: String) async throws {
        let (scene, id) = try await scene(with: url, history: true)
        let start = try object(scene, id)
        let half = start.size / 2
        let body = FreeBalloonDynamics.body(size: start.size)
        let radius = Double(start.collisionRadius)
        let scale = try OffscreenCheck.value(scene.surfaceAuthoringScale(on: id), "\(name) authoring scale")
        let footprint = ImportedSurfaceForce.Footprint(shape: .ellipse, projectedSquareMetres: .pi * pow(0.08 * scale, 2),
                                                       aspectRatio: 1, azimuthRadians: 0)
        // A wall of three fixed boxes from the floor up, its near face 0.25 m beyond the balloon's collision sphere.
        let face = Float(radius) + 0.25
        var wall: [(center: SIMD3<Double>, half: SIMD3<Double>)] = []
        for level in 0..<3 {
            let box = scene.add(.box)
            let boxHalf = try object(scene, box).size / 2
            let center = SIMD3<Float>(face + boxHalf.x, boxHalf.y * Float(2 * level + 1), 0)
            scene.setPosition(center, for: box)
            wall.append((SIMD3<Double>(center), SIMD3<Double>(boxHalf)))
        }
        /// The balloon centre's distance to the wall, which the preview contact keeps at its collision radius.
        func clearance(_ point: SIMD3<Float>) -> Double {
            wall.map { box in
                let p = SIMD3<Double>(point)
                return simd_distance(p, simd_clamp(p, box.center - box.half, box.center + box.half))
            }.min() ?? .infinity
        }
        scene.selection = id

        let side = try await hit(scene, id, from: start.position + [-half.x - 1, 0, 0], along: [1, 0, 0])
        try OffscreenCheck.require(scene.stageImportedSurfaceForcePick(side), "\(name) stages a force point")
        let pick = try OffscreenCheck.value(scene.pendingSurfaceForcePick, "\(name) force pick")
        // The free balloon's gentle starting load, pushing into the skin on its -x side.
        let gentle = FreeBalloonDynamics.gentlePushNewtons(size: start.size)
        let push = ImportedSurfaceForce.Control(anchor: pick.anchor, footprint: footprint,
                                                localDirection: pick.frame.localInward, load: .totalNewtons(gentle))
        try OffscreenCheck.require(scene.edit("施力", { scene.setImportedSurfaceForce(push, on: id) }) == true,
                                   "\(name) applies a sustained force to the free balloon")
        scene.clearImportedSurfaceForcePick(on: id)
        let direction = SIMD3<Double>(simd_normalize(MembranePose(start).rotation.act(pick.frame.localInward)))

        // Fixing and freeing keep the force acting; both are undoable.
        scene.editFixed(true, for: id)
        scene.editFixed(false, for: id)
        try scene.sceneHistory?.undoNow()
        try OffscreenCheck.require(scene.workspaceObject(id)?.fixed == true && scene.importedSurfaceForceControl(for: id) == push,
                                   "\(name) undoing the unfix restores the fixed balloon with its force")
        try scene.sceneHistory?.redoNow()
        try OffscreenCheck.require(scene.workspaceObject(id)?.fixed == false && scene.importedSurfaceForceControl(for: id) == push &&
                                   scene.parkedImportedSurfaceForces[id] == nil,
                                   "\(name) a free balloon keeps its force acting, not parked")

        var lowest = Double.infinity
        var closest = Double.infinity
        var travel = -Double.infinity
        var fastest = 0.0
        func track() throws {
            let now = try object(scene, id)
            lowest = min(lowest, Double(now.position.y))
            closest = min(closest, clearance(now.position))
            travel = max(travel, simd_dot(SIMD3<Double>(now.position - start.position), direction))
            fastest = max(fastest, Double(simd_length(now.velocity)))
        }
        scene.isPaused = false
        try OffscreenCheck.require(!scene.isPaused, "\(name) resumes")
        let times = try run(scene, steps: 120, each: track)
        let drifted = try object(scene, id)
        print(String(format: "%@: size %.0f x %.0f x %.0f mm, mass %.2f g; a %.4f N push drifted it up to %.0f mm along " +
                     "the push in 1 s at up to %.2f m/s, turning %.1f°; %@",
                     name, start.size.x * 1000, start.size.y * 1000, start.size.z * 1000, body.mass * 1000, gentle,
                     travel * 1000, fastest, turnedDegrees(from: start, to: drifted), timing(times)))
        try OffscreenCheck.require(travel > 0.02, "\(name) the sustained force drifts the free balloon")

        // Pressed against the box with a deformation-sized load (as on a fixed balloon), the shell dents.
        let firmNewtons = 0.35 * 0.08 * scale * 220 / 0.45
        let firm = ImportedSurfaceForce.Control(anchor: push.anchor, footprint: footprint,
                                                localDirection: push.localDirection, load: .totalNewtons(firmNewtons))
        try OffscreenCheck.require(scene.setImportedSurfaceForce(firm, on: id), "\(name) pushes harder")
        try run(scene, steps: 120, each: track)
        let local = MembranePose(start).local(SIMD3<Double>(side.point))
        let dent = try shift(scene, id, near: local, within: 0.08 * scale)
        print(String(format: "%@: a %.3f N push then pressed it on the box wall: closest centre %.1f mm from the wall for " +
                     "its %.1f mm collision radius, lowest centre %.0f mm; shell dent %.2f mm",
                     name, firmNewtons, closest * 1000, radius * 1000, lowest * 1000, dent * 1000))
        try OffscreenCheck.require(dent > 0.001, "\(name) the sustained force deforms the free balloon's shell")
        // The push rides with the balloon, so a shape it turns may slide along or off the wall; it never passes into it.
        try OffscreenCheck.require(closest >= radius - 0.002 && closest <= radius + 0.005,
                                   "\(name) the pushed balloon reaches the fixed wall and stops at it")
        try OffscreenCheck.require(lowest >= radius - 0.002, "\(name) the balloon stays above the floor")

        // Placed back at rest, a push across its arm turns the balloon.
        scene.isPaused = true
        scene.setRotation(.zero, for: id)
        scene.setPosition(start.position, for: id)
        let arm = pick.frame.localPointMetres
        var across = simd_cross(SIMD3<Double>(0, 1, 0), arm)
        if simd_length(across) < 1e-9 { across = simd_cross(SIMD3<Double>(1, 0, 0), arm) }
        let twist = ImportedSurfaceForce.Control(anchor: push.anchor, footprint: footprint,
            localDirection: simd_normalize(across), load: .totalNewtons(gentle))
        try OffscreenCheck.require(scene.setImportedSurfaceForce(twist, on: id), "\(name) turns the force across its arm")
        scene.isPaused = false
        var swept = 0.0
        var spin = 0.0
        try run(scene, steps: 60) {
            let now = try object(scene, id)
            spin = Double(simd_length(now.angularVelocity))
            swept += spin * Double(step) * 180 / .pi
        }
        print(String(format: "%@: a %.4f N push across its %.0f mm arm turned it through %.0f° in 0.5 s, spinning at %.1f rad/s",
                     name, gentle, simd_length(arm) * 1000, swept, spin))
        try OffscreenCheck.require(swept > 2, "\(name) an off-centre sustained force turns the free balloon")
        scene.isPaused = true
    }

    private static func checkAnchor(_ url: URL, name: String) async throws {
        let (scene, id) = try await scene(with: url)
        let start = try object(scene, id)
        let top = try await hit(scene, id, from: start.position + [0, start.size.y / 2 + 1, 0], along: [0, -1, 0])
        try OffscreenCheck.require(scene.addSurfaceAnchor(at: top), "\(name) adds an anchor on top")
        scene.isPaused = false
        let times = run(scene, steps: 240)
        let held = try object(scene, id)
        let error = try OffscreenCheck.value(anchorErrors(scene, id).first, "\(name) anchor error")
        let drop = Double(start.position.y - held.position.y)
        print(String(format: "%@: one anchor on top holds the free balloon after 2 s: anchored point %.2f mm from its " +
                     "target, centre %.2f mm lower; %@", name, error * 1000, drop * 1000, timing(times)))
        try OffscreenCheck.require(error < 0.01, "\(name) the anchored point stays near its target under gravity")
        try OffscreenCheck.require(abs(drop) < 0.02, "\(name) the anchor holds the free balloon up")

        scene.isPaused = true
        scene.setSurfaceAnchorEnabled(false, on: id)
        scene.isPaused = false
        run(scene, steps: 120)
        let released = try object(scene, id)
        let fall = Double(held.position.y - released.position.y)
        print(String(format: "%@: released, it fell %.0f mm in 1 s", name, fall * 1000))
        try OffscreenCheck.require(fall > 0.3, "\(name) releasing the anchor lets the balloon fall")
        scene.isPaused = true
    }

    private static func checkTwoAnchors(_ url: URL, name: String, output: URL) async throws {
        let (scene, id) = try await scene(with: url, history: true)
        let start = try object(scene, id)
        let half = start.size / 2
        let left = try await hit(scene, id, from: start.position + [-half.x - 1, 0, 0], along: [1, 0, 0])
        let right = try await hit(scene, id, from: start.position + [half.x + 1, 0, 0], along: [-1, 0, 0])
        try OffscreenCheck.require(scene.edit("添加局部锚点", { scene.addSurfaceAnchor(at: left) }) == true &&
                                   scene.edit("添加局部锚点", { scene.addSurfaceAnchor(at: right) }) == true &&
                                   scene.importedSurfaceAnchors(on: id).count == 2, "\(name) adds two anchors")
        try scene.sceneHistory?.undoNow()
        try OffscreenCheck.require(scene.importedSurfaceAnchors(on: id).count == 1, "\(name) undo removes the second anchor")
        try scene.sceneHistory?.redoNow()
        try OffscreenCheck.require(scene.importedSurfaceAnchors(on: id).count == 2, "\(name) redo restores it")
        // Carry the balloon: both targets 10 cm toward +z.
        for index in 0..<2 {
            let target = try OffscreenCheck.value(scene.importedSurfaceAnchor(on: id, at: index), "anchor").worldTargetMetres
            try OffscreenCheck.require(scene.edit("移动局部锚点", {
                scene.moveSurfaceAnchor(on: id, at: index, to: target + [0, 0, 0.1])
            }) == true, "\(name) moves anchor \(index + 1)")
        }
        scene.isPaused = false
        run(scene, steps: 180)
        scene.isPaused = true
        let carried = try object(scene, id)
        let errors = try anchorErrors(scene, id)
        let degrees = turnedDegrees(from: start, to: carried)
        print(String(format: "%@: two anchors moved 100 mm carry the balloon %.1f mm; anchored points %.2f and %.2f mm " +
                     "from their targets; orientation changed %.2f°", name,
                     Double(carried.position.z - start.position.z) * 1000, errors[0] * 1000, errors[1] * 1000, degrees))
        try OffscreenCheck.require(errors.allSatisfy { $0 < 0.01 }, "\(name) both anchored points stay near their targets")
        try OffscreenCheck.require(abs(Double(carried.position.z - start.position.z) - 0.1) < 0.01,
                                   "\(name) moving the anchors carries the free balloon")
        try OffscreenCheck.require(degrees < 5, "\(name) two anchors also hold the orientation")

        // Save and reopen in-process: both anchors, the surface, the pose and the next steps.
        let document = try scene.makeProjectDocument(photography: PhotoBackground())
        let json = try document.encodedJSON()
        try json.write(to: output.appendingPathComponent("\(name)-two-anchors.bbproj"), options: .atomic)
        let decoded = try JSONDecoder().decode(SceneDocument.self, from: json)
        try OffscreenCheck.require(decoded.version == 22, "\(name) several anchors on a balloon use the V22 header")
        try OffscreenCheck.require(decoded.checkpoint?.importedSurfaceAnchors?.filter { $0.objectID == id }.count == 2,
                                   "\(name) the project keeps one record per anchor")
        let reopened = SceneState()
        try await reopened.open(decoded)
        try OffscreenCheck.require(reopened.importedSurfaceAnchors(on: id) == scene.importedSurfaceAnchors(on: id),
                                   "\(name) reopens both anchors in order")
        let saved = try object(scene, id), restored = try object(reopened, id)
        try OffscreenCheck.require(restored.hasSamePose(as: saved) && !restored.fixed,
                                   "\(name) reopens the same pose and motion")
        try OffscreenCheck.require(maximumDifference(scene.importedMembraneSurfaces[id], reopened.importedMembraneSurfaces[id]) <= 1e-6,
                                   "\(name) reopens the same anchored surface")
        scene.isPaused = false
        reopened.isPaused = false
        run(scene, steps: 60)
        run(reopened, steps: 60)
        let continued = try object(scene, id), resumed = try object(reopened, id)
        let gap = simd_distance(continued.position, resumed.position)
        print(String(format: "%@: saved %d bytes as V22; 60 steps after reopening differ by %.3g m from the continued scene",
                     name, json.count, Double(gap)))
        try OffscreenCheck.require(gap <= 1e-6 && turnedDegrees(from: continued, to: resumed) < 1e-3,
                                   "\(name) the reopened scene steps like the continued one")
        try await photograph(reopened, around: resumed, to: output.appendingPathComponent("\(name)-two-anchors-photo.png"))

        // BX-38: out of physics the balloon keeps its sculpt and pose; anchors and force no longer move it.
        scene.isPaused = true
        scene.selection = id
        let current = try object(scene, id)
        let top = try await hit(scene, id, from: current.position + [0, current.size.y / 2 + 1, 0], along: [0, -1, 0])
        try OffscreenCheck.require(scene.stageImportedSurfaceSculptPick(top), "\(name) stages a sculpt on the free balloon")
        let sculptPick = try OffscreenCheck.value(scene.pendingSurfaceSculptPick, "\(name) sculpt pick")
        let scale = try OffscreenCheck.value(scene.surfaceAuthoringScale(on: id), "\(name) authoring scale")
        let footprint = ImportedSurfaceForce.Footprint(shape: .ellipse, projectedSquareMetres: .pi * pow(0.1 * scale, 2),
                                                       aspectRatio: 1, azimuthRadians: 0)
        try OffscreenCheck.require(scene.setImportedSurfaceSculpt(.init(anchor: sculptPick.anchor, footprint: footprint,
            localDisplacementMetres: -0.4 * 0.1 * scale * sculptPick.frame.localInward), on: id),
            "\(name) sculpts the free balloon")
        scene.clearImportedSurfaceSculptPick(on: id)
        let sculptPoint = MembranePose(current).local(SIMD3<Double>(top.point))
        let raised = try shift(scene, id, near: sculptPoint, within: 0.05 * scale)
        scene.editPhysicsEnabled(false, for: id)
        // Pull the targets away: with physics off nothing may follow them.
        for index in 0..<2 {
            let target = try OffscreenCheck.value(scene.importedSurfaceAnchor(on: id, at: index), "anchor").worldTargetMetres
            scene.moveSurfaceAnchor(on: id, at: index, to: target + [0, -0.2, 0])
        }
        scene.isPaused = false
        run(scene, steps: 60)
        let frozen = try object(scene, id)
        let kept = try shift(scene, id, near: sculptPoint, within: 0.05 * scale)
        print(String(format: "%@: out of physics the balloon stayed put (%.3g m) and kept its sculpt (%.1f mm, %.1f mm before)",
                     name, Double(simd_distance(frozen.position, current.position)), kept * 1000, raised * 1000))
        try OffscreenCheck.require(frozen.position == current.position && frozen.rotationDegrees == current.rotationDegrees,
                                   "\(name) a balloon out of physics is not moved by its anchors")
        try OffscreenCheck.require(raised > 0.001 && kept > 0.001, "\(name) a balloon out of physics keeps its sculpt")
        scene.isPaused = true
    }

    private static func maximumDifference(_ a: ImportedMembraneSurface?, _ b: ImportedMembraneSurface?) -> Float {
        var left: [Int: SIMD3<Float>] = [:]
        var right: [Int: SIMD3<Float>] = [:]
        for edit in a?.edits ?? [] { left[edit.index] = edit.position }
        for edit in b?.edits ?? [] { right[edit.index] = edit.position }
        guard Set(left.keys) == Set(right.keys) else { return .infinity }
        return left.reduce(0) { largest, entry in
            max(largest, right[entry.key].map { simd_distance($0, entry.value) } ?? .infinity)
        }
    }

    private static func photograph(_ scene: SceneState, around object: SceneObject, to url: URL) async throws {
        let camera = WorkspaceCamera(focus: object.position, yaw: 0.5, tilt: 0.2,
                                     distance: 3.2 * simd_reduce_max(object.size))
        let photography = PhotoBackground()
        photography.presentScene(camera: camera)
        let photo = try await photography.render(objects: scene.objects, longestEdge: 640, workspaceCamera: camera,
                                                 membraneSurfaces: scene.membraneSurfaces,
                                                 importedMembranes: scene.importedMembraneSurfaces)
        try OffscreenCheck.require(photo.incompleteModels.isEmpty, "photography reads the balloon")
        try PhotoExportSnapshot(frame: photo).writePNG(to: url)
    }
}
#endif
