import Foundation
import simd

/// A stable, transient tessellation for the exact Round and one fixed WidePad.
enum RoundPadRefinement {
    static let widePadSHA256 = "580ebb8038613590df4bcbc7324a3144c115505645b75bcedd9bed5113642ce8"
    typealias P = SIMD3<Double>
    struct Face {
        let source: Int
        var vertices: SIMD3<Int>
        let core: Bool
    }
    struct Edge: Hashable {
        let a: Int
        let b: Int
        init(_ a: Int, _ b: Int) { (self.a, self.b) = (min(a,b), max(a,b)) }
    }
    struct WeightedPair {
        let outerID: Int
        let innerID: Int
        let weight: Double
    }
    typealias Edit = ImportedMembraneSurface.VertexEdit

    final class Basis: Sendable {
        let id = UUID()
        let mesh: PhotoMesh
        let collision: ImportedRigidContact
        let sourceMesh: PhotoMesh
        let faceSources: [Int32]
        let triangulatedFaces: [Int]
        let photoRoles: Data?
        let sourcePatch: Set<Int>
        let sourceEdits: [Edit]
        let target: P
        let pinCorners: SIMD3<Int>
        let pinWeights: P
        let pairs: [WeightedPair]
        let side: Double
        let center: SIMD2<Double>
        let faceOffset: Double
        let precision: Double

        fileprivate init(mesh: PhotoMesh, sourceMesh: PhotoMesh, faceSources: [Int32], triangulatedFaces: [Int],
                         sourcePatch: Set<Int>, sourceEdits: [Edit], target: P, pairs: [WeightedPair],
                         side: Double, center: SIMD2<Double>, faceOffset: Double, precision: Double,
                         pinCorners: SIMD3<Int>, pinWeights: P, photoRoles: Data?) {
            self.mesh = mesh
            collision = ImportedRigidContact(meshes: [mesh])
            self.sourceMesh = sourceMesh
            self.faceSources = faceSources
            self.triangulatedFaces = triangulatedFaces
            self.photoRoles = photoRoles
            self.sourcePatch = sourcePatch
            self.sourceEdits = sourceEdits
            self.target = target
            self.pinCorners = pinCorners
            self.pinWeights = pinWeights
            self.pairs = pairs
            self.side = side
            self.center = center
            self.faceOffset = faceOffset
            self.precision = precision
        }

        func matches(origin: P, inward: P) -> Bool {
            SIMD2(origin.x, origin.y) == center && side * inward.z < 0
        }

        /// Keep the frozen local frame and compose only outside authored changes.
        func compose(pressure: [Edit], over edits: [Edit]) -> [Edit] {
            var output = Dictionary(uniqueKeysWithValues: pressure.map { ($0.index,$0) })
            let current = Dictionary(edits.map { ($0.index,$0) }, uniquingKeysWith: { _, last in last })
            for edit in sourceEdits where !sourcePatch.contains(edit.index) && current[edit.index] == nil {
                let i = edit.index
                output[i] = Edit(index: i, position: sourceMesh.positions[i], normal: sourceMesh.normals?[i])
            }
            for edit in current.values where !sourcePatch.contains(edit.index) {
                let i = edit.index
                if edit.position != mesh.positions[i] || edit.normal != mesh.normals?[i] { output[i] = edit }
            }
            return output.values.sorted { $0.index < $1.index }
        }

