import Foundation
import ImageIO
import simd
import Synchronization

func workspaceOrientation(_ degrees: SIMD3<Float>) -> simd_quatf {
    let radians = degrees * (.pi / 180)
    let x = simd_quatf(angle: radians.x, axis: [1, 0, 0])
    let y = simd_quatf(angle: radians.y, axis: [0, 1, 0])
    let z = simd_quatf(angle: radians.z, axis: [0, 0, 1])
    return z * y * x
}

struct WorkspaceCamera: Equatable, Sendable {
    var focus: SIMD3<Float> = [0, 1, 0]
    var yaw: Float = 0.57
    var tilt: Float = 0.31
    var distance: Float = 4.7
    var observationPivot: SIMD3<Float>? = nil
    var equivalentFocalLengthMM: Double? = nil
    static let fieldOfViewDegrees: Float = 38
    static let equivalentFocalLengthRange = 1.0...Double(UInt16.max)
    private static let fullFrameDiagonalMM = hypot(36.0, 24.0)

    static func isValidEquivalentFocalLength(_ focalLength: Double) -> Bool {
        equivalentFocalLengthRange.contains(focalLength)
    }

    static func equivalentFocalLengthMM(verticalFieldOfViewDegrees degrees: Double, aspectRatio: Double) -> Double? {
        guard degrees.isFinite, degrees > 0, degrees < 180, aspectRatio.isFinite, aspectRatio > 0 else { return nil }
        let sensorHeight = fullFrameDiagonalMM / hypot(1, aspectRatio)
        let focal = (sensorHeight * 0.5) / tan(degrees * .pi / 360)
        // An angle computed from an endpoint can be a few ulps beyond it on inversion.
        let lower = equivalentFocalLengthRange.lowerBound, upper = equivalentFocalLengthRange.upperBound
        if abs(focal - lower) <= 32 * lower.ulp { return lower }
        if abs(focal - upper) <= 32 * upper.ulp { return upper }
        return isValidEquivalentFocalLength(focal) ? focal : nil
    }

    func verticalFieldOfViewDegrees(aspectRatio: Double) -> Double {
        guard let focal = equivalentFocalLengthMM, Self.isValidEquivalentFocalLength(focal) else {
            return Double(Self.fieldOfViewDegrees)
        }
        let aspect = aspectRatio.isFinite && aspectRatio > 0 ? aspectRatio : 1
        let sensorHeight = Self.fullFrameDiagonalMM / hypot(1, aspect)
        return 2 * atan((sensorHeight * 0.5) / focal) * 180 / .pi
    }

    static func intrinsics(equivalentFocalLengthMM focal: Double, width: Int, height: Int) -> PhotoIntrinsics? {
        guard isValidEquivalentFocalLength(focal), width > 0, height > 0 else { return nil }
        let diagonal = hypot(Double(width), Double(height))
        let normalized = SIMD2(Float(focal * (diagonal / Double(width)) / fullFrameDiagonalMM),
                               Float(focal * (diagonal / Double(height)) / fullFrameDiagonalMM))
        guard normalized.x.isFinite, normalized.y.isFinite, normalized.x > 0, normalized.y > 0 else { return nil }
        return PhotoIntrinsics(focal: normalized, center: .init(repeating: 0.5))
    }

    var eye: SIMD3<Float> {
        focus + distance * orbitDirection
    }

    var orbitDirection: SIMD3<Float> {
        [sin(yaw) * cos(tilt), sin(tilt), cos(yaw) * cos(tilt)]
    }
}

struct PhotoIntrinsics: Sendable {
    // Each component is normalized by its image dimension. The origin is the top left.
    let focal: SIMD2<Float>
    let center: SIMD2<Float>
    let screenOrientation: CGImagePropertyOrientation

    init(focal: SIMD2<Float>, center: SIMD2<Float>) {
        self.init(focal: focal, center: center, screenOrientation: .up)
    }

    init(focal: SIMD2<Float>, center: SIMD2<Float>, screenOrientation: CGImagePropertyOrientation) {
        self.focal = focal
        self.center = center
        self.screenOrientation = screenOrientation
    }
}

extension CGImagePropertyOrientation {
    // Image offsets have a top-left origin and are relative to the principal point.
    func orientPhotoOffset(_ offset: SIMD2<Double>) -> SIMD2<Double> {
        switch self {
        case .up: offset
        case .upMirrored: [-offset.x, offset.y]
        case .down: -offset
        case .downMirrored: [offset.x, -offset.y]
        case .leftMirrored: [offset.y, offset.x]
        case .right: [-offset.y, offset.x]
        case .rightMirrored: [-offset.y, -offset.x]
        case .left: [offset.y, -offset.x]
        @unknown default: offset
        }
    }

    var inversePhotoOrientation: Self {
        switch self {
        case .right: .left
        case .left: .right
        default: self
        }
    }

    func followedByPhotoOrientation(_ next: Self) -> Self {
        if self == .up { return next }
        if next == .up { return self }
        // Both basis vectors uniquely identify each EXIF rotation or reflection.
        let x = next.orientPhotoOffset(orientPhotoOffset([1, 0]))
        let y = next.orientPhotoOffset(orientPhotoOffset([0, 1]))
        return (1...8).compactMap(Self.init(rawValue:)).first {
            $0.orientPhotoOffset([1, 0]) == x && $0.orientPhotoOffset([0, 1]) == y
        } ?? .up
    }
}

struct PhotoMesh: Equatable, Sendable {
    struct LatexFaces: Equatable, Sendable {
        let innerWall: Range<Int>
        let rolledLip: [Range<Int>]
        var estimatedWallThickness: Double? = nil

        func role(at face: Int) -> RoundNormalH.Role {
            if rolledLip.contains(where: { $0.contains(face) }) { return .roll }
            return innerWall.contains(face) ? .innerControl : .body
        }
    }

    let positions: [SIMD3<Float>]
    let indices: [UInt32]
    var normals: [SIMD3<Float>]? = nil
    var texcoords: [Int: [SIMD2<Float>]] = [:]
    var vertexColors: [SIMD4<Float>]? = nil
    var reversesWinding = false
    /// Per vertex, the thickness of the real latex wall it bounds, metres (BX-56). Nil where it is not known.
    var wallThickness: [Float]? = nil
    /// Per vertex, the glTF TANGENT attribute in the space of `normals`, handedness in w.
    var tangents: [SIMD4<Float>]? = nil
    /// Display meshes with paired physical walls identify the duplicate optical boundary and the rolled mouth.
    var latexFaces: LatexFaces? = nil

