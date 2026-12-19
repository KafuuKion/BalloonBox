import Foundation
import simd

/// Rigid prop dynamics in the scene's metre, second and +Y-up coordinate system.
@MainActor
enum PropRigidDynamics {
    private typealias Point = SIMD3<Double>

    private struct Box {
        let center: Point
        let half: Point

        static func matching(_ mesh: ImportedRigidContact) -> Self? {
            guard mesh.triangles.count == 12, let bounds = mesh.nodes.first?.bounds else { return nil }
            let lower = Point(bounds.lower), upper = Point(bounds.upper)
            guard simd_reduce_min(upper - lower) > 0 else { return nil }
            var faces = [[Set<Point>]](repeating: [], count: 6)
            for index in mesh.triangles.indices {
                let triangle = mesh[index]
                let corners: Set<Point> = [triangle.a, triangle.b, triangle.c]
                guard corners.allSatisfy({ point in (0..<3).allSatisfy { point[$0] == lower[$0] || point[$0] == upper[$0] } })
                else { return nil }
                let bounds = mesh.triangles[index].bounds
                guard let axis = (0..<3).first(where: { bounds.lower[$0] == bounds.upper[$0] }) else { return nil }
                let side = Double(bounds.lower[axis]) == lower[axis] ? 0 : 1
                faces[2 * axis + side].append(corners)
            }
            for triangles in faces {
                guard triangles.count == 2 else { return nil }
                let diagonal = Array(triangles[0].intersection(triangles[1]))
                guard diagonal.count == 2,
                      (0..<3).count(where: { diagonal[0][$0] != diagonal[1][$0] }) == 2 else { return nil }
            }
            return Self(center: (lower + upper) / 2, half: (upper - lower) / 2)
        }

        func mesh() -> ImportedRigidContact {
            ImportedRigidContact(meshes: [PhotoMesh(positions: PhotoMesh.unitBox.positions.map {
                SIMD3<Float>(center + Point($0) * 2 * half)
            }, indices: PhotoMesh.unitBox.indices)])
        }
    }

    private enum Shape {
        case sphere(Double)
        case box(Box)
        case mesh(ImportedRigidContact)

        init?(_ object: SceneObject) {
            switch object.kind {
            case .sphere, .balloon:
                self = .sphere(Double(object.collisionRadius))
            case .box:
                self = .box(Box(center: .zero, half: Point(object.size) / 2))
            case .imported(let model):
                guard let surface = model.rigidContact else { return nil }
                // A source mesh made of the six complete rectangular faces
                // has the same finite geometry as an oriented cuboid.
                if !object.isBalloon, let box = Box.matching(surface) {
                    self = .box(box)
                } else {
                    self = .mesh(surface)
                }
            // A fixed or released inflatable meets props with the wall at its current gas, from either side.
            // Its editor bounds describe MAX and would leave a deflated balloon floating above the ground.
            case .roundOpen(let balloon):
                guard let air = object.inflation?.air,
                      let surface = balloon.builtContactSurface(air: air) ?? balloon.contactSurface(air: air),
                      !surface.isEmpty else { return nil }
                self = .mesh(surface)
            case .vrm:
                return nil
            }
        }

        var localBounds: Box {
            switch self {
            case .sphere(let radius):
                return Box(center: .zero, half: Point(repeating: radius))
            case .box(let bounds):
                return bounds
            case .mesh(let mesh):
                let bounds = mesh.nodes[0].bounds
                let lower = Point(bounds.lower), upper = Point(bounds.upper)
                return Box(center: (upper + lower) / 2, half: (upper - lower) / 2)
            }
        }
    }

    private struct Body {
        let shape: Shape
        let bounds: Box
        let inverseMass: Double
        let inverseInertia: Point
        let isBalloon: Bool
        let isCompliant: Bool
        let radius: Double
        let contactTolerance: Double
        /// An inflatable balloon's mouth, in its own frame: its wall is a sheet open there (BB-D33), met from either side
        /// (BB-D48).
        let sheetMouth: Point?
        var position: Point
        var rotation: simd_quatd {
            didSet { orientedBounds = Self.orientedBounds(of: shape, bounds, rotation) }
        }
        var velocity: Point
        var angularVelocity: Point
        var rotated = false
        /// The rotated bounds centre offset and half extent, which change with the rotation only.
        /// The pair loop tests every pair on each pass, while the rotation changes once a substep.
        private var orientedBounds: (centerOffset: Point, half: Point)?

        init?(_ object: SceneObject, isManipulated: Bool, isCompliant: Bool) {
            // An object out of physics (BX-38) neither moves nor blocks anything.
            guard object.participatesInPhysics, let shape = Shape(object) else { return nil }
            self.shape = shape
            bounds = shape.localBounds
            let size = Point(object.size)
            // Scene units are metres. Imported bodies use the editor pivot and
            // uniform bounding-volume mass and inertia as material defaults.
            let dimensions = simd_max(size, Point(repeating: 0.001))
            let canMove = !object.fixed && !isManipulated
            radius = Double(object.collisionRadius)
            let mass: Double
            if case .sphere = shape {
                mass = max(1e-9, 4 / 3 * .pi * radius * radius * radius)
            } else {
                mass = dimensions.x * dimensions.y * dimensions.z
            }
            // A prop resting on an inflatable balloon's wall is left touching it, not 20 µm into it: its pause check
            // (BX-23) is the strict crossing test of imported shells (BB-D33).
            contactTolerance = object.kind.roundOpenBalloon != nil ? 1e-7 :
                max(1e-7, min(0.00002, simd_reduce_min(dimensions) * 0.0001))
            sheetMouth = object.kind.roundOpenBalloon.map { Point($0.mouth) }
            isBalloon = object.isBalloon
            self.isCompliant = isCompliant
            inverseMass = canMove ? 1 / (mass * (isBalloon ? 0.025 : 1)) : 0
            if sheetMouth != nil {
                // Keep a constant material mass as gas changes. Estimate the inertia and centre of
                // mass from the current wall, since the editor pivot stays at the centre of MAX.
                let extent = simd_max(2 * bounds.half, Point(repeating: 0.001))
                let square = extent * extent
                inverseInertia = 12 * inverseMass / Point(square.y + square.z, square.x + square.z, square.x + square.y)
            } else if isBalloon {
                inverseInertia = .zero
            } else if case .sphere = shape {
                inverseInertia = Point(repeating: 2.5 * inverseMass / max(1e-6, radius * radius))
            } else {
                let square = dimensions * dimensions
                inverseInertia = 12 * inverseMass / Point(square.y + square.z, square.x + square.z, square.x + square.y)
            }
            let pose = MembranePose(object)
            position = pose.origin
            rotation = pose.rotation
            velocity = canMove ? Point(object.velocity) : .zero
            angularVelocity = canMove ? Point(object.angularVelocity) : .zero
            orientedBounds = Self.orientedBounds(of: shape, bounds, rotation)
        }

        /// The same arithmetic `boundsInScene()` used to repeat for every pair, so results are unchanged.
        private static func orientedBounds(of shape: Shape, _ bounds: Box,
                                           _ rotation: simd_quatd) -> (centerOffset: Point, half: Point)? {
            if case .sphere = shape { return nil }
            let matrix = simd_double3x3(rotation)
            let half = simd_abs(matrix[0]) * bounds.half.x + simd_abs(matrix[1]) * bounds.half.y +
                simd_abs(matrix[2]) * bounds.half.z
            return (rotation.act(bounds.center), half)
        }

        var isMovableProp: Bool { !isBalloon && inverseMass > 0 }
        var isReleasedWall: Bool { sheetMouth != nil && inverseMass > 0 }
        var massCenter: Point { isReleasedWall ? position + rotation.act(bounds.center) : position }

        mutating func turn(by vector: Point) {
            let angle = simd_length(vector)
            guard angle > 1e-12 else { return }
            let center = massCenter
            rotation = simd_normalize(simd_quatd(angle: angle, axis: vector / angle) * rotation)
            if isReleasedWall { position = center - rotation.act(bounds.center) }
            rotated = true
        }
        var floorClearance: Double {
            let bounds = boundsInScene()
            return max(0, bounds.center.y - bounds.half.y)
        }

        func boundsInScene() -> Box {
            guard let orientedBounds else { return Box(center: position, half: bounds.half) }
            return Box(center: position + orientedBounds.centerOffset, half: orientedBounds.half)
        }

        func angularResponse(to torque: Point) -> Point {
            rotation.act(inverseInertia * rotation.inverse.act(torque))
        }

        mutating func integrate(_ dt: Double) {
            velocity.y -= 9.81 * dt
            position += velocity * dt
            let speed = simd_length(angularVelocity)
            guard speed > 1e-8 else { return }
            if isReleasedWall {
                turn(by: angularVelocity * dt)
            } else {
                rotation = simd_normalize(simd_quatd(angle: speed * dt, axis: angularVelocity / speed) * rotation)
                rotated = true
            }
            angularVelocity *= exp(-0.45 * dt)
        }

        @MainActor
        func store(in object: inout SceneObject) {
            object.position = SIMD3<Float>(position)
            object.velocity = SIMD3<Float>(velocity)
            if isMovableProp || isReleasedWall {
                object.angularVelocity = SIMD3<Float>(angularVelocity)
                if rotated { object.rotationDegrees = SceneState.rotationDegrees(for: rotation) }
            }
        }
    }

