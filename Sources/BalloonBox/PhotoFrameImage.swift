import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Metal
import Synchronization

/// One rendered photography frame as the photography pane shows it (BX-41 stage 4, BB-D28).
///
/// The premultiplied extended-linear Display P3 pixels sit in a shared Metal buffer that `PhotoFrameView`
/// presents directly: HDR tagged with the frame's headroom, SDR through the Core Image tone curve sampled for that
/// headroom (`PhotoSDRToneCurve`). The HDR master that saves and exports read is made exactly as before
/// (`PhotoOutput.presentationImage`), but only when something reads it; so is the SDR CGImage.
final class PhotoFrameImage: @unchecked Sendable {
    let width: Int
    let height: Int
    /// The pixels, `width * 8` bytes a row, top row first. Nil without a Metal device.
    let pixels: MTLBuffer?
    /// The headroom CG calculates for these pixels (`calculatedContentHeadroom`): the largest BT.2020 component of
    /// any unpremultiplied pixel, at least 0. Above 1 the master is tagged with it and SDR maps down from it.
    let headroom: Float
    /// The untagged extended-linear image the master is made from, as the renderer made it.
    private let linear: @Sendable () throws -> CGImage
    private let sdrIsMaster: Bool
    private let bufferLease: PhotoFrameBufferRing.Lease?
    private let derived = Mutex<Derived>(Derived())

    private struct Derived: @unchecked Sendable {
        var master: CGImage?
        var sdr: CGImage?
    }

    private init(width: Int, height: Int, pixels: MTLBuffer?, headroom: Float, sdrIsMaster: Bool = false,
                 bufferLease: PhotoFrameBufferRing.Lease? = nil, linear: @escaping @Sendable () throws -> CGImage) {
        self.width = width
        self.height = height
        self.pixels = pixels
        self.headroom = headroom
        self.sdrIsMaster = sdrIsMaster
        self.bufferLease = bufferLease
        self.linear = linear
    }

    func retainForGPU(_ commands: MTLCommandBuffer) {
        bufferLease?.retainGPU(on: commands)
    }

    /// The device frames are presented on. The preview renderer's buffers come from the same system device.
    static let device: MTLDevice? = MTLCreateSystemDefaultDevice()

    /// A frame for exports and other readers that never present it: the master is made now, as before.
    static func master(_ linear: CGImage) throws -> PhotoFrameImage {
        let master = try PhotoOutput.presentationImage(linear, hdrEnabled: true)
        let frame = PhotoFrameImage(width: master.width, height: master.height, pixels: nil,
                                    headroom: Float(master.contentHeadroom), sdrIsMaster: true) { linear }
        frame.derived.withLock { $0.master = master }
        return frame
    }

    /// A frame to present, from the renderer's pixels. They are copied into a shared Metal buffer while their
    /// headroom is measured, in row bands run concurrently.
    static func display(_ image: LinearPhotoImage) throws -> PhotoFrameImage {
        let (width, height) = (image.width, image.height)
        let count = width * height
        guard count > 0, let acquired = PhotoFramePresenter.bufferRing?.acquire(length: count * 8) else {
            let headroom = image.withUnsafeStorage { Self.headroom(of: $0, width: width, height: height) }
            return PhotoFrameImage(width: width, height: height, pixels: nil, headroom: headroom) { try image.cgImage() }
        }
        let buffer = acquired.buffer
        let target = buffer.contents()
        let headroom = image.withUnsafeStorage { stored -> Float in
            precondition(stored.count == count)
            let source = UnsafeRawPointer(stored.baseAddress!)
            return fillMeasuring(width: width, height: height, pixel: { widened(stored[$0]) }) { rows in
                let start = rows.lowerBound * width * 8
                (target + start).copyMemory(from: source + start, byteCount: rows.count * width * 8)
            }
        }
        return presented(buffer: buffer, lease: acquired.lease, width: width, height: height, headroom: headroom)
    }

    /// A frame to present from a shared buffer that already holds its stored pixels, such as the GPU preview's
    /// read-back target. The buffer must not change afterwards.
    static func display(buffer: MTLBuffer, width: Int, height: Int) -> PhotoFrameImage {
        let count = width * height
        precondition(buffer.length >= count * 8)
        let stored = UnsafeBufferPointer(start: buffer.contents().bindMemory(to: SIMD4<Float16>.self, capacity: count), count: count)
        return presented(buffer: buffer, lease: nil, width: width, height: height,
                         headroom: Self.headroom(of: stored, width: width, height: height))
    }

