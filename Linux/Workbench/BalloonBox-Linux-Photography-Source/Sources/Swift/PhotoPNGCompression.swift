import Foundation
import zlib

enum PhotoPNGCompression: Int, CaseIterable, Sendable {
    case fast = 1
    case balanced = 6
    case smallest = 9

    var label: String {
        switch self {
        case .fast: "快速"
        case .balanced: "均衡"
        case .smallest: "最小文件"
        }
    }

    /// Recompress filtered scanlines without changing pixels or colour profiles.
    /// Only an explicit background metadata opt-out removes EXIF and XMP.
    func recompress(_ png: Data, includesCaptureMetadata: Bool = true) throws -> Data {
        let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        let idat: UInt32 = 0x49444154
        let iend: UInt32 = 0x49454E44
        let stream = try PNGDeflateStream(level: Int32(rawValue))
        var result = Data(signature)
        try png.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard bytes.starts(with: signature) else { throw Self.encodingError }
            var offset = signature.count
            var copyingImageData = false
            var finishedImageData = false
            var foundEnd = false
            func appendImageData(_ payload: UnsafeBufferPointer<UInt8>) {
                result.appendPNGChunk(type: idat, payload: payload)
            }

            while bytes.count - offset >= 12 {
                try Task.checkCancellation()
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian)
                let type = bytes.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self).bigEndian
                guard length <= bytes.count - offset - 12 else { throw Self.encodingError }
                let end = offset + 12 + length
                if type == idat {
                    guard !finishedImageData else { throw Self.encodingError }
                    let payload = UnsafeRawBufferPointer(rebasing: bytes[(offset + 8)..<(end - 4)])
                    try stream.consume(payload.bindMemory(to: UInt8.self), emit: appendImageData)
                    copyingImageData = true
                } else {
                    if copyingImageData {
                        try stream.finish(emit: appendImageData)
                        copyingImageData = false
                        finishedImageData = true
                    }
                    let payload = UnsafeRawBufferPointer(rebasing: bytes[(offset + 8)..<(end - 4)])
                    if includesCaptureMetadata || !Self.isCaptureMetadata(type, payload: payload) {
                        result.append(UnsafeRawBufferPointer(rebasing: bytes[offset..<end]).bindMemory(to: UInt8.self))
                    }
                }
                offset = end
                if type == iend {
                    foundEnd = length == 0
                    break
                }
            }
            guard foundEnd, finishedImageData, offset == bytes.count else { throw Self.encodingError }
        }
        return result
    }

    static let backgroundEXIFTag = "eXIf"
    static let backgroundXMPKeyword = "XML:com.adobe.xmp"

    private static func isCaptureMetadata(_ type: UInt32, payload: UnsafeRawBufferPointer) -> Bool {
        if type == 0x65584966 { return true } // eXIf
        switch type {
        case 0x69545874, 0x74455874, 0x7a545874: // iTXt, tEXt, zTXt
            let keyword = payload.prefix(while: { $0 != 0 })
            return keyword.elementsEqual(backgroundXMPKeyword.utf8)
        default:
            return false
        }
    }

    fileprivate static var encodingError: PhotoCheckError { PhotoCheckError("无法完成PNG无损压缩。") }
}

private final class PNGDeflateStream {
    private var inflater = z_stream()
    private var deflater = z_stream()
    private var inflated = [UInt8](repeating: 0, count: 64 * 1024)
    private var compressed = [UInt8](repeating: 0, count: 64 * 1024)
    private var reachedEnd = false

    init(level: Int32) throws {
        let streamSize = Int32(MemoryLayout<z_stream>.size)
        guard inflateInit_(&inflater, ZLIB_VERSION, streamSize) == Z_OK else {
            throw PhotoPNGCompression.encodingError
        }
        guard deflateInit_(&deflater, level, ZLIB_VERSION, streamSize) == Z_OK else {
            inflateEnd(&inflater)
            throw PhotoPNGCompression.encodingError
        }
    }

    deinit {
        inflateEnd(&inflater)
        deflateEnd(&deflater)
    }

    func consume(_ input: UnsafeBufferPointer<UInt8>, emit: (UnsafeBufferPointer<UInt8>) -> Void) throws {
        if input.isEmpty { return }
        guard !reachedEnd else { throw PhotoPNGCompression.encodingError }
        inflater.next_in = UnsafeMutablePointer(mutating: input.baseAddress)
        inflater.avail_in = UInt32(input.count)
        repeat {
            try Task.checkCancellation()
            let (status, count) = inflated.withUnsafeMutableBufferPointer { buffer in
                inflater.next_out = buffer.baseAddress
                inflater.avail_out = UInt32(buffer.count)
                let status = inflate(&inflater, Z_NO_FLUSH)
                return (status, buffer.count - Int(inflater.avail_out))
            }
            if status == Z_BUF_ERROR && inflater.avail_in == 0 && count == 0 { break }
            guard status == Z_OK || status == Z_STREAM_END else { throw PhotoPNGCompression.encodingError }
            if count > 0 {
                try inflated.withUnsafeBufferPointer { buffer in
                    try write(UnsafeBufferPointer(rebasing: buffer[..<count]), flush: Z_NO_FLUSH, emit: emit)
                }
            }
            if status == Z_STREAM_END {
                guard inflater.avail_in == 0 else { throw PhotoPNGCompression.encodingError }
                reachedEnd = true
                break
            }
        } while inflater.avail_in > 0 || inflater.avail_out == 0
    }

    func finish(emit: (UnsafeBufferPointer<UInt8>) -> Void) throws {
        guard reachedEnd else { throw PhotoPNGCompression.encodingError }
        try write(UnsafeBufferPointer(start: nil, count: 0), flush: Z_FINISH, emit: emit)
    }

    private func write(_ input: UnsafeBufferPointer<UInt8>, flush: Int32,
                       emit: (UnsafeBufferPointer<UInt8>) -> Void) throws {
        deflater.next_in = UnsafeMutablePointer(mutating: input.baseAddress)
        deflater.avail_in = UInt32(input.count)
        repeat {
            let status = compressed.withUnsafeMutableBufferPointer { buffer in
                deflater.next_out = buffer.baseAddress
                deflater.avail_out = UInt32(buffer.count)
                let status = deflate(&deflater, flush)
                let count = buffer.count - Int(deflater.avail_out)
                if count > 0 {
                    emit(UnsafeBufferPointer(rebasing: buffer[..<count]))
                }
                return status
            }
            if status == Z_STREAM_END { return }
            guard status == Z_OK else { throw PhotoPNGCompression.encodingError }
        } while flush == Z_FINISH || deflater.avail_in > 0
    }
}

private extension Data {
    mutating func appendPNGChunk(type: UInt32, payload: UnsafeBufferPointer<UInt8>) {
        appendPNGUInt32(UInt32(payload.count))
        var tag = type.bigEndian
        let crc = Swift.withUnsafeBytes(of: &tag) { bytes in
            let bytes = bytes.bindMemory(to: UInt8.self)
            append(bytes)
            return crc32(0, bytes.baseAddress, UInt32(bytes.count))
        }
        append(payload)
        appendPNGUInt32(UInt32(crc32(crc, payload.baseAddress, UInt32(payload.count))))
    }

    mutating func appendPNGUInt32(_ integer: UInt32) {
        var bigEndian = integer.bigEndian
        Swift.withUnsafeBytes(of: &bigEndian) { append($0.bindMemory(to: UInt8.self)) }
    }
}
