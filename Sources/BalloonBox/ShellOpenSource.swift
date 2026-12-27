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
        case round, donut, treble, notes, bunny, rabbitCookie, heart

        var displayName: String {
            switch self {
            case .round: "Round"
            case .donut: "Donut"
            case .treble: "Treble"
            case .notes: "Notes"
            case .bunny: "Bunny"
            case .rabbitCookie: "Rabbit-cookie"
            case .heart: "Heart"
            }
        }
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
            case .missing(let name): "所选文件中没有找到 \(name)。请选择四态充放气交接包（zip 或解压后的文件夹）。"
            case .unexpected(let detail): "解开态网格与交接包不符：\(detail)。"
            }
        }
    }

    /// Upper bound on triangles per state, well above the 7-family GLB handoffs and far below `Int32` indices.
    static let triangleLimit = 1 << 23

    let family: Family
    let shapes: [Endpoint: Shape]
    /// SHA-256 over the four source files' bytes, in D, P, N, MAX order.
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
        default: "\(family.rawValue)-\(stateName(endpoint)).glb"
        }
    }

    /// Reads a supplement zip, or a folder holding the same relative paths at any depth.
    static func load(from url: URL) throws -> ShellOpenSource {
        try decode(OpenBalloonPackage.load(from: url))
    }

    static func decode(_ package: OpenBalloonPackage, cancellation: OpenBalloonFitCancellation? = nil) throws -> ShellOpenSource {
        let family = package.family.shellFamily
        if package.format == .npz && package.family == .round {
            throw LoadError.missing("三维网格形式的 D/P/N/MAX 交接包")
        }
        try Task.checkCancellation()
        // Each state decodes independently; P and N dominate, so four workers roughly halve the wait.
        let payloadFiles = Endpoint.allCases.map { package.files[$0]! }
        let format = package.format
        let results = Mutex<[Result<Shape, any Error>?]>(Array(repeating: nil, count: payloadFiles.count))
        DiagnosticParallel.perform(iterations: payloadFiles.count) { k in
            let endpoint = Endpoint.allCases[k]
            let result = Result {
                switch format {
                case .npz:
                    return try shape(npz: payloadFiles[k], name: relativePath(family, endpoint), cancellation: cancellation)
                case .glb:
                    return try shape(glb: payloadFiles[k], name: "\(family.displayName) \(stateName(endpoint))", cancellation: cancellation)
                }
            }
            results.withLock { $0[k] = result }
        }
        try Task.checkCancellation()
        var shapes: [Endpoint: Shape] = [:]
        for (k, result) in results.withLock({ $0 }).enumerated() {
            shapes[Endpoint.allCases[k]] = try result!.get()
        }
        return ShellOpenSource(family: family, shapes: shapes, fingerprint: package.fingerprint)
    }

    private struct ExactVertexKey: Hashable {
        let x: UInt64, y: UInt64, z: UInt64
    }

    /// Decodes a standard glTF 2.0 Y-up GLB mesh into handoff Z-up axes `(x, -z, y)`, welds ONLY
    /// bitwise-identical coordinates (preserving ultra-thin < 1 µm MAX double-wall separation!),
    /// and translates the lowest bead ring centre onto the origin `(0, 0, 0)`.
    private static func shape(glb data: Data, name: String, cancellation: OpenBalloonFitCancellation?) throws -> Shape {
        if cancellation?.isCancelled == true { throw CancellationError() }
        let gltf = try StaticGLTF(glb: data)
        guard !gltf.parts.isEmpty else { throw LoadError.unexpected("\(name) GLB 中没有网格") }

        var rawVerts: [SIMD3<Double>] = []
        var rawTris: [SIMD3<Int32>] = []
        for part in gltf.parts {
            if cancellation?.isCancelled == true { throw CancellationError() }
            let base = Int32(rawVerts.count)
            rawVerts.reserveCapacity(rawVerts.count + part.mesh.positions.count)
            for p in part.mesh.positions {
                guard p.x.isFinite, p.y.isFinite, p.z.isFinite else {
                    throw LoadError.unexpected("\(name) 的顶点坐标不是有限数")
                }
                // Right-handed glTF Y-up (x, y, z) -> right-handed handoff Z-up (x, -z, y)
                rawVerts.append(SIMD3<Double>(Double(p.x), Double(-p.z), Double(p.y)))
            }
            let idx = part.mesh.indices
            let triCount = idx.count / 3
            rawTris.reserveCapacity(rawTris.count + triCount)
            for t in 0..<triCount {
                rawTris.append(SIMD3<Int32>(
                    base + Int32(idx[3 * t]),
                    base + Int32(idx[3 * t + 1]),
                    base + Int32(idx[3 * t + 2])
                ))
            }
        }
        guard !rawVerts.isEmpty, rawVerts.count <= Int(Int32.max) else {
            throw LoadError.unexpected("\(name) 的顶点数 \(rawVerts.count)")
        }
        guard !rawTris.isEmpty, rawTris.count < triangleLimit else {
            throw LoadError.unexpected("\(name) 的三角形数 \(rawTris.count)")
        }

        // Weld ONLY bitwise-identical coordinates (handles UV-split seams without ever fusing thin outer/inner walls!)
        var map = Dictionary<ExactVertexKey, Int32>(minimumCapacity: rawVerts.count)
        var welded: [SIMD3<Double>] = []
        welded.reserveCapacity(rawVerts.count)
        var remap = [Int32](repeating: 0, count: rawVerts.count)
        for i in 0..<rawVerts.count {
            if (i & 16383) == 0, cancellation?.isCancelled == true { throw CancellationError() }
            let p = rawVerts[i]
            let key = ExactVertexKey(x: p.x.bitPattern, y: p.y.bitPattern, z: p.z.bitPattern)
            if let existing = map[key] {
                remap[i] = existing
            } else {
                let idx = Int32(welded.count)
                map[key] = idx
                welded.append(p)
                remap[i] = idx
            }
        }

        // Centre the lowest bead ring onto the z-axis with z = 0 at the bottom of the bead.
        let bottom = welded.reduce(Double.infinity) { min($0, $1.z) }
        var ring = SIMD2<Double>.zero, ringCount = 0.0
        for p in welded where p.z < bottom + 0.3e-3 {
            ring += SIMD2(p.x, p.y)
            ringCount += 1
        }
        let mouth = SIMD3(ring.x / max(ringCount, 1.0), ring.y / max(ringCount, 1.0), bottom)
        guard mouth.x.isFinite, mouth.y.isFinite, mouth.z.isFinite else {
            throw LoadError.unexpected("\(name) 的口沿坐标不是有限数")
        }
        for i in 0..<welded.count {
            welded[i] -= mouth
        }

        var triangles: [SIMD3<Int32>] = []
        triangles.reserveCapacity(rawTris.count)
        for t in rawTris {
            let a = remap[Int(t.x)], b = remap[Int(t.y)], c = remap[Int(t.z)]
            if a != b && b != c && c != a {
                triangles.append(SIMD3(a, b, c))
            }
        }
        return Shape(vertices: welded, triangles: triangles)
    }

    private static func shape(npz: Data, name: String, cancellation: OpenBalloonFitCancellation?) throws -> Shape {
        let archive = try ZipArchiveReader(data: npz)
        func array(_ key: String) throws -> NumPyArray {
            if cancellation?.isCancelled == true { throw CancellationError() }
            guard let entry = archive.entry(named: key + ".npy") else { throw LoadError.missing("\(name) 的 \(key)") }
            return try NumPyArray(npy: archive.contents(of: entry), name: key, cancellation: cancellation)
        }

        let vertices: [SIMD3<Double>]
        do {
            let vertexArray = try array("vertices")
            guard let flat = vertexArray.doubles, vertexArray.shape.count == 2, vertexArray.shape[1] == 3 else {
                throw LoadError.unexpected("\(name) 的 vertices 不是 N×3 的 float64")
            }
            let count = vertexArray.shape[0]
            guard count > 0, count <= Int(Int32.max) else { throw LoadError.unexpected("\(name) 的顶点数 \(count)") }
            guard flat.allSatisfy(\.isFinite) else { throw LoadError.unexpected("\(name) 的坐标不是有限数") }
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
