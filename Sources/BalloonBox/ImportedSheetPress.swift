import Foundation
import simd

/// The local press of a generic balloon shell. Every shell vertex that a prop's finite
/// triangles enclose moves out to the prop's surface toward the balloon's middle, along the
/// shell's own normal or the press direction, whichever leaves the prop sooner, and a smooth
/// rim follows along the touched sheet. Any prop shape or size presses this
/// way, several props at once. A push is immediate (the prop is rigid); a release springs
/// back with the earlier press's critically damped response.
///
/// Where a settled shell still crosses a prop's edges or corners between its vertices, the
/// clearance for that prop grows until the paused placement check sees no crossing.
struct ImportedSheetPress {
    struct Tool {
        let id: UUID
        let shape: ImportedRigidContact
        /// The prop's pose in the balloon's local frame.
        let origin: SIMD3<Double>
        let rotation: simd_quatd
    }

    struct State: Codable, Equatable, Sendable {
        struct Motion: Codable, Equatable, Sendable {
            let vertex: Int // Welded shell vertex; its coincident copies move with it.
            let offsetMetres: SIMD3<Double>
            let velocityMetresPerSecond: SIMD3<Double>
        }

        /// A prop the running press last followed: where it stood in the balloon frame, and the clearance
        /// it grew to while the sheet settled on it (absent at the base clearance).
        struct Contact: Codable, Equatable, Sendable {
            let tool: UUID
            let origin: SIMD3<Double>
            let rotation: SIMD4<Double>
            let clearanceMetres: Double?

            /// Whether a prop at this pose (balloon frame) still stands here: within 1 µm and the same
            /// turn, the tolerance of a Round pad's running pose (BB-D22).
            func matches(origin: SIMD3<Double>, rotation: simd_quatd) -> Bool {
                simd_distance(self.origin, origin) <= 1e-6 && abs(simd_dot(self.rotation, rotation.vector)) >= 1 - 1e-12
            }

            var hasFinitePose: Bool {
                (0..<3).allSatisfy { origin[$0].isFinite } && abs(simd_length_squared(rotation) - 1) <= 1e-6
            }
        }

        let motions: [Motion]
        /// Optional: earlier files have none, and earlier readers ignore the key.
        let contacts: [Contact]?

        init(motions: [Motion], contacts: [Contact]? = nil) {
            self.motions = motions
            self.contacts = contacts
        }

        var isValid: Bool {
            var previous = -1
            for motion in motions {
                guard motion.vertex > previous,
                      (0..<3).allSatisfy({ motion.offsetMetres[$0].isFinite && motion.velocityMetresPerSecond[$0].isFinite })
                else { return false }
                previous = motion.vertex
            }
            var tools: Set<UUID> = []
            return (contacts ?? []).allSatisfy { contact in
                tools.insert(contact.tool).inserted && contact.hasFinitePose &&
                    contact.clearanceMetres.map { $0.isFinite && $0 > 0 } != false
            }
        }
    }

    /// The props near the shell and their poses; an unchanged key reuses the last target.
    private struct PoseKey: Equatable {
        let id: UUID
        let origin: SIMD3<Double>
        let rotation: SIMD4<Double>
        let clearance: Double
    }

    private let mesh: PhotoMesh
    private let index: ImportedRigidContact
    private let sheet: ImportedSurfaceForce.Adjacency
    private let scale: Double
    private var clearance: [UUID: Double] = [:]
    // The moving welded vertices as a sparse set over the mesh: each one's motion and the push it
    // follows (zero once its prop has left). Dense arrays keep a step free of hashing however
    // large the press.
    private var slots: [Int32]
    private var live: [Int] = []
    private var offsets: [SIMD3<Double>] = []
    private var velocities: [SIMD3<Double>] = []
    private var targets: [SIMD3<Double>] = []
    private var targetKey: [PoseKey]?
    private var touching: [Tool] = []
    // Where each touching prop stood when the press last followed it, by prop ID. Saved, so a
    // reopened press knows its own contacts before its first step (clearance stays in `clearance`).
    private var followed: [State.Contact] = []
    // Props whose settled, unmoved press has been confirmed clear of the shell.
    private var verified: Set<UUID> = []
    // Dense displayed positions and the edited copies, so publishing reads arrays, not dictionaries.
    private var displaced: [SIMD3<Float>]
    private var edited: [Bool]
    private var editedCopies: [Int] = []
    // Whether the contact index has this mesh's vertices, so its placement queries read `displaced` as is.
    private let indexesMesh: Bool
    // The rim's shortest paths along the sheet, back at infinity and -1 after each use.
    private var rimDistance: [Double] = []
    private var rimSource: [Int32] = []
    private var settled = false
    // A step that changes the motions leaves these stale. A step reads only the bounds; the collision
    // positions refresh for the settle recheck, and the display is built once, after the frame's last
    // step (`publishDisplay`).
    private var boundsStale = false
    private var stepBounds: ImportedRigidContact.Bounds?
    private var positionsStale = false
    private var displayStale = false
    /// The display as of the last `publishDisplay`.
    private(set) var surface: ImportedMembraneSurface?
    /// The bounds of the edited positions as of the last `publishDisplay`.
    private(set) var editBounds = ImportedRigidContact.Bounds()
    /// As of the last `publishDisplay`.
    private(set) var contactCenter: SIMD3<Double>?

    /// Moved copies only, for the narrow-phase queries that take sparse positions. Current after
    /// `publishDisplay`; a step reads `pressedBounds()` instead.
    var collisionPositions: [Int: SIMD3<Float>] {
        Dictionary(uniqueKeysWithValues: editedCopies.map { ($0, displaced[$0]) })
    }

