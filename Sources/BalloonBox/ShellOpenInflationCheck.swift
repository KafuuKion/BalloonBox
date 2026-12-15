#if BALLOONBOX_OFFSCREEN
import AppKit
import Foundation
import simd

/// `--offscreen-shell-open-check`: loads a Donut or Treble OPEN inflatable balloon (BX-43) as the app does, checks
/// its cache, fit, endpoints, the seam at Normal and one inflate-and-release cycle, then runs Round's scene part on it.
@MainActor
enum ShellOpenInflationCheck {
    static func run(source url: URL, output: URL, meshProp: URL? = nil) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var failures: [String] = []

        // Load twice: the first derives (or reads the cache), the second must read the cache.
        var started = Date()
        let balloon = try await OpenBalloon.load(from: url)
        let firstLoad = Date().timeIntervalSince(started)
        started = Date()
        _ = try await OpenBalloon.load(from: url)
        let secondLoad = Date().timeIntervalSince(started)
        if secondLoad > 10 { failures.append(String(format: "the second load took %.1f s", secondLoad)) }
        guard case .shell(let model) = balloon.model else { throw PhotoCheckError("the handoff did not load as a 3D membrane balloon") }
        let source = try ShellOpenSource.load(from: url)

        // In-process cache round trip.
        let snapshot = model.snapshot
        let data = ShellOpenCache.encode(snapshot, fingerprint: source.fingerprint)
        var roundTrip = "failed"
        if let decoded = try? ShellOpenCache.decode(data, fingerprint: source.fingerprint), decoded == snapshot,
           let rebuilt = ShellOpenInflation(snapshot: decoded),
           let a = model.pose(freeAir: model.endpointAir[.normal]!), let b = rebuilt.pose(freeAir: rebuilt.endpointAir[.normal]!),
           model.mesh(a).positions == rebuilt.mesh(b).positions {
            roundTrip = "snapshot and Normal mesh identical"
        } else {
            failures.append("the cache round trip changed the model")
        }

        let mm = { (values: [Double]) -> String in
            guard !values.isEmpty else { return "none" }
            return String(format: "%.2f / %.2f / %.2f", values[values.count / 2] * 1000,
                          values[Int(0.9 * Double(values.count - 1))] * 1000, values.last! * 1000)
        }
        let family = model.family == .treble ? "Treble" : "Donut"
        var lines = ["# \(family) OPEN inflation check", "",
                     "- source fingerprint \(source.fingerprint.prefix(16)); first load \(String(format: "%.1f", firstLoad)) s, second load \(String(format: "%.2f", secondLoad)) s",
                     "- cache round trip (\(data.count) bytes): \(roundTrip)",
                     String(format: "- fit: Gent limit %.1f after %d iterations", model.fit.limit, model.fit.iterations),
                     "- fitted node distance median / 90th / max (mm): Normal " + mm(model.fit.normalDistances) + "; MAX " + mm(model.fit.maxDistances),
                     "", "| endpoint | gas (L at 1 atm) | volume (L) | gauge (Pa) | collapse | extent ±X ±Y × height (mm) | approved outer wall (mm) |",
                     "|---|---|---|---|---|---|---|"]

        // Endpoints against the approved outer walls above the cut.
        for endpoint in RoundOpenSource.Endpoint.allCases {
            let name = ShellOpenSource.stateName(endpoint)
            guard let pose = model.pose(freeAir: model.endpointAir[endpoint]!) else {
                failures.append("no pose at \(name)")
                continue
            }
            let wall = ShellWalls.walls(of: source.shapes[endpoint]!, above: ShellOpenInflation.cut)[0].vertices
            let approved = wall.reduce(SIMD3<Double>.zero) { simd_max($0, SIMD3(abs($1.x), abs($1.y), $1.z)) }
            let e = model.extent(pose)
            let difference = simd_abs(SIMD3(e.halfX, e.halfY, e.height) - approved).max()
            lines.append(String(format: "| %@ | %.3f | %.3f | %.0f | %.3f | ±%.1f ±%.1f × %.1f | ±%.1f ±%.1f × %.1f (off %.1f) |", name,
                                pose.freeAir * 1000, pose.volume * 1000, pose.pressure, pose.collapse,
                                e.halfX * 1000, e.halfY * 1000, e.height * 1000,
                                approved.x * 1000, approved.y * 1000, approved.z * 1000, difference * 1000))
            if endpoint != .deflated && difference > 0.003 { failures.append("\(name) is off its approved extent by \(String(format: "%.1f", difference * 1000)) mm") }
        }

