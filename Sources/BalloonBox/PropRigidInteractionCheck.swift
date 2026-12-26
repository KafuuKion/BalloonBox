#if BALLOONBOX_OFFSCREEN
import Foundation
import simd

@MainActor
enum PropRigidInteractionCheck {
    private static let step: Float = 1 / 120

    /// `round`: the Round v11 handoff, for the props inside its cavity (BB-D48).
    static func run(round: URL?) async throws {
        try checkFixedPush()
        try checkFreeImpact()
        try checkBoxSupport()
        try checkPhysicsSwitch()
        if let round {
            try await checkInsideInflatable(round)
        } else {
            print("Props inside an inflatable: skipped, give the Round v11 handoff to run it.")
        }
    }

    /// Release the two props independently. Each measurement uses that step's
    /// published membrane, so a moving wall is never compared with the Normal pose.
    private static func checkInsideInflatable(_ url: URL) async throws {
        let balloon = try await OpenBalloon.load(from: url)
        guard case .round = balloon.model else { throw PhotoCheckError("Expected the Round v11 handoff") }
        let normal = balloon.air(at: .normal)
        let reference = try OffscreenCheck.value(balloon.contactSurface(air: normal), "the Normal contact wall")
        let root = reference.nodes[0].bounds
        func winding(_ wall: ImportedRigidContact, at point: SIMD3<Double>) -> Double {
            var total = 0.0
            for face in wall.triangles.indices {
                let t = wall[face]
                let a = t.a - point, b = t.b - point, c = t.c - point
                let (la, lb, lc) = (simd_length(a), simd_length(b), simd_length(c))
                total += 2 * atan2(simd_dot(a, simd_cross(b, c)),
                                   la * lb * lc + simd_dot(a, b) * lc + simd_dot(b, c) * la + simd_dot(c, a) * lb)
            }
            return total / (4 * .pi)
        }
        var failures = [String]()
        for primitive in [SceneState.Primitive.box, .sphere] {
            let scene = makeScene()
            let wall = balloon.placed(scale: balloon.scale)
            let balloonID = scene.placeOpenBalloon(wall)
            let open = try object(balloonID, in: scene)
            let middle = open.position + (root.lower + root.upper) / 2
            let start = primitive == .box ? middle + [0.03, 0, 0.02] : middle
            let propID = scene.add(primitive)
            scene.setSize(primitive == .box ? [0.097, 0.097, 0.097] : [0.1, 0.1, 0.1], for: propID)
            scene.setPosition(start, for: propID)
            scene.setFixed(false, for: propID)
            let initial = try object(propID, in: scene)
            let shape = PropRigidDynamics.finitePlacementMesh(for: initial)
            let frame = MembranePose(open)
            let startsInside = winding(reference, at: frame.local(MembranePose(initial).origin))
            var crossed = 0, fell: Float = 0
            scene.isPaused = false
            for _ in 0..<360 {
                await scene.advanceOffscreen(by: step)
                let prop = try object(propID, in: scene)
                let pose = MembranePose(prop)
                let centre = frame.local(pose.origin)
                let shown = try OffscreenCheck.value(wall.contactSurface(air: normal), "live contact wall")
                try OffscreenCheck.require(!scene.isPaused && wall.dynamicsState?.air == normal &&
                                           wall.dynamicsState?.inside.contains(propID) == true,
                                           "the live frame keeps the free prop on the inner side")
                let crossing: Bool
                if let shape {
                    crossing = shown.hasPlacementPenetration(with: shape, obstacleOrigin: centre,
                                                             obstacleRotation: frame.rotation.inverse * pose.rotation)
                } else {
                    crossing = shown.hasPlacementPenetration(at: centre, sphereRadius: Double(prop.size.x) / 2)
                }
                if crossing { crossed += 1 }
                fell = max(fell, start.y - prop.position.y)
            }
            let end = try object(propID, in: scene)
            let last = try OffscreenCheck.value(wall.contactSurface(air: normal), "final wall")
            let endsInside = winding(last, at: frame.local(MembranePose(end).origin))
            print(String(format: "Free %@ in Round over 3 s: maximum drop %.2f mm, winding %.3f to %.3f, crossing frames %d.",
                         primitive == .box ? "97 mm box" : "100 mm sphere", fell * 1000, startsInside, endsInside, crossed))
            if !(fell > 0 && startsInside > 0.5 && endsInside > 0.5 && crossed == 0) {
                failures.append("free \(primitive) failed to drop and stay inside the live shell without crossing it")
            }
        }
        let scene = makeScene()
        let id = scene.placeOpenBalloon(balloon)
        do { try await checkRelease(scene: scene, balloonID: id) }
        catch { failures.append(error.localizedDescription) }
        try OffscreenCheck.require(failures.isEmpty, failures.joined(separator: "; "))
    }

