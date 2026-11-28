import Foundation
import simd

/// Restricted no-window component experiment, not wired into SceneState.
/// Fixed translation-only tools on a truly paired, oriented graph patch;
/// no rigid/app state, V17 wire changes, or relaxation of placement checks.
struct ObliquePairedWallConstraint {
    typealias Wall = PairedWallThickness
    typealias Q = SIMD2<Double>
    typealias P = SIMD3<Double>
    typealias F = SIMD3<Float>
    typealias Geometry = ImportedDoublePressMembrane.ToolContact.Geometry
    enum Failure: String, Error {
        case unpairedChamber, unsupportedCap, unreachablePose, crossedJaw, crossedShell, numericalGap
        case unloadedContinuationUnavailable
    }

    struct Witness: Codable, Equatable, Sendable {
        let sourceFace: Int
        let toolFace: Int
        let normal: P
        let point: P
        let restPoint: P
        let vertices: SIMD3<Int>
        let rejectedFreeNormalMotionM: Double
        let wallGapM: Double
    }
    struct Step: Equatable {
        let positions: [Int:F]
        let witness: [Witness?]
        let sharedExteriorWitness: Witness?
        let positiveFilmGapM: Double
        let supportRadius: Double
    }
    private struct CapFace {
        let index: Int
        let a: P
        let b: P
        let c: P
        let normal: P
        func at(_ origin: P) -> Wall.Face {
            let xy = [a,b,c].map { Q($0.x+origin.x,$0.y+origin.y) }
            let lo = simd_min(xy[0],simd_min(xy[1],xy[2]))
            let hi = simd_max(xy[0],simd_max(xy[1],xy[2]))
            return .init(ordinal:index,vertex:.zero,bounds:.init(lo:lo,hi:hi),uv:xy,
                det:Wall.cross(xy[1]-xy[0],xy[2]-xy[0]))
        }
        func height(_ xy: Q, _ origin: P) -> Double {
            origin.z+a.z-(normal.x*(xy.x-origin.x-a.x)+normal.y*(xy.y-origin.y-a.y))/normal.z
        }
    }
    private struct Edge: Hashable {
        let first: P
        let second: P
        init(_ a:P,_ b:P) {
            let ascending = a.x != b.x ? a.x<b.x : a.y != b.y ? a.y<b.y : a.z<b.z
            first=ascending ? a:b; second=ascending ? b:a
        }
    }
    private struct Cap {
        let geo: Geometry
        let footprint: Wall.Rect
        let minZ: Double
        let maxZ: Double
        let faces: [CapFace]

