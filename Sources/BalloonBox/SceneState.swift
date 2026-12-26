import Foundation
import Observation
import simd

struct SceneObject: Identifiable, Equatable {
    enum Kind: Equatable {
        case balloon
        case sphere
        case box
        case imported(ImportedModel)
        case roundOpen(OpenBalloon)
        case vrm

        var displayName: String {
            switch self {
            case .balloon: "气球"
            case .sphere: "球体"
            case .box: "方块"
            case .imported: "3D物体"
            case .roundOpen(let balloon): balloon.displayName
            case .vrm: "VRM人物"
            }
        }

        var roundOpenBalloon: OpenBalloon? {
            if case .roundOpen(let balloon) = self { balloon } else { nil }
        }
    }

    /// BX-42: the gas of an inflatable balloon, in unscaled-model cubic metres at atmospheric pressure. Running
    /// physics moves `air` toward `target` (in at `rate` per second; out through the open mouth).
    struct Inflation: Codable, Equatable, Sendable {
        var air: Double
        var target: Double
        var rate: Double

        var isValid: Bool { air.isFinite && target.isFinite && rate.isFinite && air > 0 && target > 0 && rate > 0 }
    }

    let id: UUID
    fileprivate(set) var kind: Kind
    fileprivate(set) var name: String
    var position: SIMD3<Float>
    var rotationDegrees: SIMD3<Float> = .zero
    // Full extents, in scene units. The world Y axis points up.
    fileprivate(set) var size: SIMD3<Float>
    fileprivate var presetBalloonSize: SIMD3<Float>? = nil
    fileprivate var presetBalloonScale: Float = 1
    fileprivate static let defaultBalloonSize = SIMD3<Float>(0.641, 0.84, 0.480)
    var fixed = true
    var velocity: SIMD3<Float> = .zero
    /// World-space angular velocity in radians per second.
    var angularVelocity: SIMD3<Float> = .zero
    var isPhotographySet = false
    var importedAsBalloon = false
    fileprivate var startsWithCrystalBalloon = true
    /// BX-38: an object can leave physics entirely. It keeps its place, still shows in the
    /// viewport and in photography, and is neither moved by nor an obstacle to anything.
    /// Independent of `fixed` and the global pause.
    var physicsEnabled = true
    /// Present for an inflatable balloon only.
    var inflation: Inflation?

    var isBalloon: Bool { kind == .balloon || importedAsBalloon || kind.roundOpenBalloon != nil }
    var usesCrystalBalloonDefault: Bool { isBalloon && startsWithCrystalBalloon }

    /// Takes part in physics: moves when free, blocks others, and counts for penetration.
    var participatesInPhysics: Bool { physicsEnabled && kind != .vrm }

    var supportsPhysicsToggle: Bool { kind != .vrm }

    var supportsFixing: Bool {
        switch kind {
        case .balloon, .sphere, .box: true
        case .imported(let model): importedAsBalloon || model.rigidContact != nil
        case .roundOpen: true
        case .vrm: false
        }
    }

    init(id: UUID = UUID(), kind: Kind, name: String, position: SIMD3<Float>,
         rotationDegrees: SIMD3<Float> = .zero, size: SIMD3<Float>, fixed: Bool = true) {
        self.id = id
        self.kind = kind
        self.name = name
        self.position = position
        self.rotationDegrees = rotationDegrees
        self.size = size
        if kind == .balloon { presetBalloonSize = size }
        self.fixed = fixed
    }

    var orientation: simd_quatf { workspaceOrientation(rotationDegrees) }
    var collisionRadius: Float { max(size.x, size.y, size.z) / 2 }

    /// BX-46: how the inspector's 「尺寸」 section resizes this object (BB-D41).
    enum Resizing: Equatable {
        /// A preset box: width, height and depth each.
        case box
        /// A preset sphere: one diameter.
        case sphere
        /// One uniform scale of the object's source size.
        case uniform(scale: Float)
    }

    /// Each preset axis and a sphere's diameter, in metres.
    static let sizeRange: ClosedRange<Float> = 0.001...10
    /// An imported prop's or a person's uniform scale relative to its source.
    static let scaleRange: ClosedRange<Float> = 0.01...100

    /// A person's scale lives on the stage; `SceneState.resizing(of:)` answers for every object.
    fileprivate var ownResizing: Resizing? {
        switch kind {
        case .box: return .box
        case .sphere: return .sphere
        case .imported(let model): return .uniform(scale: model.scale)
        case .balloon: return .uniform(scale: presetBalloonScale)
        case .roundOpen(let balloon): return .uniform(scale: balloon.scale)
        case .vrm:
            return nil
        }
    }

    // Together these two compare every stored field; a new field belongs to exactly one of them.
    /// Pose and motion: what a drag or a running step changes.
    func hasSamePose(as other: Self) -> Bool {
        position == other.position && rotationDegrees == other.rotationDegrees &&
            velocity == other.velocity && angularVelocity == other.angularVelocity && inflation?.air == other.inflation?.air
    }

    /// Identity, geometry and display fields.
    func hasSameStructure(as other: Self) -> Bool {
        id == other.id && kind == other.kind && name == other.name && size == other.size && fixed == other.fixed &&
            isPhotographySet == other.isPhotographySet && importedAsBalloon == other.importedAsBalloon &&
            usesCrystalBalloonDefault == other.usesCrystalBalloonDefault &&
            physicsEnabled == other.physicsEnabled && presetBalloonSize == other.presetBalloonSize &&
            presetBalloonScale == other.presetBalloonScale && inflation?.target == other.inflation?.target &&
            inflation?.rate == other.inflation?.rate
    }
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

    struct WorkspaceObjectRow: Identifiable, Equatable {
        let id: UUID
        let name: String
        let kind: SceneObject.Kind
        let isBalloon: Bool
        let usesCrystalBalloonDefault: Bool
        let isPhotographySet: Bool
        let fixed: Bool
        let physicsEnabled: Bool

        init(_ object: SceneObject) {
            id = object.id
            name = object.name
            kind = object.kind
            isBalloon = object.isBalloon
            usesCrystalBalloonDefault = object.usesCrystalBalloonDefault
            isPhotographySet = object.isPhotographySet
            fixed = object.fixed
            physicsEnabled = object.physicsEnabled
        }
    }

    enum WorkspaceRow: Identifiable {
        case object(WorkspaceObjectRow)
        case unavailable(SceneDocument.Object)
        case unavailableAvatar(SceneDocument.Avatar)

        var id: UUID {
            switch self {
            case .object(let object): object.id
            case .unavailable(let record): record.id
            case .unavailableAvatar(let record): record.id
            }
        }
    }

    var sceneHistory: ProjectActionHistory?
    var projectSession = SceneDocumentPanels.ProjectSession()
    private(set) var transformTool: TransformTool = .move

    func chooseTransformTool(_ requested: TransformTool) {
        guard requested != transformTool else { return }
        if let sceneHistory {
            sceneHistory.changeTransformTool(to: requested)
        } else {
            restoreTransformTool(requested)
        }
    }

    func restoreTransformTool(_ tool: TransformTool) {
        guard transformTool != tool else { return }
        transformTool = tool
    }
    let vrm = VRMPhotoStage()
    @ObservationIgnored private var objectStorage: [SceneObject] = []
    /// Changes with any field other than the pose and motion of a placed object.
    private(set) var objectStructureRevision = 0
    /// Changes with the pose or motion of a placed object. A drag or running step changes only this,
    /// so views that show no pose can skip it; the workspace viewport applies poses itself.
    private(set) var objectPoseRevision = 0
    /// Reading this observes both structure and pose. Readers that use identity, kind, size or
    /// display fields only should read `objectsIgnoringPose`.
    private(set) var objects: [SceneObject] {
        get {
            _ = objectStructureRevision
            _ = objectPoseRevision
            return objectStorage
        }
        set {
            let previous = objectStorage
            objectStorage = newValue
            var structureChanged = previous.count != newValue.count
            var poseChanged = structureChanged
            for (old, new) in zip(previous, newValue) {
                if structureChanged && poseChanged { break }
                if !structureChanged && !old.hasSameStructure(as: new) { structureChanged = true }
                if !poseChanged && !old.hasSamePose(as: new) { poseChanged = true }
            }
            if structureChanged { objectStructureRevision &+= 1 }
            if poseChanged { objectPoseRevision &+= 1 }
            // Pose changes belong to the viewport and inspector. The scene list
            // and material menu depend on the identity and display fields.
            if workspaceObjectRows.count != newValue.count ||
                zip(workspaceObjectRows, newValue).contains(where: { $0 != WorkspaceObjectRow($1) }) {
                workspaceObjectRows = newValue.map(WorkspaceObjectRow.init)
            }
            schedulePlacementValidation()
        }
    }

    /// The current objects, observing only their structure. Poses read here are current but untracked.
    var objectsIgnoringPose: [SceneObject] {
        _ = objectStructureRevision
        return objectStorage
    }
    private var workspaceObjectRows: [WorkspaceObjectRow] = []
    private(set) var placementPenetrationIDs: Set<UUID> = []
    var penetrationHighlightIDs: Set<UUID> { placementPenetrationIDs.union(vrm.anchorPenetrationActorIDs) }
    private(set) var unavailableResources: [SceneDocument.Object] = []
    /// The current handoff read or fit, presented beside its cancel action in the workspace toolbar.
    private(set) var restoreProgress: String?
    private(set) var restoreCancelTitle = "取消"
    private struct PendingOpenBalloonFit {
        let id: UUID
        let worker: Task<Void, Never>
        let result: CheckedContinuation<OpenBalloon.PreparedLoad, any Error>
    }
    @ObservationIgnored private var pendingOpenBalloonFit: PendingOpenBalloonFit?
    private(set) var viewportRevision = UUID()
    private(set) var membraneSurfaces: [UUID: MembraneSnapshot] = [:]
    @ObservationIgnored private var membraneDisplayStorage: [UUID: MembraneSnapshot.Display] = [:]
    @ObservationIgnored private var importedMembraneStorage: [UUID: ImportedMembraneSurface] = [:]
    /// Changes with any shown membrane surface, on every step of a running press. The workspace
    /// viewport applies the surfaces itself (see WorkspaceARView.observeMembranes), so a press
    /// re-evaluates no viewport body.
    private(set) var membraneSurfaceRevision = 0
    /// The authoring layers of each deformed import, observed apart from its changing surface.
    private(set) var importedMembraneAuthoringLayers: [UUID: ImportedMembraneSurface.AuthoringLayers] = [:]
    private(set) var membraneDisplaySurfaces: [UUID: MembraneSnapshot.Display] {
        get {
            _ = membraneSurfaceRevision
            return membraneDisplayStorage
        }
        set {
            membraneDisplayStorage = newValue
            membraneSurfaceRevision &+= 1
        }
    }
    private(set) var importedMembraneSurfaces: [UUID: ImportedMembraneSurface] {
        get {
            _ = membraneSurfaceRevision
            return importedMembraneStorage
        }
        set {
            importedMembraneStorage = newValue
            membraneSurfaceRevision &+= 1
            let layers = newValue.mapValues(\.authoringLayers)
            if layers != importedMembraneAuthoringLayers { importedMembraneAuthoringLayers = layers }
        }
    }
    /// The current surfaces, unobserved; for the viewport, which follows `membraneSurfaceRevision`.
    var membraneDisplaySurfacesIgnoringChanges: [UUID: MembraneSnapshot.Display] { membraneDisplayStorage }
    var importedMembraneSurfacesIgnoringChanges: [UUID: ImportedMembraneSurface] { importedMembraneStorage }
    private(set) var importedSurfaceForceRevision = UUID()
    private(set) var openSurfaceForces: [UUID: OpenBalloonSurfaceForce] = [:]
    private(set) var pendingOpenSurfaceForcePick: OpenSurfaceForcePick?
    struct VRMForceDraft {
        let actor: UUID
        var force: VRMLocalSpringForce
    }

    struct VRMSpringPosePick: Equatable {
        let actor: UUID
        let node: Int
        let surface: VRMPhotoStage.SurfaceAnchor.SurfacePoint
    }

    var vrmSpringPosePick: VRMSpringPosePick?
    var selectedVRMSpringPosePick: VRMSpringPosePick? {
        guard let pick = vrmSpringPosePick, selection == pick.actor,
              vrm.isSpringPaused(for: pick.actor) else { return nil }
        return pick
    }
    @ObservationIgnored private var vrmForceDraftStorage: VRMForceDraft?
    /// Changes when a force draft appears or goes, or its person, attachment, magnitude, switch or validity changes.
    private(set) var vrmForceDraftStructureRevision = 0
    /// Changes when the draft's direction changes: what dragging the arrow's end changes on every event.
    private(set) var vrmForceDraftDirectionRevision = 0
    /// Reading this observes the direction too. Views that show no direction read `shownVRMSpringForceIgnoringDirection`;
    /// the workspace viewport follows the draft itself.
    var vrmForceDraft: VRMForceDraft? {
        get {
            _ = vrmForceDraftStructureRevision
            _ = vrmForceDraftDirectionRevision
            return vrmForceDraftStorage
        }
        set {
            let previous = vrmForceDraftStorage
            vrmForceDraftStorage = newValue
            let sameStructure = switch (previous, newValue) {
            case (nil, nil): true
            case let (a?, b?): a.actor == b.actor && a.force.attachment == b.force.attachment &&
                a.force.magnitude == b.force.magnitude && a.force.enabled == b.force.enabled && a.force.isValid == b.force.isValid
            default: false
            }
            if !sameStructure { vrmForceDraftStructureRevision &+= 1 }
            if previous?.force.directionInModel != newValue?.force.directionInModel { vrmForceDraftDirectionRevision &+= 1 }
        }
    }
    /// The current draft, unobserved: for the workspace viewport, which follows it itself.
    var vrmForceDraftIgnoringChanges: VRMForceDraft? { vrmForceDraftStorage }
    private(set) var pendingSurfaceForcePick: SurfaceForcePick?
    private(set) var pendingSurfaceSculptPick: SurfaceSculptPick?
    private(set) var importedSurfaceSculptRevision = UUID()
    private(set) var importedSurfaceAnchorRevision = UUID()
    private(set) var membraneMembershipRevision = UUID()
    @ObservationIgnored private(set) var membraneGeometryRevision = UUID()
    @ObservationIgnored private(set) var simulationClockRevision = UUID()
    // Ready, detached render buffers are workspace state, independent of undo snapshots.
    @ObservationIgnored private var readyMembraneViewport: ImportedModel.PreparedMembraneViewport?
    private(set) var listSelectionIDs: Set<UUID> = []
    var selection: UUID? {
        didSet {
            // Opening or restoring history reinstate their saved missing selection separately.
            unavailableSelection = nil
            listSelectionIDs = selection.map { [$0] } ?? []
            if let ready = readyMembraneViewport, ready.identity != selectedMembraneViewportModel?.membraneViewportIdentity {
                readyMembraneViewport = nil
            }
            if oldValue != selection {
                if let selection { vrm.selectSubject(selection) }
                pendingSurfaceForcePick = nil
                pendingOpenSurfaceForcePick = nil
                vrmForceDraft = nil
                vrmSpringPosePick = nil
                pendingSurfaceSculptPick = nil
            }
        }
    }
    var isPaused: Bool {
        get { paused }
        set {
            guard newValue != paused else { return }
            if !newValue {
                refreshPlacementPenetrations()
                guard physicsHold?.blocksResume != true else { return }
            }
            applyPause(newValue)
        }
    }

    /// Side effects of an accepted pause change. Callers have already judged placement.
    private func applyPause(_ newValue: Bool) {
        if !newValue { validatedRigidPlacement = nil }
        paused = newValue
        if newValue {
            for object in objects where object.inflation != nil {
                cancelInflationRequest(for: object, keepingPublishedContacts: true)
            }
            schedulePlacementValidation()
        }
        else { releaseClearRoundPadSupports(toolID: nil) }
        simulationClockRevision = UUID()
        if !isPaused && preservesRestoredStep {
            preservesRestoredStep = false
            vrm.setPaused(false)
            return
        }
        if isPaused { simulationRemainder = 0 }
        vrm.setPaused(isPaused)
        if !membranes.isEmpty { rememberMembranePlatformPoses() }
    }
    private var paused = false
    private var requiredPhysicsResources: Set<UUID> = []

    var physicsResumeBlockers: [SceneDocument.Object] {
        let heldResources = Set(unresolvedRoundHeldPads.values.flatMap { [$0.balloonID, $0.toolID] })
        return unavailableResources.filter { requiredPhysicsResources.contains($0.id) || heldResources.contains($0.id) }
    }

    struct PhysicsHold: Equatable {
        let message: String
        /// False when another step may succeed, so the user can retry it.
        let blocksResume: Bool
    }

    /// The one reason the whole scene holds still. It clears by itself once the
    /// user separates the objects, relinks the resource, or a paired-wall step succeeds.
    var physicsHold: PhysicsHold? {
        if !placementPenetrationIDs.isEmpty {
            return PhysicsHold(message: "高亮的物体互相穿入。移开后即可继续物理。", blocksResume: true)
        }
        let blockers = physicsResumeBlockers
        if !blockers.isEmpty {
            return PhysicsHold(message: "物理保持暂停。请在场景层级中重新关联参与物理计算的模型原件：" +
                               blockers.map(\.name).joined(separator: "、"), blocksResume: true)
        }
        // A paired-wall step is only retried while running; blocking here could never clear.
        if let issue = importedDoublePresses.first(where: { id, trial in
            trial.pairedWallIssue != nil && workspaceObjectIgnoringPose(id)?.participatesInPhysics == true
        })?.value.pairedWallIssue {
            return PhysicsHold(message: "双压具试验已暂停：" + issue.message, blocksResume: false)
        }
        return nil
    }

    /// Each missing file once, though several objects or people may use it.
    func unavailableResourceNames(photography: PhotoBackground, avatarStage: VRMPhotoStage) -> [String] {
        let names = unavailableResources.map { $0.resource?.filename ?? $0.name } +
            [photography.unavailableDocumentPhotography?.resource.filename].compactMap { $0 } +
            avatarStage.unavailableResourceNames
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    private struct RigidPlacement: Equatable {
        let objectID: UUID
        let kind: SceneObject.Kind
        let pose: MembranePose
        let size: SIMD3<Float>
        let fixed: Bool
        let isBalloon: Bool
        /// An inflatable balloon's wall moves with its gas.
        let air: Double?

        init(_ object: SceneObject) {
            objectID = object.id
            kind = object.kind
            pose = MembranePose(object)
            size = object.size
            fixed = object.fixed
            isBalloon = object.isBalloon
            air = object.inflation?.air
        }
    }

    /// Placement validation also depends on the currently displayed Round wall. Keep this separate
    /// from RigidPlacement, whose pose/gas semantics are shared with physics request matching.
    private struct PlacementValidationInput: Equatable {
        let placement: RigidPlacement
        let shownWallRevision: Int?
    }

    /// How a prop presses an inflatable balloon's wall that dents.
    private enum PressMode: Int {
        /// Fixed or dragged: held where it is (BB-D36).
        case held
        /// Free, but held up by something else too (the floor, another prop, a second inflatable balloon): it presses
        /// with its weight, and the rigid step moves it on the dented wall (BB-D36).
        case loaded
        /// Free and held up by this wall alone: the dent solve moves it as a rigid body (BB-D39).
        case body
        /// Free and inside the wall (BB-D52): it presses the wall from within with its weight, and the rigid step moves
        /// it against the wall's inner side (BB-D48).
        case inside
        /// Free and inside a wall draped on it (BB-D52): the drape has no forces to move it, so the rigid step holds it
        /// where it lies, as the drape holds a fixed prop, until a solved wall comes back; the solve takes its weight.
        case wrapped
    }

    /// A prop a dent request asked for, as it was then.
    private struct PendingProp {
        let id: UUID
        let mode: PressMode
        let placement: RigidPlacement
        var pose: MembranePose { placement.pose }
        /// How far its surface reaches from its origin, metres (zero for a sphere, which turning does not move).
        let reach: Double
        /// Whether it was carried when asked for.
        let carried: Bool
    }

    /// A free prop a denting wall carries (BB-D39): the dent solve moves it, and the rigid step holds it meanwhile.
    fileprivate struct CarriedProp {
        let balloon: UUID
        let pose: MembranePose
        let velocity: SIMD3<Float>
        let angularVelocity: SIMD3<Float>
        /// Where its last step left it touching the wall (the balloon's membrane frame), for friction in the next.
        let contacts: [ShellDent.Obstacle.Body.Contact]
    }

    /// Running inflation of a balloon that props can meet (BB-D33, `stepInflation`).
    private struct InflationStep {
        /// The next gas, whose contact surface is being built, and running time not yet turned into gas.
        var pending: Double?
        var elapsed = 0.0
        /// A wall that dents (BB-D36): the request being solved for `pending`.
        var pendingKey: [Double]?
        /// The props `pendingKey` asked for, in its order, as they were then (BB-D39).
        var pendingProps: [PendingProp] = []
        /// The props that produced the accepted wall, before any subsequent rigid step.
        var shownProps: [PendingProp] = []
        var shownRevision: Int?
        var pendingFrame: MembranePose?
        var pendingManipulation: UUID?
        var pendingManipulationSequence = 0 as UInt64
        /// Whether `pendingKey` solves on the dent shown for the same inputs (BB-D49).
        var refining = false
        /// An exhausted step belongs to this particular command and geometry, not to the
        /// displayed wall. Pausing discards this record, so an explicit resume retries.
        var pendingInflation: SceneObject.Inflation?
        var pendingSurfaceForce: OpenBalloonSurfaceForce?
        var requestedGeometry: ArraySlice<Double> = []
        var stoppedAt: RigidPlacement?
    }
    @ObservationIgnored private var inflationSteps: [UUID: InflationStep] = [:]

    private func cancelInflationRequest(for object: SceneObject, keepingPublishedContacts: Bool = false) {
        object.kind.roundOpenBalloon?.cancelDentRequest()
        if keepingPublishedContacts, let old = inflationSteps[object.id], !old.shownProps.isEmpty,
           old.shownRevision == object.kind.roundOpenBalloon?.shown.revision {
            // An ordinary pause drops the pending solve and its timing. The same displayed wall can still support
            // the same prop after resume, provided no placement edit invalidates it and the contact still tests true.
            var pausedStep = InflationStep()
            pausedStep.shownProps = old.shownProps
            pausedStep.shownRevision = old.shownRevision
            inflationSteps[object.id] = pausedStep
        } else {
            inflationSteps[object.id] = nil
        }
    }

    private func invalidateInflationRequests(involving id: UUID) {
        discardInflatableSupport(for: id)
        for object in objects where object.inflation != nil {
            let step = inflationSteps[object.id]
            if object.id == id || step?.pendingProps.contains(where: { $0.id == id }) == true
                || step?.shownProps.contains(where: { $0.id == id }) == true {
                cancelInflationRequest(for: object)
            }
        }
    }
    /// Free props denting walls carry (BB-D39), by prop.
    @ObservationIgnored private var carriedProps: [UUID: CarriedProp] = [:]
    /// Free props a denting wall gave way under as bodies (BB-D39), with the balloon: each presses that wall with its
    /// weight (BB-D36) until it leaves it, so the wall is not dented and let go again and again under it.
    @ObservationIgnored private var uncarried: [UUID: UUID] = [:]
    /// Free props that met an inflatable balloon's wall in the last frame's rigid step (BB-D39).
    @ObservationIgnored private var metWalls: Set<UUID> = []
    /// Free props inside an inflatable's wall draped on them (BB-D52): the rigid step holds them, as it does carried ones.
    @ObservationIgnored private var wrappedProps: Set<UUID> = []

    /// A rigid contact from before a placement edit cannot hand the edited prop back to a dent solver.
    private func discardInflatableSupport(for id: UUID) {
        metWalls.remove(id)
        carriedProps[id] = nil
        uncarried[id] = nil
        wrappedProps.remove(id)
        for (propID, support) in carriedProps where support.balloon == id {
            carriedProps[propID] = nil
            metWalls.remove(propID)
        }
    }

    /// Pair results of the last shell check, paused or running. A pair is
    /// reused only when the shell, its tested vertices and the prop all match.
    private struct RunningRoundPlacement {
        let shell: RigidPlacement
        let basePositions: [Int: SIMD3<Float>]
        let display: ImportedMembraneSurface?
        let appliesDisplay: Bool
        var props: [UUID: (placement: RigidPlacement, penetrates: Bool)] = [:]
        /// A generic press's displayed shell with refit bounds, built once for every prop it meets.
        var deformation: ImportedRigidContact.Deformation?
        let shownWallRevision: Int?
    }

    fileprivate struct RoundPadSupport: Equatable {
        let toolID: UUID
        let solvedToolPose: MembranePose
        let inward: SIMD3<Double>
        let edits: [ImportedMembraneSurface.VertexEdit]
        let amplitude: Double
        let refined: RoundPadRefinement.Frame?
        var coarseBase: [ImportedMembraneSurface.VertexEdit]? = nil
        /// The pad pose the last running drag event reached. Past the coarse projection's limit the
        /// solved pose stops following the pad, so this keeps the pose a running press actually reached.
        /// Nil for a support read from a file written before it was kept; `solvedToolPose` stands in.
        var runningToolPose: MembranePose? = nil

        /// Whether `pose` was reached by a running press of this pad rather than placed while paused.
        /// Tolerance 1 µm: a running drag moves the pad 0.1 mm or more per event and a paused push of
        /// 0.05 mm already crosses V20's Round, while a Float coordinate near 2.5 m (one ulp 0.24 µm)
        /// comes back from a project file unchanged.
        func reachedWhileRunning(_ pose: MembranePose?) -> Bool {
            guard let pose else { return false }
            let record = runningToolPose ?? solvedToolPose
            return simd_distance(record.origin, pose.origin) <= 1e-6 &&
                abs(simd_dot(record.rotation.vector, pose.rotation.vector)) >= 1 - 1e-12
        }
    }

    private struct RoundPadPreparationKey: Equatable {
        let toolID: UUID
        let balloonModel: UUID
        let toolModel: UUID
        let center: SIMD2<Double>
        let side: Double
        let anchor: ImportedSurfaceAnchor.Checkpoint
        let target: SIMD3<Double>
    }

    private struct RoundPadPreparation {
        let id: UUID
        let key: RoundPadPreparationKey
        let started: ContinuousClock.Instant
        var basis: RoundPadRefinement.Basis?
        var work: Task<Void, Never>?
    }

    /// Rounds whose pad move fell back to the coarse projection while their
    /// refinement was still being prepared. Their pad pair is unknown, not crossing.
    @ObservationIgnored private var deferredRoundPadChecks: Set<UUID> = []
    /// shortcut: a fixed cap on how long a pad pair may stay unknown. Optimized builds
    /// prepared V20's refinement in 0.55-4.1 s over 40 cold opens; raise it if real assets prepare slower.
    private static let roundRefinementWait: Duration = .seconds(10)

    private func roundRefinementPending(on id: UUID) -> Bool {
        guard let item = roundPadPreparations[id], item.basis == nil, item.work != nil else { return false }
        return ContinuousClock.now - item.started < Self.roundRefinementWait
    }

    private enum RefinedPadSolve { case cleared(changed: Bool), pressed, unsolved }

    /// Press the source surface with a ready refinement at the pad's given pose.
    private func solveRoundPad(_ basis: RoundPadRefinement.Basis, on roundID: UUID, shell: ImportedRigidContact,
                               toolID: UUID, padPose: MembranePose, pad: ImportedFinitePadContact,
                               inward: SIMD3<Double>, localOrigin: SIMD3<Double>,
                               base: ImportedMembraneSurface?) -> RefinedPadSolve {
        let sourceEdits = base?.edits ?? []
        let sourcePositions = Dictionary(sourceEdits.map { ($0.index, $0.position) }, uniquingKeysWith: { _, last in last })
        guard pad.penetrates(shell, positions: sourcePositions) else {
            return .cleared(changed: roundPadSupports.removeValue(forKey: roundID) != nil)
        }
        guard let refined = basis.pressure(at: localOrigin, over: sourceEdits, pad: pad) else { return .unsolved }
        roundPadSupports[roundID] = .init(toolID: toolID, solvedToolPose: padPose, inward: inward, edits: [],
                                          amplitude: base?.amplitude ?? 0, refined: refined)
        return .pressed
    }

    /// Finish a deferred pad check: solve the pad's current pose with the refinement
    /// if it arrived, then let the ordinary check judge the result.
    private func finishDeferredRoundPadCheck(on roundID: UUID) {
        guard deferredRoundPadChecks.remove(roundID) != nil,
              let item = roundPadPreparations[roundID], let basis = item.basis,
              let round = workspaceObject(roundID), round.fixed, round.participatesInPhysics,
              case .imported(let model) = round.kind,
              model.id == item.key.balloonModel, let shell = model.rigidContact,
              let anchor = soleSurfaceAnchor(on: roundID), canSolveSurfaceAnchor(on: roundID),
              let tool = workspaceObject(item.key.toolID), tool.fixed, tool.participatesInPhysics,
              case .imported(let toolModel) = tool.kind,
              toolModel.id == item.key.toolModel, let padMesh = toolModel.rigidContact else { return }
        let held = roundPadSupports[roundID]
        guard held == nil || held?.toolID == tool.id else { return }
        let frame = MembranePose(round)
        let padPose = MembranePose(tool)
        // Invariant: this solves the pad's current pose, so it runs only while that pose is the one
        // its running press reached. A pad moved or turned while paused is judged as a paused placement.
        guard held?.reachedWhileRunning(padPose) != false else { return }
        let orientation = frame.rotation.inverse * padPose.rotation
        let localOrigin = frame.local(padPose.origin)
        guard simd_length_squared(orientation.imag) <= Double.ulpOfOne,
              let pad = ImportedFinitePadContact(.init(mesh: padMesh, origin: localOrigin, orientation: orientation)),
              let face = pad.wideFace(alignedWith: held?.inward ?? SIMD3(0, 0, -basis.side)) else { return }
        let inward = pad.normal(onFace: face)
        let target = frame.local(anchor.checkpoint.worldTargetMetres)
        guard basis.target == target, basis.matches(origin: localOrigin, inward: inward) else { return }
        let base = anchor.surface(over: unanchoredImportedSurface(on: roundID), localTarget: target)
        switch solveRoundPad(basis, on: roundID, shell: shell, toolID: tool.id, padPose: padPose, pad: pad,
                             inward: inward, localOrigin: localOrigin, base: base) {
        case .pressed, .cleared(changed: true): refreshSurfaceAnchorAfterPoseEdit(on: roundID)
        case .cleared(changed: false), .unsolved: break
        }
    }

    @ObservationIgnored private var roundPadPreparations: [UUID: RoundPadPreparation] = [:]
    private var roundPadPreparationRevision = UUID()
    var readyRoundPadRefinements: [UUID: RoundPadRefinement.Basis] {
        _ = roundPadPreparationRevision
        return roundPadPreparations.compactMapValues(\.basis)
    }
    @ObservationIgnored private var placementValidationScheduled = false
    @ObservationIgnored private var pendingRoundAnchorPlacement: Set<UUID> = []
    @ObservationIgnored private var roundPadSupports: [UUID: RoundPadSupport] = [:]
    private var unresolvedRoundHeldPads: [UUID: RoundHeldPadState] = [:]
    @ObservationIgnored private var validatedRigidPlacement: [PlacementValidationInput]?
    @ObservationIgnored private var runningRoundPlacements: [UUID: RunningRoundPlacement] = [:]
    @ObservationIgnored private var documentOperationDepth = 0
    @ObservationIgnored private var preservesRestoredStep = false
    @ObservationIgnored private var simulationRemainder: Float = 0
    @ObservationIgnored private var unavailableBodies: [UUID: SceneDocument.Checkpoint.Body] = [:]
    /// The saved wall of an inflatable balloon whose package is missing (BB-D52): kept for a resave, shown on relink.
    @ObservationIgnored private var unavailableOpenWalls: [UUID: SceneDocument.Checkpoint.OpenWall] = [:]
    @ObservationIgnored private var manipulatedID: UUID?
    @ObservationIgnored private var manipulationSequence = 0 as UInt64
    @ObservationIgnored private var manipulationStart: RigidPlacement?
    @ObservationIgnored private var membranes: [UUID: ExperimentalMembrane] = [:]
    @ObservationIgnored private var importedMembranes: [UUID: ImportedLocalMembrane] = [:]
    @ObservationIgnored private var importedDoublePresses: [UUID: ImportedDoublePressMembrane] = [:]
    @ObservationIgnored private var importedSurfaceForces: [UUID: ImportedSurfaceForce] = [:]
    /// Authored local forces kept, not acting, while their balloon is free or its local membrane is off.
    private(set) var parkedImportedSurfaceForces: [UUID: ImportedSurfaceForce.Checkpoint] = [:]
    @ObservationIgnored private var unavailableImportedSurfaceForces: [UUID: ImportedSurfaceForce.Checkpoint] = [:]
    @ObservationIgnored private var importedSurfaceSculpts: [UUID: ImportedSurfaceSculpt] = [:]
    @ObservationIgnored private var unavailableImportedSurfaceSculpts: [UUID: ImportedSurfaceSculpt.Checkpoint] = [:]
    /// Each balloon's anchors in the order they were added (BX-07). A balloon with none has no entry.
    @ObservationIgnored private var importedSurfaceAnchors: [UUID: [ImportedSurfaceAnchor]] = [:]
    @ObservationIgnored private var unavailableImportedSurfaceAnchors: [UUID: [ImportedSurfaceAnchor.Checkpoint]] = [:]
    @ObservationIgnored private var unavailableImportedMembranes: [UUID: ImportedLocalMembrane.Checkpoint] = [:]
    @ObservationIgnored private var unavailableImportedDoublePresses: [UUID: ImportedDoublePressMembrane.Checkpoint] = [:]
    @ObservationIgnored private var unavailableImportedMembraneProps: Set<UUID> = []
    private var membraneSolids: [UUID: (solids: [MembraneSolid], isComplete: Bool)] = [:]
    @ObservationIgnored private var membranePlatformPoses: [UUID: MembranePose] = [:]
    private var documentOrder: [UUID] = []
    private(set) var openedDocumentRevision = UUID()
    @ObservationIgnored private var projectPreview = SavedProjectPreview()

    var savedProjectPreview: Data? { projectPreview.bytes }

    func retainSavedProjectPreview(_ bytes: Data?) {
        projectPreview.bytes = bytes
    }

    // History shares the last saved preview within one open project and switches it on project replacement.
    fileprivate final class SavedProjectPreview {
        var bytes: Data?

        init(_ bytes: Data? = nil) { self.bytes = bytes }
    }
    @ObservationIgnored private var unavailableSelection: UUID?
    @ObservationIgnored var editorCamera = WorkspaceCamera() {
        didSet {
            if editorCamera != oldValue { selectedCameraViewID = nil }
        }
    }
    private(set) var selectedCameraViewID: String?
    private(set) var viewCameraRevision = UUID()
    private(set) var cameraViews: [SceneDocument.CameraView] = []
    private static let step: Float = 1 / 120

    init() { add(.balloon) }

    var selectedObject: SceneObject? {
        selection.flatMap(workspaceObject)
    }

    var selectedMembraneViewportModel: ImportedModel? {
        guard let object = selectedObjectIgnoringPose, object.importedAsBalloon,
              case .imported(let model) = object.kind else { return nil }
        return model
    }

    func hasReadyMembraneViewport(for identity: ImportedSurfaceForce.GeometryIdentity) -> Bool {
        readyMembraneViewport?.identity == identity
    }

    func offerMembraneViewport(_ ready: ImportedModel.PreparedMembraneViewport) {
        guard readyMembraneViewport == nil,
              selectedMembraneViewportModel?.membraneViewportIdentity == ready.identity else { return }
        readyMembraneViewport = ready
    }

    func takeMembraneViewport(for identity: ImportedSurfaceForce.GeometryIdentity) -> ImportedMembraneViewportMesh? {
        guard hasReadyMembraneViewport(for: identity) else { return nil }
        let bridge = readyMembraneViewport?.bridge
        readyMembraneViewport = nil
        return bridge
    }

    func selectWorkspaceRows(_ ids: Set<UUID>) {
        let selected = workspaceRows.compactMap { row -> UUID? in
            guard case .object(let object) = row, ids.contains(object.id) else { return nil }
            return object.id
        }
        let available = Set(selected)
        guard available != listSelectionIDs else { return }
        selection = selection.flatMap { available.contains($0) ? $0 : nil } ?? selected.first
        listSelectionIDs = available
    }

    private func avatarObject(_ subject: VRMPhotoSubject) -> SceneObject {
        SceneObject(id: subject.id, kind: .vrm, name: subject.name, position: subject.position,
                    rotationDegrees: subject.rotationDegrees, size: subject.size)
    }

    var workspaceObjects: [SceneObject] { objects + vrm.subjects.map(avatarObject) }
    /// Like `workspaceObjects`, observing the structure of placed objects and avatars only.
    var workspaceObjectsIgnoringPose: [SceneObject] { objectsIgnoringPose + vrm.subjectsIgnoringPose.map(avatarObject) }

    var selectedWorkspaceObjectRow: WorkspaceObjectRow? {
        guard let selection else { return nil }
        return workspaceObjectRows.first { $0.id == selection }
    }

    var workspaceRows: [WorkspaceRow] {
        let objectRows = inDocumentOrder(workspaceObjectRows.map(WorkspaceRow.object) +
                                         unavailableResources.map(WorkspaceRow.unavailable), id: \.id)
        return objectRows + vrm.characterIDs.compactMap { id in
            // A row shows no pose, so moving an avatar does not re-evaluate the list.
            if let subject = vrm.subjectIgnoringPose(withID: id) { return .object(WorkspaceObjectRow(avatarObject(subject))) }
            return vrm.unavailableAvatar(withID: id).map(WorkspaceRow.unavailableAvatar)
        }
    }

    func workspaceObject(_ id: UUID) -> SceneObject? {
        vrm.subject(withID: id).map(avatarObject) ?? objects.first { $0.id == id }
    }

    /// Like `workspaceObject(_:)`, observing an object's or avatar's structure only; its pose is current but untracked.
    func workspaceObjectIgnoringPose(_ id: UUID) -> SceneObject? {
        vrm.subjectIgnoringPose(withID: id).map(avatarObject) ?? objectsIgnoringPose.first { $0.id == id }
    }

    var selectedObjectIgnoringPose: SceneObject? {
        selection.flatMap(workspaceObjectIgnoringPose)
    }

    static func validObjectName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.rangeOfCharacter(from: .newlines) == nil else { return nil }
        return name
    }

