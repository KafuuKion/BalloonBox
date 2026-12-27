import Foundation
import simd

/// The local contact geometry belongs to the committed frame. A paused editor
/// may have moved or deleted the prop before this wall is restored from history.
struct SurfaceContact: Codable, Equatable, Sendable {
    let centre: DynamicsPoint
    let half: DynamicsPoint
    let rotation: SIMD4<Double>?

    var primitive: ContactPrimitive {
        if let rotation {
            return ContactPrimitive(centre: centre, rotation: simd_quatd(vector: rotation), half: half)
        }
        return ContactPrimitive(centre: centre, radius: half.x)
    }

    var valid: Bool {
        simd_length_squared(centre).isFinite && simd_length_squared(half).isFinite &&
            simd_reduce_min(half) > 0 && (rotation.map { abs(simd_length_squared($0) - 1) < 1e-6 } ?? true)
    }

    func scaled(by s: Double) -> Self {
        Self(centre: centre * s, half: half * s, rotation: rotation)
    }
}

/// Both walls join the two cut loops of a separately meshed rolled lip.
/// Carry the join's directions with the lip when the membrane bends back.
/// All lengths are measured on the asset, in its local frame.
private struct RollBinding: Sendable {
    typealias V = DynamicsPoint
    private struct Sample: Sendable {
        let index: Int
        let height, falloff: Double
    }
    private let seam: [(Int,V)]
    private let band: [Sample]
    private let envelope: [Int]
    private let bead: ContactBounds
    private let origin: V
    private let radius, inner, outer, depth, offset: Double

    init?(_ mesh: PhotoMesh, _ count: Int, _ contactNodes: [Int], _ contacts: [DynamicsTriangle]) {
        guard mesh.positions.count > 2*count, let roles = mesh.latexFaces else { return nil }
        var ids = Set<Int>()
        for range in roles.rolledLip {
            for k in (range.lowerBound*3)..<(range.upperBound*3) {
                let i = Int(mesh.indices[k])
                if i < 2*count { ids.insert(i % count) }
            }
        }
        guard ids.count >= 3 else { return nil }
        func middle(_ i: Int) -> V {
            0.5 * (V(mesh.positions[i]) + V(mesh.positions[i+count]))
        }
        let rim = ids.sorted()
        let c = rim.reduce(V.zero) { $0 + middle($1) } / Double(rim.count)
        func radial(_ v: V) -> Double { simd_length(SIMD2(v.x-c.x,v.z-c.z)) }
        let r = rim.reduce(0.0) { $0 + radial(middle($1)) } / Double(rim.count)
        var lo = Double.infinity, hi = -lo, low = lo, top = hi
        for v in mesh.positions.dropFirst(2*count) {
            let distance = radial(V(v))
            lo = min(lo,distance); hi = max(hi,distance)
            low = min(low,Double(v.y)); top = max(top,Double(v.y))
        }
        guard r > 0, top > low else { return nil }
        var directions: [(Int,V)] = [], gauge = 0.0
        for i in rim {
            let delta = V(mesh.positions[i])-V(mesh.positions[i+count])
            let length = simd_length(delta)
            guard length > 0 else { return nil }
            directions.append((i,delta/length))
            gauge = max(gauge,length*0.5)
        }
        seam = directions
        origin = V(c.x,top,c.z)
        radius = r; inner = lo; outer = hi; depth = top-low; offset = gauge
        // A cubic bend returns to zero displacement and slope over three
        // opening radii. Its maximum response is one radius from the join.
        var samples: [Sample] = []
        for i in 0..<count {
            let p = middle(i)
            let z = ids.contains(i) ? 0 : max(0,p.y-top)
            guard z < 3*r && radial(p) < hi + 3*r else { continue }
            let a = 1-z/(3*r)
            samples.append(Sample(index:i,height:z,falloff:a*a))
        }
        band = samples

        // Moving the middle changes the incident normals as well. Bound
        // both rings of affected faces and the coarser picking triangles.
        var touched = [Bool](repeating: false, count: count)
        for sample in samples { touched[sample.index] = true }
        let displaced = touched
        let list = mesh.indices
        for _ in 0..<2 {
            let last = touched
            for f in 0..<roles.innerWall.lowerBound {
                let k = 3*f
                let i = Int(list[k]), j = Int(list[k+1]), l = Int(list[k+2])
                if last[i] || last[j] || last[l] {
                    touched[i] = true; touched[j] = true; touched[l] = true
                }
            }
        }
        for t in contacts {
            let i = contactNodes[Int(t.x)], j = contactNodes[Int(t.y)], k = contactNodes[Int(t.z)]
            if displaced[i] || displaced[j] || displaced[k] {
                touched[i] = true; touched[j] = true; touched[k] = true
            }
        }
        envelope = touched.indices.filter { touched[$0] }
        bead = ContactBounds(low: V(c.x-hi,low,c.z-hi), high: V(c.x+hi,top,c.z+hi))
    }

