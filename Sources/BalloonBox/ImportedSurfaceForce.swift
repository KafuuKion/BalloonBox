import CryptoKit
import Foundation
import simd

/// Experimental open-shell force. All geometry is in the centered import's
/// metres and all directions are in its local frame, not viewport coordinates.
struct ImportedSurfaceForce {
    typealias Point = SIMD3<Double>

    struct Anchor: Equatable {
        let modelID: UUID
        let face: Int // Index in this loaded model's existing BVH, not a file ordinal.
        let corners: SIMD3<Int>
        let barycentric: Point
    }

    /// The source's content SHA and an explicit byte representation of the
    /// centered native mesh. An importer change must never silently remap a surface edit.
    /// Any static mesh qualifies; the fingerprint, not an asset list, keys saved state.
    struct GeometryIdentity: Codable, Equatable, Sendable {
        let assetSHA256: String
        let meshSHA256: String
        let vertexCount: Int
        let faceCount: Int

        /// Assets whose surface behaviour predates the generic shell. They keep their exact earlier
        /// patch rules (no seam welding, Round's paired walls), so their saved states replay unchanged.
        var isLegacyAsset: Bool {
            assetSHA256 == ImportedModel.donutCarrierSHA256 || isRoundNormalAsset || isBuiltinHeartAsset
        }
        var isRoundNormalAsset: Bool { assetSHA256 == RoundNormalH.carrierSHA256 }
        var isBuiltinHeartAsset: Bool { assetSHA256 == HeartPreviewMesh.sculptAssetSHA256 }

        var isValid: Bool {
            Self.isDigest(assetSHA256) && Self.isDigest(meshSHA256) &&
                vertexCount > 0 && faceCount > 0 && faceCount <= Int.max / 3
        }

        private static func isDigest(_ text: String) -> Bool {
            text.utf8.count == 64 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
        }

