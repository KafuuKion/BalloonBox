#if BALLOONBOX_PAIRED_WALL_QA
import CryptoKit
import Foundation
import simd

/// Keeps only accepted poses and the last certified local patch. There is
/// deliberately no predicted route or user-visible arming UI.
struct ObliquePairedWallRuntime {
    typealias Constraint = ObliquePairedWallConstraint
    typealias Geometry = Constraint.Geometry
    typealias Pose = ImportedDoublePressMembrane.ToolContact.Pose
    typealias P = Constraint.P
    struct History: Equatable {
        let admission: [Pose]
        let lastAccepted: Pose
        let positions: [Int:Constraint.F]
        let chartOrigins: [P]
        let issue: PairedWallExperiment.Rejection?
    }

    struct SourceHashes: Codable, Equatable, Sendable {
        let balloon: String
        let chamberTool: String
        let exteriorTool: String

        var isValid: Bool {
            [balloon,chamberTool,exteriorTool].allSatisfy(Self.isDigest)
        }

        static func isDigest(_ value: String) -> Bool {
            value.utf8.count == 64 && value.utf8.allSatisfy {
                (0x30...0x39).contains($0) || (0x61...0x66).contains($0)
            }
        }
    }

    struct Checkpoint: Codable, Equatable, Sendable {
        // Encoded only in the later oblique project version.
        let schema: Int
        let sources: SourceHashes
        let geometrySHA256: String
        let admission: [Pose]
        let lastAccepted: Pose
        let chartOrigins: [P]
        let edits: [ImportedDoublePressMembrane.Checkpoint.JointOpen.Correction]
        let witnesses: [Constraint.Witness?]
        let sharedExteriorWitness: Constraint.Witness?
        let positiveFilmGapM: Double
        let supportRadius: Double

