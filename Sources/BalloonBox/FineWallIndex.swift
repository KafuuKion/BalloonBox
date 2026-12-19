// Batch-bound broad phase and fresh strict witnesses.
// Compile without fast-math.
import Darwin
import simd

public struct SweptBoxQuery {
    public let centres: [SIMD3<Float>]
    public let radii: [SIMD3<Double>]
    public init(centres: [SIMD3<Float>], radii: [SIMD3<Double>]) {
        self.centres = centres; self.radii = radii
    }
}
public struct IndexedFace {
    public let vertices: SIMD3<UInt32>
    public init(_ vertices: SIMD3<UInt32>) { self.vertices = vertices }
}
public struct FacePair: Hashable, Comparable {
    public let a: Int, b: Int
    public static func < (x: Self, y: Self) -> Bool { x.a == y.a ? x.b < y.b : x.a < y.a }
}
public enum WitnessError: Error { case invalidInput, queryOutOfBatch, unsupportedFloatingPoint, cancelled }

// Runtime arithmetic uses parsed values to exercise both subnormal input and
// output. This check complements the required non-fast-math compile settings.
private func checkFloatingPointEnvironment() throws {
    guard fegetround() == FE_TONEAREST,
          let normal = Double("2.2250738585072014e-308"),
          let half = Double("0.5"),
          let tiny = Double("4.9406564584124654e-324"),
          normal * half != 0, tiny * 2 != 0 else {
        throw WitnessError.unsupportedFloatingPoint
    }
}
public struct WitnessResult {
    /// Recorded candidate face pairs for this box, with global topology indices.
    public let live: [FacePair]
    public let noAxis: [FacePair]
    public let deferred: [FacePair]
    public let deferredCount: Int
    public let affectedAreaDeferred: [Int]
    public let cacheAttempts: Int, cachePassed: Int
    /// True only when the strict kernel proved every affected face and candidate pair.
    public var fullyProven: Bool { deferredCount == 0 && affectedAreaDeferred.isEmpty }
}
private struct Box {
    var lo: SIMD3<Double>, hi: SIMD3<Double>
    func overlaps(_ b: Box) -> Bool {
        hi.x >= b.lo.x && b.hi.x >= lo.x && hi.y >= b.lo.y && b.hi.y >= lo.y && hi.z >= b.lo.z && b.hi.z >= lo.z
    }
    mutating func include(_ b: Box) {
        lo = simd_min(lo, b.lo)
        hi = simd_max(hi, b.hi)
    }
}
private func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
    SIMD3(a.y*b.z-a.z*b.y, a.z*b.x-a.x*b.z, a.x*b.y-a.y*b.x)
}
private func unit(_ a: SIMD3<Double>) -> SIMD3<Double> {
    let n = (a.x*a.x+a.y*a.y+a.z*a.z).squareRoot()
    return n > 0 && n.isFinite ? a/n : .zero
}

