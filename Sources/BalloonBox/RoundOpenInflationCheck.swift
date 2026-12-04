#if BALLOONBOX_OFFSCREEN
import AppKit
import Foundation
import simd

/// `--offscreen-round-open-check`: derives Round v11 OPEN inflation from the handoff, then runs
/// one inflate-and-release cycle (BX-42). Writes a report and side views of the meridians.
enum RoundOpenInflationCheck {
    static func run(source url: URL, output: URL) throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var started = Date()
        let source = try RoundOpenSource.load(from: url)
        let model = try RoundOpenInflation(source: source)
        let derive = Date().timeIntervalSince(started)
        var lines = ["# Round v11 OPEN inflation check", "",
                     "- source fingerprint \(source.fingerprint.prefix(16)); derived in \(String(format: "%.2f", derive)) s",
                     String(format: "- fitted Gent limit %.1f; stiffness along the meridian ×%@ of %.1f N/m",
                            model.fit.limit, model.fit.controls.map { String(format: "%.2f", exp($0)) }.joined(separator: " "),
                            RoundOpenInflation.referenceStiffness),
                     String(format: "- physics before the display correction: Normal within %.1f mm, MAX within %.1f mm of the approved meridians",
                            model.fit.normalError * 1000, model.fit.maxError * 1000),
                     "", "| endpoint | gas (L at 1 atm) | volume (L) | gauge (Pa) | height above mouth (mm) | width (mm) | approved height / width (mm) |",
                     "|---|---|---|---|---|---|---|"]
        var failures: [String] = []
        for endpoint in RoundOpenSource.Endpoint.allCases {
            guard let pose = model.pose(freeAir: model.endpointAir[endpoint]!) else {
                failures.append("no pose at \(endpoint.rawValue)")
                continue
            }
            let shape = source.shapes[endpoint]!
            let approvedWidth = shape.rings.flatMap { $0 }.reduce(0.0) { Swift.max($0, 2 * Swift.max(abs($1.x), abs($1.y))) }
            let extent = model.extent(pose)
            lines.append(String(format: "| %@ | %.3f | %.3f | %.0f | %.1f | %.1f | %.1f / %.1f |", endpoint.rawValue,
                                pose.freeAir * 1000, pose.volume * 1000, pose.pressure, extent.height * 1000,
                                extent.width * 1000, shape.pole.z * 1000, approvedWidth * 1000))
            if abs(extent.height - shape.pole.z) > 0.002 || abs(extent.width - approvedWidth) > 0.003 {
                failures.append("\(endpoint.rawValue) does not reach its approved size")
            }
        }

        // One cycle: pump from D to MAX at 2 L/s, then let go and squeeze the slack balloon empty at 0.2 L/s.
        var pose = model.pose(freeAir: model.endpointAir[.deflated]!)!
        let step = 1.0 / 120
        var time = 0.0, frames = 0
        var samples: [RoundOpenInflation.Pose] = []
        var marks: [String] = []
        started = Date()
        var worstStep = 0.0
        func advance(toward target: Double, rate: Double) -> Bool {
            let begin = Date()
            guard let next = model.advance(pose, toward: target, rate: rate, by: step) else { return false }
            worstStep = Swift.max(worstStep, Date().timeIntervalSince(begin))
            pose = next
            time += step
            frames += 1
            return true
        }
        while pose.freeAir < model.endpointAir[.max]! {
            guard advance(toward: model.endpointAir[.max]!, rate: 2e-3) else { failures.append("inflation stalled"); break }
            if frames % 300 == 0 { samples.append(pose) }
        }
        marks.append(String(format: "MAX after %.1f s of pumping", time))
        let releaseStart = time
        var slackAt: Double?
        while pose.freeAir > model.endpointAir[.deflated]! {
            guard advance(toward: 0, rate: 2e-4) else { failures.append("deflation stalled"); break }
            if slackAt == nil && pose.pressure == 0 { slackAt = time - releaseStart }
            if frames % 60 == 0 { samples.append(pose) }
        }
        marks.append(String(format: "released: slack at P after %.1f s, squeezed to D after %.1f s", slackAt ?? -1, time - releaseStart))
        let elapsed = Date().timeIntervalSince(started)
        lines += ["", "- cycle at 120 steps per second: " + marks.joined(separator: "; "),
                  String(format: "- %d steps, %.2f ms mean, %.2f ms worst (solve only)", frames, elapsed / Double(frames) * 1000, worstStep * 1000)]

