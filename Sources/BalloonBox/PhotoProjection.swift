import Foundation
import simd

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
    static let fieldOfViewDegrees: Float = 38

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
}

struct PhotoMesh: Sendable {
    let positions: [SIMD3<Float>]
    let indices: [UInt32]
    var normals: [SIMD3<Float>]? = nil
    var texcoords: [Int: [SIMD2<Float>]] = [:]
    var vertexColors: [SIMD4<Float>]? = nil
    var reversesWinding = false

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

struct PhotoObject: Sendable {
    let mesh: PhotoMesh
    let position: SIMD3<Float>
    let size: SIMD3<Float>
    let orientation: simd_quatf
    let color: SIMD4<UInt8>
    var objectID: UUID? = nil
    var material: PhotoMaterial? = nil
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

struct PhotoCameraGeometry: Sendable {
    static let nearDepth = 0.01

    let eye: SIMD3<Double>
    let right: SIMD3<Double>
    let forward: SIMD3<Double>
    let up: SIMD3<Double>
    let dimensions: SIMD2<Double>
    let focal: SIMD2<Double>
    let center: SIMD2<Double>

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
        if let intrinsics {
            guard intrinsics.focal.x.isFinite, intrinsics.focal.y.isFinite,
                  intrinsics.focal.x > 0, intrinsics.focal.y > 0,
                  intrinsics.center.x.isFinite, intrinsics.center.y.isFinite else {
                throw PhotoProjectionError.intrinsics
            }
            focal = SIMD2<Double>(intrinsics.focal) * dimensions
            center = SIMD2<Double>(intrinsics.center) * dimensions
        } else {
            let focalLength = dimensions.y * 0.5 / tan(Double(WorkspaceCamera.fieldOfViewDegrees) * .pi / 360)
            focal = SIMD2<Double>(repeating: focalLength)
            center = dimensions * 0.5
        }
    }

    func viewPoint(_ offset: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(simd_dot(right, offset), simd_dot(up, offset), simd_dot(forward, offset))
    }

    func project(_ view: SIMD3<Double>) -> SIMD2<Double> {
        center + focal * SIMD2(view.x, -view.y) / view.z
    }

