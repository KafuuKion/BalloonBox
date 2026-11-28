#if BALLOONBOX_PAIRED_WALL_QA
import Foundation
import simd

/// One QA-only offscreen signed writer/open path through production SceneState.
@MainActor
enum PairedWallNativeCheck {
    private typealias P = SIMD3<Float>
    private typealias Trial = ImportedDoublePressMembrane
    private struct Pose: Decodable {
        let stage: String
        let chamber_fixed_center_m: [Double]
        let exterior_fixed_center_m: [Double]
    }
    private struct Inputs: Decodable { let fixtures: [Pose] }
    private struct Reference: Codable {
        let writerPID: Int32
        let balloon: UUID
        let tools: [UUID]
        let firstHeld: Trial.Checkpoint
        let withdrawals: [Trial.Checkpoint]
    }
    static func run(donut: URL, inputs: URL, output: URL, phase: String) async throws {
        let manifest = try JSONDecoder().decode(Inputs.self, from: Data(contentsOf: inputs.appendingPathComponent("ClampPoses.json")))
        try OffscreenCheck.require(manifest.fixtures.map(\.stage) == ["01-both-clear","02-both-touch","03-inside-withdrawn","04-outside-withdrawn"],
                                   "exact opposed fixture")
        let base: P = [0,1.15,0]
        func p(_ v: [Double]) -> P { base + .init(Float(v[0]),Float(v[1]),Float(v[2])) }
        let points = manifest.fixtures.map { [p($0.chamber_fixed_center_m),p($0.exterior_fixed_center_m)] }
        let tip: Float = 0.00004
        let held = [points[1][0]+P(0,0,tip),points[1][1]-P(0,0,tip)]
        let rest = [points[2][0],points[3][1]]
        let file = output.appendingPathComponent("held-V17.balloonbox.json")
        let referenceFile = output.appendingPathComponent("continuation.json")
        let originalJaw = inputs.appendingPathComponent("ChamberJaw.usdz")
        // Only a disposable, exact 1.8 KB copy, for the controlled missing-asset case.
        let disposableJaw = output.appendingPathComponent("DisposableChamberJaw.usdz")
        func put(_ scene: SceneState, _ tools: [UUID], _ positions:[P]) {
            for (id, pos) in zip(tools,positions) { scene.setPosition(pos,for:id) }
        }
        func trial(_ scene: SceneState,_ id: UUID) throws -> Trial {
            try OffscreenCheck.value(scene.doublePressPrototype(for:id), "paired runtime")
        }
        func step(_ scene: SceneState,_ balloon: UUID,_ tools: [UUID],_ pose:[P]) throws {
            put(scene,tools,pose)
            scene.advance(by:1.0/120)
            let model=try trial(scene,balloon)
            try OffscreenCheck.require(!scene.isPaused && model.pairedWallIssue==nil &&
                                       (model.pairedWallClearance ?? 0)>0,"accepted product SceneState step")
        }
        func branch(_ scene:SceneState,_ balloon:UUID,_ tools:[UUID],_ first:Int) throws -> Trial.Checkpoint {
            var moved=held
            for k in 1...54 {
                moved[first]=held[first]+(rest[first]-held[first])*min(1,Float(k)/18)
                try step(scene,balloon,tools,moved)
            }
            let result=try trial(scene,balloon)
            try OffscreenCheck.require(result.finiteFaceContacts[tools[first]]==nil &&
                                       result.finiteFaceContacts[tools[1-first]] != nil &&
                                       scene.workspaceObject(tools[1-first])?.position==held[1-first],"independent finite withdrawal")
            return result.checkpoint
        }
        if phase=="write" {
            try FileManager.default.copyItem(at:originalJaw,to:disposableJaw)
            let scene = SceneState()
            scene.isPaused = true
            if let primitive = scene.selectedObject { scene.setPosition([2,1,0], for: primitive.id) }
            let balloon = try await scene.importModel(from: donut, asBalloon: true)
            let inner = try await scene.importModel(from: disposableJaw)
            let outer = try await scene.importModel(from: inputs.appendingPathComponent("ExteriorJaw.usdz"))
            let tools=[inner,outer]
            scene.setPosition(base, for: balloon)
            scene.setImportedMembrane(true, for: balloon)
            let clear=points[0]
            put(scene,tools,clear)
            let reason=scene.configurePairedWallExperiment(for:balloon,chamberTool:inner,exteriorTool:outer)
            try OffscreenCheck.require(reason==nil,"real paired arm")
            scene.isPaused=false
            for i in 1...24 {
                let t=Float(i)/24
                try step(scene,balloon,tools,zip(clear,held).map{$0+($1-$0)*t})
            }
            for _ in 0..<12 {try step(scene,balloon,tools,held)}
            scene.isPaused=true
            let atSave=try trial(scene,balloon)
            let doc=try scene.makeDocument(includingCheckpoint:true)
            try OffscreenCheck.require(doc.version==17 && doc.isPaused && atSave.finiteFaceContacts.count==2,"real V17 held save")
            try doc.write(to:file)
            let saved=scene.historyState(), camera=scene.editorCamera
            scene.isPaused=false
            try step(scene,balloon,tools,held)
            let first=try trial(scene,balloon).checkpoint
            var branches:[Trial.Checkpoint]=[]
            for direction in [0,1] {
                scene.restoreHistory(saved,camera:camera)
                let affected=scene.revalidatePlacementAfterHistoryRestore()
                scene.finishHistoryRestore(saved,requestedPause:false,placementBlocked:!affected.isEmpty)
                branches.append(try branch(scene,balloon,tools,direction))
            }
            let e=JSONEncoder(); e.outputFormatting=[.sortedKeys]
            try e.encode(Reference(writerPID:ProcessInfo.processInfo.processIdentifier,balloon:balloon,tools:tools,
                                   firstHeld:first,withdrawals:branches)).write(to:referenceFile,options:.atomic)
        } else {
            let expected=try JSONDecoder().decode(Reference.self,from:Data(contentsOf:referenceFile))
            try OffscreenCheck.require(expected.writerPID != ProcessInfo.processInfo.processIdentifier,"fresh read process")
            let doc=try SceneDocument.read(from:file)
            let balloon=expected.balloon, tools=expected.tools
            let payload=doc.checkpoint?.importedDoublePresses?.first(where:{$0.objectID==balloon})?.state
            let scene=SceneState()
            try await scene.open(doc)
            let restored=try trial(scene,balloon)
            try OffscreenCheck.require(doc.version==17 && scene.isPaused && restored.checkpoint==payload &&
                                       restored.finiteFaceContacts.count==2 && scene.workspaceObject(balloon)?.position==base &&
                                       tools.indices.allSatisfy{scene.workspaceObject(tools[$0])?.position==held[$0]},
                                       "held mesh and both exact tool poses reopen paused")
            let saved=scene.historyState(), camera=scene.editorCamera
            scene.isPaused=false
            try step(scene,balloon,tools,held)
            let first=try trial(scene,balloon).checkpoint
            try OffscreenCheck.require(first==expected.firstHeld,"first native legal step identical")
            for direction in [0,1] {
                scene.restoreHistory(saved,camera:camera)
                let affected=scene.revalidatePlacementAfterHistoryRestore()
                scene.finishHistoryRestore(saved,requestedPause:false,placementBlocked:!affected.isEmpty)
                let withdrawn=try branch(scene,balloon,tools,direction)
                try OffscreenCheck.require(withdrawn==expected.withdrawals[direction],"cold release branch identical")
            }
            // The original was never modified. Only remove the test-owned copied asset after hash verification.
            let required = "06e9dddb878686b48631ae9b11bf3d2e603fdea3e3b46c999299384258409251"
            let originalSHA = try await SceneDocument.Resource.fingerprint(of: originalJaw)
            let copySHA = try await SceneDocument.Resource.fingerprint(of: disposableJaw)
            try OffscreenCheck.require(originalSHA==required && copySHA==required &&
                                       originalJaw.resolvingSymlinksInPath() != disposableJaw.resolvingSymlinksInPath(),
                                       "disposable exact duplicate only")
            try FileManager.default.removeItem(at:disposableJaw)
            let waiting=SceneState()
            try await waiting.open(doc)
            waiting.isPaused=false
            let retained=try waiting.makeDocument(includingCheckpoint:true)
            try OffscreenCheck.require(waiting.isPaused && waiting.physicsResumeBlockers.map(\.id).contains(tools[0]) &&
                                       retained.version==17 && retained.checkpoint?.importedDoublePresses?.first?.state==payload,
                                       "missing exact tool pauses and can re-save full original state")
            try await waiting.relinkResource(id:tools[0],to:originalJaw)
            let relinked=try trial(waiting,balloon)
            try OffscreenCheck.require(waiting.isPaused && waiting.physicsResumeBlockers.isEmpty &&
                                       relinked.checkpoint==payload && relinked.finiteFaceContacts.count==2,"exact relink restores paused state")
            waiting.isPaused=false
            try step(waiting,balloon,tools,held)
            let afterRelink=try trial(waiting,balloon).checkpoint
            try OffscreenCheck.require(afterRelink==expected.firstHeld,"relinked first step unchanged")
            let result=["nativeSceneDocumentV17":true,"freshRead":true,"heldResume":true,"bothWithdrawing":true,
                        "missingPreserves":true,"exactRelink":true]
            try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys])
                .write(to:output.appendingPathComponent("paired-scene-cold.json"),options:.atomic)
        }
    }
}
#endif
