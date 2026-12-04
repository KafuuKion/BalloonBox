import Foundation
import ImageIO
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

    /// Properties for every PNG ImageIO encodes before `recompress`: unfiltered rows. ImageIO's adaptive filtering
    /// is about three quarters of its encode (0.75 of 1.0 s for a 3024×4032 16-bit object), and `recompress`
    /// chooses each row's filter again anyway.
    static var imageIOProperties: [String: Any] { imageIOProperties(adding: nil) }

    /// `properties` with `imageIOProperties` added, keeping any PNG fields already there.
    static func imageIOProperties(adding properties: [String: Any]?) -> [String: Any] {
        var merged = properties ?? [:]
        let key = kCGImagePropertyPNGDictionary as String
        var png = merged[key] as? [String: Any] ?? [:]
        png[kCGImagePropertyPNGCompressionFilter as String] = IMAGEIO_PNG_FILTER_NONE
        merged[key] = png
        return merged
    }

    /// Re-encodes ImageIO's image data at this level; every other chunk is copied verbatim. Each row gets the filter
    /// libpng's adaptive heuristic picks (the smallest sum of absolute signed bytes), and bands of rows compress on
    /// every core, as pigz does: each piece is a raw deflate run ending on a byte boundary, the last ends the stream,
    /// and the Adler-32 checksums combine in order. The split depends only on the image size, so the same pixels
    /// always give the same bytes. Interlaced data keeps ImageIO's filters.
    func recompress(_ png: Data, requiringHDRSignal: Bool = false) throws -> Data {
        let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        let ihdr: UInt32 = 0x49484452, idat: UInt32 = 0x49444154, iend: UInt32 = 0x49454E44
        return try png.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Data in
            guard bytes.starts(with: signature) else { throw Self.encodingError }
            var chunks: [(type: UInt32, payload: Range<Int>)] = []
            var offset = signature.count
            while bytes.count - offset >= 12 {
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian)
                let type = bytes.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self).bigEndian
                guard length <= bytes.count - offset - 12 else { throw Self.encodingError }
                chunks.append((type, (offset + 8)..<(offset + 8 + length)))
                offset += 12 + length
                if type == iend { break }
            }
            let images = chunks.indices.filter { chunks[$0].type == idat }
            guard offset == bytes.count, chunks.last?.type == iend, chunks.last?.payload.isEmpty == true,
                  chunks.first?.type == ihdr, let header = PNGHeader(bytes[chunks[0].payload]),
                  let firstImage = images.first, images == Array(firstImage..<(firstImage + images.count)) else {
                throw Self.encodingError
            }
            // PNG cICP: BT.2020 primaries, PQ transfer, RGB matrix and full range.
            if requiringHDRSignal && !chunks.contains(where: { $0.type == 0x63494350 && bytes[$0.payload].elementsEqual([9, 16, 0, 1]) }) {
                throw PhotoCheckError("编码后的 HDR PNG 缺少 BT.2100 PQ 色彩标记。")
            }
            var compressed = Data()
            for index in images { compressed.append(UnsafeRawBufferPointer(rebasing: bytes[chunks[index].payload]).bindMemory(to: UInt8.self)) }
            let stream = try imageData(compressed, header: header)

            var result = Data(signature)
            for (index, chunk) in chunks.enumerated() {
                if index == firstImage {
                    stream.withUnsafeBytes { data in
                        for start in stride(from: 0, to: data.count, by: 1 << 16) {
                            result.appendPNGChunk(type: idat, payload: UnsafeRawBufferPointer(
                                rebasing: data[start..<min(data.count, start + (1 << 16))]).bindMemory(to: UInt8.self))
                        }
                    }
                } else if chunk.type != idat {
                    result.append(UnsafeRawBufferPointer(rebasing: bytes[(chunk.payload.lowerBound - 8)..<(chunk.payload.upperBound + 4)])
                        .bindMemory(to: UInt8.self))
                }
            }
            return result
        }
    }

    /// The zlib stream of the image: the inflated rows, unfiltered, refiltered and deflated in parallel pieces.
    private func imageData(_ compressed: Data, header: PNGHeader) throws -> Data {
        let level = Int32(rawValue)
        let stride = header.rowBytes + 1
        let inflater = try PNGInflater(compressed)
        var pieces: [(data: Data, adler: UInt, length: Int)] = []
        if header.interlaced {
            // Seven passes of different widths: keep ImageIO's filters and compress the data as one piece.
            let filtered = try inflater.readToEnd()
            pieces = [try filtered.withUnsafeBytes { bytes in
                let (data, adler) = try DeflatePiece.compress(bytes, level: level, final: true)
                return (data, adler, bytes.count)
            }]
        } else {
            // About 32 MB of rows at a time, so a huge image never sits inflated whole beside its raster.
            let batchRows = max(1, (1 << 25) / stride)
            let pieceRows = max(1, (1 << 19) / stride)
            var previous = [UInt8](repeating: 0, count: header.rowBytes)
            var top = 0
            while top < header.height {
                try Task.checkCancellation()
                let rows = min(header.height - top, batchRows)
                var batch = [UInt8](repeating: 0, count: rows * stride)
                try batch.withUnsafeMutableBufferPointer { try inflater.read(into: $0) }
                try batch.withUnsafeMutableBufferPointer { batch in
                    try previous.withUnsafeBufferPointer { previous in
                        for row in 0..<rows {
                            let line = batch.baseAddress! + row * stride
                            let above = row == 0 ? previous.baseAddress! : UnsafePointer(line - stride + 1)
                            try PNGFilter.unfilter(line + 1, type: line[0], above: above, count: header.rowBytes,
                                                   bytesPerPixel: header.bytesPerPixel)
                        }
                    }
                }
                let count = (rows + pieceRows - 1) / pieceRows
                let last = top + rows == header.height
                let results = UnsafeMutableBufferPointer<Result<(Data, UInt), Error>>.allocate(capacity: count)
                defer { results.deinitialize().deallocate() }
                let (bytesPerPixel, rowBytes) = (header.bytesPerPixel, header.rowBytes)
                batch.withUnsafeBufferPointer { batch in
                    previous.withUnsafeBufferPointer { previous in
                        let source = UncheckedSendableRows(batch: batch, previous: previous, results: results)
                        DispatchQueue.concurrentPerform(iterations: count) { piece in
                            let first = piece * pieceRows, end = min(rows, first + pieceRows)
                            var filtered = [UInt8](repeating: 0, count: (end - first) * stride)
                            filtered.withUnsafeMutableBufferPointer { output in
                                for row in first..<end {
                                    let line = source.batch.baseAddress! + row * stride + 1
                                    let above = row == 0 ? source.previous.baseAddress! : line - stride
                                    PNGFilter.filter(line, above: above, count: rowBytes, bytesPerPixel: bytesPerPixel,
                                                     into: output.baseAddress! + (row - first) * stride)
                                }
                            }
                            (source.results.baseAddress! + piece).initialize(to: Result {
                                try filtered.withUnsafeBytes { try DeflatePiece.compress($0, level: level, final: last && piece == count - 1) }
                            })
                        }
                    }
                }
                for piece in 0..<count {
                    let (data, adler) = try results[piece].get()
                    pieces.append((data, adler, (min(rows, (piece + 1) * pieceRows) - piece * pieceRows) * stride))
                }
                previous = Array(batch[((rows - 1) * stride + 1)..<(rows * stride)])
                top += rows
            }
            try inflater.finish()
        }
        try Task.checkCancellation()
        // zlib's header with the level hint: fastest, default or maximum compression.
        var stream = Data([0x78, level <= 1 ? 0x01 : level <= 5 ? 0x5E : level == 6 ? 0x9C : 0xDA])
        var adler: UInt = 1
        for piece in pieces {
            stream.append(piece.data)
            adler = adler32_combine(adler, piece.adler, piece.length)
        }
        stream.appendPNGUInt32(UInt32(adler))
        return stream
    }

    fileprivate static var encodingError: PhotoCheckError { PhotoCheckError("无法完成PNG无损压缩。") }
}

