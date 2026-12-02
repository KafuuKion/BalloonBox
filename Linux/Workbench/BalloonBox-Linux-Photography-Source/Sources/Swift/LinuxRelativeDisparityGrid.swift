#if os(Linux)
import Foundation

/// A display transform applied after decoding HEIF container transforms. Pass the same
/// *remaining* transform as the colour surface; do not apply a source EXIF tag twice.
enum RelativeDisparityDisplayOrientation: Int {
    case up = 1, upMirrored, down, downMirrored, leftMirrored, right, rightMirrored, left

    var swapsAxes: Bool { rawValue >= 5 }
}

struct RelativeDisparityPoint: Hashable, Codable {
    let x: Int
    let y: Int
}

struct RelativeDisparityRect {
    let x: Range<Int>
    let y: Range<Int>
}

/// Even-odd raster selection of sample centers in the rotated editing view.
private struct RelativeDisparityClip {
    let firstRow: Int
    let spans: [[Range<Int>]]

    init(_ points: [RelativeDisparityPoint]) {
        let edges = Array(zip(points, points.dropFirst() + points.prefix(1)))
        firstRow = points.map(\.y).min() ?? 0
        let end = points.map(\.y).max() ?? 0
        spans = (firstRow..<end).map { y in
            let crossings = edges.compactMap { a, b -> Double? in
                guard min(a.y,b.y) <= y, y < max(a.y,b.y) else { return nil }
                return Double(a.x) + Double(y-a.y) * Double(b.x-a.x) / Double(b.y-a.y)
            }.sorted()
            return stride(from: 0, to: crossings.count - 1, by: 2).map {
                Int(ceil(crossings[$0]))..<Int(ceil(crossings[$0+1]))
            }
        }
    }

    func contains(x: Int, y: Int) -> Bool {
        let row = y - firstRow
        return spans.indices.contains(row) && spans[row].contains { $0.contains(x) }
    }
}

/// Non-metric U8 uniform-disparity editing. Larger codes are closer within the same
/// calibrated-by-author plane; neither the code nor its representation bounds are metres.
struct LinuxRelativeDisparityGrid {
    private struct Change {
        let index: Int
        let previous: UInt8
    }

    private struct History {
        let changes: [Change]
        let bounds: RelativeDisparityRect
    }
    enum BrushTarget {
        case sample(UInt8)
        case original
        case relativeOffset(Int)
        case gradient(start: RelativeDisparityPoint, dx: Double, dy: Double, first: UInt8, last: UInt8)
    }
    private struct Stroke {
        let target: BrushTarget
        let radius: Int
        let clip: RelativeDisparityClip?
        var point: (x: Int, y: Int)
        var changes: [Change] = []
        var bounds: RelativeDisparityRect?
    }

    let sourceWidth: Int
    let sourceHeight: Int
    let displayOrientation: RelativeDisparityDisplayOrientation
    let nativeDisparityRange: ClosedRange<Double>
    let originalRaster: Data
    private(set) var editedSourceRaster: Data
    private let undoLimit: Int
    private var undoGroups: [History] = []
    var retainedUndoSteps: Int { undoGroups.count }
    private var stroke: Stroke?

    var width: Int { displayOrientation.swapsAxes ? sourceHeight : sourceWidth }
    var height: Int { displayOrientation.swapsAxes ? sourceWidth : sourceHeight }

    init(_ still: LinuxHEICAuxiliary.Still, displayedAs orientation: RelativeDisparityDisplayOrientation,
         undoLimit: Int = 0) throws {
        guard let plane = still.depthPlane, plane.bitDepth == 8, plane.storageBits == 8,
              let representation = still.representation, representation.type == 1,
              let minimum = representation.minimumDisparity, let maximum = representation.maximumDisparity,
              minimum <= maximum else {
            throw LinuxHEICAuxiliaryError(message: "没有可编辑的 8 位均匀视差。")
        }
        sourceWidth = plane.width
        sourceHeight = plane.height
        displayOrientation = orientation
        self.undoLimit = undoLimit
        nativeDisparityRange = minimum...maximum
        originalRaster = plane.samplesNativeEndian
        editedSourceRaster = plane.samplesNativeEndian
    }

    func code(displayX x: Int, displayY y: Int) -> UInt8? {
        guard (0..<width).contains(x), (0..<height).contains(y) else { return nil }
        return editedSourceRaster[editedSourceRaster.startIndex + sourceOffset(displayX: x, displayY: y)]
    }

