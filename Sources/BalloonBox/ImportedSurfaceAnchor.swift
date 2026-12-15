import Foundation
import simd

/// A material point on the source shell constrained to a world-space target.
/// The compact displacement field is normalized at the picked barycentrics.
struct ImportedSurfaceAnchor {
    typealias Point = SIMD3<Double>

    struct Checkpoint: Codable, Equatable, Sendable {
        let geometry: ImportedSurfaceForce.GeometryIdentity
        let source: ImportedSurfaceForce.SourceAnchor
        var worldTargetMetres: Point
        var isEnabled: Bool
        /// Support radius of the anchored part. Absent in earlier files, which used the
        /// first Donut prototype's 12 mm; new anchors scale it with the balloon.
        var radiusMetres: Double? = nil

        var isValid: Bool {
            geometry.isValid && source.isValid(in: geometry) &&
                (!geometry.isRoundNormalAsset || RoundNormalBodyPairing.allowsOuterFace(source.corners)) &&
                Self.isFinite(worldTargetMetres) && radiusMetres.map({ $0.isFinite && $0 > 0 }) != false
        }

        /// The anchored part spans about a third of the balloon's surface scale. The Donut and
        /// Round prototypes keep their fixed 12 mm support (stored as absent).
        static func radius(for surface: BalloonSurface) -> Double? {
            surface.sheet == nil ? nil : 0.3 * surface.characteristicLength
        }

        static func isFinite(_ point: Point) -> Bool {
            point.indices.allSatisfy { Float(point[$0]).isFinite }
        }
    }

    /// Scene-object identity is distinct from the transient imported-model ID.
    struct Record: Codable, Equatable, Sendable {
        let objectID: UUID
        let state: Checkpoint
    }

    private struct Vertex {
        let index: Int
        let weight: Double
        let gradient: Point
    }

    // Compact support in centered asset metres, shared by nearby inner and
    // outer vertices. This is the first Donut prototype's support, not a file option.
    static let defaultRadius = 0.012
    private let mesh: PhotoMesh
    private let restPoint: Point
    private let patch: [Vertex]
    /// Each mesh vertex's position in `patch`, or -1.
    private let patchSlots: [Int32]
    private let roundPatch: (geometry: ImportedSurfaceForce, patch: ImportedSurfaceForce.RoundAnchorPatch)?
    private(set) var checkpoint: Checkpoint

    init?(restoring checkpoint: Checkpoint, mesh: PhotoMesh, index: ImportedRigidContact,
          geometry: ImportedSurfaceForce, sheet: ImportedSurfaceForce.Adjacency? = nil) {
        guard checkpoint.isValid, checkpoint.geometry == geometry.geometryIdentity,
              let bound = geometry.boundAnchor(for: checkpoint.source),
              let frame = geometry.frame(for: bound) else { return nil }
        let origin = frame.localPointMetres
        if checkpoint.geometry.isRoundNormalAsset {
            guard let paired = geometry.roundAnchorPatch(on: bound, radius: checkpoint.radiusMetres) else { return nil }
            self.mesh = mesh
            restPoint = origin
            patch = []
            patchSlots = []
            roundPatch = (geometry, paired)
            self.checkpoint = checkpoint
            return
        }
        let radius = checkpoint.radiusMetres ?? Self.defaultRadius
        func evaluate(_ id: Int) -> (weight: Double, gradient: Point) {
            let relative = (Point(mesh.positions[id]) - origin) / radius
            let remaining = max(0, 1 - simd_length_squared(relative))
            return (remaining * remaining, (-4 * remaining / radius) * relative)
        }
        let corners = checkpoint.source.corners
        let weights = checkpoint.source.barycentric
        let gain = (0..<3).reduce(0.0) { $0 + weights[$1] * evaluate(corners[$1]).weight }
        guard gain.isFinite, gain > 0 else { return nil }
        var support = index.vertexIndices(near: origin, radius: radius)
        if let sheet {
            // The anchored part is the sheet around the picked face, never a far wall or another part.
            let reachable = sheet.connected(from: [corners.x, corners.y, corners.z], within: Set(support))
            support = support.filter(reachable.contains)
        }
        self.patch = support.compactMap { id in
            let mode = evaluate(id)
            guard mode.weight > 0 else { return nil }
            return Vertex(index: id, weight: mode.weight / gain, gradient: mode.gradient / gain)
        }
        guard !patch.isEmpty, patch.count < Int(Int32.max) else { return nil }
        var slots = [Int32](repeating: -1, count: mesh.positions.count)
        for (slot, vertex) in patch.enumerated() { slots[vertex.index] = Int32(slot) }
        patchSlots = slots
        self.mesh = mesh
        restPoint = origin
        roundPatch = nil
        self.checkpoint = checkpoint
    }

    /// The anchored material point on the rest shell, in the balloon's centred local metres.
    /// A free balloon's body is held at this point (BX-07); the patch takes up the remainder.
    var localMaterialPoint: Point { restPoint }

    mutating func setWorldTarget(_ target: Point) -> Bool {
        guard Checkpoint.isFinite(target) else { return false }
        checkpoint.worldTargetMetres = target
        return true
    }

    mutating func setEnabled(_ enabled: Bool) {
        checkpoint.isEnabled = enabled
    }

    private func correction(at target: Point, positions: [Int: SIMD3<Float>]) -> Point {
        let weights = checkpoint.source.barycentric
        let corners = checkpoint.source.corners
        let current = (0..<3).reduce(Point.zero) { result, lane in
            let id = corners[lane]
            return result + weights[lane] * Point(positions[id] ?? mesh.positions[id])
        }
        return target - current
    }

