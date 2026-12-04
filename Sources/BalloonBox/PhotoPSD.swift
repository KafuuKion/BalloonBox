import CoreGraphics
import Darwin
import Foundation
import zlib

/// PSD v1, RGB float32. Pixel data and masks use the same document coordinate
/// system. Encode channels in scan-line order without staging the file in RAM.
enum PhotoPSD {
    struct Layer {
        let name: String
        let bounds: PhotoPixelBounds
        var hidden = false
        var coverage: Coverage = .opaque
        var prepareMask: (() throws -> ((Int, Int) -> MaskedPixel))? = nil
        let pixel: (Int, Int) -> SIMD4<Float>

        struct MaskedPixel {
            let source: SIMD4<Float>
            let mask: Float
        }

        enum Coverage {
            case opaque, transparency, mask

            var channels: [Int16] {
                switch self {
                case .opaque: [0, 1, 2]
                case .transparency: [0, 1, 2, -1]
                case .mask: [0, 1, 2, -1, -2]
                }
            }
        }
    }

    static func checkCanvas(width: Int, height: Int) throws {
        guard (1...30_000).contains(width), (1...30_000).contains(height) else {
            throw PhotoCheckError("PSD最大画幅为30,000 × 30,000像素。")
        }
    }

    static func write(to url: URL, width: Int, height: Int, layers: [Layer],
                      hasAlpha: Bool, merged: (Int, Int) -> SIMD4<Float>,
                      profile: Data, xmp: Data, exif: Data?) throws {
        try checkCanvas(width: width, height: height)
        guard !layers.isEmpty, layers.count <= Int16.max else {
            throw PhotoCheckError("PSD图层数超出格式范围。")
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".BalloonBox-\(UUID()).psd")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw PhotoCheckError("无法在所选目录创建PSD。")
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? output.close() }

        var header = Data("8BPS".utf8)
        header.psdInteger(UInt16(1))
        header.append(Data(count: 6))
        header.psdInteger(UInt16(hasAlpha ? 4 : 3))
        header.psdInteger(UInt32(height))
        header.psdInteger(UInt32(width))
        header.psdInteger(UInt16(32))
        header.psdInteger(UInt16(3)) // RGB
        header.psdInteger(UInt32(0)) // Color mode data
        var resources = Data()
        resources.psdResource(1039, value: profile)
        if let exif { resources.psdResource(1058, value: exif) }
        resources.psdResource(1060, value: xmp)
        var version = Data()
        version.psdInteger(UInt32(1))
        version.append(1) // Has merged preview
        version.psdUnicode("BalloonBox")
        version.psdUnicode("BalloonBox")
        version.psdInteger(UInt32(1))
        resources.psdResource(1057, value: version)
        header.psdInteger(UInt32(resources.count))
        header.append(resources)
        try output.write(contentsOf: header)

        let sectionStart = try output.offset()
        var section = Data(count: 12) // Section length, empty primary layer info, empty global layer mask
        section.psdTag("Lr32", value: Data())
        section.psdInteger(hasAlpha ? -Int16(layers.count) : Int16(layers.count))
        try output.write(contentsOf: section)
        let layerInfoStart = sectionStart + 24
        var lengthOffsets: [[UInt64]] = []
        for (index, layer) in layers.enumerated() {
            let offset = try output.offset()
            let record = layerRecord(layer, id: index + 1)
            lengthOffsets.append(layer.coverage.channels.indices.map { offset + 20 + UInt64(6 * $0) })
            try output.write(contentsOf: record)
        }
        let zipCode = Data([0, 2])
        func writeStream(_ stream: ZipStream) throws -> UInt64 {
            let start = try output.offset()
            try output.write(contentsOf: zipCode)
            try stream.write(to: output)
            return try checkedOffset(output) - start
        }
        for (layer, lengthPositions) in zip(layers, lengthOffsets) {
            let masked = try layer.prepareMask?()
            // The layer's pixel and mask closures only read data that is complete once `prepareMask` returns.
            let shared = ReadOnlyLayer(layer: layer, masked: masked)
            let streams = try zipStreams(channels: layer.coverage.channels, bounds: layer.bounds, separate: true) { x, y in
                if let masked = shared.masked {
                    let pixel = masked(x, y)
                    return (pixel.source, pixel.mask)
                }
                let value = shared.layer.pixel(x, y)
                guard shared.layer.coverage == .mask else { return (value, value.w) }
                return (SIMD4(value.x, value.y, value.z, value.w > 0 ? 1 : 0), value.w)
            }
            for (stream, lengthPosition) in zip(streams, lengthPositions) {
                let length = try writeStream(stream)
                try patchLength(length, at: lengthPosition, output: output, end: try output.offset())
            }
        }
        let layerInfoLength = try output.offset() - layerInfoStart
        // The nested layer info payload is even. Global tagged blocks align to four bytes.
        let layerPadding = (4 - layerInfoLength % 4) % 4
        try output.write(contentsOf: Data(count: Int(layerPadding)))
        if hasAlpha { try output.write(contentsOf: Data("8BIMMt32".utf8) + Data(count: 4)) }
        let endOfSection = try output.offset()
        try patchLength(layerInfoLength + layerPadding, at: layerInfoStart - 4, output: output, end: endOfSection)
        try patchLength(endOfSection - sectionStart - 4, at: sectionStart, output: output, end: endOfSection)

