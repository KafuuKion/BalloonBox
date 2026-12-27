import CryptoKit
import Foundation

struct SceneDocument: Codable, Equatable, Sendable {
    private static let identifier = "balloonbox.scene"
    private static let layoutVersion = 1
    private static let projectVersion = 2
    private static let importedMembraneVersion = 3
    private static let sealedAirChamberVersion = 4
    private static let photoDepthVersion = 5
    private static let correctedReferenceVersion = 6
    private static let dynamicPropVersion = 7
    private static let sealedDoublePressVersion = 8
    private static let jointOpenSupportVersion = 9
    private static let jointSealedSupportVersion = 10
    private static let importedSurfaceForceVersion = 11
    private static let importedSurfaceSculptVersion = 12
    private static let builtinHeartSculptVersion = 13
    private static let roundPairedForceVersion = 14
    private static let roundPeakForceVersion = 15
    // Readers of V11–V15 can ignore the later optional jointSealed field.
    // Do not let them silently reopen and re-save a combined scene as V8 contact.
    private static let jointSealedWithSurfaceAuthoringVersion = 16
    private static let multipleAvatarsVersion = 17
    private static let legacyBalloonAnchorsVersion = 17
    private static let pairedWallCheckpointVersion = 17
    private static let avatarSpringPauseVersion = 18
    private static let legacyObliqueWallCheckpointVersion = 18
    private static let avatarSurfaceAnchorsVersion = 19
    // Never emit the old ambiguous V18 header for a new oblique project.
    // V20 also carries actor spring force and combines earlier wall and actor records.
    private static let combinedCheckpointVersion = 20
    // V21 carries surface states on any balloon shell, keyed by source fingerprint rather than an
    // asset list. Earlier readers would reject them as invalid contents; they now see a newer version.
    private static let genericBalloonSurfaceVersion = 21
    // V22 lets a free balloon carry its sustained force and turn under it, and a balloon carry several
    // anchors (BX-33, BX-07). Earlier readers rejected these as invalid contents; they now see a newer
    // version. A scene without them keeps its earlier version and bytes.
    private static let freeBalloonDynamicsVersion = 22
    private static let openSurfaceForceVersion = 23
    private static let legacyDynamicsVersion = 24
    private static let dynamicsVersion = 25

    private struct ObliquePayloadPresence: Decodable {
        struct Press: Decodable {
            struct State: Decodable {
                private enum Keys: String, CodingKey { case obliqueWall }
                let hasOblique: Bool

                init(from decoder: Decoder) throws {
                    hasOblique = try decoder.container(keyedBy: Keys.self).contains(.obliqueWall)
                }
            }
            let state: State
        }
        let importedDoublePresses: [Press]?
    }

    struct Object: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            case balloon, sphere, box, usdProp, usdBalloon
            /// BX-42: a Round v11 OPEN balloon; its resource is the handoff zip or folder.
            case roundOpenBalloon

