import CryptoKit
import Foundation
import simd

// Numerical interior of the one verified Donut P r866 source. Only the
// measuring surface is closed. The source's open mouth remains renderable.
final class DonutAirChamber: Sendable {
    private typealias Point = SIMD3<Double>
    private typealias Triangle = SIMD3<Int>

    static let expansionAxis = SIMD3<Double>(-1, 0, 0)
    static let expansionRadius = 0.014
    static let expansionAmplitudeLimit = expansionRadius / 2
    private static let mouthY = -0.039533623414583205
    private static let insideFace = 899989
    private static let corroboratingInsideFace = 650460
    private static let outsideFace = 649947
    private static let verifiedTriangleHash = "5ebcda4c748e4d802ca9ea8179c47dd6ca6c83d2633f8db0c89d9ccc2e6c069c"

    struct LocalField {
        let axis: SIMD3<Double>
        let amplitudes: [(index: Int, amplitude: Double)]
    }

    private struct CutVertex {
        let lower: Int
        let upper: Int
        let fraction: Double
    }

    private struct VolumeGradient {
        var rest: Point = .zero
        var expansion: Point = .zero

        mutating func add(_ other: Self, factor: Double = 1) {
            rest += factor * other.rest
            expansion += factor * other.expansion
        }
    }

    private struct Components {
        private var parents: [Int]
        private var sizes: [Int]

        init(count: Int) {
            parents = Array(0..<count)
            sizes = Array(repeating: 1, count: count)
        }

        mutating func root(of index: Int) -> Int {
            var vertex = index
            while parents[vertex] != vertex {
                parents[vertex] = parents[parents[vertex]]
                vertex = parents[vertex]
            }
            return vertex
        }

        mutating func connect(_ a: Int, _ b: Int) {
            let first = root(of: a)
            let second = root(of: b)
            guard first != second else { return }
            if sizes[first] < sizes[second] {
                parents[first] = second
                sizes[second] += sizes[first]
            } else {
                parents[second] = first
                sizes[first] += sizes[second]
            }
        }
    }

    private let positions: [SIMD3<Float>]
    let expansionCenter: SIMD3<Double>
    let patchRadius: Double
    var amplitudeLimit: Double { patchRadius / 2 }
    private let gradients: [VolumeGradient]
    private let sourceIndices: [UInt32]
    private let innerFaceIndices: [Int32]
    private let outerFaceOrdinals: [Int32]
    var pairedWallSourceFaces: ([Int32],[Int32]) { (innerFaceIndices,outerFaceOrdinals) }
    private let maximumInnerFaceSpanSquared: Double
    private let capSourceIndices: Set<Int>
    let activeExpansionIndices: [Int]
    let referenceVolume: Double
    let referenceExpansionDerivative: Double
    private let measurementTriangles: [Triangle]
    private let measurementCuts: [CutVertex]
    private let measurementExpansion: [Point]
    private let restMeasurementClosure: [Point]
    private let restMeasurementTerms: [SIMD2<Double>]

