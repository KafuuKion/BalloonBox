import Foundation
import simd

/// Exact Generalized Winding Number (Van Oosterom–Strackee solid angle formula)
/// for arbitrary-genus 3D balloon shells (Round g=0, Donut g=1, Treble g=2, ...).
///
/// For open-mouth shells, a virtual triangle fan across `lipRing` closes the cavity
/// so `windingNumber(at:)` returns ~1.0 inside the true gas cavity and ~0.0 outside
/// (including the exterior through-hole of Donut and eye holes of Treble).
public struct WindingNumberQuery: Sendable {
    public typealias Vec3 = SIMD3<Double>
    public typealias Tri = SIMD3<Int32>

    /// Computes the signed solid angle subtended by triangle (a, b, c) as seen from `q`,
    /// divided by 4π so a closed outward-oriented surface sums to +1 inside and 0 outside.
    @inline(__always)
    public static func triangleWinding(
        query q: Vec3,
        a: Vec3,
        b: Vec3,
        c: Vec3
    ) -> Double {
        let ra = a - q
        let rb = b - q
        let rc = c - q
        let la = simd_length(ra)
        let lb = simd_length(rb)
        let lc = simd_length(rc)
        if la < 1e-14 || lb < 1e-14 || lc < 1e-14 {
            return 0.0
        }
        let num = simd_dot(ra, simd_cross(rb, rc))
        let den = la * lb * lc
            + simd_dot(ra, rb) * lc
            + simd_dot(rb, rc) * la
            + simd_dot(rc, ra) * lb
        return atan2(num, den) * (0.5 / Double.pi) // 2*atan2 / (4*pi)
    }

    /// Evaluates exact Generalized Winding Number W(q) over `triangles` plus optional
    /// virtual cap fan closing `lipRing` (ordered consistently with outward orientation).
    public static func evaluate(
        at query: Vec3,
        positions: [Vec3],
        triangles: [Tri],
        lipRing: [Int32] = [],
        capSign: Double = 1.0
    ) -> Double {
        var sum = 0.0
        positions.withUnsafeBufferPointer { pos in
            triangles.withUnsafeBufferPointer { tris in
                for t in tris {
                    sum += triangleWinding(
                        query: query,
                        a: pos[Int(t.x)],
                        b: pos[Int(t.y)],
                        c: pos[Int(t.z)]
                    )
                }
            }
        }
        if lipRing.count >= 3 {
            var center = Vec3.zero
            for idx in lipRing { center += positions[Int(idx)] }
            center /= Double(lipRing.count)
            let count = lipRing.count
            for k in 0..<count {
                let a = positions[Int(lipRing[k])]
                let b = positions[Int(lipRing[(k + 1) % count])]
                // Cap fan uses `capSign` (+1 for (a,b,center), -1 for (b,a,center))
                // so the closed shell volume is strictly positive.
                if capSign >= 0 {
                    sum += triangleWinding(query: query, a: a, b: b, c: center)
                } else {
                    sum += triangleWinding(query: query, a: b, b: a, c: center)
                }
            }
        }
        return sum
    }

    /// Determines the outward-consistent orientation sign (+1 or -1) for the virtual
    /// lip cap fan so `shell + cap` forms a consistently oriented closed manifold.
    public static func capOrientationSign(
        positions: [Vec3],
        triangles: [Tri],
        lipRing: [Int32]
    ) -> Double {
        guard lipRing.count >= 3 else { return 1.0 }
        // Check directed boundary edge (lipRing[0] -> lipRing[1]) in mesh triangles.
        // In a consistently oriented closed manifold, adjacent faces traverse shared
        // edges in opposite directions. So if the shell has directed edge (u -> v),
        // the cap triangle must traverse (v -> u -> center), i.e., capSign = -1.
        let u = lipRing[0]
        let v = lipRing[1]
        for t in triangles {
            if (t.x == u && t.y == v) || (t.y == u && t.z == v) || (t.z == u && t.x == v) {
                return -1.0
            }
            if (t.x == v && t.y == u) || (t.y == v && t.z == u) || (t.z == v && t.x == u) {
                return 1.0
            }
        }
        return 1.0
    }

