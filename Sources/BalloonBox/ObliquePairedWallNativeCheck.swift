#if BALLOONBOX_PAIRED_WALL_QA
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

/// Offscreen replay of the paired support, then optionally the original
/// unpaired sample and a separate lift to verified clearance.
@MainActor
enum ObliquePairedWallNativeCheck {
    private typealias F = SIMD3<Float>
    private typealias P = SIMD3<Double>
    private struct Poses: Decodable {
        struct Pose: Decodable { let stage: String; let inside_center_m:[Double]; let outside_center_m:[Double] }
        let stages:[Pose]
    }
    private struct Slide: Decodable {
        struct Support: Decodable { let frac:Double; let actual_outer_support_world_m:[Double] }
        let start_contact:Support
        let moved_contact_still_paired_but_old_contact_released:Support
        let first_clearly_unpaired_sample:Support?
    }
    private struct Report: Encodable {
        let oldAuthoredSupportOutsideNewCap: Bool
        let newClippedExteriorSourceFace: Int
        let newClippedExteriorWitnessM: [Double]
        let actualInnerNormal: [Double]
        let actualOuterNormal: [Double]
        let filmGapM: Double
        let sceneEdits: Int
        let retainedBothToolsAndBalloon: Bool
        let projectVersion: Int
    }
    private struct UnpairedReport: Encodable {
        let sourceTimecode: Double
        let exteriorSourceFace: Int
        let exteriorNormal: [Double]
        let independentInnerContact: Bool
        let publishedEdits: Int
        let placementCrossings: Int
        let projectVersion: Int
    }
    private struct ReleaseReport: Encodable {
        let firstClearPoseM: [Double]
        let finalExteriorClearanceM: Double
        let publishedEdits: Int
        let rejectsPortableSaveWhileArmed: Bool
    }
    private struct StepEvidence: Codable, Equatable {
        let objectPoses: [F]
        let lastAccepted: ImportedDoublePressMembrane.ToolContact.Pose
        let chartOrigins: [P]
        let edits: [ImportedDoublePressMembrane.Checkpoint.JointOpen.Correction]
        let witnesses: [ObliquePairedWallConstraint.Witness?]
        let shared: ObliquePairedWallConstraint.Witness?
        let clearance: Double?

        @MainActor init(_ scene:SceneState, balloon:UUID, tools:[UUID]) throws {
            let model=try OffscreenCheck.value(scene.doublePressPrototype(for:balloon),"continued oblique model")
            let history=try OffscreenCheck.value(model.obliqueHistory,"continued oblique state")
            let surface=scene.importedMembraneSurfaces[balloon]?.edits ?? []
            try OffscreenCheck.require(surface.count==model.collisionPositions.count &&
                surface.allSatisfy { model.collisionPositions[$0.index]==$0.position }, "display matches solved positions")
            objectPoses=try ([balloon]+tools).map { try OffscreenCheck.value(scene.workspaceObject($0)?.position,"retained pose") }
            lastAccepted=history.lastAccepted
            chartOrigins=history.chartOrigins
            edits=surface.map { .init(vertex:$0.index,position:$0.position) }
            witnesses=model.obliqueWitnesses ?? []
            shared=model.obliqueSharedExteriorWitness
            clearance=model.obliqueClearance
        }
    }

    private struct ProjectReference: Codable {
        let writerPID:Int32
        let balloon:UUID
        let inner:UUID
        let outer:UUID
        let bNext:F
        let bFirst:StepEvidence
        let cNext:F
        let cFirst:StepEvidence
        let cLiftContinuation:[F]
        let cWithdrawn:F
        let cFinal:StepEvidence
        let actors: ActorEvidence?
        let cPressedNext: F?
        let cPressedFirst: StepEvidence?
    }

    struct ActorInputs {
        let project: URL
        let alicia: URL
        let twist: URL
    }

    private struct ActorEvidence: Codable {
        let alicia: UUID
        let twist: UUID
        let initialTwistSteps: Int
        let heldAliciaSteps: Int
        let heldTwistSteps: Int
        let aliciaMeshSHA256: String
    }

    private static func vec(_ a:[Double])->P { P(a[0],a[1],a[2]) }
    private static func arr(_ a:P)->[Double] { [a.x,a.y,a.z] }

