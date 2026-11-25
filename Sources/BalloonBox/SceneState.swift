import Foundation
import Observation
import simd

struct SceneObject: Identifiable, Equatable {
    enum Kind: Equatable {
        case balloon
        case sphere
        case box
        case imported(ImportedModel)
        case vrm

        var displayName: String {
            switch self {
            case .balloon: "气球"
            case .sphere: "球体"
            case .box: "方块"
            case .imported: "USDZ物体"
            case .vrm: "VRM人物"
            }
        }
    }

    let id: UUID
    let kind: Kind
    let name: String
    var position: SIMD3<Float>
    var rotationDegrees: SIMD3<Float> = .zero
    // Full extents, in scene units. The world Y axis points up.
    let size: SIMD3<Float>
    var fixed = true
    var velocity: SIMD3<Float> = .zero
    var isPhotographySet = false

    init(id: UUID = UUID(), kind: Kind, name: String, position: SIMD3<Float>,
         rotationDegrees: SIMD3<Float> = .zero, size: SIMD3<Float>, fixed: Bool = true) {
        self.id = id
        self.kind = kind
        self.name = name
        self.position = position
        self.rotationDegrees = rotationDegrees
        self.size = size
        self.fixed = fixed
    }

    var orientation: simd_quatf { workspaceOrientation(rotationDegrees) }
    var collisionRadius: Float { max(size.x, size.y, size.z) / 2 }
}

@MainActor
@Observable
final class SceneState {
    enum Primitive {
        case balloon, sphere, box

        var kind: SceneObject.Kind {
            switch self {
            case .balloon: .balloon
            case .sphere: .sphere
            case .box: .box
            }
        }
    }

    let vrm = VRMPhotoStage()
    private(set) var objects: [SceneObject] = []
    var selection: UUID?
    var isPaused = false {
        didSet {
            if isPaused { simulationRemainder = 0 }
            vrm.setPaused(isPaused)
        }
    }

    @ObservationIgnored private var simulationRemainder: Float = 0
    @ObservationIgnored private var manipulatedID: UUID?
    @ObservationIgnored var editorCamera = WorkspaceCamera()
    private static let step: Float = 1 / 120

    init() { add(.balloon) }

    var selectedObject: SceneObject? {
        selection.flatMap(workspaceObject)
    }

    private var avatarObject: SceneObject? {
        vrm.subject.map { avatar in
            SceneObject(id: avatar.id, kind: .vrm, name: avatar.avatar.name, position: avatar.position,
                        rotationDegrees: avatar.rotationDegrees, size: avatar.avatar.size)
        }
    }

    var workspaceObjects: [SceneObject] {
        guard let avatarObject else { return objects }
        return objects + [avatarObject]
    }

    func workspaceObject(_ id: UUID) -> SceneObject? {
        if let avatarObject, avatarObject.id == id { return avatarObject }
        return objects.first { $0.id == id }
    }

    var hasPhotographySet: Bool { objects.contains(where: \.isPhotographySet) }

    var propRightEdge: Float {
        objects.lazy.filter { !$0.isPhotographySet }.reduce(0) { max($0, $1.position.x + $1.size.x / 2) }
    }

    @discardableResult
    func add(_ primitive: Primitive) -> UUID {
        let kind = primitive.kind
        let count = objects.count(where: { $0.kind == kind })
        let name = count == 0 ? kind.displayName : "\(kind.displayName) \(count + 1)"
        let offset = Float(count) * 0.85
        let object: SceneObject
        switch primitive {
        case .balloon:
            // Preserve the Heart P3 preview mesh's proportions at the initial scene scale.
            object = SceneObject(kind: kind, name: name, position: SIMD3(offset, 1.15, 0), size: SIMD3(0.641, 0.84, 0.480))
        case .sphere:
            object = SceneObject(kind: kind, name: name, position: SIMD3(-0.82 - offset, 0.36, 0), size: SIMD3(repeating: 0.72))
        case .box:
            object = SceneObject(kind: kind, name: name, position: SIMD3(0.82 + offset, 0.35, 0), size: SIMD3(0.7, 0.7, 0.7))
        }
        return insert(object)
    }

    private func insert(_ object: SceneObject) -> UUID {
        objects.append(object)
        selection = object.id
        return object.id
    }

    @discardableResult
    func importModel(from url: URL) async throws -> UUID {
        let model = try await ImportedModel.load(from: url)
        try Task.checkCancellation()
        let rightEdge = max(propRightEdge, avatarObject.map { $0.position.x + $0.size.x / 2 } ?? 0)
        let position = SIMD3(rightEdge + 0.2 + model.size.x / 2, model.size.y / 2, 0)
        return insert(SceneObject(kind: .imported(model), name: model.name, position: position, size: model.size))
    }

    func importVRM(from url: URL) async throws {
        let previous = vrm.subject?.id
        try await vrm.load(from: url, rightEdge: propRightEdge)
        if manipulatedID == previous { manipulatedID = nil }
        selection = vrm.subject?.id
    }

