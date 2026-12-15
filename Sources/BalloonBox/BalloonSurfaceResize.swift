import Foundation

extension ImportedSurfaceForce.SourceFootprint {
    func scaledGeometry(by factor: Double) -> Self {
        Self(anchor: anchor, footprint: .init(shape: footprint.shape,
            projectedSquareMetres: footprint.projectedSquareMetres * factor * factor,
            aspectRatio: footprint.aspectRatio, azimuthRadians: footprint.azimuthRadians))
    }
}

extension ImportedSurfaceForce.Checkpoint {
    func scaledGeometry(to identity: ImportedSurfaceForce.GeometryIdentity, by factor: Double) -> Self {
        let definition = definition.map { original in
            let load: ImportedSurfaceForce.Load
            if case .roundPeakMetres(let metres) = original.load {
                load = .roundPeakMetres(metres * factor)
            } else {
                load = original.load
            }
            return ImportedSurfaceForce.Definition(region: original.region.scaledGeometry(by: factor),
                                                   localDirection: original.localDirection, load: load)
        }
        return Self(geometry: identity, definition: definition, lastFootprint: lastFootprint?.scaledGeometry(by: factor),
                    motions: motions.map { .init(vertex: $0.vertex, offsetMetres: $0.offsetMetres * factor,
                                                 velocityMetresPerSecond: $0.velocityMetresPerSecond * factor) })
    }
}

extension ImportedLocalMembrane.Checkpoint {
    /// Scale the current shape and sealed gas. The next physics step finds contacts at the props' unchanged poses.
    func scaledGeometry(by factor: Double) -> Self {
        let chamber = chamber.map {
            ImportedLocalMembrane.ChamberCheckpoint(chargeVolume: $0.chargeVolume * factor * factor * factor,
                                                    amplitude: $0.amplitude * factor, velocity: $0.velocity * factor)
        }
        let sheet = sheet.map {
            ImportedSheetPress.State(motions: $0.motions.map { .init(vertex: $0.vertex,
                offsetMetres: $0.offsetMetres * factor, velocityMetresPerSecond: $0.velocityMetresPerSecond * factor) })
        }
        return Self(anchor: anchor.map { $0 * factor }, axis: axis, supportRadius: supportRadius * factor,
                    displacement: displacement * factor, velocity: velocity * factor, chamber: chamber, sheet: sheet)
    }
}