    // A mesh's enclosing sphere may cover the entire band even when
    // every real facet is well clear of the neck. Bound the available
    // excursion against its actual faces, with no dependence on pose history.
    func clearance(_ mid: [V], _ walls: [Float], _ pose: (simd_quatd,V)?,
                   _ queries: [SurfaceMeshQuery]) -> Double? {
        let extent = offset + 3 * radius
        var box = bead
        if let (q,t) = pose {
            let centre = q.act((bead.low + bead.high) * 0.5) + t
            box = ContactPrimitive(centre: centre, rotation: q, half: (bead.high - bead.low) * 0.5).bounds
        }
        var half = 0.0
        for i in envelope {
            box.low = simd_min(box.low,mid[i])
            box.high = simd_max(box.high,mid[i])
            half = max(half,0.5*Double(walls[i]))
        }
        let size = simd_reduce_max(simd_max(simd_abs(box.low),simd_abs(box.high)))
        // Cover rounding at the midpoint and both Float skin endpoints.
        let padding = half + 4 * Double(Float(size + extent + half).ulp)
        let region = ContactPrimitive(centre: (box.low + box.high) * 0.5,
                                      rotation: simd_quatd(real: 1, imag: .zero),
                                      half: (box.high - box.low) * 0.5)
        var limit = extent + padding, checked = false
        for query in queries {
            let sphere = query.bound
            let near = simd_clamp(sphere.centre,box.low,box.high)
            if simd_distance(near,sphere.centre)-sphere.half.x >= limit { continue }
            checked = true
            query.visit(box,limit) { tri,_ in
                // Any separating axis certifies a lower bound on the
                // true distance. A gap equal to the current limit is enough.
                if limit > padding {
                    limit = min(limit, region.separation(from: tri, margin: limit).gap)
                }
            }
            if limit <= padding { return 0 }
        }
        return checked ? max(0,limit-padding) : nil
    }

    func bend(_ mid: inout [V], _ walls: [Float], _ pose: (simd_quatd,V)?,
              _ bounds: [SurfaceContact], _ planes: [SIMD4<Double>],
              directCount: Int, meshRoom: Double?) -> Double {
        let up = pose?.0.act(V(0,1,0)) ?? V(0,1,0)
        let centre = pose.map { $0.0.act(origin)+$0.1 } ?? origin
        var lower = V(repeating: .infinity), upper = -lower
        var slope = 0.0, width = 0.0
        for sample in band {
            let i = sample.index, x = mid[i], h = 0.5*Double(walls[i])
            lower = simd_min(lower,x); upper = simd_max(upper,x)
            width = max(width,h)
            let z = sample.height
            guard z > 0, z < 2*radius else { continue }
            let v = x-centre, y = simd_dot(v,up)
            let r = simd_length(v-y*up)
            // Only the finite annulus can support a returning fold. Leave
            // the opening clear and taper this response away from the roll.
            let distance = max(0,inner-r-h,r-outer-h)
            let weight = max(0,1-distance/depth)*min(1,2-z/radius)
            let gap = min(2*depth+h, max(0,h-y-offset*sample.falloff))
            slope = max(slope, weight*gap/(z*max(sample.falloff,0.25)))
        }
        // External contact already fixes the display surface. Allow the
        // bend only in the clearance left by the prop and support planes.
        // Fade over the full length of the transition. A prop can
        // otherwise release the entire band within one frame.
        let extent = offset+3*radius
        var gap = Double.infinity, cover = Double.infinity
        for (index,contact) in bounds.enumerated() {
            let distance: Double
            if contact.rotation == nil {
                // Mesh contacts also store their enclosing sphere. At a
                // corner of the band the sphere can clear the neck well
                // before its axis-aligned box does.
                let nearest = simd_clamp(contact.centre,lower,upper)
                distance = simd_distance(contact.centre,nearest)-contact.half.x
            } else {
                let box = contact.primitive.bounds
                distance = simd_reduce_max(simd_max(lower-box.high,box.low-upper))
            }
            if index < directCount { gap = min(gap,distance) }
            else { cover = min(cover,distance) }
        }
        for plane in planes {
            let n = V(plane.x,plane.y,plane.z)
            gap = min(gap,simd_reduce_add(simd_min(lower*n,upper*n))+plane.w)
        }
        let broad = min(1,max(0,(min(gap,cover)-width)/extent))
        gap = min(gap,meshRoom.map { width + $0 } ?? cover)
        let amount = min(1,max(0,(gap-width)/extent))
        guard amount > 0 else { return 0 }
        // z(1-z/3r)^2 peaks at 4r/9. Keep the additional excursion
        // within one radius of the join even for a collapsed neck.
        slope = min(slope,9.0/4.0)
        // The uniform bend can flatten a returning fold against the rim:
        // its axial advance vanishes while the radial tangent reverses.
        // Recover a local departure angle before taking wall normals. Only
        // use the excursion left by the peak of the uniform bend.
        let reserve = amount*radius*max(0,1-4*slope/9)
        let freedom = min(1,max(0,(gap-width-offset-radius)/(2*radius)))
        let response = min(1,slope)*freedom
        func taper(_ distance: Double) -> Double {
            let a = min(1,max(0,2-distance))
            return a*a*(3-2*a)
        }
        for sample in band {
            let i = sample.index, z = sample.height
            // Additional room along the actual mesh is for the joint.
            // Fade its seam lift over two bead depths so a separate fold
            // high in the throat keeps its existing position and tangent.
            var step = amount*((offset+z*slope)*sample.falloff)
            if amount > broad {
                step -= (amount-broad)*(1-taper(z/depth))*offset*sample.falloff
            }
            if reserve > 0, response > 0, z > 0, z < 2*radius {
                let rise = simd_dot(mid[i]-centre,up)+amount*z*slope*sample.falloff
                if abs(rise) < 2*depth {
                    // The departure slope starts at depth/radius. Its rise
                    // peaks at half the roll depth one radius from the seam.
                    let u = z/radius, scale = depth*u/(1+u*u)
                    let ratio = rise/scale
                    let weight = taper(u)*taper(abs(rise)/depth)
                    step += min(reserve,response*weight*scale/(1+ratio*ratio))
                }
            }
            mid[i] += step*up
        }
        return amount
    }

