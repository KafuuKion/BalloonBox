#if BALLOONBOX_OFFSCREEN
import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

@MainActor
enum PhotoHDRCheck {
    private static let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private static let meter = CIContext(options: [.workingColorSpace: linearSRGB, .workingFormat: CIFormat.RGBAf, .useSoftwareRenderer: true])

    // Independent color-managed readback in extended sRGB. A negative RGB channel identifies
    // chromaticities outside sRGB even after scaling the highlight down to SDR white.
    private static func pixels(_ image: CGImage, longestEdge: Int? = nil) -> [SIMD4<Float>] {
        let ratio = min(1, Double(longestEdge ?? max(image.width, image.height)) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * ratio).rounded()))
        let height = max(1, Int((Double(image.height) * ratio).rounded()))
        let ci = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: Double(width) / Double(image.width),
                                                                          y: Double(height) / Double(image.height)))
        var result = [SIMD4<Float>](repeating: .zero, count: width * height)
        result.withUnsafeMutableBytes {
            meter.render(ci, toBitmap: $0.baseAddress!, rowBytes: width * 16, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                         format: .RGBAf, colorSpace: linearSRGB)
        }
        return result
    }

    private static func maximumLuminance(_ samples: [SIMD4<Float>]) -> Float {
        samples.reduce(0) { max($0, simd_dot($1, [0.2126, 0.7152, 0.0722, 0])) }
    }

    private static func widePixels(_ samples: [SIMD4<Float>]) -> Int {
        samples.count { min($0.x, $0.y, $0.z) < -0.003 }
    }

    private static func decodeHDRFile(_ url: URL) throws -> (CGImage, Int) {
        let source = try OffscreenCheck.value(CGImageSourceCreateWithURL(url as CFURL, nil), "read exported HEIC")
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        let decoded = try OffscreenCheck.value(CGImageSourceCreateImageAtIndex(source, index, options), "system HDR decode of export")
        let bits = (properties?[kCGImagePropertyDepth as String] as? NSNumber)?.intValue ?? 0
        try OffscreenCheck.require(type?.conforms(to: .heic) == true && bits >= 10, "genuine 10-bit or higher HEIC")
        return (decoded, bits)
    }

    /// A master without highlights, such as a night photo whose gain map adds none, only needs the HDR container.
    static func readExport(url: URL, masterHasHighlights: Bool = true) throws {
        let (decoded, bits) = try decodeHDRFile(url)
        let samples = pixels(decoded, longestEdge: 576)
        let peak = maximumLuminance(samples)
        let wide = widePixels(samples)
        try OffscreenCheck.require(!masterHasHighlights || peak > 1.05 && wide > 50,
                                   "independent system HDR decode retains highlights and colors outside sRGB")
        print("\(url.lastPathComponent): \(decoded.width)x\(decoded.height), \(bits)-bit; \(samples.count) independently sampled pixels, peak Y \(peak), \(wide) outside-sRGB pixels, reader PID \(ProcessInfo.processInfo.processIdentifier)")
    }
}
#endif
