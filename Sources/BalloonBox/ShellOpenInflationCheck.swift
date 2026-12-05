#if BALLOONBOX_OFFSCREEN
import AppKit
import Foundation
import simd

/// `--offscreen-shell-open-check`: loads a Donut or Treble OPEN inflatable balloon (BX-43) as the app does, checks
/// its cache, fit, endpoints, the seam at Normal and one inflate-and-release cycle, then runs Round's scene part on it.
@MainActor
enum ShellOpenInflationCheck {
    static func run(source url: URL, output: URL) async throws {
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
        lines += try await RoundOpenInflationCheck.checkScene(source: url, output: output, failures: &failures)
        lines += ["", failures.isEmpty ? "Result: pass" : "Result: FAIL — " + failures.joined(separator: "; ")]
        try (lines.joined(separator: "\n") + "\n").write(to: output.appending(path: "shell-open-check.md"), atomically: true, encoding: .utf8)
        print(lines.joined(separator: "\n"))
        guard failures.isEmpty else { throw PhotoCheckError("\(family) OPEN inflation check failed") }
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