// Each instance owns an immutable, single-frame input batch and topology.
// Every changed or nonzero-radius vertex must have all incident faces marked
// affected. Each query uses its prebound ordinal and recomputes all evidence.
// No-axis pairs are included in deferred; deferred requires an exact fallback.
// Instances mutate the proposed-axis cache and must be used serially.
public final class FineWallIndex {
    private let faces: [IndexedFace], affected: [Bool], queries: [SweptBoxQuery]
    private let tree: FineWallBoxTree
    private let owners: [Int]
    private let singleQueryBoxes: [Box]?
    private var proposal: [FacePair: SIMD3<Double>] = [:]
    public init(faces: [IndexedFace], affected: [Bool], queries: [SweptBoxQuery],
                observed: [[SIMD3<Float>]] = [], cancelled: () -> Bool = { false }) throws {
        if cancelled() { throw WitnessError.cancelled }
        try checkFloatingPointEnvironment()
        guard !faces.isEmpty, affected.count == faces.count,
              let first = queries.first, !first.centres.isEmpty else { throw WitnessError.invalidInput }
        let count = first.centres.count
        let reference = observed.first ?? first.centres
        guard reference.count == count else { throw WitnessError.invalidInput }
        var moved = Array(repeating: false, count: count)
        for q in queries {
            guard q.centres.count == count && q.radii.count == count else { throw WitnessError.invalidInput }
            for i in 0..<count {
                if i & 1023 == 0, cancelled() { throw WitnessError.cancelled }
                for k in 0..<3 {
                    let c = q.centres[i][k], r = q.radii[i][k]
                    guard c.isFinite && r.isFinite && r >= 0 else { throw WitnessError.invalidInput }
                    if r != 0 || c != reference[i][k] { moved[i] = true }
                }
            }
        }
        for points in observed {
            guard points.count == count else { throw WitnessError.invalidInput }
            var containing = Array(queries.indices)
            for i in points.indices {
                if i & 1023 == 0, cancelled() { throw WitnessError.cancelled }
                let p = points[i]
                guard p.x.isFinite && p.y.isFinite && p.z.isFinite else { throw WitnessError.invalidInput }
                if p != reference[i] { moved[i] = true }
                // A sample is a complete pose. All its vertices must fit
                // together in one box, not in different boxes independently.
                containing.removeAll { j in
                    let q = queries[j]
                    return !FineWallExactGeometry.contains(p, centre: q.centres[i], radius: q.radii[i])
                }
                guard !containing.isEmpty else { throw WitnessError.invalidInput }
            }
        }
        for i in faces.indices {
            if i & 1023 == 0, cancelled() { throw WitnessError.cancelled }
            let v = faces[i].vertices
            guard v.x != v.y && v.x != v.z && v.y != v.z,
                  Int(v.x) < count && Int(v.y) < count && Int(v.z) < count else { throw WitnessError.invalidInput }
            if moved[Int(v.x)] || moved[Int(v.y)] || moved[Int(v.z)] {
                guard affected[i] else { throw WitnessError.invalidInput }
            }
        }
        self.faces = faces
        self.affected = affected
        self.queries = queries
        let owners = faces.indices.filter { affected[$0] }
        self.owners = owners
        guard let initial = owners.first else {
            tree = FineWallBoxTree()
            singleQueryBoxes = nil
            return
        }

        // Union per face over the exact bound batch. Fixed neighbouring
        // faces are included whenever their boxes overlap the moving region.
        var union = try Self.faceBoxes(faces, first, cancelled: cancelled)
        singleQueryBoxes = queries.count == 1 ? union : nil
        for q in queries.dropFirst() {
            let boxes = try Self.faceBoxes(faces, q, cancelled: cancelled)
            for i in union.indices {
                if i & 1023 == 0, cancelled() { throw WitnessError.cancelled }
                union[i].include(boxes[i])
            }
        }
        var region = union[initial]
        for i in owners { region.include(union[i]) }
        tree = try FineWallBoxTree(union, region: region, cancelled: cancelled)
    }

    private static func faceBoxes(_ faces: [IndexedFace], _ q: SweptBoxQuery,
                                  cancelled: () -> Bool) throws -> [Box] {
        let vertices: [Box] = try q.centres.indices.map { i in
            if i & 1023 == 0, cancelled() { throw WitnessError.cancelled }
            var lo = SIMD3<Double>.zero, hi = lo
            for k in 0..<3 {
                let c = Double(q.centres[i][k]), r = q.radii[i][k]
                lo[k] = r == 0 ? c : (c-r).nextDown
                hi[k] = r == 0 ? c : (c+r).nextUp
            }
            return Box(lo: lo, hi: hi)
        }
        return try faces.indices.map { i in
            if i & 1023 == 0, cancelled() { throw WitnessError.cancelled }
            let f = faces[i].vertices
            var b = vertices[Int(f.x)]
            b.include(vertices[Int(f.y)])
            b.include(vertices[Int(f.z)])
            return b
        }
    }