    /// What the first contact pass found of a mesh prop near the inner side of an inflatable's wall (BX-50), kept across
    /// passes and substeps while the wall and meshes stay the same and the prop moves within `margin` (or reusing
    /// nearest-face hints and known-outside wall bounds across listings).
    private final class InsideMeshCache {
        /// How far a point of the prop may move from where it was listed, metres, before the list is made again.
        static let margin = 5e-4
        let sheetToken: UInt64
        let propToken: UInt64
        var position: Point = .zero
        var rotation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        /// The wall's pose when listed: a wall moved since (an open balloon not fixed in place, pushed by another prop in
        /// the same pass) is listed again.
        var wallPosition: Point = .zero
        var wallRotation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        var skin: Double = 0
        var band: Double = 0
        var hasList = false
        /// The farthest a vertex lies from the prop's origin, metres.
        let radius: Double
        /// The vertices of the prop's faces near the wall, by index, each with its distance to the wall (infinity beyond
        /// half its longest edge and the margin) and whether it had passed it.
        var vertices: [(index: Int, distance: Double, past: Bool)] = []
        /// Their edges, as places in `vertices`, with their lengths.
        var edges: [(a: Int, b: Int, length: Double)] = []
        /// The wall's vertices within the prop's reach and the margin of its centre, by index, in order, each with whether
        /// it was within the prop and, if not, how far it was from the prop's surface (infinity beyond the margin): one
        /// farther from it than it has since moved in the prop's frame has not changed sides, so a later pass leaves it be.
        var wallVertices: [(index: Int, inside: Bool, distance: Double)] = []
        /// The mesh's support points in its own frame (`insideContacts`).
        let supports: [Point]
        /// The wall's faces each of `edges` can cross until the list is made again.
        let edgeFaces = EdgeFaces(count: 0)

        var vertexHints: [Int32]
        var supportHints: [Int32]
        var nodeHints: [Int32]
        var wallVertexHints: [Int32]
        var wallOutsideBound: [Double]
        var wallOutsideStamp: [UInt32]
        var wallOutsideGen: UInt32 = 0
        var wallOutsidePosition: Point = .zero
        var wallOutsideRotation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        var wallOutsideValid = false

        var nearestStack: [(index: Int, squared: Double)] = []
        var rayScratch = ImportedRigidContact.RayScratch()
        var sideScratch: [Bool] = []
        var candidateScratch: [Int] = []
        var bvhStackScratch: [Int] = []
        var faceScratch: [Int] = []
        var halfScratch: [Double] = []
        var endsScratch: [UInt64] = []
        var slotScratch: [Int] = []
        var orderScratch: [Int] = []
        var vertexFoundScratch: [Bool] = []
        var edgeCutsScratch: [Double] = []

        init(sheetToken: UInt64, propToken: UInt64, radius: Double, supports: [Point],
             propVertexCount: Int, propNodeCount: Int, wallVertexCount: Int) {
            self.sheetToken = sheetToken
            self.propToken = propToken
            self.radius = radius
            self.supports = supports
            vertexHints = [Int32](repeating: -1, count: propVertexCount)
            supportHints = [Int32](repeating: -1, count: supports.count)
            nodeHints = [Int32](repeating: -1, count: propNodeCount)
            wallVertexHints = [Int32](repeating: -1, count: wallVertexCount)
            wallOutsideBound = [Double](repeating: 0, count: wallVertexCount)
            wallOutsideStamp = [UInt32](repeating: 0, count: wallVertexCount)
        }
    }

    private struct InsideMeshKey: Hashable {
        let propID: UUID
        let wallID: UUID
    }

    private static var insideMeshCacheStore: [InsideMeshKey: (cache: InsideMeshCache, step: UInt64)] = [:]
    private static var insideMeshStepCounter: UInt64 = 0

    /// The wall's faces near each edge of an `InsideMeshCache`, gathered the first pass the edge comes near enough to
    /// the wall to need them, as a stretch of `faces` by edge (nil until then).
    private final class EdgeFaces {
        var spans: [Range<Int>?]
        var faces: [Int] = []
        var stack: [Int] = []
        init(count: Int) { spans = Array(repeating: nil, count: count) }
    }

    private struct Contact {
        /// Unit normal pointing from the second body toward the first.
        let normal: Point
        let depth: Double
        let point: Point

        var reversed: Self { Self(normal: -normal, depth: depth, point: point) }
    }

    /// A prop's mass, its inertia about its origin along its own axes, and how far its surface reaches from the origin,
    /// as this step takes them, so a denting wall moves it with the same (BB-D39).
    static func massProperties(of object: SceneObject) -> (mass: Double, inertia: SIMD3<Double>, reach: Double)? {
        guard let body = Body(object, isManipulated: false, isCompliant: false), body.inverseMass > 0 else { return nil }
        let mass = 1 / body.inverseMass
        let inertia = Point(1 / body.inverseInertia.x, 1 / body.inverseInertia.y, 1 / body.inverseInertia.z)
        let reach: Double
        switch body.shape {
        case .sphere(let radius): reach = radius
        case .box(let box): reach = simd_length(simd_abs(box.center) + box.half)
        case .mesh(let mesh): reach = mesh.surfaceVertices.reduce(0) { max($0, simd_length(Point($1))) }
        }
        return (mass, inertia, reach)
    }

    static func finitePlacementMesh(for object: SceneObject) -> ImportedRigidContact? {
        switch object.kind {
        case .imported(let model):
            return model.rigidContact
        case .box:
            return Box(center: .zero, half: Point(object.size) / 2).mesh()
        default:
            return nil
        }
    }

    /// Use the same finite colliders and depth tolerance as the rigid step.
    /// In a paused placement both bodies stay put until the user clears the pair.
    static func propPenetrations(in objects: [SceneObject]) -> Set<UUID> {
        let props = objects.compactMap { object -> (id: UUID, body: Body)? in
            guard !object.isBalloon, object.supportsFixing,
                  let body = Body(object, isManipulated: false, isCompliant: false) else { return nil }
            return (object.id, body)
        }
        var affected: Set<UUID> = []
        for index in props.indices where props[index].body.isMovableProp {
            let (id, body) = props[index]
            for other in props.indices {
                let (obstacleID, obstacle) = props[other]
                // The rigid step visits each pair of free props only once.
                guard !obstacle.isMovableProp || other > index,
                      let hit = contact(body, obstacle) else { continue }
                // The solver publishes positions as Float. A settled contact
                // can round just beyond its solved depth at the stored pose.
                let centres = simd_max(simd_abs(body.position), simd_abs(obstacle.position))
                let positionResolution = Double(Float(simd_reduce_max(centres)).ulp)
                let tolerance = min(body.contactTolerance, obstacle.contactTolerance) + positionResolution
                guard hit.depth > tolerance else { continue }
                affected.insert(id)
                affected.insert(obstacleID)
            }
        }
        return affected
    }