/// One piece of a zlib stream compressed on its own: `bytes` as raw deflate ending with a sync flush (or the end of
/// the stream when `final`), and its Adler-32. The PSD and PNG writers join pieces from every core.
enum DeflatePiece {
    static func compress(_ bytes: UnsafeRawBufferPointer, level: Int32, final: Bool) throws -> (Data, UInt) {
        let error = PhotoCheckError("无法压缩图像数据。")
        var stream = z_stream()
        guard deflateInit2_(&stream, level, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, zlibVersion(),
                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw error }
        defer { deflateEnd(&stream) }
        let input = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self)
        stream.next_in = UnsafeMutablePointer(mutating: input)
        stream.avail_in = UInt32(bytes.count)
        // The bound covers a finished stream; a sync flush adds a few bytes, and a short buffer just takes another round.
        var output = Data(count: Int(deflateBound(&stream, UInt(bytes.count))) + 64)
        var produced = 0
        while true {
            if produced == output.count { output.count += 64 * 1024 }
            let (status, left) = output.withUnsafeMutableBytes { buffer -> (Int32, Int) in
                stream.next_out = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self).advanced(by: produced)
                stream.avail_out = UInt32(buffer.count - produced)
                let status = deflate(&stream, final ? Z_FINISH : Z_SYNC_FLUSH)
                return (status, Int(stream.avail_out))
            }
            produced = output.count - left
            if final, status == Z_STREAM_END { break }
            guard status == Z_OK || status == Z_BUF_ERROR else { throw error }
            if !final, left > 0, stream.avail_in == 0 { break }
        }
        output.count = produced
        return (output, adler32(1, input, UInt32(bytes.count)))
    }
}