    /// Renames a placed object or a person as one undoable step. A person's name is saved only when it
    /// differs from its file's own name; matching poses, drops and relinks never reads it.
    @discardableResult
    func renameObject(_ id: UUID, to input: String) -> Bool {
        guard let name = Self.validObjectName(input) else { return false }
        if let person = vrm.subjectIgnoringPose(withID: id) {
            guard person.name != name else { return false }
            return edit("重命名人物") { vrm.renameSubject(id, to: name) } == true
        }
        guard let index = objects.firstIndex(where: { $0.id == id }), objects[index].name != name else { return false }
        return edit("重命名对象") {
            objects[index].name = name
            return true
        } == true
    }

    var hasPhotographySet: Bool { objectsIgnoringPose.contains(where: \.isPhotographySet) }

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
            object = SceneObject(kind: kind, name: name, position: SIMD3(offset, 1.15, 0), size: SceneObject.defaultBalloonSize)
        case .sphere:
            object = SceneObject(kind: kind, name: name, position: SIMD3(-0.82 - offset, 0.36, 0), size: SIMD3(repeating: 0.72))
        case .box:
            object = SceneObject(kind: kind, name: name, position: SIMD3(0.82 + offset, 0.35, 0), size: SIMD3(0.7, 0.7, 0.7))
        }
        return insert(object)
    }

    private func insert(_ object: SceneObject) -> UUID {
        objects.append(object)
        if !membranes.isEmpty, case .imported(let model) = object.kind { prepareMembranePlatform(object, model: model) }
        prepareRoundPadRefinement(for: object)
        selection = object.id
        return object.id
    }

    #if BALLOONBOX_OFFSCREEN
    @discardableResult
    func importModel(from url: URL, asBalloon: Bool = false) async throws -> UUID {
        let model = try await ImportedModel.load(from: url)
        let ready = asBalloon ? try await model.prepareMembraneViewport() : nil
        try Task.checkCancellation()
        return placeImportedModel(model, asBalloon: asBalloon, ready: ready)
    }
    #endif

    @discardableResult
    func placeImportedModel(_ model: ImportedModel, asBalloon: Bool,
                            ready: ImportedModel.PreparedMembraneViewport? = nil) -> UUID {
        let rightEdge = max(propRightEdge, vrm.rightEdge)
        let height = asBalloon ? max(1.15, simd_reduce_max(model.size) / 2) : model.size.y / 2
        let position = SIMD3(rightEdge + 0.2 + model.size.x / 2, height, 0)
        var object = SceneObject(kind: .imported(model), name: model.name, position: position, size: model.size)
        object.importedAsBalloon = asBalloon
        let id = insert(object)
        if let ready { offerMembraneViewport(ready) }
        return id
    }

    /// BX-42, BX-43: places an inflatable OPEN balloon held at its mouth, at the Normal endpoint.
    @discardableResult
    func placeOpenBalloon(_ balloon: OpenBalloon) -> UUID {
        let rightEdge = max(propRightEdge, vrm.rightEdge)
        let air = balloon.air(at: .normal)
        let size = balloon.envelope
        let count = objects.count(where: { $0.kind.roundOpenBalloon?.displayName == balloon.displayName })
        let name = count == 0 ? balloon.displayName : "\(balloon.displayName) \(count + 1)"
        // The mouth 10 cm above the floor, the MAX balloon's box centred on the object's origin.
        var object = SceneObject(kind: .roundOpen(balloon), name: name,
                                 position: SIMD3(rightEdge + 0.2 + size.x / 2, 0.1 + size.y / 2, 0), size: size)
        object.inflation = SceneObject.Inflation(air: air, target: air, rate: 1e-3)
        return insert(object)
    }

    /// Sets the gas an inflatable balloon heads for. Running physics moves it there over time;
    /// while paused, or with the balloon out of physics, it takes that amount at once.
    func setInflationTarget(_ target: Double, for id: UUID) {
        guard let index = objects.firstIndex(where: { $0.id == id }), var inflation = objects[index].inflation,
              let balloon = objects[index].kind.roundOpenBalloon, target.isFinite else { return }
        let clamped = min(max(target, balloon.air(at: .deflated)), balloon.air(at: .max) * 1.05)
        inflation.target = clamped
        if isPaused || !objects[index].participatesInPhysics, balloon.pose(air: clamped) != nil { inflation.air = clamped }
        if let pending = inflationSteps[id]?.pending, !Self.isBetween(pending, inflation.air, inflation.target) {
            cancelInflationRequest(for: objects[index])
        }
        guard objects[index].inflation != inflation else { return }
        objects[index].inflation = inflation
    }

    func setInflationRate(_ rate: Double, for id: UUID) {
        guard let index = objects.firstIndex(where: { $0.id == id }), objects[index].inflation != nil,
              rate.isFinite, rate > 0, objects[index].inflation?.rate != rate else { return }
        cancelInflationRequest(for: objects[index])
        objects[index].inflation?.rate = rate
    }

    /// Moves the gas of running inflatable balloons. Quasi-static: each step solves a new equilibrium.
    private func advanceInflations(by delta: Float) {
        var updated = objects
        var changed = false
        let interval = Double(min(delta, 4 * Self.step))
        let hasFreeProp = updated.contains { !$0.fixed && !$0.isBalloon && $0.participatesInPhysics && $0.supportsFixing }
        var dentShown = false
        // Free props pressing a denting wall this frame, and those pressing it as bodies, with the balloon (BB-D39).
        var free: [UUID: UUID] = [:], bodies: [UUID: UUID] = [:]
        // Free props a draped wall holds (BB-D52).
        var wrapped: Set<UUID> = []
        defer { wrappedProps = wrapped }
        for index in updated.indices {
            guard let inflation = updated[index].inflation, updated[index].participatesInPhysics,
                  let balloon = updated[index].kind.roundOpenBalloon else { continue }
            let id = updated[index].id
            // Walls dent where props press (BB-D36; Round BB-D38). With none left, a shown dent is let go at once, without
            // waiting on a solve still running, and the gas moves as with no dent.
            if balloon.dents {
                let pressing = propsPressing(updated[index], among: updated)
                let force = activeOpenSurfaceForce(for: id)
                let hasForceWork = force != nil && balloon.supportsSurfaceForce(at: max(inflation.air, inflation.target))
                for entry in pressing where entry.mode != .held {
                    free[entry.prop.id] = id
                    if entry.mode == .body { bodies[entry.prop.id] = id }
                }
                if pressing.isEmpty, !hasForceWork {
                    if inflationSteps[id]?.pendingKey != nil || inflationSteps[id]?.stoppedAt != nil {
                        cancelInflationRequest(for: updated[index])
                    }
                    if balloon.shown.dent != nil {
                        balloon.clearDent()
                        dentShown = true
                    }
                }
                if !pressing.isEmpty || hasForceWork {
                    let (air, shown, moved) = stepDentedInflation(of: updated[index], balloon, pressing: pressing, force: force,
                                                                  interval: interval, objects: &updated)
                    if shown { dentShown = true }
                    if moved { changed = true }
                    if let air, air != inflation.air {
                        updated[index].inflation?.air = air
                        changed = true
                    }
                    // Free props inside a wall draped on them stand where they lie, at rest (BB-D52).
                    if updated[index].fixed, let shownAir = updated[index].inflation?.air, balloon.drapes(at: shownAir) {
                        for entry in pressing where entry.mode == .inside || entry.mode == .wrapped {
                            wrapped.insert(entry.prop.id)
                            guard let p = updated.firstIndex(where: { $0.id == entry.prop.id }),
                                  updated[p].velocity != .zero || updated[p].angularVelocity != .zero else { continue }
                            updated[p].velocity = .zero
                            updated[p].angularVelocity = .zero
                            changed = true
                        }
                    }
                    continue
                }
            }
            let fixed = fixedProps(reaching: updated[index], among: updated)
            // With no prop to meet, the gas moves every frame as drawn.
            guard !updated[index].fixed || hasFreeProp || !fixed.isEmpty else {
                inflationSteps[id] = nil
                guard inflation.air != inflation.target,
                      let pose = balloon.advance(air: inflation.air, toward: inflation.target, rate: inflation.rate, by: interval)
                else { continue }
                updated[index].inflation?.air = pose.freeAir
                changed = true
                continue
            }
            if let air = stepInflation(of: updated[index], balloon, interval: interval), air != inflation.air {
                updated[index].inflation?.air = air
                changed = true
            }
        }
        // A prop stays carried only while it is where its last step left it and still presses that wall as a body; the
        // rigid step takes over the rest, from the velocity the step gave them.
        if !uncarried.isEmpty { uncarried = uncarried.filter { free[$0.key] == $0.value } }
        if !carriedProps.isEmpty {
            carriedProps = carriedProps.filter { id, carried in
                bodies[id] == carried.balloon && updated.first(where: { $0.id == id }).map { stillCarried(carried, $0) } == true
            }
        }
        if changed {
            objects = updated
        } else if dentShown {
            // A new dent at the same gas: the viewport redraws the wall and the placement check sees it.
            objectPoseRevision &+= 1
            schedulePlacementValidation()
        }
    }

    /// Running inflation of a balloon whose wall dents (BB-D36). As `stepInflation`, a new state is published only once
    /// it is solved off the main actor, so the running contact, the drawn wall and a pause check see the same wall; but
    /// the state is the gas together with the dent the props press into the wall at it. A prop that moves re-solves the
    /// dent at the same gas. The gas never waits on the props (BX-49): every request is shown, the wall without a dent
    /// where none clear of them was found. Returns the gas to publish, whether a new dent was shown, and whether props it
    /// carries moved (BB-D39: a free prop the wall alone holds up is moved by the solve, and its step is published with
    /// the dent). The frame that shows a dent already asks for the next one (BX-34), so the solver is not left idle until
    /// the next frame.
    private func stepDentedInflation(of object: SceneObject, _ balloon: OpenBalloon, pressing: [(prop: SceneObject, mode: PressMode)],
                                     force: OpenBalloonSurfaceForce?,
                                     interval: Double, objects: inout [SceneObject]) -> (air: Double?, shown: Bool, moved: Bool) {
        guard let inflation = object.inflation else { return (nil, false, false) }
        var pressing = pressing
        let id = object.id
        let frame = MembranePose(object)
        let forceKey = force?.requestKey ?? []
        var step = inflationSteps[id] ?? InflationStep()
        defer { inflationSteps[id] = step }
        var air = inflation.air
        let target = inflation.target
        if let stopped = step.stoppedAt {
            let sameGesture = step.pendingManipulation == manipulatedID &&
                (manipulatedID == nil || step.pendingManipulationSequence == manipulationSequence)
            if sameGesture, stopped == RigidPlacement(object), step.pendingInflation == inflation,
               step.pendingSurfaceForce == force,
               step.requestedGeometry.elementsEqual(dentKey(of: pressing, on: frame) + forceKey) {
                return (nil, false, false)
            }
            step.stoppedAt = nil
        }
        // The gas keeps its rate however long a solve takes (BX-49): the time it ran goes into the next request.
        step.elapsed = min(step.elapsed + interval, 2 * OpenBalloon.dentBudget)
        // The work in flight is a sample of the current drag, so a long drag keeps getting results. Discrete edits and
        // release require the requested pose again. In particular a released free prop belongs to the rigid step.
        if let pendingAir = step.pending, step.pendingKey != nil,
           !Self.isBetween(pendingAir, air, target) || step.pendingSurfaceForce != force ||
                !matchesDentRequest(step, frame: frame, balloon: object, pressing: pressing) {
            balloon.cancelDentRequest()
            step.pending = nil
            step.pendingKey = nil
        }
        var published: Double?
        var moved = false
        // Where the free props inside the wall stand with the dent about to be shown (BB-D52); a dent with nowhere clear
        // for one is dropped, not shown, as a request for a gas set meanwhile is, and the next request asks for the props
        // where they are. The gas keeps its rate: the time goes into that request.
        var insidePlaces: [(index: Int, pose: MembranePose)] = []
        if let key = step.pendingKey, step.pending != nil {
            // The worker can finish between two reads. Validate and publish the same snapshot.
            guard let outcome = balloon.dentOutcome(for: key) else { return (nil, false, false) }
            if case .dent(let dent) = outcome {
                if dent.usesProjectedContact, !projectedDentClearsTools(dent, step: step, in: objects) {
                    // Take another solver round from the last iterate if the temporary projection still crosses a tool.
                    // Keeping the requested gas here avoids sending the drive back out while it is still going in.
                    let latest = [dent.air] + dentKey(of: pressing, on: frame) + forceKey
                    requestDent(at: dent.air, from: air, key: latest, refining: false, continuing: true,
                                balloon: balloon, object: object, frame: frame, pressing: pressing, step: &step)
                    return (nil, false, false)
                }
                if let places = placesInside(dent, of: balloon, asked: step.pendingProps, frame: frame, in: objects) {
                    insidePlaces = places
                } else {
                    // Keep the wall and retry this gas from the shown state, with the prop where it is now.
                    step.pendingKey = nil
                    step.pending = nil
                    balloon.cancelDentRequest()
                    return requestDentRetry(at: dent.air, from: air, object: object, balloon: balloon,
                                            frame: frame, pressing: pressing, step: &step)
                }
            }
            step.pendingKey = nil
            step.pending = nil
            switch outcome {
            case .dent:
                balloon.show(outcome)
                step.shownProps = step.pendingProps
                step.shownRevision = balloon.shown.revision
            case .failed:
                balloon.cancelDentRequest()
                return requestDentRetry(at: outcome.air, from: air, object: object, balloon: balloon,
                                        frame: frame, pressing: pressing, step: &step)
            // A further round that finds no dent leaves the one shown. Keep the actual
            // publication key so this interrupted refinement is eligible again after resume.
            case .clear where step.refining && balloon.shown.dent != nil:
                return stopDentRetry(on: object, balloon: balloon, step: &step)
            // A successful clear result releases the dent at the solved gas. Free props must still
            // stay on the inner side of the wall (BB-D52). The rigid step moved them
            // while it was solved: one clear of the undented wall stays where it is, one it took across goes back to where
            // it was asked for. A wall letting go of a prop sunk in its weight's dent may cross it there too: the prop is
            // lifted out, as far as the solve counts it clear (`ShellDent.settleReach`), and falls back in the rigid step.
            // With nowhere clear for one, or nowhere it stays inside the wall, the wall shown before stays, and the next
            // request asks for the props where they are.
            case .clear:
                guard step.pendingProps.contains(where: { $0.mode == .inside || $0.mode == .wrapped }) else {
                    balloon.show(outcome)
                    step.shownProps.removeAll()
                    break
                }
                // Validate the candidate without changing the last accepted wall or its support revision.
                guard let surface = balloon.contactSurface(air: outcome.air, useShownDent: false) else {
                    balloon.cancelDentRequest()
                    return requestDentRetry(at: outcome.air, from: air, object: object, balloon: balloon,
                                            frame: frame, pressing: pressing, step: &step)
                }
                let unwrapShifts: [SIMD3<Double>]
                if case .clear(_, _, _, let shifts) = outcome { unwrapShifts = shifts } else { unwrapShifts = [] }
                let scale = balloon.lengthScale
                let distances = [0, 0.002, 0.005, 0.01, 0.02, ShellDent.settleReach].map { $0 * scale }
                guard let places = placesInside(on: surface, of: balloon, draped: false, keepsClear: true, asked: step.pendingProps,
                                                frame: frame, in: objects, tries: { o in
                    var candidates: [SIMD3<Double>] = []
                    if o < unwrapShifts.count, simd_length_squared(unwrapShifts[o]) > 0 {
                        let preferred = frame.rotation.act(OpenBalloon.objectDirection(unwrapShifts[o])) * scale
                        let len = simd_length(preferred)
                        if len > 0 {
                            let unit = preferred / len
                            candidates.append(preferred)
                            candidates.append(preferred + unit * (0.001 * scale))
                            candidates.append(preferred + unit * (0.003 * scale))
                            candidates.append(preferred + unit * (0.006 * scale))
                        }
                    }
                    candidates.append(contentsOf: distances.map { SIMD3<Double>(0, $0, 0) })
                    if let hit = surface.nearestFace(to: frame.local(step.pendingProps[o].pose.origin), limit: 0.15 * scale) {
                        let inward = -frame.rotation.act(hit.normal)
                        if simd_length_squared(inward) > 0 {
                            let unitInward = simd_normalize(inward)
                            for d in distances.dropFirst() { candidates.append(unitInward * d) }
                            let combined = unitInward + SIMD3<Double>(0, 1, 0)
                            if simd_length(combined) > 0.1 {
                                let unitCombined = simd_normalize(combined)
                                for d in distances.dropFirst() { candidates.append(unitCombined * d) }
                            }
                            for d in distances.dropFirst() { candidates.append(-unitInward * d) }
                        }
                    }
                    return candidates
                }) else {
                    balloon.cancelDentRequest()
                    return requestDentRetry(at: outcome.air, from: air, object: object, balloon: balloon,
                                            frame: frame, pressing: pressing, step: &step)
                }
                balloon.show(outcome)
                insidePlaces = places
                step.shownProps.removeAll()
            }
            // A body the wall gave way under (it would fold, BB-D36) presses it with its weight from now on.
            for (o, request) in step.pendingProps.enumerated() where request.mode == .body {
                switch outcome {
                case .dent(let dent) where o < dent.motions.count && dent.motions[o] == nil: uncarried[request.id] = id
                case .clear(_, _, true, _), .failed: uncarried[request.id] = id
                default: break
                }
            }
            if case .dent(let dent) = outcome {
                moved = carry(dent, asked: step.pendingProps, on: object, in: &objects)
            } else {
                release(on: id)
            }
            for (p, pose) in insidePlaces {
                let next = SIMD3<Float>(pose.origin)
                let offset = next - objects[p].position
                guard simd_length_squared(offset) > 0 else { continue }
                // Placement correction keeps the prop on the inner side. Keep momentum tangent to the correction.
                let normal = simd_normalize(offset)
                let approach = simd_dot(objects[p].velocity, normal)
                if approach < 0 { objects[p].velocity -= approach * normal }
                objects[p].position = next
                moved = true
            }
            // The next request starts where the step left them.
            if moved {
                pressing = pressing.map { entry in (objects.first { $0.id == entry.prop.id } ?? entry.prop, entry.mode) }
            }
            // The gas the shown wall stands for: the pump waits there while the wall catches up (BX-49).
            published = outcome.air
            air = outcome.air
        }
        let shown = published != nil
        let props = dentKey(of: pressing, on: frame)
        var next = air
        if air != target, let pose = balloon.advance(air: air, toward: target, rate: inflation.rate, by: step.elapsed) {
            next = pose.freeAir
        }
        let inputs = [next] + props + forceKey
        var key = inputs
        // A dent shown short of settling (the time limit cut it; a balloon bending over on its neck takes a few, BB-D49),
        // for these same props, all held in place, and gas is solved on from where it got, up to `dentRounds` more times, the round counted after the inputs. (A carried
        // prop's request is a step of its motion, and is not repeated.)
        if let shownKey = balloon.shownDentKey, shownKey.count <= inputs.count + 1, Array(shownKey.prefix(inputs.count)) == inputs {
            key = shownKey
            let round = shownKey.count > inputs.count ? shownKey[inputs.count] : 0
            if round < Self.dentRounds, pressing.allSatisfy({ $0.mode == .held }), let dent = balloon.shown.dent,
               !dent.result.converged || dent.usesProjectedContact ||
                (force != nil && balloon.supportsSurfaceForce(at: next) && dent.surfaceForce != force) {
                key = inputs + [round + 1]
            }
        }
        guard key != balloon.shownDentKey else {
            if next == air { step.elapsed = 0 }
            return (published, shown, moved)
        }
        requestDent(at: next, from: air, key: key, refining: key.count > inputs.count,
                    balloon: balloon, object: object, frame: frame, pressing: pressing, step: &step,
                    afterWallPublication: shown)
        return (published, shown, moved)
    }

    private func stopDentRetry(on object: SceneObject, balloon: OpenBalloon,
                               step: inout InflationStep) -> (air: Double?, shown: Bool, moved: Bool) {
        balloon.cancelDentRequest()
        step.pending = nil
        step.pendingKey = nil
        step.elapsed = 0
        step.stoppedAt = RigidPlacement(object)
        // A failed solve must not leave a free prop owned by a wall that is no longer stepping.
        for request in step.pendingProps where request.mode == .body { uncarried[request.id] = object.id }
        release(on: object.id)
        return (nil, false, false)
    }

    private func requestDentRetry(at air: Double, from current: Double, object: SceneObject, balloon: OpenBalloon,
                                  frame: MembranePose, pressing: [(prop: SceneObject, mode: PressMode)],
                                  step: inout InflationStep) -> (air: Double?, shown: Bool, moved: Bool) {
        // A large pump step may fail to find contact or keep an enclosed prop clear. Subdivide from the valid pair.
        let next = current + (air - current) / 2
        // Equal or adjacent floating-point amounts have no representable midpoint.
        guard next != current, next != air else {
            return stopDentRetry(on: object, balloon: balloon, step: &step)
        }
        let key = [next] + dentKey(of: pressing, on: frame) + (activeOpenSurfaceForce(for: object.id)?.requestKey ?? [])
        requestDent(at: next, from: current, key: key, refining: false, continuing: true, balloon: balloon, object: object,
                    frame: frame, pressing: pressing, step: &step)
        return (nil, false, false)
    }

    private func requestDent(at air: Double, from current: Double, key: [Double], refining: Bool, continuing: Bool = false,
                             balloon: OpenBalloon, object: SceneObject, frame: MembranePose,
                             pressing: [(prop: SceneObject, mode: PressMode)], step: inout InflationStep,
                             afterWallPublication: Bool = false) {
        if !continuing { step.elapsed = 0 }
        step.pending = air
        step.pendingKey = key
        step.pendingInflation = object.inflation
        step.pendingSurfaceForce = activeOpenSurfaceForce(for: object.id)
        // A just-published wall can already be ahead of the object's frame-start copy.
        step.pendingInflation?.air = current
        // The key is [requested air] + original geometry + [optional refinement round].
        // Keep the original modes and ordering before dentObstacles filters or adapts them.
        step.requestedGeometry = key.dropFirst().dropLast(refining ? 1 : 0)
        step.pendingFrame = frame
        step.pendingManipulation = manipulatedID
        step.pendingManipulationSequence = manipulationSequence
        step.refining = refining
        // A carried prop advances by the same physics step as a rigid prop. Wait time belongs to the pump's clock.
        let asked = dentObstacles(pressing, on: balloon, frame: frame, step: Double(Self.step), balloonID: object.id)
        step.pendingProps = asked.props
        // Props held in place (fixed or dragged) and the gas are solved briefly, the wall shown as far as it got and the
        // next solve carrying on from there, so a new pose or gas waits at most one short solve; a body's step takes the
        // whole time limit.
        let draggingTool = pressing.contains { $0.prop.id == manipulatedID }
        let interactive = !object.fixed || object.id == manipulatedID || draggingTool
        let budget = interactive || pressing.allSatisfy({ $0.mode == .held }) ? OpenBalloon.motionBudget : OpenBalloon.dentBudget
        let shownProps = step.shownRevision == balloon.shown.revision ? step.shownProps : []
        let supportedInside = asked.props.indices.filter { index in
            let prop = asked.props[index]
            return prop.mode == .inside && shownProps.contains {
                $0.id == prop.id && ($0.mode == .inside || $0.mode == .wrapped)
                    && $0.placement.kind == prop.placement.kind && $0.placement.size == prop.placement.size
            }
        }
        // The new wall may have lowered its bearing point while the rigid step was carrying the prop above it.
        // Try continuing that bearing solution before freeing the wall if gravity takes the prop back toward it.
        let recedingInside = afterWallPublication && air >= current ? supportedInside.filter { index in
            pressing.contains { $0.prop.id == asked.props[index].id && $0.prop.velocity.y <= 9.81 * Self.step }
        } : []
        let rigidInside: [Int]
        if balloon.hasRoundMembrane, object.fixed, !supportedInside.isEmpty {
            var shownObject = object
            shownObject.inflation?.air = current
            rigidInside = supportedInside.filter { index in
                pressing.contains { entry in
                    entry.prop.id == asked.props[index].id &&
                        PropRigidDynamics.hasInnerBearing(entry.prop, on: shownObject, step: Double(Self.step))
                }
            }
        } else {
            rigidInside = []
        }
        balloon.requestDent(air: air, fromAir: current, obstacles: asked.obstacles, tools: asked.props.map(\.id),
                            supportedInside: supportedInside, recedingInside: recedingInside, rigidInside: rigidInside,
                            floor: balloon.dentFloor(at: frame), surfaceForce: step.pendingSurfaceForce, key: key, budget: budget,
                            interactive: interactive, draggingTool: draggingTool, continuing: continuing)
    }

    private func activeOpenSurfaceForce(for id: UUID) -> OpenBalloonSurfaceForce? {
        guard let control = openSurfaceForceControl(for: id), control.load.value > 0 else { return nil }
        return control
    }

    private func projectedDentClearsTools(_ dent: OpenBalloon.Dent, step: InflationStep, in objects: [SceneObject]) -> Bool {
        guard let frame = step.pendingFrame else { return false }
        for tool in step.pendingProps where tool.mode == .held {
            guard let prop = objects.first(where: { $0.id == tool.id }),
                  let shape = PropRigidDynamics.finitePlacementMesh(for: prop) ?? Self.pressShape(for: prop)?.shape else { return false }
            if dent.contact.hasPlacementPenetration(with: shape, obstacleOrigin: frame.local(tool.pose.origin),
                                                    obstacleRotation: frame.rotation.inverse * tool.pose.rotation) { return false }
        }
        return true
    }

    private static func isBetween(_ value: Double, _ start: Double, _ end: Double) -> Bool {
        min(start, end) <= value && value <= max(start, end)
    }

    private func matchesDentRequest(_ step: InflationStep, frame: MembranePose, balloon: SceneObject,
                                    pressing: [(prop: SceneObject, mode: PressMode)]) -> Bool {
        let sameGesture = manipulatedID != nil && step.pendingManipulation == manipulatedID &&
            step.pendingManipulationSequence == manipulationSequence
        // An equal placement does not make an old held sample part of a later gesture.
        // This also frees the same key for a new request after release or re-grab.
        if !sameGesture, let previous = step.pendingManipulation,
           previous == balloon.id || step.pendingProps.contains(where: { $0.id == previous }) {
            return false
        }
        let wallCanMove = !balloon.fixed ||
            (sameGesture && manipulatedID == balloon.id && step.pendingProps.allSatisfy({ $0.mode == .held }))
        guard step.pendingFrame == frame || wallCanMove
        else { return false }
        var requested = step.pendingProps.lazy.filter { $0.mode == .held }.makeIterator()
        for entry in pressing where entry.mode == .held {
            guard let old = requested.next(), old.id == entry.prop.id else { return false }
            let followingGesture = sameGesture && entry.prop.id == manipulatedID
            if !followingGesture && old.placement != RigidPlacement(entry.prop) { return false }
        }
        return requested.next() == nil
    }

    /// Props that press an inflatable balloon's wall where it dents (BB-D36): fixed props and the one being dragged
    /// whose bounds reach its MAX box, and free props held up off the floor there, which press with their weight or,
    /// held up by this wall alone, are moved by its solve (BB-D39).
    private func propsPressing(_ balloon: SceneObject, among objects: [SceneObject]) -> [(prop: SceneObject, mode: PressMode)] {
        objects.compactMap { prop in
            guard !prop.isBalloon, prop.participatesInPhysics, prop.supportsFixing,
                  let shape = PropRigidDynamics.finitePlacementMesh(for: prop) ?? Self.pressShape(for: prop)?.shape,
                  Self.reaches(shape, at: MembranePose(prop), inflatable: balloon) else { return nil }
            if prop.fixed || prop.id == manipulatedID { return (prop, .held) }
            // A free prop inside the wall (BB-D52; BX-50) presses it from within with its weight, and the rigid step moves
            // it against the wall's inner side (BB-D48): the solve keeps the wall off it, wrapping it as the gas goes.
            // Under a drape it is held where it lies.
            if PropRigidDynamics.isInside(prop, inflatable: balloon) {
                let draped = balloon.inflation.map { balloon.kind.roundOpenBalloon?.drapes(at: $0.air) == true } ?? false
                return (prop, draped && balloon.fixed ? .wrapped : .inside)
            }
            guard let bounds = Self.sceneBox(shape, at: MembranePose(prop)), bounds.lower.y > 0.001 else { return nil }
            // A sphere's contact with the wall solves slowly (tenths of a second, BB-D39): it presses with its weight.
            guard balloon.fixed, prop.kind != .sphere, uncarried[prop.id] != balloon.id,
                  Self.heldUpByWallAlone(prop, shape: shape, over: balloon, among: objects) else {
                return (prop, .loaded)
            }
            // A prop moving fast is left to the rigid step against the wall shown, pressing with its weight (BB-D36): the
            // solve would carry it in steps of centimetres, a few a second. One the wall carries is carried on up to twice
            // that speed, so it does not flicker between the two.
            let speed = simd_length(SIMD3<Double>(prop.velocity))
                + simd_length(SIMD3<Double>(prop.angularVelocity)) * Double(prop.collisionRadius)
            let limit = carriedProps[prop.id]?.balloon == balloon.id ? 2 * Self.carrySpeed : Self.carrySpeed
            return (prop, speed <= limit ? .body : .loaded)
        }
    }

    /// The fastest a free prop's surface may move, metres per second, for a denting wall's solve to move it (BB-D39).
    private static let carrySpeed = 0.1

    /// How many more times a dent the time limit cut short is solved on with nothing else changed (BB-D49).
    /// About ten seconds of further solving at `OpenBalloon.motionBudget` a round.
    private static let dentRounds = 100.0

    /// Whether nothing but `balloon`'s wall can hold up a free prop over it (BB-D39): its box keeps 5 mm off the floor
    /// and off every other object's box, and no other inflatable balloon reaches it. A stack, or a prop also leaning on
    /// something else, presses with its weight instead and is moved by the rigid step, which meets all of them (BB-D36).
    private static func heldUpByWallAlone(_ prop: SceneObject, shape: ImportedRigidContact, over balloon: SceneObject,
                                          among objects: [SceneObject]) -> Bool {
        let pose = MembranePose(prop)
        guard let box = sceneBox(shape, at: pose), box.lower.y > 0.005 else { return false }
        for other in objects where other.id != prop.id && other.id != balloon.id && other.participatesInPhysics {
            if other.kind.roundOpenBalloon != nil {
                if reaches(shape, at: pose, inflatable: other) { return false }
                continue
            }
            let near: (lower: SIMD3<Double>, upper: SIMD3<Double>)
            if let otherShape = PropRigidDynamics.finitePlacementMesh(for: other) ?? pressShape(for: other)?.shape,
               let otherBox = sceneBox(otherShape, at: MembranePose(other)) {
                near = otherBox
            } else {
                let centre = SIMD3<Double>(other.position), radius = Double(other.collisionRadius)
                near = (centre - radius, centre + radius)
            }
            if simd_reduce_max(near.lower - box.upper) < 0.005 && simd_reduce_max(box.lower - near.upper) < 0.005 { return false }
        }
        return true
    }

    /// A shape's bounds placed at `pose`, boxed in the scene.
    private static func sceneBox(_ shape: ImportedRigidContact, at pose: MembranePose) -> (lower: SIMD3<Double>, upper: SIMD3<Double>)? {
        guard let root = shape.nodes.first?.bounds else { return nil }
        return ShellDent.Obstacle.box(SIMD3<Double>(root.lower), SIMD3<Double>(root.upper), pose.world)
    }

    /// What a dent is solved for besides the gas, flattened so a change in any of it asks for a new solve: the
    /// balloon's pose, and each prop's shape, pose, size and how it presses, with a body's velocities (BB-D39).
    private func dentKey(of props: [(prop: SceneObject, mode: PressMode)], on frame: MembranePose) -> [Double] {
        func values(_ pose: MembranePose) -> [Double] {
            let q = pose.rotation.vector
            return [pose.origin.x, pose.origin.y, pose.origin.z, q.x, q.y, q.z, q.w]
        }
        var key = values(frame)
        for (prop, mode) in props {
            let shape: Double = switch prop.kind {
            case .box: 0
            case .sphere: 1
            default: 2 + Double(PropRigidDynamics.finitePlacementMesh(for: prop)?.surfaceVertices.count ?? 0)
            }
            key += withUnsafeBytes(of: prop.id.uuid) { $0.map(Double.init) }
            if case .imported(let model) = prop.kind {
                key += withUnsafeBytes(of: model.id.uuid) { $0.map(Double.init) }
            }
            key += [shape] + values(MembranePose(prop))
            key += [Double(prop.size.x), Double(prop.size.y), Double(prop.size.z), Double(mode.rawValue)]
            if mode == .body {
                let v = SIMD3<Double>(prop.velocity), w = SIMD3<Double>(prop.angularVelocity)
                key += [v.x, v.y, v.z, w.x, w.y, w.z]
            }
        }
        return key
    }

    /// The pressing props in the dent solve's frame, with what the request keeps of each. A free prop presses with its
    /// weight, of the mass the rigid step gives it; a body (BB-D39) is moved over `step` seconds with that mass and
    /// inertia, from its velocities, with friction at the contacts its last step ended on.
    private func dentObstacles(_ props: [(prop: SceneObject, mode: PressMode)], on balloon: OpenBalloon, frame: MembranePose,
                               step: Double, balloonID: UUID) -> (obstacles: [ShellDent.Obstacle], props: [PendingProp]) {
        let scale = balloon.lengthScale
        let areaScale = scale * scale
        let down = OpenBalloon.membraneDirection(frame.rotation.inverse.act([0, -1, 0]))
        func membrane(_ v: SIMD3<Float>) -> SIMD3<Double> { OpenBalloon.membraneDirection(frame.rotation.inverse.act(SIMD3<Double>(v))) }
        var obstacles: [ShellDent.Obstacle] = [], asked: [PendingProp] = []
        for (prop, mode) in props {
            let pose = MembranePose(prop)
            let origin = frame.local(pose.origin), rotation = frame.rotation.inverse * pose.rotation
            var obstacle: ShellDent.Obstacle
            let mass: Double
            switch prop.kind {
            case .box:
                obstacle = balloon.dentObstacle(box: SIMD3<Double>(prop.size) / 2, origin: origin, rotation: rotation)
                mass = Double(prop.size.x * prop.size.y * prop.size.z)
            case .sphere:
                let radius = Double(prop.collisionRadius)
                obstacle = balloon.dentObstacle(sphere: radius, origin: origin)
                mass = 4 / 3 * .pi * radius * radius * radius
            default:
                guard let shape = PropRigidDynamics.finitePlacementMesh(for: prop) ?? Self.pressShape(for: prop)?.shape else { continue }
                obstacle = balloon.dentObstacle(vertices: shape.surfaceVertices, triangles: shape.surfaceTriangles, origin: origin,
                                                rotation: rotation)
                mass = Double(prop.size.x * prop.size.y * prop.size.z)
            }
            var mode = mode, reach = 0.0, carried = false
            if mode == .body, let properties = PropRigidDynamics.massProperties(of: prop) {
                let axes = [SIMD3<Double>(1, 0, 0), [0, 1, 0], [0, 0, 1]].map { OpenBalloon.membraneDirection(rotation.act($0)) }
                let turn = simd_double3x3(columns: (axes[0], axes[1], axes[2]))
                let inertia = turn * simd_double3x3(diagonal: properties.inertia) * turn.transpose
                let lagged = carriedProps[prop.id].flatMap { $0.balloon == balloonID && stillCarried($0, prop) ? $0.contacts : nil }
                // Turning a sphere about its centre moves none of its surface.
                reach = prop.kind == .sphere ? 0 : properties.reach
                // A prop the wall carries, or one that met it in the last rigid step, waits for this solve: the rigid
                // step would otherwise slide or roll it on the wall shown meanwhile, and the step would come back for a
                // place it has left.
                carried = lagged != nil || metWalls.contains(prop.id)
                if carried {
                    carriedProps[prop.id] = CarriedProp(balloon: balloonID, pose: pose, velocity: prop.velocity,
                                                       angularVelocity: prop.angularVelocity, contacts: lagged ?? [])
                }
                // The solver uses source lengths and energy divided by scale³. Linear forces divide by
                // scale², with the angular state and the scene's step time unchanged.
                obstacle.body = .init(mass: properties.mass / scale, inertia: inertia * (1 / balloon.volumeScale),
                                      centre: balloon.membranePoint(origin), velocity: membrane(prop.velocity) / scale,
                                      angularVelocity: membrane(prop.angularVelocity), gravity: down * (9.81 / scale),
                                      step: step, radius: reach / scale, contacts: lagged ?? [])
            } else if mode != .held {
                if mode == .body { mode = .loaded }
                obstacle.load = down * (mass * 9.81 / areaScale)
            }
            obstacles.append(obstacle)
            asked.append(PendingProp(id: prop.id, mode: mode, placement: RigidPlacement(prop), reach: reach, carried: carried))
        }
        return (obstacles, asked)
    }

    /// Whether `object` is still the free prop `carried` left: where its last step put it, at the velocities it gave.
    private func stillCarried(_ carried: CarriedProp, _ object: SceneObject) -> Bool {
        !object.fixed && object.id != manipulatedID && object.participatesInPhysics && MembranePose(object) == carried.pose
            && object.velocity == carried.velocity && object.angularVelocity == carried.angularVelocity
    }

    /// Lets go of the props a balloon's wall carried: the rigid step moves them from here (BB-D39).
    private func release(on balloon: UUID) {
        guard carriedProps.values.contains(where: { $0.balloon == balloon }) else { return }
        carriedProps = carriedProps.filter { $0.value.balloon != balloon }
    }

    /// Moves the props a dent carried as bodies (BB-D39) to where their step took them, with its velocities, the dent
    /// shown with them, so the two never cross. Only a prop still about where it was asked for: a carried prop stood
    /// still meanwhile, and one the rigid step held on the wall barely moved (within a millimetre and a milliradian); one
    /// the person moved or fixed keeps its place. A step under `ShellDent.rest` leaves the prop where it was, at rest,
    /// so a settled prop neither creeps nor asks for more solves. A prop touching the wall at the end is carried on; one
    /// that left it goes back to the rigid step with the step's velocity. Returns whether any prop changed.
    private func carry(_ dent: OpenBalloon.Dent, asked: [PendingProp], on balloon: SceneObject,
                       in objects: inout [SceneObject]) -> Bool {
        let frame = MembranePose(balloon)
        let scale = balloon.kind.roundOpenBalloon?.lengthScale ?? 1
        func world(_ v: SIMD3<Double>) -> SIMD3<Double> { frame.rotation.act(OpenBalloon.objectDirection(v)) }
        var moved = false
        for (o, request) in asked.enumerated() where request.mode == .body {
            carriedProps[request.id] = nil
            guard o < dent.motions.count, let motion = dent.motions[o],
                  let index = objects.firstIndex(where: { $0.id == request.id }) else { continue }
            var prop = objects[index]
            let pose = MembranePose(prop)
            guard !prop.fixed, prop.id != manipulatedID, prop.participatesInPhysics,
                  !motion.contacts.isEmpty || request.carried,
                  simd_distance(pose.origin, request.pose.origin) <= 0.001 * scale,
                  abs(simd_dot(pose.rotation.vector, request.pose.rotation.vector)) >= cos(0.0005) else { continue }
            // Left where it was, it stays clear of the wall the step leaves it near.
            let still = simd_length(motion.shift) + simd_length(motion.turn) * (request.reach / scale) <= ShellDent.rest
                && motion.clearance > 2 * ShellDent.rest
            let turn = still ? SIMD3<Double>.zero : world(motion.turn)
            prop.position = SIMD3<Float>(request.pose.origin + (still ? .zero : world(motion.shift) * scale))
            let angle = simd_length(turn)
            if angle > 0 || pose.rotation.vector != request.pose.rotation.vector {
                let rotation = angle > 0 ? simd_quatd(angle: angle, axis: turn / angle) * request.pose.rotation : request.pose.rotation
                prop.rotationDegrees = Self.rotationDegrees(for: simd_normalize(rotation))
            }
            prop.velocity = still ? .zero : SIMD3<Float>(world(motion.velocity) * scale)
            prop.angularVelocity = still ? .zero : SIMD3<Float>(world(motion.angularVelocity))
            objects[index] = prop
            moved = true
            if !motion.contacts.isEmpty {
                carriedProps[request.id] = CarriedProp(balloon: balloon.id, pose: MembranePose(prop), velocity: prop.velocity,
                                                       angularVelocity: prop.angularVelocity, contacts: motion.contacts)
            }
        }
        return moved
    }

    /// Where the free props inside a wall stand when `dent` is shown (BB-D52), indices into `objects`; nil when it is not
    /// to be shown. As a body the wall carries (BB-D39), each goes where the solve left it, if it is still within 2 cm of
    /// where it was asked for: on a drape, there; in a dent, slid along its load as far as its weight sank it. Else it
    /// stays where it is. Either way the wall must be clear of it there by the test a pause applies (BX-23): the solve
    /// keeps its own wall off it, but not always by that test (an unfinished solve, the drawn surface). A drape is laid on
    /// the props where they were asked for, so one that has moved farther (fallen as the wall let go of it) is not on it,
    /// and would be held across it.
    private func placesInside(_ dent: OpenBalloon.Dent, of balloon: OpenBalloon, asked: [PendingProp], frame: MembranePose,
                              in objects: [SceneObject]) -> [(index: Int, pose: MembranePose)]? {
        placesInside(on: dent.contact, of: balloon, draped: dent.draped, asked: asked, frame: frame, in: objects) { o in
            guard !dent.draped, dent.result.obstacles.count == asked.count, o < dent.result.shifts.count,
                  dent.result.obstacles[o].load != .zero else { return [.zero] }
            let along = simd_normalize(dent.result.obstacles[o].load) * dent.result.shifts[o]
            return [frame.rotation.act(OpenBalloon.objectDirection(along)) * balloon.lengthScale]
        }
    }

    /// The same for the wall `contact`, a drape or not: `tries` gives where, from where it was asked for, to try each
    /// asked prop in turn (scene frame, by its place in `asked`) before where it is now; `keepsClear`, a prop clear of
    /// the wall where it is now stays there. A place must also keep the prop inside the wall by the rigid step's test
    /// (BB-D48): one clear of a wall only by standing outside it (a wall drawn near empty, smaller than the box) would
    /// let the box fall away outside, with no frame crossing it (BX-50).
    private func placesInside(on contact: ImportedRigidContact, of balloon: OpenBalloon, draped: Bool, keepsClear: Bool = false,
                              asked: [PendingProp], frame: MembranePose, in objects: [SceneObject],
                              tries: (Int) -> [SIMD3<Double>]) -> [(index: Int, pose: MembranePose)]? {
        var places: [(index: Int, pose: MembranePose)] = []
        for (o, request) in asked.enumerated() where request.mode == .inside || request.mode == .wrapped {
            guard let p = objects.firstIndex(where: { $0.id == request.id }), !objects[p].fixed, objects[p].id != manipulatedID,
                  let shape = PropRigidDynamics.finitePlacementMesh(for: objects[p]) else { continue }
            let now = MembranePose(objects[p])
            let near = simd_distance(now.origin, request.pose.origin) <= 0.02
            func clear(_ pose: MembranePose) -> Bool {
                !contact.hasPlacementPenetration(with: shape, obstacleOrigin: frame.local(pose.origin),
                                                 obstacleRotation: frame.rotation.inverse * pose.rotation)
                    && PropRigidDynamics.isInside(objects[p], at: pose, wall: contact, of: balloon, frame: frame)
            }
            if (keepsClear || now != request.pose) && clear(now) { continue }
            if draped && !near { return nil }
            if near, let solved = tries(o).lazy.map({ MembranePose(origin: request.pose.origin + $0, rotation: now.rotation) })
                .first(where: clear) {
                places.append((p, solved))
                continue
            }
            guard clear(now) else { return nil }
        }
        return places
    }

    /// Running inflation of a balloon that props can meet (BB-D33). Its next gas is published only once the contact
    /// surface at it is built off the main actor, so the running contact, the drawn wall and a pause check (BX-23) all
    /// see the same wall; the time spent waiting goes into the next step, so the rate holds. Props never hold the gas
    /// (BX-49): a wall that reaches one dents against it from the next frame. Returns the gas to publish, if any.
    private func stepInflation(of object: SceneObject, _ balloon: OpenBalloon, interval: Double) -> Double? {
        guard let inflation = object.inflation else { return nil }
        let id = object.id
        var step = inflationSteps[id] ?? InflationStep()
        defer { inflationSteps[id] = step }
        let air = inflation.air, target = inflation.target
        // A step worked out toward an earlier target stands only while it still lies on the way to this one.
        if let pending = step.pending, pending == air || !Self.isBetween(pending, air, target) { step.pending = nil }
        guard air != target || step.pending != nil else {
            step.elapsed = 0
            return nil
        }
        step.elapsed = min(step.elapsed + interval, 8 * Double(Self.step))
        var published: Double?
        if let pending = step.pending {
            guard balloon.builtContactSurface(air: pending) != nil else {
                balloon.prepareContactSurface(air: pending)
                return nil
            }
            step.pending = nil
            published = pending
        }
        let from = published ?? air
        if from != target, let next = balloon.advance(air: from, toward: target, rate: inflation.rate, by: step.elapsed) {
            step.elapsed = 0
            if next.freeAir != from {
                step.pending = next.freeAir
                balloon.prepareContactSurface(air: next.freeAir)
            }
        }
        return published
    }

    /// Fixed props in physics whose box reaches an inflatable balloon's MAX box, with the shapes they are judged on.
    private func fixedProps(reaching balloon: SceneObject,
                            among objects: [SceneObject]) -> [(placement: RigidPlacement, shape: ImportedRigidContact)] {
        objects.compactMap { prop in
            guard prop.fixed, !prop.isBalloon, prop.participatesInPhysics,
                  let shape = PropRigidDynamics.finitePlacementMesh(for: prop) ?? Self.pressShape(for: prop)?.shape,
                  Self.reaches(shape, at: MembranePose(prop), inflatable: balloon) else { return nil }
            return (RigidPlacement(prop), shape)
        }
    }

    /// Whether a prop reaches the inflation envelope or the shown wall. A deep press can turn the wall outside MAX.
    private static func reaches(_ shape: ImportedRigidContact, at pose: MembranePose, inflatable balloon: SceneObject) -> Bool {
        guard let root = shape.nodes.first?.bounds else { return false }
        let frame = MembranePose(balloon)
        func overlaps(_ bounds: ImportedRigidContact.Bounds) -> Bool {
            bounds.overlaps(root, transformedBy: .init(position: frame.local(pose.origin),
                                                       orientation: frame.rotation.inverse * pose.rotation))
        }
        let half = balloon.size / 2 + 0.02
        if overlaps(.init(lower: -half, upper: half)) { return true }
        guard let air = balloon.inflation?.air, let dent = balloon.kind.roundOpenBalloon?.shown.dent,
              dent.air == air, let drawn = dent.contact.nodes.first?.bounds else { return false }
        return overlaps(.init(lower: drawn.lower - 0.02, upper: drawn.upper + 0.02))
    }

    #if BALLOONBOX_OFFSCREEN
    func importVRM(from url: URL) async throws {
        let avatar = try await VRMPhotoStage.prepareImport(from: url)
        try Task.checkCancellation()
        try placeImportedVRM(avatar)
    }
    #endif

    func placeImportedVRM(_ avatar: VRMAvatar) throws {
        selection = try vrm.installImportedAvatar(avatar, rightEdge: propRightEdge)
    }

    #if BALLOONBOX_OFFSCREEN
    func removeVRM() {
        guard let id = vrm.activeID else { return }
        removeObjectFromScene(id)
    }
    #endif

    func removableObjectName(_ id: UUID) -> String? {
        workspaceObject(id)?.name ?? unavailableResources.first(where: { $0.id == id })?.name ??
            vrm.unavailableAvatar(withID: id).map(SceneDocumentPanels.savedAvatarName)
    }

    #if BALLOONBOX_OFFSCREEN
    func removeObjectFromScene(_ id: UUID) {
        removeObjectsFromScene([id])
    }
    #endif

    func removeObjectsFromScene(_ ids: Set<UUID>) {
        let rows = workspaceRows
        let removed = rows.filter { ids.contains($0.id) }.map(\.id)
        guard !removed.isEmpty else { return }

        let retainedSelection = listSelectionIDs.subtracting(ids)
        let primaryIndex = (selection ?? unavailableSelection).flatMap { primary in
            ids.contains(primary) ? rows.firstIndex(where: { $0.id == primary }) : nil
        }
        let nextSelection = primaryIndex.flatMap { index -> UUID? in
            let later = rows.dropFirst(index + 1)
            let earlier = rows.prefix(index).reversed()
            func selectable(_ row: WorkspaceRow) -> Bool {
                if case .object = row { return !ids.contains(row.id) }
                return false
            }
            func selected(_ row: WorkspaceRow) -> Bool { retainedSelection.contains(row.id) && selectable(row) }
            return (later.first(where: selected) ?? earlier.first(where: selected) ??
                    later.first(where: selectable) ?? earlier.first(where: selectable))?.id
        }

        var invalidatesPlacement = false
        for id in removed {
            if removeSceneObjectStorage(id) { invalidatesPlacement = true }
        }

        if primaryIndex != nil {
            selection = nextSelection
            if !retainedSelection.isEmpty { listSelectionIDs = retainedSelection }
        } else {
            listSelectionIDs = retainedSelection
        }

        refreshMissingPhysicsResources()
        if paused && invalidatesPlacement { refreshPlacementPenetrations() }
    }

    private func refreshMissingPhysicsResources() {
        guard !unavailableResources.isEmpty,
              let document = try? assembleDocument(photography: nil, includingCheckpoint: true,
                                                   photoConfiguration: nil, panelLayout: nil),
              let checkpoint = document.checkpoint else { return }
        requiredPhysicsResources = Self.missingPhysicsResources(unavailableResources, in: checkpoint,
                                                               records: document.objects)
    }

    private func removeSceneObjectStorage(_ id: UUID) -> Bool {
        let missing = unavailableResources.firstIndex(where: { $0.id == id })
        let placed = objects.firstIndex(where: { $0.id == id })
        let isAvatar = vrm.contains(id)
        guard missing != nil || placed != nil || isAvatar else { return false }

        var invalidatesPlacement = false
        if isAvatar {
            vrm.remove(id)
        } else {
            if let placed {
                invalidateInflationRequests(involving: id)
                objects.remove(at: placed)
            }
            if let missing { unavailableResources.remove(at: missing) }
            documentOrder.removeAll { $0 == id }
            unavailableBodies.removeValue(forKey: id)
            unavailableOpenWalls.removeValue(forKey: id)
            openSurfaceForces.removeValue(forKey: id)
            unavailableImportedMembranes.removeValue(forKey: id)
            unavailableImportedDoublePresses.removeValue(forKey: id)
            unavailableImportedMembraneProps.remove(id)
            requiredPhysicsResources.remove(id)
            membraneSolids.removeValue(forKey: id)
            membranePlatformPoses.removeValue(forKey: id)

            let removedMembrane = membranes.removeValue(forKey: id) != nil
            let removedImportedMembrane = importedMembranes.removeValue(forKey: id) != nil
            importedDoublePresses.removeValue(forKey: id)
            discardImportedSurfaceForce(for: id)
            let removedSculpt = importedSurfaceSculpts.removeValue(forKey: id) != nil
            unavailableImportedSurfaceSculpts.removeValue(forKey: id)
            importedSurfaceAnchors.removeValue(forKey: id)
            discardRoundPadPreparations(involving: id)
            unresolvedRoundHeldPads = unresolvedRoundHeldPads.filter { $0.value.balloonID != id && $0.value.toolID != id }
            let released = roundPadSupports.filter { $0.value.toolID == id }.map(\.key)
            roundPadSupports.removeValue(forKey: id)
            for balloonID in released {
                roundPadSupports.removeValue(forKey: balloonID)
                refreshSurfaceAnchorAfterPoseEdit(on: balloonID)
            }
            unavailableImportedSurfaceAnchors.removeValue(forKey: id)
            importedSurfaceAnchorRevision = UUID()
            clearImportedSurfaceSculptPick(on: id)
            if removedSculpt { importedSurfaceSculptRevision = UUID() }
            setMembraneSnapshot(nil, for: id)
            importedMembraneSurfaces.removeValue(forKey: id)
            if removedMembrane && membranes.isEmpty {
                membraneSolids.removeAll()
                membranePlatformPoses.removeAll()
            }
            let detachedPress = detachRemovedPressTool(id)
            if removedMembrane || removedImportedMembrane || removedSculpt || detachedPress {
                membraneMembershipRevision = UUID()
                membraneGeometryRevision = UUID()
            }

            // Recheck affected pairs once when all requested objects are gone.
            invalidatesPlacement = placementPenetrationIDs.contains(id) || detachedPress
        }
        if unavailableSelection == id { unavailableSelection = nil }
        if manipulatedID == id { manipulatedID = nil }
        return invalidatesPlacement
    }

    private func detachRemovedPressTool(_ removed: UUID) -> Bool {
        func remainingPress(_ double: ImportedDoublePressMembrane.Checkpoint) -> ImportedLocalMembrane.Checkpoint {
            let remaining = double.presses.first(where: { $0.toolID != removed })?.checkpoint ?? .rest
            return remaining.withChamber(double.chamber)
        }

        let live = importedDoublePresses.filter { $0.value.toolIDs.contains(removed) }
        for (balloonID, press) in live {
            importedDoublePresses.removeValue(forKey: balloonID)
            if let balloon = workspaceObject(balloonID),
               let membrane = Self.restoreImportedMembrane(remainingPress(press.checkpoint), object: balloon) {
                importedMembranes[balloonID] = membrane
            }
            importedMembraneSurfaces[balloonID] = displayImportedSurface(on: balloonID)
        }
        let missing = unavailableImportedDoublePresses.filter { $0.value.presses.contains { $0.toolID == removed } }
        for (balloonID, press) in missing {
            unavailableImportedDoublePresses.removeValue(forKey: balloonID)
            if press.requiresAllSourceMeshes, let balloon = workspaceObject(balloonID),
               let membrane = Self.restoreImportedMembrane(remainingPress(press), object: balloon) {
                importedMembranes[balloonID] = membrane
            } else {
                unavailableImportedMembranes[balloonID] = remainingPress(press)
            }
        }
        return !live.isEmpty || !missing.isEmpty
    }

    private func schedulePlacementValidation(roundAnchors: Set<UUID> = []) {
        if !paused { pendingRoundAnchorPlacement.formUnion(roundAnchors) }
        guard (paused || !pendingRoundAnchorPlacement.isEmpty), !placementValidationScheduled else { return }
        placementValidationScheduled = true
        // A paused drag publishes a pose per pointer event. Judge the latest pose at a bounded
        // rate while it lasts; releasing the drag judges the released pose at once (endManipulation).
        var wait = Duration.zero
        if paused, manipulatedID != nil, let last = lastPausedPlacementValidation {
            wait = Self.manipulationValidationInterval - (ContinuousClock.now - last)
        }
        placementValidationDeferred = wait > .zero
        Task { @MainActor [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            self?.runScheduledPlacementValidation()
        }
    }

    /// shortcut: 10 Hz keeps the drag highlight current without a narrow phase on every pointer
    /// event; the release and the resume gate still judge the exact final pose.
    private static let manipulationValidationInterval: Duration = .milliseconds(100)
    @ObservationIgnored private var placementValidationDeferred = false
    @ObservationIgnored private var lastPausedPlacementValidation: ContinuousClock.Instant?

    private func runScheduledPlacementValidation() {
        // A flush at drag release may already have run this request.
        guard placementValidationScheduled else { return }
        placementValidationScheduled = false
        placementValidationDeferred = false
        if paused {
            lastPausedPlacementValidation = .now
            pendingRoundAnchorPlacement.removeAll()
            refreshPlacementPenetrations()
            // A pad put back exactly where its running press left it is judged like that press.
            if settleRestoredRoundPadCrossings() { refreshPlacementPenetrations() }
        } else {
            validateRunningRoundAnchorPlacement()
        }
    }

    private var activeRoundAnchorIDs: Set<UUID> {
        Set(importedSurfaceAnchors.compactMap { id, anchors in
            anchors.contains { $0.checkpoint.isEnabled && $0.checkpoint.geometry.isRoundNormalAsset } ? id : nil
        })
    }

    private func validateRunningRoundAnchorPlacement() {
        guard !pendingRoundAnchorPlacement.isEmpty else { return }
        var candidates = pendingRoundAnchorPlacement
        pendingRoundAnchorPlacement.removeAll()
        // A pad move that waits for its refinement is not judged yet. It is judged
        // once the refinement arrives (and solves the current pose), fails or times out.
        for id in candidates where deferredRoundPadChecks.contains(id) {
            if roundRefinementPending(on: id) {
                pendingRoundAnchorPlacement.insert(id)
                candidates.remove(id)
            } else {
                finishDeferredRoundPadCheck(on: id)
            }
        }
        guard !candidates.isEmpty else { return }
        // Check the edited shell before another step. A touching pad alone
        // does not satisfy the same narrow-phase crossing predicate.
        refreshPlacementPenetrations(for: candidates)
        if !placementPenetrationIDs.isEmpty { isPaused = true }
    }

    private func refreshPlacementPenetrations(for balloons: Set<UUID>? = nil) {
        // Objects out of physics (BX-38) never count as penetrating or as obstacles.
        let physical = objects.filter(\.participatesInPhysics)
        let previousRoundPlacements = runningRoundPlacements
        runningRoundPlacements.removeAll()
        let showsForce = importedSurfaceForces.keys.contains { importedMembraneSurfaces[$0] != nil }
        let checksRigidProps = physical.contains { !$0.fixed && !$0.isBalloon && $0.supportsFixing }
        let showsAnchor = importedSurfaceAnchors.keys.contains { id in
            hasEnabledSurfaceAnchor(on: id) && canSolveSurfaceAnchor(on: id)
        }
        // A built-in balloon with a live shell is judged on its real triangles, like an imported balloon.
        let shellBalloons = Set(physical.filter { object in
            object.kind == .balloon && membranes[object.id] == nil &&
                (importedMembranes[object.id] != nil || importedSurfaceForces[object.id] != nil ||
                 hasEnabledSurfaceAnchor(on: object.id))
        }.map(\.id))
        // An inflatable balloon's drawn wall at its gas is judged like an imported shell (BB-D33).
        let checksImportedBalloons = physical.contains { $0.importedAsBalloon || $0.kind.roundOpenBalloon != nil } ||
            !shellBalloons.isEmpty
        let previewBalloons = balloons == nil ? physical.filter {
            $0.kind == .balloon && membranes[$0.id] == nil && !shellBalloons.contains($0.id)
        } : []
        let previewIDs = Set(previewBalloons.map(\.id))
        if balloons == nil && importedMembranes.isEmpty && importedDoublePresses.isEmpty && !showsForce && !showsAnchor {
            // A newly linked mesh has a new model identity even at the same pose.
            let inputs = physical.compactMap { object -> PlacementValidationInput? in
                let importedCollider: Bool
                if case .imported(let model) = object.kind {
                    importedCollider = model.rigidContact != nil
                } else {
                    importedCollider = false
                }
                guard importedCollider || previewIDs.contains(object.id) || object.kind.roundOpenBalloon != nil ||
                        (checksImportedBalloons && (object.kind == .box || object.kind == .sphere)) ||
                        (checksRigidProps && !object.isBalloon && object.supportsFixing)
                else { return nil }
                return PlacementValidationInput(placement: RigidPlacement(object),
                    shownWallRevision: object.kind.roundOpenBalloon?.shown.revision)
            }
            guard inputs != validatedRigidPlacement else { return }
            validatedRigidPlacement = inputs
        } else {
            validatedRigidPlacement = nil
        }
        // Preset sphere and box press balloon shells with finite triangles, so they are judged on them too.
        let props: [(placement: RigidPlacement, shape: ImportedRigidContact, isPreset: Bool)] =
            checksImportedBalloons || !previewBalloons.isEmpty ? physical.compactMap { object in
                let isPreset = object.kind == .box || object.kind == .sphere
                guard !object.isBalloon, checksImportedBalloons || !isPreset,
                      let shape = PropRigidDynamics.finitePlacementMesh(for: object) ?? Self.pressShape(for: object)?.shape
                else { return nil }
                return (RigidPlacement(object), shape, isPreset)
            } : []
        var affected = checksRigidProps ? PropRigidDynamics.propPenetrations(in: physical) : []
        for balloon in previewBalloons {
            for prop in props where !prop.isPreset {
                let center = prop.placement.pose.local(MembranePoint(balloon.position))
                if prop.shape.hasPlacementPenetration(at: center, sphereRadius: Double(balloon.collisionRadius)) {
                    affected.insert(balloon.id)
                    affected.insert(prop.placement.objectID)
                }
            }
        }
        if checksImportedBalloons && !props.isEmpty {
            for balloon in physical where (balloon.importedAsBalloon || shellBalloons.contains(balloon.id) ||
                                           balloon.kind.roundOpenBalloon != nil) &&
                (balloons?.contains(balloon.id) ?? true) {
                let shell: ImportedRigidContact
                if case .imported(let model) = balloon.kind, let index = model.rigidContact {
                    shell = index
                } else if balloon.kind == .balloon, let surface = Self.balloonShell(for: balloon)?.surface {
                    shell = surface.index
                } else if let open = balloon.kind.roundOpenBalloon, let air = balloon.inflation?.air,
                          props.contains(where: { Self.reaches($0.shape, at: $0.placement.pose, inflatable: balloon) }),
                          let surface = open.contactSurface(air: air), !surface.isEmpty {
                    shell = surface
                } else {
                    continue
                }
                let display = importedMembraneSurfaces[balloon.id]
                let basePositions = importedDoublePresses[balloon.id]?.collisionPositions ??
                    importedMembranes[balloon.id]?.collisionPositions ?? [:]
                let placement = RigidPlacement(balloon)
                let frame = placement.pose
                var positions = basePositions
                var appliesDisplay = false
                if let displayed = display {
                    let hasForce = importedSurfaceForces[balloon.id] != nil
                    let combinesOpenPressure = importedDoublePresses[balloon.id] == nil &&
                        importedMembranes[balloon.id]?.surface.map { displayed.edits.count > $0.edits.count } == true
                    // Check the whole frozen display, even if a paused tool was just
                    // moved into a previously clear force or sculpt area.
                    if balloons != nil || hasForce || combinesOpenPressure ||
                        (hasEnabledSurfaceAnchor(on: balloon.id) && canSolveSurfaceAnchor(on: balloon.id)) {
                        appliesDisplay = true
                        for edit in displayed.edits { positions[edit.index] = edit.position }
                    }
                }
                let shownWallRevision = balloon.kind.roundOpenBalloon?.shown.revision
                var tested = RunningRoundPlacement(shell: placement, basePositions: basePositions, display: display,
                                                   appliesDisplay: appliesDisplay,
                                                   shownWallRevision: shownWallRevision)
                // Dragging one object, paused or running, can leave other tools in expensive
                // steady contact. A model, pose or deformation change makes the old pair result inapplicable.
                let previousProps: [UUID: (placement: RigidPlacement, penetrates: Bool)]
                if let previous = previousRoundPlacements[balloon.id], previous.shell == placement,
                   previous.basePositions == basePositions, previous.display == display,
                   previous.appliesDisplay == appliesDisplay,
                   previous.shownWallRevision == shownWallRevision {
                    previousProps = previous.props
                    tested.deformation = previous.deformation
                } else {
                    previousProps = [:]
                }
                let refinement = display?.roundPad
                let displayedIndex = refinement?.basis.collision ?? shell
                let displayedPositions = refinement?.positions ?? positions
                // A generic sheet press sinks deep into the shell. Judge it on bounds refit around
                // the moved faces, built once for every prop; other shells keep their padded query.
                let refits = refinement == nil && importedMembranes[balloon.id]?.conforms == true &&
                    !displayedPositions.isEmpty
                // The presses that keep the pose a running press reached: a conforming press (BB-D23) and
                // the Donut's single patch (BB-D24), which only moves vertices and face centres clear of a
                // tool, so a curved or long tool still crosses its triangles while it presses.
                let keepsRunningPose = refinement == nil && importedDoublePresses[balloon.id] == nil &&
                    (refits || importedMembranes[balloon.id]?.conforms == false)
                // The pair stays unknown only while the pad stands where its running press left it.
                let unknownTool = deferredRoundPadChecks.contains(balloon.id) && roundRefinementPending(on: balloon.id) &&
                    roundPadSupports[balloon.id].map({ $0.reachedWhileRunning(workspaceObject($0.toolID).map(MembranePose.init)) }) != false
                    ? roundPadPreparations[balloon.id]?.key.toolID : nil
                for prop in props {
                    let id = prop.placement.objectID
                    if id == unknownTool { continue }
                    let penetrates: Bool
                    if let previous = previousProps[id], previous.placement == prop.placement {
                        penetrates = previous.penetrates
                    } else if keepsRunningPose, importedMembranes[balloon.id]?.pressFollows(id,
                                  origin: frame.local(prop.placement.pose.origin),
                                  rotation: frame.rotation.inverse * prop.placement.pose.rotation) == true {
                        // A prop still where the running press last followed it is that press, not a paused
                        // placement (BX-23, BB-D12): it settles once physics resumes, as it would have running.
                        // Pause, undo, redo, jumps and reopening judge it alike; moving it while paused does not.
                        penetrates = false
                    } else if refits {
                        let pose = prop.placement.pose
                        let deformation = tested.deformation ?? displayedIndex.deformation(movedTo: displayedPositions)
                        tested.deformation = deformation
                        penetrates = displayedIndex.hasPlacementPenetration(with: prop.shape,
                            obstacleOrigin: frame.local(pose.origin), obstacleRotation: frame.rotation.inverse * pose.rotation,
                            deformation: deformation)
                    } else {
                        let pose = prop.placement.pose
                        penetrates = displayedIndex.hasPlacementPenetration(with: prop.shape,
                            obstacleOrigin: frame.local(pose.origin), obstacleRotation: frame.rotation.inverse * pose.rotation,
                            positions: displayedPositions)
                    }
                    tested.props[id] = (prop.placement, penetrates)
                    if penetrates {
                        affected.insert(balloon.id)
                        affected.insert(id)
                    }
                }
                runningRoundPlacements[balloon.id] = tested
            }
        }
        if placementPenetrationIDs != affected { placementPenetrationIDs = affected }
    }

    /// Call after all poses and restored membrane geometry are in the scene.
    @discardableResult
    func revalidatePlacementAfterHistoryRestore() -> Set<UUID> {
        refreshPlacementPenetrations()
        if settleRestoredRoundPadCrossings() { refreshPlacementPenetrations() }
        if !placementPenetrationIDs.isEmpty, !paused {
            // Freeze the restored state without clearing its saved step remainder.
            paused = true
            simulationClockRevision = UUID()
            vrm.setPaused(true)
        }
        return placementPenetrationIDs
    }

    /// A restored or reopened pad pose keeps the surface drawn when it was recorded. When a
    /// running press of that pad left the coarse projection drawn, judge the crossing as the
    /// running drag would: a ready refinement solves the pose now; a preparing one leaves the
    /// pair unknown until it arrives, fails or reaches the wait cap.
    /// The pad must still stand where its running press left it: a pad moved or turned while paused
    /// is a paused placement and stays judged as one (BX-23), saved or not.
    /// shortcut: only a recorded coarse press qualifies, so a first running event that already
    /// passed the coarse projection (no press recorded) is still judged coarse on restore; record
    /// the unknown pairs in the history state and the checkpoint if that case shows up in use.
    private func settleRestoredRoundPadCrossings() -> Bool {
        var changed = false
        for (id, item) in roundPadPreparations where !deferredRoundPadChecks.contains(id) &&
            roundPadSupports[id].map({ $0.toolID == item.key.toolID && $0.refined == nil &&
                $0.reachedWhileRunning(workspaceObject(item.key.toolID).map(MembranePose.init)) }) == true &&
            runningRoundPlacements[id]?.props[item.key.toolID]?.penetrates == true {
            if item.basis != nil {
                deferredRoundPadChecks.insert(id)
                finishDeferredRoundPadCheck(on: id)
                changed = true
            } else if roundRefinementPending(on: id) {
                deferredRoundPadChecks.insert(id)
                // Running physics checks the pair again each step, so the wait cap still applies.
                pendingRoundAnchorPlacement.insert(id)
                changed = true
            }
        }
        return changed
    }

    func setViewCamera(_ camera: WorkspaceCamera) {
        guard editorCamera != camera else { return }
        editorCamera = camera
        viewCameraRevision = UUID()
    }

    func restoreViewCamera(_ camera: WorkspaceCamera, selectedViewID: String?) {
        setViewCamera(camera)
        selectedCameraViewID = selectedViewID
    }

    func canSaveCameraView(named input: String) -> Bool {
        guard let name = SceneDocument.CameraView.validName(input) else { return false }
        return !cameraViews.contains { $0.name == name }
    }

    @discardableResult
    func saveCameraView(named input: String) -> Bool {
        guard let name = SceneDocument.CameraView.validName(input), canSaveCameraView(named: name) else { return false }
        return edit("保存取景") {
            let view = SceneDocument.CameraView(name: name, camera: editorCamera)
            guard view.isValid else { return false }
            cameraViews.append(view)
            return true
        } == true
    }

    @discardableResult
    func applyCameraView(id: String) -> Bool {
        guard selectedCameraViewID != id, let view = cameraViews.first(where: { $0.id == id }) else { return false }
        return edit(WorkspaceCameraAction.recallView.rawValue) {
            setViewCamera(view.value)
            selectedCameraViewID = id
            return true
        } == true
    }

    @discardableResult
    func updateCameraView(id: String) -> Bool {
        guard let index = cameraViews.firstIndex(where: { $0.id == id }) else { return false }
        return edit("更新取景") {
            let view = SceneDocument.CameraView(id: id, name: cameraViews[index].name, camera: editorCamera)
            guard view.isValid, view != cameraViews[index] else { return false }
            cameraViews[index] = view
            return true
        } == true
    }

    func canRenameCameraView(id: String, to input: String) -> Bool {
        cameraViews.contains { $0.id == id } && canSaveCameraView(named: input)
    }

    @discardableResult
    func renameCameraView(id: String, to input: String) -> Bool {
        guard let name = SceneDocument.CameraView.validName(input), canSaveCameraView(named: name),
              let index = cameraViews.firstIndex(where: { $0.id == id }) else { return false }
        return edit("重命名取景") {
            cameraViews[index] = SceneDocument.CameraView(id: id, name: name, camera: cameraViews[index].value)
        } != nil
    }

    @discardableResult
    func removeCameraView(id: String) -> Bool {
        guard let index = cameraViews.firstIndex(where: { $0.id == id }) else { return false }
        return edit("删除取景") {
            cameraViews.remove(at: index)
            if selectedCameraViewID == id { selectedCameraViewID = nil }
            return true
        } == true
    }

    func applyViewFocalLength(_ focal: Double?) {
        guard focal.map(WorkspaceCamera.isValidEquivalentFocalLength) != false,
              editorCamera.equivalentFocalLengthMM != focal else { return }
        var next = editorCamera
        next.equivalentFocalLengthMM = focal
        applyViewCamera(next, action: .fieldOfView)
    }

    func applyViewCamera(_ camera: WorkspaceCamera, action: WorkspaceCameraAction) {
        guard editorCamera != camera else { return }
        edit(action.rawValue) { setViewCamera(camera) }
    }

    func setPosition(_ position: SIMD3<Float>, for id: UUID) {
        guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { return }
        if vrm.contains(id) {
            vrm.setPosition(position, for: id)
            return
        }
        guard let index = objects.firstIndex(where: { $0.id == id }) else { return }
        let previous = objects[index]
        var moved = previous
        moved.position = position
        moved.velocity = .zero
        moved.angularVelocity = .zero
        // A drag event that projects to the same pose has nothing to publish or validate.
        guard moved != previous else { return }
        let changedSupports = prepareRoundPadTranslation(from: previous, to: moved, at: index)
        if moved.isBalloon, moved.position != previous.position {
            roundPadSupports.removeValue(forKey: id)
            unresolvedRoundHeldPads.removeValue(forKey: id)
        }
        if moved != previous {
            movePhotographyAnchors(from: previous, to: moved)
            objects[index] = moved
        }
        if manipulatedID == id { discardInflatableSupport(for: id) }
        else { invalidateInflationRequests(involving: id) }
        rememberEditedPlatform(moved)
        if membranes[id] != nil { membraneGeometryRevision = UUID() }
        refreshSurfaceAnchorAfterPoseEdit(on: id)
        for balloonID in changedSupports { refreshSurfaceAnchorAfterPoseEdit(on: balloonID) }
        if !paused, !moved.isBalloon, moved.position != previous.position, changedSupports.isEmpty {
            releaseClearRoundPadSupports(toolID: id)
        }
    }

    /// The existing viewport starts manipulation before a drag. Plain coordinate
    /// edits and all paused placement still use the ordinary penetration gate.
    /// A pad or Round out of physics (BX-38) neither presses nor is pressed.
    private func prepareRoundPadTranslation(from previous: SceneObject, to moved: SceneObject,
                                            at toolIndex: Int) -> [UUID] {
        guard !paused, manipulatedID == previous.id, moved.position != previous.position,
              previous.fixed, !previous.isBalloon, previous.participatesInPhysics, case .imported(let tool) = previous.kind,
              tool.sceneResource?.sha256 == RoundPadRefinement.widePadSHA256,
              let padMesh = tool.rigidContact else { return [] }
        let candidates = activeRoundAnchorIDs
        guard !candidates.isEmpty else { return [] }
        var placements = objects
        placements[toolIndex] = moved
        let oldPad = MembranePose(previous)
        let newPad = MembranePose(moved)
        var changed: [UUID] = []
        for round in objects where round.fixed && round.participatesInPhysics && candidates.contains(round.id) {
            guard canSolveSurfaceAnchor(on: round.id), let anchor = soleSurfaceAnchor(on: round.id),
                  case .imported(let model) = round.kind, let shell = model.rigidContact else { continue }
            let held = roundPadSupports[round.id]
            guard held == nil || held?.toolID == previous.id else { continue }
            if held != nil { roundPadSupports[round.id]?.runningToolPose = newPad }
            let frame = MembranePose(round)
            let orientation = frame.rotation.inverse * newPad.rotation
            let motion = frame.rotation.inverse.act(newPad.origin - oldPad.origin)
            let localOrigin = frame.local(newPad.origin)
            let padGeometry = ImportedDoublePressMembrane.ToolContact.Geometry(mesh: padMesh,
                origin: localOrigin, orientation: orientation)
            guard let pad = ImportedFinitePadContact(padGeometry),
                  let face = pad.wideFace(alignedWith: held?.inward ?? motion) else { continue }
            let inward = pad.normal(onFace: face)
            let coordinate = max(simd_reduce_max(simd_abs(previous.position)),
                                 simd_reduce_max(simd_abs(moved.position)))
            let rounding = 8 * Double(coordinate.ulp)
            guard simd_length(motion - simd_dot(motion, inward) * inward) <= rounding else { continue }

            let rendered = importedMembraneSurfaces[round.id]
            let drawnIndex = rendered?.roundPad?.basis.collision ?? shell
            let drawnPositions = rendered?.roundPad?.positions ??
                Dictionary((rendered?.edits ?? []).map { ($0.index, $0.position) }, uniquingKeysWith: { _, last in last })
            // The previous event's running check already judged this exact pad pose
            // against this drawn surface; reuse it when every input still matches.
            let judged = runningRoundPlacements[round.id].flatMap { checked -> Bool? in
                guard checked.shell == RigidPlacement(round), checked.display == rendered, checked.appliesDisplay,
                      checked.basePositions.isEmpty, previous.rotationDegrees == moved.rotationDegrees,
                      let pair = checked.props[previous.id], pair.placement == RigidPlacement(previous) else { return nil }
                return pair.penetrates
            }
            guard !(judged ?? drawnIndex.hasPlacementPenetration(with: padMesh, obstacleOrigin: frame.local(oldPad.origin),
                                                                  obstacleRotation: orientation, positions: drawnPositions))
            else { continue }
            let target = frame.local(anchor.checkpoint.worldTargetMetres)
            let base = anchor.surface(over: unanchoredImportedSurface(on: round.id, at: placements), localTarget: target)
            let prepared = roundPadPreparations[round.id]
            let ready = prepared.flatMap { item in
                item.key.toolID == moved.id && item.key.toolModel == tool.id && item.key.balloonModel == model.id
                    ? item.basis : nil
            }
            let cached = ready ?? held?.refined?.basis
            if simd_length_squared(orientation.imag) <= Double.ulpOfOne,
               let cached, cached.target == target, cached.matches(origin: localOrigin, inward: inward) {
                switch solveRoundPad(cached, on: round.id, shell: shell, toolID: moved.id, padPose: newPad, pad: pad,
                                     inward: inward, localOrigin: localOrigin, base: base) {
                case .cleared(let removed):
                    if removed { changed.append(round.id) }
                    continue
                case .pressed:
                    changed.append(round.id)
                    continue
                case .unsolved:
                    break
                }
            }
            // The coarse projection stands in until the refinement is ready; its
            // shortcomings are not crossings, so the pad pair waits to be judged.
            if roundRefinementPending(on: round.id) { deferredRoundPadChecks.insert(round.id) }
            switch anchor.projectRoundPad(index: shell, over: base, localTarget: target, pad: pad, inward: inward) {
            case .clear:
                if roundPadSupports.removeValue(forKey: round.id) != nil { changed.append(round.id) }
            case .compressed(let surface, _):
                let previous = Dictionary((base?.edits ?? []).map { ($0.index, $0) }, uniquingKeysWith: { _, last in last })
                let correction = surface.edits.filter { $0 != previous[$0.index] }
                roundPadSupports[round.id] = .init(toolID: moved.id, solvedToolPose: newPad, inward: inward,
                                                  edits: correction, amplitude: surface.amplitude, refined: nil,
                                                  coarseBase: base?.edits ?? [], runningToolPose: newPad)
                changed.append(round.id)
            case .pinInsidePad, .unresolved:
                break
            }
        }
        return changed
    }

    /// Build the source topology as soon as an anchored Round and the original
    /// pad are placed near the same footprint. Normal drag frames consume only
    /// a ready snapshot and keep the existing solver while one is preparing.
    /// Returns the Rounds this pad is placed against, whether their preparation is kept or started.
    @discardableResult
    private func prepareRoundPadRefinement(for tool: SceneObject, only balloonID: UUID? = nil) -> Set<UUID> {
        guard tool.fixed, !tool.isBalloon, tool.participatesInPhysics, case .imported(let padModel) = tool.kind,
              padModel.sceneResource?.sha256 == RoundPadRefinement.widePadSHA256,
              let bounds = padModel.rigidContact?.nodes.first?.bounds else { return [] }
        var placed: Set<UUID> = []
        let pose = MembranePose(tool)
        for ball in objects where ball.fixed && ball.participatesInPhysics && (balloonID == nil || ball.id == balloonID) {
            guard let anchor = soleSurfaceAnchor(on: ball.id), anchor.checkpoint.isEnabled,
                  canSolveSurfaceAnchor(on: ball.id), case .imported(let model) = ball.kind,
                  model.isExactRoundNormalCarrier else { continue }
            let frame = MembranePose(ball)
            let orientation = frame.rotation.inverse * pose.rotation
            guard simd_length_squared(orientation.imag) <= Double.ulpOfOne else { continue }
            let local = frame.local(pose.origin)
            let target = frame.local(anchor.checkpoint.worldTargetMetres)
            let footprint = SIMD2(local.x, local.y)
            let gap = simd_reduce_max(simd_abs(SIMD2(target.x, target.y) - footprint) -
                                      SIMD2(Double(bounds.upper.x), Double(bounds.upper.y)))
            guard let span = ImportedSurfaceForce.Footprint.roundPreview.halfSpan, gap > 0,
                  gap <= simd_reduce_max(span) else { continue }
            let key = RoundPadPreparationKey(toolID: tool.id, balloonModel: model.id, toolModel: padModel.id,
                center: footprint, side: local.z >= 0 ? 1 : -1, anchor: anchor.checkpoint, target: target)
            if roundPadPreparations[ball.id]?.key == key {
                placed.insert(ball.id)
                continue
            }
            guard let part = model.photoParts().parts.first, let roles = part.roundNormalHRoles else { continue }
            let mesh = part.mesh
            let original = anchor.surface(over: unanchoredImportedSurface(on: ball.id), localTarget: target)
            let owner = ball.id
            if roundPadPreparations[owner]?.basis != nil { roundPadPreparationRevision = UUID() }
            roundPadPreparations[owner]?.work?.cancel()
            let request = UUID()
            let work = Task.detached(priority: .utility) { [weak self] in
                let basis = RoundPadRefinement.prepare(sourceMesh: mesh, surface: original, pin: key.anchor.source,
                    target: target, center: SIMD3(key.center.x, key.center.y, 0), padBounds: bounds, side: key.side,
                    originalRoles: roles)
                guard !Task.isCancelled else { return }
                await self?.publishRoundPadPreparation(basis, for: owner, request: request)
            }
            roundPadPreparations[owner] = .init(id: request, key: key, started: .now, basis: nil, work: work)
            placed.insert(owner)
        }
        return placed
    }

    private func publishRoundPadPreparation(_ basis: RoundPadRefinement.Basis?, for id: UUID, request: UUID) {
        guard var item = roundPadPreparations[id], item.id == request else { return }
        item.basis = basis
        item.work = nil
        roundPadPreparations[id] = item
        if basis != nil { roundPadPreparationRevision = UUID() }
        guard deferredRoundPadChecks.contains(id) else { return }
        if paused {
            // Complete the move made while running, then judge it like any paused placement.
            finishDeferredRoundPadCheck(on: id)
            schedulePlacementValidation()
        } else {
            schedulePlacementValidation(roundAnchors: [id])
        }
    }

    private func discardRoundPadPreparations(involving objectID: UUID? = nil) {
        for (id, item) in roundPadPreparations where objectID == nil || id == objectID || item.key.toolID == objectID {
            if item.basis != nil { roundPadPreparationRevision = UUID() }
            item.work?.cancel()
            roundPadPreparations.removeValue(forKey: id)
            // Without a refinement coming, judge the pad pair with the coarse surface.
            if deferredRoundPadChecks.remove(id) != nil { schedulePlacementValidation(roundAnchors: [id]) }
        }
    }

    /// Paused placement leaves the existing membrane snapshot frozen. On
    /// resume, or after moving a tool outside a normal drag, drop its former
    /// contact only when the uncompressed anchored surface is actually clear.
    /// BX-38: a pad out of physics no longer holds its press; a Round out of physics keeps its shape.
    private func releaseClearRoundPadSupports(toolID: UUID?) {
        for (id, support) in roundPadSupports where toolID == nil || support.toolID == toolID {
            guard let round = workspaceObject(id), round.participatesInPhysics, case .imported(let balloon) = round.kind,
                  let shell = balloon.rigidContact, let anchor = soleSurfaceAnchor(on: id),
                  canSolveSurfaceAnchor(on: id) else { continue }
            let frame = MembranePose(round)
            if let tool = workspaceObject(support.toolID), tool.participatesInPhysics, case .imported(let model) = tool.kind,
               let pad = model.rigidContact {
                let pose = MembranePose(tool)
                let pinned = anchor.surface(over: unanchoredImportedSurface(on: id),
                                            localTarget: frame.local(anchor.checkpoint.worldTargetMetres))
                let edits = Dictionary((pinned?.edits ?? []).map { ($0.index, $0.position) },
                                       uniquingKeysWith: { _, last in last })
                if shell.hasPlacementPenetration(with: pad, obstacleOrigin: frame.local(pose.origin),
                                                 obstacleRotation: frame.rotation.inverse * pose.rotation,
                                                 positions: edits) { continue }
            }
            roundPadSupports.removeValue(forKey: id)
            refreshSurfaceAnchorAfterPoseEdit(on: id)
        }
    }

    func setRotation(_ rotationDegrees: SIMD3<Float>, for id: UUID) {
        guard rotationDegrees.x.isFinite, rotationDegrees.y.isFinite, rotationDegrees.z.isFinite else { return }
        if vrm.contains(id) {
            vrm.setRotation(rotationDegrees, for: id)
            return
        }
        guard let index = objects.firstIndex(where: { $0.id == id }) else { return }
        var object = objects[index]
        // Any user rotation is placement, like setPosition: it also ends the body's motion.
        let stopsMotion = manipulatedID == id || object.rotationDegrees != rotationDegrees
        let hasMomentum = object.velocity != .zero || object.angularVelocity != .zero
        if object.rotationDegrees != rotationDegrees || (stopsMotion && hasMomentum) {
            if object.isBalloon, object.rotationDegrees != rotationDegrees {
                roundPadSupports.removeValue(forKey: id)
                unresolvedRoundHeldPads.removeValue(forKey: id)
            }
            object.rotationDegrees = rotationDegrees
            if stopsMotion {
                object.velocity = .zero
                object.angularVelocity = .zero
            }
            movePhotographyAnchors(from: objects[index], to: object)
            objects[index] = object
            if manipulatedID == id { discardInflatableSupport(for: id) }
            else { invalidateInflationRequests(involving: id) }
        }
        rememberEditedPlatform(object)
        if membranes[id] != nil { membraneGeometryRevision = UUID() }
        refreshSurfaceAnchorAfterPoseEdit(on: id)
        if !paused, !objects[index].isBalloon { releaseClearRoundPadSupports(toolID: id) }
    }

    /// Move along the rotation ring's signed world-axis arc, keeping the current centre.
    @discardableResult
    func rotateAroundFixedCenter(axis: SIMD3<Double>, radians: Double, for id: UUID) -> Double {
        let axisScale = simd_reduce_max(simd_abs(axis))
        guard axis.x.isFinite, axis.y.isFinite, axis.z.isFinite, axisScale > 0,
              radians.isFinite, radians != 0, let object = workspaceObject(id) else { return 0 }

        let unitAxis = simd_normalize(axis / axisScale)
        let start = MembranePose(object)
        var firstContact: Double?
        // Objects out of physics (BX-38) neither stop a running turn nor are stopped by one.
        if !isPaused, object.participatesInPhysics, case .imported(let model) = object.kind, let moving = model.rigidContact {
            for obstacle in objects where obstacle.id != id && obstacle.isBalloon != object.isBalloon &&
                obstacle.participatesInPhysics {
                guard case .imported(let obstacleModel) = obstacle.kind,
                      let stationary = obstacleModel.rigidContact else { continue }

                let balloonID = object.isBalloon ? id : obstacle.id
                guard importedMembranes[balloonID] == nil else { continue }
                let frame = MembranePose(obstacle)
                let pivot = frame.local(start.origin)
                let inverse = frame.rotation.inverse
                let orientation = inverse * start.rotation
                if let fraction = Self.rigidMotionLimit(moving: moving, stationary: stationary,
                                                          pivot: pivot, orientation: orientation,
                                                          axis: inverse.act(unitAxis), radians: radians) {
                    firstContact = min(firstContact ?? fraction, fraction)
                    if firstContact == 0 { return 0 }
                }
            }
        }

        var accepted = radians
        if let firstContact {
            let hitAngle = abs(radians * firstContact)
            // Leave room for the scene's Float Euler storage and its quaternion round trip.
            accepted = copysign(max(0, hitAngle - Self.rotationStorageMargin(hitAngle)), radians)
        }
        guard accepted != 0 else { return 0 }
        let rotation = simd_quatd(angle: accepted, axis: unitAxis) * start.rotation
        setRotation(Self.rotationDegrees(for: rotation), for: id)
        return accepted
    }

    /// Advance one straight centre path and one signed world-axis turn by
    /// the same fraction, then publish the accepted pose together.
    @discardableResult
    func transformRigidly(translation: SIMD3<Double>, axis: SIMD3<Double>, radians: Double, for id: UUID) -> Double {
        guard translation.indices.allSatisfy({ translation[$0].isFinite }), radians.isFinite,
              let object = workspaceObject(id) else { return 0 }
        if translation == .zero {
            guard radians != 0 else { return 1 }
            return rotateAroundFixedCenter(axis: axis, radians: radians, for: id) / radians
        }

        let start = MembranePose(object)
        let destination = start.origin + translation
        guard destination.indices.allSatisfy({ Float(destination[$0]).isFinite }) else { return 0 }
        if radians == 0 {
            setPosition(SIMD3<Float>(destination), for: id)
            return 1
        }
        let axisScale = simd_reduce_max(simd_abs(axis))
        guard axis.indices.allSatisfy({ axis[$0].isFinite }), axisScale > 0 else { return 0 }
        let unitAxis = simd_normalize(axis / axisScale)

        let radius = simd_length(SIMD3<Double>(object.size)) * 0.5
        let extent = simd_length(translation) + radius * abs(radians)
        let storageError = Self.rotationStorageMargin(0) *
            (max(simd_length(start.origin), simd_length(destination)) + radius)
        let storageFraction = storageError / extent

        var firstContact: Double?
        var indexedObstacles: [(mesh: ImportedRigidContact, frame: MembranePose)] = []
        var movingMesh: ImportedRigidContact?
        if !isPaused, object.participatesInPhysics, case .imported(let model) = object.kind, let moving = model.rigidContact {
            movingMesh = moving
            for obstacle in objects where obstacle.id != id && obstacle.isBalloon != object.isBalloon &&
                obstacle.participatesInPhysics {
                let balloonID = object.isBalloon ? id : obstacle.id
                guard importedMembranes[balloonID] == nil, case .imported(let model) = obstacle.kind,
                      let stationary = model.rigidContact else { continue }
                let frame = MembranePose(obstacle)
                let inverse = frame.rotation.inverse
                let origin = frame.local(start.origin)
                let orientation = inverse * start.rotation
                indexedObstacles.append((stationary, frame))
                if let fraction = Self.rigidMotionLimit(moving: moving, stationary: stationary,
                                                        pivot: origin, orientation: orientation,
                                                        axis: inverse.act(unitAxis), radians: radians,
                                                        translation: inverse.act(translation),
                                                        storageFraction: storageFraction) {
                    if fraction == 0 { return 0 }
                    firstContact = min(firstContact ?? fraction, fraction)
                }
            }
        }

        func candidate(_ fraction: Double) -> SceneObject {
            var moved = object
            moved.position = SIMD3<Float>(start.origin + fraction * translation)
            let rotation = simd_quatd(angle: fraction * radians, axis: unitAxis) * start.rotation
            moved.rotationDegrees = Self.rotationDegrees(for: rotation)
            moved.velocity = .zero
            moved.angularVelocity = .zero
            return moved
        }

        var accepted = 1.0
        if let fraction = firstContact, let moving = movingMesh {
            accepted = max(0, fraction - storageFraction)

            func storedPoseIsClear(_ fraction: Double) -> Bool {
                let pose = MembranePose(candidate(fraction))
                return indexedObstacles.allSatisfy { obstacle in
                    obstacle.mesh.contact(with: moving, obstacleOrigin: obstacle.frame.local(pose.origin),
                                          obstacleRotation: obstacle.frame.rotation.inverse * pose.rotation) == nil
                }
            }
            if !storedPoseIsClear(accepted) {
                var lower = 0.0
                var upper = accepted
                // Search only the already cleared prefix for a representable pose.
                while upper - lower > Double(Float.ulpOfOne) {
                    let middle = (lower + upper) * 0.5
                    if storedPoseIsClear(middle) { lower = middle }
                    else { upper = middle }
                }
                accepted = lower
            }
        }
        guard accepted > 0 else { return 0 }
        let moved = candidate(accepted)
        if let index = objects.firstIndex(where: { $0.id == id }) {
            movePhotographyAnchors(from: object, to: moved)
            objects[index] = moved
            rememberEditedPlatform(moved)
            if membranes[id] != nil { membraneGeometryRevision = UUID() }
            refreshSurfaceAnchorAfterPoseEdit(on: id)
        } else {
            setPosition(moved.position, for: id)
            setRotation(moved.rotationDegrees, for: id)
        }
        return accepted
    }

    private static func rotationStorageMargin(_ angle: Double) -> Double {
        8 * Double(Float.ulpOfOne) * max(1, angle)
    }

    private static func rigidMotionLimit(moving: ImportedRigidContact, stationary: ImportedRigidContact,
                                         pivot: SIMD3<Double>, orientation: simd_quatd,
                                         axis: SIMD3<Double>, radians: Double,
                                         translation: SIMD3<Double> = .zero, storageFraction: Double? = nil) -> Double? {
        func pose(at fraction: Double) -> MembranePose {
            MembranePose(origin: pivot + fraction * translation,
                         rotation: simd_quatd(angle: fraction * radians, axis: axis) * orientation)
        }
        func sweep(from start: Double, by amount: Double, checkingRecovery: Bool = false) -> ImportedRotationContact.Result {
            let initial = pose(at: start)
            return ImportedRotationContact.sweep(moving: moving, stationary: stationary, pivot: initial.origin,
                                                 orientation: initial.rotation, axis: axis, radians: amount * radians,
                                                 checkingRecovery: checkingRecovery, translation: amount * translation)
        }
        let arc = sweep(from: 0, by: 1)
        if arc.beganAtContact { return arc.blockingFraction }
        guard let touch = stationary.contact(with: moving, obstacleOrigin: pivot, obstacleRotation: orientation)
        else { return arc.blockingFraction }

        // Recover only overlap within the existing pose-storage margin.
        let margin = storageFraction ?? rotationStorageMargin(0) / abs(radians)
        let radius = simd_length(simd_cross(axis, touch.point - pivot))
        let pointTravel = simd_length(translation) + radius * abs(radians)
        guard touch.depth <= pointTravel * margin else {
            // Fixed-centre manual edits retain their existing overlap escape.
            return storageFraction == nil ? nil : 0
        }

        let probe = min(1, margin)
        let clearPose = pose(at: probe)
        guard stationary.contact(with: moving, obstacleOrigin: clearPose.origin,
                                 obstacleRotation: clearPose.rotation) == nil else { return 0 }
        let reverse = sweep(from: probe, by: -probe)
        guard let boundary = reverse.blockingFraction else { return 0 }
        let exit = probe * (1 - boundary)

        // The reverse query finds the last boundary in the prefix. Check for
        // any new entry or graze before it with the same finite features.
        let recovery = sweep(from: 0, by: exit, checkingRecovery: true)
        guard recovery.blockingFraction == nil else { return 0 }

        let rest = sweep(from: exit, by: 1 - exit)
        guard rest.beganAtContact else { return 0 }
        return rest.blockingFraction.map { exit + (1 - exit) * $0 }
    }

    static func rotationDegrees(for rotation: simd_quatd) -> SIMD3<Float> {
        let matrix = simd_double3x3(simd_normalize(rotation))
        let cosineY = hypot(matrix[0].x, matrix[0].y)
        let y = atan2(-matrix[0].z, cosineY)
        let singular = cosineY < 16 * Double.ulpOfOne
        let x = singular ? atan2(-matrix[2].y, matrix[1].y) : atan2(matrix[1].z, matrix[2].z)
        let z = singular ? 0 : atan2(matrix[0].y, matrix[0].x)
        return SIMD3<Float>(SIMD3<Double>(x, y, z) * (180 / Double.pi))
    }

    func canSetFixed(_ fixed: Bool, for object: SceneObject) -> Bool {
        object.supportsFixing && object.fixed != fixed
    }

    /// Releasing or resizing either fixed pad invalidates that binding. As when removing a pad,
    /// keep the other press and its chamber on the single-tool solver. Undo restores the trial.
    func detachDoublePressTrial(involving id: UUID) {
        guard isBoundToDoublePressTrial(id) else { return }
        if importedDoublePresses.removeValue(forKey: id) != nil {
            importedMembraneSurfaces[id] = displayImportedSurface(on: id)
        }
        unavailableImportedDoublePresses.removeValue(forKey: id)
        _ = detachRemovedPressTool(id)
        membraneMembershipRevision = UUID()
        membraneGeometryRevision = UUID()
        schedulePlacementValidation()
    }

    func editFixed(_ fixed: Bool, for id: UUID) {
        guard let object = workspaceObject(id), canSetFixed(fixed, for: object) else { return }
        let action = fixed ? "固定\(object.name)" : "解除\(object.name)固定"
        edit(action) { setFixed(fixed, for: id) }
    }

    func setFixed(_ fixed: Bool, for id: UUID) {
        guard let index = objects.firstIndex(where: { $0.id == id }),
              canSetFixed(fixed, for: objects[index]) else { return }
        invalidateInflationRequests(involving: id)
        if !fixed { detachDoublePressTrial(involving: id) }
        objects[index].fixed = fixed
        objects[index].velocity = .zero
        objects[index].angularVelocity = .zero
        if !fixed {
            if objects[index].isBalloon {
                if case .imported(let model) = objects[index].kind, model.isExactRoundNormalCarrier {
                    // A held pad belongs to the fixed centre, including while its source is offline.
                    roundPadSupports.removeValue(forKey: id)
                    unresolvedRoundHeldPads.removeValue(forKey: id)
                }
                // The sustained force keeps acting on the free balloon (BX-33): it deforms the shell and
                // pushes the body. Only the local press, which needs a fixed centre, ends here.
                setImportedMembrane(false, for: id)
                importedMembraneSurfaces[id] = displayImportedSurface(on: id)
                membraneGeometryRevision = UUID()
            }
        } else {
            restoreParkedImportedSurfaceForce(for: id)
        }
        if importedSurfaceSculpts[id] != nil { publishImportedSculptEdit(on: id) }
        refreshMissingPhysicsResources()
        if !paused && !physicsResumeBlockers.isEmpty { isPaused = true }
    }

    /// The trial can keep its assignments while a pad or the balloon is out of physics.
    func canSetPhysicsEnabled(_ enabled: Bool, for object: SceneObject) -> Bool {
        object.supportsPhysicsToggle && object.physicsEnabled != enabled
    }

    func isBoundToDoublePressTrial(_ id: UUID) -> Bool {
        importedDoublePresses[id] != nil || unavailableImportedDoublePresses[id] != nil ||
            importedDoublePresses.values.contains { $0.toolIDs.contains(id) } ||
            unavailableImportedDoublePresses.values.contains { state in state.presses.contains { $0.toolID == id } }
    }

    func editPhysicsEnabled(_ enabled: Bool, for id: UUID) {
        guard let object = workspaceObject(id), canSetPhysicsEnabled(enabled, for: object) else { return }
        edit(enabled ? "让\(object.name)参与物理" : "让\(object.name)退出物理") { setPhysicsEnabled(enabled, for: id) }
    }

    /// Leaving physics keeps the pose and any current deformation; nothing moves it, presses it
    /// or is pushed by it until it rejoins. Photography renders it as before.
    func setPhysicsEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = objects.firstIndex(where: { $0.id == id }),
              canSetPhysicsEnabled(enabled, for: objects[index]) else { return }
        invalidateInflationRequests(involving: id)
        // Only the paired-wall experiment requires both source meshes at every step. A pad
        // leaving it releases its binding. The normal open and sealed modes unload that pad in place.
        if !enabled && (importedDoublePresses.values.contains { $0.usesPairedWallExperiment && $0.toolIDs.contains(id) } ||
                        unavailableImportedDoublePresses.values.contains { state in
                            state.requiresAllSourceMeshes && state.presses.contains { $0.toolID == id }
                        }) {
            detachDoublePressTrial(involving: id)
        }
        objects[index].physicsEnabled = enabled
        objects[index].velocity = .zero
        objects[index].angularVelocity = .zero
        // A WidePad held press follows the same rule as a stepped press: running, a pad leaving physics lets
        // go at once (paused, on resume). Back in physics, a pad or Round prepares its refinement again.
        if enabled { for object in objects { prepareRoundPadRefinement(for: object) } }
        if !paused { releaseClearRoundPadSupports(toolID: nil) }
        refreshMissingPhysicsResources()
        if !paused && !physicsResumeBlockers.isEmpty { isPaused = true }
    }

    /// BX-46. A resize exits a two-pad trial that was built for the object's previous geometry.
    func canResize(_ id: UUID) -> Bool {
        if vrm.subjectIgnoringPose(withID: id) != nil { return true }
        return objects.contains { $0.id == id }
    }

    /// How the inspector's 「尺寸」 section resizes this object or person (BB-D41).
    func resizing(of object: SceneObject) -> SceneObject.Resizing {
        if let resizing = object.ownResizing { return resizing }
        return .uniform(scale: vrm.subjectIgnoringPose(withID: object.id)?.scale ?? 1)
    }

    /// One history row per committed field.
    func editSize(_ size: SIMD3<Float>, for id: UUID) {
        guard let object = workspaceObject(id), canResize(id) else { return }
        edit("调整\(object.name)尺寸") { setSize(size, for: id) }
    }

    func editScale(_ scale: Float, for id: UUID) {
        guard let object = workspaceObject(id), canResize(id) else { return }
        edit("调整\(object.name)尺寸") { setScale(scale, for: id) }
    }

    /// Full extents in metres, each clamped to `SceneObject.sizeRange`. A sphere takes the largest as its diameter.
    func setSize(_ requested: SIMD3<Float>, for id: UUID) {
        guard (0..<3).allSatisfy({ requested[$0].isFinite }), let index = objects.firstIndex(where: { $0.id == id }),
              canResize(id) else { return }
        let range = SceneObject.sizeRange
        var size = simd_clamp(requested, SIMD3(repeating: range.lowerBound), SIMD3(repeating: range.upperBound))
        switch resizing(of: objects[index]) {
        case .box: break
        case .sphere: size = SIMD3(repeating: simd_reduce_max(size))
        default: return
        }
        applyResize(at: index) { $0.size = size }
    }

    /// The object's uniform scale relative to its original size, clamped to `SceneObject.scaleRange`.
    func setScale(_ requested: Float, for id: UUID) {
        guard requested.isFinite, canResize(id) else { return }
        if vrm.contains(id) {
            // A person has no velocity or rigid contact; its springs, look-at, anchors and limbs keep working in its
            // own original size and only the scene boundary scales (BB-D41).
            vrm.setScale(min(max(requested, SceneObject.scaleRange.lowerBound), SceneObject.scaleRange.upperBound), for: id)
            return
        }
        guard let index = objects.firstIndex(where: { $0.id == id }),
              case .uniform(let current) = resizing(of: objects[index]) else { return }
        let scale = min(max(requested, SceneObject.scaleRange.lowerBound), SceneObject.scaleRange.upperBound)
        guard scale != current else { return }
        switch objects[index].kind {
        case .imported(let model):
            let scaled = model.scaled(to: scale)
            applyResize(at: index) {
                $0.kind = .imported(scaled)
                $0.size = scaled.size
            }
        case .balloon:
            guard let source = objects[index].presetBalloonSize else { return }
            applyResize(at: index) {
                $0.presetBalloonScale = scale
                $0.size = source * scale
            }
        case .roundOpen(let balloon):
            let resized = balloon.scaled(to: scale)
            applyResize(at: index) {
                if $0.fixed {
                    // The placed mouth is the support of a fixed inflatable.
                    let frame = MembranePose($0)
                    let mouthOffset = SIMD3<Double>(balloon.mouth) - SIMD3<Double>(resized.mouth)
                    $0.position = SIMD3<Float>(frame.world(mouthOffset))
                }
                if !$0.participatesInPhysics, let air = $0.inflation?.air, let wall = balloon.savedWall(air: air) {
                    resized.restoreWall(air: air, nodes: wall, obstacles: [], floor: balloon.shownWall.dent?.result.floor)
                }
                $0.kind = .roundOpen(resized)
                $0.size = resized.envelope
            }
        case .box, .sphere, .vrm:
            break
        }
    }

    /// A resize is placement, like a coordinate edit: the object stops, the paused crossing check judges the new
    /// geometry (BX-23), and while running the rigid step meets it on the next step. Mass follows the volume at the
    /// same density, as `PropRigidDynamics` derives it from the size (BB-D41).
    private func applyResize(at index: Int, _ change: (inout SceneObject) -> Void) {
        var resized = objects[index]
        change(&resized)
        let original = objects[index]
        guard !resized.hasSameStructure(as: original) else { return }
        resized.velocity = .zero
        resized.angularVelocity = .zero
        let id = resized.id
        if resized.isBalloon && resized.kind.roundOpenBalloon == nil,
           case .uniform(let originalScale) = resizing(of: original),
           case .uniform(let scale) = resizing(of: resized),
           !resizeBalloonSurface(resized, by: Double(scale) / Double(originalScale)) { return }
        detachDoublePressTrial(involving: id)
        invalidateInflationRequests(involving: id)
        release(on: id)
        carriedProps[id] = nil
        uncarried = uncarried.filter { $0.key != id && $0.value != id }
        wrappedProps.remove(id)
        objects[index] = resized
        if case .imported(let model) = resized.kind, membraneSolids[id] != nil { prepareMembranePlatform(resized, model: model) }
        // A cached static bearing is keyed by the tool's identity and pose; a preset keeps its identity when resized.
        for balloonID in importedMembranes.keys { importedMembranes[balloonID]?.staticBearing = nil }
        // A held press was made by the old geometry; let it go, as removing the tool does.
        discardRoundPadPreparations(involving: id)
        unresolvedRoundHeldPads = unresolvedRoundHeldPads.filter { $0.value.balloonID != id && $0.value.toolID != id }
        for balloonID in roundPadSupports.filter({ $0.key == id || $0.value.toolID == id }).map(\.key) {
            roundPadSupports.removeValue(forKey: balloonID)
            refreshSurfaceAnchorAfterPoseEdit(on: balloonID)
        }
        if resized.isBalloon && resized.kind.roundOpenBalloon == nil {
            importedMembraneSurfaces[id] = displayImportedSurface(on: id)
            if let membrane = membranes[id] { setMembraneSnapshot(membrane.snapshot(), for: id) }
            membraneMembershipRevision = UUID()
            importedSurfaceSculptRevision = UUID()
            importedSurfaceAnchorRevision = UUID()
        }
        rememberEditedPlatform(resized)
        membraneGeometryRevision = UUID()
        schedulePlacementValidation()
    }

    /// Rebind persisted edits to the same source triangles at the new scale before publishing the object's size.
    private func resizeBalloonSurface(_ resized: SceneObject, by factor: Double) -> Bool {
        let id = resized.id
        var resizedCage: ExperimentalMembrane?
        if let saved = membranes[id]?.checkpoint {
            var cage = ExperimentalMembrane(radius: Double(simd_reduce_min(resized.size)) / 2, size: resized.size)
            do {
                try cage.restore(.init(points: saved.points, velocity: saved.velocity, steps: saved.steps, contact: nil))
            } catch { return false }
            resizedCage = cage
        }

        let anchors = importedSurfaceAnchors[id]
        let force = importedSurfaceForces[id]?.checkpoint
        let parked = parkedImportedSurfaceForces[id]
        let sculpt = importedSurfaceSculpts[id]?.checkpoint
        let press = importedDoublePresses[id].map { ImportedLocalMembrane.Checkpoint.rest.withChamber($0.checkpoint.chamber) }
            ?? importedMembranes[id]?.checkpoint
        guard anchors != nil || force != nil || parked != nil || sculpt != nil || press != nil else {
            if let resizedCage { membranes[id] = resizedCage }
            return true
        }
        guard let shell = Self.balloonShell(for: resized) else { return false }
        let identity = shell.surface.identity
        var resizedAnchors: [ImportedSurfaceAnchor]?
        if let anchors {
            let pivot = SIMD3<Double>(resized.position)
            let checkpoints = anchors.map { anchor in
                let state = anchor.checkpoint
                let keepsWorldTarget = resized.participatesInPhysics || !state.isEnabled
                let target = keepsWorldTarget ? state.worldTargetMetres : pivot + (state.worldTargetMetres - pivot) * factor
                return ImportedSurfaceAnchor.Checkpoint(geometry: identity, source: state.source,
                    worldTargetMetres: target, isEnabled: state.isEnabled,
                    radiusMetres: (state.radiusMetres ?? ImportedSurfaceAnchor.defaultRadius) * factor)
            }
            guard let rebound = Self.bindSurfaceAnchors(checkpoints, to: resized) else { return false }
            resizedAnchors = rebound
        }
        var resizedForce: ImportedSurfaceForce?
        if let force {
            guard let rebound = shell.surface.kernel(modelID: shell.modelID,
                restoring: force.scaledGeometry(to: identity, by: factor)) else { return false }
            resizedForce = rebound
        }
        var resizedSculpt: ImportedSurfaceSculpt?
        if let sculpt {
            let state = ImportedSurfaceSculpt.Checkpoint(geometry: identity, region: sculpt.region.scaledGeometry(by: factor),
                                                         localDisplacementMetres: sculpt.localDisplacementMetres * factor)
            guard let rebound = ImportedSurfaceSculpt(restoring: state, geometry: shell.surface.kernel(modelID: shell.modelID))
                else { return false }
            resizedSculpt = rebound
        }
        var resizedPress: ImportedLocalMembrane?
        if let press {
            guard let rebound = Self.restoreImportedMembrane(press.scaledGeometry(by: factor), object: resized),
                  rebound.isBoundToMesh else { return false }
            resizedPress = rebound
        }
        detachDoublePressTrial(involving: id)
        if let resizedCage { membranes[id] = resizedCage }
        importedSurfaceAnchors[id] = resizedAnchors
        importedSurfaceForces[id] = resizedForce
        importedSurfaceSculpts[id] = resizedSculpt
        importedMembranes[id] = resizedPress
        parkedImportedSurfaceForces[id] = parked?.scaledGeometry(to: identity, by: factor)
        displayCompositions[id] = nil
        if pendingSurfaceForcePick?.objectID == id { pendingSurfaceForcePick = nil }
        clearImportedSurfaceSculptPick(on: id)
        return true
    }

    func setPhotographySet(_ enabled: Bool, for id: UUID) {
        guard let index = objects.firstIndex(where: { $0.id == id }),
              case .imported = objects[index].kind, !objects[index].isBalloon,
              objects[index].isPhotographySet != enabled else { return }
        objects[index].isPhotographySet = enabled
    }

    func membrane(for id: UUID) -> MembraneSnapshot? { membraneSurfaces[id] }

    private func setMembraneSnapshot(_ snapshot: MembraneSnapshot?, for id: UUID) {
        membraneSurfaces[id] = snapshot
        let display = snapshot?.display
        if membraneDisplaySurfaces[id] != display {
            membraneDisplaySurfaces[id] = display
        }
    }

    private func replaceMembraneSnapshots(_ snapshots: [UUID: MembraneSnapshot]) {
        membraneSurfaces = snapshots
        let displays = snapshots.mapValues(\.display)
        if membraneDisplaySurfaces != displays { membraneDisplaySurfaces = displays }
    }

    var hasActiveMembranes: Bool {
        _ = membraneMembershipRevision
        return !membranes.isEmpty || !importedMembranes.isEmpty
    }

    func importedMembraneEnabled(for id: UUID) -> Bool {
        _ = membraneMembershipRevision
        return importedMembranes[id] != nil
    }

    /// Where the local press currently pushes the shell, in the balloon's local metres, and how far.
    func importedPress(for id: UUID) -> (anchor: SIMD3<Double>, displacement: Double)? {
        importedMembranes[id]?.pressSummary
    }

    var enabledImportedMembranes: Set<UUID> {
        _ = membraneMembershipRevision
        _ = importedSurfaceForceRevision
        _ = importedSurfaceAnchorRevision
        let anchored = importedSurfaceAnchors.keys.filter { id in
            hasEnabledSurfaceAnchor(on: id) && canSolveSurfaceAnchor(on: id)
        }
        return Set(importedMembranes.keys).union(importedSurfaceForces.keys).union(anchored)
            .union(importedSurfaceSculpts.keys.filter { canDisplayImportedSculpt(on: $0) })
    }

    /// The deformable shell of a balloon: every visible part of an imported static balloon, or
    /// the built-in Heart at its size. Press, sculpt, force and anchors all address this mesh.
    static func balloonShell(for object: SceneObject) -> (surface: BalloonSurface, modelID: UUID)? {
        switch object.kind {
        case .balloon:
            return HeartPreviewMesh.balloonSurface(size: object.size).map { ($0, object.id) }
        case .imported(let model) where object.importedAsBalloon:
            return model.balloonSurface.map { ($0, model.id) }
        default:
            return nil
        }
    }

    /// Whether the inspector can offer the local press membrane for this balloon.
    func supportsImportedMembrane(on id: UUID) -> Bool {
        _ = membraneMembershipRevision
        guard let object = workspaceObjectIgnoringPose(id), object.isBalloon, membranes[id] == nil else { return false }
        // The Round carrier's paired walls keep their own held-pad solver.
        if case .imported(let model) = object.kind, model.isExactRoundNormalCarrier { return false }
        return Self.balloonShell(for: object) != nil
    }

    private static func localMembrane(on surface: BalloonSurface, checkpoint: ImportedLocalMembrane.Checkpoint = .rest,
                                      chamber: DonutAirChamber? = nil) -> ImportedLocalMembrane {
        ImportedLocalMembrane(mesh: surface.mesh, indexedBy: surface.index, checkpoint: checkpoint, chamber: chamber,
                              sheet: surface.sheet, scale: surface.characteristicLength)
    }

    func setImportedMembrane(_ enabled: Bool, for id: UUID) {
        guard enabled != (importedMembranes[id] != nil) else { return }
        if enabled {
            guard let object = objects.first(where: { $0.id == id }), object.isBalloon, object.fixed,
                  membranes[id] == nil, let shell = Self.balloonShell(for: object) else { return }
            importedMembranes[id] = Self.localMembrane(on: shell.surface)
            restoreParkedImportedSurfaceForce(for: id)
        } else {
            importedMembranes.removeValue(forKey: id)
            importedDoublePresses.removeValue(forKey: id)
            importedMembraneSurfaces[id] = displayImportedSurface(on: id)
            membraneGeometryRevision = UUID()
        }
        membraneMembershipRevision = UUID()
        schedulePlacementValidation()
    }

    struct SurfaceAuthoringAnchors {
        let objectID: UUID
        let force: ImportedSurfaceForce.Anchor?
        let sculpt: ImportedSurfaceForce.Anchor?
        /// Every anchor of the object, in list order; a marker's index is its anchor's.
        let fixedPoints: [ImportedSurfaceAnchor.Checkpoint]
    }

    /// Only the selected object's pending or committed point is shown in the workspace.
    var selectedSurfaceAuthoringAnchors: SurfaceAuthoringAnchors? {
        _ = membraneMembershipRevision
        guard let id = selection else { return nil }
        let fixedPoints = importedSurfaceAnchors(on: id)
        guard canDisplayImportedSculpt(on: id) else {
            return fixedPoints.isEmpty ? nil
                : SurfaceAuthoringAnchors(objectID: id, force: nil, sculpt: nil, fixedPoints: fixedPoints)
        }
        let pendingForce = pendingSurfaceForcePick?.objectID == id ? pendingSurfaceForcePick?.anchor : nil
        let force: ImportedSurfaceForce.Anchor?
        let sculpt: ImportedSurfaceForce.Anchor?
        if importedMembranes[id]?.surface != nil {
            // A held pad only suppresses a marker if the corresponding layer
            // was actually parked. The compositor already made that decision.
            let layers = importedMembraneAuthoringLayers[id] ?? []
            force = pendingForce ?? (layers.contains(.force) ? importedSurfaceForceControl(for: id)?.anchor : nil)
            sculpt = layers.contains(.sculpt) ? importedSurfaceSculptPlacement(for: id)?.anchor : nil
        } else {
            force = pendingForce ?? importedSurfaceForceControl(for: id)?.anchor
            sculpt = (pendingSurfaceSculptPick?.objectID == id ? pendingSurfaceSculptPick?.anchor : nil)
                ?? importedSurfaceSculptPlacement(for: id)?.anchor
        }
        guard force != nil || sculpt != nil || !fixedPoints.isEmpty else { return nil }
        return SurfaceAuthoringAnchors(objectID: id, force: force, sculpt: sculpt, fixedPoints: fixedPoints)
    }

    /// The balloon's anchors in list order (BX-07).
    func importedSurfaceAnchors(on id: UUID) -> [ImportedSurfaceAnchor.Checkpoint] {
        _ = importedSurfaceAnchorRevision
        return importedSurfaceAnchors[id]?.map(\.checkpoint) ?? []
    }

    /// One anchor by its list position; the first when no index is given.
    func importedSurfaceAnchor(on id: UUID, at index: Int = 0) -> ImportedSurfaceAnchor.Checkpoint? {
        _ = importedSurfaceAnchorRevision
        guard let anchors = importedSurfaceAnchors[id], anchors.indices.contains(index) else { return nil }
        return anchors[index].checkpoint
    }

    private func hasEnabledSurfaceAnchor(on id: UUID) -> Bool {
        importedSurfaceAnchors[id]?.contains { $0.checkpoint.isEnabled } == true
    }

    /// The Round Normal held-pad solver, its refinement and its project payload follow one anchored
    /// point. They run only while the balloon has exactly that one anchor; a second anchor ends them
    /// and pad placement falls back to the ordinary paused check (BX-23).
    private func soleSurfaceAnchor(on id: UUID) -> ImportedSurfaceAnchor? {
        guard let anchors = importedSurfaceAnchors[id], anchors.count == 1 else { return nil }
        return anchors[0]
    }

    func supportsSurfaceAnchor(on id: UUID) -> Bool {
        guard let object = workspaceObjectIgnoringPose(id), object.isBalloon else { return false }
        return Self.balloonShell(for: object) != nil
    }

    func canSolveSurfaceAnchor(on id: UUID) -> Bool {
        _ = membraneMembershipRevision
        return importedDoublePresses[id] == nil && importedMembranes[id]?.checkpoint.chamber == nil && membranes[id] == nil
    }

    /// Any number of anchors may share a balloon, as on a VRM actor. Overlapping anchored parts are
    /// applied in list order, so a later anchor's point is the one held exactly where they overlap.
    func canAddSurfaceAnchor(at hit: WorkspaceSurfacePicker.Hit) -> Bool {
        let id = hit.objectID
        guard selection == id, supportsSurfaceAnchor(on: id), canSolveSurfaceAnchor(on: id) else { return false }
        return !usesRelativeImportedSurfaceForce(on: id) || RoundNormalBodyPairing.allowsOuterFace(hit.triangle.corners)
    }

    @discardableResult
    func addSurfaceAnchor(at hit: WorkspaceSurfacePicker.Hit) -> Bool {
        let id = hit.objectID
        guard canAddSurfaceAnchor(at: hit), let object = workspaceObject(id),
              let shell = Self.balloonShell(for: object),
              let triangle = shell.surface.sourceTriangle(hit.triangle) else { return false }
        let surface = shell.surface
        let geometry = surface.kernel(modelID: shell.modelID)
        guard let bound = geometry.anchor(onSourceFace: triangle.face, corners: triangle.corners,
                                          barycentric: triangle.barycentric) else { return false }
        let source = ImportedSurfaceForce.SourceAnchor(sourceFace: triangle.face,
                                                        corners: bound.corners, barycentric: bound.barycentric)
        let scale: Double
        if case .uniform(let factor) = resizing(of: object) { scale = Double(factor) } else { scale = 1 }
        let defaultRadius = scale == 1 ? nil : ImportedSurfaceAnchor.defaultRadius * scale
        let checkpoint = ImportedSurfaceAnchor.Checkpoint(geometry: surface.identity, source: source,
            worldTargetMetres: SIMD3<Double>(hit.point), isEnabled: true,
            radiusMetres: ImportedSurfaceAnchor.Checkpoint.radius(for: surface) ?? defaultRadius)
        guard let anchor = ImportedSurfaceAnchor(restoring: checkpoint, mesh: surface.mesh, index: surface.index,
                                                geometry: geometry, sheet: surface.sheet) else { return false }
        importedSurfaceAnchors[id, default: []].append(anchor)
        unresolvedRoundHeldPads.removeValue(forKey: id)
        publishSurfaceAnchorEdit(on: id)
        return true
    }

    @discardableResult
    func moveSurfaceAnchor(on id: UUID, at index: Int = 0, to target: SIMD3<Double>) -> Bool {
        guard selection == id, var anchors = importedSurfaceAnchors[id], anchors.indices.contains(index),
              target != anchors[index].checkpoint.worldTargetMetres,
              anchors[index].setWorldTarget(target) else { return false }
        importedSurfaceAnchors[id] = anchors
        unresolvedRoundHeldPads.removeValue(forKey: id)
        publishSurfaceAnchorEdit(on: id)
        return true
    }

    func setSurfaceAnchorEnabled(_ enabled: Bool, on id: UUID, at index: Int = 0) {
        guard selection == id, var anchors = importedSurfaceAnchors[id], anchors.indices.contains(index),
              anchors[index].checkpoint.isEnabled != enabled else { return }
        anchors[index].setEnabled(enabled)
        importedSurfaceAnchors[id] = anchors
        unresolvedRoundHeldPads.removeValue(forKey: id)
        publishSurfaceAnchorEdit(on: id)
    }

    func removeSurfaceAnchor(on id: UUID, at index: Int = 0) {
        guard selection == id, var anchors = importedSurfaceAnchors[id], anchors.indices.contains(index) else { return }
        anchors.remove(at: index)
        importedSurfaceAnchors[id] = anchors.isEmpty ? nil : anchors
        unresolvedRoundHeldPads.removeValue(forKey: id)
        publishSurfaceAnchorEdit(on: id)
    }

    /// A posed balloon out of physics moves as a whole. Carry its enabled anchor targets
    /// with it, preserving their local offsets. Disabled targets are independent markers.
    private func movePhotographyAnchors(from before: SceneObject, to after: SceneObject) {
        guard !before.participatesInPhysics, var anchors = importedSurfaceAnchors[before.id],
              before.position != after.position || before.rotationDegrees != after.rotationDegrees else { return }
        let oldFrame = MembranePose(before), newFrame = MembranePose(after)
        var changed = false
        for index in anchors.indices where anchors[index].checkpoint.isEnabled {
            let local = oldFrame.local(anchors[index].checkpoint.worldTargetMetres)
            if anchors[index].setWorldTarget(newFrame.world(local)) { changed = true }
        }
        if changed {
            importedSurfaceAnchors[before.id] = anchors
            importedSurfaceAnchorRevision = UUID()
        }
    }

    private func publishSurfaceAnchorEdit(on id: UUID) {
        roundPadSupports.removeValue(forKey: id)
        discardRoundPadPreparations(involving: id)
        importedSurfaceAnchorRevision = UUID()
        if refreshSurfaceAnchorAfterPoseEdit(on: id, evenWhenDisabled: true) {
            membraneMembershipRevision = UUID()
        }
        for tool in objects where !tool.isBalloon { prepareRoundPadRefinement(for: tool, only: id) }
    }

    @discardableResult
    private func refreshSurfaceAnchorAfterPoseEdit(on id: UUID, evenWhenDisabled: Bool = false) -> Bool {
        guard evenWhenDisabled || hasEnabledSurfaceAnchor(on: id) else { return false }
        let snapshot = displayImportedSurface(on: id)
        guard importedMembraneSurfaces[id] != snapshot else { return false }
        importedMembraneSurfaces[id] = snapshot
        membraneGeometryRevision = UUID()
        let round = usesRelativeImportedSurfaceForce(on: id)
        schedulePlacementValidation(roundAnchors: round ? [id] : [])
        return true
    }

    /// One record per anchor, grouped by balloon and in each balloon's list order. A balloon with a
    /// single anchor writes exactly the record earlier versions wrote.
    private func surfaceAnchorRecords() -> [ImportedSurfaceAnchor.Record] {
        var states = unavailableImportedSurfaceAnchors
        for (id, anchors) in importedSurfaceAnchors { states[id] = anchors.map(\.checkpoint) }
        return states.keys.sorted { $0.uuidString < $1.uuidString }.flatMap { id in
            (states[id] ?? []).map { ImportedSurfaceAnchor.Record(objectID: id, state: $0) }
        }
    }

    /// Every saved anchor of one balloon bound to its shell, or nil when any of them does not bind.
    private static func bindSurfaceAnchors(_ saved: [ImportedSurfaceAnchor.Checkpoint], to object: SceneObject)
        -> [ImportedSurfaceAnchor]? {
        var bound: [ImportedSurfaceAnchor] = []
        for state in saved {
            guard let anchor = bindSurfaceAnchor(state, to: object) else { return nil }
            bound.append(anchor)
        }
        return bound
    }

    private static func bindSurfaceAnchor(_ saved: ImportedSurfaceAnchor.Checkpoint, to object: SceneObject)
        -> ImportedSurfaceAnchor? {
        guard let shell = balloonShell(for: object) else { return nil }
        return ImportedSurfaceAnchor(restoring: saved, mesh: shell.surface.mesh, index: shell.surface.index,
                                     geometry: shell.surface.kernel(modelID: shell.modelID), sheet: shell.surface.sheet)
    }

    struct SurfaceSculptPick: Equatable {
        let objectID: UUID
        let anchor: ImportedSurfaceForce.Anchor
        let frame: ImportedSurfaceForce.AnchorFrame
    }

    func importedSurfaceSculptPlacement(for id: UUID) -> ImportedSurfaceSculpt.Placement? {
        _ = importedSurfaceSculptRevision
        return importedSurfaceSculpts[id]?.placement
    }

    func canEditImportedSurfaceSculpt(on id: UUID) -> Bool {
        _ = membraneMembershipRevision
        guard canDisplayImportedSculpt(on: id), let object = workspaceObjectIgnoringPose(id) else { return false }
        switch object.kind {
        case .balloon: return HeartPreviewMesh.hasSculptSource && (0..<3).allSatisfy { object.size[$0] > 0 }
        case .imported(let model): return model.balloonSurface != nil
        default: return false
        }
    }

    func canStageImportedSurfaceSculptPick(on id: UUID) -> Bool {
        selection == id && canEditImportedSurfaceSculpt(on: id) && importedMembranes[id]?.surface == nil
    }

    /// Same visible-triangle pick as the viewport, but no force settings or solver are enabled.
    func importedSurfaceSculptAnchor(from hit: WorkspaceSurfacePicker.Hit) -> ImportedSurfaceForce.Anchor? {
        resolvedSculptPick(from: hit)?.anchor
    }

    @discardableResult
    func stageImportedSurfaceSculptPick(_ hit: WorkspaceSurfacePicker.Hit) -> Bool {
        guard canStageImportedSurfaceSculptPick(on: hit.objectID),
              let pick = resolvedSculptPick(from: hit) else { return false }
        pendingSurfaceSculptPick = pick
        return true
    }

    func clearImportedSurfaceSculptPick(on id: UUID) {
        if pendingSurfaceSculptPick?.objectID == id { pendingSurfaceSculptPick = nil }
    }

    private func resolvedSculptPick(from hit: WorkspaceSurfacePicker.Hit) -> SurfaceSculptPick? {
        let id = hit.objectID
        guard canEditImportedSurfaceSculpt(on: id), importedMembranes[id]?.surface == nil,
              let object = workspaceObject(id), let shell = Self.balloonShell(for: object),
              let triangle = shell.surface.sourceTriangle(hit.triangle) else { return nil }
        let geometry = shell.surface.kernel(modelID: shell.modelID)
        guard let anchor = geometry.anchor(onSourceFace: triangle.face, corners: triangle.corners,
                                           barycentric: triangle.barycentric),
              let frame = geometry.frame(for: anchor) else { return nil }
        return SurfaceSculptPick(objectID: id, anchor: anchor, frame: frame)
    }

    func importedSurfaceSculptFrame(on id: UUID, for anchor: ImportedSurfaceForce.Anchor)
        -> ImportedSurfaceForce.AnchorFrame? {
        guard let object = workspaceObject(id) else { return nil }
        return Self.sculptGeometry(object)?.frame(for: anchor)
    }

    /// A direct modeling edit publishes immediately, even while global dynamics
    /// are paused; it does not touch the fixed pose, velocities or integrator.
    @discardableResult
    func setImportedSurfaceSculpt(_ placement: ImportedSurfaceSculpt.Placement?, on id: UUID) -> Bool {
        guard let object = workspaceObject(id) else { return false }
        if importedSurfaceSculpts[id]?.placement == placement { return true }
        if let placement {
            guard canDisplayImportedSculpt(on: id), importedMembranes[id]?.surface == nil,
                  let geometry = Self.sculptGeometry(object),
                  let sculpt = ImportedSurfaceSculpt(placement: placement, geometry: geometry) else { return false }
            importedSurfaceSculpts[id] = sculpt
        } else {
            importedSurfaceSculpts.removeValue(forKey: id)
        }
        publishImportedSculptEdit(on: id)
        return true
    }

    /// A new force draft's load on a free balloon in physics: a gentle drift rather than a deformation-sized push.
    func freeBalloonDraftNewtons(on id: UUID) -> Double? {
        guard let object = workspaceObjectIgnoringPose(id), object.isBalloon, !object.fixed, object.physicsEnabled
        else { return nil }
        return FreeBalloonDynamics.gentlePushNewtons(size: object.size)
    }

    private static func sculptGeometry(_ object: SceneObject) -> ImportedSurfaceForce? {
        balloonShell(for: object).map { $0.surface.kernel(modelID: $0.modelID) }
    }

    /// A starting footprint radius and peak for new force and sculpt drafts. The earlier
    /// single-asset prototypes keep their millimetre defaults; others scale with the balloon.
    func surfaceAuthoringScale(on id: UUID) -> Double? {
        guard let object = workspaceObject(id), let shell = Self.balloonShell(for: object),
              shell.surface.identity.assetSHA256 != ImportedModel.donutCarrierSHA256,
              !shell.surface.identity.isRoundNormalAsset else { return nil }
        let length = shell.surface.characteristicLength
        return length.isFinite && length > 0 ? length : nil
    }

    /// A sculpt is a shape edit in the balloon's own frame: it shows and moves with the balloon whether
    /// the centre is fixed or free, and stays when the balloon leaves physics (BX-33, BX-38).
    private func canDisplayImportedSculpt(on id: UUID) -> Bool {
        guard let object = workspaceObjectIgnoringPose(id) else { return false }
        if object.kind == .balloon { return membranes[id] == nil }
        return object.importedAsBalloon && importedDoublePresses[id] == nil &&
            importedMembranes[id]?.checkpoint.chamber == nil
    }

    private func publishImportedSculptEdit(on id: UUID) {
        importedMembraneSurfaces[id] = displayImportedSurface(on: id)
        importedSurfaceSculptRevision = UUID()
        membraneMembershipRevision = UUID()
        membraneGeometryRevision = UUID()
        if importedMembranes[id]?.surface != nil { schedulePlacementValidation() }
    }

    struct OpenSurfaceForcePick: Equatable {
        let objectID: UUID
        let anchor: OpenBalloonSurfaceForce.Anchor
        let frame: ImportedSurfaceForce.AnchorFrame
    }

    func canStageOpenSurfaceForcePick(_ hit: WorkspaceSurfacePicker.Hit) -> Bool {
        guard selection == hit.objectID, let object = workspaceObject(hit.objectID),
              let balloon = object.kind.roundOpenBalloon, let air = object.inflation?.air else { return false }
        return balloon.surfaceForceAnchor(for: hit.triangle, air: air) != nil
    }

    @discardableResult
    func stageOpenSurfaceForcePick(_ hit: WorkspaceSurfacePicker.Hit) -> Bool {
        guard canStageOpenSurfaceForcePick(hit), let object = workspaceObject(hit.objectID),
              let balloon = object.kind.roundOpenBalloon, let air = object.inflation?.air,
              let anchor = balloon.surfaceForceAnchor(for: hit.triangle, air: air),
              let frame = balloon.surfaceForceFrame(for: anchor, air: air) else { return false }
        pendingOpenSurfaceForcePick = .init(objectID: hit.objectID, anchor: anchor, frame: frame)
        return true
    }

    func clearOpenSurfaceForcePick(on id: UUID) {
        if pendingOpenSurfaceForcePick?.objectID == id { pendingOpenSurfaceForcePick = nil }
    }

    func openSurfaceForceControl(for id: UUID) -> OpenBalloonSurfaceForce? {
        _ = importedSurfaceForceRevision
        return openSurfaceForces[id]
    }

    @discardableResult
    func setOpenSurfaceForce(_ force: OpenBalloonSurfaceForce?, on id: UUID) -> Bool {
        guard let object = workspaceObject(id), object.kind.roundOpenBalloon != nil else { return false }
        if let force {
            guard force.isValid, let balloon = object.kind.roundOpenBalloon, let air = object.inflation?.air,
                  balloon.surfaceForceFrame(for: force.anchor, air: air) != nil else { return false }
        }
        cancelInflationRequest(for: object)
        openSurfaceForces[id] = force
        pendingOpenSurfaceForcePick = nil
        importedSurfaceForceRevision = UUID()
        return true
    }

    struct SurfaceForcePick: Equatable {
        let objectID: UUID
        let anchor: ImportedSurfaceForce.Anchor
        let frame: ImportedSurfaceForce.AnchorFrame
    }

    func canEditImportedSurfaceForce(on id: UUID) -> Bool {
        _ = membraneMembershipRevision
        guard let object = workspaceObjectIgnoringPose(id) else { return false }
        return surfaceForceShell(for: object) != nil
    }

    func usesRelativeImportedSurfaceForce(on id: UUID) -> Bool {
        guard case .imported(let model)? = workspaceObjectIgnoringPose(id)?.kind else { return false }
        return model.isExactRoundNormalCarrier
    }

    func canStageImportedSurfaceForcePick(_ hit: WorkspaceSurfacePicker.Hit) -> Bool {
        let id = hit.objectID
        guard selection == id, canEditImportedSurfaceForce(on: id),
              !usesRelativeImportedSurfaceForce(on: id) || RoundNormalBodyPairing.allowsOuterFace(hit.triangle.corners)
        else { return false }
        guard let pressed = importedMembranes[id]?.pressedExtent else { return true }
        guard let object = workspaceObject(id) else { return false }
        let point = SIMD3<Float>(MembranePose(object).local(SIMD3<Double>(hit.point)))
        let bounds = ImportedRigidContact.Bounds(lower: point, upper: point)
        return Self.openLayerIsSeparate(bounds, padding: .zero, from: pressed, on: object, obstacles: objects)
    }

    @discardableResult
    func stageImportedSurfaceForcePick(_ hit: WorkspaceSurfacePicker.Hit) -> Bool {
        let id = hit.objectID
        guard canStageImportedSurfaceForcePick(hit), let object = workspaceObject(id),
              let triangle = Self.balloonShell(for: object)?.surface.sourceTriangle(hit.triangle),
              let force = importedSurfaceForces[id] ?? surfaceForceBinding(for: object),
              let anchor = force.anchor(onSourceFace: triangle.face, corners: triangle.corners,
                                       barycentric: triangle.barycentric),
              force.supportsForceAnchor(anchor), let frame = force.frame(for: anchor) else { return false }
        pendingSurfaceForcePick = SurfaceForcePick(objectID: id, anchor: anchor, frame: frame)
        return true
    }

    func clearImportedSurfaceForcePick(on id: UUID) {
        if pendingSurfaceForcePick?.objectID == id { pendingSurfaceForcePick = nil }
    }

    func importedSurfaceForceAnchorFrame(on id: UUID, for anchor: ImportedSurfaceForce.Anchor)
        -> ImportedSurfaceForce.AnchorFrame? {
        importedSurfaceForces[id]?.frame(for: anchor)
    }

    /// Pick a force point on the balloon's real triangles. A miss (including through a hole) stays a miss.
    func pickImportedSurfaceForceAnchor(on id: UUID, from worldOrigin: SIMD3<Double>,
                                        along worldDirection: SIMD3<Double>) -> ImportedSurfaceForce.Anchor? {
        guard let object = workspaceObject(id), importedMembranes[id]?.surface == nil,
              let force = importedSurfaceForces[id] ?? surfaceForceBinding(for: object) else { return nil }
        let pose = MembranePose(object)
        guard let anchor = force.pick(localOrigin: pose.local(worldOrigin),
                                      localDirection: pose.rotation.inverse.act(worldDirection)),
              force.supportsForceAnchor(anchor) else { return nil }
        return anchor
    }

    func importedSurfaceForceControl(for id: UUID) -> ImportedSurfaceForce.Control? {
        _ = importedSurfaceForceRevision
        return importedSurfaceForces[id]?.control
    }

    private func discardImportedSurfaceForce(for id: UUID) {
        let removed = importedSurfaceForces.removeValue(forKey: id) != nil
        let removedUnavailable = unavailableImportedSurfaceForces.removeValue(forKey: id) != nil
        let removedParked = parkedImportedSurfaceForces.removeValue(forKey: id) != nil
        clearImportedSurfaceForcePick(on: id)
        if removed || removedUnavailable || removedParked { importedSurfaceForceRevision = UUID() }
    }

    /// A mode that cannot carry the force (the built-in whole-body membrane) keeps the authored force
    /// without its motion. It does not act while parked and returns once the balloon can carry it again.
    /// Files from before BX-33 reached free balloons also parked a force when its balloon was unfixed.
    @discardableResult
    private func parkImportedSurfaceForce(for id: UUID) -> Bool {
        guard let force = importedSurfaceForces.removeValue(forKey: id) else { return false }
        if let saved = force.checkpoint, saved.definition != nil {
            parkedImportedSurfaceForces[id] = ImportedSurfaceForce.Checkpoint(geometry: saved.geometry,
                definition: saved.definition, lastFootprint: nil, motions: [])
        }
        clearImportedSurfaceForcePick(on: id)
        importedSurfaceForceRevision = UUID()
        return true
    }

    /// Whether a parked force could act now: its balloon can carry a force again.
    func canResumeParkedImportedSurfaceForce(on id: UUID) -> Bool {
        _ = membraneMembershipRevision
        _ = importedSurfaceForceRevision
        guard importedSurfaceForces[id] == nil, parkedImportedSurfaceForces[id] != nil,
              let object = workspaceObjectIgnoringPose(id) else { return false }
        return surfaceForceShell(for: object) != nil
    }

    /// Let a force parked by an earlier version on a free balloon act on it. Undoable as one action.
    func resumeParkedImportedSurfaceForce(on id: UUID) {
        guard canResumeParkedImportedSurfaceForce(on: id) else { return }
        restoreParkedImportedSurfaceForce(for: id)
    }

    private func restoreParkedImportedSurfaceForce(for id: UUID) {
        guard importedSurfaceForces[id] == nil, let saved = parkedImportedSurfaceForces[id],
              let object = workspaceObject(id), surfaceForceShell(for: object) != nil,
              let force = Self.restoreImportedSurfaceForce(saved, object: object) else { return }
        parkedImportedSurfaceForces.removeValue(forKey: id)
        importedSurfaceForces[id] = force
        importedSurfaceForceRevision = UUID()
        importedMembraneSurfaces[id] = displayImportedSurface(on: id)
        membraneGeometryRevision = UUID()
    }

    /// Authored intent only. In pause this leaves the exact displayed surface frozen,
    /// even when releasing or authoring a new anchor, direction, shape or force.
    @discardableResult
    func setImportedSurfaceForce(_ control: ImportedSurfaceForce.Control?, on id: UUID) -> Bool {
        guard let object = workspaceObject(id) else { return false }
        if importedSurfaceForces[id]?.control == control { return true }
        guard var force = importedSurfaceForces[id] ?? surfaceForceBinding(for: object),
              force.setControl(control) else { return false }
        importedSurfaceForces[id] = force
        // A live force supersedes one kept parked from an earlier mode.
        parkedImportedSurfaceForces.removeValue(forKey: id)
        importedSurfaceForceRevision = UUID()
        return true
    }

    /// A balloon carries a sustained force on its own shell, with or without the local press, fixed or
    /// free (BX-33); a free balloon's body also takes the force's resultant. Only the Donut's sealed
    /// chamber, its two-pad trial and the built-in whole-body membrane exclude it.
    private func surfaceForceShell(for object: SceneObject) -> (surface: BalloonSurface, modelID: UUID)? {
        guard object.isBalloon, membranes[object.id] == nil, importedDoublePresses[object.id] == nil,
              unavailableImportedDoublePresses[object.id] == nil,
              importedMembranes[object.id]?.checkpoint.chamber == nil else { return nil }
        return Self.balloonShell(for: object)
    }

    private func surfaceForceBinding(for object: SceneObject) -> ImportedSurfaceForce? {
        surfaceForceShell(for: object).map { $0.surface.kernel(modelID: $0.modelID) }
    }

    /// Opt-in two-pad prototype used by the isolated diagnostics.
    func enableDoublePressPrototype(for balloonID: UUID, tools: [UUID], jointOpenSupport: Bool = false) -> Bool {
        guard isPaused, let membrane = importedMembranes[balloonID], membrane.checkpoint == .rest,
              importedDoublePresses[balloonID]?.checkpoint.chamber == nil,
              tools.count == 2, Set(tools).count == tools.count,
              let balloon = workspaceObject(balloonID), case .imported(let model) = balloon.kind,
              let mesh = model.donutCarrierMesh, let index = model.rigidContact else { return false }
        for id in tools {
            guard let tool = workspaceObject(id), tool.fixed, !tool.isBalloon,
                  case .imported(let prop) = tool.kind, prop.rigidContact != nil,
                  !jointOpenSupport || prop.sceneResource?.sha256 != nil else { return false }
        }
        importedDoublePresses[balloonID] = ImportedDoublePressMembrane(toolIDs: tools, mesh: mesh, index: index,
                                                                  jointOpenSupport: jointOpenSupport)
        discardImportedSurfaceForce(for: balloonID)
        clearImportedSurfaceSculptPick(on: balloonID)
        membraneMembershipRevision = UUID()
        importedMembraneSurfaces.removeValue(forKey: balloonID)
        membraneGeometryRevision = UUID()
        schedulePlacementValidation()
        return true
    }

    func doublePressPrototype(for balloonID: UUID) -> ImportedDoublePressMembrane? {
        importedDoublePresses[balloonID]
    }

    func doublePressTrialToolIDs(for balloonID: UUID) -> [UUID] {
        _ = membraneMembershipRevision
        return importedDoublePresses[balloonID]?.toolIDs ?? []
    }

    func doublePressTrialCandidates() -> [SceneObject] {
        _ = membraneMembershipRevision
        let occupied = Set(importedDoublePresses.values.flatMap(\.toolIDs) +
            unavailableImportedDoublePresses.values.flatMap { $0.presses.map(\.toolID) })
        return objectsIgnoringPose.filter { object in
            !occupied.contains(object.id) && Self.isFiniteFixedPress(object)
        }
    }

    func configureDoublePressTrial(for balloonID: UUID, tools: [UUID]) -> Bool {
        guard isPaused, tools.count == 2, Set(tools).count == 2,
              let balloon = workspaceObject(balloonID), balloon.fixed,
              importedDoublePresses[balloonID] == nil, importedMembranes[balloonID]?.checkpoint == .rest,
              Set(tools).isSubset(of: Set(doublePressTrialCandidates().map(\.id))) else { return false }
        refreshPlacementPenetrations()
        guard !placementPenetrationIDs.contains(balloonID),
              enableDoublePressPrototype(for: balloonID, tools: tools, jointOpenSupport: true) else { return false }
        membraneMembershipRevision = UUID()
        return true
    }

    /// Explicit experiment entry. Old open/exterior and sealed trials do not call it.
    func configurePairedWallExperiment(for balloonID: UUID, chamberTool: UUID, exteriorTool: UUID)
        -> PairedWallExperiment.Rejection? {
        configurePairedWallTrial(for: balloonID, chamberTool: chamberTool, exteriorTool: exteriorTool) {
            try $0.preparePairedWallExperiment(chamber: $1, geometries: $2)
        }
    }

    private func configurePairedWallTrial(for balloonID: UUID, chamberTool: UUID, exteriorTool: UUID,
        prepare: (inout ImportedDoublePressMembrane, DonutAirChamber,
                  [UUID: ImportedDoublePressMembrane.ToolContact.Geometry]) throws -> Void)
        -> PairedWallExperiment.Rejection? {
        let tools = [chamberTool, exteriorTool]
        let inUse = Set(importedDoublePresses.values.flatMap(\.toolIDs) +
            unavailableImportedDoublePresses.values.flatMap { $0.presses.map(\.toolID) })
        guard isPaused, chamberTool != exteriorTool, inUse.isDisjoint(with: tools),
              let balloon = workspaceObject(balloonID), balloon.fixed,
              importedDoublePresses[balloonID] == nil, importedMembranes[balloonID]?.checkpoint == .rest,
              importedSurfaceForces[balloonID] == nil, importedSurfaceSculpts[balloonID] == nil
        else { return .notReady }
        guard case let .imported(model) = balloon.kind, let membrane = model.donutCarrierMesh,
              let shell = model.rigidContact,
              let chamber = DonutAirChamber(mesh: membrane, collectPairedSource: true, scale: Double(model.scale))
        else { return .unpairedSource }
        refreshPlacementPenetrations()
        guard !placementPenetrationIDs.contains(balloonID) else { return .toolOutsideAssignedSide }
        let frame = MembranePose(balloon)
        var geometry: [UUID: ImportedDoublePressMembrane.ToolContact.Geometry] = [:]
        for id in tools {
            guard let object = workspaceObject(id), object.fixed, !object.isBalloon,
                  case let .imported(prop) = object.kind, prop.sceneResource?.sha256 != nil, let mesh = prop.rigidContact
            else { return .notReady }
            let pose = MembranePose(object)
            geometry[id] = .init(mesh: mesh, origin: frame.local(pose.origin), orientation: frame.rotation.inverse * pose.rotation)
        }
        var trial = ImportedDoublePressMembrane(toolIDs: tools, mesh: membrane, index: shell, jointOpenSupport: true)
        do { try prepare(&trial, chamber, geometry) }
        catch let issue as PairedWallExperiment.Rejection { return issue }
        catch { return .unpairedSource }
        importedDoublePresses[balloonID] = trial
        membraneMembershipRevision = UUID()
        schedulePlacementValidation()
        return nil
    }

    func canRemoveDoublePressTrial(for balloonID: UUID) -> Bool {
        _ = membraneMembershipRevision
        guard isPaused, let trial = importedDoublePresses[balloonID],
              importedMembraneSurfaces[balloonID] == nil,
              trial.toolIDs.allSatisfy({ workspaceObjectIgnoringPose($0) != nil }),
              trial.contacts.isEmpty, trial.finiteFaceContacts.isEmpty,
              trial.presses.values.allSatisfy({ $0.checkpoint == .rest }) else { return false }
        return !importedAirChamberIsSealed(for: balloonID)
    }

    func removeDoublePressTrial(for balloonID: UUID) -> Bool {
        guard canRemoveDoublePressTrial(for: balloonID) else { return false }
        refreshPlacementPenetrations()
        guard !placementPenetrationIDs.contains(balloonID) else { return false }
        // Leave the original resting membrane and both props in the scene.
        // Re-publish any direct shape that was parked during the double-press trial.
        importedDoublePresses.removeValue(forKey: balloonID)
        importedMembraneSurfaces[balloonID] = displayImportedSurface(on: balloonID)
        membraneMembershipRevision = UUID()
        membraneGeometryRevision = UUID()
        schedulePlacementValidation()
        return true
    }

    private static func isFiniteFixedPress(_ object: SceneObject) -> Bool {
        guard object.fixed, !object.isBalloon, case .imported(let model) = object.kind,
              model.sceneResource?.sha256 != nil, let mesh = model.rigidContact else { return false }
        return ImportedFinitePadContact(.init(mesh: mesh, origin: .zero,
            orientation: simd_quatd(angle: 0, axis: [1, 0, 0]))) != nil
    }

    func importedAirChamberIsSealed(for id: UUID) -> Bool {
        _ = membraneMembershipRevision
        if let prototype = importedDoublePresses[id] { return prototype.checkpoint.chamber != nil }
        return importedMembranes[id]?.checkpoint.chamber != nil
    }

    func importedAirState(for id: UUID) -> ImportedLocalMembrane.AirState? {
        _ = importedMembraneSurfaces[id]
        _ = membraneMembershipRevision
        if let prototype = importedDoublePresses[id] { return prototype.airState }
        return importedMembranes[id]?.airState
    }

    @discardableResult
    func setImportedAirChamberSealed(_ sealed: Bool, for id: UUID, requireJointTrial: Bool = false) -> Bool {
        guard var membrane = importedMembranes[id] else { return false }
        guard importedAirChamberIsSealed(for: id) != sealed else { return true }
        var jointTrialReady = false
        if sealed, requireJointTrial, let trial = importedDoublePresses[id], trial.usesOpenPadSupport {
            let liveTools = trial.toolIDs.compactMap { workspaceObject($0) }
            guard liveTools.count == trial.toolIDs.count else { return false }
            let finitePair = liveTools.count == 2 && liveTools.allSatisfy { Self.isFiniteFixedPress($0) }
            // Keep open V9 as the default. Only the explicit inspector transition
            // selects V10, and it must not silently change solver under load.
            if finitePair {
                guard trial.surface == nil, trial.contacts.isEmpty else { return false }
                jointTrialReady = true
            }
        }
        var chamber: DonutAirChamber?
        if sealed {
            guard case .imported(let model)? = workspaceObject(id)?.kind,
                  let geometry = model.localAirChamber() else { return false }
            chamber = geometry
        }

        if var prototype = importedDoublePresses[id] {
            guard !sealed || prototype.toolIDs.allSatisfy({ toolID in
                if case .imported(let tool)? = workspaceObject(toolID)?.kind {
                    return tool.sceneResource?.sha256 != nil
                }
                return unavailableResources.contains { $0.id == toolID && $0.resource?.sha256 != nil }
            }) else { return false }
            let protectPlacement = (sealed && prototype.usesOpenPadSupport) || (!sealed && prototype.usesJointSealedSupport)
            let oldPositions = protectPlacement ? prototype.collisionPositions : nil
            guard prototype.setAirChamber(chamber, useJointSupport: sealed && jointTrialReady) else { return false }
            if let oldPositions, oldPositions != prototype.collisionPositions,
               chamberSwitchIntroducesPenetration(balloonID: id, tools: prototype.toolIDs,
                   before: oldPositions, after: prototype.collisionPositions) { return false }
            importedDoublePresses[id] = prototype
        } else {
            guard membrane.setAirChamber(chamber) else { return false }
            importedMembranes[id] = membrane
        }
        if sealed {
            discardImportedSurfaceForce(for: id)
            clearImportedSurfaceSculptPick(on: id)
        }
        // Keep the viewport, markers and photography on the same post-switch surface.
        importedMembraneSurfaces[id] = displayImportedSurface(on: id)
        membraneMembershipRevision = UUID()
        membraneGeometryRevision = UUID()
        schedulePlacementValidation()
        return true
    }

    private func chamberSwitchIntroducesPenetration(balloonID: UUID, tools: [UUID], before: [Int: SIMD3<Float>],
                                              after: [Int: SIMD3<Float>]) -> Bool {
        guard let balloon = workspaceObject(balloonID), case .imported(let model) = balloon.kind,
              let shell = model.rigidContact else { return false }
        let frame = MembranePose(balloon)
        for id in tools {
            guard let object = workspaceObject(id), case .imported(let prop) = object.kind,
                  let shape = prop.rigidContact else { continue }
            let pose = MembranePose(object)
            let origin = frame.local(pose.origin)
            let rotation = frame.rotation.inverse * pose.rotation
            // Keep the live surface if a mode switch would turn a clean fit into a crossing.
            if shell.hasPlacementPenetration(with: shape, obstacleOrigin: origin, obstacleRotation: rotation, positions: after),
               !shell.hasPlacementPenetration(with: shape, obstacleOrigin: origin, obstacleRotation: rotation, positions: before) {
                return true
            }
        }
        return false
    }

    func importedMembraneCoverage(for id: UUID) -> (hasSolids: Bool, isComplete: Bool) {
        (membraneSolids[id] != nil, membraneSolids[id]?.isComplete ?? false)
    }

    /// The built-in balloon's earlier whole-body membrane, against convex imported solids only.
    /// It and the generic local press are alternatives on the same balloon.
    func canSetExperimentalMembrane(_ enabled: Bool, for id: UUID) -> Bool {
        _ = membraneMembershipRevision
        return !enabled || importedMembranes[id] == nil
    }

    func setExperimentalMembrane(_ enabled: Bool, for id: UUID) {
        guard let object = objects.first(where: { $0.id == id }), object.kind == .balloon,
              enabled != (membranes[id] != nil), canSetExperimentalMembrane(enabled, for: id) else { return }
        if enabled {
            // The whole-body membrane replaces the shell display; a sustained force waits parked.
            parkImportedSurfaceForce(for: id)
            if membranes.isEmpty {
                for candidate in objects {
                    if case .imported(let model) = candidate.kind { prepareMembranePlatform(candidate, model: model) }
                }
            }
            let membrane = ExperimentalMembrane(radius: Double(simd_reduce_min(object.size)) / 2, size: object.size)
            membranes[id] = membrane
            setMembraneSnapshot(membrane.snapshot(), for: id)
        } else {
            membranes.removeValue(forKey: id)
            setMembraneSnapshot(nil, for: id)
            if membranes.isEmpty {
                membraneSolids.removeAll()
                membranePlatformPoses.removeAll()
            }
            restoreParkedImportedSurfaceForce(for: id)
        }
        if enabled { clearImportedSurfaceSculptPick(on: id) }
        importedMembraneSurfaces[id] = displayImportedSurface(on: id)
        membraneGeometryRevision = UUID()
        membraneMembershipRevision = UUID()
        schedulePlacementValidation()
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

    private func rememberEditedPlatform(_ object: SceneObject) {
        if isPaused && preservesRestoredStep && membraneSolids[object.id] != nil {
            membranePlatformPoses[object.id] = MembranePose(object)
        }
        if !paused, !object.isBalloon, case .imported = object.kind {
            schedulePlacementValidation(roundAnchors: activeRoundAnchorIDs)
        }
        if object.isBalloon {
            if importedSurfaceAnchors[object.id] != nil {
                for tool in objects { prepareRoundPadRefinement(for: tool, only: object.id) }
            }
        } else {
            prepareRoundPadRefinement(for: object)
        }
    }

    private func takeMembranePlatforms(at poses: [SceneObject]) -> [MembranePlatform] {
        guard !membranes.isEmpty else { return [] }
        return poses.compactMap { object in
            guard let geometry = membraneSolids[object.id] else { return nil }
            let end = MembranePose(object)
            let start = membranePlatformPoses.updateValue(end, forKey: object.id) ?? end
            return MembranePlatform(id: object.id, motion: MembraneRigidMotion(start: start, end: end), solids: geometry.solids)
        }
    }

    /// Match the published held contact to this grab, not a previous grab of the same object.
    func heldDentGesture(for id: UUID) -> UInt64? {
        guard !paused, let tool = manipulatedID, let step = inflationSteps[id],
              step.pendingManipulation == tool, step.pendingManipulationSequence == manipulationSequence,
              step.shownProps.contains(where: { $0.id == tool && $0.mode == .held }) else { return nil }
        return manipulationSequence
    }

    func beginManipulation(for id: UUID) {
        guard let object = workspaceObject(id) else { return }
        manipulationSequence &+= 1
        manipulatedID = id
        manipulationStart = RigidPlacement(object)
        prepareRoundPadRefinement(for: object)
    }

    func endManipulation(for id: UUID) {
        guard manipulatedID == id else { return }
        manipulatedID = nil
        let start = manipulationStart
        manipulationStart = nil
        // Judge the released pose now rather than when the drag's rate limit would have.
        if placementValidationDeferred { runScheduledPlacementValidation() }
        // Drag frames reuse unchanged pair results. Judge a released, actually moved pose once
        // without them; a plain click or a cancelled drag leaves the placement as it was judged.
        if paused, let object = workspaceObject(id), start != RigidPlacement(object) {
            invalidateInflationRequests(involving: id)
            recheckPlacementWithoutReuse()
        }
    }

    func recheckPlacementWithoutReuse() {
        runningRoundPlacements.removeAll()
        validatedRigidPlacement = nil
        refreshPlacementPenetrations()
    }

    /// Plays character motions by displayed time. Animation is not physics (BX-03), so this runs while paused.
    func advanceMotionPlayback(by delta: Float) {
        guard documentOperationDepth == 0, delta.isFinite, delta > 0 else { return }
        vrm.advanceMotions(by: Double(delta))
    }

    func advance(by delta: Float) {
        guard !isPaused, documentOperationDepth == 0, delta.isFinite, delta > 0 else { return }
        validateRunningRoundAnchorPlacement()
        guard !isPaused else { return }
        vrm.advance(by: Double(delta))
        advanceInflations(by: delta)
        // Objects taken out of physics (BX-38) keep their pose and surface and are skipped
        // as bodies, obstacles, platforms and membranes alike.
        let outOfPhysics = Set(objects.lazy.filter { !$0.participatesInPhysics }.map(\.id))
        let activeBodies = objects.indices.filter {
            !objects[$0].fixed && objects[$0].id != manipulatedID && objects[$0].participatesInPhysics
        }
        // A force on a balloon without the local press steps on its own shell.
        let standaloneForces = importedSurfaceForces.compactMap { id, force in
            force.hasWork && importedMembranes[id] == nil && !outOfPhysics.contains(id) ? id : nil
        }
        guard !activeBodies.isEmpty || hasActiveMembranes || !standaloneForces.isEmpty else {
            simulationRemainder = 0
            return
        }

        simulationRemainder += min(delta, 12 * Self.step)
        guard simulationRemainder >= Self.step else { return }
        // The preview balloon has its own force/anchor solver. Released inflatables move with the
        // rigid step, which sees their actual walls and exchanges impulses with props on either side.
        let activeBalloons = activeBodies.filter { objects[$0].isBalloon && objects[$0].kind.roundOpenBalloon == nil }
        let hasFreeProp = activeBodies.contains { !objects[$0].isBalloon }
        let hasRigidMotion = activeBodies.count != activeBalloons.count
        let fixedObstacles = objects.filter {
            !$0.isBalloon && ($0.fixed || $0.id == manipulatedID) && $0.participatesInPhysics
        }
        let compliantBalloons = Set(membranes.keys).union(importedMembranes.keys).subtracting(outOfPhysics)
        // Props a denting wall carries (BB-D39) while still where its last step left them; one moved meanwhile (undo,
        // a pose typed in while paused) is the rigid step's again.
        let carried = Set(carriedProps.compactMap { id, prop in
            objects.first { $0.id == id }.map { stillCarried(prop, $0) } == true ? id : nil
        })
        let completeSolids = membraneSolids.compactMapValues { $0.isComplete ? $0.solids : nil }
            .filter { !outOfPhysics.contains($0.key) }
        var updated = objects
        var membraneChanged = false
        var pairedExperimentNeedsPause = false
        let drives = freeBalloonDrives(activeBalloons.map { objects[$0] })
        var wallForces: [UUID: OpenBalloonSurfaceForce.Resultant] = [:]
        for index in activeBodies {
            let object = updated[index]
            guard let balloon = object.kind.roundOpenBalloon, let air = object.inflation?.air,
                  let control = activeOpenSurfaceForce(for: object.id) else { continue }
            wallForces[object.id] = balloon.surfaceForceResultant(for: control, air: air)
        }
        metWalls = []

        while simulationRemainder >= Self.step && !pairedExperimentNeedsPause {
            let previous = membranes.isEmpty ? [] : updated
            for index in activeBalloons {
                let id = updated[index].id
                let exactImports = membranes[id] == nil ? [:] : completeSolids
                var drive = drives[id]
                if FreeBalloonDynamics.isDriven(updated[index], by: drive) {
                    // Read per step: the force advances below, in the same loop.
                    drive?.load = importedSurfaceForces[id]?.bodyLoad
                    FreeBalloonDynamics.integrate(&updated[index], step: Self.step, drive: drive)
                    let moved = updated[index]
                    PreviewPhysics.resolveContacts(&updated[index], obstacles: fixedObstacles, exactImports: exactImports)
                    FreeBalloonDynamics.touched(&updated[index], before: moved)
                } else {
                    PreviewPhysics.advance(&updated[index], step: Self.step, obstacles: fixedObstacles,
                                           exactImports: exactImports)
                }
            }
            if hasRigidMotion {
                // Props a denting wall carries move with its solve (BB-D39); here they stand.
                metWalls.formUnion(PropRigidDynamics.advance(&updated, step: Self.step, manipulatedID: manipulatedID,
                                                             compliantBalloonIDs: compliantBalloons,
                                                             heldIDs: carried.union(wrappedProps), wallForces: wallForces))
            }
            if !membranes.isEmpty {
                let platforms = takeMembranePlatforms(at: updated.filter(\.participatesInPhysics))
                for index in updated.indices {
                    let id = updated[index].id
                    guard !outOfPhysics.contains(id), var membrane = membranes[id] else { continue }
                    if previous[index].position != updated[index].position { membraneChanged = true }
                    membrane.advance(from: MembranePose(previous[index]), to: MembranePose(updated[index]),
                                     duration: Double(Self.step), platforms: platforms)
                    membranes[id] = membrane
                }
            }
            if !importedMembranes.isEmpty {
                let obstacles = hasFreeProp ? updated.filter { !$0.isBalloon && $0.participatesInPhysics } : fixedObstacles
                for object in updated where importedMembranes[object.id] != nil && object.participatesInPhysics {
                    advanceImportedMembrane(on: object, obstacles: obstacles)
                    if importedDoublePresses[object.id]?.pairedWallIssue != nil {
                        pairedExperimentNeedsPause = true
                    }
                    // The press as this step left it; its display waits for the frame's last step.
                    if importedSurfaceForces[object.id] != nil,
                       let pressed = importedMembranes[object.id]?.steppedExtent() {
                        // Real contact always solves first. A remote force may still
                        // run independently; the rigid-pad solver never sees it.
                        importedSurfaceForces[object.id]?.advance(by: Double(Self.step), paused: false,
                            allowsContactFootprint: { bounds, padding in
                                Self.openLayerIsSeparate(bounds, padding: padding, from: pressed,
                                                         on: object, obstacles: obstacles)
                            })
                    } else {
                        importedSurfaceForces[object.id]?.advance(by: Double(Self.step), paused: false)
                    }
                }
            }
            for id in standaloneForces {
                guard let object = updated.first(where: { $0.id == id }), surfaceForceShell(for: object) != nil
                else { continue }
                if case .imported(let model) = object.kind, model.isExactRoundNormalCarrier {
                    // Only the affected triangles plus their requested motion can block
                    // this preview; rest-shell placement is validated separately.
                    importedSurfaceForces[id]?.advance(by: Double(Self.step), paused: false,
                        allowsContactFootprint: { footprint, padding in
                            Self.roundForceAreaClear(footprint, padding: padding, on: object, among: updated)
                        })
                } else {
                    importedSurfaceForces[id]?.advance(by: Double(Self.step), paused: false)
                }
            }
            simulationRemainder -= Self.step
        }
        for (id, membrane) in membranes {
            let previous = membraneSurfaces[id]
            let snapshot = membrane.snapshot(reusing: previous)
            if previous?.displayMesh.positions != snapshot.displayMesh.positions { membraneChanged = true }
            setMembraneSnapshot(snapshot, for: id)
        }
        // Only the last step of a frame is shown, so displays are built once, here, after the steps.
        for id in Array(importedMembranes.keys) { importedMembranes[id]?.publishDisplay() }
        for id in Array(importedSurfaceForces.keys) where importedSurfaceForces[id]?.hasWork == true {
            importedSurfaceForces[id]?.publishSurface(unlessHidden: { bounds in
                forceDisplayIsHidden(on: id, bounds: bounds, at: updated)
            })
        }
        let importedSurfaces = currentImportedMembraneSurfaces(at: updated)
        var roundAnchorsNeedingValidation: Set<UUID> = []
        if importedSurfaces != importedMembraneSurfaces {
            roundAnchorsNeedingValidation = activeRoundAnchorIDs.filter {
                importedSurfaces[$0] != importedMembraneSurfaces[$0]
            }
            importedMembraneSurfaces = importedSurfaces
            membraneChanged = true
        }
        if membraneChanged { membraneGeometryRevision = UUID() }
        if hasFreeProp { keepInsidePropsClear(&updated) }
        if updated != objects { objects = updated }
        if pairedExperimentNeedsPause {
            // The experiment reports a distinct capability issue. Only the
            // existing geometric validation may mark actual penetration.
            isPaused = true
            refreshPlacementPenetrations()
        }
        if !roundAnchorsNeedingValidation.isEmpty {
            schedulePlacementValidation(roundAnchors: roundAnchorsNeedingValidation)
        }
    }

    /// A free prop inside an inflatable's wall that dents (BB-D52), which this frame's rigid step would leave across the
    /// wall shown by the test a pause applies (BX-23), stays where the frame found it, at rest. The step's contacts with
    /// the wall's inner side (BB-D48) do not hold a prop on every wall: on a Treble's or a Donut's a box come to rest was
    /// seen creeping across it. A move the step cannot resolve is not taken, as a character controller keeps the last
    /// pose clear of the world; a prop already across the wall when the frame began is left to the step.
    private func keepInsidePropsClear(_ updated: inout [SceneObject]) {
        for wall in updated where wall.participatesInPhysics {
            guard let balloon = wall.kind.roundOpenBalloon, balloon.dents, let air = wall.inflation?.air,
                  let surface = balloon.builtContactSurface(air: air) else { continue }
            let frame = MembranePose(wall)
            for index in updated.indices {
                let prop = updated[index]
                guard !prop.fixed, !prop.isBalloon, prop.id != manipulatedID, prop.participatesInPhysics,
                      let before = objects.first(where: { $0.id == prop.id }), MembranePose(before) != MembranePose(prop),
                      let shape = PropRigidDynamics.finitePlacementMesh(for: prop) else { continue }
                func crosses(_ object: SceneObject) -> Bool {
                    let pose = MembranePose(object)
                    return surface.hasPlacementPenetration(with: shape, obstacleOrigin: frame.local(pose.origin),
                                                           obstacleRotation: frame.rotation.inverse * pose.rotation)
                }
                guard crosses(prop), PropRigidDynamics.isInside(before, inflatable: wall), !crosses(before) else { continue }
                updated[index].position = before.position
                updated[index].rotationDegrees = before.rotationDegrees
                updated[index].velocity = .zero
                updated[index].angularVelocity = .zero
            }
        }
    }

    /// What drives each free balloon about to step (BX-33, BX-07): its sustained force, when one is
    /// authored with a load, and its enabled anchors. A balloon with neither keeps the preview fall.
    /// Balloons out of physics, fixed or held by a drag never reach here.
    private func freeBalloonDrives(_ balloons: [SceneObject]) -> [UUID: FreeBalloonDynamics.Drive] {
        var drives: [UUID: FreeBalloonDynamics.Drive] = [:]
        for balloon in balloons {
            let pushed = importedSurfaceForces[balloon.id]?.control.map { $0.load.value > 0 } == true
            let anchors = canSolveSurfaceAnchor(on: balloon.id) ? (importedSurfaceAnchors[balloon.id] ?? []).compactMap {
                anchor -> FreeBalloonDynamics.Anchor? in
                guard anchor.checkpoint.isEnabled else { return nil }
                return .init(localPoint: anchor.localMaterialPoint, worldTarget: anchor.checkpoint.worldTargetMetres)
            } : []
            guard pushed || !anchors.isEmpty else { continue }
            drives[balloon.id] = .init(load: nil, anchors: anchors)
        }
        return drives
    }

    /// Whether an authored force or sculpt area stays clear of the live press and of nearby props.
    /// A conforming press edits exactly the touched sheet and its rim, so its own extent (the bounds
    /// of its edited positions) is the test; the Donut's single patch is judged by its support sphere.
    private static func openLayerIsSeparate(_ footprint: ImportedRigidContact.Bounds, padding: SIMD3<Double>,
                                            from pressed: ImportedLocalMembrane.PressedExtent,
                                            on object: SceneObject, obstacles: [SceneObject]) -> Bool {
        switch pressed {
        case .edited(let pressed):
            let low = SIMD3<Double>(pressed.lower) - padding, high = SIMD3<Double>(pressed.upper) + padding
            let overlaps = simd_reduce_min(simd_min(SIMD3<Double>(footprint.upper) - low,
                                                    high - SIMD3<Double>(footprint.lower))) >= 0
            guard !overlaps else { return false }
        case .patch(let pressure):
            let radius = pressure.supportRadius + pressure.amplitude
            guard footprint.distanceSquared(to: pressure.anchor, padding: padding) > radius * radius else { return false }
        }
        let frame = MembranePose(object)
        // A prop out of physics (BX-38) is no obstacle, wherever a caller's placements come from.
        for obstacle in obstacles where !obstacle.isBalloon && obstacle.participatesInPhysics {
            guard case .imported(let model) = obstacle.kind, let root = model.rigidContact?.nodes.first else { continue }
            let tool = MembranePose(obstacle)
            let pose = ImportedRigidContact.Pose(position: frame.local(tool.origin),
                                                 orientation: frame.rotation.inverse * tool.rotation)
            if footprint.overlaps(root.bounds, transformedBy: pose, padding: padding) { return false }
        }
        return true
    }

    // This Round-only preview stops at possible outside contact. Its two
    // independently drawn walls are not an external collision solver.
    private static func roundForceAreaClear(_ area: ImportedRigidContact.Bounds, padding: SIMD3<Double>,
                                            on object: SceneObject, among placements: [SceneObject]) -> Bool {
        let frame = MembranePose(object)
        let low = SIMD3<Double>(area.lower), high = SIMD3<Double>(area.upper)
        let floorRadius = simd_dot(simd_abs(frame.rotation.inverse.act([0, 1, 0])), (high - low) / 2 + padding)
        guard frame.world((low + high) / 2).y > floorRadius else { return false }
        // Objects out of physics (BX-38) stop nothing.
        for other in placements where other.id != object.id && other.participatesInPhysics {
            let half = other.size / 2
            var bounds = ImportedRigidContact.Bounds(lower: -half, upper: half)
            if case .imported(let model) = other.kind, let actual = model.rigidContact?.nodes.first?.bounds { bounds = actual }
            let pose = MembranePose(other)
            if area.overlaps(bounds, transformedBy: .init(position: frame.local(pose.origin),
                    orientation: frame.rotation.inverse * pose.rotation), padding: padding) { return false }
        }
        return true
    }

    private func currentImportedMembraneSurfaces(at positions: [SceneObject]? = nil) -> [UUID: ImportedMembraneSurface] {
        var surfaces = importedMembranes.compactMapValues(\.surface)
        for (id, prototype) in importedDoublePresses { surfaces[id] = prototype.surface }
        for id in importedSurfaceForces.keys where importedSurfaceSculpts[id] == nil {
            surfaces[id] = displayImportedSurface(on: id, at: positions)
        }
        for id in importedSurfaceSculpts.keys {
            surfaces[id] = displayImportedSurface(on: id, at: positions)
        }
        for id in importedSurfaceAnchors.keys where importedSurfaceForces[id] == nil && importedSurfaceSculpts[id] == nil {
            surfaces[id] = displayImportedSurface(on: id, at: positions)
        }
        // A reused composition is only ever correct, but one for a balloon that shows nothing holds memory.
        for id in Array(displayCompositions.keys) where surfaces[id] == nil { displayCompositions.removeValue(forKey: id) }
        return surfaces
    }

    /// The last composed layers of a balloon's display and the surfaces they were composed from.
    /// Every layer keeps its surface, edit storage included, until it publishes a change, so a tick
    /// that finds the same surfaces reuses the composition: no rebuilding a large pressed surface,
    /// and the scene's comparison sees the same storage without reading its edits.
    private struct DisplayComposition {
        struct Layers {
            let sources: [ImportedMembraneSurface?]
            let result: ImportedMembraneSurface?
        }

        struct Pinned {
            let base: ImportedMembraneSurface?
            let anchors: [ImportedSurfaceAnchor.Checkpoint]
            let targets: [SIMD3<Double>]
            let result: ImportedMembraneSurface?
        }

        var layers: Layers?
        var pinned: Pinned?
    }

    @ObservationIgnored private var displayCompositions: [UUID: DisplayComposition] = [:]

    /// The open layers composed from `sources`, reusing the last composition of the same surfaces.
    private func composedLayers(on id: UUID, from sources: [ImportedMembraneSurface?],
                                _ compose: () -> ImportedMembraneSurface?) -> ImportedMembraneSurface? {
        if let last = displayCompositions[id]?.layers, last.sources.count == sources.count,
           zip(last.sources, sources).allSatisfy({ ImportedMembraneSurface.isSamePublication($0, $1) }) {
            return last.result
        }
        let result = compose()
        displayCompositions[id, default: .init()].layers = .init(sources: sources, result: result)
        return result
    }

    private func displayImportedSurface(on id: UUID, at positions: [SceneObject]? = nil) -> ImportedMembraneSurface? {
        let base = unanchoredImportedSurface(on: id, at: positions)
        let enabled = (importedSurfaceAnchors[id] ?? []).filter(\.checkpoint.isEnabled)
        guard !enabled.isEmpty, canSolveSurfaceAnchor(on: id),
              let object = (positions ?? objects).first(where: { $0.id == id }) else { return base }
        let pose = MembranePose(object)
        let targets = enabled.map { pose.local($0.checkpoint.worldTargetMetres) }
        let checkpoints = enabled.map(\.checkpoint)
        let pinned: ImportedMembraneSurface?
        if let last = displayCompositions[id]?.pinned, last.anchors == checkpoints, last.targets == targets,
           ImportedMembraneSurface.isSamePublication(last.base, base) {
            pinned = last.result
        } else {
            // Each anchor reads the surface the previous ones left, so where anchored parts overlap
            // the later anchor's point is the one held exactly.
            var surface = base
            for (anchor, target) in zip(enabled, targets) { surface = anchor.surface(over: surface, localTarget: target) }
            pinned = surface
            displayCompositions[id, default: .init()].pinned = .init(base: base, anchors: checkpoints,
                                                                     targets: targets, result: pinned)
        }
        // A held pad belongs to a balloon with exactly one anchor, which is then the enabled one.
        guard let support = roundPadSupports[id], enabled.count == 1, let target = targets.first else { return pinned }
        if let refined = support.refined, refined.basis.target != target { return pinned }
        var edits: [Int: ImportedMembraneSurface.VertexEdit] = [:]
        for edit in pinned?.edits ?? [] { edits[edit.index] = edit }
        for edit in support.edits { edits[edit.index] = edit }
        return ImportedMembraneSurface(anchor: pinned?.anchor ?? .zero,
            amplitude: max(pinned?.amplitude ?? 0, support.amplitude), supportRadius: pinned?.supportRadius ?? 0,
            edits: edits.values.sorted { $0.index < $1.index }, authoringLayers: pinned?.authoringLayers ?? [],
            roundPad: support.refined?.composed(over: pinned?.edits ?? []))
    }

    /// Whether a force display with these bounds is hidden under its balloon's press at these placements,
    /// as `unanchoredImportedSurface` decides. A frame leaves such a display unbuilt.
    private func forceDisplayIsHidden(on id: UUID, bounds: ImportedRigidContact.Bounds,
                                      at placements: [SceneObject]) -> Bool {
        if importedDoublePresses[id] != nil { return true }
        guard let membrane = importedMembranes[id], let pressed = membrane.pressedExtent else { return false }
        guard membrane.checkpoint.chamber == nil, let object = placements.first(where: { $0.id == id }) else { return true }
        return !Self.openLayerIsSeparate(bounds, padding: .zero, from: pressed, on: object, obstacles: placements)
    }

    /// The force on a balloon, its display built: one left unbuilt while hidden is built once, here,
    /// for a caller about to show it. The display does not depend on placements.
    private func builtForce(on id: UUID) -> ImportedSurfaceForce? {
        if importedSurfaceForces[id]?.hasUnbuiltDisplay == true { importedSurfaceForces[id]?.buildDisplay() }
        return importedSurfaceForces[id]
    }

    private func unanchoredImportedSurface(on id: UUID, at positions: [SceneObject]? = nil) -> ImportedMembraneSurface? {
        if let double = importedDoublePresses[id] { return double.surface }
        var force = importedSurfaceForces[id]
        let sculpt = importedSurfaceSculpts[id]
        if let pressure = importedMembranes[id]?.surface, let pressed = importedMembranes[id]?.pressedExtent {
            let placements = positions ?? objects
            guard importedMembranes[id]?.checkpoint.chamber == nil,
                  let object = placements.first(where: { $0.id == id }) else { return pressure }

            var shownForce: ImportedMembraneSurface?
            var shownSculpt: ImportedMembraneSurface?
            var shownForceBounds: ImportedRigidContact.Bounds?
            // A force has bounds exactly when it has a display; the display is read only once shown.
            if let bounds = force?.displayedBounds,
               Self.openLayerIsSeparate(bounds, padding: .zero, from: pressed, on: object, obstacles: placements),
               let surface = builtForce(on: id)?.surface {
                shownForce = surface
                shownForceBounds = bounds
            }
            if let sculpt, canDisplayImportedSculpt(on: id),
               Self.openLayerIsSeparate(sculpt.layer.bounds, padding: .zero, from: pressed,
                                        on: object, obstacles: placements) {
                let bounds = sculpt.layer.bounds
                // Keep the pressure and existing force display unchanged. A
                // conflicting sculpt stays authored, but is not shown on this frame.
                let overlapsForce = shownForceBounds.map {
                    simd_reduce_min($0.upper - bounds.lower) >= 0 &&
                        simd_reduce_min(bounds.upper - $0.lower) >= 0
                } ?? false
                if !overlapsForce { shownSculpt = sculpt.layer.surface }
            }
            // Append the independent edits without changing their normals or
            // the actual pressure anchor, amplitude and support radius.
            guard shownForce != nil || shownSculpt != nil else { return pressure }
            return composedLayers(on: id, from: [pressure, shownForce, shownSculpt]) {
                var edits = pressure.edits
                var authoringLayers: ImportedMembraneSurface.AuthoringLayers = []
                if let shownForce {
                    edits += shownForce.edits
                    authoringLayers.insert(.force)
                }
                if let shownSculpt {
                    edits += shownSculpt.edits
                    authoringLayers.insert(.sculpt)
                }
                return ImportedMembraneSurface(anchor: pressure.anchor, amplitude: pressure.amplitude,
                                               supportRadius: pressure.supportRadius, edits: edits,
                                               authoringLayers: authoringLayers)
            }
        }
        if force?.geometryIdentity.isRoundNormalAsset == true, let visible = force?.displayedBounds {
            let placements = positions ?? objects
            if let object = placements.first(where: { $0.id == id }),
               !Self.roundForceAreaClear(visible, padding: .zero, on: object, among: placements) { force = nil }
        }
        if force != nil { force = builtForce(on: id) }
        // Static authored shape is parked, not discarded, during incompatible
        // rigid pad or sealed membrane operation and while the object is free.
        guard let sculpt, canDisplayImportedSculpt(on: id) else { return force?.surface }
        // The force's display moves with its published surface; the leading nil keeps this
        // composition apart from one over a press.
        if let force {
            return composedLayers(on: id, from: [nil, force.surface, sculpt.layer.surface]) {
                force.display(over: sculpt.layer)
            }
        }
        return sculpt.layer.surface
    }

    private func advanceImportedMembrane(on object: SceneObject, obstacles: [SceneObject]) {
        if var prototype = importedDoublePresses[object.id] {
            var contacts: [UUID: ImportedDoublePressMembrane.ToolContact] = [:]
            var geometries: [UUID: ImportedDoublePressMembrane.ToolContact.Geometry] = [:]
            let frame = MembranePose(object)
            // Both pad queries see the same pre-step combined surface.
            for obstacle in obstacles where obstacle.fixed && prototype.toolIDs.contains(obstacle.id) {
                guard case .imported(let prop) = obstacle.kind, let toolMesh = prop.rigidContact else { continue }
                let tool = MembranePose(obstacle)
                let geometry = ImportedDoublePressMembrane.ToolContact.Geometry(mesh: toolMesh, origin: frame.local(tool.origin),
                    orientation: frame.rotation.inverse * tool.rotation)
                geometries[obstacle.id] = geometry
                if prototype.usesObliqueWallExperiment { continue }
                let loadedPatch = prototype.presses[obstacle.id]?.loadedPressPatch
                if let hit = importedMembraneContact(on: object, with: obstacle, loadedPatch: loadedPatch) {
                    contacts[obstacle.id] = .init(witness: hit, supportRadius: 0.75 * Double(simd_reduce_min(obstacle.size)),
                                                  geometry: geometry)
                }
            }
            prototype.advance(contacts: contacts, geometries: geometries, by: Double(Self.step))
            importedDoublePresses[object.id] = prototype
            return
        }
        guard importedMembranes[object.id] != nil, let shell = Self.balloonShell(for: object) else { return }
        if importedMembranes[object.id]?.conforms == true {
            // Every prop near the shell presses with its own finite triangles, in the balloon's frame.
            let frame = MembranePose(object)
            let tools = obstacles.compactMap { obstacle -> ImportedSheetPress.Tool? in
                guard !obstacle.isBalloon, let shape = Self.pressShape(for: obstacle)?.shape else { return nil }
                let pose = MembranePose(obstacle)
                return .init(id: obstacle.id, shape: shape, origin: frame.local(pose.origin),
                             rotation: frame.rotation.inverse * pose.rotation)
            }
            // In place: a copy would duplicate the press's per-vertex arrays every step.
            importedMembranes[object.id]?.advance(tools: tools, by: Double(Self.step))
            return
        }
        guard var membrane = importedMembranes[object.id] else { return }
        let loadedPatch = membrane.loadedPressPatch
        let bearingBalloon: (modelID: UUID, pose: MembranePose)?
        if loadedPatch != nil, membrane.checkpoint.chamber == nil, importedSurfaceAnchors[object.id] == nil,
           object.fixed, manipulatedID != object.id {
            bearingBalloon = (shell.modelID, MembranePose(object))
        } else {
            bearingBalloon = nil
        }
        var press: ImportedRigidContact.SurfaceContact?
        var pressingTool: ImportedSheetPress.State.Contact?
        var supportRadius: Double = 0
        var staticBearing: ImportedLocalMembrane.StaticBearing?
        let frame = MembranePose(object)
        for obstacle in obstacles {
            let key: ImportedLocalMembrane.StaticBearing.Key?
            if let bearingBalloon, obstacle.fixed, manipulatedID != obstacle.id, let tool = Self.pressShape(for: obstacle) {
                key = .init(balloonModelID: bearingBalloon.modelID, balloonPose: bearingBalloon.pose,
                            toolID: obstacle.id, toolModelID: tool.modelID, toolPose: MembranePose(obstacle))
            } else {
                key = nil
            }
            let hit: ImportedRigidContact.SurfaceContact?
            if let key, let cached = membrane.staticBearing, cached.key == key {
                hit = cached.contact
            } else {
                hit = importedMembraneContact(on: object, with: obstacle, loadedPatch: loadedPatch)
            }
            guard let contact = hit, contact.contact.depth > (press?.contact.depth ?? -.infinity) else { continue }
            press = contact
            let pose = MembranePose(obstacle)
            pressingTool = .init(tool: obstacle.id, origin: frame.local(pose.origin),
                                 rotation: (frame.rotation.inverse * pose.rotation).vector, clearanceMetres: nil)
            supportRadius = 0.75 * Double(simd_reduce_min(obstacle.size))
            // Keep only the winning zero-depth support. Other props still compete in scene order.
            if let key, contact.contact.depth == 0, contact.usesDeformedTriangle {
                staticBearing = .init(key: key, contact: contact)
            } else {
                staticBearing = nil
            }
        }
        membrane.staticBearing = staticBearing
        membrane.advance(contact: press, supportRadius: supportRadius, by: Double(Self.step), tool: pressingTool)
        importedMembranes[object.id] = membrane
    }

    /// The finite triangle shape a prop presses with: an imported prop's own mesh, or the
    /// preset sphere and box at their size. Its identity keys the static-bearing cache.
    static func pressShape(for obstacle: SceneObject) -> (shape: ImportedRigidContact, modelID: UUID)? {
        switch obstacle.kind {
        case .imported(let prop): prop.rigidContact.map { ($0, prop.id) }
        case .sphere, .box: PresetPressShapes.shape(for: obstacle).map { ($0, obstacle.id) }
        default: nil
        }
    }

    func importedMembraneContact(on object: SceneObject, with obstacle: SceneObject,
                                 loadedPatch: ImportedRigidContact.LoadedPressPatch? = nil) -> ImportedRigidContact.SurfaceContact? {
        guard let membrane = importedMembranes[object.id], !obstacle.isBalloon,
              let shape = Self.balloonShell(for: object)?.surface.index,
              let toolMesh = Self.pressShape(for: obstacle)?.shape else { return nil }
        let pose = MembranePose(object)
        let tool = MembranePose(obstacle)
        var positions = importedDoublePresses[object.id]?.collisionPositions ?? membrane.collisionPositions
        if canSolveSurfaceAnchor(on: object.id) {
            for anchor in importedSurfaceAnchors[object.id] ?? [] {
                positions = anchor.collisionPositions(over: positions,
                    localTarget: pose.local(anchor.checkpoint.worldTargetMetres))
            }
        }
        return shape.exteriorContact(with: toolMesh, obstacleOrigin: pose.local(tool.origin),
                                     obstacleRotation: pose.rotation.inverse * tool.rotation,
                                     positions: positions, loadedPatch: loadedPatch)
    }
}

