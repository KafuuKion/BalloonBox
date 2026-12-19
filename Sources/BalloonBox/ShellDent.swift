import Accelerate
import Foundation
import simd

/// Props denting a 3D inflation membrane (BX-42, BX-43, contact step two; BB-D36).
///
/// The membrane of `InflationShell` (incompressible Gent triangles holding an isothermal gas) is solved again near the
/// props with their contact as one more energy term, so a pressed region dents, the gas's volume shrinks and its
/// pressure rises, as airbag solvers treat a control volume in contact (LS-DYNA, Abaqus). The contact energy is the
/// clamped log barrier of incremental potential contact (Li et al. 2020): zero beyond the activation distance `reach`,
/// growing without bound as the wall nears a prop, over the vertex–face and edge–edge pairs of the two surfaces, so a
/// step the line search accepts never lets them cross. Each step is cut short of the first pair it would close by more
/// than four fifths (additive CCD, Li et al. 2021).
///
/// The contact geometry is the drawn wall, not the physics: between P and Normal the display draws a straight blend
/// of the approved shapes, and from Normal on it adds corrections to the physics, so a prop meets the surface the person
/// sees. Node `i` is drawn at `drawn[i]` and moves by `displacement[i]`; the physics moves by the same displacement
/// (BB-D63, BB-D65). Turned into each node's one-ring frame instead (BB-D36), a move where the drawing reshapes the
/// physics showed as another shape under a box: a flat flange at the neck, a crease band, a jam at a Treble's eye. The
/// interpolated table pose is not an exact equilibrium, so its leftover force is cancelled as a constant load: with no
/// prop within reach the dent is exactly zero.
///
/// Only the rolled lip is held (BX-53): every other node, the neck's too, is solved, so the whole wall takes up the volume
/// the dent pushes out at its own stiffness, the neck swells as the gas moves into it, and the pressure rise needs no
/// far-field model. Pressed far enough, the balloon bends over on its neck into the props and the floor. A free prop
/// resting on the wall presses it with its weight and may sink along it; one the wall meets more from the side than from
/// below is left to the rigid step. A wall squeezed flat would fold through itself, which needs self-contact: that one
/// solve fails and the scene keeps the wall as it was.
struct ShellDent: Sendable {
    /// Activation distance of the barrier, metres: no force from farther than this.
    static let reach = 0.5e-3
    /// Within this of a prop, metres, a solve's predicted start keeps the last wall where it stood (`state(predicting:)`).
    static let blend = 0.01
    /// How far a loaded prop may sink before the wall is taken not to hold it up, metres.
    static let slideLimit = 0.1
    /// How far a bent-over solve's first start leans the balloon off its lip, metres, and over how much of the neck
    /// from the mouth the lean fades in (`DentContext.leaning`).
    static let lean = 0.005
    static let leanFade = 0.03
    /// Pairs of the wall against itself within the barrier's reach in the undented wall at the same gas are left out
    /// (sheets the approved shape already draws touching), so with no prop there is no self-contact force and the dent
    /// stays zero (BX-53). So are pairs of nodes one edge apart or nearer (`selfNear`): a crease folds them onto each other.
    static let selfRest = reach

    /// Whether node `i` is `j` or one edge from it.
    @inline(__always) func adjacent(_ i: Int32, _ j: Int32) -> Bool {
        if i == j { return true }
        for k in Int(ringStarts[Int(i)])..<Int(ringStarts[Int(i) + 1]) where ringItems[k] == j { return true }
        return false
    }

    /// Whether any node of the first is one of the second's or one edge from one: the wall's pairs against itself a crease
    /// folds together (BX-53), left out of self-contact and of the test for passing through itself alike.
    @inline(__always) func selfNear(node p: Int32, _ t: SIMD3<Int32>) -> Bool {
        adjacent(p, t.x) || adjacent(p, t.y) || adjacent(p, t.z)
    }
    @inline(__always) func selfNear(edge e: SIMD2<Int32>, _ f: SIMD2<Int32>) -> Bool {
        adjacent(e.x, f.x) || adjacent(e.x, f.y) || adjacent(e.y, f.x) || adjacent(e.y, f.y)
    }
    @inline(__always) func selfNear(triangle s: SIMD3<Int32>, _ t: SIMD3<Int32>) -> Bool {
        selfNear(node: s.x, t) || selfNear(node: s.y, t) || selfNear(node: s.z, t)
    }

    /// The floor under the balloon (BB-D49), in the membrane's frame: the plane `normal · p = height`, the balloon on the
    /// side `normal` points to. Its contact is one more barrier on the wall's nodes, as a prop's is.
    struct Floor: Sendable, Equatable {
        /// Unit.
        var normal: SIMD3<Double>
        var height: Double

        func distance(_ p: SIMD3<Double>) -> Double { simd_dot(normal, p) - height }
    }

    let shell: InflationShell
    fileprivate let wa: [SIMD3<Double>]
    fileprivate let wb: [SIMD3<Double>]
    fileprivate let scale: [Double]
    fileprivate let nodeTriangles: [[Int32]]
    let neighbours: [[Int32]]
    /// `neighbours` flat: node i's ring is `ringItems[ringStarts[i]..<ringStarts[i + 1]]`, read in the self-contact loops
    /// without touching a nested array.
    fileprivate let ringStarts: [Int32]
    fileprivate let ringItems: [Int32]
    /// The wall's edges, each once, lower node first: the edge–edge pairs of its contact with itself (BX-53).
    fileprivate let edges: [SIMD2<Int32>]
    fileprivate let capVolume: Double
    /// Regions' patterns and symbolic factorizations, shared by the solves at every gas.
    let topologies = DentTopologies()