    var representativeWallThickness: Double? {
        guard let walls = wallThickness, !walls.isEmpty else { return latexFaces?.estimatedWallThickness }
        let samples = stride(from: 0, to: walls.count, by: max(1, walls.count / 31)).map { Double(walls[$0]) }
            .filter { $0.isFinite && $0 > 0 }.sorted()
        return samples.isEmpty ? nil : samples[samples.count / 2]
    }

    /// Scale positions and physical wall thickness, keeping source topology and shading attributes.
    func scaled(by factor: Float, offset: SIMD3<Float> = .zero) -> PhotoMesh {
        guard factor != 1 || offset != .zero else { return self }
        let points = offset == .zero ? positions.map { $0 * factor } : positions.map { $0 * factor + offset }
        let walls = factor == 1 ? wallThickness : wallThickness?.map { $0 * factor }
        var roles = latexFaces
        roles?.estimatedWallThickness = latexFaces?.estimatedWallThickness.map { $0 * Double(factor) }
        return PhotoMesh(positions: points, indices: indices, normals: normals, texcoords: texcoords,
                         vertexColors: vertexColors, reversesWinding: reversesWinding, wallThickness: walls,
                         tangents: tangents, latexFaces: roles)
    }

    /// Tangents for a normal map read with texture coordinates `set`: the authored ones, otherwise per-triangle
    /// accumulation of the UV derivatives, made orthogonal to the normal. The handedness in w follows glTF, whose
    /// bitangent points to the top of the image (decreasing v). Nil without normals or those coordinates. Derived
    /// tangents follow the UVs the map is read with, so they are derived after the map's `KHR_texture_transform`
    /// (three-vrm does the same); authored tangents are used as they are.
    func shadingTangents(texCoord set: Int, transform: PhotoTextureTransform = .identity) -> [SIMD4<Float>]? {
        if let tangents, tangents.count == positions.count { return tangents }
        guard let normals, normals.count == positions.count, var uvs = texcoords[set], uvs.count == positions.count else {
            return nil
        }
        if transform != .identity { uvs = uvs.map { transform.apply($0) } }
        var alongU = [SIMD3<Float>](repeating: .zero, count: positions.count)
        var alongV = alongU
        for face in stride(from: 0, to: indices.count - 2, by: 3) {
            let a = Int(indices[face]), b = Int(indices[face + 1]), c = Int(indices[face + 2])
            guard a < positions.count, b < positions.count, c < positions.count else { continue }
            let edge1 = positions[b] - positions[a], edge2 = positions[c] - positions[a]
            let step1 = uvs[b] - uvs[a], step2 = uvs[c] - uvs[a]
            let determinant = step1.x * step2.y - step2.x * step1.y
            guard determinant != 0, determinant.isFinite else { continue }
            let u = (edge1 * step2.y - edge2 * step1.y) / determinant
            let v = (edge2 * step1.x - edge1 * step2.x) / determinant
            guard u.x.isFinite, u.y.isFinite, u.z.isFinite, v.x.isFinite, v.y.isFinite, v.z.isFinite else { continue }
            for vertex in [a, b, c] {
                alongU[vertex] += u
                alongV[vertex] += v
            }
        }
        return positions.indices.map { vertex in
            let normal = normals[vertex]
            let orthogonal = alongU[vertex] - simd_dot(normal, alongU[vertex]) * normal
            let length = simd_length(orthogonal)
            guard length > 0, length.isFinite else { return .zero }
            let tangent = orthogonal / length
            return SIMD4(tangent, simd_dot(simd_cross(normal, tangent), alongV[vertex]) > 0 ? -1 : 1)
        }
    }

    static let unitBox = PhotoMesh(
        positions: [
            [-0.5, -0.5, -0.5], [0.5, -0.5, -0.5], [0.5, 0.5, -0.5], [-0.5, 0.5, -0.5],
            [-0.5, -0.5, 0.5], [0.5, -0.5, 0.5], [0.5, 0.5, 0.5], [-0.5, 0.5, 0.5],
        ],
        indices: [
            0, 2, 1, 0, 3, 2, 4, 5, 6, 4, 6, 7,
            0, 4, 7, 0, 7, 3, 1, 2, 6, 1, 6, 5,
            0, 1, 5, 0, 5, 4, 3, 7, 6, 3, 6, 2,
        ]
    )

    static let unitSphere: PhotoMesh = {
        let sides: UInt32 = 24
        let rings: UInt32 = 12
        var positions: [SIMD3<Float>] = [[0, 0.5, 0]]
        for ring in 1..<rings {
            let latitude = Float(ring) * .pi / Float(rings)
            let radius = 0.5 * sin(latitude)
            for side in 0..<sides {
                let longitude = Float(side) * 2 * .pi / Float(sides)
                positions.append([radius * sin(longitude), 0.5 * cos(latitude), radius * cos(longitude)])
            }
        }
        let bottom = UInt32(positions.count)
        positions.append([0, -0.5, 0])

        var indices: [UInt32] = []
        for side in 0..<sides {
            let next = (side + 1) % sides
            indices += [0, 1 + side, 1 + next]
            for ring in 0..<(rings - 2) {
                let upper = 1 + ring * sides
                let lower = upper + sides
                indices += [upper + side, lower + side, upper + next, upper + next, lower + side, lower + next]
            }
            let last = 1 + (rings - 2) * sides
            indices += [bottom, last + next, last + side]
        }
        return PhotoMesh(positions: positions, indices: indices)
    }()
}