extension SceneState {
    // Runtime inputs whose identity, availability or prepared geometry cannot be
    // reconstructed by a file bookmark alone during a live editing session.
    struct HistoryState {
        fileprivate let projectPreview: SavedProjectPreview
        fileprivate let objects: [SceneObject]
        fileprivate let missing: [SceneDocument.Object]
        fileprivate let missingBodies: [UUID: SceneDocument.Checkpoint.Body]
        fileprivate let missingOpenWalls: [UUID: SceneDocument.Checkpoint.OpenWall]
        fileprivate let missingMembranes: [UUID: ImportedLocalMembrane.Checkpoint]
        fileprivate let missingDoublePresses: [UUID: ImportedDoublePressMembrane.Checkpoint]
        fileprivate let missingSurfaceForces: [UUID: ImportedSurfaceForce.Checkpoint]
        fileprivate let missingSurfaceSculpts: [UUID: ImportedSurfaceSculpt.Checkpoint]
        fileprivate let missingSurfaceAnchors: [UUID: [ImportedSurfaceAnchor.Checkpoint]]
        fileprivate let missingProps: Set<UUID>
        fileprivate let requiredResources: Set<UUID>
        fileprivate let order: [UUID]
        fileprivate let selection: UUID?
        fileprivate let listSelectionIDs: Set<UUID>
        fileprivate let missingSelection: UUID?
        fileprivate let tool: TransformTool
        fileprivate let cameraViews: [SceneDocument.CameraView]
        fileprivate let selectedCameraViewID: String?
        fileprivate let membranes: [UUID: ExperimentalMembrane]
        fileprivate let importedMembranes: [UUID: ImportedLocalMembrane]
        fileprivate let doublePresses: [UUID: ImportedDoublePressMembrane]
        fileprivate let openSurfaceForces: [UUID: OpenBalloonSurfaceForce]
        fileprivate let surfaceForces: [UUID: ImportedSurfaceForce]
        fileprivate let parkedSurfaceForces: [UUID: ImportedSurfaceForce.Checkpoint]
        fileprivate let surfaceSculpts: [UUID: ImportedSurfaceSculpt]
        fileprivate let surfaceAnchors: [UUID: [ImportedSurfaceAnchor]]
        fileprivate let roundPadSupports: [UUID: RoundPadSupport]
        fileprivate let unresolvedRoundHeldPads: [UUID: RoundHeldPadState]
        fileprivate let solids: [UUID: (solids: [MembraneSolid], isComplete: Bool)]
        fileprivate let platforms: [UUID: MembranePose]
        fileprivate let avatars: VRMPhotoStage.HistoryState
        fileprivate let retainsStep: Bool
        fileprivate let remainder: Float
        /// The wall each inflatable balloon shows (BB-D52): its `OpenBalloon` is shared by every step, its dent is not.
        fileprivate let openWalls: [UUID: OpenBalloon.ShownWall]
        fileprivate let carriedProps: [UUID: CarriedProp]
        fileprivate let uncarried: [UUID: UUID]
        fileprivate let metWalls: Set<UUID>

