#if BALLOONBOX_PAIRED_WALL_QA
import simd

/// Keeps only accepted poses and the last certified local patch. There is
/// deliberately no predicted route, file carrier, or user-visible arming UI.
struct ObliquePairedWallRuntime {
    typealias Constraint = ObliquePairedWallConstraint
    typealias Geometry = Constraint.Geometry
    typealias Pose = ImportedDoublePressMembrane.ToolContact.Pose
    typealias P = Constraint.P
    struct History: Equatable {
        let admission: [Pose]
        let lastAccepted: Pose
        let positions: [Int:Constraint.F]
        let issue: PairedWallExperiment.Rejection?
    }

    private let chamber: DonutAirChamber
    private let mesh: PhotoMesh
    private let shell: ImportedRigidContact
    private let original: [Geometry]
    private let admission: [Pose]
    private var activeChart: Constraint
    private var lastAccepted: Pose
    private(set) var step: Constraint.Step?

    init(chamber: DonutAirChamber, mesh: PhotoMesh, shell: ImportedRigidContact, tools: [Geometry]) throws {
        guard tools.count==2 else {throw Constraint.Failure.unreachablePose}
        self.chamber=chamber; self.mesh=mesh; self.shell=shell; original=tools
        admission=tools.map(Self.pose)
        lastAccepted=admission[1]
        // Actual initial placement is checked with unmodified rigid triangles.
        // The fixed inner footprint alone certifies true chamber occupancy.
        activeChart=try .init(chamber:chamber,mesh:mesh,shell:shell,inner:tools[0],outer:tools[1],contactNeighborhood:[])
        guard activeChart.exteriorStartsBeyondSource else {throw Constraint.Failure.unreachablePose}
    }

    func history(issue: PairedWallExperiment.Rejection?) -> History {
        .init(admission:admission,lastAccepted:lastAccepted,positions:step?.positions ?? [:],issue:issue)
    }

    mutating func advance(to tools:[Geometry]) throws {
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
        var candidate=activeChart
        if !candidate.containsContactChart(exterior:pose.origin) {
            // Bound only the genuine new cap and retained accepted cap; the
            // earlier approach is never used as a fictitious contact patch.
            let neighborhood=loaded ? [lastAccepted.origin,pose.origin]:[pose.origin]
            candidate=try .init(chamber:chamber,mesh:mesh,shell:shell,
                inner:original[0],outer:original[1],contactNeighborhood:neighborhood)
        }
        let accepted=try candidate.step(exterior:pose.origin)
        if loaded && accepted.positions.isEmpty {
            // Clear the edited wall only after a straight pull away from the
            // same cap footprint has reached an unstrained, valid geometry.
            guard pose.origin.x == lastAccepted.origin.x, pose.origin.y == lastAccepted.origin.y,
                  pose.origin.z > lastAccepted.origin.z, accepted.witness.allSatisfy({ $0 == nil })
            else { throw Constraint.Failure.unloadedContinuationUnavailable }
            try candidate.verifyUnloaded(exterior: pose.origin)
        }
        activeChart=candidate
        step=accepted
        lastAccepted=pose
    }

    private static func pose(_ g:Geometry) -> Pose { .init(origin:g.origin,orientation:g.orientation.vector) }
}
#endif
