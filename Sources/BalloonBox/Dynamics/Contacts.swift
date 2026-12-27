import Foundation
import simd

/// Position-level unilateral constraints. Each endpoint maps the same contact displacement
/// impulse into nodal displacements or rigid translation and rotation, never into both.
final class DynamicsContacts {
    typealias V = DynamicsPoint
    private let selfContact = DynamicsSelfContact()
    private(set) var meshes: [ObjectIdentifier: ContactMesh] = [:]
    private var finishing = false
    private var fixedReaction: DynamicsSelfContact.Reactions?
    private var stabilizing = false
    private var candidates: [Pair: ContactMesh.Candidates] = [:]
    // Tangential impulses arise from the attempted motion. Once a whole
    // contact sweep has supplied friction, use only the normal constraints
    // for the remaining feasibility iterations. Otherwise an earlier slide
    // can be counted again each time another face becomes active.
    private var correctionPeak = 0.0
    private var ground: Double?
    private struct Pair: Hashable { let a, b: UUID }
    private var placementChanged = true
    private var checkedFolds = false
    private let placementDuration = 0.24
    private var easing: [Pair: Double] = [:]
    func recheckPlacement() { placementChanged = true }

    /// Only overlaps present in the edited pose get a short separation interval.
    /// The instantaneous velocity constraint remains active throughout that interval.
    private func separationFraction(_ key: Pair, _ a0: ContactPrimitive,
                                    _ b0: ContactPrimitive, _ dt: Double) -> Double {
        if placementChanged && easing[key] == nil && a0.separation(from: b0,margin: 0).gap < 0 {
            easing[key] = placementDuration
        }
        guard let remaining = easing[key] else { return 1 }
        return min(1,dt/remaining)
    }
    /// Material prediction can precede the first contact query after an edit.
    /// Use the same clock for both, without starting a timer for a near miss.
    func placementRemainder(shell: UUID, body: UUID, dt: Double) -> Double {
        guard placementChanged || !easing.isEmpty else { return 0 }
        let remaining = placementChanged ? placementDuration : easing[Pair(a: shell, b: body)] ?? 0
        return remaining > dt ? 1 - dt / remaining : 0
    }

    private(set) var projected = 0
    private(set) var unresolved = 0
    private(set) var maxPenetration = 0.0
    var hasActivity: Bool {
        projected != 0 || unresolved != 0 || (checkedFolds && selfContact.unresolved != 0)
    }

    func begin(shells: [DynamicsShell], bodies: [DynamicsBody], floor: Double?, dt: Double) {
        ground = floor
        checkedFolds = false
        for shell in shells { shell.roll?.begin(shell,bodies) }
        if placementChanged { easing.removeAll(keepingCapacity: true) }
        else if !easing.isEmpty { easing = easing.compactMapValues { $0 > dt ? $0-dt : nil } }
        if !meshes.isEmpty {
            // The allocator can reuse an address between removal and the next step.
            meshes = meshes.filter { _,mesh in
                guard let owner = mesh.owner else { return false }
                return bodies.contains { $0 === owner }
            }
        }
        for b in bodies {
            if case .mesh(let vertices,let triangles) = b.shape, meshes[ObjectIdentifier(b)] == nil {
                meshes[ObjectIdentifier(b)] = ContactMesh(vertices: vertices,triangles: triangles)
            }
            meshes[ObjectIdentifier(b)]?.begin(b)
        }
        projected = 0
        unresolved = 0
        maxPenetration = 0
    }

    func projectExternal(shells: [DynamicsShell], bodies: [DynamicsBody], floor: Double?, dt: Double) {
        solve(shells, bodies, floor, dt, audit: false)
        placementChanged = false
    }

    func project(shells: [DynamicsShell], bodies: [DynamicsBody], floor: Double?, dt: Double, iteration: Int) {
        fixedReaction = bodies.contains { $0.fixed && !$0.dragging } ? [:] : nil
        projectExternal(shells: shells, bodies: bodies, floor: floor, dt: dt)
        checkedFolds = true
        selfContact.project(shells: shells, reactions: fixedReaction)
        fixedReaction = nil
        projected += selfContact.projected
    }

