/// Half-open bounds in the common top-left camera raster.
struct PhotoPixelBounds: Sendable {
    var top: Int
    var left: Int
    var bottom: Int
    var right: Int

    var width: Int { right - left }
    var height: Int { bottom - top }
    var isEmpty: Bool { width <= 0 || height <= 0 }

    func relative(to frame: Self) -> Self {
        .init(top: top - frame.top, left: left - frame.left, bottom: bottom - frame.top, right: right - frame.left)
    }

    mutating func include(x: Int, y: Int) {
        top = min(top, y)
        left = min(left, x)
        bottom = max(bottom, y + 1)
        right = max(right, x + 1)
    }
}
