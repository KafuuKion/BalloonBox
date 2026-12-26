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

    func project(shells: [DynamicsShell], dt: Double, iteration: Int) {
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
        group.solver.solve(shells, final: iteration < 0)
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

private struct FoldNode {
    var low = V.zero
    var high = V.zero
    var left = -1
    var right = -1
    var feature = T.zero
    var span = 0.0
    // -1 for no changes, otherwise the smallest subtree containing all
    // changed leaves. Full bounds still cover the entire subtree.
    var dirtyRoot = -1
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

// Borrow the group's working storage once per solve, including recursive
// traversal and sequential contact projections.
private struct FoldSolver {
    var projected = 0
    var unresolved = 0
    var maxPenetration = 0.0
    private var nodes: [FoldNode] = []
    private var vertices = 0, faces = 0, edges = 0
    private var pairs: [FoldPair] = []
    private var layers: [FoldLayer] = []
    private var attempted: Set<SIMD2<Int>> = []
    private var center: [V]
    private var radius: [Double]
    private var travel: [Double]
    private var dirty: [Bool]
    private var neighbor: [Int]
    private var adjacency: [[Int32]]
    private var localDiameter: [Double]
    private var old: [V] = []
    private var epoch: UInt32 = 0

    private var x: [V] = []
    private var h: [Double] = []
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
        nodes.reserveCapacity(2 * (points.count + surfaces.count + segments.count))
        vertices = build(&points, points.indices)
        faces = build(&surfaces, surfaces.indices)
        edges = build(&segments, segments.indices)
    }

    // Post-order layout allows one bottom-up refit. The three trees share the same
    // storage. Points and edges repeat their last vertex to make bounds uniform.
    private mutating func build(_ features: inout [T], _ range: Range<Int>) -> Int {
        guard range.count > 1 else {
            nodes.append(FoldNode(feature: features[range.lowerBound]))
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
        let r = build(&features, mid..<range.upperBound)
        nodes.append(FoldNode(left: l, right: r))
        return nodes.count - 1
    }

    private mutating func refresh() {
        var changed = false
        for i in x.indices {
            let p = center[i]
            let reach = min(travel[i], radius[i] - h[i] * 0.5)
            let moved = max(simd_distance_squared(p,x[i]), simd_distance_squared(p,old[i]))
            let span2 = simd_distance_squared(x[i],x[neighbor[i]])
            let sweep2 = simd_distance_squared(old[i],x[i])
            // Retire a long swept envelope after a transient stops.
            dirty[i] = reach < 0 || moved > reach * reach || travel[i]*travel[i] > span2 + sweep2
            if dirty[i] {
                changed = true
                center[i] = (old[i]+x[i])*0.5
                // A broader cache only adds candidates. A fast vertex covers the
                // complete sweep, even if it travelled many local edge lengths.
                let margin = sqrt(span2) * 0.16
                travel[i] = 0.5 * sqrt(sweep2) + margin
                radius[i] = travel[i] + 0.5 * h[i]
            }
        }
        guard changed else { return }
        let flags = dirty
        pairs.removeAll { pair in
            let q = pair.ids
            return flags[Int(q.x)] || flags[Int(q.y)] || flags[Int(q.z)] || flags[Int(q.w)]
        }
        for j in nodes.indices {
            let n = nodes[j]
            if n.left < 0 {
                let a = Int(n.feature.x), b = Int(n.feature.y), c = Int(n.feature.z)
                let update = flags[a] || flags[b] || flags[c]
                nodes[j].dirtyRoot = update ? j : -1
                if update {
                    nodes[j].low = simd_min(center[a]-radius[a], simd_min(center[b]-radius[b], center[c]-radius[c]))
                    nodes[j].high = simd_max(center[a]+radius[a], simd_max(center[b]+radius[b], center[c]+radius[c]))
                }
            } else {
                let l = nodes[n.left], r = nodes[n.right]
                if l.dirtyRoot < 0 && r.dirtyRoot < 0 {
                    nodes[j].dirtyRoot = -1
                    continue
                }
                nodes[j].dirtyRoot = l.dirtyRoot < 0 ? r.dirtyRoot : (r.dirtyRoot < 0 ? l.dirtyRoot : j)
                let low = simd_min(l.low,r.low), high = simd_max(l.high,r.high)
                nodes[j].low = low
                nodes[j].high = high
                nodes[j].span = simd_reduce_add(high-low)
            }
        }
        visit(vertices, faces, false)
        visit(edges, edges, true)
    }

    private mutating func visit(_ first: Int, _ second: Int, _ ee: Bool) {
        let leftDirty = nodes[first].dirtyRoot, rightDirty = nodes[second].dirtyRoot
        guard leftDirty >= 0 || rightDirty >= 0 else { return }
        // Against an unchanged subtree only changed leaves can make new pairs.
        // Skip unary paths on that side. A descendant's span never grows, so
        // any split of the opposite side still precedes the same branching
        // points. This preserves left-to-right projection order.
        let i = rightDirty < 0 ? leftDirty : first
        let j = leftDirty < 0 ? rightDirty : second
        let a = nodes[i], b = nodes[j]
        if i == j {
            guard a.left >= 0 else { return }
            visit(a.left,a.left,true)
            visit(a.left,a.right,true)
            visit(a.right,a.right,true)
            return
        }
        guard simd_reduce_max(simd_max(a.low-b.high,b.low-a.high)) <= 0 else { return }
        if a.left >= 0 && (b.left < 0 || a.span > b.span) {
            visit(a.left,j,ee)
            visit(a.right,j,ee)
        } else if b.left >= 0 {
            visit(i,b.left,ee)
            visit(i,b.right,ee)
        } else {
            consider(a.feature,b.feature,ee)
        }
    }

    // Keep leaf geometry out of the recursive traversal's stack frame.
    @inline(never)
    private mutating func consider(_ u: T, _ v: T, _ ee: Bool) {
        guard u.x != v.x && u.x != v.y && u.x != v.z else { return }
        if ee && (u.y == v.x || u.y == v.y) { return }
        let q = ee ? I4(u.x,u.y,v.x,v.y) : I4(u.x,v.x,v.y,v.z)
        let ca = Int(q.x), cb = Int(q.y), cc = Int(q.z), cd = Int(q.w)
        let ra = radius[ca], rb = radius[cb], rc = radius[cc], rd = radius[cd]
        let reach = ee ? max(ra,rb)+max(rc,rd) : ra+max(rb,rc,rd)
        let p = FoldGeometry(center[ca],center[cb],center[cc],center[cd])
        let w = p.closest(ee)
        let squared = simd_length_squared(p.vector(w))
        if squared <= reach*reach {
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

    mutating func solve(_ shells: [DynamicsShell], final: Bool) {
        projected = 0
        unresolved = 0
        maxPenetration = 0
        if shells.count == 1 {
            let s = shells[0]
            x = s.positions
            setStart(s.previous)
            h = s.thickness
            inv = s.inverseMass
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
            inv = shells.flatMap { $0.inverseMass }
            bias = shells.flatMap { $0.bias }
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
        for sweep in 0..<(final ? 3 : 1) {
            refresh()
            if !attempted.isEmpty { attempted.removeAll(keepingCapacity: true) }
            let before = projected
            for index in pairs.indices { resolve(index, measure: false, protect: final && sweep == 2) }
            if projected == before { return }
        }
        guard final else { return }
        refresh()
        unresolved = 0
        maxPenetration = 0
        for index in pairs.indices { resolve(index, measure: true) }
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

    /// For a crossing still present on the last sweep, cancel relative motion
    /// along the initial separating axis. All four endpoints then stay on their
    /// original side of the moving plane throughout the sweep. The mass-weighted
    /// common displacement conserves linear momentum unless a pin supplies it.
    private mutating func protectSide(_ q: I4, _ ee: Bool, _ start: FoldGeometry) -> Bool {
        let offset = start.vector(start.closest(ee))
        let distance = simd_length(offset)
        guard distance > 1e-14 else { return false }
        let n = offset / distance
        var impulse = 0.0, mass = 0.0, support: Double?
        var displacements = W.zero
        for k in 0..<4 {
            let i = Int(q[k])
            let u = simd_dot(x[i]-old[i],n)
            displacements[k] = u
            if inv[i] > 0 {
                mass += 1 / inv[i]
                impulse += u / inv[i]
            } else {
                if let fixed = support, abs(fixed-u) > distance * 0.5 { return false }
                support = u
            }
        }
        guard mass > 0 else { return false }
        let common = support ?? (impulse / mass)
        for k in 0..<4 {
            let i = Int(q[k])
            if inv[i] > 0 { x[i] += (common-displacements[k]) * n }
        }
        return true
    }

    private mutating func resolve(_ index: Int, measure: Bool, protect: Bool = false) {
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
        if measure {
            unresolved += 1
            maxPenetration = max(maxPenetration,penetration)
            return
        }
        if !layers.isEmpty && projectPatch(a,d) { return }
        if protect && penetration >= hit.gap && protectSide(q,ee,start) {
            projected += 1
            return
        }
        let scale = W(inv[a],inv[b],inv[c],inv[d]) * w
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