        let frame = PhotoPixelBounds(top: 0, left: 0, bottom: height, right: width)
        let composite = try withoutActuallyEscaping(merged) { merged in
            let shared = ReadOnlyPixels(pixel: merged)
            return try zipStreams(channels: hasAlpha ? [0, 1, 2, -1] : [0, 1, 2], bounds: frame, separate: false) { x, y in
                (shared.pixel(x, y), 0)
            }
        }
        _ = try writeStream(composite[0])
        try output.close()
        try Task.checkCancellation()
        let status = temporary.withUnsafeFileSystemRepresentation { source in
            url.withUnsafeFileSystemRepresentation { destination in Darwin.rename(source, destination) }
        }
        guard status == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    private static func layerRecord(_ layer: Layer, id: Int) -> Data {
        var data = Data()
        layer.bounds.write(to: &data)
        data.psdInteger(UInt16(layer.coverage.channels.count))
        for channel in layer.coverage.channels {
            data.psdInteger(channel)
            data.psdInteger(UInt32(0)) // Patched after the channel is written.
        }
        data.append(contentsOf: "8BIMnorm".utf8)
        data.append(contentsOf: [255, 0, layer.hidden ? 2 : 0, 0])
        var extra = Data()
        if layer.coverage == .mask {
            extra.psdInteger(UInt32(20))
            layer.bounds.write(to: &extra)
            extra.append(contentsOf: [0, 0, 0, 0]) // Black outside, enabled user mask.
        } else {
            extra.psdInteger(UInt32(0))
        }
        extra.psdInteger(UInt32(0)) // Blending ranges
        let fallback = Data((layer.name.data(using: .macOSRoman, allowLossyConversion: true) ?? Data()).prefix(255))
        extra.append(UInt8(fallback.count))
        extra.append(fallback)
        extra.append(Data(count: (4 - (fallback.count + 1) % 4) % 4))
        var unicode = Data()
        unicode.psdUnicode(layer.name)
        extra.psdTag("luni", value: unicode)
        var layerID = Data()
        layerID.psdInteger(UInt32(id))
        extra.psdTag("lyid", value: layerID)
        data.psdInteger(UInt32(extra.count))
        data.append(extra)
        return data
    }

    private static func checkedOffset(_ output: FileHandle) throws -> UInt64 {
        let offset = try output.offset()
        guard offset <= 2_147_483_647 else {
            throw PhotoCheckError("输出已超过PSD的2 GB格式上限。")
        }
        return offset
    }

    private static func patchLength(_ length: UInt64, at offset: UInt64, output: FileHandle, end: UInt64) throws {
        var field = Data()
        field.psdInteger(UInt32(length))
        try output.seek(toOffset: offset)
        try output.write(contentsOf: field)
        try output.seek(toOffset: end)
    }

    /// One ZIP (zlib) stream, held as independently compressed pieces in order.
    fileprivate struct ZipStream {
        var pieces: [Data] = []
        var adler: UInt = 1
        var byteCount = 0

        func write(to output: FileHandle) throws {
            try output.write(contentsOf: Data([0x78, 0x01])) // Deflate, 32 KB window, fastest level: zlib's own header.
            for piece in pieces { try output.write(contentsOf: piece) }
            var trailer = Data()
            trailer.psdInteger(UInt32(adler))
            try output.write(contentsOf: trailer)
        }
    }

    /// Rows per compressed piece: about 512 KB of one channel, so a full-size channel splits across every core.
    private static func rowsPerPiece(width: Int) -> Int { max(1, (1 << 19) / max(1, width * 4)) }