        static func make(assetSHA256 source: String, mesh: PhotoMesh) -> Self? {
            let assetSHA256 = source.lowercased()
            guard isDigest(assetSHA256),
                  !mesh.positions.isEmpty, !mesh.indices.isEmpty, mesh.indices.count.isMultiple(of: 3),
                  mesh.normals.map({ $0.count == mesh.positions.count }) ?? true else { return nil }
            if assetSHA256 == RoundNormalH.carrierSHA256 {
                guard RoundNormalH.matchesCarrierTopology(sourceSHA256: assetSHA256, indices: mesh.indices,
                    positions: mesh.positions.count, normals: mesh.normals?.count,
                    reversesWinding: mesh.reversesWinding) else { return nil }
            }
            var hash = SHA256()
            hash.update(data: Data("BalloonBox.BX33.native-mesh.v1".utf8))
            var header = [UInt64(mesh.positions.count), UInt64(mesh.indices.count),
                          mesh.reversesWinding ? 1 : 0, mesh.normals == nil ? 0 : 1].map(\.littleEndian)
            header.withUnsafeMutableBytes { hash.update(bufferPointer: UnsafeRawBufferPointer($0)) }
            // Hash each Float bit pattern, not SIMD3 padding. The digest only sees the byte stream,
            // so the chunk size is free.
            let chunk = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 3 * 16_384)
            defer { chunk.deallocate() }
            var filled = 0
            func flush() {
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(chunk)[..<(4 * filled)]))
                filled = 0
            }
            func append(_ vertices: [SIMD3<Float>]) {
                for vertex in vertices {
                    chunk[filled] = vertex.x.bitPattern.littleEndian
                    chunk[filled + 1] = vertex.y.bitPattern.littleEndian
                    chunk[filled + 2] = vertex.z.bitPattern.littleEndian
                    filled += 3
                    if filled == chunk.count { flush() }
                }
                flush()
            }
            append(mesh.positions)
            #if _endian(little)
            mesh.indices.withUnsafeBytes { hash.update(bufferPointer: $0) }
            #else
            for index in mesh.indices {
                chunk[filled] = index.littleEndian
                filled += 1
                if filled == chunk.count { flush() }
            }
            flush()
            #endif
            if let normals = mesh.normals { append(normals) }
            let signature = hash.finalize().map { String(format: "%02x", $0) }.joined()
            return Self(assetSHA256: assetSHA256, meshSHA256: signature,
                        vertexCount: mesh.positions.count, faceCount: mesh.indices.count / 3)
        }
    }

    struct AnchorFrame: Equatable {
        let localPointMetres: Point
        let localInward: Point
    }

    /// Coincident source vertices. A patch accumulates, solves and moves each shared
    /// point once and writes every copy, so UV or material seams neither stop nor crack it.
    struct Weld: Sendable {
        fileprivate let shared: [Int32]
        private let copies: [Int32: [Int32]]
        // Whether a vertex owns copies, so the many that own none skip the dictionary.
        private let ownsCopies: [Bool]

        init?(_ positions: [SIMD3<Float>]) {
            guard positions.count < Int(Int32.max) else { return nil }
            let shared = CoincidentVertices.firstCopies(of: positions, as: Int32.self)
            var copies: [Int32: [Int32]] = [:]
            var ownsCopies = [Bool](repeating: false, count: positions.count)
            for (index, owner) in shared.enumerated() where Int(owner) != index {
                copies[owner, default: [owner]].append(Int32(index))
                ownsCopies[Int(owner)] = true
            }
            guard !copies.isEmpty else { return nil }
            self.shared = shared
            self.copies = copies
            self.ownsCopies = ownsCopies
        }

        func shared(_ id: Int) -> Int { Int(shared[id]) }
        func copies(of id: Int) -> [Int] { storedCopies(of: id)?.map(Int.init) ?? [id] }
        /// The stored copies of a welded vertex, itself included, without a new array; nil when it has none.
        func storedCopies(of id: Int) -> [Int32]? {
            ownsCopies.indices.contains(id) && ownsCopies[id] ? copies[Int32(id)] : nil
        }
    }

    /// Edge neighbours of welded vertices. A local patch grows from the touched point along
    /// the sheet and stays inside its support, so it never jumps to a far wall or another part.
    struct Adjacency: Sendable {
        private let weld: Weld?
        private let offsets: [Int32]
        private let neighbours: [Int32]
        // Faces around each welded vertex, for its dual area and displaced normal.
        private let faceOffsets: [Int32]
        private let incident: [Int32]
        private let dualAreas: [Float]

        init?(mesh: PhotoMesh, weld: Weld?) {
            let count = mesh.positions.count
            guard count < Int(Int32.max), mesh.indices.count / 3 * 6 < Int(Int32.max),
                  weld.map({ $0.shared.count == count }) ?? true else { return nil }
            let faceCount = mesh.indices.count / 3
            // Corner slots of each welded vertex, at `count` + 1 so the running sums below become starts.
            var offsets = [Int32](repeating: 0, count: count + 1)
            var faceOffsets = [Int32](repeating: 0, count: count + 1)
            var neighbours: [Int32] = []
            var incident: [Int32] = []
            var dualAreas = [Float](repeating: 0, count: count)
            let complete = mesh.indices.withUnsafeBufferPointer { indices in
                (weld?.shared ?? []).withUnsafeBufferPointer { shared in
                    // The welded vertex of a corner, as `shared(_:)` returns it; nil outside the mesh.
                    func id(_ corner: Int) -> Int? {
                        let index = Int(indices[corner])
                        guard index < count else { return nil }
                        return shared.isEmpty ? index : Int(shared[index])
                    }
                    let corners = faceOffsets.withUnsafeMutableBufferPointer { slots in
                        for corner in 0..<faceCount * 3 {
                            guard let vertex = id(corner) else { return false }
                            slots[vertex + 1] += 1
                        }
                        return true
                    }
                    guard corners else { return false }
                    // Two neighbours per face slot, in the same order of faces.
                    for vertex in 0..<count {
                        offsets[vertex + 1] = offsets[vertex] + 2 * faceOffsets[vertex + 1]
                        faceOffsets[vertex + 1] += faceOffsets[vertex]
                    }
                    var cursor = offsets
                    var faceCursor = faceOffsets
                    neighbours = [Int32](repeating: 0, count: Int(offsets[count]))
                    incident = [Int32](repeating: 0, count: Int(faceOffsets[count]))
                    mesh.positions.withUnsafeBufferPointer { positions in
                        neighbours.withUnsafeMutableBufferPointer { neighbours in
                            incident.withUnsafeMutableBufferPointer { incident in
                                dualAreas.withUnsafeMutableBufferPointer { dualAreas in
                                    cursor.withUnsafeMutableBufferPointer { cursor in
                                        faceCursor.withUnsafeMutableBufferPointer { faceCursor in
                                            func link(_ from: Int, _ to: Int) {
                                                neighbours[Int(cursor[from])] = Int32(to)
                                                cursor[from] += 1
                                            }
                                            func touch(_ vertex: Int, face: Int, share: Float) {
                                                incident[Int(faceCursor[vertex])] = Int32(face)
                                                faceCursor[vertex] += 1
                                                dualAreas[vertex] += share.isFinite ? share : 0
                                            }
                                            for face in 0..<faceCount {
                                                // Every corner was checked above.
                                                let a = id(3 * face)!, b = id(3 * face + 1)!, c = id(3 * face + 2)!
                                                link(a, b); link(a, c); link(b, a); link(b, c); link(c, a); link(c, b)
                                                let p = positions[a], q = positions[b], r = positions[c]
                                                let share = simd_length(simd_cross(q - p, r - p)) / 6
                                                touch(a, face: face, share: share)
                                                touch(b, face: face, share: share)
                                                touch(c, face: face, share: share)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    return true
                }
            }
            guard complete else { return nil }
            self.weld = weld
            self.offsets = offsets
            self.neighbours = neighbours
            self.faceOffsets = faceOffsets
            self.incident = incident
            self.dualAreas = dualAreas
        }

        func shared(_ id: Int) -> Int { weld?.shared(id) ?? id }
        func copies(of id: Int) -> [Int] { weld?.copies(of: id) ?? [id] }
        func storedCopies(of id: Int) -> [Int32]? { weld?.storedCopies(of: id) }

        func neighbours(of shared: Int) -> ArraySlice<Int32> {
            neighbours[Int(offsets[shared])..<Int(offsets[shared + 1])]
        }

        /// Faces (source ordinals) around a welded vertex, and a third of their area.
        func star(of shared: Int) -> (faces: ArraySlice<Int32>, dualArea: Float) {
            (incident[Int(faceOffsets[shared])..<Int(faceOffsets[shared + 1])], dualAreas[shared])
        }

        /// The same lookups over the adjacency's storage, for loops spread over the cores: an array
        /// slice taken on every core retains and releases the array's one storage each time, and
        /// those count updates then queue behind each other.
        struct Buffers: @unchecked Sendable {
            fileprivate let weldShared: UnsafeBufferPointer<Int32>?
            fileprivate let offsets: UnsafeBufferPointer<Int32>
            fileprivate let neighbours: UnsafeBufferPointer<Int32>
            fileprivate let faceOffsets: UnsafeBufferPointer<Int32>
            fileprivate let incident: UnsafeBufferPointer<Int32>
            fileprivate let dualAreas: UnsafeBufferPointer<Float>

            func shared(_ id: Int) -> Int { weldShared.map { Int($0[id]) } ?? id }

            func neighbours(of shared: Int) -> Slice<UnsafeBufferPointer<Int32>> {
                neighbours[Int(offsets[shared])..<Int(offsets[shared + 1])]
            }

            func star(of shared: Int) -> (faces: Slice<UnsafeBufferPointer<Int32>>, dualArea: Float) {
                (incident[Int(faceOffsets[shared])..<Int(faceOffsets[shared + 1])], dualAreas[shared])
            }
        }

        /// Run `body` over this adjacency's storage, which stays valid only within it.
        func withBuffers<Result>(_ body: (Buffers) throws -> Result) rethrows -> Result {
            try (weld?.shared ?? []).withUnsafeBufferPointer { shared in
                try offsets.withUnsafeBufferPointer { offsets in
                    try neighbours.withUnsafeBufferPointer { neighbours in
                        try faceOffsets.withUnsafeBufferPointer { faceOffsets in
                            try incident.withUnsafeBufferPointer { incident in
                                try dualAreas.withUnsafeBufferPointer { dualAreas in
                                    try body(Buffers(weldShared: weld == nil ? nil : shared, offsets: offsets,
                                                     neighbours: neighbours, faceOffsets: faceOffsets,
                                                     incident: incident, dualAreas: dualAreas))
                                }
                            }
                        }
                    }
                }
            }
        }

        /// Every vertex (with its coincident copies) reachable from `seeds` through vertices in `support`.
        func connected(from seeds: [Int], within vertices: Set<Int>) -> Set<Int> {
            let support = weld.map { weld in Set(vertices.map { weld.shared($0) }) } ?? vertices
            var visited: Set<Int> = []
            var pending = seeds.map { weld?.shared($0) ?? $0 }.filter { support.contains($0) }
            while let vertex = pending.popLast() {
                guard visited.insert(vertex).inserted else { continue }
                for slot in Int(offsets[vertex])..<Int(offsets[vertex + 1]) {
                    let next = Int(neighbours[slot])
                    if !visited.contains(next), support.contains(next) { pending.append(next) }
                }
            }
            guard let weld else { return visited }
            return Set(visited.flatMap { weld.copies(of: $0) })
        }
    }

    struct SourceAnchor: Codable, Equatable, Sendable {
        let sourceFace: Int // Ordinal in the fingerprinted source-order PhotoMesh, never a BVH slot.
        let corners: SIMD3<Int> // Oriented, matching barycentric lanes even for reversed meshes.
        let barycentric: Point

        func isValid(in geometry: GeometryIdentity) -> Bool {
            (0..<geometry.faceCount).contains(sourceFace) &&
                (0..<3).allSatisfy { (0..<geometry.vertexCount).contains(corners[$0]) } &&
                corners.x != corners.y && corners.y != corners.z && corners.x != corners.z &&
                ImportedSurfaceForce.validBarycentrics(barycentric)
        }
    }

    struct SourceFootprint: Codable, Equatable, Sendable {
        let anchor: SourceAnchor
        let footprint: Footprint

        func isValid(in geometry: GeometryIdentity) -> Bool {
            anchor.isValid(in: geometry) && footprint.halfSpan != nil
        }
    }

    struct Definition: Codable, Equatable, Sendable {
        let region: SourceFootprint
        let localDirection: Point
        let load: Load

        func isValid(in geometry: GeometryIdentity) -> Bool {
            region.isValid(in: geometry) && Control.validLoadAndDirection(load, localDirection) &&
                load.isRoundResponse == geometry.isRoundNormalAsset &&
                (!geometry.isRoundNormalAsset || RoundNormalBodyPairing.allowsOuterFace(region.anchor.corners))
        }
    }

    struct Checkpoint: Codable, Equatable, Sendable {
        struct VertexMotion: Codable, Equatable, Sendable {
            let vertex: Int
            let offsetMetres: Point
            let velocityMetresPerSecond: Point
        }

        let geometry: GeometryIdentity
        let definition: Definition?
        // This can differ from definition while paused, or outlive it during release.
        let lastFootprint: SourceFootprint?
        let motions: [VertexMotion]

        var isValid: Bool {
            guard geometry.isValid, definition != nil || !motions.isEmpty,
                  definition?.isValid(in: geometry) != false, lastFootprint?.isValid(in: geometry) != false,
                  motions.isEmpty || lastFootprint != nil,
                  !geometry.isRoundNormalAsset || lastFootprint.map({
                      RoundNormalBodyPairing.allowsOuterFace($0.anchor.corners)
                  }) != false else { return false }
            var previous = -1
            for motion in motions {
                guard motion.vertex > previous, motion.vertex < geometry.vertexCount,
                      !geometry.isRoundNormalAsset || RoundNormalBodyPairing.innerVertex(forOuter: motion.vertex) != nil,
                      (0..<3).allSatisfy({ motion.offsetMetres[$0].isFinite && motion.velocityMetresPerSecond[$0].isFinite })
                else { return false }
                previous = motion.vertex
            }
            return true
        }
    }

    struct Footprint: Codable, Equatable, Sendable {
        enum Shape: String, Codable, Hashable, Sendable { case ellipse, rectangle }
        let shape: Shape
        let projectedSquareMetres: Double
        let aspectRatio: Double  // Local tangent half-axis X / Y; 1 is a circle or square.
        let azimuthRadians: Double

        static let roundPreview = Self(shape: .ellipse, projectedSquareMetres: .pi * 0.010 * 0.010,
                                       aspectRatio: 1, azimuthRadians: 0)

        var halfSpan: SIMD2<Double>? {
            guard projectedSquareMetres.isFinite, projectedSquareMetres > 0,
                  aspectRatio.isFinite, aspectRatio > 0, azimuthRadians.isFinite else { return nil }
            let r = sqrt(projectedSquareMetres / (shape == .ellipse ? .pi : 4))
            let aspect = sqrt(aspectRatio)
            let span = SIMD2(r * aspect, r / aspect)
            return span.x.isFinite && span.y.isFinite && span.x > 0 && span.y > 0 ? span : nil
        }
    }

    enum Load: Codable, Equatable, Sendable {
        case totalNewtons(Double)
        case peakPascals(Double) // Traction directed along the explicit force vector, not normal-only air pressure.
        case relativeDrive(Double) // Legacy V14 Round response, still restored without rescaling.
        case roundPeakMetres(Double) // Steady-state preview displacement, not a calibrated load.

        var isRoundResponse: Bool {
            switch self {
            case .relativeDrive, .roundPeakMetres: true
            case .totalNewtons, .peakPascals: false
            }
        }

        var usesRoundPeakMetres: Bool {
            if case .roundPeakMetres = self { return true }
            return false
        }

        var value: Double {
            switch self {
            case .totalNewtons(let n), .peakPascals(let n), .relativeDrive(let n), .roundPeakMetres(let n): n
            }
        }

        func totalNewtons(effectiveSquareMetres: Double) -> Double? {
            switch self {
            case .totalNewtons(let n): n
            case .peakPascals(let p): p * effectiveSquareMetres
            case .relativeDrive, .roundPeakMetres: nil
            }
        }
    }

    struct Control: Equatable {
        let anchor: Anchor
        let footprint: Footprint
        let localDirection: Point
        let load: Load

        var isValid: Bool {
            Self.validLoadAndDirection(load, localDirection) && footprint.halfSpan != nil
        }

        static func validLoadAndDirection(_ load: Load, _ direction: Point) -> Bool {
            load.value.isFinite && load.value >= 0 && Self.unit(direction) != nil
        }

        static func unit(_ direction: Point) -> Point? {
            // Normalize without under/overflow from changing input-vector magnitude alone.
            let magnitude = simd_reduce_max(simd_abs(direction))
            guard magnitude.isFinite, magnitude > 0 else { return nil }
            let unit = simd_normalize(direction / magnitude)
            return unit.x.isFinite && unit.y.isFinite && unit.z.isFinite ? unit : nil
        }
    }

    struct AppliedLoad: Equatable {
        let localTotalNewtons: Point
        let peakPascals: Double
        let effectiveSquareMetres: Double
    }

    private struct PatchKey: Equatable {
        let anchor: Anchor
        let footprint: Footprint
    }

    fileprivate struct Vertex {
        let weightedArea: Double
        let dualArea: Double
        let incidentFaces: [Int]
        var inner: Inner? = nil

        struct Inner {
            let index: Int
            let dualArea: Double
            let faces: [Int]

            var normals: Vertex { Vertex(weightedArea: 0, dualArea: dualArea, incidentFaces: faces) }
        }
    }

    struct DisplacementLayer {
        let surface: ImportedMembraneSurface
        let bounds: ImportedRigidContact.Bounds
        fileprivate let offsets: [Int: Point]
        fileprivate let vertices: [Int: Vertex]
    }

    struct RoundAnchorPatch {
        fileprivate let weights: [Int: Double]
        fileprivate let vertices: [Int: Vertex]
        let reach: Double
    }

    private struct Patch {
        let origin: Point
        let reach: Double
        let restBounds: ImportedRigidContact.Bounds
        let effectiveArea: Double
        let peakModeToMean: Double
        let maximumVertexMode: Double
        let vertices: [Int: Vertex]

        // The applied nodal force is direction * totalNewtons * weightedArea / effectiveArea.
        // Work conjugacy projects that nodal force onto this provisional deformation mode.
        func load(_ control: Control) -> AppliedLoad? {
            guard let axis = Control.unit(control.localDirection) else { return nil }
            guard let newtons = control.load.totalNewtons(effectiveSquareMetres: effectiveArea) else { return nil }
            let pascals = newtons / effectiveArea
            guard newtons.isFinite, pascals.isFinite else { return nil }
            return AppliedLoad(localTotalNewtons: newtons * axis, peakPascals: pascals,
                               effectiveSquareMetres: effectiveArea)
        }

        func targets(_ load: AppliedLoad) -> Point {
            (peakModeToMean / ImportedSurfaceForce.prototypeStiffnessNewtonsPerMetre) * load.localTotalNewtons
        }
    }

    private struct Motion {
        var offset: Point = .zero
        var velocity: Point = .zero
        let vertex: Vertex
    }

    // Deliberately provisional compliance, not a change to Donut material, pad contact or air.
    private static let prototypeStiffnessNewtonsPerMetre = 220.0
    private static let prototypeResponsePerSecond = 30.0
    // Both Round authoring modes share a provisional settling rate, not a
    // measured material value. Authored wall spacing belongs to legacy V14.
    private static let roundEngineeringResponsePerSecond = 12.0

    let modelID: UUID
    let geometryIdentity: GeometryIdentity
    private let mesh: PhotoMesh
    private let index: ImportedRigidContact
    private let weld: Weld?
    private var attemptedKey: PatchKey?
    private var attemptedSourceFootprint: SourceFootprint?
    private var definition: Definition?
    private var patch: Patch?
    // The load patch of the current control, built when the control is set or restored (paused)
    // instead of on the first physics step, where a dense shell's patch stalled the resume.
    private var preparedPatch: (key: PatchKey, patch: Patch?)?
    private var motions: [Int: Motion] = [:]
    private(set) var control: Control?
    private var builtSurface: ImportedMembraneSurface?
    // The stars of a display a frame left unbuilt while it was hidden under a press. The visible
    // positions and published frame still hold it; `surface` builds it from them when read.
    private var unbuiltStars: OrdinalTable<Vertex>?
    /// The published display. One left unbuilt while hidden is built on reading; `buildDisplay` keeps it.
    var surface: ImportedMembraneSurface? {
        guard let stars = unbuiltStars, let frame = publishedFrame else { return builtSurface }
        return makeDisplay(visiblePositions, origin: frame.origin, reach: frame.reach, vertexFor: { stars[$0] })
    }
    var hasUnbuiltDisplay: Bool { unbuiltStars != nil }
    private(set) var appliedLoad: AppliedLoad?
    /// The resultant this force passes to a free balloon's body (BX-33), in the balloon's frame: the
    /// load's application point (its patch centre on the rest shell) and its total newtons. Nil while
    /// no load acts, including a step whose footprint was refused. A fixed balloon never reads it.
    private(set) var bodyLoad: BodyLoad?

    struct BodyLoad: Equatable {
        let localPoint: Point
        let localNewtons: Point
    }
    private var visiblePositions: [Int: SIMD3<Float>] = [:]
    private var visibleInnerNormals: [Int: Vertex] = [:]
    // What the published display was built from, so an unchanged publish keeps it as it is.
    private var publishedFrame: (origin: Point, reach: Double)?
    private var publishedBounds: ImportedRigidContact.Bounds?

    init(modelID: UUID, mesh: PhotoMesh, index: ImportedRigidContact, geometry: GeometryIdentity, weld: Weld? = nil) {
        self.modelID = modelID
        self.geometryIdentity = geometry
        self.mesh = mesh
        self.index = index
        self.weld = weld
    }

    init?(modelID: UUID, mesh: PhotoMesh, index: ImportedRigidContact,
          geometry: GeometryIdentity, weld: Weld? = nil, restoring saved: Checkpoint) {
        guard saved.isValid, saved.geometry == geometry else { return nil }
        self.init(modelID: modelID, mesh: mesh, index: index, geometry: geometry, weld: weld)
        if let definition = saved.definition {
            guard let anchor = runtimeAnchor(definition.region.anchor) else { return nil }
            control = Control(anchor: anchor, footprint: definition.region.footprint,
                              localDirection: definition.localDirection, load: definition.load)
            self.definition = definition
        }
        if let last = saved.lastFootprint {
            guard let anchor = runtimeAnchor(last.anchor) else { return nil }
            let key = PatchKey(anchor: anchor, footprint: last.footprint)
            attemptedKey = key
            attemptedSourceFootprint = last
            patch = makePatch(key, paired: geometry.isRoundNormalAsset)
        }
        prepareLoadPatch()
        // The current chart can have moved. Rebind the previous vertex stars
        // too, rather than discarding the still-settling earlier indentation.
        let indices = saved.motions.map(\.vertex)
        let rebound = vertexStars(withInnerMates(Set(indices.filter { patch?.vertices[$0] == nil }),
                                                 paired: geometry.isRoundNormalAsset))
        for motion in saved.motions {
            guard let vertex = patch?.vertices[motion.vertex] ??
                self.vertex(motion.vertex, weight: 0, stars: rebound, paired: geometry.isRoundNormalAsset) else { return nil }
            motions[motion.vertex] = Motion(offset: motion.offsetMetres, velocity: motion.velocityMetresPerSecond,
                                           vertex: vertex)
        }
        // Rebuild display from the checkpoint without performing a physical step.
        publishSurface()
        bodyLoad = expectedBodyLoad()
    }

    var checkpoint: Checkpoint? {
        guard definition != nil || !motions.isEmpty else { return nil }
        let states = motions.keys.sorted().compactMap { id in
            motions[id].map { Checkpoint.VertexMotion(vertex: id, offsetMetres: $0.offset,
                                                       velocityMetresPerSecond: $0.velocity) }
        }
        return Checkpoint(geometry: geometryIdentity, definition: definition,
                          lastFootprint: attemptedSourceFootprint, motions: states)
    }

    // An unbuilt display is never empty, so it counts as a display without being built.
    var hasWork: Bool { (control?.load.value ?? 0) > 0 || !motions.isEmpty || builtSurface != nil || unbuiltStars != nil }

    mutating func setControl(_ candidate: Control?) -> Bool {
        if let candidate {
            guard candidate.isValid,
                  candidate.load.isRoundResponse == geometryIdentity.isRoundNormalAsset,
                  supportsForceAnchor(candidate.anchor) else { return false }
            let source = candidate.anchor == control?.anchor ? definition?.region.anchor : nil
            guard let source = source ?? sourceAnchor(candidate.anchor) else { return false }
            definition = Definition(region: SourceFootprint(anchor: source, footprint: candidate.footprint),
                                    localDirection: candidate.localDirection, load: candidate.load)
        } else {
            definition = nil
        }
        control = candidate
        prepareLoadPatch()
        bodyLoad = expectedBodyLoad()
        return true
    }

    /// The body load the current control will pass on its next step, from the patch that step uses.
    /// Restoring or authoring sets it at once, so the first step after either matches a continuous run.
    private func expectedBodyLoad() -> BodyLoad? {
        guard let control, control.load.value > 0 else { return nil }
        let key = PatchKey(anchor: control.anchor, footprint: control.footprint)
        let current: Patch?
        if key == attemptedKey {
            current = patch
        } else if let prepared = preparedPatch, prepared.key == key {
            current = prepared.patch
        } else {
            current = nil
        }
        guard let current, let proposed = loadTarget(of: control, on: current) else { return nil }
        return bodyLoad(of: control, proposed: proposed, on: current)
    }

    /// The modal target a control drives its patch toward, as `advance` computes it.
    private func loadTarget(of control: Control, on patch: Patch) -> Point? {
        let proposed: Point
        switch control.load {
        case .roundPeakMetres(let metres):
            proposed = (Control.unit(control.localDirection) ?? .zero) * metres / patch.maximumVertexMode
        case .relativeDrive(let value):
            guard let width = RoundNormalBodyPairing.authoredSeparation(in: mesh, vertices: control.anchor.corners,
                                                                       weights: control.anchor.barycentric),
                  let direction = Control.unit(control.localDirection) else { return nil }
            proposed = direction * (value * width * patch.peakModeToMean)
        case .totalNewtons, .peakPascals:
            guard let load = patch.load(control) else { return nil }
            proposed = patch.targets(load)
        }
        return (0..<3).allSatisfy({ proposed[$0].isFinite }) && proposed != .zero ? proposed : nil
    }

    /// Newton and pascal loads pass their own total. The Round's displacement references carry no
    /// force, so they pass the force that would hold the same steady patch at the prototype compliance.
    private func bodyLoad(of control: Control, proposed: Point, on patch: Patch) -> BodyLoad? {
        let newtons: Point
        if let applied = patch.load(control) {
            newtons = applied.localTotalNewtons
        } else {
            newtons = (Self.prototypeStiffnessNewtonsPerMetre / patch.peakModeToMean) * proposed
        }
        guard (0..<3).allSatisfy({ newtons[$0].isFinite }) else { return nil }
        return BodyLoad(localPoint: patch.origin, localNewtons: newtons)
    }

    /// Build the patch a loaded control will need on its next step, unless that step reuses the current one.
    private mutating func prepareLoadPatch() {
        guard let control, control.load.value > 0 else { return }
        let key = PatchKey(anchor: control.anchor, footprint: control.footprint)
        guard key != attemptedKey, preparedPatch?.key != key else { return }
        preparedPatch = (key, makePatch(key, paired: geometryIdentity.isRoundNormalAsset))
    }

    private func sourceCorners(_ face: Int) -> SIMD3<Int> {
        let start = face * 3
        let a = Int(mesh.indices[start]), b = Int(mesh.indices[start + 1]), c = Int(mesh.indices[start + 2])
        return mesh.reversesWinding ? SIMD3(a, c, b) : SIMD3(a, b, c)
    }

    private func sourceAnchor(_ anchor: Anchor) -> SourceAnchor? {
        // Only called when explicitly committing a new anchor, never on ray hover,
        // while stepping, or while capturing a history snapshot.
        for face in 0..<geometryIdentity.faceCount where sourceCorners(face) == anchor.corners {
            return SourceAnchor(sourceFace: face, corners: anchor.corners, barycentric: anchor.barycentric)
        }
        return nil
    }

    func sourceRegion(on anchor: Anchor, footprint: Footprint) -> SourceFootprint? {
        guard isBound(anchor), footprint.halfSpan != nil, let source = sourceAnchor(anchor) else { return nil }
        return SourceFootprint(anchor: source, footprint: footprint)
    }

    func boundAnchor(for source: SourceAnchor) -> Anchor? { runtimeAnchor(source) }

    private func runtimeAnchor(_ source: SourceAnchor) -> Anchor? {
        guard source.isValid(in: geometryIdentity), sourceCorners(source.sourceFace) == source.corners else { return nil }
        let p = Point(mesh.positions[source.corners.x])
        var match: Int?
        index.visitSurfaceFaces(where: { $0.overlapsBox(lower: p, upper: p) }) { face in
            if index.triangles[face].corners == source.corners, match == nil { match = face }
        }
        return match.map { Anchor(modelID: modelID, face: $0, corners: source.corners, barycentric: source.barycentric) }
    }

    /// The existing viewport surface picker returns lanes in unflipped PhotoMesh order.
    /// Bind that exact visible hit, without another ray or guessing a face near the point.
    func anchor(onSourceFace face: Int, corners: SIMD3<Int>, barycentric: Point) -> Anchor? {
        let order = mesh.reversesWinding ? SIMD3(corners.x, corners.z, corners.y) : corners
        let weights = mesh.reversesWinding ? Point(barycentric.x, barycentric.z, barycentric.y) : barycentric
        return runtimeAnchor(SourceAnchor(sourceFace: face, corners: order, barycentric: weights))
    }

    func supportsForceAnchor(_ anchor: Anchor) -> Bool {
        isBound(anchor) && (!geometryIdentity.isRoundNormalAsset || RoundNormalBodyPairing.allowsOuterFace(anchor.corners))
    }

    func frame(for anchor: Anchor) -> AnchorFrame? {
        guard isBound(anchor) else { return nil }
        let triangle = index[anchor.face]
        let w = anchor.barycentric
        return AnchorFrame(localPointMetres: w.x * triangle.a + w.y * triangle.b + w.z * triangle.c,
                           localInward: -triangle.normal)
    }

    private func isBound(_ anchor: Anchor) -> Bool {
        guard anchor.modelID == modelID, index.triangles.indices.contains(anchor.face),
              index.triangles[anchor.face].corners == anchor.corners else { return false }
        return Self.validBarycentrics(anchor.barycentric)
    }

    private static func validBarycentrics(_ weights: Point) -> Bool {
        (0..<3).allSatisfy { weights[$0].isFinite && weights[$0] >= 0 } &&
            abs(simd_reduce_add(weights) - 1) <= 8 * Double.ulpOfOne
    }

    /// Pick real triangles, not a proxy or nearest vertex. The hit is returned as
    /// rest-face barycentrics even when resolving against the current visible edits.
    func pick(localOrigin: Point, localDirection: Point) -> Anchor? {
        guard let direction = Control.unit(localDirection),
              (0..<3).allSatisfy({ localOrigin[$0].isFinite }) else { return nil }
        // The display's amplitude: its largest move, read without building an unbuilt display.
        let radius = unbuiltStars == nil ? builtSurface?.amplitude ?? 0 : visiblePositions.reduce(0.0) {
            max($0, simd_length(Point($1.value) - Point(mesh.positions[$1.key])))
        }
        let padding = Point(repeating: radius + Double(Float(radius).ulp))
        var nearest = Double.infinity
        var result: Anchor?
        index.visitSurfaceFaces(where: { $0.crossesSegment(from: localOrigin, along: direction,
                                                          before: nearest, padding: padding) }) { face in
            let ids = index.triangles[face].corners
            let triangle = triangleAt(face, positions: visiblePositions)
            let ab = triangle.b - triangle.a
            let ac = triangle.c - triangle.a
            let p = simd_cross(direction, ac)
            let determinant = simd_dot(ab, p)
            guard determinant != 0 else { return }
            let offset = localOrigin - triangle.a
            let q = simd_cross(offset, ab)
            let u = simd_dot(offset, p) / determinant
            let v = simd_dot(direction, q) / determinant
            let t = simd_dot(ac, q) / determinant
            let first = 1 - (u + v)
            guard min(first, u, v) >= 0, t >= 0, t < nearest else { return }
            nearest = t
            result = Anchor(modelID: modelID, face: face, corners: ids, barycentric: [first, u, v])
        }
        return result
    }

    /// Fixed-step response only. Authoring controls does not resolve or advance while paused.
    mutating func advance(by dt: Double, paused: Bool, appliesLoad: Bool = true,
                          allowsContactFootprint: ((ImportedRigidContact.Bounds, Point) -> Bool)? = nil) {
        guard !paused, dt.isFinite, dt > 0, hasWork else { return }
        var loadTarget = Point.zero
        appliedLoad = nil
        bodyLoad = nil
        if appliesLoad, let control, control.load.value > 0 {
            let key = PatchKey(anchor: control.anchor, footprint: control.footprint)
            if key != attemptedKey {
                attemptedKey = key
                attemptedSourceFootprint = definition?.region
                if let prepared = preparedPatch, prepared.key == key {
                    patch = prepared.patch
                } else {
                    patch = makePatch(key, paired: geometryIdentity.isRoundNormalAsset)
                }
                preparedPatch = nil
            }
            if let patch {
                let result = patch.load(control)
                let proposed: Point
                let padding: Point
                switch control.load {
                case .roundPeakMetres(let metres):
                    let peak = (Control.unit(control.localDirection) ?? .zero) * metres
                    // The paired walls already share the same vector. Use the modal
                    // peak as the editing reference, not the tiny gap between them.
                    proposed = peak / patch.maximumVertexMode
                    padding = simd_abs(peak)
                case .relativeDrive(let value):
                    if let width = RoundNormalBodyPairing.authoredSeparation(in: mesh, vertices: control.anchor.corners,
                                                                           weights: control.anchor.barycentric),
                       let direction = Control.unit(control.localDirection) {
                        proposed = direction * (value * width * patch.peakModeToMean)
                    } else {
                        proposed = .zero
                    }
                    padding = simd_abs(proposed)
                case .totalNewtons, .peakPascals:
                    proposed = result.map { patch.targets($0) } ?? .zero
                    padding = simd_abs(proposed)
                }
                if (0..<3).allSatisfy({ proposed[$0].isFinite }),
                   allowsContactFootprint?(patch.restBounds, padding) ?? true {
                    appliedLoad = result
                    loadTarget = proposed
                    if proposed != .zero { bodyLoad = bodyLoad(of: control, proposed: proposed, on: patch) }
                }
            }
        }
        if loadTarget != .zero, let patch {
            for (id, vertex) in patch.vertices where motions[id] == nil {
                motions[id] = Motion(vertex: vertex)
            }
        }
        let rate = geometryIdentity.isRoundNormalAsset ? Self.roundEngineeringResponsePerSecond : Self.prototypeResponsePerSecond
        let decay = exp(-rate * dt)
        // Update each motion where it is stored, then drop the settled ones.
        var settled: [Int] = []
        var slot = motions.startIndex
        while slot != motions.endIndex {
            defer { motions.formIndex(after: &slot) }
            let id = motions.keys[slot]
            var motion = motions.values[slot]
            let mode: Double
            if let vertex = patch?.vertices[id] {
                mode = vertex.weightedArea / vertex.dualArea
            } else {
                mode = 0
            }
            let target = mode * loadTarget
            let residual = motion.offset - target
            let slope = motion.velocity + rate * residual
            motion.offset = target + (residual + dt * slope) * decay
            motion.velocity = (motion.velocity - rate * dt * slope) * decay
            let rest = mesh.positions[id]
            let innerStillMoves = motion.vertex.inner.map { mate in
                let rest = mesh.positions[mate.index]
                return SIMD3<Float>(Point(rest) + motion.offset) != rest ||
                    SIMD3<Float>(Point(rest) + motion.velocity / rate) != rest
            } ?? false
            if target == .zero, SIMD3<Float>(Point(rest) + motion.offset) == rest,
               SIMD3<Float>(Point(rest) + motion.velocity / rate) == rest, !innerStillMoves {
                // The whole remaining motion is below mesh precision; return the exact source.
                settled.append(id)
            } else {
                motions.values[slot] = motion
            }
        }
        for id in settled { motions.removeValue(forKey: id) }
    }

    /// Direct authoring reuses the clipped connected face chart and vertex
    /// taper, but scales it by a requested displacement, never by a force.
    func displacementLayer(on anchor: Anchor, footprint: Footprint, peakMetres: Point) -> DisplacementLayer? {
        guard (0..<3).allSatisfy({ peakMetres[$0].isFinite }),
              let patch = makePatch(PatchKey(anchor: anchor, footprint: footprint)),
              let peakMode = patch.vertices.values.map({ $0.weightedArea / $0.dualArea }).max(),
              peakMode > 0 else { return nil }
        var positions: [Int: SIMD3<Float>] = [:]
        var offsets: [Int: Point] = [:]
        for (id, vertex) in patch.vertices {
            let offset = (vertex.weightedArea / vertex.dualArea / peakMode) * peakMetres
            let rest = mesh.positions[id]
            let moved = SIMD3<Float>(Point(rest) + offset)
            guard (0..<3).allSatisfy({ moved[$0].isFinite }) else { return nil }
            if moved != rest {
                for copy in copies(id) {
                    positions[copy] = moved
                    offsets[copy] = offset
                }
            }
        }
        guard let surface = makeDisplay(positions, origin: patch.origin, reach: patch.reach,
                                        vertexFor: { patch.vertices[welded($0)] }) else { return nil }
        return DisplacementLayer(surface: surface, bounds: displayedBounds(of: surface) { patch.vertices[welded($0)] },
                                 offsets: offsets, vertices: patch.vertices)
    }

    /// Use the same connected outer patch and authored inner mates as the Round force preview.
    func roundAnchorPatch(on anchor: Anchor, radius: Double? = nil) -> RoundAnchorPatch? {
        // The authored Round patch uses a 10 mm footprint; the checkpoint radius uses 12 mm for legacy anchors.
        let footprint = radius.map {
            Footprint(shape: .ellipse, projectedSquareMetres: Footprint.roundPreview.projectedSquareMetres * pow($0 / ImportedSurfaceAnchor.defaultRadius, 2),
                      aspectRatio: 1, azimuthRadians: 0)
        } ?? .roundPreview
        guard geometryIdentity.isRoundNormalAsset, supportsForceAnchor(anchor),
              let patch = makePatch(PatchKey(anchor: anchor, footprint: footprint), paired: true) else { return nil }
        let modes = patch.vertices.mapValues { $0.weightedArea / $0.dualArea }
        let gain = (0..<3).reduce(0.0) {
            $0 + anchor.barycentric[$1] * (modes[anchor.corners[$1]] ?? 0)
        }
        guard gain.isFinite, gain > 0 else { return nil }
        var weights: [Int: Double] = [:]
        var vertices = patch.vertices
        for (id, vertex) in patch.vertices {
            guard let inner = vertex.inner, let mode = modes[id] else { return nil }
            weights[id] = mode / gain
            weights[inner.index] = mode / gain
            vertices[inner.index] = inner.normals
        }
        return RoundAnchorPatch(weights: weights, vertices: vertices, reach: patch.reach)
    }

    func roundAnchorSurface(_ patch: RoundAnchorPatch, origin: Point, push: Point,
                            over base: ImportedMembraneSurface?) -> ImportedMembraneSurface? {
        var edits: [Int: ImportedMembraneSurface.VertexEdit] = [:]
        for edit in base?.edits ?? [] { edits[edit.index] = edit }
        var positions = edits.mapValues(\.position)
        var changed = false
        for (id, weight) in patch.weights {
            let start = positions[id] ?? mesh.positions[id]
            let moved = SIMD3<Float>(Point(start) + weight * push)
            guard moved.indices.allSatisfy({ moved[$0].isFinite }) else { return base }
            if moved != start {
                positions[id] = moved
                changed = true
            }
        }
        guard changed, let constrained = makeDisplay(positions, origin: origin, reach: patch.reach,
                                                      vertexFor: { patch.vertices[$0] }) else { return base }
        for edit in constrained.edits { edits[edit.index] = edit }
        return ImportedMembraneSurface(anchor: origin, amplitude: max(constrained.amplitude, base?.amplitude ?? 0),
            supportRadius: max(patch.reach, base?.supportRadius ?? 0), edits: edits.values.sorted { $0.index < $1.index },
            authoringLayers: base?.authoringLayers ?? [])
    }

    func roundContactSurface(over base: ImportedMembraneSurface?, positions: [Int: SIMD3<Float>],
                             touched: Set<Int>, origin: Point) -> ImportedMembraneSurface? {
        guard !touched.isEmpty else { return base }
        let stars = vertexStars(touched)
        guard let moved = makeDisplay(positions, origin: origin, reach: base?.supportRadius ?? 0,
                                      vertexFor: { vertex($0, weight: 0, stars: stars, paired: false) }) else {
            return base
        }
        var edits: [Int: ImportedMembraneSurface.VertexEdit] = [:]
        for prior in base?.edits ?? [] { edits[prior.index] = prior }
        for edit in moved.edits { edits[edit.index] = edit }
        return ImportedMembraneSurface(anchor: base?.anchor ?? origin,
            amplitude: max(moved.amplitude, base?.amplitude ?? 0), supportRadius: base?.supportRadius ?? 0,
            edits: edits.values.sorted { $0.index < $1.index }, authoringLayers: base?.authoringLayers ?? [])
    }

    /// Add the existing force-only display displacement to the authored shape,
    /// then rebuild shared normals. Neither layer becomes collision geometry.
    func display(over sculpt: DisplacementLayer) -> ImportedMembraneSurface? {
        guard !visiblePositions.isEmpty else { return sculpt.surface }
        var composed = visiblePositions
        for (id, offset) in sculpt.offsets {
            let rest = mesh.positions[id]
            let point = SIMD3<Float>(Point(visiblePositions[id] ?? rest) + offset)
            guard (0..<3).allSatisfy({ point[$0].isFinite }) else { return sculpt.surface }
            composed[id] = point == rest ? nil : point
        }
        return makeDisplay(composed, origin: sculpt.surface.anchor, reach: sculpt.surface.supportRadius,
                           vertexFor: { motions[welded($0)]?.vertex ?? visibleInnerNormals[$0] ?? sculpt.vertices[welded($0)] })
    }

    private func welded(_ id: Int) -> Int { weld?.shared(id) ?? id }
    private func copies(_ id: Int) -> [Int] { weld?.copies(of: id) ?? [id] }

    /// Materialize only once after the frame's fixed steps. The originals and the
    /// rigid pose are never edited; these are the existing photo/viewport sparse edits.
    /// A display whose bounds `unlessHidden` finds hidden keeps its positions and bounds but is left
    /// unbuilt: a force decaying under a press is not shown, and `surface` builds it if it is read.
    mutating func publishSurface(unlessHidden hidden: (ImportedRigidContact.Bounds) -> Bool = { _ in false }) {
        guard let patch, !motions.isEmpty else {
            builtSurface = nil
            unbuiltStars = nil
            visiblePositions.removeAll(keepingCapacity: true)
            visibleInnerNormals.removeAll(keepingCapacity: true)
            publishedFrame = nil
            publishedBounds = nil
            return
        }
        var positions: [Int: SIMD3<Float>] = [:]
        var innerNormals: [Int: Vertex] = [:]
        // Each shown vertex's star: its welded motion's, else its inner mate's. A motion keyed by
        // its own welded vertex is the welded motion of all its copies; the rest look theirs up.
        var vertices = OrdinalTable<Vertex>(capacity: motions.count)
        var lookups: [Int] = []
        positions.reserveCapacity(motions.count)
        for (id, motion) in motions {
            let original = mesh.positions[id]
            let moved = SIMD3<Float>(Point(original) + motion.offset)
            if let mate = motion.vertex.inner {
                let originalInner = mesh.positions[mate.index]
                let movedInner = SIMD3<Float>(Point(originalInner) + motion.offset)
                guard (0..<3).allSatisfy({ moved[$0].isFinite && movedInner[$0].isFinite }) else { continue }
                if movedInner != originalInner {
                    positions[mate.index] = movedInner
                    innerNormals[mate.index] = mate.normals
                    lookups.append(mate.index)
                }
            }
            if moved != original && (0..<3).allSatisfy({ moved[$0].isFinite }) {
                let owned = welded(id) == id
                func show(_ copy: Int) {
                    positions[copy] = moved
                    if owned { vertices.insert(motion.vertex, at: copy) } else { lookups.append(copy) }
                }
                if let stored = weld?.storedCopies(of: id) {
                    for copy in stored { show(Int(copy)) }
                } else {
                    show(id)
                }
            }
        }
        for id in lookups {
            if let vertex = motions[welded(id)]?.vertex ?? innerNormals[id] { vertices.insert(vertex, at: id) }
        }
        // A display is fixed by its moved vertices and the patch frame: a vertex's faces and dual
        // area are its own. When motion settling below Float precision moved nothing, keep the
        // published display, and with it the storage that tells the scene nothing changed.
        if let frame = publishedFrame, frame.origin == patch.origin, frame.reach == patch.reach,
           positions == visiblePositions, innerNormals.count == visibleInnerNormals.count,
           innerNormals.keys.allSatisfy({ visibleInnerNormals[$0] != nil }) { return }
        visiblePositions = positions
        visibleInnerNormals = innerNormals
        publishedFrame = (patch.origin, patch.reach)
        let stars = vertices
        // The display's edits are its moved vertices with a star, in vertex order; none, no display.
        publishedBounds = displayedBounds(of: positions, vertexFor: { stars[$0] })
        if let bounds = publishedBounds, hidden(bounds) {
            builtSurface = nil
            unbuiltStars = stars
        } else {
            builtSurface = publishedBounds == nil ? nil :
                makeDisplay(positions, origin: patch.origin, reach: patch.reach, vertexFor: { stars[$0] })
            unbuiltStars = nil
        }
    }

    /// Build a display a frame left unbuilt while hidden, and keep it.
    mutating func buildDisplay() {
        guard unbuiltStars != nil else { return }
        builtSurface = surface
        unbuiltStars = nil
    }

    // Include both the original incident triangles and the displaced vertices.
    // Checking only the selected point or painted vertices misses edge crossings.
    // Fixed at publishing: only the scene's fixed steps move motions, and each frame publishes after them.
    var displayedBounds: ImportedRigidContact.Bounds? { publishedBounds }

    private func displayedBounds(of surface: ImportedMembraneSurface, vertexFor: (Int) -> Vertex?)
        -> ImportedRigidContact.Bounds {
        var bounds = ImportedRigidContact.Bounds()
        for edit in surface.edits {
            bounds.include(.init(lower: edit.position, upper: edit.position))
            for face in vertexFor(edit.index)?.incidentFaces ?? [] {
                bounds.include(index.triangles[face].bounds)
            }
        }
        return bounds
    }

    /// The same bounds for the display `makeDisplay` would build from these positions, in the same
    /// order, without building it; nil when it would have no edits.
    private func displayedBounds(of positions: [Int: SIMD3<Float>], vertexFor: (Int) -> Vertex?)
        -> ImportedRigidContact.Bounds? {
        var bounds = ImportedRigidContact.Bounds()
        var shown = false
        for id in Self.ascending(positions.keys, below: mesh.positions.count) {
            guard let position = positions[id], let vertex = vertexFor(id) else { continue }
            shown = true
            bounds.include(.init(lower: position, upper: position))
            for face in vertex.incidentFaces { bounds.include(index.triangles[face].bounds) }
        }
        return shown ? bounds : nil
    }

    /// Vertex numbers below `count` in ascending order, as `sorted()` gives them. Marking each in a
    /// bitmap and reading it back in order is far cheaper than sorting thousands of moved vertices.
    private static func ascending(_ keys: Dictionary<Int, SIMD3<Float>>.Keys, below count: Int) -> [Int] {
        var words = [UInt64](repeating: 0, count: (count + 63) / 64)
        for key in keys { words[key >> 6] |= 1 << UInt64(key & 63) }
        var result: [Int] = []
        result.reserveCapacity(keys.count)
        for (index, word) in words.enumerated() where word != 0 {
            var bits = word
            while bits != 0 {
                result.append(index << 6 | bits.trailingZeroBitCount)
                bits &= bits - 1
            }
        }
        return result
    }

    private func makeDisplay(_ positions: [Int: SIMD3<Float>], origin: Point, reach: Double,
                             vertexFor: (Int) -> Vertex?) -> ImportedMembraneSurface? {
        var extent = 0.0
        // Each moved vertex and its faces are looked up several times; a dense display has thousands.
        var table = OrdinalTable<SIMD3<Float>>(capacity: positions.count)
        for (id, position) in positions {
            extent = max(extent, simd_length(Point(position) - Point(mesh.positions[id])))
            table.insert(position, at: id)
        }
        let moved = table
        let normals = mesh.normals, restPositions = mesh.positions, index = self.index
        let ids = Self.ascending(positions.keys, below: restPositions.count)
        let stars = ids.map(vertexFor)
        // Each normal reads only the displayed and rest corners around its own vertex, so they spread
        // over the cores; a face shared by neighbours is worked out by each, to the same change.
        var made = [ImportedMembraneSurface.VertexEdit?](repeating: nil, count: ids.count)
        made.withUnsafeMutableBufferPointer { output in
            guard let results = SlotWriter(output) else { return }
            @Sendable func shown(_ id: Int) -> Point { Point(moved[id] ?? restPositions[id]) }
            let chunk = 256
            DispatchQueue.concurrentPerform(iterations: (ids.count + chunk - 1) / chunk) { block in
                for slot in block * chunk..<min(ids.count, (block + 1) * chunk) {
                    let id = ids[slot]
                    guard let position = moved[id], let vertex = stars[slot] else { continue }
                    var normal: SIMD3<Float>?
                    if let normals, normals.indices.contains(id) {
                        var change = Point.zero
                        for face in vertex.incidentFaces {
                            let rest = index[face]
                            let corners = index.triangles[face].corners
                            let a = shown(corners.x), b = shown(corners.y), c = shown(corners.z)
                            change += simd_cross(b - a, c - a) - simd_cross(rest.b - rest.a, rest.c - rest.a)
                        }
                        let restNormal = Point(normals[id])
                        let adjusted = restNormal + change / (6 * vertex.dualArea)
                        normal = Control.unit(adjusted).map { SIMD3<Float>($0) }
                    }
                    results.write(.init(index: id, position: position, normal: normal), at: slot)
                }
            }
        }
        let edits = made.compactMap { $0 }
        return edits.isEmpty ? nil : .init(anchor: origin, amplitude: extent, supportRadius: reach, edits: edits)
    }

    private func triangleAt(_ face: Int, positions: [Int: SIMD3<Float>]) -> ImportedRigidContact.Triangle {
        let ids = index.triangles[face].corners
        return .init(a: Point(positions[ids.x] ?? mesh.positions[ids.x]),
                     b: Point(positions[ids.y] ?? mesh.positions[ids.y]),
                     c: Point(positions[ids.z] ?? mesh.positions[ids.z]))
    }

    private struct Edge: Hashable {
        let first: Int
        let last: Int
        init(_ a: Int, _ b: Int) { first = min(a, b); last = max(a, b) }
    }

    /// The faces on one welded edge in visiting order: the first two and how many there are.
    private struct EdgeFaces {
        let first: Int
        private(set) var second = -1
        private(set) var count = 1

        init(_ face: Int) { first = face }

        mutating func add(_ face: Int) {
            if count == 1 { second = face }
            count += 1
        }
    }

    private struct FaceRegion {
        let area: Double
        let uv: [SIMD2<Double>]
        let planes: [Point] // Signed distance of each original barycentric corner from each clip plane.
    }

    private static let ellipsePlanes = (0..<48).map { i in
        let angle = 2 * Double.pi * (Double(i) + 0.5) / 48
        return SIMD2(cos(angle), sin(angle))
    }

    // Degree-5 triangle integration. Basis coordinates stay barycentric to the real source face.
    private static let quadrature: [(p: Point, weight: Double)] = [
        ([1.0 / 3, 1.0 / 3, 1.0 / 3], 0.225),
        ([0.059715871789770, 0.470142064105115, 0.470142064105115], 0.132394152788506),
        ([0.470142064105115, 0.059715871789770, 0.470142064105115], 0.132394152788506),
        ([0.470142064105115, 0.470142064105115, 0.059715871789770], 0.132394152788506),
        ([0.797426985353087, 0.101286507323456, 0.101286507323456], 0.125939180544827),
        ([0.101286507323456, 0.797426985353087, 0.101286507323456], 0.125939180544827),
        ([0.101286507323456, 0.101286507323456, 0.797426985353087], 0.125939180544827)
    ]

    private func makePatch(_ key: PatchKey, paired: Bool = false) -> Patch? {
        guard isBound(key.anchor), let span = key.footprint.halfSpan else { return nil }
        let seed = index[key.anchor.face]
        let weight = key.anchor.barycentric
        let origin = weight.x * seed.a + weight.y * seed.b + weight.z * seed.c
        let normal = seed.normal
        let absolute = simd_abs(normal)
        let axis: Point = absolute.x <= min(absolute.y, absolute.z) ? [1, 0, 0]
            : (absolute.y <= absolute.z ? [0, 1, 0] : [0, 0, 1])
        let east = simd_normalize(axis - simd_dot(axis, normal) * normal)
        let north = simd_cross(normal, east)
        let c = cos(key.footprint.azimuthRadians)
        let s = sin(key.footprint.azimuthRadians)
        let x = c * east + s * north
        let y = -s * east + c * north
        let depth = 2 * max(span.x, span.y) // Local-chart scale, not a user setting limit.
        let reach = span.x * simd_abs(x) + span.y * simd_abs(y) + depth * simd_abs(normal)
        guard (0..<3).allSatisfy({ reach[$0].isFinite }) else { return nil }
        let ellipse = key.footprint.shape == .ellipse
        let planes: [SIMD2<Double>] = ellipse ? Self.ellipsePlanes : [[1, 0], [0, 1], [-1, 0], [0, -1]]
        let bound = ellipse ? cos(.pi / 48) : 1.0  // The ellipse's inscribed polygon has <0.3% area difference.
        let lower = origin - reach
        let upper = origin + reach
        var candidates: [Int: FaceRegion] = [:]
        // Every face in the box enters the edge map, so it holds no per-edge arrays.
        var edges: [Edge: EdgeFaces] = [:]
        index.visitSurfaceFaces(where: { $0.overlapsBox(lower: lower, upper: upper) }) { face in
            let t = index[face]
            let cross = simd_cross(t.b - t.a, t.c - t.a)
            let ids = index.triangles[face].corners
            guard !paired || RoundNormalBodyPairing.allowsOuterFace(ids) else { return }
            for i in 0..<3 {
                let edge = Edge(welded(ids[i]), welded(ids[(i + 1) % 3]))
                if edges[edge]?.add(face) == nil { edges[edge] = EdgeFaces(face) }
            }
            guard simd_dot(cross, normal) > 0 else { return } // Do not jump onto the opposed wall.
            func chart(_ corner: Point) -> SIMD2<Double> {
                let offset = corner - origin
                return SIMD2(simd_dot(offset, x) / span.x, simd_dot(offset, y) / span.y)
            }
            let uv = (chart(t.a), chart(t.b), chart(t.c))
            let z = Point(simd_dot(t.a - origin, normal), simd_dot(t.b - origin, normal), simd_dot(t.c - origin, normal))
            func cut(_ plane: SIMD2<Double>) -> Point {
                Point(bound - simd_dot(uv.0, plane), bound - simd_dot(uv.1, plane), bound - simd_dot(uv.2, plane))
            }
            let near = Point(repeating: depth) - z, far = Point(repeating: depth) + z
            func outside(_ cut: Point) -> Bool { simd_reduce_max(cut) <= 0 }
            // Most faces in the box lie outside the footprint; reject them before building their region.
            guard !outside(near), !outside(far), !planes.contains(where: { outside(cut($0)) }) else { return }
            candidates[face] = FaceRegion(area: simd_length(cross) / 2, uv: [uv.0, uv.1, uv.2],
                                          planes: planes.map(cut) + [near, far])
        }
        var queue = [key.anchor.face]
        var visited = Set<Int>()
        var weights: [Int: Double] = [:]
        while let face = queue.popLast() {
            guard visited.insert(face).inserted, let region = candidates[face] else { continue }
            var polygon: [Point] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
            for plane in region.planes {
                polygon = Self.clip(polygon, to: plane)
                if polygon.count < 3 { break }
            }
            guard polygon.count >= 3 else { continue }
            let ids = index.triangles[face].corners
            let measure = Self.integrate(polygon, region: region, ellipse: ellipse)
            guard simd_reduce_add(measure) > 0 else { continue }
            for i in 0..<3 {
                weights[welded(ids[i]), default: 0] += measure[i]
                let j = (i + 1) % 3
                if let shared = edges[Edge(welded(ids[i]), welded(ids[j]))], shared.count == 2,
                   Self.edgeHasInterior(region.planes, i, j) {
                    queue.append(shared.first)
                    queue.append(shared.second)
                }
            }
        }
        let active = weights.filter { $0.value > 0 }
        let stars = vertexStars(withInnerMates(Set(active.keys), paired: paired))
        var effective = 0.0
        var modalArea = 0.0
        var maximumMode = 0.0
        var restBounds = ImportedRigidContact.Bounds()
        var vertices: [Int: Vertex] = [:]
        for id in active.keys.sorted() {
            guard let weight = active[id], let supported = vertex(id, weight: weight, stars: stars, paired: paired)
            else { continue }
            effective += weight
            let mode = weight / supported.dualArea
            modalArea += weight * mode
            maximumMode = max(maximumMode, mode)
            for face in supported.incidentFaces { restBounds.include(index.triangles[face].bounds) }
            for face in supported.inner?.faces ?? [] { restBounds.include(index.triangles[face].bounds) }
            vertices[id] = supported
        }
        guard effective.isFinite, effective > 0, modalArea.isFinite, maximumMode.isFinite, maximumMode > 0 else { return nil }
        return Patch(origin: origin, reach: max(span.x, span.y), restBounds: restBounds, effectiveArea: effective,
                     peakModeToMean: modalArea / effective, maximumVertexMode: maximumMode, vertices: vertices)
    }

    private func withInnerMates(_ active: Set<Int>, paired: Bool) -> Set<Int> {
        paired ? active.union(active.compactMap(RoundNormalBodyPairing.innerVertex(forOuter:))) : active
    }

    private func vertex(_ id: Int, weight: Double, stars: (faces: [Int: [Int]], areas: [Int: Double]),
                        paired: Bool) -> Vertex? {
        guard let outerFaces = stars.faces[id], let outerArea = stars.areas[id], outerArea > 0 else { return nil }
        var result = Vertex(weightedArea: weight, dualArea: outerArea, incidentFaces: outerFaces)
        if paired {
            guard let inner = RoundNormalBodyPairing.innerVertex(forOuter: id),
                  let faces = stars.faces[inner], let area = stars.areas[inner], area > 0 else { return nil }
            result.inner = Vertex.Inner(index: inner, dualArea: area, faces: faces)
        }
        return result
    }

    private func vertexStars(_ active: Set<Int>) -> (faces: [Int: [Int]], areas: [Int: Double]) {
        // A triangle sharing a loaded vertex must intersect the active
        // vertices' box, even if most of its area lies outside the footprint.
        guard let first = active.first else { return ([:], [:]) }
        var vertexLow = Point(mesh.positions[first])
        var vertexHigh = vertexLow
        for id in active {
            vertexLow = simd_min(vertexLow, Point(mesh.positions[id]))
            vertexHigh = simd_max(vertexHigh, Point(mesh.positions[id]))
        }
        var stars: [Int: [Int]] = [:]
        var dual: [Int: Double] = [:]
        index.visitSurfaceFaces(where: { $0.overlapsBox(lower: vertexLow, upper: vertexHigh) }) { face in
            let ids = index.triangles[face].corners
            let shared = SIMD3(welded(ids.x), welded(ids.y), welded(ids.z))
            guard (0..<3).contains(where: { active.contains(shared[$0]) }) else { return }
            let t = index[face]
            let share = simd_length(simd_cross(t.b - t.a, t.c - t.a)) / 6
            for i in 0..<3 where active.contains(shared[i]) {
                stars[shared[i], default: []].append(face)
                dual[shared[i], default: 0] += share
            }
        }
        return (stars, dual)
    }

    private static func clip(_ polygon: [Point], to plane: Point) -> [Point] {
        guard var previous = polygon.last else { return [] }
        var previousDistance = simd_dot(previous, plane)
        var result: [Point] = []
        for point in polygon {
            let distance = simd_dot(point, plane)
            if (previousDistance < 0) != (distance < 0) {
                result.append(previous + (previousDistance / (previousDistance - distance)) * (point - previous))
            }
            if distance >= 0 { result.append(point) }
            previous = point
            previousDistance = distance
        }
        return result
    }

    private static func edgeHasInterior(_ planes: [Point], _ i: Int, _ j: Int) -> Bool {
        var low = 0.0
        var high = 1.0
        for plane in planes {
            let a = plane[i]
            let b = plane[j]
            if a <= 0 && b <= 0 { return false }
            if a < 0 { low = max(low, a / (a - b)) }
            if b < 0 { high = min(high, a / (a - b)) }
        }
        return low < high
    }

    private static func integrate(_ polygon: [Point], region: FaceRegion, ellipse: Bool) -> Point {
        var result = Point.zero
        for k in 1..<(polygon.count - 1) {
            let a = polygon[0]
            let b = polygon[k]
            let c = polygon[k + 1]
            let area = abs(simd_dot(a, simd_cross(b, c))) * region.area
            for sample in quadrature {
                let p = sample.p.x * a + sample.p.y * b + sample.p.z * c
                let uv = p.x * region.uv[0] + p.y * region.uv[1] + p.z * region.uv[2]
                let h = ellipse ? max(0, 1 - simd_length_squared(uv)) : max(0, 1 - uv.x * uv.x) * max(0, 1 - uv.y * uv.y)
                result += (sample.weight * area * h * h) * p
            }
        }
        return result
    }
}

// Read-only traversal of the existing single-mesh BVH. This does not change
// geometry construction, ordering, broad-phase collision or contact code.
private extension ImportedRigidContact {
    func visitSurfaceFaces(where includes: (Bounds) -> Bool, visit: (Int) -> Void) {
        guard !nodes.isEmpty else { return }
        var stack = [0]
        while let id = stack.popLast() {
            let node = nodes[id]
            guard includes(node.bounds) else { continue }
            if let children = node.children {
                stack.append(children.y)
                stack.append(children.x)
            } else {
                for face in node.range where includes(triangles[face].bounds) { visit(face) }
            }
        }
    }
}

private extension ImportedRigidContact.Bounds {
    func overlapsBox(lower: SIMD3<Double>, upper: SIMD3<Double>) -> Bool {
        simd_reduce_min(SIMD3<Double>(self.upper) - lower) >= 0 &&
            simd_reduce_min(upper - SIMD3<Double>(self.lower)) >= 0
    }
}

/// Values keyed by non-negative vertex or face ordinals, open-addressed with linear probing. It
/// stands in for a dictionary where a display looks thousands of ordinals up several times each
/// and the dictionary's seeded hashing dominated.
struct OrdinalTable<Value> {
    // Open-addressed ordinals, each slot naming its value's place in `values`, which holds the
    // values in insertion order: a new table fills only plain integers, however large its values.
    private var keys: [Int]
    private var places: [Int32]
    private var values: [Value] = []
    private var shift: UInt64

    init(capacity: Int) {
        var size = 16
        var bits: UInt64 = 4
        while size < 2 * capacity { size <<= 1; bits += 1 }
        keys = [Int](repeating: -1, count: size)
        places = [Int32](repeating: 0, count: size)
        values.reserveCapacity(capacity)
        shift = 64 - bits
    }

    private func slot(of key: Int) -> Int {
        let mask = keys.count - 1
        var slot = Int(truncatingIfNeeded: (UInt64(truncatingIfNeeded: key) &* 0x9E37_79B9_7F4A_7C15) >> shift)
        while keys[slot] != key, keys[slot] >= 0 { slot = (slot + 1) & mask }
        return slot
    }

    subscript(key: Int) -> Value? {
        let slot = slot(of: key)
        return keys[slot] == key ? values[Int(places[slot])] : nil
    }

    /// Add or replace the value of an ordinal. Entries are never removed, which keeps probing simple.
    mutating func insert(_ value: Value, at key: Int) {
        precondition(key >= 0, "ordinals are non-negative")
        let slot = slot(of: key)
        if keys[slot] == key {
            values[Int(places[slot])] = value
            return
        }
        keys[slot] = key
        places[slot] = Int32(values.count)
        values.append(value)
        if 2 * values.count > keys.count { grow() }
    }

    /// Twice the slots; the values stay in place.
    private mutating func grow() {
        let entries = zip(keys, places).filter { $0.0 >= 0 }
        var size = 16
        var bits: UInt64 = 4
        while size < 2 * keys.count { size <<= 1; bits += 1 }
        keys = [Int](repeating: -1, count: size)
        places = [Int32](repeating: 0, count: size)
        shift = 64 - bits
        for (key, place) in entries {
            let slot = slot(of: key)
            keys[slot] = key
            places[slot] = place
        }
    }
}

extension OrdinalTable: Sendable where Value: Sendable {}