    /// Release while paused, then save during the fall. Reopening must preserve the release,
    /// and a physics-off edit must leave the balloon in place until it rejoins.
    private static func checkRelease(scene: SceneState, balloonID: UUID) async throws {
        let photo = PhotoBackground()
        let panels = WorkspacePanelActions()
        scene.installActionHistory(photography: photo, panels: panels)
        let history = try OffscreenCheck.value(scene.sceneHistory, "release history")
        let before = try object(balloonID, in: scene)
        scene.editFixed(false, for: balloonID)
        let released = try object(balloonID, in: scene)
        try OffscreenCheck.require(before.fixed && !released.fixed && before.position == released.position,
                                   "releasing an inflatable during pause keeps its placement")
        try await history.undo()
        try OffscreenCheck.require(scene.workspaceObject(balloonID)?.fixed == true, "undo restores the held mouth")
        try await history.redo()
        scene.isPaused = false
        for _ in 0..<8 { await scene.advanceOffscreen(by: step) }
        let falling = try object(balloonID, in: scene)
        try OffscreenCheck.require(!falling.fixed && falling.position.y < before.position.y && falling.velocity.y < 0,
                                   "redo releases the balloon to fall")
        let data = try scene.makeDocument(includingCheckpoint: true).encodedJSON()
        let reopened = SceneState()
        try await reopened.open(try JSONDecoder().decode(SceneDocument.self, from: data))
        let saved = try object(balloonID, in: reopened)
        try OffscreenCheck.require(reopened.isPaused && !saved.fixed && saved.position == falling.position &&
                                   saved.velocity == falling.velocity && saved.inflation == falling.inflation,
                                   "a falling inflatable reopens paused with its motion and gas")
        reopened.setPhysicsEnabled(false, for: balloonID)
        reopened.isPaused = false
        for _ in 0..<24 { await reopened.advanceOffscreen(by: step) }
        try OffscreenCheck.require(reopened.workspaceObject(balloonID)?.position == saved.position,
                                   "an inflatable out of physics stays where it was released")
        reopened.setPhysicsEnabled(true, for: balloonID)
        for _ in 0..<120 { await reopened.advanceOffscreen(by: step) }
        let landed = try object(balloonID, in: reopened)
        let source = try OffscreenCheck.value(landed.kind.roundOpenBalloon, "reopened inflatable")
        let air = try OffscreenCheck.value(landed.inflation?.air, "reopened gas")
        let wall = try OffscreenCheck.value(source.mesh(air: air), "the displayed balloon")
        let pose = MembranePose(landed)
        let bottom = wall.positions.reduce(Double.infinity) { min($0, pose.world(SIMD3<Double>($1)).y) }
        let state = try OffscreenCheck.value(source.dynamicsState, "the released membrane")
        // The solver supports the outer side of the physical sheet. The rendered
        // lip is a separate surface. Report both distances in the diagnostic.
        let support = state.positions.indices.reduce(Double.infinity) { lowest, i in
            min(lowest, pose.world(state.positions[i]).y - state.thickness[i] / 2)
        }
        print("Floor clearance: physical \(support * 1000) mm, displayed \(bottom * 1000) mm.")
        let placementPrecision = 8 * Double(max(landed.position.y.ulp, landed.size.y.ulp))
        try OffscreenCheck.require(landed.position.y < falling.position.y && abs(support) <= placementPrecision && bottom.isFinite,
                                   "the released balloon reaches the floor on its physical surface")
        reopened.setFixed(true, for: balloonID)
        let held = try object(balloonID, in: reopened)
        try OffscreenCheck.require(held.fixed && held.velocity == .zero && held.angularVelocity == .zero &&
                                   held.position == landed.position, "re-pinning stops the balloon at its current pose")
        print("Released balloon: paused undo/redo, fall, checkpoint, physics off/on, re-pin.")
    }

