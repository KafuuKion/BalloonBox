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

    var paintDepth: Float? {
        if case .paint(let value, _) = self { return value }
        return nil
    }
}

struct PhotoDepthBrushEdge {
    /// The fraction of the brush radius used for the brush rim and the inward selection transition.
    var softness: Float = 0
    var preservesGradient = false

    var isValid: Bool { (0...1).contains(softness) }
}

struct PhotoDepthSelection: Equatable, Sendable {
    enum Operation: Equatable, Sendable {
        case subtract([SIMD2<Float>])
        case invert
    }

    let points: [SIMD2<Float>]
    private(set) var operations: [Operation] = []

    var hasInversion: Bool { operations.contains(.invert) }

    init?(points: [SIMD2<Float>]) {
        guard points.count >= 3,
              points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }),
              Set(points).count >= 3 else { return nil }
        let anchor = points[0]
        let area = zip(points.dropFirst(), points.dropFirst(2)).reduce(0 as Float) { total, vertices in
            let first = vertices.0 - anchor
            let next = vertices.1 - anchor
            return total + first.x * next.y - first.y * next.x
        }
        if area == 0 {
            // Opposite lobes of a crossed contour can cancel in signed area.
            let path = CGMutablePath()
            path.addLines(between: points.map { CGPoint(x: Double($0.x), y: Double($0.y)) })
            path.closeSubpath()
            guard !path.normalized(using: .evenOdd).isEmpty else { return nil }
        }
        self.points = points
    }

    func inverted() -> Self {
        var result = self
        if result.operations.last == .invert {
            result.operations.removeLast()
        } else {
            result.operations.append(.invert)
        }
        return result
    }

    /// Records a cutout only when it removes at least one selected sample from the oriented depth grid.
    func subtracting(_ contour: Self, rasterWidth: Int, rasterHeight: Int) -> Self? {
        guard rasterWidth > 0, rasterHeight > 0 else { return nil }
        let size = SIMD2(Float(rasterWidth), Float(rasterHeight))
        let selected = DepthSelectionBoundary(self, size: size)
        let cutout = DepthSelectionContour(contour.points, size: size)
        let lower = simd_max(selected.lower, cutout.lower)
        let upper = simd_min(selected.upper, cutout.upper)
        let left = Int(floor(lower.x))
        let top = Int(floor(lower.y))
        let right = min(rasterWidth - 1, Int(floor(upper.x)))
        let bottom = min(rasterHeight - 1, Int(floor(upper.y)))
        guard left <= right, top <= bottom else { return nil }
        for y in top...bottom {
            for x in left...right {
                let center = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                guard cutout.measure(at: center).contains, selected.weight(at: center, feather: 0) > 0 else { continue }
                var result = self
                result.operations.append(.subtract(contour.points))
                return result
            }
        }
        return nil
    }
}

struct PhotoDepthGradient: Sendable {
    let start: SIMD2<Float>
    let startDepth: Float
    let end: SIMD2<Float>
    let endDepth: Float

    init?(start: SIMD2<Float>, startDepth: Float, end: SIMD2<Float>, endDepth: Float) {
        guard PhotoDepthEditing.contains(start), PhotoDepthEditing.contains(end), start != end,
              startDepth.isFinite, startDepth > 0, endDepth.isFinite, endDepth > 0 else { return nil }
        self.start = start
        self.startDepth = startDepth
        self.end = end
        self.endDepth = endDepth
    }
}

private struct DepthBrushSegment {
    let start: SIMD2<Float>
    let end: SIMD2<Float>
    private let direction: SIMD2<Float>
    private let lengthSquared: Float

    init(from start: SIMD2<Float>, to end: SIMD2<Float>) {
        self.start = start
        self.end = end
        direction = end - start
        lengthSquared = simd_length_squared(direction)
    }

    func distanceSquared(to point: SIMD2<Float>) -> Float {
        let offset = point - start
        let fraction = lengthSquared > 0 ? max(0, min(1, simd_dot(offset, direction) / lengthSquared)) : 0
        return simd_length_squared(offset - fraction * direction)
    }

    func crossesRay(from point: SIMD2<Float>) -> Bool {
        guard (start.y > point.y) != (end.y > point.y) else { return false }
        return point.x < start.x + direction.x * (point.y - start.y) / direction.y
    }
}

private struct DepthSelectionContour {
    let segments: [DepthBrushSegment]
    let lower: SIMD2<Float>
    let upper: SIMD2<Float>