private struct PNGHeader {
    let width: Int
    let height: Int
    let rowBytes: Int
    /// The byte distance filters look left: whole pixels, at least one byte.
    let bytesPerPixel: Int
    let interlaced: Bool

    init?(_ bytes: Slice<UnsafeRawBufferPointer>) {
        guard bytes.count == 13 else { return nil }
        let base = UnsafeRawBufferPointer(rebasing: bytes)
        width = Int(base.loadUnaligned(fromByteOffset: 0, as: UInt32.self).bigEndian)
        height = Int(base.loadUnaligned(fromByteOffset: 4, as: UInt32.self).bigEndian)
        let depth = Int(base[8])
        let channels: Int
        switch base[9] {
        case 0, 3: channels = 1
        case 2: channels = 3
        case 4: channels = 2
        case 6: channels = 4
        default: return nil
        }
        guard width > 0, height > 0, [1, 2, 4, 8, 16].contains(depth), base[12] <= 1 else { return nil }
        rowBytes = (width * channels * depth + 7) / 8
        bytesPerPixel = max(1, channels * depth / 8)
        interlaced = base[12] == 1
    }
}

/// Inflates the image's zlib stream in order, a batch of rows at a time. A class: zlib's state points back at
/// its `z_stream` and rejects one that has moved.
private final class PNGInflater {
    private var stream = z_stream()
    private let input: Data

    init(_ compressed: Data) throws {
        input = compressed
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw PhotoPNGCompression.encodingError
        }
    }

    deinit { inflateEnd(&stream) }

    /// Fills `output` exactly with the next inflated bytes.
    func read(into output: UnsafeMutableBufferPointer<UInt8>) throws {
        var filled = 0
        while filled < output.count {
            let consumed = Int(stream.total_in)
            let (status, produced) = input.withUnsafeBytes { bytes -> (Int32, Int) in
                stream.next_in = UnsafeMutablePointer(mutating: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + consumed)
                stream.avail_in = UInt32(bytes.count - consumed)
                stream.next_out = output.baseAddress! + filled
                stream.avail_out = UInt32(output.count - filled)
                let status = inflate(&stream, Z_NO_FLUSH)
                return (status, output.count - filled - Int(stream.avail_out))
            }
            filled += produced
            guard status == Z_OK || (status == Z_STREAM_END && filled == output.count) else {
                throw PhotoPNGCompression.encodingError
            }
            if status == Z_OK && produced == 0 { throw PhotoPNGCompression.encodingError }
        }
    }

    /// Checks that the stream ends exactly here, with all its input used.
    func finish() throws {
        var spare: UInt8 = 0
        let consumed = Int(stream.total_in)
        let status = input.withUnsafeBytes { bytes -> Int32 in
            stream.next_in = UnsafeMutablePointer(mutating: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + consumed)
            stream.avail_in = UInt32(bytes.count - consumed)
            return withUnsafeMutablePointer(to: &spare) { spare in
                stream.next_out = spare
                stream.avail_out = 1
                return inflate(&stream, Z_NO_FLUSH)
            }
        }
        guard status == Z_STREAM_END, stream.avail_out == 1, Int(stream.total_in) == input.count else {
            throw PhotoPNGCompression.encodingError
        }
    }

    /// The whole remaining stream.
    func readToEnd() throws -> [UInt8] {
        var result: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let consumed = Int(stream.total_in)
            let (status, produced) = chunk.withUnsafeMutableBufferPointer { output in
                input.withUnsafeBytes { bytes -> (Int32, Int) in
                    stream.next_in = UnsafeMutablePointer(mutating: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) + consumed)
                    stream.avail_in = UInt32(bytes.count - consumed)
                    stream.next_out = output.baseAddress
                    stream.avail_out = UInt32(output.count)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    return (status, output.count - Int(stream.avail_out))
                }
            }
            result.append(contentsOf: chunk[..<produced])
            if status == Z_STREAM_END { break }
            guard status == Z_OK, produced > 0 else { throw PhotoPNGCompression.encodingError }
        }
        guard Int(stream.total_in) == input.count else { throw PhotoPNGCompression.encodingError }
        return result
    }
}