    func isEdited(displayX x: Int, displayY y: Int) -> Bool {
        guard (0..<width).contains(x), (0..<height).contains(y) else { return false }
        let i = sourceOffset(displayX: x, displayY: y)
        return originalRaster[originalRaster.startIndex + i] != editedSourceRaster[editedSourceRaster.startIndex + i]
    }

    /// Normalized coordinates on the actual displayed photo bounds (top-left origin).
    func code(relativeX u: Double, relativeY v: Double) -> UInt8? {
        guard (0..<1).contains(u), (0..<1).contains(v) else { return nil }
        return code(displayX: Int(u * Double(width)), displayY: Int(v * Double(height)))
    }

    /// One local paint operation in the display's coordinate system. Original bytes are
    /// immutable; all changes are recorded in a single undo group in native coordinates.
    @discardableResult
    mutating func fill(_ rect: RelativeDisparityRect, withCode code: UInt8) -> Int {
        guard stroke == nil else { return 0 }
        let left = max(0, rect.x.lowerBound), right = min(width, rect.x.upperBound)
        let top = max(0, rect.y.lowerBound), bottom = min(height, rect.y.upperBound)
        guard left < right, top < bottom else { return 0 }
        let bounds = RelativeDisparityRect(x: left..<right,y: top..<bottom)
        let history = paint(bounds, target: .sample(code)) { _, _ in true }
        if let history { rememberUndo(history) }
        return history?.changes.count ?? 0
    }

    /// Write one sampled disparity ramp inside the explicitly drawn selection.
    /// Interpolate in the displayed grid, then use the ordinary native index
    /// transform and undo store. Nothing outside that polygon is painted.
    mutating func fillGradient(_ polygon: [RelativeDisparityPoint], start: RelativeDisparityPoint,
                               end: RelativeDisparityPoint, first: UInt8, last: UInt8)
    -> (count: Int, bounds: RelativeDisparityRect)? {
        guard stroke == nil, validSelection(polygon), start != end,
              contains(start), contains(end) else { return nil }
        let dx = Double(end.x - start.x), dy = Double(end.y - start.y)
        let norm = dx * dx + dy * dy
        return paintSelection(polygon, target: .gradient(start: start, dx: dx / norm, dy: dy / norm,
                                                         first: first, last: last))
    }

    mutating func offsetSelection(_ polygon: [RelativeDisparityPoint], from first: UInt8, to last: UInt8)
    -> (count: Int, bounds: RelativeDisparityRect)? {
        guard stroke == nil, first != last, validSelection(polygon) else { return nil }
        return paintSelection(polygon, target: .relativeOffset(Int(last) - Int(first)))
    }

    private mutating func paintSelection(_ polygon: [RelativeDisparityPoint], target: BrushTarget)
    -> (count: Int, bounds: RelativeDisparityRect)? {
        let xs = polygon.map(\.x), ys = polygon.map(\.y)
        let bounds = RelativeDisparityRect(x: xs.min()!..<(xs.max()! + 1),
                                           y: ys.min()!..<(ys.max()! + 1))
        let clip = RelativeDisparityClip(polygon)
        guard let edit = paint(bounds, target: target, inside: clip.contains) else { return nil }
        rememberUndo(edit)
        return (edit.changes.count, edit.bounds)
    }

    enum IslandSelection {
        case enclosed([RelativeDisparityPoint])
        case unbounded, noMatch
    }

    /// Explicit user-clicked component within the displayed brush footprint.
    /// Existing edited values act as boundaries, not candidates to replace.
    func selectIsland(at seed: RelativeDisparityPoint, radius: Int, sample: UInt8,
                      activeThreshold: UInt8?) -> IslandSelection {
        guard let clicked = code(displayX: seed.x, displayY: seed.y), clicked != sample,
              !isEdited(displayX: seed.x, displayY: seed.y),
              radius > 0, radius <= max(width,height) else { return .noMatch }
        let threshold = activeThreshold.flatMap { (clicked > $0) != (sample > $0) ? $0 : nil }
            ?? UInt8((Int(clicked)+Int(sample))/2)
        let selectedSide = clicked > threshold
        var component = [seed]
        var seen: Set<RelativeDisparityPoint> = [seed]
        var next = 0
        while next < component.count {
            let p = component[next]
            next += 1
            for (dx,dy) in [(1,0),(-1,0),(0,1),(0,-1)] {
                let q = RelativeDisparityPoint(x:p.x+dx,y:p.y+dy)
                guard seen.insert(q).inserted else { continue }
                // A component at an image perimeter has no verifiable closure.
                guard let current = code(displayX:q.x,displayY:q.y) else { return .unbounded }
                guard !isEdited(displayX:q.x,displayY:q.y), (current > threshold) == selectedSide else { continue }
                let u=q.x-seed.x, v=q.y-seed.y
                guard u*u+v*v <= radius*radius else { return .unbounded }
                component.append(q)
            }
        }
        return .enclosed(component)
    }

