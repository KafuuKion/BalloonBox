import Foundation
import simd

/// A user-registered portion of a real horizontal surface in the fixed photo.
struct PhotoShadowReceiver: Equatable, Sendable {
    let lower: SIMD2<Double>
    let upper: SIMD2<Double>
    let height: Double

    init?(first: SIMD2<Double>, second: SIMD2<Double>, height: Double) {
        guard height.isFinite, first.indices.allSatisfy({ (0...1).contains(first[$0]) && (0...1).contains(second[$0]) }) else {
            return nil
        }
        lower = simd_min(first, second)
        upper = simd_max(first, second)
        guard lower.x < upper.x, lower.y < upper.y else { return nil }
        self.height = height
    }

    func contains(_ sample: SIMD2<Double>) -> Bool {
        sample.x >= lower.x && sample.x < upper.x && sample.y >= lower.y && sample.y < upper.y
    }

    func distance(from eye: SIMD3<Double>, along direction: SIMD3<Double>) -> Double? {
        guard eye.y > height, direction.y < 0 else { return nil }
        let distance = (height - eye.y) / direction.y
        return distance.isFinite && distance > 0 ? distance : nil
    }

    func groundPoint(at sample: SIMD2<Double>, camera: PhotoCameraGeometry) -> SIMD3<Double>? {
        guard contains(sample) else { return nil }
        let direction = camera.direction(for: sample * camera.dimensions)
        guard let distance = distance(from: camera.eye, along: direction),
              distance * simd_dot(direction, camera.forward) > PhotoCameraGeometry.nearDepth else { return nil }
        return camera.eye + distance * direction
    }

    func isVisible(from camera: PhotoCameraGeometry) -> Bool {
        for x in [lower.x, upper.x] {
            for y in [lower.y, upper.y] {
                let direction = camera.direction(for: SIMD2(x, y) * camera.dimensions)
                guard let distance = distance(from: camera.eye, along: direction),
                      distance * simd_dot(direction, camera.forward) > PhotoCameraGeometry.nearDepth else { return false }
            }
        }
        return true
    }
}
