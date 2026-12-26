import Foundation
import simd

/// A sustained traction on the outer latex. The picked triangle and weights follow the same material as gas changes.
struct OpenBalloonSurfaceForce: Codable, Equatable, Sendable {
    struct Anchor: Codable, Equatable, Sendable {
        let face: Int
        let corners: SIMD3<Int>
        let barycentric: SIMD3<Double>

        var isValid: Bool {
            face >= 0 && min(corners.x, corners.y, corners.z) >= 0
                && simd_reduce_min(barycentric) >= -1e-9 && simd_reduce_max(barycentric) <= 1 + 1e-9
                && abs((barycentric.x + barycentric.y + barycentric.z) - 1) < 1e-8
        }

        func matches(_ mesh: PhotoMesh) -> Bool {
            guard isValid, face < mesh.indices.count / 3, max(corners.x, corners.y, corners.z) < mesh.positions.count,
                  mesh.latexFaces?.role(at: face) == .body else { return false }
            // The Round winding can flip on an endpoint. The weights are stored against vertex IDs.
            let index = face * 3
            return [mesh.indices[index], mesh.indices[index + 1], mesh.indices[index + 2]].sorted()
                == [UInt32(corners.x), UInt32(corners.y), UInt32(corners.z)].sorted()
        }

        func frame(in mesh: PhotoMesh) -> ImportedSurfaceForce.AnchorFrame? {
            guard matches(mesh), let normals = mesh.normals else { return nil }
            func interpolate(_ values: [SIMD3<Float>]) -> SIMD3<Double> {
                let a = barycentric.x * SIMD3<Double>(values[corners.x])
                let b = barycentric.y * SIMD3<Double>(values[corners.y])
                let c = barycentric.z * SIMD3<Double>(values[corners.z])
                return a + b + c
            }
            guard let outward = ImportedSurfaceForce.Control.unit(interpolate(normals)) else { return nil }
            return .init(localPointMetres: interpolate(mesh.positions), localInward: -outward)
        }
    }

    let anchor: Anchor
    let footprint: ImportedSurfaceForce.Footprint
    let localDirection: SIMD3<Double>
    let load: ImportedSurfaceForce.Load

    var isValid: Bool {
        anchor.isValid && footprint.halfSpan != nil && !load.isRoundResponse
            && ImportedSurfaceForce.Control.validLoadAndDirection(load, localDirection)
    }

    /// A distinct suffix in the dent request key. Nil and active loads have different lengths.
    var requestKey: [Double] {
        let p = anchor.barycentric
        let c = anchor.corners
        let d = localDirection
        let units: Double
        if case .totalNewtons = load { units = 1 } else { units = 2 }
        return [Double(anchor.face), Double(c.x), Double(c.y), Double(c.z), p.x, p.y, p.z,
                d.x, d.y, d.z, units, load.value, footprint.shape == .ellipse ? 1 : 2,
                footprint.projectedSquareMetres, footprint.aspectRatio, footprint.azimuthRadians]
    }

    struct Patch {
        /// Integrated linear shape functions on the clipped display faces, in square metres.
        let vertexAreas: [Int: Double]
        let area: Double
    }

    struct Resultant: Sendable {
        let localPoint: SIMD3<Double>
        let localNewtons: SIMD3<Double>
    }

    /// Outer faces incident to each display vertex, in source order. Only
    /// topology is shared between steps. Clipping, normals and weights use
    /// the current deformation, including when the footprint moves.
    struct Incidence {
        private var indices: [UInt32] = []
        private var starts: [Int] = []
        private var faces: [Int] = []

        mutating func prepare(_ mesh: PhotoMesh, count: Int, stopped: () -> Bool) -> Bool {
            if starts.count == mesh.positions.count + 1, faces.count == count * 3,
               indices == mesh.indices { return true }
            var offsets = [Int](repeating: 0, count: mesh.positions.count + 1)
            for i in 0..<(count * 3) {
                if i.isMultiple(of: 1024), stopped() { return false }
                offsets[Int(mesh.indices[i]) + 1] += 1
            }
            for i in 1..<offsets.count { offsets[i] += offsets[i - 1] }
            var next = offsets
            var neighbors = [Int](repeating: 0, count: count * 3)
            for i in neighbors.indices {
                if i.isMultiple(of: 1024), stopped() { return false }
                let vertex = Int(mesh.indices[i])
                neighbors[next[vertex]] = i / 3
                next[vertex] += 1
            }
            starts = offsets
            faces = neighbors
            indices = mesh.indices
            return true
        }

        subscript(_ vertex: Int) -> ArraySlice<Int> {
            faces[starts[vertex]..<starts[vertex + 1]]
        }
    }

    func patch(in mesh: PhotoMesh, stopped: () -> Bool) -> Patch? {
        var incidence = Incidence()
        return patch(in: mesh, incidence: &incidence, stopped: stopped)
    }

