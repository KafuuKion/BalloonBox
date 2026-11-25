import Foundation
import Observation
import simd

struct SceneObject: Identifiable, Equatable {
    enum Kind: Equatable {
        case balloon
        case sphere
        case box
        case imported(ImportedModel)

        var displayName: String {
            switch self {
            case .balloon: "气球"
            case .sphere: "球体"
            case .box: "方块"
            case .imported: "USDZ物体"
            }
        }
    }

    let id = UUID()
    let kind: Kind
    let name: String
    var position: SIMD3<Float>
    var rotationDegrees: SIMD3<Float> = .zero
    // Full extents, in scene units. The world Y axis points up.
    let size: SIMD3<Float>
    var fixed = true
    var velocity: SIMD3<Float> = .zero
    var isPhotographySet = false
    var importedAsBalloon = false

    var isBalloon: Bool { kind == .balloon || importedAsBalloon }

    var orientation: simd_quatf {
        let radians = rotationDegrees * (.pi / 180)
        let x = simd_quatf(angle: radians.x, axis: SIMD3(1, 0, 0))
        let y = simd_quatf(angle: radians.y, axis: SIMD3(0, 1, 0))
        let z = simd_quatf(angle: radians.z, axis: SIMD3(0, 0, 1))
        return z * y * x
    }

    var collisionRadius: Float { max(size.x, size.y, size.z) / 2 }
}

@MainActor
@Observable
final class SceneState {
    let vrm = VRMPhotoStage()
    private(set) var objects: [SceneObject] = []
    private(set) var membraneSurfaces: [UUID: MembraneSnapshot] = [:]
    private(set) var membraneMembershipRevision = UUID()
    @ObservationIgnored private(set) var membraneGeometryRevision = UUID()
    var selection: UUID?
    var isPaused = false {
        didSet {
            if isPaused { simulationRemainder = 0 }
            vrm.setPaused(isPaused)
            if oldValue != isPaused, !membranes.isEmpty { rememberMembranePlatformPoses() }
        }
    }

    @ObservationIgnored private var simulationRemainder: Float = 0
    @ObservationIgnored private var manipulatedID: UUID?
    @ObservationIgnored private var membranes: [UUID: ExperimentalMembrane] = [:]
    private var membraneSolids: [UUID: (solids: [MembraneSolid], isComplete: Bool)] = [:]
    @ObservationIgnored private var membranePlatformPoses: [UUID: MembranePose] = [:]
    @ObservationIgnored var editorCamera = WorkspaceCamera()
    private static let step: Float = 1 / 120

    init() { add(.balloon) }

    var selectedObject: SceneObject? {
        objects.first { $0.id == selection }
    }

    var hasPhotographySet: Bool { objects.contains(where: \.isPhotographySet) }

    var propRightEdge: Float {
        objects.lazy.filter { !$0.isPhotographySet }.reduce(0) { max($0, $1.position.x + $1.size.x / 2) }
    }

    @discardableResult
    func add(_ kind: SceneObject.Kind) -> UUID {
        add(kind, importedAsBalloon: false)
    }

    private func add(_ kind: SceneObject.Kind, importedAsBalloon: Bool) -> UUID {
        let count = objects.count(where: { $0.kind == kind })
        let name = count == 0 ? kind.displayName : "\(kind.displayName) \(count + 1)"
        let offset = Float(count) * 0.85
        let object: SceneObject
        switch kind {
        case .balloon:
            // Preserve the Heart P3 preview mesh's proportions at the initial scene scale.
            object = SceneObject(kind: kind, name: name, position: SIMD3(offset, 1.15, 0), size: SIMD3(0.641, 0.84, 0.480))
        case .sphere:
            object = SceneObject(kind: kind, name: name, position: SIMD3(-0.82 - offset, 0.36, 0), size: SIMD3(repeating: 0.72))
        case .box:
            object = SceneObject(kind: kind, name: name, position: SIMD3(0.82 + offset, 0.35, 0), size: SIMD3(0.7, 0.7, 0.7))
        case .imported(let model):
            let height = importedAsBalloon ? max(1.15, simd_reduce_max(model.size) / 2) : model.size.y / 2
            let position = SIMD3(propRightEdge + 0.2 + model.size.x / 2, height, 0)
            object = SceneObject(kind: kind, name: model.name, position: position, size: model.size,
                                 importedAsBalloon: importedAsBalloon)
        }
        objects.append(object)
        if !membranes.isEmpty, case .imported(let model) = kind { prepareMembranePlatform(object, model: model) }
        selection = object.id
        return object.id
    }

