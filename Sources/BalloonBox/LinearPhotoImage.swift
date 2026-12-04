import CoreGraphics
import Foundation
import simd

/// Premultiplied, extended-linear Display P3. A component of 1 is SDR reference white.
struct LinearPhotoImage: Equatable, Sendable {
    static let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    private static let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.floatComponents.rawValue |
        CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)

    let width: Int
    let height: Int
    private var pixels: [SIMD4<Float16>]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = .init(repeating: .zero, count: width * height)
    }

    /// Stored pixels read back from the GPU, row-major.
    init(width: Int, height: Int, copying stored: UnsafeBufferPointer<SIMD4<Float16>>) {
        precondition(stored.count == width * height)
        self.init(width: width, height: height, pixels: Array(stored))
    }

    private init(width: Int, height: Int, pixels: [SIMD4<Float16>]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init(_ image: CGImage, width: Int? = nil, height: Int? = nil) throws {
        let width = width ?? image.width
        let height = height ?? image.height
        self.init(width: width, height: height)
        let converted = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 16, bytesPerRow: width * 8, space: Self.colorSpace,
                bitmapInfo: Self.bitmapInfo.rawValue) else { return false }
            // Zero leaves the linear working values untouched by display-dependent tone mapping.
            context.setEDRTargetHeadroom(0)
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard converted else { throw PhotoCheckError("无法创建扩展线性Display P3摄影画面。") }
    }

    subscript(_ pixel: Int) -> SIMD4<Float> {
        get {
            // Component by component: the generic SIMD conversion checks Float16's OS availability on every call,
            // about a tenth of writing a full-size PSD.
            let stored = pixels[pixel]
            return SIMD4<Float>(Float(stored.x), Float(stored.y), Float(stored.z), Float(stored.w))
        }
        set { pixels[pixel] = Self.stored(newValue) }
    }

    /// A pixel value as the image stores it.
    static func stored(_ value: SIMD4<Float>) -> SIMD4<Float16> {
        // Keep extreme user lighting finite at the RGBAh storage boundary.
        let maximum = SIMD4<Float>(repeating: Float(Float16.greatestFiniteMagnitude))
        return SIMD4<Float16>(simd_clamp(value, -maximum, maximum))
    }

    /// The stored pixels, for writers that fill disjoint pixels from several threads.
    mutating func withUnsafeMutableStorage<R>(_ body: (UnsafeMutableBufferPointer<SIMD4<Float16>>) throws -> R) rethrows -> R {
        try pixels.withUnsafeMutableBufferPointer { try body($0) }
    }

    /// The stored pixels, read-only, for an upload to the GPU.
    func withUnsafeStorage<R>(_ body: (UnsafeBufferPointer<SIMD4<Float16>>) throws -> R) rethrows -> R {
        try pixels.withUnsafeBufferPointer { try body($0) }
    }

    mutating func copyRows(from image: Self, at row: Int) {
        precondition(image.width == width && row >= 0 && row + image.height <= height)
        let offset = row * width
        pixels.replaceSubrange(offset..<(offset + image.pixels.count), with: image.pixels)
    }

    func copyingRows(_ rows: Range<Int>) -> Self {
        let samples = pixels[(rows.lowerBound * width)..<(rows.upperBound * width)]
        return Self(width: width, height: rows.count, pixels: Array(samples))
    }

    func cgImage() throws -> CGImage {
        try pixels.withUnsafeBytes { try Self.cgImage(width: width, height: height, copying: $0) }
    }

    /// The image `cgImage()` makes from stored pixels held elsewhere, such as a frame's Metal buffer.
    static func cgImage(width: Int, height: Int, copying stored: UnsafeRawBufferPointer) throws -> CGImage {
        precondition(stored.count == width * height * 8)
        let data = Data(stored)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                bytesPerRow: width * 8, space: Self.colorSpace, bitmapInfo: Self.bitmapInfo,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw PhotoCheckError("无法生成扩展线性Display P3摄影画面。")
        }
        return image
    }

    // D65 primary transforms for glTF and the workspace's sRGB material palette.
    // Both operations accept extended values, including negative components.
    static func fromLinearSRGB(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        simd_float3x3(columns: ([0.82246197, 0.03319420, 0.01708263],
                                [0.17753803, 0.96680580, 0.07239744],
                                [0, 0, 0.91051993])) * rgb
    }

    static func toLinearSRGB(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        simd_float3x3(columns: ([1.22494018, -0.04205695, -0.01963755],
                                [-0.22494018, 1.04205695, -0.07863605],
                                [0, 0, 1.09827360])) * rgb
    }

    static func fromLinearSRGBA(_ rgba: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(fromLinearSRGB([rgba.x, rgba.y, rgba.z]), rgba.w)
    }
}
