#if BALLOONBOX_OFFSCREEN
import AppKit
import Foundation
import simd

/// `--offscreen-round-open-check`: derives Round v11 OPEN inflation from the handoff, then runs
/// one inflate-and-release cycle (BX-42). Writes a report and side views of the meridians.
@MainActor
enum RoundOpenInflationCheck {
    static func run(source url: URL, output: URL) async throws {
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
        let normalPose = model.pose(freeAir: model.endpointAir[.normal]!)!
        let poseTime = Date().timeIntervalSince(started)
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
        lines.append(String(format: "- Normal mesh: %d vertices, %d triangles, built in %.1f ms (the pose, solved from rest, %.0f ms); %d unpaired edges; wall material %.2f cm³",
                            mesh.positions.count, mesh.indices.count / 3, meshTime * 1000, poseTime * 1000, open, materialVolume * 1e6))
        if open > 0 { failures.append("the mesh is not closed") }

        try drawSideViews(model: model, source: source, samples: samples, to: output.appending(path: "round-open-meridians.png"))
        lines += try await checkScene(source: url, output: output, failures: &failures)
        lines += ["", failures.isEmpty ? "Result: pass" : "Result: FAIL — " + failures.joined(separator: "; ")]
        try (lines.joined(separator: "\n") + "\n").write(to: output.appending(path: "round-open-check.md"), atomically: true, encoding: .utf8)
        print(lines.joined(separator: "\n"))
        guard failures.isEmpty else { throw PhotoCheckError("Round v11 OPEN inflation check failed") }
    }

    /// The object as the app uses it: placed at Normal, pumped while physics runs, saved and reopened,
    /// then emptied while paused. The mouth must stay put and the gas must survive the file.
    static func checkScene(source url: URL, output: URL, failures: inout [String]) async throws -> [String] {
        let balloon = try await OpenBalloon.load(from: url)
        let scene = SceneState()
        let id = scene.placeOpenBalloon(balloon)
        let normal = balloon.air(at: .normal)
        scene.isPaused = false
        scene.setInflationTarget(balloon.air(at: .max), for: id)
        for _ in 0..<120 { scene.advance(by: 1.0 / 60) }
        guard let pumped = scene.workspaceObject(id), let gas = pumped.inflation else {
            failures.append("the placed balloon is gone")
            return []
        }
        if abs(gas.air - (normal + 2 * gas.rate)) > 1e-5 { failures.append("2 s of pumping did not add 2 s of gas") }

        let data = try scene.makeDocument().encodedJSON()
        let reopened = SceneState()
        try await reopened.open(try JSONDecoder().decode(SceneDocument.self, from: data))
        guard let restored = reopened.workspaceObject(id), restored.kind.roundOpenBalloon != nil else {
            failures.append("the saved balloon did not reopen")
            return []
        }
        if restored.inflation != gas || restored.position != pumped.position || restored.size != balloon.envelope {
            failures.append("save and reopen changed the balloon")
        }
        reopened.isPaused = true
        reopened.setInflationTarget(balloon.air(at: .deflated), for: id)
        let emptied = reopened.workspaceObject(id)?.inflation?.air
        if emptied != balloon.air(at: .deflated) { failures.append("a paused target did not apply at once") }

        var low = Float.infinity, high = -Float.infinity
        for endpoint in RoundOpenSource.Endpoint.allCases {
            guard let mesh = balloon.mesh(air: balloon.air(at: endpoint)) else {
                failures.append("no mesh at \(endpoint.rawValue)")
                continue
            }
            for p in mesh.positions {
                low = Swift.min(low, p.y)
                high = Swift.max(high, p.y)
            }
        }
        // The rolled lip reaches a little below the mouth; nothing may leave the MAX box above it.
        if high > balloon.envelope.y / 2 + 0.001 || low < -balloon.envelope.y / 2 - 0.01 {
            failures.append("a state leaves the object's box")
        }

        // The workspace viewport, framed on the balloon's box: its painted area must grow with the gas.
        let airs = RoundOpenSource.Endpoint.allCases.map { balloon.air(at: $0) }
        let shots = try await SceneViewport.captureRoundOpenOffscreen(state: reopened, id: id, airs: airs, output: output)
        let areas = try shots.map(balloonPixels)
        // D is pressed flat, so only P → Normal → MAX must grow on screen.
        if !(areas[1] < areas[2] && areas[2] < areas[3]) || areas.contains(0) {
            failures.append("the viewport balloon does not grow with its gas")
        }
        let contact = try await checkContact(balloon: balloon, failures: &failures)
        return ["", String(format: "- scene: 2 s of pumping at %.1f L/s took Normal %.3f L to %.3f L; saved %d bytes and reopened with the same gas and pose; paused target D applied at once",
                           gas.rate * 1000, normal * 1000, gas.air * 1000, data.count),
                String(format: "- object box %.1f × %.1f mm; mesh height over every endpoint %.1f to %.1f mm about the centre",
                       balloon.envelope.x * 1000, balloon.envelope.y * 1000, low * 1000, high * 1000),
                "- viewport (hidden window, framed on the box): balloon-coloured pixels at D, P, Normal, MAX = " +
                    areas.map(String.init).joined(separator: ", ") + "; round-open-viewport-0…3.png"] + contact
    }