    private static func checkFixedPush() throws {
        let scene = makeScene()
        let pusherID = scene.add(.box)
        let targetID = scene.add(.box)
        let start: SIMD3<Float> = [0, 0.35, 0]
        scene.setPosition(start, for: pusherID)
        scene.setPosition(start + [0.7, 0, 0], for: targetID)
        scene.setFixed(false, for: targetID)
        scene.isPaused = false
        scene.beginManipulation(for: pusherID)
        for tick in 1...18 {
            scene.setPosition(start + [Float(tick) * 0.01, 0, 0], for: pusherID)
            scene.advance(by: step)
        }
        scene.endManipulation(for: pusherID)
        let pusher = try object(pusherID, in: scene)
        let target = try object(targetID, in: scene)
        let travel = target.position.x - 0.7
        try OffscreenCheck.require(pusher.fixed && pusher.position == start + [18 * 0.01, 0, 0] &&
                                   pusher.velocity == .zero, "the fixed pusher retains its authored pose")
        try OffscreenCheck.require(!target.fixed && abs(travel - 0.18) < 0.001 &&
                                   abs(target.position.y - start.y) < 0.001 && abs(target.position.z) < 0.001,
                                   "the fixed pusher moves the released box horizontally without overlap")
        print("Fixed box push travel \(travel) m, final gap \(target.position.x - pusher.position.x - 0.7) m.")
    }

    private static func checkFreeImpact() throws {
        let scene = makeScene()
        let strikerID = scene.add(.sphere)
        let targetID = scene.add(.sphere)
        scene.setPosition([-0.36, 2.4, 0], for: strikerID)
        scene.setPosition([0, 1.2, 0], for: targetID)
        scene.setFixed(false, for: strikerID)
        scene.isPaused = false
        for _ in 0..<30 { scene.advance(by: step) }
        scene.setFixed(false, for: targetID)
        for tick in 1...24 {
            let strikerBefore = try object(strikerID, in: scene)
            let targetBefore = try object(targetID, in: scene)
            scene.advance(by: step)
            let striker = try object(strikerID, in: scene)
            let target = try object(targetID, in: scene)
            if target.velocity.x > 0.05 {
                try OffscreenCheck.require(!striker.fixed && !target.fixed && striker.velocity.x < -0.05 &&
                                           striker.position.y > striker.collisionRadius && target.position.y > target.collisionRadius,
                                           "both free spheres receive opposite horizontal impulses in the air")
                let expected = strikerBefore.velocity + targetBefore.velocity - [0, 2 * 9.81 * step, 0]
                try OffscreenCheck.require(simd_length(striker.velocity + target.velocity - expected) < 0.00001 &&
                                           simd_distance(striker.position, target.position) >= 0.7199,
                                           "the equal-mass collision preserves momentum after gravity and separates both spheres")
                print("Free sphere impact at release step \(tick), striker \(striker.velocity) m/s, target \(target.velocity) m/s.")
                return
            }
        }
        throw OffscreenCheck(step: "the falling sphere did not transfer a horizontal impulse to the released sphere")
    }

