import Foundation
import simd

/// Discrete Shells Hinge Bending Energy (Grinspun et al.) with wall-thickness cubic scaling (h³).
///
/// E_bend(e) = 0.5 * k_b * h_e^3 * (|e_0|^2 / A_{e,0}) * (theta_e - theta_{e,0})^2
///
/// Key properties for BalloonBox:
/// - In D/P states (thick wall h_e), h_e^3 preserves plump, rounded folds (BX-52).
/// - In N/MAX states (thin stretched wall h_e -> h_0 / λ²), bending stiffness drops naturally
///   by ~100x-1000x so the free neck bends effortlessly when pushed without fighting gas pressure (BX-53).
/// - Uses Gauss-Newton SPD local 3x3 Hessian k_eff * (∇θ)(∇θ)^T — guaranteed PSD and oscillation-free.
/// - Supports smooth D → P intrinsic rest angle θ_{e,0}(ã), locked to P rest for air >= P.
public enum HingeBending {
    public typealias Vec3 = SIMD3<Double>
    public typealias Mat3 = simd_double3x3

    /// Computes the exact gradient and Gauss-Newton PSD 3x3 block Hessian of hinge `h = (v0, v1, v2, v3)`
    /// for local slot `localSlot` (0, 1, 2, or 3).
    @inline(__always)
    public static func hingeSlotGradHess(
        x0: Vec3,
        x1: Vec3,
        x2: Vec3,
        x3: Vec3,
        restLength: Double,
        restArea: Double,
        theta0: Double,
        hEdge: Double,
        kb: Double,
        localSlot: UInt8
    ) -> (grad: Vec3, hess: Mat3) {
        let e = x1 - x0
        let eLen2 = simd_length_squared(e)
        if eLen2 < 1e-16 { return (.zero, Mat3(0)) }
        let eLen = sqrt(eLen2)
        let eHat = e / eLen

        let n1 = simd_cross(e, x2 - x0)
        let n2 = simd_cross(x3 - x0, e)
        let n1Sq = simd_length_squared(n1)
        let n2Sq = simd_length_squared(n2)
        if n1Sq < 1e-16 || n2Sq < 1e-16 { return (.zero, Mat3(0)) }

        let invL1 = 1.0 / sqrt(n1Sq)
        let invL2 = 1.0 / sqrt(n2Sq)
        let u1 = n1 * invL1
        let u2 = n2 * invL2
        let cosT = max(-1.0, min(1.0, simd_dot(u1, u2)))
        let sinT = simd_dot(simd_cross(u1, u2), eHat)

        // Single atan2 via angle-difference identity (eliminates 2nd atan2 + extra sin/cos!)
        let dTheta: Double
        if abs(theta0) < 1e-9 {
            dTheta = atan2(sinT, cosT)
        } else {
            let c0 = cos(theta0), s0 = sin(theta0)
            let sDiff = sinT * c0 - cosT * s0
            let cDiff = cosT * c0 + sinT * s0
            dTheta = atan2(sDiff, cDiff)
        }

        let kEff = kb * (hEdge * hEdge * hEdge) * (restLength * restLength) / max(restArea, 1e-12)
        if kEff <= 1e-16 { return (.zero, Mat3(0)) }

        // Exact dihedral angle gradients ∇_{x_k} θ (verified: moving x2/x3 in -n1/-n2 increases sinT = (u1 x u2)·eHat!)
        let g2 = -(eLen / n1Sq) * n1
        let g3 = -(eLen / n2Sq) * n2

        let gSlot: Vec3
        switch localSlot {
        case 2:
            gSlot = g2
        case 3:
            gSlot = g3
        case 0:
            let w02 = simd_dot(x2 - x1, e) / eLen2
            let w03 = simd_dot(x3 - x1, e) / eLen2
            gSlot = w02 * g2 + w03 * g3
        default: // slot 1
            let w12 = -simd_dot(x2 - x0, e) / eLen2
            let w13 = -simd_dot(x3 - x0, e) / eLen2
            gSlot = w12 * g2 + w13 * g3
        }

        let grad = (kEff * dTheta) * gSlot
        let hess = Mat3(
            Vec3(kEff * gSlot.x * gSlot.x, kEff * gSlot.x * gSlot.y, kEff * gSlot.x * gSlot.z),
            Vec3(kEff * gSlot.y * gSlot.x, kEff * gSlot.y * gSlot.y, kEff * gSlot.y * gSlot.z),
            Vec3(kEff * gSlot.z * gSlot.x, kEff * gSlot.z * gSlot.y, kEff * gSlot.z * gSlot.z)
        )
        return (grad, hess)
    }
}
