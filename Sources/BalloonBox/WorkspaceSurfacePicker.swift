import Foundation
import simd

enum WorkspaceSurfacePicker {
    struct Hit: Sendable {
        struct Triangle: Sendable {
            let sourceFace: Int
            let corners: SIMD3<Int>
            let barycentric: SIMD3<Double>
            var partIndex = 0
        }

        let objectID: UUID
        let point: SIMD3<Float>
        let triangle: Triangle
    }

    private struct Candidate: Sendable {
        let objectID: UUID
        let parts: [PhotoObject]
        var refinement: RoundPadRefinement.Frame? = nil
    }

    @MainActor
    static func pick(in scene: SceneState, origin: SIMD3<Float>, direction: SIMD3<Float>,
                     minimumDistance: Float = 0, maximumDistance: Float = .infinity) async -> Hit? {
        let squaredLength = simd_length_squared(direction)
        guard squaredLength.isFinite, squaredLength > 0, maximumDistance > minimumDistance else { return nil }
        let direction = direction / sqrt(squaredLength)
        let membranes = scene.membraneSurfaces
        let importedMembranes = scene.importedMembraneSurfaces
        let candidates = scene.objects.compactMap { object -> Candidate? in
            guard !Task.isCancelled else { return nil }
            if let refinement = importedMembranes[object.id]?.roundPad {
                let part = PhotoObject(mesh: refinement.basis.mesh, position: object.position, size: .one,
                                       orientation: object.orientation, color: .zero, objectID: object.id)
                return Candidate(objectID: object.id, parts: [part], refinement: refinement)
            }
            guard
                  membranes[object.id] != nil || importedMembranes[object.id] != nil || couldIntersect(object, origin: origin, direction: direction,
                      from: minimumDistance, to: maximumDistance),
                  let (parts, _) = try? PhotoBackground.photoObjects(for: [object], membraneSurfaces: membranes,
                                                                    importedMembranes: importedMembranes) else { return nil }
            return Candidate(objectID: object.id, parts: parts)
        }
        let avatars = scene.vrm.subjects
        let worker = Task.detached(priority: .userInitiated) { () -> Hit? in
            var parts = candidates
            for avatar in avatars {
                guard !Task.isCancelled else { return nil }
                if let meshes = try? avatar.photoObjects() {
                    parts.append(Candidate(objectID: avatar.id, parts: meshes))
                }
            }
            return nearest(in: parts, origin: origin, direction: direction,
                           minimumDistance: Double(minimumDistance), maximumDistance: Double(maximumDistance))
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    private static func couldIntersect(_ object: SceneObject, origin: SIMD3<Float>, direction: SIMD3<Float>,
                                       from minimum: Float, to maximum: Float) -> Bool {
        let inverse = object.orientation.inverse
        let origin = inverse.act(origin - object.position)
        let direction = inverse.act(direction)
        // Pad the bounds for rounding in translated and rotated imports.
        let padding = simd_reduce_max(simd_abs(origin)).ulp * 8
        let halfSize = object.size / 2 + SIMD3<Float>(repeating: padding)
        var near = minimum
        var far = maximum
        for axis in 0..<3 {
            if direction[axis] == 0 {
                if abs(origin[axis]) > halfSize[axis] { return false }
                continue
            }
            let start = (-halfSize[axis] - origin[axis]) / direction[axis]
            let end = (halfSize[axis] - origin[axis]) / direction[axis]
            near = max(near, min(start, end))
            far = min(far, max(start, end))
            if near > far { return false }
        }
        return true
    }

    private static func nearest(in candidates: [Candidate], origin: SIMD3<Float>, direction: SIMD3<Float>,
                                minimumDistance: Double, maximumDistance: Double) -> Hit? {
        var bestDistance = maximumDistance
        var result: Hit?
        for candidate in candidates {
            let deformed = candidate.refinement?.positions ?? [:]
            for (partIndex, part) in candidate.parts.enumerated() {
                let inverse = part.orientation.inverse
                let localOrigin = SIMD3<Double>(inverse.act(origin - part.position))
                let localDirection = SIMD3<Double>(inverse.act(direction))
                let scale = SIMD3<Double>(part.size)
                let mesh = part.mesh
                for face in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                    if face.isMultiple(of: 3072) && Task.isCancelled { return nil }
                    let aIndex = Int(mesh.indices[face])
                    let bIndex = Int(mesh.indices[face + 1])
                    let cIndex = Int(mesh.indices[face + 2])
                    guard max(aIndex, bIndex, cIndex) < mesh.positions.count else { continue }
                    let a = SIMD3<Double>(deformed[aIndex] ?? mesh.positions[aIndex]) * scale
                    let b = SIMD3<Double>(deformed[bIndex] ?? mesh.positions[bIndex]) * scale
                    let c = SIMD3<Double>(deformed[cIndex] ?? mesh.positions[cIndex]) * scale
                    if let hit = intersection(origin: localOrigin, direction: localDirection, a: a, b: b, c: c),
                       hit.distance >= minimumDistance, hit.distance < bestDistance {
                        let material: (Int, SIMD3<Int>, SIMD3<Double>)
                        if let refinement = candidate.refinement {
                            guard let bound = refinement.basis.materialSample(face: face / 3, barycentric: hit.barycentric)
                            else { continue }
                            material = bound
                        } else {
                            material = (face / 3, [aIndex,bIndex,cIndex], hit.barycentric)
                        }
                        bestDistance = hit.distance
                        result = Hit(objectID: candidate.objectID, point: origin + Float(hit.distance) * direction,
                            triangle: .init(sourceFace: material.0, corners: material.1,
                                            barycentric: material.2, partIndex: partIndex))
                    }
                }
            }
        }
        return result
    }

    private static func intersection(origin: SIMD3<Double>, direction: SIMD3<Double>,
                                     a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>)
        -> (distance: Double, barycentric: SIMD3<Double>)? {
        let edge = b - a
        let other = c - a
        let perpendicular = simd_cross(direction, other)
        let determinant = simd_dot(edge, perpendicular)
        guard determinant != 0 else { return nil }
        let offset = origin - a
        let u = simd_dot(offset, perpendicular) / determinant
        guard u >= 0, u <= 1 else { return nil }
        let cross = simd_cross(offset, edge)
        let v = simd_dot(direction, cross) / determinant
        guard v >= 0, u + v <= 1 else { return nil }
        return (simd_dot(other, cross) / determinant, [1 - (u + v), u, v])
    }
}