    /// The bounds of the edited positions after the latest step, which open layers are tested against
    /// every step; nil while the press moves nothing, when it also shows no surface.
    mutating func pressedBounds() -> ImportedRigidContact.Bounds? {
        if boundsStale {
            boundsStale = false
            stepBounds = movedBounds()
        }
        return stepBounds
    }

    /// The bounds of the shown positions, read from the motions without writing them: every copy of a
    /// moved welded vertex shows that vertex's position, so these are the bounds over the edited
    /// copies. Lower and upper are minima and maxima, which no order of the vertices changes.
    private func movedBounds() -> ImportedRigidContact.Bounds? {
        let rest = mesh.positions, live = self.live, offsets = self.offsets
        let chunk = 1024, blocks = (live.count + chunk - 1) / chunk
        var parts = [ImportedRigidContact.Bounds?](repeating: nil, count: blocks)
        parts.withUnsafeMutableBufferPointer { output in
            guard let parts = SlotWriter(output) else { return }
            DispatchQueue.concurrentPerform(iterations: blocks) { block in
                var bounds = ImportedRigidContact.Bounds(), moved = false
                for slot in block * chunk..<min(live.count, (block + 1) * chunk) {
                    let vertex = live[slot]
                    let shown = SIMD3<Float>(SIMD3<Double>(rest[vertex]) + offsets[slot])
                    guard (0..<3).allSatisfy({ shown[$0].isFinite }), shown != rest[vertex] else { continue }
                    bounds.include(.init(lower: shown, upper: shown))
                    moved = true
                }
                parts.write(moved ? bounds : nil, at: block)
            }
        }
        var result: ImportedRigidContact.Bounds?
        for case let part? in parts {
            if result == nil { result = part } else { result?.include(part) }
        }
        return result
    }

    /// `scale` is the balloon's surface scale in metres; rim and clearance follow it.
    init?(mesh: PhotoMesh, index: ImportedRigidContact, sheet: ImportedSurfaceForce.Adjacency, scale: Double,
          restoring saved: State? = nil) {
        guard scale.isFinite, scale > 0, mesh.normals?.count == mesh.positions.count else { return nil }
        self.mesh = mesh
        self.index = index
        self.sheet = sheet
        self.scale = scale
        displaced = mesh.positions
        indexesMesh = index.hasVertices(mesh.positions)
        edited = [Bool](repeating: false, count: mesh.positions.count)
        slots = [Int32](repeating: -1, count: mesh.positions.count)
        for motion in saved?.motions ?? [] {
            guard mesh.positions.indices.contains(motion.vertex), sheet.shared(motion.vertex) == motion.vertex else {
                return nil
            }
            let entry = slot(for: motion.vertex)
            offsets[entry] = motion.offsetMetres
            velocities[entry] = motion.velocityMetresPerSecond
        }
        for contact in saved?.contacts ?? [] {
            clearance[contact.tool] = contact.clearanceMetres
            followed.append(.init(tool: contact.tool, origin: contact.origin, rotation: contact.rotation, clearanceMetres: nil))
        }
        boundsStale = true
        positionsStale = true
        displayStale = true
        publishDisplay()
    }

    var state: State? {
        guard !live.isEmpty else { return nil }
        let contacts = followed.map {
            State.Contact(tool: $0.tool, origin: $0.origin, rotation: $0.rotation, clearanceMetres: clearance[$0.tool])
        }
        return State(motions: live.indices.sorted { live[$0] < live[$1] }.map {
            .init(vertex: live[$0], offsetMetres: offsets[$0], velocityMetresPerSecond: velocities[$0])
        }, contacts: contacts.isEmpty ? nil : contacts)
    }

    /// Whether the prop stands where this press last followed it, in the balloon frame: within 1 µm
    /// and the same turn, the tolerance of a Round pad's running pose (BB-D22).
    func follows(_ id: UUID, origin: SIMD3<Double>, rotation: simd_quatd) -> Bool {
        followed.first { $0.tool == id }?.matches(origin: origin, rotation: rotation) ?? false
    }

    var largestDisplacement: Double { offsets.reduce(0) { max($0, simd_length($1)) } }

    private var baseClearance: Double { 0.002 * scale }

    /// The slot of a welded vertex in the moving set, added at rest with no push if absent.
    private mutating func slot(for vertex: Int) -> Int {
        let existing = Int(slots[vertex])
        if existing >= 0 { return existing }
        slots[vertex] = Int32(live.count)
        live.append(vertex)
        offsets.append(.zero)
        velocities.append(.zero)
        targets.append(.zero)
        return live.count - 1
    }

    /// Drop a vertex from the moving set; the last vertex takes its slot.
    private mutating func remove(at slot: Int) {
        let last = live.count - 1
        slots[live[slot]] = -1
        if slot != last {
            live[slot] = live[last]
            offsets[slot] = offsets[last]
            velocities[slot] = velocities[last]
            targets[slot] = targets[last]
            slots[live[slot]] = Int32(slot)
        }
        live.removeLast()
        offsets.removeLast()
        velocities.removeLast()
        targets.removeLast()
    }