    /// Commit the footprint as one edit. Reopen replays the stored cells, not a revised fill heuristic.
    mutating func replaceIsland(_ points: [RelativeDisparityPoint], sample: UInt8, strengthPercent: Int)
    -> (points: [RelativeDisparityPoint], bounds: RelativeDisparityRect)? {
        guard stroke == nil, (1...100).contains(strengthPercent) else { return nil }
        var touched: [RelativeDisparityPoint] = [], changes: [Change] = []
        var xmin=width, xmax=0, ymin=height, ymax=0
        var seen: Set<RelativeDisparityPoint> = []
        for p in points {
            guard seen.insert(p).inserted, let previous=code(displayX:p.x,displayY:p.y),
                  !isEdited(displayX:p.x,displayY:p.y) else { continue }
            let value = UInt8((Int(previous)*(100-strengthPercent)+Int(sample)*strengthPercent+50)/100)
            guard previous != value else { continue }
            let i = editedSourceRaster.startIndex + sourceOffset(displayX:p.x,displayY:p.y)
            editedSourceRaster[i] = value
            changes.append(Change(index:i,previous:previous))
            touched.append(p)
            xmin=min(xmin,p.x); xmax=max(xmax,p.x); ymin=min(ymin,p.y); ymax=max(ymax,p.y)
        }
        guard !touched.isEmpty else { return nil }
        let bounds=RelativeDisparityRect(x:xmin..<(xmax+1),y:ymin..<(ymax+1))
        rememberUndo(History(changes:changes,bounds:bounds))
        return (touched,bounds)
    }

    func clippedIsland(_ points: [RelativeDisparityPoint], by polygon: [RelativeDisparityPoint]?)
    -> [RelativeDisparityPoint] {
        guard let polygon else { return points }
        guard validSelection(polygon) else { return [] }
        let clip = RelativeDisparityClip(polygon)
        return points.filter { clip.contains(x: $0.x, y: $0.y) }
    }

    private func contains(_ point: RelativeDisparityPoint) -> Bool {
        (0..<width).contains(point.x) && (0..<height).contains(point.y)
    }

    private func validSelection(_ points: [RelativeDisparityPoint]) -> Bool {
        points.count >= 3 && points.allSatisfy(contains)
    }

    /// Keep one target and radius for one press-to-release gesture.
    mutating func beginStroke(x: Int, y: Int, radius: Int, target: BrushTarget,
                              clipPolygon: [RelativeDisparityPoint]? = nil) -> RelativeDisparityRect? {
        guard stroke == nil, radius >= 0, radius <= max(width, height),
              (0..<width).contains(x), (0..<height).contains(y),
              clipPolygon.map({ validSelection($0) }) ?? true else { return nil }
        stroke = Stroke(target: target, radius: radius, clip: clipPolygon.map(RelativeDisparityClip.init), point: (x,y))
        return extendStroke(x: x, y: y)
    }

    /// Fills a round-ended segment. Events may arrive far apart; the segment stays continuous.
    mutating func extendStroke(x: Int, y: Int, startingNewSegment: Bool = false) -> RelativeDisparityRect? {
        guard let previous = stroke?.point, let radius = stroke?.radius, let target = stroke?.target,
              (0..<width).contains(x), (0..<height).contains(y) else { return nil }
        let start = startingNewSegment ? (x: x, y: y) : previous
        let clip = stroke?.clip
        let history: History?
        if radius == 0 {
            // One native sample per dominant-axis step, including both ends.
            // Integer interpolation preserves the same thin path in reverse.
            let steps = max(1, abs(x - start.x), abs(y - start.y))
            let samples = (0...steps).lazy.map { n in
                RelativeDisparityPoint(x: (start.x * (steps - n) + x * n + steps / 2) / steps,
                                       y: (start.y * (steps - n) + y * n + steps / 2) / steps)
            }.filter { clip?.contains(x: $0.x, y: $0.y) ?? true }
            history = paintSamples(samples, target: target)
        } else {
            let candidate = RelativeDisparityRect(x: max(0,min(start.x,x)-radius)..<min(width,max(start.x,x)+radius+1),
                                                  y: max(0,min(start.y,y)-radius)..<min(height,max(start.y,y)+radius+1))
            let dx = Double(x-start.x), dy = Double(y-start.y), length2 = dx*dx+dy*dy
            let radius2 = Double(radius)*Double(radius)
            history = paint(candidate, target: target) { px, py in
                guard clip?.contains(x:px,y:py) ?? true else { return false }
                let u = Double(px-start.x), v = Double(py-start.y)
                let t = length2 == 0 ? 0 : max(0,min(1,(u*dx+v*dy)/length2))
                let a = u-t*dx, b = v-t*dy
                return a*a+b*b <= radius2
            }
        }
        stroke?.point = (x,y)
        guard let history else { return nil }
        stroke?.changes.append(contentsOf: history.changes)
        if let b = stroke?.bounds {
            let d = history.bounds
            stroke?.bounds = RelativeDisparityRect(x: min(b.x.lowerBound,d.x.lowerBound)..<max(b.x.upperBound,d.x.upperBound),
                                                   y: min(b.y.lowerBound,d.y.lowerBound)..<max(b.y.upperBound,d.y.upperBound))
        } else {
            stroke?.bounds = history.bounds
        }
        return history.bounds
    }

