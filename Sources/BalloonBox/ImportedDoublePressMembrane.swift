import Foundation
import simd

/// Two independent local presses and, when sealed, one shared numerical chamber.
struct ImportedDoublePressMembrane {
    struct ToolContact {
        struct Geometry {
            let mesh: ImportedRigidContact
            let origin: SIMD3<Double>
            let orientation: simd_quatd
        }

        let witness: ImportedRigidContact.SurfaceContact
        let supportRadius: Double
        let geometry: Geometry?

        init(witness: ImportedRigidContact.SurfaceContact, supportRadius: Double, geometry: Geometry? = nil) {
            self.witness = witness
            self.supportRadius = supportRadius
            self.geometry = geometry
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

                fileprivate init(toolID: UUID, contact: ToolContact, finite: Bool) {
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
                }

                var isValid: Bool {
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
                    return ToolContact(witness: witness, supportRadius: supportRadius)
                }
            }

            // Record only vertices touched by the last finite-face solve.
            // Their exact stored coordinates survive a later paused pad edit.
            let corrections: [Correction]
            let witnesses: [Witness]
            let usedFiniteSnapshot: Bool
            let stepRejected: Bool

            fileprivate func isValid(for declaredTools: Set<UUID>) -> Bool {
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

        init(presses: [Press], chamber: ImportedLocalMembrane.ChamberCheckpoint?, jointOpen: JointOpen? = nil) {
            self.presses = presses
            self.chamber = chamber
            self.jointOpen = jointOpen
        }

        var isValid: Bool {
            let tools = Set(presses.map(\.toolID))
            return presses.count == 2 && tools.count == presses.count &&
                presses.allSatisfy { $0.checkpoint.isValid && $0.checkpoint.chamber == nil } &&
                chamber?.isValid != false &&
                (jointOpen.map { chamber == nil && $0.isValid(for: tools) } ?? true)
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
    private(set) var finiteCorrectedVertexIDs: Set<Int> = []
    private(set) var finiteFaceContacts: [UUID: ImportedRigidContact.SurfaceContact] = [:]
    private var sealedChamber: SealedChamber?
    var usesOpenPadSupport: Bool { jointOpenSupport && sealedChamber == nil }
    private(set) var presses: [UUID: ImportedLocalMembrane]
    private(set) var contacts: [UUID: ToolContact] = [:]
    private(set) var surface: ImportedMembraneSurface?
    private(set) var collisionPositions: [Int: SIMD3<Float>] = [:]
    private(set) var hasOverlappingEdits = false
    private(set) var chamberStepRejected = false
    private(set) var sharedOpenSupportVertexCount = 0

    var checkpoint: Checkpoint {
        let states = toolIDs.compactMap { id in
            presses[id].map { Checkpoint.Press(toolID: id, checkpoint: $0.checkpoint) }
        }
        let open: Checkpoint.JointOpen?
        if jointOpenSupport, sealedChamber == nil {
            let corrections = finiteCorrectedVertexIDs.sorted().map { id in
                Checkpoint.JointOpen.Correction(vertex: id, position: collisionPositions[id] ?? mesh.positions[id])
            }
            let witnesses = toolIDs.compactMap { id in
                contacts[id].map {
                    Checkpoint.JointOpen.Witness(toolID: id, contact: $0, finite: finiteFaceContacts[id] != nil)
                }
            }
            open = .init(corrections: corrections, witnesses: witnesses, usedFiniteSnapshot: usedFiniteSnapshot,
                         stepRejected: hasOverlappingEdits)
        } else {
            open = nil
        }
        return Checkpoint(presses: states, chamber: sealedChamber?.parameters, jointOpen: open)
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
        guard checkpoint.isValid else { return nil }
        self.init(toolIDs: checkpoint.presses.map(\.toolID), mesh: mesh, index: index,
                  jointOpenSupport: checkpoint.jointOpen != nil)
        for press in checkpoint.presses {
            let restored = ImportedLocalMembrane(mesh: mesh, indexedBy: index, checkpoint: press.checkpoint)
            guard restored.isBoundToMesh else { return nil }
            presses[press.toolID] = restored
        }
        if let parameters = checkpoint.chamber {
            guard let chamber, let restored = makeChamber(chamber, parameters: parameters) else { return nil }
            sealedChamber = restored
        }
        guard let predictor = makeSurface(presses: presses, chamber: sealedChamber) else { return nil }
        if let saved = checkpoint.jointOpen {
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
            finiteCorrectedVertexIDs = Set(saved.corrections.map { $0.vertex })
            contacts = Dictionary(uniqueKeysWithValues: saved.witnesses.map { ($0.toolID, $0.contact) })
            finiteFaceContacts = Dictionary(uniqueKeysWithValues: saved.witnesses.filter { $0.finite }.map {
                ($0.toolID, $0.contact.witness)
            })
            hasOverlappingEdits = saved.stepRejected
            publish(corrected)
        } else {
            publish(predictor)
        }
    }

    @discardableResult
    mutating func setAirChamber(_ chamber: DonutAirChamber?) -> Bool {
        let next: SealedChamber?
        if let chamber {
            if sealedChamber != nil { return airState != nil }
            guard !hasOverlappingEdits, let sealed = makeChamber(chamber, parameters: nil) else { return false }
            next = sealed
        } else {
            next = nil
        }
        guard let snapshot = makeSurface(presses: presses, chamber: next) else { return false }
        sealedChamber = next
        chamberStepRejected = false
        usedFiniteSnapshot = false
        finiteCorrectedVertexIDs = []
        finiteFaceContacts = [:]
        predictorPositions = [:]
        publish(snapshot)
        return true
    }

    mutating func advance(contacts: [UUID: ToolContact], geometries: [UUID: ToolContact.Geometry] = [:],
                          by seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        let tools: [UUID: ToolContact.Geometry] = jointOpenSupport && sealedChamber == nil
            ? geometries.merging(contacts.compactMapValues(\.geometry)) { supplied, _ in supplied } : [:]
        let pads = tools.compactMapValues { ImportedFinitePadContact($0) }
        var contacts = contacts
        for id in toolIDs where contacts[id] == nil {
            guard let pad = pads[id], let patch = presses[id]?.loadedPressPatch,
                  let witness = pad.tangentSupport(index: index, mesh: mesh, positions: collisionPositions,
                                                   loaded: patch) else { continue }
            contacts[id] = ToolContact(witness: witness, supportRadius: patch.radius, geometry: tools[id])
        }
        var updated = presses
        for id in toolIDs {
            guard var press = updated[id] else { continue }
            let contact = contacts[id]
            // Evolve the pressure mode from its unconstrained predictor while
            // the actual finite face supplies a real supporting reaction.
            let predicted: ImportedRigidContact.SurfaceContact?
            if let contact, let geometry = tools[id], pads[id] != nil, !finiteCorrectedVertexIDs.isEmpty {
                predicted = index.exteriorContact(with: geometry.mesh, obstacleOrigin: geometry.origin,
                    obstacleRotation: geometry.orientation, positions: predictorPositions,
                    loadedPatch: press.loadedPressPatch) ?? contact.witness
            } else {
                predicted = contact?.witness
            }
            press.advance(contact: predicted, supportRadius: contact?.supportRadius ?? 0, by: seconds)
            updated[id] = press
        }

        if commit(presses: updated, contacts: contacts, pads: pads, by: seconds) {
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
        _ = commit(presses: releasing, contacts: contacts, pads: pads, by: seconds)
    }

    private mutating func commit(presses updated: [UUID: ImportedLocalMembrane], contacts: [UUID: ToolContact],
                                 pads: [UUID: ImportedFinitePadContact], by seconds: Double) -> Bool {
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
            (!pads.isEmpty && (!contacts.isEmpty || !finiteCorrectedVertexIDs.isEmpty)) {
            guard let predictor = makeSurface(presses: updated, chamber: nextChamber) else { return false }
            if !pads.isEmpty, !contacts.isEmpty || !finiteCorrectedVertexIDs.isEmpty {
                guard let correction = correctFiniteFaces(predictor, pads: pads, presses: updated) else { return false }
                usedFiniteSnapshot = true
                predictorPositions = predictor.collisionPositions
                finiteCorrectedVertexIDs = correction.ids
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
                finiteCorrectedVertexIDs = []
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

    private func correctFiniteFaces(_ predictor: SurfaceSnapshot, pads: [UUID: ImportedFinitePadContact],
                                    presses: [UUID: ImportedLocalMembrane]) ->
        (snapshot: SurfaceSnapshot, ids: Set<Int>, witnesses: [UUID: ImportedRigidContact.SurfaceContact])? {
        let activePads = toolIDs.compactMap { pads[$0] }
        var positions = predictor.collisionPositions
        var corrected: Set<Int> = []
        var solved = false
        // Reclip after sparse movement, including pad corners and adjacent faces.
        for _ in 0..<12 {
            var changed = false
            for pad in activePads {
                guard let adjustment = pad.correct(index: index, mesh: mesh, positions: &positions,
                                                  corrected: &corrected) else { return nil }
                changed = changed || adjustment
            }
            if !changed {
                solved = true
                break
            }
        }
        guard solved else { return nil }
        let snapshot = finiteSnapshot(predictor: predictor, positions: positions)
        var witnesses: [UUID: ImportedRigidContact.SurfaceContact] = [:]
        for id in toolIDs {
            guard let pad = pads[id], let patch = presses[id]?.loadedPressPatch,
                  let witness = pad.tangentSupport(index: index, mesh: mesh,
                                                   positions: snapshot.collisionPositions, loaded: patch)
            else { continue }
            witnesses[id] = witness
        }
        return (snapshot, corrected, witnesses)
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

    private mutating func publish(_ snapshot: SurfaceSnapshot) {
        surface = snapshot.surface
        collisionPositions = snapshot.collisionPositions
        sharedOpenSupportVertexCount = snapshot.sharedOpenSupportVertexCount
    }
}