    mutating func advance(tools all: [Tool], by seconds: Double) {
        guard seconds.isFinite, seconds > 0, let shellBounds = index.nodes.first?.bounds else { return }
        let tools = all.filter { Self.bounds(of: $0).map { $0.overlaps(shellBounds) } ?? false }
        let key = tools.map {
            PoseKey(id: $0.id, origin: $0.origin, rotation: $0.rotation.vector, clearance: clearance[$0.id] ?? baseClearance)
        }
        let moved = key != targetKey
        // Vertices this step's pushes add come after these; they had no motion before.
        let earlier = live.count
        if moved {
            retarget(tools)
            targetKey = key
        }
        // A settled sheet under unmoved props has nothing to integrate.
        let changed = !moved && settled ? false : integrate(by: seconds, earlier: earlier)
        if changed {
            boundsStale = true
            positionsStale = true
            displayStale = true
        }
        settled = !changed
        // Once a prop stops and the sheet settles on it, confirm it clears the prop between
        // vertices too; otherwise grow that prop's clearance and press again on the next step.
        guard !moved, !changed else { return }
        var deformation: ImportedRigidContact.Deformation?
        for tool in touching where !verified.contains(tool.id) {
            // The settled positions, which an earlier step of this frame may have left stale.
            refreshPositions()
            // The displayed copy is the moved mesh itself; no sparse map to build.
            let deformed = deformation ??
                (indexesMesh ? index.deformation(points: displaced, moved: editedCopies, marked: edited) : nil) ??
                index.deformation(movedTo: collisionPositions)
            deformation = deformed
            if index.hasPlacementPenetration(with: tool.shape, obstacleOrigin: tool.origin,
                                             obstacleRotation: tool.rotation, deformation: deformed) {
                let grown = 2 * (clearance[tool.id] ?? baseClearance)
                if grown <= 0.1 * scale { clearance[tool.id] = grown } else { verified.insert(tool.id) }
            } else {
                verified.insert(tool.id)
            }
        }
    }

    /// Step every moving vertex toward its push; whether any motion changed. Vertices from `earlier`
    /// on were added by this step's pushes.
    private mutating func integrate(by seconds: Double, earlier: Int) -> Bool {
        let rate = ImportedLocalMembrane.responseRate
        let decay = exp(-rate * seconds)
        let quiet = Double(Float(scale).ulp) * 4
        let count = live.count
        guard count > 0 else { return false }
        // Each vertex's step reads and writes only its own slot, so the steps spread over the cores.
        // A vertex that comes to rest is only marked here; it leaves the set afterwards.
        let kept: UInt8 = 0, updated: UInt8 = 1, dropped: UInt8 = 2
        var outcomes = [UInt8](repeating: kept, count: count)
        let pushes = targets
        offsets.withUnsafeMutableBufferPointer { offsetBuffer in
            velocities.withUnsafeMutableBufferPointer { velocityBuffer in
                outcomes.withUnsafeMutableBufferPointer { outcomeBuffer in
                    guard let offsets = SlotWriter(offsetBuffer), let velocities = SlotWriter(velocityBuffer),
                          let outcomes = SlotWriter(outcomeBuffer) else { return }
                    let chunk = 1024
                    DispatchQueue.concurrentPerform(iterations: (count + chunk - 1) / chunk) { block in
                        for slot in block * chunk..<min(count, (block + 1) * chunk) {
                            let push = pushes[slot]
                            var offset = offsets[slot]
                            var velocity = velocities[slot]
                            let length = simd_length(push)
                            let along = length > 0 ? simd_dot(offset, push / length) : 0
                            if length > 0, along < length - quiet {
                                // The rigid prop moves the sheet at once; keep any sideways part of the motion.
                                offset += (length - along) * (push / length)
                                velocity = .zero
                            } else {
                                let residual = offset - push
                                let slope = velocity + rate * residual
                                offset = push + (residual + seconds * slope) * decay
                                velocity = (velocity - rate * seconds * slope) * decay
                                // Settle exactly once the remaining motion is below mesh precision.
                                if simd_length(offset - push) <= quiet, simd_length(velocity) <= rate * quiet {
                                    offset = push
                                    velocity = .zero
                                }
                            }
                            if !(0..<3).allSatisfy({ offset[$0].isFinite && velocity[$0].isFinite }) ||
                                (push == .zero && simd_length(offset) <= quiet && simd_length(velocity) <= rate * quiet) {
                                outcomes.write(dropped, at: slot)
                            } else if slot >= earlier || offset != offsets[slot] || velocity != velocities[slot] {
                                offsets.write(offset, at: slot)
                                velocities.write(velocity, at: slot)
                                outcomes.write(updated, at: slot)
                            }
                        }
                    }
                }
            }
        }
        // Go backwards, so a removal moves an already stepped vertex into the freed slot.
        var changed = false
        for slot in (0..<count).reversed() {
            switch outcomes[slot] {
            case dropped:
                remove(at: slot)
                if slot < earlier { changed = true }
            case updated:
                changed = true
            default:
                break
            }
        }
        return changed
    }

    /// The prop's bounds in the balloon frame.
    private static func bounds(of tool: Tool) -> ImportedRigidContact.Bounds? {
        guard let root = tool.shape.nodes.first?.bounds else { return nil }
        let lower = SIMD3<Double>(root.lower), upper = SIMD3<Double>(root.upper)
        var result = ImportedRigidContact.Bounds()
        for corner in 0..<8 {
            let local = SIMD3<Double>(corner & 1 == 0 ? lower.x : upper.x, corner & 2 == 0 ? lower.y : upper.y,
                                      corner & 4 == 0 ? lower.z : upper.z)
            let point = SIMD3<Float>(tool.origin + tool.rotation.act(local))
            result.include(.init(lower: point, upper: point))
        }
        return result
    }

