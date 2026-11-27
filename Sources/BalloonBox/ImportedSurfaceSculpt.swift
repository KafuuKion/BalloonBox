import Foundation

/// One independently authored local displacement field on the fixed shell.
/// No load, stiffness, response clock, or change to the source mesh.
struct ImportedSurfaceSculpt {
    typealias Point = SIMD3<Double>

    struct Placement: Equatable {
        let anchor: ImportedSurfaceForce.Anchor
        let footprint: ImportedSurfaceForce.Footprint
        // Requested peak local translation of the represented patch, in metres.
        let localDisplacementMetres: Point
    }

    struct Checkpoint: Codable, Equatable, Sendable {
        let geometry: ImportedSurfaceForce.GeometryIdentity
        let region: ImportedSurfaceForce.SourceFootprint
        let localDisplacementMetres: Point

        var isValid: Bool {
            geometry.isValid && region.isValid(in: geometry) &&
                (0..<3).allSatisfy { localDisplacementMetres[$0].isFinite } &&
                localDisplacementMetres != .zero
        }
    }

    let placement: Placement
    let checkpoint: Checkpoint
    let layer: ImportedSurfaceForce.DisplacementLayer

    init?(placement: Placement, geometry: ImportedSurfaceForce) {
        guard let region = geometry.sourceRegion(on: placement.anchor, footprint: placement.footprint) else { return nil }
        self.init(restoring: Checkpoint(geometry: geometry.geometryIdentity, region: region,
                                       localDisplacementMetres: placement.localDisplacementMetres),
                  geometry: geometry)
    }

    init?(restoring saved: Checkpoint, geometry: ImportedSurfaceForce) {
        guard saved.isValid, saved.geometry == geometry.geometryIdentity,
              let anchor = geometry.boundAnchor(for: saved.region.anchor),
              let layer = geometry.displacementLayer(on: anchor, footprint: saved.region.footprint,
                                                     peakMetres: saved.localDisplacementMetres) else { return nil }
        placement = Placement(anchor: anchor, footprint: saved.region.footprint,
                              localDisplacementMetres: saved.localDisplacementMetres)
        checkpoint = saved
        self.layer = layer
    }
}