    /// Diagnostic callers collect keys. Runtime callers receive deferred
    /// pairs as they are found, so an exact crossing can end the query early.
    public func query(_ ordinal: Int, recording: Bool = true, cancelled: () -> Bool = { false },
                      onDeferred: (FacePair) throws -> Void = { _ in }) throws -> WitnessResult {
        if cancelled() { throw WitnessError.cancelled }
        try checkFloatingPointEnvironment()
        guard queries.indices.contains(ordinal) else { throw WitnessError.queryOutOfBatch }
        guard !owners.isEmpty else {
            return WitnessResult(live: [], noAxis: [], deferred: [], deferredCount: 0, affectedAreaDeferred: [],
                                 cacheAttempts: 0, cachePassed: 0)
        }
        let q = queries[ordinal]
        let boxes = try singleQueryBoxes ?? Self.faceBoxes(faces, q, cancelled: cancelled)
        func vertex(_ id: UInt32) -> StrictFloatWitnessVertex {
            StrictFloatWitnessVertex(id: id, centre: q.centres[Int(id)], radius: q.radii[Int(id)])
        }
        func face(_ i: Int) -> StrictFloatWitnessFace {
            let v = faces[i].vertices; return StrictFloatWitnessFace(vertex(v.x),vertex(v.y),vertex(v.z))
        }
        var areaDeferred: [Int] = []
        for i in owners {
            if cancelled() { throw WitnessError.cancelled }
            if StrictFloatWitness.area(face(i)) != .proven { areaDeferred.append(i) }
        }
        var live: [FacePair] = [], noAxis: [FacePair] = [], deferred: [FacePair] = []
        var cacheAttempts = 0, cachePassed = 0
        var deferredCount = 0
        func deferPair(_ pair: FacePair) throws {
            deferredCount += 1
            if recording { deferred.append(pair) }
            try onDeferred(pair)
        }
        func tryPair(_ pair: FacePair) throws {
            if cancelled() { throw WitnessError.cancelled }
            if recording { live.append(pair) }
            let fa = face(pair.a), fb = face(pair.b)
            if let cached = proposal[pair] {
                cacheAttempts += 1
                switch StrictFloatWitness.separate(fa,fb,axis: cached) {
                case .proven: cachePassed += 1; return
                case .deferExact: break
                // This batch already validates finite vertices and IDs. The
                // original kernel can still decline its narrow numeric domain.
                case .invalid: try deferPair(pair); return
                }
            }
            let av = faces[pair.a].vertices, bv = faces[pair.b].vertices
            let idsA = [av.x,av.y,av.z], idsB = [bv.x,bv.y,bv.z]
            let shared = idsA.filter { idsB.contains($0) }.sorted()
            if shared.count == 3 { try deferPair(pair); return }
            func pos(_ id: UInt32) -> SIMD3<Double> { SIMD3<Double>(q.centres[Int(id)]) }
            let a = idsA.map(pos), b = idsB.map(pos)
            let ea = [a[1]-a[0],a[2]-a[1],a[0]-a[2]]
            let eb = [b[1]-b[0],b[2]-b[1],b[0]-b[2]]
            let na = cross(ea[0], -ea[2]), nb = cross(eb[0], -eb[2])
            var axes: [SIMD3<Double>] = []
            var rays: [SIMD3<Double>] = []
            if shared.count == 1 {
                let o = pos(shared[0]); rays = idsA.filter { $0 != shared[0] }.map { unit(pos($0)-o) }
                rays += idsB.filter { $0 != shared[0] }.map { unit(o-pos($0)) }
                axes.append(rays.reduce(.zero,+))
            }
            axes += [na, nb]
            if shared.count == 2 { axes.append(unit(na)+unit(nb)) }
            else {
                for x in ea {
                    axes += [cross(na,x),cross(nb,x)]
                    for y in eb { axes.append(cross(x,y)) }
                }
                for y in eb { axes += [cross(na,y),cross(nb,y)] }
                for i in rays.indices {
                    for j in rays.indices where j > i { axes += [cross(rays[i],rays[j]),rays[i]+rays[j]] }
                    axes += [cross(na,rays[i]),cross(nb,rays[i])]
                }
            }
            var usable = false, proven = false
            for axis in axes {
                let m = max(abs(axis.x),max(abs(axis.y),abs(axis.z)))
                if !m.isFinite || m == 0 || m > 1024 { continue }
                usable = true
                switch StrictFloatWitness.separate(fa,fb,axis: axis) {
                case .proven: proposal[pair] = axis; proven = true
                case .deferExact: break
                case .invalid: try deferPair(pair); return
                }
                if proven { break }
            }
            if !proven {
                if recording && !usable { noAxis.append(pair) }
                try deferPair(pair)
            }
        }
        for a in owners {
            if cancelled() { throw WitnessError.cancelled }
            try tree.visit(overlapping: boxes[a], cancelled: cancelled) { b in
                guard a != b, !affected[b] || a < b, boxes[a].overlaps(boxes[b]) else { return }
                try tryPair(FacePair(a: min(a, b), b: max(a, b)))
            }
        }
        if recording {
            live.sort()
            noAxis.sort()
            deferred.sort()
        }
        return WitnessResult(live: live, noAxis: noAxis, deferred: deferred, deferredCount: deferredCount,
                             affectedAreaDeferred: areaDeferred, cacheAttempts: cacheAttempts, cachePassed: cachePassed)
    }
}