    static func run(donut:URL, inputs:URL, slideFolder:URL, output:URL,
                    continueToRelease:Bool = false, writeProjectProof:Bool = false,
                    actorInputs: ActorInputs? = nil) async throws {
        let data=try Data(contentsOf:inputs.appendingPathComponent("ObliquePoses.json"))
        let stage=try JSONDecoder().decode(Poses.self,from:data).stages
        try OffscreenCheck.require(stage.map(\.stage)==["01-oblique-clear","02-partial-conformal-near-contact","03-oblique-withdrawn"],
            "exact oblique fixture")
        let input=try JSONDecoder().decode(Slide.self,from:Data(contentsOf:slideFolder.appendingPathComponent("SlideReference.json")))
        let animation=try String(contentsOf:slideFolder.appendingPathComponent("Slide-On-Original-Contact.usda"),encoding:.utf8)
        let keys=animation.split(separator:"\n").compactMap { line -> (Double,P)? in
            let fields=line.split(whereSeparator:{$0==":" || $0=="(" || $0==")" || $0==","})
                .map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
            guard fields.count==4, let t=Double(fields[0]), let x=Double(fields[1]),
                  let y=Double(fields[2]), let z=Double(fields[3]),
                  [t,x,y,z].allSatisfy(\.isFinite) else {return nil}
            return (t,P(x,y,z))
        }
        guard keys.count>1, keys.first?.0==0, let last=keys.last,
              zip(keys,keys.dropFirst()).allSatisfy({$0.0<$1.0}) else {
            throw OffscreenCheck(step:"authored USD finite translation time samples")
        }
        let endpoint=input.moved_contact_still_paired_but_old_contact_released.frac*last.0
        let scene=SceneState()
        scene.isPaused=true
        if let primitive=scene.selectedObject { scene.setPosition([2,1,0],for:primitive.id) }
        let balloon=try await scene.importModel(from:donut,asBalloon:true)
        let originalInner=inputs.appendingPathComponent("ChamberContouredJaw.usdz")
        let innerURL=writeProjectProof ? output.appendingPathComponent("DisposableChamberContouredJaw.usdz") : originalInner
        if writeProjectProof { try FileManager.default.copyItem(at:originalInner,to:innerURL) }
        let inner=try await scene.importModel(from:innerURL)
        let outer=try await scene.importModel(from:inputs.appendingPathComponent("ExteriorContouredJaw.usdz"))
        let base:F=[0,1.15,0]
        let clear=vec(stage[0].outside_center_m), near=vec(stage[1].outside_center_m)
        let innerPose=base+F(vec(stage[0].inside_center_m))
        scene.setPosition(base,for:balloon)
        scene.setImportedMembrane(true,for:balloon)
        scene.setPosition(innerPose,for:inner)
        scene.setPosition(base+F(clear),for:outer)
        let photo = PhotoBackground()
        let actors: ActorEvidence?
        if let actorInputs { actors = try await installActors(actorInputs, in: scene, photo: photo) }
        else { actors = nil }
        let rejected=scene.configureObliqueWallExperiment(for:balloon,chamberTool:inner,exteriorTool:outer)
        guard rejected==nil else {throw OffscreenCheck(step:"real paused oblique admission: \(String(describing:rejected))")}
        _ = try requiresSaveRefusal(scene)
        scene.isPaused=false

        func move(_ point:P, label:String) throws -> ImportedDoublePressMembrane {
            let to=base+F(point)
            return try moveAbsolute(scene,balloon:balloon,outer:outer,to:to,label:label)
        }
        for i in 1...16 {
            let w=Double(i)/16
            let model=try move(clear+w*(near-clear),label:"original unloaded \(i)")
            try OffscreenCheck.require(model.collisionPositions.isEmpty && model.finiteFaceContacts.isEmpty,
                "authored positive-clearance positions do not load")
        }
        let extra=0.0025*(near-clear)
        for t in [0.000125,0.00025,0.0005,0.001,0.002,0.0025] {
            _=try move(near+t*(near-clear),label:"short same-direction ingress \(t)")
        }
        func travel(_ time:Double)->P {
            for (a,b) in zip(keys,keys.dropFirst()) where time<=b.0 {
                return a.1+(b.1-a.1)*((time-a.0)/(b.0-a.0))
            }
            return last.1
        }
        // Continuation follows the exact authored lateral/support path.
        // Carry only the signed downward preload already established by
        // the original short ingress, not the original shallow clear pose.
        let down=P(0,0,extra.z), subdivisions=72.0
        var solved:ImportedDoublePressMembrane?=nil
        for t in (0...Int(subdivisions)).map({Double($0)/subdivisions*endpoint}) {
            solved=try move(travel(t)+down,label:"loaded archived slide \(t)")
        }
        let model=try OffscreenCheck.value(solved,"final supported model")
        let shared=try OffscreenCheck.value(model.obliqueSharedExteriorWitness,"new active exterior constraint inside fixed inner footprint")
        let i=try OffscreenCheck.value(model.finiteFaceContacts[inner],"inner remains supported")
        let o=try OffscreenCheck.value(model.finiteFaceContacts[outer],"exterior remains supported")
        guard let shape=scene.workspaceObject(outer),case .imported(let tool)=shape.kind,
              let low=tool.rigidContact?.nodes.first?.bounds.lower.x else { throw OffscreenCheck(step:"real cap bounds") }
        let oldX=input.start_contact.actual_outer_support_world_m[0]
        let movedOut=oldX < Double(shape.position.x+low-base.x)
        scene.isPaused=true
        let same=scene.workspaceObject(inner)?.position==innerPose && scene.workspaceObject(balloon)?.position==base &&
            scene.workspaceObject(outer)?.position==shape.position
        let heldDisplay=scene.importedMembraneSurfaces[balloon]?.edits.count
        try OffscreenCheck.require(movedOut && same && i.contact.normal.z>0 && o.contact.normal.z<0 &&
            heldDisplay==model.collisionPositions.count && (model.obliqueClearance ?? 0)>0 &&
            scene.revalidatePlacementAfterHistoryRestore().isEmpty, "old support released, new paired reaction, actual geometry clear")
        let bDocument=try heldDocument(scene,balloon:balloon, photo: photo)
        if writeProjectProof { try bDocument.write(to:output.appendingPathComponent("held-B.balloonbox.json")) }
        let report=Report(oldAuthoredSupportOutsideNewCap:movedOut,newClippedExteriorSourceFace:shared.sourceFace,
            newClippedExteriorWitnessM:arr(shared.point),actualInnerNormal:arr(i.contact.normal),actualOuterNormal:arr(o.contact.normal),
            filmGapM:model.obliqueClearance ?? 0,sceneEdits:model.collisionPositions.count,
            retainedBothToolsAndBalloon:same,projectVersion:bDocument.version)
        let format=JSONEncoder()
        format.outputFormatting=[.sortedKeys,.prettyPrinted]
        try format.encode(report).write(to:output.appendingPathComponent("oblique-scene-moved-support.json"),options:.atomic)

        guard continueToRelease || writeProjectProof else { return }
        let cReference=try OffscreenCheck.value(input.first_clearly_unpaired_sample,"original C input")
        let cTime=cReference.frac*last.0
        try OffscreenCheck.require(endpoint<cTime && cTime<=last.0,"ordered authored B and C timecodes")
        scene.isPaused=false
        let cPose=travel(cTime)+down
        var unpaired=model
        var bFirst: StepEvidence?
        let bNext=base+F(travel(endpoint+(cTime-endpoint)/8)+down)
        for tick in 1...8 {
            let time=endpoint+(cTime-endpoint)*Double(tick)/8
            unpaired=try move(travel(time)+down,label:"B to original C timecode \(time)")
            if tick==1 && writeProjectProof { bFirst=try StepEvidence(scene,balloon:balloon,tools:[inner,outer]) }
        }
        let exterior=try OffscreenCheck.value(unpaired.obliqueWitnesses?[1],"actual exterior finite face at C")
        scene.isPaused=true
        let crossings=scene.revalidatePlacementAfterHistoryRestore()
        let cEdits=scene.importedMembraneSurfaces[balloon]?.edits.count ?? 0
        try OffscreenCheck.require(unpaired.obliqueSharedExteriorWitness==nil &&
            unpaired.finiteFaceContacts[outer] != nil && exterior.normal.z<0 &&
            exterior.rejectedFreeNormalMotionM>0 && cEdits>0 &&
            cEdits==unpaired.collisionPositions.count && (unpaired.obliqueClearance ?? 0)>0 &&
            crossings.isEmpty,"C loses paired support while exterior contact and clear placement remain")
        let cDocument=try heldDocument(scene,balloon:balloon, photo: photo)
        if writeProjectProof { try cDocument.write(to:output.appendingPathComponent("held-C.balloonbox.json")) }
        let cReport=UnpairedReport(sourceTimecode:cTime,exteriorSourceFace:exterior.sourceFace,
            exteriorNormal:arr(exterior.normal),independentInnerContact:unpaired.finiteFaceContacts[inner] != nil,
            publishedEdits:cEdits,placementCrossings:crossings.count,projectVersion:cDocument.version)
        try format.encode(cReport).write(to:output.appendingPathComponent("oblique-scene-unpaired-C.json"),options:.atomic)
        let actorEvidence = try actors.map { baseline -> ActorEvidence in
            let held = try actorObservation(scene, alicia: baseline.alicia, twist: baseline.twist,
                                            initialTwistSteps: baseline.initialTwistSteps)
            try OffscreenCheck.require(held.heldAliciaSteps == baseline.heldAliciaSteps &&
                held.aliciaMeshSHA256 == baseline.aliciaMeshSHA256 && held.heldTwistSteps > held.initialTwistSteps &&
                cDocument.checkpoint?.photoConfiguration?.studioLighting?.enabled == true,
                "Alicia stays frozen while Twist and the Donut advance, with a saved studio key")
            return held
        }

        let withdrawn=vec(stage[2].outside_center_m)
        let lift=P(cPose.x,cPose.y,withdrawn.z)
        scene.isPaused=false
        var cPressedNext: F?
        var cPressedFirst: StepEvidence?
        if let actorEvidence {
            // Use a small reversal on the actual last authored C segment before fully lifting.
            let next = base + F(travel(cTime - (cTime - endpoint) / 32) + down)
            try OffscreenCheck.require(next != scene.workspaceObject(outer)?.position, "C resume moves the actual tool")
            let pressing = try moveAbsolute(scene, balloon: balloon, outer: outer, to: next, label: "continued C pressure")
            try OffscreenCheck.require(pressing.finiteFaceContacts[outer] != nil && !pressing.collisionPositions.isEmpty,
                                       "C continuation keeps exterior contact and a visible loaded wall")
            try verifyContinuedActors(scene, expected: actorEvidence)
            cPressedNext = next
            cPressedFirst = try StepEvidence(scene, balloon: balloon, tools: [inner, outer])
        }
        var firstClear:P?
        var cFirst: StepEvidence?
        let liftPath=(1...48).map { cPose+(lift-cPose)*Double($0)/48 }
        let cNext=base+F(liftPath[0])
        for (index,point) in liftPath.enumerated() {
            let released=try move(point,label:"straight lift \(index+1)")
            if index==0 && writeProjectProof { cFirst=try StepEvidence(scene,balloon:balloon,tools:[inner,outer]) }
            if firstClear==nil, released.collisionPositions.isEmpty, released.finiteFaceContacts.isEmpty {
                firstClear=point
            }
        }
        let firstClearPose=try OffscreenCheck.value(firstClear,"rest wall reached during actual lift")
        let finish=try move(withdrawn,label:"original withdrawn pose after achieving clearance")
        scene.isPaused=true
        guard let balloonObject=scene.workspaceObject(balloon), case .imported(let balloonModel)=balloonObject.kind,
              let shellTop=balloonModel.rigidContact?.nodes.first?.bounds.upper.z,
              let outerObject=scene.workspaceObject(outer), case .imported(let outerModel)=outerObject.kind,
              let toolBottom=outerModel.rigidContact?.nodes.first?.bounds.lower.z else {
            throw OffscreenCheck(step:"true global shell and tool extent at withdrawal")
        }
        let separation=Double(outerObject.position.z)+Double(toolBottom)-Double(balloonObject.position.z)-Double(shellTop)
        try OffscreenCheck.require(separation>0 && finish.collisionPositions.isEmpty && finish.finiteFaceContacts.isEmpty &&
            scene.importedMembraneSurfaces[balloon]==nil && scene.revalidatePlacementAfterHistoryRestore().isEmpty &&
            balloonObject.position==base && scene.workspaceObject(inner)?.position==innerPose,
            "net clearance restores the unedited wall without moving the fixed balloon or inner tool")
        let released=ReleaseReport(firstClearPoseM:arr(firstClearPose),finalExteriorClearanceM:separation,publishedEdits:0,
                                   rejectsPortableSaveWhileArmed:try requiresSaveRefusal(scene))
        if writeProjectProof {
            let final=try StepEvidence(scene,balloon:balloon,tools:[inner,outer])
            let reference=ProjectReference(writerPID:ProcessInfo.processInfo.processIdentifier,balloon:balloon,
                inner:inner,outer:outer,bNext:bNext,bFirst:try OffscreenCheck.value(bFirst,"B first reference"),
                cNext:cNext,cFirst:try OffscreenCheck.value(cFirst,"C first reference"),
                cLiftContinuation:liftPath.dropFirst().map { base+F($0) },
                cWithdrawn:base+F(withdrawn),cFinal:final,actors:actorEvidence,
                cPressedNext:cPressedNext,cPressedFirst:cPressedFirst)
            try format.encode(reference).write(to:output.appendingPathComponent("project-continuation.json"),options:.atomic)
            try verifyDisarmedSave(scene,balloon:balloon)
        }
        try format.encode(released).write(to:output.appendingPathComponent("oblique-scene-withdrawn.json"),options:.atomic)
    }