    func finish(shells: [DynamicsShell], bodies: [DynamicsBody], floor: Double?, dt: Double, report: Bool) {
        if checkedFolds && (selfContact.projected > 0 || selfContact.unresolved > 0) {
            selfContact.project(shells: shells, final: true, report: report)
            projected += selfContact.projected
        }
        if !bodies.isEmpty || floor != nil {
            // A closing fold can push a node back through its prop. Resolve the coupled
            // prop and floor support to convergence without re-fitting unrelated folds.
            var best = Double.infinity, stalled = 0
            // A contact can migrate to the adjacent edge as the tool rotates.
            // A single increase in the peak is not a stalled active set.
            defer {
                stabilizing = false
                finishing = false
                candidates.removeAll(keepingCapacity: true)
            }
            let folded = checkedFolds && (selfContact.projected > 0 || selfContact.unresolved > 0)
            let freePose = folded ? shells.map { $0.positions } : nil
            var closed = false
            for round in 0..<16 {
                finishing = round > 0
                correctionPeak = 0
                solve(shells, bodies, floor, dt, audit: false)
                if let floor {
                    for b in bodies where b.inverseMass > 0 { b.support(on: floor, dt: dt) }
                }
                if let freePose, !closed, correctionPeak > 1e-8 {
                    closed = true
                    selfContact.project(shells: shells, final: true, freePose: freePose, report: report)
                    projected += selfContact.projected
                    if selfContact.projected > 0 { continue }
                }
                if correctionPeak < 1e-8 { break }
                if correctionPeak < best { best = correctionPeak; stalled = 0 }
                else { stalled += 1 }
                if stalled >= 3 { break }
            }
            // A last rigid impulse moves every contact on a mesh, including
            // patches already visited. Remove residual geometric overlap in
            // the resulting rigid frame, without exchanging momentum twice.
            if correctionPeak > 1e-8 && !meshes.isEmpty {
                stabilizing = true
                // A small lift can transfer a residual to another patch with
                // a larger normal gap. Stop when no feature moved; the sweep
                // budget still bounds the cost of incompatible supports.
                var lifted = [DynamicsBody]()
                for _ in 0..<16 {
                    lifted.removeAll(keepingCapacity: true)
                    let before = projected
                    correctionPeak = 0
                    for b in bodies where meshes[ObjectIdentifier(b)] != nil {
                        let y = b.position.y
                        for s in shells { softPair(s,b,dt,false) }
                        if b.position.y > y { lifted.append(b) }
                    }
                    if before == projected { break }
                }
                // At touchdown a sliding vertex can trade the same gap with
                // its neighbour. Finish the shared vertical displacement
                // before closing the opposite side at the resulting pose.
                for b in lifted {
                    for s in shells { softPair(s,b,dt,false,closure: .lift) }
                    for s in shells { softPair(s,b,dt,false,closure: .upper) }
                }
                stabilizing = false
            }
            if report { solve(shells, bodies, floor, dt, audit: true) }
        }
        if checkedFolds {
            unresolved += selfContact.unresolved
            maxPenetration = max(maxPenetration,selfContact.maxPenetration)
        }
    }

    private func report(_ depth: Double) {
        if depth > 1e-8 { unresolved += 1 }
        maxPenetration = max(maxPenetration,depth)
    }

    private func solve(_ shells: [DynamicsShell], _ bodies: [DynamicsBody], _ floor: Double?,
                       _ dt: Double, audit: Bool) {
        for i in bodies.indices {
            let a = bodies[i]
            for j in (i+1)..<bodies.count {
                let b = bodies[j]
                if a.inverseMass == 0 && b.inverseMass == 0 { continue }
                rigidPair(a,b,dt,audit)
            }
            for shell in shells {
                softPair(shell,a,dt,audit)
                if let roll = shell.roll, let (rim,tree) = roll.support(near: a) {
                    rigidPair(a,rim,dt,audit,anchored: tree,clearance: roll.clearance)
                }
            }
        }
        guard let floor else { return }
        for s in shells {
            for i in s.positions.indices where s.inverseMass[i] > 0 {
                let level = floor+0.5*s.thickness[i]
                let depth = level-s.positions[i].y
                if depth <= 0 { continue }
                if audit { report(depth); continue }
                correctionPeak = max(correctionPeak,depth)
                var slip = s.positions[i]-s.previous[i]
                slip.y = 0
                let oldDepth = min(depth,max(0,level-s.previous[i].y))
                let friction = finishing ? 0 : min(1,0.45*(depth-oldDepth)/max(1e-15,simd_length(slip)))
                s.positions[i] += V(0,depth,0)-friction*slip
                s.bias[i].y += oldDepth
                projected += 1
            }
        }
    }

