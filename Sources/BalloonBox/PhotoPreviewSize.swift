import CoreGraphics
import Foundation

/// Pixel dimensions of the photography canvas. Viewport geometry is measured separately in points.
struct PhotoPreviewSize: Codable, Hashable, Sendable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    init(_ image: CGImage) {
        self.init(width: image.width, height: image.height)
    }

    var longestEdge: Int { max(width, height) }

    func limited(to longestEdge: Int?) -> Self {
        guard let longestEdge, longestEdge < self.longestEdge else { return self }
        let edge = max(1, longestEdge)
        return (width >= height ? resized(width: edge) : resized(height: edge)) ?? self
    }

    // The largest contiguous per-pixel representation in the render pipeline is RGBA Float.
    var renderStorageBytes: Int? {
        guard width > 0, height > 0 else { return nil }
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(by: MemoryLayout<SIMD4<Float>>.stride)
        return pixelOverflow || byteOverflow ? nil : bytes
    }

    /// A render keeps several full-frame float rasters alive. Holding one of them within
    /// a thirty-second of this Mac's memory keeps a mistyped size from stalling the app.
    static var memoryPixelBudget: Int {
        Int(clamping: ProcessInfo.processInfo.physicalMemory / 32 / UInt64(MemoryLayout<SIMD4<Float>>.stride))
    }

    /// The studio has no original raster. This matches the largest current camera originals.
    static let studioLongestEdgeLimit = 8192

    /// The longest edge at this aspect ratio whose float raster fits the memory budget.
    var memoryLimitedLongestEdge: Int {
        let ratio = Double(longestEdge) / Double(max(1, min(width, height)))
        return max(1, Int((Double(Self.memoryPixelBudget) * ratio).squareRoot()))
    }

    func scaled(toLongestEdge edge: Int) -> Self {
        (width >= height ? resized(width: edge) : resized(height: edge)) ?? self
    }

    func resized(width: Int) -> Self? {
        guard width > 0, let height = Int(exactly: (Double(width) * Double(self.height) / Double(self.width)).rounded())
        else { return nil }
        return Self(width: width, height: max(1, height))
    }

    func resized(height: Int) -> Self? {
        guard height > 0, let width = Int(exactly: (Double(height) * Double(self.width) / Double(self.height)).rounded())
        else { return nil }
        return Self(width: max(1, width), height: height)
    }

    func fitted(in available: CGSize) -> CGSize {
        let ratio = min(available.width / CGFloat(width), available.height / CGFloat(height))
        return CGSize(width: CGFloat(width) * ratio, height: CGFloat(height) * ratio)
    }

    func windowPixels(in available: CGSize, displayScale: CGFloat) -> Self? {
        let landscape = width >= height
        let availableLongEdge = landscape ? available.width : available.height
        let availableShortEdge = landscape ? available.height : available.width
        let shortEdge = min(width, height)
        let fittedLongEdge = min(availableLongEdge, availableShortEdge * CGFloat(longestEdge) / CGFloat(shortEdge))
        guard let pixels = Int(exactly: (fittedLongEdge * displayScale).rounded(.down)) else { return nil }
        return landscape ? resized(width: pixels) : resized(height: pixels)
    }
}