    private static func requiresSaveRefusal(_ scene:SceneState) throws -> Bool {
        do { _=try scene.makeProjectDocument(photography:PhotoBackground()) }
        catch where error.localizedDescription.contains("斜向双壁") { return true }
        throw OffscreenCheck(step:"armed state without verified held evidence must refuse save")
    }

    private static func heldDocument(_ scene: SceneState, balloon: UUID, photo: PhotoBackground) throws -> SceneDocument {
        let doc=try scene.makeProjectDocument(photography:photo)
        try OffscreenCheck.require(doc.version==20 && doc.isPaused &&
            doc.checkpoint?.importedDoublePresses?.first(where:{$0.objectID==balloon})?.state.hasObliqueWall==true,
            "actual held V20 project")
        return doc
    }

    private static func verifyDisarmedSave(_ scene:SceneState,balloon:UUID) throws {
        try OffscreenCheck.require(scene.removeDoublePressTrial(for:balloon),"clear oblique trial can exit normally")
        let document=try scene.makeProjectDocument(photography:PhotoBackground())
        try document.validate()
        try OffscreenCheck.require(document.version < 20 && document.checkpoint?.importedDoublePresses?.first(
            where: { $0.objectID == balloon }) == nil, "explicit exit restores portable save with any actors intact")
    }