        init(_ geo: Geometry, sign: Double) throws {
            guard !geo.mesh.isEmpty, geo.mesh.triangles.allSatisfy(\.isClosedPlacementFace) else {
                throw Failure.unsupportedCap
            }
            self.geo=geo
            var minP=P(repeating:.infinity),maxP=P(repeating: -.infinity)
            var triangles:[CapFace]=[], incidences:[Edge:Int]=[:]
            for f in geo.mesh.triangles.indices {
                let face=geo.mesh[f]
                let a=geo.orientation.act(face.a), b=geo.orientation.act(face.b), c=geo.orientation.act(face.c)
                minP=simd_min(minP,simd_min(a,simd_min(b,c)))
                maxP=simd_max(maxP,simd_max(a,simd_max(b,c)))
                let un=simd_cross(b-a,c-a)
                guard sign*un.z>0 else {continue}
                let n=simd_normalize(un)
                let cap=CapFace(index:f,a:a,b:sign>0 ? b:c,c:sign>0 ? c:b,normal:n)
                for (i,j) in [(a,b),(b,c),(c,a)] {incidences[Edge(i,j),default:0]+=1}
                triangles.append(cap)
            }
            let rect=Wall.Rect(lo:Q(minP.x,minP.y),hi:Q(maxP.x,maxP.y))
            let width=rect.hi-rect.lo
            guard !triangles.isEmpty,width.x>0,width.y>0 else {throw Failure.unsupportedCap}
            let boundary=try incidences.compactMap { edge,n -> Edge? in
                if n==2 { return nil }
                let a=edge.first,b=edge.second
                guard n==1, (a.x==b.x && (a.x==rect.lo.x || a.x==rect.hi.x)) ||
                            (a.y==b.y && (a.y==rect.lo.y || a.y==rect.hi.y))
                else {throw Failure.unsupportedCap}
                return edge
            }
            // Closed original mesh; exactly one connected cap perimeter,
            // with no projected hole, overlap, back cap, or missing triangle.
            var connected: [P:[P]] = [:]
            for e in boundary { connected[e.first,default:[]].append(e.second); connected[e.second,default:[]].append(e.first) }
            guard let start=connected.keys.first, connected.values.allSatisfy({$0.count==2}) else {throw Failure.unsupportedCap}
            var pending=[start], visited:Set<P>=[]
            while let p=pending.popLast() {
                if visited.insert(p).inserted {pending.append(contentsOf:connected[p] ?? [])}
            }
            let area=triangles.reduce(0.0){$0+$1.at(.zero).det/2}, expected=width.x*width.y
            guard visited.count==connected.count,abs(area-expected)<=Double(64*(triangles.count+1))*expected.ulp
            else {throw Failure.unsupportedCap}
            faces=triangles; footprint=rect; minZ=minP.z; maxZ=maxP.z
        }

        func rectangle(_ origin:P) -> Wall.Rect {
            let d=Q(origin.x,origin.y)
            return .init(lo:footprint.lo+d,hi:footprint.hi+d)
        }
    }
    private struct Row {
        let source: Wall.Face
        let barycentric: P
        let xy: Q
        let tool: CapFace
        let planeZ: Double
    }
    private let wall: Wall
    private let caps: [Cap]
    private let shell: ImportedRigidContact
    private let rear: Double

    init(chamber: DonutAirChamber, mesh: PhotoMesh, shell:ImportedRigidContact,
         inner: Geometry, outer: Geometry, contactNeighborhood: [P]) throws {
        guard chamber.matchesGeometry(mesh) else {throw Failure.unpairedChamber}
        self.shell=shell
        let inside=try Cap(inner,sign:1),outside=try Cap(outer,sign:-1)
        caps=[inside,outside]
        let innerRect=inside.rectangle(inner.origin)
        let envelope=contactNeighborhood.reduce(innerRect){$0.union(outside.rectangle($1))}
        let pair=try Wall(mesh:mesh,roles:chamber.pairedWallSourceFaces,footprint:envelope,frontAbove:inner.origin.z)
        wall=pair

        // Prove there is an actual rear inner wall under the full fixed
        // chamber-tool footprint, not the visible central through-hole.
        var rearArea=0.0, maxRear = -Double.infinity, count=0
        let footprint=innerRect.hi-innerRect.lo
        let area=footprint.x*footprint.y
        for k in chamber.pairedWallSourceFaces.0 {
            let i=Int(k)*3
            let a=P(mesh.positions[Int(mesh.indices[i])]),b=P(mesh.positions[Int(mesh.indices[i+1])]),c=P(mesh.positions[Int(mesh.indices[i+2])])
            guard max(a.z,b.z,c.z)<inner.origin.z else {continue}
            let u=Q(a.x,a.y),v=Q(b.x,b.y),w=Q(c.x,c.y)
            let bounds=Wall.Rect(lo:simd_min(u,simd_min(v,w)),hi:simd_max(u,simd_max(v,w)))
            guard bounds.concerns(innerRect) else {continue}
            let polygon=Wall.clip([u,v,w],by:innerRect), a0=Wall.area(polygon)
            guard a0>0 else {continue}
            let det=Wall.cross(v-u,w-u)
            guard det>0 else {throw Failure.unpairedChamber}
            count+=1;rearArea+=a0
            for p in polygon {
                maxRear=max(maxRear,a.z+Wall.cross(p-u,w-u)/det*(b.z-a.z)+Wall.cross(v-u,p-u)/det*(c.z-a.z))
            }
        }
        guard maxRear.isFinite,abs(rearArea-area)<=Double(64*(count+1))*area.ulp,
              inside.minZ+inner.origin.z>maxRear else {throw Failure.unpairedChamber}
        rear=maxRear
        try verifyUnloaded(exterior:outer.origin)
        let insideRows=rows(side:0,origin:inner.origin)
        guard !insideRows.isEmpty, insideRows.allSatisfy({
            dot($0.source,$0.barycentric,[:]) >= $0.planeZ
        }) else {throw Failure.unpairedChamber}
    }

