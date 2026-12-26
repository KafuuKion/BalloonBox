import Foundation
import simd
import Synchronization

enum PhotoMembraneMaterial: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case clear, roundPink, roundNormalH, original, crystalPink, crystalYellow, crystalBlue, clearPink

    var id: Self { self }

    var title: String {
        switch self {
        case .clear: "透明膜测试材质"
        case .roundPink: "Round P柔亮粉色"
        case .roundNormalH: "Round Normal H直透研究"
        case .original: "原外观"
        case .clearPink: "水晶乳胶（清透粉）"
        case .crystalPink: "水晶乳胶（透粉）"
        case .crystalYellow: "水晶乳胶（透黄）"
        case .crystalBlue: "水晶乳胶（透蓝）"
        }
    }

    static let defaultCrystal = Self.crystalPink
    static let crystalColors: [Self] = [.crystalPink, .crystalYellow, .crystalBlue, .clearPink]

    var isBalloonAppearance: Bool { self == .original || crystal != nil }

    var crystal: PhotoCrystalLatex? {
        switch self {
        case .clearPink: PhotoCrystalLatex.clearPink(stretch: 1)
        case .crystalPink:
            PhotoCrystalLatex(transmission: [0.995, 0.59, 0.77], body: [0.83, 0.25, 0.40], roll: [0.68, 0.052, 0.19])
        case .crystalYellow:
            PhotoCrystalLatex(transmission: [0.99, 0.93, 0.56], body: [0.95, 0.76, 0.065], roll: [0.87, 0.61, 0.012])
        case .crystalBlue:
            PhotoCrystalLatex(transmission: [0.67, 0.84, 0.995], body: [0.18, 0.44, 0.84], roll: [0.055, 0.23, 0.69])
        default: nil
        }
    }

    // Appearance settings for the authored geometry in metres. These coefficients are not measured.
    static let pinkSurfaceShare = 0.91
    static let pinkSwatch = SIMD4<UInt8>(255, 175, 199, 255)
    static let pinkSurfaceAlbedo = SIMD3(1.0, PhotoLighting.linear(Double(pinkSwatch.y) / 255),
                                         PhotoLighting.linear(Double(pinkSwatch.z) / 255))
    static let pinkAbsorptionPerMetre = SIMD3<Double>(85, 740, 490)

    static func pinkPathTransmission(distance: Double) -> SIMD3<Double> {
        let extinction = -distance * pinkAbsorptionPerMetre
        return [exp(extinction.x), exp(extinction.y), exp(extinction.z)]
    }
}

struct PhotoRayInterface: Equatable, Sendable {
    let point: SIMD3<Double>
    let incident: SIMD3<Double>
    let outgoing: SIMD3<Double>
    let fromIOR: Double
    let toIOR: Double
    let reflected: Bool
    let incidenceCosine: Double
    let fresnelReflectance: Double
    let reflectedDirection: SIMD3<Double>
}

struct PhotoRayReflectionEvidence: Equatable, Sendable {
    let firstInterface: Int
    let interfaceCount: Int
    let weight: Double
    let terminalObject: UUID?
    let terminalPoint: SIMD3<Double>?
}

struct PhotoAreaShadowEvidence: Equatable, Sendable {
    let sampleCount: Int
    let occludedSamples: Int
    let unoccludedFraction: Double
}

struct PhotoDirectLightShadow: Equatable, Sendable {
    let blocker: UUID?
    let transmission: SIMD3<Double>
    let membraneDistance: Double
    let area: PhotoAreaShadowEvidence?

    init(blocker: UUID?, transmission: SIMD3<Double>, membraneDistance: Double, area: PhotoAreaShadowEvidence? = nil) {
        self.blocker = blocker
        self.transmission = transmission
        self.membraneDistance = membraneDistance
        self.area = area
    }
}

struct PhotoReceiverShadowEvidence: Equatable, Sendable {
    let point: SIMD3<Double>
    let directLight: PhotoDirectLightShadow
    let linearMultiplier: SIMD3<Double>

    var blocker: UUID? { directLight.blocker }
}

struct PhotoRayEvidence: Equatable, Sendable {
    let interfaces: [PhotoRayInterface]
    let terminalObject: UUID?
    let terminalPoint: SIMD3<Double>?
    let terminalProjection: SIMD2<Double>?
    let terminalThroughput: SIMD3<Double>?
    let membraneDistance: Double
    let reflections: [PhotoRayReflectionEvidence]
    let keyShadow: PhotoDirectLightShadow?
    let receiverShadow: PhotoReceiverShadowEvidence?

    var keyShadowBlocker: UUID? { keyShadow?.blocker }
}

struct PhotoTransmissionEvidence: Equatable, Sendable {
    let width: Int
    let height: Int
    let rays: [Int: PhotoRayEvidence]
}

private typealias Point = SIMD3<Double>

private struct Ray {
    let origin: Point
    let direction: Point
    let reciprocal: Point

    init(origin: Point, direction: Point) {
        self.origin = origin
        self.direction = direction
        reciprocal = 1 / direction
    }
}

/// `PhotoRayScene.editableSourceBounds` of the scene `objects` would build, without building it: the GPU tracer's
/// layer capture (BB-D29) uses it so the PSD's layer rectangles and tight crops match the CPU's. The same triangles
/// (valid indices, positive finite area) of every owner except those with photoreal optics, projected the same way.
func photoEditableSourceBounds(_ objects: [PhotoObject], membranes: [UUID: PhotoObjectMaterial],
                               in camera: PhotoCameraGeometry) throws -> [UUID: PhotoPixelBounds] {
    var opticalOwners = Set<UUID>()
    var bounds: [UUID: RayBounds] = [:]
    for object in objects where (object.material != nil || object.color.w == .max) && object.mesh.indices.count >= 3 {
        try Task.checkCancellation()
        guard let owner = object.objectID else { continue }
        if object.opticalMaterial(in: membranes) != nil { opticalOwners.insert(owner) }
        let positions = object.mesh.positions.map {
            SIMD3<Double>(object.position) + SIMD3<Double>(object.orientation.act($0 * object.size))
        }
        let indices = object.mesh.indices
        var union = bounds[owner] ?? RayBounds()
        for i in stride(from: 0, to: indices.count - 2, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            guard a < positions.count, b < positions.count, c < positions.count else { continue }
            let pa = positions[a], pb = positions[b], pc = positions[c]
            let areaSquared = simd_length_squared(simd_cross(pb - pa, pc - pa))
            guard areaSquared > 0 && areaSquared.isFinite else { continue }
            union.include(RayBounds(lower: simd_min(pa, simd_min(pb, pc)), upper: simd_max(pa, simd_max(pb, pc))))
        }
        bounds[owner] = union
    }
    var regions: [UUID: PhotoPixelBounds] = [:]
    for (owner, box) in bounds where !opticalOwners.contains(owner) && box.lower.x <= box.upper.x {
        guard let region = PhotoRayRegion.projected(box, in: camera) else {
            regions[owner] = .init(top: 0, left: 0, bottom: Int(camera.dimensions.y), right: Int(camera.dimensions.x))
            continue
        }
        regions[owner] = .init(top: region.rows.lowerBound, left: region.columns.lowerBound,
                               bottom: region.rows.upperBound, right: region.columns.upperBound)
    }
    return regions
}

/// The CPU tracer's layer sources for a frame the GPU traced, for a layer whose GPU source trace fails. The scene is
/// built on the first call.
func photoCPULayerSources(_ objects: [PhotoObject], membranes: [UUID: PhotoObjectMaterial], camera: PhotoCameraGeometry,
                          lighting: PhotoLighting?, receiver: PhotoShadowReceiver?, membraneShadows: Bool,
                          keyLightArea: PhotoKeyLightArea, focus: SIMD3<Double>, quality: PhotoPreviewQuality)
    -> @Sendable (UUID, PhotoPixelBounds, (Int, Int) -> Bool, (Int, Int, SIMD4<Float>) -> Void) throws -> Void {
    final class Built: Sendable { let tracer = Mutex<PhotoRayTracer?>(nil) }
    let built = Built()
    let offsets = photoSampleOffsets(quality)
    return { subject, region, needsSource, emit in
        let tracer = try built.tracer.withLock { current in
            if let current { return current }
            let made = PhotoRayTracer(scene: try PhotoRayScene(objects, membranes: membranes), camera: camera,
                                      lighting: lighting.map { PhotoLighting.Shading($0, camera: camera) }, receiver: receiver,
                                      membraneShadows: membraneShadows && !membranes.isEmpty, keyLightArea: keyLightArea,
                                      focus: focus, shadowQuality: quality)
            current = made
            return made
        }
        try tracer.traceLayerSource(subject, region: region, offsets: offsets, needsSource: needsSource, emit: emit)
    }
}

struct RayBounds: Sendable {
    var lower = SIMD3<Double>(repeating: .infinity)
    var upper = SIMD3<Double>(repeating: -.infinity)

    mutating func include(_ other: Self) {
        lower = simd_min(lower, other.lower)
        upper = simd_max(upper, other.upper)
    }

    fileprivate func intersects(_ ray: Ray, after floor: Double, before ceiling: Double) -> Bool {
        var near = floor
        var far = ceiling
        for axis in 0..<3 {
            let origin = ray.origin[axis]
            if ray.direction[axis] == 0 {
                if origin < lower[axis] || origin > upper[axis] { return false }
                continue
            }
            let a = (lower[axis] - origin) * ray.reciprocal[axis]
            let b = (upper[axis] - origin) * ray.reciprocal[axis]
            near = max(near, min(a, b))
            far = min(far, max(a, b))
            if far < near { return false }
        }
        return true
    }
}

struct PhotoRayRegion {
    let columns: Range<Int>
    let rows: Range<Int>

    static let empty = Self(columns: 0..<0, rows: 0..<0)

    /// A camera sample can affect the plate if it hits geometry within `bounds` or falls inside
    /// the registered receiver. A nil region asks the renderer to trace the frame.
    static func affected(by bounds: RayBounds?, in camera: PhotoCameraGeometry, receiver: PhotoShadowReceiver?) -> Self? {
        guard let bounds else { return .empty }
        guard let geometry = projected(bounds, in: camera) else { return nil }
        guard let receiver else { return geometry }
        // photoShadow checks this rectangle on the primary sample. Keep every
        // sample inside it even when the shadow extends beyond the caster.
        let shadow = covering(lower: receiver.lower * camera.dimensions,
                              upper: receiver.upper * camera.dimensions, dimensions: camera.dimensions)
        return geometry.spanning(shadow)
    }

    static func projected(_ bounds: RayBounds, in camera: PhotoCameraGeometry) -> Self? {
        // Use the inverse of the basis that generates the rays so the bound
        // follows the same projection even with non-square or shifted intrinsics.
        let worldToRay = simd_inverse(simd_double3x3(columns: (camera.right, camera.up, camera.forward)))
        var lower = SIMD2<Double>(repeating: .infinity)
        var upper = SIMD2<Double>(repeating: -.infinity)
        for x in [bounds.lower.x, bounds.upper.x] {
            for y in [bounds.lower.y, bounds.upper.y] {
                for z in [bounds.lower.z, bounds.upper.z] {
                    let corner = worldToRay * (SIMD3(x, y, z) - camera.eye)
                    // Perspective bounds are unsafe when the box crosses the camera plane.
                    guard corner.z > PhotoCameraGeometry.nearDepth else { return nil }
                    let pixel = camera.project(corner)
                    guard pixel.x.isFinite, pixel.y.isFinite else { return nil }
                    lower = simd_min(lower, pixel)
                    upper = simd_max(upper, pixel)
                }
            }
        }
        return covering(lower: lower, upper: upper, dimensions: camera.dimensions)
    }

    static func covering(lower: SIMD2<Double>, upper: SIMD2<Double>, dimensions: SIMD2<Double>) -> Self {
        // Include all subpixel positions and leave a pixel of rounding margin.
        func pixels(from lower: Double, to upper: Double, limit: Double) -> Range<Int> {
            let first = Int(min(limit, max(0, lower.rounded(.down) - 1)))
            let end = Int(min(limit, max(0, upper.rounded(.up) + 1)))
            return first..<end
        }
        let columns = pixels(from: lower.x, to: upper.x, limit: dimensions.x)
        let rows = pixels(from: lower.y, to: upper.y, limit: dimensions.y)
        return columns.isEmpty || rows.isEmpty ? .empty : Self(columns: columns, rows: rows)
    }

    func spanning(_ other: Self) -> Self {
        if columns.isEmpty { return other }
        if other.columns.isEmpty { return self }
        return Self(columns: min(columns.lowerBound, other.columns.lowerBound)..<max(columns.upperBound, other.columns.upperBound),
                    rows: min(rows.lowerBound, other.rows.lowerBound)..<max(rows.upperBound, other.rows.upperBound))
    }
}

private struct RayTriangle: Sendable {
    struct Intersection {
        let distance: Double
        let barycentric: Point
    }

    let origin: Point
    let edgeU: Point
    let edgeV: Point
    let bounds: RayBounds
    let surface: Int
    let indices: SIMD3<UInt32>
    let sourceFace: Int