    private static func moveAbsolute(_ scene:SceneState,balloon:UUID,outer:UUID,to:F,label:String) throws
        -> ImportedDoublePressMembrane {
        let current=try OffscreenCheck.value(scene.workspaceObject(outer)?.position,"external tool exists")
        let fraction=scene.transformRigidly(translation:P(to)-P(current),axis:[0,1,0],radians:0,for:outer)
        try OffscreenCheck.require(fraction==1 && scene.workspaceObject(outer)?.position==to,"exact product translation")
        scene.advance(by:1.0/120.0)
        let solver=try OffscreenCheck.value(scene.doublePressPrototype(for:balloon),"oblique solver present")
        guard !scene.isPaused, solver.pairedWallIssue==nil else {
            throw OffscreenCheck(step:"\(label) oblique step refused (\(String(describing:solver.pairedWallIssue))); crossings=\(scene.placementPenetrationIDs.count)")
        }
        return solver
    }

    static func readProjectProof(inputs:URL,output:URL,requiresActors: Bool = false) async throws {
        let reference=try JSONDecoder().decode(ProjectReference.self,
            from:Data(contentsOf:output.appendingPathComponent("project-continuation.json")))
        try OffscreenCheck.require(reference.writerPID != ProcessInfo.processInfo.processIdentifier,"independent reader")
        try OffscreenCheck.require(!requiresActors || reference.actors != nil, "combined writer evidence exists")
        let balloon=reference.balloon, inner=reference.inner, outer=reference.outer, tools=[inner,outer]
        let b=try SceneDocument.read(from:output.appendingPathComponent("held-B.balloonbox.json"))
        let c=try SceneDocument.read(from:output.appendingPathComponent("held-C.balloonbox.json"))
        func payload(_ doc:SceneDocument) throws -> ImportedDoublePressMembrane.ObliqueCheckpoint {
            try OffscreenCheck.value(doc.checkpoint?.importedDoublePresses?.first(where:{$0.objectID==balloon})?.state.obliqueWall,
                                     "oblique project archive")
        }
        let bSaved=try payload(b), cSaved=try payload(c)
        try OffscreenCheck.require(bSaved.state.sharedExteriorWitness != nil && cSaved.state.sharedExteriorWitness==nil &&
            cSaved.state.witnesses.allSatisfy { $0 != nil }, "cold B paired and C independent archives")
        func verifyHeld(_ scene:SceneState,_ doc:SceneDocument,_ saved:ImportedDoublePressMembrane.ObliqueCheckpoint) throws {
            let model=try OffscreenCheck.value(scene.doublePressPrototype(for:balloon),"restored certified solver")
            let live=try model.makeObliqueCheckpoint()
            let poses=try ([balloon]+tools).map { id in
                try OffscreenCheck.value(doc.objects.first(where:{$0.id==id})?.position,"file pose")
            }
            let observation=try StepEvidence(scene,balloon:balloon,tools:tools)
            try OffscreenCheck.require(scene.isPaused && scene.placementPenetrationIDs.isEmpty && live==saved &&
                observation.objectPoses==poses && observation.edits==saved.state.edits &&
                observation.witnesses==saved.state.witnesses, "cold held publication and pauses match the file")
        }
        func next(_ scene:SceneState,to:F,expected:StepEvidence,label:String) throws {
            scene.isPaused=false
            _=try moveAbsolute(scene,balloon:balloon,outer:outer,to:to,label:label)
            let observed=try StepEvidence(scene,balloon:balloon,tools:tools)
            try OffscreenCheck.require(observed==expected,"\(label) matches uninterrupted run")
        }
        if !requiresActors {
            let bScene=SceneState()
            try await bScene.open(b)
            try verifyHeld(bScene,b,bSaved)
            try next(bScene,to:reference.bNext,expected:reference.bFirst,label:"B first continuation")
        }

        func verifyCExit(_ scene:SceneState) throws {
            for to in reference.cLiftContinuation {
                _=try moveAbsolute(scene,balloon:balloon,outer:outer,to:to,label:"C continued straight lift")
            }
            _=try moveAbsolute(scene,balloon:balloon,outer:outer,to:reference.cWithdrawn,label:"C final withdrawal")
            scene.isPaused=true
            let actual=try StepEvidence(scene,balloon:balloon,tools:tools)
            try OffscreenCheck.require(actual==reference.cFinal && scene.revalidatePlacementAfterHistoryRestore().isEmpty,
                "full C exit and net clearance match uninterrupted run")
            _=try requiresSaveRefusal(scene)
            try verifyDisarmedSave(scene,balloon:balloon)
        }
        let cScene=SceneState()
        try await cScene.open(c)
        try verifyHeld(cScene,c,cSaved)
        let photo = PhotoBackground()
        photo.applyDocumentPhotography(.none, workspaceCamera: cScene.editorCamera, configuration: c.checkpoint?.photoConfiguration)
        let photoRequest: Result<PhotoBackground.RenderRequest, Error>?
        if let actors = reference.actors {
            try verifyRestoredActors(cScene, expected: actors)
            photoRequest = Result {
                try OffscreenCheck.require(photo.usesPhotoLighting && photo.keyLightArea == .init(diameter: 0.32, distance: 1.25),
                                           "saved studio lighting is restored through the photo path")
                return try photo.prepareRender(objects: cScene.objects, mode: photo.renderMode, captureEvidence: true,
                    avatars: cScene.vrm.subjects, workspaceCamera: cScene.editorCamera,
                    membraneSurfaces: cScene.membraneSurfaces, importedMembranes: cScene.importedMembraneSurfaces)
            }
        } else {
            photoRequest = nil
        }
        func verifyCPressure(_ scene: SceneState, actors: ActorEvidence) throws {
            let to = try OffscreenCheck.value(reference.cPressedNext, "uninterrupted C movement")
            let first = try OffscreenCheck.value(reference.cPressedFirst, "uninterrupted C pressure")
            try next(scene, to: to, expected: first, label: "C cold continued pressure")
            try verifyContinuedActors(scene, expected: actors)
        }
        if let actors = reference.actors {
            try verifyCPressure(cScene, actors: actors)
            try verifyGlobalPauseEditing(cScene, actors: actors, balloon: balloon, tools: tools)
        }
        try next(cScene,to:reference.cNext,expected:reference.cFirst,label:"C first withdrawal step")
        try verifyCExit(cScene)

        let original=inputs.appendingPathComponent("ChamberContouredJaw.usdz")
        let copy=output.appendingPathComponent("DisposableChamberContouredJaw.usdz")
        let copyHash=try await SceneDocument.Resource.fingerprint(of:copy)
        let originalHash=try await SceneDocument.Resource.fingerprint(of:original)
        try OffscreenCheck.require(copyHash==originalHash && copyHash==cSaved.state.sources.chamberTool &&
            copy.resolvingSymlinksInPath() != original.resolvingSymlinksInPath(),"disposable verified original copy")
        try FileManager.default.removeItem(at:copy)
        let waiting=SceneState()
        try await waiting.open(c)
        waiting.isPaused=false
        try OffscreenCheck.require(waiting.isPaused && waiting.physicsResumeBlockers.map(\.id).contains(inner) &&
            waiting.doublePressPrototype(for:balloon)==nil,"missing inner source blocks resume without a partial solver")
        if let actors = reference.actors { try verifyRestoredActors(waiting, expected: actors) }
        let pending=try heldDocument(waiting,balloon:balloon, photo: photo)
        let pendingURL=output.appendingPathComponent("missing-C.balloonbox.json")
        try pending.write(to:pendingURL)
        let pendingCold = try SceneDocument.read(from:pendingURL)
        let pendingPayload=try payload(pendingCold)
        try OffscreenCheck.require(pendingPayload==cSaved,"missing asset re-save retains exact archive")
        if reference.actors != nil {
            try OffscreenCheck.require(pendingCold.avatars == c.avatars && pendingCold.checkpoint?.photoConfiguration?.studioLighting ==
                c.checkpoint?.photoConfiguration?.studioLighting, "missing jaw does not drop either actor or studio setup")
        }
        do {
            try await waiting.relinkResource(id:inner,to:inputs.appendingPathComponent("ExteriorContouredJaw.usdz"))
            throw OffscreenCheck(step:"incorrect resource unexpectedly linked")
        } catch SceneDocument.DocumentError.identityMismatch {
            try OffscreenCheck.require(waiting.physicsResumeBlockers.map(\.id).contains(inner),"wrong content leaves blocker intact")
        }
        try await waiting.relinkResource(id:inner,to:original)
        try OffscreenCheck.require(waiting.physicsResumeBlockers.isEmpty,"verified relink clears blocker")
        try verifyHeld(waiting,c,cSaved)
        if let actors = reference.actors {
            try verifyRestoredActors(waiting, expected: actors)
            try verifyCPressure(waiting, actors: actors)
        } else {
            try next(waiting,to:reference.cNext,expected:reference.cFirst,label:"first withdrawal step after exact relink")
        }
        var receipt:[String:Any]=["version":b.version,"writerPID":reference.writerPID,
            "readerPID":ProcessInfo.processInfo.processIdentifier,"bEdits":bSaved.state.edits.count,
            "cEdits":cSaved.state.edits.count,"coldBAndC":!requiresActors,"eachFirstStepMatches":!requiresActors,"cFullExit":true,
            "missingSaveOnDisk":true,"wrongAssetRejected":true,"exactRelinkAndNextStep":true]
        if let actors = reference.actors {
            try verifyContinuedActors(waiting, expected: actors)
            receipt["coldC"] = true
            receipt["continuedCMatches"] = true
            receipt["aliciaFrozenStep"] = actors.heldAliciaSteps
            receipt["aliciaMeshSHA256"] = actors.aliciaMeshSHA256
            receipt["twistWriterStartStep"] = actors.initialTwistSteps
            receipt["twistAtSaveStep"] = actors.heldTwistSteps
            receipt["twistAfterColdStep"] = waiting.vrm.springStepCounts[actors.twist]
            receipt["cEditsOnFirstContinuedMove"] = reference.cPressedFirst?.edits.count
            if let held = c.objects.first(where: { $0.id == outer })?.position, let moved = reference.cPressedNext {
                receipt["continuedToolMotionMicrometres"] = simd_length(P(moved) - P(held)) * 1e6
            }
            receipt["pausedEdit"] = true
        }
        try JSONSerialization.data(withJSONObject:receipt,options:[.prettyPrinted,.sortedKeys])
            .write(to:output.appendingPathComponent("oblique-project-cold-receipt.json"),options:.atomic)
        if let actors = reference.actors, let photoRequest {
            try await photographHeldActors(photoRequest.get(), actors: actors, balloon: balloon, output: output)
        }
    }

