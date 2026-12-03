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
    private let derived = Mutex<Derived>(Derived())

    private struct Derived: @unchecked Sendable {
        var master: CGImage?
        var sdr: CGImage?
    }

    private init(width: Int, height: Int, pixels: MTLBuffer?, headroom: Float, sdrIsMaster: Bool = false,
                 linear: @escaping @Sendable () throws -> CGImage) {
        self.width = width
        self.height = height
        self.pixels = pixels
        self.headroom = headroom
        self.sdrIsMaster = sdrIsMaster
        self.linear = linear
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

    /// A frame to present, from the renderer's pixels. They are copied into a shared Metal buffer.
    static func display(_ image: LinearPhotoImage) throws -> PhotoFrameImage {
        let (width, height) = (image.width, image.height)
        let buffer = image.withUnsafeStorage { stored -> MTLBuffer? in
            guard let base = stored.baseAddress else { return nil }
            return device?.makeBuffer(bytes: base, length: stored.count * 8, options: .storageModeShared)
        }
        guard let buffer else {
            let headroom = image.withUnsafeStorage { Self.headroom(of: $0) }
            return PhotoFrameImage(width: width, height: height, pixels: nil, headroom: headroom) { try image.cgImage() }
        }
        return display(buffer: buffer, width: width, height: height)
    }

    /// A frame to present from a shared buffer that already holds its stored pixels, such as the GPU preview's
    /// read-back target. The buffer must not change afterwards.
    static func display(buffer: MTLBuffer, width: Int, height: Int) -> PhotoFrameImage {
        let count = width * height
        precondition(buffer.length >= count * 8)
        let stored = UnsafeBufferPointer(start: buffer.contents().bindMemory(to: SIMD4<Float16>.self, capacity: count), count: count)
        let headroom = Self.headroom(of: stored)
        let held = UncheckedSendable(buffer)
        return PhotoFrameImage(width: width, height: height, pixels: buffer, headroom: headroom) {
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
        guard let device, let data, CFDataGetLength(data) >= width * height * 16,
              let buffer = device.makeBuffer(length: width * height * 8, options: .storageModeShared) else {
            // Any other layout converts as the renderer's own raster conversion does.
            let image = try LinearPhotoImage(linear)
            let frame = try display(image)
            return PhotoFrameImage(width: width, height: height, pixels: frame.pixels, headroom: frame.headroom) { linear }
        }
        let count = width * height
        let source = UnsafeBufferPointer(start: UnsafeRawPointer(CFDataGetBytePtr(data)!).bindMemory(to: SIMD4<Float>.self, capacity: count),
                                         count: count)
        let target = UncheckedSendableBuffer(UnsafeMutableBufferPointer(
            start: buffer.contents().bindMemory(to: SIMD4<Float16>.self, capacity: count), count: count))
        let bands = max(1, min(32, count / 65536))
        DispatchQueue.concurrentPerform(iterations: bands) { band in
            for index in (band * count / bands)..<((band + 1) * count / bands) {
                target.buffer[index] = LinearPhotoImage.stored(source[index])
            }
        }
        return PhotoFrameImage(width: width, height: height, pixels: buffer, headroom: Self.headroom(of: source)) { linear }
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

    static func headroom(of stored: UnsafeBufferPointer<SIMD4<Float16>>) -> Float {
        headroom(count: stored.count) { SIMD4<Float>(stored[$0]) }
    }

    static func headroom(of pixels: UnsafeBufferPointer<SIMD4<Float>>) -> Float {
        headroom(count: pixels.count) { pixels[$0] }
    }

    /// As `calculatedContentHeadroom`: the largest BT.2020 component of the unpremultiplied pixels, at least 0.
    private static func headroom(count: Int, pixel: (Int) -> SIMD4<Float>) -> Float {
        let (r0, r1, r2) = toBT2020
        let bands = max(1, min(64, count / 65536))
        var maxima = [Float](repeating: 0, count: bands)
        maxima.withUnsafeMutableBufferPointer { storage in
            let output = UncheckedSendableBuffer(storage)
            withoutActuallyEscaping(pixel) { pixel in
                let read = UncheckedSendable(pixel)
                DispatchQueue.concurrentPerform(iterations: bands) { band in
                    var best: Float = 0
                    for index in (band * count / bands)..<((band + 1) * count / bands) {
                        let value = read.value(index)
                        var rgb = SIMD3(value.x, value.y, value.z)
                        if value.w != 1 {
                            guard value.w > 0 else { continue }
                            rgb /= value.w
                        }
                        let measure = max((r0 * rgb).sum(), (r1 * rgb).sum(), (r2 * rgb).sum())
                        if measure > best { best = measure }
                    }
                    output.buffer[band] = best
                }
            }
        }
        return maxima.max() ?? 0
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
