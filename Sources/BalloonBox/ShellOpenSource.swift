import CryptoKit
import Foundation
import Synchronization
import simd

/// The four untied (OPEN) endpoints of a mesh-based balloon handoff from the 2026-12-04 physics
/// supplements: Donut D20 v5 and Treble. Unlike Round v11 these are plain oriented triangle
/// meshes, one per state, each with its own topology. Coordinates are metres in the handoff's
/// axes: X lateral, Y depth, Z height.
///
/// Every state is translated so its mouth sits at the origin: the bead (the rolled lip, the same in
/// every state of both families) has a flat lowest ring, and that ring's centre goes onto the z axis
/// with the bead bottom at z = 0. The mouth axis is then +z. For Treble this is the mouth the handoff
/// asks to be identified from the double wall; its Normal file records the same point as
/// `mouth_origin_m` (−71.64 mm, 0, 0), and D, P and MAX record none. Donut's mouth already lay on the axis.
struct ShellOpenSource: Sendable {
    enum Family: String, CaseIterable, Sendable {
        case donut, treble
    }

    /// deflated, puffed, normal, max ↔ the handoff's D, P, N, MAX.
    typealias Endpoint = RoundOpenSource.Endpoint

    struct Shape: Sendable {
        let vertices: [SIMD3<Double>]
        /// Oriented triangles indexing `vertices`.
        let triangles: [SIMD3<Int32>]
    }

    enum LoadError: LocalizedError {
        case missing(String), unexpected(String)

        var errorDescription: String? {
            switch self {
            case .missing(let name): "所选文件中没有找到 \(name)。请选择 Donut 或 Treble 解开态物理补充包（zip 或解压后的文件夹）。"
            case .unexpected(let detail): "解开态网格与交接包不符：\(detail)。"
            }
        }
    }

    /// Upper bound on triangles per state, well above the handoffs and far below `Int32` indices.
    static let triangleLimit = 1 << 22

    let family: Family
    let shapes: [Endpoint: Shape]
    /// SHA-256 over the four npz files' bytes, in D, P, N, MAX order.
    let fingerprint: String

    /// The handoff's state label for an endpoint.
    static func stateName(_ endpoint: Endpoint) -> String {
        switch endpoint {
        case .deflated: "D"
        case .puffed: "P"
        case .normal: "N"
        case .max: "MAX"
        }
    }

    /// The path of an endpoint's npz relative to the handoff root.
    static func relativePath(_ family: Family, _ endpoint: Endpoint) -> String {
        switch family {
        case .donut: "models/\(stateName(endpoint))-candidate-D20-normalized-v5.npz"
        case .treble: "\(stateName(endpoint))/approved.npz"
        }
    }

    /// Whether an archive or folder path is the endpoint's file. Donut files are matched by name,
    /// so the `models` folder itself can be chosen; Treble needs its state folder.
    private static func matches(_ path: String, _ family: Family, _ endpoint: Endpoint) -> Bool {
        let key = family == .donut ? String(relativePath(family, endpoint).dropFirst("models/".count))
                                   : relativePath(family, endpoint)
        return path == key || path.hasSuffix("/" + key)
    }

    /// Reads a supplement zip, or a folder holding the same relative paths at any depth.
    static func load(from url: URL) throws -> ShellOpenSource {
        let paths: [String]
        let read: (String) throws -> Data
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            let root = url.standardizedFileURL
            let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
            paths = (enumerator?.compactMap { ($0 as? URL)?.standardizedFileURL.path } ?? [])
                .filter { $0.hasSuffix(".npz") && $0.hasPrefix(base) }
                .map { String($0.dropFirst(base.count)) }
                .sorted()
            read = { try Data(contentsOf: root.appending(path: $0), options: .mappedIfSafe) }
        } else {
            let archive = try ZipArchiveReader(contentsOf: url)
            paths = archive.entries.map(\.name)
            read = { name in try archive.contents(of: archive.entries.first { $0.name == name }!) }
        }

        let counts = Family.allCases.map { family in
            Endpoint.allCases.filter { endpoint in paths.contains { matches($0, family, endpoint) } }.count
        }
        guard let best = counts.indices.max(by: { counts[$0] < counts[$1] }), counts[best] > 0 else {
            throw LoadError.missing("Donut 或 Treble 的 D/P/N/MAX 网格")
        }
        let family = Family.allCases[best]