    func attach(_ field: inout [V], _ pose: (simd_quatd,V)?, _ amount: Double) {
        for (i,n) in seam {
            let direction = pose?.0.act(n) ?? n
            let mixed = (1-amount)*field[i] + amount*direction
            if simd_length_squared(mixed) > 0 { field[i] = simd_normalize(mixed) }
        }
    }
}

/// Scatter the solved material nodes onto both walls of the original mesh.
/// Picking and surface loads use the transpose of the position interpolation.
struct AssetSurface: Sendable {
    private let template: PhotoMesh
    private let binding: RollBinding?
    private var creases: SurfaceCreases
    private let scale: Double
    private let stride: Int
    private let starts: [Int32]
    private let indices: [Int32]
    private let weights: [Double]
    private let faces: [DynamicsTriangle]

    // OpenBalloon.ContactTopology connects a subset of rendered vertices. Its
    // chords differ from both the simulation cage and the fine display faces.
    private let contactNodes: [Int]
    private let contactFaces: [DynamicsTriangle]
    private let splits: [SIMD2<Int32>]
    private let reduction: RingGrid?
    private let interpolated: [Int]

    enum Sampling {
        case subdivision(SubdivisionStencil)
        case rings(columns: Int, segments: Int, rings: Int, lip: Int, along: Int, around: Int)
    }

    init(template: PhotoMesh, stride: Int, sampling: Sampling,
         contactNodes: [Int], contactTriangles: [DynamicsTriangle], creases: SurfaceCreases, scale: Double, reduction: RingGrid?) {
        self.reduction = reduction
        self.creases = creases
        binding = RollBinding(template,stride,contactNodes,contactTriangles)
        self.scale = scale
        self.contactNodes = contactNodes
        var retained = [Bool](repeating: false, count: stride)
        for v in contactNodes { retained[v] = true }
        interpolated = (0..<stride).filter { !retained[$0] }
        contactFaces = contactTriangles.map { t in
            DynamicsTriangle(Int32(contactNodes[Int(t.x)]), Int32(contactNodes[Int(t.y)]), Int32(contactNodes[Int(t.z)]))
        }
        self.template = template
        self.stride = stride
        let count = template.latexFaces!.innerWall.lowerBound
        let list = template.indices
        faces = (0..<count).map { i in
            let k = i * 3
            return DynamicsTriangle(Int32(list[k]), Int32(list[k + 1]), Int32(list[k + 2]))
        }
        let columns: Int, m: Int, rings: Int, lip: Int, along: Int, around: Int
        switch sampling {
        case .subdivision(let stencil):
            splits = stencil.splitEdges
            starts = stencil.starts
            indices = stencil.indices
            weights = stencil.weights
            return
        case let .rings(c, segments, rows, bead, u, v):
            splits = []
            (columns, m, rings, lip, along, around) = (c, segments, rows, bead, u, v)
        }
        let pole = rings * m
        func spline(_ t: Double) -> SIMD4<Double> {
            let q = t * t, r = q * t
            return 0.5 * SIMD4(-r + 2 * q - t, 3 * r - 5 * q + 2, -3 * r + 4 * q + t, r - q)
        }
        let u = (0..<along).map { spline(Double($0) / Double(along)) }
        let v = (0..<around).map { spline(Double($0) / Double(around)) }
        var starts = [Int32](repeating: 0, count: stride + 1)
        var indices = [Int32](), weights = [Double]()
        for i in (lip * columns)..<(stride - 1) {
            let row = i / columns - lip, col = i % columns
            let s = u[row % along], t = v[col % around]
            for a in 0..<4 where s[a] != 0 {
                let r = min(rings, max(0, row / along + a - 1))
                for b in 0..<4 where t[b] != 0 {
                    let c = (col / around + b + m - 1) % m
                    indices.append(Int32(r == rings ? pole : r * m + c))
                    weights.append(s[a] * t[b])
                }
            }
            starts[i + 1] = Int32(indices.count)
        }
        indices.append(Int32(pole))
        weights.append(1)
        starts[stride] = Int32(indices.count)
        self.starts = starts
        self.indices = indices
        self.weights = weights
    }