        // The document handles solver values, editable poses, camera and configuration.
        func sharesMotionTimelines(with other: Self) -> Bool {
            avatars.sharesMotionTimelines(with: other.avatars)
        }

        func hasSameRuntimeDisposition(as other: Self) -> Bool {
            (projectPreview === other.projectPreview || projectPreview.bytes == other.projectPreview.bytes) &&
                missing == other.missing && requiredResources == other.requiredResources &&
                sameObliqueRuntime(as: other) && platforms == other.platforms && order == other.order &&
                selection == other.selection && listSelectionIDs == other.listSelectionIDs &&
                missingSelection == other.missingSelection && tool == other.tool &&
                avatars.hasSameRuntimeDisposition(as: other.avatars) && retainsStep == other.retainsStep &&
                missingDoublePresses == other.missingDoublePresses &&
                openSurfaceForces == other.openSurfaceForces && missingSurfaceForces == other.missingSurfaceForces && parkedSurfaceForces == other.parkedSurfaceForces &&
                missingSurfaceSculpts == other.missingSurfaceSculpts &&
                missingSurfaceAnchors == other.missingSurfaceAnchors &&
                surfaceAnchors.mapValues { $0.map(\.checkpoint) } == other.surfaceAnchors.mapValues { $0.map(\.checkpoint) } &&
                roundPadSupports == other.roundPadSupports && unresolvedRoundHeldPads == other.unresolvedRoundHeldPads &&
                doublePresses.mapValues(\.checkpoint) == other.doublePresses.mapValues(\.checkpoint)
        }

