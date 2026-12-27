import Compression
import Foundation
import simd
import BalloonAVBD

/// Minimal zero-dependency ZIP + NPY + USDA loader for real BalloonBox OPEN handoff packages
/// (Round v11, Donut D20 v5, Treble) and `Docs/Refactor/Evidence/torus.usdz`.
enum BenchAssetLoader {
    typealias Vec3 = SIMD3<Double>
    typealias Tri = SIMD3<Int32>

    struct RawMesh {
        var vertices: [Vec3]
        var triangles: [Tri]
    }

    // MARK: - Minimal ZIP Reader (Stored + Deflate via Apple Compression framework)

    struct ZipEntry {
        let name: String
        let method: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    struct MiniZip {
        let data: Data
        let entries: [ZipEntry]

        init(data: Data) throws {
            self.data = data
            let bytes = [UInt8](data)
            let n = bytes.count
            // Locate End of Central Directory (0x06054b50)
            var eocd = -1
            let searchStart = max(0, n - 65557)
            for i in stride(from: n - 22, through: searchStart, by: -1) {
                if bytes[i] == 0x50 && bytes[i + 1] == 0x4b && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 {
                    eocd = i
                    break
                }
            }
            guard eocd >= 0 else { throw NSError(domain: "MiniZip", code: 1, userInfo: [NSLocalizedDescriptionKey: "No EOCD"]) }

            func u16(_ o: Int) -> UInt16 { UInt16(bytes[o]) | (UInt16(bytes[o + 1]) << 8) }
            func u32(_ o: Int) -> UInt32 {
                UInt32(bytes[o]) | (UInt32(bytes[o + 1]) << 8) | (UInt32(bytes[o + 2]) << 16) | (UInt32(bytes[o + 3]) << 24)
            }
            func u64(_ o: Int) -> UInt64 {
                UInt64(u32(o)) | (UInt64(u32(o + 4)) << 32)
            }

            var cdOffset = UInt64(u32(eocd + 16))
            var entryCount = UInt64(u16(eocd + 10))

            // Handle ZIP64 EOCD locator if present
            if cdOffset == 0xFFFF_FFFF || entryCount == 0xFFFF {
                let loc = eocd - 20
                if loc >= 0 && bytes[loc] == 0x50 && bytes[loc + 1] == 0x4b && bytes[loc + 2] == 0x06 && bytes[loc + 3] == 0x07 {
                    let z64Off = Int(u64(loc + 8))
                    if z64Off >= 0 && z64Off + 56 <= n {
                        entryCount = u64(z64Off + 32)
                        cdOffset = u64(z64Off + 48)
                    }
                }
            }

            var parsed: [ZipEntry] = []
            var pos = Int(cdOffset)
            for _ in 0..<Int(entryCount) {
                guard pos + 46 <= n,
                      bytes[pos] == 0x50 && bytes[pos + 1] == 0x4b && bytes[pos + 2] == 0x01 && bytes[pos + 3] == 0x02 else { break }
                let method = u16(pos + 10)
                var compSize = UInt64(u32(pos + 20))
                var uncompSize = UInt64(u32(pos + 24))
                let nameLen = Int(u16(pos + 28))
                let extraLen = Int(u16(pos + 30))
                let commentLen = Int(u16(pos + 32))
                var localOff = UInt64(u32(pos + 42))
                let name = String(bytes: bytes[(pos + 46)..<(pos + 46 + nameLen)], encoding: .utf8) ?? ""

                // Parse ZIP64 extra field if needed
                var ePos = pos + 46 + nameLen
                let eEnd = ePos + extraLen
                while ePos + 4 <= eEnd {
                    let hdrID = u16(ePos)
                    let sz = Int(u16(ePos + 2))
                    ePos += 4
                    if hdrID == 0x0001 {
                        var fPos = ePos
                        if uncompSize == 0xFFFF_FFFF && fPos + 8 <= ePos + sz { uncompSize = u64(fPos); fPos += 8 }
                        if compSize == 0xFFFF_FFFF && fPos + 8 <= ePos + sz { compSize = u64(fPos); fPos += 8 }
                        if localOff == 0xFFFF_FFFF && fPos + 8 <= ePos + sz { localOff = u64(fPos); fPos += 8 }
                    }
                    ePos += sz
                }

                parsed.append(ZipEntry(
                    name: name, method: method,
                    compressedSize: compSize, uncompressedSize: uncompSize,
                    localHeaderOffset: localOff
                ))
                pos += 46 + nameLen + extraLen + commentLen
            }
            self.entries = parsed
        }

        func read(_ entry: ZipEntry) throws -> Data {
            let lo = Int(entry.localHeaderOffset)
            let nameLen = Int(UInt16(data[lo + 26]) | (UInt16(data[lo + 27]) << 8))
            let extraLen = Int(UInt16(data[lo + 28]) | (UInt16(data[lo + 29]) << 8))
            let dataStart = lo + 30 + nameLen + extraLen
            let dataEnd = dataStart + Int(entry.compressedSize)
            let slice = data[dataStart..<dataEnd]
            if entry.method == 0 {
                return Data(slice)
            } else if entry.method == 8 {
                let dstCap = max(Int(entry.uncompressedSize), 16)
                var out = Data(count: dstCap)
                let decodedCount = out.withUnsafeMutableBytes { dstBuf in
                    slice.withUnsafeBytes { srcBuf in
                        compression_decode_buffer(
                            dstBuf.bindMemory(to: UInt8.self).baseAddress!,
                            dstCap,
                            srcBuf.bindMemory(to: UInt8.self).baseAddress!,
                            slice.count,
                            nil,
                            COMPRESSION_ZLIB
                        )
                    }
                }
                guard decodedCount > 0 || entry.uncompressedSize == 0 else {
                    throw NSError(domain: "MiniZip", code: 2, userInfo: [NSLocalizedDescriptionKey: "Deflate decode failed for \(entry.name)"])
                }
                out.count = decodedCount
                return out
            } else {
                throw NSError(domain: "MiniZip", code: 3, userInfo: [NSLocalizedDescriptionKey: "Unsupported method \(entry.method)"])
            }
        }
    }

