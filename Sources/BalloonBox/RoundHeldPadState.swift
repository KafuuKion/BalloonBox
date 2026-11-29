import CryptoKit
import Foundation
import simd

/// Payload for the project checkpoint. Its tag only identifies the contact
/// representation. The surrounding project owns its version and container.
struct RoundHeldPadState: Codable, Equatable, Sendable {
    struct Pose: Codable, Equatable, Sendable {
        let origin: SIMD3<Double>
        let orientation: SIMD4<Double>

        init(_ pose: MembranePose) {
            origin = pose.origin
            orientation = pose.rotation.vector
        }

        var value: MembranePose? {
            guard origin.indices.allSatisfy({ Float(origin[$0]).isFinite }),
                  orientation.indices.allSatisfy({ orientation[$0].isFinite }),
                  abs(simd_length_squared(orientation) - 1) <= 8 * Double.ulpOfOne else { return nil }
            return MembranePose(origin: origin, rotation: simd_quatd(vector: orientation))
        }
    }

    struct BaseEdit: Codable, Equatable, Sendable {
        let index: Int
        let position: SIMD3<Float>
        let normal: SIMD3<Float>?

        init(_ edit: ImportedMembraneSurface.VertexEdit) {
            index = edit.index
            position = edit.position
            normal = edit.normal
        }

        var value: ImportedMembraneSurface.VertexEdit { .init(index: index, position: position, normal: normal) }

        var isValid: Bool {
            RoundNormalBodyPairing.outerVertex(forPaired: index) != nil &&
                position.indices.allSatisfy({ position[$0].isFinite }) &&
                (normal.map { n in n.indices.allSatisfy({ n[$0].isFinite }) && simd_length_squared(n) > 0 } ?? true)
        }
    }

    private static let refinedRepresentation = "round-paired-wide-face"
    private static let sourceRepresentation = "round-source-wide-face"

    let representation: String
    let balloonID: UUID
    let toolID: UUID
    let toolSHA256: String
    let anchor: ImportedSurfaceAnchor.Checkpoint
    let balloonPose: Pose
    let solvedToolPose: Pose
    let inward: SIMD3<Double>
    let amplitude: Double
    let baseAtPreparation: [BaseEdit]
    let coarsePressure: [BaseEdit]?
    let pressureSHA256: String
    /// The pad pose a running drag last reached, when it went past `solvedToolPose`.
    /// Older files omit it; their running pose is `solvedToolPose`.
    let runningToolPose: Pose?

    enum Pressure {
        case refined(RoundPadRefinement.Frame)
        case coarse(base: [ImportedMembraneSurface.VertexEdit], corrections: [ImportedMembraneSurface.VertexEdit])
    }

    init(balloonID: UUID, toolID: UUID, anchor: ImportedSurfaceAnchor.Checkpoint, balloonPose: MembranePose,
         solvedToolPose: MembranePose, inward: SIMD3<Double>, amplitude: Double, pressure: Pressure,
         runningToolPose: MembranePose? = nil) {
        self.balloonID = balloonID
        self.toolID = toolID
        toolSHA256 = RoundPadRefinement.widePadSHA256
        self.anchor = anchor
        self.balloonPose = Pose(balloonPose)
        self.solvedToolPose = Pose(solvedToolPose)
        self.inward = inward
        self.amplitude = amplitude
        self.runningToolPose = runningToolPose.map(Pose.init)
        switch pressure {
        case .refined(let frame):
            representation = Self.refinedRepresentation
            baseAtPreparation = frame.basis.sourceEdits.sorted { $0.index < $1.index }.map(BaseEdit.init)
            coarsePressure = nil
            pressureSHA256 = Self.fingerprint(frame)
        case .coarse(let base, let corrections):
            representation = Self.sourceRepresentation
            baseAtPreparation = base.sorted { $0.index < $1.index }.map(BaseEdit.init)
            let pressure = corrections.sorted { $0.index < $1.index }.map(BaseEdit.init)
            coarsePressure = pressure
            pressureSHA256 = Self.fingerprint(base: baseAtPreparation, corrections: pressure)
        }
    }

    var isValid: Bool {
        let correctRepresentation = switch representation {
        case Self.refinedRepresentation: coarsePressure == nil
        case Self.sourceRepresentation: coarsePressure.map { !$0.isEmpty && valid($0) } == true
        default: false
        }
        return correctRepresentation && balloonID != toolID &&
            toolSHA256 == RoundPadRefinement.widePadSHA256 && anchor.isValid && anchor.isEnabled &&
            anchor.geometry.isRoundNormalAsset && balloonPose.value != nil && solvedToolPose.value != nil &&
            (runningToolPose.map { $0.value != nil } ?? true) &&
            inward.indices.allSatisfy({ inward[$0].isFinite }) &&
            abs(simd_length_squared(inward) - 1) <= 16 * Double.ulpOfOne &&
            amplitude.isFinite && amplitude >= 0 &&
            valid(baseAtPreparation) &&
            pressureSHA256.utf8.count == 64 && pressureSHA256.utf8.allSatisfy {
                (48...57).contains($0) || (97...102).contains($0)
            }
    }

    private func valid(_ edits: [BaseEdit]) -> Bool {
        edits.count <= anchor.geometry.vertexCount && edits.allSatisfy {
            $0.isValid && $0.index < anchor.geometry.vertexCount
        } && zip(edits, edits.dropFirst()).allSatisfy { $0.index < $1.index }
    }