        private func sameObliqueRuntime(as other: Self) -> Bool {
            true
        }
    }

    func historyState() -> HistoryState {
        HistoryState(projectPreview: projectPreview, objects: objects,
                     missing: unavailableResources, missingBodies: unavailableBodies, missingOpenWalls: unavailableOpenWalls,
                     missingMembranes: unavailableImportedMembranes, missingDoublePresses: unavailableImportedDoublePresses,
                     missingSurfaceForces: unavailableImportedSurfaceForces,
                     missingSurfaceSculpts: unavailableImportedSurfaceSculpts,
                     missingSurfaceAnchors: unavailableImportedSurfaceAnchors, missingProps: unavailableImportedMembraneProps,
                     requiredResources: requiredPhysicsResources, order: documentOrder,
                     selection: selection, listSelectionIDs: listSelectionIDs, missingSelection: unavailableSelection,
                     tool: transformTool, cameraViews: cameraViews, selectedCameraViewID: selectedCameraViewID,
                     membranes: membranes, importedMembranes: importedMembranes, doublePresses: importedDoublePresses,
                     openSurfaceForces: openSurfaceForces, surfaceForces: importedSurfaceForces, parkedSurfaceForces: parkedImportedSurfaceForces,
                     surfaceSculpts: importedSurfaceSculpts,
                     surfaceAnchors: importedSurfaceAnchors, roundPadSupports: roundPadSupports,
                     unresolvedRoundHeldPads: unresolvedRoundHeldPads,
                     solids: membraneSolids, platforms: membranePlatformPoses,
                     avatars: vrm.historyState(),
                     retainsStep: preservesRestoredStep, remainder: simulationRemainder,
                     openWalls: Dictionary(uniqueKeysWithValues: objects.compactMap { object in
                         object.kind.roundOpenBalloon.map { (object.id, $0.shownWall) }
                     }), carriedProps: carriedProps, uncarried: uncarried, metWalls: metWalls)
    }