struct PhotoObject: Equatable, Sendable {
    let mesh: PhotoMesh
    let position: SIMD3<Float>
    let size: SIMD3<Float>
    let orientation: simd_quatf
    let color: SIMD4<UInt8>
    var objectID: UUID? = nil
    var material: PhotoMaterial? = nil
    var opaqueFaceRanges: [Range<Int>] = []
    var roundNormalHRoles: Data? = nil
    /// Display-only blend from the slack to the inflated optical reference.
    var opticalStretch: Double = 1

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.objectID == rhs.objectID && lhs.position == rhs.position && lhs.size == rhs.size &&
            lhs.orientation.vector == rhs.orientation.vector && lhs.color == rhs.color &&
            lhs.material == rhs.material && lhs.opaqueFaceRanges == rhs.opaqueFaceRanges &&
            lhs.roundNormalHRoles == rhs.roundNormalHRoles && lhs.opticalStretch == rhs.opticalStretch && lhs.mesh == rhs.mesh
    }

    func isOpaqueFace(_ faceIndex: Int) -> Bool {
        opaqueFaceRanges.contains { $0.contains(faceIndex) }
    }

    func opticalMaterial(in materials: [UUID: PhotoObjectMaterial]) -> PhotoObjectMaterial? {
        guard let id = objectID, let material = materials[id], material != .preset(.original) else { return nil }
        return material == .preset(.roundNormalH) && roundNormalHRoles == nil ? nil : material
    }

    func crystalRole(for face: Int) -> RoundNormalH.Role {
        if isOpaqueFace(face) { return .roll }
        if let roles = roundNormalHRoles, let role = RoundNormalH.role(in: roles, at: face) { return role }
        return mesh.latexFaces?.role(at: face) ?? .body
    }

    /// Unit world tangents for a normal-mapped material, handedness in w; nil without a map or vertex normals.
    func worldTangents() -> [SIMD4<Float>]? {
        guard let map = material?.normalMap, !(material?.isOutlineHull ?? false), mesh.normals != nil,
              let tangents = mesh.shadingTangents(texCoord: map.texture.texCoord, transform: map.texture.transform) else { return nil }
        return tangents.map { tangent in
            let turned = orientation.act(SIMD3(tangent.x, tangent.y, tangent.z) * size)
            let length = simd_length(turned)
            return length > 0 && length.isFinite ? SIMD4(turned / length, tangent.w) : .zero
        }
    }
}

private enum PhotoProjectionError: LocalizedError {
    case dimensions
    case camera
    case intrinsics

    var errorDescription: String? {
        switch self {
        case .dimensions: "固定机位预览的画幅尺寸无效"
        case .camera: "固定机位预览的相机位置无效"
        case .intrinsics: "固定机位预览的相机内参无效"
        }
    }
}

struct PhotoCameraGeometry: Equatable, Sendable {
    static let nearDepth = 0.01

    let eye: SIMD3<Double>
    let right: SIMD3<Double>
    let forward: SIMD3<Double>
    let up: SIMD3<Double>
    let dimensions: SIMD2<Double>
    let focal: SIMD2<Double>
    let center: SIMD2<Double>
    let screenOrientation: CGImagePropertyOrientation

    init(camera: WorkspaceCamera, intrinsics: PhotoIntrinsics?, width: Int, height: Int) throws {
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, !overflow, pixelCount <= Int.max / 4 else {
            throw PhotoProjectionError.dimensions
        }
        eye = SIMD3<Double>(camera.eye)
        guard camera.distance > 0, eye.x.isFinite, eye.y.isFinite, eye.z.isFinite else {
            throw PhotoProjectionError.camera
        }
        right = SIMD3<Double>(Double(cos(camera.yaw)), 0, -Double(sin(camera.yaw)))
        forward = SIMD3<Double>(
            -Double(sin(camera.yaw) * cos(camera.tilt)), -Double(sin(camera.tilt)),
            -Double(cos(camera.yaw) * cos(camera.tilt))
        )
        up = simd_cross(right, forward)
        dimensions = SIMD2(Double(width), Double(height))
        screenOrientation = intrinsics?.screenOrientation ?? .up
        if let intrinsics {
            guard intrinsics.focal.x.isFinite, intrinsics.focal.y.isFinite,
                  intrinsics.focal.x > 0, intrinsics.focal.y > 0,
                  intrinsics.center.x.isFinite, intrinsics.center.y.isFinite else {
                throw PhotoProjectionError.intrinsics
            }
            focal = SIMD2<Double>(intrinsics.focal) * dimensions
            center = SIMD2<Double>(intrinsics.center) * dimensions
        } else {
            let verticalAngle = camera.verticalFieldOfViewDegrees(aspectRatio: dimensions.x / dimensions.y)
            let focalLength = dimensions.y * 0.5 / tan(verticalAngle * .pi / 360)
            focal = SIMD2<Double>(repeating: focalLength)
            center = dimensions * 0.5
        }
    }

    func viewPoint(_ offset: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(simd_dot(right, offset), simd_dot(up, offset), simd_dot(forward, offset))
    }

    func project(_ view: SIMD3<Double>) -> SIMD2<Double> {
        center + focal * screenOrientation.orientPhotoOffset([view.x, -view.y]) / view.z
    }

    func cameraOffset(for sample: SIMD2<Double>) -> SIMD2<Double> {
        screenOrientation.inversePhotoOrientation.orientPhotoOffset((sample - center) / focal)
    }

    func direction(for sample: SIMD2<Double>) -> SIMD3<Double> {
        let offset = cameraOffset(for: sample)
        return simd_normalize(forward + offset.x * right - offset.y * up)
    }
}

struct ProjectedFragment: Sendable {
    let depth: Float
    let color: SIMD4<Float>
    let objectID: UUID?
    let surfaceIndex: Int

    static func fartherFirst(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
        let leftID = lhs.objectID?.uuidString ?? ""
        let rightID = rhs.objectID?.uuidString ?? ""
        if leftID != rightID { return leftID < rightID }
        return lhs.surfaceIndex < rhs.surfaceIndex
    }
}

func projectPhotoObjects(
    _ objects: [PhotoObject], camera: WorkspaceCamera, intrinsics: PhotoIntrinsics?, width: Int, height: Int,
    lighting: PhotoLighting? = nil, ownersByID: [UUID: Int32]? = nil
) throws -> ProjectedSurface {
    let frame = try PhotoCameraGeometry(camera: camera, intrinsics: intrinsics, width: width, height: height)
    let canvas = PhotoPixelBounds(top: 0, left: 0, bottom: height, right: width)
    let raster = try rasterizePhotoObjects(objects, frame: frame, region: canvas, lighting: lighting, ownersByID: ownersByID)
    let sources = ownersByID.map { owners in
        projectedLayerSources(objects, frame: frame, lighting: lighting, bounds: raster.layerBounds, owners: owners)
    }
    return ProjectedSurface(color: raster.color, cameraDepth: raster.depth, fragments: raster.fragments,
                            owners: raster.owners, layerSources: sources)
}