    init(_ a: Point, _ b: Point, _ c: Point, surface: Int, indices: SIMD3<UInt32>, sourceFace: Int) {
        origin = a
        edgeU = b - a
        edgeV = c - a
        bounds = RayBounds(lower: simd_min(a, simd_min(b, c)), upper: simd_max(a, simd_max(b, c)))
        self.surface = surface
        self.indices = indices
        self.sourceFace = sourceFace
    }

    var centroid: Point { origin + (edgeU + edgeV) / 3 }
    var normal: Point { simd_normalize(simd_cross(edgeU, edgeV)) }

    func intersect(_ ray: Ray, after minimum: Double, before maximum: Double) -> Intersection? {
        let perpendicular = simd_cross(ray.direction, edgeV)
        let determinant = simd_dot(edgeU, perpendicular)
        guard determinant != 0 else { return nil }
        let relative = ray.origin - origin
        let u = simd_dot(relative, perpendicular) / determinant
        guard u >= 0, u <= 1 else { return nil }
        let cross = simd_cross(relative, edgeU)
        let v = simd_dot(ray.direction, cross) / determinant
        guard v >= 0, u + v <= 1 else { return nil }
        let distance = simd_dot(edgeV, cross) / determinant
        guard distance > minimum, distance < maximum else { return nil }
        return Intersection(distance: distance, barycentric: [1 - u - v, u, v])
    }
}

extension PhotoMesh {
    /// Area-weighted vertex normals for a mesh without creases. A box keeps its flat faces.
    func creaseAwareSmoothNormals() -> [SIMD3<Float>]? {
        let count = positions.count
        guard count > 0 else { return nil }
        var sums = [SIMD3<Float>](repeating: .zero, count: count)
        var faces: [(SIMD3<Int>, SIMD3<Float>)] = []
        faces.reserveCapacity(indices.count / 3)
        for i in stride(from: 0, to: indices.count - 2, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            guard a < count, b < count, c < count else { continue }
            var normal = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            if reversesWinding { normal = -normal }
            guard simd_length_squared(normal) > 0 else { continue }
            sums[a] += normal; sums[b] += normal; sums[c] += normal
            faces.append((SIMD3(a, b, c), simd_normalize(normal)))
        }
        let normals = sums.map { simd_length_squared($0) > 0 ? simd_normalize($0) : $0 }
        // A face more than 50 degrees from a corner's average marks a crease there. A box creases
        // at every corner; a balloon's tip and knot are a few isolated corners.
        var creased = Set<Int>()
        for (corners, face) in faces {
            for corner in [corners.x, corners.y, corners.z] where simd_dot(normals[corner], face) < 0.64 { creased.insert(corner) }
        }
        return creased.count * 10 > count ? nil : normals
    }
}

private struct PhotoRayScene: Sendable {
    enum Query {
        case camera, opaqueShadow, membraneShadow
    }

    struct Surface: Sendable {
        let objectIndex: Int
        let owner: UUID?
        let color: SIMD4<UInt8>
        let material: PhotoMaterial?
        let attributedMesh: PhotoMesh?
        let optics: PhotoMembraneOptics?
        let reversesWinding: Bool
        let normals: [Point]?
        var roundNormalHRoles: Data? = nil
        var latexFaces: PhotoMesh.LatexFaces? = nil
        var crystalRollFaces: [Range<Int>] = []
        /// Per vertex, the real wall's thickness in metres (BX-56).
        var wallThickness: [Float]? = nil
        /// Per vertex, the world tangent of a normal-mapped material, handedness in w.
        var tangents: [SIMD4<Double>]? = nil

        func hRole(for face: Int) -> RoundNormalH.Role? {
            if crystalRollFaces.contains(where: { $0.contains(face) }) { return .roll }
            if let roles = roundNormalHRoles, let role = RoundNormalH.role(in: roles, at: face) { return role }
            return latexFaces?.role(at: face) ?? (optics?.crystal == nil ? nil : .body)
        }

        fileprivate func thickness(_ triangle: RayTriangle, _ weights: Point) -> Double? {
            guard let walls = wallThickness else { return nil }
            let v = triangle.indices
            let value = Double(walls[Int(v.x)]) * weights.x + Double(walls[Int(v.y)]) * weights.y +
                Double(walls[Int(v.z)]) * weights.z
            return value > 0 && value.isFinite ? value : nil
        }

        /// The scattering share where `weights` falls on `triangle`, from the wall thickness at its corners.
        fileprivate func surfaceShare(_ optics: PhotoMembraneOptics, _ triangle: RayTriangle, _ weights: Point) -> Double {
            optics.surfaceShare(thickness: thickness(triangle, weights))
        }

        fileprivate func sheetLobes(_ optics: PhotoMembraneOptics, cosine: Double, role: RoundNormalH.Role,
                                   triangle: RayTriangle, weights: Point) -> PhotoCrystalLatex.Lobes {
            if let crystal = optics.crystal {
                return crystal.lobes(cosine: cosine, thickness: thickness(triangle, weights) ?? latexFaces?.estimatedWallThickness,
                                     isRoll: role == .roll,
                                     absorption: optics.absorptionPerMetre)
            }
            let h = RoundNormalH.lobes(cosine: cosine, role: role)
            return .init(through: h.through, tint: h.tint, diffuse: h.diffuse, diffuseRGB: h.diffuseRGB,
                         gloss: h.gloss, distance: 0)
        }
    }

    private struct Node: Sendable {
        let bounds: RayBounds
        let start: Int
        let end: Int
        // An internal node stores its child indices in start and end.
        let axis: Int?
    }

    private struct Subtree: Sendable {
        let objectIndex: Int
        let firstSurface: Int
        let inputFaces: [Int]
        let triangles: Range<Int>
        let nodes: Range<Int>
    }

    struct Hit {
        let triangle: Int
        let intersection: RayTriangle.Intersection
    }

    private var nodes: [Node] = []
    private var reusableSubtree: Subtree?
    private(set) var triangles: [RayTriangle] = []
    private(set) var surfaces: [Surface] = []

    /// A camera sample can affect the plate if it hits geometry or falls inside
    /// the registered receiver. A nil region asks the renderer to trace the frame.
    func affectedRayRegion(in camera: PhotoCameraGeometry, receiver: PhotoShadowReceiver?) -> PhotoRayRegion? {
        PhotoRayRegion.affected(by: nodes.first?.bounds, in: camera, receiver: receiver)
    }

    func editableSourceBounds(in camera: PhotoCameraGeometry) throws -> [UUID: PhotoPixelBounds] {
        let opticalOwners = Set(surfaces.compactMap { $0.optics == nil ? nil : $0.owner })
        var bounds: [UUID: RayBounds] = [:]
        for (index, triangle) in triangles.enumerated() {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            if let owner = surfaces[triangle.surface].owner, !opticalOwners.contains(owner) {
                bounds[owner, default: RayBounds()].include(triangle.bounds)
            }
        }
        return bounds.mapValues {
            guard let region = PhotoRayRegion.projected($0, in: camera) else {
                return .init(top: 0, left: 0, bottom: Int(camera.dimensions.y), right: Int(camera.dimensions.x))
            }
            return .init(top: region.rows.lowerBound, left: region.columns.lowerBound,
                         bottom: region.rows.upperBound, right: region.columns.upperBound)
        }
    }

    init(_ objects: [PhotoObject], membranes: [UUID: PhotoObjectMaterial],
         previous: Self? = nil, unchangedObjects: Set<Int> = [], retainSubtree: Bool = false) throws {
        triangles.reserveCapacity(objects.reduce(0) { $0 + $1.mesh.indices.count / 3 })
        for (objectIndex, object) in objects.enumerated()
        where (object.material != nil || object.color.w == .max) && object.mesh.indices.count >= 3 {
            try Task.checkCancellation()
            let surface = surfaces.count
            let requested = object.opticalMaterial(in: membranes)
            let optics = requested.map { PhotoMembraneOptics($0, stretch: object.opticalStretch) }
            let crystal = optics?.crystal != nil
            let hRoles = requested == .preset(.roundNormalH) || crystal ? object.roundNormalHRoles : nil
            var normals = optics != nil || object.material != nil ? object.mesh.normals?.map {
                Point(object.orientation.act($0 / object.size))
            } : nil
            if normals == nil, optics?.isCustom == true || crystal, let smooth = object.mesh.creaseAwareSmoothNormals() {
                // Built-in balloons and spheres carry no normals. A film reflects from the smooth surface they sample.
                normals = smooth.map { Point(object.orientation.act($0 / object.size)) }
            }
            surfaces.append(Surface(objectIndex: objectIndex, owner: object.objectID, color: object.color, material: object.material,
                                    attributedMesh: object.material == nil ? nil : object.mesh, optics: optics,
                                    reversesWinding: object.mesh.reversesWinding, normals: normals, roundNormalHRoles: hRoles,
                                    latexFaces: crystal ? object.mesh.latexFaces : nil,
                                    crystalRollFaces: crystal ? object.opaqueFaceRanges : [],
                                    wallThickness: optics == nil ? nil : object.mesh.wallThickness.flatMap {
                                        $0.count == object.mesh.positions.count ? $0 : nil
                                    },
                                    tangents: optics == nil ? object.worldTangents()?.map(SIMD4<Double>.init) : nil))
            let opaqueRoll: Int?
            if let optics, !crystal, !object.opaqueFaceRanges.isEmpty {
                opaqueRoll = surfaces.count
                surfaces.append(Surface(objectIndex: objectIndex, owner: object.objectID,
                                        color: optics.swatch ?? object.color,
                                        material: nil, attributedMesh: nil, optics: nil,
                                        reversesWinding: object.mesh.reversesWinding, normals: nil))
            } else {
                opaqueRoll = nil
            }
            let positions = object.mesh.positions.map {
                Point(object.position) + Point(object.orientation.act($0 * object.size))
            }
            let indices = object.mesh.indices
            for i in stride(from: 0, to: indices.count - 2, by: 3) {
                let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
                guard a < positions.count, b < positions.count, c < positions.count else { continue }
                let faceSurface = opaqueRoll.flatMap { object.isOpaqueFace(i / 3) ? $0 : nil } ?? surface
                let triangle = RayTriangle(positions[a], positions[b], positions[c], surface: faceSurface,
                                           indices: [indices[i], indices[i + 1], indices[i + 2]], sourceFace: i / 3)
                let areaSquared = simd_length_squared(simd_cross(triangle.edgeU, triangle.edgeV))
                if areaSquared > 0 && areaSquared.isFinite { triangles.append(triangle) }
            }
        }
        if !triangles.isEmpty {
            _ = try build(from: 0, to: triangles.count, previous: previous,
                          unchangedObjects: unchangedObjects, retainSubtree: retainSubtree)
        }
    }

    private mutating func build(from start: Int, to end: Int, previous: Self?,
                                unchangedObjects: Set<Int>, retainSubtree: Bool) throws -> Int {
        if nodes.count.isMultiple(of: 256) { try Task.checkCancellation() }
        let range = start..<end
        let firstSurface = triangles[start].surface
        let objectIndex = surfaces[firstSurface].objectIndex
        if let previous, let saved = previous.reusableSubtree, saved.objectIndex == objectIndex,
           unchangedObjects.contains(objectIndex), saved.firstSurface == firstSurface,
           saved.inputFaces.count == range.count,
           zip(saved.inputFaces, triangles[range]).allSatisfy({ face, triangle in
               face == triangle.sourceFace && surfaces[triangle.surface].objectIndex == objectIndex
           }) {
            // Same world geometry, surface slots, and incoming face order:
            // the normal builder would produce this exact subtree again.
            return appendSubtree(saved, from: previous, into: range)
        }

        var bounds = RayBounds()
        var centers = RayBounds()
        var saveInput = retainSubtree && range.count > (reusableSubtree?.triangles.count ?? 8)
        for i in range {
            let triangle = triangles[i]
            bounds.include(triangle.bounds)
            centers.lower = simd_min(centers.lower, triangle.centroid)
            centers.upper = simd_max(centers.upper, triangle.centroid)
            if saveInput && surfaces[triangle.surface].objectIndex != objectIndex { saveInput = false }
        }
        let index = nodes.count
        nodes.append(Node(bounds: bounds, start: start, end: end, axis: nil))
        let size = centers.upper - centers.lower
        guard end - start > 8, simd_reduce_max(size) > 0 else { return index }
        let inputFaces = saveInput ? triangles[range].map(\.sourceFace) : nil
        let axis = size.x >= max(size.y, size.z) ? 0 : (size.y >= size.z ? 1 : 2)
        let plane = centers.lower[axis] + size[axis] * 0.5
        var split = start
        for i in start..<end where triangles[i].centroid[axis] < plane {
            triangles.swapAt(split, i)
            split += 1
        }
        // Keep subdivision balanced when an outlier makes the spatial split one-sided.
        if min(split - start, end - split) < (end - start) / 8 {
            triangles.replaceSubrange(start..<end, with: triangles[start..<end].sorted {
                $0.centroid[axis] < $1.centroid[axis]
            })
            split = start + (end - start) / 2
        }
        let retainChild = retainSubtree && inputFaces == nil
        let left = try build(from: start, to: split, previous: previous,
                             unchangedObjects: unchangedObjects, retainSubtree: retainChild)
        let right = try build(from: split, to: end, previous: previous,
                              unchangedObjects: unchangedObjects, retainSubtree: retainChild)
        nodes[index] = Node(bounds: bounds, start: left, end: right, axis: axis)
        if let inputFaces {
            reusableSubtree = Subtree(objectIndex: objectIndex, firstSurface: firstSurface, inputFaces: inputFaces,
                                      triangles: range, nodes: index..<nodes.count)
        }
        return index
    }

