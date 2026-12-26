#if BALLOONBOX_OFFSCREEN
import AppKit
import Foundation
import simd

// A synchronous loop on the main actor would coalesce the simulation ticks before
// the worker can publish even the first frame. Yield to that worker after each tick.
extension SceneState {
    func advanceOffscreen(by dt: Float) async {
        advance(by: dt)
        await dynamicsTask?.value
    }
}

/// `--offscreen-round-open-check`: derives Round v11 OPEN inflation from the handoff, then runs
/// one inflate-and-release cycle (BX-42). Writes a report and side views of the meridians.
@MainActor
enum RoundOpenInflationCheck {
    static func run(source url: URL, output: URL, meshProp: URL? = nil) async throws {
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
            // Heights as drawn with the shared neck (BX-44); the handoff's own in parentheses.
            let approvedHeight = model.approvedHeight(endpoint)
            lines.append(String(format: "| %@ | %.3f | %.3f | %.0f | %.1f | %.1f | %.1f (%.1f) / %.1f |", endpoint.rawValue,
                                pose.freeAir * 1000, pose.volume * 1000, pose.pressure, extent.height * 1000,
                                extent.width * 1000, approvedHeight * 1000, shape.pole.z * 1000, approvedWidth * 1000))
            if abs(extent.height - approvedHeight) > 0.002 || abs(extent.width - approvedWidth) > 0.003 {
                failures.append("\(endpoint.rawValue) does not reach its approved size")
            }
        }

        // Sample the source geometry using the same gas schedule as live simulation.
        var pose = model.pose(freeAir: model.endpointAir[.deflated]!)!
        let step = 1.0 / 120
        var time = 0.0, frames = 0
        var samples: [RoundOpenInflation.Pose] = []
        var marks: [String] = []
        started = Date()
        var worstStep = 0.0
        func advance(toward target: Double, rate: Double) -> Bool {
            let begin = Date()
            let air = GasFlow.advance(pose.freeAir, target: target, rate: rate, dt: step)
            guard let next = model.pose(freeAir: air, from: pose) else { return false }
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
            guard advance(toward: model.endpointAir[.deflated]!, rate: 2e-3) else { failures.append("deflation stalled"); break }
            if slackAt == nil && pose.pressure == 0 { slackAt = time - releaseStart }
            if frames % 60 == 0 { samples.append(pose) }
        }
        marks.append(String(format: "deflating: slack at P after %.1f s, at D after %.1f s", slackAt ?? -1, time - releaseStart))
        let elapsed = Date().timeIntervalSince(started)
        lines += ["", "- reference cycle at 2 L/s and 120 steps per second: " + marks.joined(separator: "; "),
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
        lines += try await checkScene(source: url, output: output, meshProp: meshProp, failures: &failures)
        lines += ["", failures.isEmpty ? "Result: pass" : "Result: FAIL — " + failures.joined(separator: "; ")]
        try (lines.joined(separator: "\n") + "\n").write(to: output.appending(path: "round-open-check.md"), atomically: true, encoding: .utf8)
        print(lines.joined(separator: "\n"))
        guard failures.isEmpty else { throw PhotoCheckError("Round v11 OPEN inflation check failed") }
    }