    // MARK: - Minimal NPY Reader

    struct NPYArray {
        let shape: [Int]
        let descr: String
        let payload: Data

        init(data: Data) throws {
            guard data.count > 10,
                  data[0] == 0x93, data[1] == 0x4E, data[2] == 0x55, data[3] == 0x4D, data[4] == 0x50, data[5] == 0x59 else {
                throw NSError(domain: "NPY", code: 1, userInfo: [NSLocalizedDescriptionKey: "Bad magic"])
            }
            let major = data[6]
            let hLen: Int
            let off: Int
            if major == 1 {
                hLen = Int(UInt16(data[8]) | (UInt16(data[9]) << 8))
                off = 10
            } else {
                hLen = Int(UInt32(data[8]) | (UInt32(data[9]) << 8) | (UInt32(data[10]) << 16) | (UInt32(data[11]) << 24))
                off = 12
            }
            let hdrStr = String(data: data[off..<(off + hLen)], encoding: .ascii) ?? ""
            // Parse 'descr': '...'
            var parsedDescr = ""
            if let r1 = hdrStr.range(of: "'descr'"),
               let q1 = hdrStr[r1.upperBound...].firstIndex(of: "'"),
               let q2 = hdrStr[hdrStr.index(after: q1)...].firstIndex(of: "'") {
                parsedDescr = String(hdrStr[hdrStr.index(after: q1)..<q2])
            }
            var parsedShape: [Int] = []
            if let r1 = hdrStr.range(of: "'shape'"),
               let p1 = hdrStr[r1.upperBound...].firstIndex(of: "("),
               let p2 = hdrStr[p1...].firstIndex(of: ")") {
                let inner = hdrStr[hdrStr.index(after: p1)..<p2]
                for part in inner.split(separator: ",") {
                    if let v = Int(part.trimmingCharacters(in: .whitespaces)) { parsedShape.append(v) }
                }
            }
            self.shape = parsedShape
            self.descr = parsedDescr
            self.payload = data[(off + hLen)...]
        }

        func asDoubles() -> [Double] {
            let count = payload.count / 8
            return payload.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: Double.self)
                return Array(ptr.prefix(count))
            }
        }

