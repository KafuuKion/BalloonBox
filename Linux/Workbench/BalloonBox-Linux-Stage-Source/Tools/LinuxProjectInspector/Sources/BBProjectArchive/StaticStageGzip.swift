import Foundation
import zlib

/// Standard gzip of the existing static-stage JSON, not the native BBPROJ envelope.
enum StaticStageGzip {
    static func transform(_ input: Data, compress: Bool) throws -> Data {
        var stream = z_stream()
        let size = Int32(MemoryLayout<z_stream>.size)
        let mode = MAX_WBITS + 16 // gzip headers and CRC/trailer
        let initialized = compress
            ? deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, mode, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, size)
            : inflateInit2_(&stream, mode, ZLIB_VERSION, size)
        guard initialized == Z_OK else { throw CocoaError(.fileReadCorruptFile) }
        defer {
            if compress { deflateEnd(&stream) } else { inflateEnd(&stream) }
        }

        let chunkSize = 256 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var result = Data()
        try input.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let source = bytes.bindMemory(to: UInt8.self).baseAddress
            var sent = 0
            while true {
                if stream.avail_in == 0 && sent < bytes.count {
                    let count = min(chunkSize, bytes.count - sent)
                    stream.next_in = UnsafeMutablePointer(mutating: source?.advanced(by: sent))
                    stream.avail_in = UInt32(count)
                    sent += count
                }
                let status = chunk.withUnsafeMutableBufferPointer { output in
                    stream.next_out = output.baseAddress
                    stream.avail_out = UInt32(chunkSize)
                    return compress
                        ? deflate(&stream, sent == bytes.count ? Z_FINISH : Z_NO_FLUSH)
                        : inflate(&stream, Z_NO_FLUSH)
                }
                guard status == Z_OK || status == Z_STREAM_END else { throw CocoaError(.fileReadCorruptFile) }
                result.append(contentsOf: chunk.prefix(chunkSize - Int(stream.avail_out)))
                if status == Z_STREAM_END {
                    guard sent == bytes.count, stream.avail_in == 0 else { throw CocoaError(.fileReadCorruptFile) }
                    break
                }
            }
        }
        return result
    }
}
