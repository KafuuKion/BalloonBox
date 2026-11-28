import Foundation
import simd

/// Isolated local axial component, not a general deformable shell solver.
struct PairedWallThickness {
    typealias V2 = SIMD2<Double>
    typealias V3 = SIMD3<Double>
    typealias F = SIMD3<Float>
    enum Invalid: Error { case missingSource, ambiguousSource, unorderedWalls, incompletePair, opposingPlaneOrder, nonfinite }
    struct Rect {
        var lo: V2
        var hi: V2
        func concerns(_ b: Self) -> Bool {
            lo.x <= b.hi.x && b.lo.x <= hi.x && lo.y <= b.hi.y && b.lo.y <= hi.y
        }
        func union(_ b: Self) -> Self { .init(lo:simd_min(lo,b.lo),hi:simd_max(hi,b.hi)) }
        func grown(_ d: V2) -> Self { .init(lo:lo-d,hi:hi+d) }
        func contains(_ p: V2) -> Bool { p.x >= lo.x && p.x <= hi.x && p.y >= lo.y && p.y <= hi.y }
    }
    struct Face {
        let ordinal: Int
        let vertex: SIMD3<Int>
        let bounds: Rect
        let uv: [V2]
        let det: Double
    }
    struct Pair {
        let inner: Face
        let outer: Face
        let overlap: [V2]
    }
    struct Certificate {
        let pairs: Int
        let worstGapM: Double
        let worstGapInFootprintM: Double
        let edits: Int
    }
    struct VertexState: Codable, Equatable, Sendable {
        let vertex: Int
        let axialPosition: Float
        let shift: Double
        let speed: Double

        var isValid: Bool {
            vertex >= 0 && axialPosition.isFinite && shift.isFinite && shift > 0 && speed.isFinite
        }
    }

    var checkpoint: [VertexState] {
        positions.keys.sorted().map {
            .init(vertex: $0, axialPosition: positions[$0]!.z, shift: shifts[$0]!, speed: speeds[$0]!)
        }
    }

    mutating func restore(_ entries: [VertexState]) throws {
        var restored: [Int:F] = [:]
        var archivedShifts: [Int:Double] = [:], archivedSpeeds: [Int:Double] = [:]
        for e in entries {
            guard e.isValid, mesh.positions.indices.contains(e.vertex), restored[e.vertex] == nil,
                  let side = bySide.firstIndex(where: { $0[e.vertex] != nil }) else { throw Invalid.missingSource }
            let original = mesh.positions[e.vertex]
            let sign:Double = side == 0 ? 1 : -1
            let projected = Float(Double(original.z) + sign * e.shift)
            guard projected.bitPattern == e.axialPosition.bitPattern, projected != original.z else { throw Invalid.nonfinite }
            restored[e.vertex] = F(original.x, original.y, e.axialPosition)
            archivedShifts[e.vertex] = e.shift
            archivedSpeeds[e.vertex] = e.speed
        }
        _ = try certify(restored)
        positions = restored
        shifts = archivedShifts
        speeds = archivedSpeeds
    }