    func restoreHistory(_ state: HistoryState, camera: WorkspaceCamera, preservingVRMForceDraft: Bool = false) {
        deferredRoundPadChecks.removeAll()
        let forceDraft = preservingVRMForceDraft ? vrmForceDraft : nil
        let draftPose = forceDraft.flatMap { vrm.subject(withID: $0.actor)?.poseID }
        let draftBaseForce = forceDraft.flatMap { vrm.localSpringForce(for: $0.actor) }
        vrmForceDraft = nil
        // Enter the same paused boundary used to reopen a physical checkpoint. The
        // ordinary pause setter intentionally resets timing and collision sweeps.
        paused = true
        manipulatedID = nil
        preservesRestoredStep = true
        simulationRemainder = state.remainder
        let oldKinds = Dictionary(uniqueKeysWithValues: objects.map { ($0.id, $0.kind) })
        if state.objects.contains(where: { item in oldKinds[item.id].map { $0 != item.kind } ?? false }) {
            viewportRevision = UUID()
        }
        for object in objects where object.inflation != nil { cancelInflationRequest(for: object) }
        objects = state.objects
        // An inflatable balloon shows the wall it showed then, wrapping or dented by its props as they stood (BB-D52);
        // a request made for the state left is not shown.
        for object in objects {
            guard let balloon = object.kind.roundOpenBalloon else { continue }
            balloon.restore(state.openWalls[object.id] ?? .init(dent: nil, key: nil))
        }
        carriedProps = state.carriedProps
        uncarried = state.uncarried
        metWalls = state.metWalls
        wrappedProps.removeAll()
        unavailableResources = state.missing
        unavailableBodies = state.missingBodies
        unavailableOpenWalls = state.missingOpenWalls
        unavailableImportedMembranes = state.missingMembranes
        unavailableImportedDoublePresses = state.missingDoublePresses
        unavailableImportedMembraneProps = state.missingProps
        requiredPhysicsResources = state.requiredResources
        documentOrder = state.order
        openedDocumentRevision = UUID()
        projectPreview = state.projectPreview
        vrm.applyHistory(state.avatars)
        selection = state.selection
        if let forceDraft, let draftPose, selection == forceDraft.actor,
           vrm.subject(withID: forceDraft.actor)?.poseID == draftPose,
           vrm.localSpringForce(for: forceDraft.actor) == draftBaseForce {
            vrmForceDraft = forceDraft
        }
        listSelectionIDs = state.listSelectionIDs
        unavailableSelection = state.missingSelection
        transformTool = state.tool
        cameraViews = state.cameraViews
        membranes = state.membranes
        importedMembranes = state.importedMembranes
        importedDoublePresses = state.doublePresses
        pendingSurfaceForcePick = nil
        openSurfaceForces = state.openSurfaceForces
        pendingOpenSurfaceForcePick = nil
        importedSurfaceForces = state.surfaceForces
        parkedImportedSurfaceForces = state.parkedSurfaceForces
        unavailableImportedSurfaceForces = state.missingSurfaceForces
        importedSurfaceSculpts = state.surfaceSculpts
        unavailableImportedSurfaceSculpts = state.missingSurfaceSculpts
        importedSurfaceAnchors = state.surfaceAnchors
        roundPadSupports = state.roundPadSupports
        unresolvedRoundHeldPads = state.unresolvedRoundHeldPads
        unavailableImportedSurfaceAnchors = state.missingSurfaceAnchors
        pendingSurfaceSculptPick = nil
        importedSurfaceSculptRevision = UUID()
        importedSurfaceForceRevision = UUID()
        importedSurfaceAnchorRevision = UUID()
        membraneSolids = state.solids
        membranePlatformPoses = state.platforms
        // Rebuild the visible Heart mesh from its original binding and saved points.
        // Keeping this derived mesh for every advancing step would pin every frame.
        replaceMembraneSnapshots(membranes.mapValues { $0.snapshot() })
        importedMembraneSurfaces = currentImportedMembraneSurfaces()
        membraneMembershipRevision = UUID()
        membraneGeometryRevision = UUID()
        simulationClockRevision = UUID()
        setViewCamera(camera)
        selectedCameraViewID = state.selectedCameraViewID
        // A refinement for the same Round, pad, footprint and anchor stays valid across undo and redo.
        var placed: Set<UUID> = []
        for object in objects { placed.formUnion(prepareRoundPadRefinement(for: object)) }
        for id in roundPadPreparations.keys where !placed.contains(id) { discardRoundPadPreparations(involving: id) }
    }

