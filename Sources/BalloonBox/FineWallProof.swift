enum FineWallDecision: Equatable {
    /// Every box excludes new contact, except for a stationary starting
    /// intersection or the indexed simplex shared by its two faces.
    case proven
    case newCrossing
    case unproven
    case unsupported
    case cancelled
}

enum FineWallProof {
    private struct ObservedCrossing: Error {}

    /// The caller constructs conservative boxes covering the whole motion,
    /// and binds start, samples (including the destination), and topology
    /// to that same motion. Samples can certify an observed crossing. They
    /// cannot discharge a continuous obligation or supply reusable verdicts.
    static func check(faces: [IndexedFace], affected: [Bool], boxes: [SweptBoxQuery],
                      start: [SIMD3<Float>], samples: [[SIMD3<Float>]],
                      cancelled: () -> Bool = { false }) -> FineWallDecision {
        if cancelled() { return .cancelled }
        guard !samples.isEmpty else { return .unsupported }
        do {
            let index = try FineWallIndex(faces: faces, affected: affected, queries: boxes,
                                          observed: [start] + samples, cancelled: cancelled)
            var unproven = false
            var sampled = Set<FacePair>()
            for ordinal in boxes.indices {
                let q = boxes[ordinal]
                func readFace(_ face: IndexedFace) -> StrictFloatWitnessFace {
                    func vertex(_ id: UInt32) -> StrictFloatWitnessVertex {
                        StrictFloatWitnessVertex(id: id, centre: q.centres[Int(id)], radius: q.radii[Int(id)])
                    }
                    let v = face.vertices
                    return StrictFloatWitnessFace(vertex(v.x), vertex(v.y), vertex(v.z))
                }

                let result = try index.query(ordinal, recording: false, cancelled: cancelled) { pair in
                    if cancelled() { throw WitnessError.cancelled }
                    let lhs = faces[pair.a], rhs = faces[pair.b]
                    let a = lhs.vertices, b = rhs.vertices
                    let vertices = [a.x, a.y, a.z, b.x, b.y, b.z].map(Int.init)
                    let stationary = vertices.allSatisfy { q.radii[$0] == .zero }
                    if stationary {
                        if vertices.allSatisfy({ q.centres[$0] == start[$0] }) { return }
                        if FineWallExactGeometry.contact(lhs, rhs, at: q.centres) == .separated { return }
                    } else if FineWallExactGeometry.separates(readFace(lhs), readFace(rhs)) {
                        return
                    }

                    if sampled.insert(pair).inserted {
                        let baseline = FineWallExactGeometry.contact(lhs, rhs, at: start)
                        if baseline == .separated || baseline == .touching {
                            for sample in samples {
                                if cancelled() { throw WitnessError.cancelled }
                                if FineWallExactGeometry.contact(lhs, rhs, at: sample) == .crossing {
                                    throw ObservedCrossing()
                                }
                            }
                        }
                    }
                    unproven = true
                }
                for i in result.affectedAreaDeferred {
                    if cancelled() { return .cancelled }
                    if !FineWallExactGeometry.area(readFace(faces[i])) { unproven = true }
                }
            }
            if cancelled() { return .cancelled }
            return unproven ? .unproven : .proven
        } catch is ObservedCrossing {
            // A deadline racing the completed predicate must preserve the
            // confirmed crossing. Callers still check request cancellation.
            return .newCrossing
        } catch WitnessError.cancelled {
            return .cancelled
        } catch {
            return cancelled() ? .cancelled : .unsupported
        }
    }
}
