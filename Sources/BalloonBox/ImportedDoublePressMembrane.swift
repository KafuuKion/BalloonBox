import Foundation
import simd

/// Two independent local presses and, when sealed, one shared numerical chamber.
struct ImportedDoublePressMembrane {
    struct ToolContact {
        struct Pose: Codable, Equatable, Sendable {
            let origin: SIMD3<Double>
            let orientation: SIMD4<Double>

            var rotation: simd_quatd { simd_quatd(vector: orientation) }

            var isValid: Bool {
                origin.indices.allSatisfy { origin[$0].isFinite } &&
                    abs(simd_length_squared(orientation) - 1) <= 64 * Double.ulpOfOne
            }
        }

        struct Geometry {
            let mesh: ImportedRigidContact
            let origin: SIMD3<Double>
            let orientation: simd_quatd
        }

        let witness: ImportedRigidContact.SurfaceContact
        let supportRadius: Double
        let geometry: Geometry?
        let lastSolvedPose: Pose?

        init(witness: ImportedRigidContact.SurfaceContact, supportRadius: Double, geometry: Geometry? = nil,
             lastSolvedPose: Pose? = nil) {
            self.witness = witness
            self.supportRadius = supportRadius
            self.geometry = geometry
            self.lastSolvedPose = geometry.map { Pose(origin: $0.origin, orientation: $0.orientation.vector) } ?? lastSolvedPose
        }
    }

    struct Checkpoint: Codable, Equatable, Sendable {
        struct Press: Codable, Equatable, Sendable {
            let toolID: UUID
            let checkpoint: ImportedLocalMembrane.Checkpoint
        }

        struct JointOpen: Codable, Equatable, Sendable {
            struct Correction: Codable, Equatable, Sendable {
                let vertex: Int
                let position: SIMD3<Float>

                var isValid: Bool {
                    vertex >= 0 && position.indices.allSatisfy { position[$0].isFinite }
                }
            }

            struct Witness: Codable, Equatable, Sendable {
                let toolID: UUID
                let normal: SIMD3<Double>
                let depth: Double
                let point: SIMD3<Double>
                let restPoint: SIMD3<Double>
                let vertexIndices: SIMD3<Int>
                let usesDeformedTriangle: Bool
                let supportPoint: SIMD3<Double>
                let supportAxis: SIMD3<Double>
                let supportRadius: Double
                let finite: Bool
                // The visible tool can have been edited since the membrane last solved.
                let lastSolvedPose: ToolContact.Pose?

                fileprivate init(toolID: UUID, contact: ToolContact, finite: Bool, savesSolvedPose: Bool) {
                    let witness = contact.witness
                    self.toolID = toolID
                    normal = witness.contact.normal
                    depth = witness.contact.depth
                    point = witness.contact.point
                    restPoint = witness.restPoint
                    vertexIndices = witness.vertexIndices
                    usesDeformedTriangle = witness.usesDeformedTriangle
                    supportPoint = witness.supportPoint
                    supportAxis = witness.supportAxis
                    supportRadius = contact.supportRadius
                    self.finite = finite
                    lastSolvedPose = savesSolvedPose ? contact.lastSolvedPose : nil
                }

                var isValid: Bool {
                    lastSolvedPose?.isValid != false &&
                        depth.isFinite && depth >= 0 && (!finite || depth == 0) &&
                        Float(supportRadius).isFinite && supportRadius > 0 &&
                        vertexIndices.indices.allSatisfy { vertexIndices[$0] >= 0 } &&
                        [normal, point, restPoint, supportPoint, supportAxis].allSatisfy { value in
                            value.indices.allSatisfy { Float(value[$0]).isFinite }
                        } && simd_length_squared(normal) > 0 && simd_length_squared(supportAxis) > 0
                }

                fileprivate var contact: ToolContact {
                    let witness = ImportedRigidContact.SurfaceContact(
                        contact: .init(normal: normal, depth: depth, point: point),
                        restPoint: restPoint, vertexIndices: vertexIndices, usesDeformedTriangle: usesDeformedTriangle,
                        supportPoint: supportPoint, supportAxis: supportAxis)
                    return ToolContact(witness: witness, supportRadius: supportRadius, lastSolvedPose: lastSolvedPose)
                }
            }

            // Record only vertices touched by the last finite-face solve.
            // Their exact stored coordinates survive a later paused pad edit.
            let corrections: [Correction]
            let rotatingCorrections: [Int]?
            let witnesses: [Witness]
            let usedFiniteSnapshot: Bool
            let stepRejected: Bool

            fileprivate func isValid(for declaredTools: Set<UUID>) -> Bool {
                let ids = Set(corrections.map(\.vertex))
                let carried = rotatingCorrections ?? []
                return Set(carried).count == carried.count && carried.allSatisfy(ids.contains) &&
                    corrections.allSatisfy(\.isValid) &&
                    Set(corrections.map(\.vertex)).count == corrections.count &&
                    witnesses.allSatisfy { $0.isValid && declaredTools.contains($0.toolID) } &&
                    Set(witnesses.map(\.toolID)).count == witnesses.count &&
                    (usedFiniteSnapshot || (corrections.isEmpty && !witnesses.contains { $0.finite }))
            }
        }

        let presses: [Press]
        let chamber: ImportedLocalMembrane.ChamberCheckpoint?
        let jointOpen: JointOpen?
        let jointSealed: JointOpen?
        let pairedWall: PairedWallExperiment.Checkpoint?
        #if BALLOONBOX_PAIRED_WALL_QA
        let obliqueWall: ObliqueCheckpoint?

        init(obliqueWall: ObliqueCheckpoint) {
            presses = obliqueWall.toolIDs.map { Press(toolID: $0, checkpoint: .rest) }
            chamber = nil
            jointOpen = nil
            jointSealed = nil
            pairedWall = nil
            self.obliqueWall = obliqueWall
        }
        #endif

        var hasObliqueWall: Bool {
            #if BALLOONBOX_PAIRED_WALL_QA
            obliqueWall != nil
            #else
            false
            #endif
        }

        /// A complete binding is needed before either tool-bound checkpoint can run.
        var requiresAllSourceMeshes: Bool { pairedWall != nil || hasObliqueWall }

        var containsPersistentTrial: Bool { chamber != nil || jointOpen != nil || requiresAllSourceMeshes }

        init(presses: [Press], chamber: ImportedLocalMembrane.ChamberCheckpoint?, jointOpen: JointOpen? = nil,
             jointSealed: JointOpen? = nil, pairedWall: PairedWallExperiment.Checkpoint? = nil) {
            self.presses = presses
            self.chamber = chamber
            self.jointOpen = jointOpen
            self.jointSealed = jointSealed
            self.pairedWall = pairedWall
            #if BALLOONBOX_PAIRED_WALL_QA
            obliqueWall = nil
            #endif
        }