    private mutating func appendSubtree(_ subtree: Subtree, from previous: Self, into range: Range<Int>) -> Int {
        let first = nodes.count
        let nodeOffset = first - subtree.nodes.lowerBound
        let faceOffset = range.lowerBound - subtree.triangles.lowerBound
        triangles.replaceSubrange(range, with: previous.triangles[subtree.triangles])
        for node in previous.nodes[subtree.nodes] {
            let offset = node.axis == nil ? faceOffset : nodeOffset
            nodes.append(Node(bounds: node.bounds, start: node.start + offset, end: node.end + offset, axis: node.axis))
        }
        if range.count > (reusableSubtree?.triangles.count ?? 0) {
            reusableSubtree = Subtree(objectIndex: subtree.objectIndex, firstSurface: subtree.firstSurface,
                                      inputFaces: subtree.inputFaces, triangles: range, nodes: first..<nodes.count)
        }
        return first
    }

    func nearest(_ ray: Ray, after minimum: Double, before maximum: Double,
                 excluding previous: Int?, passed: [Int] = [], query: Query = .camera, subject: UUID? = nil,
                 crystalReflector: UUID? = nil) -> Hit? {
        guard !nodes.isEmpty, minimum < maximum else { return nil }
        var closest = maximum
        var hit: Hit?
        search(0, ray, minimum, previous, passed, query: query, subject: subject, crystalReflector: crystalReflector,
               closest: &closest, hit: &hit)
        return hit
    }

    private func search(_ index: Int, _ ray: Ray, _ minimum: Double, _ previous: Int?, _ passed: [Int],
                        query: Query, subject: UUID?, crystalReflector: UUID?, closest: inout Double, hit: inout Hit?) {
        let node = nodes[index]
        guard node.bounds.intersects(ray, after: minimum, before: closest) else { return }
        if let axis = node.axis {
            let forward = ray.direction[axis] >= 0
            search(forward ? node.start : node.end, ray, minimum, previous, passed, query: query, subject: subject,
                   crystalReflector: crystalReflector,
                   closest: &closest, hit: &hit)
            search(forward ? node.end : node.start, ray, minimum, previous, passed, query: query, subject: subject,
                   crystalReflector: crystalReflector,
                   closest: &closest, hit: &hit)
        } else {
            for index in node.start..<node.end where index != previous && (passed.isEmpty || !passed.contains(index)) {
                let triangle = triangles[index]
                let surface = surfaces[triangle.surface]
                if let subject, surface.owner != subject { continue }
                if surface.optics?.crystal != nil,
                   (crystalReflector != nil && surface.owner == crystalReflector) ||
                    surface.hRole(for: triangle.sourceFace) == .innerControl {
                    continue
                }
                // Include an exact tie with an existing mesh hit. The initial
                // registered photo bound stays exclusive, including coplanar film.
                let upper = hit == nil ? closest : closest.nextUp
                if let intersection = triangle.intersect(ray, after: minimum, before: upper),
                   query == .camera || (query == .membraneShadow && surface.optics != nil) ||
                    castsOpaqueShadow(triangle, intersection: intersection, toward: ray.direction) {
                    if intersection.distance == closest, let previousHit = hit {
                        let previousSurface = surfaces[triangles[previousHit.triangle].surface]
                        guard previousSurface.optics != nil,
                              castsOpaqueShadow(triangle, intersection: intersection,
                                                toward: query == .camera ? -ray.direction : ray.direction) else { continue }
                    }
                    closest = intersection.distance
                    hit = Hit(triangle: index, intersection: intersection)
                }
            }
        }
    }

    func surfaceOptics(of triangle: Int) -> PhotoMembraneOptics? { surfaces[triangles[triangle].surface].optics }

    private func castsOpaqueShadow(_ triangle: RayTriangle, intersection: RayTriangle.Intersection, toward light: Point) -> Bool {
        let surface = surfaces[triangle.surface]
        guard surface.optics == nil else { return false }
        guard let material = surface.material else { return true }
        // MToon's shadow pass uses the surface itself; the outline hull casts no shadow.
        guard !material.isOutlineHull, let mesh = surface.attributedMesh else { return false }
        let outward = surface.reversesWinding ? -triangle.normal : triangle.normal
        // Follow the material's sidedness from the light's view of the occluder.
        guard material.doubleSided || simd_dot(light, outward) > 0 else { return false }
        return material.coversOpaqueSample(.init(mesh: mesh, indices: triangle.indices,
                                                weights: SIMD3<Float>(intersection.barycentric)))
    }
}

/// One snapshot for the active editing preview. A frozen output builds its own scene.
final class PhotoRaySceneCache: Sendable {
    private struct Scene: Sendable {
        let objects: [PhotoObject]
        let membranes: [UUID: PhotoObjectMaterial]
        let prepared: PhotoRayScene
    }

    private struct State: Sendable {
        var latestRequest = UUID()
        var scene: Scene?
    }

    private let state = Mutex(State())
    /// The GPU tracer's object structures for the same preview.
    let gpu = PhotoGPUSceneCache()

    fileprivate func prepare(_ objects: [PhotoObject], membranes: [UUID: PhotoObjectMaterial]) throws -> PhotoRayScene {
        try Task.checkCancellation()
        let request = UUID()
        let previous = state.withLock { state -> Scene? in
            state.latestRequest = request
            return state.scene
        }
        let compatible = previous.flatMap { $0.membranes == membranes ? $0 : nil }
        if let compatible, compatible.objects == objects { return compatible.prepared }

        let unchangedObjects = Set(zip(compatible?.objects ?? [], objects).enumerated().compactMap { index, pair in
            pair.0 == pair.1 ? index : nil
        })
        let prepared = try PhotoRayScene(objects, membranes: membranes, previous: compatible?.prepared,
                                         unchangedObjects: unchangedObjects, retainSubtree: true)
        try Task.checkCancellation()
        state.withLock { state in
            if state.latestRequest == request {
                state.scene = Scene(objects: objects, membranes: membranes, prepared: prepared)
            }
        }
        return prepared
    }
}

private struct PhotoRayTracer: Sendable {
    private struct DielectricDirections {
        let transmitted: Point?
        let reflected: Point
        let normal: Point
        let cosine: Double
        let reflectance: Double

        var continuation: Point { transmitted ?? reflected }
    }

    private struct Path {
        var ray: Ray
        var minimum: Double
        var maximum: Double
        var previous: Int?
        /// Material faces this ray has already passed within rounding of its current origin.
        var passed: [Int] = []
        var interfaces = 0
        var weight = 1.0
        var filter = Point(repeating: 1)
        // Crossings into absorbing walls not yet left, and the absorption of the latest one.
        var wallCount = 0
        var wallAbsorption = Point.zero
        var membraneDistance = 0.0
        var firstReflection: Int?
        // A glossy reflection keeps its mirror direction for the smooth image of the lights.
        var highlightDirection: Point?

        var throughput: Point { weight * filter }
    }

    let scene: PhotoRayScene
    let camera: PhotoCameraGeometry
    let lighting: PhotoLighting.Shading?
    private let towardKey: Point?
    private let keyDisk: PhotoKeyLightDisk?
    private let receiver: PhotoShadowReceiver?
    private let receiverMultiplier: Point
    private let membraneShadows: Bool
    /// The unit-disk points traced toward an added light with a size, for each pattern rotation.
    private let shadowPattern: [[SIMD2<Double>]]

    /// Lower editing tiers trace fewer points per soft shadow on every path: surfaces, the photo's ground
    /// and see-through films. Saving renders with the standard tier.
    init(scene: PhotoRayScene, camera: PhotoCameraGeometry, lighting: PhotoLighting.Shading?, receiver: PhotoShadowReceiver?,
         membraneShadows: Bool, keyLightArea: PhotoKeyLightArea, focus: Point, shadowQuality: PhotoPreviewQuality = .standard) {
        self.scene = scene
        self.camera = camera
        self.lighting = lighting
        shadowPattern = PhotoShadowSampling.diskPattern.map { PhotoShadowSampling.subset($0, centre: .zero, quality: shadowQuality) }
        if let lighting, lighting.hasKeyLight {
            let axis = lighting.worldDirection
            towardKey = axis
            keyDisk = PhotoKeyLightDisk(settings: keyLightArea, focus: focus, axis: axis, cameraRight: camera.right,
                                        quality: shadowQuality)
        } else {
            towardKey = nil
            keyDisk = nil
        }
        self.receiver = receiver
        receiverMultiplier = receiver == nil ? .one : lighting?.shadowMultiplier(facing: camera.viewPoint([0, 1, 0])) ?? .one
        self.membraneShadows = membraneShadows
    }

    private static let light = simd_normalize(Point(-0.35, 0.65, -0.68))
    private static let linearBytes = (0...255).map { PhotoLighting.linear(Double($0) / 255) }
    // Bound the dielectric path tree by relative optical throughput, independent of display range.
    /// Branches carrying less than 1/4096 of the light stop here. Measured on the test scenes this changes
    /// at most 1/255 in 0.04–1.7 % of pixels against 1/65536 and makes divergent scenes about 1.7× faster.
    private static let minimumBranchWeight = 1.0 / 4_096

    private func surfaceShadow(at point: Point, facing normal: Point, hit: PhotoRayScene.Hit, incoming: Ray,
                               sample: SIMD2<Double>, subject: UUID?) -> PhotoDirectLightShadow? {
        guard let towardKey, simd_dot(normal, towardKey) > 0 else { return nil }
        // Offset away from the visible surface without masking genuine occluders on the same object.
        let scale = max(1, simd_reduce_max(simd_abs(point)), simd_reduce_max(simd_abs(incoming.origin)), hit.intersection.distance)
        return directShadow(at: point, facing: normal, toward: towardKey, scale: scale, excluding: hit.triangle,
                            sample: sample, subject: subject)
    }

    private func directShadow(at point: Point, facing normal: Point, toward key: Point,
                              scale: Double, excluding triangle: Int?, sample: SIMD2<Double>,
                              subject: UUID? = nil) -> PhotoDirectLightShadow? {
        guard !scene.triangles.isEmpty else { return nil }
        let roundoff = 64 * scale.ulp
        let origin = point + roundoff * normal
        if let keyDisk {
            return areaShadow(keyDisk, origin: origin, normal: normal, after: roundoff, excluding: triangle,
                              sample: sample, subject: subject)
        }
        return traceDirectShadow(Ray(origin: origin, direction: key), after: roundoff, before: .infinity,
                                 excluding: triangle, subject: subject)
    }

    private func areaShadow(_ disk: PhotoKeyLightDisk, origin: Point, normal: Point, after roundoff: Double,
                            excluding triangle: Int?, sample: SIMD2<Double>, subject: UUID?) -> PhotoDirectLightShadow? {
        var sampleCount = 0
        var occludedSamples = 0
        var totalWeight = 0.0
        var unoccludedWeight = 0.0
        var weightedTransmission = Point.zero
        var weightedMembraneDistance = 0.0
        var blocker: UUID?
        for position in disk.points(for: sample) {
            let offset = position - origin
            let squaredDistance = simd_length_squared(offset)
            guard squaredDistance.isFinite, squaredDistance > roundoff * roundoff else { continue }
            let distance = sqrt(squaredDistance)
            let direction = offset / distance
            let receiverCosine = simd_dot(normal, direction)
            let emitterCosine = simd_dot(disk.axis, direction)
            guard receiverCosine > 0, emitterCosine > 0 else { continue }
            let weight = receiverCosine * emitterCosine / squaredDistance
            sampleCount += 1
            totalWeight += weight
            let ray = Ray(origin: origin, direction: direction)
            if let shadow = traceDirectShadow(ray, after: roundoff, before: distance - roundoff, excluding: triangle, subject: subject) {
                occludedSamples += 1
                blocker = blocker ?? shadow.blocker
                weightedTransmission += weight * shadow.transmission
                weightedMembraneDistance += weight * shadow.membraneDistance
            } else {
                unoccludedWeight += weight
            }
        }
        guard occludedSamples > 0, totalWeight.isFinite, totalWeight > 0 else { return nil }
        // Keep the unoccluded exposure of the existing key. Only the visibility difference is composited.
        let transmission = simd_clamp((weightedTransmission + unoccludedWeight) / totalWeight, .zero, .one)
        return PhotoDirectLightShadow(blocker: blocker, transmission: transmission,
            membraneDistance: weightedMembraneDistance / totalWeight,
            area: PhotoAreaShadowEvidence(sampleCount: sampleCount, occludedSamples: occludedSamples,
                                          unoccludedFraction: unoccludedWeight / totalWeight))
    }

    struct LightShadows {
        var key: PhotoDirectLightShadow?
        /// Transmission toward each added light, in emitter order. Nil without added lights.
        var emitters: [Point]?
    }

