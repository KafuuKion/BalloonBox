import simd

/// Deliberately opt-in, runtime-only, fixed-centre open-chamber experiment.
/// Its currently proven axial placement is not the general import policy.
struct PairedWallExperiment {
    typealias Geometry = ImportedDoublePressMembrane.ToolContact.Geometry
    typealias P = SIMD3<Double>
    typealias F = SIMD3<Float>
    typealias V2 = SIMD2<Double>
    typealias Rect = PairedWallThickness.Rect

    enum Rejection: String, Error {
        case notReady = "请固定气球和两件压具，保持气室开放且膜未加载，在暂停时开始试验。"
        case unsupportedPose = "此双壁实验尚不能处理当前夹具形状或朝向。"
        case unpairedSource = "此处没有可验证的同片内外壁。"
        case toolOutsideAssignedSide = "夹具未保持在此双壁实验原指定的内外侧。"
        case unresolvedGeometry = "此步未能保持内外壁正距且避开夹具，保留上一步形变。"
    }

    private struct Pad {
        let finite: ImportedFinitePadContact
        let low: P
        let high: P
        let geometry: Geometry

        init?(_ geometry: Geometry) {
            guard let finite = ImportedFinitePadContact(geometry, pairedExperiment: true),
                  let bounds = finite.pairedExperimentAxialBounds else { return nil }
            self.finite = finite
            self.geometry = geometry
            low = geometry.origin + P(bounds.lower)
            high = geometry.origin + P(bounds.upper)
        }
        var footprint: Rect { .init(lo:V2(low.x,low.y),hi:V2(high.x,high.y)) }
    }

    private(set) var wall: PairedWallThickness
    private let sourceSupportAnchors: [P]
    private let rearChamberLimit: Double
    private let meshes: [[P]]

    init(chamber: DonutAirChamber, mesh: PhotoMesh, shell: ImportedRigidContact, geometry: [Geometry]) throws {
        guard chamber.matchesGeometry(mesh), geometry.count == 2,
              let inner = Pad(geometry[0]), let outer = Pad(geometry[1]),
              inner.footprint.lo == outer.footprint.lo, inner.footprint.hi == outer.footprint.hi,
              inner.high.z < outer.low.z else { throw Rejection.unsupportedPose }
        let split = geometry[0].origin.z
        let roles = chamber.pairedWallSourceFaces
        let prepared: PairedWallThickness
        do {
            prepared = try PairedWallThickness(mesh:mesh,roles:roles,footprint:inner.footprint,frontAbove:split)
        } catch { throw Rejection.unpairedSource }
        let bounds = try prepared.sourceFrontFaces.map { faces -> (Double,Double) in
            let h = faces.flatMap { face in
                PairedWallThickness.clip(face.uv,by:inner.footprint).map{prepared.height(face,$0,[:])}
            }
            guard let z0=h.min(),let z1=h.max() else {throw Rejection.unpairedSource}
            return (z0,z1)
        }
        // Prove the opposite inner wall over the entire common footprint.
        // Without this, a clear tool outside the ring could be mistaken for a
        // tool in the real chamber. Pairing only an AABB is not enough.
        var area = 0.0, rear = -Double.infinity, faceCount = 0
        let sample = (inner.footprint.lo+inner.footprint.hi)/2
        for row in roles.0 {
            let f=Int(row)*3
            let a=P(mesh.positions[Int(mesh.indices[f])])
            let b=P(mesh.positions[Int(mesh.indices[f+1])])
            let c=P(mesh.positions[Int(mesh.indices[f+2])])
            guard max(a.z,b.z,c.z)<split else {continue}
            let u=V2(a.x,a.y),v=V2(b.x,b.y),w=V2(c.x,c.y)
            let extent=Rect(lo:simd_min(u,simd_min(v,w)),hi:simd_max(u,simd_max(v,w)))
            guard extent.concerns(inner.footprint) else {continue}
            let det=PairedWallThickness.cross(v-u,w-u)
            let overlap=PairedWallThickness.clip([u,v,w],by:inner.footprint)
            let contribution=PairedWallThickness.area(overlap)
            guard contribution>0 else {continue}
            guard det>0 else {throw Rejection.unpairedSource}
            area += contribution
            faceCount += 1
            for p in overlap {
                let s=PairedWallThickness.cross(p-u,w-u)/det
                let t=PairedWallThickness.cross(v-u,p-u)/det
                rear=max(rear,a.z+(b.z-a.z)*s+(c.z-a.z)*t)
            }
        }
        let footprintSize = inner.footprint.hi-inner.footprint.lo
        let footprintArea = footprintSize.x*footprintSize.y
        guard rear.isFinite, abs(area-footprintArea)<=Double(32*(faceCount+1))*footprintArea.ulp else {
            throw Rejection.unpairedSource
        }
        // Bind actual unchanged input placements to their full-area air and
        // exterior intervals; the subsequent solver may then deform them.
        guard inner.low.z>rear, inner.high.z<=bounds[0].0, outer.low.z>=bounds[1].1,
              !shell.hasPlacementPenetration(with:geometry[0].mesh,obstacleOrigin:geometry[0].origin,obstacleRotation:geometry[0].orientation),
              !shell.hasPlacementPenetration(with:geometry[1].mesh,obstacleOrigin:geometry[1].origin,obstacleRotation:geometry[1].orientation)
        else { throw Rejection.toolOutsideAssignedSide }
        sourceSupportAnchors = bounds.map { P(sample.x,sample.y,($0.0+$0.1)/2) }
        meshes = geometry.map(Self.authoredCorners)
        rearChamberLimit = rear
        wall = prepared
    }

    mutating func advance(geometry: [Geometry], shell: ImportedRigidContact, seconds: Double)
        throws -> [ImportedRigidContact.SurfaceContact?] {
        guard geometry.count==2,
              let inner=Pad(geometry[0]),let outer=Pad(geometry[1]),
              [inner,outer].allSatisfy({ $0.footprint.lo==wall.footprint.lo && $0.footprint.hi==wall.footprint.hi }),
              geometry.map(Self.authoredCorners)==meshes else { throw Rejection.unsupportedPose }
        guard inner.low.z>rearChamberLimit, inner.high.z<outer.low.z else {throw Rejection.toolOutsideAssignedSide}
        var next=wall
        do {
            _=try next.step(innerPlane:inner.high.z,outerPlane:outer.low.z,seconds:seconds,releaseRate:30)
        } catch { throw Rejection.unresolvedGeometry }
        guard geometry.allSatisfy({ g in
            !shell.hasPlacementPenetration(with:g.mesh,obstacleOrigin:g.origin,obstacleRotation:g.orientation,positions:next.positions)
        }) else {throw Rejection.unresolvedGeometry}
        let size=wall.footprint.hi-wall.footprint.lo
        let radius=simd_length(size)
        let supports=[inner,outer].enumerated().map { i,pad in
            pad.finite.tangentSupport(index:shell,mesh:wall.mesh,positions:next.positions,
                  loaded:.init(anchor:sourceSupportAnchors[i],axis:i==0 ? [0,0,1]:[0,0,-1],radius:radius))
        }
        wall=next
        return supports
    }

    private static func authoredCorners(_ g: Geometry) -> [P] {
        g.mesh.triangles.indices.flatMap { i in
            let f=g.mesh[i]
            return [f.a,f.b,f.c]
        }
    }

    var clearance: Double? { try? wall.certify().worstGapInFootprintM }
}
