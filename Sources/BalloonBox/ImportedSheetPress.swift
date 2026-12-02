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

        let motions: [Motion]

        var isValid: Bool {
            var previous = -1
            for motion in motions {
                guard motion.vertex > previous,
                      (0..<3).allSatisfy({ motion.offsetMetres[$0].isFinite && motion.velocityMetresPerSecond[$0].isFinite })
                else { return false }
                previous = motion.vertex
            }
            return true
        }
    }

    private struct Motion {
        var offset: SIMD3<Double>
        var velocity: SIMD3<Double>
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
    private var motions: [Int: Motion] = [:]
    private var targetKey: [PoseKey]?
    private var target: [Int: SIMD3<Double>] = [:]
    private var touching: [Tool] = []
    // Props whose settled, unmoved press has been confirmed clear of the shell.
    private var verified: Set<UUID> = []
    // Dense displayed positions and the edited copies, so publishing reads arrays, not dictionaries.
    private var displaced: [SIMD3<Float>]
    private var edited: [Bool]
    private var editedCopies: [Int] = []
    private var settled = false
    private(set) var surface: ImportedMembraneSurface?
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
        for motion in saved?.motions ?? [] {
            guard mesh.positions.indices.contains(motion.vertex), sheet.shared(motion.vertex) == motion.vertex else {
                return nil
            }
            motions[motion.vertex] = Motion(offset: motion.offsetMetres, velocity: motion.velocityMetresPerSecond)
        }
        publish()
    }

    var state: State? {
        guard !motions.isEmpty else { return nil }
        return State(motions: motions.keys.sorted().compactMap { vertex in
            motions[vertex].map { .init(vertex: vertex, offsetMetres: $0.offset, velocityMetresPerSecond: $0.velocity) }
        })
    }

    var largestDisplacement: Double { motions.values.reduce(0) { max($0, simd_length($1.offset)) } }

    private var baseClearance: Double { 0.002 * scale }

    mutating func advance(tools all: [Tool], by seconds: Double) {
        guard seconds.isFinite, seconds > 0, let shellBounds = index.nodes.first?.bounds else { return }
        let tools = all.filter { Self.bounds(of: $0).map { $0.overlaps(shellBounds) } ?? false }
        let key = tools.map {
            PoseKey(id: $0.id, origin: $0.origin, rotation: $0.rotation.vector, clearance: clearance[$0.id] ?? baseClearance)
        }
        let moved = key != targetKey
        if moved {
            var contact: [Int: SIMD3<Double>] = [:]
            touching = []
            for tool in tools {
                let pushes = self.pushes(by: tool, clearance: clearance[tool.id] ?? baseClearance)
                guard !pushes.isEmpty else { continue }
                touching.append(tool)
                for (vertex, push) in pushes where simd_length_squared(push) > simd_length_squared(contact[vertex] ?? .zero) {
                    contact[vertex] = push
                }
            }
            let touchingIDs = Set(touching.map(\.id))
            clearance = clearance.filter { touchingIDs.contains($0.key) }
            verified = verified.intersection(touchingIDs)
            target = contact
            spreadRim(into: &target, from: contact)
            targetKey = key
        }
        let rate = ImportedLocalMembrane.responseRate
        let decay = exp(-rate * seconds)
        let quiet = Double(Float(scale).ulp) * 4
        var changed = false
        // A settled sheet under unmoved props has nothing to integrate.
        let vertices = !moved && settled ? [] : Set(motions.keys).union(target.keys)
        for vertex in vertices {
            let before = motions[vertex]
            var motion = motions[vertex] ?? Motion(offset: .zero, velocity: .zero)
            let push = target[vertex] ?? .zero
            let length = simd_length(push)
            let along = length > 0 ? simd_dot(motion.offset, push / length) : 0
            if length > 0, along < length - quiet {
                // The rigid prop moves the sheet at once; keep any sideways part of the motion.
                motion.offset += (length - along) * (push / length)
                motion.velocity = .zero
            } else {
                let residual = motion.offset - push
                let slope = motion.velocity + rate * residual
                motion.offset = push + (residual + seconds * slope) * decay
                motion.velocity = (motion.velocity - rate * seconds * slope) * decay
                // Settle exactly once the remaining motion is below mesh precision.
                if simd_length(motion.offset - push) <= quiet, simd_length(motion.velocity) <= rate * quiet {
                    motion.offset = push
                    motion.velocity = .zero
                }
            }
            if !(0..<3).allSatisfy({ motion.offset[$0].isFinite && motion.velocity[$0].isFinite }) ||
                (push == .zero && simd_length(motion.offset) <= quiet && simd_length(motion.velocity) <= rate * quiet) {
                if motions.removeValue(forKey: vertex) != nil { changed = true }
            } else if before?.offset != motion.offset || before?.velocity != motion.velocity {
                motions[vertex] = motion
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

    /// How far, and which way, each enclosed welded vertex must move to clear the prop.
    private func pushes(by tool: Tool, clearance: Double) -> [Int: SIMD3<Double>] {
        guard let toolBounds = tool.shape.nodes.first?.bounds, let shellBounds = index.nodes.first?.bounds,
              let normals = mesh.normals else { return [:] }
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
                                       SIMD3<Double>(shellBounds.upper) - low)) >= 0 else { return [:] }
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
        var result: [Int: SIMD3<Double>] = [:]
        // Shell vertices of the faces inside the prop's box, each welded vertex once.
        var seen = [Bool](repeating: false, count: mesh.positions.count)
        let boxLow = SIMD3<Float>(low), boxHigh = SIMD3<Float>(high)
        func overlaps(_ bounds: ImportedRigidContact.Bounds) -> Bool {
            simd_reduce_min(simd_min(bounds.upper - boxLow, boxHigh - bounds.lower)) >= 0
        }
        var stack = [0]
        while let id = stack.popLast() {
            let node = index.nodes[id]
            guard overlaps(node.bounds) else { continue }
            if let children = node.children {
                stack.append(children.x)
                stack.append(children.y)
                continue
            }
            for face in node.range where overlaps(index.triangles[face].bounds) {
                let corners = index.triangles[face].corners
                for lane in 0..<3 {
                    let shared = sheet.shared(corners[lane])
                    guard !seen[shared] else { continue }
                    seen[shared] = true
                    let point = SIMD3<Double>(mesh.positions[shared])
                    let local = inverse.act(point - tool.origin)
                    guard simd_reduce_min(simd_min(local - lower, upper - local)) >= 0 else { continue }
                    // Leave the prop the shorter way toward the middle: along the wall's own normal,
                    // or along the press. A wall whose normal runs along the prop's face, such as
                    // the side of a small balloon under a wide prop, leaves through that face
                    // instead of across the prop.
                    var way: (exit: Double, direction: SIMD3<Double>)?
                    let normal = SIMD3<Double>(normals[shared])
                    let length = simd_length(normal)
                    if length.isFinite, length > 0 {
                        let unit = normal / length
                        let inward = hasApproach && simd_dot(unit, approach) > 0 ? unit : -unit
                        if let exit = tool.shape.exitDistance(from: local, along: inverse.act(inward), within: search) {
                            way = (exit, inward)
                        }
                    }
                    if let press, let exit = tool.shape.exitDistance(from: local, along: inverse.act(press),
                                                                     within: way?.exit ?? search) {
                        way = (exit, press)
                    }
                    guard let way else { continue }
                    // A deeper press holds the wall at its limit rather than letting it spring back.
                    let limit = 0.5 * simd_dot(simd_abs(way.direction), extent)
                    result[shared] = min(way.exit + clearance, limit) * way.direction
                }
            }
        }
        return result
    }

    /// A smooth rim around the contact, along the sheet, wider for a deeper press.
    private func spreadRim(into target: inout [Int: SIMD3<Double>], from contact: [Int: SIMD3<Double>]) {
        guard !contact.isEmpty else { return }
        let deepest = contact.values.reduce(0) { max($0, simd_length($1)) }
        let width = min(0.25 * scale, max(0.03 * scale, deepest))
        var reached: [Int: (distance: Double, source: Int)] = [:]
        var heap = DistanceHeap()
        for vertex in contact.keys {
            reached[vertex] = (0, vertex)
            heap.push(0, vertex)
        }
        while let (distance, vertex) = heap.pop() {
            guard let entry = reached[vertex], entry.distance == distance else { continue }
            let point = SIMD3<Double>(mesh.positions[vertex])
            for next in sheet.neighbours(of: vertex) {
                let neighbour = Int(next)
                let along = distance + simd_distance(point, SIMD3<Double>(mesh.positions[neighbour]))
                guard along < width, along < (reached[neighbour]?.distance ?? .infinity) else { continue }
                reached[neighbour] = (along, entry.source)
                heap.push(along, neighbour)
            }
        }
        for (vertex, entry) in reached where contact[vertex] == nil {
            guard let source = contact[entry.source] else { continue }
            let x = entry.distance / width
            target[vertex] = (1 - x * x) * (1 - x * x) * source
        }
    }

    /// Display and collision positions for every copy, with normals turned by the sheet's own change.
    private mutating func publish() {
        // Restore the copies moved last time, then write this step's positions.
        for copy in editedCopies {
            displaced[copy] = mesh.positions[copy]
            edited[copy] = false
        }
        var centre = SIMD3<Double>.zero
        var weight = 0.0
        var count = 0
        for (vertex, motion) in motions {
            let rest = SIMD3<Double>(mesh.positions[vertex])
            let moved = SIMD3<Float>(rest + motion.offset)
            guard (0..<3).allSatisfy({ moved[$0].isFinite }), moved != mesh.positions[vertex] else { continue }
            for copy in sheet.copies(of: vertex) {
                displaced[copy] = moved
                if !edited[copy] { count += 1 }
                edited[copy] = true
            }
            let length = simd_length(motion.offset)
            centre += length * rest
            weight += length
        }
        // Emit edits in vertex order, so an unchanged press compares equal from step to step.
        var copies: [Int] = []
        copies.reserveCapacity(count)
        if count > 0 { for vertex in edited.indices where edited[vertex] { copies.append(vertex) } }
        editedCopies = copies
        guard !copies.isEmpty, weight > 0 else {
            surface = nil
            contactCenter = nil
            return
        }
        let anchor = centre / weight
        contactCenter = anchor
        let (second, third) = mesh.reversesWinding ? (2, 1) : (1, 2)
        // Twice the area vector change of a face, between rest and displayed corners.
        func change(of face: Int32) -> SIMD3<Double> {
            let start = Int(face) * 3
            let a = Int(mesh.indices[start]), b = Int(mesh.indices[start + second]), c = Int(mesh.indices[start + third])
            let pa = SIMD3<Double>(displaced[a]), pb = SIMD3<Double>(displaced[b]), pc = SIMD3<Double>(displaced[c])
            let ra = SIMD3<Double>(mesh.positions[a]), rb = SIMD3<Double>(mesh.positions[b]), rc = SIMD3<Double>(mesh.positions[c])
            return simd_cross(pb - pa, pc - pa) - simd_cross(rb - ra, rc - ra)
        }
        var support = 0.0
        var amplitude = 0.0
        let normals = mesh.normals
        let edits = copies.map { copy -> ImportedMembraneSurface.VertexEdit in
            let position = displaced[copy]
            let rest = SIMD3<Double>(mesh.positions[copy])
            support = max(support, simd_distance(rest, anchor))
            amplitude = max(amplitude, simd_distance(SIMD3<Double>(position), rest))
            var normal: SIMD3<Float>?
            if let normals {
                let star = sheet.star(of: sheet.shared(copy))
                let turned = star.faces.reduce(SIMD3<Double>.zero) { $0 + change(of: $1) }
                let area = Double(star.dualArea)
                let adjusted = SIMD3<Double>(normals[copy]) + (area > 0 ? turned / (6 * area) : .zero)
                normal = ImportedSurfaceForce.Control.unit(adjusted).map { SIMD3<Float>($0) }
            }
            return .init(index: copy, position: position, normal: normal)
        }
        surface = ImportedMembraneSurface(anchor: anchor, amplitude: amplitude, supportRadius: support, edits: edits)
    }
}