    init?(mesh: PhotoMesh, collectPairedSource: Bool = false, scale: Double = 1) {
        guard mesh.positions.count == 455_618, mesh.indices.count == 911_240 * 3, !mesh.reversesWinding else {
            return nil
        }
        var hasher = SHA256()
        mesh.indices.withUnsafeBytes { hasher.update(bufferPointer: $0) }
        let signature = hasher.finalize()
        guard signature.map({ String(format: "%02x", $0) }).joined() == Self.verifiedTriangleHash else { return nil }

        var points = mesh.positions.map { Point($0) }
        let sourceCount = points.count
        guard let leftmost = points.min(by: { $0.x < $1.x }) else { return nil }
        let mouthY = Self.mouthY * scale
        let above = points.map { $0.y > mouthY }
        let patchRadius = Self.expansionRadius * scale

        func face(_ ordinal: Int) -> Triangle {
            let offset = ordinal * 3
            return Triangle(Int(mesh.indices[offset]), Int(mesh.indices[offset + 1]), Int(mesh.indices[offset + 2]))
        }

        // An upper vertex joins every face in its original manifold star
        // through edges retained by the cut. Connecting upper vertices on
        // each face labels the two wall components without joining the lip below.
        let faceCount = mesh.indices.count / 3
        var components = Components(count: sourceCount)
        for ordinal in 0..<faceCount {
            let corners = face(ordinal)
            for corner in 0..<3 {
                let first = corners[corner]
                let next = corners[(corner + 1) % 3]
                if above[first] && above[next] {
                    components.connect(first, next)
                }
            }
        }
        func firstUpper(on corners: Triangle) -> Int? {
            if above[corners.x] { return corners.x }
            if above[corners.y] { return corners.y }
            return above[corners.z] ? corners.z : nil
        }
        guard let inside = firstUpper(on: face(Self.insideFace)),
              let insideAgain = firstUpper(on: face(Self.corroboratingInsideFace)),
              let outside = firstUpper(on: face(Self.outsideFace)) else { return nil }
        let innerRoot = components.root(of: inside)
        let outerRoot = components.root(of: outside)
        guard innerRoot != outerRoot, innerRoot == components.root(of: insideAgain) else { return nil }

        var triangles: [Triangle] = []
        triangles.reserveCapacity(427_006)
        var crossings: [SIMD2<Int>: Int] = [:]
        var cutVertices: [CutVertex] = []
        var capEdges: [(first: Int, next: Int)] = []
        var innerFaceIndices: [Int32] = []
        innerFaceIndices.reserveCapacity(426_238)
        var maximumInnerFaceSpanSquared = 0.0
        var outerFaces = 0
        var outerFaceOrdinals: [Int32] = []
        for ordinal in 0..<faceCount {
            let corners = face(ordinal)
            guard let upper = firstUpper(on: corners) else { continue }
            let root = components.root(of: upper)
            if root == outerRoot {
                outerFaces += 1
                if collectPairedSource { outerFaceOrdinals.append(Int32(ordinal)) }
                continue
            }
            guard root == innerRoot else { return nil }
            innerFaceIndices.append(Int32(ordinal))
            maximumInnerFaceSpanSquared = max(maximumInnerFaceSpanSquared,
                simd_length_squared(points[corners.x] - points[corners.y]),
                simd_length_squared(points[corners.y] - points[corners.z]),
                simd_length_squared(points[corners.z] - points[corners.x]))
            if above[corners.x] && above[corners.y] && above[corners.z] {
                triangles.append(corners)
                continue
            }

            var polygon: [Int] = []
            for corner in 0..<3 {
                let first = corners[corner]
                let next = corners[(corner + 1) % 3]
                if above[first] { polygon.append(first) }
                guard above[first] != above[next] else { continue }
                let lower = above[first] ? next : first
                let upper = above[first] ? first : next
                let key = SIMD2<Int>(lower, upper)
                if let crossing = crossings[key] {
                    polygon.append(crossing)
                } else {
                    let crossing = points.count
                    let fraction = (mouthY - points[lower].y) / (points[upper].y - points[lower].y)
                    var point = points[lower] + fraction * (points[upper] - points[lower])
                    point.y = mouthY
                    points.append(point)
                    crossings[key] = crossing
                    cutVertices.append(CutVertex(lower: lower, upper: upper, fraction: fraction))
                    polygon.append(crossing)
                }
            }
            guard polygon.count == 3 || polygon.count == 4 else { return nil }
            for corner in 1..<(polygon.count - 1) {
                triangles.append(Triangle(polygon[0], polygon[corner], polygon[corner + 1]))
            }
            guard let cutEdge = polygon.indices.first(where: {
                polygon[$0] >= sourceCount && polygon[($0 + 1) % polygon.count] >= sourceCount
            }) else { return nil }
            // Reverse the inner wall's boundary edge for an inward-wound cap.
            capEdges.append((polygon[(cutEdge + 1) % polygon.count], polygon[cutEdge]))
        }

        guard innerFaceIndices.count == 426_238, outerFaces == 426_122, cutVertices.count == 512, capEdges.count == 512,
              Self.formsSingleLoop(capEdges) else { return nil }
        let capIndex = points.count
        let capCenter = points[sourceCount...].reduce(Point.zero, +) / Double(cutVertices.count)
        points.append(capCenter)
        for (first, next) in capEdges {
            guard simd_cross(points[first] - capCenter, points[next] - capCenter).y > 0 else { return nil }
            triangles.append(Triangle(first, next, capIndex))
        }
        guard triangles.count == 427_006 else { return nil }

        let samples = mesh.positions.map { Self.expansion(at: Point($0), center: leftmost, radius: patchRadius).weight }
        let active = samples.indices.filter { samples[$0] > 0 }
        guard !active.isEmpty else { return nil }
        var expansion = samples.map { $0 * Self.expansionAxis }
        // This prototype's opposite-side mode leaves the mouth untouched.
        guard cutVertices.allSatisfy({ samples[$0.lower] == 0 && samples[$0.upper] == 0 }) else { return nil }
        expansion.append(contentsOf: repeatElement(.zero, count: cutVertices.count + 1))

        var volume = 0.0
        var expansionDerivative = 0.0
        var gradients = [VolumeGradient](repeating: VolumeGradient(), count: points.count)
        for face in triangles {
            volume -= simd_dot(points[face.x], simd_cross(points[face.y], points[face.z])) / 6
            for corner in 0..<3 {
                let first = face[corner]
                let next = face[(corner + 1) % 3]
                let last = face[(corner + 2) % 3]
                let rest = -simd_cross(points[next], points[last]) / 6
                let change = -(simd_cross(expansion[next], points[last]) + simd_cross(points[next], expansion[last])) / 6
                gradients[first].add(VolumeGradient(rest: rest, expansion: change))
                expansionDerivative += simd_dot(rest, expansion[first])
            }
        }
        // Distributed derivatives make authored vertices the only simulation
        // input, even where a local field moves the measurement ring.
        let capGradient = gradients[capIndex]
        for (index, cut) in cutVertices.enumerated() {
            var gradient = gradients[sourceCount + index]
            gradient.add(capGradient, factor: 1 / Double(cutVertices.count))
            gradients[cut.lower].add(gradient, factor: 1 - cut.fraction)
            gradients[cut.upper].add(gradient, factor: cut.fraction)
        }
        gradients.removeLast(cutVertices.count + 1)
        let volumeScale = scale * scale * scale
        guard abs(volume / volumeScale - 0.000045573562691) < 1e-10,
              expansionDerivative.isFinite, expansionDerivative > 0 else { return nil }
        self.positions = mesh.positions
        expansionCenter = leftmost
        self.patchRadius = patchRadius
        self.gradients = gradients
        sourceIndices = mesh.indices
        self.innerFaceIndices = innerFaceIndices
        self.outerFaceOrdinals = outerFaceOrdinals
        self.maximumInnerFaceSpanSquared = maximumInnerFaceSpanSquared
        capSourceIndices = Set(cutVertices.flatMap { [$0.lower, $0.upper] })
        activeExpansionIndices = active
        referenceVolume = volume
        referenceExpansionDerivative = expansionDerivative
        measurementTriangles = triangles
        measurementCuts = cutVertices
        measurementExpansion = expansion

        // The reference mesh above pins the cut to the mouth plane. Integration
        // with local edits uses interpolated cuts, including their roundoff.
        var measuredCap = Point.zero
        for (index, cut) in cutVertices.enumerated() {
            let point = points[cut.lower] + cut.fraction * (points[cut.upper] - points[cut.lower])
            points[sourceCount + index] = point
            measuredCap += point
        }
        points[capIndex] = measuredCap / Double(cutVertices.count)
        restMeasurementClosure = Array(points[sourceCount...])
        restMeasurementTerms = triangles.map { face in
            Self.measurementTerms(points[face.x], points[face.y], points[face.z], face: face, expansion: expansion)
        }
    }