// A hierarchy of union boxes supplies candidate indices. Each visit still
// overlaps the current boxes and recomputes its geometric certificate.
private struct FineWallBoxTree {
    private struct Node {
        let bounds: Box
        let members: Range<Int>
        let leftChild: Int
        let rightChild: Int
    }

    private var nodes: [Node] = []
    private var ids: [Int] = []

    init() {}

    init(_ boxes: [Box], region: Box, candidates: Range<Int>? = nil, cancelled: () -> Bool) throws {
        for i in candidates ?? boxes.indices {
            if i & 1023 == 0, cancelled() { throw WitnessError.cancelled }
            if boxes[i].overlaps(region) { ids.append(i) }
        }
        guard !ids.isEmpty else { return }
        // Even infinite broad bounds from representational overflow have
        // a finite partition coordinate. Bounds themselves remain outward.
        func midpoint(_ box: Box, _ axis: Int) -> Double {
            let m = 0.5 * box.lo[axis] + 0.5 * box.hi[axis]
            return m.isFinite ? m : 0
        }
        try build(ids.indices)

        @discardableResult
        func build(_ range: Range<Int>) throws -> Int {
            if cancelled() { throw WitnessError.cancelled }
            var bounds = boxes[ids[range.lowerBound]]
            for i in range {
                if i & 1023 == 0, cancelled() { throw WitnessError.cancelled }
                bounds.include(boxes[ids[i]])
            }
            if range.count <= 8 {
                nodes.append(Node(bounds: bounds, members: range, leftChild: -1, rightChild: -1))
                return nodes.count - 1
            }
            let extent = bounds.hi - bounds.lo
            let axis = extent.x >= extent.y && extent.x >= extent.z ? 0 : (extent.y >= extent.z ? 1 : 2)
            let split = midpoint(bounds, axis)
            var left = range.lowerBound, right = range.upperBound
            while left < right {
                if (left + range.upperBound - right) & 1023 == 0, cancelled() { throw WitnessError.cancelled }
                if midpoint(boxes[ids[left]], axis) < split {
                    left += 1
                } else {
                    right -= 1
                    ids.swapAt(left, right)
                }
            }
            let minimumSide = range.count / 8
            if left - range.lowerBound < minimumSide || range.upperBound - left < minimumSide {
                left = range.lowerBound + range.count / 2
            }
            let lower = try build(range.lowerBound..<left)
            let upper = try build(left..<range.upperBound)
            nodes.append(Node(bounds: bounds, members: range, leftChild: lower, rightChild: upper))
            return nodes.count - 1
        }
    }

    func visit(overlapping query: Box, cancelled: () -> Bool, _ body: (Int) throws -> Void) throws {
        guard !nodes.isEmpty else { return }
        var visited = 0
        try descend(nodes.count - 1)
        func descend(_ i: Int) throws {
            visited += 1
            if visited & 1023 == 0, cancelled() { throw WitnessError.cancelled }
            let node = nodes[i]
            guard node.bounds.overlaps(query) else { return }
            if node.leftChild < 0 {
                for j in node.members { try body(ids[j]) }
            } else {
                try descend(node.leftChild)
                try descend(node.rightChild)
            }
        }
    }
}