    /// Clip the visible side of the connected latex to the brush in its tangent plane. Integrating the
    /// shape functions over clipped triangles keeps small footprints meaningful even inside a single face.
    func patch(in mesh: PhotoMesh, incidence: inout Incidence, stopped: () -> Bool) -> Patch? {
        guard let frame = anchor.frame(in: mesh), let half = footprint.halfSpan else { return nil }
        let normal = -frame.localInward
        let tangent = simd_normalize(simd_cross(abs(normal.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0), normal))
        let bitangent = simd_cross(normal, tangent)
        let cosine = cos(footprint.azimuthRadians), sine = sin(footprint.azimuthRadians)
        let u = cosine * tangent + sine * bitangent, v = -sine * tangent + cosine * bitangent
        let depth = 2 * max(half.x, half.y)
        let boundaryCount = footprint.shape == .ellipse ? 24 : 4
        let boundary: [SIMD2<Double>] = footprint.shape == .ellipse
            ? (0..<boundaryCount).map {
                let angle = 2 * Double.pi * Double($0) / Double(boundaryCount)
                return SIMD2(cos(angle), sin(angle))
            }
            : [[-1, -1], [1, -1], [1, 1], [-1, 1]]

        struct Vertex {
            let xy: SIMD2<Double>
            let z: Double
            let weights: SIMD3<Double>
        }
        struct Face {
            let corners: SIMD3<Int>
            let integrals: SIMD3<Double>
        }
        func point(_ index: Int, weights: SIMD3<Double>) -> Vertex {
            let offset = SIMD3<Double>(mesh.positions[index]) - frame.localPointMetres
            return .init(xy: [simd_dot(offset, u) / half.x, simd_dot(offset, v) / half.y],
                         z: simd_dot(offset, normal), weights: weights)
        }
        func clip(_ polygon: [Vertex], distance: (Vertex) -> Double) -> [Vertex] {
            guard var previous = polygon.last else { return [] }
            var out: [Vertex] = []
            var previousDistance = distance(previous)
            for current in polygon {
                let d = distance(current)
                if (previousDistance >= 0) != (d >= 0) {
                    let t = previousDistance / (previousDistance - d)
                    out.append(.init(xy: previous.xy + t * (current.xy - previous.xy),
                                     z: previous.z + t * (current.z - previous.z),
                                     weights: previous.weights + t * (current.weights - previous.weights)))
                }
                if d >= 0 { out.append(current) }
                previous = current
                previousDistance = d
            }
            return out
        }
        func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }
        let count = mesh.latexFaces?.innerWall.lowerBound ?? 0
        guard anchor.face < count, incidence.prepare(mesh, count: count, stopped: stopped) else { return nil }
        func clipped(_ face: Int) -> Face? {
            guard mesh.latexFaces?.role(at: face) == .body else { return nil }
            let index = 3 * face
            let corners = SIMD3(Int(mesh.indices[index]), Int(mesh.indices[index + 1]), Int(mesh.indices[index + 2]))
            let a = point(corners.x, weights: [1, 0, 0])
            let b = point(corners.y, weights: [0, 1, 0])
            let c = point(corners.z, weights: [0, 0, 1])
            let lower = simd_min(a.xy, simd_min(b.xy, c.xy)), upper = simd_max(a.xy, simd_max(b.xy, c.xy))
            guard simd_reduce_max(lower) < 1, simd_reduce_min(upper) > -1,
                  min(a.z, b.z, c.z) <= depth, max(a.z, b.z, c.z) >= -depth else { return nil }
            if let normals = mesh.normals, face != anchor.face,
               simd_dot(SIMD3<Double>(normals[corners.x] + normals[corners.y] + normals[corners.z]), normal) <= 0 { return nil }
            var polygon = clip([a, b, c]) { depth - $0.z }
            polygon = clip(polygon) { depth + $0.z }
            for i in boundary.indices {
                let start = boundary[i], edge = boundary[(i + 1) % boundaryCount] - start
                polygon = clip(polygon) { cross(edge, $0.xy - start) }
                if polygon.count < 3 { break }
            }
            guard let first = polygon.first, polygon.count >= 3 else { return nil }
            var integral = SIMD3<Double>.zero
            for i in 1..<(polygon.count - 1) {
                let b = polygon[i], c = polygon[i + 1]
                let area = abs(cross(b.xy - first.xy, c.xy - first.xy)) * half.x * half.y / 2
                integral += (area / 3) * (first.weights + b.weights + c.weights)
            }
            guard simd_reduce_add(integral) > 0 else { return nil }
            return Face(corners: corners, integrals: integral)
        }

        // A disconnected patch could not contribute. Walk outward only
        // through faces with positive clipped area, in the original order.
        var integrated: [Int: Double] = [:]
        var pending = [anchor.face]
        var seen = Set(pending)
        var visitedVertices: Set<Int> = []
        var cursor = 0
        while cursor < pending.count {
            if cursor.isMultiple(of: 256), stopped() { return nil }
            let face = pending[cursor]
            cursor += 1
            guard let entry = clipped(face) else { continue }
            for i in 0..<3 {
                let corner = entry.corners[i]
                integrated[corner, default: 0] += entry.integrals[i]
                guard visitedVertices.insert(corner).inserted else { continue }
                for neighbor in incidence[corner] where seen.insert(neighbor).inserted { pending.append(neighbor) }
            }
        }
        let area = integrated.keys.sorted().reduce(0.0) { $0 + (integrated[$1] ?? 0) }
        guard area.isFinite, area > 0 else { return nil }
        return .init(vertexAreas: integrated, area: area)
    }
}