    init(shell: InflationShell) {
        self.shell = shell
        let x = shell.rest
        var wa: [SIMD3<Double>] = [], wb: [SIMD3<Double>] = [], scale: [Double] = []
        for (index, t) in shell.triangles.enumerated() {
            let x0 = x[Int(t.x)], e1 = x[Int(t.y)] - x0, e2 = x[Int(t.z)] - x0
            let u = simd_normalize(e1)
            let normal = simd_cross(e1, e2)
            let v = simd_normalize(simd_cross(simd_normalize(normal), u))
            let a = simd_dot(e1, u), b = simd_dot(e2, u), c = simd_dot(e1, v), d = simd_dot(e2, v)
            let det = a * d - b * c
            let g00 = d / det, g01 = -b / det, g10 = -c / det, g11 = a / det
            wa.append([-(g00 + g10), g00, g10])
            wb.append([-(g01 + g11), g01, g11])
            scale.append(shell.stiffness[index] * simd_length(normal) / 2)
        }
        self.wa = wa
        self.wb = wb
        self.scale = scale
        var around = [[Int32]](repeating: [], count: x.count)
        var ring = [Set<Int32>](repeating: [], count: x.count)
        for (index, t) in shell.triangles.enumerated() {
            for k in 0..<3 {
                around[Int(t[k])].append(Int32(index))
                ring[Int(t[k])].insert(t[(k + 1) % 3])
                ring[Int(t[(k + 1) % 3])].insert(t[k])
            }
        }
        nodeTriangles = around
        neighbours = ring.map { $0.sorted() }
        edges = neighbours.enumerated().flatMap { i, ring in ring.filter { $0 > Int32(i) }.map { SIMD2(Int32(i), $0) } }
        var ringStarts: [Int32] = [0]
        for ring in neighbours { ringStarts.append(ringStarts[ringStarts.count - 1] + Int32(ring.count)) }
        self.ringStarts = ringStarts
        ringItems = neighbours.flatMap { $0 }
        var directed = Set<SIMD2<Int32>>()
        for t in shell.triangles { for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] { directed.insert([a, b]) } }
        var cap = 0.0
        for t in shell.triangles {
            for edge in [SIMD2(t.x, t.y), SIMD2(t.y, t.z), SIMD2(t.z, t.x)] where !directed.contains([edge.y, edge.x]) {
                cap += simd_dot(x[Int(edge.y)], simd_cross(x[Int(edge.x)], shell.capCentre)) / 6
            }
        }
        capVolume = cap
    }

    // MARK: Inputs and results

    /// A prop in the membrane's frame (handoff axes, metres).
    struct Obstacle: Sendable {
        enum Shape: Sendable {
            /// Unit axes as columns.
            case box(centre: SIMD3<Double>, axes: simd_double3x3, half: SIMD3<Double>)
            case sphere(centre: SIMD3<Double>, radius: Double)
            case mesh(Mesh)
        }
        var shape: Shape
        /// A free prop's push on the wall, newtons: it may then slide along it while the membrane gives. Zero holds it.
        var load: SIMD3<Double>
        /// A free prop the solve moves as a rigid body over one step (BB-D39); `load` is then unused.
        var body: Body?

        init(_ shape: Shape, load: SIMD3<Double> = .zero) {
            self.shape = shape
            self.load = load
        }

        /// Held where it is: neither loaded nor a body.
        var isHeld: Bool { load == .zero && body == nil }

        /// A free prop resting on the wall, moved by the solve as a rigid body over one step of the scene (BB-D39): its
        /// inertia, its weight, the wall's push and friction against the wall are one more part of the incremental
        /// potential (implicit Euler, as incremental potential contact couples rigid bodies to deformable ones), so the
        /// prop and the dent it presses are solved together and published together, never crossing.
        struct Body: Sendable {
            var mass: Double
            /// About `centre`, kg·m², membrane frame.
            var inertia: simd_double3x3
            /// The point it turns about (the prop's origin), membrane frame.
            var centre: SIMD3<Double>
            var velocity: SIMD3<Double>
            var angularVelocity: SIMD3<Double>
            /// Gravity, m/s², membrane frame.
            var gravity: SIMD3<Double>
            /// The step's length, seconds.
            var step: Double
            /// How far from `centre` turning moves the prop's surface (zero for a sphere about its centre), metres.
            var radius: Double
            /// The last step's contacts: friction lags them (its normal forces and directions), as IPC lags friction.
            var contacts: [Contact]

            struct Contact: Sendable {
                /// From the centre to the contact point, membrane frame.
                var lever: SIMD3<Double>
                /// Unit direction the wall pushes the prop.
                var normal: SIMD3<Double>
                /// The push, newtons.
                var force: Double
            }
        }

        /// Triangles of a closed prop surface, with a grid for the features near a box and a bounding volume hierarchy
        /// for nearest points, containment and crossings (BX-50).
        struct Mesh: Sendable {
            let vertices: [SIMD3<Double>]
            let triangles: [SIMD3<Int32>]
            let edges: [SIMD2<Int32>]
            let lower: SIMD3<Double>
            let upper: SIMD3<Double>
            let proximity: MeshProximity
            private let cell: Double
            private let counts: SIMD3<Int32>
            private let buckets: [[Int32]]

            init(vertices: [SIMD3<Double>], triangles: [SIMD3<Int32>]) {
                self.vertices = vertices
                self.triangles = triangles
                proximity = MeshProximity(vertices: vertices, triangles: triangles)
                var unique = Set<SIMD2<Int32>>()
                for t in triangles { for k in 0..<3 { unique.insert(SIMD2(Swift.min(t[k], t[(k + 1) % 3]), Swift.max(t[k], t[(k + 1) % 3]))) } }
                edges = unique.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
                let low = vertices.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
                let high = vertices.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
                lower = low
                upper = high
                let size = simd_max(high - low, SIMD3(repeating: 1e-6))
                let cell = size.max() / 48
                self.cell = cell
                let counts = SIMD3<Int32>(simd_min(simd_max((size / cell).rounded(.up), SIMD3(repeating: 1)), SIMD3(repeating: 48)))
                self.counts = counts
                var buckets = [[Int32]](repeating: [], count: Int(counts.x * counts.y * counts.z))
                for (index, t) in triangles.enumerated() {
                    let a = vertices[Int(t.x)], b = vertices[Int(t.y)], c = vertices[Int(t.z)]
                    let lo = Self.cellOf(simd_min(a, simd_min(b, c)), low, cell, counts)
                    let hi = Self.cellOf(simd_max(a, simd_max(b, c)), low, cell, counts)
                    for k in lo.z...hi.z { for j in lo.y...hi.y { for i in lo.x...hi.x {
                        buckets[Int((k * counts.y + j) * counts.x + i)].append(Int32(index))
                    } } }
                }
                self.buckets = buckets
            }

            private static func cellOf(_ p: SIMD3<Double>, _ low: SIMD3<Double>, _ cell: Double, _ counts: SIMD3<Int32>) -> SIMD3<Int32> {
                let raw = simd_clamp((p - low) / cell, SIMD3(repeating: 0), SIMD3<Double>(counts &- 1))
                return SIMD3<Int32>(raw.rounded(.down))
            }

            /// Triangles in the cells the box from `low` to `high` meets.
            func triangles(near low: SIMD3<Double>, _ high: SIMD3<Double>) -> [Int32] {
                guard simd_reduce_max(low - upper) <= 0, simd_reduce_max(lower - high) <= 0 else { return [] }
                let a = Self.cellOf(low, lower, cell, counts), b = Self.cellOf(high, lower, cell, counts)
                var found = Set<Int32>()
                for k in a.z...b.z { for j in a.y...b.y { for i in a.x...b.x {
                    found.formUnion(buckets[Int((k * counts.y + j) * counts.x + i)])
                } } }
                return found.sorted()
            }

            func nearest(to p: SIMD3<Double>, limit: Double) -> (distance: Double, point: SIMD3<Double>)? {
                proximity.nearest(to: p, limit: limit)
            }

            /// Inside by the parity of crossings along a skewed ray.
            func encloses(_ p: SIMD3<Double>) -> Bool { proximity.encloses(p) }
        }

        /// The box from `low` to `high` carried by `map`, boxed again: the eight corners' bounds.
        static func box(_ low: SIMD3<Double>, _ high: SIMD3<Double>, _ map: (SIMD3<Double>) -> SIMD3<Double>)
            -> (lower: SIMD3<Double>, upper: SIMD3<Double>) {
            var lower = SIMD3<Double>(repeating: .infinity), upper = SIMD3<Double>(repeating: -.infinity)
            for k in 0..<8 {
                let p = map(SIMD3(k & 1 == 0 ? low.x : high.x, k & 2 == 0 ? low.y : high.y, k & 4 == 0 ? low.z : high.z))
                lower = simd_min(lower, p)
                upper = simd_max(upper, p)
            }
            return (lower, upper)
        }

        /// The bounds where `place` takes the prop. A plain shift adds to the bounds, as the solves always have.
        func bounds(at place: Placement) -> (lower: SIMD3<Double>, upper: SIMD3<Double>) {
            guard let turn = place.turn else {
                let b = bounds
                return (b.lower + place.shift, b.upper + place.shift)
            }
            switch shape {
            case .box(let centre, let axes, let half):
                let a = turn * axes
                let extent = simd_abs(a[0]) * half.x + simd_abs(a[1]) * half.y + simd_abs(a[2]) * half.z
                let c = place.apply(centre)
                return (c - extent, c + extent)
            case .sphere(let centre, let radius):
                let c = place.apply(centre)
                return (c - radius, c + radius)
            case .mesh(let mesh):
                return Self.box(mesh.lower, mesh.upper, place.apply)
            }
        }

        /// The point of the prop that tests of its side of the wall ask about: its bounds' centre, or for a mesh a point
        /// inside it (a ring's centre lies in its hole, where a wall draped on it may dip between its sides; BX-50).
        var probe: SIMD3<Double> {
            if case .mesh(let mesh) = shape { return mesh.proximity.interior }
            let b = bounds
            return (b.lower + b.upper) / 2
        }

        /// The prop given anew where `place` takes it, held there (BB-D39: a body's place after its step).
        func placed(_ place: Placement) -> Obstacle {
            let moved: Shape
            switch shape {
            case .box(let centre, let axes, let half):
                moved = .box(centre: place.apply(centre), axes: place.turn.map { $0 * axes } ?? axes, half: half)
            case .sphere(let centre, let radius):
                moved = .sphere(centre: place.apply(centre), radius: radius)
            case .mesh(let mesh):
                moved = .mesh(Mesh(vertices: mesh.vertices.map(place.apply), triangles: mesh.triangles))
            }
            return Obstacle(moved)
        }

        /// As `nearest(to:offset:limit:)` where `place` takes the prop: a turned prop is asked in its own frame.
        fileprivate func nearest(to p: SIMD3<Double>, at place: Placement, limit: Double)
            -> (distance: Double, point: SIMD3<Double>, inside: Bool)? {
            guard place.turn != nil else { return nearest(to: p, offset: place.shift, limit: limit) }
            return nearest(to: place.given(p), offset: .zero, limit: limit).map { ($0.distance, place.apply($0.point), $0.inside) }
        }

        fileprivate func features(at place: Placement, near low: SIMD3<Double>, _ high: SIMD3<Double>)
            -> (points: [SIMD3<Double>], edges: [(SIMD3<Double>, SIMD3<Double>)]) {
            guard place.turn != nil else { return features(offset: place.shift, near: low, high) }
            let given = Self.box(low, high, place.given)
            let found = features(offset: .zero, near: given.lower, given.upper)
            return (found.points.map(place.apply), found.edges.map { (place.apply($0.0), place.apply($0.1)) })
        }

        fileprivate func faces(at place: Placement, near low: SIMD3<Double>, _ high: SIMD3<Double>)
            -> [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] {
            guard place.turn != nil else { return faces(offset: place.shift, near: low, high) }
            let given = Self.box(low, high, place.given)
            return faces(offset: .zero, near: given.lower, given.upper).map { (place.apply($0.0), place.apply($0.1), place.apply($0.2)) }
        }

        /// Whether `p` lies inside this prop.
        func contains(_ p: SIMD3<Double>) -> Bool {
            let b = bounds
            guard simd_reduce_max(b.lower - p) <= 0, simd_reduce_max(p - b.upper) <= 0 else { return false }
            return nearest(to: p, offset: .zero, limit: 0)?.inside == true
        }

        /// `p`, or for a point inside a box or sphere the nearest point a hundredth of a millimetre outside it: for the
        /// drawn wall only. A mesh prop leaves it as it is.
        func keepingOutside(_ p: SIMD3<Double>) -> SIMD3<Double> {
            switch shape {
            case .box, .sphere:
                guard let hit = nearest(to: p, offset: .zero, limit: 0), hit.inside else { return p }
                let out = hit.point - p
                let length = simd_length(out)
                return length > 0 ? hit.point + out / length * 1e-5 : p
            case .mesh:
                return p
            }
        }

        /// How far this prop is from `old` when it is the same prop moved without turning; nil otherwise.
        func translation(from old: Obstacle) -> SIMD3<Double>? {
            switch (shape, old.shape) {
            case let (.box(centre, axes, half), .box(oldCentre, oldAxes, oldHalf)) where axes == oldAxes && half == oldHalf:
                return centre - oldCentre
            case let (.sphere(centre, radius), .sphere(oldCentre, oldRadius)) where radius == oldRadius:
                return centre - oldCentre
            case let (.mesh(mesh), .mesh(oldMesh)) where mesh.vertices.count == oldMesh.vertices.count && !mesh.vertices.isEmpty:
                let move = mesh.vertices[0] - oldMesh.vertices[0]
                let tolerance = 1e-9 * Swift.max(1, simd_length(mesh.upper - mesh.lower))
                for k in stride(from: 0, to: mesh.vertices.count, by: Swift.max(1, mesh.vertices.count / 16))
                where simd_length(mesh.vertices[k] - oldMesh.vertices[k] - move) > tolerance {
                    return nil
                }
                return move
            default:
                return nil
            }
        }

        /// The space it takes up, metres³ (a mesh's as its faces enclose it).
        var volume: Double {
            switch shape {
            case .box(_, _, let half): return 8 * half.x * half.y * half.z
            case .sphere(_, let radius): return 4 / 3 * .pi * radius * radius * radius
            case .mesh(let mesh):
                var total = 0.0
                for t in mesh.triangles {
                    let a = mesh.vertices[Int(t.x)], b = mesh.vertices[Int(t.y)], c = mesh.vertices[Int(t.z)]
                    total += simd_dot(a, simd_cross(b, c)) / 6
                }
                return abs(total)
            }
        }

        var bounds: (lower: SIMD3<Double>, upper: SIMD3<Double>) {
            switch shape {
            case .box(let centre, let axes, let half):
                let extent = simd_abs(axes[0]) * half.x + simd_abs(axes[1]) * half.y + simd_abs(axes[2]) * half.z
                return (centre - extent, centre + extent)
            case .sphere(let centre, let radius):
                return (centre - radius, centre + radius)
            case .mesh(let mesh):
                return (mesh.lower, mesh.upper)
            }
        }

        /// Corners and edges of the prop's surface, shifted by `offset`; a sphere has none.
        fileprivate func features(offset: SIMD3<Double>, near low: SIMD3<Double>, _ high: SIMD3<Double>)
            -> (points: [SIMD3<Double>], edges: [(SIMD3<Double>, SIMD3<Double>)]) {
            switch shape {
            case .box(let centre, let axes, let half):
                let corners = (0..<8).map { k -> SIMD3<Double> in
                    centre + offset + axes * (SIMD3<Double>(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1) * half)
                }
                var lines: [(SIMD3<Double>, SIMD3<Double>)] = []
                for a in 0..<8 { for bit in [1, 2, 4] where a & bit == 0 { lines.append((corners[a], corners[a | bit])) } }
                return (corners, lines)
            case .sphere:
                return ([], [])
            case .mesh(let mesh):
                let near = mesh.triangles(near: low - offset, high - offset)
                var points = Set<Int32>(), lines = Set<SIMD2<Int32>>()
                for t in near {
                    let tri = mesh.triangles[Int(t)]
                    for k in 0..<3 {
                        points.insert(tri[k])
                        lines.insert(SIMD2(Swift.min(tri[k], tri[(k + 1) % 3]), Swift.max(tri[k], tri[(k + 1) % 3])))
                    }
                }
                return (points.sorted().map { mesh.vertices[Int($0)] + offset },
                        lines.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
                            .map { (mesh.vertices[Int($0.x)] + offset, mesh.vertices[Int($0.y)] + offset) })
            }
        }

        /// Distance from `p` to the shifted prop's surface when below `limit`, the nearest point, and whether `p` is inside.
        fileprivate func nearest(to p: SIMD3<Double>, offset: SIMD3<Double>, limit: Double)
            -> (distance: Double, point: SIMD3<Double>, inside: Bool)? {
            switch shape {
            case .box(let centre, let axes, let half):
                let local = axes.transpose * (p - centre - offset)
                let clamped = simd_clamp(local, -half, half)
                let d = simd_length(local - clamped)
                if d == 0 {
                    // Inside: the nearest face.
                    let depth = half - simd_abs(local)
                    var axis = depth.x < depth.y ? 0 : 1
                    if depth.z < depth[axis] { axis = 2 }
                    var face = local
                    face[axis] = local[axis] < 0 ? -half[axis] : half[axis]
                    return (depth[axis], centre + offset + axes * face, true)
                }
                guard d < limit else { return nil }
                return (d, centre + offset + axes * clamped, false)
            case .sphere(let centre, let radius):
                let c = centre + offset
                let r = simd_distance(p, c)
                guard r - radius < limit else { return nil }
                let direction = r > 0 ? (p - c) / r : SIMD3<Double>(0, 0, 1)
                return (abs(r - radius), c + direction * radius, r < radius)
            case .mesh(let mesh):
                let inside = mesh.encloses(p - offset)
                return mesh.nearest(to: p - offset, limit: inside ? .infinity : limit).map { ($0.distance, $0.point + offset, inside) }
            }
        }

        /// Prop triangles near the box from `low` to `high`, shifted by `offset`.
        fileprivate func faces(offset: SIMD3<Double>, near low: SIMD3<Double>, _ high: SIMD3<Double>)
            -> [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] {
            switch shape {
            case .box:
                let corners = features(offset: offset, near: low, high).points
                let quads = [(0, 2, 6, 4), (1, 5, 7, 3), (0, 4, 5, 1), (2, 3, 7, 6), (0, 1, 3, 2), (4, 6, 7, 5)]
                return quads.flatMap { q in [(corners[q.0], corners[q.1], corners[q.2]), (corners[q.0], corners[q.2], corners[q.3])] }
            case .sphere:
                return []
            case .mesh(let mesh):
                return mesh.triangles(near: low - offset, high - offset).map { t in
                    let tri = mesh.triangles[Int(t)]
                    return (mesh.vertices[Int(tri.x)] + offset, mesh.vertices[Int(tri.y)] + offset, mesh.vertices[Int(tri.z)] + offset)
                }
            }
        }
    }

    /// Where a prop is from where it was given: turned by `turn` about `pivot`, then shifted by `shift`. Without a turn it
    /// is the plain shift a prop sliding along its load or a fixed prop driven in has always taken, with the same
    /// arithmetic.
    struct Placement {
        var shift: SIMD3<Double>
        var turn: simd_double3x3?
        var pivot: SIMD3<Double>

        init(shift: SIMD3<Double> = .zero) {
            self.shift = shift
            turn = nil
            pivot = .zero
        }

        init(shift: SIMD3<Double>, turn: simd_double3x3, pivot: SIMD3<Double>) {
            self.shift = shift
            self.turn = turn
            self.pivot = pivot
        }

        func apply(_ p: SIMD3<Double>) -> SIMD3<Double> {
            guard let turn else { return p + shift }
            return pivot + shift + turn * (p - pivot)
        }

        /// Where a point now at `p` was given.
        func given(_ p: SIMD3<Double>) -> SIMD3<Double> {
            guard let turn else { return p - shift }
            return pivot + turn.transpose * (p - pivot - shift)
        }
    }

    /// A body's step (BB-D39), membrane frame: how far its centre moved, its turn (a rotation vector), its velocities at
    /// the end of the step, and the contacts it ends on.
    struct Motion: Sendable {
        var shift: SIMD3<Double>
        var turn: SIMD3<Double>
        var velocity: SIMD3<Double>
        var angularVelocity: SIMD3<Double>
        var contacts: [Obstacle.Body.Contact]
        /// The wall's push on the prop at the end of the step, newtons.
        var push: SIMD3<Double>
        /// The prop's least distance to the wall at the end of the step, metres (infinity when apart by more than the
        /// barrier's reach).
        var clearance: Double
    }

    /// Coulomb friction between a body and the wall: the rigid step's, so a prop slides alike on a dented wall and on a
    /// rigid one.
    static let friction = 0.55
    /// Slip speed under which a body's friction is taken as sticking (IPC's ε_v), metres per second. Over a step it
    /// leaves a held prop a creep of about this times the step, under a micrometre, which `rest` then stops.
    static let stickSpeed = 5e-5
    /// A body whose step moves no point of it more than this, metres, is at rest: the scene keeps it where it is. A
    /// settled prop's steps scatter a few micrometres with the solve's tolerance.
    static let rest = 1e-5
    /// An undamped Newton step moving no point of the wall or of a prop farther than this, metres, ends a solve as
    /// converged (`DentContext.run`): a tenth of `rest`.
    static let settle = 1e-6

    static func skew(_ v: SIMD3<Double>) -> simd_double3x3 {
        simd_double3x3(columns: ([0, v.z, -v.y], [-v.z, 0, v.x], [v.y, -v.x, 0]))
    }

    /// The rotation by rotation vector `v` (Rodrigues).
    static func rotation(_ v: SIMD3<Double>) -> simd_double3x3 {
        let a = simd_length(v), k = skew(v)
        let s = a < 1e-6 ? 1 - a * a / 6 : sin(a) / a
        let c = a < 1e-6 ? 0.5 - a * a / 24 : (1 - cos(a)) / (a * a)
        return matrix_identity_double3x3 + s * k + c * (k * k)
    }

    /// The left Jacobian of the rotation vector: a change `dv` turns the rotation by `leftJacobian(v) * dv`.
    static func leftJacobian(_ v: SIMD3<Double>) -> simd_double3x3 {
        let a = simd_length(v), k = skew(v)
        let b = a < 1e-4 ? 0.5 - a * a / 24 : (1 - cos(a)) / (a * a)
        let c = a < 1e-4 ? 1.0 / 6 - a * a / 120 : (a - sin(a)) / (a * a * a)
        return matrix_identity_double3x3 + b * k + c * (k * k)
    }

    /// The contact-free state a dent is taken from.
    struct Base: Sendable {
        /// The physics' membrane nodes at this gas (the table pose).
        let physics: [SIMD3<Double>]
        /// Where the display draws each node at this gas without contact: the drawn outer wall's node rows.
        let drawn: [SIMD3<Double>]
        let freeAir: Double
        /// What solves at this base reuse.
        let cache = DentCache()
        /// Fixed traction resolved to nodal forces in the membrane frame, in solver newtons.
        var localForces: [Int: SIMD3<Double>] = [:]
    }

    /// The base at a table pose. A physics move shows on the drawn wall as it is, at every node (BB-D63, BB-D65).
    /// Distance from the mouth (`fromMouth`) is computed lazily on `cache` only when `DentContext.leaning` needs it.
    func base(physics: [SIMD3<Double>], drawn: [SIMD3<Double>], freeAir: Double) -> Base {
        Base(physics: physics, drawn: drawn, freeAir: freeAir)
    }

    /// The exact primal line search, in region order, before the solver swaps in its trial.
    struct FineWallStep {
        let region: [Int]
        let displacement: [SIMD3<Double>]
        let direction: [SIMD3<Double>]
        let fraction: Double
    }

    typealias FineWallCheck = (FineWallStep, Bool) -> FineWallDecision

    struct Dent: Sendable {
        /// Per node, how far its drawn position moves, metres.
        var displacement: [SIMD3<Double>]
        /// Contact-free and dented gas volume and gauge pressure.
        var baseVolume: Double
        var basePressure: Double
        var volume: Double
        var pressure: Double
        /// Per loaded obstacle, how far it slid along its load, metres.
        var shifts: [Double]
        var iterations: Int
        var regionNodes: Int
        var converged: Bool
        /// Nearest gap between the wall and a prop, metres.
        var gap: Double
        /// Each obstacle's push on the wall, newtons, in the membrane's frame.
        var forces: [SIMD3<Double>]
        /// The props as solved for, so the next solve can slide them from here; a body where its step took it, held.
        var obstacles: [Obstacle]
        /// Per obstacle, a body's step (BB-D39); nil for the others.
        var motions: [Motion?]
        /// Where the dented wall draws each node, metres, so a solve at another gas can start from it.
        var wall: [SIMD3<Double>]
        /// The damping Newton's first step took, over the mean diagonal: where the next solve's first step looks first.
        var damping = 0.0
        /// Bent over: solved from a start leant off the lip, or carried on from one that was (`solve`), so solves going on
        /// from it are not leant again.
        var loose = false
        /// The floor solved against, and its push on the wall along its normal, newtons.
        var floor: Floor?
        var floorPush = 0.0
        /// False when the time limit cut short a drive of a prop held in place in from outside the wall (`solveOnce`):
        /// the wall is then solved against the prop where the drive left it, `obstacles`, short of its place, and is no
        /// wall to show with the prop where it is; a solve starting from it drives the prop on from there.
        var reached = true
        /// The largest move, metres.
        var depth: Double { displacement.reduce(0) { Swift.max($0, simd_length($1)) } }
    }

    enum Failure: Error {
        /// The props cross the wall at the start and pushing the wall out of them did not clear it.
        case crossing
        /// No valid state on the way (a flipped triangle), or no time left.
        case noEquilibrium
        /// A loaded prop sank past `slideLimit`: the wall does not hold it up.
        case slides
        /// The wall passed through itself: it folds, which needs self-contact (BX-55 keeps only this refusal).
        case givesWay
    }

    /// A dent moving the wall more than this many times as far as the props reach into the contact-free wall, plus
    /// `giveSlack`, has the balloon starting to bend over (`solve` tries it leant). One held at its neck swayed a little
    /// as it dented (a Treble's top 1.3 times under a 0.34 kg box); pressed harder it buckled: past about 24 N on a
    /// Donut's top at 11.4 L its push on the prop fell while the wall ran on, 1.9 times and more.
    static let giveRatio = 1.5
    static let giveSlack = 0.003

    /// How far the contact-free wall reaches into the props where `dent` leaves them, metres: the deepest drawn node
    /// inside one.
    func reach(into dent: Dent, base: Base) -> Double { reach(into: dent.obstacles, shifts: dent.shifts, base: base) }

    /// The same for `obstacles` slid by `shifts` along their loads.
    func reach(into obstacles: [Obstacle], shifts: [Double], base: Base) -> Double {
        var deepest = 0.0
        for (o, obstacle) in obstacles.enumerated() {
            let offset = obstacle.load == .zero ? SIMD3<Double>.zero : simd_normalize(obstacle.load) * shifts[o]
            let b = obstacle.bounds
            for p in base.drawn where simd_reduce_max(b.lower + offset - p) <= 0 && simd_reduce_max(p - b.upper - offset) <= 0 {
                if let hit = obstacle.nearest(to: p, offset: offset, limit: 0), hit.inside { deepest = Swift.max(deepest, hit.distance) }
            }
        }
        return deepest
    }

    /// Whether `dent` has the wall pass through itself where the undented wall does not (BB-D49): an edge of one
    /// triangle through another with no node of either one edge from the other's (`selfNear`, which a crease may fold
    /// together and self-contact leaves out), among triangles near each other (a grid of cells twice the longest edge).
    /// Self-contact keeps a solve from doing so; a start brought from another gas or prop may.
    func crossesItself(_ dent: Dent, base: Base) -> Bool { crossesItself(wall: dent.wall, base: base) }

    /// The same for the wall drawn at `y`: the triangles that moved, each against those whose boxes meet its own in a
    /// bounding volume hierarchy (`SelfCandidates.BVH`), in parallel.
    func crossesItself(wall y: [SIMD3<Double>], base: Base) -> Bool {
        let x = base.drawn, triangles = shell.triangles
        guard y.count == x.count else { return false }
        let memo = base.cache.selfCandidates
        if let known = memo.knownCrossing(y) { return known }
        let crossed = crossesItself(wall: y, rest: x, triangles: triangles)
        memo.remember(y, crossing: crossed)
        return crossed
    }

    private func crossesItself(wall y: [SIMD3<Double>], rest x: [SIMD3<Double>], triangles: [SIMD3<Int32>]) -> Bool {
        let moved = triangles.map { s in
            return y[Int(s.x)] != x[Int(s.x)] || y[Int(s.y)] != x[Int(s.y)] || y[Int(s.z)] != x[Int(s.z)]
        }
        guard moved.contains(true) else { return false }
        let (triLow, triHigh) = SelfCandidates.triangleBoxes(y, triangles: triangles)
        let triangleBVH = SelfCandidates.BVH(low: triLow, high: triHigh)
        @Sendable func crosses(_ p: [SIMD3<Double>], _ s: SIMD3<Int32>, _ t: SIMD3<Int32>) -> Bool {
            for k in 0..<3 {
                if Self.segmentCrossesTriangle(p[Int(s[k])], p[Int(s[(k + 1) % 3])], p[Int(t.x)], p[Int(t.y)], p[Int(t.z)])
                    || Self.segmentCrossesTriangle(p[Int(t[k])], p[Int(t[(k + 1) % 3])], p[Int(s.x)], p[Int(s.y)], p[Int(s.z)]) {
                    return true
                }
            }
            return false
        }
        let chunk = 256, parts = (moved.count + chunk - 1) / chunk
        let found = UnsafeMutableBufferPointer<Bool>.allocate(capacity: parts)
        found.initialize(repeating: false)
        defer { found.deallocate() }
        let out = UncheckedSendableBuffer(found)
        DiagnosticParallel.perform(iterations: parts) { part in
            withUnsafeTemporaryAllocation(of: Int32.self, capacity: 128) { stack in
                let stackPtr = stack.baseAddress!
                var heap: [Int32] = []
                for index in (part * chunk)..<Swift.min(moved.count, (part + 1) * chunk) where moved[index] {
                    let s = triangles[index]
                    var hit = false
                    triangleBVH.visit(low: triLow[index], high: triHigh[index], stack: stackPtr, heap: &heap) { other in
                        let otherIndex = Int(other)
                        // When both triangles moved, the earlier one checks the pair in both directions.
                        guard !hit, otherIndex != index, otherIndex > index || !moved[otherIndex] else { return }
                        let t = triangles[Int(other)]
                        guard !selfNear(triangle: s, t) else { return }
                        if crosses(y, s, t) && !crosses(x, s, t) { hit = true }
                    }
                    if hit {
                        out.buffer[part] = true
                        return
                    }
                }
            }
        }
        return found.contains(true)
    }

    /// Per prop, whether `wall` (the membrane's nodes as drawn) encloses its centre, placed by `placed` if given: a
    /// winding number over the membrane's triangles above one half (the mouth's small opening barely counts).
    func enclosed(_ obstacles: [Obstacle], by wall: [SIMD3<Double>], placed: [Placement]? = nil) -> [Bool] {
        guard wall.count == shell.rest.count else { return obstacles.map { _ in false } }
        return obstacles.indices.map { o in
            let probe = (placed.map { obstacles[o].placed($0[o]) } ?? obstacles[o]).probe
            return DentContext.winding(of: probe, wall: wall, triangles: shell.triangles) > 0.5
        }
    }

    /// How far along its load a free prop the drawn wall crosses may be lifted clear of it for `keepsSides`, metres.
    static let settleReach = 0.03
    /// How far inward a wrapped free prop may be shifted to clear the drawn wall as the gas rises (BX-50), metres.
    static let unwrapReach = 0.05

    /// Whether the wall drawn at `drawn` keeps each prop on the side `wall` has it and crosses none (BB-D52): a wall
    /// around props inside it then need not hold them, as the gas comes back. A free prop it crosses that is clear of it
    /// lifted or shifted inward by at most `unwrapReach` counts as kept: a solve from the drawn wall backs it out that
    /// way or `SceneState` places it clear on the undented wall, on the same side.
    func keepsSides(_ obstacles: [Obstacle], of wall: [SIMD3<Double>], drawn: [SIMD3<Double>]) -> Bool {
        unwrapShifts(obstacles, of: wall, drawn: drawn) != nil
    }

    /// Per prop, the shift (membrane frame, with safety margin) that clears `drawn` on the same side as `wall`, or nil if
    /// any prop cannot be cleared cleanly within `unwrapReach`.
    func unwrapShifts(_ obstacles: [Obstacle], of wall: [SIMD3<Double>], drawn: [SIMD3<Double>]) -> [SIMD3<Double>]? {
        let sides = enclosed(obstacles, by: wall)
        var shifts = [SIMD3<Double>](repeating: .zero, count: obstacles.count)
        let cardinals: [SIMD3<Double>] = [
            [1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1],
            [1, 1, 0], [1, -1, 0], [-1, 1, 0], [-1, -1, 0],
            [1, 0, 1], [1, 0, -1], [-1, 0, 1], [-1, 0, -1],
            [0, 1, 1], [0, 1, -1], [0, -1, 1], [0, -1, -1]
        ].map(simd_normalize)
        for o in obstacles.indices {
            let obstacle = obstacles[o]
            let alreadyInside = enclosed([obstacle], by: drawn) == [sides[o]]
            let crossed = crossingNodes(drawn, obstacles: [obstacle])
            if alreadyInside && crossed.isEmpty {
                continue
            }
            guard obstacle.load != .zero, obstacle.body == nil else { return nil }
            let up = -simd_normalize(obstacle.load)
            var crossInward = SIMD3<Double>.zero
            var bestDistSq = Double.infinity
            var nearestPoint = SIMD3<Double>.zero
            var nearestInward = SIMD3<Double>.zero
            for t in shell.triangles {
                let i0 = Int(t.x), i1 = Int(t.y), i2 = Int(t.z)
                let a = drawn[i0], b = drawn[i1], c = drawn[i2]
                let inwardNormal = -simd_cross(b - a, c - a)
                if crossed.contains(i0) || crossed.contains(i1) || crossed.contains(i2) {
                    crossInward += inwardNormal
                }
                let closest = Self.closestOnTriangle(obstacle.probe, a, b, c).point
                let distSq = simd_length_squared(closest - obstacle.probe)
                if distSq < bestDistSq {
                    bestDistSq = distSq
                    nearestPoint = closest
                    nearestInward = inwardNormal
                }
            }
            var directions: [SIMD3<Double>] = []
            func appendDirection(_ raw: SIMD3<Double>) {
                let len = simd_length(raw)
                guard len > 1e-9 else { return }
                let unit = raw / len
                guard !directions.contains(where: { simd_dot($0, unit) > 0.98 }) else { return }
                directions.append(unit)
            }
            appendDirection(up)
            let unitCrossInward = simd_length_squared(crossInward) > 0 ? simd_normalize(crossInward) : .zero
            let unitNearestInward = simd_length_squared(nearestInward) > 0 ? simd_normalize(nearestInward) : .zero
            if unitCrossInward != .zero { appendDirection(unitCrossInward) }
            if unitNearestInward != .zero { appendDirection(unitNearestInward) }
            if !enclosed([obstacle], by: drawn)[0], simd_length(nearestPoint - obstacle.probe) > 1e-6 {
                appendDirection(nearestPoint - obstacle.probe)
            }
            if unitCrossInward != .zero, simd_length(up + unitCrossInward) > 0.1 {
                appendDirection(up + unitCrossInward)
            }
            if unitNearestInward != .zero, simd_length(up + unitNearestInward) > 0.1 {
                appendDirection(up + unitNearestInward)
            }
            for fallback in cardinals where simd_dot(fallback, up) >= -0.1 { appendDirection(fallback) }

            func isClear(_ shift: SIMD3<Double>) -> Bool {
                let lifted = obstacle.placed(Placement(shift: shift))
                return crossingNodes(drawn, obstacles: [lifted]).isEmpty && enclosed([lifted], by: drawn) == [sides[o]]
            }

            let distances = [0.002, 0.005, 0.01, 0.02, Self.settleReach, 0.04, Self.unwrapReach]
            var foundShift: SIMD3<Double>?
            search: for lift in distances {
                for direction in directions where isClear(direction * lift) {
                    if isClear(direction * (lift + 0.002)) {
                        foundShift = direction * (lift + 0.001)
                        break search
                    }
                    if isClear(direction * (lift + 0.001)) {
                        foundShift = direction * (lift + 0.0005)
                        break search
                    }
                }
            }
            guard let foundShift else { return nil }
            shifts[o] = foundShift
        }
        return shifts
    }

    /// A wall clear of `obstacles` as a dent to start a later solve from (BX-50), its nodes moved by `displacement` from
    /// where the wall draws them undented (none for the undented wall): a wall that then closes on a prop (one inside
    /// it, as the gas goes out) starts from where it stood, as from a dent.
    func resting(wall: [SIMD3<Double>], displacement: [SIMD3<Double>]? = nil, obstacles: [Obstacle]) -> Dent {
        Dent(displacement: displacement ?? [SIMD3<Double>](repeating: .zero, count: wall.count), baseVolume: 0, basePressure: 0,
             volume: 0, pressure: 0, shifts: [Double](repeating: 0, count: obstacles.count), iterations: 0, regionNodes: 0,
             converged: true, gap: .infinity, forces: [SIMD3<Double>](repeating: .zero, count: obstacles.count),
             obstacles: obstacles, motions: [Motion?](repeating: nil, count: obstacles.count), wall: wall)
    }

    // MARK: Drape (BX-50)

    /// The most a node moves toward its drawn place in a round of `wrap`, metres; otherwise a tenth of the way.
    static let wrapStep = 0.003
    static let wrapRounds = 600
    /// Passes over the edges per round of `wrap`.
    static let wrapPasses = 4
    /// How far past its limit `wrap` lets an edge stretch before its nodes stay where they stood.
    static let wrapStretch = 1.05
    /// How far outside a prop `wrap` puts a node it holds off beyond its triangles' reach, metres.
    static let wrapClearance = 0.001

    /// The wall held out by props where the membrane solve finds no wall (BX-50): slack below P, where no pressure holds
    /// a shape to dent, or a wall wrapping a prop the solve cannot follow as the gas goes. From `start`, the wall last
    /// shown, clear of the props, each node moves a tenth of the way toward where the wall is drawn, `drawn`, at most
    /// `wrapStep` a round; every edge is then brought back within the longer of its length at the start and as drawn,
    /// edge after edge (Gauss–Seidel), and the nodes of an edge still more than `wrapStretch` past that stay where they
    /// stood (strain limiting). A node a round takes into a prop goes back out through the face nearest to where it stood
    /// before (the one it entered), and stays off it by its triangles' reach and `wrapClearance`: a point of a triangle
    /// lies within its longest edge over √3 of a corner (the equilateral's centre is farthest), so a box's or a mesh's
    /// edges and corners do not poke through between the nodes while the edges keep within what is allowed; a triangle still
    /// across a prop at the end has its nodes held farther off. This drapes the membrane on the props as real-time engines
    /// drape cloth on colliders (position-based dynamics, Müller et al. 2007): limp latex has no shape of its own but the
    /// drawn one, so it lies on a prop inside it as the gas goes, and lets go as the gas comes back. The neck's held nodes
    /// stay as drawn; a mesh prop holds the wall as a box does, by its hierarchy (`MeshProximity`). Nil when no node is
    /// held off its drawn place, or when no wall clear of the props is found (a prop already across the wall).
    func wrap(drawn x: [SIMD3<Double>], from start: [SIMD3<Double>], obstacles: [Obstacle]) -> [SIMD3<Double>]? {
        let n = x.count
        guard start.count == n, n == shell.rest.count, !obstacles.isEmpty else { return nil }
        var pairs = Set<SIMD2<Int32>>()
        for t in shell.triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] { pairs.insert(a < b ? SIMD2(a, b) : SIMD2(b, a)) }
        }
        let edges = Array(pairs)
        let limit = edges.map { e in
            Swift.max(simd_distance(start[Int(e.x)], start[Int(e.y)]), simd_distance(x[Int(e.x)], x[Int(e.y)]))
        }
        let held = shell.fixed
        let solid = obstacles
        // Each node's clearance from its triangles' longest edge as allowed.
        var reaches = [Double](repeating: 0, count: n)
        for t in shell.triangles {
            let corners = [Int(t.x), Int(t.y), Int(t.z)]
            var longest = 0.0
            for k in 0..<3 {
                let a = corners[k], b = corners[(k + 1) % 3]
                longest = Swift.max(longest, simd_distance(start[a], start[b]), simd_distance(x[a], x[b]))
            }
            for i in corners { reaches[i] = Swift.max(reaches[i], longest / 3.0.squareRoot()) }
        }
        // Nothing to drape when no node passes near a prop on its way from the start to its drawn place.
        let near = 4 * (reaches.max() ?? 0) + Self.wrapClearance
        let passes = (0..<n).contains { i in
            let low = simd_min(start[i], x[i]) - near, high = simd_max(start[i], x[i]) + near
            return solid.contains { o in
                let b = o.bounds
                return simd_reduce_max(b.lower - high) <= 0 && simd_reduce_max(low - b.upper) <= 0
            }
        }
        guard passes else { return nil }
        var clearance = [Double](repeating: 0, count: n), boxes: [(SIMD3<Double>, SIMD3<Double>)] = []
        func hold(boosts: [Double]) {
            for i in 0..<n { clearance[i] = reaches[i] * boosts[i] + Self.wrapClearance }
            let reach = clearance.max() ?? Self.wrapClearance
            boxes = solid.map { o in (o.bounds.lower - reach, o.bounds.upper + reach) }
        }
        var boosts = [Double](repeating: 1, count: n)
        hold(boosts: boosts)
        /// `p`, where node `i` moved from `q`, kept off the props.
        func keptOut(_ p: SIMD3<Double>, from q: SIMD3<Double>, _ i: Int) -> SIMD3<Double> {
            var p = p
            for (o, obstacle) in solid.enumerated()
            where simd_reduce_max(boxes[o].0 - p) <= 0 && simd_reduce_max(p - boxes[o].1) <= 0 {
                guard let hit = obstacle.nearest(to: p, offset: .zero, limit: clearance[i]) else { continue }
                if hit.inside, let back = obstacle.nearest(to: q, offset: .zero, limit: .infinity), !back.inside,
                   simd_length(q - back.point) > 0 {
                    // Back out through the face it came in by, to the clearance.
                    let normal = simd_normalize(q - back.point)
                    p += normal * (simd_dot(back.point - p, normal) + clearance[i])
                    continue
                }
                let away = hit.inside ? hit.point - p : p - hit.point
                let length = simd_length(away)
                guard length > 0 else { continue }
                p = hit.point + away / length * clearance[i]
            }
            return p
        }
        var y = start
        for i in 0..<n where held[i] { y[i] = x[i] }
        var before = y
        func tighten() {
            for e in edges.indices {
                let a = Int(edges[e].x), b = Int(edges[e].y)
                let d = y[b] - y[a]
                let length = simd_length(d)
                guard length > limit[e] else { continue }
                let wa: Double = held[a] ? 0 : 1, wb: Double = held[b] ? 0 : 1
                guard wa + wb > 0 else { continue }
                let c = d * ((length - limit[e]) / length / (wa + wb))
                y[a] += wa * c
                y[b] -= wb * c
            }
        }
        for _ in 0..<Self.wrapRounds {
            before = y
            for i in 0..<n where !held[i] {
                // A tenth of the way, so the passes over the edges keep up with it.
                var d = (x[i] - y[i]) * 0.1
                let length = simd_length(d)
                if length > Self.wrapStep { d *= Self.wrapStep / length }
                y[i] = keptOut(y[i] + d, from: y[i], i)
            }
            let moved = y
            for _ in 0..<Self.wrapPasses { tighten() }
            for i in 0..<n where !held[i] && y[i] != moved[i] { y[i] = keptOut(y[i], from: moved[i], i) }
            // Strain limiting: a node whose edge the passes leave well past its limit stays where it stood when the
            // round began, so the wall does not stretch on round after round and no prop passes between its nodes.
            var back = [Bool](repeating: false, count: n)
            for e in edges.indices {
                let a = Int(edges[e].x), b = Int(edges[e].y)
                guard simd_distance(y[a], y[b]) > limit[e] * Self.wrapStretch else { continue }
                back[a] = true
                back[b] = true
            }
            for i in 0..<n where back[i] && !held[i] { y[i] = before[i] }
            var largest = 0.0
            for i in 0..<n { largest = Swift.max(largest, simd_distance(y[i], before[i])) }
            if largest < 1e-6 { break }
        }
        // A prop the wall does not keep to one side (one already across it) is not draped: no wall is found.
        var clear = false
        for _ in 0..<8 {
            let crossing = crossingNodes(y, obstacles: solid)
            if crossing.isEmpty {
                clear = true
                break
            }
            for i in crossing { boosts[i] = Swift.min(boosts[i] * 1.5, 4) }
            hold(boosts: boosts)
            for i in crossing where !held[i] { y[i] = keptOut(y[i], from: y[i], i) }
        }
        guard clear, y.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        let offset = (0..<n).reduce(0.0) { Swift.max($0, simd_distance(y[$1], x[$1])) }
        return offset > Self.wrapClearance / 10 ? y : nil
    }

    /// The nodes of the triangles of wall `y` that cross a prop: a box's or mesh's edge through one, or one's edge
    /// through a box's or mesh's face; any part of one inside a sphere.
    private func crossingNodes(_ y: [SIMD3<Double>], obstacles: [Obstacle]) -> Set<Int> {
        var nodes = Set<Int>()
        for obstacle in obstacles {
            let b = obstacle.bounds
            var features: (points: [SIMD3<Double>], edges: [(SIMD3<Double>, SIMD3<Double>)]) = ([], [])
            var faces: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] = []
            if case .box = obstacle.shape {
                features = obstacle.features(offset: .zero, near: b.lower, b.upper)
                faces = obstacle.faces(offset: .zero, near: b.lower, b.upper)
            }
            for t in shell.triangles {
                let p = y[Int(t.x)], q = y[Int(t.y)], r = y[Int(t.z)]
                let low = simd_min(p, simd_min(q, r)), high = simd_max(p, simd_max(q, r))
                guard simd_reduce_max(b.lower - high) <= 0, simd_reduce_max(low - b.upper) <= 0 else { continue }
                let hit: Bool
                switch obstacle.shape {
                case .sphere(let centre, let radius):
                    hit = simd_distance(centre, Self.closestOnTriangle(centre, p, q, r).point) < radius
                case .box:
                    hit = features.edges.contains { Self.segmentCrossesTriangle($0.0, $0.1, p, q, r) }
                        || [(p, q), (q, r), (r, p)].contains { u, v in faces.contains { Self.segmentCrossesTriangle(u, v, $0.0, $0.1, $0.2) } }
                case .mesh(let mesh):
                    hit = mesh.proximity.crosses(p, q, r)
                }
                if hit {
                    nodes.insert(Int(t.x))
                    nodes.insert(Int(t.y))
                    nodes.insert(Int(t.z))
                }
            }
        }
        return nodes
    }

    /// A confirmed loaded inner contact to keep solving from instead of resetting to a clear reference wall.
    func supportsLoadedProps(_ indices: [Int], on dent: Dent, at base: Base, obstacles: [Obstacle]) -> Bool {
        guard dent.forces.count == obstacles.count,
              indices.contains(where: { simd_dot(dent.forces[$0], obstacles[$0].load) > 0 }) else { return false }
        let context = DentContext(model: self, base: base, obstacles: obstacles)
        let places = context.placements(context.zero)
        let inside = enclosed(obstacles, by: dent.wall)
        return indices.contains { index in
            let load = obstacles[index].load
            guard inside[index], simd_dot(dent.forces[index], load) > 0,
                  let pairs = context.pairs(dent.wall, at: places, limit: Self.reach, only: index),
                  !context.hasCrossing(dent.wall, at: places, only: index) else { return false }
            return pairs.contains { simd_dot($0.g0 + $0.g1 + $0.g2, load) > 0 }
        }
    }

    /// Check the span between an enclosed prop's requested pose and the lower load-bearing pose of a wall just
    /// published. The rigid step can be waiting to fall through this span. Seed the next solve from the supported
    /// wall only if moving the unchanged current shape down can meet the same side of that wall safely.
    func canResumeRecedingSupport(_ indices: [Int], on dent: Dent, at base: Base, obstacles: [Obstacle]) -> Bool {
        guard dent.converged, dent.reached, dent.obstacles.count == obstacles.count,
              dent.shifts.count == obstacles.count, dent.forces.count == obstacles.count else { return false }
        let context = DentContext(model: self, base: base, obstacles: obstacles)
        let sides = enclosed(obstacles, by: dent.wall)
        let placements = context.placements(context.zero)
        return indices.contains { index in
            let load = obstacles[index].load
            let recession = dent.shifts[index]
            guard sides[index], recession > 0, simd_dot(dent.forces[index], load) > 0,
                  !context.hasCrossing(dent.wall, at: placements, only: index) else { return false }
            let down = simd_normalize(load)
            let yFromRequest = simd_dot(obstacles[index].probe - dent.obstacles[index].probe, down)
            let distance = recession - yFromRequest
            guard distance > 0, distance <= recession + Self.rest else { return false }
            var lower = placements
            lower[index] = .init(shift: distance * down)
            let seated = obstacles[index].placed(lower[index])
            guard enclosed([seated], by: dent.wall).first == true,
                  let pairs = context.pairs(dent.wall, at: lower, limit: Self.reach, only: index),
                  !context.hasCrossing(dent.wall, at: lower, only: index) else { return false }
            return pairs.contains { simd_dot($0.g0 + $0.g1 + $0.g2, load) > 0 }
        }
    }

    /// The dented equilibrium for `obstacles` at `base`, starting from `start`'s dent if given. Clear props let the
    /// wall return to its reference shape unless it still supports an enclosed prop. `budget` bounds the solve and its
    /// retries in seconds. At that limit the solver returns its last contact-safe iterate. A start that fails (one from
    /// another gas leading the wall through itself here) is dropped once for the contact-free wall.
    ///
    /// Only the rolled lip is held (BX-53): the neck is solved with the rest of the wall, and the balloon bends over on it
    /// into the props and `floor`, all barriers in the same energy, as gas and latex hold it. Pressed square on its top a
    /// balloon sinks onto it as symmetrically as it started, and Newton keeps that symmetry (its steps follow the
    /// gradient); a real one is never quite square and bends over to one side. So a dent that moves the wall much farther
    /// than the props reach into it (`giveRatio`), the sign of the balloon starting to bend, is solved again from a start
    /// leant off the lip (`DentContext.leaning`), as path-following solvers perturb a symmetric state to leave it for the
    /// branch it is unstable to; once leant, solves carrying on from it are not leant again. The wall's contact with itself
    /// keeps it from folding through itself; the only wall refused is one a start still brings through itself (BX-55).
    /// `leaning` starts the first try leant (a reference solve for a dent that was).
    func solve(base: Base, obstacles: [Obstacle], floor: Floor? = nil, start: Dent? = nil, budget: Double = .infinity,
               driving: Double? = nil, tolerance: Double = 1e-6, leaning: Bool = false,
               continuesSupport: Bool = false, stop: (() -> Bool)? = nil) throws -> Dent? {
        try solve(base: base, obstacles: obstacles, floor: floor, start: start, budget: budget, driving: driving,
                  tolerance: tolerance, leaning: leaning, continuesSupport: continuesSupport, stop: stop, fineWall: nil)
    }

    func solve(base: Base, obstacles: [Obstacle], floor: Floor? = nil, start: Dent? = nil, budget: Double = .infinity,
               driving: Double? = nil, tolerance: Double = 1e-6, leaning: Bool = false,
               continuesSupport: Bool = false, stop: (() -> Bool)? = nil, fineWall: FineWallCheck?) throws -> Dent? {
        // The tries share the time limit. One that drives a prop in from outside the wall (none of the wall last solved
        // reaches it) may take up to `driving` instead: a short limit would stop it each time on the way in, and the next
        // solve would back the prop out again. `stop` ends the solve at its next step with the iterate it has (a newer
        // request supersedes it), and no further try follows.
        let began = Date()
        let deadline = began.addingTimeInterval(budget), driveDeadline = began.addingTimeInterval(Swift.max(budget, driving ?? budget))
        // A wall around a prop (BX-50) is not tried afresh from the undented wall, which would have the prop outside; it
        // holds the prop from within, with nothing to bend over on.
        let wraps = start.map { enclosed(obstacles, by: $0.wall).contains(true) } ?? false
        var shortenedFineWallStep = false
        let checking: FineWallCheck? = fineWall.map { check in
            { step, afterCrossing in
                let decision = check(step, afterCrossing)
                if decision == .newCrossing { shortenedFineWallStep = true }
                return decision
            }
        }
        func checked(_ start: Dent?, leaning: Bool) throws -> Dent? {
            let left = deadline.timeIntervalSinceNow, driveLeft = driveDeadline.timeIntervalSinceNow
            guard driveLeft > 0 else { throw Failure.noEquilibrium }
            if leaning && left <= 0 { return nil }
            guard var dent = try solveOnce(base: base, obstacles: obstacles, floor: floor, start: start, budget: left,
                                           driving: driveLeft, tolerance: tolerance, leanDeadline: leaning ? deadline : nil,
                                           continuesSupport: continuesSupport,
                                           stop: stop, fineWall: checking) else {
                return nil
            }
            if !enclosed(dent.obstacles, by: dent.wall).contains(true) && crossesItself(dent, base: base) {
                throw Failure.givesWay
            }
            dent.loose = leaning || start?.loose == true
            return dent
        }
        if leaning {
            if let bent = try checked(start, leaning: true) { return bent }
            return try checked(start, leaning: false)
        }
        do {
            guard let dent = try checked(start, leaning: false) else { return nil }
            guard base.localForces.isEmpty, !wraps, !dent.loose, !shortenedFineWallStep, !(stop?() ?? false),
                  dent.depth > Self.giveRatio * reach(into: dent, base: base) + Self.giveSlack else {
                return dent
            }
            // Bending over: leant from where it got, kept as it was if the leant try fails.
            if case .some(.some(let bent)) = try? checked(dent, leaning: true) { return bent }
            return dent
        } catch Failure.slides {
            throw Failure.slides
        } catch {
            if wraps || start == nil || shortenedFineWallStep || stop?() == true { throw error }
            return try checked(nil, leaning: false)
        }
    }

    private func solveOnce(base: Base, obstacles: [Obstacle], floor: Floor?, start: Dent?, budget: Double, driving: Double,
                           tolerance: Double, leanDeadline: Date?, continuesSupport: Bool,
                           stop: (() -> Bool)?, fineWall: FineWallCheck?) throws -> Dent? {
        guard !obstacles.isEmpty || !base.localForces.isEmpty else { return nil }
        let damping = start?.damping ?? 0
        let plain = DentContext(model: self, base: base, obstacles: obstacles, floor: floor)
        // Which props the wall last shown encloses (BX-50): a start must keep each on its side. A start that only keeps
        // clear of the props could otherwise have the wall pass a prop inside it as the gas goes out, a step too long.
        let sides = start.map { enclosed(obstacles, by: $0.wall) } ?? []
        func keepsSides(_ s: DentContext.State, in context: DentContext) -> Bool {
            sides.isEmpty || enclosed(obstacles, by: context.positions(s).y, placed: context.placements(s)) == sides
        }
        guard !base.localForces.isEmpty || continuesSupport || !plain.clearWithoutDent()
                || !keepsSides(plain.zero, in: plain) else { return nil }
        // A loaded prop presses only where the wall is under it: one that meets the contact-free wall more from the side
        // than from below (leaning on it from the floor) would slide down it, and is left to the rigid step at once. One
        // inside the wall (BB-D52) is met from every side as the wall closes on it, and stays in.
        let inside = sides.isEmpty ? enclosed(obstacles, by: base.drawn) : sides
        if let near = plain.pairs(base.drawn, at: [Placement](repeating: Placement(), count: obstacles.count),
                                  limit: ShellDent.reach + 0.002) {
            for (o, obstacle) in obstacles.enumerated() where obstacle.load != .zero && !inside[o] {
                let support = near.filter { $0.obstacle == o }.reduce(SIMD3<Double>.zero) { $0 - simd_normalize($1.g0 + $1.g1 + $1.g2) }
                if simd_length(support) > 0, simd_dot(simd_normalize(support), -simd_normalize(obstacle.load)) < 0.5 {
                    throw Failure.slides
                }
            }
        }
        let state = plain.state(from: start)
        // A bend retry must adopt an admissible perturbation and solve from it. Without a step, only an already
        // equilibrated perturbation is a result; the caller otherwise keeps the wall that prompted the retry.
        if let leanDeadline {
            guard leanDeadline.timeIntervalSinceNow > 0, stop?() != true else { return nil }
            let leant = plain.leaning(state)
            guard leant.dent != state.dent, plain.admits(leant), keepsSides(leant, in: plain) else { return nil }
            let remaining = leanDeadline.timeIntervalSinceNow
            guard remaining > 0, stop?() != true else { return nil }
            countProfiled("start: same dent", 1)
            let bent = try plain.run(from: leant, budget: remaining, tolerance: tolerance, damping: damping, stop: stop)
            guard bent.converged || zip(bent.wall, plain.drawnPositions(leant)).contains(where: { $0.0 != $0.1 })
            else { return nil }
            return bent
        }
        if plain.admits(state), keepsSides(state, in: plain) {
            countProfiled("start: same dent", 1)
            let sameWall = fineWall != nil && start.map { $0.reached && plain.drawnPositions(state) == $0.wall } == true
            return try plain.run(from: state, budget: budget, tolerance: tolerance, damping: damping,
                                 stop: stop, fineWall: sameWall ? fineWall : nil)
        }
        // At a new gas the same dent may reach into the props (the wall grew into them), and a prop moved since may
        // reach into the last wall. The predicted start keeps the wall where it stood near the props, moved along with
        // a prop that moved, and carries the dent with the base elsewhere; failing that, the last dented wall where it
        // stood cleared the props where they were, as each IPC step starts from the last intersection-free state.
        // A start whose drive was cut short (`Dent.reached`) is carried on as a drive: predicting would move the wall by
        // all the prop has still to go at once.
        if let start, start.reached {
            let predicted = plain.state(predicting: start)
            if plain.admits(predicted), keepsSides(predicted, in: plain) {
                countProfiled("start: predicted", 1)
                return try plain.run(from: predicted, budget: budget, tolerance: tolerance, damping: damping, stop: stop)
            }
            let held = plain.state(holding: start)
            if plain.admits(held), keepsSides(held, in: plain) {
                countProfiled("start: same wall", 1)
                return try plain.run(from: held, budget: budget, tolerance: tolerance, damping: damping, stop: stop)
            }
        }
        // A prop the wall passes into starts backed out and is driven in: from where it was at the last solve, which
        // that dent cleared, or else out along the wall's normal.
        func drive(_ moves: [SIMD3<Double>]) throws -> Dent? {
            // A loaded prop already slides along its load, and starts back along it as far as it moved that way; a body
            // moves freely and starts backed out by the whole move, which its inertia then takes back.
            let backed = DentContext(model: self, base: base, obstacles: obstacles, floor: floor,
                                     backed: obstacles.indices.map { obstacles[$0].isHeld ? moves[$0] : .zero })
            for var backedState in [backed.state(from: start)] + (start.map { [backed.state(holding: $0)] } ?? []) {
                for (o, unknown) in backed.shiftUnknown.enumerated() where unknown >= 0 && moves[o] != .zero {
                    let k = unknown - backed.nodeUnknowns
                    if obstacles[o].body != nil {
                        for r in 0..<3 { backedState.shifts[k + r] = -moves[o][r] }
                        continue
                    }
                    let along = obstacles[o].load == .zero ? simd_length(moves[o]) : Swift.max(0, simd_dot(moves[o], backed.directions[o]))
                    backedState.shifts[k] = -along
                }
                if backed.admits(backedState), keepsSides(backedState, in: backed) {
                    countProfiled("start: prop driven in", 1)
                    return try backed.run(from: backedState, budget: driving, tolerance: tolerance, damping: damping, stop: stop)
                }
            }
            return nil
        }
        if let start, start.obstacles.count == obstacles.count {
            let moves = obstacles.indices.compactMap { obstacles[$0].translation(from: start.obstacles[$0]) }
            if moves.count == obstacles.count, let dent = try drive(moves) { return dent }
        }
        countProfiled("start: backed out", 1)
        guard let backing = plain.backing(state), let dent = try drive(backing) else { throw Failure.crossing }
        return dent
    }

    // MARK: Geometry

    /// The point of triangle abc nearest `p` and its barycentric weights (Ericson, Real-Time Collision Detection 5.1.5).
    static func closestOnTriangle(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>)
        -> (point: SIMD3<Double>, weights: SIMD3<Double>) {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0 && d2 <= 0 { return (a, [1, 0, 0]) }
        let bp = p - b
        let d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0 && d4 <= d3 { return (b, [0, 1, 0]) }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 {
            let v = d1 / (d1 - d3)
            return (a + v * ab, [1 - v, v, 0])
        }
        let cp = p - c
        let d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0 && d5 <= d6 { return (c, [0, 0, 1]) }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 {
            let w = d2 / (d2 - d6)
            return (a + w * ac, [1 - w, 0, w])
        }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
            let w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
            return (b + w * (c - b), [0, 1 - w, w])
        }
        let denominator = 1 / (va + vb + vc)
        let v = vb * denominator, w = vc * denominator
        return (a + ab * v + ac * w, [1 - v - w, v, w])
    }

    /// Closest points of segments p0p1 and q0q1 as parameters along each (Ericson 5.1.9).
    static func closestOnSegments(_ p0: SIMD3<Double>, _ p1: SIMD3<Double>, _ q0: SIMD3<Double>, _ q1: SIMD3<Double>)
        -> (s: Double, t: Double) {
        let d1 = p1 - p0, d2 = q1 - q0, r = p0 - q0
        let a = simd_dot(d1, d1), e = simd_dot(d2, d2), f = simd_dot(d2, r)
        let epsilon = 1e-30
        if a <= epsilon && e <= epsilon { return (0, 0) }
        var s: Double, t: Double
        if a <= epsilon {
            s = 0
            t = Swift.min(Swift.max(f / e, 0), 1)
        } else {
            let c = simd_dot(d1, r)
            if e <= epsilon {
                t = 0
                s = Swift.min(Swift.max(-c / a, 0), 1)
            } else {
                let b = simd_dot(d1, d2)
                let denominator = a * e - b * b
                s = denominator > 1e-14 * a * e ? Swift.min(Swift.max((b * f - c * e) / denominator, 0), 1) : 0
                t = (b * s + f) / e
                if t < 0 {
                    t = 0
                    s = Swift.min(Swift.max(-c / a, 0), 1)
                } else if t > 1 {
                    t = 1
                    s = Swift.min(Swift.max((b - c) / a, 0), 1)
                }
            }
        }
        return (s, t)
    }

    /// Whether segment pq passes through the interior of triangle abc (Möller–Trumbore).
    static func segmentCrossesTriangle(_ p: SIMD3<Double>, _ q: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>,
                                       _ c: SIMD3<Double>) -> Bool {
        let direction = q - p, e1 = b - a, e2 = c - a
        let h = simd_cross(direction, e2)
        let det = simd_dot(e1, h)
        guard abs(det) > 1e-30 else { return false }
        let inverse = 1 / det
        let s = p - a
        let u = inverse * simd_dot(s, h)
        guard u >= 0, u <= 1 else { return false }
        let qv = simd_cross(s, e1)
        let v = inverse * simd_dot(direction, qv)
        guard v >= 0, u + v <= 1 else { return false }
        let t = inverse * simd_dot(e2, qv)
        return t >= 0 && t <= 1
    }

    /// The first time in `from…to` at which four points moving as `x + t·v` lie in one plane with `apart(t)` (their
    /// primitives' distance) under a nanometre, nil if none: a point can pass through a triangle, or an edge through an
    /// edge, only where the four are coplanar, a root of a cubic in t (Provot 1997). The cubic is cut where it turns
    /// (its derivative's roots) and each piece that changes sign bisected; a touch without a change of sign passes no
    /// sheet through the other. A prop pair needs no such check: a prop is solid, and a node a step takes into it fails
    /// the step's energy.
    static func firstCoplanar(_ x0: SIMD3<Double>, _ x1: SIMD3<Double>, _ x2: SIMD3<Double>, _ x3: SIMD3<Double>,
                              _ v0: SIMD3<Double>, _ v1: SIMD3<Double>, _ v2: SIMD3<Double>, _ v3: SIMD3<Double>,
                              from: Double, to: Double, apart: (Double) -> Double) -> Double? {
        guard to > from else { return nil }
        let u1 = x1 - x0, u2 = x2 - x0, u3 = x3 - x0, w1 = v1 - v0, w2 = v2 - v0, w3 = v3 - v0
        func det(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double { simd_dot(a, simd_cross(b, c)) }
        let c0 = det(u1, u2, u3)
        let c1 = det(w1, u2, u3) + det(u1, w2, u3) + det(u1, u2, w3)
        let c2 = det(w1, w2, u3) + det(w1, u2, w3) + det(u1, w2, w3)
        let c3 = det(w1, w2, w3)
        func f(_ t: Double) -> Double { ((c3 * t + c2) * t + c1) * t + c0 }
        func touches(_ t: Double) -> Bool { apart(t) < 1e-9 }
        // The turning points 3·c3·t² + 2·c2·t + c1 = 0 (the stable quadratic formula).
        var cuts = [from]
        let a = 3 * c3, b = 2 * c2
        if a != 0 {
            let discriminant = b * b - 4 * a * c1
            if discriminant >= 0 {
                let q = -0.5 * (b + (b >= 0 ? 1 : -1) * discriminant.squareRoot())
                for t in [q / a, q != 0 ? c1 / q : from].sorted() where t > from && t < to { cuts.append(t) }
            }
        } else if b != 0, -c1 / b > from, -c1 / b < to {
            cuts.append(-c1 / b)
        }
        cuts.append(to)
        for k in 0..<(cuts.count - 1) {
            var low = cuts[k], high = cuts[k + 1]
            let fl = f(low), fh = f(high)
            if fl == 0 {
                if touches(low) { return low }
                continue
            }
            if fh == 0 {
                if touches(high) { return high }
                continue
            }
            guard (fl < 0) != (fh < 0) else { continue }
            for _ in 0..<100 {
                let middle = 0.5 * (low + high)
                guard middle > low, middle < high else { break }
                if (f(middle) < 0) == (fl < 0) { low = middle } else { high = middle }
            }
            if touches(low) || touches(high) { return low }
        }
        return nil
    }

    /// The clamped log barrier and its first two derivatives, zero from `reach` on.
    @inline(__always)
    static func barrier(_ d: Double) -> (value: Double, first: Double, second: Double) {
        let h = reach
        guard d < h else { return (0, 0, 0) }
        let l = Foundation.log(d / h), e = d - h
        return (-e * e * l, -2 * e * l - e * e / d, -2 * l - 4 * e / d + e * e / (d * d))
    }
}