    func finishHistoryRestore(_ state: HistoryState, requestedPause: Bool, placementBlocked: Bool) {
        // revalidatePlacementAfterHistoryRestore has just judged this pose; do not judge it again.
        guard !placementBlocked && physicsHold?.blocksResume != true else { return }
        if requestedPause {
            preservesRestoredStep = state.retainsStep
        } else if paused {
            applyPause(false)
        }
    }

    func beginDocumentOperation() { documentOperationDepth += 1 }
    func endDocumentOperation() {
        documentOperationDepth = max(0, documentOperationDepth - 1)
        guard documentOperationDepth == 0 else { return }
        simulationClockRevision = UUID()
    }

    /// `holdingPlayback` builds the project as the unsaved-changes checks read it: a playing motion stands at its
    /// time and springs from when play started or the project was last saved. Saves write the current frame.
    func makeProjectDocument(photography: PhotoBackground, panelLayout: WorkspacePanelActions.Layout? = nil,
                             holdingPlayback: Bool = false) throws -> SceneDocument {
        try makeDocument(photography: photography.makeDocumentPhotography(), includingCheckpoint: true,
                         photoConfiguration: photography.makeDocumentConfiguration(), panelLayout: panelLayout,
                         holdingPlayback: holdingPlayback)
    }

    /// After a save, a playing motion counts as unchanged until it is paused on another frame or edited.
    func rememberSavedPlayback(of document: SceneDocument) {
        vrm.rememberSavedPlayback(document.avatars)
    }

    func makeHistoryDocument(photography: PhotoBackground, panelLayout: WorkspacePanelActions.Layout?) throws -> SceneDocument {
        // The full private runtime is carried by HistoryState, not this
        // in-memory configuration/photo/panel comparison representation.
        try assembleDocument(photography: photography.makeDocumentPhotography(), includingCheckpoint: true,
            photoConfiguration: photography.makeDocumentConfiguration(), panelLayout: panelLayout)
    }

    func makeDocument(photography: SceneDocument.Photography? = nil, includingCheckpoint: Bool = false,
                      photoConfiguration: SceneDocument.PhotoConfiguration? = nil,
                      panelLayout: WorkspacePanelActions.Layout? = nil, holdingPlayback: Bool = false) throws -> SceneDocument {
        let obliqueTrials = importedDoublePresses.filter { $0.value.usesObliqueWallExperiment }
        let hasUnavailableOblique = unavailableImportedDoublePresses.values.contains(where: \.hasObliqueWall)
        let cannotSave = PhotoCheckError("斜向双壁当前没有可完整保存的已验证持压状态。请保留工作区；不会写出缺失形变的文件。")
        guard includingCheckpoint || (obliqueTrials.isEmpty && !hasUnavailableOblique) else { throw cannotSave }
        let obliqueCheckpoints: [UUID: ImportedDoublePressMembrane.Checkpoint] = [:]
        return try assembleDocument(photography: photography, includingCheckpoint: includingCheckpoint,
                                    photoConfiguration: photoConfiguration, panelLayout: panelLayout,
                                    obliqueCheckpoints: obliqueCheckpoints, includesHeldPadPayload: includingCheckpoint,
                                    holdingPlayback: holdingPlayback)
    }

    private func assembleDocument(photography: SceneDocument.Photography?, includingCheckpoint: Bool,
                                  photoConfiguration: SceneDocument.PhotoConfiguration?,
                                  panelLayout: WorkspacePanelActions.Layout?,
                                  obliqueCheckpoints: [UUID: ImportedDoublePressMembrane.Checkpoint] = [:],
                                  includesHeldPadPayload: Bool = false, holdingPlayback: Bool = false) throws -> SceneDocument {
        let placed: [SceneDocument.Object] = try objects.map { object in
            let kind: SceneDocument.Object.Kind
            var resource: SceneDocument.Resource?
            var scale: Float?
            switch object.kind {
            case .balloon:
                kind = .balloon
                if object.presetBalloonScale != 1 { scale = object.presetBalloonScale }
            case .sphere: kind = .sphere
            case .box: kind = .box
            case .imported(let model):
                kind = object.importedAsBalloon ? .usdBalloon : .usdProp
                if model.scale != 1 { scale = model.scale }
                guard let reference = model.sceneResource else {
                    throw PhotoCheckError("无法保存「\(object.name)」的原文件引用，请重新导入该模型。")
                }
                resource = reference
            case .roundOpen(let balloon):
                kind = .roundOpenBalloon
                resource = balloon.resource
                if balloon.scale != 1 { scale = balloon.scale }
            case .vrm:
                throw SceneDocument.DocumentError.invalidContents
            }
            return SceneDocument.Object(id: object.id, kind: kind, name: object.name,
                                        position: object.position, rotationDegrees: object.rotationDegrees,
                                        size: object.size, fixed: object.fixed,
                                        isPhotographySet: object.isPhotographySet, resource: resource,
                                        physicsOff: object.physicsEnabled ? nil : true, inflation: object.inflation,
                                        scale: scale, crystalBalloonDefault: object.usesCrystalBalloonDefault ? true : nil)
        }
        let records = inDocumentOrder(placed + unavailableResources, id: \.id)
        let avatars = try vrm.makeDocumentAvatars(includingCheckpoint: includingCheckpoint, holdingPlayback: holdingPlayback)
        let selectedID = (selection ?? unavailableSelection).flatMap { id in
            records.contains(where: { $0.id == id }) || vrm.contains(id) ? id : nil
        }
        let checkpoint = includingCheckpoint ? makeCheckpoint(records: records,
            photoConfiguration: photoConfiguration, panelLayout: panelLayout, obliqueCheckpoints: obliqueCheckpoints,
            includesHeldPadPayload: includesHeldPadPayload) : nil
        return SceneDocument(objects: records, selectedID: selectedID, isPaused: isPaused,
                             camera: SceneDocument.Camera(editorCamera, includeObservationPivot: true),
                             photography: photography, avatars: avatars, activeAvatarID: vrm.activeID,
                             checkpoint: checkpoint, cameraViews: cameraViews, selectedCameraViewID: selectedCameraViewID)
    }

    private func makeCheckpoint(records: [SceneDocument.Object], photoConfiguration: SceneDocument.PhotoConfiguration?,
                                panelLayout: WorkspacePanelActions.Layout?,
                                obliqueCheckpoints: [UUID: ImportedDoublePressMembrane.Checkpoint],
                                includesHeldPadPayload: Bool) -> SceneDocument.Checkpoint {
        let live = Dictionary(uniqueKeysWithValues: objects.map { ($0.id, $0) })
        let bodies = records.filter { !$0.fixed }.map { record in
            if let saved = unavailableBodies[record.id] { return saved }
            let object = live[record.id]
            // A free balloon turns only under its own force or anchors; at rest it writes what earlier versions wrote.
            let spin = record.kind.isBalloon ? (object?.angularVelocity).flatMap { $0 == .zero ? nil : $0 }
                : object?.angularVelocity
            return SceneDocument.Checkpoint.Body(objectID: record.id, velocity: object?.velocity ?? .zero,
                angularVelocity: spin)
        }
        let savedMembranes = records.compactMap { record in
            membranes[record.id].map { SceneDocument.Checkpoint.Membrane(objectID: record.id, state: $0.checkpoint) }
        }
        let platforms = records.compactMap { record -> SceneDocument.Checkpoint.Platform? in
            guard var pose = membranePlatformPoses[record.id] else { return nil }
            if isPaused && !preservesRestoredStep, let object = live[record.id] { pose = MembranePose(object) }
            return SceneDocument.Checkpoint.Platform(objectID: record.id, origin: pose.origin, rotation: pose.rotation.vector)
        }
        var imported: [SceneDocument.Checkpoint.ImportedMembrane] = []
        var doublePresses: [SceneDocument.Checkpoint.ImportedDoublePress] = []
        for record in records {
            let liveDouble = importedDoublePresses[record.id]
            let diskCompatible = liveDouble?.usesObliqueWallExperiment == true ? nil : liveDouble?.checkpoint
            if let saved = obliqueCheckpoints[record.id] ?? diskCompatible ?? unavailableImportedDoublePresses[record.id],
               saved.containsPersistentTrial {
                doublePresses.append(.init(objectID: record.id, state: saved))
            } else if let saved = importedMembranes[record.id]?.persistentCheckpoint ?? unavailableImportedMembranes[record.id] {
                imported.append(.init(objectID: record.id, state: saved))
            }
        }
        let surfaceForces = records.compactMap { record -> SceneDocument.Checkpoint.ImportedSurfaceForceState? in
            guard let saved = importedSurfaceForces[record.id]?.checkpoint ?? unavailableImportedSurfaceForces[record.id]
            else { return nil }
            return .init(objectID: record.id, state: saved)
        }
        let parked = records.compactMap { record -> SceneDocument.Checkpoint.ImportedSurfaceForceState? in
            parkedImportedSurfaceForces[record.id].map { .init(objectID: record.id, state: $0) }
        }
        let sculpts = records.compactMap { record -> SceneDocument.Checkpoint.ImportedSurfaceSculptState? in
            guard let saved = importedSurfaceSculpts[record.id]?.checkpoint ?? unavailableImportedSurfaceSculpts[record.id]
            else { return nil }
            return .init(objectID: record.id, state: saved)
        }
        let anchors = surfaceAnchorRecords()
        // An inflatable balloon's dented or wrapping wall (BB-D52), so a reopened project shows it round its props; one
        // whose package is missing keeps the wall it was opened with, for its relink.
        let openWalls = records.compactMap { record -> SceneDocument.Checkpoint.OpenWall? in
            if let saved = unavailableOpenWalls[record.id] { return saved }
            guard let object = live[record.id], let balloon = object.kind.roundOpenBalloon, let air = object.inflation?.air,
                  let nodes = balloon.savedWall(air: air) else { return nil }
            let floor = object.participatesInPhysics ? nil : balloon.shownWall.dent?.result.floor
            return .init(objectID: record.id, air: air, nodes: nodes, frozenFloor: floor)
        }
        let savedOpenForces = records.compactMap { record in openSurfaceForces[record.id].map { SceneDocument.Checkpoint.OpenSurfaceForceState(objectID: record.id, force: $0) } }
        let heldPads = includesHeldPadPayload ? makeRoundHeldPadStates() : []
        let needsImportedProps = !imported.isEmpty || doublePresses.contains { $0.state.hasObliqueWall }
        let requiredProps: [UUID] = needsImportedProps ? records.filter { record in
            guard record.kind == .usdProp else { return false }
            if unavailableImportedMembraneProps.contains(record.id) { return true }
            guard case .imported(let model)? = live[record.id]?.kind else { return false }
            return model.rigidContact != nil
        }.map(\.id) : []
        return SceneDocument.Checkpoint(remainder: simulationRemainder, bodies: bodies, membranes: savedMembranes,
            platforms: platforms, photoConfiguration: photoConfiguration, panelLayout: panelLayout,
            importedMembranes: imported.isEmpty ? nil : imported,
            importedMembraneProps: requiredProps.isEmpty ? nil : requiredProps,
            importedDoublePresses: doublePresses.isEmpty ? nil : doublePresses,
            importedSurfaceForces: surfaceForces.isEmpty ? nil : surfaceForces,
            importedSurfaceSculpts: sculpts.isEmpty ? nil : sculpts,
            importedSurfaceAnchors: anchors.isEmpty ? nil : anchors,
            roundHeldPads: heldPads.isEmpty ? nil : heldPads,
            parkedSurfaceForces: parked.isEmpty ? nil : parked, openWalls: openWalls.isEmpty ? nil : openWalls,
            openSurfaceForces: savedOpenForces.isEmpty ? nil : savedOpenForces)
    }

    private func makeRoundHeldPadStates() -> [RoundHeldPadState] {
        var records = unresolvedRoundHeldPads
        for (id, support) in roundPadSupports {
            guard let balloon = workspaceObject(id), balloon.fixed,
                  let anchor = soleSurfaceAnchor(on: id), anchor.checkpoint.isEnabled else { continue }
            let pose = MembranePose(balloon)
            let target = pose.local(anchor.checkpoint.worldTargetMetres)
            let pressure: RoundHeldPadState.Pressure
            if let refined = support.refined {
                guard refined.basis.target == target else { continue }
                pressure = .refined(refined)
            } else {
                guard !support.edits.isEmpty else { continue }
                let base = support.coarseBase ??
                    anchor.surface(over: unanchoredImportedSurface(on: id), localTarget: target)?.edits ?? []
                pressure = .coarse(base: base, corrections: support.edits)
            }
            records[id] = .init(balloonID: id, toolID: support.toolID, anchor: anchor.checkpoint, balloonPose: pose,
                solvedToolPose: support.solvedToolPose, inward: support.inward,
                amplitude: support.amplitude, pressure: pressure,
                runningToolPose: support.runningToolPose == support.solvedToolPose ? nil : support.runningToolPose)
        }
        return records.values.sorted { $0.balloonID.uuidString < $1.balloonID.uuidString }
    }

    private static func restoreRoundHeldPad(_ state: RoundHeldPadState, balloon: SceneObject, tool: SceneObject,
                                            anchor: ImportedSurfaceAnchor?) async throws -> RoundPadSupport {
        guard let anchor else { throw SceneDocument.DocumentError.invalidContents }
        let restored = try await state.restore(balloon: balloon, tool: tool, boundAnchor: anchor)
        return .init(toolID: state.toolID, solvedToolPose: restored.toolPose, inward: state.inward,
                     edits: restored.corrections, amplitude: state.amplitude,
                     refined: restored.frame, coarseBase: restored.coarseBase, runningToolPose: restored.runningToolPose)
    }