        // Normal from just below and at its gas: the two segments' corrections must meet there.
        let normalAir = model.endpointAir[.normal]!
        if let below = model.pose(freeAir: normalAir * (1 - 1e-7)), let at = model.pose(freeAir: normalAir) {
            let a = model.mesh(below).positions, b = model.mesh(at).positions
            let seam = zip(a, b).map { Double(simd_distance($0, $1)) }.max() ?? .infinity
            lines += ["", String(format: "- seam at Normal: drawn surface just below and at its gas %.3f mm apart at most", seam * 1000)]
            if seam > 0.002 { failures.append(String(format: "the drawn surface jumps %.1f mm at Normal", seam * 1000)) }
        }

        // One cycle: pump from D to MAX at 2 L/s, then let go and squeeze the slack balloon empty at 0.2 L/s.
        let deflatedAir = model.endpointAir[.deflated]!, maxAir = model.endpointAir[.max]!
        var pose = model.pose(freeAir: deflatedAir)!
        let step = 1.0 / 120
        var time = 0.0, frames = 0, worstStep = 0.0
        var pumped: [ShellOpenInflation.Pose] = [], released: [ShellOpenInflation.Pose] = []
        func advance(toward target: Double, rate: Double) -> Bool {
            let begin = Date()
            guard let next = model.advance(pose, toward: target, rate: rate, by: step) else { return false }
            worstStep = Swift.max(worstStep, Date().timeIntervalSince(begin))
            pose = next
            time += step
            frames += 1
            return true
        }
        started = Date()
        while pose.freeAir < maxAir {
            guard advance(toward: maxAir, rate: 2e-3) else { failures.append("inflation stalled"); break }
            pumped.append(pose)
        }
        let pumpTime = time
        var slackAt: Double?
        while pose.freeAir > deflatedAir {
            guard advance(toward: 0, rate: 2e-4) else { failures.append("deflation stalled"); break }
            if slackAt == nil && pose.pressure == 0 { slackAt = time - pumpTime }
            released.append(pose)
        }
        let elapsed = Date().timeIntervalSince(started)
        lines += ["", String(format: "- cycle at 120 steps per second: MAX after %.2f s of pumping; released: slack after %.2f s, squeezed to D after %.2f s",
                             pumpTime, slackAt ?? -1, time - pumpTime),
                  String(format: "- %d steps, %.3f ms mean, %.3f ms worst (solve only)", frames, elapsed / Double(Swift.max(frames, 1)) * 1000, worstStep * 1000)]
        // Six poses spread evenly over each half of the cycle.
        func spread(_ poses: [ShellOpenInflation.Pose]) -> [ShellOpenInflation.Pose] {
            poses.isEmpty ? [] : (0..<6).map { poses[($0 + 1) * (poses.count - 1) / 6] }
        }
        let kept = spread(pumped) + spread(released)