extension ShellDent {
    /// The Gent energy of triangle `t` with its nodes at p0, p1, p2 (as `InflationShell` has it, past Gent's limit as
    /// `GentTail`); nil for a flipped triangle.
    func elasticEnergy(_ t: Int, _ p0: SIMD3<Double>, _ p1: SIMD3<Double>, _ p2: SIMD3<Double>) -> Double? {
        let a = wa[t], b = wb[t]
        let f0 = a.x * p0 + a.y * p1 + a.z * p2, f1 = b.x * p0 + b.y * p1 + b.z * p2
        let c11 = simd_dot(f0, f0), c22 = simd_dot(f1, f1), c12 = simd_dot(f0, f1)
        let j = c11 * c22 - c12 * c12
        guard j > 1e-18 else { return nil }
        return scale[t] * 0.5 * shell.limit * GentTail.log(1 - (c11 + c22 + 1 / j - 3) / shell.limit).value
    }

    /// The same with its gradient over the three nodes and, into `hessian` when given, its nine 3×3 blocks by node pair
    /// (row node × 3 + column node), `filtered` positive semidefinite. When `local` is given, only blocks with
    /// `local[n] >= 0 && local[m] >= 0 && local[n] >= local[m]` are computed.
    func elastic(_ t: Int, _ p0: SIMD3<Double>, _ p1: SIMD3<Double>, _ p2: SIMD3<Double>,
                 hessian: UnsafeMutablePointer<simd_double3x3>?, filtered: Bool = false,
                 local: SIMD3<Int>? = nil)
        -> (Double, SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)? {
        let limit = shell.limit
        let a = wa[t], b = wb[t]
        let f0 = a.x * p0 + a.y * p1 + a.z * p2, f1 = b.x * p0 + b.y * p1 + b.z * p2
        let c11 = simd_dot(f0, f0), c22 = simd_dot(f1, f1), c12 = simd_dot(f0, f1)
        let j = c11 * c22 - c12 * c12
        guard j > 1e-18 else { return nil }
        let g = GentTail.log(1 - (c11 + c22 + 1 / j - 3) / limit)
        let s = scale[t]
        let energy = s * 0.5 * limit * g.value
        let w1 = s * -0.5 * g.first, w2 = s * 0.5 * g.second / limit
        let jj = j * j
        // I1 against (C11, C22, C12).
        let di = SIMD3<Double>(1 - c22 / jj, 1 - c11 / jj, 2 * c12 / jj)
        // dC/dxₙ for C11, C22, C12, as a matrix's columns, and dI1/dxₙ.
        let d0 = simd_double3x3(columns: (2 * a.x * f0, 2 * b.x * f1, a.x * f1 + b.x * f0))
        let d1 = simd_double3x3(columns: (2 * a.y * f0, 2 * b.y * f1, a.y * f1 + b.y * f0))
        let d2 = simd_double3x3(columns: (2 * a.z * f0, 2 * b.z * f1, a.z * f1 + b.z * f0))
        let g0 = d0 * di, g1 = d1 * di, g2 = d2 * di
        if let hessian {
            let dj = SIMD3<Double>(c22, c11, -2 * c12)
            var hi = simd_double3x3(columns: (dj * dj.x, dj * dj.y, dj * dj.z)) * (2 / (jj * j))
            hi[1][0] -= 1 / jj
            hi[0][1] -= 1 / jj
            hi[2][2] += 2 / jj
            // The Hessian is the constitutive part ∂C/∂x · (w2·∇I1∇I1ᵀ + w1·∂²I1/∂C²) · ∂C/∂xᵀ, positive semidefinite (w1
            // and w2 are positive, and 1/J is convex in C), plus the initial-stress part w1·(S ⊗ I) over the triangle's
            // two directions, S = 2(I − C⁻¹/J). Under compression (a fold squeezed flat, a triangle crushed against a
            // prop) S has a negative principal stress whose curvature can outweigh the membrane's a millionfold, and the
            // damping it calls for (BB-D37) stalls the whole wall. Filtered, S's negative principal stresses take their
            // absolute values, which makes the triangle's Hessian positive semidefinite as projected Newton makes each
            // element's (Teran et al. 2005, as IPC does), with absolute-value rather than zero filtering (Chen et al.
            // 2024), so a slack triangle keeps a stiffness and a step does not run off along it: the gradient stays
            // exact, and a triangle in tension is unchanged.
            var s11 = 2 * di.x, s22 = 2 * di.y, s12 = di.z
            if filtered, !(s11 + s22 >= 0 && s11 * s22 - s12 * s12 >= 0) {
                let mean = (s11 + s22) / 2, radius = ((s11 - s22) * (s11 - s22) / 4 + s12 * s12).squareRoot()
                let top = mean + radius
                // The eigenvector of the larger eigenvalue, from the better-conditioned row.
                let e = s11 >= s22 ? SIMD2(top - s22, s12) : SIMD2(s12, top - s11)
                if top <= 0 || simd_length(e) == 0 {
                    (s11, s22, s12) = (-s11, -s22, -s12)
                } else {
                    let u = simd_normalize(e), flipped = radius - mean
                    (s11, s22, s12) = (top * u.x * u.x + flipped * (1 - u.x * u.x), top * u.y * u.y + flipped * (1 - u.y * u.y),
                                       (top - flipped) * u.x * u.y)
                }
            }
            for n in 0..<3 {
                if let local, local[n] < 0 { continue }
                let dn = pick(n, d0, d1, d2), gn = pick(n, g0, g1, g2)
                let dni = dn * hi
                for m in 0..<3 {
                    if let local, local[m] < 0 || local[n] < local[m] { continue }
                    let dm = pick(m, d0, d1, d2), gm = pick(m, g0, g1, g2)
                    let sw = s11 * a[n] * a[m] + s22 * b[n] * b[m] + s12 * (a[n] * b[m] + b[n] * a[m])
                    let outer = simd_double3x3(columns: (gn * gm.x, gn * gm.y, gn * gm.z))
                    hessian[3 * n + m] = w2 * outer + w1 * (dni * dm.transpose + sw * matrix_identity_double3x3)
                }
            }
        }
        return (energy, w1 * g0, w1 * g1, w1 * g2)
    }
}

// MARK: - One solve

/// The `i`th of three, without an array.
@inline(__always) private func pick<T>(_ i: Int, _ a: T, _ b: T, _ c: T) -> T { i == 0 ? a : i == 1 ? b : c }

/// Sparse lower-triangular pattern over a region's node unknowns (three per node) and the props' own unknowns: a block
/// per prop, one row for a slide, six for a body (BB-D39).
private struct Pattern {
    let columnStarts: [Int]
    let rowIndices: [Int32]
    let diagonal: [Int]
    /// Per local node, its neighbours with higher local numbers, sorted.
    let upper: [[Int32]]
    let nodeUnknowns: Int
    let unknownCount: Int
    let shiftRows: Int

    init(region: [Int], local: [Int32], neighbours: [[Int32]], blocks: [Int]) {
        let count = region.count
        let shiftRows = blocks.reduce(0, +)
        var upper = [[Int32]](repeating: [], count: count)
        for (k, i) in region.enumerated() {
            upper[k] = neighbours[i].compactMap { j in local[Int(j)] > Int32(k) ? local[Int(j)] : nil }.sorted()
        }
        self.upper = upper
        nodeUnknowns = 3 * count
        unknownCount = nodeUnknowns + shiftRows
        self.shiftRows = shiftRows
        var starts = [0], rows: [Int32] = [], diagonal: [Int] = []
        for k in 0..<count {
            for c in 0..<3 {
                diagonal.append(rows.count)
                for r in c..<3 { rows.append(Int32(3 * k + r)) }
                for j in upper[k] { for r in 0..<3 { rows.append(3 * j + Int32(r)) } }
                for m in 0..<shiftRows { rows.append(Int32(nodeUnknowns + m)) }
                starts.append(rows.count)
            }
        }
        // A pair touches one prop, so props' unknowns couple within their own block only.
        var first = 0
        for size in blocks {
            for r in 0..<size {
                diagonal.append(rows.count)
                for q in r..<size { rows.append(Int32(nodeUnknowns + first + q)) }
                starts.append(rows.count)
            }
            first += size
        }
        columnStarts = starts
        rowIndices = rows
        self.diagonal = diagonal
    }

    /// A pattern extending `base` with extra node couplings `links` (`UInt64(k) << 32 | j`), without rebuilding `upper`
    /// for untouched nodes or growing `rows` without capacity.
    init(base: Pattern, links: Set<UInt64>) {
        var upper = base.upper
        var added = 0
        for link in links {
            let rawA = Int(link >> 32), rawB = Int(link & 0xFFFF_FFFF)
            let lo = Swift.min(rawA, rawB), hi = Int32(Swift.max(rawA, rawB))
            guard lo < Int(hi) else { continue }
            var list = upper[lo]
            var low = 0, high = list.count
            while low < high {
                let middle = (low + high) / 2
                if list[middle] < hi { low = middle + 1 } else { high = middle }
            }
            if low == list.count || list[low] != hi {
                list.insert(hi, at: low)
                upper[lo] = list
                added += 1
            }
        }
        self.upper = upper
        let count = upper.count
        let nodeUnknowns = base.nodeUnknowns
        let unknownCount = base.unknownCount
        let shiftRows = base.shiftRows
        self.nodeUnknowns = nodeUnknowns
        self.unknownCount = unknownCount
        self.shiftRows = shiftRows
        var starts: [Int] = []
        starts.reserveCapacity(unknownCount + 1)
        starts.append(0)
        var rows: [Int32] = []
        rows.reserveCapacity(base.rowIndices.count + 9 * added)
        var diagonal: [Int] = []
        diagonal.reserveCapacity(unknownCount)
        for k in 0..<count {
            let up = upper[k]
            for c in 0..<3 {
                diagonal.append(rows.count)
                for r in c..<3 { rows.append(Int32(3 * k + r)) }
                for j in up {
                    let rowBase = 3 * j
                    rows.append(rowBase)
                    rows.append(rowBase + 1)
                    rows.append(rowBase + 2)
                }
                for m in 0..<shiftRows { rows.append(Int32(nodeUnknowns + m)) }
                starts.append(rows.count)
            }
        }
        if shiftRows > 0 {
            for column in nodeUnknowns..<unknownCount {
                diagonal.append(rows.count)
                for s in base.columnStarts[column]..<base.columnStarts[column + 1] {
                    rows.append(base.rowIndices[s])
                }
                starts.append(rows.count)
            }
        }
        columnStarts = starts
        rowIndices = rows
        self.diagonal = diagonal
    }

