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
        var staticIndex: ImportedRigidContact? = nil
    }

    @MainActor
    static func pick(in scene: SceneState, origin: SIMD3<Float>, direction: SIMD3<Float>,
                     minimumDistance: Float = 0, maximumDistance: Float = .infinity,
                     visibleIDs: Set<UUID>? = nil, displayedAvatarParts: [UUID: [PhotoObject]]? = nil) async -> Hit? {
        let squaredLength = simd_length_squared(direction)
        guard squaredLength.isFinite, squaredLength > 0, maximumDistance > minimumDistance else { return nil }
        let direction = direction / sqrt(squaredLength)
        let candidates = sceneCandidates(in: scene, visibleIDs: visibleIDs, origin: origin, direction: direction,
                                         minimum: minimumDistance, maximum: maximumDistance)
        let avatars = scene.vrm.subjects
        let worker = Task.detached(priority: .userInitiated) { () -> Hit? in
            var parts = candidates
            for avatar in avatars where visibleIDs?.contains(avatar.id) != false {
                guard !Task.isCancelled else { return nil }
                let meshes = displayedAvatarParts == nil ? try? avatar.photoObjects() : displayedAvatarParts?[avatar.id]
                if let meshes { parts.append(Candidate(objectID: avatar.id, parts: meshes)) }
            }
            return nearest(in: parts, origin: origin, direction: direction,
                           minimumDistance: Double(minimumDistance), maximumDistance: Double(maximumDistance))
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    @MainActor
    static func occludesHandle(in scene: SceneState, origin: SIMD3<Float>, direction: SIMD3<Float>,
                               minimum: Float, maximum: Float, visibleIDs: Set<UUID>,
                               displayedAvatarParts: [UUID: [PhotoObject]]) -> Bool {
        guard maximum > minimum else { return false }
        var candidates = sceneCandidates(in: scene, visibleIDs: visibleIDs, origin: origin, direction: direction,
                                         minimum: minimum, maximum: maximum)
        for (id, parts) in displayedAvatarParts where visibleIDs.contains(id) {
            candidates.append(Candidate(objectID: id, parts: parts))
        }
        return nearest(in: candidates, origin: origin, direction: direction,
                       minimumDistance: Double(minimum), maximumDistance: Double(maximum)) != nil
    }

    static func staticIndex(for object: SceneObject, deformed: Bool) -> ImportedRigidContact? {
        guard !deformed, case .imported(let model) = object.kind else { return nil }
        return model.rigidContact
    }

    @MainActor
    static func pickStaticImports(in scene: SceneState, origin: SIMD3<Float>, direction: SIMD3<Float>,
                                  minimum: Float, maximum: Float, visibleIDs: Set<UUID>) -> Hit? {
        guard maximum > minimum else { return nil }
        let candidates = sceneCandidates(in: scene, visibleIDs: visibleIDs, origin: origin, direction: direction,
                                         minimum: minimum, maximum: maximum)
        return nearest(in: candidates, origin: origin, direction: direction,
                       minimumDistance: Double(minimum), maximumDistance: Double(maximum))
    }

    @MainActor
    private static func sceneCandidates(in scene: SceneState, visibleIDs: Set<UUID>?, origin: SIMD3<Float>,
                                        direction: SIMD3<Float>, minimum: Float, maximum: Float) -> [Candidate] {
        let membranes = scene.membraneSurfaces
        let importedMembranes = scene.importedMembraneSurfaces
        return scene.objects.compactMap { object -> Candidate? in
            guard !Task.isCancelled, visibleIDs?.contains(object.id) != false,
                  membranes[object.id] != nil || importedMembranes[object.id] != nil || couldIntersect(object, origin: origin, direction: direction,
                      from: minimum, to: maximum) else { return nil }
            if let frame = importedMembranes[object.id]?.roundPad {
                let surface = PhotoObject(mesh: frame.basis.mesh, position: object.position, size: .one,
                                          orientation: object.orientation, color: .one)
                return Candidate(objectID: object.id, parts: [surface], refinement: frame)
            }
            guard let (parts, _) = try? PhotoBackground.photoObjects(for: [object], membraneSurfaces: membranes,
                                                                  importedMembranes: importedMembranes) else { return nil }
            let index = minimum >= 0 ? staticIndex(for: object, deformed: importedMembranes[object.id] != nil) : nil
            return Candidate(objectID: object.id, parts: parts, staticIndex: index)
        }
    }

    private static func couldIntersect(_ object: SceneObject, origin: SIMD3<Float>, direction: SIMD3<Float>,
                                       from minimum: Float, to maximum: Float) -> Bool {
        let inverse = object.orientation.inverse
        let origin = inverse.act(origin - object.position)
        let direction = inverse.act(direction)
        // Pad the bounds for rounding in translated and rotated imports.
        let padding = simd_reduce_max(simd_abs(origin)).ulp * 8
        let wall = object.kind.roundOpenBalloon?.dynamicsBounds
        let lower = (wall?.lower ?? -object.size / 2) - padding
        let upper = (wall?.upper ?? object.size / 2) + padding
        var near = minimum
        var far = maximum
        for axis in 0..<3 {
            if direction[axis] == 0 {
                if origin[axis] < lower[axis] || origin[axis] > upper[axis] { return false }
                continue
            }
            let start = (lower[axis] - origin[axis]) / direction[axis]
            let end = (upper[axis] - origin[axis]) / direction[axis]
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
            if let index = candidate.staticIndex, let placement = candidate.parts.first {
                if let hit = nearestStatic(in: candidate, indexedBy: index, placement: placement,
                                           origin: origin, direction: direction, minimum: minimumDistance, maximum: bestDistance) {
                    result = hit.0
                    bestDistance = hit.1
                }
                continue
            }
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
                        if let material = part.material {
                            let winding = simd_dot(simd_cross(b - a, c - a), localDirection)
                            guard material.doubleSided || (mesh.reversesWinding ? winding > 0 : winding < 0) else { continue }
                            let attributes = PhotoMaterial.Attributes(mesh: mesh, indices: [UInt32(aIndex), UInt32(bIndex), UInt32(cIndex)],
                                                                     weights: SIMD3<Float>(hit.barycentric))
                            guard let sample = material.sample(attributes: attributes, illumination: 1, brightness: 1),
                                  sample.w.isFinite, sample.w > 0 else { continue }
                        }
                        let source: (Int, SIMD3<Int>, SIMD3<Double>)
                        if let refinement = candidate.refinement {
                            guard let bound = refinement.basis.materialSample(face: face / 3, barycentric: hit.barycentric)
                            else { continue }
                            source = bound
                        } else {
                            source = (face / 3, [aIndex,bIndex,cIndex], hit.barycentric)
                        }
                        bestDistance = hit.distance
                        result = Hit(objectID: candidate.objectID, point: origin + Float(hit.distance) * direction,
                            triangle: .init(sourceFace: source.0, corners: source.1,
                                            barycentric: source.2, partIndex: partIndex))
                    }
                }
            }
        }
        return result
    }

    private static func nearestStatic(in candidate: Candidate, indexedBy index: ImportedRigidContact,
                                      placement: PhotoObject, origin: SIMD3<Float>, direction: SIMD3<Float>,
                                      minimum: Double, maximum: Double) -> (Hit, Double)? {
        let inverse = placement.orientation.inverse
        let localOrigin = SIMD3<Double>(inverse.act(origin - placement.position))
        let localDirection = SIMD3<Double>(inverse.act(direction))
        var faceEnd = 0
        let partEnds = candidate.parts.map { part in
            faceEnd += part.mesh.indices.count / 3
            return faceEnd
        }
        var nearest: (hit: Hit, distance: Double, ordinal: Int)?
        index.visitSourceFaces(from: localOrigin, along: localDirection, before: maximum) { ordinal in
            guard let partIndex = partEnds.firstIndex(where: { ordinal < $0 }) else { return }
            let sourceFace = ordinal - (partIndex > 0 ? partEnds[partIndex - 1] : 0)
            let mesh = candidate.parts[partIndex].mesh
            let face = sourceFace * 3
            let corners = SIMD3(Int(mesh.indices[face]), Int(mesh.indices[face + 1]), Int(mesh.indices[face + 2]))
            // Use original corners for both the test and the returned barycentrics.
            let a = SIMD3<Double>(mesh.positions[corners.x])
            let b = SIMD3<Double>(mesh.positions[corners.y])
            let c = SIMD3<Double>(mesh.positions[corners.z])
            guard let hit = intersection(origin: localOrigin, direction: localDirection, a: a, b: b, c: c),
                  hit.distance >= minimum, hit.distance < maximum else { return }
            if let nearest, hit.distance > nearest.distance ||
                (hit.distance == nearest.distance && ordinal >= nearest.ordinal) { return }
            nearest = (Hit(objectID: candidate.objectID, point: origin + Float(hit.distance) * direction,
                           triangle: .init(sourceFace: sourceFace, corners: corners, barycentric: hit.barycentric,
                                           partIndex: partIndex)), hit.distance, ordinal)
        }
        return nearest.map { ($0.hit, $0.distance) }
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