    private func surfaceShadows(at point: Point, facing normal: Point, hit: PhotoRayScene.Hit, incoming: Ray,
                                sample: SIMD2<Double>, subject: UUID?) -> LightShadows {
        let key = surfaceShadow(at: point, facing: normal, hit: hit, incoming: incoming, sample: sample, subject: subject)
        guard let emitters = lighting?.emitters, !emitters.isEmpty, !scene.triangles.isEmpty else {
            return LightShadows(key: key, emitters: nil)
        }
        let scale = max(1, simd_reduce_max(simd_abs(point)), simd_reduce_max(simd_abs(incoming.origin)), hit.intersection.distance)
        let roundoff = 64 * scale.ulp
        let origin = point + roundoff * normal
        let transmissions = emitters.map { emitter -> Point in
            guard emitter.castsShadows else { return .one }
            return emitterShadow(emitter, origin: origin, normal: normal, after: roundoff, excluding: hit.triangle,
                                 sample: sample, subject: subject)?.transmission ?? .one
        }
        return LightShadows(key: key, emitters: transmissions)
    }

    private static func samplePhase(_ sample: SIMD2<Double>, salt: UInt64 = 0) -> UInt64 {
        let x = UInt64(max(0, sample.x * 4)), y = UInt64(max(0, sample.y * 4))
        let coordinate = (x &* 0x9e3779b97f4a7c15) ^ (y &* 0xbf58476d1ce4e5b9) ^ (salt &* 0xd6e8feb86659fd93)
        let mixed = (coordinate ^ (coordinate >> 30)) &* 0x94d049bb133111eb
        return mixed ^ (mixed >> 31)
    }

    private static func tangents(of axis: Point) -> (Point, Point) {
        let helper: Point = abs(axis.y) < 0.9 ? [0, 1, 0] : [1, 0, 0]
        let tangent = simd_normalize(simd_cross(helper, axis))
        return (tangent, simd_cross(axis, tangent))
    }

    /// Visibility of one added light, sampling its disk as seen from the point when it has a size.
    private func emitterShadow(_ emitter: PhotoLighting.Emitter, origin: Point, normal: Point, after roundoff: Double,
                               excluding triangle: Int?, sample: SIMD2<Double>, subject: UUID?) -> PhotoDirectLightShadow? {
        let incidence = emitter.incidence(atWorld: origin)
        guard simd_dot(normal, incidence.direction) > 0, incidence.scale > 0 else { return nil }
        let directional = emitter.kind == .directional
        if emitter.radius <= 0 {
            return traceDirectShadow(Ray(origin: origin, direction: incidence.direction), after: roundoff,
                                     before: directional ? .infinity : incidence.distance - roundoff,
                                     excluding: triangle, subject: subject)
        }
        let center: Point, axis: Point, radius: Double
        switch emitter.kind {
        case .directional:
            // The cone of directions within the angular radius, as a disk at unit distance.
            center = origin + incidence.direction
            axis = -incidence.direction
            radius = tan(min(emitter.radius, 1.4))
        case .point:
            center = emitter.worldPosition
            axis = -incidence.direction
            radius = emitter.radius
        case .area:
            center = emitter.worldPosition
            axis = emitter.worldAxis
            radius = emitter.radius
        }
        let (tangent, bitangent) = Self.tangents(of: axis)
        let pattern = shadowPattern[Int(Self.samplePhase(sample) % 32)]
        var occludedSamples = 0, sampleCount = 0
        var totalWeight = 0.0, unoccludedWeight = 0.0
        var weightedTransmission = Point.zero
        var weightedMembraneDistance = 0.0
        var blocker: UUID?
        for offset in pattern {
            let position = center + radius * (offset.x * tangent + offset.y * bitangent)
            let toward = position - origin
            let squared = simd_length_squared(toward)
            guard squared.isFinite, squared > roundoff * roundoff else { continue }
            let distance = sqrt(squared)
            let direction = toward / distance
            let receiverCosine = simd_dot(normal, direction)
            let emitterCosine = emitter.kind == .area ? -simd_dot(axis, direction) : 1
            guard receiverCosine > 0, emitterCosine > 0 else { continue }
            let weight = receiverCosine * emitterCosine / (directional ? 1 : squared)
            sampleCount += 1
            totalWeight += weight
            let ray = Ray(origin: origin, direction: direction)
            if let shadow = traceDirectShadow(ray, after: roundoff, before: directional ? .infinity : distance - roundoff,
                                              excluding: triangle, subject: subject) {
                occludedSamples += 1
                blocker = blocker ?? shadow.blocker
                weightedTransmission += weight * shadow.transmission
                weightedMembraneDistance += weight * shadow.membraneDistance
            } else {
                unoccludedWeight += weight
            }
        }
        guard occludedSamples > 0, totalWeight.isFinite, totalWeight > 0 else { return nil }
        return PhotoDirectLightShadow(blocker: blocker,
            transmission: simd_clamp((weightedTransmission + unoccludedWeight) / totalWeight, .zero, .one),
            membraneDistance: weightedMembraneDistance / totalWeight,
            area: PhotoAreaShadowEvidence(sampleCount: sampleCount, occludedSamples: occludedSamples,
                                          unoccludedFraction: unoccludedWeight / totalWeight))
    }

    private func traceDirectShadow(_ ray: Ray, after roundoff: Double, before maximum: Double,
                                   excluding triangle: Int?, subject: UUID?) -> PhotoDirectLightShadow? {
        if membraneShadows, subject == nil {
            return membraneShadow(along: ray, after: roundoff, before: maximum, excluding: triangle)
        }
        guard let hit = scene.nearest(ray, after: roundoff, before: maximum, excluding: triangle,
                                      query: .opaqueShadow, subject: subject) else { return nil }
        return PhotoDirectLightShadow(blocker: scene.surfaces[scene.triangles[hit.triangle].surface].owner,
                                      transmission: .zero, membraneDistance: 0)
    }

    private func membraneShadow(along ray: Ray, after roundoff: Double, before maximum: Double,
                                excluding triangle: Int?) -> PhotoDirectLightShadow? {
        var firstMembrane: UUID?
        var transmission = Point.one
        var membraneDistance = 0.0
        var entries: [UUID: (distance: Double, transmission: Double)] = [:]
        var minimum = roundoff
        var previous = triangle
        while let hit = scene.nearest(ray, after: minimum, before: maximum, excluding: previous, query: .membraneShadow) {
            let triangle = scene.triangles[hit.triangle]
            let surface = scene.surfaces[triangle.surface]
            guard let optics = surface.optics, let owner = surface.owner else {
                return PhotoDirectLightShadow(blocker: surface.owner, transmission: .zero, membraneDistance: membraneDistance)
            }
            let distance = hit.intersection.distance
            minimum = distance + max(roundoff, 64 * distance.ulp)
            previous = hit.triangle
            let outward = surface.reversesWinding ? -triangle.normal : triangle.normal
            let entering = simd_dot(ray.direction, outward) < 0
            if let role = surface.hRole(for: triangle.sourceFace) {
                if role != .innerControl {
                    let normal = hNormal(triangle, weights: hit.intersection.barycentric,
                                         normals: surface.normals, opposing: entering ? outward : -outward)
                    let h = surface.sheetLobes(optics, cosine: simd_dot(ray.direction, normal), role: role,
                                               triangle: triangle, weights: hit.intersection.barycentric)
                    transmission *= h.through * h.tint
                    membraneDistance += h.distance
                    if firstMembrane == nil { firstMembrane = owner }
                }
                continue
            }
            // Trace a straight visibility ray. At exit evaluate the reciprocal Fresnel interface from air;
            // the straight ray's angle is an exterior angle, not the angle of a refracted ray in the film.
            let airDirection = entering ? ray.direction : -ray.direction
            let interface = dielectricDirections(airDirection, triangle: triangle, weights: hit.intersection.barycentric,
                normals: surface.normals, opposing: outward, ratio: 1 / optics.ior)
            if let film = optics.filmThickness {
                // A thin film: both faces of the slab at once, with absorption along the refracted path inside it.
                let path = film / Self.filmCosine(interface)
                transmission *= (1 - Self.slabReflectance(interface.reflectance)) *
                    PhotoMembraneOptics.pathTransmission(distance: path, absorption: optics.absorptionPerMetre) *
                    Self.scatterPass(optics, share: optics.surfaceShare)
                membraneDistance += path
                if firstMembrane == nil { firstMembrane = owner }
                continue
            }
            let pass = 1 - interface.reflectance
            if entering {
                entries[owner] = (distance, pass)
            } else if let entry = entries.removeValue(forKey: owner) {
                // Only pair crossings of the same film, so air gaps and unmatched faces do not absorb.
                let length = distance - entry.distance
                transmission *= entry.transmission * pass
                if optics.absorbsBetweenWalls {
                    transmission *= PhotoMembraneOptics.pathTransmission(distance: length, absorption: optics.absorptionPerMetre)
                }
                // The unmodified presets keep their recorded shadows. Edited materials scatter at the surface too.
                if optics.isCustom {
                    transmission *= Self.scatterPass(optics, share: surface.surfaceShare(optics, triangle, hit.intersection.barycentric))
                }
                membraneDistance += length
                if firstMembrane == nil { firstMembrane = owner }
            }
        }
        guard let firstMembrane else { return nil }
        return PhotoDirectLightShadow(blocker: firstMembrane, transmission: transmission, membraneDistance: membraneDistance)
    }

    /// Incoherent reflectance of a non-absorbing slab from one interface's Fresnel reflectance.
    private static func slabReflectance(_ single: Double) -> Double { 2 * single / (1 + single) }

    private static func filmCosine(_ interface: DielectricDirections) -> Double {
        interface.transmitted.map { max(1e-3, -simd_dot($0, interface.normal)) } ?? 1
    }

    /// Light kept on the straight path past a scattering surface layer. Half of the scattered share continues forward.
    private static func scatterPass(_ optics: PhotoMembraneOptics, share: Double) -> Point {
        (1 - share) + share * 0.5 * optics.surfaceAlbedo
    }

    /// A deterministic GGX microfacet reflection about the shading normal. Each camera sample draws a different facet.
    private func glossyReflection(_ incident: Point, mirror: Point, normal: Point, alpha: Double,
                                  sample: SIMD2<Double>, interface: Int) -> Point {
        guard alpha > 0 else { return mirror }
        let bits = Self.samplePhase(sample, salt: UInt64(interface + 1))
        let u = min(0.999, Double(bits & 0xffff_ffff) / 4_294_967_296)
        let v = Double(bits >> 32) / 4_294_967_296
        let slope = alpha * sqrt(u / (1 - u))
        let angle = 2 * Double.pi * v
        let (tangent, bitangent) = Self.tangents(of: normal)
        let facet = simd_normalize(normal + slope * (cos(angle) * tangent + sin(angle) * bitangent))
        let reflected = incident - 2 * simd_dot(incident, facet) * facet
        return simd_dot(reflected, normal) > 0 ? simd_normalize(reflected) : mirror
    }

    private func photoShadow(at sample: SIMD2<Double>, along direction: Point, depth: Double) -> PhotoReceiverShadowEvidence? {
        if let emitters = lighting?.emitters, !emitters.isEmpty {
            return multiLightPhotoShadow(at: sample, along: direction, depth: depth, emitters: emitters)
        }
        guard let receiver, let towardKey, towardKey.y > 0, receiverMultiplier != .one,
              receiver.contains(sample / camera.dimensions),
              let distance = receiver.distance(from: camera.eye, along: direction) else { return nil }
        let receiverDepth = distance * simd_dot(direction, camera.forward)
        guard receiverDepth > PhotoCameraGeometry.nearDepth, receiverDepth <= depth else { return nil }
        let point = camera.eye + distance * direction
        let scale = max(1, simd_reduce_max(simd_abs(point)), simd_reduce_max(simd_abs(camera.eye)), distance)
        guard let shadow = directShadow(at: point, facing: [0, 1, 0], toward: towardKey, scale: scale,
                                        excluding: nil, sample: sample) else { return nil }
        return PhotoReceiverShadowEvidence(point: point, directLight: shadow,
            linearMultiplier: receiverMultiplier + (1 - receiverMultiplier) * shadow.transmission)
    }

    /// The registered receiver keeps the ratio of shadowed to open light over the key and every added light.
    private func multiLightPhotoShadow(at sample: SIMD2<Double>, along direction: Point, depth: Double,
                                       emitters: [PhotoLighting.Emitter]) -> PhotoReceiverShadowEvidence? {
        guard let receiver, let lighting, receiver.contains(sample / camera.dimensions),
              let distance = receiver.distance(from: camera.eye, along: direction) else { return nil }
        let receiverDepth = distance * simd_dot(direction, camera.forward)
        guard receiverDepth > PhotoCameraGeometry.nearDepth, receiverDepth <= depth else { return nil }
        let point = camera.eye + distance * direction
        let scale = max(1, simd_reduce_max(simd_abs(point)), simd_reduce_max(simd_abs(camera.eye)), distance)
        let up: Point = [0, 1, 0]
        var keyShadow: PhotoDirectLightShadow?
        if let towardKey, towardKey.y > 0 {
            keyShadow = directShadow(at: point, facing: up, toward: towardKey, scale: scale, excluding: nil, sample: sample)
        }
        let roundoff = 64 * scale.ulp
        var first = keyShadow
        let transmissions = emitters.map { emitter -> Point in
            guard emitter.castsShadows, !scene.triangles.isEmpty else { return .one }
            let shadow = emitterShadow(emitter, origin: point + roundoff * up, normal: up, after: roundoff,
                                       excluding: nil, sample: sample, subject: nil)
            if first == nil { first = shadow }
            return shadow?.transmission ?? .one
        }
        guard let first else { return nil }
        let multiplier = lighting.receiverMultiplier(facing: camera.viewPoint(up), at: camera.viewPoint(point - camera.eye),
                                                     keyTransmission: keyShadow?.transmission ?? .one,
                                                     transmissions: transmissions)
        guard multiplier != .one else { return nil }
        return PhotoReceiverShadowEvidence(point: point, directLight: keyShadow ?? first, linearMultiplier: multiplier)
    }