/// `projectPhotoObjects`' layer sources without rasterizing a pixel of the frame: each subject's rectangle (the union
/// of its triangles' pixel bounds after near-plane clipping and culling) and the CPU raster of the subject alone. The
/// GPU layer capture takes the rectangles, so the PSD's layer rectangles and tight crops match the CPU's, and visits
/// these sources only for a layer whose GPU source fails.
func projectedLayerSourcesOnCPU(_ objects: [PhotoObject], frame: PhotoCameraGeometry, lighting: PhotoLighting?,
                                owners: [UUID: Int32]) throws -> PhotoLayerSources {
    let canvas = PhotoPixelBounds(top: 0, left: 0, bottom: Int(frame.dimensions.y), right: Int(frame.dimensions.x))
    let raster = try rasterizePhotoObjects(objects, frame: frame, region: canvas, lighting: nil, ownersByID: owners,
                                           boundsOnly: true)
    return projectedLayerSources(objects, frame: frame, lighting: lighting, bounds: raster.layerBounds, owners: owners)
}

/// Reuses only an unchanged leading portion of a single dragging gesture.
final class PhotoDragProjection: Sendable {
    private struct Entry {
        let frame: PhotoCameraGeometry
        let lighting: PhotoLighting?
        let objects: [PhotoObject]
        let surface: ProjectedSurface
    }

    private let movingID: UUID
    private let entry = Mutex<Entry?>(nil)

    init(movingID: UUID) {
        self.movingID = movingID
    }

    func project(_ objects: [PhotoObject], camera: WorkspaceCamera, intrinsics: PhotoIntrinsics?,
                 width: Int, height: Int, lighting: PhotoLighting?) throws -> ProjectedSurface {
        let frame = try PhotoCameraGeometry(camera: camera, intrinsics: intrinsics, width: width, height: height)
        let canvas = PhotoPixelBounds(top: 0, left: 0, bottom: height, right: width)
        // An authored depth queue can hide draws later in the same actor. Keep
        // those draws together in the live pass, with their original indices.
        let prefix = objects.prefix { $0.objectID != movingID && $0.material?.authorTransparentDepthQueue == nil }
        guard !prefix.isEmpty else {
            entry.withLock { $0 = nil }
            return try projectPhotoObjects(objects, camera: camera, intrinsics: intrinsics,
                                           width: width, height: height, lighting: lighting)
        }

        let cached = entry.withLock { saved -> ProjectedSurface? in
            guard let saved, saved.frame == frame, saved.lighting == lighting,
                  saved.objects.elementsEqual(prefix) else { return nil }
            return saved.surface
        }
        let initial: ProjectedSurface
        if let cached {
            initial = cached
        } else {
            let parts = Array(prefix)
            initial = try projectPhotoObjects(parts, camera: camera, intrinsics: intrinsics,
                                              width: width, height: height, lighting: lighting)
            entry.withLock { $0 = Entry(frame: frame, lighting: lighting, objects: parts, surface: initial) }
        }
        let raster = try rasterizePhotoObjects(objects, frame: frame, region: canvas, lighting: lighting,
                                               initialSurface: initial, skippingPrefix: prefix.count)
        return ProjectedSurface(color: raster.color, cameraDepth: raster.depth, fragments: raster.fragments)
    }
}

private struct PhotoProjectionRaster {
    struct OpaqueSample {
        var depth = Float.infinity
        var color = SIMD4<Float16>.zero
    }

    var color: LinearPhotoImage
    var depth: [Float]
    var owners: [Int32]
    var fragments: [Int: [ProjectedFragment]] = [:]
    var layerBounds: [Int32: PhotoPixelBounds] = [:]
    var sparseOpaque: PhotoSourceRaster<OpaqueSample>?
    let region: PhotoPixelBounds

    init(region: PhotoPixelBounds, width: Int, height: Int, recordOwners: Bool, sparse: Bool,
         initialSurface: ProjectedSurface?) {
        self.region = region
        color = initialSurface?.color ?? LinearPhotoImage(width: sparse ? 0 : width, height: sparse ? 0 : height)
        depth = initialSurface?.cameraDepth ?? .init(repeating: .infinity, count: sparse ? 0 : width * height)
        owners = recordOwners ? .init(repeating: PhotoLayerPixels.plate, count: width * height) : []
        sparseOpaque = sparse ? PhotoSourceRaster(width: region.width, empty: OpaqueSample()) : nil
    }

    func opaque(_ pixel: Int, x: Int, y: Int) -> OpaqueSample {
        if let sparseOpaque {
            return sparseOpaque[x - region.left, y - region.top]
        }
        return OpaqueSample(depth: depth[pixel], color: SIMD4<Float16>(color[pixel]))
    }

    func opaqueDepth(_ pixel: Int, x: Int, y: Int) -> Float {
        sparseOpaque?[x - region.left, y - region.top].depth ?? depth[pixel]
    }

    mutating func writeOpaque(_ pixel: Int, x: Int, y: Int, value: SIMD4<Float>, at z: Float, owner: Int32) {
        if sparseOpaque != nil {
            let limit = SIMD4<Float>(repeating: Float(Float16.greatestFiniteMagnitude))
            let packed = SIMD4<Float16>(simd_clamp(value, -limit, limit))
            sparseOpaque?[x - region.left, y - region.top] = OpaqueSample(depth: z, color: packed)
        } else {
            depth[pixel] = z
            color[pixel] = value
            if !owners.isEmpty { owners[pixel] = owner }
        }
    }
}

private func projectedLayerSources(_ objects: [PhotoObject], frame: PhotoCameraGeometry, lighting: PhotoLighting?,
                                   bounds: [Int32: PhotoPixelBounds], owners: [UUID: Int32]) -> PhotoLayerSources {
    var regions: [UUID: PhotoPixelBounds] = [:]
    for (subject, owner) in owners { regions[subject] = bounds[owner] }
    var meshes: [UUID: [PhotoObject]] = [:]
    for object in objects {
        if let subject = object.objectID, regions[subject] != nil { meshes[subject, default: []].append(object) }
    }
    return PhotoLayerSources(bounds: regions) { [meshes] subject, region, needsSource, emit in
        guard let parts = meshes[subject] else { return }
        let raster = try withoutActuallyEscaping(needsSource) {
            try rasterizePhotoObjects(parts, frame: frame, region: region, lighting: lighting, needsSource: $0)
        }
        let width = Int(frame.dimensions.x)
        for y in region.top..<region.bottom {
            try Task.checkCancellation()
            for x in region.left..<region.right {
                let pixel = y * width + x
                let opaque = raster.opaque(pixel, x: x, y: y)
                var value = SIMD4<Float>(opaque.color)
                if let fragments = raster.fragments[pixel] {
                    for fragment in fragments.filter({ $0.depth > 0 && $0.depth < opaque.depth }).sorted(by: ProjectedFragment.fartherFirst) {
                        let source = PhotoMaterial.premultiplied(LinearPhotoImage.fromLinearSRGBA(fragment.color))
                        value = source + value * (1 - source.w)
                    }
                }
                if value.w > 0 { emit(x, y, value) }
            }
        }
    }
}

