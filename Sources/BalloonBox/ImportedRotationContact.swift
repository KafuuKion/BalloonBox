import simd

/// Finds the first blocking surface contact along a fixed-centre turn.
/// The pivot, orientation and unit axis are expressed in the stationary mesh's local frame.
enum ImportedRotationContact {
    private typealias Point = ImportedRigidContact.Point
    private typealias Triangle = ImportedRigidContact.Triangle

    struct Result {
        let blockingFraction: Double?
        let beganAtContact: Bool
    }

    static func sweep(
        moving: ImportedRigidContact, stationary: ImportedRigidContact,
        pivot: SIMD3<Double>, orientation: simd_quatd, axis: SIMD3<Double>, radians: Double,
        checkingRecovery: Bool = false, translation: SIMD3<Double> = .zero
    ) -> Result {
        guard radians.isFinite, radians != 0, !moving.isEmpty, !stationary.isEmpty else {
            return Result(blockingFraction: nil, beganAtContact: false)
        }
        let directedAxis = radians < 0 ? -axis : axis
        let travel = abs(radians)
        // Inverting the relative motion keeps the smaller mesh moving in the traversal.
        if translation == .zero && moving.triangles.count > stationary.triangles.count {
            let inverse = orientation.inverse
            let sweep = Sweep(pivot: .zero, offset: inverse.act(-pivot), orientation: inverse,
                              axis: inverse.act(-directedAxis), translation: .zero)
            return sweep.test(moving: stationary, stationary: moving, travel: travel, checkingRecovery: checkingRecovery)
        } else {
            let sweep = Sweep(pivot: pivot, offset: .zero, orientation: orientation, axis: directedAxis,
                              translation: translation)
            return sweep.test(moving: moving, stationary: stationary, travel: travel, checkingRecovery: checkingRecovery)
        }
    }

    /// Finds the first new contact along a straight move at a fixed orientation.
    /// The origin, orientation and translation are in the stationary mesh's local frame;
    /// the fraction runs over the whole move. Feature pairs that already touch at the start
    /// are reported through `beganAtContact` and left to the caller, so a touching body can
    /// leave or slide; only contacts that begin later are timed.
    static func linearSweep(moving: ImportedRigidContact, stationary: ImportedRigidContact,
                            origin: SIMD3<Double>, orientation: simd_quatd,
                            translation: SIMD3<Double>) -> Result {
        guard translation != .zero, simd_reduce_max(simd_abs(translation)).isFinite,
              !moving.isEmpty, !stationary.isEmpty else {
            return Result(blockingFraction: nil, beganAtContact: false)
        }
        // Traverse with the smaller mesh moving; relative to it the other mesh moves backwards.
        if moving.triangles.count > stationary.triangles.count {
            let inverse = orientation.inverse
            return Linear(origin: inverse.act(-origin), orientation: inverse, translation: inverse.act(-translation))
                .test(moving: stationary, stationary: moving)
        }
        return Linear(origin: origin, orientation: orientation, translation: translation)
            .test(moving: moving, stationary: stationary)
    }

    private struct Linear {
        let origin: Point
        let orientation: simd_quatd
        let translation: Point
        private static let perFaceQueryLimit = 512

        private struct Box {
            let lower: Point
            let upper: Point

            func overlaps(_ other: ImportedRigidContact.Bounds) -> Bool {
                simd_reduce_min(upper - Point(other.lower)) >= 0 && simd_reduce_min(Point(other.upper) - lower) >= 0
            }
        }

