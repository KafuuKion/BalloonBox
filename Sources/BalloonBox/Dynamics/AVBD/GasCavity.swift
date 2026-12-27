import Foundation
import simd

/// Isothermal Ideal-Gas Cavity with Exact Closed Volume Gradient (including Free-State Virtual Cap!).
///
/// Key fixes over the cloud reference prototype:
/// 1. Correction 5: When the balloon is free (`!attached`), the virtual lip-cap volume gradient
///    (both direct ring terms AND the 1/L centroid reaction term) is distributed exactly onto
///    `lipRing` vertices, guaranteeing net gas force == 0 and net gas torque == 0 to machine
///    precision — free balloons never self-translate or self-spin!
/// 2. Correction 2: Gas pressure gradient (-p_gauge * ∇V) and gas compressibility Hessian
///    (-dp/dV * ∇V ∇Vᵀ) are integrated directly into each vertex's 3x3 AVBD block solve alongside
///    contact barriers — ZERO post-contact global push ping-pong!
/// 3. Smooth softplus vacuum lower bound (-800 Pa) prevents mesh collapse under total deflation
///    while gently sucking the membrane around interior props (BX-50).
public enum GasCavity {
    public typealias Vec3 = SIMD3<Double>
    public typealias Mat3 = simd_double3x3
    public typealias Tri = SIMD3<Int32>

    public static let atmosphericPressure: Double = 101_325.0
    /// Physical atmospheric floor (0 Pa) for OPEN untied balloons: deflating membranes gently relax
    /// and drape tautly around interior props (BX-50) without artificial vacuum suction pinching
    /// opposing walls through a torus prop's central hole.
    public static let vacuumFloorPressure: Double = 0.0
    public static let vacuumSoftplusBeta: Double = 0.04

    public struct State: Sendable {
        public var shellVolume: Double
        public var netVolume: Double
        public var gaugePressure: Double
        public var dpDV: Double // negative scalar: ∂p_gauge / ∂V_net <= 0
    }

    /// Computes exact closed volume `V_shell` and per-vertex exact outward volume gradient `dV/dx_i`
    /// into pre-allocated `gradV` (zero heap allocations).
    ///
    /// Includes exact virtual lip-cap gradient (direct + centroid terms) whenever `lipRing.count >= 3`,
    /// guaranteeing translational and rotational invariance (zero net force / zero net torque).
    public static func computeVolumeAndGradient(
        positions: [Vec3],
        triangles: [Tri],
        lipRing: [Int32],
        capSign: Double,
        into gradV: inout [Vec3]
    ) -> Double {
        let n = positions.count
        if gradV.count != n { gradV = [Vec3](repeating: .zero, count: n) }
        for i in 0..<n { gradV[i] = .zero }
        guard n > 0 else { return 0.0 }

        var origin = Vec3.zero
        for p in positions { origin += p }
        origin /= Double(n)

        var vol6 = 0.0
        positions.withUnsafeBufferPointer { pos in
            triangles.withUnsafeBufferPointer { tris in
                gradV.withUnsafeMutableBufferPointer { gBuf in
                    for t in tris {
                        let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
                        let a = pos[ia] - origin
                        let b = pos[ib] - origin
                        let c = pos[ic] - origin
                        let cBC = simd_cross(b, c)
                        let cCA = simd_cross(c, a)
                        let cAB = simd_cross(a, b)
                        vol6 += simd_dot(a, cBC)
                        gBuf[ia] += cBC * (1.0 / 6.0)
                        gBuf[ib] += cCA * (1.0 / 6.0)
                        gBuf[ic] += cAB * (1.0 / 6.0)
                    }
                }
            }
        }

        // Virtual lip-cap fan volume AND exact gradient on lipRing (Correction 5!)
        let ringCount = lipRing.count
        if ringCount >= 3 {
            var center = Vec3.zero
            for idx in lipRing { center += positions[Int(idx)] - origin }
            center /= Double(ringCount)

            let s6 = (capSign >= 0 ? 1.0 : -1.0) / 6.0
            var dVdCenter = Vec3.zero
            for k in 0..<ringCount {
                let iA = Int(lipRing[k])
                let iB = Int(lipRing[(k + 1) % ringCount])
                let a = positions[iA] - origin
                let b = positions[iB] - origin
                let crossBC = simd_cross(b, center)
                let crossCA = simd_cross(center, a)
                let crossAB = simd_cross(a, b)
                vol6 += (capSign >= 0 ? 1.0 : -1.0) * simd_dot(a, crossBC)
                gradV[iA] += crossBC * s6
                gradV[iB] += crossCA * s6
                dVdCenter += crossAB * s6
            }
            // Chain-rule distribution of dV/d(center) equally to all lip ring vertices
            let centerShare = dVdCenter / Double(ringCount)
            for idx in lipRing {
                gradV[Int(idx)] += centerShare
            }
        }

        return vol6 / 6.0
    }

    /// Evaluates isothermal gauge pressure and its exact derivative dp/dV_net <= 0.
    @inline(__always)
    public static func evaluatePressure(
        shellVolume: Double,
        restVolume: Double,
        airStd: Double,
        occupiedVolume: Double
    ) -> State {
        let vMin = max(restVolume * 0.02, 5e-6)
        let vNet = max(vMin, shellVolume - occupiedVolume)
        let nRT = atmosphericPressure * max(airStd, 1e-9)
        let pRaw = nRT / vNet - atmosphericPressure

        // Smooth C∞ softplus lower bound at vacuumFloorPressure (-800 Pa)
        let x = vacuumSoftplusBeta * (pRaw - vacuumFloorPressure)
        let pGauge: Double
        let sigmoid: Double
        if x > 25.0 {
            pGauge = pRaw
            sigmoid = 1.0
        } else if x < -25.0 {
            pGauge = vacuumFloorPressure
            sigmoid = 0.0
        } else {
            pGauge = vacuumFloorPressure + log1p(exp(x)) / vacuumSoftplusBeta
            sigmoid = 1.0 / (1.0 + exp(-x))
        }
        let dpDV = -(nRT / (vNet * vNet)) * sigmoid
        return State(shellVolume: shellVolume, netVolume: vNet, gaugePressure: pGauge, dpDV: dpDV)
    }

    /// Computes per-vertex gas gradient and rank-1 SPD Hessian block:
    ///   g_gas = -p_gauge * gradV_i
    ///   H_gas = (-dp/dV) * (gradV_i outer gradV_i)
    @inline(__always)
    public static func vertexGradHess(
        gradVi: Vec3,
        gasState: State,
        globalStiffnessScale: Double = 1.0
    ) -> (grad: Vec3, hess: Mat3) {
        let grad = -gasState.gaugePressure * gradVi
        let k = (-gasState.dpDV) * globalStiffnessScale
        let hess = Mat3(
            Vec3(k * gradVi.x * gradVi.x, k * gradVi.x * gradVi.y, k * gradVi.x * gradVi.z),
            Vec3(k * gradVi.y * gradVi.x, k * gradVi.y * gradVi.y, k * gradVi.y * gradVi.z),
            Vec3(k * gradVi.z * gradVi.x, k * gradVi.z * gradVi.y, k * gradVi.z * gradVi.z)
        )
        return (grad, hess)
    }
}