    func direction(for sample: SIMD2<Double>) -> SIMD3<Double> {
        let offset = (sample - center) / focal
        return simd_normalize(forward + offset.x * right - offset.y * up)
    }
}

struct ProjectedFragment: Sendable {
    let depth: Float
    let color: SIMD4<Float>
    let objectID: UUID?
    let surfaceIndex: Int
}

func projectPhotoObjects(
    _ objects: [PhotoObject], camera: WorkspaceCamera, intrinsics: PhotoIntrinsics?, width: Int, height: Int
) throws -> ProjectedSurface {
    let frame = try PhotoCameraGeometry(camera: camera, intrinsics: intrinsics, width: width, height: height)
    let nearDepth = PhotoCameraGeometry.nearDepth
    let light = simd_normalize(SIMD3<Double>(-0.35, 0.65, -0.68))
    var color = RGBAImage(width: width, height: height)
    var cameraDepth = [Float](repeating: .infinity, count: width * height)

    func edge(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) -> Double {
        let direction = b - a
        let offset = p - a
        return direction.x * offset.y - direction.y * offset.x
    }

    func colorOrder(_ pixel: SIMD4<UInt8>) -> UInt32 {
        UInt32(pixel.x) << 16 | UInt32(pixel.y) << 8 | UInt32(pixel.z)
    }

    func rasterize(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, color faceColor: SIMD4<UInt8>) {
        let pa = frame.project(a)
        let pb = frame.project(b)
        let pc = frame.project(c)
        let area = edge(pa, pb, pc)
        guard area.isFinite, area != 0 else { return }

        let minX = max(0, ceil(min(pa.x, pb.x, pc.x) - 0.5))
        let maxX = min(Double(width - 1), floor(max(pa.x, pb.x, pc.x) - 0.5))
        let minY = max(0, ceil(min(pa.y, pb.y, pc.y) - 0.5))
        let maxY = min(Double(height - 1), floor(max(pa.y, pb.y, pc.y) - 0.5))
        guard minX <= maxX, minY <= maxY else { return }

        let reciprocalZ = SIMD3<Double>(1 / a.z, 1 / b.z, 1 / c.z)
        for y in Int(minY)...Int(maxY) {
            for x in Int(minX)...Int(maxX) {
                let sample = SIMD2<Double>(Double(x) + 0.5, Double(y) + 0.5)
                let weights = SIMD3<Double>(edge(pb, pc, sample), edge(pc, pa, sample), edge(pa, pb, sample)) / area
                guard simd_reduce_min(weights) >= 0 else { continue }
                // Screen-space weights interpolate reciprocal Z under perspective projection.
                let depth = Float(1 / simd_dot(weights, reciprocalZ))
                guard depth.isFinite, depth > 0 else { continue }
                let pixel = y * width + x
                if depth < cameraDepth[pixel] ||
                    (depth == cameraDepth[pixel] && colorOrder(faceColor) < colorOrder(color[pixel])) {
                    cameraDepth[pixel] = depth
                    color[pixel] = faceColor
                }
            }
        }
    }

    func rasterizeClipped(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, color: SIMD4<UInt8>) {
        if min(a.z, b.z, c.z) >= nearDepth {
            rasterize(a, b, c, color: color)
            return
        }
        guard max(a.z, b.z, c.z) >= nearDepth else { return }

        var polygon: [SIMD3<Double>] = []
        var previous = c
        for vertex in [a, b, c] {
            let previousInside = previous.z >= nearDepth
            let inside = vertex.z >= nearDepth
            if previousInside != inside {
                // Interpolate from the endpoint nearest the plane to retain precision on long edges.
                let lower = previousInside ? vertex : previous
                let upper = previousInside ? previous : vertex
                let span = upper.z - lower.z
                let below = nearDepth - lower.z
                let above = upper.z - nearDepth
                var intersection = below <= above ? lower + (upper - lower) * (below / span)
                    : upper + (lower - upper) * (above / span)
                intersection.z = nearDepth
                polygon.append(intersection)
            }
            if inside { polygon.append(vertex) }
            previous = vertex
        }
        for i in 1..<(polygon.count - 1) {
            rasterize(polygon[0], polygon[i], polygon[i + 1], color: color)
        }
    }

    struct MaterialVertex {
        let point: SIMD3<Double>
        let barycentric: SIMD3<Double>
    }

    func rasterizeMaterial(_ object: PhotoObject, material: PhotoMaterial, surfaceIndex: Int, triangle: SIMD3<UInt32>,
                           vertices: (a: MaterialVertex, b: MaterialVertex, c: MaterialVertex),
                           sourceNormals: (a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>)?,
                           faceNormal: SIMD3<Double>,
                           facingNormal: SIMD3<Double>, doubleSided: Bool,
                           fragments: inout [Int: [ProjectedFragment]]) {
        let a = vertices.a.point, b = vertices.b.point, c = vertices.c.point
        let pa = frame.project(a), pb = frame.project(b), pc = frame.project(c)
        let area = edge(pa, pb, pc)
        guard area.isFinite, area != 0 else { return }
        let minX = max(0, ceil(min(pa.x, pb.x, pc.x) - 0.5))
        let maxX = min(Double(width - 1), floor(max(pa.x, pb.x, pc.x) - 0.5))
        let minY = max(0, ceil(min(pa.y, pb.y, pc.y) - 0.5))
        let maxY = min(Double(height - 1), floor(max(pa.y, pb.y, pc.y) - 0.5))
        guard minX <= maxX, minY <= maxY else { return }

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
        for y in Int(minY)...Int(maxY) {
            for x in Int(minX)...Int(maxX) {
                let sample = SIMD2<Double>(Double(x) + 0.5, Double(y) + 0.5)
                let e0 = edge(pb, pc, sample), e1 = edge(pc, pa, sample), e2 = edge(pa, pb, sample)
                guard accepts(e0, pb, pc), accepts(e1, pc, pa), accepts(e2, pa, pb) else { continue }
                let screenWeights = SIMD3<Double>(e0, e1, e2) / area
                let reciprocalDepth = simd_dot(screenWeights, reciprocalZ)
                guard reciprocalDepth.isFinite, reciprocalDepth > 0 else { continue }
                let depth = Float(1 / reciprocalDepth)
                guard depth.isFinite, depth > 0 else { continue }
                let vertexWeights = (vertices.a.barycentric * (screenWeights.x * reciprocalZ.x) +
                                     vertices.b.barycentric * (screenWeights.y * reciprocalZ.y) +
                                     vertices.c.barycentric * (screenWeights.z * reciprocalZ.z)) / reciprocalDepth
                let weights = SIMD3<Float>(Float(vertexWeights.x), Float(vertexWeights.y), Float(vertexWeights.z))
                let localNormal: SIMD3<Double>
                if let sourceNormals {
                    var interpolated = SIMD3<Double>(repeating: Double(weights.x)) * sourceNormals.a +
                        SIMD3<Double>(repeating: Double(weights.y)) * sourceNormals.b +
                        SIMD3<Double>(repeating: Double(weights.z)) * sourceNormals.c
                    if simd_length_squared(interpolated) > 0 {
                        interpolated = simd_normalize(interpolated)
                        if simd_dot(interpolated, faceNormal) < 0 { interpolated = -interpolated }
                        if doubleSided && simd_dot(interpolated, facingNormal) < 0 { interpolated = -interpolated }
                        localNormal = interpolated
                    } else {
                        localNormal = facingNormal
                    }
                } else {
                    localNormal = facingNormal
                }
                let illumination = Float(simd_dot(simd_normalize(localNormal), light))
                let brightness = 0.58 + 0.42 * max(0, illumination)
                guard let sampled = material.sample(attributes: PhotoMaterial.Attributes(
                    mesh: object.mesh, indices: triangle, weights: weights
                ), illumination: illumination, brightness: brightness),
                      sampled.x.isFinite, sampled.y.isFinite, sampled.z.isFinite, sampled.w.isFinite else { continue }
                let pixel = y * width + x
                switch material.alphaMode {
                case .opaque, .mask:
                    let opaque = SIMD4<Float>(sampled.x, sampled.y, sampled.z, 1)
                    let display = PhotoMaterial.display(opaque)
                    if depth < cameraDepth[pixel] ||
                        (depth == cameraDepth[pixel] && colorOrder(display) < colorOrder(color[pixel])) {
                        cameraDepth[pixel] = depth
                        color[pixel] = display
                    }
                case .blend:
                    let alpha = min(1, max(0, sampled.w))
                    guard alpha > 0 else { continue }
                    let fragment = ProjectedFragment(depth: depth, color: [sampled.x, sampled.y, sampled.z, alpha],
                                                     objectID: object.objectID, surfaceIndex: surfaceIndex)
                    var pixelFragments = fragments[pixel, default: []]
                    if let sameDepth = pixelFragments.firstIndex(where: {
                        $0.objectID == fragment.objectID && $0.surfaceIndex == surfaceIndex && $0.depth == depth
                    }) {
                        // A shared triangle edge can cover the same pixel twice. Keep one stable fragment.
                        if colorOrder(PhotoMaterial.display(sampled)) < colorOrder(PhotoMaterial.display(pixelFragments[sameDepth].color)) {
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

    var fragments: [Int: [ProjectedFragment]] = [:]
    for (surfaceIndex, object) in objects.enumerated() where object.mesh.indices.count >= 3 {
        try Task.checkCancellation()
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

        let indices = object.mesh.indices
        for i in stride(from: 0, to: indices.count - 2, by: 3) {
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
                        rasterizeMaterial(object, material: material, surfaceIndex: surfaceIndex, triangle: triangle,
                                          vertices: (a: clipped[0], b: clipped[part], c: clipped[part + 1]),
                                          sourceNormals: sourceNormals.map {
                                              (a: $0[first], b: $0[second], c: $0[third])
                                          },
                                          faceNormal: geometricNormal, facingNormal: facing,
                                          doubleSided: material.doubleSided, fragments: &fragments)
                    }
                }
                continue
            }
            // Keep the legacy opaque color-only route byte-for-byte unchanged.
            guard object.color.w == .max else { continue }
            // Keep both sides visible in the geometric preview.
            let facingNormal = (simd_dot(normal, a) <= 0 ? normal : -normal) / length
            let brightness = 0.58 + 0.42 * min(1, max(0, simd_dot(facingNormal, light)))
            let faceColor = SIMD4<UInt8>(
                UInt8((Double(object.color.x) * brightness).rounded()),
                UInt8((Double(object.color.y) * brightness).rounded()),
                UInt8((Double(object.color.z) * brightness).rounded()),
                .max
            )
            rasterizeClipped(a, b, c, color: faceColor)
        }
    }

    return ProjectedSurface(color: color, cameraDepth: cameraDepth, fragments: fragments)
}