        func test(moving: ImportedRigidContact, stationary: ImportedRigidContact) -> Result {
            let start = ImportedRigidContact.Pose(position: origin, orientation: orientation)
            // A translated box sweeps exactly the hull of its two end boxes.
            func swept(_ bounds: ImportedRigidContact.Bounds) -> Box {
                let lower = Point(bounds.lower)
                let upper = Point(bounds.upper)
                let centre = start.apply((lower + upper) * 0.5)
                let extent = start.absoluteRotation * ((upper - lower) * 0.5)
                let arithmetic = 64 * Double.ulpOfOne * (simd_length(simd_abs(centre) + extent) + simd_length(translation))
                let padding = Point(repeating: arithmetic)
                return Box(lower: simd_min(centre - extent, centre - extent + translation) - padding,
                           upper: simd_max(centre + extent, centre + extent + translation) + padding)
            }
            var earliest: Double?
            var touchesStart = false
            func visit(_ face: LinearTriangle, _ other: LinearTriangle) {
                let features = LinearFeatures(moving: face, stationary: other, translation: translation)
                // Conservative: a pair kept apart by either face's plane for the
                // whole move can neither touch nor cross, so it adds no event.
                guard !features.staysApart() else { return }
                let result = features.firstTime(upTo: earliest ?? 1)
                touchesStart = touchesStart || result.touchesStart
                if let time = result.time { earliest = time }
            }
            // A small moving mesh queries the stationary tree once per face, with that face's
            // own swept box, so only the pairs those boxes reach are visited.
            if moving.triangles.count <= Self.perFaceQueryLimit {
                guard let root = stationary.nodes.first else { return Result(blockingFraction: nil, beganAtContact: false) }
                var nodes: [Int] = []
                for a in moving.triangles.indices {
                    let box = swept(moving.triangles[a].bounds)
                    guard box.overlaps(root.bounds) else { continue }
                    let face = LinearTriangle(moving[a].transformed(by: start))
                    nodes.removeAll(keepingCapacity: true)
                    nodes.append(0)
                    while let index = nodes.popLast() {
                        let fixed = stationary.nodes[index]
                        guard box.overlaps(fixed.bounds) else { continue }
                        if let children = fixed.children {
                            nodes.append(children.x)
                            nodes.append(children.y)
                        } else {
                            for b in fixed.range where box.overlaps(stationary.triangles[b].bounds) {
                                visit(face, LinearTriangle(stationary[b]))
                            }
                        }
                    }
                }
                return Result(blockingFraction: earliest, beganAtContact: touchesStart)
            }
            var movingBoxes: [Int: Box] = [:]
            var movingFaces: [Int: (box: Box, face: LinearTriangle)] = [:]
            var stack = [SIMD2(0, 0)]
            while let pair = stack.popLast() {
                let mover = moving.nodes[pair.x]
                let fixed = stationary.nodes[pair.y]
                let box: Box
                if let cached = movingBoxes[pair.x] {
                    box = cached
                } else {
                    box = swept(mover.bounds)
                    movingBoxes[pair.x] = box
                }
                guard box.overlaps(fixed.bounds) else { continue }
                if let children = mover.children, fixed.children == nil || mover.range.count > fixed.range.count {
                    stack.append([children.x, pair.y])
                    stack.append([children.y, pair.y])
                } else if let children = fixed.children {
                    stack.append([pair.x, children.x])
                    stack.append([pair.x, children.y])
                } else {
                    for a in mover.range {
                        let prepared: (box: Box, face: LinearTriangle)
                        if let cached = movingFaces[a] {
                            prepared = cached
                        } else {
                            prepared = (swept(moving.triangles[a].bounds), LinearTriangle(moving[a].transformed(by: start)))
                            movingFaces[a] = prepared
                        }
                        for b in fixed.range where prepared.box.overlaps(stationary.triangles[b].bounds) {
                            visit(prepared.face, LinearTriangle(stationary[b]))
                        }
                    }
                }
            }
            return Result(blockingFraction: earliest, beganAtContact: touchesStart)
        }
    }

    /// A triangle without heap storage, for the many pairs of one straight sweep.
    private struct LinearTriangle {
        let a: Point
        let b: Point
        let c: Point
        let normal: Point

        init(_ triangle: Triangle) {
            a = triangle.a
            b = triangle.b
            c = triangle.c
            normal = triangle.normal
        }

        func vertex(_ index: Int) -> Point { index == 0 ? a : index == 1 ? b : c }
        func edge(_ index: Int) -> Edge { index == 0 ? Edge(a, b) : index == 1 ? Edge(b, c) : Edge(c, a) }

        /// Same test as `Face.contains`.
        func contains(_ point: Point, roundoff: Double) -> Bool {
            guard abs(simd_dot(normal, point - a)) <= roundoff else { return false }
            for index in 0..<3 {
                let edge = edge(index)
                let side = simd_dot(simd_cross(edge.direction, point - edge.start), normal)
                if side < -roundoff * simd_length(edge.direction) { return false }
            }
            return true
        }
    }

    /// Vertex-face and edge-edge contact times of two triangles under one straight
    /// relative move. Every supporting equation is linear in the move fraction.
    private struct LinearFeatures {
        let moving: LinearTriangle
        let stationary: LinearTriangle
        let translation: Point
        let roundoff: Double
        private static let timeError = 64 * Double.ulpOfOne

        init(moving: LinearTriangle, stationary: LinearTriangle, translation: Point) {
            self.moving = moving
            self.stationary = stationary
            self.translation = translation
            let coordinateScale = max(simd_length(moving.a), simd_length(moving.b), simd_length(moving.c),
                                      simd_length(stationary.a), simd_length(stationary.b), simd_length(stationary.c))
            roundoff = 256 * Double.ulpOfOne * (coordinateScale + simd_length(translation))
        }

        /// Either face's plane keeps the other triangle strictly on one side at both ends of
        /// the move, and so throughout it. The margin is wider than every contact tolerance below.
        func staysApart() -> Bool {
            let margin = 2 * roundoff
            func apart(_ s0: Double, _ s1: Double, _ s2: Double, shift: Double) -> Bool {
                let low = min(s0, s1, s2) + min(0, shift)
                let high = max(s0, s1, s2) + max(0, shift)
                return low > margin || high < -margin
            }
            let n = moving.normal
            if apart(simd_dot(n, stationary.a - moving.a), simd_dot(n, stationary.b - moving.a),
                     simd_dot(n, stationary.c - moving.a), shift: -simd_dot(n, translation)) { return true }
            let m = stationary.normal
            return apart(simd_dot(m, moving.a - stationary.a), simd_dot(m, moving.b - stationary.a),
                         simd_dot(m, moving.c - stationary.a), shift: simd_dot(m, translation))
        }

