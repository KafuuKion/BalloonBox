import CoreGraphics
import simd

/// The viewport and the editor share the frame of the decoded, oriented photograph.
struct PhotoDepthCanvasLayout {
    let imageFrame: CGRect

    init?(imageSize: CGSize, viewport: CGSize) {
        let sizes = [imageSize.width, imageSize.height, viewport.width, viewport.height]
        guard sizes.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let scale = min(viewport.width / imageSize.width, viewport.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        imageFrame = CGRect(x: (viewport.width - width) / 2, y: (viewport.height - height) / 2,
                            width: width, height: height)
    }

    func normalized(viewportPoint point: CGPoint, clampOutside: Bool = true) -> SIMD2<Float>? {
        guard point.x.isFinite, point.y.isFinite, clampOutside || imageFrame.contains(point) else { return nil }
        let x = (point.x - imageFrame.minX) / imageFrame.width
        let y = (point.y - imageFrame.minY) / imageFrame.height
        return SIMD2(clamp(x), clamp(y))
    }

    func viewportPoint(for point: SIMD2<Float>) -> CGPoint {
        CGPoint(x: imageFrame.minX + CGFloat(point.x) * imageFrame.width,
                y: imageFrame.minY + CGFloat(point.y) * imageFrame.height)
    }

    func depthSamplePoint(at location: CGPoint, depth: ScreenDepth, displayedRaster: SIMD2<Int>?) -> SIMD2<Float>? {
        guard let point = normalized(viewportPoint: location, clampOutside: false) else { return nil }
        guard let displayedRaster else { return point }
        return depth.sampleCenter(at: point, colorWidth: displayedRaster.x, colorHeight: displayedRaster.y)
    }

    private func clamp(_ coordinate: CGFloat) -> Float {
        min(Float(1).nextDown, max(0, Float(coordinate)))
    }
}

struct PhotoDepthLasso {
    private static let toleranceSquared: Float = 0.25
    private let rasterSize: SIMD2<Float>
    private(set) var points: [SIMD2<Float>] = []

    init(rasterWidth: Int, rasterHeight: Int) {
        rasterSize = SIMD2(Float(rasterWidth), Float(rasterHeight))
    }

    mutating func append(_ point: SIMD2<Float>) {
        guard PhotoDepthEditing.contains(point), rasterSize.x > 0, rasterSize.y > 0 else { return }
        if let previous = points.last,
           simd_length_squared((point - previous) * rasterSize) < Self.toleranceSquared { return }
        points.append(point)
    }

    func selection() -> PhotoDepthSelection? {
        guard points.count >= 3 else { return nil }
        let simplified = simplifiedPoints()
        if let selection = PhotoDepthSelection(points: simplified) { return selection }
        return PhotoDepthSelection(points: points)
    }

    /// Preserve the contour to half a depth sample while removing near-collinear drag events.
    private func simplifiedPoints() -> [SIMD2<Float>] {
        let raster = points.map { $0 * rasterSize }
        let end = points.count - 1
        var keep = Array(repeating: false, count: points.count)
        keep[0] = true
        keep[end] = true
        var segments = [0...end]
        while let segment = segments.popLast() {
            guard segment.count > 2 else { continue }
            let first = segment.lowerBound
            let last = segment.upperBound
            let start = raster[first]
            let direction = raster[last] - start
            let lengthSquared = simd_length_squared(direction)
            var furthest: Int?
            var largestDistance = Self.toleranceSquared
            for index in (first + 1)..<last {
                let offset = raster[index] - start
                let fraction = lengthSquared > 0 ? min(1, max(0, simd_dot(offset, direction) / lengthSquared)) : 0
                let distance = simd_length_squared(offset - fraction * direction)
                if distance > largestDistance {
                    largestDistance = distance
                    furthest = index
                }
            }
            if let furthest {
                keep[furthest] = true
                segments.append(first...furthest)
                segments.append(furthest...last)
            }
        }
        return points.indices.compactMap { keep[$0] ? points[$0] : nil }
    }
}

struct PhotoDepthSelectionHistory: Equatable {
    private(set) var current: PhotoDepthSelection?
    private var previous: [PhotoDepthSelection?] = []

    var canUndo: Bool { !previous.isEmpty }

    mutating func commit(_ selection: PhotoDepthSelection?) {
        guard current != selection else { return }
        previous.append(current)
        current = selection
    }

    mutating func undo() {
        if let restored = previous.popLast() { current = restored }
    }
}
