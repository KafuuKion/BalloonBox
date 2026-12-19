import Foundation
import simd

extension ShellDent.Floor {
    static let drawingLiftBand = 5e-5

    /// Lift a drawn vertex along the floor normal. This smooth, increasing height mapping preserves the order of
    /// the two walls where interpolation or the inner wall's thickness put either below the solved floor.
    func drawingLift(at point: SIMD3<Double>) -> Double {
        let height = distance(point)
        let gap = 1e-5, band = Self.drawingLiftBand
        guard height < band else { return 0 }
        let span = band - gap
        return gap + span * exp((height - band) / span) - height
    }
}
