import Compression
import Foundation
import zlib

/// Reads stored and deflated entries of an ordinary (non-ZIP64) zip archive, such as an asset
/// handoff or a NumPy `.npz`.
struct ZipArchiveReader {
    enum ReadError: LocalizedError {
        case notAnArchive, unsupported(String), corrupt(String)

        var errorDescription: String? {
            switch self {
            case .notAnArchive: "这不是可读取的 zip 文件。"
            case .unsupported(let name): "zip 中的 \(name) 使用了不支持的压缩方式。"
            case .corrupt(let name): "zip 中的 \(name) 已损坏。"
            }
        }
    }

    struct Entry {
        let name: String
        let method: UInt16
        let checksum: UInt32
        let compressedSize: Int
        let size: Int
        let localHeaderOffset: Int
    }

    let data: Data
    let entries: [Entry]

    init(data: Data) throws {
        self.data = data
        let count = data.count
        guard count >= 22 else { throw ReadError.notAnArchive }
        var end = -1
        var candidate = count - 22
        let lowest = max(0, count - 22 - 65_535)
        while candidate >= lowest {
            if Self.uint32(data, candidate) == 0x0605_4B50 {
                end = candidate
                break
            }
            candidate -= 1
        }
        guard end >= 0 else { throw ReadError.notAnArchive }
        let total = Int(Self.uint16(data, end + 10))
        let directoryOffset = Int(Self.uint32(data, end + 16))
        guard directoryOffset != 0xFFFF_FFFF else { throw ReadError.unsupported("ZIP64") }
        var entries: [Entry] = []
        entries.reserveCapacity(total)
        var offset = directoryOffset
        for _ in 0..<total {
            guard offset + 46 <= count, Self.uint32(data, offset) == 0x0201_4B50 else { throw ReadError.notAnArchive }
            let nameLength = Int(Self.uint16(data, offset + 28))
            let extraLength = Int(Self.uint16(data, offset + 30))
            let commentLength = Int(Self.uint16(data, offset + 32))
            guard offset + 46 + nameLength <= count else { throw ReadError.notAnArchive }
            let nameBytes = data.subdata(in: (data.startIndex + offset + 46)..<(data.startIndex + offset + 46 + nameLength))
            entries.append(Entry(name: String(decoding: nameBytes, as: UTF8.self),
                                 method: Self.uint16(data, offset + 10),
                                 checksum: Self.uint32(data, offset + 16),
                                 compressedSize: Int(Self.uint32(data, offset + 20)),
                                 size: Int(Self.uint32(data, offset + 24)),
                                 localHeaderOffset: Int(Self.uint32(data, offset + 42))))
            offset += 46 + nameLength + extraLength + commentLength
        }
        self.entries = entries
    }

    init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    func entry(named name: String) -> Entry? { entries.first { $0.name == name } }

    func contents(of entry: Entry) throws -> Data {
        let header = entry.localHeaderOffset
        guard header + 30 <= data.count, Self.uint32(data, header) == 0x0403_4B50 else {
            throw ReadError.corrupt(entry.name)
        }
        let start = header + 30 + Int(Self.uint16(data, header + 26)) + Int(Self.uint16(data, header + 28))
        guard start + entry.compressedSize <= data.count else { throw ReadError.corrupt(entry.name) }
        let range = (data.startIndex + start)..<(data.startIndex + start + entry.compressedSize)
        let output: Data
        switch entry.method {
        case 0:
            guard entry.size == entry.compressedSize else { throw ReadError.corrupt(entry.name) }
            output = data.subdata(in: range)
        case 8:
            guard entry.size > 0 else {
                guard entry.checksum == 0 else { throw ReadError.corrupt(entry.name) }
                return Data()
            }
            guard entry.compressedSize > 0 else { throw ReadError.corrupt(entry.name) }
            var decoded = Data(count: entry.size)
            let written = decoded.withUnsafeMutableBytes { destination in
                data[range].withUnsafeBytes { source in
                    compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, entry.size,
                                              source.bindMemory(to: UInt8.self).baseAddress!, entry.compressedSize,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            guard written == entry.size else { throw ReadError.corrupt(entry.name) }
            output = decoded
        default:
            throw ReadError.unsupported(entry.name)
        }
        let checksum = output.withUnsafeBytes { bytes in
            crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress, UInt32(bytes.count))
        }
        guard checksum == entry.checksum else { throw ReadError.corrupt(entry.name) }
        return output
    }

    private static func uint16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset]) | UInt16(data[data.startIndex + offset + 1]) << 8
    }

    private static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(uint16(data, offset)) | UInt32(uint16(data, offset + 2)) << 16
    }
}