    private func shade(_ surface: SIMD4<UInt8>, facing normal: Point, at point: Point, shadows: LightShadows?) -> SIMD4<Double> {
        let viewNormal = camera.viewPoint(normal)
        let albedo = Point(Self.linearBytes[Int(surface.x)], Self.linearBytes[Int(surface.y)], Self.linearBytes[Int(surface.z)])
        if let lighting {
            return SIMD4(lighting.linearColor(albedo, facing: viewNormal, keyTransmission: shadows?.key?.transmission ?? .one,
                                              at: camera.viewPoint(point - camera.eye), transmissions: shadows?.emitters), 1)
        }
        let brightness = 0.58 + 0.42 * min(1, max(0, simd_dot(viewNormal, Self.light)))
        return SIMD4(albedo * brightness, 1)
    }

    private func hNormal(_ triangle: RayTriangle, weights: Point, normals: [Point]?, opposing: Point) -> Point {
        guard let normals else { return opposing }
        let i = triangle.indices
        let interpolated = normals[Int(i.x)] * weights.x + normals[Int(i.y)] * weights.y + normals[Int(i.z)] * weights.z
        let length = simd_length(interpolated)
        guard length > 0, length.isFinite else { return opposing }
        return (simd_dot(interpolated, opposing) < 0 ? -interpolated : interpolated) / length
    }

    private func hDiffuse(_ color: Point, facing normal: Point, at point: Point) -> SIMD4<Double> {
        let normal = camera.viewPoint(normal)
        if let lighting { return SIMD4(lighting.linearColor(color, facing: normal, at: camera.viewPoint(point - camera.eye)), 1) }
        return SIMD4(color * (0.58 + 0.42 * max(0, simd_dot(normal, Self.light))), 1)
    }

    private func surfaceLight(_ albedo: Point, facing normal: Point, at point: Point) -> SIMD4<Double> {
        let viewNormal = camera.viewPoint(normal)
        if let lighting { return SIMD4(lighting.linearColor(albedo, facing: viewNormal, at: camera.viewPoint(point - camera.eye)), 1) }
        let key = max(0, simd_dot(viewNormal, Self.light))
        return SIMD4(albedo * (0.68 + 0.32 * key), 1)
    }

    private func materialSample(_ material: PhotoMaterial, mesh: PhotoMesh, triangle: RayTriangle, weights: Point,
                                normals: [Point]?, tangents: [SIMD4<Double>]?, at point: Point, facing normal: Point,
                                shadows: LightShadows?) -> SIMD4<Float>? {
        var surfaceNormal = normal
        let attributes = PhotoMaterial.Attributes(mesh: mesh, indices: triangle.indices, weights: SIMD3<Float>(weights))
        if let normals {
            let i = triangle.indices
            let smooth = normals[Int(i.x)] * weights.x + normals[Int(i.y)] * weights.y + normals[Int(i.z)] * weights.z
            let length = simd_length(smooth)
            if length > 0, length.isFinite {
                var unit = smooth / length
                if let tangents {
                    // glTF negates the whole tangent frame on a back face, which negates the mapped normal with it.
                    let along = tangents[Int(i.x)] * weights.x + tangents[Int(i.y)] * weights.y + tangents[Int(i.z)] * weights.z
                    unit = material.mappedNormal(unit, tangent: along, attributes: attributes) ?? unit
                }
                surfaceNormal = simd_dot(smooth, normal) < 0 ? -unit : unit
            }
        }
        // An outline hull shows its rear faces. MToon lights them with the outward normal, away from the camera.
        if material.isOutlineHull { surfaceNormal = -surfaceNormal }
        let view = camera.viewPoint(surfaceNormal)
        let illumination = Float(simd_dot(view, lighting?.direction ?? Self.light))
        let brightness: Float = lighting == nil ? 0.58 + 0.42 * max(0, illumination) : 1
        guard let result = material.sampleSurface(attributes: attributes, illumination: illumination, brightness: brightness) else {
            return nil
        }
        var sampled = result.color
        var rimLight = SIMD3<Float>(repeating: 1)
        if let lighting {
            if let toon = material.toon {
                let mtoon = lighting.mtoonColor(sampled: SIMD3(Double(sampled.x), Double(sampled.y), Double(sampled.z)),
                                                base: SIMD3<Double>(result.baseRGB), facing: view,
                                                at: camera.viewPoint(point - camera.eye),
                                                giEqualization: Double(toon.giEqualization),
                                                lightColorAttenuation: Double(toon.lightColorAttenuation))
                sampled = SIMD4(SIMD3<Float>(mtoon.color), sampled.w)
                rimLight = SIMD3<Float>(mtoon.light)
            } else {
                let lit = lighting.linearColor(SIMD3(Double(sampled.x), Double(sampled.y), Double(sampled.z)),
                                               facing: view, keyTransmission: shadows?.key?.transmission ?? .one,
                                               at: camera.viewPoint(point - camera.eye), transmissions: shadows?.emitters)
                sampled = SIMD4(SIMD3<Float>(lit), sampled.w)
            }
        }
        if material.isOutlineHull, let outline = material.outline {
            return SIMD4(outline.radiance(lit: SIMD3(sampled.x, sampled.y, sampled.z)), sampled.w)
        }
        let emission = material.emittedRadiance(at: attributes)
        sampled = SIMD4(SIMD3(sampled.x, sampled.y, sampled.z) + emission, sampled.w)
        if let toon = material.toon, toon.matcap != nil || toon.rim != nil {
            let radiance = material.rimRadiance(at: attributes, normal: view, towardsEye: camera.viewPoint(camera.eye - point),
                                                light: toon.rim == nil ? SIMD3<Float>(repeating: 1) : rimLight)
            sampled = SIMD4(SIMD3(sampled.x, sampled.y, sampled.z) + radiance, sampled.w)
        }
        return sampled
    }

    private func split(_ incident: Point, normal: Point, ratio: Double) -> DielectricDirections {
        let cosine = min(1, max(0, -simd_dot(incident, normal)))
        let discriminant = 1 - ratio * ratio * (1 - cosine * cosine)
        let reflected = simd_normalize(incident + 2 * cosine * normal)
        guard discriminant >= 0 else {
            return DielectricDirections(transmitted: nil, reflected: reflected, normal: normal, cosine: cosine, reflectance: 1)
        }
        let cosineT = sqrt(discriminant)
        let perpendicular = (ratio * cosine - cosineT) / (ratio * cosine + cosineT)
        let parallel = (cosine - ratio * cosineT) / (cosine + ratio * cosineT)
        let reflectance = min(1, max(0, 0.5 * (parallel * parallel + perpendicular * perpendicular)))
        let transmitted = simd_normalize(ratio * incident + (ratio * cosine - cosineT) * normal)
        return DielectricDirections(transmitted: transmitted, reflected: reflected, normal: normal, cosine: cosine,
                                    reflectance: reflectance)
    }

    private func dielectricDirections(_ incident: Point, triangle: RayTriangle, weights: Point, normals: [Point]?,
                                      opposing: Point, ratio: Double) -> DielectricDirections {
        if let normals {
            let vertices = triangle.indices
            let interpolated = normals[Int(vertices.x)] * weights.x + normals[Int(vertices.y)] * weights.y +
                normals[Int(vertices.z)] * weights.z
            let unit = simd_normalize(interpolated)
            let smooth = simd_dot(unit, opposing) < 0 ? -unit : unit
            if simd_dot(incident, smooth) < 0 {
                let split = split(incident, normal: smooth, ratio: ratio)
                // Reject a smooth normal if either branch crosses the wrong side of the actual triangle.
                let staysInMedium = simd_dot(split.reflected, opposing) > 0
                let crossesInterface = split.transmitted.map { simd_dot($0, opposing) <= 0 } ?? true
                if staysInMedium && crossesInterface { return split }
            }
        }
        return split(incident, normal: opposing, ratio: ratio)
    }

    struct LayerHit {
        let owner: UUID
        let color: SIMD4<Double>
    }

    struct LayerSample {
        var blends: [LayerHit] = []
        var terminal: UUID?
        var hasReceiverShadow = false

        func accumulate(color: SIMD4<Double>, plate: SIMD4<Double>, referencePlate: SIMD4<Double>,
                        capture: PhotoLayerCapture, weight: Double, into contributions: inout [PhotoLayerContribution]) {
            // A guided sample shades against a reconstructed part of the photo.
            // Preserve the original background layer by carrying that local delta with the coverage.
            var offset = referencePlate - plate
            offset.w = 0
            var remaining = 1.0
            var residual = color
            for blend in blends {
                guard let owner = capture.indices[blend.owner] else { continue }
                let coverage = remaining * blend.color.w
                let value = SIMD4(blend.color.x, blend.color.y, blend.color.z, 1) * coverage
                residual -= value
                remaining -= coverage
                contributions.add(owner: owner, Self.p3((value + offset * coverage) * weight))
            }
            guard let owner = terminal.flatMap({ capture.indices[$0] })
                    ?? (hasReceiverShadow && plate.w == 1 ? capture.shadow : nil) else { return }

            // At a refractive interface the downstream rays are inseparable
            // from the material that produced them. Bake that radiance into
            // the interface's owning object. A transparent plate keeps its
            // unchanged transmittance wherever the solved sample permits it.
            let coverage = plate.w == 1 ? remaining
                : min(remaining, max(0, (residual.w - remaining * plate.w) / (1 - plate.w)))
            guard coverage > 0 else { return }
            residual -= plate * (remaining - coverage)
            residual.w = coverage
            contributions.add(owner: owner, Self.p3((residual + offset * coverage) * weight))
        }

        private static func p3(_ value: SIMD4<Double>) -> SIMD4<Float> {
            let rgb = SIMD3(Float(value.x), Float(value.y), Float(value.z))
            return SIMD4(LinearPhotoImage.fromLinearSRGB(rgb), Float(value.w))
        }
    }

