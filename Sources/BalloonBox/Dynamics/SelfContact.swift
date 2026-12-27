import Foundation
import simd

/// Joint self- and inter-shell contact. Each mesh contributes actual membrane triangles
/// only. In particular the virtual disk used for gas volume is not a collision surface.
final class DynamicsSelfContact {
    fileprivate static func axis(_ a: DynamicsPoint, _ b: DynamicsPoint) -> DynamicsPoint? {
        let length = simd_distance(a,b)
        return length > 0 ? (b-a)/length : nil
    }

    /// A display support is valid only between disjoint physical midsurfaces.
    /// Re-evaluate from this snapshot so detached or sliding sheets retain no plane.
    /// The nonnegative half-space belongs to the first shell.
    static func supportPlane(_ a: DynamicsSnapshot.Shell, _ b: DynamicsSnapshot.Shell) -> SIMD4<Double>? {
        guard let n = axis(a.position,b.position) else { return nil }
        func extent(_ shell: DynamicsSnapshot.Shell, _ direction: DynamicsPoint) -> (Double,Double) {
            var mid = -Double.infinity, outer = -Double.infinity
            for i in shell.positions.indices {
                let t = simd_dot(shell.positions[i]-a.position,direction)
                mid = max(mid,t)
                outer = max(outer,t + 0.5 * shell.thickness[i])
            }
            return (mid,outer)
        }
        let (ma,ha) = extent(a,n), (mb,hb) = extent(b,-n)
        guard ma + mb <= 0, -(ha + hb) <= (ha - ma) + (hb - mb) else { return nil }
        let plane = min(-mb,max(ma,0.5 * (ha - hb)))
        return SIMD4(-n,simd_dot(n,a.position) + plane)
    }

    private var groups: [[ObjectIdentifier]: FoldGroup] = [:]
    private(set) var projected = 0
    private(set) var unresolved = 0
    private(set) var maxPenetration = 0.0

    typealias Reactions = [ObjectIdentifier: [Int: DynamicsPoint]]

    func project(shells: [DynamicsShell], final: Bool = false, freePose: [[DynamicsPoint]]? = nil,
                 reactions: Reactions? = nil, report: Bool = true) {
        projected = 0
        unresolved = 0
        maxPenetration = 0
        guard !shells.isEmpty else { return }
        let key = shells.map { ObjectIdentifier($0) }
        let group: FoldGroup
        if let existing = groups[key], existing.live {
            group = existing
        } else {
            // Cache geometry without retaining deleted shells or superseded islands.
            groups = groups.filter { $0.value.live && !key.contains(where: $0.key.contains) }
            group = FoldGroup(shells)
            groups[key] = group
        }
        group.solver.solve(shells, final: final, freePose: freePose, reactions: reactions, report: report)
        projected = group.solver.projected
        unresolved = group.solver.unresolved
        maxPenetration = group.solver.maxPenetration
    }
}

private typealias V = DynamicsPoint
private typealias T = DynamicsTriangle
private typealias I4 = SIMD4<Int32>
private typealias W = SIMD4<Double>

private struct FoldLayer {
    let range: Range<Int>
    let pivot: V
    let pressure: Double
}

private struct FoldSample {
    let index: Int
    let distance: Double
    let side: Double
    let span: Double
}

private struct FoldPair {
    var ids: I4
    var edges: Bool
    var adjacent: Bool
    // Store the three doubles separately to avoid SIMD3's extra padding.
    var epoch: UInt32 = 0
    var nx = 0.0, ny = 0.0, nz = 0.0
}

// A stationary envelope covers both samples with one sphere. For a long
// sweep the cached sphere instead follows the segment at constant speed.
// If each endpoint is inside its own sphere, convexity bounds every time.
private struct FoldTube {
    var start = V.zero, end = V.zero
    var margin = -1.0, radius = -1.0
}

// Keep the original spherical span for traversal decisions. Only subtrees
// containing moving envelopes need separate storage for this wider box.
private struct FoldWideBox {
    var low = V.zero, high = V.zero
}

// Post-order makes the right child implicit (parent - 1). Leaves encode
// their feature index as its complement in left. Keep feature triples out
// of the hot path, and pack six Double bounds into three 128-bit vectors.
private struct FoldNode {
    var lo = SIMD2<Double>.zero
    var hi = SIMD2<Double>.zero
    var z = SIMD2<Double>.zero  // lower bound, negated upper bound
    var span = 0.0
    let left: Int
    // The lowest common ancestor of this subtree's changed leaves, or -1.
    var dirtyRoot = -1
    var moving = false

    var box: FoldWideBox {
        FoldWideBox(low: V(lo.x,lo.y,z.x), high: V(hi.x,hi.y,-z.y))
    }

    @inline(__always)
    func overlaps(_ b: FoldNode) -> Bool {
        let xy = simd_max(lo-b.hi,b.lo-hi)
        let gap = z + SIMD2(b.z.y,b.z.x)
        return simd_reduce_max(simd_max(xy,gap)) <= 0
    }
}

private final class FoldOwner {
    weak var shell: DynamicsShell?
    init(_ shell: DynamicsShell) { self.shell = shell }
}

private final class FoldGroup {
    private let owners: [FoldOwner]
    var live: Bool { owners.allSatisfy { $0.shell != nil } }
    var solver: FoldSolver

    init(_ shells: [DynamicsShell]) {
        owners = shells.map(FoldOwner.init)
        solver = FoldSolver(shells)
    }
}

// Synchronous concurrentPerform assigns each buffer to a single writer.
// The solver takes back the arrays only after all writers have joined.
private final class FoldOutput: @unchecked Sendable {
    var pairs: [FoldPair] = []
}

// Borrow the group's working storage once per solve, including recursive
// traversal and sequential contact projections.
private struct FoldSolver {
    var projected = 0
    var unresolved = 0
    var maxPenetration = 0.0
    private var nodes: [FoldNode] = []
    private var leaves: [T] = []
    private var vertices = 0, faces = 0, edges = 0
    private var pairs: [FoldPair] = []
    // One worker for point-face, up to three for the edge tree. Keep a
    // processor free for the editor and avoid splitting very small trees.
    private let outputs: [FoldOutput]
    private let concurrentSearches: Int
    private var layers: [FoldLayer] = []
    private var attempted: Set<SIMD2<Int>> = []
    private var center: [V]
    private var radius: [Double]
    private var travel: [Double]
    private var tubes: [FoldTube]
    private var wide: [FoldWideBox] = []
    private var dirty: [Bool]
    private var neighbor: [Int]
    private var adjacency: [[Int32]]
    private var localDiameter: [Double]
    private var old: [V] = []
    private var epoch: UInt32 = 0

    private var crossedPlane = false
    private var x: [V] = []
    private var h: [Double] = []
    private var supports: [V] = []
    private var supported = [Int]()
    private var inv: [Double] = []
    private var bias: [V] = []

