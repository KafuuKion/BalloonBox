#if BALLOONBOX_PAIRED_WALL_QA
import Foundation
import simd

/// Offscreen QA only. Replays one continuous approach and one changed
/// above-inner support, never the later unpaired or withdrawal case.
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
    private static func vec(_ a:[Double])->P { P(a[0],a[1],a[2]) }
    private static func arr(_ a:P)->[Double] { [a.x,a.y,a.z] }

    static func run(donut:URL, inputs:URL, slideFolder:URL, output:URL) async throws {
        let data=try Data(contentsOf:inputs.appendingPathComponent("ObliquePoses.json"))
        let stage=try JSONDecoder().decode(Poses.self,from:data).stages
        try OffscreenCheck.require(stage.map(\.stage)==["01-oblique-clear","02-partial-conformal-near-contact","03-oblique-withdrawn"],
            "exact oblique fixture")
        let input=try JSONDecoder().decode(Slide.self,from:Data(contentsOf:slideFolder.appendingPathComponent("SlideReference.json")))
        let animation=try String(contentsOf:slideFolder.appendingPathComponent("Slide-On-Original-Contact.usda"),encoding:.utf8)
        let keys=animation.split(separator:"\n").compactMap { line -> (Double,P)? in
            let fields=line.split(whereSeparator:{$0==":" || $0=="(" || $0==")" || $0==","})
            guard fields.count==4,
                  let t=Double(fields[0].trimmingCharacters(in:.whitespaces)),
                  let x=Double(fields[1].trimmingCharacters(in:.whitespaces)),
                  let y=Double(fields[2].trimmingCharacters(in:.whitespaces)),
                  let z=Double(fields[3].trimmingCharacters(in:.whitespaces)) else {return nil}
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
            try OffscreenCheck.require(fraction==1,"same product translation handler")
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
        var refused=false
        do { _=try scene.makeDocument(includingCheckpoint:true) }
        catch { refused=error.localizedDescription.contains("斜向双壁") }
        try OffscreenCheck.require(refused,"armed physical state never written incompletely")
        let report=Report(oldAuthoredSupportOutsideNewCap:movedOut,newClippedExteriorSourceFace:shared.sourceFace,
            newClippedExteriorWitnessM:arr(shared.point),actualInnerNormal:arr(i.contact.normal),actualOuterNormal:arr(o.contact.normal),
            filmGapM:model.obliqueClearance ?? 0,sceneEdits:model.collisionPositions.count,
            retainedBothToolsAndBalloon:same,rejectsPortableSaveWhileArmed:refused)
        let format=JSONEncoder()
        format.outputFormatting=[.sortedKeys,.prettyPrinted]
        try format.encode(report).write(to:output.appendingPathComponent("oblique-scene-moved-support.json"),options:.atomic)
    }
}
#endif