        var files: [Data] = []
        var hasher = SHA256()
        for endpoint in Endpoint.allCases {
            guard let path = paths.first(where: { matches($0, family, endpoint) }) else {
                throw LoadError.missing(relativePath(family, endpoint))
            }
            let data = try read(path)
            hasher.update(data: data)
            files.append(data)
        }

        // Each state decodes independently; P and N dominate, so four workers roughly halve the wait.
        let npzFiles = files
        let results = Mutex<[Result<Shape, any Error>?]>(Array(repeating: nil, count: files.count))
        DispatchQueue.concurrentPerform(iterations: npzFiles.count) { k in
            let endpoint = Endpoint.allCases[k]
            let result = Result {
                try shape(npz: npzFiles[k], name: relativePath(family, endpoint))
            }
            results.withLock { $0[k] = result }
        }
        var shapes: [Endpoint: Shape] = [:]
        for (k, result) in results.withLock({ $0 }).enumerated() {
            shapes[Endpoint.allCases[k]] = try result!.get()
        }
        return ShellOpenSource(family: family, shapes: shapes,
                               fingerprint: hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private static func shape(npz: Data, name: String) throws -> Shape {
        let archive = try ZipArchiveReader(data: npz)
        func array(_ key: String) throws -> NumPyArray {
            guard let entry = archive.entry(named: key + ".npy") else { throw LoadError.missing("\(name) 的 \(key)") }
            return try NumPyArray(npy: archive.contents(of: entry), name: key)
        }

        let vertices: [SIMD3<Double>]
        do {
            let vertexArray = try array("vertices")
            guard let flat = vertexArray.doubles, vertexArray.shape.count == 2, vertexArray.shape[1] == 3 else {
                throw LoadError.unexpected("\(name) 的 vertices 不是 N×3 的 float64")
            }
            let count = vertexArray.shape[0]
            guard count > 0, count <= Int(Int32.max) else { throw LoadError.unexpected("\(name) 的顶点数 \(count)") }
            // The mouth: the centre of the bead's lowest ring, the vertices within 0.3 mm of the lowest point.
            let bottom = stride(from: 2, to: flat.count, by: 3).reduce(Double.infinity) { min($0, flat[$1]) }
            var ring = SIMD2<Double>.zero, ringCount = 0.0
            for i in 0..<count where flat[3 * i + 2] < bottom + 0.3e-3 {
                ring += SIMD2(flat[3 * i], flat[3 * i + 1])
                ringCount += 1
            }
            let mouth = SIMD3(ring.x / ringCount, ring.y / ringCount, bottom)
            guard mouth.x.isFinite, mouth.y.isFinite, mouth.z.isFinite else { throw LoadError.unexpected("\(name) 的坐标不是有限数") }
            vertices = [SIMD3<Double>](unsafeUninitializedCapacity: count) { buffer, initialized in
                for i in 0..<count {
                    buffer[i] = SIMD3(flat[3 * i], flat[3 * i + 1], flat[3 * i + 2]) - mouth
                }
                initialized = count
            }
        }

        let faceArray = try array("faces")
        guard let flat = faceArray.integers, faceArray.shape.count == 2, faceArray.shape[1] == 3 else {
            throw LoadError.unexpected("\(name) 的 faces 不是 M×3 的整数数组")
        }
        let count = faceArray.shape[0]
        guard count > 0, count < triangleLimit else { throw LoadError.unexpected("\(name) 的三角形数 \(count)") }
        let limit = vertices.count
        guard flat.allSatisfy({ $0 >= 0 && $0 < limit }) else { throw LoadError.unexpected("\(name) 的面索引越界") }
        let triangles = [SIMD3<Int32>](unsafeUninitializedCapacity: count) { buffer, initialized in
            for i in 0..<count {
                buffer[i] = SIMD3(Int32(flat[3 * i]), Int32(flat[3 * i + 1]), Int32(flat[3 * i + 2]))
            }
            initialized = count
        }
        return Shape(vertices: vertices, triangles: triangles)
    }
}