        var isValid: Bool {
            #if BALLOONBOX_PAIRED_WALL_QA
            if let obliqueWall {
                return obliqueWall.isValid && presses.map(\.toolID) == obliqueWall.toolIDs &&
                    presses.allSatisfy { $0.checkpoint == .rest } && chamber == nil &&
                    jointOpen == nil && jointSealed == nil && pairedWall == nil
            }
            #endif
            let tools = Set(presses.map(\.toolID))
            return presses.count == 2 && tools.count == presses.count &&
                presses.allSatisfy { $0.checkpoint.isValid && $0.checkpoint.chamber == nil } &&
                chamber?.isValid != false &&
                (jointOpen.map { chamber == nil && $0.isValid(for: tools) } ?? true) &&
                (jointSealed.map { chamber != nil && $0.isValid(for: tools) } ?? true) &&
                (pairedWall.map { state in
                    state.isValid && chamber == nil && jointOpen == nil && jointSealed == nil &&
                        presses.allSatisfy { $0.checkpoint == .rest }
                } ?? true)
        }
    }

    private struct SealedChamber {
        let geometry: DonutAirChamber
        let parameters: ImportedLocalMembrane.ChamberCheckpoint
        let volumeFunction: SIMD2<Double>
    }

    private struct SurfaceSnapshot {
        let surface: ImportedMembraneSurface?
        let collisionPositions: [Int: SIMD3<Float>]
        let sharedOpenSupportVertexCount: Int
    }

    let toolIDs: [UUID]
    private let jointOpenSupport: Bool
    private let mesh: PhotoMesh
    private let index: ImportedRigidContact
    private var predictorPositions: [Int: SIMD3<Float>] = [:]
    private var usedFiniteSnapshot = false
    // Store the finite corrections before applying the shared chamber field.
    private var finiteCorrectionPositions: [Int: SIMD3<Float>] = [:]
    private var rotatingCorrectionIDs: Set<Int> = []
    var finiteCorrectedVertexIDs: Set<Int> { Set(finiteCorrectionPositions.keys) }
    private(set) var finiteFaceContacts: [UUID: ImportedRigidContact.SurfaceContact] = [:]
    private var pairedWall: PairedWallExperiment?
    #if BALLOONBOX_PAIRED_WALL_QA
    private var obliqueWall: ObliquePairedWallRuntime?
    var obliqueHistory: ObliquePairedWallRuntime.History? { obliqueWall?.history(issue: pairedWallIssue) }
    var obliqueWitnesses: [ObliquePairedWallConstraint.Witness?]? { obliqueWall?.step?.witness }
    var obliqueSharedExteriorWitness: ObliquePairedWallConstraint.Witness? { obliqueWall?.step?.sharedExteriorWitness }
    var obliqueClearance: Double? { obliqueWall?.step?.positiveFilmGapM }
    var usesObliqueWallExperiment: Bool { obliqueWall != nil }
    #else
    var usesObliqueWallExperiment: Bool { false }
    #endif
    private(set) var pairedWallIssue: PairedWallExperiment.Rejection?
    var usesPairedWallExperiment: Bool { pairedWall != nil }
    var pairedWallClearance: Double? { pairedWall?.clearance }
    private var sealedChamber: SealedChamber?
    private(set) var usesJointSealedSupport = false
    var usesOpenPadSupport: Bool { jointOpenSupport && sealedChamber == nil }
    private(set) var presses: [UUID: ImportedLocalMembrane]
    private(set) var contacts: [UUID: ToolContact] = [:]
    private(set) var surface: ImportedMembraneSurface?
    private(set) var collisionPositions: [Int: SIMD3<Float>] = [:]
    private(set) var hasOverlappingEdits = false
    private(set) var chamberStepRejected = false
    private(set) var sharedOpenSupportVertexCount = 0

    var checkpoint: Checkpoint {
        if let pairedWall {
            return Checkpoint(presses: toolIDs.compactMap { id in
                presses[id].map { .init(toolID: id, checkpoint: $0.checkpoint) }
            }, chamber: nil, pairedWall: pairedWall.checkpoint(issue: pairedWallIssue))
        }
        let states = toolIDs.compactMap { id in
            presses[id].map { Checkpoint.Press(toolID: id, checkpoint: $0.checkpoint) }
        }
        let support: Checkpoint.JointOpen?
        if usesOpenPadSupport || usesJointSealedSupport {
            let corrections = finiteCorrectionPositions.sorted { $0.key < $1.key }.map {
                Checkpoint.JointOpen.Correction(vertex: $0.key, position: $0.value)
            }
            let witnesses = toolIDs.compactMap { id in
                contacts[id].map {
                    Checkpoint.JointOpen.Witness(toolID: id, contact: $0, finite: finiteFaceContacts[id] != nil,
                                                 savesSolvedPose: usesJointSealedSupport)
                }
            }
            support = .init(corrections: corrections,
                            rotatingCorrections: rotatingCorrectionIDs.isEmpty ? nil : rotatingCorrectionIDs.sorted(),
                            witnesses: witnesses, usedFiniteSnapshot: usedFiniteSnapshot,
                            stepRejected: usesJointSealedSupport ? chamberStepRejected : hasOverlappingEdits)
        } else {
            support = nil
        }
        return Checkpoint(presses: states, chamber: sealedChamber?.parameters,
                          jointOpen: usesOpenPadSupport ? support : nil,
                          jointSealed: usesJointSealedSupport ? support : nil)
    }

    var airState: ImportedLocalMembrane.AirState? {
        guard let sealedChamber else { return nil }
        return ImportedLocalMembrane.airState(in: sealedChamber.geometry, function: sealedChamber.volumeFunction,
                                             parameters: sealedChamber.parameters)
    }

    init(toolIDs: [UUID], mesh: PhotoMesh, index: ImportedRigidContact, jointOpenSupport: Bool = false) {
        self.toolIDs = toolIDs
        self.jointOpenSupport = jointOpenSupport
        self.mesh = mesh
        self.index = index
        presses = Dictionary(uniqueKeysWithValues: toolIDs.map {
            ($0, ImportedLocalMembrane(mesh: mesh, indexedBy: index))
        })
    }