    init(_ points: [SIMD2<Float>], size: SIMD2<Float>) {
        let path = points.map { $0 * size }
        lower = path.dropFirst().reduce(path[0], simd_min)
        upper = path.dropFirst().reduce(path[0], simd_max)
        segments = path.indices.map { index in
            DepthBrushSegment(from: path[index], to: path[(index + 1) % path.count])
        }
    }

    func measure(at point: SIMD2<Float>, feather: Float = 0) -> (contains: Bool, distanceSquared: Float) {
        let minimum = lower - feather
        let maximum = upper + feather
        guard point.x >= minimum.x, point.x <= maximum.x, point.y >= minimum.y, point.y <= maximum.y else {
            return (false, .infinity)
        }
        var inside = false
        var distanceSquared = Float.infinity
        for segment in segments {
            if segment.crossesRay(from: point) { inside.toggle() }
            distanceSquared = min(distanceSquared, segment.distanceSquared(to: point))
        }
        return (inside || distanceSquared == 0, distanceSquared)
    }
}

private struct DepthSelectionBoundary {
    private enum Operation {
        case subtract(DepthSelectionContour)
        case invert
    }

    private let outer: DepthSelectionContour
    private let operations: [Operation]
    private let hasInversion: Bool
    let lower: SIMD2<Float>
    let upper: SIMD2<Float>

    init(_ selection: PhotoDepthSelection, size: SIMD2<Float>) {
        outer = DepthSelectionContour(selection.points, size: size)
        hasInversion = selection.hasInversion
        lower = hasInversion ? .zero : outer.lower
        upper = hasInversion ? size : outer.upper
        operations = selection.operations.map { operation in
            switch operation {
            case .subtract(let points): .subtract(DepthSelectionContour(points, size: size))
            case .invert: .invert
            }
        }
    }

    /// Hard membership keeps the contour's edge rule even where the signed distance is zero.
    func weight(at point: SIMD2<Float>, feather: Float) -> Float {
        let initial = outer.measure(at: point, feather: feather)
        var contains = initial.contains
        guard contains || hasInversion else { return 0 }
        var distanceSquared = contains ? initial.distanceSquared : -initial.distanceSquared
        for operation in operations {
            switch operation {
            case .subtract(let contour):
                let cutout = contour.measure(at: point, feather: feather)
                contains = contains && !cutout.contains
                distanceSquared = min(distanceSquared, cutout.contains ? -cutout.distanceSquared : cutout.distanceSquared)
            case .invert:
                contains.toggle()
                distanceSquared = -distanceSquared
            }
        }
        guard contains else { return 0 }
        return feather > 0 ? depthEdgeWeight(max(0, distanceSquared).squareRoot() / feather) : 1
    }
}

private func depthEdgeWeight(_ fraction: Float) -> Float {
    let t = min(1, max(0, fraction))
    return t * t * (3 - 2 * t)
}

private func resolvedSofteningEdges(_ selection: PhotoDepthSelection, size: SIMD2<Float>,
                                    radius: Float) -> [DepthBrushSegment]? {
    guard selection.hasInversion, selection.operations.count > 1 else { return nil }

    func polygon(_ points: [SIMD2<Float>]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points.map { CGPoint(x: CGFloat($0.x * size.x), y: CGFloat($0.y * size.y)) })
        path.closeSubpath()
        return path
    }

    // Put the artificial limit of the complement beyond the feather, so it cannot fade the image edge.
    let extent = CGRect(x: 0, y: 0, width: CGFloat(size.x), height: CGFloat(size.y))
        .insetBy(dx: -CGFloat(radius), dy: -CGFloat(radius))
    let frame = CGPath(rect: extent, transform: nil)
    var path = polygon(selection.points)
    for operation in selection.operations {
        switch operation {
        case .subtract(let points): path = path.subtracting(polygon(points), using: .evenOdd)
        case .invert: path = frame.subtracting(path, using: .evenOdd)
        }
    }

    var edges: [DepthBrushSegment] = []
    var start = SIMD2<Float>.zero
    var previous = start
    path.applyWithBlock { element in
        let element = element.pointee
        switch element.type {
        case .moveToPoint:
            start = SIMD2(Float(element.points[0].x), Float(element.points[0].y))
            previous = start
        case .addLineToPoint:
            let next = SIMD2(Float(element.points[0].x), Float(element.points[0].y))
            edges.append(DepthBrushSegment(from: previous, to: next))
            previous = next
        case .closeSubpath:
            edges.append(DepthBrushSegment(from: previous, to: start))
        default: break // The Boolean operations start with straight-sided polygons.
        }
    }
    return edges
}