    // All shading and spectral approximations here use extended linear sRGB, including negative
    // coordinates for photo colors outside sRGB. The framebuffer is extended linear Display P3.
    func trace(_ sample: SIMD2<Double>, background: SIMD4<Double>, depth: Double,
               capture: Bool = false, captureDepth: Bool = false,
               layers: inout LayerSample?, subject: UUID? = nil) -> (SIMD4<Double>, PhotoRayEvidence?, Float) {
        let direction = camera.direction(for: sample)
        let depthComponent = simd_dot(direction, camera.forward)
        var next: Path? = Path(ray: Ray(origin: camera.eye, direction: direction),
                               minimum: PhotoCameraGeometry.nearDepth / depthComponent, maximum: depth / depthComponent)
        var pending: [Path] = []
        var interfaces: [PhotoRayInterface] = []
        var reflections: [PhotoRayReflectionEvidence] = []
        var terminalOwner: UUID?
        var terminalPoint: Point?
        var terminalThroughput: Point?
        var keyShadow: PhotoDirectLightShadow?
        var receiverShadow: PhotoReceiverShadowEvidence?
        var membraneDistance = 0.0
        let base = background
        var lightChange = SIMD4<Double>.zero
        var firstSurfaceDepth = Float.infinity
        func recordVisibleSurface(at point: Point, interfaces: Int) {
            // Rejected masks and back faces never reach here. A blend or film contributes its
            // first camera-facing surface even when another object is visible through it.
            if captureDepth, interfaces == 0, firstSurfaceDepth == .infinity {
                firstSurfaceDepth = Float(simd_dot(point - camera.eye, camera.forward))
            }
        }

        func absorbWall(_ distance: Double, along path: inout Path) {
            guard path.wallCount > 0 else { return }
            path.membraneDistance += distance
            let before = path.throughput
            path.filter *= PhotoMembraneOptics.pathTransmission(distance: distance, absorption: path.wallAbsorption)
            lightChange += SIMD4(path.throughput - before, 0) * base
        }

        func limitAtPhoto(_ ray: Ray) -> Double {
            let forward = simd_dot(ray.direction, camera.forward)
            guard depth.isFinite, forward > 0 else { return .infinity }
            let startZ = simd_dot(ray.origin - camera.eye, camera.forward)
            let distance = (depth - startZ) / forward
            guard distance >= 0 else { return .infinity }
            // Use the sample's camera Z only within its pixel footprint. Do not
            // extend one measured surface across unrelated off-axis geometry.
            let stop = ray.origin + distance * ray.direction
            let pixel = camera.project(camera.viewPoint(stop - camera.eye))
            guard floor(pixel.x) == floor(sample.x), floor(pixel.y) == floor(sample.y) else { return .infinity }
            return distance
        }

        while var path = next {
            let primary = path.firstReflection == nil
            var earlierDepthWriters: [Int: Int] = [:]
            var nearerQueues: [UUID: Int] = [:]
            // Keep the legacy transmission-or-total-reflection path for geometry evidence.
            // Each path retains the original bound on trapped rays inside the shell.
            while path.interfaces < 24 && (path.weight >= Self.minimumBranchWeight || (capture && primary)) {
                let ray = path.ray
                // The two sides of a thin sheet share one specular lobe. A separate reflected scene ray
                // can see other objects, but the same balloon would contribute its approximate sheet twice.
                let reflector: UUID? = path.firstReflection == path.interfaces - 1 ? path.previous.flatMap { previous in
                    let surface = scene.surfaces[scene.triangles[previous].surface]
                    return surface.optics?.crystal != nil ? surface.owner : nil
                } : nil
                guard let hit = scene.nearest(ray, after: path.minimum, before: path.maximum,
                                              excluding: path.previous, passed: path.passed, subject: subject,
                                              crystalReflector: reflector) else {
                    if path.maximum.isFinite { absorbWall(path.maximum, along: &path) }
                    // Only a camera ray that actually reaches the original plate can composite a receiver shadow.
                    if subject == nil, primary, path.interfaces == 0, let shadow = photoShadow(at: sample, along: direction, depth: depth) {
                        lightChange += path.weight * SIMD4(shadow.linearMultiplier - 1, 0) * base
                        if capture { receiverShadow = shadow }
                        layers?.hasReceiverShadow = true
                    }
                    // An off-camera studio light is visible only if no actual object stopped this first specular ray.
                    if !path.maximum.isFinite, path.interfaces == 1, path.firstReflection == 0, let previous = path.previous,
                       let optics = scene.surfaceOptics(of: previous), optics.lightLobe != nil, optics.crystal == nil {
                        let reflected = camera.viewPoint(path.highlightDirection ?? ray.direction)
                        let radiance: Point
                        if let lighting {
                            radiance = lighting.lightReflection(towards: reflected, from: camera.viewPoint(ray.origin - camera.eye),
                                                                combine: optics.reflectionLobe)
                        } else {
                            let lobe = optics.reflectionLobe(emitter: 22)
                            radiance = Point(repeating: lobe == 22 ? PhotoLighting.Shading.softboxProfile(simd_dot(reflected, Self.light))
                                : PhotoLighting.Shading.lobeProfile(simd_dot(reflected, Self.light), exponent: lobe))
                        }
                        lightChange += SIMD4(path.throughput * radiance * base.w, 0)
                    }
                    break
                }
                let triangle = scene.triangles[hit.triangle]
                let surface = scene.surfaces[triangle.surface]
                let point = ray.origin + ray.direction * hit.intersection.distance
                let outward = surface.reversesWinding ? -triangle.normal : triangle.normal
                let entering = simd_dot(ray.direction, outward) < 0
                let opposing = entering ? outward : -outward
                absorbWall(max(0, hit.intersection.distance), along: &path)
                guard let optics = surface.optics else {
                    if let material = surface.material, let mesh = surface.attributedMesh {
                        // Rejected coverage continues along the same ray without taking the depth of the rear surface.
                        var visibleSide = entering || material.doubleSided
                        if visibleSide, path.interfaces == 0, material.toon?.writesTransparentDepth == true {
                            // Hits arrive nearest first. A nearer face from the same draw blocks
                            // this face only when its source order is earlier.
                            let previous = earlierDepthWriters[triangle.surface, default: .max]
                            visibleSide = triangle.sourceFace <= previous
                            if visibleSide {
                                earlierDepthWriters[triangle.surface] = triangle.sourceFace
                                if let actor = surface.owner, let queue = material.authorTransparentDepthQueue {
                                    // The ray walks near to far. Only a nearer draw with a lower
                                    // author queue can reject this draw from the same actor.
                                    visibleSide = queue <= nearerQueues[actor, default: queue]
                                    if visibleSide { nearerQueues[actor] = queue }
                                }
                            }
                        }
                        let shadows = visibleSide && path.interfaces == 0 && material.toon == nil && material.alphaMode != .blend
                            ? surfaceShadows(at: point, facing: opposing, hit: hit, incoming: ray, sample: sample, subject: subject) : nil
                        let shadow = shadows?.key
                        if visibleSide,
                           let sampled = materialSample(material, mesh: mesh, triangle: triangle,
                                                        weights: hit.intersection.barycentric, normals: surface.normals,
                                                        tangents: surface.tangents, at: point, facing: opposing, shadows: shadows) {
                            let alpha = Double(sampled.w)
                            if alpha > 0 {
                                recordVisibleSurface(at: point, interfaces: path.interfaces)
                                if layers != nil, path.interfaces == 0, let owner = surface.owner {
                                    if alpha == 1 { layers?.terminal = owner }
                                    else { layers?.blends.append(LayerHit(owner: owner, color: SIMD4<Double>(sampled))) }
                                }
                            }
                            if alpha == 1, path.weight == 1, path.interfaces == 0, !capture {
                                return (SIMD4<Double>(sampled), nil, firstSurfaceDepth)
                            }
                            let light = SIMD4(Double(sampled.x), Double(sampled.y), Double(sampled.z), 1)
                            lightChange += alpha * SIMD4(path.throughput, path.weight) * (light - base)
                            if capture {
                                if let first = path.firstReflection {
                                    reflections.append(PhotoRayReflectionEvidence(firstInterface: first, interfaceCount: path.interfaces,
                                        weight: alpha * path.weight, terminalObject: surface.owner, terminalPoint: point))
                                } else if terminalPoint == nil {
                                    terminalOwner = surface.owner
                                    terminalPoint = point
                                    terminalThroughput = alpha * path.throughput
                                    keyShadow = shadow
                                }
                            }
                            if alpha == 1 { break }
                            path.weight *= 1 - alpha
                        }
                        // Two-sided cloth often pairs each face with a coincident reversed copy. Rounding of
                        // the skinned single-precision vertices can put either copy first, as a rasterizer's
                        // depth test tolerates. Keep faces within that precision behind this point eligible,
                        // so a passed back face cannot hide its front twin, and skip faces already passed here.
                        let contact = 8 * Double(Float(max(1, simd_reduce_max(simd_abs(point)))).ulp)
                        if hit.intersection.distance > contact { path.passed.removeAll(keepingCapacity: true) }
                        path.passed.append(hit.triangle)
                        path.ray = Ray(origin: point, direction: ray.direction)
                        path.minimum = -contact
                        path.maximum -= hit.intersection.distance
                        path.previous = hit.triangle
                        continue
                    }
                    let shadows = path.interfaces == 0
                        ? surfaceShadows(at: point, facing: opposing, hit: hit, incoming: ray, sample: sample, subject: subject) : nil
                    let shadow = shadows?.key
                    recordVisibleSurface(at: point, interfaces: path.interfaces)
                    let pixel = shade(surface.color, facing: opposing, at: point, shadows: shadows)
                    if path.interfaces == 0 { layers?.terminal = surface.owner }
                    if path.interfaces == 0 && path.weight == 1 && !capture { return (pixel, nil, firstSurfaceDepth) }
                    if path.weight >= Self.minimumBranchWeight {
                        lightChange += SIMD4(path.throughput, path.weight) * (pixel - base)
                    }
                    if capture {
                        if let first = path.firstReflection {
                            reflections.append(PhotoRayReflectionEvidence(firstInterface: first, interfaceCount: path.interfaces,
                                weight: path.weight, terminalObject: surface.owner, terminalPoint: point))
                        } else if terminalPoint == nil {
                            terminalOwner = surface.owner
                            terminalPoint = point
                            terminalThroughput = path.throughput
                            keyShadow = shadow
                        }
                    }
                    break
                }

                recordVisibleSurface(at: point, interfaces: path.interfaces)
                if path.interfaces == 0 { layers?.terminal = surface.owner }
                if let role = surface.hRole(for: triangle.sourceFace) {
                    let roundoff = 64 * max(1, simd_reduce_max(simd_abs(point))).ulp
                    if role != .innerControl {
                        let normal = hNormal(triangle, weights: hit.intersection.barycentric,
                                             normals: surface.normals, opposing: opposing)
                        let cosine = simd_dot(ray.direction, normal)
                        let h = surface.sheetLobes(optics, cosine: cosine, role: role, triangle: triangle,
                                                   weights: hit.intersection.barycentric)
                        let geometricCosine = simd_dot(ray.direction, opposing)
                        let smooth = ray.direction - 2 * cosine * normal
                        let sceneReflection = simd_dot(smooth, opposing) > 0
                            ? simd_normalize(smooth) : simd_normalize(ray.direction - 2 * geometricCosine * opposing)
                        let crystal = optics.crystal != nil
                        if crystal {
                            // Evaluate the reflection of the lamp at either sheet. A ray grazing a curved
                            // edge must not switch the finite-sized lamp on and off at a triangle boundary.
                            let reflected = camera.viewPoint(smooth)
                            let radiance = lighting?.lightReflection(towards: reflected, from: camera.viewPoint(point - camera.eye),
                                                                     crystal: true, combine: optics.reflectionLobe)
                                ?? Point(repeating: PhotoCrystalLatex.keyReflection(towards: reflected, light: Self.light))
                            lightChange += SIMD4(h.gloss * path.throughput * radiance * base.w, 0)
                        }
                        if capture && primary {
                            interfaces.append(PhotoRayInterface(point: point, incident: ray.direction, outgoing: ray.direction,
                                fromIOR: 1, toIOR: 1, reflected: false, incidenceCosine: abs(cosine),
                                fresnelReflectance: h.gloss, reflectedDirection: sceneReflection))
                        }
                        if path.weight * h.gloss >= Self.minimumBranchWeight {
                            var reflected = path
                            reflected.ray = Ray(origin: point, direction: sceneReflection)
                            reflected.minimum = roundoff
                            reflected.maximum = limitAtPhoto(reflected.ray)
                            reflected.previous = hit.triangle
                            reflected.passed = []
                            reflected.firstReflection = path.firstReflection ?? path.interfaces
                            reflected.interfaces += 1
                            reflected.weight *= h.gloss
                            pending.append(reflected)
                        }
                        if h.diffuse > 0 {
                            lightChange += SIMD4(h.diffuse * path.throughput, h.diffuse * path.weight) *
                                (hDiffuse(h.diffuseRGB, facing: normal, at: point) - base)
                        }
                        path.weight *= h.through
                        let uncoloured = path.throughput
                        path.filter *= h.tint
                        lightChange += SIMD4(path.throughput - uncoloured, 0) * base
                        path.membraneDistance += h.distance
                    }
                    // Inner control keeps the original geometry and depth but adds no optical layer.
                    path.ray = Ray(origin: point, direction: ray.direction)
                    path.minimum = roundoff
                    path.maximum -= hit.intersection.distance
                    path.previous = hit.triangle
                    path.passed = []
                    path.interfaces += 1
                    continue
                }
                if let film = optics.filmThickness {
                    // A thin film bends the ray twice in opposite directions. It leaves parallel to the incident ray.
                    let scatter = dielectricDirections(ray.direction, triangle: triangle, weights: hit.intersection.barycentric,
                                                       normals: surface.normals, opposing: opposing, ratio: 1 / optics.ior)
                    let reflectance = Self.slabReflectance(scatter.reflectance)
                    if capture && primary {
                        interfaces.append(PhotoRayInterface(point: point, incident: ray.direction, outgoing: ray.direction,
                            fromIOR: 1, toIOR: 1, reflected: false, incidenceCosine: scatter.cosine,
                            fresnelReflectance: reflectance, reflectedDirection: scatter.reflected))
                    }
                    let roundoff = 64 * max(1, simd_reduce_max(simd_abs(point))).ulp
                    // Faces passed at an earlier point stay behind the film; its reflection may still meet them.
                    path.passed = []
                    let reflectedWeight = path.weight * reflectance
                    if reflectedWeight >= Self.minimumBranchWeight {
                        var reflected = path
                        reflected.ray = Ray(origin: point, direction: glossyReflection(
                            ray.direction, mirror: scatter.reflected, normal: scatter.normal, alpha: optics.roughnessAlpha,
                            sample: sample, interface: path.interfaces))
                        reflected.minimum = roundoff
                        reflected.maximum = limitAtPhoto(reflected.ray)
                        reflected.previous = hit.triangle
                        reflected.weight = reflectedWeight
                        reflected.interfaces += 1
                        reflected.firstReflection = path.firstReflection ?? path.interfaces
                        if optics.roughnessAlpha > 0 { reflected.highlightDirection = scatter.reflected }
                        pending.append(reflected)
                    }
                    path.weight -= reflectedWeight
                    if optics.surfaceShare > 0 {
                        let surfaceWeight = path.weight * optics.surfaceShare
                        let diffuse = surfaceLight(optics.surfaceAlbedo, facing: scatter.normal, at: point)
                        lightChange += SIMD4(surfaceWeight * path.filter, surfaceWeight) * (diffuse - base)
                        path.weight -= surfaceWeight
                    }
                    if optics.absorptionPerMetre != .zero {
                        let length = film / Self.filmCosine(scatter)
                        path.membraneDistance += length
                        let before = path.throughput
                        path.filter *= PhotoMembraneOptics.pathTransmission(distance: length, absorption: optics.absorptionPerMetre)
                        lightChange += SIMD4(path.throughput - before, 0) * base
                    }
                    path.ray = Ray(origin: point, direction: ray.direction)
                    path.minimum = roundoff
                    path.maximum -= hit.intersection.distance
                    path.previous = hit.triangle
                    path.interfaces += 1
                    continue
                }
                let from = entering ? 1 : optics.ior
                let to = entering ? optics.ior : 1
                let scatter = dielectricDirections(ray.direction, triangle: triangle, weights: hit.intersection.barycentric,
                                                   normals: surface.normals, opposing: opposing, ratio: from / to)
                if capture && primary {
                    interfaces.append(PhotoRayInterface(point: point, incident: ray.direction, outgoing: scatter.continuation,
                        fromIOR: from, toIOR: to, reflected: scatter.transmitted == nil, incidenceCosine: scatter.cosine,
                        fresnelReflectance: scatter.reflectance, reflectedDirection: scatter.reflected))
                }
                // Reject numerical re-hits without shifting either wall's physical intersection.
                path.minimum = 64 * max(1, simd_reduce_max(simd_abs(point))).ulp
                path.previous = hit.triangle
                path.passed = []
                path.interfaces += 1
                if let transmitted = scatter.transmitted {
                    let reflectedWeight = path.weight * scatter.reflectance
                    if reflectedWeight >= Self.minimumBranchWeight {
                        var reflected = path
                        reflected.ray = Ray(origin: point, direction: glossyReflection(
                            ray.direction, mirror: scatter.reflected, normal: scatter.normal, alpha: optics.roughnessAlpha,
                            sample: sample, interface: path.interfaces))
                        reflected.maximum = limitAtPhoto(reflected.ray)
                        reflected.weight = reflectedWeight
                        reflected.firstReflection = path.firstReflection ?? (path.interfaces - 1)
                        if optics.roughnessAlpha > 0 { reflected.highlightDirection = scatter.reflected }
                        pending.append(reflected)
                    }
                    path.weight -= reflectedWeight
                    if optics.absorbsBetweenWalls {
                        path.wallCount = max(0, path.wallCount + (entering ? 1 : -1))
                        if entering { path.wallAbsorption = optics.absorptionPerMetre }
                    }
                    if entering && optics.surfaceShare > 0 {
                        // Only the energy that did not reflect specularly can scatter at the surface or enter the wall.
                        let surfaceWeight = path.weight * surface.surfaceShare(optics, triangle, hit.intersection.barycentric)
                        let diffuse = surfaceLight(optics.surfaceAlbedo, facing: scatter.normal, at: point)
                        lightChange += SIMD4(surfaceWeight * path.filter, surfaceWeight) * (diffuse - base)
                        path.weight -= surfaceWeight
                    }
                    path.ray = Ray(origin: point, direction: transmitted)
                } else {
                    path.ray = Ray(origin: point, direction: scatter.reflected)
                }
                path.maximum = limitAtPhoto(path.ray)
            }
            if primary { membraneDistance = path.membraneDistance }
            next = pending.popLast()
        }

        let hasEvidence = capture && (!interfaces.isEmpty || terminalPoint != nil || receiverShadow != nil)
        let evidence = hasEvidence ? PhotoRayEvidence(interfaces: interfaces, terminalObject: terminalOwner,
            terminalPoint: terminalPoint,
            terminalProjection: terminalPoint.map { camera.project(camera.viewPoint($0 - camera.eye)) / camera.dimensions },
            terminalThroughput: terminalThroughput, membraneDistance: membraneDistance,
            reflections: reflections, keyShadow: keyShadow, receiverShadow: receiverShadow) : nil
        // On a miss there is no off-axis photo geometry. Leave that energy at the original plate color.
        return (base + lightChange, evidence, firstSurfaceDepth)
    }
}

