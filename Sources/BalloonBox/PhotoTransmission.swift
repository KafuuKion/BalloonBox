import Foundation
import simd

struct PhotoRayInterface: Equatable, Sendable {
    let point: SIMD3<Double>
    let incident: SIMD3<Double>
    let outgoing: SIMD3<Double>
    let fromIOR: Double
    let toIOR: Double
    let reflected: Bool
}

struct PhotoRayEvidence: Equatable, Sendable {
    let interfaces: [PhotoRayInterface]
    let terminalObject: UUID?
    let terminalPoint: SIMD3<Double>?
    let terminalProjection: SIMD2<Double>?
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

private struct RayBounds: Sendable {
    var lower = Point(repeating: .infinity)
    var upper = Point(repeating: -.infinity)

    mutating func include(_ other: Self) {
        lower = simd_min(lower, other.lower)
        upper = simd_max(upper, other.upper)
    }

    func intersects(_ ray: Ray, after floor: Double, before ceiling: Double) -> Bool {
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

    init(_ a: Point, _ b: Point, _ c: Point, surface: Int, indices: SIMD3<UInt32>) {
        origin = a
        edgeU = b - a
        edgeV = c - a
        bounds = RayBounds(lower: simd_min(a, simd_min(b, c)), upper: simd_max(a, simd_max(b, c)))
        self.surface = surface
        self.indices = indices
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

private struct PhotoRayScene: Sendable {
    struct Surface: Sendable {
        let owner: UUID?
        let color: SIMD4<UInt8>
        let isMembrane: Bool
        let reversesWinding: Bool
        let normals: [Point]?
    }

    private struct Node: Sendable {
        let bounds: RayBounds
        let start: Int
        let end: Int
        // An internal node stores its child indices in start and end.
        let axis: Int?
    }

    struct Hit {
        let triangle: Int
        let intersection: RayTriangle.Intersection
    }

    private var nodes: [Node] = []
    private(set) var triangles: [RayTriangle] = []
    private(set) var surfaces: [Surface] = []

    init(_ objects: [PhotoObject], membranes: Set<UUID>) throws {
        triangles.reserveCapacity(objects.reduce(0) { $0 + $1.mesh.indices.count / 3 })
        for object in objects where object.color.w == .max && object.mesh.indices.count >= 3 {
            try Task.checkCancellation()
            let surface = surfaces.count
            let isMembrane = object.objectID.map(membranes.contains) ?? false
            let normals = isMembrane ? object.mesh.normals?.map {
                Point(object.orientation.act($0 / object.size))
            } : nil
            surfaces.append(Surface(owner: object.objectID, color: object.color, isMembrane: isMembrane,
                                    reversesWinding: object.mesh.reversesWinding, normals: normals))
            let positions = object.mesh.positions.map {
                Point(object.position) + Point(object.orientation.act($0 * object.size))
            }
            let indices = object.mesh.indices
            for i in stride(from: 0, to: indices.count - 2, by: 3) {
                let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
                guard a < positions.count, b < positions.count, c < positions.count else { continue }
                let triangle = RayTriangle(positions[a], positions[b], positions[c], surface: surface,
                                           indices: [indices[i], indices[i + 1], indices[i + 2]])
                let areaSquared = simd_length_squared(simd_cross(triangle.edgeU, triangle.edgeV))
                if areaSquared > 0 && areaSquared.isFinite { triangles.append(triangle) }
            }
        }
        if !triangles.isEmpty { _ = try build(from: 0, to: triangles.count) }
    }

    private mutating func build(from start: Int, to end: Int) throws -> Int {
        if nodes.count.isMultiple(of: 256) { try Task.checkCancellation() }
        var bounds = RayBounds()
        var centers = RayBounds()
        for i in start..<end {
            let triangle = triangles[i]
            bounds.include(triangle.bounds)
            centers.lower = simd_min(centers.lower, triangle.centroid)
            centers.upper = simd_max(centers.upper, triangle.centroid)
        }
        let index = nodes.count
        nodes.append(Node(bounds: bounds, start: start, end: end, axis: nil))
        let size = centers.upper - centers.lower
        guard end - start > 8, simd_reduce_max(size) > 0 else { return index }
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
        let left = try build(from: start, to: split)
        let right = try build(from: split, to: end)
        nodes[index] = Node(bounds: bounds, start: left, end: right, axis: axis)
        return index
    }

    func nearest(_ ray: Ray, after minimum: Double, before maximum: Double, excluding previous: Int?) -> Hit? {
        guard !nodes.isEmpty, minimum < maximum else { return nil }
        var closest = maximum
        var hit: Hit?
        search(0, ray, minimum, previous, closest: &closest, hit: &hit)
        return hit
    }

    private func search(_ index: Int, _ ray: Ray, _ minimum: Double, _ previous: Int?,
                        closest: inout Double, hit: inout Hit?) {
        let node = nodes[index]
        guard node.bounds.intersects(ray, after: minimum, before: closest) else { return }
        if let axis = node.axis {
            let forward = ray.direction[axis] >= 0
            search(forward ? node.start : node.end, ray, minimum, previous, closest: &closest, hit: &hit)
            search(forward ? node.end : node.start, ray, minimum, previous, closest: &closest, hit: &hit)
        } else {
            for index in node.start..<node.end where index != previous {
                if let intersection = triangles[index].intersect(ray, after: minimum, before: closest) {
                    closest = intersection.distance
                    hit = Hit(triangle: index, intersection: intersection)
                }
            }
        }
    }
}

private struct PhotoRayTracer: Sendable {
    let scene: PhotoRayScene
    let camera: PhotoCameraGeometry
    let lighting: PhotoLighting.Shading?

    // Clear dielectric starting value. The asset supplies geometry, not an optical measurement.
    private static let membraneIOR = 1.5
    private static let light = simd_normalize(Point(-0.35, 0.65, -0.68))

    private func shade(_ surface: SIMD4<UInt8>, facing normal: Point) -> SIMD4<UInt8> {
        let viewNormal = camera.viewPoint(normal)
        if let lighting { return lighting.color(surface, facing: viewNormal) }
        let brightness = 0.58 + 0.42 * min(1, max(0, simd_dot(viewNormal, Self.light)))
        return [UInt8((Double(surface.x) * brightness).rounded()), UInt8((Double(surface.y) * brightness).rounded()),
                UInt8((Double(surface.z) * brightness).rounded()), .max]
    }

    private func bend(_ incident: Point, normal: Point, ratio: Double) -> (outgoing: Point, reflected: Bool) {
        let cosine = min(1, max(0, -simd_dot(incident, normal)))
        let discriminant = 1 - ratio * ratio * (1 - cosine * cosine)
        let reflected = discriminant < 0
        let outgoing = reflected ? incident + 2 * cosine * normal
            : ratio * incident + (ratio * cosine - sqrt(discriminant)) * normal
        return (simd_normalize(outgoing), reflected)
    }

    private func refraction(_ incident: Point, triangle: RayTriangle, weights: Point, normals: [Point]?,
                            outward: Point, entering: Bool, ratio: Double) -> (outgoing: Point, reflected: Bool) {
        let opposing = entering ? outward : -outward
        if let normals {
            let vertices = triangle.indices
            let interpolated = normals[Int(vertices.x)] * weights.x + normals[Int(vertices.y)] * weights.y +
                normals[Int(vertices.z)] * weights.z
            let unit = simd_normalize(interpolated)
            let smooth = simd_dot(unit, opposing) < 0 ? -unit : unit
            if simd_dot(incident, smooth) < 0 {
                let bent = bend(incident, normal: smooth, ratio: ratio)
                // Near silhouettes a smooth normal can send the ray into the wrong side of the real triangle.
                let side = simd_dot(bent.outgoing, opposing)
                if bent.reflected ? side > 0 : side < 0 { return bent }
            }
        }
        return bend(incident, normal: opposing, ratio: ratio)
    }

    func trace(_ sample: SIMD2<Double>, background: SIMD4<UInt8>, depth: Double,
               capture: Bool = false) -> (SIMD4<UInt8>, PhotoRayEvidence?) {
        let direction = camera.direction(for: sample)
        var ray = Ray(origin: camera.eye, direction: direction)
        let depthComponent = simd_dot(direction, camera.forward)
        var minimum = PhotoCameraGeometry.nearDepth / depthComponent
        var maximum = depth / depthComponent
        var previous: Int?
        var interfaces: [PhotoRayInterface] = []

        // Four interfaces suffice to cross both walls of an inflated shell. Extra events allow
        // internal reflections and complex neck paths while bounding trapped rays.
        for _ in 0..<24 {
            guard let hit = scene.nearest(ray, after: minimum, before: maximum, excluding: previous) else { break }
            let triangle = scene.triangles[hit.triangle]
            let surface = scene.surfaces[triangle.surface]
            let point = ray.origin + ray.direction * hit.intersection.distance
            let windingNormal = surface.reversesWinding ? -triangle.normal : triangle.normal
            let entering = simd_dot(ray.direction, windingNormal) < 0
            let opposingNormal = entering ? windingNormal : -windingNormal
            if !surface.isMembrane {
                let evidence = capture ? PhotoRayEvidence(interfaces: interfaces, terminalObject: surface.owner,
                    terminalPoint: point, terminalProjection: camera.project(camera.viewPoint(point - camera.eye)) / camera.dimensions) : nil
                return (shade(surface.color, facing: opposingNormal), evidence)
            }

            let from = entering ? 1 : Self.membraneIOR
            let to = entering ? Self.membraneIOR : 1
            let (outgoing, reflected) = refraction(ray.direction, triangle: triangle, weights: hit.intersection.barycentric,
                                                   normals: surface.normals, outward: windingNormal,
                                                   entering: entering, ratio: from / to)
            if capture {
                interfaces.append(PhotoRayInterface(point: point, incident: ray.direction, outgoing: outgoing,
                                                    fromIOR: from, toIOR: to, reflected: reflected))
            }
            previous = hit.triangle
            ray = Ray(origin: point, direction: outgoing)
            // Reject numerical re-hits without shifting either wall's physical intersection.
            minimum = 64 * max(1, simd_reduce_max(simd_abs(point))).ulp
            maximum = .infinity
        }

        // A photo has no off-axis surfaces. For a 3D miss use the original fixed-camera pixel.
        let evidence = interfaces.isEmpty ? nil : PhotoRayEvidence(interfaces: interfaces, terminalObject: nil,
                                                                   terminalPoint: nil, terminalProjection: nil)
        return (background, evidence)
    }
}

private struct PhotoRayRows: Sendable {
    let first: Int
    let pixels: RGBAImage
    let rays: [Int: PhotoRayEvidence]
}

func renderPhotoTransmission(
    _ objects: [PhotoObject], membranes: Set<UUID>, camera: WorkspaceCamera, photo: FixedCameraPhoto,
    depthScale: Float?, width: Int, height: Int, captureEvidence: Bool, lighting: PhotoLighting?
) async throws -> (RGBAImage, PhotoTransmissionEvidence?) {
    let geometry = try PhotoCameraGeometry(camera: camera, intrinsics: photo.depth?.intrinsics, width: width, height: height)
    let tracer = PhotoRayTracer(scene: try PhotoRayScene(objects, membranes: membranes), camera: geometry,
                                lighting: lighting.map { PhotoLighting.Shading($0, camera: geometry) })
    let background = try RGBAImage(photo.color, width: width, height: height)
    let offsets: [SIMD2<Double>] = [[0.25, 0.25], [0.75, 0.25], [0.25, 0.75], [0.75, 0.75]]
    let workers = ProcessInfo.processInfo.activeProcessorCount
    let rowsPerWorker = (height - 1) / workers + 1
    return try await withThrowingTaskGroup(of: PhotoRayRows.self) { group in
        for first in stride(from: 0, to: height, by: rowsPerWorker) {
            group.addTask {
                let end = min(first + rowsPerWorker, height)
                var pixels = RGBAImage(width: width, height: end - first)
                var rays: [Int: PhotoRayEvidence] = [:]
                for y in first..<end {
                    try Task.checkCancellation()
                    for x in 0..<width {
                        let index = y * width + x
                        let point = SIMD2(Double(x), Double(y))
                        let base = background[index]
                        let depth: Double
                        if let depthScale, let sample = photo.depth?.value(x: x, y: y, colorWidth: width, colorHeight: height) {
                            depth = Double(depthScale) * Double(sample)
                        } else {
                            depth = .infinity
                        }
                        var sum = SIMD4<UInt16>(repeating: 0)
                        for offset in offsets {
                            let (color, _) = tracer.trace(point + offset, background: base, depth: depth)
                            sum &+= SIMD4<UInt16>(truncatingIfNeeded: color)
                        }
                        pixels[index - first * width] = SIMD4<UInt8>(truncatingIfNeeded: (sum &+ 2) / 4)
                        if captureEvidence {
                            rays[index] = tracer.trace(point + SIMD2(repeating: 0.5), background: base, depth: depth, capture: true).1
                        }
                    }
                }
                return PhotoRayRows(first: first, pixels: pixels, rays: rays)
            }
        }
        var result = RGBAImage(width: width, height: height)
        var rays: [Int: PhotoRayEvidence] = [:]
        for try await rows in group {
            result.copyRows(from: rows.pixels, at: rows.first)
            if captureEvidence { rays.merge(rows.rays, uniquingKeysWith: { _, later in later }) }
        }
        return (result, captureEvidence ? PhotoTransmissionEvidence(width: width, height: height, rays: rays) : nil)
    }
}