private func blendDepth(initial: Float, target: Float, coverage: Float) -> Float {
    if coverage == 1 || !initial.isFinite || initial <= 0 { return target }
    guard target.isFinite, target > 0 else { return initial }
    return initial + (target - initial) * coverage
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
    private struct Sample {
        let before: Float
        let coverage: Float
    }

    private struct Hit {
        let index: Int
        let distanceToAnchor: Float
        let coverage: Float
    }

    private struct Stroke {
        let brush: PhotoDepthBrush
        let boundary: DepthSelectionBoundary?
        let edge: PhotoDepthBrushEdge
        let hadEditedDepth: Bool
        var lastPoint: SIMD2<Float>?
        var depthOffset: Float?
        var touched: [Int: Sample] = [:]

        func newDepth(original: Float, initial: Float, coverage: Float) -> Float {
            let initialIsValid = initial.isFinite && initial > 0
            let target: Float
            if let paint = brush.paintDepth {
                let adjusted = initial + (depthOffset ?? 0)
                if edge.preservesGradient, depthOffset != nil, initialIsValid {
                    target = adjusted.isFinite && adjusted > 0 ? adjusted : initial
                } else {
                    target = paint
                }
            } else {
                // There is no original depth to blend toward at a covered hole.
                guard original.isFinite, original > 0 else { return original }
                target = original
            }
            return blendDepth(initial: initial, target: target, coverage: coverage)
        }
    }

    /// The samples one edit replaced, sorted by index. Eight bytes per sample, about half a dictionary entry.
    private struct UndoStep {
        let indices: [UInt32]
        let depths: [Float]

        init(_ previous: [Int: Float]) {
            let sorted = previous.sorted { $0.key < $1.key }
            indices = sorted.map { UInt32(truncatingIfNeeded: $0.key) }
            depths = sorted.map(\.value)
        }

        // Completed pointer strokes can contain NaN for the original missing-depth sample.
        func matches(_ other: Self) -> Bool {
            indices == other.indices && depths.map(\.bitPattern) == other.depths.map(\.bitPattern)
        }
    }

    private(set) var edited: ScreenDepth?
    private var stroke: Stroke?
    private var undoHistory: [UndoStep] = []
    private var undoSampleCount = 0
    private var undoHistoryID = UUID()
    /// Older edits merged into the depth once the per-stroke history reached its memory budget.
    private(set) var mergedEarlierEdits = false

    init(edited: ScreenDepth? = nil) { self.edited = edited }

    func hasSameStrokeHistory(as other: Self) -> Bool {
        if undoHistoryID == other.undoHistoryID { return true }
        guard undoHistory.count == other.undoHistory.count, mergedEarlierEdits == other.mergedEarlierEdits else { return false }
        return zip(undoHistory, other.undoHistory).allSatisfy { $0.matches($1) }
    }

    var canUndo: Bool { !undoHistory.isEmpty || stroke?.touched.isEmpty == false }
    var strokeChangesDepth: Bool { stroke?.touched.isEmpty == false }

    mutating func begin(_ brush: PhotoDepthBrush, at point: SIMD2<Float>, source: ScreenDepth,
                        selection: PhotoDepthSelection?, edge: PhotoDepthBrushEdge,
                        offsetAnchor: SIMD2<Float>? = nil) -> Bool {
        finish()
        guard brush.isValid, edge.isValid, Self.contains(point) else { return false }
        let size = SIMD2(Float(source.width), Float(source.height))
        let boundary = selection.map { DepthSelectionBoundary($0, size: size) }
        stroke = Stroke(brush: brush, boundary: boundary, edge: edge, hadEditedDepth: edited != nil, lastPoint: point)
        _ = move(to: point, source: source, offsetAnchor: offsetAnchor)
        return true
    }

    @discardableResult
    mutating func move(to point: SIMD2<Float>, source: ScreenDepth, offsetAnchor: SIMD2<Float>? = nil) -> Bool {
        guard var stroke, Self.contains(point) else { return false }
        let size = SIMD2(Float(source.width), Float(source.height))
        let start = (stroke.lastPoint ?? point) * size
        let end = point * size
        let radius = max(1, stroke.brush.radius * min(size.x, size.y))
        let feather = radius * stroke.edge.softness
        let lower = simd_min(start, end) - radius
        let upper = simd_max(start, end) + radius
        let left = max(0, Int(floor(lower.x)))
        let right = min(source.width - 1, Int(floor(upper.x)))
        let top = max(0, Int(floor(lower.y)))
        let bottom = min(source.height - 1, Int(floor(upper.y)))
        let path = DepthBrushSegment(from: start, to: end)
        let radiusSquared = radius * radius
        let needsOffset = stroke.edge.preservesGradient && stroke.depthOffset == nil && stroke.brush.paintDepth != nil
        // The preview may sample a neighboring source cell. Use that sample to pin the correction,
        // while keeping the brush footprint at the pointer and respecting the active selection.
        let anchor = offsetAnchor.map { $0 * size } ?? start
        var hits: [Hit] = []
        for y in top...bottom {
            for x in left...right {
                let center = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                let distanceSquared = path.distanceSquared(to: center)
                guard distanceSquared <= radiusSquared else { continue }
                let rim = feather > 0 ? depthEdgeWeight((radius - distanceSquared.squareRoot()) / feather) : 1
                let coverage = rim * (stroke.boundary?.weight(at: center, feather: feather) ?? 1)
                let index = y * source.width + x
                guard coverage > (stroke.touched[index]?.coverage ?? 0) else { continue }
                hits.append(Hit(index: index, distanceToAnchor: needsOffset ? simd_distance_squared(center, anchor) : 0,
                                coverage: coverage))
            }
        }

        if needsOffset, let target = stroke.brush.paintDepth {
            var nearest = Float.infinity
            for hit in hits where hit.distanceToAnchor < nearest {
                let before = stroke.touched[hit.index]?.before ?? edited?.values[hit.index] ?? source.values[hit.index]
                guard before.isFinite, before > 0 else { continue }
                nearest = hit.distanceToAnchor
                stroke.depthOffset = target - before
            }
        }

        var changed = false
        for hit in hits {
            let original = source.values[hit.index]
            let current = edited?.values[hit.index] ?? original
            let initial = stroke.touched[hit.index]?.before ?? current
            let replacement = stroke.newDepth(original: original, initial: initial, coverage: hit.coverage)
            guard replacement.bitPattern != current.bitPattern else { continue }
            stroke.touched[hit.index] = Sample(before: initial, coverage: hit.coverage)
            if edited == nil { edited = source }
            edited?.replaceSample(at: hit.index, with: replacement)
            changed = true
        }
        stroke.lastPoint = point
        self.stroke = stroke
        return changed
    }

    /// Keep the stroke's undo entry without drawing a segment across the space outside the image.
    mutating func breakStrokePath() { stroke?.lastPoint = nil }

    mutating func finish() {
        defer { stroke = nil }
        if let stroke { remember(stroke.touched.mapValues(\.before)) }
    }

    mutating func cancel() -> Bool {
        defer { stroke = nil }
        guard let stroke, !stroke.touched.isEmpty else { return false }
        if stroke.hadEditedDepth {
            for (index, sample) in stroke.touched { edited?.replaceSample(at: index, with: sample.before) }
        } else {
            edited = nil
        }
        return true
    }

    mutating func restoreOriginal(in selection: PhotoDepthSelection, source: ScreenDepth) -> Bool {
        finish()
        guard edited != nil else { return false }
        return replaceSelectedSamples(in: selection, source: source) { source.values[$0] }
    }

    mutating func fill(_ value: Float, in selection: PhotoDepthSelection, source: ScreenDepth) -> Bool {
        guard value.isFinite, value > 0 else { return false }
        finish()
        return replaceSelectedSamples(in: selection, source: source) { _ in value }
    }

    private mutating func replaceSelectedSamples(in selection: PhotoDepthSelection, source: ScreenDepth,
                                                 replacement: (Int) -> Float) -> Bool {
        var result = edited ?? source
        let size = SIMD2(Float(source.width), Float(source.height))
        let boundary = DepthSelectionBoundary(selection, size: size)
        let left = Int(floor(boundary.lower.x))
        let right = min(source.width - 1, Int(floor(boundary.upper.x)))
        let top = Int(floor(boundary.lower.y))
        let bottom = min(source.height - 1, Int(floor(boundary.upper.y)))
        guard left <= right, top <= bottom else { return false }

        var previous: [Int: Float] = [:]
        for y in top...bottom {
            for x in left...right {
                let index = y * source.width + x
                let target = replacement(index)
                let current = result.values[index]
                guard current.bitPattern != target.bitPattern else { continue }
                let center = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                guard boundary.weight(at: center, feather: 0) > 0 else { continue }
                previous[index] = current
                result.replaceSample(at: index, with: target)
            }
        }
        guard !previous.isEmpty else { return false }
        edited = result
        remember(previous)
        return true
    }

    mutating func fillGradient(_ gradient: PhotoDepthGradient, selection: PhotoDepthSelection,
                               feather: Float, source: ScreenDepth) -> Bool {
        guard (0...1).contains(feather), let first = source.sampleCoordinate(at: gradient.start),
              let last = source.sampleCoordinate(at: gradient.end), first != last else { return false }
        finish()
        let size = SIMD2(Float(source.width), Float(source.height))
        let boundary = DepthSelectionBoundary(selection, size: size)
        let left = Int(floor(boundary.lower.x))
        let right = min(source.width - 1, Int(floor(boundary.upper.x)))
        let top = Int(floor(boundary.lower.y))
        let bottom = min(source.height - 1, Int(floor(boundary.upper.y)))
        guard left <= right, top <= bottom else { return false }

        let start = SIMD2<Double>(first) + 0.5
        let axis = SIMD2<Double>(last) - SIMD2<Double>(first)
        let axisLengthSquared = simd_length_squared(axis)
        let inverseStart = 1 / Double(gradient.startDepth)
        let inverseEnd = 1 / Double(gradient.endDepth)
        let featherPixels = feather * min(size.x, size.y)
        var previous: [Int: Float] = [:]
        for y in top...bottom {
            for x in left...right {
                let center = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                let coverage = boundary.weight(at: center, feather: featherPixels)
                guard coverage > 0 else { continue }
                let projected = simd_dot(SIMD2<Double>(center) - start, axis) / axisLengthSquared
                let t = max(0, min(1, projected))
                // Inverse camera depth varies linearly across a plane in a pinhole image.
                let target = Float(1 / ((1 - t) * inverseStart + t * inverseEnd))
                let index = y * source.width + x
                let initial = edited?.values[index] ?? source.values[index]
                let replacement = blendDepth(initial: initial, target: target, coverage: coverage)
                guard replacement.bitPattern != initial.bitPattern else { continue }
                previous[index] = initial
                if edited == nil { edited = source }
                edited?.replaceSample(at: index, with: replacement)
            }
        }
        remember(previous)
        return !previous.isEmpty
    }

    mutating func softenTransition(in selection: PhotoDepthSelection, width: Float, source: ScreenDepth,
                                   color: LinearPhotoImage) -> Bool {
        guard width.isFinite, width > 0, width <= 1,
              color.width == source.width, color.height == source.height else { return false }
        finish()
        let before = edited ?? source
        let size = SIMD2(Float(source.width), Float(source.height))
        let boundary = DepthSelectionBoundary(selection, size: size)
        let left = Int(floor(boundary.lower.x))
        let right = min(source.width - 1, Int(floor(boundary.upper.x)))
        let top = Int(floor(boundary.lower.y))
        let bottom = min(source.height - 1, Int(floor(boundary.upper.y)))
        guard left <= right, top <= bottom else { return false }

        let columns = right - left + 1
        let rows = bottom - top + 1
        let area = columns * rows
        let radius = max(1, width * min(size.x, size.y))
        let resolvedEdges = resolvedSofteningEdges(selection, size: size, radius: radius)
        if resolvedEdges?.isEmpty == true { return false }
        var inverse = [Float](repeating: 0, count: area)
        var coverage = [Float](repeating: 0, count: area)
        var guidance = [SIMD3<Float>](repeating: .zero, count: area)
        for row in 0..<rows {
            for column in 0..<columns {
                let x = left + column
                let y = top + row
                let index = y * source.width + x
                let depth = before.values[index]
                guard depth.isFinite, depth > 0 else { continue }
                let reciprocal = 1 / depth
                guard reciprocal.isFinite else { continue }
                let center = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                let weight: Float
                if let resolvedEdges {
                    guard boundary.weight(at: center, feather: 0) > 0 else { continue }
                    let distanceSquared = resolvedEdges.reduce(radius * radius) { nearest, edge in
                        min(nearest, edge.distanceSquared(to: center))
                    }
                    weight = depthEdgeWeight(distanceSquared.squareRoot() / radius)
                } else {
                    weight = boundary.weight(at: center, feather: radius)
                }
                guard weight > 0 else { continue }
                let local = row * columns + column
                inverse[local] = reciprocal
                coverage[local] = weight
                guidance[local] = PhotoDepthTransition.guideColor(color[index])
            }
        }
        let filtered = PhotoDepthTransition(width: columns, height: rows, radius: radius, guidance: guidance).smooth(inverse)
        var result = before
        var previous: [Int: Float] = [:]
        for row in 0..<rows {
            for column in 0..<columns {
                let local = row * columns + column
                let initial = inverse[local]
                let target = initial + (filtered[local] - initial) * coverage[local]
                guard initial > 0, target != initial, target > 0 else { continue }
                let replacement = 1 / target
                let index = (top + row) * source.width + left + column
                let original = before.values[index]
                guard replacement.isFinite, replacement > 0, replacement != original else { continue }
                previous[index] = original
                result.replaceSample(at: index, with: replacement)
            }
        }
        guard !previous.isEmpty else { return false }
        edited = result
        remember(previous)
        return true
    }

    private mutating func remember(_ previous: [Int: Float]) {
        guard !previous.isEmpty, let edited else { return }
        undoHistoryID = UUID()
        undoHistory.append(UndoStep(previous))
        undoSampleCount += previous.count
        // Keep at most four full rasters' worth of undo samples, the memory two used to take as
        // dictionaries. Beyond that the oldest edits merge into the depth, and the editor says so.
        while undoSampleCount > edited.values.count * 4, undoHistory.count > 1 {
            undoSampleCount -= undoHistory.removeFirst().indices.count
            mergedEarlierEdits = true
        }
    }

    mutating func undo() -> Bool {
        finish()
        guard let previous = undoHistory.popLast() else { return false }
        undoHistoryID = UUID()
        undoSampleCount -= previous.indices.count
        for (index, depth) in zip(previous.indices, previous.depths) { edited?.replaceSample(at: Int(index), with: depth) }
        return true
    }

    static func contains(_ point: SIMD2<Float>) -> Bool {
        (0..<1).contains(point.x) && (0..<1).contains(point.y)
    }
}