    func removeVRM() {
        guard let id = vrm.subject?.id else { return }
        vrm.remove()
        if selection == id { selection = nil }
        if manipulatedID == id { manipulatedID = nil }
    }

    func setPosition(_ position: SIMD3<Float>, for id: UUID) {
        guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { return }
        if vrm.subject?.id == id {
            vrm.setPosition(position)
            return
        }
        guard let index = objects.firstIndex(where: { $0.id == id }) else { return }
        objects[index].position = position
        objects[index].velocity = .zero
    }

    func setRotation(_ rotationDegrees: SIMD3<Float>, for id: UUID) {
        guard rotationDegrees.x.isFinite, rotationDegrees.y.isFinite, rotationDegrees.z.isFinite else { return }
        if vrm.subject?.id == id {
            vrm.setRotation(rotationDegrees)
            return
        }
        guard let index = objects.firstIndex(where: { $0.id == id }) else { return }
        objects[index].rotationDegrees = rotationDegrees
        if manipulatedID == id { objects[index].velocity = .zero }
    }

    func setFixed(_ fixed: Bool, for id: UUID) {
        guard let index = objects.firstIndex(where: { $0.id == id }),
              objects[index].kind == .balloon, objects[index].fixed != fixed else { return }
        objects[index].fixed = fixed
        objects[index].velocity = .zero
    }

    func setPhotographySet(_ enabled: Bool, for id: UUID) {
        guard let index = objects.firstIndex(where: { $0.id == id }),
              case .imported = objects[index].kind, objects[index].isPhotographySet != enabled else { return }
        objects[index].isPhotographySet = enabled
    }

    func beginManipulation(for id: UUID) {
        guard workspaceObject(id) != nil else { return }
        manipulatedID = id
    }

    func endManipulation(for id: UUID) {
        if manipulatedID == id { manipulatedID = nil }
    }

    func advance(by delta: Float) {
        guard !isPaused, delta.isFinite, delta > 0 else { return }
        vrm.advance(by: Double(delta))
        let activeBodies = objects.indices.filter { !objects[$0].fixed && objects[$0].id != manipulatedID }
        guard !activeBodies.isEmpty else {
            simulationRemainder = 0
            return
        }

        simulationRemainder += min(delta, 12 * Self.step)
        guard simulationRemainder >= Self.step else { return }
        let obstacles = objects.filter { $0.kind != .balloon }
        var updated = objects

        while simulationRemainder >= Self.step {
            for index in activeBodies {
                PreviewPhysics.advance(&updated[index], step: Self.step, obstacles: obstacles)
            }
            simulationRemainder -= Self.step
        }
        if updated != objects { objects = updated }
    }
}

// A conservative spherical contact proxy for the preview balloon. Real membrane
// deformation, material response, and buoyancy belong in the full solver.
private enum PreviewPhysics {
    static func advance(_ balloon: inout SceneObject, step: Float, obstacles: [SceneObject]) {
        balloon.velocity.y -= 2.6 * step
        balloon.position += balloon.velocity * step

        resolveFloor(for: &balloon)
        for obstacle in obstacles {
            switch obstacle.kind {
            case .balloon: break
            case .vrm: break
            case .sphere: resolveSphere(obstacle, for: &balloon)
            case .box:
                resolveBox(center: .zero, halfSize: obstacle.size / 2, on: obstacle, for: &balloon)
            case .imported(let model):
                for proxy in model.proxies {
                    resolveBox(center: proxy.center, halfSize: proxy.halfSize, on: obstacle, for: &balloon)
                }
            }
        }
        resolveFloor(for: &balloon)
    }

    private static func resolveFloor(for balloon: inout SceneObject) {
        let penetration = balloon.collisionRadius - balloon.position.y
        if penetration > 0 {
            resolve(normal: SIMD3(0, 1, 0), depth: penetration, for: &balloon)
        }
    }

    private static func resolveSphere(_ obstacle: SceneObject, for balloon: inout SceneObject) {
        let offset = balloon.position - obstacle.position
        let distance = simd_length(offset)
        let penetration = obstacle.collisionRadius + balloon.collisionRadius - distance
        guard penetration > 0 else { return }
        let normal = distance > 0.000001 ? offset / distance : SIMD3(0, 1, 0)
        resolve(normal: normal, depth: penetration, for: &balloon)
    }