            var isImported: Bool { self == .usdProp || self == .usdBalloon }
            var isBalloon: Bool { self == .balloon || self == .usdBalloon || self == .roundOpenBalloon }
            /// Kinds whose mesh has real walls, so a research preset (`PhotoConfiguration.materials`) applies.
            var hasWalls: Bool { isImported || self == .roundOpenBalloon }
        }

        let id: UUID
        let kind: Kind
        let name: String
        let position: SIMD3<Float>
        let rotationDegrees: SIMD3<Float>
        let size: SIMD3<Float>
        let fixed: Bool
        let isPhotographySet: Bool
        let resource: Resource?
        /// BX-38: present and true only when the object was taken out of physics. Older files
        /// have no key and keep physics on; older apps ignore the key.
        var physicsOff: Bool? = nil
        /// The gas of an inflatable balloon (BX-42); absent for every other kind.
        var inflation: SceneObject.Inflation? = nil
        /// BX-46: uniform scale of the source, written only away from 1. Older files open at their source size.
        /// Preset boxes and spheres keep their size in `size`. Inflatable gas stays in original-model units.
        var scale: Float? = nil
        /// New balloons start with crystal latex. A missing key keeps the authored or opaque appearance of older scenes.
        var crystalBalloonDefault: Bool? = nil

        fileprivate var isValid: Bool {
            guard position.allFinite && rotationDegrees.allFinite && size.allFinite &&
                size.x >= 0 && size.y >= 0 && size.z >= 0 && (size.x > 0 || size.y > 0 || size.z > 0) &&
                (!isPhotographySet || kind == .usdProp) &&
                scale.map({ kind != .box && kind != .sphere && SceneObject.scaleRange.contains($0) }) != false &&
                (crystalBalloonDefault != true || kind.isBalloon) else { return false }
            if kind == .roundOpenBalloon { return resource?.isValid == true && inflation?.isValid == true }
            return inflation == nil &&
                (kind.isImported ? resource?.isStaticModelReference == true : resource == nil && size.x > 0 && size.y > 0 && size.z > 0)
        }
    }

    struct Camera: Codable, Equatable, Sendable {
        let focus: SIMD3<Float>
        let yaw: Float
        let tilt: Float
        let distance: Float
        let equivalentFocalLengthMM: Double?
        let observationPivot: SIMD3<Float>?

        init(_ camera: WorkspaceCamera, includeObservationPivot: Bool = false) {
            focus = camera.focus
            yaw = camera.yaw
            tilt = camera.tilt
            distance = camera.distance
            equivalentFocalLengthMM = camera.equivalentFocalLengthMM
            observationPivot = includeObservationPivot ? camera.observationPivot : nil
        }

        var value: WorkspaceCamera {
            WorkspaceCamera(focus: focus, yaw: yaw, tilt: tilt, distance: distance,
                            observationPivot: observationPivot, equivalentFocalLengthMM: equivalentFocalLengthMM)
        }

        fileprivate var isValid: Bool {
            guard focus.allFinite, yaw.isFinite, tilt.isFinite, distance.isFinite, distance > 0,
                  observationPivot?.allFinite != false, equivalentFocalLengthMM.map(WorkspaceCamera.isValidEquivalentFocalLength) != false else { return false }
            let eye = value.eye
            return eye.allFinite && (eye.x != focus.x || eye.z != focus.z)
        }
    }

    struct CameraView: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let camera: Camera
        let observationPivot: SIMD3<Float>?

        init(id: String = UUID().uuidString, name: String, camera: WorkspaceCamera) {
            self.id = id
            self.name = name
            self.camera = Camera(camera)
            observationPivot = camera.observationPivot
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decode(String.self, forKey: .name)
            // Existing archives only have names. Keep their identifiers deterministic across reads.
            id = try values.decodeIfPresent(String.self, forKey: .id) ?? "legacy:\(name)"
            camera = try values.decode(Camera.self, forKey: .camera)
            observationPivot = try values.decodeIfPresent(SIMD3<Float>.self, forKey: .observationPivot)
        }

        var value: WorkspaceCamera {
            var camera = self.camera.value
            camera.observationPivot = observationPivot
            return camera
        }

        static func validName(_ input: String) -> String? {
            let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.rangeOfCharacter(from: .newlines) == nil else { return nil }
            return name
        }

        var isValid: Bool {
            !id.isEmpty && Self.validName(name) == name && camera.isValid && observationPivot?.allFinite != false
        }
    }

    struct Photography: Codable, Equatable, Sendable {
        struct Lighting: Codable, Equatable, Sendable {
            let enabled: Bool
            let source: SIMD2<Double>
            let keyColor: SIMD3<Double>
            let fillColor: SIMD3<Double>
            let fillFraction: Double
            let keyLightArea: PhotoKeyLightArea?
            let groundDirection: SIMD2<Double>?
            let keyExposure: Double?
            let fillGain: Double?
            // Light list additions. Older files have neither key, which keeps their single key and fill.
            let keyEnabled: Bool?
            let fillEnabled: Bool?
            let lights: [PhotoLight]?

            init(enabled: Bool, source: SIMD2<Double>, keyColor: SIMD3<Double>, fillColor: SIMD3<Double>,
                 fillFraction: Double, keyLightArea: PhotoKeyLightArea? = nil, groundDirection: SIMD2<Double>? = nil,
                 keyExposure: Double? = nil, fillGain: Double? = nil, keyEnabled: Bool? = nil, fillEnabled: Bool? = nil,
                 lights: [PhotoLight]? = nil) {
                self.enabled = enabled
                self.source = source
                self.keyColor = keyColor
                self.fillColor = fillColor
                self.fillFraction = fillFraction
                self.keyExposure = keyExposure
                self.fillGain = fillGain
                self.keyLightArea = keyLightArea
                self.groundDirection = groundDirection
                self.keyEnabled = keyEnabled
                self.fillEnabled = fillEnabled
                self.lights = lights
            }

            fileprivate var isValid: Bool {
                let range = 0.0...1.0
                return source.indices.allSatisfy { range.contains(source[$0]) } &&
                    PhotoLighting.validTint(keyColor) && PhotoLighting.validTint(fillColor) &&
                    PhotoLighting.validExposure(keyExposure ?? 1) && PhotoLighting.validExposure(fillGain ?? 1) &&
                    range.contains(fillFraction) && keyLightArea?.isValid != false &&
                    groundDirection.map { PhotoLighting.unitGroundDirection($0) != nil } != false &&
                    (lights ?? []).allSatisfy(\.isValid) && Set((lights ?? []).map(\.id)).count == (lights ?? []).count
            }
        }

        struct Receiver: Codable, Equatable, Sendable {
            let lower: SIMD2<Double>
            let upper: SIMD2<Double>
            let height: Double

            fileprivate var isValid: Bool {
                height.isFinite && lower.indices.allSatisfy { axis in
                    (0...1).contains(lower[axis]) && (0...1).contains(upper[axis]) && lower[axis] < upper[axis]
                }
            }
        }

        let resource: Resource
        let camera: Camera
        let referencePoint: SIMD2<Float>?
        let registeredScale: Float?
        let showsPreview: Bool
        let isPhotorealistic: Bool
        let lighting: Lighting?
        let receiver: Receiver?
        let depthEdits: PhotoDepthEdits?
        let referenceDepth: Float?
        let matchingRenderedProjection: Bool?
        /// BX-39 painted occlusion masks, one per object. Written only when painted; older apps ignore the key.
        let occlusionMasks: [PhotoOcclusionMask]?
        /// BX-39 「遮挡虚化」 strength. Absent means the automatic estimate (1×).
        let occlusionBlur: Float?

        init(resource: Resource, camera: Camera, referencePoint: SIMD2<Float>?, registeredScale: Float?,
             showsPreview: Bool, isPhotorealistic: Bool, lighting: Lighting? = nil, receiver: Receiver? = nil,
             depthEdits: PhotoDepthEdits? = nil, referenceDepth: Float? = nil, matchingRenderedProjection: Bool? = nil,
             occlusionMasks: [PhotoOcclusionMask]? = nil, occlusionBlur: Float? = nil) {
            self.occlusionMasks = occlusionMasks
            self.occlusionBlur = occlusionBlur
            self.resource = resource
            self.camera = camera
            self.referencePoint = referencePoint
            self.registeredScale = registeredScale
            self.showsPreview = showsPreview
            self.isPhotorealistic = isPhotorealistic
            self.lighting = lighting
            self.receiver = receiver
            self.matchingRenderedProjection = matchingRenderedProjection
            self.depthEdits = depthEdits
            self.referenceDepth = referenceDepth
        }

        fileprivate var isValid: Bool {
            guard resource.isValid, camera.isValid, lighting?.isValid != false, receiver?.isValid != false,
                  depthEdits?.isValid != false,
                  (lighting == nil && receiver == nil && depthEdits == nil && referenceDepth == nil) || resource.sha256 != nil,
                  (occlusionMasks ?? []).allSatisfy(\.isValid),
                  Set((occlusionMasks ?? []).map(\.objectID)).count == (occlusionMasks ?? []).count,
                  occlusionBlur.map({ $0.isFinite && PhotoOcclusionSettings.strengthRange.contains($0) }) != false
            else { return false }
            if let referencePoint {
                guard (0..<1).contains(referencePoint.x), (0..<1).contains(referencePoint.y) else { return false }
            }
            if let referenceDepth {
                guard referencePoint != nil, referenceDepth.isFinite, referenceDepth > 0 else { return false }
            }
            guard let registeredScale else { return true }
            return referencePoint != nil && registeredScale.isFinite && registeredScale > 0
        }
    }

    struct Avatar: Codable, Equatable, Sendable {
        struct Motion: Codable, Equatable, Sendable {
            let resource: Resource
            let time: Double
            // Written only when they differ from the defaults, so earlier files read as looping at 1×.
            // Whether the motion was playing is not saved: a project opens paused.
            private let loops: Bool?
            private let speed: Double?

            init(resource: Resource, time: Double, loops: Bool = true, speed: Double = 1) {
                self.resource = resource
                self.time = time
                self.loops = loops ? nil : false
                self.speed = speed == 1 ? nil : speed
            }

            var isLooping: Bool { loops ?? true }
            var playbackSpeed: Double { speed ?? 1 }

            fileprivate var isValid: Bool {
                resource.isVRMAReference && resource.sha256 != nil && time.isFinite && time >= 0 &&
                    speed.map(VRMPhotoStage.Motion.speedRange.contains) != false
            }
        }

        let id: UUID
        let resource: Resource
        /// The person's name as the user set it. Written only when it differs from the file's own name, so
        /// earlier files and unrenamed people keep their bytes; older apps ignore the key.
        let name: String?
        let position: SIMD3<Float>
        let rotationDegrees: SIMD3<Float>
        let angles: [String: SIMD3<Float>]
        let expressions: [String: Float]
        let lookTarget: SIMD3<Float>?
        let springCheckpoint: VRMSpringBone.Checkpoint?
        let motion: Motion?
        let followsPhotoCamera: Bool?
        let selectedPoseLimb: VRMLimbPose.Limb?
        let springPaused: Bool?
        let anchors: [VRMPosePlaybackSnapshot.Anchor]?
        let springForce: VRMLocalSpringForce?
        /// BX-46: the person's uniform scale of its VRM, written only when it is not 1, as an imported prop's `scale`.
        /// Older files open at the original size; older apps ignore the key. Every other field stays in person space.
        let scale: Float?

        init(id: UUID, resource: Resource, name: String? = nil, position: SIMD3<Float>, rotationDegrees: SIMD3<Float>,
             angles: [String: SIMD3<Float>], expressions: [String: Float], lookTarget: SIMD3<Float>?,
             springCheckpoint: VRMSpringBone.Checkpoint? = nil, motion: Motion? = nil, followsPhotoCamera: Bool? = nil,
             selectedPoseLimb: VRMLimbPose.Limb? = nil, springPaused: Bool? = nil,
             anchors: [VRMPosePlaybackSnapshot.Anchor]? = nil, springForce: VRMLocalSpringForce? = nil, scale: Float? = nil) {
            self.id = id
            self.resource = resource
            self.name = name
            self.position = position
            self.rotationDegrees = rotationDegrees
            self.angles = angles
            self.expressions = expressions
            self.lookTarget = lookTarget
            self.springCheckpoint = springCheckpoint
            self.motion = motion
            self.followsPhotoCamera = followsPhotoCamera
            self.selectedPoseLimb = selectedPoseLimb
            self.springPaused = springPaused
            self.anchors = anchors
            self.springForce = springForce
            self.scale = scale
        }

        fileprivate var isValid: Bool {
            resource.isVRMReference && position.allFinite && rotationDegrees.allFinite &&
            angles.values.allSatisfy(\.allFinite) && expressions.values.allSatisfy { (0...1).contains($0) } &&
            lookTarget?.allFinite != false && springCheckpoint?.isValid != false && motion?.isValid != false &&
            (anchors.map { Set($0.map(\.id)).count == $0.count && $0.allSatisfy(\.isValid) } ?? true) &&
            springForce?.isValid != false && scale.map(SceneObject.scaleRange.contains) != false &&
            ((springCheckpoint == nil && springPaused != true && anchors?.isEmpty != false && springForce == nil) ||
                resource.sha256 != nil)
        }
    }

    struct PhotoConfiguration: Codable, Equatable, Sendable {
        struct Material: Codable, Equatable, Sendable {
            let objectID: UUID
            let value: PhotoMembraneMaterial
        }

        /// Edited photoreal parameters, for any placed object. Older apps ignore this key.
        struct CustomMaterial: Codable, Equatable, Sendable {
            let objectID: UUID
            let parameters: PhotoMaterialParameters
        }

        let camera: Camera
        let showsPreview: Bool
        let isPhotorealistic: Bool
        let materials: [Material]
        var hdrEnabled: Bool? = nil
        var membraneShadows: Bool? = nil
        var studioLighting: Photography.Lighting? = nil
        var lens: CameraLensSettings? = nil
        var importedCameraAdjustment: PhotoCameraAdjustment? = nil
        var usesRecordedLensScale: Bool? = nil
        var manualPhotoFraming: Bool? = nil
        var editingPreviewQuality: PhotoPreviewQuality? = nil
        var editingPreviewSize: PhotoPreviewSize? = nil
        var studioFramingIsIndependent: Bool? = nil
        var savedStudioFocalLengthMM: Double? = nil
        var showsObjectEditor: Bool? = nil
        var customMaterials: [CustomMaterial]? = nil
        /// Older apps ignore this field and keep the original model appearance.
        var balloonMaterials: [Material]? = nil

        fileprivate func isValid(for kinds: [UUID: Object.Kind]) -> Bool {
            let ids = materials.map(\.objectID) + (customMaterials ?? []).map(\.objectID) + (balloonMaterials ?? []).map(\.objectID)
            return camera.isValid && studioLighting?.isValid != false && lens?.isValid != false &&
                savedStudioFocalLengthMM.map(WorkspaceCamera.isValidEquivalentFocalLength) != false &&
                importedCameraAdjustment?.isValid != false && Set(ids).count == ids.count &&
                materials.allSatisfy { !$0.value.isBalloonAppearance && kinds[$0.objectID]?.hasWalls == true } &&
                (balloonMaterials ?? []).allSatisfy { $0.value.isBalloonAppearance && kinds[$0.objectID]?.isBalloon == true } &&
                (customMaterials ?? []).allSatisfy { kinds[$0.objectID] != nil && $0.parameters.isValid }
        }
    }

    struct Checkpoint: Codable, Equatable, Sendable {
        struct Body: Codable, Equatable, Sendable {
            let objectID: UUID
            let velocity: SIMD3<Float>
            let angularVelocity: SIMD3<Float>?

            init(objectID: UUID, velocity: SIMD3<Float>, angularVelocity: SIMD3<Float>? = nil) {
                self.objectID = objectID
                self.velocity = velocity
                self.angularVelocity = angularVelocity
            }
        }

        struct Membrane: Codable, Equatable, Sendable {
            let objectID: UUID
            let state: ExperimentalMembrane.Checkpoint
        }

        struct ImportedMembrane: Codable, Equatable, Sendable {
            let objectID: UUID
            let state: ImportedLocalMembrane.Checkpoint
        }

        struct ImportedDoublePress: Codable, Equatable, Sendable {
            let objectID: UUID
            let state: ImportedDoublePressMembrane.Checkpoint
        }

        struct ImportedSurfaceForceState: Codable, Equatable, Sendable {
            let objectID: UUID
            let state: ImportedSurfaceForce.Checkpoint
        }

        struct ImportedSurfaceSculptState: Codable, Equatable, Sendable {
            let objectID: UUID
            let state: ImportedSurfaceSculpt.Checkpoint
        }

        struct Platform: Codable, Equatable, Sendable {
            let objectID: UUID
            let origin: SIMD3<Double>
            let rotation: SIMD4<Double>

            fileprivate var isValid: Bool {
                let squaredNorm = rotation.indices.reduce(0.0) { $0 + rotation[$1] * rotation[$1] }
                return origin.indices.allSatisfy { origin[$0].isFinite } && abs(squaredNorm - 1) < 1e-12
            }
        }

        /// An inflatable balloon's wall as shown when saved, dented or wrapped round props (BB-D52): its gas and its
        /// membrane nodes, membrane frame, metres, as little-endian 32-bit floats x, y, z. Reopened, the wall is shown as
        /// saved instead of undented through the props. Optional: older files have none, and older apps ignore the key.
        struct OpenWall: Codable, Equatable, Sendable {
            let objectID: UUID
            let air: Double
            let nodes: Data
            // V24 stores the live shell in place of the legacy wall projection.
            var dynamics: SceneShellState?

            init(objectID: UUID, dynamics: SceneShellState) {
                self.objectID = objectID
                air = dynamics.air
                nodes = Data()
                frozenFloor = nil
                self.dynamics = dynamics
            }

            // A photography-only balloon can be moved after leaving physics. Its saved floor
            // correction is in membrane coordinates, independent of its new scene placement.
            let frozenFloor: SIMD4<Double>?

            var drawingFloor: ShellDent.Floor? {
                guard let plane = frozenFloor else { return nil }
                return .init(normal: SIMD3(plane.x, plane.y, plane.z), height: plane.w)
            }

            init(objectID: UUID, air: Double, nodes: [SIMD3<Float>], frozenFloor: ShellDent.Floor? = nil) {
                self.objectID = objectID
                self.air = air
                self.frozenFloor = frozenFloor.map { SIMD4($0.normal, $0.height) }
                var data = Data(capacity: nodes.count * 12)
                for node in nodes {
                    for value in [node.x, node.y, node.z] {
                        withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
                    }
                }
                self.nodes = data
            }

            var points: [SIMD3<Float>] {
                let values = nodes.withUnsafeBytes { raw in
                    (0..<raw.count / 4).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4 * $0, as: UInt32.self))) }
                }
                return Swift.stride(from: 0, to: values.count - 2, by: 3).map { SIMD3(values[$0], values[$0 + 1], values[$0 + 2]) }
            }

            fileprivate var isValid: Bool {
                if let state = dynamics {
                    return nodes.isEmpty && frozenFloor == nil && air == state.air &&
                        !state.positions.isEmpty && state.valid(count: state.positions.count) &&
                        Set(state.inside).count == state.inside.count
                }
                if let floor = drawingFloor {
                    let n = floor.normal
                    let lengthSquared = n.x * n.x + n.y * n.y + n.z * n.z
                    guard floor.height.isFinite, abs(lengthSquared - 1) < 1e-5 else { return false }
                }
                return air.isFinite && air > 0 && !nodes.isEmpty && nodes.count % 12 == 0
                    && points.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
            }
        }

        fileprivate(set) var remainder: Float
        let bodies: [Body]
        let membranes: [Membrane]
        let platforms: [Platform]
        let photoConfiguration: PhotoConfiguration?
        let panelLayout: WorkspacePanelActions.Layout?
        let importedMembranes: [ImportedMembrane]?
        let importedMembraneProps: [UUID]?
        let importedDoublePresses: [ImportedDoublePress]?
        let importedSurfaceForces: [ImportedSurfaceForceState]?
        let importedSurfaceSculpts: [ImportedSurfaceSculptState]?
        let importedSurfaceAnchors: [ImportedSurfaceAnchor.Record]?
        let roundHeldPads: [RoundHeldPadState]?
        /// Local forces kept, not acting, while their balloon is free or its local membrane is off.
        /// Optional: older files have none, and older apps ignore the key.
        let parkedSurfaceForces: [ImportedSurfaceForceState]?
        struct OpenSurfaceForceState: Codable, Equatable, Sendable {
            let objectID: UUID
            let force: OpenBalloonSurfaceForce
        }
        let openSurfaceForces: [OpenSurfaceForceState]?
        let openWalls: [OpenWall]?

        init(remainder: Float, bodies: [Body], membranes: [Membrane], platforms: [Platform],
             photoConfiguration: PhotoConfiguration?, panelLayout: WorkspacePanelActions.Layout?,
             importedMembranes: [ImportedMembrane]? = nil, importedMembraneProps: [UUID]? = nil,
             importedDoublePresses: [ImportedDoublePress]? = nil,
             importedSurfaceForces: [ImportedSurfaceForceState]? = nil,
             importedSurfaceSculpts: [ImportedSurfaceSculptState]? = nil,
             importedSurfaceAnchors: [ImportedSurfaceAnchor.Record]? = nil,
             roundHeldPads: [RoundHeldPadState]? = nil,
             parkedSurfaceForces: [ImportedSurfaceForceState]? = nil, openWalls: [OpenWall]? = nil,
             openSurfaceForces: [OpenSurfaceForceState]? = nil) {
            self.remainder = remainder
            self.bodies = bodies
            self.membranes = membranes
            self.platforms = platforms
            self.photoConfiguration = photoConfiguration
            self.panelLayout = panelLayout
            self.importedMembranes = importedMembranes
            self.importedMembraneProps = importedMembraneProps
            self.importedDoublePresses = importedDoublePresses
            self.importedSurfaceForces = importedSurfaceForces
            self.importedSurfaceSculpts = importedSurfaceSculpts
            self.importedSurfaceAnchors = importedSurfaceAnchors
            self.roundHeldPads = roundHeldPads
            self.parkedSurfaceForces = parkedSurfaceForces
            self.openWalls = openWalls
            self.openSurfaceForces = openSurfaceForces
        }

        var requiredImportedPropIDs: Set<UUID> {
            var ids = Set(importedMembraneProps ?? [])
            for entry in importedDoublePresses ?? [] {
                ids.formUnion(entry.state.presses.map(\.toolID))
            }
            return ids
        }

        fileprivate func isValid(for objects: [Object]) -> Bool {
            guard anchorsMatchSources(in: objects), heldPadsMatchSources(in: objects) else { return false }
            let kinds = Dictionary(uniqueKeysWithValues: objects.map { ($0.id, $0.kind) })
            let airByID = Dictionary(uniqueKeysWithValues: objects.compactMap { object in
                object.inflation.map { (object.id, $0.air) }
            })
            for wall in openWalls ?? [] {
                guard let state = wall.dynamics else { continue }
                guard airByID[wall.objectID] == state.air,
                      state.inside.allSatisfy({ kinds[$0]?.isBalloon == false }) else { return false }
            }
            let freeBodies = Set(objects.filter { !$0.fixed }.map(\.id))
            let imported = importedMembranes ?? []
            let doublePresses = importedDoublePresses ?? []
            let toolBindings = Dictionary(grouping: doublePresses.flatMap { $0.state.presses.map(\.toolID) }, by: { $0 })
            let requiredProps = importedMembraneProps ?? []
            let surfaceForces = importedSurfaceForces ?? []
            let forceIDs = Set(surfaceForces.map(\.objectID))
            let parked = parkedSurfaceForces ?? []
            let parkedIDs = Set(parked.map(\.objectID))
            let sculpts = importedSurfaceSculpts ?? []
            let sculptIDs = Set(sculpts.map(\.objectID))
            let sources = Self.balloonSources(in: objects)
            let fixedBalloons = Set(objects.filter { $0.fixed && sources[$0.id] != nil }.map(\.id))
            let balloons = Set(sources.keys)
            // Only the Donut's own faces bound its sealed chamber and two-pad trial.
            let fixedDonuts = Set(objects.filter {
                $0.kind == .usdBalloon && $0.fixed &&
                    $0.resource?.sha256?.lowercased() == ImportedModel.donutCarrierSHA256
            }.map(\.id))
            let sealedOrTrial = Set(imported.filter { $0.state.chamber != nil }.map(\.objectID) + doublePresses.map(\.objectID))
            let verifiedFixedProps = Set(objects.filter {
                $0.kind == .usdProp && $0.fixed && $0.resource?.sha256 != nil
            }.map(\.id))
            let importedIDs = Set(imported.map(\.objectID) + doublePresses.map(\.objectID))
            let bodyIDs = bodies.map(\.objectID)
            let membraneIDs = membranes.map(\.objectID)
            let platformIDs = platforms.map(\.objectID)
            return (0..<(Float(1) / 120)).contains(remainder) &&
                bodyIDs.count == freeBodies.count && Set(bodyIDs) == freeBodies &&
                // Since V22 a free balloon may save the spin its force or anchors gave it.
                bodies.allSatisfy { body in
                    body.velocity.allFinite && (body.angularVelocity.map {
                        $0.allFinite && kinds[body.objectID] != nil
                    } ?? true)
                } &&
                Set(membraneIDs).count == membraneIDs.count && membranes.allSatisfy {
                    kinds[$0.objectID] == .balloon && $0.state.isValid
                } && (platforms.isEmpty || !membranes.isEmpty) && Set(platformIDs).count == platformIDs.count &&
                platforms.allSatisfy { kinds[$0.objectID] == .usdProp && $0.isValid } &&
                importedIDs.count == imported.count + doublePresses.count && importedIDs.isDisjoint(with: membraneIDs) &&
                imported.allSatisfy {
                    fixedBalloons.contains($0.objectID) && $0.state.isValid &&
                        ($0.state.chamber == nil || fixedDonuts.contains($0.objectID))
                } &&
                doublePresses.allSatisfy { entry in
                    guard fixedDonuts.contains(entry.objectID), entry.state.isValid, entry.state.containsPersistentTrial,
                          !entry.state.requiresAllSourceMeshes || !sculptIDs.contains(entry.objectID),
                          entry.state.presses.allSatisfy({
                              verifiedFixedProps.contains($0.toolID) &&
                                  (!entry.state.requiresAllSourceMeshes || toolBindings[$0.toolID]?.count == 1)
                          }) else { return false }
                    return true
                } &&
                parkedIDs.count == parked.count && parkedIDs.isDisjoint(with: forceIDs) && parked.allSatisfy { entry in
                    entry.state.isValid && entry.state.definition != nil && entry.state.motions.isEmpty &&
                        entry.state.lastFootprint == nil && Self.matches(entry.state.geometry, sources[entry.objectID])
                } &&
                // A balloon carries a force on its own shell, with or without the local press, fixed or
                // (since V22) free, but not during the Donut's sealed chamber or two-pad trial.
                forceIDs.count == surfaceForces.count && surfaceForces.allSatisfy { entry in
                    entry.state.isValid && balloons.contains(entry.objectID) &&
                        !sealedOrTrial.contains(entry.objectID) && Self.matches(entry.state.geometry, sources[entry.objectID])
                } &&
                // An authored shape is allowed to remain parked while its object is temporarily free.
                sculptIDs.count == sculpts.count && sculpts.allSatisfy {
                    $0.state.isValid && Self.matches($0.state.geometry, sources[$0.objectID])
                } &&
                (requiredProps.isEmpty || !imported.isEmpty || doublePresses.contains { $0.state.hasObliqueWall }) && Set(requiredProps).count == requiredProps.count &&
                requiredProps.allSatisfy { kinds[$0] == .usdProp } &&
                Set((openWalls ?? []).map(\.objectID)).count == (openWalls ?? []).count &&
                (openWalls ?? []).allSatisfy { kinds[$0.objectID] == .roundOpenBalloon && $0.isValid } &&
                Set((openSurfaceForces ?? []).map(\.objectID)).count == (openSurfaceForces ?? []).count &&
                (openSurfaceForces ?? []).allSatisfy { kinds[$0.objectID] == .roundOpenBalloon && $0.force.isValid } &&
                (photoConfiguration?.isValid(for: kinds) ?? true) &&
                (panelLayout?.isValid ?? true)
        }

        private func heldPadsMatchSources(in objects: [Object]) -> Bool {
            guard let held = roundHeldPads, !held.isEmpty else { return true }
            let records = Dictionary(uniqueKeysWithValues: objects.map { ($0.id,$0) })
            let anchors = Dictionary(grouping: importedSurfaceAnchors ?? [], by: \.objectID).mapValues { $0.map(\.state) }
            var balloonIDs: Set<UUID> = []
            // A held pad follows its balloon's one and only anchor.
            return held.allSatisfy { item in
                item.isValid && balloonIDs.insert(item.balloonID).inserted &&
                    anchors[item.balloonID] == [item.anchor] &&
                    records[item.balloonID]?.kind == .usdBalloon &&
                    records[item.balloonID]?.fixed == true &&
                    records[item.balloonID]?.resource?.sha256 == item.anchor.geometry.assetSHA256 &&
                    records[item.toolID]?.kind == .usdProp &&
                    records[item.toolID]?.resource?.sha256 == item.toolSHA256
            }
        }

        private func anchorsMatchSources(in objects: [Object]) -> Bool {
            guard let anchors = importedSurfaceAnchors, !anchors.isEmpty else { return true }
            let sources = Self.balloonSources(in: objects)
            // Several records may name one balloon since V22, one per anchor in list order.
            return anchors.allSatisfy {
                $0.state.isValid && Self.matches($0.state.geometry, sources[$0.objectID])
            }
        }

        /// Where a balloon's saved surface state comes from. An imported balloon is keyed by its source
        /// fingerprint. The bundled Heart has no file fingerprint here; binding checks its mesh identity.
        fileprivate enum BalloonSource: Equatable {
            case file(String)
            case builtin
        }

        fileprivate static func balloonSources(in objects: [Object]) -> [UUID: BalloonSource] {
            Dictionary(uniqueKeysWithValues: objects.compactMap { object -> (UUID, BalloonSource)? in
                switch object.kind {
                case .balloon: return (object.id, .builtin)
                case .usdBalloon: return object.resource?.sha256.map { (object.id, .file($0.lowercased())) }
                default: return nil
                }
            })
        }

        fileprivate static func matches(_ geometry: ImportedSurfaceForce.GeometryIdentity, _ source: BalloonSource?) -> Bool {
            switch source {
            case .file(let digest): geometry.assetSHA256 == digest
            case .builtin: true
            case nil: false
            }
        }
    }

    struct Resource: Codable, Equatable, Sendable {
        let filename: String
        private let bookmark: Data
        let requiresSecurityScope: Bool
        let sha256: String?

        fileprivate var isValid: Bool {
            let validDigest = sha256.map { digest in
                digest.utf8.count == 64 && digest.utf8.allSatisfy {
                    (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0)
                }
            } ?? true
            return !filename.isEmpty && filename == (filename as NSString).lastPathComponent && !bookmark.isEmpty && validDigest
        }

        fileprivate var isStaticModelReference: Bool {
            isValid && ImportedModel.acceptsFilename(filename)
        }

        fileprivate var isVRMReference: Bool {
            isValid && VRMAvatar.acceptsFilename(filename)
        }

        fileprivate var isVRMAReference: Bool {
            isValid && (filename as NSString).pathExtension.lowercased() == "vrma"
        }

        static func capture(_ url: URL, sha256: String? = nil) throws -> Self {
            guard url.isFileURL else { throw DocumentError.fileURLRequired }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let options: URL.BookmarkCreationOptions = scoped
                ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
                : [.minimalBookmark]
            return Self(filename: url.lastPathComponent, bookmark: try url.bookmarkData(options: options),
                        requiresSecurityScope: scoped, sha256: sha256)
        }

        func recordingFingerprint(_ digest: String?) -> Self {
            guard sha256 == nil, let digest else { return self }
            return Self(filename: filename, bookmark: bookmark, requiresSecurityScope: requiresSecurityScope, sha256: digest)
        }

        var bookmarkedFileURL: URL? {
            guard let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path,
                  path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path)
        }

        /// An import must hold the scope for its read when the bookmark requires it.
        func resolve() throws -> URL {
            var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting, .withoutImplicitStartAccessing]
            if requiresSecurityScope { options.insert(.withSecurityScope) }
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &stale)
            guard url.isFileURL else { throw DocumentError.fileURLRequired }
            return url
        }

        /// The caller must hold any required security scope until hashing finishes.
        static func fingerprint(of url: URL) async throws -> String {
            guard url.isFileURL else { throw DocumentError.fileURLRequired }
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }

                var digest = SHA256()
                while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
                    try Task.checkCancellation()
                    digest.update(data: data)
                }
                return digest.finalize().map { String(format: "%02x", $0) }.joined()
            }
            return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        }
    }

    enum DocumentError: LocalizedError {
        case fileURLRequired
        case wrongFormat
        case unsupportedVersion(Int)
        case invalidContents
        case scopeUnavailable
        case identityMismatch
        case identityUnverified
        case identityUnavailable

        var errorDescription: String? {
            switch self {
            case .fileURLRequired: "请选择本地文件。"
            case .wrongFormat: "此文件不是BalloonBox场景。"
            case .unsupportedVersion(let version): "当前应用无法打开版本\(version)的场景。"
            case .invalidContents: "场景文件包含无效的对象、配置或物理状态。"
            case .scopeUnavailable: "无法取得此资产的读取权限。"
            case .identityMismatch: "所选文件与原资源的内容指纹不同。请选择原资源或它的逐字节副本。"
            case .identityUnverified: "这个场景的原资源缺少内容指纹。请明确确认后重新关联。"
            case .identityUnavailable: "无法读取所选文件的内容以核对身份。"
            }
        }
    }

    let format: String
    let version: Int
    let objects: [Object]
    let selectedID: UUID?
    let isPaused: Bool
    let camera: Camera
    let photography: Photography?
    let avatars: [Avatar]
    let activeAvatarID: UUID?
    private(set) var checkpoint: Checkpoint?
    let cameraViews: [CameraView]?
    let selectedCameraViewID: String?
    var avatar: Avatar? { avatars.count == 1 ? avatars.first : nil }

    /// A partial physics time step can elapse while the saved scene itself stays still.
    func hasSameSavedContents(as saved: Self) -> Bool {
        var normalized = self
        normalized.checkpoint?.remainder = saved.checkpoint?.remainder ?? 0
        return normalized == saved
    }

    private enum CodingKeys: String, CodingKey {
        case format, version, objects, selectedID, isPaused, camera, photography, avatar, avatars, activeAvatarID
        case checkpoint, cameraViews, selectedCameraViewID, workspaceObservationPivot
    }

    private static func version(for checkpoint: Checkpoint?) -> Int {
        guard let checkpoint else { return layoutVersion }
        if hasObliqueWall(checkpoint) { return combinedCheckpointVersion }
        if hasPairedWall(checkpoint) { return pairedWallCheckpointVersion }
        let authoring = surfaceAuthoringVersion(for: checkpoint)
        if let presses = checkpoint.importedDoublePresses,
           presses.contains(where: { $0.state.jointSealed != nil }) {
            return authoring == nil ? jointSealedSupportVersion : jointSealedWithSurfaceAuthoringVersion
        }
        if let authoring { return authoring }
        if let presses = checkpoint.importedDoublePresses, !presses.isEmpty {
            return presses.contains { $0.state.jointOpen != nil } ? jointOpenSupportVersion : sealedDoublePressVersion
        }
        let membranes = checkpoint.importedMembranes ?? []
        if membranes.contains(where: { $0.state.chamber != nil }) { return sealedAirChamberVersion }
        return membranes.isEmpty ? projectVersion : importedMembraneVersion
    }

    private static func surfaceAuthoringVersion(for checkpoint: Checkpoint) -> Int? {
        if checkpoint.importedSurfaceForces?.contains(where: { $0.state.definition?.load.usesRoundPeakMetres == true }) == true {
            return roundPeakForceVersion
        }
        if checkpoint.importedSurfaceForces?.contains(where: { $0.state.geometry.isRoundNormalAsset }) == true {
            return roundPairedForceVersion
        }
        if checkpoint.importedSurfaceSculpts?.contains(where: { $0.state.geometry.isBuiltinHeartAsset }) == true {
            return builtinHeartSculptVersion
        }
        if checkpoint.importedSurfaceSculpts?.isEmpty == false { return importedSurfaceSculptVersion }
        if checkpoint.importedSurfaceForces?.isEmpty == false { return importedSurfaceForceVersion }
        return nil
    }

    init(objects: [Object], selectedID: UUID?, isPaused: Bool, camera: Camera,
         photography: Photography? = nil, avatar: Avatar? = nil, checkpoint: Checkpoint? = nil,
         cameraViews: [CameraView]? = nil, selectedCameraViewID: String? = nil) {
        self.init(objects: objects, selectedID: selectedID, isPaused: isPaused, camera: camera, photography: photography,
                  avatars: avatar.map { [$0] } ?? [], activeAvatarID: nil, checkpoint: checkpoint,
                  cameraViews: cameraViews, selectedCameraViewID: selectedCameraViewID)
    }

    init(objects: [Object], selectedID: UUID?, isPaused: Bool, camera: Camera,
         photography: Photography? = nil, avatars: [Avatar], activeAvatarID: UUID?, checkpoint: Checkpoint? = nil,
         cameraViews: [CameraView]? = nil, selectedCameraViewID: String? = nil) {
        format = Self.identifier
        version = Self.requiredVersion(objects: objects, photography: photography, avatars: avatars, checkpoint: checkpoint)
        self.objects = objects
        self.selectedID = selectedID
        self.isPaused = isPaused
        self.camera = camera
        self.photography = photography
        self.avatars = avatars
        self.activeAvatarID = avatars.count > 1 ? activeAvatarID : nil
        self.checkpoint = checkpoint
        self.cameraViews = cameraViews.flatMap { $0.isEmpty ? nil : $0 }
        self.selectedCameraViewID = selectedCameraViewID
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let identifier = try values.decodeIfPresent(String.self, forKey: .format),
              identifier == Self.identifier else { throw DocumentError.wrongFormat }
        format = identifier
        version = try values.decode(Int.self, forKey: .version)
        guard (Self.layoutVersion...Self.jointSealedSupportVersion).contains(version) ||
                version == Self.importedSurfaceForceVersion || version == Self.importedSurfaceSculptVersion ||
                version == Self.builtinHeartSculptVersion || version == Self.roundPairedForceVersion ||
                version == Self.roundPeakForceVersion || version == Self.jointSealedWithSurfaceAuthoringVersion ||
                version == Self.multipleAvatarsVersion || version == Self.avatarSpringPauseVersion ||
                version == Self.avatarSurfaceAnchorsVersion || version == Self.combinedCheckpointVersion ||
                version == Self.genericBalloonSurfaceVersion || version == Self.freeBalloonDynamicsVersion ||
                version == Self.openSurfaceForceVersion || version == Self.legacyDynamicsVersion ||
                version == Self.dynamicsVersion else {
            throw DocumentError.unsupportedVersion(version)
        }
        objects = try values.decode([Object].self, forKey: .objects)
        selectedID = try values.decodeIfPresent(UUID.self, forKey: .selectedID)
        isPaused = try values.decode(Bool.self, forKey: .isPaused)
        let savedCamera = try values.decode(Camera.self, forKey: .camera)
        // An older camera-view build put the workspace pivot at the document root.
        if savedCamera.observationPivot == nil,
           let oldPivot = try values.decodeIfPresent(SIMD3<Float>.self, forKey: .workspaceObservationPivot) {
            var value = savedCamera.value
            value.observationPivot = oldPivot
            camera = Camera(value, includeObservationPivot: true)
        } else {
            camera = savedCamera
        }
        photography = try values.decodeIfPresent(Photography.self, forKey: .photography)
        if try values.decodeIfPresent(ObliquePayloadPresence.self, forKey: .checkpoint)?
            .importedDoublePresses?.contains(where: { $0.state.hasOblique }) == true {
            throw DocumentError.unsupportedVersion(version)
        }
        checkpoint = try values.decodeIfPresent(Checkpoint.self, forKey: .checkpoint)
        if Self.usesAvatarArray(version: version, checkpoint: checkpoint) {
            guard !values.contains(.avatar) else { throw DocumentError.invalidContents }
            avatars = try values.decode([Avatar].self, forKey: .avatars)
            activeAvatarID = try values.decodeIfPresent(UUID.self, forKey: .activeAvatarID)
        } else {
            guard !values.contains(.avatars), !values.contains(.activeAvatarID) else { throw DocumentError.invalidContents }
            let legacyAvatar = try values.decodeIfPresent(Avatar.self, forKey: .avatar)
            avatars = legacyAvatar.map { [$0] } ?? []
            activeAvatarID = nil
        }
        cameraViews = try values.decodeIfPresent([CameraView].self, forKey: .cameraViews).flatMap { $0.isEmpty ? nil : $0 }
        selectedCameraViewID = try values.decodeIfPresent(String.self, forKey: .selectedCameraViewID)
        try validate()
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(format, forKey: .format)
        try values.encode(version, forKey: .version)
        try values.encode(objects, forKey: .objects)
        try values.encodeIfPresent(selectedID, forKey: .selectedID)
        try values.encode(isPaused, forKey: .isPaused)
        try values.encode(camera, forKey: .camera)
        try values.encodeIfPresent(photography, forKey: .photography)
        if Self.usesAvatarArray(version: version, checkpoint: checkpoint) {
            try values.encode(avatars, forKey: .avatars)
            try values.encodeIfPresent(activeAvatarID, forKey: .activeAvatarID)
        } else {
            try values.encodeIfPresent(avatar, forKey: .avatar)
        }
        try values.encodeIfPresent(checkpoint, forKey: .checkpoint)
        try values.encodeIfPresent(cameraViews, forKey: .cameraViews)
        try values.encodeIfPresent(selectedCameraViewID, forKey: .selectedCameraViewID)
    }

    static func read(from url: URL) throws -> Self {
        try SceneProjectFile.read(from: url).document
    }

    func write(to url: URL) throws {
        guard url.isFileURL else { throw DocumentError.fileURLRequired }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try encodedJSON().write(to: url, options: .atomic)
    }

    func encodedJSON() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    private static func hasPairedWall(_ checkpoint: Checkpoint?) -> Bool {
        checkpoint?.importedDoublePresses?.contains(where: { $0.state.pairedWall != nil }) == true
    }

    private static func hasObliqueWall(_ checkpoint: Checkpoint?) -> Bool {
        checkpoint?.importedDoublePresses?.contains(where: { $0.state.hasObliqueWall }) == true
    }

    private static func usesAvatarArray(version: Int, checkpoint: Checkpoint?) -> Bool {
        // The legacy physics writers shared version numbers, but used the
        // single-avatar wire layout. Their actual wall payload disambiguates it.
        if version == pairedWallCheckpointVersion && hasPairedWall(checkpoint) { return false }
        if version == legacyBalloonAnchorsVersion, checkpoint?.importedSurfaceAnchors?.isEmpty == false,
           !hasObliqueWall(checkpoint) { return false }
        if version == legacyObliqueWallCheckpointVersion && hasObliqueWall(checkpoint) { return false }
        return version >= multipleAvatarsVersion
    }

    private static func actorVersion(for avatars: [Avatar]) -> Int? {
        if avatars.contains(where: { $0.springForce != nil }) { return combinedCheckpointVersion }
        if avatars.contains(where: { $0.anchors?.isEmpty == false }) { return avatarSurfaceAnchorsVersion }
        if avatars.contains(where: { $0.springPaused == true }) { return avatarSpringPauseVersion }
        return avatars.count > 1 ? multipleAvatarsVersion : nil
    }

    /// Surface states an earlier reader rejected: the local press, force or anchor on a balloon other
    /// than the Donut and Round prototypes, a sculpt on any other shell, a Donut force without its
    /// local press, or an anchor with its own support radius.
    private static func usesGenericBalloonSurface(objects: [Object], checkpoint: Checkpoint?) -> Bool {
        guard let checkpoint else { return false }
        let donut = ImportedModel.donutCarrierSHA256
        let donutIDs = Set(objects.filter {
            $0.kind == .usdBalloon && $0.resource?.sha256?.lowercased() == donut
        }.map(\.id))
        let openPress = Set((checkpoint.importedMembranes ?? []).filter { $0.state.chamber == nil }.map(\.objectID))
        func isPrototypeForce(_ entry: Checkpoint.ImportedSurfaceForceState, parked: Bool) -> Bool {
            let geometry = entry.state.geometry
            return geometry.isRoundNormalAsset ||
                (geometry.assetSHA256 == donut && (parked || openPress.contains(entry.objectID)))
        }
        return (checkpoint.importedMembranes ?? []).contains { !donutIDs.contains($0.objectID) } ||
            (checkpoint.importedSurfaceForces ?? []).contains { !isPrototypeForce($0, parked: false) } ||
            (checkpoint.parkedSurfaceForces ?? []).contains { !isPrototypeForce($0, parked: true) } ||
            (checkpoint.importedSurfaceSculpts ?? []).contains { !$0.state.geometry.isLegacyAsset } ||
            (checkpoint.importedSurfaceAnchors ?? []).contains { record in
                let geometry = record.state.geometry
                return record.state.radiusMetres != nil || !(geometry.assetSHA256 == donut || geometry.isRoundNormalAsset)
            }
    }

    /// Free-balloon dynamics an earlier reader rejected: a sustained force on a free balloon, a saved
    /// balloon spin, or more than one anchor on a balloon.
    private static func usesFreeBalloonDynamics(objects: [Object], checkpoint: Checkpoint?) -> Bool {
        guard let checkpoint else { return false }
        let freeIDs = Set(objects.filter { !$0.fixed }.map(\.id))
        let balloonIDs = Set(objects.filter(\.kind.isBalloon).map(\.id))
        let anchorIDs = (checkpoint.importedSurfaceAnchors ?? []).map(\.objectID)
        return (checkpoint.importedSurfaceForces ?? []).contains { freeIDs.contains($0.objectID) } ||
            checkpoint.bodies.contains { $0.angularVelocity != nil && balloonIDs.contains($0.objectID) } ||
            Set(anchorIDs).count != anchorIDs.count
    }

    private static func requiredVersion(objects: [Object], photography: Photography?, avatars: [Avatar],
                                        checkpoint: Checkpoint?) -> Int {
        if checkpoint?.openWalls?.contains(where: { $0.dynamics != nil }) == true { return dynamicsVersion }
        if checkpoint?.openSurfaceForces?.isEmpty == false { return openSurfaceForceVersion }
        if usesFreeBalloonDynamics(objects: objects, checkpoint: checkpoint) { return freeBalloonDynamicsVersion }
        if usesGenericBalloonSurface(objects: objects, checkpoint: checkpoint) { return genericBalloonSurfaceVersion }
        let actor = actorVersion(for: avatars)
        if hasObliqueWall(checkpoint) || (hasPairedWall(checkpoint) && actor != nil) ||
            checkpoint?.importedSurfaceAnchors?.isEmpty == false || checkpoint?.roundHeldPads?.isEmpty == false {
            return combinedCheckpointVersion
        }
        if let actor { return actor }
        let checkpointVersion = version(for: checkpoint)
        if checkpointVersion >= sealedDoublePressVersion { return checkpointVersion }
        if objects.contains(where: { !$0.kind.isBalloon && !$0.fixed }) ||
            checkpoint?.bodies.contains(where: { $0.angularVelocity != nil }) == true { return dynamicPropVersion }
        if photography?.referenceDepth != nil { return correctedReferenceVersion }
        if photography?.depthEdits != nil { return photoDepthVersion }
        return checkpointVersion
    }

    private var validVersion: Bool {
        let required = Self.requiredVersion(objects: objects, photography: photography, avatars: avatars, checkpoint: checkpoint)
        if version == required { return true }
        if version == Self.legacyBalloonAnchorsVersion, checkpoint?.importedSurfaceAnchors?.isEmpty == false,
           !Self.hasPairedWall(checkpoint), !Self.hasObliqueWall(checkpoint), Self.actorVersion(for: avatars) == nil {
            return required == Self.combinedCheckpointVersion
        }
        if version == Self.legacyObliqueWallCheckpointVersion, Self.hasObliqueWall(checkpoint),
           Self.actorVersion(for: avatars) == nil {
            return required == Self.combinedCheckpointVersion
        }
        // The standalone depth editor already wrote version 4 without sealed gas state.
        return version == Self.sealedAirChamberVersion && required == Self.photoDepthVersion &&
            Self.version(for: checkpoint) < Self.sealedAirChamberVersion
    }

    func validate() throws {
        var ids: Set<UUID> = []
        var viewIDs: Set<String> = []
        var viewNames: Set<String> = []
        guard camera.isValid, photography?.isValid ?? true,
              cameraViews?.allSatisfy({ view in
                  view.isValid && viewIDs.insert(view.id).inserted && viewNames.insert(view.name).inserted
              }) ?? true,
              objects.allSatisfy({ $0.isValid && ids.insert($0.id).inserted }) else {
            throw DocumentError.invalidContents
        }
        if let selectedCameraViewID, cameraViews?.first(where: { $0.id == selectedCameraViewID })?.value != camera.value {
            throw DocumentError.invalidContents
        }
        guard avatars.allSatisfy({ $0.isValid && ids.insert($0.id).inserted }),
              activeAvatarID.map({ id in avatars.contains { $0.id == id } }) ?? true,
              selectedID.map({ ids.contains($0) }) ?? true,
              validVersion,
              checkpoint?.isValid(for: objects) ?? true else {
            throw DocumentError.invalidContents
        }
    }
}

private extension SIMD3 where Scalar == Float {
    var allFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}