    init?(mesh: PhotoMesh, index: ImportedRigidContact, checkpoint: Checkpoint, chamber: DonutAirChamber? = nil) {
        guard checkpoint.isValid, !checkpoint.requiresAllSourceMeshes else { return nil }
        self.init(toolIDs: checkpoint.presses.map(\.toolID), mesh: mesh, index: index,
                  jointOpenSupport: checkpoint.jointOpen != nil || checkpoint.jointSealed != nil)
        usesJointSealedSupport = checkpoint.jointSealed != nil
        for press in checkpoint.presses {
            let restored = ImportedLocalMembrane(mesh: mesh, indexedBy: index, checkpoint: press.checkpoint)
            guard restored.isBoundToMesh else { return nil }
            presses[press.toolID] = restored
        }
        if let parameters = checkpoint.chamber, !usesJointSealedSupport {
            guard let chamber, let restored = makeChamber(chamber, parameters: parameters) else { return nil }
            sealedChamber = restored
        }
        guard let predictor = makeSurface(presses: presses, chamber: sealedChamber) else { return nil }
        if let saved = checkpoint.jointOpen ?? checkpoint.jointSealed {
            guard saved.corrections.allSatisfy({ mesh.positions.indices.contains($0.vertex) }),
                  saved.witnesses.allSatisfy({ witness in
                      witness.vertexIndices.indices.allSatisfy { mesh.positions.indices.contains(witness.vertexIndices[$0]) }
                  }) else { return nil }
            var positions = predictor.collisionPositions
            for correction in saved.corrections { positions[correction.vertex] = correction.position }
            let corrected = saved.usedFiniteSnapshot
                ? finiteSnapshot(predictor: predictor, positions: positions) : predictor
            usedFiniteSnapshot = saved.usedFiniteSnapshot
            predictorPositions = usedFiniteSnapshot ? predictor.collisionPositions : [:]
            finiteCorrectionPositions = Dictionary(uniqueKeysWithValues: saved.corrections.map { ($0.vertex, $0.position) })
            rotatingCorrectionIDs = Set(saved.rotatingCorrections ?? [])
            contacts = Dictionary(uniqueKeysWithValues: saved.witnesses.map { ($0.toolID, $0.contact) })
            finiteFaceContacts = Dictionary(uniqueKeysWithValues: saved.witnesses.filter { $0.finite }.map {
                ($0.toolID, $0.contact.witness)
            })
            if usesJointSealedSupport {
                guard let chamber, let parameters = checkpoint.chamber,
                      let function = jointSealedVolume(in: chamber, local: corrected),
                      abs(parameters.amplitude) <= Self.expansionAmplitudeLimit(in: chamber, presses: presses),
                      ImportedLocalMembrane.airState(in: chamber, function: function, parameters: parameters) != nil else { return nil }
                let restored = SealedChamber(geometry: chamber, parameters: parameters, volumeFunction: function)
                sealedChamber = restored
                chamberStepRejected = saved.stepRejected
                publish(applyingExpansion(to: corrected, in: restored))
            } else {
                hasOverlappingEdits = saved.stepRejected
                publish(corrected)
            }
        } else {
            publish(predictor)
        }
    }

    init(restoringPaired checkpoint: Checkpoint, mesh: PhotoMesh, index: ImportedRigidContact,
         chamber: DonutAirChamber, tools: [UUID: ImportedRigidContact]) throws {
        guard checkpoint.isValid, let saved = checkpoint.pairedWall else {
            throw PairedWallExperiment.Rejection.unpairedSource
        }
        let ids = checkpoint.presses.map(\.toolID)
        let toolMeshes = ids.compactMap { tools[$0] }
        guard toolMeshes.count == ids.count else { throw PairedWallExperiment.Rejection.notReady }
        let arming = zip(saved.admission, toolMeshes).map {
            ToolContact.Geometry(mesh: $1, origin: $0.origin, orientation: $0.rotation)
        }
        let committed = zip(saved.lastAccepted, toolMeshes).map {
            ToolContact.Geometry(mesh: $1, origin: $0.origin, orientation: $0.rotation)
        }
        self.init(toolIDs: ids, mesh: mesh, index: index, jointOpenSupport: true)
        var paired = try PairedWallExperiment(chamber: chamber, mesh: mesh, shell: index, geometry: arming)
        let witnesses = try paired.restore(saved, meshes: toolMeshes, shell: index)
        publishPairedWall(paired, hits: witnesses, tools: committed, issue: saved.issue)
    }

    mutating func preparePairedWallExperiment(chamber: DonutAirChamber, geometries: [UUID: ToolContact.Geometry]) throws {
        guard usesOpenPadSupport, pairedWall == nil, !usesObliqueWallExperiment, presses.values.allSatisfy({ $0.checkpoint == .rest }),
              let inner = geometries[toolIDs[0]], let outer = geometries[toolIDs[1]] else {
            throw PairedWallExperiment.Rejection.notReady
        }
        pairedWall = try PairedWallExperiment(chamber: chamber, mesh: mesh, shell: index, geometry: [inner,outer])
    }

    #if BALLOONBOX_PAIRED_WALL_QA
    struct ObliqueCheckpoint: Codable, Equatable, Sendable {
        let toolIDs: [UUID]
        let state: ObliquePairedWallRuntime.Checkpoint

        var isValid: Bool { toolIDs.count == 2 && toolIDs[0] != toolIDs[1] && state.isValid }
    }

    func makeObliqueCheckpoint() throws -> ObliqueCheckpoint {
        guard let obliqueWall, let display=surface, display.edits.count==collisionPositions.count,
              display.edits.allSatisfy({ collisionPositions[$0.index]==$0.position })
        else { throw ObliquePairedWallRuntime.CheckpointError.unsupportedState }
        return .init(toolIDs:toolIDs,state:try obliqueWall.checkpoint(collisionPositions:collisionPositions,
                                                                        issue:pairedWallIssue))
    }

    init(restoringOblique record: ObliqueCheckpoint, mesh: PhotoMesh, index: ImportedRigidContact,
         chamber: DonutAirChamber, tools: [UUID: ImportedRigidContact],
         sourceHashes: ObliquePairedWallRuntime.SourceHashes) throws {
        let ids=record.toolIDs
        guard record.isValid, let inner=tools[ids[0]], let exterior=tools[ids[1]]
        else { throw ObliquePairedWallRuntime.CheckpointError.missingSourceIdentity }
        let candidate=try ObliquePairedWallRuntime(restoring:record.state,chamber:chamber,mesh:mesh,shell:index,
                                                  toolMeshes:[inner,exterior],sourceHashes:sourceHashes)
        self.init(toolIDs:ids,mesh:mesh,index:index,jointOpenSupport:true)
        publishOblique(candidate,tools:candidate.acceptedTools())
    }

    mutating func prepareObliqueWallExperiment(chamber: DonutAirChamber, geometries: [UUID: ToolContact.Geometry],
                                                sourceHashes: ObliquePairedWallRuntime.SourceHashes? = nil) throws {
        guard usesOpenPadSupport, pairedWall == nil, obliqueWall == nil,
              presses.values.allSatisfy({ $0.checkpoint == .rest })
        else { throw PairedWallExperiment.Rejection.notReady }
        do {
            obliqueWall = try .init(chamber:chamber,mesh:mesh,shell:index,tools:toolIDs.compactMap { geometries[$0] },
                                    sourceHashes:sourceHashes)
        } catch ObliquePairedWallConstraint.Failure.unsupportedCap {
            throw PairedWallExperiment.Rejection.unsupportedPose
        } catch ObliquePairedWallConstraint.Failure.unreachablePose {
            throw PairedWallExperiment.Rejection.unsupportedPose
        }
    }