    /// Position of local node `k` among `upper[j]`.
    func neighbourIndex(_ k: Int, below j: Int) -> Int {
        let list = upper[j]
        var low = 0, high = list.count - 1
        while low < high {
            let middle = (low + high) / 2
            if list[middle] < Int32(k) { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Whether local nodes `k` and `m` (k > m) have their blocks in the pattern.
    func joins(_ k: Int, _ m: Int) -> Bool {
        let list = upper[m]
        return !list.isEmpty && list[neighbourIndex(k, below: m)] == Int32(k)
    }

    /// The value slot of (row, column), row ≥ column; two props' unknowns only within one block.
    @inline(__always)
    func slot(_ row: Int, _ column: Int) -> Int {
        let start = columnStarts[column]
        if column >= nodeUnknowns { return start + row - column }
        let j = column / 3, c = column % 3
        if row >= nodeUnknowns { return start + (3 - c) + 3 * upper[j].count + (row - nodeUnknowns) }
        let k = row / 3, r = row % 3
        if k == j { return start + r - c }
        return start + (3 - c) + 3 * neighbourIndex(k, below: j) + r
    }
}

#if DENT_PROFILE
private let dentProfileLock = NSLock()
nonisolated(unsafe) private var dentProfile: [String: Double] = [:]
@inline(__always) func profiled<T>(_ key: String, _ body: () -> T) -> T {
    let t = Date(); let r = body(); let d = Date().timeIntervalSince(t)
    dentProfileLock.withLock { dentProfile[key, default: 0] += d }
    return r
}
func countProfiled(_ key: String, _ amount: Double) { dentProfileLock.withLock { dentProfile[key, default: 0] += amount } }
/// The seconds spent per key since the last call, and counts.
func takeDentProfile() -> [String: Double] { dentProfileLock.withLock { let p = dentProfile; dentProfile = [:]; return p } }
#else
@inline(__always) func profiled<T>(_ key: String, _ body: () -> T) -> T { body() }
@inline(__always) func countProfiled(_ key: String, _ amount: Double) {}
#endif

/// LDLᵀ of a fixed pattern: symbolic once (nested-dissection order, which suits a surface mesh), numeric per step
/// into storage kept from the last (refactoring, as interactive solvers reuse a factorization's memory); with the
/// gas's rank-one term and the inertia check of `InflationShell` (at most one negative pivot, which the rank-one term
/// must lift). One solve at a time.
private final class Factorizer: @unchecked Sendable {
    private let n: Int
    private let starts: UnsafeMutablePointer<Int>
    private let rows: UnsafeMutablePointer<Int32>
    private let symbolic: SparseOpaqueSymbolicFactorization
    private var numeric: SparseOpaqueFactorization_Double?
    private let lock = NSLock()
    private var pivotsScratch: [Double]
    private var bothScratch: [Double]
    /// The elimination order the symbolic factorization took: nested dissection found here, or `given`.
    let order: [Int32]

    /// With `given`, that order is taken as it is instead of finding one (a pattern that only adds a few entries to one
    /// already ordered keeps its order: the analysis then skips the ordering, its costly part).
    init(pattern: Pattern, order given: [Int32]? = nil) {
        n = pattern.unknownCount
        pivotsScratch = [Double](repeating: 1, count: n)
        bothScratch = [Double](repeating: 0, count: 2 * n)
        starts = .allocate(capacity: pattern.columnStarts.count)
        starts.initialize(from: pattern.columnStarts, count: pattern.columnStarts.count)
        rows = .allocate(capacity: pattern.rowIndices.count)
        rows.initialize(from: pattern.rowIndices, count: pattern.rowIndices.count)
        var order = given ?? [Int32](repeating: 0, count: n)
        let (n, starts, rows) = (n, starts, rows)
        symbolic = order.withUnsafeMutableBufferPointer { buffer in
            let options = SparseSymbolicFactorOptions(control: SparseDefaultControl,
                                                      orderMethod: given == nil ? SparseOrderMetis : SparseOrderUser,
                                                      order: buffer.baseAddress, ignoreRowsAndColumns: nil,
                                                      malloc: { malloc($0) }, free: { free($0) }, reportError: nil)
            return SparseFactor(SparseFactorizationLDLTUnpivoted, Self.structure(n, starts, rows), options)
        }
        self.order = order
    }

    var analysed: Bool { symbolic.status == SparseStatusOK }
    /// Entries of the factor the analysis found.
    var fill: Int { symbolic.factorSize_Double }

    private static func structure(_ n: Int, _ starts: UnsafeMutablePointer<Int>, _ rows: UnsafeMutablePointer<Int32>)
        -> SparseMatrixStructure {
        var attributes = SparseAttributes_t()
        attributes.triangle = SparseLowerTriangle
        attributes.kind = SparseSymmetric
        return SparseMatrixStructure(rowCount: Int32(n), columnCount: Int32(n), columnStarts: starts, rowIndices: rows,
                                     attributes: attributes, blockSize: 1)
    }

    deinit {
        if let numeric { SparseCleanup(numeric) }
        SparseCleanup(symbolic)
        starts.deallocate()
        rows.deallocate()
    }

    func solve(_ values: [Double], rhs: [Double], u: [Double], alpha: Double) -> [Double]? {
        var scratchValues = values
        var step = [Double](repeating: 0, count: n)
        guard solveInto(&scratchValues, rhs: rhs, negateRhs: false, u: u, alpha: alpha, step: &step) else { return nil }
        return step
    }

    /// Numeric refactorization and rank-one Sherman–Morrison solve writing directly into `step` using preallocated
    /// scratch buffers (`pivotsScratch`, `bothScratch`) and caller-owned `values` storage.
    func solveInto(_ values: inout [Double], rhs: [Double], negateRhs: Bool, u: [Double], alpha: Double,
                   step: inout [Double]) -> Bool {
        guard symbolic.status == SparseStatusOK else { return false }
        if step.count != n { step = [Double](repeating: 0, count: n) }
        let structure = Self.structure(n, starts, rows)
        let n = n
        lock.lock()
        defer { lock.unlock() }
        return values.withUnsafeMutableBufferPointer { buffer -> Bool in
            let matrix = SparseMatrix_Double(structure: structure, data: buffer.baseAddress!)
            if numeric == nil {
                numeric = SparseFactor(symbolic, matrix)
            } else {
                SparseRefactor(matrix, &numeric!)
            }
            guard let factor = numeric, factor.status == SparseStatusOK else {
                // A failed factorization (a zero pivot) is not kept to refactor from.
                if let failed = numeric { SparseCleanup(failed) }
                numeric = nil
                return false
            }
            let d = SparseCreateSubfactor(SparseSubfactorD, factor)
            defer { SparseCleanup(d) }
            var negative = 0
            pivotsScratch.withUnsafeMutableBufferPointer { pBuf in
                let p = pBuf.baseAddress!
                for i in 0..<n { p[i] = 1 }
                SparseMultiply(d, DenseVector_Double(count: Int32(n), data: p))
                for i in 0..<n where p[i] < 0 { negative += 1 }
            }
            guard negative <= 1 else { return false }
            var ok = false
            bothScratch.withUnsafeMutableBufferPointer { bBuf in
                let b = bBuf.baseAddress!
                u.withUnsafeBufferPointer { uBuf in
                    let up = uBuf.baseAddress!
                    memcpy(b, up, n * MemoryLayout<Double>.stride)
                    rhs.withUnsafeBufferPointer { rBuf in
                        let rp = rBuf.baseAddress!
                        let dst = b + n
                        if negateRhs {
                            for i in 0..<n { dst[i] = -rp[i] }
                        } else {
                            memcpy(dst, rp, n * MemoryLayout<Double>.stride)
                        }
                    }
                    // Both right-hand sides at once.
                    SparseSolve(factor, DenseMatrix_Double(rowCount: Int32(n), columnCount: 2, columnStride: Int32(n),
                                                           attributes: SparseAttributes_t(), data: b))
                    let w = b, y = b + n
                    var uw = 0.0
                    for i in 0..<n { uw += up[i] * w[i] }
                    let denominator = 1 + alpha * uw
                    guard negative == 0 ? denominator > 0 : denominator < 0 else { return }
                    var uy = 0.0
                    for i in 0..<n { uy += up[i] * y[i] }
                    let scale = alpha * uy / denominator
                    step.withUnsafeMutableBufferPointer { sBuf in
                        let sp = sBuf.baseAddress!
                        var allFinite = true
                        for i in 0..<n {
                            let val = y[i] - scale * w[i]
                            sp[i] = val
                            if !val.isFinite { allFinite = false }
                        }
                        ok = allFinite
                    }
                }
            }
            return ok
        }
    }
}

/// The wall's contact with itself as one term of a pair's nodes (BX-53): its Gauss–Newton Hessian couples every two of
/// them, `weight` times the outer product of their gradients. Local node numbers, −1 for a node not solved for.
struct SelfTerm {
    /// Free nodes on both primitives, including corners with zero weight at the current closest points.
    var nodes: SIMD4<Int32>
    /// Only nodes with nonzero weights contribute a block to the matrix.
    var active: UInt8
    var g: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)
    var weight: Double

    func gradient(_ n: Int) -> SIMD3<Double> { n == 0 ? g.0 : n == 1 ? g.1 : n == 2 ? g.2 : g.3 }

    func contributes(_ n: Int) -> Bool { (active & (1 << n)) != 0 }
}

/// A topology's pattern with node pairs the mesh does not join coupled in (`links`, local numbers, larger first, as
/// `UInt64(k) << 32 | m`), for the wall's contact with itself (BB-D66), in elimination `order` (nil: found afresh).
private final class Coupling: @unchecked Sendable {
    let pattern: Pattern
    /// Per slot of the topology's pattern, its slot here.
    let map: [Int32]
    let links: Set<UInt64>
    let factorizer: Factorizer

    init(topology: Topology, links: Set<UInt64>, order: [Int32]?) {
        let pattern = Pattern(base: topology.pattern, links: links)
        self.pattern = pattern
        self.links = links
        // Each column's rows ascend in both patterns, and the topology's are among these.
        let base = topology.pattern
        let baseCount = base.rowIndices.count
        self.map = [Int32](unsafeUninitializedCapacity: baseCount) { buffer, initializedCount in
            for column in 0..<base.unknownCount {
                var slot = pattern.columnStarts[column]
                for s in base.columnStarts[column]..<base.columnStarts[column + 1] {
                    while pattern.rowIndices[slot] != base.rowIndices[s] { slot += 1 }
                    buffer[s] = Int32(slot)
                }
            }
            initializedCount = baseCount
        }
        factorizer = Factorizer(pattern: pattern, order: order)
    }

    /// `values` over the topology's pattern carried into `result`, adding optional diagonal damping and each
    /// self-contact term's blocks between its nodes.
    func writeValues(from values: [Double], diagonalDelta: Double, adding terms: [SelfTerm], into result: inout [Double]) {
        let count = pattern.rowIndices.count
        if result.count != count {
            result = [Double](repeating: 0, count: count)
        } else {
            _ = result.withUnsafeMutableBytes { memset($0.baseAddress!, 0, $0.count) }
        }
        result.withUnsafeMutableBufferPointer { dst in
            let out = dst.baseAddress!
            map.withUnsafeBufferPointer { mapBuf in
                values.withUnsafeBufferPointer { srcBuf in
                    let m = mapBuf.baseAddress!, s = srcBuf.baseAddress!
                    for idx in 0..<srcBuf.count { out[Int(m[idx])] = s[idx] }
                }
            }
            if diagonalDelta > 0 {
                for slot in pattern.diagonal { out[slot] += diagonalDelta }
            }
            let starts = pattern.columnStarts
            for term in terms {
                let w = term.weight
                for n in 0..<4 where term.contributes(n) {
                    let k = Int(term.nodes[n]), wgn = w * term.gradient(n)
                    for m in 0..<4 where term.contributes(m) && Int(term.nodes[m]) < k {
                        let j = Int(term.nodes[m]), gm = term.gradient(m)
                        let index = pattern.neighbourIndex(k, below: j)
                        let s0 = starts[3 * j] + 3 + 3 * index
                        out[s0] += wgn.x * gm.x
                        out[s0 + 1] += wgn.y * gm.x
                        out[s0 + 2] += wgn.z * gm.x
                        let s1 = starts[3 * j + 1] + 2 + 3 * index
                        out[s1] += wgn.x * gm.y
                        out[s1 + 1] += wgn.y * gm.y
                        out[s1 + 2] += wgn.z * gm.y
                        let s2 = starts[3 * j + 2] + 1 + 3 * index
                        out[s2] += wgn.x * gm.z
                        out[s2 + 1] += wgn.y * gm.z
                        out[s2 + 2] += wgn.z * gm.z
                    }
                }
            }
        }
    }
}

/// What solves over one region share at every gas: the region, its pattern and symbolic factorization, the triangles
/// it moves, their Hessian slots and colours. Only the mesh's connectivity enters, so a new gas reuses them.
private final class Topology: @unchecked Sendable {
    let region: [Int]
    let local: [Int32]
    /// Triangles with a node in the region; the rest keep their volume.
    let active: [Int32]
    let isActive: [Bool]
    let pattern: Pattern
    let factorizer: Factorizer
    /// The damping the last climb past a refused one ended at (BB-D50), where the next looks first; only how many
    /// factorizations a climb takes depends on it. Used with the factorizer, one solve at a time.
    var climbed = 0.0
    /// Per active triangle and node pair n·3+m with both in the region and kₙ > kₘ, kₙ's place among kₘ's upper
    /// neighbours.
    let places: [Int32]
    /// The active triangles (as indices into `active`) by colour: no two of one colour share a node.
    let colours: [[Int32]]
    private let blocks: [Int]
    private let neighbours: [[Int32]]
    private let couplingLock = NSLock()
    private var coupling: Coupling?
    /// The factor's fill under the last order found afresh (the mesh pattern's at first).
    private var orderedFill = 0

    init(model: ShellDent, region: [Int], blocks: [Int]) {
        let shell = model.shell
        let n = shell.rest.count
        self.region = region
        self.blocks = blocks
        neighbours = model.neighbours
        var local = [Int32](repeating: -1, count: n)
        for (k, i) in region.enumerated() { local[i] = Int32(k) }
        self.local = local
        var mark = [Bool](repeating: false, count: shell.triangles.count)
        var active: [Int32] = []
        for i in region { for t in model.nodeTriangles[i] where !mark[Int(t)] { mark[Int(t)] = true; active.append(t) } }
        active.sort()
        self.active = active
        isActive = mark
        let pattern = Pattern(region: region, local: local, neighbours: model.neighbours, blocks: blocks)
        self.pattern = pattern
        factorizer = Factorizer(pattern: pattern)
        orderedFill = factorizer.fill
        var places = [Int32](repeating: -1, count: 9 * active.count)
        for (a, t) in active.enumerated() {
            let tri = shell.triangles[Int(t)]
            for nn in 0..<3 {
                for m in 0..<3 {
                    let kn = Int(local[Int(tri[nn])]), km = Int(local[Int(tri[m])])
                    guard km >= 0, kn > km else { continue }
                    places[9 * a + 3 * nn + m] = Int32(pattern.neighbourIndex(kn, below: km))
                }
            }
        }
        self.places = places
        var used = [UInt64](repeating: 0, count: n)
        var colours: [[Int32]] = []
        for (a, t) in active.enumerated() {
            let tri = shell.triangles[Int(t)]
            let taken = used[Int(tri.x)] | used[Int(tri.y)] | used[Int(tri.z)]
            let colour = (~taken).trailingZeroBitCount
            precondition(colour < 64, "more than 64 triangles meet at a node")
            for k in 0..<3 { used[Int(tri[k])] |= 1 << UInt64(colour) }
            while colours.count <= colour { colours.append([]) }
            colours[colour].append(Int32(a))
        }
        self.colours = colours
    }

    /// A pattern joining the nodes with nonzero weight in each of `terms` (BB-D66). Reuse the previous pattern as long
    /// as it covers those links. When expanding it, keep a bounded number of previous links and leave room for the
    /// remaining corners of the active primitives. Nil without terms, or when the analysis fails.
    ///
    /// A new pattern keeps the last one's elimination order (at first the mesh pattern's), so only the cheap part of the
    /// analysis is redone; a fresh ordering costs about a factorization (BB-D57). Where the kept order fills the factor
    /// more than a fifth past what the last fresh ordering gave (a fold pressed together couples nodes far apart in it,
    /// up to 1.8 times the mesh's fill), the pattern is ordered afresh, as the contact set moves on.
    func coupling(for terms: [SelfTerm]) -> Coupling? {
        guard !terms.isEmpty else { return nil }
        couplingLock.lock()
        defer { couplingLock.unlock() }
        func hasMissingLink(from current: Coupling) -> Bool {
            let p = current.pattern
            for term in terms {
                for n in 0..<4 where term.contributes(n) {
                    let k = Int(term.nodes[n])
                    for m in 0..<4 where term.contributes(m) && Int(term.nodes[m]) < k {
                        if !p.joins(k, Int(term.nodes[m])) { return true }
                    }
                }
            }
            return false
        }
        func linksMissingFromMesh() -> Set<UInt64> {
            var found = Set<UInt64>()
            for term in terms {
                for n in 0..<4 where term.contributes(n) {
                    let k = Int(term.nodes[n])
                    for m in 0..<4 where term.contributes(m) && Int(term.nodes[m]) < k {
                        let j = Int(term.nodes[m])
                        guard !pattern.joins(k, j) else { continue }
                        found.insert(UInt64(k) << 32 | UInt64(j))
                    }
                }
            }
            return found
        }
        if let coupling, !hasMissingLink(from: coupling) { return coupling }
        let needed = linksMissingFromMesh()
        let linkLimit = 3 * needed.count + 256
        let kept = coupling.map { $0.links.union(needed) } ?? needed
        var links = kept.count <= linkLimit ? kept : needed
        if links.count < linkLimit {
            // The closest point may move from a corner to the rest of the same face on the next iteration.
            prefill: for term in terms {
                for n in 0..<4 where term.nodes[n] >= 0 {
                    let k = Int(term.nodes[n])
                    for m in 0..<4 where term.nodes[m] >= 0 && Int(term.nodes[m]) < k {
                        let j = Int(term.nodes[m])
                        guard !pattern.joins(k, j) else { continue }
                        links.insert(UInt64(k) << 32 | UInt64(j))
                        if links.count == linkLimit { break prefill }
                    }
                }
            }
        }
        var made = profiled("couple") {
            Coupling(topology: self, links: links, order: coupling?.factorizer.order ?? factorizer.order)
        }
        if made.factorizer.analysed, Double(made.factorizer.fill) > 1.2 * Double(orderedFill) {
            let fresh = profiled("order") { Coupling(topology: self, links: links, order: nil) }
            if fresh.factorizer.analysed, fresh.factorizer.fill < made.factorizer.fill { made = fresh }
            orderedFill = made.factorizer.fill
        }
        coupling = made.factorizer.analysed ? made : nil
        countProfiled("couplings", 1)
        return coupling
    }
}

/// What solves over one region at one base share besides its topology: each node's frame, which of the region's
/// nodes the neck holds at this gas, the volume of the wall outside the region, the mean area per node, and once
/// solved, the contact-free state's volume and leftover force.
private final class Prepared: @unchecked Sendable {
    let topology: Topology
    let farVolume: Double
    let nodeArea: Double
    /// Per local node, whether the neck holds it here: a held node keeps its row in the factorization, as an identity
    /// row with no gradient (constrained degrees of freedom kept in the system, as finite-element codes keep them), so a
    /// held set that moves with the gas does not change the pattern.
    let held: [Bool]
    let freeCount: Int
    /// The Hessian slots of held rows and columns: cleared, and their diagonals set to one.
    let clearSlots: [Int32]
    let unitSlots: [Int32]
    /// Filled by the first solve: the contact-free volume and the force the table pose leaves over.
    var restVolume = 0.0
    var balance: [Double] = []

    init(model: ShellDent, base: ShellDent.Base, topology: Topology, free: [Bool]) {
        self.topology = topology
        let triangles = model.shell.triangles
        var far = model.capVolume
        for (t, tri) in triangles.enumerated() where !topology.isActive[t] {
            far += simd_dot(base.physics[Int(tri.x)], simd_cross(base.physics[Int(tri.y)], base.physics[Int(tri.z)])) / 6
        }
        farVolume = far
        let held = topology.region.map { !free[$0] }
        self.held = held
        freeCount = held.reduce(0) { $0 + ($1 ? 0 : 1) }
        // The triangles a free node moves, as the region was before held rows.
        var area = 0.0, counted = 0
        let c0 = base.drawn
        for t in topology.active {
            let tri = triangles[Int(t)]
            guard free[Int(tri.x)] || free[Int(tri.y)] || free[Int(tri.z)] else { continue }
            area += simd_length(simd_cross(c0[Int(tri.y)] - c0[Int(tri.x)], c0[Int(tri.z)] - c0[Int(tri.x)])) / 2
            counted += 1
        }
        // About two triangles per node.
        nodeArea = area / Double(Swift.max(counted, 1)) * 2
        let pattern = topology.pattern
        func heldUnknown(_ u: Int) -> Bool { u < pattern.nodeUnknowns && held[u / 3] }
        var clear: [Int32] = [], unit: [Int32] = []
        if held.contains(true) {
            for column in 0..<pattern.unknownCount {
                for slot in pattern.columnStarts[column]..<pattern.columnStarts[column + 1] {
                    let row = Int(pattern.rowIndices[slot])
                    guard heldUnknown(row) || heldUnknown(column) else { continue }
                    clear.append(Int32(slot))
                    if row == column { unit.append(Int32(slot)) }
                }
            }
        }
        clearSlots = clear
        unitSlots = unit
    }
}

/// Region topologies in use, shared by every base: pumping changes the base each solve, not the region.
final class DentTopologies: @unchecked Sendable {
    fileprivate struct Key: Hashable {
        let region: [Int]
        /// The props' unknowns, a block per prop.
        let blocks: [Int]
    }
    private let lock = NSLock()
    private var entries: [Key: Topology] = [:]
    private var order: [Key] = []
    private var last: (region: [Int], mask: [Bool])?

    /// The nodes a solve's factorization covers, given which nodes are `free` and which the region may cover at most
    /// (`within`) or should cover when made anew (`made`): the last region while it holds every free node and nothing
    /// past `within`, else `made`. As a broad phase keeps a fattened box while its object stays inside it, the neck's
    /// edge, which moves out as the balloon fills, re-forms the region only every so often.
    func region(free: [Bool], within: [Bool], made: () -> [Int]) -> [Int] {
        if let last = lock.withLock({ last }),
           free.indices.allSatisfy({ !free[$0] || last.mask[$0] }), last.region.allSatisfy({ within[$0] }) {
            return last.region
        }
        let region = made()
        var mask = [Bool](repeating: false, count: free.count)
        for i in region { mask[i] = true }
        lock.withLock { last = (region, mask) }
        return region
    }

    fileprivate func topology(_ key: Key, make: () -> Topology) -> Topology {
        if let hit = lock.withLock({ entries[key] }) { return hit }
        let made = profiled("topology", make)
        lock.withLock {
            if entries[key] == nil {
                entries[key] = made
                order.append(key)
                if order.count > 4 { entries[order.removeFirst()] = nil }
            }
        }
        return made
    }
}

/// Per base, the prepared regions in use (one: every node but the rolled lip's).
final class DentCache: @unchecked Sendable {
    fileprivate struct Key: Hashable {
        let region: [Int]
        let blocks: [Int]
        let free: [Bool]
    }
    fileprivate struct RestBoxes: Sendable {
        let triLow: [SIMD3<Double>]
        let triHigh: [SIMD3<Double>]
        let edgeLow: [SIMD3<Double>]
        let edgeHigh: [SIMD3<Double>]
    }
    private let lock = NSLock()
    private var entries: [Key: Prepared] = [:]
    private var order: [Key] = []
    private var cachedFromMouth: [Double]?
    private var cachedRestBoxes: RestBoxes?
    /// The wall's contact with itself, shared by every solve at this base (BX-34): what `selfCandidates` keeps depends on the
    /// base alone (`base.drawn`), never on the props.
    let selfCandidates = SelfCandidates()

    fileprivate func prepared(_ key: Key, make: () -> Prepared) -> Prepared {
        lock.lock()
        defer { lock.unlock() }
        if let hit = entries[key] { return hit }
        let made = make()
        entries[key] = made
        order.append(key)
        if order.count > 3 { entries[order.removeFirst()] = nil }
        return made
    }

    fileprivate func fromMouth(drawn: [SIMD3<Double>], fixed: [Bool]) -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        if let cachedFromMouth { return cachedFromMouth }
        let mouth = drawn.indices.filter { fixed[$0] }.map { drawn[$0] }
        let result = drawn.map { p in mouth.reduce(Double.infinity) { Swift.min($0, simd_distance($1, p)) } }
        cachedFromMouth = result
        return result
    }

    fileprivate func restBoxes(drawn: [SIMD3<Double>], triangles: [SIMD3<Int32>], edges: [SIMD2<Int32>]) -> RestBoxes {
        lock.lock()
        defer { lock.unlock() }
        if let cachedRestBoxes { return cachedRestBoxes }
        let (triLow, triHigh) = SelfCandidates.triangleBoxes(drawn, triangles: triangles)
        let (edgeLow, edgeHigh) = SelfCandidates.edgeBoxes(drawn, edges: edges)
        let boxes = RestBoxes(triLow: triLow, triHigh: triHigh, edgeLow: edgeLow, edgeHigh: edgeHigh)
        cachedRestBoxes = boxes
        return boxes
    }
}

private struct DentContext {
    typealias Obstacle = ShellDent.Obstacle

    /// The dent over the region's nodes (drawn frame) and the slides.
    struct State {
        var dent: [SIMD3<Double>]
        var shifts: [Double]
    }

    struct System {
        var energy: Double
        var gradient: [Double]
        var hessian: [Double]
        var volume: Double
        var volumeGradient: [Double]
        var volumeHessian: [Double]
        var gap: Double
        var forces: [SIMD3<Double>]
        /// The floor's push on the wall along its normal, newtons (BB-D49).
        var floorPush = 0.0
        /// With the Hessian, the wall's contact with itself, whose blocks between a pair's nodes the pattern lacks.
        var selfTerms: [SelfTerm] = []
    }

    /// A barrier pair: up to three membrane nodes, ∂d over each node's drawn position, and its obstacle.
    struct Pair {
        var nodes: SIMD3<Int32>
        var g0: SIMD3<Double>
        var g1: SIMD3<Double>
        var g2: SIMD3<Double>
        var obstacle: Int
        var distance: Double
        /// For a body's pair, from its centre to the pair's point on the prop (BB-D39); zero otherwise.
        var lever = SIMD3<Double>.zero
    }

    let model: ShellDent
    let base: ShellDent.Base
    let obstacles: [Obstacle]
    let prepared: Prepared
    /// Per obstacle, its slide unknown (or −1), the slide's direction, the load along it, and the spring holding a
    /// fixed prop at its place (zero slide).
    let shiftUnknown: [Int]
    let directions: [SIMD3<Double>]
    let loads: [Double]
    let springs: [Double]
    /// The neighbour list of the wall's contact with itself (BX-53), shared by this context's copies and by the contexts of
    /// the base's other solves (`DentCache.selfCandidates`).
    let selfCandidates: SelfCandidates
    var kappa = 0.0
    /// Whether the elastic Hessian is filtered positive semidefinite (`ShellDent.elastic`): from the first step of a
    /// solve whose unfiltered matrix the factorization refuses (`run`).
    var filtered = false
    /// The volume of props inside the wall (BX-50), which the gas does not fill: the assembled volume is the gas's.
    var insideVolume = 0.0
    var topology: Topology { prepared.topology }
    var region: [Int] { prepared.topology.region }
    var local: [Int32] { prepared.topology.local }
    var active: [Int32] { prepared.topology.active }
    var pattern: Pattern { prepared.topology.pattern }
    var nodeUnknowns: Int { prepared.topology.pattern.nodeUnknowns }

    /// Per obstacle, a body moved over the step (BB-D39); its six unknowns are its centre's move and its turn.
    let bodies: [ShellDent.Obstacle.Body?]
    /// The floor (BB-D49), and the region's nodes it holds up: those that move and stand above it without a dent.
    let floor: ShellDent.Floor?
    let grounded: [Int32]

    /// A fixed prop's spring, newtons per metre: about a micrometre off its place under ten newtons.
    static let spring = 1e7

    /// The free nodes are every node but the rolled lip's (`InflationShell.fixed`, BX-53), and the factorized region
    /// holds them all, the same for every solve. A free prop slides along its load; a fixed prop with a `backed` move
    /// (into the wall, the length how far it starts backed out) slides along it too, held at its place by a stiff spring,
    /// so it can start clear of the wall and be driven in (moving boundary conditions as IPC has them). A body (BB-D39)
    /// moves and turns freely, six unknowns of its own, coupled to the wall's through the contact pairs only.
    init(model: ShellDent, base: ShellDent.Base, obstacles: [Obstacle], floor: ShellDent.Floor? = nil,
         backed: [SIMD3<Double>] = []) {
        let shell = model.shell
        let backed = backed.isEmpty ? [SIMD3<Double>](repeating: .zero, count: obstacles.count) : backed
        let n = shell.rest.count
        let free = shell.fixed.map { !$0 }
        let region = model.topologies.region(free: free, within: free) { (0..<n).filter { free[$0] } }
        let bodies = obstacles.map(\.body)
        let unknowns = obstacles.indices.map { o in
            bodies[o] != nil ? 6 : obstacles[o].load != .zero || backed[o] != .zero ? 1 : 0
        }
        let blocks = unknowns.filter { $0 > 0 }
        prepared = base.cache.prepared(DentCache.Key(region: region, blocks: blocks, free: free)) {
            let topology = model.topologies.topology(DentTopologies.Key(region: region, blocks: blocks)) {
                Topology(model: model, region: region, blocks: blocks)
            }
            return profiled("prepare") { Prepared(model: model, base: base, topology: topology, free: free) }
        }
        self.model = model
        self.base = base
        selfCandidates = base.cache.selfCandidates
        self.obstacles = obstacles
        self.bodies = bodies
        var shiftUnknown = [Int](repeating: -1, count: obstacles.count)
        var next = 3 * region.count
        for o in obstacles.indices where unknowns[o] > 0 {
            shiftUnknown[o] = next
            next += unknowns[o]
        }
        self.shiftUnknown = shiftUnknown
        directions = obstacles.indices.map { o in
            guard bodies[o] == nil else { return .zero }
            let load = obstacles[o].load
            return load != .zero ? simd_normalize(load) : backed[o] != .zero ? simd_normalize(backed[o]) : .zero
        }
        loads = obstacles.map { $0.body == nil ? simd_length($0.load) : 0 }
        springs = obstacles.indices.map { obstacles[$0].isHeld && backed[$0] != .zero ? Self.spring : 0 }
        self.floor = floor
        // A node the undented wall already has within the barrier's reach of the floor or under it (a balloon set into
        // it) is left to cross it, so the undented wall stays the state with no force on it.
        grounded = floor.map { floor in
            region.indices.filter { free[region[$0]] && floor.distance(base.drawn[region[$0]]) > ShellDent.reach }.map { Int32($0) }
        } ?? []
    }

