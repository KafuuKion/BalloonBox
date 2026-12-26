import Foundation
import simd

/// A material grid shared by every gas amount. Rings follow the mean of the
/// normalized D/P/N/MAX arclengths, so neither D nor MAX sets the resolution alone.
struct RingGrid: Sendable {
    typealias V = SIMD3<Double>
    typealias Face = SIMD3<Int32>
    let nodes: [Int]
    let faces: [Face]
    let stiffness: [Double]
    let mouth: [Int32]
    let starts: [Int]
    let indices: [Int]
    let weights: [Double]

    /// Restrict only a periodic grid whose bands have uniform material.
    /// A seam, a hole, or varying stiffness keeps the original triangles.
    static func reduction(keys: [[V]], boundary: [Int32], triangles: [Face], stiffness: [Double]) -> Self? {
        let m = boundary.count
        guard m >= 3, let first = keys.first, first.count > m + 1,
              (first.count - 1) % m == 0, boundary.indices.allSatisfy({ boundary[$0] == Int32($0) }),
              keys.allSatisfy({ $0.count == first.count }), triangles.count == stiffness.count else { return nil }
        let rows = (first.count - 1) / m
        guard triangles.count == m * (2 * rows - 1) else { return nil }
        // Hermite parameters require strictly increasing arclength.
        for row in 0..<rows {
            let step = row * m
            guard keys.contains(where: { x in
                (0..<m).contains { c in x[step + c] != x[min(step + m + c, first.count - 1)] }
            }) else { return nil }
            let begin = 2 * m * row
            for c in 0..<m {
                let a = Int32(row * m + c), b = Int32(row * m + (c + 1) % m)
                let k = begin + (row == rows - 1 ? c : 2 * c)
                guard stiffness[k] == stiffness[begin] else { return nil }
                if row == rows - 1 {
                    guard triangles[k] == Face(a, b, Int32(first.count - 1)) else { return nil }
                } else {
                    let lower = a + Int32(m)
                    guard triangles[k] == Face(a, b, lower),
                          triangles[k + 1] == Face(b, b + Int32(m), lower),
                          stiffness[k + 1] == stiffness[begin] else { return nil }
                }
            }
        }
        return Self(keys: keys, columns: m, stiffness: stiffness)
    }