        started = Date()
        let mesh = model.mesh(model.pose(freeAir: model.endpointAir[.normal]!)!)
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
        lines.append(String(format: "- Normal mesh: %d vertices, %d triangles, built in %.1f ms; %d unpaired edges; wall material %.2f cm³",
                            mesh.positions.count, mesh.indices.count / 3, meshTime * 1000, open, materialVolume * 1e6))
        if open > 0 { failures.append("the mesh is not closed") }

        try drawSideViews(model: model, source: source, samples: samples, to: output.appending(path: "round-open-meridians.png"))
        lines += ["", failures.isEmpty ? "Result: pass" : "Result: FAIL — " + failures.joined(separator: "; ")]
        try (lines.joined(separator: "\n") + "\n").write(to: output.appending(path: "round-open-check.md"), atomically: true, encoding: .utf8)
        print(lines.joined(separator: "\n"))
        guard failures.isEmpty else { throw PhotoCheckError("Round v11 OPEN inflation check failed") }
    }

    /// Front views (X right, Z up) of the approved endpoints in grey and the cycle's poses in colour.
    private static func drawSideViews(model: RoundOpenInflation, source: RoundOpenSource,
                                      samples: [RoundOpenInflation.Pose], to url: URL) throws {
        let scale = 1400.0, width = 1200, height = 1000
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let origin = CGPoint(x: Double(width) / 2, y: 60)
        func outline(_ points: [SIMD3<Double>]) {
            // The silhouette in the X–Z plane: the widest |x| per ring, mirrored.
            guard let first = points.first else { return }
            context.move(to: CGPoint(x: origin.x + first.x * scale, y: origin.y + first.z * scale))
            for p in points.dropFirst() { context.addLine(to: CGPoint(x: origin.x + p.x * scale, y: origin.y + p.z * scale)) }
            context.strokePath()
        }
        func silhouette(_ mesh: PhotoMesh) -> [SIMD3<Double>] {
            // Mesh positions are in app axes (x, z_up → y); keep points near the X–Z plane on the outer wall.
            var right: [Double: Double] = [:]
            for p in mesh.positions where abs(p.z) < 0.002 {
                let key = (Double(p.y) * 2000).rounded() / 2000
                right[key] = Swift.max(right[key] ?? -.infinity, Double(p.x))
            }
            let side = right.sorted { $0.key < $1.key }.map { SIMD3($0.value, 0, $0.key) }
            return side + side.reversed().map { SIMD3(-$0.x, 0, $0.z) }
        }
        context.setLineWidth(3)
        context.setStrokeColor(CGColor(gray: 0.75, alpha: 1))
        for endpoint in RoundOpenSource.Endpoint.allCases {
            let shape = source.shapes[endpoint]!
            let right = shape.rings.map { ring in ring.max { $0.x < $1.x }! } + [shape.pole]
            outline(right + right.reversed().map { SIMD3(-$0.x, $0.y, $0.z) })
        }
        context.setLineWidth(1)
        for (i, pose) in samples.enumerated() {
            let hue = Double(i) / Double(Swift.max(samples.count - 1, 1)) * 0.75
            let color = NSColor(hue: hue, saturation: 0.9, brightness: 0.8, alpha: 0.8).cgColor
            context.setStrokeColor(color)
            outline(silhouette(model.mesh(pose)))
        }
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try data.write(to: url)
    }
}
#endif