    /// One step of the free props and released inflatable balloons. `heldIDs` are free props a denting wall carries (BB-D39): its solve moves them, and
    /// here they stand still and push others like a dragged prop.
    /// Returns the props that met an inflatable balloon's wall (BB-D39).
    @discardableResult
    static func advance(_ objects: inout [SceneObject], step: Float, manipulatedID: UUID?,
                        compliantBalloonIDs: Set<UUID> = [], heldIDs: Set<UUID> = [],
                        wallForces: [UUID: OpenBalloonSurfaceForce.Resultant] = [:]) -> Set<UUID> {
        guard objects.contains(where: {
            !$0.fixed && (!$0.isBalloon || $0.kind.roundOpenBalloon != nil) && $0.participatesInPhysics &&
                $0.id != manipulatedID && !heldIDs.contains($0.id)
        }) else { return [] }
        var bodies = objects.map {
            Body($0, isManipulated: $0.id == manipulatedID || heldIDs.contains($0.id),
                 isCompliant: compliantBalloonIDs.contains($0.id))
        }
        let released = bodies.indices.filter { bodies[$0]?.isReleasedWall == true }
        let props = bodies.indices.filter { bodies[$0]?.isMovableProp == true }
        let movable = props + released
        guard !movable.isEmpty else { return [] }
        let forces = released.reduce(into: [Int: OpenBalloonSurfaceForce.Resultant]()) {
            $0[$1] = wallForces[objects[$1].id]
        }
        // Always query a wall from the prop side, including fixed props when a balloon falls
        // onto them. A free prop and a released wall must exchange just one impulse per pass.
        let participants = released.isEmpty ? props : bodies.indices.filter { bodies[$0]?.isBalloon == false }
        var metWalls: Set<UUID> = []

        let travelRatio = movable.reduce(0.0) { largest, index in
            guard let body = bodies[index] else { return largest }
            let width = max(0.004, 2 * simd_reduce_min(body.bounds.half))
            let speed = simd_length(body.velocity) + simd_length(body.angularVelocity) * simd_length(body.bounds.half)
            let acceleration = forces[index].map {
                let push = body.rotation.act($0.localNewtons)
                let lever = body.rotation.act($0.localPoint - body.bounds.center)
                let turn = body.angularResponse(to: simd_cross(lever, push))
                return simd_length(push) * body.inverseMass + simd_length(turn) * simd_length(body.bounds.half)
            } ?? 0
            return max(largest, (speed + (9.81 + acceleration) * Double(step)) * Double(step) / (0.4 * width))
        }
        let subdivisions = Int(min(8, max(1, ceil(travelRatio))))
        let dt = Double(step) / Double(subdivisions)
        var touchedBalloons: Set<Int> = []
        let movableProp = bodies.map { $0?.isMovableProp == true }
        let allBodies = Array(bodies.indices)
        // Each body's current scene bounds, kept with the body. `contact(_:_:)` begins with the same
        // overlap test, so testing it here first skips copying the bodies of pairs that cannot touch.
        var sceneBounds = bodies.map { $0?.boundsInScene() }
        // A free prop keeps to the side of an inflatable's open wall its centre starts the step on (BB-D48): from inside,
        // it meets the wall's inner side. Pairs of (prop, wall).
        var inside: Set<SIMD2<Int>> = []
        for wall in bodies.indices {
            guard let sheet = bodies[wall], sheet.sheetMouth != nil, let wallBounds = sceneBounds[wall] else { continue }
            for index in participants {
                guard let body = bodies[index], body.isMovableProp || sheet.isReleasedWall,
                      let bounds = sceneBounds[index], overlaps(bounds, wallBounds),
                      isInside(body, sheet) else { continue }
                inside.insert([index, wall])
            }
        }
        insideMeshStepCounter &+= 1
        let currentAdvanceStep = insideMeshStepCounter
        for _ in 0..<subdivisions {
            for index in movable {
                if let load = forces[index], var body = bodies[index] {
                    let impulse = body.rotation.act(load.localNewtons) * dt
                    let lever = body.rotation.act(load.localPoint - body.bounds.center)
                    body.velocity += impulse * body.inverseMass
                    body.angularVelocity += body.angularResponse(to: simd_cross(lever, impulse))
                    bodies[index] = body
                }
                bodies[index]?.integrate(dt)
                sceneBounds[index] = bodies[index]?.boundsInScene()
            }

            // Several contact passes allow a supported prop to pass load through a stack.
            // An active pair is solved once per pass in scene order.
            for _ in 0..<4 {
                var foundContact = false
                for index in released {
                    guard var wall = bodies[index], let contact = floorContact(wall, inflatable: objects[index]) else { continue }
                    resolveFloor(contact, on: &wall)
                    bodies[index] = wall
                    sceneBounds[index] = wall.boundsInScene()
                    foundContact = true
                }
                for index in participants {
                    guard var body = bodies[index] else { continue }
                    if body.isMovableProp, let contact = floorContact(body) {
                        resolveFloor(contact, on: &body)
                        foundContact = true
                    }
                    var bodyBounds = body.boundsInScene()
                    let candidates = body.isMovableProp ? allBodies : released
                    for other in candidates where other != index {
                        guard !movableProp[other] || other > index, let otherBounds = sceneBounds[other],
                              overlaps(bodyBounds, otherBounds), var obstacle = bodies[other] else { continue }
                        if inside.contains([index, other]), case .mesh(let sheet) = obstacle.shape {
                            let key = InsideMeshKey(propID: objects[index].id, wallID: objects[other].id)
                            var cache = insideMeshCacheStore[key]?.cache
                            let contacts = insideContacts(body, sheet, on: obstacle, step: dt, cache: &cache)
                            if let cache {
                                insideMeshCacheStore[key] = (cache, currentAdvanceStep)
                            }
                            guard resolveInside(contacts, on: &body, wall: &obstacle, step: dt) else { continue }
                        } else {
                            guard let contact = contact(body, obstacle) else { continue }
                            resolve(contact, between: &body, and: &obstacle)
                        }
                        bodyBounds = body.boundsInScene()
                        foundContact = true
                        if obstacle.sheetMouth != nil && body.isMovableProp { metWalls.insert(objects[index].id) }
                        if obstacle.inverseMass > 0 {
                            bodies[other] = obstacle
                            sceneBounds[other] = obstacle.boundsInScene()
                            if obstacle.isBalloon && obstacle.sheetMouth == nil { touchedBalloons.insert(other) }
                        }
                    }
                    bodies[index] = body
                    sceneBounds[index] = bodyBounds
                }
                for index in touchedBalloons.sorted() {
                    guard var balloon = bodies[index] else { continue }
                    let depth = balloon.radius - balloon.position.y
                    if depth > 0 {
                        resolveFloor(Contact(normal: [0, 1, 0], depth: depth,
                                             point: [balloon.position.x, 0, balloon.position.z]), on: &balloon)
                        bodies[index] = balloon
                        sceneBounds[index] = balloon.boundsInScene()
                    }
                }
                if !foundContact { break }
            }
        }
        for index in movable { bodies[index]?.store(in: &objects[index]) }
        for index in touchedBalloons { bodies[index]?.store(in: &objects[index]) }
        if insideMeshCacheStore.count > 16 {
            insideMeshCacheStore = insideMeshCacheStore.filter { currentAdvanceStep &- $0.value.step <= 120 }
        }
        return metWalls
    }

    private static func floorContact(_ body: Body, inflatable object: SceneObject? = nil) -> Contact? {
        let broad = body.boundsInScene()
        let tolerance = 1e-7
        guard object != nil || broad.center.y - broad.half.y <= tolerance else { return nil }
        let up = Point(0, 1, 0)
        let support: Point
        switch body.shape {
        case .sphere(let radius):
            support = body.position - radius * up
        case .box(let box):
            support = OrientedBox(box, on: body).support(in: -up).point
        case .mesh(let mesh):
            let localUp = body.rotation.inverse.act(up)
            let point: Point?
            if let object, let balloon = object.kind.roundOpenBalloon, let air = object.inflation?.air {
                point = balloon.floorSupport(air: air, contactToken: mesh.cacheToken, localUp: localUp)
            } else {
                point = mesh.propSupport(along: localUp, maximum: tolerance - body.position.y, tolerance: body.contactTolerance)
            }
            guard let point else { return nil }
            support = body.position + body.rotation.act(point)
        }
        let supportSpeed = body.velocity + simd_cross(body.angularVelocity, support - body.massCenter)
        guard support.y < 0 || (support.y <= tolerance && supportSpeed.y < 0) else { return nil }
        return Contact(normal: up, depth: max(0, -support.y), point: support)
    }

    private static func resolveFloor(_ contact: Contact, on body: inout Body) {
        let offset = contact.point - body.massCenter
        body.position += contact.normal * contact.depth
        applyImpulse(contact.normal, offset: offset, otherOffset: .zero, to: &body,
                     otherVelocity: .zero, other: nil, restitution: 0.2)
    }

    private static func resolve(_ contact: Contact, between a: inout Body, and b: inout Body) {
        let offsetA = contact.point - a.massCenter
        let offsetB = contact.point - b.massCenter
        let sum = a.inverseMass + b.inverseMass
        let compliant = a.isCompliant || b.isCompliant
        let tolerance = min(a.contactTolerance, b.contactTolerance)
        let allowedDepth = compliant ? min(0.00065, 0.01 * min(a.radius, b.radius)) : tolerance
        let separation = max(0, contact.depth - allowedDepth)
        var moveA = separation * a.inverseMass / sum
        if b.inverseMass > 0 && contact.normal.y < 0 {
            moveA = min(moveA, a.floorClearance / -contact.normal.y)
        } else if a.inverseMass > 0 && contact.normal.y > 0 {
            moveA = separation - min(separation - moveA, b.floorClearance / contact.normal.y)
        }
        a.position += contact.normal * moveA
        b.position -= contact.normal * (separation - moveA)
        let velocity = b.velocity + simd_cross(b.angularVelocity, offsetB)
        let impulse = applyImpulse(contact.normal, offset: offsetA, otherOffset: offsetB, to: &a,
                                   otherVelocity: velocity, other: b, restitution: compliant ? 0 : 0.22)
        b.velocity -= b.inverseMass * impulse
        b.angularVelocity -= b.angularResponse(to: simd_cross(offsetB, impulse))
    }

    @discardableResult
    private static func applyImpulse(_ normal: Point, offset: Point, otherOffset: Point, to a: inout Body,
                                     otherVelocity: Point, other b: Body?, restitution: Double) -> Point {
        var otherVelocity = otherVelocity
        let inverseMass = a.inverseMass + (b?.inverseMass ?? 0)
        func effectiveInverseMass(for direction: Point) -> Double {
            let angularA = simd_cross(a.angularResponse(to: simd_cross(offset, direction)), offset)
            let angularB = b.map { simd_cross($0.angularResponse(to: simd_cross(otherOffset, direction)), otherOffset) } ?? .zero
            return inverseMass + simd_dot(direction, angularA + angularB)
        }
        func impulseOnA(_ impulse: Point) {
            a.velocity += a.inverseMass * impulse
            a.angularVelocity += a.angularResponse(to: simd_cross(offset, impulse))
        }
        let approach = simd_dot(a.velocity + simd_cross(a.angularVelocity, offset) - otherVelocity, normal)
        guard approach < 0 else { return .zero }
        let bounce = approach < -0.45 ? restitution : 0
        let magnitude = -(1 + bounce) * approach / effectiveInverseMass(for: normal)
        let normalImpulse = magnitude * normal
        impulseOnA(normalImpulse)
        if let b {
            otherVelocity -= b.inverseMass * normalImpulse +
                simd_cross(b.angularResponse(to: simd_cross(otherOffset, normalImpulse)), otherOffset)
        }
        let slip = a.velocity + simd_cross(a.angularVelocity, offset) - otherVelocity
        let tangent = slip - simd_dot(slip, normal) * normal
        let speed = simd_length(tangent)
        guard speed > 1e-8 else { return normalImpulse }
        let direction = tangent / speed
        let friction = -min(0.55 * magnitude, speed / effectiveInverseMass(for: direction)) * direction
        impulseOnA(friction)
        return normalImpulse + friction
    }

