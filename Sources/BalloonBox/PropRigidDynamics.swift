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
            // An inflatable balloon (BX-42, BX-43) meets props with its drawn outer wall at its gas, a sheet open at the
            // mouth (BB-D33). It is held at the mouth, so it pushes and is not pushed. With a free prop in the scene its
            // gas only moves on to a wall already built (`SceneState.advanceInflations`), so this rarely builds.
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
            isBalloon = object.isBalloon
            self.isCompliant = isCompliant
            inverseMass = canMove ? 1 / (mass * (isBalloon ? 0.025 : 1)) : 0
            if isBalloon {
                // The preview balloon retains its existing translation solver.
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
            rotation = simd_normalize(simd_quatd(angle: speed * dt, axis: angularVelocity / speed) * rotation)
            angularVelocity *= exp(-0.45 * dt)
            rotated = true
        }

        @MainActor
        func store(in object: inout SceneObject) {
            object.position = SIMD3<Float>(position)
            object.velocity = SIMD3<Float>(velocity)
            if isMovableProp {
                object.angularVelocity = SIMD3<Float>(angularVelocity)
                if rotated { object.rotationDegrees = SceneState.rotationDegrees(for: rotation) }
            }
        }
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

    /// One step of the free props. `heldIDs` are free props a denting wall carries (BB-D39): its solve moves them, and
    /// here they stand still and push others like a dragged prop.
    /// Returns the props that met an inflatable balloon's wall (BB-D39).
    @discardableResult
    static func advance(_ objects: inout [SceneObject], step: Float, manipulatedID: UUID?,
                        compliantBalloonIDs: Set<UUID> = [], heldIDs: Set<UUID> = []) -> Set<UUID> {
        guard objects.contains(where: {
            !$0.fixed && !$0.isBalloon && $0.participatesInPhysics && $0.id != manipulatedID && !heldIDs.contains($0.id)
        }) else { return [] }
        var bodies = objects.map {
            Body($0, isManipulated: $0.id == manipulatedID || heldIDs.contains($0.id),
                 isCompliant: compliantBalloonIDs.contains($0.id))
        }
        let movable = bodies.indices.filter { bodies[$0]?.isMovableProp == true }
        guard !movable.isEmpty else { return [] }
        var metWalls: Set<UUID> = []

        let travelRatio = movable.reduce(0.0) { largest, index in
            guard let body = bodies[index] else { return largest }
            let width = max(0.004, 2 * simd_reduce_min(body.bounds.half))
            let speed = simd_length(body.velocity) + simd_length(body.angularVelocity) * simd_length(body.bounds.half)
            return max(largest, (speed + 9.81 * Double(step)) * Double(step) / (0.4 * width))
        }
        let subdivisions = Int(min(8, max(1, ceil(travelRatio))))
        let dt = Double(step) / Double(subdivisions)
        var touchedBalloons: Set<Int> = []
        let movableProp = bodies.map { $0?.isMovableProp == true }
        // Each body's current scene bounds, kept with the body. `contact(_:_:)` begins with the same
        // overlap test, so testing it here first skips copying the bodies of pairs that cannot touch.
        var sceneBounds = bodies.map { $0?.boundsInScene() }
        for _ in 0..<subdivisions {
            for index in movable {
                bodies[index]?.integrate(dt)
                sceneBounds[index] = bodies[index]?.boundsInScene()
            }

            // Several contact passes allow a supported prop to pass load through a stack.
            // An active pair is solved once per pass in scene order.
            for _ in 0..<4 {
                var foundContact = false
                for index in movable {
                    guard var body = bodies[index] else { continue }
                    if let contact = floorContact(body) {
                        resolveFloor(contact, on: &body)
                        foundContact = true
                    }
                    var bodyBounds = body.boundsInScene()
                    for other in bodies.indices where other != index {
                        guard !movableProp[other] || other > index, let otherBounds = sceneBounds[other],
                              overlaps(bodyBounds, otherBounds), var obstacle = bodies[other],
                              let contact = contact(body, obstacle) else { continue }
                        resolve(contact, between: &body, and: &obstacle)
                        bodyBounds = body.boundsInScene()
                        foundContact = true
                        if objects[other].kind.roundOpenBalloon != nil { metWalls.insert(objects[index].id) }
                        if obstacle.inverseMass > 0 {
                            bodies[other] = obstacle
                            sceneBounds[other] = obstacle.boundsInScene()
                            if obstacle.isBalloon { touchedBalloons.insert(other) }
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
        return metWalls
    }

    private static func floorContact(_ body: Body) -> Contact? {
        let broad = body.boundsInScene()
        let tolerance = 1e-7
        guard broad.center.y - broad.half.y <= tolerance else { return nil }
        let up = Point(0, 1, 0)
        let support: Point
        switch body.shape {
        case .sphere(let radius):
            support = body.position - radius * up
        case .box(let box):
            support = OrientedBox(box, on: body).support(in: -up).point
        case .mesh(let mesh):
            let localUp = body.rotation.inverse.act(up)
            let point = mesh.propSupport(along: localUp, maximum: tolerance - body.position.y, tolerance: body.contactTolerance)
            guard let point else { return nil }
            support = body.position + body.rotation.act(point)
        }
        let supportSpeed = body.velocity + simd_cross(body.angularVelocity, support - body.position)
        guard support.y < 0 || (support.y <= tolerance && supportSpeed.y < 0) else { return nil }
        return Contact(normal: up, depth: max(0, -support.y), point: support)
    }

    private static func resolveFloor(_ contact: Contact, on body: inout Body) {
        let offset = contact.point - body.position
        body.position += contact.normal * contact.depth
        applyImpulse(contact.normal, offset: offset, otherOffset: .zero, to: &body,
                     otherVelocity: .zero, other: nil, restitution: 0.2)
    }

    private static func resolve(_ contact: Contact, between a: inout Body, and b: inout Body) {
        let offsetA = contact.point - a.position
        let offsetB = contact.point - b.position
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