        func asInt64s() -> [Int64] {
            let count = payload.count / 8
            return payload.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: Int64.self)
                return Array(ptr.prefix(count))
            }
        }
    }

    // MARK: - Load Real `Docs/Refactor/Evidence/torus.usdz`

    static func loadTorusUSDZ(at url: URL) throws -> StaticTriangleMeshBVH {
        let data = try Data(contentsOf: url)
        let zip = try MiniZip(data: data)
        guard let entry = zip.entries.first(where: { $0.name.hasSuffix(".usda") }) else {
            throw NSError(domain: "USDZ", code: 1, userInfo: [NSLocalizedDescriptionKey: "No .usda in torus.usdz"])
        }
        let text = String(data: try zip.read(entry), encoding: .utf8) ?? ""
        // Parse faceVertexIndices = [...] and points = [(x,y,z), ...]
        func extractBracket(after key: String) -> String {
            guard let r = text.range(of: key),
                  let b1 = text[r.upperBound...].firstIndex(of: "["),
                  let b2 = text[b1...].firstIndex(of: "]") else { return "" }
            return String(text[text.index(after: b1)..<b2])
        }
        let idxStr = extractBracket(after: "faceVertexIndices")
        let indices = idxStr.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { Int32($0) }
        var tris: [Tri] = []
        for i in stride(from: 0, to: indices.count - 2, by: 3) {
            tris.append(Tri(indices[i], indices[i + 1], indices[i + 2]))
        }
        let ptsStr = extractBracket(after: "points")
        let nums = ptsStr
            .replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .compactMap { Double($0) }
        var verts: [Vec3] = []
        for i in stride(from: 0, to: nums.count - 2, by: 3) {
            verts.append(Vec3(nums[i], nums[i + 1], nums[i + 2]))
        }
        return StaticTriangleMeshBVH(vertices: verts, triangles: tris)
    }

    // MARK: - Load Real Round v11 OPEN Package (1:1 Scale)

    static func loadRoundV11Asset(
        zipURL: URL,
        targetColumns: Int = 36,
        targetRings: Int = 44
    ) throws -> (asset: BalloonShellAssetV2, endpointVolumesL: [String: Double], endpointBounds: [String: Vec3]) {
        let outerZip = try MiniZip(data: try Data(contentsOf: zipURL))
        let names = [
            ("D", "round-deflated-untied-v11-midsurface.npz"),
            ("P", "round-puffed-untied-v11-midsurface.npz"),
            ("N", "round-normal-untied-v11-midsurface.npz"),
            ("MAX", "round-max-untied-v11-midsurface.npz"),
        ]

        struct RingGridData {
            let rings: [[Vec3]] // Y-up BalloonBox space, mouth at y=0
            let pole: Vec3
            let thickness: [Double] // per ring
            let volume: Double
        }

        var decoded: [String: RingGridData] = [:]
        var volsL: [String: Double] = [:]
        var bounds: [String: Vec3] = [:]

        for (tag, fname) in names {
            guard let entry = outerZip.entries.first(where: { $0.name.hasSuffix(fname) }) else {
                throw NSError(domain: "RoundLoader", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing \(fname)"])
            }
            let npz = try MiniZip(data: try outerZip.read(entry))
            func loadArr(_ k: String) throws -> NPYArray {
                guard let e = npz.entries.first(where: { $0.name == "\(k).npy" }) else {
                    throw NSError(domain: "RoundLoader", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing \(k).npy"])
                }
                return try NPYArray(data: try npz.read(e))
            }
            let posArr = try loadArr("positions_m")
            let thArr = try loadArr("thickness_m")
            let faceArr = try loadArr("faces_flat")
            let offArr = try loadArr("face_offsets")
            let rimArr = try loadArr("rim_ids")

            let posFlat = posArr.asDoubles()
            let thFlat = thArr.asDoubles()
            let faces = faceArr.asInt64s()
            let offsets = offArr.asInt64s()
            let rim = rimArr.asInt64s().map { Int($0) }
            let nVerts = posArr.shape[0]

            var pts = [Vec3](repeating: .zero, count: nVerts)
            for i in 0..<nVerts {
                pts[i] = Vec3(posFlat[3 * i], posFlat[3 * i + 1], posFlat[3 * i + 2])
            }
            var mouth = Vec3.zero
            for r in rim { mouth += pts[r] }
            mouth /= Double(rim.count)
            for i in 0..<nVerts { pts[i] -= mouth }

            var nbrs = [[Int]](repeating: [], count: nVerts)
            var vol = 0.0
            for f in 0..<(offsets.count - 1) {
                let s = Int(offsets[f]), e = Int(offsets[f + 1])
                let cnt = e - s
                for k in 0..<cnt {
                    let a = Int(faces[s + k]), b = Int(faces[s + (k + 1) % cnt])
                    nbrs[a].append(b); nbrs[b].append(a)
                }
                let p0 = pts[Int(faces[s])]
                for k in 1..<(cnt - 1) {
                    vol += simd_dot(p0, simd_cross(pts[Int(faces[s + k])], pts[Int(faces[s + k + 1])])) / 6.0
                }
            }
            vol = abs(vol)

            // BFS rings from rim
            var level = [Int](repeating: -1, count: nVerts)
            var frontier = rim
            for r in rim { level[r] = 0 }
            var levels: [[Int]] = [rim]
            while !frontier.isEmpty {
                var next: [Int] = []
                for u in frontier {
                    for v in nbrs[u] where level[v] < 0 {
                        level[v] = levels.count
                        next.append(v)
                    }
                }
                if !next.isEmpty { levels.append(next) }
                frontier = next
            }

            // Convert handoff (X, Y, Z) -> BalloonBox (X, Z, -Y) (+Y up)
            func toScene(_ p: Vec3) -> Vec3 { Vec3(p.x, p.z, -p.y) }
            var ringsOut: [[Vec3]] = []
            var ringTh: [Double] = []
            for rIdx in 0..<(levels.count - 1) {
                let sortedIds = levels[rIdx].sorted { atan2(pts[$0].y, pts[$0].x) < atan2(pts[$1].y, pts[$1].x) }
                ringsOut.append(sortedIds.map { toScene(pts[$0]) })
                let meanTh = sortedIds.reduce(0.0) { $0 + thFlat[$1] } / Double(sortedIds.count)
                ringTh.append(meanTh)
            }
            let pole = toScene(pts[levels.last![0]])

            var bMin = pole, bMax = pole
            for r in ringsOut { for p in r { bMin = simd_min(bMin, p); bMax = simd_max(bMax, p) } }
            volsL[tag] = vol * 1000.0
            bounds[tag] = bMax - bMin
            decoded[tag] = RingGridData(rings: ringsOut, pole: pole, thickness: ringTh, volume: vol)
        }

        // Build clean isotropic simulation cage from P-state (starting at ring 48 = end of rolled lip!)
        let pData = decoded["P"]!
        let dData = decoded["D"]!
        let attachRing = 48
        let pMemRings = Array(pData.rings.dropFirst(attachRing))
        let dMemRings = Array(dData.rings.dropFirst(attachRing))
        let pMemTh = Array(pData.thickness.dropFirst(attachRing))

        // Sample meridian rings evenly by arclength in P state
        var arc = [Double](repeating: 0.0, count: pMemRings.count + 1)
        func ringMean(_ ring: [Vec3]) -> SIMD2<Double> {
            let r = ring.reduce(0.0) { $0 + sqrt($1.x * $1.x + $1.z * $1.z) } / Double(ring.count)
            let y = ring.reduce(0.0) { $0 + $1.y } / Double(ring.count)
            return SIMD2(r, y)
        }
        let pProf = pMemRings.map(ringMean) + [SIMD2(0.0, pData.pole.y)]
        for i in 1..<pProf.count {
            arc[i] = arc[i - 1] + simd_distance(pProf[i - 1], pProf[i])
        }
        let totalArc = arc.last!

        var chosenRowIndices: [Int] = [0]
        for k in 1..<targetRings {
            let targetS = totalArc * (Double(k) / Double(targetRings))
            let best = (1..<(pMemRings.count - 1)).min { abs(arc[$0] - targetS) < abs(arc[$1] - targetS) }!
            if best > chosenRowIndices.last! { chosenRowIndices.append(best) }
        }

        // Smooth column count per ring: uniform 24 on lip/neck, 36 on body, tapering 18 -> 9 ONLY at top pole!
        let srcCols = pMemRings[0].count
        let nRows = chosenRowIndices.count
        var ringColCounts = [Int](repeating: targetColumns, count: nRows)
        for r in 0..<nRows {
            let srcR = chosenRowIndices[r]
            let rad = pProf[srcR].x
            if r >= nRows - 2 {
                ringColCounts[r] = (r == nRows - 1) ? 9 : 18
            } else if rad < 0.015 {
                ringColCounts[r] = 24
            } else {
                ringColCounts[r] = targetColumns
            }
        }

        var restPos: [Vec3] = []
        var defPos: [Vec3] = []
        var restTh: [Double] = []
        var lipPin: [Float] = []
        var ringOffsets = [Int](repeating: 0, count: nRows)

        for r in 0..<nRows {
            ringOffsets[r] = restPos.count
            let srcRow = chosenRowIndices[r]
            let dRow = min(dMemRings.count - 1, Int((Double(srcRow) / Double(max(1, pMemRings.count - 1)) * Double(dMemRings.count - 1)).rounded()))
            let cols = ringColCounts[r]
            for c in 0..<cols {
                let sc = (c * srcCols) / cols
                restPos.append(pMemRings[srcRow][sc])
                defPos.append(dMemRings[dRow][sc])
                restTh.append(max(pMemTh[srcRow], 0.00027))
                // BX-53: ONLY lip ring 0 is pinned! Every neck/shoulder/body node has lipPinWeight == 0!
                lipPin.append(r == 0 ? 1.0 : 0.0)
            }
        }
        let poleIdx = Int32(restPos.count)
        restPos.append(pData.pole)
        defPos.append(dData.pole)
        restTh.append(max(pMemTh.last ?? 0.00027, 0.00027))
        lipPin.append(0.0)

        // Shift so lip ring sits at y = 0.0
        let lipCols = ringColCounts[0]
        let lipY = restPos.prefix(lipCols).reduce(0.0) { $0 + $1.y } / Double(lipCols)
        for i in 0..<restPos.count { restPos[i].y -= lipY; defPos[i].y -= lipY }

        // Build clean manifold triangles bridging differing ring sizes without T-junctions
        var tris: [Tri] = []
        for r in 0..<(nRows - 1) {
            let n = ringColCounts[r], l = ringColCounts[r + 1]
            let a0 = ringOffsets[r], b0 = ringOffsets[r + 1]
            var a = 0, b = 0
            while a < n || b < l {
                let u = Int32(a0 + a % n)
                let v = Int32(b0 + b % l)
                let diff = (a + 1) * l - (b + 1) * n
                if a < n && (diff < 0 || (diff == 0 && r % 2 == 0)) {
                    tris.append(Tri(u, v, Int32(a0 + (a + 1) % n)))
                    a += 1
                } else {
                    tris.append(Tri(u, v, Int32(b0 + (b + 1) % l)))
                    b += 1
                }
            }
        }
        let topRingStart = ringOffsets[nRows - 1]
        let topCols = ringColCounts[nRows - 1]
        for c in 0..<topCols {
            let cn = (c + 1) % topCols
            tris.append(Tri(Int32(topRingStart + c), poleIdx, Int32(topRingStart + cn)))
        }

        let lipRing = (0..<lipCols).map { Int32($0) }
        // Data-driven dip-molded smooth shear modulus field (universal geometry-only, zero family special-cases):
        // Smoothly stiffer near the lip/neck (geodesic distance from mouth rim) and in negative-Gaussian-curvature
        // saddle regions (through-holes / eye-holes) so the neck tapers naturally without being swallowed and
        // genus >= 1 holes stay open under inflation, while staying 100% free to expand under pressure (BX-53).
        let triMu = Self.computeSmoothModulusField(
            positions: restPos, triangles: tris, lipRing: lipRing, baseMu: 3.5e5
        )

        let pVol = decoded["P"]!.volume
        let dVol = decoded["D"]!.volume
        let nVol = decoded["N"]!.volume
        let maxVol = decoded["MAX"]!.volume
        // Standard 1 atm air inventories (real 1:1 scale: ~0.06 L D, ~0.12 L P, ~15 L N, ~40 L MAX!)
        let asset = BalloonShellAssetV2(
            name: "Round-v11-OPEN",
            restPositions: restPos,
            triangles: tris,
            lipRing: lipRing,
            lipPinWeight: lipPin,
            restThickness: restTh,
            triangleShearModulus: triMu,
            gentJm: 110.0,
            gentAlphaTail: 0.90,
            bendingModulus: 2.2e5,
            density: 940.0,
            deflatedPositions: defPos,
            deflatedAir: dVol,
            puffedAir: pVol,
            normalAir: nVol * 1.025,
            maxAir: maxVol * 1.07,
            subdivisionLevels: 2,
            applyLoopLimit: true
        )
        return (asset, volsL, bounds)
    }

    // MARK: - Load Real Donut D20 v5 or Treble OPEN Package (1:1 Scale, Manifold Coarsening + Disk Cache)

    static func loadShellFamilyAsset(
        familyName: String,
        zipURL: URL,
        pEntrySuffix: String,
        nEntrySuffix: String,
        maxEntrySuffix: String,
        dEntrySuffix: String,
        targetNodes: Int,
        cacheDir: URL
    ) throws -> (asset: BalloonShellAssetV2, endpointVolumesL: [String: Double], highResMaxMesh: RawMesh?) {
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let cacheFile = cacheDir.appendingPathComponent("\(familyName)-\(targetNodes)-v1.json")

        struct CachedShell: Codable {
            let vertices: [[Double]]
            let triangles: [[Int32]]
            let lipRing: [Int32]
            let endpointVolumesL: [String: Double]
            let restThickness: Double
        }

        if let data = try? Data(contentsOf: cacheFile),
           let cached = try? JSONDecoder().decode(CachedShell.self, from: data) {
            let verts = cached.vertices.map { Vec3($0[0], $0[1], $0[2]) }
            let tris = cached.triangles.map { Tri($0[0], $0[1], $0[2]) }
            let lipSet = Set(cached.lipRing)
            let lipPin = (0..<verts.count).map { lipSet.contains(Int32($0)) ? Float(1.0) : Float(0.0) }
            let restTh = [Double](repeating: cached.restThickness, count: verts.count)
            let triMu = Self.computeSmoothModulusField(
                positions: verts, triangles: tris, lipRing: cached.lipRing, baseMu: 3.5e5
            )
            let pVol = (cached.endpointVolumesL["P"] ?? 0.5) * 1e-3
            let dVol = (cached.endpointVolumesL["D"] ?? 0.1) * 1e-3
            let nVol = (cached.endpointVolumesL["N"] ?? 10.0) * 1e-3
            let mVol = (cached.endpointVolumesL["MAX"] ?? 24.0) * 1e-3
            let asset = BalloonShellAssetV2(
                name: familyName,
                restPositions: verts,
                triangles: tris,
                lipRing: cached.lipRing,
                lipPinWeight: lipPin,
                restThickness: restTh,
                triangleShearModulus: triMu,
                gentJm: 110.0,
                gentAlphaTail: 0.90,
                bendingModulus: 2.2e5,
                density: 940.0,
                deflatedPositions: nil,
                deflatedAir: dVol,
                puffedAir: pVol,
                normalAir: nVol * 1.03,
                maxAir: mVol * 1.07,
                subdivisionLevels: 2,
                applyLoopLimit: true
            )
            return (asset, cached.endpointVolumesL, nil)
        }

        let outerZip = try MiniZip(data: try Data(contentsOf: zipURL))

        func loadOuterWall(_ suffix: String) throws -> (verts: [Vec3], tris: [Tri], vol: Double, area: Double, innerVol: Double) {
            guard let entry = outerZip.entries.first(where: { $0.name.hasSuffix(suffix) }) else {
                throw NSError(domain: "ShellLoader", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing \(suffix)"])
            }
            let npz = try MiniZip(data: try outerZip.read(entry))
            guard let vE = npz.entries.first(where: { $0.name == "vertices.npy" }),
                  let fE = npz.entries.first(where: { $0.name == "faces.npy" }) else {
                throw NSError(domain: "ShellLoader", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing vertices/faces in \(suffix)"])
            }
            let vArr = try NPYArray(data: try npz.read(vE))
            let fArr = try NPYArray(data: try npz.read(fE))
            let vFlat = vArr.asDoubles()
            let fFlat = fArr.asInt64s()
            let nV = vArr.shape[0]
            let nF = fArr.shape[0]

            // Center lowest bead ring at (0,0,0) in handoff Z-up axes
            var bottom = Double.infinity
            for i in 0..<nV { bottom = min(bottom, vFlat[3 * i + 2]) }
            var rx = 0.0, ry = 0.0, rCnt = 0.0
            for i in 0..<nV where vFlat[3 * i + 2] < bottom + 0.3e-3 {
                rx += vFlat[3 * i]; ry += vFlat[3 * i + 1]; rCnt += 1.0
            }
            let mx = rx / max(rCnt, 1.0), my = ry / max(rCnt, 1.0)
            let cut = 0.00175 // Same cut height as ShellOpenInflation.cut

            var rawV = [Vec3](repeating: .zero, count: nV)
            for i in 0..<nV {
                rawV[i] = Vec3(vFlat[3 * i] - mx, vFlat[3 * i + 1] - my, vFlat[3 * i + 2] - bottom)
            }
            // Keep triangles above cut and split connected components (outer wall vs inner wall)
            var keptTris: [Tri] = []
            keptTris.reserveCapacity(nF)
            var parent = [Int32](0..<Int32(nV))
            func find(_ x: Int32) -> Int32 {
                var a = x
                while parent[Int(a)] != a {
                    parent[Int(a)] = parent[Int(parent[Int(a)])]
                    a = parent[Int(a)]
                }
                return a
            }
            for i in 0..<nF {
                let a = Int32(fFlat[3 * i]), b = Int32(fFlat[3 * i + 1]), c = Int32(fFlat[3 * i + 2])
                if rawV[Int(a)].z >= cut && rawV[Int(b)].z >= cut && rawV[Int(c)].z >= cut {
                    keptTris.append(Tri(a, b, c))
                    let ra = find(a)
                    parent[Int(find(b))] = ra
                    parent[Int(find(c))] = ra
                }
            }
            var groups: [Int32: [Tri]] = [:]
            for t in keptTris { groups[find(t.x), default: []].append(t) }

            struct Comp { let v: [Vec3]; let f: [Tri]; let vol: Double; let area: Double }
            var comps: [Comp] = []
            for (_, gTris) in groups where gTris.count >= 200 {
                var map = [Int32](repeating: -1, count: nV)
                var cv: [Vec3] = []
                var cf: [Tri] = []
                cf.reserveCapacity(gTris.count)
                for t in gTris {
                    var nf = t
                    for k in 0..<3 {
                        let old = Int(t[k])
                        if map[old] < 0 { map[old] = Int32(cv.count); cv.append(rawV[old]) }
                        nf[k] = map[old]
                    }
                    cf.append(nf)
                }
                var vol = 0.0, area = 0.0
                for t in cf {
                    let a = cv[Int(t.x)], b = cv[Int(t.y)], c = cv[Int(t.z)]
                    vol += simd_dot(a, simd_cross(b, c)) / 6.0
                    area += 0.5 * simd_length(simd_cross(b - a, c - a))
                }
                let oriented = vol < 0 ? cf.map { Tri($0.x, $0.z, $0.y) } : cf
                comps.append(Comp(v: cv, f: oriented, vol: abs(vol), area: area))
            }
            comps.sort { $0.vol > $1.vol }
            guard let outer = comps.first else {
                throw NSError(domain: "ShellLoader", code: 3, userInfo: [NSLocalizedDescriptionKey: "No outer wall in \(suffix)"])
            }
            let innerVol = comps.count > 1 ? comps[1].vol : outer.vol
            // Convert handoff (X, Y, Z) -> BalloonBox (X, Z, -Y) (+Y up) and shift lip bottom to y=0
            let sceneV = outer.v.map { Vec3($0.x, $0.z - cut, -$0.y) }
            // Re-orient in BalloonBox right-handed frame
            let sv = WindingNumberQuery.closedVolume(positions: sceneV, triangles: outer.f)
            let sceneF = sv < 0 ? outer.f.map { Tri($0.x, $0.z, $0.y) } : outer.f
            return (sceneV, sceneF, outer.vol, outer.area, innerVol)
        }

        print("  [\(familyName)] Extracting real D/P/N/MAX walls from handoff ZIP (first-time cache build)...")
        let pWall = try loadOuterWall(pEntrySuffix)
        let dWall = try loadOuterWall(dEntrySuffix)
        let nWall = try loadOuterWall(nEntrySuffix)
        let maxWall = try loadOuterWall(maxEntrySuffix)

        let volsL: [String: Double] = [
            "D": dWall.vol * 1000.0,
            "P": pWall.vol * 1000.0,
            "N": nWall.vol * 1000.0,
            "MAX": maxWall.vol * 1000.0,
        ]
        // Estimate rest wall thickness from P outer vs inner wall volume difference
        let wallDiff = max(pWall.vol - pWall.innerVol, pWall.area * 0.00027)
        let estThickness = min(0.0006, max(0.00024, wallDiff / max(pWall.area, 1e-6)))

        // Manifold edge-collapse coarsening of P outer wall to `targetNodes` (~2,400 Donut / ~3,000 Treble)
        let targetEdge = sqrt(2.0 * pWall.area / (sqrt(3.0) * Double(targetNodes)))
        let coarsened = coarsenManifold(vertices: pWall.verts, triangles: pWall.tris, targetEdge: targetEdge)
        let lipRing = extractLongestBoundaryLoop(triangles: coarsened.triangles)

        // Save cache to disk
        let cached = CachedShell(
            vertices: coarsened.vertices.map { [$0.x, $0.y, $0.z] },
            triangles: coarsened.triangles.map { [$0.x, $0.y, $0.z] },
            lipRing: lipRing,
            endpointVolumesL: volsL,
            restThickness: estThickness
        )
        if let jsonData = try? JSONEncoder().encode(cached) {
            try? jsonData.write(to: cacheFile)
        }

        let lipSet = Set(lipRing)
        let lipPin = (0..<coarsened.vertices.count).map { lipSet.contains(Int32($0)) ? Float(1.0) : Float(0.0) }
        let restTh = [Double](repeating: estThickness, count: coarsened.vertices.count)
        let triMu = Self.computeSmoothModulusField(
            positions: coarsened.vertices, triangles: coarsened.triangles, lipRing: lipRing, baseMu: 3.5e5
        )

        let asset = BalloonShellAssetV2(
            name: familyName,
            restPositions: coarsened.vertices,
            triangles: coarsened.triangles,
            lipRing: lipRing,
            lipPinWeight: lipPin,
            restThickness: restTh,
            triangleShearModulus: triMu,
            gentJm: 110.0,
            gentAlphaTail: 0.90,
            bendingModulus: 2.2e5,
            density: 940.0,
            deflatedPositions: nil,
            deflatedAir: dWall.vol,
            puffedAir: pWall.vol,
            normalAir: nWall.vol * 1.03,
            maxAir: maxWall.vol * 1.07,
            subdivisionLevels: 2,
            applyLoopLimit: true
        )
        return (asset, volsL, RawMesh(vertices: maxWall.verts, triangles: maxWall.tris))
    }

    // MARK: - Fast Link-Condition Manifold Coarsener (Preserves Holes & Boundary Loops!)

    static func coarsenManifold(vertices: [Vec3], triangles: [Tri], targetEdge: Double) -> RawMesh {
        var pos = vertices
        var faces = triangles
        var faceAlive = [Bool](repeating: true, count: faces.count)
        var incident = [[Int32]](repeating: [], count: pos.count)
        for (fi, f) in faces.enumerated() {
            incident[Int(f.x)].append(Int32(fi))
            incident[Int(f.y)].append(Int32(fi))
            incident[Int(f.z)].append(Int32(fi))
        }
        var alive = incident.map { !$0.isEmpty }

        // Detect boundary vertices (open mouth rim)
        var edgeKeys: [UInt64] = []
        edgeKeys.reserveCapacity(faces.count * 3)
        for f in faces {
            for k in 0..<3 {
                let a = UInt64(UInt32(bitPattern: f[k]))
                let b = UInt64(UInt32(bitPattern: f[(k + 1) % 3]))
                edgeKeys.append(a < b ? (a << 32) | b : (b << 32) | a)
            }
        }
        edgeKeys.sort()
        var boundary = [Bool](repeating: false, count: pos.count)
        var ei = 0
        while ei < edgeKeys.count {
            var ej = ei + 1
            while ej < edgeKeys.count && edgeKeys[ej] == edgeKeys[ei] { ej += 1 }
            if ej - ei == 1 {
                boundary[Int(edgeKeys[ei] >> 32)] = true
                boundary[Int(edgeKeys[ei] & 0xFFFF_FFFF)] = true
            }
            ei = ej
        }
        edgeKeys.removeAll()

        @inline(__always)
        func nbrs(_ v: Int) -> [Int32] {
            var res: [Int32] = []
            for fi in incident[v] {
                let f = faces[Int(fi)]
                for k in 0..<3 {
                    let u = f[k]
                    if u != Int32(v) && !res.contains(u) { res.append(u) }
                }
            }
            return res
        }

        func collapse(_ a: Int, _ b: Int, maxLen2: Double) -> Bool {
            var shared: [Int32] = []
            for fi in incident[a] {
                let f = faces[Int(fi)]
                if f.x == Int32(b) || f.y == Int32(b) || f.z == Int32(b) { shared.append(fi) }
            }
            guard shared.count == 1 || shared.count == 2 else { return false }
            if boundary[a] && boundary[b] && shared.count == 2 { return false }
            var keep = a, drop = b
            if boundary[b] && !boundary[a] { keep = b; drop = a }
            let target = boundary[keep] ? pos[keep] : 0.5 * (pos[a] + pos[b])

            // Link condition (strictly preserves genus — NEVER closes Donut ring or Treble eye holes!)
            let nKeep = nbrs(keep), nDrop = nbrs(drop)
            var common = 0
            for u in nKeep { if nDrop.contains(u) { common += 1 } }
            guard common == shared.count else { return false }

            for u in nKeep where Int(u) != drop {
                if simd_distance_squared(target, pos[Int(u)]) > maxLen2 { return false }
            }
            for u in nDrop where Int(u) != keep {
                if simd_distance_squared(target, pos[Int(u)]) > maxLen2 { return false }
            }
            // Prevent normal inversion
            for fi in incident[keep] + incident[drop] where !shared.contains(fi) {
                let f = faces[Int(fi)]
                let p0 = pos[Int(f.x)], p1 = pos[Int(f.y)], p2 = pos[Int(f.z)]
                let nBefore = simd_cross(p1 - p0, p2 - p0)
                let q0 = (Int(f.x) == keep || Int(f.x) == drop) ? target : p0
                let q1 = (Int(f.y) == keep || Int(f.y) == drop) ? target : p1
                let q2 = (Int(f.z) == keep || Int(f.z) == drop) ? target : p2
                let nAfter = simd_cross(q1 - q0, q2 - q0)
                let sc = simd_length(nBefore) * simd_length(nAfter)
                if sc < 1e-28 || simd_dot(nBefore, nAfter) < 0.55 * sc { return false }
            }

            for fi in shared {
                faceAlive[Int(fi)] = false
                let f = faces[Int(fi)]
                incident[Int(f.x)].removeAll { $0 == fi }
                incident[Int(f.y)].removeAll { $0 == fi }
                incident[Int(f.z)].removeAll { $0 == fi }
            }
            for fi in incident[drop] {
                var f = faces[Int(fi)]
                if f.x == Int32(drop) { f.x = Int32(keep) }
                if f.y == Int32(drop) { f.y = Int32(keep) }
                if f.z == Int32(drop) { f.z = Int32(keep) }
                faces[Int(fi)] = f
                incident[keep].append(fi)
            }
            incident[drop].removeAll()
            alive[drop] = false
            pos[keep] = target
            boundary[keep] = boundary[keep] || boundary[drop]
            return true
        }

        var sampleLens: [Double] = []
        for f in faces.prefix(3000) { sampleLens.append(simd_distance(pos[Int(f.x)], pos[Int(f.y)])) }
        sampleLens.sort()
        let medLen = sampleLens.isEmpty ? targetEdge : sampleLens[sampleLens.count / 2]
        var level = max(medLen * 2.0, targetEdge * 0.08)

        func runSweep(_ len: Double) {
            let s2 = (0.8 * len) * (0.8 * len)
            let max2 = (1.35 * len) * (1.35 * len)
            for v in 0..<pos.count where alive[v] {
                for nb in nbrs(v) where alive[v] && alive[Int(nb)] {
                    if simd_distance_squared(pos[v], pos[Int(nb)]) < s2 {
                        _ = collapse(v, Int(nb), maxLen2: max2)
                    }
                }
            }
        }
        while level < targetEdge {
            runSweep(level)
            level *= 1.65
        }
        for _ in 0..<4 { runSweep(targetEdge) }

        // Compact
        var remap = [Int32](repeating: -1, count: pos.count)
        var outV: [Vec3] = []
        var outB: [Bool] = []
        for v in 0..<pos.count where alive[v] && !incident[v].isEmpty {
            remap[v] = Int32(outV.count)
            outV.append(pos[v])
            outB.append(boundary[v])
        }
        var outF: [Tri] = []
        for (fi, f) in faces.enumerated() where faceAlive[fi] {
            outF.append(Tri(remap[Int(f.x)], remap[Int(f.y)], remap[Int(f.z)]))
        }

        // 2 gentle tangential Laplacian smoothing passes on interior vertices for quality triangles
        var adj = [[Int32]](repeating: [], count: outV.count)
        for f in outF {
            for (u, v) in [(f.x, f.y), (f.y, f.z), (f.z, f.x)] {
                if !adj[Int(u)].contains(v) { adj[Int(u)].append(v) }
                if !adj[Int(v)].contains(u) { adj[Int(v)].append(u) }
            }
        }
        for _ in 0..<2 {
            var normals = [Vec3](repeating: .zero, count: outV.count)
            for f in outF {
                let fn = simd_cross(outV[Int(f.y)] - outV[Int(f.x)], outV[Int(f.z)] - outV[Int(f.x)])
                normals[Int(f.x)] += fn; normals[Int(f.y)] += fn; normals[Int(f.z)] += fn
            }
            var nextV = outV
            for i in 0..<outV.count where !outB[i] && !adj[i].isEmpty {
                var mean = Vec3.zero
                for nb in adj[i] { mean += outV[Int(nb)] }
                mean /= Double(adj[i].count)
                let delta = mean - outV[i]
                let nl = simd_length(normals[i])
                if nl > 1e-14 {
                    let n = normals[i] / nl
                    let tang = delta - simd_dot(delta, n) * n
                    nextV[i] = outV[i] + 0.35 * tang
                }
            }
            outV = nextV
        }
        return RawMesh(vertices: outV, triangles: outF)
    }

    static func extractLongestBoundaryLoop(triangles: [Tri]) -> [Int32] {
        var directed = Set<UInt64>()
        for t in triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                directed.insert((UInt64(UInt32(bitPattern: a)) << 32) | UInt64(UInt32(bitPattern: b)))
            }
        }
        var nextOf: [Int32: Int32] = [:]
        for t in triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                let rev = (UInt64(UInt32(bitPattern: b)) << 32) | UInt64(UInt32(bitPattern: a))
                if !directed.contains(rev) {
                    nextOf[a] = b
                }
            }
        }
        var visited = Set<Int32>()
        var bestLoop: [Int32] = []
        for start in nextOf.keys.sorted() where !visited.contains(start) {
            var loop: [Int32] = []
            var cur: Int32? = start
            while let c = cur, !visited.contains(c) {
                visited.insert(c)
                loop.append(c)
                cur = nextOf[c]
            }
            if loop.count > bestLoop.count { bestLoop = loop }
        }
        return bestLoop
    }

    /// Universal differential-geometry modulus field (zero family-specific branches):
    /// 1) Smooth dip-molded neck-to-body taper (C² smoothstep over geodesic distance from lipRing),
    ///    preventing the body from bulging below y=0 and swallowing the neck while keeping the neck 100% free.
    /// 2) Negative Gaussian curvature saddle reinforcement (angle defect 2π - Σθ < 0 on genus >= 1 holes)
    ///    so ring holes and Treble eye-holes stay naturally open under internal gas pressure!
    static func computeSmoothModulusField(
        positions: [Vec3],
        triangles: [Tri],
        lipRing: [Int32],
        baseMu: Double
    ) -> [Double] {
        let nV = positions.count
        // 1. Dijkstra geodesic distance from lipRing
        var adj = [[(Int, Double)]](repeating: [], count: nV)
        var angleSum = [Double](repeating: 0.0, count: nV)
        var vertArea = [Double](repeating: 0.0, count: nV)
        for t in triangles {
            let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
            let a = positions[ia], b = positions[ib], c = positions[ic]
            let ab = b - a, ac = c - a, bc = c - b
            let lab = max(simd_length(ab), 1e-12)
            let lac = max(simd_length(ac), 1e-12)
            let lbc = max(simd_length(bc), 1e-12)
            adj[ia].append((ib, lab)); adj[ib].append((ia, lab))
            adj[ib].append((ic, lbc)); adj[ic].append((ib, lbc))
            adj[ic].append((ia, lac)); adj[ia].append((ic, lac))
            let angA = acos(max(-1.0, min(1.0, simd_dot(ab, ac) / (lab * lac))))
            let angB = acos(max(-1.0, min(1.0, simd_dot(-ab, bc) / (lab * lbc))))
            let angC = max(0.0, Double.pi - angA - angB)
            angleSum[ia] += angA; angleSum[ib] += angB; angleSum[ic] += angC
            let area3 = simd_length(simd_cross(ab, ac)) / 6.0
            vertArea[ia] += area3; vertArea[ib] += area3; vertArea[ic] += area3
        }
        var dist = [Double](repeating: .infinity, count: nV)
        var queue: [Int] = []
        for idx in lipRing {
            let v = Int(idx)
            dist[v] = 0.0
            queue.append(v)
        }
        // Fast Bellman-Ford / SPFA on small mesh (~2k verts, < 1 ms)
        var inQ = [Bool](repeating: false, count: nV)
        for v in queue { inQ[v] = true }
        var head = 0
        while head < queue.count {
            let u = queue[head]; head += 1; inQ[u] = false
            let du = dist[u]
            for (v, w) in adj[u] {
                if du + w < dist[v] {
                    dist[v] = du + w
                    if !inQ[v] { inQ[v] = true; queue.append(v) }
                }
            }
        }

        // 2. Smooth vertex negative-curvature indicator (diffuse 4 passes for smooth field!)
        var negCurv = [Double](repeating: 0.0, count: nV)
        let lipSet = Set(lipRing.map { Int($0) })
        for i in 0..<nV where !lipSet.contains(i) {
            // Discrete Gaussian curvature K_i = (2π - Σθ_i) / A_i; negative on saddle/through-hole!
            let defect = 2.0 * Double.pi - angleSum[i]
            if defect < -0.02 {
                let kNeg = min(1.0, (-defect) / 0.25)
                negCurv[i] = kNeg
            }
        }
        for _ in 0..<6 {
            var next = negCurv
            for i in 0..<nV where !adj[i].isEmpty {
                var sum = negCurv[i]
                for (nb, _) in adj[i] { sum += negCurv[nb] }
                next[i] = sum / Double(adj[i].count + 1)
            }
            negCurv = next
        }

        // 3. Real uniform latex modulus across body & neck (zero artificial neck stiffening cliff!):
        //    Only a tiny 1.15x roll-bead transition in the first 6 mm at the lip, plus smooth
        //    negative-Gaussian-curvature saddle reinforcement for genus >= 1 holes.
        var vertMu = [Double](repeating: baseMu, count: nV)
        for i in 0..<nV {
            let dNorm = min(1.0, max(0.0, dist[i] / 0.008))
            let sLip = 1.0 - dNorm * dNorm * (3.0 - 2.0 * dNorm)
            let lipBoost = 1.0 + 0.15 * sLip
            // Smooth saddle/hole reinforcement (up to 3.2x on strong negative Gaussian curvature inner rings)
            let holeBoost = 1.0 + 2.2 * min(1.0, negCurv[i] * 2.2)
            vertMu[i] = baseMu * lipBoost * holeBoost
        }

        return triangles.map { t in
            (vertMu[Int(t.x)] + vertMu[Int(t.y)] + vertMu[Int(t.z)]) / 3.0
        }
    }
}
