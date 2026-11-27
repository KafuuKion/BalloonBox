import CryptoKit
import Foundation

/// Exact authored Round Normal H lobe inputs, not measured optical constants.
/// Source handoff ZIP SHA-256 109cc1684d4735527b98531f31615fe71feccdaac949fdfbe27340c402a3b30a.
/// Only the roll colour direction has user approval. Never change imported geometry or the neutral default.
enum RoundNormalH {
    enum Role: UInt8 {
        case body = 0, innerControl = 1, roll = 2
    }

    struct Lobes {
        let through: Double
        let tint: SIMD3<Double>
        let diffuse: Double
        let diffuseRGB: SIMD3<Double>
        let diffuseRoughness: Double
        let gloss: Double
        let glossRGB: SIMD3<Double>
        let glossRoughness: Double

        var transmittedRGB: SIMD3<Double> { through * tint }
    }

    static let carrierSHA256 = "c66bedd4704309b4945ca3fb562dbf721a7301fb00c8a68aa6e8b7a441f77836"
    static let eta = 1.46
    private static let vertexCount = 396_290
    private static let faceCount = 792_576
    private static let half: UInt32 = 198_145
    private static let rollStart: UInt32 = 185_857
    private static let orderedIndicesSHA256 = "4db694d8df51ec8a4725175246ac292c33f0216f9aaee2939db0d321472b8da6"
    private static let rolesSHA256 = "6279a598ff4071674a3f3deb810a9c5acd73e9aa8dfa72020c23db7f710d8a8c"
    private static let one = SIMD3<Double>(repeating: 1)

    private static func hex(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Geometry identity shared with static sculpt. Material choice is not part
    /// of this check: a split/reindexed mesh is not the authorized carrier.
    static func matchesCarrierTopology(sourceSHA256: String?, indices: [UInt32], positions: Int,
                                       normals: Int?, reversesWinding: Bool) -> Bool {
        sourceSHA256 == carrierSHA256 && positions == vertexCount && normals == vertexCount &&
            !reversesWinding && indices.count == 3 * faceCount &&
            indices.withUnsafeBytes { hex(SHA256.hash(data: $0)) } == orderedIndicesSHA256
    }

    static func attach(sourceSHA256: String?, indices: [UInt32], positions: Int, normals: Int?, reversesWinding: Bool) -> Data? {
        guard matchesCarrierTopology(sourceSHA256: sourceSHA256, indices: indices, positions: positions,
                                     normals: normals, reversesWinding: reversesWinding) else { return nil }
        var roles = Data(capacity: faceCount)
        var counts = [0, 0, 0]
        for i in stride(from: 0, to: indices.count, by: 3) {
            let (a, b, c) = (indices[i], indices[i + 1], indices[i + 2])
            let isRoll = min(a % half, b % half, c % half) >= rollStart
            let role: Role = isRoll ? .roll : min(a, b, c) >= half ? .innerControl : .body
            roles.append(role.rawValue)
            counts[Int(role.rawValue)] += 1
        }
        guard counts == [371_968, 371_968, 48_640], hex(SHA256.hash(data: roles)) == rolesSHA256 else { return nil }
        return roles
    }

    static func role(in roles: Data, at face: Int) -> Role? {
        guard roles.indices.contains(face) else { return nil }
        return Role(rawValue: roles[face])
    }

    /// Original H per-encounter straight transmission, diffuse and gloss coefficients.
    static func lobes(cosine: Double, role: Role) -> Lobes {
        if role == .innerControl {
            return Lobes(through: 1, tint: one, diffuse: 0, diffuseRGB: .zero, diffuseRoughness: 0,
                         gloss: 0, glossRGB: .zero, glossRoughness: 0)
        }
        let c = min(1, abs(cosine))
        let ct = sqrt(max(0, 1 - (1 - c * c) / (eta * eta)))
        let s = (c - eta * ct) / (c + eta * ct)
        let p = (eta * c - ct) / (eta * c + ct)
        let f = 0.5 * (s * s + p * p)
        let r = 2 * f / (1 + f)
        let roll = role == .roll
        let loss = 1 / ct - 1
        let diffuseMix = roll ? 0.9850000143051147 : 1 - exp(-8 * loss * loss)
        let tint = roll ? SIMD3(1.0, 0.4000000059604645, 0.5799999833106995)
            : SIMD3(1.0, 0.5899999737739563, 0.7699999809265137)
        let diffuse = roll ? SIMD3(0.6200000047683716, 0.04500000178813934, 0.1899999976158142)
            : SIMD3(0.6299999952316284, 0.27000001072883606, 0.4000000059604645)
        return Lobes(through: (1 - r) * (1 - diffuseMix), tint: tint, diffuse: (1 - r) * diffuseMix,
                     diffuseRGB: diffuse, diffuseRoughness: 0.2199999988079071,
                     gloss: r, glossRGB: one, glossRoughness: roll ? 0.14000000059604645 : 0.10400000214576721)
    }
}
