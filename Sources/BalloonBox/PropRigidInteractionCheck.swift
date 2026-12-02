#if BALLOONBOX_OFFSCREEN
import Foundation
import simd

@MainActor
enum PropRigidInteractionCheck {
    private static let step: Float = 1 / 120

    static func run() throws {
        try checkFixedPush()
        try checkFreeImpact()
        try checkBoxSupport()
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
