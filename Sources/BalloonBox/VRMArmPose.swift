import Foundation
import simd

enum VRMArmPose {
    enum Side: String, CaseIterable { case left, right }

    struct Joint {
        let position: SIMD3<Float>
        let rotation: simd_quatf
        let manualAngles: SIMD3<Float>
    }

    struct Chain {
        let shoulder: Joint
        let elbow: Joint
        let wrist: SIMD3<Float>

        func solve(toward target: SIMD3<Float>, fallbackBend: SIMD3<Float>) -> Solution? {
            let upper = elbow.position - shoulder.position
            let lower = wrist - elbow.position
            let upperLength = simd_length(upper)
            let lowerLength = simd_length(lower)
            let oldReach = wrist - shoulder.position
            let wanted = target - shoulder.position
            let wantedLength = simd_length(wanted)
            guard upperLength.isFinite, lowerLength.isFinite, upperLength > 0.0001, lowerLength > 0.0001,
                  wantedLength.isFinite, let originalDirection = unit(oldReach) ?? unit(upper) else { return nil }
            if simd_distance(target, wrist) < 0.000_01 {
                return Solution(elbow: elbow.position, wrist: wrist, upperAngles: shoulder.manualAngles,
                                lowerAngles: elbow.manualAngles, isClamped: false)
            }

            let direction = unit(wanted) ?? originalDirection
            let distance = min(upperLength + lowerLength, max(abs(upperLength - lowerLength), wantedLength, 0.0001))
            let along = (upperLength * upperLength - lowerLength * lowerLength + distance * distance) / (2 * distance)
            let height = sqrt(max(0, upperLength * upperLength - along * along))
            let sourceBend = upper - simd_dot(upper, originalDirection) * originalDirection
            let rotatedBend = simd_quatf(from: originalDirection, to: direction).act(sourceBend)
            let side = unit(rotatedBend) ?? perpendicular(to: direction, preferring: fallbackBend)
            let newUpper = along * direction + height * side
            let newLower = distance * direction - newUpper
            guard let first = unit(upper), let second = unit(lower),
                  let nextFirst = unit(newUpper), let nextSecond = unit(newLower) else { return nil }

            let upperSwing = simd_quatf(from: first, to: nextFirst)
            let lowerSwing = simd_quatf(from: upperSwing.act(second), to: nextSecond)
            // Apply shortest world swings to the current joint axes, preserving their existing twist.
            let upperManual = adding(upperSwing, to: shoulder.manualAngles, in: shoulder.rotation)
            let lowerManual = adding(lowerSwing, to: elbow.manualAngles, in: upperSwing * elbow.rotation)
            return Solution(elbow: shoulder.position + newUpper, wrist: shoulder.position + distance * direction,
                            upperAngles: upperManual, lowerAngles: lowerManual,
                            isClamped: abs(distance - wantedLength) > 0.000_01)
        }
    }

    struct Snapshot {
        let subjectID: UUID
        let revision: UUID
        let side: Side
        let chain: Chain
    }

    struct Solution {
        let elbow: SIMD3<Float>
        let wrist: SIMD3<Float>
        let upperAngles: SIMD3<Float>
        let lowerAngles: SIMD3<Float>
        let isClamped: Bool
    }

    struct Drag {
        let snapshot: Snapshot
        private let camera: PhotoCameraGeometry
        private let sample: SIMD2<Double>
        private let depth: Double

        init?(snapshot: Snapshot, camera: PhotoCameraGeometry) {
            let viewed = camera.viewPoint(SIMD3<Double>(snapshot.chain.wrist) - camera.eye)
            guard viewed.z > PhotoCameraGeometry.nearDepth else { return nil }
            let sample = camera.project(viewed)
            guard sample.x.isFinite, sample.y.isFinite else { return nil }
            self.snapshot = snapshot
            self.camera = camera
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
            return snapshot.chain.solve(toward: target, fallbackBend: SIMD3<Float>(-camera.up))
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
