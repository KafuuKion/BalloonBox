import Foundation
import simd

struct VRMLookAt: Sendable {
    enum Kind: Sendable { case bone, expression }
    enum Override: String, Decodable, Sendable { case none, block, blend }

    enum Direction: String, CaseIterable {
        case left = "lookLeft", right = "lookRight", up = "lookUp", down = "lookDown"

        init?(legacyName: String) {
            guard let match = Self.allCases.first(where: { $0.rawValue.lowercased() == legacyName.lowercased() }) else { return nil }
            self = match
        }
    }

    struct Range: Sendable {
        let input: Float
        let output: Float
        var curve: [Float]? = nil

        func map(_ angle: Float) -> Float {
            let magnitude = abs(angle)
            let normalized: Float
            if input > 0 { normalized = min(1, magnitude / input) }
            else { normalized = magnitude == 0 ? 0 : 1 }
            return (curve.map { evaluate($0, at: normalized) } ?? normalized) * output
        }

        private func evaluate(_ keys: [Float], at argument: Float) -> Float {
            // UniVRM 0.x serializes Unity AnimationCurve keys as time, value, incoming and outgoing tangent.
            if argument <= keys[0] { return keys[1] }
            for b in stride(from: 4, to: keys.count, by: 4) {
                guard argument <= keys[b] else { continue }
                let a = b - 4
                let span = keys[b] - keys[a]
                let t = (argument - keys[a]) / span
                let t2 = t * t
                let t3 = t2 * t
                return (2 * t3 - 3 * t2 + 1) * keys[a + 1] + (t3 - 2 * t2 + t) * span * keys[a + 3]
                    + (-2 * t3 + 3 * t2) * keys[b + 1] + (t3 - t2) * span * keys[b + 2]
            }
            return keys[keys.count - 3]
        }
    }

    let kind: Kind
    let offset: SIMD3<Float>
    let inner: Range
    let outer: Range
    let up: Range
    let down: Range

    func angles(to target: SIMD3<Float>, head: simd_float4x4, restHead: simd_float4x4,
                version: VRMDocument.Version) -> SIMD2<Float>? {
        guard let restRotation = Self.rotation(of: restHead) else { return nil }
        var space = head
        space.columns.3 = head * SIMD4(offset.x, offset.y, offset.z, 1)
        space *= simd_float4x4(restRotation.inverse)
        let direction = space.inverse * SIMD4(target.x, target.y, target.z, 1)
        guard direction.x.isFinite, direction.y.isFinite, direction.z.isFinite,
              direction.x != 0 || direction.y != 0 || direction.z != 0 else { return nil }
        let degrees: Float = 180 / .pi
        // Legacy UniVRM folds targets behind the head into its forward hemisphere.
        let forward = version == .modern ? direction.z : abs(direction.z)
        let yaw = atan2(direction.x, forward) * degrees
        let pitch = atan2(-direction.y, hypot(direction.x, direction.z)) * degrees
        return [yaw, pitch]
    }

    func eyeRotation(_ angles: SIMD2<Float>, left: Bool, restEye: simd_float4x4) -> simd_quatf? {
        guard let restRotation = Self.rotation(of: restEye) else { return nil }
        let leftward = angles.x > 0
        let horizontal = leftward == left ? outer : inner
        let vertical = angles.y > 0 ? down : up
        let radians: Float = .pi / 180
        let yaw = (leftward ? 1 : -1) * horizontal.map(angles.x) * radians
        let pitch = (angles.y > 0 ? 1 : -1) * vertical.map(angles.y) * radians
        guard yaw.isFinite, pitch.isFinite else { return nil }
        let rotation = simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: pitch, axis: [1, 0, 0])
        return restRotation.inverse * rotation * restRotation
    }

    func expressionWeights(_ angles: SIMD2<Float>) -> [Direction: Float] {
        let horizontal = outer.map(angles.x)
        let vertical = (angles.y > 0 ? down : up).map(angles.y)
        return [angles.x > 0 ? .left : .right: min(1, max(0, horizontal)),
                angles.y > 0 ? .down : .up: min(1, max(0, vertical))]
    }

    private static func rotation(of matrix: simd_float4x4) -> simd_quatf? {
        let x = SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z)
        let y = SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z)
        let first = simd_normalize(x)
        let third = simd_normalize(simd_cross(first, y))
        let second = simd_cross(third, first)
        guard first.indices.allSatisfy({ first[$0].isFinite && second[$0].isFinite && third[$0].isFinite }) else { return nil }
        return simd_quatf(simd_float3x3(columns: (first, second, third)))
    }
}