    func matchesGeometry(_ mesh: PhotoMesh) -> Bool {
        guard !mesh.reversesWinding, positions.count == mesh.positions.count,
              sourceIndices == mesh.indices else { return false }
        return zip(positions, mesh.positions).allSatisfy { original, candidate in
            original.x.bitPattern == candidate.x.bitPattern &&
                original.y.bitPattern == candidate.y.bitPattern &&
                original.z.bitPattern == candidate.z.bitPattern
        }
    }

    // Returns V(a) = result.x + a * result.y in SI units for expansion amplitude a.
    // All local offsets share one axis and all expansion offsets share another.
    // Determinants containing two copies of either axis vanish; the mixed
    // local/expansion term is retained in the evaluated derivative.
    func volumeFunction(localAxis: SIMD3<Double>, localAmplitudes: [(index: Int, amplitude: Double)]) -> SIMD2<Double> {
        var volume = referenceVolume
        var derivative = referenceExpansionDerivative
        for entry in localAmplitudes {
            let gradient = gradients[entry.index]
            volume += entry.amplitude * simd_dot(gradient.rest, localAxis)
            derivative += entry.amplitude * simd_dot(gradient.expansion, localAxis)
        }
        return SIMD2<Double>(volume, derivative)
    }

    /// The single-field gradient formula remains exact when no measured
    /// tetrahedron receives contributions in two different local directions.
    func volumeFunction(localFields: [LocalField]) -> SIMD2<Double>? {
        guard localFields.count <= 2 else { return nil }
        if localFields.count == 2, simd_length_squared(simd_cross(localFields[0].axis, localFields[1].axis)) > 0,
           !haveSeparateMeasurementFaces(localFields[0], localFields[1]) { return nil }
        var volume = referenceVolume
        var derivative = referenceExpansionDerivative
        for field in localFields {
            for entry in field.amplitudes {
                let gradient = gradients[entry.index]
                volume += entry.amplitude * simd_dot(gradient.rest, field.axis)
                derivative += entry.amplitude * simd_dot(gradient.expansion, field.axis)
            }
        }
        return SIMD2(volume, derivative)
    }