private struct PhotoRayRows: Sendable {
    let first: Int
    let pixels: LinearPhotoImage
    let virtualDepth: [Float]
    let rays: [Int: PhotoRayEvidence]
    let layers: PhotoLayerPixels?
    let plateCorrections: [Int: SIMD4<Float>]
}

/// Camera samples per pixel on each tier. Saving renders with the standard tier.
func photoSampleOffsets(_ quality: PhotoPreviewQuality) -> [SIMD2<Double>] {
    switch quality {
    case .standard: PhotoOcclusionSampling.offsets
    case .balanced: [[0.25, 0.25], [0.75, 0.75]]
    case .fast: [[0.5, 0.5]]
    }
}

func renderPhotoTransmission(
    _ objects: [PhotoObject], membranes: [UUID: PhotoObjectMaterial], camera: WorkspaceCamera, photo: FixedCameraPhoto,
    depthScale: Float?, width: Int, height: Int, captureEvidence: Bool, lighting: PhotoLighting?,
    receiver: PhotoShadowReceiver? = nil, membraneShadows: Bool = false, keyLightArea: PhotoKeyLightArea = .init(),
    captureDepth: Bool = false, intrinsics: PhotoIntrinsics? = nil, editingQuality: PhotoPreviewQuality = .standard,
    sceneCache: PhotoRaySceneCache? = nil, depthEdges: PhotoOcclusionSampling.EdgeFlags? = nil,
    layerCapture: PhotoLayerCapture? = nil, preparedBackground: LinearPhotoImage? = nil,
    occlusionMatte: PhotoOcclusionRefinement? = nil
) async throws -> (LinearPhotoImage, PhotoTransmissionEvidence?, PhotoFrameDepth?) {
    let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: intrinsics ?? photo.depth?.intrinsics,
                                           width: width, height: height)
    let objects = photoObjectsWithOutlines(objects, frame: geometry)
    // BX-41: trace on the GPU whenever the frame needs no per-ray evidence; PSD layers are recorded there too (BB-D29).
    if let gpu = PhotoGPU.route(captureEvidence: captureEvidence, objects: objects) {
        do {
            return try await gpu.renderTransmission(
                objects, membranes: membranes, camera: camera, geometry: geometry, photo: photo, depthScale: depthScale,
                width: width, height: height, lighting: lighting, receiver: receiver, membraneShadows: membraneShadows,
                keyLightArea: keyLightArea, captureDepth: captureDepth, intrinsics: intrinsics, editingQuality: editingQuality,
                sceneCache: sceneCache, depthEdges: depthEdges, preparedBackground: preparedBackground,
                occlusionMatte: occlusionMatte, layerCapture: layerCapture)
        } catch let error as CancellationError {
            throw error
        } catch {
            // A frame nobody waits for any more is not traced again on the CPU, whatever stopped the GPU.
            try Task.checkCancellation()
            PhotoGPU.log("CPU: the GPU frame failed: \(error.localizedDescription)")
        }
    }
    let scene = try sceneCache?.prepare(objects, membranes: membranes) ?? PhotoRayScene(objects, membranes: membranes)
    let tracer = PhotoRayTracer(scene: scene, camera: geometry,
                                lighting: lighting.map { PhotoLighting.Shading($0, camera: geometry) }, receiver: receiver,
                                membraneShadows: membraneShadows && !membranes.isEmpty,
                                keyLightArea: keyLightArea, focus: Point(camera.focus), shadowQuality: editingQuality)
    let background = try preparedBackground ?? LinearPhotoImage(photo.color, width: width, height: height)
    let occlusion = PhotoOcclusionSampling(map: photo.depth, scale: depthScale, width: width, height: height, edges: depthEdges)
    // Restrict where preview rays start. Each traced sample can still follow
    // reflections, transmissions, and finite light rays throughout the scene.
    let restrictRays = editingQuality != .standard && !captureEvidence
    let projected = restrictRays || occlusion != nil ? scene.affectedRayRegion(in: geometry, receiver: receiver) : nil
    let region = restrictRays ? projected : nil
    let columns = region?.columns ?? 0..<width
    let sampleRows = region?.rows ?? 0..<height
    let copiesPlate = columns.count < width || sampleRows.count < height
    let offsets = photoSampleOffsets(editingQuality)
    let workers = ProcessInfo.processInfo.activeProcessorCount
    let rowsPerWorker = max(1, (sampleRows.count + workers - 1) / workers)
    return try await withThrowingTaskGroup(of: PhotoRayRows.self) { group in
        for first in stride(from: sampleRows.lowerBound, to: sampleRows.upperBound, by: rowsPerWorker) {
            group.addTask {
                let end = min(first + rowsPerWorker, sampleRows.upperBound)
                // Preserve the plate on either side of the projection in these rows.
                var pixels = columns.count < width ? background.copyingRows(first..<end)
                    : LinearPhotoImage(width: width, height: end - first)
                var virtualDepth = captureDepth ? [Float](repeating: .infinity, count: width * (end - first)) : []
                var rays: [Int: PhotoRayEvidence] = [:]
                var layers = layerCapture.map { _ in PhotoLayerPixels(count: width * (end - first)) }
                var plateCorrections: [Int: SIMD4<Float>] = [:]
                var contributions: [PhotoLayerContribution] = []
                for y in first..<end {
                    try Task.checkCancellation()
                    for x in columns {
                        let index = y * width + x
                        let point = SIMD2(Double(x), Double(y))
                        let plate = background[index]
                        func linear(_ pixel: SIMD4<Float>) -> SIMD4<Double> {
                            let rgb = LinearPhotoImage.toLinearSRGB(SIMD3(pixel.x, pixel.y, pixel.z))
                            return SIMD4(Point(rgb), Double(pixel.w))
                        }
                        let base = linear(plate)
                        let centerLimit: Double
                        if let depthScale, let sample = photo.depth?.value(x: x, y: y, colorWidth: width, colorHeight: height) {
                            centerLimit = Double(depthScale) * Double(sample)
                        } else {
                            centerLimit = .infinity
                        }
                        let photoDepth = Float(centerLimit)
                        let canRefine = projected.map { $0.columns.contains(x) && $0.rows.contains(y) } ?? true
                        let flags = canRefine ? occlusion?.flags(x: x, y: y) ?? 0 : 0
                        let sampler = flags == 0 ? nil : occlusion
                        let guide = sampler?.guide(x: x, y: y, color: background, flags: flags)
                        var sum = SIMD4<Double>.zero
                        var nearest = Float.infinity
                        var nearestPhoto = Float.infinity
                        let local = index - first * width
                        contributions.removeAll(keepingCapacity: true)
                        func trace(_ sample: SIMD2<Double>, _ input: SIMD4<Double>, _ limit: Double, weight: Double)
                            -> (SIMD4<Double>, PhotoRayEvidence?, Float) {
                            var rayLayers: PhotoRayTracer.LayerSample? = layerCapture == nil ? nil : .init()
                            let shading = tracer.trace(sample, background: input, depth: limit,
                                                       captureDepth: captureDepth, layers: &rayLayers)
                            if let layerCapture, let rayLayers {
                                rayLayers.accumulate(color: shading.0, plate: input, referencePlate: base,
                                                     capture: layerCapture, weight: weight / Double(offsets.count),
                                                     into: &contributions)
                            }
                            return shading
                        }
                        for offset in offsets {
                            let sample = point + offset
                            if let guide {
                                var result = base
                                if guide.nearCoverage > 0 {
                                    let input = guide.nearCoverage == 1 ? base : linear(guide.nearColor)
                                    let limit = guide.nearDepth == photoDepth ? centerLimit : Double(guide.nearDepth)
                                    let shading = trace(sample, input, limit, weight: Double(guide.nearCoverage))
                                    result += Double(guide.nearCoverage) * (shading.0 - input)
                                    nearest = min(nearest, shading.2)
                                    nearestPhoto = min(nearestPhoto, guide.nearDepth)
                                }
                                if guide.farCoverage > 0 {
                                    let input = guide.farCoverage == 1 ? base : linear(guide.farColor)
                                    let limit = guide.farDepth == photoDepth ? centerLimit : Double(guide.farDepth)
                                    let shading = trace(sample, input, limit, weight: Double(guide.farCoverage))
                                    result += Double(guide.farCoverage) * (shading.0 - input)
                                    nearest = min(nearest, shading.2)
                                    nearestPhoto = min(nearestPhoto, guide.farDepth)
                                }
                                sum += result
                            } else {
                                let depth = sampler?.depth(at: sample, fallback: photoDepth) ?? photoDepth
                                let limit = depth == photoDepth ? centerLimit : Double(depth)
                                let shading = trace(sample, base, limit, weight: 1)
                                sum += shading.0
                                nearest = min(nearest, shading.2)
                                nearestPhoto = min(nearestPhoto, depth)
                            }
                        }
                        if captureDepth {
                            let visible = occlusion == nil ? nearest
                                : (nearest.isFinite ? min(nearest, nearestPhoto) : photoDepth)
                            virtualDepth[index - first * width] = visible
                        }
                        let average = sum / Double(offsets.count)
                        if average == base {
                            pixels[index - first * width] = plate
                        } else {
                            let rgb = SIMD3(Float(average.x), Float(average.y), Float(average.z))
                            pixels[index - first * width] = SIMD4(LinearPhotoImage.fromLinearSRGB(rgb), Float(average.w))
                        }
                        if layerCapture != nil {
                            layers?.record(local, contributions: contributions)
                            if plate.w < 1 {
                                let covered = contributions.reduce(SIMD4<Float>.zero) { $0 + $1.value }
                                let remaining = 1 - covered.w
                                if remaining > 0 {
                                    let solved = (pixels[local] - covered) / remaining
                                    if solved != plate { plateCorrections[index] = solved }
                                }
                            }
                        }
                        if captureEvidence {
                            var noLayers: PhotoRayTracer.LayerSample?
                            let center = point + SIMD2(repeating: 0.5)
                            let guidedDepth = guide.map { $0.nearCoverage >= 0.5 ? $0.nearDepth : $0.farDepth }
                            let depth = guidedDepth ?? sampler?.depth(at: center, fallback: photoDepth) ?? photoDepth
                            let limit = depth == photoDepth ? centerLimit : Double(depth)
                            rays[index] = tracer.trace(center, background: base, depth: limit, capture: true, layers: &noLayers).1
                        }
                    }
                }
                return PhotoRayRows(first: first, pixels: pixels, virtualDepth: virtualDepth, rays: rays,
                                    layers: layers, plateCorrections: plateCorrections)
            }
        }
        var result = copiesPlate ? background : LinearPhotoImage(width: width, height: height)
        var virtualDepth = captureDepth ? [Float](repeating: .infinity, count: width * height) : []
        var rays: [Int: PhotoRayEvidence] = [:]
        var layers = layerCapture.map { _ in PhotoLayerPixels(count: width * height) }
        var layeredPlate = layerCapture == nil ? nil : background
        for try await rows in group {
            if let rowLayers = rows.layers { layers?.copy(rowLayers, at: rows.first * width) }
            for (index, color) in rows.plateCorrections { layeredPlate?[index] = color }
            result.copyRows(from: rows.pixels, at: rows.first)
            if captureDepth {
                let start = rows.first * width
                virtualDepth.replaceSubrange(start..<(start + rows.virtualDepth.count), with: rows.virtualDepth)
            }
            if captureEvidence { rays.merge(rows.rays, uniquingKeysWith: { _, later in later }) }
        }
        // BX-39: soften the occlusion where the photo's occluder is out of focus, then apply painted masks.
        // Only the changed pixels are traced again, without the photo's depth limit.
        if let refinement = occlusionMatte, refinement.isActive {
            try Task.checkCancellation()
            let projectionIntrinsics = intrinsics ?? photo.depth?.intrinsics
            let surface = try projectPhotoObjects(objects, camera: camera, intrinsics: projectionIntrinsics,
                                                  width: width, height: height)
            let objectDepth = try photoOcclusionObjectDepths(objects, masks: refinement.paintedMasks, camera: camera,
                                                             intrinsics: projectionIntrinsics, width: width, height: height)
            let photograph = PhotoOcclusionRefinement.Photograph(width: width, height: height, photo: photo,
                                                                 depthScale: depthScale, plate: background)
            if let matte = refinement.matte(photograph: photograph, virtualDepth: surface.nearestVirtualDepth,
                                            objectDepth: objectDepth) {
                try Task.checkCancellation()
                matte.apply(to: &result, plate: background, layers: &layers, depth: &virtualDepth,
                            photograph: photograph) { pixel in
                    let plate = background[pixel]
                    let rgb = LinearPhotoImage.toLinearSRGB(SIMD3(plate.x, plate.y, plate.z))
                    let base = SIMD4(Point(rgb), Double(plate.w))
                    let point = SIMD2(Double(pixel % width), Double(pixel / width))
                    var sum = SIMD4<Double>.zero
                    var contributions: [PhotoLayerContribution] = []
                    var nearest = Float.infinity
                    for offset in offsets {
                        var rayLayers: PhotoRayTracer.LayerSample? = layerCapture == nil ? nil : .init()
                        let shading = tracer.trace(point + offset, background: base, depth: .infinity,
                                                   captureDepth: captureDepth, layers: &rayLayers)
                        if let layerCapture, let rayLayers {
                            rayLayers.accumulate(color: shading.0, plate: base, referencePlate: base, capture: layerCapture,
                                                 weight: 1 / Double(offsets.count), into: &contributions)
                        }
                        sum += shading.0
                        nearest = min(nearest, shading.2)
                    }
                    let average = sum / Double(offsets.count)
                    let color = SIMD3(Float(average.x), Float(average.y), Float(average.z))
                    return .init(color: SIMD4(LinearPhotoImage.fromLinearSRGB(color), Float(average.w)),
                                 contributions: contributions, depth: nearest)
                }
            }
        }
        let depth = captureDepth ? try PhotoFrameDepth.composited(photo: photo, depthScale: depthScale, width: width,
                                                                   height: height, virtualDepth: virtualDepth,
                                                                   resolvedPhotoRegion: occlusion == nil ? nil : (columns, sampleRows)) : nil
        if let layerCapture, let layers, let layeredPlate {
            let registered = try depth ?? PhotoFrameDepth.composited(photo: photo, depthScale: depthScale,
                width: width, height: height, virtualDepth: virtualDepth,
                resolvedPhotoRegion: occlusion == nil ? nil : (columns, sampleRows), retainVirtualDepth: true)
            let bounds = try scene.editableSourceBounds(in: geometry)
            let sources = PhotoLayerSources(bounds: bounds) { subject, region, needsSource, emit in
                try tracer.traceLayerSource(subject, region: region, offsets: offsets, needsSource: needsSource, emit: emit)
            }
            layerCapture.result.withLock {
                $0 = .init(pixels: layers, background: layeredPlate, depth: registered, sources: sources)
            }
        }
        return (result, captureEvidence ? PhotoTransmissionEvidence(width: width, height: height, rays: rays) : nil, depth)
    }
}

