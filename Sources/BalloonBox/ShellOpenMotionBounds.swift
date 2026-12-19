import Foundation
import simd

/// Encloses one affine solver step before subdivision, followed by the display's nonlinear inner-wall mapping.
enum ShellOpenMotionBounds {
    typealias Point = SIMD3<Double>
    typealias MeshPoint = SIMD3<Float>

    enum Failure: Error { case cancelled, unsupported, unproven }

    struct Result {
        let outer: [Bounds]
        let inner: [Bounds?]
        let movedOuter: [Bool]

        func box(start: [MeshPoint], end: [MeshPoint], scenePoint: (Point) -> MeshPoint,
                 stopped: () -> Bool) -> SweptBoxQuery? {
            let count = outer.count
            guard start.count == end.count, start.count >= 2 * count else { return nil }
            var radii = [Point](repeating: .zero, count: start.count)
            for i in start.indices {
                if i.isMultiple(of: 512), stopped() { return nil }
                let bounds: Bounds?
                if i < count {
                    bounds = movedOuter[i] ? outer[i] : nil
                } else {
                    bounds = i < 2 * count ? inner[i - count] : nil
                }
                guard let bounds else {
                    guard start[i] == end[i] else { return nil }
                    continue
                }
                // Float conversion, the app axis permutation and the two Float scene maps are monotone per axis.
                let a = scenePoint(bounds.low), b = scenePoint(bounds.high)
                let low = simd_min(a, b), high = simd_max(a, b)
                for axis in 0..<3 {
                    guard low[axis].isFinite, high[axis].isFinite,
                          start[i][axis] >= low[axis], start[i][axis] <= high[axis],
                          end[i][axis] >= low[axis], end[i][axis] <= high[axis] else { return nil }
                    let centre = Double(start[i][axis])
                    let radius = max(centre - Double(low[axis]), Double(high[axis]) - centre)
                    radii[i][axis] = radius == 0 ? 0 : radius.nextUp
                }
            }
            return SweptBoxQuery(centres: start, radii: radii)
        }
    }

    static func enclose(stencil: SubdivisionStencil, taut: ShellOpenDisplay.Taut,
                        start: [Point], finish: [Point], startSurface: [Point],
                        obstacles: [ShellDent.Obstacle], floor: ShellDent.Floor?,
                        stopped: () -> Bool) throws -> Result {
        let count = stencil.vertexCount
        // IEEE arithmetic is monotone in the search fraction for each coarse component. Its actual endpoints
        // enclose every rounded coarse sample even when the next stencil row uses negative boundary weights.
        let limits = zip(start, finish).map { Bounds(low: simd_min($0.0, $0.1), high: simd_max($0.0, $0.1)) }
        let changes = zip(start, finish).map { $0.0 != $0.1 }
        var outer = startSurface.map(Bounds.init)
        var movedOuter = [Bool](repeating: false, count: count)
        for v in outer.indices {
            if v.isMultiple(of: 256), stopped() { throw Failure.cancelled }
            let row = Int(stencil.starts[v])..<Int(stencil.starts[v + 1])
            guard row.contains(where: { stencil.weights[$0] != 0 && changes[Int(stencil.indices[$0])] }) else { continue }
            var sum = Bounds(.zero)
            for k in row {
                sum = sum + limits[Int(stencil.indices[k])].scaled(stencil.weights[k])
            }
            let bounds = Bounds(taut.surface[v]) + sum
            guard bounds.isFinite else { throw Failure.unproven }
            guard obstacles.allSatisfy({ isOutside(bounds, $0) }),
                  floorDoesNotLift(bounds, vertex: v, stencil: stencil, taut: taut, floor: floor)
            else { throw Failure.unsupported }
            outer[v] = bounds
            movedOuter[v] = true
        }
        var normalMoves = movedOuter
        for (i, t) in stencil.triangles.enumerated() {
            if i.isMultiple(of: 256), stopped() { throw Failure.cancelled }
            let (a, b, c) = (Int(t.x), Int(t.y), Int(t.z))
            if movedOuter[a] || movedOuter[b] || movedOuter[c] {
                normalMoves[a] = true
                normalMoves[b] = true
                normalMoves[c] = true
            }
        }
        var sums = [Bounds](repeating: Bounds(.zero), count: count)
        for (i, t) in stencil.triangles.enumerated() {
            if i.isMultiple(of: 256), stopped() { throw Failure.cancelled }
            let (a, b, c) = (Int(t.x), Int(t.y), Int(t.z))
            guard normalMoves[a] || normalMoves[b] || normalMoves[c] else { continue }
            let normal: Bounds
            if movedOuter[a] || movedOuter[b] || movedOuter[c] {
                normal = (outer[b] - outer[a]).cross(outer[c] - outer[a])
            } else {
                normal = Bounds(simd_cross(startSurface[b] - startSurface[a], startSurface[c] - startSurface[a]))
            }
            if normalMoves[a] { sums[a] = sums[a] + normal }
            if normalMoves[b] { sums[b] = sums[b] + normal }
            if normalMoves[c] { sums[c] = sums[c] + normal }
        }
        var inner = [Bounds?](repeating: nil, count: count)
        for v in outer.indices {
            if v.isMultiple(of: 256), stopped() { throw Failure.cancelled }
            guard normalMoves[v] else { continue }
            guard let unit = sums[v].normalized() else { throw Failure.unproven }
            let bounds = outer[v] - unit.scaled(taut.thickness[v])
            guard bounds.isFinite else { throw Failure.unproven }
            guard (!movedOuter[v] && startSurface[v] == taut.surface[v]) ||
                    floorDoesNotLift(bounds, vertex: v, stencil: stencil, taut: taut, floor: floor)
            else { throw Failure.unsupported }
            inner[v] = bounds
        }
        return Result(outer: outer, inner: inner, movedOuter: movedOuter)
    }