    // Only the faces transported rigidly by the rim belong to this
    // support. The open boundary and flexible neck remain material faces.
    func fixedRoll(at position: DynamicsPoint, rotation: simd_quatd) -> DynamicsRoll.Source? {
        guard let roles = template.latexFaces else { return nil }
        var lookup = [Int32](repeating: -1, count: template.positions.count)
        var vertices = [V](), triangles = [DynamicsTriangle]()
        let indices = template.indices
        func anchored(_ i: UInt32) -> Bool {
            let j = Int(i)
            return j >= 2*stride || starts[j%stride] == starts[j%stride+1]
        }
        func index(_ i: UInt32) -> Int32 {
            if lookup[Int(i)] >= 0 { return lookup[Int(i)] }
            let j = Int32(vertices.count)
            vertices.append(position + rotation.act(V(template.positions[Int(i)])))
            lookup[Int(i)] = j
            return j
        }
        for band in roles.rolledLip {
            for f in band {
                let a = indices[3*f], b = indices[3*f+1], c = indices[3*f+2]
                if anchored(a) && anchored(b) && anchored(c) {
                    triangles.append(DynamicsTriangle(index(a),index(b),index(c)))
                }
            }
        }
        guard !triangles.isEmpty else { return nil }
        let centre = vertices.reduce(.zero,+) / Double(vertices.count)
        // Contact is solved in Double. The displayed rim and obstacle pose
        // are published in Float, in the asset's local coordinate system.
        let extent = vertices.reduce(0.0) { max($0, simd_distance($1,position)) }
        let clearance = 2 * Double(Float(extent).ulp)
        return DynamicsRoll.Source(centre: centre, points: vertices.map { $0 - centre },
                                   faces: triangles, clearance: clearance)
    }

    mutating func bindRelief(_ mesh: PhotoMesh, peak: Double) {
        guard creases.needsRelief else { return }
        let cage = contactNodes.map { (V(mesh.positions[$0]) + V(mesh.positions[$0+stride])) * 0.5 }
        var relief = creases
        relief.bindRelief(mesh, faces: faces, peak: peak) { i in
            var v = V.zero
            for k in range(i) { v += weights[k] * cage[Int(indices[k])] }
            return v
        }
        creases = relief
    }

    private func range(_ vertex: Int) -> Range<Int> {
        guard vertex >= 0 && vertex < 2 * stride else { return 0..<0 }
        let i = vertex % stride
        return Int(starts[i])..<Int(starts[i + 1])
    }

    func node(_ vertex: Int) -> Int? {
        range(vertex).max { weights[$0] < weights[$1] }.map { Int(indices[$0]) }
    }

    func accumulate(_ vertex: Int, weight: Double, into nodes: inout [Double], reduction: RingGrid?) {
        for k in range(vertex) {
            let i = Int(indices[k]), w = weight * weights[k]
            if let reduction { reduction.accumulate(i, weight: w, into: &nodes) }
            else { nodes[i] += w }
        }
    }

    func mesh(_ x: [DynamicsPoint], thickness: [Double], lip: (simd_quatd, DynamicsPoint)?, air: Double,
              contacts: [SurfaceContact], nodes: [DynamicsPoint], triangles: [DynamicsTriangle],
              peerPlanes: [SIMD4<Double>], meshPatch: SurfaceMeshPatch?, queries: [SurfaceMeshQuery],
              capture: (SurfaceMeshPatch) -> Void) -> PhotoMesh {
        var positions = template.positions, normals = template.normals!, walls = template.wallThickness!
        // The free balloon's pivot follows its bulk. The bead follows the actual
        // rim, which can turn independently when a contact bends the neck.
        if let (q, t) = lip {
            for i in positions.indices where i >= 2 * stride || starts[i % stride] == starts[i % stride + 1] {
                positions[i] = SIMD3<Float>(q.act(DynamicsPoint(positions[i])) + t)
                normals[i] = SIMD3<Float>(q.act(DynamicsPoint(normals[i])))
            }
        }
        var mid = [DynamicsPoint](repeating: .zero, count: stride)
        for i in 0..<stride {
            let row = Int(starts[i])..<Int(starts[i + 1])
            if row.isEmpty {
                mid[i] = 0.5 * (DynamicsPoint(positions[i]) + DynamicsPoint(positions[i + stride]))
                continue
            }
            var p = DynamicsPoint.zero, width = 0.0, total = 0.0
            for k in row {
                let j = Int(indices[k]), w = weights[k]
                p += w * x[j]
                // Negative spline lobes can sharpen a curve but must not invert a thin wall.
                if w > 0 { width += w * thickness[j]; total += w }
            }
            mid[i] = p
            let h = Float(width / total)
            walls[i] = h
            walls[i + stride] = h
        }
        if !contacts.isEmpty {
            fitSurface(&mid, walls: walls, contacts: contacts, nodes: nodes, triangles: triangles)
        }
        // A separating plane of the material cages also bounds the complete
        // display triangles if both skins at every vertex lie on their side.
        // Shift the shared mid-surface before computing its normals, preserving
        // thickness and the shape of the rolled bead.
        if !peerPlanes.isEmpty {
            for _ in 0..<(peerPlanes.count == 1 ? 1 : 4) {
                var changed = false
                for plane in peerPlanes {
                    let n = DynamicsPoint(plane.x, plane.y, plane.z)
                    for i in 0..<stride where starts[i] != starts[i + 1] {
                        // The displayed point is rounded to Float twice, first
                        // at the midpoint and again when offset by half a wall.
                        let rounding = 2 * Double(Float(simd_reduce_max(simd_abs(mid[i]))).ulp)
                        let d = simd_dot(mid[i], n) + plane.w - 0.5 * Double(walls[i]) - rounding
                        if d < -1e-12 {
                            mid[i] -= d * n
                            changed = true
                        }
                    }
                }
                if !changed { break }
            }
        }
        var creaseBounds = contacts
        var room: Double?
        var offsets = [Float]()
        if let meshPatch, meshPatch.stride == stride {
            for sample in meshPatch.samples {
                mid[sample.index] = sample.middle
                if let offset = sample.clearance {
                    if offsets.isEmpty { offsets = Array(repeating: .infinity, count: stride) }
                    offsets[sample.index] = Float(offset)
                }
            }
            room = meshPatch.rollRoom
            creaseBounds += meshPatch.creaseBounds
        } else if !queries.isEmpty {
            var patch = fitMeshes(&mid, walls: walls, nodes: nodes, triangles: triangles, queries: queries, offsets: &offsets)
            room = binding?.clearance(mid,walls,lip,queries)
            patch.rollRoom = room
            creaseBounds += patch.creaseBounds
            capture(patch)
        }
        let bend = binding?.bend(&mid, walls, lip, creaseBounds, peerPlanes,
                                 directCount: contacts.count, meshRoom: room) ?? 0
        var directions = ShellOpenFit.vertexNormals(mid, faces)
        if bend > 0 { binding?.attach(&directions,lip,bend) }
        for i in 0..<stride where starts[i] != starts[i + 1] {
            let n = SIMD3<Float>(directions[i])
            let radius = 0.5 * walls[i]
            let p = SIMD3<Float>(mid[i]), half = n * (offsets.isEmpty ? radius : min(radius,offsets[i]))
            positions[i] = p + half
            positions[i + stride] = p - half
            normals[i] = n
            normals[i + stride] = -n
        }
        creases.finish(&positions, normals: &normals, air: air, scale: scale, contacts: creaseBounds, planes: peerPlanes)
        return PhotoMesh(positions: positions, indices: template.indices, normals: normals,
                         wallThickness: walls, latexFaces: template.latexFaces)
    }