        var isValid: Bool {
            schema == 1 && sources.isValid && SourceHashes.isDigest(geometrySHA256) &&
                admission.count == 2 && admission.allSatisfy(\.isValid) && lastAccepted.isValid &&
                lastAccepted.orientation == admission[1].orientation && chartOrigins.count <= 2 &&
                chartOrigins.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite } &&
                !edits.isEmpty && edits.allSatisfy(\.isValid) &&
                zip(edits,edits.dropFirst()).allSatisfy { $0.vertex < $1.vertex } &&
                witnesses.count == 2 && witnesses.contains(where: { $0 != nil }) &&
                positiveFilmGapM.isFinite && positiveFilmGapM > 0 &&
                supportRadius.isFinite && supportRadius > 0
        }
    }

    enum CheckpointError: Error, Equatable {
        case missingSourceIdentity, unsupportedState, sourceMismatch, invalidRecord, invalidGeometry
    }

    private let chamber: DonutAirChamber
    private let mesh: PhotoMesh
    private let shell: ImportedRigidContact
    private let original: [Geometry]
    private let admission: [Pose]
    private var activeChart: Constraint
    private var chartOrigins: [P] = []
    private var lastAccepted: Pose
    private let sourceHashes: SourceHashes?
    private let geometrySHA256: String?
    private(set) var step: Constraint.Step?

    init(chamber: DonutAirChamber, mesh: PhotoMesh, shell: ImportedRigidContact, tools: [Geometry],
         sourceHashes: SourceHashes? = nil) throws {
        guard tools.count==2 else {throw Constraint.Failure.unreachablePose}
        self.chamber=chamber; self.mesh=mesh; self.shell=shell; original=tools
        if let sourceHashes, !sourceHashes.isValid { throw CheckpointError.missingSourceIdentity }
        self.sourceHashes=sourceHashes
        geometrySHA256=sourceHashes.map { _ in Self.geometryDigest(mesh:mesh, shell:shell, tools:tools.map(\.mesh)) }
        admission=tools.map(Self.pose)
        lastAccepted=admission[1]
        // Actual initial placement is checked with unmodified rigid triangles.
        // The fixed inner footprint alone certifies true chamber occupancy.
        activeChart=try .init(chamber:chamber,mesh:mesh,shell:shell,inner:tools[0],outer:tools[1],contactNeighborhood:[])
        guard activeChart.exteriorStartsBeyondSource else {throw Constraint.Failure.unreachablePose}
    }

    func history(issue: PairedWallExperiment.Rejection?) -> History {
        .init(admission:admission,lastAccepted:lastAccepted,positions:step?.positions ?? [:],
              chartOrigins:chartOrigins,issue:issue)
    }

    mutating func advance(to tools: [Geometry], otherTools: [Geometry] = []) throws {
        guard tools.count==2, Self.pose(tools[0])==admission[0],
              tools[1].orientation.vector==admission[1].orientation,
              zip(tools,original).allSatisfy({actual,pinned in
                  actual.mesh.triangles.count==pinned.mesh.triangles.count &&
                      actual.mesh.triangles.indices.allSatisfy { i in
                          let a=actual.mesh[i], b=pinned.mesh[i]
                          return a.a==b.a && a.b==b.b && a.c==b.c
                      }
              }) else {throw Constraint.Failure.unreachablePose}
        let pose=Self.pose(tools[1])
        if pose==lastAccepted { return }
        let loaded=step.map { !$0.positions.isEmpty } ?? false
        if !loaded {
            do {
                try activeChart.verifyUnloaded(exterior:pose.origin)
                lastAccepted=pose
                return
            } catch Constraint.Failure.crossedShell {
                // The real rigid contact crossed only in the original
                // surface. Try the composed, not-yet-published wall instead.
            }
        }
        let start = lastAccepted.origin
        let sideways = pose.origin.x != start.x || pose.origin.y != start.y
        let insideCurrentChart = activeChart.containsContactChart(exterior: pose.origin)
        if sideways, !insideCurrentChart, let held = step, !held.positions.isEmpty,
           let rest = try? activeChart.unloadBeyondContactChart(from: start, to: pose.origin,
               positions: held.positions, otherTools: otherTools) {
            step = rest
            lastAccepted = pose
            return
        }
        var candidate=activeChart
        var candidateOrigins=chartOrigins
        if !insideCurrentChart {
            // Bound only the genuine new cap and retained accepted cap; the
            // earlier approach is never used as a fictitious contact patch.
            candidateOrigins=loaded ? [lastAccepted.origin,pose.origin]:[pose.origin]
            candidate=try .init(chamber:chamber,mesh:mesh,shell:shell,
                inner:original[0],outer:original[1],contactNeighborhood:candidateOrigins)
        }
        let accepted=try candidate.step(exterior:pose.origin)
        if loaded && accepted.positions.isEmpty {
            guard accepted.witness.allSatisfy({ $0 == nil }), let held = step
            else { throw Constraint.Failure.unloadedContinuationUnavailable }
            if !sideways {
                // Preserve the existing proven straight release.
                guard pose.origin.z > start.z else { throw Constraint.Failure.unloadedContinuationUnavailable }
                try candidate.verifyUnloaded(exterior: pose.origin)
            } else {
                try candidate.verifySideWithdrawal(from: start, to: pose.origin, positions: held.positions,
                                                   otherTools: otherTools)
            }
        }
        activeChart=candidate
        chartOrigins=candidateOrigins
        step=accepted
        lastAccepted=pose
    }


    func checkpoint(collisionPositions: [Int:Constraint.F], issue: PairedWallExperiment.Rejection?) throws -> Checkpoint {
        guard let sourceHashes, let geometrySHA256 else { throw CheckpointError.missingSourceIdentity }
        // The first format supports certified, currently published contact.
        // A rejected step or a never-solved/rest trial supplies no held record.
        guard issue==nil, let step, !step.positions.isEmpty, step.positions==collisionPositions,
              step.witness.contains(where: { $0 != nil }) else { throw CheckpointError.unsupportedState }
        let edits=step.positions.sorted { $0.key < $1.key }.map {
            ImportedDoublePressMembrane.Checkpoint.JointOpen.Correction(vertex:$0.key,position:$0.value)
        }
        return .init(schema:1,sources:sourceHashes,geometrySHA256:geometrySHA256,admission:admission,
            lastAccepted:lastAccepted,chartOrigins:chartOrigins,edits:edits,witnesses:step.witness,
            sharedExteriorWitness:step.sharedExteriorWitness,positiveFilmGapM:step.positiveFilmGapM,
            supportRadius:step.supportRadius)
    }

    init(restoring saved: Checkpoint, chamber: DonutAirChamber, mesh: PhotoMesh,
         shell: ImportedRigidContact, toolMeshes: [ImportedRigidContact], sourceHashes: SourceHashes) throws {
        guard saved.isValid, toolMeshes.count == 2,
              saved.edits.last.map({ $0.vertex < mesh.positions.count }) == true
        else { throw CheckpointError.invalidRecord }
        guard saved.sources==sourceHashes else { throw CheckpointError.sourceMismatch }
        let tools=zip(toolMeshes,saved.admission).map { mesh,pose in
            Geometry(mesh:mesh,origin:pose.origin,orientation:pose.rotation)
        }
        try self.init(chamber:chamber,mesh:mesh,shell:shell,tools:tools,sourceHashes:sourceHashes)
        guard geometrySHA256==saved.geometrySHA256 else { throw CheckpointError.sourceMismatch }
        let restoredChart=try Constraint(chamber:chamber,mesh:mesh,shell:shell,inner:tools[0],outer:tools[1],
                                         contactNeighborhood:saved.chartOrigins)
        let decoded=Constraint.Step(positions:Dictionary(uniqueKeysWithValues:saved.edits.map { ($0.vertex,$0.position) }),
            witness:saved.witnesses,sharedExteriorWitness:saved.sharedExteriorWitness,
            positiveFilmGapM:saved.positiveFilmGapM,supportRadius:saved.supportRadius)
        // Validate a fresh solution against the archive. Install the decoded
        // positions and witnesses, never a different re-solved appearance.
        let proof=try restoredChart.step(exterior:saved.lastAccepted.origin)
        guard proof==decoded else { throw CheckpointError.invalidGeometry }
        activeChart=restoredChart
        chartOrigins=saved.chartOrigins
        lastAccepted=saved.lastAccepted
        step=decoded
    }

    func acceptedTools() -> [Geometry] {
        [original[0],.init(mesh:original[1].mesh,origin:lastAccepted.origin,orientation:lastAccepted.rotation)]
    }

    private static func geometryDigest(mesh: PhotoMesh, shell: ImportedRigidContact,
                                       tools: [ImportedRigidContact]) -> String {
        var digest=SHA256()
        digest.update(data:Data("BalloonBox.ObliqueWall.geometry.v1".utf8))
        // Stable little-endian scalar data. No padding or asset bytes are saved.
        var block:[UInt64]=[]
        block.reserveCapacity(8192)
        func append(_ bits: UInt64) {
            block.append(bits.littleEndian)
            if block.count==8192 {
                block.withUnsafeBytes { digest.update(bufferPointer:$0) }
                block.removeAll(keepingCapacity:true)
            }
        }
        append(UInt64(mesh.positions.count))
        append(UInt64(mesh.indices.count))
        append(mesh.reversesWinding ? 1 : 0)
        for p in mesh.positions {
            append(UInt64(p.x.bitPattern)); append(UInt64(p.y.bitPattern)); append(UInt64(p.z.bitPattern))
        }
        for index in mesh.indices { append(UInt64(index)) }
        for solid in [shell]+tools {
            append(UInt64(solid.triangles.count))
            for i in solid.triangles.indices {
                append(solid.triangles[i].isClosedPlacementFace ? 1 : 0)
                let t=solid[i]
                for p in [t.a,t.b,t.c] {
                    append(p.x.bitPattern); append(p.y.bitPattern); append(p.z.bitPattern)
                }
            }
        }
        block.withUnsafeBytes { digest.update(bufferPointer:$0) }
        return digest.finalize().map { String(format:"%02x",$0) }.joined()
    }

    private static func pose(_ g:Geometry) -> Pose { .init(origin:g.origin,orientation:g.orientation.vector) }
}
#endif