        func firstTime(upTo limit: Double) -> (time: Double?, touchesStart: Bool) {
            // A pair touching at the start may slide in its contact plane; only
            // features that cross a plane later count as a new contact.
            let touching = touchesAtStart()
            var earliest: Double?
            func consider(_ time: Double?) {
                if let time, time <= (earliest ?? limit) { earliest = time }
            }
            for index in 0..<3 {
                consider(vertexTime(moving.vertex(index), velocity: translation, against: stationary,
                                    upTo: earliest ?? limit, sliding: touching))
            }
            for index in 0..<3 {
                consider(vertexTime(stationary.vertex(index), velocity: -translation, against: moving,
                                    upTo: earliest ?? limit, sliding: touching))
            }
            for first in 0..<3 {
                let edge = moving.edge(first)
                for second in 0..<3 {
                    consider(edgeTime(edge, against: stationary.edge(second), upTo: earliest ?? limit))
                }
            }
            return (earliest, touching)
        }

        private func touchesAtStart() -> Bool {
            for index in 0..<3 where touches(moving.vertex(index), stationary) { return true }
            for index in 0..<3 where touches(stationary.vertex(index), moving) { return true }
            for first in 0..<3 {
                let edge = moving.edge(first)
                for second in 0..<3 {
                    let fixed = stationary.edge(second)
                    let cross = simd_cross(edge.direction, fixed.direction)
                    let planeError = roundoff * simd_length(edge.direction) * simd_length(fixed.direction)
                    if abs(simd_dot(fixed.start - edge.start, cross)) <= planeError,
                       meets(start: edge.start, direction: edge.direction, fixed: fixed) { return true }
                }
            }
            return false
        }

        private func touches(_ vertex: Point, _ face: LinearTriangle) -> Bool {
            abs(simd_dot(face.normal, vertex - face.a)) <= roundoff * simd_length(face.normal) &&
                face.contains(vertex, roundoff: roundoff)
        }

        private func vertexTime(_ vertex: Point, velocity: Point, against face: LinearTriangle,
                                upTo limit: Double, sliding: Bool) -> Double? {
            if touches(vertex, face) { return nil }
            let scale = simd_length(face.normal)
            guard scale > 0 else { return nil }
            let gap = simd_dot(face.normal, vertex - face.a)
            let rate = simd_dot(face.normal, velocity)
            func verified(_ time: Double) -> Double? {
                guard time > Self.timeError, time <= limit + Self.timeError else { return nil }
                return face.contains(vertex + time * velocity, roundoff: roundoff) ? min(time, limit) : nil
            }
            if abs(rate) > roundoff * scale { return verified(-gap / rate) }
            // Moving within the face's plane: a new touch can only enter through a side.
            guard !sliding, abs(gap) <= roundoff * scale else { return nil }
            var earliest: Double?
            for index in 0..<3 {
                let edge = face.edge(index)
                let normal = simd_cross(edge.direction, face.normal)
                let sideRate = simd_dot(normal, velocity)
                guard abs(sideRate) > roundoff * simd_length(normal) else { continue }
                if let time = verified(-simd_dot(normal, vertex - edge.start) / sideRate), time <= (earliest ?? limit) {
                    earliest = time
                }
            }
            return earliest
        }

        private func edgeTime(_ edge: Edge, against fixed: Edge, upTo limit: Double) -> Double? {
            let cross = simd_cross(edge.direction, fixed.direction)
            let planeError = roundoff * simd_length(edge.direction) * simd_length(fixed.direction)
            let offset = simd_dot(fixed.start - edge.start, cross)
            // Touching at the start, or parallel to the supporting plane: no new edge crossing.
            if abs(offset) <= planeError { return nil }
            let rate = simd_dot(translation, cross)
            guard abs(rate) > planeError else { return nil }
            let time = offset / rate
            guard time > Self.timeError, time <= limit + Self.timeError,
                  meets(start: edge.start + time * translation, direction: edge.direction, fixed: fixed) else { return nil }
            return min(time, limit)
        }

        private func meets(start: Point, direction: Point, fixed: Edge) -> Bool {
            let cross = simd_cross(direction, fixed.direction)
            let squared = simd_length_squared(cross)
            guard squared > 0 else { return false }
            let movingError = roundoff / simd_length(direction)
            let fixedError = roundoff / simd_length(fixed.direction)
            let between = fixed.start - start
            let alongMoving = simd_dot(simd_cross(between, fixed.direction), cross) / squared
            let alongFixed = simd_dot(simd_cross(between, direction), cross) / squared
            guard alongMoving >= -movingError, alongMoving <= 1 + movingError,
                  alongFixed >= -fixedError, alongFixed <= 1 + fixedError else { return false }
            return simd_distance(start + alongMoving * direction, fixed.start + alongFixed * fixed.direction) <= roundoff
        }
    }

    private struct Sweep {
        let pivot: Point
        let offset: Point
        let orientation: simd_quatd
        let axis: Point
        let translation: Point