    /// `s` with the wall moved `ShellDent.lean` across the balloon's axis (membrane z), fading in over `ShellDent.leanFade`
    /// from the mouth (BB-D49): the way the wall already leans, else away from the props, else along x.
    /// Pressed square on its top, a balloon held at its neck sinks onto it as symmetrically as it started, and Newton keeps
    /// that symmetry (its steps follow the gradient); a real one is never quite square, and bends over to one side. As
    /// path-following solvers perturb a symmetric state to leave it for the branch it is unstable to, the bent-over solve
    /// starts a few millimetres off.
    private struct SendableReadPointer<Element>: @unchecked Sendable {
        let base: UnsafePointer<Element>
    }

    /// Reusable scratch buffers for one `DentContext.run` call so Newton iterations and line-search trials do not
    /// reallocate multi-megabyte position, gradient, Hessian, and CCD arrays.
    private final class RunScratch {
        var x: [SIMD3<Double>]
        var y: [SIMD3<Double>]
        var moved: [SIMD3<Double>]
        var energies: [Double]
        var volumes: [Double]
        var system: System
        var trialSystem: System
        var current: [Double]
        var trialResidual: [Double]
        var matrix: [Double]
        var regularized: [Double]
        var coupledValues: [Double]
        var step: [Double]
        var move: State
        var trial: State
        var nodeLow: [SIMD3<Double>]
        var nodeHigh: [SIMD3<Double>]
        var triLow: [SIMD3<Double>]
        var triHigh: [SIMD3<Double>]
        var edgeLow: [SIMD3<Double>]
        var edgeHigh: [SIMD3<Double>]
        var near: [Int32] = []
        var nodeStamp: [Int32]
        var stamp: Int32 = 0
        var nodesList: [Int32] = []
        var edgesList: [SIMD2<Int32>] = []
        var pairList: [Pair] = []
        var selfPairList: [SelfPair] = []
        var places: [ShellDent.Placement]

        init(_ context: DentContext, start: State) {
            let nodeCount = context.base.drawn.count
            let activeCount = context.active.count
            let unknownCount = context.pattern.unknownCount
            let nnz = context.pattern.rowIndices.count
            let triCount = context.model.shell.triangles.count
            let edgeCount = context.model.edges.count
            x = context.base.physics
            y = context.base.drawn
            moved = [SIMD3<Double>](repeating: .zero, count: nodeCount)
            energies = [Double](repeating: 0, count: activeCount)
            volumes = [Double](repeating: 0, count: activeCount)
            func makeSystem() -> System {
                System(energy: 0,
                       gradient: [Double](repeating: 0, count: unknownCount),
                       hessian: [Double](repeating: 0, count: nnz),
                       volume: 0,
                       volumeGradient: [Double](repeating: 0, count: unknownCount),
                       volumeHessian: [Double](repeating: 0, count: nnz),
                       gap: .infinity,
                       forces: [SIMD3<Double>](repeating: .zero, count: context.obstacles.count))
            }
            system = makeSystem()
            trialSystem = makeSystem()
            current = [Double](repeating: 0, count: unknownCount)
            trialResidual = [Double](repeating: 0, count: unknownCount)
            matrix = [Double](repeating: 0, count: nnz)
            regularized = [Double](repeating: 0, count: nnz)
            coupledValues = []
            step = [Double](repeating: 0, count: unknownCount)
            move = context.zero
            trial = start
            nodeLow = [SIMD3<Double>](repeating: .zero, count: nodeCount)
            nodeHigh = [SIMD3<Double>](repeating: .zero, count: nodeCount)
            triLow = [SIMD3<Double>](repeating: .zero, count: triCount)
            triHigh = [SIMD3<Double>](repeating: .zero, count: triCount)
            edgeLow = [SIMD3<Double>](repeating: .zero, count: edgeCount)
            edgeHigh = [SIMD3<Double>](repeating: .zero, count: edgeCount)
            nodeStamp = [Int32](repeating: 0, count: nodeCount)
            places = [ShellDent.Placement](repeating: ShellDent.Placement(), count: context.obstacles.count)
        }
    }

    func leaning(_ s: State) -> State {
        var lean = SIMD2<Double>.zero, count = 0
        for (k, held) in prepared.held.enumerated() where !held {
            lean += SIMD2(s.dent[k].x, s.dent[k].y)
            count += 1
        }
        var direction = lean / Double(Swift.max(count, 1))
        if simd_length(direction) < 1e-4 {
            var centre = SIMD2<Double>.zero
            for obstacle in obstacles {
                let b = obstacle.bounds
                centre += SIMD2((b.lower.x + b.upper.x) / 2, (b.lower.y + b.upper.y) / 2) / Double(obstacles.count)
            }
            direction = simd_length(centre) > 0.005 ? -centre : SIMD2(1, 0)
        }
        let unit = simd_normalize(direction)
        let fromMouth = base.cache.fromMouth(drawn: base.drawn, fixed: model.shell.fixed)
        var leant = s
        for (k, i) in region.enumerated() where !prepared.held[k] {
            let t = simd_clamp(fromMouth[i] / ShellDent.leanFade, 0, 1)
            let w = t * t * (3 - 2 * t)
            leant.dent[k] += SIMD3(unit.x, unit.y, 0) * (w * ShellDent.lean)
        }
        return leant
    }

    /// The nearest a node the floor holds up comes to it at `y`, metres; infinite without a floor.
    func floorGap(_ y: [SIMD3<Double>]) -> Double {
        guard let floor else { return .infinity }
        var gap = Double.infinity
        for k in grounded { gap = Swift.min(gap, floor.distance(y[region[Int(k)]])) }
        return gap
    }

    /// Whether state `s` is a valid start: no prop crossing the wall or touching it, no node on or under the floor.
    func admits(_ s: State) -> Bool {
        let y = drawnPositions(s)
        let places = placements(s)
        return floorGap(y) > 0 && pairs(y, at: places, limit: ShellDent.reach) != nil && !hasCrossing(y, at: places)
            && selfClear(y) && !model.crossesItself(wall: y, base: base)
    }

    /// Whether the wall `y` touches itself nowhere (`selfPairs` is not nil), as it was found when a wall bit for bit the
    /// same was met (`SelfCandidates.known`): the solve that ended at a wall is where the next at its base starts.
    private func selfClear(_ y: [SIMD3<Double>]) -> Bool {
        if let known = selfCandidates.knownClear(y) { return known }
        return selfPairs(y, limit: ShellDent.reach) != nil
    }

    /// For each prop the wall at `s` passes into, the move that takes it back out: along the mean outward normal of the
    /// wall inside its bounds, doubled from a millimetre until clear. Zero for props already clear; nil when one cannot
    /// be cleared within a metre.
    func backing(_ s: State) -> [SIMD3<Double>]? {
        let shell = model.shell
        let y = drawnPositions(s)
        var result = [SIMD3<Double>](repeating: .zero, count: obstacles.count)
        for (o, obstacle) in obstacles.enumerated() {
            func clear(_ shift: SIMD3<Double>) -> Bool {
                var places = [ShellDent.Placement](repeating: ShellDent.Placement(), count: obstacles.count)
                places[o] = ShellDent.Placement(shift: shift)
                return pairs(y, at: places, limit: ShellDent.reach, only: o) != nil
                    && !hasCrossing(y, at: places, only: o)
            }
            guard !clear(.zero) else { continue }
            let b = obstacle.bounds
            var normal = SIMD3<Double>.zero
            for t in active {
                let tri = shell.triangles[Int(t)]
                let a = y[Int(tri.x)], bb = y[Int(tri.y)], c = y[Int(tri.z)]
                let centre = (a + bb + c) / 3
                guard simd_reduce_max(b.lower - centre) <= 0, simd_reduce_max(centre - b.upper) <= 0 else { continue }
                normal += simd_cross(bb - a, c - a)
            }
            if simd_length(normal) == 0 {
                let middle = (b.lower + b.upper) / 2
                normal = middle - y.reduce(.zero, +) / Double(y.count)
            }
            guard simd_length(normal) > 0 else { return nil }
            let out = obstacle.load != .zero ? -simd_normalize(obstacle.load) : simd_normalize(normal)
            var distance = 1e-3
            while !clear(out * distance) {
                distance *= 2
                if distance > 1 { return nil }
            }
            result[o] = -out * distance
        }
        return result
    }

    var zero: State {
        State(dent: [SIMD3<Double>](repeating: .zero, count: region.count), shifts: [Double](repeating: 0, count: pattern.shiftRows))
    }

    func positions(_ s: State) -> (x: [SIMD3<Double>], y: [SIMD3<Double>]) {
        var x = base.physics, y = base.drawn
        for (k, i) in region.enumerated() {
            y[i] += s.dent[k]
            x[i] += s.dent[k]
        }
        return (x, y)
    }

    func drawnPositions(_ s: State) -> [SIMD3<Double>] {
        var y = base.drawn
        for (k, i) in region.enumerated() { y[i] += s.dent[k] }
        return y
    }

    private func writePositions(of s: State, x: inout [SIMD3<Double>], y: inout [SIMD3<Double>]) {
        Self.copyVectors(base.physics, into: &x)
        Self.copyVectors(base.drawn, into: &y)
        x.withUnsafeMutableBufferPointer { xb in
            y.withUnsafeMutableBufferPointer { yb in
                let xp = xb.baseAddress!, yp = yb.baseAddress!
                for (k, i) in region.enumerated() {
                    let d = s.dent[k]
                    xp[i] += d
                    yp[i] += d
                }
            }
        }
    }

    private func writeDrawnPositions(of s: State, y: inout [SIMD3<Double>]) {
        Self.copyVectors(base.drawn, into: &y)
        y.withUnsafeMutableBufferPointer { yb in
            let yp = yb.baseAddress!
            for (k, i) in region.enumerated() { yp[i] += s.dent[k] }
        }
    }

    private static func copyVectors(_ src: [SIMD3<Double>], into dst: inout [SIMD3<Double>]) {
        if dst.count != src.count {
            dst = [SIMD3<Double>](unsafeUninitializedCapacity: src.count) { buf, count in
                src.withUnsafeBufferPointer { s in
                    if let d = buf.baseAddress, let p = s.baseAddress {
                        _ = memcpy(d, p, s.count * MemoryLayout<SIMD3<Double>>.stride)
                    }
                }
                count = src.count
            }
            return
        }
        dst.withUnsafeMutableBytes { d in
            src.withUnsafeBytes { s in
                if let da = d.baseAddress, let sa = s.baseAddress, UnsafeRawPointer(da) != sa { d.copyMemory(from: s) }
            }
        }
    }

    /// Each prop's place at `s`: a plain shift along its slide, or a body's move and turn (BB-D39).
    func placements(_ s: State) -> [ShellDent.Placement] {
        var places = [ShellDent.Placement](repeating: ShellDent.Placement(), count: obstacles.count)
        writePlacements(of: s, into: &places)
        return places
    }

    private func writePlacements(of s: State, into places: inout [ShellDent.Placement]) {
        if places.count != obstacles.count {
            places = [ShellDent.Placement](repeating: ShellDent.Placement(), count: obstacles.count)
        }
        for o in obstacles.indices {
            let unknown = shiftUnknown[o]
            guard unknown >= 0 else {
                places[o] = ShellDent.Placement(shift: .zero)
                continue
            }
            let k = unknown - nodeUnknowns
            guard let body = bodies[o] else {
                places[o] = ShellDent.Placement(shift: directions[o] * s.shifts[k])
                continue
            }
            places[o] = Self.placement(body, move: SIMD3(s.shifts[k], s.shifts[k + 1], s.shifts[k + 2]),
                                       turn: SIMD3(s.shifts[k + 3], s.shifts[k + 4], s.shifts[k + 5]))
        }
    }

    static func placement(_ body: ShellDent.Obstacle.Body, move: SIMD3<Double>, turn: SIMD3<Double>) -> ShellDent.Placement {
        ShellDent.Placement(shift: move, turn: ShellDent.rotation(turn), pivot: body.centre)
    }

    /// A body's move and turn at `s`.
    func bodyState(_ o: Int, _ s: State) -> (move: SIMD3<Double>, turn: SIMD3<Double>) {
        let k = shiftUnknown[o] - nodeUnknowns
        return (SIMD3(s.shifts[k], s.shifts[k + 1], s.shifts[k + 2]), SIMD3(s.shifts[k + 3], s.shifts[k + 4], s.shifts[k + 5]))
    }

    /// How far any point of prop `o` can move along `move`: its slide, or a body's move plus its turn times its reach
    /// (with half again for the turn's curve, kept conservative for CCD).
    func travel(_ o: Int, _ move: State) -> Double {
        let unknown = shiftUnknown[o]
        guard unknown >= 0 else { return 0 }
        guard let body = bodies[o] else { return simd_length(directions[o] * move.shifts[unknown - nodeUnknowns]) }
        let step = bodyState(o, move)
        return simd_length(step.move) + 1.5 * simd_length(step.turn) * body.radius
    }

    /// Whether the props are clear of the contact-free wall: nothing within reach, nothing crossing.
    func clearWithoutDent() -> Bool {
        let places = placements(zero)
        guard let near = pairs(base.drawn, at: places, limit: ShellDent.reach), near.isEmpty else { return false }
        return !hasCrossing(base.drawn, at: places)
    }

    // MARK: Pairs

    /// The barrier pairs within `limit` (of prop `only`, when given); nil when a prop touches or crosses the wall.
    func pairs(_ y: [SIMD3<Double>], at places: [ShellDent.Placement], limit: Double, only: Int? = nil) -> [Pair]? {
        var near: [Int32] = [], nodesList: [Int32] = [], edgesList: [SIMD2<Int32>] = [], result: [Pair] = []
        guard pairsInto(y, at: places, limit: limit, only: only, near: &near, nodesList: &nodesList,
                        edgesList: &edgesList, result: &result) else { return nil }
        return result
    }

    private func pairsInto(_ y: [SIMD3<Double>], at places: [ShellDent.Placement], limit: Double, only: Int? = nil,
                           near: inout [Int32], nodesList: inout [Int32], edgesList: inout [SIMD2<Int32>],
                           result: inout [Pair]) -> Bool {
        let triangles = model.shell.triangles
        result.removeAll(keepingCapacity: true)
        for (o, obstacle) in obstacles.enumerated() where only == nil || only == o {
            let place = places[o]
            let bounds = obstacle.bounds(at: place)
            var low = bounds.lower - limit, high = bounds.upper + limit
            // A body's pairs keep their point on the prop, from its centre, for the turn (BB-D39).
            let centre = bodies[o].map { place.apply($0.centre) }
            func lever(_ q: SIMD3<Double>) -> SIMD3<Double> { centre.map { q - $0 } ?? .zero }
            // The wall's triangles whose boxes meet the prop's, their nodes and edges.
            near.removeAll(keepingCapacity: true)
            var wallLow = SIMD3<Double>(repeating: .infinity), wallHigh = SIMD3<Double>(repeating: -.infinity)
            for t in active {
                let tri = triangles[Int(t)]
                let a = y[Int(tri.x)], b = y[Int(tri.y)], c = y[Int(tri.z)]
                let tl = simd_min(a, simd_min(b, c)), th = simd_max(a, simd_max(b, c))
                guard simd_reduce_max(low - th) <= 0, simd_reduce_max(tl - high) <= 0 else { continue }
                near.append(t)
                wallLow = simd_min(wallLow, tl)
                wallHigh = simd_max(wallHigh, th)
            }
            guard !near.isEmpty else { continue }
            if case .sphere(let centre, let radius) = obstacle.shape {
                // A sphere meets a patch: every triangle within reach of it.
                let p = place.apply(centre)
                for t in near {
                    let tri = triangles[Int(t)]
                    let (q, w) = ShellDent.closestOnTriangle(p, y[Int(tri.x)], y[Int(tri.y)], y[Int(tri.z)])
                    let r = simd_distance(p, q), d = r - radius
                    guard d < limit else { continue }
                    guard d > 0 else { return false }
                    let n = (p - q) / r
                    result.append(Pair(nodes: tri, g0: -w.x * n, g1: -w.y * n, g2: -w.z * n, obstacle: o, distance: d,
                                       lever: lever(p - radius * n)))
                }
                continue
            }
            nodesList.removeAll(keepingCapacity: true)
            edgesList.removeAll(keepingCapacity: true)
            for t in near {
                let tri = triangles[Int(t)]
                nodesList.append(tri.x)
                nodesList.append(tri.y)
                nodesList.append(tri.z)
                edgesList.append(SIMD2(Swift.min(tri.x, tri.y), Swift.max(tri.x, tri.y)))
                edgesList.append(SIMD2(Swift.min(tri.y, tri.z), Swift.max(tri.y, tri.z)))
                edgesList.append(SIMD2(Swift.min(tri.z, tri.x), Swift.max(tri.z, tri.x)))
            }
            nodesList.sort()
            edgesList.sort { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
            // Nodes against the prop's surface: the nearest point.
            var prevNode: Int32 = -1
            for i in nodesList {
                if i == prevNode { continue }
                prevNode = i
                let p = y[Int(i)]
                guard simd_reduce_max(low - p) <= 0, simd_reduce_max(p - high) <= 0,
                      let hit = obstacle.nearest(to: p, at: place, limit: limit) else { continue }
                if hit.inside || hit.distance <= 0 { return false }
                result.append(Pair(nodes: [i, -1, -1], g0: (p - hit.point) / hit.distance, g1: .zero, g2: .zero, obstacle: o,
                                   distance: hit.distance, lever: lever(hit.point)))
            }
            low = simd_max(low, wallLow - limit)
            high = simd_min(high, wallHigh + limit)
            let features = obstacle.features(at: place, near: low, high)
            // The prop's corners against the wall: the nearest triangle, which is the distance to the wall there.
            for p in features.points where simd_reduce_max(low - p) <= 0 && simd_reduce_max(p - high) <= 0 {
                var best: Pair?
                for t in near {
                    let tri = triangles[Int(t)]
                    let a = y[Int(tri.x)], b = y[Int(tri.y)], c = y[Int(tri.z)]
                    let tl = simd_min(a, simd_min(b, c)) - limit, th = simd_max(a, simd_max(b, c)) + limit
                    guard simd_reduce_max(tl - p) <= 0, simd_reduce_max(p - th) <= 0 else { continue }
                    let (q, w) = ShellDent.closestOnTriangle(p, a, b, c)
                    let d = simd_distance(p, q)
                    guard d < (best?.distance ?? limit) else { continue }
                    guard d > 0 else { return false }
                    let n = (p - q) / d
                    best = Pair(nodes: tri, g0: -w.x * n, g1: -w.y * n, g2: -w.z * n, obstacle: o, distance: d, lever: lever(p))
                }
                if let best { result.append(best) }
            }
            // The prop's edges against the wall's edges: every pair within reach.
            for (p0, p1) in features.edges {
                let el = simd_min(p0, p1) - limit, eh = simd_max(p0, p1) + limit
                guard simd_reduce_max(low - eh) <= 0, simd_reduce_max(el - high) <= 0 else { continue }
                var prevEdge = SIMD2<Int32>(-1, -1)
                for e in edgesList {
                    if e == prevEdge { continue }
                    prevEdge = e
                    let a = y[Int(e.x)], b = y[Int(e.y)]
                    guard simd_reduce_max(el - simd_max(a, b)) <= 0, simd_reduce_max(simd_min(a, b) - eh) <= 0 else { continue }
                    let (s, t) = ShellDent.closestOnSegments(p0, p1, a, b)
                    let pp = p0 + s * (p1 - p0), qq = a + t * (b - a)
                    let d = simd_distance(pp, qq)
                    guard d < limit else { continue }
                    guard d > 0 else { return false }
                    let n = (pp - qq) / d
                    result.append(Pair(nodes: [e.x, e.y, -1], g0: -(1 - t) * n, g1: -t * n, g2: .zero, obstacle: o, distance: d,
                                       lever: lever(pp)))
                }
            }
        }
        return true
    }

    /// A barrier pair of the wall against itself (BX-53): a node against a triangle (`nodes` the node, then the
    /// triangle's corners) or an edge against an edge (two and two); ∂d over each node's drawn position.
    struct SelfPair {
        var nodes: SIMD4<Int32>
        var g: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)
        var distance: Double
        var edges: Bool

        func gradient(_ n: Int) -> SIMD3<Double> { n == 0 ? g.0 : n == 1 ? g.1 : n == 2 ? g.2 : g.3 }
    }

    /// The pair's distance with its nodes at `p`.
    static func selfDistance(_ pair: SelfPair, _ p: (Int32) -> SIMD3<Double>) -> Double {
        let n = pair.nodes
        if pair.edges {
            let p0 = p(n.x), p1 = p(n.y), q0 = p(n.z), q1 = p(n.w)
            let (s, u) = ShellDent.closestOnSegments(p0, p1, q0, q1)
            return simd_distance(p0 + s * (p1 - p0), q0 + u * (q1 - q0))
        }
        let q = p(n.x)
        return simd_distance(q, ShellDent.closestOnTriangle(q, p(n.y), p(n.z), p(n.w)).point)
    }

    /// The wall's pairs against itself within `limit`, as IPC's self-contact has them; nil when it touches itself. A
    /// node is not paired with a triangle it is a corner of or one edge from one, nor an edge with one sharing or one edge
    /// from a node (`ShellDent.selfNear`), and a pair the undented wall at this gas has within reach is left out. The pairs are sought among
    /// `selfCandidates`, a neighbour list with a skin (as molecular dynamics keeps Verlet lists): every pair within a
    /// radius when it was built, good while no node has moved more than half the radius beyond `limit` since.
    func selfPairs(_ y: [SIMD3<Double>], limit: Double) -> [SelfPair]? {
        var result: [SelfPair] = []
        guard selfPairsInto(y, limit: limit, into: &result) else { return nil }
        return result
    }

    private func selfPairsInto(_ y: [SIMD3<Double>], limit: Double, into result: inout [SelfPair]) -> Bool {
        result.removeAll(keepingCapacity: true)
        let candidates = selfCandidates.pairs(for: y, limit: limit) { radius in self.buildSelfCandidates(y, radius: radius) }
        let count = candidates.count, chunk = 4096, parts = (count + chunk - 1) / chunk
        guard parts > 0 else {
            if limit == ShellDent.reach { selfCandidates.remember(y, clear: true, gap: limit) }
            return true
        }
        let found = UnsafeMutableBufferPointer<[SelfPair]?>.allocate(capacity: parts)
        found.initialize(repeating: [])
        defer { found.deinitialize(); found.deallocate() }
        let out = UncheckedSendableBuffer(found)
        DiagnosticParallel.perform(iterations: parts) { part in
            var pairs: [SelfPair] = []
            for c in candidates[(part * chunk)..<Swift.min(count, (part + 1) * chunk)] {
                let n = c.nodes
                if c.edges {
                    let p0 = y[Int(n.x)], p1 = y[Int(n.y)], q0 = y[Int(n.z)], q1 = y[Int(n.w)]
                    guard simd_reduce_max(simd_min(q0, q1) - limit - simd_max(p0, p1)) <= 0,
                          simd_reduce_max(simd_min(p0, p1) - limit - simd_max(q0, q1)) <= 0 else { continue }
                    let (s, u) = ShellDent.closestOnSegments(p0, p1, q0, q1)
                    let pp = p0 + s * (p1 - p0), qq = q0 + u * (q1 - q0)
                    let d = simd_distance(pp, qq)
                    guard d < limit else { continue }
                    guard d > 0 else { out.buffer[part] = nil; return }
                    let normal = (pp - qq) / d
                    pairs.append(SelfPair(nodes: n, g: ((1 - s) * normal, s * normal, -(1 - u) * normal, -u * normal),
                                          distance: d, edges: true))
                } else {
                    let p = y[Int(n.x)], a = y[Int(n.y)], b = y[Int(n.z)], c = y[Int(n.w)]
                    guard simd_reduce_max(simd_min(a, simd_min(b, c)) - limit - p) <= 0,
                          simd_reduce_max(p - simd_max(a, simd_max(b, c)) - limit) <= 0 else { continue }
                    let (q, w) = ShellDent.closestOnTriangle(p, a, b, c)
                    let d = simd_distance(p, q)
                    guard d < limit else { continue }
                    guard d > 0 else { out.buffer[part] = nil; return }
                    let normal = (p - q) / d
                    pairs.append(SelfPair(nodes: n, g: (normal, -w.x * normal, -w.y * normal, -w.z * normal), distance: d,
                                          edges: false))
                }
            }
            out.buffer[part] = pairs
        }
        var minGap = limit
        for part in 0..<parts {
            guard let pairs = found[part] else {
                if limit == ShellDent.reach { selfCandidates.remember(y, clear: false, gap: nil) }
                return false
            }
            result.append(contentsOf: pairs)
            for pair in pairs { minGap = Swift.min(minGap, pair.distance) }
        }
        if limit == ShellDent.reach { selfCandidates.remember(y, clear: true, gap: minGap) }
        return true
    }