    /// Work on the shared mid-surface before deriving normals. A support plane
    /// per triangle excludes the whole facet, even when a corner of a small
    /// box passes between samples. Reserving half the material thickness at
    /// each vertex covers either skin for any subsequently computed normal.
    private func fitSurface(_ mid: inout [DynamicsPoint], walls: [Float], contacts: [SurfaceContact],
                            nodes: [DynamicsPoint], triangles: [DynamicsTriangle]) {
        let bodies = contacts.map(\.primitive)
        let bounds = bodies.map(\.bounds)
        var overlap = [Double?](repeating: nil, count: bodies.count)
        let halfWidth = 0.5 * Double(walls.prefix(stride).max() ?? 0)
        func project(_ list: [DynamicsTriangle], _ index: Int, _ points: inout [DynamicsPoint]) -> Bool {
            let body = bodies[index], region = bounds[index]
            var changed = false
            for t in list {
                let i = Int(t.x), j = Int(t.y), k = Int(t.z)
                let a = points[i], b = points[j], c = points[k]
                guard ContactBounds(a,b,c).touches(region,halfWidth) else { continue }
                let h = 0.5 * DynamicsPoint(Double(walls[i]), Double(walls[j]), Double(walls[k]))
                let margin = simd_reduce_max(h)
                let plane = ContactPrimitive(a,b,c).separation(from: body, margin: margin)
                guard plane.gap < margin else { continue }
                // Preserve any ongoing physical overlap after an edited pose.
                // Correct only the extra depth introduced by interpolation.
                if overlap[index] == nil {
                    var depth = 0.0
                    for f in triangles {
                        let u = nodes[Int(f.x)], v = nodes[Int(f.y)], w = nodes[Int(f.z)]
                        guard ContactBounds(u,v,w).touches(region,0) else { continue }
                        depth = max(depth, -ContactPrimitive(u,v,w).separation(from: body, margin: 0).gap)
                    }
                    overlap[index] = depth
                }
                let support = body.range(plane.n).y - (overlap[index] ?? 0)
                for corner in 0..<3 {
                    let vertex = Int(t[corner])
                    guard starts[vertex] != starts[vertex + 1] else { continue }
                    let distance = support + h[corner] - simd_dot(points[vertex], plane.n)
                    if distance > 1e-9 {
                        points[vertex] += distance * plane.n
                        changed = true
                    }
                }
            }
            return changed
        }

        // Carry corrections at the retained samples through the same spline
        // as the material so a single box edge does not form a row of spikes.
        let original = contactNodes.map { mid[$0] }
        var moved = false
        for i in bodies.indices {
            if project(contactFaces, i, &mid) { moved = true }
        }
        if moved {
            let delta = contactNodes.indices.map { mid[contactNodes[$0]] - original[$0] }
            for i in interpolated {
                var shift = DynamicsPoint.zero
                for k in Int(starts[i])..<Int(starts[i + 1]) {
                    shift += weights[k] * delta[Int(indices[k])]
                }
                mid[i] += shift
            }
        }

        // Adjacent display and collision triangles share vertices. Revisit
        // the local contact patch until the edges agree to Float precision.
        let local = bounds.map { region in
            faces.filter { t in
                ContactBounds(mid[Int(t.x)], mid[Int(t.y)], mid[Int(t.z)]).touches(region, halfWidth)
            }
        }
        for _ in 0..<16 {
            var changed = false
            for i in bodies.indices {
                if project(local[i], i, &mid) { changed = true }
                if project(contactFaces, i, &mid) { changed = true }
            }
            if !changed { break }
        }
    }
}