    private static func presented(buffer: MTLBuffer, lease: PhotoFrameBufferRing.Lease?,
                                  width: Int, height: Int, headroom: Float) -> PhotoFrameImage {
        let count = width * height
        let held = UncheckedSendable(buffer)
        return PhotoFrameImage(width: width, height: height, pixels: buffer, headroom: headroom, bufferLease: lease) {
            // The same image `LinearPhotoImage.cgImage()` makes from these pixels.
            try LinearPhotoImage.cgImage(width: width, height: height,
                                         copying: UnsafeRawBufferPointer(start: held.value.contents(), count: count * 8))
        }
    }

    /// A frame to present from an extended-linear Display P3 image, such as the lens's 32-bit result. Its
    /// master is made from that image itself; the presented pixels are its values as half floats.
    static func display(_ linear: CGImage) throws -> PhotoFrameImage {
        let (width, height) = (linear.width, linear.height)
        let floats = linear.bitsPerComponent == 32 && linear.bitsPerPixel == 128 && linear.bytesPerRow == width * 16 &&
            linear.bitmapInfo.contains(.floatComponents) && linear.alphaInfo == .premultipliedLast &&
            linear.byteOrderInfo == .order32Little && linear.colorSpace?.name == CGColorSpace.extendedLinearDisplayP3
        let data = floats ? linear.dataProvider?.data : nil
        guard let data, CFDataGetLength(data) >= width * height * 16,
              let acquired = PhotoFramePresenter.bufferRing?.acquire(length: width * height * 8) else {
            // Any other layout converts as the renderer's own raster conversion does.
            let image = try LinearPhotoImage(linear)
            let frame = try display(image)
            return PhotoFrameImage(width: width, height: height, pixels: frame.pixels, headroom: frame.headroom,
                                   bufferLease: frame.bufferLease) { linear }
        }
        let buffer = acquired.buffer
        let count = width * height
        let source = UnsafeBufferPointer(start: UnsafeRawPointer(CFDataGetBytePtr(data)!).bindMemory(to: SIMD4<Float>.self, capacity: count),
                                         count: count)
        let target = UncheckedSendableBuffer(UnsafeMutableBufferPointer(
            start: buffer.contents().bindMemory(to: SIMD4<Float16>.self, capacity: count), count: count))
        let headroom = fillMeasuring(width: width, height: height, pixel: { source[$0] }) { rows in
            for index in (rows.lowerBound * width)..<(rows.upperBound * width) {
                target.buffer[index] = LinearPhotoImage.stored(source[index])
            }
        }
        return PhotoFrameImage(width: width, height: height, pixels: buffer, headroom: headroom,
                               bufferLease: acquired.lease) { linear }
    }

    /// The HDR master, tagged with its headroom: what saves, exports and checks read.
    var master: CGImage {
        get throws {
            if let made = derived.withLock({ $0.master }) { return made }
            let made = try PhotoOutput.presentationImage(linear(), hdrEnabled: true)
            return derived.withLock { derived in
                if let master = derived.master { return master }
                derived.master = made
                return made
            }
        }
    }

    /// The SDR CGImage the pane used to show, made on first use with the same Core Image conversion.
    var sdr: CGImage {
        get throws {
            let master = try master
            if sdrIsMaster { return master }
            if let made = derived.withLock({ $0.sdr }) { return made }
            let made = try PhotoOutput.presentationImage(master, hdrEnabled: false)
            return derived.withLock { derived in
                if let sdr = derived.sdr { return sdr }
                derived.sdr = made
                return made
            }
        }
    }

    func image(hdrEnabled: Bool) throws -> CGImage { try hdrEnabled ? master : sdr }

    /// `master` for readers that cannot fail. Frames that are saved make their master while rendering and throw
    /// there; for a display frame, a failure here (an allocation failure) shows the untagged pixels instead.
    var masterImage: CGImage {
        do {
            return try master
        } catch {
            PhotoGPU.log("frame master unavailable: \(error)")
            if let linear = try? linear() { return linear }
            preconditionFailure("A rendered frame has no image: \(error.localizedDescription)")
        }
    }