        func test(moving: ImportedRigidContact, stationary: ImportedRigidContact,
                  travel: Double, checkingRecovery: Bool) -> Result {
            // Only a fixed centre makes the geometry periodic. Splits tighten the
            // bounds and do not replace the finite-feature tests within each span.
            let total = translation == .zero ? min(travel, 2 * .pi) : travel
            let count = Int(max(1, min(ceil(total / (.pi / 90)), Double(Int32.max))))
            var beganAtContact = false
            for part in 0..<count {
                let start = total * Double(part) / Double(count)
                let end = total * Double(part + 1) / Double(count)
                let span = Span(sweep: self, start: start, end: end, travel: travel)
                let result = span.firstAngle(moving: moving, stationary: stationary, includesStart: part == 0,
                                             checkingRecovery: checkingRecovery)
                beganAtContact = beganAtContact || result.touchesStart
                if let local = result.angle {
                    return Result(blockingFraction: (start + local) / travel, beganAtContact: beganAtContact)
                }
            }
            return Result(blockingFraction: nil, beganAtContact: beganAtContact)
        }
    }

    private struct Span {
        let pivot: Point
        let axis: Point
        let length: Double
        let first: ImportedRigidContact.Pose
        let last: ImportedRigidContact.Pose
        let offsetInMesh: Point
        let translation: Point

        init(sweep: Sweep, start: Double, end: Double, travel: Double) {
            pivot = sweep.pivot + (start / travel) * sweep.translation
            axis = sweep.axis
            length = end - start
            translation = (length / travel) * sweep.translation
            let startTurn = simd_quatd(angle: start, axis: axis)
            let endTurn = simd_quatd(angle: end, axis: axis)
            first = ImportedRigidContact.Pose(position: startTurn.act(sweep.offset),
                                             orientation: startTurn * sweep.orientation)
            last = ImportedRigidContact.Pose(position: endTurn.act(sweep.offset) + translation,
                                            orientation: endTurn * sweep.orientation)
            offsetInMesh = sweep.orientation.inverse.act(sweep.offset)
        }

        private struct SweptBounds {
            let lower: Point
            let upper: Point

            func overlaps(_ other: ImportedRigidContact.Bounds, relativeTo pivot: Point) -> Bool {
                simd_reduce_min(upper - (Point(other.lower) - pivot)) >= 0 &&
                    simd_reduce_min((Point(other.upper) - pivot) - lower) >= 0
            }
        }

        private func swept(_ bounds: ImportedRigidContact.Bounds) -> SweptBounds {
            let lower = Point(bounds.lower)
            let upper = Point(bounds.upper)
            let centre = (lower + upper) * 0.5
            let extent = (upper - lower) * 0.5
            let firstCentre = first.apply(centre)
            let lastCentre = last.apply(centre)
            let firstExtent = first.absoluteRotation * extent
            let lastExtent = last.absoluteRotation * extent
            // Each coordinate's angular acceleration is bounded by the pivot radius.
            // Its deviation from the endpoint chord is at most radius * angle² / 8.
            let radius = simd_length(simd_abs(offsetInMesh + centre) + extent)
            let arithmetic = 64 * Double.ulpOfOne * (radius + simd_length(pivot) + simd_length(translation))
            let padding = Point(repeating: radius * length * length / 8 + arithmetic)
            return SweptBounds(lower: simd_min(firstCentre - firstExtent, lastCentre - lastExtent) - padding,
                               upper: simd_max(firstCentre + firstExtent, lastCentre + lastExtent) + padding)
        }

        func firstAngle(moving: ImportedRigidContact, stationary: ImportedRigidContact,
                        includesStart: Bool, checkingRecovery: Bool) -> (angle: Double?, touchesStart: Bool) {
            var movingBounds: [Int: SweptBounds] = [:]
            var stack = [SIMD2(0, 0)]
            var earliest: Double?
            var touchesStart = false
            while let pair = stack.popLast() {
                let rotating = moving.nodes[pair.x]
                let fixed = stationary.nodes[pair.y]
                let bounds: SweptBounds
                if let cached = movingBounds[pair.x] {
                    bounds = cached
                } else {
                    bounds = swept(rotating.bounds)
                    movingBounds[pair.x] = bounds
                }
                guard bounds.overlaps(fixed.bounds, relativeTo: pivot) else { continue }
                if let children = rotating.children, fixed.children == nil || rotating.range.count > fixed.range.count {
                    stack.append([children.x, pair.y])
                    stack.append([children.y, pair.y])
                } else if let children = fixed.children {
                    stack.append([pair.x, children.x])
                    stack.append([pair.x, children.y])
                } else {
                    for a in rotating.range {
                        let rotatingFaceBounds = swept(moving.triangles[a].bounds)
                        let first = moving[a].transformed(by: self.first)
                        for b in fixed.range where rotatingFaceBounds.overlaps(stationary.triangles[b].bounds, relativeTo: pivot) {
                            let face = stationary[b]
                            let second = Triangle(a: face.a - pivot, b: face.b - pivot, c: face.c - pivot)
                            let pair = Features(moving: first, stationary: second, axis: axis,
                                                 translation: translation, span: length)
                            let result = pair.firstAngle(upTo: earliest ?? length,
                                                         includesStart: includesStart,
                                                         checkingRecovery: checkingRecovery)
                            touchesStart = touchesStart || result.touchesStart
                            if let angle = result.angle { earliest = angle }
                            if earliest == 0 { return (0, touchesStart) }
                        }
                    }
                }
            }
            return (earliest, touchesStart)
        }
    }