/// Only the solved, modified material samples are part of a committed frame.
/// The rigid mesh and its acceleration structure belong to the running world.
struct SurfaceMeshPatch: Codable, Equatable, Sendable {
    struct Sample: Codable, Equatable, Sendable {
        let index: Int
        let middle: DynamicsPoint
        var clearance: Double? = nil
    }
    let stride: Int
    let samples: [Sample]
    // Conservative bounds used only to fade post-contact crease smoothing.
    let creaseBounds: [SurfaceContact]
    // Earlier frames carry only the conservative sphere bounds.
    var rollRoom: Double? = nil

    var valid: Bool {
        stride > 0 && samples.count <= stride && samples.allSatisfy {
            $0.index >= 0 && $0.index < stride && simd_length_squared($0.middle).isFinite &&
                ($0.clearance.map { $0.isFinite && $0 >= 0 } ?? true)
        } && creaseBounds.allSatisfy(\.valid)
            && (rollRoom.map { $0.isFinite && $0 >= 0 } ?? true)
    }

    func scaled(by s: Double) -> Self {
        Self(stride: stride, samples: samples.map { Sample(index: $0.index, middle: s * $0.middle, clearance: $0.clearance.map { s * $0 }) },
             creaseBounds: creaseBounds.map { $0.scaled(by: s) }, rollRoom: rollRoom.map { s * $0 })
    }
}

/// Synchronous access on the simulation actor, after the final substep.
struct SurfaceMeshQuery {
    typealias V = DynamicsPoint
    let body: DynamicsBody
    let hierarchy: ContactMesh
    let origin: V
    let inverse: simd_quatd
    let ground: SIMD4<Double>?

    var bound: SurfaceContact {
        SurfaceContact(centre: inverse.act(body.position - origin), half: V(repeating: body.radius), rotation: nil)
    }

    var region: ContactBounds { bound.primitive.bounds }

    func visit(_ box: ContactBounds, _ margin: Double, _ action: (ContactPrimitive, DynamicsTriangle) -> Void) {
        let rotation = simd_double3x3(inverse).transpose
        let centre = origin + rotation * ((box.low + box.high) * 0.5)
        let h = (box.high - box.low) * 0.5
        let span = simd_abs(rotation[0]) * h.x + simd_abs(rotation[1]) * h.y + simd_abs(rotation[2]) * h.z
        hierarchy.visit(ContactBounds(low: centre - span, high: centre + span), margin: margin) { face in
            let f = hierarchy.faces(face, body).0.frame
            let tri = ContactPrimitive(inverse.act(f[0] - origin), inverse.act(f[1] - origin), inverse.act(f[2] - origin))
            if tri.bounds.touches(box, margin) { action(tri,face) }
        }
    }

    func intersects(_ nodes: [V], _ faces: [DynamicsTriangle]) -> Bool {
        let bounds = region
        for t in faces {
            let tri = ContactPrimitive(nodes[Int(t.x)], nodes[Int(t.y)], nodes[Int(t.z)])
            guard tri.bounds.touches(bounds, 0) else { continue }
            var crossed = false
            visit(tri.bounds, 0) { other, _ in
                if tri.separation(from: other, margin: 0).gap < -1e-10 { crossed = true }
            }
            if crossed { return true }
        }
        return false
    }
}

private extension AssetSurface {
    typealias V = DynamicsPoint
    typealias T = DynamicsTriangle

    func referenceSurface(_ mid: [V], nodes: [V], triangles: [T], region: ContactBounds) -> [V] {
        if !splits.isEmpty && nodes.count + splits.count == stride {
            var linear = nodes
            linear.reserveCapacity(stride)
            for edge in splits {
                let a = linear[Int(edge.x)], b = linear[Int(edge.y)]
                linear.append((a + b) * 0.5)
            }
            return linear
        }

        // A resampled grid need not have nested triangles. Bind to the
        // incident material fan, never to a spatially adjacent fold.
        var incident = [[T]](repeating: [], count: nodes.count)
        for t in triangles {
            for k in 0..<3 { incident[Int(t[k])].append(t) }
        }
        var linear = mid
        for i in mid.indices {
            let p = mid[i]
            guard region.touches(ContactBounds(low: p, high: p), 0),
                  let source = node(i) else { continue }
            let sample = reduction?.nearest(source) ?? source
            var best = Double.infinity
            for t in incident[sample] {
                let f = ContactPrimitive(nodes[Int(t.x)], nodes[Int(t.y)], nodes[Int(t.z)])
                let q = f.frame * f.weights(p)
                let d = simd_distance_squared(q, p)
                if d < best { best = d; linear[i] = q }
            }
        }
        return linear
    }

