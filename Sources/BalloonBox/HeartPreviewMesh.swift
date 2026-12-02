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

    nonisolated static let sculptAssetSHA256 = "fccb263a53cb523da4ffd62b7d0578c7594d196f9a35b3b49515c201e05f1696"
    private nonisolated static let sculptIndicesSHA256 = "9a045a698860bc2af5c2f2738e51ca812434a2b023d9481d50de1c5fb12c334a"

    nonisolated static func verifiesSculptTopology(_ mesh: PhotoMesh) -> Bool {
        guard mesh.positions.count == 6031, mesh.normals?.count == 6031,
              mesh.indices.count == 35_997, !mesh.reversesWinding else { return false }
        return mesh.indices.withUnsafeBytes { hex(SHA256.hash(data: $0)) } == sculptIndicesSHA256
    }

    private nonisolated static func hex(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static let verifiedSculptSource: (geometry: Geometry, extent: SIMD3<Float>)? = {
        guard let data = try? sourceData(), hex(SHA256.hash(data: data)) == sculptAssetSHA256,
              let geometry = try? data.withUnsafeBytes({ try decode($0) }) else { return nil }
        let low = geometry.positions.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
        let high = geometry.positions.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
        return (geometry, high - low)
    }()

    static var hasSculptSource: Bool { verifiedSculptSource != nil }
    private static var lastSculptBasis: (size: SIMD3<Float>, mesh: PhotoMesh,
        index: ImportedRigidContact, identity: ImportedSurfaceForce.GeometryIdentity)?

    /// Exactly the displayed Heart rest point convention, in object-local metres.
    /// Baseline PhotoBackground uses (raw / extent) * size and the viewport uses
    /// the same per-axis model transform. Keep the source triangle order.
    static func sculptMesh(size: SIMD3<Float>) -> PhotoMesh? {
        if let basis = lastSculptBasis, basis.size == size { return basis.mesh }
        guard let source = verifiedSculptSource, (0..<3).allSatisfy({ size[$0].isFinite && size[$0] > 0 }) else { return nil }
        let positions = source.geometry.positions.map { ($0 / source.extent) * size }
        let normals = source.geometry.normals.map { simd_normalize(($0 * source.extent) / size) }
        guard positions.allSatisfy({ v in (0..<3).allSatisfy { v[$0].isFinite } }),
              normals.allSatisfy({ v in (0..<3).allSatisfy { v[$0].isFinite } }) else { return nil }
        return PhotoMesh(positions: positions, indices: source.geometry.indices, normals: normals)
    }

    static func sculptKernel(objectID: UUID, size: SIMD3<Float>) -> ImportedSurfaceForce? {
        if let cached = lastSculptBasis, cached.size == size {
            return ImportedSurfaceForce(modelID: objectID, mesh: cached.mesh, index: cached.index, geometry: cached.identity)
        }
        guard let mesh = sculptMesh(size: size),
              let identity = ImportedSurfaceForce.GeometryIdentity.make(assetSHA256: sculptAssetSHA256, mesh: mesh) else { return nil }
        let index = ImportedRigidContact(meshes: [mesh])
        lastSculptBasis = (size, mesh, index, identity)
        return ImportedSurfaceForce(modelID: objectID, mesh: mesh, index: index, geometry: identity)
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
