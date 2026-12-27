import Foundation
import simd

/// Recover a folded patch's supplied geometry once per asset. Two configurations
/// (half and full correction) constrain turning angles and signed triangle areas.
/// The live mesh only rotates and fades the resulting two-wall displacement.
struct CreaseRelief: Sendable {
    typealias V = SIMD3<Double>
    typealias Face = SIMD3<Int>
    private let reference, offsets: [V]
    private let faces: [Face]
    private let pairs: [SIMD2<Int>]
    private let weights: [Double]
    private let peak: Double
    private let distance: Double

    init?(predicted: [V], target: [V], faces: [Face], fade: [Double], core: Int, peak: Double) {
        guard !faces.isEmpty, !fade.isEmpty, core > 0 else { return nil }
        var edges = [UInt64: Int](), pairs = [SIMD2<Int>](), lengths = [Double]()
        var area = [V]()
        for (i,t) in faces.enumerated() {
            let n = Self.normal(predicted,t)
            guard simd_length_squared(n) > 0 else { return nil }
            area.append(n)
            for j in 0..<3 {
                let a = t[j], b = t[(j+1)%3]
                let key = UInt64(min(a,b)) << 32 | UInt64(max(a,b))
                if let other = edges.removeValue(forKey: key) {
                    pairs.append([other,i])
                    if a < core, b < core { lengths.append(simd_distance(predicted[a],predicted[b])) }
                } else { edges[key] = i }
            }
        }
        guard !lengths.isEmpty else { return nil }
        let unit = lengths.sorted()[lengths.count/2] / 4
        guard unit > 0, unit.isFinite else { return nil }
        let x = predicted.map { $0 / unit }
        let goal = fade.indices.map { (target[$0] - predicted[$0]) * (fade[$0] / unit) }
        var ribs = [Rib]()
        for p in pairs {
            let f = faces[p.x], g = faces[p.y]
            guard let c = (0..<3).first(where: { i in
                f[i] != g.x && f[i] != g.y && f[i] != g.z
            }), let d = (0..<3).first(where: { i in
                g[i] != f.x && g[i] != f.y && g[i] != f.z
            }) else { return nil }
            let edge = SIMD4(f[(c+1)%3],f[(c+2)%3],f[c],g[d])
            ribs.append(Rib(edge,x))
        }
        let fit = Fit(x: x, goal: goal, faces: faces, pairs: pairs, ribs:ribs,
                      reciprocal: area.map { $0 * (unit*unit / simd_length_squared($0)) })
        var d = [V](repeating: .zero, count: x.count)
        // Resolve the fold before increasing the attraction of the largest
        // losses. Pulling straight to a buckled target can invert thin faces.
        for (bias, stiffness, degrees) in [(0.0,12.0,42.0),(16,30,40),(56,50,38),(120,100,35)] {
            fit.solve(&d, bias: bias, stiffness: stiffness, limit: cos(degrees * .pi/180))
        }
        let offsets = d.prefix(fade.count).map { unit * $0 }
        guard let distance = offsets.map({ simd_length($0) }).max(), distance > 0,
              offsets.allSatisfy({ simd_length_squared($0).isFinite }) else { return nil }
        self.reference = Array(predicted.prefix(core))
        self.offsets = offsets
        self.faces = faces
        self.pairs = pairs
        self.weights = Array(repeating: 1, count: core)
        self.peak = peak
        self.distance = distance
    }

    private static func normal(_ x: [V], _ f: Face) -> V {
        simd_cross(x[f.y] - x[f.x],x[f.z] - x[f.x])
    }

    /// Continuity of the transverse derivative after unfolding both facets.
    /// This controls the sawtooth produced by long, narrow triangles.
    private struct Rib {
        let edge: SIMD4<Int>
        let coefficients: SIMD4<Double>

        init(_ e: SIMD4<Int>, _ x: [V]) {
            let u = x[e.y]-x[e.x], a = x[e.z]-x[e.x], b = x[e.w]-x[e.x]
            let fa = simd_dot(a,u)/simd_length_squared(u)
            let fb = simd_dot(b,u)/simd_length_squared(u)
            let ra = 1/simd_length(a-fa*u), rb = 1/simd_length(b-fb*u)
            edge = e
            coefficients = [-(1-fa)*ra-(1-fb)*rb,-fa*ra-fb*rb,ra,rb]
        }
    }