    func fitMeshes(_ mid: inout [V], walls: [Float], nodes: [V], triangles: [T],
                   queries: [SurfaceMeshQuery], offsets: inout [Float]) -> SurfaceMeshPatch {
        let bounds = queries.map(\.bound)
        // A physical crossing must stay observable, including after an edit.
        // Do not project against an obstacle that cuts the material cage.
        let active = queries.filter {
            $0.hierarchy.update($0.body)
            return !$0.intersects(nodes, triangles)
        }
        guard let first = active.first else {
            return SurfaceMeshPatch(stride: stride, samples: [], creaseBounds: bounds)
        }
        let half = 0.5 * Double(walls.prefix(stride).max() ?? 0)
        let region = active.dropFirst().reduce(first.region) { $0.union($1.region) }
        let pad = V(repeating: half + scale * 0.005)
        let linear = referenceSurface(mid, nodes: nodes, triangles: triangles,
                                      region: ContactBounds(low: region.low - pad, high: region.high + pad))
        let original = mid

        // Keep floor-supported material samples on the linear reference.
        // A nested subface stays within a single physical triangle; a chord
        // between independently fitted samples has no such guarantee.
        let nested = !splits.isEmpty && nodes.count + splits.count == stride
        var certified = [Bool]()
        if let plane = first.ground {
            let up = V(plane.x,plane.y,plane.z)
            var height = [Double](repeating:0,count:stride)
            for i in mid.indices { height[i] = simd_dot(linear[i],up) + plane.w }
            var room = [Double](repeating: .infinity, count: stride)
            for t in contactFaces {
                let a = Int(t.x), b = Int(t.y), c = Int(t.z)
                let h = min(height[a],height[b],height[c])
                let gap = max(0, h - half)
                room[a] = min(room[a], gap)
                room[b] = min(room[b], gap)
                room[c] = min(room[c], gap)
            }
            if nested {
                for (i,s) in splits.enumerated() {
                    room[nodes.count+i] = max(room[Int(s.x)], room[Int(s.y)])
                }
            }
            // The material fan stays linear at contact. Restore curvature
            // continuously as clearance grows, so crossing the floor threshold
            // cannot toggle a long smoothing displacement in a single frame.
            certified = room.map { $0 == 0 }
            for i in mid.indices {
                if certified[i] {
                    mid[i] = linear[i]
                } else if room[i].isFinite {
                    let offset = mid[i] - linear[i]
                    let span = simd_length_squared(offset)
                    if room[i] * room[i] < span {
                        let t = room[i] / sqrt(span)
                        mid[i] = linear[i] + t*t*(3-2*t)*offset
                    }
                }
            }
        }

        // Test the complete display triangle, starting at its unrounded
        // material position. A small feature can sit between all vertices,
        // and a smoothing step may pass entirely through a thin surface.
        // A triangle only needs a second visit if one of its own corners
        // moved since the previous pass. The reference and props stay fixed.
        var changedAt = [UInt8](repeating: 0, count: stride)
        func project(_ list: [T], _ query: SurfaceMeshQuery, _ points: inout [V], _ pass: UInt8) -> Bool {
            var changed = false
            for t in list {
                let i = Int(t.x), j = Int(t.y), k = Int(t.z)
                if changedAt[i] < pass && changedAt[j] < pass && changedAt[k] < pass { continue }
                let before = ContactPrimitive(linear[i], linear[j], linear[k])
                let swept = before.bounds.union(ContactBounds(points[i], points[j], points[k]))
                let magnitude = simd_reduce_max(simd_max(simd_abs(swept.low), simd_abs(swept.high)))
                let reserve = 4 * Double(Float(magnitude).ulp)
                let h = 0.5 * V(Double(walls[i]), Double(walls[j]), Double(walls[k])) + V(repeating: reserve)
                let margin = simd_reduce_max(h)
                query.visit(swept, margin) { obstacle, face in
                    let tri = ContactPrimitive(points[i], points[j], points[k])
                    guard let hit = tri.contact(from: obstacle, before: before, previousBody: obstacle,
                                                margin: margin, planeOnly: true) else { return }
                    // A resampled chord may cut through an obstacle even
                    // when its incident material faces are clear. Permit the
                    // ground-constrained correction in that case, including
                    // at a vertex on the floor-supported reference.
                    let allowSupportedCorrection = !nested && !certified.isEmpty &&
                        (certified[i] || certified[j] || certified[k]) &&
                        tri.separation(from: obstacle, margin: 0).gap < -1e-10
                    var n = hit.n
                    if before.range(n).x < obstacle.range(n).y - 1e-10 {
                        let axis = before.separation(from: obstacle, margin: .infinity)
                        if axis.gap >= -1e-10 { n = axis.n }
                    }
                    // With nested subdivision the linear face lies on the
                    // material surface. Keep its separating plane around an
                    // edge. Projecting to a neighbour's face normal instead
                    // can push the whole patch back and forth across the edge.
                    // Independently resampled chords can already be inside a
                    // closed obstacle, so still use exterior winding for those.
                    if !nested || before.range(n).x < obstacle.range(n).y - 1e-10,
                       let outward = query.hierarchy.exterior(face) {
                        let normal = query.inverse.act(outward)
                        if simd_dot(n,normal) < -1e-8 { n = normal }
                    }
                    func displacement(_ corner: Int, _ axis: V, _ support: Double) -> V? {
                        let point = points[Int(t[corner])]
                        let gap = simd_dot(point,axis) - support
                        let distance = h[corner] - gap
                        guard distance > 1e-10 else { return nil }
                        var step = distance * axis
                        if let plane = first.ground {
                            let up = V(plane.x,plane.y,plane.z)
                            let headroom = simd_dot(point,up) + plane.w - h[corner]
                            let cosine = simd_dot(axis,up)
                            if headroom + simd_dot(step,up) < 0 {
                                let tangent = axis - cosine * up
                                let d = simd_length_squared(tangent)
                                let shortfall = distance + cosine * headroom
                                step = -headroom * up
                                if d > 0 && shortfall > 0 {
                                    let direction = tangent / sqrt(d)
                                    let end = obstacle.range(direction).y - simd_dot(point,direction) + h[corner]
                                    step += min(max(0,end),shortfall / sqrt(d))*direction
                                }
                            }
                        }
                        return step
                    }

                    var support = obstacle.range(n).y
                    if allowSupportedCorrection, let plane = first.ground,
                       let outward = query.hierarchy.exterior(face) {
                        // An almost horizontal underside can have enough room
                        // for the full wall without a long slide along the floor.
                        let up = V(plane.x,plane.y,plane.z), down = -up
                        let below = obstacle.range(down).y
                        if simd_dot(n,down) > 0 && simd_dot(query.inverse.act(outward),down) > 0 &&
                           plane.w - below >= 2 * margin {
                            var feasible = true, normalCost = 0.0, downCost = 0.0
                            for corner in 0..<3 {
                                let index = Int(t[corner])
                                let drop = displacement(corner,down,below) ?? .zero
                                if starts[index] == starts[index + 1] && drop != .zero {
                                    feasible = false
                                    break
                                }
                                normalCost += simd_length_squared(displacement(corner,n,support) ?? .zero)
                                downCost += simd_length_squared(drop)
                            }
                            if feasible && downCost < normalCost {
                                n = down
                                support = below
                            }
                        }
                    }
                    for corner in 0..<3 {
                        let index = Int(t[corner])
                        guard starts[index] != starts[index + 1] else { continue }
                        if !certified.isEmpty && certified[index] && !allowSupportedCorrection { continue }
                        guard let step = displacement(corner,n,support) else { continue }
                        points[index] += step
                        changedAt[index] = pass + 1
                        changed = true
                    }
                }
            }
            return changed
        }

        // Only traverse the prop's hierarchy for faces within reach. Keep
        // both the picking chords and the optical skin clear after adjacent
        // vertices move. Re-sample the coarse correction for a smooth patch.
        let regions = active.map(\.region)
        func nearby(_ faces: [T], _ points: [V]) -> [[T]] {
            regions.map { box in
                faces.filter { t in
                    let i = Int(t.x), j = Int(t.y), k = Int(t.z)
                    let a = ContactBounds(points[i], points[j], points[k])
                    let b = ContactBounds(linear[i], linear[j], linear[k])
                    return a.union(b).touches(box, half + scale * 0.001)
                }
            }
        }
        let base = mid
        let chords = nearby(contactFaces, mid)
        var moved = false
        for i in active.indices {
            if project(chords[i], active[i], &mid, 0) { moved = true }
        }
        if moved {
            let delta = contactNodes.map { mid[$0] - base[$0] }
            for i in interpolated where certified.isEmpty || !certified[i] {
                var shift = V.zero
                for k in range(i) { shift += weights[k] * delta[Int(indices[k])] }
                mid[i] += shift
            }
        }
        let samples = nearby(faces, mid)
        for pass in UInt8(0)..<16 {
            var changed = false
            for i in active.indices {
                if project(samples[i], active[i], &mid, pass) { changed = true }
                if project(chords[i], active[i], &mid, pass) { changed = true }
            }
            if !changed { break }
        }
        // The physical middle can be clear while the normal offset is
        // wider than the available gap. Bound the optical interfaces
        // without changing the material thickness or pressure.
        if !certified.isEmpty {
            offsets = Array(repeating: .infinity, count: stride)
            for k in active.indices {
                for t in chords[k] + samples[k] {
                    let a = Int(t.x), b = Int(t.y), c = Int(t.z)
                    guard certified[a] || certified[b] || certified[c] else { continue }
                    let f = ContactPrimitive(mid[a],mid[b],mid[c])
                    let margin = 0.5 * max(walls[a],walls[b],walls[c])
                    let reserve = 2 * Float(simd_reduce_max(simd_abs(f.centre))).ulp
                    let limit = Double(margin + reserve)
                    active[k].visit(f.bounds,limit) { obstacle, _ in
                        let gap = f.separation(from: obstacle, margin:limit).gap
                        guard gap >= 0, gap < limit else { return }
                        let reach = max(0,Float(gap)-reserve)
                        for j in [a,b,c] { offsets[j] = min(offsets[j],reach) }
                    }
                }
            }
        }
        var patch = [SurfaceMeshPatch.Sample]()
        for i in mid.indices {
            let cap = !offsets.isEmpty && offsets[i] < walls[i] * 0.5 ? Double(offsets[i]) : nil
            if mid[i] != original[i] || cap != nil {
                patch.append(.init(index: i, middle: mid[i], clearance: cap))
            }
        }
        return SurfaceMeshPatch(stride: stride, samples: patch, creaseBounds: bounds)
    }
}
