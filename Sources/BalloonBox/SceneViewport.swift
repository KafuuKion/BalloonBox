import AppKit
import Metal
import Observation
import RealityKit
import SwiftUI
import simd

struct SceneViewport: View {
    let state: SceneState
    let navigationEnabled: Bool
    var onObjectTransformEnded: ((UUID?) -> Void)? = nil
    var projectPreview: WorkspaceProjectPreview? = nil
    var photoMaterials: [UUID: PhotoObjectMaterial] = [:]
    fileprivate var toolSelection: Binding<TransformTool> {
        Binding(get: { state.transformTool }, set: { state.chooseTransformTool($0) })
    }
    @AppStorage(TransformTool.combinedControlsPreference) private var combinesMoveAndRotate = false
    /// Shows the models only: no ground, grid, handles, outlines or markers. The scene and photography are unchanged.
    @AppStorage(SceneViewport.drawingReferencePreference) private var drawingReference = false
    static let drawingReferencePreference = "workspace.drawingReferenceView"
    @State private var framingRequest = 0
    @State private var showsFocalLength = false
    @State private var focalLengthText = ""
    @State private var focalLengthEdited = false
    @State private var convertedFocalLength: Double?
    @State private var focalLengthSession: ObjectIdentifier?
    @State private var editsVerticalAngle = false
    @State private var viewportSize = CGSize.zero
    @State private var boxSelectionEnabled = false
    @Environment(\.workspaceViewportLeadingInset) private var floatingPanelInset

    static var balloonGeometryName: String {
        guard Self.hasMetalDevice else { return "3D 几何预览" }
        return WorkspaceARView.heartPreview == nil ? "程序生成的气球预览" : "Heart P3 几何预览"
    }

    var body: some View {
        if Self.hasMetalDevice {
            viewport
        } else {
            ContentUnavailableView(
                "无法开启 3D 视图",
                systemImage: "cube",
                description: Text("请在可使用 Metal 的 Apple 芯片 Mac 会话中打开 BalloonBox。")
            )
        }
    }

    private static let hasMetalDevice = MTLCreateSystemDefaultDevice() != nil

    static var canAuthorBuiltinHeartSculpt: Bool { hasMetalDevice && WorkspaceARView.heartPreview != nil }

    private var viewportAspect: Double {
        viewportSize.height > 0 ? Double(viewportSize.width / viewportSize.height) : 1
    }

    private var enteredFocalLength: Double? {
        if let convertedFocalLength { return convertedFocalLength }
        guard let value = try? Double(focalLengthText, format: .number) else { return nil }
        if editsVerticalAngle {
            return WorkspaceCamera.equivalentFocalLengthMM(verticalFieldOfViewDegrees: value, aspectRatio: viewportAspect)
        }
        return WorkspaceCamera.isValidEquivalentFocalLength(value) ? value : nil
    }

    private func inputValue(for camera: WorkspaceCamera, asAngle: Bool) -> String {
        let angle = camera.verticalFieldOfViewDegrees(aspectRatio: viewportAspect)
        let focal = camera.equivalentFocalLengthMM ?? WorkspaceCamera.equivalentFocalLengthMM(
            verticalFieldOfViewDegrees: angle, aspectRatio: viewportAspect)
        let value = asAngle ? angle : focal
        return value?.formatted(.number.grouping(.never).precision(.significantDigits(1...12))) ?? ""
    }

    private func openFocalLength() {
        focalLengthSession = ObjectIdentifier(state.projectSession)
        focalLengthEdited = false
        convertedFocalLength = nil
        focalLengthText = inputValue(for: state.editorCamera, asAngle: editsVerticalAngle)
        showsFocalLength = true
    }

    private func replaceFocalLengthText(_ text: String) {
        guard text != focalLengthText else { return }
        focalLengthText = text
        focalLengthEdited = true
        convertedFocalLength = nil
    }

    private func changeFocalLengthUnit(to asAngle: Bool) {
        guard editsVerticalAngle != asAngle else { return }
        let proposal = focalLengthEdited ? enteredFocalLength : nil
        var draft = state.editorCamera
        if let proposal { draft.equivalentFocalLengthMM = proposal }
        convertedFocalLength = proposal
        focalLengthEdited = proposal != nil
        editsVerticalAngle = asAngle
        focalLengthText = inputValue(for: draft, asAngle: asAngle)
    }

    private func commitFocalLength() {
        guard focalLengthEdited, let focal = enteredFocalLength else { return }
        applyFocalLength(focal)
    }

    private func closeFocalLength() {
        showsFocalLength = false
        focalLengthSession = nil
    }

    private func applyFocalLength(_ focal: Double?) {
        let belongsToCurrentProject = focalLengthSession == ObjectIdentifier(state.projectSession)
        closeFocalLength()
        guard navigationEnabled, belongsToCurrentProject else { return }
        state.applyViewFocalLength(focal)
    }

    private func navigationButtons(_ commands: [WorkspaceNavigationCommand]) -> some View {
        ForEach(commands) { command in
            Button(command.rawValue) {
                command.perform(in: state, viewportSize: viewportSize, navigationEnabled: navigationEnabled)
            }
            .disabled((command == .frameSelected && state.selectedObjectIgnoringPose == nil) ||
                      (command == .clearObservationCenter && state.editorCamera.observationPivot == nil))
        }
    }

    private var toolKeys: String {
        let keyboard = WorkspaceKeyboardNavigation.shared
        let keys = [(TransformTool.move, WorkspaceNavigationCommand.moveTool), (.rotate, .rotateTool)].compactMap { tool, command in
            keyboard.chords(for: command).isEmpty ? nil : tool.title + " " + keyboard.label(for: command)
        }
        return keys.isEmpty ? "" : "视口快捷键：" + keys.joined(separator: "，") + "。"
    }

    private var navigationMenu: some View {
        Menu {
            navigationButtons([.orbitLeft, .orbitRight, .orbitUp, .orbitDown])
            Divider()
            navigationButtons([.panLeft, .panRight, .panUp, .panDown])
            Divider()
            navigationButtons([.zoomIn, .zoomOut, .frameSelected, .clearObservationCenter])
            Divider()
            Toggle("作画参考视图", isOn: $drawingReference)
            Divider()
            SettingsLink { Text("工作区设置…") }
        } label: {
            Label("视图导航", systemImage: "move.3d")
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .disabled(!navigationEnabled)
        .help(WorkspaceNavigationSettings.viewportHelp(for: WorkspaceMouseNavigation.shared))
    }

    private var viewport: some View {
        // Poses reach the viewport directly (see WorkspaceARView.observeObjectPoses), so a drag
        // or a running step re-evaluates neither this body nor the representable.
        RealityViewportRepresentable(
            state: state,
            objectStructure: state.objectStructureRevision,
            avatarIDs: state.vrm.subjectsIgnoringPose.map(\.id),
            preparedRoundPads: state.readyRoundPadRefinements,
            enabledImportedMembranes: state.enabledImportedMembranes,
            placementPenetrationIDs: state.penetrationHighlightIDs,
            selection: state.selection,
            surfaceAuthoringAnchors: state.selectedSurfaceAuthoringAnchors,
            // Its direction, which dragging the arrow's end changes, reaches the viewport as poses do.
            localSpringForce: state.selection.flatMap { state.shownVRMSpringForceIgnoringDirection(for: $0) },
            springPosePick: state.selectedVRMSpringPosePick,
            tool: state.transformTool,
            combinesMoveAndRotate: combinesMoveAndRotate,
            showsOverlays: !drawingReference,
            boxSelectionEnabled: $boxSelectionEnabled,
            framingRequest: framingRequest,
            cameraRevision: state.viewCameraRevision, navigationEnabled: navigationEnabled,
            onObjectTransformEnded: onObjectTransformEnded, projectPreview: projectPreview, photoMaterials: photoMaterials
        )
        .id(state.viewportRevision)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewportSize = $0 }
        .onChange(of: ObjectIdentifier(state.projectSession)) { boxSelectionEnabled = false }
        .onChange(of: state.transformTool) { boxSelectionEnabled = false }
        .overlay(alignment: .bottomLeading) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if !combinesMoveAndRotate {
                        Picker("变换工具", selection: toolSelection) {
                            ForEach(TransformTool.allCases) { tool in
                                Label(tool.title, systemImage: tool.symbol).tag(tool)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 156)
                        .padding(5)
                        .glassEffect(.regular, in: .capsule)
                        .help("按住Shift拖动旋转环，沿圆环切线方向旋转，垂直方向平移。" + toolKeys)
                    }

                    Toggle(isOn: $boxSelectionEnabled) {
                        Label("框选", systemImage: "square.dashed")
                            .labelStyle(.iconOnly)
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.glass)
                    .disabled(!navigationEnabled)
                    .help("拖框选择投影范围与框相交的物体。按 Shift 加选，按 Command 移出选区。按 Esc 退出。普通模式下按 Command 点按可加选或移出单个物体。")

                    Toggle(isOn: $drawingReference) {
                        Label("作画参考视图", systemImage: "pencil.and.outline")
                            .labelStyle(.iconOnly)
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.glass)
                    .help("只显示模型，隐藏地面网格、变换控件、穿入轮廓和标记。不改变场景和摄影。" +
                          WorkspaceKeyboardNavigation.shared.hint(for: .toggleDrawingReference))

                    navigationMenu

                    Button { openFocalLength() } label: {
                        Label("相机视角", systemImage: "camera.aperture")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.glass)
                    .disabled(!navigationEnabled)
                    .help("调整垂直视角或35mm等效焦段")
                    .popover(isPresented: $showsFocalLength) {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("视角单位", selection: Binding(get: { editsVerticalAngle }, set: { changeFocalLengthUnit(to: $0) })) {
                                Text("等效焦段").tag(false)
                                Text("垂直视角").tag(true)
                            }
                            .pickerStyle(.segmented)
                            TextField(editsVerticalAngle ? "垂直视角（度）" : "35mm等效焦距（毫米）",
                                      text: Binding(get: { focalLengthText }, set: { replaceFocalLengthText($0) }))
                                .onSubmit { commitFocalLength() }
                            if let focal = enteredFocalLength {
                                let angle = WorkspaceCamera(equivalentFocalLengthMM: focal).verticalFieldOfViewDegrees(aspectRatio: viewportAspect)
                                Text(editsVerticalAngle ? "35mm等效焦段：\(focal.formatted(.number.precision(.fractionLength(0...2))))毫米"
                                     : "垂直视角：\(angle.formatted(.number.precision(.fractionLength(0...2))))°")
                                    .foregroundStyle(.secondary)
                            }
                            HStack {
                                Button("默认垂直38°") { applyFocalLength(nil) }
                                Spacer()
                                Button("应用") { commitFocalLength() }
                                    .disabled(!focalLengthEdited || enteredFocalLength == nil)
                            }
                        }
                        .padding(12)
                        .frame(width: 230)
                    }
                    .onChange(of: ObjectIdentifier(state.projectSession)) { closeFocalLength() }

                    Button {
                        guard navigationEnabled, state.selectedObject != nil else { return }
                        framingRequest += 1
                    } label: {
                        Label("聚焦选中物体", systemImage: "viewfinder")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.glass)
                    .disabled(!navigationEnabled || state.selectedObjectIgnoringPose == nil)
                    .help("将选中物体置于视口中央。右键点按物体表面可设为观察中心。" +
                          WorkspaceKeyboardNavigation.shared.hint(for: .frameSelected))
                }
            }
            .padding(16)
            // Clear of a floating scene panel that reaches down here (BX-48).
            .padding(.leading, floatingPanelInset)
        }
    }
}

enum TransformTool: String, CaseIterable, Identifiable {
    case move, rotate

    static let combinedControlsPreference = "workspace.combineMoveAndRotate"

    var id: Self { self }
    var title: String { self == .move ? "移动" : "旋转" }
    var symbol: String {
        self == .move ? "arrow.up.and.down.and.arrow.left.and.right" : "rotate.right"
    }
}

extension CollisionFilter {
    /// The workspace's collision shapes exist for hit tests only. A ray cast matches both sides
    /// of the filter, so the mask keeps every group except this one: casts still find the shapes,
    /// while two picking shapes never pair, so overlapping objects cost no contacts.
    static var pickingOnly: CollisionFilter {
        let picking = CollisionGroup(rawValue: 1 << 20)
        return CollisionFilter(group: picking, mask: CollisionGroup.all.subtracting(picking))
    }
}

private struct RealityViewportRepresentable: NSViewRepresentable {
    let state: SceneState
    /// Only invalidates the representable; `updateNSView` reads the current objects.
    let objectStructure: Int
    /// Only invalidates the representable when avatars appear or leave; `updateNSView` reads the current ones.
    let avatarIDs: [UUID]
    let preparedRoundPads: [UUID: RoundPadRefinement.Basis]
    let enabledImportedMembranes: Set<UUID>
    let placementPenetrationIDs: Set<UUID>
    let selection: UUID?
    let surfaceAuthoringAnchors: SceneState.SurfaceAuthoringAnchors?
    let localSpringForce: VRMLocalSpringForce?
    let springPosePick: SceneState.VRMSpringPosePick?
    let tool: TransformTool
    let combinesMoveAndRotate: Bool
    let showsOverlays: Bool
    @Binding var boxSelectionEnabled: Bool
    let framingRequest: Int
    let cameraRevision: UUID
    let navigationEnabled: Bool
    let onObjectTransformEnded: ((UUID?) -> Void)?
    let projectPreview: WorkspaceProjectPreview?
    let photoMaterials: [UUID: PhotoObjectMaterial]

    func makeNSView(context: Context) -> WorkspaceARView {
        let view = WorkspaceARView(frame: .zero)
        projectPreview?.viewport = view
        return view
    }

    func updateNSView(_ view: WorkspaceARView, context: Context) {
        // Read the objects now rather than in the body: their poses are not observed there,
        // so a copy taken by the body could be older than the entities already are.
        view.update(state: state, objects: state.workspaceObjectsIgnoringPose, avatars: state.vrm.subjectsIgnoringPose,
                    selection: selection,
                    surfaceAuthoringAnchors: surfaceAuthoringAnchors, localSpringForce: localSpringForce,
                    springPosePick: springPosePick, tool: tool,
                    combinesMoveAndRotate: combinesMoveAndRotate, showsOverlays: showsOverlays, framingRequest: framingRequest,
                    preparedRoundPads: preparedRoundPads,
                    enabledImportedMembranes: enabledImportedMembranes, cameraRevision: cameraRevision,
                    navigationEnabled: navigationEnabled,
                    placementPenetrationIDs: placementPenetrationIDs, onObjectTransformEnded: onObjectTransformEnded,
                    photoMaterials: photoMaterials)
        view.updateBoxSelection($boxSelectionEnabled)
    }
}

final class WorkspaceARView: ARView {
    private struct SurfaceEditMenuTarget {
        let selected: SceneObject
        let hit: WorkspaceSurfacePicker.Hit
    }

    private struct ImportedMembraneVisual {
        let bridge: ImportedMembraneViewportMesh
        let topology: UUID?
        let originals: [(node: Entity, model: ModelComponent)]
        let recyclableIdentity: ImportedSurfaceForce.GeometryIdentity?
        var surface: ImportedMembraneSurface?
    }

    private let anchor = AnchorEntity(world: .zero)
    private let camera = PerspectiveCamera()
    private let objectRoot = Entity()
    /// Ground, grid, handles, outlines and markers: everything the drawing reference view hides.
    private let overlayRoot = Entity()
    private var showsOverlays = true
    var viewPreferences = UserDefaults.standard
    private let gizmo = Entity()
    private var entities: [UUID: Entity] = [:]
    /// The size each prop's entity and placement outline were built at; a resize (BX-46) builds them again.
    private var builtSizes: [UUID: SIMD3<Float>] = [:]
    private var placementOutlines: [UUID: Entity] = [:]
    private var membraneVisuals: [UUID: (surface: ModelEntity, mesh: PhotoMesh)] = [:]
    private var roundOpenVisuals: [UUID: RoundOpenViewportMesh] = [:]
    private var photoMaterials: [UUID: PhotoObjectMaterial] = [:]
    private struct CrystalAppearance {
        let latex: PhotoCrystalLatex
        let originals: [(node: Entity, materials: [any RealityKit.Material])]
        let backSurface: ModelEntity?
    }
    private var crystalAppearances: [UUID: CrystalAppearance] = [:]
    private var importedMembraneVisuals: [UUID: ImportedMembraneVisual] = [:]
    private var preparedRoundPadVisuals: [UUID: (id: UUID, bridge: ImportedMembraneViewportMesh)] = [:]
    private var originalMembraneBridges: [UUID: ImportedMembraneViewportMesh] = [:]
    private var preparingMembraneViewport: (identity: ImportedSurfaceForce.GeometryIdentity, task: Task<Void, Never>)?
    private var avatarFrames: [UUID: WorkspaceAvatarFrames] = [:]
    private var moveHandles = Entity()
    private var rotationHandles = Entity()
    private struct HandleKey: Hashable {
        let tool: TransformTool
        let axis: Axis
    }
    /// The drawn parts of each arrow and ring, recoloured when the pointer is over them (BX-47).
    private var handleParts: [HandleKey: [ModelEntity]] = [:]
    private var hoveredHandle: (objectID: UUID, key: HandleKey)?
    private var highlightedHandle: HandleKey?
    private var hoverTrackingArea: NSTrackingArea?
    private weak var state: SceneState?
    private weak var poseObservedState: SceneState?
    private weak var membraneObservedState: SceneState?
    private var preparedRoundPads: [UUID: RoundPadRefinement.Basis] = [:]
    private var enabledImportedMembranes: Set<UUID> = []
    private var selectedObject: SceneObject?
    private var authoringAnchors: SceneState.SurfaceAuthoringAnchors?
    private var vrmAnchorMarkers: [UUID: ModelEntity] = [:]
    private var localSpringForce: VRMLocalSpringForce?
    private var springPosePick: SceneState.VRMSpringPosePick?
    private var springTailHandle: ModelEntity?
    private var vrmForceArrow: Entity?
    private var vrmForceDirectionHandle: ModelEntity?
    private var vrmForceArrowActive: Bool?
    private enum SurfaceMarkerKind: CaseIterable, Hashable { case force, sculpt }
    private var surfaceMarkers: [SurfaceMarkerKind: ModelEntity] = [:]
    /// One marker per anchor of the selected balloon, in its list order.
    private var fixedPointMarkers: [ModelEntity] = []
    private var tool: TransformTool = .move
    private var combinesMoveAndRotate = false
    private var framingRequest = 0
    private var pose = WorkspaceCamera()
    private var cameraRevision: UUID?
    private var navigationEnabled = true
    private var onObjectTransformEnded: ((UUID?) -> Void)?
    var mouseNavigation = WorkspaceMouseNavigation.shared
    var keyboardNavigation = WorkspaceKeyboardNavigation.shared
    private enum NavigationSource: Equatable {
        case key(UInt16, WorkspaceNavigationCommand)
        case mouse(button: Int, action: WorkspaceMouseNavigation.Action)
    }
    private var navigationStart: (source: NavigationSource, token: UUID?, camera: WorkspaceCamera)?
    private var navigationDrag: (point: CGPoint, hasMoved: Bool)?
    /// A Blender Shift/Option-left press waiting for the drag threshold before it navigates.
    private var pendingLeftNavigation: (point: CGPoint, action: WorkspaceMouseNavigation.Action, flags: NSEvent.ModifierFlags)?
    /// A Blender Option-left press held on an inflatable balloon (BX-51): one history row until the button goes up.
    private struct InflationHold {
        let objectID: UUID
        let token: UUID?
        let documentRevision: UUID
        let before: SceneObject.Inflation
        var deflates: Bool
    }
    private var inflationHold: InflationHold?
    // A release or drag can arrive after Undo, focus loss, or another physical button's down.
    private var capturedNavigationButtons = Set<Int>()
    private var mouseStart: CGPoint?
    private var lastPoint: CGPoint?
    private var didDrag = false
    private var pointerAction: PointerAction?
    private var pointerStart: (token: UUID?, selection: UUID?, listSelectionIDs: Set<UUID>, object: SceneObject?,
                               camera: WorkspaceCamera, cancelsWithEscape: Bool)?
    private var boxSelectionBinding: Binding<Bool>?
    private var boxSelectionEnabled = false
    private enum BoxSelectionOperation { case replace, add, subtract, toggle }
    private struct BoxSelectionDrag {
        let start: CGPoint
        let operation: BoxSelectionOperation
        let documentRevision: UUID
        let tool: TransformTool
        var moved = false
    }
    private var boxSelectionDrag: BoxSelectionDrag?
    private let boxSelectionOutline = BoxSelectionOutline(frame: .zero)
    private var rightClickPoint: CGPoint?
    /// A left press with Control held: the Mac's secondary click, handled as the right button throughout (BX-51, as in
    /// BalloonSpace 2D): a click opens the surface menu, a drag orbits.
    private var controlClick = false
    private var rightOrbitStart: (token: UUID?, camera: WorkspaceCamera)?
    private enum ScrollSource { case wheel, phasedScroll, pinch }
    private struct ScrollGesture {
        let source: ScrollSource
        let action: WorkspaceMouseNavigation.Action
        let token: UUID?
        let start: WorkspaceCamera
        let unphased: Bool
        var fingerLifted = false
        var wheelDirection: FloatingPointSign?
    }
    private var scrolling: ScrollGesture?
    private var interruptedBurst: (source: ScrollSource, lastEvent: ContinuousClock.Instant, wheelDirection: FloatingPointSign?)?
    private var scrollEndTask: Task<Void, Never>?
    private static let scrollTail = Duration.milliseconds(200)
    private var surfaceMenuTask: Task<Void, Never>?
    #if BALLOONBOX_OFFSCREEN
    /// How often SwiftUI has updated this view (`updateNSView`), for the drag-cost diagnostic.
    private(set) var offscreenUpdateCount = 0
    #endif
    private static let pointerDragThreshold: Float = 3
    private static let floorWidth: Float = 16
    fileprivate static let heartPreview = try? HeartPreviewMesh.makeMesh()

