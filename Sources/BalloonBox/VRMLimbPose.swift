import Foundation
import simd

enum VRMLimbPose {
    enum Limb: String, CaseIterable, Identifiable, Codable, Sendable {
        case leftArm, rightArm, leftLeg, rightLeg

        var id: Self { self }
        var isLeg: Bool { self == .leftLeg || self == .rightLeg }
        var bones: (root: String, bend: String, endpoint: String) {
            let side = self == .leftArm || self == .leftLeg ? "left" : "right"
            return isLeg ? (side + "UpperLeg", side + "LowerLeg", side + "Foot")
                : (side + "UpperArm", side + "LowerArm", side + "Hand")
        }

        var label: String {
            switch self {
            case .leftArm: "左手腕"
            case .rightArm: "右手腕"
            case .leftLeg: "左腿"
            case .rightLeg: "右腿"
            }
        }
    }

    enum Handle: Equatable { case endpoint, bend }

    struct Joint {
        let position: SIMD3<Float>
        let rotation: simd_quatf
        let manualAngles: SIMD3<Float>
    }

    struct Chain {
        let root: Joint
        let bend: Joint
        let endpoint: Joint
        let keepsEndpointOrientation: Bool

        private var upper: SIMD3<Float> { bend.position - root.position }
        private var lower: SIMD3<Float> { endpoint.position - bend.position }
        private var reach: SIMD3<Float> { endpoint.position - root.position }
        private var lengths: SIMD2<Float> { [simd_length(upper), simd_length(lower)] }
        var canMoveBend: Bool {
            guard let axis = unit(reach) else { return false }
            return simd_length(simd_cross(upper, axis)) > 0.0001
        }

        private var unchanged: Solution {
            Solution(bend: bend.position, endpoint: endpoint.position, rootAngles: root.manualAngles,
                     bendAngles: bend.manualAngles, endpointAngles: keepsEndpointOrientation ? endpoint.manualAngles : nil,
                     isClamped: false)
        }

        func solveEndpoint(toward target: SIMD3<Float>, fallbackBend: SIMD3<Float>) -> Solution? {
            let lengths = self.lengths
            let wanted = target - root.position
            let wantedLength = simd_length(wanted)
            guard lengths.x.isFinite, lengths.y.isFinite, lengths.x > 0.0001, lengths.y > 0.0001,
                  wantedLength.isFinite, let originalDirection = unit(reach) ?? unit(upper) else { return nil }
            if simd_distance(target, endpoint.position) < 0.000_01 { return unchanged }

            let direction = unit(wanted) ?? originalDirection
            let distance = min(lengths.x + lengths.y, max(abs(lengths.x - lengths.y), wantedLength, 0.0001))
            let sourceBend = upper - simd_dot(upper, originalDirection) * originalDirection
            let rotatedBend = simd_quatf(from: originalDirection, to: direction).act(sourceBend)
            let side = unit(rotatedBend) ?? perpendicular(to: direction, preferring: fallbackBend)
            return solve(lengths: lengths, direction: direction, distance: distance, side: side,
                         clamped: abs(distance - wantedLength) > 0.000_01)
        }

        func solveBend(toward target: SIMD3<Float>) -> Solution? {
            guard canMoveBend, let axis = unit(reach), simd_length(target - root.position).isFinite else { return nil }
            if simd_distance(target, bend.position) < 0.000_01 { return unchanged }
            let targetOffset = target - root.position
            // Only the direction around the hip–ankle axis can change while both ends stay fixed.
            guard let side = unit(targetOffset - simd_dot(targetOffset, axis) * axis) else { return unchanged }
            return solve(lengths: lengths, direction: axis, distance: simd_length(reach), side: side, clamped: false)
        }

        private func solve(lengths: SIMD2<Float>, direction: SIMD3<Float>, distance: Float,
                           side: SIMD3<Float>, clamped: Bool) -> Solution? {
            let along = (lengths.x * lengths.x - lengths.y * lengths.y + distance * distance) / (2 * distance)
            let height = sqrt(max(0, lengths.x * lengths.x - along * along))
            let newUpper = along * direction + height * side
            let newLower = distance * direction - newUpper
            guard let first = unit(upper), let second = unit(lower),
                  let nextFirst = unit(newUpper), let nextSecond = unit(newLower) else { return nil }

            let upperSwing = simd_quatf(from: first, to: nextFirst)
            let lowerSwing = simd_quatf(from: upperSwing.act(second), to: nextSecond)
            // Apply shortest world swings to the current joint axes, preserving their existing twist.
            let upperManual = adding(upperSwing, to: root.manualAngles, in: root.rotation)
            let lowerManual = adding(lowerSwing, to: bend.manualAngles, in: upperSwing * bend.rotation)
            let endpointSwing = lowerSwing * upperSwing
            let endManual = keepsEndpointOrientation
                ? adding(endpointSwing.inverse, to: endpoint.manualAngles, in: endpointSwing * endpoint.rotation) : nil
            return Solution(bend: root.position + newUpper, endpoint: root.position + distance * direction,
                            rootAngles: upperManual, bendAngles: lowerManual, endpointAngles: endManual, isClamped: clamped)
        }
    }

