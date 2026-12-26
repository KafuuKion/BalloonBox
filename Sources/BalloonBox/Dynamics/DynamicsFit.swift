import Foundation
import simd

/// A trial direction only. The caller determines its length from constitutive and pressure work,
/// and checks the same contacts and energy as for every other motion. Zero weight excludes a node.
enum DynamicsFit {
    typealias Point = SIMD3<Double>

    private static func centroid(_ x: [Point], _ w: [Double]) -> Point? {
        guard x.count == w.count else { return nil }
        var sum = Point.zero, total = 0.0
        for i in x.indices {
            guard w[i].isFinite, w[i] >= 0 else { return nil }
            if w[i] == 0 { continue }
            sum += w[i] * x[i]
            total += w[i]
        }
        guard total > 0, total.isFinite else { return nil }
        let centre = sum / total
        return simd_length_squared(centre).isFinite ? centre : nil
    }

    @inline(__always)
    private static func outer(_ a: Point, _ b: Point) -> simd_double3x3 {
        simd_double3x3(columns: (a * b.x, a * b.y, a * b.z))
    }

    /// Weighted proper rotation from the dominant eigenvector of the symmetric quaternion fit.
    /// A cyclic 4x4 Jacobi solve avoids assuming a small angle or a full-rank cross covariance.
    private static func rotation(_ m: simd_double3x3) -> simd_quatd? {
        let trace = m[0].x + m[1].y + m[2].z
        let tensor = m + m.transpose - trace * matrix_identity_double3x3
        let axis = Point(m[1].z - m[2].y, m[2].x - m[0].z, m[0].y - m[1].x)
        var a = simd_double4x4(columns: (SIMD4(tensor[0], axis.x), SIMD4(tensor[1], axis.y),
                                        SIMD4(tensor[2], axis.z), SIMD4(axis, trace)))
        var basis = matrix_identity_double4x4
        var scale = 0.0
        for col in 0..<4 { scale = max(scale, simd_length(a[col])) }
        guard scale > 0, scale.isFinite else { return nil }
        for _ in 0..<12 {
            var changed = false
            for p in 0..<3 {
                for q in (p+1)..<4 where abs(a[p][q]) > scale * 1e-14 {
                    let angle = 0.5 * atan2(2 * a[p][q], a[q][q] - a[p][p])
                    let c = cos(angle), s = sin(angle)
                    var g = matrix_identity_double4x4
                    g[p][p] = c; g[q][q] = c
                    g[p][q] = -s; g[q][p] = s
                    a = g.transpose * a * g
                    basis = basis * g
                    changed = true
                }
            }
            if !changed { break }
        }
        var best = 0
        for i in 1..<4 where a[i][i] > a[best][best] { best = i }
        return simd_normalize(simd_quatd(vector: basis[best]))
    }

    static func rigidMotion(_ vector: [Point], current: [Point], weights: [Double])
        -> (centre: Point, mean: Point, spin: Point, meanInertia: Double)? {
        guard let centre = centroid(current, weights), let mean = centroid(vector, weights) else { return nil }
        var covariance = simd_double3x3(diagonal: Point.zero), moment = Point.zero
        for i in current.indices where weights[i] > 0 {
            let r = current[i] - centre
            covariance += outer(weights[i] * r, r)
            moment += weights[i] * simd_cross(r, vector[i] - mean)
        }
        let trace = covariance[0].x + covariance[1].y + covariance[2].z
        let inertia = trace * matrix_identity_double3x3 - covariance
        guard trace > 0, simd_determinant(inertia) > 1e-14 * trace * trace * trace else { return nil }
        let spin = simd_inverse(inertia) * moment
        guard simd_length_squared(spin).isFinite else { return nil }
        return (centre, mean, spin, 2 * trace / 3)
    }

    /// Remove the mass-weighted mean and moment using the current positions as lever arms.
    static func removeRigid(_ vector: inout [Point], current: [Point], weights: [Double]) -> Bool {
        guard let (centre, mean, spin, _) = rigidMotion(vector, current: current, weights: weights)
            else { return false }
        for i in current.indices {
            if weights[i] == 0 { vector[i] = .zero; continue }
            vector[i] -= mean + simd_cross(spin, current[i] - centre)
        }
        return true
    }

    static func turnAboutRim(from old: [Point], to x: [Point], weights: [Double],
                             rim: [Int32]) -> simd_quatd? {
        guard !rim.isEmpty else { return nil }
        var a = Point.zero, b = Point.zero
        for i in rim {
            a += old[Int(i)]
            b += x[Int(i)]
        }
        a /= Double(rim.count)
        b /= Double(rim.count)
        var fit = simd_double3x3(diagonal: Point.zero)
        for i in x.indices where weights[i] > 0 {
            fit += outer(weights[i] * (x[i] - b), old[i] - a)
        }
        return rotation(fit)
    }

    static func poseChange(from old: [Point], to x: [Point], weights: [Double]) -> (simd_quatd, Point)? {
        guard let a = centroid(old, weights), let b = centroid(x, weights) else { return nil }
        var fit = simd_double3x3(diagonal: Point.zero)
        for i in x.indices where weights[i] > 0 {
            fit += outer(weights[i] * (x[i] - b), old[i] - a)
        }
        guard let q = rotation(fit) else { return nil }
        return (q, b - q.act(a))
    }

    static func direction(current: [Point], reference: [Point], weights: [Double]) -> [Point]? {
        guard let c = centroid(current, weights), let r = centroid(reference, weights) else { return nil }
        var fit = simd_double3x3(diagonal: Point.zero)
        for i in current.indices where weights[i] > 0 {
            fit += outer(weights[i] * (current[i] - c), reference[i] - r)
        }
        guard let rotation = rotation(fit) else { return nil }
        var d = [Point](repeating: .zero, count: current.count)
        for i in current.indices where weights[i] > 0 {
            d[i] = rotation.act(reference[i] - r) - (current[i] - c)
        }
        guard removeRigid(&d, current: current, weights: weights) else { return nil }
        return d
    }
}