    // Every projection within a substep starts at the same previous pose.
    // Check the actual input, including after a skipped iteration or reload.
    // Only the starting axis depends exclusively on this pose. Endpoints,
    // layers and thickness are read afresh on every visit.
    private mutating func setStart(_ points: [V]) {
        if old.count == points.count && !points.isEmpty {
            let same = old.withUnsafeBytes { previous in
                points.withUnsafeBytes { next in
                    previous.baseAddress == next.baseAddress ||
                        memcmp(previous.baseAddress!, next.baseAddress!, previous.count) == 0
                }
            }
            if same { return }
        }
        old = points
        epoch &+= 1
        if epoch == 0 {
            for i in pairs.indices { pairs[i].epoch = 0 }
            epoch = 1
        }
    }

    init(_ shells: [DynamicsShell]) {
        center = shells.flatMap { $0.previous }
        radius = Array(repeating: -1, count: center.count)
        travel = radius
        tubes = Array(repeating: FoldTube(), count: center.count)
        dirty = Array(repeating: true, count: center.count)
        neighbor = Array(center.indices)
        adjacency = Array(repeating: [], count: center.count)
        localDiameter = Array(repeating: Double.infinity, count: center.count)
        var points: [T] = [], surfaces: [T] = [], segments: [T] = []
        var emitted = Set<SIMD2<Int32>>()
        var base: Int32 = 0
        for shell in shells {
            for t in shell.triangles {
                let f = t &+ T(repeating: base)
                surfaces.append(f)
                for j in 0..<3 {
                    let i = f[j], k = f[(j+1)%3]
                    let key = SIMD2(min(i,k), max(i,k))
                    if emitted.insert(key).inserted {
                        segments.append(T(i,k,k))
                        adjacency[Int(i)].append(k)
                        adjacency[Int(k)].append(i)
                        // For a pair joined by an edge, thickening beyond the
                        // material sample spacing would push one layer apart.
                        // Retain a finite local clearance against triangle folds.
                        let spacing = simd_distance(shell.rest[Int(i-base)],shell.rest[Int(k-base)])
                        let diameter = spacing * 0.25
                        localDiameter[Int(i)] = min(localDiameter[Int(i)],diameter)
                        localDiameter[Int(k)] = min(localDiameter[Int(k)],diameter)
                    }
                    let a = Int(i), b = Int(k), c = neighbor[a]
                    if a == c || simd_distance_squared(center[a],center[b]) < simd_distance_squared(center[a],center[c]) {
                        neighbor[a] = b
                    }
                }
            }
            base += Int32(shell.positions.count)
        }
        for i in center.indices where neighbor[i] != i { points.append(T(repeating: Int32(i))) }
        let count = points.count + surfaces.count + segments.count
        leaves.reserveCapacity(count)
        nodes.reserveCapacity(2 * count)
        let available = ProcessInfo.processInfo.activeProcessorCount - 1
        let workers = min(4, available, segments.count / 512)
        concurrentSearches = min(workers, available - 1)
        outputs = (0..<max(1,workers)).map { _ in FoldOutput() }
        vertices = build(&points, points.indices)
        faces = build(&surfaces, surfaces.indices)
        edges = build(&segments, segments.indices)
        wide = Array(repeating: FoldWideBox(), count: nodes.count)
    }

    // Post-order layout allows one bottom-up refit. The three trees share the same
    // storage. Points and edges repeat their last vertex to make bounds uniform.
    private mutating func build(_ features: inout [T], _ range: Range<Int>) -> Int {
        guard range.count > 1 else {
            nodes.append(FoldNode(left: ~leaves.count))
            leaves.append(features[range.lowerBound])
            return nodes.count - 1
        }
        let y = center
        func centroid(_ f: T) -> V { y[Int(f.x)] + y[Int(f.y)] + y[Int(f.z)] }
        var low = centroid(features[range.lowerBound]), high = low
        for i in range {
            let p = centroid(features[i])
            low = simd_min(low,p)
            high = simd_max(high,p)
        }
        let span = high-low
        let axis = span.x > span.y ? (span.x > span.z ? 0 : 2) : (span.y > span.z ? 1 : 2)
        features[range].sort { centroid($0)[axis] < centroid($1)[axis] }
        let mid = range.lowerBound + range.count / 2
        let l = build(&features, range.lowerBound..<mid)
        _ = build(&features, mid..<range.upperBound)
        nodes.append(FoldNode(left: l))
        return nodes.count - 1
    }

    // A change invalidates all pairs involving that vertex, preserving
    // the relative order of every surviving projection.
    private mutating func discardChanged(_ flags: [Bool]) {
        pairs.removeAll { pair in
            let q = pair.ids
            return flags[Int(q.x)] || flags[Int(q.y)] || flags[Int(q.z)] || flags[Int(q.w)]
        }
    }