        func pressure(at origin: P, over edits: [Edit], pad: ImportedFinitePadContact) -> Frame? {
            guard !pad.containsInterior(target, clearance: precision) else { return nil }
            let local = Dictionary(edits.map { ($0.index,$0.position) }, uniquingKeysWith: { _, last in last })
            guard sourcePatch.allSatisfy({ (local[$0] ?? sourceMesh.positions[$0]) == mesh.positions[$0] }) else { return nil }
            let face = origin.z + faceOffset
            var positions: [Int: SIMD3<Float>] = [:]
            for pair in pairs {
                let outer = mesh.positions[pair.outerID], inner = mesh.positions[pair.innerID]
                let depth = max(0, precision + max(side * (Double(outer.z) - face), side * (Double(inner.z) - face)))
                let offset = -side * depth * pair.weight
                guard offset != 0 else { continue }
                positions[pair.outerID] = [outer.x, outer.y, Float(Double(outer.z) + offset)]
                positions[pair.innerID] = [inner.x, inner.y, Float(Double(inner.z) + offset)]
            }
            let sample = (0..<3).reduce(P.zero) {
                let i = pinCorners[$1]
                return $0 + pinWeights[$1] * P(positions[i] ?? mesh.positions[i])
            }
            guard !positions.isEmpty, simd_distance(sample, target) <= 2 * precision else { return nil }

            // Evaluate normals only on vertices whose incident triangles moved.
            var normals: [Int: P] = [:]
            var changedNormals: Set<Int> = []
            for face in triangulatedFaces {
                let i = face * 3
                let a = Int(mesh.indices[i]), b = Int(mesh.indices[i + 1]), c = Int(mesh.indices[i + 2])
                if positions[a] != nil || positions[b] != nil || positions[c] != nil {
                    changedNormals.formUnion([a,b,c])
                }
            }
            for face in triangulatedFaces {
                let i = face * 3
                let a = Int(mesh.indices[i]), b = Int(mesh.indices[i + 1]), c = Int(mesh.indices[i + 2])
                guard changedNormals.contains(a) || changedNormals.contains(b) || changedNormals.contains(c) else { continue }
                let x = P(positions[a] ?? mesh.positions[a]), y = P(positions[b] ?? mesh.positions[b])
                let z = P(positions[c] ?? mesh.positions[c])
                let normal = simd_cross(y-x,z-x)
                guard simd_length_squared(normal) > 0 else { continue }
                for id in [a,b,c] where changedNormals.contains(id) { normals[id, default: .zero] += normal }
            }
            let pressure = changedNormals.union(positions.keys).sorted().map { i in
                let normal = normals[i].flatMap { simd_length_squared($0) > 0 ? SIMD3<Float>(simd_normalize($0)) : nil }
                return Edit(index: i, position: positions[i] ?? mesh.positions[i], normal: normal)
            }
            let frame = Frame(basis: self, pressure: pressure, edits: compose(pressure: pressure, over: edits))
            guard !pad.penetrates(collision, positions: frame.positions) else { return nil }
            return frame
        }

        func materialSample(face: Int, barycentric w: P) -> (Int, SIMD3<Int>, P)? {
            guard faceSources.indices.contains(face) else { return nil }
            let source = Int(faceSources[face])
            let i = source * 3
            let actual = face * 3
            let original = SIMD3(Int(sourceMesh.indices[i]), Int(sourceMesh.indices[i+1]), Int(sourceMesh.indices[i+2]))
            let derived = SIMD3(Int(mesh.indices[actual]), Int(mesh.indices[actual+1]), Int(mesh.indices[actual+2]))
            if original == derived { return (source, original, w) }
            let point = w.x * P(mesh.positions[derived.x]) + w.y * P(mesh.positions[derived.y]) + w.z * P(mesh.positions[derived.z])
            let a = P(mesh.positions[original.x]), b = P(mesh.positions[original.y]), c = P(mesh.positions[original.z])
            guard let weights = RoundPadRefinement.weights(at: point, a,b,c) else { return nil }
            let clamped = simd_max(.zero, weights)
            return (source, original, clamped / (clamped.x + clamped.y + clamped.z))
        }
    }

    struct Frame: Equatable, Sendable {
        let basis: Basis
        let pressure: [Edit]
        let edits: [Edit]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.basis === rhs.basis && lhs.pressure == rhs.pressure && lhs.edits == rhs.edits
        }

        var positions: [Int: SIMD3<Float>] { Dictionary(uniqueKeysWithValues: edits.map { ($0.index,$0.position) }) }

        func composed(over originals: [Edit]) -> Self {
            .init(basis: basis, pressure: pressure, edits: basis.compose(pressure: pressure, over: originals))
        }