/// One array of a NumPy `.npy` file: little-endian float64 or int64, C order.
struct NumPyArray {
    let shape: [Int]
    let doubles: [Double]?
    let integers: [Int]?

    init(npy data: Data, name: String, cancellation: OpenBalloonFitCancellation? = nil) throws {
        let bytes = [UInt8](data.prefix(12))
        guard bytes.count >= 10, bytes[0] == 0x93, Data(bytes[1..<6]) == Data("NUMPY".utf8) else {
            throw ZipArchiveReader.ReadError.corrupt(name)
        }
        let headerStart: Int
        let headerLength: Int
        if bytes[6] == 1 {
            headerStart = 10
            headerLength = Int(bytes[8]) | Int(bytes[9]) << 8
        } else {
            guard bytes.count >= 12 else { throw ZipArchiveReader.ReadError.corrupt(name) }
            headerStart = 12
            headerLength = Int(bytes[8]) | Int(bytes[9]) << 8 | Int(bytes[10]) << 16 | Int(bytes[11]) << 24
        }
        guard data.count >= headerStart + headerLength else { throw ZipArchiveReader.ReadError.corrupt(name) }
        let header = String(decoding: data.subdata(in: (data.startIndex + headerStart)..<(data.startIndex + headerStart + headerLength)),
                            as: UTF8.self)
        guard !header.contains("'fortran_order': True"),
              let shapeStart = header.range(of: "'shape': ("),
              let shapeEnd = header[shapeStart.upperBound...].firstIndex(of: ")") else {
            throw ZipArchiveReader.ReadError.corrupt(name)
        }
        let dimensions = header[shapeStart.upperBound..<shapeEnd].split(separator: ",")
        shape = try dimensions.map { part in
            guard let value = Int(part.trimmingCharacters(in: .whitespaces)), value >= 0 else {
                throw ZipArchiveReader.ReadError.corrupt(name)
            }
            return value
        }
        let body = data.subdata(in: (data.startIndex + headerStart + headerLength)..<data.endIndex)
        var count = 1
        for dimension in shape {
            let product = count.multipliedReportingOverflow(by: dimension)
            guard !product.overflow else { throw ZipArchiveReader.ReadError.corrupt(name) }
            count = product.partialValue
        }
        guard count <= body.count / 8 else { throw ZipArchiveReader.ReadError.corrupt(name) }
        if header.contains("'descr': '<f8'") {
            doubles = try body.withUnsafeBytes { raw in
                try (0..<count).map { index in
                    if index.isMultiple(of: 4096), cancellation?.isCancelled == true { throw CancellationError() }
                    return Double(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self)))
                }
            }
            integers = nil
        } else if header.contains("'descr': '<i8'") {
            integers = try body.withUnsafeBytes { raw in
                try (0..<count).map { index in
                    if index.isMultiple(of: 4096), cancellation?.isCancelled == true { throw CancellationError() }
                    return Int(Int64(littleEndian: raw.loadUnaligned(fromByteOffset: index * 8, as: Int64.self)))
                }
            }
            doubles = nil
        } else {
            throw ZipArchiveReader.ReadError.unsupported(name)
        }
    }
}