    /// Return the first pair not yet processed. New candidate generation
    /// reads only the frozen envelopes, never the projected positions.
    private mutating func refresh(measure: Bool, protect: Bool, separationOnly: Bool, process: Bool = true) -> Int {
        var changed = false
        for i in x.indices {
            let tube = tubes[i]
            let reach = min(tube.margin, tube.radius - h[i] * 0.5)
            let moved = max(simd_distance_squared(tube.end,x[i]), simd_distance_squared(tube.start,old[i]))
            let span2 = simd_distance_squared(x[i],x[neighbor[i]])
            let sweep2 = simd_distance_squared(old[i],x[i])
            dirty[i] = reach < 0 || moved > reach * reach || travel[i]*travel[i] > span2 + sweep2
            if dirty[i] {
                changed = true
                center[i] = (old[i]+x[i])*0.5
                let margin = sqrt(span2) * 0.16
                let half = 0.5 * sqrt(sweep2)
                travel[i] = half + margin
                radius[i] = travel[i] + 0.5 * h[i]
                if half > margin {
                    tubes[i] = FoldTube(start: old[i], end: x[i], margin: margin, radius: margin + 0.5 * h[i])
                } else {
                    tubes[i] = FoldTube(start: center[i], end: center[i], margin: travel[i], radius: radius[i])
                }
            }
        }
        guard changed else { return 0 }
        let flags = dirty
        for j in nodes.indices {
            let n = nodes[j]
            if n.left < 0 {
                let f = leaves[~n.left]
                let a = Int(f.x), b = Int(f.y), c = Int(f.z)
                let update = flags[a] || flags[b] || flags[c]
                nodes[j].dirtyRoot = update ? j : -1
                if update {
                    var low = simd_min(center[a]-radius[a], simd_min(center[b]-radius[b], center[c]-radius[c]))
                    var high = simd_max(center[a]+radius[a], simd_max(center[b]+radius[b], center[c]+radius[c]))
                    let moving = tubes[a].margin < travel[a] || tubes[b].margin < travel[b] || tubes[c].margin < travel[c]
                    nodes[j].moving = moving
                    if moving {
                        wide[j] = FoldWideBox(low: low, high: high)
                        let u = tubes[a], v = tubes[b], w = tubes[c]
                        low = simd_min(simd_min(u.start,u.end)-u.radius,
                                       simd_min(simd_min(v.start,v.end)-v.radius,simd_min(w.start,w.end)-w.radius))
                        high = simd_max(simd_max(u.start,u.end)+u.radius,
                                        simd_max(simd_max(v.start,v.end)+v.radius,simd_max(w.start,w.end)+w.radius))
                    }
                    nodes[j].lo = SIMD2(low.x,low.y)
                    nodes[j].hi = SIMD2(high.x,high.y)
                    nodes[j].z = SIMD2(low.z,-high.z)
                }
            } else {
                let l = nodes[n.left], r = nodes[j-1]
                if l.dirtyRoot < 0 && r.dirtyRoot < 0 {
                    nodes[j].dirtyRoot = -1
                    continue
                }
                nodes[j].dirtyRoot = l.dirtyRoot < 0 ? r.dirtyRoot : (r.dirtyRoot < 0 ? l.dirtyRoot : j)
                let lo = simd_min(l.lo,r.lo), hi = simd_max(l.hi,r.hi), z = simd_min(l.z,r.z)
                nodes[j].lo = lo
                nodes[j].hi = hi
                nodes[j].z = z
                nodes[j].moving = l.moving || r.moving
                if l.moving || r.moving {
                    let a = l.moving ? wide[n.left] : l.box
                    let b = r.moving ? wide[j-1] : r.box
                    let box = FoldWideBox(low: simd_min(a.low,b.low), high: simd_max(a.high,b.high))
                    wide[j] = box
                    nodes[j].span = simd_reduce_add(box.high-box.low)
                } else {
                    nodes[j].span = simd_reduce_add(V(hi.x-lo.x,hi.y-lo.y,-z.y-z.x))
                }
            }
        }
        let tree = FoldTraversal(nodes: nodes, leaves: leaves, center: center, radius: radius,
                                 travel: travel, tubes: tubes, adjacency: adjacency, localDiameter: localDiameter)
        let batches = outputs
        let pointRoot = vertices, faceRoot = faces, edgeRoot = edges
        let workers = concurrentSearches
        if workers >= 2 && pairs.count >= 8192 {
            // Only the retained prefix touches live solver state. Generate
            // fresh candidates from the pre-projection tree in parallel,
            // then process them in the original depth-first order.
            tree.search(vertices: pointRoot, faces: faceRoot, edges: edgeRoot,
                        batches: batches, workers: workers) {
                discardChanged(flags)
                guard process else { return }
                for i in pairs.indices {
                    resolve(i, measure: measure, protect: protect, separationOnly: separationOnly)
                }
            }
            let first = pairs.count
            for i in 0..<workers { pairs.append(contentsOf: batches[i].pairs) }
            return first
        }

        discardChanged(flags)
        guard batches.count > 1 else {
            tree.visit(vertices, faces, false, &pairs)
            tree.visitEdges(edges, &pairs)
            return 0
        }
        swap(&batches[0].pairs, &pairs)
        DispatchQueue.concurrentPerform(iterations: batches.count) { task in
            if task != 0 { batches[task].pairs.removeAll(keepingCapacity: true) }
            tree.visitRange(task, batches.count, pointRoot, faceRoot, edgeRoot, &batches[task].pairs)
        }
        swap(&batches[0].pairs, &pairs)
        for batch in batches.dropFirst() { pairs.append(contentsOf: batch.pairs) }
        return 0
    }

    mutating func solve(_ shells: [DynamicsShell], final: Bool, freePose: [[V]]?,
                        reactions: DynamicsSelfContact.Reactions?, report: Bool) {
        let separationOnly = freePose != nil
        crossedPlane = false
        projected = 0
        unresolved = 0
        maxPenetration = 0
        func mobility(_ shell: DynamicsShell) -> [Double] {
            // The coupled correction is only meaningful under a real
            // supporting reaction. The geometric closure uses dry masses.
            if !final, shell.occupiedVolume > 0, !shell.supportMobility.isEmpty,
               let patch = reactions?[ObjectIdentifier(shell)], !patch.isEmpty {
                return shell.supportMobility
            }
            return shell.inverseMass
        }
        if shells.count == 1 {
            let s = shells[0]
            x = s.positions
            setStart(s.previous)
            h = s.thickness
            inv = mobility(s)
            bias = s.bias
        } else {
            layers.removeAll(keepingCapacity: true)
            var base = 0
            for shell in shells {
                let end = base + shell.positions.count
                layers.append(FoldLayer(range: base..<end, pivot: shell.position, pressure: shell.pressure))
                base = end
            }
            x = shells.flatMap { $0.positions }
            setStart(shells.flatMap { $0.previous })
            h = shells.flatMap { $0.thickness }
            inv = shells.flatMap(mobility)
            bias = shells.flatMap { $0.bias }
        }
        // The last material iteration and the closing sweeps share a rigid
        // pose. Replace its normals at the next external projection.
        if !final {
            for i in supported { supports[i] = .zero }
            supported.removeAll(keepingCapacity: true)
            if let reactions, !reactions.isEmpty {
                if supports.isEmpty { supports = Array(repeating: .zero, count: x.count) }
                var first = 0
                for shell in shells {
                    if let patch = reactions[ObjectIdentifier(shell)] {
                        for (i,normal) in patch where simd_length_squared(normal) > 0 {
                            supports[first+i] = simd_normalize(normal)
                            supported.append(first+i)
                        }
                    }
                    first += shell.positions.count
                }
            }
        }
        if let freePose {
            // The rigid sweep just pushed these nodes out of a solid.
            // Let the opposing fold respond before moving them back into it.
            var first = 0
            for (k, points) in freePose.enumerated() {
                for j in points.indices where points[j] != x[first+j] {
                    inv[first+j] = 0
                }
                first += shells[k].positions.count
            }
        }
        defer {
            if projected > 0 {
                var start = 0
                for s in shells {
                    let end = start + s.positions.count
                    s.positions = shells.count == 1 ? x : Array(x[start..<end])
                    s.bias = shells.count == 1 ? bias : Array(bias[start..<end])
                    start = end
                }
            }
            // Only the immutable start pose is retained across sweeps.
            x = []; h = []; inv = []; bias = []
        }
        // During the final coupled contact iterations clear actual
        // side changes only. Sliding near a fold should not continually
        // pump a thickness offset back into a supporting rigid object.
        let limit = final && !separationOnly ? 3 : 1
        for sweep in 0..<limit {
            if !attempted.isEmpty { attempted.removeAll(keepingCapacity: true) }
            let before = projected
            let first = refresh(measure: false, protect: separationOnly || sweep > 0, separationOnly: separationOnly)
            for index in first..<pairs.count {
                resolve(index, measure: false, protect: separationOnly || sweep > 0, separationOnly: separationOnly)
            }
            // Repair a persistent crossing before the next rigid projection.
            // A fold away from the tool can be under pressure too.
            if final && sweep + 1 == limit && (separationOnly || crossedPlane) { closeFolds() }
            if projected == before { return }
        }
        guard final else { return }
        unresolved = 0
        maxPenetration = 0
        // Every pass above made a correction, so projected already carries
        // activity into the coupled solve. Preserve candidate lifetimes and
        // ordering even on substeps whose residuals will be overwritten.
        let first = refresh(measure: true, protect: false, separationOnly: false, process: report)
        guard report else { return }
        for index in first..<pairs.count { resolve(index, measure: true) }
    }

