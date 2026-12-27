import Foundation
import simd

/// A low-frequency elastic mode for pressing an inflated shell against a
/// broad face. The contact solver still resolves the actual finite obstacle.
/// Neither the integrated reference nor the gas inventory changes here.
enum BroadCompression {
    typealias V = DynamicsPoint

    static func target(_ shell: DynamicsShell, bodies: [DynamicsBody], dt: Double,
                       stiffnessPerMass: Double, placementRemainder: (UUID) -> Double) -> [V]? {
        var modes = shell.compression
        defer { shell.compression = modes }
        guard !modes.isEmpty || bodies.contains(where: { body in
            guard body.inside != shell.id, body.fixed || body.dragging else { return false }
            if case .box = body.shape { return true }
            return false
        }) else { return nil }
        let x = shell.positions, rest = shell.reference
        let centre: V
        let orientation: simd_quatd
        var result: [V]
        if (shell.attached || shell.dragging), !shell.mouth.isEmpty,
           let rotation = DynamicsFit.turnAboutRim(from: rest, to: x, weights: shell.mass, rim: shell.mouth) {
            let base = shell.mouth.reduce(V.zero) { $0 + rest[Int($1)] } / Double(shell.mouth.count)
            centre = shell.mouth.reduce(V.zero) { $0 + x[Int($1)] } / Double(shell.mouth.count)
            orientation = rotation
            result = rest.map { centre + rotation.act($0 - base) }
        } else if let (q, t) = DynamicsFit.poseChange(from: rest, to: x, weights: shell.mass) {
            orientation = q
            result = rest.map { q.act($0) + t }
            centre = x.reduce(V.zero, +) / Double(x.count)
        } else { return nil }

        // Store directions in shell-local coordinates, independently of
        // placement and the world-space orientation of the reference mesh.
        let localToWorld = orientation * shell.rotation
        // The plate can push but cannot pull. Evolve stored axial strain in
        // material coordinates by the exact critically damped spring solution.
        // Air entrained inside plus displaced ambient air slows the bulk mode.
        let mass = shell.mass.reduce(0, +)
        let air = 1.204 * (shell.air + 0.5 * (shell.volume + shell.occupiedVolume))
        let omega = sqrt(stiffnessPerMass * mass / (mass + air))
        let decay = exp(-omega * dt)
        for i in modes.indices {
            let slope = modes[i].rate + omega * modes[i].strain
            modes[i].strain = (modes[i].strain + dt * slope) * decay
            modes[i].rate = (modes[i].rate - dt * omega * slope) * decay
        }
        modes.removeAll { $0.strain < Double.ulpOfOne }

        var partial: [(id: UUID, face: Int, frame: simd_double3x3, origin: V, half: V,
                       free: Double, spacing: Double, share: Double)] = []
        for body in bodies where body.inside != shell.id && (body.fixed || body.dragging) {
            guard case let .box(half) = body.shape else { continue }
            let frame = simd_double3x3(body.rotation)
            let local = frame.transpose * (centre - body.position)
            let gap = simd_max(simd_abs(local) - half, V.zero)
            let squared = simd_length_squared(gap)
            guard squared > 0 else { continue }
            let remainder = placementRemainder(body.id)
            for axis in 0..<3 where gap[axis] > 0 {
                let n = local[axis] > 0 ? -frame[axis] : frame[axis]
                let height = result.reduce(0.0) { max($0, simd_dot(n, $1 - centre)) }
                guard height > gap[axis] else { continue }
                // An edited overlap is already being resolved gradually by
                // contact. Releasing its full strain here would kick the entire
                // shell away from the support on the first frame. Only defer
                // the old overlap, never new motion or gas expansion.
                var relief = 0.0
                if remainder > 0 {
                    let inverse = simd_double3x3(body.previousRotation).transpose
                    let u = (axis + 1) % 3, v = (axis + 2) % 3
                    for point in shell.previous {
                        let p = inverse * (point - body.previousPosition)
                        guard abs(p[u]) <= half[u], abs(p[v]) <= half[v], abs(p[axis]) <= half[axis] else { continue }
                        let depth = half[axis] - (local[axis] > 0 ? p[axis] : -p[axis])
                        relief = max(relief, remainder * depth)
                    }
                }
                let free = gap[axis] + relief
                guard height > free else { continue }
                let support = body.position + relief * n
                let shape = Self.coverage(points: result, triangles: shell.triangles, axis: axis,
                                     centre: support, frame: frame, half: half, n: n)
                guard shape.coverage > 0 else { continue }
                // A final layer the size of a surface element remains compliant.
                // Let contact, rather than this global mode, form the footprint.
                let share = shape.coverage * (gap[axis] * gap[axis] / squared)
                let strain = share * (height - free) / (free + shape.spacing)
                let face = 2 * axis + (local[axis] > 0 ? 0 : 1)
                if shape.coverage < 1 {
                    partial.append((body.id, face, frame, support, half, free, shape.spacing,
                                    1 - shape.coverage))
                }
                let active = DynamicsCompression(id: body.id, face: face, axis: localToWorld.inverse.act(n), strain: strain)
                if let i = modes.firstIndex(where: { $0.id == body.id && $0.face == face }) {
                    if strain >= modes[i].strain { modes[i] = active }
                } else {
                    modes.append(active)
                }
            }
        }
        guard !modes.isEmpty else { return nil }
        for mode in modes {
            let n = localToWorld.act(mode.axis)
            let height = result.reduce(0.0) { max($0, simd_dot(n, $1 - centre)) }
            guard height > 0 else { continue }
            let k = mode.strain / height
            // Axial derivative 1/s², lateral area factor s²: unit determinant.
            // The rim is the origin. Short distances from it barely expand.
            for i in result.indices where shell.inverseMass[i] > 0 {
                let d = result[i] - centre
                let t = simd_dot(n, d)
                if t <= 0 { continue }
                let s = 1 + k * t
                result[i] = centre + (t / s) * n + s * (d - t * n)
            }
            guard let support = partial.first(where: { $0.id == mode.id && $0.face == mode.face }) else { continue }
            // Where only part of the cap is supported, a single global strain
            // leaves the elastic target on the far side of the plate. Bend the
            // remaining height field continuously around the finite footprint.
            // Vary the axial stretch of each column without compressing its
            // lateral spacing. Gas balances the volume over the remaining wall.
            let axis = mode.face / 2
            let toward = mode.face % 2 == 0 ? -support.frame[axis] : support.frame[axis]
            let inverse = support.frame.transpose
            func outside(_ p: V) -> Double {
                var delta = simd_max(simd_abs(inverse * (p - support.origin)) - support.half, V.zero)
                delta[axis] = 0
                return simd_length(delta)
            }
            var cap = support.free
            for p in result {
                let t = simd_dot(toward, p - centre)
                if t > cap { cap = max(cap, t - outside(p)) }
            }
            let excess = cap - support.free
            guard excess > 0 else { continue }
            // The incident cap can pass over a rim between sample rows.
            // Blend the added mode over one such row at first contact.
            let blend = support.share / (support.share + support.spacing / height)
            let extra = blend * excess / (cap * (support.free + support.spacing))
            let width = support.spacing + 2 * excess
            for i in result.indices where shell.inverseMass[i] > 0 {
                let t = simd_dot(toward, result[i] - centre)
                guard t > 0 else { continue }
                let u = max(0, 1 - outside(result[i]) / width)
                let scale = 1 + t * extra * u * u * (3 - 2 * u)
                result[i] += (t / scale - t) * toward
            }
        }
        return result
    }

