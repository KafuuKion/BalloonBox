import Foundation
import simd

struct DonutObliqueBoreAudit {
    struct Measurement: Encodable {
        let apertureRayIntersections: Int
        let shellControlRayIntersections: Int
        let nearestEditedTriangleXMetres: Double?
    }

    let apertureBounds: [SIMD2<Double>]
    let mesh: PhotoMesh
    private let incidentTriangleMinimumX: [Float]

    init(apertureBounds: [SIMD2<Double>], mesh: PhotoMesh) {
        self.apertureBounds = apertureBounds
        self.mesh = mesh
        var minimumX = mesh.positions.map(\.x)
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = Int(mesh.indices[i])
            let b = Int(mesh.indices[i + 1])
            let c = Int(mesh.indices[i + 2])
            let minimum = min(mesh.positions[a].x, mesh.positions[b].x, mesh.positions[c].x)
            minimumX[a] = min(minimumX[a], minimum)
            minimumX[b] = min(minimumX[b], minimum)
            minimumX[c] = min(minimumX[c], minimum)
        }
        incidentTriangleMinimumX = minimumX
    }

    func preservesProjectedAperture(_ surface: ImportedMembraneSurface?) -> Bool {
        (surface?.edits ?? []).allSatisfy { edit in
            Double(min(incidentTriangleMinimumX[edit.index], edit.position.x)) > apertureBounds[1].x
        }
    }

    func measure(_ surface: ImportedMembraneSurface?) -> Measurement {
        var positions = mesh.positions
        var displaced = [Bool](repeating: false, count: positions.count)
        for edit in surface?.edits ?? [] {
            positions[edit.index] = edit.position
            displaced[edit.index] = true
        }
        let center = (apertureBounds[0] + apertureBounds[1]) / 2
        let apertureRay = SIMD3<Double>(center.x, center.y, -0.03)
        let side = SIMD3<Double>(apertureBounds[1].x.nextUp + (apertureBounds[1].x - center.x) / 2, center.y, -0.03)
        var holeHits = 0
        var shellHits = 0
        var firstAffectedX: Double?
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = Int(mesh.indices[i])
            let b = Int(mesh.indices[i + 1])
            let c = Int(mesh.indices[i + 2])
            let triangle = ImportedRigidContact.Triangle(a: SIMD3<Double>(positions[a]),
                b: SIMD3<Double>(positions[b]), c: SIMD3<Double>(positions[c]))
            if let depth = triangle.intersection(from: apertureRay, direction: [0, 0, 1]), depth >= 0 {
                holeHits += 1
            }
            if let depth = triangle.intersection(from: side, direction: [0, 0, 1]), depth >= 0 {
                shellHits += 1
            }
            if displaced[a] || displaced[b] || displaced[c] {
                let minimum = Double(min(positions[a].x, positions[b].x, positions[c].x,
                                         mesh.positions[a].x, mesh.positions[b].x, mesh.positions[c].x))
                firstAffectedX = min(firstAffectedX ?? minimum, minimum)
            }
        }
        return Measurement(apertureRayIntersections: holeHits, shellControlRayIntersections: shellHits,
                           nearestEditedTriangleXMetres: firstAffectedX)
    }
}
