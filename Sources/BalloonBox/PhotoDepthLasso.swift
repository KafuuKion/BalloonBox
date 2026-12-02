import CoreGraphics
import simd

/// The viewport and the editor share the frame of the decoded, oriented photograph.
struct PhotoDepthCanvasLayout {
    let imageFrame: CGRect
    let visibleFrame: CGRect

    init?(imageSize: CGSize, viewport: CGSize, zoom: CGFloat = 1, center: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        let sizes = [imageSize.width, imageSize.height, viewport.width, viewport.height, zoom]
        guard sizes.allSatisfy({ $0.isFinite && $0 > 0 }), center.x.isFinite, center.y.isFinite else { return nil }
        let scale = zoom * min(viewport.width / imageSize.width, viewport.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        func origin(_ size: CGFloat, in length: CGFloat, centeredAt point: CGFloat) -> CGFloat {
            if size <= length { return (length - size) / 2 }
            return max(length - size, min(0, length / 2 - point * size))
        }
        imageFrame = CGRect(x: origin(width, in: viewport.width, centeredAt: center.x),
                            y: origin(height, in: viewport.height, centeredAt: center.y),
                            width: width, height: height)
        visibleFrame = imageFrame.intersection(CGRect(origin: .zero, size: viewport))
    }

    func normalized(viewportPoint point: CGPoint, clampOutside: Bool = true) -> SIMD2<Float>? {
        guard point.x.isFinite, point.y.isFinite, clampOutside || visibleFrame.contains(point) else { return nil }
        let x = (max(visibleFrame.minX, min(visibleFrame.maxX, point.x)) - imageFrame.minX) / imageFrame.width
        let y = (max(visibleFrame.minY, min(visibleFrame.maxY, point.y)) - imageFrame.minY) / imageFrame.height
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

struct PhotoDepthCanvasViewport {
    enum Motion {
        case pan(CGSize)
        case zoom(CGFloat, at: CGPoint)
    }

    private(set) var zoom: CGFloat = 1
    private var center = CGPoint(x: 0.5, y: 0.5)

    func layout(imageSize: CGSize, viewport: CGSize) -> PhotoDepthCanvasLayout? {
        PhotoDepthCanvasLayout(imageSize: imageSize, viewport: viewport, zoom: zoom, center: center)
    }

    mutating func move(_ motion: Motion, imageSize: CGSize, viewport: CGSize) {
        guard let frame = layout(imageSize: imageSize, viewport: viewport)?.imageFrame else { return }
        let midpoint = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let nextZoom: CGFloat
        let proposed: CGPoint
        switch motion {
        case .pan(let delta):
            guard delta.width.isFinite, delta.height.isFinite else { return }
            nextZoom = zoom
            proposed = CGPoint(x: (midpoint.x - frame.minX - delta.width) / frame.width,
                               y: (midpoint.y - frame.minY - delta.height) / frame.height)
        case .zoom(let factor, let anchor):
            guard factor.isFinite, factor > 0, anchor.x.isFinite, anchor.y.isFinite else { return }
            nextZoom = max(1, min(8, zoom * factor))
            let ratio = nextZoom / zoom
            proposed = CGPoint(x: (anchor.x - frame.minX + (midpoint.x - anchor.x) / ratio) / frame.width,
                               y: (anchor.y - frame.minY + (midpoint.y - anchor.y) / ratio) / frame.height)
        }
        guard let adjusted = PhotoDepthCanvasLayout(imageSize: imageSize, viewport: viewport,
                                                     zoom: nextZoom, center: proposed)?.imageFrame else { return }
        zoom = nextZoom
        center = CGPoint(x: (midpoint.x - adjusted.minX) / adjusted.width,
                         y: (midpoint.y - adjusted.minY) / adjusted.height)
    }
}

struct PhotoDepthLasso {
    private static let toleranceSquared: Float = 0.25
    private let rasterSize: SIMD2<Float>
    private(set) var points: [SIMD2<Float>] = []
    private(set) var isPaused = false

    init(rasterWidth: Int, rasterHeight: Int) {
        rasterSize = SIMD2(Float(rasterWidth), Float(rasterHeight))
    }

    mutating func append(_ point: SIMD2<Float>) {
        guard !isPaused, PhotoDepthEditing.contains(point), rasterSize.x > 0, rasterSize.y > 0 else { return }
        if let previous = points.last,
           simd_length_squared((point - previous) * rasterSize) < Self.toleranceSquared { return }
        points.append(point)
    }

    mutating func pause() { isPaused = true }

    mutating func resume(from start: SIMD2<Float>, to point: SIMD2<Float>) {
        guard isPaused, start != point, PhotoDepthEditing.contains(start), PhotoDepthEditing.contains(point) else { return }
        isPaused = false
        append(start)
        append(point)
    }

    func selection() -> PhotoDepthSelection? {
        guard !isPaused else { return nil }
        return closedSelection()
    }

    func closedSelection() -> PhotoDepthSelection? {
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