    private struct Fit {
        let x, goal: [V]
        let faces: [Face]
        let pairs: [SIMD2<Int>]
        let ribs: [Rib]
        let reciprocal: [V]

        /// Squared deviation, membrane regularity, and hinge and area penalties.
        /// The normal derivative is accumulated per face before scattering it.
        func energy(_ d: [V], _ weights: [Double], _ stiffness: Double, _ limit: Double) -> (Double,[V]) {
            var loss = 0.0
            var g = [V](repeating: .zero, count: d.count)
            for i in goal.indices {
                let r = d[i] - goal[i]
                loss += weights[i] * simd_length_squared(r)
                g[i] = weights[i] * r
            }
            for t in faces {
                for j in 0..<3 {
                    let a = t[j], b = t[(j+1)%3], e = d[b]-d[a]
                    loss += 0.03 * simd_length_squared(e)
                    g[b] += 0.03*e
                    g[a] -= 0.03*e
                }
            }
            for rib in ribs {
                let e = rib.edge, w = rib.coefficients
                let jump = (w.x*d[e.x] + w.y*d[e.y]) + (w.z*d[e.z] + w.w*d[e.w])
                let force = (0.25*stiffness)*jump
                loss += simd_dot(jump,force)
                for j in 0..<4 { g[e[j]] += w[j]*force }
            }
            for alpha in [1.0,0.5] {
                let q = x.indices.map { x[$0] + alpha * d[$0] }
                var n = [V](repeating: .zero, count: faces.count)
                var projection = n, derivative = n
                var inv = [Double](repeating: 0, count: faces.count)
                for (i,t) in faces.enumerated() {
                    let raw = CreaseRelief.normal(q,t)
                    let length = simd_length(raw)
                    guard length > 0 else { return (.infinity,g) }
                    inv[i] = 1 / length
                    n[i] = raw * inv[i]
                    let c = min(0, simd_dot(raw,reciprocal[i]) - 0.4)
                    loss += stiffness * c*c * (1 + 120*c*c)
                    projection[i] = (stiffness * c * (1 + 240*c*c)) * reciprocal[i]
                }
                for p in pairs {
                    let c = min(0,simd_dot(n[p.x],n[p.y])-limit)
                    loss += stiffness * c*c
                    derivative[p.x] += (stiffness*c) * n[p.y]
                    derivative[p.y] += (stiffness*c) * n[p.x]
                }
                for (i,t) in faces.enumerated() {
                    let tangent = derivative[i] - simd_dot(derivative[i],n[i])*n[i]
                    let h = alpha * (inv[i]*tangent + projection[i])
                    let gb = simd_cross(q[t.z]-q[t.x],h)
                    let gc = simd_cross(h,q[t.y]-q[t.x])
                    g[t.y] += gb
                    g[t.z] += gc
                    g[t.x] -= gb+gc
                }
            }
            for i in goal.count..<g.count { g[i] = .zero }
            return (0.5*loss,g)
        }

        private struct Step { let dx, dg: [V]; let inverse: Double }
        private func dot(_ a: [V], _ b: [V]) -> Double {
            var r = 0.0
            for i in goal.indices { r += simd_dot(a[i],b[i]) }
            return r
        }