    private static func overlaps(_ a: Box, _ b: Box) -> Bool {
        simd_reduce_min(a.half + b.half - simd_abs(a.center - b.center)) > 0
    }

    private static func contact(_ a: Body, _ b: Body) -> Contact? {
        guard overlaps(a.boundsInScene(), b.boundsInScene()) else { return nil }
        switch (a.shape, b.shape) {
        case (.sphere(let radiusA), .sphere(let radiusB)):
            let offset = a.position - b.position
            let distance = simd_length(offset)
            let depth = radiusA + radiusB - distance
            guard depth > 0 else { return nil }
            let normal = distance > 1e-9 ? offset / distance : Point(0, 1, 0)
            let point = b.position + (radiusB - depth / 2) * normal
            return Contact(normal: normal, depth: depth, point: point)
        case (.sphere(let radius), .box(let box)):
            return sphereBox(a.position, radius: radius, box: OrientedBox(box, on: b))
        case (.box(let box), .sphere(let radius)):
            return sphereBox(b.position, radius: radius, box: OrientedBox(box, on: a))?.reversed
        case (.sphere(let radius), .mesh(let mesh)):
            return sphereMesh(a.position, radius: radius, mesh: mesh, on: b)
        case (.mesh(let mesh), .sphere(let radius)):
            return sphereMesh(b.position, radius: radius, mesh: mesh, on: a)?.reversed
        case (.box(let boxA), .box(let boxB)):
            // With two free bodies the upward body can take the remainder of
            // the separation when floor contact limits the body's downward travel.
            let floorClearance = SIMD2(b.inverseMass > 0 ? .infinity : a.floorClearance,
                                       a.inverseMass > 0 || b.inverseMass == 0 ? .infinity : b.floorClearance)
            return boxBox(OrientedBox(boxA, on: a), OrientedBox(boxB, on: b),
                          floorClearance: floorClearance)
        case (.mesh(let meshA), .mesh(let meshB)):
            return meshMesh(meshA, on: a, meshB, on: b)
        case (.box(let box), .mesh(let mesh)):
            return meshBox(mesh, on: b, box, on: a)?.reversed
        case (.mesh(let mesh), .box(let box)):
            return meshBox(mesh, on: a, box, on: b)
        }
    }

    /// Whether `prop`'s centre lies inside the wall `balloon` shows at its gas, by the test this step meets the wall with
    /// (BB-D48), so a denting wall's solve takes the props this step keeps inside as inside too (BB-D52).
    static func isInside(_ prop: SceneObject, inflatable balloon: SceneObject) -> Bool {
        guard balloon.kind.roundOpenBalloon != nil, let body = Body(prop, isManipulated: false, isCompliant: false),
              let wall = Body(balloon, isManipulated: false, isCompliant: false) else { return false }
        return isInside(body, wall)
    }

    /// The same test for `prop` at `pose` against the wall `surface` (in the balloon's own frame) of an inflatable posed
    /// at `frame`: for a wall about to be shown, before it is (BX-50).
    static func isInside(_ prop: SceneObject, at pose: MembranePose, wall surface: ImportedRigidContact,
                         of balloon: OpenBalloon, frame: MembranePose) -> Bool {
        guard var body = Body(prop, isManipulated: false, isCompliant: false) else { return false }
        body.position = pose.origin
        body.rotation = pose.rotation
        let centre = frame.rotation.inverse.act(materialPoint(of: body) - frame.origin)
        return encloses(surface, mouth: Point(balloon.mouth), centre)
    }

    /// Whether the actual displayed wall supports this free prop from within at its current rigid pose.
    static func hasInnerBearing(_ prop: SceneObject, on inflatable: SceneObject, step: Double) -> Bool {
        guard let body = Body(prop, isManipulated: false, isCompliant: false), body.isMovableProp,
              let wall = Body(inflatable, isManipulated: false, isCompliant: false),
              let shape = finitePlacementMesh(for: prop), case .mesh(let surface) = wall.shape,
              isInside(body, wall),
              !surface.hasPlacementPenetration(with: shape,
                                               obstacleOrigin: wall.rotation.inverse.act(body.position - wall.position),
                                               obstacleRotation: wall.rotation.inverse * body.rotation) else { return false }
        var cache: InsideMeshCache?
        return insideContacts(body, surface, on: wall, step: step, cache: &cache).contains { $0.normal.y > 0 }
    }

    /// Whether a prop's centre lies inside an inflatable's wall (BB-D48): the ray from it straight away from the mouth
    /// crosses the wall an odd number of times. Heading away from the mouth, the ray never passes through the opening
    /// there, so a centre below the mouth, or in the hole of a Donut, reads as outside.
    private static func isInside(_ prop: Body, _ wall: Body) -> Bool {
        guard let mouth = wall.sheetMouth, case .mesh(let sheet) = wall.shape else { return false }
        return encloses(sheet, mouth: mouth, wall.rotation.inverse.act(materialPoint(of: prop) - wall.position))
    }

    /// Whether `centre`, in the wall's own frame, lies inside the open sheet `sheet` whose mouth is at `mouth`.
    private static func encloses(_ sheet: ImportedRigidContact, mouth: Point, _ centre: Point) -> Bool {
        let away = centre - mouth
        let length = simd_length(away)
        guard length > 0 else { return false }
        // A slight fixed tilt leaves no component of the ray zero, so it never runs along a node's face.
        let tilt = 1e-6 * Point(1, 0.3713906763541037, 0.6180339887498949)
        return sheet.crossesOddly(from: centre, along: away / length + tilt)
    }

    /// The point of `prop` the inside test asks about, scene frame: its bounds' centre, unless it is a mesh that does not
    /// enclose that point (a ring's lies in its hole, where a wall draped on it may dip between its sides, BX-50); then
    /// the middle of the first stretch of the mesh that a ray from there along an axis passes through, as the dent
    /// solve asks about its mesh props (`MeshProximity.interior`).
    private static func materialPoint(of prop: Body) -> Point {
        let centre = prop.boundsInScene().center
        guard case .mesh(let mesh) = prop.shape, !mesh.nodes.isEmpty else { return centre }
        let root = mesh.nodes[0].bounds
        let low = Point(root.lower), high = Point(root.upper)
        let middle = (low + high) / 2
        let skew = Point(1, 0.3713906763541037, 0.6180339887498949)
        guard !mesh.crossesOddly(from: middle, along: skew) else { return centre }
        let span = simd_length(high - low)
        for axis in [Point(1, 0, 0), [0, 0, 1], [0, 1, 0], [-1, 0, 0], [0, 0, -1], [0, -1, 0]] {
            let end = middle + simd_normalize(axis + 1e-3 * skew) * span
            let cuts = mesh.crossings(from: middle, to: end)
            guard cuts.count >= 2 else { continue }
            let inside = middle + (cuts[0] + cuts[1]) / 2 * (end - middle)
            if mesh.crossesOddly(from: inside, along: skew) { return prop.position + prop.rotation.act(inside) }
        }
        return centre
    }

