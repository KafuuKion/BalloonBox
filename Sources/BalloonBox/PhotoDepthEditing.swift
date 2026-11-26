import CoreGraphics
import Foundation
import simd

/// A render-time snapshot of the photographed surface, in the oriented photo frame.
/// A nil scale means that relative depth has not been registered to the scene.
struct PhotoDepthSnapshot: Sendable {
    let map: ScreenDepth
    let scale: Float?

    func cameraDepth(x: Int, y: Int, width: Int, height: Int) -> Float? {
        guard let scale, let sample = map.value(x: x, y: y, colorWidth: width, colorHeight: height) else { return nil }
        let depth = sample * scale
        return depth.isFinite && depth > 0 ? depth : nil
    }
}

enum PhotoDepthBrush {
    /// The value uses the imported map's linear depth units. The radius is relative to the short image edge.
    case paint(value: Float, radius: Float)
    case restore(radius: Float)

    var radius: Float {
        switch self {
        case .paint(_, let radius), .restore(let radius): radius
        }
    }

    var isValid: Bool {
        guard radius.isFinite, radius > 0, radius <= 1 else { return false }
        if case .paint(let value, _) = self { return value.isFinite && value > 0 }
        return true
    }

    func value(source: Float) -> Float {
        switch self {
        case .paint(let value, _): value
        case .restore: source
        }
    }
}

/// Only changed samples are stored. Runs use row-major indices in the oriented auxiliary raster.
struct PhotoDepthEdits: Codable, Equatable, Sendable {
    struct Run: Codable, Equatable, Sendable {
        let start: Int
        let count: Int
        let value: Float
    }

    let width: Int
    let height: Int
    let runs: [Run]

    var isValid: Bool {
        guard width > 0, height > 0, !runs.isEmpty else { return false }
        let (size, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow else { return false }
        var previousEnd = 0
        for run in runs {
            guard run.start >= previousEnd, run.count > 0, run.count <= size,
                  run.start <= size - run.count, run.value.isFinite, run.value > 0 else { return false }
            previousEnd = run.start + run.count
        }
        return true
    }

    init?(source: ScreenDepth, edited: ScreenDepth) {
        guard source.width == edited.width, source.height == edited.height else { return nil }
        width = source.width
        height = source.height
        var runs: [Run] = []
        var index = 0
        while index < source.values.count {
            let value = edited.values[index]
            guard source.values[index].bitPattern != value.bitPattern else {
                index += 1
                continue
            }
            let start = index
            repeat { index += 1 } while index < source.values.count && edited.values[index] == value && source.values[index] != value
            runs.append(Run(start: start, count: index - start, value: value))
        }
        guard !runs.isEmpty else { return nil }
        self.runs = runs
    }

    func applying(to source: ScreenDepth) -> ScreenDepth? {
        guard width == source.width, height == source.height, isValid else { return nil }
        var edited = source
        for run in runs {
            for index in run.start..<(run.start + run.count) { edited.replaceSample(at: index, with: run.value) }
        }
        return edited
    }
}

struct PhotoDepthEditing {
    private struct Stroke {
        let brush: PhotoDepthBrush
        var lastPoint: SIMD2<Float>
        var previous: [Int: Float] = [:]
    }

    private(set) var edited: ScreenDepth?
    private var stroke: Stroke?
    private var undoHistory: [[Int: Float]] = []
    private var undoSampleCount = 0

    init(edited: ScreenDepth? = nil) { self.edited = edited }

    var canUndo: Bool { !undoHistory.isEmpty || stroke?.previous.isEmpty == false }

    mutating func begin(_ brush: PhotoDepthBrush, at point: SIMD2<Float>, source: ScreenDepth) -> Bool {
        finish()
        guard brush.isValid, Self.contains(point) else { return false }
        stroke = Stroke(brush: brush, lastPoint: point)
        _ = move(to: point, source: source)
        return true
    }