    private struct SideRouteInput: Decodable {
        struct Motion: Decodable {
            let name: String
            let startM: [Double]
            let endM: [Double]
        }
        let measuredMotions: [Motion]
    }

    private struct SideContinuation: Codable {
        let writerPID: Int32
        let balloon: UUID
        let inner: UUID
        let outer: UUID
        let next: F
        let first: StepEvidence
        let savedActors: ActorEvidence
        let firstActors: ActorEvidence
        let inputProjectSHA256: String
        let savedProjectSHA256: String
        let scrapeWarning: String
        let scrapePlacementIDs: [UUID]
    }

    static func verifySideProject(input: URL, routeFile: URL, actorReference: URL,
                                  output: URL, phase: String) async throws {
        let source = try SceneDocument.read(from: input)
        let originalActors = try JSONDecoder().decode(ProjectReference.self, from: Data(contentsOf: actorReference))
        let actors = try OffscreenCheck.value(originalActors.actors, "real saved actor checkpoint and mesh provenance")
        let entry = try OffscreenCheck.value(source.checkpoint?.importedDoublePresses?.first,
                                             "original V20 trial checkpoint")
        let archived = try OffscreenCheck.value(entry.state.obliqueWall, "original C wall record")
        let balloon = entry.objectID
        let inner = archived.toolIDs[0], outer = archived.toolIDs[1]
        let tools = [inner, outer]
        let photo = PhotoBackground()
        let savedURL = output.appendingPathComponent("retreated-and-held-C.balloonbox.json")
        let proofURL = output.appendingPathComponent("side-project-writer.json")
        let inputSHA = try await SceneDocument.Resource.fingerprint(of: input)

        if phase == "read" {
            let reference = try JSONDecoder().decode(SideContinuation.self, from: Data(contentsOf: proofURL))
            let savedSHA = try await SceneDocument.Resource.fingerprint(of: savedURL)
            try OffscreenCheck.require(reference.writerPID != ProcessInfo.processInfo.processIdentifier &&
                reference.inputProjectSHA256 == inputSHA && reference.savedProjectSHA256 == savedSHA &&
                reference.balloon == balloon && reference.inner == inner && reference.outer == outer,
                "same saved project and two separate native processes")
            let saved = try SceneDocument.read(from: savedURL)
            let scene = SceneState()
            try await scene.open(saved)
            photo.applyDocumentPhotography(.none, workspaceCamera: scene.editorCamera,
                                           configuration: saved.checkpoint?.photoConfiguration)
            let roundTrip = try heldDocument(scene, balloon: balloon, photo: photo)
            try OffscreenCheck.require(saved.version == 20 && scene.isPaused &&
                roundTrip.objects == saved.objects && roundTrip.avatars == saved.avatars &&
                roundTrip.checkpoint == saved.checkpoint && photo.usesPhotoLighting,
                "cold project preserves held solver, assets, studio and both real avatars")
            try verifyRestoredActors(scene, expected: reference.savedActors)
            scene.isPaused = false
            _ = try moveAbsolute(scene, balloon: balloon, outer: outer, to: reference.next, label: "cold first reloaded C motion")
            let coldFirst = try StepEvidence(scene, balloon: balloon, tools: tools)
            try OffscreenCheck.require(coldFirst == reference.first, "same first supported step as uninterrupted writer")
            try verifyRestoredActors(scene, expected: reference.firstActors)
            let result: [String: Any] = [
                "version": saved.version, "writerPID": reference.writerPID,
                "readerPID": ProcessInfo.processInfo.processIdentifier, "savedProjectSHA256": savedSHA,
                "coldCheckpointMatches": true, "nextStepMatches": true, "nextStepEdits": coldFirst.edits.count,
                "aliciaFrozenStep": reference.firstActors.heldAliciaSteps,
                "aliciaMeshSHA256": reference.firstActors.aliciaMeshSHA256,
                "twistSavedStep": reference.savedActors.heldTwistSteps,
                "twistColdNextStep": reference.firstActors.heldTwistSteps,
                "scrapeWarning": reference.scrapeWarning,
                "scrapePlacementIDs": reference.scrapePlacementIDs.map(\.uuidString)
            ]
            try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
                .write(to: output.appendingPathComponent("side-project-reader.json"), options: .atomic)
            return
        }

        try OffscreenCheck.require(phase == "write" && source.version == 20 &&
            archived.state.edits.count == 48 && archived.state.witnesses.allSatisfy { $0 != nil } &&
            archived.state.sharedExteriorWitness == nil, "exact original C with independently supported sides")
        let route = try JSONDecoder().decode(SideRouteInput.self, from: Data(contentsOf: routeFile))
        let release = try OffscreenCheck.value(route.measuredMotions.first { $0.name == "exact rejected mixed-axis withdrawal" },
                                              "earlier lower-level verified exact release path")
        let scrape = try OffscreenCheck.value(route.measuredMotions.first { $0.name.hasPrefix("diagonal scrape") },
                                             "actual geometric scrape in the same fixture")
        let scene = SceneState()
        try await scene.open(source)
        photo.applyDocumentPhotography(.none, workspaceCamera: scene.editorCamera,
                                       configuration: source.checkpoint?.photoConfiguration)
        try verifyRestoredActors(scene, expected: actors)
        let baseline = try StepEvidence(scene, balloon: balloon, tools: tools)
        let initialOuter = baseline.objectPoses[2]
        let fixed = Array(baseline.objectPoses.prefix(2))
        func world(_ point: [Double]) -> F { F(P(fixed[0]) + vec(point)) }
        let preLift = world(release.startM), end = world(release.endM)
        try OffscreenCheck.require(scene.isPaused && scene.placementPenetrationIDs.isEmpty &&
            baseline.edits == archived.state.edits && preLift.x != end.x && preLift.z < end.z,
            "original archive ready for a genuinely mixed-axis withdrawal")
        scene.isPaused = false
        let pressed = try moveAbsolute(scene, balloon: balloon, outer: outer, to: preLift, label: "original reverse while loaded")
        try OffscreenCheck.require(pressed.collisionPositions.count == 48 &&
            pressed.finiteFaceContacts[outer] != nil, "reverse starts withdrawal with contact and visible deformation")
        let clear = try moveAbsolute(scene, balloon: balloon, outer: outer, to: end, label: "original rejected side withdrawal")
        try OffscreenCheck.require(clear.collisionPositions.isEmpty && clear.finiteFaceContacts.isEmpty &&
            scene.importedMembraneSurfaces[balloon] == nil && scene.workspaceObject(inner)?.position == fixed[1] &&
            scene.workspaceObject(balloon)?.position == fixed[0], "the real SceneState publishes rest and keeps the inner tool still")
        try verifyContinuedActors(scene, expected: actors)
        scene.isPaused = true
        _ = try requiresSaveRefusal(scene)
        scene.isPaused = false
        _ = try moveAbsolute(scene, balloon: balloon, outer: outer, to: initialOuter, label: "re-engage original C support")
        scene.isPaused = true
        let reloaded = try StepEvidence(scene, balloon: balloon, tools: tools)
        try OffscreenCheck.require(reloaded.objectPoses == baseline.objectPoses && reloaded.edits == baseline.edits &&
            reloaded.witnesses == baseline.witnesses && reloaded.shared == baseline.shared,
            "original positions, supported wall and witnesses are recovered before saving")
        let saved = try heldDocument(scene, balloon: balloon, photo: photo)
        try saved.write(to: savedURL)
        let savedSHA = try await SceneDocument.Resource.fingerprint(of: savedURL)
        let savedActors = try actorObservation(scene, alicia: actors.alicia, twist: actors.twist, initialTwistSteps: actors.initialTwistSteps)
        scene.isPaused = false
        _ = try moveAbsolute(scene, balloon: balloon, outer: outer, to: preLift, label: "uninterrupted first reloaded C motion")
        let first = try StepEvidence(scene, balloon: balloon, tools: tools)
        try OffscreenCheck.require(first.edits.count == 48 && first.witnesses.last.flatMap { $0 } != nil,
                                   "the re-saved project's next step remains visibly supported")
        let firstActors = try actorObservation(scene, alicia: actors.alicia, twist: actors.twist, initialTwistSteps: actors.initialTwistSteps)

        let invalid = SceneState()
        try await invalid.open(source)
        invalid.isPaused = false
        let start = try OffscreenCheck.value(invalid.workspaceObject(outer)?.position, "real exterior tool")
        let bad = world(scrape.endM)
        try OffscreenCheck.require(invalid.transformRigidly(translation: P(bad) - P(start), axis: [0, 1, 0],
            radians: 0, for: outer) == 1, "real scrape request delivered")
        invalid.advance(by: 1.0/120.0)
        let blocked = try OffscreenCheck.value(invalid.doublePressPrototype(for: balloon), "original rejected solver")
        let issue = try OffscreenCheck.value(blocked.pairedWallIssue, "actual product issue for the scrape")
        let blockingCounts = invalid.vrm.springStepCounts
        invalid.advance(by: 0.1)
        try OffscreenCheck.require(issue == .unresolvedGeometry && invalid.isPaused &&
            blocked.obliqueHistory?.lastAccepted == baseline.lastAccepted &&
            blocked.surface?.edits.count == 48 && invalid.importedMembraneSurfaces[balloon]?.edits.count == 48 &&
            invalid.vrm.springStepCounts == blockingCounts && invalid.vrm.isSpringPaused(for: actors.alicia) &&
            !invalid.vrm.isSpringPaused(for: actors.twist), "scrape pauses and retains the last solver, published film and both local actor states")
        let proof = SideContinuation(writerPID: ProcessInfo.processInfo.processIdentifier, balloon: balloon, inner: inner,
            outer: outer, next: preLift, first: first, savedActors: savedActors, firstActors: firstActors,
            inputProjectSHA256: inputSHA, savedProjectSHA256: savedSHA, scrapeWarning: issue.message,
            scrapePlacementIDs: invalid.placementPenetrationIDs.sorted { $0.uuidString < $1.uuidString })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(proof).write(to: proofURL, options: .atomic)
    }

