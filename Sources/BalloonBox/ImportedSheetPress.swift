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
                tools.insert(contact.tool).inserted && (0..<3).allSatisfy { contact.origin[$0].isFinite } &&
                    abs(simd_length_squared(contact.rotation) - 1) <= 1e-6 &&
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
    // The rim's shortest paths along the sheet, back at infinity and -1 after each use.
    private var rimDistance: [Double] = []
    private var rimSource: [Int32] = []
    private var settled = false
    private(set) var surface: ImportedMembraneSurface?
    /// The bounds of the surface's edited positions, kept with it for the layers tested against it every step.
    private(set) var editBounds = ImportedRigidContact.Bounds()
    private(set) var contactCenter: SIMD3<Double>?

    /// Moved copies only, for the narrow-phase queries that take sparse positions.
    var collisionPositions: [Int: SIMD3<Float>] {
        Dictionary(uniqueKeysWithValues: editedCopies.map { ($0, displaced[$0]) })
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
        publish()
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
        guard let contact = followed.first(where: { $0.tool == id }) else { return false }
        return simd_distance(contact.origin, origin) <= 1e-6 && abs(simd_dot(contact.rotation, rotation.vector)) >= 1 - 1e-12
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
        let rate = ImportedLocalMembrane.responseRate
        let decay = exp(-rate * seconds)
        let quiet = Double(Float(scale).ulp) * 4
        var changed = false
        // A settled sheet under unmoved props has nothing to integrate. Go backwards, so a
        // removal moves an already integrated vertex into the freed slot.
        for slot in (!moved && settled ? 0..<0 : live.indices).reversed() {
            let push = targets[slot]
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
            let added = slot >= earlier
            if !(0..<3).allSatisfy({ offset[$0].isFinite && velocity[$0].isFinite }) ||
                (push == .zero && simd_length(offset) <= quiet && simd_length(velocity) <= rate * quiet) {
                remove(at: slot)
                if !added { changed = true }
            } else if added || offset != offsets[slot] || velocity != velocities[slot] {
                offsets[slot] = offset
                velocities[slot] = velocity
                changed = true
            }
        }
        if changed { publish() }
        settled = !changed
        // Once a prop stops and the sheet settles on it, confirm it clears the prop between
        // vertices too; otherwise grow that prop's clearance and press again on the next step.
        guard !moved, !changed else { return }
        var deformation: ImportedRigidContact.Deformation?
        for tool in touching where !verified.contains(tool.id) {
            let deformed = deformation ?? index.deformation(movedTo: collisionPositions)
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
            let pushes = self.pushes(by: tool, clearance: clearance[tool.id] ?? baseClearance)
            guard !pushes.isEmpty else { continue }
            touching.append(tool)
            for (vertex, push) in pushes where simd_length_squared(push) > 0 {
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

    /// How far, and which way, each enclosed welded vertex must move to clear the prop.
    private func pushes(by tool: Tool, clearance: Double) -> [(vertex: Int, push: SIMD3<Double>)] {
        guard let toolBounds = tool.shape.nodes.first?.bounds, let shellBounds = index.nodes.first?.bounds,
              let normals = mesh.normals else { return [] }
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
                                       SIMD3<Double>(shellBounds.upper) - low)) >= 0 else { return [] }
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
        // tens of thousands of faces in the box, so the leaves are read over the cores and only
        // keeping each vertex's first meeting stays serial. Whether a vertex lies inside the prop
        // depends on that vertex alone and spreads over the cores too.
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
        var walked: [Int] = []
        var stack = [0]
        while let id = stack.popLast() {
            let node = index.nodes[id]
            guard overlaps(node.bounds) else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
            } else {
                walked.append(id)
            }
        }
        let leaves = walked, blockSize = 64
        var meetings = [[Int32]](repeating: [], count: (leaves.count + blockSize - 1) / blockSize)
        meetings.withUnsafeMutableBufferPointer { output in
            guard let lists = SlotWriter(output) else { return }
            DispatchQueue.concurrentPerform(iterations: output.count) { block in
                let range = block * blockSize..<min(leaves.count, (block + 1) * blockSize)
                var corners: [Int32] = []
                corners.reserveCapacity(3 * range.reduce(0) { $0 + index.nodes[leaves[$1]].range.count })
                for leaf in range {
                    for face in index.nodes[leaves[leaf]].range where overlaps(index.triangles[face].bounds) {
                        let ids = index.triangles[face].corners
                        for lane in 0..<3 { corners.append(Int32(sheet.shared(ids[lane]))) }
                    }
                }
                lists.write(corners, at: block)
            }
        }
        var firstMet: [Int] = []
        var seen = [Bool](repeating: false, count: mesh.positions.count)
        for corners in meetings {
            for corner in corners where !seen[Int(corner)] {
                seen[Int(corner)] = true
                firstMet.append(Int(corner))
            }
        }
        let met = firstMet, positions = mesh.positions, origin = tool.origin
        var locals = [SIMD3<Double>?](repeating: nil, count: met.count)
        locals.withUnsafeMutableBufferPointer { output in
            guard let results = SlotWriter(output) else { return }
            let chunk = 512
            DispatchQueue.concurrentPerform(iterations: (met.count + chunk - 1) / chunk) { block in
                for slot in block * chunk..<min(met.count, (block + 1) * chunk) {
                    let local = inverse.act(SIMD3<Double>(positions[met[slot]]) - origin)
                    if simd_reduce_min(simd_min(local - lower, upper - local)) >= 0 { results.write(local, at: slot) }
                }
            }
        }
        var inside: [(vertex: Int, local: SIMD3<Double>)] = []
        for (vertex, local) in zip(met, locals) {
            if let local { inside.append((vertex, local)) }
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
        return zip(candidates, found).compactMap { candidate, push in
            push == .zero ? nil : (vertex: candidate.vertex, push: push)
        }
    }

    /// A smooth rim around the contact vertices (their own rim sources at distance zero), along
    /// the sheet, wider for a deeper press. Leaves the rim scratch reset.
    private mutating func spreadRim(from contact: [Int]) {
        guard !contact.isEmpty else { return }
        let deepest = contact.reduce(0) { max($0, simd_length(targets[Int(slots[$1])])) }
        let width = min(0.25 * scale, max(0.03 * scale, deepest))
        var reached = contact
        var heap = DistanceHeap()
        for vertex in contact { heap.push(0, vertex) }
        // The scratch is the press's own; borrowing it (no copy) lets the search index it directly.
        var distances: [Double] = [], sources: [Int32] = []
        swap(&distances, &rimDistance)
        swap(&sources, &rimSource)
        let positions = mesh.positions, sheet = self.sheet
        distances.withUnsafeMutableBufferPointer { rimDistance in
            sources.withUnsafeMutableBufferPointer { rimSource in
                while let (distance, vertex) = heap.pop() {
                    guard rimDistance[vertex] == distance else { continue }
                    let source = rimSource[vertex]
                    let point = SIMD3<Double>(positions[vertex])
                    for next in sheet.neighbours(of: vertex) {
                        let neighbour = Int(next)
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
        swap(&distances, &rimDistance)
        swap(&sources, &rimSource)
        for vertex in reached {
            let source = Int(rimSource[vertex])
            if source != vertex {
                let x = rimDistance[vertex] / width
                let push = (1 - x * x) * (1 - x * x) * targets[Int(slots[source])]
                let entry = slot(for: vertex)
                targets[entry] = push
            }
            rimDistance[vertex] = .infinity
            rimSource[vertex] = -1
        }
    }

    /// Display and collision positions for every copy, with normals turned by the sheet's own change.
    private mutating func publish() {
        // Restore the copies moved last time, then write this step's positions.
        for copy in editedCopies {
            displaced[copy] = mesh.positions[copy]
            edited[copy] = false
        }
        var count = 0
        func mark(_ copy: Int, _ moved: SIMD3<Float>) {
            displaced[copy] = moved
            if !edited[copy] { count += 1 }
            edited[copy] = true
        }
        for slot in live.indices {
            let vertex = live[slot]
            let moved = SIMD3<Float>(SIMD3<Double>(mesh.positions[vertex]) + offsets[slot])
            guard (0..<3).allSatisfy({ moved[$0].isFinite }), moved != mesh.positions[vertex] else { continue }
            if let copies = sheet.storedCopies(of: vertex) {
                for copy in copies { mark(Int(copy), moved) }
            } else {
                mark(vertex, moved)
            }
        }
        // Emit edits in vertex order, so an unchanged press compares equal from step to step.
        var copies: [Int] = []
        copies.reserveCapacity(count)
        if count > 0 { for vertex in edited.indices where edited[vertex] { copies.append(vertex) } }
        editedCopies = copies
        // The contact centre weighs each moved welded vertex by its motion, in vertex order.
        var centre = SIMD3<Double>.zero
        var weight = 0.0
        for copy in copies where sheet.shared(copy) == copy {
            let length = simd_length(offsets[Int(slots[copy])])
            centre += length * SIMD3<Double>(mesh.positions[copy])
            weight += length
        }
        guard !copies.isEmpty, weight > 0 else {
            surface = nil
            editBounds = .init()
            contactCenter = nil
            return
        }
        let anchor = centre / weight
        contactCenter = anchor
        var support = 0.0
        var amplitude = 0.0
        var bounds = ImportedRigidContact.Bounds()
        for copy in copies {
            let rest = SIMD3<Double>(mesh.positions[copy])
            support = max(support, simd_distance(rest, anchor))
            amplitude = max(amplitude, simd_distance(SIMD3<Double>(displaced[copy]), rest))
            bounds.include(.init(lower: displaced[copy], upper: displaced[copy]))
        }
        editBounds = bounds
        // Each normal reads only the displayed and rest corners around its own vertex, so they
        // spread over the cores; each copy writes only its own slot.
        var turned = [SIMD3<Float>?](repeating: nil, count: copies.count)
        if let normals = mesh.normals {
            let (second, third) = mesh.reversesWinding ? (2, 1) : (1, 2)
            let shown = displaced, rest = mesh.positions, indices = mesh.indices, adjacency = self.sheet, order = copies
            // Twice the area vector change of a face, between rest and displayed corners.
            @Sendable func change(of face: Int32) -> SIMD3<Double> {
                let start = Int(face) * 3
                let a = Int(indices[start]), b = Int(indices[start + second]), c = Int(indices[start + third])
                let pa = SIMD3<Double>(shown[a]), pb = SIMD3<Double>(shown[b]), pc = SIMD3<Double>(shown[c])
                let ra = SIMD3<Double>(rest[a]), rb = SIMD3<Double>(rest[b]), rc = SIMD3<Double>(rest[c])
                return simd_cross(pb - pa, pc - pa) - simd_cross(rb - ra, rc - ra)
            }
            turned.withUnsafeMutableBufferPointer { output in
                guard let results = SlotWriter(output) else { return }
                let chunk = 256
                DispatchQueue.concurrentPerform(iterations: (order.count + chunk - 1) / chunk) { block in
                    for slot in block * chunk..<min(order.count, (block + 1) * chunk) {
                        let copy = order[slot]
                        let star = adjacency.star(of: adjacency.shared(copy))
                        let change = star.faces.reduce(SIMD3<Double>.zero) { $0 + change(of: $1) }
                        let area = Double(star.dualArea)
                        let adjusted = SIMD3<Double>(normals[copy]) + (area > 0 ? change / (6 * area) : .zero)
                        results.write(ImportedSurfaceForce.Control.unit(adjusted).map { SIMD3<Float>($0) }, at: slot)
                    }
                }
            }
        }
        let edits = copies.indices.map {
            ImportedMembraneSurface.VertexEdit(index: copies[$0], position: displaced[copies[$0]], normal: turned[$0])
        }
        surface = ImportedMembraneSurface(anchor: anchor, amplitude: amplitude, supportRadius: support, edits: edits)
    }
}

/// Results written from concurrent iterations into an initialized buffer that outlives them,
/// each iteration to its own slots only.
struct SlotWriter<Element>: @unchecked Sendable {
    private let base: UnsafeMutablePointer<Element>

    init?(_ buffer: UnsafeMutableBufferPointer<Element>) {
        guard let base = buffer.baseAddress else { return nil }
        self.base = base
    }

    func write(_ value: Element, at slot: Int) { base[slot] = value }
}

/// A binary min-heap of (distance, vertex) for the rim's shortest paths along the sheet. Equal
/// distances leave in a fixed order, which decides a rim vertex's source on a tie. Sifting moves
/// entries into a hole rather than swapping, with the same comparisons and so the same order.
private struct DistanceHeap {
    private var items: [(Double, Int)] = []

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