    /// Pause only stops time integration. Explicit edits still project the
    /// constraint immediately over the current base surface.
    func surface(over base: ImportedMembraneSurface?, localTarget: Point) -> ImportedMembraneSurface? {
        guard checkpoint.isEnabled else { return base }
        if let roundPatch {
            var edits: [Int: ImportedMembraneSurface.VertexEdit] = [:]
            for edit in base?.edits ?? [] { edits[edit.index] = edit }
            let push = correction(at: localTarget, positions: edits.mapValues(\.position))
            guard push != .zero else { return base }
            return roundPatch.geometry.roundAnchorSurface(roundPatch.patch, origin: restPoint, push: push, over: base)
        }
        // Read and replace only this patch's vertices; every other base edit passes through
        // in order, so a large pressed or sculpted base costs one scan, not a rebuild. The last
        // base edit of a vertex is the one shown; each patch vertex and picked corner keeps its
        // position in `baseEdits` rather than a dictionary entry.
        let baseEdits = base?.edits ?? []
        let corners = checkpoint.source.corners
        var latest = [Int](repeating: -1, count: patch.count)
        var cornerLatest = SIMD3<Int>(repeating: -1)
        for (position, edit) in baseEdits.enumerated() {
            let slot = slot(of: edit.index)
            if slot >= 0 { latest[slot] = position }
            for lane in 0..<3 where corners[lane] == edit.index { cornerLatest[lane] = position }
        }
        func shown(_ position: Int, else rest: Int) -> SIMD3<Float> {
            position >= 0 ? baseEdits[position].position : mesh.positions[rest]
        }
        let weights = checkpoint.source.barycentric
        let current = (0..<3).reduce(Point.zero) { result, lane in
            result + weights[lane] * Point(shown(cornerLatest[lane], else: corners[lane]))
        }
        let push = localTarget - current
        guard push != .zero else { return base }
        var amplitude = base?.amplitude ?? 0
        var changed = false
        var patchEdits: [ImportedMembraneSurface.VertexEdit] = []
        patchEdits.reserveCapacity(patch.count)
        for vertex in patch {
            let id = vertex.index
            let kept = latest[slot(of: id)]
            let start = shown(kept, else: id)
            let moved = SIMD3<Float>(Point(start) + vertex.weight * push)
            guard Checkpoint.isFinite(Point(moved)) else { return base }
            guard moved != start else {
                if kept >= 0 { patchEdits.append(baseEdits[kept]) }
                continue
            }
            changed = true
            let previous = (kept >= 0 ? baseEdits[kept].normal : nil) ?? mesh.normals?[id]
            let normal = previous.map { Self.displacedNormal($0, gradient: vertex.gradient, push: push) }
            patchEdits.append(.init(index: id, position: moved, normal: normal))
            amplitude = max(amplitude, simd_distance(Point(moved), Point(mesh.positions[id])))
        }
        // When the selected point is already at the target to Float precision,
        // retain the original surface and its publication order.
        guard changed else { return base }
        var edits: [ImportedMembraneSurface.VertexEdit] = []
        edits.reserveCapacity(baseEdits.count + patchEdits.count)
        for edit in baseEdits where !inPatch(edit.index) { edits.append(edit) }
        edits += patchEdits
        return ImportedMembraneSurface(anchor: base?.anchor ?? restPoint,
            amplitude: amplitude, supportRadius: base?.supportRadius ?? checkpoint.radiusMetres ?? Self.defaultRadius,
            edits: edits, authoringLayers: base?.authoringLayers ?? [])
    }

    private func slot(of id: Int) -> Int { patchSlots.indices.contains(id) ? Int(patchSlots[id]) : -1 }
    private func inPatch(_ id: Int) -> Bool { slot(of: id) >= 0 }

    func collisionPositions(over base: [Int: SIMD3<Float>], localTarget: Point) -> [Int: SIMD3<Float>] {
        guard checkpoint.isEnabled else { return base }
        let push = correction(at: localTarget, positions: base)
        guard push != .zero else { return base }
        var positions = base
        for vertex in patch {
            let id = vertex.index
            let rest = mesh.positions[id]
            let moved = SIMD3<Float>(Point(base[id] ?? rest) + vertex.weight * push)
            guard Checkpoint.isFinite(Point(moved)) else { return base }
            positions[id] = moved == rest ? nil : moved
        }
        return positions
    }

    func projectRoundPad(index: ImportedRigidContact, over base: ImportedMembraneSurface?, localTarget: Point,
                         pad: ImportedFinitePadContact, inward: Point) -> RoundAnchoredPadProjection.Outcome {
        guard let roundPatch else { return .unresolved }
        return RoundAnchoredPadProjection.solve(mesh: mesh, index: index, geometry: roundPatch.geometry,
            pin: checkpoint, localTarget: localTarget, base: base, pad: pad, inward: inward)
    }

    private static func displacedNormal(_ normal: SIMD3<Float>, gradient: Point, push: Point) -> SIMD3<Float> {
        let current = Point(normal)
        let determinant = 1 + simd_dot(gradient, push)
        let cofactorNormal = determinant * current - simd_dot(push, current) * gradient
        let length = simd_length(cofactorNormal)
        return length.isFinite && length > 0 ? SIMD3<Float>(cofactorNormal / length) : normal
    }
}