    private static func installActors(_ input: ActorInputs, in scene: SceneState, photo: PhotoBackground) async throws -> ActorEvidence {
        let source = try SceneDocument.read(from: input.project)
        let alicia = try OffscreenCheck.value(source.avatars.first { $0.springPaused == true }, "real frozen actor")
        let twist = try OffscreenCheck.value(source.avatars.first { $0.id != alicia.id }, "real active actor")
        let aliciaSHA = try await SceneDocument.Resource.fingerprint(of: input.alicia)
        let twistSHA = try await SceneDocument.Resource.fingerprint(of: input.twist)
        try OffscreenCheck.require(source.avatars.count == 2 && alicia.resource.sha256 == aliciaSHA &&
            twist.resource.sha256 == twistSHA && alicia.springCheckpoint?.chains.isEmpty == false,
            "exact Alicia and Twist sources and a real captured hair state")
        let restoredAlicia = try await VRMPhotoStage.prepareRelinkedAvatar(alicia, to: input.alicia, paused: true)
        let restoredTwist = try await VRMPhotoStage.prepareRelinkedAvatar(twist, to: input.twist, paused: true)
        scene.vrm.applyDocumentAvatars([restoredAlicia, restoredTwist], activeID: alicia.id, paused: true)
        try OffscreenCheck.require(scene.vrm.subject(withID: alicia.id)?.avatar.version == .legacy &&
            scene.vrm.subject(withID: twist.id)?.avatar.version == .modern,
            "product imports both real VRM versions")
        scene.setViewCamera(source.camera.value)
        photo.presentScene(camera: scene.editorCamera)
        photo.setPhotoLightingEnabled(true)
        photo.setPhotorealistic(true)
        _ = photo.setKeyLightArea(.init(diameter: 0.32, distance: 1.25))
        let initialTwistSteps = try OffscreenCheck.value(scene.vrm.springStepCounts[twist.id], "active Twist springs")
        return try actorObservation(scene, alicia: alicia.id, twist: twist.id, initialTwistSteps: initialTwistSteps)
    }