    mutating func advanceObliqueWallExperiment(geometries: [UUID: ToolContact.Geometry],
                                                otherImports: [ToolContact.Geometry], by seconds: Double) {
        guard seconds.isFinite, seconds > 0, var candidate = obliqueWall else { return }
        let tools = toolIDs.compactMap { geometries[$0] }
        do {
            try candidate.advance(to: tools, otherTools: otherImports)
            let result = candidate.step
            let offsets = result?.positions ?? [:]
            guard otherImports.allSatisfy({ tool in
                !index.hasPlacementPenetration(with: tool.mesh, obstacleOrigin: tool.origin,
                    obstacleRotation: tool.orientation, positions: offsets)
            }) else { throw ObliquePairedWallConstraint.Failure.crossedShell }
            publishOblique(candidate,tools:tools)
        } catch {
            // Keep the exact prior accepted pose/wall. The SceneState
            // placement classifier, not a failed solve, decides highlighting.
            switch error as? ObliquePairedWallConstraint.Failure {
            case .unsupportedCap, .unreachablePose:
                pairedWallIssue = .unsupportedPose
            case .unpairedChamber:
                pairedWallIssue = .unpairedSource
            case .unloadedContinuationUnavailable:
                pairedWallIssue = .unresolvedGeometry
            default:
                pairedWallIssue = .unresolvedGeometry
            }
        }
    }

    private mutating func publishOblique(_ candidate: ObliquePairedWallRuntime, tools: [ToolContact.Geometry]) {
        let result=candidate.step
        let offsets=result?.positions ?? [:]
        var hit: [UUID: ImportedRigidContact.SurfaceContact] = [:]
        var input: [UUID: ToolContact] = [:]
        let radius = result?.supportRadius ?? 0
        for (i, witness) in (result?.witness ?? []).enumerated() {
            guard let w = witness else { continue }
            let id = toolIDs[i]
            let contact = ImportedRigidContact.SurfaceContact(
                contact: .init(normal: w.normal, depth: 0, point: w.point), restPoint: w.restPoint,
                vertexIndices: w.vertices, usesDeformedTriangle: true, supportPoint: w.point, supportAxis: w.normal)
            hit[id] = contact
            input[id] = .init(witness: contact, supportRadius: radius, geometry: tools[i])
        }
        let edits = offsets.keys.sorted().map {
            ImportedMembraneSurface.VertexEdit(index: $0, position: offsets[$0]!, normal: nil)
        }
        let rest = result?.witness.compactMap { $0?.restPoint }.first ?? .zero
        let amplitude = offsets.reduce(0.0) {
            max($0, abs(Double($1.value.z) - Double(mesh.positions[$1.key].z)))
        }
        let surface = edits.isEmpty ? nil : ImportedMembraneSurface(anchor: rest, amplitude: amplitude,
            supportRadius: radius, edits: edits)
        obliqueWall = candidate
        pairedWallIssue = nil
        contacts = input
        finiteFaceContacts = hit
        publish(.init(surface: surface, collisionPositions: offsets, sharedOpenSupportVertexCount: 0))
    }
    #endif

    @discardableResult
    mutating func setAirChamber(_ chamber: DonutAirChamber?, useJointSupport: Bool = false) -> Bool {
        if usesPairedWallExperiment || usesObliqueWallExperiment { return chamber == nil }
        if chamber == nil, usesJointSealedSupport {
            guard let predictor = makeSurface(presses: presses, chamber: nil) else { return false }
            var positions = predictor.collisionPositions
            positions.merge(finiteCorrectionPositions) { _, correction in correction }
            let local = usedFiniteSnapshot ? finiteSnapshot(predictor: predictor, positions: positions) : predictor
            sealedChamber = nil
            usesJointSealedSupport = false
            rotatingCorrectionIDs = []
            chamberStepRejected = false
            publish(local)
            return true
        }
        let next: SealedChamber?
        if let chamber {
            if sealedChamber != nil { return airState != nil }
            guard !hasOverlappingEdits, let sealed = makeChamber(chamber, parameters: nil) else { return false }
            next = sealed
        } else {
            next = nil
        }
        guard let snapshot = makeSurface(presses: presses, chamber: next) else { return false }
        usesJointSealedSupport = next != nil && useJointSupport && usesOpenPadSupport && surface == nil
        sealedChamber = next
        chamberStepRejected = false
        usedFiniteSnapshot = false
        finiteCorrectionPositions = [:]
        rotatingCorrectionIDs = []
        finiteFaceContacts = [:]
        predictorPositions = [:]
        publish(snapshot)
        return true
    }

    mutating func advance(contacts: [UUID: ToolContact], geometries: [UUID: ToolContact.Geometry] = [:],
                          by seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        #if BALLOONBOX_PAIRED_WALL_QA
        if usesObliqueWallExperiment {
            advanceObliqueWallExperiment(geometries: geometries, otherImports: [], by: seconds)
            return
        }
        #endif
        if var paired = pairedWall {
            let tools = toolIDs.compactMap { geometries[$0] }
            do {
                let hits = try paired.advance(geometry: tools, shell: index, seconds: seconds)
                publishPairedWall(paired, hits: hits, tools: tools, issue: nil)
            } catch let issue as PairedWallExperiment.Rejection {
                pairedWallIssue = issue
            } catch {
                pairedWallIssue = .unresolvedGeometry
            }
            return // Never fall through to the incompatible shared field.
        }
        let tools: [UUID: ToolContact.Geometry] = usesOpenPadSupport || usesJointSealedSupport
            ? geometries.merging(contacts.compactMapValues(\.geometry)) { supplied, _ in supplied } : [:]
        let pads = tools.compactMapValues { ImportedFinitePadContact($0) }
        var contacts = contacts
        for id in toolIDs where contacts[id] == nil {
            guard let pad = pads[id], let geometry = tools[id] else { continue }
            if let patch = presses[id]?.loadedPressPatch {
                if let witness = pad.tangentSupport(index: index, mesh: mesh, positions: collisionPositions, loaded: patch) {
                    contacts[id] = ToolContact(witness: witness, supportRadius: patch.radius, geometry: geometry)
                }
            } else if usesJointSealedSupport, usedFiniteSnapshot, let bounds = geometry.mesh.nodes.first?.bounds {
                // The finite solve can make an incoming pad tangent before the
                // local press owns a patch. Recover the actual clipped-face
                // constraint from the predictor and verify its current support.
                var local = predictorPositions
                var moved: Set<Int> = []
                guard let predicted = pad.correct(index: index, mesh: mesh, positions: &local, corrected: &moved,
                    captureWitness: true)?.witness else { continue }
                let radius = 0.75 * Double(simd_reduce_min(bounds.upper - bounds.lower))
                let probe = ImportedRigidContact.LoadedPressPatch(anchor: predicted.supportPoint,
                    axis: predicted.supportAxis, radius: radius)
                if pad.tangentSupport(index: index, mesh: mesh, positions: collisionPositions, loaded: probe) != nil {
                    contacts[id] = ToolContact(witness: predicted, supportRadius: radius, geometry: geometry)
                }
            }
        }
        var updated = presses
        for id in toolIDs {
            guard var press = updated[id] else { continue }
            let contact = contacts[id]
            // Evolve the pressure mode from its unconstrained predictor while
            // the actual finite face supplies a real supporting reaction.
            let predicted: ImportedRigidContact.SurfaceContact?
            if let contact, let geometry = tools[id], pads[id] != nil, !finiteCorrectionPositions.isEmpty {
                predicted = index.exteriorContact(with: geometry.mesh, obstacleOrigin: geometry.origin,
                    obstacleRotation: geometry.orientation, positions: predictorPositions,
                    loadedPatch: press.loadedPressPatch) ?? contact.witness
            } else {
                predicted = contact?.witness
            }
            press.advance(contact: predicted, supportRadius: contact?.supportRadius ?? 0, by: seconds)
            updated[id] = press
        }

        if commit(presses: updated, contacts: contacts, pads: pads, tools: tools, by: seconds) {
            hasOverlappingEdits = false
            chamberStepRejected = false
            return
        }
        hasOverlappingEdits = sealedChamber == nil
        chamberStepRejected = sealedChamber != nil

        // A conflicting load cannot keep an independently withdrawn tool's
        // residual shape frozen. Commit only those unloading channels if valid.
        let unloaded = toolIDs.filter { contacts[$0] == nil && updated[$0]?.checkpoint != presses[$0]?.checkpoint }
        guard !unloaded.isEmpty else { return }
        var releasing = presses
        for id in unloaded { releasing[id] = updated[id] }
        _ = commit(presses: releasing, contacts: contacts, pads: pads, tools: tools, by: seconds)
    }

