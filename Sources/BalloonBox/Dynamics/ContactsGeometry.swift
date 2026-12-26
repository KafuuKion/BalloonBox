import simd

/// A single convex feature. Triangle soup is traversed as separate faces, preserving holes.
struct ContactPrimitive {
    typealias V = DynamicsPoint
    enum Form { case ball, box, face }
    let form: Form
    let centre: V
    let half: V
    let frame: simd_double3x3

    init(_ a: V, _ b: V, _ c: V) {
        form = .face
        centre = (a+b+c)/3
        half = .zero
        frame = simd_double3x3(columns: (a,b,c))
    }

    init(centre: V, rotation: simd_quatd, half: V) {
        form = .box
        self.centre = centre
        self.half = half
        frame = simd_double3x3(rotation)
    }

    init(centre: V, radius: Double) {
        form = .ball
        self.centre = centre
        half = V(repeating: radius)
        frame = matrix_identity_double3x3
    }

    var bounds: ContactBounds {
        switch form {
        case .face:
            return ContactBounds(frame[0],frame[1],frame[2])
        case .box:
            let span = simd_abs(frame[0])*half.x + simd_abs(frame[1])*half.y + simd_abs(frame[2])*half.z
            return ContactBounds(low: centre-span, high: centre+span)
        case .ball:
            return ContactBounds(low: centre-half, high: centre+half)
        }
    }

    @inline(__always)
    func edge(_ i: Int) -> V {
        form == .face ? frame[(i+1)%3]-frame[i] : frame[i]
    }

    @inline(__always)
    func range(_ n: V) -> SIMD2<Double> {
        if form == .face {
            let d = frame.transpose * n
            return SIMD2(simd_reduce_min(d),simd_reduce_max(d))
        }
        let middle = simd_dot(centre,n)
        let extent = form == .box ? simd_dot(simd_abs(frame.transpose * n),half) : half.x
        return SIMD2(middle-extent,middle+extent)
    }

    /// Project onto the support feature facing n; free coordinates follow the other feature.
    func support(_ n: V, near p: V) -> V {
        switch form {
        case .ball: return centre+n*half.x
        case .box:
            let axis = frame.transpose*n
            var q = simd_clamp(frame.transpose*(p-centre),-half,half)
            for i in 0..<3 where abs(axis[i]) > 1e-9 {
                q[i] = axis[i] > 0 ? half[i] : -half[i]
            }
            return centre+frame*q
        case .face:
            let d = frame.transpose*n
            let low = simd_reduce_max(d)-1e-10
            if simd_reduce_min(d) >= low { return frame*weights(p) }
            for i in 0..<3 where d[i] >= low {
                for j in (i+1)..<3 where d[j] >= low {
                    let e = frame[j]-frame[i]
                    let u = simd_dot(e,p-frame[i])/max(1e-30,simd_length_squared(e))
                    return frame[i]+max(0,min(1,u))*e
                }
                return frame[i]
            }
            return centre
        }
    }

    func weights(_ p: V) -> V {
        let a = frame[0], b = frame[1], c = frame[2]
        let ab = b-a, ac = c-a
        let d1 = simd_dot(ab,p-a), d2 = simd_dot(ac,p-a)
        if d1 <= 0 && d2 <= 0 { return V(1,0,0) }
        let d3 = simd_dot(ab,p-b), d4 = simd_dot(ac,p-b)
        if d3 >= 0 && d4 <= d3 { return V(0,1,0) }
        let vc = d1*d4-d3*d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 && d1 > d3 {
            let u = d1/(d1-d3)
            return V(1-u,u,0)
        }
        let d5 = simd_dot(ab,p-c), d6 = simd_dot(ac,p-c)
        if d6 >= 0 && d5 <= d6 { return V(0,0,1) }
        let vb = d5*d2-d1*d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 && d2 > d6 {
            let v = d2/(d2-d6)
            return V(1-v,0,v)
        }
        let va = d3*d6-d5*d4
        let i = d4-d3, j = d5-d6
        if va <= 0 && i >= 0 && j >= 0 && i+j > 0 {
            let v = i/(i+j)
            return V(0,1-v,v)
        }
        let sum = va+vb+vc
        return sum > 0 ? V(va,vb,vc)/sum : V(1,0,0)
    }

