// Batch-bound experimental broad phase and fresh strict witnesses.
// Compile alongside the unchanged StrictFloatWitness.swift, without fast-math.
import Foundation
import Darwin

public struct SweptBoxQuery {
    public let centres: [SIMD3<Float>]
    public let radii: [SIMD3<Double>]
    public init(centres: [SIMD3<Float>], radii: [SIMD3<Double>]) {
        self.centres = centres; self.radii = radii
    }
}
public struct IndexedFace {
    public let vertices: SIMD3<UInt32>
    public init(_ vertices: SIMD3<UInt32>) { self.vertices = vertices }
}
public struct FacePair: Hashable, Comparable {
    public let a: Int, b: Int
    public static func < (x: Self, y: Self) -> Bool { x.a == y.a ? x.b < y.b : x.a < y.a }
}
public enum WitnessError: Error { case invalidInput, outsideWitnessDomain, queryOutOfBatch, unsupportedFloatingPoint }

// Runtime arithmetic uses parsed values to exercise both subnormal input and
// output. This check complements the required non-fast-math compile settings.
private func checkFloatingPointEnvironment() throws {
    guard fegetround() == FE_TONEAREST,
          let normal = Double("2.2250738585072014e-308"),
          let half = Double("0.5"),
          let tiny = Double("4.9406564584124654e-324"),
          normal * half != 0, tiny * 2 != 0 else {
        throw WitnessError.unsupportedFloatingPoint
    }
}
public struct WitnessResult {
    /// Candidate face pairs for this box, with global topology indices.
    public let live: [FacePair]
    public let noAxis: [FacePair]
    public let deferred: [FacePair]
    public let affectedAreaDeferred: [Int]
    public let cacheAttempts: Int, cachePassed: Int
    /// True only when every affected face and every candidate pair is proved.
    public var fullyProven: Bool { deferred.isEmpty && affectedAreaDeferred.isEmpty }
}
private struct Box {
    var lo: SIMD3<Double>, hi: SIMD3<Double>
    func overlaps(_ b: Box) -> Bool {
        (0..<3).allSatisfy { hi[$0] >= b.lo[$0] && b.hi[$0] >= lo[$0] }
    }
    mutating func include(_ b: Box) {
        for k in 0..<3 { lo[k] = min(lo[k],b.lo[k]); hi[k] = max(hi[k],b.hi[k]) }
    }
}
private func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
    SIMD3(a.y*b.z-a.z*b.y, a.z*b.x-a.x*b.z, a.x*b.y-a.y*b.x)
}
private func unit(_ a: SIMD3<Double>) -> SIMD3<Double> {
    let n = (a.x*a.x+a.y*a.y+a.z*a.z).squareRoot()
    return n > 0 && n.isFinite ? a/n : .zero
}

