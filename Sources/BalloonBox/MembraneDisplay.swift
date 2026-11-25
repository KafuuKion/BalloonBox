import simd

/// Extends the cage displacement through tetrahedra meeting at the rest center.
/// The original preview contributes all positions and topology at zero displacement.
struct MembraneDisplay {
    private struct Binding {
        let face: SIMD3<Int>
        let weights: MembranePoint
    }

    private struct Tetrahedron {
        let face: SIMD3<Int>
        let inverseInMetres: simd_double3x3
    }

    let rest: PhotoMesh
    private let bindings: [Binding]
    private let tetrahedra: [Tetrahedron]
    private let area: [SIMD3<Float>]

    init?(geometry: HeartPreviewMesh.Geometry, size: SIMD3<Float>, cage: [MembranePoint], faces: [SIMD3<Int>]) {
        let lower = geometry.positions.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
        let upper = geometry.positions.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
        let extents = upper - lower
        guard simd_reduce_min(extents) > 0, simd_reduce_min(size) > 0 else { return nil }
        let positions = geometry.positions.map { $0 / extents * size }
        let normals = geometry.normals.map { simd_normalize($0 * extents / size) }
        rest = PhotoMesh(positions: positions, indices: geometry.indices, normals: normals)

        let inverse = faces.map { face in simd_double3x3(cage[face.x], cage[face.y], cage[face.z]).inverse }
        let half = MembranePoint(size) / 2
        var weights: [Binding] = []
        var extent = 1.0
        let precision = 64 * Double.ulpOfOne
        for position in positions {
            let normalized = MembranePoint(position) / half
            guard let (i, barycentric) = inverse.enumerated().lazy.map({ ($0.offset, $0.element * normalized) })
                .first(where: { simd_reduce_min($0.1) >= -precision }) else { return nil }
            let clipped = simd_max(barycentric, .zero)
            extent = max(extent, clipped.x + clipped.y + clipped.z)
            weights.append(Binding(face: faces[i], weights: clipped))
        }
        bindings = weights.map { Binding(face: $0.face, weights: $0.weights / extent) }
        let modelToCage = simd_double3x3(diagonal: 1 / (half * extent))
        tetrahedra = zip(faces, inverse).map { Tetrahedron(face: $0, inverseInMetres: $1 * modelToCage) }
        area = stride(from: 0, to: geometry.indices.count, by: 3).map { i in
            let a = positions[Int(geometry.indices[i])]
            let b = positions[Int(geometry.indices[i + 1])]
            let c = positions[Int(geometry.indices[i + 2])]
            return simd_cross(b - a, c - a)
        }
    }

    func mesh(displacement: [MembranePoint]) -> PhotoMesh {
        var norm = 0.0
        for tetrahedron in tetrahedra {
            let face = tetrahedron.face
            let offset = simd_double3x3(displacement[face.x], displacement[face.y], displacement[face.z])
            let gradient = offset * tetrahedron.inverseInMetres
            let (x, y, z) = gradient.columns
            norm = max(norm, simd_length_squared(x) + simd_length_squared(y) + simd_length_squared(z))
        }
        guard norm.isFinite, norm > 0 else { return rest }
        // Keep the continuous displacement gradient strictly below one in operator norm.
        var factor = 1 / sqrt(1 + norm)
        let offsets = bindings.map { binding in
            let face = binding.face, w = binding.weights
            return w.x * displacement[face.x] + w.y * displacement[face.y] + w.z * displacement[face.z]
        }
        while factor > Double.ulpOfOne {
            let positions = zip(rest.positions, offsets).map { $0 + SIMD3<Float>(factor * $1) }
            if positions == rest.positions { return rest }
            // A rendered face can span several cage tetrahedra; check its actual chord normal too.
            if let normals = normalsIfOriented(positions) {
                return PhotoMesh(positions: positions, indices: rest.indices, normals: normals)
            }
            factor *= 0.5
        }
        return rest
    }

    private func normalsIfOriented(_ positions: [SIMD3<Float>]) -> [SIMD3<Float>]? {
        var normals = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for i in area.indices {
            let a = Int(rest.indices[3 * i]), b = Int(rest.indices[3 * i + 1]), c = Int(rest.indices[3 * i + 2])
            let normal = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            if simd_length_squared(area[i]) > 0 && !(simd_dot(normal, area[i]) > 0) { return nil }
            normals[a] += normal
            normals[b] += normal
            normals[c] += normal
        }
        return normals.enumerated().map { i, normal in
            simd_length_squared(normal) > 0 ? simd_normalize(normal) : rest.normals?[i] ?? [0, 1, 0]
        }
    }
}