    /// Signed distance from a point to the surface and its outward normal.
    func pointGap(_ p: V) -> ContactAxis {
        switch form {
        case .box:
            let local = frame.transpose*(p-centre)
            let q = local-simd_clamp(local,-half,half)
            let length = simd_length(q)
            if length > 1e-14 { return ContactAxis(frame*(q/length),length) }
            let delta = simd_abs(local)-half
            let i = delta.x > delta.y ? (delta.x > delta.z ? 0 : 2) : (delta.y > delta.z ? 1 : 2)
            return ContactAxis(local[i] < 0 ? -frame[i] : frame[i],delta[i])
        case .face, .ball:
            let q = p-(form == .face ? frame*weights(p) : centre)
            let length = simd_length(q)
            if length > 1e-14 { return ContactAxis(q/length,length-half.x) }
            let normal = simd_cross(edge(0),edge(1))
            let n = simd_length_squared(normal) > 1e-30 ? simd_normalize(normal) : V(0,1,0)
            return ContactAxis(n,-half.x)
        }
    }

    /// Same ordered separating axes as the general solver. A mesh pair
    /// has exactly two face normals, six in-plane axes and nine edge pairs.
    /// Keep the face vertices and edge vectors in registers through the loop.
    private func faceSeparation(_ b: Self, _ margin: Double) -> ContactAxis {
        let aT = frame.transpose, bT = b.frame.transpose
        var winner = ContactAxis(V(0,1,0),-Double.infinity)
        @inline(__always)
        func test(_ axis: V) -> Bool {
            let l2 = simd_length_squared(axis)
            if l2 < 1e-32 { return false }
            let n = axis/sqrt(l2)
            let x = aT*n, y = bT*n
            let left = simd_reduce_min(x)-simd_reduce_max(y)
            let right = simd_reduce_min(y)-simd_reduce_max(x)
            if left > winner.gap { winner = ContactAxis(n,left) }
            if right > winner.gap { winner = ContactAxis(-n,right) }
            return winner.gap >= margin
        }
        @inline(__always)
        func against(_ n: V, _ x: V, _ y: V, _ z: V) -> Bool {
            test(simd_cross(n,x)) || test(simd_cross(n,y)) || test(simd_cross(n,z))
        }
        let u = b.edge(0), v = b.edge(1), w = b.edge(2)
        let bn = simd_cross(u,v)
        if test(bn) || against(bn,u,v,w) { return winner }
        let x = edge(0), y = edge(1), z = edge(2)
        let an = simd_cross(x,y)
        if test(an) || against(an,x,y,z) { return winner }
        if against(x,u,v,w) || against(y,u,v,w) { return winner }
        _ = against(z,u,v,w)
        return winner
    }

    /// Positive gap separates. Axis points from b toward self.
    func separation(from b: Self, margin: Double) -> ContactAxis {
        if form == .face && b.form == .face { return faceSeparation(b,margin) }
        if form == .ball {
            let d = b.pointGap(centre)
            return ContactAxis(d.n,d.gap-half.x)
        }
        if b.form == .ball {
            let d = pointGap(b.centre)
            return ContactAxis(-d.n,d.gap-b.half.x)
        }
        var winner = ContactAxis(V(0,1,0),-Double.infinity)
        @inline(__always)
        func test(_ axis: V) -> Bool {
            let l2 = simd_length_squared(axis)
            if l2 < 1e-32 { return false }
            let n = axis/sqrt(l2)
            let aRange = range(n), bRange = b.range(n)
            let left = aRange.x-bRange.y, right = bRange.x-aRange.y
            if left > winner.gap { winner = ContactAxis(n,left) }
            if right > winner.gap { winner = ContactAxis(-n,right) }
            return winner.gap >= margin
        }
        for ix in 0..<2 {
            let item = ix == 0 ? b : self
            if item.form == .face {
                let n = simd_cross(item.edge(0),item.edge(1))
                if test(n) { return winner }
            } else {
                for i in 0..<3 where test(item.frame[i]) { return winner }
            }
        }
        for i in 0..<3 {
            for j in 0..<3 where test(simd_cross(edge(i),b.edge(j))) { return winner }
        }
        return winner
    }
}

struct ContactAxis {
    var n: DynamicsPoint
    var gap: Double
    init(_ n: DynamicsPoint, _ gap: Double) { self.n = n; self.gap = gap }
}