        // Meshes: every endpoint and kept pose finite; Normal closed, with its counts and build time.
        var nonFinite = 0
        var poses = RoundOpenSource.Endpoint.allCases.compactMap { model.pose(freeAir: model.endpointAir[$0]!) }
        poses += kept
        for p in poses where !model.mesh(p).positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) { nonFinite += 1 }
        if nonFinite > 0 { failures.append("\(nonFinite) meshes have non-finite positions") }

        let normalPose = model.pose(freeAir: model.endpointAir[.normal]!)!
        started = Date()
        let mesh = model.mesh(normalPose)
        let meshTime = Date().timeIntervalSince(started)
        var directed: [UInt64: Int] = [:]
        var materialVolume = 0.0
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            for k in 0..<3 {
                directed[UInt64(mesh.indices[t + k]) << 32 | UInt64(mesh.indices[t + (k + 1) % 3]), default: 0] += 1
            }
            let a = SIMD3<Double>(mesh.positions[Int(mesh.indices[t])])
            let b = SIMD3<Double>(mesh.positions[Int(mesh.indices[t + 1])])
            let c = SIMD3<Double>(mesh.positions[Int(mesh.indices[t + 2])])
            materialVolume += simd_dot(a, simd_cross(b, c)) / 6
        }
        let open = directed.filter { key, count in count != 1 || directed[(key & 0xFFFF_FFFF) << 32 | key >> 32] != 1 }.count
        // Of those, edges no face runs back along (holes) and edges more than one face runs along (overlaps).
        let holes = directed.keys.filter { directed[($0 & 0xFFFF_FFFF) << 32 | $0 >> 32] == nil }.count
        let repeated = directed.values.filter { $0 > 1 }.count
        lines += [String(format: "- meshes at the 4 endpoints and %d cycle poses: %d with non-finite positions", kept.count, nonFinite),
                  String(format: "- Normal mesh: %d vertices, %d triangles, built in %.1f ms; %d unpaired edges (%d with no reverse, %d repeated); wall material %.2f cm³",
                         mesh.positions.count, mesh.indices.count / 3, meshTime * 1000, open, holes, repeated, materialVolume * 1e6)]
        if open > 0 { failures.append("the mesh is not closed") }
        // The undented drawn surface at a new gas, which every dent at that gas starts from (BB-D37), halfway from
        // Normal to MAX, where Treble's eye is smoothed.
        if let midway = model.pose(freeAir: normalAir + 0.5 * (maxAir - normalAir)) {
            let times = (0..<15).map { _ in
                let begin = Date()
                _ = model.taut(midway)
                return Date().timeIntervalSince(begin)
            }.sorted()
            lines.append(String(format: "- undented drawn surface and wall thickness halfway from Normal to MAX: %.2f ms median of 15", times[7] * 1000))
        }

        try drawFrontView(model: model, source: source, poses: kept, to: output.appending(path: "shell-open-poses.png"))
        lines.append("- front view of the cycle poses over the approved outer walls (grey): shell-open-poses.png")
        // The neck close up (BX-44): gases spread by size from P to MAX.
        let (lowest, highest) = (cbrt(model.endpointAir[.puffed]!), cbrt(model.endpointAir[.max]!))
        let neckPoses = (0...16).compactMap { k in model.pose(freeAir: pow(lowest + (highest - lowest) * Double(k) / 16, 3)) }
        try drawNeckView(model: model, source: source, poses: neckPoses, to: output.appending(path: "shell-open-neck.png"))
        lines.append("- the lowest 160 mm as a slice through the mouth's axis, 17 gases from P to MAX: shell-open-neck.png")
        lines += try drawCloseUps(model: model, source: source, output: output)
        lines += try drawDeflated(model: model, source: source, output: output)
        lines += try await RoundOpenInflationCheck.checkScene(source: url, output: output, meshProp: meshProp, failures: &failures)
        lines += ["", failures.isEmpty ? "Result: pass" : "Result: FAIL — " + failures.joined(separator: "; ")]
        try (lines.joined(separator: "\n") + "\n").write(to: output.appending(path: "shell-open-check.md"), atomically: true, encoding: .utf8)
        print(lines.joined(separator: "\n"))
        guard failures.isEmpty else { throw PhotoCheckError("\(family) OPEN inflation check failed") }
    }

    /// Close-ups of the top third (Treble's curl and eye) seen along the handoff's Y, at D, P, between P and Normal,
    /// Normal, between Normal and MAX and MAX: the drawn mesh (top row) over the approved outer wall at the endpoints
    /// (bottom row), both shaded by their smooth vertex normals, red where the surface faces the camera and blue where
    /// it faces away, so a covered hole, a crease or a seam in the normals shows.
    private static func drawCloseUps(model: ShellOpenInflation, source: ShellOpenSource, output: URL) throws -> [String] {
        let air = model.endpointAir
        let puffedToNormal = 0.5 * (air[.puffed]! + air[.normal]!)
        var shots: [(String, Double, RoundOpenSource.Endpoint?)] = [
            ("D", air[.deflated]!, .deflated), ("P", air[.puffed]!, .puffed),
            ("P–N", puffedToNormal, nil), ("Normal", air[.normal]!, .normal)]
        for fraction in [0.25, 0.5, 0.75] {
            let intermediateAir = air[.normal]! + fraction * (air[.max]! - air[.normal]!)
            shots.append(("N–MAX", intermediateAir, nil))
        }
        shots.append(("MAX", air[.max]!, .max))
        let tile = 400
        guard let context = CGContext(data: nil, width: tile * shots.count, height: 2 * tile, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let eyes = CGContext(data: nil, width: tile * shots.count, height: 2 * tile, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        for c in [context, eyes] {
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: tile * shots.count, height: 2 * tile))
        }
        // The outer wall's triangles come first in the mesh, over its first vertices.
        let stencil = SubdivisionStencil(nodeCount: model.shell.rest.count, triangles: model.shell.triangles, boundary: model.shell.fixed,
                                         levels: ShellOpenInflation.subdivisionLevels)
        let pleats = ShellOpenDisplay.Pleats(stencil.triangles)
        var notes: [String] = [], folds: [String] = []
        var eye: SIMD2<Double>?
        for (column, shot) in shots.enumerated() {
            guard let pose = model.pose(freeAir: shot.1) else { continue }
            let mesh = model.mesh(pose)
            // App axes (Y up); the handoff's Y is the app's −Z, so the camera sits on the app's +Z looking down −Z.
            let points = mesh.positions.map { SIMD3<Double>($0) }
            let frame = closeUpFrame(points)
            let triangles = stride(from: 0, to: mesh.indices.count, by: 3).map {
                SIMD3(Int32(mesh.indices[$0]), Int32(mesh.indices[$0 + 1]), Int32(mesh.indices[$0 + 2]))
            }
            let normals = (mesh.normals ?? []).map { SIMD3<Double>($0) }
            let drawn = rasterise(points, triangles, normals: normals, frame: frame, size: tile)
            context.draw(drawn, in: CGRect(x: column * tile, y: tile, width: tile, height: tile))
            // The eye up close, lit from the upper left so a crease shows: framed on the hole seen through the curl.
            eye = holeCentre(points, triangles, frame: frame) ?? eye
            let eyeFrame = (centre: eye ?? frame.centre, half: 0.3 * frame.half)
            eyes.draw(rasterise(points, triangles, normals: normals, frame: eyeFrame, size: tile, oblique: true),
                      in: CGRect(x: column * tile, y: tile, width: tile, height: tile))
            let outer = Array(points.prefix(stencil.vertexCount))
            var fold = String(format: "%@ %d apart, %d bent past 30°", shot.0, pleats.count(outer), pleats.bent(outer, cosine: cos(.pi / 6)))
            if let endpoint = shot.2 {
                let wall = ShellWalls.walls(of: source.shapes[endpoint]!, above: ShellOpenInflation.cut)[0]
                let app = wall.vertices.map { SIMD3($0.x, $0.z, -$0.y) }
                var faces = wall.triangles
                if wall.flipped { faces = faces.map { SIMD3($0.x, $0.z, $0.y) } }
                let normals = ShellOpenFit.vertexNormals(app, faces)
                let approvedFrame = closeUpFrame(app)
                let approved = rasterise(app, faces, normals: normals, frame: approvedFrame, size: tile)
                context.draw(approved, in: CGRect(x: column * tile, y: 0, width: tile, height: tile))
                let approvedEye = holeCentre(app, faces, frame: approvedFrame) ?? approvedFrame.centre
                eyes.draw(rasterise(app, faces, normals: normals, frame: (approvedEye, 0.3 * approvedFrame.half), size: tile, oblique: true),
                          in: CGRect(x: column * tile, y: 0, width: tile, height: tile))
                // How far the drawn outer wall lies from the approved one, back in the handoff's axes.
                let tree = TriangleTree(vertices: wall.vertices, triangles: wall.triangles)
                let away = outer.indices.filter { !stencil.boundary[$0] }
                    .map { tree.closest(to: SIMD3(outer[$0].x, -outer[$0].z, outer[$0].y)).distanceSquared.squareRoot() }.sorted()
                if !away.isEmpty {
                    fold += String(format: " (approved wall %d, %d on its own mesh); off it median %.3f, 99%% %.3f, worst %.3f mm",
                                   ShellOpenDisplay.Pleats(faces).count(app), ShellOpenDisplay.Pleats(faces).bent(app, cosine: cos(.pi / 6)),
                                   away[away.count / 2] * 1000, away[away.count * 99 / 100] * 1000, away.last! * 1000)
                }
            }
            folds.append(fold)
            notes.append(String(format: "%@ %.2f L", shot.0, shot.1 * 1000))
        }
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              let eyeImage = eyes.makeImage(),
              let eyeData = NSBitmapImageRep(cgImage: eyeImage).representation(using: .png, properties: [:]) else { return [] }
        try data.write(to: output.appending(path: "shell-open-curl.png"))
        try eyeData.write(to: output.appending(path: "shell-open-eye.png"))
        // Holes through the membrane and through P's approved outer wall, both open at the cut: (2 − χ − loops) / 2.
        func genus(_ triangles: [SIMD3<Int32>]) -> Int {
            var edges = Set<UInt64>(), vertices = Set<Int32>()
            for t in triangles {
                for k in 0..<3 {
                    let (a, b) = (UInt64(UInt32(Swift.min(t[k], t[(k + 1) % 3]))), UInt64(UInt32(Swift.max(t[k], t[(k + 1) % 3]))))
                    edges.insert(a << 32 | b)
                    vertices.insert(t[k])
                }
            }
            let loops = ShellOpenDisplay.loops(Array(repeating: .zero, count: Int(vertices.max() ?? 0) + 1), triangles).count
            return (2 - (vertices.count - edges.count + triangles.count) - loops) / 2
        }
        let puffedWall = ShellWalls.walls(of: source.shapes[.puffed]!, above: ShellOpenInflation.cut)[0]
        // The drawn membrane is the proxy subdivided, which keeps its holes.
        notes = [String(format: "- holes through the surface (genus): membrane %d, P's approved outer wall %d",
                        genus(model.shell.triangles), genus(puffedWall.triangles))]
            + notes
        return [notes[0], "- close-ups of the top third along the handoff's Y, drawn over approved (" + notes.dropFirst().joined(separator: ", ") +
                "): shell-open-curl.png; the eye a further 3.3 times closer, lit from the upper left: shell-open-eye.png",
                "- drawn outer wall, neighbouring triangle pairs facing apart and bent past 30°: " + folds.joined(separator: "; ")]
    }

    /// Where a hole through the mesh shows in `frame`: the middle of the largest patch of background enclosed by the
    /// drawn mesh (not reached from the frame's edge), in the frame's plane; nil when nothing is enclosed.
    private static func holeCentre(_ x: [SIMD3<Double>], _ triangles: [SIMD3<Int32>], frame: (centre: SIMD2<Double>, half: Double)) -> SIMD2<Double>? {
        let size = 256
        var covered = [Bool](repeating: false, count: size * size)
        let s = Double(size) / (2 * frame.half)
        for t in triangles {
            let p = [x[Int(t.x)], x[Int(t.y)], x[Int(t.z)]].map { SIMD2(($0.x - frame.centre.x) * s + Double(size) / 2, (frame.centre.y - $0.y) * s + Double(size) / 2) }
            let area = (p[1].x - p[0].x) * (p[2].y - p[0].y) - (p[1].y - p[0].y) * (p[2].x - p[0].x)
            guard abs(area) > 1e-12 else { continue }
            let x0 = Swift.max(0, Int(Swift.min(p[0].x, p[1].x, p[2].x).rounded(.down))), x1 = Swift.min(size - 1, Int(Swift.max(p[0].x, p[1].x, p[2].x).rounded(.up)))
            let y0 = Swift.max(0, Int(Swift.min(p[0].y, p[1].y, p[2].y).rounded(.down))), y1 = Swift.min(size - 1, Int(Swift.max(p[0].y, p[1].y, p[2].y).rounded(.up)))
            guard x0 <= x1, y0 <= y1 else { continue }
            for py in y0...y1 {
                for px in x0...x1 {
                    let q = SIMD2(Double(px) + 0.5, Double(py) + 0.5)
                    let wa = ((p[1].x - q.x) * (p[2].y - q.y) - (p[1].y - q.y) * (p[2].x - q.x)) / area
                    let wb = ((p[2].x - q.x) * (p[0].y - q.y) - (p[2].y - q.y) * (p[0].x - q.x)) / area
                    if wa >= 0, wb >= 0, 1 - wa - wb >= 0 { covered[py * size + px] = true }
                }
            }
        }
        // Background patches, each flooded from its first pixel; those touching the edge are outside.
        var patch = [Int](repeating: -1, count: size * size)
        var best: (count: Int, sum: SIMD2<Double>) = (0, .zero)
        for start in 0..<(size * size) where !covered[start] && patch[start] < 0 {
            var stack = [start], count = 0, sum = SIMD2<Double>.zero, edge = false
            patch[start] = start
            while let k = stack.popLast() {
                let (px, py) = (k % size, k / size)
                count += 1
                sum += SIMD2(Double(px) + 0.5, Double(py) + 0.5)
                if px == 0 || py == 0 || px == size - 1 || py == size - 1 { edge = true }
                for (nx, ny) in [(px - 1, py), (px + 1, py), (px, py - 1), (px, py + 1)] where nx >= 0 && ny >= 0 && nx < size && ny < size {
                    let j = ny * size + nx
                    if !covered[j] && patch[j] < 0 { patch[j] = start; stack.append(j) }
                }
            }
            if !edge && count > best.count { best = (count, sum) }
        }
        guard best.count > 0 else { return nil }
        let middle = best.sum / Double(best.count)
        return SIMD2(frame.centre.x + (middle.x - Double(size) / 2) / s, frame.centre.y - (middle.y - Double(size) / 2) / s)
    }

    /// D as drawn against the approved D (BB-D44): vertices and triangle middles more than 0.4 mm off its outer wall,
    /// neighbouring triangles facing apart, and the whole D and its lower-left waist (Treble's slot under the middle
    /// lobe) seen along the handoff's Y, drawn (top) over approved (bottom).
    private static func drawDeflated(model: ShellOpenInflation, source: ShellOpenSource, output: URL) throws -> [String] {
        guard let pose = model.pose(freeAir: model.endpointAir[.deflated]!) else { return [] }
        let wall = ShellWalls.walls(of: source.shapes[.deflated]!, above: ShellOpenInflation.cut)[0]
        let surface = TriangleTree(vertices: wall.vertices, triangles: wall.triangles)
        let stencil = SubdivisionStencil(nodeCount: model.shell.rest.count, triangles: model.shell.triangles, boundary: model.shell.fixed,
                                         levels: ShellOpenInflation.subdivisionLevels)
        // The mesh's outer wall comes first, in app axes; back to the handoff's.
        let x = model.mesh(pose).positions.prefix(stencil.vertexCount).map { SIMD3<Double>(Double($0.x), -Double($0.z), Double($0.y)) }
        let limit = 0.4e-3 * 0.4e-3
        let off = x.indices.filter { !stencil.boundary[$0] && surface.closest(to: x[$0]).distanceSquared > limit }
        let middles = stencil.triangles.filter { surface.closest(to: (x[Int($0.x)] + x[Int($0.y)] + x[Int($0.z)]) / 3).distanceSquared > limit }
        let worst = x.indices.filter { !stencil.boundary[$0] }.map { surface.closest(to: x[$0]).distanceSquared }.max() ?? 0
        let apart = ShellOpenDisplay.Pleats(stencil.triangles).count(x), approvedApart = ShellOpenDisplay.Pleats(wall.triangles).count(wall.vertices)
        let tile = 500
        guard let context = CGContext(data: nil, width: 3 * tile, height: 2 * tile, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 3 * tile, height: 2 * tile))
        let app = { (p: [SIMD3<Double>]) in p.map { SIMD3($0.x, $0.z, -$0.y) } }
        let approved = app(wall.vertices)
        let low = approved.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
        let high = approved.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
        let size = high - low
        let whole = (centre: SIMD2((low.x + high.x) / 2, (low.y + high.y) / 2), half: 0.55 * Swift.max(size.x, size.y))
        let waist = (centre: SIMD2(low.x + 0.39 * size.x, low.y + 0.51 * size.y), half: 0.15 * size.y)
        // The upper right waist, under the curl.
        let upperWaist = (centre: SIMD2(low.x + 0.86 * size.x, low.y + 0.74 * size.y), half: 0.1 * size.y)
        for (row, (points, faces)) in [(app(x), stencil.triangles), (approved, wall.triangles)].enumerated() {
            let normals = ShellOpenFit.vertexNormals(points, faces)
            for (column, frame) in [whole, waist, upperWaist].enumerated() {
                context.draw(rasterise(points, faces, normals: normals, frame: frame, size: tile, oblique: column > 0),
                             in: CGRect(x: column * tile, y: (1 - row) * tile, width: tile, height: tile))
            }
        }
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return [] }
        try data.write(to: output.appending(path: "shell-open-deflated.png"))
        return [String(format: "- D drawn on the approved outer wall: %d vertices and %d triangle middles more than 0.4 mm off (worst vertex %.2f mm); %d neighbouring triangle pairs facing apart (the approved wall %d on its own mesh); whole, lower-left waist and upper-right waist (the last two lit from the upper left) over approved: shell-open-deflated.png",
                       off.count, middles.count, worst.squareRoot() * 1000, apart, approvedApart)]
    }

    /// The square framing the top third of a mesh in app axes, seen along −Z: centre and half-width.
    private static func closeUpFrame(_ points: [SIMD3<Double>]) -> (centre: SIMD2<Double>, half: Double) {
        let low = points.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
        let high = points.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
        let top = high.y - 0.36 * (high.y - low.y)
        let upper = points.filter { $0.y >= top }
        let ux = upper.reduce((Double.infinity, -Double.infinity)) { (Swift.min($0.0, $1.x), Swift.max($0.1, $1.x)) }
        let half = 0.55 * Swift.max(ux.1 - ux.0, high.y - top)
        return (SIMD2((ux.0 + ux.1) / 2, (top + high.y) / 2), half)
    }

    /// A z-buffered view along −Z with the vertex normals interpolated: red facing the camera, blue facing away; lit
    /// from the camera, or with `oblique` from the upper left, which shows shallow creases.
    private static func rasterise(_ x: [SIMD3<Double>], _ triangles: [SIMD3<Int32>], normals: [SIMD3<Double>],
                                  frame: (centre: SIMD2<Double>, half: Double), size: Int, oblique: Bool = false) -> CGImage {
        let lamp = simd_normalize(SIMD3<Double>(-0.55, 0.6, 0.58))
        var depth = [Double](repeating: -.infinity, count: size * size)
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        let s = Double(size) / (2 * frame.half)
        func screen(_ p: SIMD3<Double>) -> SIMD3<Double> {
            SIMD3((p.x - frame.centre.x) * s + Double(size) / 2, (frame.centre.y - p.y) * s + Double(size) / 2, p.z)
        }
        for t in triangles {
            let (a, b, c) = (screen(x[Int(t.x)]), screen(x[Int(t.y)]), screen(x[Int(t.z)]))
            let x0 = Swift.max(0, Int(Swift.min(a.x, b.x, c.x).rounded(.down))), x1 = Swift.min(size - 1, Int(Swift.max(a.x, b.x, c.x).rounded(.up)))
            let y0 = Swift.max(0, Int(Swift.min(a.y, b.y, c.y).rounded(.down))), y1 = Swift.min(size - 1, Int(Swift.max(a.y, b.y, c.y).rounded(.up)))
            guard x0 <= x1, y0 <= y1 else { continue }
            let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            guard abs(area) > 1e-12 else { continue }
            for py in y0...y1 {
                for px in x0...x1 {
                    let (qx, qy) = (Double(px) + 0.5, Double(py) + 0.5)
                    let wa = ((b.x - qx) * (c.y - qy) - (b.y - qy) * (c.x - qx)) / area
                    let wb = ((c.x - qx) * (a.y - qy) - (c.y - qy) * (a.x - qx)) / area
                    let wc = 1 - wa - wb
                    guard wa >= 0, wb >= 0, wc >= 0 else { continue }
                    let z = wa * a.z + wb * b.z + wc * c.z
                    let k = py * size + px
                    guard z > depth[k] else { continue }
                    depth[k] = z
                    let n = simd_normalize(wa * normals[Int(t.x)] + wb * normals[Int(t.y)] + wc * normals[Int(t.z)])
                    let light = oblique ? 0.15 + 0.85 * Swift.max(0, simd_dot(n.z >= 0 ? n : -n, lamp)) : 0.25 + 0.75 * abs(n.z)
                    let colour: SIMD3<Double> = n.z >= 0 ? SIMD3(0.9, 0.35, 0.35) : SIMD3(0.2, 0.5, 0.9)
                    for channel in 0..<3 { pixels[4 * k + channel] = UInt8(Swift.min(255, colour[channel] * light * 255)) }
                }
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * size,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Front view (X right, height up) of the approved outer walls in grey and the cycle's poses in colour:
    /// each outline is the widest |x| per 2 mm of height, mirrored.
    /// The X–height slice (depth within 1.5 mm) of the lowest 160 mm, both sides as they are, over the approved walls.
    private static func drawNeckView(model: ShellOpenInflation, source: ShellOpenSource, poses: [ShellOpenInflation.Pose],
                                     to url: URL) throws {
        // Points as (x, height, depth); per side the outermost point in each 0.2 mm of height.
        func slice(_ points: [SIMD3<Double>]) -> [[SIMD2<Double>]] {
            var right: [Double: Double] = [:], left: [Double: Double] = [:]
            for p in points where abs(p.z) < 0.0015 {
                let key = (p.y / 0.0002).rounded() * 0.0002
                if p.x >= 0 { right[key] = Swift.max(right[key] ?? 0, p.x) } else { left[key] = Swift.min(left[key] ?? 0, p.x) }
            }
            return [right, left].map { side in side.sorted { $0.key < $1.key }.map { SIMD2($0.value, $0.key) } }
        }
        let approved = RoundOpenSource.Endpoint.allCases.map { endpoint in
            slice(ShellWalls.walls(of: source.shapes[endpoint]!, above: ShellOpenInflation.cut)[0].vertices.map { SIMD3($0.x, $0.z, $0.y) })
        }
        let cycle = poses.map { slice(model.mesh($0).positions.map { SIMD3<Double>($0) }) }
        let bottom = cycle.joined().joined().map(\.y).min() ?? 0
        let width = 1200, height = 1000, scale = 5600.0
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func outline(_ points: [SIMD2<Double>]) {
            guard let first = points.first else { return }
            context.move(to: CGPoint(x: Double(width) / 2 + first.x * scale, y: 40 + (first.y - bottom) * scale))
            for p in points.dropFirst() {
                context.addLine(to: CGPoint(x: Double(width) / 2 + p.x * scale, y: 40 + (p.y - bottom) * scale))
            }
            context.strokePath()
        }
        context.setLineWidth(3)
        context.setStrokeColor(CGColor(gray: 0.75, alpha: 1))
        approved.joined().forEach(outline)
        context.setLineWidth(1)
        for (i, sides) in cycle.enumerated() {
            let hue = Double(i) / Double(Swift.max(cycle.count - 1, 1)) * 0.75
            context.setStrokeColor(NSColor(hue: hue, saturation: 0.9, brightness: 0.8, alpha: 0.8).cgColor)
            sides.forEach(outline)
        }
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try data.write(to: url)
    }

    private static func drawFrontView(model: ShellOpenInflation, source: ShellOpenSource,
                                      poses: [ShellOpenInflation.Pose], to url: URL) throws {
        // Points as (x, height, depth).
        func silhouette(_ points: [SIMD3<Double>]) -> [SIMD2<Double>] {
            var right: [Double: Double] = [:]
            for p in points {
                let key = (p.y * 500).rounded() / 500
                right[key] = Swift.max(right[key] ?? 0, abs(p.x))
            }
            let side = right.sorted { $0.key < $1.key }.map { SIMD2($0.value, $0.key) }
            return side + side.reversed().map { SIMD2(-$0.x, $0.y) }
        }
        let approved = RoundOpenSource.Endpoint.allCases.map { endpoint in
            silhouette(ShellWalls.walls(of: source.shapes[endpoint]!, above: ShellOpenInflation.cut)[0].vertices.map { SIMD3($0.x, $0.z, $0.y) })
        }
        let cycle = poses.map { silhouette(model.mesh($0).positions.map { SIMD3<Double>($0) }) }
        let all = (approved + cycle).joined()
        let reach = Swift.max(all.map { abs($0.x) }.max() ?? 0.1, (all.map(\.y).max() ?? 0.1) / 2)
        let width = 1200, height = 1000
        let scale = 0.9 * Double(height) / (2 * reach)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func outline(_ points: [SIMD2<Double>]) {
            guard let first = points.first else { return }
            context.move(to: CGPoint(x: Double(width) / 2 + first.x * scale, y: 50 + first.y * scale))
            for p in points.dropFirst() { context.addLine(to: CGPoint(x: Double(width) / 2 + p.x * scale, y: 50 + p.y * scale)) }
            context.strokePath()
        }
        context.setLineWidth(3)
        context.setStrokeColor(CGColor(gray: 0.75, alpha: 1))
        approved.forEach(outline)
        context.setLineWidth(1)
        for (i, points) in cycle.enumerated() {
            let hue = Double(i) / Double(Swift.max(cycle.count - 1, 1)) * 0.75
            context.setStrokeColor(NSColor(hue: hue, saturation: 0.9, brightness: 0.8, alpha: 0.8).cgColor)
            outline(points)
        }
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try data.write(to: url)
    }
}
#endif
