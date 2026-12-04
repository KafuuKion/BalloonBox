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
        for (layer, lengthPositions) in zip(layers, lengthOffsets) {
            let masked = try layer.prepareMask?()
            // Each channel is its own ZIP stream, so a layer's channels compress on separate cores into memory and are
            // written in order: the same bytes as compressing them one after another.
            let channels = layer.coverage.channels
            // The layer's pixel and mask closures only read data that is complete once `prepareMask` returns.
            let shared = ReadOnlyLayer(layer: layer, masked: masked)
            var streams = [Result<Data, Error>](repeating: .success(Data()), count: channels.count)
            withUnsafeCurrentTask { task in
                streams.withUnsafeMutableBufferPointer { results in
                    let results = UncheckedSendableBuffer(results)
                    DispatchQueue.concurrentPerform(iterations: channels.count) { index in
                        let layer = shared.layer, masked = shared.masked
                        results.buffer[index] = Result {
                            try zipped(channels[index], bounds: layer.bounds,
                                       cancelled: { task?.isCancelled ?? false }) { channel, x, y in
                                let component = channel >= 0 ? Int(channel) : 3
                                if let masked {
                                    let pixel = masked(x, y)
                                    return channel == -2 ? pixel.mask : pixel.source[component]
                                }
                                let value = layer.pixel(x, y)[component]
                                return layer.coverage == .mask && channel == -1 ? (value > 0 ? 1 : 0) : value
                            }
                        }
                    }
                }
            }
            for (stream, lengthPosition) in zip(streams, lengthPositions) {
                let start = try output.offset()
                try output.write(contentsOf: zipCode)
                try output.write(contentsOf: try stream.get())
                let end = try checkedOffset(output)
                try patchLength(end - start, at: lengthPosition, output: output, end: end)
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

        try output.write(contentsOf: zipCode)
        let frame = PhotoPixelBounds(top: 0, left: 0, bottom: height, right: width)
        try zipRows(channels: hasAlpha ? [0, 1, 2, -1] : [0, 1, 2], bounds: frame, sample: { channel, x, y in
            merged(x, y)[channel >= 0 ? Int(channel) : 3]
        }, emit: { bytes in
            try output.write(contentsOf: Data(bytes))
            _ = try checkedOffset(output)
        })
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

    /// One ZIP stream of `channels` over `bounds` in memory, for a layer channel compressed on a worker thread.
    /// `cancelled` reads the writer's task, which a worker thread does not have.
    private static func zipped(_ channel: Int16, bounds: PhotoPixelBounds, cancelled: () -> Bool,
                               sample: (Int16, Int, Int) -> Float) throws -> Data {
        var compressed = Data()
        try zipRows(channels: [channel], bounds: bounds, cancelled: cancelled, sample: sample) { bytes in
            compressed.append(contentsOf: bytes)
            // The file's 2 GB limit, checked as the stream grows rather than once it is written.
            guard compressed.count <= 2_147_483_647 else { throw PhotoCheckError("输出已超过PSD的2 GB格式上限。") }
        }
        return compressed
    }

    /// One ZIP stream of `channels` over `bounds`, row by row, handing each compressed chunk to `emit`.
    private static func zipRows(channels: [Int16], bounds: PhotoPixelBounds, cancelled: () -> Bool = { Task.isCancelled },
                                sample: (Int16, Int, Int) -> Float, emit: (UnsafeRawBufferPointer) throws -> Void) throws {
        var stream = z_stream()
        guard deflateInit_(&stream, Z_BEST_SPEED, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw PhotoCheckError("无法启动PSD通道压缩。")
        }
        defer { deflateEnd(&stream) }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)

        func pump(_ flush: Int32) throws {
            repeat {
                let (status, count) = buffer.withUnsafeMutableBufferPointer { output -> (Int32, Int) in
                    stream.next_out = output.baseAddress
                    stream.avail_out = UInt32(output.count)
                    let status = deflate(&stream, flush)
                    return (status, output.count - Int(stream.avail_out))
                }
                if count > 0 {
                    try buffer.withUnsafeBytes { bytes in try emit(UnsafeRawBufferPointer(rebasing: bytes.prefix(count))) }
                }
                guard status == Z_OK || status == Z_STREAM_END else { throw PhotoCheckError("无法压缩PSD通道。") }
                if status == Z_STREAM_END { return }
            } while flush == Z_FINISH || stream.avail_in > 0
        }

        var row = [UInt32](repeating: 0, count: bounds.right - bounds.left)
        for channel in channels {
            for y in bounds.top..<bounds.bottom {
                if cancelled() { throw CancellationError() }
                for x in bounds.left..<bounds.right {
                    row[x - bounds.left] = sample(channel, x, y).bitPattern.bigEndian
                }
                try row.withUnsafeMutableBytes { bytes in
                    stream.next_in = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self)
                    stream.avail_in = UInt32(bytes.count)
                    try pump(Z_NO_FLUSH)
                }
            }
        }
        try pump(Z_FINISH)
    }
}

/// A layer whose channels compress on worker threads: its closures read only immutable captured pixels.
private struct ReadOnlyLayer: @unchecked Sendable {
    let layer: PhotoPSD.Layer
    let masked: ((Int, Int) -> PhotoPSD.Layer.MaskedPixel)?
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