extension ScreenDepth {
    func sampleCoordinate(at point: SIMD2<Float>) -> SIMD2<Int>? {
        guard PhotoDepthEditing.contains(point) else { return nil }
        let x = Int(Double(point.x) * Double(width))
        let y = Int(Double(point.y) * Double(height))
        return SIMD2(x, y)
    }

    func value(at point: SIMD2<Float>) -> Float? {
        guard let cell = sampleCoordinate(at: point) else { return nil }
        return value(x: cell.x, y: cell.y, colorWidth: width, colorHeight: height)
    }

    func depthOverlay(reference: ScreenDepth? = nil) -> CGImage? {
        depthOverlay(reference: reference, highlightingEdits: false)
    }

    var depthOverlayColorRange: (near: Float, far: Float) {
        var near = Float.infinity
        var far: Float = 0
        for value in values where value.isFinite && value > 0 {
            near = min(near, value)
            far = max(far, value)
        }
        return (near, far)
    }

    func depthOverlay(reference: ScreenDepth?, highlightingEdits: Bool) -> CGImage? {
        depthOverlay(reference: reference, highlightingEdits: highlightingEdits,
                     colorRange: (reference ?? self).depthOverlayColorRange)
    }

    func depthOverlay(reference: ScreenDepth?, highlightingEdits: Bool,
                      colorRange: (near: Float, far: Float)) -> CGImage? {
        let (near, far) = colorRange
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
        if highlightingEdits, let reference, reference.width == width, reference.height == height {
            // Map each edited sample to the overlay pixel containing its center.
            // Sampling only the smaller overlay would miss narrow corrections.
            for y in 0..<height {
                if Task.isCancelled { return nil }
                let overlayY = (2 * y + 1) * overlayHeight / (2 * height)
                let row = y * width
                for x in 0..<width where values[row + x].bitPattern != reference.values[row + x].bitPattern {
                    let overlayX = (2 * x + 1) * overlayWidth / (2 * width)
                    image[overlayY * overlayWidth + overlayX] = [215, 43, 215, 255]
                }
            }
        }
        return try? image.cgImage()
    }
}
