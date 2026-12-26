#if BALLOONBOX_OFFSCREEN
import AppKit
import Foundation
import simd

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
        started = Date()
        let dentShell = ShellDent(shell: model.dentShell()).shell
        let dentTime = Date().timeIntervalSince(started)
        var lines = ["# Round v11 OPEN inflation check", "",
                     "- source fingerprint \(source.fingerprint.prefix(16)); derived in \(String(format: "%.2f", derive)) s",
                     String(format: "- dent membrane (BB-D38, the meridian turned at every %dth column): %d nodes, %d triangles, built in %.0f ms",
                            RoundOpenInflation.dentColumnStride, dentShell.rest.count, dentShell.triangles.count, dentTime * 1000),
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
        let contact = try await checkContact(balloon: balloon, output: output, source: url, meshProp: meshProp, failures: &failures)
        return ["", String(format: "- loaded as the app loads it (model, contact and dent membranes) in %.2f s", loadTime),
                String(format: "- scene: 2 s of pumping at %.1f L/s took Normal %.3f L to %.3f L; saved %d bytes and reopened with the same gas and pose; paused target D applied at once",
                           gas.rate * 1000, normal * 1000, gas.air * 1000, data.count),
                String(format: "- object box %.1f × %.1f mm; mesh height over every endpoint %.1f to %.1f mm about the centre",
                       balloon.envelope.x * 1000, balloon.envelope.y * 1000, low * 1000, high * 1000),
                "- viewport (hidden window, framed on the box): balloon-coloured pixels at D, P, Normal, MAX = " +
                    areas.map(String.init).joined(separator: ", ") + "; round-open-viewport-0…3.png, and 4, 5 a third and two thirds from Normal to MAX"] + contact
    }

    /// Props meet the drawn wall (BB-D33), with the 0.7 m preset box: how closely the contact wall follows the drawn one;
    /// a paused crossing is highlighted without interrupting playback (BX-23); a fixed box stops the running gas short of it, or, for a
    /// wall that dents (BB-D36), presses a dent into it (`checkDent`); a free box dropped on the wall rests on it (in the
    /// dent its weight presses, for a wall that dents), one beside it is pushed out as the gas rises, and neither is flagged
    /// when paused.
    static func checkContact(balloon: OpenBalloon, output: URL, source: URL? = nil, meshProp: URL? = nil,
                             failures: inout [String]) async throws -> [String] {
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

        if balloon.dents {
            lines += try await checkDent(scene: scene, balloon: balloon, id: id, box: box, boxAt: boxAt, wallTop: wallTop,
                                         output: output, failures: &failures)
        } else {
            // Running, fixed box 2 cm above the top: the gas runs on to MAX (BX-49); a wall that then crosses the box is
            // flagged on pause (BX-23). (A target set while paused applies at once, so it is set running.)
            scene.isPaused = false
            scene.setInflationRate(5e-3, for: id)
            let maxAir = balloon.air(at: .max)
            scene.setInflationTarget(maxAir, for: id)
            var frames = 0
            while frames < 1800, scene.workspaceObject(id)?.inflation?.air != maxAir {
                scene.advance(by: 1.0 / 120)
                try await Task.sleep(for: .milliseconds(8))
                frames += 1
            }
            let reached = scene.workspaceObject(id)?.inflation?.air ?? 0
            let reachedTop = balloon.contactSurface(air: reached).map { Float($0.nodes[0].bounds.upper.y) + placed.position.y } ?? 0
            let crosses = reachedTop > wallTop + 0.02
            let paused = flagged()
            scene.isPaused = false
            scene.setPosition(boxAt(bottom: wallTop + 0.5), for: box)
            lines.append(String(format: "- running at 5 L/s toward MAX with the fixed box 20 mm above the Normal top: after %d frames the gas is at %.3f L of %.3f L, the wall %.2f mm into the box; pause flags a crossing %@",
                                frames, reached * 1000, maxAir * 1000, (reachedTop - wallTop - 0.02) * 1000, paused ? "yes" : "no"))
            if reached != maxAir || paused != crosses { failures.append("a fixed prop holds the running gas, or its crossing is misjudged") }
        }

        // Running with free props: each frame a prop must not cross the wall at the published gas.
        func crosses(_ propID: UUID) -> Bool {
            guard let open = scene.workspaceObject(id), let air = open.inflation?.air, let prop = scene.workspaceObject(propID),
                  let wall = balloon.contactSurface(air: air) else { return true }
            let frame = MembranePose(open), pose = MembranePose(prop)
            if prop.kind == .sphere {
                return wall.hasPlacementPenetration(at: frame.local(pose.origin), sphereRadius: Double(prop.collisionRadius))
            }
            guard let shape = PropRigidDynamics.finitePlacementMesh(for: prop) else { return true }
            return wall.hasPlacementPenetration(with: shape, obstacleOrigin: frame.local(pose.origin),
                                                obstacleRotation: frame.rotation.inverse * pose.rotation)
        }
        func run(_ count: Int, costs: inout [Double], watching propID: UUID? = nil, each: () -> Void = {}) async throws -> Int {
            var crossed = 0
            for _ in 0..<count {
                let begin = Date()
                scene.advance(by: 1.0 / 120)
                costs.append(Date().timeIntervalSince(begin))
                if crosses(propID ?? box) { crossed += 1 }
                each()
                try await Task.sleep(for: .milliseconds(8))
            }
            return crossed
        }
        func pausedClear() -> Bool {
            scene.isPaused = true
            scene.recheckPlacementWithoutReuse()
            return scene.placementPenetrationIDs.isEmpty
        }
        var costs: [Double] = []

        // A free box dropped 5 mm onto the top of the Normal wall rests there. It is centred over the top: a rigid box
        // on a rigid ball this size has nothing else to keep it from tipping off. A wall that dents gives under the box's
        // weight, and the 0.7 m box, twice the balloon's height, balanced on a ridge a few centimetres across, then tips
        // as a real one would: it is asked to land in a dent that carries its weight, never to cross the wall, and either
        // to rest there or to fall clear. The wall's solve moves it (BB-D39): resting, it must then stay still.
        scene.isPaused = true
        scene.setInflationTarget(balloon.air(at: .normal), for: id)
        scene.setPosition(boxAt(bottom: wallTop + 0.005), for: box)
        scene.setFixed(false, for: box)
        scene.isPaused = false
        if balloon.dents {
            let normal = balloon.air(at: .normal)
            let weight = 0.343 * 9.81
            // Dents shown with the box moved as a body, and their solve times.
            var revision = balloon.shown.revision, carried = 0, solves: [Double] = []
            func countCarried() {
                let shown = balloon.shown
                if shown.revision != revision, let dent = shown.dent, dent.motions.first.flatMap({ $0 }) != nil {
                    carried += 1
                    solves.append(dent.seconds)
                }
                revision = shown.revision
            }
            // The frame from which the box stands still in a dent after the wall has carried it.
            var settled: (frame: Int, dent: OpenBalloon.Dent, prop: SceneObject)?
            var frame = 0
            costs.removeAll()
            let dropCrossed = try await run(240, costs: &costs, each: {
                frame += 1
                countCarried()
                guard let prop = scene.workspaceObject(box) else { return }
                let still = prop.velocity == .zero && prop.angularVelocity == .zero
                // A bounce stops it for a moment at its lowest point; only a stop it does not leave counts.
                if let s = settled, !still || s.prop.position != prop.position || s.prop.rotationDegrees != prop.rotationDegrees {
                    settled = nil
                }
                if settled == nil, carried > 0, still, let dent = balloon.shown.dent, dent.air == normal {
                    settled = (frame, dent, prop)
                }
            })
            let dropCosts = costs
            let prop = scene.workspaceObject(box)
            let bottom = (prop?.position.y ?? 0) - 0.35
            let tilt = prop.map { simd_length($0.rotationDegrees) } ?? 0
            let restClear = pausedClear()
            solves.sort()
            let solveText = String(format: "%d dents carried it, solved in %.0f ms median, %.0f ms worst", carried,
                                   (solves.isEmpty ? 0 : solves[solves.count / 2]) * 1000, (solves.last ?? 0) * 1000)
            if let settled, abs(tilt) < 1, settled.prop.position == prop?.position {
                let dent = settled.dent
                let push = simd_length(dent.result.forces.reduce(.zero, +))
                let gap = bottom - (Float(dent.contact.nodes[0].bounds.upper.y) + placed.position.y)
                // Resting: 2 s more must leave it where it is, asking for no solve.
                let before = scene.workspaceObject(box)!
                let restRevision = balloon.shown.revision
                scene.isPaused = false
                let restCrossed = try await run(240, costs: &costs)
                let after = scene.workspaceObject(box)!
                let drift = simd_distance(after.position, before.position)
                let turned = simd_length(after.rotationDegrees - before.rotationDegrees)
                let restSolves = balloon.shown.revision &- restRevision
                lines.append(String(format: "- free box (0.343 kg) dropped 5 mm onto the top of the Normal wall, moved by the wall's solve as a body (BB-D39): stood still after %d frames in a dent %.2f mm deep, its bottom %.2f mm below the undented top and %+.4f mm above the dented wall, turned %.2f°; the wall's push %.3f N against its weight %.3f N, converged %@ after %d iterations, gauge %+.0f Pa, gas volume %+.2f mL; %@; frames crossing the wall %d; pause found no crossing %@; main-actor time per frame %@",
                                    settled.frame, dent.result.depth * 1000, (wallTop - bottom) * 1000, gap * 1000, tilt,
                                    push, weight, dent.result.converged ? "yes" : "NO", dent.result.iterations,
                                    dent.result.pressure - dent.result.basePressure, (dent.result.volume - dent.result.baseVolume) * 1e6,
                                    solveText, dropCrossed, restClear ? "yes" : "NO", costSummary(dropCosts)))
                lines.append(String(format: "- resting 2 s more: moved %.4f mm, turned %.4f°, %d dents shown; frames crossing the wall %d",
                                    drift * 1000, turned, restSolves, restCrossed))
                if dent.result.depth < 0.001 || !dent.result.converged || abs(push - weight) > 0.02 * weight || gap < 0 || gap > 0.0005
                    || dropCrossed > 0 || !restClear {
                    failures.append("a free prop does not land in a dent that carries its weight")
                }
                if drift > 1e-5 || turned > 0.001 || restSolves > 2 || restCrossed > 0 { failures.append("a resting free prop does not stay still") }

                // Pumped 1 s at 2 L/s with the box on top, then let back to Normal: it rides the wall up and down, never
                // launched off it nor pressed through it.
                let balloonY = placed.position.y
                func ride(to air: Double) async throws -> (crossed: Int, gap: Float, rise: Float, wall: Float) {
                    let start = scene.workspaceObject(box)!.position.y
                    let startTop = balloon.undentedMesh(air: scene.workspaceObject(id)!.inflation!.air).map { $0.positions.reduce(-Float.infinity) { max($0, $1.y) } } ?? 0
                    scene.setInflationRate(2e-3, for: id)
                    scene.setInflationTarget(air, for: id)
                    var widest: Float = 0
                    let crossed = try await run(150, costs: &costs, each: {
                        guard let dent = balloon.shown.dent, let y = scene.workspaceObject(box)?.position.y else { return }
                        widest = max(widest, y - 0.35 - (Float(dent.contact.nodes[0].bounds.upper.y) + balloonY))
                    })
                    let gas = scene.workspaceObject(id)!.inflation!.air
                    let endTop = balloon.undentedMesh(air: gas).map { $0.positions.reduce(-Float.infinity) { max($0, $1.y) } } ?? 0
                    return (crossed, widest, scene.workspaceObject(box)!.position.y - start, endTop - startTop)
                }
                let up = try await ride(to: normal + 0.002)
                let upAir = scene.workspaceObject(id)!.inflation!.air
                let down = try await ride(to: normal)
                let rideClear = pausedClear()
                lines.append(String(format: "- resting box, pumped 1.25 s toward Normal + 2 L (reached %.3f L): the undented top rose %.2f mm, the box %.2f mm, its bottom at most %.3f mm above the dented wall; let back to Normal: the top fell %.2f mm, the box %.2f mm, at most %.3f mm above; frames crossing the wall %d, %d; pause found no crossing %@",
                                    upAir * 1000, up.wall * 1000, up.rise * 1000, up.gap * 1000, -down.wall * 1000, -down.rise * 1000,
                                    down.gap * 1000, up.crossed, down.crossed, rideClear ? "yes" : "NO"))
                if up.crossed + down.crossed > 0 || !rideClear || up.gap > 0.002 || down.gap > 0.002 || up.rise < 0.5 * up.wall
                    || -down.rise < 0.5 * -down.wall {
                    failures.append("a free prop resting on the wall does not ride it as the gas changes")
                }
            } else if carried > 0, balloon.shown.dent == nil, abs(bottom - wallTop) <= 0.0005 {
                // The first steps dented the wall, then it gave way under the box (it would fold): from there it holds
                // the box as the rigid wall does (BB-D36).
                lines.append(String(format: "- free box (0.343 kg) dropped 5 mm onto the top of the Normal wall, moved by the wall's solve as a body (BB-D39): it dented the wall, which then gave way under it (it would fold or buckle), so from there the wall holds it as the rigid wall does; after %d frames its bottom is %+.4f mm from the undented top, turned %.2f°; %@; frames crossing the wall %d; pause found no crossing %@; main-actor time per frame %@",
                                    frame, (bottom - wallTop) * 1000, tilt, solveText, dropCrossed, restClear ? "yes" : "NO",
                                    costSummary(dropCosts)))
                if dropCrossed > 0 || !restClear { failures.append("a free prop the wall gave way under does not rest on it") }
            } else if carried > 0 {
                lines.append(String(format: "- free box (0.343 kg) dropped 5 mm onto the top of the Normal wall, moved by the wall's solve as a body (BB-D39): it dented the wall and then tipped off the ridge (after %d frames turned %.0f°, its bottom %.0f mm above the floor); %@; frames crossing the wall %d; pause found no crossing %@; main-actor time per frame %@",
                                    frame, tilt, bottom * 1000, solveText, dropCrossed, restClear ? "yes" : "NO", costSummary(dropCosts)))
                if dropCrossed > 0 || !restClear || (tilt < 5 && bottom > wallTop - 0.05) {
                    failures.append("a free prop neither rests in its dent nor falls clear")
                }
            } else {
                // A wall that takes no dent under the box (it would fold or buckle) holds it as the rigid wall does.
                lines.append(String(format: "- free box (0.343 kg) dropped 5 mm onto the top of the Normal wall: the wall takes no dent under its weight (it would fold or buckle), so it holds the box as the rigid wall does; after %d frames its bottom is %+.4f mm from the undented top; frames crossing the wall %d; pause found no crossing %@; main-actor time per frame %@",
                                    frame, (bottom - wallTop) * 1000, dropCrossed, restClear ? "yes" : "NO", costSummary(dropCosts)))
                if abs(bottom - wallTop) > 0.0005 || dropCrossed > 0 || !restClear {
                    failures.append("a free prop the wall takes no dent from does not rest on it")
                }
            }
            // Upright and away (out of the way of the sphere below, which rolls toward +x), back at Normal, until the wall is
            // shown undented again.
            scene.isPaused = true
            scene.setInflationTarget(normal, for: id)
            scene.setRotation(.zero, for: box)
            scene.setPosition(boxAt(bottom: wallTop + 0.5) + [0, 0, 3], for: box)
            scene.isPaused = false
            for _ in 0..<60 where balloon.shown.dent != nil {
                scene.advance(by: 1.0 / 120)
                try await Task.sleep(for: .milliseconds(8))
            }

            // The box set on the side, tilted to the wall where it slopes 35°, 1 mm off it: the wall's push and the box's
            // weight turn and slide it off instead of holding it in a dent of its own making (BB-D39). It lands slowly
            // enough for the wall's solve to move it, until it slides off faster.
            // The highest such face on the outside of the wall: no part of the wall reaches past its plane.
            var slope: (point: SIMD3<Double>, normal: SIMD3<Double>)?
            for face in normalWall.triangles.indices {
                let t = normalWall[face]
                var n = simd_normalize(simd_cross(t.b - t.a, t.c - t.a))
                if n.y < 0 { n = -n }
                let centre = (t.a + t.b + t.c) / 3
                guard n.x > 0, abs(n.z) < 0.15 * n.x, abs(acos(min(1, n.y)) - 35 * .pi / 180) < 2.5 * .pi / 180,
                      centre.y > (slope?.point.y ?? -.infinity) else { continue }
                let plane = simd_dot(centre, n) + 0.001
                guard !normalWall.triangles.indices.contains(where: { f in
                    let u = normalWall[f]
                    return simd_dot(u.a, n) > plane || simd_dot(u.b, n) > plane || simd_dot(u.c, n) > plane
                }) else { continue }
                slope = (centre, n)
            }
            if let slope {
                let angle = atan2(slope.normal.x, slope.normal.y)
                // 1 mm off the wall's farthest reach along the box's own face normal: the box turns about z only, so a
                // face leaning in z would put one edge of the 0.7 m box's face into the wall.
                let facing = simd_normalize(SIMD3(slope.normal.x, slope.normal.y, 0))
                var support = -Double.infinity
                for f in normalWall.triangles.indices {
                    let u = normalWall[f]
                    support = max(support, simd_dot(u.a, facing), simd_dot(u.b, facing), simd_dot(u.c, facing))
                }
                let lift = support - simd_dot(slope.point, facing) + 0.001 + 0.35
                let centre = SIMD3<Float>(slope.point + facing * lift) + placed.position
                scene.isPaused = true
                scene.setRotation([0, 0, -Float(angle * 180 / .pi)], for: box)
                scene.setPosition(centre, for: box)
                scene.isPaused = false
                revision = balloon.shown.revision
                carried = 0
                solves.removeAll()
                let startTurn = MembranePose(scene.workspaceObject(box)!).rotation
                var poses: [Int: SceneObject] = [:]
                frame = 0
                let slopeCrossed = try await run(240, costs: &costs, each: {
                    frame += 1
                    countCarried()
                    if [30, 60, 120, 240].contains(frame) { poses[frame] = scene.workspaceObject(box) }
                })
                let slopeClear = pausedClear()
                func travelled(_ frame: Int) -> (Float, Double) {
                    guard let pose = poses[frame] else { return (0, 0) }
                    let q = MembranePose(pose).rotation
                    return (simd_distance(pose.position, centre), 2 * acos(min(1, abs(simd_dot(q.vector, startTurn.vector)))) * 180 / .pi)
                }
                let (quarter, quarterTurn) = travelled(30), (half, halfTurn) = travelled(60)
                let (one, oneTurn) = travelled(120), (two, twoTurn) = travelled(240)
                solves.sort()
                lines.append(String(format: "- free box set on the side, tilted %.1f° to the Normal wall where it slopes so, 1 mm off it: after 0.25 / 0.5 / 1 / 2 s its centre moved %.1f / %.1f / %.1f / %.1f mm and it turned %.1f / %.1f / %.1f / %.1f°; %d dents carried it (median %.0f ms); frames crossing the wall %d; pause found no crossing %@",
                                    angle * 180 / .pi, quarter * 1000, half * 1000, one * 1000, two * 1000, quarterTurn, halfTurn,
                                    oneTurn, twoTurn, carried, (solves.isEmpty ? 0 : solves[solves.count / 2]) * 1000,
                                    slopeCrossed, slopeClear ? "yes" : "NO"))
                if slopeCrossed > 0 || !slopeClear || (two < 0.02 && twoTurn < 5) {
                    failures.append("a free box on the sloped side neither slides nor tips off")
                }
                scene.isPaused = true
                scene.setRotation(.zero, for: box)
                scene.setPosition(boxAt(bottom: wallTop + 0.5) + [0, 0, 3], for: box)
                scene.isPaused = false
                for _ in 0..<60 where balloon.shown.dent != nil {
                    scene.advance(by: 1.0 / 120)
                    try await Task.sleep(for: .milliseconds(8))
                }
            } else {
                lines.append("- free box on the side: the Normal wall has no outer face sloping 35° toward +x to set it on")
            }

            // The preset sphere (0.72 m, 0.195 kg) dropped 5 mm onto the top, 1 cm off its highest point: it rolls to the
            // bottom of its dent and stays there, or rolls off the balloon; it never crosses the wall. (It presses with its
            // weight and the rigid step rolls it, BB-D39.)
            scene.isPaused = true
            let sphere = scene.add(.sphere)
            scene.setFixed(false, for: sphere)
            let sphereStart = SIMD3<Float>(placed.position.x + Float(top.x) + 0.01, wallTop + 0.365, placed.position.z + Float(top.z))
            scene.setPosition(sphereStart, for: sphere)
            scene.isPaused = false
            revision = balloon.shown.revision
            carried = 0
            solves.removeAll()
            var spin: Float = 0, lastSecond = sphereStart
            frame = 0
            let sphereCrossed = try await run(360, costs: &costs, watching: sphere, each: {
                frame += 1
                countCarried()
                guard let ball = scene.workspaceObject(sphere) else { return }
                spin = max(spin, simd_length(ball.angularVelocity))
                if frame == 240 { lastSecond = ball.position }
            })
            let sphereClear = pausedClear()
            let ball = scene.workspaceObject(sphere)
            let off = ball.map { simd_length(($0.position - sphereStart) * [1, 0, 1]) } ?? 0
            let settle = ball.map { simd_distance($0.position, lastSecond) } ?? 1
            let rests = settle < 0.001
            lines.append(String(format: "- preset sphere (0.72 m, 0.195 kg) dropped 5 mm onto the top, 1 cm off its highest point: after 3 s it %@, %.1f mm sideways from where it fell, its centre %.1f mm above the undented top; turning at most %.2f rad/s; %d dents carried it (median %.0f ms); frames crossing the wall %d; pause found no crossing %@",
                                rests ? String(format: "rests, moving %.3f mm in the last second", settle * 1000) : "has rolled away", off * 1000,
                                ((ball?.position.y ?? 0) - wallTop) * 1000, spin, carried,
                                (solves.sorted().dropFirst(solves.count / 2).first ?? 0) * 1000, sphereCrossed, sphereClear ? "yes" : "NO"))
            if sphereCrossed > 0 || !sphereClear || (!rests && off < 0.1) {
                failures.append("a free sphere neither rests in its dent nor rolls off")
            }
            scene.removeObjectsFromScene([sphere])
            scene.isPaused = false
            for _ in 0..<60 where balloon.shown.dent != nil {
                scene.advance(by: 1.0 / 120)
                try await Task.sleep(for: .milliseconds(8))
            }
            scene.isPaused = true
        } else {
            let dropCrossed = try await run(120, costs: &costs)
            let rested = (scene.workspaceObject(box)?.position.y ?? 0) - 0.35
            let restClear = pausedClear()
            lines.append(String(format: "- free box dropped 5 mm onto the top of the Normal wall: after 1 s its bottom is %+.4f mm from the top; frames crossing the wall %d; pause found no crossing %@",
                                (rested - wallTop) * 1000, dropCrossed, restClear ? "yes" : "NO"))
            if abs(rested - wallTop) > 0.0005 || dropCrossed > 0 || !restClear { failures.append("a free prop does not rest on the inflatable wall") }
        }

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
        scene.setRotation(.zero, for: box)
        scene.setPosition(beside, for: box)
        scene.setInflationRate(2e-3, for: id)
        scene.isPaused = false
        scene.setInflationTarget(balloon.air(at: .max), for: id)
        costs.removeAll()
        let pushCrossed = try await run(120, costs: &costs)
        let pushCosts = costs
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
        lines.append("- main-actor time of a running 1/120 s frame while inflating: with the box pushed " + costSummary(pushCosts) +
                     "; with no prop " + costSummary(bareCosts))
        if balloon.dents {
            lines += try await checkInside(scene: scene, balloon: balloon, id: id, box: box, output: output, source: source,
                                           failures: &failures)
            if let meshProp {
                lines += try await checkInsideMesh(scene: scene, balloon: balloon, id: id, model: meshProp, failures: &failures)
            }
        }
        return lines
    }

    /// BX-50: a prop inside the balloon. A box fixed in the Normal cavity, with room to spare, is no crossing; the gas is
    /// let out to D, where the wall wraps the box, pumped back to Normal, let out to P and pumped half-way back; then the
    /// box is freed, and the gas let out to D and pumped back to Normal once more. The gas must reach each target, no
    /// frame's shown wall may cross the box, and no pause may find a crossing.
    private static func checkInside(scene: SceneState, balloon: OpenBalloon, id: UUID, box: UUID, output: URL, source: URL?,
                                    failures: inout [String]) async throws -> [String] {
        var lines: [String] = []
        let normal = balloon.air(at: .normal), puffed = balloon.air(at: .puffed), deflated = balloon.air(at: .deflated)
        scene.isPaused = true
        scene.removeObjectsFromScene([box])
        scene.setInflationTarget(normal, for: id)
        guard let open = scene.workspaceObject(id), let wall = balloon.contactSurface(air: normal) else {
            failures.append("the inside-prop scene did not start")
            return lines
        }
        let frame = MembranePose(open)
        let best = cavity(of: wall)
        guard best.clearance > 0.01 else {
            failures.append("BX-50: no room inside the Normal wall for a box")
            return lines
        }
        let edge = Float(2 * 0.7 * best.clearance / 3.0.squareRoot())
        let inner = scene.add(.box)
        scene.setSize(SIMD3(repeating: edge), for: inner)
        scene.setFixed(true, for: inner)
        scene.setPosition(SIMD3<Float>(frame.world(best.point)), for: inner)
        /// Whether the wall `scene` shows crosses the prop `propID`, by the strict test a pause applies (BX-23).
        func crosses(_ propID: UUID, in scene: SceneState) -> Bool {
            guard let open = scene.workspaceObject(id), let air = open.inflation?.air, let prop = scene.workspaceObject(propID),
                  let shown = open.kind.roundOpenBalloon?.contactSurface(air: air),
                  let shape = PropRigidDynamics.finitePlacementMesh(for: prop) else { return true }
            let pose = MembranePose(prop), frame = MembranePose(open)
            return shown.hasPlacementPenetration(with: shape, obstacleOrigin: frame.local(pose.origin),
                                                 obstacleRotation: frame.rotation.inverse * pose.rotation)
        }
        func crossesShown() -> Bool { crosses(inner, in: scene) }
        func flagged() -> Bool {
            let wasPaused = scene.isPaused
            scene.isPaused = true
            scene.recheckPlacementWithoutReuse()
            let crossing = !scene.placementPenetrationIDs.isEmpty
            scene.isPaused = wasPaused
            return crossing
        }
        /// The box against the wall `scene` shows: inside it by the rigid step's test (BB-D48), whether the shown wall
        /// wraps it, whether that wall is a drape (BB-D47), and the farthest it stands from where the gas alone draws it,
        /// metres.
        func held(in scene: SceneState) -> (inside: Bool, wraps: Bool, draped: Bool, depth: Double) {
            guard let open = scene.workspaceObject(id), let balloon = open.kind.roundOpenBalloon, let air = open.inflation?.air,
                  let prop = scene.workspaceObject(inner) else { return (false, false, false, 0) }
            return (PropRigidDynamics.isInside(prop, inflatable: open), balloon.shownDentWraps(), balloon.drapes(at: air),
                    balloon.shown.dent.map { $0.result.depth } ?? 0)
        }
        let startFlagged = flagged(), startCrosses = crossesShown()
        lines.append(String(format: "- inside (BX-50): a %.0f mm box fixed in the Normal cavity, %.0f mm clear of the wall; paused, the shown wall crosses it %@, a pause flags it %@",
                            edge * 1000, (best.clearance - 0.7 * best.clearance) * 1000, startCrosses ? "YES" : "no", startFlagged ? "YES" : "no"))
        guard !startFlagged, !startCrosses else {
            failures.append("BX-50: a prop inside the balloon is judged a crossing")
            return lines
        }
        scene.setInflationRate(2e-3, for: id)
        scene.isPaused = false
        // Runs the gas to `target`, then 60 frames more so the last solve lands. False once a pause finds a crossing,
        // which holds physics (BX-23), so the rest cannot run. `pauseAt`: paused at that frame for half a second, as a
        // person stops to look, and resumed. `recorded`: the target is set as an undoable action. `letsGo`: the wall must
        // have let go of a free box (no drape holds it), which then rests inside it, on the wall or in its weight's dent.
        func run(to target: Double, _ label: String, wraps: Bool? = nil, pauseAt: Int? = nil, recorded: Bool = false,
                 letsGo: Bool = false) async throws -> Bool {
            if recorded { scene.edit("调整充气量") { scene.setInflationTarget(target, for: id) } } else { scene.setInflationTarget(target, for: id) }
            var frames = 0, crossed = 0, settle = 0
            var pause = ""
            while frames < 2400, settle < 60 {
                if frames == pauseAt {
                    let air = scene.workspaceObject(id)?.inflation?.air ?? 0
                    scene.isPaused = true
                    scene.recheckPlacementWithoutReuse()
                    let crossing = !scene.placementPenetrationIDs.isEmpty
                    for _ in 0..<60 {
                        scene.advance(by: 1.0 / 120)
                        if crossesShown() { crossed += 1 }
                        try await Task.sleep(for: .milliseconds(8))
                    }
                    scene.isPaused = false
                    pause = String(format: "; paused at frame %d (%.3f L) for 60 frames: flags a crossing %@, resumes %@", frames, air * 1000,
                                   crossing ? "YES" : "no", scene.isPaused ? "NO" : "yes")
                    if crossing || scene.isPaused { failures.append("BX-50: \(label): the pause on the way finds a crossing") }
                }
                scene.advance(by: 1.0 / 120)
                frames += 1
                if scene.workspaceObject(id)?.inflation?.air == target { settle += 1 }
                if crossesShown() { crossed += 1 }
                try await Task.sleep(for: .milliseconds(8))
            }
            if let pauseAt, pause.isEmpty { failures.append("BX-50: \(label): done before frame \(pauseAt), the pause was not tried") }
            let reached = scene.workspaceObject(id)?.inflation?.air ?? 0
            let moved = scene.workspaceObject(inner).map { simd_length($0.position - SIMD3<Float>(frame.world(best.point))) } ?? 0
            let paused = flagged(), state = held(in: scene)
            lines.append(String(format: "- inside, %@: after %d frames the gas is at %.3f L of %.3f L; the box is %.1f mm from where it was placed, inside %@; frames whose shown wall crosses it %d; a pause flags a crossing %@; the shown wall wraps it %@ (draped %@), standing at most %.1f mm off its undented place%@",
                                label, frames, reached * 1000, target * 1000, moved * 1000, state.inside ? "yes" : "NO", crossed, paused ? "YES" : "no",
                                state.wraps ? "yes" : "no", state.draped ? "yes" : "no", state.depth * 1000, pause))
            if reached != target || crossed > 0 || paused || !state.inside || wraps.map({ $0 != state.wraps }) == true
                || letsGo && state.draped {
                failures.append("BX-50: \(label) does not keep the wall around the box")
            }
            return !paused
        }
        // Out to D or P the wall wraps the box; back at Normal it has let go of it.
        guard try await run(to: deflated, "fixed, let out to D", wraps: true),
              try await run(to: normal, "fixed, pumped back to Normal", wraps: false),
              try await run(to: puffed, "fixed, let out to P", wraps: true),
              try await run(to: (puffed + normal) / 2, "fixed, pumped half-way to Normal") else { return lines }

        // Free (BB-D52): the box falls onto the wall's inner side, the wall wraps it where it lies as the gas goes, and lets
        // go of it as the gas comes back. On the way the cross operations a person does with a box in a balloon: a pause,
        // a drag inside the wrapped wall, save and reopen, undo and redo, and a second box pressing from outside.
        scene.setFixed(false, for: inner)
        scene.installActionHistory(photography: PhotoBackground(), panels: WorkspacePanelActions())
        guard try await run(to: deflated, "free, let out to D", wraps: true, pauseAt: 100) else { return lines }

        // Dragged 20 mm sideways inside the wrapped wall, a step each frame as a pointer drag sets it, held there, and let
        // go. A dragged prop may run ahead of the wall (BX-49); let go, the wall catches up with it, and from then on must
        // not cross it, and it ends inside the wall, wrapped.
        if let start = scene.workspaceObject(inner)?.position {
            let side = SIMD3<Float>(frame.rotation.act(SIMD3<Double>(1, 0, 0)))
            var ahead = 0, crossed = 0, caughtUp: Int?
            scene.beginManipulation(for: inner)
            for k in 1...140 {
                scene.setPosition(start + side * (0.02 * Float(Swift.min(k, 80)) / 80), for: inner)
                scene.advance(by: 1.0 / 120)
                if crossesShown() { ahead += 1 }
                try await Task.sleep(for: .milliseconds(8))
            }
            scene.endManipulation(for: inner)
            for k in 1...120 {
                scene.advance(by: 1.0 / 120)
                if crossesShown() {
                    if caughtUp != nil { crossed += 1 }
                } else if caughtUp == nil {
                    caughtUp = k
                }
                try await Task.sleep(for: .milliseconds(8))
            }
            let paused = flagged(), state = held(in: scene)
            let moved = scene.workspaceObject(inner).map { simd_length($0.position - start) } ?? 0
            lines.append(String(format: "- inside, free, at D dragged 20 mm sideways over 80 frames, held 60 frames and let go: the box ran ahead of the shown wall on %d of 140 dragged frames, the wall caught up %@ after letting go; after 120 frames it is %.1f mm from where the drag began, inside %@; frames crossing it since %d; a pause flags a crossing %@; the shown wall wraps it %@",
                                ahead, caughtUp.map { "\($0) frames" } ?? "NOT", moved * 1000, state.inside ? "yes" : "NO", crossed,
                                paused ? "YES" : "no", state.wraps ? "yes" : "no"))
            if caughtUp == nil || crossed > 0 || paused || !state.inside || !state.wraps {
                failures.append("BX-50: a box dragged inside the wrapped wall crosses it or leaves it")
            }
            if paused { return lines }
        }

        // Saved and reopened while the wall wraps the box: the reopened scene shows the saved wall, not the undented one
        // through the box, so nothing is flagged and it runs on from it.
        do {
            let data = try scene.makeDocument(includingCheckpoint: true).encodedJSON()
            let saved = try JSONDecoder().decode(SceneDocument.self, from: data)
            let reopened = SceneState()
            try await reopened.open(saved)
            let wallBytes = saved.checkpoint?.openWalls?.first?.nodes.count ?? 0
            let crossing = crosses(inner, in: reopened), flagged = !reopened.placementPenetrationIDs.isEmpty
            let state = held(in: reopened)
            reopened.isPaused = false
            reopened.setInflationTarget(puffed, for: id)
            var crossed = 0
            for _ in 0..<240 {
                reopened.advance(by: 1.0 / 120)
                if crosses(inner, in: reopened) { crossed += 1 }
                try await Task.sleep(for: .milliseconds(8))
            }
            let air = reopened.workspaceObject(id)?.inflation?.air ?? 0
            let after = held(in: reopened)
            lines.append(String(format: "- inside, free, saved at D (%d bytes, %d of them the wall) and reopened: the shown wall crosses the box %@, a pause flags it %@, the wall wraps it %@, the box inside %@; run on toward P for 240 frames, to %.3f L: frames crossing %d, still inside %@",
                                data.count, wallBytes, crossing ? "YES" : "no", flagged ? "YES" : "no", state.wraps ? "yes" : "no",
                                state.inside ? "yes" : "NO", air * 1000, crossed, after.inside ? "yes" : "NO"))
            if crossing || flagged || !state.wraps || !state.inside || crossed > 0 || !after.inside || reopened.isPaused {
                failures.append("BX-50: a project saved with the wall around the box does not reopen and run as saved")
            }

            // The same file opened with the balloon's package missing (its bookmark leads to a file since deleted), saved
            // again while missing, and relinked to the package: the relinked balloon shows the saved wall round the box,
            // as when the package is found on opening, and runs on from it.
            if let source {
                let missing = try documentMissingPackage(data, objectID: id, scratch: output)
                let waiting = SceneState()
                try await waiting.open(missing)
                let unavailable = waiting.unavailableResources.map(\.id) == [id] && waiting.workspaceObject(id) == nil
                let resaved = try waiting.makeDocument(includingCheckpoint: true).checkpoint?.openWalls
                let kept = resaved != nil && resaved == missing.checkpoint?.openWalls
                try await waiting.relinkResource(id: id, to: source)
                let crossing = crosses(inner, in: waiting), flagged = !waiting.placementPenetrationIDs.isEmpty
                let state = held(in: waiting)
                waiting.isPaused = false
                waiting.setInflationTarget(puffed, for: id)
                var crossed = 0
                for _ in 0..<240 {
                    waiting.advance(by: 1.0 / 120)
                    if crosses(inner, in: waiting) { crossed += 1 }
                    try await Task.sleep(for: .milliseconds(8))
                }
                let air = waiting.workspaceObject(id)?.inflation?.air ?? 0
                let after = held(in: waiting)
                lines.append(String(format: "- inside, free, the same file opened with the balloon's package missing: listed as missing %@, a resave keeps the wall %@; relinked to the package: the shown wall crosses the box %@, a pause flags it %@, the wall wraps it %@, the box inside %@; run on toward P for 240 frames, to %.3f L: frames crossing %d, still inside %@",
                                    unavailable ? "yes" : "NO", kept ? "yes" : "NO", crossing ? "YES" : "no", flagged ? "YES" : "no",
                                    state.wraps ? "yes" : "NO", state.inside ? "yes" : "NO", air * 1000, crossed, after.inside ? "yes" : "NO"))
                if !unavailable || !kept || crossing || flagged || !state.wraps || !state.inside || crossed > 0 || !after.inside
                    || waiting.isPaused {
                    failures.append("BX-50: a project saved with the wall around the box, opened with the package missing and relinked, does not show the saved wall")
                }
            }
        }

        // Pumped back to Normal as an undoable action, then undone to the wrapped wall and redone: each restored state
        // shows the wall it had, around the box, and is not flagged.
        guard try await run(to: normal, "free, pumped back to Normal", recorded: true, letsGo: true),
              let history = scene.sceneHistory else { return lines }
        var restored: [String] = []
        for (step, label) in [(false, "undone"), (true, "redone")] {
            if step { try await history.redo() } else { try await history.undo() }
            let air = scene.workspaceObject(id)?.inflation?.air ?? 0
            let crossing = crossesShown(), flagged = !scene.placementPenetrationIDs.isEmpty, state = held(in: scene)
            restored.append(String(format: "%@ to %.3f L: crosses %@, flagged %@, wraps %@, inside %@", label, air * 1000,
                                   crossing ? "YES" : "no", flagged ? "YES" : "no", state.wraps ? "yes" : "NO", state.inside ? "yes" : "NO"))
            if air != deflated || crossing || flagged || !state.wraps || !state.inside || scene.isPaused {
                failures.append("BX-50: undo or redo across the wrap does not show the wall around the box")
            }
        }
        lines.append("- inside, free, the pump to Normal " + restored.joined(separator: "; "))
        guard try await run(to: normal, "free, pumped back to Normal after the redo", letsGo: true),
              try await run(to: puffed, "free, let out to P", wraps: true),
              try await run(to: (puffed + normal) / 2, "free, pumped half-way to Normal") else { return lines }

        // A second box, fixed, lowered from 2 mm above the wall's top to 10 mm past where it meets the wall, a step each
        // frame, held, and lifted off, with the free box inside: the wall dents under it and still holds the inside box,
        // neither crossing it. The top is the one shown when the press starts; a wall that still wraps the inside box then
        // may let go of it and drop on the way, so the box goes on down until it meets the wall, as a hand pressing does.
        // The wall may also drop after it met it, once the inside box no longer props it up: it then goes on down again.
        if let open = scene.workspaceObject(id), let air = open.inflation?.air, let shown = balloon.contactSurface(air: air) {
            var top = SIMD3<Double>(repeating: -.infinity)
            for face in shown.triangles.indices {
                let t = shown[face]
                for p in [t.a, t.b, t.c] where p.y > top.y { top = p }
            }
            let topWorld = SIMD3<Float>(frame.world(top))
            let presser = scene.add(.box)
            scene.setSize(SIMD3(repeating: 0.1), for: presser)
            scene.setFixed(true, for: presser)
            // 0.1 mm a frame, at most 60 mm down while it has not met the wall (it first crosses the shown wall); then held
            // until the dent has caught up with it (a solve may take its whole second), at most 600 frames. Clear of the
            // wall but not in the dent shown, the wall has dropped away from it: it goes on down, up to three times.
            // The free box inside presses as a body or with its load; the fixed box with neither.
            func dentHoldsPresser() -> Bool {
                balloon.shown.dent?.result.obstacles.contains { $0.body == nil && $0.load == .zero } ?? false
            }
            var ahead = 0, crossedInside = 0, frames = 0, heldFrames = 0, again = 0
            var depth: Float = -0.002, met: Float?, firstMet: Float?, limit: Float = 0.060
            scene.beginManipulation(for: presser)
            while heldFrames < 600 {
                let goal = met.map { $0 + 0.010 } ?? limit
                depth = Swift.min(depth + 0.0001, goal)
                scene.setPosition(topWorld + SIMD3(0, 0.05 - depth, 0), for: presser)
                scene.advance(by: 1.0 / 120)
                frames += 1
                let pressing = crosses(presser, in: scene)
                if pressing {
                    ahead += 1
                    if met == nil { met = depth }
                    if firstMet == nil { firstMet = depth }
                }
                if crossesShown() { crossedInside += 1 }
                try await Task.sleep(for: .milliseconds(8))
                guard depth >= goal else { continue }
                if !pressing {
                    if dentHoldsPresser() || met == nil || again == 3 { break }
                    again += 1
                    met = nil
                    limit = depth + 0.060
                    continue
                }
                heldFrames += 1
            }
            scene.endManipulation(for: presser)
            let pressedClear = !crosses(presser, in: scene) && !crossesShown(), paused = flagged(), state = held(in: scene)
            let dented = balloon.shown.dent?.result.obstacles.count ?? 0, holdsPresser = dentHoldsPresser()
            scene.removeObjectsFromScene([presser])
            for _ in 0..<60 {
                scene.advance(by: 1.0 / 120)
                if crossesShown() { crossedInside += 1 }
                try await Task.sleep(for: .milliseconds(8))
            }
            let after = held(in: scene)
            var meeting = firstMet.map { String(format: "met the wall %.1f mm below the top shown at the start", $0 * 1000) }
                ?? "did NOT meet the wall within 60 mm of the top shown at the start"
            if again > 0 {
                meeting += String(format: ", the wall dropped away from it %d times and it met it again at last %@", again,
                                  met.map { String(format: "%.1f mm below that top", $0 * 1000) } ?? "NOT within 60 mm")
            }
            lines.append(String(format: "- inside, free, at %.3f L a fixed 100 mm box lowered 0.1 mm a frame from 2 mm above the top to 10 mm past where it meets the wall, and held: it %@; it ran ahead of the shown wall on %d frames, the wall caught up after %d frames; both boxes then clear of the wall %@, the dent made for %d props, the pressing box among them %@, a pause flags a crossing %@, the free box inside %@; frames crossing the free box %d; lifted off, the box is still inside %@",
                                air * 1000, meeting, ahead, frames, pressedClear ? "yes" : "NO", dented, holdsPresser ? "yes" : "NO",
                                paused ? "YES" : "no", state.inside ? "yes" : "NO", crossedInside, after.inside ? "yes" : "NO"))
            if !pressedClear || paused || !state.inside || crossedInside > 0 || !after.inside || !holdsPresser {
                failures.append("BX-50: a box pressed on the wall from outside upsets the box inside")
            }
        }
        return lines
    }

    /// The point of the cavity farthest from `wall` (the balloon's frame), among points set in from its faces (which
    /// face out): one no nearer any other part of the wall than to its own face is inside. (The wall is a sheet open at
    /// the mouth, so it reports distances, not containment.)
    private static func cavity(of wall: ImportedRigidContact) -> (point: SIMD3<Double>, clearance: Double) {
        var best = (point: SIMD3<Double>.zero, clearance: 0.0)
        for face in stride(from: 0, to: wall.triangles.count, by: 7) {
            let t = wall[face]
            let outward = simd_normalize(simd_cross(t.b - t.a, t.c - t.a))
            for depth in [0.02, 0.04, 0.06, 0.09, 0.12] {
                let p = (t.a + t.b + t.c) / 3 - depth * outward
                guard let hit = wall.sphereContact(at: p, radius: 0.2) else { continue }
                let distance = 0.2 - hit.depth
                if distance >= 0.8 * depth, distance > best.clearance { best = (p, distance) }
            }
        }
        return best
    }

    /// BX-50 with an imported mesh prop (a closed USDZ given to the check, such as a torus): fitted in the Normal cavity
    /// where the box stood, held there, then free. Each time the gas is let out to D, where the wall must wrap it, and
    /// pumped back to Normal, where it must have let go; free, it first falls onto the wall's inner side, and the project
    /// is saved and reopened at D. No frame's shown wall may cross it, no pause may find a crossing, and it stays inside.
    private static func checkInsideMesh(scene: SceneState, balloon: OpenBalloon, id: UUID, model url: URL,
                                        failures: inout [String]) async throws -> [String] {
        var lines: [String] = []
        let normal = balloon.air(at: .normal), deflated = balloon.air(at: .deflated)
        scene.isPaused = true
        scene.removeObjectsFromScene(Set(scene.objects.filter { $0.id != id }.map(\.id)))
        scene.setInflationTarget(normal, for: id)
        guard let open = scene.workspaceObject(id), let wall = balloon.contactSurface(air: normal) else {
            failures.append("the inside mesh scene did not start")
            return lines
        }
        let frame = MembranePose(open)
        let best = cavity(of: wall)
        let prop = try await scene.importModel(from: url)
        guard let placed = scene.workspaceObject(prop), case .imported(let model) = placed.kind, best.clearance > 0.01,
              let triangles = model.rigidContact?.triangles.count else {
            failures.append("BX-50: no room inside the Normal wall for the mesh, or the mesh has no contact surface")
            return lines
        }
        // Its bounds' half-diagonal 0.7 of the clearance, as the box's.
        scene.setScale(model.scale * Float(0.7 * best.clearance) / (simd_length(placed.size) / 2), for: prop)
        scene.setFixed(true, for: prop)
        let place = SIMD3<Float>(frame.world(best.point))
        scene.setPosition(place, for: prop)
        let size = scene.workspaceObject(prop)?.size ?? .zero
        func crosses(in other: SceneState? = nil) -> Bool {
            let current = other ?? scene
            guard let open = current.workspaceObject(id), let air = open.inflation?.air, let object = current.workspaceObject(prop),
                  let shown = open.kind.roundOpenBalloon?.contactSurface(air: air),
                  let shape = PropRigidDynamics.finitePlacementMesh(for: object) else { return true }
            let pose = MembranePose(object), frame = MembranePose(open)
            return shown.hasPlacementPenetration(with: shape, obstacleOrigin: frame.local(pose.origin),
                                                 obstacleRotation: frame.rotation.inverse * pose.rotation)
        }
        func flagged() -> Bool {
            let wasPaused = scene.isPaused
            scene.isPaused = true
            scene.recheckPlacementWithoutReuse()
            let crossing = !scene.placementPenetrationIDs.isEmpty
            scene.isPaused = wasPaused
            return crossing
        }
        let startCrosses = crosses(), startFlagged = flagged()
        lines.append(String(format: "- inside, mesh (BX-50): %@, %d triangles, %.0f × %.0f × %.0f mm, fixed in the Normal cavity; paused, the shown wall crosses it %@, a pause flags it %@",
                            url.lastPathComponent, triangles, size.x * 1000, size.y * 1000, size.z * 1000,
                            startCrosses ? "YES" : "no", startFlagged ? "YES" : "no"))
        guard !startCrosses, !startFlagged else {
            failures.append("BX-50: a mesh prop inside the balloon is judged a crossing")
            return lines
        }
        scene.setInflationRate(2e-3, for: id)
        scene.isPaused = false
        var drapes: [Double] = []
        // Runs the gas to `target` (none: `frames` frames at the gas it has), then 60 frames more so the last solve lands.
        // False once a pause finds a crossing.
        @MainActor
        func run(to target: Double?, _ label: String, frames limit: Int = 2400, wraps: Bool? = nil, letsGo: Bool = false)
            async throws -> Bool {
            if let target { scene.setInflationTarget(target, for: id) }
            var frames = 0, crossed = 0, settle = 0
            var revision = balloon.shown.revision
            var costs: [Double] = []
            while frames < limit, target == nil || settle < 60 {
                let began = Date()
                scene.advance(by: 1.0 / 120)
                costs.append(Date().timeIntervalSince(began))
                frames += 1
                if let target, scene.workspaceObject(id)?.inflation?.air == target { settle += 1 }
                if crosses() { crossed += 1 }
                let shown = balloon.shown
                if shown.revision != revision {
                    revision = shown.revision
                    if let dent = shown.dent, dent.draped { drapes.append(dent.seconds) }
                }
                try await Task.sleep(for: .milliseconds(8))
            }
            let air = scene.workspaceObject(id)?.inflation?.air ?? 0
            let paused = flagged()
            let object = scene.workspaceObject(prop)
            let inside: Bool
            if let object {
                let currentBalloon = if let current = scene.workspaceObject(id) { current } else { open }
                inside = PropRigidDynamics.isInside(object, inflatable: currentBalloon)
            } else {
                inside = false
            }
            let wrapped = balloon.shownDentWraps(), draped = balloon.drapes(at: air)
            let moved = object.map { simd_length($0.position - place) } ?? 0
            lines.append(String(format: "- inside, mesh, %@: after %d frames the gas is at %.3f L; the mesh is %.1f mm from where it was placed, inside %@; frames whose shown wall crosses it %d; a pause flags a crossing %@; the shown wall wraps it %@ (draped %@), standing at most %.1f mm off its undented place; main-actor time of a frame %@",
                                label, frames, air * 1000, moved * 1000, inside ? "yes" : "NO", crossed, paused ? "YES" : "no",
                                wrapped ? "yes" : "no", draped ? "yes" : "no", (balloon.shown.dent?.result.depth ?? 0) * 1000,
                                costSummary(costs)))
            if target.map({ air != $0 }) == true || crossed > 0 || paused || !inside || wraps.map({ $0 != wrapped }) == true
                || letsGo && draped {
                failures.append("BX-50: mesh, \(label) does not keep the wall around the mesh")
            }
            return !paused
        }
        guard try await run(to: deflated, "fixed, let out to D", wraps: true),
              try await run(to: normal, "fixed, pumped back to Normal", wraps: false) else { return lines }
        scene.setFixed(false, for: prop)
        guard try await run(to: nil, "free at Normal, 240 frames to fall onto the wall", frames: 240),
              try await run(to: deflated, "free, let out to D", wraps: true) else { return lines }

        // Saved and reopened while the wall wraps the mesh, as for the box: the reopened scene shows the saved wall round
        // the mesh, nothing is flagged, and it runs on toward P from there.
        let data = try scene.makeDocument(includingCheckpoint: true).encodedJSON()
        let reopened = SceneState()
        try await reopened.open(try JSONDecoder().decode(SceneDocument.self, from: data))
        let reopenedCrosses = crosses(in: reopened), reopenedFlagged = !reopened.placementPenetrationIDs.isEmpty
        let reopenedWraps = reopened.workspaceObject(id)?.kind.roundOpenBalloon?.shownDentWraps() ?? false
        func insideReopened() -> Bool {
            guard let object = reopened.workspaceObject(prop), let open = reopened.workspaceObject(id) else { return false }
            return PropRigidDynamics.isInside(object, inflatable: open)
        }
        let reopenedInside = insideReopened()
        reopened.isPaused = false
        reopened.setInflationTarget(balloon.air(at: .puffed), for: id)
        var reopenedCrossed = 0
        for _ in 0..<240 {
            reopened.advance(by: 1.0 / 120)
            if crosses(in: reopened) { reopenedCrossed += 1 }
            try await Task.sleep(for: .milliseconds(8))
        }
        let reopenedAir = reopened.workspaceObject(id)?.inflation?.air ?? 0
        let stillInside = insideReopened()
        lines.append(String(format: "- inside, mesh, free, saved at D (%d bytes) and reopened: the shown wall crosses it %@, a pause flags it %@, the wall wraps it %@, the mesh inside %@; run on toward P for 240 frames, to %.3f L: frames crossing %d, still inside %@",
                            data.count, reopenedCrosses ? "YES" : "no", reopenedFlagged ? "YES" : "no", reopenedWraps ? "yes" : "NO",
                            reopenedInside ? "yes" : "NO", reopenedAir * 1000, reopenedCrossed, stillInside ? "yes" : "NO"))
        if reopenedCrosses || reopenedFlagged || !reopenedWraps || !reopenedInside || reopenedCrossed > 0 || !stillInside
            || reopened.isPaused {
            failures.append("BX-50: a project saved with the wall around the mesh does not reopen and run as saved")
        }

        guard try await run(to: normal, "free, pumped back to Normal", letsGo: true) else { return lines }
        let sorted = drapes.sorted()
        if !sorted.isEmpty {
            lines.append(String(format: "- inside, mesh: %d drapes shown, each with its solve tried first %.0f ms median, %.0f ms longest",
                                sorted.count, sorted[sorted.count / 2] * 1000, sorted.last! * 1000))
        }
        return lines
    }

    /// The saved project `data` with the package of object `objectID` missing, as when the file is moved to another Mac:
    /// its bookmark leads to a file of the same name, since deleted, under `scratch`; its name and fingerprint stay.
    private static func documentMissingPackage(_ data: Data, objectID: UUID, scratch: URL) throws -> SceneDocument {
        func bookmark(_ resource: Any?) -> String? { (resource as? [String: Any])?["bookmark"] as? String }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let objects = json["objects"] as? [[String: Any]],
              let resource = objects.first(where: { ($0["id"] as? String) == objectID.uuidString })?["resource"] as? [String: Any],
              let filename = resource["filename"] as? String, let original = bookmark(resource)
        else { throw PhotoCheckError("the saved project has no package for the balloon") }
        let folder = scratch.appendingPathComponent("missing-package", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(filename)
        try Data().write(to: file)
        let stale = try SceneDocument.Resource.capture(file, sha256: resource["sha256"] as? String)
        try FileManager.default.removeItem(at: file)
        guard let replacement = bookmark(try JSONSerialization.jsonObject(with: JSONEncoder().encode(stale))) else {
            throw PhotoCheckError("no bookmark for the missing package")
        }
        // Only the bookmark's text changes, so every other value reads back exactly (the encoder escapes slashes).
        func escaped(_ text: String) -> String { text.replacingOccurrences(of: "/", with: "\\/") }
        let text = String(decoding: data, as: UTF8.self)
        guard text.contains(escaped(original)) else { throw PhotoCheckError("the saved bookmark was not found") }
        let moved = text.replacingOccurrences(of: escaped(original), with: escaped(replacement))
        return try JSONDecoder().decode(SceneDocument.self, from: Data(moved.utf8))
    }

    /// Main-actor times of running frames, sorted or not.
    private static func costSummary(_ costs: [Double]) -> String {
        let costs = costs.isEmpty ? [0] : costs.sorted()
        return String(format: "mean %.2f ms, 95%% %.2f ms, worst %.2f ms", costs.reduce(0, +) / Double(costs.count) * 1000,
                      costs[costs.count * 95 / 100] * 1000, costs.last! * 1000)
    }

    /// A wall that dents (BB-D36), with the same 0.7 m box fixed over the Normal top while running: pressed in 2 mm a step
    /// to 10 mm with the gas held at Normal, the dent deepens, the gas's volume falls and its pressure rises, and a pause
    /// finds no crossing; moved away, the undented wall comes back exactly; held above the top while the gas rises toward
    /// MAX, the wall dents under it instead of the gas stopping. Draws the pressed section and the viewport.
    private static func checkDent(scene: SceneState, balloon: OpenBalloon, id: UUID, box: UUID,
                                  boxAt: (Float) -> SIMD3<Float>, wallTop: Float, output: URL,
                                  failures: inout [String]) async throws -> [String] {
        var lines: [String] = []
        let normal = balloon.air(at: .normal), maxAir = balloon.air(at: .max)
        guard let open = scene.workspaceObject(id), let before = balloon.mesh(air: normal),
              let maxWall = balloon.contactSurface(air: maxAir) else {
            failures.append("the dent scene did not start")
            return lines
        }
        let frame = MembranePose(open)
        var costs: [Double] = []
        // Runs frames until the dent shown is the one solved for the box where it is now at the published gas (or, with
        // `clear`, until the wall is shown undented); returns the frames taken.
        func settle(clear: Bool = false) async throws -> Int {
            let place = scene.workspaceObject(box).map { balloon.membranePoint(frame.local(SIMD3<Double>($0.position))) }
            for count in 1...600 {
                let begin = Date()
                scene.advance(by: 1.0 / 120)
                costs.append(Date().timeIntervalSince(begin))
                try await Task.sleep(for: .milliseconds(8))
                guard let shown = balloon.shown.dent else {
                    if clear { return count }
                    continue
                }
                guard !clear, shown.air == scene.workspaceObject(id)?.inflation?.air, let first = shown.result.obstacles.first,
                      case .box(let centre, _, _) = first.shape, let place, simd_length(centre - place) < 1e-7 else { continue }
                return count
            }
            return 600
        }
        func crossing() -> Bool {
            scene.isPaused = true
            scene.recheckPlacementWithoutReuse()
            let crossed = !scene.placementPenetrationIDs.isEmpty
            scene.isPaused = false
            return crossed
        }
        // Whether the box where it is now crosses the wall the scene shows (the rigid step's and the pause check's).
        func boxCrossesShownWall() -> Bool {
            guard let open = scene.workspaceObject(id), let air = open.inflation?.air, let prop = scene.workspaceObject(box),
                  let wall = balloon.contactSurface(air: air), let shape = PropRigidDynamics.finitePlacementMesh(for: prop)
            else { return false }
            let pose = MembranePose(prop)
            return wall.hasPlacementPenetration(with: shape, obstacleOrigin: frame.local(pose.origin),
                                                obstacleRotation: frame.rotation.inverse * pose.rotation)
        }
        // Dents shown per second from the first to the last, and the solve times in milliseconds (median, worst; the
        // dent solve's own median).
        func rate(_ times: [Date]) -> Double {
            guard let first = times.first, let last = times.last, times.count > 1 else { return 0 }
            return Double(times.count - 1) / last.timeIntervalSince(first)
        }
        // With `-DDENT_PROFILE`: where the background solver spent its time since the last call.
        func profile() -> String {
            #if DENT_PROFILE
            let p = takeDentProfile()
            return "; profile " + p.keys.sorted().map { key in
                ["runs", "iterations", "retries"].contains(key) || key.hasPrefix("start")
                    ? "\(key) \(Int(p[key]!))" : String(format: "%@ %.0f ms", key, p[key]! * 1000)
            }.joined(separator: ", ")
            #else
            return ""
            #endif
        }
        func solveSummary(_ dents: [OpenBalloon.Dent]) -> String {
            guard !dents.isEmpty else { return "none" }
            let total = dents.map(\.seconds).sorted(), own = dents.map(\.solveSeconds).sorted()
            let iterations = dents.map { Double($0.result.iterations) }.sorted()
            return String(format: "%.0f ms median, %.0f ms worst (the solve itself %.0f ms median, %.0f iterations median; regions of %d–%d nodes)",
                          total[total.count / 2] * 1000, total.last! * 1000, own[own.count / 2] * 1000,
                          iterations[iterations.count / 2], dents.map(\.result.regionNodes).min()!,
                          dents.map(\.result.regionNodes).max()!)
        }
        // A shown dent against the same gas and props solved afresh from the undented wall, far tighter (BX-34: the
        // speed must not cost the pressure rise). Paused, so no solve runs beside it.
        func reference(_ dent: OpenBalloon.Dent?) -> String {
            guard let dent else { return "; no dent to check against a fresh solve" }
            let wasPaused = scene.isPaused
            scene.isPaused = true
            defer { scene.isPaused = wasPaused }
            guard let full = balloon.referenceDent(for: dent) else { return "; the fresh solve found no dent" }
            let r = dent.result
            let rise = r.pressure - r.basePressure, fullRise = full.pressure - full.basePressure
            return String(format: "; against a fresh solve from the undented wall: rise %+.2f vs %+.2f Pa, dent %.3f vs %.3f mm, gas %+.3f vs %+.3f mL",
                          rise, fullRise, r.depth * 1000, full.depth * 1000, (r.volume - r.baseVolume) * 1e6,
                          (full.volume - full.baseVolume) * 1e6)
        }

        // How a dent holds besides its prop: bent over on its free neck (BX-53), the floor taking some of it (BB-D49).
        func holding(_ result: ShellDent.Dent) -> String {
            guard result.loose || result.floorPush > 0 else { return "" }
            return String(format: " (%@the floor taking %.1f N)", result.loose ? "bent over on its neck, " : "", result.floorPush)
        }
        // Pressed in 2 mm a step while the gas holds at Normal, up to 10 mm or until the wall takes no further dent
        // (one that would fold it through itself).
        scene.isPaused = false
        var steps: [String] = []
        var waits: [Int] = []
        var pressed: OpenBalloon.Dent?
        var pressedDepth: Float = 0
        var refused: Float?
        for step in 1...5 {
            let depth = Float(step) * 0.002
            scene.setPosition(boxAt(wallTop - depth), for: box)
            let wait = try await settle()
            waits.append(wait)
            guard wait < 600, let dent = balloon.shown.dent, dent.air == normal else {
                refused = depth
                break
            }
            pressed = dent
            pressedDepth = depth
            steps.append(String(format: "%.0f mm: dent %.2f mm%@, %+.0f Pa, %+.1f mL, gap %.3f mm, %d iterations, %.0f ms", depth * 1000,
                                dent.result.depth * 1000, holding(dent.result),
                                dent.result.pressure - dent.result.basePressure,
                                (dent.result.volume - dent.result.baseVolume) * 1e6, dent.result.gap * 1000, dent.result.iterations,
                                dent.seconds * 1000))
        }
        let pressCosts = costs
        // Pressed past it, the wall is shown without a dent and the box crosses it (BX-49): a pause flags the crossing
        // (BX-23). Backed to the last depth, it dents again.
        var refusal = ""
        if let refused {
            let flagged = crossing()
            refusal = String(format: "; at %.0f mm the wall takes no further dent: a pause flags the crossing %@",
                             refused * 1000, flagged ? "yes" : "NO")
            if !flagged { failures.append("a prop pressed past the dent the wall takes is not flagged") }
            scene.setPosition(boxAt(wallTop - pressedDepth), for: box)
            scene.isPaused = false
            _ = try await settle()
        }
        let boxBottom = wallTop - pressedDepth
        let contactTop = pressed.map { Float($0.contact.nodes[0].bounds.upper.y) + open.position.y } ?? .infinity
        let drawnTop = (balloon.mesh(air: normal)?.positions.map(\.y).max() ?? .infinity) + open.position.y
        let pressedClear = !crossing()
        lines.append("- running, the fixed box pressed into the Normal top 2 mm a step with the gas at Normal (BB-D36): " +
                     steps.joined(separator: "; ") + refusal)
        lines.append(String(format: "- at %.0f mm the dented contact wall's top is %.3f mm and the drawn wall's %.3f mm below the box; pause found no crossing %@; frames until each dent was shown %@; main-actor time per frame %@",
                            pressedDepth * 1000, (boxBottom - contactTop) * 1000, (boxBottom - drawnTop) * 1000, pressedClear ? "yes" : "NO",
                            waits.map(String.init).joined(separator: ", "), costSummary(pressCosts)) + reference(pressed))
        // Held only at its lip (BX-53) the balloon tips as the box pushes it, staying against it: the wall moves at least
        // as far as the box went in, while the gas may rise or fall a little as the shape changes.
        if steps.count < 2 || !pressedClear || contactTop > boxBottom || drawnTop > boxBottom
            || (pressed?.result.depth ?? 0) < Double(pressedDepth) * 0.8 {
            failures.append("a fixed prop pressed into the wall does not dent it cleanly")
        }

        // Moved aside while paused: the dent is drawn until the scene runs (a paused wall does not change), and the
        // viewport shows it; running, the wall comes back undented.
        scene.isPaused = true
        scene.setPosition(boxAt(wallTop + 0.5) + [2, 0, 0], for: box)
        if let pressed {
            try drawDentSection(undented: before, dented: pressed.mesh, plane: boxAt(0).z - open.position.z,
                                boxBottom: boxBottom - open.position.y, to: output.appending(path: "dent-section.png"))
        }
        let shots = output.appending(path: "dent")
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        _ = try await SceneViewport.captureRoundOpenOffscreen(state: scene, id: id, airs: [normal], output: shots)
        scene.isPaused = false
        let clearFrames = try await settle(clear: true)
        let after = balloon.mesh(air: normal)
        let recovery = after.map { mesh in
            zip(mesh.positions, before.positions).reduce(Float(0)) { Swift.max($0, simd_length($1.0 - $1.1)) }
        } ?? .infinity
        lines.append(String(format: "- the box moved away: the undented wall was shown after %d frames; drawn vertices off the contact-free wall by at most %.6f mm; dent-section.png, dent/round-open-viewport-0.png",
                            clearFrames, recovery * 1000))
        if balloon.shown.dent != nil || after?.positions.count != before.positions.count || recovery > 1e-6 {
            failures.append("the wall does not come back undented")
        }

        // Pressed deeper with the gas at Normal (BB-D49): the balloon bends over on its free neck (BX-53) and rests on the
        // floor rather than letting the box through. Each depth from the last one's
        // dent, until the wall takes no dent there (a pause then flags the crossing, BX-23).
        let floorY = -open.position.y
        var deepSteps: [String] = [], deepest: (depth: Float, dent: OpenBalloon.Dent)?, deepRefused: Float?
        var deepCrossed: Float?, deepUnder: Float?, deepEnd = ""
        let deepCosts = costs.count
        scene.isPaused = false
        for depth in [Float(0.02), 0.04, 0.06, 0.08, 0.1, 0.12, 0.16, 0.2] {
            scene.setPosition(boxAt(wallTop - depth), for: box)
            let wait = try await settle()
            guard wait < 600, let dent = balloon.shown.dent, dent.air == normal else {
                deepRefused = depth
                break
            }
            deepest = (depth, dent)
            let crosses = boxCrossesShownWall()
            let lowest = (dent.mesh.positions.map(\.y).min() ?? 0) - floorY
            if lowest < 0 { deepUnder = deepUnder ?? depth }
            deepSteps.append(String(format: "%.0f mm: dent %.1f mm%@, the box takes %.1f N, %+.0f Pa, %d iterations%@, lowest drawn point %.1f mm above the floor, %d frames%@",
                                    depth * 1000, dent.result.depth * 1000, holding(dent.result),
                                    simd_length(dent.result.forces.reduce(.zero, +)), dent.result.pressure - dent.result.basePressure,
                                    dent.result.iterations, dent.result.converged ? "" : " (time limit)", lowest * 1000, wait,
                                    crosses ? ", crosses the box" : ""))
            // Beyond what the neck-held dent and bending over reach (no self-contact), a shown dent may still cross the
            // box; as for any crossing left past the model's range (BB-D46), a pause must flag it (BX-23). The flag then
            // holds physics, so the deeper steps end here.
            if crosses {
                deepCrossed = depth
                let flagged = crossing()
                deepEnd = String(format: "; from %.0f mm the shown dent crosses the box: a pause flags it %@", depth * 1000,
                                 flagged ? "yes" : "NO")
                if !flagged { failures.append("a deep press whose shown dent crosses the box is not flagged") }
                break
            }
        }
        if deepCrossed == nil, let deepRefused {
            let flagged = crossing()
            deepEnd = String(format: "; at %.0f mm the wall takes no dent: a pause flags the crossing %@", deepRefused * 1000,
                             flagged ? "yes" : "NO")
            if !flagged { failures.append("a prop pressed past the deepest dent is not flagged") }
        }
        if let deepest, let undented = balloon.undentedMesh(air: normal) {
            // Across the way the balloon leans, through the box's centre.
            var lean = SIMD2<Float>.zero
            for (p, q) in zip(deepest.dent.mesh.positions, undented.positions) { lean += SIMD2(p.x - q.x, p.z - q.z) }
            let across = simd_length(lean) > 1e-6 ? simd_normalize(lean) : SIMD2<Float>(1, 0)
            try drawDentSection(undented: undented, dented: deepest.dent.mesh, x: boxAt(0).x - open.position.x,
                                plane: boxAt(0).z - open.position.z, across: across,
                                boxBottom: wallTop - deepest.depth - open.position.y, floor: floorY,
                                to: output.appending(path: "dent-deep-section.png"))
        }
        lines.append("- pressed deeper with the gas at Normal (BB-D49): " + (deepSteps.isEmpty ? "no deeper dent" : deepSteps.joined(separator: "; "))
                     + deepEnd + "; main-actor time per frame " + costSummary(Array(costs.dropFirst(deepCosts))) + "; dent-deep-section.png")
        // The solve keeps the wall over the floor, and so must the wall drawn from it, between its nodes too.
        if let deepUnder {
            failures.append(String(format: "pressed %.0f mm deep, the drawn wall goes under the floor", deepUnder * 1000))
        }
        // A crossing a pause found holds physics (BX-23) until the box is moved off it.
        scene.isPaused = true
        scene.setPosition(boxAt(wallTop + 0.5) + [2, 0, 0], for: box)
        scene.isPaused = false
        _ = try await settle(clear: true)

        // Dragged into the top with the gas held at Normal: the fixed box moves down 10 mm/s from 2 mm above the top to
        // the depth pressed above (at most 8 mm), set every frame as a pointer drag sets it. Each dent is solved for the
        // box where it was when its solve began, so between dents the box may run ahead of the shown wall.
        let dragDepth = Swift.min(pressedDepth, 0.008)
        if dragDepth > 0 {
            scene.setPosition(boxAt(wallTop + 0.002), for: box)
            _ = try await settle(clear: true)
            _ = profile()
            costs.removeAll()
            var revision = balloon.shown.revision
            var times: [Date] = [], dents: [OpenBalloon.Dent] = []
            var frames = 0, ahead = 0
            scene.beginManipulation(for: box)
            let began = Date()
            while true {
                let depth = Swift.min(-0.002 + 0.01 * Float(Date().timeIntervalSince(began)), dragDepth)
                scene.setPosition(boxAt(wallTop - depth), for: box)
                let begin = Date()
                scene.advance(by: 1.0 / 120)
                costs.append(Date().timeIntervalSince(begin))
                frames += 1
                let shown = balloon.shown
                if shown.revision != revision, let dent = shown.dent {
                    times.append(Date())
                    dents.append(dent)
                }
                revision = shown.revision
                if boxCrossesShownWall() { ahead += 1 }
                if depth >= dragDepth { break }
                try await Task.sleep(for: .milliseconds(8))
            }
            scene.endManipulation(for: box)
            let dragCosts = costs
            let dragProfile = profile()
            let settled = try await settle()
            let dragClear = !crossing()
            lines.append(String(format: "- dragged down at 10 mm/s from 2 mm above the Normal top to %.0f mm into it with the gas at Normal (BX-34): %d dents shown over %d frames, %.1f per second; each %@; the box ran ahead of the shown wall on %d frames; settled after %d frames, pause found no crossing %@; main-actor time per frame %@",
                                dragDepth * 1000, dents.count, frames, rate(times), solveSummary(dents), ahead, settled,
                                dragClear ? "yes" : "NO", costSummary(dragCosts)) + reference(balloon.shown.dent) + dragProfile)
            if dents.count < 2 || settled >= 600 || !dragClear { failures.append("a fixed prop dragged into the wall does not dent it") }
        }

        // Fixed over the top while the gas rises toward MAX: the wall dents under it, and the gas reaches MAX (BX-49).
        // Pressed further the balloon bends over on its free neck (BX-53); a wall shown without a dent and crossing the box
        // is flagged on pause (BX-23).
        let rise = Float(maxWall.nodes[0].bounds.upper.y) + open.position.y - wallTop
        let clearance = Swift.min(Float(0.02), rise / 2)
        scene.setPosition(boxAt(wallTop + clearance), for: box)
        scene.setInflationRate(5e-3, for: id)
        scene.setInflationTarget(maxAir, for: id)
        costs.removeAll()
        _ = profile()
        var frames = 0, crossed = 0
        var revision = balloon.shown.revision
        var solves: [Double] = []
        var risingTimes: [Date] = [], risingDents: [OpenBalloon.Dent] = []
        // Every gas published is a new wall shown, dented or not (BX-49); `held` times those from the first dent to the
        // first gas after it that is not a dent the wall holds (the wall shown undented).
        var published: [Date] = [], held: [Date] = [], heldUntil: Double?
        var lastAir = scene.workspaceObject(id)?.inflation?.air
        while frames < 1800, scene.workspaceObject(id)?.inflation?.air != maxAir {
            let begin = Date()
            scene.advance(by: 1.0 / 120)
            costs.append(Date().timeIntervalSince(begin))
            frames += 1
            if boxCrossesShownWall() { crossed += 1 }
            let shown = balloon.shown
            if shown.revision != revision, let dent = shown.dent {
                solves.append(dent.seconds)
                risingTimes.append(Date())
                risingDents.append(dent)
            }
            revision = shown.revision
            if let air = scene.workspaceObject(id)?.inflation?.air, air != lastAir {
                published.append(Date())
                lastAir = air
                if heldUntil == nil {
                    if let dent = shown.dent, dent.air == air {
                        held.append(Date())
                    } else if !held.isEmpty {
                        heldUntil = air
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        let risingProfile = profile()
        // At MAX, a dent the time limit cut short (a balloon bending over on its neck takes several solves) goes on
        // settling while the scene runs (BB-D49), until one settles or none follows for 2 s.
        var settling = 0, settlingCrossed = 0, quiet = 0
        while settling < 1200, quiet < 240, let shown = balloon.shown.dent, !shown.result.converged {
            let before = balloon.shown.revision
            scene.advance(by: 1.0 / 120)
            settling += 1
            if boxCrossesShownWall() { settlingCrossed += 1 }
            quiet = balloon.shown.revision == before ? quiet + 1 : 0
            try await Task.sleep(for: .milliseconds(8))
        }
        let reached = scene.workspaceObject(id)?.inflation?.air ?? 0
        let dent = balloon.shown.dent.flatMap { $0.air == reached ? $0 : nil }
        if let dent, let undented = balloon.undentedMesh(air: reached) {
            try drawDentSection(undented: undented, dented: dent.mesh, plane: boxAt(0).z - open.position.z,
                                boxBottom: wallTop + clearance - open.position.y, floor: -open.position.y,
                                to: output.appending(path: "dent-rising-section.png"))
        }
        let endCrosses = boxCrossesShownWall()
        let risingClear = !crossing()
        let risingCosts = costs
        // A crossing found by the pause holds physics (BX-23) until the box is moved off it.
        scene.setPosition(boxAt(wallTop + 0.5), for: box)
        scene.isPaused = false
        // A solve still running for the box where it was is let go when it lands.
        for _ in 0..<240 where balloon.shown.dent != nil {
            scene.advance(by: 1.0 / 120)
            try await Task.sleep(for: .milliseconds(8))
        }
        let released = balloon.shown.dent == nil
        let push = dent.map { simd_length($0.result.forces.reduce(.zero, +)) } ?? 0
        let undentedTop = (balloon.undentedMesh(air: reached)?.positions.map(\.y).max() ?? 0) + open.position.y
        solves.sort()
        lines.append(String(format: "- running at 5 L/s toward MAX (its top %.1f mm above Normal's) with the fixed box %.1f mm above the Normal top: after %d frames the gas is at %.3f L of %.3f L; the undented wall would reach %.1f mm into the box, the wall is dented %.2f mm under it%@, which takes %.1f N, at gauge %.0f Pa (%+.0f Pa on the undented wall)%@; frames crossing the wall %d, then %d frames settling at MAX%@, crossing it on %d; pause found no crossing %@; lifted away, the dent let go %@; %d dents shown, solved in %.0f ms median, %.0f ms worst; main-actor time per frame %@; dent-rising-section.png",
                            rise * 1000, clearance * 1000, frames, reached * 1000, maxAir * 1000,
                            (undentedTop - wallTop - clearance) * 1000, (dent?.result.depth ?? 0) * 1000,
                            dent.map { holding($0.result) } ?? "", push,
                            dent?.result.pressure ?? 0, (dent?.result.pressure ?? 0) - (dent?.result.basePressure ?? 0),
                            dent.map { $0.result.converged ? "" : " (time limit)" } ?? "", crossed, settling,
                            dent?.result.converged == true ? " until it settled" : "", settlingCrossed,
                            risingClear ? "yes" : "no", released ? "yes" : "NO", solves.count,
                            (solves.isEmpty ? 0 : solves[solves.count / 2]) * 1000, (solves.last ?? 0) * 1000, costSummary(risingCosts)))
        // Near where the balloon bends over, a fresh solve from the undented wall, which drives the box in all at once,
        // may find no dent the pumped wall reached; a dent from mid-way is then compared instead.
        var risingReference = reference(dent)
        if risingReference.hasSuffix("found no dent"), risingDents.count > 2 {
            let midway = risingDents[risingDents.count / 2]
            risingReference = String(format: "; the last dent's fresh solve finds none, so at %.3f L, mid-way", midway.air * 1000) + reference(midway)
        }
        let heldEnd = heldUntil.map { String(format: " until %.3f L", $0 * 1000) } ?? " to the end"
        lines.append(String(format: "- pumping into the fixed box (BX-34): %d dents shown, %.1f per second from the first to the last; each %@; walls shown (a gas published, dented or not) %d, %.1f per second; dents the wall holds %d, %.1f per second%@",
                            risingDents.count, rate(risingTimes), solveSummary(risingDents), published.count, rate(published),
                            held.count, rate(held), heldEnd) + risingReference + risingProfile)
        if reached != maxAir || risingClear == endCrosses || (dent.map { $0.result.depth < 0.01 } ?? !endCrosses) || !released {
            failures.append("a fixed prop over the rising wall holds the gas, or does not dent it")
        }

        // Emptied past P with the fixed box still over the Normal top, inside the MAX box: below P the membrane has no
        // equilibrium to dent, and the slack wall, far below the box, goes on to D (BB-D33, BX-49).
        scene.isPaused = true
        let puffed = balloon.air(at: .puffed), deflated = balloon.air(at: .deflated)
        scene.setInflationTarget(1.05 * puffed, for: id)
        scene.setPosition(boxAt(wallTop + clearance), for: box)
        scene.isPaused = false
        scene.setInflationTarget(deflated, for: id)
        var emptyFrames = 0
        while emptyFrames < 600, scene.workspaceObject(id)?.inflation?.air != deflated {
            scene.advance(by: 1.0 / 120)
            emptyFrames += 1
            try await Task.sleep(for: .milliseconds(8))
        }
        let emptied = scene.workspaceObject(id)?.inflation?.air ?? 0
        lines.append(String(format: "- emptied from just above P (%.3f L) toward D (%.3f L) with the fixed box still over the Normal top: after %d frames the gas is at %.3f L",
                            1.05 * puffed * 1000, deflated * 1000, emptyFrames, emptied * 1000))
        if emptied != deflated { failures.append("a fixed prop clear of the slack wall holds the emptying gas") }
        scene.setPosition(boxAt(wallTop + 0.5), for: box)
        return lines
    }

    /// The pressed wall's section through the box's centre, against the contact-free one: grey undented, red dented, the
    /// box's bottom in blue, the floor (when given) in green. Object space, Y up, across along X, or along the horizontal
    /// unit `across` through (`x`, `z`).
    private static func drawDentSection(undented: PhotoMesh, dented: PhotoMesh, x: Float = 0, plane z: Float,
                                        across: SIMD2<Float> = [1, 0], boxBottom: Float, floor: Float? = nil, to url: URL) throws {
        let side = SIMD2<Float>(-across.y, across.x)
        func slab(_ mesh: PhotoMesh) -> [SIMD2<Float>] {
            mesh.positions.compactMap { p in
                let d = SIMD2(p.x - x, p.z - z)
                return abs(simd_dot(d, side)) < 0.0015 ? SIMD2(simd_dot(d, across) + x, p.y) : nil
            }
        }
        let a = slab(undented), b = slab(dented)
        var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
        for p in a + b { low = simd_min(low, p); high = simd_max(high, p) }
        if let floor { low.y = Swift.min(low.y, floor) }
        let scale: Float = 2000, pad: Float = 40
        let width = Int((high.x - low.x) * scale + 2 * pad), height = Int((high.y - low.y) * scale + 2 * pad)
        guard width > 0, height > 0, width < 8000, height < 8000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func point(_ p: SIMD2<Float>) -> CGPoint { CGPoint(x: CGFloat((p.x - low.x) * scale + pad), y: CGFloat((p.y - low.y) * scale + pad)) }
        for (points, color) in [(a, CGColor(gray: 0.6, alpha: 1)), (b, CGColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1))] {
            context.setFillColor(color)
            for p in points { let c = point(p); context.fill(CGRect(x: c.x - 1, y: c.y - 1, width: 2, height: 2)) }
        }
        context.setStrokeColor(CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1))
        context.setLineWidth(1)
        context.move(to: point([low.x, boxBottom]))
        context.addLine(to: point([high.x, boxBottom]))
        context.strokePath()
        if let floor {
            context.setStrokeColor(CGColor(red: 0.1, green: 0.6, blue: 0.2, alpha: 1))
            context.move(to: point([low.x, floor]))
            context.addLine(to: point([high.x, floor]))
            context.strokePath()
        }
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try data.write(to: url)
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