    /// Where a prop inside an inflatable's open wall meets the wall from that side (BB-D48): whatever of it has passed
    /// the wall goes back in, to a skin a micrometre in front of it, so the pose stored in single precision never
    /// crosses the wall by the strict test a pause applies (BX-23). A point within two skins of it is a contact too, so
    /// a prop resting there keeps its contacts through the step's passes. A sphere by each face it reaches: in front of
    /// the wall as for any sheet, and if its centre itself has passed, back across. A box by its corners, the stretches
    /// of its edges past the wall, and the wall's vertices within it, which covers every way a box can cross a sheet of
    /// triangles; the last two on the box grown by the skin, as rounding a pose to single precision moves its corners
    /// by some 0.2 µm. A mesh likewise (BX-50): its support points in 26 directions, which reach deep past the wall;
    /// then every vertex of the parts of it within reach of the wall over this substep of `step` seconds (the leaves of
    /// its hierarchy there; a vertex in front of the wall at the substep's start passes it by at most its travel), the
    /// stretches of their edges past the wall, and the wall's vertices within it. What the substep's first pass lists of
    /// a mesh it keeps in `cache` for the passes after it.
    private static func insideContacts(_ prop: Body, _ sheet: ImportedRigidContact, on wall: Body, step: Double,
                                       cache: inout InsideMeshCache?) -> [Contact] {
        func local(_ point: Point) -> Point { wall.rotation.inverse.act(point - wall.position) }
        func scene(_ normal: Point, _ depth: Double, _ point: Point) -> Contact {
            Contact(normal: wall.rotation.act(normal), depth: depth, point: wall.position + wall.rotation.act(point))
        }
        let skin = max(1e-6, 8 * Double(Float(simd_reduce_max(simd_abs(prop.position))).ulp))
        let reach = simd_length(prop.bounds.half)
        var contacts: [Contact] = []
        // A point of the prop within two skins in front of the wall, or past it, is a contact. Returns whether it has
        // passed the wall: it is on the outer side of the face it is nearest (looked for within `within`, else the
        // prop's reach), unless `known`.
        func measureWithHint(_ point: Point, known: Bool? = nil, within limit: Double, hint: inout Int32,
                             stack: inout [(index: Int, squared: Double)]) -> (distance: Double, past: Bool) {
            guard let hit = sheet.nearestFace(to: point, limit: limit * limit,
                                              hintFace: hint >= 0 ? hint : nil, stack: &stack) else {
                return (.infinity, false)
            }
            hint = hit.face
            let distance = sqrt(hit.squared)
            let offset = point - hit.point
            let past = known ?? (simd_dot(offset, hit.normal) > 0)
            let gap = past ? -distance : distance
            guard gap < 2 * skin else { return (distance, past) }
            let normal = distance > 0 ? (past ? -offset : offset) / distance : -hit.normal
            contacts.append(scene(normal, skin - gap, point))
            return (distance, past)
        }
        @discardableResult
        func meet(_ point: Point, known: Bool? = nil) -> Bool {
            var noHint: Int32 = -1
            var stack: [(index: Int, squared: Double)] = []
            return measureWithHint(point, known: known, within: reach, hint: &noHint, stack: &stack).past
        }
        func rotationAngle(_ a: simd_quatd, _ b: simd_quatd) -> Double {
            let q = a * b.inverse
            return (q.real < 0 ? -q : q).angle
        }
        // A mesh's parts near the wall (BX-50), as the box's corners, edges and the wall's vertices within it below. The
        // first pass of a substep lists them, with each vertex's distance to the wall, in `cache`; a later pass, the prop
        // having moved at most `margin` since, measures again only the vertices that can have come within two skins of
        // the wall or past it, and the edges that can have come to cross it.
        func meshInside(_ mesh: ImportedRigidContact, listed: InsideMeshCache) {
            guard !mesh.nodes.isEmpty else { return }
            func wallPoint(_ v: SIMD3<Float>) -> Point { local(prop.position + prop.rotation.act(Point(v))) }
            let vertices = mesh.surfaceVertices
            let root = mesh.nodes[0].bounds
            let skew = Point(1, 0.3713906763541037, 0.6180339887498949)
            let sheetVertices = sheet.surfaceVertices
            let centre = local(prop.position + prop.rotation.act(prop.bounds.center))
            // A wall vertex in the prop's frame, and whether it lies within the mesh.
            func propPoint(_ v: SIMD3<Float>) -> Point { prop.rotation.inverse.act(wall.position + wall.rotation.act(Point(v)) - prop.position) }
            func within(_ inProp: Point) -> Bool {
                simd_reduce_max(Point(root.lower) - inProp) < 0 && simd_reduce_max(inProp - Point(root.upper)) < 0
                    && mesh.crossesOddly(from: inProp, along: skew, scratch: &listed.rayScratch)
            }
            let wallSpeed = simd_length(wall.angularVelocity) * simd_length(wall.bounds.half)
            let travel = (simd_length(prop.velocity - wall.velocity) + simd_length(prop.angularVelocity) * reach + wallSpeed) * step
            let band = 2 * travel + 4 * skin + 1e-4
            var moved = !listed.hasList || listed.wallPosition != wall.position || listed.wallRotation != wall.rotation
                || 2 * skin > listed.band || skin > listed.skin
                ? .infinity
                : simd_distance(prop.position, listed.position) + rotationAngle(prop.rotation, listed.rotation) * listed.radius
            // A list made now has already met its vertices near the wall; one kept from an earlier pass meets them again.
            let listing = moved > InsideMeshCache.margin
            if listing {
                // The leaves whose bounds come within the band and the margin of the wall.
                listed.faceScratch.removeAll(keepingCapacity: true)
                listed.bvhStackScratch.removeAll(keepingCapacity: true)
                listed.bvhStackScratch.append(0)
                while let index = listed.bvhStackScratch.popLast() {
                    let node = mesh.nodes[index]
                    let low = Point(node.bounds.lower), high = Point(node.bounds.upper)
                    let around = simd_length(high - low) / 2 + band + InsideMeshCache.margin
                    guard sheet.hasFace(near: local(prop.position + prop.rotation.act((low + high) / 2)),
                                        radiusSquared: around * around,
                                        hintFace: &listed.nodeHints[index],
                                        stack: &listed.nearestStack) else { continue }
                    if let children = node.children {
                        listed.bvhStackScratch.append(children.x)
                        listed.bvhStackScratch.append(children.y)
                    } else {
                        listed.faceScratch.append(contentsOf: node.range)
                    }
                }
                // Half of each vertex's longest edge on these faces (negative for a vertex on none), and the edges by
                // their ends, lower first.
                if listed.halfScratch.count != vertices.count {
                    listed.halfScratch = [Double](repeating: -1, count: vertices.count)
                    listed.slotScratch = [Int](repeating: -1, count: vertices.count)
                } else {
                    for i in 0..<vertices.count { listed.halfScratch[i] = -1 }
                }
                listed.endsScratch.removeAll(keepingCapacity: true)
                listed.endsScratch.reserveCapacity(3 * listed.faceScratch.count)
                for face in listed.faceScratch {
                    let corners = mesh.triangles[face].corners
                    for (a, b) in [(corners.x, corners.y), (corners.y, corners.z), (corners.z, corners.x)] {
                        let length = simd_distance(Point(vertices[a]), Point(vertices[b]))
                        listed.halfScratch[a] = max(listed.halfScratch[a], length / 2)
                        listed.halfScratch[b] = max(listed.halfScratch[b], length / 2)
                        listed.endsScratch.append(UInt64(min(a, b)) << 32 | UInt64(max(a, b)))
                    }
                }
                // Each vertex's distance as far as half its longest edge, which its edges are judged by, in index order.
                listed.orderScratch.removeAll(keepingCapacity: true)
                for v in 0..<vertices.count where listed.halfScratch[v] >= 0 {
                    listed.slotScratch[v] = listed.orderScratch.count
                    listed.orderScratch.append(v)
                }
                listed.vertices.removeAll(keepingCapacity: true)
                listed.vertices.reserveCapacity(listed.orderScratch.count)
                for v in listed.orderScratch {
                    let found = measureWithHint(wallPoint(vertices[v]),
                                                within: max(band, max(listed.halfScratch[v], 2 * skin) + InsideMeshCache.margin),
                                                hint: &listed.vertexHints[v], stack: &listed.nearestStack)
                    listed.vertices.append((v, found.distance, found.past))
                }
                listed.endsScratch.sort()
                listed.edges.removeAll(keepingCapacity: true)
                for (k, key) in listed.endsScratch.enumerated() where k == 0 || key != listed.endsScratch[k - 1] {
                    let x = Int(key >> 32), y = Int(key & 0xffff_ffff)
                    listed.edges.append((listed.slotScratch[x], listed.slotScratch[y],
                                         simd_distance(Point(vertices[x]), Point(vertices[y]))))
                }
                // The wall's vertices the prop can reach before it is listed again, with their side and distance.
                // Reusing `wallOutsideBound` from the previous listing at the same wall pose skips ray-parity (and
                // surface distance queries) for vertices still farther outside than `outsideDrift`.
                let margin = InsideMeshCache.margin
                let safeLimit = 5 * margin
                let marginSquared = margin * margin
                let safeLimitSquared = safeLimit * safeLimit
                let reuseOutside = listed.wallOutsideValid
                    && listed.wallPosition == wall.position && listed.wallRotation == wall.rotation
                let outsideDrift = reuseOutside
                    ? simd_distance(prop.position, listed.wallOutsidePosition)
                        + rotationAngle(prop.rotation, listed.wallOutsideRotation)
                            * (simd_length(prop.bounds.center) + reach + margin)
                        + 1e-9
                    : .infinity
                if listed.wallOutsideGen == UInt32.max {
                    for i in listed.wallOutsideStamp.indices { listed.wallOutsideStamp[i] = 0 }
                    listed.wallOutsideGen = 0
                }
                let prevGen = listed.wallOutsideGen
                let newGen = prevGen &+ 1
                func recordOutsideWallVertex(_ index: Int, inProp: Point) {
                    let hint = listed.wallVertexHints[index]
                    let hit = mesh.nearestFace(to: inProp, limit: safeLimitSquared,
                                               hintFace: hint >= 0 ? hint : nil, stack: &listed.nearestStack)
                    if let hit { listed.wallVertexHints[index] = hit.face }
                    let distance = hit.flatMap { $0.squared < marginSquared ? sqrt($0.squared) : nil } ?? .infinity
                    listed.wallVertices.append((index, false, distance))
                    listed.wallOutsideStamp[index] = newGen
                    listed.wallOutsideBound[index] = hit.map { sqrt($0.squared) } ?? safeLimit
                }
                listed.wallVertices.removeAll(keepingCapacity: true)
                sheet.vertexIndices(near: centre, radius: reach + margin, into: &listed.candidateScratch,
                                    found: &listed.vertexFoundScratch, stack: &listed.bvhStackScratch)
                for index in listed.candidateScratch {
                    let inProp = propPoint(sheetVertices[index])
                    if reuseOutside, listed.wallOutsideStamp[index] == prevGen {
                        let prevBound = listed.wallOutsideBound[index]
                        if prevBound > outsideDrift {
                            let rem = prevBound - outsideDrift
                            if rem >= margin {
                                listed.wallVertices.append((index, false, .infinity))
                                listed.wallOutsideStamp[index] = newGen
                                listed.wallOutsideBound[index] = rem
                                continue
                            }
                            let rootSq = root.distanceSquared(to: inProp)
                            if rootSq > marginSquared {
                                listed.wallVertices.append((index, false, .infinity))
                                listed.wallOutsideStamp[index] = newGen
                                listed.wallOutsideBound[index] = sqrt(rootSq)
                                continue
                            }
                            recordOutsideWallVertex(index, inProp: inProp)
                            continue
                        }
                    }
                    let rootSq = root.distanceSquared(to: inProp)
                    guard rootSq <= marginSquared else {
                        listed.wallVertices.append((index, false, .infinity))
                        listed.wallOutsideStamp[index] = newGen
                        listed.wallOutsideBound[index] = sqrt(rootSq)
                        continue
                    }
                    guard !within(inProp) else {
                        listed.wallVertices.append((index, true, 0))
                        continue
                    }
                    recordOutsideWallVertex(index, inProp: inProp)
                }
                listed.wallOutsideGen = newGen
                listed.wallOutsidePosition = prop.position
                listed.wallOutsideRotation = prop.rotation
                listed.wallOutsideValid = true

                listed.position = prop.position
                listed.rotation = prop.rotation
                listed.wallPosition = wall.position
                listed.wallRotation = wall.rotation
                listed.skin = skin
                listed.band = band
                listed.hasList = true
                listed.edgeFaces.spans.removeAll(keepingCapacity: true)
                listed.edgeFaces.spans.append(contentsOf: repeatElement(nil, count: listed.edges.count))
                listed.edgeFaces.faces.removeAll(keepingCapacity: true)
                moved = 0
            }
            listed.sideScratch.removeAll(keepingCapacity: true)
            listed.sideScratch.reserveCapacity(listed.vertices.count)
            for v in listed.vertices { listed.sideScratch.append(v.past) }
            if !listing {
                for (k, last) in listed.vertices.enumerated() where last.past || last.distance - moved < 2 * skin {
                    let within = band + moved + (last.distance.isFinite ? last.distance : 0)
                    listed.sideScratch[k] = measureWithHint(wallPoint(vertices[last.index]), within: within,
                                                            hint: &listed.vertexHints[last.index],
                                                            stack: &listed.nearestStack).past
                }
            }
            // An edge that passes the wall on the way between its vertices: from the middle of each stretch past it, as
            // for a box. One crossing the wall has a point on the wall, and the distance to the wall changes by no more
            // than the way along the edge, so its vertices' distances add up to at most its length; each has moved at
            // most `moved` since, and one listed as beyond lay farther than half the edge and the margin. The wall is
            // still and each end stays within the margin of where it was listed, so within the margin and `moved` of
            // where it is when the edge is first met: the faces whose bounds meet the box of the edge grown by that
            // (and a rounding allowance) are all the edge can cross until the list is made again.
            func atLeast(_ k: Int, _ length: Double) -> Double {
                listed.vertices[k].distance.isFinite ? listed.vertices[k].distance : length / 2 + InsideMeshCache.margin
            }
            let gathered = listed.edgeFaces
            for (e, (a, b, length)) in listed.edges.enumerated() where atLeast(a, length) + atLeast(b, length) <= length + 2 * moved {
                let p = wallPoint(vertices[listed.vertices[a].index]), q = wallPoint(vertices[listed.vertices[b].index])
                let span: Range<Int>
                if let kept = gathered.spans[e] {
                    span = kept
                } else {
                    let grow = InsideMeshCache.margin + moved + 1e-7 * (1 + simd_reduce_max(simd_max(simd_abs(p), simd_abs(q))))
                    let start = gathered.faces.count
                    sheet.appendFaces(meeting: simd_min(p, q) - grow, simd_max(p, q) + grow, to: &gathered.faces, stack: &gathered.stack)
                    span = start..<gathered.faces.count
                    gathered.spans[e] = span
                }
                var beyond = listed.sideScratch[a], from = 0.0
                sheet.crossings(from: p, to: q, among: gathered.faces[span], into: &listed.edgeCutsScratch)
                for cut in listed.edgeCutsScratch {
                    if beyond && from > 0 {
                        var noHint: Int32 = -1
                        _ = measureWithHint(p + (from + cut) / 2 * (q - p), known: true, within: reach,
                                            hint: &noHint, stack: &listed.nearestStack)
                    }
                    beyond.toggle()
                    from = cut
                }
            }
            // The wall's vertices within the mesh: the mesh leaves each by moving against the wall's outward normal
            // there, as far as the first crossing of its surface that way. A listed vertex lies within the prop's reach
            // and the margin of its centre, so in the prop's frame it has moved at most `drift` since; while that is
            // within the margin, any vertex within the mesh now is among those listed (in the same order), and only the
            // ones within it then or nearer its surface than `drift` can be. A list made now already knows which are.
            let drift = listing ? 0 : simd_distance(prop.position, listed.position)
                + rotationAngle(prop.rotation, listed.rotation) * (simd_length(prop.bounds.center) + reach + InsideMeshCache.margin)
            listed.candidateScratch.removeAll(keepingCapacity: true)
            if listing {
                for entry in listed.wallVertices where entry.inside { listed.candidateScratch.append(entry.index) }
            } else if drift <= InsideMeshCache.margin {
                for entry in listed.wallVertices where entry.inside || entry.distance <= drift {
                    listed.candidateScratch.append(entry.index)
                }
            } else {
                listed.candidateScratch = sheet.vertexIndices(near: centre, radius: reach)
            }
            for index in listed.candidateScratch {
                let vertex = Point(sheetVertices[index])
                let inProp = propPoint(sheetVertices[index])
                guard listing || within(inProp),
                      let face = sheet.nearestFace(to: vertex, limit: 1e-12, hintFace: nil, stack: &listed.nearestStack)
                else { continue }
                let along = prop.rotation.inverse.act(wall.rotation.act(face.normal))
                let span = 2 * reach
                guard let cut = mesh.crossings(from: inProp, to: inProp + along * span).first else { continue }
                contacts.append(scene(-face.normal, cut * span, vertex))
            }
        }
        let corners: [Point]
        switch prop.shape {
        case .sphere(let radius):
            // The faces it reaches, so a sphere on a ring (the rim of a neck) rests on all of it, not on one point that
            // flips from side to side: deepest first, each pushing at least 10° apart from the others (every push goes
            // through the centre, so only its direction counts). The side is the nearest face's.
            let centre = local(prop.position), around = radius + 2 * skin
            guard let nearest = sheet.nearestFace(to: centre, limit: around * around) else { return [] }
            let past = simd_dot(centre - nearest.point, nearest.normal) > 0
            let reached = sheet.faces(near: centre, radius: around).compactMap { hit -> (normal: Point, depth: Double, point: Point)? in
                let offset = centre - hit.point, distance = simd_length(offset)
                let gap = (past ? -distance : distance) - radius
                guard gap < 2 * skin else { return nil }
                return (distance > 0 ? (past ? -offset : offset) / distance : -hit.normal, skin - gap, hit.point)
            }.sorted { $0.depth > $1.depth }
            var kept: [Point] = []
            for push in reached where !kept.contains(where: { simd_dot($0, push.normal) > cos(10 * Double.pi / 180) }) {
                kept.append(push.normal)
                contacts.append(scene(push.normal, push.depth, push.point))
            }
            return contacts
        case .box(let box):
            corners = OrientedBox(box, on: prop).corners.map(local)
        case .mesh(let mesh):
            let activeCache: InsideMeshCache
            if let existing = cache, existing.sheetToken == sheet.cacheToken, existing.propToken == mesh.cacheToken {
                activeCache = existing
            } else {
                var directions: [Point] = []
                for x in -1...1 { for y in -1...1 { for z in -1...1 where x != 0 || y != 0 || z != 0 {
                    directions.append(simd_normalize(Point(Double(x), Double(y), Double(z))))
                } } }
                let computedSupports = directions.compactMap {
                    mesh.propSupport(along: -$0, maximum: .infinity, tolerance: prop.contactTolerance)
                }
                let radius = mesh.surfaceVertices.reduce(0) { max($0, simd_length(Point($1))) }
                activeCache = InsideMeshCache(sheetToken: sheet.cacheToken, propToken: mesh.cacheToken,
                                              radius: radius, supports: computedSupports,
                                              propVertexCount: mesh.surfaceVertices.count,
                                              propNodeCount: mesh.nodes.count,
                                              wallVertexCount: sheet.surfaceVertices.count)
                cache = activeCache
            }
            for i in activeCache.supports.indices {
                let point = local(prop.position + prop.rotation.act(activeCache.supports[i]))
                _ = measureWithHint(point, within: reach, hint: &activeCache.supportHints[i],
                                    stack: &activeCache.nearestStack)
            }
            meshInside(mesh, listed: activeCache)
            return contacts
        }
        corners.forEach { meet($0) }
        guard case .box(let box) = prop.shape else { return contacts }
        // Edges and faces keep the skin too: they are taken on the box grown by it.
        let frame = OrientedBox(Box(center: box.center, half: box.half + skin), on: prop)
        let grown = frame.corners.map(local)
        // An edge between corners in front of the wall that passes it on the way, where the wall bulges toward the cavity
        // (a neck, a Donut's inner ring): from the middle of each stretch past it. Such a middle lies just past a ridge,
        // where the face nearest it may be the one it is still in front of, so it is taken as past.
        let passed = grown.map { corner in
            sheet.nearestFace(to: corner, limit: reach * reach).map { simd_dot(corner - $0.point, $0.normal) > 0 } ?? false
        }
        for first in 0..<8 {
            for bit in [1, 2, 4] where first & bit == 0 {
                let second = first | bit
                var beyond = passed[first], from = 0.0
                for cut in sheet.crossings(from: grown[first], to: grown[second]) {
                    if beyond && from > 0 { meet(grown[first] + (from + cut) / 2 * (grown[second] - grown[first]), known: true) }
                    beyond.toggle()
                    from = cut
                }
            }
        }
        // The wall's vertices within the box: the box leaves each by moving against the outward normal there.
        let centre = local(frame.center)
        let turn = wall.rotation.inverse * frame.rotation
        let vertices = sheet.surfaceVertices
        for index in sheet.vertexIndices(near: centre, radius: simd_length(frame.half)) {
            let vertex = Point(vertices[index])
            let inBox = turn.inverse.act(vertex - centre)
            guard simd_reduce_max(simd_abs(inBox) - frame.half) < 0,
                  let face = sheet.nearestFace(to: vertex, limit: 1e-12) else { continue }
            let along = turn.inverse.act(face.normal)
            var exit = Double.infinity
            for axis in 0..<3 where along[axis] != 0 {
                exit = min(exit, ((along[axis] > 0 ? frame.half[axis] : -frame.half[axis]) - inBox[axis]) / along[axis])
            }
            guard exit.isFinite, exit > 0 else { continue }
            contacts.append(scene(-face.normal, exit, vertex))
        }
        return contacts
    }