/// PNG's five row filters (None, Sub, Up, Average, Paeth) over bytes, `bytesPerPixel` apart.
private enum PNGFilter {
    @inline(__always)
    private static func paeth(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
        let p = Int(a) + Int(b) - Int(c)
        let pa = abs(p - Int(a)), pb = abs(p - Int(b)), pc = abs(p - Int(c))
        return pa <= pb && pa <= pc ? a : pb <= pc ? b : c
    }

    @inline(__always)
    private static func cost(_ value: UInt8) -> Int { abs(Int(Int8(bitPattern: value))) }

    /// Restores a row in place from its filtered bytes; `above` is the restored row above (zeros for the first).
    static func unfilter(_ row: UnsafeMutablePointer<UInt8>, type: UInt8, above: UnsafePointer<UInt8>,
                         count: Int, bytesPerPixel bpp: Int) throws {
        switch type {
        case 0: break
        case 1: for i in bpp..<max(bpp, count) { row[i] &+= row[i - bpp] }
        case 2: for i in 0..<count { row[i] &+= above[i] }
        case 3:
            for i in 0..<count {
                let left = i >= bpp ? Int(row[i - bpp]) : 0
                row[i] &+= UInt8((left + Int(above[i])) / 2)
            }
        case 4:
            for i in 0..<count {
                let a = i >= bpp ? row[i - bpp] : 0, c = i >= bpp ? above[i - bpp] : 0
                row[i] &+= paeth(a, above[i], c)
            }
        default: throw PhotoPNGCompression.encodingError
        }
    }

    /// Writes the filter type byte and the filtered row to `output`, choosing the filter whose bytes, read as
    /// signed, have the smallest absolute sum (libpng's heuristic; the earlier filter wins a tie).
    static func filter(_ row: UnsafePointer<UInt8>, above: UnsafePointer<UInt8>, count: Int, bytesPerPixel bpp: Int,
                       into output: UnsafeMutablePointer<UInt8>) {
        var sums = (0, 0, 0, 0, 0)
        for i in 0..<count {
            let x = row[i], b = above[i]
            let a = i >= bpp ? row[i - bpp] : 0, c = i >= bpp ? above[i - bpp] : 0
            sums.0 += cost(x)
            sums.1 += cost(x &- a)
            sums.2 += cost(x &- b)
            sums.3 += cost(x &- UInt8((Int(a) + Int(b)) / 2))
            sums.4 += cost(x &- paeth(a, b, c))
        }
        var type: UInt8 = 0, best = sums.0
        for (candidate, sum) in [(UInt8(1), sums.1), (2, sums.2), (3, sums.3), (4, sums.4)] where sum < best {
            type = candidate
            best = sum
        }
        output[0] = type
        let filtered = output + 1
        for i in 0..<count {
            let x = row[i], b = above[i]
            let a = i >= bpp ? row[i - bpp] : 0, c = i >= bpp ? above[i - bpp] : 0
            filtered[i] = switch type {
            case 0: x
            case 1: x &- a
            case 2: x &- b
            case 3: x &- UInt8((Int(a) + Int(b)) / 2)
            default: x &- paeth(a, b, c)
            }
        }
    }
}

/// A batch's rows and results, read and written by disjoint pieces on worker threads.
private struct UncheckedSendableRows: @unchecked Sendable {
    let batch: UnsafeBufferPointer<UInt8>
    let previous: UnsafeBufferPointer<UInt8>
    let results: UnsafeMutableBufferPointer<Result<(Data, UInt), Error>>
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
