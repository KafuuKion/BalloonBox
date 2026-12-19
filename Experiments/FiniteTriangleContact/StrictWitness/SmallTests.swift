import Foundation

@main struct SmallTests {
    static func main() throws {
        let faces = [IndexedFace(SIMD3(0,1,2)),IndexedFace(SIMD3(3,4,5))]
        let first: [SIMD3<Float>] = [SIMD3(0,0,0),SIMD3(0.1,0,0),SIMD3(0,0.1,0),
                                     SIMD3(0.1,0.1,0),SIMD3(0.1,0.06,0),SIMD3(0.06,0.1,0)]
        var second = first
        second[3] = first[0]; second[4] = first[1]; second[5] = first[2]
        let zero = Array(repeating:SIMD3<Double>.zero,count:6)
        // AABBs overlap, while a diagonal separates the faces. Its previous
        // direction ceases to separate after the second triangle moves.
        var radius = zero
        for i in 0...5 { radius[i].x = 0.00001 }
        let q1 = SweptBoxQuery(centres:first,radii:radius), q2 = SweptBoxQuery(centres:second,radii:radius)
        let idx = try FineWallIndex(faces:faces,affected:[true,true],queries:[q1,q2])
        let a = try idx.query(0), b = try idx.query(1)
        precondition(a.live.count == 1 && b.live.count == 1)
        precondition(a.deferred.isEmpty && b.deferred.count == 1)
        precondition(b.cacheAttempts == 1 && b.cachePassed == 0)
        precondition(a.fullyProven && !b.fullyProven)
        func vertex(_ id: UInt32, _ x: Float, _ y: Float) -> StrictFloatWitnessVertex {
            StrictFloatWitnessVertex(id:id, centre:SIMD3(x,y,0), radius:.zero)
        }
        let origin = vertex(0,0,0), right = vertex(1,0.1,0), up = vertex(2,0,0.1)
        let left = vertex(3,-0.1,0), down = vertex(4,0,-0.1)
        let face = StrictFloatWitnessFace(origin,right,up)
        let sharedPoint = StrictFloatWitnessFace(origin,left,down)
        let sharedEdge = StrictFloatWitnessFace(origin,right,down)
        precondition(StrictFloatWitness.separate(face,sharedPoint,axis:SIMD3(1,1,0)) == .proven)
        precondition(StrictFloatWitness.separate(face,sharedEdge,axis:SIMD3(0,0,1)) == .proven)
        let degenerate = [SIMD3<Float>(0,0,0),SIMD3<Float>(0.1,0,0),SIMD3<Float>(0.2,0,0)]
        let flatIndex = try FineWallIndex(faces:[IndexedFace(SIMD3(0,1,2))],affected:[true],queries:[SweptBoxQuery(centres:degenerate,radii:Array(repeating:.zero,count:3))])
        let flat = try flatIndex.query(0)
        precondition(flat.live.isEmpty && flat.affectedAreaDeferred == [0] && !flat.fullyProven)
        do { _ = try idx.query(2); preconditionFailure("unbound query") } catch WitnessError.queryOutOfBatch {}
        do { _ = try FineWallIndex(faces:faces,affected:[true,false],queries:[q1,q2]); preconditionFailure("missed affected face") } catch WitnessError.invalidInput {}
        var bad = first; bad[0].x = .nan
        do { _ = try FineWallIndex(faces:faces,affected:[true,true],queries:[SweptBoxQuery(centres:bad,radii:zero)]); preconditionFailure("nan") } catch WitnessError.invalidInput {}
        bad = first; bad[0].x = 1
        let wide = SweptBoxQuery(centres: bad, radii: zero)
        precondition(FineWallProof.check(faces: faces, affected: [true, true], boxes: [wide],
                                         start: bad, samples: [bad]) == .proven)
        print("small input and batch binding checks passed")
    }
}