// Each instance owns an immutable, single-frame input batch and topology.
// Every changed or nonzero-radius vertex must have all incident faces marked
// affected. Each query uses its prebound ordinal and recomputes all evidence.
// No-axis pairs are included in deferred; deferred requires an exact fallback.
// Instances mutate the proposed-axis cache and must be used serially.
public final class FineWallIndex {
    private let faces: [IndexedFace], affected: [Bool], queries: [SweptBoxQuery]
    private let keys: [FacePair]
    private var proposal: [FacePair: SIMD3<Double>] = [:]
    public init(faces: [IndexedFace], affected: [Bool], queries: [SweptBoxQuery]) throws {
        try checkFloatingPointEnvironment()
        guard !faces.isEmpty, affected.count == faces.count, !queries.isEmpty,
              let first = queries.first, !first.centres.isEmpty else { throw WitnessError.invalidInput }
        let count = first.centres.count
        for f in faces {
            let v = f.vertices
            guard v.x != v.y && v.x != v.z && v.y != v.z,
                  Int(v.x) < count && Int(v.y) < count && Int(v.z) < count else { throw WitnessError.invalidInput }
        }
        for q in queries {
            guard q.centres.count == count && q.radii.count == count else { throw WitnessError.invalidInput }
            for i in 0..<count {
                for k in 0..<3 {
                    let c = q.centres[i][k], r = q.radii[i][k]
                    guard c.isFinite && r.isFinite && r >= 0 else { throw WitnessError.invalidInput }
                    guard abs(c) < 0.9 && r < 0.01 else { throw WitnessError.outsideWitnessDomain }
                }
            }
        }
        var moved = Array(repeating: false, count: count)
        for q in queries {
            for i in 0..<count {
                for k in 0..<3 {
                    if q.radii[i][k] != 0 || q.centres[i][k].bitPattern != first.centres[i][k].bitPattern {
                        moved[i] = true
                    }
                }
            }
        }
        for i in faces.indices {
            let v = faces[i].vertices
            if moved[Int(v.x)] || moved[Int(v.y)] || moved[Int(v.z)] {
                guard affected[i] else { throw WitnessError.invalidInput }
            }
        }
        self.faces = faces; self.affected = affected; self.queries = queries
        // Union per face over the exact bound batch. No stationary-point
        // assumption is needed, including for unaffected neighbouring faces.
        var union = Self.faceBoxes(faces, first)
        for q in queries.dropFirst() {
            let boxes = Self.faceBoxes(faces,q)
            for i in union.indices { union[i].include(boxes[i]) }
        }
        let owners = union.indices.filter { affected[$0] }
        guard let initial = owners.first else { throw WitnessError.invalidInput }
        var region = union[initial]
        for i in owners.dropFirst() { region.include(union[i]) }
        let local = union.indices.filter { union[$0].overlaps(region) || affected[$0] }
        var extent = SIMD3<Double>.zero
        for k in 0..<3 { extent[k] = region.hi[k] - region.lo[k] }
        let axis = extent.x >= extent.y && extent.x >= extent.z ? 0 : (extent.y >= extent.z ? 1 : 2)
        let order = local.sorted { union[$0].lo[axis] < union[$1].lo[axis] }
        var found = Set<FacePair>()
        for a in union.indices where affected[a] {
            for b in order {
                if union[b].lo[axis] > union[a].hi[axis] { break }
                if a == b || (affected[b] && b < a) { continue }
                if union[a].overlaps(union[b]) { found.insert(FacePair(a: min(a,b), b: max(a,b))) }
            }
        }
        keys = found.sorted()
    }
    private static func faceBoxes(_ faces: [IndexedFace], _ q: SweptBoxQuery) -> [Box] {
        let vertices: [Box] = q.centres.indices.map { i in
            var lo = SIMD3<Double>.zero, hi = lo
            for k in 0..<3 {
                let c = Double(q.centres[i][k]), r = q.radii[i][k]
                lo[k] = r == 0 ? c : (c-r).nextDown
                hi[k] = r == 0 ? c : (c+r).nextUp
            }
            return Box(lo: lo, hi: hi)
        }
        return faces.map { f in
            var b = vertices[Int(f.vertices.x)]
            b.include(vertices[Int(f.vertices.y)]); b.include(vertices[Int(f.vertices.z)]); return b
        }
    }
    public func query(_ ordinal: Int) throws -> WitnessResult {
        try checkFloatingPointEnvironment()
        guard queries.indices.contains(ordinal) else { throw WitnessError.queryOutOfBatch }
        let q = queries[ordinal], boxes = Self.faceBoxes(faces,q)
        func vertex(_ id: UInt32) -> StrictFloatWitnessVertex {
            StrictFloatWitnessVertex(id: id, centre: q.centres[Int(id)], radius: q.radii[Int(id)])
        }
        func face(_ i: Int) -> StrictFloatWitnessFace {
            let v = faces[i].vertices; return StrictFloatWitnessFace(vertex(v.x),vertex(v.y),vertex(v.z))
        }
        var areaDeferred: [Int] = []
        for i in faces.indices where affected[i] {
            if StrictFloatWitness.area(face(i)) != .proven { areaDeferred.append(i) }
        }
        var live: [FacePair] = [], noAxis: [FacePair] = [], deferred: [FacePair] = []
        var cacheAttempts = 0, cachePassed = 0
        for pair in keys where boxes[pair.a].overlaps(boxes[pair.b]) {
            live.append(pair)
            let fa = face(pair.a), fb = face(pair.b)
            if let cached = proposal[pair] {
                cacheAttempts += 1
                switch StrictFloatWitness.separate(fa,fb,axis: cached) {
                case .proven: cachePassed += 1; continue
                case .deferExact: break
                case .invalid: throw WitnessError.invalidInput
                }
            }
            let av = faces[pair.a].vertices, bv = faces[pair.b].vertices
            let idsA = [av.x,av.y,av.z], idsB = [bv.x,bv.y,bv.z]
            let shared = idsA.filter { idsB.contains($0) }.sorted()
            guard shared.count < 3 else { throw WitnessError.invalidInput }
            func pos(_ id: UInt32) -> SIMD3<Double> { SIMD3<Double>(q.centres[Int(id)]) }
            let a = idsA.map(pos), b = idsB.map(pos)
            let ea = [a[1]-a[0],a[2]-a[1],a[0]-a[2]]
            let eb = [b[1]-b[0],b[2]-b[1],b[0]-b[2]]
            let na = cross(ea[0], -ea[2]), nb = cross(eb[0], -eb[2])
            var axes: [SIMD3<Double>] = []
            var rays: [SIMD3<Double>] = []
            if shared.count == 1 {
                let o = pos(shared[0]); rays = idsA.filter { $0 != shared[0] }.map { unit(pos($0)-o) }
                rays += idsB.filter { $0 != shared[0] }.map { unit(o-pos($0)) }
                axes.append(rays.reduce(.zero,+))
            }
            axes += [na, nb]
            if shared.count == 2 { axes.append(unit(na)+unit(nb)) }
            else {
                for x in ea {
                    axes += [cross(na,x),cross(nb,x)]
                    for y in eb { axes.append(cross(x,y)) }
                }
                for y in eb { axes += [cross(na,y),cross(nb,y)] }
                for i in rays.indices {
                    for j in rays.indices where j > i { axes += [cross(rays[i],rays[j]),rays[i]+rays[j]] }
                    axes += [cross(na,rays[i]),cross(nb,rays[i])]
                }
            }
            var usable = false, proven = false
            for axis in axes {
                let m = max(abs(axis.x),max(abs(axis.y),abs(axis.z)))
                if !m.isFinite || m == 0 || m > 1024 { continue }
                usable = true
                switch StrictFloatWitness.separate(fa,fb,axis: axis) {
                case .proven: proposal[pair] = axis; proven = true
                case .deferExact: break
                case .invalid: throw WitnessError.invalidInput
                }
                if proven { break }
            }
            if !proven { if !usable { noAxis.append(pair) }; deferred.append(pair) }
        }
        return WitnessResult(live: live,noAxis: noAxis,deferred: deferred,affectedAreaDeferred: areaDeferred,cacheAttempts:cacheAttempts,cachePassed:cachePassed)
    }
}