    struct Snapshot {
        let subjectID: UUID
        let revision: UUID
        let limb: Limb
        let chain: Chain
        let forward: SIMD3<Float>
    }

    struct Solution {
        let bend: SIMD3<Float>
        let endpoint: SIMD3<Float>
        let rootAngles: SIMD3<Float>
        let bendAngles: SIMD3<Float>
        let endpointAngles: SIMD3<Float>?
        let isClamped: Bool
    }

    struct Drag {
        let snapshot: Snapshot
        private let camera: PhotoCameraGeometry
        private let handle: Handle
        private let sample: SIMD2<Double>
        private let depth: Double

        init?(snapshot: Snapshot, camera: PhotoCameraGeometry, handle: Handle = .endpoint) {
            if handle == .bend && (!snapshot.limb.isLeg || !snapshot.chain.canMoveBend) { return nil }
            let anchor = handle == .bend ? snapshot.chain.bend.position : snapshot.chain.endpoint.position
            let viewed = camera.viewPoint(SIMD3<Double>(anchor) - camera.eye)
            guard viewed.z > PhotoCameraGeometry.nearDepth else { return nil }
            let sample = camera.project(viewed)
            guard sample.x.isFinite, sample.y.isFinite else { return nil }
            self.snapshot = snapshot
            self.camera = camera
            self.handle = handle
            self.sample = sample
            depth = viewed.z
        }

        func solution(translation: SIMD2<Double>, canvas: SIMD2<Double>) -> Solution? {
            guard canvas.x > 0, canvas.y > 0, translation.x.isFinite, translation.y.isFinite else { return nil }
            let next = sample + translation / canvas * camera.dimensions
            let ray = camera.direction(for: next)
            let facing = simd_dot(ray, camera.forward)
            guard facing > 0 else { return nil }
            let target = SIMD3<Float>(camera.eye + ray * (depth / facing))
            if handle == .bend { return snapshot.chain.solveBend(toward: target) }
            let fallback = snapshot.limb.isLeg ? snapshot.forward : SIMD3<Float>(-camera.up)
            return snapshot.chain.solveEndpoint(toward: target, fallbackBend: fallback)
        }
    }

    static func project(_ point: SIMD3<Float>, camera: PhotoCameraGeometry, canvas: SIMD2<Double>) -> SIMD2<Double>? {
        guard canvas.x > 0, canvas.y > 0 else { return nil }
        let view = camera.viewPoint(SIMD3<Double>(point) - camera.eye)
        guard view.z > PhotoCameraGeometry.nearDepth else { return nil }
        let result = camera.project(view) / camera.dimensions * canvas
        return result.x.isFinite && result.y.isFinite ? result : nil
    }

    private static func unit(_ vector: SIMD3<Float>) -> SIMD3<Float>? {
        let length = simd_length(vector)
        guard length.isFinite, length > 0.000_001 else { return nil }
        return vector / length
    }

    private static func perpendicular(to direction: SIMD3<Float>, preferring fallback: SIMD3<Float>) -> SIMD3<Float> {
        if let bend = unit(fallback - simd_dot(fallback, direction) * direction) { return bend }
        let axis: SIMD3<Float> = abs(direction.x) < 0.8 ? [1, 0, 0] : [0, 1, 0]
        return simd_normalize(simd_cross(direction, axis))
    }

    private static func adding(_ swing: simd_quatf, to manual: SIMD3<Float>, in worldRotation: simd_quatf) -> SIMD3<Float> {
        let delta = worldRotation.inverse * swing * worldRotation
        let corrected = simd_normalize(workspaceOrientation(manual) * delta)
        let (x, y, z) = simd_float3x3(corrected).columns
        let cosine = hypot(x.x, x.y)
        let pitch = atan2(-x.z, cosine)
        let roll = cosine > 0.000_01 ? atan2(y.z, z.z) : atan2(-z.y, y.y)
        let yaw = cosine > 0.000_01 ? atan2(x.y, x.x) : 0
        return SIMD3(roll, pitch, yaw) * (180 / .pi)
    }
}
