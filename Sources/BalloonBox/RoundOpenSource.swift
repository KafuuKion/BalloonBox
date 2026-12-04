import CryptoKit
import Foundation
import simd

/// The four approved untied (OPEN) Round v11 endpoints from the 2026-12-04 physics handoff, read
/// from their midsurface files. Each is a ring grid: rings of 256 points from the material rim
/// (ring 0) up to a single pole. Rings 0...48 are the rolled lip, identical in all four; the
/// membrane starts at ring 48. Coordinates are metres with the mouth (rim centre) at the origin,
/// in the handoff's axes: X lateral, Y depth, Z height.
struct RoundOpenSource: Sendable {
    enum Endpoint: String, CaseIterable, Sendable {
        case deflated, puffed, normal, max
    }

    struct Shape: Sendable {
        /// Rings of `RoundOpenSource.ringPoints` points ordered by azimuth, rim first.
        let rings: [[SIMD3<Double>]]
        let pole: SIMD3<Double>
    }

    enum LoadError: LocalizedError {
        case missing(String), unexpected(String)

        var errorDescription: String? {
            switch self {
            case .missing(let name): "所选文件中没有找到 \(name)。请选择 Round v11 解开态交接包（zip 或解压后的文件夹）。"
            case .unexpected(let detail): "Round v11 解开态的网格结构与交接包不符：\(detail)。"
            }
        }
    }

    static let ringPoints = 256
    /// Ring 48 is where the rolled lip ends and the membrane begins.
    static let attachmentRing = 48

    let shapes: [Endpoint: Shape]
    /// SHA-256 over the four midsurface files, in endpoint order.
    let fingerprint: String

    static func fileName(_ endpoint: Endpoint) -> String { "round-\(endpoint.rawValue)-untied-v11-midsurface.npz" }

    /// Reads a handoff zip, or a folder holding the midsurface files directly or under `authored/round-structure`.
    static func load(from url: URL) throws -> RoundOpenSource {
        var files: [Endpoint: Data] = [:]
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            for endpoint in Endpoint.allCases {
                let name = fileName(endpoint)
                let candidates = [url.appending(path: name), url.appending(path: "authored/round-structure/\(name)")]
                guard let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                    throw LoadError.missing(name)
                }
                files[endpoint] = try Data(contentsOf: found)
            }
        } else {
            let archive = try ZipArchiveReader(contentsOf: url)
            for endpoint in Endpoint.allCases {
                let name = fileName(endpoint)
                guard let entry = archive.entries.first(where: { $0.name == name || $0.name.hasSuffix("/" + name) }) else {
                    throw LoadError.missing(name)
                }
                files[endpoint] = try archive.contents(of: entry)
            }
        }
        var hasher = SHA256()
        var shapes: [Endpoint: Shape] = [:]
        for endpoint in Endpoint.allCases {
            let data = files[endpoint]!
            hasher.update(data: data)
            shapes[endpoint] = try shape(npz: data, name: fileName(endpoint))
        }
        let roll = shapes[.puffed]!.rings.prefix(attachmentRing + 1).map(meanRadiusAndHeight)
        for endpoint in Endpoint.allCases {
            let rings = shapes[endpoint]!.rings
            guard rings.count > attachmentRing + 8 else { throw LoadError.unexpected("\(endpoint.rawValue) 的环数过少") }
            for (a, ring) in zip(roll, rings.prefix(attachmentRing + 1)) where simd_distance(a, meanRadiusAndHeight(ring)) > 2e-6 {
                throw LoadError.unexpected("\(endpoint.rawValue) 的卷边与 puffed 不同")
            }
        }
        return RoundOpenSource(shapes: shapes,
                               fingerprint: hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// A ring's mean distance from the axis and mean height: its meridian point when the ring is round.
    static func meanRadiusAndHeight(_ ring: [SIMD3<Double>]) -> SIMD2<Double> {
        let r = ring.reduce(0.0) { $0 + simd_length(SIMD2($1.x, $1.y)) } / Double(ring.count)
        let z = ring.reduce(0.0) { $0 + $1.z } / Double(ring.count)
        return SIMD2(r, z)
    }

    private static func shape(npz: Data, name: String) throws -> Shape {
        let archive = try ZipArchiveReader(data: npz)
        func array(_ key: String) throws -> NumPyArray {
            guard let entry = archive.entry(named: key + ".npy") else { throw LoadError.missing("\(name) 的 \(key)") }
            return try NumPyArray(npy: archive.contents(of: entry), name: key)
        }
        let positionArray = try array("positions_m")
        let faceArray = try array("faces_flat")
        let offsetArray = try array("face_offsets")
        let rimArray = try array("rim_ids")
        guard let flat = positionArray.doubles, positionArray.shape.count == 2, positionArray.shape[1] == 3,
              let faces = faceArray.integers, let offsets = offsetArray.integers, let rim = rimArray.integers,
              rim.count == ringPoints else {
            throw LoadError.unexpected("\(name) 的数组格式")
        }
        let count = positionArray.shape[0]
        var points = (0..<count).map { SIMD3(flat[3 * $0], flat[3 * $0 + 1], flat[3 * $0 + 2]) }
        guard rim.allSatisfy({ $0 >= 0 && $0 < count }) else { throw LoadError.unexpected("\(name) 的口沿索引") }
        let mouth = rim.reduce(SIMD3<Double>.zero) { $0 + points[$1] } / Double(rim.count)
        for i in points.indices { points[i] -= mouth }

        var neighbours = [[Int]](repeating: [], count: count)
        for f in 0..<(offsets.count - 1) {
            let corners = Array(faces[offsets[f]..<offsets[f + 1]])
            for (k, a) in corners.enumerated() {
                let b = corners[(k + 1) % corners.count]
                guard a >= 0, a < count, b >= 0, b < count else { throw LoadError.unexpected("\(name) 的面索引") }
                neighbours[a].append(b)
                neighbours[b].append(a)
            }
        }
        var level = [Int](repeating: -1, count: count)
        var frontier = rim
        for i in rim { level[i] = 0 }
        var levels: [[Int]] = [rim]
        while !frontier.isEmpty {
            var next: [Int] = []
            for i in frontier {
                for j in neighbours[i] where level[j] < 0 {
                    level[j] = levels.count
                    next.append(j)
                }
            }
            if !next.isEmpty { levels.append(next) }
            frontier = next
        }
        guard level.allSatisfy({ $0 >= 0 }), levels.last?.count == 1,
              levels.dropLast().allSatisfy({ $0.count == ringPoints }) else {
            throw LoadError.unexpected("\(name) 不是逐环 256 点的网格")
        }
        let rings = levels.dropLast().map { ring in
            ring.map { points[$0] }.sorted { atan2($0.y, $0.x) < atan2($1.y, $1.x) }
        }
        return Shape(rings: Array(rings), pole: points[levels.last![0]])
    }
}