    // With the committed local deformation held constant, expansion remains
    // one parallel direction. The closed surface's volume is affine in it.
    func volumeFunction(measuredPositions: [Int: SIMD3<Float>]) -> SIMD2<Double> {
        if measuredPositions.isEmpty { return SIMD2(referenceVolume, referenceExpansionDerivative) }
        let sourceCount = positions.count
        var changed = [Bool](repeating: false, count: measurementExpansion.count)
        for index in measuredPositions.keys { changed[index] = true }
        var closure = restMeasurementClosure
        func sourcePoint(_ index: Int) -> Point { Point(measuredPositions[index] ?? positions[index]) }
        if measurementCuts.contains(where: { changed[$0.lower] || changed[$0.upper] }) {
            var cap = Point.zero
            for (index, cut) in measurementCuts.enumerated() {
                let lower = sourcePoint(cut.lower)
                let point = lower + cut.fraction * (sourcePoint(cut.upper) - lower)
                closure[index] = point
                cap += point
                changed[sourceCount + index] = true
            }
            closure[measurementCuts.count] = cap / Double(measurementCuts.count)
            changed[changed.count - 1] = true
        }

        func point(_ index: Int) -> Point {
            index < sourceCount ? sourcePoint(index) : closure[index - sourceCount]
        }
        var volume = 0.0
        var derivative = 0.0
        // Reuse unmodified terms, but sum in the original face order to keep
        // the integrated volume and pressure response identical.
        for index in measurementTriangles.indices {
            let face = measurementTriangles[index]
            let terms = changed[face.x] || changed[face.y] || changed[face.z]
                ? Self.measurementTerms(point(face.x), point(face.y), point(face.z),
                                        face: face, expansion: measurementExpansion)
                : restMeasurementTerms[index]
            volume -= terms.x
            derivative -= terms.y
        }
        return SIMD2(volume, derivative) / 6
    }

    private static func measurementTerms(_ a: Point, _ b: Point, _ c: Point,
                                         face: Triangle, expansion: [Point]) -> SIMD2<Double> {
        let bc = simd_cross(b, c)
        return SIMD2(simd_dot(a, bc), simd_dot(expansion[face.x], bc)
            + simd_dot(expansion[face.y], simd_cross(c, a))
            + simd_dot(expansion[face.z], simd_cross(a, b)))
    }

    private func haveSeparateMeasurementFaces(_ first: LocalField, _ second: LocalField) -> Bool {
        let firstMovesCap = first.amplitudes.contains { capSourceIndices.contains($0.index) }
        let secondMovesCap = second.amplitudes.contains { capSourceIndices.contains($0.index) }
        if firstMovesCap && secondMovesCap { return false }

        func bounds(of field: LocalField) -> (lower: Point, upper: Point) {
            var lower = Point(repeating: .infinity)
            var upper = Point(repeating: -.infinity)
            for entry in field.amplitudes {
                let point = Point(positions[entry.index])
                lower = simd_min(lower, point)
                upper = simd_max(upper, point)
            }
            return (lower, upper)
        }
        let lhs = bounds(of: first)
        let rhs = bounds(of: second)
        let gap = simd_max(.zero, simd_max(lhs.lower - rhs.upper, rhs.lower - lhs.upper))
        if simd_length_squared(gap) > maximumInnerFaceSpanSquared { return true }

        // Source faces also cover all dependencies of their clipped descendants.
        let firstIndices = Set(first.amplitudes.map { UInt32($0.index) })
        let secondIndices = Set(second.amplitudes.map { UInt32($0.index) })
        for face in innerFaceIndices {
            let offset = Int(face) * 3
            let a = sourceIndices[offset], b = sourceIndices[offset + 1], c = sourceIndices[offset + 2]
            if (firstIndices.contains(a) || firstIndices.contains(b) || firstIndices.contains(c)) &&
                (secondIndices.contains(a) || secondIndices.contains(b) || secondIndices.contains(c)) { return false }
        }
        return true
    }

    func expansionWeightAndGradient(at index: Int) -> (weight: Double, gradient: SIMD3<Double>) {
        Self.expansion(at: Point(positions[index]), center: expansionCenter, radius: patchRadius)
    }

    private static func expansion(at point: Point, center: Point, radius: Double) -> (weight: Double, gradient: Point) {
        let relative = (point - center) / radius
        let remaining = 1 - simd_length_squared(relative)
        guard remaining > 0 else { return (0, .zero) }
        return (remaining * remaining, (-4 * remaining / radius) * relative)
    }

    private static func formsSingleLoop(_ edges: [(first: Int, next: Int)]) -> Bool {
        var next: [Int: Int] = [:]
        for edge in edges {
            guard next.updateValue(edge.next, forKey: edge.first) == nil else { return false }
        }
        guard let start = edges.first?.first else { return false }
        var vertex = start
        for step in edges.indices {
            guard let successor = next[vertex] else { return false }
            vertex = successor
            if vertex == start { return step == edges.count - 1 }
        }
        return false
    }
}