    struct Restored: Sendable {
        let frame: RoundPadRefinement.Frame?
        let coarseBase: [ImportedMembraneSurface.VertexEdit]?
        let corrections: [ImportedMembraneSurface.VertexEdit]
        let toolPose: MembranePose
        let runningToolPose: MembranePose?
    }

    @MainActor func restore(balloon: SceneObject, tool: SceneObject, boundAnchor: ImportedSurfaceAnchor)
        async throws -> Restored {
        guard isValid, balloon.id == balloonID, tool.id == toolID, balloon.importedAsBalloon, balloon.fixed,
              !tool.isBalloon, boundAnchor.checkpoint == anchor, balloonPose.value == MembranePose(balloon),
              case .imported(let carrier) = balloon.kind, carrier.isExactRoundNormalCarrier,
              case .imported(let pad) = tool.kind, pad.sceneResource?.sha256 == toolSHA256,
              let source = carrier.photoParts().parts.first, let roles = source.roundNormalHRoles,
              let shell = carrier.rigidContact,
              let padIndex = pad.rigidContact, let bounds = padIndex.nodes.first?.bounds,
              let solved = solvedToolPose.value else { throw SceneDocument.DocumentError.invalidContents }
        let scenePose = MembranePose(balloon)
        let origin = scenePose.local(solved.origin)
        let orientation = scenePose.rotation.inverse * solved.rotation
        let target = scenePose.local(anchor.worldTargetMetres)
        let edits = baseAtPreparation.map(\.value)
        let sourceMesh = source.mesh
        let base = ImportedMembraneSurface(anchor: target, amplitude: 0, supportRadius: 0, edits: edits)
        guard let contact = ImportedFinitePadContact(.init(mesh: padIndex, origin: origin, orientation: orientation)),
              let face = contact.wideFace(alignedWith: inward),
              simd_distance(contact.normal(onFace: face), inward) <= 8 * Double.ulpOfOne else {
            throw SceneDocument.DocumentError.invalidContents
        }
        try Task.checkCancellation()
        if let coarsePressure {
            let corrections = coarsePressure.map(\.value)
            let geometry = ImportedSurfaceForce(modelID: carrier.id, mesh: sourceMesh, index: shell, geometry: anchor.geometry)
            guard Self.fingerprint(base: baseAtPreparation, corrections: coarsePressure) == pressureSHA256,
                  case .compressed(let reproduced, _) = RoundAnchoredPadProjection.solve(mesh: sourceMesh,
                      index: shell, geometry: geometry, pin: anchor, localTarget: target, base: base,
                      pad: contact, inward: inward) else {
                throw SceneDocument.DocumentError.invalidContents
            }
            let prior = Dictionary(uniqueKeysWithValues: edits.map { ($0.index, $0) })
            guard reproduced.edits.filter({ $0 != prior[$0.index] }) == corrections else {
                throw SceneDocument.DocumentError.invalidContents
            }
            return .init(frame: nil, coarseBase: edits, corrections: corrections, toolPose: solved,
                         runningToolPose: runningToolPose?.value)
        }

        let worker = Task.detached(priority: .utility) { () throws -> RoundPadRefinement.Frame in
            try Task.checkCancellation()
            guard simd_length_squared(orientation.imag) <= Double.ulpOfOne,
                  let basis = RoundPadRefinement.prepare(sourceMesh: sourceMesh, surface: base, pin: anchor.source,
                      target: target, center: SIMD3(origin.x, origin.y, 0), padBounds: bounds,
                      side: inward.z < 0 ? 1 : -1, originalRoles: roles),
                  basis.matches(origin: origin, inward: inward),
                  let refined = basis.pressure(at: origin, over: edits, pad: contact),
                  Self.fingerprint(refined) == pressureSHA256 else {
                try Task.checkCancellation()
                throw SceneDocument.DocumentError.invalidContents
            }
            return refined
        }
        let frame = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        return .init(frame: frame, coarseBase: nil, corrections: [], toolPose: solved,
                     runningToolPose: runningToolPose?.value)
    }

    private static func fingerprint(_ frame: RoundPadRefinement.Frame) -> String {
        var digest = SHA256()
        digest.update(data: Data("BalloonBox.round-held-pad.mesh".utf8))
        frame.basis.mesh.indices.withUnsafeBytes { digest.update(bufferPointer: $0) }
        frame.basis.faceSources.withUnsafeBytes { digest.update(bufferPointer: $0) }
        func put(_ bits: UInt32) {
            var value = bits.littleEndian
            withUnsafeBytes(of: &value) { digest.update(bufferPointer: $0) }
        }
        for edit in frame.pressure { Self.write(edit, to: put) }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func fingerprint(base: [BaseEdit], corrections: [BaseEdit]) -> String {
        var digest = SHA256()
        digest.update(data: Data("BalloonBox.round-held-pad.source".utf8))
        func put(_ bits: UInt32) {
            var value = bits.littleEndian
            withUnsafeBytes(of: &value) { digest.update(bufferPointer: $0) }
        }
        for edits in [base, corrections] {
            put(UInt32(edits.count))
            for edit in edits { Self.write(edit.value, to: put) }
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func write(_ edit: ImportedMembraneSurface.VertexEdit, to put: (UInt32) -> Void) {
        put(UInt32(edit.index))
        for lane in 0..<3 { put(edit.position[lane].bitPattern) }
        put(edit.normal == nil ? 0 : 1)
        if let normal = edit.normal {
            for lane in 0..<3 { put(normal[lane].bitPattern) }
        }
    }
}