    private struct Equation {
        let constant: Double
        let cosine: Double
        let sine: Double
        let error: Double

        static func rotatingDot(_ point: Point, normal: Point, axis: Point, subtract: Double) -> Self {
            let parallel = axis * simd_dot(axis, point)
            let radial = point - parallel
            return Self(constant: simd_dot(normal, parallel) - subtract,
                        cosine: simd_dot(normal, radial), sine: simd_dot(normal, simd_cross(axis, radial)),
                        error: 64 * Double.ulpOfOne * (simd_length(point) * simd_length(normal) + abs(subtract)))
        }

        static func - (lhs: Self, rhs: Self) -> Self {
            Self(constant: lhs.constant - rhs.constant, cosine: lhs.cosine - rhs.cosine,
                 sine: lhs.sine - rhs.sine, error: lhs.error + rhs.error)
        }

        var isIdenticallyZero: Bool { max(abs(constant), abs(cosine), abs(sine)) <= error }

        var startsAtZero: Bool { abs(constant + cosine) <= error }

        // All roots of C + A cos(angle) + B sin(angle) on this span, including tangencies.
        func roots(upTo limit: Double, afterVerifiedOrigin: Bool = false, visit: (Double) -> Void) {
            let angularError = 64 * Double.ulpOfOne
            if afterVerifiedOrigin {
                // The finite features meet at angle zero. Factor that root out in the
                // half-angle form to preserve a distinct root later in this short span.
                guard abs(cosine) > error else { return }
                let next = 2 * atan(sine / cosine)
                if next > 0 && next <= limit + angularError { visit(min(next, limit)) }
                return
            }
            let amplitude = sqrt(cosine * cosine + sine * sine)
            guard amplitude > error, abs(constant) <= amplitude + error else { return }
            let phase = atan2(sine, cosine)
            let delta = acos(simd_clamp(-constant / amplitude, -1, 1))
            func visitRoot(_ root: Double) {
                var angle = root
                if angle < -angularError { angle += 2 * .pi }
                if angle >= 2 * .pi - angularError { angle -= 2 * .pi }
                if angle >= -angularError && angle <= limit + angularError {
                    visit(simd_clamp(angle, 0, limit))
                }
            }
            visitRoot(phase - delta)
            if delta > 0 && delta < .pi { visitRoot(phase + delta) }
        }
    }

    /// The supporting-feature equation for a translating pivot is
    /// E(angle) + t D(angle), where angle = span * t.
    private struct CombinedEquation {
        let base: Equation
        let drift: Equation
        let span: Double

        var isIdenticallyZero: Bool {
            // Writing the constant term this way also covers translations that
            // leave a coplanar vertex in the plane for the whole span.
            base.isIdenticallyZero && drift.isIdenticallyZero
        }

        func roots(upTo limit: Double, afterVerifiedOrigin: Bool = false, visit: (Double) -> Void) {
            let error = base.error * max(1, span * span) + drift.error
            let changing = abs(drift.cosine) + abs(drift.sine)
            let rotating = abs(base.cosine) + abs(base.sine) + changing
            let curvature: Double
            if afterVerifiedOrigin {
                // For G(t) = F(t)/t with F(0) = 0, G″ is the weighted
                // integral of F‴ and is bounded by a third of its maximum.
                curvature = span * span * (span * rotating / 3 + changing)
            } else {
                curvature = span * span * rotating + 2 * span * changing
            }
            func evaluate(_ t: Double) -> (value: Double, slope: Double) {
                let x = span * t
                let cosine = cos(x)
                let sine = sin(x)
                if afterVerifiedOrigin {
                    // Factor out only the verified origin root. The sinc form
                    // retains later roots without division by a tiny time.
                    let (full, fullSlope) = Self.sinc(x)
                    let (half, halfSlope) = Self.sinc(x * 0.5)
                    let a = -0.5 * base.cosine * span * span
                    let value = a * t * half * half + base.sine * span * full +
                        drift.constant + drift.cosine * cosine + drift.sine * sine
                    let slope = a * half * (half + x * halfSlope) + base.sine * span * span * fullSlope +
                        span * (-drift.cosine * sine + drift.sine * cosine)
                    return (value, slope)
                }
                let a = base.cosine + t * drift.cosine
                let b = base.sine + t * drift.sine
                let value = base.constant + t * drift.constant + a * cosine + b * sine
                let slope = drift.constant + drift.cosine * cosine + drift.sine * sine +
                    span * (-a * sine + b * cosine)
                return (value, slope)
            }

            let timeError = 32 * Double.ulpOfOne
            func keep(_ time: Double) {
                if time != 0 || !afterVerifiedOrigin { visit(time * span) }
            }
            var pending = [(0.0, min(1, limit / span))]
            while let (lower, upper) = pending.popLast() {
                let middle = (lower + upper) * 0.5
                let half = (upper - lower) * 0.5
                let atMiddle = evaluate(middle)
                let variation = (abs(atMiddle.slope) + 0.5 * curvature * half) * half
                guard abs(atMiddle.value) <= variation + error else { continue }
                if abs(atMiddle.slope) > curvature * half + error {
                    var lo = lower
                    var hi = upper
                    let lowValue = evaluate(lo).value
                    let highValue = evaluate(hi).value
                    if abs(lowValue) <= error { keep(lo) }
                    if abs(highValue) <= error { keep(hi) }
                    guard (lowValue < 0) != (highValue < 0) else { continue }
                    while hi - lo > timeError {
                        let split = (lo + hi) * 0.5
                        if (evaluate(split).value < 0) == (lowValue < 0) { lo = split }
                        else { hi = split }
                    }
                    keep((lo + hi) * 0.5)
                } else if upper - lower <= timeError || variation <= error {
                    // A flat root still needs a finite triangle witness.
                    keep(lower)
                    keep(middle)
                    keep(upper)
                } else {
                    pending.append((middle, upper))
                    pending.append((lower, middle))
                }
            }
        }

