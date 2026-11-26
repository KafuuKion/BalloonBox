import Foundation
import simd

enum VRMHandPose {
    enum Side: String, CaseIterable, Identifiable {
        case left, right

        var id: Self { self }
        var label: String { self == .left ? "左手" : "右手" }
        var wrist: String { rawValue + "Hand" }
    }

    enum Gesture: String, CaseIterable, Identifiable {
        case rest, open, fist, peace

        var id: Self { self }
        var label: String {
            switch self {
            case .rest: "恢复手指"
            case .open: "张开手掌"
            case .fist: "握拳"
            case .peace: "剪刀手"
            }
        }
    }

    struct Joint {
        let position: SIMD3<Float>
        let tip: SIMD3<Float>?
        let restRotation: simd_quatf
        let motion: simd_quatf?
    }

    private enum Finger: String, CaseIterable {
        case index = "Index", middle = "Middle", ring = "Ring", little = "Little", thumb = "Thumb"

        func names(on side: Side, legacy: Bool) -> [String] {
            let sections: [String]
            switch (self, legacy) {
            case (.thumb, true): sections = ["Proximal", "Intermediate", "Distal"]
            case (.thumb, false): sections = ["Metacarpal", "Proximal", "Distal"]
            default: sections = ["Proximal", "Intermediate", "Distal"]
            }
            return sections.map { side.rawValue + rawValue + $0 }
        }

        func bends(for gesture: Gesture) -> [Float] {
            switch (gesture, self) {
            case (.rest, _): [0, 0, 0]
            case (.open, .thumb): [-12, -5, 0]
            case (.open, _): [-3, 4, 2]
            case (.fist, .thumb): [27, 34, 22]
            case (.fist, _): [66, 86, 48]
            case (.peace, .thumb): [32, 37, 26]
            case (.peace, .index), (.peace, .middle): [3, 3, 2]
            case (.peace, _): [70, 87, 48]
            }
        }

        func spread(for gesture: Gesture) -> Float {
            switch (gesture, self) {
            case (.open, .index), (.peace, .index): 12
            case (.open, .middle): 4
            case (.peace, .middle): -5
            case (.open, .ring): -4
            case (.open, .little): -14
            default: 0
            }
        }
    }

    static func fingerBones(on side: Side, legacy: Bool) -> [String] {
        Finger.allCases.flatMap { $0.names(on: side, legacy: legacy) }
    }

    static func supports(_ side: Side, bones: [String]) -> Bool {
        let available = Set(bones)
        let required = Finger.allCases.filter { $0 != .thumb }.flatMap { $0.names(on: side, legacy: false) }
        return available.contains(side.wrist) && required.allSatisfy(available.contains)
    }

    static func angles(for gesture: Gesture, side: Side, strength: Float, legacy: Bool,
                       joints: [String: Joint]) -> [String: SIMD3<Float>] {
        guard let wrist = joints[side.wrist]?.position,
              let index = joints[side.rawValue + "IndexProximal"]?.position,
              let middle = joints[side.rawValue + "MiddleProximal"]?.position,
              let ring = joints[side.rawValue + "RingProximal"]?.position,
              let little = joints[side.rawValue + "LittleProximal"]?.position,
              let forward = unit((index + middle + ring + little) / 4 - wrist),
              let across = unit(index - little - simd_dot(index - little, forward) * forward),
              let palm = unit(side == .left ? simd_cross(forward, across) : simd_cross(across, forward)) else { return [:] }

        let identity = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        var result: [String: SIMD3<Float>] = [:]
        for finger in Finger.allCases {
            let names = finger.names(on: side, legacy: legacy)
            let curls = finger.bends(for: gesture)
            let bendToward = finger == .thumb ? palm - across * 1.25 : palm
            for (offset, name) in names.enumerated() {
                guard let joint = joints[name] else { continue }
                let next = offset + 1 < names.count ? joints[names[offset + 1]]?.position : joint.tip
                let previous = offset > 0 ? joints[names[offset - 1]]?.position : nil
                let segment = next.flatMap { unit($0 - joint.position) } ?? previous.flatMap { unit(joint.position - $0) }
                guard let segment, let curlAxis = unit(simd_cross(segment, bendToward)) else { continue }
                let toLocal = joint.restRotation.inverse
                let curl = simd_quatf(angle: curls[offset] * (.pi / 180), axis: toLocal.act(curlAxis))
                var formed = curl
                let spread = offset == 0 ? finger.spread(for: gesture) : 0
                if spread != 0 {
                    let sign: Float = simd_dot(simd_cross(palm, segment), across) >= 0 ? 1 : -1
                    let fan = simd_quatf(angle: spread * sign * (.pi / 180), axis: toLocal.act(palm))
                    formed = fan * curl
                }
                let underlying = joint.motion ?? identity
                // Bake the correction at the selected frame into the same angles as manual editing.
                let target = simd_slerp(underlying, formed, strength)
                result[name] = eulerDegrees(simd_normalize(underlying.inverse * target))
            }
        }
        return result
    }

    private static func unit(_ vector: SIMD3<Float>) -> SIMD3<Float>? {
        let length = simd_length(vector)
        guard length.isFinite, length > 0.000_001 else { return nil }
        return vector / length
    }

    private static func eulerDegrees(_ rotation: simd_quatf) -> SIMD3<Float> {
        // Invert workspaceOrientation's Z-Y-X order, including the two pitch poles.
        let (x, y, z) = simd_float3x3(rotation).columns
        let cosPitch = hypot(x.x, x.y)
        let pitch = atan2(-x.z, cosPitch)
        let roll = cosPitch > 0.000_01 ? atan2(y.z, z.z) : atan2(-z.y, y.y)
        let yaw = cosPitch > 0.000_01 ? atan2(x.y, x.x) : 0
        return SIMD3(roll, pitch, yaw) * (180 / .pi)
    }
}
