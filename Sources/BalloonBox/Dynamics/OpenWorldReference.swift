import Foundation
import simd

/// A pressure table and three material-space paths. No geometry from the old
/// equilibrium branch is interpolated across a buckling jump.
struct OpenWorldReference: Sendable {
    typealias V = DynamicsPoint
    struct Key: Sendable {
        let air: Double
        let pressure: Double
        var points: [V]
        var volume: Double { air / (1 + pressure / 101325) }
    }
    struct Segment: Sendable {
        let start: Key
        let end: Key
        let coefficients: SIMD4<Double>

        init(_ a: Key, _ b: Key, volume: ([V]) -> Double) {
            start = a
            end = b
            // The oriented tetrahedral sum along a linear vertex path is cubic.
            // Invert this exact polynomial per step instead of interpolating gas by length.
            let va = volume(a.points), vb = volume(b.points)
            let minus = volume(a.points.indices.map { 2 * a.points[$0] - b.points[$0] })
            let plus = volume(a.points.indices.map { 2 * b.points[$0] - a.points[$0] })
            let quadratic = (vb + minus) * 0.5 - va
            let cubic = (plus - va - 2 * (vb - va) - 2 * quadratic) / 6
            coefficients = [va, vb - va - quadratic - cubic, quadratic, cubic]
        }

        func fraction(_ volume: Double) -> Double {
            let c = coefficients
            var low = 0.0, high = 1.0
            for _ in 0..<42 {
                let t = (low + high) * 0.5
                let v = c.x + t * (c.y + t * (c.z + t * c.w))
                if v < volume { low = t } else { high = t }
            }
            return (low + high) * 0.5
        }
    }
    let segments: [Segment]
    let pressures: [SIMD2<Double>]

    init(keys: [Key], pressures: [SIMD2<Double>], rest: [V], triangles: [DynamicsTriangle],
         mouth: [Int32], thickness: Double, rotation: simd_quatd) {
        self.pressures = pressures
        let origin = mouth.reduce(V.zero) { $0 + rest[Int($1)] } / Double(mouth.count)
        let material = triangles.reduce(0.0) { sum, t in
            let a = rest[Int(t.x)], b = rest[Int(t.y)], c = rest[Int(t.z)]
            return sum + simd_length(simd_cross(b - a, c - a)) * thickness * 0.25
        }
        func volume(_ x: [V]) -> Double {
            var sum = 0.0
            for t in triangles {
                let a = x[Int(t.x)] - origin, b = x[Int(t.y)] - origin, c = x[Int(t.z)] - origin
                sum += simd_dot(a, simd_cross(b, c))
            }
            return sum / 6 - material
        }
        // The source air includes the latex and tessellation error. Distribute the
        // discrepancy as a small normal offset, keeping the rolled rim exactly still.
        var adjusted = keys
        for k in keys.indices {
            var x = keys[k].points
            for i in mouth { x[Int(i)] = rest[Int(i)] }
            // The collapsed drawing can cross itself where opposing sheets
            // fold through one another. Only reconstruct depth for a pierced
            // surface, retaining the drawing's in-plane material coordinates.
            if k == 0, keys.count > 1,
               let firstContact = Self.nearestPiercing(x, triangles, origin) {
                let depth = rotation.act(V(0, 0, 1))
                let radius = mouth.reduce(0.0) { $0 + simd_distance(rest[Int($1)], origin) } / Double(mouth.count)
                var base = x
                var dz = [V](repeating: .zero, count: x.count)
                for i in x.indices {
                    // Blend from the opening to the nearest crossed patch.
                    // The rim itself is fixed even for a non-circular opening.
                    let distance = simd_distance(x[i], origin)
                    let t = firstContact > radius
                        ? min(1.0, max(0.0, (distance - radius) / (firstContact - radius)))
                        : 1.0
                    let w = t * t * (3 - 2 * t)
                    base[i] -= depth * (w * simd_dot(x[i] - origin, depth))
                    dz[i] = depth * (w * simd_dot(keys[1].points[i] - origin, depth))
                }
                for i in mouth {
                    base[Int(i)] = rest[Int(i)]
                    dz[Int(i)] = .zero
                }
                // Volume is affine when every displacement is parallel.
                let v0 = volume(base)
                let gain = volume(base.indices.map { base[$0] + dz[$0] }) - v0
                if gain > 0, keys[k].volume > v0 {
                    let scale = (keys[k].volume - v0) / gain
                    if scale.isFinite {
                        let candidate = base.indices.map { base[$0] + scale * dz[$0] }
                        if Self.nearestPiercing(candidate, triangles, origin) == nil { x = candidate }
                    }
                }
            }
            for _ in 0..<4 {
                let delta = keys[k].volume - volume(x)
                if abs(delta) <= keys[k].volume * 1e-12 { break }
                var normals = [V](repeating: .zero, count: x.count)
                for t in triangles {
                    let i = Int(t.x), j = Int(t.y), l = Int(t.z)
                    let area = simd_cross(x[j] - x[i], x[l] - x[i])
                    normals[i] += area
                    normals[j] += area
                    normals[l] += area
                }
                for i in mouth { normals[Int(i)] = .zero }
                let area = normals.reduce(0.0) { $0 + simd_length($1) } / 6
                let offset = delta / area
                for i in x.indices where simd_length_squared(normals[i]) > 0 {
                    x[i] += offset * simd_normalize(normals[i])
                }
            }
            adjusted[k].points = x
        }
        segments = zip(adjusted, adjusted.dropFirst()).map { Segment($0.0, $0.1, volume: volume) }
    }