        private static func sinc(_ x: Double) -> (Double, Double) {
            if abs(x) < 0.05 {
                // Taylor form avoids cancellation at the origin. This switch changes
                // only how the same trigonometric expression is evaluated.
                let x2 = x * x
                let value = 1 + x2 * (-1.0 / 6 + x2 * (1.0 / 120 + x2 * (-1.0 / 5040 + x2 / 362880)))
                let rate = x * (-1.0 / 3 + x2 * (1.0 / 30 + x2 * (-1.0 / 840 + x2 / 45360)))
                return (value, rate)
            }
            return (sin(x) / x, (x * cos(x) - sin(x)) / (x * x))
        }
    }

    private struct Edge {
        let start: Point
        let direction: Point

        init(_ start: Point, _ end: Point) {
            self.start = start
            direction = end - start
        }
    }

    private struct Face {
        let vertices: [Point]
        let edges: [Edge]
        let normal: Point

        init(_ triangle: Triangle) {
            vertices = [triangle.a, triangle.b, triangle.c]
            edges = [Edge(triangle.a, triangle.b), Edge(triangle.b, triangle.c), Edge(triangle.c, triangle.a)]
            normal = triangle.normal
        }

        func contains(_ point: Point, roundoff: Double) -> Bool {
            guard abs(simd_dot(normal, point - vertices[0])) <= roundoff else { return false }
            return edges.allSatisfy { edge in
                let side = simd_dot(simd_cross(edge.direction, point - edge.start), normal)
                return side >= -roundoff * simd_length(edge.direction)
            }
        }
    }

    private struct Features {
        let moving: Face
        let stationary: Face
        let axis: Point
        let roundoff: Double
        let translation: Point
        let span: Double

        init(moving: Triangle, stationary: Triangle, axis: Point, translation: Point = .zero, span: Double = 0) {
            self.moving = Face(moving)
            self.stationary = Face(stationary)
            self.axis = axis
            self.translation = translation
            self.span = span
            let coordinateScale = (self.moving.vertices + self.stationary.vertices).map(simd_length).max() ?? 0
            roundoff = 256 * Double.ulpOfOne * (coordinateScale + simd_length(translation))
        }

        func firstAngle(upTo limit: Double, includesStart: Bool,
                        checkingRecovery: Bool) -> (angle: Double?, touchesStart: Bool) {
            var earliest: Double?
            var opening: Bool?
            func opensAtStart() -> Bool {
                if let opening { return opening }
                let separates = separatesImmediately()
                opening = separates
                return separates
            }
            let allowsOpening: (() -> Bool)? = includesStart ? opensAtStart : nil
            let leaving: ((Double) -> Bool)? = checkingRecovery ? { angle in isLeaving(at: angle) } : nil

            for vertex in moving.vertices {
                if let angle = vertexAngle(vertex, against: stationary, axis: axis, inverse: false, upTo: earliest ?? limit,
                                           allowsOpening: allowsOpening, leaving: leaving) {
                    earliest = angle
                }
            }
            // In the moving frame the stationary vertex follows the inverse arc.
            for vertex in stationary.vertices {
                if let angle = vertexAngle(vertex, against: moving, axis: -axis, inverse: true, upTo: earliest ?? limit,
                                           allowsOpening: allowsOpening, leaving: leaving) {
                    earliest = angle
                }
            }
            for edge in moving.edges {
                for fixed in stationary.edges {
                    if let angle = edgeAngle(edge, against: fixed, upTo: earliest ?? limit,
                                             allowsOpening: allowsOpening, leaving: leaving) {
                        earliest = angle
                    }
                }
            }
            return (earliest, opening != nil)
        }

