#if BALLOONBOX_PAIRED_WALL_QA
import Foundation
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
        let rejectsPortableSaveWhileArmed: Bool
    }
    private struct UnpairedReport: Encodable {
        let sourceTimecode: Double
        let exteriorSourceFace: Int
        let exteriorNormal: [Double]
        let independentInnerContact: Bool
        let publishedEdits: Int
        let placementCrossings: Int
        let rejectsPortableSaveWhileArmed: Bool
    }
    private struct ReleaseReport: Encodable {
        let firstClearPoseM: [Double]
        let finalExteriorClearanceM: Double
        let publishedEdits: Int
        let rejectsPortableSaveWhileArmed: Bool
    }
    private static func vec(_ a:[Double])->P { P(a[0],a[1],a[2]) }
    private static func arr(_ a:P)->[Double] { [a.x,a.y,a.z] }

    static func run(donut:URL, inputs:URL, slideFolder:URL, output:URL,
                    continueToRelease:Bool = false) async throws {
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
        let inner=try await scene.importModel(from:inputs.appendingPathComponent("ChamberContouredJaw.usdz"))
        let outer=try await scene.importModel(from:inputs.appendingPathComponent("ExteriorContouredJaw.usdz"))
        let base:F=[0,1.15,0]
        let clear=vec(stage[0].outside_center_m), near=vec(stage[1].outside_center_m)
        let innerPose=base+F(vec(stage[0].inside_center_m))
        scene.setPosition(base,for:balloon)
        scene.setImportedMembrane(true,for:balloon)
        scene.setPosition(innerPose,for:inner)
        scene.setPosition(base+F(clear),for:outer)
        let rejected=scene.configureObliqueWallExperiment(for:balloon,chamberTool:inner,exteriorTool:outer)
        guard rejected==nil else {throw OffscreenCheck(step:"real paused oblique admission: \(String(describing:rejected))")}
        scene.isPaused=false

        func move(_ point:P, label:String) throws -> ImportedDoublePressMembrane {
            let to=base+F(point)
            let current=try OffscreenCheck.value(scene.workspaceObject(outer)?.position,"external tool exists")
            let fraction=scene.transformRigidly(translation:P(to)-P(current),axis:[0,1,0],radians:0,for:outer)
            try OffscreenCheck.require(fraction==1 && scene.workspaceObject(outer)?.position==to,
                "same product translation handler and exact stored tool pose")
            scene.advance(by:1.0/120.0)
            let solver=try OffscreenCheck.value(scene.doublePressPrototype(for:balloon),"oblique solver present")
            guard !scene.isPaused, solver.pairedWallIssue==nil else {
                throw OffscreenCheck(step:"\(label) oblique step refused (\(String(describing:solver.pairedWallIssue))); actual crossing set=\(scene.placementPenetrationIDs.count)")
            }
            return solver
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
        func requiresSaveRefusal() throws -> Bool {
            do { _=try scene.makeDocument(includingCheckpoint:true) }
            catch where error.localizedDescription.contains("斜向双壁") { return true }
            throw OffscreenCheck(step:"armed physical state must refuse incomplete save")
        }
        let refused=try requiresSaveRefusal()
        let report=Report(oldAuthoredSupportOutsideNewCap:movedOut,newClippedExteriorSourceFace:shared.sourceFace,
            newClippedExteriorWitnessM:arr(shared.point),actualInnerNormal:arr(i.contact.normal),actualOuterNormal:arr(o.contact.normal),
            filmGapM:model.obliqueClearance ?? 0,sceneEdits:model.collisionPositions.count,
            retainedBothToolsAndBalloon:same,rejectsPortableSaveWhileArmed:refused)
        let format=JSONEncoder()
        format.outputFormatting=[.sortedKeys,.prettyPrinted]
        try format.encode(report).write(to:output.appendingPathComponent("oblique-scene-moved-support.json"),options:.atomic)

        guard continueToRelease else { return }
        let cReference=try OffscreenCheck.value(input.first_clearly_unpaired_sample,"original C input")
        let cTime=cReference.frac*last.0
        try OffscreenCheck.require(endpoint<cTime && cTime<=last.0,"ordered authored B and C timecodes")
        scene.isPaused=false
        let cPose=travel(cTime)+down
        var unpaired=model
        for tick in 1...8 {
            let time=endpoint+(cTime-endpoint)*Double(tick)/8
            unpaired=try move(travel(time)+down,label:"B to original C timecode \(time)")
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
        let cReport=UnpairedReport(sourceTimecode:cTime,exteriorSourceFace:exterior.sourceFace,
            exteriorNormal:arr(exterior.normal),independentInnerContact:unpaired.finiteFaceContacts[inner] != nil,
            publishedEdits:cEdits,placementCrossings:crossings.count,rejectsPortableSaveWhileArmed:try requiresSaveRefusal())
        try format.encode(cReport).write(to:output.appendingPathComponent("oblique-scene-unpaired-C.json"),options:.atomic)

        let withdrawn=vec(stage[2].outside_center_m)
        let lift=P(cPose.x,cPose.y,withdrawn.z)
        scene.isPaused=false
        var firstClear:P?
        for tick in 1...48 {
            let point=cPose+(lift-cPose)*Double(tick)/48
            let released=try move(point,label:"straight lift \(tick)")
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
                                   rejectsPortableSaveWhileArmed:try requiresSaveRefusal())
        try format.encode(released).write(to:output.appendingPathComponent("oblique-scene-withdrawn.json"),options:.atomic)
    }
}
#endif