    /// Push every enclosed vertex out of the props, the deepest push where props overlap, then
    /// spread a rim around them. Replaces the last pushes; vertices they leave spring back.
    private mutating func retarget(_ tools: [Tool]) {
        for slot in targets.indices { targets[slot] = .zero }
        if rimDistance.isEmpty {
            rimDistance = [Double](repeating: .infinity, count: mesh.positions.count)
            rimSource = [Int32](repeating: -1, count: mesh.positions.count)
        }
        touching = []
        // Each contact vertex is its own rim source at distance zero.
        var contact: [Int] = []
        for tool in tools {
            let (vertices, pushes) = self.pushes(by: tool, clearance: clearance[tool.id] ?? baseClearance)
            guard pushes.contains(where: { $0 != .zero }) else { continue }
            touching.append(tool)
            for (vertex, push) in zip(vertices, pushes) where simd_length_squared(push) > 0 {
                if rimSource[vertex] != Int32(vertex) {
                    rimSource[vertex] = Int32(vertex)
                    rimDistance[vertex] = 0
                    contact.append(vertex)
                    let entry = slot(for: vertex)
                    targets[entry] = push
                } else {
                    let slot = Int(slots[vertex])
                    if simd_length_squared(push) > simd_length_squared(targets[slot]) { targets[slot] = push }
                }
            }
        }
        let touchingIDs = Set(touching.map(\.id))
        followed = touching.sorted { $0.id.uuidString < $1.id.uuidString }.map {
            .init(tool: $0.id, origin: $0.origin, rotation: $0.rotation.vector, clearanceMetres: nil)
        }
        clearance = clearance.filter { touchingIDs.contains($0.key) }
        verified = verified.intersection(touchingIDs)
        spreadRim(from: contact)
    }

