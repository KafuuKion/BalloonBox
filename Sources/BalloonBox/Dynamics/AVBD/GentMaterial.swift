import Foundation
import simd

/// Incompressible 2D-in-3D Gent Hyperelastic Thin-Shell Membrane with C² Extended Tail (BX-54).
///
/// Strain energy density per unit rest volume:
///   s = I_1 + J_reg^{-2} - 3  >= 0,   where J_reg = sqrt(det(C) + eps_J^2)
///   W(s) = -0.5 * mu * Jm * ln(1 - s / Jm)                             for s <= alpha * Jm
///   W(s) = Wt + Wt' * ds + 0.5 * Wt'' * ds^2 + (k_tail / 3) * ds^3     for s >  alpha * Jm
///
/// Properties:
/// - Exact C² continuity at s = alpha * Jm (energy, stress, and tangent stiffness).
/// - Strictly convex and finite for all s in [0, +infinity) — never tears, never NaNs,
///   no hard stretch cap (BX-54), smoothly stiffens to prevent runaway elongation.
/// - Local wall thickness h_f = h_0 / J (incompressibility λ₁λ₂λ₃ = 1) directly drives
///   Crystal Latex optics (BX-56 / BX-61).
public enum GentMaterial {
    public typealias Vec3 = SIMD3<Double>
    public typealias Mat3 = simd_double3x3

    /// Regularization floor for extreme compressive wrinkling (det(C) -> 0).
    public static let epsJ: Double = 0.05
    public static let epsJ2: Double = 0.0025

    /// Evaluates Gent + C² extended tail derivatives (dW/ds, d²W/ds²) at strain invariant s >= 0.
    @inline(__always)
    public static func derivatives(
        s rawS: Double,
        mu: Double,
        jm: Double,
        alphaTail: Double = 0.90
    ) -> (dW: Double, d2W: Double) {
        let s = max(0.0, rawS)
        let st = alphaTail * jm
        if s <= st {
            let q = 1.0 - s / jm
            let invQ = 1.0 / q
            let dW = 0.5 * mu * invQ
            let d2W = 0.5 * mu * invQ * invQ / jm
            return (dW, d2W)
        } else {
            let ds = s - st
            let om = 1.0 - alphaTail
            let invOm = 1.0 / om
            let invOm2 = invOm * invOm
            let wtP = 0.5 * mu * invOm
            let wtPP = 0.5 * mu * invOm2 / jm
            let kTail = 0.5 * mu * invOm2 / (jm * jm)
            let dW = wtP + wtPP * ds + kTail * ds * ds
            let d2W = wtPP + 2.0 * kTail * ds
            return (dW, d2W)
        }
    }

    /// Evaluates Gent + C² extended tail energy density W(s) for energy diagnostics.
    @inline(__always)
    public static func energyDensity(
        s rawS: Double,
        mu: Double,
        jm: Double,
        alphaTail: Double = 0.90
    ) -> Double {
        let s = max(0.0, rawS)
        let st = alphaTail * jm
        if s <= st {
            return -0.5 * mu * jm * log(1.0 - s / jm)
        } else {
            let ds = s - st
            let om = 1.0 - alphaTail
            let wt = -0.5 * mu * jm * log(om)
            let wtP = 0.5 * mu / om
            let wtPP = 0.5 * mu / (jm * om * om)
            let kTail = 0.5 * mu / (jm * jm * om * om)
            return wt + wtP * ds + 0.5 * wtPP * ds * ds + (kTail / 3.0) * ds * ds * ds
        }
    }