        private func isLeaving(at angle: Double) -> Bool {
            let turn = simd_quatd(angle: angle, axis: axis)
            let start = moving.vertices.map(turn.act)
            let movingTriangle = Triangle(a: start[0], b: start[1], c: start[2])
            let offset = translation == .zero ? .zero : (angle / span) * translation
            let fixed = stationary.vertices
            let fixedTriangle = Triangle(a: fixed[0] - offset, b: fixed[1] - offset, c: fixed[2] - offset)
            // Preserve a new entry or a grazing hit during the rounding recovery.
            return Features(moving: movingTriangle, stationary: fixedTriangle, axis: axis,
                            translation: translation, span: span).separatesImmediately() &&
                !Features(moving: movingTriangle, stationary: fixedTriangle, axis: -axis,
                          translation: -translation, span: span).separatesImmediately()
        }

        /// A true support plane that opens under the signed relative rotation
        /// separates the finite pair. Its sign does not depend on triangle winding.
        private func separatesImmediately() -> Bool {
            // Mixed support uses normalized time; the pure path keeps its prior
            // per-radian derivative. Inverse motion rotates the translated point.
            let angularRate = translation == .zero ? axis : span * axis
            func separates(_ moving: Face, from fixed: Face, normal: Point, inverse: Bool = false,
                           rate: Point = .zero, acceleration: Point = .zero) -> Bool {
                let scale = simd_length(normal)
                guard scale > 0 else { return false }
                let gapError = roundoff * scale
                let rateError = roundoff * (scale + simd_length(rate))
                let accelerationError = roundoff * (scale + 2 * simd_length(rate) + simd_length(acceleration))
                var positive = true
                var negative = true
                let turn = inverse ? -angularRate : angularRate
                let drift = inverse ? -translation : translation
                let inverseDriftCurvature = inverse ? 2 * simd_cross(turn, drift) : .zero
                for point in moving.vertices {
                    let angularVelocity = simd_cross(turn, point)
                    let velocity = angularVelocity + drift
                    let curvature = simd_cross(turn, angularVelocity) + inverseDriftCurvature
                    for target in fixed.vertices {
                        let offset = point - target
                        let gap = simd_dot(normal, offset)
                        let slope = simd_dot(normal, velocity) + simd_dot(rate, offset)
                        let bend = simd_dot(normal, curvature) + 2 * simd_dot(rate, velocity) +
                            simd_dot(acceleration, offset)
                        // A resolved derivative proves the right-hand sign. Higher
                        // order grazing with no resolved sign stays constrained.
                        let sign: Double
                        if abs(gap) > gapError { sign = gap }
                        else if abs(slope) > rateError { sign = slope }
                        else { sign = abs(bend) > accelerationError ? bend : 0 }
                        positive = positive && sign > 0
                        negative = negative && sign < 0
                        if !positive && !negative { return false }
                    }
                }
                return positive || negative
            }

            if separates(moving, from: stationary, normal: stationary.normal) ||
                separates(stationary, from: moving, normal: moving.normal, inverse: true) { return true }

            for edge in stationary.edges {
                let normal = simd_cross(edge.direction, stationary.normal)
                if separates(moving, from: stationary, normal: normal) { return true }
            }
            for edge in moving.edges {
                let normal = simd_cross(edge.direction, moving.normal)
                if separates(stationary, from: moving, normal: normal, inverse: true) { return true }
                let edgeRate = simd_cross(angularRate, edge.direction)
                let edgeAcceleration = simd_cross(angularRate, edgeRate)
                for fixed in stationary.edges {
                    if separates(moving, from: stationary,
                                 normal: simd_cross(edge.direction, fixed.direction),
                                 rate: simd_cross(edgeRate, fixed.direction),
                                 acceleration: simd_cross(edgeAcceleration, fixed.direction)) { return true }
                }
            }
            return false
        }