    /// Props meet the drawn wall (BB-D33), with the 0.7 m preset box: how closely the contact wall follows the drawn one;
    /// a paused crossing is highlighted and holds physics (BX-23); a fixed box stops the running gas short of it; a free
    /// box dropped on the wall rests on it, one beside it is pushed out as the gas rises, and neither is flagged when paused.
    static func checkContact(balloon: OpenBalloon, failures: inout [String]) async throws -> [String] {
        var lines = ["", "Contact (BB-D33):"]
        // The contact wall against every drawn vertex more than 2 cm from the mouth (both walls; the rolled lip is left out).
        for endpoint in [RoundOpenSource.Endpoint.normal, .max] {
            let air = balloon.air(at: endpoint)
            var started = Date()
            guard let mesh = balloon.mesh(air: air) else { continue }
            let meshTime = Date().timeIntervalSince(started)
            started = Date()
            guard let wall = balloon.contactSurface(air: air) else {
                failures.append("no contact wall at \(endpoint.rawValue)")
                continue
            }
            let wallTime = Date().timeIntervalSince(started)
            var distances: [Double] = []
            for p in stride(from: 0, to: mesh.positions.count, by: 3).map({ SIMD3<Double>(mesh.positions[$0]) })
            where simd_length(p - SIMD3<Double>(balloon.mouth)) > 0.02 {
                let hit = wall.sphereContact(at: p, radius: 0.05)
                distances.append(hit.map { 0.05 - $0.depth } ?? 0.05)
            }
            distances.sort()
            // Outward faces enclose the gas: their signed volume about the mouth is the drawn volume.
            var volume = 0.0
            let mouth = SIMD3<Double>(balloon.mouth)
            for face in wall.triangles.indices {
                let t = wall[face]
                volume += simd_dot(t.a - mouth, simd_cross(t.b - mouth, t.c - mouth)) / 6
            }
            let drawn = balloon.pose(air: air)?.volume ?? 0
            lines.append(String(format: "- %@: contact wall %d triangles, built in %.1f ms from the drawn mesh (mesh %.1f ms); drawn vertices from it: 99%% within %.2f mm, worst %.2f mm; enclosed %.3f L (drawn %.3f L)",
                                endpoint.rawValue, wall.triangles.count, wallTime * 1000, meshTime * 1000,
                                distances[distances.count * 99 / 100] * 1000, distances.last! * 1000, volume * 1000, drawn * 1000))
            if volume <= 0 || abs(volume - drawn) > 0.05 * drawn { failures.append("the contact wall at \(endpoint.rawValue) does not face out or enclose the gas") }
            if distances.last! > 0.01 { failures.append("the contact wall at \(endpoint.rawValue) is far from the drawn wall") }
        }

        let scene = SceneState()
        scene.isPaused = true
        // The default preview balloon's sphere proxy would reach the 0.7 m box.
        scene.removeObjectsFromScene(Set(scene.objects.filter { $0.kind == .balloon }.map(\.id)))
        let id = scene.placeOpenBalloon(balloon)
        let box = scene.add(.box)
        guard let placed = scene.workspaceObject(id), let normalWall = balloon.contactSurface(air: balloon.air(at: .normal)) else {
            failures.append("the contact scene did not start")
            return lines
        }
        // Above the wall's highest point, so a box resting there has no lever to tip on.
        var top = SIMD3<Double>(repeating: -.infinity)
        for face in normalWall.triangles.indices {
            let t = normalWall[face]
            for p in [t.a, t.b, t.c] where p.y > top.y { top = p }
        }
        let wallTop = Float(top.y) + placed.position.y
        func boxAt(bottom: Float) -> SIMD3<Float> { [placed.position.x + Float(top.x), bottom + 0.35, placed.position.z + Float(top.z)] }
        func flagged() -> Bool {
            scene.recheckPlacementWithoutReuse()
            return scene.placementPenetrationIDs.isSuperset(of: [id, box])
        }

        // Paused: 2 cm into the wall is highlighted and holds physics; 2 cm above is clear.
        scene.setPosition(boxAt(bottom: wallTop - 0.02), for: box)
        let crossing = flagged()
        scene.isPaused = false
        let held = scene.isPaused
        scene.setPosition(boxAt(bottom: wallTop + 0.02), for: box)
        let clear = !flagged() && scene.placementPenetrationIDs.isEmpty
        lines.append("- paused: the box 2 cm into the Normal wall is highlighted with it " + (crossing ? "yes" : "NO") +
                     " and holds physics " + (held ? "yes" : "NO") + "; 2 cm above it is clear " + (clear ? "yes" : "NO"))
        if !crossing || !held || !clear { failures.append("a paused crossing of the inflatable wall is not judged as BX-23 asks") }

        // Running, fixed box 2 cm above the top: the gas stops short of it, then goes on once the box is lifted away.
        // (A target set while paused applies at once, so it is set running.)
        scene.isPaused = false
        scene.setInflationRate(5e-3, for: id)
        scene.setInflationTarget(balloon.air(at: .max), for: id)
        var frames = 0
        while frames < 600, !scene.inflationStoppedIDs.contains(id) {
            scene.advance(by: 1.0 / 120)
            try await Task.sleep(for: .milliseconds(8))
            frames += 1
        }
        let stoppedAir = scene.workspaceObject(id)?.inflation?.air ?? 0
        let stoppedTop = balloon.contactSurface(air: stoppedAir).map { Float($0.nodes[0].bounds.upper.y) + placed.position.y } ?? 0
        scene.isPaused = true
        scene.recheckPlacementWithoutReuse()
        let stopClear = scene.placementPenetrationIDs.isEmpty
        scene.isPaused = false
        scene.setPosition(boxAt(bottom: wallTop + 0.5), for: box)
        for _ in 0..<30 {
            scene.advance(by: 1.0 / 120)
            try await Task.sleep(for: .milliseconds(8))
        }
        let resumed = (scene.workspaceObject(id)?.inflation?.air ?? 0) > stoppedAir && !scene.inflationStoppedIDs.contains(id)
        lines.append(String(format: "- running at 5 L/s toward MAX: the fixed box 20 mm above the Normal top stopped the gas at %.3f L after %d frames, the wall %.2f mm below the box; pause found no crossing %@; lifted away, the gas went on %@",
                            stoppedAir * 1000, frames, (wallTop + 0.02 - stoppedTop) * 1000, stopClear ? "yes" : "NO", resumed ? "yes" : "NO"))
        if frames >= 600 || stoppedAir <= balloon.air(at: .normal) || !stopClear || !resumed || stoppedTop > wallTop + 0.02 {
            failures.append("a fixed prop did not stop the running gas cleanly")
        }

        // Running with a free box: each frame the box must not cross the wall at the published gas.
        func crosses() -> Bool {
            guard let open = scene.workspaceObject(id), let air = open.inflation?.air, let prop = scene.workspaceObject(box),
                  let wall = balloon.contactSurface(air: air), let shape = PropRigidDynamics.finitePlacementMesh(for: prop) else { return true }
            let frame = MembranePose(open), pose = MembranePose(prop)
            return wall.hasPlacementPenetration(with: shape, obstacleOrigin: frame.local(pose.origin),
                                                obstacleRotation: frame.rotation.inverse * pose.rotation)
        }
        func run(_ count: Int, costs: inout [Double]) async throws -> Int {
            var crossed = 0
            for _ in 0..<count {
                let begin = Date()
                scene.advance(by: 1.0 / 120)
                costs.append(Date().timeIntervalSince(begin))
                if crosses() { crossed += 1 }
                try await Task.sleep(for: .milliseconds(8))
            }
            return crossed
        }
        var costs: [Double] = []

        // A free box dropped 5 mm onto the top of the Normal wall rests there. It is centred over the top: a rigid box
        // on a rigid ball this size has nothing else to keep it from tipping off.
        scene.isPaused = true
        scene.setInflationTarget(balloon.air(at: .normal), for: id)
        scene.setPosition(boxAt(bottom: wallTop + 0.005), for: box)
        scene.setFixed(false, for: box)
        scene.isPaused = false
        let dropCrossed = try await run(120, costs: &costs)
        let rested = (scene.workspaceObject(box)?.position.y ?? 0) - 0.35
        scene.isPaused = true
        scene.recheckPlacementWithoutReuse()
        let restClear = scene.placementPenetrationIDs.isEmpty
        lines.append(String(format: "- free box dropped 5 mm onto the top of the Normal wall: after 1 s its bottom is %+.4f mm from the top; frames crossing the wall %d; pause found no crossing %@",
                            (rested - wallTop) * 1000, dropCrossed, restClear ? "yes" : "NO"))
        if abs(rested - wallTop) > 0.0005 || dropCrossed > 0 || !restClear { failures.append("a free prop does not rest on the inflatable wall") }

        // A free box on the floor 2 mm beside the wall is pushed out as the gas rises at 2 L/s. It stands on the side that
        // widens most over the next 2 L: a Donut's or Treble's outline does not grow evenly, and parts of it draw in.
        func extreme(_ wall: ImportedRigidContact, along d: SIMD3<Double>) -> SIMD3<Double> {
            var best = SIMD3<Double>(repeating: 0), reach = -Double.infinity
            for face in wall.triangles.indices {
                let t = wall[face]
                for p in [t.a, t.b, t.c] where simd_dot(p, d) > reach { best = p; reach = simd_dot(p, d) }
            }
            return best
        }
        let startAir = scene.workspaceObject(id)?.inflation?.air ?? balloon.air(at: .normal)
        let startWall = balloon.contactSurface(air: startAir) ?? normalWall
        let aheadWall = balloon.contactSurface(air: startAir + 2e-3) ?? startWall
        let sides: [(String, SIMD3<Double>)] = [("+x", [1, 0, 0]), ("-x", [-1, 0, 0]), ("+z", [0, 0, 1]), ("-z", [0, 0, -1])]
        let (sideName, d) = sides.max { a, b in
            simd_dot(extreme(aheadWall, along: a.1) - extreme(startWall, along: a.1), a.1)
                < simd_dot(extreme(aheadWall, along: b.1) - extreme(startWall, along: b.1), b.1)
        }!
        let side = extreme(startWall, along: d)
        let df = SIMD3<Float>(d)
        let origin = placed.position * [1, 0, 1]
        let beside = origin + SIMD3<Float>(side) * [1, 0, 1] + df * 0.352 + [0, 0.35, 0]
        scene.setPosition(beside, for: box)
        scene.setInflationRate(2e-3, for: id)
        scene.isPaused = false
        scene.setInflationTarget(balloon.air(at: .max), for: id)
        costs.removeAll()
        let pushCrossed = try await run(120, costs: &costs)
        var pushCosts = costs.sorted()
        let pushedAir = scene.workspaceObject(id)?.inflation?.air ?? 0
        let boxNow = scene.workspaceObject(box)?.position ?? beside
        let pushed = simd_dot(boxNow - beside, df)
        let reach = balloon.contactSurface(air: pushedAir).map { Float(simd_dot(extreme($0, along: d), d)) } ?? 0
        let widened = reach - Float(simd_dot(side, d))
        let gap = simd_dot(boxNow - origin, df) - 0.35 - reach
        scene.isPaused = true
        scene.recheckPlacementWithoutReuse()
        let pushClear = scene.placementPenetrationIDs.isEmpty
        lines.append(String(format: "- free box on the floor 2 mm beside the wall on its fastest-widening side (%@): 1 s at 2 L/s took the gas from %.3f to %.3f L; the wall widened %.2f mm and pushed the box %.2f mm, leaving a gap of %+.4f mm; frames crossing the wall %d; pause found no crossing %@",
                            sideName, startAir * 1000, pushedAir * 1000, widened * 1000, pushed * 1000, gap * 1000, pushCrossed, pushClear ? "yes" : "NO"))
        if pushCrossed > 0 || !pushClear || widened <= 0.002 || pushed < 0.5 * (widened - 0.002) || abs(gap) > 0.001 {
            failures.append("a free prop is not pushed by the inflating wall")
        }

        // The same inflation with no prop in the scene, as before contact: the gas moves every frame.
        scene.removeObjectsFromScene([box])
        scene.isPaused = false
        var bareCosts: [Double] = []
        for _ in 0..<120 {
            let begin = Date()
            scene.advance(by: 1.0 / 120)
            bareCosts.append(Date().timeIntervalSince(begin))
            try await Task.sleep(for: .milliseconds(8))
        }
        bareCosts.sort()
        func summary(_ costs: [Double]) -> String {
            String(format: "mean %.2f ms, 95%% %.2f ms, worst %.2f ms", costs.reduce(0, +) / Double(costs.count) * 1000,
                   costs[costs.count * 95 / 100] * 1000, costs.last! * 1000)
        }
        pushCosts = pushCosts.isEmpty ? [0] : pushCosts
        lines.append("- main-actor time of a running 1/120 s frame while inflating: with the box pushed " + summary(pushCosts) +
                     "; with no prop " + summary(bareCosts))
        return lines
    }

    /// Pixels of the preview balloon's red in a viewport snapshot.
    private static func balloonPixels(in url: URL) throws -> Int {
        guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url)) else { throw PhotoCheckError("unreadable snapshot") }
        var count = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.redComponent > color.greenComponent + 0.25 && color.redComponent > color.blueComponent + 0.25 { count += 1 }
            }
        }
        return count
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