    /// How far, and which way, each enclosed welded vertex must move to clear the prop; a zero push
    /// finds no way out.
    private func pushes(by tool: Tool, clearance: Double) -> (vertices: [Int], pushes: [SIMD3<Double>]) {
        guard let toolBounds = tool.shape.nodes.first?.bounds, let shellBounds = index.nodes.first?.bounds,
              let normals = mesh.normals else { return ([], []) }
        let lower = SIMD3<Double>(toolBounds.lower), upper = SIMD3<Double>(toolBounds.upper)
        var low = SIMD3<Double>(repeating: .infinity)
        var high = SIMD3<Double>(repeating: -.infinity)
        for corner in 0..<8 {
            let local = SIMD3<Double>(corner & 1 == 0 ? lower.x : upper.x, corner & 2 == 0 ? lower.y : upper.y,
                                      corner & 4 == 0 ? lower.z : upper.z)
            let point = tool.origin + tool.rotation.act(local)
            low = simd_min(low, point)
            high = simd_max(high, point)
        }
        guard simd_reduce_min(simd_min(high - SIMD3<Double>(shellBounds.lower),
                                       SIMD3<Double>(shellBounds.upper) - low)) >= 0 else { return ([], []) }
        let inverse = tool.rotation.inverse
        // Both walls give way in the press direction: from the prop toward the balloon's middle.
        // A shell with inner and outer walls has opposite normals on the two walls, so each
        // wall's own inward normal would drive the inner wall back into the prop. A ring prop's
        // centre sits in its hole, so the direction uses the balloon's middle instead.
        let shellMiddle = (SIMD3<Double>(shellBounds.lower) + SIMD3<Double>(shellBounds.upper)) / 2
        let approach = shellMiddle - (tool.origin + tool.rotation.act((lower + upper) / 2))
        let approachLength = simd_length(approach)
        let hasApproach = approachLength > 1e-6
        let press = hasApproach ? approach / approachLength : nil
        // A wall moves at most to the balloon's middle along its push; a prop exit beyond the
        // shell's diagonal is not a press of this shell.
        let extent = SIMD3<Double>(shellBounds.upper) - SIMD3<Double>(shellBounds.lower)
        let search = simd_length(extent)
        // Shell vertices of the faces inside the prop's box that lie inside its own bounds, each
        // welded vertex once, in the order a depth-first walk meets the faces. A deep press puts
        // tens of thousands of faces in the box. The walk's top splits into subtrees in its own
        // order; each subtree is walked, read and tested on its own core, keeping each vertex's
        // first meeting within it, and only joining them in order, first meeting first, stays serial.
        // Whether a vertex lies inside the prop depends on that vertex alone.
        let boxLow = SIMD3<Float>(low), boxHigh = SIMD3<Float>(high)
        let index = self.index, sheet = self.sheet
        // A turned prop's axis-aligned box can hold most of a small shell. A node or face whose box,
        // turned into the prop's frame, misses the prop's own bounds holds no vertex inside them,
        // so the walk skips it; the margin, far above rounding, keeps every face such a vertex is on.
        let turn = simd_double3x3(inverse)
        let turnExtent = simd_double3x3(columns: (simd_abs(turn.columns.0), simd_abs(turn.columns.1),
                                                  simd_abs(turn.columns.2)))
        let margin = SIMD3<Double>(repeating: max(1e-9, 1e-6 * scale)), toolOrigin = tool.origin
        @Sendable func overlaps(_ bounds: ImportedRigidContact.Bounds) -> Bool {
            guard simd_reduce_min(simd_min(bounds.upper - boxLow, boxHigh - bounds.lower)) >= 0 else { return false }
            let near = SIMD3<Double>(bounds.lower), far = SIMD3<Double>(bounds.upper)
            let centre = turn * ((near + far) * 0.5 - toolOrigin)
            let half = turnExtent * ((far - near) * 0.5) + margin
            return simd_reduce_min(simd_min(centre + half - lower, upper - (centre - half))) >= 0
        }
        // The walk pops a node's second child first, so a node's subtrees stand second child first.
        var subtrees = [0]
        while subtrees.count < 128 {
            var split: [Int] = []
            var deeper = false
            for id in subtrees {
                let node = index.nodes[id]
                guard overlaps(node.bounds) else { continue }
                if let children = node.children {
                    split.append(children.y)
                    split.append(children.x)
                    deeper = true
                } else {
                    split.append(id)
                }
            }
            subtrees = split
            if !deeper { break }
        }
        let roots = subtrees, positions = mesh.positions, origin = tool.origin
        var parts = [[(vertex: Int32, local: SIMD3<Double>)]](repeating: [], count: roots.count)
        sheet.withBuffers { sheet in parts.withUnsafeMutableBufferPointer { output in
            guard let lists = SlotWriter(output) else { return }
            DispatchQueue.concurrentPerform(iterations: roots.count) { part in
                var met = VertexSet()
                var inside: [(vertex: Int32, local: SIMD3<Double>)] = []
                var stack = [roots[part]]
                while let id = stack.popLast() {
                    let node = index.nodes[id]
                    guard overlaps(node.bounds) else { continue }
                    if let children = node.children {
                        stack.append(children.x)
                        stack.append(children.y)
                        continue
                    }
                    for face in node.range where overlaps(index.triangles[face].bounds) {
                        let ids = index.triangles[face].corners
                        for lane in 0..<3 {
                            let vertex = sheet.shared(ids[lane])
                            guard met.insert(Int32(vertex)) else { continue }
                            let local = inverse.act(SIMD3<Double>(positions[vertex]) - origin)
                            if simd_reduce_min(simd_min(local - lower, upper - local)) >= 0 {
                                inside.append((Int32(vertex), local))
                            }
                        }
                    }
                }
                lists.write(inside, at: part)
            }
        } }
        var inside: [(vertex: Int, local: SIMD3<Double>)] = []
        inside.reserveCapacity(parts.reduce(0) { $0 + $1.count })
        var seen = [Bool](repeating: false, count: mesh.positions.count)
        for part in parts {
            for (vertex, local) in part where !seen[Int(vertex)] {
                seen[Int(vertex)] = true
                inside.append((Int(vertex), local))
            }
        }
        // The rays are pure math on the prop's own triangles, one vertex at a time, so they
        // spread over the cores. Each vertex writes only its own slot; zero means no way out.
        let candidates = inside, shape = tool.shape, pressInProp = press.map { inverse.act($0) }
        var found = [SIMD3<Double>](repeating: .zero, count: candidates.count)
        found.withUnsafeMutableBufferPointer { output in
            guard let pushes = SlotWriter(output) else { return }
            let chunk = 128
            DispatchQueue.concurrentPerform(iterations: (candidates.count + chunk - 1) / chunk) { block in
                // One traversal stack per block of rays rather than one per ray.
                var stack: [Int] = []
                for slot in block * chunk..<min(candidates.count, (block + 1) * chunk) {
                    let (vertex, local) = candidates[slot]
                    // Leave the prop the shorter way toward the middle: along the wall's own normal,
                    // or along the press. A wall whose normal runs along the prop's face, such as
                    // the side of a small balloon under a wide prop, leaves through that face
                    // instead of across the prop.
                    var way: (exit: Double, direction: SIMD3<Double>)?
                    let normal = SIMD3<Double>(normals[vertex])
                    let length = simd_length(normal)
                    if length.isFinite, length > 0 {
                        let unit = normal / length
                        let inward = hasApproach && simd_dot(unit, approach) > 0 ? unit : -unit
                        if let exit = shape.exitDistance(from: local, along: inverse.act(inward), within: search,
                                                         stack: &stack) {
                            way = (exit, inward)
                        }
                    }
                    if let press, let pressInProp, let exit = shape.exitDistance(from: local, along: pressInProp,
                                                                                 within: way?.exit ?? search, stack: &stack) {
                        way = (exit, press)
                    }
                    guard let way else { continue }
                    // A deeper press holds the wall at its limit rather than letting it spring back.
                    let limit = 0.5 * simd_dot(simd_abs(way.direction), extent)
                    pushes.write(min(way.exit + clearance, limit) * way.direction, at: slot)
                }
            }
        }
        return (candidates.map(\.vertex), found)
    }