    private enum FloorClosure { case lift, upper }

    private func softPair(_ s: DynamicsShell, _ body: DynamicsBody, _ dt: Double, _ audit: Bool,
                          closure: FloorClosure? = nil) {
        let pair = Pair(a: s.id,b: body.id)
        let mesh = meshes[ObjectIdentifier(body)]
        let obstacle = ContactObstacle(body: body,face: nil)
        let old = mesh == nil ? obstacle.primitive(previous: true) : nil
        var current = mesh == nil ? obstacle.primitive(previous: false) : nil
        if let q = current, let previous = old, q.form == .box, body.inverseMass == 0,
           solveBroadFace(s,body,q,previous,dt,audit,pair) { return }
        var region = current.map { $0.bounds.union(old!.bounds) }
        let movable = body.inverseMass > 0
        mesh?.update(body)
        var subset: ContactMesh.Candidates?
        if finishing, let mesh {
            if let cached = candidates[pair], mesh.contains(cached), cached.contains(s) {
                subset = cached
            } else {
                let fresh = mesh.candidates(s,body)
                candidates[pair] = fresh
                subset = fresh
            }
        }
        // Only reuse no-ops within a single fixed-pose feasibility solve.
        // The audit and the exact stabilization sweeps use different tests.
        let reuse = finishing && !movable && !stabilizing && !audit && !placementChanged
        var floorPlanes = [Int: V]()
        var next = 0, cursor = 0
        while next < s.triangles.count {
            if let subset {
                if cursor == subset.indices.count { break }
                next = subset.indices[cursor]
                cursor += 1
            }
            let t = s.triangles[next]
            next += 1
            let i = Int(t.x), j = Int(t.y), k = Int(t.z)
            let a = s.positions[i], b = s.positions[j], c = s.positions[k]
            let cleared = reuse ? subset?.cleared : nil
            if let cleared, cleared.contains(cursor-1,a,b,c) { continue }
            let thickness = V(s.thickness[i],s.thickness[j],s.thickness[k])*0.5
            let margin = simd_reduce_max(thickness)
            let before = ContactBounds(s.previous[i],s.previous[j],s.previous[k])
            let sweep = ContactBounds(a,b,c).union(before)
            if let region, !sweep.touches(region,margin) { continue }
            let start = ContactPrimitive(s.previous[i],s.previous[j],s.previous[k])
            func projectFace(_ tri: ContactPrimitive, _ q: ContactPrimitive, _ q0: ContactPrimitive,
                             _ feature: ContactObstacle) -> Bool {
                if stabilizing {
                    let separation = tri.separation(from: q, margin: 0)
                    if separation.gap >= 0 { return false }
                    if closure == .lift {
                        // The floor supports the trapped layer. Only use a
                        // floor-facing plane on the exterior of a closed prop.
                        // The dominant vertical component bounds the lift
                        // even at a grazing contact.
                        let n = separation.n
                        guard n.y < 0, n.y*n.y >= n.x*n.x + n.z*n.z,
                              let face = feature.face, let exterior = mesh?.exterior(face),
                              simd_dot(exterior,n) > 0,
                              separationFraction(pair,start,q0,dt) == 1 else { return false }
                        let support = q.range(n).y
                        var depth = 0.0
                        for k in 0..<3 {
                            depth = max(depth, support + thickness[k] - simd_dot(n,tri.frame[k]))
                        }
                        let lift = depth / -n.y
                        body.position.y += lift
                        body.bias.y += lift
                        projected += 1
                        return true
                    }
                    correctionPeak = max(correctionPeak,-separation.gap)
                }
                guard var contact = tri.contact(from: q, before: start, previousBody: q0, margin: margin, planeOnly: true)
                else { return false }
                if let mesh, let face = feature.face {
                    contact.n = mesh.normal(face,tri,start,body,contact.n)
                }
                let fraction = separationFraction(pair,start,q0,dt)
                if fraction < 1 && contact.gap < 0 {
                    // An edited pose has no incident sweep. If the closest exit would
                    // invert the wall, use its oriented side, including internal props.
                    var side = simd_cross(start.edge(0),start.edge(1))
                    if body.inside != s.id { side = -side }
                    if simd_dot(side,contact.n) < 0 && simd_length_squared(side) > 1e-28 {
                        contact.n = simd_normalize(side)
                    }
                }
                // A single weighted point may slide across the triangle while its edge
                // still cuts the obstacle. Keep all three nodes on the incident side of
                // the same plane. For a mesh the plane belongs only to this face.
                let n = contact.n
                if closure == .upper && n.y <= 0 { return false }
                var shape = q
                var support = shape.range(n).y
                var active = false
                for k in 0..<3 {
                    let point = tri.frame[k]
                    let depth = thickness[k]+support-simd_dot(n,point)
                    if depth <= 1e-12 { continue }
                    if audit { report(depth); continue }
                    if stabilizing {
                        let index = Int(t[k])
                        guard s.inverseMass[index] > 0 && fraction == 1 else { continue }
                        var movement = depth * n
                        if let ground, movement.y < 0 {
                            let dy = min(0,ground+thickness[k]-point.y)
                            if movement.y < dy {
                                movement.y = dy
                                // The floor removes the vertical degree of freedom.
                                // Close the outstanding gap with in-plane sliding
                                // and, for a free prop, its vertical displacement.
                                // Both corrections enter the geometric bias.
                                let tangent = V(n.x,0,n.z)
                                let w = s.inverseMass[index], v = body.inverseMass
                                let mobility = w * simd_length_squared(tangent) + v * n.y * n.y
                                if v == 0 && mobility > 0 {
                                    // The tool follows its prescribed pose. If two faces
                                    // press a point against the floor, slide along their
                                    // common feasible wedge instead of undoing the first
                                    // horizontal correction with the second.
                                    let axis = simd_normalize(tangent)
                                    var direction = axis
                                    if let prior = floorPlanes[index], simd_dot(axis,prior) < 0 {
                                        let edge = V(prior.z,0,-prior.x)
                                        direction = simd_dot(edge,axis) < 0 ? -edge : edge
                                    }
                                    let rate = simd_dot(direction,tangent)
                                    if rate > 0 {
                                        // Stop at the end of the finite feature even
                                        // when its supporting plane is nearly level.
                                        let edge = shape.range(direction).y - simd_dot(point,direction) + thickness[k]
                                        let step = min(max(0,edge),(depth - n.y*dy)/rate)
                                        movement = direction * step
                                        movement.y = dy
                                        floorPlanes[index] = axis
                                    }
                                } else if v > 0 && mobility > 0 {
                                    let impulse = (depth - n.y * dy) / mobility
                                    movement = (impulse*w)*tangent
                                    movement.y = dy
                                    let lift = -impulse * v * n.y
                                    body.position.y += lift
                                    body.bias.y += lift
                                    if k < 2 {
                                        shape = feature.primitive(previous: false)
                                        support = shape.range(n).y
                                    }
                                }
                            }
                        }
                        s.positions[index] += movement
                        s.bias[index] += movement
                        projected += 1
                        active = true
                        continue
                    }
                    var w = V.zero
                    w[k] = 1
                    // Keep the rigid lever on the actual feature. In particular a
                    // normal impulse on a sphere must pass through its centre.
                    let anchor = shape.form == .box ? point : shape.support(n,near: point)
                    resolve(.membrane(s,t,w),.rigid(body,anchor-body.position),n,depth,dt,fraction)
                    if movable && k < 2 {
                        shape = feature.primitive(previous: false)
                        support = shape.range(n).y
                    }
                    active = true
                }
                return active
            }
            if let mesh {
                var moved = false
                mesh.visit(sweep,margin: margin) { face in
                    let part = ContactObstacle(body: body,face: face)
                    let tri = ContactPrimitive(s.positions[i],s.positions[j],s.positions[k])
                    let (shape,previous) = mesh.faces(face,body)
                    if projectFace(tri,shape,previous,part) {
                        moved = true
                        if movable { mesh.update(body) }
                    }
                }
                if !moved { cleared?.insert(cursor-1,a,b,c) }
                // Only these three nodes and this body can have changed since
                // checking the list. Resume the full scan at the next triangle
                // immediately if the remaining exclusions are no longer valid.
                if moved, let active = subset,
                   !active.contains(s.positions[i],i) || !active.contains(s.positions[j],j) ||
                   !active.contains(s.positions[k],k) || !mesh.contains(active) {
                    subset = nil
                }
            } else if projectFace(ContactPrimitive(a,b,c),current!,old!,obstacle), movable {
                current = obstacle.primitive(previous: false)
                region = current!.bounds.union(old!.bounds)
            }
        }
    }