    /// The ZIP streams of `channels` over `bounds`: one per channel when `separate` (a layer's channels), else one
    /// for all channels one after another (the merged image). Each band of rows is sampled once for all channels
    /// and compressed on its own core, as pigz does: every piece is a raw deflate run ending on a byte boundary
    /// (sync flush), the stream's last piece ends it, and the Adler-32 checksums combine in order. The split
    /// depends only on the bounds, so the same pixels always give the same bytes.
    private static func zipStreams(channels: [Int16], bounds: PhotoPixelBounds, separate: Bool,
                                   sample: @escaping (Int, Int) -> (SIMD4<Float>, Float)) throws -> [ZipStream] {
        let width = max(0, bounds.right - bounds.left), height = max(0, bounds.bottom - bounds.top)
        let rows = rowsPerPiece(width: width)
        let bands = max(1, (height + rows - 1) / rows)
        // Where each channel's value comes from: colour and alpha components, or 4 for the editable mask.
        let components = channels.map { $0 >= 0 ? Int($0) : ($0 == -1 ? 3 : 4) }
        let count = channels.count
        let sampler = ReadOnlySampler(sample: sample)
        var pieces = [Result<(Data, UInt), Error>](repeating: .failure(CancellationError()), count: bands * count)
        withUnsafeCurrentTask { task in
            pieces.withUnsafeMutableBufferPointer { results in
                let results = UncheckedSendableBuffer(results)
                DispatchQueue.concurrentPerform(iterations: bands) { band in
                    let top = bounds.top + band * rows, bottom = min(bounds.bottom, top + rows)
                    let plane = (bottom - top) * width
                    var planes = [UInt32](repeating: 0, count: plane * count)
                    let sampled: Result<Void, Error> = planes.withUnsafeMutableBufferPointer { planes in
                        for y in top..<bottom {
                            if task?.isCancelled ?? false { return .failure(CancellationError()) }
                            let row = (y - top) * width
                            for x in bounds.left..<bounds.right {
                                let (color, mask) = sampler.sample(x, y)
                                let values = SIMD8<Float>(color.x, color.y, color.z, color.w, mask, 0, 0, 0)
                                let pixel = row + x - bounds.left
                                for (index, component) in components.enumerated() {
                                    planes[index * plane + pixel] = values[component].bitPattern.bigEndian
                                }
                            }
                        }
                        return .success(())
                    }
                    planes.withUnsafeBytes { bytes in
                        for index in 0..<count {
                            let last = band == bands - 1 && (separate || index == count - 1)
                            let start = index * plane * 4
                            results.buffer[band * count + index] = sampled.flatMap { _ in
                                Result { try deflatePiece(UnsafeRawBufferPointer(rebasing: bytes[start..<(start + plane * 4)]),
                                                          final: last) }
                            }
                        }
                    }
                }
            }
        }
        try Task.checkCancellation()
        var streams = [ZipStream](repeating: ZipStream(), count: separate ? count : 1)
        // Streams run channel by channel; within a channel, band by band.
        for index in 0..<count {
            let stream = separate ? index : 0
            for band in 0..<bands {
                let (data, adler) = try pieces[band * count + index].get()
                let length = (min(bounds.bottom, bounds.top + (band + 1) * rows) - bounds.top - band * rows) * width * 4
                streams[stream].pieces.append(data)
                streams[stream].adler = adler32_combine(streams[stream].adler, adler, max(0, length))
                streams[stream].byteCount += data.count
                // The file's 2 GB limit, checked before the whole stream is held.
                guard streams[stream].byteCount <= 2_147_483_647 else { throw PhotoCheckError("输出已超过PSD的2 GB格式上限。") }
            }
        }
        return streams
    }

    /// One piece of a ZIP stream: `bytes` as raw deflate at the fastest level, ending with a sync flush (or the end
    /// of the stream when `final`), and its Adler-32.
    private static func deflatePiece(_ bytes: UnsafeRawBufferPointer, final: Bool) throws -> (Data, UInt) {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_BEST_SPEED, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, zlibVersion(),
                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw PhotoCheckError("无法启动PSD通道压缩。")
        }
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
            guard status == Z_OK || status == Z_BUF_ERROR else { throw PhotoCheckError("无法压缩PSD通道。") }
            if !final, left > 0, stream.avail_in == 0 { break }
        }
        output.count = produced
        return (output, adler32(1, input, UInt32(bytes.count)))
    }
}

/// A layer whose channels compress on worker threads: its closures read only immutable captured pixels.
private struct ReadOnlyLayer: @unchecked Sendable {
    let layer: PhotoPSD.Layer
    let masked: ((Int, Int) -> PhotoPSD.Layer.MaskedPixel)?
}

/// The merged image's pixels, read on worker threads from immutable captured frames.
private struct ReadOnlyPixels: @unchecked Sendable {
    let pixel: (Int, Int) -> SIMD4<Float>
}

/// A stream's channel values, read on worker threads.
private struct ReadOnlySampler: @unchecked Sendable {
    let sample: (Int, Int) -> (SIMD4<Float>, Float)
}

private extension Data {
    mutating func psdInteger<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    mutating func psdUnicode(_ value: String) {
        psdInteger(UInt32(value.utf16.count))
        for unit in value.utf16 { psdInteger(unit) }
    }

    mutating func psdTag(_ key: String, value: Data) {
        append(contentsOf: "8BIM".utf8)
        append(contentsOf: key.utf8)
        psdInteger(UInt32(value.count))
        append(value)
        if !value.count.isMultiple(of: 2) { append(0) }
    }

    mutating func psdResource(_ id: UInt16, value: Data) {
        append(contentsOf: "8BIM".utf8)
        psdInteger(id)
        append(contentsOf: [0, 0]) // Empty Pascal resource name with padding
        psdInteger(UInt32(value.count))
        append(value)
        if !value.count.isMultiple(of: 2) { append(0) }
    }
}

private extension PhotoPixelBounds {
    func write(to data: inout Data) {
        for edge in [top, left, bottom, right] { data.psdInteger(Int32(edge)) }
    }
}