    @discardableResult
    func importModel(from url: URL, asBalloon: Bool = false) async throws -> UUID {
        let model = try await ImportedModel.load(from: url)
        try Task.checkCancellation()
        return add(.imported(model), importedAsBalloon: asBalloon)
    }

    func setPosition(_ position: SIMD3<Float>, for id: UUID) {
        guard position.x.isFinite, position.y.isFinite, position.z.isFinite,
              let index = objects.firstIndex(where: { $0.id == id }) else { return }
        objects[index].position = position
        objects[index].velocity = .zero
        if membranes[id] != nil { membraneGeometryRevision = UUID() }
    }

    func setRotation(_ rotationDegrees: SIMD3<Float>, for id: UUID) {
        guard rotationDegrees.x.isFinite, rotationDegrees.y.isFinite, rotationDegrees.z.isFinite,
              let index = objects.firstIndex(where: { $0.id == id }) else { return }
        objects[index].rotationDegrees = rotationDegrees
        if manipulatedID == id { objects[index].velocity = .zero }
        if membranes[id] != nil { membraneGeometryRevision = UUID() }
    }

    func setFixed(_ fixed: Bool, for id: UUID) {
        guard let index = objects.firstIndex(where: { $0.id == id }),
              objects[index].isBalloon, objects[index].fixed != fixed else { return }
        objects[index].fixed = fixed
        objects[index].velocity = .zero
    }

    func setPhotographySet(_ enabled: Bool, for id: UUID) {
        guard let index = objects.firstIndex(where: { $0.id == id }),
              case .imported = objects[index].kind, !objects[index].isBalloon,
              objects[index].isPhotographySet != enabled else { return }
        objects[index].isPhotographySet = enabled
    }

    func membrane(for id: UUID) -> MembraneSnapshot? { membraneSurfaces[id] }

    func importedMembraneCoverage(for id: UUID) -> (hasSolids: Bool, isComplete: Bool) {
        (membraneSolids[id] != nil, membraneSolids[id]?.isComplete ?? false)
    }

    func setExperimentalMembrane(_ enabled: Bool, for id: UUID) {
        guard let object = objects.first(where: { $0.id == id }), object.kind == .balloon,
              enabled != (membranes[id] != nil) else { return }
        if enabled {
            if membranes.isEmpty {
                for candidate in objects {
                    if case .imported(let model) = candidate.kind { prepareMembranePlatform(candidate, model: model) }
                }
            }
            let membrane = ExperimentalMembrane(radius: Double(simd_reduce_min(object.size)) / 2, size: object.size)
            membranes[id] = membrane
            membraneSurfaces[id] = membrane.snapshot()
        } else {
            membranes.removeValue(forKey: id)
            membraneSurfaces.removeValue(forKey: id)
            if membranes.isEmpty {
                membraneSolids.removeAll()
                membranePlatformPoses.removeAll()
            }
        }
        membraneMembershipRevision = UUID()
    }

    private func prepareMembranePlatform(_ object: SceneObject, model: ImportedModel) {
        guard !object.isBalloon else { return }
        let geometry = model.photoParts()
        let parts = geometry.parts.map { MembraneSolid.components($0.mesh) }
        let solids = parts.flatMap(\.solids)
        guard !solids.isEmpty else { return }
        membraneSolids[object.id] = (solids, !geometry.isIncomplete && parts.allSatisfy(\.isComplete))
        membranePlatformPoses[object.id] = MembranePose(object)
    }

    private func rememberMembranePlatformPoses() {
        for object in objects where membraneSolids[object.id] != nil {
            membranePlatformPoses[object.id] = MembranePose(object)
        }
    }

    private func takeMembranePlatforms() -> [MembranePlatform] {
        guard !membranes.isEmpty else { return [] }
        return objects.compactMap { object in
            guard let geometry = membraneSolids[object.id] else { return nil }
            let end = MembranePose(object)
            let start = membranePlatformPoses.updateValue(end, forKey: object.id) ?? end
            return MembranePlatform(id: object.id, motion: MembraneRigidMotion(start: start, end: end), solids: geometry.solids)
        }
    }