    @discardableResult
    mutating func move(to point: SIMD2<Float>, source: ScreenDepth) -> Bool {
        guard var stroke, Self.contains(point) else { return false }
        let size = SIMD2(Float(source.width), Float(source.height))
        let start = stroke.lastPoint * size
        let end = point * size
        let radius = max(1, stroke.brush.radius * min(size.x, size.y))
        let lower = simd_min(start, end) - radius
        let upper = simd_max(start, end) + radius
        let left = max(0, Int(floor(lower.x)))
        let right = min(source.width - 1, Int(floor(upper.x)))
        let top = max(0, Int(floor(lower.y)))
        let bottom = min(source.height - 1, Int(floor(upper.y)))
        let direction = end - start
        let lengthSquared = simd_length_squared(direction)
        let radiusSquared = radius * radius
        var changed = false
        for y in top...bottom {
            for x in left...right {
                let offset = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - start
                let t = lengthSquared > 0 ? max(0, min(1, simd_dot(offset, direction) / lengthSquared)) : 0
                guard simd_length_squared(offset - t * direction) <= radiusSquared else { continue }
                let index = y * source.width + x
                let original = source.values[index]
                let before = edited?.values[index] ?? original
                let after = stroke.brush.value(source: original)
                guard before.bitPattern != after.bitPattern else { continue }
                if stroke.previous[index] == nil { stroke.previous[index] = before }
                if edited == nil { edited = source }
                edited?.replaceSample(at: index, with: after)
                changed = true
            }
        }
        stroke.lastPoint = point
        self.stroke = stroke
        return changed
    }

    mutating func finish() {
        defer { stroke = nil }
        guard let stroke, !stroke.previous.isEmpty, let edited else { return }
        undoHistory.append(stroke.previous)
        undoSampleCount += stroke.previous.count
        // Keep at most two full rasters' worth of undo samples, regardless of stroke sizes.
        while undoSampleCount > edited.values.count * 2, undoHistory.count > 1 {
            undoSampleCount -= undoHistory.removeFirst().count
        }
    }

    mutating func undo() -> Bool {
        finish()
        guard let previous = undoHistory.popLast() else { return false }
        undoSampleCount -= previous.count
        for (index, depth) in previous { edited?.replaceSample(at: index, with: depth) }
        return true
    }

    static func contains(_ point: SIMD2<Float>) -> Bool {
        (0..<1).contains(point.x) && (0..<1).contains(point.y)
    }
}

extension ScreenDepth {
    func value(at point: SIMD2<Float>) -> Float? {
        guard PhotoDepthEditing.contains(point) else { return nil }
        let x = Int(Double(point.x) * Double(width))
        let y = Int(Double(point.y) * Double(height))
        return value(x: x, y: y, colorWidth: width, colorHeight: height)
    }

    func depthOverlay(reference: ScreenDepth? = nil) -> CGImage? {
        var near = Float.infinity
        var far: Float = 0
        for value in (reference ?? self).values where value.isFinite && value > 0 {
            near = min(near, value)
            far = max(far, value)
        }
        // Match the source aspect ratio and keep the live overlay inexpensive on large auxiliary maps.
        let scale = min(1, 1024 / Double(max(width, height)))
        let overlayWidth = max(1, Int((Double(width) * scale).rounded()))
        let overlayHeight = max(1, Int((Double(height) * scale).rounded()))
        var image = RGBAImage(width: overlayWidth, height: overlayHeight)
        for y in 0..<overlayHeight {
            if Task.isCancelled { return nil }
            for x in 0..<overlayWidth {
                guard let sample = value(x: x, y: y, colorWidth: overlayWidth, colorHeight: overlayHeight) else { continue }
                let distance = far > near ? max(0, min(1, (sample - near) / (far - near))) : 0.5
                image[y * overlayWidth + x] = [UInt8(242 - distance * 196), UInt8(108 + distance * 56),
                                               UInt8(36 + distance * 193), 255]
            }
        }
        return try? image.cgImage()
    }
}