    /// A smooth rim around the contact vertices (their own rim sources at distance zero), along
    /// the sheet, wider for a deeper press. Leaves the rim scratch reset.
    ///
    /// The rim is a shortest-path search from every contact vertex. Its distances do not depend on
    /// the order the search takes, and neither does a rim vertex's source unless two neighbours offer
    /// it exactly the same distance from different sources: only then does the heap's order of equal
    /// distances decide. So the search runs from the contact boundary alone first, and runs again in
    /// the heap's own order only when it meets such a tie.
    private mutating func spreadRim(from contact: [Int]) {
        guard !contact.isEmpty else { return }
        let deepest = contact.reduce(0) { max($0, simd_length(targets[Int(slots[$1])])) }
        let width = min(0.25 * scale, max(0.03 * scale, deepest))
        var reached = contact
        // The scratch is the press's own; borrowing it (no copy) lets the search index it directly.
        var distances: [Double] = [], sources: [Int32] = []
        swap(&distances, &rimDistance)
        swap(&sources, &rimSource)
        let positions = mesh.positions
        // A contact vertex whose neighbours all touch too reaches none of them below zero, so its turn
        // does nothing. Finding those reads only the starting distances and spreads over the cores.
        self.sheet.withBuffers { sheet in
            var entries = [Int](repeating: 0, count: contact.count)
            distances.withUnsafeBufferPointer { start in
                entries.withUnsafeMutableBufferPointer { output in
                    guard let start = SlotReader(start), let entries = SlotWriter(output) else { return }
                    let chunk = 1024
                    DispatchQueue.concurrentPerform(iterations: (contact.count + chunk - 1) / chunk) { block in
                        for slot in block * chunk..<min(contact.count, (block + 1) * chunk) {
                            let vertex = contact[slot]
                            let enclosed = sheet.neighbours(of: vertex).allSatisfy { start[Int($0)] == 0 }
                            entries.write(enclosed ? DistanceHeap.passing(vertex) : vertex, at: slot)
                        }
                    }
                }
            }
            let tied = distances.withUnsafeMutableBufferPointer { rimDistance in
                sources.withUnsafeMutableBufferPointer { rimSource in
                    var heap = DistanceHeap(atZero: [])
                    // Offer `neighbour` the path through `point`; false when that exactly ties the distance it
                    // already has from another source.
                    func offer(_ neighbour: Int, from point: SIMD3<Double>, at distance: Double, source: Int32) -> Bool {
                        let along = distance + simd_distance(point, SIMD3<Double>(positions[neighbour]))
                        guard along < width else { return true }
                        guard along < rimDistance[neighbour] else {
                            return along != rimDistance[neighbour] || rimSource[neighbour] == source
                        }
                        if rimDistance[neighbour] == .infinity { reached.append(neighbour) }
                        rimDistance[neighbour] = along
                        rimSource[neighbour] = source
                        heap.push(along, neighbour)
                        return true
                    }
                    // The boundary at distance zero, in contact order. Another contact vertex is never
                    // reached below zero; a neighbour reached at zero would leave among them, so it counts
                    // as a tie too.
                    for (slot, vertex) in contact.enumerated() where entries[slot] >= 0 {
                        let point = SIMD3<Double>(positions[vertex])
                        for next in sheet.neighbours(of: vertex) where rimDistance[Int(next)] > 0 {
                            guard offer(Int(next), from: point, at: 0, source: rimSource[vertex]),
                                  rimDistance[Int(next)] > 0 else { return true }
                        }
                    }
                    while let (distance, vertex) = heap.pop() {
                        guard rimDistance[vertex] == distance else { continue }
                        let point = SIMD3<Double>(positions[vertex])
                        // A step along the sheet is never negative: a neighbour already nearer stays.
                        for next in sheet.neighbours(of: vertex) where rimDistance[Int(next)] >= distance {
                            guard offer(Int(next), from: point, at: distance, source: rimSource[vertex]) else { return true }
                        }
                    }
                    return false
                }
            }
            if tied {
                for vertex in reached[contact.count...] {
                    distances[vertex] = .infinity
                    sources[vertex] = -1
                }
                reached.removeSubrange(contact.count...)
                // The heap's own order: every contact vertex enters at distance zero, in contact order, and
                // takes its turn, the enclosed ones doing nothing.
                var heap = DistanceHeap(atZero: entries)
                distances.withUnsafeMutableBufferPointer { rimDistance in
                    sources.withUnsafeMutableBufferPointer { rimSource in
                        while let (distance, entry) = heap.pop() {
                            guard entry >= 0 else { continue }
                            let vertex = entry
                            guard rimDistance[vertex] == distance else { continue }
                            let source = rimSource[vertex]
                            let point = SIMD3<Double>(positions[vertex])
                            for next in sheet.neighbours(of: vertex) {
                                let neighbour = Int(next)
                                // A step along the sheet is never negative: a neighbour already this near stays.
                                guard rimDistance[neighbour] > distance else { continue }
                                let along = distance + simd_distance(point, SIMD3<Double>(positions[neighbour]))
                                guard along < width, along < rimDistance[neighbour] else { continue }
                                if rimDistance[neighbour] == .infinity { reached.append(neighbour) }
                                rimDistance[neighbour] = along
                                rimSource[neighbour] = source
                                heap.push(along, neighbour)
                            }
                        }
                    }
                }
            }
        }
        swap(&distances, &rimDistance)
        swap(&sources, &rimSource)
        // Contact vertices are their own sources; the rim reached beyond them takes the pushes.
        for vertex in reached[contact.count...] {
            let source = Int(rimSource[vertex])
            let x = rimDistance[vertex] / width
            let push = (1 - x * x) * (1 - x * x) * targets[Int(slots[source])]
            let entry = slot(for: vertex)
            targets[entry] = push
        }
        for vertex in reached {
            rimDistance[vertex] = .infinity
            rimSource[vertex] = -1
        }
    }