    private static func actorObservation(_ scene: SceneState, alicia: UUID, twist: UUID,
                                         initialTwistSteps: Int) throws -> ActorEvidence {
        let aliciaSteps = try OffscreenCheck.value(scene.vrm.springStepCounts[alicia], "Alicia spring solver")
        let twistSteps = try OffscreenCheck.value(scene.vrm.springStepCounts[twist], "Twist spring solver")
        try OffscreenCheck.require(scene.vrm.isSpringPaused(for: alicia) && !scene.vrm.isSpringPaused(for: twist),
                                   "only Alicia is locally paused")
        return ActorEvidence(alicia: alicia, twist: twist, initialTwistSteps: initialTwistSteps,
            heldAliciaSteps: aliciaSteps, heldTwistSteps: twistSteps, aliciaMeshSHA256: try actorMeshSHA(scene, alicia))
    }

    private static func actorMeshSHA(_ scene: SceneState, _ id: UUID) throws -> String {
        let subject = try OffscreenCheck.value(scene.vrm.subject(withID: id), "renderable saved actor")
        let parts = try subject.photoObjects()
        try OffscreenCheck.require(!parts.isEmpty, "actual skinned mesh is nonempty")
        var digest = SHA256()
        for part in parts {
            let positions = part.mesh.positions.map { part.position + part.orientation.act($0 * part.size) }
            // Hash only the XYZ components; SIMD3 storage may have an unspecified padding lane.
            let xyz = positions.flatMap { [$0.x, $0.y, $0.z] }
            try OffscreenCheck.require(!xyz.isEmpty && xyz.allSatisfy(\.isFinite), "renderable skinned positions")
            xyz.withUnsafeBytes { digest.update(bufferPointer: $0) }
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func verifyRestoredActors(_ scene: SceneState, expected: ActorEvidence) throws {
        let actual = try actorObservation(scene, alicia: expected.alicia, twist: expected.twist,
                                           initialTwistSteps: expected.initialTwistSteps)
        try OffscreenCheck.require(actual.heldAliciaSteps == expected.heldAliciaSteps &&
            actual.heldTwistSteps == expected.heldTwistSteps && actual.aliciaMeshSHA256 == expected.aliciaMeshSHA256,
            "cold actor geometry, spring checkpoints and local pause match the writer")
    }

    private static func verifyContinuedActors(_ scene: SceneState, expected: ActorEvidence) throws {
        let actual = try actorObservation(scene, alicia: expected.alicia, twist: expected.twist,
                                           initialTwistSteps: expected.initialTwistSteps)
        try OffscreenCheck.require(actual.heldAliciaSteps == expected.heldAliciaSteps &&
            actual.aliciaMeshSHA256 == expected.aliciaMeshSHA256 && actual.heldTwistSteps > expected.heldTwistSteps,
            "same resumed wall motion leaves Alicia frozen and advances Twist")
    }

    private static func verifyGlobalPauseEditing(_ scene: SceneState, actors: ActorEvidence,
                                                 balloon: UUID, tools: [UUID]) throws {
        scene.isPaused = true
        let counts = scene.vrm.springStepCounts
        let position = try OffscreenCheck.value(scene.vrm.subject(withID: actors.alicia)?.position, "Alicia position")
        let original = try StepEvidence(scene, balloon: balloon, tools: tools)
        let edited = position + [0.09, 0, 0]
        scene.setPosition(edited, for: actors.alicia)
        scene.advance(by: 0.1)
        let after = try StepEvidence(scene, balloon: balloon, tools: tools)
        let afterSHA = try actorMeshSHA(scene, actors.alicia)
        try OffscreenCheck.require(scene.isPaused && scene.vrm.subject(withID: actors.alicia)?.position == edited &&
            scene.vrm.springStepCounts == counts && after == original &&
            afterSHA != actors.aliciaMeshSHA256, "global pause permits position editing without any solver steps")
    }

    private static func photographHeldActors(_ request: PhotoBackground.RenderRequest, actors: ActorEvidence,
                                              balloon: UUID, output: URL) async throws {
        let frame = try await request.render(longestEdge: 241)
        let rays = try OffscreenCheck.value(frame.transmission, "direct still-render evidence")
        let hits = rays.rays.values.compactMap(\.terminalObject)
        let aliciaRays = hits.filter { $0 == actors.alicia }.count
        let twistRays = hits.filter { $0 == actors.twist }.count
        let donutRays = hits.filter { $0 == balloon }.count
        let url = output.appendingPathComponent("cold-C-studio.png")
        let destination = try OffscreenCheck.value(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil), "PNG destination")
        CGImageDestinationAddImage(destination, frame.sdrImage, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write actual studio still")
        try OffscreenCheck.require(aliciaRays > 0 && twistRays > 0 && frame.incompleteModels.isEmpty,
            "the real photo renderer hits both loaded models")
        let receipt = ["width": frame.sdrImage.width, "height": frame.sdrImage.height,
                       "aliciaTerminalRays": aliciaRays, "twistTerminalRays": twistRays, "donutTerminalRays": donutRays]
        try JSONEncoder().encode(receipt).write(to: output.appendingPathComponent("cold-C-studio.json"), options: .atomic)
    }
}
#endif