    /// Fraction of the incident cap supported by this face, weighted by
    /// penetration volume. A face boundary sweeps through each triangle over
    /// its projected width, not by switching a whole shell at a single edge.
    private static func coverage(points: [V], triangles: [DynamicsTriangle], axis: Int,
                                 centre: V, frame: simd_double3x3, half: V, n: V)
        -> (coverage: Double, spacing: Double) {
        var total = 0.0, covered = 0.0, spacing = 0.0
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        for tri in triangles {
            let a = points[Int(tri.x)], b = points[Int(tri.y)], c = points[Int(tri.z)]
            let p = (a + b + c) / 3 - centre
            let depth = simd_dot(n, p) + half[axis]
            guard depth > 0 else { continue }
            let cross = simd_cross(b - a, c - a)
            let weight = depth * simd_dot(n, cross)
            guard weight > 0 else { continue }
            let span = sqrt(simd_length(cross))
            let offset = simd_abs(frame.transpose * p) - half
            let width = max(1e-12, span)
            let x = min(1, max(0, 0.5 - offset[u] / width))
            let y = min(1, max(0, 0.5 - offset[v] / width))
            let mask = x * x * (3 - 2 * x) * y * y * (3 - 2 * y)
            total += weight
            covered += weight * mask
            spacing += weight * span
        }
        return total > 0 ? (covered / total, spacing / total) : (0, 0)
    }
}
