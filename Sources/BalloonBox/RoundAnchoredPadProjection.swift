import simd

/// Quasistatic projection for one advancing broad face of a real rectangular
/// pad. The two authored Round wall vertices share one displacement. Project
/// each finite contact correction into the null space of the material pin.
enum RoundAnchoredPadProjection {
    typealias Point = SIMD3<Double>

    enum Outcome {
        case clear
        case compressed(ImportedMembraneSurface, movedPairs: Int)
        case pinInsidePad
        case unresolved
    }

    static func solve(mesh: PhotoMesh, index: ImportedRigidContact, geometry: ImportedSurfaceForce,
                      pin: ImportedSurfaceAnchor.Checkpoint, localTarget: Point,
                      base: ImportedMembraneSurface?, pad: ImportedFinitePadContact,
                      inward: Point) -> Outcome {
        guard pin.isEnabled, pin.isValid, pin.geometry == geometry.geometryIdentity,
              pin.geometry.isRoundNormalAsset, let face = pad.wideFace(alignedWith: inward) else { return .unresolved }
        guard let bounds = index.nodes.first?.bounds else { return .unresolved }
        let scale = max(Float(simd_reduce_max(simd_abs(localTarget))),
                        simd_reduce_max(simd_max(simd_abs(bounds.lower), simd_abs(bounds.upper))))
        let precision = 8 * Double(scale.ulp)
        if pad.containsInterior(localTarget, clearance: precision) { return .pinInsidePad }
        var positions: [Int: SIMD3<Float>] = [:]
        for edit in base?.edits ?? [] { positions[edit.index] = edit.position }
        guard pad.penetrates(index, positions: positions) else { return .clear }

        let initial = positions
        let pinCorners = pin.source.corners
        let pinWeights = pin.source.barycentric
        let pinSquared = simd_length_squared(pinWeights)
        func sample(_ positions: [Int: SIMD3<Float>]) -> Point {
            (0..<3).reduce(.zero) { result, lane in
                let index = pinCorners[lane]
                return result + pinWeights[lane] * Point(positions[index] ?? mesh.positions[index])
            }
        }
        guard simd_distance(sample(initial), localTarget) <= precision else { return .unresolved }

        var offsets: [Int: Point] = [:]
        var touched: Set<Int> = []
        // Share the existing finite pad correction sweep budget. If this
        // projection cannot certify the result, leave the existing pause path.
        for _ in 0..<12 {
            guard let pass = pad.correct(index: index, mesh: mesh, positions: &positions, corrected: &touched,
                                         continuingFace: face, constrainRound: { corners, weights, direction, depth, edits, changed in
                var row: [Int: Double] = [:]
                for lane in 0..<3 where weights[lane] > 0 {
                    guard let outer = RoundNormalBodyPairing.outerVertex(forPaired: corners[lane]) else { return nil }
                    row[outer, default: 0] += weights[lane]
                }
                let shared = (0..<3).reduce(0.0) { $0 + pinWeights[$1] * (row[pinCorners[$1]] ?? 0) }
                if shared != 0 {
                    for lane in 0..<3 { row[pinCorners[lane], default: 0] -= shared * pinWeights[lane] / pinSquared }
                }
                let coefficients = row.sorted { $0.key < $1.key }
                let norm = coefficients.reduce(0.0) { $0 + $1.value * $1.value }
                guard norm > 0 else { return nil }
                var moved = false
                for (outer, weight) in coefficients where weight != 0 {
                    guard let inner = RoundNormalBodyPairing.innerVertex(forOuter: outer) else { return nil }
                    let offset = (offsets[outer] ?? .zero) + (depth * weight / norm) * direction
                    offsets[outer] = offset
                    for id in [outer, inner] {
                        let stored = SIMD3<Float>(Point(initial[id] ?? mesh.positions[id]) + offset)
                        guard stored.indices.allSatisfy({ stored[$0].isFinite }) else { return nil }
                        if stored != (edits[id] ?? mesh.positions[id]) {
                            edits[id] = stored
                            changed.insert(id)
                            moved = true
                        }
                    }
                }
                return moved
            }) else { return .unresolved }
            if !pass.changed { break }
        }
        guard !pad.penetrates(index, positions: positions), simd_distance(sample(positions), localTarget) <= precision,
              let surface = geometry.roundContactSurface(over: base, positions: positions, touched: touched, origin: localTarget),
              surface != base else { return .unresolved }
        return .compressed(surface, movedPairs: offsets.count)
    }
}