    // A rigid projection can drive a whole edge through a neighbouring
    // triangle even when the closest endpoint samples have switched sides.
    // Refit only the face tree at the coupled pose, excluding adjacent faces.
    private struct FaceNode {
        let left: Int
        var span = 0.0
        var low = SIMD2<Double>.zero
        var high = SIMD2<Double>.zero
        var z = SIMD2<Double>.zero

        @inline(__always)
        func touches(_ other: Self) -> Bool {
            let xy = simd_max(low-other.high,other.low-high)
            let depth = z + SIMD2(other.z.y,other.z.x)
            return simd_reduce_max(simd_max(xy,depth)) <= 0
        }
    }

    // Reuse a tightly packed view of the material triangles, with the
    // traversal metadata next to the coordinates used in every query.
    private var endpoints: [FaceNode] = []

    private mutating func closeFolds() {
        if endpoints.isEmpty {
            let base = vertices+1
            endpoints = nodes[base...faces].map {
                FaceNode(left: $0.left < 0 ? $0.left : $0.left-base)
            }
        }
        for k in endpoints.indices {
            let left = endpoints[k].left
            if left < 0 {
                let t = leaves[~left]
                let b = ContactBounds(x[Int(t.x)],x[Int(t.y)],x[Int(t.z)])
                endpoints[k].low = SIMD2(b.low.x,b.low.y)
                endpoints[k].high = SIMD2(b.high.x,b.high.y)
                endpoints[k].z = SIMD2(b.low.z,-b.high.z)
            } else {
                let a = endpoints[left], b = endpoints[k-1]
                let low = simd_min(a.low,b.low), high = simd_max(a.high,b.high)
                let z = simd_min(a.z,b.z)
                endpoints[k].low = low
                endpoints[k].high = high
                endpoints[k].z = z
                endpoints[k].span = simd_reduce_add(V(high.x-low.x,high.y-low.y,-z.y-z.x))
            }
        }
        let tree = FaceTree(nodes: endpoints, triangles: leaves)
        let root = endpoints.count - 1
        guard outputs.count > 1, root > 4096, leaves.count <= Int32.max else {
            tree.scan(root,root) { i,j in separateFaces(leaves[i],leaves[j]) }
            return
        }
        let workers = outputs.count
        if faceBatches.isEmpty {
            faceBatches = (0..<27).map { _ in FaceBatch() }
            touched = Array(repeating: false,count: x.count)
        }
        // Each node pair expands into at most three jobs. The original
        // depth-first order survives because only the tests are parallel.
        var parts = [SIMD2<Int>]()
        tree.scan(root,root,levels:3) { parts.append(SIMD2($0,$1)) }
        let jobs = parts, batches = faceBatches
        do {
            let points = x
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                for k in Swift.stride(from: worker,to: jobs.count,by: workers) {
                    let batch = batches[k]
                    batch.check(jobs[k],tree,points)
                }
            }
        }
        touched.withUnsafeMutableBufferPointer { $0.update(repeating:false) }
        for k in jobs.indices {
            if batches[k].full {
                tree.scan(jobs[k].x,jobs[k].y) { i,j in
                    applyPair(leaves[i],leaves[j])
                }
                continue
            }
            for pair in batches[k].pairs {
                let a = leaves[Int(pair.x < 0 ? ~pair.x : pair.x)], b = leaves[Int(pair.y)]
                // A positive test is always retried. Recheck a separating
                // plane if either triangle moved since the read-only pass.
                if pair.x < 0 || changed(a) || changed(b) { applyPair(a,b) }
            }
        }
    }

    private var faceBatches: [FaceBatch] = []
    private var touched: [Bool] = []

    @inline(__always)
    private func changed(_ t: T) -> Bool {
        touched[Int(t.x)] || touched[Int(t.y)] || touched[Int(t.z)]
    }

    private mutating func applyPair(_ a: T, _ b: T) {
        let count = projected
        separateFaces(a,b)
        guard projected != count else { return }
        for k in 0..<3 {
            touched[Int(a[k])] = true
            touched[Int(b[k])] = true
        }
    }

    // The immutable tree is shared. Each batch has one exclusive writer
    // until concurrentPerform returns. Never store a quadratic list.
    private final class FaceBatch: @unchecked Sendable {
        var pairs: [SIMD2<Int32>] = []
        var full = false

        func check(_ job: SIMD2<Int>, _ tree: FaceTree, _ x: [V]) {
            pairs.removeAll(keepingCapacity:true)
            full = false
            tree.scan(job.x,job.y) { i,j in
                guard pairs.count < tree.nodes.count else { full = true; return }
                let u = tree.triangles[i], v = tree.triangles[j]
                let a = ContactPrimitive(x[Int(u.x)],x[Int(u.y)],x[Int(u.z)])
                let b = ContactPrimitive(x[Int(v.x)],x[Int(v.y)],x[Int(v.z)])
                let cut = a.separation(from:b,margin:0).gap < -1e-10
                pairs.append(SIMD2(Int32(cut ? ~i : i),Int32(j)))
            }
        }
    }

    private struct FaceTree {
        let nodes: [FaceNode]
        let triangles: [T]

        // Positive levels produce subtree IDs. The default reports face IDs.
        func scan(_ i: Int, _ j: Int, levels: Int = -1, _ emit: (Int,Int) -> Void) {
            if levels == 0 { emit(i,j); return }
            let a = nodes[i], b = nodes[j], l = a.left, r = b.left
            if i == j {
                guard l >= 0 else { return }
                scan(l,l,levels:levels-1,emit)
                scan(l,i-1,levels:levels-1,emit)
                scan(i-1,i-1,levels:levels-1,emit)
                return
            }
            guard a.touches(b) else { return }
            if l >= 0 && (r < 0 || a.span > b.span) {
                scan(l,j,levels:levels-1,emit)
                scan(i-1,j,levels:levels-1,emit)
            } else if r >= 0 {
                scan(i,r,levels:levels-1,emit)
                scan(i,j-1,levels:levels-1,emit)
            } else if levels > 0 {
                emit(i,j)
            } else {
                let u = triangles[~l], v = triangles[~r]
                for k in 0..<3 where u[k] == v.x || u[k] == v.y || u[k] == v.z { return }
                emit(~l,~r)
            }
        }
    }

    @inline(never)
    private mutating func separateFaces(_ u:T,_ v:T) {
        let a = ContactPrimitive(x[Int(u.x)],x[Int(u.y)],x[Int(u.z)])
        let b = ContactPrimitive(x[Int(v.x)],x[Int(v.y)],x[Int(v.z)])
        let hit = a.separation(from:b, margin:0)
        guard hit.gap < -1e-10 else { return }
        let n = hit.n
        var lo = a.range(n).x, hi = b.range(n).y
        var upper = Double.infinity, lower = -Double.infinity
        let ids = SIMD8<Int32>(u.x,u.y,u.z,v.x,v.y,v.z,0,0)
        var offset = SIMD8<Double>.zero
        for k in 0..<6 {
            let i = Int(ids[k])
            let radius = min(h[i],-hit.gap) * 0.5
            let value = simd_dot(x[i],n) + (k<3 ? -radius : radius)
            offset[k] = value
            if k<3 { lo = min(lo,value) } else { hi = max(hi,value) }
            if inv[i] > 0 { continue }
            if k<3 { upper = min(upper,value) } else { lower = max(lower,value) }
        }
        guard upper >= lower else { return }
        for _ in 0..<12 {
            let mid = 0.5*(lo+hi)
            var sum = 0.0
            for k in 0..<6 {
                let i = Int(ids[k]), delta = mid-offset[k]
                if inv[i] > 0 { sum += (k<3 ? max(0,delta):min(0,delta)) / inv[i] }
            }
            if sum>0 { hi=mid } else { lo=mid }
        }
        let plane = max(lower,min(upper,(lo+hi)*0.5))
        let prior = ContactPrimitive(old[Int(u.x)],old[Int(u.y)],old[Int(u.z)])
        let priorB = ContactPrimitive(old[Int(v.x)],old[Int(v.y)],old[Int(v.z)])
        let biasFraction = min(1,max(0,priorB.range(n).y-prior.range(n).x)/(-hit.gap))
        for k in 0..<6 {
            let i = Int(ids[k])
            guard inv[i]>0 else { continue }
            let dx = plane-offset[k]
            let move = (k<3 ? max(0,dx):min(0,dx))*n
            x[i] += move
            bias[i] += biasFraction*move
        }
        projected += 1
    }

    /// Only a real swept contact can start a patch. Near equal pressure,
    /// two opposing caps can share a moving tangent plane. A missed match,
    /// an anchored cap or an already curved interface stays with feature CCD.
    private mutating func projectPatch(_ i: Int, _ j: Int) -> Bool {
        guard let first = layers.firstIndex(where: { $0.range.contains(i) }),
              !layers[first].range.contains(j),
              let second = layers.firstIndex(where: { $0.range.contains(j) }) else { return false }
        let key = SIMD2(min(first,second),max(first,second))
        guard attempted.insert(key).inserted else { return false }
        let a = layers[key.x], b = layers[key.y]
        let pressure = min(a.pressure,b.pressure)
        guard pressure > 0, abs(a.pressure-b.pressure) <= 0.01 * pressure,
              let n = DynamicsSelfContact.axis(a.pivot,b.pivot) else { return false }
        func extent(_ layer: FoldLayer, _ axis: V) -> (Double,Double) {
            var initial = -Double.infinity, current = -Double.infinity
            for k in layer.range {
                initial = max(initial,simd_dot(old[k]-a.pivot,axis))
                current = max(current,simd_dot(x[k]-a.pivot,axis) + 0.5 * h[k])
            }
            return (initial,current)
        }
        let (ma,ha) = extent(a,n), (mb,hb) = extent(b,-n)
        guard ma + mb <= 0, ha + hb > 1e-10 else { return false }

        // Include a half-edge fringe for matching the edge of the active set.
        // Test both directions to avoid supporting empty space across an opening.
        let origin = 0.5 * (ha - hb)
        let radius = 0.5 * (ha + hb)
        func cap(_ layer: FoldLayer, _ side: Double) -> [FoldSample] {
            var samples = [FoldSample]()
            for k in layer.range {
                let t = simd_dot(x[k]-a.pivot,n) - origin + side * (0.5 * h[k])
                let span = 0.5 * simd_distance(x[k],x[neighbor[k]])
                if side * t >= -radius - span {
                    samples.append(FoldSample(index: k, distance: t, side: side, span: span))
                }
            }
            return samples
        }
        let left = cap(a,1), right = cap(b,-1)
        let patch = (left + right).filter { $0.side * $0.distance > -radius }
        guard !patch.isEmpty, patch.allSatisfy({ inv[$0.index] > 0 }) else { return false }

        // Minimize sum(m_i * correction_i^2) over the common plane offset.
        // For a fixed active set this is its mass-weighted mean. Bisect the
        // monotone derivative across changes in the active set.
        var lo = -radius, hi = radius
        for _ in 0..<48 {
            if hi - lo <= 1e-12 { break }
            let mid = (lo + hi) * 0.5
            var total = 0.0
            for p in patch where p.side * (p.distance - mid) > 0 {
                total += (p.distance - mid) / inv[p.index]
            }
            if total > 0 { lo = mid } else { hi = mid }
        }
        let offset = (lo + hi) * 0.5
        let active = patch.filter { $0.side * ($0.distance - offset) > 0 }
        for p in active {
            let opposite = p.side > 0 ? right : left
            guard opposite.contains(where: { other in
                let span = min(p.span,other.span)
                let delta = x[p.index] - x[other.index]
                let tangent = delta - n * simd_dot(n,delta)
                return simd_length_squared(tangent) <= span * span &&
                    abs(p.distance + other.distance - 2 * offset) <= span
            }) else { return false }
        }
        for p in active {
            let delta = offset - p.distance
            x[p.index] += delta * n
            projected += 1
        }
        return !active.isEmpty
    }

    /// For a residual crossing keep the features on opposite sides of a
    /// common plane. Move only the points that violate the plane, preserving
    /// tangential slip and the normal momentum of all mobile samples.
    private mutating func protectSide(_ q: I4, _ ee: Bool, _ start: FoldGeometry, _ incoming: V, _ thickness: W) -> Bool {
        var n = incoming
        var initial = start.separation(n,ee)
        if initial < 1e-14 {
            let v = start.vector(start.closest(ee))
            let r = simd_length(v)
            guard r > 1e-14 else { return false }
            n = v / r
            initial = start.separation(n,ee)
        }
        guard initial > 0 else { return false }
        let split = ee ? 2 : 1
        var u = W.zero, mass = W.zero
        var lower = -Double.infinity, upper = Double.infinity
        var lo = Double.infinity, hi = -Double.infinity
        let origin = x[Int(q.w)]
        for k in 0..<4 {
            let i = Int(q[k])
            let radius = min(0.25 * initial,thickness[k])
            u[k] = simd_dot(x[i]-origin,n) + (k < split ? -radius : radius)
            if inv[i] > 0 { mass[k] = 1 / inv[i] }
            else if k < split { upper = min(upper,u[k]) }
            else { lower = max(lower,u[k]) }
            if k < split { lo = min(lo,u[k]) }
            else { hi = max(hi,u[k]) }
        }
        guard lo < hi, lower <= upper else { return false }
        // The derivative of the weighted translation energy is monotone
        // and piecewise linear with at most four break points.
        func slope(_ plane: Double) -> Double {
            var sum = 0.0
            for j in 0..<4 {
                let d = plane-u[j]
                sum += mass[j] * (j < split ? max(0,d) : min(0,d))
            }
            return sum
        }
        for k in 0..<4 where u[k] > lo && u[k] < hi {
            if slope(u[k]) < 0 { lo = u[k] } else { hi = u[k] }
        }
        let left = slope(lo), right = slope(hi)
        let zero = left < right ? lo - (hi-lo) * left / (right-left) : (lo+hi)*0.5
        let plane = max(lower,min(upper,zero))
        for k in 0..<4 where mass[k] > 0 {
            let delta = plane-u[k]
            x[Int(q[k])] += (k < split ? max(0,delta) : min(0,delta)) * n
        }
        return true
    }

    // Project each contact gradient onto the directions allowed by its
    // support. Compute the effective inverse mass in those same directions.
    private mutating func slide(_ q: I4, _ hit: FoldHit, _ start: FoldGeometry, _ depth: Double) -> Bool {
        let a = Int(q.x), b = Int(q.y), c = Int(q.z), d = Int(q.w)
        let n = hit.normal, w = hit.weights
        let blocked = simd_min(W(simd_dot(n,supports[a]),simd_dot(n,supports[b]),
                                 simd_dot(n,supports[c]),simd_dot(n,supports[d])) * w, W.zero)
        guard blocked != .zero else { return false }
        let u = w.x*n - blocked.x*supports[a]
        let v = w.y*n - blocked.y*supports[b]
        let r = w.z*n - blocked.z*supports[c]
        let s = w.w*n - blocked.w*supports[d]
        let mass = inv[a]*simd_length_squared(u) + inv[b]*simd_length_squared(v)
                 + inv[c]*simd_length_squared(r) + inv[d]*simd_length_squared(s)
        guard mass > 0 else { return false }
        let peak = max(inv[a]*simd_length(u),inv[b]*simd_length(v),inv[c]*simd_length(r),inv[d]*simd_length(s))
        let dx = depth / max(mass,peak)
        let prior = min(depth, max(0,hit.gap - simd_dot(n,start.vector(w)))) / max(mass,peak)
        x[a] += inv[a]*dx*u
        x[b] += inv[b]*dx*v
        x[c] += inv[c]*dx*r
        x[d] += inv[d]*dx*s
        bias[a] += inv[a]*prior*u
        bias[b] += inv[b]*prior*v
        bias[c] += inv[c]*prior*r
        bias[d] += inv[d]*prior*s
        return true
    }

    @inline(__always)
    private mutating func resolve(_ index: Int, measure: Bool, protect: Bool = false, separationOnly: Bool = false) {
        let pair = pairs[index]
        let q = pair.ids
        let a = Int(q.x), b = Int(q.y), c = Int(q.z), d = Int(q.w)
        let ee = pair.edges
        var thickness = W(h[a],h[b],h[c],h[d]) * 0.5
        if pair.adjacent {
            let local = W(localDiameter[a],localDiameter[b],localDiameter[c],localDiameter[d])
            thickness = simd_min(thickness,local * 0.5)
        }
        let end = FoldGeometry(x[a],x[b],x[c],x[d])
        let reach = 2 * simd_reduce_max(thickness)
        // Reuse precisely the plane that iteration zero of contact() would
        // construct. Its current tail decides whether full CCD is still needed.
        let cached = pair.epoch == epoch
        let tail = cached ? end.separation(V(pair.nx,pair.ny,pair.nz),ee) : 0
        if tail > reach && end.clears(tail,reach) { return }
        let start = FoldGeometry(old[a],old[b],old[c],old[d])
        guard start.overlaps(end, ee, reach) else { return }
        resolveOverlap(index, start, end, thickness, reach, tail, cached, measure, protect, separationOnly)
    }

    // Keep the common separating tests in the pair loop. Only overlapping
    // features need to materialize both geometries for the contact solver.
    @inline(never)
    private mutating func resolveOverlap(_ index: Int, _ start: FoldGeometry, _ end: FoldGeometry,
                                         _ thickness: W, _ reach: Double, _ tail: Double, _ cached: Bool,
                                         _ measure: Bool, _ protect: Bool, _ separationOnly: Bool) {
        let pair = pairs[index], q = pair.ids, ee = pair.edges
        let a = Int(q.x), b = Int(q.y), c = Int(q.z), d = Int(q.w)
        let hit: FoldHit
        if tail > 0 {
            guard let contact = end.endpointContact(ee,thickness) else { return }
            hit = contact
        } else {
            var axis = V.zero
            let contact = start.contact(end,ee,thickness,reach,&axis)
            if !cached && axis != .zero {
                pairs[index].epoch = epoch
                pairs[index].nx = axis.x
                pairs[index].ny = axis.y
                pairs[index].nz = axis.z
            }
            guard let contact else { return }
            hit = contact
        }
        let w = hit.weights, n = hit.normal
        let penetration = hit.gap - simd_dot(n,end.vector(w))
        guard penetration > 1e-10 else { return }
        if separationOnly && penetration < hit.gap { return }
        if measure {
            unresolved += 1
            maxPenetration = max(maxPenetration,penetration)
            return
        }
        if !layers.isEmpty && projectPatch(a,d) { return }
        if penetration >= hit.gap { crossedPlane = true }
        if protect && penetration >= hit.gap && protectSide(q,ee,start,n,thickness) {
            projected += 1
            return
        }
        let scale = W(inv[a],inv[b],inv[c],inv[d]) * w
        if !supported.isEmpty && !separationOnly && slide(q,hit,start,penetration) {
            projected += 1
            return
        }
        let denom = simd_dot(w,scale)
        guard denom > 0 else {
            unresolved += 1
            maxPenetration = max(maxPenetration,penetration)
            return
        }
        // Near an anchored endpoint the only free vertex may carry a vanishing
        // interpolation weight. Under-relax that singular solve instead of sending
        // the free end a distance proportional to the reciprocal weight.
        let dx = n * (penetration / max(denom, simd_reduce_max(simd_abs(scale))))
        x[a] += scale.x * dx
        x[b] += scale.y * dx
        x[c] += scale.z * dx
        x[d] += scale.w * dx
        // The correction of a pre-existing overlap should not launch the sheet.
        let prior = hit.gap - simd_dot(n,start.vector(w))
        if prior > 0 {
            let offset = dx * min(1,prior / penetration)
            bias[a] += scale.x * offset
            bias[b] += scale.y * offset
            bias[c] += scale.z * offset
            bias[d] += scale.w * offset
        }
        projected += 1
    }
}