    @discardableResult
    mutating func endStroke() -> Int {
        completeStroke()?.count ?? 0
    }

    mutating func completeStroke() -> (count: Int, bounds: RelativeDisparityRect)? {
        defer { stroke = nil }
        guard let s = stroke, let bounds = s.bounds else { return nil }
        rememberUndo(History(changes: s.changes, bounds: bounds))
        return (s.changes.count, bounds)
    }

    private mutating func paint(_ rect: RelativeDisparityRect, target: BrushTarget,
                                inside: @escaping (Int, Int) -> Bool) -> History? {
        let cells = rect.y.lazy.flatMap { y in
            rect.x.lazy.filter { inside($0, y) }.map { RelativeDisparityPoint(x: $0, y: y) }
        }
        return paintSamples(cells, target: target)
    }

    private mutating func paintSamples<Cells: Sequence>(_ cells: Cells, target: BrushTarget) -> History?
    where Cells.Element == RelativeDisparityPoint {
        var xmin = width, xmax = 0
        var ymin = height, ymax = 0
        var changes: [Change] = []
        for cell in cells {
            let x = cell.x, y = cell.y
            let i = sourceOffset(displayX: x, displayY: y)
            let index = editedSourceRaster.startIndex + i
            let previous = editedSourceRaster[index]
            let code: UInt8 = switch target {
            case .sample(let code): code
            case .original: originalRaster[originalRaster.startIndex + i]
            case .relativeOffset(let offset): UInt8(clamping: Int(previous) + offset)
            case .gradient(let start, let dx, let dy, let first, let last):
                UInt8((Double(first) + (Double(last) - Double(first)) *
                       min(1, max(0, Double(x - start.x)*dx + Double(y - start.y)*dy))).rounded())
            }
            guard previous != code else { continue }
            editedSourceRaster[index] = code
            changes.append(Change(index: index, previous: previous))
            xmin = min(xmin,x); xmax = max(xmax,x)
            ymin = min(ymin,y); ymax = max(ymax,y)
        }
        guard !changes.isEmpty else { return nil }
        return History(changes: changes, bounds: RelativeDisparityRect(x: xmin..<(xmax+1),y: ymin..<(ymax+1)))
    }

    private mutating func rememberUndo(_ history: History) {
        undoGroups.append(history)
        if undoLimit > 0 && undoGroups.count > undoLimit {
            undoGroups.removeFirst(undoGroups.count - undoLimit)
        }
    }

    mutating func undoDisplayEdit() -> (count: Int, bounds: RelativeDisparityRect)? {
        guard stroke == nil, let group = undoGroups.popLast() else { return nil }
        for change in group.changes { editedSourceRaster[change.index] = change.previous }
        return (group.changes.count, group.bounds)
    }

    @discardableResult
    mutating func undoLastEdit() -> Int {
        undoDisplayEdit()?.count ?? 0
    }

    func displayRaster(_ samples: Data? = nil) -> Data {
        let raster = samples ?? editedSourceRaster
        if displayOrientation == .up { return raster }
        var display = Data(capacity: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = raster.startIndex + sourceOffset(displayX: x, displayY: y)
                display.append(raster[i])
            }
        }
        return display
    }

    private func sourceOffset(displayX x: Int, displayY y: Int) -> Int {
        let w = sourceWidth - 1, h = sourceHeight - 1
        let s: (Int,Int) = switch displayOrientation {
        case .up: (x,y)
        case .upMirrored: (w-x,y)
        case .down: (w-x,h-y)
        case .downMirrored: (x,h-y)
        case .leftMirrored: (y,x)
        case .right: (y,h-x)
        case .rightMirrored: (w-y,h-x)
        case .left: (w-y,x)
        }
        return s.1 * sourceWidth + s.0
    }
}
#endif
