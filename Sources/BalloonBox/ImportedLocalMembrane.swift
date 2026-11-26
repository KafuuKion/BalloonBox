import Foundation
import simd

struct ImportedMembraneSurface: Equatable, Sendable {
    struct VertexEdit: Equatable, Sendable {
        let index: Int
        let position: SIMD3<Float>
        let normal: SIMD3<Float>?
    }

    let anchor: SIMD3<Double>
    let amplitude: Double
    let supportRadius: Double
    let edits: [VertexEdit]

    func deform(_ original: PhotoMesh) -> PhotoMesh {
        var positions = original.positions
        var normals = original.normals
        for edit in edits {
            positions[edit.index] = edit.position
            if let normal = edit.normal {
                normals?[edit.index] = normal
            }
        }
        return PhotoMesh(positions: positions, indices: original.indices, normals: normals,
                         texcoords: original.texcoords, vertexColors: original.vertexColors,
                         reversesWinding: original.reversesWinding)
    }
}

struct ImportedLocalMembrane {
    struct Checkpoint: Codable, Equatable, Sendable {
        let anchor: SIMD3<Double>?
        let axis: SIMD3<Double>?
        let supportRadius: Double
        let displacement: Double
        let velocity: Double

        static let rest = Self(anchor: nil, axis: nil, supportRadius: 0, displacement: 0, velocity: 0)

        var isValid: Bool {
            guard let anchor, let axis else { return self == .rest }
            let radius = Float(supportRadius)
            return (0..<3).allSatisfy { Float(anchor[$0]).isFinite } &&
                abs(simd_length_squared(axis) - 1) <= 1e-8 &&
                radius.isFinite && radius > 0 && displacement.isFinite &&
                (0...supportRadius / 2).contains(displacement) && velocity.isFinite
        }
    }

    private struct PatchVertex {
        let index: Int
        let position: SIMD3<Double>
        let normal: SIMD3<Double>?
        let weight: Double
        let gradient: SIMD3<Double>
    }

    private static let responseRate = 30.0
    private let mesh: PhotoMesh
    private var patch: [PatchVertex] = []
    private(set) var checkpoint: Checkpoint
    private(set) var surface: ImportedMembraneSurface?
    var isBoundToMesh: Bool { checkpoint.anchor == nil || !patch.isEmpty }

    init(mesh: PhotoMesh, checkpoint: Checkpoint = .rest) {
        self.mesh = mesh
        self.checkpoint = checkpoint.isValid ? checkpoint : .rest
        if let anchor = self.checkpoint.anchor {
            patch = makePatch(at: anchor, radius: self.checkpoint.supportRadius)
            rebuildSurface()
        }
    }

    mutating func advance(contact: ImportedRigidContact.Contact?, supportRadius: Double, by seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        if checkpoint.anchor == nil, let contact {
            let norm = simd_length(contact.normal)
            guard norm.isFinite, norm > 0, contact.depth.isFinite, contact.depth > 0 else { return }
            let first = Checkpoint(anchor: contact.point, axis: contact.normal / norm, supportRadius: supportRadius,
                                   displacement: 0, velocity: 0)
            guard first.isValid else { return }
            patch = makePatch(at: contact.point, radius: supportRadius)
            guard !patch.isEmpty else { return }
            checkpoint = first
        }
        guard let anchor = checkpoint.anchor, let axis = checkpoint.axis else { return }
        let radius = checkpoint.supportRadius
        // A press belongs to one patch. Let this patch release before starting a separate one.
        let target: Double
        if let contact, contact.depth.isFinite, simd_distance(contact.point, anchor) <= radius {
            let alignment = max(0, min(1, simd_dot(contact.normal, axis)))
            target = min(radius / 2, max(0, contact.depth * alignment))
        } else {
            target = 0
        }

        // The closed-form critically damped spring keeps velocity in the checkpoint.
        let rate = Self.responseRate
        let offset = checkpoint.displacement - target
        let slope = checkpoint.velocity + rate * offset
        let decay = exp(-rate * seconds)
        let next = target + (offset + slope * seconds) * decay
        let velocity = (checkpoint.velocity - rate * slope * seconds) * decay
        guard next.isFinite, velocity.isFinite else {
            settle()
            return
        }
        // The compact field's maximum gradient is below 2 / radius; the clamp keeps its Jacobian positive.
        let displacement = max(0, min(radius / 2, next))
        let quiet = radius * 1e-6
        if target == 0, displacement <= quiet, abs(velocity) <= rate * quiet {
            settle()
            return
        }
        let updated = Checkpoint(anchor: anchor, axis: axis, supportRadius: radius, displacement: displacement,
                                 velocity: displacement == next ? velocity : 0)
        let changed = updated.displacement != checkpoint.displacement
        checkpoint = updated
        if changed { rebuildSurface() }
    }

    private func makePatch(at anchor: SIMD3<Double>, radius: Double) -> [PatchVertex] {
        let sourceNormals = mesh.normals
        return mesh.positions.enumerated().compactMap { index, point in
            let position = SIMD3<Double>(point)
            let relative = (position - anchor) / radius
            let remaining = 1 - simd_length_squared(relative)
            guard remaining > 0 else { return nil }
            let normal = sourceNormals.flatMap { $0.indices.contains(index) ? SIMD3<Double>($0[index]) : nil }
            return PatchVertex(index: index, position: position, normal: normal,
                               weight: remaining * remaining, gradient: (-4 * remaining / radius) * relative)
        }
    }

    private mutating func settle() {
        checkpoint = .rest
        patch = []
        surface = nil
    }

    private mutating func rebuildSurface() {
        guard let anchor = checkpoint.anchor, let axis = checkpoint.axis, checkpoint.displacement > 0,
              !patch.isEmpty else {
            surface = nil
            return
        }
        let push = checkpoint.displacement * axis
        let edits = patch.compactMap { vertex -> ImportedMembraneSurface.VertexEdit? in
            let position = SIMD3<Float>(vertex.position + vertex.weight * push)
            guard position != SIMD3<Float>(vertex.position) else { return nil }
            let normal = vertex.normal.flatMap { rest -> SIMD3<Float>? in
                // Transform the authored normal by the inverse transpose of the local displacement gradient.
                let denominator = 1 + simd_dot(vertex.gradient, push)
                let displaced = rest - (simd_dot(push, rest) / denominator) * vertex.gradient
                let length = simd_length(displaced)
                return length.isFinite && length > 0 ? SIMD3<Float>(displaced / length) : nil
            }
            return ImportedMembraneSurface.VertexEdit(index: vertex.index, position: position, normal: normal)
        }
        surface = edits.isEmpty ? nil : ImportedMembraneSurface(anchor: anchor, amplitude: checkpoint.displacement,
                                                               supportRadius: checkpoint.supportRadius, edits: edits)
    }
}