// Immutable during traversal. The output order is the original depth-first
// order, including span ties, since the following solver projects in place.
private struct FoldTraversal {
    let nodes: [FoldNode]
    let leaves: [T]
    let center: [V]
    let radius: [Double]
    let travel: [Double]
    let tubes: [FoldTube]
    let adjacency: [[Int32]]
    let localDiameter: [Double]

    // concurrentPerform joins before this exclusive borrow of the solver
    // ends. Only task zero invokes the borrow, exactly once. All other
    // tasks read this immutable tree and write separate output buffers.
    private struct Retained: @unchecked Sendable {
        let process: () -> Void
    }

    func search(vertices: Int, faces: Int, edges: Int, batches: [FoldOutput],
                workers: Int, retained: () -> Void) {
        withoutActuallyEscaping(retained) { body in
            let prefix = Retained(process: body)
            DispatchQueue.concurrentPerform(iterations: workers + 1) { job in
                if job == 0 { prefix.process(); return }
                let task = job - 1
                let out = batches[task]
                out.pairs.removeAll(keepingCapacity: true)
                visitRange(task, workers, vertices, faces, edges, &out.pairs)
            }
        }
    }

    // Expand one level of visitEdges. The order of its three subranges
    // is left-internal, cross, right-internal even with fewer workers.
    func visitRange(_ task: Int, _ count: Int, _ vertices: Int, _ faces: Int,
                    _ edges: Int, _ pairs: inout [FoldPair]) {
        if task == 0 {
            visit(vertices, faces, false, &pairs)
            return
        }
        let left = nodes[edges].left, right = edges - 1
        if task == 1 { visitEdges(left, &pairs) }
        if task == min(2, count - 1) { visit(left, right, true, &pairs) }
        if task == count - 1 { visitEdges(right, &pairs) }
    }