    var exteriorStartsBeyondSource: Bool {
        guard let bounds=shell.nodes.first?.bounds else {return false}
        return caps[1].minZ+caps[1].geo.origin.z > Double(bounds.upper.z)
    }

    func containsContactChart(exterior origin:P)->Bool {
        let r=caps[1].rectangle(origin)
        return wall.footprint.contains(r.lo) && wall.footprint.contains(r.hi)
    }

    /// Use only before local contact has begun; moving out of the chart
    /// during any loaded continuation cannot silently discard deformation.
    func verifyUnloaded(exterior origin:P) throws {
        let origins=[caps[0].geo.origin,origin]
        guard caps[0].maxZ+origins[0].z<caps[1].minZ+origins[1].z else {throw Failure.crossedJaw}
        guard caps.indices.allSatisfy({ i in
            let tool=caps[i].geo
            return !shell.hasPlacementPenetration(with:tool.mesh,obstacleOrigin:origins[i],obstacleRotation:tool.orientation)
        }) else {throw Failure.crossedShell}
    }

    #if BALLOONBOX_PAIRED_WALL_QA
    /// Keep the last certified film for the entire actual rigid path. After
    /// the exterior tool reaches its requested pose, certify the film's
    /// vertical return with every tool fixed. The preceding step has already
    /// certified the unedited endpoint and both assigned tool placements.
    func verifySideWithdrawal(from start: P, to end: P, positions: [Int: F],
                              otherTools: [Geometry]) throws {
        let inner = caps[0].geo
        let exterior = caps[1].geo
        // With a straight translation, the closest separation between the
        // assigned tool slabs is attained at one of the two endpoints.
        guard caps[0].maxZ + inner.origin.z < caps[1].minZ + min(start.z, end.z)
        else { throw Failure.crossedJaw }
        let startPose = ImportedRigidContact.Pose(position: start, orientation: exterior.orientation)
        let endPose = ImportedRigidContact.Pose(position: end, orientation: exterior.orientation)
        guard !shell.hasTranslationSurfaceContact(with: exterior.mesh, from: startPose, to: end,
                                                  positions: positions),
              !shell.hasVerticalReturnSurfaceContact(with: exterior.mesh, at: endPose, positions: positions) else {
            throw Failure.crossedShell
        }

        let innerPose = ImportedRigidContact.Pose(position: inner.origin, orientation: inner.orientation)
        guard !shell.hasVerticalReturnSurfaceContact(with: inner.mesh, at: innerPose, positions: positions)
        else { throw Failure.crossedShell }

        for tool in otherTools {
            let inverse = tool.orientation.inverse
            let relativeStart = ImportedRigidContact.Pose(position: inverse.act(start - tool.origin),
                                                          orientation: inverse * exterior.orientation)
            let relativeEnd = inverse.act(end - tool.origin)
            guard !tool.mesh.hasPlacementPenetration(with: exterior.mesh, obstacleOrigin: relativeStart.position,
                                                     obstacleRotation: inverse * exterior.orientation),
                  !tool.mesh.hasTranslationSurfaceContact(with: exterior.mesh, from: relativeStart, to: relativeEnd) else {
                throw Failure.crossedJaw
            }
            let pose = ImportedRigidContact.Pose(position: tool.origin, orientation: tool.orientation)
            guard !shell.hasPlacementPenetration(with: tool.mesh, obstacleOrigin: tool.origin,
                                                 obstacleRotation: tool.orientation, positions: positions),
                  !shell.hasVerticalReturnSurfaceContact(with: tool.mesh, at: pose, positions: positions) else {
                throw Failure.crossedShell
            }
        }
    }
    /// An out-of-chart endpoint needs no paired solve once both the
    /// complete path and the return to the exact authored film are clear.
    func unloadBeyondContactChart(from start: P, to end: P, positions: [Int: F],
                                  otherTools: [Geometry]) throws -> Step {
        try verifyUnloaded(exterior: end)
        try verifySideWithdrawal(from: start, to: end, positions: positions, otherTools: otherTools)
        let certificate = try wall.certify([:])
        return .init(positions: [:], witness: [nil, nil], sharedExteriorWitness: nil,
                     positiveFilmGapM: certificate.worstGapM,
                     supportRadius: simd_length(wall.footprint.hi - wall.footprint.lo))
    }
    #endif