    required init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureScene()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureScene()
    }

    fileprivate func update(
        state: SceneState,
        objects: [SceneObject],
        avatars: [VRMPhotoSubject] = [],
        selection: UUID?,
        surfaceAuthoringAnchors: SceneState.SurfaceAuthoringAnchors? = nil,
        localSpringForce: VRMLocalSpringForce? = nil,
        springPosePick: SceneState.VRMSpringPosePick? = nil,
        tool: TransformTool,
        combinesMoveAndRotate: Bool = false,
        showsOverlays: Bool = true,
        framingRequest: Int,
        preparedRoundPads: [UUID: RoundPadRefinement.Basis] = [:],
        enabledImportedMembranes: Set<UUID> = [],
        cameraRevision: UUID? = nil,
        navigationEnabled: Bool = true,
        placementPenetrationIDs: Set<UUID> = [],
        onObjectTransformEnded: ((UUID?) -> Void)? = nil,
        photoMaterials: [UUID: PhotoObjectMaterial] = [:]
    ) {
        #if BALLOONBOX_OFFSCREEN
        offscreenUpdateCount += 1
        #endif
        if let drag = boxSelectionDrag,
           !navigationEnabled || drag.documentRevision != state.openedDocumentRevision || drag.tool != state.transformTool {
            clearBoxSelection()
        }
        if let hold = inflationHold,
           hold.documentRevision != state.openedDocumentRevision || state.workspaceObject(hold.objectID)?.inflation == nil {
            // Closing the history row edits observed state, so leave the view update first.
            DispatchQueue.main.async { [weak self] in
                if self?.inflationHold?.objectID == hold.objectID { self?.endInflationHold() }
            }
        }
        let revision = cameraRevision ?? state.viewCameraRevision
        if self.state !== state || self.cameraRevision != revision {
            if self.state !== state {
                preparingMembraneViewport?.task.cancel()
                preparingMembraneViewport = nil
            }
            finishInteractions()
            self.cameraRevision = revision
            self.state = state
            self.framingRequest = framingRequest
            pose = state.editorCamera
            updateCamera()
        }
        if self.navigationEnabled && !navigationEnabled {
            finishInteractions()
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        }
        if case .handle(let active) = pointerAction, !combinesMoveAndRotate, active.tool != tool {
            finishDrag()
        }
        if self.showsOverlays != showsOverlays {
            // A hidden handle or marker must not keep an edit it no longer shows.
            if !showsOverlays, pointerAction != nil { finishDrag() }
            self.showsOverlays = showsOverlays
            overlayRoot.isEnabled = showsOverlays
        }
        self.navigationEnabled = navigationEnabled
        self.onObjectTransformEnded = onObjectTransformEnded
        self.photoMaterials = photoMaterials
        self.tool = tool
        self.combinesMoveAndRotate = combinesMoveAndRotate
        observeObjectPoses(of: state)
        observeMembranes(of: state)
        self.preparedRoundPads = preparedRoundPads
        self.enabledImportedMembranes = enabledImportedMembranes

        let identifiers = Set(objects.map(\.id))
        builtSizes = builtSizes.filter { identifiers.contains($0.key) }
        for id in entities.keys.filter({ !identifiers.contains($0) }) {
            entities.removeValue(forKey: id)?.removeFromParent()
            membraneVisuals.removeValue(forKey: id)
            roundOpenVisuals.removeValue(forKey: id)
            crystalAppearances.removeValue(forKey: id)
            removeImportedMembraneVisual(for: id, restoringOriginal: false)
            originalMembraneBridges.removeValue(forKey: id)
        }
        preparedRoundPadVisuals = preparedRoundPadVisuals.filter { preparedRoundPads[$0.key]?.id == $0.value.id }
        let avatarIDs = Set(avatars.map(\.id))
        for id in avatarFrames.keys.filter({ !avatarIDs.contains($0) }) {
            avatarFrames.removeValue(forKey: id)?.submit(nil, to: objectRoot)
        }
        for avatar in avatars {
            let id = avatar.id
            let frames = avatarFrames[id] ?? WorkspaceAvatarFrames { [weak self] in
                guard let self, self.selectedObject?.id == id,
                      self.localSpringForce != nil || self.springPosePick != nil else { return }
                self.updateSurfaceMarkers()
            }
            avatarFrames[avatar.id] = frames
            frames.submit(avatar, to: objectRoot)
            if let bridge = frames.bridge { entities[avatar.id] = bridge.root }
        }
        let membranes = state.membraneDisplaySurfacesIgnoringChanges
        let importedMembranes = state.importedMembraneSurfacesIgnoringChanges
        for object in objects where object.kind != .vrm {
            if !object.isBalloon, let built = builtSizes[object.id], built != object.size {
                entities.removeValue(forKey: object.id)?.removeFromParent()
                placementOutlines.removeValue(forKey: object.id)?.removeFromParent()
            }
            builtSizes[object.id] = object.size
            let entity = entities[object.id] ?? addEntity(for: object)
            updatePlacement(of: object, on: entity)
            updateInflation(of: object)
            updateMembranes(of: object, on: entity, membranes: membranes, importedMembranes: importedMembranes)
        }

        prepareSelectedMembraneViewport(in: state)
        updatePlacementOutlines(objects, ids: placementPenetrationIDs.intersection(identifiers))
        selectedObject = objects.first { $0.id == selection }
        authoringAnchors = surfaceAuthoringAnchors
        self.localSpringForce = localSpringForce
        self.springPosePick = springPosePick
        if case .springTail(let spring) = pointerAction,
           springPosePick?.actor != spring.edit.actor || springPosePick?.node != spring.edit.node {
            finishDrag()
        }
        if case .vrmAnchor(let drag) = pointerAction, selection != drag.actor ||
            !state.vrm.anchorsIgnoringChanges(for: drag.actor).contains(where: { $0.id == drag.anchor.id }) {
            finishDrag()
        }
        updateGizmo()
        updateSurfaceMarkers()
        updateAccessibilitySummary(objects: objects, selectionCount: state.listSelectionIDs.count,
                                   penetrating: placementPenetrationIDs.intersection(identifiers))

        if self.framingRequest != framingRequest {
            self.framingRequest = framingRequest
            guard navigationEnabled, let selectedObject else { return }
            let aspectRatio = bounds.height > 0 ? Float(bounds.width / bounds.height) : 1
            var target = pose
            target.frame(selectedObject, aspectRatio: aspectRatio)
            setCamera(target, action: "聚焦选中物体")
            if navigationEnabled { window?.makeFirstResponder(self) }
        }
    }

    /// Placed objects' and avatars' poses change on every drag event and running step, a person's anchors on every
    /// marker drag event, a force draft's direction on every arrow drag event. Apply them here, coalesced to one pass per
    /// main-actor turn, instead of through SwiftUI and `update`. (Observable reads in `updateNSView` count as the representable's dependencies, so `update` reads
    /// these only through the untracked accessors.)
    private func observeObjectPoses(of state: SceneState) {
        guard poseObservedState !== state else { return }
        poseObservedState = state
        withObservationTracking {
            _ = state.objectPoseRevision
            _ = state.vrm.subjects
            for id in state.vrm.characterIDs { _ = state.vrm.anchors(for: id) }
            _ = state.vrmForceDraft
        } onChange: { [weak self, weak state] in
            // Called before the change is stored; apply it once the mutation has finished.
            Task { @MainActor [weak self, weak state] in
                guard let self, let state, self.state === state, self.poseObservedState === state else { return }
                self.poseObservedState = nil
                self.applyObjectPoses(of: state)
            }
        }
    }

    private func applyObjectPoses(of state: SceneState) {
        observeObjectPoses(of: state)
        for object in state.objectsIgnoringPose {
            if let entity = entities[object.id] { updatePlacement(of: object, on: entity) }
            updateInflation(of: object)
            if let outline = placementOutlines[object.id] { updatePlacement(of: object, on: outline) }
        }
        // `update` adds and removes avatars; this follows their placement and presented pose.
        for avatar in state.vrm.subjectsIgnoringPose {
            avatarFrames[avatar.id]?.submit(avatar, to: objectRoot)
        }
        if let id = selectedObject?.id, let current = state.workspaceObjectIgnoringPose(id) { selectedObject = current }
        updateGizmo()
        updateSurfaceMarkers()
    }

    private func updateMembranes(of object: SceneObject, on entity: Entity,
                                 membranes: [UUID: MembraneSnapshot.Display],
                                 importedMembranes: [UUID: ImportedMembraneSurface]) {
        guard object.isBalloon else { return }
        defer { updateCrystalAppearance(of: object, on: entity) }
        if object.kind == .balloon {
            if let experimental = membranes[object.id] {
                updateImportedMembrane(nil, enabled: false, on: entity, object: object)
                updateMembrane(experimental, on: entity, object: object)
            } else {
                updateMembrane(nil, on: entity, object: object)
                updateImportedMembrane(importedMembranes[object.id], enabled: enabledImportedMembranes.contains(object.id),
                                       on: entity, object: object)
            }
        }
        if object.importedAsBalloon {
            if let basis = preparedRoundPads[object.id] { prepareImportedMembraneVisual(basis, on: entity, object: object) }
            updateImportedMembrane(importedMembranes[object.id], enabled: enabledImportedMembranes.contains(object.id),
                                   on: entity, object: object)
        }
    }

    private func updateCrystalAppearance(of object: SceneObject, on entity: Entity) {
        let material = photoMaterials[object.id] ?? (object.usesCrystalBalloonDefault ? .preset(.defaultCrystal) : nil)
        let latex: PhotoCrystalLatex?
        if case .preset(let preset) = material { latex = preset.crystal }
        else { latex = nil }
        if let open = roundOpenVisuals[object.id] {
            open.setCrystal(latex)
            return
        }

        let previous = crystalAppearances[object.id]
        let nodes: [Entity]
        if let bridge = importedMembraneVisuals[object.id]?.bridge { nodes = [bridge.entity] }
        else if let membrane = membraneVisuals[object.id]?.surface { nodes = [membrane] }
        else { nodes = Self.modelNodes(in: entity, excluding: previous?.backSurface).map(\.node) }
        if let previous, previous.latex == latex,
           previous.originals.map({ ObjectIdentifier($0.node) }) == nodes.map(ObjectIdentifier.init) { return }
        if let previous {
            crystalAppearances.removeValue(forKey: object.id)
            previous.backSurface?.parent?.components.remove(ModelSortGroupComponent.self)
            previous.backSurface?.removeFromParent()
            for saved in previous.originals {
                guard var component = saved.node.components[ModelComponent.self] else { continue }
                component.materials = saved.materials
                saved.node.components.set(component)
            }
        }
        guard let latex else { return }
        // Heart P3 is a single consistently wound sheet. The back-facing wall must blend before
        // the front-facing wall. Both passes still depth-test against solid objects in the scene.
        let ordered = object.kind == .balloon && Self.heartPreview != nil && nodes.count == 1
        var backSurface: ModelEntity?
        let originals = nodes.compactMap { node -> (Entity, [any RealityKit.Material])? in
            guard var component = node.components[ModelComponent.self] else { return nil }
            let original = component.materials
            var replacement = latex.workspaceMaterial(isRoll: node.name == "rolled lip")
            if ordered {
                let group = ModelSortGroup()
                var back = replacement
                back.faceCulling = .front
                replacement.faceCulling = .back
                let surface = ModelEntity(mesh: component.mesh, materials: original.map { _ in back })
                surface.name = "crystal back surface"
                surface.components.set(ModelSortGroupComponent(group: group, order: 0))
                node.components.set(ModelSortGroupComponent(group: group, order: 1))
                node.addChild(surface)
                backSurface = surface
            }
            component.materials = original.map { _ in replacement }
            node.components.set(component)
            return (node, original)
        }
        crystalAppearances[object.id] = CrystalAppearance(latex: latex, originals: originals, backSurface: backSurface)
    }

    /// A membrane bridge should keep the authored material when it replaces a tinted source node.
    private func originalModelNodes(in root: Entity, objectID: UUID) -> [(node: Entity, model: ModelComponent)] {
        let appearance = crystalAppearances[objectID]
        let materials = appearance?.originals ?? []
        return Self.modelNodes(in: root, excluding: appearance?.backSurface).map { node, component in
            var model = component
            if let original = materials.first(where: { $0.node === node }) { model.materials = original.materials }
            return (node, model)
        }
    }

    /// A running press changes the membrane surfaces on every step. Apply them here, coalesced to
    /// one pass per main-actor turn, instead of through SwiftUI and `update`.
    private func observeMembranes(of state: SceneState) {
        guard membraneObservedState !== state else { return }
        membraneObservedState = state
        withObservationTracking {
            _ = state.membraneSurfaceRevision
        } onChange: { [weak self, weak state] in
            Task { @MainActor [weak self, weak state] in
                guard let self, let state, self.state === state, self.membraneObservedState === state else { return }
                self.membraneObservedState = nil
                self.applyMembranes(of: state)
            }
        }
    }

    private func applyMembranes(of state: SceneState) {
        observeMembranes(of: state)
        let membranes = state.membraneDisplaySurfacesIgnoringChanges
        let importedMembranes = state.importedMembraneSurfacesIgnoringChanges
        // `update` adds and removes entities; this follows the surfaces of those it placed.
        for object in state.workspaceObjectsIgnoringPose where object.kind == .balloon || object.importedAsBalloon {
            guard let entity = entities[object.id] else { continue }
            updateMembranes(of: object, on: entity, membranes: membranes, importedMembranes: importedMembranes)
        }
        updateSurfaceMarkers()
    }

    /// An inflatable balloon's surface follows its gas (BX-42).
    private func updateInflation(of object: SceneObject) {
        guard let visual = roundOpenVisuals[object.id], let air = object.inflation?.air,
              let balloon = object.kind.roundOpenBalloon else { return }
        visual.request(air: air, from: balloon)
    }

    private func updatePlacement(of object: SceneObject, on entity: Entity) {
        var placement = entity.transform
        let rotation = object.orientation
        guard placement.translation != object.position || placement.rotation.vector != rotation.vector else { return }
        // Preserve the scale chosen by the model or its current membrane visual.
        placement.translation = object.position
        placement.rotation = rotation
        entity.transform = placement
    }

    // MARK: Accessibility

    /// VoiceOver reads the viewport as one element. Its value names the selection and the
    /// penetrations that the viewport otherwise shows only as orange outlines.
    private(set) var accessibilitySummary = "未选择对象"

    private func updateAccessibilitySummary(objects: [SceneObject], selectionCount: Int, penetrating: Set<UUID>) {
        var parts: [String] = []
        if let selectedObject {
            parts.append(selectionCount > 1 ? "已选中 \(selectionCount) 项，主选中「\(selectedObject.name)」"
                                            : "已选中「\(selectedObject.name)」")
        } else {
            parts.append(selectionCount > 0 ? "已选中 \(selectionCount) 项" : "未选择对象")
        }
        let penetratingObjects = objects.filter { penetrating.contains($0.id) }
        let actors = penetratingObjects.filter { $0.kind == .vrm }.map(\.name)
        let props = penetratingObjects.filter { $0.kind != .vrm }.map(\.name)
        if !props.isEmpty { parts.append("与其他物体穿入：" + props.joined(separator: "、")) }
        if !actors.isEmpty { parts.append("锚点穿入人物碰撞体：" + actors.joined(separator: "、")) }
        let summary = parts.joined(separator: "。")
        guard summary != accessibilitySummary else { return }
        accessibilitySummary = summary
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityRoleDescription() -> String? { "3D视口" }
    override func accessibilityLabel() -> String? { "场景视口" }
    override func accessibilityValue() -> Any? { accessibilitySummary }
    override func accessibilityHelp() -> String? {
        WorkspaceNavigationSettings.viewportHelp(for: mouseNavigation) +
            "视口获得键盘焦点后可用键盘导航，快捷键可在「工作区设置」中查看和更改。"
    }

    // With Full Keyboard Access, Tab focus on the viewport shows the system focus ring, as on
    // other focusable views. A pointer click keeps the viewport unframed.
    override var focusRingMaskBounds: NSRect { NSApp?.isFullKeyboardAccessEnabled == true ? bounds : .zero }
    override func drawFocusRingMask() { bounds.fill() }

    private func updatePlacementOutlines(_ objects: [SceneObject], ids: Set<UUID>) {
        for id in placementOutlines.keys.filter({ !ids.contains($0) }) {
            placementOutlines.removeValue(forKey: id)?.removeFromParent()
        }
        for object in objects where ids.contains(object.id) {
            let outline = placementOutlines[object.id] ?? makePlacementOutline(size: object.size)
            if outline.parent == nil {
                overlayRoot.addChild(outline)
                placementOutlines[object.id] = outline
            }
            updatePlacement(of: object, on: outline)
        }
    }

    private func makePlacementOutline(size: SIMD3<Float>) -> Entity {
        // A display-only outline follows the object's local bounds and has no picking shapes.
        let outline = Entity()
        let width = simd_reduce_max(size) * 0.012
        let halfSize = size * 0.5 + SIMD3<Float>(repeating: width)
        let mesh = MeshResource.generateBox(size: 1)
        let material = UnlitMaterial(color: .systemOrange)
        for axis in 0..<3 {
            let firstSide = (axis + 1) % 3
            let secondSide = (axis + 2) % 3
            for firstSign: Float in [-1, 1] {
                for secondSign: Float in [-1, 1] {
                    let edge = ModelEntity(mesh: mesh, materials: [material])
                    var position = SIMD3<Float>.zero
                    position[firstSide] = firstSign * halfSize[firstSide]
                    position[secondSide] = secondSign * halfSize[secondSide]
                    var scale = SIMD3<Float>(repeating: width)
                    scale[axis] = 2 * halfSize[axis] + width
                    edge.position = position
                    edge.scale = scale
                    outline.addChild(edge)
                }
            }
        }
        return outline
    }

    /// Allocate the native buffers when the source topology arrives, ahead of
    /// any pressure update. The bridge stays detached until this topology is shown.
    private func prepareImportedMembraneVisual(_ basis: RoundPadRefinement.Basis, on root: Entity,
                                               object: SceneObject) {
        guard preparedRoundPadVisuals[object.id]?.id != basis.id else { return }
        if let visual = importedMembraneVisuals[object.id], visual.topology == basis.id {
            preparedRoundPadVisuals[object.id] = (basis.id, visual.bridge)
            return
        }
        guard let original = importedMembraneVisuals[object.id]?.originals.first?.model ?? originalModelNodes(in: root, objectID: object.id).first?.model,
              let bridge = try? ImportedMembraneViewportMesh(part: basis.mesh, materials: original.materials) else { return }
        preparedRoundPadVisuals[object.id] = (basis.id, bridge)
    }

    private func updateImportedMembrane(_ surface: ImportedMembraneSurface?, enabled: Bool, on root: Entity,
                                        object: SceneObject) {
        if !enabled {
            removeImportedMembraneVisual(for: object.id)
            return
        }
        let topology = surface?.roundPad?.basis.id
        let previous = importedMembraneVisuals[object.id]
        if var visual = previous, visual.topology == topology {
            if visual.surface != surface {
                visual.bridge.apply(surface)
                visual.surface = surface
                importedMembraneVisuals[object.id] = visual
            }
            return
        }
        guard let surface else {
            removeImportedMembraneVisual(for: object.id)
            return
        }
        // The deformed copy replaces every source part, so hide (and later restore) all of them.
        let originals = previous?.originals ?? originalModelNodes(in: root, objectID: object.id)
        guard let first = originals.first else { return }
        let recyclableIdentity: ImportedSurfaceForce.GeometryIdentity?
        if topology == nil, object.importedAsBalloon, case .imported(let model) = object.kind {
            recyclableIdentity = model.membraneViewportIdentity
        } else {
            recyclableIdentity = nil
        }
        let bridge: ImportedMembraneViewportMesh
        if let topology, let prepared = preparedRoundPadVisuals[object.id], prepared.id == topology {
            bridge = prepared.bridge
        } else if topology == nil, let baseline = originalMembraneBridges[object.id] {
            bridge = baseline
        } else if let recyclableIdentity, state?.selection == object.id,
                  let prepared = state?.takeMembraneViewport(for: recyclableIdentity) {
            prepared.useMaterials(of: originals.map(\.model))
            bridge = prepared
        } else if let basis = surface.roundPad?.basis.mesh {
            guard let created = try? ImportedMembraneViewportMesh(part: basis, materials: first.model.materials) else { return }
            bridge = created
        } else {
            guard let shell = Self.authoringSurface(for: object)?.surface,
                  let created = try? ImportedMembraneViewportMesh(surface: shell, materials: []) else { return }
            created.useMaterials(of: originals.map(\.model))
            bridge = created
            if topology == nil, object.importedAsBalloon, case .imported(let model) = object.kind, model.isExactRoundNormalCarrier {
                originalMembraneBridges[object.id] = bridge
            }
        }
        // Built-in roots already carry the object size (including legacy
        // picking shape). The sparse bridge is already in object-local metres.
        if object.kind == .balloon { bridge.entity.scale = SIMD3<Float>(repeating: 1) / object.size }
        bridge.apply(surface)
        previous?.bridge.entity.removeFromParent()
        root.addChild(bridge.entity)
        if previous == nil {
            for original in originals { original.node.components.remove(ModelComponent.self) }
        }
        importedMembraneVisuals[object.id] = ImportedMembraneVisual(bridge: bridge, topology: topology,
            originals: originals, recyclableIdentity: recyclableIdentity, surface: surface)
    }

    private func removeImportedMembraneVisual(for id: UUID, restoringOriginal: Bool = true) {
        guard let visual = importedMembraneVisuals.removeValue(forKey: id) else { return }
        visual.bridge.entity.removeFromParent()
        if restoringOriginal {
            for original in visual.originals { original.node.components.set(original.model) }
        }
        if let state, let selected = state.selection, importedMembraneVisuals[selected] == nil,
           let identity = visual.recyclableIdentity {
            state.offerMembraneViewport(.init(identity: identity, bridge: visual.bridge))
        }
    }

    private func prepareSelectedMembraneViewport(in state: SceneState) {
        guard navigationEnabled, let selection = state.selection, importedMembraneVisuals[selection] == nil,
              let model = state.selectedMembraneViewportModel, let identity = model.membraneViewportIdentity,
              !state.hasReadyMembraneViewport(for: identity) else {
            preparingMembraneViewport?.task.cancel()
            preparingMembraneViewport = nil
            return
        }
        if preparingMembraneViewport?.identity == identity { return }
        preparingMembraneViewport?.task.cancel()
        let task = Task { [weak self, weak state] in
            let ready = try? await model.prepareMembraneViewport()
            guard !Task.isCancelled, let self, let state, self.state === state else { return }
            self.preparingMembraneViewport = nil
            if let ready, let selected = state.selection, self.importedMembraneVisuals[selected] == nil {
                state.offerMembraneViewport(ready)
            }
        }
        preparingMembraneViewport = (identity, task)
    }

    private static func authoringSurface(for object: SceneObject) -> (surface: BalloonSurface, modelID: UUID)? {
        switch object.kind {
        case .balloon:
            guard heartPreview != nil, let surface = HeartPreviewMesh.balloonSurface(size: object.size) else { return nil }
            return (surface, object.id)
        case .imported(let model):
            guard object.importedAsBalloon, let surface = model.balloonSurface else { return nil }
            return (surface, model.id)
        default:
            return nil
        }
    }

    /// The object's source model nodes in the order `ImportedModel.photoParts` numbers them:
    /// enabled nodes with a model, depth first, starting at the placed model (the root's first child).
    private static func modelNodes(in root: Entity, excluding excluded: Entity?) -> [(node: Entity, model: ModelComponent)] {
        var found: [(node: Entity, model: ModelComponent)] = []
        func collect(_ node: Entity) {
            guard node.isEnabled, node !== excluded else { return }
            if let model = node.components[ModelComponent.self] { found.append((node, model)) }
            for child in node.children { collect(child) }
        }
        if let placed = root.children.first { collect(placed) }
        return found
    }

    private func updateMembrane(_ display: MembraneSnapshot.Display?, on root: Entity, object: SceneObject) {
        guard let display else {
            if let visual = membraneVisuals.removeValue(forKey: object.id) {
                visual.surface.removeFromParent()
                for child in root.children { child.isEnabled = true }
                root.scale = object.size
            }
            return
        }
        let existing = membraneVisuals[object.id]
        guard existing?.mesh != display.mesh, let mesh = try? display.makeMesh() else { return }
        if let existing {
            existing.surface.model?.mesh = mesh
            if let back = crystalAppearances[object.id]?.backSurface, back.parent === existing.surface {
                back.model?.mesh = mesh
            }
            membraneVisuals[object.id] = (existing.surface, display.mesh)
        } else {
            for child in root.children { child.isEnabled = false }
            let surface = ModelEntity(mesh: mesh, materials: [balloonMaterial()])
            surface.generateCollisionShapes(recursive: false)
            Self.limitToPicking(surface)
            root.scale = .one
            root.addChild(surface)
            membraneVisuals[object.id] = (surface, display.mesh)
        }
    }

    private func configureScene() {
        environment.background = .color(color(0.12, 0.15, 0.19))
        scene.anchors.append(anchor)
        anchor.addChild(camera)
        anchor.addChild(objectRoot)
        anchor.addChild(overlayRoot)
        overlayRoot.addChild(gizmo)
        camera.camera.fieldOfViewOrientation = .vertical
        updateCamera()
        addFloor()

        addLight(from: [-3, 4, 5], intensity: 2250, color: color(1, 0.93, 0.89))
        addLight(from: [4, 2, 1], intensity: 950, color: color(0.85, 0.92, 1))
        addLight(from: [0, 3, -4], intensity: 1800, color: color(0.79, 0.88, 1))

        moveHandles = makeMoveHandles()
        rotationHandles = makeRotationHandles()
        gizmo.addChild(moveHandles)
        gizmo.addChild(rotationHandles)
        gizmo.isEnabled = false

        setAccessibilityLabel("3D 场景视图")
        setAccessibilityHelp("点按选择物体。移动工具下可拖动物体。拖动背景可环绕，滚动或捏合可缩放。右键点按物体表面可设为观察中心。")
    }

    private func addFloor() {
        let floor = ModelEntity(
            mesh: .generatePlane(width: Self.floorWidth, depth: Self.floorWidth),
            materials: [UnlitMaterial(color: color(0.17, 0.20, 0.24))]
        )
        overlayRoot.addChild(floor)

        // One entity with one part per line colour, instead of an entity per line.
        let regular = UnlitMaterial(color: color(0.21, 0.25, 0.29))
        let center = UnlitMaterial(color: color(0.26, 0.30, 0.35))
        var lines = [GridLines(material: 0), GridLines(material: 1)]
        for line in -14...14 {
            let offset = Float(line) / 2
            let part = line.isMultiple(of: 4) ? 1 : 0
            lines[part].addBox(center: [0, 0.003, offset], size: [14, 0.002, 0.009])
            lines[part].addBox(center: [offset, 0.003, 0], size: [0.009, 0.002, 14])
        }
        guard let mesh = try? MeshResource.generate(from: lines.map(\.descriptor)) else { return }
        overlayRoot.addChild(ModelEntity(mesh: mesh, materials: [regular, center]))
    }

    /// Boxes merged into one mesh part, each with its own flat-shaded faces.
    private struct GridLines {
        let material: UInt32
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []

        mutating func addBox(center: SIMD3<Float>, size: SIMD3<Float>) {
            let half = size / 2
            for axis in 0..<3 {
                for sign: Float in [-1, 1] {
                    // u × v points along the face normal, so each face winds counter-clockwise from outside.
                    let (first, second) = sign > 0 ? ((axis + 1) % 3, (axis + 2) % 3) : ((axis + 2) % 3, (axis + 1) % 3)
                    var normal = SIMD3<Float>.zero
                    normal[axis] = sign
                    var u = SIMD3<Float>.zero
                    u[first] = half[first]
                    var v = SIMD3<Float>.zero
                    v[second] = half[second]
                    let face = center + normal * half[axis]
                    let base = UInt32(positions.count)
                    positions += [face - u - v, face + u - v, face + u + v, face - u + v]
                    normals += Array(repeating: normal, count: 4)
                    indices += [base, base + 1, base + 2, base, base + 2, base + 3]
                }
            }
        }

        var descriptor: MeshDescriptor {
            var descriptor = MeshDescriptor(name: "Workspace grid")
            descriptor.positions = MeshBuffers.Positions(positions)
            descriptor.normals = MeshBuffers.Normals(normals)
            descriptor.primitives = .triangles(indices)
            descriptor.materials = .allFaces(material)
            return descriptor
        }
    }

    /// Picking-only shapes: hit tests still find them, but RealityKit pairs them with no other shape.
    private static func limitToPicking(_ entity: Entity) {
        if var collision = entity.components[CollisionComponent.self] {
            collision.filter = .pickingOnly
            entity.components.set(collision)
        }
        for child in entity.children { limitToPicking(child) }
    }

    private func addLight(from position: SIMD3<Float>, intensity: Float, color: NSColor) {
        let light = DirectionalLight()
        light.light = DirectionalLightComponent(color: color, intensity: intensity)
        light.look(at: [0, 0.8, 0], from: position, relativeTo: nil)
        anchor.addChild(light)
    }

    private func balloonMaterial() -> PhysicallyBasedMaterial {
        var latex = PhysicallyBasedMaterial()
        latex.baseColor = .init(tint: color(0.94, 0.27, 0.33))
        latex.roughness = 0.3
        latex.clearcoat = 0.22
        latex.clearcoatRoughness = 0.24
        return latex
    }

    private func addEntity(for object: SceneObject) -> Entity {
        let root = Entity()
        root.name = object.id.uuidString

        switch object.kind {
        case .balloon:
            let latex = balloonMaterial()
            if let mesh = Self.heartPreview {
                let surface = ModelEntity(mesh: mesh, materials: [latex])
                surface.scale = SIMD3<Float>(repeating: 1) / mesh.bounds.extents
                root.addChild(surface)
            } else {
                let rounded = Entity()
                let body = ModelEntity(mesh: Self.balloonMesh, materials: [latex])
                let neck = ModelEntity(
                    mesh: .generateCone(height: 0.105, radius: 0.057),
                    materials: [latex]
                )
                neck.position.y = -0.505
                let roll = ModelEntity(
                    mesh: .generateCylinder(height: 0.028, radius: 0.066),
                    materials: [latex]
                )
                roll.position.y = -0.553
                roll.name = "rolled lip"
                rounded.addChild(body)
                rounded.addChild(neck)
                rounded.addChild(roll)
                let bounds = rounded.visualBounds(relativeTo: rounded)
                rounded.scale = SIMD3<Float>(repeating: 1) / bounds.extents
                rounded.position = -bounds.center * rounded.scale
                root.addChild(rounded)
            }

        case .sphere:
            let material = SimpleMaterial(color: color(0.30, 0.65, 0.72), roughness: 0.48, isMetallic: false)
            root.addChild(ModelEntity(mesh: .generateSphere(radius: 0.5), materials: [material]))

        case .box:
            let material = SimpleMaterial(color: color(0.41, 0.51, 0.69), roughness: 0.59, isMetallic: false)
            root.addChild(ModelEntity(mesh: .generateBox(size: 1, cornerRadius: 0.05), materials: [material]))

        case .imported(let model):
            root.addChild(model.makeEntity())
        case .roundOpen(let balloon):
            // Its picking box follows the gas; see RoundOpenViewportMesh.
            if let air = object.inflation?.air {
                let sample = balloon.viewportSample(air: air)
                if let mesh = sample.dentMesh ?? balloon.undentedMesh(air: air),
                   let visual = try? RoundOpenViewportMesh(mesh, air: air, revision: sample.revision, from: balloon,
                                                           material: balloonMaterial()) {
                    root.addChild(visual.entity)
                    roundOpenVisuals[object.id] = visual
                }
            }
        case .vrm:
            return root  // The avatar frame bridge manages its entity and picking shapes.
        }

        if object.kind.roundOpenBalloon == nil { root.generateCollisionShapes(recursive: true) }
        Self.limitToPicking(root)
        switch object.kind {
        case .imported, .roundOpen: break
        default: root.scale = object.size
        }
        objectRoot.addChild(root)
        entities[object.id] = root
        return root
    }

    private static let balloonMesh: MeshResource = {
        let rings = 40
        let sides = 64
        var positions: [SIMD3<Float>] = [[0, -0.466, 0]]
        var normals: [SIMD3<Float>] = [[0, -1, 0]]
        let angleStep = Float.pi / Float(rings)

        for r in 1..<rings {
            let theta = Float(r) * angleStep
            let vertical = -cos(theta)
            let radial = sin(theta) * (0.48 + 0.093 * vertical)
            let verticalDerivative = 0.483 * sin(theta)
            let radialDerivative = cos(theta) * (0.48 + 0.093 * vertical) + 0.093 * pow(sin(theta), 2)
            for side in 0..<sides {
                let phi = 2 * Float.pi * Float(side) / Float(sides)
                positions.append([radial * cos(phi), 0.017 + 0.483 * vertical, radial * sin(phi)])
                normals.append(simd_normalize([verticalDerivative * cos(phi), -radialDerivative, verticalDerivative * sin(phi)]))
            }
        }

        let topIndex = UInt32(positions.count)
        positions.append([0, 0.5, 0])
        normals.append([0, 1, 0])

        var triangles: [UInt32] = []
        for side in 0..<sides {
            let next = UInt32((side + 1) % sides)
            let side = UInt32(side)
            triangles += [0, 1 + side, 1 + next]
            for ring in 0..<(rings - 2) {
                let base = 1 + UInt32(ring * sides)
                let upper = base + UInt32(sides)
                triangles += [base + side, upper + side, upper + next, base + side, upper + next, base + next]
            }
            let last = 1 + UInt32((rings - 2) * sides)
            triangles += [last + side, topIndex, last + next]
        }
        var descriptor = MeshDescriptor(name: "Balloon preview")
        descriptor.positions = .init(positions)
        descriptor.normals = .init(normals)
        descriptor.primitives = .triangles(triangles)
        return (try? MeshResource.generate(from: [descriptor])) ?? .generateSphere(radius: 0.5)
    }()

    override func layout() {
        super.layout()
        updateFieldOfView()
        updateSurfaceMarkers()
    }

    private func updateFieldOfView() {
        let aspect = bounds.height > 0 ? Double(bounds.width / bounds.height) : 1
        let angle = Float(pose.verticalFieldOfViewDegrees(aspectRatio: aspect))
        if angle != camera.camera.fieldOfViewInDegrees { camera.camera.fieldOfViewInDegrees = angle }
    }

    private func updateCamera() {
        updateFieldOfView()
        camera.look(at: pose.focus, from: pose.eye, relativeTo: nil)
        state?.editorCamera = pose
        updateSurfaceMarkers()
        // The handles moved on screen; the next pointer movement picks the hover again.
        if hoveredHandle != nil { clearHover() }
    }

    /// Workspace-only, depth-tested glyphs without collision shapes or photo geometry.
    private func updateSurfaceMarkers() {
        updateSpringTailHandle()
        updateVRMAnchorMarkers()
        var showsForceArrow = false
        defer {
            if !showsForceArrow, let arrow = vrmForceArrow, arrow.isEnabled {
                arrow.isEnabled = false
            }
        }
        guard let object = selectedObject, entities[object.id]?.isEnabledInHierarchy == true, bounds.height > 0 else {
            hideFixedPointMarkers()
            for marker in surfaceMarkers.values { marker.isEnabled = false }
            return
        }
        if object.kind == .vrm {
            hideFixedPointMarkers()
            // `update` runs inside SwiftUI's observation of `updateNSView`: reading the person's pose here would
            // make every drag event update the representable. The pose reaches here through `applyObjectPoses`.
            let actor = state?.vrm.subjectIgnoringPose(withID: object.id)
            if let pick = springPosePick, pick.actor == object.id, let part = actor?.avatar.sourcePart(for: pick.surface),
               let point = avatarFrames[object.id]?.markerPoint(at: pick.surface, part: part) {
                let normal = simd_dot(point.normal, pose.eye - point.position) > 0 ? point.normal : -point.normal
                updateSurfaceMarker(.sculpt, point: (point.position, normal), object: object)
            } else {
                surfaceMarkers[.sculpt]?.isEnabled = false
            }
            // The draft's current direction, untracked; `observeObjectPoses` follows it.
            if localSpringForce != nil, let localSpringForce = state?.shownVRMSpringForceIgnoringDirection(for: object.id),
               let actor, let part = actor.avatar.sourcePart(for: localSpringForce.attachment),
               let point = avatarFrames[object.id]?.markerPoint(at: localSpringForce.attachment, part: part) {
                // Hair can be double-sided. Keep the small depth offset on the viewed side.
                let facing = simd_dot(point.normal, pose.eye - point.position) > 0 ? point.normal : -point.normal
                updateSurfaceMarker(.force, point: (point.position, facing), object: object)
                if let direction = localSpringForce.unitDirection, let marker = surfaceMarkers[.force], marker.isEnabled {
                    updateVRMForceArrow(at: marker, direction: object.orientation.act(direction),
                                        active: state?.vrmForceDraftIgnoringChanges?.actor != object.id && localSpringForce.isEnabled && localSpringForce.magnitude > 0)
                    showsForceArrow = true
                }
            } else {
                surfaceMarkers[.force]?.isEnabled = false
            }
            return
        }
        guard let anchors = authoringAnchors, object.id == anchors.objectID else {
            for marker in surfaceMarkers.values { marker.isEnabled = false }
            hideFixedPointMarkers()
            return
        }
        updateFixedPointMarkers(anchors.fixedPoints, on: object)
        guard anchors.force != nil || anchors.sculpt != nil,
              let basis = Self.authoringSurface(for: object).map({ (mesh: $0.surface.mesh, modelID: $0.modelID) }) else {
            for marker in surfaceMarkers.values { marker.isEnabled = false }
            return
        }
        // Follow the triangle that is actually displayed, including its sparse edits.
        let edits = importedMembraneVisuals[object.id]?.surface?.edits ?? []
        let objectPose = MembranePose(object)
        for kind in SurfaceMarkerKind.allCases {
            let markerAnchor = kind == .force ? anchors.force : anchors.sculpt
            // One marker is sufficient when both controls name the same source point.
            guard let markerAnchor, markerAnchor.modelID == basis.modelID,
                  !(kind == .sculpt && anchors.force == anchors.sculpt),
                  let point = Self.surfaceMarkerPoint(markerAnchor, mesh: basis.mesh, edits: edits, objectPose: objectPose) else {
                surfaceMarkers[kind]?.isEnabled = false
                continue
            }
            updateSurfaceMarker(kind, point: point, object: object)
        }
    }

    private func updateVRMAnchorMarkers() {
        // Current placement and anchors, untracked, as in `updateSurfaceMarkers`: `observeObjectPoses` follows both.
        let actor = selectedObject.flatMap { state?.vrm.subjectIgnoringPose(withID: $0.id) }
        let visible = navigationEnabled && bounds.height > 0 && actor.map {
            entities[$0.id]?.isEnabledInHierarchy == true
        } == true
        let anchors = visible ? actor.flatMap { state?.vrm.anchorsIgnoringChanges(for: $0.id) } ?? [] : []
        let ids = Set(anchors.map(\.id))
        for id in vrmAnchorMarkers.keys.filter({ !ids.contains($0) }) {
            vrmAnchorMarkers.removeValue(forKey: id)?.removeFromParent()
        }
        guard let actor, let object = selectedObject else { return }
        for value in anchors {
            let position = actor.scenePoint(fromModelOffset: value.targetInModel)
            let marker = vrmAnchorMarkers[value.id] ?? newAnchorMarker()
            vrmAnchorMarkers[value.id] = marker
            showAnchorMarker(marker, at: position, active: value.isEnabled, object: object)
        }
    }

    private func updateSpringTailHandle() {
        guard navigationEnabled, let state, let pick = springPosePick, state.selectedVRMSpringPosePick == pick,
              entities[pick.actor]?.isEnabledInHierarchy == true, avatarFrames[pick.actor]?.appliedPose != nil,
              let tail = try? state.vrm.displayedSpringSegment(for: pick.node, actor: pick.actor)?.tail,
              let projected = project(tail), bounds.contains(projected), bounds.height > 0 else {
            springTailHandle?.isEnabled = false
            return
        }
        let depth = -simd_dot(tail - pose.eye, pose.orbitDirection)
        guard depth > Float(PhotoCameraGeometry.nearDepth) else {
            springTailHandle?.isEnabled = false
            return
        }
        let radius = 16 * depth * tan(camera.camera.fieldOfViewInDegrees * .pi / 360) / Float(bounds.height)
        guard radius.isFinite, radius > 0 else { springTailHandle?.isEnabled = false; return }
        let marker: ModelEntity
        if let springTailHandle {
            marker = springTailHandle
        } else {
            marker = ModelEntity(mesh: .generateSphere(radius: 1), materials: [UnlitMaterial(color: .systemCyan)])
            overlayRoot.addChild(marker)
            springTailHandle = marker
        }
        marker.position = tail
        marker.scale = SIMD3<Float>(repeating: radius)
        marker.isEnabled = true
    }

    private func updateSurfaceMarker(_ kind: SurfaceMarkerKind, point: (position: SIMD3<Float>, normal: SIMD3<Float>),
                                     object: SceneObject) {
        let depth = -simd_dot(point.position - pose.eye, pose.orbitDirection)
        guard let screen = project(point.position), bounds.contains(screen),
              depth > Float(PhotoCameraGeometry.nearDepth),
              simd_dot(point.normal, pose.eye - point.position) > 0 else {
            surfaceMarkers[kind]?.isEnabled = false
            return
        }
        let angle = camera.camera.fieldOfViewInDegrees * .pi / 360
        let radius = min(7 * depth * tan(angle) / Float(bounds.height), 0.03 * simd_reduce_min(object.size))
        guard radius.isFinite, radius > 0 else {
            surfaceMarkers[kind]?.isEnabled = false
            return
        }
        let marker: ModelEntity
        if let existing = surfaceMarkers[kind] {
            marker = existing
        } else {
            let pigment: NSColor = kind == .force ? .systemOrange : .systemCyan
            marker = ModelEntity(mesh: .generateSphere(radius: 1), materials: [UnlitMaterial(color: pigment)])
            // No CollisionComponent or InputTargetComponent: existing picks ignore this entity.
            overlayRoot.addChild(marker)
            surfaceMarkers[kind] = marker
        }
        let position = point.position + 0.32 * radius * point.normal
        let scale = SIMD3<Float>(repeating: radius)
        if marker.position != position { marker.position = position }
        if marker.scale != scale { marker.scale = scale }
        if !marker.isEnabled { marker.isEnabled = true }
    }

    private func updateVRMForceArrow(at marker: ModelEntity, direction: SIMD3<Float>, active: Bool) {
        let arrow: Entity
        if let existing = vrmForceArrow {
            arrow = existing
        } else {
            arrow = Entity()
            let shaft = ModelEntity(mesh: .generateCylinder(height: 7, radius: 0.30), materials: [])
            shaft.position.y = 3.5
            let tip = ModelEntity(mesh: .generateCone(height: 2.5, radius: 1.1), materials: [])
            tip.position.y = 8
            arrow.addChild(shaft)
            arrow.addChild(tip)
            let handle = ModelEntity(mesh: .generateSphere(radius: 1), materials: [])
            handle.scale = SIMD3(repeating: 2)
            handle.position.y = tip.position.y + 1.25
            arrow.addChild(handle)
            vrmForceDirectionHandle = handle
            overlayRoot.addChild(arrow)
            vrmForceArrow = arrow
        }
        if vrmForceArrowActive != active {
            let color: NSColor = active ? .systemOrange : .systemTeal
            for case let part as ModelEntity in arrow.children {
                part.model?.materials = [UnlitMaterial(color: color)]
            }
            vrmForceArrowActive = active
        }
        let position = marker.position
        let rotation = simd_quatf(from: [0, 1, 0], to: direction)
        let scale = marker.scale * 0.60
        let placement = arrow.transform
        if placement.translation != position || placement.rotation.vector != rotation.vector || placement.scale != scale {
            arrow.transform = Transform(scale: scale, rotation: rotation, translation: position)
        }
        if !arrow.isEnabled { arrow.isEnabled = true }
    }

    private func updateFixedPointMarkers(_ points: [ImportedSurfaceAnchor.Checkpoint], on object: SceneObject) {
        while fixedPointMarkers.count < points.count { fixedPointMarkers.append(newAnchorMarker()) }
        let solvable = state?.canSolveSurfaceAnchor(on: object.id) == true
        for (index, marker) in fixedPointMarkers.enumerated() {
            guard points.indices.contains(index) else {
                if marker.isEnabled { marker.isEnabled = false }
                continue
            }
            let point = points[index]
            showAnchorMarker(marker, at: SIMD3<Float>(point.worldTargetMetres), active: point.isEnabled && solvable,
                             object: object)
        }
    }

    private func hideFixedPointMarkers() {
        for marker in fixedPointMarkers where marker.isEnabled { marker.isEnabled = false }
    }

    private func newAnchorMarker() -> ModelEntity {
        let marker = ModelEntity(mesh: .generateSphere(radius: 1), materials: [UnlitMaterial(color: .systemYellow)])
        overlayRoot.addChild(marker)
        return marker
    }

    private func showAnchorMarker(_ marker: ModelEntity, at position: SIMD3<Float>, active: Bool, object: SceneObject) {
        let depth = -simd_dot(position - pose.eye, pose.orbitDirection)
        guard bounds.height > 0, depth > Float(PhotoCameraGeometry.nearDepth),
              let screen = project(position), bounds.contains(screen) else {
            marker.isEnabled = false
            return
        }
        let shade: NSColor = active ? .systemYellow : .systemGray
        let style = active ? "enabled" : "disabled"
        if marker.name != style {
            marker.model?.materials = [UnlitMaterial(color: shade)]
            marker.name = style
        }
        let halfAngle = camera.camera.fieldOfViewInDegrees * .pi / 360
        let radius = min(13 * depth * tan(halfAngle) / Float(bounds.height), 0.06 * simd_reduce_min(object.size))
        let scale = SIMD3<Float>(repeating: radius)
        if marker.position != position { marker.position = position }
        if marker.scale != scale { marker.scale = scale }
        if !marker.isEnabled { marker.isEnabled = true }
    }

    /// The shown anchor marker nearest the pointer, within 10 points, unless another object is in front.
    private func fixedPointDrag(at point: CGPoint, hit: (object: SceneObject, position: SIMD3<Float>)?) -> FixedPointDrag? {
        guard let object = selectedObject, let state, state.selection == object.id else { return nil }
        var nearest: (index: Int, target: SIMD3<Double>, distance: CGFloat)?
        for (index, fixedPoint) in state.importedSurfaceAnchors(on: object.id).enumerated()
            where fixedPointMarkers.indices.contains(index) && fixedPointMarkers[index].isEnabledInHierarchy {
            guard let screen = project(SIMD3<Float>(fixedPoint.worldTargetMetres)) else { continue }
            let distance = hypot(point.x - screen.x, point.y - screen.y)
            if distance <= 10, distance < (nearest?.distance ?? .infinity) {
                nearest = (index, fixedPoint.worldTargetMetres, distance)
            }
        }
        guard let nearest else { return nil }
        let target = SIMD3<Float>(nearest.target)
        if let hit, hit.object.id != object.id,
           simd_distance_squared(hit.position, pose.eye) < simd_distance_squared(target, pose.eye) { return nil }
        let normal = camera.orientation.act([0, 0, 1])
        guard let grab = planePoint(at: point, center: target, normal: normal) else { return nil }
        return FixedPointDrag(objectID: object.id, index: nearest.index, original: nearest.target, grab: grab, normal: normal)
    }

    private static func surfaceMarkerPoint(_ anchor: ImportedSurfaceForce.Anchor, mesh: PhotoMesh,
                                           edits: [ImportedMembraneSurface.VertexEdit], objectPose: MembranePose)
        -> (position: SIMD3<Float>, normal: SIMD3<Float>)? {
        let ids = anchor.corners
        guard (0..<3).allSatisfy({ mesh.positions.indices.contains(ids[$0]) }) else { return nil }
        // The renderer writes composed layers in publication order, not index order.
        // Read the same last edit for just these three vertices without rebuilding a map.
        var editedA: SIMD3<Float>?
        var editedB: SIMD3<Float>?
        var editedC: SIMD3<Float>?
        for edit in edits.reversed() {
            if edit.index == ids.x, editedA == nil { editedA = edit.position }
            if edit.index == ids.y, editedB == nil { editedB = edit.position }
            if edit.index == ids.z, editedC == nil { editedC = edit.position }
            if editedA != nil, editedB != nil, editedC != nil { break }
        }
        let a = SIMD3<Double>(editedA ?? mesh.positions[ids.x])
        let b = SIMD3<Double>(editedB ?? mesh.positions[ids.y])
        let c = SIMD3<Double>(editedC ?? mesh.positions[ids.z])
        let bary = anchor.barycentric
        let local = bary.x * a + bary.y * b + bary.z * c
        let cross = simd_cross(b - a, c - a)
        guard let normal = ImportedSurfaceForce.Control.unit(cross) else { return nil }
        return (SIMD3<Float>(objectPose.world(local)), SIMD3<Float>(objectPose.rotation.act(normal)))
    }

    private var handleRadius: Float {
        guard let selectedObject else { return 1 }
        return simd_reduce_max(selectedObject.size) * 0.76
    }

    private var rotationHandleScale: Float { combinesMoveAndRotate ? 1.25 : 1 }

    private func showsHandles(for tool: TransformTool) -> Bool {
        combinesMoveAndRotate || self.tool == tool
    }

    private func updateGizmo() {
        let enabled = selectedObject != nil
        if gizmo.isEnabled != enabled { gizmo.isEnabled = enabled }
        guard let selectedObject else { return }
        var placement = gizmo.transform
        let scale = SIMD3<Float>(repeating: handleRadius)
        if placement.translation != selectedObject.position || placement.scale != scale {
            placement.translation = selectedObject.position
            placement.scale = scale
            gizmo.transform = placement
        }
        let moves = showsHandles(for: .move)
        let rotates = showsHandles(for: .rotate)
        if moveHandles.isEnabled != moves { moveHandles.isEnabled = moves }
        if rotationHandles.isEnabled != rotates { rotationHandles.isEnabled = rotates }
        // Leave space between the arrow tips and rings when both are visible.
        let ringScale = SIMD3<Float>(repeating: rotationHandleScale)
        if rotationHandles.scale != ringScale { rotationHandles.scale = ringScale }
        refreshHandleHighlight()
    }

    private func makeMoveHandles() -> Entity {
        let group = Entity()
        let lineMesh = MeshResource.generateCylinder(height: 0.62, radius: 0.017)
        let tipMesh = MeshResource.generateCone(height: 0.18, radius: 0.056)
        for axis in Axis.allCases {
            let material = axis.material
            let line = ModelEntity(mesh: lineMesh, materials: [material])
            let tip = ModelEntity(mesh: tipMesh, materials: [material])
            line.position = axis.direction * 0.65
            tip.position = axis.direction * 1.01
            line.orientation = simd_quatf(from: [0, 1, 0], to: axis.direction)
            tip.orientation = line.orientation
            group.addChild(line)
            group.addChild(tip)
            handleParts[HandleKey(tool: .move, axis: axis)] = [line, tip]
        }
        return group
    }

    /// One tube per axis along the same 64 chords as before. Handle picking projects the
    /// ring mathematically (`handle(at:objectHit:)`), so the meshes carry no picking role.
    private func makeRotationHandles() -> Entity {
        let group = Entity()
        for axis in Axis.allCases {
            guard let mesh = Self.ringMesh(axis) else { continue }
            let ring = ModelEntity(mesh: mesh, materials: [axis.material])
            group.addChild(ring)
            handleParts[HandleKey(tool: .rotate, axis: axis)] = [ring]
        }
        return group
    }

    private static func ringMesh(_ axis: Axis) -> MeshResource? {
        let segments = 64
        let sides = 16
        let radius: Float = 0.014
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        for index in 0..<segments {
            let point = axis.circlePoint(angle: 2 * .pi * Float(index) / Float(segments))
            let next = axis.circlePoint(angle: 2 * .pi * Float(index + 1) / Float(segments))
            let previous = axis.circlePoint(angle: 2 * .pi * Float(index - 1) / Float(segments))
            // A right-handed frame (outward, along, side) keeps every quad counter-clockwise from outside.
            let outward = simd_normalize(point)
            let along = simd_normalize(next - previous)
            let side = simd_normalize(simd_cross(outward, along))
            for step in 0..<sides {
                let angle = 2 * Float.pi * Float(step) / Float(sides)
                let normal = cos(angle) * outward + sin(angle) * side
                positions.append(point + radius * normal)
                normals.append(normal)
            }
        }
        var indices: [UInt32] = []
        for index in 0..<segments {
            let ring = UInt32(index * sides)
            let nextRing = UInt32(((index + 1) % segments) * sides)
            for step in 0..<sides {
                let a = UInt32(step)
                let b = UInt32((step + 1) % sides)
                indices += [ring + a, nextRing + a, nextRing + b, ring + a, nextRing + b, ring + b]
            }
        }
        var descriptor = MeshDescriptor(name: "Rotation ring")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [descriptor])
    }

    private func springTailGrab(at point: CGPoint, in state: SceneState) -> SpringTailDrag? {
        guard let marker = springTailHandle,
              let pick = state.selectedVRMSpringPosePick, pick == springPosePick,
              entities[pick.actor]?.isEnabledInHierarchy == true,
              visibleHandleDepth(marker, at: point, in: state) != nil,
              let edit = try? state.vrm.beginSpringTailEdit(for: pick.node, actor: pick.actor),
              let center = project(marker.position), let centerRay = ray(through: center) else { return nil }
        let farSide = simd_dot(edit.frame.tail - edit.frame.head, centerRay.direction) > 0
        return SpringTailDrag(edit: edit, cursorStart: point, handleStart: center, farSide: farSide)
    }

    private func visibleHandleDepth(_ marker: ModelEntity, at point: CGPoint, in state: SceneState) -> Float? {
        guard marker.isEnabledInHierarchy, let cursorRay = ray(through: point) else { return nil }
        let direction = simd_normalize(cursorRay.direction)
        let delta = marker.position(relativeTo: anchor) - pose.eye
        let middle = simd_dot(delta, direction)
        let radius = marker.scale(relativeTo: anchor).x
        let radiusSquared = radius * radius
        let remainder = radiusSquared - simd_length_squared(delta - middle * direction)
        guard remainder >= 0, middle > 0 else { return nil }
        let first = middle - sqrt(remainder)
        let forward = -simd_dot(direction, pose.orbitDirection)
        guard forward > 0, first > Float(PhotoCameraGeometry.nearDepth) / forward,
              floorOcclusionDistance(eye: pose.eye, direction: direction) > first else { return nil }
        let visible = Set(entities.compactMap { id, entity in entity.isEnabledInHierarchy ? id : nil })
        let displayed = avatarFrames.compactMapValues { $0.pickParts() }
        guard !WorkspaceSurfacePicker.occludesHandle(in: state, origin: pose.eye, direction: direction,
                  minimum: Float(PhotoCameraGeometry.nearDepth) / forward, maximum: first,
                  visibleIDs: visible, displayedAvatarParts: displayed) else { return nil }
        return first
    }

    private func vrmAnchorGrab(at point: CGPoint, in state: SceneState) -> VRMAnchorDrag? {
        guard let actor = state.selection, entities[actor]?.isEnabledInHierarchy == true else { return nil }
        let visible = state.vrm.anchors(for: actor).compactMap { value -> (VRMPhotoStage.SurfaceAnchor, SIMD3<Float>, Float)? in
            guard let marker = vrmAnchorMarkers[value.id],
                  let depth = visibleHandleDepth(marker, at: point, in: state) else { return nil }
            return (value, marker.position, depth)
        }
        guard let (value, position, _) = visible.min(by: { $0.2 < $1.2 }) else { return nil }
        let normal = camera.orientation.act([0, 0, 1])
        guard let grab = planePoint(at: point, center: position, normal: normal) else { return nil }
        return VRMAnchorDrag(actor: actor, anchor: value, position: position, grab: grab, normal: normal)
    }

    private func moveVRMAnchor(_ drag: VRMAnchorDrag, to target: SIMD3<Float>) {
        guard let state else { return }
        var anchors = state.vrm.anchors(for: drag.actor)
        guard let index = anchors.firstIndex(where: { $0.id == drag.anchor.id }),
              anchors[index].targetInModel != target else { return }
        let value = anchors[index]
        anchors[index] = .init(id: value.id, attachment: value.attachment, targetInModel: target, isEnabled: value.isEnabled)
        if let prepared = try? state.vrm.prepareSurfaceAnchors(anchors, for: drag.actor) {
            try? state.vrm.applySurfaceAnchors(prepared)
        }
    }

    private func dragSpringTail(_ drag: SpringTailDrag, to point: CGPoint) {
        guard let state, let pick = state.selectedVRMSpringPosePick,
              pick.actor == drag.edit.actor, pick.node == drag.edit.node,
              entities[pick.actor]?.isEnabledInHierarchy == true else { finishDrag(); return }
        if point == drag.cursorStart {
            try? state.vrm.updateSpringTail(drag.edit, toward: nil)
            return
        }
        let target = CGPoint(x: drag.handleStart.x + point.x - drag.cursorStart.x,
                             y: drag.handleStart.y + point.y - drag.cursorStart.y)
        let frame = drag.edit.frame
        guard let desired = sphericalHandleTarget(at: target, center: frame.head, start: frame.tail,
                                                  farSide: drag.farSide) else { return }
        try? state.vrm.updateSpringTail(drag.edit, toward: desired)
    }

    private func sphericalHandleTarget(at target: CGPoint, center: SIMD3<Float>, start: SIMD3<Float>,
                                       farSide: Bool) -> SIMD3<Float>? {
        guard let ray = ray(through: target) else { return nil }
        let direction = simd_normalize(ray.direction)
        let middle = simd_dot(center - ray.origin, direction)
        guard middle > 0 else { return nil }
        let closest = ray.origin + middle * direction
        let radius = simd_distance(start, center)
        let radial = closest - center
        let squared = simd_length_squared(radial)
        let remainder = radius * radius - squared
        if remainder >= 0 {
            let offset = sqrt(remainder)
            return closest + (farSide ? offset : -offset) * direction
        }
        return center + (radius / sqrt(squared)) * radial
    }

    private func vrmForceDirectionGrab(at point: CGPoint, in state: SceneState) -> VRMForceDirectionDrag? {
        guard let actor = state.selection, selectedObject?.id == actor, entities[actor]?.isEnabledInHierarchy == true,
              let force = state.shownVRMSpringForce(for: actor), let arrow = vrmForceArrow,
              let handle = vrmForceDirectionHandle, visibleHandleDepth(handle, at: point, in: state) != nil else { return nil }
        let tip = handle.position(relativeTo: anchor)
        guard let screen = project(tip), let centerRay = ray(through: screen) else { return nil }
        let origin = arrow.position
        let farSide = simd_dot(tip - origin, centerRay.direction) > 0
        return VRMForceDirectionDrag(actor: actor, force: force, previousDraft: state.vrmForceDraft,
                                     origin: origin, tip: tip, cursorStart: point, handleStart: screen, farSide: farSide)
    }

    private func dragVRMForceDirection(_ drag: VRMForceDirectionDrag, to point: CGPoint) {
        guard let state, state.selection == drag.actor, let actor = state.vrm.subject(withID: drag.actor) else {
            finishDrag()
            return
        }
        if point == drag.cursorStart {
            state.vrmForceDraft = drag.previousDraft
            return
        }
        let target = CGPoint(x: drag.handleStart.x + point.x - drag.cursorStart.x,
                             y: drag.handleStart.y + point.y - drag.cursorStart.y)
        guard let tip = sphericalHandleTarget(at: target, center: drag.origin, start: drag.tip,
                                              farSide: drag.farSide) else { return }
        var force = drag.force
        force.directionInModel = actor.orientation.inverse.act(simd_normalize(tip - drag.origin))
        guard force.isValid else { return }
        state.vrmForceDraft = .init(actor: drag.actor, force: force)
    }

    fileprivate func updateBoxSelection(_ binding: Binding<Bool>) {
        boxSelectionBinding = binding
        let enabled = binding.wrappedValue
        guard enabled != boxSelectionEnabled else { return }
        boxSelectionEnabled = enabled
        if enabled && navigationEnabled {
            finishInteractions()
            window?.makeFirstResponder(self)
        } else {
            clearBoxSelection()
        }
    }

    private func clearBoxSelection() {
        boxSelectionDrag = nil
        boxSelectionOutline.rectangle = nil
    }

    private func boxRectangle(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(start.x - end.x), height: abs(start.y - end.y))
    }

    private func updateBoxSelection(at point: CGPoint) {
        guard var drag = boxSelectionDrag else { return }
        drag.moved = drag.moved || hypot(point.x - drag.start.x, point.y - drag.start.y) >= CGFloat(Self.pointerDragThreshold)
        guard drag.moved else { return }
        boxSelectionDrag = drag
        guard drag.operation != .toggle else { return }
        if boxSelectionOutline.superview == nil {
            boxSelectionOutline.frame = bounds
            boxSelectionOutline.autoresizingMask = [.width, .height]
            addSubview(boxSelectionOutline, positioned: .above, relativeTo: nil)
        }
        boxSelectionOutline.rectangle = boxRectangle(from: drag.start, to: point).intersection(bounds)
    }

    private func finishBoxSelection(at point: CGPoint) {
        guard let drag = boxSelectionDrag else { return }
        clearBoxSelection()
        guard navigationEnabled, let state, state.openedDocumentRevision == drag.documentRevision,
              state.transformTool == drag.tool else { return }
        let moved = drag.moved || hypot(point.x - drag.start.x, point.y - drag.start.y) >= CGFloat(Self.pointerDragThreshold)
        let targets: Set<UUID>
        if moved {
            guard drag.operation != .toggle else { return }
            let rectangle = boxRectangle(from: drag.start, to: point).intersection(bounds)
            guard !rectangle.isEmpty else { return }
            targets = Set(state.workspaceObjects.compactMap { object -> UUID? in
                guard !object.isPhotographySet, let entity = entities[object.id], entity.isEnabledInHierarchy,
                      let projected = projectedBounds(of: entity), rectangle.intersects(projected) else { return nil }
                return object.id
            })
        } else {
            guard bounds.contains(point) else { return }
            if let hit = objectHit(at: point), !hit.object.isPhotographySet {
                targets = [hit.object.id]
            } else {
                targets = []
            }
        }
        let current = state.listSelectionIDs
        let selected: Set<UUID>
        switch drag.operation {
        case .replace: selected = targets
        case .add: selected = current.union(targets)
        case .subtract: selected = current.subtracting(targets)
        case .toggle: selected = current.symmetricDifference(targets)
        }
        let action = if moved { "框选对象" } else if drag.operation == .toggle { "调整对象选择" } else { "选择物体" }
        applySelection(selected, in: state, action: action)
    }

    private func projectedBounds(of entity: Entity) -> CGRect? {
        let box = entity.visualBounds(relativeTo: nil, excludeInactive: true)
        guard box.min.x <= box.max.x, box.min.y <= box.max.y, box.min.z <= box.max.z else { return nil }
        let corners = (0..<8).map { corner in
            SIMD3<Float>((corner & 1) == 0 ? box.min.x : box.max.x,
                         (corner & 2) == 0 ? box.min.y : box.max.y,
                         (corner & 4) == 0 ? box.min.z : box.max.z)
        }
        let near = Float(PhotoCameraGeometry.nearDepth)
        let depth = corners.map { -simd_dot($0 - pose.eye, pose.orbitDirection) }
        var visible = corners.indices.filter { depth[$0] >= near }.map { corners[$0] }
        // Project the clipped box so a partly visible object can be picked near the camera.
        for a in corners.indices {
            for axis in [1, 2, 4] where (a & axis) == 0 {
                let b = a | axis
                guard (depth[a] < near) != (depth[b] < near) else { continue }
                let t = (near - depth[a]) / (depth[b] - depth[a])
                visible.append(corners[a] + (corners[b] - corners[a]) * t)
            }
        }
        let points = visible.compactMap { project($0) }.filter { $0.x.isFinite && $0.y.isFinite }
        guard let left = points.map(\.x).min(), let right = points.map(\.x).max(),
              let top = points.map(\.y).min(), let bottom = points.map(\.y).max() else { return nil }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private func applySelection(_ ids: Set<UUID>, in state: SceneState, action: String) {
        guard ids != state.listSelectionIDs else { return }
        state.edit(action) { state.selectWorkspaceRows(ids) }
    }

    override func mouseDown(with event: NSEvent) {
        // A release lost to another window must not keep pumping.
        endInflationHold()
        controlClick = event.modifierFlags.contains(.control)
        if controlClick { return rightMouseDown(with: event) }
        if beginMappedMouseDrag(event) { return }
        let point = convert(event.locationInWindow, from: nil)
        if beginLeftNavigationPress(at: point, flags: event.modifierFlags) { return }
        beginPointer(at: point, flags: event.modifierFlags)
    }

    /// Blender preset's Shift- and Option-left drags (BX-45). Overlay controls under the pointer keep the
    /// press; otherwise navigation waits for the drag threshold so a Shift-click still selects. An Option or
    /// Shift-Option press on an inflatable balloon holds its inflation instead (BX-51).
    private func beginLeftNavigationPress(at point: CGPoint, flags: NSEvent.ModifierFlags) -> Bool {
        let action = mouseNavigation.leftDragAction(modifiers: flags)
        let inflates = mouseNavigation.leftPressInflates(modifiers: flags)
        guard navigationEnabled, action != nil || inflates,
              // Box selection keeps Shift for adding to the box.
              !(action == .pan && boxSelectionEnabled), let state else { return false }
        if state.sceneHistory?.isBusy != true {
            let hit = objectHit(at: point)
            if action != nil, touchesMarker(at: point, hit: hit, in: state) || handle(at: point, objectHit: hit) != nil {
                // Option has no meaning on a handle; Shift keeps its rotate-and-move meaning.
                beginPointer(at: point, flags: flags.subtracting(.option))
                return true
            }
            if inflates, let object = hit?.object, beginInflationHold(on: object, deflates: flags.contains(.shift), in: state) {
                return true
            }
        }
        // Shift-Option elsewhere stays an unbound chord.
        guard let action else { return false }
        finishInteractions()
        focusForMouseNavigation()
        pendingLeftNavigation = (point, action, flags)
        return true
    }

    /// Starts navigation once a pending Shift/Option press passes the drag threshold.
    private func updatePendingLeftNavigation(_ event: NSEvent) -> Bool {
        guard let press = pendingLeftNavigation else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let offset = SIMD2<Float>(Float(point.x - press.point.x), Float(point.y - press.point.y))
        guard simd_length(offset) >= Self.pointerDragThreshold else { return true }
        pendingLeftNavigation = nil
        let button = WorkspaceMouseNavigation.Button.left.rawValue
        capturedNavigationButtons.insert(button)
        // The action stays the one chosen at mouse-down whatever modifiers change later.
        if beginNavigation(.mouse(button: button, action: press.action), title: press.action.cameraAction.rawValue) {
            // Measure from the press so the camera follows the whole movement.
            navigationDrag = (press.point, false)
            _ = updateMappedMouseDrag(event)
        }
        return true
    }

    /// Starts pumping (or emptying) a running inflatable balloon while the button stays down, as BalloonSpace 2D does.
    /// Paused, or out of physics, its gas cannot move, so the press keeps the Option zoom drag.
    private func beginInflationHold(on object: SceneObject, deflates: Bool, in state: SceneState) -> Bool {
        guard let inflation = object.inflation, object.kind.roundOpenBalloon != nil,
              object.participatesInPhysics, !state.isPaused else { return false }
        finishInteractions()
        let token = state.sceneHistory?.begin(deflates ? "放气" : "充气", onInterrupt: { [weak self] in self?.endInflationHold() })
        guard canEdit(with: token) else { return false }
        window?.makeFirstResponder(self)
        inflationHold = InflationHold(objectID: object.id, token: token, documentRevision: state.openedDocumentRevision,
                                      before: inflation, deflates: deflates)
        steerInflationHold(deflates: deflates)
        return true
    }

    /// Points the held balloon at MAX or at empty; Shift pressed or released mid-hold turns it round.
    private func steerInflationHold(deflates: Bool) {
        guard var hold = inflationHold else { return }
        guard let state, canEdit(with: hold.token), state.openedDocumentRevision == hold.documentRevision,
              let object = state.workspaceObject(hold.objectID), let balloon = object.kind.roundOpenBalloon,
              let air = object.inflation?.air else {
            endInflationHold()
            return
        }
        hold.deflates = deflates
        inflationHold = hold
        // Physics paused mid-hold: stop where the gas is rather than jumping there as a paused target would.
        let live = object.participatesInPhysics && !state.isPaused
        let target = live ? balloon.air(at: deflates ? .deflated : .max) : air
        if object.inflation?.target != target { state.setInflationTarget(target, for: hold.objectID) }
    }

    /// Release, focus loss, Undo or another action: the balloon keeps the gas it has now.
    private func endInflationHold() {
        guard let hold = inflationHold else { return }
        inflationHold = nil
        guard let state, canEdit(with: hold.token) else { return }
        if state.openedDocumentRevision == hold.documentRevision, let air = state.workspaceObject(hold.objectID)?.inflation?.air {
            state.setInflationTarget(air, for: hold.objectID)
        }
        state.sceneHistory?.end(hold.token, changed: state.workspaceObject(hold.objectID)?.inflation != hold.before)
    }

    private func beginPointer(at point: CGPoint, flags: NSEvent.ModifierFlags) {
        finishInteractions()
        // An unbound navigation chord must not start a model or camera edit.
        guard navigationEnabled, !flags.contains(.option) else { return }
        window?.makeFirstResponder(self)
        guard let state, state.sceneHistory?.isBusy != true else { return }
        let modifiers = flags.intersection([.command, .shift, .control])
        if boxSelectionEnabled || modifiers == .command {
            let operation: BoxSelectionOperation = if !boxSelectionEnabled { .toggle }
                else if modifiers.contains(.command) { .subtract }
                else if modifiers.contains(.shift) { .add }
                else { .replace }
            boxSelectionDrag = .init(start: point, operation: operation, documentRevision: state.openedDocumentRevision,
                                     tool: state.transformTool)
            return
        }
        mouseStart = point
        lastPoint = point
        let hit = objectHit(at: point)
        if let spring = springTailGrab(at: point, in: state) {
            pointerAction = .springTail(spring)
        } else if let force = vrmForceDirectionGrab(at: point, in: state) {
            pointerAction = .vrmForceDirection(force)
        } else if let anchor = vrmAnchorGrab(at: point, in: state) {
            pointerAction = .vrmAnchor(anchor)
        } else if let fixedPoint = fixedPointDrag(at: point, hit: hit) {
            pointerAction = .fixedPoint(fixedPoint)
        } else if var handle = handle(at: point, objectHit: hit) {
            handle.combinesTranslation = !combinesMoveAndRotate && handle.tool == .rotate && flags.contains(.shift)
            pointerAction = .handle(handle)
        } else if hit?.object.isPhotographySet == true {
            pointerAction = .orbit(clearSelectionOnClick: false)
        } else if let object = hit?.object {
            let normal = camera.orientation.act([0, 0, 1])
            if showsHandles(for: .move), let grabPoint = planePoint(at: point, center: object.position, normal: normal) {
                pointerAction = .body(object, grabPoint: grabPoint, normal: normal)
            } else {
                pointerAction = .select
            }
        } else {
            pointerAction = .orbit(clearSelectionOnClick: true)
        }
        guard let pointerAction else { return }
        let object = pointerAction.objectID.flatMap(state.workspaceObject)
        let photographedObject = onObjectTransformEnded != nil ? object : nil
        let dragsObjectOrAnchor = pointerAction.objectID != nil || pointerAction.isFixedPointDrag
        let editsPhotographedObject = pointerAction.isSpringTail || pointerAction.isVRMAnchor ||
            (dragsObjectOrAnchor && onObjectTransformEnded != nil)
        let dragsCombinedHandle = if case .handle = pointerAction { combinesMoveAndRotate } else { false }
        let cancellable = editsPhotographedObject || pointerAction.isFixedPointDrag || dragsCombinedHandle
        let finish: () -> Void = { [weak self] in
            self?.finishDrag()
        }
        let history = state.sceneHistory
        let token = cancellable
            ? history?.beginCancellable(pointerAction.historyLabel, previewing: photographedObject,
                                        holdsPhotographyPreview: editsPhotographedObject, onInterrupt: finish)
            : history?.begin(pointerAction.historyLabel, onInterrupt: finish)
        guard canEdit(with: token) else { finishDrag(); return }
        pointerStart = (token, state.selection, state.listSelectionIDs, object, pose,
                        (cancellable || pointerAction.isVRMForceDirection) && token != nil)
        switch pointerAction {
        case .body, .select: state.selection = hit?.object.id
        default: break
        }
        if let id = pointerAction.objectID { state.beginManipulation(for: id) }
        refreshHandleHighlight()
    }

    override func mouseDragged(with event: NSEvent) {
        if controlClick { return rightMouseDragged(with: event) }
        if inflationHold != nil { return steerInflationHold(deflates: event.modifierFlags.contains(.shift)) }
        if updateMappedMouseDrag(event) || updatePendingLeftNavigation(event) { return }
        let point = convert(event.locationInWindow, from: nil)
        if boxSelectionDrag != nil {
            updateBoxSelection(at: point)
        } else {
            updatePointerDrag(at: point)
        }
    }

    private func updatePointerDrag(at point: CGPoint) {
        guard let start = mouseStart, let previous = lastPoint, let pointerAction,
              let pointerStart, canEdit(with: pointerStart.token) else { return }
        let offset = SIMD2<Float>(Float(point.x - start.x), Float(point.y - start.y))
        guard didDrag || simd_length(offset) >= Self.pointerDragThreshold else { return }
        didDrag = true
        switch pointerAction {
        case .springTail(let spring):
            dragSpringTail(spring, to: point)
        case .vrmForceDirection(let drag):
            dragVRMForceDirection(drag, to: point)
        case .vrmAnchor(let drag):
            guard let state, state.selection == drag.actor, let actor = state.vrm.subject(withID: drag.actor) else {
                finishDrag()
                return
            }
            if let destination = planePoint(at: point, center: drag.position, normal: drag.normal) {
                moveVRMAnchor(drag, to: drag.anchor.targetInModel + actor.orientation.inverse.act(destination - drag.grab) / actor.scale)
            }
        case .fixedPoint(let drag):
            guard state?.selection == drag.objectID else { finishDrag(); return }
            if let destination = planePoint(at: point, center: SIMD3<Float>(drag.original), normal: drag.normal) {
                state?.moveSurfaceAnchor(on: drag.objectID, at: drag.index,
                                         to: drag.original + SIMD3<Double>(destination - drag.grab))
            }
        case .handle(var handle):
            apply(&handle, at: point, previous: previous, offset: offset)
            self.pointerAction = .handle(handle)
        case .body(let object, let grabPoint, let normal):
            if let destination = planePoint(at: point, center: object.position, normal: normal) {
                state?.setPosition(object.position + destination - grabPoint, for: object.id)
            }
        case .orbit:
            let dy = isFlipped ? Float(point.y - previous.y) : Float(previous.y - point.y)
            pose.orbit(yawDelta: -Float(point.x - previous.x) * 0.008, tiltDelta: dy * 0.008)
            updateCamera()
        case .select:
            break
        }
        lastPoint = point
    }

    override func mouseUp(with event: NSEvent) {
        if controlClick {
            controlClick = false
            return rightMouseUp(with: event)
        }
        let point = convert(event.locationInWindow, from: nil)
        defer { updateHover(at: point, flags: event.modifierFlags) }
        if inflationHold != nil { return endInflationHold() }
        if endMappedMouseDrag(event) { return }
        if let press = pendingLeftNavigation {
            pendingLeftNavigation = nil
            // A Shift-click that never reached the drag threshold is still an ordinary click.
            guard press.action == .pan else { return }
            beginPointer(at: press.point, flags: press.flags)
            endPointer(at: press.point)
            return
        }
        if boxSelectionDrag != nil {
            finishBoxSelection(at: point)
            return
        }
        endPointer(at: point)
    }

    private func endPointer(at point: CGPoint) {
        defer { finishDrag() }
        if case .handle = pointerAction {
            // Mouse-up may be the first point beyond the handle's drag threshold.
            if point != lastPoint { updatePointerDrag(at: point) }
        }
        if !didDrag, let pointerStart, canEdit(with: pointerStart.token), case .orbit(clearSelectionOnClick: true) = pointerAction {
            state?.selection = nil
        }
    }

    private func objectHit(at point: CGPoint) -> (object: SceneObject, position: SIMD3<Float>)? {
        guard let state else { return nil }
        let staticIDs = Set(state.objects.compactMap { object -> UUID? in
            guard entities[object.id]?.isEnabledInHierarchy == true,
                  WorkspaceSurfacePicker.staticIndex(for: object,
                    deformed: state.importedMembraneSurfaces[object.id] != nil) != nil else { return nil }
            return object.id
        })
        guard !staticIDs.isEmpty, let ray = ray(through: point) else {
            guard let collision = hitTest(point, query: .nearest).first,
                  let object = objectOwning(collision.entity) else { return nil }
            return (object, collision.position)
        }

        let origin = pose.eye
        let direction = simd_normalize(ray.direction)
        let forward = -simd_dot(direction, pose.orbitDirection)
        guard forward > 0 else { return nil }
        // Native collision shapes remain the click target for other objects.
        // A static USDZ's hull can cover the opening in its displayed mesh.
        let native = hitTest(point, query: .all).compactMap { collision -> (SceneObject, SIMD3<Float>, Float)? in
            guard let object = objectOwning(collision.entity), !staticIDs.contains(object.id) else { return nil }
            return (object, collision.position, simd_dot(collision.position - origin, direction))
        }.min { $0.2 < $1.2 }
        let maximum = min(native?.2 ?? .infinity, floorOcclusionDistance(eye: origin, direction: direction))
        if let exact = WorkspaceSurfacePicker.pickStaticImports(in: state, origin: origin, direction: direction,
                minimum: Float(PhotoCameraGeometry.nearDepth) / forward, maximum: maximum, visibleIDs: staticIDs),
           let object = state.workspaceObject(exact.objectID) {
            return (object, exact.point)
        }
        return native.map { ($0.0, $0.1) }
    }

    private func objectOwning(_ entity: Entity) -> SceneObject? {
        var candidate: Entity? = entity
        while let hit = candidate, hit !== objectRoot {
            if let id = UUID(uuidString: hit.name), entities[id] === hit,
               let object = state?.workspaceObject(id) {
                return object
            }
            candidate = hit.parent
        }
        return nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            preparingMembraneViewport?.task.cancel()
            preparingMembraneViewport = nil
            for frames in avatarFrames.values { frames.cancel() }
            avatarFrames.removeAll()
            poseObservedState = nil
            membraneObservedState = nil
        }
        finishInteractions()
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidResignKey(_:)), name: NSWindow.didResignKeyNotification, object: window
            )
        }
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        finishInteractions()
    }

    // MARK: Handle hover (BX-47)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverTrackingArea == nil else { return }
        // `inVisibleRect` follows resizing, so the one area never needs replacing.
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHover(at: convert(event.locationInWindow, from: nil), flags: event.modifierFlags)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearHover()
    }

    private func updateHover(at point: CGPoint, flags: NSEvent.ModifierFlags) {
        let next = hoverTarget(at: point, flags: flags)
        if next?.objectID != hoveredHandle?.objectID || next?.key != hoveredHandle?.key { hoveredHandle = next }
        refreshHandleHighlight()
    }

    private func clearHover() {
        guard hoveredHandle != nil else { return }
        hoveredHandle = nil
        refreshHandleHighlight()
    }

    /// The arrow or ring a left press here would grab, using `mouseDown`'s precedence and occlusion.
    /// Mouse-moved can arrive at display rate, so the scene ray cast runs only near a handle.
    private func hoverTarget(at point: CGPoint, flags: NSEvent.ModifierFlags) -> (objectID: UUID, key: HandleKey)? {
        let modifiers = flags.intersection([.shift, .control, .option, .command])
        guard navigationEnabled, showsOverlays, gizmo.isEnabled, !boxSelectionEnabled, boxSelectionDrag == nil,
              pointerAction == nil, pendingLeftNavigation == nil, inflationHold == nil, navigationStart == nil, rightOrbitStart == nil,
              bounds.contains(point), let state, let object = selectedObject,
              // Only chords whose press reaches the handles: none, Shift, or the Blender preset's Option.
              modifiers.isEmpty || modifiers == .shift ||
                (modifiers == .option && mouseNavigation.leftDragAction(modifiers: flags) != nil),
              let candidate = handle(at: point, objectHit: nil), receivesPointer(at: point) else { return nil }
        let hit = objectHit(at: point)
        guard !touchesMarker(at: point, hit: hit, in: state),
              let picked = hit == nil ? candidate : handle(at: point, objectHit: hit) else { return nil }
        return (object.id, HandleKey(tool: picked.tool, axis: picked.axis))
    }

    /// Whether a press here would reach this view, by the window's own hit test. The tracking area reports the pointer
    /// over this view's whole rect, also where a floating panel, the button bar or a viewport control covers it (BX-48),
    /// and a press there goes to that cover instead.
    private func receivesPointer(at point: CGPoint) -> Bool {
        guard let content = window?.contentView else { return false }
        let location = convert(point, to: nil)
        guard let hit = content.hitTest(content.superview?.convert(location, from: nil) ?? location) else { return false }
        return hit === self || hit.isDescendant(of: self)
    }

    /// Whether a press here lands on a shown marker that `mouseDown` grabs before the transform handles,
    /// without starting its edit (grabbing a spring tail pauses the avatar's motion).
    private func touchesMarker(at point: CGPoint, hit: (object: SceneObject, position: SIMD3<Float>)?,
                               in state: SceneState) -> Bool {
        if let marker = springTailHandle, let pick = state.selectedVRMSpringPosePick, pick == springPosePick,
           entities[pick.actor]?.isEnabledInHierarchy == true, visibleHandleDepth(marker, at: point, in: state) != nil {
            return true
        }
        if let actor = state.selection, entities[actor]?.isEnabledInHierarchy == true {
            if selectedObject?.id == actor, state.shownVRMSpringForce(for: actor) != nil, vrmForceArrow != nil,
               let handle = vrmForceDirectionHandle, visibleHandleDepth(handle, at: point, in: state) != nil {
                return true
            }
            if state.vrm.anchors(for: actor).contains(where: { anchor in
                vrmAnchorMarkers[anchor.id].map { visibleHandleDepth($0, at: point, in: state) != nil } ?? false
            }) {
                return true
            }
        }
        return fixedPointDrag(at: point, hit: hit) != nil
    }

    /// The dragged handle stays lit for the whole drag; otherwise the hovered one, while it is shown.
    private func refreshHandleHighlight() {
        var key: HandleKey?
        if case .handle(let drag) = pointerAction {
            key = HandleKey(tool: drag.tool, axis: drag.axis)
        } else if let hover = hoveredHandle {
            if pointerAction == nil, showsOverlays, gizmo.isEnabled, hover.objectID == selectedObject?.id,
               showsHandles(for: hover.key.tool) {
                key = hover.key
            } else {
                hoveredHandle = nil
            }
        }
        guard key != highlightedHandle else { return }
        if let previous = highlightedHandle {
            let material = previous.axis.material
            for part in handleParts[previous] ?? [] { part.model?.materials = [material] }
        }
        if let key {
            let material = UnlitMaterial(color: Self.handleHighlightColor)
            for part in handleParts[key] ?? [] { part.model?.materials = [material] }
        }
        highlightedHandle = key
    }

    /// Unity and Maya show the active manipulator axis in yellow; it stands apart from all three axis tints.
    private static let handleHighlightColor = color(1.0, 0.86, 0.26)

    override func cancelOperation(_ sender: Any?) {
        if boxSelectionEnabled {
            boxSelectionEnabled = false
            boxSelectionBinding?.wrappedValue = false
        }
        if let start = pointerStart, start.cancelsWithEscape {
            if case .springTail(let spring) = pointerAction {
                try? state?.vrm.updateSpringTail(spring.edit, toward: nil)
                clearPointerDrag()
                state?.sceneHistory?.end(start.token, changed: false)
            } else if case .vrmForceDirection(let drag) = pointerAction {
                if state?.selection == drag.actor { state?.vrmForceDraft = drag.previousDraft }
                clearPointerDrag()
                state?.sceneHistory?.end(start.token, changed: false)
            } else if case .vrmAnchor(let drag) = pointerAction {
                moveVRMAnchor(drag, to: drag.anchor.targetInModel)
                clearPointerDrag()
                state?.sceneHistory?.end(start.token, changed: false)
            } else {
                clearPointerDrag()
                state?.sceneHistory?.cancel(start.token)
            }
        }
        finishInteractions()
    }

    private func canEdit(with token: UUID?) -> Bool {
        state?.sceneHistory?.owns(token) ?? true
    }

    private func finishInteractions() {
        pendingLeftNavigation = nil
        endInflationHold()
        clearHover()
        clearBoxSelection()
        finishNavigation()
        finishDrag()
        finishRightOrbit()
        interruptScrolling()
        cancelSurfaceMenu()
    }

    private func clearPointerDrag() {
        if let id = pointerAction?.objectID { state?.endManipulation(for: id) }
        pointerStart = nil
        mouseStart = nil
        lastPoint = nil
        didDrag = false
        pointerAction = nil
        refreshHandleHighlight()
    }

    private func finishDrag() {
        let start = pointerStart
        let editsProject = pointerAction?.isVRMForceDirection != true
        let springChanged: Bool
        if case .springTail(let spring) = pointerAction {
            springChanged = state?.vrm.springTailChanged(spring.edit) == true
        } else {
            springChanged = false
        }
        var anchorMoved = false
        if case .fixedPoint(let drag) = pointerAction {
            anchorMoved = state?.importedSurfaceAnchor(on: drag.objectID, at: drag.index)?.worldTargetMetres != drag.original
        } else if case .vrmAnchor(let drag) = pointerAction,
                  let target = state?.vrm.anchors(for: drag.actor).first(where: { $0.id == drag.anchor.id }) {
            anchorMoved = target.targetInModel != drag.anchor.targetInModel
        }
        clearPointerDrag()
        guard let start else { return }
        let object = start.object.flatMap { state?.workspaceObject($0.id) }
        let changed = editsProject && (springChanged || anchorMoved || start.object != object ||
                                       start.selection != state?.selection || start.listSelectionIDs != state?.listSelectionIDs ||
                                       start.camera != pose)
        let committed = state?.sceneHistory?.end(start.token, changed: changed) ?? true
        if committed && anchorMoved { onObjectTransformEnded?(start.token) }
        if committed, let original = start.object, let object,
           original.position != object.position || original.rotationDegrees != object.rotationDegrees {
            onObjectTransformEnded?(start.token)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if beginMappedMouseDrag(event) { return }
        // The standard context-click and orbit path leaves an active left drag in charge.
        guard boxSelectionDrag == nil, inflationHold == nil, pointerStart == nil || pointerAction?.objectID == nil else { return }
        finishInteractions()
        guard navigationEnabled else { return }
        focusForMouseNavigation()
        guard state?.sceneHistory?.isBusy != true else { return }
        rightClickPoint = convert(event.locationInWindow, from: nil)
    }

    override func rightMouseDragged(with event: NSEvent) {
        if updateMappedMouseDrag(event) { return }
        var movement = SIMD2(Float(event.deltaX), Float(event.deltaY))
        if let click = rightClickPoint {
            let point = convert(event.locationInWindow, from: nil)
            let down = isFlipped ? point.y - click.y : click.y - point.y
            movement = SIMD2(Float(point.x - click.x), Float(down))
            guard simd_length(movement) >= Self.pointerDragThreshold else { return }
            cancelSurfaceMenu()
            let token = state?.sceneHistory?.begin("环绕相机") { [weak self] in self?.finishRightOrbit() }
            guard canEdit(with: token) else { return }
            rightOrbitStart = (token, pose)
        }
        guard rightOrbitStart != nil else { return }
        var target = pose
        target.orbit(yawDelta: -movement.x * 0.008, tiltDelta: movement.y * 0.008)
        guard target != pose else { return }
        pose = target
        updateCamera()
    }

    private func finishRightOrbit() {
        guard let start = rightOrbitStart else { return }
        rightOrbitStart = nil
        state?.sceneHistory?.end(start.token, changed: start.camera != pose)
    }

    override func rightMouseUp(with event: NSEvent) {
        if endMappedMouseDrag(event) { return }
        defer { rightClickPoint = nil }
        finishRightOrbit()
        guard let point = rightClickPoint, pointerAction == nil,
              let state, let ray = ray(through: point) else { return }
        let capturedPose = pose
        let selectedAtClick = state.selectedObject
        let origin = capturedPose.eye
        let direction = simd_normalize(ray.direction)
        let forward = -simd_dot(direction, capturedPose.orbitDirection)
        guard forward > 0 else { return }
        let minimum = Float(PhotoCameraGeometry.nearDepth) / forward
        let maximum = floorOcclusionDistance(eye: origin, direction: direction)
        surfaceMenuTask = Task { [weak self] in
            guard let self, let hit = await self.pickDisplayedSurface(in: state, origin: origin, direction: direction,
                                                                       minimum: minimum, maximum: maximum),
                  !Task.isCancelled, self.state === state, self.pose == capturedPose,
                  self.window?.isKeyWindow == true else { return }
            self.surfaceMenuTask = nil
            let item = NSMenuItem(title: "以此处为观察中心", action: #selector(useObservationCenter(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = hit.point
            let menu = NSMenu()
            menu.addItem(item)
            if let selectedAtClick, selectedAtClick.id == hit.objectID, selectedAtClick == state.selectedObject {
                let target = SurfaceEditMenuTarget(selected: selectedAtClick, hit: hit)
                if let subject = state.vrm.subject(withID: hit.objectID),
                   let surface = subject.avatar.anchorSurface(part: hit.triangle.partIndex, triangle: hit.triangle.sourceFace,
                                                               barycentric: hit.triangle.barycentric) {
                    let anchorTitle = state.enabledVRMSurfaceAnchor(onSameJointAs: surface, for: subject.id) == nil
                        ? "在此添加人物锚点" : "在此移动人物锚点"
                    self.addSurfaceEditMenuItem(anchorTitle, action: #selector(placeVRMSurfaceAnchor(_:)),
                                                target: target, to: menu)
                    if let joint = subject.avatar.springAnchorBinding(surface),
                       state.vrm.springSwingAngles(for: joint.node, actor: subject.id) != nil {
                        self.addSurfaceEditMenuItem("微调此处姿势", action: #selector(selectVRMSpringPose(_:)),
                                                    target: target, to: menu)
                    }
                    if state.vrm.hasSpringPlayback(for: subject.id), subject.avatar.localForceTargets(for: surface) != nil {
                        let title = state.vrm.localSpringForce(for: subject.id) == nil
                            ? "在此选取人物施力点" : "重新选取人物施力点"
                        self.addSurfaceEditMenuItem(title, action: #selector(placeVRMLocalSpringForce(_:)), target: target, to: menu)
                    }
                }
                if state.canStageImportedSurfaceForcePick(hit) || state.canStageOpenSurfaceForcePick(hit) {
                    self.addSurfaceEditMenuItem("在此选取局部施力点", action: #selector(useSurfaceForcePoint(_:)),
                                                target: target, to: menu)
                }
                if (selectedAtClick.kind != .balloon || Self.heartPreview != nil),
                   state.canStageImportedSurfaceSculptPick(on: hit.objectID) {
                    self.addSurfaceEditMenuItem("在此选取局部塑形点", action: #selector(useSurfaceSculptPoint(_:)),
                                                target: target, to: menu)
                }
                if state.canAddSurfaceAnchor(at: hit) {
                    self.addSurfaceEditMenuItem("在此添加局部锚点", action: #selector(useFixedPoint(_:)),
                                                target: target, to: menu)
                }
            }
            menu.popUp(positioning: nil, at: point, in: self)
        }
    }

    func pickDisplayedSurface(in state: SceneState, origin: SIMD3<Float>, direction: SIMD3<Float>,
                              minimum: Float = 0, maximum: Float = .infinity) async -> WorkspaceSurfacePicker.Hit? {
        let visible = Set(entities.compactMap { id, entity in entity.isEnabledInHierarchy ? id : nil })
        let displayed = avatarFrames.compactMapValues { $0.pickParts() }
        return await WorkspaceSurfacePicker.pick(in: state, origin: origin, direction: direction,
                                                 minimumDistance: minimum, maximumDistance: maximum,
                                                 visibleIDs: visible, displayedAvatarParts: displayed)
    }

    @objc private func useObservationCenter(_ item: NSMenuItem) {
        guard let point = item.representedObject as? SIMD3<Float> else { return }
        var target = pose
        target.observationPivot = point
        setCamera(target, action: WorkspaceCameraAction.observationCenter.rawValue)
    }

    private func addSurfaceEditMenuItem(_ title: String, action: Selector, target: SurfaceEditMenuTarget, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = target
        menu.addItem(item)
    }

    @objc private func placeVRMSurfaceAnchor(_ item: NSMenuItem) {
        guard navigationEnabled, let state, state.sceneHistory?.isBusy != true,
              let target = item.representedObject as? SurfaceEditMenuTarget,
              state.selectedObject == target.selected, let subject = state.vrm.subject(withID: target.selected.id),
              let surface = subject.avatar.anchorSurface(part: target.hit.triangle.partIndex,
                  triangle: target.hit.triangle.sourceFace, barycentric: target.hit.triangle.barycentric) else { return }
        do {
            try state.placeVRMSurfaceAnchor(at: surface, for: subject.id)
        } catch {
            if let window { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    @objc private func selectVRMSpringPose(_ item: NSMenuItem) {
        guard navigationEnabled, let state, state.sceneHistory?.isBusy != true,
              let target = item.representedObject as? SurfaceEditMenuTarget,
              entities[target.hit.objectID]?.isEnabledInHierarchy == true else { return }
        try? state.selectVRMSpringPose(at: target.hit)
    }

    @objc private func placeVRMLocalSpringForce(_ item: NSMenuItem) {
        guard navigationEnabled, let state, state.sceneHistory?.isBusy != true,
              let target = item.representedObject as? SurfaceEditMenuTarget,
              entities[target.hit.objectID]?.isEnabledInHierarchy == true else { return }
        do {
            try state.placeVRMLocalSpringForce(at: target.hit)
        } catch {
            if let window { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    @objc private func useSurfaceForcePoint(_ item: NSMenuItem) {
        guard navigationEnabled, let state, state.sceneHistory?.isBusy != true,
              let target = item.representedObject as? SurfaceEditMenuTarget,
              state.selectedObject == target.selected else { return }
        if state.stageOpenSurfaceForcePick(target.hit) {
            state.sceneHistory?.showInspectorForSurfacePick()
        } else { state.stageImportedSurfaceForcePick(target.hit) }
    }

    @objc private func useSurfaceSculptPoint(_ item: NSMenuItem) {
        guard navigationEnabled, let state, state.sceneHistory?.isBusy != true,
              let target = item.representedObject as? SurfaceEditMenuTarget,
              state.selectedObject == target.selected,
              target.selected.kind != .balloon || Self.heartPreview != nil else { return }
        state.stageImportedSurfaceSculptPick(target.hit)
    }

    @objc private func useFixedPoint(_ item: NSMenuItem) {
        guard navigationEnabled, let state, state.sceneHistory?.isBusy != true,
              let target = item.representedObject as? SurfaceEditMenuTarget,
              state.selectedObject == target.selected else { return }
        if state.edit("添加局部锚点", { state.addSurfaceAnchor(at: target.hit) }) == true {
            onObjectTransformEnded?(nil)
        }
    }

    private func setCamera(_ target: WorkspaceCamera, action: String) {
        guard target != pose else { return }
        let token = state?.sceneHistory?.begin(action)
        guard canEdit(with: token) else { return }
        pose = target
        updateCamera()
        state?.sceneHistory?.end(token)
    }

    private func cancelSurfaceMenu() {
        rightClickPoint = nil
        surfaceMenuTask?.cancel()
        surfaceMenuTask = nil
    }

    private func floorOcclusionDistance(eye: SIMD3<Float>, direction: SIMD3<Float>) -> Float {
        guard eye.y >= 0, direction.y < 0 else { return .infinity }
        let distance = -eye.y / direction.y
        let position = eye + distance * direction
        let halfWidth = Self.floorWidth / 2
        return max(abs(position.x), abs(position.z)) <= halfWidth ? distance : .infinity
    }

    override func scrollWheel(with event: NSEvent) {
        guard navigationEnabled else { super.scrollWheel(with: event); return }
        handleScrolling(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                        precise: event.hasPreciseScrollingDeltas, phase: event.phase, momentum: event.momentumPhase,
                        modifiers: event.modifierFlags, invertedFromDevice: event.isDirectionInvertedFromDevice)
    }

    override func magnify(with event: NSEvent) {
        guard navigationEnabled else { super.magnify(with: event); return }
        handleMagnification(event.magnification, phase: event.phase)
    }

    func handleScrolling(deltaX: CGFloat, deltaY: CGFloat, precise: Bool, phase: NSEvent.Phase,
                         momentum: NSEvent.Phase, modifiers: NSEvent.ModifierFlags, invertedFromDevice: Bool = false) {
        let source: ScrollSource = phase.isEmpty && momentum.isEmpty ? .wheel : .phasedScroll
        let action: WorkspaceMouseNavigation.Action
        if source == .wheel || !precise {
            action = .zoom
        } else if modifiers.contains(.shift) {
            action = .pan
        } else if modifiers.contains(.control) || modifiers.contains(.command) {
            action = .zoom
        } else {
            action = .orbit
        }

        // AppKit can deliver Shift + vertical wheel on the horizontal axis.
        let wheelAmount = source == .wheel && deltaY == 0 && modifiers.contains(.shift) ? deltaX : deltaY
        let zoom = -Float(wheelAmount) * (precise ? 0.009 : 0.065)
        let dx = Float(deltaX), dy = Float(deltaY)
        trackScrolling(source, action: action, phase: phase, momentum: momentum,
                       hasDelta: source == .wheel ? zoom != 0 : dx != 0 || dy != 0,
                       wheelDirection: source == .wheel ? zoom.sign : nil) { target, lockedAction in
            guard dx.isFinite, dy.isFinite else { return }
            switch lockedAction {
            case .orbit:
                // Compensate for natural scrolling only for rotation. Pan follows the system scroll direction.
                let direction: Float = invertedFromDevice ? 1 : -1
                target.orbit(yawDelta: -dx * direction * 0.008, tiltDelta: dy * direction * 0.008)
            case .pan:
                target.pan(horizontalPoints: -dx, verticalPoints: dy,
                           viewportWidth: Float(bounds.width), viewportHeight: Float(bounds.height))
            case .zoom:
                target.zoom(logarithmicDelta: zoom, target: selectedObject)
            }
        }
    }

    func handleMagnification(_ magnification: CGFloat, phase: NSEvent.Phase) {
        trackScrolling(.pinch, action: .zoom, phase: phase, momentum: [], hasDelta: magnification != 0) { target, _ in
            target.zoom(logarithmicDelta: -Float(magnification), target: selectedObject)
        }
    }

    private func trackScrolling(_ source: ScrollSource, action: WorkspaceMouseNavigation.Action, phase: NSEvent.Phase,
                                momentum: NSEvent.Phase, hasDelta: Bool, wheelDirection: FloatingPointSign? = nil,
                                apply: (inout WorkspaceCamera, WorkspaceMouseNavigation.Action) -> Void) {
        guard navigationEnabled, boxSelectionDrag == nil, let state, !phase.contains(.mayBegin) else { return }
        let unphased = phase.isEmpty && momentum.isEmpty
        if unphased {
            guard hasDelta else { return }
            if let interruptedBurst, interruptedBurst.source == source,
               interruptedBurst.lastEvent.duration(to: .now) < Self.scrollTail {
                if interruptedBurst.wheelDirection == wheelDirection {
                    self.interruptedBurst = (source, .now, wheelDirection)
                    return
                }
                // Reversing a physical wheel starts fresh input.
                self.interruptedBurst = nil
            }
        }

        if !momentum.isEmpty {
            // A tail belongs only to the scroll whose fingers have just lifted. It cannot interrupt a
            // pinch, a new finger-down scroll or another kind of edit.
            guard let current = scrolling, current.source == source,
                  current.fingerLifted || phase.contains(.ended) else { return }
        } else if phase.contains(.began) || (unphased && scrolling?.source != source) {
            syncNavigationCamera()
            finishInteractions()
            let token = state.sceneHistory?.begin(action.cameraAction.rawValue) { [weak self] in self?.interruptScrolling() }
            guard canEdit(with: token) else { return }
            scrolling = ScrollGesture(source: source, action: action, token: token, start: pose, unphased: unphased)
        } else {
            // Changed/ended packets alone cannot resurrect an interrupted phased input.
            guard let current = scrolling, current.source == source, !current.fingerLifted else { return }
        }

        guard let current = scrolling, canEdit(with: current.token) else { return }
        scrollEndTask?.cancel()
        if phase.contains(.cancelled) || momentum.contains(.cancelled) {
            finishScrolling()
            return
        }
        if hasDelta {
            scrolling?.wheelDirection = wheelDirection
            var target = pose
            apply(&target, current.action)
            if target != pose {
                pose = target
                updateCamera()
            }
        }
        if momentum.contains(.ended) || (source == .pinch && phase.contains(.ended)) {
            finishScrolling()
        } else if phase.contains(.ended) || unphased {
            scrolling?.fingerLifted = phase.contains(.ended)
            // Unphased wheel events form one burst. The same grace period joins finger-up to momentum.
            scrollEndTask = Task { [weak self] in
                try? await Task.sleep(for: Self.scrollTail)
                if !Task.isCancelled { self?.finishScrolling() }
            }
        }
    }

    private func finishScrolling() {
        scrollEndTask?.cancel()
        scrollEndTask = nil
        guard let current = scrolling else { return }
        scrolling = nil
        state?.sceneHistory?.end(current.token, changed: current.start != pose)
    }

    private func interruptScrolling() {
        if let current = scrolling, current.unphased {
            interruptedBurst = (current.source, .now, current.wheelDirection)
        }
        finishScrolling()
    }

    override var acceptsFirstResponder: Bool { navigationEnabled }
    /// The viewport runs under the hidden title bar (BX-48); a press there navigates rather than moving the window.
    override var mouseDownCanMoveWindow: Bool { false }

    private func syncNavigationCamera() {
        guard let state else { return }
        if cameraRevision != state.viewCameraRevision {
            finishInteractions()
            cameraRevision = state.viewCameraRevision
            pose = state.editorCamera
            updateCamera()
        }
    }

    private func beginNavigation(_ source: NavigationSource, title: String) -> Bool {
        guard let state, navigationEnabled else { return false }
        syncNavigationCamera()
        if let current = navigationStart, current.source == source { return canEdit(with: current.token) }
        finishNavigation()
        let token = state.sceneHistory?.begin(title) { [weak self] in
            self?.finishNavigation()
        }
        guard canEdit(with: token) else { return false }
        navigationStart = (source, token, pose)
        return true
    }

    private func finishNavigation() {
        navigationDrag = nil
        guard let start = navigationStart else { return }
        navigationStart = nil
        state?.sceneHistory?.end(start.token, changed: start.camera != pose)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        finishInteractions()
        return true
    }

    override func selectAll(_ sender: Any?) {
        guard navigationEnabled, window?.firstResponder === self, let state else {
            super.selectAll(sender)
            return
        }
        applySelection(Set(state.workspaceObjects.map(\.id)), in: state, action: "全选对象")
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard navigationEnabled, let window, window.isKeyWindow, window.firstResponder === self,
              window.attachedSheet == nil, window.sheetParent == nil, !(window is NSPanel),
              let chord = WorkspaceKeyboardNavigation.Chord(event: event),
              !keyboardNavigation.hasAssignedShortcut(chord), let state else {
            return super.performKeyEquivalent(with: event)
        }
        let command: WorkspaceNavigationCommand
        switch chord.viewportAliasChord {
        case .init("d", modifiers: .command):
            if !event.isARepeat { applySelection([], in: state, action: "取消选择") }
            return true
        case .init("0", modifiers: .command): command = .frameSelected
        case .init("=", modifiers: .command), .init("+", modifiers: .command),
             .init("=", modifiers: [.command, .shift]), .init("+", modifiers: [.command, .shift]):
            command = .zoomIn
        case .init("-", modifiers: .command): command = .zoomOut
        default: return super.performKeyEquivalent(with: event)
        }
        if command != .frameSelected || !event.isARepeat {
            finishInteractions()
            command.perform(in: state, viewportSize: bounds.size, navigationEnabled: navigationEnabled)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\u{1b}",
           boxSelectionEnabled || boxSelectionDrag != nil || pointerStart?.cancelsWithEscape == true {
            cancelOperation(nil)
            return
        }
        if navigationEnabled, window?.firstResponder === self,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            switch event.specialKey {
            case .backspace, .delete, .deleteForward:
                // Like the scene list: the whole selection leaves the scene in one undoable step.
                // Source files are untouched.
                if !event.isARepeat, let state {
                    var ids = state.listSelectionIDs
                    if let id = state.selection { ids.insert(id) }
                    state.sceneHistory?.removeSceneObjects(ids)
                }
                return
            default: break
            }
        }
        guard navigationEnabled, window?.firstResponder === self else {
            super.keyDown(with: event)
            return
        }
        if WorkspaceKeyboardNavigation.Chord(event: event) == WorkspaceKeyboardNavigation.Chord("a", modifiers: .command) {
            if !event.isARepeat { selectAll(nil) }
            return
        }
        let command: WorkspaceNavigationCommand
        if event.isARepeat {
            // Modifiers can change while the physical key is still held.
            guard case let .key(code, active)? = navigationStart?.source, code == event.keyCode else {
                // A held workspace command acts once.
                if let held = keyboardNavigation.command(for: event), held.cameraAction == nil { return }
                super.keyDown(with: event)
                return
            }
            command = active
        } else {
            guard let assigned = keyboardNavigation.command(for: event) else {
                super.keyDown(with: event)
                return
            }
            command = assigned
            finishInteractions()
        }
        guard let action = command.cameraAction else {
            performWorkspaceCommand(command)
            return
        }
        let source = NavigationSource.key(event.keyCode, command)
        guard beginNavigation(source, title: action.rawValue) else { return }
        let previous = pose
        command.apply(to: &pose, target: selectedObject, viewportSize: bounds.size)
        if pose != previous { updateCamera() }
    }

    private func performWorkspaceCommand(_ command: WorkspaceNavigationCommand) {
        guard let state else { return }
        switch command {
        case .moveTool, .rotateTool:
            // Combined controls already show both handle sets.
            guard !combinesMoveAndRotate else { return }
            state.chooseTransformTool(command == .moveTool ? .move : .rotate)
        case .togglePhysics:
            state.togglePhysicsPaused()
        case .toggleDrawingReference:
            // The SwiftUI toggle observes this preference and passes it back through `update`.
            let key = SceneViewport.drawingReferencePreference
            viewPreferences.set(!viewPreferences.bool(forKey: key), forKey: key)
        default:
            break
        }
    }

    override func keyUp(with event: NSEvent) {
        if case let .key(code, _)? = navigationStart?.source, code == event.keyCode {
            finishNavigation()
        } else {
            super.keyUp(with: event)
        }
    }

    override func flagsChanged(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { finishNavigation() }
        if inflationHold != nil { steerInflationHold(deflates: event.modifierFlags.contains(.shift)) }
        // Holding Command or Control changes what a press would grab.
        if pointerAction == nil, let window {
            updateHover(at: convert(window.mouseLocationOutsideOfEventStream, from: nil), flags: event.modifierFlags)
        }
        super.flagsChanged(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        if !beginMappedMouseDrag(event) { super.otherMouseDown(with: event) }
    }

    override func otherMouseDragged(with event: NSEvent) {
        if !updateMappedMouseDrag(event) { super.otherMouseDragged(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if !endMappedMouseDrag(event) { super.otherMouseUp(with: event) }
    }

    private func focusForMouseNavigation() {
        // Camera navigation leaves an active text editor in charge of keyboard shortcuts.
        if let window, !(window.firstResponder is NSText) {
            window.makeFirstResponder(self)
        }
    }

    private func beginMappedMouseDrag(_ event: NSEvent) -> Bool {
        let button = event.buttonNumber
        capturedNavigationButtons.remove(button)
        guard navigationEnabled, let motion = mouseNavigation.action(buttonNumber: button, modifiers: event.modifierFlags) else {
            return false
        }
        capturedNavigationButtons.insert(button)
        // An auxiliary navigation button must not take over an active left-button edit.
        if button != WorkspaceMouseNavigation.Button.left.rawValue,
           boxSelectionDrag != nil || inflationHold != nil || (pointerStart != nil && pointerAction?.objectID != nil) {
            return true
        }
        finishInteractions()
        focusForMouseNavigation()
        if beginNavigation(.mouse(button: button, action: motion), title: motion.cameraAction.rawValue) {
            navigationDrag = (convert(event.locationInWindow, from: nil), false)
        }
        return true
    }

    private func updateMappedMouseDrag(_ event: NSEvent) -> Bool {
        guard capturedNavigationButtons.contains(event.buttonNumber) else { return false }
        guard navigationEnabled, let drag = navigationDrag, let start = navigationStart,
              case let .mouse(button, motion) = start.source, button == event.buttonNumber,
              canEdit(with: start.token) else { return true }
        let point = convert(event.locationInWindow, from: nil)
        let dx = Float(point.x - drag.point.x)
        let down = Float(isFlipped ? point.y - drag.point.y : drag.point.y - point.y)
        guard dx != 0 || down != 0 else { return true }
        switch motion {
        case .orbit:
            pose.orbit(yawDelta: -dx * 0.008, tiltDelta: down * 0.008)
            updateCamera()
        case .pan:
            pan(horizontal: -dx, vertical: down)
        case .zoom:
            pose.zoom(logarithmicDelta: down * 0.009, target: selectedObject)
            updateCamera()
        }
        navigationDrag = (point, true)
        return true
    }

    private func endMappedMouseDrag(_ event: NSEvent) -> Bool {
        guard capturedNavigationButtons.contains(event.buttonNumber) else { return false }
        if case let .mouse(button, _)? = navigationStart?.source, button == event.buttonNumber {
            // The release can carry the final motion after the last drag event.
            if navigationDrag?.hasMoved == true { _ = updateMappedMouseDrag(event) }
            finishNavigation()
        }
        capturedNavigationButtons.remove(event.buttonNumber)
        return true
    }

    private func pan(horizontal: Float, vertical: Float) {
        pose.pan(horizontalPoints: horizontal, verticalPoints: vertical,
                 viewportWidth: Float(bounds.width), viewportHeight: Float(bounds.height))
        updateCamera()
    }

    private func handle(
        at point: CGPoint, objectHit: (object: SceneObject, position: SIMD3<Float>)?
    ) -> HandleDrag? {
        guard showsOverlays, let object = selectedObject else { return nil }
        let ray = ray(through: point)
        let pointer = SIMD2<Float>(Float(point.x), Float(point.y))
        var closest: HandleDrag?
        var closestDistance: Float = 12
        let radius = handleRadius
        let ringRadius = radius * rotationHandleScale
        for tool in TransformTool.allCases where showsHandles(for: tool) {
            let segments = tool == .move ? 1 : 48
            let angularStep = 2 * Float.pi / Float(segments)
            for axis in Axis.allCases {
                var worldStart = tool == .move ? object.position + axis.direction * radius * 0.34
                    : object.position + axis.circlePoint(angle: 0) * ringRadius
                var projectedStart = project(worldStart)
                for index in 1...segments {
                    let worldEnd = tool == .move ? object.position + axis.direction * radius * 1.1
                        : object.position + axis.circlePoint(angle: Float(index) * angularStep) * ringRadius
                    let projectedEnd = project(worldEnd)
                    // Keep the shared endpoint even if this segment is clipped or misses.
                    defer {
                        worldStart = worldEnd
                        projectedStart = projectedEnd
                    }
                    guard let startPoint = projectedStart, let projectedEnd else { continue }
                    let start = SIMD2<Float>(Float(startPoint.x), Float(startPoint.y))
                    let delta = SIMD2<Float>(Float(projectedEnd.x), Float(projectedEnd.y)) - start
                    let length = simd_length(delta)
                    guard length > 1.5 else { continue }
                    let relative = pointer - start
                    let along = min(length, max(0, simd_dot(relative, delta / length)))
                    let separation = simd_length(relative - along * delta / length)
                    guard separation < closestDistance else { continue }
                    if let objectHit, objectHit.object.id != object.id, let ray {
                        let screenFraction = along / length
                        let forward = -pose.orbitDirection
                        let startDepth = simd_dot(worldStart - pose.eye, forward)
                        let endDepth = simd_dot(worldEnd - pose.eye, forward)
                        guard startDepth > 0, endDepth > 0 else { continue }
                        // Interpolate the screen position in perspective before comparing scene depth.
                        let worldFraction = screenFraction * startDepth /
                            ((1 - screenFraction) * endDepth + screenFraction * startDepth)
                        let worldHit = worldStart + (worldEnd - worldStart) * worldFraction
                        // A projected handle takes input only if it is in front of the other object.
                        guard simd_dot(worldHit - objectHit.position, ray.direction) <= 0 else { continue }
                    }

                    closestDistance = separation
                    let units = tool == .move ? 0.76 * radius : 360 / Float(segments)
                    closest = HandleDrag(object: object, axis: axis, tool: tool, direction: delta / length,
                                         unitsPerPoint: units / length, lastRadialDirection: nil)
                }
            }
        }
        if let handle = closest, handle.tool == .rotate,
           let ray, abs(simd_dot(ray.direction, handle.axis.direction)) >= 0.12 {
            closest?.lastRadialDirection = radialDirection(at: point, around: object.position, axis: handle.axis)
        }
        return closest
    }

    private func planePoint(at point: CGPoint, center: SIMD3<Float>, normal: SIMD3<Float>) -> SIMD3<Float>? {
        guard let ray = ray(through: point) else { return nil }
        let alignment = simd_dot(ray.direction, normal)
        guard abs(alignment) > 0.0001 else { return nil }
        let distance = simd_dot(center - ray.origin, normal) / alignment
        guard distance > 0 else { return nil }
        return ray.origin + distance * ray.direction
    }

    private func radialDirection(at point: CGPoint, around center: SIMD3<Float>, axis: Axis) -> SIMD3<Float>? {
        guard let hit = planePoint(at: point, center: center, normal: axis.direction),
              simd_length_squared(hit - center) > 0.0001 else { return nil }
        return simd_normalize(hit - center)
    }

    private func apply(_ handle: inout HandleDrag, at point: CGPoint, previous: CGPoint, offset: SIMD2<Float>) {
        let axis = handle.axis.direction
        switch handle.tool {
        case .move:
            let displacement = simd_dot(offset, handle.direction) * handle.unitsPerPoint
            state?.setPosition(handle.object.position + displacement * axis, for: handle.object.id)
        case .rotate:
            let delta = SIMD2<Float>(Float(point.x - previous.x), Float(point.y - previous.y))
            if handle.combinesTranslation {
                applyCombinedRotation(handle, delta: delta, previous: previous)
                return
            }
            let radians: Double
            if let start = handle.lastRadialDirection {
                guard let end = radialDirection(at: point, around: handle.object.position, axis: handle.axis) else { return }
                // Consume pointer motion even when contact stops the object, so reversing immediately moves away.
                handle.lastRadialDirection = end
                radians = atan2(Double(simd_dot(axis, simd_cross(start, end))), Double(simd_dot(start, end)))
            } else {
                // An edge-on ring becomes a line. Track pointer motion along its projected tangent.
                let degrees = Double(simd_dot(delta, handle.direction) * handle.unitsPerPoint)
                radians = degrees * .pi / 180
            }
            state?.rotateAroundFixedCenter(axis: SIMD3<Double>(axis), radians: radians, for: handle.object.id)
        }
    }

    private func applyCombinedRotation(_ handle: HandleDrag, delta: SIMD2<Float>, previous: CGPoint) {
        guard let state, let object = state.workspaceObject(handle.object.id) else { return }

        // Use the picked segment's screen tangent to rotate and its perpendicular to translate.
        // A camera-facing drag plane keeps both inputs available even when the rotation axis faces the camera.
        let along = simd_dot(delta, handle.direction)
        let across = delta - along * handle.direction
        let destination = CGPoint(x: previous.x + CGFloat(across.x), y: previous.y + CGFloat(across.y))
        let normal = camera.orientation.act([0, 0, 1])
        guard let start = planePoint(at: previous, center: object.position, normal: normal),
              let end = planePoint(at: destination, center: object.position, normal: normal) else { return }

        let radians = Double(along * handle.unitsPerPoint) * .pi / 180
        state.transformRigidly(translation: SIMD3<Double>(end - start), axis: SIMD3<Double>(handle.axis.direction),
                              radians: radians, for: handle.object.id)
    }

    private enum Axis: CaseIterable {
        case x, y, z

        var direction: SIMD3<Float> {
            switch self {
            case .x: [1, 0, 0]
            case .y: [0, 1, 0]
            case .z: [0, 0, 1]
            }
        }

        var material: UnlitMaterial {
            let tint: NSColor = switch self {
            case .x: color(1.0, 0.39, 0.39)
            case .y: color(0.42, 0.85, 0.51)
            case .z: color(0.41, 0.68, 1.0)
            }
            return UnlitMaterial(color: tint)
        }

        func circlePoint(angle: Float) -> SIMD3<Float> {
            let u = cos(angle)
            let v = sin(angle)
            switch self {
            case .x: return [0, u, v]
            case .y: return [v, 0, u]
            case .z: return [u, v, 0]
            }
        }
    }

    private struct HandleDrag {
        let object: SceneObject
        let axis: Axis
        let tool: TransformTool
        let direction: SIMD2<Float>
        let unitsPerPoint: Float
        var lastRadialDirection: SIMD3<Float>?
        var combinesTranslation = false
    }

    private struct SpringTailDrag {
        let edit: VRMPhotoStage.SpringTailEdit
        let cursorStart: CGPoint
        let handleStart: CGPoint
        let farSide: Bool
    }

    private struct VRMForceDirectionDrag {
        let actor: UUID
        let force: VRMLocalSpringForce
        let previousDraft: SceneState.VRMForceDraft?
        let origin: SIMD3<Float>
        let tip: SIMD3<Float>
        let cursorStart: CGPoint
        let handleStart: CGPoint
        let farSide: Bool
    }

    private struct VRMAnchorDrag {
        let actor: UUID
        let anchor: VRMPhotoStage.SurfaceAnchor
        let position: SIMD3<Float>
        let grab: SIMD3<Float>
        let normal: SIMD3<Float>
    }

    private struct FixedPointDrag {
        let objectID: UUID
        let index: Int
        let original: SIMD3<Double>
        let grab: SIMD3<Float>
        let normal: SIMD3<Float>
    }

    private enum PointerAction {
        case springTail(SpringTailDrag)
        case vrmAnchor(VRMAnchorDrag)
        case vrmForceDirection(VRMForceDirectionDrag)
        case handle(HandleDrag)
        case body(SceneObject, grabPoint: SIMD3<Float>, normal: SIMD3<Float>)
        case fixedPoint(FixedPointDrag)
        case select
        case orbit(clearSelectionOnClick: Bool)

        var objectID: UUID? {
            switch self {
            case .handle(let handle): handle.object.id
            case .body(let object, _, _): object.id
            case .springTail, .vrmAnchor, .vrmForceDirection, .fixedPoint, .select, .orbit: nil
            }
        }

        var isSpringTail: Bool {
            if case .springTail = self { return true }
            return false
        }

        var isVRMForceDirection: Bool {
            if case .vrmForceDirection = self { return true }
            return false
        }

        var isVRMAnchor: Bool {
            if case .vrmAnchor = self { return true }
            return false
        }

        var isFixedPointDrag: Bool {
            if case .fixedPoint = self { return true }
            return false
        }

        var historyLabel: String {
            switch self {
            case .springTail: "拖动人物发束末端"
            case .vrmAnchor: "移动人物锚点"
            case .vrmForceDirection: "预览人物施力方向"
            case .handle(let handle) where handle.combinesTranslation: "移动并旋转物体"
            case .handle(let handle) where handle.tool == .rotate: "旋转物体"
            case .handle, .body: "移动物体"
            case .fixedPoint: "移动局部锚点"
            case .select: "选择物体"
            case .orbit: "调整视口"
            }
        }
    }
}

private final class BoxSelectionOutline: NSView {
    var rectangle: CGRect? {
        didSet {
            guard rectangle != oldValue else { return }
            isHidden = rectangle?.isEmpty ?? true
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { superview?.isFlipped ?? false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let rectangle, !rectangle.isEmpty else { return }
        let path = NSBezierPath(rect: rectangle)
        NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
        path.fill()
        NSColor.controlAccentColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

@MainActor
private final class WorkspaceAvatarFrames {
    private(set) var bridge: VRMWorkspaceEntity?
    private(set) var appliedPose: UUID?
    private var displayedParts: [PhotoObject]?
    private(set) var error: String?
    private var requestedPose: UUID?
    private var queued: VRMPhotoSubject?
    private var work: Task<Void, Never>?
    private let onDisplayed: () -> Void

    init(onDisplayed: @escaping () -> Void) { self.onDisplayed = onDisplayed }

    func cancel() {
        work?.cancel()
        work = nil
        queued = nil
    }

    func submit(_ snapshot: VRMPhotoSubject?, to parent: Entity) {
        if bridge?.id != snapshot?.id {
            work?.cancel()
            work = nil
            queued = nil
            requestedPose = nil
            appliedPose = nil
            displayedParts = nil
            error = nil
            bridge?.root.removeFromParent()
            bridge = snapshot.map { VRMWorkspaceEntity(id: $0.id) }
            if let bridge { parent.addChild(bridge.root) }
        }
        guard let snapshot, let bridge else { return }
        var placement = bridge.root.transform
        if placement.translation != snapshot.position || placement.rotation.vector != snapshot.orientation.vector {
            placement.translation = snapshot.position
            placement.rotation = snapshot.orientation
            bridge.root.transform = placement
        }
        guard requestedPose != snapshot.poseID else { return }
        requestedPose = snapshot.poseID
        error = nil
        if let initial = snapshot.takeInitialWorkspaceFrame() {
            do {
                try display(initial, poseID: snapshot.poseID, on: bridge)
                queued = nil
                return
            } catch {
                // Retry through the existing asynchronous renderer if the initial native apply fails.
            }
        }
        queued = snapshot
        if work == nil {
            let id = snapshot.id
            work = Task { [weak self] in await self?.prepareFrames(for: id) }
        }
    }

    func pickParts() -> [PhotoObject]? {
        guard let root = bridge?.root else { return nil }
        return displayedParts?.map {
            PhotoObject(mesh: $0.mesh, position: root.position, size: $0.size, orientation: root.orientation,
                        color: $0.color, objectID: $0.objectID, material: $0.material)
        }
    }

    func markerPoint(at surface: VRMPhotoStage.SurfaceAnchor.SurfacePoint, part: Int)
        -> (position: SIMD3<Float>, normal: SIMD3<Float>)? {
        guard let parts = displayedParts, parts.indices.contains(part), let root = bridge?.root else { return nil }
        let geometry = parts[part]
        let first = surface.triangle * 3
        guard (first + 2) < geometry.mesh.indices.count else { return nil }
        let corners = geometry.mesh.indices[first..<(first + 3)].map { geometry.mesh.positions[Int($0)] * geometry.size }
        let normal = simd_normalize(simd_cross(corners[1] - corners[0], corners[2] - corners[0]))
        let point = (0..<3).reduce(SIMD3<Float>.zero) { $0 + Float(surface.barycentric[$1]) * corners[$1] }
        return (root.position + root.orientation.act(point), root.orientation.act(normal))
    }

    private func prepareFrames(for id: UUID) async {
        defer { if bridge?.id == id { work = nil } }
        while let snapshot = queued, snapshot.id == id {
            queued = nil
            let worker = Task.detached(priority: .userInitiated) { try snapshot.prepareWorkspaceFrame() }
            do {
                let frame = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard let bridge, bridge.id == id else { return }
                if appliedPose == requestedPose && appliedPose != snapshot.poseID { continue }
                try display(frame, poseID: snapshot.poseID, on: bridge)
            } catch is CancellationError {
                return
            } catch {
                guard bridge?.id == id else { return }
                if requestedPose == snapshot.poseID { self.error = error.localizedDescription }
            }
        }
    }

    private func display(_ frame: VRMPhotoSubject.WorkspaceFrame, poseID: UUID, on bridge: VRMWorkspaceEntity) throws {
        // The submit path owns placement, including edits made while skinning is in flight.
        try bridge.applyGeometry(frame.mesh)
        appliedPose = poseID
        displayedParts = frame.parts
        error = nil
        onDisplayed()
    }
}

private func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
}

#if BALLOONBOX_OFFSCREEN
extension WorkspaceARView {
    func syncForOffscreenCheck(_ state: SceneState, navigationEnabled: Bool = true) {
        update(state: state, objects: state.workspaceObjects, avatars: state.vrm.subjects,
               selection: state.selection, surfaceAuthoringAnchors: state.selectedSurfaceAuthoringAnchors,
               localSpringForce: state.selection.flatMap { state.shownVRMSpringForce(for: $0) },
               springPosePick: state.selectedVRMSpringPosePick, tool: .move,
               showsOverlays: !viewPreferences.bool(forKey: SceneViewport.drawingReferencePreference),
               framingRequest: 0, enabledImportedMembranes: state.enabledImportedMembranes,
               navigationEnabled: navigationEnabled,
               placementPenetrationIDs: state.penetrationHighlightIDs)
    }

    @MainActor
    static func placementHighlightIDsForOffscreenCheck(scene: SceneState) throws -> Set<UUID> {
        guard MTLCreateSystemDefaultDevice() != nil else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let application = NSApplication.shared
        try OffscreenCheck.require(application.activationPolicy() == .prohibited ||
                                   application.setActivationPolicy(.prohibited), "activation policy")
        let viewport = WorkspaceARView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        viewport.syncForOffscreenCheck(scene)
        return Set(viewport.placementOutlines.compactMap { id, outline in
            outline.parent === viewport.overlayRoot && !outline.children.isEmpty ? id : nil
        })
    }

    private var activeAvatarFrames: WorkspaceAvatarFrames? {
        state?.vrm.activeID.flatMap { avatarFrames[$0] }
    }

    var offscreenAvatar: VRMWorkspaceEntity? { activeAvatarFrames?.bridge }
    var offscreenAvatarPoseID: UUID? { activeAvatarFrames?.appliedPose }
    var offscreenAvatarError: String? { activeAvatarFrames?.error }
    func offscreenEntity(_ id: UUID) -> Entity? { entities[id] }
    var offscreenForceArrow: Entity? { vrmForceArrow?.isEnabled == true ? vrmForceArrow : nil }
    /// The ground, grid and any shown handles, outlines or markers draw; the drawing reference view hides them all.
    var offscreenShowsOverlays: Bool { overlayRoot.isEnabledInHierarchy && gizmo.parent === overlayRoot }

    func offscreenPick(origin: SIMD3<Float>, direction: SIMD3<Float>) -> UUID? {
        guard let hit = scene.raycast(origin: origin, direction: direction, query: .nearest).first,
              let object = objectOwning(hit.entity) else { return nil }
        state?.selection = object.id
        return object.id
    }

    /// The scene this viewport shows inside the real workspace.
    var offscreenSceneState: SceneState? { state }
    /// The deformed surface the viewport currently shows for an imported balloon.
    func shownImportedMembraneSurface(for id: UUID) -> ImportedMembraneSurface? { importedMembraneVisuals[id]?.surface }
    /// The gas amount the inflatable balloon's viewport mesh was last built for (BX-42).
    func shownRoundOpenAir(for id: UUID) -> Double? { roundOpenVisuals[id]?.air }
    func shownOpenRevision(for id: UUID) -> Int? { roundOpenVisuals[id]?.appliedRevision }

    var offscreenIsPreparingMembraneViewport: Bool { preparingMembraneViewport != nil }

    /// A point on the selected object's X move arrow or Y rotation ring, in view points.
    func offscreenHandlePoint(rotation: Bool) -> CGPoint? {
        guard let object = selectedObject else { return nil }
        return project(rotation ? object.position + Axis.y.circlePoint(angle: 0.5) * handleRadius * rotationHandleScale
                                : object.position + Axis.x.direction * handleRadius * 0.7)
    }

    /// Where a press grabs the selected person's anchor marker, if it is shown and not hidden behind a surface.
    func offscreenVRMAnchorGrabPoint(_ id: UUID) -> CGPoint? {
        guard let state, let marker = vrmAnchorMarkers[id], let point = project(marker.position(relativeTo: nil)),
              vrmAnchorGrab(at: point, in: state)?.anchor.id == id else { return nil }
        return point
    }

    /// Where a press grabs the picked hair tail's handle, if it is shown and not hidden behind a surface.
    func offscreenSpringTailGrabPoint() -> CGPoint? {
        guard let state, let marker = springTailHandle, let pick = state.selectedVRMSpringPosePick, pick == springPosePick,
              let point = project(marker.position(relativeTo: nil)),
              visibleHandleDepth(marker, at: point, in: state) != nil else { return nil }
        return point
    }

    /// Where a press grabs the selected person's force arrow by its end, if it is shown and not hidden behind a surface.
    func offscreenForceDirectionGrabPoint() -> CGPoint? {
        guard let state, vrmForceArrow?.isEnabled == true, let handle = vrmForceDirectionHandle,
              let point = project(handle.position(relativeTo: nil)),
              vrmForceDirectionGrab(at: point, in: state) != nil else { return nil }
        return point
    }

    /// The shown force arrow's direction in the scene, in which the viewport draws it.
    var offscreenForceArrowDirection: SIMD3<Float>? {
        guard let arrow = vrmForceArrow, arrow.isEnabled else { return nil }
        return arrow.orientation(relativeTo: nil).act([0, 1, 0])
    }

    /// The shown hair tail handle's position, where the viewport draws it.
    var offscreenSpringTailPosition: SIMD3<Float>? {
        springTailHandle?.isEnabled == true ? springTailHandle?.position(relativeTo: nil) : nil
    }

    /// The object whose body a left press at this view point would drag, not one of its handles.
    func offscreenBodyGrab(at point: CGPoint) -> UUID? {
        guard let hit = objectHit(at: point), handle(at: point, objectHit: hit) == nil else { return nil }
        return hit.object.id
    }

    /// Where the selected object's Y move arrow is, in window coordinates.
    var offscreenSelectedArrowInWindow: CGPoint? {
        guard let object = selectedObject, let point = project(object.position + Axis.y.direction * handleRadius) else {
            return nil
        }
        return convert(point, to: nil)
    }

    /// Moves the pointer to `point` (window coordinates) as the tracking area reports it; whether a handle lights.
    func offscreenHoverLights(atWindowPoint point: CGPoint) -> Bool {
        guard let window, let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        ) else { return false }
        mouseMoved(with: event)
        return highlightedHandle != nil
    }

    /// How the last left press was interpreted, for diagnosing a press that started no edit.
    var offscreenPointerDiagnostic: String {
        let action = pointerAction.map { "\($0.historyLabel) object=\($0.objectID != nil)" } ?? "nil"
        return "navigation=\(navigationEnabled) boxSelection=\(boxSelectionEnabled) action=\(action) " +
            "started=\(pointerStart != nil) token=\(pointerStart?.token != nil) navigationDrag=\(navigationDrag != nil) " +
            "firstResponder=\(window?.firstResponder === self) tool=\(tool)"
    }
}

extension SceneViewport {
    @MainActor
    static func runOffscreenCheck(snapshotURL: URL) async throws {
        let (viewport, window) = try makeOffscreenViewport()
        try await viewport.checkInputOffscreen(in: window, snapshotURL: snapshotURL)
    }

    @MainActor
    static func runOffscreenImportCheck(modelURL: URL, snapshotURL: URL) async throws {
        let (viewport, window) = try makeOffscreenViewport()
        let state = SceneState()
        state.isPaused = true
        let originalScene = state.objects
        let originalSelection = state.selection
        do {
            try await state.importModel(from: modelURL.deletingPathExtension().appendingPathExtension("txt"))
            throw OffscreenCheck(step: "reject unsupported file")
        } catch ImportedModel.LoadError.unsupportedFile {
            try OffscreenCheck.require(state.objects == originalScene && state.selection == originalSelection,
                                       "rejected import preserves scene")
        }
        let modelID = try await state.importModel(from: modelURL)
        try await viewport.checkImportedModelOffscreen(state: state, modelID: modelID, in: window, snapshotURL: snapshotURL)
    }

    @MainActor
    static func captureRoundOpenOffscreen(state: SceneState, id: UUID, airs: [Double], output: URL) async throws -> [URL] {
        let (viewport, window) = try makeOffscreenViewport()
        return try await viewport.captureRoundOpen(state: state, id: id, airs: airs, in: window, output: output)
    }

    static func captureLiveInflateAuditOffscreen(source url: URL, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let balloon = try await OpenBalloon.load(from: url)
        let state = SceneState()
        state.isPaused = true
        state.removeObjectsFromScene(Set(state.objects.map(\.id)))
        let id = state.placeOpenBalloon(balloon)
        let (viewport, window) = try makeOffscreenViewport()
        try await viewport.captureLiveInflateAudit(state: state, balloon: balloon, id: id, in: window, output: output)
    }

    @MainActor
    private static func makeOffscreenViewport() throws -> (WorkspaceARView, NSWindow) {
        guard hasMetalDevice else { throw HeartPreviewMesh.LoadError.metalUnavailable }
        let application = NSApplication.shared
        try OffscreenCheck.require(application.activationPolicy() == .prohibited ||
                                   application.setActivationPolicy(.prohibited), "activation policy")
        let viewport = WorkspaceARView(frame: CGRect(x: 0, y: 0, width: 874, height: 640))
        let window = NSWindow(contentRect: viewport.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = viewport
        return (viewport, window)
    }
}

struct OffscreenCheck: LocalizedError {
    let step: String

    var errorDescription: String? { "Offscreen check failed: \(step)" }

    static func require(_ condition: @autoclosure () -> Bool, _ step: String) throws {
        guard condition() else { throw OffscreenCheck(step: step) }
    }

    static func value<Value>(_ value: Value?, _ step: String) throws -> Value {
        guard let value else { throw OffscreenCheck(step: step) }
        return value
    }
}

extension WorkspaceARView {
    private func sendOffscreenMouse(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow,
                                    modifiers: NSEvent.ModifierFlags = []) throws {
        let event = try OffscreenCheck.value(NSEvent.mouseEvent(
            with: type, location: convert(point, to: nil), modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ), "mouse event")
        switch type {
        case .leftMouseDown: mouseDown(with: event)
        case .leftMouseDragged: mouseDragged(with: event)
        case .leftMouseUp: mouseUp(with: event)
        case .mouseMoved: mouseMoved(with: event)
        default: throw OffscreenCheck(step: "unexpected mouse event")
        }
    }

    fileprivate func checkInputOffscreen(in window: NSWindow, snapshotURL: URL) async throws {
        try OffscreenCheck.require(!window.isVisible && Self.heartPreview != nil, "hidden window and packaged Heart P3")
        let state = SceneState()
        let balloon = try OffscreenCheck.value(state.selectedObject, "default balloon")
        state.selection = nil
        state.isPaused = true
        let photography = PhotoBackground()
        let panels = WorkspacePanelActions()
        state.installActionHistory(photography: photography, panels: panels)
        defer { withExtendedLifetime((photography, panels)) {} }
        let history = try OffscreenCheck.value(state.sceneHistory, "viewport history")
        let initialHistoryCount = history.rows.count

        func updateViewport(tool: TransformTool? = nil, combinesMoveAndRotate: Bool = false, showsOverlays: Bool = true) {
            update(state: state, objects: state.objects, selection: state.selection, tool: tool ?? state.transformTool,
                   combinesMoveAndRotate: combinesMoveAndRotate, showsOverlays: showsOverlays, framingRequest: 0)
        }

        func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws {
            try sendOffscreenMouse(type, at: point, in: window)
        }

        updateViewport()
        layoutSubtreeIfNeeded()
        let center = try OffscreenCheck.value(project(balloon.position), "project Heart P3")
        let first = CGPoint(x: center.x + 24, y: center.y + 8)
        let second = CGPoint(x: center.x + 48, y: center.y + 16)
        try mouse(.leftMouseDown, at: center)
        try OffscreenCheck.require(state.selection == balloon.id, "pick Heart P3 from empty selection")
        try mouse(.leftMouseDragged, at: first)
        let intermediate = try OffscreenCheck.value(state.selectedObject, "first body drag")
        try mouse(.leftMouseDragged, at: second)
        let moved = try OffscreenCheck.value(state.selectedObject, "second body drag")
        try OffscreenCheck.require(simd_distance(intermediate.position, balloon.position) > 0.05 &&
                                   simd_distance(moved.position, intermediate.position) > 0.05 && moved.fixed,
                                   "continuous body drag while fixed and paused")
        let movedPoint = try OffscreenCheck.value(project(moved.position), "project body drag")
        try OffscreenCheck.require(hypot(movedPoint.x - second.x, movedPoint.y - second.y) < 1, "body follows pointer")
        try mouse(.leftMouseUp, at: second)
        try OffscreenCheck.require(history.rows.count == initialHistoryCount + 1,
                                   "select and continuously drag in one history action")
        try await history.undo()
        try OffscreenCheck.require(state.selection == nil && state.workspaceObject(balloon.id) == balloon,
                                   "undo to the original position and empty selection")
        try await history.redo()
        try OffscreenCheck.require(state.selection == balloon.id && state.workspaceObject(balloon.id) == moved,
                                   "redo the complete pointer gesture")
        print("Heart P3 selection and continuous body drag: passed")

        let picker = SceneViewport(state: state, navigationEnabled: true).toolSelection
        let beforeToolChange = history.rows.count
        picker.wrappedValue = .rotate
        picker.wrappedValue = .rotate
        updateViewport()
        try OffscreenCheck.require(history.rows.count == beforeToolChange + 1 && rotationHandles.isEnabled && !moveHandles.isEnabled,
                                   "choosing rotation displays rings and records one picker change")
        try await history.undo()
        updateViewport()
        try OffscreenCheck.require(picker.wrappedValue == .move && moveHandles.isEnabled && !rotationHandles.isEnabled,
                                   "undo restores the picker and its move handles")
        try await history.redo()
        updateViewport()
        try OffscreenCheck.require(picker.wrappedValue == .rotate && rotationHandles.isEnabled && !moveHandles.isEnabled,
                                   "redo restores the picker and its rotation rings")
        try await history.undo()
        print("Transform picker, move handles and rotation rings undo/redo: passed")

        for axis in Axis.allCases {
            state.setPosition(balloon.position, for: balloon.id)
            updateViewport()
            let start = try OffscreenCheck.value(
                project(balloon.position + axis.direction * handleRadius * 0.9), "project \(axis) axis"
            )
            let handle = try OffscreenCheck.value(handle(at: start, objectHit: objectHit(at: start)), "find \(axis) axis")
            try OffscreenCheck.require(handle.axis == axis, "pick \(axis) axis")
            let end = CGPoint(x: start.x + CGFloat(handle.direction.x * 40), y: start.y + CGFloat(handle.direction.y * 40))
            try mouse(.leftMouseDown, at: start)
            try mouse(.leftMouseDragged, at: end)
            try mouse(.leftMouseUp, at: end)
            let current = try OffscreenCheck.value(state.selectedObject, "move \(axis) axis")
            let translation = current.position - balloon.position
            let axialDistance = simd_dot(translation, axis.direction)
            try OffscreenCheck.require(axialDistance > 0.08 &&
                                       simd_length(translation - axialDistance * axis.direction) < 0.0001,
                                       "translate only along \(axis)")
        }
        print("X, Y and Z handle translation: passed")

        state.setPosition(balloon.position, for: balloon.id)
        for axis in Axis.allCases {
            state.setRotation(.zero, for: balloon.id)
            updateViewport(tool: .rotate)
            func ringPoint(_ angle: Float) -> CGPoint? {
                project(balloon.position + axis.circlePoint(angle: angle) * handleRadius)
            }
            let samples = (0..<24).map { Float($0) * .pi / 12 }
            let startAngle = try OffscreenCheck.value(samples.first { angle in
                guard let point = ringPoint(angle), let handle = handle(at: point, objectHit: objectHit(at: point)) else {
                    return false
                }
                return handle.axis == axis && handle.lastRadialDirection != nil
            }, "find \(axis) rotation ring")
            let start = try OffscreenCheck.value(ringPoint(startAngle), "project \(axis) rotation ring")
            try mouse(.leftMouseDown, at: start)
            for index in 1...7 {
                let angle = Float(index) * .pi / 6
                let point = try OffscreenCheck.value(ringPoint(startAngle + angle), "project rotation step \(index)")
                try mouse(.leftMouseDragged, at: point)
                let actual = try OffscreenCheck.value(state.selectedObject?.orientation, "get rotation \(axis)")
                let vector = axis.circlePoint(angle: 0)
                try OffscreenCheck.require(simd_distance(actual.act(vector), axis.circlePoint(angle: angle)) < 0.05,
                                           "follow \(axis) ring at \(index * 30)°")
            }
            try mouse(.leftMouseUp, at: start)
        }
        print("X, Y and Z rotation rings through 210°: passed")

        state.setRotation(.zero, for: balloon.id)
        updateViewport(tool: .rotate)
        let combinedAxis = Axis.y
        let (combinedStart, combinedHandle) = try OffscreenCheck.value(
            (0..<24).compactMap { sample -> (CGPoint, HandleDrag)? in
                let radial = combinedAxis.circlePoint(angle: Float(sample) * .pi / 12)
                guard let point = project(balloon.position + radial * handleRadius),
                      let handle = handle(at: point, objectHit: objectHit(at: point)),
                      handle.axis == combinedAxis else { return nil }
                return (point, handle)
            }.first, "find a rotation ring for Shift drag"
        )
        let tangent = combinedHandle.direction
        let across = SIMD2<Float>(-tangent.y, tangent.x) * 28
        let delta = tangent * 32 + across
        let combinedEnd = CGPoint(x: combinedStart.x + CGFloat(delta.x), y: combinedStart.y + CGFloat(delta.y))
        try sendOffscreenMouse(.leftMouseDown, at: combinedStart, in: window, modifiers: .shift)
        try sendOffscreenMouse(.leftMouseDragged, at: combinedEnd, in: window, modifiers: .shift)
        try sendOffscreenMouse(.leftMouseUp, at: combinedEnd, in: window, modifiers: .shift)
        let combined = try OffscreenCheck.value(state.selectedObject, "read Shift drag transform")
        let beforeShift = try OffscreenCheck.value(project(balloon.position), "project the original centre")
        let afterShift = try OffscreenCheck.value(project(combined.position), "project the translated centre")
        let shift = SIMD2<Float>(Float(afterShift.x - beforeShift.x), Float(afterShift.y - beforeShift.y))
        let expectedAngle = 32 * combinedHandle.unitsPerPoint * .pi / 180
        let vector = combinedAxis.circlePoint(angle: 0)
        try OffscreenCheck.require(combined.fixed && state.isPaused && simd_distance(shift, across) < 1 &&
                                   simd_distance(combined.orientation.act(vector),
                                                 combinedAxis.circlePoint(angle: expectedAngle)) < 0.01,
                                   "Shift drag translates perpendicular to the ring tangent and rotates while paused")
        print("Shift rotation ring with simultaneous translation: passed")

        state.setPosition(balloon.position, for: balloon.id)
        state.setRotation(.zero, for: balloon.id)
        updateViewport(tool: .rotate, combinesMoveAndRotate: true)
        try await checkCombinedTransformControls(state: state, history: history, in: window)
        updateViewport(tool: .rotate)
        try OffscreenCheck.require(rotationHandles.isEnabled && !moveHandles.isEnabled && rotationHandles.scale == .one,
                                   "turning off combined controls restores the previous rotation tool")
        updateViewport()
        let upperHandle = balloon.position + Axis.y.direction * handleRadius * 0.9
        let handlePoint = try OffscreenCheck.value(project(upperHandle), "project occluded handle")
        let occluder = state.add(.box)
        state.setPosition(upperHandle + 0.25 * (camera.position - upperHandle), for: occluder)
        state.selection = balloon.id
        updateViewport()
        try mouse(.leftMouseDown, at: handlePoint)
        try mouse(.leftMouseUp, at: handlePoint)
        try OffscreenCheck.require(state.selection == occluder, "foreground box owns the pointer over hidden handle")
        state.setPosition([-0.95, 0.35, 0], for: occluder)
        state.selection = balloon.id
        updateViewport()
        print("Occluded handle yields to foreground object: passed")
        // BX-46: a resize builds the box's entity and picking shape again at the new size.
        let shrunk: SIMD3<Float> = [0.4, 0.2, 0.3]
        state.setSize(shrunk, for: occluder)
        updateViewport()
        let resizedBox = try OffscreenCheck.value(entities[occluder], "resized box entity")
        try OffscreenCheck.require(simd_distance(resizedBox.visualBounds(relativeTo: nil).extents, shrunk) < 0.001,
                                   "the viewport draws the resized box at its new size")
        state.setSize(SIMD3(repeating: 0.7), for: occluder)
        updateViewport()

        state.setFixed(false, for: balloon.id)
        state.isPaused = false
        let beforeHold = history.rows.count
        try mouse(.leftMouseDown, at: handlePoint)
        let held = state.selectedObject
        state.advance(by: 0.1)
        try OffscreenCheck.require(state.selectedObject == held, "holding handle owns running balloon immediately")
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try OffscreenCheck.require(history.rows.count == beforeHold, "focus loss on a motionless hold adds no history")
        state.advance(by: 0.1)
        try OffscreenCheck.require((state.selectedObject?.position.y ?? .infinity) < balloon.position.y,
                                   "lost key window releases running balloon")
        state.setFixed(true, for: balloon.id)
        state.setPosition(balloon.position, for: balloon.id)
        updateViewport()
        print("Running balloon hold and focus-loss release: passed")

        let cameraPosition = camera.position
        let cameraBefore = pose
        let beforeOrbit = history.rows.count
        try mouse(.leftMouseDown, at: CGPoint(x: 40, y: 40))
        try mouse(.leftMouseDragged, at: CGPoint(x: 97, y: 61))
        try OffscreenCheck.require(simd_distance(cameraPosition, camera.position) > 0.05, "orbit from the background")
        let cameraAfter = pose
        try await history.undo()
        try OffscreenCheck.require(history.rows.count == beforeOrbit + 1 && state.editorCamera == cameraBefore,
                                   "undo a running orbit before releasing the pointer")
        try mouse(.leftMouseDragged, at: CGPoint(x: 121, y: 83))
        try mouse(.leftMouseUp, at: CGPoint(x: 121, y: 83))
        try OffscreenCheck.require(state.editorCamera == cameraBefore, "late drag events preserve the restored camera")
        try await history.redo()
        try OffscreenCheck.require(state.editorCamera == cameraAfter, "redo the whole orbit")

        state.setPosition(balloon.position, for: balloon.id)
        state.selection = balloon.id
        updateViewport(combinesMoveAndRotate: true)
        let yHandle = try OffscreenCheck.value(project(balloon.position + Axis.y.direction * handleRadius * 0.9),
                                               "project the Y handle for the drawing reference view")
        try OffscreenCheck.require(gizmo.isEnabledInHierarchy && handle(at: yHandle, objectHit: objectHit(at: yHandle)) != nil,
                                   "the Y handle shows and takes input in the ordinary view")
        let referenceRows = history.rows.count
        let referenceObjects = state.objects
        updateViewport(combinesMoveAndRotate: true, showsOverlays: false)
        try OffscreenCheck.require(!overlayRoot.isEnabledInHierarchy && !gizmo.isEnabledInHierarchy &&
                                   entities[balloon.id]?.isEnabledInHierarchy == true &&
                                   handle(at: yHandle, objectHit: objectHit(at: yHandle)) == nil &&
                                   state.objects == referenceObjects && history.rows.count == referenceRows,
                                   "the drawing reference view hides ground, grid and handles, keeps the models and changes nothing")
        let referenceURL = snapshotURL.deletingPathExtension().appendingPathExtension("drawing-reference.png")
        try await captureOffscreen(in: window, to: referenceURL)
        updateViewport(combinesMoveAndRotate: true)
        try OffscreenCheck.require(overlayRoot.isEnabledInHierarchy && gizmo.isEnabledInHierarchy,
                                   "leaving the drawing reference view restores the overlays")
        print("Drawing reference view: overlays hidden, hidden handles ignore input, scene unchanged")
        try await captureOffscreen(in: window, to: snapshotURL)
    }

    private func checkCombinedTransformControls(state: SceneState, history: ProjectActionHistory,
                                                in window: NSWindow) async throws {
        let original = try OffscreenCheck.value(state.selectedObject, "selected object with combined controls")
        let cameraBefore = state.editorCamera
        try OffscreenCheck.require(gizmo.isEnabled && moveHandles.isEnabled && rotationHandles.isEnabled,
                                   "both groups are visible together")

        let arrow = try OffscreenCheck.value(project(original.position + Axis.y.direction * handleRadius),
                                             "project the combined Y arrow")
        let move = try OffscreenCheck.value(handle(at: arrow, objectHit: objectHit(at: arrow)), "pick the combined Y arrow")
        try OffscreenCheck.require(move.tool == .move && move.axis == .y, "arrow picks only the move action")
        let yArrow = HandleKey(tool: .move, axis: .y)
        func lit(_ key: HandleKey?) -> Bool {
            highlightedHandle == key && handleParts.allSatisfy { entry in
                let tint = (entry.key == key ? UnlitMaterial(color: Self.handleHighlightColor) : entry.key.axis.material).color.tint
                return entry.value.allSatisfy { ($0.model?.materials.first as? UnlitMaterial)?.color.tint == tint }
            }
        }
        // BX-47: hover lights exactly the arrow a press would grab, and only while it can be grabbed.
        let historyBeforeHover = history.rows.count
        try sendOffscreenMouse(.mouseMoved, at: CGPoint(x: 4, y: 4), in: window)
        try OffscreenCheck.require(lit(nil), "no handle is lit away from the gizmo")
        try sendOffscreenMouse(.mouseMoved, at: arrow, in: window)
        try OffscreenCheck.require(lit(yArrow), "hovering the Y arrow lights only its line and tip")
        try sendOffscreenMouse(.mouseMoved, at: arrow, in: window, modifiers: .command)
        try OffscreenCheck.require(lit(nil), "Command, which box-selects on press, leaves the arrow unlit")
        try sendOffscreenMouse(.mouseMoved, at: arrow, in: window)
        update(state: state, objects: state.objects, selection: state.selection, tool: .rotate, framingRequest: 0)
        try OffscreenCheck.require(lit(nil), "switching to the rotate tool drops the hidden arrow's highlight")
        update(state: state, objects: state.objects, selection: state.selection, tool: .move,
               combinesMoveAndRotate: true, framingRequest: 0)
        try sendOffscreenMouse(.mouseMoved, at: arrow, in: window)
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        try OffscreenCheck.require(lit(nil) && state.selectedObject == original && history.rows.count == historyBeforeHover,
                                   "deactivating the window drops the highlight; hovering edits nothing")
        let destination = CGPoint(x: arrow.x + CGFloat(move.direction.x * 40), y: arrow.y + CGFloat(move.direction.y * 40))
        try sendOffscreenMouse(.mouseMoved, at: arrow, in: window)
        try sendOffscreenMouse(.leftMouseDown, at: arrow, in: window)
        try OffscreenCheck.require(lit(yArrow), "the pressed arrow stays lit")
        try sendOffscreenMouse(.leftMouseDragged, at: destination, in: window)
        try OffscreenCheck.require(lit(yArrow), "the dragged arrow stays lit")
        try sendOffscreenMouse(.leftMouseUp, at: destination, in: window)
        let moved = try OffscreenCheck.value(state.selectedObject, "pose after the combined Y arrow drag")
        try OffscreenCheck.require(moved.position.y > original.position.y && moved.rotationDegrees == original.rotationDegrees &&
                                   history.rows.last?.title == "移动物体", "arrow moves without rotating")
        update(state: state, objects: state.objects, selection: state.selection, tool: .rotate,
               combinesMoveAndRotate: true, framingRequest: 0)

        let radius = gizmo.scale.x * rotationHandles.scale.x
        func ringPoint(_ angle: Float) -> CGPoint? {
            project(moved.position + Axis.y.circlePoint(angle: angle) * radius)
        }
        let samples = (0..<24).map { Float($0) * .pi / 12 }
        let angle = try OffscreenCheck.value(samples.first { angle in
            guard let point = ringPoint(angle), let pick = handle(at: point, objectHit: objectHit(at: point)) else { return false }
            return pick.tool == .rotate && pick.axis == .y
        }, "pick an exposed part of the combined Y ring")
        let start = try OffscreenCheck.value(ringPoint(angle), "project the combined Y ring")
        let end = try OffscreenCheck.value(ringPoint(angle + .pi / 6), "project the next position on the Y ring")
        let yRing = HandleKey(tool: .rotate, axis: .y)
        try sendOffscreenMouse(.mouseMoved, at: start, in: window)
        try OffscreenCheck.require(lit(yRing), "hovering the Y ring lights the whole ring")
        try sendOffscreenMouse(.leftMouseDown, at: start, in: window)
        try sendOffscreenMouse(.leftMouseDragged, at: end, in: window)
        try OffscreenCheck.require(lit(yRing), "the dragged ring stays lit")
        try sendOffscreenMouse(.leftMouseUp, at: end, in: window)
        try sendOffscreenMouse(.mouseMoved, at: CGPoint(x: 4, y: 4), in: window)
        try OffscreenCheck.require(lit(nil), "leaving the ring restores every axis colour")
        let rotated = try OffscreenCheck.value(state.selectedObject, "pose after the combined Y ring drag")
        try OffscreenCheck.require(rotated.position == moved.position && rotated.rotationDegrees != moved.rotationDegrees &&
                                   state.editorCamera == cameraBefore && history.rows.last?.title == "旋转物体",
                                   "ring rotates in place without moving the object or camera")
        try await history.undo()
        try OffscreenCheck.require(state.selectedObject == moved, "undo rotation independently")
        try await history.undo()
        try OffscreenCheck.require(state.selectedObject == original, "undo translation independently")
        try await history.redo()
        try await history.redo()
        try OffscreenCheck.require(state.selectedObject == rotated, "redo both combined-control drags in order")
        try await history.undo()
        try await history.undo()
        print("Combined arrows and rings: separate drags and undo/redo passed; hover lights the arrow or ring a press grabs")
    }

    fileprivate func checkImportedModelOffscreen(
        state: SceneState, modelID: UUID, in window: NSWindow, snapshotURL: URL
    ) async throws {
        let imported = try OffscreenCheck.value(state.selectedObject, "new import is selected")
        let balloon = try OffscreenCheck.value(state.objects.first { $0.kind == .balloon }, "initial balloon")
        guard state.isPaused, !window.isVisible, imported.id == modelID, case .imported(let model) = imported.kind,
              model.proxies.count == 2, simd_distance(model.size, [1.92, 0.56, 0.8]) < 0.005 else {
            throw OffscreenCheck(step: "import native two-component USDZ at source scale while paused")
        }
        let pad = try OffscreenCheck.value(model.proxies.min(by: { $0.center.x < $1.center.x }), "tall pad")
        func updateViewport(tool: TransformTool = .move) {
            update(state: state, objects: state.objects, selection: state.selection, tool: tool, framingRequest: 0)
        }
        func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws {
            try sendOffscreenMouse(type, at: point, in: window)
        }

        state.setPosition([0, imported.size.y / 2, 0], for: modelID)
        state.selection = nil
        updateViewport()
        layoutSubtreeIfNeeded()
        let placed = try OffscreenCheck.value(state.objects.first { $0.id == modelID }, "placed USDZ object")
        let rendered = try OffscreenCheck.value(entities[modelID], "imported RealityKit hierarchy")
        try OffscreenCheck.require(simd_distance(rendered.visualBounds(relativeTo: rendered).extents, model.size) < 0.005,
                                   "rendered hierarchy preserves USDZ size")
        let padPoint = try OffscreenCheck.value(project(placed.position + pad.center), "project imported component")
        try mouse(.leftMouseDown, at: padPoint)
        try mouse(.leftMouseUp, at: padPoint)
        try OffscreenCheck.require(state.selection == modelID, "real viewport hit selects imported object")
        updateViewport()

        let start = try OffscreenCheck.value(project(placed.position + Axis.x.direction * handleRadius * 0.9), "USDZ X handle")
        let handle = try OffscreenCheck.value(handle(at: start, objectHit: objectHit(at: start)), "pick USDZ movement handle")
        try OffscreenCheck.require(handle.axis == .x, "choose X axis for USDZ")
        let end = CGPoint(x: start.x + CGFloat(handle.direction.x * 28), y: start.y + CGFloat(handle.direction.y * 28))
        try mouse(.leftMouseDown, at: start)
        try mouse(.leftMouseDragged, at: end)
        try mouse(.leftMouseUp, at: end)
        let moved = try OffscreenCheck.value(state.selectedObject, "moved USDZ object")
        try OffscreenCheck.require(moved.position.x > placed.position.x + 0.05 &&
                                   moved.position.y == placed.position.y && moved.position.z == placed.position.z,
                                   "move USDZ along only the X axis while paused")

        updateViewport(tool: .rotate)
        func ringPoint(_ angle: Float) -> CGPoint? {
            project(moved.position + Axis.y.circlePoint(angle: angle) * handleRadius)
        }
        let samples = (0..<24).map { Float($0) * .pi / 12 }
        let startAngle = try OffscreenCheck.value(samples.first { angle in
            guard let position = ringPoint(angle), let handle = self.handle(at: position, objectHit: objectHit(at: position)) else {
                return false
            }
            return handle.axis == .y && handle.lastRadialDirection != nil
        }, "pick USDZ Y ring")
        let ringStart = try OffscreenCheck.value(ringPoint(startAngle), "project USDZ Y ring")
        let ringEnd = try OffscreenCheck.value(ringPoint(startAngle + .pi / 2), "project USDZ quarter turn")
        try mouse(.leftMouseDown, at: ringStart)
        try mouse(.leftMouseDragged, at: ringEnd)
        try mouse(.leftMouseUp, at: ringEnd)
        let turned = try OffscreenCheck.value(state.selectedObject, "rotated USDZ object")
        try OffscreenCheck.require(turned.position == moved.position &&
                                   simd_distance(turned.orientation.act([1, 0, 0]), [0, 0, -1]) < 0.05,
                                   "rotate USDZ around Y while paused")
        print("External USDZ imported at source scale, selected, translated and rotated while paused: passed")

        let top = turned.position + turned.orientation.act(pad.center + [0, pad.halfSize.y, 0])
        state.setPosition(top + [0, balloon.collisionRadius + 0.6, 0], for: balloon.id)
        state.setFixed(false, for: balloon.id)
        let beforeResume = state.objects
        state.advance(by: 0.1)
        try OffscreenCheck.require(state.objects == beforeResume, "pause retains imported pose and free balloon position")
        state.isPaused = false

        func settleBalloon() throws -> SceneObject {
            for _ in 0..<180 { state.advance(by: 1 / 60) }
            return try OffscreenCheck.value(state.objects.first { $0.id == balloon.id }, "contact balloon")
        }
        let onPad = try settleBalloon()
        try OffscreenCheck.require(abs(onPad.position.y - top.y - balloon.collisionRadius) < 0.005,
                                   "balloon rests on turned USDZ component proxy after resume")
        print("Balloon settled on component proxy at Y=\(onPad.position.y) m")
        state.setPosition(turned.position + [0, 1.3, 0], for: balloon.id)
        let inGap = try settleBalloon()
        try OffscreenCheck.require(abs(inGap.position.y - balloon.collisionRadius) < 0.005,
                                   "gap between imported components allows contact with floor")
        print("Negative control passed through component gap and settled on floor at Y=\(inGap.position.y) m")

        state.setPosition(onPad.position, for: balloon.id)
        state.selection = nil
        updateViewport()
        try await captureOffscreen(in: window, to: snapshotURL)
    }

    /// BX-42: frames an inflatable balloon once, then renders it at each gas amount (paused, so each applies at once).
    fileprivate func captureRoundOpen(state: SceneState, id: UUID, airs: [Double], in window: NSWindow,
                                      output: URL) async throws -> [URL] {
        state.isPaused = true
        update(state: state, objects: state.objects, selection: id, tool: state.transformTool, showsOverlays: false,
               framingRequest: 0)
        update(state: state, objects: state.objects, selection: id, tool: state.transformTool, showsOverlays: false,
               framingRequest: 1)
        var urls: [URL] = []
        for (index, air) in airs.enumerated() {
            state.setInflationTarget(air, for: id)
            update(state: state, objects: state.objects, selection: id, tool: state.transformTool, showsOverlays: false,
                   framingRequest: 1)
            // The mesh is built in the background; wait for this amount to be shown.
            let shown = state.workspaceObject(id)?.inflation?.air
            for _ in 0..<200 where roundOpenVisuals[id]?.air != shown { try await Task.sleep(for: .milliseconds(10)) }
            try OffscreenCheck.require(roundOpenVisuals[id]?.air == shown, "the viewport shows the new gas")
            let url = output.appending(path: "round-open-viewport-\(index).png")
            try await captureOffscreen(in: window, to: url)
            urls.append(url)
        }
        return urls
    }

    /// Captures LIVE-PHYSICS unobstructed inflation (P -> Normal -> MAX) and deflation (MAX -> P -> D)
    /// through the real `SceneDynamics` + `BalloonAVBD` + RealityKit viewport, logging per-step solve ms,
    /// pressure, extent vs approved static shape, and stitching a 4x3 contact sheet for direct visual audit!
    fileprivate func captureLiveInflateAudit(state: SceneState, balloon: OpenBalloon, id: UUID,
                                             in window: NSWindow, output: URL) async throws {
        let airD = balloon.air(at: .deflated)
        let airP = balloon.air(at: .puffed)
        let airN = balloon.air(at: .normal)
        let airM = balloon.air(at: .max)
        let rate = 0.005 // 5 L/s (matches onscreen frame-rate check!)
        let dt: Float = 1.0 / 60.0

        state.isPaused = true
        state.setInflationTarget(airP, for: id)
        state.setInflationRate(rate, for: id)
        update(state: state, objects: state.objects, selection: id, tool: state.transformTool, showsOverlays: false, framingRequest: 0)
        update(state: state, objects: state.objects, selection: id, tool: state.transformTool, showsOverlays: false, framingRequest: 1)

        var shots: [(label: String, url: URL)] = []
        var stepTimesMs: [Double] = []

        func snap(_ tag: String, _ label: String) async throws {
            update(state: state, objects: state.objects, selection: id, tool: state.transformTool, showsOverlays: false, framingRequest: 1)
            let targetRev = balloon.shownWall.dynamics != nil ? balloon.shown.revision : -1
            for _ in 0..<200 {
                if let rev = shownOpenRevision(for: id), (targetRev < 0 || rev == targetRev) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let fileURL = output.appending(path: "live_\(tag).png")
            try await captureOffscreen(in: window, to: fileURL)
            shots.append((label, fileURL))
            let curAir = state.workspaceObject(id)?.inflation?.air ?? 0
            let dyn = balloon.dynamicsState
            let refMesh = balloon.undentedMesh(air: curAir)
            let liveMesh = balloon.mesh(air: curAir)
            func ext(_ m: PhotoMesh?) -> SIMD3<Double> {
                guard let m, !m.positions.isEmpty else { return .zero }
                var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
                for p in m.positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
                return SIMD3<Double>(hi - lo) * 1000.0
            }
            let le = ext(liveMesh), re = ext(refMesh)
            let pPa = dyn?.pressure ?? 0
            let volL = (dyn?.volume ?? 0) * 1000.0
            print(String(format: "[%@] air=%.3fL vol=%.3fL P=%.0fPa | live=(%.1f,%.1f,%.1f)mm ref=(%.1f,%.1f,%.1f)mm | diff=(%+.1f,%+.1f,%+.1f)mm",
                         tag, curAir * 1000, volL, pPa, le.x, le.y, le.z, re.x, re.y, re.z, le.x - re.x, le.y - re.y, le.z - re.z))
        }

        // Start live physics at P
        state.isPaused = false
        for _ in 0..<3 {
            let t0 = CFAbsoluteTimeGetCurrent()
            await state.advanceOffscreen(by: dt)
            stepTimesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        }
        try await snap("00_P", "P")

        // Inflate P -> MAX at 5 L/s, capturing 7 milestones along the live trajectory
        state.setInflationTarget(airM, for: id)
        let upTargets: [(String, Double)] = [
            ("01_early", airP + 0.08 * (airN - airP)),
            ("02_mid1", airP + 0.25 * (airN - airP)),
            ("03_mid2", airP + 0.55 * (airN - airP)),
            ("04_Normal", airN),
            ("05_NtoM1", airN + 0.33 * (airM - airN)),
            ("06_NtoM2", airN + 0.67 * (airM - airN)),
            ("07_MAX", airM),
        ]
        var nextUp = 0
        let upSteps = Int(ceil((airM - airP) / (rate * Double(dt)))) + 30
        for _ in 0..<upSteps {
            let t0 = CFAbsoluteTimeGetCurrent()
            await state.advanceOffscreen(by: dt)
            stepTimesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
            let cur = state.workspaceObject(id)?.inflation?.air ?? 0
            while nextUp < upTargets.count && cur >= upTargets[nextUp].1 - 1e-6 {
                try await snap(upTargets[nextUp].0, upTargets[nextUp].0)
                nextUp += 1
            }
            if nextUp >= upTargets.count { break }
        }
        // Let MAX settle 15 frames and re-check
        for _ in 0..<15 {
            let t0 = CFAbsoluteTimeGetCurrent()
            await state.advanceOffscreen(by: dt)
            stepTimesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        }
        try await snap("08_MAX_settled", "MAX settled")

        // Deflate MAX -> D at 5 L/s, capturing 3 deflation milestones
        state.setInflationTarget(airD, for: id)
        let downTargets: [(String, Double)] = [
            ("09_def_N", airN),
            ("10_def_mid", airP + 0.25 * (airN - airP)),
            ("11_def_D", airD),
        ]
        var nextDown = 0
        let downSteps = Int(ceil((airM - airD) / (rate * Double(dt)))) + 30
        for _ in 0..<downSteps {
            let t0 = CFAbsoluteTimeGetCurrent()
            await state.advanceOffscreen(by: dt)
            stepTimesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
            let cur = state.workspaceObject(id)?.inflation?.air ?? 0
            while nextDown < downTargets.count && cur <= downTargets[nextDown].1 + 1e-6 {
                try await snap(downTargets[nextDown].0, downTargets[nextDown].0)
                nextDown += 1
            }
            if nextDown >= downTargets.count { break }
        }

        // Stitch 4x3 contact sheet
        let cols = 4, rows = 3, tw = 437, th = 320
        let sheetW = cols * tw, sheetH = rows * th
        if let ctx = CGContext(data: nil, width: sheetW, height: sheetH, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))
            for (idx, item) in shots.prefix(cols * rows).enumerated() {
                if let img = NSImage(contentsOf: item.url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let c = idx % cols, r = idx / cols
                    ctx.draw(img, in: CGRect(x: c * tw, y: (rows - 1 - r) * th, width: tw, height: th))
                }
            }
            if let cg = ctx.makeImage(),
               let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                try png.write(to: output.appending(path: "live_audit_sheet.png"))
            }
        }
        let sorted = stepTimesMs.sorted()
        let med = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        print(String(format: "Live inflate audit (%@): %d steps, median %.2f ms, p95 %.2f ms -> %@",
                     balloon.displayName, stepTimesMs.count, med, p95, output.appending(path: "live_audit_sheet.png").path))
    }

    private func captureOffscreen(in window: NSWindow, to url: URL) async throws {
        let (width, height): (Int, Int) = try await withCheckedThrowingContinuation { continuation in
            var completed = false
            let timeout = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard !completed else { return }
                completed = true
                continuation.resume(throwing: OffscreenCheck(step: "snapshot deadline (RealityKit draws nothing while the display is off or the screen is locked)"))
            }
            snapshot(saveToHDR: false) { image in
                guard !completed else { return }
                completed = true
                timeout.cancel()
                continuation.resume(with: Result {
                    let pixels = try OffscreenCheck.value(image?.tiffRepresentation, "snapshot pixels")
                    let bitmap = try OffscreenCheck.value(NSBitmapImageRep(data: pixels), "snapshot bitmap")
                    let png = try OffscreenCheck.value(bitmap.representation(using: .png, properties: [:]), "snapshot PNG")
                    try png.write(to: url, options: .atomic)
                    return (bitmap.pixelsWide, bitmap.pixelsHigh)
                })
            }
        }
        try OffscreenCheck.require(width > 0 && height > 0 && !window.isVisible, "render with hidden window")
        print("RealityKit rendered \(width) × \(height) without showing a window")
    }
}

extension SceneViewport {
    @MainActor
    static func checkFixedPhotoObjectEditing(photoURL: URL?, output: URL) async throws {
        try OffscreenCheck.require(NSApplication.shared.setActivationPolicy(.prohibited), "no application activation")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let viewport = WorkspaceARView(frame: CGRect(x: 0, y: 0, width: 874, height: 640))
        try await viewport.checkFixedPhotoObjectEditing(photoURL: photoURL, output: output)
    }
}

extension WorkspaceARView {
    @MainActor
    fileprivate func checkFixedPhotoObjectEditing(photoURL: URL?, output: URL) async throws {
        let state = SceneState()
        state.isPaused = true
        let photo = PhotoBackground()
        let suite = "BalloonBox.PhotoObjectEdit.\(UUID())"
        let preferences = try OffscreenCheck.value(UserDefaults(suiteName: suite), "isolated layout preferences")
        defer { preferences.removePersistentDomain(forName: suite) }
        let library = WorkspaceLayoutPresets(preferences: preferences)
        let panels = WorkspacePanelActions(presets: library)
        let delivery = PhotoPreviewDelivery()
        state.installActionHistory(photography: photo, panels: panels, preferences: preferences)
        let history = try OffscreenCheck.value(state.sceneHistory, "installed history")
        let object = try OffscreenCheck.value(state.selectedObject, "built-in Heart P3")
        let fixedCamera = WorkspaceCamera(focus: object.position, yaw: 0.2, tilt: 0.1, distance: 3.2)
        let input: URL
        if let photoURL {
            input = photoURL
        } else {
            var image = RGBAImage(width: 144, height: 96)
            for i in 0..<(image.width * image.height) { image[i] = [48, 62, 74, 255] }
            let depths: [Float] = (0..<(image.width * image.height)).map { $0 % image.width < image.width / 2 ? 2 : 8 }
            let registration = PhotoIntrinsics(focal: [0.9, 1.35], center: [0.48, 0.52])
            let plate = PhotoFrameDepth(width: image.width, height: image.height, metres: depths)
            input = output.appendingPathComponent("registered.heic")
            try PhotoOutput.hdrHEICData(image.cgImage(), depth: plate, projection: registration).write(to: input)
        }
        let sourceHash = try await SceneDocument.Resource.fingerprint(of: input)
        try await photo.load(from: input, camera: fixedCamera, applyCameraExif: false)
        if photoURL != nil {
            try OffscreenCheck.require(photo.selectReference(at: [0.42, 0.68]) && photo.alignDepth(referenceMetres: 8),
                                       "align real HEIC disparity in the fixed camera")
        }
        try OffscreenCheck.require(photo.compositingDepth?.scale != nil, "load registered photographic depth")

        var refreshes = 0
        func sync() {
            update(state: state, objects: state.workspaceObjects, selection: state.selection, tool: .move,
                   combinesMoveAndRotate: true, framingRequest: 0,
                   onObjectTransformEnded: { token in
                       let previous = revision()
                       refreshes += 1
                       photo.refresh()
                       if let token {
                           delivery.retainCommittedDragFrame(token: token, currentObject: state.workspaceObject,
                                                            previous: previous, next: revision())
                       }
                   })
        }
        // This check measures drag and photography delivery at a small, explicit preview size.
        let editingSize = photo.previewPhoto.map { PhotoPreviewSize($0.color).limited(to: 960) }
        func revision() -> PhotoPreviewDelivery.Revision {
            .init(scene: state, photography: photo, vrm: state.vrm, previewSize: editingSize)
        }
        func frame(_ revision: PhotoPreviewDelivery.Revision) async throws -> PhotoBackground.Frame {
            try await delivery.render(scene: state, photography: photo, vrm: state.vrm, revision: revision)
            return try OffscreenCheck.value(delivery.finished(for: revision), "complete photo")
        }
        func depth(_ frame: PhotoBackground.Frame) throws -> [UInt32] {
            try OffscreenCheck.value(frame.depth, "nearest visible depth").metres.map(\.bitPattern)
        }
        func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws {
            let event = try OffscreenCheck.value(NSEvent.mouseEvent(with: type, location: convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 0), "windowless native mouse event")
            switch type {
            case .leftMouseDown: mouseDown(with: event)
            case .leftMouseDragged: mouseDragged(with: event)
            case .leftMouseUp: mouseUp(with: event)
            default: throw OffscreenCheck(step: "unexpected event")
            }
        }

        sync()
        layoutSubtreeIfNeeded()
        var latest = try await frame(revision())
        var axes: [[String: Any]] = []
        var renderPairs: [[String: Double]] = []
        let timingInputs = PhotoPreviewCache.Inputs(cache: PhotoPreviewCache(), depthRevision: photo.depthEditRevision)
        if let source = photo.previewPhoto {
            _ = try timingInputs.cache.raster(for: source.color, width: latest.image.width, height: latest.image.height)
        }
        for axis in Axis.allCases {
            let initial = try OffscreenCheck.value(state.selectedObject, "selected object before \(axis)")
            let prior = revision()
            let start = try OffscreenCheck.value(project(initial.position + axis.direction * handleRadius * 0.9),
                                                 "project \(axis) handle")
            let handle = try OffscreenCheck.value(handle(at: start, objectHit: objectHit(at: start)), "pick \(axis) handle")
            try OffscreenCheck.require(handle.tool == .move && handle.axis == axis, "pick the requested \(axis) translation axis")
            let offset = CGPoint(x: CGFloat(handle.direction.x * 40), y: CGFloat(handle.direction.y * 40))
            let mid = CGPoint(x: start.x + offset.x / 2, y: start.y + offset.y / 2)
            let end = CGPoint(x: start.x + offset.x, y: start.y + offset.y)
            let priorCount = refreshes
            try mouse(.leftMouseDown, at: start)
            try OffscreenCheck.require(history.holdsPhotographyPreview, "native handle acquires photo hold")
            let drag = try OffscreenCheck.value(history.photoObjectDrag, "native handle starts a lightweight editing preview")
            let dragTask = Task {
                try await delivery.renderObjectDrag(scene: state, photography: photo, vrm: state.vrm,
                                                    revision: prior, drag: drag)
            }
            defer { dragTask.cancel() }
            var priorInteraction: CGImage?
            for point in [mid, end] {
                try mouse(.leftMouseDragged, at: point)
                sync()
                try OffscreenCheck.require(refreshes == priorCount && revision() == prior &&
                    delivery.visible(for: prior, preferCompleted: true)?.image(hdrEnabled: false) === latest.sdrImage,
                    "drag keeps the same completed photo without a new revision")
                do {
                    try await delivery.render(scene: state, photography: photo, vrm: state.vrm, revision: prior)
                    throw OffscreenCheck(step: "admitted a camera frame during \(axis) drag")
                } catch is CancellationError {}
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                var interaction: PhotoBackground.Frame?
                while ContinuousClock.now < deadline {
                    if case .objectPreview(let frame)? = delivery.visible(for: prior, preferCompleted: true, dragToken: drag.token),
                       frame.sdrImage !== priorInteraction {
                        interaction = frame
                        break
                    }
                    try await Task.sleep(for: .milliseconds(10))
                }
                let clear = try OffscreenCheck.value(interaction, "present the current pose before releasing the axis")
                try OffscreenCheck.require(clear.image.width == latest.image.width && clear.image.height == latest.image.height,
                                           "keep the lightweight photo canvas size")
                let request = try photo.prepareRender(objects: state.objects, mode: .preview,
                    vrm: state.vrm.subject, workspaceCamera: state.editorCamera)
                var pair: [String: Double] = [:]
                for recordsVisibleDepth in renderPairs.count.isMultiple(of: 2) ? [true, false] : [false, true] {
                    let start = ProcessInfo.processInfo.systemUptime
                    let directDrag = try await request.render(longestEdge: 960, editingQuality: .fast,
                        previewInputs: timingInputs, recordsPreviewDepth: recordsVisibleDepth)
                    pair[recordsVisibleDepth ? "fullDepthMS" : "colorOnlyMS"] =
                        (ProcessInfo.processInfo.systemUptime - start) * 1000
                    let sameSDR = try RGBAImage(clear.sdrImage).bytes == RGBAImage(directDrag.sdrImage).bytes
                    let sameHDR = try CameraLensFrame.readLinear(clear.image) == CameraLensFrame.readLinear(directDrag.image)
                    try OffscreenCheck.require(sameSDR && sameHDR && clear.depth == nil &&
                        (directDrag.depth != nil) == recordsVisibleDepth,
                        "keep identical color and real occlusion; record output depth only when requested")
                }
                renderPairs.append(pair)
                priorInteraction = clear.sdrImage
            }
            let moved = try OffscreenCheck.value(state.selectedObject, "live object while holding \(axis)")
            let displacement = moved.position - initial.position
            let axialDistance = simd_dot(displacement, axis.direction)
            try OffscreenCheck.require(axialDistance > 0 && simd_length(displacement - axialDistance * axis.direction) < 0.0001
                && offscreenEntity(object.id)?.position == moved.position, "move the live mesh along \(axis) only")
            try mouse(.leftMouseUp, at: end)
            let released = revision()
            try OffscreenCheck.require(!history.holdsPhotographyPreview && refreshes == priorCount + 1 && released != prior
                && delivery.output(for: released) == nil && state.selectedObject?.position == moved.position,
                "request one latest-pose frame and retire stale Save")
            try OffscreenCheck.require(delivery.visible(for: released)?.image(hdrEnabled: false) === priorInteraction,
                                       "keep the matching clear pose visible without exposing it as a final export")
            let updated = try await frame(released)
            let changedDepth = try zip(depth(latest), depth(updated)).count { $0 != $1 }
            try OffscreenCheck.require(changedDepth > 0 && delivery.output(for: released) != nil,
                                       "complete the new \(axis) pose with changed visible depth")
            axes.append(["axis": String(describing: axis), "rejectedHeldRequests": 2, "admittedHeldRequests": 0,
                         "lightweightMotionFrames": 2,
                         "releaseRequests": refreshes - priorCount, "changedDepthPixels": changedDepth])
            latest = updated
        }

        let direct = try await photo.render(objects: state.objects, longestEdge: 960, vrm: state.vrm.subject,
                                            workspaceCamera: state.editorCamera)
        let rgbEqual = try RGBAImage(latest.sdrImage).bytes == RGBAImage(direct.sdrImage).bytes
        let hdrEqual = try CameraLensFrame.readLinear(latest.image) == CameraLensFrame.readLinear(direct.image)
        let depthEqual = try depth(latest) == depth(direct)
        try OffscreenCheck.require(rgbEqual && hdrEqual && depthEqual && photo.camera == fixedCamera && window == nil,
                                   "final SDR, HDR and depth equal the direct fixed-camera render")

        func pane() -> NSViewController {
            let controller = NSViewController()
            controller.view = NSView()
            return controller
        }
        let split = WorkspacePanelController(scene: pane(), viewport: pane(), inspector: pane(), legacyAutosaveName: nil)
        panels.controller = split
        panels.sceneHistory = history
        split.view.frame = CGRect(x: 0, y: 0, width: 1200, height: 780)
        split.view.layoutSubtreeIfNeeded()
        let standard = WorkspacePanelController.standardLayout
        panels.restoreLayout(standard)
        let focused = WorkspacePanelActions.Layout(sceneVisible: false, sceneWidth: 220,
                                                    inspectorVisible: true, inspectorWidth: 326)
        try OffscreenCheck.require(library.save(name: "摄影", layout: focused), "store the photography layout")
        let preset = try OffscreenCheck.value(library.preset(named: "摄影"), "select the photography preset")
        let project = try state.makeProjectDocument(photography: photo)
        let finishedRevision = revision()
        panels.applyPreset(preset)
        library.remove(preset.id)
        let reopenedLibrary = WorkspaceLayoutPresets(preferences: preferences)
        try OffscreenCheck.require(panels.layout == focused && reopenedLibrary.startupLayout == focused
            && reopenedLibrary.presets.isEmpty, "delete the applied preset and retain the panels for reopening")
        panels.applyStandardLayout()
        try OffscreenCheck.require(panels.layout == standard, "return to the standard panels")
        try await history.undo()
        try OffscreenCheck.require(panels.layout == focused, "undo standard back to the photography panels")
        try await history.redo()
        let afterLayouts = try state.makeProjectDocument(photography: photo)
        try OffscreenCheck.require(panels.layout == standard && afterLayouts == project && revision() == finishedRevision
            && delivery.finished(for: finishedRevision)?.sdrImage === latest.sdrImage && split.view.window == nil,
            "retain the selected pose, fixed camera, depth and latest photo across layout actions")
        let finalHash = try await SceneDocument.Resource.fingerprint(of: input)
        try OffscreenCheck.require(sourceHash == finalHash, "keep the HEIC input unchanged")
        let receipt: [String: Any] = [
            "input": photoURL == nil ? "registered-HEIC-fixture" : "real-HEIC",
            "sourceSHA256": sourceHash, "frameSize": [latest.image.width, latest.image.height],
            "axes": axes, "fixedCamera": true, "finalMatchesDirectSDRHDRDepth": true,
            "sameColorRenderPairs": renderPairs,
            "layoutSwitchDeleteStandardUndoRedo": true, "originalInputUnchanged": true,
        ]
        let data = try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output.appendingPathComponent("fixed-photo-object-edit.json"), options: .atomic)
        print("X, Y and Z each show two lightweight held poses and one final release; fixed photo and layout checks passed")
    }
}
#endif