    func beginManipulation(for id: UUID) {
        guard objects.contains(where: { $0.id == id }) else { return }
        manipulatedID = id
    }

    func endManipulation(for id: UUID) {
        if manipulatedID == id { manipulatedID = nil }
    }

    func advance(by delta: Float) {
        guard !isPaused, delta.isFinite, delta > 0 else { return }
        vrm.advance(by: Double(delta))
        let activeBodies = objects.indices.filter { !objects[$0].fixed && objects[$0].id != manipulatedID }
        guard !activeBodies.isEmpty || !membranes.isEmpty else {
            simulationRemainder = 0
            return
        }

        simulationRemainder += min(delta, 12 * Self.step)
        guard simulationRemainder >= Self.step else { return }
        let obstacles = objects.filter { !$0.isBalloon }
        let completeSolids = membraneSolids.compactMapValues { $0.isComplete ? $0.solids : nil }
        var updated = objects
        var platforms = takeMembranePlatforms()
        var membraneChanged = false

        while simulationRemainder >= Self.step {
            let previous = membranes.isEmpty ? [] : updated
            for index in activeBodies {
                let exactImports = membranes[updated[index].id] == nil ? [:] : completeSolids
                PreviewPhysics.advance(&updated[index], step: Self.step, obstacles: obstacles, exactImports: exactImports)
            }
            if !membranes.isEmpty {
                for index in updated.indices {
                    let id = updated[index].id
                    guard var membrane = membranes[id] else { continue }
                    if previous[index].position != updated[index].position { membraneChanged = true }
                    membrane.advance(from: MembranePose(previous[index]), to: MembranePose(updated[index]),
                                     duration: Double(Self.step), platforms: platforms)
                    membranes[id] = membrane
                }
                platforms = platforms.map {
                    MembranePlatform(id: $0.id, motion: MembraneRigidMotion(start: $0.motion.end, end: $0.motion.end),
                                     solids: $0.solids)
                }
            }
            simulationRemainder -= Self.step
        }
        for (id, membrane) in membranes {
            let previous = membraneSurfaces[id]
            let snapshot = membrane.snapshot(reusing: previous)
            if previous?.displayMesh.positions != snapshot.displayMesh.positions { membraneChanged = true }
            membraneSurfaces[id] = snapshot
        }
        if membraneChanged { membraneGeometryRevision = UUID() }
        if updated != objects { objects = updated }
    }
}

// A conservative spherical contact proxy for the preview balloon. Real membrane
// deformation, material response, and buoyancy belong in the full solver.
private enum PreviewPhysics {
    static func advance(_ balloon: inout SceneObject, step: Float, obstacles: [SceneObject],
                        exactImports: [UUID: [MembraneSolid]]) {
        balloon.velocity.y -= 2.6 * step
        balloon.position += balloon.velocity * step

        resolveFloor(for: &balloon)
        for obstacle in obstacles {
            switch obstacle.kind {
            case .balloon: break
            case .sphere: resolveSphere(obstacle, for: &balloon)
            case .box:
                resolveBox(center: .zero, halfSize: obstacle.size / 2, on: obstacle, for: &balloon)
            case .imported(let model):
                if let solids = exactImports[obstacle.id] {
                    resolveImported(solids, on: obstacle, for: &balloon)
                } else {
                    for proxy in model.proxies {
                        resolveBox(center: proxy.center, halfSize: proxy.halfSize, on: obstacle, for: &balloon)
                    }
                }
            }
        }
        resolveFloor(for: &balloon)
    }

    private static func resolveImported(_ solids: [MembraneSolid], on obstacle: SceneObject, for balloon: inout SceneObject) {
        let pose = MembranePose(obstacle)
        for solid in solids {
            let center = pose.local(MembranePoint(balloon.position))
            if let hit = solid.sphereContact(at: center, radius: Double(balloon.collisionRadius)) {
                let normal = SIMD3<Float>(pose.rotation.act(hit.normal))
                resolve(normal: normal, depth: Float(hit.depth), for: &balloon)
            }
        }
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