extension PhotoRayTracer {
    /// A PSD layer's own source pixels (`PhotoLayerSources.visit`): the subject alone over transparency, without the
    /// photo's depth or receiver, averaged over the frame's samples.
    func traceLayerSource(_ subject: UUID, region: PhotoPixelBounds, offsets: [SIMD2<Double>],
                          needsSource: (Int, Int) -> Bool, emit: (Int, Int, SIMD4<Float>) -> Void) throws {
        var noLayers: LayerSample?
        for y in region.top..<region.bottom {
            try Task.checkCancellation()
            for x in region.left..<region.right where needsSource(x, y) {
                let point = SIMD2(Double(x), Double(y))
                var sum = SIMD4<Double>.zero
                for offset in offsets {
                    sum += trace(point + offset, background: .zero, depth: .infinity, layers: &noLayers, subject: subject).0
                }
                let average = SIMD4<Float>(sum / Double(offsets.count))
                emit(x, y, SIMD4(LinearPhotoImage.fromLinearSRGB(SIMD3(average.x, average.y, average.z)), average.w))
            }
        }
    }
}

/// Shadows for the lightweight preview. Each shadow-casting light is ray traced against the same scene as the
/// photoreal renderer with one hard-shadow ray per light, from a coarse grid of the opaque raster. Cells with
/// matching corners on continuous depth are interpolated; the rest trace each pixel.
/// The ratio of shadowed to open light scales the preview color. Transparent fragments and the photo plate are unchanged.
func previewShadowedSurface(_ surface: ProjectedSurface, objects: [PhotoObject], camera: WorkspaceCamera,
                            intrinsics: PhotoIntrinsics?, width: Int, height: Int, lighting: PhotoLighting,
                            sceneCache: PhotoRaySceneCache?) throws -> ProjectedSurface {
    guard surface.cameraDepth.count == width * height, surface.color.width == width else { return surface }
    let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: intrinsics, width: width, height: height)
    let shading = PhotoLighting.Shading(lighting, camera: geometry)
    let casters = shading.emitters.indices.filter { shading.emitters[$0].castsShadows }
    guard shading.hasKeyLight || !casters.isEmpty else { return surface }
    let scene = try sceneCache?.prepare(objects, membranes: [:]) ?? PhotoRayScene(objects, membranes: [:])
    guard !scene.triangles.isEmpty else { return surface }
    let depth = surface.cameraDepth

    @Sendable func valid(_ x: Int, _ y: Int) -> Float? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let value = depth[y * width + x]
        return value.isFinite && value > 0 ? value : nil
    }
    @Sendable func position(_ x: Int, _ y: Int, _ z: Float) -> Point {
        let direction = geometry.direction(for: SIMD2(Double(x) + 0.5, Double(y) + 0.5))
        return geometry.eye + Double(z) / simd_dot(direction, geometry.forward) * direction
    }
    @Sendable func factor(_ x: Int, _ y: Int) -> Point? {
        guard let z = valid(x, y) else { return nil }
        let point = position(x, y, z)
        // Normals from neighbouring depth on the same surface. Silhouettes face the camera.
        func neighbour(_ dx: Int, _ dy: Int) -> Point? {
            for sign in [1, -1] {
                if let other = valid(x + sign * dx, y + sign * dy), abs(other - z) < 0.05 * z {
                    return Double(sign) * (position(x + sign * dx, y + sign * dy, other) - point)
                }
            }
            return nil
        }
        let towardEye = simd_normalize(geometry.eye - point)
        var normal = towardEye
        if let du = neighbour(1, 0), let dv = neighbour(0, 1) {
            let cross = simd_cross(du, dv)
            if simd_length_squared(cross) > 0 {
                normal = simd_normalize(cross)
                if simd_dot(normal, towardEye) < 0 { normal = -normal }
            }
        }
        let open = shading.linearColor(.one, facing: geometry.viewPoint(normal), at: geometry.viewPoint(point - geometry.eye))
        let roundoff = 2e-3 * Double(z)
        let origin = point + roundoff * normal + 0.5 * roundoff * towardEye
        var blocked = Point.zero
        func occluded(_ direction: Point, before maximum: Double) -> Bool {
            scene.nearest(Ray(origin: origin, direction: direction), after: roundoff, before: maximum,
                          excluding: nil, query: .opaqueShadow) != nil
        }
        if shading.hasKeyLight {
            let cosine = simd_dot(normal, shading.worldDirection)
            if cosine > 0, occluded(shading.worldDirection, before: .infinity) { blocked += shading.keyRadiance * cosine }
        }
        for index in casters {
            let emitter = shading.emitters[index]
            let incidence = emitter.incidence(atWorld: origin)
            let cosine = simd_dot(normal, incidence.direction)
            guard cosine > 0, incidence.scale > 0 else { continue }
            if occluded(incidence.direction, before: incidence.distance - roundoff) {
                blocked += emitter.radiance * incidence.scale * cosine
            }
        }
        guard blocked != .zero else { return .one }
        return SIMD3(open.x > 0 ? max(0, open.x - blocked.x) / open.x : 1, open.y > 0 ? max(0, open.y - blocked.y) / open.y : 1,
                     open.z > 0 ? max(0, open.z - blocked.z) / open.z : 1)
    }

    let step = 3
    let columns = (width - 1) / step + 2, rows = (height - 1) / step + 2
    var nodes = [Point?](repeating: nil, count: columns * rows)
    nodes.withUnsafeMutableBufferPointer { buffer in
        let output = UncheckedSendableBuffer(buffer)
        DispatchQueue.concurrentPerform(iterations: rows) { row in
            for column in 0..<columns {
                output.buffer[row * columns + column] = factor(min(column * step, width - 1), min(row * step, height - 1))
            }
        }
    }
    try Task.checkCancellation()
    let grid = nodes
    // Interpolate inside cells whose corners agree. A cell that straddles a shadow edge or a depth
    // discontinuity traces its own pixels, so edges stay as sharp as the raster.
    var factors = [SIMD3<Float>](repeating: .one, count: width * height)
    factors.withUnsafeMutableBufferPointer { buffer in
        let output = UncheckedSendableBuffer(buffer)
        DispatchQueue.concurrentPerform(iterations: height) { y in
            let row = y / step
            let fy = Double(y - row * step) / Double(step)
            for x in 0..<width {
                guard let z = valid(x, y) else { continue }
                let column = x / step
                let fx = Double(x - column * step) / Double(step)
                var sum = Point.zero
                var weight = 0.0
                var corners: [Point] = []
                corners.reserveCapacity(4)
                var complete = true
                for (dc, dr, w) in [(0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)), (0, 1, (1 - fx) * fy), (1, 1, fx * fy)] {
                    let nodeX = min((column + dc) * step, width - 1), nodeY = min((row + dr) * step, height - 1)
                    guard let value = grid[(row + dr) * columns + column + dc], let nodeDepth = valid(nodeX, nodeY),
                          abs(nodeDepth - z) < 0.03 * z else {
                        complete = false
                        continue
                    }
                    corners.append(value)
                    sum += w * value
                    weight += w
                }
                let uniform = complete && corners.allSatisfy { simd_reduce_max(simd_abs($0 - corners[0])) < 0.02 }
                let shadow = uniform && weight > 0 ? sum / weight : factor(x, y) ?? .one
                output.buffer[y * width + x] = SIMD3<Float>(shadow)
            }
        }
    }
    try Task.checkCancellation()
    var color = surface.color
    for index in factors.indices where factors[index] != .one {
        let pixel = color[index]
        let rgb = LinearPhotoImage.toLinearSRGB(SIMD3(pixel.x, pixel.y, pixel.z)) * factors[index]
        color[index] = SIMD4(LinearPhotoImage.fromLinearSRGB(rgb), pixel.w)
    }
    return ProjectedSurface(color: color, cameraDepth: surface.cameraDepth, fragments: surface.fragments,
                            owners: surface.owners, layerSources: surface.layerSources)
}

struct UncheckedSendableBuffer<Element>: @unchecked Sendable {
    let buffer: UnsafeMutableBufferPointer<Element>
    init(_ buffer: UnsafeMutableBufferPointer<Element>) { self.buffer = buffer }
}