        /// Limited-memory BFGS with a monotone line search. Keep the outer
        /// two rings fixed so both sides of each boundary hinge are included.
        func solve(_ d: inout [V], bias: Double, stiffness: Double, limit: Double) {
            let weights = goal.map { p in
                let a = min(1, simd_length_squared(p)/(4.5*4.5))
                return 1 + bias*a*a*a*a
            }
            var (loss,g) = energy(d,weights,stiffness,limit)
            var history = [Step]()
            for _ in 0..<65 {
                var dir = g
                var a = [Double](repeating: 0, count: history.count)
                for j in history.indices.reversed() {
                    let h = history[j]
                    a[j] = dot(h.dx,dir)*h.inverse
                    for i in goal.indices { dir[i] -= a[j]*h.dg[i] }
                }
                let factor: Double
                if let h = history.last {
                    factor = 1 / (h.inverse * dot(h.dg,h.dg))
                } else {
                    let largest = dir.reduce(0.0) { max($0,simd_length($1)) }
                    guard largest > 0 else { return }
                    factor = 0.05 / largest
                }
                for i in goal.indices { dir[i] *= factor }
                for (j,h) in history.enumerated() {
                    let b = a[j] - dot(h.dg,dir)*h.inverse
                    for i in goal.indices { dir[i] += b*h.dx[i] }
                }
                let descent = dot(dir,g)
                guard descent > 0 else { return }
                var amount = 1.0
                var accepted = false
                for _ in 0..<16 {
                    let candidate = d.indices.map { d[$0] - amount*dir[$0] }
                    let (value,next) = energy(candidate,weights,stiffness,limit)
                    if value <= loss - 0.0001*amount*descent {
                        let dx = d.indices.map { candidate[$0]-d[$0] }
                        let dg = d.indices.map { next[$0]-g[$0] }
                        let curvature = dot(dx,dg)
                        if curvature > 1e-14 {
                            if history.count == 6 { history.removeFirst() }
                            history.append(Step(dx:dx,dg:dg,inverse:1/curvature))
                        }
                        d = candidate
                        g = next
                        if loss-value < 1e-9 * loss { return }
                        loss = value
                        accepted = true
                        break
                    }
                    amount *= 0.5
                }
                if !accepted { return }
            }
        }
    }

    /// The cross product of two interpolated edges is a quadratic Bezier.
    /// Its scalar projections lie between those of its three coefficients.
    private struct AreaCurve {
        let a, b, c: V
        let length: Double

        init(_ x: [V], _ y: [V], _ t: Face) {
            let u = x[t.y]-x[t.x], v = x[t.z]-x[t.x]
            let p = y[t.y]-y[t.x], q = y[t.z]-y[t.x]
            a = simd_cross(u,v)
            b = 0.5*(simd_cross(u,q)+simd_cross(p,v))
            c = simd_cross(p,q)
            length = simd_length(a)
        }

        func minimum(_ u: V, _ v: V) -> Double {
            // Cubic Bernstein coefficients against a moving offset direction.
            let m = (simd_dot(a,v)+2*simd_dot(b,u))/3
            let n = (2*simd_dot(b,v)+simd_dot(c,u))/3
            return min(simd_dot(a,u),m,n,simd_dot(c,v))
        }

        func minimum(_ other: AreaCurve) -> Double {
            // Quartic coefficients against the neighbouring facet.
            let p = other.a, q = other.b, r = other.c
            let m = 0.5*(simd_dot(a,q)+simd_dot(b,p))
            let n = (simd_dot(a,r)+4*simd_dot(b,q)+simd_dot(c,p))/6
            let l = 0.5*(simd_dot(b,r)+simd_dot(c,q))
            return min(simd_dot(a,p),m,n,l,simd_dot(c,r))
        }
    }

    /// Lower bound over the entire blend, including the small displacement
    /// from renormalising each wall offset to its original length.
    private func margin(_ x: [V], _ y: [V], _ error: [Double]) -> Double {
        var curves = [AreaCurve](), radii = [Double](), errors = [Double]()
        curves.reserveCapacity(faces.count)
        radii.reserveCapacity(faces.count)
        errors.reserveCapacity(faces.count)
        var safety = 1.0
        for f in faces {
            let q = AreaCurve(x,y,f)
            guard q.length > 0 else { return 0 }
            let ea = error[f.x]+error[f.y], eb = error[f.x]+error[f.z]
            let a = max(simd_distance(x[f.x],x[f.y]),simd_distance(y[f.x],y[f.y]))
            let b = max(simd_distance(x[f.x],x[f.z]),simd_distance(y[f.x],y[f.z]))
            let e = a*eb+b*ea+ea*eb
            let projected = min(simd_dot(q.a,q.b),simd_dot(q.a,q.c))/q.length
            safety = min(safety,(projected-e)/q.length)
            curves.append(q)
            errors.append(e)
            radii.append(max(q.length,simd_length(q.b),simd_length(q.c)))
        }
        for p in pairs {
            let i = p.x, j = p.y, u = curves[i], v = curves[j]
            let e = errors[i]*radii[j] + errors[j]*(radii[i]+errors[i])
            safety = min(safety,(u.minimum(v)-e)/(u.length*v.length))
        }
        return safety
    }

