import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The lightweight `preview` member of a .bbproj, independent of the scene and original assets.
struct ProjectPreviewSnapshot {
    enum Source: UInt8 {
        case viewport = 1
        case photography = 2
        case photographyDeveloping = 3
        case photographyPreviousFrame = 4

        var label: String {
            switch self {
            case .viewport: "保存时的 3D 视口"
            case .photography: "保存时的摄影预览"
            case .photographyDeveloping: "保存时的摄影预览（景深计算中）"
            case .photographyPreviousFrame: "保存时显示的上一张摄影预览"
            }
        }
    }

    private static let formatVersion: UInt8 = 1
    private static let longestEdge = 960
    static let maximumEncodedBytes = 5 * 1024 * 1024

    let source: Source
    let png: Data
    let width: Int
    let height: Int

    init?(capturing image: CGImage, source: Source, overlay: CGImage? = nil, overlayOpacity: CGFloat = 1) {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(1, Double(Self.longestEdge) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let pixels = Self.previewPixels(image, width: width, height: height,
                                              overlay: overlay, overlayOpacity: overlayOpacity) else { return nil }

        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, pixels, nil)
        guard CGImageDestinationFinalize(destination), png.length <= Self.maximumEncodedBytes - 2 else { return nil }
        self.init(source: source, png: png as Data, width: width, height: height)
    }

    /// Version and source bytes precede the PNG so the extension can return the original preview pixels.
    func encoded() -> Data {
        var data = Data([Self.formatVersion, source.rawValue])
        data.append(png)
        return data
    }

    init?(encoded data: Data) {
        guard (3...Self.maximumEncodedBytes).contains(data.count),
              data[data.startIndex] == Self.formatVersion,
              let source = Source(rawValue: data[data.startIndex + 1]) else { return nil }
        let png = data.dropFirst(2)
        guard let image = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(image) as String? == UTType.png.identifier,
              CGImageSourceGetCount(image) == 1,
              CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...Self.longestEdge).contains(width), (1...Self.longestEdge).contains(height) else { return nil }
        self.init(source: source, png: png, width: width, height: height)
    }

    private init(source: Source, png: Data, width: Int, height: Int) {
        self.source = source
        self.png = png
        self.width = width
        self.height = height
    }

    private static func previewPixels(_ image: CGImage, width: Int, height: Int,
                                      overlay: CGImage?, overlayOpacity: CGFloat) -> CGImage? {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let colorSpace = image.colorSpace == sRGB ? sRGB : displayP3
        if overlay == nil, image.width == width, image.height == height,
           image.bitsPerComponent == 8, image.colorSpace == colorSpace {
            return image
        }
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: bounds)
        if let overlay {
            context.setAlpha(overlayOpacity)
            context.interpolationQuality = .none
            context.draw(overlay, in: bounds)
        }
        return context.makeImage()
    }
}
