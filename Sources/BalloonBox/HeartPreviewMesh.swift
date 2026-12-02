import CryptoKit
import Foundation
import Metal
import RealityKit
import simd

@MainActor
enum HeartPreviewMesh {
    struct Geometry {
        let positions: [SIMD3<Float>]
        let normals: [SIMD3<Float>]
        let indices: [UInt32]
    }

    enum LoadError: LocalizedError {
        case missingResource
        case invalidData
        case metalUnavailable

        var errorDescription: String? {
            switch self {
            case .missingResource:
                "The Heart P3 preview resource is missing."
            case .invalidData:
                "The Heart P3 preview resource could not be read."
            case .metalUnavailable:
                "The Heart P3 preview needs a Metal device."
            }
        }
    }

    static func makeMesh() throws -> MeshResource {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw LoadError.metalUnavailable
        }
        let geometry = try loadGeometry()
        var descriptor = MeshDescriptor(name: "Heart P3 Preview")
        descriptor.positions = MeshBuffers.Positions(geometry.positions)
        descriptor.normals = MeshBuffers.Normals(geometry.normals)
        descriptor.primitives = .triangles(geometry.indices)
        return try MeshResource.generate(from: [descriptor])
    }

    #if BALLOONBOX_OFFSCREEN
    static func validateResource() throws {
        _ = try loadGeometry()
    }
    #endif

    /// The bundled resource's fingerprint when the built-in surface states were first saved.
    /// It only selects the earlier exact patch rules; the live resource's own fingerprint keys state.
    nonisolated static let sculptAssetSHA256 = "fccb263a53cb523da4ffd62b7d0578c7594d196f9a35b3b49515c201e05f1696"

    private static let surfaceSource: (geometry: Geometry, extent: SIMD3<Float>, sha256: String)? = {
        guard let data = try? sourceData(), let geometry = try? data.withUnsafeBytes({ try decode($0) }) else { return nil }
        let low = geometry.positions.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
        let high = geometry.positions.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
        let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return (geometry, high - low, sha256)
    }()

    static var hasSculptSource: Bool { surfaceSource != nil }
    // Built-in balloons share a few sizes. Each size keeps one shell and contact index.
    private static var surfaces: [SIMD3<Float>: BalloonSurface] = [:]

    /// Exactly the displayed Heart rest point convention, in object-local metres.
    /// Baseline PhotoBackground uses (raw / extent) * size and the viewport uses
    /// the same per-axis model transform. Keep the source triangle order.
    static func sculptMesh(size: SIMD3<Float>) -> PhotoMesh? {
        if let surface = surfaces[size] { return surface.mesh }
        guard let source = surfaceSource, (0..<3).allSatisfy({ size[$0].isFinite && size[$0] > 0 }) else { return nil }
        let positions = source.geometry.positions.map { ($0 / source.extent) * size }
        let normals = source.geometry.normals.map { simd_normalize(($0 * source.extent) / size) }
        guard positions.allSatisfy({ v in (0..<3).allSatisfy { v[$0].isFinite } }),
              normals.allSatisfy({ v in (0..<3).allSatisfy { v[$0].isFinite } }) else { return nil }
        return PhotoMesh(positions: positions, indices: source.geometry.indices, normals: normals)
    }

    /// The built-in balloon's deformable shell at its object size, in object-local metres.
    static func balloonSurface(size: SIMD3<Float>) -> BalloonSurface? {
        if let cached = surfaces[size] { return cached }
        guard let source = surfaceSource, let mesh = sculptMesh(size: size),
              let identity = ImportedSurfaceForce.GeometryIdentity.make(assetSHA256: source.sha256, mesh: mesh)
        else { return nil }
        let surface = BalloonSurface.builtin(mesh: mesh, index: ImportedRigidContact(meshes: [mesh]), identity: identity)
        if surfaces.count >= 8 { surfaces.removeAll() }
        surfaces[size] = surface
        return surface
    }

    static func loadGeometry() throws -> Geometry {
        try sourceData().withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in try decode(bytes) }
    }

    private static func sourceData() throws -> Data {
        let resources: Bundle?
        if Bundle.main.bundleURL.pathExtension == "app" {
            resources = packagedBundle
        } else {
            #if SWIFT_PACKAGE
            resources = Bundle.module
            #else
            resources = nil
            #endif
        }
        guard let url = resources?.url(forResource: "HeartP3Preview", withExtension: "mesh") else {
            throw LoadError.missingResource
        }
        return try Data(contentsOf: url)
    }

    static let previewGeometry = try? loadGeometry()

    private static var packagedBundle: Bundle? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("BalloonBox_BalloonBox.bundle") else {
            return nil
        }
        return Bundle(url: url)
    }

    private static func decode(_ bytes: UnsafeRawBufferPointer) throws -> Geometry {
        let headerSize = 12
        let vectorSize = 3 * MemoryLayout<Float>.size
        let indexSize = MemoryLayout<UInt16>.size

        guard bytes.count >= headerSize, bytes.prefix(4).elementsEqual("BBM1".utf8) else {
            throw LoadError.invalidData
        }

        let vertexCount = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
        let indexCount = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        let normalsOffset = headerSize + vertexCount * vectorSize
        let indicesOffset = normalsOffset + vertexCount * vectorSize
        guard vertexCount > 0, vertexCount <= Int(UInt16.max) + 1,
              indexCount > 0, indexCount.isMultiple(of: 3),
              bytes.count == indicesOffset + indexCount * indexSize else {
            throw LoadError.invalidData
        }

        func float(at offset: Int) -> Float {
            Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }

        func vectors(at offset: Int) -> [SIMD3<Float>] {
            (0..<vertexCount).map { index in
                let start = offset + index * vectorSize
                return SIMD3(float(at: start), float(at: start + 4), float(at: start + 8))
            }
        }

        let indices = (0..<indexCount).map { index in
            UInt32(UInt16(littleEndian: bytes.loadUnaligned(
                fromByteOffset: indicesOffset + index * indexSize,
                as: UInt16.self
            )))
        }
        guard indices.allSatisfy({ $0 < vertexCount }) else {
            throw LoadError.invalidData
        }

        return Geometry(positions: vectors(at: headerSize), normals: vectors(at: normalsOffset), indices: indices)
    }
}