    /// Evaluates the exact nodal gradient and SPD 3x3 diagonal block Hessian contribution
    /// of a single triangle `(p0, p1, p2)` at local corner `localCorner` (0, 1, or 2).
    /// Also returns the triangle's area stretch J = A_curr / A_rest for thickness updates.
    @inline(__always)
    public static func triangleCornerGradHess(
        p0: Vec3,
        p1: Vec3,
        p2: Vec3,
        bm: SIMD4<Double>, // (b00, b01, b10, b11)
        restArea: Double,
        restThickness: Double,
        mu: Double,
        jm: Double,
        alphaTail: Double,
        localCorner: UInt8
    ) -> (grad: Vec3, hess: Mat3, stretchJ: Double) {
        let e1 = p1 - p0
        let e2 = p2 - p0
        let b00 = bm.x, b01 = bm.y, b10 = bm.z, b11 = bm.w

        // Deformation gradient columns F = [F0, F1] in R^{3x2}
        let f0 = e1 * b00 + e2 * b10
        let f1 = e1 * b01 + e2 * b11

        let c00 = simd_dot(f0, f0)
        let c11 = simd_dot(f1, f1)
        let c01 = simd_dot(f0, f1)

        let i1 = c00 + c11
        let detC = max(c00 * c11 - c01 * c01, 1e-8)
        let stretchJ = sqrt(detC)
        let jReg2 = detC + epsJ2
        let invJReg2 = 1.0 / jReg2
        let invJReg4 = invJReg2 * invJReg2

        let s = max(0.0, i1 + invJReg2 - 3.0)
        let (dW, d2W) = derivatives(s: s, mu: mu, jm: jm, alphaTail: alphaTail)

        // ds/dF = 2 * (F - J_reg^{-4} * F * adj(C))
        let fa0 = f0 * c11 - f1 * c01
        let fa1 = f1 * c00 - f0 * c01
        let dsDF0 = 2.0 * (f0 - invJReg4 * fa0)
        let dsDF1 = 2.0 * (f1 - invJReg4 * fa1)

        let vol0 = restArea * restThickness

        // Shape function derivative weights (w0, w1) of the requested corner:
        //   corner 0: (-(b00+b10), -(b01+b11))
        //   corner 1: (b00, b01)
        //   corner 2: (b10, b11)
        let w0: Double
        let w1: Double
        switch localCorner {
        case 0:
            w0 = -(b00 + b10)
            w1 = -(b01 + b11)
        case 1:
            w0 = b00
            w1 = b01
        default:
            w0 = b10
            w1 = b11
        }

        let dsDx = dsDF0 * w0 + dsDF1 * w1
        let grad = (vol0 * dW) * dsDx

        // Exact SPD 3x3 block Hessian (both tension AND compression):
        //   ds/dx_k = 2*(F0*w0 + F1*w1) - invJReg4 * gA,   where gA = 2*(Fa0*w0 + Fa1*w1) = d(det C)/dx_k
        //   d²s/dx_k²|_SPD = 2*(w0² + w1²)*I_3 + 2*invJReg6 * (gA outer gA)
        // Including the 2*invJReg6*(gA outer gA) term matches the exact compressive curvature of J_reg^{-2},
        // preventing Gauss-Seidel overshoot / checkerboard crumpling in low-stretch or neck regions!
        let gA = 2.0 * (fa0 * w0 + fa1 * w1)
        let invJReg6 = invJReg4 * invJReg2
        let bkSq = w0 * w0 + w1 * w1
        let isoCoeff = max(2.0 * vol0 * dW * bkSq, 1e-9)
        let anisoCoeff = vol0 * d2W
        let compCoeff = 2.0 * vol0 * dW * invJReg6

        let h00 = isoCoeff + anisoCoeff * dsDx.x * dsDx.x + compCoeff * gA.x * gA.x
        let h11 = isoCoeff + anisoCoeff * dsDx.y * dsDx.y + compCoeff * gA.y * gA.y
        let h22 = isoCoeff + anisoCoeff * dsDx.z * dsDx.z + compCoeff * gA.z * gA.z
        let h01 = anisoCoeff * dsDx.x * dsDx.y + compCoeff * gA.x * gA.y
        let h02 = anisoCoeff * dsDx.x * dsDx.z + compCoeff * gA.x * gA.z
        let h12 = anisoCoeff * dsDx.y * dsDx.z + compCoeff * gA.y * gA.z
        let hess = Mat3(
            Vec3(h00, h01, h02),
            Vec3(h01, h11, h12),
            Vec3(h02, h12, h22)
        )
        return (grad, hess, stretchJ)
    }

    /// Updates per-vertex wall thickness `thickness[i]` from current triangle area stretches
    /// using strictly positive area-weighted averaging: h_f = h_{0,f} / J_f (BX-56 / BX-61).
    public static func updateNodalThickness(
        positions: [Vec3],
        asset: BalloonShellAssetV2,
        into thickness: inout [Double],
        areaAccum: inout [Double]
    ) {
        let nVerts = positions.count
        if thickness.count != nVerts { thickness = [Double](repeating: 0, count: nVerts) }
        if areaAccum.count != nVerts { areaAccum = [Double](repeating: 0, count: nVerts) }
        for i in 0..<nVerts {
            thickness[i] = 0.0
            areaAccum[i] = 0.0
        }
        let tris = asset.triangles
        let restAreas = asset.restAreas
        let restH = asset.restThickness
        positions.withUnsafeBufferPointer { pos in
            tris.withUnsafeBufferPointer { tBuf in
                for fi in 0..<tBuf.count {
                    let t = tBuf[fi]
                    let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
                    let a0 = restAreas[fi]
                    let currArea = 0.5 * simd_length(simd_cross(pos[ib] - pos[ia], pos[ic] - pos[ia]))
                    let stretchJ = max(currArea / max(a0, 1e-14), 0.20)
                    let h0Tri = (restH[ia] + restH[ib] + restH[ic]) / 3.0
                    let hCurr = min(h0Tri * 3.0, max(h0Tri * 0.015, h0Tri / stretchJ))
                    let w = a0
                    thickness[ia] += hCurr * w
                    thickness[ib] += hCurr * w
                    thickness[ic] += hCurr * w
                    areaAccum[ia] += w
                    areaAccum[ib] += w
                    areaAccum[ic] += w
                }
            }
        }
        for i in 0..<nVerts {
            if areaAccum[i] > 1e-16 {
                thickness[i] /= areaAccum[i]
            } else {
                thickness[i] = restH[i]
            }
        }
    }
}