    /// Resolves a prop's contacts with the inner side of a wall (BB-D48), deepest first, over a substep of `step`
    /// seconds. First the velocities by sequential impulses: each point's normal impulse and friction, summed over the
    /// rounds and clamped (pushing only, friction within its cone), so a prop on several points of a curved wall comes to
    /// rest on all of them. The substep then moves the prop by its velocity as changed here, as if the impulses had come
    /// before its move: a prop at rest is not first dropped and then pushed out along the slanted wall, which would
    /// creep it down. Last, what still lies past the wall goes back to it, each point to its own wall plane in turn until
    /// all hold, over at most 32 rounds (Gauss-Seidel projection; for a prop squeezed from both sides it stays bounded).
    /// Returns whether there was any contact.
    private static func resolveInside(_ contacts: [Contact], on body: inout Body, wall: inout Body, step: Double) -> Bool {
        guard !contacts.isEmpty else { return false }
        let ordered = contacts.sorted { $0.depth > $1.depth }
        let offsets = ordered.map { $0.point - body.position }
        let wallCenter = wall.massCenter
        let wallOffsets = ordered.map { $0.point - wallCenter }
        let movableWall = wall.isReleasedWall
        let (startVelocity, startSpin) = (body.velocity, body.angularVelocity)
        let (startWallVelocity, startWallSpin) = (wall.velocity, wall.angularVelocity)

        func velocity(at index: Int) -> Point {
            let v = body.velocity + simd_cross(body.angularVelocity, offsets[index])
            guard movableWall else { return v }
            return v - wall.velocity - simd_cross(wall.angularVelocity, wallOffsets[index])
        }
        func inverseMass(along direction: Point, at index: Int) -> Double {
            let offset = offsets[index]
            let angular = body.angularResponse(to: simd_cross(offset, direction))
            let value = body.inverseMass + simd_dot(direction, simd_cross(angular, offset))
            guard movableWall else { return value }
            let arm = wallOffsets[index]
            let response = wall.angularResponse(to: simd_cross(arm, direction))
            return value + wall.inverseMass + simd_dot(direction, simd_cross(response, arm))
        }
        func apply(_ impulse: Point, at index: Int) {
            body.velocity += body.inverseMass * impulse
            body.angularVelocity += body.angularResponse(to: simd_cross(offsets[index], impulse))
            if movableWall {
                wall.velocity -= wall.inverseMass * impulse
                wall.angularVelocity -= wall.angularResponse(to: simd_cross(wallOffsets[index], impulse))
            }
        }
        // A fast approach bounces as the other contacts do. A slower one may go on closing the gap the point had before
        // this substep's move, so it ends on the skin rather than stopped short of it.
        let targets = ordered.indices.map { index -> Double in
            let contact = ordered[index]
            let approach = simd_dot(velocity(at: index), contact.normal)
            return approach < -0.45 ? -0.22 * approach : min(0, contact.depth / step + approach)
        }
        var pushed = [Double](repeating: 0, count: ordered.count)
        var held = [Point](repeating: .zero, count: ordered.count)
        // The first round pushes alone, stopping the substep's fall before friction meets the slip that is left. A prop on
        // a ring of nearly parallel contacts (in a neck) takes many rounds to settle: with 8, a sphere there kept rocking.
        for round in 0...32 {
            for index in ordered.indices {
                let normal = ordered[index].normal
                let speed = simd_dot(velocity(at: index), normal)
                let push = max(0, pushed[index] - (speed - targets[index]) / inverseMass(along: normal, at: index))
                apply((push - pushed[index]) * normal, at: index)
                pushed[index] = push
                guard round > 0 else { continue }
                let slip = velocity(at: index)
                let tangent = slip - simd_dot(slip, normal) * normal
                let sliding = simd_length(tangent)
                guard sliding > 1e-12 else { continue }
                let direction = tangent / sliding
                var friction = held[index] - sliding / inverseMass(along: direction, at: index) * direction
                let limit = 0.55 * push, size = simd_length(friction)
                if size > limit { friction *= limit / size }
                apply(friction - held[index], at: index)
                held[index] = friction
            }
        }

        let shift = (body.velocity - startVelocity) * step, turn = (body.angularVelocity - startSpin) * step
        body.position += shift
        body.turn(by: turn)
        let wallShift = (wall.velocity - startWallVelocity) * step
        let wallTurn = (wall.angularVelocity - startWallSpin) * step
        if movableWall {
            wall.position += wallShift
            wall.turn(by: wallTurn)
        }
        var moved = Point.zero
        for _ in 0..<32 {
            var settled = true
            for index in ordered.indices {
                let contact = ordered[index]
                var delta = shift + simd_cross(turn, offsets[index]) + moved
                if movableWall { delta -= wallShift + simd_cross(wallTurn, wallOffsets[index]) }
                let remaining = contact.depth - simd_dot(delta, contact.normal)
                guard remaining > 1e-9 else { continue }
                moved += remaining * contact.normal
                settled = false
            }
            if settled { break }
        }
        let share = body.inverseMass / (body.inverseMass + wall.inverseMass)
        body.position += share * moved
        if movableWall { wall.position -= (1 - share) * moved }
        return true
    }

