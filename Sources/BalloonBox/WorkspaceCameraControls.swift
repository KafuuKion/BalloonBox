import Foundation
import simd

extension WorkspaceCamera {
    mutating func frame(_ target: SceneObject?, aspectRatio: Float) {
        observationPivot = nil
        guard let target else {
            focus = WorkspaceCamera().focus
            distance = 3.4
            return
        }

        let back = orbitDirection
        let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        let up = simd_cross(back, right)
        let aspect = aspectRatio.isFinite && aspectRatio > 0 ? aspectRatio : 1
        let verticalAngle = Float(verticalFieldOfViewDegrees(aspectRatio: Double(aspect)))
        let verticalSlope = 0.74 * tan(verticalAngle * .pi / 360)
        let horizontalSlope = verticalSlope * aspect
        let horizontal = right / horizontalSlope
        let vertical = up / verticalSlope
        // Fit the rotated box inside the view with room on every edge.
        let frustumSides = [back + horizontal, back - horizontal, back + vertical, back - vertical]
        let fit = frustumSides.map { halfExtent(of: target, along: $0) }.max() ?? 0
        focus = target.position
        distance = max(fit, halfExtent(of: target, along: back) + clearance(for: target))
    }

    mutating func orbit(yawDelta: Float, tiltDelta: Float) {
        let nextYaw = yaw + yawDelta
        let nextTilt = min(1.45, max(-0.45, tilt + tiltDelta))
        guard nextYaw != yaw || nextTilt != tilt else { return }
        if let pivot = observationPivot {
            let turn = Self.orbitOrientation(yaw: nextYaw, tilt: nextTilt) * Self.orbitOrientation(yaw: yaw, tilt: tilt).inverse
            // Rotate the eye and view around the same point to keep it on the same pixel.
            focus = pivot + turn.act(focus - pivot)
        }
        yaw = nextYaw
        tilt = nextTilt
    }

    private static func orbitOrientation(yaw: Float, tilt: Float) -> simd_quatf {
        simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: -tilt, axis: [1, 0, 0])
    }

    mutating func pan(horizontalPoints: Float, verticalPoints: Float, viewportWidth: Float, viewportHeight: Float) {
        guard horizontalPoints.isFinite, verticalPoints.isFinite,
              viewportWidth.isFinite, viewportWidth > 0, viewportHeight.isFinite, viewportHeight > 0,
              distance.isFinite, distance > 0 else { return }
        let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        let up = simd_cross(orbitDirection, right)
        let angle = Float(verticalFieldOfViewDegrees(aspectRatio: Double(viewportWidth) / Double(viewportHeight)))
        let pointsToWorld = 2 * tan(angle * .pi / 360) * (distance / viewportHeight)
        let nextFocus = focus + (right * horizontalPoints + up * verticalPoints) * pointsToWorld
        guard nextFocus.x.isFinite, nextFocus.y.isFinite, nextFocus.z.isFinite else { return }
        focus = nextFocus
    }

    mutating func zoom(logarithmicDelta: Float, target: SceneObject?) {
        guard logarithmicDelta.isFinite else { return }
        let back = orbitDirection
        let pivot = observationPivot.flatMap { point -> (position: SIMD3<Float>, depth: Float)? in
            let depth = distance + simd_dot(focus - point, back)
            guard depth.isFinite, depth > 0 else { return nil }
            return (point, depth)
        }
        // Zoom scales the picked surface's depth by the same ratio as distance.
        var nearest = pivot.map { distance * (Self.clipClearance / $0.depth) } ?? 0.9
        var farthest: Float = 24
        if let target {
            let offset = target.position - focus
            let radius = simd_length(target.size / 2)
            if simd_length(offset) <= radius {
                let boundary = simd_dot(offset, back) + halfExtent(of: target, along: back) + clearance(for: target)
                if let pivot {
                    // The zoom distance ratio also scales the pivot's axial depth.
                    nearest = max(Self.clipClearance, distance + ((boundary - distance) / pivot.depth) * distance)
                } else {
                    nearest = max(Self.clipClearance, boundary)
                }
                farthest = max(farthest, simd_reduce_max(target.size) * 12)
            }
        }
        // A target change or restored pose may lie outside the current limits. Zoom starts at that pose.
        let nextDistance = min(max(farthest, distance), max(min(nearest, distance), distance * exp(logarithmicDelta)))
        guard nextDistance != distance else { return }
        if let pivot {
            // Scale the eye and focus about the same point to keep it on the same pixel.
            focus = pivot.position + (focus - pivot.position) * (nextDistance / distance)
        }
        distance = nextDistance
    }

    private func halfExtent(of object: SceneObject, along direction: SIMD3<Float>) -> Float {
        simd_dot(simd_abs(object.orientation.inverse.act(direction)), object.size / 2)
    }

    private func clearance(for object: SceneObject) -> Float {
        max(Self.clipClearance, 0.04 * simd_reduce_max(object.size))
    }

    private static let clipClearance = 2 * Float(PhotoCameraGeometry.nearDepth)
}