    /// Collision positions for every copy after the latest step, when a step changed them since the
    /// last refresh. Each welded vertex owns its copies and each copy its own slots, so the per-copy
    /// work spreads over the cores.
    private mutating func refreshPositions() {
        guard positionsStale else { return }
        positionsStale = false
        let rest = mesh.positions
        // Restore the copies moved last time, then write this step's positions.
        // Both passes go by vertex number, so each core writes its own run of the arrays.
        let restored = editedCopies, slots = self.slots, offsets = self.offsets, sheet = self.sheet
        displaced.withUnsafeMutableBufferPointer { shownBuffer in
            edited.withUnsafeMutableBufferPointer { editedBuffer in
                guard let shown = SlotWriter(shownBuffer), let marks = SlotWriter(editedBuffer) else { return }
                let chunk = 2048
                DispatchQueue.concurrentPerform(iterations: (restored.count + chunk - 1) / chunk) { block in
                    for copy in restored[block * chunk..<min(restored.count, (block + 1) * chunk)] {
                        shown.write(rest[copy], at: copy)
                        marks.write(false, at: copy)
                    }
                }
                let span = 8192
                DispatchQueue.concurrentPerform(iterations: (slots.count + span - 1) / span) { block in
                    for vertex in block * span..<min(slots.count, (block + 1) * span) where slots[vertex] >= 0 {
                        let moved = SIMD3<Float>(SIMD3<Double>(rest[vertex]) + offsets[Int(slots[vertex])])
                        guard (0..<3).allSatisfy({ moved[$0].isFinite }), moved != rest[vertex] else { continue }
                        if let copies = sheet.storedCopies(of: vertex) {
                            for copy in copies {
                                shown.write(moved, at: Int(copy))
                                marks.write(true, at: Int(copy))
                            }
                        } else {
                            shown.write(moved, at: vertex)
                            marks.write(true, at: vertex)
                        }
                    }
                }
            }
        }
        // Emit edits in vertex order, so an unchanged press compares equal from step to step.
        let marked = edited, scanChunk = 8192
        var runs = [[Int]](repeating: [], count: (marked.count + scanChunk - 1) / scanChunk)
        runs.withUnsafeMutableBufferPointer { output in
            guard let runs = SlotWriter(output) else { return }
            DispatchQueue.concurrentPerform(iterations: output.count) { block in
                var run: [Int] = []
                for vertex in block * scanChunk..<min(marked.count, (block + 1) * scanChunk) where marked[vertex] {
                    run.append(vertex)
                }
                runs.write(run, at: block)
            }
        }
        var copies: [Int] = []
        copies.reserveCapacity(runs.reduce(0) { $0 + $1.count })
        for run in runs { copies += run }
        editedCopies = copies
    }

    /// Build the display from the collision positions, with normals turned by the sheet's own change,
    /// when a step changed them since the last build. Only the last step of a frame is ever shown,
    /// so a frame builds once, after its steps. The contact centre, a sum in vertex order, stays serial.
    mutating func publishDisplay() {
        guard displayStale else { return }
        displayStale = false
        refreshPositions()
        editBounds = pressedBounds() ?? .init()
        let rest = mesh.positions, slots = self.slots, offsets = self.offsets, sheet = self.sheet
        let copies = editedCopies
        // The contact centre weighs each moved welded vertex by its motion, in vertex order.
        var centre = SIMD3<Double>.zero
        var weight = 0.0
        for copy in copies where sheet.shared(copy) == copy {
            let length = simd_length(offsets[Int(slots[copy])])
            centre += length * SIMD3<Double>(rest[copy])
            weight += length
        }
        // Every edited copy's welded vertex is edited too and has moved, so an edited press always
        // has weight: `pressedBounds()` gives bounds exactly when this shows a surface.
        guard !copies.isEmpty, weight > 0 else {
            surface = nil
            contactCenter = nil
            return
        }
        let anchor = centre / weight
        contactCenter = anchor
        // Each normal reads only the displayed and rest corners around its own vertex. The largest
        // reach and motion are taken per block, then across blocks.
        // Bound once here: unwrapping per vertex would retain the shared array on every core.
        let normals = mesh.normals ?? [], turns = mesh.normals != nil
        let (second, third) = mesh.reversesWinding ? (2, 1) : (1, 2)
        let shown = displaced, indices = mesh.indices, order = copies
        // Twice the area vector change of a face, between rest and displayed corners.
        @Sendable func change(of face: Int32) -> SIMD3<Double> {
            let start = Int(face) * 3
            let a = Int(indices[start]), b = Int(indices[start + second]), c = Int(indices[start + third])
            let pa = SIMD3<Double>(shown[a]), pb = SIMD3<Double>(shown[b]), pc = SIMD3<Double>(shown[c])
            let ra = SIMD3<Double>(rest[a]), rb = SIMD3<Double>(rest[b]), rc = SIMD3<Double>(rest[c])
            return simd_cross(pb - pa, pc - pa) - simd_cross(rb - ra, rc - ra)
        }
        let chunk = 256, blocks = (order.count + chunk - 1) / chunk
        var extents = [Extent](repeating: Extent(), count: blocks)
        let edits = [ImportedMembraneSurface.VertexEdit](unsafeUninitializedCapacity: order.count) { buffer, initialized in
            sheet.withBuffers { sheet in extents.withUnsafeMutableBufferPointer { extentBuffer in
                guard let results = SlotWriter(buffer), let extents = SlotWriter(extentBuffer) else { return }
                DispatchQueue.concurrentPerform(iterations: blocks) { block in
                    var extent = Extent()
                    for slot in block * chunk..<min(order.count, (block + 1) * chunk) {
                        let copy = order[slot]
                        let origin = SIMD3<Double>(rest[copy])
                        extent.support = max(extent.support, simd_distance(origin, anchor))
                        extent.amplitude = max(extent.amplitude, simd_distance(SIMD3<Double>(shown[copy]), origin))
                        var turned: SIMD3<Float>?
                        if turns {
                            let star = sheet.star(of: sheet.shared(copy))
                            let change = star.faces.reduce(SIMD3<Double>.zero) { $0 + change(of: $1) }
                            let area = Double(star.dualArea)
                            let adjusted = SIMD3<Double>(normals[copy]) + (area > 0 ? change / (6 * area) : .zero)
                            turned = ImportedSurfaceForce.Control.unit(adjusted).map { SIMD3<Float>($0) }
                        }
                        results.initialize(.init(index: copy, position: shown[copy], normal: turned), at: slot)
                    }
                    extents.write(extent, at: block)
                }
            } }
            initialized = order.count
        }
        var extent = Extent()
        for part in extents {
            extent.support = max(extent.support, part.support)
            extent.amplitude = max(extent.amplitude, part.amplitude)
        }
        surface = ImportedMembraneSurface(anchor: anchor, amplitude: extent.amplitude, supportRadius: extent.support,
                                          edits: edits)
    }