/// A binary min-heap of (distance, vertex) for the rim's shortest paths along the sheet.
private struct DistanceHeap {
    private var items: [(Double, Int)] = []

    mutating func push(_ distance: Double, _ vertex: Int) {
        items.append((distance, vertex))
        var child = items.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard items[child].0 < items[parent].0 else { break }
            items.swapAt(child, parent)
            child = parent
        }
    }

    mutating func pop() -> (Double, Int)? {
        guard let first = items.first else { return nil }
        let last = items.removeLast()
        guard !items.isEmpty else { return first }
        items[0] = last
        var parent = 0
        while true {
            let left = 2 * parent + 1, right = left + 1
            var smallest = parent
            if left < items.count, items[left].0 < items[smallest].0 { smallest = left }
            if right < items.count, items[right].0 < items[smallest].0 { smallest = right }
            guard smallest != parent else { break }
            items.swapAt(parent, smallest)
            parent = smallest
        }
        return first
    }
}

extension ImportedRigidContact {
    /// Where a point inside this shape leaves it along `direction`: the first face met must be
    /// left (its outward normal along the ray), not entered. Nil outside, or with nothing within `limit`.
    func exitDistance(from origin: Point, along direction: Point, within limit: Double) -> Double? {
        guard !nodes.isEmpty, limit > 0 else { return nil }
        let padding = Point(repeating: simd_reduce_max(simd_abs(origin)).ulp * 8)
        var nearest = limit
        var leaves = false
        var stack = [0]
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