    let mesh: PhotoMesh
    let footprint: Rect
    let core: Rect
    let support: Rect
    let bySide: [[Int:Double]]
    let faceCounts: [Int]
    let pairs: [Pair]
    let sourceFrontFaces: [[Face]]
    private(set) var positions: [Int:F] = [:]
    // Keep a physical residual in Double until it rounds to the actual
    // authored Float position, rather than rebounding from the same rounded
    // edit forever. A completely unloaded trial can then be removed.
    private var shifts: [Int:Double] = [:]
    private var speeds: [Int:Double] = [:]
    init(mesh: PhotoMesh, roles: ([Int32],[Int32]), footprint: Rect,
         frontAbove: Double, requiredFaces: [Int] = []) throws {
        self.mesh=mesh
        self.footprint=footprint
        let p=mesh.positions
        func vertex(_ f:Int) -> SIMD3<Int> {
            .init(Int(mesh.indices[f*3]),Int(mesh.indices[f*3+1]),Int(mesh.indices[f*3+2]))
        }
        let xy: (F)->V2 = { V2(Double($0.x),Double($0.y)) }
        let sideCandidates=([roles.0,roles.1]).map { faces -> [Face] in
            let search=footprint.grown(footprint.hi-footprint.lo)
            return faces.compactMap { row in
                let index=Int(row), c=vertex(index)
                let a=p[c.x], b=p[c.y], d=p[c.z]
                guard min(Double(a.z),Double(b.z),Double(d.z))>frontAbove else { return nil }
                let u=xy(a),v=xy(b),w=xy(d)
                let box=Rect(lo:simd_min(u,simd_min(v,w)),hi:simd_max(u,simd_max(v,w)))
                guard box.concerns(search) else { return nil }
                return Face(ordinal:index,vertex:c,bounds:box,uv:[u,v,w],det:Self.cross(v-u,w-u))
            }
        }
        guard requiredFaces.isEmpty || (requiredFaces.count==2 && sideCandidates.indices.allSatisfy({ i in
            sideCandidates[i].contains { $0.ordinal==requiredFaces[i] }
        })) else { throw Invalid.missingSource }
        let core=sideCandidates.flatMap{$0}.filter{$0.bounds.concerns(footprint)}.reduce(footprint){$0.union($1.bounds)}
        let collar=(footprint.hi-footprint.lo)/2
        guard collar.x>0,collar.y>0 else { throw Invalid.missingSource }
        let support=core.grown(collar)
        self.core=core; self.support=support
        func fade(_ v:Double,_ l:Double,_ h:Double,_ width:Double)->Double {
            let t=min(1,max(0,max(l-v,v-h)/width))
            return 1-t*t*(3-2*t)
        }
        let relevant=sideCandidates.map { $0.filter{$0.bounds.concerns(support)} }
        guard relevant[0].allSatisfy({ $0.det<0 }),relevant[1].allSatisfy({ $0.det>0 }) else {throw Invalid.ambiguousSource}
        var sides=[[Int:Double](),[Int:Double]()]
        for i in 0..<2 {
            for face in relevant[i] {
                for k in 0..<3 {
                    let j=face.vertex[k], v=xy(p[j])
                    let weight=fade(v.x,core.lo.x,core.hi.x,collar.x)*fade(v.y,core.lo.y,core.hi.y,collar.y)
                    if weight>0 { sides[i][j]=weight }
                }
            }
        }
        guard !sides[0].isEmpty,!sides[1].isEmpty, Set(sides[0].keys).isDisjoint(with:sides[1].keys)
        else { throw Invalid.ambiguousSource }
        // Any triangle incident to an edited vertex must itself belong to the
        // authored front of that same wall. This rules out an unmodelled seam.
        let allowed=relevant.map { Set($0.map(\.ordinal)) }
        for f in 0..<(mesh.indices.count/3) {
            let v=vertex(f)
            let touches=(0..<2).filter { i in (0..<3).contains{ sides[i][v[$0]] != nil } }
            if touches.count>1 || touches.contains(where:{ !allowed[$0].contains(f) }) { throw Invalid.incompletePair }
        }
        var paired:[Pair]=[]
        var pairedFaces=[Set<Int>(),Set<Int>()]
        for a in relevant[0] {
            for b in relevant[1] where a.bounds.concerns(b.bounds) {
                let bounds=Self.clip(a.uv,by:b)
                if bounds.count>=3 {
                    paired.append(.init(inner:a,outer:b,overlap:bounds))
                    pairedFaces[0].insert(a.ordinal); pairedFaces[1].insert(b.ordinal)
                }
            }
        }
        // Validate that every face changed on either wall has a real opposite
        // triangle, not a mirrored or inferred sheet.
        for i in 0..<2 {
            for f in relevant[i] where (0..<3).contains(where:{ sides[i][f.vertex[$0]] != nil }) {
                guard pairedFaces[i].contains(f.ordinal) else { throw Invalid.incompletePair }
            }
        }
        let expectedArea = (footprint.hi.x-footprint.lo.x)*(footprint.hi.y-footprint.lo.y)
        let footprintAreas = relevant.map { faces in faces.reduce(0.0) { sum,f in
            sum + Self.area(Self.clip(f.uv,by:footprint))
        }}
        let pairedFootprintArea = paired.reduce(0.0) { sum,pair in
            sum + Self.area(Self.clip(pair.overlap,by:footprint))
        }
        // Computation-only check on coverage of an already exact oriented mesh.
        let sumRoundoff = Double(32*(paired.count+1))*expectedArea.ulp
        guard (footprintAreas+[pairedFootprintArea]).allSatisfy({ abs($0-expectedArea)<=sumRoundoff })
        else{throw Invalid.incompletePair}
        self.bySide=sides
        self.faceCounts=relevant.map(\.count)
        self.pairs=paired
        self.sourceFrontFaces=relevant
        _=try certify()
    }
    static func cross(_ a:V2,_ b:V2)->Double { a.x*b.y-a.y*b.x }
    static func clip(_ points:[V2],by f:Face)->[V2] {
        var poly=points
        for side in 0..<3 {
            let origin=f.uv[side], edge=f.uv[(side+1)%3]-origin
            guard var prev=poly.last else {return []}
            var result:[V2]=[], g=cross(edge,prev-origin)
            for p in poly {
                let d=cross(edge,p-origin)
                if (d>=0) != (g>=0) { result.append(prev+(p-prev)*(g/(g-d))) }
                if d>=0 { result.append(p) }
                prev=p; g=d
            }
            poly=result
        }
        return poly
    }
    static func clip(_ input:[V2],by rect:Rect)->[V2] {
        var poly=input
        for i in 0..<4 {
            let axis=i/2, lower=i%2==0, bound=lower ? rect.lo[axis]:rect.hi[axis]
            let side:Double=lower ? 1 : -1
            guard var prev=poly.last else { return [] }
            var result:[V2]=[], g=side*(prev[axis]-bound)
            for p in poly {
                let d=side*(p[axis]-bound)
                if (d>=0) != (g>=0) {
                    var w=prev+(p-prev)*(g/(g-d)); w[axis]=bound; result.append(w)
                }
                if d>=0 { result.append(p) }
                prev=p; g=d
            }
            poly=result
        }
        return poly
    }
    static func area(_ a:[V2])->Double {
        guard a.count>=3 else {return 0}
        let origin=a[0]
        return abs((1..<(a.count-1)).reduce(0.0){$0+cross(a[$1]-origin,a[$1+1]-origin)})/2
    }
    func height(_ f:Face,_ p:V2,_ trial:[Int:F])->Double {
        let d=p-f.uv[0], b=Self.cross(d,f.uv[2]-f.uv[0])/f.det
        let c=Self.cross(f.uv[1]-f.uv[0],d)/f.det
        func z(_ i:Int)->Double { Double((trial[i] ?? mesh.positions[i]).z) }
        let a=z(f.vertex.x)
        return a+b*(z(f.vertex.y)-a)+c*(z(f.vertex.z)-a)
    }
    func certify(_ trial:[Int:F]? = nil) throws -> Certificate {
        let state=trial ?? positions
        var minGap=Double.infinity, minCore=Double.infinity
        // Without XY edits each difference is affine on the actual projected
        // triangle intersection; its minimum occurs at a clipped corner.
        for pair in pairs {
            for p in pair.overlap {
                let gap=height(pair.outer,p,state)-height(pair.inner,p,state)
                guard gap.isFinite && gap>0 else {throw Invalid.unorderedWalls}
                minGap=min(minGap,gap)
            }
            for p in Self.clip(pair.overlap,by:footprint) {
                minCore=min(minCore,height(pair.outer,p,state)-height(pair.inner,p,state))
            }
        }
        guard minGap.isFinite, minCore.isFinite else {throw Invalid.incompletePair}
        return .init(pairs:pairs.count,worstGapM:minGap,worstGapInFootprintM:minCore,edits:state.count)
    }
    /// Axial one-sided finite-jaw constraints; the footprint was passed from
    /// the actual rigid faces. Preserve lateral coordinates and the global pivot.
    mutating func step(innerPlane:Double,outerPlane:Double,seconds:Double?,releaseRate:Double) throws -> Certificate {
        guard innerPlane.isFinite,outerPlane.isFinite,innerPlane<outerPlane else {throw Invalid.opposingPlaneOrder}
        var trial:[Int:F]=[:], velocity:[Int:Double]=[:], residual:[Int:Double]=[:]
        for i in 0..<2 {
            let sign:Double=i==0 ? 1 : -1
            let raw = i==0 ? innerPlane : outerPlane
            var face=Float(raw)
            if sign*(Double(face)-raw)<0 { face=i==0 ? face.nextUp:face.nextDown }
            for (id,w) in bySide[i] {
                let v=mesh.positions[id], rest=Double(v.z)
                let required=max(0,sign*(Double(face)-rest))*w
                var shift=0.0, speed=0.0
                if let dt=seconds {
                    let current=shifts[id] ?? 0
                    let prior=speeds[id] ?? 0
                    let decay=exp(-releaseRate*dt), slope=prior+releaseRate*current
                    shift=(current+slope*dt)*decay
                    speed=(prior-releaseRate*slope*dt)*decay
                }
                if shift<required {shift=required; speed=0}
                var z=Float(rest+sign*shift)
                // Float stores the real mesh. Protect the exact half-space,
                // not a sample-sized physics tolerance.
                if w==1, sign*(Double(z)-raw)<0 {
                    z=face
                    shift=sign*(Double(face)-rest)
                    speed=0
                }
                guard z.isFinite else {throw Invalid.nonfinite}
                if v.z != z {
                    trial[id]=F(v.x,v.y,z)
                    velocity[id]=speed
                    residual[id]=shift
                }
            }
        }
        let certificate=try certify(trial)
        // Atomic geometry acceptance. No update becomes visible if the
        // real corresponding layers cease to have positive ordering.
        positions=trial
        shifts=residual
        speeds=velocity
        return certificate
    }
}