    /// One geometric equilibrium in a local graph. The exterior constraint
    /// drives the paired inner wall toward the same displacement; the fixed
    /// chamber cap contributes its own independent reaction. Neither
    /// reaction measures a physical force or a calibrated spring.
    func step(exterior origin:P) throws -> Step {
        let origins=[caps[0].geo.origin,origin]
        guard containsContactChart(exterior:origin) else {throw Failure.unreachablePose}
        guard caps[0].minZ+origins[0].z>rear,
              caps[0].maxZ+origins[0].z<caps[1].minZ+origins[1].z else {throw Failure.crossedJaw}
        let rows=caps.indices.map{self.rows(side:$0,origin:origins[$0])}
        guard rows.allSatisfy({ !$0.isEmpty }) else {throw Failure.unreachablePose}
        var z:[Int:Double]=[:]
        let outer=try project(rows[1],sign:-1,into:&z)
        // Transport actual local outer deflection across its verified paired
        // original wall, not along the drag vector or from global bounds.
        if outer.peak>0 {
            let active=Set(z.keys)
            let changed=wall.sourceFrontFaces[1].filter { f in
                (0..<3).contains { active.contains(f.vertex[$0]) }
            }
            for id in wall.bySide[0].keys {
                let p=wall.mesh.positions[id], uv=Q(Double(p.x),Double(p.y))
                for f in changed where f.bounds.contains(uv) {
                    let b=Self.barycentric(f,uv)
                    guard (0..<3).allSatisfy({b[$0]>=0}) else {continue}
                    let lead=dot(f,b,z)-dot(f,b,[:])
                    if lead<0 {z[id]=Double(Float(Double(p.z)+lead))}
                    break
                }
            }
        }
        let inner=try project(rows[0],sign:1,into:&z)
        var final:[Int:F]=[:]
        for (i,p) in z {
            let old=wall.mesh.positions[i], new=Float(p)
            guard new.isFinite else {throw Failure.numericalGap}
            if new != old.z {final[i]=F(old.x,old.y,new)}
        }
        let archived=final.mapValues{Double($0.z)}
        var witnesses:[Witness?]=[]
        var sharedOuter:Witness?
        let chamberFootprint=caps[0].rectangle(origins[0])
        for (i,load) in [inner,outer].enumerated() {
            let sign:Double=i==0 ? 1 : -1
            var closest:Witness?
            for (j,row) in rows[i].enumerated() {
                let height=dot(row.source,row.barycentric,archived)
                let gap=sign*(height-row.planeZ)*abs(row.tool.normal.z)
                guard gap>=0 else {throw Failure.numericalGap}
                if load.activeRows.contains(j) {
                    let witness = Witness(sourceFace:row.source.ordinal,toolFace:row.tool.index,normal:row.tool.normal,
                                   point:P(row.xy.x,row.xy.y,height),
                                   restPoint:P(row.xy.x,row.xy.y,dot(row.source,row.barycentric,[:])),
                                   vertices:row.source.vertex,rejectedFreeNormalMotionM:load.peak,wallGapM:gap)
                    if gap<(closest?.wallGapM ?? .infinity) { closest=witness }
                    if i==1, chamberFootprint.contains(row.xy), gap<(sharedOuter?.wallGapM ?? .infinity) {
                        sharedOuter=witness
                    }
                }
            }
            witnesses.append(closest)
        }
        let certificate=try wall.certify(final)
        guard caps.indices.allSatisfy({ i in
            let g=caps[i].geo
            return !shell.hasPlacementPenetration(with:g.mesh,obstacleOrigin:origins[i],
                      obstacleRotation:g.orientation,positions:final)
        }) else {throw Failure.crossedShell}
        return .init(positions:final,witness:witnesses,sharedExteriorWitness:sharedOuter,positiveFilmGapM:certificate.worstGapM,
                     supportRadius:simd_length(wall.footprint.hi-wall.footprint.lo))
    }