    /// If the entire swept membrane fits inside the footprint of a fixed box face,
    /// that face is a plane. Each vertex then needs a single independent constraint.
    private func solveBroadFace(_ s: DynamicsShell, _ body: DynamicsBody, _ box: ContactPrimitive,
                                _ old: ContactPrimitive, _ dt: Double, _ audit: Bool, _ pair: Pair) -> Bool {
        guard body.previousRotation.vector == body.rotation.vector else { return false }
        let edited = placementChanged || easing[pair] != nil
        if edited && body.inside == s.id { return false }
        var lo = V(repeating: .infinity), hi = -lo
        var priorLo = lo, priorHi = hi
        let rotation = box.frame.transpose
        for i in s.positions.indices {
            let a = rotation*(s.positions[i]-box.centre)
            let b = rotation*(s.previous[i]-old.centre)
            priorLo = simd_min(priorLo,b)
            priorHi = simd_max(priorHi,b)
            lo = simd_min(lo,simd_min(a,b))
            hi = simd_max(hi,simd_max(a,b))
        }
        let reach = simd_max(-lo,hi)
        for k in 0..<3 {
            let u = (k+1)%3, v = (k+2)%3
            guard reach[u] <= box.half[u], reach[v] <= box.half[v] else { continue }
            // During recovery a thin plate may already cover the crown
            // beyond its centre plane. The whole shell must still enter via
            // one face, without wrapping a side or reaching the far face.
            let h = box.half[k]
            let n: V
            var fraction = 1.0
            if edited {
                if lo[k] > -h && priorLo[k] < h && priorHi[k] > h {
                    n = box.frame[k]
                } else if hi[k] < h && priorHi[k] > -h && priorLo[k] < -h {
                    n = -box.frame[k]
                } else { continue }
                if placementChanged { easing[pair] = placementDuration }
                fraction = 1 - placementRemainder(shell: s.id, body: body.id, dt: dt)
            } else {
                guard lo[k] >= 0 || hi[k] <= 0 else { continue }
                n = lo[k] >= 0 ? box.frame[k] : -box.frame[k]
            }
            let support = simd_dot(n,box.centre)+box.half[k]
            for i in s.positions.indices {
                let p = s.positions[i]
                let depth = support+0.5*s.thickness[i]-simd_dot(p,n)
                if depth <= 1e-12 { continue }
                if audit { report(depth); continue }
                let t = DynamicsTriangle(repeating: Int32(i))
                resolve(.membrane(s,t,V(1,0,0)),.rigid(body,p-body.position),n,depth,dt,fraction)
            }
            return true
        }
        return false
    }