    func open(_ document: SceneDocument, prepareWorkspaceAvatars: Bool = false,
              projectURL: URL? = nil, savedPreview: Data? = nil) async throws {
        try document.validate()
        let checkpoint = document.checkpoint
        let roundHeldPads = checkpoint?.roundHeldPads ?? []
        let paused = checkpoint != nil || document.isPaused
        let avatars = try await VRMPhotoStage.prepareDocumentAvatars(document.avatars, paused: paused)
        let workspaceSubjects = prepareWorkspaceAvatars ? VRMPhotoStage.restoredWorkspaceSubjects(avatars) : []
        async let initialWorkspaceFrames: Void = VRMPhotoSubject.prepareInitialWorkspaceFrames(workspaceSubjects)
        let bodies = Dictionary(uniqueKeysWithValues: (checkpoint?.bodies ?? []).map { ($0.objectID, $0) })
        let membraneStates = Dictionary(uniqueKeysWithValues: (checkpoint?.membranes ?? []).map { ($0.objectID, $0.state) })
        let importedStates = Dictionary(uniqueKeysWithValues: (checkpoint?.importedMembranes ?? []).map { ($0.objectID, $0.state) })
        let doublePressStates = Dictionary(uniqueKeysWithValues: (checkpoint?.importedDoublePresses ?? []).map {
            ($0.objectID, $0.state)
        })
        let surfaceForceStates = Dictionary(uniqueKeysWithValues: (checkpoint?.importedSurfaceForces ?? []).map {
            ($0.objectID, $0.state)
        })
        let sculptStates = Dictionary(uniqueKeysWithValues: (checkpoint?.importedSurfaceSculpts ?? []).map { ($0.objectID, $0.state) })
        // A balloon's records keep their saved order; earlier files hold at most one per balloon.
        let surfaceAnchorStates = Dictionary(grouping: checkpoint?.importedSurfaceAnchors ?? [], by: \.objectID)
            .mapValues { $0.map(\.state) }
        let parkedForceIDs = Set((checkpoint?.parkedSurfaceForces ?? []).map(\.objectID))
        let importedProps = checkpoint?.requiredImportedPropIDs ?? []
        var restored: [SceneObject] = []
        var missing: [SceneDocument.Object] = []
        var restoredMembranes: [UUID: ExperimentalMembrane] = [:]
        var restoredImportedMembranes: [UUID: ImportedLocalMembrane] = [:]
        var restoredDoublePresses: [UUID: ImportedDoublePressMembrane] = [:]
        var restoredSurfaceForces: [UUID: ImportedSurfaceForce] = [:]
        var restoredSculpts: [UUID: ImportedSurfaceSculpt] = [:]
        var restoredSurfaceAnchors: [UUID: [ImportedSurfaceAnchor]] = [:]
        var preparedBalloonFits: [(resource: SceneDocument.Resource, fit: OpenBalloon.PreparedLoad)] = []
        for record in document.objects {
            try Task.checkCancellation()
            let kind: SceneObject.Kind
            var size = record.size
            switch record.kind {
            case .balloon: kind = .balloon
            case .sphere: kind = .sphere
            case .box: kind = .box
            case .usdProp, .usdBalloon:
                guard let asset = record.resource else { throw SceneDocument.DocumentError.invalidContents }
                do {
                    let model = try await ImportedModel.restoreProjectResource(asset, projectURL: projectURL)
                    if model.rigidContact == nil && (importedProps.contains(record.id) || (record.kind == .usdProp && !record.fixed)) {
                        missing.append(record)
                        continue
                    }
                    let resized = model.scaled(to: record.scale ?? 1)
                    kind = .imported(resized)
                    size = resized.size
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    missing.append(record)
                    continue
                }
            case .roundOpenBalloon:
                guard let reference = record.resource else { throw SceneDocument.DocumentError.invalidContents }
                do {
                    let prepared: OpenBalloon.PreparedLoad
                    if let previous = preparedBalloonFits.first(where: { $0.resource == reference }) {
                        // Reuse the fit while keeping an independent live contact state for each object.
                        prepared = previous.fit
                    } else {
                        prepared = try await prepareOpenBalloonFit(cancelTitle: "取消打开项目") { progress in
                            try await OpenBalloon.prepareRestore(reference, progress: progress)
                        }
                        preparedBalloonFits.append((reference, prepared))
                    }
                    let balloon = prepared.balloon.placed(scale: record.scale ?? 1)
                    kind = .roundOpen(balloon)
                    size = balloon.envelope
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    missing.append(record)
                    continue
                }
            }
            let object = restoredObject(record, kind: kind, size: size, body: bodies[record.id])
            let hasSurfaceState = [importedStates[record.id] != nil, surfaceForceStates[record.id] != nil,
                                   sculptStates[record.id] != nil, surfaceAnchorStates[record.id] != nil,
                                   parkedForceIDs.contains(record.id)].contains(true)
            if hasSurfaceState, object.importedAsBalloon, case .imported(let model) = kind {
                // Build a large shell away from the main actor before binding its saved states.
                try await model.prepareBalloonSurface()
            }
            // A bundled Heart has no external original to relink. Its saved state must bind here.
            func unavailable() throws {
                if kind == .balloon { throw SceneDocument.DocumentError.invalidContents }
                missing.append(record)
            }
            let boundAnchor: [ImportedSurfaceAnchor]?
            if let saved = surfaceAnchorStates[record.id] {
                guard let anchor = Self.bindSurfaceAnchors(saved, to: object) else {
                    // Preserve the authored point with its unavailable original.
                    try unavailable()
                    continue
                }
                boundAnchor = anchor
            } else {
                boundAnchor = nil
            }
            if let saved = importedStates[record.id] {
                guard let membrane = Self.restoreImportedMembrane(saved, object: object) else {
                    try unavailable()
                    continue
                }
                guard membrane.isBoundToMesh else { throw SceneDocument.DocumentError.invalidContents }
                restoredImportedMembranes[record.id] = membrane
            }
            if let saved = doublePressStates[record.id], !saved.requiresAllSourceMeshes {
                guard case .imported(let model) = kind,
                      let (rest, prototype) = try Self.restoreImportedDoublePress(saved, model: model) else {
                    missing.append(record)
                    continue
                }
                restoredImportedMembranes[record.id] = rest
                restoredDoublePresses[record.id] = prototype
            }
            if let saved = surfaceForceStates[record.id] {
                guard let force = Self.restoreImportedSurfaceForce(saved, object: object) else {
                    // Keep the original checkpoint visible as an unavailable resource,
                    // never transfer it to different triangle/vertex numbering.
                    restoredImportedMembranes.removeValue(forKey: record.id)
                    restoredDoublePresses.removeValue(forKey: record.id)
                    try unavailable()
                    continue
                }
                restoredSurfaceForces[record.id] = force
            }
            if let saved = sculptStates[record.id] {
                guard let geometry = Self.sculptGeometry(object),
                      let sculpt = ImportedSurfaceSculpt(restoring: saved, geometry: geometry) else {
                    // A bundled Heart has no external bookmark to relink. Don't
                    // substitute another template for a V13 authored surface.
                    if kind == .balloon { throw SceneDocument.DocumentError.invalidContents }
                    restoredImportedMembranes.removeValue(forKey: record.id)
                    restoredDoublePresses.removeValue(forKey: record.id)
                    restoredSurfaceForces.removeValue(forKey: record.id)
                    missing.append(record)
                    continue
                }
                restoredSculpts[record.id] = sculpt
            }
            restoredSurfaceAnchors[record.id] = boundAnchor
            restored.append(object)
            if let saved = membraneStates[record.id] {
                var membrane = ExperimentalMembrane(radius: Double(simd_reduce_min(size)) / 2, size: size)
                try membrane.restore(saved)
                restoredMembranes[record.id] = membrane
            }
        }

        // Bind the whole tool-dependent trial after all three imports.
        // Preserve its checkpoint while any exact resource is unavailable.
        var pendingTrials = doublePressStates.filter { $0.value.requiresAllSourceMeshes }
        for (id, state) in pendingTrials {
            if let (rest, prototype) = try Self.restoreToolBoundTrial(state, balloonID: id, objects: restored) {
                restoredImportedMembranes[id] = rest
                restoredDoublePresses[id] = prototype
                pendingTrials.removeValue(forKey: id)
            }
        }
        let restoredObjects = Dictionary(uniqueKeysWithValues: restored.map { ($0.id,$0) })
        for entry in checkpoint?.openSurfaceForces ?? [] {
            guard let object = restoredObjects[entry.objectID] else { continue }
            guard let balloon = object.kind.roundOpenBalloon, let air = object.inflation?.air,
                  balloon.surfaceForceFrame(for: entry.force.anchor, air: air) != nil else {
                throw SceneDocument.DocumentError.invalidContents
            }
        }
        var restoredPads: [UUID: RoundPadSupport] = [:]
        var unresolvedPads: [UUID: RoundHeldPadState] = [:]
        for state in roundHeldPads {
            guard surfaceAnchorStates[state.balloonID] == [state.anchor] else { throw SceneDocument.DocumentError.invalidContents }
            guard let balloon = restoredObjects[state.balloonID], let tool = restoredObjects[state.toolID] else {
                unresolvedPads[state.balloonID] = state
                continue
            }
            guard restoredDoublePresses[balloon.id] == nil, restoredImportedMembranes[balloon.id]?.checkpoint.chamber == nil
            else { throw SceneDocument.DocumentError.invalidContents }
            restoredPads[balloon.id] = try await Self.restoreRoundHeldPad(state, balloon: balloon, tool: tool,
                                                                        anchor: restoredSurfaceAnchors[balloon.id]?.first)
        }
        let ready: ImportedModel.PreparedMembraneViewport?
        if let id = document.selectedID, let selected = restoredObjects[id], selected.importedAsBalloon,
           case .imported(let model) = selected.kind {
            ready = try await model.prepareMembraneViewport()
        } else {
            ready = nil
        }
        await initialWorkspaceFrames
        try Task.checkCancellation()
        deferredRoundPadChecks.removeAll()
        readyMembraneViewport = nil
        objects = restored
        for prepared in preparedBalloonFits { prepared.fit.publishCache() }
        unavailableResources = missing
        openSurfaceForces = Dictionary(uniqueKeysWithValues: (checkpoint?.openSurfaceForces ?? []).map { ($0.objectID, $0.force) })
        pendingOpenSurfaceForcePick = nil
        let missingIDs = Set(missing.map(\.id))
        unavailableBodies = bodies.filter { missingIDs.contains($0.key) }
        unavailableOpenWalls = Dictionary((checkpoint?.openWalls ?? []).filter { missingIDs.contains($0.objectID) }.map { ($0.objectID, $0) },
                                          uniquingKeysWith: { first, _ in first })
        unavailableImportedMembranes = importedStates.filter { missingIDs.contains($0.key) }
        unavailableImportedDoublePresses = doublePressStates.filter { !$0.value.requiresAllSourceMeshes && missingIDs.contains($0.key) }
        unavailableImportedDoublePresses.merge(pendingTrials) { _, trial in trial }
        unavailableImportedSurfaceForces = surfaceForceStates.filter { missingIDs.contains($0.key) }
        unavailableImportedSurfaceSculpts = sculptStates.filter { missingIDs.contains($0.key) }
        unavailableImportedMembraneProps = importedProps.intersection(missingIDs)
        requiredPhysicsResources = checkpoint.map {
            Self.missingPhysicsResources(missing, in: $0, records: document.objects)
        } ?? []
        documentOrder = document.objects.map(\.id)
        openedDocumentRevision = UUID()
        projectPreview = SavedProjectPreview(savedPreview)
        let selectedAvatarID = document.selectedID.flatMap { id in document.avatars.first { $0.id == id }?.id }
        vrmForceDraft = nil
        vrmSpringPosePick = nil
        vrm.applyDocumentAvatars(avatars, activeID: selectedAvatarID ?? document.activeAvatarID, paused: paused)
        selection = document.selectedID.flatMap { id in
            restored.contains(where: { $0.id == id }) || vrm.subject(withID: id) != nil ? id : nil
        }
        if let ready { offerMembraneViewport(ready) }
        unavailableSelection = selection == nil ? document.selectedID : nil
        manipulatedID = nil
        preservesRestoredStep = false
        membranes = restoredMembranes
        importedMembranes = restoredImportedMembranes
        importedDoublePresses = restoredDoublePresses
        pendingSurfaceForcePick = nil
        importedSurfaceForces = restoredSurfaceForces
        parkedImportedSurfaceForces = Dictionary((checkpoint?.parkedSurfaceForces ?? []).map { ($0.objectID, $0.state) },
                                                 uniquingKeysWith: { first, _ in first })
        importedSurfaceSculpts = restoredSculpts
        importedSurfaceAnchors = restoredSurfaceAnchors
        // Earlier files parked a Donut force while its local press was off. A fixed balloon
        // now carries a force without the press, so the same authored force resumes on it.
        // A force parked on a free balloon stays parked, so the file reopens and runs as saved;
        // the inspector offers to let it act on the free balloon.
        for id in Array(parkedImportedSurfaceForces.keys) where restored.first(where: { $0.id == id })?.fixed == true {
            restoreParkedImportedSurfaceForce(for: id)
        }
        discardRoundPadPreparations()
        roundPadSupports = restoredPads
        unresolvedRoundHeldPads = unresolvedPads
        unavailableImportedSurfaceAnchors = surfaceAnchorStates.filter { missingIDs.contains($0.key) }
        importedSurfaceAnchorRevision = UUID()
        pendingSurfaceSculptPick = nil
        importedSurfaceSculptRevision = UUID()
        importedSurfaceForceRevision = UUID()
        importedMembraneSurfaces = currentImportedMembraneSurfaces()
        membraneSolids.removeAll()
        membranePlatformPoses.removeAll()
        replaceMembraneSnapshots(restoredMembranes.mapValues { $0.snapshot() })
        if !membranes.isEmpty {
            for object in restored {
                if case .imported(let model) = object.kind { prepareMembranePlatform(object, model: model) }
            }
        }
        membraneMembershipRevision = UUID()
        membraneGeometryRevision = UUID()
        viewportRevision = UUID()
        cameraViews = document.cameraViews ?? []
        setViewCamera(document.camera.value)
        selectedCameraViewID = document.selectedCameraViewID
        isPaused = paused
        simulationRemainder = checkpoint?.remainder ?? 0
        if let checkpoint {
            for platform in checkpoint.platforms {
                membranePlatformPoses[platform.objectID] = MembranePose(origin: platform.origin,
                    rotation: simd_quatd(vector: platform.rotation))
            }
            preservesRestoredStep = true
        }
        // Start the refinements first, so a pad pose saved over the coarse projection is judged like a running drag.
        for object in restored { prepareRoundPadRefinement(for: object) }
        restoreOpenWalls(checkpoint?.openWalls ?? [])
        revalidatePlacementAfterHistoryRestore()
    }

    /// Shows each inflatable balloon's saved wall round the props it was saved with (BB-D52), before the reopened scene
    /// is judged: without it the wall is drawn undented at its gas, through a prop it wrapped or a dent's prop.
    private func restoreOpenWalls(_ saved: [SceneDocument.Checkpoint.OpenWall]) {
        inflationSteps.removeAll()
        carriedProps.removeAll()
        uncarried.removeAll()
        for entry in saved { restoreOpenWall(entry) }
    }

    /// Shows one inflatable balloon's saved wall round its props (BB-D52), when the balloon is in the scene at the gas
    /// the wall was saved at.
    private func restoreOpenWall(_ entry: SceneDocument.Checkpoint.OpenWall) {
        guard let object = objects.first(where: { $0.id == entry.objectID }),
              let balloon = object.kind.roundOpenBalloon, object.inflation?.air == entry.air else { return }
        // A photography-only wall keeps its saved deformation. Props and the ground may have
        // moved since it left physics, so neither is allowed to reshape it while reopening.
        if !object.participatesInPhysics {
            balloon.restoreWall(air: entry.air, nodes: entry.points, obstacles: [], floor: entry.drawingFloor)
            return
        }
        // The props as obstacles only (held), so the drawn wall is kept off them as a solve keeps it.
        let props = propsPressing(object, among: objects).map { (prop: $0.prop, mode: PressMode.held) }
        let frame = MembranePose(object)
        let asked = dentObstacles(props, on: balloon, frame: frame, step: 0, balloonID: object.id)
        balloon.restoreWall(air: entry.air, nodes: entry.points, obstacles: asked.obstacles,
                            tools: asked.props.map(\.id), floor: balloon.dentFloor(at: frame))
    }

    private static func restoreImportedMembrane(_ saved: ImportedLocalMembrane.Checkpoint,
                                                object: SceneObject) -> ImportedLocalMembrane? {
        guard let shell = balloonShell(for: object) else { return nil }
        var chamber: DonutAirChamber?
        if saved.chamber != nil {
            // Only the Donut's own faces bound a sealed chamber.
            guard case .imported(let model) = object.kind, let sealed = model.localAirChamber() else { return nil }
            chamber = sealed
        }
        return localMembrane(on: shell.surface, checkpoint: saved, chamber: chamber)
    }

    private static func restoreImportedSurfaceForce(_ saved: ImportedSurfaceForce.Checkpoint,
                                                     object: SceneObject) -> ImportedSurfaceForce? {
        balloonShell(for: object).flatMap { $0.surface.kernel(modelID: $0.modelID, restoring: saved) }
    }

    private static func restoreImportedDoublePress(_ saved: ImportedDoublePressMembrane.Checkpoint,
                                                    model: ImportedModel) throws
        -> (ImportedLocalMembrane, ImportedDoublePressMembrane)? {
        guard let mesh = model.donutCarrierMesh, let index = model.rigidContact else { return nil }
        let chamber = saved.chamber == nil ? nil : model.localAirChamber()
        guard saved.chamber == nil || chamber != nil else { return nil }
        guard let prototype = ImportedDoublePressMembrane(mesh: mesh, index: index, checkpoint: saved,
                                                          chamber: chamber) else {
            throw SceneDocument.DocumentError.invalidContents
        }
        // Register the local membrane so the existing scene loop advances the two-pad prototype.
        return (ImportedLocalMembrane(mesh: mesh, indexedBy: index), prototype)
    }

    private static func restoreToolBoundTrial(_ saved: ImportedDoublePressMembrane.Checkpoint, balloonID: UUID,
                                           objects: [SceneObject]) throws
        -> (ImportedLocalMembrane, ImportedDoublePressMembrane)? {
        let toolIDs = saved.presses.map(\.toolID)
        let selected = toolIDs.compactMap { id in objects.first { $0.id == id } }
        guard let balloon = objects.first(where: { $0.id == balloonID }), selected.count == toolIDs.count else { return nil }
        guard balloon.fixed, case .imported(let model) = balloon.kind, let mesh = model.donutCarrierMesh,
              let index = model.rigidContact, let chamber = DonutAirChamber(mesh: mesh, collectPairedSource: true, scale: Double(model.scale)) else {
            throw SceneDocument.DocumentError.invalidContents
        }
        var tools: [UUID: ImportedRigidContact] = [:]
        for object in selected {
            guard object.fixed, !object.isBalloon, case .imported(let prop) = object.kind,
                  let tool = prop.rigidContact else { throw SceneDocument.DocumentError.invalidContents }
            tools[object.id] = tool
        }
        do {
            let trial = try ImportedDoublePressMembrane(restoringPaired: saved, mesh: mesh, index: index,
                                                        chamber: chamber, tools: tools)
            return (ImportedLocalMembrane(mesh: mesh, indexedBy: index), trial)
        } catch {
            throw SceneDocument.DocumentError.invalidContents
        }
    }

    private static func missingPhysicsResources(_ missing: [SceneDocument.Object], in checkpoint: SceneDocument.Checkpoint,
                                                records: [SceneDocument.Object]) -> Set<UUID> {
        let bodyIDs = Set(checkpoint.bodies.map(\.objectID))
        let platformIDs = Set(checkpoint.platforms.map(\.objectID))
        let importedIDs = Set((checkpoint.importedMembranes ?? []).map(\.objectID) +
                              (checkpoint.importedDoublePresses ?? []).map(\.objectID) +
                              (checkpoint.importedSurfaceForces ?? []).map(\.objectID))
        let importedProps = checkpoint.requiredImportedPropIDs
        let enabledAnchorIDs = Set((checkpoint.importedSurfaceAnchors ?? []).filter(\.state.isEnabled).map(\.objectID))
        let hasFreeProp = records.contains { !$0.fixed && !$0.kind.isBalloon && $0.physicsOff != true }
        // Free bodies test all imported props. Membranes also use props with saved finite collision surfaces.
        // A missing object taken out of physics (BX-38) cannot hold physics back.
        return Set(missing.lazy.filter { object in
            object.physicsOff != true && (bodyIDs.contains(object.id) || importedIDs.contains(object.id) || importedProps.contains(object.id) ||
                enabledAnchorIDs.contains(object.id) ||
                (object.kind == .usdProp && (!bodyIDs.isEmpty || platformIDs.contains(object.id))) ||
                (object.kind == .usdBalloon && hasFreeProp))
        }.map(\.id))
    }

    /// The chosen file is checked against the actor's saved SHA-256. Other missing actors that saved the
    /// same SHA-256 come back from that file in the same history row; a matching file name alone relinks no one.
    func relinkAvatar(id: UUID, to url: URL) async throws {
        guard let saved = vrm.unavailableAvatar(withID: id) else {
            throw PhotoCheckError("人物原件已更新，请从当前项目重新选择。")
        }
        let revision = openedDocumentRevision
        let restored = try await VRMPhotoStage.prepareRelinkedAvatar(saved, to: url, paused: isPaused)
        let digest = saved.resource.sha256?.lowercased()
        var siblings: [(saved: SceneDocument.Avatar, restored: VRMPhotoStage.DocumentAvatarRestore)] = []
        for sibling in vrm.unavailableDocumentAvatars where digest != nil && sibling.id != id &&
            sibling.resource.sha256?.lowercased() == digest {
            // shortcut: each same-file actor reads and hashes the file again; share one read if many copies of a large VRM appear.
            do {
                siblings.append((sibling, try await VRMPhotoStage.prepareRelinkedAvatar(sibling, to: url, paused: isPaused)))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue // A same-file actor whose saved pose no longer fits stays missing; the chosen one still relinks.
            }
        }
        try Task.checkCancellation()
        guard revision == openedDocumentRevision, vrm.unavailableAvatar(withID: id) == saved else {
            throw PhotoCheckError("人物原件已更新，请从当前项目重新选择。")
        }

        vrm.applyRelinkedAvatar(restored)
        for sibling in siblings where vrm.unavailableAvatar(withID: sibling.saved.id) == sibling.saved {
            vrm.applyRelinkedAvatar(sibling.restored)
        }
        if let missing = unavailableSelection, vrm.subject(withID: missing) != nil {
            if selection == nil { selection = missing }
            unavailableSelection = nil
        }
    }

    func recoverModelOriginals(in folder: URL) async throws -> Int? {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        return try await asyncEdit("从文件夹恢复原件") {
            let loaded = objects.compactMap { object -> ImportedModel.FolderRecoveryRequest? in
                guard case .imported(let model) = object.kind, let resource = model.sceneResource else { return nil }
                return .init(id: object.id, resource: resource, isLoaded: true)
            }
            let missing = unavailableResources.compactMap { object -> ImportedModel.FolderRecoveryRequest? in
                object.resource.map { .init(id: object.id, resource: $0, isLoaded: false) }
            }
            let matches = try await ImportedModel.folderRecoveryCandidates(for: loaded + missing, in: folder)
            let originals = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0.resource) })
            for (id, url) in matches {
                try Task.checkCancellation()
                if let resource = originals[id] {
                    guard let index = objects.firstIndex(where: { $0.id == id }),
                          case .imported(var model) = objects[index].kind, model.sceneResource == resource else {
                        throw PhotoCheckError("场景资源已更新，请重新选择文件夹。")
                    }
                    let reference = try SceneDocument.Resource.capture(url, sha256: resource.sha256)
                    try model.rebindOriginal(to: reference)
                    objects[index].kind = .imported(model)
                } else {
                    try await relinkResource(id: id, to: url)
                }
            }
            return matches.count
        }
    }

    func relinkResource(id: UUID, to url: URL, allowUnverified: Bool = false) async throws {
        guard let record = unavailableResources.first(where: { $0.id == id }), let original = record.resource else {
            throw PhotoCheckError("该资源已更新，请从场景层级重新选择。")
        }
        let revision = openedDocumentRevision
        if record.kind == .roundOpenBalloon {
            try await relinkOpenBalloon(record, to: url, expectedSHA256: allowUnverified ? nil : original.sha256,
                                             revision: revision)
            return
        }
        let model = try await ImportedModel.loadReplacement(from: url, expectedSHA256: original.sha256,
                                                            allowUnverified: allowUnverified)
        try Task.checkCancellation()
        guard revision == openedDocumentRevision,
              let missingIndex = unavailableResources.firstIndex(of: record),
              !objects.contains(where: { $0.id == id }) else {
            throw PhotoCheckError("该资源已更新，请从场景层级重新选择。")
        }

        if model.rigidContact == nil && (unavailableImportedMembraneProps.contains(id) || (record.kind == .usdProp && !record.fixed)) {
            throw SceneDocument.DocumentError.invalidContents
        }
        // Validate complete paired relinks before mutating either object or
        // state. An incomplete set stays frozen and may be saved again.
        let body = unavailableBodies[id]
        let resized = model.scaled(to: record.scale ?? 1)
        let object = restoredObject(record, kind: .imported(resized), size: resized.size, body: body)
        let available = objects + [object]
        var relinkedPaired: [UUID: (ImportedLocalMembrane, ImportedDoublePressMembrane)] = [:]
        for (balloonID, saved) in unavailableImportedDoublePresses where saved.requiresAllSourceMeshes &&
            (balloonID == id || saved.presses.contains { $0.toolID == id }) {
            if let trial = try Self.restoreToolBoundTrial(saved, balloonID: balloonID, objects: available) {
                relinkedPaired[balloonID] = trial
            }
        }
        if object.importedAsBalloon { try await model.prepareBalloonSurface() }
        // Bind the exact force before changing any of the missing resource's live state.
        let relinkedForce: ImportedSurfaceForce?
        if let saved = unavailableImportedSurfaceForces[id] {
            guard let force = Self.restoreImportedSurfaceForce(saved, object: object) else {
                throw SceneDocument.DocumentError.invalidContents
            }
            relinkedForce = force
        } else {
            relinkedForce = nil
        }
        let relinkedSculpt: ImportedSurfaceSculpt?
        if let saved = unavailableImportedSurfaceSculpts[id] {
            guard let geometry = Self.sculptGeometry(object),
                  let sculpt = ImportedSurfaceSculpt(restoring: saved, geometry: geometry) else {
                throw SceneDocument.DocumentError.invalidContents
            }
            relinkedSculpt = sculpt
        } else {
            relinkedSculpt = nil
        }
        let relinkedAnchors: [ImportedSurfaceAnchor]?
        if let saved = unavailableImportedSurfaceAnchors[id] {
            guard let anchors = Self.bindSurfaceAnchors(saved, to: object) else {
                throw SceneDocument.DocumentError.invalidContents
            }
            relinkedAnchors = anchors
        } else {
            relinkedAnchors = nil
        }
        var reboundPads: [UUID: RoundPadSupport] = [:]
        var heldDependencies: [UUID: SceneObject] = [:]
        var heldRecords: [UUID: RoundHeldPadState] = [:]
        for state in unresolvedRoundHeldPads.values where state.balloonID == id || state.toolID == id {
            let balloon = state.balloonID == id ? object : workspaceObject(state.balloonID)
            let tool = state.toolID == id ? object : workspaceObject(state.toolID)
            guard let balloon, let tool else { continue }
            let counterpart = state.balloonID == id ? tool : balloon
            heldDependencies[counterpart.id] = counterpart
            heldRecords[balloon.id] = state
            let anchors = state.balloonID == id ? relinkedAnchors : importedSurfaceAnchors[balloon.id]
            let anchor = anchors?.count == 1 ? anchors?.first : nil
            reboundPads[balloon.id] = try await Self.restoreRoundHeldPad(state, balloon: balloon, tool: tool, anchor: anchor)
        }
        try Task.checkCancellation()
        guard revision == openedDocumentRevision, unavailableResources.indices.contains(missingIndex),
              unavailableResources[missingIndex] == record,
              heldDependencies.allSatisfy({ workspaceObject($0.key) == $0.value }),
              heldRecords.allSatisfy({ unresolvedRoundHeldPads[$0.key] == $0.value }) else {
            throw PhotoCheckError("该资源已更新，请从场景层级重新选择。")
        }
        if let saved = unavailableImportedMembranes[id] {
            guard let membrane = Self.restoreImportedMembrane(saved, object: object), membrane.isBoundToMesh else {
                throw SceneDocument.DocumentError.invalidContents
            }
            importedMembranes[id] = membrane
            importedMembraneSurfaces[id] = membrane.surface
            unavailableImportedMembranes.removeValue(forKey: id)
            membraneMembershipRevision = UUID()
            membraneGeometryRevision = UUID()
        }

        if let saved = unavailableImportedDoublePresses[id], !saved.requiresAllSourceMeshes {
            guard let (rest, prototype) = try Self.restoreImportedDoublePress(saved, model: model) else {
                throw SceneDocument.DocumentError.invalidContents
            }
            importedMembranes[id] = rest
            importedDoublePresses[id] = prototype
            importedMembraneSurfaces[id] = prototype.surface
            unavailableImportedDoublePresses.removeValue(forKey: id)
            membraneMembershipRevision = UUID()
            membraneGeometryRevision = UUID()
        }

        if let relinkedForce {
            importedSurfaceForces[id] = relinkedForce
            unavailableImportedSurfaceForces.removeValue(forKey: id)
            importedSurfaceForceRevision = UUID()
        }

        unavailableBodies.removeValue(forKey: id)
        let previousPlatformPose = membranePlatformPoses[id]
        objects = inDocumentOrder(available, id: \.id)
        for (balloonID, (rest, trial)) in relinkedPaired {
            importedMembranes[balloonID] = rest
            importedDoublePresses[balloonID] = trial
            importedMembraneSurfaces[balloonID] = trial.surface
            unavailableImportedDoublePresses.removeValue(forKey: balloonID)
            membraneMembershipRevision = UUID()
            membraneGeometryRevision = UUID()
        }
        if let relinkedAnchors {
            importedSurfaceAnchors[id] = relinkedAnchors.isEmpty ? nil : relinkedAnchors
            unavailableImportedSurfaceAnchors.removeValue(forKey: id)
            publishSurfaceAnchorEdit(on: id)
        }
        if let relinkedSculpt {
            importedSurfaceSculpts[id] = relinkedSculpt
            unavailableImportedSurfaceSculpts.removeValue(forKey: id)
            publishImportedSculptEdit(on: id)
        }
        if unavailableSelection == id {
            if selection == nil { selection = id }
            unavailableSelection = nil
        }
        if !membranes.isEmpty {
            prepareMembranePlatform(object, model: resized)
            if preservesRestoredStep, let previousPlatformPose { membranePlatformPoses[id] = previousPlatformPose }
        }
        for (balloonID, support) in reboundPads {
            roundPadSupports[balloonID] = support
            unresolvedRoundHeldPads.removeValue(forKey: balloonID)
            refreshSurfaceAnchorAfterPoseEdit(on: balloonID)
        }
        unavailableResources.remove(at: missingIndex)
        unavailableImportedMembraneProps.remove(id)
        requiredPhysicsResources.remove(id)
        if relinkedForce != nil {
            importedMembraneSurfaces[id] = displayImportedSurface(on: id)
            membraneGeometryRevision = UUID()
        }
        if model.rigidContact != nil || !relinkedPaired.isEmpty {
            revalidatePlacementAfterHistoryRestore()
        }
    }

    /// Cancelling releases the waiting project operation immediately. The worker may still be unwinding.
    private func prepareOpenBalloonFit(cancelTitle: String,
                                      load: @escaping @Sendable (@escaping @Sendable (String) -> Void) async throws
                                        -> OpenBalloon.PreparedLoad) async throws -> OpenBalloon.PreparedLoad {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { result in
                guard !Task.isCancelled, pendingOpenBalloonFit == nil else {
                    result.resume(throwing: CancellationError())
                    return
                }
                restoreCancelTitle = cancelTitle
                restoreProgress = "核对充放气交接包"
                let worker = Task<Void, Never> { @MainActor [weak self] in
                    let prepared: Result<OpenBalloon.PreparedLoad, any Error>
                    do {
                        prepared = .success(try await load { [weak self] text in
                            Task { @MainActor in
                                guard let self, self.pendingOpenBalloonFit?.id == id else { return }
                                self.restoreProgress = text
                            }
                        })
                    } catch {
                        prepared = .failure(error)
                    }
                    self?.finishOpenBalloonFit(id, with: prepared)
                }
                pendingOpenBalloonFit = PendingOpenBalloonFit(id: id, worker: worker, result: result)
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.cancelPendingOpenBalloonFit(id: id) }
        }
    }

    func cancelPendingOpenBalloonFit() {
        if let id = pendingOpenBalloonFit?.id { cancelPendingOpenBalloonFit(id: id) }
    }

    private func cancelPendingOpenBalloonFit(id: UUID) {
        guard let pending = pendingOpenBalloonFit, pending.id == id else { return }
        pending.worker.cancel()
        finishOpenBalloonFit(id, with: .failure(CancellationError()))
    }

    private func finishOpenBalloonFit(_ id: UUID, with result: Result<OpenBalloon.PreparedLoad, any Error>) {
        guard let pending = pendingOpenBalloonFit, pending.id == id else { return }
        pendingOpenBalloonFit = nil
        restoreProgress = nil
        pending.result.resume(with: result)
    }

    private func relinkOpenBalloon(_ record: SceneDocument.Object, to url: URL, expectedSHA256: String?,
                                        revision: UUID) async throws {
        let prepared = try await prepareOpenBalloonFit(cancelTitle: "取消重新关联") { progress in
            try await OpenBalloon.prepare(from: url, expectedSHA256: expectedSHA256, lead: "重新拟合", progress: progress)
        }
        try Task.checkCancellation()
        guard revision == openedDocumentRevision, let missingIndex = unavailableResources.firstIndex(of: record),
              !objects.contains(where: { $0.id == record.id }) else {
            throw PhotoCheckError("该资源已更新，请从场景层级重新选择。")
        }
        let balloon = prepared.balloon
        let resized = balloon.scaled(to: record.scale ?? 1)
        let object = restoredObject(record, kind: .roundOpen(resized), size: resized.envelope,
                                    body: unavailableBodies[record.id])
        if let force = openSurfaceForces[record.id] {
            guard let air = object.inflation?.air, resized.surfaceForceFrame(for: force.anchor, air: air) != nil else {
                throw SceneDocument.DocumentError.invalidContents
            }
        }
        unavailableBodies.removeValue(forKey: record.id)
        objects = inDocumentOrder(objects + [object], id: \.id)
        // The wall it was saved with comes back round its props, as when the project opens with the package found (BB-D52),
        // and the scene is judged with it.
        let wall = unavailableOpenWalls.removeValue(forKey: record.id)
        if let wall {
            inflationSteps[record.id] = nil
            restoreOpenWall(wall)
        }
        if unavailableSelection == record.id {
            if selection == nil { selection = record.id }
            unavailableSelection = nil
        }
        unavailableResources.remove(at: missingIndex)
        requiredPhysicsResources.remove(record.id)
        if wall != nil { revalidatePlacementAfterHistoryRestore() }
        prepared.publishCache()
    }

    private func restoredObject(_ record: SceneDocument.Object, kind: SceneObject.Kind, size: SIMD3<Float>,
                                body: SceneDocument.Checkpoint.Body?) -> SceneObject {
        var object = SceneObject(id: record.id, kind: kind, name: record.name, position: record.position,
                                 rotationDegrees: record.rotationDegrees, size: size, fixed: record.fixed)
        if kind == .balloon, let scale = record.scale, scale != 1 {
            object.presetBalloonScale = scale
            let stock = SceneObject.defaultBalloonSize
            object.presetBalloonSize = stock * scale == size ? stock : size / scale
        }
        object.importedAsBalloon = record.kind == .usdBalloon
        object.startsWithCrystalBalloon = record.crystalBalloonDefault == true
        object.isPhotographySet = record.isPhotographySet
        object.physicsEnabled = record.physicsOff != true || kind == .vrm
        object.inflation = record.inflation
        object.velocity = body?.velocity ?? .zero
        object.angularVelocity = body?.angularVelocity ?? .zero
        return object
    }

    private func inDocumentOrder<Item>(_ entries: [Item], id: KeyPath<Item, UUID>) -> [Item] {
        guard !documentOrder.isEmpty else { return entries }
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0[keyPath: id], $0) })
        let knownIDs = Set(documentOrder)
        return documentOrder.compactMap { byID[$0] } + entries.filter { !knownIDs.contains($0[keyPath: id]) }
    }
}

// A conservative spherical contact proxy for the preview balloon. Real membrane
// deformation, material response, and buoyancy belong in the full solver.
private enum PreviewPhysics {
    static let gravity = FreeBalloonDynamics.previewGravity

    static func advance(_ balloon: inout SceneObject, step: Float, obstacles: [SceneObject],
                        exactImports: [UUID: [MembraneSolid]]) {
        balloon.velocity.y -= gravity * step
        balloon.position += balloon.velocity * step
        resolveContacts(&balloon, obstacles: obstacles, exactImports: exactImports)
    }

    /// The floor and obstacle pass after the centre has moved. It moves the centre only.
    static func resolveContacts(_ balloon: inout SceneObject, obstacles: [SceneObject],
                                exactImports: [UUID: [MembraneSolid]]) {
        resolveFloor(for: &balloon)
        for obstacle in obstacles {
            switch obstacle.kind {
            case .balloon, .roundOpen, .vrm: break
            case .sphere: resolveSphere(obstacle, for: &balloon)
            case .box:
                resolveBox(center: .zero, halfSize: obstacle.size / 2, on: obstacle, for: &balloon)
            case .imported(let model):
                if let solids = exactImports[obstacle.id] {
                    resolveImported(solids, on: obstacle, for: &balloon)
                } else if let surface = model.rigidContact {
                    resolveIndexed(surface, on: obstacle, for: &balloon)
                }
            }
        }
        resolveFloor(for: &balloon)
    }

    private static func resolveIndexed(_ surface: ImportedRigidContact, on obstacle: SceneObject, for balloon: inout SceneObject) {
        let obstaclePose = MembranePose(obstacle)
        let contact: ImportedRigidContact.Contact?
        let frame: MembranePose
        if case .imported(let moving) = balloon.kind {
            guard let shape = moving.rigidContact else { return }
            frame = MembranePose(balloon)
            contact = shape.contact(with: surface, obstacleOrigin: frame.local(obstaclePose.origin),
                                    obstacleRotation: frame.rotation.inverse * obstaclePose.rotation)
        } else {
            frame = obstaclePose
            contact = surface.sphereContact(at: frame.local(MembranePoint(balloon.position)),
                                            radius: Double(balloon.collisionRadius))
        }
        guard let contact else { return }
        resolve(normal: SIMD3<Float>(frame.rotation.act(contact.normal)), depth: Float(contact.depth), for: &balloon)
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

#if BALLOONBOX_OFFSCREEN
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
#endif