    private func rows(side:Int,origin:P) -> [Row] {
        let cap=caps[side], rect=cap.rectangle(origin)
        let shellFaces=wall.sourceFrontFaces[side].filter{$0.bounds.concerns(rect)}
        return cap.faces.flatMap { tool -> [Row] in
            let face=tool.at(origin)
            return shellFaces.filter{$0.bounds.concerns(face.bounds)}.flatMap { s -> [Row] in
                Wall.clip(s.uv,by:face).map { p in
                    .init(source:s,barycentric:Self.barycentric(s,p),xy:p,tool:tool,planeZ:tool.height(p,origin))
                }
            }
        }
    }

    private static func barycentric(_ f:Wall.Face,_ p:Q)->P {
        let d=p-f.uv[0], b=Wall.cross(d,f.uv[2]-f.uv[0])/f.det, c=Wall.cross(f.uv[1]-f.uv[0],d)/f.det
        return P(1-b-c,b,c)
    }
    private func dot(_ f:Wall.Face,_ w:P,_ z:[Int:Double])->Double {
        func at(_ lane:Int)->Double {let id=f.vertex[lane];return z[id] ?? Double(wall.mesh.positions[id].z)}
        let a=at(0)
        return a+w.y*(at(1)-a)+w.z*(at(2)-a)
    }
    private func project(_ rows:[Row],sign:Double,into z:inout [Int:Double]) throws -> (peak:Double,activeRows:Set<Int>) {
        var peak=0.0,active:Set<Int>=[]
        for (i,row) in rows.enumerated() {
            let h=dot(row.source,row.barycentric,z)
            let deficit=sign*(row.planeZ-h)
            guard deficit>0 else {continue}
            peak=max(peak,deficit*abs(row.tool.normal.z));active.insert(i)
            // N⋅(X-Q) >= 0 on each actual clipped triangle polygon.
            // Taking its vertical component preserves the already proven
            // common graph; consecutive rows on a wall never push oppositely.
            let w=simd_max(row.barycentric,P.zero)
            let divisor=simd_dot(w,w)
            guard divisor>0 else {throw Failure.numericalGap}
            // One ULP of *stored coordinates*, not a contact/physics tolerance.
            let rounding=Double(Float(row.planeZ).ulp)
            let step=(deficit+rounding)/divisor
            for lane in 0..<3 where w[lane]>0 {
                let index=row.source.vertex[lane], old=z[index] ?? Double(wall.mesh.positions[index].z)
                let target=old+sign*step*w[lane]
                var stored=Float(target)
                if sign*(Double(stored)-target)<0 { stored=sign>0 ? stored.nextUp:stored.nextDown }
                guard stored.isFinite,wall.bySide[sign>0 ? 0 : 1][index] != nil else {throw Failure.unreachablePose}
                z[index]=Double(stored)
            }
        }
        return (peak,active)
    }
}
