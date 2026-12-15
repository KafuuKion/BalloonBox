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

    /// BB-D48: a free 97 mm box (set off the axis) and a 100 mm sphere, each let go at rest in the middle of a Round's
    /// Normal cavity with the gas held there, fall in the rigid step onto the wall's inner side and rest on it. No frame
    /// crosses the wall, and each ends inside it (by the winding number, not the step's own test). The step alone: the
    /// dent solve that carries a prop the wall holds up (BB-D39) is not run.
    private static func checkInsideInflatable(_ url: URL) async throws {
        let balloon = try await OpenBalloon.load(from: url)
        let scene = makeScene()
        let balloonID = scene.placeOpenBalloon(balloon)
        let open = try object(balloonID, in: scene)
        let wall = try OffscreenCheck.value(balloon.contactSurface(air: try OffscreenCheck.value(open.inflation?.air, "gas")),
                                            "the Normal contact wall")
        let frame = MembranePose(open)
        let root = wall.nodes[0].bounds
        let middle = open.position + (root.lower + root.upper) / 2
        func winding(at point: SIMD3<Double>) -> Double {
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
        for (primitive, start) in [(SceneState.Primitive.box, middle + [0.03, 0, 0.02]), (.sphere, middle)] {
            let propID = scene.add(primitive)
            scene.setSize(primitive == .box ? [0.097, 0.097, 0.097] : [0.1, 0.1, 0.1], for: propID)
            scene.setPosition(start, for: propID)
            scene.setFixed(false, for: propID)
            var objects = [open, try object(propID, in: scene)]
            let size = objects[1].size
            let shape = PropRigidDynamics.finitePlacementMesh(for: objects[1])
            func local() -> (centre: SIMD3<Double>, rotation: simd_quatd) {
                let pose = MembranePose(objects[1])
                return (frame.local(pose.origin), frame.rotation.inverse * pose.rotation)
            }
            func crosses() -> Bool {
                let (centre, rotation) = local()
                guard let shape else { return wall.hasPlacementPenetration(at: centre, sphereRadius: Double(size.x) / 2) }
                return wall.hasPlacementPenetration(with: shape, obstacleOrigin: centre, obstacleRotation: rotation)
            }
            let startsInside = winding(at: local().centre)
            var crossed = 0
            var second = objects[1]
            for tick in 1...360 {
                PropRigidDynamics.advance(&objects, step: step, manipulatedID: nil)
                if crosses() { crossed += 1 }
                if tick == 240 { second = objects[1] }
            }
            let prop = objects[1]
            let (centre, rotation) = local()
            // How near the prop comes to the wall: the box's edges, every half millimetre, and the wall's vertices to the
            // box; the sphere's surface.
            var clearance = Double.infinity
            if primitive == .box {
                let half = SIMD3<Double>(size) / 2
                func corner(_ index: Int) -> SIMD3<Double> {
                    centre + rotation.act(SIMD3(index & 1 == 0 ? -half.x : half.x, index & 2 == 0 ? -half.y : half.y,
                                                index & 4 == 0 ? -half.z : half.z))
                }
                for first in 0..<8 {
                    for bit in [1, 2, 4] where first & bit == 0 {
                        for sample in 0...194 {
                            let point = corner(first) + Double(sample) / 194 * (corner(first | bit) - corner(first))
                            if let hit = wall.nearestFace(to: point, limit: 1) { clearance = min(clearance, sqrt(hit.squared)) }
                        }
                    }
                }
                for index in wall.vertexIndices(near: centre, radius: simd_length(half) + 0.001) {
                    let inBox = rotation.inverse.act(SIMD3<Double>(wall.surfaceVertices[index]) - centre)
                    clearance = min(clearance, simd_length(inBox - simd_clamp(inBox, -half, half)))
                }
            } else {
                clearance = (wall.nearestFace(to: centre, limit: 1).map { sqrt($0.squared) } ?? 1) - Double(size.x) / 2
            }
            let endsInside = winding(at: centre)
            let fell = start.y - prop.position.y
            let drift = simd_distance(prop.position, second.position)
            let speed = simd_length(prop.velocity), spin = simd_length(prop.angularVelocity)
            print(String(format: "Inside the Round's Normal wall, a free %@ let go at rest fell %.1f mm and after 3 s rests %.4f mm from the wall's inner side (winding number %.3f at the start, %.3f at the end), moving %.4f mm in the last second at %.5f m/s, %.5f rad/s; frames crossing the wall %d.",
                         primitive == .box ? "97 mm box" : "100 mm sphere", fell * 1000, clearance * 1000, startsInside,
                         endsInside, drift * 1000, speed, spin, crossed))
            try OffscreenCheck.require(startsInside > 0.5 && endsInside > 0.5 && crossed == 0,
                                       "a free prop inside an inflatable's wall stays inside it without crossing it")
            try OffscreenCheck.require(fell > 0.05 && clearance < 0.0005 && drift < 0.0001 && speed < 0.001 && spin < 0.01,
                                       "a free prop inside an inflatable's wall falls onto its inner side and rests there")
            scene.removeObjectsFromScene([propID])
        }
        try await checkRelease(scene: scene, balloonID: balloonID)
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
        for _ in 0..<8 { scene.advance(by: step) }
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
        for _ in 0..<24 { reopened.advance(by: step) }
        try OffscreenCheck.require(reopened.workspaceObject(balloonID)?.position == saved.position,
                                   "an inflatable out of physics stays where it was released")
        reopened.setPhysicsEnabled(true, for: balloonID)
        for _ in 0..<120 { reopened.advance(by: step) }
        let landed = try object(balloonID, in: reopened)
        let source = try OffscreenCheck.value(landed.kind.roundOpenBalloon, "reopened inflatable")
        let air = try OffscreenCheck.value(landed.inflation?.air, "reopened gas")
        let wall = try OffscreenCheck.value(source.mesh(air: air), "the displayed balloon")
        let pose = MembranePose(landed)
        let bottom = wall.positions.reduce(Double.infinity) { min($0, pose.world(SIMD3<Double>($1)).y) }
        let placementPrecision = 8 * Double(max(landed.position.y.ulp, landed.size.y.ulp))
        try OffscreenCheck.require(landed.position.y < falling.position.y && abs(bottom) <= placementPrecision,
                                   "the released balloon rests on its displayed wall, including the rolled lip")
        reopened.setFixed(true, for: balloonID)
        let held = try object(balloonID, in: reopened)
        try OffscreenCheck.require(held.fixed && held.velocity == .zero && held.angularVelocity == .zero &&
                                   held.position == landed.position, "re-pinning stops the balloon at its current pose")
        print("Released balloon: paused undo/redo, fall, checkpoint, physics off/on, floor clearance \(bottom * 1000) mm, re-pin.")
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
