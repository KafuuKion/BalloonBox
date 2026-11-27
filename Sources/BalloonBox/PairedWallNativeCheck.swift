#if BALLOONBOX_PAIRED_WALL_QA
import Foundation
import simd

/// One QA-only no-window use of the existing SceneState workflow.
@MainActor
enum PairedWallNativeCheck {
    private typealias P = SIMD3<Float>
    private struct Pose: Decodable {
        let stage: String
        let chamber_fixed_center_m: [Double]
        let exterior_fixed_center_m: [Double]
    }
    private struct Inputs: Decodable { let fixtures: [Pose] }
    static func run(donut: URL, inputs: URL, output: URL) async throws {
        var rows: [String: Any] = [:]
        let manifest = try JSONDecoder().decode(Inputs.self, from: Data(contentsOf: inputs.appendingPathComponent("ClampPoses.json")))
        try OffscreenCheck.require(manifest.fixtures.map(\.stage) == ["01-both-clear","02-both-touch","03-inside-withdrawn","04-outside-withdrawn"],
                                   "exact opposed fixture")
        func position(_ v: [Double]) -> P { .init(Float(v[0]),Float(v[1]),Float(v[2])) }
        let base: P = [0,1.15,0]
        let points = manifest.fixtures.map { [base + position($0.chamber_fixed_center_m),base + position($0.exterior_fixed_center_m)] }
        let scene = SceneState()
        scene.isPaused = true
        if let primitive = scene.selectedObject { scene.setPosition([2,1,0], for: primitive.id) }
        let balloon = try await scene.importModel(from: donut, asBalloon: true)
        let inner = try await scene.importModel(from: inputs.appendingPathComponent("ChamberJaw.usdz"))
        let outer = try await scene.importModel(from: inputs.appendingPathComponent("ExteriorJaw.usdz"))
        scene.setPosition(base, for: balloon)
        scene.setImportedMembrane(true, for: balloon)
        func put(_ pose:[P]) {
            scene.setPosition(pose[0],for:inner); scene.setPosition(pose[1],for:outer)
        }
        func trial() throws -> ImportedDoublePressMembrane {
            try OffscreenCheck.value(scene.doublePressPrototype(for:balloon), "paired runtime")
        }
        let clear=points[0]
        put(clear)
        let reason=scene.configurePairedWallExperiment(for:balloon,chamberTool:inner,exteriorTool:outer)
        try OffscreenCheck.require(reason==nil, "explicit paired arm: \(String(describing:reason))")
        try OffscreenCheck.require(scene.revalidatePlacementAfterHistoryRestore().isEmpty, "actual dual clear")
        scene.isPaused=false
        try OffscreenCheck.require(!scene.isPaused, "actual resume")
        // An unsupported off-axis approach while both tools are genuinely
        // clear should soft-pause rather than invent a penetration highlight.
        var offAxis=clear
        offAxis[0].x=offAxis[0].x.nextUp
        put(offAxis)
        scene.advance(by:1.0/120)
        let offAxisStatus=try trial().pairedWallIssue
        try OffscreenCheck.require(scene.isPaused && scene.placementPenetrationIDs.isEmpty && offAxisStatus == .unsupportedPose,
                                   "soft pause, distinct issue, no false highlight")
        rows["unsupportedSoftPauseWithoutFalsePenetration"] = true
        put(clear)
        scene.isPaused=false
        let p: Float = 0.00004
        let held=[points[1][0]+P(0,0,p),points[1][1]-P(0,0,p)]
        func step(_ pose:[P]) throws {
            put(pose); scene.advance(by:1.0/120)
            let model=try trial()
            try OffscreenCheck.require(!scene.isPaused && model.pairedWallIssue==nil &&
                                       (model.pairedWallClearance ?? 0)>0,"actual accepted SceneState step")
        }
        for i in 1...24 {
            let t=Float(i)/24
            try step(zip(clear,held).map { $0+($1-$0)*t })
        }
        for _ in 0..<12 { try step(held) }
        let both=try trial(), support=both.finiteFaceContacts
        try OffscreenCheck.require((support[inner]?.contact.normal.z ?? 0) > 0 &&
                                   (support[outer]?.contact.normal.z ?? 0) < 0 &&
                                   scene.workspaceObject(balloon)?.position==base,"two-sided finite hold at fixed pivot")
        try OffscreenCheck.require(scene.importedMembraneSurfaces[balloon] == both.surface,
                                   "real renderer feed is the accepted collision geometry")
        scene.isPaused=true
        scene.advance(by:1)
        let frozen=try trial()
        try OffscreenCheck.require(frozen.collisionPositions==both.collisionPositions,"paused geometry unchanged")
        rows["pausePreservesAcceptedMesh"] = true
        do {
            _=try scene.makeDocument(includingCheckpoint:true)
            rows["declinesObsoleteCheckpoint"] = false
        } catch { rows["declinesObsoleteCheckpoint"] = true }
        try OffscreenCheck.require(rows["declinesObsoleteCheckpoint"] as? Bool == true,"no unsupported file write")
        let saved=scene.historyState(), camera=scene.editorCamera
        let rest=[points[2][0],points[3][1]]
        var withdrawals:[String]=[]
        for i in [0,1] {
            scene.restoreHistory(saved,camera:camera)
            let affected=scene.revalidatePlacementAfterHistoryRestore()
            scene.finishHistoryRestore(saved,requestedPause:false,placementBlocked:!affected.isEmpty)
            var poses=held
            for k in 1...54 {
                poses[i]=held[i]+(rest[i]-held[i])*min(1,Float(k)/18)
                try step(poses)
            }
            let one=try trial().finiteFaceContacts
            let gone=i==0 ? inner:outer, remaining=i==0 ? outer:inner
            try OffscreenCheck.require(one[gone]==nil && one[remaining] != nil &&
                                       scene.workspaceObject(remaining)?.position==held[1-i],"independent true withdrawal")
            for k in 1...144 {
                poses[1-i]=held[1-i]+(rest[1-i]-held[1-i])*min(1,Float(k)/18)
                try step(poses)
            }
            let final=try trial()
            try OffscreenCheck.require(final.finiteFaceContacts.isEmpty && final.collisionPositions.isEmpty,
                                       "ordinary unload returns to real source")
            withdrawals.append(i==0 ? "chamber":"exterior")
        }
        rows["withdrawals"]=withdrawals
        rows["actualSceneState"]=true
        let data=try JSONSerialization.data(withJSONObject:rows,options:[.prettyPrinted,.sortedKeys])
        try data.write(to:output,options:.atomic)
    }
}
#endif