    /// `sdr` for readers that cannot fail; the master stands in if the SDR conversion fails.
    var sdrImage: CGImage {
        do {
            return try sdr
        } catch {
            PhotoGPU.log("frame SDR image unavailable: \(error)")
            return masterImage
        }
    }

    // MARK: - Headroom

    /// CG's matrix from linear Display P3 to linear BT.2020, measured from `calculatedContentHeadroom`.
    static let toBT2020: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) = (
        [0.7538269, 0.1986032, 0.0475698], [0.0457511, 0.9417547, 0.0124941], [-0.0012097, 0.0176101, 0.9835996]
    )

    static func headroom(of stored: UnsafeBufferPointer<SIMD4<Float16>>, width: Int, height: Int) -> Float {
        headroom(width: width, height: height) { widened(stored[$0]) }
    }

    static func headroom(of pixels: UnsafeBufferPointer<SIMD4<Float>>, width: Int, height: Int) -> Float {
        headroom(width: width, height: height) { pixels[$0] }
    }

    /// Component by component, as `LinearPhotoImage`'s subscript: the generic SIMD conversion is about six times slower.
    @inline(__always)
    private static func widened(_ value: SIMD4<Float16>) -> SIMD4<Float> {
        SIMD4<Float>(Float(value.x), Float(value.y), Float(value.z), Float(value.w))
    }

    private static func headroom(width: Int, height: Int, pixel: (Int) -> SIMD4<Float>) -> Float {
        guard width > 0, height > 0 else { return 0 }
        let grid = HeadroomTaps(width: width, height: height)
        return grid.largest(rows: 0..<grid.rows, pixel: pixel)
    }

    /// Calls `fill` once for each band of pixel rows, the bands run concurrently, and measures the headroom of
    /// `pixel` alongside. Each band takes the largest measure of its own tap rows and the frame the largest of those,
    /// so the headroom is the same value as measured serially.
    private static func fillMeasuring(width: Int, height: Int, pixel: (Int) -> SIMD4<Float>,
                                      fill: (Range<Int>) -> Void) -> Float {
        guard width > 0, height > 0 else { return 0 }
        let grid = HeadroomTaps(width: width, height: height)
        let bands = max(1, min(32, width * height / 65536, height, grid.rows))
        var largest = [Float](repeating: 0, count: bands)
        largest.withUnsafeMutableBufferPointer { results in
            let results = UncheckedSendableBuffer(results)
            withoutActuallyEscaping(pixel) { pixel in
                withoutActuallyEscaping(fill) { fill in
                    let shared = UncheckedSendable((pixel: pixel, fill: fill))
                    DispatchQueue.concurrentPerform(iterations: bands) { band in
                        shared.value.fill((band * height / bands)..<((band + 1) * height / bands))
                        results.buffer[band] = grid.largest(rows: (band * grid.rows / bands)..<((band + 1) * grid.rows / bands),
                                                            pixel: shared.value.pixel)
                    }
                }
            }
        }
        return largest.max() ?? 0
    }
}

/// As CG's `calculatedContentHeadroom`, measured from its results: CG reads the image at most 256 samples a side,
/// one bilinear tap at the centre of each f×f cell (f the smallest power of two that fits, so a tap averages the
/// 2×2 premultiplied pixels around the centre, edges clamped), unpremultiplies, and takes the largest BT.2020
/// component over all taps, at least 0.
private struct HeadroomTaps {
    let width: Int
    let height: Int
    let factor: Int
    let columns: Int
    let rows: Int

    init(width: Int, height: Int) {
        var factor = 1
        while (width + factor - 1) / factor > 256 || (height + factor - 1) / factor > 256 { factor *= 2 }
        self.width = width
        self.height = height
        self.factor = factor
        columns = (width + factor - 1) / factor
        rows = (height + factor - 1) / factor
    }

