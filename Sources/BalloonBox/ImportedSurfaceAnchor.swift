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
    private static let radius = 0.012
    private let mesh: PhotoMesh
    private let restPoint: Point
    private let patch: [Vertex]
    private let patchMask: [Bool]
    private let roundPatch: (geometry: ImportedSurfaceForce, patch: ImportedSurfaceForce.RoundAnchorPatch)?
    private(set) var checkpoint: Checkpoint

    init?(restoring checkpoint: Checkpoint, mesh: PhotoMesh, index: ImportedRigidContact,
          geometry: ImportedSurfaceForce, sheet: ImportedSurfaceForce.Adjacency? = nil) {
        guard checkpoint.isValid, checkpoint.geometry == geometry.geometryIdentity,
              let bound = geometry.boundAnchor(for: checkpoint.source),
              let frame = geometry.frame(for: bound) else { return nil }
        let origin = frame.localPointMetres
        if checkpoint.geometry.isRoundNormalAsset {
            guard let paired = geometry.roundAnchorPatch(on: bound) else { return nil }
            self.mesh = mesh
            restPoint = origin
            patch = []
            patchMask = []
            roundPatch = (geometry, paired)
            self.checkpoint = checkpoint
            return
        }
        let radius = checkpoint.radiusMetres ?? Self.radius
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
        guard !patch.isEmpty else { return nil }
        var mask = [Bool](repeating: false, count: mesh.positions.count)
        for vertex in patch { mask[vertex.index] = true }
        patchMask = mask
        self.mesh = mesh
        restPoint = origin
        roundPatch = nil
        self.checkpoint = checkpoint
    }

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
        // in order, so a large pressed or sculpted base costs one scan, not a rebuild.
        let baseEdits = base?.edits ?? []
        let corners = checkpoint.source.corners
        var latest: [Int: ImportedMembraneSurface.VertexEdit] = [:]
        for edit in baseEdits where inPatch(edit.index) || corners.x == edit.index || corners.y == edit.index ||
            corners.z == edit.index {
            latest[edit.index] = edit
        }
        let positions = latest.mapValues(\.position)
        let push = correction(at: localTarget, positions: positions)
        guard push != .zero else { return base }
        var amplitude = base?.amplitude ?? 0
        var changed = false
        var patchEdits: [ImportedMembraneSurface.VertexEdit] = []
        patchEdits.reserveCapacity(patch.count)
        for vertex in patch {
            let id = vertex.index
            let start = positions[id] ?? mesh.positions[id]
            let moved = SIMD3<Float>(Point(start) + vertex.weight * push)
            guard Checkpoint.isFinite(Point(moved)) else { return base }
            guard moved != start else {
                if let kept = latest[id] { patchEdits.append(kept) }
                continue
            }
            changed = true
            let previous = latest[id]?.normal ?? mesh.normals?[id]
            let normal = previous.map { Self.displacedNormal($0, gradient: vertex.gradient, push: push) }
            patchEdits.append(.init(index: id, position: moved, normal: normal))
            amplitude = max(amplitude, simd_distance(Point(moved), Point(mesh.positions[id])))
        }
        // When the selected point is already at the target to Float precision,
        // retain the original surface and its publication order.
        guard changed else { return base }
        return ImportedMembraneSurface(anchor: base?.anchor ?? restPoint,
            amplitude: amplitude, supportRadius: base?.supportRadius ?? Self.radius,
            edits: baseEdits.filter { !inPatch($0.index) } + patchEdits, authoringLayers: base?.authoringLayers ?? [])
    }

    private func inPatch(_ id: Int) -> Bool { patchMask.indices.contains(id) && patchMask[id] }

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