    func visitEdges(_ i: Int, _ pairs: inout [FoldPair]) {
        let n = nodes[i]
        guard n.dirtyRoot >= 0, n.left >= 0 else { return }
        visitEdges(n.left,&pairs)
        visit(n.left,i-1,true,&pairs)
        visitEdges(i-1,&pairs)
    }

    func visit(_ i: Int, _ j: Int, _ ee: Bool, _ pairs: inout [FoldPair]) {
        let a = nodes[i], b = nodes[j]
        if a.dirtyRoot < 0 {
            if b.dirtyRoot >= 0 { visitChanged(b.dirtyRoot,i,true,ee,&pairs) }
            return
        }
        if b.dirtyRoot < 0 {
            visitChanged(a.dirtyRoot,j,false,ee,&pairs)
            return
        }
        guard a.overlaps(b) else { return }
        if a.left >= 0 && (b.left < 0 || a.span > b.span) {
            visit(a.left,j,ee,&pairs)
            visit(i-1,j,ee,&pairs)
        } else if b.left >= 0 {
            visit(i,b.left,ee,&pairs)
            visit(i,j-1,ee,&pairs)
        } else {
            consider(leaves[~a.left],leaves[~b.left],ee,a.moving || b.moving,&pairs)
        }
    }

    // Once one side is unchanged, its entire subtree remains unchanged.
    // Follow the other side's compressed tree: every interior dirtyRoot
    // has changed leaves in BOTH children, so no further flag tests or
    // traversal of unmodified siblings are needed. Restore the original
    // orientation for ties and for the feature pair passed to consider.
    private func visitChanged(_ i: Int, _ j: Int, _ reversed: Bool, _ ee: Bool,
                              _ pairs: inout [FoldPair]) {
        let a = nodes[i], b = nodes[j]
        guard a.overlaps(b) else { return }
        if a.left >= 0 && (b.left < 0 || (reversed ? a.span >= b.span : a.span > b.span)) {
            visitChanged(nodes[a.left].dirtyRoot,j,reversed,ee,&pairs)
            visitChanged(nodes[i-1].dirtyRoot,j,reversed,ee,&pairs)
        } else if b.left >= 0 {
            visitChanged(i,b.left,reversed,ee,&pairs)
            visitChanged(i,j-1,reversed,ee,&pairs)
        } else {
            let u = leaves[~a.left], v = leaves[~b.left]
            consider(reversed ? v : u,reversed ? u : v,ee,a.moving || b.moving,&pairs)
        }
    }