    private static func sphereMesh(_ center: Point, radius: Double, mesh: ImportedRigidContact, on body: Body) -> Contact? {
        let local = body.rotation.inverse.act(center - body.position)
        guard let hit = mesh.sphereContact(at: local, radius: radius), hit.depth > 0 else { return nil }
        return Contact(normal: body.rotation.act(hit.normal), depth: hit.depth, point: body.position + body.rotation.act(hit.point))
    }

    private static func meshMesh(_ a: ImportedRigidContact, on bodyA: Body,
                                 _ b: ImportedRigidContact, on bodyB: Body) -> Contact? {
        let inverse = bodyA.rotation.inverse
        let origin = inverse.act(bodyB.position - bodyA.position)
        guard let hit = a.contact(with: b, obstacleOrigin: origin, obstacleRotation: inverse * bodyB.rotation),
              hit.depth > 0 else { return nil }
        return Contact(normal: bodyA.rotation.act(hit.normal), depth: hit.depth,
                       point: bodyA.position + bodyA.rotation.act(hit.point))
    }

    private static func meshBox(_ mesh: ImportedRigidContact, on meshBody: Body, _ box: Box, on boxBody: Body) -> Contact? {
        let frame = OrientedBox(box, on: boxBody)
        let center = frame.rotation.inverse.act(meshBody.position + meshBody.rotation.act(meshBody.bounds.center) - frame.center)
        let basis = simd_double3x3(frame.rotation.inverse * meshBody.rotation)
        let half = simd_abs(basis[0]) * meshBody.bounds.half.x + simd_abs(basis[1]) * meshBody.bounds.half.y +
            simd_abs(basis[2]) * meshBody.bounds.half.z
        let inside = simd_abs(center) + half
        var result: Contact?
        for axis in 0..<3 where (0..<3).allSatisfy({ $0 == axis || inside[$0] <= frame.half[$0] }) {
            let outward = center[axis] >= 0 ? frame.axes[axis] : -frame.axes[axis]
            let face = frame.center + frame.half[axis] * outward
            let plane = simd_dot(face - meshBody.position, outward)
            let localNormal = meshBody.rotation.inverse.act(outward)
            // When the mesh projects fully onto the face, its deepest source
            // feature witnesses contact if it lies inside the two face planes.
            // The support centre avoids an arbitrary edge intersection applying torque.
            guard let support = mesh.propSupport(along: localNormal, maximum: plane, tolerance: meshBody.contactTolerance)
            else { continue }
            let depth = plane - simd_dot(support, localNormal)
            guard depth > 0, depth < 2 * frame.half[axis], depth < (result?.depth ?? .infinity) else { continue }
            if boxBody.inverseMass == 0 && depth * outward.y < -meshBody.floorClearance - 1e-7 { continue }
            let point = meshBody.position + meshBody.rotation.act(support) + (depth / 2) * outward
            result = Contact(normal: outward, depth: depth, point: point)
        }
        return result ?? meshMesh(box.mesh(), on: boxBody, mesh, on: meshBody)?.reversed
    }