    private static func checkBoxSupport() throws {
        let scene = makeScene()
        let baseID = scene.add(.box)
        let upperID = scene.add(.box)
        scene.setPosition([0, 0.35, 0], for: baseID)
        scene.setPosition([0, 1.9, 0], for: upperID)
        scene.setFixed(false, for: upperID)
        scene.isPaused = false
        for _ in 0..<180 { scene.advance(by: step) }
        let supported = try object(upperID, in: scene)
        try OffscreenCheck.require(abs(supported.position.y - 1.05) < 0.001 && simd_length(supported.velocity) < 0.015,
                                   "the released box settles on the fixed box")
        scene.setFixed(false, for: baseID)
        for _ in 0..<180 { scene.advance(by: step) }
        let base = try object(baseID, in: scene)
        let upper = try object(upperID, in: scene)
        try OffscreenCheck.require(!base.fixed && !upper.fixed && abs(base.position.y - 0.35) < 0.001 &&
                                   abs(upper.position.y - 1.05) < 0.001 && upper.rotationDegrees == .zero &&
                                   simd_length(upper.velocity) < 0.015 && simd_length(base.velocity) < 0.015,
                                   "the two released boxes remain stacked on the scene floor")
        print("Box support heights \(supported.position.y) m fixed, \(base.position.y) and \(upper.position.y) m released.")
    }

    /// BX-38: an object out of physics stays put and neither supports nor pushes anything.
    private static func checkPhysicsSwitch() throws {
        let scene = makeScene()
        let baseID = scene.add(.box)
        let upperID = scene.add(.box)
        scene.setPosition([0, 0.35, 0], for: baseID)
        scene.setPosition([0, 1.9, 0], for: upperID)
        scene.setFixed(false, for: baseID)
        scene.setPhysicsEnabled(false, for: baseID)
        scene.setFixed(false, for: upperID)
        scene.isPaused = false
        for _ in 0..<240 { scene.advance(by: step) }
        let base = try object(baseID, in: scene)
        let fallen = try object(upperID, in: scene)
        try OffscreenCheck.require(!base.physicsEnabled && base.position == [0, 0.35, 0] && base.velocity == .zero,
                                   "an unfixed box out of physics keeps its pose under gravity")
        try OffscreenCheck.require(abs(fallen.position.y - 0.35) < 0.001,
                                   "a falling box passes through the box out of physics and lands on the floor")
        scene.isPaused = true
        scene.setPosition([0, 1.9, 0], for: upperID)
        scene.setPhysicsEnabled(true, for: baseID)
        scene.isPaused = false
        for _ in 0..<240 { scene.advance(by: step) }
        let rejoined = try object(baseID, in: scene)
        let supported = try object(upperID, in: scene)
        try OffscreenCheck.require(abs(rejoined.position.y - 0.35) < 0.001 && abs(supported.position.y - 1.05) < 0.001,
                                   "after rejoining physics the box supports the falling box again")
        let record = try OffscreenCheck.value(scene.makeDocument().objects.first { $0.id == baseID },
                                              "document record")
        try OffscreenCheck.require(record.physicsOff == nil, "a box in physics saves no physicsOff key")
        scene.setPhysicsEnabled(false, for: baseID)
        let off = try OffscreenCheck.value(scene.makeDocument().objects.first { $0.id == baseID },
                                           "document record")
        try OffscreenCheck.require(off.physicsOff == true, "a box out of physics saves physicsOff")
        print("Physics switch: fell through to \(fallen.position.y) m, rejoined support at \(supported.position.y) m.")
    }

    private static func makeScene() -> SceneState {
        let scene = SceneState()
        scene.isPaused = true
        if let balloonID = scene.selectedObject?.id { scene.setPosition([8, 8, 8], for: balloonID) }
        return scene
    }

    private static func object(_ id: UUID, in scene: SceneState) throws -> SceneObject {
        try OffscreenCheck.value(scene.workspaceObject(id), "live rigid prop \(id)")
    }
}
#endif