struct ContactBounds {
    typealias V = DynamicsPoint
    var low, high: V
    init(low: V, high: V) { self.low = low; self.high = high }
    init(_ a: V, _ b: V, _ c: V) {
        low = simd_min(a,simd_min(b,c))
        high = simd_max(a,simd_max(b,c))
    }
    @inline(__always)
    func touches(_ b: Self, _ eps: Double) -> Bool {
        simd_reduce_max(simd_max(low-b.high,b.low-high)) <= eps
    }
    func union(_ b: Self) -> Self {
        Self(low: simd_min(low,b.low),high: simd_max(high,b.high))
    }
}

extension ContactPrimitive {
    private func toward(_ b: Self, at u: Double) -> Self {
        let p = centre+u*(b.centre-centre)
        switch form {
        case .ball: return Self(centre: p,radius: half.x)
        case .box:
            let q = simd_slerp(simd_quatd(frame),simd_quatd(b.frame),u)
            return Self(centre: p,rotation: q,half: half)
        case .face:
            return Self(frame[0]+u*(b.frame[0]-frame[0]),
                        frame[1]+u*(b.frame[1]-frame[1]),
                        frame[2]+u*(b.frame[2]-frame[2]))
        }
    }

    /// Separation at both endpoints along one fixed axis excludes a crossing under
    /// linear motion. If the closest feature changed sides, follow the separating
    /// planes from the previous pose so the new constraint acts on the incident side.
    func contact(from b: Self, before a0: Self, previousBody b0: Self,
                 margin: Double, planeOnly: Bool = false)
        -> (point: V, n: V, gap: Double)? {
        if planeOnly && b.form == .box {
            // The whole triangle may lie opposite a single face. Its projected contact
            // point then lies on that face, and edge/edge axes cannot improve separation.
            let r = b.frame.transpose
            let bounds = ContactBounds(r*(frame[0]-b.centre),r*(frame[1]-b.centre),r*(frame[2]-b.centre))
            let positive = bounds.low-b.half, negative = -bounds.high-b.half
            let nearest = simd_max(positive,negative)
            let k = nearest.x > nearest.y ? (nearest.x > nearest.z ? 0 : 2) : (nearest.y > nearest.z ? 1 : 2)
            let n = positive[k] >= negative[k] ? b.frame[k] : -b.frame[k]
            if nearest[k] >= margin && a0.range(n).x >= b0.range(n).y { return nil }
            let reach = simd_max(bounds.high,-bounds.low)
            let u = (k+1)%3, v = (k+2)%3
            if reach[u] <= b.half[u] && reach[v] <= b.half[v] &&
                nearest[k] >= -b.half[k] && a0.range(n).x >= simd_dot(b0.centre,n) {
                return nearest[k] < margin ? (.zero,n,nearest[k]) : nil
            }
        }
        let end = separation(from: b,margin: margin)
        var n = end.n, gap = end.gap
        let prior = a0.range(n).x-b0.range(n).y
        if prior < -1e-10 {
            var u = 0.0
            var axis = a0.separation(from: b0,margin: .infinity)
            let faces = planeOnly && form == .face && b.form == .face
            if axis.gap > -1e-9 && (faces || simd_dot(axis.n,n) < 0.5) {
                // A change of separating edge can hide a crossing even when
                // the old and new axes make a small angle. Keep a conservative
                // incident plane if advancement runs out of iterations.
                if faces {
                    n = axis.n
                    gap = range(n).x-b.range(n).y
                }
                for _ in 0..<10 {
                    let next = range(axis.n).x-b.range(axis.n).y
                    if next >= margin { return nil }
                    if axis.gap <= margin+1e-9 {
                        n = axis.n
                        gap = next
                        break
                    }
                    u += (1-u)*(axis.gap-margin)/(axis.gap-next)
                    if u >= 1 { return nil }
                    let x = a0.toward(self,at: u), y = b0.toward(b,at: u)
                    axis = x.separation(from: y,margin: .infinity)
                }
            }
        }
        if gap >= margin { return nil }
        if planeOnly { return (.zero,n,gap) }
        var point = b.support(n,near: centre)
        point = support(-n,near: point)
        if form != .ball && b.form != .ball {
            point = support(-n,near: b.support(n,near: point))
        }
        return (point,n,gap)
    }
}