        func displayedMesh() -> PhotoMesh {
            ImportedMembraneSurface(anchor: .zero, amplitude: 0, supportRadius: 0, edits: edits).deform(basis.mesh)
        }
    }

    private static func weights(at p: P, _ a: P, _ b: P, _ c: P) -> P? {
        let d = SIMD2(b.x-a.x,b.y-a.y), e = SIMD2(c.x-a.x,c.y-a.y), s = SIMD2(p.x-a.x,p.y-a.y)
        let determinant = d.x * e.y - d.y * e.x
        guard determinant != 0 else { return nil }
        let u = (s.x * e.y - s.y * e.x) / determinant
        let w = (d.x * s.y - d.y * s.x) / determinant
        return P(1-u-w,u,w)
    }

    struct Vertex {
        let outer: P
        let inner: P
    }

    static func prepare(sourceMesh: PhotoMesh, surface: ImportedMembraneSurface?,
                        pin: ImportedSurfaceForce.SourceAnchor, target: P, center: P,
                        padBounds: ImportedRigidContact.Bounds, side: Double, originalRoles: Data?) -> Basis? {
        let carrier = surface?.deform(sourceMesh) ?? sourceMesh
        guard let originalNormals = carrier.normals else { return nil }
        let count = carrier.positions.count
        let pairOffset = RoundNormalBodyPairing.innerOffset
        let half = SIMD2(Double(padBounds.upper.x), Double(padBounds.upper.y))
        guard padBounds.lower.x == -padBounds.upper.x && padBounds.lower.y == -padBounds.upper.y else { return nil }
        let faceOffset = Double(side > 0 ? padBounds.lower.z : padBounds.upper.z)
        let padCenter = SIMD2(center.x, center.y)
        let pinXY = SIMD2(target.x, target.y)
        let precision = 4 * Double(Float(max(abs(target.z), simd_reduce_max(simd_abs(center)))).ulp)
        let outside = simd_abs(pinXY - padCenter) - half
        guard simd_reduce_max(outside) > precision else { return nil }

        func originalCorners(_ face: Int) -> SIMD3<Int> {
            let start = 3 * face
            return SIMD3(Int(carrier.indices[start]), Int(carrier.indices[start + 1]), Int(carrier.indices[start + 2]))
        }
        func overlaps(_ corners: SIMD3<Int>, half: SIMD2<Double>) -> Bool {
            let a = P(carrier.positions[corners.x]), b = P(carrier.positions[corners.y]), c = P(carrier.positions[corners.z])
            let low = simd_min(a, simd_min(b,c)), high = simd_max(a, simd_max(b,c))
            let onSide = side > 0 ? high.z >= 0 : low.z <= 0
            return onSide && low.x <= center.x + half.x && high.x >= center.x - half.x &&
                low.y <= center.y + half.y && high.y >= center.y - half.y
        }
        let countFaces = carrier.indices.count / 3
        var outerFaces: [Face] = []
        var slack = SIMD2<Double>.zero
        let probeRange = half + SIMD2(repeating: simd_reduce_max(outside))
        var supportVertices: Set<Int> = []
        for source in 0..<countFaces {
            if source.isMultiple(of: 4096), Task.isCancelled { return nil }
            let corners = originalCorners(source)
            guard RoundNormalBodyPairing.allowsOuterFace(corners), overlaps(corners, half: probeRange) else { continue }
            outerFaces.append(.init(source: source, vertices: corners, core: true))
            for lane in 0..<3 {
                let vertex = corners[lane]
                supportVertices.insert(vertex)
                let separation = simd_abs(P(carrier.positions[vertex]) - P(carrier.positions[vertex + pairOffset]))
                slack = simd_max(slack, SIMD2(separation.x, separation.y))
            }
        }
        let supportedHalf = half + slack + SIMD2(repeating: precision)
        let range = simd_reduce_max(simd_abs(pinXY - padCenter) - supportedHalf)
        guard range > precision, !outerFaces.isEmpty else { return nil }
        let coreSources = Set(outerFaces.map(\.source))
        for source in 0..<countFaces where !coreSources.contains(source) {
            if source.isMultiple(of: 4096), Task.isCancelled { return nil }
            let corners = originalCorners(source)
            guard RoundNormalBodyPairing.allowsOuterFace(corners),
                  (0..<3).contains(where: { supportVertices.contains(corners[$0]) }) else { continue }
            outerFaces.append(.init(source: source, vertices: corners, core: false))
        }

        var added: [Vertex] = []
        func vertex(_ id: Int) -> Vertex {
            if id >= count { return added[id - count] }
            return Vertex(outer: P(carrier.positions[id]), inner: P(carrier.positions[id + pairOffset]))
        }
        func append(_ value: Vertex) -> Int {
            let id = count + added.count
            added.append(value)
            return id
        }
        func mix(_ from: Vertex, _ to: Vertex, at t: Double) -> Vertex {
            Vertex(outer: from.outer + t * (to.outer - from.outer), inner: from.inner + t * (to.inner - from.inner))
        }
        func edges(_ face: Face) -> [(Int,Int)] {
            let v = face.vertices
            return [(v.x,v.y),(v.y,v.z),(v.z,v.x)]
        }
        for axis in 0..<2 {
            for sign in [-1.0, 1.0] {
                for k in 0...4 {
                    if Task.isCancelled { return nil }
                    let plane = padCenter[axis] + sign * (supportedHalf[axis] + Double(k) * range / 4)
                    var crossings: [Edge:Int] = [:]
                    for face in outerFaces where face.core {
                        for (a,b) in edges(face) {
                            let edge = Edge(a,b)
                            guard crossings[edge] == nil else { continue }
                            let from = vertex(edge.a), to = vertex(edge.b)
                            let l = from.outer[axis] - plane, r = to.outer[axis] - plane
                            guard l * r < 0 else { continue }
                            crossings[edge] = append(mix(from, to, at: l / (l - r)))
                        }
                    }
                    guard !crossings.isEmpty else { continue }
                    var next: [Face] = []
                    for face in outerFaces {
                        let segments = edges(face)
                        guard segments.contains(where: { crossings[Edge($0.0,$0.1)] != nil }) else {
                            next.append(face)
                            continue
                        }
                        if face.core {
                            for side in [-1.0, 1.0] {
                                var polygon: [Int] = []
                                for (a,b) in segments {
                                    if side * (vertex(a).outer[axis] - plane) >= 0 { polygon.append(a) }
                                    if let split = crossings[Edge(a,b)] { polygon.append(split) }
                                }
                                if polygon.count >= 3 {
                                    for i in 1..<(polygon.count-1) {
                                        next.append(.init(source: face.source, vertices: [polygon[0],polygon[i],polygon[i+1]], core: true))
                                    }
                                }
                            }
                        } else {
                            let v = face.vertices
                            let a = vertex(v.x), b = vertex(v.y), c = vertex(v.z)
                            let middle = append(.init(outer: (a.outer + b.outer + c.outer) / 3,
                                                      inner: (a.inner + b.inner + c.inner) / 3))
                            for (i,j) in segments {
                                if let split = crossings[Edge(i,j)] {
                                    next.append(.init(source: face.source, vertices: [i,split,middle], core: false))
                                    next.append(.init(source: face.source, vertices: [split,j,middle], core: false))
                                } else {
                                    next.append(.init(source: face.source, vertices: [i,j,middle], core: false))
                                }
                            }
                        }
                    }
                    outerFaces = next
                }
            }
        }

        var base = carrier.positions
        for pair in added { base.append(SIMD3<Float>(pair.outer)); base.append(SIMD3<Float>(pair.inner)) }
        func actualOuter(_ i: Int) -> Int { i >= count ? count + 2 * (i - count) : i }
        func actualInner(_ i: Int) -> Int { i >= count ? count + 2 * (i - count) + 1 : i + pairOffset }
        var weightedPairs: [WeightedPair] = []
        let patchIDs = Set(outerFaces.flatMap { [$0.vertices.x,$0.vertices.y,$0.vertices.z] })
        for i in patchIDs.sorted() {
            let pair = vertex(i)
            let signed = simd_abs(SIMD2(pair.outer.x,pair.outer.y) - padCenter) - supportedHalf
            let params = simd_clamp(SIMD2(repeating: 1) - signed / range, .zero, SIMD2(repeating: 1))
            let fade = params * params * (SIMD2(repeating: 3) - 2 * params)
            if fade.x * fade.y > 0 {
                weightedPairs.append(.init(outerID: actualOuter(i), innerID: actualInner(i), weight: fade.x * fade.y))
            }
        }

        let replacements = Dictionary(grouping: outerFaces, by: \.source)
        func key(_ corners: SIMD3<Int>) -> SIMD3<Int> {
            let sorted = [corners.x,corners.y,corners.z].sorted()
            return SIMD3(sorted[0],sorted[1],sorted[2])
        }
        let sourceForInner = Dictionary(uniqueKeysWithValues: replacements.keys.map { (key(originalCorners($0)), $0) })
        var verifiedInner: Set<Int> = []
        var refinedIndices: [UInt32] = []
        refinedIndices.reserveCapacity(carrier.indices.count + 6 * added.count)
        var faceSources: [Int32] = []
        faceSources.reserveCapacity(countFaces + 2 * added.count)
        var normalFaces: [Int] = []
        var normals = originalNormals + Array(repeating: SIMD3<Float>.zero, count: added.count * 2)
        func appendFace(_ v: SIMD3<Int>, source: Int, sourceCorners: SIMD3<Int>, affected: Bool) {
            if affected { normalFaces.append(faceSources.count) }
            faceSources.append(Int32(source))
            refinedIndices += [UInt32(v.x), UInt32(v.y), UInt32(v.z)]
            for lane in 0..<3 where v[lane] >= count && normals[v[lane]] == .zero {
                // Both sides use outer tangential coordinates to recover the
                // underlying interpolation, including the physical inner-wall offset.
                func outer(_ id: Int) -> P {
                    if id >= count { return added[(id-count)/2].outer }
                    return P(base[RoundNormalBodyPairing.outerVertex(forPaired: id) ?? id])
                }
                if let w = weights(at: outer(v[lane]), outer(sourceCorners.x), outer(sourceCorners.y), outer(sourceCorners.z)) {
                    let normal = w.x * P(originalNormals[sourceCorners.x]) + w.y * P(originalNormals[sourceCorners.y]) +
                        w.z * P(originalNormals[sourceCorners.z])
                    if simd_length_squared(normal) > 0 { normals[v[lane]] = SIMD3<Float>(simd_normalize(normal)) }
                }
            }
        }
        for source in 0..<countFaces {
            if source.isMultiple(of: 4096), Task.isCancelled { return nil }
            if let replacement = replacements[source] {
                for face in replacement {
                    let v = face.vertices
                    appendFace([actualOuter(v.x),actualOuter(v.y),actualOuter(v.z)],
                               source: source, sourceCorners: originalCorners(source), affected: true)
                }
                continue
            }
            let v = originalCorners(source)
            if min(v.x,v.y,v.z) >= pairOffset, let original = sourceForInner[key(v &- SIMD3(repeating: pairOffset))],
               let replacement = replacements[original] {
                let outer = originalCorners(original) &+ SIMD3(repeating: pairOffset)
                guard v == SIMD3(outer.x,outer.z,outer.y) || v == SIMD3(outer.z,outer.y,outer.x) || v == SIMD3(outer.y,outer.x,outer.z),
                      verifiedInner.insert(original).inserted else { return nil }
                for face in replacement {
                    let v = face.vertices
                    appendFace([actualInner(v.x),actualInner(v.z),actualInner(v.y)],
                               source: source, sourceCorners: originalCorners(source), affected: true)
                }
            } else {
                faceSources.append(Int32(source))
                refinedIndices += [UInt32(v.x),UInt32(v.y),UInt32(v.z)]
            }
        }
        guard !Task.isCancelled, verifiedInner.count == replacements.count,
              replacements[pin.sourceFace] != nil, !weightedPairs.isEmpty,
              normals[count...].allSatisfy({ $0 != .zero }) else { return nil }
        guard let binding = replacements[pin.sourceFace]?.compactMap({ face -> (SIMD3<Int>, P)? in
            let v = face.vertices
            let ids = SIMD3(actualOuter(v.x),actualOuter(v.y),actualOuter(v.z))
            guard let w = weights(at: target, P(base[ids.x]), P(base[ids.y]), P(base[ids.z])),
                  simd_reduce_min(w) >= -Double.ulpOfOne.squareRoot() else { return nil }
            return (ids,w)
        }).first, !Task.isCancelled else { return nil }
        let sourcePatch = Set(patchIDs.filter { $0 < count }.flatMap { [$0,$0+pairOffset] })
        let mesh = PhotoMesh(positions: base, indices: refinedIndices, normals: normals)
        let roles = originalRoles.flatMap { source in
            source.count == countFaces ? Data(faceSources.map { source[Int($0)] }) : nil
        }
        return Basis(mesh: mesh, sourceMesh: sourceMesh, faceSources: faceSources, triangulatedFaces: normalFaces,
                     sourcePatch: sourcePatch, sourceEdits: surface?.edits ?? [], target: target, pairs: weightedPairs,
                     side: side, center: padCenter, faceOffset: faceOffset, precision: precision,
                     pinCorners: binding.0, pinWeights: binding.1, photoRoles: roles)
    }
}