    private static func resolveBox(
        center: SIMD3<Float>, halfSize: SIMD3<Float>, on obstacle: SceneObject, for balloon: inout SceneObject
    ) {
        let orientation = obstacle.orientation
        let localPosition = orientation.inverse.act(balloon.position - obstacle.position) - center
        let nearestPoint = simd_clamp(localPosition, -halfSize, halfSize)
        let offset = localPosition - nearestPoint
        let distance = simd_length(offset)
        let radius = balloon.collisionRadius
        guard distance < radius else { return }

        if distance > 0.000001 {
            resolve(normal: orientation.act(offset / distance), depth: radius - distance, for: &balloon)
            return
        }

        // If an edit places the center inside a box, exit through the nearest face.
        let distances = halfSize - simd_abs(localPosition)
        var axis = distances.x < distances.y ? 0 : 1
        if distances.z < distances[axis] { axis = 2 }
        var normal = SIMD3<Float>.zero
        normal[axis] = localPosition[axis] < 0 ? -1 : 1
        resolve(normal: orientation.act(normal), depth: radius + distances[axis], for: &balloon)
    }

    private static func resolve(normal: SIMD3<Float>, depth: Float, for balloon: inout SceneObject) {
        balloon.position += normal * depth
        let normalSpeed = simd_dot(balloon.velocity, normal)
        guard normalSpeed < 0 else { return }
        let tangent = balloon.velocity - normal * normalSpeed
        let bounce = normalSpeed < -0.15 ? -normalSpeed * 0.24 : 0
        balloon.velocity = tangent * 0.82 + normal * bounce
    }
}

extension SceneState {
    static func check() throws {
        enum Failure: String, LocalizedError {
            case defaults, fixedCenter, pausedEditing, release, pause, resume, manipulation, repin, floor, box, sphere

            var errorDescription: String? { "Scene check failed: \(rawValue)" }
        }

        let scene = SceneState()
        guard !scene.isPaused, let initial = scene.selectedObject, initial.fixed,
              initial.position == SIMD3(0, 1.15, 0) else { throw Failure.defaults }
        scene.advance(by: 0.1)
        guard scene.selectedObject == initial else { throw Failure.fixedCenter }

        scene.isPaused = true
        let boxID = scene.add(.box)
        scene.setPosition(SIMD3(0, 0.35, 0), for: boxID)
        scene.setRotation(SIMD3(0, 30, 0), for: boxID)
        guard scene.selectedObject?.position == SIMD3(0, 0.35, 0),
              scene.selectedObject?.rotationDegrees == SIMD3(0, 30, 0) else { throw Failure.pausedEditing }

        scene.selection = initial.id
        scene.setPosition(SIMD3(0, 2.5, 0), for: initial.id)
        scene.setFixed(false, for: initial.id)
        scene.advance(by: 0.1)
        guard let placed = scene.selectedObject, !placed.fixed,
              placed.position.y == 2.5, placed.velocity == .zero else { throw Failure.pausedEditing }

        scene.isPaused = false
        scene.advance(by: 0.1)
        guard let falling = scene.selectedObject, falling.position.y < placed.position.y,
              falling.velocity.y < 0 else { throw Failure.release }
        scene.isPaused = true
        scene.advance(by: 0.1)
        guard scene.selectedObject == falling else { throw Failure.pause }
        scene.isPaused = false
        scene.advance(by: 0.1)
        guard let resumed = scene.selectedObject, resumed.velocity.y < falling.velocity.y else { throw Failure.resume }
        scene.beginManipulation(for: initial.id)
        scene.advance(by: 0.1)
        guard let held = scene.selectedObject, held == resumed else {
            throw Failure.manipulation
        }
        scene.setPosition(held.position, for: initial.id)
        guard scene.selectedObject?.velocity == .zero else { throw Failure.manipulation }
        scene.endManipulation(for: initial.id)
        scene.advance(by: 0.1)
        guard let released = scene.selectedObject, released.position.y < held.position.y else { throw Failure.manipulation }
        scene.setFixed(true, for: initial.id)
        scene.advance(by: 0.1)
        guard let fixed = scene.selectedObject, fixed.fixed,
              fixed.position == released.position, fixed.velocity == .zero else { throw Failure.repin }

        scene.setFixed(false, for: initial.id)
        for _ in 0..<180 { scene.advance(by: 1 / 60) }
        let boxContact: Float = 0.7 + initial.collisionRadius
        guard let onBox = scene.selectedObject, abs(onBox.position.y - boxContact) < 0.005 else { throw Failure.box }

        scene.setPosition(SIMD3(3, 0.35, 0), for: boxID)
        let sphereID = scene.add(.sphere)
        scene.setPosition(SIMD3(0, 0.36, 0), for: sphereID)
        scene.selection = initial.id
        scene.setPosition(SIMD3(0, 2.5, 0), for: initial.id)
        for _ in 0..<180 { scene.advance(by: 1 / 60) }
        let sphereContact: Float = 0.72 + initial.collisionRadius
        guard let onSphere = scene.selectedObject, abs(onSphere.position.y - sphereContact) < 0.005 else { throw Failure.sphere }

        scene.setPosition(SIMD3(-3, 0.36, 0), for: sphereID)
        for _ in 0..<180 { scene.advance(by: 1 / 60) }
        guard let onFloor = scene.selectedObject,
              abs(onFloor.position.y - initial.collisionRadius) < 0.005 else { throw Failure.floor }
    }
}