    private mutating func commit(presses updated: [UUID: ImportedLocalMembrane], contacts: [UUID: ToolContact],
                                 pads: [UUID: ImportedFinitePadContact], tools: [UUID: ToolContact.Geometry],
                                 by seconds: Double) -> Bool {
        if usesJointSealedSupport, let sealedChamber {
            return commitJointSealed(presses: updated, contacts: contacts, pads: pads, tools: tools,
                                     chamber: sealedChamber, by: seconds)
        }
        let changed = toolIDs.contains { id in
            guard let previous = presses[id], let next = updated[id] else { return false }
            return !next.checkpoint.hasSamePressGeometry(as: previous.checkpoint)
        }
        var nextChamber = sealedChamber
        if let before = sealedChamber {
            let geometry = before.geometry
            let function = changed ? pressureVolumeFunction(in: geometry, presses: updated) : before.volumeFunction
            let limit = Self.expansionAmplitudeLimit(in: geometry, presses: updated)
            guard let function, function.x.isFinite, function.x > 0, function.y.isFinite,
                  let parameters = ImportedLocalMembrane.stepChamber(before.parameters, in: geometry,
                                                                     function: function, amplitudeLimit: limit,
                                                                     by: seconds) else { return false }
            nextChamber = SealedChamber(geometry: geometry, parameters: parameters, volumeFunction: function)
        }

        var actualContacts = contacts
        if changed || nextChamber?.parameters.amplitude != sealedChamber?.parameters.amplitude ||
            (!pads.isEmpty && (!contacts.isEmpty || !finiteCorrectionPositions.isEmpty)) {
            guard let predictor = makeSurface(presses: updated, chamber: nextChamber) else { return false }
            if !pads.isEmpty, !contacts.isEmpty || !finiteCorrectionPositions.isEmpty {
                guard let correction = correctFiniteFaces(predictor, pads: pads, presses: updated) else { return false }
                usedFiniteSnapshot = true
                predictorPositions = predictor.collisionPositions
                finiteCorrectionPositions = correction.positions
                finiteFaceContacts = correction.witnesses
                for id in pads.keys {
                    guard let witness = correction.witnesses[id], let patch = updated[id]?.loadedPressPatch else {
                        actualContacts.removeValue(forKey: id)
                        continue
                    }
                    actualContacts[id] = ToolContact(witness: witness, supportRadius: patch.radius,
                                                    geometry: contacts[id]?.geometry)
                }
                publish(correction.snapshot)
            } else {
                usedFiniteSnapshot = false
                finiteCorrectionPositions = [:]
                finiteFaceContacts = [:]
                predictorPositions = [:]
                publish(predictor)
            }
        }
        presses = updated
        self.contacts = actualContacts
        sealedChamber = nextChamber
        return true
    }

    private mutating func commitJointSealed(presses updated: [UUID: ImportedLocalMembrane],
                                           contacts: [UUID: ToolContact], pads: [UUID: ImportedFinitePadContact],
                                           tools: [UUID: ToolContact.Geometry], chamber: SealedChamber, by seconds: Double) -> Bool {
        let turning = Set(toolIDs.filter { id in
            if let before = self.contacts[id]?.lastSolvedPose?.rotation, let after = tools[id]?.orientation {
                return abs(simd_dot(simd_normalize(before.vector), simd_normalize(after.vector))) < 1 - 64 * Double.ulpOfOne
            }
            guard let pad = pads[id], let witness = finiteFaceContacts[id] else { return false }
            return pad.rotatedFrom(witness)
        })
        guard pads.count == toolIDs.count, let predictor = makeSurface(presses: updated, chamber: nil),
              let corrected = correctFiniteFaces(predictor, pads: pads, presses: updated,
                                                 edgeReleaseTime: seconds, turning: turning)
        else { return false }
        let local = corrected.snapshot
        let geometry = chamber.geometry
        guard let function = jointSealedVolume(in: geometry, local: local),
              let air = ImportedLocalMembrane.stepChamber(chamber.parameters, in: geometry, function: function,
                  amplitudeLimit: Self.expansionAmplitudeLimit(in: geometry, presses: updated), by: seconds) else { return false }
        var next = SealedChamber(geometry: geometry, parameters: air, volumeFunction: function)
        var snapshot = applyingExpansion(to: local, in: next)
        var witnesses = corrected.witnesses
        let expansionPatch = ImportedRigidContact.LoadedPressPatch(anchor: geometry.expansionCenter,
            axis: -DonutAirChamber.expansionAxis, radius: DonutAirChamber.expansionRadius)
        var limited = false
        if air.amplitude > 0 {
            let limits = pads.compactMapValues { $0.expansionLimit(index: index, mesh: mesh, chamber: geometry,
                local: local.collisionPositions, swept: snapshot.collisionPositions, upTo: air.amplitude) }
            if let limit = limits.values.min() {
                limited = true
                let blocked = ImportedLocalMembrane.ChamberCheckpoint(chargeVolume: air.chargeVolume, amplitude: limit, velocity: 0)
                next = SealedChamber(geometry: geometry, parameters: blocked, volumeFunction: function)
                snapshot = applyingExpansion(to: local, in: next)
                for (id, value) in limits where value == limit && witnesses[id] == nil {
                    witnesses[id] = pads[id]?.tangentSupport(index: index, mesh: mesh,
                        positions: snapshot.collisionPositions, loaded: expansionPatch)
                }
            }
        }
        // An analytic contact limit can still round a rotated triangle into
        // the pad when the combined positions are written back to Float.
        if (limited || !turning.isEmpty || !rotatingCorrectionIDs.isEmpty) && pads.values.contains(where: { $0.penetrates(index, positions: snapshot.collisionPositions) }) {
            guard !pads.values.contains(where: { $0.penetrates(index, positions: local.collisionPositions) })
            else { return false }
            var accepted = 0.0
            var blocked = 1.0
            let intended = next.parameters.amplitude
            snapshot = local
            for _ in 0..<16 {
                let fraction = (accepted + blocked) / 2
                let candidate = ImportedLocalMembrane.ChamberCheckpoint(
                    chargeVolume: air.chargeVolume, amplitude: fraction * intended, velocity: 0)
                let proposal = applyingExpansion(to: local, in: .init(geometry: geometry, parameters: candidate,
                                                                      volumeFunction: function))
                if proposal.collisionPositions == snapshot.collisionPositions {
                    accepted = fraction
                    snapshot = proposal
                    break
                }
                if pads.values.contains(where: { $0.penetrates(index, positions: proposal.collisionPositions) }) {
                    blocked = fraction
                } else {
                    accepted = fraction
                    snapshot = proposal
                }
            }
            let safe = ImportedLocalMembrane.ChamberCheckpoint(
                chargeVolume: air.chargeVolume, amplitude: accepted * intended, velocity: 0)
            next = .init(geometry: geometry, parameters: safe, volumeFunction: function)
            for (id, pad) in pads {
                let patch = updated[id]?.loadedPressPatch ?? expansionPatch
                witnesses[id] = pad.tangentSupport(index: index, mesh: mesh, positions: snapshot.collisionPositions, loaded: patch)
            }
        }
        var actualContacts = contacts
        for id in pads.keys {
            if let witness = witnesses[id] {
                let radius = updated[id]?.loadedPressPatch?.radius ?? expansionPatch.radius
                actualContacts[id] = ToolContact(witness: witness, supportRadius: radius, geometry: tools[id])
            } else {
                actualContacts.removeValue(forKey: id)
            }
        }
        presses = updated
        self.contacts = actualContacts
        usedFiniteSnapshot = true
        predictorPositions = predictor.collisionPositions
        finiteCorrectionPositions = corrected.positions
        rotatingCorrectionIDs = corrected.rotating
        finiteFaceContacts = witnesses
        sealedChamber = next
        publish(snapshot)
        return true
    }