    private struct OrientedBox {
        let center: Point
        let half: Point
        let rotation: simd_quatd
        let axes: [Point]

        init(_ box: Box, on body: Body) {
            center = body.position + body.rotation.act(box.center)
            half = box.half
            rotation = body.rotation
            let basis = simd_double3x3(rotation)
            axes = [basis[0], basis[1], basis[2]]
        }

        func nearest(to point: Point) -> Point {
            center + rotation.act(simd_clamp(rotation.inverse.act(point - center), -half, half))
        }

        var corners: [Point] {
            (0..<8).map { corner in
                center + rotation.act(Point(corner & 1 == 0 ? -half.x : half.x, corner & 2 == 0 ? -half.y : half.y,
                                            corner & 4 == 0 ? -half.z : half.z))
            }
        }

        func projectionRadius(along axis: Point) -> Double {
            simd_dot(half, simd_abs(rotation.inverse.act(axis)))
        }

        func support(in direction: Point) -> (point: Point, dimension: Int) {
            let local = rotation.inverse.act(direction)
            var offset = Point.zero
            var dimension = 0
            for index in 0..<3 {
                if abs(local[index]) < 1e-7 { dimension += 1 }
                else { offset[index] = local[index] > 0 ? half[index] : -half[index] }
            }
            return (center + rotation.act(offset), dimension)
        }

        func faceEdges(along normal: Point) -> [Point] {
            axes.enumerated().compactMap { axis, direction in
                abs(simd_dot(direction, normal)) < 1e-7 ? direction * half[axis] : nil
            }
        }
    }

    private static func sphereBox(_ center: Point, radius: Double, box: OrientedBox) -> Contact? {
        let localCenter = box.rotation.inverse.act(center - box.center)
        var localPoint = simd_clamp(localCenter, -box.half, box.half)
        let offset = localCenter - localPoint
        let distance = simd_length(offset)
        guard distance < radius else { return nil }
        if distance > 0 {
            return Contact(normal: box.rotation.act(offset / distance), depth: radius - distance,
                           point: box.center + box.rotation.act(localPoint))
        }
        let depths = box.half - simd_abs(localCenter)
        var axis = depths.x < depths.y ? 0 : 1
        if depths.z < depths[axis] { axis = 2 }
        var normal = Point.zero
        normal[axis] = localCenter[axis] < 0 ? -1 : 1
        localPoint[axis] = normal[axis] * box.half[axis]
        return Contact(normal: box.rotation.act(normal), depth: radius + depths[axis],
                       point: box.center + box.rotation.act(localPoint))
    }

    /// Separating axes from both face frames and all nonparallel edge pairs.
    private static func boxBox(_ a: OrientedBox, _ b: OrientedBox, floorClearance: SIMD2<Double>) -> Contact? {
        let offset = a.center - b.center
        let axes = a.axes + b.axes + a.axes.flatMap { axis in b.axes.map { simd_cross(axis, $0) } }
        var shortest: (depth: Double, normal: Point) = (.infinity, .zero)
        var feasible = shortest
        for candidate in axes {
            let length = simd_length(candidate)
            guard length > 1e-8 else { continue }
            let axis = candidate / length
            let separation = simd_dot(offset, axis)
            let extent = a.projectionRadius(along: axis) + b.projectionRadius(along: axis)
            let depth = extent - abs(separation)
            guard depth > 0 else { return nil }
            let outward = separation >= 0 ? axis : -axis
            if depth < shortest.depth { shortest = (depth, outward) }
            // Prefer an exit that does not transfer an overlap into the floor.
            for (depth, direction) in [(depth, outward), (extent + abs(separation), -outward)] {
                let remaining = floorClearance + SIMD2(repeating: depth * direction.y) * SIMD2(1, -1)
                if depth < feasible.depth && simd_reduce_min(remaining) >= -1e-7 {
                    feasible = (depth, direction)
                }
            }
        }
        let (depth, normal) = feasible.depth.isFinite ? feasible : shortest
        let first = a.support(in: -normal)
        let second = b.support(in: normal)
        let point: Point
        if first.dimension == 2 && second.dimension == 2,
           let centroid = faceContactPoint(a, b, at: first.point, and: second.point, normal: normal) {
            point = centroid
        } else if first.dimension < second.dimension { point = (first.point + b.nearest(to: first.point)) / 2 }
        else if second.dimension < first.dimension { point = (second.point + a.nearest(to: second.point)) / 2 }
        else { point = (a.nearest(to: second.point) + b.nearest(to: first.point)) / 2 }
        return Contact(normal: normal, depth: depth, point: point)
    }

    private static func faceContactPoint(_ a: OrientedBox, _ b: OrientedBox, at first: Point, and second: Point,
                                         normal: Point) -> Point? {
        let edges = a.faceEdges(along: normal)
        guard edges.count == 2 else { return nil }
        var patch = [first - edges[0] - edges[1], first + edges[0] - edges[1],
                     first + edges[0] + edges[1], first - edges[0] + edges[1]]
        for edge in b.faceEdges(along: normal) {
            let extent = simd_length(edge)
            for direction in [edge / extent, -edge / extent] {
                guard let last = patch.last else { return nil }
                var previous = last
                var previousDistance = simd_dot(previous - second, direction) - extent
                var clipped: [Point] = []
                for point in patch {
                    let distance = simd_dot(point - second, direction) - extent
                    if (distance <= 0) != (previousDistance <= 0) {
                        let t = previousDistance / (previousDistance - distance)
                        clipped.append(previous + t * (point - previous))
                    }
                    if distance <= 0 { clipped.append(point) }
                    previous = point
                    previousDistance = distance
                }
                patch = clipped
            }
        }
        guard patch.count >= 3 else { return nil }
        let origin = patch[0]
        var area = 0.0
        var centroid = Point.zero
        for index in 1..<(patch.count - 1) {
            let first = patch[index] - origin, second = patch[index + 1] - origin
            let weight = simd_length(simd_cross(first, second))
            area += weight
            centroid += weight * (first + second) / 3
        }
        guard area > 0 else { return nil }
        return origin + centroid / area + normal * (simd_dot(second - first, normal) / 2)
    }
}

private extension ImportedRigidContact {
    /// Lowest source geometry, with equal-height support vertices averaged into the
    /// contact feature. The index only visits nodes that can contribute.
    func propSupport(along direction: Point, maximum: Double, tolerance: Double) -> Point? {
        var lowest = maximum
        var points: Set<Point> = []
        var sum = Point.zero
        var stack = [0]

        func lowerProjection(_ bounds: Bounds) -> Double {
            let lower = Point(bounds.lower), upper = Point(bounds.upper)
            return simd_reduce_add(simd_min(direction * lower, direction * upper))
        }

        while let index = stack.popLast() {
            let node = nodes[index]
            guard lowerProjection(node.bounds) <= lowest + tolerance else { continue }
            if let children = node.children {
                let left = lowerProjection(nodes[children.x].bounds)
                let right = lowerProjection(nodes[children.y].bounds)
                stack.append(left <= right ? children.y : children.x)
                stack.append(left <= right ? children.x : children.y)
                continue
            }
            for face in node.range where lowerProjection(triangles[face].bounds) <= lowest + tolerance {
                let triangle = self[face]
                for point in [triangle.a, triangle.b, triangle.c] {
                    let projection = simd_dot(point, direction)
                    guard projection <= lowest + tolerance else { continue }
                    if projection < lowest - tolerance {
                        points.removeAll(keepingCapacity: true)
                        sum = .zero
                    }
                    lowest = min(projection, lowest)
                    if points.insert(point).inserted { sum += point }
                }
            }
        }
        guard lowest < maximum, !points.isEmpty else { return nil }
        let average = sum / Double(points.count)
        return average + (lowest - simd_dot(average, direction)) * direction
    }
}