        private func vertexAngle(_ vertex: Point, against face: Face, axis: Point, inverse: Bool, upTo limit: Double,
                                 allowsOpening: (() -> Bool)?, leaving: ((Double) -> Bool)?) -> Double? {
            let plane = Equation.rotatingDot(vertex, normal: face.normal, axis: axis,
                                             subtract: simd_dot(face.normal, face.vertices[0]))
            let atOrigin = allowsOpening != nil && abs(plane.constant + plane.cosine) <= plane.error + roundoff &&
                face.contains(vertex, roundoff: roundoff)
            if atOrigin && allowsOpening?() == false { return 0 }

            if translation != .zero {
                func drift(along normal: Point) -> Equation {
                    if inverse { return Equation.rotatingDot(-translation, normal: normal, axis: axis, subtract: 0) }
                    return Equation(constant: simd_dot(translation, normal), cosine: 0, sine: 0,
                                    error: 64 * Double.ulpOfOne * simd_length(translation) * simd_length(normal))
                }
                var earliest: Double?
                func verify(_ angle: Double) {
                    guard angle <= (earliest ?? limit) else { return }
                    let turn = simd_quatd(angle: angle, axis: axis)
                    let offset = (angle / span) * translation
                    let point = inverse ? turn.act(vertex - offset) : turn.act(vertex) + offset
                    if face.contains(point, roundoff: roundoff), leaving?(angle) != true { earliest = angle }
                }
                let equation = CombinedEquation(base: plane, drift: drift(along: face.normal), span: span)
                if equation.isIdenticallyZero {
                    if !atOrigin { verify(0) }
                    for edge in face.edges {
                        let normal = simd_cross(edge.direction, face.normal)
                        let side = Equation.rotatingDot(vertex, normal: normal, axis: axis,
                                                        subtract: simd_dot(normal, edge.start))
                        CombinedEquation(base: side, drift: drift(along: normal), span: span)
                            .roots(upTo: earliest ?? limit, afterVerifiedOrigin: atOrigin && side.startsAtZero,
                                   visit: verify)
                    }
                } else {
                    equation.roots(upTo: limit, afterVerifiedOrigin: atOrigin, visit: verify)
                }
                return earliest
            }
            var earliest: Double?
            func verify(_ angle: Double) {
                guard angle <= (earliest ?? limit) else { return }
                let point = simd_quatd(angle: angle, axis: axis).act(vertex)
                if face.contains(point, roundoff: roundoff), leaving?(angle) != true { earliest = angle }
            }
            if plane.isIdenticallyZero {
                if !atOrigin { verify(0) }
                // A vertex that stays in the plane can first enter only through a side.
                for edge in face.edges {
                    let normal = simd_cross(edge.direction, face.normal)
                    let side = Equation.rotatingDot(vertex, normal: normal, axis: axis,
                                                    subtract: simd_dot(normal, edge.start))
                    side.roots(upTo: earliest ?? limit, afterVerifiedOrigin: atOrigin && side.startsAtZero,
                               visit: verify)
                }
            } else {
                plane.roots(upTo: limit, afterVerifiedOrigin: atOrigin, visit: verify)
            }
            return earliest
        }

        private func edgeAngle(_ edge: Edge, against fixed: Edge, upTo limit: Double,
                               allowsOpening: (() -> Bool)?, leaving: ((Double) -> Bool)?) -> Double? {
            // The scalar triple product for supporting-line coplanarity has two
            // rotating terms. Rotating the cross product preserves its coefficients.
            let first = Equation.rotatingDot(edge.direction, normal: simd_cross(fixed.direction, fixed.start),
                                             axis: axis, subtract: 0)
            let second = Equation.rotatingDot(simd_cross(edge.start, edge.direction), normal: fixed.direction,
                                              axis: axis, subtract: 0)
            let equation = first - second
            let movingError = roundoff / simd_length(edge.direction)
            let fixedError = roundoff / simd_length(fixed.direction)
            func meets(start: Point, direction: Point) -> Bool {
                let cross = simd_cross(direction, fixed.direction)
                let squared = simd_length_squared(cross)
                guard squared > 0 else { return false }
                let between = fixed.start - start
                let alongMoving = simd_dot(simd_cross(between, fixed.direction), cross) / squared
                let alongFixed = simd_dot(simd_cross(between, direction), cross) / squared
                guard alongMoving >= -movingError, alongMoving <= 1 + movingError,
                      alongFixed >= -fixedError, alongFixed <= 1 + fixedError else { return false }
                let witness = start + alongMoving * direction
                let other = fixed.start + alongFixed * fixed.direction
                return simd_distance(witness, other) <= roundoff
            }

            let planeError = roundoff * simd_length(edge.direction) * simd_length(fixed.direction)
            let atOrigin = allowsOpening != nil && abs(equation.constant + equation.cosine) <= equation.error + planeError &&
                meets(start: edge.start, direction: edge.direction)
            if atOrigin && allowsOpening?() == false { return 0 }

            if translation != .zero {
                let drift = Equation.rotatingDot(edge.direction, normal: simd_cross(translation, fixed.direction),
                                                 axis: axis, subtract: 0)
                let combined = CombinedEquation(base: equation, drift: drift, span: span)
                guard !combined.isIdenticallyZero else { return nil }
                var earliest: Double?
                combined.roots(upTo: limit, afterVerifiedOrigin: atOrigin) { angle in
                    guard angle <= (earliest ?? limit) else { return }
                    let turn = simd_quatd(angle: angle, axis: axis)
                    let start = turn.act(edge.start) + (angle / span) * translation
                    if meets(start: start, direction: turn.act(edge.direction)), leaving?(angle) != true {
                        earliest = angle
                    }
                }
                return earliest
            }

            var earliest: Double?
            // Persistently coplanar segments can start meeting at an endpoint,
            // which is also a vertex-face event above.
            equation.roots(upTo: limit, afterVerifiedOrigin: atOrigin) { angle in
                guard angle <= (earliest ?? limit) else { return }
                let turn = simd_quatd(angle: angle, axis: axis)
                if meets(start: turn.act(edge.start), direction: turn.act(edge.direction)), leaving?(angle) != true {
                    earliest = angle
                }
            }
            return earliest
        }
    }
}