    /// The largest BT.2020 component over the taps of these tap rows, at least 0.
    func largest(rows taps: Range<Int>, pixel: (Int) -> SIMD4<Float>) -> Float {
        let (r0, r1, r2) = PhotoFrameImage.toBT2020
        var best: Float = 0
        for row in taps {
            let y0 = factor == 1 ? row : min(row * factor + factor / 2 - 1, height - 1)
            let y1 = factor == 1 ? row : min(y0 + 1, height - 1)
            for column in 0..<columns {
                let x0 = factor == 1 ? column : min(column * factor + factor / 2 - 1, width - 1)
                let x1 = factor == 1 ? column : min(x0 + 1, width - 1)
                var value = pixel(y0 * width + x0)
                if factor > 1 {
                    let top = (value + pixel(y0 * width + x1)) * 0.5
                    let bottom = (pixel(y1 * width + x0) + pixel(y1 * width + x1)) * 0.5
                    value = (top + bottom) * 0.5
                }
                var rgb = SIMD3(value.x, value.y, value.z)
                if value.w != 1 {
                    guard value.w > 0 else { continue }
                    rgb /= value.w
                }
                let measure = max((r0 * rgb).sum(), (r1 * rgb).sum(), (r2 * rgb).sum())
                if measure > best { best = measure }
            }
        }
        return best
    }
}

private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Core Image's `CIToneMapHeadroom` from a frame's headroom down to SDR, as the SDR CGImage applied it, sampled
/// for the presentation shader. The filter scales each unpremultiplied colour by f(m)/m, where m is the largest
/// BT.2020 component (the measure of `PhotoFrameImage.headroom`) and f a global curve that reaches 1 at the
/// headroom. The table holds f(m)/m at m = headroom·(i/(count−1))², dense near black where the curve bends most.
enum PhotoSDRToneCurve {
    static let count = 1024
    private struct Entry: @unchecked Sendable {
        let headroom: UInt32
        let table: MTLBuffer
    }
    private static let cache = Mutex<[Entry]>([])
    private static let context = Mutex<CIContext?>(nil)

    /// The sampled curve for frames of this headroom, made once and kept for the last few headrooms.
    static func table(headroom: Float, device: MTLDevice) -> MTLBuffer? {
        guard headroom > 1 else { return nil }
        let key = headroom.bitPattern
        if let entry = cache.withLock({ $0.first { $0.headroom == key } }) { return entry.table }
        let ratios = sample(headroom: headroom)
        guard ratios.count == count, let table = device.makeBuffer(bytes: ratios, length: count * 4, options: .storageModeShared) else {
            return nil
        }
        let entry = Entry(headroom: key, table: table)
        cache.withLock { entries in
            entries.removeAll { $0.headroom == key }
            entries.insert(entry, at: 0)
            if entries.count > 8 { entries.removeLast() }
        }
        return table
    }

    /// Where table entry `index` samples the curve.
    static func measure(_ index: Int, headroom: Float) -> Float {
        // The first entry stands for the linear toe below the first sample.
        let t = index == 0 ? Float(0.25) / Float(count - 1) : Float(index) / Float(count - 1)
        return headroom * t * t
    }

    private static func sample(headroom: Float) -> [Float] {
        let space = LinearPhotoImage.colorSpace
        let grays = (0..<count).map { index -> SIMD4<Float> in
            let m = measure(index, headroom: headroom)
            return SIMD4(m, m, m, 1)
        }
        let input = CIImage(bitmapData: grays.withUnsafeBytes { Data($0) }, bytesPerRow: count * 16,
                            size: CGSize(width: count, height: 1), format: .RGBAf, colorSpace: space)
        let toneMap = CIFilter.toneMapHeadroom()
        toneMap.inputImage = input
        toneMap.sourceHeadroom = headroom
        toneMap.targetHeadroom = 1
        guard let output = toneMap.outputImage else { return [] }
        var mapped = [SIMD4<Float>](repeating: .zero, count: count)
        context.withLock { context in
            let renderer = context ?? CIContext(options: [.workingColorSpace: space, .workingFormat: CIFormat.RGBAf.rawValue,
                                                          .cacheIntermediates: false])
            context = renderer
            mapped.withUnsafeMutableBytes { bytes in
                renderer.render(output, toBitmap: bytes.baseAddress!, rowBytes: count * 16,
                                bounds: CGRect(x: 0, y: 0, width: count, height: 1), format: .RGBAf, colorSpace: space)
            }
        }
        // A gray's BT.2020 measure is its value to within 2e-7.
        return (0..<count).map { index in
            let m = measure(index, headroom: headroom)
            return mapped[index].y / m
        }
    }
}