    // Keep leaf geometry out of the recursive traversal's stack frame.
    @inline(never)
    private func consider(_ u: T, _ v: T, _ ee: Bool, _ moving: Bool, _ pairs: inout [FoldPair]) {
        guard u.x != v.x && u.x != v.y && u.x != v.z else { return }
        if ee && (u.y == v.x || u.y == v.y) { return }
        let q = ee ? I4(u.x,u.y,v.x,v.y) : I4(u.x,v.x,v.y,v.z)
        let ca = Int(q.x), cb = Int(q.y), cc = Int(q.z), cd = Int(q.w)
        let ra = radius[ca], rb = radius[cb], rc = radius[cc], rd = radius[cd]
        let reach = ee ? max(ra,rb)+max(rc,rd) : ra+max(rb,rc,rd)
        let p = FoldGeometry(center[ca],center[cb],center[cc],center[cd])
        let w = p.closest(ee)
        let offset = p.vector(w)
        let squared = simd_length_squared(offset)
        if squared <= reach*reach {
            if moving && squared > 0 {
                // Use the midpoint normal only as a proposed separating axis.
                // Both endpoint poses must clear on the SAME oriented axis.
                // Every vertex pair's signed gap is affine in time, so this
                // also bounds all interpolated edge and triangle points.
                let a = tubes[ca], b = tubes[cb], c = tubes[cc], d = tubes[cd]
                let gap = ee ? max(a.radius,b.radius)+max(c.radius,d.radius)
                             : a.radius+max(b.radius,c.radius,d.radius)
                if squared > gap*gap {
                    let axis = offset / sqrt(squared)
                    let head = FoldGeometry(a.start,b.start,c.start,d.start)
                    let tail = FoldGeometry(a.end,b.end,c.end,d.end)
                    if head.clears(head.separation(axis,ee),gap) &&
                       tail.clears(tail.separation(axis,ee),gap) { return }
                }
            }
            // Connected features belong to one continuous layer. Their vertex
            // spacing can be smaller than the sheet thickness (e.g. the rim).
            // Check these for crossings, without inflating the in-plane spacing.
            let ring = adjacency[ca]
            let local = ring.contains(q.z) || ring.contains(q.w)
                || (ee ? (adjacency[cb].contains(q.z) || adjacency[cb].contains(q.w))
                       : ring.contains(q.y))
            if local {
                // Motion envelope plus the largest allowed local gap.
                let u = ee ? max(travel[ca],travel[cb]) : travel[ca]
                let v = ee ? max(travel[cc],travel[cd]) : max(travel[cb],travel[cc],travel[cd])
                let limit = u + v + max(localDiameter[ca],localDiameter[cb],localDiameter[cc],localDiameter[cd])
                guard squared <= limit * limit else { return }
            }
            pairs.append(FoldPair(ids: q, edges: ee, adjacent: local))
        }
    }
}