    private func rigidPair(_ a: DynamicsBody, _ b: DynamicsBody, _ dt: Double, _ audit: Bool,
                           anchored: ContactMesh? = nil, clearance: Double = 0) {
        let reach = a.radius+b.radius+clearance
        let path = simd_length(a.position-a.previousPosition)+simd_length(b.position-b.previousPosition)
        if simd_length_squared(a.position-b.position) > (reach+path)*(reach+path) { return }
        let mesh = anchored ?? meshes[ObjectIdentifier(b)]
        if mesh == nil && meshes[ObjectIdentifier(a)] != nil {
            rigidPair(b,a,dt,audit)
            return
        }
        func project(_ x: ContactObstacle) {
            let oldP = x.primitive(previous: true)
            let sweep = oldP.bounds.union(x.primitive(previous: false).bounds)
            func projectPair(_ face: DynamicsTriangle?) {
                let y = ContactObstacle(body: b,face: face)
                let p = x.primitive(previous: false), q = y.primitive(previous: false)
                let oldQ = y.primitive(previous: true)
                guard sweep.touches(q.bounds.union(oldQ.bounds),clearance),
                      let c = p.contact(from: q, before: oldP, previousBody: oldQ, margin: clearance),
                      c.gap < clearance else { return }
                if audit { report(clearance-c.gap); return }
                let fraction = separationFraction(Pair(a: a.id,b: b.id),oldP,oldQ,dt)
                resolve(.rigid(a,c.point-a.position),.rigid(b,c.point-b.position),c.n,clearance-c.gap,dt,fraction)
            }
            if let mesh { mesh.visit(sweep,margin: clearance,body: b) { projectPair($0) } }
            else { projectPair(nil) }
        }
        if anchored != nil, let hull = meshes[ObjectIdentifier(a)] {
            let r = V(repeating: b.radius)
            let box = ContactBounds(low: simd_min(b.position,b.previousPosition)-r,
                                    high: simd_max(b.position,b.previousPosition)+r)
            hull.visit(box,margin: clearance,body: a) { project(ContactObstacle(body: a,face: $0)) }
        } else {
            for x in ContactObstacle.parts(a) { project(x) }
        }
    }