    /// The largest fraction of the step `moved` from `y`, at most `bound`, that closes no pair of the wall against itself
    /// by more than four fifths of its gap (BX-53). Broad phase as IPC's: each primitive's box swept over the step in a
    /// bounding volume hierarchy, queried grown by the barrier's reach; a pair whose boxes meet is skipped unless the most
    /// its gap can close (the largest relative move of a node of one side against one of the other: the gap between points
    /// of each moves by a weighted mean of those) reaches four fifths of its gap within the bound, and only then advanced as
    /// the prop pairs are (additive CCD). The pairs whose boxes meet are every pair that can come within reach anywhere on
    /// the step, so the line search's tries along it take them as candidates (`SelfCandidates.keep`), as IPC reuses its CCD
    /// broad phase, instead of building a list for each.
    private func selfSafeFraction(_ y: [SIMD3<Double>], _ moved: [SIMD3<Double>], within bound: Double,
                                  scratch: RunScratch) -> Double {
        // A step too short for any pair to close by four fifths of its gap within the bound is safe as a whole (IPC's
        // displacement bound): a pair closes by at most the two largest moves together, and none is nearer than the
        // nearest pair `selfPairs` found within reach at `y` (BX-34); one it did not find is as far as the reach.
        if let gap = selfCandidates.knownGap(y) {
            var first = 0.0, second = 0.0, finite = true
            for m in moved {
                let length = simd_length(m)
                guard length.isFinite else { finite = false; break }
                if length > first { second = first; first = length } else if length > second { second = length }
            }
            if finite, 0.8 * gap >= (first + second) * bound * (1 + 1e-9) { return bound }
        }
        let triangles = model.shell.triangles, edges = model.edges, rest = base.drawn, reach = ShellDent.reach, model = model
        // Each node's, triangle's and edge's box swept over the step, reusing scratch arrays via raw buffers.
        y.withUnsafeBufferPointer { yb in
            moved.withUnsafeBufferPointer { mb in
                scratch.nodeLow.withUnsafeMutableBufferPointer { nlb in
                    scratch.nodeHigh.withUnsafeMutableBufferPointer { nhb in
                        let yp = yb.baseAddress!, mp = mb.baseAddress!
                        let nlp = nlb.baseAddress!, nhp = nhb.baseAddress!
                        for i in 0..<yb.count {
                            let yi = yp[i], ymi = yi + mp[i]
                            nlp[i] = simd_min(yi, ymi)
                            nhp[i] = simd_max(yi, ymi)
                        }
                        triangles.withUnsafeBufferPointer { tb in
                            scratch.triLow.withUnsafeMutableBufferPointer { tlb in
                                scratch.triHigh.withUnsafeMutableBufferPointer { thb in
                                    let tp = tb.baseAddress!, tlp = tlb.baseAddress!, thp = thb.baseAddress!
                                    for idx in 0..<tb.count {
                                        let t = tp[idx]
                                        let x = Int(t.x), yy = Int(t.y), z = Int(t.z)
                                        tlp[idx] = simd_min(nlp[x], simd_min(nlp[yy], nlp[z]))
                                        thp[idx] = simd_max(nhp[x], simd_max(nhp[yy], nhp[z]))
                                    }
                                }
                            }
                        }
                        edges.withUnsafeBufferPointer { eb in
                            scratch.edgeLow.withUnsafeMutableBufferPointer { elb in
                                scratch.edgeHigh.withUnsafeMutableBufferPointer { ehb in
                                    let ep = eb.baseAddress!, elp = elb.baseAddress!, ehp = ehb.baseAddress!
                                    for idx in 0..<eb.count {
                                        let e = ep[idx]
                                        let x = Int(e.x), yy = Int(e.y)
                                        elp[idx] = simd_min(nlp[x], nlp[yy])
                                        ehp[idx] = simd_max(nhp[x], nhp[yy])
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        let nodeLow = scratch.nodeLow, nodeHigh = scratch.nodeHigh
        let restBoxes = base.cache.restBoxes(drawn: rest, triangles: triangles, edges: edges)
        let restTriLow = restBoxes.triLow, restTriHigh = restBoxes.triHigh
        let restEdgeLow = restBoxes.edgeLow, restEdgeHigh = restBoxes.edgeHigh
        let grow = reach
        let triLow = scratch.triLow, triHigh = scratch.triHigh
        let edgeLow = scratch.edgeLow, edgeHigh = scratch.edgeHigh
        let bvhOut = UnsafeMutablePointer<SelfCandidates.BVH?>.allocate(capacity: 2)
        bvhOut.initialize(repeating: nil, count: 2)
        defer { bvhOut.deinitialize(count: 2); bvhOut.deallocate() }
        let bvhBuf = UncheckedSendableBuffer(UnsafeMutableBufferPointer(start: bvhOut, count: 2))
        DiagnosticParallel.perform(iterations: 2) { which in
            if which == 0 {
                bvhBuf.buffer[0] = SelfCandidates.BVH(low: triLow, high: triHigh)
            } else {
                bvhBuf.buffer[1] = SelfCandidates.BVH(low: edgeLow, high: edgeHigh)
            }
        }
        let triangleBVH = bvhOut[0]!
        let edgeBVH = bvhOut[1]!
        // The most a gap between points of two primitives can close over the whole step is the largest move of a node of
        // one against a node of the other (each point moves by a weighted mean of its nodes').
        @Sendable func closing(_ i: Int32, _ j: Int32) -> Double { simd_distance(moved[Int(i)], moved[Int(j)]) }
        // Advances one pair from its gap `d`, closing at most `most` over the whole step. Each sub-step is safe only as far
        // as it goes. A pair pressed close that slides along itself (a fold of a balloon bending over, squeezed to well
        // under a micrometre) closes little but would need thousands; out of sub-steps, the rest of the step is checked
        // exactly instead (`meets`, the first time in it the pair touches): the pair goes on to the limit if it does not
        // touch, else halfway to the touch. Passing the rest unchecked let the wall go through itself; stopping where the
        // sub-steps ended held such a fold, and the solve, still.
        @Sendable func advance(_ d: Double, _ most: Double, _ limit: Double, _ distance: (Double) -> Double,
                               meets: (Double, Double) -> Double?) -> Double {
            let target = 0.2 * d
            var t = 0.0, step = 0.8 * d / most
            for _ in 0..<60 {
                if t + step >= limit { return limit }
                t += step
                let gap = distance(t)
                guard gap > target else { return t }
                step = 0.9 * gap / most
            }
            guard let touch = meets(t, limit) else { return limit }
            return t + 0.5 * (touch - t)
        }
        @Sendable func gap(_ p0: SIMD3<Double>, _ p1: SIMD3<Double>, _ q0: SIMD3<Double>, _ q1: SIMD3<Double>) -> Double {
            let (s, u) = ShellDent.closestOnSegments(p0, p1, q0, q1)
            return simd_distance(p0 + s * (p1 - p0), q0 + u * (q1 - q0))
        }
        let chunk = 256, nodeParts = (y.count + chunk - 1) / chunk, edgeParts = (edges.count + chunk - 1) / chunk
        let found = UnsafeMutableBufferPointer<Double>.allocate(capacity: nodeParts + edgeParts)
        found.initialize(repeating: bound)
        defer { found.deallocate() }
        let out = UncheckedSendableBuffer(found)
        let kept = UnsafeMutableBufferPointer<[SelfCandidates.Pair]>.allocate(capacity: nodeParts + edgeParts)
        kept.initialize(repeating: [])
        defer { kept.deinitialize(); kept.deallocate() }
        let keep = UncheckedSendableBuffer(kept)
        DiagnosticParallel.perform(iterations: nodeParts + edgeParts) { part in
            var limit = bound
            var pairs: [SelfCandidates.Pair] = []
            withUnsafeTemporaryAllocation(of: Int32.self, capacity: 128) { stack in
                let stackPtr = stack.baseAddress!
                var heap: [Int32] = []
                if part < nodeParts {
                    for i in (part * chunk)..<Swift.min(y.count, (part + 1) * chunk) {
                        let node = Int32(i), low = nodeLow[i], high = nodeHigh[i]
                        triangleBVH.visit(low: low - grow, high: high + grow, stack: stackPtr, heap: &heap) { t in
                            let ti = Int(t), tri = triangles[ti]
                            guard !model.selfNear(node: node, tri) else { return }
                            let r = rest[i]
                            if simd_reduce_max(restTriLow[ti] - ShellDent.selfRest - r) <= 0
                                && simd_reduce_max(r - restTriHigh[ti] - ShellDent.selfRest) <= 0 {
                                guard simd_distance(r, ShellDent.closestOnTriangle(r, rest[Int(tri.x)], rest[Int(tri.y)], rest[Int(tri.z)]).point)
                                        >= ShellDent.selfRest else { return }
                            }
                            pairs.append(SelfCandidates.Pair(nodes: SIMD4(node, tri.x, tri.y, tri.z), edges: false))
                            let most = Swift.max(closing(node, tri.x), closing(node, tri.y), closing(node, tri.z))
                            guard most > 0 else { return }
                            let p = y[i], a = y[Int(tri.x)], b = y[Int(tri.y)], c = y[Int(tri.z)]
                            let d = simd_distance(p, ShellDent.closestOnTriangle(p, a, b, c).point)
                            guard 0.8 * d < most * limit else { return }
                            let mp = moved[i], ma = moved[Int(tri.x)], mb = moved[Int(tri.y)], mc = moved[Int(tri.z)]
                            limit = advance(d, most, limit, { s in
                                let q = p + s * mp
                                return simd_distance(q, ShellDent.closestOnTriangle(q, a + s * ma, b + s * mb, c + s * mc).point)
                            }, meets: { from, to in
                                ShellDent.firstCoplanar(p, a, b, c, mp, ma, mb, mc, from: from, to: to) { s in
                                    let q = p + s * mp
                                    return simd_distance(q, ShellDent.closestOnTriangle(q, a + s * ma, b + s * mb, c + s * mc).point)
                                }
                            })
                        }
                    }
                } else {
                    let first = (part - nodeParts) * chunk
                    for e in first..<Swift.min(edges.count, first + chunk) {
                        let me = edges[e], low = edgeLow[e], high = edgeHigh[e]
                        edgeBVH.visit(low: low - grow, high: high + grow, after: Int32(e), stack: stackPtr, heap: &heap) { f in
                            let fi = Int(f)
                            let other = edges[fi]
                            guard !model.selfNear(edge: me, other) else { return }
                            if simd_reduce_max(restEdgeLow[e] - ShellDent.selfRest - restEdgeHigh[fi]) <= 0
                                && simd_reduce_max(restEdgeLow[fi] - ShellDent.selfRest - restEdgeHigh[e]) <= 0 {
                                guard gap(rest[Int(me.x)], rest[Int(me.y)], rest[Int(other.x)], rest[Int(other.y)]) >= ShellDent.selfRest else { return }
                            }
                            pairs.append(SelfCandidates.Pair(nodes: SIMD4(me.x, me.y, other.x, other.y), edges: true))
                            let most = Swift.max(Swift.max(closing(me.x, other.x), closing(me.x, other.y)),
                                                 Swift.max(closing(me.y, other.x), closing(me.y, other.y)))
                            guard most > 0 else { return }
                            let p0 = y[Int(me.x)], p1 = y[Int(me.y)], q0 = y[Int(other.x)], q1 = y[Int(other.y)]
                            let d = gap(p0, p1, q0, q1)
                            guard 0.8 * d < most * limit else { return }
                            let m0 = moved[Int(me.x)], m1 = moved[Int(me.y)], n0 = moved[Int(other.x)], n1 = moved[Int(other.y)]
                            limit = advance(d, most, limit, { s in gap(p0 + s * m0, p1 + s * m1, q0 + s * n0, q1 + s * n1) },
                                            meets: { from, to in
                                ShellDent.firstCoplanar(p0, p1, q0, q1, m0, m1, n0, n1, from: from, to: to) { s in
                                    gap(p0 + s * m0, p1 + s * m1, q0 + s * n0, q1 + s * n1)
                                }
                            })
                        }
                    }
                }
            }
            out.buffer[part] = limit
            keep.buffer[part] = pairs
        }
        var totalPairs = 0
        for part in 0..<(nodeParts + edgeParts) { totalPairs += kept[part].count }
        var allPairs: [SelfCandidates.Pair] = []
        allPairs.reserveCapacity(totalPairs)
        for part in 0..<(nodeParts + edgeParts) { allPairs.append(contentsOf: kept[part]) }
        selfCandidates.keep(step: y, moved: moved, limit: reach, pairs: allPairs)
        return found.reduce(bound) { Swift.min($0, $1) }
    }

    /// Every node–triangle and edge–edge pair of the wall at `y` within `radius`, but the incident ones and those the
    /// undented wall has nearer than `ShellDent.selfRest`, from a bounding volume hierarchy of the primitives' boxes
    /// queried grown by `radius`, in parallel.
    private func buildSelfCandidates(_ y: [SIMD3<Double>], radius: Double) -> [SelfCandidates.Pair] {
        let triangles = model.shell.triangles, edges = model.edges, rest = base.drawn, model = model
        let restBoxes = base.cache.restBoxes(drawn: rest, triangles: triangles, edges: edges)
        let restTriLow = restBoxes.triLow, restTriHigh = restBoxes.triHigh
        let restEdgeLow = restBoxes.edgeLow, restEdgeHigh = restBoxes.edgeHigh
        let triOut = UnsafeMutablePointer<(low: [SIMD3<Double>], high: [SIMD3<Double>], bvh: SelfCandidates.BVH)?>.allocate(capacity: 1)
        let edgeOut = UnsafeMutablePointer<(low: [SIMD3<Double>], high: [SIMD3<Double>], bvh: SelfCandidates.BVH)?>.allocate(capacity: 1)
        triOut.initialize(to: nil)
        edgeOut.initialize(to: nil)
        defer {
            triOut.deinitialize(count: 1); triOut.deallocate()
            edgeOut.deinitialize(count: 1); edgeOut.deallocate()
        }
        let triWrap = UncheckedSendableBuffer(UnsafeMutableBufferPointer(start: triOut, count: 1))
        let edgeWrap = UncheckedSendableBuffer(UnsafeMutableBufferPointer(start: edgeOut, count: 1))
        DiagnosticParallel.perform(iterations: 2) { which in
            if which == 0 {
                let (tl, th) = SelfCandidates.triangleBoxes(y, triangles: triangles)
                triWrap.buffer[0] = (tl, th, SelfCandidates.BVH(low: tl, high: th))
            } else {
                let (el, eh) = SelfCandidates.edgeBoxes(y, edges: edges)
                edgeWrap.buffer[0] = (el, eh, SelfCandidates.BVH(low: el, high: eh))
            }
        }
        let triangleBVH = triOut[0]!.bvh
        let (edgeLow, edgeHigh, edgeBVH) = edgeOut[0]!
        let radiusSq = radius * radius
        let chunk = 256, nodeParts = (y.count + chunk - 1) / chunk, edgeParts = (edges.count + chunk - 1) / chunk
        let found = UnsafeMutableBufferPointer<[SelfCandidates.Pair]>.allocate(capacity: nodeParts + edgeParts)
        found.initialize(repeating: [])
        defer { found.deinitialize(); found.deallocate() }
        let out = UncheckedSendableBuffer(found)
        DiagnosticParallel.perform(iterations: nodeParts + edgeParts) { part in
            var pairs: [SelfCandidates.Pair] = []
            withUnsafeTemporaryAllocation(of: Int32.self, capacity: 128) { stack in
                let stackPtr = stack.baseAddress!
                var heap: [Int32] = []
                if part < nodeParts {
                    for i in (part * chunk)..<Swift.min(y.count, (part + 1) * chunk) {
                        let p = y[i], node = Int32(i)
                        triangleBVH.visit(low: p - radius, high: p + radius, stack: stackPtr, heap: &heap) { t in
                            let ti = Int(t), tri = triangles[ti]
                            guard !model.selfNear(node: node, tri) else { return }
                            let a = y[Int(tri.x)], b = y[Int(tri.y)], c = y[Int(tri.z)]
                            guard simd_distance_squared(p, ShellDent.closestOnTriangle(p, a, b, c).point) < radiusSq else { return }
                            let r = rest[i]
                            if simd_reduce_max(restTriLow[ti] - ShellDent.selfRest - r) <= 0
                                && simd_reduce_max(r - restTriHigh[ti] - ShellDent.selfRest) <= 0 {
                                guard simd_distance(r, ShellDent.closestOnTriangle(r, rest[Int(tri.x)], rest[Int(tri.y)], rest[Int(tri.z)]).point)
                                        >= ShellDent.selfRest else { return }
                            }
                            pairs.append(SelfCandidates.Pair(nodes: SIMD4(node, tri.x, tri.y, tri.z), edges: false))
                        }
                    }
                } else {
                    let first = (part - nodeParts) * chunk
                    for e in first..<Swift.min(edges.count, first + chunk) {
                        let me = edges[e], p0 = y[Int(me.x)], p1 = y[Int(me.y)]
                        edgeBVH.visit(low: edgeLow[e] - radius, high: edgeHigh[e] + radius, after: Int32(e),
                                      stack: stackPtr, heap: &heap) { f in
                            let fi = Int(f)
                            let other = edges[fi]
                            guard !model.selfNear(edge: me, other) else { return }
                            let q0 = y[Int(other.x)], q1 = y[Int(other.y)]
                            let (s, u) = ShellDent.closestOnSegments(p0, p1, q0, q1)
                            guard simd_distance_squared(p0 + s * (p1 - p0), q0 + u * (q1 - q0)) < radiusSq else { return }
                            if simd_reduce_max(restEdgeLow[e] - ShellDent.selfRest - restEdgeHigh[fi]) <= 0
                                && simd_reduce_max(restEdgeLow[fi] - ShellDent.selfRest - restEdgeHigh[e]) <= 0 {
                                let r0 = rest[Int(me.x)], r1 = rest[Int(me.y)], s0 = rest[Int(other.x)], s1 = rest[Int(other.y)]
                                let (rs, ru) = ShellDent.closestOnSegments(r0, r1, s0, s1)
                                guard simd_distance(r0 + rs * (r1 - r0), s0 + ru * (s1 - s0)) >= ShellDent.selfRest else { return }
                            }
                            pairs.append(SelfCandidates.Pair(nodes: SIMD4(me.x, me.y, other.x, other.y), edges: true))
                        }
                    }
                }
            }
            out.buffer[part] = pairs
        }
        return found.flatMap { $0 }
    }

    /// Whether any prop's edge passes through a wall triangle or any wall edge through a prop's face.
    func hasCrossing(_ y: [SIMD3<Double>], at places: [ShellDent.Placement], only: Int? = nil) -> Bool {
        let triangles = model.shell.triangles
        for (o, obstacle) in obstacles.enumerated() where only == nil || only == o {
            if case .sphere = obstacle.shape { continue }
            let place = places[o]
            let bounds = obstacle.bounds(at: place)
            let low = bounds.lower - ShellDent.reach, high = bounds.upper + ShellDent.reach
            let features = obstacle.features(at: place, near: low, high)
            let faces = obstacle.faces(at: place, near: low, high)
            for t in active {
                let tri = triangles[Int(t)]
                let a = y[Int(tri.x)], b = y[Int(tri.y)], c = y[Int(tri.z)]
                let tl = simd_min(a, simd_min(b, c)), th = simd_max(a, simd_max(b, c))
                guard simd_reduce_max(low - th) <= 0, simd_reduce_max(tl - high) <= 0 else { continue }
                for (p0, p1) in features.edges where ShellDent.segmentCrossesTriangle(p0, p1, a, b, c) {
                    return true
                }
                for f in faces {
                    if ShellDent.segmentCrossesTriangle(a, b, f.0, f.1, f.2)
                        || ShellDent.segmentCrossesTriangle(b, c, f.0, f.1, f.2)
                        || ShellDent.segmentCrossesTriangle(c, a, f.0, f.1, f.2) {
                        return true
                    }
                }
            }
        }
        return false
    }

    // MARK: Energy

    /// Active triangle `a`'s elastic energy and volume, and its share of their gradients and second derivatives over
    /// the region's unknowns. A NaN energy marks a flipped triangle.
    private static func triangle(_ a: Int, model: ShellDent, triangle t: Int, x: SendableReadPointer<SIMD3<Double>>,
                                 local: [Int32], places: [Int32], starts: [Int],
                                 blocks: UnsafeMutablePointer<simd_double3x3>?, energy: UncheckedSendableBuffer<Double>,
                                 volume: UncheckedSendableBuffer<Double>, gradient: UncheckedSendableBuffer<Double>,
                                 volumeGradient: UncheckedSendableBuffer<Double>, hessian: UncheckedSendableBuffer<Double>,
                                 volumeHessian: UncheckedSendableBuffer<Double>, filtered: Bool) {
        let tri = model.shell.triangles[t]
        let p0 = x.base[Int(tri.x)], p1 = x.base[Int(tri.y)], p2 = x.base[Int(tri.z)]
        let k = SIMD3<Int>(Int(local[Int(tri.x)]), Int(local[Int(tri.y)]), Int(local[Int(tri.z)]))
        guard let (value, g0, g1, g2) = model.elastic(t, p0, p1, p2, hessian: blocks, filtered: filtered, local: k) else {
            energy.buffer[a] = .nan
            return
        }
        energy.buffer[a] = value
        volume.buffer[a] = simd_dot(p0, simd_cross(p1, p2)) / 6
        let v0 = simd_cross(p1, p2) / 6, v1 = simd_cross(p2, p0) / 6, v2 = simd_cross(p0, p1) / 6
        for n in 0..<3 where k[n] >= 0 {
            let gt = pick(n, g0, g1, g2), vt = pick(n, v0, v1, v2)
            for r in 0..<3 {
                gradient.buffer[3 * k[n] + r] += gt[r]
                volumeGradient.buffer[3 * k[n] + r] += vt[r]
            }
        }
        guard let blocks else { return }
        for n in 0..<3 where k[n] >= 0 {
            for m in 0..<3 where k[m] >= 0 && k[n] >= k[m] {
                let h = blocks[3 * n + m]
                if k[n] == k[m] {
                    for c in 0..<3 {
                        for r in c..<3 {
                            let slot = starts[3 * k[m] + c] + r - c
                            hessian.buffer[slot] += h[c][r]
                        }
                    }
                } else {
                    // ∂²V/∂xₙ∂xₙ₊₁ = −[xₙ₊₂]ₓ / 6, and its transpose the other way round.
                    var hv = simd_double3x3()
                    if m == (n + 1) % 3 || n == (m + 1) % 3 {
                        let forward = m == (n + 1) % 3
                        let o = pick(forward ? (n + 2) % 3 : (m + 2) % 3, p0, p1, p2)
                        let skew = simd_double3x3(columns: ([0, o.z, -o.y], [-o.z, 0, o.x], [o.y, -o.x, 0]))
                        hv = skew * (forward ? -1.0 / 6 : 1.0 / 6)
                    }
                    let place = Int(places[9 * a + 3 * n + m])
                    for c in 0..<3 {
                        let column = starts[3 * k[m] + c] + (3 - c) + 3 * place
                        for r in 0..<3 {
                            hessian.buffer[column + r] += h[c][r]
                            volumeHessian.buffer[column + r] += hv[c][r]
                        }
                    }
                }
            }
        }
    }

    /// Elastic, balance, slide and barrier energy with their gradient over the unknowns, the volume with its
    /// derivatives, and (with `hessian`) the second derivatives (the barrier's as Gauss–Newton). Nil for a flipped
    /// triangle, or with the wall touching or crossing a prop.
    func assemble(_ s: State, hessian wantHessian: Bool, contact: Bool = true) -> System? {
        let scratch = RunScratch(self, start: s)
        guard assembleInto(s, hessian: wantHessian, contact: contact, system: &scratch.system, scratch: scratch) else {
            return nil
        }
        return scratch.system
    }

    private func assembleInto(_ s: State, hessian wantHessian: Bool, contact: Bool = true,
                              system: inout System, scratch: RunScratch) -> Bool {
        writePositions(of: s, x: &scratch.x, y: &scratch.y)
        let count = pattern.unknownCount
        let nnz = pattern.rowIndices.count
        let starts = pattern.columnStarts
        system.energy = 0
        system.volume = prepared.farVolume - insideVolume
        system.gap = .infinity
        system.selfTerms.removeAll(keepingCapacity: true)
        if system.gradient.count != count {
            system.gradient = [Double](repeating: 0, count: count)
        } else {
            _ = system.gradient.withUnsafeMutableBytes { memset($0.baseAddress!, 0, $0.count) }
        }
        if system.volumeGradient.count != count {
            system.volumeGradient = [Double](repeating: 0, count: count)
        } else {
            _ = system.volumeGradient.withUnsafeMutableBytes { memset($0.baseAddress!, 0, $0.count) }
        }
        if wantHessian {
            if system.hessian.count != nnz {
                system.hessian = [Double](repeating: 0, count: nnz)
            } else {
                _ = system.hessian.withUnsafeMutableBytes { memset($0.baseAddress!, 0, $0.count) }
            }
            if system.volumeHessian.count != nnz {
                system.volumeHessian = [Double](repeating: 0, count: nnz)
            } else {
                _ = system.volumeHessian.withUnsafeMutableBytes { memset($0.baseAddress!, 0, $0.count) }
            }
        }
        if system.forces.count != obstacles.count {
            system.forces = [SIMD3<Double>](repeating: .zero, count: obstacles.count)
        } else {
            for i in system.forces.indices { system.forces[i] = .zero }
        }
        // Triangles of one colour share no node, so each colour's run in parallel without two writing one entry.
        let places = topology.places, local = local, active = active, model = model, filtered = filtered
        scratch.x.withUnsafeBufferPointer { xBuf in
        let xp = SendableReadPointer(base: xBuf.baseAddress!)
        system.gradient.withUnsafeMutableBufferPointer { gradient in
        system.volumeGradient.withUnsafeMutableBufferPointer { volumeGradient in
        system.hessian.withUnsafeMutableBufferPointer { hessian in
        system.volumeHessian.withUnsafeMutableBufferPointer { volumeHessian in
        scratch.energies.withUnsafeMutableBufferPointer { energyOut in
        scratch.volumes.withUnsafeMutableBufferPointer { volumeOut in
            let g = UncheckedSendableBuffer(gradient), vg = UncheckedSendableBuffer(volumeGradient)
            let h = UncheckedSendableBuffer(hessian), vh = UncheckedSendableBuffer(volumeHessian)
            let e = UncheckedSendableBuffer(energyOut), v = UncheckedSendableBuffer(volumeOut)
            for colour in topology.colours {
                let chunk = 96
                DiagnosticParallel.perform(iterations: (colour.count + chunk - 1) / chunk) { part in
                    withUnsafeTemporaryAllocation(of: simd_double3x3.self, capacity: 9) { blocks in
                        for index in colour[(part * chunk)..<Swift.min(colour.count, (part + 1) * chunk)] {
                            let a = Int(index)
                            Self.triangle(a, model: model, triangle: Int(active[a]), x: xp, local: local, places: places,
                                          starts: starts, blocks: wantHessian ? blocks.baseAddress! : nil, energy: e, volume: v,
                                          gradient: g, volumeGradient: vg, hessian: h, volumeHessian: vh, filtered: filtered)
                        }
                    }
                }
            }
        }}}}}}}
        for a in active.indices {
            let ea = scratch.energies[a]
            guard ea.isFinite else { return false }
            system.energy += ea
            system.volume += scratch.volumes[a]
        }
        // The table pose's leftover force, balanced.
        if !prepared.balance.isEmpty {
            let balance = prepared.balance
            for k in region.indices { for r in 0..<3 { system.energy -= balance[3 * k + r] * s.dent[k][r] } }
            for k in 0..<nodeUnknowns { system.gradient[k] -= balance[k] }
        }
        guard system.volume > 0 else { return false }
        if !contact {
            constrain(&system, hessian: wantHessian)
            return true
        }
        // External work is linear in wall displacement. Excluding it from the contact-free assembly above
        // keeps the table-pose balance independent of the load and leaves the symmetric Hessian unchanged.
        for (node, force) in base.localForces {
            let k = Int(local[node])
            guard k >= 0 else { continue }
            system.energy -= simd_dot(force, s.dent[k])
            system.gradient[3 * k] -= force.x
            system.gradient[3 * k + 1] -= force.y
            system.gradient[3 * k + 2] -= force.z
        }

        // Slides do work against the loads; a fixed prop's spring pulls it to its place.
        writePlacements(of: s, into: &scratch.places)
        for (o, unknown) in shiftUnknown.enumerated() where unknown >= 0 && bodies[o] == nil {
            let shift = s.shifts[unknown - nodeUnknowns]
            system.energy += 0.5 * springs[o] * shift * shift - loads[o] * shift
            system.gradient[unknown] += springs[o] * shift - loads[o]
            if wantHessian { system.hessian[pattern.diagonal[unknown]] += springs[o] }
        }
        // A body's inertia, weight and friction (BB-D39), and per body the left Jacobian of its turn.
        var jacobians = [simd_double3x3?](repeating: nil, count: obstacles.count)
        for (o, unknown) in shiftUnknown.enumerated() where unknown >= 0 {
            guard let body = bodies[o] else { continue }
            let (move, turn) = bodyState(o, s)
            addBody(body, row: unknown, move: move, turn: turn, to: &system, hessian: wantHessian)
            jacobians[o] = ShellDent.leftJacobian(turn)
        }
        guard pairsInto(scratch.y, at: scratch.places, limit: ShellDent.reach, near: &scratch.near,
                        nodesList: &scratch.nodesList, edgesList: &scratch.edgesList, result: &scratch.pairList) else {
            return false
        }
        let weight = kappa * prepared.nodeArea
        for pair in scratch.pairList {
            let (b, b1, b2) = ShellDent.barrier(pair.distance)
            system.gap = Swift.min(system.gap, pair.distance)
            system.energy += weight * b
            let g0 = pair.g0, g1 = pair.g1, g2 = pair.g2
            let u0 = pair.nodes.x >= 0 ? Int(local[Int(pair.nodes.x)]) : -1
            let u1 = pair.nodes.y >= 0 ? Int(local[Int(pair.nodes.y)]) : -1
            let u2 = pair.nodes.z >= 0 ? Int(local[Int(pair.nodes.z)]) : -1
            let slide = bodies[pair.obstacle] == nil ? shiftUnknown[pair.obstacle] : -1
            let gSum = g0 + g1 + g2
            let gs = slide >= 0 ? -simd_dot(gSum, directions[pair.obstacle]) : 0
            if pair.nodes.x >= 0 {
                system.forces[pair.obstacle] -= weight * b1 * g0
                if u0 >= 0 { for r in 0..<3 { system.gradient[3 * u0 + r] += weight * b1 * g0[r] } }
            }
            if pair.nodes.y >= 0 {
                system.forces[pair.obstacle] -= weight * b1 * g1
                if u1 >= 0 { for r in 0..<3 { system.gradient[3 * u1 + r] += weight * b1 * g1[r] } }
            }
            if pair.nodes.z >= 0 {
                system.forces[pair.obstacle] -= weight * b1 * g2
                if u2 >= 0 { for r in 0..<3 { system.gradient[3 * u2 + r] += weight * b1 * g2[r] } }
            }
            if slide >= 0 { system.gradient[slide] += weight * b1 * gs }
            // A body: moving it by `du` moves the pair's prop point by `du`, turning it by `dθ` by (J dθ) × lever.
            var row = -1
            var gb0 = SIMD3<Double>.zero, gb1 = SIMD3<Double>.zero
            if let jacobian = jacobians[pair.obstacle] {
                row = shiftUnknown[pair.obstacle]
                gb0 = -gSum
                gb1 = jacobian.transpose * simd_cross(pair.lever, gb0)
                for i in 0..<3 {
                    system.gradient[row + i] += weight * b1 * gb0[i]
                    system.gradient[row + 3 + i] += weight * b1 * gb1[i]
                }
            }
            guard wantHessian else { continue }
            let h = weight * b2
            for n in 0..<3 {
                let un = n == 0 ? u0 : n == 1 ? u1 : u2
                guard un >= 0 else { continue }
                let gn = pick(n, g0, g1, g2)
                for m in 0..<3 {
                    let um = m == 0 ? u0 : m == 1 ? u1 : u2
                    guard um >= 0, un >= um else { continue }
                    let gm = pick(m, g0, g1, g2)
                    if un == um {
                        for c in 0..<3 {
                            let baseSlot = starts[3 * um + c] - c
                            for r in c..<3 {
                                system.hessian[baseSlot + r] += h * gn[r] * gm[c]
                            }
                        }
                    } else {
                        let index = pattern.neighbourIndex(un, below: um)
                        for c in 0..<3 {
                            let colStart = starts[3 * um + c] + (3 - c) + 3 * index
                            for r in 0..<3 {
                                system.hessian[colStart + r] += h * gn[r] * gm[c]
                            }
                        }
                    }
                }
                if slide >= 0 {
                    for r in 0..<3 { system.hessian[pattern.slot(slide, 3 * un + r)] += h * gs * gn[r] }
                }
                if row >= 0 {
                    for i in 0..<3 { for r in 0..<3 { system.hessian[pattern.slot(row + i, 3 * un + r)] += h * gb0[i] * gn[r] } }
                    for i in 0..<3 { for r in 0..<3 { system.hessian[pattern.slot(row + 3 + i, 3 * un + r)] += h * gb1[i] * gn[r] } }
                }
            }
            if slide >= 0 { system.hessian[pattern.diagonal[slide]] += h * gs * gs }
            if row >= 0 {
                @inline(__always) func gbAt(_ idx: Int) -> Double { idx < 3 ? gb0[idx] : gb1[idx - 3] }
                for i in 0..<6 { for j in 0...i { system.hessian[pattern.slot(row + i, row + j)] += h * gbAt(i) * gbAt(j) } }
            }
        }
        // The floor (BB-D49): the same barrier on each node's height over it. A plane is nearest a triangle or an edge
        // at a corner, so the nodes are all its pairs, and each touches only its own block of the Hessian.
        if let floor {
            let n = floor.normal
            for rawK in grounded {
                let k = Int(rawK)
                let d = floor.distance(scratch.y[region[k]])
                guard d > 0 else { return false }
                guard d < ShellDent.reach else { continue }
                let (b, b1, b2) = ShellDent.barrier(d)
                system.energy += weight * b
                system.floorPush -= weight * b1
                for r in 0..<3 { system.gradient[3 * k + r] += weight * b1 * n[r] }
                guard wantHessian else { continue }
                let h = weight * b2
                for c in 0..<3 { for r in c..<3 { system.hessian[starts[3 * k + c] + r - c] += h * n[r] * n[c] } }
            }
        }
        // The wall against itself (BX-53), the same barrier, its Gauss–Newton term whole as IPC assembles it (BB-D66): each
        // node's own block here, and the blocks between a pair's nodes, which the mesh's pattern mostly lacks, as terms
        // the step's factorization adds (`Coupling`). With its own blocks only, two sheets pressed together were held
        // where they were as if each met a fixed wall, and Newton crept as they moved together, a few percent a step.
        guard selfPairsInto(scratch.y, limit: ShellDent.reach, into: &scratch.selfPairList) else { return false }
        if wantHessian { system.selfTerms.reserveCapacity(scratch.selfPairList.count) }
        let held = prepared.held
        for pair in scratch.selfPairList {
            let (b, b1, b2) = ShellDent.barrier(pair.distance)
            system.energy += weight * b
            let h = wantHessian ? weight * b2 : 0
            var nodes = SIMD4<Int32>(repeating: -1)
            var moving: UInt8 = 0
            for n in 0..<4 {
                let k = Int(local[Int(pair.nodes[n])])
                guard k >= 0 else { continue }
                if wantHessian && !held[k] { nodes[n] = Int32(k) }
                let g = pair.gradient(n)
                // A nearest point on a corner or edge gives its unused nodes zero weight. Those nodes add neither
                // force nor stiffness, and joining them can inflate the sparse factor for a folded wall.
                guard g != .zero else { continue }
                for r in 0..<3 { system.gradient[3 * k + r] += weight * b1 * g[r] }
                guard wantHessian else { continue }
                for c in 0..<3 { for r in c..<3 { system.hessian[starts[3 * k + c] + r - c] += h * g[r] * g[c] } }
                if !held[k] { moving |= 1 << n }
            }
            // Only a term joining two free nodes adds blocks off the mesh's own (its own blocks are summed above).
            if moving.nonzeroBitCount >= 2 {
                system.selfTerms.append(SelfTerm(nodes: nodes, active: moving, g: pair.g, weight: h))
            }
        }
        constrain(&system, hessian: wantHessian)
        return true
    }

    /// A body's share of the incremental potential (BB-D39), its unknowns from `row`: inertia over the step (implicit
    /// Euler, turning linearized about the start as rigid bodies in IPC take it), the work of its weight, and Coulomb
    /// friction against the wall at the last step's contacts, smoothed under `stickSpeed` (IPC's lagged friction, here on
    /// the prop alone: the wall's own slip under it is left out). Turning is damped as the rigid step damps it.
    private func addBody(_ body: ShellDent.Obstacle.Body, row: Int, move: SIMD3<Double>, turn: SIMD3<Double>,
                         to system: inout System, hessian wantHessian: Bool) {
        let h = body.step, m = body.mass, inertia = body.inertia
        let lag = move - h * body.velocity
        let spin = turn - h * exp(-0.45 * h) * body.angularVelocity
        system.energy += 0.5 * m / (h * h) * simd_length_squared(lag) + 0.5 / (h * h) * simd_dot(spin, inertia * spin)
            - m * simd_dot(body.gravity, move)
        var gu = m / (h * h) * lag - m * body.gravity
        var gt = inertia * spin / (h * h)
        var huu = matrix_identity_double3x3 * (m / (h * h)), htu = simd_double3x3(), htt = inertia * (1 / (h * h))
        if !body.contacts.isEmpty {
            let rotation = ShellDent.rotation(turn), jacobian = ShellDent.leftJacobian(turn)
            let epsilon = ShellDent.stickSpeed * h
            for contact in body.contacts {
                let rotated = rotation * contact.lever
                let slip = move + rotated - contact.lever
                let n = contact.normal
                let tangent = slip - simd_dot(slip, n) * n
                let y = simd_length(tangent)
                let scale = ShellDent.friction * contact.force
                let inside = y < epsilon
                system.energy += scale * (inside ? -y * y * y / (3 * epsilon * epsilon) + y * y / epsilon + epsilon / 3 : y)
                // The slip's change with the turn.
                let a = -ShellDent.skew(rotated) * jacobian
                // f1(y)/y, and f1'(y): the smoothed friction's slope over the slip, and its rise.
                let ratio = inside ? 2 / epsilon - y / (epsilon * epsilon) : 1 / y
                let rise = inside ? 2 / epsilon - 2 * y / (epsilon * epsilon) : 0
                let force = scale * ratio * tangent
                gu += force
                gt += a.transpose * force
                guard wantHessian else { continue }
                let plane = matrix_identity_double3x3 - simd_double3x3(columns: (n * n.x, n * n.y, n * n.z))
                var block = plane * (scale * ratio)
                if y > 0 {
                    let unit = tangent / y
                    let outer = simd_double3x3(columns: (unit * unit.x, unit * unit.y, unit * unit.z))
                    block = scale * (rise * outer + ratio * (plane - outer))
                }
                huu += block
                htu += a.transpose * block
                htt += a.transpose * block * a
            }
        }
        for i in 0..<3 {
            system.gradient[row + i] += gu[i]
            system.gradient[row + 3 + i] += gt[i]
        }
        guard wantHessian else { return }
        for i in 0..<3 {
            for j in 0...i {
                system.hessian[pattern.slot(row + i, row + j)] += huu[j][i]
                system.hessian[pattern.slot(row + 3 + i, row + 3 + j)] += htt[j][i]
            }
            for j in 0..<3 { system.hessian[pattern.slot(row + 3 + i, row + j)] += htu[j][i] }
        }
    }

    /// `system` with the held nodes' rows and columns made identity rows with no gradient and no volume change.
    private func constrain(_ system: inout System, hessian wantHessian: Bool) {
        guard !prepared.clearSlots.isEmpty else { return }
        for (k, held) in prepared.held.enumerated() where held {
            for r in 0..<3 {
                system.gradient[3 * k + r] = 0
                system.volumeGradient[3 * k + r] = 0
            }
        }
        if wantHessian {
            for slot in prepared.clearSlots {
                system.hessian[Int(slot)] = 0
                system.volumeHessian[Int(slot)] = 0
            }
            for slot in prepared.unitSlots { system.hessian[Int(slot)] = 1 }
        }
    }

    // MARK: Steps

    /// Each node's drawn move for a step written into `moved`.
    private func writeMotion(_ move: State, into moved: inout [SIMD3<Double>]) {
        if moved.count != base.drawn.count {
            moved = [SIMD3<Double>](repeating: .zero, count: base.drawn.count)
        } else {
            _ = moved.withUnsafeMutableBytes { memset($0.baseAddress!, 0, $0.count) }
        }
        moved.withUnsafeMutableBufferPointer { mb in
            let mp = mb.baseAddress!
            for (k, i) in region.enumerated() { mp[i] = move.dent[k] }
        }
    }

    /// Prop `o`'s place a fraction `t` along `move` from `s`: a slide's shift goes along it, a body's move and turn
    /// (BB-D39) are its unknowns taken along it.
    func placement(_ o: Int, _ s: State, _ move: State, at t: Double) -> ShellDent.Placement {
        let unknown = shiftUnknown[o]
        guard unknown >= 0 else { return ShellDent.Placement(shift: SIMD3<Double>.zero + t * SIMD3<Double>.zero) }
        let k = unknown - nodeUnknowns
        guard let body = bodies[o] else {
            return ShellDent.Placement(shift: directions[o] * s.shifts[k] + t * (directions[o] * move.shifts[k]))
        }
        let from = bodyState(o, s), along = bodyState(o, move)
        return Self.placement(body, move: from.move + t * along.move, turn: from.turn + t * along.turn)
    }

    /// The largest fraction of `move` (from `s`) that closes no contact pair by more than four fifths of its gap:
    /// additive CCD per pair within reach of the move.
    private func safeFraction(_ s: State, _ move: State, scratch: RunScratch) -> Double {
        writeDrawnPositions(of: s, y: &scratch.y)
        writeMotion(move, into: &scratch.moved)
        // The floor's gap shrinks linearly along the step, so its fraction is exact.
        var fraction = 1.0
        if let floor {
            for rawK in grounded {
                let i = region[Int(rawK)]
                let toward = -simd_dot(floor.normal, scratch.moved[i])
                guard toward > 0 else { continue }
                fraction = Swift.min(fraction, 0.8 * floor.distance(scratch.y[i]) / toward)
            }
        }
        var largest = 0.0
        for i in region { largest = Swift.max(largest, simd_length(scratch.moved[i])) }
        let travels = obstacles.indices.map { travel($0, move) }
        let slideLargest = travels.reduce(0) { Swift.max($0, $1) }
        // The wall against itself (BX-53).
        if largest > 0 { fraction = selfSafeFraction(scratch.y, scratch.moved, within: fraction, scratch: scratch) }
        writePlacements(of: s, into: &scratch.places)
        guard largest + slideLargest > 0,
              pairsInto(scratch.y, at: scratch.places, limit: ShellDent.reach + largest + slideLargest,
                        near: &scratch.near, nodesList: &scratch.nodesList, edgesList: &scratch.edgesList,
                        result: &scratch.pairList)
        else { return fraction }
        for pair in scratch.pairList {
            var reach = 0.0
            for n in 0..<3 where pair.nodes[n] >= 0 { reach = Swift.max(reach, simd_length(scratch.moved[Int(pair.nodes[n])])) }
            reach += travels[pair.obstacle]
            guard reach > 0 else { continue }
            let target = 0.2 * pair.distance
            var t = 0.0
            var step = (1 - 0.2) * pair.distance / reach
            for _ in 0..<60 {
                if t + step >= fraction { break }
                t += step
                guard let d = distance(of: pair, at: t, y: scratch.y, moved: scratch.moved,
                                       place: placement(pair.obstacle, s, move, at: t)),
                      d > target else {
                    fraction = Swift.min(fraction, t)
                    break
                }
                step = 0.9 * d / reach
            }
            // A nearly tangential pair can use all 60 iterations while still far short
            // of the proposed step. Never accept the unexamined tail on exhaustion.
            if t + step < fraction,
               !separatedFromSlidingBox(pair, state: s, move: move, y: scratch.y, moved: scratch.moved,
                                        from: t, to: fraction, target: target) {
                fraction = t
            }
        }
        return fraction
    }

    /// A translating box and an affine primitive stay separated if one fixed plane
    /// separates every vertex from the entire box at both ends. Its support is over
    /// all eight corners, so a switch of nearest face or edge cannot invalidate it.
    /// A rotating body has no such endpoint guarantee; keep the verified prefix.
    private func separatedFromSlidingBox(_ pair: Pair, state: State, move: State,
                                         y: [SIMD3<Double>], moved: [SIMD3<Double>],
                                         from start: Double, to end: Double, target: Double) -> Bool {
        let o = pair.obstacle
        guard bodies[o] == nil, case .box(let centre, let axes, let half) = obstacles[o].shape else { return false }
        let direction = pair.g0 + pair.g1 + pair.g2
        let length = simd_length(direction)
        guard length.isFinite, length > 0 else { return false }
        let n = direction / length
        let support = simd_dot(half, simd_abs(axes.transpose * n))
        let a = centre + placement(o, state, move, at: start).shift
        let b = centre + placement(o, state, move, at: end).shift
        for lane in 0..<3 where pair.nodes[lane] >= 0 {
            let i = Int(pair.nodes[lane])
            let first = y[i] + start * moved[i] - a
            let last = y[i] + end * moved[i] - b
            guard simd_dot(n, first) > support + target, simd_dot(n, last) > support + target else { return false }
        }
        return true
    }

    private func distance(of pair: Pair, at t: Double, y: [SIMD3<Double>], moved: [SIMD3<Double>],
                          place: ShellDent.Placement) -> Double? {
        let obstacle = obstacles[pair.obstacle]
        func at(_ node: Int32) -> SIMD3<Double> { y[Int(node)] + t * moved[Int(node)] }
        if pair.nodes.y < 0 {
            guard let hit = obstacle.nearest(to: at(pair.nodes.x), at: place, limit: .infinity) else { return nil }
            return hit.inside ? 0 : hit.distance
        }
        if pair.nodes.z < 0 {
            // Edge–edge: the prop's edge nearest along the pair's normal at the start. Recover it from the prop's edges.
            let a = at(pair.nodes.x), b = at(pair.nodes.y)
            var best = Double.infinity
            let low = simd_min(a, b) - pair.distance - 0.01, high = simd_max(a, b) + pair.distance + 0.01
            for (p0, p1) in obstacle.features(at: place, near: low, high).edges {
                let (s, u) = ShellDent.closestOnSegments(p0, p1, a, b)
                best = Swift.min(best, simd_distance(p0 + s * (p1 - p0), a + u * (b - a)))
            }
            return best
        }
        let a = at(pair.nodes.x), b = at(pair.nodes.y), c = at(pair.nodes.z)
        if case .sphere(let centre, let radius) = obstacle.shape {
            let p = place.apply(centre)
            return simd_distance(p, ShellDent.closestOnTriangle(p, a, b, c).point) - radius
        }
        var best = Double.infinity
        let low = simd_min(a, simd_min(b, c)) - pair.distance - 0.01, high = simd_max(a, simd_max(b, c)) + pair.distance + 0.01
        for p in obstacle.features(at: place, near: low, high).points {
            best = Swift.min(best, simd_distance(p, ShellDent.closestOnTriangle(p, a, b, c).point))
        }
        return best
    }

    /// The start a dent gives: its displacement over the region. Props start where the scene has them.
    func state(from start: ShellDent.Dent?) -> State {
        var state = zero
        guard let start else { return state }
        for (k, i) in region.enumerated() where !prepared.held[k] { state.dent[k] = start.displacement[i] }
        return state
    }

    /// The start a dent at another gas, or with props since moved, predicts: within `ShellDent.blend` of a prop where it
    /// was, the wall where it stood, moved as that prop moved; farther out, the dent carried with this base (which holds
    /// the new gas); blended between. Near the props it is the last intersection-free wall, elsewhere close to the new
    /// equilibrium, so Newton starts near both.
    func state(predicting start: ShellDent.Dent) -> State {
        var state = zero
        let moves = obstacles.indices.map { o in
            start.obstacles.count == obstacles.count ? obstacles[o].translation(from: start.obstacles[o]) ?? .zero : .zero
        }
        let blend = ShellDent.blend
        let boxes = start.obstacles.map { old in (old.bounds.lower - blend, old.bounds.upper + blend) }
        for (k, i) in region.enumerated() where !prepared.held[k] {
            let stood = start.wall[i], carried = base.drawn[i] + start.displacement[i]
            var weight = 0.0, move = SIMD3<Double>.zero
            for (o, old) in start.obstacles.enumerated()
            where simd_reduce_max(boxes[o].0 - stood) <= 0 && simd_reduce_max(stood - boxes[o].1) <= 0 {
                guard let hit = old.nearest(to: stood, offset: .zero, limit: blend) else { continue }
                let w = 1 - Swift.min((hit.inside ? 0 : hit.distance) / blend, 1)
                if w > weight {
                    weight = w
                    move = o < moves.count ? moves[o] : .zero
                }
            }
            state.dent[k] = carried + weight * (stood + move - carried) - base.drawn[i]
        }
        return state
    }

    /// The start that keeps a dent's wall where it stood, at this base's gas.
    func state(holding start: ShellDent.Dent) -> State {
        var state = zero
        for (k, i) in region.enumerated() where !prepared.held[k] { state.dent[k] = start.wall[i] - base.drawn[i] }
        return state
    }

    /// The volume of the props whose probes the wall at `s` encloses (winding number over its triangles above one
    /// half; the mouth's small opening barely counts), metres³.
    func insideVolume(at s: State) -> Double {
        var y = drawnPositions(s)
        var places = placements(s)
        return insideVolume(at: s, y: &y, places: &places)
    }

    private func insideVolume(at s: State, y: inout [SIMD3<Double>], places: inout [ShellDent.Placement]) -> Double {
        writeDrawnPositions(of: s, y: &y)
        writePlacements(of: s, into: &places)
        var total = 0.0
        for (o, obstacle) in obstacles.enumerated() {
            let placed = obstacle.placed(places[o])
            guard Self.winding(of: placed.probe, wall: y, triangles: model.shell.triangles) > 0.5 else { continue }
            total += placed.volume
        }
        return total
    }

    /// How many times the outward-facing wall winds about `p` (solid angles, Van Oosterom and Strackee 1983).
    static func winding(of p: SIMD3<Double>, wall y: [SIMD3<Double>], triangles: [SIMD3<Int32>]) -> Double {
        var total = 0.0
        for t in triangles {
            let a = y[Int(t.x)] - p, b = y[Int(t.y)] - p, c = y[Int(t.z)] - p
            let la = simd_length(a), lb = simd_length(b), lc = simd_length(c)
            let numerator = simd_dot(a, simd_cross(b, c))
            let denominator = la * lb * lc + simd_dot(a, b) * lc + simd_dot(a, c) * lb + simd_dot(b, c) * la
            total += 2 * atan2(numerator, denominator)
        }
        return total / (4 * .pi)
    }

    /// The damping tried after `d` is refused.
    static func raised(_ d: Double) -> Double { Swift.max(1e-8, d * 10) }

    /// Newton from `state`, which must be admissible. `guess` is the damping the last solve's first step took, where
    /// this one's first step looks first (BB-D37).
    func run(from start: State, budget: Double, tolerance: Double, damping guess: Double = 0,
             stop: (() -> Bool)? = nil, fineWall: ShellDent.FineWallCheck? = nil) throws -> ShellDent.Dent {
        let raised = Self.raised
        let began = Date()
        var shortenedFineWallStep = false
        var context = self
        let atmosphere = InflationShell.atmosphere, air = base.freeAir
        let scratch = RunScratch(context, start: start)
        if prepared.balance.isEmpty {
            guard profiled("balance", { context.assembleInto(zero, hessian: false, contact: false, system: &scratch.trialSystem, scratch: scratch) })
            else { throw ShellDent.Failure.noEquilibrium }
            let pressure = atmosphere * (air / scratch.trialSystem.volume - 1)
            prepared.restVolume = scratch.trialSystem.volume
            prepared.balance = (0..<nodeUnknowns).map {
                scratch.trialSystem.gradient[$0] - pressure * scratch.trialSystem.volumeGradient[$0]
            }
        }
        let basePressure = atmosphere * (air / prepared.restVolume - 1)
        // A prop inside the wall at the start (BX-50) takes up room the gas would fill; one outside dents it instead.
        context.insideVolume = insideVolume(at: start, y: &scratch.y, places: &scratch.places)
        // Pressure balances the barrier at about a quarter of its reach.
        context.kappa = Swift.max(abs(basePressure), 1000) / (4.3 * ShellDent.reach)
        var state = start
        guard context.assembleInto(state, hessian: true, system: &scratch.system, scratch: scratch) else {
            throw ShellDent.Failure.noEquilibrium
        }
        let unknownCount = pattern.unknownCount
        func writeResidual(from s: System, into out: inout [Double]) {
            let p = atmosphere * (air / s.volume - 1)
            out.withUnsafeMutableBufferPointer { dst in
                s.gradient.withUnsafeBufferPointer { grad in
                    s.volumeGradient.withUnsafeBufferPointer { vGrad in
                        let dp = dst.baseAddress!, gp = grad.baseAddress!, vp = vGrad.baseAddress!
                        for i in 0..<unknownCount { dp[i] = gp[i] - p * vp[i] }
                    }
                }
            }
        }
        func norm(_ v: [Double]) -> Double {
            v.withUnsafeBufferPointer { buf in
                let p = buf.baseAddress!
                var sum = 0.0
                for i in 0..<buf.count { sum += p[i] * p[i] }
                return sum.squareRoot()
            }
        }
        func dot(_ a: [Double], _ b: [Double]) -> Double {
            a.withUnsafeBufferPointer { ab in
                b.withUnsafeBufferPointer { bb in
                    let ap = ab.baseAddress!, bp = bb.baseAddress!
                    var sum = 0.0
                    for i in 0..<ab.count { sum += ap[i] * bp[i] }
                    return sum
                }
            }
        }
        func converged(_ s: System, _ r: [Double]) -> Bool {
            let p = atmosphere * (air / s.volume - 1)
            return norm(r) <= tolerance * (abs(p) + 1_000) * norm(s.volumeGradient)
        }
        writeResidual(from: scratch.system, into: &scratch.current)
        var iterations = 0, damping = 0.0, needed = 0.0
        var done = converged(scratch.system, scratch.current)
        let factorizer = topology.factorizer
        let nnz = pattern.rowIndices.count
        // Prep and initial assemblies share the solve budget but cannot replace its first Newton trial. A current,
        // uncancelled request gets one step even when that setup used the whole slice; all following steps remain timed.
        while !done && iterations < 100 && (iterations == 0 || Date().timeIntervalSince(began) < budget) && !(stop?() ?? false) {
            iterations += 1
            let p = atmosphere * (air / scratch.system.volume - 1)
            var diagonal = 0.0
            func build() {
                scratch.matrix.withUnsafeMutableBufferPointer { mBuf in
                    scratch.system.hessian.withUnsafeBufferPointer { hBuf in
                        scratch.system.volumeHessian.withUnsafeBufferPointer { vhBuf in
                            let mp = mBuf.baseAddress!, hp = hBuf.baseAddress!, vhp = vhBuf.baseAddress!
                            for i in 0..<nnz { mp[i] = hp[i] - p * vhp[i] }
                        }
                    }
                }
                // A loaded prop not yet touching has no stiffness along its slide, and the unpivoted factorization stalls
                // on a zero pivot: until the barrier holds it, its step is taken as if a spring of load over reach did
                // (only in the step, as modified Newton does), so it moves about `reach` a step.
                for (o, unknown) in shiftUnknown.enumerated() where unknown >= 0 && loads[o] > 0 {
                    let slot = pattern.diagonal[unknown]
                    scratch.matrix[slot] = Swift.max(scratch.matrix[slot], loads[o] / ShellDent.reach)
                }
                // The mean diagonal of the rows that move (held rows are identity rows).
                var diagonalSum = 0.0, diagonalCount = 0
                for (u, slot) in pattern.diagonal.enumerated() where u >= nodeUnknowns || !prepared.held[u / 3] {
                    diagonalSum += abs(scratch.matrix[slot])
                    diagonalCount += 1
                }
                diagonal = diagonalSum / Double(Swift.max(diagonalCount, 1))
            }
            build()
            var coupling: Coupling? = nil
            var whole = true
            func updateCoupling() {
                // The wall's contact with itself couples nodes the mesh does not join (BB-D66).
                coupling = profiled("couple") {
                    topology.coupling(for: scratch.system.selfTerms)
                }
                whole = coupling != nil || scratch.system.selfTerms.isEmpty
            }
            updateCoupling()
            let alpha = atmosphere * air / (scratch.system.volume * scratch.system.volume)
            // A matrix refused undamped is first filtered rather than damped: a compressed triangle's elastic Hessian can
            // have more negative curvature than the gas lifts, and damping enough for it slows every node (BB-D57). The
            // solve keeps the filtered Hessian to its end, as projected Newton filters where the unfiltered model fails
            // (Chen et al. 2024); a solve that never needs it keeps Newton's own steps.
            func filter() -> Bool {
                guard !context.filtered else { return false }
                context.filtered = true
                guard context.assembleInto(state, hessian: true, system: &scratch.trialSystem, scratch: scratch) else { return false }
                swap(&scratch.system, &scratch.trialSystem)
                build()
                updateCoupling()
                return true
            }
            // The step at damping `d`, false where the damped matrix with the gas's term is not positive definite (then a
            // descent direction is not certain). Damping adds to every diagonal, so a matrix refused at `d` is refused at
            // any less, and one taken at `d` at any more.
            // Whether the last step solved with the wall's whole contact with itself: where the coupled pattern's analysis
            // fails, the mesh's own keeps only each node's block and creeps, so its short steps do not end the solve.
            func tried(_ d: Double) -> Bool {
                let ok = profiled("factor") {
                    if let coupling {
                        coupling.writeValues(from: scratch.matrix, diagonalDelta: d > 0 ? d * diagonal : 0,
                                             adding: scratch.system.selfTerms, into: &scratch.coupledValues)
                        return coupling.factorizer.solveInto(&scratch.coupledValues, rhs: scratch.current, negateRhs: true,
                                                              u: scratch.system.volumeGradient, alpha: alpha, step: &scratch.step)
                    }
                    scratch.regularized.withUnsafeMutableBufferPointer { dst in
                        scratch.matrix.withUnsafeBufferPointer { src in
                            _ = memcpy(dst.baseAddress!, src.baseAddress!, nnz * MemoryLayout<Double>.stride)
                        }
                        if d > 0 {
                            let delta = d * diagonal
                            for slot in pattern.diagonal { dst[slot] += delta }
                        }
                    }
                    return factorizer.solveInto(&scratch.regularized, rhs: scratch.current, negateRhs: true,
                                                u: scratch.system.volumeGradient, alpha: alpha, step: &scratch.step)
                }
                guard ok, dot(scratch.step, scratch.current) < 0 else {
                    countProfiled("retries", 1)
                    return false
                }
                return true
            }
            // Past a refused damping the step takes the next taken one up the climb from it (`raised` over and over, below
            // 1e9), the rung climbing it one at a time would end at. Refusal being monotone in damping, that rung is
            // found by an unbounded search instead (Bentley and Yao 1976), in a few factorizations rather than one a
            // rung: the rung below `hint` first (refused, so is every rung below), then galloping up from `hint`, or
            // else no damping and bisection below it. `refused` is the highest rung known refused, -1 if none.
            func climb(from d: Double, hint: Double, refused known: Int) -> (damping: Double, step: [Double])? {
                var rungs = [d]
                while raised(rungs[rungs.count - 1]) < 1e9 && !(stop?() ?? false) { rungs.append(raised(rungs[rungs.count - 1])) }
                var refused = known, taken = rungs.count, steps: [Int: [Double]] = [:]
                func probe(_ i: Int) {
                    if tried(rungs[i]) { steps[i] = scratch.step; taken = Swift.min(taken, i) } else { refused = Swift.max(refused, i) }
                }
                let h = Swift.max(hint > 0 ? rungs.firstIndex { $0 >= hint } ?? rungs.count - 1 : 0, refused + 1)
                if h - 1 > refused && !(stop?() ?? false) { probe(h - 1) }
                if taken == rungs.count {
                    // Up from the hint 1, 2, 4… rungs at a time, the top rung last.
                    var i = h, gap = 1
                    while taken == rungs.count && refused < rungs.count - 1 && !(stop?() ?? false) {
                        probe(Swift.min(i, rungs.count - 1))
                        i += gap
                        gap *= 2
                    }
                } else if !(stop?() ?? false) && refused < 0 && taken > 0 {
                    probe(0)
                }
                while taken < rungs.count && taken - refused > 1 && !(stop?() ?? false) { probe((refused + taken) / 2) }
                guard !(stop?() ?? false), taken < rungs.count else { return nil }
                topology.climbed = rungs[taken]
                return (rungs[taken], steps[taken]!)
            }
            // The first step tries no damping, then (refused) the filtered Hessian undamped, and only then the least
            // damping on the ladder (0, then 1e-8 up tenfold) whose matrix is taken, looking first where the last solve's
            // first step ended (`guess`), as interior-point solvers start their inertia correction from the last one
            // (IPOPT; BB-D37), else where the last climb ended.
            var known: (damping: Double, step: [Double])?
            if iterations == 1 {
                if !(stop?() ?? false), tried(0) {
                    known = (0, scratch.step)
                } else if !(stop?() ?? false), filter(), !(stop?() ?? false), tried(0) {
                    known = (0, scratch.step)
                } else if !(stop?() ?? false) {
                    known = climb(from: 0, hint: guess > 0 ? guess : topology.climbed, refused: 0)
                }
                damping = known?.damping ?? 1e9
            }
            var accepted = false, settled = false
            while damping < 1e9 && !(stop?() ?? false) {
                if let known, known.damping == damping {
                    scratch.step.withUnsafeMutableBytes { d in
                        known.step.withUnsafeBytes { s in
                            if let da = d.baseAddress, let sa = s.baseAddress, UnsafeRawPointer(da) != sa { d.copyMemory(from: s) }
                        }
                    }
                } else if !tried(damping) {
                    if filter() {
                        known = nil
                        damping = 0
                        continue
                    } else if let next = climb(from: damping, hint: topology.climbed, refused: 0) {
                        known = next
                        damping = next.damping
                        continue
                    } else {
                        break
                    }
                }
                known = nil
                if stop?() == true { break }
                let slope = dot(scratch.step, scratch.current)
                let rCount = region.count, sRows = pattern.shiftRows
                scratch.step.withUnsafeBufferPointer { sBuf in
                    let sp = sBuf.baseAddress!
                    scratch.move.dent.withUnsafeMutableBufferPointer { mdBuf in
                        let mdp = mdBuf.baseAddress!
                        for k in 0..<rCount { mdp[k] = SIMD3(sp[3 * k], sp[3 * k + 1], sp[3 * k + 2]) }
                    }
                    scratch.move.shifts.withUnsafeMutableBufferPointer { msBuf in
                        let msp = msBuf.baseAddress!
                        for k in 0..<sRows { msp[k] = sp[nodeUnknowns + k] }
                    }
                }
                var largest = 0.0
                for d in scratch.move.dent { largest = Swift.max(largest, simd_length(d)) }
                for (o, unknown) in shiftUnknown.enumerated() where unknown >= 0 {
                    // A slide's length, or how far a body's step moves any point of it.
                    largest = Swift.max(largest, bodies[o] == nil ? abs(scratch.move.shifts[unknown - nodeUnknowns]) : travel(o, scratch.move))
                }
                // IPC's termination (Li et al. 2020): Newton's own step, undamped, moving nothing as far as `settle` ends
                // the solve. The residual's test alone can stay unmet there: where the wall is pressed on itself the
                // Hessian leaves out the barrier's curvature and filters the squeezed membrane, and its last digits creep
                // while nothing moves.
                if damping == 0 && whole && largest < ShellDent.settle {
                    settled = true
                    break
                }
                // No node moves more than 5 mm in a step, and no contact pair closes by more than four fifths. The cap
                // comes first: a free prop's slide meets no stiffness until it touches, so its full step can be metres,
                // and contact pairs are only sought within reach of the move.
                let cap = Swift.min(1, 0.005 / Swift.max(largest, 1e-300))
                if cap < 1 {
                    scratch.move.dent.withUnsafeMutableBufferPointer { mdBuf in
                        let mdp = mdBuf.baseAddress!
                        for k in 0..<rCount { mdp[k] *= cap }
                    }
                    scratch.move.shifts.withUnsafeMutableBufferPointer { msBuf in
                        let msp = msBuf.baseAddress!
                        for k in 0..<sRows { msp[k] *= cap }
                    }
                }
                var factor = profiled("ccd") { context.safeFraction(state, scratch.move, scratch: scratch) }
                let first = factor
                while factor >= first / 64 && factor > 1e-14 && !(stop?() ?? false) {
                    state.dent.withUnsafeBufferPointer { sdBuf in
                        scratch.move.dent.withUnsafeBufferPointer { mdBuf in
                            scratch.trial.dent.withUnsafeMutableBufferPointer { tdBuf in
                                let sdp = sdBuf.baseAddress!, mdp = mdBuf.baseAddress!, tdp = tdBuf.baseAddress!
                                for k in 0..<rCount { tdp[k] = sdp[k] + factor * mdp[k] }
                            }
                        }
                    }
                    state.shifts.withUnsafeBufferPointer { ssBuf in
                        scratch.move.shifts.withUnsafeBufferPointer { msBuf in
                            scratch.trial.shifts.withUnsafeMutableBufferPointer { tsBuf in
                                let ssp = ssBuf.baseAddress!, msp = msBuf.baseAddress!, tsp = tsBuf.baseAddress!
                                for k in 0..<sRows { tsp[k] = ssp[k] + factor * msp[k] }
                            }
                        }
                    }
                    if profiled("assemble", { context.assembleInto(scratch.trial, hessian: true, system: &scratch.trialSystem, scratch: scratch) }) {
                        if stop?() == true { break }
                        let gas = atmosphere * ((scratch.trialSystem.volume - scratch.system.volume)
                            - air * Foundation.log1p((scratch.trialSystem.volume - scratch.system.volume) / scratch.system.volume))
                        let change = scratch.trialSystem.energy - scratch.system.energy + gas
                        let roundoff = 1e-13 * (abs(scratch.system.energy) + atmosphere * scratch.system.volume)
                        let decreasesEnergy = change <= 1e-4 * factor * cap * slope
                        if decreasesEnergy || abs(change) <= roundoff {
                            writeResidual(from: scratch.trialSystem, into: &scratch.trialResidual)
                            if decreasesEnergy || norm(scratch.trialResidual) < norm(scratch.current) {
                                if stop?() == true { break }
                                if let fineWall {
                                    let decision = fineWall(.init(region: region, displacement: state.dent,
                                                                  direction: scratch.move.dent, fraction: factor),
                                                            shortenedFineWallStep)
                                    if decision == .newCrossing {
                                        shortenedFineWallStep = true
                                        factor /= 2
                                        continue
                                    }
                                    // A shorter ray may still pass through the same crossing. Once witnessed, only
                                    // accept a prefix proved clear. With just a local load, try a shorter prefix
                                    // when the continuous bounds for this one are inconclusive.
                                    if shortenedFineWallStep && decision != .proven {
                                        if obstacles.isEmpty, !base.localForces.isEmpty, decision == .unproven {
                                            factor /= 2
                                            continue
                                        }
                                        break
                                    }
                                }
                                if stop?() == true { break }
                                swap(&state, &scratch.trial)
                                swap(&scratch.system, &scratch.trialSystem)
                                swap(&scratch.current, &scratch.trialResidual)
                                accepted = true
                                break
                            }
                        }
                    }
                    factor /= 2
                }
                if accepted {
                    if iterations == 1 { needed = damping }
                    // Lowered gently: a wall that needs damping (a crease under compression) needs it again next step,
                    // and every refused try costs a factorization.
                    damping = damping < 1e-7 ? 0 : damping / 2
                    break
                }
                if shortenedFineWallStep { break }
                countProfiled("retries", 1)
                damping = raised(damping)
            }
            if settled {
                done = true
                break
            }
            if !accepted { break }
            // A loaded prop the wall does not hold up slides away along its load.
            for (o, unknown) in shiftUnknown.enumerated() where unknown >= 0 && loads[o] > 0
            && abs(state.shifts[unknown - nodeUnknowns]) > ShellDent.slideLimit {
                throw ShellDent.Failure.slides
            }
            done = converged(scratch.system, scratch.current)
            if shortenedFineWallStep { break }
        }
        countProfiled("runs", 1)
        countProfiled("iterations", Double(iterations))
        var displacement = [SIMD3<Double>](repeating: .zero, count: base.drawn.count)
        for (k, i) in region.enumerated() { displacement[i] = state.dent[k] }
        let shifts = obstacles.indices.map { shiftUnknown[$0] < 0 || bodies[$0] != nil ? 0 : state.shifts[shiftUnknown[$0] - nodeUnknowns] }
        // A body ends its step where the solve took it, held there for the drawn wall and the next solve's start, with
        // the velocities the step gives (implicit Euler) and the contacts it ends on, for the next step's friction.
        var solved = obstacles
        var motions = [ShellDent.Motion?](repeating: nil, count: obstacles.count)
        context.writeDrawnPositions(of: state, y: &scratch.y)
        context.writePlacements(of: state, into: &scratch.places)
        if bodies.contains(where: { $0 != nil }) {
            let weight = context.kappa * prepared.nodeArea
            for (o, body) in bodies.enumerated() {
                guard let body else { continue }
                let (move, turn) = bodyState(o, state)
                var contacts: [ShellDent.Obstacle.Body.Contact] = []
                var push = SIMD3<Double>.zero, clearance = Double.infinity
                if pairsInto(scratch.y, at: scratch.places, limit: ShellDent.reach, only: o,
                             near: &scratch.near, nodesList: &scratch.nodesList, edgesList: &scratch.edgesList,
                             result: &scratch.pairList) {
                    for pair in scratch.pairList {
                        clearance = Swift.min(clearance, pair.distance)
                        let force = -weight * ShellDent.barrier(pair.distance).first
                        let normal = -(pair.g0 + pair.g1 + pair.g2)
                        contacts.append(.init(lever: pair.lever, normal: normal, force: force))
                        push += force * normal
                    }
                }
                motions[o] = ShellDent.Motion(shift: move, turn: turn, velocity: move / body.step,
                                              angularVelocity: turn / body.step, contacts: contacts, push: push,
                                              clearance: clearance)
                solved[o] = obstacles[o].placed(scratch.places[o])
            }
        }
        // A prop held in place and driven in from outside the wall (`solveOnce`) is pulled to its place by a stiff
        // spring, so a solve the time limit ends may leave it short of it. The wall then clears the prop where the drive
        // left it, not where it is, and may cross it there: the dent keeps the prop where the drive left it, so the next
        // solve drives it on from there, and is marked not `reached`, so it is not shown with the prop where it is.
        var reached = true
        for (o, unknown) in shiftUnknown.enumerated() where unknown >= 0 && bodies[o] == nil && springs[o] > 0 {
            let shift = state.shifts[unknown - nodeUnknowns]
            guard abs(shift) >= Swift.min(scratch.system.gap, ShellDent.reach) else { continue }
            reached = false
            solved[o] = obstacles[o].placed(ShellDent.Placement(shift: directions[o] * shift))
        }
        // Each step's CCD keeps every pair from closing, yet a deep dent wrapping a box from inside has been seen to end
        // with a triangle across one of its edges: that is no state, and the solve fails as for one with no start.
        guard !hasCrossing(scratch.y, at: scratch.places) else { throw ShellDent.Failure.crossing }
        var wall = base.drawn
        for (k, i) in region.enumerated() { wall[i] += state.dent[k] }
        return ShellDent.Dent(displacement: displacement, baseVolume: prepared.restVolume, basePressure: basePressure,
                              volume: scratch.system.volume, pressure: atmosphere * (air / scratch.system.volume - 1),
                              shifts: shifts, iterations: iterations, regionNodes: prepared.freeCount, converged: done,
                              gap: scratch.system.gap, forces: scratch.system.forces, obstacles: solved, motions: motions,
                              wall: wall, damping: needed, floor: floor, floorPush: scratch.system.floorPush, reached: reached)
    }
}

#if DENT_PROFILE
extension ShellDent {
    /// Finite-difference check of the assembled Hessian (debug only).
    func debugCheck(base: Base, obstacles: [Obstacle], contact: Bool) {
        var context = DentContext(model: self, base: base, obstacles: obstacles)
        context.kappa = 1e6
        var state = context.zero
        var generator = SystemRandomNumberGenerator()
        for k in state.dent.indices {
            state.dent[k] = SIMD3(Double.random(in: -1...1, using: &generator), Double.random(in: -1...1, using: &generator),
                                  Double.random(in: -1...1, using: &generator)) * 2e-4
        }
        guard let system = context.assemble(state, hessian: true, contact: contact) else { return print("assemble failed") }
        let n = context.pattern.unknownCount
        let v = (0..<n).map { _ in Double.random(in: -1...1, using: &generator) }
        func multiply(_ values: [Double]) -> [Double] {
            var out = [Double](repeating: 0, count: n)
            let p = context.pattern
            for column in 0..<n {
                for slot in p.columnStarts[column]..<p.columnStarts[column + 1] {
                    let row = Int(p.rowIndices[slot])
                    out[row] += values[slot] * v[column]
                    if row != column { out[column] += values[slot] * v[row] }
                }
            }
            return out
        }
        let hv = multiply(system.hessian), vv = multiply(system.volumeHessian)
        let h = 1e-7
        func moved(_ sign: Double) -> DentContext.State {
            var s = state
            for k in s.dent.indices {
                let delta = SIMD3<Double>(v[3 * k], v[3 * k + 1], v[3 * k + 2])
                s.dent[k] += (sign * h) * delta
            }
            for k in s.shifts.indices { s.shifts[k] += sign * h * v[context.nodeUnknowns + k] }
            return s
        }
        let plus = context.assemble(moved(1), hessian: false, contact: contact)!
        let minus = context.assemble(moved(-1), hessian: false, contact: contact)!
        var worst = 0.0, size = 0.0, worstV = 0.0, sizeV = 0.0
        for i in 0..<n {
            let fd = (plus.gradient[i] - minus.gradient[i]) / (2 * h)
            worst = Swift.max(worst, abs(fd - hv[i]))
            size = Swift.max(size, abs(fd))
            let fv = (plus.volumeGradient[i] - minus.volumeGradient[i]) / (2 * h)
            worstV = Swift.max(worstV, abs(fv - vv[i]))
            sizeV = Swift.max(sizeV, abs(fv))
        }
        let ge = (plus.energy - minus.energy) / (2 * h), gd = zip(system.gradient, v).reduce(0) { $0 + $1.0 * $1.1 }
        print("Hv error \(worst) of \(size); volume Hv error \(worstV) of \(sizeV); dE \(ge) vs g·v \(gd); region \(context.region.count)")
    }
}
#endif

/// A dent solve's neighbour list for the wall's contact with itself (BX-53): the candidate pairs within `radius` of the
/// wall at `built`. Any pair within `limit` of a wall `y` is among them while no node has moved more than
/// (radius − limit) / 2 from `built`; otherwise it is built again with a skin of twice the move that ran out.
final class SelfCandidates: @unchecked Sendable {
    struct Pair: Sendable {
        var nodes: SIMD4<Int32>
        var edges: Bool
    }

    static func triangleBoxes(_ y: [SIMD3<Double>], triangles: [SIMD3<Int32>]) -> (low: [SIMD3<Double>], high: [SIMD3<Double>]) {
        var low: [SIMD3<Double>] = []
        var high: [SIMD3<Double>] = []
        low.reserveCapacity(triangles.count)
        high.reserveCapacity(triangles.count)
        for tri in triangles {
            let a = y[Int(tri.x)], b = y[Int(tri.y)], c = y[Int(tri.z)]
            low.append(simd_min(a, simd_min(b, c)))
            high.append(simd_max(a, simd_max(b, c)))
        }
        return (low, high)
    }

    static func edgeBoxes(_ y: [SIMD3<Double>], edges: [SIMD2<Int32>]) -> (low: [SIMD3<Double>], high: [SIMD3<Double>]) {
        var low: [SIMD3<Double>] = []
        var high: [SIMD3<Double>] = []
        low.reserveCapacity(edges.count)
        high.reserveCapacity(edges.count)
        for edge in edges {
            let a = y[Int(edge.x)], b = y[Int(edge.y)]
            low.append(simd_min(a, b))
            high.append(simd_max(a, b))
        }
        return (low, high)
    }

    /// Flat bounding volume hierarchy over primitive AABBs, built top-down by splitting along the longest centroid axis.
    struct BVH: Sendable {
        struct Node: Sendable {
            var low: SIMD3<Double>
            var high: SIMD3<Double>
            var first: Int32
            var count: Int32
            var lastPrimitive: Int32
        }

        let nodes: [Node]
        let order: [Int32]
        let primLow: [SIMD3<Double>]
        let primHigh: [SIMD3<Double>]

        init(low: [SIMD3<Double>], high: [SIMD3<Double>]) {
            self.primLow = low
            self.primHigh = high
            guard !low.isEmpty else {
                self.nodes = []
                self.order = []
                return
            }
            let n = low.count
            var order = [Int32](unsafeUninitializedCapacity: n) { buf, count in
                for i in 0..<n { buf[i] = Int32(i) }
                count = n
            }
            let centers = [SIMD3<Double>](unsafeUninitializedCapacity: n) { buf, count in
                low.withUnsafeBufferPointer { lb in
                    high.withUnsafeBufferPointer { hb in
                        let lp = lb.baseAddress!, hp = hb.baseAddress!, cp = buf.baseAddress!
                        for i in 0..<n { cp[i] = 0.5 * (lp[i] + hp[i]) }
                    }
                }
                count = n
            }
            let empty = Node(low: .zero, high: .zero, first: 0, count: 0, lastPrimitive: -1)
            var nodes = [Node](repeating: empty, count: n)
            var nodeCount = 1
            order.withUnsafeMutableBufferPointer { orderBuf in
                centers.withUnsafeBufferPointer { centerBuf in
                    low.withUnsafeBufferPointer { lowBuf in
                        high.withUnsafeBufferPointer { highBuf in
                            let ord = orderBuf.baseAddress!
                            let ctr = centerBuf.baseAddress!
                            let lo = lowBuf.baseAddress!
                            let hi = highBuf.baseAddress!
                            func build(_ nodeIndex: Int, _ start: Int, _ end: Int) {
                                let p0 = Int(ord[start])
                                var aLow = lo[p0], aHigh = hi[p0]
                                var cLow = ctr[p0], cHigh = ctr[p0]
                                var lastPrimitive = ord[start]
                                for slot in (start + 1)..<end {
                                    let p = Int(ord[slot])
                                    aLow = simd_min(aLow, lo[p])
                                    aHigh = simd_max(aHigh, hi[p])
                                    let c = ctr[p]
                                    cLow = simd_min(cLow, c)
                                    cHigh = simd_max(cHigh, c)
                                    lastPrimitive = Swift.max(lastPrimitive, ord[slot])
                                }
                                if end - start <= 8 {
                                    nodes[nodeIndex] = Node(low: aLow, high: aHigh, first: Int32(start), count: Int32(end - start),
                                                            lastPrimitive: lastPrimitive)
                                    return
                                }
                                let extent = cHigh - cLow
                                var axis = 0
                                if extent.y > extent.x { axis = 1 }
                                if extent.z > extent[axis] { axis = 2 }
                                let split = 0.5 * (cLow[axis] + cHigh[axis])
                                var i = start, j = end
                                while i < j {
                                    if ctr[Int(ord[i])][axis] < split {
                                        i += 1
                                    } else {
                                        j -= 1
                                        let tmp = ord[i]
                                        ord[i] = ord[j]
                                        ord[j] = tmp
                                    }
                                }
                                var mid = i
                                if mid == start || mid == end {
                                    mid = (start + end) / 2
                                }
                                let left = nodeCount
                                nodeCount += 2
                                if nodeCount > nodes.count {
                                    nodes.append(contentsOf: repeatElement(empty, count: Swift.max(16, nodes.count)))
                                }
                                nodes[nodeIndex] = Node(low: aLow, high: aHigh, first: Int32(left), count: 0,
                                                        lastPrimitive: lastPrimitive)
                                build(left, start, mid)
                                build(left + 1, mid, end)
                            }
                            build(0, 0, n)
                        }
                    }
                }
            }
            nodes.removeSubrange(nodeCount..<nodes.count)
            self.nodes = nodes
            self.order = order
        }

        func visit(low qLow: SIMD3<Double>, high qHigh: SIMD3<Double>, _ body: (Int32) -> Void) {
            withUnsafeTemporaryAllocation(of: Int32.self, capacity: 128) { stack in
                var heap: [Int32] = []
                visit(low: qLow, high: qHigh, stack: stack.baseAddress!, heap: &heap, body)
            }
        }

        /// `after` lets a symmetric edge query visit each unordered pair once, pruning earlier primitives as a group.
        func visit(low qLow: SIMD3<Double>, high qHigh: SIMD3<Double>, after: Int32 = -1,
                   stack: UnsafeMutablePointer<Int32>, heap: inout [Int32], _ body: (Int32) -> Void) {
            guard !nodes.isEmpty else { return }
            nodes.withUnsafeBufferPointer { nodesBuf in
                order.withUnsafeBufferPointer { orderBuf in
                    primLow.withUnsafeBufferPointer { plBuf in
                        primHigh.withUnsafeBufferPointer { phBuf in
                            let np = nodesBuf.baseAddress!
                            let op = orderBuf.baseAddress!
                            let pl = plBuf.baseAddress!
                            let ph = phBuf.baseAddress!
                            stack[0] = 0
                            var sp = 1
                            heap.removeAll(keepingCapacity: true)
                            while true {
                                let idx: Int
                                if sp > 0 {
                                    sp -= 1
                                    idx = Int(stack[sp])
                                } else if !heap.isEmpty {
                                    idx = Int(heap.removeLast())
                                } else {
                                    break
                                }
                                let node = np[idx]
                                guard node.lastPrimitive > after,
                                      simd_reduce_max(node.low - qHigh) <= 0 && simd_reduce_max(qLow - node.high) <= 0 else { continue }
                                if node.count > 0 {
                                    let first = Int(node.first), end = first + Int(node.count)
                                    for slot in first..<end {
                                        let p = op[slot]
                                        let pi = Int(p)
                                        if p > after && simd_reduce_max(pl[pi] - qHigh) <= 0 && simd_reduce_max(qLow - ph[pi]) <= 0 {
                                            body(p)
                                        }
                                    }
                                } else {
                                    let left = node.first
                                    let right = left + 1
                                    if heap.isEmpty && sp + 2 <= 128 {
                                        stack[sp] = right
                                        stack[sp + 1] = left
                                        sp += 2
                                    } else {
                                        heap.append(right)
                                        heap.append(left)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// The least margin beyond the asked limit a list is built with, metres.
    static let skin = 0.004

    /// What is known of a wall at this base, each a pure function of the wall (and the base), found when one bit for bit the
    /// same was met (BX-34): whether `selfPairs` at the reach found it clear of itself, how near its nearest pair is (the
    /// reach when it has none), and whether `crossesItself`.
    private struct Known {
        var wall: [SIMD3<Double>]
        var clear: Bool?
        var gap: Double?
        var crossing: Bool?
    }
    private let memoLock = NSLock()
    private var memo: [Known] = []
    private var memoNext = 0
    private static let remembered = 8

    private static func copy(_ src: [SIMD3<Double>], into dst: inout [SIMD3<Double>]) {
        if dst.count != src.count {
            dst = [SIMD3<Double>](unsafeUninitializedCapacity: src.count) { buf, count in
                src.withUnsafeBufferPointer { s in
                    if let d = buf.baseAddress, let p = s.baseAddress {
                        _ = memcpy(d, p, s.count * MemoryLayout<SIMD3<Double>>.stride)
                    }
                }
                count = src.count
            }
            return
        }
        dst.withUnsafeMutableBytes { d in
            src.withUnsafeBytes { s in
                if let da = d.baseAddress, let sa = s.baseAddress, UnsafeRawPointer(da) != sa { d.copyMemory(from: s) }
            }
        }
    }

    /// Whether `a` and `b` hold the same bit patterns (a −0 is not a +0, and a miss is always safe).
    private static func same(_ a: [SIMD3<Double>], _ b: [SIMD3<Double>]) -> Bool {
        guard a.count == b.count else { return false }
        return a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                if pa.baseAddress == pb.baseAddress { return true }
                for i in 0..<pa.count {
                    let p = pa[i], q = pb[i]
                    if p.x.bitPattern != q.x.bitPattern || p.y.bitPattern != q.y.bitPattern || p.z.bitPattern != q.z.bitPattern { return false }
                }
                return true
            }
        }
    }

    /// The slot of `y` in the recent walls, with `memoLock` held.
    private func slot(_ y: [SIMD3<Double>]) -> Int? { memo.firstIndex { Self.same($0.wall, y) } }

    private func update(_ y: [SIMD3<Double>], _ change: (inout Known) -> Void) {
        memoLock.lock()
        defer { memoLock.unlock() }
        if let at = slot(y) {
            change(&memo[at])
            return
        }
        if memo.count < Self.remembered {
            var wall: [SIMD3<Double>] = []
            Self.copy(y, into: &wall)
            var made = Known(wall: wall)
            change(&made)
            memo.append(made)
        } else {
            let idx = memoNext
            memoNext = (memoNext + 1) % Self.remembered
            Self.copy(y, into: &memo[idx].wall)
            memo[idx].clear = nil
            memo[idx].gap = nil
            memo[idx].crossing = nil
            change(&memo[idx])
        }
    }

    func knownClear(_ y: [SIMD3<Double>]) -> Bool? {
        memoLock.lock()
        defer { memoLock.unlock() }
        return slot(y).flatMap { memo[$0].clear }
    }

    func knownGap(_ y: [SIMD3<Double>]) -> Double? {
        memoLock.lock()
        defer { memoLock.unlock() }
        return slot(y).flatMap { memo[$0].gap }
    }

    func knownCrossing(_ y: [SIMD3<Double>]) -> Bool? {
        memoLock.lock()
        defer { memoLock.unlock() }
        return slot(y).flatMap { memo[$0].crossing }
    }

    /// Notes that `selfPairs` at the reach found `y` clear of itself or not, and, if clear, its nearest pair's distance.
    func remember(_ y: [SIMD3<Double>], clear: Bool, gap: Double?) { update(y) { $0.clear = clear; $0.gap = gap } }

    func remember(_ y: [SIMD3<Double>], crossing: Bool) { update(y) { $0.crossing = crossing } }

    private let lock = NSLock()
    private var built: [SIMD3<Double>] = []
    private var radius = 0.0
    private var list: [Pair] = []
    /// The pairs that can come within `limit` anywhere on the last step's segment `from + t·moved`, 0 ≤ t ≤ 1.
    private var stepFrom: [SIMD3<Double>] = []
    private var stepMoved: [SIMD3<Double>] = []
    private var stepMeta: (fastest: Int, limit: Double, pairs: [Pair])?

    /// Keeps `pairs`, every pair that can come within `limit` on the segment from `from` along `moved`, for walls on it.
    func keep(step from: [SIMD3<Double>], moved: [SIMD3<Double>], limit: Double, pairs: [Pair]) {
        var fastest = 0
        for i in moved.indices where simd_length_squared(moved[i]) > simd_length_squared(moved[fastest]) { fastest = i }
        lock.lock()
        defer { lock.unlock() }
        Self.copy(from, into: &stepFrom)
        Self.copy(moved, into: &stepMoved)
        stepMeta = (fastest, limit, pairs)
    }

    /// Whether `y` lies on the kept step's segment (to a nanometre).
    private func onStep(_ y: [SIMD3<Double>]) -> Bool {
        guard let stepMeta, stepFrom.count == y.count else { return false }
        let m = stepMoved[stepMeta.fastest], length = simd_length_squared(m)
        guard length > 0 else { return false }
        let t = simd_dot(y[stepMeta.fastest] - stepFrom[stepMeta.fastest], m) / length
        guard t >= -1e-9, t <= 1 + 1e-9 else { return false }
        for i in y.indices where simd_distance_squared(y[i], stepFrom[i] + t * stepMoved[i]) > 1e-18 { return false }
        return true
    }

    func pairs(for y: [SIMD3<Double>], limit: Double, build: (Double) -> [Pair]) -> [Pair] {
        lock.lock()
        defer { lock.unlock() }
        if let stepMeta, limit <= stepMeta.limit, onStep(y) { return stepMeta.pairs }
        if built.count == y.count {
            var moved = 0.0
            for i in y.indices { moved = Swift.max(moved, simd_distance_squared(y[i], built[i])) }
            if 2 * moved.squareRoot() <= radius - limit { return list }
        }
        let wanted = limit + Swift.max(Self.skin, limit)
        list = build(wanted)
        Self.copy(y, into: &built)
        radius = wanted
        return list
    }
}
