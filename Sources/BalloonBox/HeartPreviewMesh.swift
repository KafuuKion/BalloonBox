import Foundation
import Metal
import RealityKit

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

    static func validateResource() throws {
        _ = try loadGeometry()
    }

    static func loadGeometry() throws -> Geometry {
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
        let data = try Data(contentsOf: url)
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            try decode(bytes)
        }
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
