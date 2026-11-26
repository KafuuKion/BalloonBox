import Foundation
import simd

/// Independent closed-volume reintegration for the original Donut P r866.
/// It clips the measured inner wall at the authored mouth, adds the original
/// hidden cap, then integrates each sparse deformation against that same cap.
struct DonutOpposedVolumeAudit: Sendable {
    struct Measurement: Encodable, Sendable {
        let volume: Double
        let coordinateAndSummationBound: Double
        let movedMouthVertices: Int
    }

    private typealias Point = SIMD3<Double>
    private typealias Face = SIMD3<Int>
    private enum Ref: Sendable {
        case source(Int)
        case cut(Int)
        case cap
    }
    private struct Cut: Sendable { let lower: Int; let upper: Int; let fraction: Double }
    private struct Triangle: Sendable { let a: Ref; let b: Ref; let c: Ref }

    private static let mouthY = -0.039533623414583205
    private static let expectedVolume = 0.000045573562691
    private let source: [Point]
    private let faces: [Triangle]
    private let cuts: [Cut]
    var triangleCount: Int { faces.count }
    var cutVertexCount: Int { cuts.count }

    init?(mesh: PhotoMesh) {
        guard mesh.positions.count == 455_618, mesh.indices.count == 911_240 * 3,
              !mesh.reversesWinding else { return nil }
        source = mesh.positions.map { Point($0) }
        let indices = mesh.indices
        var original: [Face] = []
        original.reserveCapacity(indices.count / 3)
        for offset in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[offset])
            let b = Int(indices[offset + 1])
            let c = Int(indices[offset + 2])
            original.append(Face(a, b, c))
        }
        let above = source.map { $0.y > Self.mouthY }
        var parent = Array(0..<source.count)
        var size = Array(repeating: 1, count: source.count)
        func root(_ value: Int) -> Int {
            var x = value
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        func connect(_ lhs: Int, _ rhs: Int) {
            let a = root(lhs), b = root(rhs)
            guard a != b else { return }
            if size[a] < size[b] { parent[a] = b; size[b] += size[a] }
            else { parent[b] = a; size[a] += size[b] }
        }
        for face in original {
            let v = [face.x, face.y, face.z]
            for i in 0..<3 where above[v[i]] && above[v[(i + 1) % 3]] { connect(v[i], v[(i + 1) % 3]) }
        }
        func firstUpper(_ face: Face) -> Int? {
            above[face.x] ? face.x : (above[face.y] ? face.y : (above[face.z] ? face.z : nil))
        }
        guard let inside = firstUpper(original[899989]), let inside2 = firstUpper(original[650460]),
              let outside = firstUpper(original[649947]) else { return nil }
        let innerRoot = root(inside), outerRoot = root(outside)
        guard innerRoot == root(inside2), innerRoot != outerRoot else { return nil }

        var cuts: [Cut] = []
        var cutMap: [SIMD2<Int>: Int] = [:]
        var triangles: [Triangle] = []
        var capEdges: [(Ref, Ref)] = []
        for face in original {
            guard let upper = firstUpper(face), root(upper) == innerRoot else { continue }
            let v = [face.x, face.y, face.z]
            var polygon: [Ref] = []
            for i in 0..<3 {
                let first = v[i], next = v[(i + 1) % 3]
                if above[first] { polygon.append(.source(first)) }
                guard above[first] != above[next] else { continue }
                let lower = above[first] ? next : first
                let high = above[first] ? first : next
                let key = SIMD2(lower, high)
                let index: Int
                if let found = cutMap[key] { index = found }
                else {
                    let fraction = (Self.mouthY - source[lower].y) / (source[high].y - source[lower].y)
                    index = cuts.count; cuts.append(Cut(lower: lower, upper: high, fraction: fraction)); cutMap[key] = index
                }
                polygon.append(.cut(index))
            }
            guard polygon.count == 3 || polygon.count == 4 else { return nil }
            for i in 1..<(polygon.count - 1) { triangles.append(Triangle(a: polygon[0], b: polygon[i], c: polygon[i + 1])) }
            if let edge = polygon.indices.first(where: {
                if case .cut = polygon[$0], case .cut = polygon[($0 + 1) % polygon.count] { return true }
                return false
            }) {
                capEdges.append((polygon[(edge + 1) % polygon.count], polygon[edge]))
            }
        }
        guard cuts.count == 512, capEdges.count == 512 else { return nil }
        let cap = Ref.cap
        for edge in capEdges { triangles.append(Triangle(a: edge.0, b: edge.1, c: cap)) }
        guard triangles.count == 427_006 else { return nil }
        self.faces = triangles
        self.cuts = cuts
        guard abs(measure([]).volume - Self.expectedVolume) < 1e-10 else { return nil }
    }

    func measure(_ surfaces: [ImportedMembraneSurface]) -> Measurement {
        var points = source
        var error = [Double](repeating: 0, count: source.count)
        for surface in surfaces {
            for edit in surface.edits {
                let p = edit.position
                points[edit.index] = Point(p)
                let halfULP = 0.5 * Point(Double(p.x.ulp), Double(p.y.ulp), Double(p.z.ulp))
                error[edit.index] = simd_length(halfULP)
            }
        }
        let cutPoints = cuts.map { cut in
            points[cut.lower] + cut.fraction * (points[cut.upper] - points[cut.lower])
        }
        let cutErrors = cuts.map { cut in
            (1 - cut.fraction) * error[cut.lower] + cut.fraction * error[cut.upper]
        }
        let capPoint = cutPoints.reduce(Point.zero, +) / Double(cutPoints.count)
        let capError = cutErrors.reduce(0, +) / Double(cutErrors.count)
        func vertex(_ ref: Ref) -> (Point, Double) {
            switch ref {
            case .source(let i): (points[i], error[i])
            case .cut(let i): (cutPoints[i], cutErrors[i])
            case .cap: (capPoint, capError)
            }
        }
        var volume = 0.0
        var absoluteScale = 0.0
        var absoluteDeterminants = 0.0
        var coordinateBound = 0.0
        for face in faces {
            let (a, da) = vertex(face.a)
            let (b, db) = vertex(face.b)
            let (c, dc) = vertex(face.c)
            let bc = simd_cross(b, c)
            let determinant = simd_dot(a, bc)
            volume -= determinant
            absoluteDeterminants += abs(determinant)
            absoluteScale += simd_length(a) * simd_length(b) * simd_length(c)
            if da != 0 || db != 0 || dc != 0 {
                coordinateBound += da * simd_length(bc) + db * simd_length(simd_cross(c, a)) +
                    dc * simd_length(simd_cross(a, b)) + da * db * simd_length(c) +
                    db * dc * simd_length(a) + dc * da * simd_length(b) + da * db * dc
            }
        }
        // Each determinant has fewer than 32 floating-point operations.
        let summationBound = (Double(faces.count) * absoluteDeterminants + 32 * absoluteScale) * Double.ulpOfOne
        return Measurement(volume: volume / 6,
                           coordinateAndSummationBound: (coordinateBound + summationBound) / 6,
                           movedMouthVertices: Set(cuts.flatMap { [$0.lower, $0.upper] }).filter { points[$0] != source[$0] }.count)
    }
}