    init(keys: [[V]], columns m: Int, stiffness raw: [Double]) {
        let last = keys[0].count - 1, rings = last / m
        func node(_ row: Int, _ column: Int) -> Int { min(last, row * m + column) }
        var arc = [Double](repeating: 0, count: rings + 1)
        for x in keys {
            var d = [Double](repeating: 0, count: rings + 1)
            for j in 1...rings {
                var sum = 0.0
                for c in 0..<m { sum += simd_distance(x[node(j - 1, c)], x[node(j, c)]) }
                d[j] = d[j - 1] + sum
            }
            for j in 1...rings { arc[j] += d[j] / (Double(keys.count) * d[rings]) }
        }
        let count = 40
        var rows = [0]
        for j in 1..<count {
            let t = Double(j) / Double(count)
            let best = arc.indices.min { abs(arc[$0] - t) < abs(arc[$1] - t) }!
            if best > rows.last!, best < rings { rows.append(best) }
        }
        // Retain the short arc that turns out of the lip in the flared state.
        if rows[1] >= 4 { rows.insert(rows[1] / 2, at: 1) }
        rows.append(rings)
        let bands = rows.count - 1
        var density = [Double]()
        for i in 0..<bands {
            let row = rows[i], next = rows[i + 1], prev = rows[max(0, i - 1)]
            var values = [Double]()
            for x in keys {
                var circumference = 0.0, width = 0.0
                for c in 0..<m {
                    let p = x[node(row, c)]
                    circumference += simd_distance(p, x[node(row, (c + 1) % m)])
                    let up = simd_distance(p, x[node(next, c)])
                    width += i == 0 ? up : (up + simd_distance(p, x[node(prev, c)])) * 0.5
                }
                values.append(circumference * Double(m) / width)
            }
            values.sort()
            density.append((values[1] + values[2]) * 0.5)
        }
        // Only integral subdivisions of the original columns are used. The
        // circular boundary and the pole keep exact source material coordinates.
        var sizes = [Int]()
        for i in 0..<bands {
            var average = 0.0
            for k in -2...2 { average += Double(3 - abs(k)) * density[min(bands - 1, max(0, i + k))] }
            let n = 1 << Int(max(3.0, log2(average / 9).rounded()))
            sizes.append(min(n, m))
        }
        sizes.append(1)
        var nodes = [Int](), offsets = [Int]()
        for (j, row) in rows.enumerated() {
            offsets.append(nodes.count)
            for c in 0..<sizes[j] { nodes.append(node(row, c * m / sizes[j])) }
        }
        self.nodes = nodes
        mouth = (0..<sizes[0]).map { Int32($0) }
        var faces = [Face](), moduli = [Double]()
        for i in 0..<bands {
            let n = sizes[i], l = sizes[i + 1]
            let a0 = offsets[i], b0 = offsets[i + 1]
            var mu = 0.0
            for j in rows[i]..<rows[i + 1] {
                mu += raw[2 * m * j] * (arc[j + 1] - arc[j])
            }
            mu /= arc[rows[i + 1]] - arc[rows[i]]
            var a = 0, b = 0
            while a < n || b < l {
                let u = Int32(a0 + a % n), v = Int32(b0 + b % l)
                // Join different ring sizes without T-junctions. Alternate
                // diagonal direction on ties to avoid a systematic torsion.
                let d = (a + 1) * l - (b + 1) * n
                if a < n && (l == 1 || d < 0 || (d == 0 && i.isMultiple(of: 2))) {
                    faces.append([u, Int32(a0 + (a + 1) % n), v])
                    a += 1
                    if l == 1 { b = 1 }
                } else {
                    faces.append([u, Int32(b0 + (b + 1) % l), v])
                    b += 1
                }
                moduli.append(mu)
            }
        }
        self.faces = faces
        stiffness = moduli

        // A sparse tensor product of non-uniform Hermite interpolation along
        // the meridian and periodic cubic interpolation around each source ring.
        var starts = [0], indices = [Int](), weights = [Double]()
        var band = 0
        for j in 0..<rings {
            while rows[band + 1] <= j { band += 1 }
            let left = max(0, band - 1), right = min(bands, band + 2)
            let lo = arc[rows[band]], hi = arc[rows[band + 1]]
            let t = (arc[j] - lo) / (hi - lo)
            let blend = t * t * (3 - 2 * t)
            let d0 = t * (1 - t) * (1 - t) * (hi - lo) / (hi - arc[rows[left]])
            let d1 = t * t * (1 - t) * (hi - lo) / (arc[rows[right]] - lo)
            let spans = [left, band, band + 1, right]
            let meridian = [-d0, 1 - blend + d1, blend + d0, -d1]
            for c in 0..<m {
                for k in 0..<4 where meridian[k] != 0 {
                    let ring = spans[k], n = sizes[ring], offset = offsets[ring]
                    if n == 1 {
                        indices.append(offset)
                        weights.append(meridian[k])
                        continue
                    }
                    let q = c * n / m, f = Double((c * n) % m) / Double(m)
                    let smooth = f * f * (3 - 2 * f)
                    let a = 0.5 * f * (1 - f) * (1 - f), b = 0.5 * f * f * (1 - f)
                    let around = [-a, 1 - smooth + b, smooth + a, -b]
                    for r in 0..<4 where around[r] != 0 {
                        indices.append(offset + (q + r + n - 1) % n)
                        weights.append(meridian[k] * around[r])
                    }
                }
                starts.append(indices.count)
            }
        }
        indices.append(nodes.count - 1)
        weights.append(1)
        starts.append(indices.count)
        self.starts = starts
        self.indices = indices
        self.weights = weights
    }

    func gather<T>(_ array: [T]) -> [T] { nodes.map { array[$0] } }

    func sample(_ x: [V], flared: Bool, columns m: Int) -> [V] {
        guard flared else { return gather(x) }
        // Smooth the source's coincident rows and the abrupt change of
        // sampling near the lip before restriction, leaving the body intact.
        let origin = x.prefix(m).reduce(V.zero, +) / Double(m)
        let radius = simd_distance(x[0], origin)
        let end = x.count - m - 1
        var p = x
        for _ in 0..<4 {
            let previous = p
            for i in m..<end where simd_distance_squared(x[i], origin) < 64 * radius * radius {
                let sum = previous[i - m] + previous[i + m]
                p[i] = 0.5 * previous[i] + 0.25 * sum
            }
        }
        return nodes.map { i in
            let t = min(1.0, max(0.0, (8 - simd_distance(x[i], origin) / radius) / 5))
            return x[i] + (t * t * (3 - 2 * t)) * (p[i] - x[i])
        }
    }

    func accumulate(_ i: Int, weight: Double, into output: inout [Double]) {
        for k in starts[i]..<starts[i + 1] { output[indices[k]] += weights[k] * weight }
    }

    func nearest(_ i: Int) -> Int? {
        (starts[i]..<starts[i + 1]).max { weights[$0] < weights[$1] }.map { indices[$0] }
    }

    func expand(_ x: [V], thickness: [Double]) -> ([V], [Double]) {
        let count = starts.count - 1
        var points = [V](repeating: .zero, count: count)
        var width = [Double](repeating: 0, count: count)
        for i in 0..<count {
            var h = 0.0, sum = 0.0
            for k in starts[i]..<starts[i + 1] {
                let j = indices[k], w = weights[k]
                points[i] += w * x[j]
                if w > 0 { h += w * thickness[j]; sum += w }
            }
            width[i] = h / sum
        }
        return (points, width)
    }
}