    /// The object as the app uses it: placed at Normal, pumped while physics runs, saved and reopened,
    /// then emptied while paused. The mouth must stay put and the gas must survive the file.
    static func checkScene(source url: URL, output: URL, meshProp: URL? = nil, failures: inout [String]) async throws -> [String] {
        let loading = Date()
        let balloon = try await OpenBalloon.load(from: url)
        let loadTime = Date().timeIntervalSince(loading)
        let scene = SceneState()
        scene.removeObjectsFromScene(Set(scene.objects.map(\.id)))
        let id = scene.placeOpenBalloon(balloon)
        let normal = balloon.air(at: .normal)
        scene.isPaused = false
        scene.setInflationTarget(balloon.air(at: .max), for: id)
        for _ in 0..<120 { await scene.advanceOffscreen(by: 1.0 / 60) }
        guard let pumped = scene.workspaceObject(id), let gas = pumped.inflation else {
            failures.append("the placed balloon is gone")
            return []
        }
        if gas.target != balloon.air(at: .max) || abs(gas.air - min(gas.target, normal + 2 * gas.rate)) > 1e-9 {
            failures.append("2 s of pumping did not add 2 s of gas")
        }

        let savedFrame = balloon.dynamicsState
        if savedFrame?.air != gas.air { failures.append("no published physical frame after pumping") }
        let data = try scene.makeDocument(includingCheckpoint: true).encodedJSON()
        let reopened = SceneState()
        try await reopened.open(try JSONDecoder().decode(SceneDocument.self, from: data))
        guard let restored = reopened.workspaceObject(id), restored.kind.roundOpenBalloon != nil else {
            failures.append("the saved balloon did not reopen")
            return []
        }
        if !reopened.isPaused || restored.inflation != gas || restored.position != pumped.position ||
            restored.size != balloon.envelope || restored.kind.roundOpenBalloon?.dynamicsState != savedFrame {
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
        // Then a third and two thirds of the way from Normal to MAX by size, where the neck moves (BX-44).
        let (normalSize, maxSize) = (cbrt(balloon.air(at: .normal)), cbrt(balloon.air(at: .max)))
        let fractions: [Double] = [1.0 / 3, 2.0 / 3]
        let intermediateAir = fractions.map { pow(normalSize + (maxSize - normalSize) * $0, 3) }
        let airs = RoundOpenSource.Endpoint.allCases.map { balloon.air(at: $0) } + intermediateAir
        let shots = try await SceneViewport.captureRoundOpenOffscreen(state: reopened, id: id, airs: airs, output: output)
        let areas = try shots.prefix(4).map(balloonPixels)
        // D is pressed flat, so only P → Normal → MAX must grow on screen.
        if !(areas[1] < areas[2] && areas[2] < areas[3]) || areas.contains(0) {
            failures.append("the viewport balloon does not grow with its gas")
        }
        let contact = try await checkContact(balloon: balloon.placed(scale: balloon.scale), meshProp: meshProp, failures: &failures)
        return ["", String(format: "- loaded the OPEN model in %.2f s", loadTime),
                String(format: "- scene: 2 s of pumping at %.1f L/s took Normal %.3f L to %.3f L; checkpoint %d bytes",
                           gas.rate * 1000, normal * 1000, gas.air * 1000, data.count),
                String(format: "- object box %.1f × %.1f mm; mesh height over every endpoint %.1f to %.1f mm about the centre",
                       balloon.envelope.x * 1000, balloon.envelope.y * 1000, low * 1000, high * 1000),
                "- viewport (hidden window, framed on the box): foreground pixels at D, P, Normal, MAX = " +
                    areas.map(String.init).joined(separator: ", ") + "; round-open-viewport-0…3.png, and 4, 5 a third and two thirds from Normal to MAX"] + contact
    }

    private static func checkContact(balloon: OpenBalloon, meshProp: URL?,
                                     failures: inout [String]) async throws -> [String] {
        var lines = ["", "Reference surfaces and live contacts:"]
        // The contact wall against every drawn vertex more than 2 cm from the mouth (both walls; the rolled lip is left out).
        for endpoint in [RoundOpenSource.Endpoint.normal, .max] {
            let air = balloon.air(at: endpoint)
            var started = Date()
            guard let mesh = balloon.mesh(air: air) else {
                failures.append("missing reference mesh")
                continue
            }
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
            guard !distances.isEmpty else { failures.append("no contact samples"); continue }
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

        // Paused: 2 cm into the wall is highlighted and can resume; 2 cm above is clear.
        scene.setPosition(boxAt(bottom: wallTop - 0.02), for: box)
        let crossing = flagged()
        scene.isPaused = false
        let resumed = !scene.isPaused
        scene.isPaused = true
        scene.setPosition(boxAt(bottom: wallTop + 0.02), for: box)
        let clear = !flagged() && scene.placementPenetrationIDs.isEmpty
        lines.append("- paused: the box 2 cm into the Normal wall is highlighted with it " + (crossing ? "yes" : "NO") +
                     " and resumes " + (resumed ? "yes" : "NO") + "; 2 cm above it is clear " + (clear ? "yes" : "NO"))
        if !crossing || !resumed || !clear { failures.append("a paused crossing of the inflatable wall is not judged as BX-23 asks") }

        // BX-49. Keep the fixed box in place, pump against it and check the published surface.
        scene.isPaused = false
        lines += await pump(scene, id: id, prop: box, to: balloon.air(at: .max),
                            label: "MAX against fixed box", inside: false, failures: &failures)
        lines += try await checkInside(balloon: balloon.placed(scale: balloon.scale), model: nil, failures: &failures)
        if let meshProp {
            lines += try await checkInside(balloon: balloon.placed(scale: balloon.scale), model: meshProp, failures: &failures)
        }
        return lines
    }

    /// Inspect the wall the viewport receives, including its side relative to the prop.
    /// Limit the number of steps by the requested gas change at the selected rate.
    private static func pump(_ scene: SceneState, id: UUID, prop: UUID, to target: Double, label: String,
                             inside: Bool, failures: inout [String]) async -> [String] {
        let rate = 0.005
        let dt: Float = 1.0 / 60
        scene.setInflationRate(rate, for: id)
        scene.setInflationTarget(target, for: id)
        guard let start = scene.workspaceObject(id)?.inflation?.air, let tool = scene.workspaceObject(prop),
              let shape = PropRigidDynamics.finitePlacementMesh(for: tool) else {
            failures.append("missing contact geometry for \(label)")
            return []
        }
        if !inside, let open = scene.workspaceObject(id), let balloon = open.kind.roundOpenBalloon {
            let frame = MembranePose(open), pose = MembranePose(tool)
            let reference = balloon.contactSurface(air: target, useShownDent: false)
            if reference?.hasPlacementPenetration(with: shape, obstacleOrigin: frame.local(pose.origin),
                                                  obstacleRotation: frame.rotation.inverse * pose.rotation) != true {
                failures.append("\(label): box does not obstruct the uncompressed target")
            }
        }
        var air = start, crossings = 0, wrongSide = 0, steps = 0
        let count = Int(ceil(abs(target - start) / (rate * Double(dt))))
        for _ in 0..<count {
            await scene.advanceOffscreen(by: dt)
            guard !scene.isPaused, let open = scene.workspaceObject(id), let balloon = open.kind.roundOpenBalloon,
                  let next = open.inflation?.air, let state = balloon.dynamicsState, state.air == next,
                  let wall = balloon.contactSurface(air: next), let body = scene.workspaceObject(prop) else {
                failures.append("no live contact frame for \(label)")
                break
            }
            steps += 1
            air = next
            let frame = MembranePose(open), pose = MembranePose(body)
            if wall.hasPlacementPenetration(with: shape, obstacleOrigin: frame.local(pose.origin),
                                            obstacleRotation: frame.rotation.inverse * pose.rotation) { crossings += 1 }
            if state.inside.contains(prop) != inside ||
                PropRigidDynamics.isInside(body, at: pose, wall: wall, of: balloon, frame: frame) != inside { wrongSide += 1 }
        }
        if air != target { failures.append("\(label): gas did not reach target") }
        if crossings > 0 { failures.append("\(label): wall crosses prop") }
        if wrongSide > 0 { failures.append("\(label): prop changed sides") }
        return [String(format: "- %@: %.3f to %.3f L in %d frames, %d crossing, %d on wrong side",
                       label, start * 1000, air * 1000, steps, crossings, wrongSide)]
    }

    /// BX-50. Fit the box or the supplied USDZ in a lobe, away from any through-hole.
    private static func checkInside(balloon: OpenBalloon, model url: URL?, failures: inout [String]) async throws -> [String] {
        let scene = SceneState()
        scene.isPaused = true
        scene.removeObjectsFromScene(Set(scene.objects.map(\.id)))
        let id = scene.placeOpenBalloon(balloon)
        let normal = balloon.air(at: .normal)
        guard let open = scene.workspaceObject(id), let wall = balloon.contactSurface(air: normal) else {
            failures.append("BX-50: no Normal wall")
            return []
        }
        let best = cavity(of: wall)
        guard best.clearance > 0.01 else {
            failures.append("BX-50: no room in the Normal cavity")
            return []
        }
        let prop: UUID
        if let url {
            prop = try await scene.importModel(from: url)
            guard let placed = scene.workspaceObject(prop), case .imported(let model) = placed.kind,
                  model.rigidContact != nil else {
                failures.append("BX-50: mesh has no contact surface")
                return []
            }
            scene.setScale(model.scale * Float(1.4 * best.clearance) / simd_length(placed.size), for: prop)
        } else {
            prop = scene.add(.box)
            scene.setSize(SIMD3(repeating: Float(1.4 * best.clearance / sqrt(3.0))), for: prop)
        }
        scene.setPosition(SIMD3<Float>(MembranePose(open).world(best.point)), for: prop)
        guard let body = scene.workspaceObject(prop), PropRigidDynamics.isInside(body, inflatable: open) else {
            failures.append("BX-50: initial placement outside cavity")
            return []
        }
        let label = "BX-50: " + (url?.lastPathComponent ?? "box")
        var lines = [String]()
        for fixed in [true, false] {
            scene.setFixed(fixed, for: prop)
            scene.isPaused = false
            let name = label + (fixed ? " fixed" : " free")
            if scene.workspaceObject(prop)?.fixed != fixed { failures.append("\(name): wrong fixation") }
            lines += await pump(scene, id: id, prop: prop, to: balloon.air(at: .deflated),
                                label: name + " to D", inside: true, failures: &failures)
            lines += await pump(scene, id: id, prop: prop, to: normal,
                                label: name + " to Normal", inside: true, failures: &failures)
        }
        return lines
    }

    private static func cavity(of wall: ImportedRigidContact) -> (point: SIMD3<Double>, clearance: Double) {
        // A step along an inward normal can exit through another fold.
        // Check only candidates that improve the fit. The signed solid angle
        // distinguishes a cavity from open space and a ring's through-hole.
        func inside(_ point: SIMD3<Double>) -> Bool {
            var halfAngle = 0.0
            for index in wall.triangles.indices {
                let face = wall[index]
                let a = simd_normalize(face.a - point)
                let b = simd_normalize(face.b - point)
                let c = simd_normalize(face.c - point)
                let denominator = 1 + simd_dot(a,b) + simd_dot(b,c) + simd_dot(c,a)
                halfAngle += atan2(simd_dot(a,simd_cross(b,c)), denominator)
            }
            return abs(halfAngle) > .pi
        }

        var best = (point: SIMD3<Double>.zero, clearance: 0.0)
        for face in stride(from: 0, to: wall.triangles.count, by: 7) {
            let t = wall[face]
            let outward = simd_normalize(simd_cross(t.b - t.a, t.c - t.a))
            for depth in [0.02, 0.04, 0.06, 0.09, 0.12] {
                let p = (t.a + t.b + t.c) / 3 - depth * outward
                guard let hit = wall.sphereContact(at: p, radius: 0.2) else { continue }
                let distance = 0.2 - hit.depth
                if distance >= 0.8 * depth, distance > best.clearance, inside(p) { best = (p, distance) }
            }
        }
        return best
    }

    /// Visible balloon silhouette in the isolated viewport.
    private static func balloonPixels(in url: URL) throws -> Int {
        guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url)) else { throw PhotoCheckError("unreadable snapshot") }
        // The isolated, overlay-free viewport has a uniform background.
        // Measure its silhouette independently of the current latex tint.
        guard let background = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB) else {
            throw PhotoCheckError("missing background")
        }
        var count = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let delta = max(abs(color.redComponent - background.redComponent),
                                abs(color.greenComponent - background.greenComponent),
                                abs(color.blueComponent - background.blueComponent))
                if delta > 2.0 / 255.0 { count += 1 }
            }
        }
        return count
    }

    /// Front views (X right, Z up) of the approved endpoints in grey and the cycle's poses in colour.
    /// Side views of the drawn silhouettes at the samples over the approved outlines (grey; P, Normal and MAX with the
    /// shared neck, BX-44): the whole balloon, and the lowest 100 mm four times larger.
    private static func drawSideViews(model: RoundOpenInflation, source: RoundOpenSource,
                                      samples: [RoundOpenInflation.Pose], to url: URL) throws {
        let meshes = samples.map { model.mesh($0) }
        try draw(model: model, source: source, meshes: meshes, scale: 1400, bin: 0.0005, to: url)
        try draw(model: model, source: source, meshes: meshes, scale: 5600, bin: 0.0001,
                 to: url.deletingLastPathComponent().appending(path: "round-open-neck.png"))
    }

    private static func draw(model: RoundOpenInflation, source: RoundOpenSource, meshes: [PhotoMesh], scale: Double,
                             bin: Double, to url: URL) throws {
        let width = 1200, height = 1000
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let origin = CGPoint(x: Double(width) / 2, y: 60)
        func outline(_ points: [SIMD3<Double>]) {
            guard let first = points.first else { return }
            context.move(to: CGPoint(x: origin.x + first.x * scale, y: origin.y + first.z * scale))
            for p in points.dropFirst() { context.addLine(to: CGPoint(x: origin.x + p.x * scale, y: origin.y + p.z * scale)) }
            context.strokePath()
        }
        func mirrored(_ side: [SIMD3<Double>]) -> [SIMD3<Double>] { side + side.reversed().map { SIMD3(-$0.x, 0, $0.z) } }
        func silhouette(_ mesh: PhotoMesh) -> [SIMD3<Double>] {
            // Mesh positions are in app axes (x, z_up → y); the widest |x| per height bin near the X–Z plane, mirrored.
            var right: [Double: Double] = [:]
            for p in mesh.positions where abs(p.z) < 0.002 {
                let key = (Double(p.y) / bin).rounded() * bin
                right[key] = Swift.max(right[key] ?? -.infinity, Double(p.x))
            }
            return mirrored(right.sorted { $0.key < $1.key }.map { SIMD3($0.value, 0, $0.key) })
        }
        context.setLineWidth(3)
        context.setStrokeColor(CGColor(gray: 0.75, alpha: 1))
        let deflated = source.shapes[.deflated]!
        outline(mirrored(deflated.rings.map { ring in ring.max { $0.x < $1.x }! } + [deflated.pole]))
        for meridian in [model.puffed, model.normal, model.max] {
            outline(mirrored(meridian.map { SIMD3($0.x, 0, $0.y) }))
        }
        context.setLineWidth(1)
        for (i, mesh) in meshes.enumerated() {
            let hue = Double(i) / Double(Swift.max(meshes.count - 1, 1)) * 0.75
            context.setStrokeColor(NSColor(hue: hue, saturation: 0.9, brightness: 0.8, alpha: 0.8).cgColor)
            outline(silhouette(mesh))
        }
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try data.write(to: url)
    }
}
#endif