    private func jointSealedVolume(in geometry: DonutAirChamber, local: SurfaceSnapshot) -> SIMD2<Double>? {
        // At a fixed local shape the chamber field has one parallel axis.
        // Its volume is affine even where the press and the air field share vertices.
        let function = geometry.volumeFunction(measuredPositions: local.collisionPositions)
        return function.x.isFinite && function.x > 0 && function.y.isFinite && function.y > 0 ? function : nil
    }

    private func applyingExpansion(to local: SurfaceSnapshot, in chamber: SealedChamber) -> SurfaceSnapshot {
        let geometry = chamber.geometry
        var edits = local.surface?.edits ?? []
        if chamber.parameters.amplitude != 0 {
            let push = chamber.parameters.amplitude * DonutAirChamber.expansionAxis
            var combined: [ImportedMembraneSurface.VertexEdit] = []
            combined.reserveCapacity(edits.count + geometry.activeExpansionIndices.count)
            var localEdits = edits[...]
            for index in geometry.activeExpansionIndices {
                while let edit = localEdits.first, edit.index < index {
                    combined.append(edit)
                    localEdits.removeFirst()
                }
                let field = geometry.expansionWeightAndGradient(at: index)
                if let edit = localEdits.first, edit.index == index {
                    localEdits.removeFirst()
                    let position = SIMD3<Float>(SIMD3<Double>(edit.position) + field.weight * push)
                    if position != mesh.positions[index] {
                        let normal = edit.normal.map { stored -> SIMD3<Float> in
                            let source = SIMD3<Double>(stored)
                            let denominator = 1 + simd_dot(field.gradient, push)
                            let transformed = source - (simd_dot(push, source) / denominator) * field.gradient
                            let length = simd_length(transformed)
                            return length.isFinite && length > 0 ? SIMD3<Float>(transformed / length) : stored
                        }
                        combined.append(.init(index: index, position: position, normal: normal))
                    }
                } else if let edit = ImportedLocalMembrane.sealedVertexEdit(mesh: mesh, index: index, press: nil,
                    pressPush: .zero, chamberWeight: field.weight, chamberGradient: field.gradient, chamberPush: push) {
                    combined.append(edit)
                }
            }
            combined.append(contentsOf: localEdits)
            edits = combined
        }
        let surface = edits.isEmpty ? nil : ImportedMembraneSurface(anchor: local.surface?.anchor ?? .zero,
            amplitude: local.surface?.amplitude ?? 0, supportRadius: local.surface?.supportRadius ?? 0, edits: edits)
        return SurfaceSnapshot(surface: surface,
            collisionPositions: Dictionary(uniqueKeysWithValues: edits.map { ($0.index, $0.position) }),
            sharedOpenSupportVertexCount: local.sharedOpenSupportVertexCount)
    }

    private func correctFiniteFaces(_ predictor: SurfaceSnapshot, pads: [UUID: ImportedFinitePadContact],
                                    presses: [UUID: ImportedLocalMembrane], edgeReleaseTime: Double? = nil,
                                    turning: Set<UUID> = []) ->
        (snapshot: SurfaceSnapshot, positions: [Int: SIMD3<Float>], rotating: Set<Int>,
         witnesses: [UUID: ImportedRigidContact.SurfaceContact])? {
        let activePads = toolIDs.compactMap { id -> (UUID, ImportedFinitePadContact, Int?)? in
            guard let pad = pads[id] else { return nil }
            guard edgeReleaseTime != nil, !turning.contains(id), let patch = presses[id]?.loadedPressPatch,
                  let witness = finiteFaceContacts[id] else { return (id, pad, nil) }
            return (id, pad, pad.loadedWideFace(along: patch.axis, supportedBy: witness))
        }
        var positions = predictor.collisionPositions
        var corrected: Set<Int> = []
        func closestPad(to point: SIMD3<Float>) -> (UUID, ImportedFinitePadContact, Int?)? {
            activePads.min { $0.1.distanceSquared(to: point) < $1.1.distanceSquared(to: point) }
        }
        var carriedIDs: Set<Int> = []
        if let edgeReleaseTime {
            let remaining = exp(-ImportedLocalMembrane.responseRate * edgeReleaseTime)
            for (index, previous) in finiteCorrectionPositions {
                let target = positions[index] ?? mesh.positions[index]
                let rotatingPad = !turning.isEmpty
                    ? closestPad(to: previous).flatMap { turning.contains($0.0) ? ($0.0, $0.1) : nil } : nil
                let rotating = rotatingPad != nil || rotatingCorrectionIDs.contains(index)
                guard rotating || activePads.contains(where: { _, pad, face in
                    guard let face else { return false }
                    return pad.hasReleasedAlongEdge(previous, toward: target, faceID: face)
                }) else { continue }

                let carried = rotatingPad.flatMap { id, pad in
                    pad.carryingCorrection(previous, toward: target, from: contacts[id]?.lastSolvedPose, retention: remaining)
                }
                let residual = SIMD3<Double>(previous) - SIMD3<Double>(target)
                let relaxed = carried ?? SIMD3<Float>(SIMD3<Double>(target) + remaining * residual)
                guard relaxed != target, carried != nil || relaxed != previous else { continue }
                positions[index] = relaxed
                corrected.insert(index)
                if rotating { carriedIDs.insert(index) }
            }
        }
        var solved = false
        // Reclip after sparse movement, including pad corners and adjacent faces.
        for _ in 0..<12 {
            var changed = false
            for (_, pad, continuingFace) in activePads {
                guard let adjustment = pad.correct(index: index, mesh: mesh, positions: &positions,
                    corrected: &corrected, continuingFace: continuingFace) else { return nil }
                changed = changed || adjustment.changed
            }
            if !changed {
                solved = true
                break
            }
        }
        guard solved else { return nil }
        let snapshot = finiteSnapshot(predictor: predictor, positions: positions)
        var witnesses: [UUID: ImportedRigidContact.SurfaceContact] = [:]
        for (id, pad, face) in activePads {
            guard let patch = presses[id]?.loadedPressPatch else { continue }
            let preferred = face.flatMap { pad.tangentSupport(index: index, mesh: mesh,
                positions: snapshot.collisionPositions, loaded: patch, onFace: $0) }
            witnesses[id] = preferred ?? pad.tangentSupport(index: index, mesh: mesh,
                positions: snapshot.collisionPositions, loaded: patch)
        }
        let corrections = Dictionary(uniqueKeysWithValues: corrected.map { ($0, positions[$0] ?? mesh.positions[$0]) })
        let rotating = Set(corrections.compactMap { id, position -> Int? in
            guard position != (predictor.collisionPositions[id] ?? mesh.positions[id]) else { return nil }
            if carriedIDs.contains(id) { return id }
            guard !turning.isEmpty, let pad = closestPad(to: position), turning.contains(pad.0) else { return nil }
            return id
        })
        return (snapshot, corrections, rotating, witnesses)
    }