private struct FoldHit {
    var weights: W
    var normal: V
    var gap: Double
}

private struct FoldGeometry {
    let a: V, b: V, c: V, d: V
    init(_ a: V, _ b: V, _ c: V, _ d: V) {
        self.a = a; self.b = b; self.c = c; self.d = d
    }

    @inline(__always)
    func vector(_ w: W) -> V {
        // Weights sum to zero. Use the last vertex as a common origin.
        w.x * (a-d) + w.y * (b-d) + w.z * (c-d)
    }

    @inline(__always)
    func overlaps(_ end: Self, _ ee: Bool, _ reach: Double) -> Bool {
        var lo = simd_min(a,end.a), hi = simd_max(a,end.a)
        var low = simd_min(simd_min(c,d),simd_min(end.c,end.d))
        var high = simd_max(simd_max(c,d),simd_max(end.c,end.d))
        if ee {
            lo = simd_min(lo,simd_min(b,end.b))
            hi = simd_max(hi,simd_max(b,end.b))
        } else {
            low = simd_min(low,simd_min(b,end.b))
            high = simd_max(high,simd_max(b,end.b))
        }
        return simd_reduce_max(simd_max(lo-high,low-hi)) <= reach
    }

    /// Signed weights of the closest points on two closed features. Clamping
    /// includes endpoints, boundary edges and collapsed triangles.
    func closest(_ ee: Bool) -> W {
        if ee {
            let u = b-a, v = d-c, r = a-c
            let uu = simd_dot(u,u), vv = simd_dot(v,v), uv = simd_dot(u,v)
            let ur = simd_dot(u,r), vr = simd_dot(v,r)
            let det = simd_length_squared(simd_cross(u,v))
            var s = det > 0 ? unit((uv*vr-vv*ur)/det) : 0
            var t = vv > 0 ? (uv*s+vr)/vv : 0
            if t < 0 || t > 1 || vv == 0 {
                t = unit(t)
                s = uu > 0 ? unit((uv*t-ur)/uu) : 0
            }
            return W(1-s,s,t-1,-t)
        }
        let u = c-b, v = d-b, p = a-b
        let n = simd_cross(u,v), det = simd_length_squared(n)
        let s = simd_dot(simd_cross(p,v),n), t = simd_dot(simd_cross(u,p),n)
        if det > 0 && s >= 0 && t >= 0 && s+t <= det {
            return W(1,(s+t)/det-1,-s/det,-t/det)
        }
        let e = d-c
        let i = segment(p,u), j = segment(p,v), k = segment(a-c,e)
        let di = simd_length_squared(p-i*u), dj = simd_length_squared(p-j*v)
        if simd_length_squared(a-c-k*e) < min(di,dj) { return W(1,0,k-1,-k) }
        return di <= dj ? W(1,i-1,-i,0) : W(1,j-1,0,-j)
    }

    @inline(__always)
    private func unit(_ s: Double) -> Double { min(1,max(0,s)) }

    @inline(__always)
    private func segment(_ p: V, _ e: V) -> Double {
        let r = simd_length_squared(e)
        return r > 0 ? unit(simd_dot(p,e)/r) : 0
    }

    @inline(__always)
    func separation(_ n: V, _ ee: Bool) -> Double {
        let u = simd_dot(a-d,n), v = simd_dot(b-d,n), w = simd_dot(c-d,n)
        return ee ? min(u,v) - max(0,w) : u - max(0,v,w)
    }

    @inline(__always)
    func clears(_ tail: Double, _ reach: Double) -> Bool {
        let extent = simd_max(simd_abs(a-d),simd_max(simd_abs(b-d),simd_abs(c-d)))
        let slack = (128 * Double.ulpOfOne) * max(reach,simd_reduce_max(extent))
        return tail > reach + slack
    }

    /// Advance to the first possible loss of a separating plane. A plane with
    /// positive clearance at both ends separates the entire linear sweep.
    /// Close to a crossing use the incoming side, not the post-crossing normal.
    func contact(_ end: Self, _ ee: Bool, _ thickness: W, _ reach: Double, _ initial: inout V) -> FoldHit? {
        var pose = self
        var time = 0.0
        for i in 0..<16 {
            let weights = pose.closest(ee)
            let offset = pose.vector(weights)
            let distance = simd_length(offset)
            if distance <= 1e-14 {
                let axis = ee ? simd_cross(pose.b-pose.a,pose.d-pose.c) : simd_cross(pose.c-pose.b,pose.d-pose.b)
                guard simd_length_squared(axis) > 0 else { break }
                var n = simd_normalize(axis)
                if simd_dot(n,vector(weights)) < 0 { n = -n }
                return FoldHit(weights: weights, normal: n, gap: simd_dot(simd_abs(weights),thickness))
            }
            let n = offset/distance
            if i == 0 { initial = n }
            let tail = end.separation(n,ee)
            if tail > 0 {
                // The sweep is clear. This same plane bounds the distance of
                // every pair of endpoint convex combinations from below. Both
                // interpolated half-thicknesses together are at most reach.
                // Near the bound, keep the original closest-point calculation
                // to absorb roundoff in the relative coordinates and weights.
                if tail > reach && end.clears(tail,reach) { return nil }
                break
            }
            let startGap = pose.separation(n,ee)
            if startGap <= 1e-9 || i == 15 {
                let gap = simd_dot(simd_abs(weights),thickness)
                if simd_dot(n,end.vector(weights)) < gap {
                    return FoldHit(weights: weights, normal: n, gap: gap)
                }
                break
            }
            time += (1-time) * startGap / (startGap-tail)
            pose = Self(a + time*(end.a-a), b + time*(end.b-b),
                        c + time*(end.c-c), d + time*(end.d-d))
        }
        return end.endpointContact(ee,thickness)
    }

    func endpointContact(_ ee: Bool, _ thickness: W) -> FoldHit? {
        let weights = closest(ee)
        let delta = vector(weights)
        let gap = simd_dot(simd_abs(weights),thickness)
        let d2 = simd_length_squared(delta)
        guard d2 < gap*gap && d2 > 0 else { return nil }
        return FoldHit(weights: weights, normal: delta/sqrt(d2), gap: gap)
    }
}