    func apply(_ positions: inout [SIMD3<Float>], _ normals: inout [SIMD3<Float>],
               vertices: ArraySlice<Int>, wall: Int, scale: Double, weight: Float,
               air: Double, normalAir: Double, clearance: Double) {
        guard clearance > 0 else { return }
        let gap = min(1,clearance / (2*scale*distance))
        let fade = gap*gap*(3-2*gap)
        let t = min(1,max(0,(air-normalAir)/(peak-normalAir)))
        let strength = fade*Double(weight)*t*t*(3-2*t)
        guard strength > 0 else { return }
        let current = vertices.prefix(reference.count).map {
            (V(positions[$0])+V(positions[$0+wall]))*(0.5/scale)
        }
        guard let (turn,_) = DynamicsFit.poseChange(from:reference,to:current,weights:weights) else { return }
        let outer = vertices.map { V(positions[$0]) }
        let inner = vertices.map { V(positions[$0+wall]) }
        var a = outer, b = inner
        for i in offsets.indices {
            let shift = (strength*scale) * turn.act(offsets[i])
            a[i] += shift
            b[i] += shift
        }
        // Transport thickness along the common outward cone. A narrow
        // triangle needs as much influence as a broad neighbour here.
        let middle = a.indices.map { 0.5*(a[$0]+b[$0]) }
        var area = [V](repeating:.zero,count:vertices.count)
        var safety = 1.0
        for f in faces {
            let n = Self.normal(middle,f)
            guard simd_length_squared(n) > 0 else { return }
            let q = simd_normalize(n)
            area[f.x] += q
            area[f.y] += q
            area[f.z] += q
        }
        let original = a.indices.map { 0.5*(outer[$0]+inner[$0]) }
        var error = [Double](repeating:0,count:vertices.count)
        for i in offsets.indices {
            let old = outer[i]-inner[i]
            guard simd_length_squared(area[i]) > 0, simd_length_squared(old) > 0 else { return }
            let mix = min(1,2*strength)
            let n = (1-mix)*simd_normalize(old) + mix*simd_normalize(area[i])
            guard simd_length_squared(n) > 0 else { return }
            let direction = simd_normalize(n)
            let radius = 0.5*simd_length(old)
            let cosine = simd_dot(simd_normalize(old),direction)
            safety = min(safety,simd_length(area[i]),simd_length(n),1+cosine)
            error[i] = radius * max(0,1-sqrt(max(0,0.5*(1+cosine))))
            a[i] = middle[i]+radius*direction
            b[i] = middle[i]-radius*direction
            if clearance.isFinite {
                let excursion = max(simd_distance(a[i],outer[i]),simd_distance(b[i],inner[i]))
                safety = min(safety,1-(excursion+error[i])/clearance)
            }
        }
        for f in faces {
            let q = AreaCurve(original,middle,f)
            for j in 0..<3 {
                let i = f[j], u = outer[i]-inner[i], v = a[i]-b[i]
                let denominator = q.length*simd_length(u)
                guard denominator > 0 else { return }
                safety = min(safety,q.minimum(u,v)/denominator)
            }
        }
        safety = min(safety,margin(outer,a,error),margin(inner,b,error))
        // Start reducing the whole patch while every orientation remains
        // positive. Moving into a compressed patch therefore fades to zero.
        let h = min(1,max(0,(safety-0.02)/0.10))
        let fraction = h*h*(3-2*h)
        guard fraction > 0 else { return }
        for i in offsets.indices {
            let v = vertices[i]
            let point = original[i] + fraction*(middle[i]-original[i])
            let old = outer[i]-inner[i]
            let delta = old + fraction*((a[i]-b[i])-old)
            let half = 0.5*simd_length(old)*simd_normalize(delta)
            positions[v] = SIMD3<Float>(point+half)
            positions[v+wall] = SIMD3<Float>(point-half)
            if simd_length_squared(area[i]) > 0 {
                let q = SIMD3<Float>(simd_normalize(area[i]))
                let n = normals[v]
                let blend = Float(fraction*min(1,2*strength))
                let combined = n + blend*(q-n)
                if simd_length_squared(combined) > 0 {
                    normals[v] = simd_normalize(combined)
                    normals[v+wall] = -normals[v]
                }
            }
        }
    }
}