    /// How far a published press reaches from its centre and moves at most.
    private struct Extent {
        var support = 0.0
        var amplitude = 0.0
    }
}

/// Results written from concurrent iterations into a buffer that outlives them, each iteration to
/// its own slots only; `write` needs the slot initialized, `initialize` an uninitialized one.
struct SlotWriter<Element>: @unchecked Sendable {
    private let base: UnsafeMutablePointer<Element>

    init?(_ buffer: UnsafeMutableBufferPointer<Element>) {
        guard let base = buffer.baseAddress else { return nil }
        self.base = base
    }

    func write(_ value: Element, at slot: Int) { base[slot] = value }

    /// Fill a slot of an uninitialized buffer.
    func initialize(_ value: Element, at slot: Int) { (base + slot).initialize(to: value) }

    /// The slot's current value; only the iteration that owns the slot reads it.
    subscript(slot: Int) -> Element { base[slot] }
}

/// An initialized buffer read from concurrent iterations while nothing writes it.
struct SlotReader<Element>: @unchecked Sendable {
    private let base: UnsafePointer<Element>

    init?(_ buffer: UnsafeBufferPointer<Element>) {
        guard let base = buffer.baseAddress else { return nil }
        self.base = base
    }

    subscript(slot: Int) -> Element { base[slot] }
}

/// The vertices one part of the push search has met: an open-addressed set that grows as it fills.
private struct VertexSet {
    private var keys = [Int32](repeating: -1, count: 256)
    private var count = 0

    /// Whether `vertex` (not negative) is new to the set.
    mutating func insert(_ vertex: Int32) -> Bool {
        if 2 * (count + 1) > keys.count { grow() }
        let mask = keys.count - 1
        var slot = Int(UInt32(bitPattern: vertex) &* 0x9E37_79B1) & mask
        while true {
            let key = keys[slot]
            if key == vertex { return false }
            if key < 0 {
                keys[slot] = vertex
                count += 1
                return true
            }
            slot = (slot + 1) & mask
        }
    }

    private mutating func grow() {
        let old = keys
        keys = [Int32](repeating: -1, count: 2 * old.count)
        count = 0
        for key in old where key >= 0 { _ = insert(key) }
    }
}

/// A binary min-heap of (distance, vertex) for the rim's shortest paths along the sheet. Equal
/// distances leave in a fixed order, which decides a rim vertex's source on a tie. Sifting moves
/// entries into a hole rather than swapping, with the same comparisons and so the same order.
private struct DistanceHeap {
    private var items: [(Double, Int)] = []

    /// Entries at distance zero, in order. Pushing them one by one appends each without sifting
    /// (none is below another), so the heap starts as the same array.
    init(atZero entries: [Int]) {
        items = entries.map { (0, $0) }
    }

    /// An entry that takes its turn without visiting `vertex`: negative, so it never names a vertex.
    static func passing(_ vertex: Int) -> Int { ~vertex }

    mutating func push(_ distance: Double, _ vertex: Int) {
        let entry = (distance, vertex)
        items.append(entry)
        items.withUnsafeMutableBufferPointer { heap in
            var child = heap.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard distance < heap[parent].0 else { break }
                heap[child] = heap[parent]
                child = parent
            }
            heap[child] = entry
        }
    }

    mutating func pop() -> (Double, Int)? {
        guard let first = items.first else { return nil }
        let last = items.removeLast()
        guard !items.isEmpty else { return first }
        items.withUnsafeMutableBufferPointer { heap in
            let count = heap.count
            var parent = 0
            while true {
                let left = 2 * parent + 1, right = left + 1
                var smallest = parent
                var least = last.0
                if left < count, heap[left].0 < least {
                    smallest = left
                    least = heap[left].0
                }
                if right < count, heap[right].0 < least { smallest = right }
                guard smallest != parent else { break }
                heap[parent] = heap[smallest]
                parent = smallest
            }
            heap[parent] = last
        }
        return first
    }
}

extension ImportedRigidContact {
    /// Where a point inside this shape leaves it along `direction`: the first face met must be
    /// left (its outward normal along the ray), not entered. Nil outside, or with nothing within `limit`.
    /// `stack` is traversal scratch, reused across calls.
    func exitDistance(from origin: Point, along direction: Point, within limit: Double, stack: inout [Int]) -> Double? {
        guard !nodes.isEmpty, limit > 0 else { return nil }
        let padding = Point(repeating: simd_reduce_max(simd_abs(origin)).ulp * 8)
        var nearest = limit
        var leaves = false
        stack.removeAll(keepingCapacity: true)
        stack.append(0)
        while let id = stack.popLast() {
            let node = nodes[id]
            guard node.bounds.crossesSegment(from: origin, along: direction, before: nearest, padding: padding) else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
                continue
            }
            for face in node.range {
                let triangle = self[face]
                guard let distance = triangle.intersection(from: origin, direction: direction),
                      distance >= 0, distance < nearest else { continue }
                nearest = distance
                leaves = simd_dot(simd_cross(triangle.b - triangle.a, triangle.c - triangle.a), direction) > 0
            }
        }
        return leaves ? nearest : nil
    }
}

private extension ImportedRigidContact.Bounds {
    func overlaps(_ other: Self) -> Bool {
        simd_reduce_min(simd_min(upper - other.lower, other.upper - lower)) >= 0
    }
}