    private enum Endpoint {
        case membrane(DynamicsShell,DynamicsTriangle,V)
        case rigid(DynamicsBody,V)

        var travel: V {
            switch self {
            case let .membrane(s,t,w):
                let a = Int(t.x), b = Int(t.y), c = Int(t.z)
                return w.x*(s.positions[a]-s.previous[a]) + w.y*(s.positions[b]-s.previous[b])
                    + w.z*(s.positions[c]-s.previous[c])
            case let .rigid(b,r):
                return b.position-b.previousPosition+r-b.previousRotation.act(b.rotation.inverse.act(r))
            }
        }

        func inverseMass(_ n: V) -> Double {
            switch self {
            case let .membrane(s,t,w):
                let inverse = V(s.inverseMass[Int(t.x)],s.inverseMass[Int(t.y)],s.inverseMass[Int(t.z)])
                let mobility = w*inverse
                // Avoid the singular lever when the contact lies almost entirely on pins.
                return simd_reduce_min(inverse) == 0 ? simd_reduce_max(mobility) : simd_dot(w,mobility)
            case let .rigid(b,r):
                if b.inverseMass == 0 { return 0 }
                let moment = simd_cross(r,n)
                return b.inverseMass+simd_dot(moment,b.inverseInertia*moment)
            }
        }

        func apply(_ movement: V, bias: V, dt: Double) {
            switch self {
            case let .membrane(s,t,w):
                for k in 0..<3 where w[k] > 0 {
                    let i = Int(t[k])
                    let scale = w[k]*s.inverseMass[i]
                    s.positions[i] += scale*movement
                    s.bias[i] += scale*bias
                }
            case let .rigid(b,r):
                let impulse = (movement-bias)/dt
                b.contactImpulse += impulse
                b.contactAngularImpulse += simd_cross(r,impulse)
                guard b.inverseMass > 0 else { return }
                let inertia = b.inverseInertia
                b.position += b.inverseMass*movement
                b.bias += b.inverseMass*bias
                let angular = inertia*simd_cross(r,movement)
                b.angularBias += inertia*simd_cross(r,bias)
                let angle = simd_length(angular)
                if angle > 1e-14 {
                    b.rotation = simd_normalize(simd_quatd(angle: angle,axis: angular/angle)*b.rotation)
                }
            }
        }
    }