    /// Minimum vertex distance to the mouth centre among pierced patches.
    /// Sweep along the longest bounds axis to avoid comparing every pair.
    private static func nearestPiercing(_ x: [V], _ triangles: [DynamicsTriangle], _ origin: V) -> Double? {
        struct Bounds {
            let lo: V
            let hi: V
            let face: DynamicsTriangle
        }
        var low = origin, high = origin
        for p in x {
            low = simd_min(low, p)
            high = simd_max(high, p)
        }
        let extent = high - low
        let axis = extent.x >= max(extent.y, extent.z) ? 0 : (extent.y >= extent.z ? 1 : 2)
        var boxes = triangles.map { face -> Bounds in
            let a = x[Int(face.x)], b = x[Int(face.y)], c = x[Int(face.z)]
            return Bounds(lo: simd_min(a, simd_min(b, c)), hi: simd_max(a, simd_max(b, c)), face: face)
        }
        boxes.sort { $0.lo[axis] < $1.lo[axis] }

        func pierces(_ edges: DynamicsTriangle, _ face: DynamicsTriangle) -> Bool {
            let a = x[Int(face.x)], b = x[Int(face.y)], c = x[Int(face.z)]
            let n = simd_cross(b - a, c - a)
            for k in 0..<3 {
                let i = edges[k], j = edges[(k + 1) % 3]
                // Shared vertices are ordinary mesh adjacency. An opposite
                // edge can still pierce the interior of a vertex neighbour.
                if i == face.x || i == face.y || i == face.z ||
                   j == face.x || j == face.y || j == face.z { continue }
                let p = x[Int(i)], q = x[Int(j)]
                let dp = simd_dot(p - a, n), dq = simd_dot(q - a, n)
                guard dp * dq < 0 else { continue }
                let direction = q - p
                let u = simd_dot(simd_cross(a - p, b - p), direction)
                let v = simd_dot(simd_cross(b - p, c - p), direction)
                let w = simd_dot(simd_cross(c - p, a - p), direction)
                if min(u, v, w) > 0 || max(u, v, w) < 0 { return true }
            }
            return false
        }

        var nearest = Double.infinity
        for i in boxes.indices {
            let a = boxes[i]
            for j in (i + 1)..<boxes.count {
                let b = boxes[j]
                if b.lo[axis] > a.hi[axis] { break }
                if a.lo.x > b.hi.x || b.lo.x > a.hi.x ||
                   a.lo.y > b.hi.y || b.lo.y > a.hi.y ||
                   a.lo.z > b.hi.z || b.lo.z > a.hi.z { continue }
                if pierces(a.face, b.face) || pierces(b.face, a.face) {
                    for k in 0..<3 {
                        nearest = min(nearest, simd_distance(x[Int(a.face[k])], origin),
                                      simd_distance(x[Int(b.face[k])], origin))
                    }
                }
            }
        }
        return nearest.isFinite ? nearest : nil
    }

    func pressure(_ air: Double) -> Double {
        if air <= pressures[0].x { return pressures[0].y }
        var lo = 0, hi = pressures.count - 1
        while hi - lo > 1 {
            let m = (lo + hi) / 2
            if pressures[m].x <= air { lo = m } else { hi = m }
        }
        let a = pressures[lo], b = pressures[hi]
        if air >= b.x { return b.y }
        return a.y + log(air / a.x) / log(b.x / a.x) * (b.y - a.y)
    }

    func at(_ air: Double) -> DynamicsReference {
        let p = pressure(air)
        let segment = segments.first { air <= $0.end.air } ?? segments[segments.count - 1]
        if air <= segment.start.air { return DynamicsReference(positions: segment.start.points, pressure: p) }
        if air >= segment.end.air { return DynamicsReference(positions: segment.end.points, pressure: p) }
        let t = segment.fraction(air / (1 + p / 101325))
        var x = segment.start.points
        for i in x.indices { x[i] += t * (segment.end.points[i] - x[i]) }
        return DynamicsReference(positions: x, pressure: p)
    }
}
