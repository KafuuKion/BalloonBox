import simd

/// Exact authored carrier's two oriented body walls and the untouched mouth.
/// Valid only after the existing exact carrier and native face-order gate.
enum RoundNormalBodyPairing {
    static let innerOffset = 198_145
    static let rollStart = 185_857

    static func innerVertex(forOuter vertex: Int) -> Int? {
        (0..<rollStart).contains(vertex) ? vertex + innerOffset : nil
    }

    static func outerVertex(forPaired vertex: Int) -> Int? {
        if (0..<rollStart).contains(vertex) { return vertex }
        if (innerOffset..<(innerOffset + rollStart)).contains(vertex) { return vertex - innerOffset }
        return nil
    }

    static func allowsOuterFace(_ corners: SIMD3<Int>) -> Bool {
        (0..<3).allSatisfy { innerVertex(forOuter: corners[$0]) != nil }
    }

    static func authoredSeparation(in mesh: PhotoMesh, vertices: SIMD3<Int>, weights: SIMD3<Double>) -> Double? {
        var width = 0.0
        for lane in 0..<3 {
            let outer = vertices[lane]
            guard let inner = innerVertex(forOuter: outer), mesh.positions.indices.contains(inner) else { return nil }
            width += weights[lane] * simd_length(SIMD3<Double>(mesh.positions[outer]) - SIMD3<Double>(mesh.positions[inner]))
        }
        return width.isFinite && width > 0 ? width : nil
    }
}