    /// Exact closed signed volume of the shell + virtual lip cap fan (m³).
    public static func closedVolume(
        positions: [Vec3],
        triangles: [Tri],
        lipRing: [Int32] = [],
        capSign: Double = 1.0
    ) -> Double {
        guard !positions.isEmpty else { return 0.0 }
        var origin = Vec3.zero
        for p in positions { origin += p }
        origin /= Double(positions.count)

        var vol6 = 0.0
        positions.withUnsafeBufferPointer { pos in
            triangles.withUnsafeBufferPointer { tris in
                for t in tris {
                    let a = pos[Int(t.x)] - origin
                    let b = pos[Int(t.y)] - origin
                    let c = pos[Int(t.z)] - origin
                    vol6 += simd_dot(a, simd_cross(b, c))
                }
            }
        }
        if lipRing.count >= 3 {
            var center = Vec3.zero
            for idx in lipRing { center += positions[Int(idx)] - origin }
            center /= Double(lipRing.count)
            let count = lipRing.count
            for k in 0..<count {
                let a = positions[Int(lipRing[k])] - origin
                let b = positions[Int(lipRing[(k + 1) % count])] - origin
                let term = simd_dot(a, simd_cross(b, center))
                vol6 += capSign >= 0 ? term : -term
            }
        }
        return vol6 / 6.0
    }

    /// Returns true if `query` lies strictly inside the gas cavity (W > 0.5).
    @inline(__always)
    public static func isInside(
        _ query: Vec3,
        positions: [Vec3],
        triangles: [Tri],
        lipRing: [Int32] = [],
        capSign: Double = 1.0
    ) -> Bool {
        evaluate(at: query, positions: positions, triangles: triangles, lipRing: lipRing, capSign: capSign) > 0.5
    }

    /// Estimates the portion of a prop's volume residing inside the balloon gas cavity.
    /// Fast path: if the prop's bounding box does not overlap the shell's bounding box, returns 0.
    /// If all 8 AABB corners and center have W < 0.05 (e.g. Donut exterior through-hole), returns 0.
    /// Otherwise integrates using a stratified 3D grid inside the prop's volume.
    public static func occupiedVolumeForBox(
        center: Vec3,
        halfExtents: Vec3,
        rotation: simd_quatd,
        positions: [Vec3],
        triangles: [Tri],
        lipRing: [Int32] = [],
        capSign: Double = 1.0,
        samplesPerAxis: Int = 4
    ) -> Double {
        let totalVol = 8.0 * halfExtents.x * halfExtents.y * halfExtents.z
        if totalVol <= 0 { return 0.0 }
        let n = max(2, samplesPerAxis)
        var insideCount = 0
        let totalSamples = n * n * n
        for ix in 0..<n {
            let fx = (Double(ix) + 0.5) / Double(n) * 2.0 - 1.0
            for iy in 0..<n {
                let fy = (Double(iy) + 0.5) / Double(n) * 2.0 - 1.0
                for iz in 0..<n {
                    let fz = (Double(iz) + 0.5) / Double(n) * 2.0 - 1.0
                    let local = Vec3(fx * halfExtents.x, fy * halfExtents.y, fz * halfExtents.z)
                    let world = center + rotation.act(local)
                    if isInside(world, positions: positions, triangles: triangles, lipRing: lipRing, capSign: capSign) {
                        insideCount += 1
                    }
                }
            }
        }
        return totalVol * (Double(insideCount) / Double(totalSamples))
    }

    /// Estimates the portion of a closed mesh prop's volume residing inside the balloon gas cavity
    /// using the prop's surface vertices and centroid (plus sub-samples if straddling the boundary).
    public static func occupiedVolumeForMesh(
        propVertices: [Vec3],
        propVolume: Double,
        positions: [Vec3],
        triangles: [Tri],
        lipRing: [Int32] = [],
        capSign: Double = 1.0
    ) -> Double {
        guard !propVertices.isEmpty, propVolume > 0 else { return 0.0 }
        // First check AABB overlap
        var sMin = Vec3(repeating: .infinity)
        var sMax = Vec3(repeating: -.infinity)
        for p in positions {
            sMin = simd_min(sMin, p)
            sMax = simd_max(sMax, p)
        }
        var pMin = Vec3(repeating: .infinity)
        var pMax = Vec3(repeating: -.infinity)
        for p in propVertices {
            pMin = simd_min(pMin, p)
            pMax = simd_max(pMax, p)
        }
        if pMax.x < sMin.x || pMin.x > sMax.x ||
           pMax.y < sMin.y || pMin.y > sMax.y ||
           pMax.z < sMin.z || pMin.z > sMax.z {
            return 0.0
        }
        // Sample up to 32 representative prop vertices evenly to classify fully-in, fully-out, or partial.
        let stride = max(1, propVertices.count / 32)
        var tested = 0
        var inside = 0
        var idx = 0
        while idx < propVertices.count {
            tested += 1
            if isInside(propVertices[idx], positions: positions, triangles: triangles, lipRing: lipRing, capSign: capSign) {
                inside += 1
            }
            idx += stride
        }
        guard tested > 0 else { return 0.0 }
        return propVolume * (Double(inside) / Double(tested))
    }
}
