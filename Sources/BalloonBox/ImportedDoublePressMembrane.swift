import Foundation
import simd

/// Two independent local presses and, when sealed, one shared numerical chamber.
struct ImportedDoublePressMembrane {
    struct ToolContact {
        let witness: ImportedRigidContact.SurfaceContact
        let supportRadius: Double
    }

    struct Checkpoint: Codable, Equatable, Sendable {
        struct Press: Codable, Equatable, Sendable {
            let toolID: UUID
            let checkpoint: ImportedLocalMembrane.Checkpoint
        }

        let presses: [Press]
        let chamber: ImportedLocalMembrane.ChamberCheckpoint?

        var isValid: Bool {
            presses.count == 2 && Set(presses.map(\.toolID)).count == presses.count &&
                presses.allSatisfy { $0.checkpoint.isValid && $0.checkpoint.chamber == nil } &&
                chamber?.isValid != false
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
    }

    let toolIDs: [UUID]
    private let mesh: PhotoMesh
    private var sealedChamber: SealedChamber?
    private(set) var presses: [UUID: ImportedLocalMembrane]
    private(set) var contacts: [UUID: ToolContact] = [:]
    private(set) var surface: ImportedMembraneSurface?
    private(set) var collisionPositions: [Int: SIMD3<Float>] = [:]
    private(set) var hasOverlappingEdits = false
    private(set) var chamberStepRejected = false

    var checkpoint: Checkpoint {
        let states = toolIDs.compactMap { id in
            presses[id].map { Checkpoint.Press(toolID: id, checkpoint: $0.checkpoint) }
        }
        return Checkpoint(presses: states, chamber: sealedChamber?.parameters)
    }

    var airState: ImportedLocalMembrane.AirState? {
        guard let sealedChamber else { return nil }
        return ImportedLocalMembrane.airState(in: sealedChamber.geometry, function: sealedChamber.volumeFunction,
                                             parameters: sealedChamber.parameters)
    }

    init(toolIDs: [UUID], mesh: PhotoMesh, index: ImportedRigidContact) {
        self.toolIDs = toolIDs
        self.mesh = mesh
        presses = Dictionary(uniqueKeysWithValues: toolIDs.map {
            ($0, ImportedLocalMembrane(mesh: mesh, indexedBy: index))
        })
    }

    init?(mesh: PhotoMesh, index: ImportedRigidContact, checkpoint: Checkpoint, chamber: DonutAirChamber? = nil) {
        guard checkpoint.isValid else { return nil }
        self.init(toolIDs: checkpoint.presses.map(\.toolID), mesh: mesh, index: index)
        for press in checkpoint.presses {
            let restored = ImportedLocalMembrane(mesh: mesh, indexedBy: index, checkpoint: press.checkpoint)
            guard restored.isBoundToMesh else { return nil }
            presses[press.toolID] = restored
        }
        if let parameters = checkpoint.chamber {
            guard let chamber, let restored = makeChamber(chamber, parameters: parameters) else { return nil }
            sealedChamber = restored
        }
        guard let snapshot = makeSurface(presses: presses, chamber: sealedChamber) else { return nil }
        publish(snapshot)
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
        publish(snapshot)
        return true
    }

    mutating func advance(contacts: [UUID: ToolContact], by seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        var updated = presses
        for id in toolIDs {
            guard var press = updated[id] else { continue }
            let contact = contacts[id]
            press.advance(contact: contact?.witness, supportRadius: contact?.supportRadius ?? 0, by: seconds)
            updated[id] = press
        }

        if commit(presses: updated, contacts: contacts, by: seconds) {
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
        _ = commit(presses: releasing, contacts: contacts, by: seconds)
    }

    private mutating func commit(presses updated: [UUID: ImportedLocalMembrane], contacts: [UUID: ToolContact],
                                 by seconds: Double) -> Bool {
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

        if changed || nextChamber?.parameters.amplitude != sealedChamber?.parameters.amplitude {
            guard let snapshot = makeSurface(presses: updated, chamber: nextChamber) else { return false }
            publish(snapshot)
        }
        presses = updated
        self.contacts = contacts
        sealedChamber = nextChamber
        return true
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
        return SurfaceSnapshot(surface: surface, collisionPositions: positions)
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
    }
}