    private func resolve(_ a: Endpoint, _ b: Endpoint, _ n: V, _ gapDepth: Double,
                         _ dt: Double, _ fraction: Double = 1) {
        let total = a.inverseMass(n)+b.inverseMass(n)
        guard total > 0 else { return }
        let relative = a.travel-b.travel
        let normal = simd_dot(relative,n)
        // The remaining overlap is measured from the preceding pose, so visiting
        // a contact several times cannot compound its scheduled correction.
        let previous = max(0,gapDepth+normal)
        let depth = gapDepth-(1-fraction)*previous
        guard depth > 1e-12 else { return }
        correctionPeak = max(correctionPeak,depth)
        // Only a stationary support keeps its plane across projections.
        // A handled prop sweeps its own path, even with zero inverse mass.
        // Exclude tangential slip and friction from the support normal.
        if fixedReaction != nil, case let .rigid(prop,_) = b, prop.fixed, !prop.dragging,
           case let .membrane(s,t,w) = a {
            for k in 0..<3 where w[k] != 0 {
                fixedReaction?[ObjectIdentifier(s), default: [:]][Int(t[k]), default: .zero] += n * (w[k] * depth)
            }
        }
        let old = min(depth,previous*fraction)
        if n.y < 0, let ground, case let .membrane(s,t,w) = a,
           case let .rigid(body,_) = b, body.inverseMass > 0 {
            // Eliminate vertical motion of the nodes supported by the ground. Solving
            // the two normals separately would push the film straight back into the box.
            let inv = V(s.inverseMass[Int(t.x)],s.inverseMass[Int(t.y)],s.inverseMass[Int(t.z)])
            let dy = V(ground + 0.5*s.thickness[Int(t.x)] - s.positions[Int(t.x)].y,
                       ground + 0.5*s.thickness[Int(t.y)] - s.positions[Int(t.y)].y,
                       ground + 0.5*s.thickness[Int(t.z)] - s.positions[Int(t.z)].y)
            let vertical = w*inv*n.y
            var locked = V.zero
            var impulse = depth/total
            for _ in 0..<3 {
                var changed = false
                for k in 0..<3 where vertical[k] < 0 && locked[k] == 0 && impulse*vertical[k] < dy[k] {
                    locked[k] = 1
                    changed = true
                }
                if !changed { break }
                let freeMass = total - n.y*simd_dot(locked*w,vertical)
                impulse = (depth - n.y*simd_dot(locked*w,dy))/freeMass
            }
            if impulse > depth/total {
                let fraction = old/depth
                let normalMove = n*impulse
                // Sliding friction along the common tangent preserves both normal gaps.
                var tangent = V(n.z,0,-n.x)
                if simd_length_squared(tangent) < 1e-24 { tangent = V(relative.x,0,relative.z) }
                var move = normalMove
                if !finishing && simd_length_squared(tangent) > 1e-24 {
                    tangent = simd_normalize(tangent)
                    let slip = simd_dot(tangent,relative)
                    let friction = min(0.4*impulse*(1-fraction),abs(slip)/(a.inverseMass(tangent)+b.inverseMass(tangent)))
                    move -= tangent*(slip < 0 ? -friction : friction)
                }
                for k in 0..<3 where vertical[k] < 0 {
                    let i = Int(t[k]), scale = w[k]*inv[k]
                    var delta = scale*move, offset = scale*fraction*normalMove
                    if locked[k] > 0 {
                        delta.y = dy[k]
                        offset.y = min(max(0,dy[k]),max(0,ground+0.5*s.thickness[i]-s.previous[i].y))
                    }
                    s.positions[i] += delta
                    s.bias[i] += offset
                }
                b.apply(-move,bias: -fraction*normalMove,dt: dt)
                projected += 1
                return
            }
        }
        let bias = n*(old/total)
        var movement = n*(depth/total)
        let slip = relative-normal*n
        let length = simd_length(slip)
        if !finishing && length > 1e-12 && old < depth {
            let tangent = slip/length
            let friction = min(0.4*(depth-old)/total,length/(a.inverseMass(tangent)+b.inverseMass(tangent)))
            movement -= tangent*friction
        }
        a.apply(movement,bias: bias,dt: dt)
        b.apply(-movement,bias: -bias,dt: dt)
        projected += 1
    }
}

private struct ContactObstacle {
    let body: DynamicsBody
    let face: DynamicsTriangle?

    static func parts(_ body: DynamicsBody) -> [Self] {
        if case .mesh(_,let faces) = body.shape { return faces.map { Self(body: body,face: $0) } }
        return [Self(body: body,face: nil)]
    }

    func primitive(previous: Bool) -> ContactPrimitive {
        let p = previous ? body.previousPosition : body.position
        let r = previous ? body.previousRotation : body.rotation
        switch body.shape {
        case .sphere(let radius): return ContactPrimitive(centre: p,radius: radius)
        case .box(let half): return ContactPrimitive(centre: p,rotation: r,half: half)
        case .mesh(let v,_):
            let t = face!
            return ContactPrimitive(p+r.act(v[Int(t.x)]),p+r.act(v[Int(t.y)]),p+r.act(v[Int(t.z)]))
        }
    }
}