private func rasterizePhotoObjects(
    _ sourceObjects: [PhotoObject], frame: PhotoCameraGeometry, region: PhotoPixelBounds, lighting: PhotoLighting?,
    ownersByID: [UUID: Int32]? = nil, needsSource: ((Int, Int) -> Bool)? = nil,
    initialSurface: ProjectedSurface? = nil, skippingPrefix sourcePrefix: Int = 0, boundsOnly: Bool = false
) throws -> PhotoProjectionRaster {
    let objects = photoObjectsWithOutlines(sourceObjects, frame: frame)
    // Each hull directly follows its surface, so a skipped leading surface also skips its hull.
    var skippingPrefix = 0
    var skippedSources = 0
    while skippingPrefix < objects.count {
        if objects[skippingPrefix].material?.isOutlineHull != true {
            if skippedSources == sourcePrefix { break }
            skippedSources += 1
        }
        skippingPrefix += 1
    }
    let width = Int(frame.dimensions.x), height = Int(frame.dimensions.y)
    let nearDepth = PhotoCameraGeometry.nearDepth
    let shading = lighting.map { PhotoLighting.Shading($0, camera: frame) }
    let light = shading?.direction ?? simd_normalize(SIMD3<Double>(-0.35, 0.65, -0.68))
    // Bounds alone need neither pixels nor owners.
    var raster = PhotoProjectionRaster(region: region, width: width, height: height,
                                       recordOwners: ownersByID != nil && !boundsOnly, sparse: needsSource != nil || boundsOnly,
                                       initialSurface: initialSurface)

    func pixelBounds(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, owner: Int32) -> PhotoPixelBounds? {
        let left = max(Double(region.left), ceil(min(a.x, b.x, c.x) - 0.5))
        let right = min(Double(region.right - 1), floor(max(a.x, b.x, c.x) - 0.5))
        let top = max(Double(region.top), ceil(min(a.y, b.y, c.y) - 0.5))
        let bottom = min(Double(region.bottom - 1), floor(max(a.y, b.y, c.y) - 0.5))
        guard left <= right, top <= bottom else { return nil }
        let bounds = PhotoPixelBounds(top: Int(top), left: Int(left), bottom: Int(bottom) + 1, right: Int(right) + 1)
        if owner >= 0 { raster.layerBounds[owner] = raster.layerBounds[owner].map { $0.union(bounds) } ?? bounds }
        return bounds
    }

    func edge(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) -> Double {
        let direction = b - a
        let offset = p - a
        return direction.x * offset.y - direction.y * offset.x
    }

    // A stable ordering for coplanar fragments, in the same precision as the surface buffer.
    func precedes(_ lhs: SIMD4<Float>, _ rhs: SIMD4<Float>) -> Bool {
        let a = SIMD4<Float16>(lhs), b = SIMD4<Float16>(rhs)
        if a.x != b.x { return a.x < b.x }
        if a.y != b.y { return a.y < b.y }
        return a.z < b.z
    }

    typealias CornerColors = (a: SIMD4<Float>, b: SIMD4<Float>, c: SIMD4<Float>)
    enum PreviewPaint {
        case flat(SIMD4<Float>)
        case corners(CornerColors)
    }

    // View points are relative to the eye in the camera basis. Only added point and area lights read them.
    func previewColor(_ swatch: SIMD3<Double>, albedo: SIMD3<Double>, facing normal: SIMD3<Double>,
                      at point: SIMD3<Double>?) -> SIMD4<Float> {
        let lit: SIMD3<Double>
        if let shading {
            lit = shading.linearColor(albedo, facing: normal, at: point)
        } else {
            let brightness = 0.58 + 0.42 * min(1, max(0, simd_dot(normal, light)))
            lit = SIMD3(PhotoLighting.linear(swatch.x * brightness), PhotoLighting.linear(swatch.y * brightness),
                        PhotoLighting.linear(swatch.z * brightness))
        }
        return SIMD4(LinearPhotoImage.fromLinearSRGB(SIMD3<Float>(lit)), 1)
    }

    func rasterize(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, owner: Int32, paint: () -> PreviewPaint) {
        let pa = frame.project(a)
        let pb = frame.project(b)
        let pc = frame.project(c)
        let area = edge(pa, pb, pc)
        guard area.isFinite, area != 0 else { return }

        guard let bounds = pixelBounds(pa, pb, pc, owner: owner), !boundsOnly else { return }

        // Offscreen and subpixel triangles need no lighting evaluation.
        let appearance = paint()
        let reciprocalZ = SIMD3<Double>(1 / a.z, 1 / b.z, 1 / c.z)
        for y in bounds.top..<bounds.bottom {
            for x in bounds.left..<bounds.right {
                let sample = SIMD2<Double>(Double(x) + 0.5, Double(y) + 0.5)
                let weights = SIMD3<Double>(edge(pb, pc, sample), edge(pc, pa, sample), edge(pa, pb, sample)) / area
                guard simd_reduce_min(weights) >= 0 else { continue }
                if let needsSource, !needsSource(x, y) { continue }
                // Screen-space weights interpolate reciprocal Z under perspective projection.
                let reciprocalDepth = simd_dot(weights, reciprocalZ)
                let depth = Float(1 / reciprocalDepth)
                guard depth.isFinite, depth > 0 else { continue }
                let pixel = y * width + x
                let priorDepth = raster.opaqueDepth(pixel, x: x, y: y)
                guard depth <= priorDepth else { continue }
                let faceColor: SIMD4<Float>
                switch appearance {
                case .flat(let value):
                    faceColor = value
                case .corners(let values):
                    let w = SIMD3<Float>(weights * reciprocalZ / reciprocalDepth)
                    var lit = w.x * values.a + w.y * values.b + w.z * values.c
                    lit.w = 1
                    faceColor = lit
                }
                if depth < priorDepth || (depth == priorDepth &&
                    precedes(faceColor, SIMD4<Float>(raster.opaque(pixel, x: x, y: y).color))) {
                    raster.writeOpaque(pixel, x: x, y: y, value: faceColor, at: depth, owner: owner)
                }
            }
        }
    }

    func rasterizeClipped(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, owner: Int32, paint: () -> PreviewPaint) {
        if min(a.z, b.z, c.z) >= nearDepth {
            rasterize(a, b, c, owner: owner, paint: paint)
            return
        }
        guard max(a.z, b.z, c.z) >= nearDepth else { return }

        let appearance = boundsOnly ? PreviewPaint.flat(.zero) : paint()
        let colors: CornerColors
        switch appearance {
        case .flat(let value): colors = (value, value, value)
        case .corners(let values): colors = values
        }
        typealias Vertex = (point: SIMD3<Double>, color: SIMD4<Float>)
        var polygon: [Vertex] = []
        var previous: Vertex = (c, colors.c)
        for vertex: Vertex in [(a, colors.a), (b, colors.b), (c, colors.c)] {
            let previousInside = previous.point.z >= nearDepth
            let inside = vertex.point.z >= nearDepth
            if previousInside != inside {
                // Interpolate from the endpoint nearest the plane to retain precision on long edges.
                let lower = previousInside ? vertex : previous
                let upper = previousInside ? previous : vertex
                let span = upper.point.z - lower.point.z
                let below = nearDepth - lower.point.z
                let above = upper.point.z - nearDepth
                let (from, to, amount) = below <= above ? (lower, upper, below / span) : (upper, lower, above / span)
                var intersection = from.point + (to.point - from.point) * amount
                intersection.z = nearDepth
                polygon.append((intersection, from.color + (to.color - from.color) * Float(amount)))
            }
            if inside { polygon.append(vertex) }
            previous = vertex
        }
        for i in 1..<(polygon.count - 1) {
            let first = polygon[0], second = polygon[i], third = polygon[i + 1]
            rasterize(first.point, second.point, third.point, owner: owner) {
                switch appearance {
                case .flat: appearance
                case .corners: .corners((first.color, second.color, third.color))
                }
            }
        }
    }

    struct MaterialVertex {
        let point: SIMD3<Double>
        let barycentric: SIMD3<Double>
    }

    func rasterizeMaterial(_ object: PhotoObject, owner: Int32, material: PhotoMaterial, surfaceIndex: Int, triangle: SIMD3<UInt32>,
                           vertices: (a: MaterialVertex, b: MaterialVertex, c: MaterialVertex),
                           sourceNormals: (a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>)?,
                           sourceTangents: (a: SIMD4<Double>, b: SIMD4<Double>, c: SIMD4<Double>)?,
                           faceNormal: SIMD3<Double>,
                           facingNormal: SIMD3<Double>, doubleSided: Bool,
                           transparentDepth: inout [Int: Float],
                           fragments: inout [Int: [ProjectedFragment]]) {
        let a = vertices.a.point, b = vertices.b.point, c = vertices.c.point
        let pa = frame.project(a), pb = frame.project(b), pc = frame.project(c)
        let area = edge(pa, pb, pc)
        guard area.isFinite, area != 0 else { return }
        guard let bounds = pixelBounds(pa, pb, pc, owner: owner), !boundsOnly else { return }

        let reciprocalZ = SIMD3<Double>(1 / a.z, 1 / b.z, 1 / c.z)
        let areaSign = area > 0 ? 1.0 : -1.0
        func topLeft(_ start: SIMD2<Double>, _ end: SIMD2<Double>) -> Bool {
            let dx = end.x - start.x
            let dy = end.y - start.y
            return dy < 0 || (dy == 0 && dx > 0)
        }
        func accepts(_ value: Double, _ start: SIMD2<Double>, _ end: SIMD2<Double>) -> Bool {
            let directed = value * areaSign
            if directed > 0 { return true }
            if directed < 0 { return false }
            return areaSign > 0 ? topLeft(start, end) : topLeft(end, start)
        }
        for y in bounds.top..<bounds.bottom {
            for x in bounds.left..<bounds.right {
                let sample = SIMD2<Double>(Double(x) + 0.5, Double(y) + 0.5)
                let e0 = edge(pb, pc, sample), e1 = edge(pc, pa, sample), e2 = edge(pa, pb, sample)
                guard accepts(e0, pb, pc), accepts(e1, pc, pa), accepts(e2, pa, pb) else { continue }
                if let needsSource, !needsSource(x, y) { continue }
                let screenWeights = SIMD3<Double>(e0, e1, e2) / area
                let reciprocalDepth = simd_dot(screenWeights, reciprocalZ)
                guard reciprocalDepth.isFinite, reciprocalDepth > 0 else { continue }
                let depth = Float(1 / reciprocalDepth)
                guard depth.isFinite, depth > 0 else { continue }
                let pixel = y * width + x
                if material.toon?.writesTransparentDepth == true {
                    // Match the legacy forward pass within this authored draw. Even zero alpha writes
                    // the test depth, while visible depth still comes from fragments with coverage.
                    guard depth <= transparentDepth[pixel, default: .infinity] else { continue }
                    transparentDepth[pixel] = depth
                }
                let vertexWeights = (vertices.a.barycentric * (screenWeights.x * reciprocalZ.x) +
                                     vertices.b.barycentric * (screenWeights.y * reciprocalZ.y) +
                                     vertices.c.barycentric * (screenWeights.z * reciprocalZ.z)) / reciprocalDepth
                let weights = SIMD3<Float>(Float(vertexWeights.x), Float(vertexWeights.y), Float(vertexWeights.z))
                let attributes = PhotoMaterial.Attributes(mesh: object.mesh, indices: triangle, weights: weights)
                let localNormal: SIMD3<Double>
                if let sourceNormals {
                    var interpolated = SIMD3<Double>(repeating: Double(weights.x)) * sourceNormals.a +
                        SIMD3<Double>(repeating: Double(weights.y)) * sourceNormals.b +
                        SIMD3<Double>(repeating: Double(weights.z)) * sourceNormals.c
                    if simd_length_squared(interpolated) > 0 {
                        interpolated = simd_normalize(interpolated)
                        // The side is chosen by the smooth normal. A normal map then bends it; glTF negates the whole
                        // tangent frame on a back face, which negates the mapped normal with it, as the photoreal
                        // renderer does (`materialSample`).
                        var side = 1.0
                        if simd_dot(interpolated, faceNormal) < 0 { side = -side }
                        if doubleSided && simd_dot(side * interpolated, facingNormal) < 0 { side = -side }
                        if let sourceTangents {
                            let along = Double(weights.x) * sourceTangents.a + Double(weights.y) * sourceTangents.b +
                                Double(weights.z) * sourceTangents.c
                            interpolated = material.mappedNormal(interpolated, tangent: along, attributes: attributes)
                                ?? interpolated
                        }
                        localNormal = side * interpolated
                    } else {
                        localNormal = facingNormal
                    }
                } else {
                    localNormal = facingNormal
                }
                // An outline hull shows its rear faces. MToon lights them with the outward normal, away from the camera.
                let normal = material.isOutlineHull ? -simd_normalize(localNormal) : simd_normalize(localNormal)
                let illumination = Float(simd_dot(normal, light))
                let brightness: Float = shading == nil ? 0.58 + 0.42 * max(0, illumination) : 1
                guard let result = material.sampleSurface(attributes: attributes, illumination: illumination, brightness: brightness) else {
                    continue
                }
                let sampled = result.color
                guard sampled.x.isFinite, sampled.y.isFinite, sampled.z.isFinite, sampled.w.isFinite else { continue }
                let albedo = SIMD3<Double>(Double(sampled.x), Double(sampled.y), Double(sampled.z))
                let viewPoint = (a * (screenWeights.x * reciprocalZ.x) + b * (screenWeights.y * reciprocalZ.y) +
                                 c * (screenWeights.z * reciprocalZ.z)) / reciprocalDepth
                let lit: SIMD3<Double>
                var rimLight = SIMD3<Float>(repeating: 1)
                if let shading {
                    if let toon = material.toon {
                        let mtoon = shading.mtoonColor(sampled: albedo, base: SIMD3<Double>(result.baseRGB),
                                                       facing: normal, at: viewPoint,
                                                       giEqualization: Double(toon.giEqualization),
                                                       lightColorAttenuation: Double(toon.lightColorAttenuation))
                        lit = mtoon.color
                        rimLight = SIMD3<Float>(mtoon.light)
                    } else {
                        lit = shading.linearColor(albedo, facing: normal, at: viewPoint)
                    }
                } else {
                    lit = albedo
                }
                var linearRGB: SIMD3<Float>
                if material.isOutlineHull, let outline = material.outline {
                    linearRGB = outline.radiance(lit: SIMD3<Float>(lit))
                } else {
                    linearRGB = SIMD3<Float>(lit) + material.emittedRadiance(at: attributes)
                }
                if let toon = material.toon, toon.matcap != nil || toon.rim != nil {
                    let offset = frame.cameraOffset(for: sample)
                    let towardsEye = SIMD3(-offset.x, offset.y, -1)
                    // The rim lighting mix uses the light this pass multiplies into the surface colour.
                    let light = toon.rim == nil ? SIMD3<Float>(repeating: 1) : rimLight
                    linearRGB += material.rimRadiance(at: attributes, normal: normal, towardsEye: towardsEye, light: light)
                }
                let linearSRGB = SIMD4(linearRGB, sampled.w)
                switch material.alphaMode {
                case .opaque, .mask:
                    let opaque = LinearPhotoImage.fromLinearSRGBA(linearSRGB)
                    let priorDepth = raster.opaqueDepth(pixel, x: x, y: y)
                    if depth < priorDepth || (depth == priorDepth &&
                        precedes(opaque, SIMD4<Float>(raster.opaque(pixel, x: x, y: y).color))) {
                        raster.writeOpaque(pixel, x: x, y: y, value: opaque, at: depth, owner: owner)
                    }
                case .blend:
                    let fragment = ProjectedFragment(depth: depth, color: linearSRGB,
                                                     objectID: object.objectID, surfaceIndex: surfaceIndex)
                    var pixelFragments = fragments[pixel, default: []]
                    if let sameDepth = pixelFragments.firstIndex(where: {
                        $0.objectID == fragment.objectID && $0.surfaceIndex == surfaceIndex && $0.depth == depth
                    }) {
                        // A shared triangle edge can cover the same pixel twice. Keep one stable fragment.
                        if precedes(linearSRGB, pixelFragments[sameDepth].color) {
                            pixelFragments[sameDepth] = fragment
                        }
                    } else {
                        pixelFragments.append(fragment)
                    }
                    fragments[pixel] = pixelFragments
                }
            }
        }
    }

    func clip(_ a: MaterialVertex, _ b: MaterialVertex) -> MaterialVertex {
        let span = b.point.z - a.point.z
        let amount = (nearDepth - a.point.z) / span
        var point = a.point + (b.point - a.point) * amount
        point.z = nearDepth
        return MaterialVertex(point: point, barycentric: a.barycentric + (b.barycentric - a.barycentric) * amount)
    }

    var fragments = initialSurface?.fragments ?? [:]
    let authorQueues = objects.map { $0.material?.authorTransparentDepthQueue }
    let lastQueueByActor = Dictionary(objects.indices.compactMap { index -> (UUID, Int)? in
        guard let actor = objects[index].objectID, let queue = authorQueues[index] else { return nil }
        return (actor, queue)
    }, uniquingKeysWith: max)
    var depthByActorAndQueue: [UUID: [Int: [Int: Float]]] = [:]
    for (surfaceIndex, object) in objects.enumerated().dropFirst(skippingPrefix) where object.mesh.indices.count >= 3 {
        try Task.checkCancellation()
        let owner = object.objectID.flatMap { ownersByID?[$0] } ?? PhotoLayerPixels.plate
        let offset = SIMD3<Double>(object.position) - frame.eye
        let positions = object.mesh.positions.map { vertex -> SIMD3<Double>? in
            let point = offset + SIMD3<Double>(object.orientation.act(vertex * object.size))
            let view = frame.viewPoint(point)
            guard view.x.isFinite, view.y.isFinite, view.z.isFinite else { return nil }
            return view
        }
        let sourceNormals: [SIMD3<Double>]? = object.mesh.normals.flatMap { normals in
            guard normals.count == object.mesh.positions.count,
                  object.size.x != 0, object.size.y != 0, object.size.z != 0 else { return nil }
            return normals.map { normal in
                frame.viewPoint(SIMD3<Double>(object.orientation.act(normal / object.size)))
            }
        }
        // Normal-map tangents in the view space of `sourceNormals`. The camera basis may be left-handed: a frame turned
        // into it keeps its bitangent only with the handedness in w multiplied by the basis's determinant sign.
        let sourceTangents: [SIMD4<Double>]? = sourceNormals == nil ? nil : object.worldTangents().map { tangents in
            let handedness = simd_dot(simd_cross(frame.right, frame.up), frame.forward) < 0 ? -1.0 : 1.0
            return tangents.map { tangent in
                SIMD4(frame.viewPoint(SIMD3<Double>(SIMD3<Float>(tangent.x, tangent.y, tangent.z))), Double(tangent.w) * handedness)
            }
        }

        let swatch = SIMD3<Double>(Double(object.color.x), Double(object.color.y), Double(object.color.z)) / 255
        let albedo = SIMD3(PhotoLighting.linear(swatch.x), PhotoLighting.linear(swatch.y), PhotoLighting.linear(swatch.z))
        var frontColors: [SIMD4<Float>] = []
        var backColors: [SIMD4<Float>] = []
        var transparentDepth: [Int: Float] = [:]
        func cachedColor(_ index: Int, _ normals: [SIMD3<Double>], front: Bool,
                         cache: inout [SIMD4<Float>]) -> SIMD4<Float>? {
            if cache.isEmpty { cache = .init(repeating: .zero, count: normals.count) }
            if cache[index].w != 0 { return cache[index] }
            let normal = normals[index]
            let length = simd_length(normal)
            guard length.isFinite, length > 0 else { return nil }
            let lit = previewColor(swatch, albedo: albedo, facing: normal / (front ? length : -length), at: positions[index])
            cache[index] = lit
            return lit
        }

        let indices = object.mesh.indices
        for i in stride(from: 0, to: indices.count - 2, by: 3) {
            // One imported mesh may contain most of the frame's geometry.
            if i.isMultiple(of: 3 * 256) { try Task.checkCancellation() }
            let first = Int(indices[i])
            let second = Int(indices[i + 1])
            let third = Int(indices[i + 2])
            guard first < positions.count, second < positions.count, third < positions.count,
                  let a = positions[first], let b = positions[second], let c = positions[third] else { continue }
            let normal = simd_cross(b - a, c - a)
            let length = simd_length(normal)
            guard length > 0 else { continue }
            if let material = object.material {
                // The camera basis is left-handed, so projected CCW triangle winding
                // points opposite the source outward normal unless it was reversed.
                let orientedNormal = object.mesh.reversesWinding ? normal : -normal
                let geometricNormal = orientedNormal / length
                let frontFacing = simd_dot(orientedNormal, a) <= 0
                guard material.doubleSided || frontFacing else { continue }
                let facing = frontFacing ? geometricNormal : -geometricNormal
                let triangle = SIMD3(indices[i], indices[i + 1], indices[i + 2])
                let vertices = (
                    a: MaterialVertex(point: a, barycentric: [1, 0, 0]),
                    b: MaterialVertex(point: b, barycentric: [0, 1, 0]),
                    c: MaterialVertex(point: c, barycentric: [0, 0, 1])
                )
                let polygon = [vertices.a, vertices.b, vertices.c]
                var clipped: [MaterialVertex] = []
                var previous = polygon[2]
                for vertex in polygon {
                    let previousInside = previous.point.z >= nearDepth
                    let inside = vertex.point.z >= nearDepth
                    if previousInside != inside { clipped.append(clip(previous, vertex)) }
                    if inside { clipped.append(vertex) }
                    previous = vertex
                }
                if clipped.count >= 3 {
                    for part in 1..<(clipped.count - 1) {
                        rasterizeMaterial(object, owner: owner, material: material, surfaceIndex: surfaceIndex, triangle: triangle,
                                          vertices: (a: clipped[0], b: clipped[part], c: clipped[part + 1]),
                                          sourceNormals: sourceNormals.map {
                                              (a: $0[first], b: $0[second], c: $0[third])
                                          },
                                          sourceTangents: sourceTangents.flatMap {
                                              $0.count == positions.count ? (a: $0[first], b: $0[second], c: $0[third]) : nil
                                          },
                                          faceNormal: geometricNormal, facingNormal: facing,
                                          doubleSided: material.doubleSided, transparentDepth: &transparentDepth,
                                          fragments: &fragments)
                    }
                }
                continue
            }
            guard object.color.w == .max else { continue }
            // Keep both sides visible in the geometric preview.
            let facingNormal = (simd_dot(normal, a) <= 0 ? normal : -normal) / length
            rasterizeClipped(a, b, c, owner: owner) {
                // Respect the normal on each native index, without averaging
                // coincident vertices across imported hard edges.
                if let sourceNormals {
                    let outward = object.mesh.reversesWinding ? normal : -normal
                    if simd_dot(outward, a) <= 0 {
                        if let atA = cachedColor(first, sourceNormals, front: true, cache: &frontColors),
                           let atB = cachedColor(second, sourceNormals, front: true, cache: &frontColors),
                           let atC = cachedColor(third, sourceNormals, front: true, cache: &frontColors) {
                            return .corners((atA, atB, atC))
                        }
                    } else if let atA = cachedColor(first, sourceNormals, front: false, cache: &backColors),
                              let atB = cachedColor(second, sourceNormals, front: false, cache: &backColors),
                              let atC = cachedColor(third, sourceNormals, front: false, cache: &backColors) {
                        return .corners((atA, atB, atC))
                    }
                }
                return .flat(previewColor(swatch, albedo: albedo, facing: facingNormal, at: (a + b + c) / 3))
            }
        }
        if let actor = object.objectID, let queue = authorQueues[surfaceIndex],
           queue < lastQueueByActor[actor, default: queue], !transparentDepth.isEmpty {
            depthByActorAndQueue[actor, default: [:]][queue, default: [:]].merge(transparentDepth, uniquingKeysWith: min)
        }
    }

    // A nearer earlier-queue draw can reject a later draw by the same actor,
    // even when its texel has zero alpha. Only surviving color contributes to photo depth.
    if !depthByActorAndQueue.isEmpty {
        for pixel in Array(fragments.keys) {
            fragments[pixel]?.removeAll { fragment in
                guard let actor = fragment.objectID, let earlier = depthByActorAndQueue[actor],
                      let queue = authorQueues[fragment.surfaceIndex] else { return false }
                return earlier.contains { writtenQueue, depth in
                    writtenQueue < queue && depth[pixel, default: .infinity] < fragment.depth
                }
            }
            if fragments[pixel]?.isEmpty == true { fragments.removeValue(forKey: pixel) }
        }
    }
    raster.fragments = fragments
    return raster
}