    private static func floorDoesNotLift(_ bounds: Bounds, vertex: Int, stencil: SubdivisionStencil,
                                        taut: ShellOpenDisplay.Taut, floor: ShellDent.Floor?) -> Bool {
        guard let floor, !stencil.boundary[vertex], floor.distance(taut.surface[vertex]) > ShellDent.reach else { return true }
        return (bounds.dot(floor.normal) - Scalar(floor.height)).low >= ShellDent.Floor.drawingLiftBand
    }

    private static func isOutside(_ bounds: Bounds, _ obstacle: ShellDent.Obstacle) -> Bool {
        switch obstacle.shape {
        case .mesh:
            return true // keepingOutside leaves this shape unchanged.
        case .sphere(let centre, let radius):
            return (bounds - Bounds(centre)).lengthSquared.low > (Scalar(radius) * Scalar(radius)).high
        case .box(let centre, let axes, let half):
            let relative = bounds - Bounds(centre)
            return (0..<3).contains { i in
                let coordinate = relative.dot(axes[i])
                let gap = max(coordinate.low - half[i], -half[i] - coordinate.high).nextDown
                return gap > Double.leastNormalMagnitude.squareRoot()
            }
        }
    }

    struct Bounds {
        var low: Point
        var high: Point

        init(low: Point, high: Point) { self.low = low; self.high = high }
        init(_ point: Point) { low = point; high = point }
        private init(_ x: Scalar, _ y: Scalar, _ z: Scalar) {
            low = [x.low, y.low, z.low]
            high = [x.high, y.high, z.high]
        }

        var isFinite: Bool { (0..<3).allSatisfy { low[$0].isFinite && high[$0].isFinite && low[$0] <= high[$0] } }

        private subscript(axis: Int) -> Scalar { Scalar(low[axis], high[axis]) }

        static func + (a: Bounds, b: Bounds) -> Bounds {
            let low = a.low + b.low, high = a.high + b.high
            return Bounds(low: [low.x.nextDown, low.y.nextDown, low.z.nextDown],
                          high: [high.x.nextUp, high.y.nextUp, high.z.nextUp])
        }

        static func - (a: Bounds, b: Bounds) -> Bounds {
            let low = a.low - b.high, high = a.high - b.low
            return Bounds(low: [low.x.nextDown, low.y.nextDown, low.z.nextDown],
                          high: [high.x.nextUp, high.y.nextUp, high.z.nextUp])
        }

        func scaled(_ scale: Double) -> Bounds {
            let a = low * scale, b = high * scale
            let l = simd_min(a, b), h = simd_max(a, b)
            return Bounds(low: [l.x.nextDown, l.y.nextDown, l.z.nextDown],
                          high: [h.x.nextUp, h.y.nextUp, h.z.nextUp])
        }

        func cross(_ other: Bounds) -> Bounds {
            Bounds(self[1] * other[2] - self[2] * other[1],
                   self[2] * other[0] - self[0] * other[2],
                   self[0] * other[1] - self[1] * other[0])
        }

        fileprivate func dot(_ vector: Point) -> Scalar {
            let x = self[0] * Scalar(vector.x), y = self[1] * Scalar(vector.y), z = self[2] * Scalar(vector.z)
            // SIMD reductions may group either end or fuse products with a sum.
            return ((x + y) + z).union(x + (y + z)).union((x + z) + y)
        }

        fileprivate var lengthSquared: Scalar {
            let x = self[0].squared, y = self[1].squared, z = self[2].squared
            return ((x + y) + z).union(x + (y + z)).union((x + z) + y)
        }

        func normalized() -> Bounds? {
            let length2 = lengthSquared
            guard length2.low >= Double.leastNormalMagnitude, length2.high.isFinite else { return nil }
            let a = length2.low.squareRoot().nextDown, b = length2.high.squareRoot().nextUp
            let inverse = Scalar((1 / b).nextDown, (1 / a).nextUp)
            return Bounds(self[0] * inverse, self[1] * inverse, self[2] * inverse)
        }
    }

    fileprivate struct Scalar {
        let low: Double
        let high: Double

        init(_ value: Double) { low = value; high = value }
        init(_ low: Double, _ high: Double) { self.low = low; self.high = high }

        static func + (a: Scalar, b: Scalar) -> Scalar {
            Scalar((a.low + b.low).nextDown, (a.high + b.high).nextUp)
        }

        static func - (a: Scalar, b: Scalar) -> Scalar {
            Scalar((a.low - b.high).nextDown, (a.high - b.low).nextUp)
        }

        static func * (a: Scalar, b: Scalar) -> Scalar {
            let p = a.low * b.low, q = a.low * b.high, r = a.high * b.low, s = a.high * b.high
            return Scalar(min(min(p, q), min(r, s)).nextDown, max(max(p, q), max(r, s)).nextUp)
        }

        var squared: Scalar {
            let a = low * low, b = high * high
            return Scalar(low <= 0 && high >= 0 ? 0 : min(a, b).nextDown, max(a, b).nextUp)
        }

        func union(_ other: Scalar) -> Scalar { Scalar(min(low, other.low), max(high, other.high)) }
    }
}