    private func finiteSnapshot(predictor: SurfaceSnapshot,
                                positions: [Int: SIMD3<Float>]) -> SurfaceSnapshot {
        let priorEdits = Dictionary(uniqueKeysWithValues: (predictor.surface?.edits ?? []).map { ($0.index, $0) })
        let edits = positions.keys.sorted().compactMap { id -> ImportedMembraneSurface.VertexEdit? in
            guard let position = positions[id], position != mesh.positions[id] else { return nil }
            let normal = priorEdits[id]?.normal ?? mesh.normals?[id]
            return .init(index: id, position: position, normal: normal)
        }
        let physicalPositions = positions.count == edits.count
            ? positions : Dictionary(uniqueKeysWithValues: edits.map { ($0.index, $0.position) })
        let old = predictor.surface
        let surface = edits.isEmpty ? nil : ImportedMembraneSurface(anchor: old?.anchor ?? .zero,
            amplitude: old?.amplitude ?? 0, supportRadius: old?.supportRadius ?? 0, edits: edits)
        return SurfaceSnapshot(surface: surface, collisionPositions: physicalPositions,
                               sharedOpenSupportVertexCount: predictor.sharedOpenSupportVertexCount)
    }

    private func makeChamber(_ geometry: DonutAirChamber,
                             parameters: ImportedLocalMembrane.ChamberCheckpoint?) -> SealedChamber? {
        guard let function = pressureVolumeFunction(in: geometry, presses: presses), function.y.isFinite else { return nil }
        // Sealing charges the current shape at ambient pressure, even under load.
        let air = parameters ?? .init(chargeVolume: function.x, amplitude: 0, velocity: 0)
        guard air.isValid, abs(air.amplitude) <= Self.expansionAmplitudeLimit(in: geometry, presses: presses),
              ImportedLocalMembrane.airState(in: geometry, function: function, parameters: air) != nil else { return nil }
        return SealedChamber(geometry: geometry, parameters: air, volumeFunction: function)
    }

    private func pressureVolumeFunction(in chamber: DonutAirChamber, presses: [UUID: ImportedLocalMembrane]) -> SIMD2<Double>? {
        let fields = toolIDs.compactMap { presses[$0]?.localVolumeField }
        return chamber.volumeFunction(localFields: fields)
    }

    private static func expansionAmplitudeLimit(in chamber: DonutAirChamber,
                                                presses: [UUID: ImportedLocalMembrane]) -> Double {
        // Each source vertex belongs to at most one local press field.
        presses.values.map { $0.amplitudeLimit(in: chamber) }.min() ?? DonutAirChamber.expansionAmplitudeLimit
    }

    private func makeSurface(presses: [UUID: ImportedLocalMembrane], chamber: SealedChamber?) -> SurfaceSnapshot? {
        let patches = toolIDs.compactMap { presses[$0]?.surface }
        if jointOpenSupport, chamber == nil, patches.count == 2 {
            return makeJointOpenSurface(presses: presses, patches: patches)
        }
        let localEdits = patches.flatMap(\.edits)
        var positions: [Int: SIMD3<Float>] = [:]
        for edit in localEdits {
            guard positions.updateValue(edit.position, forKey: edit.index) == nil else { return nil }
        }
        let edits: [ImportedMembraneSurface.VertexEdit]
        if let chamber, chamber.parameters.amplitude != 0 {
            guard let sealedEdits = makeSealedEdits(presses: presses, chamber: chamber) else { return nil }
            edits = sealedEdits
            positions = Dictionary(uniqueKeysWithValues: edits.map { ($0.index, $0.position) })
        } else {
            edits = localEdits.sorted { $0.index < $1.index }
        }
        let anchor = patches.max { $0.amplitude < $1.amplitude }
        let surface = edits.isEmpty ? nil : ImportedMembraneSurface(anchor: anchor?.anchor ?? .zero,
            amplitude: anchor?.amplitude ?? 0, supportRadius: anchor?.supportRadius ?? 0, edits: edits)
        return SurfaceSnapshot(surface: surface, collisionPositions: positions, sharedOpenSupportVertexCount: 0)
    }

    private func makeJointOpenSurface(presses: [UUID: ImportedLocalMembrane],
                                      patches: [ImportedMembraneSurface]) -> SurfaceSnapshot? {
        guard toolIDs.count == 2, let first = presses[toolIDs[0]], let second = presses[toolIDs[1]],
              let firstAxis = first.checkpoint.axis, let secondAxis = second.checkpoint.axis else { return nil }
        let firstField = first.activePressVertices
        let secondField = Dictionary(uniqueKeysWithValues: second.activePressVertices.map { ($0.index, $0) })
        var edits = Dictionary(patches.flatMap(\.edits).map { ($0.index, $0) }, uniquingKeysWith: { earlier, _ in earlier })
        var sharedCount = 0
        for vertex in firstField {
            guard let counterpart = secondField[vertex.index] else { continue }
            let firstDemand = first.checkpoint.displacement * vertex.weight
            let secondDemand = second.checkpoint.displacement * counterpart.weight
            guard firstDemand > 0, secondDemand > 0 else { continue }
            guard let edit = Self.projectSharedVertex(vertex, counterpart: counterpart,
                firstAxis: firstAxis, secondAxis: secondAxis, firstAmplitude: first.checkpoint.displacement,
                secondAmplitude: second.checkpoint.displacement) else { return nil }
            if edit.position == mesh.positions[edit.index] {
                edits.removeValue(forKey: edit.index)
            } else {
                edits[edit.index] = edit
                sharedCount += 1
            }
        }

        let ordered = edits.values.sorted { $0.index < $1.index }
        let anchor = patches.max { $0.amplitude < $1.amplitude }
        let surface = ordered.isEmpty ? nil : ImportedMembraneSurface(anchor: anchor?.anchor ?? .zero,
            amplitude: anchor?.amplitude ?? 0, supportRadius: anchor?.supportRadius ?? 0, edits: ordered)
        let positions = Dictionary(uniqueKeysWithValues: ordered.map { ($0.index, $0.position) })
        return SurfaceSnapshot(surface: surface, collisionPositions: positions, sharedOpenSupportVertexCount: sharedCount)
    }

