import Foundation
import simd

/// Read-only render snapshot exchanged between physics (`WorldV2`) and Viewport / Photo renderers (Spec §2.5.1).
/// Strictly `NegW == 0` convex-hull upsampled positions + area-weighted smooth normals + physical wall thickness.
public struct ShellRenderFrame: Sendable {
    public let shellID: UUID
    public let displayPositions: [SIMD3<Float>]
    public let displayNormals: [SIMD3<Float>]
    public let wallThicknessMeters: [Float]
    public let lipMask: [Float]
    public let normalizedAirRatio: Float
    public let airStd: Double
    public let volume: Double
    public let pressure: Double
    public let occupiedVolume: Double
}

/// Unified 3D Physics World (`WorldV2`) built on Coupled-Gas AVBD + `NegW == 0` Loop Upsampling
/// + Generalized Winding Number + Tier-1 / Tier-2 Quality Channels.
public final class WorldV2 {
    public typealias Vec3 = SIMD3<Double>

    public private(set) var shells: [ShellInstanceV2] = []
    public private(set) var bodies: [RigidBodyV2] = []
    public var floorY: Double?
    public let solver = AVBDSolver()
    public private(set) var time: Double = 0.0
    public private(set) var revision: UInt64 = 0
    public var paused: Bool = false

    public init(floorY: Double? = 0.0) {
        self.floorY = floorY
    }

    public func add(shell: ShellInstanceV2) {
        if let idx = shells.firstIndex(where: { $0.id == shell.id }) {
            shells[idx] = shell
        } else {
            shells.append(shell)
        }
        revision &+= 1
    }

    public func add(body: RigidBodyV2) {
        if let idx = bodies.firstIndex(where: { $0.id == body.id }) {
            bodies[idx] = body
        } else {
            bodies.append(body)
        }
        revision &+= 1
    }

    public func remove(id: UUID) {
        shells.removeAll { $0.id == id }
        bodies.removeAll { $0.id == id }
        revision &+= 1
    }

    /// Advances the entire coupled world by `dt` seconds (Tier-1 realtime interactive).
    @discardableResult
    public func step(dt: Double) -> AVBDSolver.StepDiagnostics {
        revision &+= 1
        guard !paused, dt > 0, dt.isFinite else { return AVBDSolver.StepDiagnostics() }
        let diag = solver.step(
            shells: shells,
            bodies: bodies,
            floorY: floorY,
            dt: dt,
            tier: .realtimeInteractive
        )
        time += dt
        return diag
    }

    /// Runs Tier-2 photorealistic static refinement on the current pose using the exact same energy functional
    /// without advancing wall-clock simulation time or polluting live velocities (Spec §2.5.3).
    @discardableResult
    public func refineForStill(
        maxIterations: Int = 60,
        timeBudgetMs: Double = 120.0
    ) -> AVBDSolver.StepDiagnostics {
        solver.step(
            shells: shells,
            bodies: bodies,
            floorY: floorY,
            dt: 1.0 / 60.0,
            tier: .photorealisticRefine(maxIterations: maxIterations, timeBudgetMs: timeBudgetMs)
        )
    }

    /// Generates the strictly non-negative (`NegW == 0`) `ShellRenderFrame` for a given shell.
    public func renderFrame(for shell: ShellInstanceV2) -> ShellRenderFrame {
        let up = shell.asset.upsampler
        let coarseFloat = shell.positions.map { SIMD3<Float>(Float($0.x), Float($0.y), Float($0.z)) }
        var finePos: [SIMD3<Float>] = []
        var fineNorm: [SIMD3<Float>] = []
        var fineThick: [Float] = []
        up.applyPositions(coarseFloat, into: &finePos)
        up.computeSmoothNormals(finePos, into: &fineNorm)
        up.applyThickness(shell.thickness, into: &fineThick)

        let lipMask = up.fineBoundary.map { $0 ? Float(1.0) : Float(0.0) }
        let slack = shell.asset.puffedAir
        let full = shell.asset.normalAir
        let normAir: Float
        if full > slack + 1e-12 {
            let t = max(0.0, min(1.0, (shell.airStd - slack) / (full - slack)))
            normAir = Float(t * t * (3.0 - 2.0 * t))
        } else {
            normAir = shell.airStd > slack ? 1.0 : 0.0
        }

        return ShellRenderFrame(
            shellID: shell.id,
            displayPositions: finePos,
            displayNormals: fineNorm,
            wallThicknessMeters: fineThick,
            lipMask: lipMask,
            normalizedAirRatio: normAir,
            airStd: shell.airStd,
            volume: shell.lastVolume,
            pressure: shell.lastPressure,
            occupiedVolume: shell.occupiedVolume
        )
    }
}