extension FineWallProof {
    /// A bounded search for an observed transverse crossing in the actual destination pose. A floating
    /// segment test only proposes a pair for the exact comparison. Missing a pair supplies no certificate.
    static func checkNewCrossing(faces: [IndexedFace], start: [SIMD3<Float>], end: [SIMD3<Float>],
                                 innerFaces: Range<Int>, attachmentFaces: Range<Int>,
                                 segmentCandidate: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) -> Bool,
                                 cancelled: () -> Bool) -> FineWallDecision {
        guard !faces.isEmpty, start.count == end.count else { return .unsupported }
        var changed = [Bool](repeating: false, count: end.count)
        for i in end.indices {
            if i.isMultiple(of: 1024), cancelled() { return .cancelled }
            let (a, b) = (start[i], end[i])
            guard a.x.isFinite, a.y.isFinite, a.z.isFinite, b.x.isFinite, b.y.isFinite, b.z.isFinite else {
                return .unsupported
            }
            changed[i] = a != b
        }
        var boxes: [Box] = []
        boxes.reserveCapacity(faces.count)
        var moving: [Int] = []
        var region: Box?
        for (i, face) in faces.enumerated() {
            if i.isMultiple(of: 1024), cancelled() { return .cancelled }
            let id = face.vertices
            let (a, b, c) = (Int(id.x), Int(id.y), Int(id.z))
            guard a < end.count, b < end.count, c < end.count else { return .unsupported }
            let (p, q, r) = (SIMD3<Double>(end[a]), SIMD3<Double>(end[b]), SIMD3<Double>(end[c]))
            let box = Box(lo: simd_min(p, simd_min(q, r)), hi: simd_max(p, simd_max(q, r)))
            boxes.append(box)
            if changed[a] || changed[b] || changed[c] {
                moving.append(i)
                if region == nil { region = box } else { region?.include(box) }
            }
        }
        guard let region else { return .unproven }
        do {
            func inspect(_ a: Int, in tree: FineWallBoxTree) throws {
                let first = faces[a].vertices
                func point(_ id: UInt32) -> SIMD3<Double> { SIMD3<Double>(end[Int(id)]) }
                let (p, q, r) = (point(first.x), point(first.y), point(first.z))
                try tree.visit(overlapping: boxes[a], cancelled: cancelled) { b in
                    guard a != b, boxes[a].overlaps(boxes[b]) else { return }
                    let second = faces[b].vertices
                    // Independent sheets come first. Indexed neighbours can still be handled by the continuous proof.
                    guard first.x != second.x, first.x != second.y, first.x != second.z,
                          first.y != second.x, first.y != second.y, first.y != second.z,
                          first.z != second.x, first.z != second.y, first.z != second.z else { return }
                    let (u, v, w) = (point(second.x), point(second.y), point(second.z))
                    guard segmentCandidate(p, q, u, v, w) || segmentCandidate(q, r, u, v, w) ||
                            segmentCandidate(r, p, u, v, w) || segmentCandidate(u, v, p, q, r) ||
                            segmentCandidate(v, w, p, q, r) || segmentCandidate(w, u, p, q, r),
                          FineWallExactGeometry.contact(faces[a], faces[b], at: end) == .crossing else { return }
                    let before = FineWallExactGeometry.contact(faces[a], faces[b], at: start)
                    if before == .separated || before == .touching { throw EndpointCrossing() }
                }
            }

            // The bead and joins constrain the nearby membrane. Check the small attachment region
            // before visiting the full mesh, where broad, largely coherent motion can dominate the work.
            let attachment = attachmentFaces.clamped(to: boxes.indices)
            if let first = attachment.first {
                var bounds = boxes[first]
                for i in attachment.dropFirst() { bounds.include(boxes[i]) }
                if region.overlaps(bounds) {
                    let local = try FineWallBoxTree(boxes, region: bounds, candidates: attachment, cancelled: cancelled)
                    for a in moving {
                        if a.isMultiple(of: 512), cancelled() { return .cancelled }
                        if boxes[a].overlaps(bounds) { try inspect(a, in: local) }
                    }
                }
            }

            // The inner wall also moves with the exterior normals. Give that wall priority at every
            // displacement magnitude, then continue with the other faces while there is time.
            let tree = try FineWallBoxTree(boxes, region: region, cancelled: cancelled)
            for inner in [true, false] {
                for a in moving.reversed() where innerFaces.contains(a) == inner {
                    if cancelled() { return .cancelled }
                    try inspect(a, in: tree)
                }
            }
            return .unproven
        } catch is EndpointCrossing {
            return .newCrossing
        } catch {
            return .cancelled
        }
    }

    private struct EndpointCrossing: Error {}
}