    private static func projectSharedVertex(_ vertex: ImportedLocalMembrane.PatchVertex,
                                             counterpart: ImportedLocalMembrane.PatchVertex,
                                             firstAxis: SIMD3<Double>, secondAxis: SIMD3<Double>,
                                             firstAmplitude: Double,
                                             secondAmplitude: Double) -> ImportedMembraneSurface.VertexEdit? {
        let a = firstAmplitude * vertex.weight
        let b = secondAmplitude * counterpart.weight
        let da = firstAmplitude * vertex.gradient
        let db = secondAmplitude * counterpart.gradient
        let n1 = simd_normalize(firstAxis)
        let n2 = simd_normalize(secondAxis)
        let projection = max(-1, min(1, simd_dot(n1, n2)))
        // With obtuse axes, enforcing the second demand creates a jump where
        // its compact support vanishes. It is outside this continuous field model.
        guard projection >= 0 else { return nil }

        let roundoff = 8 * Double.ulpOfOne * max(a, b)
        let displacement: SIMD3<Double>
        let dx: SIMD3<Double>, dy: SIMD3<Double>, dz: SIMD3<Double>
        if a * projection + roundoff >= b {
            displacement = a * n1
            dx = da.x * n1
            dy = da.y * n1
            dz = da.z * n1
        } else if b * projection + roundoff >= a {
            displacement = b * n2
            dx = db.x * n2
            dy = db.y * n2
            dz = db.z * n2
        } else {
            // Both constraints are active. Use an orthonormal basis instead
            // of subtracting nearly equal squared cosines in a Gram solve.
            let cross = simd_cross(n1, n2)
            let sine = simd_length(cross)
            guard sine > 0 else { return nil }
            let tangent = simd_cross(cross / sine, n1)
            let lateral = (b - projection * a) / sine
            let gradient = (db - projection * da) / sine
            displacement = a * n1 + lateral * tangent
            dx = da.x * n1 + gradient.x * tangent
            dy = da.y * n1 + gradient.y * tangent
            dz = da.z * n1 + gradient.z * tangent
        }

        let x = SIMD3<Double>(1, 0, 0) + dx
        let y = SIMD3<Double>(0, 1, 0) + dy
        let z = SIMD3<Double>(0, 0, 1) + dz
        let cofactorX = simd_cross(y, z)
        let cofactorY = simd_cross(z, x)
        let cofactorZ = simd_cross(x, y)
        let determinant = simd_dot(x, cofactorX)
        let position = SIMD3<Float>(vertex.position + displacement)
        guard determinant.isFinite, determinant > 0,
              position.indices.allSatisfy({ position[$0].isFinite }) else { return nil }
        let normal = vertex.normal.flatMap { source -> SIMD3<Float>? in
            let transformed = source.x * cofactorX + source.y * cofactorY + source.z * cofactorZ
            let length = simd_length(transformed)
            return length.isFinite && length > 0 ? SIMD3<Float>(transformed / length) : nil
        }
        return ImportedMembraneSurface.VertexEdit(index: vertex.index, position: position, normal: normal)
    }

    private func makeSealedEdits(presses: [UUID: ImportedLocalMembrane],
                                 chamber: SealedChamber) -> [ImportedMembraneSurface.VertexEdit]? {
        let chamberPush = chamber.parameters.amplitude * DonutAirChamber.expansionAxis
        typealias LocalEdit = (vertex: ImportedLocalMembrane.PatchVertex, push: SIMD3<Double>)
        var local: [Int: LocalEdit] = [:]
        for id in toolIDs {
            guard let press = presses[id], let axis = press.checkpoint.axis else { continue }
            let push = press.checkpoint.displacement * axis
            for vertex in press.activePressVertices {
                guard local.updateValue((vertex: vertex, push: push), forKey: vertex.index) == nil else { return nil }
            }
        }
        let geometry = chamber.geometry
        let indices = Set(geometry.activeExpansionIndices).union(local.keys).sorted()
        return indices.compactMap { index in
            let field = geometry.expansionWeightAndGradient(at: index)
            let press = local[index]
            return ImportedLocalMembrane.sealedVertexEdit(mesh: mesh, index: index, press: press?.vertex,
                pressPush: press?.push ?? .zero, chamberWeight: field.weight, chamberGradient: field.gradient,
                chamberPush: chamberPush)
        }
    }

    private mutating func publishPairedWall(_ paired: PairedWallExperiment,
        hits: [ImportedRigidContact.SurfaceContact?], tools: [ToolContact.Geometry], issue: PairedWallExperiment.Rejection?) {
        let offsets = paired.wall.positions
        let edits = offsets.keys.sorted().map {
            ImportedMembraneSurface.VertexEdit(index: $0, position: offsets[$0]!, normal: nil)
        }
        let amplitude = offsets.reduce(0.0) { max($0, abs(Double($1.value.z) - Double(mesh.positions[$1.key].z))) }
        let size = paired.wall.footprint.hi - paired.wall.footprint.lo
        let radius = simd_length(size)
        var supported: [UUID: ToolContact] = [:]
        var finite: [UUID: ImportedRigidContact.SurfaceContact] = [:]
        for (i, hit) in hits.enumerated() {
            if let hit {
                let id = toolIDs[i]
                supported[id] = ToolContact(witness: hit, supportRadius: radius, geometry: tools[i])
                finite[id] = hit
            }
        }
        let anchor = hits.compactMap { $0?.restPoint }.first ?? .zero
        let surface = edits.isEmpty ? nil : ImportedMembraneSurface(anchor: anchor,
            amplitude: amplitude, supportRadius: radius, edits: edits)
        pairedWall = paired
        pairedWallIssue = issue
        self.contacts = supported
        finiteFaceContacts = finite
        publish(.init(surface: surface, collisionPositions: offsets, sharedOpenSupportVertexCount: 0))
    }

    private mutating func publish(_ snapshot: SurfaceSnapshot) {
        surface = snapshot.surface
        collisionPositions = snapshot.collisionPositions
        sharedOpenSupportVertexCount = snapshot.sharedOpenSupportVertexCount
    }
}
